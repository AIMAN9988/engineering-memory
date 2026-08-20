if (-not (Get-Command New-TestVault -ErrorAction SilentlyContinue)) {
    Set-StrictMode -Version Latest; $ErrorActionPreference = 'Stop'
    Import-Module (Join-Path $PSScriptRoot 'TestHelpers.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\automation\MemoryVault\MemoryVault.psd1') -Force
    Reset-TestState
    $b9_standaloneRun = $true
} else { $b9_standaloneRun = $false }

$b9_backup   = Join-Path $PSScriptRoot '..\automation\obsidian-backup.v1.ps1'
$b9_denylist = (Resolve-Path (Join-Path $PSScriptRoot '..\automation\data\scope-denylist.v1.json')).Path
$fx = New-TestVault -Name 'backup'
$wt = $fx.VaultRoot
Set-Content -LiteralPath (Join-Path $wt '.gitignore')     -Value ".obsidian/`nsystem/" -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt '.gitattributes') -Value '*.md -text diff'      -Encoding utf8
$b9_remote = Join-Path $fx.RemoteRoot 'portable.git'
git init --bare --initial-branch=main $b9_remote | Out-Null
if ($LASTEXITCODE -ne 0) { throw "git init --bare failed: $LASTEXITCODE" }

$b9_map = [ordered]@{
    schemaVersion = 1; configVersion = 1
    canonicalRoot = $wt; requiredRootPrefix = $fx.VaultRoot; expectedVaultId = $fx.VaultId
    eventLogPath = 'system\backup-events.jsonl'; denylistPath = $b9_denylist
    scopes = [ordered]@{
        portable = [ordered]@{
            root='Vault\portable'; gitDir=(Join-Path $fx.GitDirRoot 'portable.git')
            remote=$b9_remote; branch='main'; mutexName='MemoryVaultBackupTest'
            ownedPaths=@('.gitignore','.gitattributes','Vault/portable')
            excludedPaths=@('/Vault/work/'); userName='probe'; userEmail='probe@example.invalid'
        }
    }
}
Set-Content -LiteralPath (Join-Path $fx.MappingDir '0001.json') -Value ($b9_map | ConvertTo-Json -Depth 6) -Encoding utf8

# append-only event log
$b9_log = Join-Path $wt 'system\backup-events.jsonl'
Write-BackupEvent -LogPath $b9_log -Event @{ type='test'; scope='portable'; ok=$true }
Write-BackupEvent -LogPath $b9_log -Event @{ type='test'; scope='portable'; ok=$false }
Assert-Equal -Expected 2 -Actual (@(Get-Content -LiteralPath $b9_log)).Count -Message 'events append, never replace'

# a valid manual edit is reconciled
$b9_valid = @"
---
id:             mem-2026-08-19-manual-edit
type:           pattern
title:          Manual edit
scope:          portable
status:         active
created:        2026-08-19
source_session: manual
validated_by:   asserted
confidence:     low
supersedes:     []
tags:           []
---

## Decision
Written directly in Obsidian.

## Rejected
- **Nothing** - rejected because there was no alternative.

## Deciding constraint
The reconciler must catch manual edits.

## Invalidated if
Manual edits stop appearing.

## Evidence
Asserted.
"@
Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\pattern--manual-edit.md') -Value $b9_valid -Encoding utf8

$b9_out = & pwsh -NoProfile -File $b9_backup -MappingDirectory $fx.MappingDir -Scope portable -SessionId 'sess-recon'
$b9_r = ($b9_out -join "`n" | ConvertFrom-Json)
Assert-True -Condition $b9_r.ok -Message 'reconciliation succeeds'
Assert-True -Condition $b9_r.committed -Message 'a manual edit is committed'

$b9_pGit = Join-Path $fx.GitDirRoot 'portable.git'
$b9_tracked = @(git --git-dir=$b9_pGit --work-tree=$wt ls-tree -r --name-only HEAD)
if ($LASTEXITCODE -ne 0) { throw "git ls-tree failed: $LASTEXITCODE" }
Assert-True -Condition ($b9_tracked -contains 'Vault/portable/memories/pattern--manual-edit.md') -Message 'the manual edit is tracked'

# a conflict-copy-shaped file blocks the scope and is never staged
Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\pattern--manual-edit-DESKTOP-ABC.md') `
    -Value 'simulated OneDrive conflict copy' -Encoding utf8
$b9_out2 = & pwsh -NoProfile -File $b9_backup -MappingDirectory $fx.MappingDir -Scope portable -SessionId 'sess-recon2'
$b9_r2 = ($b9_out2 -join "`n" | ConvertFrom-Json)
Assert-True -Condition (-not $b9_r2.ok) -Message 'a foreign file blocks the scope'
Assert-True -Condition (($b9_r2.blocked -join ' ') -match 'DESKTOP-ABC') -Message 'the blocking path is reported'
$b9_tracked2 = @(git --git-dir=$b9_pGit --work-tree=$wt ls-tree -r --name-only HEAD)
if ($LASTEXITCODE -ne 0) { throw "git ls-tree (2) failed: $LASTEXITCODE" }
Assert-True -Condition ($b9_tracked2.Count -gt 0) -Message 'tracked list is non-empty (guard against vacuous pass)'
Assert-True -Condition ($b9_tracked2 -notcontains 'Vault/portable/memories/pattern--manual-edit-DESKTOP-ABC.md') -Message 'the foreign file is never committed'
Assert-True -Condition (((Get-Content -LiteralPath $b9_log) -join "`n") -match 'blocked') -Message 'the block is recorded in the event log'

# -Scope all: happy path — two JSON objects, both scopes represented
$b9_fxAll  = New-TestVault -Name 'backup-all'
$b9_wtAll  = $b9_fxAll.VaultRoot
Set-Content -LiteralPath (Join-Path $b9_wtAll '.gitignore')     -Value ".obsidian/`nsystem/" -Encoding utf8
Set-Content -LiteralPath (Join-Path $b9_wtAll '.gitattributes') -Value '*.md -text diff'     -Encoding utf8
New-Item -ItemType Directory -Path (Join-Path $b9_wtAll 'Vault\portable\memories') -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $b9_wtAll 'Vault\work\memories')     -Force | Out-Null
Set-Content -LiteralPath (Join-Path $b9_wtAll 'Vault\work\memories\pattern--work-test.md') -Value @"
---
id:             mem-2026-08-19-work-test
type:           pattern
title:          Work test
scope:          work
status:         active
created:        2026-08-19
source_session: manual
validated_by:   asserted
confidence:     low
supersedes:     []
tags:           []
---

## Decision
Written for test coverage.

## Rejected
- **Nothing**

## Deciding constraint
Test coverage.

## Invalidated if
Tests change.

## Evidence
Asserted.
"@ -Encoding utf8
$b9_allRemoteP = Join-Path $b9_fxAll.RemoteRoot 'portable.git'
$b9_allRemoteW = Join-Path $b9_fxAll.RemoteRoot 'work.git'
git init --bare --initial-branch=main $b9_allRemoteP | Out-Null
if ($LASTEXITCODE -ne 0) { throw "git init --bare (all/portable) failed: $LASTEXITCODE" }
git init --bare --initial-branch=main $b9_allRemoteW | Out-Null
if ($LASTEXITCODE -ne 0) { throw "git init --bare (all/work) failed: $LASTEXITCODE" }

$b9_mapAll = [ordered]@{
    schemaVersion = 1; configVersion = 1
    canonicalRoot = $b9_wtAll; requiredRootPrefix = $b9_fxAll.VaultRoot; expectedVaultId = $b9_fxAll.VaultId
    eventLogPath = 'system\backup-events.jsonl'; denylistPath = $b9_denylist
    scopes = [ordered]@{
        portable = [ordered]@{
            root='Vault\portable'; gitDir=(Join-Path $b9_fxAll.GitDirRoot 'portable.git')
            remote=$b9_allRemoteP; branch='main'; mutexName='MemVaultBackupAllP'
            ownedPaths=@('.gitignore','.gitattributes','Vault/portable')
            excludedPaths=@('/Vault/work/'); userName='probe'; userEmail='probe@example.invalid'
        }
        work = [ordered]@{
            root='Vault\work'; gitDir=(Join-Path $b9_fxAll.GitDirRoot 'work.git')
            remote=$b9_allRemoteW; branch='main'; mutexName='MemVaultBackupAllW'
            ownedPaths=@('Vault/work')
            excludedPaths=@('/Vault/portable/'); userName='probe'; userEmail='probe@example.invalid'
        }
    }
}
Set-Content -LiteralPath (Join-Path $b9_fxAll.MappingDir '0001.json') -Value ($b9_mapAll | ConvertTo-Json -Depth 6) -Encoding utf8

$b9_allOut  = @(& pwsh -NoProfile -File $b9_backup -MappingDirectory $b9_fxAll.MappingDir -SessionId 'sess-all')
$b9_allObjs = @($b9_allOut | Where-Object { $_ -match '^\{' } | ForEach-Object { $_ | ConvertFrom-Json })
Assert-Equal -Expected 2 -Actual $b9_allObjs.Count -Message '-Scope all emits exactly two JSON objects'
Assert-True  -Condition ($b9_allObjs.scope -contains 'portable') -Message '-Scope all result contains portable scope'
Assert-True  -Condition ($b9_allObjs.scope -contains 'work')     -Message '-Scope all result contains work scope'
$b9_allP = ($b9_allObjs | Where-Object { $_.scope -eq 'portable' } | Select-Object -First 1)
$b9_allW = ($b9_allObjs | Where-Object { $_.scope -eq 'work' }     | Select-Object -First 1)
Assert-True  -Condition $b9_allP.ok -Message 'portable scope ok=true'
Assert-True  -Condition $b9_allW.ok -Message 'work scope ok=true'

# -Scope all: failure isolation — a bad work scope still yields a portable summary
$b9_fxFail  = New-TestVault -Name 'backup-fail'
$b9_wtFail  = $b9_fxFail.VaultRoot
Set-Content -LiteralPath (Join-Path $b9_wtFail '.gitignore')     -Value ".obsidian/`nsystem/" -Encoding utf8
Set-Content -LiteralPath (Join-Path $b9_wtFail '.gitattributes') -Value '*.md -text diff'     -Encoding utf8
New-Item -ItemType Directory -Path (Join-Path $b9_wtFail 'Vault\portable\memories') -Force | Out-Null
$b9_failRemoteP = Join-Path $b9_fxFail.RemoteRoot 'portable.git'
git init --bare --initial-branch=main $b9_failRemoteP | Out-Null
if ($LASTEXITCODE -ne 0) { throw "git init --bare (fail/portable) failed: $LASTEXITCODE" }

$b9_mapFail = [ordered]@{
    schemaVersion = 1; configVersion = 1
    canonicalRoot = $b9_wtFail; requiredRootPrefix = $b9_fxFail.VaultRoot; expectedVaultId = $b9_fxFail.VaultId
    eventLogPath = 'system\backup-events.jsonl'; denylistPath = $b9_denylist
    scopes = [ordered]@{
        portable = [ordered]@{
            root='Vault\portable'; gitDir=(Join-Path $b9_fxFail.GitDirRoot 'portable.git')
            remote=$b9_failRemoteP; branch='main'; mutexName='MemVaultBackupFailP'
            ownedPaths=@('.gitignore','.gitattributes','Vault/portable')
            excludedPaths=@('/Vault/work/'); userName='probe'; userEmail='probe@example.invalid'
        }
        work = [ordered]@{
            root='Vault\work-bad'; gitDir=(Join-Path $b9_fxFail.GitDirRoot 'work-bad.git')
            remote='file:///nonexistent-work-remote'; branch='main'; mutexName='MemVaultBackupFailW'
            ownedPaths=@('Vault/work-bad')
            excludedPaths=@(); userName='probe'; userEmail='probe@example.invalid'
        }
    }
}
Set-Content -LiteralPath (Join-Path $b9_fxFail.MappingDir '0001.json') -Value ($b9_mapFail | ConvertTo-Json -Depth 6) -Encoding utf8

$b9_failOut  = @(& pwsh -NoProfile -File $b9_backup -MappingDirectory $b9_fxFail.MappingDir -SessionId 'sess-fail')
$b9_failCode = $LASTEXITCODE
$b9_failObjs = @($b9_failOut | Where-Object { $_ -match '^\{' } | ForEach-Object { $_ | ConvertFrom-Json })
$b9_portableResult = $b9_failObjs | Where-Object { $_.scope -eq 'portable' } | Select-Object -First 1
$b9_workResult     = $b9_failObjs | Where-Object { $_.scope -eq 'work' }     | Select-Object -First 1
Assert-Equal -Expected 2 -Actual $b9_failObjs.Count -Message 'failure isolation: still emits two JSON objects'
Assert-True  -Condition $b9_portableResult.ok         -Message 'failure isolation: portable scope still succeeds'
Assert-True  -Condition (-not $b9_workResult.ok)      -Message 'failure isolation: work scope fails'
Assert-True  -Condition ($b9_workResult.errors.Count -gt 0) -Message 'failure isolation: work scope has errors'
Assert-True  -Condition ($b9_failCode -ne 0)          -Message 'failure isolation: exit code is non-zero when any scope fails'

# CRITICAL 2 — reconciliation must lint every file staging would actually include,
# not just the memories/inbox tiers. A file that lives outside those two tiers but
# still under an owned path (e.g. a stray file directly under the scope root) is
# never touched by the tier-scan loop above; only the owned-path enumeration added
# by the fix subjects it to the same admission gate. Without that fix this file
# would sail straight through Invoke-ScopeCommit (which has no admission/lint
# knowledge at all) and be committed.
$b9_fxOwned = New-TestVault -Name 'backup-owned'
$b9_wtOwned = $b9_fxOwned.VaultRoot
Set-Content -LiteralPath (Join-Path $b9_wtOwned '.gitignore')     -Value ".obsidian/`nsystem/" -Encoding utf8
Set-Content -LiteralPath (Join-Path $b9_wtOwned '.gitattributes') -Value '*.md -text diff'     -Encoding utf8
$b9_ownedRemote = Join-Path $b9_fxOwned.RemoteRoot 'portable.git'
git init --bare --initial-branch=main $b9_ownedRemote | Out-Null
if ($LASTEXITCODE -ne 0) { throw "git init --bare (owned) failed: $LASTEXITCODE" }

$b9_mapOwned = [ordered]@{
    schemaVersion = 1; configVersion = 1
    canonicalRoot = $b9_wtOwned; requiredRootPrefix = $b9_fxOwned.VaultRoot; expectedVaultId = $b9_fxOwned.VaultId
    eventLogPath = 'system\backup-events.jsonl'; denylistPath = $b9_denylist
    scopes = [ordered]@{
        portable = [ordered]@{
            root='Vault\portable'; gitDir=(Join-Path $b9_fxOwned.GitDirRoot 'portable.git')
            remote=$b9_ownedRemote; branch='main'; mutexName='MemVaultBackupOwnedP'
            ownedPaths=@('.gitignore','.gitattributes','Vault/portable')
            excludedPaths=@('/Vault/work/'); userName='probe'; userEmail='probe@example.invalid'
        }
    }
}
Set-Content -LiteralPath (Join-Path $b9_fxOwned.MappingDir '0001.json') -Value ($b9_mapOwned | ConvertTo-Json -Depth 6) -Encoding utf8

# a valid tier note so a clean run would otherwise succeed
$b9_ownedValid = @"
---
id:             mem-2026-08-19-owned-baseline
type:           pattern
title:          Owned baseline
scope:          portable
status:         active
created:        2026-08-19
source_session: manual
validated_by:   asserted
confidence:     low
supersedes:     []
tags:           []
---

## Decision
Baseline note for the owned-path lint test.

## Rejected
- **Nothing** - rejected because there was no alternative.

## Deciding constraint
None.

## Invalidated if
Never.

## Evidence
Asserted.
"@
Set-Content -LiteralPath (Join-Path $b9_wtOwned 'Vault\portable\memories\pattern--owned-baseline.md') -Value $b9_ownedValid -Encoding utf8

# a file outside memories/inbox, but inside the owned "Vault/portable" path -- the
# tier-scan loop never looks here, so only the CRITICAL 2 enumeration catches it
New-Item -ItemType Directory -Path (Join-Path $b9_wtOwned 'Vault\portable\orphan-notes') -Force | Out-Null
Set-Content -LiteralPath (Join-Path $b9_wtOwned 'Vault\portable\orphan-notes\leftover.md') `
    -Value 'no frontmatter, not in memories or inbox, but still under the owned Vault/portable path' -Encoding utf8

$b9_ownedOut = & pwsh -NoProfile -File $b9_backup -MappingDirectory $b9_fxOwned.MappingDir -Scope portable -SessionId 'sess-owned'
$b9_ownedR = ($b9_ownedOut -join "`n" | ConvertFrom-Json)
Assert-True -Condition (-not $b9_ownedR.ok) -Message 'CRITICAL 2: an unlinted file outside memories/inbox under an owned path blocks the scope'
Assert-True -Condition (($b9_ownedR.blocked -join ' ') -match 'leftover\.md') -Message 'CRITICAL 2: the blocking path names the orphan file'
Assert-True -Condition ($null -eq $b9_ownedR.commitSha) -Message 'CRITICAL 2: no commit sha is produced when the owned-path file is blocked'
Assert-True -Condition (-not $b9_ownedR.committed) -Message 'CRITICAL 2: nothing (not even the valid baseline note) is committed while the scope is blocked'

$b9_ownedGit = Join-Path $b9_fxOwned.GitDirRoot 'portable.git'
$b9_ownedHeadOut = git --git-dir=$b9_ownedGit --work-tree=$b9_wtOwned rev-parse --verify --quiet HEAD 2>&1
$b9_ownedHasHead = ($LASTEXITCODE -eq 0)
Assert-True -Condition (-not $b9_ownedHasHead) -Message 'CRITICAL 2: the gitDir has no HEAD at all -- the blocked scope never committed anything'

if ($b9_standaloneRun) { Write-TestSummary; exit (Get-TestFailureCount) }
