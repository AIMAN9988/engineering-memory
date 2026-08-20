Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Total = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()

function Reset-TestState {
    $script:Total = 0
    $script:Failures = [System.Collections.Generic.List[string]]::new()
}

function Assert-True {
    param([Parameter(Mandatory)][AllowNull()]$Condition, [Parameter(Mandatory)][string]$Message)
    $script:Total++
    if ($Condition -is [bool] -and $Condition) {
        Write-Host "  ok    $Message" -ForegroundColor DarkGray
    } else {
        $script:Failures.Add($Message)
        Write-Host "  FAIL  $Message" -ForegroundColor Red
    }
}

function Assert-Equal {
    param([AllowNull()]$Expected, [AllowNull()]$Actual, [Parameter(Mandatory)][string]$Message)
    $ok = [System.Object]::Equals($Expected, $Actual)
    Assert-True -Condition $ok -Message "$Message (expected '$Expected', got '$Actual')"
}

function Assert-Throws {
    param(
        [Parameter(Mandatory)][scriptblock]$Script,
        [string]$MatchPattern = '.',
        [Parameter(Mandatory)][string]$Message
    )
    $script:Total++
    $threw = $false
    $msg = ''
    try { & $Script | Out-Null } catch { $threw = $true; $msg = $_.Exception.Message }
    if ($threw -and $msg -match $MatchPattern) {
        Write-Host "  ok    $Message" -ForegroundColor DarkGray
    } else {
        $script:Failures.Add("$Message (threw=$threw, msg='$msg')")
        Write-Host "  FAIL  $Message (threw=$threw, msg='$msg')" -ForegroundColor Red
    }
}

function Get-TestFailureCount { return $script:Failures.Count }

function Write-TestSummary {
    Write-Host ""
    Write-Host "Assertions: $script:Total   Failures: $($script:Failures.Count)"
    foreach ($f in $script:Failures) { Write-Host "  - $f" -ForegroundColor Red }
}

function New-TestVault {
    param([Parameter(Mandatory)][string]$Name)

    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
    $root  = Join-Path (Join-Path $PSScriptRoot '.fixtures') "$Name-$stamp"
    if (Test-Path -LiteralPath $root) { throw "fixture already exists: $root" }

    $vault = Join-Path $root 'vault'
    foreach ($d in @(
        "$vault\.obsidian", "$vault\system\migration",
        "$vault\Vault\portable\inbox", "$vault\Vault\portable\memories",
        "$vault\Vault\portable\system\automation",
        "$vault\Vault\work\inbox", "$vault\Vault\work\memories",
        "$root\gitdirs", "$root\remotes", "$root\mapping"
    )) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

    $vaultId = [guid]::NewGuid().ToString()
    $marker = [pscustomobject]@{
        schemaVersion = 1
        vaultId       = $vaultId
        created       = (Get-Date).ToString('o')
    }
    Set-Content -LiteralPath "$vault\system\vault-marker.json" -Value ($marker | ConvertTo-Json) -Encoding utf8

    return [pscustomobject]@{
        Root       = $root
        VaultRoot  = $vault
        VaultId    = $vaultId
        MappingDir = Join-Path $root 'mapping'
        GitDirRoot = Join-Path $root 'gitdirs'
        RemoteRoot = Join-Path $root 'remotes'
    }
}

Export-ModuleMember -Function Reset-TestState, Assert-True, Assert-Equal, Assert-Throws,
    Get-TestFailureCount, Write-TestSummary, New-TestVault
