// d3d9_compat.cpp -- self-contained D3D9 compatibility regression test (x86, single file).
//
// Purpose: a small, reusable regression suite that drives the real
// IDirect3D9/IDirect3DDevice9 API directly (no BVE, no plugins, no external
// content) to check the resource-management behaviors that a D3D9 replacement
// must reproduce:
//   * CreateTexture level-count and per-level dimension semantics, automatic
//     (Levels=0) and explicit, for power-of-two and non-power-of-two sizes and
//     1xN / Nx1 strips.
//   * Render-target retention (GetRenderTarget) and a camera-monitor-style
//     render-target + depth-stencil swap flow with restore.
//   * GetViewport (x/y/width/height/minZ/maxZ) after render-target
//     switch/restore and after an explicit SetViewport.
//   * Clear / SetTransform / GetTransform round-trips on an offscreen target.
//
// Judgment rule: every case is judged against STOCK D3D9 documented behavior.
// Actual values are always printed, so a diverging implementation can be
// measured case-by-case; divergences are reported, never silently allowed.
//
// Protocol rules (enforced in code):
//   * Output pointers are always initialized to null. On FAILED(hr) they are
//     never dereferenced or released, and the case is judged FAIL.
//   * SetRenderTarget(0, NULL) is never called. Restores always use the
//     original surface saved via GetRenderTarget(0); if that save fails, the
//     case aborts as FAIL instead of restoring through NULL.
//
// Expected level count for Levels=0 / explicit levels:
//   automatic: floor(log2(max(w,h))) + 1
//   explicit : the given value
// Per-level dimensions: max(1, w >> i) x max(1, h >> i) for level i.
//
// ASCII only on purpose.

#ifndef NOMINMAX
#define NOMINMAX
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d9.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <cmath>

static const char* g_case = "?";

static LONG CALLBACK excFilter(EXCEPTION_POINTERS* ep) {
    printf("EXCEPTION 0x%08lX in case [%s] (address 0x%p)\n",
           ep->ExceptionRecord->ExceptionCode, g_case,
           ep->ExceptionRecord->ExceptionAddress);
    fflush(stdout);
    return ExceptionContinueSearch;
}

static const char* hrstr(HRESULT hr) {
    static char buf[32];
    snprintf(buf, sizeof(buf), "0x%08lX", (unsigned long)hr);
    return buf;
}

static bool feq(float a, float b) { return std::fabs(a - b) < 1e-6f; }

// floor(log2(max(w,h))) + 1, the stock automatic level count.
static UINT expectedLevelCount(UINT w, UINT h) {
    UINT m = std::max(w, h);
    UINT n = 1;
    while (m > 1) { m >>= 1; ++n; }
    return n;
}

// Record-only scissor probe: prints the measured scissor rect (or the hr when
// the call fails, in which case the output rect is not dereferenced). Never
// judged -- measurements only, for a later stock-behavior decision.
static void logScissor(IDirect3DDevice9* dev, const char* label, const char* where) {
    RECT rc{};
    HRESULT hr = dev->GetScissorRect(&rc);
    if (SUCCEEDED(hr)) {
        printf("[%s] GetScissorRect(%s) hr=%s rect=(%ld,%ld,%ld,%ld) "
               "[record-only, not judged]\n",
               label, where, hrstr(hr), (long)rc.left, (long)rc.top,
               (long)rc.right, (long)rc.bottom);
    } else {
        printf("[%s] GetScissorRect(%s) hr=%s (output rect not touched on "
               "failure)\n", label, where, hrstr(hr));
    }
    fflush(stdout);
}

static bool vpFull(const D3DVIEWPORT9& vp, UINT w, UINT h) {
    return vp.X == 0 && vp.Y == 0 && vp.Width == w && vp.Height == h &&
           feq(vp.MinZ, 0.0f) && feq(vp.MaxZ, 1.0f);
}

static void setIdentity(D3DMATRIX* m) {
    memset(m, 0, sizeof(*m));
    m->m[0][0] = 1.0f; m->m[1][1] = 1.0f; m->m[2][2] = 1.0f; m->m[3][3] = 1.0f;
}

static bool isIdentity(const D3DMATRIX& m) {
    static const float d[4][4] = {
        {1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}, {0, 0, 0, 1}
    };
    for (int r = 0; r < 4; ++r)
        for (int c = 0; c < 4; ++c)
            if (!feq(m.m[r][c], d[r][c])) return false;
    return true;
}

struct Dev {
    HWND hwnd = nullptr;
    IDirect3D9* api = nullptr;
    IDirect3DDevice9* dev = nullptr;
};

static bool initDev(Dev& d) {
    d.hwnd = CreateWindowA("STATIC", "d3d9-compat", WS_POPUP | WS_VISIBLE,
                           0, 0, 640, 480, nullptr, nullptr,
                           GetModuleHandle(nullptr), nullptr);
    if (!d.hwnd) { printf("FAIL CreateWindow: %lu\n", GetLastError()); return false; }
    d.api = Direct3DCreate9(D3D_SDK_VERSION);
    if (!d.api) { printf("FAIL Direct3DCreate9\n"); return false; }
    D3DPRESENT_PARAMETERS pp{};
    pp.BackBufferWidth = 640;
    pp.BackBufferHeight = 480;
    pp.BackBufferFormat = D3DFMT_X8R8G8B8;
    pp.EnableAutoDepthStencil = TRUE;
    pp.AutoDepthStencilFormat = D3DFMT_D24S8;
    pp.MultiSampleType = D3DMULTISAMPLE_NONE;
    pp.MultiSampleQuality = 0;
    pp.SwapEffect = D3DSWAPEFFECT_DISCARD;
    pp.hDeviceWindow = d.hwnd;
    pp.Windowed = TRUE;
    pp.PresentationInterval = D3DPRESENT_INTERVAL_IMMEDIATE;
    HRESULT hr = d.api->CreateDevice(0, D3DDEVTYPE_HAL, d.hwnd,
                                     D3DCREATE_HARDWARE_VERTEXPROCESSING,
                                     &pp, &d.dev);
    if (FAILED(hr) || !d.dev) {
        printf("FAIL CreateDevice: %s (GetLastError=%lu)\n", hrstr(hr), GetLastError());
        return false;
    }
    printf("device: HAL windowed 640x480 X8R8G8B8 AutoDepthStencil=D24S8 noMSAA "
           "DISCARD IMMEDIATE\n");
    return true;
}

// ---------------------------------------------------------------------------
// Texture creation cases.
// ---------------------------------------------------------------------------

// CreateTexture(RENDERTARGET, A8R8G8B8, DEFAULT) with automatic or explicit
// level count; on success verifies GetLevelCount and every level's dimensions.
static bool textureCreateCase(IDirect3DDevice9* dev, UINT w, UINT h, UINT levels,
                              UINT expect, const char* label) {
    printf("[%s] CreateTexture(%u,%u,Levels=%u,Usage=RENDERTARGET,"
           "Format=A8R8G8B8,Pool=DEFAULT) expectLevels=%u\n",
           label, w, h, levels, expect);
    fflush(stdout);
    IDirect3DTexture9* tex = nullptr;   // NOT touched when hr failed
    HRESULT hr = dev->CreateTexture(w, h, levels, D3DUSAGE_RENDERTARGET,
                                    D3DFMT_A8R8G8B8, D3DPOOL_DEFAULT, &tex,
                                    nullptr);
    printf("[%s] CreateTexture hr=%s\n", label, hrstr(hr));
    fflush(stdout);
    if (FAILED(hr) || tex == nullptr) {
        printf("[%s] FAIL: creation failed; output pointer untouched (protocol); "
               "judged fail\n", label);
        return false;
    }
    UINT count = tex->GetLevelCount();
    printf("[%s] GetLevelCount=%u\n", label, count);
    bool ok = (count == expect);
    if (!ok) printf("[%s] level count MISMATCH (expected %u)\n", label, expect);
    for (UINT i = 0; i < count; ++i) {
        D3DSURFACE_DESC ld{};
        HRESULT hrd = tex->GetLevelDesc(i, &ld);
        const UINT ew = std::max(1u, w >> i);
        const UINT eh = std::max(1u, h >> i);
        const bool okLvl = SUCCEEDED(hrd) && ld.Width == ew && ld.Height == eh;
        if (!okLvl) ok = false;
        printf("[%s] level %u: hr=%s %ux%u expected %ux%u%s\n", label, i,
               hrstr(hrd), ld.Width, ld.Height, ew, eh, okLvl ? "" : " MISMATCH");
    }
    tex->Release();
    return ok;
}

// ---------------------------------------------------------------------------
// Render-target retention.
// ---------------------------------------------------------------------------

static bool caseRtKeep(IDirect3DDevice9* dev) {
    const char* L = "rt-keep";
    IDirect3DSurface9* rt1 = nullptr;   // NOT touched when hr failed
    HRESULT hr = dev->GetRenderTarget(0, &rt1);
    printf("[%s] GetRenderTarget(0) hr=%s orig=%s\n", L, hrstr(hr),
           rt1 ? "non-null" : "null");
    fflush(stdout);
    if (FAILED(hr) || rt1 == nullptr) {
        printf("[%s] FAIL: output pointer untouched on failure (protocol); "
               "judged fail\n", L);
        return false;
    }
    D3DSURFACE_DESC d1{};
    hr = rt1->GetDesc(&d1);
    bool ok = SUCCEEDED(hr) && d1.Width == 640 && d1.Height == 480;
    printf("[%s] desc hr=%s %ux%u fmt=%u (expect 640x480)%s\n", L, hrstr(hr),
           d1.Width, d1.Height, (unsigned)d1.Format, ok ? "" : " MISMATCH");
    fflush(stdout);
    // a second call must agree
    IDirect3DSurface9* rt2 = nullptr;
    hr = dev->GetRenderTarget(0, &rt2);
    bool ok2 = SUCCEEDED(hr) && rt2 != nullptr;
    if (ok2) {
        D3DSURFACE_DESC d2{};
        rt2->GetDesc(&d2);
        ok2 = d2.Width == d1.Width && d2.Height == d1.Height;
    }
    printf("[%s] second GetRenderTarget hr=%s dims-agree=%s\n", L, hrstr(hr),
           ok2 ? "yes" : "no");
    fflush(stdout);
    rt1->Release();
    if (rt2) rt2->Release();
    return ok && ok2;
}

// ---------------------------------------------------------------------------
// Camera-monitor-style flow: save the original RT, create an offscreen RT
// texture, swap in a matching depth-stencil surface, render-target switch,
// viewport/Clear/SetTransform checks, then restore the ORIGINAL surface
// (never NULL). Every step's HRESULT is recorded; the first failure stops the
// flow and is judged fail.
// ---------------------------------------------------------------------------

static bool caseCamFlow(IDirect3DDevice9* dev) {
    const char* L = "cam-flow";
    bool ok = true;

    // step 1: hold the original render target with proper COM ownership.
    IDirect3DSurface9* origRT = nullptr;
    HRESULT hr = dev->GetRenderTarget(0, &origRT);
    printf("[%s] step1 GetRenderTarget(0) hr=%s orig=%s\n", L, hrstr(hr),
           origRT ? "non-null" : "null");
    fflush(stdout);
    if (FAILED(hr) || origRT == nullptr) {
        printf("[%s] STOP step1: cannot hold the original RT; refusing any "
               "NULL-RT0 restore\n", L);
        return false;
    }

    // step 2: current depth-stencil surface + its description (the new DSS
    // follows the current DSS description).
    IDirect3DSurface9* origDS = nullptr;
    D3DSURFACE_DESC dsDesc{};
    hr = dev->GetDepthStencilSurface(&origDS);
    const bool haveDs = origDS != nullptr && SUCCEEDED(origDS->GetDesc(&dsDesc));
    printf("[%s] step2 GetDepthStencilSurface hr=%s desc=%s %ux%u fmt=%u\n", L,
           hrstr(hr), haveDs ? "ok" : "FAILED", dsDesc.Width, dsDesc.Height,
           (unsigned)dsDesc.Format);
    fflush(stdout);
    if (!haveDs) {
        printf("[%s] STOP step2: no current DSS description to follow\n", L);
        origRT->Release();
        return false;
    }

    // step 3: the offscreen target texture (automatic level count).
    IDirect3DTexture9* tex = nullptr;
    hr = dev->CreateTexture(320, 240, 0, D3DUSAGE_RENDERTARGET,
                            D3DFMT_A8R8G8B8, D3DPOOL_DEFAULT, &tex, nullptr);
    printf("[%s] step3 CreateTexture(320,240,Levels=0,RENDERTARGET,A8R8G8B8,"
           "DEFAULT) hr=%s\n", L, hrstr(hr));
    fflush(stdout);
    if (FAILED(hr) || tex == nullptr) {
        printf("[%s] STOP step3: texture creation failed (output pointer "
               "untouched)\n", L);
        origRT->Release();
        if (origDS) origDS->Release();
        return false;
    }
    printf("[%s] step3 GetLevelCount=%u\n", L, tex->GetLevelCount());

    // step 4: new DSS -- size = max(current DSS, 320x240), current description.
    const UINT w = std::max(dsDesc.Width, 320u);
    const UINT h = std::max(dsDesc.Height, 240u);
    IDirect3DSurface9* newDS = nullptr;
    hr = dev->CreateDepthStencilSurface(w, h, dsDesc.Format,
                                        D3DMULTISAMPLE_NONE, 0, FALSE, &newDS,
                                        nullptr);
    printf("[%s] step4 CreateDepthStencilSurface(%ux%u fmt=%u) hr=%s\n", L, w, h,
           (unsigned)dsDesc.Format, hrstr(hr));
    fflush(stdout);
    if (FAILED(hr) || newDS == nullptr) {
        printf("[%s] STOP step4: DSS creation failed (output pointer untouched)\n", L);
        tex->Release();
        origRT->Release();
        if (origDS) origDS->Release();
        return false;
    }

    // step 5: swap the depth-stencil surface.
    hr = dev->SetDepthStencilSurface(newDS);
    printf("[%s] step5 SetDepthStencilSurface(new %ux%u) hr=%s\n", L, w, h,
           hrstr(hr));
    fflush(stdout);
    if (FAILED(hr)) ok = false;

    // step 6: surface level 0 of the texture.
    IDirect3DSurface9* rtSurf = nullptr;
    hr = tex->GetSurfaceLevel(0, &rtSurf);
    printf("[%s] step6 GetSurfaceLevel(0) hr=%s\n", L, hrstr(hr));
    fflush(stdout);
    if (FAILED(hr) || rtSurf == nullptr) {
        printf("[%s] STOP step6: GetSurfaceLevel failed (output pointer "
               "untouched)\n", L);
        newDS->Release();
        tex->Release();
        origRT->Release();
        if (origDS) origDS->Release();
        return false;
    }

    // step 7: render into the texture surface.
    hr = dev->SetRenderTarget(0, rtSurf);
    printf("[%s] step7 SetRenderTarget(0, texSurf) hr=%s\n", L, hrstr(hr));
    fflush(stdout);
    if (FAILED(hr)) ok = false;

    // step 8: viewport right after the switch. Stock behavior: the viewport is
    // reset to the full new target (0,0 320x240 z0..1). Actual values are
    // printed either way so divergence can be measured.
    D3DVIEWPORT9 vp{};
    hr = dev->GetViewport(&vp);
    printf("[%s] step8 GetViewport hr=%s vp=(%u,%u %ux%u z%g..%g)\n", L,
           hrstr(hr), vp.X, vp.Y, vp.Width, vp.Height,
           (double)vp.MinZ, (double)vp.MaxZ);
    fflush(stdout);
    if (FAILED(hr)) {
        ok = false;
    } else if (!vpFull(vp, 320, 240)) {
        ok = false;
        printf("[%s] step8 MISMATCH: expected full new target (0,0 320x240 "
               "z0..1); divergence recorded\n", L);
    }
    logScissor(dev, L, "after RT switch");

    // step 9: Clear TARGET.
    hr = dev->Clear(0, nullptr, D3DCLEAR_TARGET, 0xFF000000, 1.0f, 0);
    printf("[%s] step9 Clear(D3DCLEAR_TARGET, black, 1.0, 0) hr=%s\n", L,
           hrstr(hr));
    fflush(stdout);
    if (FAILED(hr)) ok = false;

    // step 10: view transform identity.
    D3DMATRIX id{};
    setIdentity(&id);
    hr = dev->SetTransform(D3DTS_VIEW, &id);
    printf("[%s] step10 SetTransform(D3DTS_VIEW, identity) hr=%s\n", L, hrstr(hr));
    fflush(stdout);
    if (FAILED(hr)) ok = false;

    // step 11: restore the ORIGINAL render target -- never NULL.
    hr = dev->SetRenderTarget(0, origRT);
    printf("[%s] step11 SetRenderTarget(0, origRT) restore hr=%s\n", L, hrstr(hr));
    fflush(stdout);
    if (FAILED(hr)) ok = false;

    // step 12: viewport after restore. Stock behavior: full back buffer
    // (0,0 640x480 z0..1).
    D3DVIEWPORT9 vp2{};
    hr = dev->GetViewport(&vp2);
    printf("[%s] step12 GetViewport hr=%s vp2=(%u,%u %ux%u z%g..%g)\n", L,
           hrstr(hr), vp2.X, vp2.Y, vp2.Width, vp2.Height,
           (double)vp2.MinZ, (double)vp2.MaxZ);
    fflush(stdout);
    if (FAILED(hr)) {
        ok = false;
    } else if (!vpFull(vp2, 640, 480)) {
        ok = false;
        printf("[%s] step12 MISMATCH: expected full back buffer (0,0 640x480 "
               "z0..1); divergence recorded\n", L);
    }
    logScissor(dev, L, "after restore");

    // cleanup: release held references exactly once each.
    if (rtSurf) rtSurf->Release();
    if (newDS) newDS->Release();   // device keeps its own reference
    if (origDS) origDS->Release();
    origRT->Release();
    tex->Release();
    return ok;
}

// ---------------------------------------------------------------------------
// Same-RT re-bind: binding the very same surface twice, then querying the
// retained target and viewport.
// ---------------------------------------------------------------------------

static bool caseSameRt(IDirect3DDevice9* dev) {
    const char* L = "same-rt";
    bool ok = true;
    IDirect3DSurface9* origRT = nullptr;
    HRESULT hr = dev->GetRenderTarget(0, &origRT);
    if (FAILED(hr) || origRT == nullptr) {
        printf("[%s] STOP: cannot hold the original RT (output pointer "
               "untouched); refusing NULL-RT0 restore\n", L);
        return false;
    }
    IDirect3DTexture9* tex = nullptr;
    hr = dev->CreateTexture(320, 240, 9, D3DUSAGE_RENDERTARGET,
                            D3DFMT_A8R8G8B8, D3DPOOL_DEFAULT, &tex, nullptr);
    printf("[%s] CreateTexture(320,240,Levels=9) hr=%s\n", L, hrstr(hr));
    if (FAILED(hr) || tex == nullptr) {
        printf("[%s] STOP: creation failed (output pointer untouched)\n", L);
        origRT->Release();
        return false;
    }
    IDirect3DSurface9* surf = nullptr;
    hr = tex->GetSurfaceLevel(0, &surf);
    printf("[%s] GetSurfaceLevel(0) hr=%s\n", L, hrstr(hr));
    if (FAILED(hr) || surf == nullptr) {
        printf("[%s] STOP: GetSurfaceLevel failed (output pointer untouched)\n", L);
        tex->Release();
        origRT->Release();
        return false;
    }
    hr = dev->SetRenderTarget(0, surf);
    printf("[%s] first SetRenderTarget(0, texSurf) hr=%s\n", L, hrstr(hr));
    if (FAILED(hr)) ok = false;
    hr = dev->SetRenderTarget(0, surf);   // re-bind the SAME surface
    printf("[%s] second SetRenderTarget(0, same texSurf) hr=%s\n", L, hrstr(hr));
    if (FAILED(hr)) ok = false;
    fflush(stdout);
    IDirect3DSurface9* rt2 = nullptr;
    hr = dev->GetRenderTarget(0, &rt2);
    if (FAILED(hr) || rt2 == nullptr) {
        ok = false;
        printf("[%s] GetRenderTarget after re-bind: hr=%s (output pointer "
               "untouched on failure)\n", L, hrstr(hr));
    } else {
        D3DSURFACE_DESC d2{};
        rt2->GetDesc(&d2);
        printf("[%s] GetRenderTarget desc %ux%u (expect 320x240)\n", L,
               d2.Width, d2.Height);
        if (d2.Width != 320 || d2.Height != 240) ok = false;
        rt2->Release();
    }
    D3DVIEWPORT9 vp{};
    hr = dev->GetViewport(&vp);
    printf("[%s] GetViewport hr=%s vp=(%u,%u %ux%u z%g..%g)\n", L, hrstr(hr),
           vp.X, vp.Y, vp.Width, vp.Height, (double)vp.MinZ, (double)vp.MaxZ);
    if (FAILED(hr) || !vpFull(vp, 320, 240)) {
        ok = false;
        printf("[%s] MISMATCH: expected full target (0,0 320x240 z0..1); "
               "divergence recorded\n", L);
    }
    fflush(stdout);
    logScissor(dev, L, "after same-RT bind");
    hr = dev->SetRenderTarget(0, origRT);   // never NULL
    printf("[%s] restore SetRenderTarget(0, origRT) hr=%s\n", L, hrstr(hr));
    if (FAILED(hr)) ok = false;
    surf->Release();
    tex->Release();
    origRT->Release();
    return ok;
}

// ---------------------------------------------------------------------------
// Explicit non-default viewport read-back, then implicit viewport behavior on
// an RT switch and on restore.
// ---------------------------------------------------------------------------

static bool caseViewportCustom(IDirect3DDevice9* dev) {
    const char* L = "vp-custom";
    bool ok = true;
    IDirect3DSurface9* origRT = nullptr;
    HRESULT hr = dev->GetRenderTarget(0, &origRT);
    if (FAILED(hr) || origRT == nullptr) {
        printf("[%s] STOP: cannot hold the original RT (output pointer "
               "untouched); refusing NULL-RT0 restore\n", L);
        return false;
    }
    D3DVIEWPORT9 sv{};
    sv.X = 10; sv.Y = 20; sv.Width = 300; sv.Height = 200;
    sv.MinZ = 0.25f; sv.MaxZ = 0.75f;
    hr = dev->SetViewport(&sv);
    printf("[%s] SetViewport(10,20,300,200,minZ=0.25,maxZ=0.75) hr=%s\n", L,
           hrstr(hr));
    if (FAILED(hr)) ok = false;
    D3DVIEWPORT9 vp{};
    hr = dev->GetViewport(&vp);
    printf("[%s] GetViewport hr=%s vp=(%u,%u %ux%u z%g..%g) expect exact "
           "read-back\n", L, hrstr(hr), vp.X, vp.Y, vp.Width, vp.Height,
           (double)vp.MinZ, (double)vp.MaxZ);
    fflush(stdout);
    const bool exact = SUCCEEDED(hr) && vp.X == 10 && vp.Y == 20 &&
                       vp.Width == 300 && vp.Height == 200 &&
                       feq(vp.MinZ, 0.25f) && feq(vp.MaxZ, 0.75f);
    if (!exact) { ok = false; printf("[%s] MISMATCH on read-back; divergence recorded\n", L); }
    logScissor(dev, L, "after custom SetViewport");

    // switch to a 320x240 RT: stock resets the viewport to the full new target
    IDirect3DTexture9* tex = nullptr;
    hr = dev->CreateTexture(320, 240, 1, D3DUSAGE_RENDERTARGET,
                            D3DFMT_A8R8G8B8, D3DPOOL_DEFAULT, &tex, nullptr);
    if (FAILED(hr) || tex == nullptr) {
        printf("[%s] STOP: CreateTexture failed (output pointer untouched)\n", L);
        origRT->Release();
        return false;
    }
    IDirect3DSurface9* surf = nullptr;
    hr = tex->GetSurfaceLevel(0, &surf);
    if (FAILED(hr) || surf == nullptr) {
        printf("[%s] STOP: GetSurfaceLevel failed (output pointer untouched)\n", L);
        tex->Release();
        origRT->Release();
        return false;
    }
    hr = dev->SetRenderTarget(0, surf);
    printf("[%s] SetRenderTarget(0, texSurf) hr=%s\n", L, hrstr(hr));
    if (FAILED(hr)) ok = false;
    hr = dev->GetViewport(&vp);
    printf("[%s] GetViewport after switch hr=%s vp=(%u,%u %ux%u z%g..%g)\n", L,
           hrstr(hr), vp.X, vp.Y, vp.Width, vp.Height, (double)vp.MinZ,
           (double)vp.MaxZ);
    if (FAILED(hr) || !vpFull(vp, 320, 240)) {
        ok = false;
        printf("[%s] MISMATCH: expected full new target (0,0 320x240 z0..1); "
               "divergence recorded\n", L);
    }
    fflush(stdout);
    logScissor(dev, L, "after RT switch");
    // restore: never NULL
    hr = dev->SetRenderTarget(0, origRT);
    printf("[%s] restore SetRenderTarget(0, origRT) hr=%s\n", L, hrstr(hr));
    if (FAILED(hr)) ok = false;
    hr = dev->GetViewport(&vp);
    printf("[%s] GetViewport after restore hr=%s vp=(%u,%u %ux%u z%g..%g)\n", L,
           hrstr(hr), vp.X, vp.Y, vp.Width, vp.Height, (double)vp.MinZ,
           (double)vp.MaxZ);
    if (FAILED(hr) || !vpFull(vp, 640, 480)) {
        ok = false;
        printf("[%s] MISMATCH: expected full back buffer (0,0 640x480 z0..1); "
               "divergence recorded\n", L);
    }
    fflush(stdout);
    logScissor(dev, L, "after restore");
    surf->Release();
    tex->Release();
    origRT->Release();
    return ok;
}

// ---------------------------------------------------------------------------
// Sub-level access: GetLevelDesc / GetSurfaceLevel on a mip level > 0 of a
// multi-level render-target texture (metadata only; mip levels above 0 are not
// bound as render targets).
// ---------------------------------------------------------------------------

static bool caseSubLevel(IDirect3DDevice9* dev) {
    const char* L = "sub-level";
    bool ok = true;
    IDirect3DTexture9* tex = nullptr;
    HRESULT hr = dev->CreateTexture(320, 240, 9, D3DUSAGE_RENDERTARGET,
                                    D3DFMT_A8R8G8B8, D3DPOOL_DEFAULT, &tex,
                                    nullptr);
    printf("[%s] CreateTexture(320,240,Levels=9) hr=%s\n", L, hrstr(hr));
    fflush(stdout);
    if (FAILED(hr) || tex == nullptr) {
        printf("[%s] FAIL: creation failed (output pointer untouched)\n", L);
        return false;
    }
    // level 4 of 320x240: max(1,320>>4)=20 x max(1,240>>4)=15
    D3DSURFACE_DESC ld{};
    hr = tex->GetLevelDesc(4, &ld);
    bool okLvl = SUCCEEDED(hr) && ld.Width == 20 && ld.Height == 15;
    printf("[%s] GetLevelDesc(4) hr=%s %ux%u expected 20x15%s\n", L, hrstr(hr),
           ld.Width, ld.Height, okLvl ? "" : " MISMATCH");
    if (!okLvl) ok = false;
    IDirect3DSurface9* s = nullptr;
    hr = tex->GetSurfaceLevel(4, &s);
    printf("[%s] GetSurfaceLevel(4) hr=%s\n", L, hrstr(hr));
    fflush(stdout);
    if (FAILED(hr) || s == nullptr) {
        ok = false;
        printf("[%s] GetSurfaceLevel(4) failed (output pointer untouched)\n", L);
    } else {
        D3DSURFACE_DESC sd{};
        HRESULT hrd = s->GetDesc(&sd);
        const bool okS = SUCCEEDED(hrd) && sd.Width == 20 && sd.Height == 15;
        printf("[%s] surface desc hr=%s %ux%u expected 20x15%s\n", L, hrstr(hrd),
               sd.Width, sd.Height, okS ? "" : " MISMATCH");
        if (!okS) ok = false;
        s->Release();
    }
    tex->Release();
    return ok;
}

// ---------------------------------------------------------------------------
// Clear + SetTransform/GetTransform round-trip on an offscreen target.
// ---------------------------------------------------------------------------

static bool caseClearTransform(IDirect3DDevice9* dev) {
    const char* L = "clear-transform";
    bool ok = true;
    IDirect3DSurface9* origRT = nullptr;
    HRESULT hr = dev->GetRenderTarget(0, &origRT);
    if (FAILED(hr) || origRT == nullptr) {
        printf("[%s] STOP: cannot hold the original RT (output pointer "
               "untouched); refusing NULL-RT0 restore\n", L);
        return false;
    }
    IDirect3DTexture9* tex = nullptr;
    hr = dev->CreateTexture(320, 240, 1, D3DUSAGE_RENDERTARGET,
                            D3DFMT_A8R8G8B8, D3DPOOL_DEFAULT, &tex, nullptr);
    if (FAILED(hr) || tex == nullptr) {
        printf("[%s] STOP: CreateTexture failed (output pointer untouched)\n", L);
        origRT->Release();
        return false;
    }
    IDirect3DSurface9* surf = nullptr;
    hr = tex->GetSurfaceLevel(0, &surf);
    if (FAILED(hr) || surf == nullptr) {
        printf("[%s] STOP: GetSurfaceLevel failed (output pointer untouched)\n", L);
        tex->Release();
        origRT->Release();
        return false;
    }
    hr = dev->SetRenderTarget(0, surf);
    printf("[%s] SetRenderTarget(0, texSurf) hr=%s\n", L, hrstr(hr));
    if (FAILED(hr)) ok = false;

    hr = dev->Clear(0, nullptr, D3DCLEAR_TARGET, 0xFF000000, 1.0f, 0);
    printf("[%s] Clear(D3DCLEAR_TARGET, black, 1.0, 0) hr=%s\n", L, hrstr(hr));
    if (FAILED(hr)) ok = false;

    D3DMATRIX id{};
    setIdentity(&id);
    hr = dev->SetTransform(D3DTS_VIEW, &id);
    printf("[%s] SetTransform(D3DTS_VIEW, identity) hr=%s\n", L, hrstr(hr));
    if (FAILED(hr)) ok = false;
    hr = dev->SetTransform(D3DTS_PROJECTION, &id);
    printf("[%s] SetTransform(D3DTS_PROJECTION, identity) hr=%s\n", L, hrstr(hr));
    if (FAILED(hr)) ok = false;

    D3DMATRIX rb{};
    hr = dev->GetTransform(D3DTS_VIEW, &rb);
    const bool okV = SUCCEEDED(hr) && isIdentity(rb);
    printf("[%s] GetTransform(D3DTS_VIEW) hr=%s identity=%s\n", L, hrstr(hr),
           okV ? "yes" : "no");
    if (!okV) ok = false;
    hr = dev->GetTransform(D3DTS_PROJECTION, &rb);
    const bool okP = SUCCEEDED(hr) && isIdentity(rb);
    printf("[%s] GetTransform(D3DTS_PROJECTION) hr=%s identity=%s\n", L,
           hrstr(hr), okP ? "yes" : "no");
    if (!okP) ok = false;
    fflush(stdout);

    hr = dev->SetRenderTarget(0, origRT);   // never NULL
    printf("[%s] restore SetRenderTarget(0, origRT) hr=%s\n", L, hrstr(hr));
    if (FAILED(hr)) ok = false;
    surf->Release();
    tex->Release();
    origRT->Release();
    return ok;
}

// ---------------------------------------------------------------------------
// main
// ---------------------------------------------------------------------------

static int g_total = 0;
static int g_failed = 0;

#define RUN(id, expr)                                                        \
    do {                                                                    \
        g_case = id;                                                       \
        ++g_total;                                                         \
        bool ok_ = (expr);                                                 \
        if (!ok_) ++g_failed;                                              \
        printf("RESULT %s %s\n", id, ok_ ? "PASS" : "FAIL");              \
        fflush(stdout);                                                   \
    } while (0)

int main() {
    setvbuf(stdout, nullptr, _IONBF, 0);
    SetUnhandledExceptionFilter(excFilter);

    // Record the actually loaded d3d9 module (load-path evidence; the runner
    // gates this against the expected stock/system or staged-client path).
    char path[MAX_PATH]{};
    HMODULE dll = GetModuleHandleA("d3d9.dll");
    if (!dll || GetModuleFileNameA(dll, path, MAX_PATH) >= MAX_PATH) {
        printf("FAIL: cannot resolve loaded d3d9.dll\n");
        return 1;
    }
    printf("LOADEDDLL %s\n", path);

    Dev d{};
    if (!initDev(d)) {
        printf("SUMMARY cases=0 pass=0 fail=1\n");
        printf("VERDICT HAS-FAILURES\n");
        return 1;
    }

    // texture creation: automatic and explicit level counts
    RUN("tex-p2-256",     textureCreateCase(d.dev, 256, 256, 0, expectedLevelCount(256, 256), "tex-p2-256"));
    RUN("tex-np-320x240", textureCreateCase(d.dev, 320, 240, 0, expectedLevelCount(320, 240), "tex-np-320x240"));
    RUN("tex-np-240x320", textureCreateCase(d.dev, 240, 320, 0, expectedLevelCount(240, 320), "tex-np-240x320"));
    RUN("tex-strip-1x64", textureCreateCase(d.dev, 1, 64, 0, expectedLevelCount(1, 64), "tex-strip-1x64"));
    RUN("tex-strip-64x1", textureCreateCase(d.dev, 64, 1, 0, expectedLevelCount(64, 1), "tex-strip-64x1"));
    RUN("tex-1x1",        textureCreateCase(d.dev, 1, 1, 0, 1, "tex-1x1"));
    RUN("tex-pre-p2-511", textureCreateCase(d.dev, 511, 511, 0, expectedLevelCount(511, 511), "tex-pre-p2-511"));
    RUN("tex-post-p2-512", textureCreateCase(d.dev, 512, 512, 0, expectedLevelCount(512, 512), "tex-post-p2-512"));
    RUN("tex-exp-1",      textureCreateCase(d.dev, 320, 240, 1, 1, "tex-exp-1"));
    RUN("tex-exp-9",      textureCreateCase(d.dev, 320, 240, 9, 9, "tex-exp-9"));

    // state / flow cases
    RUN("rt-keep",         caseRtKeep(d.dev));
    RUN("cam-flow",        caseCamFlow(d.dev));
    RUN("same-rt",         caseSameRt(d.dev));
    RUN("vp-custom",       caseViewportCustom(d.dev));
    RUN("sub-level",       caseSubLevel(d.dev));
    RUN("clear-transform", caseClearTransform(d.dev));

    if (d.dev) d.dev->Release();
    if (d.api) d.api->Release();
    DestroyWindow(d.hwnd);

    printf("SUMMARY cases=%d pass=%d fail=%d\n", g_total, g_total - g_failed, g_failed);
    printf("VERDICT %s\n", g_failed == 0 ? "ALL-PASS" : "HAS-FAILURES");
    fflush(stdout);
    return g_failed == 0 ? 0 : 1;
}