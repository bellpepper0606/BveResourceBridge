#Requires -Version 5.1
<#
.SYNOPSIS
    PURE judgment tests for the fail-closed helper functions of Invoke-Bve6Neutral.ps1.
    Tests the functions THEMSELVES (extracted from the runner via AST) against FAKE data in an
    ISOLATED MOCK location only. No real user folder is created or modified; no Probe/DisabledHarness
    scenario is executed; no GPU / real BVE / git operation is touched.

    Verified cases:
      A. absent <-> empty  (Get-RealDirState distinguishes them; single object, never $null)
      B. same-empty        (Assert-RealDirUnchanged passes when state is unchanged)
      C. file change/same  (Assert-RealDirUnchanged throws on change, passes when identical)
      D. non-zero -> no successor (Fail-Hard throws; Invoke-Probe statically calls Fail-Hard on non-zero)
      E. enumeration failure -> cannot pass False/False (Compare-NormLogsOrdered null/empty => $false)
#>
param(
    [Parameter(Mandatory = $true)][string]$RunnerPath
)
$ErrorActionPreference = 'Stop'

# ---- Extract the helper functions THEMSELVES from the runner via AST (no re-implementation) ----
$src = Get-Content -LiteralPath $RunnerPath -Raw
$tokens = $null; $parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($src, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw "runner parse errors: $($parseErrors[0].Message)" }
$funcAsts = $ast.FindAll({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
$wanted = @('Fail-Hard', 'Add-Result', 'Get-RealDirState', 'Assert-RealDirUnchanged', 'Compare-NormLogsOrdered')
foreach ($name in $wanted) {
    $f = $funcAsts | Where-Object { $_.Name -eq $name } | Select-Object -First 1
    if (-not $f) { throw "function not found in runner: $name" }
    Invoke-Expression $f.Extent.Text
}
# Static check: Invoke-Probe must call Fail-Hard on a non-zero probe exit (the "no successor" gate).
$probeFn = $funcAsts | Where-Object { $_.Name -eq 'Invoke-Probe' } | Select-Object -First 1
if (-not $probeFn) { throw "Invoke-Probe not found in runner" }
$probeSrc = $probeFn.Extent.Text
$probeHasNonZeroGate = ($probeSrc -match 'if \(\$exit -ne 0\) \{ Fail-Hard')

# ---- Isolated MOCK location (never a real user folder) ----
$mockRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('bve6n-purejudgment-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $mockRoot -Force | Out-Null
$realDir  = Join-Path $mockRoot 'realdir-mock'   # mock of the real dir; starts ABSENT
$WorkDir  = Join-Path $mockRoot 'workdir-mock'
New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null
$results  = New-Object System.Collections.ArrayList
$realBefore = $null

$script:pass = 0; $script:fail = 0
function T([string]$name, [bool]$cond) {
    if ($cond) { $script:pass++; Write-Host "  PASS $name" }
    else { $script:fail++; Write-Host "  FAIL $name" }
}
function Expect-Throw([string]$name, [scriptblock]$sb) {
    $threw = $false
    try { & $sb | Out-Null } catch { $threw = $true }
    T $name $threw
}
function Expect-NoThrow([string]$name, [scriptblock]$sb) {
    $threw = $false
    try { & $sb | Out-Null } catch { $threw = $true }
    T $name (-not $threw)
}

Write-Host '==== A. Get-RealDirState: absent vs empty vs file (single object, Exists flag) ===='
$stAbsent = Get-RealDirState
T 'A1-absent-not-null'            ($null -ne $stAbsent)
T 'A1-absent-Exists-false'        ($stAbsent.Exists -eq $false)
T 'A1-absent-Files-empty'         (@($stAbsent.Files).Count -eq 0)
New-Item -ItemType Directory -Path $realDir -Force | Out-Null
$stEmpty = Get-RealDirState
T 'A2-empty-Exists-true'          ($stEmpty.Exists -eq $true)
T 'A2-empty-Files-empty'          (@($stEmpty.Files).Count -eq 0)
T 'A2-absent-vs-empty-distinct'   ($stAbsent.Exists -ne $stEmpty.Exists)
Set-Content -LiteralPath (Join-Path $realDir 'a.txt') -Value 'hello' -Encoding UTF8
$stFile = Get-RealDirState
T 'A3-file-Files-count-1'         (@($stFile.Files).Count -eq 1)
T 'A3-file-Rel-Hash-Len'          (($stFile.Files[0].Rel -eq 'a.txt') -and ($stFile.Files[0].Hash.Length -eq 64) -and ($stFile.Files[0].Len -gt 0))

Write-Host '==== B. Assert-RealDirUnchanged: same-empty passes (no throw) ===='
# reset to a clean EMPTY dir, capture before, assert unchanged (still empty)
Remove-Item -LiteralPath $realDir -Recurse -Force
New-Item -ItemType Directory -Path $realDir -Force | Out-Null
$realBefore = Get-RealDirState
Expect-NoThrow 'B1-same-empty-no-throw' { Assert-RealDirUnchanged 'B1-same-empty' }

Write-Host '==== C. Assert-RealDirUnchanged: file change throws; identical passes ===='
# C1: add a file after snapshot -> change detected -> throw
$realBefore = Get-RealDirState   # empty
Set-Content -LiteralPath (Join-Path $realDir 'new.txt') -Value 'x' -Encoding UTF8
Expect-Throw 'C1-file-added-throws' { Assert-RealDirUnchanged 'C1-file-added' }
# C2: modify content -> throw
Remove-Item -LiteralPath $realDir -Recurse -Force
New-Item -ItemType Directory -Path $realDir -Force | Out-Null
Set-Content -LiteralPath (Join-Path $realDir 'f.txt') -Value 'v1' -Encoding UTF8
$realBefore = Get-RealDirState
Set-Content -LiteralPath (Join-Path $realDir 'f.txt') -Value 'v2' -Encoding UTF8
Expect-Throw 'C2-file-modified-throws' { Assert-RealDirUnchanged 'C2-file-modified' }
# C3: identical state -> no throw
$realBefore = Get-RealDirState
Expect-NoThrow 'C3-identical-no-throw' { Assert-RealDirUnchanged 'C3-identical' }
# C4: absent -> empty (Exists flips) -> throw
Remove-Item -LiteralPath $realDir -Recurse -Force
$realBefore = Get-RealDirState   # absent
New-Item -ItemType Directory -Path $realDir -Force | Out-Null
Expect-Throw 'C4-absent-to-empty-throws' { Assert-RealDirUnchanged 'C4-absent-to-empty' }
# C5: empty -> absent (Exists flips) -> throw (self-contained: clean, create empty, snapshot, delete)
Remove-Item -LiteralPath $realDir -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Path $realDir -Force | Out-Null
$realBefore = Get-RealDirState   # empty (Exists=true)
Remove-Item -LiteralPath $realDir -Recurse -Force
Expect-Throw 'C5-empty-to-absent-throws' { Assert-RealDirUnchanged 'C5-empty-to-absent' }

Write-Host '==== D. non-zero -> no successor (Fail-Hard throws; Invoke-Probe static gate) ===='
Expect-Throw 'D1-failhard-throws' { Fail-Hard 'synthetic-nonzero-stop' }
T 'D2-invprobe-has-nonzero-FailHard-gate' $probeHasNonZeroGate

Write-Host '==== E. enumeration failure -> cannot pass False/False ===='
T 'E1-null-null-is-false'      ((Compare-NormLogsOrdered $null $null) -eq $false)
T 'E2-empty-empty-is-false'    ((Compare-NormLogsOrdered @() @()) -eq $false)
T 'E3-null-vs-empty-is-false'  (((Compare-NormLogsOrdered $null @())) -eq $false)
T 'E4-count-mismatch-is-false' ((Compare-NormLogsOrdered @('a') @('a','b')) -eq $false)
T 'E5-identical-nonempty-true' ((Compare-NormLogsOrdered @('a','b') @('a','b')) -eq $true)
T 'E6-different-is-false'      ((Compare-NormLogsOrdered @('a','b') @('a','c')) -eq $false)

# ---- cleanup isolated mock scratch (never a real user folder) ----
try { Remove-Item -LiteralPath $mockRoot -Recurse -Force -ErrorAction SilentlyContinue } catch {}

Write-Host ('==== PURE-JUDGMENT RESULT: pass=' + $script:pass + ' fail=' + $script:fail + ' ====')
if ($script:fail -gt 0) { exit 1 }
exit 0