# Comment discipline: a bounded experiment

Status: **running** from 2026-11-21 to 2027-01-02 (six weeks). This document is
the design, the baseline and the decision record. The decision section at the end
is filled in at the end; if you are reading this after 2027-01-02 and it is
still empty, the experiment is overdue, not ongoing.

## 1. Why this exists, and what it does not claim

The comment audit (`my-agent-setup/docs/experiments/comment-audit.md`, R13 of
`docs/specs/2026-11-19-prevent-recurrence.md`) classified a stratified sample of
30 comments in this repository: **7 of 30 were workaround justifications (23.3%,
weighted 23.1%)**. Twenty percent was the bar the spec set for a comment
experiment, and this repository cleared it — while `analytics-agent`, at 1 of 30,
did not, and no comment skill was written.

The audit also said the margin is narrow: with the two error-path units read
differently the same sample gives 6 of 30, and with both read differently 5 of 30
(16.7%, below the bar). So the honest input to this experiment is "around a fifth
of this repository's comments defend a shape", not "exactly 23.3%".

The spec's non-goals bind this experiment and are repeated in §8: no
`comment-sicko` persona, no blanket comment ban, no repo-wide suppression budget,
no confession lint. What is left is a narrow, enforceable rule.

**What this experiment does not claim.** The check below recognises a dodge by
the words it opens with. The audit's class is broader than that: a comment can
defend a shape without announcing it. Measured against the audit's own seven
units, the trigger fires on **one of seven** (§5.3). The experiment is therefore
a test of a *mechanism* on a *narrow, precisely-defined class*, with an
independent sampled gate at the end that is allowed to lose the experiment on
behalf of the class the trigger cannot see. A reader who wants "the 23.3% fell to
10%" will not find it here, and §9 says why that number cannot be produced
mechanically at all.

## 2. Hypothesis

Two numbers, both measured on 2027-01-02. The baseline is §5.

**H1 — the class halves and stops being silent.** The tree announces **at most
6** dodge comments (baseline 13), and the baseline file is **empty** (13 rows
today), so each of the original thirteen is either declared with an owner and a
date or rewritten to state the rule it was defending. Announced means "matches
the frozen trigger in its first sentence", §3.2.

The count, not the share, is the number that decides: the share also falls when
the tree merely grows, so it is reported beside the count (baseline 0.35%) and
never used as a win on its own.

The two halves of H1 are deliberately joined. "Announced ≤ 6" alone is reachable
by deleting a word from seven comments; "baseline empty" alone is reachable by
declaring all thirteen, which leaves the prose as it was. Requiring both means a
win has to do real work on every unit and still show the class shrinking.

**H2 — the gate agrees.** A fresh 30-unit draw from the whole tree, classified by
hand with the audit's four classes, has a workaround share of **at most 20%**, and
**no** workaround unit in it lacks an acceptable declaration. The 20% is the
spec's bar, not a copy of the audit's 23.3%: 30 units is a small sample (±8
points), so H2 is a *direction and compliance* gate, not a precise rate. Failing
H2 is a loss even if H1 passes.

The experiment wins only if both hold. It loses if either is missed, and §7 says
what happens then.

## 3. Intervention

### 3.1 The declaration

A comment that announces a dodge must carry one line inside the same comment
unit:

```ts
// WORKAROUND(owner: P5-04, expires: 2027-01-15) The parser refuses a stored
// list, so validate before writing: a refused document fails the next boot.
```

* `owner` — a task id (`P5-04`, the form `AGENTS.md` asks commit messages to
  use), a handle (`@name`) or an issue (`#123`). `TBD`, `TODO`, `nobody` and the
  like are rejected: an owner is a person or a tracked task, not a mood.
* `expires` — `YYYY-MM-DD`, in the future, and at most **365 days** out. A dodge
  that claims a decade is a decision to keep the shape, and a decision belongs in
  `docs/PLAN.md`, not in a comment. An expiry is not a renewal alarm for its own
  sake: on the date, the comment fails the gate, so the next change to touch the
  file must either fix the shape or make a new dated decision.
* **at least 8 words of prose** beside the trailer, naming the defect the shape
  avoids. The check can count words, not judge whether they name a real defect;
  that is the reviewer's and H2's job, and the document says so rather than
  pretending the check reads.

The syntax is identical in `//`, `/* … */` and `#` comments, so the shell
scripts are in scope with the TypeScript.

### 3.2 The trigger

The list is fixed for the experiment's duration. Every number in the baseline is
a ratio over this exact pattern, so widening it mid-flight would restate the
baseline and the win condition; extending it is a new experiment.

```
workaround · work-around · hack · hacky · kludge · band-aid · FIXME · XXX
for now · temporarily · backstop · defensive only · in case · until then
```

Two rules keep it honest, both taken from the audit:

* **The trigger must sit in the unit's first sentence.** The audit classified a
  unit by its *primary assertion*, not by content share — which is how it could
  call a 26-line module header an invariant while one of its paragraphs defended
  a redundancy (`PU-088ae9e6`). A header that mentions a backstop in passing is a
  contract; a comment that opens with one is defending a shape. Without this
  rule, the trigger picks up six more units in the audited tree: four long
  headers that state a contract, one rule statement that mentions the redundancy
  it avoids, and one tolerant parser described as "defensive".
* **Narrow readings of ambiguous words.** `defensive` alone matches "parse a
  cache file defensively", which describes a tolerant parser; only "defensive
  only" / "only a defensive" is a defence of a shape. Bare `temporary` matches "a
  temporary directory"; `temporarily` is the dodge form. `in case` and
  `until then` are kept because both are claims that will stop being true, which
  is exactly what an expiry encodes.

### 3.3 Enforcement level

The ladder is architecture > type > lint > test > prose. A workaround comment is
locally recognisable text, and this repository guards its invariants with
`node --test` (`test/vendor.test.ts`, `test/ci.test.ts`, `test/termux-scripts.test.ts`),
so the check is a **test that reads source**, not advice:

* `scripts/comment-scan.ts` — the lexer, a port of the audit's scanner (§10).
* `scripts/comment-policy.ts` — the declaration rule, the ratchet, the draw.
* `scripts/comment-discipline.ts` — the CLI: `npm run check:comments`.
* `test/comment-discipline.test.ts` — fixtures, the ratchet's semantics, and the
  repository's own tree.

No dependency was added: `node:test`, `node:crypto` and `node:fs` only. No
ESLint, because the class is comment text and this scanner needs no language
service.

The gate runs in three places, deliberately:

| Where | Command | Why there |
|---|---|---|
| Local, in the suite | `npm test` | the test file fails with the file and the reason |
| Local, named | `npm run check:comments` | one line, exit 1, the full report |
| CI | `.github/workflows/ci.yml`, before the suite | the step names the offending comments instead of one red test title, and `test/ci.test.ts` fails if the step disappears |

## 4. Metric

One command, whole tracked tree, no sample:

```bash
npm run check:comments            # human report, exit 1 when the gate fails
npm run check:comments -- --json  # the same numbers
```

It prints, over `git ls-files` filtered to `.ts .js .mjs .sh .css` (excluding
`node_modules/`, `web/vendor/`, `.worktrees/`, `.pi/git/` — the audit's own
exclusions):

* **announce** — comment units whose first sentence matches the trigger, and its
  share of all comment units. This is the headline number H1 uses.
* **declared and acceptable** / **broken declarations** — trailers that hold, and
  ones that do not (bad owner, expired, too far out, too little prose).
* **baselined** — announced, undeclared, and covered by a baseline row. H1's
  second half is this number reaching zero.
* **violations** — announced, undeclared, not baselined: the gate fails.
* **stale rows** — baseline rows whose comment no longer matches: the gate fails
  until they are pruned (§6).

Units, not lines, are counted, with the audit's definition (§10.1): a run of
full-line comments is one unit, a block comment is one unit, a trailing comment
is its own unit.

## 5. Baseline

### 5.1 The numbers

Recorded 2026-11-21 at the commit that adds this document and the check:

| | value |
|---|---:|
| in-scope files | 220 |
| comment units | 3,683 |
| announced dodges | **13** |
| announced share | **0.35%** |
| declared and acceptable | 0 |
| broken declarations | 0 |
| baselined (undeclared) | **13** |
| violations | 0 |

The audit's numbers are reproduced exactly by the same scanner at the audited
revision `c6888b4`: **216 files, 3,616 comment units** (§10.2). This change adds
67 comment units of its own — four files and one comment in `test/ci.test.ts` —
and none of them announces a dodge.

```bash
git worktree add --detach /tmp/comment-baseline c6888b4   # the audited revision
node scripts/comment-discipline.ts --root /tmp/comment-baseline \
  --baseline "$PWD/scripts/comment-discipline-baseline.json"
# 216 files, 3,616 comment units · announced 13 (0.36%) · baselined 13 · exit 0
```

Passing this branch's baseline at the older revision also shows why rows are
keyed to the comment's text and not to a line: the same thirteen match, three
days of other commits later.

### 5.2 The thirteen rows

All thirteen were read. Eleven defend a deliberate redundant parse (a "backstop")
by the boot hazard it avoids — the same shape the audit sampled at
`walks.ts:157` and called WJ. One defends a placeholder teardown by the shutdown
bug it avoids. One records a phase constraint (`P1-06 mints the token; until
then …`), which is the boundary case the experiment accepts as a dodge-shaped
note: it is a claim that stops being true, which is what an expiry is for.

| unit | first line |
|---|---|
| `src/launcher/main.ts:33` | P1-06 mints the token; until then the launcher can only announce one it is given. |
| `src/server/app.ts:264` | SSE connections arrive with P1-09; until then nothing holds a socket, |
| `src/server/domain/approvals.ts:273` | Backstop: a record the parser refuses would fail the next boot, so the |
| `src/server/domain/calendar.ts:286` | Backstop, as `logFeed` does: a record the parser refuses would fail the |
| `src/server/domain/feeding.ts:303` | Backstop, not the primary check: a document the parser refuses fails |
| `src/server/domain/feeding.ts:350` | Same backstop as the event list: a list the parser refuses rolls the |
| `src/server/domain/feeding.ts:452` | The same backstop as every list write: an archive boot cannot read |
| `src/server/domain/growth.ts:163` | Backstop, as `logFeed` does: a document the parser refuses would fail |
| `src/server/domain/showers.ts:143` | Backstop, as `logFeed` does: a document the parser refuses would fail |
| `src/server/domain/training.ts:238` | Backstop: a document the parser refuses fails the next boot. |
| `src/server/domain/walks.ts:157` | Backstop, not the primary check: a document the parser refuses fails |
| `src/server/reminders/appointment-reminder.ts:144` | Backstop for a document edited outside the service (a hand-edited restore |
| `src/server/reminders/schedule.ts:153` | Backstop, as `logFeed` does for its event list: a committed document the |

The pattern in the table is the experiment's real subject: one decision ("validate
the list again before storing it") is restated at eleven sites, each time by
naming the hazard instead of the rule. H1 asks for all thirteen to be resolved,
and for at most six to keep announcing — which the table shows is reachable by
stating the rule at seven of the eleven.

### 5.3 How this compares with the audit's 7 of 30

They measure different things, and the difference is the experiment's main
limitation:

| | audit | this baseline |
|---|---|---|
| population | 30-unit stratified draw | all 3,683 units |
| method | read with ±4 lines of source, classified into four classes | first-sentence match against 13 fixed phrases |
| workarounds | 7 (23.3%, weighted 23.1%) | 13 (0.35%) |
| what it answers | how much of the prose defends a shape | how many comments *announce* that they do |

The 60× gap is not a disagreement about the code; it is the trigger's reach. Run
the trigger against the audit's seven WJ units and it fires on **one**
(`walks.ts:157`, which opens with "Backstop"). The other six name no defect
vocabulary at all: "a macrotask, not a microtask", "not fatal", "does not wait
out", "not retry blindly", "may still have committed", "how copy and headline
drift apart". Six ways of writing one class, and a phrase list cannot cover the
seventh author's wording.

That is why H2 exists: the lexicon is the thing the gate can enforce, and the
sample is the thing that can catch what the lexicon misses. Neither is allowed to
decide alone.

## 6. The ratchet

`scripts/comment-discipline-baseline.json` holds one row per undeclared announced
dodge: `{file, line, textSha}`. A row matches on **file + text hash**, so a
comment that moves within its file keeps its row and a comment that is edited
loses it.

The rules that make it a ratchet rather than an allowance:

1. **Adding a row is not a repair.** `--init-baseline` refuses to overwrite an
   existing file; growing the baseline means deleting it and recording a new one,
   which is a reviewable act in a diff.
2. **Fixing a row requires removing it.** A row whose comment no longer matches —
   because it was declared, rephrased or deleted — is reported as **stale** and
   fails the gate. `npm run check:comments -- --prune` is the only write, and it
   only removes: `pruneBaseline` drops non-matching rows and refreshes line
   numbers, never appends.
3. **A declaration can never be baselined.** Only undeclared units are recorded,
   so an expiry cannot be grandfathered: when a declared comment expires it fails
   as a broken declaration, whatever the baseline says. This is the rule that
   makes the experiment's "no dodge survives without an owner and an expiry" true
   of the declared ones rather than a slogan.
4. **The whole tree is in scope, every run.** There is no path allowlist and no
   "new files only" window: the check scans what `git ls-files` returns, and the
   scanner's own source is in that list like everything else.

The path from 13 to 0 is ordinary work: rewrite a "Backstop, not the primary
check" into the rule it is defending ("validate the parsed list before storing:
a refused document fails the next boot"), or declare it with an owner and a date.
Either way the row goes stale in the same change and `--prune` records the
shrink.

## 7. Duration, win and loss

* **Start** 2026-11-21 (this commit), **decision** 2027-01-02, six weeks.
* **Measurement** — `npm run check:comments -- --json` for H1;
  `npm run check:comments -- --draw 30 --seed comment-discipline-v2` printed with
  four lines of context and classified by hand into I / E / WJ / N for H2, then
  the labels file joined with `--labels` so the share is computed, not asserted.
* **Win** — both: announced ≤ 6 with an empty baseline, and H2 at most 20% WJ
  with zero undeclared WJ in the sample.
* **Loss** — any one missed. Within two weeks of the decision date (by
  2027-01-16) the experiment is either **removed** — the check, its CI step, its
  test and the `AGENTS.md` line in one commit, with this document's decision
  section recording the numbers that lost it — or **re-scoped** in writing: a new
  hypothesis, a fresh baseline, a new end date, and a first paragraph explaining
  what the failed reading taught. What is forbidden is the third option: leaving
  the check in place because it is green, and letting the document imply a rule
  the numbers no longer support.

A green check at every commit is not evidence of a win. The check can be
satisfied by writing a trailer; only H1 and H2 say whether the prose got better.

## 8. What it is not

* **Not a blanket ban.** Ordinary comments — invariants, contracts, narration —
  are not inspected at all. The checker reads a unit only to ask whether it opens
  with one of thirteen phrases.
* **Not a persona, not `comment-sicko`.** There is no voice to adopt, no "explain
  why not what" slogan, and no review script.
* **Not a suppression budget.** There is no cap on declarations, and nothing is
  "used up" by declaring: a workaround comment that names the defect, an owner
  and a future expiry is allowed and passes. A year is the ceiling, and the
  ceiling exists because an unbounded expiry is a suppression with better
  manners.
* **Not a confession lint.** Nothing asks a comment to confess; the trailer
  records a decision (who owns it, when it is revisited), not remorse.
* **Not a mass rewrite.** This change rewrites no comment. Thirteen existing ones
  are baselined and become the experiment's starting count; the shrink is the
  experiment, and it is not done for anyone by this document.

## 9. What would make this wrong

1. **The trigger is too narrow to matter (already known, quantified).** It reaches
   one of the audit's seven. If H2 passes while H1 fails, the trigger is chasing
   prose style rather than the class; that is a loss and the re-scope should
   either widen the lexicon (new baseline) or drop the mechanism.
2. **The trigger is gamed by rewording.** Removing "Backstop" from a comment
   satisfies part of H1 without improving the sentence. The check cannot stop
   that, and neither can a smarter regex; H2 is the only guard, which is why a
   failed gate loses the experiment even with H1 met.
3. **The gate rides on one rater.** H2 is my own classification of 30 units, with
   no second labeller — the audit's own weakest point. A 30-unit draw with two
   units in dispute swings 6.7 points. The bar is stated at 20%, not 15%, so that
   the gate can only lose on a clear reading.
4. **Time passes and nothing expires.** Every declared unit will carry a date
   inside a year, and none of the thirteen expires during the window. If H1
   stalls, the answer may be that the mechanism has no teeth inside six weeks —
   which is itself the finding, and an argument for a shorter horizon, not for
   keeping the check.

**Why the rate cannot be measured mechanically.** A reviewer asked for "the share
of comments that justify a workaround, over the whole tree". That share is a
judgement: the audit needed the code shape and the hazard named, read with source
context. A regex that tried to approximate it either fires on every comment that
says "must not" (hundreds of invariants) or on the few that happen to name their
defect with one of thirteen words (this experiment). The first is not a check but
noise; the second is what is here. The alternative — reading all 3,683 units —
was done for 30, and the audit's own report says 4,518 of 4,578 units in both
projects were never read.

## 10. Reproducing, and what changed from the audit

### 10.1 The unit and the exclusions

A **unit** is the audit's: one maximal run of same-marker full-line comments, one
block comment, or one trailing comment on a code line. Trailing comments never
merge, because two annotations on two statements are two claims. Excluded:
`node_modules/`, `web/vendor/`, `.worktrees/`, `.pi/git/`; scope comes from
`git ls-files` only, so an untracked or ignored file cannot leak in.

**What changed in the port** (`scripts/comment-scan.ts`):

* Python and SQL scanners are dropped. This repository has no `.py` or `.sql` in
  `git ls-files`; the audit needed them for `analytics-agent`.
* The scanners expose `codeText` only; token offsets stay private.
* Nothing samples, classifies or decides in the scanner: policy lives in
  `comment-policy.ts`, so the rule can be read and tested without a shell.

### 10.2 Validation inherited, and one check of its own

The audit validated its lexer two ways: Python against CPython's tokenizer and
`ast` (exact on 79 files, zero discrepancies), and every surviving `//` and `/*`
in comment-blanked TypeScript/JavaScript reconciled against strings, template
literals and regex literals — which is how it found that comments inside `${…}`
were being swallowed. Porting the same algorithm inherits that work, and this
change re-derives its inventory: **216 files and 3,616 comment units at
`c6888b4`**, the audit's exact numbers. `test/comment-discipline.test.ts` pins
the per-language split (26 CSS units, 67 shell units) so a scanner regression
fails a test rather than quietly changing the baseline's denominator.

```bash
npm run check:comments                                  # the gate
npm run check:comments -- --json                        # H1's numbers
npm run check:comments -- --draw 30 --seed comment-discipline-v2
npm run check:comments -- --labels docs/experiments/comment-discipline-labels.json
                                                        # H2, at the decision: the
                                                        # labels file is written then (§7)
```

### 10.3 Proving the check both ways

```bash
mkdir -p /tmp/bad /tmp/good

# bad: an announced dodge with no declaration — a new one, so not baselined
printf '// Backstop: the parser refuses it, so validate here.\nconst a = 1;\n' > /tmp/bad/a.ts
npm run check:comments -- --root /tmp/bad ; echo $?
# ... new undeclared dodges (1) ... check: FAIL        -> 1

# good: the same shape, declared, owned and dated
printf '// WORKAROUND(owner: P5-04, expires: 2027-01-15) The parser refuses a stored\n// list, so validate before writing: a refused document fails the next boot.\nconst a = 1;\n' > /tmp/good/a.ts
npm run check:comments -- --root /tmp/good ; echo $?
# ... declared and acceptable 1 ... check: pass        -> 0
```

`test/comment-discipline.test.ts` runs the same two cases as subprocesses against
`process.execPath`, plus the ratchet's three failure modes (a new row, a stale
row, an expired declaration) and the repository's own gate — so the proof is not
a screenshot in a document.

## 11. Decision

| date | reading | result |
|---|---|---|
| 2026-11-21 | baseline recorded: 13 announced / 3,683 units (0.35%), 0 declared, 13 baselined | experiment starts |
| 2027-01-02 | *to be filled in* | *pending* |
