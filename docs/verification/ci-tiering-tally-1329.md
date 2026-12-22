# CI tiering — activation runbook and CI-minute tally (#1329)

**Status: OPEN.** The PR that ships tiering leaves it **off**. Every gate keys
on the repository variable `CI_TIERING`, and an unset variable keeps today's
behaviour: every run is full. This file holds three things that cannot finish
in the PR's own session:

1. the ordered **activation runbook**,
2. the **DEFERRED** live checks that only a real, activated PR can exercise, and
3. the **before/after CI-minute tally** the issue's last AC asks for (three or
   more real PRs on each side).

Close it with a verdict once the "after" rows are in. Per CLAUDE.md §
`docs/verification/`, this is the running-tally shape.

## Activation runbook

Order matters. Each step assumes the one before it landed. Steps 2 and 7 change
what can merge, so the operator approves them.

1. **Merge the tiering PR.** Its body says `Contributes to #1329`, not `Closes`,
   because this tally is still open.

2. **Rulesets** (operator-approved), on `main`:
   - **R1, required status check.** `required_status_checks` with context
     `Merge gate`, `integration_id` 15368 (GitHub Actions), and no bypass
     actors. Without R1 the red gate on a narrowed head is only advisory.
   - **R2, code-owner review.** A `pull_request` rule with
     `require_code_owner_review: true`. The admin bypass is in `pull_request`
     mode, so an admin still opens a PR. `.github/CODEOWNERS` covers the
     tool-pin files (`tools.versions`, `tools.sha256`).

   Read both back. Do not trust the create call's response:

   ```bash
   gh api repos/joshjhall/librarian/rules/branches/main
   ```

3. **Release.** Cut it as usual (`just release-minor`). The merge step reaches
   `ci-full-run.sh` only through the installed `workflow` plugin.

4. **Install the release** on every host that runs golems
   (`claude plugin update workflow@librarian`).

5. **Create the label**: `gh label create ci::full-tests`.

6. **Commit `.claude/ci-tiering.yml`**:

   ```yaml
   full_run_workflow: ci.yml
   merge_gate_check: Merge gate
   ```

   This file is the opt-in that the merge step (`merge-step.md` § *Full run
   first*) and the review-cycle waits (`ci-wait.sh --ignore-check`) read. If it
   landed before step 7, every merge would dispatch a duplicate full run of a
   head whose own run was already full. That run is harmless but wasted.

7. **Set the variable**: `gh variable set CI_TIERING --body on`.

**Rollback:** `gh variable delete CI_TIERING`. Every run goes full again on the
next push. The config file and the rulesets can stay, because a full run passes
the gate.

## DEFERRED live checks

None of these can run before activation. Record each one as `VERIFIED — live`,
with the run URL, when it is exercised.

| # | Check | Covers AC |
| --- | --- | --- |
| D1 | A PR push touching one plugin script runs narrowed. Each leg's job summary says `NARROWED` and lists its skipped stages. | 1 |
| D2 | On that narrowed head, `Merge gate` is red. With R1 active, a human `gh pr merge` is refused. | 2 |
| D3 | ~~The ruleset reads the **latest** `Merge gate` run on a SHA.~~ **FALSIFIED — live, 2026-12-17/19 (#1456).** See below. | 2, 3 |
| D4 | ~~A `workflow_dispatch` from `ci-full-label.yml` starts a `ci.yml` run.~~ It does (PR #1454, run 50531320305), but #1456 showed that run cannot satisfy R1. Superseded by D8. | 4 |
| D5 | A golem merge on an activated repo runs `ci-full-run.sh` with `source=rerun`, waits for that run ID, and merges on `head=`. (Was `source=dispatched` before #1456.) | 3 |
| D6 | **#1456 AC1.** On the first narrowed PR after #1456 merges (and its plugin release is installed): `ci-full-run.sh <pr> --head <sha>` reports `source=rerun`, the re-run attempt's select step says `re-run (attempt 2) runs the full matrix`, and `gh pr merge <pr> --squash --match-head-commit <sha>` succeeds with **no `--admin` and no new commit**. Record the run URL, the attempt number, and the merge SHA. | #1456 AC1 |
| D7 | **#1456 AC2, live half.** On a narrowed head that was **not** re-run, `gh pr merge --squash --match-head-commit` is still refused with `Required status check "Merge gate" is failing`. Also check that "Re-run failed jobs" (not all jobs) leaves select's attempt-1 `narrowed` output in place and the gate red. | #1456 AC2 |
| D8 | A `GITHUB_TOKEN` re-run from `ci-full-label.yml` starts a new attempt. Re-running is an API action, not an event, so the `GITHUB_TOKEN` event suppression should not apply. Confirm it live: add `ci::full-tests` to a narrowed PR and watch for attempt 2 of its `pull_request` run. | #1456 AC3 |
| D9 | **#1606 AC1.** On a PR opened after #1606 merges, touching one plugin script and pushed through the hook: the push prints `prepush-record: recorded a narrowed pass`, attempt 1's select step says `mode=prepush`, the shard legs are skipped, `Pre-push pass reused (prepush)` is green and `Merge gate` is red. | #1606 AC1, AC3 |
| D10 | **#1606 AC2.** The same with `LIBRARIAN_PREPUSH_RECORD=0`: select says `mode=narrowed` with `no pre-push pass to reuse: no record`. | #1606 AC2 |
| D11 | **#1606.** On D9's head, `ci-full-run.sh` reports `source=rerun`, attempt 2 runs every shard leg full, and the merge is accepted. | #1606 AC3 |

### D3, falsified (#1456)

PR #1454, head `a18753f`, was the first narrowed-only head to reach the merge
step:

| run | event | mode | Merge gate check run | suite | completed |
| --- | --- | --- | --- | --- | --- |
| 50176553416 | `pull_request` | narrowed | 154740313094 **failure** | 135614105880 | 2026-12-17 22:51:43Z |
| 50177368387 | `workflow_dispatch` | full | 154748816142 **success** | 135616224205 | 2026-12-17 23:06:02Z |

`gh pr merge 1454 --squash --admin --match-head-commit a18753f…` was refused:
`Required status check "Merge gate" is failing.` The check-suites API listed
**both** suites with `pull_requests: [1454]`, so two explanations are ruled out:

- "The latest same-named check wins": the newer check was green.
- "The dispatch suite isn't linked to the PR": it was linked.

R1 kept the `pull_request` suite's red result.

The workaround was to add `ci::full-tests`, then close and reopen the PR. The
`reopened` event carried the label, so the PR's own `pull_request` run went
full on the same head. The label also dispatched another run, so the head then
carried two more green gates:

| run | event | Merge gate | completed |
| --- | --- | --- | --- |
| 50531320305 | `workflow_dispatch` | success | 2026-12-19 19:55:24Z |
| 50531314038 | `pull_request` | success | 2026-12-19 19:56:05Z |

The PR merged at **19:56:43Z**, which is 38 s after the `pull_request` gate went
green and 79 s after the dispatched one. This is consistent with R1 reading
only the `pull_request` suite, but it does not prove it, because the merge time
was set by whoever merged.

**What #1456 changed.** The full run now lands where R1 reads it, in the PR's
own `pull_request` suite, instead of in a dispatch suite R1 ignores. R1 was not
weakened:

- **`ci-full-run.sh`** no longer dispatches. It re-runs **all jobs** of the
  head's latest `pull_request` run.
- **`ci-full-label.yml`** does the same re-run.
- **ci.yml's `select`** treats `github.run_attempt > 1` as full. A re-run
  replays the original payload, so a label added since is invisible to it.

R1 is unchanged. A narrowed attempt is still red, so a narrowed-only head still
cannot merge. That is pinned offline by `tests/validate-merge-gate.sh`, and D7
covers it live. D6–D8 can only run after #1456 merges: its own PR touches
`.github/`, so that PR's run is full, and pull_request runs use the PR's merge
ref's ci.yml.

## Measurement recipe

The cost of one PR is the summed duration of every job in every `ci.yml` run
the PR triggered. That figure is runner-minutes, not wall clock:

```bash
gh run list --workflow ci.yml --branch <head-branch> --json databaseId \
  -q '.[].databaseId'
# for each ID:
gh api repos/joshjhall/librarian/actions/runs/<ID>/jobs \
  -q '[.jobs[] | ((.completed_at|fromdate) - (.started_at|fromdate))] | add / 60'
```

After activation, include the merge step's full run: since #1456 that is the
re-run attempt of the PR's own `pull_request` run, so sum **every attempt**
(`/actions/runs/<ID>/attempts/<N>/jobs`), not just the latest. That run is the
cost tiering adds back, and leaving it out would flatter the result.

## Before (tiering off)

Measured 2026-12-07. One `ci.yml` run per PR, except #1343:

| PR | runs | runner-min |
| --- | ---: | ---: |
| #1359 | 1 | 29 |
| #1354 | 1 | 32 |
| #1353 | 1 | 32 |
| #1352 | 1 | 33 |
| #1350 | 1 | 32 |
| #1346 | 1 | 35 |
| #1343 | 3 | 99 (33/run) |

**About 32–33 runner-minutes per full run.** The PR's cost scales linearly with
its push count, which is the cost the issue targets. The sample is mostly
single-push PRs, so it understates the review-cycle PRs (3–8 pushes) where
tiering pays off.

## After (tiering on)

_Empty until activation._ Add at least three PRs, and prefer multi-push PRs so
the comparison reaches the case the issue is about:

| PR | narrowed runs | runner-min (narrowed) | full run | total |
| --- | ---: | ---: | ---: | ---: |

## Pre-push reuse (#1606)

Skipping the narrowed attempt when pre-push already passed on the same head.
The PR for #1606 touches `.github/`, so it runs full and cannot supply a row.
The first PR opened after it merges can (D9).

"Before" is attempt 1 of two narrowed runs, measured 2026-12-22 for the issue.
Runner-minutes come from the recipe above on `attempts/1/jobs`, skipped jobs
left out:

| run | attempt 1 mode | wall | runner-min |
| --- | --- | ---: | ---: |
| 51103512779 | narrowed | 730 s | 11.7 |
| 51111724861 | narrowed | 366 s | 15.0 |

"After", from the recipe above run on **attempt 1 only**
(`/actions/runs/<ID>/attempts/1/jobs`). Attempt 2 is the merge step's full run
and does not change:

| PR | run | attempt 1 mode | wall | runner-min |
| --- | --- | --- | ---: | ---: |

_No rows yet._
