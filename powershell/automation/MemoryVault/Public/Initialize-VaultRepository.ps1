function Initialize-VaultRepository {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$GitDir,
        [Parameter(Mandatory)][string]$WorkTree,
        [Parameter(Mandatory)][string]$Remote,
        [Parameter(Mandatory)][string]$Branch,
        [Parameter(Mandatory)][string[]]$ExcludedPaths,
        [Parameter(Mandatory)][string]$UserName,
        [Parameter(Mandatory)][string]$UserEmail
    )

    # Important 1: inline credential scrub for stderr captured below -- a remote
    # URL embedded in git's own error text must never reach a thrown message raw.
    function local:Invoke-CredentialScrub {
        param([string]$Text)
        $Text = $Text -replace '(?i)([a-z][a-z0-9+\-.]*://)[^:@/\s]+:([^@\s]+)@', '${1}***:***@'
        $Text = $Text -replace '(?i)([a-z][a-z0-9+\-.]*://)[^:@/\s]+@', '${1}***@'
        $Text = $Text -replace '(?i)((?:token|code|password|secret|key)=)[^&\s"'']+', '${1}***'
        return $Text
    }

    if (-not (Test-Path -LiteralPath $WorkTree -PathType Container)) {
        throw "WORKTREE_MISSING: $WorkTree"
    }

    $fullGitDir  = [IO.Path]::GetFullPath($GitDir).TrimEnd('\')
    $fullWorkTree = [IO.Path]::GetFullPath($WorkTree).TrimEnd('\')
    if (("$fullGitDir\").StartsWith("$fullWorkTree\", [StringComparison]::OrdinalIgnoreCase)) {
        throw "GITDIR_INSIDE_WORKTREE: $fullGitDir"
    }

    $created = $false
    if (-not (Test-Path -LiteralPath (Join-Path $fullGitDir 'HEAD') -PathType Leaf)) {
        $initOut = git init --bare --initial-branch=$Branch $fullGitDir 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "GIT_INIT_FAILED: $fullGitDir : $(Invoke-CredentialScrub (($initOut | Out-String).Trim()))"
        }
        $created = $true
    }

    # Important 1: each native call is guarded on its own $LASTEXITCODE immediately
    # after it runs. A single trailing check after several calls (the prior shape)
    # only ever reflects the LAST command, silently reporting an earlier failure as
    # success.
    $cfgBareOut = git --git-dir=$fullGitDir config core.bare false 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "GIT_CONFIG_FAILED: core.bare : $(Invoke-CredentialScrub (($cfgBareOut | Out-String).Trim()))"
    }

    $cfgWorktreeOut = git --git-dir=$fullGitDir config core.worktree $fullWorkTree 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "GIT_CONFIG_FAILED: core.worktree : $(Invoke-CredentialScrub (($cfgWorktreeOut | Out-String).Trim()))"
    }

    $cfgAutocrlfOut = git --git-dir=$fullGitDir config core.autocrlf false 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "GIT_CONFIG_FAILED: core.autocrlf : $(Invoke-CredentialScrub (($cfgAutocrlfOut | Out-String).Trim()))"
    }

    $cfgUserNameOut = git --git-dir=$fullGitDir config user.name $UserName 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "GIT_CONFIG_FAILED: user.name : $(Invoke-CredentialScrub (($cfgUserNameOut | Out-String).Trim()))"
    }

    $cfgUserEmailOut = git --git-dir=$fullGitDir config user.email $UserEmail 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "GIT_CONFIG_FAILED: user.email : $(Invoke-CredentialScrub (($cfgUserEmailOut | Out-String).Trim()))"
    }

    $cfgCredHelperOut = git --git-dir=$fullGitDir config 'credential.https://github.com.useHttpPath' true 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "GIT_CONFIG_FAILED: credential.useHttpPath : $(Invoke-CredentialScrub (($cfgCredHelperOut | Out-String).Trim()))"
    }

    $existingRemoteOut = git --git-dir=$fullGitDir remote 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "GIT_REMOTE_FAILED: list : $(Invoke-CredentialScrub (($existingRemoteOut | Out-String).Trim()))"
    }
    $existingRemote = @($existingRemoteOut)

    if ($existingRemote -contains 'origin') {
        $remoteSetOut = git --git-dir=$fullGitDir remote set-url origin $Remote 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "GIT_REMOTE_FAILED: set-url : $(Invoke-CredentialScrub (($remoteSetOut | Out-String).Trim()))"
        }
    } else {
        $remoteAddOut = git --git-dir=$fullGitDir remote add origin $Remote 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "GIT_REMOTE_FAILED: add : $(Invoke-CredentialScrub (($remoteAddOut | Out-String).Trim()))"
        }
    }

    $infoDir = Join-Path $fullGitDir 'info'
    if (-not (Test-Path -LiteralPath $infoDir -PathType Container)) {
        New-Item -ItemType Directory -Path $infoDir -Force | Out-Null
    }
    $excludeFile = Join-Path $infoDir 'exclude'
    $header = @(
        '# Managed by Initialize-VaultRepository. Per-repository, never committed.',
        '# Prevents cross-scope staging that a shared .gitignore structurally cannot.'
    )
    Set-Content -LiteralPath $excludeFile -Value (($header + $ExcludedPaths) -join "`n") -Encoding utf8

    return [pscustomobject]@{
        GitDir      = $fullGitDir
        WorkTree    = $fullWorkTree
        Created     = $created
        ExcludeFile = $excludeFile
        Remote      = $Remote
        Branch      = $Branch
    }
}
