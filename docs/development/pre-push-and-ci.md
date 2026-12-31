# Pre-push and CI run policy

How the pre-push hook and CI choose what to run. Read it before you change the
hook, `tests/lib/narrow.sh`, the shard matrix or a workflow. The rules every push
needs are in [`CLAUDE.md`](../../CLAUDE.md) § Common commands.

## What a push runs

`git push` runs the suite, narrowed and in parallel (#1020).
lefthook's **pre-push** `quality-gates` step runs
`bin/prepush-quality-gates.sh`, which starts the suite when the push changes or
deletes a path under `plugins/` or `tests/`, or one `narrow_failopen_reason` names
(rule 2 below). It calls that function, so there is no second list to keep in step
(#1692). A push that touches only other paths, such as `docs/` or a root config
file, does not start the suite, even if a stage maps them. CI checks it before the
merge. The step is a lefthook **script**, not a command: lefthook skips a pre-push
command when no pushed path still exists, so a push that only deletes files would
start nothing (#1702).
The hook reads the pushed refs from git's stdin, lists the
paths the push changes, and runs `tests/run-all.sh --parallel --changed-files
<list>`: only the stages those paths can affect, with all the shards at once.
The range is `<remote-sha>..<local-sha>` only for a **fast-forward**. A
rewritten push (rebase + `--force-with-lease`, so the remote tip is not an
ancestor) diffs from the merge-base with the base ref, like a new branch does
(#1318). Diffing from the old tip would pull in every commit main gained since,
and one `bin/` or `tests/lib/` path among them forces the full suite. A stale
local `origin/main` only widens the list, never narrows it.

## Narrowing

**Narrowing is a text-match approximation, not a coverage guarantee.** A stage
is selected when its gate (or a fragment dir it names) mentions a changed path,
its basename, or its owning skill directory. A handoff record
(`docs/verification/handoff-r-tally-1058/*.tsv`) has a unique name that no gate
can mention, so its directory selects `validate-handoff-r.sh`, the gate that reads
every record (#1896). Narrowing cannot follow indirect
dependencies: change a sourced helper `lib/foo.sh` whose consumer is the only
file a gate names, and the gate that really exercises `foo.sh` is narrowed out —
and if `foo.sh`'s basename appears in some unrelated gate, the path even reads as
mapped. **A full shard-matrix run of the merge head plus the merge invariant is
the actual coverage guarantee; a narrowed run is a fast early signal.** Every narrowed run says
`NARROWED RUN … NOT a full pass` at the end, and prints `[NARROWED]` per stage it
skipped. The rules, all in `tests/lib/narrow.sh`:
(1) **always run** — every `lint-*` gate, `validate-shards`, manifest validation,
`probe-bsd-regex`, and any gate whose text walks the tree (`git ls-files`, a
`find` over `plugins`/`REPO_ROOT`/the memory dir); the two per-file lints
(shell portability, shellcheck) scan only the changed scripts (portability adds
its smoke canaries) but still run their own
negative fixtures; (2) **fall back to the full suite** for any path under
`tests/lib/`, `tests/shards/`, `bin/`, `.github/`, for `tests/run-all.sh` and
`lefthook.yml`, for any path **no** stage maps, and whenever the pushed range is
undecidable;
(3) `LIBRARIAN_PREPUSH_FULL=1` forces the full suite and
`LIBRARIAN_PREPUSH_SERIAL=1` runs the shards one after another (memory-tight
host); the #1054 branch-delete short-circuit still skips everything.

## Slot cap

**At most N pre-push suites run at once on a host** (#1604,
`bin/prepush-slots.sh`), so parallel golems do not oversubscribe the CPU. N is a
quarter of the cores, at least 1; `LIBRARIAN_PREPUSH_SLOTS` sets it and `0` turns
the cap off. A push with no free slot prints `waiting for a pre-push slot` and waits
up to `LIBRARIAN_PREPUSH_SLOT_WAIT` (600 s), then runs anyway: the suite is never
skipped. Slots live in `/tmp`, so
the cap is per container. The cap trades burst time for load: with 2 slots, four
pushes at once took 209 s to all finish against 184 s uncapped, at about half the load
(`docs/verification/prepush-slots-e2e-1604.md`). A test that runs the hook must set
`LIBRARIAN_PREPUSH_SLOTS=0` or its own `LIBRARIAN_PREPUSH_SLOT_DIR`, since the suite
around it already holds a slot.

## CI tiering

**PR CI narrows too, and the full matrix runs once per merge** (#1329), behind
the repository variable `CI_TIERING` (unset means every run is full, as before).
Four things to know:
(1) **One selector.** `ci.yml`'s `select` job runs `bin/ci-select.sh`, which
feeds `narrow_init` the PR's merge-base range (`base...head`). Each shard leg
gets `--changed-files` only on `mode=narrowed`. Anything undecidable, the
`ci::full-tests` label, and every non-PR event run full.
A PR head that pre-push **already passed** skips the shard legs
(`mode=prepush`, #1606). After a green run on a clean checkout of the pushed
commit, the hook pushes a record to `refs/prepush/<branch>` through
`bin/prepush-record.sh`. `select` honours it only when it names the exact head
and covers every changed path; any doubt runs narrowed. The hook records nothing
if a gate skipped (77), bar the `SKIPS_OK` list in
`bin/prepush-quality-gates.sh`. The record is cumulative (#1614): a
push adds its paths to the existing record's, but only when that record's commit
is an ancestor and this push tested every path that differs from it. A push that
rewrites the recorded commit, or one that follows an unrecorded push whose
changes it did not test, carries nothing. The accepted cost: stages mapped to
earlier paths are not re-run on later commits until the full run before the
merge. It is a ref because the container's token cannot write commit statuses.
`LIBRARIAN_PREPUSH_RECORD=0` turns recording off.
(2) **The Merge gate is red on any run that was not full.** A narrowed pass must
not satisfy the required check, or a human merge of a narrowed-only head would
bypass the full run. `tests/validate-merge-gate.sh` executes the gate's `run:`
body to pin it.
(3) **The ship merge step supplies the full run.** `ci-full-run.sh` (workflow
plugin) runs before every merge or `arm`, pinned to the head about to merge. It
works on the head's own `pull_request` run: it reuses it if it passed, joins it
in flight, or re-runs all its jobs, and ci.yml's `select` treats any attempt
after the first as full. An in-flight run that is already known to be narrowed is
cancelled and re-run instead of waited out, since its Merge gate can only be red
(#1860). A full one, or one whose mode is not readable yet, is never cancelled.
It re-runs only a narrowed run, read from the leg job
names, which carry select's mode. A full run that failed is a real failure, with
one exception (#1440): when its only red is a bsd-probe that never got a runner, on
an attempt `bsd-probe-retry.yml` retries, it waits up to 5 minutes for that retry
and then for its result. The job and bound are `auto_retry_job` and
`auto_retry_max_attempts` in `.claude/ci-tiering.yml`. The bound counts the run's
attempts that lost the job that way, not the attempt number (#1851): at 3, the
third lost attempt stays red. A PR run whose branch has a newer CI run for another
commit is not retried (#1441); a push run on `main` still is. It never dispatches. The ruleset ignores a
`workflow_dispatch` run's Merge gate, even a newer green one (#1456, measured on
PR #1454). It waits on the run's ID and never reads the check rollup.
Review-cycle waits pass `ci-wait.sh --ignore-check "Merge gate"`. Both read
`.claude/ci-tiering.yml`, which is committed only when tiering is switched on.
(4) **Activation is ordered and operator-gated**:
`docs/verification/ci-tiering-tally-1329.md` carries the runbook (rulesets,
release, variable, config file) and the before/after CI-minute tally.

## Smoke tier

**Three sweep-heavy gates also have a SMOKE tier, and the full sweep runs
weekly** (#1331). Those gates are shell portability, the pre-scan differential,
and lint-gate integrity. They resolve `LIBRARIAN_TEST_TIER` through
`tests/lib/tier.sh`:

- **Smoke** on a narrowed run. It keeps the negative fixtures, the changed files,
  and a canary set, and escalates to full when a sweep's own subject changed.
- **Full** otherwise. `LIBRARIAN_TEST_TIER=full` and `LIBRARIAN_PREPUSH_FULL=1`
  also force full, and an unknown value fails loud.
- **Where each tier runs.** A narrowed PR leg (CI tiering on, #1329) runs smoke.
  The merge head's full run, main, and tags run full.
  `.github/workflows/regression-tier.yml` runs the full sweeps weekly.
  When red, it opens or comments on a tracking issue through
  `bin/regression-tier.sh`.
- **Adding a gate to the weekly tier.** Wire it as `bin/regression-tier.sh run
  tests/<gate>.sh` there. `validate-shards.sh` accepts that spelling as a
  dispatch, so a gate in no shard and no schedule still fails.

## Timing and the push timeout

**Measured** 2026-12-22 (#1332, one box, four shards, load average 8–12; record
in `docs/verification/shard-balance-e2e-1332.md`): the narrowed run for a change
to one plugin script (`plugins/workflow/scripts/context-budget.sh`) takes
**222 s** (74 stages ran, 2 skipped, 90 narrowed out). The full-suite
parallel fallback took **407 s and 686 s** on this change's first two pushes.
Absolute numbers swing with host load, so compare within one session.
Since #1330 the `golem/worktree helper scripts` tree scans are their own
always-run stage (`validate-golem-tree-invariants.sh`). The suite itself is
path-mapped and runs **per fragment**: `tests/lib/fragment-select.sh` picks the
fragments whose code names a changed path. A one-script `golem-launch.sh` push
measured 263 s → 150 s.
An edit to the suite's entry point runs every fragment unless it only adds
`run_fragment_test` lines or fragment-list entries; then it runs the fragments that
own them (#1875). Comments and blank lines added outside the fragment list are ignored
(#1880); one added inside it, or any other changed line, still runs them all. The
selector diffs the entry point from the commit given as `run-all.sh --changed-base`:
the hook passes the base of the pushed range, and a narrowed CI leg passes the main
parent of the merge commit it tests. With no base, every fragment runs.

The push timeout in `CLAUDE.md` follows from these numbers: 900 s covers the slower
full fallback with headroom, plus up to 600 s waiting for a slot. Running `just test`
or `just lint` before a push pays for the same gates twice and buys no safety,
because the hook runs *after* and is what blocks the push. A targeted gate is cheap
by comparison: `tests/lint-action-pins.sh` takes 2 s for a pinned `uses:`.
