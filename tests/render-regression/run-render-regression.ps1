# run-render-regression.ps1 -- one-command render-regression suite runner.
#
# Creates a FRESH runs\render-regression-<ts>\ directory and runs the full matrix:
#   1. reproducible build (devbuild via build-render-regression.cmd)
#   2. stock captures x2 + stability compare            (gate: exit0 + 52 cases + stable)
#   3. frozen-gen4 pair capture + compare vs stock     (gate: exit0 + 52 + all match)
#   4. frozen-gen3 pair capture + compare vs stock     (NEGATIVE control: compare exit2
#                                                       and the bad set is EXACTLY the six
#                                                       MinIndex>0 UP cases)
#   5. comparator 1-pixel sanity (U0 diff=1 only) + structural negatives
#      (empty / one-side-missing / size-mismatch) -- each must FATAL
#   6. results.csv + summary.txt; exit code reflects the gates.
#
# SAFETY:
#   * The global %LOCALAPPDATA%\BveResourceBridge\config.txt is NEVER read or modified;
#     the client resolves its server relative to its OWN module dir, so no config swap is
#     needed. Real BVE, live config, and the frozen artifacts are never touched.
#   * PREFLIGHT ABORTS (not warn-and-continue) if BveTs / NvRemixBridge / a previous
#     render_regression is already running -- we do not run alongside another BVE/bridge.
#   * Natural exit is the baseline. NO process is ever force-killed: an OWN
#     NvRemixBridge server (definite link: its exe path exactly matches this run's
#     dedicated payload server AND its parent is this run's suite exe AND it was
#     created inside this run's time window) is only WAITED for a FINITE time to
#     exit naturally; anything else is left untouched. A residual server is
#     reported as a FAILURE (see Cleanup-OwnServers below).
#
# UTF-8 (BOM). Run:  & run-render-regression.ps1 [-TimeoutSec 240] [-SkipGen3]
param(
    [int]$TimeoutSec = 240,
    [switch]$SkipGen3,
    # Product pair payload directory: the payload\ DIRECTORY of a package as produced by
    # scripts\assemble-package.ps1 (or a release package) - it contains package.txt,
    # BveResourceBridge.x86.dll and .trex\{NvRemixBridge.exe,bridge.conf} DIRECTLY
    # (NOT the package root, which has payload\ / extension\ subfolders). REQUIRED -
    # no built-in default: the runner must never point at a hard-coded machine-specific
    # location.
    [string]$Gen4PayloadDir = '',
    # Optional negative-control payload (pre-MinIndex-fix client generation). When omitted or
    # -SkipGen3 is set, the negative control is skipped.
    [string]$Gen3PayloadDir = '',
    # Optional FIXED expected hashes / PairId. When supplied, the ACTUAL file hash /
    # PairId must match exactly (fixed match) IN ADDITION to the mandatory package.txt
    # manifest cross-check. When omitted, the manifest cross-check is STILL absolute:
    # required keys (PairId, file names, Sha256*) must be present and well-formed, and
    # every file hash must equal its manifest value. Omitting a fixed expectation is
    # never an error; a missing/malformed manifest key IS.
    [string]$Gen4ClientSha = '',
    [string]$Gen4ServerSha = '',
    [string]$Gen3ClientSha = '',
    [string]$Gen3ServerSha = '',
    [string]$Gen4PairId    = '',
    [string]$Gen3PairId    = ''
)
$ErrorActionPreference = 'Stop'

if (-not $Gen4PayloadDir) {
    Write-Host 'ERROR: -Gen4PayloadDir is required.'
    Write-Host 'Usage: .\run-render-regression.ps1 -Gen4PayloadDir <dir-with-package.txt>'
    Write-Host '       [-Gen4ClientSha <sha256> -Gen4ServerSha <sha256> -Gen4PairId <guid>]'
    Write-Host '       [-Gen3PayloadDir <dir> -SkipGen3] [-TimeoutSec 240]'
    Write-Host 'Build a product payload with scripts\build-all.ps1 + scripts\assemble-package.ps1 first.'
    exit 3
}
if (-not $SkipGen3 -and -not $Gen3PayloadDir) {
    Write-Host 'NOTE: -Gen3PayloadDir not supplied; skipping the gen3 negative control.'
    $SkipGen3 = $true
}

$suiteDir = $PSScriptRoot
$root     = Split-Path (Split-Path $suiteDir -Parent) -Parent
$ts       = Get-Date -Format 'yyyyMMdd-HHmmss'
$runDir   = Join-Path $root "runs\render-regression-$ts"
# NEW output only: refuse to reuse/overwrite an existing run directory (a second
# run inside the same second must never clobber the first one).
if (Test-Path -LiteralPath $runDir) {
    Write-Host "ABORT: run directory already exists (refusing to reuse/overwrite; new output only): $runDir"
    exit 3
}
New-Item -ItemType Directory -Path $runDir | Out-Null

# The six MinIndex>0 UP-draw cases the gen3 (queryfix3) client must fail -- exact set.
$gen3ExpectedBad = @('S2a','S2b','U1','U2','U3','U7') | Sort-Object

function Get-Sha([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
function Read-PkgKv([string]$pkgPath) {
    $kv = @{}
    foreach ($l in @(Get-Content -LiteralPath $pkgPath)) {
        $t = $l.Trim(); if (-not $t -or $t.StartsWith('#')) { continue }
        $i = $t.IndexOf('='); if ($i -gt 0) {
            $key = $t.Substring(0,$i).Trim()
            # STRICT key form: a bare identifier only. Prose lines (e.g. a description
            # body line starting with "PairId=<guid>. The enable config ...") must NOT
            # be ingested as keys -- such lines have spaces/punctuation in the key part
            # and are rejected here instead of overwriting real keys.
            if ($key -notmatch '^[A-Za-z][A-Za-z0-9]*$') {
                throw "malformed manifest line (not a bare key=value header line): $t"
            }
            if ($kv.ContainsKey($key)) {
                throw "duplicate manifest key '$key' in $pkgPath (ambiguous; refusing to guess)"
            }
            $kv[$key] = $t.Substring($i+1).Trim()
        }
    }
    return $kv
}
function Assert-PkgKvShape([string]$name, $kv) {
    foreach ($req in @('PairId','ClientFile','ServerFile','ConfFile','Sha256Client','Sha256Server','Sha256Conf')) {
        if (-not $kv.ContainsKey($req) -or [string]::IsNullOrWhiteSpace($kv[$req])) {
            throw "$name manifest key missing/empty: $req (manifest cross-check is mandatory; a missing key is a FAILURE)"
        }
    }
    if ($kv['PairId'] -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
        throw "$name manifest PairId is not a GUID: $($kv['PairId'])"
    }
    foreach ($k in @('Sha256Client','Sha256Server','Sha256Conf')) {
        if ($kv[$k] -notmatch '^[0-9a-fA-F]{64}$') { throw "$name manifest $k is not a 64-hex SHA-256: $($kv[$k])" }
    }
    # The three payload-relative names are STRICTLY FIXED (checked BEFORE any Join-Path /
    # copy): the runtime manifest must name exactly these, so an arbitrary manifest name can
    # never be silently aliased by the fixed-name copy step. Comparison is case-insensitive
    # per Windows path convention, but the name itself must match exactly.
    $fixedRel = [ordered]@{
        ClientFile = 'BveResourceBridge.x86.dll'
        ServerFile = '.trex\NvRemixBridge.exe'
        ConfFile   = '.trex\bridge.conf'
    }
    foreach ($k in $fixedRel.Keys) {
        if ($kv[$k].Trim() -ine $fixedRel[$k]) {
            throw "$name manifest $k is not the required fixed relative name: expected '$($fixedRel[$k])' got '$($kv[$k])' (the 3 relative names are strictly fixed; arbitrary names are refused)"
        }
    }
}

$csv = New-Object System.Collections.ArrayList
function Add-Row($kind, $label, $detail) { [void]$csv.Add([pscustomobject]@{ kind=$kind; label=$label; detail=$detail }) }
$gates = [ordered]@{}

Write-Host "=== render-regression runner ==="
Write-Host "run dir: $runDir"

# ---------------------------------------------------------------- preflight (ABORT on active BVE/bridge)
Write-Host "`n--- preflight ---"
# Enumeration failure is NOT ignored (-ErrorAction Stop): a preflight that cannot enumerate
# must fail loudly rather than silently proceed as if no conflicting process existed.
$active = @(Get-CimInstance Win32_Process -ErrorAction Stop |
    Where-Object { $_.Name -match '^(BveTs|BveTs64|NvRemixBridge|render_regression-x86|render_regression|boundary_probe)\.exe$' })
if ($active.Count -gt 0) {
    Write-Host "ABORT: another BVE/bridge/test process is already running -- refusing to run alongside it:"
    $active | ForEach-Object { Write-Host ("    PID={0} {1}" -f $_.ProcessId, $_.Name) }
    Write-Host "No process was touched. Stop the other workload (or wait for it to exit) and re-run."
    exit 3
}
Write-Host "preflight: no BveTs / NvRemixBridge / render_regression running."

# verify a payload against its OWN manifest AND (when supplied) against the expected
# frozen hash (fixed match), and confirm the manifest PairId.
# REQUIRED manifest keys and their value shapes are enforced: a missing/empty key or a
# malformed value is a FAILURE, never a silent skip. The manifest cross-check is absolute
# even when no fixed expectation is supplied.
function Verify-Payload([string]$payload, [string]$name, [string]$clientShaExpect, [string]$serverShaExpect, [string]$pairIdExpect) {
    $pkg = Join-Path $payload 'package.txt'
    if (-not (Test-Path -LiteralPath $pkg -PathType Leaf)) { throw "$name package.txt missing: $pkg" }
    $kv = Read-PkgKv $pkg
    Assert-PkgKvShape $name $kv
    if ($pairIdExpect) {
        if ($kv['PairId'] -ne $pairIdExpect) { throw "$name PairId MISMATCH: expected $pairIdExpect got $($kv['PairId'])" }
        Write-Host ("  {0} PairId OK (fixed expectation matched: {1})" -f $name, $kv['PairId'])
    } else {
        Write-Host ("  {0} PairId present (no fixed expectation supplied; manifest value accepted as-is): {1}" -f $name, $kv['PairId'])
    }
    $checks = @(
        @{ file=$kv['ClientFile']; expect=$clientShaExpect; manifest=$kv['Sha256Client']; role='client' },
        @{ file=$kv['ServerFile']; expect=$serverShaExpect; manifest=$kv['Sha256Server']; role='server' },
        @{ file=$kv['ConfFile'];   expect=$null;            manifest=$kv['Sha256Conf'];   role='conf' }
    )
    foreach ($c in $checks) {
        $fp = Join-Path $payload $c.file
        if (-not (Test-Path -LiteralPath $fp -PathType Leaf)) { throw "$name payload file missing: $fp" }
        $got = Get-Sha $fp
        # FIXED match against the expected frozen hash (only when a fixed expectation
        # was supplied; conf intentionally has none here, so only the manifest applies).
        if ($c.expect) {
            if ($got -ne $c.expect) { throw "$name FIXED-HASH MISMATCH for $($c.role) ($($c.file)): expected $($c.expect) got $got" }
        }
        # Manifest cross-check is ALWAYS mandatory (manifest value guaranteed non-empty).
        if ($got -ne $c.manifest) { throw "$name manifest MISMATCH for $($c.role) ($($c.file)): manifest $($c.manifest) got $got" }
        Write-Host ("  {0} {1} OK ({2})" -f $name, $c.file, $got.Substring(0,16))
    }
    return $kv
}
Write-Host "payload verification (fixed frozen-hash match + manifest cross-check):"
$gen4Pkg = Verify-Payload $Gen4PayloadDir 'gen4' $Gen4ClientSha $Gen4ServerSha $Gen4PairId
$gates['payload-sha-gen4'] = 'PASS'
$gen3Pkg = $null
if (-not $SkipGen3) {
    # Keep the FIRST-verified gen3 manifest kv so the gen3 pair-bin copies can be bound to
    # its Sha256Client/Server/Conf (not just re-read originals).
    $gen3Pkg = Verify-Payload $Gen3PayloadDir 'gen3' $Gen3ClientSha $Gen3ServerSha $Gen3PairId
    $gates['payload-sha-gen3'] = 'PASS'
}

# ---------------------------------------------------------------- build
Write-Host "`n--- build ---"
$devbuild = Join-Path $runDir 'devbuild'
New-Item -ItemType Directory -Path $devbuild -Force | Out-Null
cmd /c (Join-Path $suiteDir 'build-render-regression.cmd') $devbuild 2>&1 | Tee-Object -FilePath (Join-Path $runDir 'build.log') | Select-Object -Last 3
if ($LASTEXITCODE -ne 0) { Write-Host "BUILD FAILED (exit $LASTEXITCODE)"; $gates['build']='FAIL'; }
else { Write-Host "build OK"; $gates['build']='PASS' }
$stockBin = Join-Path $devbuild 'bin'
$exe      = Join-Path $stockBin 'render_regression-x86.exe'
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { Write-Host "REFUSED: exe not produced"; exit 3 }
Add-Row 'build' 'devbuild' ("exe_sha=" + (Get-Sha $exe))

# ---------------------------------------------------------------- helpers
function Invoke-Capture([string]$binDir, [string]$outDir, [string]$label) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    $logDir = Join-Path $runDir "$label-logs"
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    $env:DXVK_LOG_PATH = $logDir
    $exePath = Join-Path $binDir 'render_regression-x86.exe'
    $procStart = Get-Date
    # Use a raw .NET Process instead of Start-Process: `Start-Process -PassThru` returns a
    # NULL ExitCode unless -Wait is used (and -Wait offers no timeout); raw .NET returns the
    # exit code reliably after WaitForExit(ms) (verified). stdout/stderr are deliberately
    # NOT redirected: the capture's stdout (~7.7 KB) exceeds the pipe buffer and would
    # deadlock a wait-then-read, and the PowerShell event-drain handlers do not reliably
    # share state here. Every gate datum (case count, self-failures, LOADEDDLL, and the S14
    # Reset diagnostics) is read from cases.txt instead; bridge logs go to $logDir via
    # DXVK_LOG_PATH. Independent working directory = the subprocess's own out dir.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exePath
    $psi.Arguments = "capture `"$outDir`""
    $psi.UseShellExecute = $false
    $psi.WorkingDirectory = $outDir
    $psi.CreateNoWindow = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $timedOut = $false
    if (-not $proc.WaitForExit($TimeoutSec * 1000)) {
        $timedOut = $true
        try { $proc.Kill() } catch {}
        Write-Host "  [$label] TIMEOUT after ${TimeoutSec}s -- killed"
    }
    # Bounded wait after the (possible) kill: never block indefinitely. If the suite process
    # is still alive afterwards it is a residual and the caller MUST NOT start the next
    # capture (the returned TimedOut/Residual flags drive that).
    $suiteResidual = -not $proc.WaitForExit(5000)
    if ($suiteResidual) {
        Write-Host "  [$label] suite process PID=$($proc.Id) still alive after bounded post-kill wait -- RESIDUAL (not force-killed again)"
    }
    $exitCode = $proc.ExitCode
    Start-Sleep -Seconds 2
    $casesTxt = Join-Path $outDir 'cases.txt'
    $selfFails = 0; $nCases = 0; $loaddll = '(no cases.txt)'
    if (Test-Path -LiteralPath $casesTxt -PathType Leaf) {
        # Use .NET ReadAllLines, NOT Get-Content: these cases.txt files carry high bytes in
        # the trailing note fields, and Get-Content's decoding merges lines and miscounts the
        # CASE entries (measured 50/49 vs the true 52). ReadAllLines (and Select-String) match
        # the C++ compare parser's count exactly. The notes are trailing/cosmetic; the compare
        # only uses the fields before the '|', so the high bytes do not affect results.
        $allLines = [System.IO.File]::ReadAllLines($casesTxt)
        $caseLines = @($allLines | Where-Object { $_.StartsWith('CASE ') })
        $nCases = $caseLines.Count
        $selfFails = @($caseLines | Where-Object { $_ -match '\bself=0\b' }).Count
        $ll = $allLines | Where-Object { $_.StartsWith('LOADEDDLL=') } | Select-Object -First 1
        if ($ll) { $loaddll = $ll.Substring(10) }
    }
    Write-Host "  [$label] exit=$exitCode cases=$nCases selfFail=$selfFails timeout=$timedOut"
    return [pscustomobject]@{ Label=$label; TimedOut=$timedOut; Residual=$suiteResidual; ExitCode=$exitCode; SelfFails=$selfFails; NCases=$nCases;
        Loaddll=$loaddll; ExePid=$proc.Id; ProcStart=$procStart; OutDir=$outDir; DoneLine='(gate data from cases.txt)' }
}

function Invoke-Compare([string]$dirA, [string]$dirB, [string]$label) {
    $exePath = Join-Path $stockBin 'render_regression-x86.exe'
    $outF = Join-Path $runDir "$label.txt"
    $work = Join-Path $runDir "$label-work"
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    # independent working directory for the compare subprocess
    $p = Start-Process -FilePath $exePath -ArgumentList 'compare', $dirA, $dirB -NoNewWindow -PassThru -Wait `
        -WorkingDirectory $work `
        -RedirectStandardOutput $outF -RedirectStandardError (Join-Path $runDir "$label-err.txt")
    $txt = Get-Content $outF -Raw
    $sum = Select-String -Path $outF -Pattern 'COMPARE (PASS|FAIL)|COMPARE FATAL' -ErrorAction SilentlyContinue | Select-Object -Last 1
    $mm = [regex]::Match($txt, 'matched=(\d+)\s+mismatched=(\d+)\s+missing=(\d+)')
    $matched = if ($mm.Success) { [int]$mm.Groups[1].Value } else { -1 }
    $mismatched = if ($mm.Success) { [int]$mm.Groups[2].Value } else { -1 }
    $missing = if ($mm.Success) { [int]$mm.Groups[3].Value } else { -1 }
    $bad = @(Select-String -Path $outF -Pattern '^\s+(\S+)\s+(\S+)\s+diff=' -ErrorAction SilentlyContinue |
        Where-Object { $_.Matches[0].Groups[2].Value -ne 'MATCH' } | ForEach-Object { $_.Matches[0].Groups[1].Value })
    $verdict = if ($sum) { $sum.Line } else { '(no summary)' }
    Write-Host "  [$label] exit=$($p.ExitCode) matched=$matched mismatched=$mismatched missing=$missing bad=[$($bad -join ',')]"
    return [pscustomobject]@{ Label=$label; Exit=$p.ExitCode; Matched=$matched; Mismatched=$mismatched;
        Missing=$missing; BadCases=$bad; Verdict=$verdict; OutF=$outF }
}

# Conservative, definite-link-only server handling. PID-based Stop-Process is ABOLISHED:
# no process is ever killed. For an OWN server (definite link: dedicated exe path AND
# parent is this run's suite exe AND created in-window) we only WAIT A FINITE TIME for the
# Bridge to exit naturally; if it is still running afterwards it is reported as a residual
# FAILURE. Anything without a definite link is left untouched and reported as a FAILURE.
# Returns the count of residual servers found.
function Cleanup-OwnServers([int]$suitePid, [datetime]$runStart, [string]$dedicatedServerPath) {
    # Enumeration failure is NOT ignored (-ErrorAction Stop).
    $servers = @(Get-CimInstance Win32_Process -Filter "Name='NvRemixBridge.exe'" -ErrorAction Stop)
    $dedNorm = $dedicatedServerPath.Trim().TrimEnd('\').ToLowerInvariant()
    $unlinkable = 0
    foreach ($s in $servers) {
        $pathMatch = $false
        if ($s.ExecutablePath) { $pathMatch = ($s.ExecutablePath.Trim().TrimEnd('\').ToLowerInvariant() -eq $dedNorm) }
        $parentMatch = ($s.ParentProcessId -eq $suitePid)
        $inWindow = ($s.CreationDate -ge $runStart.AddSeconds(-10))
        if ($pathMatch -and $parentMatch -and $inWindow) {
            # OWN server (definite link): NO PID kill. Wait a FINITE time for natural exit.
            Write-Host "  cleanup: OWN server PID=$($s.ProcessId) -- waiting finite for natural exit (no PID kill)"
            $proc = Get-Process -Id $s.ProcessId -ErrorAction SilentlyContinue
            $exited = $true   # if the lookup returns nothing the process already exited
            if ($proc) { $exited = $proc.WaitForExit(15000) }
            if ($exited) {
                Write-Host "  cleanup: OWN server PID=$($s.ProcessId) exited naturally."
            } else {
                $unlinkable++
                Write-Host "  cleanup: OWN server PID=$($s.ProcessId) did NOT exit naturally within the finite wait -- residual (NOT touched)"
                Add-Row 'cleanup-fail' "NvRemixBridge:$($s.ProcessId)" "own server did not exit naturally within finite wait (residual, not touched)"
            }
        } else {
            $unlinkable++
            Write-Host "  cleanup: NOT touching NvRemixBridge PID=$($s.ProcessId) -- path=$pathMatch parent=$parentMatch window=$inWindow (no definite link; FAILURE reported)"
            Add-Row 'cleanup-fail' "NvRemixBridge:$($s.ProcessId)" "unlinkable residual (path=$pathMatch parent=$parentMatch window=$inWindow) -- not touched"
        }
    }
    return $unlinkable
}

# ---------------------------------------------------------------- stock x2 + stability
Write-Host "`n--- stock captures (system d3d9) ---"
$m1 = Join-Path $runDir 'stock-m1'; $m2 = Join-Path $runDir 'stock-m2'
$r1 = Invoke-Capture $stockBin $m1 'stock-m1'
# Do NOT start the next capture while the previous one is in a timeout/residual state.
if ($r1.TimedOut -or $r1.Residual) {
    Write-Host "ABORT: stock-m1 timeout/residual (timeout=$($r1.TimedOut) residual=$($r1.Residual)) -- NOT starting stock-m2; run aborted"
    Add-Row 'capture-abort' 'stock-m1' "timeout=$($r1.TimedOut) residual=$($r1.Residual)"
    exit 4
}
$r2 = Invoke-Capture $stockBin $m2 'stock-m2'
if ($r2.TimedOut -or $r2.Residual) {
    Write-Host "ABORT: stock-m2 timeout/residual (timeout=$($r2.TimedOut) residual=$($r2.Residual)) -- NOT proceeding to gen4; run aborted"
    Add-Row 'capture-abort' 'stock-m2' "timeout=$($r2.TimedOut) residual=$($r2.Residual)"
    exit 4
}
Add-Row 'capture' 'stock-m1' ("exit=$($r1.ExitCode) cases=$($r1.NCases) selfFail=$($r1.SelfFails) timeout=$($r1.TimedOut) loaddll=$($r1.Loaddll)")
Add-Row 'capture' 'stock-m2' ("exit=$($r2.ExitCode) cases=$($r2.NCases) selfFail=$($r2.SelfFails) timeout=$($r2.TimedOut) loaddll=$($r2.Loaddll)")
# stock gates: exit 0, 52 cases completed, no timeout, 0 self-failures, AND the loaded d3d9
# is the SYSTEM one. The Windows directory is derived from the environment at runtime
# (never a hard-coded drive); the loaded module must sit in a system DLL folder
# (System32/SysWOW64) under it -- and never under this run's directories. Fail closed
# if SystemRoot is unavailable.
$winRoot = [Environment]::GetEnvironmentVariable('SystemRoot')
if (-not $winRoot) { Write-Host 'ABORT: SystemRoot environment variable not available'; exit 3 }
$winRootNorm = $winRoot.TrimEnd('\')
function Test-StockLoad($r) {
    $ld = $r.Loaddll
    if (-not $ld) { return $false }
    if ($ld -like "*$runDir*") { return $false }
    $norm = $ld.TrimEnd('\')
    if (-not $norm.StartsWith($winRootNorm, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    $rel = $norm.Substring($winRootNorm.Length).TrimStart('\')
    if (-not $rel) { return $false }
    $top = ($rel -split '\\')[0]
    return ($top -eq 'System32' -or $top -eq 'SysWOW64')
}
$stockOk = (-not $r1.TimedOut -and -not $r2.TimedOut -and $r1.ExitCode -eq 0 -and $r2.ExitCode -eq 0 -and
            $r1.NCases -eq 52 -and $r2.NCases -eq 52 -and $r1.SelfFails -eq 0 -and $r2.SelfFails -eq 0 -and
            (Test-StockLoad $r1) -and (Test-StockLoad $r2))
$gates['stock-self'] = $(if ($stockOk) { 'PASS' } else { "FAIL(exit=$($r1.ExitCode)/$($r2.ExitCode) cases=$($r1.NCases)/$($r2.NCases) load=$($r1.Loaddll))" })

$stab = Invoke-Compare $m1 $m2 'cmp-stability'
Add-Row 'compare' 'stock-stability' ("exit=$($stab.Exit) matched=$($stab.Matched) mismatched=$($stab.Mismatched) missing=$($stab.Missing)")
$gates['stock-stability'] = $(if ($stab.Exit -eq 0 -and $stab.Mismatched -eq 0 -and $stab.Missing -eq 0) { 'PASS' } else { 'FAIL' })

# ---------------------------------------------------------------- gen4 pair
Write-Host "`n--- gen4 pair (frozen queryfix4) ---"
function New-PairBin([string]$payload, [string]$pairBin, [string]$clientShaExpect, [string]$serverShaExpect, [string]$label, [string]$manifestClientSha, [string]$manifestServerSha, [string]$manifestConfSha) {
    New-Item -ItemType Directory -Path $pairBin -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $pairBin '.trex') -Force | Out-Null
    Copy-Item $exe (Join-Path $pairBin 'render_regression-x86.exe')
    Copy-Item (Join-Path $payload 'BveResourceBridge.x86.dll') (Join-Path $pairBin 'd3d9.dll')
    Copy-Item (Join-Path $payload '.trex\NvRemixBridge.exe') (Join-Path $pairBin '.trex\')
    Copy-Item (Join-Path $payload '.trex\bridge.conf') (Join-Path $pairBin '.trex\')
    # Post-copy re-verification: the copies MUST equal the manifest-verified payload
    # originals (this keeps the manifest cross-check absolute through the copy step),
    # AND equal the fixed expected hashes whenever those were supplied. An omitted
    # fixed expectation is NOT an error; a copy differing from its source IS.
    $srcC = Get-Sha (Join-Path $payload 'BveResourceBridge.x86.dll')
    $srcS = Get-Sha (Join-Path $payload '.trex\NvRemixBridge.exe')
    $srcF = Get-Sha (Join-Path $payload '.trex\bridge.conf')
    $cSha = Get-Sha (Join-Path $pairBin 'd3d9.dll')
    $sSha = Get-Sha (Join-Path $pairBin '.trex\NvRemixBridge.exe')
    $fSha = Get-Sha (Join-Path $pairBin '.trex\bridge.conf')
    if ($cSha -ne $srcC) { throw "$label client copy differs from payload source: source=$srcC copy=$cSha" }
    if ($sSha -ne $srcS) { throw "$label server copy differs from payload source: source=$srcS copy=$sSha" }
    if ($fSha -ne $srcF) { throw "$label conf copy differs from payload source: source=$srcF copy=$fSha" }
    # Bind the three copies DIRECTLY to the FIRST-verified manifest Sha256Client/Server/Conf
    # (the $gen4Pkg / $gen3Pkg kv saved before any capture), not merely to re-read originals.
    # All three points must match; a mismatch is a FAILURE.
    if ($manifestClientSha -and ($cSha -ne $manifestClientSha)) { throw "$label client copy != first-verified manifest Sha256Client: manifest=$manifestClientSha copy=$cSha" }
    if ($manifestServerSha -and ($sSha -ne $manifestServerSha)) { throw "$label server copy != first-verified manifest Sha256Server: manifest=$manifestServerSha copy=$sSha" }
    if ($manifestConfSha   -and ($fSha -ne $manifestConfSha))   { throw "$label conf copy != first-verified manifest Sha256Conf:   manifest=$manifestConfSha copy=$fSha" }
    if ($clientShaExpect -and ($cSha -ne $clientShaExpect)) { throw "$label client FIXED-HASH mismatch: expected $clientShaExpect got $cSha" }
    if ($serverShaExpect -and ($sSha -ne $serverShaExpect)) { throw "$label server FIXED-HASH mismatch: expected $serverShaExpect got $sSha" }
    $fixedNote = if ($clientShaExpect -and $serverShaExpect) { 'fixed expectations matched' } else { 'fixed expectations not supplied' }
    Write-Host "  $label client=d3d9.dll sha=$($cSha.Substring(0,16)) server sha=$($sSha.Substring(0,16)) conf sha=$($fSha.Substring(0,16)) (copies == payload originals == first-verified manifest; $fixedNote)"
    return $pairBin
}
$g4bin = New-PairBin $Gen4PayloadDir (Join-Path $runDir 'gen4-bin') $Gen4ClientSha $Gen4ServerSha 'gen4' $gen4Pkg.Sha256Client $gen4Pkg.Sha256Server $gen4Pkg.Sha256Conf
$g4out = Join-Path $runDir 'gen4'
$r4 = Invoke-Capture $g4bin $g4out 'gen4'
$unl4 = Cleanup-OwnServers $r4.ExePid $r4.ProcStart (Join-Path $g4bin '.trex\NvRemixBridge.exe')
Add-Row 'capture' 'gen4' ("exit=$($r4.ExitCode) cases=$($r4.NCases) selfFail=$($r4.SelfFails) timeout=$($r4.TimedOut) loaddll=$($r4.Loaddll)")
$g4LoadOk = ($r4.Loaddll -eq (Join-Path $g4bin 'd3d9.dll'))
$gates['gen4-self'] = $(if (-not $r4.TimedOut -and $r4.ExitCode -eq 0 -and $r4.NCases -eq 52 -and $r4.SelfFails -eq 0) { 'PASS' } else { "FAIL(exit=$($r4.ExitCode) cases=$($r4.NCases) self=$($r4.SelfFails))" })
$gates['gen4-loaddll'] = $(if ($g4LoadOk) { 'PASS' } else { "FAIL($($r4.Loaddll))" })
$gates['gen4-cleanup'] = $(if ($unl4 -eq 0) { 'PASS' } else { "FAIL($unl4 unlinkable)" })

$cmpG4 = Invoke-Compare $m1 $g4out 'cmp-stock-vs-gen4'
Add-Row 'compare' 'gen4-vs-stock' ("exit=$($cmpG4.Exit) matched=$($cmpG4.Matched) mismatched=$($cmpG4.Mismatched) missing=$($cmpG4.Missing) bad=$($cmpG4.BadCases -join ',')")
$gates['gen4-match'] = $(if ($cmpG4.Exit -eq 0 -and $cmpG4.Mismatched -eq 0 -and $cmpG4.Missing -eq 0) { 'PASS' } else { 'FAIL' })

# Do NOT start gen3 while gen4 is in a timeout/residual/unlinkable state.
if ($r4.TimedOut -or $r4.Residual -or $unl4 -gt 0) {
    Write-Host "ABORT: gen4 timeout/residual/unlinkable (timeout=$($r4.TimedOut) residual=$($r4.Residual) unlinkable=$unl4) -- NOT starting gen3; run aborted"
    Add-Row 'capture-abort' 'gen4' "timeout=$($r4.TimedOut) residual=$($r4.Residual) unlinkable=$unl4"
    exit 4
}

# ---------------------------------------------------------------- gen3 negative control
if (-not $SkipGen3) {
    Write-Host "`n--- gen3 pair (frozen queryfix3, NEGATIVE control) ---"
    $g3bin = New-PairBin $Gen3PayloadDir (Join-Path $runDir 'gen3-bin') $Gen3ClientSha $Gen3ServerSha 'gen3' $gen3Pkg.Sha256Client $gen3Pkg.Sha256Server $gen3Pkg.Sha256Conf
    $g3out = Join-Path $runDir 'gen3'
    $r3 = Invoke-Capture $g3bin $g3out 'gen3'
    $unl3 = Cleanup-OwnServers $r3.ExePid $r3.ProcStart (Join-Path $g3bin '.trex\NvRemixBridge.exe')
    Add-Row 'capture' 'gen3' ("exit=$($r3.ExitCode) cases=$($r3.NCases) selfFail=$($r3.SelfFails) timeout=$($r3.TimedOut) loaddll=$($r3.Loaddll)")
    $g3LoadOk = ($r3.Loaddll -eq (Join-Path $g3bin 'd3d9.dll'))
    $gates['gen3-loaddll'] = $(if ($g3LoadOk) { 'PASS' } else { "FAIL($($r3.Loaddll))" })
    $gates['gen3-cleanup'] = $(if ($unl3 -eq 0) { 'PASS' } else { "FAIL($unl3 unlinkable)" })
    # capture must complete with all 52 cases and no timeout (its exit may be 1 -- the negative
    # control's self-failures are EXPECTED; the decisive gate is the compare's exact bad set).
    $gates['gen3-capture'] = $(if (-not $r3.TimedOut -and $r3.NCases -eq 52) { 'PASS' } else { "FAIL(cases=$($r3.NCases) timeout=$($r3.TimedOut))" })

    $cmpG3 = Invoke-Compare $m1 $g3out 'cmp-stock-vs-gen3'
    Add-Row 'compare' 'gen3-vs-stock' ("exit=$($cmpG3.Exit) matched=$($cmpG3.Matched) mismatched=$($cmpG3.Mismatched) missing=$($cmpG3.Missing) bad=$($cmpG3.BadCases -join ',')")
    # NEGATIVE control gate: compare exit 2 AND the bad set is EXACTLY the six MinIndex>0 cases.
    $badSorted = @($cmpG3.BadCases | Sort-Object)
    $exact = (($badSorted.Count -eq $gen3ExpectedBad.Count) -and (-not (Compare-Object $badSorted $gen3ExpectedBad)))
    $gates['gen3-negative'] = $(if ($cmpG3.Exit -eq 2 -and $exact) { 'PASS' } else { "FAIL(exit=$($cmpG3.Exit) bad=[$($cmpG3.BadCases -join ',')] expect=[$($gen3ExpectedBad -join ',')])" })
} else {
    Write-Host "`n--- gen3 skipped (-SkipGen3): no gen3 input required ---"
    $gates['gen3-negative'] = 'SKIPPED'
}

# ---------------------------------------------------------------- comparator sanity + negatives
Write-Host "`n--- comparator sanity + structural negatives ---"
# Copy a capture tree EXCEPT one file: the fixture's copied tree must NEVER be
# overwritten afterwards; the excluded file is instead created FRESH, exactly
# once, with its final processed bytes.
function Copy-TreeExcept([string]$src, [string]$dst, [string]$excludeName) {
    New-Item -ItemType Directory -Path $dst | Out-Null
    $srcItems = @(Get-ChildItem -LiteralPath $src -Force)
    foreach ($item in $srcItems) {
        if ($item.Name -eq $excludeName) { continue }
        $target = Join-Path $dst $item.Name
        if ($item.PSIsContainer) {
            Copy-TreeExcept -src $item.FullName -dst $target -excludeName $excludeName
        } else {
            Copy-Item -LiteralPath $item.FullName -Destination $target
        }
    }
    # completeness: the copy must hold every source item except the excluded one
    $srcKept = @($srcItems | Where-Object { $_.Name -ne $excludeName }).Count
    $dstKept = @(Get-ChildItem -LiteralPath $dst -Force).Count
    if ($srcKept -ne $dstKept) { throw "copy of $src incomplete (kept source items=$srcKept, copied items=$dstKept)" }
}
$sanity = Join-Path $runDir 'sanity'
$srcU0 = Join-Path $m1 'U0.rgba'
if (-not (Test-Path -LiteralPath $srcU0 -PathType Leaf)) { throw "sanity source missing: $srcU0" }
# Copy everything EXCEPT U0.rgba, then create U0.rgba FRESH exactly once from the
# processed bytes (the copied tree is never overwritten afterwards).
Copy-TreeExcept -src $m1 -dst $sanity -excludeName 'U0.rgba'
$f = Join-Path $sanity 'U0.rgba'
if (Test-Path -LiteralPath $f) { throw "sanity fixture U0.rgba already exists (refusing to overwrite; new file only): $f" }
$b = [System.IO.File]::ReadAllBytes($srcU0)
if ($b.Length -lt 8) { throw "sanity source U0.rgba too small to hold 2 pixels: $($b.Length) bytes" }
# Pixel 1 (bytes 4..7, BGRA): invert its RGB channels -> a color GUARANTEED to be
# different from the original pixel (255-x can never equal x for any byte value),
# so the compare must report exactly 1 differing pixel for U0, while the other 51
# cases stay untouched and matching. Pure numeric buffer processing; the buffer is
# never viewed as an image.
$b[4] = 0xFF - $b[4]; $b[5] = 0xFF - $b[5]; $b[6] = 0xFF - $b[6]
[System.IO.File]::WriteAllBytes($f, $b)
# Pre-compare numeric self-check: the processed file must differ from the ORIGINAL
# capture in EXACTLY one pixel (RGB channels, 4-byte pixel stride) - never more.
$o = [System.IO.File]::ReadAllBytes($srcU0)
if ($o.Length -ne $b.Length) { throw "sanity U0 length changed unexpectedly" }
$diffPx = 0
for ($i = 0; $i -lt $o.Length; $i += 4) {
    if ($o[$i] -ne $b[$i] -or $o[$i+1] -ne $b[$i+1] -or $o[$i+2] -ne $b[$i+2]) { $diffPx++ }
}
if ($diffPx -ne 1) { throw "sanity U0 modification changed $diffPx pixels (expected exactly 1)" }
$cs = Invoke-Compare $sanity $m2 'cmp-sanity'
Add-Row 'compare' 'sanity-1pixel' ("exit=$($cs.Exit) matched=$($cs.Matched) mismatched=$($cs.Mismatched) bad=$($cs.BadCases -join ',')")
# sanity gate: the ONLY bad case is U0 and its diff is EXACTLY 1 pixel (otherwise a failure
# for some other reason would wrongly pass).
$u0diff = -1
$u0line = Select-String -Path $cs.OutF -Pattern '^\s+U0\s+\S+\s+diff=(\d+)' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($u0line) { $u0diff = [int]$u0line.Matches[0].Groups[1].Value }
$sanityOk = ($cs.Exit -ne 0 -and $cs.BadCases.Count -eq 1 -and $cs.BadCases[0] -eq 'U0' -and $u0diff -eq 1)
$gates['sanity'] = $(if ($sanityOk) { 'PASS' } else { "FAIL(bad=[$($cs.BadCases -join ',')] U0diff=$u0diff)" })

$neg = Join-Path $runDir 'negtests'
New-Item -ItemType Directory -Path (Join-Path $neg 'empty') -Force | Out-Null
[System.IO.File]::WriteAllText((Join-Path $neg 'empty\cases.txt'), "# hdr`nLOADEDDLL=test`nD3DX=loaded`nRTFMT=22`n")
$ce = Invoke-Compare (Join-Path $neg 'empty') $m2 'cmp-neg-empty'
Add-Row 'compare' 'neg-empty' ("exit=$($ce.Exit) verdict=$($ce.Verdict)")
$gates['neg-empty'] = $(if ($ce.Exit -ne 0) { 'PASS' } else { 'FAIL' })

$mb = Join-Path $neg 'missB'
# Copy everything EXCEPT cases.txt, then create cases.txt FRESH exactly once from
# the processed bytes (one CASE line removed) - the copied tree is never
# overwritten afterwards.
Copy-TreeExcept -src $m2 -dst $mb -excludeName 'cases.txt'
$cf = Join-Path $mb 'cases.txt'
if (Test-Path -LiteralPath $cf) { throw "neg-missing fixture cases.txt already exists (refusing to overwrite; new file only): $cf" }
$lines = ([System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes((Join-Path $m2 'cases.txt')))) -split "`n"
$kept = @($lines | Where-Object { -not $_.StartsWith('CASE S14cG ') })
[System.IO.File]::WriteAllBytes($cf, [System.Text.Encoding]::ASCII.GetBytes(($kept -join "`n")))
$cm = Invoke-Compare $m1 $mb 'cmp-neg-missing'
Add-Row 'compare' 'neg-missing' ("exit=$($cm.Exit) verdict=$($cm.Verdict)")
$gates['neg-missing'] = $(if ($cm.Exit -ne 0) { 'PASS' } else { 'FAIL' })

$sa = Join-Path $neg 'sizeA'
# Copy everything EXCEPT U0.rgba, then create the truncated U0.rgba FRESH exactly
# once (the copied tree is never overwritten afterwards).
Copy-TreeExcept -src $m1 -dst $sa -excludeName 'U0.rgba'
$f2 = Join-Path $sa 'U0.rgba'
if (Test-Path -LiteralPath $f2) { throw "neg-size fixture U0.rgba already exists (refusing to overwrite; new file only): $f2" }
$b2 = [System.IO.File]::ReadAllBytes((Join-Path $m1 'U0.rgba'))
if ($b2.Length -le 101) { throw "neg-size source U0.rgba too small to truncate meaningfully: $($b2.Length) bytes" }
[System.IO.File]::WriteAllBytes($f2, $b2[0..($b2.Length-101)])
$csize = Invoke-Compare $sa $m2 'cmp-neg-size'
Add-Row 'compare' 'neg-size' ("exit=$($csize.Exit) verdict=$($csize.Verdict)")
$gates['neg-size'] = $(if ($csize.Exit -ne 0) { 'PASS' } else { 'FAIL' })

# ---------------------------------------------------------------- postflight
Write-Host "`n--- postflight ---"
try {
    # Post-run re-verification of the payload ORIGINALS: the fresh Verify-Payload
    # result (the three SHAs + PairId) must EQUAL the FIRST-verified $gen4Pkg /
    # $gen3Pkg manifest values, so any drift of the payload originals during the
    # run is caught here too (the pair-bin copy checks below are kept).
    $post4 = Verify-Payload $Gen4PayloadDir 'gen4(post)' $Gen4ClientSha $Gen4ServerSha $Gen4PairId
    if ($post4.PairId -ne $gen4Pkg.PairId)             { throw "gen4 payload original PairId drifted post-run: pre=$($gen4Pkg.PairId) post=$($post4.PairId)" }
    if ($post4.Sha256Client -ne $gen4Pkg.Sha256Client) { throw "gen4 payload original client SHA drifted post-run: pre=$($gen4Pkg.Sha256Client) post=$($post4.Sha256Client)" }
    if ($post4.Sha256Server -ne $gen4Pkg.Sha256Server) { throw "gen4 payload original server SHA drifted post-run: pre=$($gen4Pkg.Sha256Server) post=$($post4.Sha256Server)" }
    if ($post4.Sha256Conf -ne $gen4Pkg.Sha256Conf)     { throw "gen4 payload original conf SHA drifted post-run: pre=$($gen4Pkg.Sha256Conf) post=$($post4.Sha256Conf)" }
    if (-not $SkipGen3) {
        $post3 = Verify-Payload $Gen3PayloadDir 'gen3(post)' $Gen3ClientSha $Gen3ServerSha $Gen3PairId
        if ($post3.PairId -ne $gen3Pkg.PairId)             { throw "gen3 payload original PairId drifted post-run: pre=$($gen3Pkg.PairId) post=$($post3.PairId)" }
        if ($post3.Sha256Client -ne $gen3Pkg.Sha256Client) { throw "gen3 payload original client SHA drifted post-run: pre=$($gen3Pkg.Sha256Client) post=$($post3.Sha256Client)" }
        if ($post3.Sha256Server -ne $gen3Pkg.Sha256Server) { throw "gen3 payload original server SHA drifted post-run: pre=$($gen3Pkg.Sha256Server) post=$($post3.Sha256Server)" }
        if ($post3.Sha256Conf -ne $gen3Pkg.Sha256Conf)     { throw "gen3 payload original conf SHA drifted post-run: pre=$($gen3Pkg.Sha256Conf) post=$($post3.Sha256Conf)" }
    }
    # Also re-verify the pair-bin COPIES (not just the payload originals) against the
    # first-verified manifest SHAs, so a copy that drifted during the run is caught.
    $g4c = Get-Sha (Join-Path $runDir 'gen4-bin\d3d9.dll')
    $g4s = Get-Sha (Join-Path $runDir 'gen4-bin\.trex\NvRemixBridge.exe')
    $g4f = Get-Sha (Join-Path $runDir 'gen4-bin\.trex\bridge.conf')
    if ($g4c -ne $gen4Pkg.Sha256Client) { throw "gen4 copy client drifted: manifest=$($gen4Pkg.Sha256Client) copy=$g4c" }
    if ($g4s -ne $gen4Pkg.Sha256Server) { throw "gen4 copy server drifted: manifest=$($gen4Pkg.Sha256Server) copy=$g4s" }
    if ($g4f -ne $gen4Pkg.Sha256Conf)   { throw "gen4 copy conf drifted:   manifest=$($gen4Pkg.Sha256Conf) copy=$g4f" }
    if (-not $SkipGen3) {
        $g3c = Get-Sha (Join-Path $runDir 'gen3-bin\d3d9.dll')
        $g3s = Get-Sha (Join-Path $runDir 'gen3-bin\.trex\NvRemixBridge.exe')
        $g3f = Get-Sha (Join-Path $runDir 'gen3-bin\.trex\bridge.conf')
        if ($g3c -ne $gen3Pkg.Sha256Client) { throw "gen3 copy client drifted: manifest=$($gen3Pkg.Sha256Client) copy=$g3c" }
        if ($g3s -ne $gen3Pkg.Sha256Server) { throw "gen3 copy server drifted: manifest=$($gen3Pkg.Sha256Server) copy=$g3s" }
        if ($g3f -ne $gen3Pkg.Sha256Conf)   { throw "gen3 copy conf drifted:   manifest=$($gen3Pkg.Sha256Conf) copy=$g3f" }
    }
    $gates['payload-sha-post'] = 'PASS'
} catch { Write-Host "POSTFLIGHT SHA FAIL: $_"; $gates['payload-sha-post'] = 'FAIL' }
# Residual enumeration failure is NOT ignored (-ErrorAction Stop): a residual check that
# cannot enumerate must fail loudly rather than silently report "no residual".
$residual = @(Get-CimInstance Win32_Process -Filter "Name='NvRemixBridge.exe'" -ErrorAction Stop)
if ($residual.Count -gt 0) {
    Write-Host "FAIL: residual NvRemixBridge PID $(($residual|ForEach-Object{$_.Id}) -join ',') -- NOT touched (no definite link); reported as failure."
    Add-Row 'cleanup-fail' 'residual' ("PIDs=$(($residual|ForEach-Object{$_.Id}) -join ',') untouched")
    $gates['residual'] = 'FAIL'
} else { Write-Host "no residual NvRemixBridge processes."; $gates['residual'] = 'PASS' }

# ---------------------------------------------------------------- summary + csv
$overall = 'PASS'
foreach ($k in $gates.Keys) { if ($gates[$k] -ne 'PASS' -and $gates[$k] -ne 'SKIPPED') { $overall = 'FAIL'; break } }

$csvPath = Join-Path $runDir 'results.csv'
$csv | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8
$sumPath = Join-Path $runDir 'summary.txt'
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("render-regression runner summary")
[void]$sb.AppendLine("run dir: $runDir")
[void]$sb.AppendLine("timestamp: $ts")
$g4ShaNote = if ($Gen4ClientSha) { " (client fixed-expected $($Gen4ClientSha.Substring(0,16))…)" } else { ' (manifest cross-check only)' }
[void]$sb.AppendLine("product pair payload: $Gen4PayloadDir$g4ShaNote")
if ($SkipGen3) {
    [void]$sb.AppendLine('gen3 negative control: SKIPPED')
} else {
    $g3ShaNote = if ($Gen3ClientSha) { " (client fixed-expected $($Gen3ClientSha.Substring(0,16))…)" } else { ' (manifest cross-check only)' }
    [void]$sb.AppendLine("gen3 control payload: $Gen3PayloadDir$g3ShaNote")
}
[void]$sb.AppendLine("")
[void]$sb.AppendLine("GATES:")
foreach ($k in $gates.Keys) { [void]$sb.AppendLine(("  {0,-22} {1}" -f $k, $gates[$k])) }
[void]$sb.AppendLine("")
[void]$sb.AppendLine("OVERALL: $overall")
[void]$sb.AppendLine("results.csv: $csvPath")
[System.IO.File]::WriteAllText($sumPath, $sb.ToString())
Write-Host "`n=== GATES ==="
foreach ($k in $gates.Keys) { Write-Host ("  {0,-22} {1}" -f $k, $gates[$k]) }
Write-Host "`nOVERALL: $overall"
Write-Host "summary: $sumPath"
Write-Host "csv:     $csvPath"
if ($overall -eq 'PASS') { exit 0 } else { exit 1 }
