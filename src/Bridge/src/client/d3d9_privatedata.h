/*
 * Copyright (c) 2023, NVIDIA CORPORATION. All rights reserved.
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

#include "util_common.h"
#include "util_scopedlock.h"

#include "base.h"
#include <unordered_map>
#include <comip.h>

// Specialize std::hash
namespace std {
  template<> struct hash<GUID> {
    size_t operator()(const GUID& guid) const noexcept {
      const std::uint64_t* p = reinterpret_cast<const std::uint64_t*>(&guid);
      std::hash<std::uint64_t> hash;
      return hash(p[0]) ^ hash(p[1]);
    }
  };
}


class PrivateDataFactory {
  // Fix (field, P0-2): all entries are move-only and owned by a single
  // unified map. The previous implementation had two fatal defects:
  //  1. getData() made a value copy of PrivateData (a shallow copy of the
  //     owned pointer); the local destructor freed the buffer the map still
  //     owned -> double free / heap corruption on the next free or destroy
  //     (measured: 0xC0000374 in phase3 p6, deterministic).
  //  2. setData() passed a temporary to insert_or_assign; with no move
  //     constructor the map stored a copy of the temporary while the
  //     temporary's destructor freed the buffer immediately -> dangling.
  // Move-only semantics plus a single map keyed by GUID fix both, and make
  // an overwrite of the same GUID with a different data kind (plain bytes
  // vs. D3DSPD_IUNKNOWN) replace the old entry completely - its buffer is
  // freed / its interface released exactly once.
  struct PrivateData {
    void* pData = nullptr;
    DWORD SizeOfData = 0;

    PrivateData() = default;
    PrivateData(CONST void* _pData, DWORD size)
      : pData(std::malloc(size ? size : 1)), SizeOfData(size) {
      if (pData != nullptr && size > 0) {
        memcpy(pData, _pData, SizeOfData);
      }
    }
    PrivateData(const PrivateData&) = delete;
    PrivateData& operator=(const PrivateData&) = delete;
    PrivateData(PrivateData&& other) noexcept
      : pData(other.pData), SizeOfData(other.SizeOfData) {
      other.pData = nullptr;
      other.SizeOfData = 0;
    }
    PrivateData& operator=(PrivateData&& other) noexcept {
      if (this != &other) {
        std::free(pData);
        pData = other.pData;
        SizeOfData = other.SizeOfData;
        other.pData = nullptr;
        other.SizeOfData = 0;
      }
      return *this;
    }

    ~PrivateData() {
      std::free(pData);
    }
  };

  struct PrivateInterface {
    IUnknown* pInterface = nullptr;
    inline static const DWORD SizeOfData = sizeof(IUnknown*);

    PrivateInterface() = default;
    // For D3DSPD_IUNKNOWN the pData argument of SetPrivateData is the
    // IUnknown* itself (not a pointer to one). The factory holds its own
    // reference; the caller keeps ownership of the one it passed in.
    explicit PrivateInterface(IUnknown* _pData)
      : pInterface(_pData) {
      if (pInterface)
        pInterface->AddRef();
    }
    PrivateInterface(const PrivateInterface&) = delete;
    PrivateInterface& operator=(const PrivateInterface&) = delete;
    PrivateInterface(PrivateInterface&& other) noexcept
      : pInterface(other.pInterface) {
      other.pInterface = nullptr;
    }
    PrivateInterface& operator=(PrivateInterface&& other) noexcept {
      if (this != &other) {
        if (pInterface)
          pInterface->Release();
        pInterface = other.pInterface;
        other.pInterface = nullptr;
      }
      return *this;
    }

    ~PrivateInterface() {
      if (pInterface)
        pInterface->Release();
    }
  };

  // One entry per GUID: plain bytes OR an interface, never both. Overwriting
  // a GUID with a different kind destroys the previous kind cleanly.
  struct Entry {
    bool isInterface = false;
    PrivateData data;
    PrivateInterface iface;

    DWORD sizeOfData() const {
      return isInterface ? PrivateInterface::SizeOfData : data.SizeOfData;
    }
  };

  std::unordered_map<GUID, Entry> m_entries;

public:

  ~PrivateDataFactory() {
    m_entries.clear();
  }


  HRESULT setData(REFGUID refguid, CONST void* pData, DWORD SizeOfData, DWORD Flags) {
    Entry entry;
    if (Flags & D3DSPD_IUNKNOWN) {
      if (SizeOfData != sizeof(IUnknown*))
        return D3DERR_INVALIDCALL;

      // pData is the interface pointer itself. A NULL interface is stored as
      // a valid (empty) entry so that a later set for this GUID replaces
      // whatever was stored before (previously a NULL silently kept the old
      // data and a non-NULL leaked the old interface reference on copy).
      entry.isInterface = true;
      entry.iface = PrivateInterface(reinterpret_cast<IUnknown*>(const_cast<void*>(pData)));
    } else {
      if (pData == nullptr)
        return D3DERR_INVALIDCALL;
      entry.data = PrivateData(pData, SizeOfData);
    }
    // Move-assign: the entry is moved into the map. Any previous entry for
    // this GUID is destroyed here, freeing its buffer / releasing its
    // interface exactly once (no shallow copies, no dangling temporaries).
    m_entries[refguid] = std::move(entry);

    return S_OK;
  }

  // dwInSize is the caller's buffer capacity (stock GetPrivateData semantics:
  // *pSizeOfData is in/out - capacity in, required size out). The required
  // size is reported even when the buffer is too small or pData is NULL, so
  // a size query cannot overflow the caller's buffer (the previous code
  // memcpy'd the full size regardless of capacity).
  // HRESULTs match the stock runtime as measured on this machine
  // (field/native pd phase): unknown GUID -> D3DERR_NOTFOUND, undersized
  // buffer -> D3DERR_MOREDATA with the required size, NULL pData -> S_OK.
  HRESULT getData(REFGUID refguid, void* pData, DWORD dwInSize, DWORD* pSizeOfData) {
    const auto it = m_entries.find(refguid);
    if (it == m_entries.end()) {
      return D3DERR_NOTFOUND;
    }

    const Entry& entry = it->second;
    const DWORD size = entry.sizeOfData();
    if (pSizeOfData != nullptr) {
      *pSizeOfData = size;
    }

    if (pData == nullptr) {
      // Size query only - no reference is handed out.
      return S_OK;
    }

    if (dwInSize < size) {
      // Buffer too small: stock returns D3DERR_MOREDATA and the required
      // size; nothing is copied and no interface reference is taken.
      return D3DERR_MOREDATA;
    }

    if (entry.isInterface) {
      IUnknown* pInterface = entry.iface.pInterface;
      if (pInterface != nullptr) {
        // The caller receives its own reference and must Release it.
        pInterface->AddRef();
      }
      memcpy(pData, &pInterface, sizeof(IUnknown*));
      return S_OK;
    }

    memcpy(pData, entry.data.pData, size);
    return S_OK;
  }

  HRESULT freeData(REFGUID refguid) {
    const auto it = m_entries.find(refguid);
    if (it == m_entries.end()) {
      return D3DERR_INVALIDCALL;
    }
    // Entry destructor frees the buffer / releases the interface reference.
    m_entries.erase(it);
    return S_OK;
  }
};
