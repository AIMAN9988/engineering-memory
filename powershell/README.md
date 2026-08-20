# PowerShell backend — atomic write and backup

Optional. The `remember` skill works with a plain file write on any platform; this backend exists
for people who want the write and its Git backup to be **one action**, so a note cannot be written
and then left unbacked up.

Requires **PowerShell 7+**. No modules to install — the test harness is hand-rolled and has zero
dependencies.

## What it adds

| Step | Guard |
|---|---|
| Structural check | closed frontmatter list, five sections in order, filename ↔ `type` agreement, id format |
| Credential scan | private-key blocks, provider tokens, cloud access keys, bearer headers, `password=` assignments — in **both** scopes |
| Scope lint | a `portable` note naming a project root, UNC path, corporate host or email address is rejected |
| Create-only write | `FileMode.CreateNew`, so the filesystem itself refuses to overwrite an existing note |
| Commit and push | verified against the remote, single-writer, never force |

A Git failure never rolls back a written note. It reports `backupPending`, and the hourly
reconciliation job retries.

## Layout

```
automation/
  MemoryVault/          module — resolve, validate, commit, restore
  data/*.json           versioned denylists (immutable; changes create a new version)
  remember-write.v1.ps1 write + backup as one action
  obsidian-backup.v1.ps1 hourly reconciliation
  backup-status.v1.ps1  read-only status
  restore-vault.v1.ps1  recovery into a new destination
tests/                  13 test files, run with tests/run-all.ps1
```

## Run the tests

```powershell
pwsh -NoProfile -File tests\run-all.ps1
```

Expect `Failures: 0`.

> **Windows path length.** Fixtures create deep temporary directories. Clone to a short path such
> as `C:\repos\`. At a deep clone path the fixtures can exceed the 260-character `MAX_PATH` limit
> and tests fail with confusing Git errors that are not code defects.

## Configure

The backend resolves everything from a **mapping file** — the skill itself holds no vault path.
Mapping files live in a directory you choose, named `0001.json`, `0002.json`, …; the highest
number wins, and existing files are never edited.

```jsonc
{
  "schemaVersion": 1,
  "configVersion": 1,
  "canonicalRoot": "<absolute path to the vault>",
  "requiredRootPrefix": "<path the vault must live under>",
  "expectedVaultId": "<guid from system/vault-marker.json>",
  "eventLogPath": "system\\backup-events.jsonl",
  "denylistPath": "<absolute path to scope-denylist.v1.json>",
  "scopes": {
    "portable": {
      "root": "Vault\\portable",
      "gitDir": "<git dir, OUTSIDE the vault>",
      "remote": "https://github.com/you/your-portable-repo.git",
      "branch": "main",
      "mutexName": "MemoryVaultPortable",
      "ownedPaths": [".gitignore", ".gitattributes", "Vault/portable"],
      "excludedPaths": ["/Vault/work/"],
      "userName": "you",
      "userEmail": "you@example.invalid"
    },
    "work": { "...": "same shape, different root, git dir and remote" }
  }
}
```

Design constraints the mapping validator enforces, and why:

- **Git directories live outside the vault.** If the vault is in a synced folder, Git metadata in
  it will be corrupted by sync, and a scoped delete becomes far more dangerous.
- **The two scopes may not share a `gitDir` or a `remote`.** Sharing either defeats the entire
  point of having two scopes.
- **Owned paths may not escape their scope root or overlap the other scope's root**, and may not
  contain Git pathspec magic — comparisons are segment-aware and case-insensitive.
- **No symlink or junction anywhere in the vault.** Test for a link by its *link target*, never by
  the `ReparsePoint` attribute: cloud-storage placeholder files all carry that attribute, so an
  attribute-based check rejects the entire vault.

## Write a note

```powershell
$body | pwsh -NoProfile -File automation\remember-write.v1.ps1 `
    -MappingDirectory <mapping dir> `
    -Scope portable -Tier memories -Type decision `
    -Slug my-slug -Id mem-2026-01-01-my-slug -SessionId <session id>
```

One JSON object on stdout:

- `ok: false` — nothing written; the reason is in `errors[]`
- `ok: true, backupPending: false, verified: true` — written and backed up
- `ok: true, backupPending: true` — **the note is safe**; only the backup did not complete

## Schedule reconciliation

`obsidian-backup.v1.ps1 -Scope all` catches notes edited directly in an editor and retries pending
pushes. Register it with your platform's scheduler. It refuses to commit while any note fails
validation, so a malformed note blocks backup until a human resolves it — deliberately.
