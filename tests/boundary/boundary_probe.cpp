// boundary_probe.cpp — x86. Transfer-size boundary tests for the queryfix4
// DrawIndexedPrimitiveUP MinIndex fix. Runs against the FIXED client only
// (the rejection behaviour exists only there; stock d3d9 would read out of
// bounds on the oversized cases, so they are not run under system).
//
// Cases (D3DPT_TRIANGLELIST, FVF XYZ|NORMAL|TEX1=0x112, stride 32 unless noted):
//   B0  baseline normal draw (S1A-shaped: array[8]=4 dummy+square, min=4 num=4)
//   B1  vertex-span overflow rejection: min=0x10000000 num=0x20 -> span*32 >
//       UINT32_MAX. Expect D3DERR_INVALIDCALL, nothing drawn, small dummy arrays
//       (a post-check read would AV, so surviving proves pre-read rejection).
//   B1b normal draw after B1 -> must render (rejection must not corrupt queue)
//   B2  PrimitiveCount overflow guard: prim=0x60000000 > (UINT32_MAX-2)/3 ->
//       rejected BEFORE GetIndexCount (whose count*3 would overflow 32-bit).
//   B2b normal draw after B2 -> must render
//   B3  ring-capacity rejection: min=0x400000 num=0x10 stride=32 -> bytes
//       0x8000200 (134MB) fits UINT32 but required DWORDs (~33.5M) exceed the
//       writer ring (get_total_size(), ~25.1M DWORDs). Expect INVALIDCALL.
//   B3b normal draw after B3 -> must render
//   B4  large VALID transfer: 200000-vert array (6.4MB < ring), square at tail
//       entries 199996..199999, INDEX32 abs idx, min=199996 num=4 -> accepted,
//       transferred, must render the square (end-to-end scale proof).
// Per rejection case: expect hr=D3DERR_INVALIDCALL (0x8876086C) AND empty RT.
// Per render case: expect square bbox (300,150)-(420,270) within TOL.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d9.h>
#include <stdio.h>
#include <string.h>

#define RT_W 640
#define RT_H 480
#define STRIDE32 32
#define VFV32 (D3DFVF_XYZ | D3DFVF_NORMAL | D3DFVF_TEX1)
#define D3DERR_INVALIDCALL_HR 0x8876086Cu

struct V32 { float x, y, z; float nx, ny, nz; float u, v; };

static void pump() { MSG m; while (PeekMessage(&m, nullptr, 0, 0, PM_REMOVE)) { TranslateMessage(&m); DispatchMessage(&m); } }

static void SetOrthoLH(IDirect3DDevice9* dev, float w, float h) {
    D3DMATRIX m; ZeroMemory(&m, sizeof(m));
    const float zn = -1000.0f, zf = 1000.0f;
    m._11 = 2.0f / w; m._22 = -2.0f / h; m._33 = 1.0f / (zf - zn);
    m._41 = -1.0f; m._42 = 1.0f; m._43 = -zn / (zf - zn); m._44 = 1.0f;
    dev->SetTransform(D3DTS_PROJECTION, &m);
}

struct MRes { int l, t, r, b, n; bool ok; char fail[128]; };
static void Measure(IDirect3DDevice9* dev, IDirect3DSurface9* src, MRes& mr) {
    mr.l = mr.t = 0; mr.r = mr.b = -1; mr.n = 0; mr.ok = false; mr.fail[0] = 0;
    IDirect3DSurface9* sys = nullptr; D3DSURFACE_DESC d; src->GetDesc(&d);
    HRESULT hr = dev->CreateOffscreenPlainSurface(d.Width, d.Height, d.Format, D3DPOOL_SYSTEMMEM, &sys, nullptr);
    if (FAILED(hr) || !sys) { snprintf(mr.fail, sizeof(mr.fail), "CreateOffscreenPlainSurface hr=0x%08X", (unsigned)hr); return; }
    hr = dev->GetRenderTargetData(src, sys);
    if (FAILED(hr)) { snprintf(mr.fail, sizeof(mr.fail), "GetRenderTargetData hr=0x%08X", (unsigned)hr); sys->Release(); return; }
    D3DLOCKED_RECT lr; hr = sys->LockRect(&lr, nullptr, 0);
    if (FAILED(hr)) { snprintf(mr.fail, sizeof(mr.fail), "LockRect hr=0x%08X", (unsigned)hr); sys->Release(); return; }
    for (UINT y = 0; y < d.Height; ++y) {
        const DWORD* row = (const DWORD*)((const BYTE*)lr.pBits + (size_t)y * lr.Pitch);
        for (UINT x = 0; x < d.Width; ++x) {
            DWORD px = row[x] & 0x00FFFFFFu; if (px == 0) continue;
            if (mr.r < 0) { mr.l = mr.r = (int)x; mr.t = mr.b = (int)y; }
            else { if ((int)x < mr.l) mr.l = (int)x; if ((int)x > mr.r) mr.r = (int)x; if ((int)y < mr.t) mr.t = (int)y; if ((int)y > mr.b) mr.b = (int)y; }
            mr.n++;
        }
    }
    sys->UnlockRect(); sys->Release(); mr.ok = true;
}

// square verts at entries base..base+3: (300,150),(420,150),(300,270),(420,270)
static void SetSquare(V32* v, int base) {
    v[base + 0].x = 300; v[base + 0].y = 150;
    v[base + 1].x = 420; v[base + 1].y = 150;
    v[base + 2].x = 300; v[base + 2].y = 270;
    v[base + 3].x = 420; v[base + 3].y = 270;
}
static const int kExpSquare[4] = { 300, 150, 420, 270 };

// Render case: draw + expect square bbox within TOL. Returns true on PASS.
static bool RenderCase(IDirect3DDevice9* dev, IDirect3DSurface9* tgt, const char* name,
                       UINT minIdx, UINT numVerts, UINT primCount,
                       const void* idxData, D3DFORMAT idxFmt, const V32* verts) {
    dev->SetStreamSource(0, nullptr, 0, 0);
    dev->SetFVF(VFV32);
    dev->Clear(0, nullptr, D3DCLEAR_TARGET, 0x00000000, 1.0f, 0);
    dev->BeginScene();
    HRESULT hr = dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, minIdx, numVerts, primCount,
                                            idxData, idxFmt, verts, STRIDE32);
    dev->EndScene();
    MRes mr; Measure(dev, tgt, mr);
    if (!mr.ok) { printf("%s RESULT: FAIL (measure: %s)\n", name, mr.fail); return false; }
    const int TOL = 4;
    bool pass = SUCCEEDED(hr) && mr.r >= 0
        && mr.l >= kExpSquare[0] - TOL && mr.r <= kExpSquare[2] + TOL
        && mr.t >= kExpSquare[1] - TOL && mr.b <= kExpSquare[3] + TOL;
    printf("%s MEASURED: hr=0x%08X bbox=(%d,%d,%d,%d) n=%d EXPECTED=(%d,%d,%d,%d)\n",
        name, (unsigned)hr, mr.l, mr.t, mr.r, mr.b, mr.n, kExpSquare[0], kExpSquare[1], kExpSquare[2], kExpSquare[3]);
    printf("%s RESULT: %s\n", name, pass ? "PASS" : "FAIL");
    return pass;
}

// Rejection case: expect D3DERR_INVALIDCALL and an empty RT afterwards.
static bool RejectCase(IDirect3DDevice9* dev, IDirect3DSurface9* tgt, const char* name,
                       UINT minIdx, UINT numVerts, UINT primCount,
                       const void* idxData, D3DFORMAT idxFmt, const V32* verts) {
    dev->SetStreamSource(0, nullptr, 0, 0);
    dev->SetFVF(VFV32);
    dev->Clear(0, nullptr, D3DCLEAR_TARGET, 0x00000000, 1.0f, 0);
    dev->BeginScene();
    HRESULT hr = dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, minIdx, numVerts, primCount,
                                            idxData, idxFmt, verts, STRIDE32);
    dev->EndScene();
    MRes mr; Measure(dev, tgt, mr);
    bool hrOk = (hr == D3DERR_INVALIDCALL_HR);
    bool rtOk = mr.ok && mr.n == 0;
    printf("%s REJECT: hr=0x%08X (expect 0x8876086C: %s) rtEmpty=%s n=%d\n",
        name, (unsigned)hr, hrOk ? "OK" : "BAD", rtOk ? "yes" : "no", mr.n);
    printf("%s RESULT: %s\n", name, (hrOk && rtOk) ? "PASS" : "FAIL");
    return hrOk && rtOk;
}

int main() {
    setvbuf(stdout, nullptr, _IONBF, 0);
    char path[MAX_PATH] = {0};
    HMODULE m = GetModuleHandleA("d3d9.dll");
    if (m) GetModuleFileNameA(m, path, MAX_PATH);
    printf("boundary_probe (queryfix4 MinIndex fix)\n");
    printf("loaded d3d9.dll: %s\n", path[0] ? path : "(none)");

    // Test-only guard (ABORT before any oversized case): the loaded d3d9.dll MUST be the
    // staged test copy sitting in this probe's own directory (the runner stages
    // boundary_probe.exe + d3d9.dll together in the run dir). The rejection behaviour exists
    // only in the fixed client; a stock / other-generation d3d9.dll must NOT be exercised.
    // This was display-only before; it now aborts when the loaded module is not the copy.
    {
        char exePath[MAX_PATH] = {0};
        GetModuleFileNameA(nullptr, exePath, MAX_PATH);            // this probe's exe path
        char exeDir[MAX_PATH] = {0};
        strcpy_s(exeDir, exePath);
        char* bs = strrchr(exeDir, '\\');
        if (bs) *bs = '\0';                                        // exeDir = probe directory
        char expected[MAX_PATH] = {0};
        sprintf_s(expected, "%s\\d3d9.dll", exeDir);               // the staged test copy path
        if (!path[0] || _stricmp(path, expected) != 0) {
            printf("ABORT: loaded d3d9.dll is NOT the staged test copy\n");
            printf("  loaded : %s\n", path[0] ? path : "(none)");
            printf("  expect : %s\n", expected);
            printf("RESULT: GUARD-FAIL (wrong d3d9.dll) -- aborting before oversized cases\n");
            return 3;
        }
        printf("guard OK: loaded d3d9.dll is the staged test copy\n");
    }

    WNDCLASSA wc; ZeroMemory(&wc, sizeof(wc));
    wc.lpfnWndProc = DefWindowProcA; wc.hCursor = LoadCursorA(nullptr, IDC_ARROW);
    wc.hInstance = GetModuleHandleA(nullptr); wc.lpszClassName = "boundaryprobe";
    RegisterClassA(&wc);
    RECT wr = {0, 0, RT_W, RT_H}; AdjustWindowRectEx(&wr, WS_OVERLAPPEDWINDOW, FALSE, 0);
    HWND hwnd = CreateWindowExA(0, "boundaryprobe", "boundaryprobe", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
        50, 50, wr.right - wr.left, wr.bottom - wr.top, nullptr, nullptr, wc.hInstance, nullptr);
    if (!hwnd) { printf("FAIL CreateWindowExA err=%lu\n", (unsigned)GetLastError()); return 1; }
    pump();

    IDirect3D9* d3d = Direct3DCreate9(D3D_SDK_VERSION);
    if (!d3d) { printf("FAIL Direct3DCreate9 err=%lu\n", (unsigned)GetLastError()); DestroyWindow(hwnd); return 1; }
    D3DPRESENT_PARAMETERS pp; ZeroMemory(&pp, sizeof(pp));
    pp.BackBufferWidth = RT_W; pp.BackBufferHeight = RT_H; pp.BackBufferFormat = D3DFMT_X8R8G8B8;
    pp.BackBufferCount = 1; pp.MultiSampleType = D3DMULTISAMPLE_NONE; pp.SwapEffect = D3DSWAPEFFECT_DISCARD;
    pp.hDeviceWindow = hwnd; pp.Windowed = TRUE; pp.EnableAutoDepthStencil = FALSE;
    IDirect3DDevice9* dev = nullptr;
    HRESULT hr = d3d->CreateDevice(0, D3DDEVTYPE_HAL, hwnd, D3DCREATE_HARDWARE_VERTEXPROCESSING, &pp, &dev);
    printf("CreateDevice hr=0x%08X\n", (unsigned)hr);
    if (FAILED(hr) || !dev) { printf("RESULT: CreateDevice FAILED\n"); if (dev) dev->Release(); d3d->Release(); DestroyWindow(hwnd); return 1; }

    IDirect3DSurface9* target = nullptr;
    IDirect3DTexture9* rtTex = nullptr;
    hr = dev->CreateTexture(RT_W, RT_H, 1, D3DUSAGE_RENDERTARGET, D3DFMT_X8R8G8B8, D3DPOOL_DEFAULT, &rtTex, nullptr);
    if (SUCCEEDED(hr) && rtTex) {
        hr = rtTex->GetSurfaceLevel(0, &target);
        if (SUCCEEDED(hr) && target) {
            hr = dev->SetRenderTarget(0, target);
            if (SUCCEEDED(hr)) printf("render target: offscreen RT texture %dx%d\n", RT_W, RT_H);
            else { printf("WARNING: SetRenderTarget(RT) hr=0x%08X - falling back to back buffer\n", (unsigned)hr); target->Release(); target = nullptr; }
        }
    }
    if (!target) {
        hr = dev->GetBackBuffer(0, 0, D3DBACKBUFFER_TYPE_MONO, &target);
        printf("render target: back buffer (GetBackBuffer hr=0x%08X)\n", (unsigned)hr);
        if (FAILED(hr) || !target) { printf("RESULT: no render target\n"); dev->Release(); d3d->Release(); DestroyWindow(hwnd); return 1; }
    }
    dev->SetRenderState(D3DRS_LIGHTING, FALSE);
    dev->SetRenderState(D3DRS_ZENABLE, 0);
    dev->SetRenderState(D3DRS_CULLMODE, D3DCULL_NONE);
    dev->SetRenderState(D3DRS_FILLMODE, D3DFILL_SOLID);
    dev->SetRenderState(D3DRS_ALPHABLENDENABLE, FALSE);
    dev->SetRenderState(D3DRS_SCISSORTESTENABLE, FALSE);
    dev->SetIndices(nullptr);
    SetOrthoLH(dev, (float)RT_W, (float)RT_H);

    bool allPass = true;

    // ---- B0: baseline normal draw ----
    {
        V32 v[8] = {};
        v[0].x=40; v[0].y=40; v[1].x=120; v[1].y=40; v[2].x=40; v[2].y=120; v[3].x=120; v[3].y=120;
        SetSquare(v, 4);
        WORD idx[6] = {4,5,6, 6,5,7};
        allPass &= RenderCase(dev, target, "B0", 4, 4, 2, idx, D3DFMT_INDEX16, v);
    }
    // ---- B1: vertex-span overflow rejection (span*stride > UINT32_MAX) ----
    {
        V32 v[8] = {}; // small dummy: any post-check read of span*stride would AV
        v[0].x = 10000; v[0].y = 10000;
        WORD idx[18] = {};
        allPass &= RejectCase(dev, target, "B1", 0x10000000u, 0x20, 6, idx, D3DFMT_INDEX16, v);
    }
    // ---- B1b: normal draw after rejection ----
    {
        V32 v[8] = {};
        v[0].x=40; v[0].y=40; v[1].x=120; v[1].y=40; v[2].x=40; v[2].y=120; v[3].x=120; v[3].y=120;
        SetSquare(v, 4);
        WORD idx[6] = {4,5,6, 6,5,7};
        allPass &= RenderCase(dev, target, "B1b", 4, 4, 2, idx, D3DFMT_INDEX16, v);
    }
    // ---- B2: PrimitiveCount overflow guard (> (UINT32_MAX-2)/3) ----
    {
        V32 v[8] = {};
        v[0].x = 10000; v[0].y = 10000;
        WORD idx[3] = {0,1,2};
        allPass &= RejectCase(dev, target, "B2", 0, 0, 0x60000000u, idx, D3DFMT_INDEX16, v);
    }
    // ---- B2b: normal draw after rejection ----
    {
        V32 v[8] = {};
        v[0].x=40; v[0].y=40; v[1].x=120; v[1].y=40; v[2].x=40; v[2].y=120; v[3].x=120; v[3].y=120;
        SetSquare(v, 4);
        WORD idx[6] = {4,5,6, 6,5,7};
        allPass &= RenderCase(dev, target, "B2b", 4, 4, 2, idx, D3DFMT_INDEX16, v);
    }
    // ---- B3: ring-capacity rejection (134MB bytes fit UINT32 but exceed ring) ----
    {
        V32 v[8] = {};
        v[0].x = 10000; v[0].y = 10000;
        WORD idx[18] = {};
        allPass &= RejectCase(dev, target, "B3", 0x400000u, 0x10, 6, idx, D3DFMT_INDEX16, v);
    }
    // ---- B3b: normal draw after rejection ----
    {
        V32 v[8] = {};
        v[0].x=40; v[0].y=40; v[1].x=120; v[1].y=40; v[2].x=40; v[2].y=120; v[3].x=120; v[3].y=120;
        SetSquare(v, 4);
        WORD idx[6] = {4,5,6, 6,5,7};
        allPass &= RenderCase(dev, target, "B3b", 4, 4, 2, idx, D3DFMT_INDEX16, v);
    }
    // ---- B4: large VALID transfer (200000 verts = 6.4MB < ring), square at tail ----
    {
        const int N = 200000;
        V32* v = (V32*)malloc((size_t)N * sizeof(V32));
        if (!v) { printf("B4 RESULT: FAIL (malloc)\n"); allPass = false; }
        else {
            memset(v, 0, (size_t)N * sizeof(V32));
            for (int i = 0; i < N; ++i) { v[i].x = 10000; v[i].y = 10000; } // unreferenced dummies offscreen
            SetSquare(v, N - 4); // entries 199996..199999
            DWORD idx[6] = { 199996, 199997, 199998, 199998, 199997, 199999 }; // INDEX32 (values > 65535)
            allPass &= RenderCase(dev, target, "B4", N - 4, 4, 2, idx, D3DFMT_INDEX32, v);
            free(v);
        }
    }

    if (rtTex) rtTex->Release();
    if (target) target->Release();
    dev->Release(); d3d->Release(); DestroyWindow(hwnd);
    printf("RESULT: %s\n", allPass ? "ALL-PASS" : "FAIL");
    return allPass ? 0 : 2;
}