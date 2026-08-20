$fx = New-TestVault -Name 'commit'
$wt = $fx.VaultRoot
Set-Content -LiteralPath (Join-Path $wt '.gitignore')     -Value ".obsidian/`nsystem/" -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt '.gitattributes') -Value '*.md -text diff'      -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt 'Welcome.md')     -Value 'portable root'        -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\p1.md') -Value 'portable note' -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt 'Vault\work\memories\w1.md')     -Value 'work note'     -Encoding utf8

$remote = Join-Path $fx.RemoteRoot 'portable.git'
git init --bare --initial-branch=main $remote | Out-Null

$pGit = Join-Path $fx.GitDirRoot 'portable.git'
Initialize-VaultRepository -GitDir $pGit -WorkTree $wt -Remote $remote -Branch main `
    -ExcludedPaths @('/Vault/work/') -UserName 'probe' -UserEmail 'probe@example.invalid' | Out-Null

$policy = Invoke-ScopeCommit -GitDir $pGit -WorkTree $wt -Paths @('.gitignore','.gitattributes') `
    -Scope portable -SessionId 'sess-0001' -Branch main -Push
Assert-True  -Condition $policy.Committed -Message 'policy files commit'
Assert-True  -Condition $policy.Pushed -Message 'policy commit pushes'
Assert-True  -Condition $policy.Verified -Message 'remote ref matches local HEAD'
Assert-Equal -Expected 'reachable-fast-forward' -Actual $policy.RemoteState -Message 'remote state is fast-forward'

$base = Invoke-ScopeCommit -GitDir $pGit -WorkTree $wt -Paths @('Welcome.md','Vault/portable') `
    -Scope portable -SessionId 'sess-0002' -Branch main -Push
Assert-True -Condition $base.Committed -Message 'baseline commits'
$tree = @(git --git-dir=$pGit --work-tree=$wt ls-tree -r --name-only HEAD)
Assert-True -Condition ($tree -contains 'Vault/portable/memories/p1.md') -Message 'portable note is tracked'
Assert-True -Condition ($tree -notcontains 'Vault/work/memories/w1.md') -Message 'work note is never tracked by portable'

$msg = git --git-dir=$pGit log -1 --pretty=%s
Assert-True -Condition ($msg -match '^backup\(portable\): \d{4}-\d{2}-\d{2}T.+ \[sess-0002\]$') -Message 'commit message format is fixed and title-free'

$noop = Invoke-ScopeCommit -GitDir $pGit -WorkTree $wt -Paths @('Welcome.md') `
    -Scope portable -SessionId 'sess-0003' -Branch main -Push
Assert-True -Condition (-not $noop.Committed) -Message 'no commit is created when nothing changed'

# a path outside the declared set must be refused
Assert-Throws -Script {
    Invoke-ScopeCommit -GitDir $pGit -WorkTree $wt -Paths @('../outside.md') `
        -Scope portable -SessionId 'sess-0004' -Branch main
} -MatchPattern 'PATH_ESCAPES_WORKTREE' -Message 'a path escaping the working tree fails closed'

# unreachable remote leaves a local commit and a visible pending state
Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\p2.md') -Value 'second note' -Encoding utf8
git --git-dir=$pGit remote set-url origin (Join-Path $fx.RemoteRoot 'does-not-exist.git') | Out-Null
$offline = Invoke-ScopeCommit -GitDir $pGit -WorkTree $wt -Paths @('Vault/portable') `
    -Scope portable -SessionId 'sess-0005' -Branch main -Push
Assert-True  -Condition $offline.Committed -Message 'an unreachable remote still commits locally'
Assert-True  -Condition (-not $offline.Pushed) -Message 'an unreachable remote does not report a push'
Assert-Equal -Expected 'unreachable' -Actual $offline.RemoteState -Message 'unreachable remote is classified'
Assert-True  -Condition (-not $offline.Verified) -Message 'unreachable remote is never reported verified'

# PATH_LOOKS_LIKE_OPTION is rejected
Assert-Throws -Script {
    Invoke-ScopeCommit -GitDir $pGit -WorkTree $wt -Paths @('-dangerous') `
        -Scope portable -SessionId 'sess-0006' -Branch main
} -MatchPattern 'PATH_LOOKS_LIKE_OPTION' -Message 'a path beginning with dash is refused'

# diverged remote: local and remote have non-ancestor commits; function must not reconcile
$divergeRemote = Join-Path $fx.RemoteRoot 'diverge.git'
git init --bare --initial-branch=main $divergeRemote | Out-Null

$dGit = Join-Path $fx.GitDirRoot 'diverge.git'
Initialize-VaultRepository -GitDir $dGit -WorkTree $wt -Remote $divergeRemote -Branch main `
    -ExcludedPaths @('/Vault/work/') -UserName 'probe' -UserEmail 'probe@example.invalid' | Out-Null

# Seed remote and local in agreement
Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\d_seed.md') -Value 'seed' -Encoding utf8
$dSeed = Invoke-ScopeCommit -GitDir $dGit -WorkTree $wt `
    -Paths @('.gitignore','.gitattributes','Welcome.md','Vault/portable/memories/d_seed.md') `
    -Scope diverge -SessionId 'div-0001' -Branch main -Push
Assert-True -Condition $dSeed.Pushed -Message 'diverge fixture seed pushes'

# Advance remote via a second git dir pointing at the same bare remote
$d2Git = Join-Path $fx.GitDirRoot 'diverge2.git'
Initialize-VaultRepository -GitDir $d2Git -WorkTree $wt -Remote $divergeRemote -Branch main `
    -ExcludedPaths @('/Vault/work/') -UserName 'probe2' -UserEmail 'probe2@example.invalid' | Out-Null
# Pull objects from remote into d2Git's object store and align local main (fetch to FETCH_HEAD, then update-ref)
$dFetchOut = git --git-dir=$d2Git fetch origin main 2>&1
if ($LASTEXITCODE -ne 0) { throw "DIVERGE_FIXTURE_FETCH_FAILED: $dFetchOut" }
$dFetchSha = ((Get-Content (Join-Path $d2Git 'FETCH_HEAD') -Raw) -split '\s+')[0]
$dRefOut = git --git-dir=$d2Git update-ref refs/heads/main $dFetchSha 2>&1
if ($LASTEXITCODE -ne 0) { throw "DIVERGE_FIXTURE_UPDATEREF_FAILED: $dRefOut" }
# update-ref only moves the branch pointer; it does not touch d2Git's index, which is
# still empty from Initialize-VaultRepository. Sync the index to the new HEAD tree so
# the fixture reflects a real "remote advanced" repo rather than one whose index is
# silently missing every file HEAD already has (which would make the next commit look
# like it deletes them -- exactly what CRITICAL 1's index-cleanliness check must catch).
$dReadTreeOut = git --git-dir=$d2Git read-tree HEAD 2>&1
if ($LASTEXITCODE -ne 0) { throw "DIVERGE_FIXTURE_READTREE_FAILED: $dReadTreeOut" }
Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\d_remote.md') -Value 'remote advance' -Encoding utf8
$dRemoteAdv = Invoke-ScopeCommit -GitDir $d2Git -WorkTree $wt `
    -Paths @('Vault/portable/memories/d_remote.md') `
    -Scope diverge -SessionId 'div-0002' -Branch main -Push
Assert-True -Condition $dRemoteAdv.Pushed -Message 'diverge fixture remote advance pushes'

# Now create a local commit in the first git dir (remote has advanced past it)
Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\d_local.md') -Value 'local only' -Encoding utf8
$dLocalOnly = Invoke-ScopeCommit -GitDir $dGit -WorkTree $wt `
    -Paths @('Vault/portable/memories/d_local.md') `
    -Scope diverge -SessionId 'div-0003' -Branch main
Assert-True -Condition $dLocalOnly.Committed -Message 'diverge fixture local commit exists'

# Call with -Push: must detect divergence and refuse to push
$dDiv = Invoke-ScopeCommit -GitDir $dGit -WorkTree $wt -Paths @('Welcome.md') `
    -Scope diverge -SessionId 'div-0004' -Branch main -Push
Assert-Equal -Expected 'reachable-remote-diverged' -Actual $dDiv.RemoteState `
    -Message 'diverged remote is classified as reachable-remote-diverged'
Assert-True -Condition (-not $dDiv.Pushed)    -Message 'diverged remote is not pushed'
Assert-True -Condition (-not $dDiv.Verified)  -Message 'diverged remote is not verified'
Assert-True -Condition ($dDiv.Errors -contains 'REMOTE_DIVERGED_HUMAN_REVIEW_REQUIRED') `
    -Message 'diverged remote error is reported'
# Verify all seven interface properties are present
Assert-True -Condition ($null -ne $dDiv.PSObject.Properties['Staged'])     -Message 'result has Staged'
Assert-True -Condition ($null -ne $dDiv.PSObject.Properties['Committed'])  -Message 'result has Committed'
Assert-True -Condition ($null -ne $dDiv.PSObject.Properties['CommitSha'])  -Message 'result has CommitSha'
Assert-True -Condition ($null -ne $dDiv.PSObject.Properties['Pushed'])     -Message 'result has Pushed'
Assert-True -Condition ($null -ne $dDiv.PSObject.Properties['RemoteState'])-Message 'result has RemoteState'
Assert-True -Condition ($null -ne $dDiv.PSObject.Properties['Verified'])   -Message 'result has Verified'
Assert-True -Condition ($null -ne $dDiv.PSObject.Properties['Errors'])     -Message 'result has Errors'

# ---------------------------------------------------------------------------
# CRITICAL 1: a leftover/foreign index entry must block the commit outright.
# ---------------------------------------------------------------------------
$icRemote = Join-Path $fx.RemoteRoot 'indexclean.git'
git init --bare --initial-branch=main $icRemote | Out-Null

$icGit = Join-Path $fx.GitDirRoot 'indexclean.git'
Initialize-VaultRepository -GitDir $icGit -WorkTree $wt -Remote $icRemote -Branch main `
    -ExcludedPaths @('/Vault/work/') -UserName 'probe' -UserEmail 'probe@example.invalid' | Out-Null

Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\ic1.md') -Value 'ic baseline' -Encoding utf8
$icBase = Invoke-ScopeCommit -GitDir $icGit -WorkTree $wt `
    -Paths @('.gitignore', 'Vault/portable/memories/ic1.md') `
    -Scope portable -SessionId 'ic-0001' -Branch main
Assert-True -Condition $icBase.Committed -Message 'CRITICAL 1 fixture: baseline commit succeeds'
$icHeadBefore = (git --git-dir=$icGit rev-parse HEAD).Trim()

# Simulate a leftover entry from a crashed prior run (or any other code path) by
# staging an unrelated file directly, bypassing Invoke-ScopeCommit entirely.
# (Uses a portable-owned, non-ignored path -- Vault/work is excluded by this
# git dir's own info/exclude, and root/system are excluded by .gitignore.)
Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\inbox\foreign.md') -Value 'foreign leftover' -Encoding utf8
$icForeignAddOut = git --git-dir=$icGit --work-tree=$wt add -- Vault/portable/inbox/foreign.md 2>&1
if ($LASTEXITCODE -ne 0) { throw "TEST_FIXTURE_ADD_FAILED: $icForeignAddOut" }

Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\ic2.md') -Value 'ic second' -Encoding utf8
Assert-Throws -Script {
    Invoke-ScopeCommit -GitDir $icGit -WorkTree $wt -Paths @('Vault/portable/memories/ic2.md') `
        -Scope portable -SessionId 'ic-0002' -Branch main
} -MatchPattern 'INDEX_NOT_CLEAN:.*foreign\.md' -Message 'CRITICAL 1: a pre-staged foreign index entry throws INDEX_NOT_CLEAN naming it'

$icHeadAfter = (git --git-dir=$icGit rev-parse HEAD).Trim()
Assert-Equal -Expected $icHeadBefore -Actual $icHeadAfter -Message 'CRITICAL 1: no commit is created when the index holds an unexpected entry'

# ---------------------------------------------------------------------------
# CRITICAL 4: reconciliation must never commit an edit or deletion of an
# existing tracked note -- it must block and report instead.
# ---------------------------------------------------------------------------
$tcRemote = Join-Path $fx.RemoteRoot 'trackedchange.git'
git init --bare --initial-branch=main $tcRemote | Out-Null

$tcGit = Join-Path $fx.GitDirRoot 'trackedchange.git'
Initialize-VaultRepository -GitDir $tcGit -WorkTree $wt -Remote $tcRemote -Branch main `
    -ExcludedPaths @('/Vault/work/') -UserName 'probe' -UserEmail 'probe@example.invalid' | Out-Null

Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\tc1.md') -Value 'tracked original' -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\tc2.md') -Value 'tracked to remove' -Encoding utf8
$tcBase = Invoke-ScopeCommit -GitDir $tcGit -WorkTree $wt `
    -Paths @('.gitignore', 'Vault/portable/memories/tc1.md', 'Vault/portable/memories/tc2.md') `
    -Scope portable -SessionId 'tc-0001' -Branch main
Assert-True -Condition $tcBase.Committed -Message 'CRITICAL 4 fixture: baseline commit succeeds'
$tcHeadBefore = (git --git-dir=$tcGit rev-parse HEAD).Trim()

# A tracked note edited by a human in Obsidian: append (never overwrite) so the
# file's bytes change while nothing already on disk is destroyed.
Add-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\tc1.md') -Value 'edited by a human in Obsidian' -Encoding utf8
Assert-Throws -Script {
    Invoke-ScopeCommit -GitDir $tcGit -WorkTree $wt -Paths @('Vault/portable/memories/tc1.md') `
        -Scope portable -SessionId 'tc-0002' -Branch main
} -MatchPattern 'TRACKED_NOTE_CHANGED:.*tc1\.md' -Message 'CRITICAL 4: a modified tracked note blocks reconciliation'

$tcHeadAfterModify = (git --git-dir=$tcGit rev-parse HEAD).Trim()
Assert-Equal -Expected $tcHeadBefore -Actual $tcHeadAfterModify -Message 'CRITICAL 4: no commit is created when a tracked note is modified'
$tcStagedAfterModify = @(git --git-dir=$tcGit --work-tree=$wt diff --cached --name-only)
Assert-Equal -Expected 0 -Actual $tcStagedAfterModify.Count -Message 'CRITICAL 4: nothing is staged when a modified tracked note is detected'

# A tracked note removed from the working tree (e.g. by OneDrive conflict
# resolution). Represented WITHOUT deleting or moving anything: a second,
# freshly created (never-populated) work tree is pointed at the same git dir,
# so the already-tracked path is genuinely absent there -- no destructive
# operation of any kind is performed to construct this fixture.
$tcWt2 = Join-Path $fx.Root 'wt2-trackedchange'
New-Item -ItemType Directory -Path $tcWt2 -Force | Out-Null
Assert-Throws -Script {
    Invoke-ScopeCommit -GitDir $tcGit -WorkTree $tcWt2 -Paths @('Vault/portable/memories/tc2.md') `
        -Scope portable -SessionId 'tc-0003' -Branch main
} -MatchPattern 'TRACKED_NOTE_CHANGED:.*tc2\.md' -Message 'CRITICAL 4: a tracked note missing from the working tree blocks reconciliation'

$tcHeadAfterDelete = (git --git-dir=$tcGit rev-parse HEAD).Trim()
Assert-Equal -Expected $tcHeadBefore -Actual $tcHeadAfterDelete -Message 'CRITICAL 4: no commit is created when a tracked note is missing from disk'
$tcStagedAfterDelete = @(git --git-dir=$tcGit --work-tree=$wt diff --cached --name-only)
Assert-Equal -Expected 0 -Actual $tcStagedAfterDelete.Count -Message 'CRITICAL 4: nothing is staged when a tracked note is found missing from disk'
