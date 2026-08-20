[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$MappingDirectory,
    [ValidateSet('portable','work','all')][string]$Scope = 'all'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

Import-Module (Join-Path $PSScriptRoot 'MemoryVault\MemoryVault.psd1') -Force

# Ruling 3: derive the scope list from the mapping file, not from a hardcoded array.
# Reuses the mapping-lookup pattern from automation\obsidian-backup.v1.ps1.
$s_mapFile = Get-ChildItem -LiteralPath $MappingDirectory -File |
    Where-Object { $_.Name -match '^\d{4}\.json$' } |
    Sort-Object { [int]$_.BaseName } -Descending |
    Select-Object -First 1
if ($null -eq $s_mapFile) { throw "MAPPING_NOT_FOUND: $MappingDirectory" }
try {
    $s_map = Get-Content -LiteralPath $s_mapFile.FullName -Raw | ConvertFrom-Json
} catch {
    throw "MAPPING_INVALID_JSON: $($s_mapFile.Name)"
}

$s_scopes = if ($Scope -eq 'all') {
    @($s_map.scopes.PSObject.Properties.Name)
} else {
    @($Scope)
}

foreach ($s_scope in $s_scopes) {
    Get-BackupStatus -MappingDirectory $MappingDirectory -Scope $s_scope |
        ConvertTo-Json -Depth 5 -Compress
}
