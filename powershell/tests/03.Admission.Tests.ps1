function New-ValidNote {
    param([string]$Dir, [string]$FileName = 'decision--example-decision.md',
          [string]$Id = 'mem-2026-08-19-example-decision', [string]$Scope = 'portable')
    $content = @"
---
id:             $Id
type:           decision
title:          An example decision
scope:          $Scope
status:         active
created:        2026-08-19
source_session: 00000000
validated_by:   asserted
confidence:     medium
supersedes:     []
tags:           []
---

## Decision
Chose the example.

## Rejected
- **Another option** - rejected because it was worse.

## Deciding constraint
The example had to exist.

## Invalidated if
A better example appears in the same folder.

## Evidence
No evidence; asserted.
"@
    $p = Join-Path $Dir $FileName
    Set-Content -LiteralPath $p -Value $content -Encoding utf8
    return $p
}

$fx = New-TestVault -Name 'admission'
$dir = Join-Path $fx.VaultRoot 'Vault\portable\memories'

$good = New-ValidNote -Dir $dir
$r = Test-NoteAdmission -Path $good -ExpectedScope portable
Assert-True  -Condition $r.IsAdmissible -Message 'a well-formed note is admissible'
Assert-Equal -Expected 'mem-2026-08-19-example-decision' -Actual $r.Id -Message 'extracts the id'
Assert-Equal -Expected 'decision' -Actual $r.Type -Message 'extracts the type'

# scope mismatch between frontmatter and location
$mismatch = New-ValidNote -Dir $dir -FileName 'decision--scope-mismatch.md' -Id 'mem-2026-08-19-scope-mismatch' -Scope 'work'
$rm = Test-NoteAdmission -Path $mismatch -ExpectedScope portable
Assert-True -Condition (-not $rm.IsAdmissible) -Message 'scope mismatch is inadmissible'
Assert-True -Condition ($rm.Violations -contains 'SCOPE_MISMATCH') -Message 'scope mismatch is named'

# filename type prefix must match the frontmatter type
$badName = New-ValidNote -Dir $dir -FileName 'pattern--wrong-prefix.md' -Id 'mem-2026-08-19-wrong-prefix'
$rn = Test-NoteAdmission -Path $badName -ExpectedScope portable
Assert-True -Condition (-not $rn.IsAdmissible) -Message 'filename type mismatch is inadmissible'
Assert-True -Condition ($rn.Violations -contains 'FILENAME_TYPE_MISMATCH') -Message 'filename type prefix must match type'

# a missing body section
$missing = Join-Path $dir 'decision--missing-section.md'
$src = Get-Content -LiteralPath $good -Raw
Set-Content -LiteralPath $missing -Value ($src -replace '(?ms)\n## Invalidated if.*?\n(?=## Evidence)', "`n") -Encoding utf8
$rs = Test-NoteAdmission -Path $missing -ExpectedScope portable
Assert-True -Condition (-not $rs.IsAdmissible) -Message 'a missing body section is inadmissible'
Assert-True -Condition ($rs.Violations -contains 'MISSING_SECTION:Invalidated if') -Message 'the missing section is named'

# an extra frontmatter key breaks the closed list
$extra = Join-Path $dir 'decision--extra-key.md'
Set-Content -LiteralPath $extra -Value ($src -replace '(?m)^tags:\s+\[\]\r?$', "tags:           []`nsuperseded_by:  something") -Encoding utf8
$re = Test-NoteAdmission -Path $extra -ExpectedScope portable
Assert-True -Condition ($re.Violations -contains 'FRONTMATTER_UNKNOWN_KEY:superseded_by') -Message 'unknown frontmatter key is rejected'

# a plain markdown file, e.g. a stray or conflict copy
$stray = Join-Path $dir 'p1-DESKTOP-ABC123.md'
Set-Content -LiteralPath $stray -Value 'simulated OneDrive conflict copy' -Encoding utf8
$rc = Test-NoteAdmission -Path $stray -ExpectedScope portable
Assert-True -Condition (-not $rc.IsAdmissible) -Message 'a conflict-copy-shaped file is inadmissible'
Assert-True -Condition ($rc.Violations -contains 'NO_FRONTMATTER') -Message 'missing frontmatter is named'

Assert-Throws -Script { Test-NoteAdmission -Path (Join-Path $dir 'nope.md') } `
    -MatchPattern 'ADMISSION_PATH_MISSING' -Message 'missing path fails closed'
