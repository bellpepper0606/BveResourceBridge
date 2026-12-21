# verify-version.ps1 - prove the pinned product version identifier.
#
# Checks, for a build tree produced by build-all.ps1:
#   1. for EVERY requested architecture: the generated version.h exists and
#      contains BRIDGE_VERSION "remix-main+19a5cf77" (and the wide variant).
#      A missing header is a FAILURE, never a silent skip.
#   2. for EVERY requested architecture: the PE binary exists and contains the
#      identifier string (ANSI and/or UTF-16). Missing binary = FAILURE.
#   3. NEGATIVE check (only when meaningful): resolve the repository HEAD short
#      hash. If HEAD is NOT resolvable (e.g. repository without commits), the
#      negative check is explicitly reported as SKIP. If resolvable and different
#      from the pinned '19a5cf77', neither PE may contain that hash; if one does,
#      FAIL (the identifier must not drift with the build repository's Git state).
#
# The script NEVER prints an OK/PASS line for a check that failed or was skipped:
# failures are listed and the exit code is non-zero; skips are reported explicitly.
#
# The pinned identifier is a compatibility identifier only; provenance lives in
# docs/provenance.md. Pair integrity is verified separately by PairId + SHA-256
# (runtime package manifest), not by this string.
#
# Usage: .\verify-version.ps1 -BuildRoot <dir> [-Arch both|x86|x64] [-RepoRoot <dir>]
param(
    [Parameter(Mandatory = $true)][string]$BuildRoot,
    [ValidateSet('both','x86','x64')]
    [string]$Arch = 'both',
    [string]$RepoRoot = ''
)
$ErrorActionPreference = 'Stop'
$Expected   = 'remix-main+19a5cf77'
$PinnedHash = '19a5cf77'
$failures = @()
$skips    = @()

$needle   = '#define BRIDGE_VERSION "'     + $Expected + '"'
$needleW  = '#define BRIDGE_VERSION_W L"' + $Expected + '"'

function Get-BinaryStrings([string]$path) {
    $bytes = [IO.File]::ReadAllBytes($path)
    return @([Text.Encoding]::ASCII.GetString($bytes), [Text.Encoding]::Unicode.GetString($bytes))
}

$archList = @()
if ($Arch -in @('both','x86')) { $archList += 'x86' }
if ($Arch -in @('both','x64')) { $archList += 'x64' }

# ---- per-architecture required checks (version.h + PE) ----
$pePaths = @{}
foreach ($arch in $archList) {
    # version.h (mandatory for the requested arch)
    $vh = Join-Path $BuildRoot "build-$arch\version.h"
    if (-not (Test-Path -LiteralPath $vh -PathType Leaf)) {
        $failures += "version.h missing for requested arch '$arch': $vh"
    } else {
        $text = Get-Content -LiteralPath $vh -Raw
        $ok = $true
        if (-not $text.Contains($needle))  { $failures += "version.h missing pinned identifier ($arch): $vh"; $ok = $false }
        if (-not $text.Contains($needleW)) { $failures += "version.h missing pinned wide identifier ($arch): $vh"; $ok = $false }
        if ($ok) { Write-Host "version.h OK ($arch): $vh" }
    }
    # PE binary (mandatory for the requested arch)
    $pe = if ($arch -eq 'x86') { Join-Path $BuildRoot 'build-x86\src\client\d3d9.dll' }
          else { Join-Path $BuildRoot 'build-x64\src\server\NvRemixBridge.exe' }
    $pePaths[$arch] = $pe
    if (-not (Test-Path -LiteralPath $pe -PathType Leaf)) {
        $failures += "PE binary missing for requested arch '$arch': $pe"
    } else {
        $strings = Get-BinaryStrings $pe
        $foundAnsi = $strings[0].Contains($Expected)
        $foundWide = $strings[1].Contains($Expected)
        if ($foundAnsi -or $foundWide) {
            Write-Host ("PE OK ({0}): {1} (ANSI={2} UTF16={3})" -f $arch, (Split-Path $pe -Leaf), $foundAnsi, $foundWide)
        } else {
            $failures += "PE missing pinned identifier ($arch): $pe"
        }
    }
}

# ---- negative check: repo HEAD hash must NOT be embedded (only when resolvable) ----
$headHash = ''
if ($RepoRoot) {
    $gitDir = Join-Path $RepoRoot '.git'
    if (-not (Test-Path -LiteralPath $gitDir)) {
        $skips += 'negative check: no .git under -RepoRoot (SKIP)'
    } else {
        try { $headHash = (git -C $RepoRoot --no-optional-locks rev-parse --short=8 HEAD 2>$null | Select-Object -First 1) } catch { $headHash = '' }
        if (-not $headHash) {
            $skips += 'negative check: HEAD not resolvable (repository has no commits) (SKIP)'
        } elseif ($headHash -eq $PinnedHash) {
            $skips += "negative check: HEAD equals pinned hash '$PinnedHash' (nothing to check) (SKIP)"
        } else {
            Write-Host "negative check: repo HEAD short hash = $headHash (must NOT be embedded)"
            $allPesChecked = $true
            foreach ($arch in $archList) {
                $pe = $pePaths[$arch]
                if (-not (Test-Path -LiteralPath $pe -PathType Leaf)) { $allPesChecked = $false; continue }  # missing PE is already a failure above
                $strings = Get-BinaryStrings $pe
                if ($strings[0].Contains($headHash) -or $strings[1].Contains($headHash)) {
                    $failures += "PE embeds repo HEAD hash (version identifier must be pinned) ($arch): $pe"
                }
            }
            # Only claim "not embedded: OK" when EVERY requested PE was actually present and checked.
            if ($allPesChecked -and -not ($failures | Where-Object { $_ -like '*embeds repo HEAD hash*' })) {
                Write-Host 'negative check: repo HEAD hash not embedded in any PE: OK'
            }
        }
    }
} else {
    $skips += 'negative check: -RepoRoot not supplied (SKIP)'
}

# ---- report ----
foreach ($s in $skips) { Write-Host "SKIP: $s" }
if ($failures.Count) {
    Write-Host 'VERIFY-VERSION: FAIL' -ForegroundColor Red
    $failures | ForEach-Object { Write-Host "  $_" }
    exit 1
}
Write-Host "VERIFY-VERSION: PASS (pinned identifier present in version.h and PEs for requested arch [$($archList -join ',')]; skips: $($skips.Count))"
exit 0