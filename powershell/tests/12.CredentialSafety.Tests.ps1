Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Standalone guard: import helpers only when run directly, not via run-all.ps1
if (-not (Get-Command New-TestVault -ErrorAction SilentlyContinue)) {
    Import-Module (Join-Path $PSScriptRoot 'TestHelpers.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\automation\MemoryVault\MemoryVault.psd1') -Force
    Reset-TestState
    $c12_standaloneRun = $true
} else {
    $c12_standaloneRun = $false
}

Write-Host "`n--- 12.CredentialSafety.Tests.ps1 ---" -ForegroundColor Cyan

# ---------------------------------------------------------------------------
# Test-CredentialSafety (automation\data\credential-denylist.v1.json, rules
# CR001-CR006) runs for every scope, unlike the portable-only scope denylist.
# It stops credential-shaped content from ever reaching a commit. It has had
# no test coverage at all until this file.
# ---------------------------------------------------------------------------
$c12_denylist = Join-Path $PSScriptRoot '..\automation\data\credential-denylist.v1.json'
$fx = New-TestVault -Name 'credsafety'
$c12_dir = Join-Path $fx.VaultRoot 'Vault\portable\memories'

function New-CredSample {
    param([string]$Name, [string]$Body)
    $p = Join-Path $c12_dir $Name
    Set-Content -LiteralPath $p -Value $Body -Encoding utf8
    return $p
}

# Clean prose that merely talks *about* credentials in ordinary sentences --
# no "key: value" / "key=value" shape anywhere -- must not be blocked. A
# false positive here would make the gate noisy enough that people learn to
# ignore it, which defeats its purpose as much as a false negative would.
$c12_clean = New-CredSample -Name 'clean.md' -Body @'
## Notes
Remember to rotate the api key before the next deploy window. The password
policy for the shared secret store requires quarterly review. See the api-key
rotation runbook for the full checklist. No Authorization header is logged.
'@
$c12_rc = Test-CredentialSafety -Path $c12_clean -DenylistPath $c12_denylist
Assert-True  -Condition $c12_rc.IsCredentialSafe -Message 'clean prose mentioning "api key"/"password"/"secret" in ordinary sentences is not blocked'
Assert-Equal -Expected 0 -Actual $c12_rc.Matches.Count -Message 'clean prose produces no matches'
Assert-Equal -Expected 1 -Actual $c12_rc.RuleSetVersion -Message 'RuleSetVersion is surfaced from the denylist file'

# Six true-positive shapes, one per rule id. Every fake secret is assembled at
# runtime (never a literal credential-shaped string in source) so nothing
# credential-shaped is ever committed to this repo.
$c12_ghToken    = 'ghp_' + ('A' * 24)
$c12_slackToken = 'xoxb-' + ('1' * 12) + '-' + ('2' * 12) + '-' + ('a' * 24)
$c12_awsKey     = 'AKIA' + (('A1B2C3D4') * 2)
$c12_bearer     = 'Authorization: Bearer ' + ('tok-' + ('Z' * 20))
$c12_pwValue    = 'Xy' + ('7' * 10)

$c12_pemFile    = New-CredSample -Name 'cr001-pem.md'     -Body ('-----BEGIN ' + 'RSA PRIVATE KEY' + '-----')
$c12_ghFile     = New-CredSample -Name 'cr002-ghtoken.md' -Body "token: $c12_ghToken"
$c12_slackFile  = New-CredSample -Name 'cr003-slack.md'   -Body "webhook secret $c12_slackToken"
$c12_awsFile    = New-CredSample -Name 'cr004-aws.md'     -Body "access key id $c12_awsKey"
$c12_bearerFile = New-CredSample -Name 'cr005-bearer.md'  -Body $c12_bearer
$c12_pwFile     = New-CredSample -Name 'cr006-pw.md'      -Body "password=$c12_pwValue"

$c12_cases = @(
    @{ RuleId = 'CR001'; Path = $c12_pemFile;    Secret = 'RSA PRIVATE KEY' }
    @{ RuleId = 'CR002'; Path = $c12_ghFile;     Secret = $c12_ghToken }
    @{ RuleId = 'CR003'; Path = $c12_slackFile;  Secret = $c12_slackToken }
    @{ RuleId = 'CR004'; Path = $c12_awsFile;    Secret = $c12_awsKey }
    @{ RuleId = 'CR005'; Path = $c12_bearerFile; Secret = $c12_bearer }
    @{ RuleId = 'CR006'; Path = $c12_pwFile;     Secret = $c12_pwValue }
)

foreach ($c12_case in $c12_cases) {
    $c12_r = Test-CredentialSafety -Path $c12_case.Path -DenylistPath $c12_denylist
    Assert-True -Condition (-not $c12_r.IsCredentialSafe) `
        -Message "$($c12_case.RuleId): the credential shape is blocked"
    Assert-True -Condition (@($c12_r.Matches.RuleId) -contains $c12_case.RuleId) `
        -Message "$($c12_case.RuleId): blocked by its correct RuleId"

    # The Matches objects only ever carry RuleId/Category/Line -- never the
    # matched text itself. Assert this on the actual returned data (never by
    # reading console output, which this environment redacts) so the test
    # would fail if a future change started echoing the secret back out.
    $c12_matchesJson = $c12_r.Matches | ConvertTo-Json -Depth 4 -Compress
    Assert-True -Condition ($c12_matchesJson -notmatch [regex]::Escape($c12_case.Secret)) `
        -Message "$($c12_case.RuleId): the returned Matches never contain the secret substring"
    Assert-True -Condition (-not ($c12_r.Matches | Where-Object { $_.PSObject.Properties.Name -contains 'MatchedText' })) `
        -Message "$($c12_case.RuleId): result never carries a MatchedText field"
}

# ---------------------------------------------------------------------------
# Fail-closed throws: an absent denylist or an absent target file must raise
# a specifically-named error, not silently return "safe" and not a raw
# Test-Path/parser exception a caller would have to guess at.
# ---------------------------------------------------------------------------
Assert-Throws -Script { Test-CredentialSafety -Path $c12_clean -DenylistPath (Join-Path $c12_dir 'no-such-denylist.json') } `
    -MatchPattern 'CREDENTIAL_DENYLIST_MISSING' -Message 'a missing denylist fails closed with CREDENTIAL_DENYLIST_MISSING'

Assert-Throws -Script { Test-CredentialSafety -Path (Join-Path $c12_dir 'no-such-file.md') -DenylistPath $c12_denylist } `
    -MatchPattern 'CREDLINT_PATH_MISSING' -Message 'a missing target file fails closed with CREDLINT_PATH_MISSING'

if ($c12_standaloneRun) { Write-TestSummary }
