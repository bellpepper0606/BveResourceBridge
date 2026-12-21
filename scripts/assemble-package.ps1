# assemble-package.ps1 - assemble a BveResourceBridge product package.
#
# Produces the two-tier package.txt contract (top-level dist manifest +
# payload runtime manifest), issues a NEW fixed PairId (fresh GUID, checked
# unique against every existing package.txt under -UniquenessScanRoot), and
# VERIFIES all SHA-256 hashes by recomputing them from the written files.
# No enable-config-template and no extra files are written (distribution
# carries only extension/, payload/, and the two manifests).
#
# Reproducible: re-running on the same inputs yields the same PairId only if
# -PairId is supplied; otherwise a fresh GUID is issued.
#
# All inputs are caller-supplied paths (build output or release package);
# nothing is hard-coded to a machine-specific location.
#
# Usage:
#   .\assemble-package.ps1 -ClientDll <d3d9.dll built as BveResourceBridge.x86.dll>
#       -ServerExe <NvRemixBridge.exe> -ExtensionDll <BveResourceBridge.Extension.dll>
#       [-ConfFile <scripts\package-templates\bridge.conf>] [-PkgDir <output dir>]
#       [-Version 1.0.0] [-PairLabel beta] [-PairId <guid>] [-Notes @('...')]
#       [-UniquenessScanRoot <dir>]
param(
    [Parameter(Mandatory = $true)][string]$ClientDll,
    [Parameter(Mandatory = $true)][string]$ServerExe,
    [Parameter(Mandatory = $true)][string]$ExtensionDll,
    [string]$ConfFile = "",
    [string]$PkgDir = '',
    [string]$Version      = "1.0.0",
    [string]$PairLabel    = "beta",
    [string]$ClientSource = "built-from-source (see docs/build.md)",
    [string]$ServerSource = "built-from-source (see docs/build.md)",
    [string]$PairId       = "",
    [string[]]$Notes      = @(),
    [string]$UniquenessScanRoot = ""
)
$ErrorActionPreference = "Stop"

# $PSScriptRoot-based defaults are applied here, NOT in the param block: on
# Windows PowerShell 5.1, a -File invocation of a script with Mandatory
# parameters evaluates param-block defaults before $PSScriptRoot is set, so a
# default referencing it fails with an empty string. $PSBoundParameters keeps
# explicitly supplied arguments untouched (empty string included).
if (-not $PSBoundParameters.ContainsKey('ConfFile')) {
    $ConfFile = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\package-templates\bridge.conf'
}
if (-not $PSBoundParameters.ContainsKey('UniquenessScanRoot')) {
    $UniquenessScanRoot = Split-Path -Parent $PSScriptRoot
}

function Get-Sha([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }

# --- input hygiene: reject CR/LF contamination ---------------------------------
# A Version/PairId/PairLabel/source string containing a line break would corrupt
# the manifest key lines (and could smuggle extra keys). Reject up front. The
# manifest readers below enforce bare-identifier keys and unique keys for that reason.
foreach ($pair in @(@('Version',$Version),@('PairLabel',$PairLabel),@('PairId',$PairId),@('ClientSource',$ClientSource),@('ServerSource',$ServerSource))) {
    if ($pair[1] -and ($pair[1] -match '[\r\n]')) { throw "input '$($pair[0])' must not contain CR/LF" }
}
foreach ($n in $Notes) { if ($n -match '[\r\n]') { throw 'notes entries must not contain CR/LF' } }

# --- validate inputs ---
foreach ($pair in @(@('ClientDll',$ClientDll),@('ServerExe',$ServerExe),@('ExtensionDll',$ExtensionDll),@('ConfFile',$ConfFile))) {
    if (-not (Test-Path -LiteralPath $pair[1])) { throw "input not found ($($pair[0])): $($pair[1])" }
}
if (-not $PkgDir) { throw "-PkgDir is required (output package directory; must not already exist)" }
if (Test-Path -LiteralPath $PkgDir) { throw "package dir already exists (refusing to overwrite): $PkgDir" }

# --- PairId: NEW fixed identity, validated + duplicate-checked BEFORE any package
#     structure is created, so an invalid/duplicate PairId never leaves a half-built
#     package behind. Fresh GUID unless supplied. ---
if ($PairId -eq "") { $PairId = [guid]::NewGuid().ToString() }
$PairId = $PairId.Trim().ToUpperInvariant()
# STRICT canonical D-form only (8-4-4-4-12, no braces). Braced {…}, dash-less, or any
# other GUID spelling is REJECTED, so the D-form duplicate scan below can never be
# bypassed by an alternate form that TryParse alone would accept.
if ($PairId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
    throw "PairId is not a canonical D-form GUID (8-4-4-4-12, no braces): $PairId"
}
# Duplicate scan. Enumeration failure is NOT ignored (-ErrorAction Stop): a scan that
# cannot complete must fail loudly rather than silently skip the duplicate check. A
# missing scan root simply has nothing to scan.
if (Test-Path -LiteralPath $UniquenessScanRoot) {
    foreach ($mf in (Get-ChildItem $UniquenessScanRoot -Recurse -Filter "package.txt" -File -ErrorAction Stop)) {
        # Match ONLY well-formed D-form GUID PairId header lines; prose lines that merely
        # start with "PairId=" (description body) must not be ingested.
        foreach ($m in @(Get-Content -LiteralPath $mf.FullName | Select-String '^PairId=([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s*$')) {
            if ($m.Matches[0].Groups[1].Value.Trim().ToUpperInvariant() -eq $PairId) {
                throw "PairId $PairId already used by $($mf.FullName) - refusing duplicate"
            }
        }
    }
}

# --- create structure ---
New-Item -ItemType Directory -Path $PkgDir | Out-Null
New-Item -ItemType Directory -Path (Join-Path $PkgDir "extension") | Out-Null
New-Item -ItemType Directory -Path (Join-Path $PkgDir "payload\.trex") | Out-Null

Copy-Item -LiteralPath $ExtensionDll (Join-Path $PkgDir "extension\BveResourceBridge.Extension.dll")
Copy-Item -LiteralPath $ClientDll    (Join-Path $PkgDir "payload\BveResourceBridge.x86.dll")
Copy-Item -LiteralPath $ServerExe    (Join-Path $PkgDir "payload\.trex\NvRemixBridge.exe")
Copy-Item -LiteralPath $ConfFile     (Join-Path $PkgDir "payload\.trex\bridge.conf")

# --- hashes of the packaged files ---
$extHash    = Get-Sha (Join-Path $PkgDir "extension\BveResourceBridge.Extension.dll")
$clientHash = Get-Sha (Join-Path $PkgDir "payload\BveResourceBridge.x86.dll")
$serverHash = Get-Sha (Join-Path $PkgDir "payload\.trex\NvRemixBridge.exe")
$confHash   = Get-Sha (Join-Path $PkgDir "payload\.trex\bridge.conf")

# --- payload runtime manifest (verified by BridgeLoaderCore at load time) ---
$runtime = @(
    "# BveResourceBridge runtime package manifest (verified by the extension loader).",
    "PairId=$PairId",
    "Version=$Version-$PairLabel",
    "ClientFile=BveResourceBridge.x86.dll",
    "Sha256Client=$clientHash",
    "ServerFile=.trex\NvRemixBridge.exe",
    "Sha256Server=$serverHash",
    "ConfFile=.trex\bridge.conf",
    "Sha256Conf=$confHash",
    "ClientSource=$ClientSource",
    "ServerSource=$ServerSource",
    "Built=$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') JST"
)
Set-Content -LiteralPath (Join-Path $PkgDir "payload\package.txt") -Value $runtime -Encoding ASCII

# --- top-level distribution manifest ---
$notesBlock = if ($Notes.Count -gt 0) { @("") + @("NOTES:") + $Notes } else { @() }
$dist = @(
    "Name=BveResourceBridge.Extension",
    "Version=$Version",
    "PairLabel=$PairLabel",
    "PairId=$PairId",
    "ExtensionFile=extension\BveResourceBridge.Extension.dll",
    "Sha256Extension=$extHash",
    "ClientFile=payload\BveResourceBridge.x86.dll",
    "Sha256Client=$clientHash",
    "ServerFile=payload\.trex\NvRemixBridge.exe",
    "Sha256Server=$serverHash",
    "ConfFile=payload\.trex\bridge.conf",
    "Sha256Conf=$confHash",
    "RuntimeManifest=payload\package.txt",
    "TargetBve=BVE 5.8.7554.391 x86 + BveEX 2.1.51225.1 (PluginHost 2.0.50204.1)",
    "",
    "LAYOUT:",
    "  extension\BveResourceBridge.Extension.dll  managed BveEX extension (place at the TOP LEVEL of",
    "      <BveEx>\2.0\Extensions\ in the target BveEX copy; one managed DLL only).",
    "  payload\BveResourceBridge.x86.dll          bridge client (renamed d3d9.dll).",
    "  payload\.trex\NvRemixBridge.exe            x64 server (must sit beside the client).",
    "  payload\.trex\bridge.conf                  bridge defaults (client.enableDpiAwareness = False).",
    "  payload\package.txt                        runtime manifest (PairId + SHA-256), verified at load.",
    "  The client and .trex\ must stay in the SAME directory (the client finds .trex beside itself).",
    "",
    "ENABLE (normally OFF): the loader stays inert until an explicit enable config exists at",
    "  %LOCALAPPDATA%\BveResourceBridge\config.txt with PackageDir=<absolute payload path> and",
    "  PairId=$PairId. The enable config is created by the deployment/setup process; this package",
    "  intentionally ships no template file. Logs: %LOCALAPPDATA%\BveResourceBridge\logs\.",
    "",
    "IDENTITY: product=BVE ResourceBridge, author=bellpepper0606, (c) 2026 bellpepper0606,",
    "  version 1.0.0.0 / 1.0.0-beta. The native client/server keep their upstream binary metadata",
    "  (unofficial modified upstream derivative; see release notes). Identify the pair by SHA-256.",
    $(if ($notesBlock.Count) { $notesBlock } else { @() })
)
Set-Content -LiteralPath (Join-Path $PkgDir "package.txt") -Value $dist -Encoding ASCII

# --- VERIFY all SHAs: recompute from the written files and compare to the manifests ---
$fail = @()
function Verify-Match([string]$fileRel, [string]$expectedHash) {
    $actual = Get-Sha (Join-Path $PkgDir $fileRel)
    if ($actual -ne $expectedHash) { $script:fail += "MISMATCH $fileRel : manifest=$expectedHash actual=$actual" }
}
# STRICT manifest reader: exactly one header line per key, otherwise FAIL
# (a duplicate or prose line masquerading as a key is refused, never guessed).
function Get-Mf([string[]]$lines, [string]$key, [string]$ctx) {
    $mm = @($lines | Select-String "^$key=(.+)$")
    if ($mm.Count -ne 1) { throw "manifest key '$key' in $ctx has $($mm.Count) matches (expected exactly 1; refusing to guess)" }
    return $mm[0].Matches[0].Groups[1].Value
}
$rt = Get-Content -LiteralPath (Join-Path $PkgDir "payload\package.txt")
$top = Get-Content -LiteralPath (Join-Path $PkgDir "package.txt")
Verify-Match "payload\BveResourceBridge.x86.dll"        (Get-Mf $rt 'Sha256Client' 'payload\package.txt')
Verify-Match "payload\.trex\NvRemixBridge.exe"          (Get-Mf $rt 'Sha256Server' 'payload\package.txt')
Verify-Match "payload\.trex\bridge.conf"                (Get-Mf $rt 'Sha256Conf' 'payload\package.txt')
Verify-Match "extension\BveResourceBridge.Extension.dll" (Get-Mf $top 'Sha256Extension' 'package.txt')
Verify-Match "payload\BveResourceBridge.x86.dll"        (Get-Mf $top 'Sha256Client' 'package.txt')
Verify-Match "payload\.trex\NvRemixBridge.exe"          (Get-Mf $top 'Sha256Server' 'package.txt')
Verify-Match "payload\.trex\bridge.conf"                (Get-Mf $top 'Sha256Conf' 'package.txt')

Write-Host ""
Write-Host "Package : $PkgDir"
Write-Host "PairId  : $PairId"
Write-Host ""
Write-Host "SHA-256:"
Write-Host "  BveResourceBridge.Extension.dll  $extHash"
Write-Host "  BveResourceBridge.x86.dll        $clientHash"
Write-Host "  .trex\NvRemixBridge.exe          $serverHash"
Write-Host "  .trex\bridge.conf                $confHash"
Write-Host ""
if ($fail.Count) { Write-Host "SHA VERIFICATION FAILED:"; $fail | ForEach-Object { Write-Host "  $_" }; exit 1 }
Write-Host "SHA VERIFICATION: all hashes match (top + payload manifests). PASS"
exit 0
