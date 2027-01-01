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

#include "d3d9_lss.h"
#include "d3d9_util.h"
#include "d3d9_surface.h"
#include "d3d9_texture.h"
#include "d3d9_cubetexture.h"

#include "d3d9_surfacebuffer_helper.h"
#include "util_bridge_assert.h"
#include "util_gdi.h"
#include "util_transfer_chunking.h"

Direct3DSurface9_LSS::Direct3DSurface9_LSS(BaseDirect3DDevice9Ex_LSS* const pDevice,
                                           const D3DSURFACE_DESC& desc, bool isBackBuffer)
  : Direct3DResource9_LSS((IDirect3DSurface9*)nullptr, pDevice)
  , m_bUseSharedHeap(GlobalOptions::getUseSharedHeapForTextures())
  , m_desc(desc)
  , m_isBackBuffer(isBackBuffer)
{
}

bool Direct3DSurface9_LSS::unmapShadow() {
  if (m_view && !UnmapViewOfFile(m_view)) {
    Logger::err(format_string("UnmapViewOfFile failed: %lu", GetLastError()));
    return false; // Keep the pointer for a later retry.
  }
  m_view = nullptr;
  return true;
}

Direct3DSurface9_LSS::~Direct3DSurface9_LSS() {
  if (m_section) {
    unmapShadow(); // Also covers destruction with outstanding locks.
    CloseHandle(m_section);
  }
  if (m_bUseSharedHeap) {
    if (m_bufferId != SharedHeap::kInvalidId) {
      SharedHeap::deallocate(m_bufferId);
    }
  } else if (m_shadow) {
    const auto surfaceSize =
      bridge_util::calcTotalSizeOfRect(m_desc.Width, m_desc.Height, m_desc.Format);

    g_totalSurfaceShadow -= surfaceSize;
    Logger::trace(format_string("Releasing shadow of surface [%p] "
                                "(size: %zd, total surface shadow size: %zd)",
                                this, surfaceSize, g_totalSurfaceShadow));
  }
}

HRESULT Direct3DSurface9_LSS::QueryInterface(REFIID riid, LPVOID* ppvObj) {
  LogFunctionCall();
  if (ppvObj == nullptr) {
    return E_POINTER;
  }

  *ppvObj = nullptr;

  if (riid == __uuidof(IUnknown)
    || riid == __uuidof(IDirect3DResource9)
    || riid == __uuidof(IDirect3DSurface9)) {
    *ppvObj = bridge_cast<IDirect3DSurface9*>(this);
    AddRef();
    return S_OK;
  }

  return E_NOINTERFACE;
}

ULONG Direct3DSurface9_LSS::AddRef() {
  LogFunctionCall();
  // No push since we only care about the last Release call
  return Direct3DResource9_LSS::AddRef();
}

ULONG Direct3DSurface9_LSS::Release() {
  LogFunctionCall();
  return Direct3DResource9_LSS::Release();
}

void Direct3DSurface9_LSS::onDestroy() {
  // The standalone surfaces use normal destroy command, however child surfaces
  // are completely owned and managed by their parent container, and so only need
  // to be unlinked from x64 counterpart to prevent hash collisions at server side.
  const auto command = isStandalone() ? Commands::IDirect3DSurface9_Destroy :
    Commands::Bridge_UnlinkResource;

  ClientMessage { command, getId() };
}

HRESULT Direct3DSurface9_LSS::GetContainer(REFIID riid, void** ppContainer) {
  LogFunctionCall();
  if (ppContainer == nullptr) {
    return D3DERR_INVALIDCALL;
  }
  return getParent()->QueryInterface(riid, ppContainer);
}

HRESULT Direct3DSurface9_LSS::GetDesc(D3DSURFACE_DESC* pDesc) {
  LogFunctionCall();

  if (pDesc == nullptr) {
    return D3DERR_INVALIDCALL;
  }
  (*pDesc) = m_desc;

  if (GlobalOptions::getSendReadOnlyCalls()) {
    // Add surface handle
    ClientMessage c(Commands::IDirect3DSurface9_GetDesc, getId());
    c.send_data(sizeof(D3DSURFACE_DESC), pDesc);
  }
  return S_OK;
}

HRESULT Direct3DSurface9_LSS::LockRect(D3DLOCKED_RECT* pLockedRect, CONST RECT* pRect, DWORD Flags) {
  LogFunctionCall();
  // Fix (P4): stock D3D9 rejects a NULL output pointer with INVALIDCALL.
  if (pLockedRect == nullptr) {
    return D3DERR_INVALIDCALL;
  }
  // Fix (field): validate the lock rectangle BEFORE locking. Stock rejects
  // negative / empty / inverted / out-of-bounds rectangles and block-misaligned
  // rectangles on compressed formats with D3DERR_INVALIDCALL; accepting them
  // would let the server read-back copy out of bounds below.
  if (pRect != nullptr) {
    const LONG blockPx = static_cast<LONG>(bridge_util::getBlockSize(m_desc.Format));
    const bool inBounds = pRect->left >= 0 && pRect->top >= 0
        && pRect->right > pRect->left && pRect->bottom > pRect->top
        && pRect->right <= static_cast<LONG>(m_desc.Width)
        && pRect->bottom <= static_cast<LONG>(m_desc.Height);
    const bool blockAligned = blockPx <= 1
        || (pRect->left % blockPx == 0 && pRect->top % blockPx == 0
            && pRect->right % blockPx == 0 && pRect->bottom % blockPx == 0);
    if (!inBounds || !blockAligned) {
      return D3DERR_INVALIDCALL;
    }
  }
  // Store locked rect pointer locally so we can copy the data on unlock
  {
    BRIDGE_PARENT_DEVICE_LOCKGUARD();
    // Fix (P4): a surface that is already locked must reject a second
    // LockRect with D3DERR_INVALIDCALL (stock semantics; measured: f1-lock2,
    // f4-lock2-write - the latter is a write-flagged lock while a
    // D3DLOCK_READONLY lock is held). Upstream allowed both and returned S_OK.
    if (!m_lockInfoQueue.empty()) {
      return D3DERR_INVALIDCALL;
    }
    if (!lock(*pLockedRect, pRect, Flags)) {
      std::stringstream ss;
      ss << "[Direct3DSurface9_LSS][LockRect] Failed!";
      Logger::err(ss.str());
      return E_FAIL;
    }
  }

  // Fix (field, P0-1): a READONLY lock must see the server's current surface
  // content. The client backing store is only authoritative when it was
  // written through this client (a write-lock unlock pushes to the server)
  // or after a successful server read-back. GPU-side writes (StretchRect,
  // Clear, rendering) invalidate that, and the backbuffer changes every
  // frame. Previously only the backbuffer screenshot path pulled server
  // data, and it did so by re-entering LockRect - which the P4 double-lock
  // guard now rejects while a lock is held - so the read-back silently
  // returned the uninitialized (zero) shadow (measured: phase3 p1/p8; the
  // BveShadow SunProbe main path misreads "always underground").
  const bool forceCapture = m_isBackBuffer
      && ClientOptions::getEnableBackbufferCapture()
      && !(Flags & D3DLOCK_DISCARD);
  // GPU-owned content (DEFAULT pool, render-target usage, backbuffer) is
  // refreshed from the server on EVERY READONLY lock: GPU writes (Draw calls
  // after a Clear, Present swaps, ...) are not all tracked here, so a cached
  // shadow cannot be proven fresh. CPU-side pools (MANAGED/SYSTEMMEM) use the
  // freshness flag: a full-surface client write makes the shadow authoritative
  // and later READONLY locks skip the round-trip.
  const bool gpuOwned = m_isBackBuffer
      || m_desc.Pool == D3DPOOL_DEFAULT
      || (m_desc.Usage & D3DUSAGE_RENDERTARGET) != 0;
  const bool needServerData = gbBridgeRunning
      && (forceCapture
          || ((Flags & D3DLOCK_READONLY) != 0
              && (!m_cpuShadowFresh || gpuOwned)));
  if (needServerData) {
    const RECT rect = resolveLockInfoRect(pRect, m_desc);
    const HRESULT hr = fetchServerSurfaceData(*pLockedRect, rect, Flags);
    if (FAILED(hr)) {
      // No lock residue on failure: drop the local lock without sending
      // anything to the server (a READONLY lock never sends on unlock, and
      // the app never got to write, so there is nothing to push).
      {
        BRIDGE_PARENT_DEVICE_LOCKGUARD();
        discardCurrentLock();
        // The windowed path may have mapped the shadow view for this lock;
        // release it so a failed lock leaves no residue either.
        if (m_view && !unmapShadow()) {
          Logger::err("fetchServerSurfaceData failure path: UnmapViewOfFile failed.");
        }
      }
      return hr;
    }
    // Only a FULL-surface read-back makes the whole shadow authoritative; a
    // partial lock verified just its rectangle.
    const bool fullRect = rect.left == 0 && rect.top == 0
        && rect.right == static_cast<LONG>(m_desc.Width)
        && rect.bottom == static_cast<LONG>(m_desc.Height);
    m_cpuShadowFresh = fullRect;
  }

  return S_OK;
}

HRESULT Direct3DSurface9_LSS::UnlockRect() {
  LogFunctionCall();
  {
    BRIDGE_PARENT_DEVICE_LOCKGUARD();
    unlock();
    // sendDataToServer has finished copying the rows into the IPC buffer.
    if (m_view && m_lockInfoQueue.empty() && !unmapShadow())
      return E_FAIL;
  }
  return S_OK;
}

HRESULT Direct3DSurface9_LSS::GetDC(HDC* phdc) {
  LogFunctionCall();
  if (phdc == nullptr) {
    return D3DERR_INVALIDCALL;
  }
  D3DLOCKED_RECT lockedRect;
  HRESULT hr = LockRect(&lockedRect, nullptr, 0);
  if (FAILED(hr)) {
    return hr;
  }
  gdi::D3DKMT_CREATEDCFROMMEMORY createInfo;
  // In...
  createInfo.pMemory = lockedRect.pBits;
  createInfo.Format = m_desc.Format;
  createInfo.Width = m_desc.Width;
  createInfo.Height = m_desc.Height;
  createInfo.Pitch = lockedRect.Pitch;
  createInfo.hDeviceDc = CreateCompatibleDC(NULL);
  createInfo.pColorTable = nullptr;

  // Out...
  createInfo.hBitmap = nullptr;
  createInfo.hDc = nullptr;

  gdi::D3DKMTCreateDCFromMemory(&createInfo);
  DeleteDC(createInfo.hDeviceDc);

  // These should now be set...
  m_dcDesc.hDC = createInfo.hDc;
  m_dcDesc.hBitmap = createInfo.hBitmap;

  *phdc = m_dcDesc.hDC;
  return D3D_OK;
}

HRESULT Direct3DSurface9_LSS::ReleaseDC(HDC hdc) {
  LogFunctionCall();
  assert(m_dcDesc.hDC == hdc);
  gdi::D3DKMTDestroyDCFromMemory(&m_dcDesc);
  HRESULT hr = UnlockRect();
  if (FAILED(hr)) {
    return hr;
  }
  return hr;
}

bool Direct3DSurface9_LSS::lock(D3DLOCKED_RECT& lockedRect, const RECT* pRect, const DWORD& flags) {
  const RECT rect = resolveLockInfoRect(pRect, m_desc);
  lockedRect.Pitch = bridge_util::calcRowSize(m_desc.Width, m_desc.Format);
  const auto surfaceSize =
    bridge_util::calcTotalSizeOfRect(m_desc.Width, m_desc.Height, m_desc.Format);
  if (m_bUseSharedHeap) {
    auto discardBufId = SharedHeap::kInvalidId;
    const bool bDiscard = (flags & D3DLOCK_DISCARD) != 0;
    if (bDiscard || (m_bufferId == SharedHeap::kInvalidId)) {
      discardBufId = m_bufferId;
      m_bufferId = SharedHeap::allocate(surfaceSize);
    }
    if (m_bufferId == SharedHeap::kInvalidId) {
      return false;
    }
    lockedRect.pBits = getBufPtr(lockedRect.Pitch, rect);
    m_lockInfoQueue.push({ lockedRect, rect, flags, m_bufferId, discardBufId });
  } else if (m_windowed) {
    lockedRect.pBits = nullptr;
    if (!m_view) {
      HANDLE section = m_section;
      if (!section) {
        section = CreateFileMappingW(INVALID_HANDLE_VALUE, nullptr, PAGE_READWRITE,
                                     0, surfaceSize, nullptr);
        if (!section) {
          Logger::err(format_string("CreateFileMapping failed: %lu", GetLastError()));
          return false;
        }
      }
      m_view = static_cast<uint8_t*>(MapViewOfFile(section, FILE_MAP_WRITE, 0, 0, surfaceSize));
      if (!m_view) {
        const DWORD error = GetLastError();
        if (!m_section) CloseHandle(section); // Preserve old data on failed re-lock.
        Logger::err(format_string("MapViewOfFile failed: %lu", error));
        return false;
      }
      m_section = section;
    }
    lockedRect.pBits = m_view + bridge_util::calcImageByteOffset(lockedRect.Pitch, rect, m_desc.Format);
    try {
      m_lockInfoQueue.push({ lockedRect, rect, flags });
    } catch (const std::bad_alloc&) {
      lockedRect.pBits = nullptr;
      if (m_lockInfoQueue.empty()) unmapShadow();
      return false;
    }
  } else {
    if (!m_shadow) {
      m_shadow.reset(new uint8_t[surfaceSize]);
      g_totalSurfaceShadow += surfaceSize;
      Logger::trace(format_string("Allocated a shadow for surface [%p] "
                                  "(size: %zd, total surface shadow size: %zd)",
                                  this, surfaceSize, g_totalSurfaceShadow));
    }

    const size_t byteOffset = bridge_util::calcImageByteOffset(lockedRect.Pitch, rect, m_desc.Format);

    lockedRect.pBits = m_shadow.get() + byteOffset;
    m_lockInfoQueue.push({ lockedRect, rect, flags });
  }
  return true;
}

void Direct3DSurface9_LSS::unlock() {
  // Some game engines may attempt to Unlock a non-locked resource "just in case"
  if (m_lockInfoQueue.empty()) {
    return;
  }
  const auto lockInfo = m_lockInfoQueue.front();
  m_lockInfoQueue.pop();
  // If this is a read only access then don't bother sending anything to the server
  if ((lockInfo.flags & D3DLOCK_READONLY) == 0) {
    sendDataToServer(lockInfo);
    // Fix (field): a FULL-surface write makes the client backing store
    // authoritative; a later READONLY lock can serve from it without a
    // round-trip (e.g. MANAGED texture re-reads / ModelInfo ReadAlpha). A
    // partial write leaves the rest of the surface unverified.
    const bool fullWrite = lockInfo.rect.left == 0 && lockInfo.rect.top == 0
        && lockInfo.rect.right == static_cast<LONG>(m_desc.Width)
        && lockInfo.rect.bottom == static_cast<LONG>(m_desc.Height);
    m_cpuShadowFresh = fullWrite;
  }
}

void Direct3DSurface9_LSS::discardCurrentLock() {
  // Used when a lock must be abandoned (e.g. server read-back failed): pop
  // the entry WITHOUT sendDataToServer so nothing is pushed and no lock
  // state remains. Any shared-heap buffer allocated by this lock stays as
  // the surface's current buffer (it holds no user data yet).
  if (!m_lockInfoQueue.empty()) {
    m_lockInfoQueue.pop();
  }
}

HRESULT Direct3DSurface9_LSS::fetchServerSurfaceData(const D3DLOCKED_RECT& lockedRect, const RECT& rect, DWORD Flags) {
  // Request the server's raw surface content (the server handles this by a
  // single real LockRect with the client's flags, so stock lockability and
  // DONOTWAIT semantics are preserved and propagated).
  UID currentUID;
  {
    ClientMessage c(Commands::IDirect3DSurface9_LockRect, getId());
    currentUID = c.get_uid();
    // The server locks with exactly these flags (the actual
    // arguments must match on both sides).
    c.send_data(Flags);
  }

  // Bounded wait (fixes.patch helper): never block forever if the server
  // died or is stuck - the phase3 p7 hang was an unbounded response wait.
  static constexpr uint32_t kSurfaceFetchBudgetMs = 2000;
  if (Result::Success != waitForServerCommandBounded<BridgeId::Device>(
          Commands::Bridge_Response, true, currentUID, kSurfaceFetchBudgetMs)) {
    Logger::err("fetchServerSurfaceData(): no response from server within budget.");
    return D3DERR_DEVICELOST;
  }

  HRESULT res = (HRESULT) DeviceBridge::get_data();
  if (FAILED(res)) {
    DeviceBridge::pop_front();
    return res;
  }

  const uint32_t width = (uint32_t) DeviceBridge::get_data();
  const uint32_t height = (uint32_t) DeviceBridge::get_data();
  const D3DFORMAT format = (D3DFORMAT) DeviceBridge::get_data();
  void* pData = nullptr;
  const size_t pulledSize = DeviceBridge::get_data(&pData);

  // The server returns the FULL surface (width/height from its desc).
  // Validate geometry and response size before copying anything; a truncated
  // or mismatched response (e.g. the server response channel cap hit) fails
  // cleanly instead of copying garbage.
  if (pData == nullptr || width != m_desc.Width || height != m_desc.Height
      || format != m_desc.Format) {
    Logger::err(format_string("fetchServerSurfaceData(): response mismatch "
                              "(server %ux%u fmt=%u, client %ux%u fmt=%u, pulled %zd)",
                              width, height, (unsigned) format,
                              m_desc.Width, m_desc.Height, (unsigned) m_desc.Format,
                              pulledSize));
    DeviceBridge::pop_front();
    return D3DERR_INVALIDCALL;
  }
  const size_t expectedSize =
    bridge_util::calcTotalSizeOfRect(width, height, format);
  if (pulledSize != expectedSize) {
    Logger::err(format_string("fetchServerSurfaceData(): size mismatch "
                              "(pulled %zd, expected %zd)", pulledSize, expectedSize));
    DeviceBridge::pop_front();
    return D3DERR_INVALIDCALL;
  }

  // Copy the locked sub-rect from the server rows into the locked buffer,
  // honouring both pitches. lockedRect.pBits already points at the rect
  // origin within the client backing store.
  const uint32_t serverRowSize = bridge_util::calcRowSize(width, format);
  const size_t srcOffset =
    bridge_util::calcImageByteOffset((int32_t) serverRowSize, rect, format);
  const uint32_t rectWidth = static_cast<uint32_t>(rect.right - rect.left);
  const uint32_t rectRows = bridge_util::calcStride(
    static_cast<uint32_t>(rect.bottom - rect.top), format);
  const size_t rectRowBytes = bridge_util::getBlockSize(format) > 1
    ? bridge_util::calcRowSize(rectWidth, format)   // block-compressed formats
    : static_cast<size_t>(rectWidth) * bridge_util::getBytesFromFormat(format);
  uint8_t* const dst = static_cast<uint8_t*>(lockedRect.pBits);
  const uint8_t* const src = static_cast<const uint8_t*>(pData) + srcOffset;
  for (uint32_t y = 0; y < rectRows; ++y) {
    memcpy(dst + y * lockedRect.Pitch, src + y * serverRowSize, rectRowBytes);
  }

  DeviceBridge::pop_front();
  return S_OK;
}

RECT Direct3DSurface9_LSS::resolveLockInfoRect(const RECT* const pRect, const D3DSURFACE_DESC& desc) {
  return (pRect != nullptr) ?
    RECT { pRect->left, pRect->top, pRect->right, pRect->bottom } :
    RECT { 0, 0, static_cast<LONG>(desc.Width), static_cast<LONG>(desc.Height) };
}

void* Direct3DSurface9_LSS::getBufPtr(const int pitch, const RECT& rect) {
  const size_t byteOffset = bridge_util::calcImageByteOffset(pitch, rect, m_desc.Format);
  void* const ptr = SharedHeap::getBuf(m_bufferId) + byteOffset;
  return ptr;
}

void Direct3DSurface9_LSS::sendDataToServer(const LockInfo& lockInfo) const {
  const auto [width, height] = getRectDimensions(lockInfo.rect);
  const size_t rowSize = bridge_util::calcRowSize(static_cast<uint32_t>(width), m_desc.Format);
  const size_t numRows = bridge_util::calcStride(static_cast<uint32_t>(height), m_desc.Format);

  // Fix (field): a surface larger than one blob's worth of ring space used to
  // be sent as a single begin_data_blob() and killed the host process with the
  // "data larger than one of the RTX Remix Bridge's buffers" message. Plan a
  // row-aligned split instead. Transfers that already fit keep the historical
  // one-blob wire format, so ordinary textures are byte-identical on the wire.
  bridge_util::TransferChunkPlan plan;
  if (!m_bUseSharedHeap) {
    plan = bridge_util::planTransfer(rowSize, numRows, getUploadChunkLimits());
  }
  if (!m_bUseSharedHeap && !plan.fits) {
    // Not reachable with D3D9's texture size limits (a single row would have
    // to exceed half the ring), logged so a future configuration change is
    // diagnosable instead of silently terminating in the ring handler.
    Logger::err(format_string("sendDataToServer(): one row (%zd bytes) does not fit the "
                              "client data ring; this upload cannot be split.", rowSize));
  }

  if (!m_bUseSharedHeap && plan.chunked) {
    // Multiple commands: the ring cannot carry more than one ring's worth of
    // payload inside a single command, because the server only starts reading
    // a command's data after its header is published.
    const uint8_t* const rowBase = static_cast<const uint8_t*>(lockInfo.lockedRect.pBits);
    const size_t pitch = static_cast<size_t>(lockInfo.lockedRect.Pitch);
    Logger::info(format_string("sendDataToServer(): surface %zux%zu needs %zd bytes, "
                               "which exceeds one data-queue blob; sending %zd parts of up to %zd bytes.",
                               width, height, plan.totalBytes(), plan.chunkCount,
                               plan.rowsPerChunk * rowSize));
    size_t row = 0;
    for (size_t chunk = 0; chunk < plan.chunkCount; ++chunk) {
      const size_t rows = plan.rowsInChunk(chunk);
      const size_t bytes = rows * rowSize;
      UID uid = 0;
      bool sent = false;
      {
        ClientMessage c(Commands::IDirect3DSurface9_UnlockRectChunk, getId());
        uid = c.get_uid();
        c.send_data(sizeof(RECT), &lockInfo.rect);
        c.send_data(lockInfo.flags);
        c.send_data(m_desc.Format);
        c.send_data(rowSize);
        c.send_data(static_cast<uint32_t>(chunk));
        c.send_data(static_cast<uint32_t>(plan.chunkCount));
        if (auto* dst = c.begin_data_blob(bytes)) {
          for (size_t y = 0; y < rows; ++y) {
            memcpy(dst, rowBase + (row + y) * pitch, rowSize);
            dst += rowSize;
          }
          c.end_data_blob();
          sent = true;
        }
      }
      if (!sent) {
        // The bridge stopped mid-transfer (server gone / bridge disabled).
        // The remaining parts cannot be sent; the server closes the lock when
        // the next upload starts.
        Logger::err(format_string("sendDataToServer(): data queue unavailable while sending "
                                  "part %zd of %zd (%zd bytes); abandoning the rest of the upload.",
                                  chunk + 1, plan.chunkCount, bytes));
        break;
      }
      // Wait for the server to APPLY this part before producing the next one.
      // That keeps at most one part of unread data in the ring, so the
      // sequence throttles itself instead of running into the ring's
      // overwrite protection (which cannot make progress mid-transfer).
      static constexpr uint32_t kPartBudgetMs = 5000;
      if (Result::Success != waitForServerCommandBounded<BridgeId::Device>(
              Commands::Bridge_Response, true, uid, kPartBudgetMs)) {
        Logger::err(format_string("sendDataToServer(): no response for part %zd of %zd; "
                                  "abandoning the rest of the upload.",
                                  chunk + 1, plan.chunkCount));
        break;
      }
      const HRESULT partResult = (HRESULT) DeviceBridge::get_data();
      DeviceBridge::pop_front();
      if (FAILED(partResult)) {
        Logger::err(format_string("sendDataToServer(): server rejected part %zd of %zd (0x%08lX); "
                                  "abandoning the rest of the upload.",
                                  chunk + 1, plan.chunkCount, (unsigned long) partResult));
        break;
      }
      row += rows;
    }
    return;
  }

  const Commands::Flags dataFlag = m_bUseSharedHeap ? Commands::FlagBits::DataInSharedHeap : 0;
  {
    ClientMessage c(Commands::IDirect3DSurface9_UnlockRect, getId(), dataFlag);
    c.send_data(sizeof(RECT), &lockInfo.rect);
    c.send_data(lockInfo.flags);
    c.send_data(m_desc.Format);
    if (m_bUseSharedHeap) {
      c.send_data(lockInfo.lockedRect.Pitch);
      c.send_data(lockInfo.bufId);
    } else {
      c.send_data(rowSize);
      if (auto* blobPacketPtr = c.begin_data_blob(plan.totalBytes())) {
        const uint8_t* const rowBase = static_cast<const uint8_t*>(lockInfo.lockedRect.pBits);
        const size_t pitch = static_cast<size_t>(lockInfo.lockedRect.Pitch);
        for (size_t y = 0; y < numRows; ++y) {
          memcpy(blobPacketPtr, rowBase + y * pitch, rowSize);
          blobPacketPtr += rowSize;
        }
        c.end_data_blob();
      }
    }
  }

  if (m_bUseSharedHeap) {
    if (lockInfo.discardBufId != SharedHeap::kInvalidId) {
      SharedHeap::deallocate(lockInfo.discardBufId);
    }
  }
}

bridge_util::TransferChunkLimits Direct3DSurface9_LSS::getUploadChunkLimits() {
  // Usable payload bytes of the client -> server data ring (the ring is sized
  // from clientChannelMemSize and is expressed in 32-bit elements).
  const size_t ringElements = DeviceBridge::getWriterChannel().data->get_total_size();
  return bridge_util::makeUploadChunkLimits(ringElements * sizeof(uint32_t));
}

std::tuple<size_t, size_t> Direct3DSurface9_LSS::getRectDimensions(const RECT& rect) {
  return { rect.right  - rect.left,
           rect.bottom - rect.top  };
}
