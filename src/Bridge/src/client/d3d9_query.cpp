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
#include "pch.h"
#include "d3d9_query.h"
#include "util_devicecommand.h"
#include "util_query.h"

#include <cstring>

HRESULT Direct3DQuery9_LSS::QueryInterface(REFIID riid, LPVOID* ppvObj) {
  LogFunctionCall();
  if (ppvObj == nullptr) {
    return E_POINTER;
  }

  *ppvObj = nullptr;

  if (riid == __uuidof(IUnknown)
    || riid == __uuidof(IDirect3DQuery9)) {
    *ppvObj = bridge_cast<IDirect3DQuery9*>(this);
    AddRef();
    return S_OK;
  }

  return E_NOINTERFACE;
}

ULONG Direct3DQuery9_LSS::AddRef() {
  LogMissingFunctionCall();
  return D3DBase::AddRef();
}

ULONG Direct3DQuery9_LSS::Release() {
  LogMissingFunctionCall();
  return D3DBase::Release();
}

void Direct3DQuery9_LSS::onDestroy() {
  LogFunctionCall();
  // Queryfix: the server's Destroy handler is find-based; a Destroy for a
  // handle that was never registered (e.g. rollback of a creation that
  // failed or timed out on the server) is a logged no-op and can never
  // touch another registration - client ids are monotonic per process.
  ClientMessage { Commands::IDirect3DQuery9_Destroy, getId() };
}

HRESULT Direct3DQuery9_LSS::GetDevice(IDirect3DDevice9** ppDevice) {
  LogFunctionCall();
  m_pDevice->AddRef();
  (*ppDevice) = m_pDevice;
  return S_OK;
}

D3DQUERYTYPE Direct3DQuery9_LSS::GetType() {
  LogFunctionCall();
  return m_type;
}

DWORD Direct3DQuery9_LSS::GetDataSize() {
  LogFunctionCall();
  // Queryfix: return the real data size cached from the server's create
  // response (the server obtains it from the real runtime at registration
  // and ships it with the response). No round-trip and no hardcoded table:
  // every D3DQUERYTYPE, including D3DQUERYTYPE_MEMORYPRESSURE which the old
  // client table was missing, reports the real size.
  return m_dataSize;
}

HRESULT Direct3DQuery9_LSS::Issue(DWORD dwIssueFlags) {
  LogFunctionCall();

  UID currentUID = 0;
  {
    ClientMessage c(Commands::IDirect3DQuery9_Issue, getId());
    currentUID = c.get_uid();
    c.send_data(dwIssueFlags);
  }

  // Queryfix: the proven codebase-wide wait (copyServerSurfaceRawData
  // pattern): UID-verified Bridge_Response wait with
  // GlobalOptions::getAckTimeout(). With the default disableTimeouts=true
  // this is an unlimited wait (existing behavior of every bridge path);
  // when the server dies gbBridgeRunning turns false and the wait ends.
  // The server always answers with exactly one response carrying the real
  // HRESULT (queryfix pair only protocol).
  if (bridge_util::Result::Success != DeviceBridge::waitForCommand(Commands::Bridge_Response, GlobalOptions::getAckTimeout(), nullptr, true, currentUID)) {
    Logger::err(format_string("Direct3DQuery9_LSS::Issue: handle 0x%X: no server response (bridge stopped or protocol error); returning D3DERR_INVALIDCALL.",
                              (unsigned) getId()));
    return D3DERR_INVALIDCALL;
  }

  // Response schema (queryfix pair only): real HRESULT, nothing else.
  const HRESULT hresult = (HRESULT) DeviceBridge::get_data();
  DeviceBridge::pop_front();

  return hresult;
}

HRESULT Direct3DQuery9_LSS::GetData(void* pData, DWORD dwSize, DWORD dwGetDataFlags) {
  LogFunctionCall();

  UID currentUID = 0;
  {
    ClientMessage c(Commands::IDirect3DQuery9_GetData, getId());
    currentUID = c.get_uid();
    c.send_data(dwSize);
    c.send_data(dwGetDataFlags);
  }

  // Queryfix: same proven wait as Issue (see comment there).
  if (bridge_util::Result::Success != DeviceBridge::waitForCommand(Commands::Bridge_Response, GlobalOptions::getAckTimeout(), nullptr, true, currentUID)) {
    Logger::err(format_string("Direct3DQuery9_LSS::GetData: handle 0x%X: no server response (bridge stopped or protocol error); returning D3DERR_INVALIDCALL.",
                              (unsigned) getId()));
    return D3DERR_INVALIDCALL;
  }

  // Response schema (queryfix pair only): real HRESULT, announced payload
  // length, then the blob when a payload is present.
  const HRESULT hresult = (HRESULT) DeviceBridge::get_data();
  const DWORD payloadLen = (DWORD) DeviceBridge::get_data();

  if (payloadLen > 0) {
    void* pBlob = nullptr;
    const size_t blobLen = DeviceBridge::get_data(&pBlob);
    // The blob slot is consumed above regardless of the copy decision, so
    // the data queue stays aligned even when nothing is copied.
    if (blobLen != payloadLen) {
      Logger::err(format_string("Direct3DQuery9_LSS::GetData: handle 0x%X: malformed response blob (announced %u, received %u); no data copied.",
                                (unsigned) getId(), payloadLen, (unsigned) blobLen));
    } else if (bridge_util::queryGetDataPayloadShouldCopy(pData, pBlob, dwSize, payloadLen, blobLen)) {
      memcpy(pData, pBlob, payloadLen);
    } else if (pData != nullptr) {
      // Announced payload does not fit the caller buffer (protocol anomaly;
      // the server bounds payloadLen by dwSize): copy nothing so the caller
      // buffer stays untouched.
      Logger::err(format_string("Direct3DQuery9_LSS::GetData: handle 0x%X: payload %u exceeds caller size %u; no data copied.",
                                (unsigned) getId(), payloadLen, dwSize));
    }
    // pData == NULL callers (size-query style) deliberately copy nothing;
    // the payload was still consumed above to keep the queue aligned.
  }
  // S_FALSE (data not available yet) carries no payload: the server sends
  // nothing and the caller buffer stays untouched.

  DeviceBridge::pop_front();

  return hresult;
}
