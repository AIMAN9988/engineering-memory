[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$MappingDirectory,
    [Parameter(Mandatory)][ValidateSet('portable','work')][string]$Scope,
    [Parameter(Mandatory)][ValidateSet('memories','inbox')][string]$Tier,
    [Parameter(Mandatory)][ValidateSet('decision','observation','pattern','episode')][string]$Type,
    [Parameter(Mandatory)][string]$Slug,
    [Parameter(Mandatory)][string]$Id,
    [Parameter(Mandatory)][string]$SessionId
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

Import-Module (Join-Path $PSScriptRoot 'MemoryVault\MemoryVault.psd1') -Force

# Ruling 4: redact credential-bearing strings before adding to errors[].
function Invoke-CredentialScrub {
    param([string]$Text)
    $Text = $Text -replace '(?i)([a-z][a-z0-9+\-.]*://)[^:@/\s]+:([^@\s]+)@', '${1}***:***@'
    # query parameters carrying secrets
    $Text = $Text -replace '(?i)((?:token|code|password|secret|key)=)[^&\s"'']+', '${1}***'
    return $Text
}

$result = [ordered]@{
    ok = $false; path = $null; id = $null; scope = $Scope; tier = $Tier
    byteHash = $null; collided = $false; committed = $false; commitSha = $null
    pushed = $false; remoteState = 'not-attempted'; verified = $false
    backupPending = $false; errors = @()
}
$errors = [System.Collections.Generic.List[string]]::new()

try {
    # Notes are written byte-exact by New-MemoryNote (raw FileStream) and
    # .gitattributes marks *.md as -text, so git records EOL bytes literally.
    # PowerShell appends a trailing CRLF when piping into a native process, so a
    # note would be born with a stray CR that Obsidian strips on its next save --
    # registering as a tracked modification and blocking backup permanently.
    # Normalise to LF at the boundary so notes match what an editor will write.
    $content = ([Console]::In.ReadToEnd()) -replace "\r\n?", "`n"
    if ([string]::IsNullOrWhiteSpace($content)) { throw 'EMPTY_CONTENT' }

    $target = Resolve-MemoryVault -MappingDirectory $MappingDirectory -Scope $Scope -Tier $Tier

    $mapFile = Get-ChildItem -LiteralPath $MappingDirectory -File |
        Where-Object { $_.Name -match '^\d{4}\.json$' } |
        Sort-Object { [int]$_.BaseName } -Descending | Select-Object -First 1
    $map = Get-Content -LiteralPath $mapFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
    $cfg = $map.scopes.$Scope

    # Ruling 1: stage inside the vault's own scope-private directory, not %TEMP%.
    # The staging directory is git-excluded (covered by system/ in .gitignore and info/exclude).
    $stagingDir = Join-Path $target.RealRoot 'system\staging'
    if (-not (Test-Path -LiteralPath $stagingDir -PathType Container)) {
        New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null
    }
    # Staging filename must start with "$Type--" so Test-NoteAdmission's
    # FILENAME_TYPE_MISMATCH check (which splits on '--') can pass.
    $stagingFile = Join-Path $stagingDir ("$Type--" + [guid]::NewGuid().ToString('N') + '.md')
    Set-Content -LiteralPath $stagingFile -Value $content -Encoding utf8
    # Do NOT delete $stagingFile — a rejected draft stays quarantined for diagnosis.

    # Critical 5: credential detection runs for ALL scopes, on note content, before admission.
    # This is distinct from the scope (employer-content) denylist below, which is portable-only.
    $credentialDenylistPath = Join-Path $PSScriptRoot 'data\credential-denylist.v1.json'
    $credLint = Test-CredentialSafety -Path $stagingFile -DenylistPath $credentialDenylistPath
    if (-not $credLint.IsCredentialSafe) {
        throw ('CREDENTIAL_DETECTED: ' + (($credLint.Matches | ForEach-Object { "$($_.RuleId)@L$($_.Line)" }) -join ','))
    }

    $admission = Test-NoteAdmission -Path $stagingFile -ExpectedScope $Scope
    if (-not $admission.IsAdmissible) { throw ('ADMISSION_FAILED: ' + ($admission.Violations -join ',')) }
    # Important 2: the requested id must match the note's own frontmatter id, or the
    # duplicate-id protection and the emitted result's id could silently disagree.
    if ($admission.Id -ne $Id) {
        throw "ID_MISMATCH: requested id '$Id' does not match note frontmatter id '$($admission.Id)'"
    }
    if ($Scope -eq 'portable') {
        $resolvedDenylistPath = $map.denylistPath
        if (-not [IO.Path]::IsPathRooted($resolvedDenylistPath)) {
            $resolvedDenylistPath = [IO.Path]::GetFullPath((Join-Path $target.RealRoot $resolvedDenylistPath))
        }
        $lint = Test-ScopeCompliance -Path $stagingFile -DenylistPath $resolvedDenylistPath
        if (-not $lint.IsPortableSafe) {
            throw ('SCOPE_LINT_FAILED: ' + (($lint.Matches | ForEach-Object { "$($_.RuleId)@L$($_.Line)" }) -join ','))
        }
    }

    # Important 4: Initialize-VaultRepository moves inside the per-scope mutex (below) so two
    # concurrent first runs cannot race bare-repo creation and configuration.

    # Ruling 2: construct and acquire the mutex inside a try/finally that always disposes it.
    # AbandonedMutexException means we did acquire it — proceed and record a warning.
    $mutex = $null
    $mutexAcquired = $false
    try {
        $mutex = [System.Threading.Mutex]::new($false, "Global\$($target.MutexName)")
        try {
            $mutexAcquired = $mutex.WaitOne([TimeSpan]::FromSeconds(60))
        } catch [System.Threading.AbandonedMutexException] {
            # Previous holder died — we now own it; note the anomaly and continue.
            $mutexAcquired = $true
            $errors.Add('MUTEX_ABANDONED: previous holder terminated; proceeding')
        }
        if (-not $mutexAcquired) { throw 'MUTEX_TIMEOUT' }

        Initialize-VaultRepository -GitDir $target.GitDir -WorkTree $target.RealRoot `
            -Remote $target.Remote -Branch $target.Branch -ExcludedPaths $target.ExcludedPaths `
            -UserName $cfg.userName -UserEmail $cfg.userEmail | Out-Null

        $note = New-MemoryNote -TierPath $target.TierPath -Type $Type -Slug $Slug -Id $Id -Content $content
        $result.path = $note.Path
        $result.id = $note.Id
        $result.byteHash = $note.ByteHash
        $result.collided = $note.Collided
        $result.ok = $true

        # Ruling 3: compute the relative pathspec robustly and assert its safety.
        $realRootNorm = [IO.Path]::GetFullPath($target.RealRoot).TrimEnd('\')
        $notePathNorm  = [IO.Path]::GetFullPath($note.Path)
        if (-not ("$notePathNorm").StartsWith("$realRootNorm\", [StringComparison]::OrdinalIgnoreCase)) {
            throw "PATHSPEC_INVALID: note path '$notePathNorm' is not under RealRoot '$realRootNorm'"
        }
        $rel = $notePathNorm.Substring($realRootNorm.Length).TrimStart('\') -replace '\\', '/'
        if ([string]::IsNullOrEmpty($rel)) {
            throw "PATHSPEC_INVALID: computed relative path is empty"
        }
        if ($rel -match '(?:^|/)\.\.(?:/|$)') {
            throw "PATHSPEC_INVALID: relative path contains '..' segment: $rel"
        }
        # Verify the relative path resolves back to the note's actual location.
        $resolved = [IO.Path]::GetFullPath((Join-Path $realRootNorm ($rel -replace '/', '\')))
        if ($resolved -ne $notePathNorm) {
            throw "PATHSPEC_INVALID: resolved path '$resolved' does not match note path '$notePathNorm'"
        }

        try {
            $commit = Invoke-ScopeCommit -GitDir $target.GitDir -WorkTree $target.RealRoot `
                -Paths @($rel) -Scope $Scope -SessionId $SessionId -Branch $target.Branch -Push
            $result.committed   = $commit.Committed
            $result.commitSha   = $commit.CommitSha
            $result.pushed      = $commit.Pushed
            $result.remoteState = $commit.RemoteState
            $result.verified    = $commit.Verified
            # Ruling 4: scrub each error from the commit sub-call before recording.
            foreach ($e in $commit.Errors) { $errors.Add((Invoke-CredentialScrub $e)) }
        } catch {
            # Ruling 4: scrub the exception message before recording.
            $errors.Add("BACKUP_FAILED: $(Invoke-CredentialScrub $_.Exception.Message)")
        }
        if (-not $result.verified) { $result.backupPending = $true }
    } finally {
        if ($mutex -ne $null) {
            if ($mutexAcquired) {
                try { $mutex.ReleaseMutex() } catch { <# swallow ReleaseMutex errors #> }
            }
            $mutex.Dispose()
        }
    }
} catch {
    # Ruling 4: scrub before emitting.
    $errors.Add((Invoke-CredentialScrub $_.Exception.Message))
}

$result.errors = @($errors)
$result | ConvertTo-Json -Depth 5 -Compress
