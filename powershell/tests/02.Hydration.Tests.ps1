$ARCHIVE = 0x20; $REPARSE = 0x400; $OFFLINE = 0x1000
$RECALL_OPEN = 0x40000; $PINNED = 0x80000; $UNPINNED = 0x100000; $RECALL_DATA = 0x400000

$ok = Test-HydrationState -Attributes ($ARCHIVE -bor $REPARSE -bor $PINNED)
Assert-True -Condition $ok.IsLocallyAvailable -Message 'pinned hydrated placeholder is locally available'
Assert-True -Condition $ok.IsPinned -Message 'pinned flag detected'
Assert-True -Condition $ok.IsPlaceholder -Message 'reparse point marks a Files On-Demand placeholder'
Assert-Equal -Expected 0 -Actual $ok.BlockingFlags.Count -Message 'no blocking flags on the measured baseline'

$plain = Test-HydrationState -Attributes $ARCHIVE
Assert-True -Condition $plain.IsLocallyAvailable -Message 'plain non-OneDrive file is locally available'
Assert-True -Condition (-not $plain.IsPlaceholder) -Message 'plain file is not a placeholder'

foreach ($case in @(
    @{ Flag = $RECALL_OPEN; Name = 'RECALL_ON_OPEN' },
    @{ Flag = $RECALL_DATA; Name = 'RECALL_ON_DATA_ACCESS' },
    @{ Flag = $OFFLINE;     Name = 'OFFLINE' },
    @{ Flag = $UNPINNED;    Name = 'UNPINNED' }
)) {
    $r = Test-HydrationState -Attributes ($ARCHIVE -bor $REPARSE -bor $case.Flag)
    Assert-True -Condition (-not $r.IsLocallyAvailable) -Message "$($case.Name) blocks staging"
    Assert-True -Condition ($r.BlockingFlags -contains $case.Name) -Message "$($case.Name) is reported by name"
}

$fx = New-TestVault -Name 'hydration'
$probe = Join-Path $fx.VaultRoot 'Vault\portable\memories\probe.md'
Set-Content -LiteralPath $probe -Value 'probe' -Encoding utf8
$byPath = Test-HydrationState -Path $probe
Assert-True -Condition $byPath.IsLocallyAvailable -Message 'a real local file passes the path form'
Assert-Throws -Script { Test-HydrationState -Path (Join-Path $fx.VaultRoot 'missing.md') } `
    -MatchPattern 'HYDRATION_PATH_MISSING' -Message 'missing path fails closed'
