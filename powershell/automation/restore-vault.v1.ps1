[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PortableRemote,
    [Parameter(Mandatory)][string]$WorkRemote,
    [Parameter(Mandatory)][string]$Destination,
    [string]$Branch = 'main',
    [string]$GitDirRoot = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

Import-Module (Join-Path $PSScriptRoot 'MemoryVault\MemoryVault.psd1') -Force

$splat = @{
    PortableRemote = $PortableRemote
    WorkRemote     = $WorkRemote
    Destination    = $Destination
    Branch         = $Branch
}
if ($GitDirRoot -ne '') { $splat['GitDirRoot'] = $GitDirRoot }

Restore-MemoryVault @splat | ConvertTo-Json -Depth 5
