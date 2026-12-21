/*
 * Copyright (c) 2022-2024, NVIDIA CORPORATION. All rights reserved.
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

// Queryfix gen2: D3DPRESENT_PARAMETERS wire conversion between the x86 client
// proxy and the x64 bridge server.
//
// The client (x86 build) and the server (x64 build) exchange the presentation
// parameters as the x86 D3DPRESENT_PARAMETERS layout: 14 DWORD fields, 56
// bytes. The only field whose size differs between the two architectures is
// HWND hDeviceWindow (4 bytes in the x86 struct, 8 bytes in the x64 struct);
// every other field (UINT/DWORD/BOOL/enums) is 4 bytes on both. Valid
// user-mode HWNDs have a zero upper 32 bits, so the wire layout stores the
// handle truncated to 32 bits and the receiver zero-extends it.
//
// PROTOCOL NOTE (queryfix gen2 pair only): the server additionally RETURNS
// the resolved D3DPRESENT_PARAMETERS (the values the real runtime settled on
// for its in/out parameter) with a successful CreateDevice/CreateDeviceEx/
// Reset/ResetEx response, so the client can mirror stock d3d9's in/out
// behaviour and write the resolved values back to the application. Do not
// mix with older peers - the response item count differs on success.

#include <d3d9.h>

namespace bridge_util {

// Number of DWORD fields in the wire layout (x86 D3DPRESENT_PARAMETERS).
// Plain constexpr (not inline constexpr): the unit-test build uses the MSVC
// default C++14, where inline variables are unavailable; const-at-namespace-
// scope has internal linkage, so this is safe in a header included by
// multiple translation units.
constexpr uint32_t kPresParamRawDWords = 14;
// Byte size of the wire layout.
constexpr uint32_t kPresParamRawBytes = kPresParamRawDWords * sizeof(uint32_t);

// Index of each field inside the 14-DWORD wire layout (x86 struct order).
enum PresParamRawIndex : uint32_t {
  kPresParamRaw_BackBufferWidth = 0,
  kPresParamRaw_BackBufferHeight = 1,
  kPresParamRaw_BackBufferFormat = 2,
  kPresParamRaw_BackBufferCount = 3,
  kPresParamRaw_MultiSampleType = 4,
  kPresParamRaw_MultiSampleQuality = 5,
  kPresParamRaw_SwapEffect = 6,
  kPresParamRaw_hDeviceWindow = 7, // 32-bit truncated HWND
  kPresParamRaw_Windowed = 8,
  kPresParamRaw_EnableAutoDepthStencil = 9,
  kPresParamRaw_AutoDepthStencilFormat = 10,
  kPresParamRaw_Flags = 11,
  kPresParamRaw_FullScreen_RefreshRateInHz = 12,
  kPresParamRaw_PresentationInterval = 13,
};

// Pack an (x64 or x86) D3DPRESENT_PARAMETERS into the 14-DWORD wire layout.
// hDeviceWindow is truncated to 32 bits (valid user-mode handles have a zero
// upper half, so no information is lost for real windows). BOOL fields keep
// their bit pattern.
inline void presParamPackToRaw(const D3DPRESENT_PARAMETERS& p,
                               uint32_t out[kPresParamRawDWords]) {
  out[kPresParamRaw_BackBufferWidth] = p.BackBufferWidth;
  out[kPresParamRaw_BackBufferHeight] = p.BackBufferHeight;
  out[kPresParamRaw_BackBufferFormat] = static_cast<uint32_t>(p.BackBufferFormat);
  out[kPresParamRaw_BackBufferCount] = p.BackBufferCount;
  out[kPresParamRaw_MultiSampleType] = static_cast<uint32_t>(p.MultiSampleType);
  out[kPresParamRaw_MultiSampleQuality] = p.MultiSampleQuality;
  out[kPresParamRaw_SwapEffect] = static_cast<uint32_t>(p.SwapEffect);
  out[kPresParamRaw_hDeviceWindow] = static_cast<uint32_t>(reinterpret_cast<uintptr_t>(p.hDeviceWindow));
  out[kPresParamRaw_Windowed] = static_cast<uint32_t>(p.Windowed);
  out[kPresParamRaw_EnableAutoDepthStencil] = static_cast<uint32_t>(p.EnableAutoDepthStencil);
  out[kPresParamRaw_AutoDepthStencilFormat] = static_cast<uint32_t>(p.AutoDepthStencilFormat);
  out[kPresParamRaw_Flags] = p.Flags;
  out[kPresParamRaw_FullScreen_RefreshRateInHz] = p.FullScreen_RefreshRateInHz;
  out[kPresParamRaw_PresentationInterval] = p.PresentationInterval;
}

// Unpack the 14-DWORD wire layout into a D3DPRESENT_PARAMETERS. The truncated
// 32-bit handle is zero-extended to HWND (correct for valid user-mode
// windows). Field-by-field, so it is safe on both x86 and x64 builds.
inline void presParamUnpackFromRaw(const uint32_t in[kPresParamRawDWords],
                                   D3DPRESENT_PARAMETERS& p) {
  p.BackBufferWidth = in[kPresParamRaw_BackBufferWidth];
  p.BackBufferHeight = in[kPresParamRaw_BackBufferHeight];
  p.BackBufferFormat = static_cast<D3DFORMAT>(in[kPresParamRaw_BackBufferFormat]);
  p.BackBufferCount = in[kPresParamRaw_BackBufferCount];
  p.MultiSampleType = static_cast<D3DMULTISAMPLE_TYPE>(in[kPresParamRaw_MultiSampleType]);
  p.MultiSampleQuality = in[kPresParamRaw_MultiSampleQuality];
  p.SwapEffect = static_cast<D3DSWAPEFFECT>(in[kPresParamRaw_SwapEffect]);
  p.hDeviceWindow = reinterpret_cast<HWND>(static_cast<uintptr_t>(in[kPresParamRaw_hDeviceWindow]));
  p.Windowed = static_cast<BOOL>(in[kPresParamRaw_Windowed]);
  p.EnableAutoDepthStencil = static_cast<BOOL>(in[kPresParamRaw_EnableAutoDepthStencil]);
  p.AutoDepthStencilFormat = static_cast<D3DFORMAT>(in[kPresParamRaw_AutoDepthStencilFormat]);
  p.Flags = in[kPresParamRaw_Flags];
  p.FullScreen_RefreshRateInHz = in[kPresParamRaw_FullScreen_RefreshRateInHz];
  p.PresentationInterval = in[kPresParamRaw_PresentationInterval];
}

} // namespace bridge_util