function New-ResolveFixture {
    param([string]$Name = 'resolve')
    $fx = New-TestVault -Name $Name
    $map = [ordered]@{
        schemaVersion      = 1
        configVersion      = 1
        canonicalRoot      = $fx.VaultRoot
        requiredRootPrefix = $fx.VaultRoot
        expectedVaultId    = $fx.VaultId
        eventLogPath       = 'system\backup-events.jsonl'
        scopes             = [ordered]@{
            portable = [ordered]@{
                root          = 'Vault\portable'
                gitDir        = (Join-Path $fx.GitDirRoot 'portable.git')
                remote        = (Join-Path $fx.RemoteRoot 'portable.git')
                branch        = 'main'
                mutexName     = 'MemoryVaultPortableTest'
                ownedPaths    = @('.gitignore','.gitattributes','Welcome.md','Vault/portable')
                excludedPaths = @('/Vault/work/','/Memory_System_Architecture_v2.md')
            }
            work = [ordered]@{
                root          = 'Vault\work'
                gitDir        = (Join-Path $fx.GitDirRoot 'work.git')
                remote        = (Join-Path $fx.RemoteRoot 'work.git')
                branch        = 'main'
                mutexName     = 'MemoryVaultWorkTest'
                ownedPaths    = @('.gitignore','.gitattributes','Memory_System_Architecture_v2.md','Vault/work')
                excludedPaths = @('/Vault/portable/','/Welcome.md')
            }
        }
    }
    Set-Content -LiteralPath (Join-Path $fx.MappingDir '0001.json') -Value ($map | ConvertTo-Json -Depth 6) -Encoding utf8
    return $fx
}

$fx = New-ResolveFixture
$r = Resolve-MemoryVault -MappingDirectory $fx.MappingDir -Scope portable -Tier memories
Assert-Equal -Expected $fx.VaultId -Actual $r.VaultId -Message 'resolves the fixture vault id'
Assert-Equal -Expected 1 -Actual $r.ConfigVersion -Message 'selects config version 1'
Assert-Equal -Expected (Join-Path $fx.VaultRoot 'Vault\portable\memories') -Actual $r.TierPath -Message 'resolves portable memories tier'
Assert-Equal -Expected 'main' -Actual $r.Branch -Message 'carries the branch'

# highest version wins
$fx2 = New-ResolveFixture -Name 'resolve-v2'
$m1 = Get-Content -LiteralPath (Join-Path $fx2.MappingDir '0001.json') -Raw | ConvertFrom-Json
$m1.configVersion = 2
Set-Content -LiteralPath (Join-Path $fx2.MappingDir '0002.json') -Value ($m1 | ConvertTo-Json -Depth 6) -Encoding utf8
$r2 = Resolve-MemoryVault -MappingDirectory $fx2.MappingDir -Scope work -Tier inbox
Assert-Equal -Expected 2 -Actual $r2.ConfigVersion -Message 'selects the highest mapping version'

# invalid latest must NOT fall back to an older valid version
$fx3 = New-ResolveFixture -Name 'resolve-bad-latest'
Set-Content -LiteralPath (Join-Path $fx3.MappingDir '0002.json') -Value '{ not json' -Encoding utf8
Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fx3.MappingDir -Scope portable -Tier memories } `
    -MatchPattern 'MAPPING_INVALID_JSON' -Message 'invalid latest mapping fails without fallback'

# configVersion must match the filename
$fx4 = New-ResolveFixture -Name 'resolve-version-mismatch'
$m4 = Get-Content -LiteralPath (Join-Path $fx4.MappingDir '0001.json') -Raw | ConvertFrom-Json
$m4.configVersion = 7
Set-Content -LiteralPath (Join-Path $fx4.MappingDir '0001.json') -Value ($m4 | ConvertTo-Json -Depth 6) -Encoding utf8
Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fx4.MappingDir -Scope portable -Tier memories } `
    -MatchPattern 'MAPPING_VERSION_MISMATCH' -Message 'configVersion must match filename'

# wrong marker
$fx5 = New-ResolveFixture -Name 'resolve-bad-marker'
Set-Content -LiteralPath (Join-Path $fx5.VaultRoot 'system\vault-marker.json') `
    -Value (@{ schemaVersion = 1; vaultId = [guid]::NewGuid().ToString() } | ConvertTo-Json) -Encoding utf8
Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fx5.MappingDir -Scope portable -Tier memories } `
    -MatchPattern 'MARKER_MISMATCH' -Message 'wrong marker id fails closed'

# root outside the required prefix
$fx6 = New-ResolveFixture -Name 'resolve-outside-prefix'
$m6 = Get-Content -LiteralPath (Join-Path $fx6.MappingDir '0001.json') -Raw | ConvertFrom-Json
$m6.requiredRootPrefix = (Join-Path $fx6.Root 'nowhere')
Set-Content -LiteralPath (Join-Path $fx6.MappingDir '0001.json') -Value ($m6 | ConvertTo-Json -Depth 6) -Encoding utf8
Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fx6.MappingDir -Scope portable -Tier memories } `
    -MatchPattern 'ROOT_OUTSIDE_REQUIRED_PREFIX' -Message 'canonical root outside required prefix fails closed'

# git dir inside the protected tree
$fx7 = New-ResolveFixture -Name 'resolve-gitdir-inside'
$m7 = Get-Content -LiteralPath (Join-Path $fx7.MappingDir '0001.json') -Raw | ConvertFrom-Json
$m7.scopes.portable.gitDir = (Join-Path $fx7.VaultRoot 'portable.git')
Set-Content -LiteralPath (Join-Path $fx7.MappingDir '0001.json') -Value ($m7 | ConvertTo-Json -Depth 6) -Encoding utf8
Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fx7.MappingDir -Scope portable -Tier memories } `
    -MatchPattern 'GITDIR_INSIDE_PROTECTED_TREE' -Message 'git dir inside the required root prefix fails closed'

# archive paths are rejected
$fx8 = New-ResolveFixture -Name 'resolve-archive'
$archive = Join-Path $fx8.Root 'vault.pre-v2-20260818'
Copy-Item -LiteralPath $fx8.VaultRoot -Destination $archive -Recurse
$m8 = Get-Content -LiteralPath (Join-Path $fx8.MappingDir '0001.json') -Raw | ConvertFrom-Json
$m8.canonicalRoot = $archive
$m8.requiredRootPrefix = $fx8.Root
Set-Content -LiteralPath (Join-Path $fx8.MappingDir '0001.json') -Value ($m8 | ConvertTo-Json -Depth 6) -Encoding utf8
Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fx8.MappingDir -Scope portable -Tier memories } `
    -MatchPattern 'ROOT_IS_ARCHIVE' -Message 'archive root fails closed'

# empty mapping directory
$fx9 = New-TestVault -Name 'resolve-empty-mapping'
Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fx9.MappingDir -Scope portable -Tier memories } `
    -MatchPattern 'MAPPING_NONE_FOUND' -Message 'empty mapping directory fails closed'

# archive segment rule — false positive: vault under 'Archived Notes' parent must NOT throw ROOT_IS_ARCHIVE
$fxAP = New-ResolveFixture -Name 'resolve-archived-parent'
$apVaultRoot = Join-Path $fxAP.Root 'Archived Notes\vault'
foreach ($d in @(
    "$apVaultRoot\system\migration",
    "$apVaultRoot\Vault\portable\inbox", "$apVaultRoot\Vault\portable\memories",
    "$apVaultRoot\Vault\work\inbox", "$apVaultRoot\Vault\work\memories"
)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
Set-Content -LiteralPath "$apVaultRoot\system\vault-marker.json" `
    -Value ([pscustomobject]@{ schemaVersion = 1; vaultId = $fxAP.VaultId; created = (Get-Date).ToString('o') } | ConvertTo-Json) -Encoding utf8
$mAP = Get-Content -LiteralPath (Join-Path $fxAP.MappingDir '0001.json') -Raw | ConvertFrom-Json
$mAP.canonicalRoot = $apVaultRoot
$mAP.requiredRootPrefix = (Join-Path $fxAP.Root 'Archived Notes')
Set-Content -LiteralPath (Join-Path $fxAP.MappingDir '0001.json') -Value ($mAP | ConvertTo-Json -Depth 6) -Encoding utf8
$rAP = Resolve-MemoryVault -MappingDirectory $fxAP.MappingDir -Scope portable -Tier memories
Assert-Equal -Expected $fxAP.VaultId -Actual $rAP.VaultId -Message 'vault under Archived Notes ancestor does not trigger archive guard'

# archive segment rule — true positive: an exact ARCHIVED segment in the root is still caught
$fxAS = New-ResolveFixture -Name 'resolve-arch-segment'
$asVaultRoot = Join-Path $fxAS.Root 'ARCHIVED\vault'
foreach ($d in @(
    "$asVaultRoot\system\migration",
    "$asVaultRoot\Vault\portable\inbox", "$asVaultRoot\Vault\portable\memories",
    "$asVaultRoot\Vault\work\inbox", "$asVaultRoot\Vault\work\memories"
)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
Set-Content -LiteralPath "$asVaultRoot\system\vault-marker.json" `
    -Value ([pscustomobject]@{ schemaVersion = 1; vaultId = $fxAS.VaultId; created = (Get-Date).ToString('o') } | ConvertTo-Json) -Encoding utf8
$mAS = Get-Content -LiteralPath (Join-Path $fxAS.MappingDir '0001.json') -Raw | ConvertFrom-Json
$mAS.canonicalRoot = $asVaultRoot
$mAS.requiredRootPrefix = $fxAS.Root
Set-Content -LiteralPath (Join-Path $fxAS.MappingDir '0001.json') -Value ($mAS | ConvertTo-Json -Depth 6) -Encoding utf8
Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fxAS.MappingDir -Scope portable -Tier memories } `
    -MatchPattern 'ROOT_IS_ARCHIVE' -Message 'exact ARCHIVED segment in root path still triggers archive guard'

# CRITICAL 3 — mapping ownership validation (Resolve-MemoryVault)

# an ownedPath that escapes its scope root via '..' is rejected
$fxC3a = New-ResolveFixture -Name 'resolve-c3-escape'
$mC3a = Get-Content -LiteralPath (Join-Path $fxC3a.MappingDir '0001.json') -Raw | ConvertFrom-Json
$mC3a.scopes.portable.ownedPaths = @('.gitignore', '../escape.txt')
Set-Content -LiteralPath (Join-Path $fxC3a.MappingDir '0001.json') -Value ($mC3a | ConvertTo-Json -Depth 6) -Encoding utf8
Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fxC3a.MappingDir -Scope portable -Tier memories } `
    -MatchPattern 'OWNED_PATH_ESCAPES_ROOT' -Message 'CRITICAL 3: owned path escaping scope root via .. is rejected'

# both scopes sharing a gitDir is rejected
$fxC3b = New-ResolveFixture -Name 'resolve-c3-sharedgitdir'
$mC3b = Get-Content -LiteralPath (Join-Path $fxC3b.MappingDir '0001.json') -Raw | ConvertFrom-Json
$mC3b.scopes.work.gitDir = $mC3b.scopes.portable.gitDir
Set-Content -LiteralPath (Join-Path $fxC3b.MappingDir '0001.json') -Value ($mC3b | ConvertTo-Json -Depth 6) -Encoding utf8
Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fxC3b.MappingDir -Scope portable -Tier memories } `
    -MatchPattern 'SCOPES_SHARE_GITDIR' -Message 'CRITICAL 3: both scopes pointing at the same gitDir is rejected'

# both scopes sharing a remote is rejected
$fxC3c = New-ResolveFixture -Name 'resolve-c3-sharedremote'
$mC3c = Get-Content -LiteralPath (Join-Path $fxC3c.MappingDir '0001.json') -Raw | ConvertFrom-Json
$mC3c.scopes.work.remote = $mC3c.scopes.portable.remote
Set-Content -LiteralPath (Join-Path $fxC3c.MappingDir '0001.json') -Value ($mC3c | ConvertTo-Json -Depth 6) -Encoding utf8
Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fxC3c.MappingDir -Scope portable -Tier memories } `
    -MatchPattern 'SCOPES_SHARE_REMOTE' -Message 'CRITICAL 3: both scopes sharing a remote is rejected'

# a pathspec-magic owned path (leading ':', e.g. :(glob)) is rejected so entries stay literal
$fxC3d = New-ResolveFixture -Name 'resolve-c3-pathspecmagic'
$mC3d = Get-Content -LiteralPath (Join-Path $fxC3d.MappingDir '0001.json') -Raw | ConvertFrom-Json
$mC3d.scopes.portable.ownedPaths = @('.gitignore', ':(glob)**/*.secret')
Set-Content -LiteralPath (Join-Path $fxC3d.MappingDir '0001.json') -Value ($mC3d | ConvertTo-Json -Depth 6) -Encoding utf8
Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fxC3d.MappingDir -Scope portable -Tier memories } `
    -MatchPattern 'OWNED_PATH_PATHSPEC_MAGIC' -Message 'CRITICAL 3: pathspec-magic owned path is rejected'

# a shared-name-prefix sibling path (Vault/portable-archive vs Vault/portable) is accepted,
# not falsely treated as containment/overlap by a naive string-prefix comparison
$fxC3e = New-ResolveFixture -Name 'resolve-c3-siblingprefix'
$mC3e = Get-Content -LiteralPath (Join-Path $fxC3e.MappingDir '0001.json') -Raw | ConvertFrom-Json
$mC3e.scopes.work.ownedPaths = @(@($mC3e.scopes.work.ownedPaths) + 'Vault/portable-archive')
Set-Content -LiteralPath (Join-Path $fxC3e.MappingDir '0001.json') -Value ($mC3e | ConvertTo-Json -Depth 6) -Encoding utf8
$rC3e = Resolve-MemoryVault -MappingDirectory $fxC3e.MappingDir -Scope work -Tier memories
Assert-Equal -Expected $fxC3e.VaultId -Actual $rC3e.VaultId `
    -Message 'CRITICAL 3: shared-prefix sibling owned path (portable-archive vs portable) is accepted, not falsely rejected as overlap'

# an ownedPath in one scope that reaches into the OTHER scope's root is rejected — this is the
# guard that stops e.g. `portable` acquiring ownership of `work`'s vault content, which would
# stage employer material into the personal repo and push it to a personal GitHub remote
$fxC3f = New-ResolveFixture -Name 'resolve-c3-crossscopeoverlap'
$mC3f = Get-Content -LiteralPath (Join-Path $fxC3f.MappingDir '0001.json') -Raw | ConvertFrom-Json
$mC3f.scopes.portable.ownedPaths = @(@($mC3f.scopes.portable.ownedPaths) + 'Vault/work')
Set-Content -LiteralPath (Join-Path $fxC3f.MappingDir '0001.json') -Value ($mC3f | ConvertTo-Json -Depth 6) -Encoding utf8
Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fxC3f.MappingDir -Scope portable -Tier memories } `
    -MatchPattern 'OWNED_PATH_OVERLAPS_OTHER_SCOPE' -Message 'CRITICAL 3: an owned path reaching into the other scope''s root is rejected'

# negative control for the overlap guard above: owning one's own scope root (Vault/portable),
# with a legitimately adjacent sibling directory (Vault/portable-archive) present on disk, must
# still resolve successfully — without this control an over-broad guard that rejected every
# mapping would still pass the positive test above
$fxC3g = New-ResolveFixture -Name 'resolve-c3-nooverlap'
New-Item -ItemType Directory -Path (Join-Path $fxC3g.VaultRoot 'Vault\portable-archive') -Force | Out-Null
$rC3g = Resolve-MemoryVault -MappingDirectory $fxC3g.MappingDir -Scope portable -Tier memories
Assert-Equal -Expected $fxC3g.VaultId -Actual $rC3g.VaultId `
    -Message 'CRITICAL 3: owning one''s own scope root alongside a legitimately adjacent sibling directory resolves successfully (negative control)'

# CRITICAL 3b — reparse points (junctions/symlinks) nested inside an owned path defeat a naive
# string-prefix containment check, because [IO.Path]::GetFullPath() normalises the path string
# but never resolves reparse points. The vault design forbids reparse points anywhere inside it
# (OI-1), so any reparse point discovered at or beneath an owned path must be rejected outright,
# regardless of where it actually points.

# a junction nested inside 'portable's owned root that targets 'work's tree is rejected with the
# specific reparse-point error -- this is the exact defect reported: the string
# 'Vault\portable\leak\...' still starts with the portable root, but the OS resolves reads/writes
# through the junction into 'work', which would stage employer content into the personal repo
$fxC3h = New-ResolveFixture -Name 'resolve-c3-reparse-crossscope'
$c3hLink = Join-Path $fxC3h.VaultRoot 'Vault\portable\leak'
New-Item -ItemType Junction -Path $c3hLink -Target (Join-Path $fxC3h.VaultRoot 'Vault\work') | Out-Null
try {
    Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fxC3h.MappingDir -Scope portable -Tier memories } `
        -MatchPattern 'OWNED_PATH_IS_REPARSE_POINT' `
        -Message 'CRITICAL 3b: a junction nested inside an owned path that targets the other scope''s tree is rejected'
} finally {
    [System.IO.Directory]::Delete($c3hLink, $false)
}

# a junction nested inside 'portable's owned root whose target lies entirely outside the vault is
# likewise rejected -- reparse points are forbidden anywhere in the vault regardless of where they
# point, not merely when the target happens to land inside another scope
$fxC3i = New-ResolveFixture -Name 'resolve-c3-reparse-outsidevault'
$c3iLink = Join-Path $fxC3i.VaultRoot 'Vault\portable\leak'
New-Item -ItemType Junction -Path $c3iLink -Target $fxC3i.Root | Out-Null
try {
    Assert-Throws -Script { Resolve-MemoryVault -MappingDirectory $fxC3i.MappingDir -Scope portable -Tier memories } `
        -MatchPattern 'OWNED_PATH_IS_REPARSE_POINT' `
        -Message 'CRITICAL 3b: a junction nested inside an owned path whose target is entirely outside the vault is rejected'
} finally {
    [System.IO.Directory]::Delete($c3iLink, $false)
}

# negative control for the reparse-point guard above: the existing shared-name-prefix sibling
# (Vault/portable-archive, an ordinary directory with no reparse points anywhere in it) must still
# resolve successfully -- without this control an over-broad guard that rejected every mapping
# with any sibling directory present would still pass the two positive tests above
$fxC3j = New-ResolveFixture -Name 'resolve-c3-reparse-negativecontrol'
New-Item -ItemType Directory -Path (Join-Path $fxC3j.VaultRoot 'Vault\portable-archive') -Force | Out-Null
$rC3j = Resolve-MemoryVault -MappingDirectory $fxC3j.MappingDir -Scope portable -Tier memories
Assert-Equal -Expected $fxC3j.VaultId -Actual $rC3j.VaultId `
    -Message 'CRITICAL 3b: ordinary adjacent sibling directory (no reparse points) still resolves successfully (negative control)'

# CRITICAL 3c — regression for the OneDrive Files On-Demand false positive: the ReparsePoint
# file attribute is set on every OneDrive placeholder file (un-hydrated cloud content), not just
# on genuine junctions/symlinks, so it cannot be the discriminator the reparse-point guard uses.
# Find-MemoryVaultReparsePointUnder now delegates the "is this a genuine link" decision entirely
# to Test-MemoryVaultIsGenuineLink (ResolveLinkTarget-based). An OneDrive placeholder cannot be
# fabricated on demand in a test fixture (it requires the real OneDrive sync engine to plant a
# cloud reparse tag), so this test exercises that exact helper directly -- the same function the
# production guard calls for every candidate -- with the three shapes that fully characterise its
# contract: a genuine junction (must read as a link), an ordinary directory, and an ordinary file
# (both must read as NOT a link, which is exactly how an OneDrive placeholder evaluates, since it
# also has a null link target). Because the helper is the sole decision point, proving it correct
# for these three shapes proves the OneDrive case is handled without needing a real cloud tag.
$fxC3k = New-ResolveFixture -Name 'resolve-c3-genuinelink-helper'

$c3kJunctionLink = Join-Path $fxC3k.VaultRoot 'Vault\portable\link-check'
New-Item -ItemType Junction -Path $c3kJunctionLink -Target (Join-Path $fxC3k.VaultRoot 'Vault\work') | Out-Null
try {
    Assert-Equal -Expected $true -Actual (Test-MemoryVaultIsGenuineLink -Path $c3kJunctionLink) `
        -Message 'CRITICAL 3c: a genuine junction is identified as a link by Test-MemoryVaultIsGenuineLink'
} finally {
    [System.IO.Directory]::Delete($c3kJunctionLink, $false)
}

$c3kOrdinaryDir = Join-Path $fxC3k.VaultRoot 'Vault\portable\ordinary-dir'
New-Item -ItemType Directory -Path $c3kOrdinaryDir -Force | Out-Null
Assert-Equal -Expected $false -Actual (Test-MemoryVaultIsGenuineLink -Path $c3kOrdinaryDir) `
    -Message 'CRITICAL 3c: an ordinary directory (no link target) is NOT identified as a link -- the OneDrive-placeholder shape'

$c3kOrdinaryFile = Join-Path $fxC3k.VaultRoot 'Vault\portable\ordinary-file.md'
Set-Content -LiteralPath $c3kOrdinaryFile -Value 'not a link' -Encoding utf8
Assert-Equal -Expected $false -Actual (Test-MemoryVaultIsGenuineLink -Path $c3kOrdinaryFile) `
    -Message 'CRITICAL 3c: an ordinary file (no link target) is NOT identified as a link -- the OneDrive-placeholder shape'

Assert-Equal -Expected $false -Actual (Test-MemoryVaultIsGenuineLink -Path (Join-Path $fxC3k.Root 'does-not-exist')) `
    -Message 'CRITICAL 3c: a path that does not exist yet is NOT identified as a link, and does not throw'
