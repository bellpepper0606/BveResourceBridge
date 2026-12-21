# tests/bve6-neutral — public independent BVE6-neutral test suite

Independent verification that the BveResourceBridge BveEX extension is **inert on BVE 6 and other
unsupported hosts**, behaves correctly on the **legacy BVE 5.8 x86** path, and is **normally off**
(no config → nothing touched). This is a public, self-contained port: it does **not** depend on any
personal path, research project, real BVE Trainsim install, third-party asset bundled in this repo,
or restored artifact.

## What is verified

| Group | Count | Subject | Expectation source |
|---|---|---|---|
| IL gate (Phase 1) | 14 | production extension IL | static gate design (fail-fast, precedes all runs) |
| Neutral scenarios (Phase 3) | 13 × 7 = 91 | pinned production extension | static expected values (`expected-values.ps1`) |
| Legacy 5.8 x86 (Phase 4) | 7 + 8 + 2 | test58 variant (BridgeRoot redirected) | self-authored reference markers |
| Disabled harness (Phase 5) | 2 × 2 | minimal x86 `DisabledHarness` | `status=DisabledNoConfig`, native not loaded, exit 0 |
| F01/F02 (Phase 6) | 2 | build #2 artifacts | independent fixed reference list |

Result integrity: every probe/harness process must exit 0; every required result row must appear
exactly once; a missing / not-run / duplicated row is a failure.

## Canonical references (EXTERNAL — not distributed with this repository)

The suite needs legitimately obtained BveEX reference assemblies. They are supplied by parameter,
verified read-only, recorded with SHA-256 + source + version, and only the minimum necessary are
copied into the isolated work directory. There is **no whole-install recursive copy, no direct
execution from an install location, and no bundling**. Insufficient references cause the runner to
**declare and stop (non-zero)**; a partial skip never yields an overall pass.

- `-PluginHostRef` — `BveEx.PluginHost.dll` (compile reference for the extension/probe + runtime load)
- `-UnembeddedResourcesRef` — `UnembeddedResources.dll` (runtime resource resolution for `App.CreateInstance`)
- `-ResourcesDir` — `Resources\` tree (runtime resource files; minimum necessary)
- `-DiagnosticsRef` — `BveEx.Diagnostics.dll` (runtime JIT for `PluginBase`/`ErrorDialog`)
- `-IldasmExe` (optional) — `ildasm.exe` (VS SDK / .NET Framework tool) for the IL gate; auto-located if omitted

## Isolation conditions (enforced by the runner)

1. Test code lives only under this directory; execution writes **only** under `-WorkDir` (an isolated
   run directory under `_evidence`). Nothing is written to the repository, the real user profile, or
   any install location.
2. **No real BVE Trainsim is launched. No elevation.** The live environment is otherwise read-only.
3. The real `%LOCALAPPDATA%\BveResourceBridge` is **read-only snapshotted** before/after each scenario
   (auxiliary confirmation). If real-user-area access cannot be excluded the runner **aborts**; the
   snapshot is auxiliary, not the primary guarantee.
4. No parallel BVE/Bridge process may be running (the runner refuses to start if one is detected).
5. The production extension is exercised only on **inert** neutral hosts; the legacy 5.8 x86 active
   path is exercised **only** through the test58 variant whose `BridgeRoot` is redirected to env
   `BVE6N_LAPP` (single-line diff, **no fallback**, verified at build time).
6. The N-series guard forbids any neutral scenario from being 5.8-x86 (the production active path).
7. Expected values are **static** (`expected-values.ps1`); they are never read from, or derived at
   runtime from, the assembly under test.
8. The subject under test is **pinned by SHA-256** (`-ExtensionSha256`), verified before any run.

## Write scope

- Created under the repository: only this directory (`tests/bve6-neutral/`).
- Written during execution: only `-WorkDir` (probe outputs, `results.csv`, IL dumps, snapshots,
  `references-manifest.csv`, `build-artifacts.csv`, `id-correspondence.csv`).
- Never written: the real user profile, any research tree, or repository sources outside this directory.

## Usage

```powershell
# Build artifacts + run the full suite into an isolated work dir:
.\tests\bve6-neutral\Invoke-Bve6Neutral.ps1 `
    -WorkDir <isolated-work-dir> `
    -ExtensionDll <path\to\BveResourceBridge.Extension.dll> `
    -ExtensionSha256 <sha256-of-the-pinned-subject> `
    -PluginHostRef <path\to\BveEx.PluginHost.dll> `
    -UnembeddedResourcesRef <path\to\UnembeddedResources.dll> `
    -ResourcesDir <path\to\Resources> `
    -DiagnosticsRef <path\to\BveEx.Diagnostics.dll> `
    -RepoRoot <this-repo-root> `
    -Sha256SumFile <path\to\SHA256SUMS-staging.txt>
```

Build-only (artifacts without running the suite): `Build-TestArtifacts.ps1` with the same reference
parameters. IL gate only: `Invoke-IlGate.ps1 -ExtensionDll <dll> -WorkDir <dir>`.

## Files

- `Probe.cs` — official-API host harness (`App.CreateInstance` + `PluginBuilder`); x86/x64.
- `DisabledHarness.cs` — minimal x86 "normally off" harness (compiles `BridgeLoaderCore.cs` unchanged).
- `Make`/`Build-TestArtifacts.ps1` — generates fake-version stubs and compiles all artifacts into `-WorkDir`.
- `Invoke-IlGate.ps1` — Phase 1 IL gate (14 checks, fail-fast).
- `expected-values.ps1` — static expected values (base/BVE6 description codepoints, legacy markers, neutral table).
- `Invoke-Bve6Neutral.ps1` — main runner (Phases -1..6, isolation guards, integrity, correspondence table).

## Known limitations (stated, not hidden)

- **Real BVE 6 / BveEX 6 host behaviour and the detection-EXCEPTION branch (`catch { return; }`) are
  not measured.** `App.Instance` is a plain static property in the isolated host, so the exception
  branch cannot be triggered by any fake host; it is covered by IL/source review only.
- The fake-version stand-ins simulate `App.BveVersion` values; they are not real BVE Trainsim.
- No real GPU / rendering is exercised here (separate scope, gated separately).