---
name: rerun-failed-jobs-keeps-the-narrowed-tier
description: "Under CI tiering, \"Re-run failed jobs\" re-runs only Merge gate and keeps attempt 1's narrowed select output, so it stays red; the full run needs \"Re-run all jobs\""
metadata:
  node_type: memory
  type: feedback
  originSessionId: 785e4813-3408-4c8e-a4cc-1162708fd099
  modified: 2026-12-21T05:18:15.561Z
---

Under CI tiering, a narrowed PR run's only failing job is **Merge gate**. "Re-run
failed jobs" (UI, or `gh run rerun --failed`) re-runs just that job. Every other
job, including `Select CI tier`, is **carried over** from attempt 1 with its old
`started_at` and its `(narrowed)` leg names. So select never sees the new attempt
number, the run is never promoted to full, and Merge gate goes red again. The
attempt counter still increments, so an `attempt >= 2` check reports success
while nothing ran full.

**Why:** Observed 2026-12-20/21 on runs 50686270173, 50700197397 and
50713191681 (PRs #1491, #1494, #1496). Attempt 2 was failed-jobs-only and failed
again. Attempt 3, "Re-run all jobs", re-ran select and produced `(full)` legs.
At the time, the golem and orchestrator `ghu_` app token could not re-run
workflows at all ("Resource not accessible by integration"; the operator granted
that permission on 2026-12-21). So a human did the re-run, and reached for the
failed-jobs button by default. `ci-full-run.sh` re-runs all jobs, so the trap is
in a manual re-run.

**How to apply:** When asking a human to supply a tiered PR's full run, say
**"Re-run all jobs"** explicitly, or give `gh run rerun <id>` with no `--failed`.
To confirm a re-run really went full, read the attempt's jobs
(`gh api …/runs/<id>/attempts/<n>/jobs`): the leg names must say `(full)`, and
select's `started_at` must be newer than attempt 1's. Don't rely on the attempt
count. Related: [[background-task-exit-code-is-the-wrappers]].
