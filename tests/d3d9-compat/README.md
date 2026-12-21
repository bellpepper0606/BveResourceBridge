# d3d9-compat

A small, self-contained D3D9 **compatibility regression suite**. It drives the
real `IDirect3D9`/`IDirect3DDevice9` API directly from one x86 test program to
check the resource-management behaviors a D3D9 replacement must reproduce:
texture level-count/dimension semantics, render-target retention, a
camera-monitor-style render-target + depth-stencil swap flow, viewport state
after RT switches, and clear/transform round-trips.

It is **not** BVE and loads no BVE or plugin code. Everything it needs is built
locally; the only external dependency is the Windows SDK (Direct3D 9
headers/lib).

This suite is **independent of `tests\render-regression`** (the 52-case
frame-comparison harness). That suite and its cases are not modified by this
addition; the two suites answer different questions (pixel-level render
fidelity vs. resource/state management semantics).

## Build

```
build-d3d9-compat.cmd <builddir>
```

Locates VS via `vswhere`, imports `vcvars32`, compiles `d3d9_compat.cpp`
(`/W4 /O2 /MT /utf-8`) and links `d3d9.lib user32 gdi32`. Output lands in
`<builddir>\bin\d3d9_compat-x86.exe`. The build writes only under the given
`<builddir>`; pass a fresh directory per run. x86 on purpose, so the exe loads
the same 32-bit `d3d9.dll` as the client path (system `d3d9.dll`, or a bridge
client copied next to the exe as `d3d9.dll`).

## Run

Copy the built exe next to this script (or pass `-Exe`), then:

```
# stock (system d3d9.dll)
.\run-d3d9-compat.ps1 -Stock

# bridge client/server pair (fixed expected SHAs are REQUIRED)
.\run-d3d9-compat.ps1 -ClientDll <path\to\d3d9.dll> -ServerExe <path\to\NvRemixBridge.exe> `
    -ExpectClientSha <sha256> -ExpectServerSha <sha256>

# optional: per-case verdict diff against a previous run directory
.\run-d3d9-compat.ps1 -Stock -CompareWith <previous-run-dir>
```

Each invocation creates a fresh `d3d9-compat-run-<timestamp>` directory — next
to the script by default, or inside `-RunDir <absolute path>` when supplied
(the parent must already exist; an existing target subdirectory is refused).
`-RunDir` lets runs write their artifacts into an isolated workspace instead of
the public tree. The runner writes
`inputs.txt`, `stdout.log`, `results.csv` (case, verdict), `verdict.txt` and,
when requested, `compare.csv`/`compare.txt`. Exit codes: `0` = all gates pass,
`2` = any gate failed, `3` = preflight HOLD (another BVE/bridge/render test is
already running; nothing is touched).

**Runner gates:**

- **preflight** — holds (exit 3) if a BVE process, bridge server, or another
  render/test process is running; those processes are left untouched.
- **input hashes** — in bridge mode both client and server SHA-256 must match
  the supplied fixed expectations before any copy, and the originals are
  re-hashed after the run and must be unchanged.
- **loaddll** — the `LOADEDDLL` line printed by the test must be the system
  `d3d9.dll` (under `%windir%`, not the run dir) for stock runs, and exactly
  the staged client copy for bridge runs. This proves which d3d9 was actually
  loaded.
- **per-case verdicts** — every parsed `RESULT <case> PASS|FAIL` line must be
  PASS and the `VERDICT ALL-PASS` marker must be present.
- **residue** — no staged `NvRemixBridge` may remain after the run; the staged
  server is never killed, only waited on for a finite time, and a lingering one
  is a failure. On timeout only the test process the runner started is
  terminated.

## Coverage — 16 cases

Device: one windowed 640x480 HAL device, X8R8G8B8 back buffer,
AutoDepthStencil=D24S8, no MSAA, DISCARD, IMMEDIATE, hardware vertex
processing. All textures are created `Usage=D3DUSAGE_RENDERTARGET`,
`Format=D3DFMT_A8R8G8B8`, `Pool=D3DPOOL_DEFAULT`.

**Texture creation / level semantics:**

| case | pattern | expected |
|------|---------|----------|
| tex-p2-256 | 256x256, Levels=0 | 9 levels; per-level dims |
| tex-np-320x240 | 320x240, Levels=0 (non-power-of-two) | 9 levels; per-level dims |
| tex-np-240x320 | 240x320, Levels=0 (transposed non-power-of-two) | 9 levels; per-level dims |
| tex-strip-1x64 | 1x64, Levels=0 (1xN strip) | 7 levels |
| tex-strip-64x1 | 64x1, Levels=0 (Nx1 strip) | 7 levels |
| tex-1x1 | 1x1, Levels=0 | creation only; 1 level |
| tex-pre-p2-511 | 511x511, Levels=0 (just below a power of two) | 9 levels |
| tex-post-p2-512 | 512x512, Levels=0 (power of two) | 10 levels |
| tex-exp-1 | 320x240, explicit Levels=1 | 1 level |
| tex-exp-9 | 320x240, explicit Levels=9 | 9 levels |

Expected automatic level count: `floor(log2(max(w,h))) + 1`. Per-level
dimensions: `max(1, w >> i) x max(1, h >> i)` for level `i`; every level's
`GetLevelDesc` is checked.

**State / flow:**

| case | pattern | judged on |
|------|---------|-----------|
| rt-keep | `GetRenderTarget(0)` twice at startup | non-null, 640x480, both calls agree |
| cam-flow | camera-monitor-style flow: hold orig RT -> create 320x240 RT texture -> create+swap matching DSS -> `GetSurfaceLevel(0)` -> `SetRenderTarget` -> `GetViewport` -> `Clear(TARGET)` -> `SetTransform(VIEW, identity)` -> restore orig RT -> `GetViewport` | all step HRESULTs S_OK; viewport after switch = full new target (0,0 320x240 z0..1); viewport after restore = full back buffer (0,0 640x480 z0..1) |
| same-rt | bind the same RT surface twice in a row, then query target + viewport | both binds S_OK; retained target is the 320x240 surface; viewport = full target |
| vp-custom | `SetViewport(10,20,300,200,0.25,0.75)` read-back, then RT switch and restore | exact read-back of x/y/w/h/min/max; implicit reset to full target on switch; full back buffer on restore |
| sub-level | 9-level texture: `GetLevelDesc(4)` and `GetSurfaceLevel(4)` | level 4 = 20x15 (metadata only; mip levels > 0 are not bound as RTs) |
| clear-transform | on an offscreen 320x240 RT: `Clear(TARGET)`, identity `SetTransform` for VIEW+PROJECTION, `GetTransform` read-backs | all S_OK; both read-backs exactly identity |

`cam-flow`, `same-rt` and `vp-custom` additionally **record** `GetScissorRect`
measurements at the relevant points (record-only; not judged — kept for a
later decision on whether stock also resets the scissor on an RT switch).

## Judgment rules and protocol

- Every case is judged against **stock D3D9 documented behavior**. Actual
  values (HRESULTs, level counts, per-level dimensions, full viewport tuples)
  are always printed, so a diverging implementation can be measured
  case-by-case; divergences are reported via the per-case `RESULT` lines and
  `compare.txt`, never silently allowed.
- **Output-pointer protocol:** every out parameter is initialized to null. On
  `FAILED(hr)` the pointer is never dereferenced or released, and the case is
  judged FAIL.
- **NULL RT0 is forbidden:** `SetRenderTarget(0, NULL)` is never called. All
  restores use the original surface saved via `GetRenderTarget(0)`; if that
  save fails, the case aborts as FAIL instead of restoring through NULL.
- COM references are held exactly once and released exactly once; the camera
  flow holds the original RT/DSS with its own references instead of discarding
  wrappers.
- Exit code: `0` only when all 16 cases PASS; otherwise `1`.

## Not implemented / out of scope (explicit)

- **Fixed-function only.** No pixel/vertex shaders, no state blocks.
- **No MRT / multiple render targets.** `SetRenderTarget` does accept render
  target indices 0..3, but multiple simultaneous render-target outputs require
  pixel shaders, so that is out of scope for this fixed-function-only suite.
- **No `Present`**-based presentation test; no swap-chain/flip semantics.
- **No multisampling, no fullscreen**, single adapter, `D3DDEVTYPE_HAL`, no
  REF/software device, no multi-adapter enumeration.
- **One RT format** (A8R8G8B8 textures, X8R8G8B8 back buffer). Other formats
  are out of scope.
- **No texture-data upload path testing** (lock/write pixel content); the
  suite checks creation, level metadata and state semantics only.
- **No BVE, plugins, external content, files or network.** The suite touches
  only the D3D9 render surface in-process.

## Safety notes

The runner never reads or writes any global configuration, never launches BVE,
never touches processes it did not start (except terminating its own test
process on timeout), and keeps all output inside its fresh run directory. The
same preflight/residue/hash conventions as `tests\boundary\run-boundary.ps1`
apply here.