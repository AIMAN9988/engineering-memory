# Verification discipline

Two rules, both learned the expensive way on this project. They are short because
they are meant to be re-read.

---

## 1. A denial must name the mechanism that produced it

**A probe asserting that something was blocked must also assert *which guard*
blocked it.** If it cannot name the mechanism, it reports `UNKNOWN` — never
"pass".

Where several layers could deny the same thing, construct the probe so exactly
one of them is in a position to. Otherwise a green result is only evidence that
*something* refused, which is not the claim being made.

### Two signals, because they fail differently

Naming the mechanism is necessary but not sufficient. There are two distinct
failure modes and each needs its own defence:

| Failure | Defence |
|---|---|
| **The wrong guard fired** — something else refused first | Name the mechanism |
| **The right guard fired for an unrelated reason** | Require corroboration |

A worked example from a parallel workstream: a network probe classifies
`POLICY_DENIED` only on a timeout **and** an nftables DROP-counter increase.
A timeout alone could be a dead listener; a counter alone could increment from
unrelated traffic. Neither signal is sufficient, and naming the mechanism does
not rescue either.

**Make the attribution a reusable helper the suite itself uses.** If doing it
correctly takes bespoke effort every time, the next person under time pressure
skips it — and skips it precisely when it matters most.

### Why this is worse than the failure it resembles

The familiar defect is a control that **passes for an unrelated reason**. This is
its inverse: a control that **blocks for an unrelated reason** — a false positive
wearing the costume of validation.

It is the more dangerous form, and the reason is behavioural rather than
technical: **nobody investigates a denial.** A green suite invites scrutiny in a
way a block never does. A green result from the wrong guard is indistinguishable
from success unless you read *which* error fired.

### The instance that produced this rule

2026-08-20, verifying the junction fix in `Resolve-MemoryVault`:

```
probe reported : BLOCKED
intended guard : OWNED_PATH_IS_REPARSE_POINT
actual guard   : GITDIR_INSIDE_PROTECTED_TREE   <- fired earlier, unrelated
```

The probe's fixture put the git dir inside the protected tree, so an earlier
guard refused before the one under test was ever reached. The fix under
verification was never exercised. Re-running with the git dir moved outside gave
a control that resolves and an attack blocked by the intended guard.

### State of this repo

All 36 `Assert-Throws` calls in `tests\` carry a specific `-MatchPattern` naming
the expected error, so the automated suite already satisfies this rule — a
different guard firing fails the test loudly. **The gap was in ad-hoc manual
probes, which had no such discipline.** Manual verification is held to the same
standard as the suite.

---

## 2. "Check your work" is not a control — supplying a counter-example is

Every correction that mattered on this project was caught by **re-deriving from a
different starting point**, never by re-reading.

- The invalid probe above was not fixed by looking harder at its output. It was
  fixed by isolating it so a different question could be asked.
- The vault backup was declared complete on the strength of "108/108 files
  SHA-256 verified" — a true statement, doing the work of a false one. It was
  answering a narrower question than the one being asked of it. Only measuring
  *divergence between the two sources* revealed that 2 notes existed on one side
  only, so no complete copy existed anywhere.
- Three separate coverage claims in this repo were wrong because a loose `grep`
  pattern was trusted over the exact thrown string. Twice the error ran in the
  optimistic direction. Verify coverage against the exact literal, never a
  substring guess.

A number that is correct can still be answering the wrong question. **That
failure is invisible precisely because the number is true** — nobody
re-examines a verified backup. Before treating a measurement as closure, ask
what question it actually answers, and whether that is the question at hand.

---

## 3. Where this bites: ad-hoc probes, not the suite

Two engineers audited their own verification errors on this project
independently and found the same distribution.

This repo: all 36 `Assert-Throws` in `tests\` name their guard, so the reviewed
suite was already correct. **Every verification error came from a one-off probe
run to confirm a fix** — including the wrong-guard probe above, and four
loose-`grep` coverage claims, two of them optimistic, one about the guard
preventing employer content reaching a personal GitHub account.

A parallel engineer audited their own record and found four errors, **all ad-hoc,
none in a reviewed test file** — including a security-boundary check that looked
for WSL mount type `drvfs` when WSL2 exposes drives as `9p` with `aname=drvfs`.
Its conclusion was right by luck; the method could not have detected the case it
was testing for. It had been recorded as "confirmed not assumed."

The pattern is the same in both: **the discipline was present where it was
reviewed and absent where the claim was made under time pressure.** A reviewed
suite is not evidence that the habit exists — only that it was enforced.

Hold ad-hoc verification to the standard of the suite, or don't treat its output
as a result.

---

## 4. An error is invisible to whoever made it

Not because they are careless, but because **they check using the same
assumptions that produced the error.** Re-derivation works because the second
party starts from a different premise, not because they look harder.

The practical corollary: **a subagent that pushes back with a stated reason is a
counter-example generator.** Overruling it discards the only thing in the system
not running on your assumptions. Three times in one session on this project a
subagent contradicted the controller and was right — twice about coverage the
controller had claimed existed, once about an instruction that would have broken
the feature it was meant to protect.

Beware measuring this by counting: errors found externally leave a message
trail, errors found internally may leave none, so a tally of "who caught what"
is sampled on the wrong population. The mechanism is the reason to trust the
rule — not the score.

---

## 5. Where two components validate the same artefact

The upstream gate must be **at least as strict as the strictest downstream
consumer**, or the difference must be logged where it is introduced.

Otherwise the asymmetry is invisible until something is stuck. Nothing is
broken, every component is individually correct, and the work is simply wedged
by construction — with the failure appearing at the consumer, far from the gate
that let it in.

Observed twice on 2026-08-20: a migration gate that ran scope and credential
lint but not admission, while the backup job required admission; and a skill
that declared its second write tier "gate: none" while the same backup job
validated that tier exactly as strictly as the first.

---

## 6. When a fact turns out wrong, hunt the rule you drew from it

A wrong fact gets corrected when someone trips over it. **A wrong
generalisation propagates into designs that never get traced back to it,
because nobody re-derives a rule they have already adopted.**

So when a specific inference is corrected, immediately check whether a general
rule was drawn from it *before* the error surfaced — and go fix the rule, not
just the fact.

### The worked example, from this repo

A verified finding — *a junction inside one scope targeting the other defeats a
path-string containment check* — produced an over-broad rule: **"reject reparse
points at or beneath an owned path."**

The finding was right. The rule was wrong, and unsatisfiable in production:
every file in an OneDrive Files On-Demand tree carries
`FILE_ATTRIBUTE_REPARSE_POINT`. The guard rejected all four scope/tier
resolutions of the real vault on first contact.

The code was fixed the same hour. **The rule had already propagated into two
design documents**, which still read "no junction, no symlink, no reparse
point" and "confirm no reparse point exists anywhere inside the vault" — both
literally unsatisfiable, and both phrased so that anyone implementing them
would rewrite the same bug. One of those documents contained the contradicting
measurement four hundred lines earlier.

Nothing surfaced that. It was found only by deliberately auditing the docs for
generalisations drawn from a corrected inference.

The correct rule tests the **link target**, never the attribute:

| | `ReparsePoint` attribute | `ResolveLinkTarget($true)` |
|---|---|---|
| OneDrive placeholder | true | **null** |
| Junction / symlink | true | **non-null** |

### The general form: predicate on the relation, not the object

A parallel engineer checked their own equivalent gate against this finding and
survived — structurally, not by luck — and its reason generalises further than
the table above:

> **"No reparse points here" is unsatisfiable in the presence of placeholders.
> "No reparse point *resolves into* the protected area" is satisfiable, and is
> the property actually wanted.**

The predicate on the **object** was wrong. The predicate on the **relation** is
right. Whenever a rule forbids a *kind of thing*, check whether what you
actually care about is a *relationship* that thing may or may not have. The
object-level rule is the one that turns out unsatisfiable against real data.

### The related error that produced it

Both this and its sibling — inferring **execution order from the word order of
a prose description** — are the same shape: *reasoning about a system's
internals from an artefact written for a different purpose*, then stating the
conclusion with enough confidence that it becomes a design record.

A summary lists concerns in a readable order. A specific attack demonstrates
one mechanism. Neither promises the generalisation you take from it. Read the
code, or run it.

---

## 7. A green suite is not evidence about documents

The unsatisfiable rule in §6 survived a fix because **the suite tests the code,
and the code was already right**. Nothing about a passing suite says anything
about the design records that describe it.

Design records are an **untested surface** consumed as authority — by future
readers and, increasingly, by agents. A wrong rule sitting in one is strictly
more dangerous than a wrong line of code, because the code has a test and the
document has a reader who assumes it was checked.

The detail worth keeping: in §6, the document contained the **contradicting
measurement four hundred lines earlier in the same file**. Internal consistency
is not something a careful author achieves by being careful. Long documents
need the same treatment as code — a check that can fail — or they need their
claims stated as testable discriminators rather than as conclusions.

## 8. We hold our tools to a lower standard than our systems

Both engineers on this project repeatedly applied the exact-literal rule to the
system under test and **not to the tooling used to test it**: five loose-`grep`
misses on one side (three of them matching the author's own *explanation* of an
error), and a `-SimpleMatch` search for the literal string `'a|b|c'` on the
other.

Audit tooling is ad-hoc by nature — which §3 already identifies as exactly
where this defect lives. A one-off `grep` written to check a claim is itself a
probe, and it earns no more trust than any other probe.

