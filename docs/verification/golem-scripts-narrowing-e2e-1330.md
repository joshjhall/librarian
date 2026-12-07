# Per-fragment selection for validate-golem-scripts — measurements (#1330)

Measured 2026-12-07 on one devcontainer, all runs in one session, run one after
another (the golem sandbox mutates worktrees, so nothing ran concurrently with
a golem-scripts run). Absolute times are host-dependent; compare within this
file only.

## Why the stage was always-run

Exactly one line in the suite's footprint matched `tests/lib/narrow.sh`'s
`_NARROW_WALK_RE`: the `find "$plugins"` in
`tests/golem-scripts/30-config-repo-root.sh`'s
`test_no_hand_built_status_dir_join`. Three more tests also scanned `plugins/`
without matching the regex — the "listed nowhere but config.sh" half of the
git-env scrub single-source test (30), and the two golem-work doc scans (95).
All four moved to `tests/validate-golem-tree-invariants.sh`, which stays
always-run and takes 0–1 s.

## AC: pre-push wall time for a one-script push

The same command before and after:
`tests/run-all.sh --parallel --changed-files <list>`, where the list holds only
`plugins/workflow/scripts/golem-launch.sh`.

| | wall | golem helper stage | stage classification | fragments |
| ------ | ----- | ------------------ | --------------------------- | --------- |
| before | 263 s | 240 s (618 tests) | `always-run: walks the tree` | 31 of 31 |
| after  | 150 s | 111 s | `covers: …/golem-launch.sh` | 7 of 31 |

`golem-launch.sh` is a heavy case: it maps to `20-worktree-new.sh` through a
sandbox helper, and that one fragment is 84 s of the 111 s. A push touching
`tracks-runbook.sh` selects 1 fragment (5 s), and `golem-work.sh` selects 3
(about 10 s). A push touching no golem script no longer runs the stage at all.

## AC: full run unchanged

`tests/validate-golem-scripts.sh` with no `PREPUSH_CHANGED_FILES`: 616 tests,
0 failed, 6 skipped, exit 0, 241 s. Before the change it was 618. That is 3
tests moved to the tree-invariants gate (4 tests there, one of them split out of
a 30-config test) and 1 test added: the golem-work usage assertions, split out
of a moved doc scan. Fragment order and the `generate_report` tail are
unchanged (`tests/lint-suite-reporting.sh` green).

## AC: why 234 s became 474 s

Per-fragment times come from running the suite once per fragment, with
`PREPUSH_CHANGED_FILES` set to that fragment's own path. That selects exactly the
one fragment, plus the two suite-level tests (git prerequisite and wiring
guard). The 31 times add up to 299 s against 241 s for one full run. The
difference is 31 sandbox setups.

| fragment | s | tests |
| ---------------------------------- | -: | ----: |
| 20-worktree-new.sh | 84 | 32 |
| 88-handoff-relaunch.sh | 43 | 32 |
| 100-mode-check.sh | 33 | 34 |
| 70-status-checkpoint.sh | 17 | 37 |
| 48-worktree-rm-post-remove-hook.sh | 12 | 16 |
| 44-worktree-rm-rename-bound.sh | 11 | 8 |
| 12-launch-auth.sh | 9 | 27 |
| 60-status.sh | 8 | 17 |
| 13 / 14-launch-* | 7 each | 10 / 5 |
| the other 21 | 1–6 each | — |

The answer is **mostly growth**. The 234 s figure dates from `c9424aa`
(2026-09-08, #964). At that commit the suite had **14 fragments and 362
dispatched tests**. Today it has **31 fragments and 616 tests**: 1.7× the tests,
and 1.7 × 234 ≈ 398 s. The 17 fragments added since then account for 251 tests
and about 121 s of the per-fragment sum.

Two fragments stand out:

- `20-worktree-new.sh` (84 s) already existed at `c9424aa`.
- `88-handoff-relaunch.sh` (43 s) was added in #1112.

Locally the stage takes the same time as before this change (240 s → 241 s).
CI's 474 s is that growth plus slower runners. CI-vs-local ratios swing ±30%
between runs (CLAUDE.md § shards), so this file does not compare against CI.
