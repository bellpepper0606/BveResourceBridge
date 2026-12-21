# run-boundary.ps1 -- transfer-size boundary tests for the DrawIndexedPrimitiveUP
# MinIndex fix (forward (MinIndex+NumVertices)*stride bytes from the array head,
# with overflow / ring-capacity guards rejected BEFORE any queue write).
#
# Runs boundary_probe.exe against a client d3d9.dll + server NvRemixBridge.exe pair
# supplied by the caller (build them from this repository with scripts\build-all.ps1,
# or point at a release package). Fixed-config only: the rejection behaviour exists
# only in the fixed client (stock d3d9 would read out of bounds on the oversized
# cases, so they are not run under system).
#
# SAFETY:
#   * Inputs are verified (existence + MANDATORY fixed SHA-256 match) BEFORE any copy;
#     copies are re-hashed unconditionally before and after the run; the originals
#     are re-hashed after the run and must be unchanged.
#   * All output stays inside a fresh boundary-run-<timestamp>\ directory next to
#     this script. Only the probe process this runner started is terminated on
#     timeout; only NvRemixBridge processes whose exe path is the staged server copy
#     are waited for a FINITE time to exit naturally (they are NEVER killed); a
#     lingering one is reported as a FAILURE. No BVE launch; finite time.
#
# Usage:
#   .\build-boundary.cmd          (builds boundary_probe.exe first)
#   .\run-boundary.ps1 -ClientDll <path\to\d3d9.dll> -ServerExe <path\to\NvRemixBridge.exe>
#                      -ExpectClientSha <sha256> -ExpectServerSha <sha256> [-TimeoutSeconds 120]
param(
    [Parameter(Mandatory = $true)][string]$ClientDll,
    [Parameter(Mandatory = $true)][string]$ServerExe,
    [string]$ExpectClientSha = '',
    [string]$ExpectServerSha = '',
    [int]$TimeoutSeconds = 120
)
$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitProcess) { throw 'Run from 64-bit PowerShell.' }

function Get-Sha([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }

# ---- expected SHAs are REQUIRED (obtained independently from the official build) ----
# An absent fixed expectation is NOT allowed: without it a stock / wrong-generation client
# could be silently exercised. Both client and server expected SHA-256 must be supplied.
if ([string]::IsNullOrWhiteSpace($ExpectClientSha)) { throw '-ExpectClientSha is REQUIRED (the independently-obtained official-build client SHA-256); refusing to run without a fixed expectation.' }
if ([string]::IsNullOrWhiteSpace($ExpectServerSha)) { throw '-ExpectServerSha is REQUIRED (the independently-obtained official-build server SHA-256); refusing to run without a fixed expectation.' }
$ExpectClientSha = $ExpectClientSha.Trim(); $ExpectServerSha = $ExpectServerSha.Trim()
if ($ExpectClientSha -notmatch '^[0-9a-fA-F]{64}$') { throw "-ExpectClientSha is not a 64-hex SHA-256: $ExpectClientSha" }
if ($ExpectServerSha -notmatch '^[0-9a-fA-F]{64}$') { throw "-ExpectServerSha is not a 64-hex SHA-256: $ExpectServerSha" }

# ---- preflight: refuse to run alongside another BVE / bridge / render test ----
# If a conflicting process is already running, HOLD this test (do not run, do not touch the
# other process). Enumeration failure is NOT ignored.
$active = @(Get-CimInstance Win32_Process -ErrorAction Stop |
    Where-Object { $_.Name -match '^(BveTs|BveTs64|NvRemixBridge|render_regression-x86|boundary_probe)\.exe$' })
if ($active.Count -gt 0) {
    Write-Host 'HOLD: another BVE/bridge/render/test process is already running -- refusing to run alongside it (test held, nothing touched):'
    $active | ForEach-Object { Write-Host ("    PID={0} {1}" -f $_.ProcessId, $_.Name) }
    exit 3
}

# ---- verify inputs -----------------------------------------------------------
foreach ($f in @($ClientDll, $ServerExe)) {
    if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw "Missing input binary: $f" }
}
$hc = Get-Sha $ClientDll
$hs = Get-Sha $ServerExe
# Fixed expectation is mandatory, so these are unconditional exact matches.
if ($hc -ne $ExpectClientSha) { throw "client SHA mismatch (expected $ExpectClientSha): $hc" }
if ($hs -ne $ExpectServerSha) { throw "server SHA mismatch (expected $ExpectServerSha): $hs" }

$probeSrc = Join-Path $PSScriptRoot 'boundary_probe.exe'
if (-not (Test-Path -LiteralPath $probeSrc -PathType Leaf)) { throw 'Missing boundary_probe.exe (run build-boundary.cmd first)' }
$probeHash = Get-Sha $probeSrc

$run = Join-Path $PSScriptRoot ('boundary-run-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
# New output only: refuse to reuse or overwrite an existing run directory.
if (Test-Path -LiteralPath $run) { throw "run directory already exists (refusing to reuse/overwrite; new output only): $run" }
New-Item -ItemType Directory -Path $run | Out-Null

@("boundary_probe.exe SHA256: $probeHash",
  "client: $ClientDll SHA256: $hc",
  "server: $ServerExe SHA256: $hs",
  "fixed-expected client: $(if ($ExpectClientSha) { $ExpectClientSha } else { '(none)' })",
  "fixed-expected server: $(if ($ExpectServerSha) { $ExpectServerSha } else { '(none)' })") |
    Set-Content (Join-Path $run 'inputs.txt') -Encoding UTF8

# ---- stage case dir ----------------------------------------------------------
Copy-Item -LiteralPath $probeSrc -Destination (Join-Path $run 'boundary_probe.exe')
$trex = Join-Path $run '.trex'; New-Item -ItemType Directory -Path $trex -Force | Out-Null
Copy-Item -LiteralPath $ClientDll -Destination (Join-Path $run 'd3d9.dll')
$serverPath = Join-Path $trex 'NvRemixBridge.exe'
Copy-Item -LiteralPath $ServerExe -Destination $serverPath
# UNCONDITIONAL post-copy verification.
$hc2 = Get-Sha (Join-Path $run 'd3d9.dll')
$hs2 = Get-Sha $serverPath
if ($hc2 -ne $hc) { throw "client copy SHA mismatch: $hc2" }
if ($hs2 -ne $hs) { throw "server copy SHA mismatch: $hs2" }
[pscustomobject]@{ Role = 'client-copy'; SHA256 = $hc2 }, [pscustomobject]@{ Role = 'server-copy'; SHA256 = $hs2 } |
    Export-Csv (Join-Path $run 'copy-hashes.csv') -NoTypeInformation -Encoding UTF8

# ---- run ---------------------------------------------------------------------
$info = New-Object System.Diagnostics.ProcessStartInfo
$info.FileName = Join-Path $run 'boundary_probe.exe'
$info.WorkingDirectory = $run
$info.Arguments = ''
$info.UseShellExecute = $false
$info.RedirectStandardOutput = $true
$info.RedirectStandardError = $true
$info.CreateNoWindow = $true
Write-Host 'Starting boundary probe (client + server pair from parameters)'
$proc = [Diagnostics.Process]::Start($info)
$out = $proc.StandardOutput.ReadToEndAsync()
$err = $proc.StandardError.ReadToEndAsync()

$serverSeen = $false
$deadline = (Get-Date).AddSeconds($TimeoutSeconds + 15)
while (-not $proc.HasExited -and (Get-Date) -lt $deadline) {
    $child = Get-Process -Name NvRemixBridge -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -eq $serverPath } | Select-Object -First 1
    if ($child) { $serverSeen = $true; Write-Host "  server seen pid=$($child.Id)"; break }
    Start-Sleep -Milliseconds 200
}

$timedOut = -not $proc.WaitForExit($TimeoutSeconds * 1000)
if ($timedOut -and -not $proc.HasExited) {
    try { $proc.Kill(); $proc.WaitForExit(5000) | Out-Null } catch {}
}
$code = $proc.ExitCode
$proc.Dispose()

# Give the server a moment to exit after the client process ended. The Bridge kill is
# ABOLISHED: no process is ever killed. We only WAIT A FINITE TIME for the staged server
# copy to exit naturally; if it lingers, the residue check below reports it as a FAILURE.
$child = Get-Process -Name NvRemixBridge -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -eq $serverPath } | Select-Object -First 1
if ($child) {
    $child.WaitForExit(15000) | Out-Null
    if (-not $child.HasExited) {
        Write-Host '  Bridge server did NOT exit naturally within the finite wait -- will be reported as residual (NOT touched)'
    }
}

$stdout = if ($out.Wait(3000)) { $out.Result } else { '[stream open]' }
[IO.File]::WriteAllText((Join-Path $run 'stdout.log'), $stdout)

# UNCONDITIONAL post-run re-verification of the case-dir copies + originals.
$hc3 = Get-Sha (Join-Path $run 'd3d9.dll')
$hs3 = Get-Sha $serverPath
if ($hc3 -ne $hc) { throw "client copy changed during run: $hc3" }
if ($hs3 -ne $hs) { throw "server copy changed during run: $hs3" }
$hcPost = Get-Sha $ClientDll
$hsPost = Get-Sha $ServerExe
if ($hcPost -ne $hc) { throw "ORIGINAL client changed during run: $ClientDll" }
if ($hsPost -ne $hs) { throw "ORIGINAL server changed during run: $ServerExe" }

# Residual enumeration is FAIL-CLOSED: Get-CimInstance with -ErrorAction Stop returns an
# empty collection when no NvRemixBridge is running (a legitimate "no residual") but THROWS
# on a real enumeration failure, so a failed check can never be mistaken for "no residual".
$residue = @(Get-CimInstance Win32_Process -Filter "Name='NvRemixBridge.exe'" -ErrorAction Stop |
    Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($run, [StringComparison]::OrdinalIgnoreCase) })
$residueInfo = if ($residue) { ($residue | ForEach-Object { "pid=$($_.ProcessId) path=$($_.ExecutablePath)" }) -join '; ' } else { 'none' }
"Residue NvRemixBridge under run dir: $residueInfo" | Set-Content (Join-Path $run 'process-check.txt') -Encoding UTF8

Write-Host $stdout
$allPass = $stdout -match 'RESULT: ALL-PASS'
# CONSISTENT failure handling: timeout, a non-zero process exit, a missing
# ALL-PASS marker, residual server processes, or an unavailable stdout stream are
# ALL failures. The verdict string alone never decides the exit code.
$failReasons = @()
if ($timedOut) { $failReasons += 'timeout' }
if ($code -ne 0) { $failReasons += "exit=$code" }
if (-not $allPass) { $failReasons += 'missing RESULT: ALL-PASS marker' }
if ($residue) { $failReasons += "residual NvRemixBridge process(es): $residueInfo" }
if ($stdout -eq '[stream open]') { $failReasons += 'stdout stream unavailable' }
$verdict = if ($failReasons.Count -eq 0) { 'ALL-PASS' } else { "FAIL ($($failReasons -join '; '))" }
"Verdict: $verdict; ServerSeen=$serverSeen; TimedOut=$timedOut" |
    Set-Content (Join-Path $run 'verdict.txt') -Encoding UTF8
Write-Host "VERDICT: $verdict"
Write-Host "DONE: $run"
if ($failReasons.Count -gt 0) { exit 2 }
exit 0