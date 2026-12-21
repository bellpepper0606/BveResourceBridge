/*
 * Copyright (c) 2022-2023, NVIDIA CORPORATION. All rights reserved.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a
 * copy of this software and associated documentation files (the "Software"),
 * to deal in the Software without restriction, including without limitation
 * the rights to use, copy, modify, merge, publish, distribute, sublicense,
 * and/or sell copies of the Software, and to permit persons to whom the
 * Software is furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
 * THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
 * FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
 * DEALINGS IN THE SOFTWARE.
 */
#pragma once

// Query support helpers for the BveResourceBridge queryfix pair.
//
// Header-only on purpose: the server target, the client target and the
// standalone unit tests can all use these
// helpers without extra meson wiring, and the registry logic is testable
// with fake COM query objects (no real D3D9 runtime required).
//
// Background: a field crash involved a NULL virtual
// call/dereference of an unregistered query handle; the failing path was a
// call through std::unordered_map<uint32_t, IDirect3DQuery9*>::operator[] in
// the server's IDirect3DQuery9_Issue handler: a handle that was never
// (successfully) registered yielded a default-NULL entry which was then
// dereferenced. The helpers below make "handle not registered" an explicit,
// checkable state instead of a NULL landmine, and centralize the payload
// gating rules for IDirect3DQuery9::GetData.

#include <d3d9.h>

#include <unordered_map>

namespace bridge_util {

// One registered server-side query object.
struct QueryEntry {
  IDirect3DQuery9* pQuery = nullptr; // Non-null for every registered entry.
  // Diagnostic only: the field crash forensics could not recover the
  // D3DQUERYTYPE of the faulted handle from the minidumps, so registered
  // queries keep their type for log correlation.
  D3DQUERYTYPE type = static_cast<D3DQUERYTYPE>(0);
  // Real data size obtained from the real query object at registration time
  // (IDirect3DQuery9::GetDataSize). Used to bound GetData transfers and to
  // populate the client-side cache shipped in the create response.
  DWORD dataSize = 0;
};

// Handle-keyed registry with find-based (never insert-on-miss) semantics.
// Replaces the raw pointer map so that an unregistered handle resolves to an
// explicit "missing" state instead of operator[] inserting a NULL that a
// later handler dereferences.
class QueryRegistry {
public:
  // Registers a successfully created query. Returns false (and stores
  // nothing) when pQuery is NULL or the handle is already present: a NULL
  // registration would re-create the field-crash landmine, and a duplicate
  // handle is a client/server protocol violation that must never silently
  // replace a live registration.
  bool registerQuery(uint32_t handle, IDirect3DQuery9* pQuery,
                     D3DQUERYTYPE type, DWORD dataSize) {
    if (pQuery == nullptr) {
      return false;
    }
    auto it = m_map.find(handle);
    if (it != m_map.end()) {
      return false; // Duplicate handle: keep the existing registration.
    }
    m_map.emplace(handle, QueryEntry{ pQuery, type, dataSize });
    return true;
  }

  // Find-based lookup. Returns nullptr for absent handles and NEVER inserts.
  QueryEntry* find(uint32_t handle) {
    auto it = m_map.find(handle);
    return (it != m_map.end()) ? &it->second : nullptr;
  }

  const QueryEntry* find(uint32_t handle) const {
    auto it = m_map.find(handle);
    return (it != m_map.end()) ? &it->second : nullptr;
  }

  bool contains(uint32_t handle) const {
    return m_map.find(handle) != m_map.end();
  }

  size_t size() const {
    return m_map.size();
  }

  bool empty() const {
    return m_map.empty();
  }

  // Releases the registered query (release until the refcount reaches zero -
  // the same semantics as the server's safeDestroy, which accounts for
  // non-standard refcounts on e.g. DXVK objects) and erases the entry.
  // Returns false without inserting anything for absent handles, so a
  // rollback Destroy for a creation that failed on the server is a safe
  // no-op and can never destroy an unrelated registration.
  bool destroyQuery(uint32_t handle) {
    auto it = m_map.find(handle);
    if (it == m_map.end()) {
      return false;
    }
    IDirect3DQuery9* const pQuery = it->second.pQuery;
    m_map.erase(it);
    while (pQuery && static_cast<LONG>(pQuery->Release()) > 0) {
    }
    return true;
  }

  // Releases everything still registered and empties the registry. Intended
  // for shutdown/leak diagnostics only.
  void clearAll() {
    for (auto& entryPair : m_map) {
      IDirect3DQuery9* const pQuery = entryPair.second.pQuery;
      while (pQuery && static_cast<LONG>(pQuery->Release()) > 0) {
      }
    }
    m_map.clear();
  }

private:
  std::unordered_map<uint32_t, QueryEntry> m_map;
};

// Effective transfer size for a GetData call: the server bounds the
// caller-requested size by the real query data size so that
//   (a) the response blob stays small - the old field pair could force-kill
//       the server on response-ring overruns from oversized transfers, and
//   (b) a too-small caller buffer still produces the real D3DERR_MOREDATA
//       outcome, because a requested size below the real size is passed
//       through to the real runtime unchanged.
// When actualDataSize is 0 (unexpected for the fixed-type queries) the
// requested size is returned unchanged; the server caller applies its own
// defensive absolute bound in that case.
inline DWORD queryEffectiveTransferSize(DWORD requestedSize,
                                        DWORD actualDataSize) {
  if (actualDataSize == 0) {
    return requestedSize;
  }
  return (requestedSize < actualDataSize) ? requestedSize : actualDataSize;
}

// Payload gating for GetData responses. The real runtime returns S_FALSE
// when query data is not available yet - that is NOT a payload and must not
// copy anything into the caller buffer (buffer invariance). Only D3D_OK
// (== S_OK == 0) carries data.
inline bool queryGetDataPayloadIsPresent(HRESULT hresult, DWORD payloadLen) {
  return (hresult == D3D_OK) && (payloadLen > 0);
}

// Client-side copy decision: copy only when there is a destination buffer,
// a payload was actually received, the payload fits the caller buffer, and
// the received blob is at least as large as the announced payload length.
inline bool queryGetDataPayloadShouldCopy(const void* pData,
                                          const void* pBlob,
                                          DWORD callerSize,
                                          DWORD payloadLen,
                                          size_t blobLen) {
  return pData != nullptr && pBlob != nullptr &&
         payloadLen > 0 && payloadLen <= callerSize &&
         blobLen >= payloadLen;
}

} // namespace bridge_util