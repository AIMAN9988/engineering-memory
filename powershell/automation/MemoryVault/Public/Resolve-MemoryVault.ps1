function Test-MemoryVaultIsGenuineLink {
    <#
        Returns $true only if $Path is a genuine link -- a junction or a
        symlink -- and $false for everything else, including a path that
        does not exist yet.

        This is deliberately NOT based on the ReparsePoint file attribute.
        On this system OneDrive Files On-Demand sets the ReparsePoint
        attribute on every placeholder file it has not hydrated to a local
        copy, even though such a placeholder has no link target at all --
        NTFS just defers its content to the cloud via a different reparse
        tag (a "cloud" tag, not a symlink/junction tag). Attribute-based
        detection therefore misfires against any OneDrive-backed vault --
        including the production vault -- rejecting every real owned path
        with OWNED_PATH_IS_REPARSE_POINT even though nothing is linked.

        ResolveLinkTarget($true) is the correct discriminator: it returns a
        non-null FileSystemInfo only for a reparse point the .NET runtime
        recognises as an actual link (junction or symlink), walking the
        full chain. An OneDrive placeholder returns $null here, because its
        reparse tag carries no link target for the OS to resolve -- it is
        not a link at all, merely un-hydrated content.
    #>
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $item = Get-Item -LiteralPath $Path -Force
    return $null -ne $item.ResolveLinkTarget($true)
}

function Find-MemoryVaultReparsePointUnder {
    <#
        Walks $Path -- and, if it is a directory, its entire subtree -- looking
        for the first genuine link (junction or symlink) at or beneath it.
        Returns the offending fully-qualified path, or $null if none is found
        or $Path does not exist yet (a path that does not exist cannot be a
        link).

        This exists because [IO.Path]::GetFullPath() only normalises a path
        string; it never resolves or even notices reparse points. A junction
        nested arbitrarily deep inside an owned directory is invisible to a
        syntactic containment check but is fully "real" at read time.

        "Genuine link" is decided by Test-MemoryVaultIsGenuineLink (which
        uses ResolveLinkTarget), never by the ReparsePoint attribute alone --
        see that function's comment for why the attribute is unusable here
        (OneDrive Files On-Demand placeholders all carry it).
    #>
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $item = Get-Item -LiteralPath $Path -Force
    if (Test-MemoryVaultIsGenuineLink -Path $item.FullName) { return $item.FullName }
    if ($item.PSIsContainer) {
        # The ReparsePoint attribute filter here is only a cheap pre-filter
        # to avoid an extra syscall per ordinary file; it never decides the
        # outcome by itself -- Test-MemoryVaultIsGenuineLink does that.
        $hit = Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint } |
            Where-Object { Test-MemoryVaultIsGenuineLink -Path $_.FullName } |
            Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return $null
}

function Resolve-MemoryVaultRealPath {
    <#
        Resolves $Path for use in a containment comparison: if it exists and
        is itself a reparse point, returns the fully-resolved final link
        target (following the whole chain, mirroring the canonicalRoot
        resolution above). Otherwise returns the normalised path unchanged.
        A path that does not exist yet cannot be a reparse point, so it is
        returned normalised without throwing -- callers must not treat a
        missing path as an error here.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $norm = [IO.Path]::GetFullPath("$Path").TrimEnd('\')
    if (-not (Test-Path -LiteralPath $norm)) { return $norm }
    $item = Get-Item -LiteralPath $norm -Force
    $target = $item.ResolveLinkTarget($true)
    if ($target) { return ([IO.Path]::GetFullPath($target.FullName)).TrimEnd('\') }
    return ([IO.Path]::GetFullPath($item.FullName)).TrimEnd('\')
}

function Resolve-MemoryVault {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$MappingDirectory,
        [Parameter(Mandatory)][ValidateSet('portable','work')][string]$Scope,
        [Parameter(Mandatory)][ValidateSet('memories','inbox')][string]$Tier
    )

    if (-not (Test-Path -LiteralPath $MappingDirectory -PathType Container)) {
        throw "MAPPING_DIR_MISSING: $MappingDirectory"
    }

    $candidates = @(Get-ChildItem -LiteralPath $MappingDirectory -File |
        Where-Object { $_.Name -match '^\d{4}\.json$' })
    if ($candidates.Count -eq 0) { throw "MAPPING_NONE_FOUND: $MappingDirectory" }

    $latest = $candidates | Sort-Object { [int]$_.BaseName } -Descending | Select-Object -First 1
    $expectedVersion = [int]$latest.BaseName

    try {
        $map = Get-Content -LiteralPath $latest.FullName -Raw -Encoding utf8 | ConvertFrom-Json
    } catch {
        throw "MAPPING_INVALID_JSON: $($latest.Name)"
    }

    foreach ($field in @('schemaVersion','configVersion','canonicalRoot','requiredRootPrefix','expectedVaultId','eventLogPath','scopes')) {
        if (-not ($map.PSObject.Properties.Name -contains $field)) {
            throw "MAPPING_MISSING_FIELD: $field"
        }
    }
    if ([int]$map.configVersion -ne $expectedVersion) {
        throw "MAPPING_VERSION_MISMATCH: file $($latest.Name) declares configVersion $($map.configVersion)"
    }

    if (-not (Test-Path -LiteralPath $map.canonicalRoot)) {
        throw "CANONICAL_ROOT_MISSING: $($map.canonicalRoot)"
    }
    $rootItem = Get-Item -LiteralPath $map.canonicalRoot -Force
    $realRoot = $rootItem.FullName
    $linkTarget = $rootItem.ResolveLinkTarget($true)
    if ($linkTarget) { $realRoot = $linkTarget.FullName }
    $realRoot = [IO.Path]::GetFullPath($realRoot).TrimEnd('\')

    $prefix = [IO.Path]::GetFullPath($map.requiredRootPrefix).TrimEnd('\')
    if (-not ("$realRoot\").StartsWith("$prefix\", [StringComparison]::OrdinalIgnoreCase)) {
        throw "ROOT_OUTSIDE_REQUIRED_PREFIX: $realRoot"
    }
    $archiveSegmentPattern = '(?i)(\.pre-v2-|^ARCHIVED$|\.archive$)'
    $isArchive = [IO.Path]::GetFullPath($realRoot).Split([IO.Path]::DirectorySeparatorChar) |
        Where-Object { $_ -match $archiveSegmentPattern }
    if ($isArchive) {
        throw "ROOT_IS_ARCHIVE: $realRoot"
    }

    $markerPath = Join-Path $realRoot 'system\vault-marker.json'
    if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) { throw "MARKER_MISSING: $markerPath" }
    try {
        $marker = Get-Content -LiteralPath $markerPath -Raw -Encoding utf8 | ConvertFrom-Json
    } catch {
        throw "MARKER_INVALID_JSON: $markerPath"
    }
    if ($marker.vaultId -cne $map.expectedVaultId) { throw "MARKER_MISMATCH: $markerPath" }

    if (-not ($map.scopes.PSObject.Properties.Name -contains $Scope)) {
        throw "SCOPE_NOT_CONFIGURED: $Scope"
    }
    $cfg = $map.scopes.$Scope

    $scopeRoot = Join-Path $realRoot $cfg.root
    $tierPath  = Join-Path $scopeRoot $Tier
    if (-not (Test-Path -LiteralPath $scopeRoot -PathType Container)) { throw "SCOPE_DIR_MISSING: $scopeRoot" }
    if (-not (Test-Path -LiteralPath $tierPath  -PathType Container)) { throw "TIER_DIR_MISSING: $tierPath" }

    $gitDir = Resolve-MemoryVaultRealPath -Path "$($cfg.gitDir)"
    if (("$gitDir\").StartsWith("$prefix\", [StringComparison]::OrdinalIgnoreCase)) {
        throw "GITDIR_INSIDE_PROTECTED_TREE: $gitDir"
    }

    # CRITICAL 3: validate mapping ownership so a mistyped mapping cannot
    # silently defeat scope isolation (overlap, shared gitDir/remote, escape).
    #
    # SECURITY: [IO.Path]::GetFullPath() only normalises a path string -- it
    # never resolves reparse points (junctions/symlinks). A junction placed
    # anywhere inside a scope's owned tree can point at another scope (or
    # outside the vault entirely) and still pass a purely syntactic
    # containment check, while the OS actually reads/writes through to the
    # junction's real target. Two defenses apply below: (1) any owned path
    # that is, or contains anywhere beneath it, a reparse point is rejected
    # outright -- the vault has no legitimate use for one; (2) every
    # containment comparison resolves link targets first instead of trusting
    # the normalised string alone.
    $ownedRaw = @($cfg.ownedPaths)
    foreach ($p in $ownedRaw) {
        if ("$p" -match '^:') {
            throw "OWNED_PATH_PATHSPEC_MAGIC: $p"
        }
        if ([IO.Path]::IsPathRooted("$p")) {
            throw "OWNED_PATH_ESCAPES_ROOT: $p"
        }
    }
    $ownedFull = @()
    for ($i = 0; $i -lt $ownedRaw.Count; $i++) {
        $p = $ownedRaw[$i]
        $full = ([IO.Path]::GetFullPath((Join-Path $realRoot "$p"))).TrimEnd('\')

        $reparseHit = Find-MemoryVaultReparsePointUnder -Path $full
        if ($reparseHit) {
            throw "OWNED_PATH_IS_REPARSE_POINT: $reparseHit"
        }

        $resolvedFull = Resolve-MemoryVaultRealPath -Path $full
        if (-not ("$resolvedFull\").StartsWith("$realRoot\", [StringComparison]::OrdinalIgnoreCase)) {
            throw "OWNED_PATH_ESCAPES_ROOT: $p"
        }
        $ownedFull += $full
    }

    $otherScopeNames = @($map.scopes.PSObject.Properties.Name | Where-Object { $_ -ne $Scope })
    foreach ($otherName in $otherScopeNames) {
        $otherCfg = $map.scopes.$otherName
        $otherScopeRootRaw = ([IO.Path]::GetFullPath((Join-Path $realRoot "$($otherCfg.root)"))).TrimEnd('\')
        $otherScopeRoot = Resolve-MemoryVaultRealPath -Path $otherScopeRootRaw

        foreach ($full in $ownedFull) {
            $resolvedFull = Resolve-MemoryVaultRealPath -Path $full
            $fullSlash  = "$resolvedFull\"
            $otherSlash = "$otherScopeRoot\"
            if ($fullSlash.StartsWith($otherSlash, [StringComparison]::OrdinalIgnoreCase) -or
                $otherSlash.StartsWith($fullSlash, [StringComparison]::OrdinalIgnoreCase)) {
                throw "OWNED_PATH_OVERLAPS_OTHER_SCOPE: $full overlaps ${otherName}'s scope root $otherScopeRoot"
            }
        }

        $otherGitDir = Resolve-MemoryVaultRealPath -Path "$($otherCfg.gitDir)"
        if ($gitDir -ieq $otherGitDir) {
            throw "SCOPES_SHARE_GITDIR: $Scope and $otherName both resolve to $gitDir"
        }

        $remoteTrim      = "$($cfg.remote)".Trim()
        $otherRemoteTrim = "$($otherCfg.remote)".Trim()
        if ($remoteTrim -and $otherRemoteTrim -and ($remoteTrim -ieq $otherRemoteTrim)) {
            throw "SCOPES_SHARE_REMOTE: $Scope and $otherName both use $remoteTrim"
        }
    }

    return [pscustomobject]@{
        CanonicalRoot = $map.canonicalRoot
        RealRoot      = $realRoot
        VaultId       = $marker.vaultId
        ConfigVersion = [int]$map.configVersion
        Scope         = $Scope
        Tier          = $Tier
        ScopeRoot     = $scopeRoot
        TierPath      = $tierPath
        GitDir        = $gitDir
        Remote        = $cfg.remote
        Branch        = $cfg.branch
        OwnedPaths    = @($cfg.ownedPaths)
        ExcludedPaths = @($cfg.excludedPaths)
        EventLogPath  = Join-Path $realRoot $map.eventLogPath
        MutexName     = $cfg.mutexName
    }
}
