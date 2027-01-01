# Next Issue — CI Monitor & Review Protocol

Companion to `ship-issue/SKILL.md`, loaded for the **Option 1 (Branch + PR)**
post-creation steps, which run after the PR is created and the auto-merge fast
path is NOT taken. Two activities run **concurrently** on every push (#1603),
split across two files in #973 when this one passed its prose budget:

1. **CI monitoring + failure triage** — **`ci-monitor-protocol.md`**. Load both
   files when the PR opens; its § *Run CI and the review together* says how the
   two interleave.
1. **The multi-cycle PR review loop**, finding classification, and filing
   deferred findings — this file, below.

Environment variables (`REVIEW_MAX_CYCLES`, `REVIEW_MAX_ATTEMPTS`, and the
`LIBRARIAN_CI_*` set the monitor phase reads) are defined in `ship-protocol.md`
§ Environment Variables.

## Monitor CI and remediate failures

In **`ci-monitor-protocol.md`** (#973): the wait loop and its timeout ladder,
infra-flake retries, the `ci-fixer` dispatch, and the rules for running all of
it beside the review loop below.

## Multi-cycle PR review loop

Re-review the PR after fixes land, because resolving one finding (or a CI fix)
can silently introduce another. Each cycle re-runs the adversarial review
harness **and** folds in open PR review comments, then resolves-or-defers
everything. This loop **always runs before any merge** — it is the "review is
clean" half of the merge invariant, and there is no path that skips it.

Run the loop with `cycle = 1`, `cap = REVIEW_MAX_CYCLES` (default 5), `attempt =
1`, and `attempt_cap = REVIEW_MAX_ATTEMPTS` (default `2 × cap`). `cycle` counts
cycles that produced a review; `attempt` counts every trip including crashed ones
— see step (f) (#616):

**Register each harness re-run as background work** (#890) — `golem-work.sh
register workflow`, `finish` when the cycle returns. Every cycle re-runs the
`Workflow` harness and ends its turn while the fan-out is still running, so an
unregistered loop reads as an idle golem for its whole duration. Protocol:
`golem/background-work.md`.

a. **Gather the changed scope** (now includes any CI fixes). Start this once the push lands
and the CI wait is in the background; **do not wait for CI** (#1603). `{base}` is the PR's
target (`base-branch.md`, `--pr`); a name holding a `'` is reported, never used:

```bash
# Per-run scratch dir (#1094). Read `dir=`/`run=` as {dir}/{run}, never `$(...)`
# (#815). Run exactly ONE — `init` empties the dir (dropping the pre-PR loop's
# and any earlier run's cycle JSON), so on a later attempt it would delete this
# loop's --prev-result history. Route (#550) -> `reviewRoute` in step (c).
<skill-base-dir>/../../scripts/review-scratch.sh init --issue {N}   # attempt 1 only
<skill-base-dir>/../../scripts/review-scratch.sh path --issue {N}   # every later attempt
git diff --name-only 'origin/{base}...HEAD' > "{dir}/files.txt"
git diff 'origin/{base}...HEAD' > "{dir}/diff.txt"
git rev-parse HEAD > "{dir}/attempt{attempt}.head"   # the head this cycle reviews; step (g) reads it
<skill-base-dir>/../../scripts/review-route.sh check \
  --files "{dir}/files.txt" \
  --diff-lines {diff.txt line count} --prescan-categories "<HIGH categories>"
```

**Re-review narrowing (#492) — but only when the previous cycle said to (#656).**
Narrowing re-reviews only what changed instead of re-scanning the whole PR every
cycle (worst case 5× the full review at `REVIEW_MAX_CYCLES=5`). It is **not**
applied on every cycle after the first: **narrow iff the previous cycle's
`next_scope` was `narrow`.** On cycle 1, and whenever the predecessor returned
`next_scope=full`, **omit all three delta args** and review the full diff.

> **Why this is conditional.** Narrowing and `C3-narrow-zero` (#568) compose
> badly: a narrowed cycle is narrow *by construction*, so a zero-finding result
> is under the surface ratio and `C3` withholds termination — the cycle is
> **structurally incapable of ending the loop** whatever it finds. Measured on
> PR #655: cycle 2, narrowed to 244 lines against cycle 1's 1855, cost 45k output
> tokens and could not have returned `stop`. The same shape already terminated a
> loop on a meaningless zero at the cap boundary (#635, PR #634 cycle 5:
> `C1-cap capped_over=C3-narrow-zero`). `next_scope` resolves it: a cycle with
> **blocking** findings advises `narrow` (a fix must be re-checked, so another
> cycle is coming regardless and the saving is free), while a **clean or
> deferrable-only** cycle advises `full` (the next cycle is a candidate
> terminator and must be able to converge). Do **not** re-derive that rule here —
> read `next_scope` from step (f), the same helper that owns the stop decision.

**`--delta-lines` must move WITH the scope** — they are two halves of one
statement about the surface. On a `full` cycle the surface is the whole diff, so
`--delta-lines` is the full diff's line count; passing a fix-delta count there
while reviewing the full diff re-creates the very C3 misfire this fixes, one
input earlier. See step (f), which pairs the two.

When the previous cycle advised `narrow`, compute the **fix-commit delta since
the last cycle**. Capture the HEAD SHA the harness actually reviewed this cycle
**at step (c) time, before step (e) commits any fixes**
(`git rev-parse HEAD` → `lastReviewedSha`); on the next cycle the delta is
everything committed since it — the review-fix and any CI-fix commits
from steps (e) / the CI-monitor loop:

```bash
git diff --name-only "$lastReviewedSha"...HEAD   # -> deltaFiles
git diff "$lastReviewedSha"...HEAD               # -> deltaDiff
```

Also derive `priorBlockingDimensions` — the distinct `dimension` (equivalently
`category`) values of the previous cycle's `blocking[]` findings — so a dimension
that blocked last cycle is always re-run to confirm the fix. On **cycle 1** there
is no prior SHA and no prior blocking set: omit all three delta args (full
review). Omit them equally whenever the previous cycle returned
`next_scope=full` — that is the same full-review path, reached by a different
route, and it needs no special handling beyond not passing the delta args.

b. **Gather open PR review comments** and normalize unresolved review-thread
comments + issue-style PR comments into a `prComments` array of
`{ id, author, path?, line?, body, url? }`:

```bash
gh pr view {pr_number} --json reviews,comments
```

**Comment `id` contract.** `gh pr view` emits `id` fields as **numbers**; the
harness compares comment ids as **strings** on both sides (`String(a) ===
String(b)`), so pass ids through verbatim — no caller-side stringify is needed.
The harness will not silently drop a comment whose id type differs from its
triaged disposition: an unresolved comment always keeps `clean` false regardless
of numeric-vs-string origin (#261).

c. **Stage the harness**, then **Invoke the `Workflow` tool** on the `path=` it
prints — **already opted in** (`ship-protocol.md` § *Workflow authority*, #637).
Staging is required because the `Workflow` tool refuses a `scriptPath` outside
the session cwd, which the installed plugin root always is (#973):

```bash
<skill-base-dir>/../../scripts/harness-stage.sh stage ship-issue
# -> path=…  source=…  staged=true|false
```

Run it bare and read `path=`; never `eval "$(…)"` (#815). Pass that path as
`scriptPath`, with:

<!-- contract: args-keys-pr-cycle -->

```text
args: {
  phase: "pr-cycle",
  cycle: <cycle>,
  maxCycles: <cap>,
  files: [<changed files, FULL PR scope>],
  diff: "<diff text, FULL PR scope>",
  baseRef: "origin/{base}",   // OMIT if the name holds anything but letters, digits and . _ / - + @ # = , %
  prComments: [<normalized comments>],
  issue: { number: {N}, title: "{title}" }, run: "{run}",  // run: the scratch helper's run= line (#1157); a batch adds issue.body and issue.batch (next-issue/batch-scope.md)
  // Token ceiling (#553) — OPT-IN, off by default. Omit unless
  // REVIEW_TOKEN_CEILING is set; size it from observed token_report data,
  // since a too-low ceiling truncates every cycle and dead-ends the PR:
  tokenCeiling: <REVIEW_TOKEN_CEILING if set; OMIT otherwise (default)>,
  // Pre-scan candidates (#556) — reviewers confirm-or-dismiss instead of
  // re-deriving them. Re-run pre-review-gates.sh on the current scope (which also
  // scopes its security rows (#708) to what this cycle reads), passing the
  // `git diff --numstat` sidecar as its 2nd arg so sizing rows stay growth-graded
  // (#695). It exits NON-ZERO if the security scan could not run — "not scanned",
  // never "nothing found"; do not read it as clean:
  preScan: [<pre-review-gates.sh TSV rows + lint-gate rows>],
  // Conventions digest (#557) — distilled ONCE by the caller so reviewers
  // don't each re-read CLAUDE.md / AGENTS.md / .claude/memory:
  conventionsDigest: "<distilled project-convention rules>",
  reviewRoute: "<route from review-route.sh; OMIT if unavailable>",
  // Narrowing (#492) — omit ALL THREE unless the previous cycle advised next_scope=narrow (#656):
  deltaFiles: [<changed files since lastReviewedSha>],
  deltaDiff: "<diff since lastReviewedSha>",
  priorBlockingDimensions: [<dimension names that blocked last cycle>]
}
```

<!-- contract: end-args-keys-pr-cycle -->

`diff`/`files` stay the **FULL PR scope** (byte-faithful, from step a, per #267),
load-bearing on narrowed cycles too; `files` sizes the result summary.
Omitting `diff` costs extra tool calls. **No key has a path/file variant — pass
everything INLINE (#722):** `diffPath`/`argsPath` are the observed inventions;
the sandbox cannot read a path.

`deltaFiles`/`deltaDiff`/`priorBlockingDimensions` (#492) carry the **fix-commit
delta** from step a, present **iff the previous cycle advised
`next_scope=narrow`** — not merely because `cycle > 1`, the pre-#656 trigger: a
cycle 3 whose predecessor returned `next_scope=full` omits them. When present the
harness narrows the delta-local dimensions (security, correctness, tests,
conventions), running each only if it blocked last cycle or the delta touches a
file type it reviews. The conditional specialists (database, devops) follow the
same include rule with their own "touches" signal — `manifest.needs.*` — **plus**
the prior-blocking carry-over, so `priorBlockingDimensions` closes the AC#3 gap
for specialists too. **Which diff a re-run reads depends on why it was included:**
a dimension
pulled in because the delta *touches* its types reads only the fix delta (the
saving); a dimension pulled in via the *prior-blocking* carry-over reads the
**full** diff, because the finding it must re-confirm may live outside the fix
delta — handing it only the delta would blind it and let a still-unresolved
finding silently vanish. A dimension that is both touched and prior-blocking
reads the full diff (re-confirmation wins). `scope-drift` always reads the full
`diff` — its AC-completeness check is a whole-change lens. Omitting the delta
args (or on cycle 1) yields the pre-#492 full review — additive, default-off.
A dimension dropped for lack of a touch — or by a `cheap` `reviewRoute` (#550) —
is **not** a partial cycle: neither narrowing nor routing sets
`budget_exhausted` / `dimensions_skipped`, so both can still return `clean`.

It returns `{ blocking[], deferrable[], comments_addressed[], summary,
budget_exhausted, dimensions_skipped[], no_review_signal, clean }`.
`no_review_signal` is true when **no dimension reported although the cycle owed
a review** — the manifest step failed before the fan-out; every dispatched
dimension failed; or the budget floor skipped every candidate *before* dispatch,
leaving nothing to run. Either way the cycle produced no review signal and must
not be charged against `cap`, see step (f) (#616). The "owed a review" half
matters: a narrowed cycle whose delta touches no dimension's types legitimately
selects nothing and is **complete**, not no-signal — it is indistinguishable
from the budget-wipeout case by dimension count alone, and only the presence of
a budget-floor skip separates them. It can also be true on a cycle that
**returned findings**: comment triage survives a budget level that already
starved the dimension fan-out, so a PR-comment finding can arrive from a cycle
in which nothing read the diff. Do not treat a non-empty `blocking`/`deferrable`
as proof a review happened. Note this is strictly narrower than
`budget_exhausted`: an ordinary partial cycle had *some* dimension report, so
its findings are real evidence and it still charges the cap via `C2-partial`;
only a total wipeout is uncharged. `dimensions_skipped` names any review
dimensions that did not run this cycle (skipped at the budget floor or failed
mid-barrier); a non-empty list means `budget_exhausted` is true and the cycle is
**partial**.

**Bound this invocation in wall-time** exactly as the pre-PR review does
(`pre-ship-validation.md` Step 3.5 b, `LIBRARIAN_WORKFLOW_WALL_TIMEOUT`): invoke
the harness as a background task and, at each poll, **call**
`${CLAUDE_PLUGIN_ROOT}/scripts/workflow-wall-timeout.sh check --elapsed-min <acc>
--level {N} --extensions-used <k>` for the stop `verdict` rather than re-deriving
the threshold in prose (#327); on `stop`, `TaskStop` it and recover partials with
`${CLAUDE_PLUGIN_ROOT}/scripts/recover-journal-partials.sh <transcriptDir>/journal.jsonl`.
A wall-timed-out cycle is **partial → `clean` forced false**, identical to
`budget_exhausted`, but has no result: skip step (f), see `review-engagement.md` § *No result* (#224).

d. **Resolve or defer**:

- For each `blocking` finding (and any comment triaged `blocking`): fix it
  in the working tree and stage. Each carries a `disposition_rule` naming the
  rule that decided it (see § How a finding is classified).
- For each `deferrable` finding (and any comment triaged `deferrable`): file
  it via "File deferred review findings" below, then reply to the
  originating PR review comment (if any) with the new issue link so the
  comment is **resolved-or-deferred**, not dropped.

> **Standing rule — `blocking: []` is not a merge signal** (#580). Read every
> finding on merit, including the deferrables, and fix anything that is a live
> defect in code this PR itself wrote. This holds regardless of how well the
> classifier is calibrated: it is a policy over a judge's characterization, and
> a mischaracterized finding lands in the wrong bucket without any error. It
> was filed after a 26-cycle batch in which six cycles returned `blocking: []`
> over a deferrable bucket holding a confirmed defect.

**The deferrable read is mandatory on every cycle.** Answer, explicitly: *does
the deferrable bucket still hold a real defect in code this PR wrote?* This is
the same manual read that caught all six misses in the #567 batch, and it is the
one thing no aggregate can answer — a systematic `nature` miscall produces a
perfectly healthy-looking set of counts. Fix anything it surfaces before merging.

The #613 recall measurement that this read was once tallied for is **complete**
(`docs/verification/disposition-recall-tally-613.md`): no rows are collected any
more, and nothing needs appending. Its finding is *no evidence of a systematic
`nature` miscall* — which is a reason to keep doing this read, not to stop. A
well-calibrated policy is precisely the condition under which a miscall is
hardest to notice, and the measurement's own row 6 is a cycle where reading the
bucket on merit changed the outcome.

The instrument itself is permanent: every harness result still reports
`summary.by_nature` and `summary.by_rule`, so a fresh batch can be tallied at any
time should a cycle ever raise a real suspicion about how `nature` is assigned.

e. **If any fixes were applied this cycle**: commit `fix({scope}): address review
cycle {cycle} findings` (scope: `execute-protocol.md` § *Resolving `{scope}`*; message from a file: `message-files.md`),
`git push`. A CI failure already known goes into this **same commit**. Then stop
the old head's CI wait and start one on the new head (`ci-monitor-protocol.md`
§ *Run CI and the review together*). Run step (f) for **this** cycle, which
advances `attempt`, before starting the next one; do not wait for CI.

<!-- budget-check-site: review-cycle -->
**Context budget, every cycle (#1057)** — the loop is where a golem grows most:

```bash
<skill-base-dir>/../../scripts/context-budget.sh check .
```

Print the one-line report; on `handoff` in a golem, checkpoint with
`handoff_marker` (`next_action` names the next cycle) and end the turn.
`next-issue/handoff-protocol.md` § *Where the check runs*.
<!-- end-budget-check-site -->

f. **Consult the convergence predicate** — do NOT decide "have reviewers run out
of material?" by hand, and do NOT read the cycle counter as that answer. Call the
bundled helper once per cycle, exactly as the wall-time bound is called in
`pre-ship-validation.md` step (b):

**`--delta-lines` is the surface THIS cycle reviewed — capture it in step (a),
before any fix commit.** It is the line count of the diff you fed the harness
(`deltaDiff` narrowed, the full `diff` on cycle 1), not recomputed here:

```bash
# In step (a). There `$lastReviewedSha` still holds the PREVIOUS cycle's SHA
# (step (c) has not re-captured it) — exactly the "since last cycle" boundary:
delta_lines=$(git diff "$lastReviewedSha"...HEAD | command wc -l)   # narrowed cycle
delta_lines=$(git diff 'origin/{base}...HEAD' | command wc -l)          # full cycle
```

Which line applies is decided by **scope, not cycle number** (#656): the full-diff
form is used on cycle 1 **and** on any cycle the previous `next_scope` set to
`full`. Keying it off `cycle > 1` instead would hand a fix-delta line count to a
cycle that reviewed the whole diff — the same misfire as the one below.

**The timing is the whole point.** Do **not** recompute it at step (f) time: by
then step (c) has re-captured `lastReviewedSha` to this cycle's HEAD and step (e)
has committed the fix on top, so it measures the **fix you just applied** rather
than the surface you reviewed. It breaks worst on the case the predicate exists to
judge: a **clean** cycle applies no fix, so the SHA still equals `HEAD`, the diff
is empty, and `--delta-lines` is `0` — maximally narrow, firing `C3` (continue)
on a review that had genuinely converged, defeating #596's early stop.

Carry the value forward as the next cycle's `--prev-delta-lines`.

Before consulting the predicate, **save this cycle's result** (#1314). The script
copies it from Claude Code's record of the run and folds in the engagement (#1111).
`<transcript-dir>` is the "Transcript dir" the Workflow tool result printed:

```bash
<skill-base-dir>/../../scripts/review-result.sh save --issue {N} --attempt {attempt} \
  --transcript-dir "<transcript-dir>"
# -> result={dir}/attempt{attempt}.json  cycle=N  clean=…  measured=…  unengaged=N
```

**Never write or edit that file yourself.** Exit `1` means no result, so not clean:
skip the check and rerun the cycle, bounded by `review-engagement.md` § *No result*.

```bash
# substitute <skill-base-dir>: next-issue/worktree-safe-recipes.md (#815)
<skill-base-dir>/../../scripts/review-convergence.sh check \
  --issue {N} --run {run} --cycle "$cycle" --max-cycles "$cap" \
  --attempt "$attempt" --max-attempts "$attempt_cap" \
  --result "{dir}/attempt{attempt}.json" \
  --delta-lines "$delta_lines" \
  [--prev-result "$prior_cycle_json" ...] \
  [--prev-delta-lines "$prev_delta_lines"] \
  [--delta-files "$delta_files_list"] \
  --partial "<true if budget_exhausted, else false>" \
  > "{dir}/attempt{attempt}.convergence" &&
  cat "{dir}/attempt{attempt}.convergence"
# -> verdict=continue|stop  rule=C0-attempt-cap|…|C8-novel  capped_over=<rule|>
#    reason=<slug>  findings=N novel=N duplicate=N refuted=N recursive=N
#    next_scope=full|narrow  charged=true|false  warn=final-full-review|<empty>
```

**Keep that file (#1616).** The orchestrate train merges this PR from another
session, and `review-scratch.sh evidence` reads the verdict there. Save the
result JSON first: a JSON newer than its verdict is refused.

**`next_scope` (#656)** is the scope advice for the **next** cycle, emitted on
every verdict (never empty, so never test for its presence — the same contract as
`capped_over`). Carry it forward exactly as `--prev-delta-lines` is carried: when
`verdict=continue`, it decides whether step (a) narrows. It is **advisory only** —
it changes no verdict and no rule, and the loop's termination guarantee still
rests entirely on `verdict`. Pair it with `--delta-lines`: a `full` cycle passes
the full diff's line count, a `narrow` cycle passes the fix delta's.

**Two counters, not one (#616, #1120).** `attempt` counts every trip through this
loop; `cycle` counts only the trips the helper **charged**. Increment `attempt`
unconditionally, and `cycle` only on `charged=true`:

```bash
attempt=$((attempt + 1))
if [ "$charged" = "true" ]; then   # charged= from the helper's output
    cycle=$((cycle + 1))
fi
```

Two rules come back `charged=false`: `C0b-no-signal` (crashed before any dimension
ran) and `C3-narrow-zero` (a clean narrow cycle, which cannot end the loop by
construction, so it must not spend a slot that could). C3 is uncharged **only
when `--attempt` is passed**, which is what keeps the loop bounded.

`attempt_cap` is `REVIEW_MAX_ATTEMPTS` (default `2 × cap`). A cycle that crashed
before any dimension ran is not evidence about convergence, so charging it to
`cap` would make it indistinguishable from a substantive cycle: three infra
flakes would exhaust the cap and dead-end the PR with a summary reading "review
could not reach clean in N cycles", implying findings that were never produced.
Rule `C0b-no-signal` returns `continue` for that case and `C0-attempt-cap` — the
new absolute ceiling — is what still guarantees termination.

**`capped_over` disambiguates a `C1-cap` stop (#635).** `verdict=stop` alone
cannot distinguish `C4-zero` (reviewers found nothing on a comparable surface —
genuine convergence) from `C1-cap` (the loop ran out of budget). When
`rule=C1-cap`, `capped_over` names the rule that *would* have decided:

- `capped_over=C4-zero`/`C5`/`C6`/`C7` — the cap coincided with a real
  convergence signal. The stop is corroborated; treat it as a normal stop.
- `capped_over=C3-narrow-zero` or `C8-novel` — the loop stopped on a cycle the
  policy considers **uninformative or still-productive**. This is a budget
  artifact, not convergence. Do **not** present it as a converged review: say so
  explicitly in the completion summary, and if the PR is otherwise green + clean,
  note that the merge rests on the cycle cap rather than on a convergence signal.

The field is empty for every rule but `C1-cap`, so a caller can read it
unconditionally.

**`warn=final-full-review` — decide before the last cycle, not after (#1120).**
The next cycle is the final one **and** must be full scope, so it is the final
word: any blocking finding it returns will be fixed with no cycle left to review
the fix (#1057 parked on exactly this). Decide **now**: interactively, ask
whether to raise `REVIEW_MAX_CYCLES` or plan to park; autonomously, do not
prompt — note it, run the cycle, and if it blocks, park the PR as the merge
invariant requires, naming this warning in the summary. The field is empty
otherwise.

**Graceful degradation**: if `review-convergence.sh` is missing or exits
non-zero, fall back to the plain `cycle` vs `cap` comparison **plus** the
`attempt` vs `attempt_cap` one, with a one-line note: set `charged=true` for
that trip, so the counter snippet advances `cycle` on every trip (there is no
helper verdict to charge from) — the same posture as a
missing `workflow-wall-timeout.sh`. Keep both comparisons: without the attempts
bound, a fallback that also stops charging crashed cycles would be unbounded. The
loop stays bounded either way; it only loses the early-stop, the narrow-zero
protection, and the `capped_over` disambiguation. For `merge-ready.sh`, read a
clean, complete, **full-scope** cycle as `--verdict stop`, any other as `continue`.
Write that one line, `verdict=stop` or `verdict=continue`, to
`{dir}/attempt{attempt}.convergence`, or the train finds no verdict (#1616).

**Exception (#1150, #1157):** a stderr line `refusal=provenance` means a result
file is unusable or not this cycle's — save it again, or rerun the cycle; never
fall back or drop `--issue`/`--run` (`adversarial-review-step.md`).

Each trip's saved `{dir}/attempt{attempt}.json` stays in step a's scratch dir
(#1094) so the next cycle can pass it as `--prev-result` (repeatable: duplicates
are judged against **all** earlier cycles). On cycle 1 omit both `--prev-*` flags.

The helper owns the decision; the loop acts on `verdict` (#596). It replaced the
bare `cycle >= cap` counter, which #567's 26-cycle batch showed is **both** too
low — #533's only `blocking` finding of the batch (security, 0.92) arrived in
**cycle 4**, past the old default of 3, and would have shipped — **and** too high,
since #564 was clean at cycle 1 and cycles 2–3 were pure cost.
The rule list, why each rule exists, and which observed cycle motivated it are
documented in the script header; the deciding rule comes back as `rule` so a
terminated review is attributable, and `tests/validate-review-convergence.sh`
pins the table.

**`verdict=stop` is not a merge signal.** It answers only "stop looking",
and composes with the termination test below in one direction each:

- **`stop` + green + clean** → terminate normally (below).
- **`stop` + clean, but the head moved** (a CI fix, or a deferrable you fixed) →
  **not** a dead-end: no reviewer saw that commit. Push it and run another
  trip (#1603). Step (f) has advanced `attempt`; keep `cycle` where it was, even
  on `charged=true`. Once `attempt` has reached
  `attempt_cap` (`rule=C0-attempt-cap`) there is no further trip: dead-end.
- **`stop` + not clean** → the **dead-end** path at the end of this step. Never
  merge an unclean PR because the predicate said reviewers were done.
- **`continue` + clean** → keep going and re-run — without `cycle++`: `C3` is
  uncharged (`charged=false`, #1120). This is rule `C3`,
  the case the issue turns on — a zero-finding cycle on a delta **narrower** than
  its predecessor says nothing about the material still unreviewed (#568 cycle 2
  returned zero across five dimensions on a test-only delta, and the next cycle
  found a 0.88-certainty real defect). Withholding termination only ever **adds**
  cycles, so it cannot weaken the merge invariant.
- **`continue` + not clean** → the ordinary `cycle++` path.

A `stop` whose `rule` is `C1-cap` is the cycle ceiling — it fires regardless of
every convergence signal, and `capped_over` tells you which one it concealed. A
`stop` whose rule is `C0-attempt-cap` is the absolute ceiling that guarantees
termination even when crashed cycles are not charging `cap`.

g. **Terminate the loop — green + clean** when ALL of the following hold:

- `clean` is true (no blocking findings remain), **and**
- CI is green — a clean cycle often finishes first, so wait here for the
  waiter; if it is red, fix, push, and take the *head moved* bullet above — **and**
- every PR comment is resolved-or-deferred (none left unaddressed), **and**
- `budget_exhausted` is false — the cycle was **complete** (no dimension in
  `dimensions_skipped`), **and**
- the convergence predicate returned `verdict=stop` (step f) — so a `C3` narrow-
  surface zero re-runs instead of terminating, **and**
- CI and the review judged the **same head**, the one to be merged (#1603).

Do not judge that list from memory. Run the check, which reads the evidence:

```bash
git fetch origin   # tiering is read from the base too (#1618)
<skill-base-dir>/../../scripts/merge-ready.sh check --head {head} --base 'origin/{base}' \
  --ci-out {ci_out} --result "{dir}/attempt{attempt}.json" --verdict {verdict}
# -> ready=true|false  reasons=…  review=exact|rebased|none
```

`{attempt}` is the cycle just judged, not the number step (f) advanced to;
`{head}` is the literal pushed SHA; `{ci_out}` is the output file of the
background task that ran `ci-wait.sh`. Exit `0` → hand to the merge gate. Exit
`1` → act on `reasons=`. With only `ci-full-run-missing` (a tiered repo's full run
comes last, #1618) or `human-merge-path` (a human merges, at every level, #1387),
hand to the merge gate, which deals with both. Any other `ci-*` means wait for or
fix CI on this head; `ci-required-unverified` is a dead-end for a human, who can
see the check; `review-other-head` means another trip. Exit `3` → the evidence is missing:
re-run the wait or the cycle that should have produced it, never merge.

The harness already folds the last clause into `clean` (a budget-truncated cycle
returns `clean: false` even when the dimensions that *did* run found nothing), so
`clean` alone is sufficient — but state it explicitly: a **budget-truncated
"clean" cycle does NOT terminate the loop**. A review that mostly did not run is
partial, not clean. Treat it like an unclean cycle: `cycle++` and re-run (each
invocation gets a fresh budget), and if it keeps truncating past `cap`, take the
dead-end below — **never merge on a partial review**.

This green + clean state is exactly the **merge invariant** precondition. On
reaching it, hand control back to SKILL.md Step 4's **level-aware merge gate**:
at **L3–L4** ship auto-merges (`merge-step.md` picks the method) then
prunes; at **L1–L2**
it stops for a human merge with the completion summary. The merge decision has a
**single site** (Step 4) — this loop only establishes green + clean and never
merges directly.

Otherwise advance the counters (step (f): `cycle` only on `charged=true`); if
the predicate returned `verdict=stop` (whether at the cap
or on a convergence signal) and the review is **not** clean, or CI is red and
`ci-fixer` cannot fix it, or the head moved with no attempt left, this is a
**dead-end** (`orchestrate/autonomy-levels.md` § dead-end rule; #181).
**STOP at every level, L4 included** — the merge invariant forbids merging an
unclean PR, so there is nothing safe to auto-decide. Emit the **dead-end summary
template** (`orchestrate/autonomy-levels.md` § *The dead-end summary template*):
*why it's a dead-end* (review still has blocking findings after `cap` cycles, so
"review is clean" cannot be met), *what was attempted* (the fixes applied across
the `cap` cycles and which findings resisted), *options that remain* (keep
fixing manually, re-scope, or defer specific findings — never merge unclean).

**The summary MUST distinguish cycles that reviewed from attempts that did not**
(#616). "Review could not reach clean in N cycles" is a claim about findings, and
it is false if some attempts never produced one. State both counts and name the
no-signal attempts explicitly:

> Reviewed N cycles across M attempts. Attempts 2 and 4 produced **no review
> signal** (harness failed before any dimension ran) and are not evidence about
> convergence. Attempt 5 was an uncharged narrow clean cycle (`C3`).

If the loop ended at `C0-attempt-cap`, say so plainly and name **what spent the
attempts** — two uncharged rules do (#1120). Mostly `C0b-no-signal` means "the
harness kept crashing", which points at infrastructure; mostly uncharged
`C3-narrow-zero` means fix cycles kept alternating with clean narrow ones, so the
review was still productive. Neither is "reviewers kept finding problems". Likewise, if
it ended at `C1-cap` with a `capped_over` of `C3-narrow-zero` or `C8-novel`, note
that the review was still productive when the budget ran out (#635).
Surface it on the feed as a `dead-end` event (message begins `DEAD-END:`):

```bash
printf '%s' '{"message":"DEAD-END: review still blocking after {cap} cycles — see summary"}' \
  | <skill-base-dir>/../../hooks/golem-notify.sh
```

At **L1–L2** (interactive): after presenting the summary, ask **Keep fixing,
ship as-is, or defer the rest?** At **L3–L4**: do NOT prompt — STOP, leave the PR
parked with `status/pr-pending`, and fold the dead-end summary into the
completion summary (Review status: stopped-with-blocking). Never merge past this
point, and **wait indefinitely for the human** — never lapse-and-default.

The cap and budget bound the loop: `workflow.js` runs one cycle per
invocation and returns partial results if its shared budget is exhausted, so
the loop always terminates.

**Graceful degradation — mechanical failure only (#637), narrowed by exit code
(#973)**: the disposition is decided by `harness-stage.sh`'s exit status, exactly
as in `pre-ship-validation.md` Step 3.5 item 6:

- **Exit 4** (owning plugin not installed), or the `Workflow` tool errors on a
  successfully-staged path → **skip** with a note ("Multi-cycle review skipped
  (harness not available)"), carry it into the completion summary as
  `Review status: skipped: {reason}`, and proceed to labeling. The PR stays open
  but is **parked, never merged**: with no cycle result `merge-ready.sh` can only
  exit `3`, so do not retry it (`execute-protocol.md` § merge gate, #637).
- **Exit 3** (unresolvable or unstageable — broken install, override pointing
  nowhere, unwritable cwd) → **do not skip.** Surface
  `Review status: unavailable: {reason}` with the probe list, and stop for a
  human. An unreachable harness is a broken environment, not an absent tool.

The un-narrowed clause keyed on a path that existed on no tree, so it was
permanently satisfied and the loop was skipped on every run (#973). A skip that
fires every time is not graceful degradation.

The same two exclusions as the pre-PR clause apply verbatim
(`pre-ship-validation.md` Step 3.5 item 6):

- **"I believe I lack permission to call `Workflow`" is excluded** — the call is
  authorized (`ship-protocol.md` § *Workflow authority*). Permission doubt is not
  unavailability.
- **Never substitute a hand-rolled review.** Record the skip and move on; do not
  re-read the PR diff serially in-context. A substitute is slower, weaker, and
  invisible — it reports as a review having run.

## How a finding is classified

The harness splits findings into `blocking` and `deferrable` in two steps. The
**judge** (one fresh agent that did not produce the findings) reports two
**observations** per finding — a re-scored `certainty`, and a `nature`:

| `nature`                     | Meaning                                                        |
| ---------------------------- | -------------------------------------------------------------- |
| `defect-in-new-code`         | A real defect in code this PR wrote or changed                 |
| `defect-in-preexisting-code` | A real defect, but in code this PR did not touch               |
| `incomplete-work`            | The PR does not do what it claims (an AC is unaddressed)       |
| `improvement`                | A valid suggestion that is not a defect (style, perf, scope)   |

`dispositionOf` in `workflow.js` then computes the disposition from those
observations plus the finding's own `severity` / `category` / `effort`, as an
**ordered first-match rule list** — the first rule that matches decides, and the
last has no condition, so the policy is total and non-overlapping:

| Rule                     | Condition                                | Disposition |
| ------------------------ | ---------------------------------------- | ----------- |
| `R1-critical`            | `severity=critical` and certainty ≠ LOW  | blocking    |
| `R2-low-certainty`       | certainty = LOW                          | deferrable  |
| `R3-security-high`       | `category=security` and certainty = HIGH | blocking    |
| `R4-improvement`         | `nature=improvement`                     | deferrable  |
| `R5-preexisting`         | `nature=defect-in-preexisting-code`      | deferrable  |
| `R6-incomplete`          | `nature=incomplete-work`                 | blocking    |
| `R7-large-effort`        | `effort=large`                           | deferrable  |
| `R8-defect-in-new-code`  | (everything else)                        | blocking    |

The deciding rule is stamped on each finding as `disposition_rule`, and the
judge's observation as `nature` (#613). Both are also aggregated per cycle into
`summary.by_nature` / `summary.by_rule`, with every key present at zero so a rule
that never fires is visible as `0` rather than absent.

`nature` is retained even though nothing downstream reads it, because
`disposition_rule` cannot be reversed into it: only `R4`/`R5`/`R6` name a nature,
while `R2` and `R8` — the two highest-volume rules — decide without reference to
one. Without the stamp the majority of findings carry no recoverable
characterization, which is what makes a **systematic miscall of `nature`** the
natural successor to the failure #580 fixed: both present as a healthy-looking
`blocking: []`, and neither raises an error.

**Severity is deliberately not the primary axis** — it appears only in the R1
carve-out. The policy this replaced gated blocking on
`severity ∈ {critical, high}` while deferring on `severity ∈ {medium, low}`; since
producers emit medium/low almost exclusively, `blocking` fired once in 67
findings across 26 cycles and the merge gate was effectively unguarded (#580).
The discriminator that the missed defects actually shared was "a live defect in
code this PR just wrote" — which is `nature`.

`tests/workflow-helpers/ship-issue.mjs` pins this table: rule order, totality,
reachability of every rule, and — the assertion that makes the gate meaningful —
that a **medium-severity, MEDIUM-certainty `defect-in-new-code` blocks**. Changing
the rule order without updating that gate fails the suite.

## File deferred review findings

Load **`deferred-findings.md`** in this skill directory and follow it for every
deferrable finding from the pre-PR pass and each loop cycle above. It carries
the `--body-file` recipe with its worktree-local body file, the before/after-create
checks (#1425), and the PR comment that links what was filed. Nothing is silently dropped.
