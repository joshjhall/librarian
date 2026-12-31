# ci-full-run.sh: cancelling an in-flight narrowed run (#1860)

Live evidence for PR #1894. The cases that need a race, a refusal or a slow cancel
are covered by the stubbed tests in
`tests/validate-ci-full-run/35-cancel-narrowed.sh`. All times are UTC on 2026-12-31.

## 1. An in-flight narrowed run is cancelled and re-run full: VERIFIED (live)

PR #1895, when it changed only `plugins/workflow/README.md`, run 52902726379. The
push set `LIBRARIAN_PREPUSH_RECORD=0`, so that CI ran the narrowed legs instead of
reusing the pre-push pass. The script was the one from PR #1894, started right after
the push:

```text
04:38:22  script started
04:38:33  ci-full-run: joining in-flight run 52902726379 (attempt 1)
04:39:13  ci-full-run: run 52902726379 attempt 1 is narrowed, so it cannot pass; cancelled it to re-run it in full
04:39:48  ci-full-run: re-ran run 52902726379 (attempt 1) for 391f8ccb5580628aaacd98f026adb24d2f7881bb
```

**From starting the script to the start of the full attempt: 86 s.** On PR #1859,
before the change, the narrowed attempt alone took about 9.5 min.

| Part of the 86 s | Time |
| --- | ---: |
| Finding the run, and the first poll before any leg was listed | 51 s |
| From the cancel until the attempt completed (its Merge gate still runs) and was re-run | 35 s |

Attempt 2 ran every leg full and passed. The script ended with `result=pass`,
`source=rerun` and `elapsed_s=1124`. About three minutes of that was the full legs
waiting for a runner.

Two more things this run shows:

- **`bsd-probe-retry.yml` did not fire.** The bsd-probe job was cancelled with zero
  steps, which is the shape that workflow looks for. But the run's conclusion was
  `cancelled`, not `failure`, so its job was skipped (04:39:44).
- **The cancelled legs kept their `narrowed` names**, so a later invocation can still
  read the mode of an attempt that this script cancelled.

## 2. An in-flight full run is joined, not cancelled: VERIFIED (live)

PR #1894 changes `tests/lib/`, so `select` picked `mode=full` for its first run,
52897828840. The script was started right after `gh pr create`:

```text
03:59:28  script started
03:59:38  ci-full-run: joining in-flight run 52897828840 (attempt 1)
```

At 04:00:15 all five legs were running and named `full`, and the run was still on
attempt 1. That run was cancelled by hand later, when a review fix replaced its commit.
