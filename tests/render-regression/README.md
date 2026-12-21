# render-regression

A self-contained D3D9 **render-regression harness** used to validate that a
BveResourceBridge client/server pair reproduces stock `d3d9.dll` rendering for the
fixed-function draw/state patterns the bridge forwards. It is **not** BVE and does
not load BVE: it drives the real `IDirect3D9`/`IDirect3DDevice9` API directly from a
small x86 test program and compares captured frames pixel-for-pixel.

**Matching all 52 cases is NOT a guarantee that all real-BVE rendering is identical.**
This suite is a *proxy*: it reproduces the fixed-function D3D9 call patterns it
exercises under controlled conditions. Real BVE rendering may use paths, state
combinations, or resources not covered here (see "Not implemented / out of scope"
below), so a 52/52 match is strong evidence of bridge fidelity for the covered
patterns — not a proof for the entire BVE workload.

Everything it needs is built locally; the only external dependency is the Windows
SDK (Direct3D 9 headers/lib) and, for the font/sprite/mesh cases, the system
`d3dx9_43.dll` (loaded dynamically, never bridged).

## Build

```
build-render-regression.cmd <builddir>
```

Locates VS via `vswhere`, imports `vcvars32`, compiles `render_regression.cpp`
(`/W4 /O2 /MT /utf-8`) and links `d3d9.lib user32 gdi32`. Output lands in
`<builddir>\bin\render_regression-x86.exe`. The build is reproducible and writes
only under the given `<builddir>`; pass a fresh directory per run.

## Run

```
render_regression-x86.exe capture <outdir> [nod3dx]
render_regression-x86.exe compare <dirA> <dirB>
```

- `capture <outdir>` — creates a 640x480 windowed device, runs all 52 cases, and
  writes one `<case>.rgba` frame + a `cases.txt` index (LOADEDDLL, D3DX presence,
  RTFMT, per-case hr/self-check/nonBlack/bbox/dim) into `<outdir>`. `nod3dx` skips
  the d3dx9 dynamic load (diagnostic mode; font/sprite/mesh cases degrade).
- `compare <dirA> <dirB>` — reads both `cases.txt` indexes and compares frames.
  **Structural validation runs before any pixel scan** and is FATAL (exit 2) on:
  empty case set, duplicate case names, unknown/mismatched RT format, a case missing
  on either side, non-positive or mismatched dimensions, or a pixel file whose actual
  length differs from `w*h*4`. Only then are frames compared (RGB-only for X8
  captures, full BGRA for A8). `FAILED(hr)` is an explicit per-case failure.

Exit codes: capture `0` = all self-checks pass, `1` = any self-check failed,
`2` = hard failure. compare `0` = PASS, `2` = FAIL/FATAL.

## Coverage — 52 cases

**U family — DrawIndexedPrimitiveUP and index-window semantics** (the class the
queryfix targets):

| case | pattern |
|------|---------|
| U0 | baseline quad, `MinIndex=0 NumVertices=4 primCount=1` |
| U1 | one 30-entry vertex array, three consecutive draws in one frame (per-subset index windows) |
| U2 | four quads with per-quad windows (`min=0/4/8/12`), texture x material MODULATE on consecutive draws |
| U3 | INDEX32 indices at `min=6` plus a `min=0` control draw |
| U4 | offset-pointer control: `data = array + 6*stride`, relative indices, `min=0` |
| U5 | managed VB+IB (D3DX mesh) via `SetStreamSource`+`SetIndices`+`DrawIndexed` |
| U6 | D3DX mesh `DrawSubset(0)` path |
| U7 | two-subset UP shape; subset 1 at `min=6` is the gen3-decisive draw |

**S family — device/state behavior:**

| case | pattern |
|------|---------|
| S1a/b | full initial-state dirty + re-apply; frame 2 must equal frame 1 |
| S2a/b | opaque -> transparent (ZWrite off, alpha<1) -> opaque blend ordering |
| S3a/b | alpha-test discards alpha-0 texels; test-off control |
| S4a/b/c | blend states on a translucent quad over a background (channel extraction) |
| S5a/b | depth occlusion with ZEnable on / off |
| S6a/b/c | cull modes on one CCW-front triangle |
| S7a/b | sampler addressing Wrap vs Clamp on a border texture, UV spanning 0..3 |
| S8a/b/c | projection switching (ortho / LH perspective) on identical world geometry |
| S9a/b | light-toggle shading gradient / flat-ambient control |
| S10a/b/c | fog EXP / LINEAR / off under perspective |
| S11a/b | Z-only `Clear` between passes vs full clear |
| S12a/b | clear color on the UI path |
| S13a/b/c | frame-type sequence scene -> UI -> scene; frames must agree |
| S14a/b/c | back-buffer `Reset`: baseline, same-size Reset, 640x480->800x600 resize (implicit-viewport stretch) |
| S14bG/cG | post-Reset glyph frames as pixel-compared cases (not just glyph counts) |
| S15a/b | D3DXFont glyph pixels via sprite / NULL-sprite paths |
| S16a/b | fade alpha computed from `GetTransform` read-backs |
| S17a/b | UV edit: lock full VB, modify only V, redraw |
| S18a/b | per-vertex morph on a managed fan mesh |

## Proxy conditions (what this suite stands in for)

The suite is a **proxy**: it exercises each D3D9 API surface under controlled
conditions that mirror how the observed call sites use them, so a bridge that renders
these frames identically to stock is very likely to render the real workload
identically too. Key proxy conditions:

- **Index windows are valid.** Every UP draw keeps its indices inside
  `[MinIndex, MinIndex+NumVertices)`. This is the invariant a broken client violates
  by forwarding the wrong vertex range; the suite's U/S2 cases fail loudly when it is
  broken (see negative control below).
- **Flat-shading base.** `LIGHTING=TRUE` + white global ambient + material
  `Ambient=Diffuse` + lights disabled yields a flat material color on the FVF 0x112
  path; the lighting-ON production path is covered separately by S9a.
- **LH perspective** uses `_34=1, _44=0` so `clip.w = z`; world-side and
  projection-side matrix read-backs are divided with the same integer truncation the
  observed fade pattern uses.
- **Reset recipe**: font+sprite `OnLostDevice` -> release all DEFAULT-pool refs ->
  `Reset` with `BackBufferWidth/Height=0` -> `OnResetDevice` -> re-apply states incl.
  FVF/stream source. After Reset the harness deliberately does **not** re-bind the
  back buffer (an explicit `SetRenderTarget` right after Reset would mask a stale
  implicit viewport); S14c verifies the implicit viewport actually tracks the resize.
- **One vertex-array head per scene**: consecutive draws share the same
  `pVertexStreamZeroData`; each draw carries its own index window.

## Not implemented / out of scope (explicit)

- **Fixed-function only.** No pixel/vertex shaders, no state blocks, no `D3DTS_*`
  beyond world/view/projection/texture.
- **No multisampling**, no `D3DPRESENT_PARAMETERS` beyond the windowed X8 path used
  here; no fullscreen, no swap-chain chains beyond the S14 back-buffer path.
- **No `IDirect3DDevice9Ex`** surface is exercised (the bridge's Ex casting is out of
  scope for frame regression).
- **Texture data path**: the composite textures are initialized with a `LockRect`
  **write** (`MakeTexture`, render_regression.cpp:211 — checker/stripe/border patterns
  written pixel-by-pixel at creation), and frames are read back with
  `GetRenderTargetData` + `LockRect` **read**. What is out of scope is *dedicated*
  texture-update testing (re-locking an already-used texture mid-run), mip-subresource
  locking, and shared-handle textures — not the `LockRect` write used at initialization.
- **No `Present`-based presentation test** — frames are read back offscreen; the suite
  never calls `Present`, so swap-chain/flip semantics are not regression-checked here.
- **Single adapter**, `D3DDEVTYPE_HAL`, hardware vertex processing; no REF/software
  device, no multi-adapter enumeration.
- **RT format** is X8R8G8B8 (with an A8R8G8B8 fallback); the comparator switches to
  RGB-only for X8. Other RT formats are out of scope.
- **No DirectInput, no audio, no resource/filesystem bridging** — the suite touches
  only the D3D9 render surface.
- **d3dx9_43** (font/sprite/mesh) is loaded from the system and is itself never
  bridged; only the device calls it makes are forwarded.

## Bridge pair execution (runner)

`run-render-regression.ps1` orchestrates the full matrix in one fresh
`runs\render-regression-<ts>\` directory: reproducible build, stock captures (x2 +
stability compare), a frozen-gen4 pair run, a frozen-gen3 negative-control run, the
comparator 1-pixel sanity, and the structural negative tests, then `results.csv` +
`summary.txt`. Exit `0` only when every gate passes.

```
& run-render-regression.ps1 [-TimeoutSec 240] [-SkipGen3]
    [-Gen4PayloadDir <dir>] [-Gen3PayloadDir <dir>]
    [-Gen4ClientSha <sha>] [-Gen4ServerSha <sha>]
    [-Gen3ClientSha <sha>] [-Gen3ServerSha <sha>]
    [-Gen4PairId <id>] [-Gen3PairId <id>]
```

The payload dirs and expected SHA-256 hashes are **parameters**; the defaults are the
known frozen kit hashes. Verification is a **fixed match of the actual file hash
against the expected value** — not merely self-consistency with the payload's own
`package.txt` (the manifest is cross-checked secondarily). Override the parameters to
run a different/future build. `-SkipGen3` skips the negative-control pair and requires
no gen3 input.

A bridge pair is run by mirroring its payload next to the test exe — the client is
copied as `d3d9.dll` and `.trex\NvRemixBridge.exe` + `.trex\bridge.conf` sit beside
it, because the client resolves the server **relative to its own module directory**
(`gRemixFolder`), not from `%LOCALAPPDATA%\BveResourceBridge\config.txt`. The runner
therefore **never reads or writes the global config**, and never touches real BVE, the
live config, or the frozen artifacts. `LOADEDDLL` recorded in each `cases.txt` proves
which d3d9 was loaded (system for stock, the app-dir client for bridge runs).

**Safety gates:**

- **Preflight aborts** (exit 3, touching nothing) if `BveTs`, `NvRemixBridge`, or a
  previous `render_regression-x86` is already running — the suite never runs alongside
  another BVE/bridge workload.
- **Server cleanup is definite-link-only.** A `NvRemixBridge` process is force-killed
  only when **all** of these hold: its exe path exactly matches this run's dedicated
  payload server, **and** its parent is this run's suite exe, **and** it was created
  inside this run's time window (PID-reuse guard). Anything else is left untouched and
  **reported as a failure** (never silently ignored, never killed by PID-diff alone).
  Natural exit is the baseline; the kill path is a timeout-only safety net.
- Each subprocess runs in its **own independent working directory** (its capture out
  dir / a per-compare work dir), never the shared build or current directory.

**Per-run gates:**

| gate | requirement |
|------|-------------|
| payload-sha (pre/post) | actual client/server hashes == expected frozen hashes (+ manifest cross-check), before and after the run |
| stock-self | both stock captures: exit 0, **52 cases**, no timeout, 0 self-failures, loaded d3d9 is the **system** one (`C:\Windows\…`, not under the run dir) |
| stock-stability | stock-m1 vs stock-m2: exit 0, 0 mismatched, 0 missing |
| gen4-self / gen4-loaddll | exit 0, 52 cases, 0 self-failures; `LOADEDDLL` == the app-dir `gen4-bin\d3d9.dll` |
| gen4-match | vs stock: exit 0, 0 mismatched, 0 missing |
| gen3-capture / gen3-loaddll | 52 cases, no timeout; `LOADEDDLL` == the app-dir `gen3-bin\d3d9.dll` (capture exit may be 1 — its self-failures are the expected negative control) |
| gen3-negative | compare exit 2 **and** the bad-case set is **exactly** `{U1,U2,U3,U7,S2a,S2b}` — the six MinIndex>0 UP draws, no more and no fewer |
| sanity | the **only** bad case is `U0` and its diff is **exactly 1 pixel** (a failure for any other reason does not pass) |
| neg-empty / neg-missing / neg-size | each structural negative input is rejected FATAL (non-zero exit) |
| residual | no `NvRemixBridge` left after the run; any unlinkable residual is a failure |

Expected results: stock self-checks all pass and are stable; the gen4 pair matches
stock on all 52 cases; the gen3 pair **fails** exactly on the six MinIndex>0 UP cases
(the negative control proving the suite detects the bug); the comparator catches a
single flipped pixel and rejects the structural negative inputs.

## Extracted call-site table

The full BVE API call-site table produced during case design
(`bve-api-table.md`, 238 files / 319 call sites) lives in the **private** run
directory `runs\render-regression-20261218-110542\` and is deliberately **not**
reproduced in this suite directory. Case comments here cite source locations only as
provenance pointers; no recovered source is reprinted in the suite.
