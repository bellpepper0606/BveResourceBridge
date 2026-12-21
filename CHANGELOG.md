# Changelog

All notable changes to the BVE ResourceBridge source repository are documented
in this file. The product version is 1.0.0-beta.

## 1.0.0-beta (public source)

Initial public source release of the product sources.

### Added

- Public source repository for BVE ResourceBridge 1.0.0-beta:
  - `src/Bridge/` — bridge client (x86, `d3d9.dll` proxy) and server (x64,
    `NvRemixBridge.exe`) sources, modified from NVIDIA RTX Remix Bridge
    (upstream base commit `7dbbd371cb0bb92276f59536ef5f12b489b73550`, MIT).
    Modification history: `docs/provenance.md`.
  - `src/Extension/` — BveEX extension (`BveResourceBridge.Extension.dll`,
    .NET Framework 4.x): guarded client load, PairId + SHA-256 runtime package
    verification, process-local log redirection, BVE6 non-interference
    (load-only on BveVersion.Major == 6).
  - `scripts/` — one-command product build (`build-all.ps1`), version identity
    verification (`verify-version.ps1`), package manifest assembly with fresh
    PairId issuance and SHA-256 re-verification (`assemble-package.ps1`),
    checksum generation (`make-checksums.ps1`), product `bridge.conf` template.
  - `tests/` — shared-header unit regression (98 checks, `qfix_unit4.cpp`),
    transfer-size boundary probe for the `DrawIndexedPrimitiveUP` MinIndex fix
    (`boundary_probe.cpp`), automated draw-rendering regression suite
    (52 cases, stock-vs-bridge pixel comparison, `render_regression.cpp`).
  - `licenses/` — approved bundled third-party license/notice documents (10)
    plus the root MIT license for in-house portions.
  - `.github/workflows/windows-build.yml` — Windows CI: build both native
    targets, compile tests, unit regression, version identity verification,
    distribution-candidate and SHA generation. Real-GPU / real-BVE tests are
    deliberately NOT part of CI. No automatic release or external publication.
  - `docs/` — architecture, build guide, version identity, provenance, testing
    guide, BveEX runtime notes, known limitations.

### Product behavior (carried from the verified 1.0.0-beta binaries)

- D3D9 query handling: NULL-dereference fix with real HRESULT propagation
  (queryfix base).
- `Reset`/`ResetEx`: client-side implicit viewport/scissor restore to the full
  backbuffer on success (gen3 behavior).
- `DrawIndexedPrimitiveUP`: forward `(MinIndex + NumVertices) * stride` bytes
  from the array head with 64-bit overflow guards and writer-ring capacity
  checks rejected BEFORE any queue write (gen4 behavior).
- D3D9 error/device-lost semantics fixes (P1-P5) and const-correctness fixes
  carried from the local upstream lineage.
- Product configuration default: `client.enableDpiAwareness = False`
  (`scripts/package-templates/bridge.conf`).

### Build system

- `BRIDGE_VERSION` pinned to `remix-main+19a5cf77` for BOTH product targets,
  independent of `.git` metadata or tags (compatibility identifier; product
  identity is PairId + SHA-256). See `docs/version-identity.md`.
- Upstream NvRemixLauncher target and `gametargets` configuration are not part
  of the product and are not distributed; the Meson configuration skips them
  without changing client/server behavior.

### Notes

- The installer and its legal bundle generation are pending final approval;
  `installer/` carries a placeholder note only. The approved license documents
  are already bundled in `licenses/`.
- Upstream bridge-remix is deprecated (its code moved to the bridge folder of
  the dxvk-remix repository, per the upstream README). This repository tracks
  the last upstream `main` commit `7dbbd371` as the modification base.