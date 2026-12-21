# build-installer.ps1 - assemble a BveResourceBridge installer from an
# assemble-package output, WITHOUT touching any pre-existing artifact.
#
# This script is the connection between the public independent build and the
# Inno Setup installer. It does NOT change the installer logic: the .iss, the
# two PowerShell tools, the Japanese language file and the license bundle are
# copied verbatim into a throw-away build tree; only that tree is compiled.
#
# Input contract
#   -PackageDir  the assemble-package.ps1 output directory. It must contain
#                EXACTLY the canonical six-point two-tier manifest contract
#                (surplus or deficit - hidden files and stray subfolders
#                included - is rejected; nothing else is copied from it):
#                  package.txt                 (top-level distribution manifest)
#                  payload\package.txt         (runtime manifest, load-time)
#                  payload\BveResourceBridge.x86.dll
#                  payload\.trex\NvRemixBridge.exe
#                  payload\.trex\bridge.conf
#                  extension\BveResourceBridge.Extension.dll
#                payload\package.txt is the RUNTIME manifest (the one the
#                extension loader verifies); it becomes staging\package.txt.
#   -IscPath     explicit, ABSOLUTE path whose leaf name is ISCC.exe (Inno
#                Setup compiler). Relative paths and other leaf names fail.
#   -OutputRoot  an ABSOLUTE path to a directory that MUST NOT already exist.
#                The whole build tree is created fresh underneath it. Nothing
#                outside it is written, overwritten or deleted.
#   -Mode        Prod | TestBuild. Kept strictly separate:
#                  Prod      -> no /D define, ISCC writes candidate\
#                  TestBuild -> /DTestBuild, ISCC writes output\
#                (an optional -DpiTest may only be combined with TestBuild; the
#                .iss itself enforces that fail-closed, we mirror it here.)
#
# Safety properties (all fail-closed; a failure is never reported as success):
#   * Both manifests are parsed with a strict reader: bare-identifier keys in
#     the HEADER region only (the top-level manifest also carries LAYOUT /
#     ENABLE / IDENTITY description prose - a key-looking line in the prose
#     region is refused), exactly one header line per key (no duplicates),
#     required keys present.
#   * Fixed payload paths (including ExtensionFile), the top-level Version and
#     PairLabel, the runtime combined version, and a canonical D-form PairId
#     are validated BEFORE anything is copied.
#   * Every manifest SHA that governs a packaged file must be present,
#     non-empty and 64-hex; the real SHA-256 values are recomputed from the
#     files on disk and compared to the manifests; any mismatch aborts before
#     the build tree is created. (The runtime manifest carries no extension
#     entry at all - that is its contract.)
#   * Exactly the expected file set is placed: the 4 public installer points,
#     the 5 package points and the 10 repository licenses. Any surplus or
#     deficit is rejected, and every copy is verified AFTER placement (the
#     staged payload points are re-hashed against the manifests; the installer
#     points and licenses must be byte-identical to their sources).
#   * licenses-list.txt is generated fresh in the build tree only, from the
#     files ACTUALLY PLACED there, in the fixed licenseNames order (basename,
#     TAB, licenses\basename, TAB, lower-case sha256; UTF-8 without BOM; CRLF
#     line endings including a trailing one).
#   * The generated Setup EXE is NEVER executed by this script; it is located
#     by the EXACT per-mode file name (never "the first *.exe found") and must
#     be uniquely present and non-empty.
#   * Script logs / listings are kept OUTSIDE the EXE output folder
#     (candidate\ / output\), under <OutputRoot>\_buildlogs\.
#
# Usage:
#   .\build-installer.ps1 -PackageDir <assemble-package output> `
#       -IscPath "C:\Program Files (x86)\Inno Setup 6\ISCC.exe" `
#       -OutputRoot <new-dir> -Mode Prod
#   .\build-installer.ps1 -PackageDir <...> -IscPath <...> `
#       -OutputRoot <new-dir> -Mode TestBuild [-DpiTest]

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$PackageDir,
    [Parameter(Mandatory = $true)][string]$IscPath,
    [Parameter(Mandatory = $true)][string]$OutputRoot,
    [Parameter(Mandatory = $true)][ValidateSet('Prod', 'TestBuild')][string]$Mode,
    [switch]$DpiTest
)

$ErrorActionPreference = 'Stop'
$script:fail = @()

function Fail([string]$msg) { $script:fail += $msg; throw $msg }
function Get-Sha([string]$path) { (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToUpperInvariant() }

# ---------------------------------------------------------------- preconditions
$RepoRoot = Split-Path -Parent $PSScriptRoot
$InstallerSrc = Join-Path $RepoRoot 'installer'
$LicensesSrc  = Join-Path $RepoRoot 'licenses'

# -DpiTest is only meaningful together with TestBuild (mirror of the .iss guard).
if ($DpiTest -and $Mode -ne 'TestBuild') {
    Fail '-DpiTest requires -Mode TestBuild (DPI test code must never be in a production build).'
}
if (-not [System.IO.Path]::IsPathRooted($IscPath)) { Fail "-IscPath must be an absolute path: $IscPath" }
if ((Split-Path -Path $IscPath -Leaf) -ine 'ISCC.exe') { Fail "-IscPath must point at a file whose leaf name is ISCC.exe: $IscPath" }
if (-not (Test-Path -LiteralPath $IscPath -PathType Leaf)) { Fail "ISCC not found at: $IscPath" }
if (-not (Test-Path -LiteralPath $PackageDir)) { Fail "PackageDir not found: $PackageDir" }
if (-not [System.IO.Path]::IsPathRooted($OutputRoot)) { Fail "-OutputRoot must be an absolute path: $OutputRoot" }
if (Test-Path -LiteralPath $OutputRoot) {
    Fail "OutputRoot must NOT already exist (refusing to reuse/overwrite): $OutputRoot"
}

# Canonical input package: EXACTLY the six points below (the two manifests and
# the four packaged files). A deficit, any surplus file (hidden files included)
# or an unexpected subfolder is rejected - the installer copies ONLY the
# explicitly listed points and never anything else (no README etc.).
$pkgCanonical = @(
    'package.txt',
    'payload\package.txt',
    'payload\BveResourceBridge.x86.dll',
    'payload\.trex\NvRemixBridge.exe',
    'payload\.trex\bridge.conf',
    'extension\BveResourceBridge.Extension.dll'
)
$pkgAllowedDirs = @('payload', 'payload\.trex', 'extension')
$pkgRootFull = (Get-Item -LiteralPath $PackageDir).FullName.TrimEnd('\')
$pkgActual = @(Get-ChildItem -LiteralPath $PackageDir -Recurse -Force | ForEach-Object {
    $rel = $_.FullName.Substring($pkgRootFull.Length).TrimStart('\')
    if ($_.PSIsContainer) { "DIR:$rel" } else { $rel }
})
$pkgMissing      = @($pkgCanonical | Where-Object { $pkgActual -notcontains $_ })
$pkgSurplusFiles = @($pkgActual | Where-Object { $_ -notlike 'DIR:*' -and $pkgCanonical -notcontains $_ })
$pkgSurplusDirs  = @($pkgActual | Where-Object { $_ -like 'DIR:*' -and $pkgAllowedDirs -notcontains $_.Substring(4) })
if ($pkgMissing.Count)      { Fail "package input deficit (canonical six-point layout required): $($pkgMissing -join ', ')" }
if ($pkgSurplusFiles.Count) { Fail "package input surplus - only the canonical six points are accepted (nothing else, e.g. a README, is copied): $($pkgSurplusFiles -join ', ')" }
if ($pkgSurplusDirs.Count)  { Fail "package input has unexpected subfolder(s): $($pkgSurplusDirs -join ', ')" }

# ---------------------------------------------------------------- manifest parse
# Strict reader: returns an ordered hashtable of bare-identifier keys. The
# HEADER region is the leading run of comment ('#...') and key=value lines; the
# first other line ENDS it. The top-level manifest carries description prose
# after its headers (LAYOUT / ENABLE / IDENTITY), so a bare-identifier key line
# found in the prose region is REFUSED (prose must never look like a header).
# Exactly one header line per key is required; duplicates are rejected.
function Read-Manifest([string]$path, [string[]]$requiredKeys) {
    $lines = Get-Content -LiteralPath $path
    $map = @{}
    $inHeader = $true
    foreach ($line in $lines) {
        $m = [regex]::Match($line, '^([A-Za-z][A-Za-z0-9_]*)=(.*)$')
        if ($inHeader) {
            if ($m.Success) {
                $k = $m.Groups[1].Value; $v = $m.Groups[2].Value.Trim()
                if ($map.ContainsKey($k)) { Fail "manifest $path has duplicate key '$k'" }
                $map[$k] = $v
                continue
            }
            if ($line.StartsWith('#')) { continue }   # comment line inside the header region
            $inHeader = $false                        # first other line ends the header region
            continue
        }
        # prose region: a bare-identifier key line here is refused (fail-closed)
        if ($m.Success) { Fail "manifest $path has a header-looking key line in the description region (refusing to ingest): $line" }
    }
    foreach ($rk in $requiredKeys) {
        if (-not $map.ContainsKey($rk)) { Fail "manifest $path missing required key '$rk'" }
    }
    return $map
}

$distKeys = @('Version', 'PairLabel', 'PairId', 'ExtensionFile', 'ClientFile', 'ServerFile', 'ConfFile',
              'RuntimeManifest', 'Sha256Client', 'Sha256Server', 'Sha256Conf', 'Sha256Extension')
$rtKeys   = @('Version', 'PairId', 'ClientFile', 'ServerFile', 'ConfFile',
              'Sha256Client', 'Sha256Server', 'Sha256Conf')

$dist = Read-Manifest (Join-Path $PackageDir 'package.txt') $distKeys
$rt   = Read-Manifest (Join-Path $PackageDir 'payload\package.txt') $rtKeys

# Target version + canonical PairId. The TOP-LEVEL manifest carries the plain
# distribution Version ('1.0.1') AND a separate PairLabel ('beta'); the RUNTIME
# manifest carries the COMBINED version '<Version>-<PairLabel>' ('1.0.1-beta').
# Each is checked independently against its own contract (the dist Version and
# the runtime version are NOT the same string).
$distVersionExpect     = '1.0.1'
$distPairLabelExpect   = 'beta'
$rtVersionExpect       = '1.0.1-beta'
if ($dist['Version'] -ne $distVersionExpect)     { Fail "dist manifest Version='$($dist['Version'])' (expected '$distVersionExpect')" }
if ($dist['PairLabel'] -ne $distPairLabelExpect) { Fail "dist manifest PairLabel='$($dist['PairLabel'])' (expected '$distPairLabelExpect')" }
if ($rt['Version'] -ne $rtVersionExpect)         { Fail "runtime manifest Version='$($rt['Version'])' (expected '$rtVersionExpect')" }
$pairId = $dist['PairId']
if ($pairId -notmatch '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$') {
    Fail "PairId is not a canonical D-form GUID (no braces): $pairId"
}
if ($rt['PairId'].ToUpperInvariant() -ne $pairId.ToUpperInvariant()) {
    Fail "runtime PairId '$($rt['PairId'])' != dist PairId '$pairId'"
}

# Fixed payload paths in the dist manifest.
$fixed = @{
    'ClientFile'    = 'payload\BveResourceBridge.x86.dll'
    'ServerFile'    = 'payload\.trex\NvRemixBridge.exe'
    'ConfFile'      = 'payload\.trex\bridge.conf'
    'ExtensionFile' = 'extension\BveResourceBridge.Extension.dll'
    'RuntimeManifest' = 'payload\package.txt'
}
foreach ($k in $fixed.Keys) {
    if ($dist[$k] -ne $fixed[$k]) { Fail "dist $k='$($dist[$k])' (expected fixed '$($fixed[$k])')" }
}
# Fixed runtime paths (relative to payload\) in the runtime manifest.
$fixedRt = @{ 'ClientFile' = 'BveResourceBridge.x86.dll'; 'ServerFile' = '.trex\NvRemixBridge.exe'; 'ConfFile' = '.trex\bridge.conf' }
foreach ($k in $fixedRt.Keys) {
    if ($rt[$k] -ne $fixedRt[$k]) { Fail "runtime $k='$($rt[$k])' (expected '$($fixedRt[$k])')" }
}

# ---------------------------------------------------------------- real SHA check
# Recompute the four SHAs from disk and compare to BOTH manifests where present.
# Every manifest SHA that governs a file MUST be present, non-empty and a
# 64-hex SHA-256 - an empty or malformed value is a FAILURE, never a silent
# pass. (The runtime manifest has no extension entry at all - that is its
# contract - so only the three runtime SHAs apply there.)
$shaExpect = @(
    @{ Rel = 'payload\BveResourceBridge.x86.dll';        Dist = $dist['Sha256Client'];    Rt = $rt['Sha256Client'] }
    @{ Rel = 'payload\.trex\NvRemixBridge.exe';          Dist = $dist['Sha256Server'];    Rt = $rt['Sha256Server'] }
    @{ Rel = 'payload\.trex\bridge.conf';                Dist = $dist['Sha256Conf'];      Rt = $rt['Sha256Conf'] }
    @{ Rel = 'extension\BveResourceBridge.Extension.dll'; Dist = $dist['Sha256Extension']; Rt = $null }
)
foreach ($e in $shaExpect) {
    if (-not $e.Dist) { Fail "required manifest SHA missing/empty (must never be empty): dist Sha256 for $($e.Rel)" }
    if ($e.Dist -notmatch '^[0-9a-fA-F]{64}$') { Fail "required manifest SHA is not a 64-hex SHA-256 (dist): $($e.Rel) -> '$($e.Dist)'" }
    if ($null -ne $e.Rt) {
        if (-not $e.Rt) { Fail "required manifest SHA missing/empty (must never be empty): runtime Sha256 for $($e.Rel)" }
        if ($e.Rt -notmatch '^[0-9a-fA-F]{64}$') { Fail "required manifest SHA is not a 64-hex SHA-256 (runtime): $($e.Rel) -> '$($e.Rt)'" }
    }
    $actual = Get-Sha (Join-Path $PackageDir $e.Rel)
    if ($actual -ne $e.Dist.ToUpperInvariant()) { Fail "SHA mismatch $($e.Rel): file=$actual dist=$($e.Dist)" }
    if ($null -ne $e.Rt -and $actual -ne $e.Rt.ToUpperInvariant()) { Fail "SHA mismatch $($e.Rel): file=$actual runtime=$($e.Rt)" }
}

# ---------------------------------------------------------------- license bundle
# The approved 10-document bundle in its FIXED order (which is also the
# case-insensitive ordinal name order). This list is enumerated DIRECTLY and
# never re-sorted.
$licenseNames = @(
    'BUNDLE-LICENSES.txt',
    'LICENSE-Inno-Setup.txt',
    'LICENSE-LZ4.txt',
    'LICENSE-Microsoft-Detours-MIT.txt',
    'LICENSE-MIT.txt',
    'LICENSE-NVIDIA-bridge-remix-MIT.txt',
    'LICENSE-STL.txt',
    'LICENSE-Upstream-ThirdPartyLicenses.txt',
    'NOTICE-Inno-Setup-Components.txt',
    'NOTICE-Modifications-Attribution.txt'
)
# Strict directory check: exactly these 10 files. Hidden items and subfolders
# are rejected (Get-ChildItem -Force sees hidden items on purpose).
$licItems  = @(Get-ChildItem -LiteralPath $LicensesSrc -Force)
$licOnDisk = @($licItems | Where-Object { -not $_.PSIsContainer } | ForEach-Object { $_.Name })
$missing = @($licenseNames | Where-Object { $licOnDisk -notcontains $_ })
$extra   = @($licOnDisk  | Where-Object { $licenseNames -notcontains $_ })
$hidden  = @($licItems | Where-Object { $_.Attributes -match 'Hidden' } | ForEach-Object { $_.Name })
$subdirs = @($licItems | Where-Object { $_.PSIsContainer } | ForEach-Object { $_.Name })
if ($missing.Count) { Fail "licenses/ missing (deficit): $($missing -join ', ')" }
if ($extra.Count)   { Fail "licenses/ surplus (refusing): $($extra -join ', ')" }
if ($hidden.Count)  { Fail "licenses/ contains hidden item(s) (refusing): $($hidden -join ', ')" }
if ($subdirs.Count) { Fail "licenses/ contains subfolder(s) (refusing): $($subdirs -join ', ')" }

# The four public installer points must be present verbatim - EXACTLY these four
# points (installer\README.md / PENDING.md are NOT copied).
$installerPoints = @(
    'BveResourceBridge.iss',
    'bin\bridgeops.ps1',
    'lib\BveBridgeCore.ps1',
    'languages\Japanese.isl'
)
foreach ($rel in $installerPoints) {
    if (-not (Test-Path -LiteralPath (Join-Path $InstallerSrc $rel))) { Fail "installer point missing: $rel" }
}

# ---------------------------------------------------------------- build tree
# Fresh tree under OutputRoot; mirrors the .iss relative layout exactly.
$tree = Join-Path $OutputRoot 'installer-tree'
New-Item -ItemType Directory -Path $tree | Out-Null
New-Item -ItemType Directory -Path (Join-Path $tree 'staging\.trex') | Out-Null
New-Item -ItemType Directory -Path (Join-Path $tree 'staging\extension') | Out-Null
New-Item -ItemType Directory -Path (Join-Path $tree 'bin') | Out-Null
New-Item -ItemType Directory -Path (Join-Path $tree 'lib') | Out-Null
New-Item -ItemType Directory -Path (Join-Path $tree 'languages') | Out-Null
New-Item -ItemType Directory -Path (Join-Path $tree 'licenses') | Out-Null

# 5 package points -> staging\ (runtime manifest becomes staging\package.txt).
Copy-Item -LiteralPath (Join-Path $PackageDir 'payload\package.txt')                 -Destination (Join-Path $tree 'staging\package.txt')
Copy-Item -LiteralPath (Join-Path $PackageDir 'payload\BveResourceBridge.x86.dll')   -Destination (Join-Path $tree 'staging\BveResourceBridge.x86.dll')
Copy-Item -LiteralPath (Join-Path $PackageDir 'payload\.trex\NvRemixBridge.exe')     -Destination (Join-Path $tree 'staging\.trex\NvRemixBridge.exe')
Copy-Item -LiteralPath (Join-Path $PackageDir 'payload\.trex\bridge.conf')           -Destination (Join-Path $tree 'staging\.trex\bridge.conf')
Copy-Item -LiteralPath (Join-Path $PackageDir 'extension\BveResourceBridge.Extension.dll') -Destination (Join-Path $tree 'staging\extension\BveResourceBridge.Extension.dll')

# 4 installer points + 10 licenses, verbatim.
Copy-Item -LiteralPath (Join-Path $InstallerSrc 'BveResourceBridge.iss')       -Destination (Join-Path $tree 'BveResourceBridge.iss')
Copy-Item -LiteralPath (Join-Path $InstallerSrc 'bin\bridgeops.ps1')           -Destination (Join-Path $tree 'bin\bridgeops.ps1')
Copy-Item -LiteralPath (Join-Path $InstallerSrc 'lib\BveBridgeCore.ps1')       -Destination (Join-Path $tree 'lib\BveBridgeCore.ps1')
Copy-Item -LiteralPath (Join-Path $InstallerSrc 'languages\Japanese.isl')      -Destination (Join-Path $tree 'languages\Japanese.isl')
foreach ($n in $licenseNames) {
    Copy-Item -LiteralPath (Join-Path $LicensesSrc $n) -Destination (Join-Path $tree "licenses\$n")
}

# ---------------------------------------------------------------- post-copy verification
# BEFORE the copies, every manifest SHA matched the package inputs; now match the
# manifest values AGAIN against the files ACTUALLY PLACED in the build tree, and
# require every other copy to be byte-identical to its source. A copy that
# drifted is a hard failure (fail-closed).
$postExpect = @(
    @{ Placed = 'staging\BveResourceBridge.x86.dll';                 Manifest = $dist['Sha256Client'] }
    @{ Placed = 'staging\.trex\NvRemixBridge.exe';                   Manifest = $dist['Sha256Server'] }
    @{ Placed = 'staging\.trex\bridge.conf';                         Manifest = $dist['Sha256Conf'] }
    @{ Placed = 'staging\extension\BveResourceBridge.Extension.dll'; Manifest = $dist['Sha256Extension'] }
)
foreach ($e in $postExpect) {
    $actual = Get-Sha (Join-Path $tree $e.Placed)
    if ($actual -ne $e.Manifest.ToUpperInvariant()) { Fail "post-copy SHA mismatch $($e.Placed): placed=$actual manifest=$($e.Manifest)" }
}
if ((Get-Sha (Join-Path $PackageDir 'payload\package.txt')) -ne (Get-Sha (Join-Path $tree 'staging\package.txt'))) {
    Fail 'post-copy mismatch: staging\package.txt differs from the payload\package.txt source'
}
foreach ($rel in $installerPoints) {
    if ((Get-Sha (Join-Path $InstallerSrc $rel)) -ne (Get-Sha (Join-Path $tree $rel))) { Fail "post-copy mismatch: installer point differs from source: $rel" }
}
foreach ($n in $licenseNames) {
    if ((Get-Sha (Join-Path $LicensesSrc $n)) -ne (Get-Sha (Join-Path $tree "licenses\$n"))) { Fail "post-copy mismatch: license differs from source: $n" }
}

# ---------------------------------------------------------------- licenses-list.txt
# basename <TAB> licenses\basename <TAB> lower-case sha256.
# $licenseNames is ALREADY in the correct fixed (case-insensitive ordinal) order
# (so ...-Microsoft-Detours-MIT precedes ...-MIT) - enumerate it DIRECTLY (no
# re-sorting) and hash the files ACTUALLY PLACED in the build tree, so the list
# can only describe what is really there.
# UTF-8 without BOM, CRLF line endings, trailing newline included.
$listLines = foreach ($n in $licenseNames) {
    $sha = (Get-Sha (Join-Path $tree "licenses\$n")).ToLowerInvariant()
    "{0}`tlicenses\{1}`t{2}" -f $n, $n, $sha
}
$listPath = Join-Path $tree 'licenses-list.txt'
# UTF8 no BOM + CRLF: build the exact byte content and write it without a BOM.
$listText = ($listLines -join "`r`n") + "`r`n"
[System.IO.File]::WriteAllText($listPath, $listText, (New-Object System.Text.UTF8Encoding($false)))

# ---------------------------------------------------------------- ISCC compile
$buildLogs = Join-Path $OutputRoot '_buildlogs'
New-Item -ItemType Directory -Path $buildLogs | Out-Null
$issPath = Join-Path $tree 'BveResourceBridge.iss'
$defines = @()
if ($Mode -eq 'TestBuild') { $defines += '/DTestBuild' }
if ($DpiTest)              { $defines += '/DDpiTest' }

$isccArgs = @()
if ($defines.Count) { $isccArgs += $defines }
$isccArgs += '/Q'
$isccArgs += $issPath

Write-Host "Compiling installer ($Mode$(if ($DpiTest) { '+DpiTest' })) ..."
& $IscPath @isccArgs
$ic = $LASTEXITCODE
if ($ic -ne 0) {
    # A non-zero ISCC exit is a FAILURE, never reported as success.
    Fail "ISCC exited with code $ic - installer build FAILED (no Setup produced)."
}

# Locate the produced Setup EXE by the EXACT per-mode file name the .iss defines
# (never "the first *.exe found"): derived from the VALIDATED dist Version /
# PairLabel; it must be uniquely present and non-empty.
$exeDir = if ($Mode -eq 'TestBuild') { 'output' } else { 'candidate' }
$exeBase = "BVE-ResourceBridge-$($dist['Version'])-$($dist['PairLabel'])-Setup"
$exeName = if ($Mode -eq 'Prod') { "$exeBase.exe" }
           elseif ($DpiTest)     { "$exeBase-Test-Dpi.exe" }
           else                  { "$exeBase-Test.exe" }
$exeDirFull = Join-Path $tree $exeDir
$exeOnDisk = @(Get-ChildItem -LiteralPath $exeDirFull -Filter '*.exe' -File -Force -ErrorAction SilentlyContinue)
$exeMatches = @($exeOnDisk | Where-Object { $_.Name -ieq $exeName })
if ($exeMatches.Count -ne 1) {
    Fail "ISCC reported success but the expected Setup EXE is not uniquely present: expected exactly one '$exeName' under $exeDir\ (found: $(@($exeOnDisk | ForEach-Object { $_.Name }) -join ', '))"
}
$exe = $exeMatches[0]
if ($exe.Length -le 0) { Fail "Setup EXE is empty (0 bytes): $($exe.FullName)" }
if ($exeOnDisk.Count -ne 1) {
    Fail "unexpected extra .exe file(s) under $exeDir\ (refusing): $(($exeOnDisk | ForEach-Object { $_.Name }) -join ', ')"
}

# Keep this script's own record OUTSIDE the EXE output folder.
$record = @(
    "Mode            : $Mode$(if ($DpiTest) { '+DpiTest' })",
    "PairId          : $pairId",
    "Version         : dist=$($dist['Version']) pairlabel=$($dist['PairLabel']) runtime=$($rt['Version'])",
    "ISCC exit code  : $ic",
    "Setup EXE       : $($exe.FullName)",
    "Build tree      : $tree",
    "Generated       : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
)
$record | Set-Content -LiteralPath (Join-Path $buildLogs 'build-installer-record.txt') -Encoding ASCII

Write-Host "Installer build complete ($Mode). Setup EXE (NOT executed by this script):"
Write-Host "  $($exe.FullName)"
Write-Host "Build record: $(Join-Path $buildLogs 'build-installer-record.txt')"
