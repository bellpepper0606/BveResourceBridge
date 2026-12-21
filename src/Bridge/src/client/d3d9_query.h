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

#include "d3d9_util.h"
#include "base.h"
#include "d3d9_device_base.h"

class Direct3DQuery9_LSS: public D3DBase<IDirect3DQuery9> {
  void onDestroy() override;
  D3DQUERYTYPE m_type;
  // Queryfix: real data size cached from the server's create response (the
  // server queries the real runtime at registration and ships the size with
  // the response). Replaces the old hardcoded client size table, which was
  // missing e.g. D3DQUERYTYPE_MEMORYPRESSURE and could diverge from the
  // real runtime.
  DWORD m_dataSize = 0;

protected:
  BaseDirect3DDevice9Ex_LSS* const m_pDevice = nullptr;
public:
  Direct3DQuery9_LSS(BaseDirect3DDevice9Ex_LSS* const pDevice, D3DQUERYTYPE Type)
    : D3DBase<IDirect3DQuery9>((IDirect3DQuery9*) nullptr, pDevice)
    , m_pDevice(pDevice)
    , m_type(Type) {
  }

  void setCachedDataSize(DWORD dataSize) {
    m_dataSize = dataSize;
  }

  DWORD getCachedDataSize() const {
    return m_dataSize;
  }

  /*** IUnknown methods ***/
  STDMETHOD(QueryInterface)(THIS_ REFIID riid, void** ppvObj);
  STDMETHOD_(ULONG, AddRef)(THIS);
  STDMETHOD_(ULONG, Release)(THIS);

  /*** IDirect3DQuery9 methods ***/
  STDMETHOD(GetDevice)(THIS_ IDirect3DDevice9** ppDevice);
  STDMETHOD_(D3DQUERYTYPE, GetType)(THIS);
  STDMETHOD_(DWORD, GetDataSize)(THIS);
  STDMETHOD(Issue)(THIS_ DWORD dwIssueFlags);
  STDMETHOD(GetData)(THIS_ void* pData, DWORD dwSize, DWORD dwGetDataFlags);
};

// Queryfix: query commands wait for their server response with the proven,
// codebase-wide pattern (see copyServerSurfaceRawData in
// d3d9_surfacebuffer_helper.h and the WAIT_FOR_SERVER_RESPONSE macro):
//
//   if (Result::Success != DeviceBridge::waitForCommand(
//           Commands::Bridge_Response, GlobalOptions::getAckTimeout(),
//           nullptr, true, currentUID)) { ...fail... }
//
// followed by get_data() for the response items and pop_front() at the end.
// There is deliberately NO query-specific timeout budget, no abandoned-UID
// set and no late-response drain here: an earlier draft of this fix carried
// its own 5 s budget plus a discard path that unconditionally consumed
// "header + 2 data items + optional blob", while the server actually sends
// Issue=1 item, GetDataSize=1 item, CreateQuery=1-2 items, GetData=2-3
// items - so the discard would over-consume by one item and cause the very
// queue misalignment it was meant to prevent. With the default
// disableTimeouts=true the ack timeout is 0 = unlimited wait (existing
// behavior of every bridge path, observed finite on real hardware when the
// server dies because gbBridgeRunning turns false); with finite-timeout
// operation a late response can remain in the queue - an existing property
// of all codebase paths, not something this fix introduces or solves.
