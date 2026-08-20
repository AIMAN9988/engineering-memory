function Restore-MemoryVault {
    <#
    .SYNOPSIS
    Clones two Git remotes (portable + work scopes) into a fresh destination directory,
    mints a new vault marker, and reports what cannot be recovered.
    .DESCRIPTION
    Conflict detection happens BEFORE any checkout: both repos are cloned bare, their
    trees are enumerated with `git ls-tree` (path + blob OID, never `git show`), and any
    shared path with a differing OID aborts the whole operation while the destination is
    still absent. Only when no such conflict exists are the two checkouts performed, at
    which point they are guaranteed byte-identical on every shared path.
    .OUTPUTS
    PSCustomObject with Destination, NewVaultId, RestoredFiles, IntentionallyAbsent,
    MappingCandidatePath, GitDirRoot, Conflicts.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PortableRemote,
        [Parameter(Mandatory)][string]$WorkRemote,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][string]$Branch,
        # Finding 3: git dirs must live OUTSIDE the destination (checked in both directions).
        # Default = sibling of the destination directory.
        [string]$GitDirRoot = ''
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    # Finding 6: inline credential scrub — never include URL tokens in error messages.
    # Covers both `user:pass@host` and bare-token `TOKEN@host` userinfo forms.
    function local:Invoke-CredentialScrub {
        param([string]$Text)
        $Text = $Text -replace '(?i)([a-z][a-z0-9+\-.]*://)[^:@/\s]+:([^@\s]+)@', '${1}***:***@'
        $Text = $Text -replace '(?i)([a-z][a-z0-9+\-.]*://)[^:@/\s]+@', '${1}***@'
        $Text = $Text -replace '(?i)((?:token|code|password|secret|key)=)[^&\s"'']+', '${1}***'
        return $Text
    }

    # Finding 3: segment-aware, case-insensitive containment check (Windows paths).
    # A trailing separator is required before the StartsWith comparison so that a
    # sibling sharing only a name *prefix* (e.g. "C:\vault-restore-gitdirs" next to
    # "C:\vault-restore") is never falsely treated as nested.
    function local:Test-PathIsAncestor {
        param([string]$Ancestor, [string]$Descendant)
        if ($Ancestor.Equals($Descendant, [StringComparison]::OrdinalIgnoreCase)) { return $true }
        return $Descendant.StartsWith("$Ancestor\", [StringComparison]::OrdinalIgnoreCase)
    }

    # Fail-closed: never write into an existing directory.
    if (Test-Path -LiteralPath $Destination) {
        throw "DESTINATION_EXISTS: $Destination"
    }

    $dest = [IO.Path]::GetFullPath($Destination).TrimEnd('\')

    # Resolve git-dir root and validate containment BEFORE any filesystem work.
    if ([string]::IsNullOrEmpty($GitDirRoot)) {
        $resolvedGdr = "${dest}-gitdirs"
    } else {
        $resolvedGdr = [IO.Path]::GetFullPath($GitDirRoot).TrimEnd('\')
    }

    if (Test-PathIsAncestor -Ancestor $dest -Descendant $resolvedGdr) {
        throw "GITDIR_INSIDE_DESTINATION: git-dir root '$resolvedGdr' must not reside inside the destination '$dest'"
    }
    if (Test-PathIsAncestor -Ancestor $resolvedGdr -Descendant $dest) {
        throw "DESTINATION_INSIDE_GITDIR: destination '$dest' must not reside inside the git-dir root '$resolvedGdr'"
    }

    # ------------------------------------------------------------------------
    # Finding 1: detect conflicts BEFORE the destination is created or written.
    # Clone both repos bare into the (external) git-dir root, enumerate
    # <path, blob OID> via `git ls-tree -r <branch>` (never `git show`), and
    # compare OIDs on every shared path. Identical OID = byte-identical content,
    # never reported as a conflict. Any differing OID aborts here, untouched.
    # ------------------------------------------------------------------------
    New-Item -ItemType Directory -Path $resolvedGdr -Force | Out-Null

    $repos = @(
        [pscustomobject]@{ Name = 'portable'; Remote = $PortableRemote }
        [pscustomobject]@{ Name = 'work';     Remote = $WorkRemote      }
    )

    $repoState = @{}
    foreach ($pair in $repos) {
        $gd = Join-Path $resolvedGdr "$($pair.Name).git"

        # Finding 4/5: guard clone individually; capture + scrub stderr on failure.
        $cloneOut = git clone --bare --branch $Branch $pair.Remote $gd 2>&1
        if ($LASTEXITCODE -ne 0) {
            $scrubbed = Invoke-CredentialScrub ($cloneOut -join "`n")
            throw "RESTORE_CLONE_FAILED: $($pair.Name): $scrubbed"
        }

        # Finding 1/4/5: no --name-only, so the blob OID is present in every record.
        # Guarded individually; a failure here must abort, never degrade to "no files"
        # (that would silently disable conflict detection).
        $lsOut = git --git-dir=$gd ls-tree -r $Branch 2>&1
        if ($LASTEXITCODE -ne 0) {
            $scrubbed = Invoke-CredentialScrub ($lsOut -join "`n")
            throw "RESTORE_LSTREE_FAILED: $($pair.Name): $scrubbed"
        }

        $map = [System.Collections.Generic.Dictionary[string,string]]::new(
            [System.StringComparer]::OrdinalIgnoreCase)
        foreach ($line in $lsOut) {
            # Format: "<mode> <type> <oid>`t<path>". Never use `git show`.
            if ($line -match '^\S+\s+\S+\s+([0-9a-fA-F]{7,40})\t(.+)$') {
                $map[$Matches[2]] = $Matches[1]
            }
        }
        $repoState[$pair.Name] = @{ GitDir = $gd; Map = $map }
    }

    $portableMap = $repoState['portable'].Map
    $workMap     = $repoState['work'].Map

    $conflicts = [System.Collections.Generic.List[string]]::new()
    foreach ($path in $workMap.Keys) {
        if ($portableMap.ContainsKey($path) -and $portableMap[$path] -ne $workMap[$path]) {
            $conflicts.Add($path)
        }
    }

    if ($conflicts.Count -gt 0) {
        throw "RESTORE_CONFLICT: the following path(s) were delivered by both repositories " +
            "with different content, before any checkout occurred: $($conflicts -join ', ')"
    }

    # ------------------------------------------------------------------------
    # No differing-OID conflict exists: it is now safe to create the destination.
    # Both checkouts below are byte-identical on every shared path by construction,
    # so the second checkout is not a real overwrite.
    # ------------------------------------------------------------------------
    New-Item -ItemType Directory -Path $dest -Force | Out-Null

    # Finding 5: appended to every failure that occurs after the destination exists,
    # so the operator knows what state they are in and what to do about it.
    $partialGuidance = "The destination '$dest' now holds a partial restore. Deletion is " +
        "forbidden by project policy -- do not delete or overwrite it; restore again into a NEW destination."

    foreach ($pair in $repos) {
        $gd = $repoState[$pair.Name].GitDir

        # Finding 4/5: guard each config call individually; capture + scrub stderr.
        $cfgOut1 = git --git-dir=$gd config core.bare false 2>&1
        if ($LASTEXITCODE -ne 0) {
            $scrubbed = Invoke-CredentialScrub ($cfgOut1 -join "`n")
            throw "RESTORE_CONFIG_FAILED: core.bare ($($pair.Name)): $scrubbed`n$partialGuidance"
        }

        $cfgOut2 = git --git-dir=$gd config core.worktree $dest 2>&1
        if ($LASTEXITCODE -ne 0) {
            $scrubbed = Invoke-CredentialScrub ($cfgOut2 -join "`n")
            throw "RESTORE_CONFIG_FAILED: core.worktree ($($pair.Name)): $scrubbed`n$partialGuidance"
        }

        # Permitted use: populate a newly-created, empty directory (first repo) or a
        # destination already proven byte-identical on shared paths (second repo).
        $coOut = git --git-dir=$gd --work-tree=$dest checkout $Branch -- . 2>&1
        if ($LASTEXITCODE -ne 0) {
            $scrubbed = Invoke-CredentialScrub ($coOut -join "`n")
            throw "RESTORE_CHECKOUT_FAILED: $($pair.Name): $scrubbed`n$partialGuidance"
        }
    }

    # Count files delivered by the clones BEFORE minting any restore artifacts.
    # Git-dir root is already outside $dest, so no exclusion filter is needed.
    $restoredCount = @(Get-ChildItem -LiteralPath $dest -Recurse -File).Count

    # Mint the new vault marker — identity is regenerable, never recovered.
    $newVaultId = [guid]::NewGuid().ToString()
    $systemDir  = Join-Path $dest 'system'
    $markerPath = Join-Path $systemDir 'vault-marker.json'

    # Finding 2: fail closed instead of silently replacing anything a remote delivered.
    if (Test-Path -LiteralPath $markerPath) {
        throw "RESTORE_MARKER_COLLISION: a remote delivered a file at '$markerPath'; " +
            "refusing to overwrite it.`n$partialGuidance"
    }

    if (-not (Test-Path -LiteralPath $systemDir)) {
        New-Item -ItemType Directory -Path $systemDir -Force | Out-Null
    }

    $markerData = [ordered]@{
        schemaVersion = 1
        vaultId       = $newVaultId
        created       = (Get-Date).ToString('o')
        note          = 'Minted during restore. Marker identity is regenerable, not recovered.'
    }
    Set-Content -LiteralPath $markerPath -Value ($markerData | ConvertTo-Json) -Encoding utf8

    # Emit mapping candidate for operator review.
    $mappingCandidate = Join-Path $dest 'restore-mapping-candidate.json'

    # Finding 2: same fail-closed guard for the mapping candidate path.
    if (Test-Path -LiteralPath $mappingCandidate) {
        throw "RESTORE_MAPPING_CANDIDATE_COLLISION: a remote delivered a file at " +
            "'$mappingCandidate'; refusing to overwrite it.`n$partialGuidance"
    }

    $mappingData = [ordered]@{
        note            = 'Append this as the next NNNN.json after reviewing paths. Do not overwrite an existing version.'
        canonicalRoot   = $dest
        expectedVaultId = $newVaultId
    }
    Set-Content -LiteralPath $mappingCandidate -Value ($mappingData | ConvertTo-Json -Depth 4) `
        -Encoding utf8

    return [pscustomobject]@{
        Destination          = $dest
        NewVaultId           = $newVaultId
        RestoredFiles        = $restoredCount
        MappingCandidatePath = $mappingCandidate
        # Finding 7: contracted as string[], not object[].
        IntentionallyAbsent  = [string[]]@(
            '.obsidian'
            'system/vault-marker.json (original identity - regenerated, not recovered)'
            'system/migration (combined manifest)'
            'system/backup-events.jsonl'
        )
        GitDirRoot           = $resolvedGdr
        Conflicts            = @($conflicts)
    }
}
