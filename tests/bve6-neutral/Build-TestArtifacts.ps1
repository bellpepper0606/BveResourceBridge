# Build-TestArtifacts.ps1 — builds the isolated test artifacts for the BVE6-neutral suite.
#
# ALL output is written under -WorkDir, which MUST be a NEW directory that does not yet exist
# (existing WorkDir is rejected; no recursive delete of pre-existing content is performed).
# Canonical BveEX references are EXTERNALLY specified, verified read-only, recorded with
# SHA-256 + source + version, and only the minimum necessary are copied into the WorkDir
# (Resources files are enumerated in advance, reparse points/links excluded, relative hierarchy
# preserved, and each file's SHA verified against its copy — not a blind recursive whole-copy).
# Reference DLL assembly versions are checked against expected values.
#
# Products (under <WorkDir>\build):
#   BveFake{40,57,58,59,60,61,70}.dll, BveFakeNoVersion.dll   fake-version BVE stand-ins
#   FakeLauncher.dll, BveFakeEx.dll                            launcher / BveEx stand-ins
#   Probe32.exe / Probe64.exe                                  official-API harness (x86 / x64)
#   DisabledHarness.exe                                        minimal x86 "normally off" harness
#   BveResourceBridge.Extension.test58.dll                     production source, BridgeRoot
#                                                              redirected to env BVE6N_LAPP
#                                                              (single-line diff, no fallback)
#   BveResourceBridge.Extension.ref58.dll                      SELF-AUTHORED independent legacy
#                                                              5.8 reference (Ref58Glue.cs)
#   BveEx.PluginHost.dll / UnembeddedResources.dll / BveEx.Diagnostics.dll / Resources\
#                                                              runtime references (verified copies)
#
# Params (canonical references are external — NOT distributed with this repository):
#   -PluginHostRef  -UnembeddedResourcesRef  -ResourcesDir  -DiagnosticsRef  -RepoRoot
#   -PluginHostExpectedVersion  (default 2.0.50204.1)
#   -DiagnosticsExpectedVersion (default 2.0.41222.1)
#   -CscExe (optional)

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$WorkDir,
    [Parameter(Mandatory = $true)][string]$PluginHostRef,
    [Parameter(Mandatory = $true)][string]$UnembeddedResourcesRef,
    [Parameter(Mandatory = $true)][string]$ResourcesDir,
    [Parameter(Mandatory = $true)][string]$DiagnosticsRef,
    [Parameter(Mandatory = $true)][string]$RepoRoot,
    [string]$PluginHostExpectedVersion = '2.0.50204.1',
    [string]$DiagnosticsExpectedVersion = '2.0.41222.1',
    [string]$CscExe = '',
    [switch]$WorkDirPreCreated,
    # Only the NEEDED resource components are copied. Default: the PluginHost component only
    # (App / PluginBase / etc.); other components (Core, FastMember, Scripting, TypeWrapping,
    # BveTypes) are excluded. Each copied .resx is recorded by relative name / size / SHA.
    [string[]]$ResxComponents = @('PluginHost')
)

$ErrorActionPreference = 'Stop'
$RepoRoot = (Resolve-Path $RepoRoot).Path
$WorkDir = [System.IO.Path]::GetFullPath($WorkDir)

function Fail([string]$m) { throw $m }
function Info([string]$m) { Write-Host "[build] $m" }

# ---- WorkDir handling ----
# When invoked by the runner (parent), the parent has already created and validated WorkDir; pass
# -WorkDirPreCreated so the child does NOT reject the same path. When run standalone, WorkDir must
# be NEW (existing is rejected; no recursive delete of pre-existing content is performed).
if ($WorkDirPreCreated) {
    if (-not (Test-Path -LiteralPath $WorkDir)) { Fail "WorkDirPreCreated set but WorkDir does not exist: $WorkDir" }
    $marker = Join-Path $WorkDir '.runner-created-workdir'
    if (-not (Test-Path -LiteralPath $marker)) { Fail "WorkDirPreCreated set but runner marker missing: $marker" }
    Info "WorkDir pre-created by caller (marker verified); accepted: $WorkDir"
} else {
    if (Test-Path -LiteralPath $WorkDir) { Fail "WorkDir already exists (refusing; pass a NEW directory): $WorkDir" }
    New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null
}

# ---- csc ----
if (-not $CscExe) { $CscExe = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe' }
if (-not (Test-Path -LiteralPath $CscExe)) { Fail "csc.exe not found: $CscExe (pass -CscExe)" }
Info "csc: $CscExe"

$build = Join-Path $WorkDir 'build'
if (Test-Path -LiteralPath $build) { Fail "build directory already exists (refusing; pass a NEW WorkDir): $build" }
New-Item -ItemType Directory -Path $build -Force | Out-Null

# ---- reference verification + manifest (read-only source; record SHA + version + source) ----
$refManifest = New-Object System.Collections.ArrayList
function Register-Ref([string]$name, [string]$path, [string]$expectedVersion, [string]$note) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Fail "reference missing: $name => $path" }
    $full = (Resolve-Path -LiteralPath $path).Path
    $sha = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash
    $asmVer = ''
    try { $asmVer = [System.Reflection.AssemblyName]::GetAssemblyName($full).Version.ToString() } catch { $asmVer = '<n/a>' }
    if ($expectedVersion -and $asmVer -ne '<n/a>' -and $asmVer -ne $expectedVersion) {
        Fail ("reference version mismatch: {0} expected {1} actual {2}" -f $name, $expectedVersion, $asmVer)
    }
    [void]$refManifest.Add([pscustomobject]@{ Name = $name; Source = $full; Sha256 = $sha; AssemblyVersion = $asmVer; ExpectedVersion = $expectedVersion; Note = $note })
    Info ("ref verified: {0}  sha={1}  asmver={2}" -f $name, $sha, $asmVer)
    return $full
}

$phFull = Register-Ref 'BveEx.PluginHost.dll'    $PluginHostRef          $PluginHostExpectedVersion  'compile ref (extension/probe) + runtime load'
$urFull = Register-Ref 'UnembeddedResources.dll' $UnembeddedResourcesRef $null                        'runtime resource resolution for App.CreateInstance'
$dxFull = Register-Ref 'BveEx.Diagnostics.dll'   $DiagnosticsRef         $DiagnosticsExpectedVersion 'runtime JIT for PluginBase (ErrorDialog)'

# ---- copy reference DLLs (verify SHA after copy) ----
Copy-Item -LiteralPath $phFull -Destination (Join-Path $build 'BveEx.PluginHost.dll') -Force
Copy-Item -LiteralPath $urFull -Destination (Join-Path $build 'UnembeddedResources.dll') -Force
Copy-Item -LiteralPath $dxFull -Destination (Join-Path $build 'BveEx.Diagnostics.dll') -Force
foreach ($pair in @(@($phFull, 'BveEx.PluginHost.dll'), @($urFull, 'UnembeddedResources.dll'), @($dxFull, 'BveEx.Diagnostics.dll'))) {
    $src = $pair[0]; $dst = Join-Path $build $pair[1]
    if ((Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash) { Fail "copy SHA mismatch: $($pair[1])" }
}
Info 'reference DLL copies verified (SHA match)'

# ---- Resources: copy ONLY the NEEDED .resx under the selected component subdirs (-ResxComponents,
#      default PluginHost = App / PluginBase / etc.); OTHER components (Core, FastMember, Scripting,
#      TypeWrapping, BveTypes) are EXCLUDED. Reparse points excluded at file AND parent-dir level;
#      relative hierarchy preserved; each file recorded by relative name / size / SHA and verified
#      against its copy (NOT a blind recursive whole-copy). Reject if 0 files matched. ----
if (-not (Test-Path -LiteralPath $ResourcesDir)) { Fail "ResourcesDir missing: $ResourcesDir" }
$resFull = (Resolve-Path -LiteralPath $ResourcesDir).Path
$resDstRoot = Join-Path $build 'Resources'
# Exclude any file whose own path OR any ancestor directory under $resFull is a reparse point.
function Test-UnderReparse([string]$path, [string]$root) {
    $cur = $path
    while ($true) {
        $item = Get-Item -LiteralPath $cur -Force -ErrorAction SilentlyContinue
        if ($null -eq $item) { return $true }
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $true }
        if ($cur.Equals($root, [StringComparison]::OrdinalIgnoreCase)) { return $false }
        $parent = Split-Path -Parent $cur
        if ([string]::IsNullOrEmpty($parent) -or $parent.Length -ge $cur.Length) { return $false }
        $cur = $parent
    }
}
$allResx = @(Get-ChildItem -LiteralPath $resFull -Recurse -File -Filter '*.resx' | Sort-Object FullName)
# Keep only .resx whose FIRST relative path segment is a selected component; exclude the rest.
$resEnum = @($allResx | Where-Object {
    $relFirst = $_.FullName.Substring($resFull.Length + 1).Split('\')[0]
    ($ResxComponents -contains $relFirst) -and (-not (Test-UnderReparse $_.FullName $resFull))
})
$excludedResx = @($allResx | Where-Object {
    $relFirst = $_.FullName.Substring($resFull.Length + 1).Split('\')[0]
    -not ($ResxComponents -contains $relFirst)
})
if ($resEnum.Count -eq 0) { Fail "Resources: 0 .resx files matched for components [$($ResxComponents -join ',')] after reparse-point exclusion under $resFull" }
$resManifest = New-Object System.Collections.ArrayList
$resDst = Join-Path $WorkDir 'resources-copies.csv'
foreach ($f in $resEnum) {
    $rel = $f.FullName.Substring($resFull.Length + 1)
    $dst = Join-Path $resDstRoot $rel
    $dstDir = Split-Path -Parent $dst
    if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
    Copy-Item -LiteralPath $f.FullName -Destination $dst -Force
    $srcSha = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash
    $dstSha = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
    if ($srcSha -ne $dstSha) { Fail "Resources copy SHA mismatch: $rel" }
    [void]$resManifest.Add([pscustomobject]@{ Rel = $rel; Bytes = $f.Length; Sha256 = $srcSha; CopyMatch = $true })
}
$resManifest | Export-Csv -LiteralPath $resDst -NoTypeInformation -Encoding UTF8
Info ("Resources: copied {0} .resx under component(s) [{1}]; excluded {2} .resx from other components; reparse points excluded at file+dir level; per-file SHA verified; hierarchy preserved" -f $resEnum.Count, ($ResxComponents -join ','), $excludedResx.Count)

# ---- fake-version BVE stand-ins (trivial generated stubs; System.Reflection-qualified attribute) ----
$stubSrc = Join-Path $WorkDir 'stub-src'
New-Item -ItemType Directory -Path $stubSrc -Force | Out-Null
$stubMap = [ordered]@{
    '40' = '4.0.0.0'; '57' = '5.7.0.0'; '58' = '5.8.0.0'; '59' = '5.9.0.0'
    '60' = '6.0.0.0'; '61' = '6.1.0.0'; '70' = '7.0.0.0'
}
function New-Stub([string]$name, [string]$version) {
    $cs = Join-Path $stubSrc ($name + '.cs')
    $dll = Join-Path $build ($name + '.dll')
    if (Test-Path -LiteralPath $dll) { Fail "stub output already exists (refusing): $dll" }
    if ($version) {
        $body = "[assembly: System.Reflection.AssemblyVersion(`"$version`")]`r`nnamespace $name { public class Marker { } }`r`n"
    } else {
        $body = "namespace $name { public class Marker { } }`r`n"
    }
    Set-Content -LiteralPath $cs -Value $body -Encoding UTF8
    & $CscExe /nologo /target:library /out:"$dll" "$cs" | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $dll)) { Fail "stub compile failed: $name" }
}
foreach ($k in $stubMap.Keys) { New-Stub ("BveFake" + $k) $stubMap[$k] }
New-Stub 'BveFakeNoVersion' $null
New-Stub 'FakeLauncher' '1.0.0.0'
New-Stub 'BveFakeEx' '2.0.50204.1'
Info 'fake stubs generated'

# ---- Probe32 / Probe64 ----
$probeSrc = Join-Path $RepoRoot 'tests\bve6-neutral\Probe.cs'
if (-not (Test-Path -LiteralPath $probeSrc)) { Fail "Probe.cs not found: $probeSrc" }
$phBuild = Join-Path $build 'BveEx.PluginHost.dll'
$probePlat = @{ 'x86' = 'Probe32.exe'; 'x64' = 'Probe64.exe' }
foreach ($plat in @('x86', 'x64')) {
    $out = Join-Path $build $probePlat[$plat]
    if (Test-Path -LiteralPath $out) { Fail "output already exists (refusing): $out" }
    & $CscExe /nologo "/platform:$plat" /optimize+ "/out:$out" "/r:$phBuild" "$probeSrc" | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail "Probe compile failed for $plat" }
}
Info 'Probe32.exe / Probe64.exe built'

# ---- DisabledHarness (x86; BridgeLoaderCore.cs UNCHANGED; no BveEX reference) ----
$coreSrc = Join-Path $RepoRoot 'src\Extension\BridgeLoaderCore.cs'
$dhSrc = Join-Path $RepoRoot 'tests\bve6-neutral\DisabledHarness.cs'
if (-not (Test-Path -LiteralPath $coreSrc)) { Fail "BridgeLoaderCore.cs not found: $coreSrc" }
if (-not (Test-Path -LiteralPath $dhSrc)) { Fail "DisabledHarness.cs not found: $dhSrc" }
$dhOut = Join-Path $build 'DisabledHarness.exe'
if (Test-Path -LiteralPath $dhOut) { Fail "output already exists (refusing): $dhOut" }
& $CscExe /nologo /platform:x86 /optimize+ "/out:$dhOut" "$coreSrc" "$dhSrc" | Out-Null
if ($LASTEXITCODE -ne 0) { Fail 'DisabledHarness compile failed' }
Info 'DisabledHarness.exe built (BridgeLoaderCore.cs unchanged, no BveEX reference)'

# ---- test58 variant: production source with ONLY the BridgeRoot expression redirected ----
$extSrcDir = Join-Path $RepoRoot 'src\Extension'
$ts = Join-Path $WorkDir 'test58-src'
if (Test-Path -LiteralPath $ts) { Fail "test58-src already exists (refusing): $ts" }
New-Item -ItemType Directory -Path $ts -Force | Out-Null
foreach ($f in @('BridgeLoaderCore.cs', 'ExtensionMain.cs', 'AssemblyInfo.cs')) {
    Copy-Item -LiteralPath (Join-Path $extSrcDir $f) -Destination (Join-Path $ts $f) -Force
}
$tsMain = Join-Path $ts 'ExtensionMain.cs'
$prodMain = Join-Path $extSrcDir 'ExtensionMain.cs'
# Read the production source as EXPLICIT UTF-8 (the file is UTF-8, no BOM, LF-only, and contains
# multi-byte chars such as em-dash/arrow). Using Get-Content -Raw would decode with the system
# ANSI codepage and corrupt those chars; byte-level UTF-8 decode/encode preserves them exactly.
$utf8 = New-Object System.Text.UTF8Encoding($false)
$prodBytes = [System.IO.File]::ReadAllBytes($prodMain)
$origText = $utf8.GetString($prodBytes)
$target = 'Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData)'
$replacement = 'Environment.GetEnvironmentVariable("BVE6N_LAPP")'
if (-not $origText.Contains($target)) { Fail 'BridgeRoot LOCALAPPDATA expression not found in production ExtensionMain.cs' }
$newText = $origText.Replace($target, $replacement)
# Write as UTF-8 no-BOM; WriteAllText does not translate newlines, so the LF-only endings and the
# single replaced expression are preserved exactly (diff is exactly one line).
[System.IO.File]::WriteAllBytes($tsMain, $utf8.GetBytes($newText))

# record the single-line diff before/after (production line -> test58 line)
$prodLines = [System.IO.File]::ReadAllLines($prodMain)
$tsLines = [System.IO.File]::ReadAllLines($tsMain)
if ($prodLines.Count -ne $tsLines.Count) { Fail ("test58 line count changed (prod=" + $prodLines.Count + " test58=" + $tsLines.Count + ")") }
$diffIdx = @()
for ($i = 0; $i -lt $prodLines.Count; $i++) { if ($prodLines[$i] -cne $tsLines[$i]) { $diffIdx += $i } }
if ($diffIdx.Count -ne 1) { Fail ("test58 BridgeRoot redirect is not a single-line diff (changed lines=" + $diffIdx.Count + ")") }
$di = $diffIdx[0]
# The redirected BridgeRoot region must contain NO fallback to the production location. Verify by
# rejecting if the test58 file still references GetFolderPath / LocalApplicationData anywhere.
$fallbackHits = @($tsLines | Select-String -Pattern 'GetFolderPath|LocalApplicationData')
if ($fallbackHits.Count -ne 0) {
    Fail ("test58 BridgeRoot redirect left a fallback reference (GetFolderPath/LocalApplicationData) in " + $fallbackHits.Count + " line(s); refusing")
}
$diffRec = Join-Path $WorkDir 'test58-bridgeroot-diff.txt'
@(
    "test58 BridgeRoot redirect: single-line diff, no fallback",
    "line (0-based) = $di",
    "production: " + $prodLines[$di],
    "test58    : " + $tsLines[$di],
    "fallback-check: GetFolderPath/LocalApplicationData occurrences in test58 = 0 (verified, would have failed otherwise)"
) | Set-Content -LiteralPath $diffRec -Encoding UTF8
Info "test58 BridgeRoot redirect verified: single-line diff at line $di, no fallback (recorded in test58-bridgeroot-diff.txt)"

$tsOut = Join-Path $build 'BveResourceBridge.Extension.test58.dll'
if (Test-Path -LiteralPath $tsOut) { Fail "output already exists (refusing): $tsOut" }
& $CscExe /nologo /target:library /optimize+ "/out:$tsOut" "/r:$phBuild" "$ts\BridgeLoaderCore.cs" "$ts\ExtensionMain.cs" "$ts\AssemblyInfo.cs" | Out-Null
if ($LASTEXITCODE -ne 0) { Fail 'test58 compile failed' }
Info 'BveResourceBridge.Extension.test58.dll built'

# ---- ref58: SELF-AUTHORED independent legacy 5.8 reference (Ref58Glue.cs + public Core +
#      the SAME AssemblyInfo.cs so the base description resolves for the description check) ----
$ref58Src = Join-Path $RepoRoot 'tests\bve6-neutral\Ref58Glue.cs'
if (-not (Test-Path -LiteralPath $ref58Src)) { Fail "Ref58Glue.cs not found: $ref58Src" }
$ref58Out = Join-Path $build 'BveResourceBridge.Extension.ref58.dll'
if (Test-Path -LiteralPath $ref58Out) { Fail "output already exists (refusing): $ref58Out" }
& $CscExe /nologo /target:library /optimize+ "/out:$ref58Out" "/r:$phBuild" "$coreSrc" "$ref58Src" "$extSrcDir\AssemblyInfo.cs" | Out-Null
if ($LASTEXITCODE -ne 0) { Fail 'ref58 compile failed' }
Info 'BveResourceBridge.Extension.ref58.dll built (self-authored independent reference, same AssemblyInfo)'

# ---- write reference manifest + build summary ----
$refManifest | Export-Csv -LiteralPath (Join-Path $WorkDir 'references-manifest.csv') -NoTypeInformation -Encoding UTF8
$summary = New-Object System.Collections.ArrayList
foreach ($f in @('BveEx.PluginHost.dll', 'UnembeddedResources.dll', 'BveEx.Diagnostics.dll',
        'BveFake40.dll', 'BveFake57.dll', 'BveFake58.dll', 'BveFake59.dll', 'BveFake60.dll',
        'BveFake61.dll', 'BveFake70.dll', 'BveFakeNoVersion.dll', 'FakeLauncher.dll', 'BveFakeEx.dll',
        'Probe32.exe', 'Probe64.exe', 'DisabledHarness.exe',
        'BveResourceBridge.Extension.test58.dll', 'BveResourceBridge.Extension.ref58.dll')) {
    $p = Join-Path $build $f
    if (Test-Path -LiteralPath $p) {
        [void]$summary.Add([pscustomobject]@{ File = $f; Bytes = (Get-Item -LiteralPath $p).Length; Sha256 = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash })
    }
}
$summary | Export-Csv -LiteralPath (Join-Path $WorkDir 'build-artifacts.csv') -NoTypeInformation -Encoding UTF8
Info ("build complete: {0} artifacts under {1}" -f $summary.Count, $build)
return $true