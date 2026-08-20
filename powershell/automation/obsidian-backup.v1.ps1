[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$MappingDirectory,
    [ValidateSet('portable','work','all')][string]$Scope = 'all',
    [string]$SessionId = 'obsidian-backup'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

Import-Module (Join-Path $PSScriptRoot 'MemoryVault\MemoryVault.psd1') -Force

function Invoke-CredentialScrub {
    param([string]$Text)
    $Text = $Text -replace '(?i)([a-z][a-z0-9+\-.]*://)[^:@/\s]+:([^@\s]+)@', '${1}***:***@'
    $Text = $Text -replace '(?i)((?:token|code|password|secret|key)=)[^&\s"'']+', '${1}***'
    return $Text
}

$exit = 0

# Ruling 5 — guard the mapping-file lookup
$mapFile = Get-ChildItem -LiteralPath $MappingDirectory -File |
    Where-Object { $_.Name -match '^\d{4}\.json$' } |
    Sort-Object { [int]$_.BaseName } -Descending |
    Select-Object -First 1
if ($null -eq $mapFile) { throw "MAPPING_NOT_FOUND: $MappingDirectory" }
try {
    $map = Get-Content -LiteralPath $mapFile.FullName -Raw | ConvertFrom-Json
} catch {
    throw "MAPPING_INVALID_JSON: $($mapFile.Name)"
}

$scopes = if ($Scope -eq 'all') { @($map.scopes.PSObject.Properties.Name) } else { @($Scope) }

foreach ($s in $scopes) {
    $blocked = [System.Collections.Generic.List[string]]::new()
    $errors  = [System.Collections.Generic.List[string]]::new()
    $summary = [ordered]@{
        scope       = $s
        ok          = $false
        committed   = $false
        commitSha   = $null
        pushed      = $false
        remoteState = $null
        verified    = $false
        blocked     = @()
        errors      = @()
    }

    $target = $null

    try {
        $target = Resolve-MemoryVault -MappingDirectory $MappingDirectory -Scope $s -Tier memories

        # Ruling 3 — resolve denylistPath to absolute before passing to Test-ScopeCompliance
        $resolvedDenylistPath = $map.denylistPath
        if (-not [IO.Path]::IsPathRooted($resolvedDenylistPath)) {
            $resolvedDenylistPath = [IO.Path]::GetFullPath(
                (Join-Path $target.RealRoot $resolvedDenylistPath))
        }

        $cfg = $map.scopes.$s

        # Critical 5: credential detection runs for ALL scopes, unlike the scope
        # (employer-content) denylist above, which applies only to portable.
        $credentialDenylistPath = Join-Path $PSScriptRoot 'data\credential-denylist.v1.json'

        # Scan all tiers before deciding
        foreach ($tier in @('memories', 'inbox')) {
            $tierTarget = Resolve-MemoryVault -MappingDirectory $MappingDirectory -Scope $s -Tier $tier
            $tierPath   = $tierTarget.TierPath

            if (-not (Test-Path -LiteralPath $tierPath -PathType Container)) { continue }

            $notes = Get-ChildItem -LiteralPath $tierPath -Recurse -File
            foreach ($note in $notes) {
                $admission = Test-NoteAdmission -Path $note.FullName -ExpectedScope $s
                if (-not $admission.IsAdmissible) {
                    $blocked.Add($note.FullName)
                    continue
                }
                # Critical 5: credential gate runs for ALL scopes, before the portable-only lint.
                $credLint = Test-CredentialSafety -Path $note.FullName -DenylistPath $credentialDenylistPath
                if (-not $credLint.IsCredentialSafe) {
                    $blocked.Add($note.FullName)
                    continue
                }
                if ($s -eq 'portable') {
                    $lint = Test-ScopeCompliance -Path $note.FullName -DenylistPath $resolvedDenylistPath
                    if (-not $lint.IsPortableSafe) {
                        $blocked.Add($note.FullName)
                    }
                }
            }
        }

        if ($blocked.Count -gt 0) {
            $errors.Add('SCOPE_BLOCKED_PENDING_REVIEW')
        } else {
            # Ruling 1 — exception-safe mutex
            $mutex = $null
            $mutexAcquired = $false
            try {
                $mutex = [System.Threading.Mutex]::new($false, "Global\$($target.MutexName)")
                try {
                    $mutexAcquired = $mutex.WaitOne([TimeSpan]::FromSeconds(60))
                }
                catch [System.Threading.AbandonedMutexException] {
                    $mutexAcquired = $true
                    $errors.Add('MUTEX_ABANDONED: prior holder exited without releasing')
                }
                if (-not $mutexAcquired) {
                    throw "MUTEX_TIMEOUT: $($target.MutexName)"
                }

                Initialize-VaultRepository `
                    -GitDir $target.GitDir `
                    -WorkTree $target.RealRoot `
                    -Remote $target.Remote `
                    -Branch $target.Branch `
                    -ExcludedPaths @($cfg.excludedPaths) `
                    -UserName $cfg.userName `
                    -UserEmail $cfg.userEmail | Out-Null

                # Ruling 2 — staging must not outrun linting. ownedPaths can
                # include root files and directories beyond the memories/inbox
                # tiers already scanned above. Enumerate everything staging
                # would actually include (respecting the repo's own ignore
                # rules) and run the same admission/scope-lint gate over that
                # complete set before any commit is attempted.
                $ownedCandidates = [System.Collections.Generic.List[string]]::new()
                foreach ($op in @($cfg.ownedPaths)) {
                    $opFull = ([IO.Path]::GetFullPath((Join-Path $target.RealRoot "$op"))).TrimEnd('\')
                    if (Test-Path -LiteralPath $opFull -PathType Container) {
                        foreach ($f in (Get-ChildItem -LiteralPath $opFull -Recurse -File)) {
                            $ownedCandidates.Add($f.FullName)
                        }
                    }
                    elseif (Test-Path -LiteralPath $opFull -PathType Leaf) {
                        $ownedCandidates.Add($opFull)
                    }
                }

                foreach ($candidate in $ownedCandidates) {
                    $relForGit = ([IO.Path]::GetRelativePath($target.RealRoot, $candidate)) -replace '\\', '/'
                    $ignoreOut = git --git-dir=$($target.GitDir) --work-tree=$($target.RealRoot) check-ignore -q -- $relForGit 2>&1
                    if ($LASTEXITCODE -eq 0) { continue }   # staging would skip this path — nothing to lint
                    if ($LASTEXITCODE -ne 1) {
                        throw "CHECK_IGNORE_FAILED: $relForGit : $(Invoke-CredentialScrub ([string]($ignoreOut -join ' ')))"
                    }

                    $underScopeRoot = ("$candidate\").StartsWith("$($target.ScopeRoot)\", [StringComparison]::OrdinalIgnoreCase)
                    $ownedAdmissible = $true
                    if ($underScopeRoot) {
                        $ownedAdmission  = Test-NoteAdmission -Path $candidate -ExpectedScope $s
                        $ownedAdmissible = $ownedAdmission.IsAdmissible
                        if (-not $ownedAdmissible) { $blocked.Add($candidate) }
                    }
                    # Critical 5: credential gate runs for ALL scopes and ALL owned-path
                    # candidates, unlike the portable-only scope lint below.
                    if ($ownedAdmissible) {
                        $ownedCredLint = Test-CredentialSafety -Path $candidate -DenylistPath $credentialDenylistPath
                        if (-not $ownedCredLint.IsCredentialSafe) {
                            $blocked.Add($candidate)
                            $ownedAdmissible = $false
                        }
                    }
                    if ($ownedAdmissible -and $s -eq 'portable') {
                        $ownedLint = Test-ScopeCompliance -Path $candidate -DenylistPath $resolvedDenylistPath
                        if (-not $ownedLint.IsPortableSafe) { $blocked.Add($candidate) }
                    }
                }

                if ($blocked.Count -gt 0) {
                    $errors.Add('SCOPE_BLOCKED_PENDING_REVIEW')
                }
                else {
                    $commit = Invoke-ScopeCommit `
                        -GitDir $target.GitDir `
                        -WorkTree $target.RealRoot `
                        -Paths @($cfg.ownedPaths) `
                        -Scope $s `
                        -SessionId $SessionId `
                        -Branch $target.Branch `
                        -Push

                    $summary.committed   = $commit.Committed
                    $summary.commitSha   = $commit.CommitSha
                    $summary.pushed      = $commit.Pushed
                    $summary.remoteState = $commit.RemoteState
                    $summary.verified    = $commit.Verified

                    foreach ($e in $commit.Errors) {
                        $errors.Add((Invoke-CredentialScrub $e))
                    }
                }
            }
            finally {
                if ($null -ne $mutex) {
                    if ($mutexAcquired) { try { $mutex.ReleaseMutex() } catch {} }
                    $mutex.Dispose()
                }
            }
        }

        if ($null -ne $target) {
            Write-BackupEvent -LogPath $target.EventLogPath -Event @{
                type        = 'obsidian-backup'
                scope       = $s
                sessionId   = $SessionId
                ok          = ($blocked.Count -eq 0 -and $errors.Count -eq 0)
                committed   = $summary.committed
                commitSha   = $summary.commitSha
                pushed      = $summary.pushed
                remoteState = (Invoke-CredentialScrub ([string]$summary.remoteState))
                blocked     = @($blocked)
                errors      = @($errors)
            }
        }
    }
    catch {
        $errors.Add((Invoke-CredentialScrub $_.Exception.Message))
    }

    # Finding 3 — compute ok after all work including event-log write
    $summary.ok      = ($blocked.Count -eq 0 -and $errors.Count -eq 0)
    $summary.blocked = @($blocked)
    $summary.errors  = @($errors)

    if (-not $summary.ok) { $exit = 1 }

    $summary | ConvertTo-Json -Depth 5 -Compress
}

exit $exit
