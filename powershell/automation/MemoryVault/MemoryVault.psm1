Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$publicRoot = Join-Path $PSScriptRoot 'Public'
if (Test-Path -LiteralPath $publicRoot) {
    foreach ($file in Get-ChildItem -LiteralPath $publicRoot -Filter '*.ps1' -File | Sort-Object Name) {
        . $file.FullName
    }
}
