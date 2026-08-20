Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$here = $PSScriptRoot
Import-Module (Join-Path $here 'TestHelpers.psm1') -Force
Import-Module (Join-Path $here '..\automation\MemoryVault\MemoryVault.psd1') -Force

Reset-TestState
foreach ($t in Get-ChildItem -LiteralPath $here -Filter '*.Tests.ps1' -File | Sort-Object Name) {
    Write-Host ""
    Write-Host "== $($t.Name)" -ForegroundColor Cyan
    . $t.FullName
}
Write-TestSummary
exit (Get-TestFailureCount)
