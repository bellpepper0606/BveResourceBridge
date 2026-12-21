# ============================================================================
# bridgeops.ps1 — CLI front-end for BveBridgeCore.ps1.
#
# Called by the Inno Setup script (via ExtractTemporaryFile + Exec) and by the
# isolated test harness. ALL real logic lives in BveBridgeCore.ps1 (shared
# with tests); this file only maps CLI arguments to core functions and writes
# machine-readable output:
#
#   <OutBase>.txt  — line-oriented key=value report (Japanese human-readable):
#                    OK=0/1, PHASE=..., MSG=..., WARN=..., ERR=..., plus
#                    detection keys for the detect command.
#   <OutBase>.json — the raw result object (ConvertFrom-Json friendly).
#
# Exit code: 0 = ok, 1 = error/failure, 2 = usage error.
# NEVER writes to the registry in any mode.
#
# Usage:
#   bridgeops.ps1 -Command detect  [-UseRegistry] [-BveExRoot <p>] [-BveCandidateDirs <p1,p2>] -OutBase <path>
#   bridgeops.ps1 -Command guard                                  -OutBase <path>
#   bridgeops.ps1 -Command verify   -StagingDir <p>              -OutBase <path>
#   bridgeops.ps1 -Command prepare  -StagingDir <p> -AppDir <p> -StateDir <p> -BveExDir <p> [-Enable 0|1] [-DryRun] [-MarkerPath <p>] -OutBase <path>
#   bridgeops.ps1 -Command remove   -AppDir <p> -StateDir <p> [-KeepConfig 0|1] [-KeepLogs 0|1] [-DryRun] -OutBase <path>
#   bridgeops.ps1 -Command commit-backups  -MarkerPath <p>       -OutBase <path>
#   bridgeops.ps1 -Command restore-backups -MarkerPath <p>       -OutBase <path>
#
# commit-backups/restore-backups drive the late-failure recovery: prepare
# (-MarkerPath) keeps its update-backup area + marker; the .iss commits at
# ssDone (success) or auto-restores at DeinitializeSetup (late Inno failure).
# ============================================================================
param(
    [Parameter(Mandatory)][ValidateSet('detect', 'guard', 'verify', 'prepare', 'remove', 'commit-backups', 'restore-backups')]
    [string]$Command,
    [switch]$UseRegistry,
    [switch]$SkipWellKnown,
    [string]$BveExRoot,
    [string]$BveCandidateDirs,
    [string]$StagingDir,
    [string]$AppDir,
    [string]$BveExDir,
    [string]$StateDir,
    [string]$Enable = '1',
    [string]$KeepConfig = '1',
    [string]$KeepLogs = '1',
    [switch]$DryRun,
    [string]$MarkerPath,
    [string]$AttemptToken,
    [Parameter(Mandatory)][string]$OutBase
)

$ErrorActionPreference = 'Stop'
# Inno Setup captures our stdout with the system ANSI code page (ExecAndLogOutput
# -> Log). Encoding stdout the same way keeps the install log readable (no
# mojibake). The machine-readable report files stay UTF-8 WITH BOM regardless.
try { [Console]::OutputEncoding = [System.Text.Encoding]::Default } catch { }
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
# Core module: same directory (Inno deploys both to {app}\tools) or ..\lib (repo layout).
$corePath = Join-Path $scriptDir 'BveBridgeCore.ps1'
if (-not (Test-Path -LiteralPath $corePath -PathType Leaf)) {
    $corePath = Join-Path $scriptDir '..\lib\BveBridgeCore.ps1'
}
. (Resolve-Path -LiteralPath $corePath)

# Inno Setup extracts embedded files FLAT into {tmp} (ExtractTemporaryFile keeps
# source file names only). The core contract expects the payload layout
# (package.txt at the staging root + .trex\ subdirectory). If we detect the flat
# layout, normalize it into a per-run temp tree so the CORE functions stay strict
# and this mapping is itself covered by the dummy tests.
function Resolve-StagingLayout {
    param([Parameter(Mandatory)][string]$Dir)
    $pkg = Join-Path $Dir 'package.txt'
    $flat = (Test-Path -LiteralPath $pkg -PathType Leaf) -and
            (-not (Test-Path -LiteralPath (Join-Path $Dir '.trex'))) -and
            (Test-Path -LiteralPath (Join-Path $Dir 'NvRemixBridge.exe') -PathType Leaf)
    if (-not $flat) { return $Dir }
    $norm = Join-Path ([System.IO.Path]::GetTempPath()) ('bridge-stage-' + $PID + '-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    New-Item -ItemType Directory -Path (Join-Path $norm '.trex') -Force | Out-Null
    foreach ($f in @('package.txt', 'BveResourceBridge.x86.dll', 'BveResourceBridge.Extension.dll')) {
        if (Test-Path -LiteralPath (Join-Path $Dir $f) -PathType Leaf) {
            Copy-Item -LiteralPath (Join-Path $Dir $f) -Destination $norm -Force
        }
    }
    foreach ($f in @('NvRemixBridge.exe', 'bridge.conf')) {
        if (Test-Path -LiteralPath (Join-Path $Dir $f) -PathType Leaf) {
            Copy-Item -LiteralPath (Join-Path $Dir $f) -Destination (Join-Path $norm '.trex') -Force
        }
    }
    # Helper scripts ride along in the normalized tree too.
    foreach ($f in @('bridgeops.ps1', 'BveBridgeCore.ps1')) {
        if (Test-Path -LiteralPath (Join-Path $Dir $f) -PathType Leaf) {
            Copy-Item -LiteralPath (Join-Path $Dir $f) -Destination $norm -Force
        }
    }
    # The license set is VARIABLE and driven SOLELY by licenses-list.txt (the
    # single source of truth). Copy the list itself, then — through the SAME
    # strict validator the installer uses (Read-LicenseListStrict, dot-sourced
    # from BveBridgeCore.ps1 above) — every genuine license file it names, so
    # Invoke-PrepareInstall finds them in StagingDir. Before EACH copy we
    # re-confirm the entry is a real license (simple basename, rel a single
    # element directly under licenses\, basename/rel correspondence) and that it
    # is NOT a helper/payload file (the flat stage holds all of these side by
    # side, so a colliding basename must never be copied as a license).
    $licListSrc = Join-Path $Dir 'licenses-list.txt'
    if (Test-Path -LiteralPath $licListSrc -PathType Leaf) {
        Copy-Item -LiteralPath $licListSrc -Destination $norm -Force
        $nonLicenseBases = @('bridgeops.ps1','BveBridgeCore.ps1','licenses-list.txt','package.txt','BveResourceBridge.x86.dll','BveResourceBridge.Extension.dll','NvRemixBridge.exe','bridge.conf')
        $licNormEntries = Read-LicenseListStrict -Path $licListSrc
        if ($licNormEntries) {
            foreach ($e in $licNormEntries) {
                $base = $e.basename
                if (-not $base -or ($base.IndexOf('\') -ge 0) -or ($base.IndexOf('/') -ge 0)) { continue }
                if (-not (Test-LicenseRelDirectChild $e.rel)) { continue }
                if ([System.IO.Path]::GetFileName($e.rel) -ine $base) { continue }
                if ($nonLicenseBases -contains $base) { continue }
                $lsrc = Join-Path $Dir $base
                if (Test-Path -LiteralPath $lsrc -PathType Leaf) {
                    Copy-Item -LiteralPath $lsrc -Destination $norm -Force
                }
            }
        }
    }
    return $norm
}

function Write-Report {
    param([string]$Base, [object]$Report, [hashtable]$Extra = $null)
    $lines = @()
    $ok = if ($Report.Ok) { '1' } else { '0' }
    $lines += ('OK=' + $ok)
    if ($Report.PSObject.Properties['Phase']) { $lines += ('PHASE=' + $Report.Phase) }
    foreach ($m in @($Report.Messages)) { if ($m) { $lines += ('MSG=' + $m) } }
    foreach ($w in @($Report.Warnings)) { if ($w) { $lines += ('WARN=' + $w) } }
    foreach ($e in @($Report.Errors))   { if ($e) { $lines += ('ERR=' + $e) } }
    if ($Extra) {
        foreach ($k in $Extra.Keys) { $lines += ($k + '=' + $Extra[$k]) }
    }
    [System.IO.File]::WriteAllLines($Base + '.txt', $lines, (New-Object System.Text.UTF8Encoding($true)))
    [System.IO.File]::WriteAllText($Base + '.json', ($Report | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($true)))
    # Also print to stdout: the Inno script captures it via ExecAndLogOutput.
    foreach ($l in $lines) { Write-Output $l }
}

function Test-BackupRootTrusted {
    <#  A backup root is TRUSTED only when it is a directory directly under the
        system temp path whose leaf name starts with 'bridge-update-backup-'.
        commit/restore REFUSE any other root (2: never Recurse-
        delete an arbitrary path taken from a marker). #>
    param([string]$Root)
    if (-not $Root) { return $false }
    try {
        $rootFull = [System.IO.Path]::GetFullPath($Root)
        $tempFull = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
        if (-not (Test-PathUnderRoot -Root $tempFull -Path $rootFull)) { return $false }
        $name = [System.IO.Path]::GetFileName($rootFull)
        if (-not $name.StartsWith('bridge-update-backup-')) { return $false }
        if (-not (Test-Path -LiteralPath $rootFull -PathType Container)) { return $false }
        return $true
    } catch { return $false }
}

$exitCode = 0
try {
    switch ($Command) {
        'detect' {
            $cands = @()
            if ($BveCandidateDirs) { $cands = $BveCandidateDirs -split ';' | Where-Object { $_ } }
            $det = Get-BveDetection -BveCandidateDirs $cands -BveExRoot $BveExRoot `
                -UseRegistryProbe:$UseRegistry -SkipWellKnown:$SkipWellKnown
            $extra = @{
                BVE_FOUND          = if ($det.BveFound) { '1' } else { '0' }
                BVE_DIR            = [string]$det.BveDir
                BVE_VERSION        = [string]$det.BveVersionString
                BVE_VERIFIED       = if ($det.BveVersionVerified) { '1' } else { '0' }
                BVEEX_FOUND        = if ($det.BveExFound) { '1' } else { '0' }
                BVEEX_ROOT         = [string]$det.BveExRoot
                BVEEX_VERSION      = [string]$det.BveExVersion
                BVEEX_EXTENSIONS   = [string]$det.BveExExtensionsDir
            }
            Write-Report -Base $OutBase -Report ([pscustomobject]@{ Ok = $true; Phase = 'detect'; Messages = $det.Messages; Warnings = $det.Warnings; Errors = @() }) -Extra $extra
            if (-not $det.BveExFound) { $exitCode = 1 }   # BveEX required for install; caller decides messaging
        }
        'guard' {
            $g = Test-NoBveRunning
            Write-Report -Base $OutBase -Report ([pscustomobject]@{ Ok = $g.Ok; Phase = 'guard'; Messages = @(); Warnings = @(); Errors = $(if ($g.Ok) { @() } else { @($g.Message) }) })
            if (-not $g.Ok) { $exitCode = 1 }
        }
        'verify' {
            if (-not $StagingDir) { throw 'verify: -StagingDir required' }
            $norm = Resolve-StagingLayout -Dir $StagingDir
            try {
                $integ = Test-PairIntegrity -StagingDir $norm
            } finally {
                if ($norm -ne $StagingDir) { Remove-Item -LiteralPath $norm -Recurse -Force -ErrorAction SilentlyContinue }
            }
            Write-Report -Base $OutBase -Report ([pscustomobject]@{ Ok = $integ.Ok; Phase = 'verify'; Messages = @(); Warnings = @(); Errors = $integ.Errors }) `
                -Extra @{ PAIRID = [string]$integ.PairId; VERSION = [string]$integ.Version }
            if (-not $integ.Ok) { $exitCode = 1 }
        }
        'prepare' {
            foreach ($req in @('StagingDir', 'AppDir', 'StateDir', 'BveExDir')) {
                if (-not (Get-Variable -Name $req -ValueOnly)) { throw ('prepare: -' + $req + ' required') }
            }
            $norm = Resolve-StagingLayout -Dir $StagingDir
            try {
                # -RetainBackups only when the caller (the .iss) supplies a marker
                # path: the backup area is then committed at ssDone (success) or
                # consumed by DeinitializeSetup auto-restore on a late Inno failure
                # (成功前にバックアップ破棄しない). Splatting avoids
                # switch-argument parsing ambiguity.
                $pp = @{
                    StagingDir  = $norm
                    AppDir      = $AppDir
                    StateDir    = $StateDir
                    BveExDir    = $BveExDir
                    EnableBridge = ($Enable -eq '1')
                    DryRun      = [bool]$DryRun
                }
                if ($MarkerPath) { $pp['RetainBackups'] = $true; $pp['MarkerPath'] = $MarkerPath; if ($AttemptToken) { $pp['AttemptToken'] = $AttemptToken } }
                $rep = Invoke-PrepareInstall @pp
            } finally {
                if ($norm -ne $StagingDir) { Remove-Item -LiteralPath $norm -Recurse -Force -ErrorAction SilentlyContinue }
            }
            Write-Report -Base $OutBase -Report $rep
            if (-not $rep.Ok) { $exitCode = 1 }
        }
        'remove' {
            foreach ($req in @('AppDir', 'StateDir')) {
                if (-not (Get-Variable -Name $req -ValueOnly)) { throw ('remove: -' + $req + ' required') }
            }
            $rep = Invoke-RemoveInstall -AppDir $AppDir -StateDir $StateDir `
                -KeepConfig:($KeepConfig -eq '1') -KeepLogs:($KeepLogs -eq '1') -DryRun:$DryRun
            Write-Report -Base $OutBase -Report $rep
            if (-not $rep.Ok) { $exitCode = 1 }
        }
        'commit-backups' {
            # Success confirmation (called by the .iss at ssDone): discard the
            # pending update-backup area + marker. SAFETY (2):
            # act ONLY on THIS run's marker (token match) and ONLY on a trusted
            # root (system temp + 'bridge-update-backup-' prefix). A foreign or
            # untrusted marker is never committed/deleted.
            if (-not $MarkerPath) { throw 'commit-backups: -MarkerPath required' }
            $msgs = @(); $errs = @()
            $marker = Read-UpdateBackupMarker -MarkerPath $MarkerPath
            if ($null -eq $marker) {
                $msgs += 'マーカーがありません（既に確定済みまたは未保持）。'
            } elseif ($AttemptToken -and ($marker.Token -ne $AttemptToken)) {
                $msgs += 'マーカーは別試行のものであるため確定をスキップしました（トークン不一致）。'
            } elseif (-not (Test-BackupRootTrusted $marker.Root)) {
                $errs += 'マーカーのバックアップルートが信頼できる場所（システム一時＋bridge-update-backup-*）にありません（拒否）。'
            } else {
                if (Test-Path -LiteralPath $marker.Root) {
                    Remove-Item -LiteralPath $marker.Root -Recurse -Force -ErrorAction SilentlyContinue
                    $msgs += ('更新バックアップを破棄しました（成功確定）: ' + $marker.Root)
                }
                Remove-Item -LiteralPath $MarkerPath -Force -ErrorAction SilentlyContinue
            }
            Write-Report -Base $OutBase -Report ([pscustomobject]@{ Ok = ($errs.Count -eq 0); Phase = 'commit-backups'; Messages = $msgs; Warnings = @(); Errors = $errs })
            if ($errs.Count -gt 0) { $exitCode = 1 }
        }
        'restore-backups' {
            # Failure auto-restore (called by the .iss at DeinitializeSetup when
            # the install did NOT reach ssDone). SAFETY (2):
            # act ONLY on THIS run's marker (token match) and ONLY on a trusted
            # root; the map's paths are validated inside Restore-UpdateBackupFromMap.
            # The backup area is kept unless the restore fully succeeded.
            if (-not $MarkerPath) { throw 'restore-backups: -MarkerPath required' }
            $msgs = @(); $errs = @()
            $marker = Read-UpdateBackupMarker -MarkerPath $MarkerPath
            if ($null -eq $marker) {
                $msgs += 'マーカーがありません（復元対象なし）。'
            } elseif ($AttemptToken -and ($marker.Token -ne $AttemptToken)) {
                $msgs += 'マーカーは別試行のものであるため復元をスキップしました（トークン不一致）。他試行の領域には触れません。'
            } elseif (-not (Test-BackupRootTrusted $marker.Root)) {
                $errs += 'マーカーのバックアップルートが信頼できる場所（システム一時＋bridge-update-backup-*）にありません（拒否）。'
            } elseif (-not (Test-Path -LiteralPath $marker.Root)) {
                $errs += ('マーカー指先のバックアップが存在しません: ' + $marker.Root)
            } else {
                # pass THIS run's actual roots so the restore
                # scope is limited by them (not just the map's self-report). Empty
                # roots fall back to the map's AllowedRoots inside the core.
                $fails = Restore-UpdateBackupFromMap -BackupRoot $marker.Root -AppDir $AppDir -StateDir $StateDir -BveExDir $BveExDir
                if ($fails.Count -eq 0) {
                    Remove-Item -LiteralPath $marker.Root -Recurse -Force -ErrorAction SilentlyContinue
                    Remove-Item -LiteralPath $MarkerPath -Force -ErrorAction SilentlyContinue
                    $msgs += '後期失敗のため旧版バイトを復元し、バックアップを破棄しました。'
                } else {
                    $errs += ('復元に失敗したためバックアップを保持しました（手動復旧が必要）: ' + ($fails -join ' | ') + ' 場所: ' + $marker.Root)
                }
            }
            Write-Report -Base $OutBase -Report ([pscustomobject]@{ Ok = ($errs.Count -eq 0); Phase = 'restore-backups'; Messages = $msgs; Warnings = @(); Errors = $errs })
            if ($errs.Count -gt 0) { $exitCode = 1 }
        }
    }
}
catch {
    $msg = $_.Exception.Message
    [System.IO.File]::WriteAllLines($OutBase + '.txt', @('OK=0', 'PHASE=exception', ('ERR=' + $msg)), (New-Object System.Text.UTF8Encoding($true)))
    Write-Error $msg
    $exitCode = 2
}
exit $exitCode
