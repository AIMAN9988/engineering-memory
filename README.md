# Engineering Memory

A `/remember` skill for coding agents. It captures **one engineering decision at a time**, with
the reasoning that produced it — not a summary of the conclusion.

Works with **Claude Code**, **Codex**, and **GitHub Copilot CLI**. The skill itself is a single
markdown file and a plain file write, so it runs anywhere. An optional PowerShell backend adds
atomic write-and-backup for people who want it.

## Why

Ask an agent to record a decision and you get a tidy summary. The conclusion was never the scarce
part — you'd have remembered that anyway. What disappears is the reasoning under pressure: the
options you turned down, the one fact that settled it, and the condition that would make you
change your mind.

So this skill asks for exactly those three, and refuses to write a note without them:

| Section | Why it exists |
|---|---|
| `## Rejected` | A conclusion alone can never tell a future reader *when it stopped applying*. A conclusion plus the alternatives it beat can — you re-check whether the reason for rejection still holds. |
| `## Deciding constraint` | The single fact that settled it. Usually one sentence, usually the thing everyone forgets. |
| `## Invalidated if` | A **checkable condition**, never a date. *"if grep stops surfacing the right note in the first three results"* can be evaluated against reality. *"review in 6 months"* cannot. |

The rest — a closed frontmatter list, a fixed section order, one decision per note — exists so the
notes stay greppable and machine-checkable years later.

## Design rules

- **Create, never edit.** A correction is a new note whose `supersedes` names the old id. Notes
  accumulate; they do not mutate.
- **Two scopes, split on portable vs proprietary.** `portable` is craft that generalizes across
  employers. `work` is employer-specific detail. If the scopes back up to different remotes, scope
  decides *where a note is published*, not just where it is filed.
- **Never write a credential**, in either scope. A memory base is long-lived, frequently synced,
  and often pushed to a remote — the worst possible place for a secret.
- **An unanswered grill produces a lower-tier note**, written to `inbox/` and never read by agents,
  rather than a confident note nobody verified.

## Install

### Claude Code

```
/plugin marketplace add AIMAN9988/engineering-memory
/plugin install engineering-memory
```

### Codex

Add this repository as a plugin source; the manifest is at `.codex-plugin/plugin.json`.

### GitHub Copilot CLI

Copy the skill into your skills directory:

```bash
# macOS / Linux
mkdir -p ~/.copilot/skills/remember
cp skills/remember/SKILL.md ~/.copilot/skills/remember/
```

```powershell
# Windows
New-Item -ItemType Directory -Force "$env:USERPROFILE\.copilot\skills\remember"
Copy-Item skills\remember\SKILL.md "$env:USERPROFILE\.copilot\skills\remember\"
```

### Any agent that reads `SKILL.md`

`skills/remember/SKILL.md` is self-contained. Point your agent at it.

## Use

```
/remember
```

The agent asks two or three questions, then writes one note:

```markdown
---
id: mem-2026-08-20-retrieval-is-grep
type: decision
scope: portable
validated_by: grilled-in-session
...
---

## Decision
Retrieval is grep over a flat directory. No index, no embeddings.

## Rejected
- **Vector index** — rejected because it adds a build step that can silently go stale,
  and the corpus is small enough that grep returns in under a second.

## Deciding constraint
The corpus is ~100 notes and grows by single digits per week.

## Invalidated if
grep stops surfacing the right note in the first three results.

## Evidence
Measured 2026-08-20: 104 notes, grep p95 under 200 ms.
```

## Optional: atomic write and backup

`powershell/` contains a PowerShell 7 backend that makes the write and its Git backup **one
action**, so a note cannot be written and then left unbacked up. It adds a structural check, a
credential scan, a scope lint, and a verified push.

It is genuinely optional — the skill works with a plain file write on any platform.

```powershell
pwsh -NoProfile -File powershell\tests\run-all.ps1
```

Zero dependencies: no Pester, no modules to install. See `powershell/README.md`.

> **Windows path length.** The test fixtures create deep temporary directories. Clone to a short
> path such as `C:\repos\` — at a deep clone path the fixtures can exceed the 260-character
> `MAX_PATH` limit and tests fail with confusing Git errors that are not code defects.

## Also in this repository

`docs/VERIFICATION.md` — eight rules about verifying work, each one paid for by a real failure
during this project. They are not specific to this skill. The shortest version:

- A denial must name the mechanism that produced it, and corroborate it.
- "Check your work" is not a control. Supplying a counter-example is.
- A green test suite is not evidence about your documents.

## Licence

MIT — see [LICENSE](LICENSE).

