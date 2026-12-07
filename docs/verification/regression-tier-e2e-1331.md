# Weekly regression tier: issue #1331

This file records the evidence for
[#1331](https://github.com/joshjhall/librarian/issues/1331): smoke subsets for the
sweep-heavy gates, a weekly full tier, and a red weekly run that files an issue.

Everything except AC1's live run was verified in-session. AC1 has to wait for
merge, because GitHub only accepts a `workflow_dispatch` for a workflow file that
exists on the **default branch**. A workflow added only on a feature branch
cannot be dispatched, even with `--ref` naming that branch.

## Per-gate decisions

| Gate | Smoke subset (narrowed pre-push) | Escalates to full when | Weekly |
| ---- | -------------------------------- | ---------------------- | ------ |
| Shell portability | changed scripts + 5 canaries; every negative fixture | the gate or `tests/lib/tier.sh` changed | full per-file sweep |
| Pre-scan differential | repo-tree diff over changed files + 5 canaries; every synthetic corpus, coverage arm, non-vacuity mutation and drift-detect | any file in a scanner's directory changed | full repo-tree diff |
| Lint-gate integrity | the shellcheck ran-for-real arm is scoped to one canary; every other case runs | any subject changed (lint gates, `justfile`, `ruff.toml`, ruff pin reader, `bounded-run.sh`, post-create, harness, runner) | whole-tree shellcheck arm |
| BSD probe (`bsd-probe` job) | **not tiered:** stays per-PR | — | — |

Why `bsd-probe` stays per-PR:

- It runs in parallel, so it adds no wall clock.
- It is the only real macOS signal.
- It is a merge-gate component (#947).
- It checks the changed tree on BSD userland, which is not a regression-only check.

CI is not tiered yet (operator decision). PR CI and main CI never set
`PREPUSH_CHANGED_FILES`, so they stay **full** until #1329 wires a narrowed PR
run behind a merge-queue full run.

## Measured cost: smoke vs full

Both tiers were run on the same box in the same session.

| Gate | Smoke | Full | Full cases |
| ---- | ----- | ---- | ---------- |
| Shell portability | 5 s | 296 s | 3387 |
| Pre-scan differential | 5 s | 79 s | 10 |
| Lint-gate integrity | 9 s | 88 s | 33 |

Most of Lint-gate integrity's runtime is one case:
`test_shellcheck_gate_runs_when_available`, at 78 s of 85 s. It runs the real
shellcheck gate over every script. The issue suspected the hang and watchdog
cases, which are about 2–3 s each, so those stay in smoke.

The full Lint-gate integrity run also showed the sweep earning its keep: on its
first run it went red because of a shellcheck `SC2034` in the new
`tests/validate-test-tiers.sh`. The smoke subset did not see that file, which is
the trade this tier makes.

## AC2: smoke still fires on a seeded defect

`tests/validate-test-tiers.sh` runs each gate for real, in a sandbox copy, at the
smoke tier.

- **Portability:**
  - A GNU-only regex is seeded in a *changed* file. The gate goes red and the
    FAIL line names that file.
  - The same defect is seeded in an *unchanged* file, and that file is never
    mentioned. This shows the run really was scoped and was not a full sweep.
- **Differential:**
  - A python port is planted that diverges only on a marker file.
  - Smoke goes red naming the changed marker file, and does not diff the
    unchanged one.
- **Lint-gates:**
  - This suite has no per-file input.
  - A change to each of its subjects escalates it to full. The check runs
    against the gate's real `tier_escalate_on` call, sliced from its source.

Each check was **mutation-tested**, and each mutation turned the suite red:

| Mutation | Result |
| -------- | ------ |
| Smoke corpus includes unchanged files | 6 FAIL |
| Unreadable list no longer fails open | 1 FAIL |
| `justfile` dropped from the lint-gates subjects | 1 FAIL |
| Reporter swallows a `gh issue comment` failure | 1 FAIL |
| `run` ignores skipped cases | 1 FAIL |

## AC3: `validate-shards.sh`

Direction 3 now accepts a gate when either of these holds:

- a shard names it;
- `regression-tier.yml` dispatches it through the real spelling
  `bin/regression-tier.sh run tests/<gate>.sh`.

A bare comment mention does not count. Two new fixtures cover it:

- A gate in neither place is reported, while a schedule-only gate passes.
- A missing schedule workflow aborts with exit 2, so it can never read as an
  empty sweep.

## AC1: live forced failure

**VERIFIED — live, 2026-12-07**, by the orchestrator after PR #1336 merged. All
three dispatches ran on `main`.

| Step | Run | Commit | Result |
| ---- | --- | ------ | ------ |
| 1. Seeded dispatch | [47886616311](https://github.com/joshjhall/librarian/actions/runs/47886616311) | `a7d07e4` | `regression` **failure**; `report` **success**; opened #1340 with the run URL and the failed gates |
| 4. Second seeded dispatch | [47888830161](https://github.com/joshjhall/librarian/actions/runs/47888830161) | `812f764` | `regression` **failure**; `report` **success**; **commented on #1340**, and #1340 stayed the only open tracker (no duplicate) |
| 5. Clean dispatch, after closing #1340 | [47892137102](https://github.com/joshjhall/librarian/actions/runs/47892137102) | `812f764` | `regression` **success**; `report` **skipped**; no tracker opened |

One difference from the expectation in step 2 below. The seeded runs failed
**two** sweeps, not one: `lint-shell-portability(failure) validate-lint-gates(failure)`.
The second is the whole-tree shellcheck arm (`the shell gate really runs when
shellcheck is present (#571)`). It flagged the seeded file's `declare -A seeded=()`
as SC2034 (unused variable, warning severity). That was reproduced locally:
`shellcheck --severity=warning` on the same two-line file exits 1 with SC2034.
It is the seed, not a defect on `main`, as the clean step-5 run on the same
commit shows. It also shows that the full sweep catches what the smoke subset
does not. Step 3's verdict-step wording is still accurate, because it names
`lint-shell-portability(failure)`.

The recipe follows, unchanged, so it can be re-run.

1. Dispatch with the seeded defect. The input plants a `declare -A` script
   before the sweeps run:

   ```bash
   gh workflow run regression-tier.yml --ref main -f seed_failure=true
   ```

1. Find the run:

   ```bash
   gh run list --workflow regression-tier.yml --limit 1
   ```

   Expect `regression` to be **failure**. Its `Shell portability (full)` step
   should be red, and its Verdict step should name
   `lint-shell-portability(failure)`. Expect `report` to be **success**.

1. Check that the tracking issue was opened:

   ```bash
   gh issue list --state open --search 'in:title "Weekly regression tier is red"'
   ```

   It should link the run and name the failed gate.

1. Dispatch a second time with `seed_failure=true`. It should comment on the
   same issue rather than open a duplicate.

1. Close the tracking issue, then dispatch once with `seed_failure=false`.
   Expect `regression` to be **success** and `report` to be **skipped**.
