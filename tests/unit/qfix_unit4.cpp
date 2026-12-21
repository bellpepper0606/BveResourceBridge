// BveResourceBridge unit tests — pure helpers and fake-COM registry semantics.
//
// No real D3D9 runtime, no bridge launch, no real device: the server-side
// QueryRegistry (the find-based replacement for the raw query pointer map
// whose operator[] NULL insert could crash on unregistered queries) is
// exercised with a minimal fake IDirect3DQuery9, and the pure GetData
// payload-gating helpers used by both the client and the server are checked
// as decision tables.
//
// Build/run: tests\unit\build-and-run-unit.cmd (x64, MSVC, /MT).
// Exit code: 0 = all tests passed, 1 = at least one failure.

#include <d3d9.h>

#include "..\..\src\Bridge\src\util\util_query.h"
#include "..\..\src\Bridge\src\util\util_presparam.h"

#include <cstdio>
#include <cstring>

namespace {

int g_failures = 0;
int g_checks = 0;

void check(bool condition, const char* name) {
  ++g_checks;
  if (!condition) {
    ++g_failures;
    std::printf("FAIL: %s\n", name);
  } else {
    std::printf("PASS: %s\n", name);
  }
}

// Minimal fake IDirect3DQuery9 for registry lifecycle tests. The test holds
// one external reference (refs = 1); AddRef/Release adjust it. Release is
// counted so the registry's release-until-zero semantics can be verified.
class FakeQuery9 : public IDirect3DQuery9 {
public:
  LONG refs = 1;
  LONG releaseCalls = 0;
  bool destroyed = false;
  const D3DQUERYTYPE m_type;
  const DWORD m_dataSize;

  explicit FakeQuery9(D3DQUERYTYPE type, DWORD dataSize)
    : m_type(type), m_dataSize(dataSize) {}

  // IUnknown
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID /*riid*/, void** /*ppvObject*/) override {
    return E_NOINTERFACE;
  }
  ULONG STDMETHODCALLTYPE AddRef() override {
    return static_cast<ULONG>(++refs);
  }
  ULONG STDMETHODCALLTYPE Release() override {
    ++releaseCalls;
    if (refs > 0) {
      --refs;
    }
    if (refs == 0) {
      destroyed = true;
    }
    return refs > 0 ? static_cast<ULONG>(refs) : 0;
  }

  // IDirect3DQuery9
  HRESULT STDMETHODCALLTYPE GetDevice(IDirect3DDevice9** /*ppDevice*/) override {
    return D3D_OK;
  }
  D3DQUERYTYPE STDMETHODCALLTYPE GetType() override {
    return m_type;
  }
  DWORD STDMETHODCALLTYPE GetDataSize() override {
    return m_dataSize;
  }
  HRESULT STDMETHODCALLTYPE Issue(DWORD /*dwIssueData*/) override {
    return D3D_OK;
  }
  HRESULT STDMETHODCALLTYPE GetData(void* /*pData*/, DWORD /*dwSize*/, DWORD /*dwFlags*/) override {
    return S_FALSE;
  }
};

// ---------------------------------------------------------------------------
// QueryRegistry: registration
// ---------------------------------------------------------------------------
void test_registry_register_find() {
  bridge_util::QueryRegistry reg;
  FakeQuery9 q(D3DQUERYTYPE_TIMESTAMP, 8);

  check(reg.registerQuery(10, &q, D3DQUERYTYPE_TIMESTAMP, 8), "register: accepts valid query");
  check(reg.size() == 1, "register: size is 1");

  bridge_util::QueryEntry* e = reg.find(10);
  check(e != nullptr, "find: registered handle found");
  check(e && e->pQuery == &q, "find: returns the registered pointer");
  check(e && e->type == D3DQUERYTYPE_TIMESTAMP, "find: returns the registered type");
  check(e && e->dataSize == 8, "find: returns the registered data size");

  const bridge_util::QueryRegistry& cre = reg;
  check(cre.find(10) != nullptr, "find const: registered handle found");
  check(cre.find(10)->pQuery == &q, "find const: returns the registered pointer");
}

void test_registry_register_null_rejected() {
  bridge_util::QueryRegistry reg;
  // The field crash was a NULL map value dereferenced through operator[].
  // A NULL registration must be impossible.
  check(!reg.registerQuery(7, nullptr, D3DQUERYTYPE_EVENT, 4), "register: NULL query rejected");
  check(reg.size() == 0, "register: NULL query stored nothing");
  check(reg.find(7) == nullptr, "find: NULL-rejected handle absent");
}

void test_registry_register_duplicate_rejected() {
  bridge_util::QueryRegistry reg;
  FakeQuery9 q1(D3DQUERYTYPE_OCCLUSION, 4);
  FakeQuery9 q2(D3DQUERYTYPE_EVENT, 4);

  check(reg.registerQuery(5, &q1, D3DQUERYTYPE_OCCLUSION, 4), "register: first handle accepted");
  // A duplicate handle is a client/server protocol violation: it must not
  // silently replace the live registration.
  check(!reg.registerQuery(5, &q2, D3DQUERYTYPE_EVENT, 4), "register: duplicate handle rejected");
  check(reg.size() == 1, "register: duplicate does not grow the registry");
  bridge_util::QueryEntry* e = reg.find(5);
  check(e && e->pQuery == &q1, "register: duplicate keeps the original registration");
  check(!q2.destroyed && q2.refs == 1, "register: rejected query untouched by registry");
}

// ---------------------------------------------------------------------------
// QueryRegistry: find semantics (never insert-on-miss)
// ---------------------------------------------------------------------------
void test_registry_find_miss_never_inserts() {
  bridge_util::QueryRegistry reg;
  FakeQuery9 q(D3DQUERYTYPE_VCACHE, 12);
  reg.registerQuery(1, &q, D3DQUERYTYPE_VCACHE, 12);

  // The old operator[] inserted a NULL node for a missing handle - the
  // field-crash mechanism. find() must return nullptr and change nothing.
  check(reg.find(0xAAA) == nullptr, "find: missing handle returns nullptr");
  check(reg.size() == 1, "find: missing handle not inserted");
  check(!reg.contains(0xAAA), "contains: missing handle reported absent");
  check(reg.contains(1), "contains: registered handle reported present");
}

// ---------------------------------------------------------------------------
// QueryRegistry: destroy semantics
// ---------------------------------------------------------------------------
void test_registry_destroy_present() {
  bridge_util::QueryRegistry reg;
  FakeQuery9 q(D3DQUERYTYPE_TIMESTAMP, 8);
  reg.registerQuery(10, &q, D3DQUERYTYPE_TIMESTAMP, 8);

  check(reg.destroyQuery(10), "destroy: present handle destroyed");
  check(q.destroyed, "destroy: release-until-zero reached zero refcount");
  check(q.releaseCalls == 1, "destroy: exactly one Release for a single-ref query");
  check(reg.find(10) == nullptr, "destroy: entry erased");
  check(reg.size() == 0, "destroy: registry empty");
}

void test_registry_destroy_multiref() {
  bridge_util::QueryRegistry reg;
  FakeQuery9 q(D3DQUERYTYPE_OCCLUSION, 4);
  reg.registerQuery(3, &q, D3DQUERYTYPE_OCCLUSION, 4);
  q.AddRef(); // Simulate an extra internal reference (e.g. DXVK-style).
  q.AddRef();

  check(reg.destroyQuery(3), "destroy multiref: present handle destroyed");
  // safeDestroy semantics: release until the refcount reaches zero.
  check(q.releaseCalls == 3, "destroy multiref: released until refcount zero");
  check(q.destroyed, "destroy multiref: object reached zero");
  check(reg.size() == 0, "destroy multiref: entry erased");
}

void test_registry_destroy_absent_noop() {
  bridge_util::QueryRegistry reg;
  FakeQuery9 q1(D3DQUERYTYPE_EVENT, 4);
  FakeQuery9 q2(D3DQUERYTYPE_EVENT, 4);
  reg.registerQuery(1, &q1, D3DQUERYTYPE_EVENT, 4);

  // A rollback Destroy for a creation that failed on the server must be a
  // safe no-op that inserts nothing and touches nothing else.
  check(!reg.destroyQuery(2), "destroy: absent handle returns false");
  check(reg.size() == 1, "destroy: absent handle not inserted");
  check(!q2.destroyed, "destroy: absent handle touches no other object");
  check(reg.find(1) != nullptr, "destroy: other registration untouched");
  // Repeated destroys stay no-ops (idempotent).
  check(!reg.destroyQuery(2), "destroy: repeated absent handle still false");
  check(!reg.destroyQuery(0), "destroy: handle 0 absent returns false");
  check(reg.size() == 1, "destroy: registry unchanged after repeated misses");
}

void test_registry_clear_all() {
  bridge_util::QueryRegistry reg;
  FakeQuery9 q1(D3DQUERYTYPE_TIMESTAMP, 8);
  FakeQuery9 q2(D3DQUERYTYPE_TIMESTAMPDISJOINT, 4);
  reg.registerQuery(1, &q1, D3DQUERYTYPE_TIMESTAMP, 8);
  reg.registerQuery(2, &q2, D3DQUERYTYPE_TIMESTAMPDISJOINT, 4);

  reg.clearAll();
  check(reg.empty(), "clearAll: registry empty");
  check(q1.destroyed && q2.destroyed, "clearAll: all queries released");
  reg.clearAll(); // Idempotent: no crash, nothing to release.
  check(reg.size() == 0, "clearAll: still empty after repeat");
}

// ---------------------------------------------------------------------------
// Pure helpers: effective transfer size (server GetData bounding)
// ---------------------------------------------------------------------------
void test_effective_transfer_size() {
  using bridge_util::queryEffectiveTransferSize;
  check(queryEffectiveTransferSize(100, 40) == 40, "effective size: request > actual -> actual");
  check(queryEffectiveTransferSize(10, 40) == 10, "effective size: request < actual -> request (MOREDATA path)");
  check(queryEffectiveTransferSize(40, 40) == 40, "effective size: equal -> 40");
  check(queryEffectiveTransferSize(0, 40) == 0, "effective size: zero request -> 0 (poll idiom)");
  check(queryEffectiveTransferSize(100, 0) == 100, "effective size: unknown actual -> request unchanged (server applies hard cap)");
  check(queryEffectiveTransferSize(0xFFFFFFFF, 24) == 24, "effective size: huge request bounded by actual");
}

// ---------------------------------------------------------------------------
// Pure helpers: payload gating (S_FALSE is NOT a payload)
// ---------------------------------------------------------------------------
void test_payload_is_present() {
  using bridge_util::queryGetDataPayloadIsPresent;
  check(queryGetDataPayloadIsPresent(S_OK, 4), "payload present: S_OK + payload");
  check(!queryGetDataPayloadIsPresent(S_FALSE, 4), "payload present: S_FALSE is NOT a payload");
  check(!queryGetDataPayloadIsPresent(D3DERR_INVALIDCALL, 4), "payload present: failure is NOT a payload");
  check(!queryGetDataPayloadIsPresent(D3DERR_MOREDATA, 4), "payload present: MOREDATA is NOT a payload");
  check(!queryGetDataPayloadIsPresent(S_OK, 0), "payload present: zero length means no payload");
  check(queryGetDataPayloadIsPresent(S_OK, 1), "payload present: S_OK + 1 byte");
  // D3D_OK == S_OK == 0 must be treated identically.
  check(queryGetDataPayloadIsPresent((HRESULT) D3D_OK, 8), "payload present: D3D_OK alias");
}

void test_payload_should_copy() {
  using bridge_util::queryGetDataPayloadShouldCopy;
  int buf = 0;
  int blob[4] = { 0 };
  check(queryGetDataPayloadShouldCopy(&buf, blob, 16, 4, 4), "copy: valid payload copies");
  check(queryGetDataPayloadShouldCopy(&buf, blob, 4, 4, 4), "copy: payload equal to caller size copies");
  check(!queryGetDataPayloadShouldCopy(nullptr, blob, 16, 4, 4), "copy: NULL caller buffer never copies");
  check(!queryGetDataPayloadShouldCopy(&buf, nullptr, 16, 4, 4), "copy: NULL blob never copies");
  check(!queryGetDataPayloadShouldCopy(&buf, blob, 16, 0, 0), "copy: zero payload never copies");
  check(!queryGetDataPayloadShouldCopy(&buf, blob, 2, 4, 4), "copy: payload larger than caller buffer never copies");
  check(!queryGetDataPayloadShouldCopy(&buf, blob, 16, 4, 3), "copy: truncated blob never copies");
  check(queryGetDataPayloadShouldCopy(&buf, blob, 16, 4, 8), "copy: oversized received blob still copies announced payload");
}

// ---------------------------------------------------------------------------
// util_presparam: x86 14-DWORD wire layout pack/unpack (queryfix gen2)
// ---------------------------------------------------------------------------
void test_presparam_wire_constants() {
  check(bridge_util::kPresParamRawDWords == 14, "presparam: wire layout is 14 DWORDs");
  check(bridge_util::kPresParamRawBytes == 56, "presparam: wire layout is 56 bytes");
}

static D3DPRESENT_PARAMETERS makeTestPresParam() {
  D3DPRESENT_PARAMETERS p{};
  p.BackBufferWidth = 800;
  p.BackBufferHeight = 600;
  p.BackBufferFormat = D3DFMT_X8R8G8B8;
  p.BackBufferCount = 2;
  p.MultiSampleType = D3DMULTISAMPLE_2_SAMPLES;
  p.MultiSampleQuality = 0;
  p.SwapEffect = D3DSWAPEFFECT_DISCARD;
  p.hDeviceWindow = reinterpret_cast<HWND>(static_cast<uintptr_t>(0x00123456));
  p.Windowed = TRUE;
  p.EnableAutoDepthStencil = TRUE;
  p.AutoDepthStencilFormat = D3DFMT_D24S8;
  p.Flags = 0x04; // D3DPRESENTFLAG_LOCKABLE_BACKBUFFER
  p.FullScreen_RefreshRateInHz = 0;
  p.PresentationInterval = static_cast<UINT>(D3DPRESENT_INTERVAL_ONE);
  return p;
}

void test_presparam_pack_indices() {
  const D3DPRESENT_PARAMETERS p = makeTestPresParam();
  uint32_t raw[bridge_util::kPresParamRawDWords] = {};
  bridge_util::presParamPackToRaw(p, raw);
  check(raw[bridge_util::kPresParamRaw_BackBufferWidth] == 800, "pack: BackBufferWidth at index 0");
  check(raw[bridge_util::kPresParamRaw_BackBufferHeight] == 600, "pack: BackBufferHeight at index 1");
  check(raw[bridge_util::kPresParamRaw_BackBufferFormat] == static_cast<uint32_t>(D3DFMT_X8R8G8B8), "pack: BackBufferFormat at index 2");
  check(raw[bridge_util::kPresParamRaw_BackBufferCount] == 2, "pack: BackBufferCount at index 3");
  check(raw[bridge_util::kPresParamRaw_MultiSampleType] == static_cast<uint32_t>(D3DMULTISAMPLE_2_SAMPLES), "pack: MultiSampleType at index 4");
  check(raw[bridge_util::kPresParamRaw_SwapEffect] == static_cast<uint32_t>(D3DSWAPEFFECT_DISCARD), "pack: SwapEffect at index 6");
  check(raw[bridge_util::kPresParamRaw_hDeviceWindow] == 0x00123456, "pack: hDeviceWindow at index 7 (32-bit)");
  check(raw[bridge_util::kPresParamRaw_Windowed] == static_cast<uint32_t>(TRUE), "pack: Windowed at index 8");
  check(raw[bridge_util::kPresParamRaw_EnableAutoDepthStencil] == static_cast<uint32_t>(TRUE), "pack: EnableAutoDepthStencil at index 9");
  check(raw[bridge_util::kPresParamRaw_AutoDepthStencilFormat] == static_cast<uint32_t>(D3DFMT_D24S8), "pack: AutoDepthStencilFormat at index 10");
  check(raw[bridge_util::kPresParamRaw_Flags] == 0x04, "pack: Flags at index 11");
  check(raw[bridge_util::kPresParamRaw_FullScreen_RefreshRateInHz] == 0, "pack: FullScreen_RefreshRateInHz at index 12");
  check(raw[bridge_util::kPresParamRaw_PresentationInterval] == static_cast<uint32_t>(D3DPRESENT_INTERVAL_ONE), "pack: PresentationInterval at index 13");
}

void test_presparam_roundtrip() {
  const D3DPRESENT_PARAMETERS p = makeTestPresParam();
  uint32_t raw[bridge_util::kPresParamRawDWords] = {};
  bridge_util::presParamPackToRaw(p, raw);
  D3DPRESENT_PARAMETERS q{};
  bridge_util::presParamUnpackFromRaw(raw, q);
  check(q.BackBufferWidth == p.BackBufferWidth, "roundtrip: BackBufferWidth");
  check(q.BackBufferHeight == p.BackBufferHeight, "roundtrip: BackBufferHeight");
  check(q.BackBufferFormat == p.BackBufferFormat, "roundtrip: BackBufferFormat");
  check(q.BackBufferCount == p.BackBufferCount, "roundtrip: BackBufferCount");
  check(q.MultiSampleType == p.MultiSampleType, "roundtrip: MultiSampleType");
  check(q.MultiSampleQuality == p.MultiSampleQuality, "roundtrip: MultiSampleQuality");
  check(q.SwapEffect == p.SwapEffect, "roundtrip: SwapEffect");
  check(reinterpret_cast<uintptr_t>(q.hDeviceWindow) == reinterpret_cast<uintptr_t>(p.hDeviceWindow), "roundtrip: hDeviceWindow");
  check(q.Windowed == p.Windowed, "roundtrip: Windowed");
  check(q.EnableAutoDepthStencil == p.EnableAutoDepthStencil, "roundtrip: EnableAutoDepthStencil");
  check(q.AutoDepthStencilFormat == p.AutoDepthStencilFormat, "roundtrip: AutoDepthStencilFormat");
  check(q.Flags == p.Flags, "roundtrip: Flags");
  check(q.FullScreen_RefreshRateInHz == p.FullScreen_RefreshRateInHz, "roundtrip: FullScreen_RefreshRateInHz");
  check(q.PresentationInterval == p.PresentationInterval, "roundtrip: PresentationInterval");
}

void test_presparam_hwnd_truncation() {
  // The synthesized invalid handle the old 8-byte read produced when
  // Windowed=TRUE (upper 32 bits from the adjacent Windowed DWORD). Packing
  // must truncate to the low 32 bits; unpacking zero-extends.
  D3DPRESENT_PARAMETERS p{};
  p.hDeviceWindow = reinterpret_cast<HWND>(static_cast<uintptr_t>(0x0000000100123456));
  p.Windowed = TRUE;
  uint32_t raw[bridge_util::kPresParamRawDWords] = {};
  bridge_util::presParamPackToRaw(p, raw);
  check(raw[bridge_util::kPresParamRaw_hDeviceWindow] == 0x00123456, "hwnd: pack truncates to low 32 bits");
  D3DPRESENT_PARAMETERS q{};
  bridge_util::presParamUnpackFromRaw(raw, q);
  check(reinterpret_cast<uintptr_t>(q.hDeviceWindow) == 0x00123456, "hwnd: unpack zero-extends to 64 bits");
  check(q.Windowed == TRUE, "hwnd: adjacent Windowed field unaffected");
}

void test_presparam_resolved_writeback_path() {
  // Pseudo server-response path for the gen2 write-back feature (no bridge):
  // app supplied Windowed with BBW=0/BBH=0; the real runtime resolved the
  // size to 800x600; the server packs the resolved struct and the client
  // unpacks it into the value written back to the app's struct.
  D3DPRESENT_PARAMETERS appSupplied{};
  appSupplied.Windowed = TRUE;
  appSupplied.BackBufferWidth = 0;
  appSupplied.BackBufferHeight = 0;
  appSupplied.BackBufferCount = 1;
  appSupplied.BackBufferFormat = D3DFMT_X8R8G8B8;
  appSupplied.SwapEffect = D3DSWAPEFFECT_DISCARD;
  appSupplied.hDeviceWindow = reinterpret_cast<HWND>(static_cast<uintptr_t>(0x000A0001));

  D3DPRESENT_PARAMETERS serverResolved = appSupplied;
  serverResolved.BackBufferWidth = 800;
  serverResolved.BackBufferHeight = 600;

  uint32_t raw[bridge_util::kPresParamRawDWords] = {};
  bridge_util::presParamPackToRaw(serverResolved, raw);

  D3DPRESENT_PARAMETERS writeBack{};
  bridge_util::presParamUnpackFromRaw(raw, writeBack);
  check(writeBack.BackBufferWidth == 800, "writeback: resolved BackBufferWidth reaches the client value");
  check(writeBack.BackBufferHeight == 600, "writeback: resolved BackBufferHeight reaches the client value");
  check(writeBack.Windowed == TRUE, "writeback: Windowed preserved");
  check(writeBack.BackBufferFormat == appSupplied.BackBufferFormat, "writeback: format preserved");
  check(writeBack.SwapEffect == appSupplied.SwapEffect, "writeback: SwapEffect preserved");
  check(reinterpret_cast<uintptr_t>(writeBack.hDeviceWindow) == 0x000A0001, "writeback: hDeviceWindow preserved (zero-extended)");
}

} // namespace

int main() {
  std::printf("queryfix unit tests (fake COM only - no real D3D9, no bridge)\n");
  test_registry_register_find();
  test_registry_register_null_rejected();
  test_registry_register_duplicate_rejected();
  test_registry_find_miss_never_inserts();
  test_registry_destroy_present();
  test_registry_destroy_multiref();
  test_registry_destroy_absent_noop();
  test_registry_clear_all();
  test_effective_transfer_size();
  test_payload_is_present();
  test_payload_should_copy();
  test_presparam_wire_constants();
  test_presparam_pack_indices();
  test_presparam_roundtrip();
  test_presparam_hwnd_truncation();
  test_presparam_resolved_writeback_path();

  std::printf("\n%d checks, %d failures\n", g_checks, g_failures);
  if (g_failures != 0) {
    std::printf("RESULT: FAIL\n");
    return 1;
  }
  std::printf("RESULT: PASS\n");
  return 0;
}