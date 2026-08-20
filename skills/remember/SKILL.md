---
name: remember
description: Capture a decision as a durable memory note. Fires a 2-3 question mini-grill, then writes one note to the memory base. Use when the user invokes /remember, or asks to record, capture or remember a decision.
---

Write **one decision** into the memory base, after a short grill that fills in what the session
did not already produce.

You are not summarizing. Summarization keeps the conclusion — which was never the scarce part —
and deletes the reasoning under pressure, which was. A note whose `## Decision` reads like a tidy
executive summary has already failed.

## The mini-grill

Ask **2–3 questions, target 60 seconds**. Choose them to fill whichever body sections the session
has *not* already produced. In practice that is almost always these three, because sessions
produce conclusions naturally and produce these almost never:

- **Rejected** — what was turned down, and why each was turned down
- **Deciding constraint** — the single fact that settled it
- **Invalidated if** — the checkable condition under which this stops being true

**Do not ask what you already know.** If the session already established the rejected options,
skip that question and spend the budget elsewhere.

For `## Decision` and `## Deciding constraint`, record **the user's own words**, not a paraphrase.

## Scope — ask, never guess

Two scopes, split on **portable vs proprietary** — not personal vs company:

| Scope | Contains |
|---|---|
| `portable` | craft that generalizes across employers: how you reason, design patterns, trade-offs, why you abandoned an approach |
| `work` | employer-specific detail: repo internals, systems, datasets, customers, colleagues |

If the two scopes are backed up to **different remotes**, scope is not a filing preference — it
decides where a note is published. Treat it that way even if they are not, because one day they
might be.

**Hard floor:** a note bound for `portable` that names a project root, UNC path, corporate
hostname, internal system, dataset, customer or colleague is **`work`**. When the floor is
ambiguous, **ask**. Never guess.

When the lesson is portable but the evidence is not, there are two honest options:

- put the note in `work`, or
- keep it in `portable` and cite the evidence **without** the identifier — "a freight report in a
  three-project family" carries the lesson; the absolute path carries the employer.

Never launder an identifier to slip a note past the rule, and never silently reword a user's note
to make it pass. Report the problem and let the user choose.

**Never write a credential.** No private-key blocks, tokens, cloud access keys,
`Authorization: Bearer` headers, or `password=` / `api_key=` assignments — in **either** scope,
including inside `## Evidence`. A memory base is long-lived, frequently synced, and often backed
up to a remote. It is the worst possible place for a secret.

Genuinely private material — compensation, career intent, opinions of colleagues — goes in
**no scope, under any name**. It is protected by absence, not by a folder.

## Write tiers

| Tier | Trigger | Grill gate | Destination | Agents read it |
|---|---|---|---|---|
| **A** | `/remember`, user-invoked | mini-grill **answered by the user** | `memories/` | yes |
| **B** | end-of-session sweep | none | `inbox/` | **never** |

An **unanswered grill produces a Tier B write, not a Tier A one.** If the user does not answer,
write to `inbox/` and say so.

**Tier B is ungated on grill quality, never on structure.** Both tiers must satisfy every rule in
"The note" below. A note that cannot be made structurally valid should not be written into the
memory base at all — report it and keep the content in the session. A malformed note is worse than
a missing one: it is found later, trusted, and cannot be repaired from memory.

**Never move a file from `inbox/` to `memories/`.** Promotion is a human action.

**Never edit an existing file in `memories/`.** Create only. A correction is a *new* note whose
`supersedes` field names the old `id`. Append-only for you; the human may edit freely.

## The note

Filename: `<type>--<slug>.md` — e.g. `decision--retrieval-is-grep.md`. One decision per note.
The filename prefix and the `type` field **must agree**. Soft cap 150 lines: a note that cannot be
read in one pass cannot be used in one pass.

Frontmatter is a **closed list**. Do not add fields. Do not remove fields.
Every field below is required — an unknown key or a missing key is a hard rejection.
```yaml
---
id:             mem-YYYY-MM-DD-slug          # stable key. never reused, never renamed
type:           decision | observation | pattern | episode
title:
scope:          portable | work
status:         active | superseded
created:        YYYY-MM-DD
source_session:                              # the session that produced it
validated_by:   grilled-in-session | tested | shipped | observed-repeatedly | asserted
confidence:     high | medium | low
supersedes:     []                           # ids this note replaces
tags:           []                           # operational only, never subject matter
---
```

`tags` are operational (`agent-memory`, `retrieval`). Subject matter goes in the body as
`[[wikilinks]]`.

Body — **five sections, in this order, none omitted, none reordered**:

```markdown
## Decision
<what was chosen, in the user's own words>

## Rejected
- **<option>** — rejected because <reason>

## Deciding constraint
<the single fact that settled it>

## Invalidated if
<a checkable condition>

## Evidence
<links, commit SHAs, file paths, session ids. Summarize and link; never paste logs>
```

### Two rules that carry the weight

**`Rejected` is not optional and is not padding.** A conclusion alone can never tell a future
reader when it stopped applying. A conclusion plus the alternatives it beat can, because they can
ask whether the reason for rejection still holds. A one-line `Rejected` means the grill was
rubber-stamped.

**`Invalidated if` is a checkable condition, never a date.**

- GOOD — *"if grep stops surfacing the right note in the first three results"*
- GOOD — *"if a second machine or a non-CLI agent needs read access"*
- BAD — *"review in 6 months"*

A date tells a future reader nothing they can test. A condition is evaluated against reality at
the moment of use. This one field replaces any `review_after` / `retention_class` apparatus, and
costs nothing to maintain.

If there is no evidence, say so plainly and set `validated_by: asserted`. An honest `asserted` is
far more useful than a false `tested`.

## Where to write it

Write to the memory base configured for this project. If none is configured, ask the user once
and remember the answer for the session. A conventional layout:

```
<memory-base>/
  portable/
    memories/
    inbox/
  work/
    memories/
    inbox/
```

**Create the file. Never overwrite one.** If the target filename already exists, the note is a
*new* note — add a short distinguishing suffix to the slug rather than replacing what is there.
This is the rule the whole design rests on: notes accumulate, they do not mutate.

### Optional: atomic write and backup

A PowerShell backend in `powershell/` of this repository performs the write, the structural check,
a credential scan, a scope lint, and a Git commit-and-push as **one action**, so a note cannot be
written and then left unbacked. If it is installed, prefer it — see `powershell/README.md`.

It is entirely optional. Everything above works with a plain file write on any platform.

## Finish

Report the path. Do not open an editor, do not index anything, do not perform any other follow-up
action.
