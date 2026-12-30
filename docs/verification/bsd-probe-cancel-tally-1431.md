# bsd-probe no-runner cancellation: running tally (#1431)

**Status: OPEN.** This file collects the after-side over ≥ 20 post-merge `ci.yml` runs,
then closes with a verdict.

## What is counted

These are `bsd-probe` (`BSD/macOS regex probe`, `runs-on: macos-latest`) job attempts. A
**no-runner cancellation** is `conclusion: cancelled` with **0 steps** and an empty
`runner_name`.

Re-derive any row with:

```bash
for id in $(gh run list --workflow ci.yml --limit 40 --json databaseId -q '.[].databaseId'); do
  gh api "repos/{owner}/{repo}/actions/runs/$id/jobs?filter=all&per_page=100" \
    -q '.jobs[] | select(.name=="BSD/macOS regex probe")
        | "\(.run_id) a\(.run_attempt) \(.conclusion) steps=\(.steps|length) created=\(.created_at) done=\(.completed_at)"'
done
```

`filter=all` matters. Without it the API returns only the latest attempt, which hides
every cancellation that a re-run later turned green.

## Before (measured 2026-12-17, last 40 `ci.yml` runs, 2026-12-15 → 2026-12-17)

| Completed attempts | Succeeded | No-runner cancelled | Real failures |
| -----------------: | --------: | ------------------: | ------------: |
|                 44 |        36 |    **8 (18% of 44)** |             0 |

One more attempt (50007624003 a3) was still queued at measurement and is not counted. One
listed `success` (49591920694 a3) re-used a2's job result: its `started_at`/`completed_at`
equal a2's, since only the Merge gate re-ran. It is counted once.

The 8 cancellations, all with 0 steps and no runner:

| Run         | Attempt | Created (UTC)    | Cancelled after |
| ----------- | ------: | ---------------- | --------------- |
| 49591920694 |       1 | 2026-12-15 16:39 | 15m02s          |
| 49595914560 |       1 | 2026-12-15 16:57 | 15m02s          |
| 49595914560 |       2 | 2026-12-15 17:12 | 15m02s          |
| 49602017423 |       1 | 2026-12-15 17:25 | 15m02s          |
| 49941604650 |       1 | 2026-12-17 00:28 | 15m02s          |
| 50005849474 |       1 | 2026-12-17 08:00 | 15m02s          |
| 50007624003 |       1 | 2026-12-17 08:11 | 15m03s          |
| 50007624003 |       2 | 2026-12-17 15:31 | 15m02s          |

**Every cancellation ended 15m02s ± 1s after
creation.** A fixed duration means a queue ceiling on the macOS pool, not
`timeout-minutes: 5` (no step ever started) and not random congestion. Successful
attempts in the same window sometimes queued 5–10 minutes. Back-to-back retries can
both hit the ceiling (49595914560 a1+a2, 50007624003 a1+a2), which is why the
automatic retry is bounded rather than assumed to work.

### `needs` calls it `abandoned`, not `cancelled`

The jobs API reports these jobs as `conclusion: cancelled`. Inside the workflow,
`needs.bsd-probe.result` reports **`abandoned`**: `bsd-probe: abandoned` in the
Merge gate log of runs 49941604650, 50005849474 and 50007624003. The first version
of the gate classifier keyed on `cancelled` and so never fired. PR #1439's own run
(50100147437, 2026-12-17 16:23, abandoned after 15m02s, 0 steps) exposed it. The
gate now looks up the step count for both labels. `bin/bsd-probe-retry.sh` reads the
jobs API, so `cancelled` is correct there.

### Root cause: macOS arm64 capacity (GitHub-side)

The abandoned job on PR #1439 (run 50100147437, job 154469438938) carries two check-run
annotations, read via `gh api repos/{owner}/{repo}/check-runs/<job-id>/annotations`:

- `failure`: *The job was not acquired by Runner of type hosted even after multiple attempts*
- `notice`: *Due to capacity constraints, jobs targeting macOS arm64 runners may
  experience longer queue times.*

`macos-latest` maps to the macOS 26 **arm64** image (actions/runner-images README, 2026-12-17).
The operator reported that no bsd-probe passed on that pool after about 07:45 UTC on
2026-12-17. In this window, PR #1439's later run (50105228462, 16:4x UTC) did get an arm64
runner and passed, so the outage was heavy but not total. The fix moves the job to
`macos-15-intel`, which the same README lists as the standard macOS 15 **x64** label. The
probe tests the BSD userland, which is identical on x64. The job stays **blocking**.

## Change under measurement

- `bsd-probe` `runs-on: macos-latest` (arm64) → `macos-15-intel` (x64). Still blocking.
- `merge-gate` still refuses a cancellation. It now names it as a missing runner and
  prints `gh run rerun <id> --failed`.
- `.github/workflows/bsd-probe-retry.yml` → `bin/bsd-probe-retry.sh` re-runs a run
  whose only red is a 0-step bsd-probe cancellation, **once** (from attempt 1). One
  because the re-run uses `GITHUB_TOKEN`, and whether its completion fires
  `workflow_run` again is unverified. Record that on the first live firing (does an
  attempt-2 completion produce a bsd-probe-retry run?) before raising the bound.
- It runs from the default branch, so it is live only after merge. Its first real
  firing is the end-to-end proof, and it belongs in the table below.

### A `GITHUB_TOKEN` re-run does fire `workflow_run` (measured 2026-12-30)

Attempt 2 of each run below was started by `github-actions[bot]`, that is, by the
retry workflow. Its completion fired the retry workflow again, which stopped at the
old bound of 2:

| CI run      | Attempt 2 ended (UTC) | Retry run it fired |
| ----------- | --------------------- | ------------------ |
| 52376253919 | 2026-12-28 20:42:49   | 52381622425        |
| 52381131189 | 2026-12-28 21:11:10   | 52386426640        |
| 52345726544 | 2026-12-28 17:48:36   | 52351239225        |

So retries chain. #1851 therefore raised the bound to 3 and made it count the attempts
of a run that lost the job, not the attempt number: two automatic retries, then red.

## After (fill in over ≥ 20 runs after merge)

| Window | Runs | Attempts | No-runner cancelled | Auto-retried | Retry went green | Still red after bound |
| ------ | ---: | -------: | ------------------: | -----------: | ---------------: | --------------------: |
|        |      |          |                     |              |                  |                       |

Verdict criteria: the cancellation **rate** is infrastructure and is not expected to
move on the same pool. With the move to Intel, compare the after-rate against the 18% arm64
baseline. The retry is judged by the **manual re-runs avoided**, that is, auto-retries that
went green. If "still red after bound" stays common on the Intel pool, measure
`macos-26-intel` as the alternative x64 label.
