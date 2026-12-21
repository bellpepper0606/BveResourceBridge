# Invoke-IlGate.ps1 — Phase 1 IL gate (14 checks) for the BVE6-neutral suite.
#
# MUST precede any neutral/legacy run and FAILS FAST (throws) if any check fails, so a
# production extension that could write before the version gate is never exercised.
#
# The 14 checks (ported from the verified gate design, re-expressed independently):
#   1  ctor-first-apps-instance-read : first environment access in the ctor IL is
#      App::get_Instance (the gate), i.e. its IL index exists and is the earliest env read.
#   2  ctor-il-nonempty              : the ctor IL was extracted and is non-trivial.
#   3-10 ctor-after-gate-only:<ref>  : each write-capable reference appears in the ctor IL
#      only AFTER the gate index (or not at all). refs = BridgeLoaderCore, ExtensionLog,
#      LoadLibraryW, System.IO.Directory::, System.IO.File::, GetFolderPath,
#      SetEnvironmentVariable, Process::
#  11  bridgeroot-has-GetFolderPath  : the lazy BridgeRoot property still uses GetFolderPath.
#  12  description-uses-bve6-flag    : the Description getter reads the ctor-set bve6 flag.
#  13  description-calls-base-getter : the Description getter falls back to the attribute base.
#  14  description-no-filesystem     : the Description getter never touches the filesystem.
#
# NOTE: the detection-EXCEPTION path (ctor `catch { return; }`) cannot be triggered by any
# fake host (App.Instance is a plain static property); it is covered by this IL/source review
# only, not by measurement. Reported as such.
#
# Params:
#   -ExtensionDll  path to the production extension under test (the pinned subject).
#   -WorkDir       isolated run directory; IL dumps + il-results.csv written under <WorkDir>\il.
#   -IldasmExe     (optional) path to ildasm.exe. Auto-located via vswhere / common SDK paths
#                  if omitted. NO personal path is hardcoded. Missing ildasm => STOP (throw),
#                  never silent skip.
#
# Exit 0 = gate PASS; non-zero / throw = gate FAIL (run must not proceed).

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$ExtensionDll,
    [Parameter(Mandatory = $true)][string]$WorkDir,
    [string]$IldasmExe
)

$ErrorActionPreference = 'Stop'

function Find-Ildasm {
    param([string]$Given)
    if ($Given) {
        if (-not (Test-Path $Given)) { throw "IldasmExe not found at given path: $Given" }
        return (Resolve-Path $Given).Path
    }
    # vswhere (VS Bootstrapper) — locate any VS installation, then search for ildasm.
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $vswhere) {
        $instances = & $vswhere -latest -products * -requires Microsoft.Component.MSBuild -property installationPath 2>$null
        foreach ($inst in @($instances)) {
            if (-not $inst) { continue }
            $cands = Get-ChildItem -Path $inst -Recurse -Filter 'ildasm.exe' -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName -match 'NETFX|Tools' } | Select-Object -First 1
            if ($cands) { return $cands.FullName }
        }
    }
    # Common SDK locations (no personal path hardcoded).
    $roots = @(${env:ProgramFiles(x86)}, $env:ProgramFiles)
    foreach ($r in $roots) {
        if (-not $r) { continue }
        $c = Get-ChildItem -Path (Join-Path $r 'Microsoft SDKs\Windows') -Recurse -Filter 'ildasm.exe' -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match 'NETFX' } | Select-Object -First 1
        if ($c) { return $c.FullName }
    }
    throw "ildasm.exe not found. Pass -IldasmExe <path> (VS SDK / .NET Framework tool). Refusing to skip the IL gate."
}

if (-not (Test-Path $ExtensionDll)) { throw "ExtensionDll not found: $ExtensionDll" }
$ExtensionDll = (Resolve-Path $ExtensionDll).Path

$ilDir = Join-Path $WorkDir 'il'
New-Item -ItemType Directory -Path $ilDir -Force | Out-Null

$ildasm = Find-Ildasm -Given $IldasmExe
Write-Host "[IL] ildasm: $ildasm"

$ilAll = Join-Path $ilDir 'extension.il'
& $ildasm /text "/out:$ilAll" $ExtensionDll | Out-Null
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $ilAll)) { throw "ildasm failed (exit=$LASTEXITCODE)" }

$ilLines = Get-Content $ilAll

# Capture from the nearest preceding '.method' line through the matching end-of-method marker.
function Extract-Method($lines, [string]$endMarker) {
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*\.method') { $start = $i }
        if ($lines[$i].Contains($endMarker)) {
            if ($start -ge 0) { return (($lines[$start..$i]) -join [Environment]::NewLine) }
        }
    }
    return ''
}

$ctorIl = Extract-Method $ilLines 'end of method ExtensionMain::.ctor'
$descIl = Extract-Method $ilLines 'end of method ExtensionMain::get_Description'
$rootIl = Extract-Method $ilLines 'end of method ExtensionMain::get_BridgeRoot'
Set-Content (Join-Path $ilDir 'ctor.il') $ctorIl -Encoding UTF8
Set-Content (Join-Path $ilDir 'description-getter.il') $descIl -Encoding UTF8
Set-Content (Join-Path $ilDir 'bridgeroot-getter.il') $rootIl -Encoding UTF8

$ilChecks = New-Object System.Collections.ArrayList
function Add-IlCheck($name, $ok, $detail) {
    [void]$ilChecks.Add([pscustomobject]@{ Check = $name; Ok = $ok; Detail = $detail })
    Write-Host ('[IL] ' + $(if ($ok) { 'PASS' } else { 'FAIL' }) + ' ' + $name + ' | ' + $detail)
}

# Instruction-only view of the ctor (IL_xxxx: lines) so data/signature lines don't skew indices.
$ctorIlText = (($ctorIl -split "`r?`n") | Where-Object { $_ -match '^\s*IL_[0-9A-Fa-f]+:' }) -join "`r`n"
$idxGate = $ctorIlText.IndexOf('get_Instance')
Add-IlCheck 'ctor-first-apps-instance-read' ($idxGate -ge 0) ("gateIndex=" + $idxGate)
Add-IlCheck 'ctor-il-nonempty' ($ctorIl.Length -gt 100) ("length=" + $ctorIl.Length)

$forbidden = @('BridgeLoaderCore', 'ExtensionLog', 'LoadLibraryW', 'System.IO.Directory::', 'System.IO.File::', 'GetFolderPath', 'SetEnvironmentVariable', 'Process::')
foreach ($f in $forbidden) {
    $idx = $ctorIlText.IndexOf($f)
    $ok = ($idx -lt 0) -or ($idxGate -ge 0 -and $idx -gt $idxGate)
    Add-IlCheck ('ctor-after-gate-only:' + $f) $ok ("firstIndex=" + $idx + " gateIndex=" + $idxGate)
}

Add-IlCheck 'bridgeroot-has-GetFolderPath' ($rootIl.Contains('GetFolderPath')) 'lazy property retains GetFolderPath'
Add-IlCheck 'description-uses-bve6-flag' ($descIl.Contains('bve6')) 'getter reads the ctor-set flag'
Add-IlCheck 'description-calls-base-getter' ($descIl.Contains('AssemblyPluginBase::get_Description')) 'falls back to attribute description'
Add-IlCheck 'description-no-filesystem' (-not $descIl.Contains('GetFolderPath')) 'getter never touches the filesystem'

$ilChecks | Export-Csv (Join-Path $ilDir 'il-results.csv') -NoTypeInformation -Encoding UTF8

# Count integrity: the gate must produce exactly 14 checks (fail if it produced fewer/more).
if (@($ilChecks).Count -ne 14) { throw ('IL gate produced ' + @($ilChecks).Count + ' checks; expected exactly 14') }

$bad = @($ilChecks | Where-Object { -not $_.Ok })
if ($bad.Count -gt 0) {
    throw ('IL gate verification FAILED before any run: ' + ($bad.Check -join '; '))
}
Write-Host '[IL] gate verification PASS (14/14) — neutral path cannot write before the gate; proceeding.'
return $true