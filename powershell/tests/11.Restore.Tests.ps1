Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

# Standalone guard: import helpers only when run directly, not via run-all.ps1
if (-not (Get-Command New-TestVault -ErrorAction SilentlyContinue)) {
    Import-Module (Join-Path $PSScriptRoot 'TestHelpers.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\automation\MemoryVault\MemoryVault.psd1') -Force
    Reset-TestState
    $r11_standaloneRun = $true
} else {
    $r11_standaloneRun = $false
}

Write-Host "`n--- 11.Restore.Tests.ps1 ---" -ForegroundColor Cyan

# ---------------------------------------------------------------------------
# Fixture: two scopes (portable + work), each committed and pushed to their
# respective bare remotes. The vault-marker and .obsidian are gitignored so
# they are intentionally absent from the restored tree.
# ---------------------------------------------------------------------------
$fx = New-TestVault -Name 'restore'
$wt = $fx.VaultRoot

Set-Content -LiteralPath (Join-Path $wt '.gitignore') `
    -Value ".obsidian/`nsystem/" -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\p1.md') `
    -Value 'portable note' -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt 'Vault\work\memories\w1.md') `
    -Value 'work note' -Encoding utf8

$r11_pRemote = Join-Path $fx.RemoteRoot 'portable.git'
$r11_wRemote = Join-Path $fx.RemoteRoot 'work.git'
# Finding 4: even fixture-setup native commands must be guarded; an unguarded
# failing `git init` here would make every downstream assertion pass vacuously.
$r11_pInitOut = git init --bare --initial-branch=main $r11_pRemote 2>&1
if ($LASTEXITCODE -ne 0) { throw "TEST_FIXTURE_GIT_INIT_FAILED: portable remote -- $r11_pInitOut" }
$r11_wInitOut = git init --bare --initial-branch=main $r11_wRemote 2>&1
if ($LASTEXITCODE -ne 0) { throw "TEST_FIXTURE_GIT_INIT_FAILED: work remote -- $r11_wInitOut" }

$r11_pGit = Join-Path $fx.GitDirRoot 'portable.git'
$r11_wGit = Join-Path $fx.GitDirRoot 'work.git'

Initialize-VaultRepository -GitDir $r11_pGit -WorkTree $wt -Remote $r11_pRemote -Branch main `
    -ExcludedPaths @('/Vault/work/') -UserName 'p-user' -UserEmail 'p@example.invalid' | Out-Null
Initialize-VaultRepository -GitDir $r11_wGit -WorkTree $wt -Remote $r11_wRemote -Branch main `
    -ExcludedPaths @('/Vault/portable/') -UserName 'w-user' -UserEmail 'w@example.invalid' | Out-Null

Invoke-ScopeCommit -GitDir $r11_pGit -WorkTree $wt `
    -Paths @('.gitignore', 'Vault\portable\memories\p1.md') `
    -Scope portable -SessionId 'setup' -Branch main -Push | Out-Null
Invoke-ScopeCommit -GitDir $r11_wGit -WorkTree $wt `
    -Paths @('.gitignore', 'Vault\work\memories\w1.md') `
    -Scope work -SessionId 'setup' -Branch main -Push | Out-Null

# ---------------------------------------------------------------------------
# Happy-path restore
# ---------------------------------------------------------------------------
$r11_dest = Join-Path $fx.Root 'restored'
$r11_r    = Restore-MemoryVault -PortableRemote $r11_pRemote -WorkRemote $r11_wRemote `
    -Destination $r11_dest -Branch main

Assert-True -Condition (Test-Path -LiteralPath (Join-Path $r11_dest 'Vault\portable\memories\p1.md')) `
    -Message 'R1: portable scope notes are restored'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $r11_dest 'Vault\work\memories\w1.md')) `
    -Message 'R1: work scope notes are restored'
Assert-True -Condition ($r11_r.NewVaultId -match '^[0-9a-f-]{36}$') `
    -Message 'R1: new vault marker is a valid GUID'
Assert-True -Condition ($r11_r.NewVaultId -ne $fx.VaultId) `
    -Message 'R1: restored marker differs from the original (minted fresh, not recovered)'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $r11_dest 'system\vault-marker.json')) `
    -Message 'R1: vault-marker.json is present in the restored tree'
Assert-True -Condition (Test-Path -LiteralPath $r11_r.MappingCandidatePath) `
    -Message 'R1: mapping candidate file is emitted'
Assert-True -Condition ($r11_r.IntentionallyAbsent -contains '.obsidian') `
    -Message 'R1: .obsidian is listed in IntentionallyAbsent'
Assert-True -Condition ($r11_r.IntentionallyAbsent -contains 'system/migration (combined manifest)') `
    -Message 'R1: combined manifest is listed in IntentionallyAbsent'
Assert-True -Condition ($r11_r.IntentionallyAbsent -contains 'system/backup-events.jsonl') `
    -Message 'R1: event log is listed in IntentionallyAbsent'
Assert-True -Condition ($r11_r.IntentionallyAbsent -contains `
    'system/vault-marker.json (original identity - regenerated, not recovered)') `
    -Message 'R1: original marker identity is listed as absent/regenerated'

# Ruling 1: no Git metadata of any kind inside the restored vault.
# .gitignore/.gitattributes/.gitmodules are valid tracked files, not metadata.
# We check (a) no .git* directories, (b) no file named exactly '.git' (worktree pointer).
$r11_gitStarDirs = @(Get-ChildItem -LiteralPath $r11_dest -Recurse -Force -Directory |
    Where-Object { $_.Name -like '.git*' })
Assert-Equal -Expected 0 -Actual $r11_gitStarDirs.Count `
    -Message 'Ruling1: restored tree contains no .git* directories'

$r11_gitPtrFiles = @(Get-ChildItem -LiteralPath $r11_dest -Recurse -Force -File |
    Where-Object { $_.Name -eq '.git' })
Assert-Equal -Expected 0 -Actual $r11_gitPtrFiles.Count `
    -Message 'Ruling1: restored tree contains no .git worktree pointer files'

$r11_gitRepoDirs = @(Get-ChildItem -LiteralPath $r11_dest -Recurse -Force -Directory |
    Where-Object {
        (Test-Path -LiteralPath (Join-Path $_.FullName 'HEAD')) -and
        (Test-Path -LiteralPath (Join-Path $_.FullName 'objects') -PathType Container)
    })
Assert-Equal -Expected 0 -Actual $r11_gitRepoDirs.Count `
    -Message 'Ruling1: restored tree contains no directory that looks like a git repository (HEAD+objects)'

# Ruling 1: reject git-dir root that is inside the destination (before any FS changes).
$r11_dest2 = Join-Path $fx.Root 'restored2'
Assert-Throws -Script {
    Restore-MemoryVault -PortableRemote $r11_pRemote -WorkRemote $r11_wRemote `
        -Destination $r11_dest2 -Branch main `
        -GitDirRoot (Join-Path $r11_dest2 'subdir')
} -MatchPattern 'GITDIR_INSIDE_DESTINATION' `
  -Message 'Ruling1: git-dir root inside destination is rejected'

# Ruling 2: Conflicts property present; identical .gitignore is not a conflict.
Assert-True -Condition ($null -ne $r11_r.Conflicts) `
    -Message 'Ruling2: Conflicts property is present in the result'
Assert-Equal -Expected 0 -Actual @($r11_r.Conflicts).Count `
    -Message 'Ruling2: identical .gitignore in both repos is not reported as a conflict'

# Ruling 3: RestoredFiles counts only clone-delivered files (not marker/mapping candidate).
Assert-Equal -Expected 3 -Actual $r11_r.RestoredFiles `
    -Message 'Ruling3: RestoredFiles=3 (.gitignore + p1.md + w1.md), not inflated by restore artifacts'

# DESTINATION_EXISTS: fail closed when destination already exists.
Assert-Throws -Script {
    Restore-MemoryVault -PortableRemote $r11_pRemote -WorkRemote $r11_wRemote `
        -Destination $r11_dest -Branch main
} -MatchPattern 'DESTINATION_EXISTS' `
  -Message 'DESTINATION_EXISTS: restoring into an existing directory fails closed'

# ---------------------------------------------------------------------------
# Finding 1: conflict detection must happen BEFORE any checkout, via blob-OID
# comparison (never `git show`). Two INDEPENDENT working trees each deliver
# 'shared/note.md' with different content, so the shared path has different
# blob OIDs in each repo -- this must be caught before the destination exists.
# ---------------------------------------------------------------------------
$r11_confPWt = Join-Path $fx.Root 'conflict-portable-wt'
$r11_confWWt = Join-Path $fx.Root 'conflict-work-wt'
New-Item -ItemType Directory -Path (Join-Path $r11_confPWt 'shared') -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $r11_confWWt 'shared') -Force | Out-Null
Set-Content -LiteralPath (Join-Path $r11_confPWt 'shared\note.md') -Value 'version A' -Encoding utf8
Set-Content -LiteralPath (Join-Path $r11_confWWt 'shared\note.md') -Value 'version B' -Encoding utf8

$r11_confPRemote = Join-Path $fx.RemoteRoot 'conflict-portable.git'
$r11_confWRemote = Join-Path $fx.RemoteRoot 'conflict-work.git'
$r11_confPInitOut = git init --bare --initial-branch=main $r11_confPRemote 2>&1
if ($LASTEXITCODE -ne 0) { throw "TEST_FIXTURE_GIT_INIT_FAILED: conflict-portable remote -- $r11_confPInitOut" }
$r11_confWInitOut = git init --bare --initial-branch=main $r11_confWRemote 2>&1
if ($LASTEXITCODE -ne 0) { throw "TEST_FIXTURE_GIT_INIT_FAILED: conflict-work remote -- $r11_confWInitOut" }

$r11_confPGit = Join-Path $fx.GitDirRoot 'conflict-portable.git'
$r11_confWGit = Join-Path $fx.GitDirRoot 'conflict-work.git'

Initialize-VaultRepository -GitDir $r11_confPGit -WorkTree $r11_confPWt -Remote $r11_confPRemote -Branch main `
    -ExcludedPaths @('/__unused__/') -UserName 'confp-user' -UserEmail 'confp@example.invalid' | Out-Null
Initialize-VaultRepository -GitDir $r11_confWGit -WorkTree $r11_confWWt -Remote $r11_confWRemote -Branch main `
    -ExcludedPaths @('/__unused__/') -UserName 'confw-user' -UserEmail 'confw@example.invalid' | Out-Null

Invoke-ScopeCommit -GitDir $r11_confPGit -WorkTree $r11_confPWt `
    -Paths @('shared\note.md') -Scope portable -SessionId 'setup' -Branch main -Push | Out-Null
Invoke-ScopeCommit -GitDir $r11_confWGit -WorkTree $r11_confWWt `
    -Paths @('shared\note.md') -Scope work -SessionId 'setup' -Branch main -Push | Out-Null

$r11_destConflict = Join-Path $fx.Root 'restored-conflict'
$r11_confThrew = $false
$r11_confMsg = ''
try {
    Restore-MemoryVault -PortableRemote $r11_confPRemote -WorkRemote $r11_confWRemote `
        -Destination $r11_destConflict -Branch main | Out-Null
} catch {
    $r11_confThrew = $true
    $r11_confMsg = $_.Exception.Message
}
Assert-True -Condition $r11_confThrew `
    -Message 'Finding1: differing content on a shared path throws instead of silently restoring'
Assert-True -Condition ($r11_confMsg -match 'RESTORE_CONFLICT') `
    -Message 'Finding1: the thrown error is prefixed RESTORE_CONFLICT:'
Assert-True -Condition ($r11_confMsg -match [regex]::Escape('shared/note.md')) `
    -Message 'Finding1: the offending path is named in the conflict message'
Assert-True -Condition (-not (Test-Path -LiteralPath $r11_destConflict)) `
    -Message 'Finding1: the destination was never created -- conflict detection ran before any checkout'

# ---------------------------------------------------------------------------
# Finding 2: a remote-delivered file at the marker path (or mapping-candidate
# path) must never be silently overwritten by restore's own minted artifacts.
# ---------------------------------------------------------------------------
$r11_mcPWt = Join-Path $fx.Root 'marker-collision-portable-wt'
$r11_mcWWt = Join-Path $fx.Root 'marker-collision-work-wt'
New-Item -ItemType Directory -Path (Join-Path $r11_mcPWt 'system') -Force | Out-Null
New-Item -ItemType Directory -Path $r11_mcWWt -Force | Out-Null
Set-Content -LiteralPath (Join-Path $r11_mcPWt 'system\vault-marker.json') `
    -Value '{"note":"delivered by a remote, not minted -- must not be overwritten"}' -Encoding utf8
Set-Content -LiteralPath (Join-Path $r11_mcWWt 'w-only.md') -Value 'work only note' -Encoding utf8

$r11_mcPRemote = Join-Path $fx.RemoteRoot 'marker-collision-portable.git'
$r11_mcWRemote = Join-Path $fx.RemoteRoot 'marker-collision-work.git'
$r11_mcPInitOut = git init --bare --initial-branch=main $r11_mcPRemote 2>&1
if ($LASTEXITCODE -ne 0) { throw "TEST_FIXTURE_GIT_INIT_FAILED: marker-collision-portable remote -- $r11_mcPInitOut" }
$r11_mcWInitOut = git init --bare --initial-branch=main $r11_mcWRemote 2>&1
if ($LASTEXITCODE -ne 0) { throw "TEST_FIXTURE_GIT_INIT_FAILED: marker-collision-work remote -- $r11_mcWInitOut" }

$r11_mcPGit = Join-Path $fx.GitDirRoot 'marker-collision-portable.git'
$r11_mcWGit = Join-Path $fx.GitDirRoot 'marker-collision-work.git'

Initialize-VaultRepository -GitDir $r11_mcPGit -WorkTree $r11_mcPWt -Remote $r11_mcPRemote -Branch main `
    -ExcludedPaths @('/__unused__/') -UserName 'mcp-user' -UserEmail 'mcp@example.invalid' | Out-Null
Initialize-VaultRepository -GitDir $r11_mcWGit -WorkTree $r11_mcWWt -Remote $r11_mcWRemote -Branch main `
    -ExcludedPaths @('/__unused__/') -UserName 'mcw-user' -UserEmail 'mcw@example.invalid' | Out-Null

Invoke-ScopeCommit -GitDir $r11_mcPGit -WorkTree $r11_mcPWt `
    -Paths @('system\vault-marker.json') -Scope portable -SessionId 'setup' -Branch main -Push | Out-Null
Invoke-ScopeCommit -GitDir $r11_mcWGit -WorkTree $r11_mcWWt `
    -Paths @('w-only.md') -Scope work -SessionId 'setup' -Branch main -Push | Out-Null

$r11_destMarkerCollision = Join-Path $fx.Root 'restored-marker-collision'
Assert-Throws -Script {
    Restore-MemoryVault -PortableRemote $r11_mcPRemote -WorkRemote $r11_mcWRemote `
        -Destination $r11_destMarkerCollision -Branch main
} -MatchPattern 'RESTORE_MARKER_COLLISION' `
  -Message 'Finding2: a remote-delivered vault-marker.json is not silently overwritten by the minted marker'

$r11_mmPWt = Join-Path $fx.Root 'mapping-collision-portable-wt'
$r11_mmWWt = Join-Path $fx.Root 'mapping-collision-work-wt'
New-Item -ItemType Directory -Path $r11_mmPWt -Force | Out-Null
New-Item -ItemType Directory -Path $r11_mmWWt -Force | Out-Null
Set-Content -LiteralPath (Join-Path $r11_mmPWt 'restore-mapping-candidate.json') `
    -Value '{"note":"delivered by a remote, not minted -- must not be overwritten"}' -Encoding utf8
Set-Content -LiteralPath (Join-Path $r11_mmWWt 'w-only.md') -Value 'work only note' -Encoding utf8

$r11_mmPRemote = Join-Path $fx.RemoteRoot 'mapping-collision-portable.git'
$r11_mmWRemote = Join-Path $fx.RemoteRoot 'mapping-collision-work.git'
$r11_mmPInitOut = git init --bare --initial-branch=main $r11_mmPRemote 2>&1
if ($LASTEXITCODE -ne 0) { throw "TEST_FIXTURE_GIT_INIT_FAILED: mapping-collision-portable remote -- $r11_mmPInitOut" }
$r11_mmWInitOut = git init --bare --initial-branch=main $r11_mmWRemote 2>&1
if ($LASTEXITCODE -ne 0) { throw "TEST_FIXTURE_GIT_INIT_FAILED: mapping-collision-work remote -- $r11_mmWInitOut" }

$r11_mmPGit = Join-Path $fx.GitDirRoot 'mapping-collision-portable.git'
$r11_mmWGit = Join-Path $fx.GitDirRoot 'mapping-collision-work.git'

Initialize-VaultRepository -GitDir $r11_mmPGit -WorkTree $r11_mmPWt -Remote $r11_mmPRemote -Branch main `
    -ExcludedPaths @('/__unused__/') -UserName 'mmp-user' -UserEmail 'mmp@example.invalid' | Out-Null
Initialize-VaultRepository -GitDir $r11_mmWGit -WorkTree $r11_mmWWt -Remote $r11_mmWRemote -Branch main `
    -ExcludedPaths @('/__unused__/') -UserName 'mmw-user' -UserEmail 'mmw@example.invalid' | Out-Null

Invoke-ScopeCommit -GitDir $r11_mmPGit -WorkTree $r11_mmPWt `
    -Paths @('restore-mapping-candidate.json') -Scope portable -SessionId 'setup' -Branch main -Push | Out-Null
Invoke-ScopeCommit -GitDir $r11_mmWGit -WorkTree $r11_mmWWt `
    -Paths @('w-only.md') -Scope work -SessionId 'setup' -Branch main -Push | Out-Null

$r11_destMappingCollision = Join-Path $fx.Root 'restored-mapping-collision'
Assert-Throws -Script {
    Restore-MemoryVault -PortableRemote $r11_mmPRemote -WorkRemote $r11_mmWRemote `
        -Destination $r11_destMappingCollision -Branch main
} -MatchPattern 'RESTORE_MAPPING_CANDIDATE_COLLISION' `
  -Message 'Finding2: a remote-delivered restore-mapping-candidate.json is not silently overwritten'

# ---------------------------------------------------------------------------
# Finding 3: reverse containment (destination inside the git-dir root) must
# also be rejected, and a sibling that merely shares a name PREFIX must NOT
# be falsely rejected in either direction.
# ---------------------------------------------------------------------------
$r11_destRevContainment = Join-Path $fx.Root 'rev-containment-dest'
Assert-Throws -Script {
    Restore-MemoryVault -PortableRemote $r11_pRemote -WorkRemote $r11_wRemote `
        -Destination $r11_destRevContainment -Branch main `
        -GitDirRoot $fx.Root
} -MatchPattern 'DESTINATION_INSIDE_GITDIR' `
  -Message 'Finding3: destination inside the git-dir root is rejected (reverse containment)'

Assert-True -Condition (-not (Test-Path -LiteralPath $r11_destRevContainment)) `
    -Message 'Finding3: destination was never created when reverse containment is rejected'

$r11_destSibling = Join-Path $fx.Root 'vault-restore'
$r11_gdrSibling  = Join-Path $fx.Root 'vault-restore-gitdirs'
$r11_sibThrew = $false
$r11_sibMsg = ''
try {
    Restore-MemoryVault -PortableRemote $r11_pRemote -WorkRemote $r11_wRemote `
        -Destination $r11_destSibling -Branch main -GitDirRoot $r11_gdrSibling | Out-Null
} catch {
    $r11_sibThrew = $true
    $r11_sibMsg = $_.Exception.Message
}
Assert-True -Condition (-not $r11_sibThrew) `
    -Message "Finding3: a sibling sharing only a name prefix is accepted, not falsely rejected (msg='$r11_sibMsg')"
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $r11_destSibling 'Vault\portable\memories\p1.md')) `
    -Message 'Finding3: the sibling-git-dir-root restore actually completed successfully'

# ---------------------------------------------------------------------------
# Finding 6: the credential scrub must also redact the bare-token userinfo
# form (https://TOKEN@host/path), not just the user:pass@host form. Per the
# brief, this environment's tooling redacts credential-looking substrings in
# DISPLAYED output, so these assertions compare string values programmatically
# rather than relying on reading console/terminal text.
# ---------------------------------------------------------------------------
$r11_restoreScriptPath = Join-Path $PSScriptRoot '..\automation\MemoryVault\Public\Restore-MemoryVault.ps1'
$r11_scrubSrc = [System.IO.File]::ReadAllText((Resolve-Path $r11_restoreScriptPath).Path)
$r11_scrubMatch = [regex]::Match($r11_scrubSrc, '(?s)(function local:Invoke-CredentialScrub \{.*?\n\s*\})')
if (-not $r11_scrubMatch.Success) { throw 'Could not locate Invoke-CredentialScrub in Restore-MemoryVault.ps1' }
Invoke-Expression ($r11_scrubMatch.Groups[1].Value -replace 'function local:', 'function ')

$r11_fakeToken = 'FAKETOKEN99'
$r11_bareTokenUrl = "https://$r11_fakeToken@host.example.invalid/o/r.git"
$r11_scrubbedBareToken = Invoke-CredentialScrub -Text $r11_bareTokenUrl
Assert-True -Condition (-not $r11_scrubbedBareToken.Contains($r11_fakeToken)) `
    -Message 'Finding6: bare-token userinfo (https://TOKEN@host) does not survive credential scrub'

$r11_fakeUser = 'fakeuser'
$r11_fakePass = 'FAKEPW1'
$r11_colonUrl = "https://${r11_fakeUser}:${r11_fakePass}@host.example.invalid/o/r.git"
$r11_scrubbedColon = Invoke-CredentialScrub -Text $r11_colonUrl
Assert-True -Condition (-not $r11_scrubbedColon.Contains($r11_fakePass)) `
    -Message 'Finding6: user:pass@host userinfo still does not survive credential scrub (regression check)'

# ---------------------------------------------------------------------------
if ($r11_standaloneRun) { Write-TestSummary }
