# Changelog

All notable changes to the BVE ResourceBridge source repository are documented
in this file. The product version is 1.0.2-beta.

## 1.0.2-beta (pre-release)

Surface transfers larger than the IPC data ring are now supported. A vehicle
texture at 2048x16384 (128 MiB at 32 bpp) used to exceed the 96 MiB client ring
and abort the host process with "The host application has tried to write data
larger than one of the RTX Remix Bridge's buffers. Buffer Option:
clientChannelMemSize".

### Fixed

- `src/Bridge/src/client/d3d9_surface.cpp` `Direct3DSurface9_LSS::sendDataToServer`:
  an upload is now split into row-aligned parts when its payload exceeds what a
  single data-queue blob may carry. Parts are sent as
  `IDirect3DSurface9_UnlockRectChunk` commands, each acknowledged by the server
  before the next one is produced, so at most one part of unread data is ever in
  the ring. A single command can never carry more than one ring's worth of
  payload (the server starts reading a command's data only after its header is
  published), which is why the split is at the command level and not just at the
  blob level. Transfers that already fit keep the historical single-blob wire
  format, byte for byte.
- `src/Bridge/src/server/main.cpp` `IDirect3DSurface9_UnlockRectChunk`: the
  server keeps ONE real `LockRect` open across the parts and completes it with a
  single `UnlockRect`, so `D3DLOCK_DISCARD` keeps its meaning for the whole
  surface. A sequence that is superseded (client died mid-transfer) releases the
  pending lock instead of leaking it. `IDirect3DSurface9_UnlockRect` now consumes
  its payload before reporting a failed `LockRect`, instead of asserting in a
  release build.
- `src/Bridge/src/server/main.cpp` `ReturnSurfaceDataToClientLocked`: the
  response-ring pre-check compared a byte count against a ring size expressed in
  32-bit ELEMENTS, making the effective read-back limit four times smaller than
  the ring. It now compares bytes with bytes, so the read-back limit is the
  response ring itself. The configured `serverChannelMemSize` default is NOT
  changed; only the comparison was wrong. Read-backs larger than the response
  ring still fail with `D3DERR_INVALIDCALL`.

### Added

- `src/Bridge/src/util/util_transfer_chunking.h` — pure planning logic for the
  row-aligned split (sizes derived from the actual ring capacity, so a
  configured `clientChannelMemSize` is honored).
- `tests/large-transfer/` — 17-case capacity suite (32/64/128/256 MiB plus
  boundary, partial-rect, pitch, block-compressed, DISCARD, ring-wrap and
  recreate cases), judged byte for byte against a stock D3D9 baseline. For a
  surface whose full-surface response does not fit the response ring, four
  64x64 regions are copied on the server and compared, so the pixel comparison
  covers those extracted regions, not the whole surface.

### Verification

- The 128 MiB case reproduces the original abort with the previous pair (the
  process blocks on the error dialog and the client log records the
  `clientChannelMemSize` message) and passes with this build.
- 17/17 large-transfer cases pass with the product pair and with stock D3D9;
  the D3D9 compatibility suite stays at 16/16, the draw-rendering regression at
  52/52, the unit regression at 98/98 and the transfer-size boundary probe at
  8/8.
- Pixel comparison: transfers whose full-surface response fits the response ring
  are compared byte for byte. For the larger sizes the response ring cannot hold
  the full surface, so four 64x64 regions are copied on the server with
  `StretchRect` and compared; the claim is limited to those regions.
- On-device: a scenario that loads 8192x4096 (128 MiB) surfaces transferred
  them in 32 parts with no buffer error and no `D3DERR_INVALIDCALL`.
- Ordinary-size throughput (200 x 1 MiB uploads, three runs each): 47/47/47 ms
  before, 47/46/47 ms after. No regression was observed in this measurement.

## 1.0.1-beta (pre-release)

Pre-release built from the public sources with two client-side
fixes on the verified 1.0.0-beta lineage. `BRIDGE_VERSION` stays pinned to
`remix-main+19a5cf77` for both native targets (compatibility identifier; see
`docs/version-identity.md`); product identity remains PairId + SHA-256.

### Added

- `tests/d3d9-compat/` — new self-contained D3D9 compatibility regression
  suite (16 cases) judging texture level-count, render-target and viewport
  state behavior against measured stock D3D9 baselines (scissor reads are
  recorded only, not judged).
- `installer/BveResourceBridge.iss`: the installer shows a completion
  message box when a successful install finishes (`ssDone` only, guarded by
  `if not SilentMode` so silent runs (`/SILENT`, `/VERYSILENT`) stay quiet).

### Fixed

- `src/Bridge/src/client/d3d9_util.h` `CalculateNumMipLevels`: replaced the
  float `ceil(log2(maxDimension)) + 1` expression with an integer-only
  halving loop matching the D3D9 runtime's full mip-chain resolution
  `floor(log2(maxDimension)) + 1`. The old expression over-counted
  non-power-of-two sizes (e.g. 320x240 resolved to 10 levels while the real
  runtime builds 9 and rejects the extra level with `D3DERR_INVALIDCALL`).
- `src/Bridge/src/client/d3d9_device.cpp` `SetRenderTarget`: the client state
  model now tracks the viewport and scissor rect of the bound render target
  (full dimensions of the newly bound surface), matching the stock behavior
  measured on the real runtime: the viewport follows the new target on a
  switch and returns to the full back buffer on restore. Local state only —
  no extra `SetViewport`/`SetScissorRect` commands are forwarded to the
  server. Gated by the new `kSetRenderTargetAlwaysResetsViewport` constant
  (default `false`: update when the bound chain root, slot 0, changes).

### Verification

- Isolated public-source build (`scripts\build-all.ps1` with the pinned
  `BveEx.PluginHost.dll` 2.0.50204.1 reference) plus version identity
  verification (`scripts\verify-version.ps1`: pinned identifier present in
  both PEs, repository HEAD hash not embedded).
- Local test battery: shared-header unit regression (98 checks),
  transfer-size boundary probe, draw-rendering regression suite (52 cases,
  stock-vs-bridge pixel comparison), BVE6 non-interference suite (127
  checks). The D3D9 comparisons ran locally on a real device; the BVE6
  checks used a simulated host.
- New `tests/d3d9-compat` suite (16 cases, judged against measured stock D3D9
  behavior): the old 1.0.0-beta pair diverges in 6 cases — 4 automatic
  level-count generation failures (320x240 / 240x320 / 511x511 rejected with
  `D3DERR_INVALIDCALL`, plus the camera-monitor flow that stops at the same
  level-count generation) and 2 viewport-follow failures on render-target
  switches (the `same-rt` and `vp-custom` cases). 1.0.1-beta matches
  16/16.
- On-device checks (performed separately by the user on BVE Trainsim 5.8,
  not part of this repository's test battery): first, with the installed
  1.0.0-beta extension kept in place and only the 1.0.1-beta candidate
  payload swapped in, normal operation was reported with a vehicle
  extension that draws to multiple render targets, and `status=Loaded`
  was confirmed with the candidate client/server SHA-256 and PairId.
  Afterwards, an overwrite upgrade from 1.0.0-beta to 1.0.1-beta with the
  product Setup (the build without the completion dialog) completed with
  settings carried over, the installed extension at version 1.0.1.0,
  `status=Loaded` from the regular install location, and a clean
  BVE/bridge exit (no `D3DERR_INVALIDCALL`).
- After adding the completion dialog, the final Setup was rebuilt from the
  same sources: the 18 bundled distribution inputs are byte-identical to
  the verified build (only `BveResourceBridge.iss` differs) and the dialog
  is suppressed in silent mode by the `if not SilentMode` guard. The final
  (dialog) Setup itself has NOT been executed.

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
