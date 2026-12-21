# build-all.ps1 - one-command product build for BveResourceBridge.
#
# Builds the two native product targets with the upstream Meson/Ninja/MSVC
# structure (src/Bridge), compiles the BveEX extension, stages a product
# package layout, and generates SHA-256 checksums. All build output goes to
# -BuildRoot (OUTSIDE the repository by default); the repository itself is
# only read (Meson may create its upstream _output/ and _vs/ scratch dirs
# inside the source tree; both are git-ignored).
#
# Prerequisites (existing tools only; nothing is installed by this script):
#   * Visual Studio 2022 with the C++ x86/x64 tools (located via vswhere)
#   * Meson >= 0.58 and Ninja on PATH (or passed via -MesonExe / -NinjaExe)
#   * Python 3 on PATH (used by Meson for vcs_tag / helper scripts)
#   * .NET Framework 4.0 csc.exe (inbox, for the extension) and a legitimately
#     obtained BveEx.PluginHost.dll reference (-PluginHostRef; NOT in this repo)
#
# The native version identifier is pinned by src/Bridge/meson.build to
# 'remix-main+19a5cf77' for BOTH targets regardless of .git presence; run
# verify-version.ps1 afterwards to prove it in the generated version.h and in
# both PE binaries.
#
# Usage:
#   .\build-all.ps1 [-Arch both|x86|x64] [-BuildRoot <dir>]
#                   [-PluginHostRef <path\to\BveEx.PluginHost.dll>] [-SkipExtension]
#                   [-MesonExe <path>] [-NinjaExe <path>]
param(
    [ValidateSet('both','x86','x64')]
    [string]$Arch = 'both',
    [string]$BuildRoot = (Join-Path (Split-Path -Parent $PSScriptRoot) '..\build-output'),
    [string]$PluginHostRef = '',
    [switch]$SkipExtension,
    [string]$MesonExe = '',
    [string]$NinjaExe = ''
)
$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot
$BridgeSrc = Join-Path $RepoRoot 'src\Bridge'

function Fail([string]$msg) { Write-Host "ERROR: $msg" -ForegroundColor Red; exit 1 }
function Get-Sha([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }

# ---- locate tools ------------------------------------------------------------
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path -LiteralPath $vswhere)) { Fail 'vswhere.exe not found - install Visual Studio 2022 with C++ tools.' }
$vsPath = & $vswhere -latest -version '[17,18)' -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Select-Object -First 1
if (-not $vsPath) { Fail 'Visual Studio 2022 (vswhere -version [17,18)) with the VC++ x86/x64 toolset was not found.' }
$vcvars = Join-Path $vsPath 'VC\Auxiliary\Build\vcvarsall.bat'
if (-not (Test-Path -LiteralPath $vcvars)) { Fail "vcvarsall.bat not found under $vsPath" }

if (-not $MesonExe) { $mc = Get-Command meson -ErrorAction SilentlyContinue; if ($mc) { $MesonExe = $mc.Source } }
if (-not $MesonExe -or -not (Test-Path -LiteralPath $MesonExe)) { Fail 'meson not found on PATH (pass -MesonExe).' }
if (-not $NinjaExe) { $nc = Get-Command ninja -ErrorAction SilentlyContinue; if ($nc) { $NinjaExe = $nc.Source } }
if (-not $NinjaExe -or -not (Test-Path -LiteralPath $NinjaExe)) { Fail 'ninja not found on PATH (pass -NinjaExe).' }
# Make the supplied meson/ninja directory available to the vcvars command shells
# (meson locates ninja via PATH; helper scripts may call python).
$env:PATH = (Split-Path -Parent $MesonExe) + ';' + (Split-Path -Parent $NinjaExe) + ';' + $env:PATH

$csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not $SkipExtension -and -not (Test-Path -LiteralPath $csc)) { Fail "csc.exe not found: $csc" }
if (-not $SkipExtension) {
    if (-not $PluginHostRef) { Fail '-PluginHostRef is required unless -SkipExtension (BveEx.PluginHost.dll is not distributed with this repository).' }
    if (-not (Test-Path -LiteralPath $PluginHostRef -PathType Leaf)) { Fail "PluginHostRef not found: $PluginHostRef" }
}

# ---- build native targets ----------------------------------------------------
if (-not (Test-Path -LiteralPath $BuildRoot)) { New-Item -ItemType Directory -Path $BuildRoot -Force | Out-Null }
$BuildRoot = (Get-Item -LiteralPath $BuildRoot).FullName
$staging = Join-Path $BuildRoot 'staging'

function Build-Arch([string]$arch) {
    $vcvarsArg = if ($arch -eq 'x86') { 'x86' } else { 'x64' }
    $buildDir = Join-Path $BuildRoot "build-$arch"
    Write-Host "=== meson setup ($arch) ==="
    # Product build flags (match the verified 1.0.0-beta product build):
    #   release buildtype, werror disabled, multithreaded device enabled EXPLICITLY
    #   (same value as the project default; stated here so the product build is
    #   reproducible even if a future meson_options default ever changes), tracy and
    #   upstream test subdirs disabled (defaults).
    $setupCmd = "call `"$vcvars`" $vcvarsArg && `"$MesonExe`" setup `"$buildDir`" `"$BridgeSrc`" --buildtype release -Dwerror=false -Denable_multithreaded_device=true"
    cmd /c $setupCmd
    if ($LASTEXITCODE -ne 0) { Fail "meson setup failed for $arch (exit $LASTEXITCODE)" }
    Write-Host "=== meson compile ($arch) ==="
    cmd /c "call `"$vcvars`" $vcvarsArg && `"$MesonExe`" compile -C `"$buildDir`""
    if ($LASTEXITCODE -ne 0) { Fail "meson compile failed for $arch (exit $LASTEXITCODE)" }
}

if ($Arch -in @('both','x86')) { Build-Arch 'x86' }
if ($Arch -in @('both','x64')) { Build-Arch 'x64' }

# ---- locate build outputs ----------------------------------------------------
$clientDll = $null; $serverExe = $null
if ($Arch -in @('both','x86')) {
    $clientDll = Join-Path $BuildRoot 'build-x86\src\client\d3d9.dll'
    if (-not (Test-Path -LiteralPath $clientDll)) { Fail "client DLL not produced: $clientDll" }
}
if ($Arch -in @('both','x64')) {
    $serverExe = Join-Path $BuildRoot 'build-x64\src\server\NvRemixBridge.exe'
    if (-not (Test-Path -LiteralPath $serverExe)) { Fail "server EXE not produced: $serverExe" }
}

# ---- extension ---------------------------------------------------------------
$extDll = $null
if (-not $SkipExtension) {
    Write-Host '=== extension build ==='
    $extOut = Join-Path $BuildRoot 'BveResourceBridge.Extension.dll'
    $extSrc = Join-Path $RepoRoot 'src\Extension'
    cmd /c "`"$csc`" /nologo /target:library /optimize+ /out:`"$extOut`" /r:`"$PluginHostRef`" `"$extSrc\BridgeLoaderCore.cs`" `"$extSrc\ExtensionMain.cs`" `"$extSrc\AssemblyInfo.cs`""
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $extOut)) { Fail 'extension compile failed' }
    $extDll = $extOut
}

# ---- stage product layout ----------------------------------------------------
Write-Host '=== staging ==='
New-Item -ItemType Directory -Path (Join-Path $staging 'payload\.trex') -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $staging 'extension') -Force | Out-Null
if ($clientDll) { Copy-Item -LiteralPath $clientDll -Destination (Join-Path $staging 'payload\BveResourceBridge.x86.dll') -Force }
if ($serverExe) { Copy-Item -LiteralPath $serverExe -Destination (Join-Path $staging 'payload\.trex\NvRemixBridge.exe') -Force }
Copy-Item -LiteralPath (Join-Path $RepoRoot 'scripts\package-templates\bridge.conf') -Destination (Join-Path $staging 'payload\.trex\bridge.conf') -Force
if ($extDll) { Copy-Item -LiteralPath $extDll -Destination (Join-Path $staging 'extension\BveResourceBridge.Extension.dll') -Force }

# ---- bundled licenses (approved 10-document bundle; included in public builds) --
# The approved bundle is EXACTLY these 10 files (SHA-256 verified at adoption;
# index: licenses/BUNDLE-LICENSES.txt). Copy them BY EXPLICIT NAME -- never a
# wildcard: Copy-Item -LiteralPath does NOT expand '*', which previously produced
# an empty dist-licenses directory. After copying, verify: no missing file, no
# extra file, byte identity per file, and that the root MIT LICENSE is identical
# to the approved LICENSE-MIT.txt. Any problem is a hard failure.
$approvedBundle = @(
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
$licSrc = Join-Path $RepoRoot 'licenses'
$licDst = Join-Path $BuildRoot 'dist-licenses'
New-Item -ItemType Directory -Path $licDst -Force | Out-Null
$licProblems = @()
foreach ($name in $approvedBundle) {
    $src = Join-Path $licSrc $name
    if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { $licProblems += "missing source: $name"; continue }
    Copy-Item -LiteralPath $src -Destination (Join-Path $licDst $name) -Force
}
# destination completeness: exactly the approved names, nothing missing, nothing extra
$dstNames = @(Get-ChildItem -LiteralPath $licDst -File | ForEach-Object { $_.Name })
foreach ($name in $approvedBundle) {
    if ($name -notin $dstNames) { $licProblems += "missing in dist-licenses: $name" }
}
foreach ($n in $dstNames) { if ($n -notin $approvedBundle) { $licProblems += "unexpected extra in dist-licenses: $n" } }
# byte identity: every copied file must equal its source
foreach ($name in $approvedBundle) {
    $src = Join-Path $licSrc $name; $dst = Join-Path $licDst $name
    if ((Test-Path -LiteralPath $src -PathType Leaf) -and (Test-Path -LiteralPath $dst -PathType Leaf)) {
        if ((Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash) {
            $licProblems += "hash mismatch after copy: $name"
        }
    }
}
# root MIT identity: root LICENSE must be byte-identical to the approved LICENSE-MIT.txt
$rootLic = Join-Path $RepoRoot 'LICENSE'
$appMit  = Join-Path $licSrc 'LICENSE-MIT.txt'
if (-not ((Test-Path -LiteralPath $rootLic -PathType Leaf) -and (Test-Path -LiteralPath $appMit -PathType Leaf))) {
    $licProblems += 'root LICENSE or approved licenses/LICENSE-MIT.txt not found'
} elseif ((Get-FileHash -LiteralPath $rootLic -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $appMit -Algorithm SHA256).Hash) {
    $licProblems += 'root LICENSE is NOT identical to the approved LICENSE-MIT.txt'
}
if ($licProblems.Count) {
    Write-Host 'LICENSE BUNDLE VERIFICATION: FAIL' -ForegroundColor Red
    $licProblems | ForEach-Object { Write-Host "  $_" }
    Fail 'license bundle verification failed (see above)'
}
Write-Host "LICENSE BUNDLE: OK (10/10 copied by explicit name, complete, no extras, byte-identical; root LICENSE identical to approved MIT)"

# ---- version identity verification -------------------------------------------
Write-Host '=== version identity verification ==='
& (Join-Path $PSScriptRoot 'verify-version.ps1') -BuildRoot $BuildRoot -Arch $Arch -RepoRoot $RepoRoot
if ($LASTEXITCODE -ne 0) { Fail 'version identity verification failed' }

# ---- checksums ----------------------------------------------------------------
Write-Host '=== SHA-256 checksums ==='
& (Join-Path $PSScriptRoot 'make-checksums.ps1') -Dir $staging -OutFile (Join-Path $BuildRoot 'SHA256SUMS-staging.txt')
if ($LASTEXITCODE -ne 0) { Fail 'checksum generation failed' }

Write-Host ''
Write-Host '=== build summary (verified items only) ==='
if ($Arch -in @('both','x86')) { Write-Host "x86 client DLL   : $clientDll" }
if ($Arch -in @('both','x64')) { Write-Host "x64 server EXE   : $serverExe" }
if ($extDll) { Write-Host "extension DLL      : $extDll" } else { Write-Host 'extension          : SKIPPED (-SkipExtension)' }
Write-Host 'staging files      : see above (copied from verified build outputs)'
Write-Host 'license bundle     : VERIFIED (10/10 explicit-name copies, complete, byte-identical, root MIT identical)'
Write-Host 'version identity   : VERIFIED (see verify-version output above)'
Write-Host 'checksums          : see SHA256SUMS-staging.txt'
Write-Host ''
Write-Host "BuildRoot : $BuildRoot"
Write-Host "Staging   : $staging"
Write-Host 'Next: run scripts\assemble-package.ps1 to produce the package manifests,'
Write-Host '      then the test runners under tests\ against the staged pair.'
exit 0