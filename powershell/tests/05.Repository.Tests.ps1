$fx = New-TestVault -Name 'repository'
$wt = $fx.VaultRoot

Set-Content -LiteralPath (Join-Path $wt '.gitignore')      -Value ".obsidian/`nsystem/" -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt '.gitattributes')  -Value '*.md -text diff'      -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt 'Welcome.md')      -Value 'portable root'        -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt 'Memory_System_Architecture_v2.md') -Value 'work root' -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt 'Vault\portable\memories\p1.md') -Value 'portable note' -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt 'Vault\work\memories\w1.md')     -Value 'work note'     -Encoding utf8

$pGit = Join-Path $fx.GitDirRoot 'portable.git'
$wGit = Join-Path $fx.GitDirRoot 'work.git'

$rp = Initialize-VaultRepository -GitDir $pGit -WorkTree $wt `
    -Remote (Join-Path $fx.RemoteRoot 'portable.git') -Branch main `
    -ExcludedPaths @('/Vault/work/','/Memory_System_Architecture_v2.md') `
    -UserName 'probe-portable' -UserEmail 'probe-portable@example.invalid'
Initialize-VaultRepository -GitDir $wGit -WorkTree $wt `
    -Remote (Join-Path $fx.RemoteRoot 'work.git') -Branch main `
    -ExcludedPaths @('/Vault/portable/','/Welcome.md') `
    -UserName 'probe-work' -UserEmail 'probe-work@example.invalid' | Out-Null

Assert-True -Condition $rp.Created -Message 'portable repository is created'
Assert-True -Condition (Test-Path -LiteralPath $rp.ExcludeFile) -Message 'info/exclude is written'

Assert-Equal -Expected 'false' -Actual (git --git-dir=$pGit config core.bare) -Message 'core.bare is false'
Assert-Equal -Expected 'false' -Actual (git --git-dir=$pGit config core.autocrlf) -Message 'core.autocrlf is false'
Assert-Equal -Expected 'true'  -Actual (git --git-dir=$pGit config credential.https://github.com.useHttpPath) -Message 'useHttpPath is enabled per repository'
Assert-Equal -Expected 'probe-portable' -Actual (git --git-dir=$pGit config user.name) -Message 'repository-local identity is set'

$dotGit = @(Get-ChildItem -LiteralPath $wt -Force | Where-Object { $_.Name -eq '.git' })
Assert-Equal -Expected 0 -Actual $dotGit.Count -Message 'no .git entry is created in the working tree'

# A6 regression: even the dangerous command must not cross scopes
$pAll = @(git --git-dir=$pGit --work-tree=$wt add -A --dry-run) -join "`n"
Assert-True -Condition ($pAll -notmatch 'Vault/work/') -Message 'portable add -A does not reach work notes'
Assert-True -Condition ($pAll -notmatch 'Memory_System_Architecture_v2\.md') -Message 'portable add -A does not reach work root docs'
Assert-True -Condition ($pAll -match 'Vault/portable/memories/p1\.md') -Message 'portable add -A still sees its own notes'

$wAll = @(git --git-dir=$wGit --work-tree=$wt add -A --dry-run) -join "`n"
Assert-True -Condition ($wAll -notmatch 'Vault/portable/') -Message 'work add -A does not reach portable notes'
Assert-True -Condition ($wAll -notmatch 'Welcome\.md') -Message 'work add -A does not reach portable root docs'
Assert-True -Condition ($wAll -match 'Vault/work/memories/w1\.md') -Message 'work add -A still sees its own notes'

# .gitignore still handles the common exclusions
Assert-True -Condition ($pAll -notmatch '\.obsidian') -Message 'shared gitignore excludes .obsidian'
Assert-True -Condition ($pAll -notmatch 'system/')    -Message 'shared gitignore excludes root system'

# re-running is safe and does not recreate
$again = Initialize-VaultRepository -GitDir $pGit -WorkTree $wt `
    -Remote (Join-Path $fx.RemoteRoot 'portable.git') -Branch main `
    -ExcludedPaths @('/Vault/work/','/Memory_System_Architecture_v2.md') `
    -UserName 'probe-portable' -UserEmail 'probe-portable@example.invalid'
Assert-True -Condition (-not $again.Created) -Message 'initialisation is idempotent'

# Guard: git config on a non-git dir must throw GIT_CONFIG_FAILED
# Create a stub that has HEAD (so git init is skipped) but a 'config' directory
# (not file) so that git config cannot write to it and exits non-zero.
$badGit = Join-Path $fx.GitDirRoot 'not-a-git-dir'
New-Item -ItemType Directory -Path $badGit -Force | Out-Null
Set-Content -LiteralPath (Join-Path $badGit 'HEAD') -Value 'ref: refs/heads/main' -Encoding utf8
New-Item -ItemType Directory -Path (Join-Path $badGit 'config') -Force | Out-Null
$configErr = ''
try {
    Initialize-VaultRepository -GitDir $badGit -WorkTree $wt `
        -Remote 'https://example.invalid/r.git' -Branch main `
        -ExcludedPaths @('/Vault/work/') `
        -UserName 'probe' -UserEmail 'probe@example.invalid' | Out-Null
} catch { $configErr = $_.Exception.Message }
Assert-True -Condition ($configErr -match 'GIT_CONFIG_FAILED:') -Message "git config failure throws GIT_CONFIG_FAILED (got: $configErr)"
