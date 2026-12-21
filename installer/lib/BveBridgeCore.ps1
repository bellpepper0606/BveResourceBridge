# ============================================================================
# BveBridgeCore.ps1 — BVE ResourceBridge installer/uninstaller shared core.
#
# This module contains ALL decision logic (detection, integrity verification,
# staging checks, file placement, enable-config generation, journaling /
# rollback, removal protection). The Inno Setup script and the test harness
# both call THESE SAME FUNCTIONS, so tests exercise the production code path.
#
# Hard rules (contract):
#   - NEVER writes to the registry (any mode). Registry data is only ever
#     READ in production via Get-BveDetection -RegistryEntries; tests inject
#     their own entries and never touch the real registry.
#   - NEVER deletes anything that is not recorded in the install manifest.
#     No wildcards, no recursive deletes of foreign trees.
#   - Files the user modified (hash differs from what we installed) are
#     PROTECTED: never overwritten (install) and never deleted (remove).
#   - BveEX is shared: only ONE managed DLL is added at the top level of
#     <BveEx>\2.0\Extensions. A foreign file with the same name and a
#     different hash aborts the install (never overwritten).
#   - BVE / BveEX / other extensions / user settings / logs are never touched
#     except the files this installer itself recorded.
#   - Install failure rolls back everything this run created (journal).
#
# Windows PowerShell 5.1 compatible. UTF-8 (BOM required for PS 5.1).
# ============================================================================

$script:BridgeCoreVersion = '1.0.0'

# ----------------------------------------------------------------------------
# Hashing / manifest helpers
# ----------------------------------------------------------------------------

function Get-FileSha256 {
    param([Parameter(Mandatory)][string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        try { return ([BitConverter]::ToString($sha.ComputeHash($stream)) -replace '-', '').ToUpperInvariant() }
        finally { $stream.Dispose() }
    } finally { $sha.Dispose() }
}

# Parses the "Key=Value" manifest format used by package.txt / config.txt
# (same parser contract as BridgeLoaderCore.ParseKeyValueManifest: '#'
# comments, first '=' splits, keys case-insensitive, values trimmed).
function Read-KeyValManifest {
    param([Parameter(Mandatory)][string]$Path)
    $kv = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($rawLine in [System.IO.File]::ReadAllLines($Path)) {
        $line = $rawLine.Trim()
        if ($line.Length -eq 0 -or $line.StartsWith('#')) { continue }
        $eq = $line.IndexOf('=')
        if ($eq -le 0) { continue }
        $key = $line.Substring(0, $eq).Trim()
        $value = $line.Substring($eq + 1).Trim()
        if ($key.Length -gt 0) { $kv[$key] = $value }
    }
    return $kv
}

function Test-PathIsAscii {
    param([string]$Text)
    if ($null -eq $Text) { return $true }
    foreach ($ch in $Text.ToCharArray()) { if ([int]$ch -gt 127) { return $false } }
    return $true
}

# ----------------------------------------------------------------------------
# Detection (read-only). In tests, inject registry entries and candidate dirs;
# never enable real registry probing unless -UseRegistryProbe is passed.
# ----------------------------------------------------------------------------

function Test-BveVersion58 {
    <#
      Supported target: BVE 5.8 (major 5 AND minor 8), per the project spec.
      Accepts '5.8', '5.8.x', '5.8.x.y' etc. Rejects everything else.
    #>
    param([string]$VersionString)
    if ([string]::IsNullOrWhiteSpace($VersionString)) { return $false }
    $parts = $VersionString.Trim().Split('.')
    if ($parts.Count -lt 2) { return $false }
    $major = 0; $minor = 0
    if (-not [int]::TryParse($parts[0], [ref]$major)) { return $false }
    if (-not [int]::TryParse($parts[1], [ref]$minor)) { return $false }
    return ($major -eq 5 -and $minor -eq 8)
}

function Get-BveDetection {
    param(
        [string[]]$BveCandidateDirs = @(),          # extra candidate BVE install dirs
        [string]$BveExRoot,                         # override BveEX root
        [System.Collections.IDictionary]$RegistryEntries,  # injected read-only entries: @{Name;InstallLocation;DisplayVersion}
        [switch]$UseRegistryProbe,                  # production only: read HKLM/HKCU uninstall keys (READ-ONLY)
        [switch]$SkipWellKnown,                    # tests only: do not probe real well-known install locations
        [switch]$SkipVersionProbe
    )

    $msgs = New-Object 'System.Collections.Generic.List[string]'
    $warns = New-Object 'System.Collections.Generic.List[string]'
    $result = [pscustomobject]@{
        BveFound = $false; BveDir = $null; BveVersionString = $null; BveVersionVerified = $false
        BveExFound = $false; BveExRoot = $null; BveExVersion = $null; BveExExtensionsDir = $null
        Messages = $msgs; Warnings = $warns
    }

    # ---- BVE 5.x detection ----
    $candidates = New-Object 'System.Collections.Generic.List[string]'
    foreach ($e in @($RegistryEntries)) {
        if ($null -ne $e -and $e.Name -match '(?i)bve' -and $e.InstallLocation) { $candidates.Add([string]$e.InstallLocation) }
    }
    foreach ($d in $BveCandidateDirs) { if ($d) { $candidates.Add($d) } }
    # Well-known locations (this project's measured reference: mackoy BveTs5).
    # Tests pass -SkipWellKnown so real installs on the host are never probed.
    if (-not $SkipWellKnown) {
        $candidates.Add('C:\Program Files (x86)\mackoy\BveTs5')
        $candidates.Add('C:\Program Files\mackoy\BveTs5')
        $candidates.Add('C:\BveTs5')
    }

    if ($UseRegistryProbe) {
        # READ-ONLY probe of uninstall keys. Never writes. Failures are silent
        # (a missing key just means no entry from that hive).
        $hives = @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
            'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
        )
        foreach ($hive in $hives) {
            try {
                Get-ChildItem $hive -ErrorAction SilentlyContinue | ForEach-Object {
                    try {
                        $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
                        if ($p.DisplayName -match '(?i)bve' -and $p.InstallLocation) {
                            $candidates.Add([string]$p.InstallLocation)
                        }
                    } catch { }
                }
            } catch { }
        }
    }

    foreach ($dir in $candidates) {
        $exe = Join-Path $dir 'BveTs.exe'
        if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { continue }
        $result.BveFound = $true
        $result.BveDir = $dir
        if (-not $SkipVersionProbe) {
            try {
                $vi = (Get-Item -LiteralPath $exe).VersionInfo
                if ($vi -and $vi.FileVersion) {
                    $result.BveVersionString = [string]$vi.FileVersion
                    $result.BveVersionVerified = Test-BveVersion58 $result.BveVersionString
                }
            } catch { }
        }
        $result.Messages.Add(('BVE 5.8 を検出: {0}' -f $dir))
        if ($result.BveVersionString) {
            $result.Messages.Add(('  BveTs.exe バージョン: {0}' -f $result.BveVersionString))
            if (-not $result.BveVersionVerified) {
                $result.Warnings.Add(('BveTs.exe が 5.8 であることを確認できませんでした（{0}）。5.8 以外では bridge は介入しません。' -f $result.BveVersionString))
            }
        } else {
            $result.Warnings.Add('BveTs.exe のバージョン情報を取得できませんでした。')
        }
        break
    }
    if (-not $result.BveFound) {
        $result.Messages.Add('BVE 5 は検出されませんでした。')
        $result.Warnings.Add('BVE 5.8 が見つからない場合、bridge は動作しません。BVE 5.8 を先にインストールしてください。')
    }

    # ---- BveEX detection ----
    $bveExRoots = @()
    if ($BveExRoot) { $bveExRoots += $BveExRoot }
    if (-not $SkipWellKnown) {
        $bveExRoots += 'C:\Users\Public\Documents\BveEx'   # standard shared BveEx location
    }
    foreach ($root in $bveExRoots) {
        $hostDll = Join-Path $root '2.0\BveEx.dll'
        if (-not (Test-Path -LiteralPath $hostDll -PathType Leaf)) { continue }
        $result.BveExFound = $true
        $result.BveExRoot = $root
        $result.BveExExtensionsDir = Join-Path $root '2.0\Extensions'
        try {
            $vi = (Get-Item -LiteralPath $hostDll).VersionInfo
            if ($vi -and $vi.FileVersion) { $result.BveExVersion = [string]$vi.FileVersion }
        } catch { }
        $result.Messages.Add(('BveEX を検出: {0}' -f $root))
        if ($result.BveExVersion) { $result.Messages.Add(('  BveEx.dll バージョン: {0}' -f $result.BveExVersion)) }
        break
    }
    if (-not $result.BveExFound) {
        $result.Messages.Add('BveEX は検出されませんでした。')
        $result.Warnings.Add('BveEX が見つからない場合、拡張 DLL の設置先がありません。BveEX を先にインストールしてください（本インストーラーは BveEX 本体を同梱しません）。')
    }

    return $result
}

# ----------------------------------------------------------------------------
# Running-process guard. $GetProcesses is injectable for tests (never call
# real Get-Process in tests). Default enumerates the real process table.
# ----------------------------------------------------------------------------

function Get-BveRunningProcesses {
    param(
        [string[]]$Names = @('BveTs', 'NvRemixBridge'),
        [scriptblock]$GetProcesses
    )
    $found = @()
    if (-not $GetProcesses) {
        $GetProcesses = {
            param($n)
            @(Get-Process -Name $n -ErrorAction SilentlyContinue)
        }
    }
    foreach ($n in $Names) {
        foreach ($p in @(& $GetProcesses $n)) {
            if ($p) { $found += $p }
        }
    }
    return $found
}

function Test-NoBveRunning {
    param(
        [string[]]$Names = @('BveTs', 'NvRemixBridge'),
        [scriptblock]$GetProcesses
    )
    $running = @(Get-BveRunningProcesses -Names $Names -GetProcesses $GetProcesses)
    if ($running.Count -gt 0) {
        $desc = ($running | ForEach-Object { '{0} (PID {1})' -f $_.ProcessName, $_.Id }) -join ', '
        return [pscustomobject]@{ Ok = $false; Running = $running;
            Message = ('BVE / bridge プロセスが実行中です（{0}）。インストール・更新・撤去を行う前に BVE を終了してください。実行中のプロセスは自動的に終了しません。' -f $desc) }
    }
    return [pscustomobject]@{ Ok = $true; Running = @(); Message = $null }
}

# ----------------------------------------------------------------------------
# Filesystem helpers
# ----------------------------------------------------------------------------

# ---- Manifest path-safety (never trust arbitrary manifest paths) ----
# Known file names this installer manages. A manifest entry whose rel is not in
# these lists is rejected at removal time (defense against forged/stale manifests).
$script:KnownPayloadRels  = @('BveResourceBridge.x86.dll', '.trex\NvRemixBridge.exe', '.trex\bridge.conf', 'package.txt')
# tools\licenses-list.txt is the license list persisted at install time; the
# uninstaller reads it back to rebuild the EXACT license allow-list.
$script:KnownHelperRels   = @('tools\bridgeops.ps1', 'tools\BveBridgeCore.ps1', 'tools\licenses-list.txt')
# The license allow-list is DYNAMIC, driven by the build-generated
# licenses-list.txt persisted to {app}\tools\ at install time; removal reads it
# back (Get-PersistedLicenseAllowList) and FAILS CLOSED (protect + report,
# delete nothing) when that list is missing/unreadable. The fixed set below is a
# FALLBACK for the LEGACY fixed-4-document install only (which has no persisted
# list): those four rels, with the hashes recorded in that install's own
# manifest, are the only license documents it may ever remove.
$script:KnownLicenseRels  = @('licenses\BUNDLE-LICENSES.txt', 'licenses\bridge-queryfix4-LICENSE-MIT.txt', 'licenses\bridge-queryfix4-ThirdPartyLicenses.txt', 'licenses\Detours-LICENSE.md')
# LEGACY fixed-4 license documents with their KNOWN FIXED sha256 (verified on
# disk against the pre-list bridge-queryfix4 install). Used ONLY as the uninstall
# fallback when no trustworthy persisted licenses-list.txt exists: a manifest
# license may be removed as "old fixed-4" ONLY when its rel is one of these AND
# its recorded sha256 equals the known fixed hash below. rel lookup is
# case-insensitive; any unknown rel or wrong hash FAILS CLOSED (protect all).
$script:KnownLicenseShas = [System.Collections.Generic.Dictionary[string,string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$script:KnownLicenseShas['licenses\BUNDLE-LICENSES.txt']                     = '13BFF49840A8677B25ED2EA4FC5A4B9385FF4C52C9400D273BF73E23CC24FDB7'
$script:KnownLicenseShas['licenses\bridge-queryfix4-LICENSE-MIT.txt']        = '0796ABEB083FD473B341CEFB755837EAC78887458B0F86ACB2599A736D42A540'
$script:KnownLicenseShas['licenses\bridge-queryfix4-ThirdPartyLicenses.txt'] = '51F50CD458859A644BDD59845B65536BAA214941A6885FCF0536F362FBDF69E6'
$script:KnownLicenseShas['licenses\Detours-LICENSE.md']                      = 'F854AE8AABC0404652B48A2B3BF7F21EC174C69D73F5596934C20884EB0639EF'
# Basenames OWNED by helpers/payload/extension — a licenses-list.txt entry may
# NEVER name one of these. If it did, the file with that name in the staging
# tree would be the helper/payload body itself, and placing it as a license
# would be wrong. Read-LicenseListStrict therefore rejects the WHOLE list when
# any entry's basename is reserved here (fail closed). Case-insensitive.
$script:NonLicenseBases = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($nlb in @('bridgeops.ps1','BveBridgeCore.ps1','licenses-list.txt','package.txt','BveResourceBridge.x86.dll','BveResourceBridge.Extension.dll','NvRemixBridge.exe','bridge.conf')) { [void]$script:NonLicenseBases.Add($nlb) }
$script:KnownExtensionRel = '2.0\Extensions\BveResourceBridge.Extension.dll'
# Manifest stores payload rels APP-relative (with the 'payload\' prefix); the
# staging-relative list above is what Invoke-PrepareInstall copies from.
$script:KnownPayloadAppRels = @($script:KnownPayloadRels | ForEach-Object { 'payload\' + $_ })

function Test-RelativePathSafe {
    <#  Accepts ONLY a safe relative path: no drive, no UNC, no rooted form,
        no '..' traversal. Returns $true when safe. #>
    param([string]$Rel)
    if ([string]::IsNullOrWhiteSpace($Rel)) { return $false }
    if ($Rel -match '^[A-Za-z]:') { return $false }          # drive-qualified
    if ($Rel.StartsWith('\') -or $Rel.StartsWith('/')) { return $false }  # rooted
    if ($Rel.StartsWith('\\')) { return $false }             # UNC
    foreach ($p in ($Rel -split '[\\/]')) { if ($p -eq '..') { return $false } }
    return $true
}

function Test-NoReparseUnder {
    <#  Walk every component of $Path below $Root; reject if ANY component is a
        reparse point (symlink/junction) — such a link could point outside the
        root, so writing/deleting through it would escape the managed area. #>
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Path)
    try {
        $rootFull = [System.IO.Path]::GetFullPath($Root).TrimEnd('\')
        $cur = $Path
        while ($true) {
            if (-not (Test-Path -LiteralPath $cur)) { break }
            $item = Get-Item -LiteralPath $cur -Force -ErrorAction Stop
            if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $false }
            $curFull = [System.IO.Path]::GetFullPath($cur)
            if ($curFull.Length -le $rootFull.Length) { break }
            $parent = Split-Path -Parent $cur
            if (-not $parent -or $parent -eq $cur) { break }
            $cur = $parent
        }
        return $true
    } catch { return $false }
}

function Test-PathUnderRoot {
    <#  True when $Path resolves to a location inside $Root (ordinal, case-insensitive). #>
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Path)
    try {
        $rootFull = [System.IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
        $pathFull = [System.IO.Path]::GetFullPath($Path)
        return $pathFull.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)
    } catch { return $false }
}

function Get-InstallManifest {
    <#  Loads <AppDir>\install-manifest.json if present and parseable; else $null.
        The manifest is the ONLY ownership record; it is treated as UNTRUSTED
        input (paths/names validated separately at removal time). #>
    param([Parameter(Mandatory)][string]$AppDir)
    $manifestPath = Join-Path $AppDir 'install-manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { return $null }
    try { return ([System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json) } catch { return $null }
}

function Test-RecordedFile {
    <#  Returns the manifest record for rel+sha (payload/helper/license entries),
        or $null when the file is NOT recorded (unknown ownership). #>
    param($Manifest, [string]$Rel, [string]$Sha)
    if ($null -eq $Manifest) { return $null }
    foreach ($pf in @($Manifest.payloadFiles)) { if ($pf.rel -ieq $Rel -and $pf.sha256 -ieq $Sha) { return $pf } }
    foreach ($hf in @($Manifest.helpers))   { if ($hf.rel -ieq $Rel -and $hf.sha256 -ieq $Sha) { return $hf } }
    foreach ($lf in @($Manifest.licenses))  { if ($lf.rel -ieq $Rel -and $lf.sha256 -ieq $Sha) { return $lf } }
    return $null
}

function Test-LicenseRelDirectChild {
    <#  A license rel MUST be exactly 'licenses\<filename>' — a SINGLE element
        directly under the flat licenses\ directory (no subdirectory, no
        traversal, safe relative form). Validates the build-generated license
        list (placement) and manifest / allow-list license entries (update +
        removal), so a corrupted or forged list can never make us place or
        delete anything outside the flat licenses\ directory. #>
    param([string]$Rel)
    if (-not $Rel) { return $false }
    if (-not (Test-RelativePathSafe $Rel)) { return $false }
    $prefix = 'licenses\'
    if ($Rel.Length -le $prefix.Length) { return $false }
    if ($Rel.Substring(0, $prefix.Length) -ine $prefix) { return $false }
    $rest = $Rel.Substring($prefix.Length)
    if (-not $rest) { return $false }
    if ($rest.Contains('\') -or $rest.Contains('/')) { return $false }
    return $true
}

function Read-LicenseListStrict {
    <#  STRICT license-list reader — the SINGLE source of validation for every
        licenses-list.txt (basename <TAB> relPath <TAB> sha256 per line). Used at
        placement (staging list), update reconciliation (old persisted list),
        uninstall (allow-list) and by bridgeops staging normalization. Returns an
        array of validated entries [pscustomobject]@{ basename; rel; sha } — or
        $null when the list is missing/unreadable/empty or ANY line is invalid,
        so the caller FAILS CLOSED (protect every license, delete nothing).
        Per-line validation:
          - EXACTLY the 3 columns are present (basename/rel/sha are fields 0-2;
            a line with extra or missing columns is rejected),
          - basename is a SIMPLE file name (no path separator),
          - basename is NOT a helper/payload reserved name (NonLicenseBases),
          - rel is a SINGLE element directly under licenses\ (so a helper/payload
            rel can never qualify),
          - the basename column matches the rel's file name,
          - sha is 64 hex characters,
          - no duplicate rel entries. #>
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        $entries = @()
        $seen = @{}
        foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
            $t = $line.TrimEnd("`r")
            if (-not $t.Trim()) { continue }
            $parts = $t -split "`t"
            if ($parts.Count -ne 3) { return $null }
            $base = $parts[0].Trim(); $rel = $parts[1].Trim(); $sha = $parts[2].Trim()
            if (-not $base -or ($base.IndexOf('\') -ge 0) -or ($base.IndexOf('/') -ge 0)) { return $null }
            if ($script:NonLicenseBases.Contains($base)) { return $null }
            if ($sha -notmatch '^[0-9a-fA-F]{64}$') { return $null }
            if (-not (Test-LicenseRelDirectChild $rel)) { return $null }
            if ([System.IO.Path]::GetFileName($rel) -ine $base) { return $null }
            $key = $rel.ToLowerInvariant()
            if ($seen.ContainsKey($key)) { return $null }
            $seen[$key] = $true
            $entries += [pscustomobject]@{ basename = $base; rel = $rel; sha = $sha }
        }
        if ($entries.Count -eq 0) { return $null }
        return $entries
    } catch { return $null }
}

function Get-PersistedLicenseAllowList {
    <#  The license allow-list is DYNAMIC: read from the list persisted at
        install time ({app}\tools\licenses-list.txt) through the STRICT reader
        Read-LicenseListStrict (3 columns, simple basename, rel a single element
        directly under licenses\, basename/rel correspondence, 64-hex sha256, no
        duplicate rels). Returns a rel -> sha256 MAP of the allowed licenses (so
        the uninstaller can require the manifest's recorded sha to MATCH the
        list), or $null when the list is missing/unreadable/empty/invalid — the
        caller must then FAIL CLOSED (protect every license + report; delete
        nothing). #>
    param([Parameter(Mandatory)][string]$AppDir)
    $listPath = Join-Path $AppDir 'tools\licenses-list.txt'
    $entries = Read-LicenseListStrict -Path $listPath
    if (-not $entries) { return $null }
    $map = [System.Collections.Generic.Dictionary[string,string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($e in $entries) { $map[$e.rel] = $e.sha }
    return $map
}

function Test-PathWritable {
    param([Parameter(Mandatory)][string]$Path)
    # Directory must exist or its parent must exist; probes with a temp file we
    # immediately delete (only inside the target dir itself).
    try {
        if (-not (Test-Path -LiteralPath $Path)) {
            $parent = Split-Path -Parent $Path
            if (-not $parent -or -not (Test-Path -LiteralPath $parent)) { return $false }
        }
        $probe = Join-Path $Path ('.writetest-' + [guid]::NewGuid().ToString('N'))
        [System.IO.File]::WriteAllText($probe, 'x')
        [System.IO.File]::Delete($probe)
        return $true
    } catch { return $false }
}

# Mirrors BridgeLoaderCore.cs:309-330: the native side reads the log env var
# with ANSI APIs, so the dedicated log dir must be ASCII-only and < 240 chars.
# If unusable, the bridge ABORTS its intervention at runtime (FailedLogPath-
# Unusable). The installer reports this UP FRONT so the user is never left
# with a silently non-functional setup (e.g. non-ASCII user profile path).
function Test-LogPathConstraint {
    param([Parameter(Mandatory)][string]$LogsPath)
    $full = $LogsPath
    $ok = $true; $reasons = @()
    if ($full.Length -gt 240) { $ok = $false; $reasons += ('パスが 240 文字を超えています（{0} 文字）' -f $full.Length) }
    if (-not (Test-PathIsAscii $full)) { $ok = $false; $reasons += 'パスに ASCII 以外の文字（日本語を含む）が使われています' }
    return [pscustomobject]@{ Ok = $ok; Reason = ($reasons -join '／'); LogsPath = $full }
}

# ----------------------------------------------------------------------------
# Pair integrity: verify the staged package against its runtime manifest
# (same key contract as the loader: PairId + Sha256Client/Server/Conf/Extension).
# ----------------------------------------------------------------------------

function Test-PairIntegrity {
    param([Parameter(Mandatory)][string]$StagingDir)
    $errors = @()
    $manifestPath = Join-Path $StagingDir 'package.txt'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        return [pscustomobject]@{ Ok = $false; Errors = @('package.txt（ランタイムマニフェスト）がステージに見つかりません'); PairId = $null; Version = $null }
    }
    $kv = Read-KeyValManifest $manifestPath
    $pairId = $null; $version = $null
    if (-not $kv.ContainsKey('PairId') -or [string]::IsNullOrWhiteSpace($kv['PairId'])) { $errors += 'package.txt に PairId がありません' } else { $pairId = $kv['PairId'] }
    if ($kv.ContainsKey('Version')) { $version = $kv['Version'] }

    $fileKeys = @(
        @{ Key = 'Sha256Client';   File = 'BveResourceBridge.x86.dll' },
        @{ Key = 'Sha256Server';   File = '.trex\NvRemixBridge.exe' },
        @{ Key = 'Sha256Conf';     File = '.trex\bridge.conf' }
    )
    foreach ($fk in $fileKeys) {
        $f = Join-Path $StagingDir $fk.File
        if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { $errors += ('必須ファイルが欠落: ' + $fk.File); continue }
        if (-not $kv.ContainsKey($fk.Key)) { $errors += ('package.txt に ' + $fk.Key + ' がありません'); continue }
        $actual = Get-FileSha256 $f
        if ($actual -ne $kv[$fk.Key]) { $errors += ('ハッシュ不一致: ' + $fk.File + ' (期待 ' + $kv[$fk.Key] + ' / 実際 ' + $actual + ')') }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $StagingDir '.trex\NvRemixBridge.exe') -PathType Leaf)) {
        $errors += '不完全ペア: クライアントと .trex サーバーは同一ディレクトリ必需です'
    }
    return [pscustomobject]@{ Ok = ($errors.Count -eq 0); Errors = $errors; PairId = $pairId; Version = $version }
}

# ----------------------------------------------------------------------------
# Enable-config content (normally-off policy: loader activates only when this
# file exists AND its PairId matches the payload runtime manifest).
# NOTE: values are written WITHOUT quotes — the loader trims after '='.
# ----------------------------------------------------------------------------

function New-EnableConfigText {
    param(
        [Parameter(Mandatory)][string]$PackageDir,
        [Parameter(Mandatory)][string]$PairId
    )
    $lines = @(
        '# BveResourceBridge enable config — generated by the BVE ResourceBridge installer.',
        ('# Generated: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')),
        '# Without this file the extension stays OFF (normally-off policy).',
        '# PackageDir must be the ABSOLUTE path of the payload directory.',
        ('PackageDir=' + $PackageDir),
        ('PairId=' + $PairId)
    )
    return ($lines -join "`r`n") + "`r`n"
}

function Set-EnableConfigTextMerged {
    <#  Carry-over write (無関係な設定は無断で上書き禁止):
        keeps EVERY existing key the installer does not manage, overwrites only
        the two managed keys (PackageDir, PairId). Managed-key ownership state
        is inherited across reinstalls. #>
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][string]$PackageDir,
        [Parameter(Mandatory)][string]$PairId
    )
    $managed = @('PackageDir', 'PairId')
    $existing = @{}
    $order = @()
    if (Test-Path -LiteralPath $ConfigPath -PathType Leaf) {
        foreach ($rawLine in [System.IO.File]::ReadAllLines($ConfigPath)) {
            $line = $rawLine.Trim()
            if ($line.Length -eq 0 -or $line.StartsWith('#')) { continue }
            $eq = $line.IndexOf('=')
            if ($eq -le 0) { continue }
            $k = $line.Substring(0, $eq).Trim()
            if (-not $existing.ContainsKey($k)) { $order += $k }
            $existing[$k] = $line.Substring($eq + 1).Trim()
        }
    }
    foreach ($k in $managed) {
        if (-not $existing.ContainsKey($k)) { $order += $k }
        $existing[$k] = $null
    }
    $existing['PackageDir'] = $PackageDir
    $existing['PairId'] = $PairId
    $lines = @(
        '# BveResourceBridge enable config — managed by the BVE ResourceBridge installer.',
        ('# Updated: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')),
        '# Without this file the extension stays OFF (normally-off policy).',
        '# PackageDir must be the ABSOLUTE path of the payload directory.',
        '# Unmanaged keys below are preserved from the previous config.'
    )
    foreach ($k in $order) {
        if ($null -ne $existing[$k]) { $lines += ($k + '=' + $existing[$k]) }
    }
    return ($lines -join "`r`n") + "`r`n"
}

function Test-EnableConfigOwnershipProof {
    <# update/carry-over ground for an existing enable
        config. A config that points at the payload dir but carries a DIFFERENT
        pair may only be overwritten/merged (and possibly claimed) when the
        PREVIOUS install manifest proves it is ours. Proof = ALL of:
          (1) the manifest records this exact config path, AND
          (2) the config's current PairId equals the previously installed
              pairId (old PairId), AND
          (3) the config's PackageDir equals the previously recorded payload
              dir (old install destination).
        Without proof it is an activation conflict EVEN in the same dir — the
        caller must refuse (Enable ON) / keep untouched (Enable OFF). #>
    param(
        $PrevManifest,   # may be $null
        [string]$ConfigPath,
        $CfgPairs        # existing config keys hashtable (Read-KeyValManifest)
    )
    if (-not $PrevManifest) { return $false }
    if (-not $PrevManifest.config -or -not $PrevManifest.config.path) { return $false }
    if (-not ([System.IO.Path]::GetFullPath($PrevManifest.config.path) -ieq [System.IO.Path]::GetFullPath($ConfigPath))) { return $false }
    if (-not $CfgPairs.ContainsKey('PackageDir') -or -not $CfgPairs.ContainsKey('PairId')) { return $false }
    if (-not $PrevManifest.pairId) { return $false }
    if (-not ($CfgPairs['PairId'] -ieq $PrevManifest.pairId)) { return $false }
    if (-not $PrevManifest.payloadDir) { return $false }
    if (-not ([System.IO.Path]::GetFullPath($CfgPairs['PackageDir']) -ieq [System.IO.Path]::GetFullPath($PrevManifest.payloadDir))) { return $false }
    return $true
}

# ----------------------------------------------------------------------------
# Journal (rollback support): records everything a run creates so a failure
# mid-apply can delete exactly what this run created — nothing more.
# ----------------------------------------------------------------------------

function New-Journal {
    $l = New-Object 'System.Collections.Generic.List[object]'
    return $l
}

function Add-JournalFile { param($Journal, [string]$Path) $Journal.Add([pscustomobject]@{ Kind = 'file'; Path = $Path }) }
function Add-JournalDir  { param($Journal, [string]$Path) $Journal.Add([pscustomobject]@{ Kind = 'dir';  Path = $Path }) }

function Invoke-JournalRollback {
    param($Journal)
    # Reverse order; delete only recorded items; dirs only if empty.
    for ($i = $Journal.Count - 1; $i -ge 0; $i--) {
        $item = $Journal[$i]
        try {
            if ($item.Kind -eq 'file') {
                if (Test-Path -LiteralPath $item.Path -PathType Leaf) { [System.IO.File]::Delete($item.Path) }
            } else {
                if ((Test-Path -LiteralPath $item.Path) -and ((Get-ChildItem -LiteralPath $item.Path -Force | Measure-Object).Count -eq 0)) {
                    [System.IO.Directory]::Delete($item.Path)
                }
            }
        } catch { }
    }
}

# ----------------------------------------------------------------------------
# Update backup / restore (3): every EXISTING file that this
# run will overwrite is backed up BEFORE replacement; on any failure the old
# bytes are restored; the backup area is removed only on success (commit-on-
# success). This makes a failed UPDATE recoverable even when Inno itself fails
# late or the user cancels — the previous install's bytes come back.
# ----------------------------------------------------------------------------

function New-UpdateBackup {
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ('bridge-update-backup-' + $PID + '-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    [System.IO.Directory]::CreateDirectory($root) | Out-Null
    return [pscustomobject]@{
        Root = $root
        Entries = (New-Object 'System.Collections.Generic.List[object]')
        ConfigBackup = $null
    }
}

function Add-UpdateBackupFile {
    param($Backup, [Parameter(Mandatory)][string]$SrcPath)
    if (-not (Test-Path -LiteralPath $SrcPath -PathType Leaf)) { return }
    $name = ([guid]::NewGuid().ToString('N')) + '_' + [System.IO.Path]::GetFileName($SrcPath)
    $dst = Join-Path $Backup.Root $name
    [System.IO.File]::Copy($SrcPath, $dst, $false)
    $Backup.Entries.Add([pscustomobject]@{ Orig = $SrcPath; Backup = $dst; Sha = (Get-FileSha256 $SrcPath) })
}

function Save-UpdateBackupMap {
    <#  Persists the restore mapping into the backup area so a LATER process
        (the .iss DeinitializeSetup after a late Inno failure) can restore/undo
        without this run's memory. Sections:
          - Entries:      existing files backed up before overwrite (restore bytes)
          - ConfigOrig:   config original bytes (restore bytes)
          - Created:      files THIS run created (undo = delete, ONLY when the
                          current hash still matches what we wrote
                          item 3: 新規作成分にも後期復旧対応, 自己的作成＋同一ハッシュ)
          - AllowedRoots: roots that Orig paths must live under (undo validates,
                          map の元・先を所定パスに限定). #>
    param($Backup, $Journal, [string]$AppDir = '', [string]$StateDir = '', [string]$BveExDir = '')
    if ($null -eq $Backup) { return }
    $created = @()
    if ($Journal) {
        foreach ($item in $Journal) {
            if ($item.Kind -eq 'file' -and (Test-Path -LiteralPath $item.Path -PathType Leaf)) {
                $created += @{ Orig = $item.Path; Sha = (Get-FileSha256 $item.Path) }
            }
        }
    }
    $map = [pscustomobject]@{
        Root = $Backup.Root
        Entries = @($Backup.Entries | ForEach-Object { @{ Orig = $_.Orig; Backup = $_.Backup; Sha = $_.Sha } })
        ConfigOrig = $null
        ConfigFile = $null
        Created = $created
        AllowedRoots = @($AppDir, $StateDir, $BveExDir) | Where-Object { $_ }
    }
    if ($null -ne $Backup.ConfigBackup) {
        $map.ConfigOrig = $Backup.ConfigBackup.Orig
        # store the ORIGINAL BYTES as a file in the area (byte-exact restore)
        $cfgName = 'config-original-' + ([guid]::NewGuid().ToString('N'))
        $cfgPath = Join-Path $Backup.Root $cfgName
        [System.IO.File]::WriteAllBytes($cfgPath, $Backup.ConfigBackup.Bytes)
        $map.ConfigFile = $cfgPath
    }
    [System.IO.File]::WriteAllText((Join-Path $Backup.Root 'restore-map.json'), ($map | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
}

function Write-UpdateBackupMarker {
    <#  Marker file (stable location: StateDir) holding the backup root path and
        the ATTEMPT TOKEN of the setup run that created it. Its presence means
        "an update backup is pending commit/restore". The token lets a LATER,
        different setup run recognise a leftover marker as foreign and ignore it
        (前回残ったマーカーを別試行が勝手に復元・確定しない).
        Format: line 1 = backup root, line 2 = attempt token (may be empty). #>
    param([Parameter(Mandatory)][string]$MarkerPath, [Parameter(Mandatory)][string]$BackupRoot, [string]$AttemptToken = '')
    $content = $BackupRoot
    if ($AttemptToken) { $content = $BackupRoot + "`r`n" + $AttemptToken }
    [System.IO.File]::WriteAllText($MarkerPath, $content, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-UpdateBackupMarker {
    <#  Returns @{ Root = ...; Token = ... } from a marker file, or $null. #>
    param([Parameter(Mandatory)][string]$MarkerPath)
    if (-not (Test-Path -LiteralPath $MarkerPath -PathType Leaf)) { return $null }
    $lines = [System.IO.File]::ReadAllText($MarkerPath) -split "`r?`n"
    return [pscustomobject]@{ Root = $lines[0].Trim(); Token = $(if ($lines.Count -ge 2) { $lines[1].Trim() } else { '' }) }
}

function Restore-UpdateBackupFromMap {
    <#  Cross-process restore driven by <Root>\restore-map.json. Returns the
        list of failure messages (empty = full success). NEVER deletes the
        backup area on failure — the caller decides.

        Path safety (2+3): the allowed scope for restore /
        undo targets is limited by the CALLER'S ACTUAL roots (-AppDir/-StateDir/
        -BveExDir — this run's arguments), NOT merely the map's self-reported
        AllowedRoots. The map must still DECLARE AllowedRoots (fail CLOSED when
        missing — an unverifiable scope is refused outright). Every Backup file
        must live under Root. Entry backups are restored only when the backup
        file's hash still matches the recorded Sha (tamper check). Created-file
        undo reports out-of-scope targets and deletion failures (never swallows). #>
    param(
        [Parameter(Mandatory)][string]$BackupRoot,
        [string]$AppDir = '',
        [string]$StateDir = '',
        [string]$BveExDir = ''
    )
    $fails = @()
    $mapPath = Join-Path $BackupRoot 'restore-map.json'
    if (-not (Test-Path -LiteralPath $mapPath -PathType Leaf)) { return @('restore-map.json が見つかりません: ' + $mapPath) }
    try { $map = [System.IO.File]::ReadAllText($mapPath) | ConvertFrom-Json } catch { return @('restore-map.json 解析失敗: ' + $_.Exception.Message) }

    $rootFull = [System.IO.Path]::GetFullPath($BackupRoot)
    # Map-declared roots act as a sanity gate: fail CLOSED when missing.
    $mapRoots = @()
    if ($map.PSObject.Properties['AllowedRoots']) { $mapRoots = @($map.AllowedRoots | Where-Object { $_ }) }
    if ($mapRoots.Count -eq 0) {
        return @('restore-map.json に AllowedRoots が記録されていません（fail closed: 許可範囲を確定できず復元を拒否します）。')
    }
    # Effective allowed scope = the caller's ACTUAL roots (this run's arguments);
    # fall back to the map's roots only when no actual roots were supplied.
    $allowedRoots = @($AppDir, $StateDir, $BveExDir) | Where-Object { $_ }
    if ($allowedRoots.Count -eq 0) { $allowedRoots = $mapRoots }
    $allowedFull = @($allowedRoots | ForEach-Object { [System.IO.Path]::GetFullPath([string]$_) })

    foreach ($e in @($map.Entries)) {
        try {
            $origFull = [System.IO.Path]::GetFullPath([string]$e.Orig)
            $bakFull = [System.IO.Path]::GetFullPath([string]$e.Backup)
            if (-not (Test-PathUnderRoot -Root $rootFull -Path $bakFull)) { $fails += ('バックアップ元が領域外のため拒否: ' + $e.Backup); continue }
            $under = $false
            foreach ($ar in $allowedFull) { if (Test-PathUnderRoot -Root $ar -Path $origFull) { $under = $true; break } }
            if (-not $under) { $fails += ('復元先が所定パス外のため拒否: ' + $e.Orig); continue }
            if (-not (Test-Path -LiteralPath $e.Backup -PathType Leaf)) { $fails += ('バックアップ元が見つかりません: ' + $e.Backup); continue }
            if ($e.PSObject.Properties['Sha'] -and $e.Sha -and ((Get-FileSha256 $bakFull) -ine [string]$e.Sha)) {
                $fails += ('バックアップのハッシュが記録と一致しないため拒否（改ざれの疑い）: ' + $e.Backup); continue
            }
            [System.IO.File]::Copy($bakFull, $origFull, $true)
        } catch { $fails += ('復元失敗: ' + $e.Orig + ' — ' + $_.Exception.Message) }
    }
    if ($map.ConfigOrig -and $map.ConfigFile) {
        try {
            $cfgOrigFull = [System.IO.Path]::GetFullPath([string]$map.ConfigOrig)
            $cfgBakFull = [System.IO.Path]::GetFullPath([string]$map.ConfigFile)
            if (-not (Test-PathUnderRoot -Root $rootFull -Path $cfgBakFull)) { $fails += ('設定バックアップが領域外のため拒否: ' + $map.ConfigFile) }
            else {
                $under = $false
                foreach ($ar in $allowedFull) { if (Test-PathUnderRoot -Root $ar -Path $cfgOrigFull) { $under = $true; break } }
                if (-not $under) { $fails += ('設定の復元先が所定パス外のため拒否: ' + $map.ConfigOrig) }
                elseif (-not (Test-Path -LiteralPath $map.ConfigFile -PathType Leaf)) { $fails += ('設定のバックアップ元が見つかりません: ' + $map.ConfigFile) }
                else { [System.IO.File]::WriteAllBytes($cfgOrigFull, [System.IO.File]::ReadAllBytes($map.ConfigFile)) }
            }
        } catch { $fails += ('設定の復元失敗: ' + $map.ConfigOrig + ' — ' + $_.Exception.Message) }
    }
    # Created files (3): undo = delete, ONLY when the path is
    # under an allowed root AND the current hash still matches what this run
    # wrote. Out-of-scope targets and deletion failures are REPORTED (not swallowed).
    foreach ($c in @($map.Created)) {
        try {
            $origFull = [System.IO.Path]::GetFullPath([string]$c.Orig)
            $under = $false
            foreach ($ar in $allowedFull) { if (Test-PathUnderRoot -Root $ar -Path $origFull) { $under = $true; break } }
            if (-not $under) { $fails += ('作成ファイルの取消し先が所定パス外のためスキップ（要確認）: ' + $c.Orig); continue }
            if ((Test-Path -LiteralPath $origFull -PathType Leaf) -and ((Get-FileSha256 $origFull) -ieq [string]$c.Sha)) {
                [System.IO.File]::Delete($origFull)
            }
        } catch { $fails += ('作成ファイルの取消し失敗: ' + $c.Orig + ' — ' + $_.Exception.Message) }
    }
    return $fails
}

function Restore-UpdateBackup {
    <#  In-memory restore (used by prepare's own failure paths). Returns the
        list of failure messages (empty = full success). #>
    param($Backup)
    $fails = @()
    if ($null -eq $Backup) { return $fails }
    foreach ($e in $Backup.Entries) {
        try {
            if (Test-Path -LiteralPath $e.Backup -PathType Leaf) { [System.IO.File]::Copy($e.Backup, $e.Orig, $true) }
            else { $fails += ('バックアップ元が見つかりません: ' + $e.Backup) }
        } catch { $fails += ('復元失敗: ' + $e.Orig + ' — ' + $_.Exception.Message) }
    }
    if ($null -ne $Backup.ConfigBackup) {
        try { [System.IO.File]::WriteAllBytes($Backup.ConfigBackup.Orig, $Backup.ConfigBackup.Bytes) }
        catch { $fails += ('設定の復元失敗: ' + $Backup.ConfigBackup.Orig + ' — ' + $_.Exception.Message) }
    }
    return $fails
}

function Invoke-PrepareUndo {
    <#  Undo a failed prepare: restore backed-up bytes FIRST; only discard the
        backup area when the restore fully succeeded (復元失敗を
        握りつぶしてバックアップを消さない); then delete what this run created. #>
    param($Backup, $Journal, $Report)
    $fails = Restore-UpdateBackup $Backup
    if ($fails.Count -eq 0) {
        Remove-UpdateBackup $Backup
    } else {
        $Report.Warnings += ('復元に失敗したためバックアップを保持しました（手動復旧が必要）: ' + ($fails -join ' | ') + ' 場所: ' + $Backup.Root)
    }
    Invoke-JournalRollback $Journal
}

function Remove-UpdateBackup {
    param($Backup)
    if ($null -eq $Backup) { return }
    try {
        if (Test-Path -LiteralPath $Backup.Root) { Remove-Item -LiteralPath $Backup.Root -Recurse -Force -ErrorAction SilentlyContinue }
    } catch { }
}

# ----------------------------------------------------------------------------
# Prepare / install apply (single implementation shared by bridgeops and tests)
# ----------------------------------------------------------------------------

function Invoke-PrepareInstall {
    param(
        [Parameter(Mandatory)][string]$StagingDir,   # extracted package (package.txt + payload files + extension dll)
        [Parameter(Mandatory)][string]$AppDir,       # per-user install dir ({app}); payload goes to <AppDir>\payload
        [Parameter(Mandatory)][string]$StateDir,     # %LOCALAPPDATA%\BveResourceBridge (config.txt + logs)
        [Parameter(Mandatory)][string]$BveExDir,     # detected BveEX root (must contain 2.0\BveEx.dll)
        [bool]$EnableBridge = $true,
        [scriptblock]$GetProcesses,                 # injectable process probe (tests)
        [switch]$DryRun,
        [switch]$RetainBackups,                     # CLI/installer: keep the backup area for ssDone commit / DeinitializeSetup restore
        [string]$MarkerPath,                        # where to write the pending-backup marker (with -RetainBackups)
        [string]$AttemptToken = ''                  # per-setup-run token embedded in the marker (foreign markers ignored)
    )

    $report = [pscustomobject]@{ Ok = $false; Phase = 'init'; Messages = @(); Warnings = @(); Errors = @(); BackupRoot = $null }
    $journal = [System.Collections.Generic.List[object]]::new()

    try {
        # ---- (1) BVE-running guard: never install/update while BVE runs ----
        $report.Phase = 'guard-running'
        $guard = Test-NoBveRunning -GetProcesses $GetProcesses
        if (-not $guard.Ok) { $report.Errors += $guard.Message; return $report }

        # ---- (2) Staging integrity (hashes + PairId) BEFORE any write ----
        $report.Phase = 'integrity'
        $integ = Test-PairIntegrity -StagingDir $StagingDir
        if (-not $integ.Ok) { $report.Errors += $integ.Errors; return $report }
        $extStaged = Join-Path $StagingDir 'BveResourceBridge.Extension.dll'
        if (-not (Test-Path -LiteralPath $extStaged -PathType Leaf)) {
            $report.Errors += '拡張 DLL（BveResourceBridge.Extension.dll）がステージにありません'; return $report
        }
        $extSha = Get-FileSha256 $extStaged
        $report.Messages += ('ペア整合性を確認しました（PairId={0} Version={1}）' -f $integ.PairId, $integ.Version)

        # ---- (3) BveEX target checks ----
        $report.Phase = 'bveex-target'
        $extensionsDir = Join-Path $BveExDir '2.0\Extensions'
        if (-not (Test-Path -LiteralPath (Join-Path $BveExDir '2.0\BveEx.dll') -PathType Leaf)) {
            $report.Errors += ('BveEX ホスト（2.0\BveEx.dll）が {0} に見つかりません' -f $BveExDir); return $report
        }
        if (-not (Test-Path -LiteralPath $extensionsDir)) {
            $report.Errors += ('拡張ディレクトリ {0} が存在しません。BveEX の設置が不完全の可能性があります。' -f $extensionsDir); return $report
        }
        $extTarget = Join-Path $extensionsDir 'BveResourceBridge.Extension.dll'
        $prevManifest = Get-InstallManifest -AppDir $AppDir   # ownership record (may be $null)
        if (Test-Path -LiteralPath $extTarget -PathType Leaf) {
            $existingSha = Get-FileSha256 $extTarget
            if ($existingSha -eq $extSha) {
                # Identical content: whether we may place/claim it is decided in
                # step 6b (owned -> keep; unknown -> skip, NO ownership claim).
                $report.Warnings += '同名の拡張 DLL が既に存在します（同一ハッシュ）。配置段階で所有権を確認します。'
            } else {
                # Different content: allow ONLY when a previous install of ours
                # recorded this exact file (legit upgrade path). A file of unknown
                # ownership is never clobbered.
                $extOwned = ($null -ne $prevManifest -and $prevManifest.extension -and $prevManifest.extension.path -and
                             ([System.IO.Path]::GetFullPath($prevManifest.extension.path) -ieq [System.IO.Path]::GetFullPath($extTarget)) -and
                             ($prevManifest.extension.sha256 -ieq $existingSha))
                if (-not $extOwned) {
                    $report.Errors += ('既存の BveResourceBridge.Extension.dll が {0} にあり、ハッシュが-current と異なります。所有不明の既存ファイルを無断上書きしないためインストールを中止します。内容を確認してから再実行してください。' -f $extTarget)
                    return $report
                }
                $report.Messages += '所有済みの旧版拡張 DLL を検出（前導入の記録と一致）— 新版へ更新します。'
            }
        }
        if (-not (Test-PathWritable $extensionsDir)) {
            $report.Errors += ('拡張ディレクトリ {0} への書き込み権限がありません。管理者昇格は行いません。権限を確認するか、BveEX の設置先を変更してください。' -f $extensionsDir)
            return $report
        }

        # ---- (4) Destination + state dir checks ----
        $report.Phase = 'dest-check'
        $payloadDir = Join-Path $AppDir 'payload'
        $parentOk = $true
        $appParent = Split-Path -Parent $AppDir
        if ($AppDir -and -not (Test-Path -LiteralPath $AppDir) -and $appParent -and -not (Test-Path -LiteralPath $appParent)) { $parentOk = $false }
        if (-not $parentOk) { $report.Errors += ('インストール先の親ディレクトリが存在しません: ' + $appParent); return $report }
        if ((Test-Path -LiteralPath $AppDir) -and -not (Test-PathWritable $AppDir)) {
            $report.Errors += ('インストール先 {0} に書き込めません' -f $AppDir); return $report
        }
        $stateParent = Split-Path -Parent $StateDir
        if ($stateParent -and -not (Test-Path -LiteralPath $stateParent)) {
            $report.Errors += ('設定ディレクトリの親が存在しません: ' + $stateParent); return $report
        }

        # ---- (5) Log-path constraint (up-front warning, mirrors loader guard) ----
        $report.Phase = 'logpath-warning'
        $logsPath = Join-Path $StateDir 'logs'
        $logCheck = Test-LogPathConstraint -LogsPath $logsPath
        if (-not $logCheck.Ok) {
            $report.Warnings += ('専用ログ先が unusable（{0}）です: {1}。BVE 起動時に bridge は介入を中止します（FailedLogPathUnusable）。' -f $logCheck.Reason, $logsPath)
        }

        # ---- (5b) Config conflict pre-check (1 + 2) ----
        # Abort with NO changes, before any placement, when the existing enable
        # config is NOT verifiably ours to update:
        #   - it points at a different payload dir (or none) -> conflict, or
        #   - it points at our payload dir but a DIFFERENT pair and the previous
        #     manifest cannot prove it (config path + old PairId + old install
        #     destination) -> conflict (2: unproven = conflict even in
        #     the same dir).
        # A config at our payload with the SAME pair, or a proven different-pair
        # config, proceeds to 6c (unchanged / merge carry-over / left-existing).
        # Enable OFF always keeps the existing config untouched (no conflict).
        $configPathPre = Join-Path $StateDir 'config.txt'
        if ((Test-Path -LiteralPath $configPathPre -PathType Leaf) -and $EnableBridge) {
            $preExisting = Read-KeyValManifest $configPathPre
            $preSameDir = $preExisting.ContainsKey('PackageDir') -and
                          ([System.IO.Path]::GetFullPath($preExisting['PackageDir']) -ieq [System.IO.Path]::GetFullPath($payloadDir))
            $preConflict = $false
            if (-not $preSameDir) {
                $preConflict = $true
            } else {
                $preSamePair = $preExisting.ContainsKey('PairId') -and ($preExisting['PairId'] -ieq $integ.PairId)
                if (-not $preSamePair) {
                    if (-not (Test-EnableConfigOwnershipProof -PrevManifest $prevManifest -ConfigPath $configPathPre -CfgPairs $preExisting)) {
                        $preConflict = $true
                    }
                }
            }
            if ($preConflict) {
                $report.Phase = 'config-conflict'
                $report.Errors += ('既存の config.txt は当インストールの所有として証明できる設定ではありません（別配置先を指している、' +
                    '別ペアを指しかつ前 manifest の記録—設定パス／旧 PairId／旧導入先—が一致しない）。既定オンでも無断で上書き・所有化しないためインストールを中止しました（ファイルは変更していません）。' +
                    '内容を確認して手動で整理するか、有効化チェックをオフで再実行してください。')
                return $report
            }
        }

        if ($DryRun) {
            $report.Phase = 'dryrun-complete'
            $report.Ok = $true
            $report.Messages += '（ドライラン: 何も配置していません）'
            return $report
        }

        # ---- (6) Apply (journalled + backed up) ----
        $report.Phase = 'apply'
        $manifest = $prevManifest   # ownership record from a previous install (may be $null)
        $backup = New-UpdateBackup

        # 6a. App dir + payload copy (client + .trex beside it — invariant).
        if (-not (Test-Path -LiteralPath $AppDir)) {
            [System.IO.Directory]::CreateDirectory($AppDir) | Out-Null
            Add-JournalDir $journal $AppDir
        }
        $placedPayload = @()
        foreach ($rel in $script:KnownPayloadRels) {
            $src = Join-Path $StagingDir $rel
            $dst = Join-Path $AppDir ('payload\' + $rel)
            $dstDir = Split-Path -Parent $dst
            if (-not (Test-Path -LiteralPath $dstDir)) {
                # ensure each created dir is journalled (deepest first handled by rollback order)
                $d = $dstDir
                while ($d -and $d.Length -gt $AppDir.Length -and -not (Test-Path -LiteralPath $d)) {
                    [System.IO.Directory]::CreateDirectory($d) | Out-Null
                    Add-JournalDir $journal $d
                    $d = Split-Path -Parent $d
                }
                if (-not (Test-Path -LiteralPath $dstDir)) { [System.IO.Directory]::CreateDirectory($dstDir) | Out-Null; Add-JournalDir $journal $dstDir }
            }
            $dstExisted = Test-Path -LiteralPath $dst -PathType Leaf
            $recordRel = 'payload\' + $rel
            if ($dstExisted) {
                $dstSha = Get-FileSha256 $dst
                $srcSha = Get-FileSha256 $src
                $recorded = Test-RecordedFile -Manifest $manifest -Rel $recordRel -Sha $dstSha
                if ($dstSha -eq $srcSha) {
                    if (-not $recorded) {
                        # Identical content but NOT recorded by any of our installs:
                        # leave it untouched and claim NO ownership (
                        # 非所有は同一内容でも所有権取得禁止).
                        $report.Warnings += ('既存の同一内容ファイルは所有しないため所有権を取得せずスキップしました: ' + $dst)
                        continue
                    }
                    # owned + identical -> no-op copy keeps the ownership record.
                } else {
                    if (-not $recorded) {
                        $report.Errors += ('既存ファイルが当インストールの記録と異なり、ステージとも一致しません（保護）: {0}。上書きを中止します。' -f $dst)
                        Invoke-PrepareUndo $backup $journal $report
                        return $report
                    }
                    # Owned OLD version -> new version update: back up BEFORE
                    # replacement so a later failure can restore the old bytes.
                    Add-UpdateBackupFile $backup $dst
                }
            }
            [System.IO.File]::Copy($src, $dst, $true)
            # Only journal files THIS run created; a pre-existing (overwritten)
            # file must not be deleted by rollback — it belongs to a previous
            # install (its old bytes come back via the update backup instead).
            if (-not $dstExisted) { Add-JournalFile $journal $dst }
            $placedPayload += [pscustomobject]@{ rel = $recordRel; sha256 = (Get-FileSha256 $dst) }
        }

        # 6b. Extension DLL -> BveEX Extensions top level (ONLY this one file).
        # Ownership: overwrite/claim ONLY when a previous install recorded it
        # (legit upgrade); an existing file of unknown ownership is never claimed.
        $extExisted = Test-Path -LiteralPath $extTarget -PathType Leaf
        $extPlaced = $false
        if ($extExisted) {
            $extDstSha = Get-FileSha256 $extTarget
            $extRecorded = ($null -ne $manifest -and $manifest.extension -and $manifest.extension.path -and
                            ([System.IO.Path]::GetFullPath($manifest.extension.path) -ieq [System.IO.Path]::GetFullPath($extTarget)) -and
                            ($manifest.extension.sha256 -ieq $extDstSha))
            if ($extDstSha -eq $extSha) {
                if ($extRecorded) {
                    [System.IO.File]::Copy($extStaged, $extTarget, $true)   # no-op, keeps ownership
                    $extPlaced = $true
                } else {
                    $report.Warnings += ('既存の同一内容の拡張 DLL は所有しないため所有権を取得せずスキップしました: ' + $extTarget)
                }
            } else {
                if (-not $extRecorded) {
                    # Step (3) already refused differing unowned files; double guard.
                    $report.Errors += ('既存の拡張 DLL が当インストールの記録と異なり、ステージとも一致しません（保護）: ' + $extTarget)
                    Invoke-PrepareUndo $backup $journal $report
                    return $report
                }
                Add-UpdateBackupFile $backup $extTarget
                [System.IO.File]::Copy($extStaged, $extTarget, $true)
                $extPlaced = $true
            }
        } else {
            [System.IO.File]::Copy($extStaged, $extTarget, $true)
            Add-JournalFile $journal $extTarget
            $extPlaced = $true
        }

        # Update-reconciliation prep: confirm the PREVIOUS install's persisted
        # license list (integrity) BEFORE this run overwrites it. The old list's
        # current hash must match the record in the previous manifest's helpers
        # (tools\licenses-list.txt). A mismatch / missing / unrecorded list means
        # the old license state cannot be trusted -> PROTECT: skip the automatic
        # old-license cleanup below and report (corrupt -> protect, never delete).
        $oldLicListConfirmed = $false
        $oldLicMap = @{}
        if ($prevManifest) {
            $oldListPath = Join-Path $AppDir 'tools\licenses-list.txt'
            $oldListRecSha = $null
            foreach ($hf in @($prevManifest.helpers)) { if ($hf.rel -ieq 'tools\licenses-list.txt') { $oldListRecSha = $hf.sha256; break } }
            if (-not (Test-Path -LiteralPath $oldListPath -PathType Leaf)) {
                $report.Warnings += '前インストール記録はありますが licenses-list.txt（tools\）が見つからず旧ライセンス一覧を確定できません。旧ライセンスの自動掃除は行いません（保護）。'
            } elseif (-not $oldListRecSha) {
                $report.Warnings += '前マニフェストに licenses-list.txt（tools\）のハッシュ記録がなく確定できません。旧ライセンスの自動掃除は行いません（保護）。'
            } elseif ((Get-FileSha256 $oldListPath) -ine $oldListRecSha) {
                $report.Warnings += '前 licenses-list.txt（tools\）のハッシュが導入記録と一致せず（破損/改ざれの可能性）確定できません。旧ライセンスの自動掃除は行いません（保護）。'
            } else {
                # Integrity OK — now STRICTLY parse the old list into a rel->sha
                # map. A malformed old list (bad columns/sha/rel/duplicate) is NOT
                # trusted -> PROTECT (skip cleanup), never delete on a guess.
                $oldLicEntries = Read-LicenseListStrict -Path $oldListPath
                if (-not $oldLicEntries) {
                    $report.Warnings += '前 licenses-list.txt（tools\）の形式が不正なため旧ライセンス一覧を確定できません。旧ライセンスの自動掃除は行いません（保護）。'
                } else {
                    foreach ($e in $oldLicEntries) { $oldLicMap[$e.rel.ToLowerInvariant()] = $e.sha }
                    $oldLicListConfirmed = $true
                }
            }
        }

        # 6b2. Helpers (bridgeops.ps1 + core module + the persisted license list)
        # and license notices under {app}. The uninstaller runs AFTER {tmp} is
        # gone, so it must use these stored copies (see .iss: {app}\tools\...).
        # the license file set is VARIABLE and driven SOLELY by
        # licenses-list.txt (basename <TAB> relPath <TAB> sha256) generated at
        # build time — the single source of truth. That list is itself persisted
        # to {app}\tools\ so the uninstaller can rebuild the EXACT allow-list at
        # removal time. Staged license bytes are hash-verified against the list
        # BEFORE placement (integrity); the list is the only license origin.
        $helperMap = @(
            @{ src = 'bridgeops.ps1';     dstRel = 'tools\bridgeops.ps1' },
            @{ src = 'BveBridgeCore.ps1'; dstRel = 'tools\BveBridgeCore.ps1' },
            @{ src = 'licenses-list.txt'; dstRel = 'tools\licenses-list.txt' }
        )
        $licListPath = Join-Path $StagingDir 'licenses-list.txt'
        if (-not (Test-Path -LiteralPath $licListPath -PathType Leaf)) {
            $report.Errors += 'licenses-list.txt（ライセンス正本）がステージにありません。'
            Invoke-PrepareUndo $backup $journal $report
            return $report
        }
        # STRICT read via the single shared validator (Read-LicenseListStrict):
        # 3 columns, simple basename, rel a single element directly under
        # licenses\, basename/rel correspondence, 64-hex sha256, no duplicate
        # rels. Any malformed list aborts BEFORE anything is written.
        $licEntries = @(Read-LicenseListStrict -Path $licListPath)
        if (-not $licEntries -or $licEntries.Count -eq 0) {
            $report.Errors += 'licenses-list.txt（ライセンス正本）が不正です（3列・basename 単純ファイル名・rel は licenses\ 直下の1要素・basename/rel 対応・sha256 64桁16進・rel 重複なし・項目空不可）。'
            Invoke-PrepareUndo $backup $journal $report
            return $report
        }
        # Integrity: every listed license must be staged with a matching hash.
        foreach ($le in $licEntries) {
            $srcLic = Join-Path $StagingDir $le.basename
            if (-not (Test-Path -LiteralPath $srcLic -PathType Leaf)) {
                $report.Errors += ('ライセンス正本にあるファイルがステージにありません: ' + $le.basename)
                Invoke-PrepareUndo $backup $journal $report
                return $report
            }
            if ((Get-FileSha256 $srcLic) -ine $le.sha) {
                $report.Errors += ('ライセンスファイルのハッシュが正本一覧と一致しません: ' + $le.basename)
                Invoke-PrepareUndo $backup $journal $report
                return $report
            }
        }
        # Append the dynamic (variable-count) licenses to the placement map.
        foreach ($le in $licEntries) { $helperMap += @{ src = $le.basename; dstRel = $le.rel } }
        $helperRecords = @()
        foreach ($h in $helperMap) {
            $srcH = Join-Path $StagingDir $h.src
            if (-not (Test-Path -LiteralPath $srcH -PathType Leaf)) {
                $report.Errors += ('ステージに必須のヘルパー/ライセンスクライアントがありません: ' + $h.src)
                Invoke-PrepareUndo $backup $journal $report
                return $report
            }
            $dstH = Join-Path $AppDir $h.dstRel
            $dstDirH = Split-Path -Parent $dstH
            # Refuse to place THROUGH a reparse point (a symlink/junction would
            # let the write escape {app}). Checked BEFORE any read/backup/copy.
            if ((Test-Path -LiteralPath $dstH) -and -not (Test-NoReparseUnder -Root $AppDir -Path $dstH)) {
                $report.Errors += ('配置先の既存ファイルが reparse ポイント配下にあり配置を中止しました: ' + $h.dstRel)
                Invoke-PrepareUndo $backup $journal $report
                return $report
            }
            if ((Test-Path -LiteralPath $dstDirH) -and -not (Test-NoReparseUnder -Root $AppDir -Path $dstDirH)) {
                $report.Errors += ('配置先ディレクトリが reparse ポイント配下にあり配置を中止しました: ' + $h.dstRel)
                Invoke-PrepareUndo $backup $journal $report
                return $report
            }
            $dstHExisted = Test-Path -LiteralPath $dstH -PathType Leaf
            if ($dstHExisted) {
                $dstShaH = Get-FileSha256 $dstH
                $srcShaH = Get-FileSha256 $srcH
                $recordedH = Test-RecordedFile -Manifest $manifest -Rel $h.dstRel -Sha $dstShaH
                if ($dstShaH -eq $srcShaH) {
                    if (-not $recordedH) {
                        $report.Warnings += ('既存の同一内容ファイルは所有しないため所有権を取得せずスキップしました: ' + $dstH)
                        continue
                    }
                    [System.IO.File]::Copy($srcH, $dstH, $true)   # no-op, keeps ownership
                    $helperRecords += [pscustomobject]@{ rel = $h.dstRel; sha256 = $dstShaH }
                    continue
                } else {
                    if (-not $recordedH) {
                        $report.Errors += ('既存のヘルパー/ライセンスが当インストールの記録と異なり、ステージとも一致しません（保護）: {0}。上書きを中止します。' -f $dstH)
                        Invoke-PrepareUndo $backup $journal $report
                        return $report
                    }
                    Add-UpdateBackupFile $backup $dstH
                }
            }
            if (-not (Test-Path -LiteralPath $dstDirH)) {
                [System.IO.Directory]::CreateDirectory($dstDirH) | Out-Null
                Add-JournalDir $journal $dstDirH
            }
            [System.IO.File]::Copy($srcH, $dstH, $true)
            if (-not $dstHExisted) { Add-JournalFile $journal $dstH }
            $helperRecords += [pscustomobject]@{ rel = $h.dstRel; sha256 = (Get-FileSha256 $dstH) }
        }

        # 6b3. Update reconciliation: old OWNED license documents
        # that are NOT in the candidate bundle are cleaned up — but ONLY after
        # verifying them against the previous manifest's OFFICIAL record (rel +
        # sha256 + a safe location under {app}), and ONLY as RECOVERY targets
        # (backed up first, so a failed prepare restores them via
        # Invoke-PrepareUndo). A license that is missing, corrupt (hash changed
        # since install), has no recorded hash, or sits outside {app} is
        # PROTECTED + reported and never deleted. User modifications are kept.
        if ($prevManifest -and @($prevManifest.licenses).Count -gt 0) {
            if (-not $oldLicListConfirmed) {
                $report.Warnings += '旧ライセンス一覧を確定できないため（不存在/破損/記録なし/形式不正）、旧ライセンスの掃除は行いません（すべて保護）。'
            } else {
                $appFullPrep = [System.IO.Path]::GetFullPath($AppDir)
                $newLicRels = @($licEntries | ForEach-Object { $_.rel.ToLowerInvariant() })
                foreach ($oldLic in @($prevManifest.licenses)) {
                    if (-not $oldLic.rel) { continue }
                    $oldRelKey = $oldLic.rel.ToLowerInvariant()
                    if ($newLicRels -contains $oldRelKey) { continue }   # still bundled -> placement owns it
                    # Clean up ONLY true license entries that are ALSO recorded in
                    # the persisted OLD list: a SINGLE element directly under
                    # licenses\. A manifest entry not in the old list, pointing
                    # anywhere else, or sitting on a reparse point is NOT
                    # deletable -> protect, never delete.
                    if (-not (Test-LicenseRelDirectChild $oldLic.rel)) {
                        $report.Warnings += ('旧「ライセンス」項目が licenses\ 直下の1要素でないため保護しました（削除しません）: ' + $oldLic.rel)
                        continue
                    }
                    if (-not $oldLicMap.ContainsKey($oldRelKey)) {
                        $report.Warnings += ('旧所有ライセンスが永続旧一覧に存在しないため保護しました（削除しません）: ' + $oldLic.rel)
                        continue
                    }
                    $oldPath = Join-Path $AppDir $oldLic.rel
                    if (-not (Test-PathUnderRoot -Root $appFullPrep -Path $oldPath)) {
                        $report.Warnings += ('旧所有ライセンスが {app} の外のため保護しました（削除しません）: ' + $oldLic.rel)
                        continue
                    }
                    if (-not (Test-NoReparseUnder -Root $appFullPrep -Path $oldPath)) {
                        $report.Warnings += ('旧所有ライセンスが reparse ポイント配下にあり保護しました（削除しません）: ' + $oldLic.rel)
                        continue
                    }
                    if (-not (Test-Path -LiteralPath $oldPath -PathType Leaf)) {
                        $report.Messages += ('旧所有ライセンスは既に存在しないため掃除対象から除外しました: ' + $oldLic.rel)
                        continue
                    }
                    $oldSha = $oldLicMap[$oldRelKey]
                    if ((Get-FileSha256 $oldPath) -ine $oldSha) {
                        $report.Warnings += ('旧所有ライセンスが永続旧一覧のハッシュと一致しません（導入後に変更/破損）保護しました（削除しません）: ' + $oldLic.rel)
                        continue
                    }
                    # verified against the OLD list (present + sha match + no reparse
                    # + under {app}) + unmodified + not in candidate -> recovery
                    # target, then clean up
                    Add-UpdateBackupFile $backup $oldPath
                    if (-not $DryRun) { [System.IO.File]::Delete($oldPath) }
                    $report.Messages += ('候補にない旧所有ライセンスを掃除しました（復旧対象済み）: ' + $oldLic.rel)
                }
            }
        }

        # 6c. Enable config (normally-off policy) — merged carry-over with
        # explicit OWNERSHIP tracking (既存設定の保護が最優先).
        # Ownership is proven ONLY by a previous install manifest record whose
        # recorded hash STILL matches the file. Reinstalling must NEVER adopt a
        # user-modified config as owned; unowned configs are never deleted and
        # never silently enabled (conflict is reported instead).
        $configPath = Join-Path $StateDir 'config.txt'
        $configInfo = [pscustomobject]@{ Path = $configPath; Action = 'none'; Sha256 = $null; Owned = $false }
        if (-not (Test-Path -LiteralPath $StateDir)) {
            [System.IO.Directory]::CreateDirectory($StateDir) | Out-Null
            Add-JournalDir $journal $StateDir
        }
        # previous ownership proof (if the last manifest recorded this exact path)
        $prevCfg = $null
        if ($prevManifest -and $prevManifest.config -and $prevManifest.config.path -and
            ([System.IO.Path]::GetFullPath($prevManifest.config.path) -ieq [System.IO.Path]::GetFullPath($configPath))) { $prevCfg = $prevManifest.config }
        $prevCfgOwned = ($prevCfg -and $prevCfg.PSObject.Properties['Owned'] -and $prevCfg.Owned -and $prevCfg.sha256)

        if (Test-Path -LiteralPath $configPath -PathType Leaf) {
            $curCfgHash = Get-FileSha256 $configPath
            $existing = Read-KeyValManifest $configPath
            $sameDir = $existing.ContainsKey('PackageDir') -and
                       ([System.IO.Path]::GetFullPath($existing['PackageDir']) -ieq [System.IO.Path]::GetFullPath($payloadDir))
            $samePair = $existing.ContainsKey('PairId') -and ($existing['PairId'] -ieq $integ.PairId)
            if (-not $sameDir) {
                # The config points at a DIFFERENT payload dir (or has no
                # PackageDir) — it is NOT this install's config, or the user
                # redirected it. With Enable ON we must NOT clobber/claim it:
                # conflict -> abort with NO changes (1). The 5b
                # pre-check aborts before any placement; this is the defensive
                # net for the Enable-OFF path and any future reordering.
                if ($EnableBridge) {
                    $configInfo.Action = 'conflict'
                    $report.Errors += ('既存の config.txt は当インストールの配置先（payload）を指していません。既定オンでも無断で上書き・所有化しないためインストールを中止しました（ファイルは変更していません）。内容を確認して手動で整理するか、有効化チェックをオフで再実行してください。')
                    Invoke-PrepareUndo $backup $journal $report
                    return $report
                }
                # Enable OFF: leave it completely untouched, claim nothing.
                $configInfo.Action = 'left-existing'
                $configInfo.Sha256 = $null
                $configInfo.Owned = $false
                $report.Messages += '有効化チェックがオフのため、別配置先・不在の既存 config.txt は変更・所有しません。'
            } elseif ($samePair) {
                if ($prevCfgOwned -and ($prevCfg.sha256 -ieq $curCfgHash)) {
                    # unchanged AND our ownership proof still matches -> inherit ownership
                    $configInfo.Action = 'unchanged'
                    $configInfo.Sha256 = $curCfgHash
                    $configInfo.Owned = $true
                    $report.Messages += '既存の有効化設定はそのままです（所有記録も一致、更新の必要なし）。'
                } elseif ($prevCfgOwned) {
                    # our config, but the user changed it after install -> do NOT claim ownership
                    $configInfo.Action = 'unchanged-modified'
                    $configInfo.Sha256 = $null
                    $configInfo.Owned = $false
                    $report.Warnings += '既存の設定は導入後に変更されています。所有権は取得せず、撤去時も削除しません（保護）。'
                } else {
                    # no ownership proof at all (user-created or foreign) -> unowned
                    $configInfo.Action = 'unchanged-unowned'
                    $configInfo.Sha256 = $null
                    $configInfo.Owned = $false
                    $report.Warnings += '既存の設定は当インストールの所有ではありません（所有権を取得せず、撤去時も削除しません）。既存の衝突が疑われる場合は手動で確認してください。'
                }
            } elseif ($EnableBridge) {
                # SAME payload dir + DIFFERENT pair + Enable ON.
                # this may ONLY proceed as an update/carry-over
                # when the previous manifest PROVES the config is ours (config path
                # + old PairId + old install destination). Without that proof it is
                # an activation conflict even in the same dir -> abort (no changes).
                $provable = Test-EnableConfigOwnershipProof -PrevManifest $prevManifest -ConfigPath $configPath -CfgPairs $existing
                if (-not $provable) {
                    $configInfo.Action = 'conflict'
                    $report.Errors += ('既存の config.txt は別ペアを指しており、当インストールの設定として証明できません（前 manifest の設定パス／旧 PairId／旧導入先が不一致）。無断で上書き・所有化しないためインストールを中止しました（ファイルは変更していません）。')
                    Invoke-PrepareUndo $backup $journal $report
                    return $report
                }
                # Proven -> merged carry-over (unmanaged user keys preserved —
                # 無関係な設定は無断で上書き禁止). Keep the OLD content as ORIGINAL
                # BYTES for failure restore + an on-disk .bak (never deleted).
                $backup.ConfigBackup = [pscustomobject]@{ Orig = $configPath; Bytes = [System.IO.File]::ReadAllBytes($configPath) }
                $bak = $configPath + '.bak-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
                [System.IO.File]::Copy($configPath, $bak, $true)
                Add-JournalFile $journal $bak   # journal: on rollback remove the backup we made
                $merged = Set-EnableConfigTextMerged -ConfigPath $configPath -PackageDir $payloadDir -PairId $integ.PairId
                [System.IO.File]::WriteAllText($configPath, $merged, (New-Object System.Text.UTF8Encoding($false)))
                # config.txt existed before this run: do NOT journal it for
                # rollback deletion; its old bytes are restored via ConfigBackup
                # on failure, and the on-disk backup is never deleted on success.
                $configInfo.Action = 'replaced-backup'
                $configInfo.Sha256 = Get-FileSha256 $configPath
                # Ownership depends on whether the user changed it since install:
                #   unchanged (recorded SHA still matches) -> inherit ownership
                #   user-modified (SHA differs / never owned) -> do NOT claim, so
                #     uninstall never deletes the user's config (2).
                if ($prevCfgOwned -and ($prevCfg.sha256 -ieq $curCfgHash)) {
                    $configInfo.Owned = $true
                    $report.Messages += ('既存の設定をバックアップして引き継ぎました: ' + $bak)
                } else {
                    $configInfo.Owned = $false
                    $report.Warnings += '既存の設定は導入後に変更されています（または所有記録がありません）。所有権は取得せず、撤去時も削除しません（利用者設定を保護）。'
                }
            } else {
                # SAME payload dir + DIFFERENT pair + Enable OFF: the old config
                # enables the bridge for the OLD pair; leave it untouched.
                $configInfo.Action = 'left-existing'
                $configInfo.Sha256 = $null
                $configInfo.Owned = $false
                $report.Messages += '有効化チェックがオフのため、既存の config.txt は変更・所有しません（bridge は従来どおり動作します）。'
            }
        } elseif ($EnableBridge) {
            $newText = New-EnableConfigText -PackageDir $payloadDir -PairId $integ.PairId
            [System.IO.File]::WriteAllText($configPath, $newText, (New-Object System.Text.UTF8Encoding($false)))
            Add-JournalFile $journal $configPath
            $configInfo.Action = 'created'
            $configInfo.Sha256 = Get-FileSha256 $configPath
            $configInfo.Owned = $true
            $report.Messages += '有効化設定を作成しました: ' + $configPath
        } else {
            $configInfo.Action = 'not-created'
            $report.Messages += '有効化チェックがオフのため config.txt は作成していません（拡張は通常オフのままです）。'
        }

        # 6d. Install manifest (basis for protected removal). ONLY files this
        # run placed or that a previous install recorded are listed — unowned
        # identical files are NOT claimed. The OLD manifest is a
        # RESTORE TARGET: back it up before overwriting; journal the new one
        # for deletion only when there was no old one (a fresh install).
        $manifest = [pscustomobject]@{
            schema        = 'bve-resourcebridge-install/1'
            installedUtc  = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            pairId        = $integ.PairId
            packageVersion = $integ.Version
            appDir        = $AppDir
            payloadDir    = $payloadDir
            stateDir      = $StateDir
            bveExDir      = $BveExDir
            extension     = $null
            payloadFiles  = $placedPayload
            helpers       = @()
            licenses      = @()
            config        = $configInfo
        }
        if ($extPlaced) {
            $manifest.extension = [pscustomobject]@{ path = $extTarget; sha256 = (Get-FileSha256 $extTarget) }
        }
        foreach ($hr in $helperRecords) {
            if ($hr.rel -like 'tools\*') { $manifest.helpers += $hr } else { $manifest.licenses += $hr } }
        $manifestPath = Join-Path $AppDir 'install-manifest.json'
        $manExisted = Test-Path -LiteralPath $manifestPath -PathType Leaf
        if ($manExisted) { Add-UpdateBackupFile $backup $manifestPath }   # restore target on failure
        [System.IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
        if (-not $manExisted) { Add-JournalFile $journal $manifestPath }  # fresh: delete on rollback

        # Success path. With -RetainBackups (the CLI/installer path) the backup
        # area is NOT discarded here — it is committed by the .iss at ssDone
        # (success) or consumed by DeinitializeSetup auto-restore on a late
        # Inno failure (成功前にバックアップ破棄しない). Without
        # the switch (direct core/test use) it is discarded immediately.
        if ($RetainBackups) {
            Save-UpdateBackupMap $backup $journal $AppDir $StateDir $BveExDir
            if ($MarkerPath) { Write-UpdateBackupMarker -MarkerPath $MarkerPath -BackupRoot $backup.Root -AttemptToken $AttemptToken }
            $report.BackupRoot = $backup.Root
            $report.Messages += '更新バックアップを保持しました（インストーラーが成功確定後に破棄します）: ' + $backup.Root
        } else {
            Remove-UpdateBackup $backup
        }

        $report.Ok = $true
        $report.Phase = 'complete'
        $report.Messages += 'インストールが完了しました。'
        return $report
    }
    catch {
        # Any unexpected failure: restore backed-up bytes FIRST; only discard
        # the backup area when the restore fully succeeded (a failed restore
        # KEEPS the area for manual recovery); then delete what this run
        # created — the previous install comes back intact.
        Invoke-PrepareUndo $backup $journal $report
        # If the restore FAILED, the area is kept — persist the map + write the
        # marker so the .iss DeinitializeSetup can retry the auto-restore from
        # the persisted map. The map must exist for the retry.
        if ($RetainBackups -and $MarkerPath -and (Test-Path -LiteralPath $backup.Root)) {
            try {
                Save-UpdateBackupMap $backup $journal $AppDir $StateDir $BveExDir
                Write-UpdateBackupMarker -MarkerPath $MarkerPath -BackupRoot $backup.Root -AttemptToken $AttemptToken
            } catch { }
        }
        $report.Phase = 'failed'
        $report.Errors += ('予期しないエラーのためロールバックしました: ' + $_.Exception.Message + ' @ ' + $_.ScriptStackTrace)
        return $report
    }
}

# ----------------------------------------------------------------------------
# Removal (protected). Deletes ONLY manifest-recorded files whose current
# hash matches what we installed; user-modified files are kept + reported.
# Config / logs deletion follows the user's explicit keep/delete choice.
# ----------------------------------------------------------------------------

function Invoke-RemoveInstall {
    param(
        [Parameter(Mandatory)][string]$AppDir,
        [Parameter(Mandatory)][string]$StateDir,
        [bool]$KeepConfig = $true,
        [bool]$KeepLogs = $true,
        [scriptblock]$GetProcesses,
        [switch]$DryRun
    )

    $report = [pscustomobject]@{ Ok = $false; Phase = 'init'; Messages = @(); Removed = @(); Kept = @(); Missing = @(); Warnings = @(); Errors = @() }

    try {
        $report.Phase = 'guard-running'
        $guard = Test-NoBveRunning -GetProcesses $GetProcesses
        if (-not $guard.Ok) { $report.Errors += $guard.Message; return $report }

        $report.Phase = 'manifest'
        $manifestPath = Join-Path $AppDir 'install-manifest.json'
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
            $report.Ok = $true
            $report.Warnings += 'インストール記録（install-manifest.json）が見つかりません。当インストーラーの導入物はありません（何も削除していません）。'
            return $report
        }
        $m = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json

        # ---- Manifest schema validation (never trust arbitrary
        #      manifest paths — a forged/stale manifest must not delete files) ----
        if (-not $m.schema -or $m.schema -ne 'bve-resourcebridge-install/1') {
            $report.Errors += ('インストール記録のスキーマが不正です（' + $m.schema + '）。出所検証できないファイルの削除は拒否します。')
            return $report
        }
        $appFull = [System.IO.Path]::GetFullPath($AppDir)
        $recorded = @()

        # Payload: known names + safe relative paths + under {app} + no reparse.
        foreach ($pf in @($m.payloadFiles)) {
            if (-not $pf.rel -or -not (Test-RelativePathSafe $pf.rel)) { $report.Warnings += ('マニフェスト項目を拒否（安全でない相対パス）: ' + $pf.rel); continue }
            if ($pf.rel -notin $script:KnownPayloadAppRels)           { $report.Warnings += ('マニフェスト項目を拒否（既知のファイル名ではない）: ' + $pf.rel); continue }
            $p = Join-Path $AppDir $pf.rel
            if (-not (Test-PathUnderRoot -Root $appFull -Path $p))    { $report.Warnings += ('マニフェスト項目を拒否（{app} の外）: ' + $pf.rel); continue }
            if (-not (Test-NoReparseUnder -Root $appFull -Path $p))   { $report.Warnings += ('マニフェスト項目を拒否（reparse ポイント）: ' + $pf.rel); continue }
            $recorded += [pscustomobject]@{ path = $p; sha256 = $pf.sha256; kind = 'payload' }
        }
        foreach ($hf in @($m.helpers)) {
            if (-not $hf.rel -or -not (Test-RelativePathSafe $hf.rel)) { $report.Warnings += ('マニフェスト項目を拒否（安全でない相対パス）: ' + $hf.rel); continue }
            if ($hf.rel -notin $script:KnownHelperRels)               { $report.Warnings += ('マニフェスト項目を拒否（既知のファイル名ではない）: ' + $hf.rel); continue }
            $p = Join-Path $AppDir $hf.rel
            if (-not (Test-PathUnderRoot -Root $appFull -Path $p))    { $report.Warnings += ('マニフェスト項目を拒否（{app} の外）: ' + $hf.rel); continue }
            if (-not (Test-NoReparseUnder -Root $appFull -Path $p))   { $report.Warnings += ('マニフェスト項目を拒否（reparse ポイント）: ' + $hf.rel); continue }
            $recorded += [pscustomobject]@{ path = $p; sha256 = $hf.sha256; kind = 'helper' }
        }
        # The license allow-list is DYNAMIC — read from the list persisted at
        # install time ({app}\tools\licenses-list.txt). Its OWN hash must match
        # the record in this manifest's helpers (tools\licenses-list.txt); an
        # unrecorded or mismatched list is corrupt/tampered -> NOT trusted. When
        # no trustworthy persisted list exists, the LEGACY fixed-4-document
        # install (which has no persisted list) is the ONLY fallback: its four
        # known rels + the hashes recorded in its own manifest. Anything else
        # FAILS CLOSED (protect every license + report; delete nothing). The list
        # is read HERE during plan build, BEFORE any deletion (never removed
        # before it has been used).
        $licAllow = $null
        $licListPathR = Join-Path $AppDir 'tools\licenses-list.txt'
        $licListRecSha = $null
        foreach ($hf in @($m.helpers)) { if ($hf.rel -ieq 'tools\licenses-list.txt') { $licListRecSha = $hf.sha256; break } }
        if (Test-Path -LiteralPath $licListPathR -PathType Leaf) {
            if (-not $licListRecSha) {
                $report.Warnings += 'licenses-list.txt（tools\）は存在しますが導入記録にハッシュがないため検証できず、信頼しません。'
            } elseif ((Get-FileSha256 $licListPathR) -ine $licListRecSha) {
                $report.Warnings += '永続 licenses-list.txt（tools\）のハッシュが導入記録と一致しません（破損/改ざれ）ため、ライセンス許可リストを信頼できません。'
            } else {
                $licAllow = Get-PersistedLicenseAllowList -AppDir $AppDir
            }
        }
        if ($null -eq $licAllow) {
            # No trustworthy persisted list: the LEGACY fixed-4-document install
            # is the ONLY fallback, and ONLY when EVERY manifest license rel is one
            # of the four known legacy rels AND its recorded sha256 equals that
            # document's KNOWN FIXED hash (KnownLicenseShas). An unknown rel or a
            # wrong hash FAILS CLOSED (protect every license; delete nothing).
            $mLics = @($m.licenses)
            $allKnownOld = ($mLics.Count -gt 0)
            foreach ($mlf in $mLics) {
                if (-not $mlf.rel -or -not $mlf.sha256) { $allKnownOld = $false; break }
                if (-not $script:KnownLicenseShas.ContainsKey($mlf.rel)) { $allKnownOld = $false; break }
                if ($script:KnownLicenseShas[$mlf.rel] -ine $mlf.sha256) { $allKnownOld = $false; break }
            }
            if ($allKnownOld) {
                $licAllow = $script:KnownLicenseShas
                $report.Warnings += '信頼できる永続ライセンス一覧が無いため、旧固定4文書版の許可リスト（既知の実SHA＆名）で照合します。'
            }
        }
        if ($null -eq $licAllow) {
            $report.Warnings += 'licenses-list.txt（{app}\tools\）が無い/読めない/信頼できないためライセンス許可リストを確立できず、すべてのライセンスを保護しました（削除しません）。'
        }
        foreach ($lf in @($m.licenses)) {
            if (-not $lf.rel -or -not (Test-LicenseRelDirectChild $lf.rel)) { $report.Warnings += ('マニフェスト項目を拒否（licenses\ 直下の1要素でない/安全でない相対パス）: ' + $lf.rel); continue }
            if ($null -eq $licAllow -or -not $licAllow.ContainsKey($lf.rel)) { $report.Warnings += ('マニフェスト項目を拒否（ライセンス許可リストにない）: ' + $lf.rel); continue }
            if ($lf.sha256 -ine $licAllow[$lf.rel])                          { $report.Warnings += ('マニフェスト項目を拒否（登録shaが許可リストと不一致）: ' + $lf.rel); continue }
            $p = Join-Path $AppDir $lf.rel
            if (-not (Test-PathUnderRoot -Root $appFull -Path $p))           { $report.Warnings += ('マニフェスト項目を拒否（{app} の外）: ' + $lf.rel); continue }
            if (-not (Test-NoReparseUnder -Root $appFull -Path $p))          { $report.Warnings += ('マニフェスト項目を拒否（reparse ポイント）: ' + $lf.rel); continue }
            $recorded += [pscustomobject]@{ path = $p; sha256 = $lf.sha256; kind = 'license' }
        }

        # Extension: must sit under the recorded BveEX root with the known name.
        if ($m.extension -and $m.extension.path) {
            $extFull = $null
            try { $extFull = [System.IO.Path]::GetFullPath($m.extension.path) } catch { $extFull = $null }
            $okExt = $false
            if ($extFull -and $m.bveExDir -and (Test-Path -LiteralPath $m.bveExDir)) {
                $bveExFull = [System.IO.Path]::GetFullPath($m.bveExDir)
                $extDirFull = Join-Path $bveExFull '2.0\Extensions'
                if ((Test-PathUnderRoot -Root $extDirFull -Path $extFull) -and
                    ([System.IO.Path]::GetFileName($extFull) -ieq 'BveResourceBridge.Extension.dll') -and
                    (Test-NoReparseUnder -Root $bveExFull -Path $extFull)) { $okExt = $true }
            }
            if ($okExt) { $recorded += [pscustomobject]@{ path = $extFull; sha256 = $m.extension.sha256; kind = 'extension' } }
            else        { $report.Warnings += ('マニフェストの拡張項目を拒否（範囲外・既知名不支持・reparse）: ' + $m.extension.path) }
        }

        # Config: known name directly under StateDir; deletion requires a
        # recorded hash (設定のハッシュ欠落を修正) — a config the
        # user changed after install is KEPT even when delete was chosen.
        if ($m.config -and $m.config.path -and -not $KeepConfig) {
            $cfgFull = $null
            try { $cfgFull = [System.IO.Path]::GetFullPath($m.config.path) } catch { $cfgFull = $null }
            $expectedCfg = [System.IO.Path]::GetFullPath((Join-Path $StateDir 'config.txt'))
            $stateFull = [System.IO.Path]::GetFullPath($StateDir)
            if ($cfgFull -and ($cfgFull -ieq $expectedCfg) -and (Test-NoReparseUnder -Root $stateFull -Path $cfgFull)) {
                if ($m.config.owned -and $m.config.sha256) {
                    # OWNED by a previous install of ours AND hash recorded — the
                    # hash is re-checked in the delete loop below (user changes
                    # since install are protected). Unowned configs are NEVER
                    # deleted (既存無関係設定は取得・削除禁止).
                    $recorded += [pscustomobject]@{ path = $cfgFull; sha256 = $m.config.sha256; kind = 'config' }
                } else {
                    $report.Warnings += '既存の設定は当インストールが所有する記録がない（またはハッシュ未記録）ため削除しません。衝突が疑われる場合は手動で確認してください。'
                }
            } else {
                $report.Warnings += '設定のパスが想定外（{StateDir}\config.txt 以外）のため削除しません（保護）。'
            }
        }

        # ---- Validated recorded files: delete only when hash matches ----
        $report.Phase = 'remove-files'
        foreach ($r in $recorded) {
            if (-not (Test-Path -LiteralPath $r.path -PathType Leaf)) { $report.Missing += $r.path; continue }
            if (-not $r.sha256) {
                # No hash recorded -> provenance unverifiable -> never delete.
                $report.Kept += ('{0}（ハッシュ記録がないため保護しました）' -f $r.path)
                continue
            }
            $actual = Get-FileSha256 $r.path
            if ($actual -ne $r.sha256) {
                $report.Kept += ('{0}（利用者変更の可能性があるため保護しました）' -f $r.path)
                continue
            }
            if (-not $DryRun) { [System.IO.File]::Delete($r.path) }
            $report.Removed += $r.path
        }

        # ---- Logs (explicit user choice only; never auto-deleted) ----
        $logsDir = Join-Path $StateDir 'logs'
        if (-not $KeepLogs -and (Test-Path -LiteralPath $logsDir)) {
            if ($DryRun) { $report.Removed += ($logsDir + '\（ログ）') }
            else {
                # Delete ONLY the bridge's own log files (measured loader names:
                # bridge32.log / bridge64.log / extension-<yyyyMMdd>.log). Never
                # touch other files that may sit in the dir (sentinel test).
                foreach ($f in @(Get-ChildItem -LiteralPath $logsDir -File -Force -ErrorAction SilentlyContinue)) {
                    $isBridgeLog = ($f.Name -ieq 'bridge32.log') -or ($f.Name -ieq 'bridge64.log') -or ($f.Name -match '^extension-\d{8}\.log$')
                    if ($isBridgeLog) {
                        [System.IO.File]::Delete($f.FullName); $report.Removed += $f.FullName
                    } else {
                        $report.Kept += ('bridge ログ以外のファイルは削除していません（保護）: ' + $f.FullName)
                    }
                }
                foreach ($d in @(Get-ChildItem -LiteralPath $logsDir -Directory -Force -ErrorAction SilentlyContinue)) {
                    $report.Kept += ('ログ配下のサブディレクトリは削除していません: ' + $d.FullName)
                }
                if ((Get-ChildItem -LiteralPath $logsDir -Force | Measure-Object).Count -eq 0) {
                    [System.IO.Directory]::Delete($logsDir); $report.Removed += $logsDir
                }
            }
        }

        # ---- Manifest itself + empty dirs we created ----
        if (-not $DryRun) {
            if (Test-Path -LiteralPath $manifestPath) { [System.IO.File]::Delete($manifestPath) }
            $report.Removed += $manifestPath
            # Remove payload/helper/license dirs bottom-up if empty (recorded structure only).
            foreach ($d in @((Join-Path $AppDir 'payload\.trex'), (Join-Path $AppDir 'payload'), (Join-Path $AppDir 'tools'), (Join-Path $AppDir 'licenses'), $AppDir)) {
                if ((Test-Path -LiteralPath $d) -and ((Get-ChildItem -LiteralPath $d -Force | Measure-Object).Count -eq 0)) {
                    [System.IO.Directory]::Delete($d); $report.Removed += $d
                } elseif (Test-Path -LiteralPath $d) {
                    $report.Kept += ('内容が残っているためディレクトリは保持しました: ' + $d)
                }
            }
        }

        $report.Ok = $true
        $report.Phase = 'complete'
        $report.Messages = @('撤去が完了しました。BVE 本体・BveEX・他の拡張・既存設定には触れていません。')
        return $report
    }
    catch {
        $report.Errors += ('予期しないエラー: ' + $_.Exception.Message)
        return $report
    }
}
