Assert-True -Condition $true -Message 'Assert-True accepts true'
Assert-Equal -Expected 3 -Actual (1 + 2) -Message 'Assert-Equal compares values'
Assert-Throws -Script { throw 'BOOM_MARKER' } -MatchPattern 'BOOM_MARKER' -Message 'Assert-Throws catches'

$fx = New-TestVault -Name 'harness'
Assert-True -Condition (Test-Path -LiteralPath $fx.VaultRoot) -Message 'fixture vault root created'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $fx.VaultRoot 'system\vault-marker.json')) -Message 'fixture marker created'
Assert-True -Condition ($fx.VaultId -match '^[0-9a-f-]{36}$') -Message 'fixture vault id is a guid'
