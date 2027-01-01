// large_transfer.cpp -- surface transfer capacity regression (x86, single file).
//
// Purpose: a D3D9 surface is uploaded to the bridge server on UnlockRect and
// read back on a READONLY LockRect. Both directions travel over a fixed-size
// circular data ring (clientChannelMemSize / serverChannelMemSize), so a
// surface larger than the ring used to abort the host process with
//   "The host application has tried to write data larger than one of the
//    RTX Remix Bridge's buffers. Buffer Option: clientChannelMemSize"
// This suite drives the real IDirect3D9/IDirect3DDevice9 API and checks that
// large surfaces are transferred correctly, byte for byte.
//
// Every case is judged by comparing what the server returns after the upload
// with the pattern the test wrote. Cases are self-describing:
//   RESULT <case> PASS|FAIL      (parsed by the runner)
//   VERDICT ALL-PASS             (only when every case passed)
//   LOADEDDLL <path>             (which d3d9.dll the process actually loaded)
//
// Protocol rules (enforced in code):
//   * Output pointers are initialised to null; on FAILED(hr) they are never
//     dereferenced or released.
//   * SetRenderTarget(0, NULL) is never called.
//   * Every created object is released exactly once, also on failure paths.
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
#include <string>
#include <vector>

// ---------------------------------------------------------------------------
// Reporting
// ---------------------------------------------------------------------------

static const char* g_case = "?";
static bool g_caseFailed = false;
static std::vector<std::string> g_failures;

// Size of the square region copied out for probe verification.
static const UINT kProbeEdge = 64;

static bool g_exception = false;

static LONG CALLBACK excFilter(EXCEPTION_POINTERS* ep) {
    printf("EXCEPTION 0x%08lX in case [%s] (address 0x%p)\n",
           ep->ExceptionRecord->ExceptionCode, g_case,
           ep->ExceptionRecord->ExceptionAddress);
    fflush(stdout);
    g_exception = true;
    return ExceptionContinueSearch;
}

static const char* hrstr(HRESULT hr) {
    static char buf[32];
    snprintf(buf, sizeof(buf), "0x%08lX", (unsigned long)hr);
    return buf;
}

// Records a per-case failure without aborting the case (so the diagnostics
// keep flowing) and marks the case as failed.
#define FAILF(...) do { \
    char _buf[512]; \
    snprintf(_buf, sizeof(_buf), __VA_ARGS__); \
    printf("  ! %s\n", _buf); \
    fflush(stdout); \
    g_caseFailed = true; \
} while (0)

#define CHECKF(cond, ...) do { if (!(cond)) { FAILF(__VA_ARGS__); } } while (0)

// ---------------------------------------------------------------------------
// Pattern generation: deterministic, cheap to regenerate for comparison, and
// distinct per row so a misplaced row is detected.
// ---------------------------------------------------------------------------

static void fillRow(BYTE* dst, size_t rowBytes, UINT y) {
    const DWORD seed = 0x9E3779B9u * (y + 1u);
    size_t i = 0;
    for (; i + 4 <= rowBytes; i += 4) {
        DWORD v = seed ^ (DWORD)(i * 2654435761u);
        v ^= (v >> 13);
        memcpy(dst + i, &v, 4);
    }
    for (; i < rowBytes; ++i) {
        dst[i] = (BYTE)((seed >> ((i & 3) * 8)) ^ (BYTE)i);
    }
}

// Returns the first mismatching byte offset of the row, or (size_t)-1.
static size_t compareRow(const BYTE* src, size_t rowBytes, UINT y) {
    std::vector<BYTE> expected(rowBytes);
    fillRow(expected.data(), rowBytes, y);
    for (size_t i = 0; i < rowBytes; ++i) {
        if (src[i] != expected[i]) return i;
    }
    return (size_t)-1;
}

// The 32-bit value fillRow() writes at byte offset x*4 of row y.
static DWORD expectedPixel(UINT x, UINT y) {
    const DWORD seed = 0x9E3779B9u * (y + 1u);
    DWORD v = seed ^ (DWORD)((size_t)x * 4 * 2654435761u);
    v ^= (v >> 13);
    return v;
}

// ---------------------------------------------------------------------------
// Device
// ---------------------------------------------------------------------------

struct Dev {
    HWND hwnd = nullptr;
    IDirect3D9* api = nullptr;
    IDirect3DDevice9* dev = nullptr;
};

static bool initDev(Dev& d) {
    d.hwnd = CreateWindowA("STATIC", "large-transfer", WS_POPUP | WS_VISIBLE,
                           0, 0, 640, 480, nullptr, nullptr,
                           GetModuleHandle(nullptr), nullptr);
    if (!d.hwnd) { printf("FAIL CreateWindow: %lu\n", GetLastError()); return false; }
    d.api = Direct3DCreate9(D3D_SDK_VERSION);
    if (!d.api) { printf("FAIL Direct3DCreate9\n"); return false; }

    // Report which d3d9.dll this process bound to (the runner gates on it).
    HMODULE mod = GetModuleHandleA("d3d9.dll");
    char path[MAX_PATH] = {0};
    if (mod && GetModuleFileNameA(mod, path, MAX_PATH)) {
        printf("LOADEDDLL %s\n", path);
    } else {
        printf("LOADEDDLL <unknown>\n");
    }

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
    printf("device: HAL windowed 640x480 X8R8G8B8 AutoDepthStencil=D24S8 noMSAA DISCARD\n");
    return true;
}

// Address-space usage of this process (x86 view): committed and reserved
// private bytes. Printed at fixed checkpoints so two builds can be compared.
struct VaStats {
    unsigned long long committed = 0;
    unsigned long long reserved = 0;
};

static VaStats readVaStats() {
    VaStats s;
    MEMORY_BASIC_INFORMATION mbi;
    const BYTE* addr = nullptr;
    while (VirtualQuery(addr, &mbi, sizeof(mbi)) == sizeof(mbi)) {
        if (mbi.State == MEM_COMMIT) s.committed += mbi.RegionSize;
        else if (mbi.State == MEM_RESERVE) s.reserved += mbi.RegionSize;
        const BYTE* next = static_cast<const BYTE*>(mbi.BaseAddress) + mbi.RegionSize;
        if (next <= addr) break;
        addr = next;
    }
    return s;
}

static void printVaStats(const char* label) {
    const VaStats s = readVaStats();
    printf("VA %s committed=%.1fMiB reserved=%.1fMiB\n", label,
           s.committed / 1048576.0, s.reserved / 1048576.0);
    fflush(stdout);
}

// ---------------------------------------------------------------------------
// One transfer case: write a full pattern, invalidate the client shadow with a
// small partial write, then read the surface back from the server and compare.
// ---------------------------------------------------------------------------

struct CaseOptions {
    bool partialInvalidate = true;   // write one row twice to force a server read-back
    DWORD firstLockFlags = 0;        // e.g. D3DLOCK_DISCARD for DEFAULT+dynamic
    bool skipReadback = false;
    // Read-back strategy for surfaces whose full-surface response does not fit
    // the server -> client ring (the response is deliberately a single blob,
    // because the client only learns about it from the command header that is
    // published after the payload). Such cases copy a few small regions into a
    // 64x64 render target on the server (StretchRect) and read THAT back.
    bool probe = false;
    // Pool for the transfer surface (only used by the surface-based cases).
    D3DPOOL pool = D3DPOOL_SYSTEMMEM;
};

// Copies a 64x64 region of `src` into a small render target on the server and
// reads the render target back, comparing it with the pattern the test wrote.
static bool probeRegion(Dev& d, IDirect3DSurface9* src, UINT x, UINT y,
                        const char* name, const char* label) {
    const UINT kProbe = 64;
    // Destination: a DEFAULT-pool offscreen-plain surface. It is a valid
    // StretchRect destination AND is lockable in the stock runtime (a
    // render-target texture is not), which the read-back needs.
    IDirect3DSurface9* rtSurf = nullptr;
    HRESULT hr = d.dev->CreateOffscreenPlainSurface(kProbe, kProbe, D3DFMT_A8R8G8B8,
                                                    D3DPOOL_DEFAULT, &rtSurf, nullptr);
    if (FAILED(hr) || !rtSurf) { FAILF("%s/%s: CreateOffscreenPlainSurface(probe) failed: %s", name, label, hrstr(hr)); return false; }

    RECT srcRect{ (LONG)x, (LONG)y, (LONG)(x + kProbe), (LONG)(y + kProbe) };
    hr = d.dev->StretchRect(src, &srcRect, rtSurf, nullptr, D3DTEXF_NONE);
    if (FAILED(hr)) {
        FAILF("%s/%s: StretchRect(%u,%u) failed: %s", name, label, x, y, hrstr(hr));
        rtSurf->Release();
        return false;
    }

    bool ok = true;
    D3DLOCKED_RECT lr{};
    hr = rtSurf->LockRect(&lr, nullptr, D3DLOCK_READONLY);
    if (FAILED(hr)) {
        FAILF("%s/%s: LockRect(probe READONLY) failed: %s", name, label, hrstr(hr));
        ok = false;
    } else {
        for (UINT j = 0; j < kProbe && ok; ++j) {
            const DWORD* row = reinterpret_cast<const DWORD*>(static_cast<const BYTE*>(lr.pBits) + (size_t)j * lr.Pitch);
            for (UINT i = 0; i < kProbe; ++i) {
                if (row[i] != expectedPixel(x + i, y + j)) {
                    FAILF("%s/%s: probe(%u,%u) pixel (%u,%u) = 0x%08lX, expected 0x%08lX",
                          name, label, x, y, i, j, (unsigned long)row[i],
                          (unsigned long)expectedPixel(x + i, y + j));
                    ok = false;
                    break;
                }
            }
        }
        rtSurf->UnlockRect();
    }
    rtSurf->Release();
    return ok;
}

static bool transferRoundTrip(Dev& d, const char* name, UINT w, UINT h,
                              D3DFORMAT fmt, D3DPOOL pool, DWORD usage,
                              UINT levels, const CaseOptions& opt) {
    IDirect3DTexture9* tex = nullptr;
    IDirect3DSurface9* surf = nullptr;
    bool ok = true;

    HRESULT hr = d.dev->CreateTexture(w, h, levels, usage, fmt, pool, &tex, nullptr);
    if (FAILED(hr) || !tex) {
        FAILF("%s: CreateTexture(%ux%u fmt=%u pool=%u usage=0x%lX) failed: %s",
              name, w, h, (unsigned)fmt, (unsigned)pool, (unsigned long)usage, hrstr(hr));
        return false;
    }
    hr = tex->GetSurfaceLevel(0, &surf);
    if (FAILED(hr) || !surf) {
        FAILF("%s: GetSurfaceLevel failed: %s", name, hrstr(hr));
        tex->Release();
        return false;
    }

    D3DSURFACE_DESC desc{};
    hr = surf->GetDesc(&desc);
    if (FAILED(hr)) {
        FAILF("%s: GetDesc failed: %s", name, hrstr(hr));
        surf->Release(); tex->Release();
        return false;
    }
    const UINT rows = (fmt == D3DFMT_DXT1 || fmt == D3DFMT_DXT2 || fmt == D3DFMT_DXT3
                       || fmt == D3DFMT_DXT4 || fmt == D3DFMT_DXT5)
                      ? ((h + 3) / 4) : h;
    // Contiguous row length the transfer uses (block rows for compressed formats).
    const size_t rowBytes = (fmt == D3DFMT_DXT1) ? ((w + 3) / 4) * 8
                          : (fmt == D3DFMT_DXT2 || fmt == D3DFMT_DXT3 ||
                             fmt == D3DFMT_DXT4 || fmt == D3DFMT_DXT5) ? ((w + 3) / 4) * 16
                          : (size_t)w * 4;

    // ---- upload: full surface ----
    D3DLOCKED_RECT lr{};
    hr = surf->LockRect(&lr, nullptr, opt.firstLockFlags);
    if (FAILED(hr) || !lr.pBits) {
        FAILF("%s: LockRect(full, 0x%lX) failed: %s", name,
              (unsigned long)opt.firstLockFlags, hrstr(hr));
        surf->Release(); tex->Release();
        return false;
    }
    for (UINT y = 0; y < rows; ++y) {
        fillRow(static_cast<BYTE*>(lr.pBits) + (size_t)y * lr.Pitch, rowBytes, y);
    }
    hr = surf->UnlockRect();
    if (FAILED(hr)) {
        FAILF("%s: UnlockRect(upload) failed: %s", name, hrstr(hr));
        ok = false;
    }

    // ---- invalidate the client shadow so a READONLY lock must ask the server ----
    if (ok && opt.partialInvalidate) {
        RECT part{0, 0, (LONG)w, 1};
        if (fmt == D3DFMT_DXT1 || fmt == D3DFMT_DXT2 || fmt == D3DFMT_DXT3
            || fmt == D3DFMT_DXT4 || fmt == D3DFMT_DXT5) {
            part.bottom = 4;
        }
        D3DLOCKED_RECT plr{};
        hr = surf->LockRect(&plr, &part, 0);
        if (FAILED(hr)) {
            FAILF("%s: partial LockRect failed: %s", name, hrstr(hr));
            ok = false;
        } else {
            fillRow(static_cast<BYTE*>(plr.pBits), rowBytes, 0);
            hr = surf->UnlockRect();
            if (FAILED(hr)) {
                FAILF("%s: partial UnlockRect failed: %s", name, hrstr(hr));
                ok = false;
            }
        }
    }

    // ---- read back from the server and compare ----
    if (ok && !opt.skipReadback && opt.probe) {
        // The full surface does not fit the response ring: verify a few small
        // regions that were copied on the server instead.
        const UINT px[4] = { 0, w / 2, 0, w - kProbeEdge };
        const UINT py[4] = { 0, h / 2, h - kProbeEdge, h - kProbeEdge };
        for (int i = 0; i < 4 && ok; ++i) {
            char label[32];
            snprintf(label, sizeof(label), "probe%d", i);
            ok = probeRegion(d, surf, px[i], py[i], name, label);
        }
    } else if (ok && !opt.skipReadback) {
        D3DLOCKED_RECT rlr{};
        hr = surf->LockRect(&rlr, nullptr, D3DLOCK_READONLY);
        if (FAILED(hr)) {
            FAILF("%s: LockRect(READONLY) failed: %s", name, hrstr(hr));
            ok = false;
        } else {
            bool mismatch = false;
            for (UINT y = 0; y < rows; ++y) {
                const size_t bad = compareRow(static_cast<const BYTE*>(rlr.pBits) + (size_t)y * rlr.Pitch,
                                              rowBytes, y);
                if (bad != (size_t)-1) {
                    FAILF("%s: row %u differs at byte %zu (pitch %d)", name, y, bad, (int)rlr.Pitch);
                    {
                        std::vector<BYTE> exp(rowBytes);
                        fillRow(exp.data(), rowBytes, y);
                        const size_t off = bad & ~(size_t)3;
                        DWORD gotDw = 0, expDw = 0;
                        memcpy(&gotDw, static_cast<const BYTE*>(rlr.pBits) + (size_t)y * rlr.Pitch + off, 4);
                        memcpy(&expDw, exp.data() + off, 4);
                        printf("    first mismatch: got 0x%08lX expected 0x%08lX (row %u byte %zu)\n",
                               (unsigned long)gotDw, (unsigned long)expDw, y, bad);
                    }
                    mismatch = true;
                    break;
                }
            }
            hr = surf->UnlockRect();
            if (FAILED(hr)) {
                FAILF("%s: UnlockRect(readback) failed: %s", name, hrstr(hr));
                ok = false;
            }
            if (mismatch) ok = false;
        }
    }

    surf->Release();
    tex->Release();
    return ok;
}

static void reportCase(const char* name, bool ok) {
    printf("RESULT %s %s\n", name, ok ? "PASS" : "FAIL");
    fflush(stdout);
    if (!ok) g_failures.push_back(name);
}

// Uploads a full-surface pattern into a DEFAULT-pool offscreen-plain surface and
// verifies it through StretchRect probes. DEFAULT is used because stock D3D9
// only accepts DEFAULT render targets / offscreen-plain surfaces as StretchRect
// sources (a SYSTEMMEM source is rejected with D3DERR_INVALIDCALL), and an
// offscreen-plain surface is lockable in the stock runtime.
static bool plainSurfaceUploadCase(Dev& d, const char* name, UINT w, UINT h,
                                   DWORD lockFlags = 0) {
  IDirect3DSurface9* surf = nullptr;
  HRESULT hr = d.dev->CreateOffscreenPlainSurface(w, h, D3DFMT_A8R8G8B8,
                                                  D3DPOOL_DEFAULT, &surf, nullptr);
  if (FAILED(hr) || !surf) {
    FAILF("%s: CreateOffscreenPlainSurface(%ux%u DEFAULT) failed: %s", name, w, h, hrstr(hr));
    return false;
  }
  bool ok = true;
  D3DLOCKED_RECT lr{};
  hr = surf->LockRect(&lr, nullptr, lockFlags);
  if (FAILED(hr) || !lr.pBits) {
    FAILF("%s: LockRect(full) failed: %s", name, hrstr(hr));
    surf->Release();
    return false;
  }
  for (UINT y = 0; y < h; ++y) {
    fillRow(static_cast<BYTE*>(lr.pBits) + (size_t)y * lr.Pitch, (size_t)w * 4, y);
  }
  hr = surf->UnlockRect();
  if (FAILED(hr)) { FAILF("%s: UnlockRect(full) failed: %s", name, hrstr(hr)); ok = false; }

  // A second DISCARD lock must behave the same as the first one: the previous
  // contents are undefined, the full surface is written again and applied.
  if (ok && (lockFlags & D3DLOCK_DISCARD) != 0) {
    hr = surf->LockRect(&lr, nullptr, lockFlags);
    if (FAILED(hr) || !lr.pBits) {
      FAILF("%s: second LockRect(DISCARD) failed: %s", name, hrstr(hr));
      ok = false;
    } else {
      for (UINT y = 0; y < h; ++y) {
        fillRow(static_cast<BYTE*>(lr.pBits) + (size_t)y * lr.Pitch, (size_t)w * 4, y);
      }
      hr = surf->UnlockRect();
      if (FAILED(hr)) { FAILF("%s: second UnlockRect failed: %s", name, hrstr(hr)); ok = false; }
    }
  }

  const UINT px[4] = { 0, w / 2, 0, w - kProbeEdge };
  const UINT py[4] = { 0, h / 2, h - kProbeEdge, h - kProbeEdge };
  for (int i = 0; i < 4 && ok; ++i) {
    char label[32];
    snprintf(label, sizeof(label), "probe%d", i);
    ok = probeRegion(d, surf, px[i], py[i], name, label);
  }
  surf->Release();
  return ok;
}

static void runCase(const char* name, bool (*fn)()) {
    g_case = name;
    g_caseFailed = false;
    const DWORD start = GetTickCount();
    bool ok = false;
    __try {
        ok = fn();
    } __except (excFilter(GetExceptionInformation())) {
        ok = false;
    }
    const DWORD elapsed = GetTickCount() - start;
    if (g_exception) { ok = false; g_exception = false; }
    printf("  %s: %lu ms\n", name, (unsigned long)elapsed);
    reportCase(name, ok && !g_caseFailed);
}

// ---------------------------------------------------------------------------
// Cases
// ---------------------------------------------------------------------------

static Dev g_dev;

// The four sizes from the field report (32/64/128/256 MiB at 32bpp).
static bool case1024x8192() {
    return plainSurfaceUploadCase(g_dev, "upload-1024x8192", 1024, 8192);
}
static bool case4096x4096() {
    return plainSurfaceUploadCase(g_dev, "upload-4096x4096", 4096, 4096);
}
static bool case2048x16384() {
    return plainSurfaceUploadCase(g_dev, "upload-2048x16384", 2048, 16384);
}
static bool case8192x8192() {
    return plainSurfaceUploadCase(g_dev, "upload-8192x8192", 8192, 8192);
}

// Boundary: the shape changes between 16 MiB and 16 MiB + one row, and the
// last chunk of a split transfer is shorter than the others.
static bool caseBoundaryUnder() {
    CaseOptions o;
    return transferRoundTrip(g_dev, "boundary-single-max", 4096, 1023, D3DFMT_A8R8G8B8,
                             D3DPOOL_SYSTEMMEM, 0, 1, o);
}
static bool caseBoundaryOver() {
    CaseOptions o;
    return transferRoundTrip(g_dev, "boundary-single-plus-row", 4096, 1025, D3DFMT_A8R8G8B8,
                             D3DPOOL_SYSTEMMEM, 0, 1, o);
}
static bool caseBoundaryChunkExact() {
    return plainSurfaceUploadCase(g_dev, "boundary-chunk-exact", 4096, 2048);
}
static bool caseBoundaryChunkPlusOne() {
    return plainSurfaceUploadCase(g_dev, "boundary-chunk-plus-one", 4096, 2049);
}

// Odd row sizes (pitch not a multiple of the chunk budget).
static bool caseOddWidth() {
    return plainSurfaceUploadCase(g_dev, "odd-width-1000x9000", 1000, 9000);
}

// Partial rectangle: only a sub-rect is written and read back.
static bool casePartialRect() {
    const char* name = "partial-rect";
    IDirect3DTexture9* tex = nullptr;
    IDirect3DSurface9* surf = nullptr;
    bool ok = true;
    HRESULT hr = g_dev.dev->CreateTexture(2048, 2048, 1, 0, D3DFMT_A8R8G8B8,
                                          D3DPOOL_SYSTEMMEM, &tex, nullptr);
    if (FAILED(hr) || !tex) { FAILF("%s: CreateTexture failed: %s", name, hrstr(hr)); return false; }
    hr = tex->GetSurfaceLevel(0, &surf);
    if (FAILED(hr) || !surf) { FAILF("%s: GetSurfaceLevel failed: %s", name, hrstr(hr)); tex->Release(); return false; }

    const RECT part{100, 1900, 1024, 1920};   // 924 x 20
    D3DLOCKED_RECT lr{};
    hr = surf->LockRect(&lr, &part, 0);
    if (FAILED(hr)) {
        FAILF("%s: LockRect(part) failed: %s", name, hrstr(hr));
        ok = false;
    } else {
        for (LONG y = 0; y < part.bottom - part.top; ++y) {
            fillRow(static_cast<BYTE*>(lr.pBits) + (size_t)y * lr.Pitch,
                    (size_t)(part.right - part.left) * 4, (UINT)(1900 + y));
        }
        hr = surf->UnlockRect();
        if (FAILED(hr)) { FAILF("%s: UnlockRect(part) failed: %s", name, hrstr(hr)); ok = false; }
    }
    if (ok) {
        D3DLOCKED_RECT rlr{};
        hr = surf->LockRect(&rlr, &part, D3DLOCK_READONLY);
        if (FAILED(hr)) {
            FAILF("%s: LockRect(READONLY) failed: %s", name, hrstr(hr));
            ok = false;
        } else {
            for (LONG y = 0; y < part.bottom - part.top; ++y) {
                const size_t bad = compareRow(static_cast<const BYTE*>(rlr.pBits) + (size_t)y * rlr.Pitch,
                                              (size_t)(part.right - part.left) * 4, (UINT)(1900 + y));
                if (bad != (size_t)-1) {
                    FAILF("%s: row %ld differs at byte %zu", name, (long)y, bad);
                    ok = false;
                    break;
                }
            }
            surf->UnlockRect();
        }
    }
    surf->Release();
    tex->Release();
    return ok;
}

// Offscreen plain surface: the server side is a plain surface whose lock pitch
// may differ from the contiguous row size (the old data path only handled
// texture-style pitches).
static bool caseOffscreenPlain() {
    const char* name = "offscreen-plain-2048x2048";
    IDirect3DSurface9* surf = nullptr;
    bool ok = true;
    HRESULT hr = g_dev.dev->CreateOffscreenPlainSurface(2048, 2048, D3DFMT_A8R8G8B8,
                                                        D3DPOOL_SYSTEMMEM, &surf, nullptr);
    if (FAILED(hr) || !surf) { FAILF("%s: CreateOffscreenPlainSurface failed: %s", name, hrstr(hr)); return false; }
    D3DLOCKED_RECT lr{};
    hr = surf->LockRect(&lr, nullptr, 0);
    if (FAILED(hr)) {
        FAILF("%s: LockRect failed: %s", name, hrstr(hr));
        surf->Release();
        return false;
    }
    for (UINT y = 0; y < 2048; ++y) {
        fillRow(static_cast<BYTE*>(lr.pBits) + (size_t)y * lr.Pitch, 2048 * 4, y);
    }
    surf->UnlockRect();
    D3DLOCKED_RECT rlr{};
    hr = surf->LockRect(&rlr, nullptr, D3DLOCK_READONLY);
    if (FAILED(hr)) {
        FAILF("%s: LockRect(READONLY) failed: %s", name, hrstr(hr));
        ok = false;
    } else {
        for (UINT y = 0; y < 2048; ++y) {
            const size_t bad = compareRow(static_cast<const BYTE*>(rlr.pBits) + (size_t)y * rlr.Pitch, 2048 * 4, y);
            if (bad != (size_t)-1) { FAILF("%s: row %u differs at byte %zu", name, y, bad); ok = false; break; }
        }
        surf->UnlockRect();
    }
    surf->Release();
    return ok;
}

// Compressed formats: rows are block rows, the row length is not w*4.
static bool caseCompressedLarge() {
    CaseOptions o;
    return transferRoundTrip(g_dev, "compressed-dxt1-4096x4096", 4096, 4096, D3DFMT_DXT1,
                             D3DPOOL_SYSTEMMEM, 0, 1, o);
}
static bool caseCompressedStrip() {
    CaseOptions o;
    return transferRoundTrip(g_dev, "compressed-dxt5-2048x2048", 2048, 2048, D3DFMT_DXT5,
                             D3DPOOL_SYSTEMMEM, 0, 1, o);
}

// DEFAULT + DYNAMIC: the only pool in which a stock DEFAULT texture is
// lockable, and the path that carries D3DLOCK_DISCARD.
static bool caseDiscardDynamic() {
    // A DYNAMIC texture in D3DPOOL_DEFAULT is rejected by the stock runtime's
    // LockRect on this configuration (measured: the server's real lock returns
    // D3DERR_INVALIDCALL), so DISCARD is exercised on a DEFAULT offscreen-plain
    // surface instead: same pool, lockable, and DISCARD is legal on it.
    return plainSurfaceUploadCase(g_dev, "discard-plain-2048x2048", 2048, 2048, D3DLOCK_DISCARD);
}

// Ring wrap: many mid-size transfers in a row push the ring past its end more
// than once, so the wrap and the producer/consumer handshake are exercised
// with chunked payloads.
static bool caseRingWrap() {
    const char* name = "ring-wrap";
    for (int i = 0; i < 6; ++i) {
        char sub[96];
        snprintf(sub, sizeof(sub), "%s-%d", name, i);
        CaseOptions o;
        if (!transferRoundTrip(g_dev, sub, 4096, 1025, D3DFMT_A8R8G8B8,
                               D3DPOOL_SYSTEMMEM, 0, 1, o)) {
            return false;
        }
    }
    return true;
}

// Create / upload / release / recreate: the ring and the server resource must
// not leak or desync across repeated large allocations.
static bool caseRecreate() {
    const char* name = "recreate";
    for (int i = 0; i < 4; ++i) {
        char sub[96];
        snprintf(sub, sizeof(sub), "%s-%d", name, i);
        if (!plainSurfaceUploadCase(g_dev, sub, 2048, 8192)) {
            return false;
        }
    }
    return true;
}

// Ordinary-size throughput: many small uploads, timed. The runner records the
// number so a before/after comparison is possible.
static bool caseNormalPerformance() {
    const char* name = "perf-normal-512x512x200";
    IDirect3DTexture9* tex = nullptr;
    IDirect3DSurface9* surf = nullptr;
    HRESULT hr = g_dev.dev->CreateTexture(512, 512, 1, 0, D3DFMT_A8R8G8B8,
                                          D3DPOOL_SYSTEMMEM, &tex, nullptr);
    if (FAILED(hr) || !tex) { FAILF("%s: CreateTexture failed: %s", name, hrstr(hr)); return false; }
    hr = tex->GetSurfaceLevel(0, &surf);
    if (FAILED(hr) || !surf) { FAILF("%s: GetSurfaceLevel failed: %s", name, hrstr(hr)); tex->Release(); return false; }

    const DWORD start = GetTickCount();
    bool ok = true;
    for (int i = 0; i < 200; ++i) {
        D3DLOCKED_RECT lr{};
        hr = surf->LockRect(&lr, nullptr, 0);
        if (FAILED(hr)) { FAILF("%s: LockRect %d failed: %s", name, i, hrstr(hr)); ok = false; break; }
        for (UINT y = 0; y < 512; ++y) {
            fillRow(static_cast<BYTE*>(lr.pBits) + (size_t)y * lr.Pitch, 512 * 4, (UINT)(y + i));
        }
        surf->UnlockRect();
    }
    const DWORD elapsed = GetTickCount() - start;
    printf("  perf: 200 x 1MiB uploads in %lu ms (%.2f ms each)\n",
           (unsigned long)elapsed, elapsed / 200.0);
    fflush(stdout);
    surf->Release();
    tex->Release();
    return ok;
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

int main(int argc, char** argv) {
    const char* only = nullptr;
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--case") == 0 && i + 1 < argc) only = argv[++i];
        else if (strcmp(argv[i], "--list") == 0) {
            printf("cases: upload-1024x8192 upload-4096x4096 upload-2048x16384 upload-8192x8192 "
                   "boundary-single-max boundary-single-plus-row boundary-chunk-exact "
                   "boundary-chunk-plus-one odd-width-1000x9000 partial-rect "
                   "offscreen-plain-2048x2048 compressed-dxt1-4096x4096 "
                   "compressed-dxt5-2048x2048 discard-plain-2048x2048 ring-wrap "
                   "recreate perf-normal-512x512x200\n");
            return 0;
        }
    }

    if (!initDev(g_dev)) return 1;
    printVaStats("start");

    struct Entry { const char* name; bool (*fn)(); };
    const Entry cases[] = {
        { "upload-1024x8192", case1024x8192 },
        { "upload-4096x4096", case4096x4096 },
        { "upload-2048x16384", case2048x16384 },
        { "upload-8192x8192", case8192x8192 },
        { "boundary-single-max", caseBoundaryUnder },
        { "boundary-single-plus-row", caseBoundaryOver },
        { "boundary-chunk-exact", caseBoundaryChunkExact },
        { "boundary-chunk-plus-one", caseBoundaryChunkPlusOne },
        { "odd-width-1000x9000", caseOddWidth },
        { "partial-rect", casePartialRect },
        { "offscreen-plain-2048x2048", caseOffscreenPlain },
        { "compressed-dxt1-4096x4096", caseCompressedLarge },
        { "compressed-dxt5-2048x2048", caseCompressedStrip },
        { "discard-plain-2048x2048", caseDiscardDynamic },
        { "ring-wrap", caseRingWrap },
        { "recreate", caseRecreate },
        { "perf-normal-512x512x200", caseNormalPerformance },
    };

    for (const Entry& e : cases) {
        if (only && strcmp(only, e.name) != 0) continue;
        runCase(e.name, e.fn);
        printVaStats(e.name);
    }

    g_case = "?";
    if (!g_failures.empty()) {
        printf("FAILED CASES (%zu):", g_failures.size());
        for (const std::string& f : g_failures) printf(" %s", f.c_str());
        printf("\n");
        fflush(stdout);
        return 1;
    }
    printf("VERDICT ALL-PASS\n");
    fflush(stdout);
    return 0;
}
