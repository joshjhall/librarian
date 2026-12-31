# ci-full-run.sh: cancelling an in-flight narrowed run (#1860)

Live evidence for the change in PR #1894. The cases that need a race, a refusal or
a slow cancel are covered by the stubbed tests in
`tests/validate-ci-full-run/35-cancel-narrowed.sh`.

## 1. An in-flight full run is joined, not cancelled: VERIFIED (live)

PR #1894 changes `tests/lib/`, so `select` picked `mode=full` for its first run,
52897828840. The script was started right after `gh pr create`:

```text
03:59:28  script started
03:59:38  ci-full-run: joining in-flight run 52897828840 (attempt 1)
```

At 04:00:15 all five legs were running and named `full`, and the run was still on
attempt 1.

## 2. An in-flight narrowed run is cancelled and re-run full

Measured on the PR that adds this file. It changes only documentation, so its own
first run is not full.
