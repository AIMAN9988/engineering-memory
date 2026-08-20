if (-not (Get-Command New-TestVault -ErrorAction SilentlyContinue)) {
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Import-Module (Join-Path $PSScriptRoot 'TestHelpers.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\automation\MemoryVault\MemoryVault.psd1') -Force
    Reset-TestState
    $w8_standaloneRun = $true
} else {
    $w8_standaloneRun = $false
}

$w8_writer = Join-Path $PSScriptRoot '..\automation\remember-write.v1.ps1'
$w8_denylist = Join-Path $PSScriptRoot '..\automation\data\scope-denylist.v1.json'
$fx = New-TestVault -Name 'writer'
$wt = $fx.VaultRoot

Set-Content -LiteralPath (Join-Path $wt '.gitignore')     -Value ".obsidian/`nsystem/" -Encoding utf8
Set-Content -LiteralPath (Join-Path $wt '.gitattributes') -Value '*.md -text diff'      -Encoding utf8

$w8_remote = Join-Path $fx.RemoteRoot 'portable.git'
git init --bare --initial-branch=main $w8_remote | Out-Null

$w8_map = [ordered]@{
    schemaVersion = 1; configVersion = 1
    canonicalRoot = $wt; requiredRootPrefix = $fx.VaultRoot; expectedVaultId = $fx.VaultId
    eventLogPath = 'system\backup-events.jsonl'
    denylistPath = (Resolve-Path $w8_denylist).Path
    scopes = [ordered]@{
        portable = [ordered]@{
            root = 'Vault\portable'; gitDir = (Join-Path $fx.GitDirRoot 'portable.git')
            remote = $w8_remote; branch = 'main'; mutexName = 'MemoryVaultWriterTest'
            ownedPaths = @('.gitignore','.gitattributes','Vault/portable')
            excludedPaths = @('/Vault/work/')
            userName = 'probe'; userEmail = 'probe@example.invalid'
        }
    }
}
Set-Content -LiteralPath (Join-Path $fx.MappingDir '0001.json') -Value ($w8_map | ConvertTo-Json -Depth 6) -Encoding utf8

function Invoke-Writer {
    param([string]$Body, [string]$Slug, [string]$Id, [string]$Tier = 'memories')
    $out = $Body | pwsh -NoProfile -File $w8_writer -MappingDirectory $fx.MappingDir `
        -Scope portable -Tier $Tier -Type decision -Slug $Slug -Id $Id -SessionId 'sess-writer'
    return ($out -join "`n" | ConvertFrom-Json)
}

$w8_good = @"
---
id:             mem-2026-08-19-writer-ok
type:           decision
title:          Writer works
scope:          portable
status:         active
created:        2026-08-19
source_session: sess-writer
validated_by:   asserted
confidence:     medium
supersedes:     []
tags:           []
---

## Decision
The writer commits in the same call.

## Rejected
- **A separate backup step** - rejected because omission is silent.

## Deciding constraint
A guarantee must not depend on remembering a second action.

## Invalidated if
A note is ever found on disk with no commit in its scope.

## Evidence
Asserted.
"@

$w8_r = Invoke-Writer -Body $w8_good -Slug 'writer-ok' -Id 'mem-2026-08-19-writer-ok'
Assert-True  -Condition $w8_r.ok -Message 'writer reports success'
Assert-True  -Condition (Test-Path -LiteralPath $w8_r.path) -Message 'the note exists on disk'
Assert-True  -Condition $w8_r.committed -Message 'the same call created a commit'
Assert-True  -Condition $w8_r.pushed -Message 'the same call pushed'
Assert-True  -Condition $w8_r.verified -Message 'the remote ref was verified'
Assert-True  -Condition (-not $w8_r.backupPending) -Message 'no pending backup on success'

$w8_pGit = Join-Path $fx.GitDirRoot 'portable.git'
$w8_tracked = @(git --git-dir=$w8_pGit --work-tree=$wt ls-tree -r --name-only HEAD)
Assert-True -Condition ($w8_tracked -contains ('Vault/portable/memories/' + [IO.Path]::GetFileName($w8_r.path))) -Message 'the new note is tracked'

# scope lint blocks a proprietary-shaped portable note and writes nothing
$w8_before = @(Get-ChildItem -LiteralPath (Join-Path $wt 'Vault\portable\memories') -File).Count
$w8_dirty = $w8_good -replace 'Asserted\.', 'Evidence in C:\SyntheticProject\builder.'
$w8_dirty = $w8_dirty -replace 'writer-ok', 'writer-dirty'
$w8_rd = Invoke-Writer -Body $w8_dirty -Slug 'writer-dirty' -Id 'mem-2026-08-19-writer-dirty'
Assert-True  -Condition (-not $w8_rd.ok) -Message 'scope lint blocks the write'
Assert-True  -Condition (($w8_rd.errors -join ' ') -match 'SCOPE_LINT') -Message 'the lint failure is named'
$w8_after = @(Get-ChildItem -LiteralPath (Join-Path $wt 'Vault\portable\memories') -File).Count
Assert-Equal -Expected $w8_before -Actual $w8_after -Message 'a blocked write creates no file'

# admission gate blocks a note missing the required id: field and writes nothing
$w8_admBefore = @(Get-ChildItem -LiteralPath (Join-Path $wt 'Vault\portable\memories') -File).Count
$w8_noId = "---`ntype: decision`ntitle: Admission test`nscope: portable`nstatus: active`ncreated: 2026-08-19`n---`n`n## Decision`nNo id field."
$w8_admR = Invoke-Writer -Body $w8_noId -Slug 'admission-fail' -Id 'mem-2026-08-19-admission-fail'
Assert-True  -Condition (-not $w8_admR.ok) -Message 'admission gate blocks the write'
Assert-True  -Condition (($w8_admR.errors -join ' ') -match 'ADMISSION_FAILED') -Message 'the admission failure is named'
$w8_admAfter = @(Get-ChildItem -LiteralPath (Join-Path $wt 'Vault\portable\memories') -File).Count
Assert-Equal -Expected $w8_admBefore -Actual $w8_admAfter -Message 'a rejected admission creates no file'

# ID_MISMATCH: the -Id argument must agree with the frontmatter id: field, or
# the write is rejected before any file is created. The before/after file
# count is the point of this test -- without it, the test would still pass
# even if a note were written despite the mismatch.
$w8_idmBefore = @(Get-ChildItem -LiteralPath (Join-Path $wt 'Vault\portable\memories') -File).Count
$w8_idm = $w8_good -replace 'writer-ok', 'writer-idmismatch'
$w8_idmR = Invoke-Writer -Body $w8_idm -Slug 'writer-idmismatch' -Id 'mem-2026-08-19-writer-completely-different'
Assert-True  -Condition (-not $w8_idmR.ok) -Message 'an id mismatch between -Id and frontmatter blocks the write'
Assert-True  -Condition (($w8_idmR.errors -join ' ') -match 'ID_MISMATCH') -Message 'the id mismatch failure is named ID_MISMATCH'
$w8_idmAfter = @(Get-ChildItem -LiteralPath (Join-Path $wt 'Vault\portable\memories') -File).Count
Assert-Equal -Expected $w8_idmBefore -Actual $w8_idmAfter -Message 'a rejected id mismatch creates no file'

# stdout contract: exactly one compact JSON object on stdout, nothing else
$w8_rawOut = @($w8_good | pwsh -NoProfile -File $w8_writer -MappingDirectory $fx.MappingDir `
    -Scope portable -Tier memories -Type decision -Slug 'stdout-contract' -Id 'mem-2026-08-19-stdout-contract' -SessionId 'sess-writer')
$w8_lines = @($w8_rawOut | Where-Object { $_ -match '\S' })
Assert-Equal -Expected 1 -Actual $w8_lines.Count -Message 'exactly one non-empty line on stdout'
$w8_parsed = $w8_lines[0] | ConvertFrom-Json
Assert-True -Condition ($null -ne $w8_parsed.PSObject.Properties['ok']) -Message 'stdout line is a JSON object with ok field'
# Write a newer mapping version (0002.json) pointing to a non-existent remote.
# Initialize-VaultRepository reads Remote from the map and would reset git config, so
# the map must be the canonical source — a direct `git remote set-url` alone is not enough.
$w8_mapGone = [ordered]@{
    schemaVersion = 1; configVersion = 2
    canonicalRoot = $wt; requiredRootPrefix = $fx.VaultRoot; expectedVaultId = $fx.VaultId
    eventLogPath = 'system\backup-events.jsonl'
    denylistPath = (Resolve-Path $w8_denylist).Path
    scopes = [ordered]@{
        portable = [ordered]@{
            root = 'Vault\portable'; gitDir = (Join-Path $fx.GitDirRoot 'portable.git')
            remote = (Join-Path $fx.RemoteRoot 'gone.git')
            branch = 'main'; mutexName = 'MemoryVaultWriterTest'
            ownedPaths = @('.gitignore','.gitattributes','Vault/portable')
            excludedPaths = @('/Vault/work/')
            userName = 'probe'; userEmail = 'probe@example.invalid'
        }
    }
}
Set-Content -LiteralPath (Join-Path $fx.MappingDir '0002.json') -Value ($w8_mapGone | ConvertTo-Json -Depth 6) -Encoding utf8
$w8_off = $w8_good -replace 'writer-ok', 'writer-offline'
$w8_ro = Invoke-Writer -Body $w8_off -Slug 'writer-offline' -Id 'mem-2026-08-19-writer-offline'
Assert-True -Condition $w8_ro.ok -Message 'an unreachable remote still writes the note'
Assert-True -Condition (Test-Path -LiteralPath $w8_ro.path) -Message 'the note survives a push failure'
Assert-True -Condition $w8_ro.backupPending -Message 'pending backup is reported'
Assert-True -Condition (-not $w8_ro.verified) -Message 'never reports verified when the push failed'

# credential scrub: secrets must not survive in any output shape
$w8_scrubSrc = [System.IO.File]::ReadAllText((Resolve-Path $w8_writer).Path)
$w8_scrubMatch = [regex]::Match($w8_scrubSrc, '(?s)(function Invoke-CredentialScrub \{.*?\n\})')
if (-not $w8_scrubMatch.Success) { throw 'Could not locate Invoke-CredentialScrub in script' }
Invoke-Expression $w8_scrubMatch.Groups[1].Value
$w8_cases = @(
    'https://user:FAKEPW1@host/path',
    'https://x-access-token:FAKETOKEN99@host/o/r',
    'https://host/cb?code=FAKEPW1&state=1',
    'https://host/api?token=FAKEPW1&other=1'
)
foreach ($w8_case in $w8_cases) {
    $w8_scrubbed = Invoke-CredentialScrub -Text $w8_case
    Assert-True -Condition (-not $w8_scrubbed.Contains('FAKEPW1')) -Message "secret not present after scrub: $w8_case"
    Assert-True -Condition (-not $w8_scrubbed.Contains('FAKETOKEN99')) -Message "token not present after scrub: $w8_case"
}

if ($w8_standaloneRun) { Write-TestSummary; exit (Get-TestFailureCount) }
