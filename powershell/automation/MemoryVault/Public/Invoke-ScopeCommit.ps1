function Invoke-ScopeCommit {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$GitDir,
        [Parameter(Mandatory)][string]$WorkTree,
        [Parameter(Mandatory)][string[]]$Paths,
        [Parameter(Mandatory)][string]$Scope,
        [Parameter(Mandatory)][string]$SessionId,
        [Parameter(Mandatory)][string]$Branch,
        [switch]$Push
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    $fullWorkTree = [IO.Path]::GetFullPath($WorkTree).TrimEnd('\')

    foreach ($p in $Paths) {
        if ($p -match '^-') { throw "PATH_LOOKS_LIKE_OPTION: $p" }
        $candidate = [IO.Path]::GetFullPath((Join-Path $fullWorkTree $p)).TrimEnd('\')
        if (-not ("$candidate\").StartsWith("$fullWorkTree\", [StringComparison]::OrdinalIgnoreCase)) {
            throw "PATH_ESCAPES_WORKTREE: $p"
        }
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $h = Test-HydrationState -Path $candidate
            if (-not $h.IsLocallyAvailable) {
                throw "NOT_LOCALLY_AVAILABLE: $p [$($h.BlockingFlags -join ',')]"
            }
        } elseif (Test-Path -LiteralPath $candidate -PathType Container) {
            foreach ($f in Get-ChildItem -LiteralPath $candidate -Recurse -File -Force) {
                $h = Test-HydrationState -Path $f.FullName
                if (-not $h.IsLocallyAvailable) {
                    throw "NOT_LOCALLY_AVAILABLE: $($f.FullName) [$($h.BlockingFlags -join ',')]"
                }
            }
        }
    }

    # CRITICAL 4: `git add` stages modifications AND deletions of already-tracked
    # files. A note edited by a human in Obsidian, or removed by a OneDrive
    # conflict, must never be staged/committed/pushed here -- that would
    # propagate an edit or deletion to the remote, breaking the
    # never-overwritten/never-deleted guarantee. Detect before staging and
    # block (throw) rather than stage. New, not-yet-tracked files are
    # unaffected: an empty repo has no HEAD and no tracked files, and a diff
    # against HEAD never reports untracked paths.
    $headProbeOut = git --git-dir=$GitDir --work-tree=$fullWorkTree rev-parse --verify --quiet HEAD 2>&1
    $hasHead = ($LASTEXITCODE -eq 0)

    $deletedOut = git --git-dir=$GitDir --work-tree=$fullWorkTree ls-files --deleted -- @Paths 2>&1
    if ($LASTEXITCODE -ne 0) { throw "GIT_LS_FILES_DELETED_FAILED: $Scope -- $deletedOut" }
    $deletedTracked = @($deletedOut)

    $modifiedTracked = @()
    if ($hasHead) {
        # --ignore-cr-at-eol classifies EOL-only differences as unchanged. Notes are
        # written LF but Obsidian rewrites on save, and .gitattributes '*.md -text'
        # makes git record those bytes -- without this flag an ordinary read in the
        # vault's own editor would block backup for the scope permanently. Verified
        # to still catch content changes, content+EOL changes, non-EOL whitespace,
        # and deletions (which use ls-files --deleted above, unaffected by this flag).
        $modifiedOut = git --git-dir=$GitDir --work-tree=$fullWorkTree diff --name-only --ignore-cr-at-eol HEAD -- @Paths 2>&1
        if ($LASTEXITCODE -ne 0) { throw "GIT_DIFF_HEAD_FAILED: $Scope -- $modifiedOut" }
        $modifiedTracked = @($modifiedOut)
    }

    $trackedChanges = @(@($deletedTracked) + @($modifiedTracked) | Where-Object { $_ } | Select-Object -Unique)
    if ($trackedChanges.Count -gt 0) {
        throw "TRACKED_NOTE_CHANGED: $Scope -- $($trackedChanges -join ', ')"
    }

    $addOut = git --git-dir=$GitDir --work-tree=$fullWorkTree add -- @Paths 2>&1
    if ($LASTEXITCODE -ne 0) { throw "GIT_ADD_FAILED: $Scope -- $addOut" }

    $stagedOut = git --git-dir=$GitDir --work-tree=$fullWorkTree diff --cached --name-only -- @Paths 2>&1
    if ($LASTEXITCODE -ne 0) { throw "GIT_DIFF_CACHED_FAILED: $Scope -- $stagedOut" }
    $staged = @($stagedOut)

    foreach ($rel in $staged) {
        $disk = Join-Path $fullWorkTree ($rel -replace '/', '\')
        if (-not (Test-Path -LiteralPath $disk -PathType Leaf)) { continue }
        $blobOut = git --git-dir=$GitDir --work-tree=$fullWorkTree hash-object -- $disk 2>&1
        if ($LASTEXITCODE -ne 0) { throw "GIT_HASH_OBJECT_FAILED: $rel -- $blobOut" }
        $blob = $blobOut.ToString().Trim()
        $lsFilesOut = git --git-dir=$GitDir --work-tree=$fullWorkTree ls-files -s -- $rel 2>&1
        if ($LASTEXITCODE -ne 0) { throw "GIT_LS_FILES_FAILED: $rel -- $lsFilesOut" }
        $indexBlob = (([string]$lsFilesOut) -split '\s+')[1]
        if ($blob -ne $indexBlob) { throw "BLOB_HASH_MISMATCH: $rel" }
    }

    # CRITICAL 1: `git commit` (below) commits the *entire* index, not just the
    # paths we validated and intended to stage. A leftover entry from a
    # crashed run, or anything staged by another code path, would ride along
    # into this scope's remote -- a scope-isolation hole. Assert the full
    # staged set matches exactly what we intended; fail closed (throw, no
    # reset/unstage) if it does not.
    $fullStagedOut = git --git-dir=$GitDir --work-tree=$fullWorkTree diff --cached --name-only 2>&1
    if ($LASTEXITCODE -ne 0) { throw "GIT_DIFF_CACHED_FULL_FAILED: $Scope -- $fullStagedOut" }
    $fullStaged = @($fullStagedOut)

    $intended = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($s in $staged) { [void]$intended.Add($s) }
    $unexpected = @($fullStaged | Where-Object { $_ -and -not $intended.Contains($_) })
    if ($unexpected.Count -gt 0) {
        throw "INDEX_NOT_CLEAN: $Scope -- $($unexpected -join ', ')"
    }

    $committed = $false
    $sha = $null
    if ($staged.Count -gt 0) {
        $stamp = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
        $message = "backup($Scope): $stamp [$SessionId]"
        $commitOut = git --git-dir=$GitDir --work-tree=$fullWorkTree commit -m $message 2>&1
        if ($LASTEXITCODE -ne 0) { throw "GIT_COMMIT_FAILED: $Scope -- $commitOut" }
        $committed = $true
        $revOut = git --git-dir=$GitDir rev-parse HEAD 2>&1
        if ($LASTEXITCODE -ne 0) { throw "GIT_REV_PARSE_FAILED: $Scope -- $revOut" }
        $sha = $revOut.ToString().Trim()
    }

    $remoteState = 'not-pushed'
    $pushed = $false
    $verified = $false

    if ($Push) {
        $lsRemote = git --git-dir=$GitDir ls-remote --heads origin $Branch 2>&1
        if ($LASTEXITCODE -ne 0) {
            $remoteState = 'unreachable'
            $errors.Add('REMOTE_UNREACHABLE')
        } else {
            $remoteSha = if ($lsRemote) { ([string]$lsRemote -split '\s+')[0] } else { '' }
            $localRevOut = git --git-dir=$GitDir rev-parse HEAD 2>&1
            if ($LASTEXITCODE -ne 0) { throw "GIT_REV_PARSE_FAILED: $Scope -- $localRevOut" }
            $localSha = $localRevOut.ToString().Trim()
            if ($remoteSha -and $remoteSha -ne $localSha) {
                $mergeBaseOut = git --git-dir=$GitDir merge-base --is-ancestor $remoteSha $localSha 2>&1
                if ($LASTEXITCODE -ne 0) {
                    $remoteState = 'reachable-remote-diverged'
                    $errors.Add('REMOTE_DIVERGED_HUMAN_REVIEW_REQUIRED')
                    if ($mergeBaseOut) { $errors.Add("MERGE_BASE_DIAGNOSTIC: $mergeBaseOut") }
                    return [pscustomobject]@{
                        Staged = $staged; Committed = $committed; CommitSha = $sha
                        Pushed = $false; RemoteState = $remoteState; Verified = $false
                        Errors = @($errors)
                    }
                }
            }
            $pushOut = git --git-dir=$GitDir push origin "${Branch}:${Branch}" 2>&1
            if ($LASTEXITCODE -ne 0) {
                $remoteState = 'reachable-local-ahead'
                $errors.Add("PUSH_FAILED -- $pushOut")
            } else {
                $pushed = $true
                $remoteState = 'reachable-fast-forward'
                $afterOut = git --git-dir=$GitDir ls-remote --heads origin $Branch 2>&1
                if ($LASTEXITCODE -ne 0) {
                    $verified = $false
                    $errors.Add('REMOTE_REF_VERIFICATION_FAILED')
                } else {
                    $afterSha = if ($afterOut) { ([string]$afterOut -split '\s+')[0] } else { '' }
                    $headRevOut = git --git-dir=$GitDir rev-parse HEAD 2>&1
                    if ($LASTEXITCODE -ne 0) { throw "GIT_REV_PARSE_FAILED: $Scope -- $headRevOut" }
                    $verified = ($afterSha -eq $headRevOut.ToString().Trim())
                    if (-not $verified) { $errors.Add('REMOTE_REF_VERIFICATION_FAILED') }
                }
            }
        }
    }

    return [pscustomobject]@{
        Staged      = $staged
        Committed   = $committed
        CommitSha   = $sha
        Pushed      = $pushed
        RemoteState = $remoteState
        Verified    = $verified
        Errors      = @($errors)
    }
}
