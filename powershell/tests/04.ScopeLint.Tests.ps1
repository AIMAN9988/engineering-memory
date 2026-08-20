$denylist = Join-Path $PSScriptRoot '..\automation\data\scope-denylist.v1.json'
$fx = New-TestVault -Name 'scopelint'
$dir = Join-Path $fx.VaultRoot 'Vault\portable\memories'

function New-LintSample {
    param([string]$Name, [string]$Body)
    $p = Join-Path $dir $Name
    Set-Content -LiteralPath $p -Value $Body -Encoding utf8
    return $p
}

$clean = New-LintSample -Name 'clean.md' -Body @'
## Decision
Prefer a deterministic guard over model judgment for a confidentiality boundary.

## Evidence
Two audits of one corpus disagreed. Session 00000000.
'@
$rc = Test-ScopeCompliance -Path $clean -DenylistPath $denylist
Assert-True  -Condition $rc.IsPortableSafe -Message 'generic engineering prose is portable-safe'
Assert-Equal -Expected 0 -Actual $rc.Matches.Count -Message 'clean sample produces no matches'

$cases = @(
    @{ Name = 'drive-root.md';  Body = 'See C:\SyntheticProject\builder for the failing step.'; Category = 'local-project-root' },
    @{ Name = 'unc.md';         Body = 'Copied from \\synthetic-fileserver\share\reports.';      Category = 'unc-path' },
    @{ Name = 'corp-host.md';   Body = 'Endpoint https://intranet.synthetic-corp.example/api.';  Category = 'corporate-host' },
    @{ Name = 'onedrive.md';    Body = 'Stored in OneDrive - Synthetic Corp\Reports.';           Category = 'corporate-storage' },
    @{ Name = 'sql-conn.md';   Body = 'Server=synthetic-db01;';                                 Category = 'sql-connection' },
    @{ Name = 'email.md';      Body = 'Contact dev@synthetic-corp.io.';                         Category = 'email-address' }
)
foreach ($c in $cases) {
    $p = New-LintSample -Name $c.Name -Body $c.Body
    $r = Test-ScopeCompliance -Path $p -DenylistPath $denylist
    Assert-True -Condition (-not $r.IsPortableSafe) -Message "$($c.Category) is not portable-safe"
    Assert-True -Condition ($r.Matches.Category -contains $c.Category) -Message "$($c.Category) is categorised"
    Assert-True -Condition (-not ($r.Matches | Where-Object { $_.PSObject.Properties.Name -contains 'MatchedText' })) `
        -Message "$($c.Category) result never carries the matched text"
}

$multi = New-LintSample -Name 'multi.md' -Body "line one is fine`nC:\SyntheticProject\a`nalso fine`n\\synthetic-fileserver\b"
$rmul = Test-ScopeCompliance -Path $multi -DenylistPath $denylist
Assert-True -Condition ($rmul.Matches.Count -ge 2) -Message 'multiple violations are all reported'
Assert-True -Condition ($rmul.Matches[0].Line -gt 0) -Message 'violations carry a line number'
Assert-True -Condition (-not ($rmul.Matches | Where-Object { $_.PSObject.Properties.Name -contains 'MatchedText' })) `
    -Message 'multi-violation result never carries the matched text'

Assert-Throws -Script { Test-ScopeCompliance -Path $clean -DenylistPath (Join-Path $dir 'no-such.json') } `
    -MatchPattern 'DENYLIST_MISSING' -Message 'a missing denylist fails closed'

# A denylist file that exists but is not parseable JSON must fail closed with a
# named, catchable error -- not a raw ConvertFrom-Json/StrictMode exception that
# a caller would have to pattern-match against implementation details.
$badDenylist = Join-Path $dir 'bad-denylist.json'
Set-Content -LiteralPath $badDenylist -Value '{ "rules": [ this is not valid json' -Encoding utf8
Assert-Throws -Script { Test-ScopeCompliance -Path $clean -DenylistPath $badDenylist } `
    -MatchPattern 'DENYLIST_INVALID_JSON' -Message 'a malformed denylist fails closed with DENYLIST_INVALID_JSON'
