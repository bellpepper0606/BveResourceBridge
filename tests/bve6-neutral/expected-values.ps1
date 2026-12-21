# expected-values.ps1 — static expected values for the BVE6-neutral test suite.
#
# These are INDEPENDENT fixed expectations. They are NOT read from, or derived at
# runtime from, the assembly under test (the compiled BveResourceBridge.Extension.dll).
# The base description string is transcribed verbatim from this repository's own
# src/Extension/AssemblyInfo.cs (a source file, not the test target); the BVE6 notice
# is transcribed from src/Extension/ExtensionMain.cs. Hardcoded here so the suite never
# self-scores from the real DLL.
#
# Dot-source this file: . (Join-Path $PSScriptRoot 'expected-values.ps1')

# --- Base plugin description (public src/Extension/AssemblyInfo.cs :: AssemblyDescription) ---
$script:ExpectedBaseDescription =
    'BveEX extension that loads the BveResourceBridge x86 D3D9 bridge client from an ' +
    'explicitly enabled, hash-verified package. BVE6-neutral: inert on BVE 6 and other ' +
    'unsupported hosts; normally off.'

# --- BVE6 notice (public src/Extension/ExtensionMain.cs :: Description override) ---
# Source literal: "BVE6\u3067\u306F\u4E0D\u8981\u306E\u305F\u3081\u52D5\u4F5C\u3057\u307E\u305B\u3093"
$script:ExpectedBve6Description = 'BVE6' + [char]0x3067 + [char]0x306F + [char]0x4E0D + [char]0x8981 +
    [char]0x306E + [char]0x305F + [char]0x3081 + [char]0x52D5 + [char]0x4F5C + [char]0x3057 +
    [char]0x307E + [char]0x305B + [char]0x3093   # BVE6では不要のため動作しません

# --- Codepoint helper (pure; applied to the static strings above) ---
# Produces the same "XXXX XXXX ..." hex-codepoint form the Probe emits on its
# 'description-cp=' line, so the comparison is apples-to-apples and codepage-independent.
function Get-DescriptionCodepoints([string]$s) {
    $sb = New-Object System.Text.StringBuilder
    foreach ($c in $s.ToCharArray()) {
        if ($sb.Length -gt 0) { [void]$sb.Append(' ') }
        [void]$sb.Append(([int]$c).ToString('X4'))
    }
    return $sb.ToString()
}

# Precomputed expected codepoint strings (static).
$script:ExpectedBaseCodepoints     = Get-DescriptionCodepoints $script:ExpectedBaseDescription
$script:ExpectedBve6Codepoints     = Get-DescriptionCodepoints $script:ExpectedBve6Description

# --- Legacy 5.8 x86 reference log expectations (self-authored independent reference) ---
# The legacy 5.8 path is verified against these self-authored reference markers, NOT
# against a reconstructed-original build (the pre-change source is not current source and
# is not used). Markers mirror the loader's documented log lines (BridgeLoaderCore.cs).
$script:Legacy58LogMarkers = @{
    CtorStart      = 'ctor start'
    ConfigRead     = 'config PackageDir='
    StatusDisabled = 'final status=DisabledNoConfig'
    StatusWrongExe = 'final status=FailedWrongExe'
}

# --- Neutral scenario table (public port; spec/bits/description-expectation) ---
# Desc='bve6' => expect BVE6 notice; Desc='base' => expect base description.
# No scenario is 5.8 x86 (the production extension's ACTIVE path); the runner additionally
# enforces a pre-run bit-count/spec/version guard so a 5.8-x86 case can never execute here.
$script:NeutralCases = @(
    @{ Name = 'N01-x64-bve60';     Bits = 64; Spec = '60';        Desc = 'bve6' },
    @{ Name = 'N02-x64-bve61';     Bits = 64; Spec = '61';        Desc = 'bve6' },
    @{ Name = 'N03-x64-bve70';     Bits = 64; Spec = '70';        Desc = 'base' },
    @{ Name = 'N04-x64-bve57';     Bits = 64; Spec = '57';        Desc = 'base' },
    @{ Name = 'N05-x64-bve59';     Bits = 64; Spec = '59';        Desc = 'base' },
    @{ Name = 'N06-x86-bve60';     Bits = 32; Spec = '60';        Desc = 'bve6' },
    @{ Name = 'N07-x64-bve58';     Bits = 64; Spec = '58';        Desc = 'base' },
    @{ Name = 'N08-x64-bve40';     Bits = 64; Spec = '40';        Desc = 'base' },
    @{ Name = 'N09-x64-noversion'; Bits = 64; Spec = 'NoVersion'; Desc = 'base' },
    @{ Name = 'N10-x64-nullver';   Bits = 64; Spec = 'null';      Desc = 'base' },
    @{ Name = 'N11-x64-appnone';   Bits = 64; Spec = 'none';      Desc = 'base' },
    @{ Name = 'N12-x86-nullver';   Bits = 32; Spec = 'null';      Desc = 'base' },
    @{ Name = 'N13-x86-appnone';   Bits = 32; Spec = 'none';      Desc = 'base' }
)

# --- Pinned subject under test (provided EXTERNALLY; never hardcoded here) ---
# The runner takes -ExtensionDll <path> -ExtensionSha256 <sha> and verifies the SHA before any
# run; the value is supplied by the caller and is NOT written into this repository.

# --- Predefined expected result set: all 127 (Scenario, Check) pairs ---
# The runner defines this table up front and verifies the measured results against it
# BIDIRECTIONALLY (expected set == measured set; no duplicates; exact count). A missing /
# not-run / duplicated row is a FAILURE. Total = 91 neutral + 32 legacy + 2 disabled + 2 F01/F02.
$script:ExpectedChecks = @(
    # ---- Phase 3: neutral scenarios (13 x 7 = 91) ----
    @{ S = 'N01-x64-bve60';     C = 'ctor-no-throw' },      @{ S = 'N01-x64-bve60';     C = 'ext-anycpu-ilonly' },
    @{ S = 'N01-x64-bve60';     C = 'description' },        @{ S = 'N01-x64-bve60';     C = 'no-native-modules' },
    @{ S = 'N01-x64-bve60';     C = 'no-env-change' },      @{ S = 'N01-x64-bve60';     C = 'real-dir-unchanged' },
    @{ S = 'N01-x64-bve60';     C = 'tick-dispose-ok' },
    @{ S = 'N02-x64-bve61';     C = 'ctor-no-throw' },      @{ S = 'N02-x64-bve61';     C = 'ext-anycpu-ilonly' },
    @{ S = 'N02-x64-bve61';     C = 'description' },        @{ S = 'N02-x64-bve61';     C = 'no-native-modules' },
    @{ S = 'N02-x64-bve61';     C = 'no-env-change' },      @{ S = 'N02-x64-bve61';     C = 'real-dir-unchanged' },
    @{ S = 'N02-x64-bve61';     C = 'tick-dispose-ok' },
    @{ S = 'N03-x64-bve70';     C = 'ctor-no-throw' },      @{ S = 'N03-x64-bve70';     C = 'ext-anycpu-ilonly' },
    @{ S = 'N03-x64-bve70';     C = 'description' },        @{ S = 'N03-x64-bve70';     C = 'no-native-modules' },
    @{ S = 'N03-x64-bve70';     C = 'no-env-change' },      @{ S = 'N03-x64-bve70';     C = 'real-dir-unchanged' },
    @{ S = 'N03-x64-bve70';     C = 'tick-dispose-ok' },
    @{ S = 'N04-x64-bve57';     C = 'ctor-no-throw' },      @{ S = 'N04-x64-bve57';     C = 'ext-anycpu-ilonly' },
    @{ S = 'N04-x64-bve57';     C = 'description' },        @{ S = 'N04-x64-bve57';     C = 'no-native-modules' },
    @{ S = 'N04-x64-bve57';     C = 'no-env-change' },      @{ S = 'N04-x64-bve57';     C = 'real-dir-unchanged' },
    @{ S = 'N04-x64-bve57';     C = 'tick-dispose-ok' },
    @{ S = 'N05-x64-bve59';     C = 'ctor-no-throw' },      @{ S = 'N05-x64-bve59';     C = 'ext-anycpu-ilonly' },
    @{ S = 'N05-x64-bve59';     C = 'description' },        @{ S = 'N05-x64-bve59';     C = 'no-native-modules' },
    @{ S = 'N05-x64-bve59';     C = 'no-env-change' },      @{ S = 'N05-x64-bve59';     C = 'real-dir-unchanged' },
    @{ S = 'N05-x64-bve59';     C = 'tick-dispose-ok' },
    @{ S = 'N06-x86-bve60';     C = 'ctor-no-throw' },      @{ S = 'N06-x86-bve60';     C = 'ext-anycpu-ilonly' },
    @{ S = 'N06-x86-bve60';     C = 'description' },        @{ S = 'N06-x86-bve60';     C = 'no-native-modules' },
    @{ S = 'N06-x86-bve60';     C = 'no-env-change' },      @{ S = 'N06-x86-bve60';     C = 'real-dir-unchanged' },
    @{ S = 'N06-x86-bve60';     C = 'tick-dispose-ok' },
    @{ S = 'N07-x64-bve58';     C = 'ctor-no-throw' },      @{ S = 'N07-x64-bve58';     C = 'ext-anycpu-ilonly' },
    @{ S = 'N07-x64-bve58';     C = 'description' },        @{ S = 'N07-x64-bve58';     C = 'no-native-modules' },
    @{ S = 'N07-x64-bve58';     C = 'no-env-change' },      @{ S = 'N07-x64-bve58';     C = 'real-dir-unchanged' },
    @{ S = 'N07-x64-bve58';     C = 'tick-dispose-ok' },
    @{ S = 'N08-x64-bve40';     C = 'ctor-no-throw' },      @{ S = 'N08-x64-bve40';     C = 'ext-anycpu-ilonly' },
    @{ S = 'N08-x64-bve40';     C = 'description' },        @{ S = 'N08-x64-bve40';     C = 'no-native-modules' },
    @{ S = 'N08-x64-bve40';     C = 'no-env-change' },      @{ S = 'N08-x64-bve40';     C = 'real-dir-unchanged' },
    @{ S = 'N08-x64-bve40';     C = 'tick-dispose-ok' },
    @{ S = 'N09-x64-noversion'; C = 'ctor-no-throw' },      @{ S = 'N09-x64-noversion'; C = 'ext-anycpu-ilonly' },
    @{ S = 'N09-x64-noversion'; C = 'description' },        @{ S = 'N09-x64-noversion'; C = 'no-native-modules' },
    @{ S = 'N09-x64-noversion'; C = 'no-env-change' },      @{ S = 'N09-x64-noversion'; C = 'real-dir-unchanged' },
    @{ S = 'N09-x64-noversion'; C = 'tick-dispose-ok' },
    @{ S = 'N10-x64-nullver';   C = 'ctor-no-throw' },      @{ S = 'N10-x64-nullver';   C = 'ext-anycpu-ilonly' },
    @{ S = 'N10-x64-nullver';   C = 'description' },        @{ S = 'N10-x64-nullver';   C = 'no-native-modules' },
    @{ S = 'N10-x64-nullver';   C = 'no-env-change' },      @{ S = 'N10-x64-nullver';   C = 'real-dir-unchanged' },
    @{ S = 'N10-x64-nullver';   C = 'tick-dispose-ok' },
    @{ S = 'N11-x64-appnone';   C = 'ctor-no-throw' },      @{ S = 'N11-x64-appnone';   C = 'ext-anycpu-ilonly' },
    @{ S = 'N11-x64-appnone';   C = 'description' },        @{ S = 'N11-x64-appnone';   C = 'no-native-modules' },
    @{ S = 'N11-x64-appnone';   C = 'no-env-change' },      @{ S = 'N11-x64-appnone';   C = 'real-dir-unchanged' },
    @{ S = 'N11-x64-appnone';   C = 'tick-dispose-ok' },
    @{ S = 'N12-x86-nullver';   C = 'ctor-no-throw' },      @{ S = 'N12-x86-nullver';   C = 'ext-anycpu-ilonly' },
    @{ S = 'N12-x86-nullver';   C = 'description' },        @{ S = 'N12-x86-nullver';   C = 'no-native-modules' },
    @{ S = 'N12-x86-nullver';   C = 'no-env-change' },      @{ S = 'N12-x86-nullver';   C = 'real-dir-unchanged' },
    @{ S = 'N12-x86-nullver';   C = 'tick-dispose-ok' },
    @{ S = 'N13-x86-appnone';   C = 'ctor-no-throw' },      @{ S = 'N13-x86-appnone';   C = 'ext-anycpu-ilonly' },
    @{ S = 'N13-x86-appnone';   C = 'description' },        @{ S = 'N13-x86-appnone';   C = 'no-native-modules' },
    @{ S = 'N13-x86-appnone';   C = 'no-env-change' },      @{ S = 'N13-x86-appnone';   C = 'real-dir-unchanged' },
    @{ S = 'N13-x86-appnone';   C = 'tick-dispose-ok' },

    # ---- Phase 4: legacy 5.8 x86 (L01/L02 no-config =7, L03/L04 with-config =8, L05/L06 logs =2) ----
    @{ S = 'L01-new-noconfig';  C = 'ctor-no-throw' },      @{ S = 'L01-new-noconfig';  C = 'description-base-58' },
    @{ S = 'L01-new-noconfig';  C = 'legacy-log-written' }, @{ S = 'L01-new-noconfig';  C = 'log-ctor-start' },
    @{ S = 'L01-new-noconfig';  C = 'log-status-disabled' },@{ S = 'L01-new-noconfig';  C = 'no-native-modules' },
    @{ S = 'L01-new-noconfig';  C = 'real-dir-unchanged' },
    @{ S = 'L02-ref-noconfig';  C = 'ctor-no-throw' },      @{ S = 'L02-ref-noconfig';  C = 'description-base-58' },
    @{ S = 'L02-ref-noconfig';  C = 'legacy-log-written' }, @{ S = 'L02-ref-noconfig';  C = 'log-ctor-start' },
    @{ S = 'L02-ref-noconfig';  C = 'log-status-disabled' },@{ S = 'L02-ref-noconfig';  C = 'no-native-modules' },
    @{ S = 'L02-ref-noconfig';  C = 'real-dir-unchanged' },
    @{ S = 'L03-new-withconfig';  C = 'ctor-no-throw' },    @{ S = 'L03-new-withconfig';  C = 'description-base-58' },
    @{ S = 'L03-new-withconfig';  C = 'legacy-log-written' },@{ S = 'L03-new-withconfig';  C = 'log-ctor-start' },
    @{ S = 'L03-new-withconfig';  C = 'log-config-read' }, @{ S = 'L03-new-withconfig';  C = 'log-status-wrongexe' },
    @{ S = 'L03-new-withconfig';  C = 'no-native-modules' },@{ S = 'L03-new-withconfig';  C = 'real-dir-unchanged' },
    @{ S = 'L04-ref-withconfig';  C = 'ctor-no-throw' },    @{ S = 'L04-ref-withconfig';  C = 'description-base-58' },
    @{ S = 'L04-ref-withconfig';  C = 'legacy-log-written' },@{ S = 'L04-ref-withconfig';  C = 'log-ctor-start' },
    @{ S = 'L04-ref-withconfig';  C = 'log-config-read' }, @{ S = 'L04-ref-withconfig';  C = 'log-status-wrongexe' },
    @{ S = 'L04-ref-withconfig';  C = 'no-native-modules' },@{ S = 'L04-ref-withconfig';  C = 'real-dir-unchanged' },
    @{ S = 'L05-logs-noconfig';   C = 'logs-identical' },
    @{ S = 'L06-logs-withconfig'; C = 'logs-identical' },

    # ---- Phase 5: disabled harness (single execution, 2 checks in the main table) ----
    @{ S = 'X01-disabled'; C = 'status-disabled-noconfig' },
    @{ S = 'X01-disabled'; C = 'result-pass' },

    # ---- Phase 6: public-version replacements (2) ----
    @{ S = 'F01-public-staging-set';        C = 'staging-4file-set-verified' },
    @{ S = 'F02-public-extension-unchanged'; C = 'extension-sha-unchanged-after-tests' }
)
# Sanity: exactly 127 predefined rows.
if ($script:ExpectedChecks.Count -ne 127) { throw ("ExpectedChecks must define exactly 127 rows; got " + $script:ExpectedChecks.Count) }