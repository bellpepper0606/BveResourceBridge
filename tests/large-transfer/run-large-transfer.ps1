# run-large-transfer.ps1 -- runner for the surface transfer capacity suite.
#
# Two modes:
#   stock :  .\run-large-transfer.ps1 -Stock
#   bridge:  .\run-large-transfer.ps1 -ClientDll <path\to\d3d9.dll> -ServerExe <path\to\NvRemixBridge.exe>
#              -ExpectClientSha <sha256> -ExpectServerSha <sha256>
# The fixed expected SHAs are REQUIRED in bridge mode (same convention as the
# other suites): without them a stock or wrong-generation client could be
# exercised silently.
#
# Optional: -CompareWith <previous run dir>  per-case verdict diff
# Optional: -Exe <path to large_transfer-x86.exe> (default: next to this script)
# Optional: -RunDir <absolute path>  parent directory for the fresh run folder
# Optional: -TimeoutSeconds <n>      default 600 (the 256 MiB cases are heavy)
# Optional: -Case <name>             run a single case
#
# SAFETY:
#   * Fresh run directory only (refuses to reuse/overwrite an existing one).
#   * Inputs are hash-verified BEFORE any copy; copies and originals are
#     re-hashed after the run and must be unchanged.
#   * Preflight HOLD (exit 3) if another BVE / bridge server / test is running;
#     those processes are left untouched.
#   * On timeout only the test process this runner started is terminated. The
#     staged server is never killed, only waited on for a finite time; a
#     lingering one is reported as a FAILURE (residue).
#   * All output stays inside the fresh run directory. No BVE is launched.
param(
    [switch]$Stock,
    [string]$ClientDll = '',
    [string]$ServerExe = '',
    [string]$ExpectClientSha = '',
    [string]$ExpectServerSha = '',
    [string]$CompareWith = '',
    [string]$Exe = '',
    [string]$RunDir = '',
    [int]$TimeoutSeconds = 600,
    [string]$Case = ''
)
$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitProcess) { throw 'Run from 64-bit PowerShell.' }

function Get-Sha([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }

# ---- mode validation ----------------------------------------------------------
if ($Stock -and ($ClientDll -or $ServerExe -or $ExpectClientSha -or $ExpectServerSha)) {
    throw '-Stock cannot be combined with bridge-pair parameters.'
}
if (-not $Stock) {
    if (-not $ClientDll -or -not $ServerExe) {
        throw 'Bridge mode requires -ClientDll and -ServerExe (or use -Stock).'
    }
    if ($ExpectClientSha -notmatch '^[0-9a-fA-F]{64}$') { throw "-ExpectClientSha is not a 64-hex SHA-256: $ExpectClientSha" }
    if ($ExpectServerSha -notmatch '^[0-9a-fA-F]{64}$') { throw "-ExpectServerSha is not a 64-hex SHA-256: $ExpectServerSha" }
    foreach ($f in @($ClientDll, $ServerExe)) {
        if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw "Missing input binary: $f" }
    }
}

# ---- preflight: refuse to run alongside another BVE / bridge / render test ----
$active = @(Get-CimInstance Win32_Process -ErrorAction Stop |
    Where-Object { $_.Name -match '^(BveTs|BveTs64|NvRemixBridge|render_regression-x86|boundary_probe|d3d9_compat-x86|large_transfer-x86)\.exe$' })
if ($active.Count -gt 0) {
    Write-Host 'HOLD: another BVE/bridge/render/test process is already running -- refusing to run alongside it (test held, nothing touched):'
    $active | ForEach-Object { Write-Host ("    PID={0} {1}" -f $_.ProcessId, $_.Name) }
    exit 3
}

# ---- locate the test exe -------------------------------------------------------
if (-not $Exe) { $Exe = Join-Path $PSScriptRoot 'large_transfer-x86.exe' }
if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) {
    throw "Missing test exe: $Exe (run build-large-transfer.cmd and copy the exe here, or pass -Exe)"
}
$exeHash = Get-Sha $Exe

# ---- fresh run directory ------------------------------------------------------
$runName = 'large-transfer-run-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
if ($RunDir) {
    if (-not [System.IO.Path]::IsPathRooted($RunDir)) { throw "-RunDir must be an absolute path: $RunDir" }
    if (-not (Test-Path -LiteralPath $RunDir -PathType Container)) { throw "-RunDir parent directory does not exist: $RunDir" }
    $run = Join-Path $RunDir $runName
} else {
    $run = Join-Path $PSScriptRoot $runName
}
if (Test-Path -LiteralPath $run) { throw "run directory already exists (refusing to reuse/overwrite; new output only): $run" }
New-Item -ItemType Directory -Path $run | Out-Null

$mode = if ($Stock) { 'stock' } else { 'bridge' }
$lines = @("mode: $mode", "test-exe SHA256: $exeHash")
if ($Case) { $lines += "case filter: $Case" }
if (-not $Stock) {
    $hc = Get-Sha $ClientDll
    $hs = Get-Sha $ServerExe
    if ($hc -ne $ExpectClientSha) { throw "client SHA mismatch (expected $ExpectClientSha): $hc" }
    if ($hs -ne $ExpectServerSha) { throw "server SHA mismatch (expected $ExpectServerSha): $hs" }
    $lines += "client: $ClientDll SHA256: $hc"
    $lines += "server: $ServerExe SHA256: $hs"
}
$lines | Set-Content (Join-Path $run 'inputs.txt') -Encoding UTF8

# ---- stage ---------------------------------------------------------------------
Copy-Item -LiteralPath $Exe -Destination (Join-Path $run 'large_transfer-x86.exe')
$stagedExe = Join-Path $run 'large_transfer-x86.exe'
$serverPath = $null
if (-not $Stock) {
    # The test resolves the bridge client the same way the product does: the
    # client is staged as d3d9.dll next to the exe, the server as .trex\.
    Copy-Item -LiteralPath $ClientDll -Destination (Join-Path $run 'd3d9.dll')
    $trex = Join-Path $run '.trex'; New-Item -ItemType Directory -Path $trex -Force | Out-Null
    Copy-Item -LiteralPath $ServerExe -Destination (Join-Path $trex 'NvRemixBridge.exe')
    $serverPath = Join-Path $trex 'NvRemixBridge.exe'
    if ((Get-Sha (Join-Path $run 'd3d9.dll')) -ne (Get-Sha $ClientDll)) { throw 'client copy hash mismatch after staging' }
    if ((Get-Sha $serverPath) -ne (Get-Sha $ServerExe)) { throw 'server copy hash mismatch after staging' }
}

# ---- run -----------------------------------------------------------------------
$info = New-Object System.Diagnostics.ProcessStartInfo
$info.FileName = $stagedExe
$info.WorkingDirectory = $run
$info.Arguments = if ($Case) { "--case `"$Case`"" } else { '' }
$info.UseShellExecute = $false
$info.RedirectStandardOutput = $true
$info.RedirectStandardError = $true
$info.CreateNoWindow = $true
Write-Host "Starting large-transfer ($mode mode)"
$proc = [Diagnostics.Process]::Start($info)
$out = $proc.StandardOutput.ReadToEndAsync()
$err = $proc.StandardError.ReadToEndAsync()

$serverSeen = $false
if ($serverPath) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds + 15)
    while (-not $proc.HasExited -and (Get-Date) -lt $deadline) {
        $child = Get-Process -Name NvRemixBridge -ErrorAction SilentlyContinue |
            Where-Object { $_.Path -eq $serverPath } | Select-Object -First 1
        if ($child) { $serverSeen = $true; Write-Host "  server seen pid=$($child.Id)"; break }
        Start-Sleep -Milliseconds 200
    }
}

$timedOut = -not $proc.WaitForExit($TimeoutSeconds * 1000)
if ($timedOut -and -not $proc.HasExited) {
    try { $proc.Kill(); $proc.WaitForExit(5000) | Out-Null } catch {}
}
$code = $proc.ExitCode
$proc.Dispose()

if ($serverPath) {
    $child = Get-Process -Name NvRemixBridge -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -eq $serverPath } | Select-Object -First 1
    if ($child) {
        $child.WaitForExit(15000) | Out-Null
        if (-not $child.HasExited) {
            Write-Host '  staged server did NOT exit within the finite wait -- will be reported as residual (NOT touched)'
        }
    }
}

$stdout = if ($out.Wait(3000)) { $out.Result } else { '[stream open]' }
[IO.File]::WriteAllText((Join-Path $run 'stdout.log'), $stdout)

# ---- post-run hash verification ------------------------------------------------
if (-not $Stock) {
    if ((Get-Sha (Join-Path $run 'd3d9.dll')) -ne (Get-Sha $ClientDll)) { throw 'client copy changed during run' }
    if ((Get-Sha $serverPath) -ne (Get-Sha $ServerExe)) { throw 'server copy changed during run' }
    if ((Get-Sha $ClientDll) -ne $ExpectClientSha) { throw "ORIGINAL client changed during run: $ClientDll" }
    if ((Get-Sha $ServerExe) -ne $ExpectServerSha) { throw "ORIGINAL server changed during run: $ServerExe" }
}
if ((Get-Sha $stagedExe) -ne $exeHash) { throw 'test exe copy changed during run' }

# ---- residue (fail-closed enumeration) ------------------------------------------
$residue = @(Get-CimInstance Win32_Process -Filter "Name='NvRemixBridge.exe'" -ErrorAction Stop |
    Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($run, [StringComparison]::OrdinalIgnoreCase) })
$residueInfo = if ($residue) { ($residue | ForEach-Object { "pid=$($_.ProcessId) path=$($_.ExecutablePath)" }) -join '; ' } else { 'none' }
"Residue NvRemixBridge under run dir: $residueInfo" | Set-Content (Join-Path $run 'process-check.txt') -Encoding UTF8

# ---- parse stdout ---------------------------------------------------------------
$loaddllMatch = [regex]::Match($stdout, '(?m)^LOADEDDLL (.+?)\s*$')
$loaded = if ($loaddllMatch.Success) { $loaddllMatch.Groups[1].Value } else { '' }
$caseMatches = [regex]::Matches($stdout, '(?m)^RESULT (\S+) (PASS|FAIL)\s*$')
$cases = @($caseMatches | ForEach-Object {
    [pscustomobject]@{ Case = $_.Groups[1].Value; Verdict = $_.Groups[2].Value }
})
$cases | Export-Csv (Join-Path $run 'results.csv') -NoTypeInformation -Encoding UTF8

# Measurements that are recorded, not judged: address-space usage per checkpoint
# and the ordinary-size throughput line.
[regex]::Matches($stdout, '(?m)^VA (\S+) committed=([0-9.]+)MiB reserved=([0-9.]+)MiB\s*$') |
    ForEach-Object {
        [pscustomobject]@{
            Checkpoint = $_.Groups[1].Value
            CommittedMiB = $_.Groups[2].Value
            ReservedMiB = $_.Groups[3].Value
        }
    } | Export-Csv (Join-Path $run 'va-usage.csv') -NoTypeInformation -Encoding UTF8
$perfMatch = [regex]::Match($stdout, '(?m)^\s*perf: (.+?)\s*$')
$perfText = if ($perfMatch.Success) { $perfMatch.Groups[1].Value } else { 'n/a' }
$perfText | Set-Content (Join-Path $run 'perf.txt') -Encoding UTF8

$allPassMarker = $stdout -match '(?m)^VERDICT ALL-PASS\s*$'

# ---- gates ------------------------------------------------------------------------
$failReasons = @()
if ($timedOut) { $failReasons += 'timeout' }
if ($code -ne 0) { $failReasons += "exit=$code" }
if ($stdout -eq '[stream open]') { $failReasons += 'stdout stream unavailable' }
if (-not $allPassMarker) { $failReasons += 'missing VERDICT ALL-PASS marker' }
if ($cases.Count -eq 0) { $failReasons += 'no RESULT case lines parsed' }
$failedCases = @($cases | Where-Object { $_.Verdict -ne 'PASS' })
if ($failedCases.Count -gt 0) {
    $failReasons += ('failed cases: ' + (($failedCases | ForEach-Object { $_.Case }) -join ','))
}
if (-not $loaded) {
    $failReasons += 'LOADEDDLL line missing from stdout'
} elseif ($Stock) {
    $inWindir = $loaded.StartsWith($env:windir, [StringComparison]::OrdinalIgnoreCase)
    $notRunDir = -not $loaded.StartsWith($run, [StringComparison]::OrdinalIgnoreCase)
    if (-not ($inWindir -and $notRunDir)) {
        $failReasons += "stock gate: loaded d3d9 is not the system one: $loaded"
    }
} else {
    $stagedCopy = Join-Path $run 'd3d9.dll'
    if ($loaded -ne $stagedCopy) {
        $failReasons += "bridge gate: loaded d3d9 ($loaded) is NOT the staged client copy ($stagedCopy)"
    }
}
if ($residue) { $failReasons += "residual NvRemixBridge process(es): $residueInfo" }

$verdict = if ($failReasons.Count -eq 0) { 'PASS' } else { "FAIL ($($failReasons -join '; '))" }
"Verdict: $verdict; Mode=$mode; ServerSeen=$serverSeen; TimedOut=$timedOut; LoadedDll=$loaded" |
    Set-Content (Join-Path $run 'verdict.txt') -Encoding UTF8
Write-Host $stdout
Write-Host "VERDICT: $verdict"

# ---- optional comparison against a previous run ----------------------------------
if ($CompareWith) {
    $prevCsv = Join-Path $CompareWith 'results.csv'
    if (-not (Test-Path -LiteralPath $prevCsv -PathType Leaf)) {
        throw "Missing results.csv in -CompareWith dir: $CompareWith"
    }
    $prev = @(Import-Csv -LiteralPath $prevCsv)
    $names = @(($cases | ForEach-Object { $_.Case }) + ($prev | ForEach-Object { $_.Case }) | Select-Object -Unique)
    $rows = foreach ($n in $names) {
        $thisV = ($cases | Where-Object { $_.Case -eq $n } | Select-Object -First 1).Verdict
        $otherV = ($prev | Where-Object { $_.Case -eq $n } | Select-Object -First 1).Verdict
        [pscustomobject]@{ Case = $n; ThisRun = $thisV; OtherRun = $otherV }
    }
    $rows | Export-Csv (Join-Path $run 'compare.csv') -NoTypeInformation -Encoding UTF8
    $diff = @($rows | Where-Object { $_.ThisRun -ne $_.OtherRun })
    $cmpText = if ($diff.Count -eq 0) { 'identical verdicts' } else {
        ($diff | ForEach-Object { "$($_.Case): this=$($_.ThisRun) other=$($_.OtherRun)" }) -join '; '
    }
    "Comparison vs $CompareWith : $cmpText" | Set-Content (Join-Path $run 'compare.txt') -Encoding UTF8
    Write-Host "COMPARE: diff count $($diff.Count) (see compare.txt)"
}

Write-Host "DONE: $run"
if ($failReasons.Count -gt 0) { exit 2 }
exit 0
