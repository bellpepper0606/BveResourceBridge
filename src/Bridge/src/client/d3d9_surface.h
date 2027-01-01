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
#include "d3d9_util.h"
#include "d3d9_resource.h"

#include <unknwn.h>
#include <d3d9.h>
#include "util_gdi.h"
#include "util_transfer_chunking.h"

#include <queue>
#include <type_traits>

class Direct3DTexture9_LSS;

/*
 * IDirect3DSurface9 LSS Interceptor Class
 */
class Direct3DSurface9_LSS: public Direct3DResource9_LSS<IDirect3DSurface9> {
  void onDestroy() override;

  const D3DSURFACE_DESC m_desc;
  const bool m_bUseSharedHeap = false;
  gdi::D3DKMT_DESTROYDCFROMMEMORY m_dcDesc;
  SharedHeap::AllocId m_bufferId = SharedHeap::kInvalidId;
  struct LockInfo {
    D3DLOCKED_RECT lockedRect;
    RECT rect;
    DWORD flags;
    SharedHeap::AllocId bufId = SharedHeap::kInvalidId;
    SharedHeap::AllocId discardBufId = SharedHeap::kInvalidId;
  };
  std::queue<LockInfo> m_lockInfoQueue;

  std::unique_ptr<uint8_t[]> m_shadow;
  inline static size_t g_totalSurfaceShadow = 0;
  // Experiment: the section survives Unlock; its x86 view normally does not.
  bool m_windowed = false;
  HANDLE m_section = nullptr;
  uint8_t* m_view = nullptr;
  bool unmapShadow();
  // Fix (field, P0-1): true when the client shadow/backing store is known to
  // match the server's surface content. Starts false (server content of a
  // freshly created resource is unknown); becomes true after a write-lock +
  // unlock pushes the data to the server, or after a successful server
  // read-back. GPU-side writes (StretchRect, Clear, rendering) and the
  // backbuffer reset it to false.
  bool m_cpuShadowFresh = false;

public:
  Direct3DSurface9_LSS(BaseDirect3DDevice9Ex_LSS* const pDevice,
                       const D3DSURFACE_DESC& desc, 
                       bool isBackBuffer = false);

  template<typename ContainerType>
  Direct3DSurface9_LSS(BaseDirect3DDevice9Ex_LSS* const pDevice,
                       ContainerType* const pContainer,
                       const D3DSURFACE_DESC& desc, 
                       bool isBackBuffer = false)
    : Direct3DResource9_LSS((IDirect3DSurface9*)nullptr, pDevice, pContainer)
    , m_bUseSharedHeap(GlobalOptions::getUseSharedHeapForTextures())
    , m_desc(desc)
    , m_isBackBuffer(isBackBuffer) {
    m_windowed = !m_bUseSharedHeap && desc.Pool == D3DPOOL_MANAGED &&
                 std::is_same_v<ContainerType, Direct3DTexture9_LSS>;
  }

  ~Direct3DSurface9_LSS();

  /*** IUnknown methods ***/
  STDMETHOD(QueryInterface)(THIS_ REFIID riid, void** ppvObj);
  STDMETHOD_(ULONG, AddRef)(THIS);
  STDMETHOD_(ULONG, Release)(THIS);

  STDMETHOD_(D3DRESOURCETYPE, GetType)(THIS) {
    return D3DRTYPE_SURFACE;
  }

  /*** IDirect3DSurface9 methods ***/
  STDMETHOD(GetContainer)(THIS_ REFIID riid, void** ppContainer);
  STDMETHOD(GetDesc)(THIS_ D3DSURFACE_DESC* pDesc);
  STDMETHOD(LockRect)(THIS_ D3DLOCKED_RECT* pLockedRect, CONST RECT* pRect, DWORD Flags);
  STDMETHOD(UnlockRect)(THIS);
  STDMETHOD(GetDC)(THIS_ HDC* phdc);
  STDMETHOD(ReleaseDC)(THIS_ HDC hdc);

  D3DSURFACE_DESC getDesc() const {
    return m_desc;
  }

  // Fix (field): called by the device interceptor when a GPU-side operation
  // writes into this surface; the next READONLY lock must pull fresh data.
  void markGpuContentUnverified() {
    m_cpuShadowFresh = false;
  }

private:
  /*** Lock/Unlock Functionality ***/
  bool m_isBackBuffer;
  bool lock(D3DLOCKED_RECT& lockedRect, const RECT* pRect, const DWORD& flags);
  void unlock();
  // Fix (field): pull the server's current surface content into an already
  // locked buffer. Does NOT re-enter LockRect (the P4 double-lock guard
  // rejects re-entry while a lock is held - the old backbuffer-capture path
  // did exactly that and silently broke) and honours the locked sub-rect and
  // pitch. Bounded wait: never hangs when the server is dead.
  HRESULT fetchServerSurfaceData(const D3DLOCKED_RECT& lockedRect, const RECT& rect, DWORD Flags);
  // Drop the front lock entry without sending anything to the server, so a
  // failed lock leaves no residue (P0-1 failure-path requirement).
  void discardCurrentLock();
  static RECT resolveLockInfoRect(const RECT* const pRect, const D3DSURFACE_DESC& desc);
  void* getBufPtr(const int pitch, const RECT& rect);
  void sendDataToServer(const LockInfo& lockInfo) const;
  // Fix (field): chunk limits derived from the ACTUAL client -> server data
  // ring, so the split adapts to a configured clientChannelMemSize instead of
  // assuming the default.
  static bridge_util::TransferChunkLimits getUploadChunkLimits();
  static std::tuple<size_t, size_t> getRectDimensions(const RECT& box);
};
