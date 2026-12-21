# THIRD-PARTY NOTICES — BVE ResourceBridge

This file indexes the third-party code contained in, or referenced by, this
source repository. The authoritative, approved license texts are bundled in
[`licenses/`](licenses/) (10 documents, index:
[`licenses/BUNDLE-LICENSES.txt`](licenses/BUNDLE-LICENSES.txt)); the binary
distribution bundles the same documents. Upstream license texts retained
verbatim inside the bridge tree: [`src/Bridge/LICENSE-MIT`](src/Bridge/LICENSE-MIT)
(NVIDIA bridge-remix MIT) and
[`src/Bridge/ThirdPartyLicenses.txt`](src/Bridge/ThirdPartyLicenses.txt).

**Scope note.** The root [LICENSE](LICENSE) (MIT, Copyright (c) 2026
bellpepper0606) applies ONLY to the portions this project authored and is
entitled to license: the BveEX extension, the PowerShell tools, config/manifest
generation, the documentation, and the in-house modifications to the NVIDIA
upstream code. It does NOT re-license any third-party portion. Upstream and
third-party portions remain under their original licenses; nothing here grants
additional rights to any third-party work.

## 1. Contained in this repository (source redistribution)

| Component | Where | License | Notice |
|---|---|---|---|
| NVIDIA RTX Remix Bridge (bridge-remix), base commit `7dbbd371cb0bb92276f59536ef5f12b489b73550`, MODIFIED by this project | `src/Bridge/` (client/server/util) | MIT (NVIDIA) | `licenses/LICENSE-NVIDIA-bridge-remix-MIT.txt`; in-file NVIDIA copyright headers retained; modifications: `licenses/NOTICE-Modifications-Attribution.txt` |
| Microsoft Detours 4.0.1 (statically incorporated into the client via textual includes in `d3d9_bootstrap.cpp`) | `src/Bridge/ext/Detours/src/` | MIT (Microsoft) | `licenses/LICENSE-Microsoft-Detours-MIT.txt`; upstream submodule pin `734ac64899c44933151c1335f6ef54a590219221` (sources vendored, samples/tests excluded) |
| Tracy Profiler (header closure needed by the build; `TRACY_ENABLE` is OFF for product builds) | `src/Bridge/src/tracy/` | BSD 3-Clause (Bartosz Taudul) | `src/Bridge/ThirdPartyLicenses.txt` (Tracy section) |
| moodycamel ConcurrentQueue (within Tracy headers) | `src/Bridge/src/tracy/client/tracy_concurrentqueue.h` | Simplified BSD (Cameron Desrochers, 2013-2016) | in-file notice |
| SPSCQueue (within Tracy headers) | `src/Bridge/src/tracy/client/tracy_SPSCQueue.h` | MIT (Erik Rigtorp, 2020) | in-file notice |
| DXVK-derived `config.cpp/.h` (modified and reduced version) | `src/Bridge/src/util/config/` | zlib/libpng (Philip Rebohle / Joshua Ashton) | `src/Bridge/ThirdPartyLicenses.txt` (DXVK section); in-file notice |
| Boost-derived `hash_combine` (modified) | `src/Bridge/src/client/d3d9_module.cpp` | BSL-1.0 | `src/Bridge/ThirdPartyLicenses.txt` (Boost section) |
| MSVC STL (C++ standard library used by the build; statically linked) | build toolchain (not vendored) | Apache 2.0 WITH LLVM exception | `licenses/LICENSE-STL.txt` |

### Reference notices (NOT compiled into product binaries)

| Component | Status | License | Notice |
|---|---|---|---|
| LZ4 / LZ4 HC (Yann Collet) | The headers `tracy_lz4*.hpp` are distributed within the Tracy header closure and carry the in-file notice (real included code, not a mere reference). The `.cpp` implementations are `TRACY_ENABLE`-only: NOT distributed here and NOT compiled in product builds — distinct from the Tracy-enabled LZ4 implementation. | BSD 2-Clause | `licenses/LICENSE-LZ4.txt` |
| rpmalloc (Mattias Jansson) | Header distributed within the Tracy closure; implementation `.cpp` is `TRACY_ENABLE`-only and NOT distributed/compiled. | Public Domain | in-file notice in `tracy_rpmalloc.hpp` |
| libbacktrace | Referenced by Tracy only under `TRACY_ENABLE` callstack options; absent from this tree; not compiled. | (various) | n/a |

## 2. Used by the build / distribution but NOT distributed here

| Component | Role | License | Notice |
|---|---|---|---|
| Inno Setup 6.7.4 | installer builder — installer source is included under `installer/` and is built with ISCC (Inno Setup 6.7.4) | Inno Setup License | `licenses/LICENSE-Inno-Setup.txt`, `licenses/NOTICE-Inno-Setup-Components.txt` (bundled for the binary distribution). The official Japanese language file `installer/languages/Japanese.isl` is included unmodified. ISCC component sources (RemObjects / UniPs) are not bundled here and are used through Inno Setup; see `licenses/NOTICE-Inno-Setup-Components.txt` §5 for their provenance/acquisition. |
| LZMA SDK (Igor Pavlov) | Inno Setup lzma2 decompression component | Public Domain (per component headers) | `licenses/NOTICE-Inno-Setup-Components.txt` |
| Meson / Ninja / Python / Visual Studio 2022 (MSVC + Windows SDK) | build tools (existing tools only) | various | build-time only; no Microsoft SDK/VC DLLs are bundled; CRT/STL statically linked |
| BveEX / BveEx.PluginHost | runtime host and build reference (`-PluginHostRef`); NOT bundled | Based on PolyForm Noncommercial License 1.0.0 (standard) + individual special permissions per the official guide | see `licenses/BUNDLE-LICENSES.txt` section [4]; official guide: https://bveex.okaoka-depot.com/support/license |
| BVE Trainsim 5.8 | runtime target; NOT bundled | (vendor) | user installs from official source |

## 3. Attribution and non-endorsement

The bridge client/server are unofficial modified derivatives of NVIDIA RTX
Remix Bridge. They are NOT officially distributed, recommended, or endorsed by
NVIDIA; NVIDIA names/trademarks are used solely for attribution of origin.
Upstream PE metadata (e.g., CompanyName=NVIDIA) is retained as an upstream
implementation decision and does not indicate an NVIDIA official product. See
[`licenses/NOTICE-Modifications-Attribution.txt`](licenses/NOTICE-Modifications-Attribution.txt).

BveEX license conditions are independent of this project's MIT grant: the
standard BveEX license is based on the PolyForm Noncommercial License 1.0.0,
with individual special permissions for specific cases (per the official guide). BveEX conditions apply to
the BveEX product itself and do not affect the MIT license of this plugin's
own portions. Conversely, the MIT License of this project does NOT grant any
permission to use the BveEX product itself. Consult the official guide for
BveEX conditions.