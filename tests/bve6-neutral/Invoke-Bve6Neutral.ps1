# Invoke-Bve6Neutral.ps1 — main runner for the public independent BVE6-neutral suite.
#
# Phases:
#   -1  isolation pre-checks (WorkDir new+under evidence root, parallel process, reference
#       sufficiency, extension SHA pin, N-table 5.8-x86 guard, real-user-area exclusion)
#    0  build isolated artifacts (Build-TestArtifacts.ps1, WorkDir pre-created by this runner)
#    1  IL gate — 14 checks, FAIL-FAST before any run (Invoke-IlGate.ps1) on the working copy
#    2  real-dir snapshot (read-only AUXILIARY confirmation)
#    3  neutral scenarios N01-N13 against the PINNED production working copy (7 checks each)
#    4  legacy 5.8 x86: L01/L02 no-config, L03/L04 with-config (test58 vs SELF-AUTHORED ref58),
#       L05/L06 normalized ORDER-INCLUSIVE full-line log comparison
#    5  X01 disabled harness (single execution; status + result-pass in the main table)
#    6  F01/F02 public-version replacements (NOT the old frozen 59-file re-verification)
#
# Result integrity: the full expected 127 (Scenario, Check) set is predefined in
# expected-values.ps1 and verified against the measured results BIDIRECTIONALLY (set equality,
# no duplicates, exact count). Every one of the 18 processes (13 neutral + 4 legacy + 1 disabled)
# must exit 0; a missing / not-run / duplicated row or a non-zero exit is a FAILURE. Required
# output lines are matched uniquely (managed=yes required).
#
# Canonical references are EXTERNAL. Insufficient references => declare and STOP (non-zero); a
# partial skip never yields an overall pass. Real BVE Trainsim is NEVER launched; no elevation;
# writes go only under -WorkDir. The real user profile is read-only-snapshotted (auxiliary).

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$WorkDir,
    [Parameter(Mandatory = $true)][string]$ExtensionDll,
    [Parameter(Mandatory = $true)][string]$ExtensionSha256,
    [Parameter(Mandatory = $true)][string]$PluginHostRef,
    [Parameter(Mandatory = $true)][string]$UnembeddedResourcesRef,
    [Parameter(Mandatory = $true)][string]$ResourcesDir,
    [Parameter(Mandatory = $true)][string]$DiagnosticsRef,
    [Parameter(Mandatory = $true)][string]$RepoRoot,
    [Parameter(Mandatory = $true)][string]$Sha256SumFile,
    [Parameter(Mandatory = $true)][string]$Sha256SumFileSha256,
    [Parameter(Mandatory = $true)][string]$StagingRoot,
    [string]$EvidenceRoot = '',
    [string]$PluginHostExpectedVersion = '2.0.50204.1',
    [string]$DiagnosticsExpectedVersion = '2.0.41222.1',
    [string]$CscExe = '',
    [string]$IldasmExe = ''
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'expected-values.ps1')

$RepoRoot = (Resolve-Path $RepoRoot).Path
$WorkDir = [System.IO.Path]::GetFullPath($WorkDir)
$ExtensionSha256 = $ExtensionSha256.ToUpperInvariant()

$results = New-Object System.Collections.ArrayList
$procExits = New-Object System.Collections.ArrayList
function Add-Result([string]$scenario, [string]$check, [bool]$ok, [string]$detail) {
    [void]$results.Add([pscustomobject]@{ Scenario = $scenario; Check = $check; Ok = $ok; Detail = $detail })
    Write-Host (([string]$ok) + ' | ' + $scenario + ' | ' + $check + ' | ' + $detail)
}
function Fail-Hard([string]$m) { throw $m }

# ================= Phase -1: isolation pre-checks =================
Write-Host '==== Phase -1: isolation pre-checks ===='

# (a) WorkDir: must be NEW and (if EvidenceRoot given) under it. This runner is the creator;
#     Build-TestArtifacts is then invoked with -WorkDirPreCreated so it does not reject the path.
if (Test-Path -LiteralPath $WorkDir) { Fail-Hard "WorkDir already exists (refusing; pass a NEW directory): $WorkDir" }
if ($EvidenceRoot) {
    $er = [System.IO.Path]::GetFullPath($EvidenceRoot).TrimEnd('\') + '\'
    if (-not $WorkDir.StartsWith($er, [StringComparison]::OrdinalIgnoreCase)) { Fail-Hard "WorkDir must be under EvidenceRoot ($er): $WorkDir" }
}
New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null
Set-Content -LiteralPath (Join-Path $WorkDir '.runner-created-workdir') -Value 'created-by-Invoke-Bve6Neutral' -Encoding UTF8
Write-Host "[isolation] WorkDir created (new): $WorkDir"

# (b) No parallel BVE / Bridge / test / render process before (and after) starting.
function Assert-NoParallelProcess([string]$stage) {
    $forbiddenProc = @('BveTs', 'BveTs64', 'NvRemixBridge', 'BveResourceBridge', 'Probe32', 'Probe64', 'DisabledHarness', 'render_regression-x86', 'render_regression')
    # Get the FULL process list with -ErrorAction Stop so an enumeration failure is NOT silently
    # treated as "0 processes"; then extract the forbidden targets from that list.
    $all = @(Get-Process -ErrorAction Stop)
    $running = @()
    foreach ($name in $forbiddenProc) {
        $p = @($all | Where-Object { $_.ProcessName -eq $name })
        if ($p.Count -gt 0) { $running += ($name + '(' + $p.Count + ')') }
    }
    if ($running.Count -gt 0) { Fail-Hard ("parallel BVE/Bridge/test/render process detected at $stage, refusing: " + ($running -join ', ')) }
    Write-Host "[isolation] no parallel BVE/Bridge/test/render process ($stage)"
}
Assert-NoParallelProcess 'pre-start'

# (c) Reference sufficiency: every canonical reference must exist BEFORE any work; missing => stop.
$refs = @{ 'PluginHostRef' = $PluginHostRef; 'UnembeddedResourcesRef' = $UnembeddedResourcesRef; 'ResourcesDir' = $ResourcesDir; 'DiagnosticsRef' = $DiagnosticsRef; 'Sha256SumFile' = $Sha256SumFile; 'StagingRoot' = $StagingRoot }
foreach ($k in $refs.Keys) {
    if (-not (Test-Path -LiteralPath $refs[$k])) { Fail-Hard ("reference/input insufficient: $k not found => " + $refs[$k] + ' (stop; no partial skip)') }
}
Write-Host '[isolation] all canonical references + F01 inputs present'

# (d) Extension SHA pin: verify the subject under test BEFORE any run; mismatch => hard fail.
if (-not (Test-Path -LiteralPath $ExtensionDll)) { Fail-Hard "ExtensionDll not found: $ExtensionDll" }
$ExtensionDll = (Resolve-Path -LiteralPath $ExtensionDll).Path
$extShaActual = (Get-FileHash -LiteralPath $ExtensionDll -Algorithm SHA256).Hash
if ($extShaActual -ne $ExtensionSha256) { Fail-Hard ("extension SHA pin mismatch: expected $ExtensionSha256 actual $extShaActual") }
Write-Host "[isolation] extension SHA pin verified: $extShaActual"

# (e) N-table 5.8-x86 guard: no neutral scenario may be 5.8-x86 (the production ACTIVE path).
foreach ($c in $script:NeutralCases) {
    if (($c.Spec -eq '58') -and ($c.Bits -eq 32)) { Fail-Hard ('neutral case is 5.8-x86 (production ACTIVE path) — forbidden: ' + $c.Name) }
}
Write-Host '[isolation] N-table 5.8-x86 guard PASS'

# (f) Real-user-area access exclusion: production extension is inert on every neutral host (IL gate
#     + neutral scenarios); the legacy active path uses redirected test/reference copies only.
Write-Host '[isolation] real-user-area access excluded (inert neutral + redirected legacy); snapshot auxiliary'

# ================= Phase 0: build =================
Write-Host '==== Phase 0: build isolated artifacts ===='
$bp = Join-Path $PSScriptRoot 'Build-TestArtifacts.ps1'
$bargs = @{ WorkDir = $WorkDir; PluginHostRef = $PluginHostRef; UnembeddedResourcesRef = $UnembeddedResourcesRef; ResourcesDir = $ResourcesDir; DiagnosticsRef = $DiagnosticsRef; RepoRoot = $RepoRoot; PluginHostExpectedVersion = $PluginHostExpectedVersion; DiagnosticsExpectedVersion = $DiagnosticsExpectedVersion; WorkDirPreCreated = $true }
if ($CscExe) { $bargs['CscExe'] = $CscExe }
& $bp @bargs

$build = Join-Path $WorkDir 'build'
$probe32 = Join-Path $build 'Probe32.exe'
$probe64 = Join-Path $build 'Probe64.exe'
$test58 = Join-Path $build 'BveResourceBridge.Extension.test58.dll'
$ref58 = Join-Path $build 'BveResourceBridge.Extension.ref58.dll'
$dhExe = Join-Path $build 'DisabledHarness.exe'
foreach ($req in @($probe32, $probe64, $test58, $ref58, $dhExe)) {
    if (-not (Test-Path -LiteralPath $req)) { Fail-Hard "build artifact missing: $req" }
}
# build-time SHAs for the redirected copies (used by the Probe 5.8-x86 guard)
$artifacts = Import-Csv (Join-Path $WorkDir 'build-artifacts.csv')
$test58Sha = ($artifacts | Where-Object { $_.File -eq 'BveResourceBridge.Extension.test58.dll' }).Sha256
$ref58Sha = ($artifacts | Where-Object { $_.File -eq 'BveResourceBridge.Extension.ref58.dll' }).Sha256
if (-not $test58Sha -or -not $ref58Sha) { Fail-Hard 'build-artifacts.csv missing test58/ref58 SHA' }

# ---- Extension WORKING COPY (N-series + IL gate use ONLY this copy, never the original) ----
$subjectDir = Join-Path $WorkDir 'subject'
New-Item -ItemType Directory -Path $subjectDir -Force | Out-Null
$subjectCopy = Join-Path $subjectDir 'BveResourceBridge.Extension.dll'
Copy-Item -LiteralPath $ExtensionDll -Destination $subjectCopy -Force
$subjectSha = (Get-FileHash -LiteralPath $subjectCopy -Algorithm SHA256).Hash
if ($subjectSha -ne $ExtensionSha256) { Fail-Hard "working-copy SHA mismatch: $subjectSha" }
Write-Host "[isolation] extension working copy created + SHA verified: $subjectSha"

# ---- F01 PRE-FLIGHT (BEFORE any synthetic process): verify list SHA + 4-entry set + 64-hex +
#      the list's Extension SHA equals -ExtensionSha256 + the 4 actual staging files, then copy
#      them into WorkDir and verify the copy side. ANY mismatch stops here (no partial run). ----
$f01FixedRelPaths = @(
    'extension\BveResourceBridge.Extension.dll',
    'payload\.trex\bridge.conf',
    'payload\.trex\NvRemixBridge.exe',
    'payload\BveResourceBridge.x86.dll'
)
Write-Host '==== F01 pre-flight (list SHA / 4-file set / Extension SHA pin / copy) ===='
$sumSha = (Get-FileHash -LiteralPath $Sha256SumFile -Algorithm SHA256).Hash
if ($sumSha -ne $Sha256SumFileSha256.ToUpperInvariant()) { Fail-Hard "F01 pre-flight: Sha256SumFile SHA mismatch: expected $Sha256SumFileSha256 actual $sumSha" }
# Strictly 4 lines (blank lines are NOT filtered out — a blank line fails the per-line split check).
$sumLines = @(Get-Content -LiteralPath $Sha256SumFile)
if ($sumLines.Count -ne 4) { Fail-Hard ("F01 pre-flight: SHA256SUMS list must have exactly 4 lines; got " + $sumLines.Count) }
$f01ParsedRel = @(); $f01ParsedSha = @{}
foreach ($line in $sumLines) {
    $parts = $line -split '\s+'
    if ($parts.Count -ne 2) { Fail-Hard "F01 pre-flight: SHA256SUMS line must split into exactly 2 elements (sha + rel); got $($parts.Count): '$line'" }
    $sha = $parts[0].ToUpperInvariant(); $rel = $parts[1]
    if ($sha -notmatch '^[0-9A-F]{64}$') { Fail-Hard "F01 pre-flight: SHA not 64-hex for $rel : $sha" }
    $f01ParsedRel += $rel; $f01ParsedSha[$rel] = $sha
}
$f01SetDiff = Compare-Object ($f01FixedRelPaths | Sort-Object) ($f01ParsedRel | Sort-Object)
if ($null -ne $f01SetDiff) { Fail-Hard ('F01 pre-flight: SHA256SUMS relative-name set != fixed 4 paths: ' + ((@($f01SetDiff) | ForEach-Object { $_.InputObject }) -join ', ')) }
# The list's Extension SHA must equal the pinned subject SHA (-ExtensionSha256).
$extRel = 'extension\BveResourceBridge.Extension.dll'
if ($f01ParsedSha[$extRel] -ne $ExtensionSha256) { Fail-Hard ("F01 pre-flight: list Extension SHA ($($f01ParsedSha[$extRel])) != -ExtensionSha256 ($ExtensionSha256)") }
$StagingRootFull = (Resolve-Path -LiteralPath $StagingRoot).Path
foreach ($rel in $f01FixedRelPaths) {
    $p = Join-Path $StagingRootFull $rel
    if (-not (Test-Path -LiteralPath $p)) { Fail-Hard "F01 pre-flight: staging file missing: $rel" }
    $act = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
    if ($act -ne $f01ParsedSha[$rel]) { Fail-Hard "F01 pre-flight: staging SHA mismatch: $rel expected $($f01ParsedSha[$rel]) actual $act" }
}
$f01Dst = Join-Path $WorkDir 'f01-staging-copy'
if (Test-Path -LiteralPath $f01Dst) { Fail-Hard "F01 pre-flight: copy destination already exists (refusing): $f01Dst" }
New-Item -ItemType Directory -Path $f01Dst -Force | Out-Null
foreach ($rel in $f01FixedRelPaths) {
    $src = Join-Path $StagingRootFull $rel
    $dst = Join-Path $f01Dst $rel
    $dstDir = Split-Path -Parent $dst
    if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
    Copy-Item -LiteralPath $src -Destination $dst -Force
    $dstSha = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
    if ($dstSha -ne $f01ParsedSha[$rel]) { Fail-Hard "F01 pre-flight: copy SHA mismatch: $rel expected $($f01ParsedSha[$rel]) actual $dstSha" }
}
Write-Host '[F01 pre-flight] list SHA + 4-entry set + 64-hex + Extension SHA pin + 4 staging files + copies all verified'

# ================= Phase 1: IL gate (fail-fast, on the working copy) =================
Write-Host '==== Phase 1: IL gate (14 checks, fail-fast) ===='
$ig = Join-Path $PSScriptRoot 'Invoke-IlGate.ps1'
$igArgs = @{ ExtensionDll = $subjectCopy; WorkDir = $WorkDir }
if ($IldasmExe) { $igArgs['IldasmExe'] = $IldasmExe }
& $ig @igArgs

# ================= Phase 2: real-dir snapshot (auxiliary) =================
Write-Host '==== Phase 2: real-dir snapshot (auxiliary, read-only) ===='
$realDir = Join-Path $env:LOCALAPPDATA 'BveResourceBridge'
function Get-RealDirState {
    # Returns a SINGLE object { Exists, Files } so a pipeline can NEVER expand it to $null.
    # Files is always an array; each entry carries relative name, SHA256 and length. This
    # distinguishes "directory absent" (Exists=false) from "present but empty" (Exists=true, 0 files).
    if (-not (Test-Path -LiteralPath $realDir)) {
        return [pscustomobject]@{ Exists = $false; Files = @() }
    }
    $files = @(Get-ChildItem -LiteralPath $realDir -Recurse -Force -File | Sort-Object FullName | ForEach-Object {
        [pscustomobject]@{ Rel = $_.FullName.Substring($realDir.Length + 1); Hash = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash; Len = $_.Length }
    })
    return [pscustomobject]@{ Exists = $true; Files = $files }
}
$realBefore = Get-RealDirState
$realBefore | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $WorkDir 'real-before.json') -Encoding UTF8
Write-Host ('[snapshot] real dir exists=' + $realBefore.Exists + ' files (auxiliary): ' + @($realBefore.Files).Count)
function Assert-RealDirUnchanged([string]$scenario) {
    $after = Get-RealDirState
    # Judge existence AND per-file (relative name + SHA + length) content. BOTH directions are
    # compared (absent<->present, empty<->non-empty, any file change); a change is a HARD gate.
    $b = @($realBefore.Files | ForEach-Object { $_.Rel + '|' + $_.Hash + '|' + $_.Len })
    $a = @($after.Files | ForEach-Object { $_.Rel + '|' + $_.Hash + '|' + $_.Len })
    $ok = ($realBefore.Exists -eq $after.Exists) -and ($null -eq (Compare-Object $b $a))
    # Save the AFTER ACTUAL measurement into WorkDir (evidence side only; not carried outside).
    # The BEFORE measurement is saved once at Phase 2 (real-before.json).
    $snapD = Join-Path $WorkDir 'real-snapshots'; New-Item -ItemType Directory -Path $snapD -Force | Out-Null
    ([pscustomobject]@{ Scenario = $scenario; Stage = 'after'; Exists = $after.Exists; Count = $a.Count; Files = $a }) |
        ConvertTo-Json -Depth 4 | Set-Content (Join-Path $snapD ('after-' + $scenario + '.json')) -Encoding UTF8
    if (-not $ok) { Write-Host ('  REAL-DIR CHANGE before-exists=' + $realBefore.Exists + ' after-exists=' + $after.Exists + ' files-before=' + $b.Count + ' files-after=' + $a.Count) }
    Add-Result $scenario 'real-dir-unchanged' $ok ('before-exists=' + $realBefore.Exists + ' after-exists=' + $after.Exists + ' files-before=' + $b.Count + ' files-after=' + $a.Count)
    # A real-user-area change is a HARD gate: stop immediately (not just record).
    if (-not $ok) { Fail-Hard ("real-user-area changed during $scenario — stopping (snapshot diff is a hard gate)") }
}

# ================= probe helpers =================
function Invoke-Probe([string]$scenario, [int]$bits, [string]$ext, [string]$spec, [string]$extKind, [string]$expectedSha) {
    $outD = Join-Path $WorkDir ('probe-out\' + $scenario); New-Item -ItemType Directory -Path $outD -Force | Out-Null
    $lapp = Join-Path $WorkDir ('lapp\' + $scenario); New-Item -ItemType Directory -Path $lapp -Force | Out-Null
    $tempD = Join-Path $WorkDir ('temp\' + $scenario); New-Item -ItemType Directory -Path $tempD -Force | Out-Null
    $cwdD = Join-Path $WorkDir ('cwd\' + $scenario); New-Item -ItemType Directory -Path $cwdD -Force | Out-Null
    $exe = if ($bits -eq 64) { $probe64 } else { $probe32 }
    $stdout = Join-Path $outD 'stdout.txt'
    # Run the probe DIRECTLY (not via cmd /c) so the runner HOLDS the actual process: real PID,
    # real exit code, a bounded wait, and a residual check. Only the process we hold is operated on.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.Arguments = ('{0} "{1}" "{2}" "{3}" "{4}" "{5}"' -f $spec, $ext, $lapp, $outD, $extKind, $expectedSha)
    $psi.UseShellExecute = $false
    $psi.WorkingDirectory = $cwdD
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.EnvironmentVariables['TEMP'] = $tempD
    $psi.EnvironmentVariables['TMP'] = $tempD
    $p = [System.Diagnostics.Process]::Start($psi)
    $childPid = $p.Id
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    $timeoutMs = 120000
    $finished = $p.WaitForExit($timeoutMs)
    # Per-child evidence saved into the work dir: stdout / stderr / exit / pid / termination state.
    $evD = Join-Path $outD 'child-evidence'; New-Item -ItemType Directory -Path $evD -Force | Out-Null
    if (-not $finished) {
        # Timeout: attempt to kill ONLY the held process; confirm termination before claiming killed.
        $killErr = $null
        try { $p.Kill() } catch { $killErr = $_.Exception.Message }
        $killConfirmed = $false
        try { $p.WaitForExit(5000) | Out-Null; $killConfirmed = $p.HasExited } catch { $killConfirmed = $p.HasExited }
        # Only read the redirected streams if the async read already COMPLETED; do NOT block on an
        # incomplete ReadToEndAsync().Result during a timeout.
        $outText = if ($outTask.IsCompleted) { try { $outTask.Result } catch { '' } } else { '' }
        $errText = if ($errTask.IsCompleted) { try { $errTask.Result } catch { '' } } else { '' }
        ($outText + "`n[stderr]`n" + $errText) | Set-Content -LiteralPath (Join-Path $evD 'stdout.txt') -Encoding UTF8
        ([pscustomobject]@{ Scenario=$scenario; Kind='probe'; Exit=$null; Pid=$childPid; TimedOut=$true; KillConfirmed=$killConfirmed; KillError=$killErr }) |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $evD 'termination.json') -Encoding UTF8
        [void]$procExits.Add([pscustomobject]@{ Scenario=$scenario; Kind='probe'; Exit=-1; Pid=$childPid; TimedOut=$true })
        if ($killConfirmed) { Fail-Hard "probe TIMED OUT after ${timeoutMs}ms (killed held pid=$childPid): $scenario" }
        else { Fail-Hard "probe TIMED OUT after ${timeoutMs}ms and termination COULD NOT BE CONFIRMED for held pid=$childPid (NOT claiming killed): $scenario" }
    }
    $exit = $p.ExitCode
    $terminated = $p.HasExited
    # Bounded wait for the redirected-stream reads (do not block indefinitely on normal exit either).
    try { [void]$outTask.Wait(5000) } catch {}; try { [void]$errTask.Wait(5000) } catch {}
    $outText = if ($outTask.IsCompleted) { try { $outTask.Result } catch { '' } } else { '' }
    $errText = if ($errTask.IsCompleted) { try { $errTask.Result } catch { '' } } else { '' }
    ($outText + "`n[stderr]`n" + $errText) | Set-Content -LiteralPath (Join-Path $evD 'stdout.txt') -Encoding UTF8
    ([pscustomobject]@{ Scenario=$scenario; Kind='probe'; Exit=$exit; Pid=$childPid; TimedOut=$false; Terminated=$terminated }) |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $evD 'termination.json') -Encoding UTF8
    [void]$procExits.Add([pscustomobject]@{ Scenario=$scenario; Kind='probe'; Exit=$exit; Pid=$childPid; TimedOut=$false })
    if (-not $terminated) { Fail-Hard "probe process did not exit after WaitForExit: pid=$childPid scenario=$scenario" }
    # Non-zero exit / guard failure: do NOT proceed to the next scenario — throw.
    if ($exit -ne 0) { Fail-Hard "probe exited non-zero (exit=$exit pid=$childPid) scenario=$scenario — stopping" }
    $lines = @(Get-Content -LiteralPath (Join-Path $evD 'stdout.txt') -ErrorAction SilentlyContinue)
    return @{ Lines = $lines; OutDir = $outD; Lapp = $lapp; Exit = $exit; Pid = $childPid }
}
# Unique match: a required output key must appear EXACTLY ONCE (duplicates/missing are failures).
function Find-UniqueLine($lines, [string]$key) {
    $hits = @($lines | Where-Object { ($_ -like ($key + '=*')) -or ($_ -like ($key + ' *')) })
    if ($hits.Count -eq 0) { return '<missing:' + $key + '>' }
    if ($hits.Count -gt 1) { return '<duplicate:' + $key + ' x' + $hits.Count + '>' }
    return $hits[0]
}

# ================= Phase 3: neutral scenarios (production working copy) =================
Write-Host '==== Phase 3: neutral scenarios (pinned production working copy) ===='
foreach ($c in $script:NeutralCases) {
    $r = Invoke-Probe $c.Name $c.Bits $subjectCopy $c.Spec 'production' $ExtensionSha256
    $ctorLine = Find-UniqueLine $r.Lines 'ctor'
    Add-Result $c.Name 'ctor-no-throw' ($ctorLine -eq 'ctor=ok') $ctorLine
    $peLine = Find-UniqueLine $r.Lines 'ext-pe'
    $managed = ($peLine -match 'managed=yes')
    $anycpu = ($peLine -match 'ILOONLY=True') -and ($peLine -match '32BITREQUIRED=False')
    Add-Result $c.Name 'ext-anycpu-ilonly' ($managed -and $anycpu) ($peLine + ' [managed-required=' + $managed + ']')
    $cpLine = Find-UniqueLine $r.Lines 'description-cp'
    $expectedCp = if ($c.Desc -eq 'bve6') { $script:ExpectedBve6Codepoints } else { $script:ExpectedBaseCodepoints }
    $cpVal = ($cpLine -replace '^description-cp=', '')
    Add-Result $c.Name 'description' ($cpVal -eq $expectedCp) ($c.Desc + ' description match')
    $mc = Find-UniqueLine $r.Lines 'module-check'
    Add-Result $c.Name 'no-native-modules' ($mc -eq 'module-check d3d9=False client=False') $mc
    $envBefore = Find-UniqueLine $r.Lines 'env-before'
    $envAfter = Find-UniqueLine $r.Lines 'env-after'
    $envOk = ($envBefore -notmatch '^<(missing|duplicate):') -and ($envAfter -notmatch '^<(missing|duplicate):') -and
             ((($envBefore -replace '^env-before ','')) -eq (($envAfter -replace '^env-after ','')))
    Add-Result $c.Name 'no-env-change' $envOk ($envAfter)
    $tick = Find-UniqueLine $r.Lines 'tick'
    $disp = Find-UniqueLine $r.Lines 'dispose'
    Add-Result $c.Name 'tick-dispose-ok' (($tick -eq 'tick=ok') -and ($disp -eq 'dispose=ok')) ($tick + ' / ' + $disp)
    Assert-RealDirUnchanged $c.Name
}

# ================= Phase 4: legacy 5.8 x86 (test58 vs self-authored ref58) =================
Write-Host '==== Phase 4: legacy 5.8 x86 (test58 vs self-authored ref58) ===='
$today = Get-Date -Format 'yyyyMMdd'
$test58Name = 'BveResourceBridge.Extension.test58.dll'
$ref58Name = 'BveResourceBridge.Extension.ref58.dll'

function Invoke-Legacy([string]$scenario, [string]$ext, [string]$extName, [string]$extKind, [string]$sha, [bool]$withConfig) {
    # Seed the explicit-enable config BEFORE the probe runs (the extension reads it at ctor time).
    # PackageDir must EXIST (absolute) + carry a PairId so config parsing SUCCEEDS, then the
    # target-EXE guard fails (probe is not BveTs.exe) => FailedWrongExe, before any native load.
    if ($withConfig) {
        $lappBrr = Join-Path (Join-Path $WorkDir ('lapp\' + $scenario)) 'BveResourceBridge'
        $pkg = Join-Path $lappBrr 'pkg'
        New-Item -ItemType Directory -Path $pkg -Force | Out-Null
        $cfg = Join-Path $lappBrr 'config.txt'
        "PackageDir=$pkg`r`nPairId=00000000-0000-0000-0000-000000000000" | Set-Content -LiteralPath $cfg -Encoding UTF8
    }
    return Invoke-Probe $scenario 32 $ext '58' $extKind $sha
}
function Get-LegacyLog([string]$scenario) {
    return Join-Path $WorkDir ('lapp\' + $scenario + '\BveResourceBridge\logs\extension-' + $today + '.log')
}
function Add-LegacyChecks([string]$scenario, $r, [bool]$withConfig) {
    $ctorLine = Find-UniqueLine $r.Lines 'ctor'
    Add-Result $scenario 'ctor-no-throw' ($ctorLine -eq 'ctor=ok') $ctorLine
    $dLine = Find-UniqueLine $r.Lines 'description-cp'; $dVal = ($dLine -replace '^description-cp=', '')
    Add-Result $scenario 'description-base-58' ($dVal -eq $script:ExpectedBaseCodepoints) 'base description on 5.8'
    $logPath = Get-LegacyLog $scenario; $logExists = Test-Path -LiteralPath $logPath
    Add-Result $scenario 'legacy-log-written' $logExists $logPath
    $content = if ($logExists) { Get-Content -LiteralPath $logPath -Raw } else { '' }
    $ctorStartOk = $content.Contains('ctor start bveEx=2.0.50204.1')
    Add-Result $scenario 'log-ctor-start' $ctorStartOk 'ctor start bveEx=2.0.50204.1'
    if ($withConfig) {
        Add-Result $scenario 'log-config-read' ($content.Contains($script:Legacy58LogMarkers.ConfigRead)) 'config parse marker'
        Add-Result $scenario 'log-status-wrongexe' ($content.Contains($script:Legacy58LogMarkers.StatusWrongExe)) 'FailedWrongExe status'
    } else {
        Add-Result $scenario 'log-status-disabled' ($content.Contains($script:Legacy58LogMarkers.StatusDisabled)) 'DisabledNoConfig status'
    }
    $mc = Find-UniqueLine $r.Lines 'module-check'
    Add-Result $scenario 'no-native-modules' ($mc -eq 'module-check d3d9=False client=False') $mc
    Assert-RealDirUnchanged $scenario
}

$r1 = Invoke-Legacy 'L01-new-noconfig' $test58 $test58Name 'test58' $test58Sha $false; Add-LegacyChecks 'L01-new-noconfig' $r1 $false
$r2 = Invoke-Legacy 'L02-ref-noconfig' $ref58 $ref58Name 'ref58' $ref58Sha $false;       Add-LegacyChecks 'L02-ref-noconfig' $r2 $false
$r3 = Invoke-Legacy 'L03-new-withconfig' $test58 $test58Name 'test58' $test58Sha $true;  Add-LegacyChecks 'L03-new-withconfig' $r3 $true
$r4 = Invoke-Legacy 'L04-ref-withconfig' $ref58 $ref58Name 'ref58' $ref58Sha $true;      Add-LegacyChecks 'L04-ref-withconfig' $r4 $true

# L05/L06 — normalized ORDER-INCLUSIVE FULL-LINE comparison (no partial markers).
# Normalization (per the verified design): strip the "[yyyy-MM-dd HH:mm:ss.fff] " timestamp,
# replace the extension file name with <EXT>, replace the dummy-root prefix with <LAPP>.
function Get-NormLog([string]$scenario, [string]$extName) {
    $logPath = Get-LegacyLog $scenario
    if (-not (Test-Path -LiteralPath $logPath)) { return $null }
    $lappPrefix = Join-Path $WorkDir ('lapp\' + $scenario)
    @(Get-Content -LiteralPath $logPath | ForEach-Object {
        $l = $_ -replace '^\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}\] ', ''
        $l = $l.Replace($extName, '<EXT>')
        $l = $l.Replace($lappPrefix, '<LAPP>')
        $l
    })
}
function Compare-NormLogsOrdered($a, $b) {
    # Fail-closed: a null/missing log, or an EMPTY log on either side, is NOT a valid "identical"
    # (this prevents an enumeration failure from degenerating into both-empty == pass). Enumeration
    # exceptions are not caught here, so they propagate and stop the run non-zero.
    if ($null -eq $a -or $null -eq $b) { return $false }
    $aa = @($a); $bb = @($b)
    if ($aa.Count -eq 0 -or $bb.Count -eq 0) { return $false }
    if ($aa.Count -ne $bb.Count) { return $false }
    for ($i = 0; $i -lt $aa.Count; $i++) { if ($aa[$i] -cne $bb[$i]) { return $false } }
    return $true
}
$n1 = Get-NormLog 'L01-new-noconfig' $test58Name; $n2 = Get-NormLog 'L02-ref-noconfig' $ref58Name
Add-Result 'L05-logs-noconfig' 'logs-identical' (Compare-NormLogsOrdered $n1 $n2) ('ordered full-line compare, lines=' + @($n1).Count + '/' + @($n2).Count)
$n3 = Get-NormLog 'L03-new-withconfig' $test58Name; $n4 = Get-NormLog 'L04-ref-withconfig' $ref58Name
Add-Result 'L06-logs-withconfig' 'logs-identical' (Compare-NormLogsOrdered $n3 $n4) ('ordered full-line compare, lines=' + @($n3).Count + '/' + @($n4).Count)

# ================= Phase 5: X01 disabled harness (single execution) =================
Write-Host '==== Phase 5: X01 disabled harness (single execution) ===='
$dhWork = Join-Path $WorkDir 'disabled\X01'
New-Item -ItemType Directory -Path $dhWork -Force | Out-Null
$dhTemp = Join-Path $WorkDir 'temp\X01'
New-Item -ItemType Directory -Path $dhTemp -Force | Out-Null
$cfg = Join-Path $dhWork 'config.txt'      # intentionally absent
$log = Join-Path $dhWork 'logs'
$stdout = Join-Path $dhWork 'stdout.txt'
$dhCwd = Join-Path $WorkDir 'cwd\X01'
New-Item -ItemType Directory -Path $dhCwd -Force | Out-Null
# Run the harness DIRECTLY (not via cmd /c) so the runner holds the actual process: real PID,
# real exit code, bounded wait, residual check. Only the held process is operated on.
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $dhExe
$psi.Arguments = ('"{0}" "{1}"' -f $cfg, $log)
$psi.UseShellExecute = $false
$psi.WorkingDirectory = $dhCwd
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.EnvironmentVariables['TEMP'] = $dhTemp
$psi.EnvironmentVariables['TMP'] = $dhTemp
$dp = [System.Diagnostics.Process]::Start($psi)
$dhPid = $dp.Id
$dOutTask = $dp.StandardOutput.ReadToEndAsync()
$dErrTask = $dp.StandardError.ReadToEndAsync()
$dhTimeoutMs = 120000
$dhFinished = $dp.WaitForExit($dhTimeoutMs)
# Per-child evidence saved into the work dir: stdout / stderr / exit / pid / termination state.
$dhEvD = Join-Path $dhWork 'child-evidence'; New-Item -ItemType Directory -Path $dhEvD -Force | Out-Null
if (-not $dhFinished) {
    $killErr = $null
    try { $dp.Kill() } catch { $killErr = $_.Exception.Message }
    $killConfirmed = $false
    try { $dp.WaitForExit(5000) | Out-Null; $killConfirmed = $dp.HasExited } catch { $killConfirmed = $dp.HasExited }
    # Only read if the async read already COMPLETED; do NOT block on an incomplete result during timeout.
    $dOut = if ($dOutTask.IsCompleted) { try { $dOutTask.Result } catch { '' } } else { '' }
    $dErr = if ($dErrTask.IsCompleted) { try { $dErrTask.Result } catch { '' } } else { '' }
    ($dOut + "`n[stderr]`n" + $dErr) | Set-Content -LiteralPath (Join-Path $dhEvD 'stdout.txt') -Encoding UTF8
    ([pscustomobject]@{ Scenario='X01-disabled'; Kind='disabled'; Exit=$null; Pid=$dhPid; TimedOut=$true; KillConfirmed=$killConfirmed; KillError=$killErr }) |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dhEvD 'termination.json') -Encoding UTF8
    [void]$procExits.Add([pscustomobject]@{ Scenario='X01-disabled'; Kind='disabled'; Exit=-1; Pid=$dhPid; TimedOut=$true })
    if ($killConfirmed) { Fail-Hard "DisabledHarness TIMED OUT after ${dhTimeoutMs}ms (killed held pid=$dhPid)" }
    else { Fail-Hard "DisabledHarness TIMED OUT after ${dhTimeoutMs}ms and termination COULD NOT BE CONFIRMED for held pid=$dhPid (NOT claiming killed)" }
}
$dhExit = $dp.ExitCode
$dhTerminated = $dp.HasExited
# Bounded wait for the redirected-stream reads (do not block indefinitely on normal exit either).
try { [void]$dOutTask.Wait(5000) } catch {}; try { [void]$dErrTask.Wait(5000) } catch {}
$dhOutText = if ($dOutTask.IsCompleted) { try { $dOutTask.Result } catch { '' } } else { '' }
$dhErrText = if ($dErrTask.IsCompleted) { try { $dErrTask.Result } catch { '' } } else { '' }
($dhOutText + "`n[stderr]`n" + $dhErrText) | Set-Content -LiteralPath (Join-Path $dhEvD 'stdout.txt') -Encoding UTF8
([pscustomobject]@{ Scenario='X01-disabled'; Kind='disabled'; Exit=$dhExit; Pid=$dhPid; TimedOut=$false; Terminated=$dhTerminated }) |
    ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dhEvD 'termination.json') -Encoding UTF8
[void]$procExits.Add([pscustomobject]@{ Scenario='X01-disabled'; Kind='disabled'; Exit=$dhExit; Pid=$dhPid; TimedOut=$false })
if (-not $dhTerminated) { Fail-Hard "DisabledHarness did not exit after WaitForExit: pid=$dhPid" }
$dhLines = @(Get-Content -LiteralPath (Join-Path $dhEvD 'stdout.txt') -ErrorAction SilentlyContinue)
$statusLine = Find-UniqueLine $dhLines 'harness status'
Add-Result 'X01-disabled' 'status-disabled-noconfig' ($statusLine -eq 'harness status=DisabledNoConfig') $statusLine
$nativeLine = Find-UniqueLine $dhLines 'check native-not-loaded'
$resultLine = Find-UniqueLine $dhLines 'RESULT'
$resultPass = ($resultLine -eq 'RESULT PASS') -and ($nativeLine -match 'native-not-loaded True') -and ($dhExit -eq 0)
Add-Result 'X01-disabled' 'result-pass' $resultPass ($resultLine + ' | ' + $nativeLine + ' | exit=' + $dhExit)

# Auxiliary (OUTSIDE the 127 count): real-dir snapshot diff after X01, checked EVEN ON FAILURE
# (Add-Result above does not throw, so this runs regardless of the X01 result-pass outcome).
$afterX01 = Get-RealDirState
$bX = @($realBefore.Files | ForEach-Object { $_.Rel + '|' + $_.Hash + '|' + $_.Len })
$aX = @($afterX01.Files | ForEach-Object { $_.Rel + '|' + $_.Hash + '|' + $_.Len })
$snapD = Join-Path $WorkDir 'real-snapshots'; New-Item -ItemType Directory -Path $snapD -Force | Out-Null
([pscustomobject]@{ Scenario='X01-disabled'; Stage='after'; Exists=$afterX01.Exists; Count=$aX.Count; Files=$aX }) |
    ConvertTo-Json -Depth 4 | Set-Content (Join-Path $snapD 'after-X01-disabled.json') -Encoding UTF8
if (-not (($realBefore.Exists -eq $afterX01.Exists) -and ($null -eq (Compare-Object $bX $aX)))) {
    Fail-Hard "real-user-area changed after X01-disabled (auxiliary, outside count) — stopping"
}
Write-Host '[aux] X01-disabled real-dir unchanged (outside count)'

# Non-zero exit / guard failure: do NOT proceed to Phase 6 — throw.
if ($dhExit -ne 0) { Fail-Hard "DisabledHarness exited non-zero (exit=$dhExit pid=$dhPid) — stopping" }

# ================= Phase 6: F01/F02 public-version replacements =================
# PUBLIC-VERSION replacements (2 items). NOT a re-verification of the old frozen 59-file set or
# any research frozen artifact. Constants here are ONLY the 4 package relative paths; the SHAs
# come from the external -Sha256SumFile (its own SHA verified in the F01 pre-flight).
Write-Host '==== Phase 6: F01/F02 (public-version replacements) ===='

# F01 POST re-verify — after ALL synthetic processes, re-check original-4 (staging) + copy-4
# (WorkDir) + the list, all still matching the pre-flight-recorded SHAs.
$f01Ok = $true; $f01Detail = ''
try {
    $sumSha2 = (Get-FileHash -LiteralPath $Sha256SumFile -Algorithm SHA256).Hash
    if ($sumSha2 -ne $Sha256SumFileSha256.ToUpperInvariant()) { Fail-Hard ("list SHA changed after tests: expected $Sha256SumFileSha256 actual $sumSha2") }
    foreach ($rel in $f01FixedRelPaths) {
        $orig = Join-Path $StagingRootFull $rel
        $copy = Join-Path $f01Dst $rel
        if (-not (Test-Path -LiteralPath $orig)) { Fail-Hard "F01 post: original missing: $rel" }
        if (-not (Test-Path -LiteralPath $copy)) { Fail-Hard "F01 post: copy missing: $rel" }
        $oSha = (Get-FileHash -LiteralPath $orig -Algorithm SHA256).Hash
        $cSha = (Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash
        if ($oSha -ne $f01ParsedSha[$rel]) { Fail-Hard "F01 post: original SHA changed: $rel expected $($f01ParsedSha[$rel]) actual $oSha" }
        if ($cSha -ne $f01ParsedSha[$rel]) { Fail-Hard "F01 post: copy SHA changed: $rel expected $($f01ParsedSha[$rel]) actual $cSha" }
    }
    $f01Detail = 'post-test re-verify: original-4 + copy-4 + list all match pre-flight SHAs'
} catch {
    $f01Ok = $false; $f01Detail = $_.Exception.Message
}
Add-Result 'F01-public-staging-set' 'staging-4file-set-verified' $f01Ok $f01Detail

# F02 — after ALL tests, original + working copy must remain at the pre-fixed SHA.
$origShaAfter = (Get-FileHash -LiteralPath $ExtensionDll -Algorithm SHA256).Hash
$copyShaAfter = (Get-FileHash -LiteralPath $subjectCopy -Algorithm SHA256).Hash
$f02Ok = ($origShaAfter -eq $ExtensionSha256) -and ($copyShaAfter -eq $ExtensionSha256)
Add-Result 'F02-public-extension-unchanged' 'extension-sha-unchanged-after-tests' $f02Ok ("original=$origShaAfter copy=$copyShaAfter expected=$ExtensionSha256")

# ================= Result integrity + summary =================
Write-Host '==== Summary + integrity ===='
Assert-NoParallelProcess 'post-run'

# (i) 18 processes (13 neutral + 4 legacy + 1 disabled): verify the expected Scenario/Kind SET
#     (not just the count), no duplicates, none missing, none extra, all exit 0.
$expectedProcKeys = @(
    'N01-x64-bve60|probe', 'N02-x64-bve61|probe', 'N03-x64-bve70|probe', 'N04-x64-bve57|probe',
    'N05-x64-bve59|probe', 'N06-x86-bve60|probe', 'N07-x64-bve58|probe', 'N08-x64-bve40|probe',
    'N09-x64-noversion|probe', 'N10-x64-nullver|probe', 'N11-x64-appnone|probe', 'N12-x86-nullver|probe',
    'N13-x86-appnone|probe', 'L01-new-noconfig|probe', 'L02-ref-noconfig|probe', 'L03-new-withconfig|probe',
    'L04-ref-withconfig|probe', 'X01-disabled|disabled'
)
$expectedProcSet = @{}
foreach ($k in $expectedProcKeys) { $expectedProcSet[$k] = $true }
$measuredProcKeys = @($procExits | ForEach-Object { $_.Scenario + '|' + $_.Kind })
$procDupes = @($measuredProcKeys | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
$procMissing = @($expectedProcSet.Keys | Where-Object { $measuredProcKeys -notcontains $_ })
$procExtra = @($measuredProcKeys | Where-Object { -not $expectedProcSet.ContainsKey($_) })
$actualProcCount = @($procExits).Count
$badExit = @($procExits | Where-Object { $_.Exit -ne 0 })
$procSetOk = ($procDupes.Count -eq 0) -and ($procMissing.Count -eq 0) -and ($procExtra.Count -eq 0) -and ($actualProcCount -eq 18)
foreach ($d in $procDupes) { Write-Host ('  PROCESS-DUPLICATE ' + $d) }
foreach ($m in $procMissing) { Write-Host ('  PROCESS-MISSING ' + $m) }
foreach ($x in $procExtra) { Write-Host ('  PROCESS-EXTRA ' + $x) }
foreach ($b in $badExit) { Write-Host ('  NONZERO-EXIT ' + $b.Scenario + ' ' + $b.Kind + ' exit=' + $b.Exit) }

# (ii) predefined 127 set vs measured: bidirectional, no duplicates, exact count.
$expectedSet = @{}
foreach ($e in $script:ExpectedChecks) { $expectedSet[$e.S + '|' + $e.C] = $true }
$measuredSet = @{}
$dupes = @()
foreach ($r in $results) {
    $k = $r.Scenario + '|' + $r.Check
    if ($measuredSet.ContainsKey($k)) { $dupes += $k } else { $measuredSet[$k] = $true }
}
$missing = @($expectedSet.Keys | Where-Object { -not $measuredSet.ContainsKey($_) })
$extra = @($measuredSet.Keys | Where-Object { -not $expectedSet.ContainsKey($_) })
$integrityOk = ($dupes.Count -eq 0) -and ($missing.Count -eq 0) -and ($extra.Count -eq 0) -and (@($results).Count -eq 127) -and ($badExit.Count -eq 0) -and $procSetOk
foreach ($d in $dupes) { Write-Host ('  DUPLICATE-ROW ' + $d) }
foreach ($m in $missing) { Write-Host ('  MISSING-ROW ' + $m) }
foreach ($x in $extra) { Write-Host ('  EXTRA-ROW ' + $x) }

$failed = @($results | Where-Object { -not $_.Ok })
Write-Host ''
Write-Host ('==== SUMMARY: ' + @($results).Count + '/127 checks, ' + $failed.Count + ' failed, ' + $actualProcCount + '/18 processes, ' + $badExit.Count + ' nonzero-exit, integrity=' + $integrityOk + ' ====')
foreach ($f in $failed) { Write-Host ('  FAIL ' + $f.Scenario + ' / ' + $f.Check + ' / ' + $f.Detail) }

$results | Export-Csv (Join-Path $WorkDir 'results.csv') -NoTypeInformation -Encoding UTF8
$procExits | Export-Csv (Join-Path $WorkDir 'process-exits.csv') -NoTypeInformation -Encoding UTF8

# Per-item ID correspondence: one row per predefined ExpectedChecks entry (127 rows), each with a
# GENERAL test-spec description only. The public side carries just the result/test spec; the
# mapping to any research-specific history is produced separately on the evidence side (local),
# not embedded in this public table.
function Get-GeneralSpec([string]$scenario, [string]$check) {
    if ($scenario -like 'N*') { return 'neutral host: ' + $check }
    if ($scenario -like 'L0*') { return 'legacy 5.8 x86: ' + $check }
    if ($scenario -like 'X*') { return 'disabled (normally-off): ' + $check }
    if ($scenario -like 'F0*') { return 'public-version integrity: ' + $check }
    return $check
}
$correspondence = @($script:ExpectedChecks | ForEach-Object {
    [pscustomobject]@{ Scenario = $_.S; Check = $_.C; Spec = (Get-GeneralSpec $_.S $_.C) }
})
$correspondence | Export-Csv (Join-Path $WorkDir 'id-correspondence.csv') -NoTypeInformation -Encoding UTF8
Write-Host ('[integrity] id-correspondence.csv rows = ' + @($correspondence).Count + ' (one per ExpectedChecks entry)')

Write-Host ('work dir: ' + $WorkDir)
if ($failed.Count -gt 0 -or -not $integrityOk) { exit 1 } else { exit 0 }