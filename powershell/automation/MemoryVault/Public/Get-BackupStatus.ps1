# ---------------------------------------------------------------------------
# Module-level helpers extracted for unit-testability (findings 1 and 2).
#
# Select-GitCountLine: given raw output from `git rev-list --count`, which may
#   include leading diagnostic lines, returns the integer value of the first
#   line whose trimmed text is entirely digits, or $null if none is found.
#   A missing match is a measurement failure, not zero.
#
# Select-GitRemoteHead: given raw output from `git ls-remote`, which may
#   include leading diagnostic lines, returns the 40-hex SHA from the last
#   line whose first token is a full 40-hex object id, or $null if none found.
# ---------------------------------------------------------------------------
function Select-GitCountLine {
    param([object[]]$RawOutput)
    $matched = @($RawOutput) |
        Where-Object { ($_.ToString().Trim()) -match '^\d+$' } |
        Select-Object -Last 1
    if ($null -ne $matched) { return [int]($matched.ToString().Trim()) }
    return $null
}

function Select-GitRemoteHead {
    param([object[]]$RawOutput)
    $refLine = @($RawOutput) |
        Where-Object { ($_.ToString()) -match '^[0-9a-f]{40}\s' } |
        Select-Object -Last 1
    if ($null -ne $refLine) { return ($refLine.ToString() -split '\s+')[0] }
    return $null
}

function Get-BackupStatus {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$MappingDirectory,
        [Parameter(Mandatory)][string]$Scope
    )

    # Inline credential scrub: git errors can carry remote URLs that end up in
    # LastEvent / LastError output.  Pattern reused from remember-write.v1.ps1.
    function ScrubCredentials {
        param([string]$Text)
        $Text = $Text -replace '(?i)([a-z][a-z0-9+\-.]*://)[^:@/\s]+:([^@\s]+)@', '${1}***:***@'
        $Text = $Text -replace '(?i)((?:token|code|password|secret|key)=)[^&\s"'']+', '${1}***'
        return $Text
    }

    $target = Resolve-MemoryVault -MappingDirectory $MappingDirectory -Scope $Scope -Tier memories

    # Important 3: confirm the repository itself is valid BEFORE a failed HEAD
    # probe is ever treated as "no commits yet".  `rev-parse --git-dir` succeeds
    # for any valid git directory -- including a freshly-initialized, genuinely
    # empty one -- and fails for a missing or corrupt one.  That is the signal
    # that distinguishes "confirmed valid and empty" from "broken", so a
    # missing/corrupt git dir must never present as a confident no-commits.
    $repoDiagnostic = $null
    $repoCheck = git --git-dir=$($target.GitDir) rev-parse --git-dir 2>&1
    $repoValid = ($LASTEXITCODE -eq 0)
    if (-not $repoValid) {
        $repoDiagnostic = "GIT_DIR_INVALID: $($target.GitDir) -- $(ScrubCredentials (($repoCheck | Out-String).Trim()))"
    }

    # Probe: is HEAD resolvable?  The exit-code IS the deliberate signal here;
    # this first rev-parse pattern is preserved from the brief.
    $localHead = $null
    if ($repoValid) {
        git --git-dir=$($target.GitDir) rev-parse --verify HEAD 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            # Ruling 1: guard this second rev-parse individually.  If --verify said HEAD
            # exists but rev-parse HEAD then fails, the state is anomalous; treat as
            # unknown rather than silently producing a confident false all-clear.
            $rawHead = git --git-dir=$($target.GitDir) rev-parse HEAD 2>&1
            if ($LASTEXITCODE -eq 0) {
                $localHead = ([string]$rawHead).Trim()
            }
        }
    }

    $remoteHead = $null
    $relation   = 'unknown'
    $pending    = $null   # Ruling 1: stays $null until successfully measured; never defaults to 0

    $lsRaw     = git --git-dir=$($target.GitDir) ls-remote --heads origin $target.Branch 2>&1
    $reachable = ($LASTEXITCODE -eq 0)
    if ($reachable -and $lsRaw) {
        $remoteHead = Select-GitRemoteHead @($lsRaw)
    }

    if (-not $repoValid) {
        # Important 3: a missing/corrupt git dir must never present as the
        # confident "no-commits" answer -- report unknown with a diagnostic
        # (carried in LastError below) instead.
        $relation = 'unknown'
        $pending  = $null
    } elseif (-not $localHead) {
        $relation = 'no-commits'
        $pending  = $null
    } elseif (-not $reachable) {
        # Ruling 1: unreachable remote must yield unknown / $null, never 0.
        $relation = 'unknown'
        $pending  = $null
    } elseif (-not $remoteHead) {
        # Local commits exist; remote branch has not been created yet.
        $relation = 'local-ahead'
        # Ruling 1: guard rev-list --count; on failure fall back to unknown / $null.
        $countRaw = git --git-dir=$($target.GitDir) rev-list --count HEAD 2>&1
        if ($LASTEXITCODE -eq 0) {
            $pending = Select-GitCountLine @($countRaw)
            if ($null -eq $pending) { $relation = 'unknown' }
        } else {
            $pending  = $null
            $relation = 'unknown'
        }
    } elseif ($remoteHead -eq $localHead) {
        $relation = 'in-sync'
        $pending  = 0
    } else {
        git --git-dir=$($target.GitDir) merge-base --is-ancestor $remoteHead $localHead 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $relation = 'local-ahead'
            # Ruling 1: guard rev-list --count; on failure fall back to unknown / $null.
            $countRaw = git --git-dir=$($target.GitDir) rev-list --count "$remoteHead..HEAD" 2>&1
            if ($LASTEXITCODE -eq 0) {
                $pending = Select-GitCountLine @($countRaw)
                if ($null -eq $pending) { $relation = 'unknown' }
            } else {
                $pending  = $null
                $relation = 'unknown'
            }
        } else {
            $relation = 'diverged'
            $pending  = $null
        }
    }

    # Ruling 2: parse event log lines with ConvertFrom-Json; never regex the raw text.
    # A malformed line (e.g. from a concurrent mid-append) must be reported, not skipped.
    # File may be absent, empty, or partially written; read defensively.
    # Finding 3: track genuine ok:false errors and parse failures separately.
    # Last-write-wins was the bug: a malformed line after a real error would replace
    # the operator-actionable error text with MALFORMED_EVENT_LINE.
    $lastEvent      = $null
    $lastRealError  = $null   # most recent genuine ok:false record
    $lastParseError = $null   # most recent malformed / unparseable line
    if (Test-Path -LiteralPath $target.EventLogPath -PathType Leaf) {
        $lines = @(Get-Content -LiteralPath $target.EventLogPath -Encoding utf8)
        foreach ($line in $lines) {
            $trimmed = $line.Trim()
            if ([string]::IsNullOrEmpty($trimmed)) { continue }
            try {
                $parsed    = $trimmed | ConvertFrom-Json
                $lastEvent = ScrubCredentials $trimmed
                # PSObject.Properties lookup avoids PropertyNotFoundException in strict mode
                # when the 'ok' field is absent from an event record.
                if ($null -ne $parsed.PSObject.Properties['ok'] -and $parsed.ok -eq $false) {
                    $lastRealError = ScrubCredentials $trimmed
                }
            } catch {
                # Malformed / partially-written line: surface it rather than silently ignoring.
                # Silently ignoring it would cause the tool to report "no errors" from a
                # log it could not actually read, the same false all-clear Ruling 1 prevents.
                $lastParseError = "MALFORMED_EVENT_LINE: $(ScrubCredentials $trimmed)"
            }
        }
    }
    # Genuine errors take precedence in LastError; parse failures are always in ParseError.
    # When only one kind exists the behaviour is identical to the prior implementation.
    # Important 3: a repo-validity diagnostic outranks both -- it explains *why*
    # HeadRelation is 'unknown' and is far more specific/current than event-log history.
    $lastError = if ($null -ne $repoDiagnostic) { $repoDiagnostic }
                 elseif ($null -ne $lastRealError) { $lastRealError }
                 else { $lastParseError }

    return [pscustomobject]@{
        Scope          = $Scope
        LocalHead      = $localHead
        RemoteHead     = $remoteHead
        HeadRelation   = $relation
        PendingCommits = $pending
        LastEvent      = $lastEvent
        LastError      = $lastError
        ParseError     = $lastParseError
    }
}
