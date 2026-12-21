// render_regression.cpp — x86. Permanent automated draw-rendering regression
// test for BveResourceBridge (stock d3d9 vs bridge pair, same exe both sides).
//
// Modes:
//   render_regression.exe capture <outdir>
//       Runs every case against the loaded d3d9.dll (system OR the bridge
//       client copied next to the exe as d3d9.dll), saves FULL per-case pixel
//       buffers (raw BGRA, pitch-stripped) + cases.txt bookkeeping to <outdir>.
//   render_regression.exe compare <dirA> <dirB>
//       Strict same-coordinate pixel comparison of two capture dirs: per-case
//       diff count / max channel error / first diff / diff rect / diff PPM
//       image + compare.csv; exit non-zero on any mismatch, missing case,
//       both-black case, failed self-check, or important HRESULT failure.
//
// Design notes (see README.md in this directory):
//   - Vertex layout reproduces the BVE Trainsim draw pattern with fully
//     synthetic vertices/indices: stride 32 = XYZ + NORMAL + TEX1 (FVF 0x112),
//     INDEX16 primary / INDEX32 complement. No restored-source data is used.
//   - Per-frame initial states reproduce the BVE Trainsim device-init pattern
//     re-applied every frame (CullMode CCW, texture stage 0 modulate, aniso
//     filters, ZFunc LessEqual, ZEnable, AlphaTest ref0 Greater, AlphaBlend
//     SA/ISA Add, EnableLight(0,true)); each case then overrides what it
//     exercises.
//   - DrawIndexedUserPrimitives-from-CPU-copy cases reproduce the BVE subset
//     UP path shape (MinIndex = FaceStart*3 with the WHOLE vertex array
//     forwarded) -- the shape that exposed the MinIndex bug class on gen3 and
//     is covered by the gen4 fix.
//   - D3DX (mesh/font/sprite) is loaded DYNAMICALLY from d3dx9_43.dll (no
//     d3dx9.lib/d3dx9.h bundled); vtable declarations per SDK order.
//   - No BVE launch; finite time; own window/device cleanup; own-process only.
#define _CRT_SECURE_NO_WARNINGS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d9.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <math.h>
#include <stdlib.h>

#ifndef D3DXSPRITE_ALPHABLEND
#define D3DXSPRITE_ALPHABLEND (1 << 4)
#endif

// ---- manual D3DX declarations (vtable order per SDK d3dx9core.h/d3dx9mesh.h) ----
struct ID3DXSprite {
    virtual HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, void**) = 0;                 // 0
    virtual ULONG   STDMETHODCALLTYPE AddRef() = 0;                                        // 1
    virtual ULONG   STDMETHODCALLTYPE Release() = 0;                                       // 2
    virtual HRESULT STDMETHODCALLTYPE GetDevice(void**) = 0;                              // 3
    virtual HRESULT STDMETHODCALLTYPE GetTransform(void*) = 0;                            // 4
    virtual HRESULT STDMETHODCALLTYPE SetTransform(const void*) = 0;                      // 5
    virtual HRESULT STDMETHODCALLTYPE SetWorldViewRH(const void*, const void*) = 0;       // 6
    virtual HRESULT STDMETHODCALLTYPE SetWorldViewLH(const void*, const void*) = 0;       // 7
    virtual HRESULT STDMETHODCALLTYPE Begin(DWORD) = 0;                                   // 8
    virtual HRESULT STDMETHODCALLTYPE Draw(void*, const void*, const void*, const void*, D3DCOLOR) = 0; // 9
    virtual HRESULT STDMETHODCALLTYPE Flush() = 0;                                        // 10
    virtual HRESULT STDMETHODCALLTYPE End() = 0;                                          // 11
    virtual HRESULT STDMETHODCALLTYPE OnLostDevice() = 0;                                 // 12
    virtual HRESULT STDMETHODCALLTYPE OnResetDevice() = 0;                                // 13
};
struct ID3DXFont {
    virtual HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, void**) = 0;                 // 0
    virtual ULONG   STDMETHODCALLTYPE AddRef() = 0;                                        // 1
    virtual ULONG   STDMETHODCALLTYPE Release() = 0;                                       // 2
    virtual HRESULT STDMETHODCALLTYPE GetDevice(void**) = 0;                              // 3
    virtual HRESULT STDMETHODCALLTYPE GetDescA(void*) = 0;                                // 4
    virtual HRESULT STDMETHODCALLTYPE GetDescW(void*) = 0;                                // 5
    virtual BOOL    STDMETHODCALLTYPE GetTextMetricsA(void*) = 0;                         // 6
    virtual BOOL    STDMETHODCALLTYPE GetTextMetricsW(void*) = 0;                         // 7
    virtual HDC     STDMETHODCALLTYPE GetDC() = 0;                                        // 8
    virtual HRESULT STDMETHODCALLTYPE GetGlyphData(UINT, void**, void*, void*) = 0;       // 9
    virtual HRESULT STDMETHODCALLTYPE PreloadCharacters(UINT, UINT) = 0;                  // 10
    virtual HRESULT STDMETHODCALLTYPE PreloadGlyphs(UINT, UINT) = 0;                      // 11
    virtual HRESULT STDMETHODCALLTYPE PreloadTextA(const char*, INT) = 0;                 // 12
    virtual HRESULT STDMETHODCALLTYPE PreloadTextW(const wchar_t*, INT) = 0;              // 13
    virtual INT     STDMETHODCALLTYPE DrawTextA(ID3DXSprite*, const char*, INT, RECT*, DWORD, D3DCOLOR) = 0; // 14
    virtual INT     STDMETHODCALLTYPE DrawTextW(ID3DXSprite*, const wchar_t*, INT, RECT*, DWORD, D3DCOLOR) = 0; // 15
    virtual HRESULT STDMETHODCALLTYPE OnLostDevice() = 0;                                 // 16
    virtual HRESULT STDMETHODCALLTYPE OnResetDevice() = 0;                                // 17
};
struct ID3DXMesh {
    virtual HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, void**) = 0;                 // 0
    virtual ULONG   STDMETHODCALLTYPE AddRef() = 0;                                        // 1
    virtual ULONG   STDMETHODCALLTYPE Release() = 0;                                       // 2
    virtual HRESULT STDMETHODCALLTYPE DrawSubset(DWORD) = 0;                               // 3
    virtual DWORD   STDMETHODCALLTYPE GetNumFaces() = 0;                                   // 4
    virtual DWORD   STDMETHODCALLTYPE GetNumVertices() = 0;                                // 5
    virtual DWORD   STDMETHODCALLTYPE GetFVF() = 0;                                        // 6
    virtual HRESULT STDMETHODCALLTYPE GetDeclaration(void*) = 0;                           // 7
    virtual DWORD   STDMETHODCALLTYPE GetNumBytesPerVertex() = 0;                          // 8
    virtual DWORD   STDMETHODCALLTYPE GetOptions() = 0;                                    // 9
    virtual HRESULT STDMETHODCALLTYPE GetDevice(void**) = 0;                               // 10
    virtual HRESULT STDMETHODCALLTYPE CloneMeshFVF(DWORD, DWORD, void*, void**) = 0;       // 11
    virtual HRESULT STDMETHODCALLTYPE CloneMesh(DWORD, void*, void*, void**) = 0;          // 12
    virtual HRESULT STDMETHODCALLTYPE GetVertexBuffer(IDirect3DVertexBuffer9**) = 0;       // 13
    virtual HRESULT STDMETHODCALLTYPE GetIndexBuffer(void**) = 0;                          // 14
    virtual HRESULT STDMETHODCALLTYPE LockVertexBuffer(DWORD, void**) = 0;                 // 15
    virtual HRESULT STDMETHODCALLTYPE UnlockVertexBuffer() = 0;                            // 16
};
typedef HRESULT (WINAPI* PFN_D3DXCreateMeshFVF)(DWORD, DWORD, DWORD, DWORD, LPDIRECT3DDEVICE9, ID3DXMesh**);
typedef HRESULT (WINAPI* PFN_D3DXCreateFontA)(LPDIRECT3DDEVICE9, INT, UINT, UINT, UINT, BOOL,
    DWORD, DWORD, DWORD, DWORD, LPCSTR, ID3DXFont**);
typedef HRESULT (WINAPI* PFN_D3DXCreateSprite)(LPDIRECT3DDEVICE9, ID3DXSprite**);

// ---- constants ----
#define RT_W 640
#define RT_H 480
#define STRIDE32 32
#define VFV32 (D3DFVF_XYZ | D3DFVF_NORMAL | D3DFVF_TEX1)   // 0x112, 32 bytes
#define TOL 6                                               // bbox tolerance px

struct V32 { float x, y, z; float nx, ny, nz; float u, v; };
static const int kEmptyBB[4] = {-1, -1, -1, -1};

enum { C_WHITE, C_RED, C_GREEN, C_BLUE, C_YELLOW, C_CYAN, C_MAGENTA, C_ORANGE, C_N };
static const DWORD kRGB[C_N] = { 0x00FFFFFF,0x00FF0000,0x0000FF00,0x000000FF,0x00FFFF00,0x0000FFFF,0x00FF00FF,0x00FF8000 };
static const char* kName[C_N] = {"white","red","green","blue","yellow","cyan","magenta","orange"};

// clear colors used by the suite: Color.Black (ARGB FF000000) and
// the non-running 238-gray (FFEEEEEE).
#define CLR_BLACK 0xFF000000u
#define CLR_GRAY238 0xFFEEEEEEu

static void pump() { MSG m; while (PeekMessage(&m, nullptr, 0, 0, PM_REMOVE)) { TranslateMessage(&m); DispatchMessage(&m); } }

// screen-space ortho (world xy == screen xy, y-DOWN), as used by the earlier probes.
static void SetOrthoLH(IDirect3DDevice9* dev, float w, float h) {
    D3DMATRIX m; ZeroMemory(&m, sizeof(m));
    const float zn = -1000.0f, zf = 1000.0f;
    m._11 = 2.0f / w; m._22 = -2.0f / h; m._33 = 1.0f / (zf - zn);
    m._41 = -1.0f; m._42 = 1.0f; m._43 = -zn / (zf - zn); m._44 = 1.0f;
    dev->SetTransform(D3DTS_PROJECTION, &m);
}
static void SetIdentityXform(IDirect3DDevice9* dev) {
    // BUG FIX (probe v4 T4): the original zeroed TWO matrices but only set identity on
    // the first — the VIEW matrix was left all-zero, giving clip.w=0 and NOTHING
    // rasterized (every case called this). Both world and view get the identity now.
    D3DMATRIX m; ZeroMemory(&m, sizeof(m));
    m._11 = m._22 = m._33 = m._44 = 1.0f;
    dev->SetTransform(D3DTS_WORLD, &m);
    dev->SetTransform(D3DTS_VIEW, &m);
}

// ---- per-frame initial states (reproducing the BVE Trainsim device-init pattern) ----
static void ApplyInitialStates(IDirect3DDevice9* dev) {
    dev->SetRenderState(D3DRS_CULLMODE, D3DCULL_CCW);
    // Flat-shading base: LIGHTING=TRUE with the
    // lights DISABLED + white global ambient + material Ambient=Diffuse (SetMat) yields
    // flat material color. LIGHTING=FALSE is NOT equivalent on this path: with FVF 0x112
    // (no vertex color) the diffuse term collapses to white and SetMaterial is ignored
    // (measured: every quad rendered white). Turning the light off is different from
    // LIGHTING=FALSE. The lighting-ON production path is covered by S9a (black ambient
    // + SetLight).
    dev->SetRenderState(D3DRS_LIGHTING, TRUE);
    dev->SetRenderState(D3DRS_AMBIENT, 0xFFFFFFFF);   // white global ambient -> flat material color
    dev->SetTextureStageState(0, D3DTSS_COLORARG1, D3DTA_DIFFUSE);
    dev->SetTextureStageState(0, D3DTSS_COLORARG2, D3DTA_TEXTURE);
    dev->SetTextureStageState(0, D3DTSS_COLOROP, D3DTOP_MODULATE);
    dev->SetTextureStageState(0, D3DTSS_ALPHAARG1, D3DTA_DIFFUSE);
    dev->SetTextureStageState(0, D3DTSS_ALPHAARG2, D3DTA_TEXTURE);
    dev->SetTextureStageState(0, D3DTSS_ALPHAOP, D3DTOP_MODULATE);
    dev->SetSamplerState(0, D3DSAMP_MINFILTER, D3DTEXF_ANISOTROPIC);
    dev->SetSamplerState(0, D3DSAMP_MAGFILTER, D3DTEXF_ANISOTROPIC);
    dev->SetRenderState(D3DRS_ZFUNC, D3DCMP_LESSEQUAL);
    dev->SetRenderState(D3DRS_ZENABLE, D3DZB_TRUE);
    // ZWrite MUST be part of the re-applied init set: S1 dirties it to FALSE and without
    // this every later case ran with ZWrite off (measured: S2's occluder quad never wrote
    // depth, so the farther quad drew over it; S5 only passed via painter's order).
    dev->SetRenderState(D3DRS_ZWRITEENABLE, TRUE);
    dev->SetRenderState(D3DRS_ALPHATESTENABLE, TRUE);
    dev->SetRenderState(D3DRS_ALPHAREF, 0);
    dev->SetRenderState(D3DRS_ALPHAFUNC, D3DCMP_GREATER);
    dev->SetRenderState(D3DRS_ALPHABLENDENABLE, TRUE);
    dev->SetRenderState(D3DRS_SRCBLEND, D3DBLEND_SRCALPHA);
    dev->SetRenderState(D3DRS_DESTBLEND, D3DBLEND_INVSRCALPHA);
    dev->SetRenderState(D3DRS_BLENDOP, D3DBLENDOP_ADD);
    dev->LightEnable(0, FALSE);                        // lights off for the flat base
    // Unbind any texture left over from a previous case: stage0 is MODULATE(DIFFUSE x
    // TEXTURE), so a stale bound texture (e.g. S7's border texture or S15's font texture)
    // would modulate every later case (measured: half-colored squares, edge strips,
    // wrong-channel results). Every case starts from a clean stage 0.
    dev->SetTexture(0, nullptr);
}

// material with alpha (Ambient = Diffuse, alpha per material)
static void SetMat(IDirect3DDevice9* dev, int color, BYTE alpha) {
    D3DMATERIAL9 m; ZeroMemory(&m, sizeof(m));
    float r = ((kRGB[color] >> 16) & 0xFF) / 255.0f, g = ((kRGB[color] >> 8) & 0xFF) / 255.0f, b = (kRGB[color] & 0xFF) / 255.0f;
    m.Diffuse = { r, g, b, alpha / 255.0f };
    m.Ambient = m.Diffuse;
    m.Specular = { 0, 0, 0, 0 }; m.Power = 0; m.Emissive = { 0, 0, 0, 0 };
    dev->SetMaterial(&m);
}
static void SetLight0(IDirect3DDevice9* dev, BOOL enable) {
    D3DLIGHT9 l; ZeroMemory(&l, sizeof(l));
    l.Type = D3DLIGHT_DIRECTIONAL;
    l.Direction = { 0.0f, -1.0f, 1.0f };
    l.Diffuse = { 1, 1, 1, 1 };
    l.Ambient = { 128.0f/255.0f, 128.0f/255.0f, 128.0f/255.0f, 1 };
    dev->SetLight(0, &l);
    dev->LightEnable(0, enable);
}

// ---- textures built manually (no D3DX texture loader needed) ----
// kind: 0 = red/white checker (opaque), 1 = alpha-hole checker (alpha 0/255),
//       2 = vertical red/blue stripes (opaque), 3 = border texture (col0 red, col63 blue, rest green)
// Opaque kinds use alpha=255 so the initial-state alpha test (ref 0, Greater) passes them.
static IDirect3DTexture9* MakeTexture(IDirect3DDevice9* dev, int kind) {
    IDirect3DTexture9* tex = nullptr;
    HRESULT hr = dev->CreateTexture(64, 64, 1, 0, D3DFMT_A8R8G8B8, D3DPOOL_MANAGED, &tex, nullptr);
    if (FAILED(hr) || !tex) return nullptr;
    D3DLOCKED_RECT lr;
    if (FAILED(tex->LockRect(0, &lr, nullptr, 0))) { tex->Release(); return nullptr; }
    for (UINT y = 0; y < 64; ++y) {
        DWORD* row = (DWORD*)((BYTE*)lr.pBits + (size_t)y * lr.Pitch);
        for (UINT x = 0; x < 64; ++x) {
            DWORD px;
            switch (kind) {
            case 0: px = ((x / 8 + y / 8) & 1) ? 0xFFFF0000 : 0xFFFFFFFF; break;
            case 1: px = ((x / 8 + y / 8) & 1) ? 0x00FF0000 : 0xFFFFFFFF; break; // alpha-0 blocks carry RGB red so they are visible when the alpha test is off
            case 2: px = (x / 8 & 1) ? 0xFF0000FF : 0xFFFF0000; break;
            case 3: px = (x == 0) ? 0xFFFF0000 : (x == 63) ? 0xFF0000FF : 0xFF00FF00; break;
            default: px = (y / 8 & 1) ? 0xFFFF0000 : 0xFF0000FF; break; // kind 4: horizontal stripes
            }
            row[x] = px;
        }
    }
    tex->UnlockRect(0);
    return tex;
}

// ---- capture bookkeeping ----
static const int MAX_CASES = 64;
// note is stored BY VALUE (char array), not as a const char* pointer: callers pass a
// stack-local note buffer that dies when the case function returns, and cases.txt is only
// written after ALL cases have run -- storing the pointer produced dangling/garbage notes
// (and stray high bytes) in cases.txt. name stays a pointer: every caller passes a string
// literal (static storage), so it remains valid.
struct CaseRec { const char* name; int hr; int nonBlack; int bbox[4]; int selfCheck; int ec; int w; int h; char note[192]; };
static CaseRec g_cases[MAX_CASES];
static int g_caseCount = 0;
static char g_outDir[MAX_PATH] = {0};
static int g_fail = 0;
static int g_lastW = RT_W, g_lastH = RT_H;   // dims of the most recent SavePixels

// ec = expected content (1 = case must produce non-black pixels; 0 = legitimately empty, e.g. fully culled)
static void RecCase(const char* name, int hr, int nonBlack, const int bbox[4], int selfCheck, const char* note, int ec = 1) {
    if (g_caseCount >= MAX_CASES) { printf("FATAL case overflow\n"); g_fail = 1; return; }
    CaseRec* c = &g_cases[g_caseCount];
    c->name = name; c->hr = hr; c->nonBlack = nonBlack;
    c->bbox[0] = bbox[0]; c->bbox[1] = bbox[1]; c->bbox[2] = bbox[2]; c->bbox[3] = bbox[3];
    c->selfCheck = selfCheck; c->ec = ec; c->w = g_lastW; c->h = g_lastH;
    strncpy(c->note, note ? note : "", 191);   // COPY (caps at 191, like the compare side)
    c->note[191] = 0;
    g_caseCount++;
    printf("%-10s hr=0x%08X nonBlack=%d bbox=(%d,%d,%d,%d) %dx%d self=%d ec=%d %s\n",
        name, (unsigned)hr, nonBlack, bbox[0], bbox[1], bbox[2], bbox[3], g_lastW, g_lastH, selfCheck, ec, note);
    if (!selfCheck) g_fail = 1;
}

// read back a surface -> save raw BGRA (pitch-stripped) to <outDir>\<name>.rgba;
// returns nonBlack (RGB != 0) count + bbox. bbox = {-1,...} when empty.
static bool SavePixels(IDirect3DDevice9* dev, IDirect3DSurface9* src, const char* name,
                       int* nonBlack, int bbox[4]) {
    *nonBlack = 0; bbox[0] = bbox[1] = -1; bbox[2] = bbox[3] = -1;
    D3DSURFACE_DESC d; src->GetDesc(&d);
    g_lastW = (int)d.Width; g_lastH = (int)d.Height;
    char path[MAX_PATH]; sprintf(path, "%s\\%s.rgba", g_outDir, name);
    IDirect3DSurface9* sys = nullptr;
    HRESULT hr = dev->CreateOffscreenPlainSurface(d.Width, d.Height, d.Format, D3DPOOL_SYSTEMMEM, &sys, nullptr);
    if (FAILED(hr) || !sys) { printf("  SavePixels(%s): CreateOffscreenPlainSurface hr=0x%08X\n", name, (unsigned)hr); return false; }
    hr = dev->GetRenderTargetData(src, sys);
    if (FAILED(hr)) { printf("  SavePixels(%s): GetRenderTargetData hr=0x%08X\n", name, (unsigned)hr); sys->Release(); return false; }
    D3DLOCKED_RECT lr;
    hr = sys->LockRect(&lr, nullptr, 0);
    if (FAILED(hr)) { printf("  SavePixels(%s): LockRect hr=0x%08X\n", name, (unsigned)hr); sys->Release(); return false; }
    FILE* f = nullptr;
    fopen_s(&f, path, "wb");
    if (!f) { printf("  SavePixels(%s): cannot open %s\n", name, path); sys->UnlockRect(); sys->Release(); return false; }
    for (UINT y = 0; y < d.Height; ++y) {
        const BYTE* row = (const BYTE*)lr.pBits + (size_t)y * lr.Pitch;
        fwrite(row, 1, d.Width * 4, f);
        const DWORD* rowd = (const DWORD*)row;
        for (UINT x = 0; x < d.Width; ++x) {
            DWORD px = rowd[x];
            if (px & 0x00FFFFFFu) {
                (*nonBlack)++;
                if (bbox[2] < 0) { bbox[0] = bbox[2] = (int)x; bbox[1] = bbox[3] = (int)y; }
                else { if ((int)x < bbox[0]) bbox[0] = (int)x; if ((int)y < bbox[1]) bbox[1] = (int)y;
                       if ((int)x > bbox[2]) bbox[2] = (int)x; if ((int)y > bbox[3]) bbox[3] = (int)y; }
            }
        }
    }
    fclose(f);
    sys->UnlockRect(); sys->Release();
    return true;
}

// count pixels of an exact color (RGB mask) in a saved .rgba file
static int CountColor(const char* name, int color) {
    char path[MAX_PATH]; sprintf(path, "%s\\%s.rgba", g_outDir, name);
    FILE* f = nullptr; fopen_s(&f, path, "rb");
    if (!f) return -1;
    static BYTE buf[RT_W * RT_H * 4];
    size_t got = fread(buf, 1, sizeof(buf), f); fclose(f);
    if (got != sizeof(buf)) return -2;
    DWORD want = kRGB[color];
    int n = 0;
    for (size_t i = 0; i < sizeof(buf); i += 4) {
        DWORD px = *(const DWORD*)(buf + i);
        if ((px & 0x00FFFFFFu) == want) n++;
    }
    return n;
}

// load a saved .rgba into a malloc'd buffer (for in-suite equality checks)
static BYTE* LoadPixels(const char* name, size_t* outSize) {
    char path[MAX_PATH]; sprintf(path, "%s\\%s.rgba", g_outDir, name);
    FILE* f = nullptr; fopen_s(&f, path, "rb");
    if (!f) return nullptr;
    fseek(f, 0, SEEK_END); long sz = ftell(f); fseek(f, 0, SEEK_SET);
    BYTE* buf = (BYTE*)malloc((size_t)sz);
    if (!buf || fread(buf, 1, (size_t)sz, f) != (size_t)sz) { free(buf); fclose(f); return nullptr; }
    fclose(f); *outSize = (size_t)sz; return buf;
}

static bool PixelsEqual(const char* a, const char* b, bool* missing) {
    *missing = false;
    size_t sa = 0, sb = 0;
    BYTE* ba = LoadPixels(a, &sa); BYTE* bb = LoadPixels(b, &sb);
    if (!ba || !bb) { *missing = true; if (ba) free(ba); if (bb) free(bb); return false; }
    bool eq = (sa == sb) && (memcmp(ba, bb, sa) == 0);
    free(ba); free(bb);
    return eq;
}

static IDirect3DSurface9* g_ds = nullptr; // explicit depth-stencil surface (device created without auto DS)
static bool g_dsBound = false;            // depth-stencil currently bound (cleared for S14 back-buffer phase)

static void SetClearColor(IDirect3DDevice9* dev, DWORD clr) {
    // Clear target AND depth-stencil: a freshly created DS surface has undefined content,
    // and with ZEnable on, stale depth would cull every quad (the first smoke run's failure).
    dev->Clear(0, nullptr, D3DCLEAR_TARGET | (g_dsBound ? D3DCLEAR_ZBUFFER : 0), clr, 1.0f, 0);
}

// float-valued render states (FOGDENSITY/FOGSTART/FOGEND): pass the IEEE-754 bit
// pattern, the encoding D3D9 float states use. (Smoke run verifies via the S10
// self-checks; if fog shows no effect the encoding is flipped to a plain value.)
static void SetFogFloat(IDirect3DDevice9* dev, DWORD state, float v) {
    DWORD bits; memcpy(&bits, &v, 4);
    dev->SetRenderState((D3DRENDERSTATETYPE)state, bits);
}

// quad helper: writes 4 verts (screen coords under default ortho) + 6 indices
static void QuadVerts(V32* v, int base, float l, float t, float r, float b, float z, float nznx) {
    v[base + 0] = { l, t, z, 0, 0, nznx, 0, 0 };
    v[base + 1] = { r, t, z, 0, 0, nznx, 1, 0 };
    v[base + 2] = { l, b, z, 0, 0, nznx, 0, 1 };
    v[base + 3] = { r, b, z, 0, 0, nznx, 1, 1 };
}
// Winding: the early probe (winding-isolation, both conventions under suite states)
// decides which index pattern is front-facing under D3DCULL_CCW on this driver; the
// suite uses the winning pattern. Convention A below = standard screen-space quad
// (TL,TR,BL / BL,TR,BR vertex order). If the probe verdict is B, flip all patterns.
static void QuadIdx(WORD* idx, int faceStart, int vertBase) {
    idx[faceStart*3 + 0] = (WORD)(vertBase + 0);
    idx[faceStart*3 + 1] = (WORD)(vertBase + 1);
    idx[faceStart*3 + 2] = (WORD)(vertBase + 2);
    idx[faceStart*3 + 3] = (WORD)(vertBase + 2);
    idx[faceStart*3 + 4] = (WORD)(vertBase + 1);
    idx[faceStart*3 + 5] = (WORD)(vertBase + 3);
}

// ================= shared resources =================
static bool g_noD3DX = false;   // capture flag: skip D3DX load entirely (diagnostic)
static IDirect3DDevice9* g_dev = nullptr;
static IDirect3DSurface9* g_rt = nullptr;
static IDirect3DTexture9* g_rtTex = nullptr;
static PFN_D3DXCreateMeshFVF g_pCreateMeshFVF = nullptr;
static PFN_D3DXCreateFontA g_pCreateFontA = nullptr;
static PFN_D3DXCreateSprite g_pCreateSprite = nullptr;
static ID3DXFont* g_font = nullptr;
static ID3DXSprite* g_sprite = nullptr;
static D3DPRESENT_PARAMETERS g_pp;   // present params used at creation (S14 Reset reuses them)
static DWORD g_rtFmt = D3DFMT_X8R8G8B8;   // RT format actually usable on this driver (21=A8, 22=X8)

// ================= Group U: UP-draw core (BVE subset/UP shapes) =================

// U0: baseline square, min0 num4 prim1 (sanity; R8-equivalent shape)
static void Case_U0() {
    const char* nm = "U0";
    V32 v[4]; QuadVerts(v, 0, 250, 150, 370, 270, 0.5f, -1.0f);
    WORD idx[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    SetClearColor(g_dev, CLR_BLACK);
    SetMat(g_dev, C_BLUE, 255);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    g_dev->BeginScene();
    int hr = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 1, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    int nb; int bb[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, nm, &nb, bb);
    int self = (hr == D3D_OK || hr == SUCCEEDED(hr)) && nb > 6000 &&
        bb[0] >= 250 - TOL && bb[2] <= 370 + TOL && bb[1] >= 150 - TOL && bb[3] <= 270 + TOL &&
        CountColor(nm, C_BLUE) > 6000;   // U0 is the minidx-S0 TRIANGLE (~7200 px), not a square
    RecCase(nm, hr, nb, bb, self, self ? "" : "U0 baseline failed");
}

// U1: ONE 30-entry array; THREE consecutive draws in one frame (BVE subset shape):
//   D1 red  min=6  num=4  prim=2  (entries 6..9 square)
//   D2 green min=0 num=6  prim=3  (entries 0..5 square+tri)
//   D3 cyan min=10 num=20 prim=10 (entries 10..29 five squares)
// data = whole array head, absolute indices. gen3 fails D1/D3 (MinIndex>0 window).
static void Case_U1() {
    const char* nm = "U1";
    V32 v[30] = {};
    // entries 0..3: green square (300,40)-(420,160); 4..5: triangle extras
    QuadVerts(v, 0, 300, 40, 420, 160, 0.5f, -1.0f);
    v[4] = { 360, 200, 0.5f, 0, 0, -1, 0.5f, 0.5f };
    v[5] = { 480, 200, 0.5f, 0, 0, -1, 0.5f, 0.5f };
    // entries 6..9: red square (60,40)-(180,160)
    QuadVerts(v, 6, 60, 40, 180, 160, 0.5f, -1.0f);
    // entries 10..29: five cyan squares (row y=250..370)
    static const float xs[5] = { 40, 160, 280, 400, 520 };
    for (int g = 0; g < 5; ++g) QuadVerts(v, 10 + g * 4, xs[g], 250, xs[g] + 100, 370, 0.5f, -1.0f);
    WORD idxD1[6] = {6,7,8, 8,7,9};
    WORD idxD2[9] = {0,1,2, 2,1,3, 1,5,4};
    WORD idxD3[30];
    for (int g = 0; g < 5; ++g) {
        int b = 10 + g * 4;
        idxD3[g*6+0] = (WORD)b; idxD3[g*6+1] = (WORD)(b+1); idxD3[g*6+2] = (WORD)(b+2);
        idxD3[g*6+3] = (WORD)(b+2); idxD3[g*6+4] = (WORD)(b+1); idxD3[g*6+5] = (WORD)(b+3);
    }
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    g_dev->BeginScene();
    SetMat(g_dev, C_RED, 255);
    int hr1 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 6, 4, 2, idxD1, D3DFMT_INDEX16, v, STRIDE32);
    SetMat(g_dev, C_GREEN, 255);
    int hr2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 6, 3, idxD2, D3DFMT_INDEX16, v, STRIDE32);
    SetMat(g_dev, C_CYAN, 255);
    int hr3 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 10, 20, 10, idxD3, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    int nb; int bb[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, nm, &nb, bb);
    int red = CountColor(nm, C_RED), green = CountColor(nm, C_GREEN), cyan = CountColor(nm, C_CYAN);
    // expected: red square 120x120=14400; green square+tri ~14400+half-tri; cyan 5*100*120=60000
    int self = SUCCEEDED(hr1) && SUCCEEDED(hr2) && SUCCEEDED(hr3) &&
        red > 13000 && red < 16000 && green > 13000 && cyan > 55000 &&
        bb[0] >= 40 - TOL && bb[2] <= 620 + TOL && bb[1] >= 40 - TOL && bb[3] <= 370 + TOL;
    char note[128]; sprintf(note, "hr=%d/%d/%d red=%d green=%d cyan=%d", hr1, hr2, hr3, red, green, cyan);
    RecCase(nm, hr1 | hr2 | hr3, nb, bb, self, self ? note : note);
    if (!self) printf("  U1 NOTE %s\n", note);
}

// U2: texture x material overlay on consecutive draws (stage0 MODULATE from initial states):
//   D1 white material x checker texture  (left)    -> red+white checker visible
//   D2 yellow material x checker texture (top-right)-> red+yellow checker visible (modulate proof)
//   D3 green material, NO texture         (bottom-middle) -> pure green
//   D4 cyan material x stripes texture   (bottom-right)   -> cyan+black stripes visible
// Proves texture is actually sampled and modulated (not masked by other state).
static void Case_U2() {
    const char* nm = "U2";
    V32 v[16] = {};
    QuadVerts(v, 0, 60, 60, 300, 300, 0.5f, -1.0f);     // left: white x checker
    QuadVerts(v, 4, 340, 60, 580, 300, 0.5f, -1.0f);    // top-right: yellow x checker
    QuadVerts(v, 8, 300, 340, 380, 420, 0.5f, -1.0f);   // bottom-middle: plain green
    QuadVerts(v, 12, 400, 340, 580, 420, 0.5f, -1.0f);  // bottom-right: cyan x stripes
    WORD idx[24];
    for (int q = 0; q < 4; ++q) QuadIdx(idx, q * 2, q * 4); // faces 0..7 (2 per quad)
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    IDirect3DTexture9* texC = MakeTexture(g_dev, 0);   // red/white checker, alpha 255
    IDirect3DTexture9* texS = MakeTexture(g_dev, 2);   // red/blue stripes
    if (!texC || !texS) {
        RecCase(nm, E_FAIL, 0, kEmptyBB, 0, "texture create failed");
        if (texC) texC->Release(); if (texS) texS->Release(); return;
    }
    g_dev->BeginScene();
    SetMat(g_dev, C_WHITE, 255);
    g_dev->SetTexture(0, texC);
    // BVE subset pattern: ONE vertex-array head for every draw, and each draw's
    // [MinIndex, MinIndex+NumVertices) window MUST cover its ABSOLUTE indices —
    // indices outside the window are undefined behavior and this driver drops the
    // draw (measured: draws with min=0 num=4 + absolute indices >=4 vanished).
    int hr1 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    SetMat(g_dev, C_YELLOW, 255);
    int hr2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 4, 4, 2, idx + 6, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->SetTexture(0, nullptr);
    SetMat(g_dev, C_GREEN, 255);
    int hr3 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 8, 4, 1, idx + 12, D3DFMT_INDEX16, v, STRIDE32);
    SetMat(g_dev, C_WHITE, 255);
    g_dev->SetTexture(0, texS);
    int hr4 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 12, 4, 1, idx + 18, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    int nb; int bb[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, nm, &nb, bb);
    // region color counts from the saved frame
    char path[MAX_PATH]; sprintf(path, "%s\\%s.rgba", g_outDir, nm);
    FILE* f = nullptr; fopen_s(&f, path, "rb");
    int redL = 0, whiteL = 0, redR = 0, yelR = 0, greenM = 0, redBR = 0, blueBR = 0;
    if (f) {
        static BYTE buf[RT_W * RT_H * 4];
        if (fread(buf, 1, sizeof(buf), f) == sizeof(buf)) {
            for (UINT y = 60; y < 300; ++y) for (UINT x = 60; x < 300; ++x) {
                DWORD px = *(const DWORD*)(buf + (y * RT_W + x) * 4) & 0x00FFFFFF;
                if (px == 0x00FF0000) redL++; else if (px == 0x00FFFFFF) whiteL++;
            }
            for (UINT y = 60; y < 300; ++y) for (UINT x = 340; x < 580; ++x) {
                DWORD px = *(const DWORD*)(buf + (y * RT_W + x) * 4) & 0x00FFFFFF;
                if (px == 0x00FF0000) redR++; else if (px == 0x00FFFF00) yelR++;
            }
            for (UINT y = 340; y < 420; ++y) for (UINT x = 300; x < 380; ++x) {
                DWORD px = *(const DWORD*)(buf + (y * RT_W + x) * 4) & 0x00FFFFFF;
                if (px == 0x0000FF00) greenM++;
            }
            for (UINT y = 340; y < 420; ++y) for (UINT x = 400; x < 580; ++x) {
                DWORD px = *(const DWORD*)(buf + (y * RT_W + x) * 4) & 0x00FFFFFF;
                if (px == 0x00FF0000) redBR++; else if (px == 0x000000FF) blueBR++;
            }
        }
        fclose(f);
    } else { RecCase(nm, E_FAIL, 0, kEmptyBB, 0, "saved frame unreadable"); texC->Release(); texS->Release(); return; }
    int self = SUCCEEDED(hr1) && SUCCEEDED(hr2) && SUCCEEDED(hr3) && SUCCEEDED(hr4) &&
        redL > 20000 && whiteL > 20000 &&      // left: checker visible under white material
        redR > 20000 && yelR > 20000 &&        // top-right: modulate yellow x checker
        greenM > 2500 &&                       // bottom-middle: plain material, NO texture
        redBR > 2000 && blueBR > 2000;         // bottom-right: stripes under WHITE material
                                               // (D3/D4 are primCount=1 -> ~half-quad triangles)
    char note[160]; sprintf(note, "hr=%d/%d/%d/%d redL=%d whiteL=%d redR=%d yelR=%d greenM=%d redBR=%d blueBR=%d",
        hr1, hr2, hr3, hr4, redL, whiteL, redR, yelR, greenM, redBR, blueBR);
    RecCase(nm, hr1 | hr2 | hr3 | hr4, nb, bb, self, note);
    texC->Release(); texS->Release();
}

// U3: INDEX32 complement: D1 shape with INDEX32 indices at min=6, plus min0 control draw
static void Case_U3() {
    const char* nm = "U3";
    V32 v[10] = {};
    QuadVerts(v, 0, 60, 60, 180, 180, 0.5f, -1.0f);    // magenta square (entries 0..3)
    QuadVerts(v, 6, 300, 60, 420, 180, 0.5f, -1.0f);   // yellow square (entries 6..9)
    DWORD idx32[6] = {6,7,8, 8,7,9};
    WORD idx16[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    g_dev->BeginScene();
    SetMat(g_dev, C_MAGENTA, 255);
    int hr1 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 1, idx16, D3DFMT_INDEX16, v, STRIDE32);
    SetMat(g_dev, C_YELLOW, 255);
    int hr2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 6, 4, 1, idx32, D3DFMT_INDEX32, v, STRIDE32);
    g_dev->EndScene();
    int nb; int bb[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, nm, &nb, bb);
    int mag = CountColor(nm, C_MAGENTA), yel = CountColor(nm, C_YELLOW);
    // both draws are primCount=1 -> ONE triangle (~7200 px) each, not full quads
    int self = SUCCEEDED(hr1) && SUCCEEDED(hr2) && mag > 6000 && yel > 6000;
    char note[128]; sprintf(note, "hr=%d/%d mag=%d yel=%d", hr1, hr2, mag, yel);
    RecCase(nm, hr1 | hr2, nb, bb, self, note);
}

// U4: offset-pointer control: data = array + 6*stride, RELATIVE indices, min0 num4
// (must be identical on every build; guards the control path)
static void Case_U4() {
    const char* nm = "U4";
    V32 v[10] = {};
    QuadVerts(v, 0, 60, 60, 180, 180, 0.5f, -1.0f);
    QuadVerts(v, 6, 300, 60, 420, 180, 0.5f, -1.0f);
    WORD idxRel[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    g_dev->BeginScene();
    SetMat(g_dev, C_ORANGE, 255);
    int hr = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 1, idxRel, D3DFMT_INDEX16, v + 6, STRIDE32);
    g_dev->EndScene();
    int nb; int bb[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, nm, &nb, bb);
    int self = SUCCEEDED(hr) && nb > 6000 &&   // primCount=1 -> ONE triangle (~7200 px)
        bb[0] >= 300 - TOL && bb[2] <= 420 + TOL && bb[1] >= 60 - TOL && bb[3] <= 180 + TOL &&
        CountColor(nm, C_ORANGE) > 6000;
    RecCase(nm, hr, nb, bb, self, self ? "" : "U4 control failed");
}

// U5: managed VB + IB (D3DX mesh) -> SetStreamSource + SetIndices + DrawIndexed
// (the real index-buffer path, distinct from UP)
static void Case_U5() {
    const char* nm = "U5";
    if (!g_pCreateMeshFVF) { RecCase(nm, E_FAIL, 0, kEmptyBB, 0, "D3DX mesh unavailable"); return; }
    ID3DXMesh* mesh = nullptr;
    HRESULT hr = g_pCreateMeshFVF(2, 4, 0, VFV32, g_dev, &mesh);
    if (FAILED(hr) || !mesh) { RecCase(nm, hr, 0, kEmptyBB, 0, "mesh create failed"); return; }
    V32 quad[4]; QuadVerts(quad, 0, 250, 150, 370, 270, 0.5f, -1.0f);
    void* pv = nullptr;
    hr = mesh->LockVertexBuffer(0, &pv);
    if (SUCCEEDED(hr) && pv) { memcpy(pv, quad, sizeof(quad)); mesh->UnlockVertexBuffer(); }
    else { mesh->Release(); RecCase(nm, hr, 0, kEmptyBB, 0, "VB lock failed"); return; }
    void* pib = nullptr;
    hr = mesh->GetIndexBuffer(&pib);
    IDirect3DIndexBuffer9* ib = (IDirect3DIndexBuffer9*)pib;
    if (FAILED(hr) || !ib) { mesh->Release(); RecCase(nm, hr, 0, kEmptyBB, 0, "IB get failed"); return; }
    WORD idx[6] = {0,1,2, 2,1,3};
    void* pid = nullptr;
    hr = ib->Lock(0, 0, &pid, 0);
    if (SUCCEEDED(hr) && pid) { memcpy(pid, idx, sizeof(idx)); ib->Unlock(); }
    else { ib->Release(); mesh->Release(); RecCase(nm, hr, 0, kEmptyBB, 0, "IB lock failed"); return; }
    IDirect3DVertexBuffer9* vb = nullptr;
    mesh->GetVertexBuffer(&vb);
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    SetClearColor(g_dev, CLR_BLACK);
    SetMat(g_dev, C_GREEN, 255);
    g_dev->SetStreamSource(0, vb, 0, STRIDE32);
    g_dev->SetIndices(ib);
    g_dev->SetFVF(VFV32);
    g_dev->BeginScene();
    int hrD = g_dev->DrawIndexedPrimitive(D3DPT_TRIANGLELIST, 0, 0, 4, 0, 2);
    g_dev->EndScene();
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetIndices(nullptr);
    int nb; int bb[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, nm, &nb, bb);
    int self = SUCCEEDED(hrD) && nb > 13000 &&
        bb[0] >= 250 - TOL && bb[2] <= 370 + TOL && bb[1] >= 150 - TOL && bb[3] <= 270 + TOL &&
        CountColor(nm, C_GREEN) > 13000;
    char note[128]; sprintf(note, "drawIndexed hr=0x%08X green=%d", (unsigned)hrD, CountColor(nm, C_GREEN));
    RecCase(nm, hrD, nb, bb, self, note);
    vb->Release(); ib->Release(); mesh->Release();
}

// U6: D3DX mesh DrawSubset path: same mesh, DrawSubset(0)
static void Case_U6() {
    const char* nm = "U6";
    if (!g_pCreateMeshFVF) { RecCase(nm, E_FAIL, 0, kEmptyBB, 0, "D3DX mesh unavailable"); return; }
    ID3DXMesh* mesh = nullptr;
    HRESULT hr = g_pCreateMeshFVF(2, 4, 0, VFV32, g_dev, &mesh);
    if (FAILED(hr) || !mesh) { RecCase(nm, hr, 0, kEmptyBB, 0, "mesh create failed"); return; }
    V32 quad[4]; QuadVerts(quad, 0, 250, 150, 370, 270, 0.5f, -1.0f);
    void* pv = nullptr;
    hr = mesh->LockVertexBuffer(0, &pv);
    if (SUCCEEDED(hr) && pv) { memcpy(pv, quad, sizeof(quad)); mesh->UnlockVertexBuffer(); }
    void* pib = nullptr;
    mesh->GetIndexBuffer(&pib);
    IDirect3DIndexBuffer9* ib = (IDirect3DIndexBuffer9*)pib;
    WORD idx[6] = {0,1,2, 2,1,3};
    void* pid = nullptr;
    if (ib) { hr = ib->Lock(0, 0, &pid, 0); if (SUCCEEDED(hr) && pid) { memcpy(pid, idx, sizeof(idx)); ib->Unlock(); } }
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    SetClearColor(g_dev, CLR_BLACK);
    SetMat(g_dev, C_YELLOW, 255);
    g_dev->SetFVF(VFV32);
    g_dev->BeginScene();
    int hrD = mesh->DrawSubset(0);
    g_dev->EndScene();
    int nb; int bb[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, nm, &nb, bb);
    int self = SUCCEEDED(hrD) && nb > 13000 &&
        bb[0] >= 250 - TOL && bb[2] <= 370 + TOL && bb[1] >= 150 - TOL && bb[3] <= 270 + TOL &&
        CountColor(nm, C_YELLOW) > 13000;
    char note[128]; sprintf(note, "DrawSubset hr=0x%08X yel=%d", (unsigned)hrD, CountColor(nm, C_YELLOW));
    RecCase(nm, hrD, nb, bb, self, note);
    if (ib) ib->Release();
    mesh->Release();
}

// U7: subset UP shape: 12-vert mesh, 2 subsets of 2 faces each;
// CPU-copy VB (Lock READONLY) + IB (Lock(0,0,READONLY)); per subset
// DrawIndexedUserPrimitives(MinIndex=FaceStart*3, VertexStart, VertexCount, FaceCount,
// subset indices, INDEX16, WHOLE vertex copy, 32).
// subset0: min=0; subset1: min=6 (FaceStart=2) <- gen3 fails here (decisive MinIndex case)
static void Case_U7() {
    const char* nm = "U7";
    if (!g_pCreateMeshFVF) { RecCase(nm, E_FAIL, 0, kEmptyBB, 0, "D3DX mesh unavailable"); return; }
    ID3DXMesh* mesh = nullptr;
    HRESULT hr = g_pCreateMeshFVF(4, 12, 0, VFV32, g_dev, &mesh);
    if (FAILED(hr) || !mesh) { RecCase(nm, hr, 0, kEmptyBB, 0, "mesh create failed"); return; }
    V32 verts[12] = {};
    QuadVerts(verts, 0, 60, 60, 180, 180, 0.5f, -1.0f);    // subset0 square (verts 0..3)
    QuadVerts(verts, 6, 300, 60, 420, 180, 0.5f, -1.0f);   // subset1 square (verts 6..9)
    verts[4] = { 120, 200, 0.5f, 0,0,-1, 0,0 }; verts[5] = { 180, 220, 0.5f, 0,0,-1, 0,0 };
    verts[10] = { 360, 200, 0.5f, 0,0,-1, 0,0 }; verts[11] = { 420, 220, 0.5f, 0,0,-1, 0,0 };
    WORD idx[12] = {0,1,2, 2,1,3, 6,7,8, 8,7,9};  // faces 0-1 subset0, faces 2-3 subset1
    void* pv = nullptr;
    hr = mesh->LockVertexBuffer(0, &pv);
    if (SUCCEEDED(hr) && pv) { memcpy(pv, verts, sizeof(verts)); mesh->UnlockVertexBuffer(); }
    void* pib = nullptr;
    mesh->GetIndexBuffer(&pib);
    IDirect3DIndexBuffer9* ib = (IDirect3DIndexBuffer9*)pib;
    void* pid = nullptr;
    if (ib) { hr = ib->Lock(0, 0, &pid, 0); if (SUCCEEDED(hr) && pid) { memcpy(pid, idx, sizeof(idx)); ib->Unlock(); } }
    // CPU copies
    V32 cpVerts[12]; WORD cpIdx[12];
    void* prd = nullptr;
    hr = mesh->LockVertexBuffer(D3DLOCK_READONLY, &prd);
    if (SUCCEEDED(hr) && prd) { memcpy(cpVerts, prd, sizeof(cpVerts)); mesh->UnlockVertexBuffer(); }
    if (ib) { void* p2 = nullptr; hr = ib->Lock(0, 0, &p2, D3DLOCK_READONLY); if (SUCCEEDED(hr) && p2) { memcpy(cpIdx, p2, sizeof(cpIdx)); ib->Unlock(); } }
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    g_dev->BeginScene();
    SetMat(g_dev, C_RED, 255);
    int hr0 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 6, 2, cpIdx, D3DFMT_INDEX16, cpVerts, STRIDE32);
    SetMat(g_dev, C_BLUE, 255);
    // subset1: MinIndex = FaceStart*3 = 2*3 = 6, VertexStart=6, VertexCount=6, FaceCount=2
    int hr1 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 6, 6, 2, cpIdx + 6, D3DFMT_INDEX16, cpVerts, STRIDE32);
    g_dev->EndScene();
    int nb; int bb[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, nm, &nb, bb);
    int red = CountColor(nm, C_RED), blue = CountColor(nm, C_BLUE);
    // subset1 is the gen3-decisive draw: whole-array transfer must include verts 6..11.
    int self = SUCCEEDED(hr0) && SUCCEEDED(hr1) && red > 13000 && blue > 13000;
    char note[128]; sprintf(note, "hr0=0x%08X hr1=0x%08X red=%d blue=%d (subset1 min=6 = gen3-decisive)", (unsigned)hr0, (unsigned)hr1, red, blue);
    RecCase(nm, hr0 | hr1, nb, bb, self, note);
    if (ib) ib->Release();
    mesh->Release();
}

// ---- sample one pixel (RGB) from a saved RT frame (640x480 cases only) ----
static DWORD SampleRGB(const char* name, int x, int y) {
    char path[MAX_PATH]; sprintf(path, "%s\\%s.rgba", g_outDir, name);
    FILE* f = nullptr; fopen_s(&f, path, "rb");
    if (!f) return 0xDEADDEAD;
    long off = (long)(y * RT_W + x) * 4;
    fseek(f, off, SEEK_SET);
    BYTE b[4] = {0,0,0,0};
    size_t got = fread(b, 1, 4, f); fclose(f);
    if (got != 4) return 0xDEADDEAD;
    return b[0] | (b[1] << 8) | (b[2] << 16);   // RGB only
}

// ================= Group S: state transitions =================

// S1: initial-state re-application (BVE reapplies its init states every frame).
// Frame 1: init states + light + shaded quad. Then states are dirtied, init states
// re-applied, same quad drawn again -> frame 2 must equal frame 1 exactly.
static void Case_S1() {
    V32 v[4];
    v[0] = { 100, 100, 0.5f,  0.0f, 0.0f, -1.0f, 0, 0 };
    v[1] = { 300, 100, 0.5f,  0.6f, 0.0f, -0.8f, 1, 0 };
    v[2] = { 100, 300, 0.5f,  0.0f, 0.6f, -0.8f, 0, 1 };
    v[3] = { 300, 300, 0.5f,  0.6f, 0.6f, -0.8f, 1, 1 };
    WORD idx[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->SetRenderState(D3DRS_AMBIENT, 0x00000000);   // black ambient for a clean diffuse gradient
    SetLight0(g_dev, TRUE);
    SetMat(g_dev, C_WHITE, 255);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    g_dev->BeginScene();
    int hr1 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    int nb1; int bb1[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S1a", &nb1, bb1);
    // dirty states, then re-apply the init set and redraw the identical quad
    g_dev->SetRenderState(D3DRS_CULLMODE, D3DCULL_NONE);
    g_dev->SetRenderState(D3DRS_ZWRITEENABLE, FALSE);
    g_dev->SetRenderState(D3DRS_ALPHABLENDENABLE, FALSE);
    g_dev->SetRenderState(D3DRS_AMBIENT, 0xFFFFFFFF);
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetRenderState(D3DRS_AMBIENT, 0x00000000);
    SetLight0(g_dev, TRUE);   // frame 1 ran with the light on; without this frame 2 is black
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    int hr2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    int nb2; int bb2[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S1b", &nb2, bb2);
    bool missing; bool eq = PixelsEqual("S1a", "S1b", &missing);
    int self = SUCCEEDED(hr1) && SUCCEEDED(hr2) && nb1 > 30000 && !missing && eq;
    RecCase("S1a", hr1, nb1, bb1, self && nb1 > 30000, self ? "reapply frame equals frame1" : "S1 reapply MISMATCH");
    RecCase("S1b", hr2, nb2, bb2, self, eq ? "" : "S1b != S1a (re-apply failed)");
}

// S2: opaque -> transparent (ZWrite off, alpha<1, Ambient=Diffuse) -> opaque again.
// S2a textured variant, S2b plain-color variant. Geometry:
//   A red/white-checker opaque z=0.5 (100,100)-(300,300)
//   B transparent alpha=128 z=0.4 (200,200)-(400,400), ZWrite off
//   C opaque z=0.6 drawn last (250,100)-(450,250): occluded by A where they overlap (depth),
//     drawn over B where no A depth exists.
static void Case_S2() {
    V32 v[12];
    QuadVerts(v, 0, 100, 100, 300, 300, 0.5f, -1.0f);   // A
    QuadVerts(v, 4, 200, 200, 400, 400, 0.4f, -1.0f);   // B
    QuadVerts(v, 8, 250, 100, 450, 250, 0.6f, -1.0f);   // C
    WORD idx[18];
    for (int q = 0; q < 3; ++q) QuadIdx(idx, q * 2, q * 4);
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    IDirect3DTexture9* texC = MakeTexture(g_dev, 0);
    IDirect3DTexture9* texS = MakeTexture(g_dev, 2);
    if (!texC || !texS) { RecCase("S2a", E_FAIL, 0, kEmptyBB, 0, "tex fail"); RecCase("S2b", E_FAIL, 0, kEmptyBB, 0, "tex fail"); if (texC) texC->Release(); if (texS) texS->Release(); return; }
    // --- S2a textured ---
    g_dev->BeginScene();
    SetMat(g_dev, C_WHITE, 255);
    g_dev->SetTexture(0, texC);
    int hrA = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->SetRenderState(D3DRS_ZWRITEENABLE, FALSE);          // transparent => ZWrite off
    SetMat(g_dev, C_CYAN, 128);
    // BVE subset pattern: one vertex-array head for every draw; each draw's
    // [MinIndex, MinIndex+NumVertices) window must cover its ABSOLUTE indices
    // (indices outside the window are undefined behavior; this driver drops the draw).
    int hrB = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 4, 4, 2, idx + 6, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->SetRenderState(D3DRS_ZWRITEENABLE, TRUE);
    SetMat(g_dev, C_WHITE, 255);
    g_dev->SetTexture(0, texS);
    int hrC = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 8, 4, 2, idx + 12, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    g_dev->SetTexture(0, nullptr);
    int nbA; int bbA[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S2a", &nbA, bbA);
    // Sample points sit INSIDE checker/stripe blocks (block interiors) so anisotropic
    // filtering cannot blend a block boundary into the sample (measured: block-edge
    // samples returned blended colors like FF8080).
    DWORD pA = SampleRGB("S2a", 162, 162);       // A only: white checker block (2,2)
    DWORD pAB = SampleRGB("S2a", 262, 262);      // A blend B: mixed (not pure)
    DWORD pAC = SampleRGB("S2a", 287, 162);      // A occludes C: red checker block (7,2)
    DWORD pC = SampleRGB("S2a", 356, 162);       // C only: red stripe (block 4)
    // B only: cyan (alpha 128) still modulated by the persistent texC — sample INSIDE a
    // white checker block (texel 51.8 -> block (6,6)); the block-boundary sample at
    // (350,350) aniso-blended red+white and halved the result (measured 004040).
    DWORD pB = SampleRGB("S2a", 362, 362);
    int selfA = SUCCEEDED(hrA) && SUCCEEDED(hrB) && SUCCEEDED(hrC) &&
        (pA == 0x00FF0000 || pA == 0x00FFFFFF) &&
        ((pAB & 0x00FFFFFF) != 0x00FF0000 && (pAB & 0x00FFFFFF) != 0x00FFFFFF && (pAB & 0x00FFFFFF) != 0x0000FFFF) &&
        ((pAC == 0x00FF0000 || pAC == 0x00FFFFFF)) &&
        (pC == 0x00FF0000 || pC == 0x000000FF || pC == 0x00FFFFFF) &&
        // B is cyan at alpha=128 with blending on: over black it renders as half
        // intensity cyan (~0,127,127), not pure cyan.
        ((pB >> 16) & 0xFF) <= 12 && abs(((int)((pB >> 8) & 0xFF)) - 127) <= 12 && abs(((int)(pB & 0xFF)) - 127) <= 12;
    char noteA[160]; sprintf(noteA, "hrA=%d hrB=%d hrC=%d pA=%06X pAB=%06X pAC=%06X pC=%06X pB=%06X", hrA, hrB, hrC, pA, pAB, pAC, pC, pB);
    RecCase("S2a", hrA | hrB | hrC, nbA, bbA, selfA, noteA);
    // --- S2b plain ---
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    SetMat(g_dev, C_RED, 255);
    int hrA2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->SetRenderState(D3DRS_ZWRITEENABLE, FALSE);
    SetMat(g_dev, C_CYAN, 128);
    int hrB2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 4, 4, 2, idx + 6, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->SetRenderState(D3DRS_ZWRITEENABLE, TRUE);
    SetMat(g_dev, C_GREEN, 255);
    int hrC2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 8, 4, 2, idx + 12, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    int nbB; int bbB[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S2b", &nbB, bbB);
    DWORD qA = SampleRGB("S2b", 150, 150);       // red
    DWORD qAB = SampleRGB("S2b", 250, 250);      // cyan*0.5 + red*0.5 = (127,127,127)
    DWORD qAC = SampleRGB("S2b", 275, 150);      // C occluded by A -> red
    DWORD qC = SampleRGB("S2b", 350, 150);       // C only -> green
    DWORD qBC = SampleRGB("S2b", 350, 225);      // C over B (no A depth) -> green
    DWORD qB = SampleRGB("S2b", 350, 350);       // B only -> cyan
    int selfB = SUCCEEDED(hrA2) && SUCCEEDED(hrB2) && SUCCEEDED(hrC2) &&
        qA == 0x00FF0000 &&
        // B (cyan, alpha 128) over A (red): cyan*0.5 + red*0.5 = (127,127,127)
        abs(((int)((qAB >> 16) & 0xFF)) - 127) <= 12 && abs(((int)((qAB >> 8) & 0xFF)) - 127) <= 12 && abs(((int)(qAB & 0xFF)) - 127) <= 12 &&
        qAC == 0x00FF0000 && qC == 0x0000FF00 && qBC == 0x0000FF00 &&
        // B only: cyan at alpha 128 over black -> (~0,127,127), not pure cyan
        ((qB >> 16) & 0xFF) <= 12 && abs(((int)((qB >> 8) & 0xFF)) - 127) <= 12 && abs(((int)(qB & 0xFF)) - 127) <= 12;
    char noteB[160]; sprintf(noteB, "hrA=%d hrB=%d hrC=%d qA=%06X qAB=%06X qAC=%06X qC=%06X qBC=%06X qB=%06X", hrA2, hrB2, hrC2, qA, qAB, qAC, qC, qBC, qB);
    RecCase("S2b", hrA2 | hrB2 | hrC2, nbB, bbB, selfB, noteB);
    texC->Release(); texS->Release();
}

// S3: alpha test discards alpha-0 texels (kind-1 texture: alpha-0 blocks carry RGB red).
// S3a: AlphaTest ref=128 Greater -> only white blocks survive (red discarded -> black bg).
// S3b: AlphaTest OFF + blend OFF -> both blocks visible (white + red). (Two states varied
//      together; documented in README. The pair proves the discard behavior.)
static void Case_S3() {
    V32 v[4]; QuadVerts(v, 0, 200, 120, 440, 360, 0.5f, -1.0f);
    WORD idx[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    IDirect3DTexture9* tex = MakeTexture(g_dev, 1);
    if (!tex) { RecCase("S3a", E_FAIL, 0, kEmptyBB, 0, "tex fail"); RecCase("S3b", E_FAIL, 0, kEmptyBB, 0, "tex fail"); return; }
    SetMat(g_dev, C_WHITE, 255);
    g_dev->SetTexture(0, tex);
    // S3a
    g_dev->SetRenderState(D3DRS_ALPHATESTENABLE, TRUE);
    g_dev->SetRenderState(D3DRS_ALPHAREF, 128);
    g_dev->SetRenderState(D3DRS_ALPHAFUNC, D3DCMP_GREATER);
    g_dev->BeginScene();
    int hr1 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    int nb1; int bb1[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S3a", &nb1, bb1);
    int white1 = 0, red1 = 0;
    for (UINT y = 120; y < 360; ++y) for (UINT x = 200; x < 440; ++x) {
        DWORD px = SampleRGB("S3a", (int)x, (int)y);
        if (px == 0x00FFFFFF) white1++; else if (px == 0x00FF0000) red1++;
    }
    int self1 = SUCCEEDED(hr1) && white1 > 20000 && red1 < 500;
    char note1[128]; sprintf(note1, "hr=%d white=%d red=%d (alpha-test ref128 discards alpha-0 red blocks)", hr1, white1, red1);
    RecCase("S3a", hr1, nb1, bb1, self1, note1);
    // S3b
    g_dev->SetRenderState(D3DRS_ALPHATESTENABLE, FALSE);
    g_dev->SetRenderState(D3DRS_ALPHABLENDENABLE, FALSE);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    int hr2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    int nb2; int bb2[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S3b", &nb2, bb2);
    int white2 = 0, red2 = 0;
    for (UINT y = 120; y < 360; ++y) for (UINT x = 200; x < 440; ++x) {
        DWORD px = SampleRGB("S3b", (int)x, (int)y);
        if (px == 0x00FFFFFF) white2++; else if (px == 0x00FF0000) red2++;
    }
    int self2 = SUCCEEDED(hr2) && white2 > 20000 && red2 > 20000;
    char note2[128]; sprintf(note2, "hr=%d white=%d red=%d (alphatest+blend off -> both blocks visible)", hr2, white2, red2);
    RecCase("S3b", hr2, nb2, bb2, self2, note2);
    tex->Release();
}

// S4: blend states on a translucent quad over a red background:
// S4a SrcAlpha/InvSrcAlpha (init default), S4b SrcAlpha/One, S4c blend disabled.
static void Case_S4() {
    V32 bg[4]; QuadVerts(bg, 0, 0, 0, RT_W, RT_H, 0.9f, -1.0f);
    V32 q[4];  QuadVerts(q, 0, 200, 150, 440, 390, 0.5f, -1.0f);
    WORD bgIdx[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    struct { const char* nm; int src; int dst; BOOL blend; DWORD expR, expG, expB; } cfg[3] = {
        { "S4a", D3DBLEND_SRCALPHA, D3DBLEND_INVSRCALPHA, TRUE,  127, 0, 127 },
        { "S4b", D3DBLEND_SRCALPHA, D3DBLEND_ONE,          TRUE,  255, 0, 127 },
        { "S4c", D3DBLEND_ONE,     D3DBLEND_ZERO,          FALSE, 0, 0, 255 },
    };
    for (int c = 0; c < 3; ++c) {
        SetClearColor(g_dev, CLR_BLACK);
        g_dev->BeginScene();
        SetMat(g_dev, C_RED, 255);
        g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, bgIdx, D3DFMT_INDEX16, bg, STRIDE32);
        g_dev->SetRenderState(D3DRS_ALPHABLENDENABLE, cfg[c].blend);
        g_dev->SetRenderState(D3DRS_SRCBLEND, cfg[c].src);
        g_dev->SetRenderState(D3DRS_DESTBLEND, cfg[c].dst);
        SetMat(g_dev, C_BLUE, 128);
        int hr = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, bgIdx, D3DFMT_INDEX16, q, STRIDE32);
        g_dev->EndScene();
        int nb; int bb[4] = {-1,-1,-1,-1};
        SavePixels(g_dev, g_rt, cfg[c].nm, &nb, bb);
        DWORD p = SampleRGB(cfg[c].nm, 320, 270);
        // SampleRGB packs B|G<<8|R<<16: red is the HIGH byte.
        int self = SUCCEEDED(hr) &&
            abs(((int)((p >> 16) & 0xFF)) - (int)cfg[c].expR) <= 12 &&
            abs(((int)((p >> 8) & 0xFF)) - (int)cfg[c].expG) <= 12 &&
            abs(((int)(p & 0xFF)) - (int)cfg[c].expB) <= 12;
        char note[96]; sprintf(note, "hr=%d center=%06X expect~%02X%02X%02X", hr, p, (int)cfg[c].expR, (int)cfg[c].expG, (int)cfg[c].expB);
        RecCase(cfg[c].nm, hr, nb, bb, self, note);
    }
}

// S5: depth occlusion. Front magenta z=0.3 (150,150)-(350,350), back cyan z=0.7 (250,250)-(450,450).
// S5a: ZEnable useZBuffer, back drawn first -> overlap shows FRONT (occlusion works).
// S5b: ZEnable off, front drawn first -> overlap shows BACK (no depth test). Proves the Z state matters.
static void Case_S5() {
    V32 front[4]; QuadVerts(front, 0, 150, 150, 350, 350, 0.3f, -1.0f);
    V32 back[4];  QuadVerts(back, 0, 250, 250, 450, 450, 0.7f, -1.0f);
    WORD idx[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    // S5a
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    SetMat(g_dev, C_CYAN, 255);
    g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, back, STRIDE32);
    SetMat(g_dev, C_MAGENTA, 255);
    int hr1 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, front, STRIDE32);
    g_dev->EndScene();
    int nb1; int bb1[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S5a", &nb1, bb1);
    DWORD pOverlap = SampleRGB("S5a", 300, 300);   // must be magenta (front occludes)
    DWORD pBack = SampleRGB("S5a", 400, 400);      // back-only region: cyan
    int self1 = SUCCEEDED(hr1) && pOverlap == 0x00FF00FF && pBack == 0x0000FFFF;
    char note1[96]; sprintf(note1, "hr=%d overlap=%06X back=%06X", hr1, pOverlap, pBack);
    RecCase("S5a", hr1, nb1, bb1, self1, note1);
    // S5b
    g_dev->SetRenderState(D3DRS_ZENABLE, D3DZB_FALSE);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    SetMat(g_dev, C_MAGENTA, 255);
    g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, front, STRIDE32);
    SetMat(g_dev, C_CYAN, 255);
    int hr2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, back, STRIDE32);
    g_dev->EndScene();
    g_dev->SetRenderState(D3DRS_ZENABLE, D3DZB_TRUE);
    int nb2; int bb2[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S5b", &nb2, bb2);
    DWORD pOverlap2 = SampleRGB("S5b", 300, 300);  // must be cyan (back drawn last, no depth)
    int self2 = SUCCEEDED(hr2) && pOverlap2 == 0x0000FFFF;
    char note2[96]; sprintf(note2, "hr=%d overlap=%06X (ZEnable off -> back wins)", hr2, pOverlap2);
    RecCase("S5b", hr2, nb2, bb2, self2, note2);
}

// S6: cull modes on one CCW-front triangle (100,100)-(500,100)-(100,400).
// S6a CCW (init default) -> drawn; S6b CW -> culled (frame legitimately empty, ec=0);
// S6c NONE -> drawn.
static void Case_S6() {
    V32 v[3] = {
        { 100, 100, 0.5f, 0, 0, -1, 0, 0 },
        { 500, 100, 0.5f, 0, 0, -1, 1, 0 },
        { 100, 400, 0.5f, 0, 0, -1, 0, 1 },
    };
    WORD idx[3] = {0,1,2};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    struct { const char* nm; DWORD cull; int expectDrawn; } cfg[3] = {
        { "S6a", D3DCULL_CCW, 1 }, { "S6b", D3DCULL_CW, 0 }, { "S6c", D3DCULL_NONE, 1 },
    };
    for (int c = 0; c < 3; ++c) {
        SetClearColor(g_dev, CLR_BLACK);
        g_dev->SetRenderState(D3DRS_CULLMODE, cfg[c].cull);
        g_dev->BeginScene();
        SetMat(g_dev, C_GREEN, 255);
        int hr = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 3, 1, idx, D3DFMT_INDEX16, v, STRIDE32);
        g_dev->EndScene();
        int nb; int bb[4] = {-1,-1,-1,-1};
        SavePixels(g_dev, g_rt, cfg[c].nm, &nb, bb);
        int self;
        if (cfg[c].expectDrawn) self = SUCCEEDED(hr) && nb > 50000 && CountColor(cfg[c].nm, C_GREEN) > 50000;
        else self = SUCCEEDED(hr) && nb == 0;   // fully culled: empty frame is the CORRECT result
        char note[96]; sprintf(note, "hr=%d nonBlack=%d expectDrawn=%d", hr, nb, cfg[c].expectDrawn);
        RecCase(cfg[c].nm, hr, nb, bb, self, note, cfg[c].expectDrawn);
    }
}

// S7: sampler addressing Wrap vs Clamp on a border texture with UV spanning 0..3.
// Wrap -> three red + three blue border columns; Clamp -> one red edge + blue-stretched field.
static void Case_S7() {
    V32 v[4] = {
        { 60, 60, 0.5f, 0, 0, -1, 0.0f, 0.0f },
        { 580, 60, 0.5f, 0, 0, -1, 3.0f, 0.0f },
        { 60, 300, 0.5f, 0, 0, -1, 0.0f, 1.0f },
        { 580, 300, 0.5f, 0, 0, -1, 3.0f, 1.0f },
    };
    WORD idx[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    IDirect3DTexture9* tex = MakeTexture(g_dev, 3);
    if (!tex) { RecCase("S7a", E_FAIL, 0, kEmptyBB, 0, "tex fail"); RecCase("S7b", E_FAIL, 0, kEmptyBB, 0, "tex fail"); return; }
    g_dev->SetTexture(0, tex);
    SetMat(g_dev, C_WHITE, 255);
    struct { const char* nm; DWORD addr; } cfg[2] = { { "S7a", D3DTADDRESS_WRAP }, { "S7b", D3DTADDRESS_CLAMP } };
    for (int c = 0; c < 2; ++c) {
        g_dev->SetSamplerState(0, D3DSAMP_ADDRESSU, cfg[c].addr);
        g_dev->SetSamplerState(0, D3DSAMP_ADDRESSV, cfg[c].addr);
        SetClearColor(g_dev, CLR_BLACK);
        g_dev->BeginScene();
        int hr = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
        g_dev->EndScene();
        int nb; int bb[4] = {-1,-1,-1,-1};
        SavePixels(g_dev, g_rt, cfg[c].nm, &nb, bb);
        // Border columns are 1 texel wide (~2.7 px on screen) and get blended by the
        // mag/min filters, so count by channel dominance instead of exact color.
        int red = 0, blue = 0;
        for (UINT y = 60; y < 300; ++y) for (UINT x = 60; x < 580; ++x) {
            DWORD px = SampleRGB(cfg[c].nm, (int)x, (int)y);
            int R = (int)((px >> 16) & 0xFF), G = (int)((px >> 8) & 0xFF), B = (int)(px & 0xFF);
            if (R > 150 && G < 120) red++;
            else if (B > 150 && R < 120) blue++;
        }
        int self;
        if (c == 0) self = SUCCEEDED(hr) && red > 400 && red < 8000 && blue > 150 && blue < 8000;   // repeated borders
        else self = SUCCEEDED(hr) && red > 200 && red < 8000 && blue > 60000;                        // clamp: blue field
        char note[96]; sprintf(note, "hr=%d red=%d blue=%d addr=%s", hr, red, blue, c == 0 ? "wrap" : "clamp");
        RecCase(cfg[c].nm, hr, nb, bb, self, note);
    }
    tex->Release();
}

// S8: projection switching on identical world geometry (quad +/-30 around (0,0,100)):
// S8a screen ortho, S8b perspective (m11=m22=1, zn=1, zf=2000), S8c narrower-fov perspective
// (m22=1.732). Different projections -> different pixel extents.
static void Case_S8() {
    // S8a uses the screen-space ortho (SetOrthoLH maps world [0,640]x[0,480] to the
    // screen), so its quad sits at the ortho center (320,240); a quad at the world
    // origin is almost entirely clipped (measured: only the positive quadrant
    // survived, 30x30 at screen (0,0)). S8b/S8c use view-space perspective, so their
    // quad sits at the origin in front of the camera.
    V32 vOrtho[4] = {
        { 290, 210, 100, 0, 0, -1, 0, 0 }, { 350, 210, 100, 0, 0, -1, 1, 0 },
        { 290, 270, 100, 0, 0, -1, 0, 1 },  { 350, 270, 100, 0, 0, -1, 1, 1 },
    };
    V32 vPersp[4] = {
        { -30, -30, 100, 0, 0, -1, 0, 0 }, { 30, -30, 100, 0, 0, -1, 1, 0 },
        { -30, 30, 100, 0, 0, -1, 0, 1 },  { 30, 30, 100, 0, 0, -1, 1, 1 },
    };
    WORD idx[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    SetMat(g_dev, C_YELLOW, 255);
    // Perspective (S8b/S8c) flips the on-screen winding of this quad pattern, so run the
    // whole case with culling off (the case measures projection extents, not winding).
    g_dev->SetRenderState(D3DRS_CULLMODE, D3DCULL_NONE);
    // S8a ortho
    SetOrthoLH(g_dev, RT_W, RT_H);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    int hr1 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, vOrtho, STRIDE32);
    g_dev->EndScene();
    int nb1; int bb1[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S8a", &nb1, bb1);
    // S8b perspective
    {
        D3DMATRIX p; ZeroMemory(&p, sizeof(p));
        // LH perspective: _34=1, _44=0 -> clip.w = z (the old w=1 form clipped everything).
        p._11 = 1.0f; p._22 = 1.0f; p._33 = 2000.0f / 1999.0f; p._43 = -2000.0f / 1999.0f;
        p._34 = 1.0f; p._44 = 0.0f;
        g_dev->SetTransform(D3DTS_PROJECTION, &p);
    }
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    int hr2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, vPersp, STRIDE32);
    g_dev->EndScene();
    int nb2; int bb2[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S8b", &nb2, bb2);
    // S8c narrower fov
    {
        D3DMATRIX p; ZeroMemory(&p, sizeof(p));
        p._11 = 1.0f; p._22 = 1.732f; p._33 = 2000.0f / 1999.0f; p._43 = -2000.0f / 1999.0f;
        p._34 = 1.0f; p._44 = 0.0f;
        g_dev->SetTransform(D3DTS_PROJECTION, &p);
    }
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    int hr3 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, vPersp, STRIDE32);
    g_dev->EndScene();
    int nb3; int bb3[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S8c", &nb3, bb3);
    int self = SUCCEEDED(hr1) && SUCCEEDED(hr2) && SUCCEEDED(hr3) &&
        nb1 > 1000 && nb2 > 1000 && nb3 > 1000 &&
        CountColor("S8a", C_YELLOW) > 1000 && CountColor("S8b", C_YELLOW) > 1000 && CountColor("S8c", C_YELLOW) > 1000 &&
        (bb1[2] - bb1[0]) != (bb2[2] - bb2[0]) && (bb2[3] - bb2[1]) != (bb3[3] - bb3[1]);   // S8c differs in m22 -> height, not width
    char note[160]; sprintf(note, "hr=%d/%d/%d w_a=%d w_b=%d w_c=%d", hr1, hr2, hr3, bb1[2]-bb1[0], bb2[2]-bb2[0], bb3[2]-bb3[0]);
    RecCase("S8a", hr1, nb1, bb1, self, note);
    RecCase("S8b", hr2, nb2, bb2, self, note);
    RecCase("S8c", hr3, nb3, bb3, self, note);
}

// S9: state-readback + light toggle pattern:
// GetRenderState(Ambient) -> Ambient=Black -> SetLight(directional) -> EnableLight(true)
// -> draw shaded quad (varying normals) -> EnableLight(false) -> restore Ambient.
// S9b control: lights off + white ambient -> flat color (no gradient).
static void Case_S9() {
    V32 v[4];
    // Normals chosen so the N.L gradient spans the full bright->dark range under EITHER
    // directional-light sign convention (an earlier set capped N.L at 0.707,
    // so the bright band was unreachable). Light direction is (0,-1,1) normalized;
    // corner N.L values are {1, 0, 0.5, 0} under +L and {0, 1, 0, 0.5} under -L.
    v[0] = { 100, 100, 0.5f,  0.0f, -0.7071f,  0.7071f, 0, 0 };
    v[1] = { 400, 100, 0.5f,  0.0f,  0.7071f, -0.7071f, 1, 0 };
    v[2] = { 100, 400, 0.5f,  0.0f,  0.0f,     0.7071f, 0, 1 };
    v[3] = { 400, 400, 0.5f,  0.0f,  0.0f,    -0.7071f, 1, 1 };
    WORD idx[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    // --- S9a lit (b4 sequence): lighting ON + directional light + black ambient ---
    g_dev->SetRenderState(D3DRS_LIGHTING, TRUE);
    SetClearColor(g_dev, CLR_BLACK);
    DWORD savedAmbient = 0;
    g_dev->GetRenderState(D3DRS_AMBIENT, &savedAmbient);          // read-back
    g_dev->SetRenderState(D3DRS_AMBIENT, 0x00000000);             // black ambient
    D3DLIGHT9 l; ZeroMemory(&l, sizeof(l));
    l.Type = D3DLIGHT_DIRECTIONAL;
    l.Direction = { 0.0f, -1.0f, 1.0f };
    l.Diffuse = { 1, 1, 1, 1 };
    l.Ambient = { 0, 0, 0, 1 };                                   // no ambient wash -> pure N.L gradient
    g_dev->SetLight(0, &l);
    g_dev->LightEnable(0, TRUE);
    SetMat(g_dev, C_WHITE, 255);
    g_dev->BeginScene();
    int hr1 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    g_dev->LightEnable(0, FALSE);                                 // lights off
    g_dev->SetRenderState(D3DRS_AMBIENT, savedAmbient);           // restore
    int nb1; int bb1[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S9a", &nb1, bb1);
    int bright = 0, mid = 0, dark = 0;
    for (UINT y = 100; y < 400; ++y) for (UINT x = 100; x < 400; ++x) {
        DWORD px = SampleRGB("S9a", (int)x, (int)y);
        int r = (int)((px >> 16) & 0xFF);                  // red channel (grayscale gradient)
        if (r >= 200) bright++; else if (r <= 30) dark++; else if (r >= 60 && r <= 160) mid++;
    }
    int self1 = SUCCEEDED(hr1) && bright > 500 && dark > 500 && mid > 500;
    char note1[128]; sprintf(note1, "hr=%d bright=%d mid=%d dark=%d (N.L gradient visible)", hr1, bright, mid, dark);
    RecCase("S9a", hr1, nb1, bb1, self1, note1);
    // --- S9b flat control: lighting stays ON, lights off, white ambient -> ambient-only flat ---
    g_dev->SetRenderState(D3DRS_AMBIENT, 0xFFFFFFFF);             // white ambient, lights off -> flat
    SetClearColor(g_dev, CLR_BLACK);
    SetMat(g_dev, C_RED, 255);
    g_dev->BeginScene();
    int hr2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    g_dev->SetRenderState(D3DRS_AMBIENT, 0x00000000);
    int nb2; int bb2[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S9b", &nb2, bb2);
    int red = CountColor("S9b", C_RED);
    int self2 = SUCCEEDED(hr2) && red > 80000;                    // ~90000 px quad, flat red
    char note2[96]; sprintf(note2, "hr=%d red=%d (flat, lights off)", hr2, red);
    RecCase("S9b", hr2, nb2, bb2, self2, note2);
}

// S10: fog. Perspective view, three white quads at z=50/500/1500 (constant screen size).
// S10a EXP density=0.001 fogcolor=223 (suite defaults); S10b LINEAR start=100 end=2000;
// S10c fog off. Far quad must shift toward the fog color; near quad stays white.
static void Case_S10() {
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev);
    // Perspective view: LH perspective needs _34=1, _44=0 so clip.w = z.
    // The previous w=1 matrix clipped every quad (clip.z >> w). zn=10, zf=2000 contains
    // the quads at z=50/500/1500. _11=_22=1.0 + world extent scaled by z (e=0.3*z) keep
    // the quads at CONSTANT screen size (design intent of this case).
    {
        D3DMATRIX p; ZeroMemory(&p, sizeof(p));
        const float zn = 10.0f, zf = 2000.0f;
        p._11 = 1.0f; p._22 = 1.0f;
        p._33 = zf / (zf - zn); p._43 = -zn * zf / (zf - zn);
        p._34 = 1.0f; p._44 = 0.0f;
        g_dev->SetTransform(D3DTS_PROJECTION, &p);
    }
    g_dev->SetRenderState(D3DRS_CULLMODE, D3DCULL_NONE);   // fog case: no winding dependency
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    // quads: NDC centers x=-0.6/0/0.6, half-extent 0.3 NDC -> world extent 0.3*z
    float zs[3] = { 50.0f, 500.0f, 1500.0f };
    float cx[3] = { -0.6f, 0.0f, 0.6f };
    V32 quads[3][4];
    for (int i = 0; i < 3; ++i) {
        float e = 0.3f * zs[i];
        float xc = cx[i] * zs[i];
        quads[i][0] = { xc - e, -e, zs[i], 0, 0, -1, 0, 0 };
        quads[i][1] = { xc + e, -e, zs[i], 0, 0, -1, 1, 0 };
        quads[i][2] = { xc - e,  e, zs[i], 0, 0, -1, 0, 1 };
        quads[i][3] = { xc + e,  e, zs[i], 0, 0, -1, 1, 1 };
    }
    WORD idx[6] = {0,1,2, 2,1,3};
    SetMat(g_dev, C_WHITE, 255);
    g_dev->SetRenderState(D3DRS_FOGCOLOR, 0xFFDFDFDF);            // 223 gray (default color channels)
    struct { const char* nm; int mode; } cfg[3] = { { "S10a", 1 }, { "S10b", 2 }, { "S10c", 0 } };
    // screen positions of quad centers (NDC -> pixels): x=(ndc+1)*320, y=(1-ndc)*240
    int sx[3] = { (int)((-0.6f + 1) * 320), 320, (int)((0.6f + 1) * 320) };
    for (int c = 0; c < 3; ++c) {
        g_dev->SetRenderState(D3DRS_FOGENABLE, cfg[c].mode != 0);
        if (cfg[c].mode == 1) {   // EXP (bq.cs: FOGTABLEMODE, not FOGVERTEXMODE)
            g_dev->SetRenderState(D3DRS_FOGTABLEMODE, D3DFOG_EXP);
            SetFogFloat(g_dev, D3DRS_FOGDENSITY, 0.001f);
        } else if (cfg[c].mode == 2) {  // LINEAR
            g_dev->SetRenderState(D3DRS_FOGTABLEMODE, D3DFOG_LINEAR);
            SetFogFloat(g_dev, D3DRS_FOGSTART, 100.0f);
            SetFogFloat(g_dev, D3DRS_FOGEND, 2000.0f);
        } else {
            g_dev->SetRenderState(D3DRS_FOGTABLEMODE, D3DFOG_NONE);
        }
        SetClearColor(g_dev, CLR_BLACK);
        g_dev->BeginScene();
        int hr = D3D_OK;
        for (int i = 0; i < 3; ++i)
            hr |= g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, quads[i], STRIDE32);
        g_dev->EndScene();
        int nb; int bb[4] = {-1,-1,-1,-1};
        SavePixels(g_dev, g_rt, cfg[c].nm, &nb, bb);
        // SampleRGB returns packed 0xRRGGBB; fog is grayscale, so compare the red
        // channel (extract a single channel from the packed value).
        int nearC = (int)((SampleRGB(cfg[c].nm, sx[0], 240) >> 16) & 0xFF);
        int midC  = (int)((SampleRGB(cfg[c].nm, sx[1], 240) >> 16) & 0xFF);
        int farC  = (int)((SampleRGB(cfg[c].nm, sx[2], 240) >> 16) & 0xFF);
        int self;
        if (cfg[c].mode == 0) {
            self = SUCCEEDED(hr) && nearC > 240 && midC > 240 && farC > 240;   // all white, no fog
        } else {
            // far quad shifts toward 223-gray; near stays bright; far clearly darker than near
            self = SUCCEEDED(hr) && nearC > 240 && farC < nearC - 15 && farC > 150 && midC < nearC;
        }
        char note[128]; sprintf(note, "hr=%d near=%d mid=%d far=%d mode=%s", hr, nearC, midC, farC,
            cfg[c].mode == 0 ? "off" : cfg[c].mode == 1 ? "exp" : "linear");
        RecCase(cfg[c].nm, hr, nb, bb, self, note);
    }
    g_dev->SetRenderState(D3DRS_FOGENABLE, FALSE);
}

// S11: Z-only Clear between passes vs full Clear control.
// Pass 1: red quad (100,100)-(250,250) z=0.5. Then Clear(ZBuffer) [or Target|Z].
// Pass 2: blue quad (200,200)-(400,400) z=0.6 drawn over the overlap.
// S11a (Z-only): depth reset -> blue wins overlap, red survives elsewhere (both visible).
// S11b (full clear): red gone.
static void Case_S11() {
    V32 a[4]; QuadVerts(a, 0, 100, 100, 250, 250, 0.5f, -1.0f);
    V32 b[4]; QuadVerts(b, 0, 200, 200, 400, 400, 0.6f, -1.0f);
    WORD idx[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    // S11a: Z-only clear
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    SetMat(g_dev, C_RED, 255);
    g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, a, STRIDE32);
    g_dev->EndScene();
    g_dev->Clear(0, nullptr, D3DCLEAR_ZBUFFER, 0, 1.0f, 0);       // Z-only clear
    g_dev->BeginScene();
    SetMat(g_dev, C_BLUE, 255);
    int hr1 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, b, STRIDE32);
    g_dev->EndScene();
    int nb1; int bb1[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S11a", &nb1, bb1);
    int red1 = CountColor("S11a", C_RED), blue1 = CountColor("S11a", C_BLUE);
    int self1 = SUCCEEDED(hr1) && red1 > 15000 && blue1 > 20000;  // both passes visible
    char note1[96]; sprintf(note1, "hr=%d red=%d blue=%d (Z-only clear: pass1 survives)", hr1, red1, blue1);
    RecCase("S11a", hr1, nb1, bb1, self1, note1);
    // S11b: full clear control
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    SetMat(g_dev, C_RED, 255);
    g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, a, STRIDE32);
    g_dev->EndScene();
    g_dev->Clear(0, nullptr, D3DCLEAR_TARGET | D3DCLEAR_ZBUFFER, CLR_BLACK, 1.0f, 0);
    g_dev->BeginScene();
    SetMat(g_dev, C_BLUE, 255);
    int hr2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, b, STRIDE32);
    g_dev->EndScene();
    int nb2; int bb2[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S11b", &nb2, bb2);
    int red2 = CountColor("S11b", C_RED), blue2 = CountColor("S11b", C_BLUE);
    int self2 = SUCCEEDED(hr2) && red2 < 500 && blue2 > 20000;
    char note2[96]; sprintf(note2, "hr=%d red=%d blue=%d (full clear: pass1 gone)", hr2, red2, blue2);
    RecCase("S11b", hr2, nb2, bb2, self2, note2);
}

// S12: clear color on the UI path (black "running" vs 238-gray "not running"),
// with the UI state set (clamp sampler, white ambient, lights off, ortho, ZWrite off).
static void Case_S12() {
    V32 v[4]; QuadVerts(v, 0, 100, 100, 300, 300, 0.5f, -1.0f);
    WORD idx[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev);
    g_dev->SetSamplerState(0, D3DSAMP_ADDRESSU, D3DTADDRESS_CLAMP);
    g_dev->SetSamplerState(0, D3DSAMP_ADDRESSV, D3DTADDRESS_CLAMP);
    g_dev->SetRenderState(D3DRS_AMBIENT, 0xFFFFFFFF);             // UI path: white ambient
    g_dev->LightEnable(0, FALSE);
    SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetRenderState(D3DRS_ZWRITEENABLE, FALSE);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    struct { const char* nm; DWORD clr; DWORD expCorner; } cfg[2] = {
        { "S12a", CLR_GRAY238, 0x00EEEEEE }, { "S12b", CLR_BLACK, 0x00000000 },
    };
    for (int c = 0; c < 2; ++c) {
        SetClearColor(g_dev, cfg[c].clr);
        g_dev->BeginScene();
        SetMat(g_dev, C_RED, 255);
        int hr = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
        g_dev->EndScene();
        int nb; int bb[4] = {-1,-1,-1,-1};
        SavePixels(g_dev, g_rt, cfg[c].nm, &nb, bb);
        DWORD corner = SampleRGB(cfg[c].nm, 10, 10);
        DWORD center = SampleRGB(cfg[c].nm, 200, 200);
        int self = SUCCEEDED(hr) && corner == cfg[c].expCorner && center == 0x00FF0000;
        char note[96]; sprintf(note, "hr=%d corner=%06X expect=%06X center=%06X", hr, corner, cfg[c].expCorner, center);
        RecCase(cfg[c].nm, hr, nb, bb, self, note);
    }
    g_dev->SetRenderState(D3DRS_ZWRITEENABLE, TRUE);
    g_dev->LightEnable(0, TRUE);
}

// S13: frame-type sequence like the runtime main loop (scene pass -> UI pass -> scene pass):
// S13a lit scene on black; S13b UI pass (238 clear, ortho, ZWrite off, white ambient,
// lights off, red quad + font text); S13c scene pass again -> must equal S13a exactly.
static void Case_S13() {
    V32 v[4];
    v[0] = { 100, 100, 0.5f,  0.0f, 0.0f, -1.0f, 0, 0 };
    v[1] = { 400, 100, 0.5f,  0.6f, 0.0f, -0.8f, 1, 0 };
    v[2] = { 100, 400, 0.5f,  0.0f, 0.6f, -0.8f, 0, 1 };
    v[3] = { 400, 400, 0.5f,  0.6f, 0.6f, -0.8f, 1, 1 };
    WORD idx[6] = {0,1,2, 2,1,3};
    V32 ui[4]; QuadVerts(ui, 0, 60, 320, 260, 440, 0.5f, -1.0f);
    // --- frame 1: scene ---
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetRenderState(D3DRS_AMBIENT, 0x00000000);
    SetLight0(g_dev, TRUE);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    SetMat(g_dev, C_BLUE, 255);
    int hr1 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    int nb1; int bb1[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S13a", &nb1, bb1);
    // --- frame 2: UI pass ---
    g_dev->SetSamplerState(0, D3DSAMP_ADDRESSU, D3DTADDRESS_CLAMP);
    g_dev->SetSamplerState(0, D3DSAMP_ADDRESSV, D3DTADDRESS_CLAMP);
    g_dev->SetRenderState(D3DRS_AMBIENT, 0xFFFFFFFF);
    g_dev->LightEnable(0, FALSE);
    SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetRenderState(D3DRS_ZWRITEENABLE, FALSE);
    SetClearColor(g_dev, CLR_GRAY238);
    g_dev->BeginScene();
    SetMat(g_dev, C_RED, 255);
    int hr2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, ui, STRIDE32);
    if (g_font && g_sprite) {
        g_sprite->Begin(D3DXSPRITE_ALPHABLEND);
        RECT rc = { 300, 340, 620, 420 };
        INT glyphs = g_font->DrawTextA(g_sprite, "UI 1031K", -1, &rc, DT_LEFT | DT_TOP | DT_NOCLIP, 0xFFFFFFFF);
        g_sprite->End();
        if (glyphs <= 0) printf("  S13 font glyphs=%d\n", glyphs);
    }
    g_dev->EndScene();
    g_dev->SetRenderState(D3DRS_ZWRITEENABLE, TRUE);
    int nb2; int bb2[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S13b", &nb2, bb2);
    DWORD uiQuad = SampleRGB("S13b", 150, 380);
    DWORD uiBg = SampleRGB("S13b", 10, 10);
    // --- frame 3: scene again (must equal frame 1) ---
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetRenderState(D3DRS_AMBIENT, 0x00000000);
    SetLight0(g_dev, TRUE);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    SetMat(g_dev, C_BLUE, 255);
    int hr3 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    int nb3; int bb3[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S13c", &nb3, bb3);
    bool missing; bool eq = PixelsEqual("S13a", "S13c", &missing);
    int selfUI = SUCCEEDED(hr2) && uiBg == 0x00EEEEEE && uiQuad == 0x00FF0000;
    int self1 = SUCCEEDED(hr1) && nb1 > 80000;
    int self3 = SUCCEEDED(hr3) && !missing && eq;
    RecCase("S13a", hr1, nb1, bb1, self1, self1 ? "" : "S13a scene frame invalid");
    RecCase("S13b", hr2, nb2, bb2, selfUI, selfUI ? "UI pass: gray bg + red quad + text" : "S13b UI frame invalid");
    RecCase("S13c", hr3, nb3, bb3, self3, eq ? "scene frame 3 equals frame 1" : "S13c != S13a (frame re-clear failed)");
}

// S15: D3DXFont rendering actually produces glyph pixels (not masked by the background):
// S15a text via sprite; S15b text via NULL sprite (bc.cs DrawString(null) shape).
static void Case_S15() {
    if (!g_font) { RecCase("S15a", E_FAIL, 0, kEmptyBB, 0, "font unavailable"); RecCase("S15b", E_FAIL, 0, kEmptyBB, 0, "font unavailable"); return; }
    V32 v[4]; QuadVerts(v, 0, 100, 100, 500, 300, 0.5f, -1.0f);
    WORD idx[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    SetMat(g_dev, C_BLUE, 255);
    g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    // S15a: sprite path
    int hrA = D3D_OK;
    if (g_sprite) {
        g_sprite->Begin(D3DXSPRITE_ALPHABLEND);
        RECT rc = { 120, 120, 480, 200 };
        INT glyphs = g_font->DrawTextA(g_sprite, "ABCD 1031K", -1, &rc, DT_LEFT | DT_TOP | DT_NOCLIP, 0xFFFFFFFF);
        g_sprite->End();
        if (glyphs <= 0) hrA = E_FAIL;
        printf("  S15a glyphs=%d\n", glyphs);
    } else hrA = E_FAIL;
    int nbA; int bbA[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S15a", &nbA, bbA);
    int whiteA = 0;
    for (UINT y = 100; y < 300; ++y) for (UINT x = 100; x < 500; ++x)
        if (SampleRGB("S15a", (int)x, (int)y) == 0x00FFFFFF) whiteA++;
    int selfA = hrA == D3D_OK && whiteA > 300;   // glyph pixels present on the blue quad
    char noteA[96]; sprintf(noteA, "hr=0x%08X whiteGlyphPx=%d (sprite path)", (unsigned)hrA, whiteA);
    RecCase("S15a", hrA, nbA, bbA, selfA, noteA);
    // S15b: NULL sprite path (bc.cs DrawString(null,...))
    RECT rc2 = { 120, 120, 480, 200 };
    INT glyphs2 = g_font->DrawTextA(nullptr, "ABCD 1031K", -1, &rc2, DT_LEFT | DT_TOP | DT_NOCLIP, 0xFFFFFFFF);
    printf("  S15b glyphs(NULL sprite)=%d\n", glyphs2);
    int nbB; int bbB[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S15b", &nbB, bbB);
    int whiteB = 0;
    for (UINT y = 100; y < 300; ++y) for (UINT x = 100; x < 500; ++x)
        if (SampleRGB("S15b", (int)x, (int)y) == 0x00FFFFFF) whiteB++;
    int selfB = glyphs2 > 0 && whiteB > 300;
    char noteB[96]; sprintf(noteB, "glyphs=%d whiteGlyphPx=%d (NULL sprite path)", glyphs2, whiteB);
    RecCase("S15b", glyphs2 > 0 ? D3D_OK : E_FAIL, nbB, bbB, selfB, noteB);
}

// S16: fade pattern: alpha computed from GetTransform(Projection/World) read-backs
// (M43 / (300*min(M11,M22))) squared * 255, vs a fixed-alpha control.
static void Case_S16() {
    D3DMATRIX world, proj;
    ZeroMemory(&world, sizeof(world)); ZeroMemory(&proj, sizeof(proj));
    world._11 = world._22 = world._33 = world._44 = 1.0f;
    world._43 = 100.0f;                                   // Translation(0,0,100)
    // LH perspective: _34=1, _44=0 -> clip.w = z; zn=10, zf=2000.
    // The old w=1 matrix clipped the quad entirely (nothing rasterized).
    proj._11 = 1.0f; proj._22 = 1.0f;
    const float zn = 10.0f, zf = 2000.0f;
    proj._33 = zf / (zf - zn); proj._43 = -zn * zf / (zf - zn);
    proj._34 = 1.0f; proj._44 = 0.0f;
    g_dev->SetTransform(D3DTS_WORLD, &world);
    g_dev->SetTransform(D3DTS_PROJECTION, &proj);
    // read back through the device (exercises GetTransform state reads)
    D3DMATRIX w2, p2;
    g_dev->GetTransform(D3DTS_WORLD, &w2);
    g_dev->GetTransform(D3DTS_PROJECTION, &p2);
    // world-side M43 divided by proj M11/M22 with integer
    // truncation — NOT a world*proj product element.
    float m43 = w2._43;
    float m11 = p2._11, m22 = p2._22;
    float denom = 300.0f * (fabsf(m11) < fabsf(m22) ? fabsf(m11) : fabsf(m22));
    float num = denom != 0.0f ? m43 / denom : 0.0f;
    int alphaI = (int)(255.0f * num * num);              // integer truncation
    if (alphaI < 0) alphaI = 0; if (alphaI > 255) alphaI = 255;
    BYTE alpha = (BYTE)alphaI;
    printf("  S16 m43=%.2f m11=%.2f m22=%.2f alpha=%d\n", m43, m11, m22, alpha);
    V32 v[4] = {
        { -30, -30, 100, 0, 0, -1, 0, 0 }, { 30, -30, 100, 0, 0, -1, 1, 0 },
        { -30, 30, 100, 0, 0, -1, 0, 1 },  { 30, 30, 100, 0, 0, -1, 1, 1 },
    };
    WORD idx[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev);
    g_dev->SetRenderState(D3DRS_CULLMODE, D3DCULL_NONE);   // fade case: no winding dependency
    {
        D3DMATRIX ident; ZeroMemory(&ident, sizeof(ident));
        ident._11 = ident._22 = ident._33 = ident._44 = 1.0f;
        g_dev->SetTransform(D3DTS_VIEW, &ident);          // explicit identity view
    }
    g_dev->SetTransform(D3DTS_WORLD, &world);
    g_dev->SetTransform(D3DTS_PROJECTION, &proj);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    // S16a: computed-alpha quad
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    SetMat(g_dev, C_ORANGE, alpha);
    int hr1 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    int nb1; int bb1[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S16a", &nb1, bb1);
    DWORD p1 = SampleRGB("S16a", 320, 240);
    int expR = (int)(255.0f * alpha / 255.0f), expG = (int)(128.0f * alpha / 255.0f), expB = 0;
    // SampleRGB packs B|G<<8|R<<16: red is the HIGH byte.
    int self1 = SUCCEEDED(hr1) &&
        abs(((int)((p1 >> 16) & 0xFF)) - expR) <= 14 && abs(((int)((p1 >> 8) & 0xFF)) - expG) <= 14 && abs(((int)(p1 & 0xFF)) - expB) <= 14;
    char note1[128]; sprintf(note1, "hr=%d alpha=%d center=%06X expect~%02X%02X%02X", hr1, alpha, p1, expR, expG, expB);
    RecCase("S16a", hr1, nb1, bb1, self1, note1);
    // S16b: fixed-alpha control
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    SetMat(g_dev, C_ORANGE, 255);
    int hr2 = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
    g_dev->EndScene();
    int nb2; int bb2[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S16b", &nb2, bb2);
    DWORD p2c = SampleRGB("S16b", 320, 240);
    // SampleRGB packs B|G<<8|R<<16: red is the HIGH byte.
    int self2 = SUCCEEDED(hr2) &&
        abs(((int)((p2c >> 16) & 0xFF)) - 255) <= 14 && abs(((int)((p2c >> 8) & 0xFF)) - 128) <= 14 && abs(((int)(p2c & 0xFF)) - 0) <= 14;
    char note2[96]; sprintf(note2, "hr=%d center=%06X (fixed alpha 255)", hr2, p2c);
    RecCase("S16b", hr2, nb2, bb2, self2, note2);
}

// S17: UV edit pattern: Lock(None) full VB, modify ONLY the V coordinate, redraw.
// Horizontal-stripe texture -> V shift inverts the stripe pattern (pixels change).
static void Case_S17() {
    if (!g_pCreateMeshFVF) { RecCase("S17a", E_FAIL, 0, kEmptyBB, 0, "D3DX mesh unavailable"); RecCase("S17b", E_FAIL, 0, kEmptyBB, 0, "D3DX mesh unavailable"); return; }
    ID3DXMesh* mesh = nullptr;
    HRESULT hr = g_pCreateMeshFVF(2, 4, 0, VFV32, g_dev, &mesh);
    if (FAILED(hr) || !mesh) { RecCase("S17a", hr, 0, kEmptyBB, 0, "mesh create failed"); RecCase("S17b", hr, 0, kEmptyBB, 0, "mesh create failed"); return; }
    V32 quad[4]; QuadVerts(quad, 0, 200, 120, 440, 360, 0.5f, -1.0f);
    void* pv = nullptr;
    hr = mesh->LockVertexBuffer(0, &pv);
    if (SUCCEEDED(hr) && pv) { memcpy(pv, quad, sizeof(quad)); mesh->UnlockVertexBuffer(); }
    void* pib = nullptr;
    mesh->GetIndexBuffer(&pib);
    IDirect3DIndexBuffer9* ib = (IDirect3DIndexBuffer9*)pib;
    WORD idx[6] = {0,1,2, 2,1,3};
    if (ib) { void* pid = nullptr; hr = ib->Lock(0, 0, &pid, 0); if (SUCCEEDED(hr) && pid) { memcpy(pid, idx, sizeof(idx)); ib->Unlock(); } }
    IDirect3DVertexBuffer9* vb = nullptr;
    mesh->GetVertexBuffer(&vb);
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetStreamSource(0, vb, 0, STRIDE32);
    g_dev->SetIndices(ib);
    g_dev->SetFVF(VFV32);
    IDirect3DTexture9* tex = MakeTexture(g_dev, 4);    // horizontal stripes
    if (!tex) { RecCase("S17a", E_FAIL, 0, kEmptyBB, 0, "tex fail"); RecCase("S17b", E_FAIL, 0, kEmptyBB, 0, "tex fail"); if (vb) vb->Release(); if (ib) ib->Release(); mesh->Release(); return; }
    g_dev->SetTexture(0, tex);
    // S13 leaves CLAMP addressing set and ApplyInitialStates does not reset it; be
    // explicit so the V-edit inversion below is wrap-based (machine-independent).
    g_dev->SetSamplerState(0, D3DSAMP_ADDRESSU, D3DTADDRESS_WRAP);
    g_dev->SetSamplerState(0, D3DSAMP_ADDRESSV, D3DTADDRESS_WRAP);
    SetMat(g_dev, C_WHITE, 255);
    // S17a: original UVs
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    int hr1 = g_dev->DrawIndexedPrimitive(D3DPT_TRIANGLELIST, 0, 0, 4, 0, 2);
    g_dev->EndScene();
    int nb1; int bb1[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S17a", &nb1, bb1);
    // Lock(None) full length, modify ONLY V, write back, redraw
    void* pv2 = nullptr;
    hr = mesh->LockVertexBuffer(0, &pv2);              // D3DLOCK_NONE via mesh (flags 0)
    if (SUCCEEDED(hr) && pv2) {
        V32* tmp = (V32*)pv2;
        // HALF the stripe period (8 rows of 64 = 0.125 in V): the stripe pattern inverts
        // exactly (red<->blue swap). A half-texture shift (+0.5) would alias back to the
        // identical pattern under WRAP (0.5 x 64 rows = exactly 2 stripe periods).
        for (int i = 0; i < 4; ++i) tmp[i].v += 0.125f;  // ONLY the V coordinate changes
        mesh->UnlockVertexBuffer();
    }
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    int hr2 = g_dev->DrawIndexedPrimitive(D3DPT_TRIANGLELIST, 0, 0, 4, 0, 2);
    g_dev->EndScene();
    int nb2; int bb2[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S17b", &nb2, bb2);
    bool missing; bool diff = !PixelsEqual("S17a", "S17b", &missing);
    int red1 = 0, blue1 = 0, red2 = 0, blue2 = 0;
    for (UINT y = 120; y < 360; ++y) for (UINT x = 200; x < 440; ++x) {
        DWORD p1 = SampleRGB("S17a", (int)x, (int)y);
        DWORD p2 = SampleRGB("S17b", (int)x, (int)y);
        if (p1 == 0x00FF0000) red1++; else if (p1 == 0x000000FF) blue1++;
        if (p2 == 0x00FF0000) red2++; else if (p2 == 0x000000FF) blue2++;
    }
    int self1 = SUCCEEDED(hr1) && red1 > 20000 && blue1 > 20000;
    int self2 = SUCCEEDED(hr2) && red2 > 20000 && blue2 > 20000 && !missing && diff;
    char note1[96]; sprintf(note1, "hr=%d red=%d blue=%d (original UVs)", hr1, red1, blue1);
    char note2[128]; sprintf(note2, "hr=%d red=%d blue=%d changed=%d (V-only edit -> stripes invert)", hr2, red2, blue2, (int)diff);
    RecCase("S17a", hr1, nb1, bb1, self1, note1);
    RecCase("S17b", hr2, nb2, bb2, self2, note2);
    tex->Release();
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetIndices(nullptr);
    if (vb) vb->Release();
    if (ib) ib->Release();
    mesh->Release();
}

// S18: cd.cs needle pattern: 7-vert/15-index fan on a managed mesh; per-vertex position
// updates via Lock(None)+Seek+Read+Write+Unlock, then redraw (morph).
static void Case_S18() {
    if (!g_pCreateMeshFVF) { RecCase("S18a", E_FAIL, 0, kEmptyBB, 0, "D3DX mesh unavailable"); RecCase("S18b", E_FAIL, 0, kEmptyBB, 0, "D3DX mesh unavailable"); return; }
    ID3DXMesh* mesh = nullptr;
    HRESULT hr = g_pCreateMeshFVF(5, 7, 0, VFV32, g_dev, &mesh);
    if (FAILED(hr) || !mesh) { RecCase("S18a", hr, 0, kEmptyBB, 0, "mesh create failed"); RecCase("S18b", hr, 0, kEmptyBB, 0, "mesh create failed"); return; }
    V32 fan[7];
    fan[0] = { 320, 240, 0.5f, 0, 0, -1, 0.5f, 0.5f };
    for (int i = 0; i < 6; ++i) {
        float th = i * 3.14159265f / 3.0f;
        fan[i + 1] = { 320 + 150.0f * cosf(th), 240 + 150.0f * sinf(th), 0.5f, 0, 0, -1, 0.5f, 0.5f };
    }
    void* pv = nullptr;
    hr = mesh->LockVertexBuffer(0, &pv);
    if (SUCCEEDED(hr) && pv) { memcpy(pv, fan, sizeof(fan)); mesh->UnlockVertexBuffer(); }
    WORD idx[15] = {0,1,2, 0,2,3, 0,3,4, 0,4,5, 0,5,6};
    void* pib = nullptr;
    mesh->GetIndexBuffer(&pib);
    IDirect3DIndexBuffer9* ib = (IDirect3DIndexBuffer9*)pib;
    if (ib) { void* pid = nullptr; hr = ib->Lock(0, 0, &pid, 0); if (SUCCEEDED(hr) && pid) { memcpy(pid, idx, sizeof(idx)); ib->Unlock(); } }
    IDirect3DVertexBuffer9* vb = nullptr;
    mesh->GetVertexBuffer(&vb);
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    SetLight0(g_dev, TRUE);
    g_dev->SetRenderState(D3DRS_AMBIENT, 0x00000000);
    g_dev->SetStreamSource(0, vb, 0, STRIDE32);
    g_dev->SetIndices(ib);
    g_dev->SetFVF(VFV32);
    SetMat(g_dev, C_MAGENTA, 255);
    // S18a: pose 1 (uniform radius 150)
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    int hr1 = g_dev->DrawIndexedPrimitive(D3DPT_TRIANGLELIST, 0, 0, 7, 0, 5);
    g_dev->EndScene();
    int nb1; int bb1[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S18a", &nb1, bb1);
    // pose 2: per-vertex updates (Lock None, Seek, Read, modify, Seek, Write, Unlock)
    for (int num = 1; num <= 5; ++num) {
        void* pv2 = nullptr;
        hr = vb->Lock(0, 0, &pv2, D3DLOCK_NOOVERWRITE);   // full-length lock; per-vertex update below
        if (FAILED(hr) || !pv2) continue;
        V32* tmp = (V32*)pv2;
        float th = num * 3.14159265f / 3.0f;
        float rad = (num % 2 == 0) ? 220.0f : 90.0f;      // alternating radii -> morph
        tmp[num].x = 320 + rad * cosf(th);
        tmp[num].y = 240 + rad * sinf(th);
        vb->Unlock();
    }
    SetClearColor(g_dev, CLR_BLACK);
    g_dev->BeginScene();
    int hr2 = g_dev->DrawIndexedPrimitive(D3DPT_TRIANGLELIST, 0, 0, 7, 0, 5);
    g_dev->EndScene();
    int nb2; int bb2[4] = {-1,-1,-1,-1};
    SavePixels(g_dev, g_rt, "S18b", &nb2, bb2);
    bool missing; bool diff = !PixelsEqual("S18a", "S18b", &missing);
    int self1 = SUCCEEDED(hr1) && nb1 > 40000 && CountColor("S18a", C_MAGENTA) > 40000;
    int self2 = SUCCEEDED(hr2) && nb2 > 30000 && CountColor("S18b", C_MAGENTA) > 30000 && !missing && diff;
    char note1[96]; sprintf(note1, "hr=%d nonBlack=%d (pose 1, radius 150)", hr1, nb1);
    char note2[128]; sprintf(note2, "hr=%d nonBlack=%d changed=%d (pose 2, per-vertex morph)", hr2, nb2, (int)diff);
    RecCase("S18a", hr1, nb1, bb1, self1, note1);
    RecCase("S18b", hr2, nb2, bb2, self2, note2);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetIndices(nullptr);
    if (vb) vb->Release();
    if (ib) ib->Release();
    mesh->Release();
}

// S14: Reset behavior on the BACK BUFFER (BVE windowed path: BackBufferWidth/Height = 0,
// (BVE windowed device-creation path). SetRenderTarget(0, nullptr) is INVALIDCALL on this
// driver — bind the back-buffer surface explicitly instead (GetBackBuffer ->
// SetRenderTarget(0,BB) -> release the BB reference). Before every Reset: font OnLost,
// release ALL DEFAULT-pool refs (g_rt surface, g_rtTex, g_ds), Reset with
// pp.BackBufferWidth/Height = 0 (BVE windowed style), font OnReset, then re-apply
// states INCLUDING FVF and stream source (Reset clears them). NO SetViewport anywhere
// after creation (adding one would hide the stale-viewport bug class). S14a baseline
// marker; S14b same-size Reset + re-apply + redraw (must equal S14a) + real glyph check;
// S14c window resize 640x480 -> 800x600 + Reset + re-apply + redraw with the SAME ortho:
// the implicit viewport stretches the marker by (1.25, 1.25) — stock and the fixed bridge
// must agree; a stale implicit viewport would misplace it.
static void Case_S14(HWND hwnd) {
    // Bind the back buffer explicitly (SetRenderTarget(0,nullptr) is INVALIDCALL here).
    {
        IDirect3DSurface9* bbBind = nullptr;
        HRESULT hrBB = g_dev->GetBackBuffer(0, 0, D3DBACKBUFFER_TYPE_MONO, &bbBind);
        if (SUCCEEDED(hrBB) && bbBind) { g_dev->SetRenderTarget(0, bbBind); bbBind->Release(); }
        else printf("  S14 initial GetBackBuffer hr=0x%08X\n", (unsigned)hrBB);
    }
    g_dev->SetDepthStencilSurface(nullptr);
    g_dsBound = false;
    V32 v[4]; QuadVerts(v, 0, 250, 150, 370, 270, 0.5f, -1.0f);
    WORD idx[6] = {0,1,2, 2,1,3};
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    // helper: draw the marker onto the back buffer and read it back into <name>.rgba.
    // rebind=true (S14a, BEFORE Reset): explicitly bind the BB, because the implicit RT is
    // still the offscreen render target left over from the earlier cases. rebind=false
    // (S14b/S14c, AFTER Reset): the implicit RT is already the back buffer, and NOT
    // re-binding it is deliberate — an explicit SetRenderTarget right after
    // Reset would mask a stale implicit viewport, letting the S14c stretch check pass for
    // the wrong reason. Z is cleared explicitly (SetClearColor skips Z when no custom DS is
    // bound; stale BB depth must not cull).
    auto DrawMarkerToBB = [&](const char* name, int* nb, int bb[4], bool rebind) -> int {
        if (rebind) {
            IDirect3DSurface9* bbR = nullptr;
            HRESULT hrb = g_dev->GetBackBuffer(0, 0, D3DBACKBUFFER_TYPE_MONO, &bbR);
            if (SUCCEEDED(hrb) && bbR) { g_dev->SetRenderTarget(0, bbR); bbR->Release(); }
        }
        g_dev->Clear(0, nullptr, D3DCLEAR_TARGET | D3DCLEAR_ZBUFFER, 0xFF000000, 1.0f, 0);
        g_dev->BeginScene();
        SetMat(g_dev, C_YELLOW, 255);
        int hr = g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2, idx, D3DFMT_INDEX16, v, STRIDE32);
        g_dev->EndScene();
        IDirect3DSurface9* bbSurf = nullptr;
        HRESULT hrB = g_dev->GetBackBuffer(0, 0, D3DBACKBUFFER_TYPE_MONO, &bbSurf);
        if (FAILED(hrB) || !bbSurf) { printf("  S14 GetBackBuffer failed hr=0x%08X\n", (unsigned)hrB); return hrB; }
        SavePixels(g_dev, bbSurf, name, nb, bb);
        bbSurf->Release();
        return hr;
    };
    // helper: draw real font glyphs onto the BB, count white glyph pixels, and expose the
    // saved frame's nonBlack/bbox so the glyph frame can be a pixel-compared case
    // (glyph frames must be pixel-compared, not just glyph-counted; after a Reset,
    // FVF and other states are re-applied and real glyphs are verified).
    auto DrawGlyphsToBB = [&](const char* name, int* glyphPx, int* nbOut, int bbOut[4]) -> int {
        *glyphPx = 0;
        if (nbOut) *nbOut = 0;
        if (bbOut) { bbOut[0] = bbOut[1] = bbOut[2] = bbOut[3] = -1; }
        if (!g_font) return E_FAIL;
        RECT rc = { 120, 120, 480, 200 };
        INT glyphs = g_font->DrawTextA(nullptr, "RR 8031", -1, &rc, DT_LEFT | DT_TOP | DT_NOCLIP, 0xFFFFFFFF);
        IDirect3DSurface9* bbSurf = nullptr;
        HRESULT hrB = g_dev->GetBackBuffer(0, 0, D3DBACKBUFFER_TYPE_MONO, &bbSurf);
        if (FAILED(hrB) || !bbSurf) return hrB;
        int nb; int bb[4] = {-1,-1,-1,-1};
        SavePixels(g_dev, bbSurf, name, &nb, bb);
        if (nbOut) *nbOut = nb;
        if (bbOut) { bbOut[0] = bb[0]; bbOut[1] = bb[1]; bbOut[2] = bb[2]; bbOut[3] = bb[3]; }
        bbSurf->Release();
        for (UINT y = 100; y < 220; ++y) for (UINT x = 100; x < 500; ++x)
            if (SampleRGB(name, (int)x, (int)y) == 0x00FFFFFF) (*glyphPx)++;
        return glyphs > 0 ? D3D_OK : E_FAIL;
    };
    int nb1; int bb1[4] = {-1,-1,-1,-1};
    int hr1 = DrawMarkerToBB("S14a", &nb1, bb1, true);   // pre-Reset: explicit BB bind
    int self1 = SUCCEEDED(hr1) && nb1 > 13000 &&
        bb1[0] >= 250 - TOL && bb1[2] <= 370 + TOL && bb1[1] >= 150 - TOL && bb1[3] <= 270 + TOL &&
        CountColor("S14a", C_YELLOW) > 13000;
    char note1[96]; sprintf(note1, "hr=%d nonBlack=%d (baseline, 640x480 BB)", hr1, nb1);
    RecCase("S14a", hr1, nb1, bb1, self1, self1 ? note1 : "S14a baseline marker missing");
    // S14b: same-size Reset recipe:
    // font AND sprite OnLost -> release ALL DEFAULT-pool refs -> Reset with BB 0x0
    // -> font + sprite OnReset -> re-apply states + FVF/stream source -> marker + glyphs.
    if (g_font) g_font->OnLostDevice();
    if (g_sprite) g_sprite->OnLostDevice();   // sprite also holds DEFAULT-pool resources
    if (g_rt) { g_rt->Release(); g_rt = nullptr; }
    if (g_rtTex) { g_rtTex->Release(); g_rtTex = nullptr; }
    if (g_ds) { g_ds->Release(); g_ds = nullptr; }
    D3DPRESENT_PARAMETERS pp; ZeroMemory(&pp, sizeof(pp));
    pp = g_pp;    // creation params: BackBufferWidth/Height = 0 (re-set to 0 every Reset)
    HRESULT hrR = g_dev->Reset(&pp);
    HRESULT hctlR = g_dev->TestCooperativeLevel();
    printf("  S14b Reset hr=0x%08X TestCoop hr=0x%08X\n", (unsigned)hrR, (unsigned)hctlR);
    if (FAILED(hrR)) {
        // The device may be unusable: bail out WITHOUT touching the font (DrawTextA on a
        // broken device crashed the process silently — measured after a failed Reset whose
        // GetBackBuffer then returned INVALIDCALL). cases.txt lists ONLY captured cases (no
        // phantom entries lacking .rgba files), so a Reset failure shrinks the case set and
        // the strict comparator flags the inconsistency against a complete run.
        printf("  S14b Reset FAILED hr=0x%08X — S14b/S14bG/S14c/S14cG not captured\n", (unsigned)hrR);
        g_fail = 1;
        return;
    }
    if (g_font) g_font->OnResetDevice();
    if (g_sprite) g_sprite->OnResetDevice();
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);   // re-apply, NO SetViewport
    g_dev->SetStreamSource(0, nullptr, 0, 0);    // Reset clears FVF/stream source — re-set both
    g_dev->SetFVF(VFV32);
    int nb2 = 0; int bb2[4] = {-1,-1,-1,-1};
    int hr2 = DrawMarkerToBB("S14b", &nb2, bb2, false);  // post-Reset: implicit BB (no rebind)
    int glyphPx2 = 0;
    // Glyph path ONLY while the device is healthy (DrawTextA on a broken device crashes).
    int nbG2 = 0; int bbG2[4] = {-1,-1,-1,-1};
    int hrG2 = SUCCEEDED(hr2) ? DrawGlyphsToBB("S14bG", &glyphPx2, &nbG2, bbG2) : E_FAIL;
    bool missing; bool eq = PixelsEqual("S14a", "S14b", &missing);
    int self2 = SUCCEEDED(hrR) && SUCCEEDED(hr2) && !missing && eq && glyphPx2 > 200;
    char note2[160]; sprintf(note2, "Reset hr=0x%08X draw hr=0x%08X equalsS14a=%d glyphPx=%d (same-size Reset, no SetViewport)", (unsigned)hrR, hr2, (int)eq, glyphPx2);
    RecCase("S14b", hrR | hr2 | hrG2, nb2, bb2, self2, note2);
    // S14bG: the post-Reset glyph frame is a pixel-compared case in its own right —
    // glyph COUNT alone does not prove the glyphs rasterized identically.
    int selfG2 = SUCCEEDED(hrG2) && glyphPx2 > 200 && nbG2 > 0;
    char noteG2[128]; sprintf(noteG2, "glyphPx=%d nonBlack=%d (post-Reset glyph frame, pixel-compared)", glyphPx2, nbG2);
    RecCase("S14bG", hrG2, nbG2, bbG2, selfG2, noteG2);
    // S14c: resize to 800x600 client + Reset + re-apply + redraw (same ortho) -> stretched marker
    RECT wr = {0, 0, 800, 600};
    AdjustWindowRectEx(&wr, WS_OVERLAPPEDWINDOW, FALSE, 0);
    MoveWindow(hwnd, 50, 50, wr.right - wr.left, wr.bottom - wr.top, TRUE);
    pump();
    { RECT cr; GetClientRect(hwnd, &cr); printf("  S14c client rect after MoveWindow: %ux%u\n", (unsigned)cr.right, (unsigned)cr.bottom); }
    if (g_font) g_font->OnLostDevice();
    if (g_sprite) g_sprite->OnLostDevice();
    // This driver did NOT follow the window resize with BackBufferWidth/Height=0 (the BB
    // stayed at its creation size — measured: 640x480 frame after MoveWindow to an 800x600
    // client). Set the BB size explicitly so the resize test is deterministic: an 800x600
    // BB gives an 800x600 implicit viewport, so the same ortho stretches the marker.
    pp.BackBufferWidth = 800; pp.BackBufferHeight = 600;
    hrR = g_dev->Reset(&pp);
    printf("  S14c Reset hr=0x%08X\n", (unsigned)hrR);
    if (g_font) g_font->OnResetDevice();
    if (g_sprite) g_sprite->OnResetDevice();
    ApplyInitialStates(g_dev); SetIdentityXform(g_dev); SetOrthoLH(g_dev, RT_W, RT_H);   // NO SetViewport
    g_dev->SetStreamSource(0, nullptr, 0, 0);
    g_dev->SetFVF(VFV32);
    int nb3 = 0; int bb3[4] = {-1,-1,-1,-1};
    int hr3 = DrawMarkerToBB("S14c", &nb3, bb3, false);  // post-Reset: implicit BB (no rebind)
    int glyphPx3 = 0;
    int nbG3 = 0; int bbG3[4] = {-1,-1,-1,-1};
    int hrG3 = SUCCEEDED(hr3) ? DrawGlyphsToBB("S14cG", &glyphPx3, &nbG3, bbG3) : E_FAIL;
    // expected marker bbox after (1.25, 1.25) stretch: (312.5,187.5)-(462.5,337.5)
    int self3 = SUCCEEDED(hrR) && SUCCEEDED(hr3) &&
        bb3[0] >= 312 - TOL && bb3[2] <= 463 + TOL && bb3[1] >= 187 - TOL && bb3[3] <= 338 + TOL &&
        CountColor("S14c", C_YELLOW) > 18000 && glyphPx3 > 200;
    char note3[192]; sprintf(note3, "Reset hr=0x%08X draw hr=0x%08X bbox=(%d,%d,%d,%d) expect~(312,187,463,338) glyphPx=%d 800x600 BB", (unsigned)hrR, hr3, bb3[0], bb3[1], bb3[2], bb3[3], glyphPx3);
    RecCase("S14c", hrR | hr3 | hrG3, nb3, bb3, self3, note3);
    int selfG3 = SUCCEEDED(hrG3) && glyphPx3 > 200 && nbG3 > 0;
    char noteG3[128]; sprintf(noteG3, "glyphPx=%d nonBlack=%d (800x600 post-Reset glyph frame, pixel-compared)", glyphPx3, nbG3);
    RecCase("S14cG", hrG3, nbG3, bbG3, selfG3, noteG3);
}

// ================= capture main =================
static int RunCapture(const char* outDir) {
    strncpy(g_outDir, outDir, MAX_PATH - 1);
    // loaded d3d9.dll path (system vs bridge client)
    char dllPath[MAX_PATH] = {0};
    HMODULE m = GetModuleHandleA("d3d9.dll");
    if (m) GetModuleFileNameA(m, dllPath, MAX_PATH);
    printf("render_regression capture\nloaded d3d9.dll: %s\n", dllPath[0] ? dllPath : "(none)");

    WNDCLASSA wc; ZeroMemory(&wc, sizeof(wc));
    wc.lpfnWndProc = DefWindowProcA; wc.hCursor = LoadCursorA(nullptr, IDC_ARROW);
    wc.hInstance = GetModuleHandleA(nullptr); wc.lpszClassName = "renderreg";
    RegisterClassA(&wc);
    RECT wr = {0, 0, RT_W, RT_H};
    AdjustWindowRectEx(&wr, WS_OVERLAPPEDWINDOW, FALSE, 0);
    HWND hwnd = CreateWindowExA(0, "renderreg", "renderreg", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
        50, 50, wr.right - wr.left, wr.bottom - wr.top, nullptr, nullptr, wc.hInstance, nullptr);
    if (!hwnd) { printf("FATAL CreateWindowExA err=%lu\n", (unsigned)GetLastError()); return 2; }
    pump();

    IDirect3D9* d3d = Direct3DCreate9(D3D_SDK_VERSION);
    if (!d3d) { printf("FATAL Direct3DCreate9 err=%lu\n", (unsigned)GetLastError()); DestroyWindow(hwnd); return 2; }

    D3DPRESENT_PARAMETERS pp; ZeroMemory(&pp, sizeof(pp));
    pp.BackBufferWidth = 0; pp.BackBufferHeight = 0;          // BVE windowed style
    pp.BackBufferFormat = D3DFMT_X8R8G8B8;
    pp.BackBufferCount = 1;
    pp.MultiSampleType = D3DMULTISAMPLE_NONE;
    pp.SwapEffect = D3DSWAPEFFECT_DISCARD;
    pp.hDeviceWindow = hwnd; pp.Windowed = TRUE;
    // Bisect: fontviewport-proven config first (X8 BB, no auto depth-stencil).
    // Depth cases bind a dedicated depth-stencil surface below if needed.
    pp.EnableAutoDepthStencil = FALSE; pp.AutoDepthStencilFormat = D3DFMT_UNKNOWN;
    HRESULT hr = d3d->CreateDevice(0, D3DDEVTYPE_HAL, hwnd, D3DCREATE_HARDWARE_VERTEXPROCESSING, &pp, &g_dev);
    if (FAILED(hr) || !g_dev) {
        // depth-stencil fallback chain (tries D24S8 then other formats)
        const DWORD fmts[3] = { D3DFMT_D16, D3DFMT_D24X8, D3DFMT_UNKNOWN };
        for (int i = 0; i < 3 && (FAILED(hr) || !g_dev); ++i) {
            pp.EnableAutoDepthStencil = (fmts[i] != D3DFMT_UNKNOWN);
            pp.AutoDepthStencilFormat = (D3DFORMAT)fmts[i];
            if (g_dev) { g_dev->Release(); g_dev = nullptr; }
            hr = d3d->CreateDevice(0, D3DDEVTYPE_HAL, hwnd, D3DCREATE_HARDWARE_VERTEXPROCESSING, &pp, &g_dev);
        }
    }
    if (FAILED(hr) || !g_dev) { printf("FATAL CreateDevice hr=0x%08X\n", (unsigned)hr); d3d->Release(); DestroyWindow(hwnd); return 2; }
    printf("CreateDevice ok (depth-stencil=%u fmt=%u)\n", pp.EnableAutoDepthStencil, pp.AutoDepthStencilFormat);
    g_pp = pp;
    {
        HRESULT hctl = g_dev->TestCooperativeLevel();
        printf("TestCooperativeLevel after create: hr=0x%08X\n", (unsigned)hctl);
    }

    // offscreen RT for the measurement cases. Render targets need D3DUSAGE_RENDERTARGET +
    // D3DPOOL_DEFAULT (without the usage flag SetRenderTarget -> INVALIDCALL 0x8876086C;
    // that was the first smoke run's failure, not the pixel format). The A8->X8 format
    // fallback chain is kept defensively; X8R8G8B8 is the format the earlier probes proved.
    // The comparator switches to RGB-only comparison when the capture format is X8.
    const D3DFORMAT rtCandidates[2] = { D3DFMT_X8R8G8B8, D3DFMT_A8R8G8B8 };
    bool rtOk = false;
    for (int ci = 0; ci < 2 && !rtOk; ++ci) {
        if (g_rtTex) { g_rtTex->Release(); g_rtTex = nullptr; }
        if (g_rt) { g_rt->Release(); g_rt = nullptr; }
        hr = g_dev->CreateTexture(RT_W, RT_H, 1, D3DUSAGE_RENDERTARGET, rtCandidates[ci], D3DPOOL_DEFAULT, &g_rtTex, nullptr);
        if (FAILED(hr) || !g_rtTex) { printf("CreateTexture fmt=%u hr=0x%08X\n", (unsigned)rtCandidates[ci], (unsigned)hr); continue; }
        hr = g_rtTex->GetSurfaceLevel(0, &g_rt);
        if (FAILED(hr) || !g_rt) { printf("GetSurfaceLevel fmt=%u hr=0x%08X\n", (unsigned)rtCandidates[ci], (unsigned)hr); continue; }
        HRESULT hSRT = g_dev->SetRenderTarget(0, g_rt);
        printf("SetRenderTarget(0, rtTex fmt=%u) hr=0x%08X\n", (unsigned)rtCandidates[ci], (unsigned)hSRT);
        if (FAILED(hSRT)) continue;
        g_rtFmt = rtCandidates[ci];
        rtOk = true;
    }
    if (!rtOk) { printf("FATAL no usable RT format\n"); g_dev->Release(); d3d->Release(); DestroyWindow(hwnd); return 2; }
    {
        D3DSURFACE_DESC rd; ZeroMemory(&rd, sizeof(rd));
        g_rt->GetDesc(&rd);
        printf("RT active: %ux%u fmt=%u usage=%u pool=%u\n", rd.Width, rd.Height, (unsigned)rd.Format, (unsigned)rd.Usage, (unsigned)rd.Pool);
    }
    // explicit depth-stencil surface for the depth-sensitive cases (S5/S11); the device
    // itself stays on the probe-proven no-auto-DS config. Unbound again for S14 (back buffer).
    {
        const D3DFORMAT dsCandidates[3] = { D3DFMT_D24S8, D3DFMT_D16, D3DFMT_D24X8 };
        for (int ci = 0; ci < 3 && !g_ds; ++ci) {
            HRESULT hds = g_dev->CreateOffscreenPlainSurface(RT_W, RT_H, dsCandidates[ci], D3DPOOL_DEFAULT, &g_ds, nullptr);
            printf("CreateOffscreenPlainSurface DS fmt=%u hr=0x%08X\n", (unsigned)dsCandidates[ci], (unsigned)hds);
            if (FAILED(hds) || !g_ds) { if (g_ds) { g_ds->Release(); g_ds = nullptr; } }
        }
        if (g_ds) {
            HRESULT hDSS = g_dev->SetDepthStencilSurface(g_ds);
            printf("SetDepthStencilSurface hr=0x%08X\n", (unsigned)hDSS);
            g_dsBound = SUCCEEDED(hDSS);
        }
    }
    // fallback: depth-stencil TEXTURE surface (CreateOffscreenPlainSurface rejects DS
    // formats with INVALIDCALL on this driver)
    if (!g_ds) {
        const D3DFORMAT dsTex[3] = { D3DFMT_D24S8, D3DFMT_D16, D3DFMT_D24X8 };
        for (int ci = 0; ci < 3 && !g_ds; ++ci) {
            IDirect3DTexture9* dstex = nullptr;
            HRESULT h = g_dev->CreateTexture(RT_W, RT_H, 1, D3DUSAGE_DEPTHSTENCIL, dsTex[ci], D3DPOOL_DEFAULT, &dstex, nullptr);
            printf("CreateTexture DS fmt=%u hr=0x%08X\n", (unsigned)dsTex[ci], (unsigned)h);
            if (SUCCEEDED(h) && dstex) {
                HRESULT h2 = dstex->GetSurfaceLevel(0, &g_ds);
                if (FAILED(h2) || !g_ds) g_ds = nullptr;
                dstex->Release();
            }
        }
        if (g_ds) {
            HRESULT hDSS = g_dev->SetDepthStencilSurface(g_ds);
            printf("SetDepthStencilSurface(tex) hr=0x%08X\n", (unsigned)hDSS);
            g_dsBound = SUCCEEDED(hDSS);
        }
    }
    if (!g_ds) {
        printf("WARNING: no depth-stencil surface; depth cases S5/S11 will be invalid\n");
    }
    // Early fail-fast probe: winding isolation under the suite's real state contract
    // (ApplyInitialStates: CULL_CCW, flat-base lighting, blend/alphatest on) + fixed identity
    // xform. Draws the same quad under both winding conventions; aborts if neither
    // rasterizes; the verdict names the front-facing convention under D3DCULL_CCW.
    {
        ApplyInitialStates(g_dev);
        SetIdentityXform(g_dev);
        SetOrthoLH(g_dev, RT_W, RT_H);
        V32 pv[4]; QuadVerts(pv, 0, 10, 10, 50, 50, 0.5f, -1.0f);
        WORD piA[6] = {0,1,2, 2,1,3};   // convention A: standard screen-space quad pattern
        WORD piB[6] = {0,2,1, 1,2,3};   // convention B: reversed pairs
        g_dev->SetStreamSource(0, nullptr, 0, 0);
        g_dev->SetFVF(VFV32);
        int counts[2] = {-1, -1};
        for (int w = 0; w < 2; ++w) {
            SetClearColor(g_dev, 0xFF000000);
            g_dev->BeginScene();
            SetMat(g_dev, C_WHITE, 255);
            g_dev->DrawIndexedPrimitiveUP(D3DPT_TRIANGLELIST, 0, 4, 2,
                w == 0 ? piA : piB, D3DFMT_INDEX16, pv, STRIDE32);
            g_dev->EndScene();
            int nb; int bb[4] = {-1,-1,-1,-1};
            char tag[32]; sprintf(tag, "_earlyprobe%c", 'A' + w);
            bool ok = SavePixels(g_dev, g_rt, tag, &nb, bb);
            counts[w] = ok ? nb : -1;
            printf("EARLYPROBE winding %c nonBlack=%d bbox=(%d,%d,%d,%d)\n",
                'A' + w, nb, bb[0], bb[1], bb[2], bb[3]);
        }
        int best = (counts[0] >= counts[1]) ? 0 : 1;
        if (counts[best] < 1000) {
            printf("FATAL early probe failed — no winding rasterizes under suite states; aborting capture\n");
            if (g_ds) g_ds->Release();
            if (g_rt) g_rt->Release();
            if (g_rtTex) g_rtTex->Release();
            g_dev->Release(); d3d->Release(); DestroyWindow(hwnd);
            return 2;
        }
        printf("EARLYPROBE verdict: winding %c is FRONT-FACING under D3DCULL_CCW (nonBlack=%d); winding %c gives %d\n",
            'A' + best, counts[best], 'A' + (1 - best), counts[1 - best]);
    }


    // D3DX dynamic load (no d3dx9.lib on this machine). `capture <outdir> nod3dx` skips
    // it entirely (diagnostic toggle: tests whether D3DX device interaction breaks UP draws).
    HMODULE hD3DX = nullptr;
    if (!g_noD3DX) {
        hD3DX = LoadLibraryA("d3dx9_43.dll");
        if (hD3DX) {
            g_pCreateMeshFVF = (PFN_D3DXCreateMeshFVF)(void*)GetProcAddress(hD3DX, "D3DXCreateMeshFVF");
            g_pCreateFontA = (PFN_D3DXCreateFontA)(void*)GetProcAddress(hD3DX, "D3DXCreateFontA");
            g_pCreateSprite = (PFN_D3DXCreateSprite)(void*)GetProcAddress(hD3DX, "D3DXCreateSprite");
        }
        printf("d3dx9_43.dll=%p MeshFVF=%p FontA=%p Sprite=%p\n", (void*)hD3DX, (void*)g_pCreateMeshFVF, (void*)g_pCreateFontA, (void*)g_pCreateSprite);
        if (g_pCreateFontA) {
            HRESULT hf = g_pCreateFontA(g_dev, -32, 0, FW_NORMAL, 0, FALSE, DEFAULT_CHARSET,
                OUT_DEFAULT_PRECIS, ANTIALIASED_QUALITY, DEFAULT_PITCH, "Arial", &g_font);
            printf("D3DXCreateFontA hr=0x%08X font=%p\n", (unsigned)hf, (void*)g_font);
            if (FAILED(hf)) g_font = nullptr;
        }
        if (g_pCreateSprite) {
            HRESULT hs = g_pCreateSprite(g_dev, &g_sprite);
            if (FAILED(hs)) g_sprite = nullptr;
        }
    } else {
        printf("nod3dx flag set: D3DX not loaded (diagnostic mode)\n");
    }


    // ---- run cases (RT-bound first, back-buffer/Reset last) ----

    Case_U0(); Case_U1(); Case_U2(); Case_U3(); Case_U4(); Case_U5(); Case_U6(); Case_U7();
    Case_S1(); Case_S2(); Case_S3(); Case_S4(); Case_S5(); Case_S6(); Case_S7(); Case_S8();
    Case_S9(); Case_S10(); Case_S11(); Case_S12(); Case_S13(); Case_S15(); Case_S16();
    Case_S17(); Case_S18();
    // device-health check between the RT phase and the Reset phase
    HRESULT hctl = g_dev->TestCooperativeLevel();
    if (FAILED(hctl)) { printf("FATAL TestCooperativeLevel hr=0x%08X before Reset phase\n", (unsigned)hctl); g_fail = 1; }
    Case_S14(hwnd);

    // ---- write cases.txt ----
    char caseFile[MAX_PATH]; sprintf(caseFile, "%s\\cases.txt", g_outDir);
    FILE* f = nullptr;
    if (fopen_s(&f, caseFile, "wb") != 0 || !f) { printf("FATAL cannot write %s\n", caseFile); }
    else {
        fprintf(f, "# render_regression capture\nLOADEDDLL=%s\nD3DX=%s\nRTFMT=%lu\n", dllPath[0] ? dllPath : "(none)", hD3DX ? "loaded" : "missing", (unsigned long)g_rtFmt);
        for (int i = 0; i < g_caseCount; ++i) {
            CaseRec* c = &g_cases[i];
            fprintf(f, "CASE %s hr=0x%08X self=%d ec=%d nonBlack=%d bbox=%d,%d,%d,%d dim=%dx%d | %s\n",
                c->name, (unsigned)c->hr, c->selfCheck, c->ec, c->nonBlack,
                c->bbox[0], c->bbox[1], c->bbox[2], c->bbox[3], c->w, c->h, c->note ? c->note : "");
        }
        fclose(f);
    }

    // ---- cleanup ----
    if (g_sprite) g_sprite->Release();
    if (g_font) g_font->Release();
    if (g_ds) g_ds->Release();
    if (g_rt) g_rt->Release();
    if (g_rtTex) g_rtTex->Release();
    g_dev->Release();
    d3d->Release();
    DestroyWindow(hwnd);
    if (hD3DX) FreeLibrary(hD3DX);

    int failedCases = 0;
    for (int i = 0; i < g_caseCount; ++i) if (!g_cases[i].selfCheck) failedCases++;
    printf("CAPTURE DONE: %d cases, %d self-check failures, g_fail=%d\n", g_caseCount, failedCases, g_fail);
    return g_fail ? 1 : 0;
}

// ================= compare mode =================
struct PCase { char name[32]; unsigned hr; int self; int ec; int nonBlack; int bbox[4]; int w; int h; char note[192]; };
static int ParseCases(const char* dir, PCase* out, int max) {
    char path[MAX_PATH]; sprintf(path, "%s\\cases.txt", dir);
    FILE* f = nullptr;
    if (fopen_s(&f, path, "rb") != 0 || !f) return -1;
    char line[512];
    int n = 0;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "CASE ", 5) != 0) continue;
        if (n >= max) break;
        PCase* c = &out[n];
        ZeroMemory(c, sizeof(*c));
        // CASE <name> hr=0x... self=.. ec=.. nonBlack=.. bbox=l,t,r,b dim=WxH | note
        char name[32] = {0}; unsigned hr = 0; int self = 0, ec = 0, nb = 0, b0, b1, b2, b3, w = 0, h = 0;
        char noteBuf[192] = {0};
        int matched = sscanf(line, "CASE %31s hr=%x self=%d ec=%d nonBlack=%d bbox=%d,%d,%d,%d dim=%dx%d | %191[^\n]",
            name, &hr, &self, &ec, &nb, &b0, &b1, &b2, &b3, &w, &h, noteBuf);
        if (matched < 11) { printf("compare: bad CASE line: %s", line); fclose(f); return -2; }
        strncpy(c->name, name, 31);
        c->hr = hr; c->self = self; c->ec = ec; c->nonBlack = nb;
        c->bbox[0] = b0; c->bbox[1] = b1; c->bbox[2] = b2; c->bbox[3] = b3;
        c->w = w; c->h = h;
        strncpy(c->note, noteBuf, 191);
        n++;
    }
    fclose(f);
    return n;
}

// read the RTFMT= line from a capture dir's cases.txt (21=A8R8G8B8, 22=X8R8G8B8)
static DWORD GetRtFmt(const char* dir) {
    char path[MAX_PATH]; sprintf(path, "%s\\cases.txt", dir);
    FILE* f = nullptr;
    if (fopen_s(&f, path, "rb") != 0 || !f) return 0;
    char line[256]; DWORD fmt = 0;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "RTFMT=", 6) == 0) { fmt = (DWORD)strtoul(line + 6, nullptr, 10); break; }
    }
    fclose(f);
    return fmt;
}

static int RunCompare(const char* dirA, const char* dirB) {
    static PCase ca[64], cb[64];
    int na = ParseCases(dirA, ca, 64);
    int nb = ParseCases(dirB, cb, 64);
    if (na < 0 || nb < 0) { printf("COMPARE FATAL: cases.txt missing/malformed (A=%d B=%d)\n", na, nb); return 2; }
    // ---- pre-scan structural validation ----
    // Every structural problem below is FATAL (exit 2) and must NEVER pass silently:
    // an empty-vs-empty compare used to "PASS", and a dimension mismatch scanned A's
    // extent over B's buffer (out-of-bounds read when B was smaller).
    // (1) both sides must have a non-empty case set
    if (na == 0 || nb == 0) { printf("COMPARE FATAL: empty case set (A=%d B=%d)\n", na, nb); return 2; }
    // (2) no duplicate case names within either list
    for (int i = 0; i < na; ++i) for (int j = i + 1; j < na; ++j)
        if (strcmp(ca[i].name, ca[j].name) == 0) { printf("COMPARE FATAL: duplicate case '%s' in A\n", ca[i].name); return 2; }
    for (int i = 0; i < nb; ++i) for (int j = i + 1; j < nb; ++j)
        if (strcmp(cb[i].name, cb[j].name) == 0) { printf("COMPARE FATAL: duplicate case '%s' in B\n", cb[i].name); return 2; }
    // (3) known RT formats only (21=A8R8G8B8, 22=X8R8G8B8); A and B must agree
    DWORD fmtA = GetRtFmt(dirA), fmtB = GetRtFmt(dirB);
    if (fmtA != (DWORD)D3DFMT_A8R8G8B8 && fmtA != (DWORD)D3DFMT_X8R8G8B8) { printf("COMPARE FATAL: unknown RT format in A: %lu\n", (unsigned long)fmtA); return 2; }
    if (fmtA != fmtB) { printf("COMPARE FATAL: RT format mismatch A=%lu B=%lu\n", (unsigned long)fmtA, (unsigned long)fmtB); return 2; }
    int nChan = 4;
    if (fmtA == (DWORD)D3DFMT_X8R8G8B8) nChan = 3;   // X8 has no meaningful alpha -> RGB only
    // (4) case sets must match exactly (missing on either side = FATAL); dimensions must
    // match and be positive; the expected file length (w*h*4) must equal the ACTUAL file
    // length exactly (fread alone silently accepts an over-long file, and a dim mismatch
    // overran the smaller buffer). Validated before ANY pixel scan.
    for (int i = 0; i < na; ++i) {
        PCase* A = &ca[i];
        PCase* B = nullptr;
        for (int j = 0; j < nb; ++j) if (strcmp(cb[j].name, A->name) == 0) { B = &cb[j]; break; }
        if (!B) { printf("COMPARE FATAL: case '%s' present in A but missing in B\n", A->name); return 2; }
        if (A->w <= 0 || A->h <= 0 || B->w <= 0 || B->h <= 0) { printf("COMPARE FATAL: case '%s' non-positive dims A=%dx%d B=%dx%d\n", A->name, A->w, A->h, B->w, B->h); return 2; }
        if (A->w != B->w || A->h != B->h) { printf("COMPARE FATAL: case '%s' dim mismatch A=%dx%d B=%dx%d\n", A->name, A->w, A->h, B->w, B->h); return 2; }
        size_t expLen = (size_t)A->w * (size_t)A->h * 4;
        char pathA[MAX_PATH], pathB[MAX_PATH];
        sprintf(pathA, "%s\\%s.rgba", dirA, A->name);
        sprintf(pathB, "%s\\%s.rgba", dirB, A->name);
        for (int d = 0; d < 2; ++d) {
            FILE* ft = nullptr;
            if (fopen_s(&ft, d ? pathB : pathA, "rb") != 0 || !ft) { printf("COMPARE FATAL: case '%s' pixel file missing in %s\n", A->name, d ? "B" : "A"); return 2; }
            fseek(ft, 0, SEEK_END); long act = ftell(ft); fclose(ft);
            if ((size_t)act != expLen) { printf("COMPARE FATAL: case '%s' %s file length %ld != expected %lu\n", A->name, d ? "B" : "A", act, (unsigned long)expLen); return 2; }
        }
    }
    for (int j = 0; j < nb; ++j) {
        int found = 0;
        for (int i = 0; i < na; ++i) if (strcmp(ca[i].name, cb[j].name) == 0) { found = 1; break; }
        if (!found) { printf("COMPARE FATAL: case '%s' present in B but missing in A\n", cb[j].name); return 2; }
    }
    printf("compare A=%s (%d cases, rtfmt=%lu, channels=%d)\n        B=%s (%d cases)\n", dirA, na, (unsigned long)fmtA, nChan, dirB, nb);

    char csvPath[MAX_PATH]; sprintf(csvPath, "%s\\compare.csv", dirB);
    FILE* csv = nullptr;
    if (fopen_s(&csv, csvPath, "wb") != 0 || !csv) { printf("COMPARE FATAL: cannot write %s\n", csvPath); return 2; }
    fprintf(csv, "case,status,diffCount,maxErr,firstX,firstY,firstChan,valA,valB,rectL,rectT,rectR,rectB,aOnly,selfA,selfB,ec,noteA,noteB\n");

    int matched = 0, mismatched = 0, missing = 0, selfFailed = 0, bothBlack = 0;
    for (int i = 0; i < na; ++i) {
        PCase* A = &ca[i];
        // find in B
        PCase* B = nullptr;
        for (int j = 0; j < nb; ++j) if (strcmp(cb[j].name, A->name) == 0) { B = &cb[j]; break; }
        if (!B) {
            fprintf(csv, "%s,MISSING_B,,,,,,,0,0,0,0,%d,%d,,,,missing in dirB\n", A->name, A->self, A->ec);
            missing++; mismatched++;
            printf("  %-8s MISSING in B\n", A->name);
            continue;
        }
        // load pixel files
        size_t szA = (size_t)A->w * A->h * 4, szB = (size_t)B->w * B->h * 4;
        char pathA[MAX_PATH], pathB[MAX_PATH];
        sprintf(pathA, "%s\\%s.rgba", dirA, A->name);
        sprintf(pathB, "%s\\%s.rgba", dirB, B->name);
        FILE* fa = nullptr; FILE* fb = nullptr;
        if (fopen_s(&fa, pathA, "rb") != 0 || !fa) { printf("  %-8s FATAL: cannot open %s\n", A->name, pathA); fprintf(csv, "%s,MISSING_FILE_A,,,,,,,0,0,0,0,%d,%d,,,,\n", A->name, A->self, A->ec); missing++; mismatched++; continue; }
        if (fopen_s(&fb, pathB, "rb") != 0 || !fb) { printf("  %-8s FATAL: cannot open %s\n", A->name, pathB); fprintf(csv, "%s,MISSING_FILE_B,,,,,,,0,0,0,0,%d,%d,,,,\n", A->name, A->self, A->ec); missing++; mismatched++; fclose(fa); continue; }
        BYTE* bufA = (BYTE*)malloc(szA); BYTE* bufB = (BYTE*)malloc(szB);
        if (!bufA || !bufB || fread(bufA, 1, szA, fa) != szA || fread(bufB, 1, szB, fb) != szB) {
            printf("  %-8s FATAL: pixel file size/read mismatch\n", A->name);
            fprintf(csv, "%s,SIZE_MISMATCH,,,,,,,0,0,0,0,%d,%d,,,,\n", A->name, A->self, A->ec);
            mismatched++;
            free(bufA); free(bufB); fclose(fa); fclose(fb);
            continue;
        }
        fclose(fa); fclose(fb);
        // strict same-coordinate comparison (BGRA)
        long diffCount = 0, maxErr = 0, aOnly = 0;
        int firstX = -1, firstY = -1, firstChan = -1; BYTE valA = 0, valB = 0;
        int rl = A->w, rt = A->h, rr = -1, rb = -1;
        for (UINT y = 0; y < (UINT)A->h; ++y) {
            for (UINT x = 0; x < (UINT)A->w; ++x) {
                size_t off = ((size_t)y * A->w + x) * 4;
                int pd = 0;
                for (int ch = 0; ch < nChan; ++ch) {
                    int va = bufA[off + ch], vb2 = bufB[off + ch];
                    if (va != vb2) {
                        pd = 1;
                        int e = abs(va - vb2);
                        if (e > maxErr) maxErr = e;
                        if (firstX < 0) { firstX = (int)x; firstY = (int)y; firstChan = ch; valA = (BYTE)va; valB = (BYTE)vb2; }
                    }
                }
                if (pd) {
                    diffCount++;
                    if ((int)x < rl) rl = (int)x;
                    if ((int)y < rt) rt = (int)y;
                    if ((int)x > rr) rr = (int)x;
                    if ((int)y > rb) rb = (int)y;
                }
            }
        }
        // a-only recheck: pixels where ONLY the alpha byte differs (meaningful for A8 captures only)
        long aOnlyPixels = 0;
        if (nChan == 4) {
            for (UINT y = 0; y < (UINT)A->h; ++y) for (UINT x = 0; x < (UINT)A->w; ++x) {
                size_t off = ((size_t)y * A->w + x) * 4;
                if (bufA[off] == bufB[off] && bufA[off+1] == bufB[off+1] && bufA[off+2] == bufB[off+2] && bufA[off+3] != bufB[off+3]) aOnlyPixels++;
            }
        }
        aOnly = aOnlyPixels;
        // diff PPM image (diff pixels red on darkened-A base)
        char ppmPath[MAX_PATH]; sprintf(ppmPath, "%s\\diff-%s.ppm", dirB, A->name);
        FILE* fp = nullptr;
        if (fopen_s(&fp, ppmPath, "wb") == 0 && fp) {
            fprintf(fp, "P6\n%d %d\n255\n", A->w, A->h);
            for (UINT y = 0; y < (UINT)A->h; ++y) for (UINT x = 0; x < (UINT)A->w; ++x) {
                size_t off = ((size_t)y * A->w + x) * 4;
                int isDiff = 0;
                for (int ch = 0; ch < nChan; ++ch) if (bufA[off + ch] != bufB[off + ch]) { isDiff = 1; break; }
                BYTE px[3];
                if (isDiff) { px[0] = 255; px[1] = 0; px[2] = 0; }
                else { px[0] = (BYTE)(bufA[off+2] >> 2); px[1] = (BYTE)(bufA[off+1] >> 2); px[2] = (BYTE)(bufA[off] >> 2); }
                fwrite(px, 1, 3, fp);
            }
            fclose(fp);
        }
        free(bufA); free(bufB);
        // status
        const char* status = "MATCH";
        int failReason = 0;
        if (diffCount != 0) { status = "MISMATCH"; failReason = 1; }
        if (!A->self || !B->self) { status = "SELFCK_FAIL"; failReason = 1; }
        if (A->ec && A->nonBlack == 0 && B->nonBlack == 0) { status = "BOTH_BLACK"; failReason = 1; }
        // (5) FAILED(hr) is an explicit failure (hr was parsed but never checked before)
        if ((A->hr & 0x80000000u) || (B->hr & 0x80000000u)) { status = "FAILED_HR"; failReason = 1; }
        if (A->ec != B->ec) { failReason = 1; }
        if (failReason) {
            mismatched++;
            if (!A->self || !B->self) selfFailed++;
            if (A->ec && A->nonBlack == 0 && B->nonBlack == 0) bothBlack++;
        } else matched++;
        fprintf(csv, "%s,%s,%ld,%ld,%d,%d,%d,%u,%u,%d,%d,%d,%d,%ld,%d,%d,%d,\"%s\",\"%s\"\n",
            A->name, status, diffCount, maxErr, firstX, firstY, firstChan, valA, valB,
            rr >= 0 ? rl : 0, rr >= 0 ? rt : 0, rr >= 0 ? rr : 0, rr >= 0 ? rb : 0,
            aOnly, A->self, B->self, A->ec, A->note, B->note);
        printf("  %-8s %-11s diff=%ld maxErr=%ld first=(%d,%d,ch%d,%02X->%02X) rect=(%d,%d,%d,%d) aOnly=%ld self=%d/%d\n",
            A->name, status, diffCount, maxErr, firstX, firstY, firstChan, valA, valB,
            rl, rt, rr, rb, aOnly, A->self, B->self);
    }
    // cases present in B but not A
    for (int j = 0; j < nb; ++j) {
        int found = 0;
        for (int i = 0; i < na; ++i) if (strcmp(ca[i].name, cb[j].name) == 0) { found = 1; break; }
        if (!found) {
            fprintf(csv, "%s,MISSING_A,,,,,,,0,0,0,0,%d,%d,,,,missing in dirA\n", cb[j].name, cb[j].self, cb[j].ec);
            missing++; mismatched++;
            printf("  %-8s MISSING in A\n", cb[j].name);
        }
    }
    fclose(csv);

    int verdict = (mismatched == 0) ? 0 : 2;
    char sumPath[MAX_PATH]; sprintf(sumPath, "%s\\compare-summary.txt", dirB);
    FILE* fs = nullptr;
    if (fopen_s(&fs, sumPath, "wb") == 0 && fs) {
        fprintf(fs, "render_regression compare summary\nA=%s\nB=%s\n", dirA, dirB);
        fprintf(fs, "cases(A)=%d cases(B)=%d matched=%d mismatched=%d missing=%d selfFail=%d bothBlack=%d\n",
            na, nb, matched, mismatched, missing, selfFailed, bothBlack);
        fprintf(fs, "VERDICT: %s\n", verdict == 0 ? "PASS" : "FAIL");
        fclose(fs);
    }
    printf("COMPARE %s: matched=%d mismatched=%d missing=%d selfFail=%d bothBlack=%d -> %s\n",
        verdict == 0 ? "PASS" : "FAIL", matched, mismatched, missing, selfFailed, bothBlack, verdict == 0 ? "PASS" : "FAIL");
    return verdict;
}

int main(int argc, char** argv) {
    setvbuf(stdout, nullptr, _IONBF, 0);
    if (argc >= 4 && strcmp(argv[1], "compare") == 0) {
        return RunCompare(argv[2], argv[3]);
    }
    if (argc >= 3 && strcmp(argv[1], "capture") == 0) {
        for (int i = 3; i < argc; ++i) {
            if (strcmp(argv[i], "nod3dx") == 0) g_noD3DX = true;
        }
        return RunCapture(argv[2]);
    }
    printf("usage:\n  render_regression.exe capture <outdir> [nod3dx]\n  render_regression.exe compare <dirA> <dirB>\n");
    return 2;
}
