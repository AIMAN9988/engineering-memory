$fx = New-TestVault -Name 'newnote'
$tier = Join-Path $fx.VaultRoot 'Vault\portable\memories'

function Get-SampleBody {
    param([string]$Id)
    return @"
---
id:             $Id
type:           decision
title:          Sample
scope:          portable
status:         active
created:        2026-08-19
source_session: 00000000
validated_by:   asserted
confidence:     medium
supersedes:     []
tags:           []
---

## Decision
Sample.

## Rejected
- **Other** - rejected because sample.

## Deciding constraint
Sample constraint.

## Invalidated if
The sample stops being a sample.

## Evidence
Asserted.
"@
}

$id = 'mem-2026-08-19-sample'
$a = New-MemoryNote -TierPath $tier -Type decision -Slug 'sample' -Id $id -Content (Get-SampleBody -Id $id)
Assert-Equal -Expected 'decision--sample.md' -Actual $a.FileName -Message 'uses the standard filename first'
Assert-True  -Condition (-not $a.Collided) -Message 'first write does not collide'
Assert-True  -Condition ($a.ByteHash.Length -eq 64) -Message 'returns a sha256 of the written bytes'

$b = New-MemoryNote -TierPath $tier -Type decision -Slug 'sample' -Id $id -Content (Get-SampleBody -Id $id)
Assert-True  -Condition $b.Collided -Message 'second write reports a collision'
Assert-True  -Condition ($b.FileName -match '^decision--sample--\d{8}-\d{6}(-\d+)?\.md$') -Message 'collision produces a timestamped name'
Assert-True  -Condition ($b.Id -ne $id) -Message 'collision also makes the id unique'
Assert-True  -Condition ($b.Id -like "$id--*") -Message 'the unique id derives from the requested id'

$original = Get-Content -LiteralPath $a.Path -Raw -Encoding utf8
Assert-True -Condition ($original -match [regex]::Escape($id)) -Message 'the first note was not modified by the second write'

$written = Get-Content -LiteralPath $b.Path -Raw -Encoding utf8
Assert-True -Condition ($written -match [regex]::Escape($b.Id)) -Message 'the written file carries the unique id'

$adm = Test-NoteAdmission -Path $a.Path -ExpectedScope portable
Assert-True -Condition $adm.IsAdmissible -Message 'a note produced by the writer passes admission'

Assert-Throws -Script {
    New-MemoryNote -TierPath (Join-Path $fx.VaultRoot 'Vault\portable\nope') -Type decision `
        -Slug 'x' -Id 'mem-2026-08-19-x' -Content (Get-SampleBody -Id 'mem-2026-08-19-x')
} -MatchPattern 'TIER_PATH_MISSING' -Message 'a missing tier directory fails closed'

Assert-Throws -Script {
    New-MemoryNote -TierPath $tier -Type decision -Slug 'Bad_Slug' -Id 'mem-2026-08-19-bad' `
        -Content (Get-SampleBody -Id 'mem-2026-08-19-bad')
} -MatchPattern 'SLUG_MALFORMED' -Message 'a malformed slug fails closed'

Assert-Throws -Script {
    New-MemoryNote -TierPath $tier -Type decision -Slug 'malformed' -Id 'bad-id-no-date' `
        -Content (Get-SampleBody -Id 'bad-id-no-date')
} -MatchPattern 'ID_MALFORMED' -Message 'a malformed id fails closed'

# Numeric-increment branch: three consecutive writes force the -1 suffix when
# writes 2 and 3 land in the same second (typical on modern hardware).
$n07ni_slug = 'numinc'
$n07ni_id   = 'mem-2026-08-19-numinc'

$n07ni_w1 = New-MemoryNote -TierPath $tier -Type decision -Slug $n07ni_slug `
    -Id $n07ni_id -Content (Get-SampleBody -Id $n07ni_id)
$n07ni_hash1 = (Get-FileHash -LiteralPath $n07ni_w1.Path -Algorithm SHA256).Hash

$n07ni_w2 = New-MemoryNote -TierPath $tier -Type decision -Slug $n07ni_slug `
    -Id $n07ni_id -Content (Get-SampleBody -Id $n07ni_id)
$n07ni_hash2 = (Get-FileHash -LiteralPath $n07ni_w2.Path -Algorithm SHA256).Hash

$n07ni_w3 = New-MemoryNote -TierPath $tier -Type decision -Slug $n07ni_slug `
    -Id $n07ni_id -Content (Get-SampleBody -Id $n07ni_id)

Assert-True -Condition ($n07ni_w3.FileName -match '--numinc--\d{8}-\d{6}-1\.md$') `
    -Message 'numeric-increment branch produces -1 suffix in filename'
Assert-True -Condition ($n07ni_w3.Id -like "$n07ni_id--*-1") `
    -Message 'numeric-increment branch carries -1 suffix in frontmatter id'

$n07ni_c3 = Get-Content -LiteralPath $n07ni_w3.Path -Raw -Encoding utf8
Assert-True -Condition ($n07ni_c3 -match [regex]::Escape($n07ni_w3.Id)) `
    -Message 'numeric-increment file frontmatter id matches the returned id'

Assert-Equal -Expected $n07ni_hash1 `
    -Actual (Get-FileHash -LiteralPath $n07ni_w1.Path -Algorithm SHA256).Hash `
    -Message 'first numinc file is byte-unchanged after third write'
Assert-Equal -Expected $n07ni_hash2 `
    -Actual (Get-FileHash -LiteralPath $n07ni_w2.Path -Algorithm SHA256).Hash `
    -Message 'second numinc file is byte-unchanged after third write'

# Regression test: a rejected duplicate id must leave no orphan file behind.
# Write one note, snapshot the file count, then attempt a second write with a different
# slug but the same id.  The call must throw ID_ALREADY_PRESENT: and the tier must
# contain exactly the same number of .md files as before — no empty orphan.
$r8dup_id   = 'mem-2026-08-19-duporph'
$r8dup_base = New-MemoryNote -TierPath $tier -Type decision -Slug 'duporph' `
    -Id $r8dup_id -Content (Get-SampleBody -Id $r8dup_id)
$r8dup_countBefore = @(Get-ChildItem -LiteralPath $tier -Filter '*.md' -File).Count

Assert-Throws -Script {
    New-MemoryNote -TierPath $tier -Type decision -Slug 'duporph2' `
        -Id $r8dup_id -Content (Get-SampleBody -Id $r8dup_id)
} -MatchPattern 'ID_ALREADY_PRESENT' -Message 'duplicate id throws before any file is written'

$r8dup_countAfter  = @(Get-ChildItem -LiteralPath $tier -Filter '*.md' -File).Count
Assert-Equal -Expected $r8dup_countBefore -Actual $r8dup_countAfter `
    -Message 'rejected duplicate leaves no orphan file in the tier'

$r8dup_zeroByte = @(
    Get-ChildItem -LiteralPath $tier -Filter '*.md' -File |
        Where-Object { $_.Length -eq 0 }
).Count
Assert-Equal -Expected 0 -Actual $r8dup_zeroByte `
    -Message 'no zero-byte md file exists in the tier after rejected duplicate'
