# make-checksums.ps1 - generate a SHA-256 manifest for every file under -Dir
# (relative paths, stable sort, "<sha256>  <relpath>" lines). Used for staging
# trees and release candidates; the product package manifests produced by
# assemble-package.ps1 carry the authoritative PairId-bound hashes.
#
# Usage: .\make-checksums.ps1 -Dir <dir> [-OutFile <path>]
param(
    [Parameter(Mandatory = $true)][string]$Dir,
    [string]$OutFile = ''
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { Write-Host "ERROR: directory not found: $Dir"; exit 1 }
$rootItem = Get-Item -LiteralPath $Dir
$lines = Get-ChildItem -LiteralPath $Dir -Recurse -File | Sort-Object FullName | ForEach-Object {
    $rel = $_.FullName.Substring($rootItem.FullName.Length).TrimStart('\')
    '{0}  {1}' -f (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash, $rel
}
if ($OutFile) {
    Set-Content -LiteralPath $OutFile -Value $lines -Encoding ASCII
    Write-Host "wrote $OutFile ($($lines.Count) files)"
}
$lines | ForEach-Object { Write-Host $_ }
exit 0