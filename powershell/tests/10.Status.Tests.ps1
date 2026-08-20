Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

# Standalone support: when run directly (not dot-sourced by run-all.ps1)
# load the harness and module, then clean up after ourselves.
if (-not (Get-Command New-TestVault -ErrorAction SilentlyContinue)) {
    Import-Module (Join-Path $PSScriptRoot 'TestHelpers.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\automation\MemoryVault\MemoryVault.psd1') -Force
    Reset-TestState
    $s10_standaloneRun = $true
} else {
    $s10_standaloneRun = $false
}

Write-Host "`n--- 10.Status.Tests.ps1 ---" -ForegroundColor Cyan

# ---------------------------------------------------------------------------
# Fixture: one vault with only a 'portable' scope (Ruling 3: mapping drives
# the scope list, not a hardcoded array; the default '-Scope all' must work
# against this single-scope mapping without error).
# ---------------------------------------------------------------------------
$fx = New-TestVault -Name 'status'
$wt = $fx.VaultRoot

Set-Content -LiteralPath (Join-Path $wt '.gitignore') -Value ".obsidian/`nsystem/" -Encoding utf8

$s10_remote = Join-Path $fx.RemoteRoot 'portable.git'
git init --bare --initial-branch=main $s10_remote 2>&1 | Out-Null

$s10_pGit = Join-Path $fx.GitDirRoot 'portable.git'

$s10_map = [ordered]@{
    schemaVersion    = 1
    configVersion    = 1
    canonicalRoot    = $wt
    requiredRootPrefix = $wt
    expectedVaultId  = $fx.VaultId
    eventLogPath     = 'system\backup-events.jsonl'
    scopes           = [ordered]@{
        portable = [ordered]@{
            root         = 'Vault\portable'
            gitDir       = $s10_pGit
            remote       = $s10_remote
            branch       = 'main'
            mutexName    = 'MemoryVaultStatusTest'
            ownedPaths   = @('.gitignore')
            excludedPaths = @('/Vault/work/')
            userName     = 'probe'
            userEmail    = 'probe@example.invalid'
        }
    }
}
Set-Content -LiteralPath (Join-Path $fx.MappingDir '0001.json') `
    -Value ($s10_map | ConvertTo-Json -Depth 6) -Encoding utf8

Initialize-VaultRepository `
    -GitDir $s10_pGit -WorkTree $wt -Remote $s10_remote -Branch main `
    -ExcludedPaths @('/Vault/work/') -UserName 'probe' -UserEmail 'probe@example.invalid' |
    Out-Null

# ---------------------------------------------------------------------------
# Case 1: fresh repo — no commits yet.
# Also proves Ruling 2 no-log-file path: LastEvent and LastError must be $null
# when the event log file does not exist (the tool must not error out).
# ---------------------------------------------------------------------------
$s10_s0 = Get-BackupStatus -MappingDirectory $fx.MappingDir -Scope portable

Assert-Equal -Expected 'no-commits' -Actual $s10_s0.HeadRelation `
    -Message 'S0: fresh repository reports no-commits'
Assert-Equal -Expected 'portable' -Actual $s10_s0.Scope `
    -Message 'S0: Scope property echoes the requested scope'
Assert-Equal -Expected $null -Actual $s10_s0.LocalHead `
    -Message 'S0: LocalHead is null before first commit'

# Ruling 2 — no-log-file sub-case: must succeed and return nulls, not throw.
Assert-Equal -Expected $null -Actual $s10_s0.LastEvent `
    -Message 'S0 (Ruling 2): no log file — LastEvent is null'
Assert-Equal -Expected $null -Actual $s10_s0.LastError `
    -Message 'S0 (Ruling 2): no log file — LastError is null'

# ---------------------------------------------------------------------------
# Case 2: one unpushed commit — local-ahead with PendingCommits = 1.
# ---------------------------------------------------------------------------
Invoke-ScopeCommit -GitDir $s10_pGit -WorkTree $wt -Paths @('.gitignore') `
    -Scope portable -SessionId 'sess-status-test' -Branch main | Out-Null

$s10_s1 = Get-BackupStatus -MappingDirectory $fx.MappingDir -Scope portable

Assert-Equal -Expected 'local-ahead' -Actual $s10_s1.HeadRelation `
    -Message 'S1: unpushed commit is local-ahead'
Assert-Equal -Expected 1 -Actual $s10_s1.PendingCommits `
    -Message 'S1: PendingCommits is 1 for one unpushed commit'
Assert-True -Condition ($null -ne $s10_s1.LocalHead) `
    -Message 'S1: LocalHead is set after first commit'

# ---------------------------------------------------------------------------
# Case 3: after push — in-sync with PendingCommits = 0.
# ---------------------------------------------------------------------------
git --git-dir=$s10_pGit push origin main:main 2>&1 | Out-Null

$s10_s2 = Get-BackupStatus -MappingDirectory $fx.MappingDir -Scope portable

Assert-Equal -Expected 'in-sync' -Actual $s10_s2.HeadRelation `
    -Message 'S2: after push the relation is in-sync'
Assert-Equal -Expected 0 -Actual $s10_s2.PendingCommits `
    -Message 'S2: PendingCommits is 0 after push'
Assert-Equal -Expected $s10_s1.LocalHead -Actual $s10_s2.LocalHead `
    -Message 'S2: LocalHead matches the commit SHA'
Assert-Equal -Expected $s10_s2.LocalHead -Actual $s10_s2.RemoteHead `
    -Message 'S2: RemoteHead matches LocalHead when in-sync'

# ---------------------------------------------------------------------------
# Case 4 — Ruling 1 proof: remote unreachable.
# HeadRelation must be 'unknown'; PendingCommits must be $null, never 0.
# A confident "nothing pending" answer from a tool that failed to measure it
# is the exact defect Ruling 1 exists to prevent.
# ---------------------------------------------------------------------------
git --git-dir=$s10_pGit remote set-url origin (Join-Path $fx.RemoteRoot 'gone.git') 2>&1 | Out-Null

$s10_s3 = Get-BackupStatus -MappingDirectory $fx.MappingDir -Scope portable

Assert-Equal -Expected 'unknown' -Actual $s10_s3.HeadRelation `
    -Message 'S3 (Ruling 1): unreachable remote reports unknown, never in-sync'
Assert-Equal -Expected $null -Actual $s10_s3.PendingCommits `
    -Message 'S3 (Ruling 1): PendingCommits is $null (not 0) when remote is unreachable'
Assert-True -Condition ($s10_s3.PendingCommits -ne 0) `
    -Message 'S3 (Ruling 1): PendingCommits is explicitly not 0 when unreachable'

# ---------------------------------------------------------------------------
# Case 5 — Ruling 2 proof: malformed / partially-written event log line.
# Must be surfaced in LastError, not silently ignored.
# A mid-append truncation is an expected concurrent-write condition; ignoring
# it would cause the tool to report "no errors" from a log it could not read.
# ---------------------------------------------------------------------------
$s10_logPath = Join-Path $wt 'system\backup-events.jsonl'
Add-Content -LiteralPath $s10_logPath -Value '{"timestamp":"2026-08-19T10:00:00Z","ok":true,"type":"backup"}' -Encoding utf8
# Truncated line simulating a partial / concurrent append
Add-Content -LiteralPath $s10_logPath -Value '{"timestamp":"2026-08-19T10:00:01Z"' -Encoding utf8

$s10_s4 = Get-BackupStatus -MappingDirectory $fx.MappingDir -Scope portable

Assert-True -Condition ($null -ne $s10_s4.LastError) `
    -Message 'S4 (Ruling 2): malformed event log line is reported in LastError (not silently skipped)'
Assert-True -Condition ([bool]($s10_s4.LastError -match 'MALFORMED_EVENT_LINE')) `
    -Message 'S4 (Ruling 2): LastError carries the MALFORMED_EVENT_LINE indicator'
Assert-True -Condition ($null -ne $s10_s4.LastEvent) `
    -Message 'S4 (Ruling 2): valid event before the malformed line is still in LastEvent'

# ---------------------------------------------------------------------------
# Case 6 — backup-status.v1.ps1 script integration test.
# Ruling 3 proof: -Scope all (the default) uses the mapping's scope list, so
# the script emits exactly one object (mapping contains only 'portable').
# ---------------------------------------------------------------------------
$s10_script = Join-Path $PSScriptRoot '..\automation\backup-status.v1.ps1'

$s10_rawAll = @(& pwsh -NoProfile -File $s10_script -MappingDirectory $fx.MappingDir 2>&1)
$s10_objsAll = @($s10_rawAll | Where-Object { $_ -match '^\{' } |
    ForEach-Object { $_ | ConvertFrom-Json })
Assert-Equal -Expected 1 -Actual $s10_objsAll.Count `
    -Message 'S5 (Ruling 3): -Scope all emits exactly 1 object when mapping has only portable'
Assert-Equal -Expected 'portable' -Actual $s10_objsAll[0].Scope `
    -Message 'S5 (Ruling 3): the single object has Scope=portable'

$s10_rawPortable = @(& pwsh -NoProfile -File $s10_script `
    -MappingDirectory $fx.MappingDir -Scope portable 2>&1)
$s10_objsPortable = @($s10_rawPortable | Where-Object { $_ -match '^\{' } |
    ForEach-Object { $_ | ConvertFrom-Json })
Assert-Equal -Expected 1 -Actual $s10_objsPortable.Count `
    -Message 'S5: -Scope portable emits exactly 1 object'
Assert-Equal -Expected 'portable' -Actual $s10_objsPortable[0].Scope `
    -Message 'S5: script result Scope field matches'

# ---------------------------------------------------------------------------
# Finding 1 — Select-GitCountLine helper: robust to mixed diagnostic output.
# ---------------------------------------------------------------------------

# F1a: diagnostic line preceding the count — count is correctly extracted.
$s10_f1a = Select-GitCountLine @('hint: use --recurse-submodules to see changes', '3')
Assert-Equal -Expected 3 -Actual $s10_f1a `
    -Message 'F1a: Select-GitCountLine extracts the integer from mixed output'

# F1b: only diagnostic lines, no count — returns $null without throwing.
$s10_f1b        = $null
$s10_noThrow1   = $true
try   { $s10_f1b = Select-GitCountLine @('hint: something', 'warning: detached HEAD') }
catch { $s10_noThrow1 = $false }
Assert-Equal -Expected $null -Actual $s10_f1b `
    -Message 'F1b: Select-GitCountLine returns $null when no count line is present'
Assert-True -Condition $s10_noThrow1 `
    -Message 'F1b: Select-GitCountLine does not throw when no count line is present'

# ---------------------------------------------------------------------------
# Finding 2 — Select-GitRemoteHead helper: robust to mixed diagnostic output.
# ---------------------------------------------------------------------------

# F2a: diagnostic line before the sha-tab-ref line — correct SHA is extracted.
$s10_sha = 'a' * 40   # 40 hex chars (all 'a'), matches [0-9a-f]{40}
$s10_f2a = Select-GitRemoteHead @('hint: something', "$s10_sha`trefs/heads/main")
Assert-Equal -Expected $s10_sha -Actual $s10_f2a `
    -Message 'F2a: Select-GitRemoteHead extracts the 40-hex SHA from mixed output'

# F2b: no valid SHA line — returns $null rather than garbage.
$s10_f2b = Select-GitRemoteHead @('hint: something', 'warning: no remote refs')
Assert-Equal -Expected $null -Actual $s10_f2b `
    -Message 'F2b: Select-GitRemoteHead returns $null when no valid SHA line is present'

# ---------------------------------------------------------------------------
# Finding 3 — genuine ok:false error is preserved when a malformed line follows.
# ---------------------------------------------------------------------------

# The S4 fixture log already has: ok:true line, then a malformed line.
# Append a real ok:false record followed by a second malformed line.
# LastError must carry the genuine error; ParseError must carry the malformed indicator.
$s10_logPathF3 = Join-Path $wt 'system\backup-events.jsonl'
Add-Content -LiteralPath $s10_logPathF3 `
    -Value '{"timestamp":"2026-08-19T10:00:02Z","ok":false,"type":"backup","error":"disk full"}' `
    -Encoding utf8
Add-Content -LiteralPath $s10_logPathF3 `
    -Value '{"timestamp":"2026-08-19T10:00:03Z"' `
    -Encoding utf8

$s10_s6 = Get-BackupStatus -MappingDirectory $fx.MappingDir -Scope portable

Assert-True -Condition ([bool]($s10_s6.LastError -notmatch 'MALFORMED_EVENT_LINE')) `
    -Message 'F3: LastError carries the genuine ok:false error, not MALFORMED_EVENT_LINE'
Assert-True -Condition ([bool]($s10_s6.LastError -match '"ok":false')) `
    -Message 'F3: LastError content is from the ok:false record'
Assert-True -Condition ($null -ne $s10_s6.ParseError) `
    -Message 'F3: ParseError is populated when a malformed line is present'
Assert-True -Condition ([bool]($s10_s6.ParseError -match 'MALFORMED_EVENT_LINE')) `
    -Message 'F3: ParseError carries the MALFORMED_EVENT_LINE indicator'

# ---------------------------------------------------------------------------
# Finding 4 — a missing or corrupt git dir must report
# HeadRelation = 'unknown', and must NEVER report the confident 'no-commits'
# answer. 'no-commits' is a specific claim -- "I opened this repository and
# it genuinely has no commits" -- and a git dir that cannot be opened at all
# was never inspected, so reporting no-commits for it would be a false
# all-clear about a repository that may be missing, corrupted, or unreadable.
# Uses its own isolated fixture so Cases 1-6 / Findings 1-3 above are untouched.
# ---------------------------------------------------------------------------
$s10_fxG4 = New-TestVault -Name 'status-brokengit'
$s10_wtG4 = $s10_fxG4.VaultRoot

# F4a: gitDir path was never created at all ("missing").
$s10_gitMissing = Join-Path $s10_fxG4.GitDirRoot 'portable-missing.git'

$s10_mapG4a = [ordered]@{
    schemaVersion    = 1
    configVersion    = 1
    canonicalRoot    = $s10_wtG4
    requiredRootPrefix = $s10_wtG4
    expectedVaultId  = $s10_fxG4.VaultId
    eventLogPath     = 'system\backup-events.jsonl'
    scopes           = [ordered]@{
        portable = [ordered]@{
            root         = 'Vault\portable'
            gitDir       = $s10_gitMissing
            remote       = (Join-Path $s10_fxG4.RemoteRoot 'portable-missing.git')
            branch       = 'main'
            mutexName    = 'MemoryVaultStatusBrokenGitTestA'
            ownedPaths   = @()
            excludedPaths = @('/Vault/work/')
            userName     = 'probe'
            userEmail    = 'probe@example.invalid'
        }
    }
}
Set-Content -LiteralPath (Join-Path $s10_fxG4.MappingDir '0001.json') `
    -Value ($s10_mapG4a | ConvertTo-Json -Depth 6) -Encoding utf8

$s10_sMissing = Get-BackupStatus -MappingDirectory $s10_fxG4.MappingDir -Scope portable

Assert-Equal -Expected 'unknown' -Actual $s10_sMissing.HeadRelation `
    -Message 'F4a: a missing git dir reports unknown, never no-commits'
Assert-Equal -Expected $null -Actual $s10_sMissing.PendingCommits `
    -Message 'F4a: PendingCommits is $null (not 0) for a missing git dir'
Assert-True -Condition ($s10_sMissing.HeadRelation -ne 'no-commits') `
    -Message 'F4a: a missing git dir is explicitly not reported as no-commits'
Assert-True -Condition ($null -ne $s10_sMissing.LastError -and [bool]($s10_sMissing.LastError -match 'GIT_DIR_INVALID')) `
    -Message 'F4a: LastError carries the GIT_DIR_INVALID diagnostic'

# F4b: gitDir path exists on disk but holds no git repository ("corrupt").
$s10_gitCorrupt = Join-Path $s10_fxG4.GitDirRoot 'portable-corrupt.git'
New-Item -ItemType Directory -Path $s10_gitCorrupt -Force | Out-Null
Set-Content -LiteralPath (Join-Path $s10_gitCorrupt 'not-a-real-gitdir.txt') -Value 'not a git repository' -Encoding utf8

$s10_mapG4b = [ordered]@{
    schemaVersion    = 1
    configVersion    = 2
    canonicalRoot    = $s10_wtG4
    requiredRootPrefix = $s10_wtG4
    expectedVaultId  = $s10_fxG4.VaultId
    eventLogPath     = 'system\backup-events.jsonl'
    scopes           = [ordered]@{
        portable = [ordered]@{
            root         = 'Vault\portable'
            gitDir       = $s10_gitCorrupt
            remote       = (Join-Path $s10_fxG4.RemoteRoot 'portable-corrupt.git')
            branch       = 'main'
            mutexName    = 'MemoryVaultStatusBrokenGitTestB'
            ownedPaths   = @()
            excludedPaths = @('/Vault/work/')
            userName     = 'probe'
            userEmail    = 'probe@example.invalid'
        }
    }
}
Set-Content -LiteralPath (Join-Path $s10_fxG4.MappingDir '0002.json') `
    -Value ($s10_mapG4b | ConvertTo-Json -Depth 6) -Encoding utf8

$s10_sCorrupt = Get-BackupStatus -MappingDirectory $s10_fxG4.MappingDir -Scope portable

Assert-Equal -Expected 'unknown' -Actual $s10_sCorrupt.HeadRelation `
    -Message 'F4b: a corrupt (non-git) git dir reports unknown, never no-commits'
Assert-Equal -Expected $null -Actual $s10_sCorrupt.PendingCommits `
    -Message 'F4b: PendingCommits is $null (not 0) for a corrupt git dir'
Assert-True -Condition ($s10_sCorrupt.HeadRelation -ne 'no-commits') `
    -Message 'F4b: a corrupt git dir is explicitly not reported as no-commits'
Assert-True -Condition ($null -ne $s10_sCorrupt.LastError -and [bool]($s10_sCorrupt.LastError -match 'GIT_DIR_INVALID')) `
    -Message 'F4b: LastError carries the GIT_DIR_INVALID diagnostic'

# ---------------------------------------------------------------------------
if ($s10_standaloneRun) { Write-TestSummary }
