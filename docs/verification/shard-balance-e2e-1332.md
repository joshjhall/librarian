# Shard balance after adding `40-delivery` (#1332)

Status: **complete.** Five runs before the move, two after it.

Figures are stage seconds from full, passing CI runs, except where a section says
otherwise. Each leg gets its
own runner, so compare legs within one run, never across two. Job wall clock adds
about 25 s of setup per leg.

## Why a fourth shard

`20-golem`'s job took 1041 s of its 1200 s cap in run 50945669159. Leg sums before
the move:

| Run         | 10-portability | 20-golem | 30-scanners | Spread |
| ----------- | -------------: | -------: | ----------: | -----: |
| 50905144810 |            540 |      874 |         580 |    334 |
| 50918199613 |            550 |      911 |         852 |    361 |
| 50941280588 |            557 |     1016 |         728 |    459 |
| 50945621877 |            708 |     1011 |         584 |    427 |
| 50945669159 |            467 |     1018 |         741 |    551 |

Run 50941280588 totals about 2300 s: about 767 s per leg over three legs, 575 s
over four. Shell portability cannot be split and took 554 s in that run, so four
legs is where the partition meets its floor.

## Measured after the move

Two full runs of commit 19aa964, started together, one from the PR and one by
`workflow_dispatch`:

| Run         | 10-portability | 20-golem | 30-scanners | 40-delivery | Spread |
| ----------- | -------------: | -------: | ----------: | ----------: | -----: |
| 50989742049 |            655 |      482 |         731 |         498 |    249 |
| 50989795375 |            500 |      575 |         631 |         571 |    131 |

`30-scanners` was slowest in both, and not only from runner speed. Averaged over
all seven runs, that split gives 567 / 567 / 609 / 509 s. So the
`pre-review-gates` stage (41-54 s) moved from `30-scanners` to `40-delivery`,
where a ship-issue gate belongs by theme too.

## The final split

Every run's stage times, summed under the final split. No CI run had yet used this
exact split when this was written, so these are re-summed measurements. They leave
out the ~1 s partition check that runs in every shard.

| Run         | 10-portability | 20-golem | 30-scanners | 40-delivery | Spread |
| ----------- | -------------: | -------: | ----------: | ----------: | -----: |
| 50905144810 |            540 |      541 |         452 |         460 |     89 |
| 50918199613 |            549 |      582 |         669 |         511 |    158 |
| 50941280588 |            556 |      597 |         565 |         581 |     41 |
| 50945621877 |            707 |      595 |         455 |         544 |    252 |
| 50945669159 |            466 |      599 |         572 |         587 |    133 |
| 50989742049 |            654 |      482 |         685 |         543 |    203 |
| 50989795375 |            500 |      574 |         576 |         624 |    124 |
| **Mean**    |            567 |      567 |         568 |         550 |     18 |

The averages are within 18 s, but a single run is not within 90 s, because the four
runners differ in speed. Shell portability, one indivisible stage, read between 464 s
and 704 s across these runs. In the two runs of identical code, it read 650 s and
497 s, and Shellcheck read 189 s and 148 s. No partition can remove that.

## Local pre-push runs

Same devcontainer, shared with other sessions. Each row is a single run.

| Run                            | Started (CST)    |  Wall | Slowest shard        | Stages                            |
| ------------------------------ | ---------------- | ----: | -------------------- | --------------------------------- |
| Narrowed, one changed script   | 2026-12-21 23:40 | 222 s | 30-scanners, 214s    | 74 ok, 2 skipped, 90 narrowed out |
| Full fallback, push of 6844b13 | 2026-12-21 23:51 | 407 s | 30-scanners, 406s    | all but 2 skipped, none narrowed  |
| Full fallback, push of 19aa964 | 2026-12-22       | 686 s | 10-portability, 686s | all but 2 skipped, none narrowed  |

The narrowed run is the command the hook issues, run directly:
`tests/run-all.sh --parallel --changed-files <list>`, where the list holds only
`plugins/workflow/scripts/context-budget.sh`. Load average was 8–12.

Both pushes fell back to the full suite because `tests/shards/` changed. In shard
order, the shards took 384 / 393 / 406 / 348 s and 686 / 483 / 600 / 463 s. The
second push also carried #1553 from main. All four shards share one box, so these
sums are not comparable with CI legs.

## Nothing dropped

The stage labels collected from `tests/shards/` before and after the move are the
same 158 labels. `tests/validate-shards.sh` passes, including the new check that
both workflow matrices equal `SHARDS`. With `40-delivery` deleted from `ci.yml`,
that check fails with `< 40-delivery`.

## Per-stage times

`Before` and `Now` are the shard that dispatches the stage; `-` means the stage
printed no time in that run. Recipe: fetch each `Skill/agent quality gates` job log
(`gh api repos/{owner}/{repo}/actions/jobs/<id>/logs`) and read the
`[ok] <stage> … (Ns)` lines.

| Stage                                                   | Before         | Now            | 50941280588 | 50945669159 | 50989742049 | 50989795375 |
| ------------------------------------------------------- | -------------- | -------------- | ----------: | ----------: | ----------: | ----------: |
| Action pin format                                       | 10-portability | 10-portability |           0 |           0 |           0 |           1 |
| merge-gate composition                                  | 10-portability | 10-portability |           0 |           0 |           1 |           0 |
| Shell portability (bash 3.2 clean)                      | 10-portability | 10-portability |         554 |         464 |         650 |         497 |
| Regex dialect probe (POSIX baseline)                    | 10-portability | 10-portability |           0 |           0 |           1 |           0 |
| Regex-probe reporting integrity                         | 10-portability | 10-portability |           0 |           0 |           0 |           0 |
| Source-level category-slug parity                       | 10-portability | 10-portability |           1 |           1 |           1 |           1 |
| Python lint + format (ruff)                             | 10-portability | 10-portability |           0 |           0 |           0 |           0 |
| Python tools have pytest modules (ratchet)              | 10-portability | 10-portability |           0 |           0 |           0 |           1 |
| Spell check (typos)                                     | 10-portability | 10-portability |           1 |           1 |           1 |           0 |
| bounded-run.sh copy sync                                | 10-portability | 10-portability |           0 |           0 |           0 |           0 |
| seed-worktree-trust path validation                     | 20-golem       | 20-golem       |           0 |           0 |           1 |           0 |
| golem/worktree helper scripts                           | 20-golem       | 20-golem       |         532 |         534 |         432 |         513 |
| golem tree-walking invariants                           | 20-golem       | 20-golem       |           0 |           0 |           0 |           0 |
| Exact tmux golem targets                                | 20-golem       | 20-golem       |           3 |           3 |           2 |           3 |
| golem-scripts per-fragment selection                    | 20-golem       | 20-golem       |           6 |           6 |           4 |           5 |
| golem-notify Notification hook                          | 20-golem       | 20-golem       |           7 |           7 |           5 |           7 |
| golem-event-listener receiver                           | 20-golem       | 20-golem       |          12 |          12 |          12 |          13 |
| bash-guard PreToolUse hook                              | 20-golem       | 20-golem       |           5 |           5 |           4 |           4 |
| bash-guard main-session worktree rule                   | 20-golem       | 20-golem       |           7 |           8 |           5 |           6 |
| worktree-scope PreToolUse hook                          | 20-golem       | 20-golem       |           3 |           3 |           2 |           4 |
| read-scope PreToolUse hook                              | 20-golem       | 20-golem       |           3 |           3 |           1 |           2 |
| golem-resolve clearing-signal helper                    | 20-golem       | 20-golem       |           1 |           0 |           1 |           1 |
| golem-inbox brokered gate reverse channel               | 20-golem       | 20-golem       |           3 |           4 |           2 |           4 |
| golem-watch streaming dispatcher                        | 20-golem       | 20-golem       |           2 |           1 |           2 |           1 |
| token-cost reconciliation harness                       | 20-golem       | 20-golem       |           2 |           2 |           1 |           2 |
| token attribution trap fixtures                         | 20-golem       | 20-golem       |           3 |           3 |           2 |           2 |
| measure-spawn-prefix accounting                         | 20-golem       | 20-golem       |           2 |           2 |           2 |           1 |
| delegation-adoption measurement                         | 20-golem       | 20-golem       |           2 |           2 |           1 |           2 |
| context-budget session-length signal                    | 20-golem       | 20-golem       |           2 |           3 |           2 |           2 |
| context-budget check sites + relaunch step              | 20-golem       | 20-golem       |           1 |           0 |           0 |           1 |
| handoff-marker read side (fail-open)                    | 20-golem       | 20-golem       |           0 |           1 |           0 |           0 |
| main index.lock stale detector                          | 20-golem       | 20-golem       |           0 |           0 |           1 |           0 |
| fuse rename probe                                       | 20-golem       | 20-golem       |           1 |           0 |           0 |           1 |
| Manifest validation                                     | 30-scanners    | 30-scanners    |           1 |           1 |           0 |           0 |
| Workflow helper unit tests                              | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           1 |
| Harness self-test                                       | 30-scanners    | 30-scanners    |           0 |           0 |           1 |           0 |
| Skill/agent structural lint                             | 30-scanners    | 30-scanners    |           4 |           4 |           4 |           8 |
| Skill contract validation                               | 30-scanners    | 30-scanners    |           1 |           1 |           2 |           6 |
| SKILL.md ↔ agent cross-reference integrity              | 30-scanners    | 30-scanners    |           1 |           1 |           0 |           1 |
| next-issue->ship-issue hand-off ordering                | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| review-harness authority + loud skip                    | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| status/pr-pending label lifecycle                       | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| Pre-scan empty/missing-input robustness                 | 30-scanners    | 30-scanners    |           1 |           1 |           2 |           1 |
| repo-baseline slice contract conformance                | 30-scanners    | 30-scanners    |           1 |           1 |           0 |           1 |
| repo-baseline scaffold templates                        | 30-scanners    | 30-scanners    |           5 |           5 |           6 |           5 |
| repo-baseline test tiers                                | 30-scanners    | 30-scanners    |           1 |           0 |           1 |           0 |
| repo-baseline pins agree with the containers build      | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| baseline tool-pin reader + CI rumdl install             | 30-scanners    | 30-scanners    |           1 |           1 |           0 |           5 |
| containers tool-pin gate behavior                       | 30-scanners    | 30-scanners    |           1 |           1 |           2 |           1 |
| pre-review-gates scan categories + skip policy          | 30-scanners    | 40-delivery    |          41 |          45 |          45 |          54 |
| review-lens sizing scanner (growth-aware)               | 30-scanners    | 30-scanners    |           2 |           3 |           3 |           3 |
| plan-lens sizing scanner (projection-aware)             | 30-scanners    | 30-scanners    |           4 |           4 |           4 |           3 |
| non-lossy split verification                            | 30-scanners    | 30-scanners    |          25 |          27 |          31 |          25 |
| codebase-audit issue-template sync                      | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           1 |
| audit project-source integrity gate                     | 30-scanners    | 30-scanners    |           0 |           1 |           0 |           0 |
| shared scanner sync                                     | 30-scanners    | 30-scanners    |           1 |           1 |           1 |           1 |
| scanner test-file classification                        | 30-scanners    | 30-scanners    |           2 |           1 |           2 |           1 |
| check-ai-config detector fixtures                       | 30-scanners    | 30-scanners    |           2 |           2 |           2 |           2 |
| agnix→TSV normalizer                                    | 30-scanners    | 30-scanners    |           1 |           1 |           2 |           1 |
| agnix→checker wiring                                    | 30-scanners    | 30-scanners    |           0 |           1 |           0 |           1 |
| agnix error-free                                        | 30-scanners    | 30-scanners    |           1 |           0 |           1 |           0 |
| agnix gate helper units                                 | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| ship-issue autonomy-level contract                      | 30-scanners    | 30-scanners    |           0 |           1 |           0 |           0 |
| check-docs-* detector fixtures                          | 30-scanners    | 30-scanners    |           4 |           3 |           4 |           4 |
| check-security + check-code-health detector fixtures    | 30-scanners    | 30-scanners    |          37 |          37 |          41 |          37 |
| OWASP Top 10 coverage map                               | 30-scanners    | 30-scanners    |           3 |           4 |           4 |           3 |
| check-lifecycle detector fixtures                       | 30-scanners    | 30-scanners    |           4 |           4 |           5 |           4 |
| check-decomposition detector fixtures                   | 30-scanners    | 30-scanners    |           9 |           9 |          10 |           8 |
| check-okf-conformance detector fixtures                 | 30-scanners    | 30-scanners    |          14 |          14 |          17 |          14 |
| audit-memory semantic-pass contract                     | 30-scanners    | 30-scanners    |           0 |           1 |           1 |           0 |
| okf-author + okf-librarian authoring loop               | 30-scanners    | 30-scanners    |           1 |           0 |           1 |           1 |
| okf-migrate migration engine                            | 30-scanners    | 30-scanners    |          17 |          17 |          21 |          17 |
| dev-core loop-* + drift-detect detector fixtures        | 30-scanners    | 30-scanners    |           4 |           5 |           5 |           4 |
| Namespaced slash-command refs                           | 30-scanners    | 30-scanners    |          39 |          39 |          47 |          39 |
| READONLY harness wording                                | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| Prose-vs-code env var drift                             | 30-scanners    | 30-scanners    |           4 |           5 |           6 |           5 |
| Adversarial-review harness refs                         | 30-scanners    | 30-scanners    |           1 |           0 |           0 |           0 |
| Harness-path reachability                               | 30-scanners    | 30-scanners    |           0 |           1 |           1 |           1 |
| harness-stage.sh units                                  | 30-scanners    | 30-scanners    |           2 |           1 |           2 |           1 |
| harness-stage.sh git-ignore                             | 30-scanners    | 30-scanners    |           1 |           1 |           1 |           1 |
| Background-work registration refs                       | 30-scanners    | 30-scanners    |           0 |           1 |           1 |           1 |
| Review-harness accepted-args-key refs                   | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| Status-label refs + transition shape                    | 30-scanners    | 30-scanners    |           1 |           1 |           1 |           1 |
| Commit-scope templates                                  | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| Commit-scope template gate behavior                     | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| No publish body from shared host /tmp                   | 30-scanners    | 30-scanners    |           0 |           1 |           1 |           1 |
| Shared-/tmp body gate behavior                          | 30-scanners    | 30-scanners    |           1 |           0 |           0 |           0 |
| status/* vocabulary reconciler behavior                 | 30-scanners    | 30-scanners    |           2 |           2 |           2 |           2 |
| Plugin prose budget (ratchet)                           | 30-scanners    | 30-scanners    |           0 |           1 |           1 |           1 |
| Worktree-safe recipes                                   | 30-scanners    | 30-scanners    |           1 |           0 |           1 |           0 |
| Prose-budget gate behavior                              | 30-scanners    | 30-scanners    |           2 |           3 |           3 |           3 |
| ai-config pre-scan ratchet behavior                     | 30-scanners    | 30-scanners    |           1 |           1 |           1 |           1 |
| Hook no-op silence                                      | 30-scanners    | 30-scanners    |           1 |           0 |           1 |           0 |
| Definition-shaped assertions                            | 30-scanners    | 30-scanners    |           1 |           2 |           1 |           1 |
| Suite verdict reporting                                 | 30-scanners    | 30-scanners    |           2 |           2 |           2 |           2 |
| Scanner extension-dispatch case parity                  | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| Pre-scan input-shape guard                              | 30-scanners    | 30-scanners    |           1 |           0 |           0 |           1 |
| Evidence-field CR strip                                 | 30-scanners    | 30-scanners    |           0 |           1 |           1 |           0 |
| Truncation markers                                      | 30-scanners    | 30-scanners    |           1 |           0 |           1 |           1 |
| is_test_file basename anchoring                         | 30-scanners    | 30-scanners    |           0 |           1 |           0 |           0 |
| Scanner language-table consistency                      | 30-scanners    | 30-scanners    |           1 |           0 |           1 |           1 |
| review-route.sh extension table                         | 30-scanners    | 30-scanners    |           0 |           1 |           0 |           1 |
| Prose classifier extension tables                       | 30-scanners    | 30-scanners    |           8 |           7 |           9 |           7 |
| Analyzer-crash guards on lint gates                     | 30-scanners    | 30-scanners    |          13 |          13 |          15 |          13 |
| check-* deterministic coverage tool                     | 30-scanners    | 30-scanners    |           0 |           1 |           1 |           0 |
| Coverage-corpus completeness                            | 30-scanners    | 30-scanners    |           1 |           1 |           1 |           1 |
| Coverage runner resolution + fail-loud                  | 30-scanners    | 30-scanners    |           7 |           7 |           8 |           7 |
| Generated workflow.js freshness                         | 30-scanners    | 30-scanners    |           1 |           1 |           2 |           1 |
| Shared workflow.js prelude sync                         | 30-scanners    | 30-scanners    |           1 |           1 |           0 |           1 |
| Markdown lint (.claude/memory/)                         | 30-scanners    | 30-scanners    |           0 |           0 |           1 |           0 |
| OKF bundle conformance + health (.claude/memory/)       | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| OKF bundle gate behavior                                | 30-scanners    | 30-scanners    |           2 |           1 |           2 |           1 |
| Memory staleness reporter + clock-free OKF gate         | 30-scanners    | 30-scanners    |           1 |           2 |           1 |           2 |
| Memory baseline pre-commit guard                        | 30-scanners    | 30-scanners    |           3 |           3 |           3 |           2 |
| Python-port contract + bash parity                      | 30-scanners    | 30-scanners    |          13 |          12 |          16 |          13 |
| Pre-scan bash<->python differential                     | 30-scanners    | 30-scanners    |         134 |         134 |         160 |         131 |
| Shellcheck (bundled shell scripts)                      | 30-scanners    | 30-scanners    |         145 |         148 |         189 |         148 |
| coverage-driver listener start attempt                  | 30-scanners    | 30-scanners    |          18 |          18 |          20 |          18 |
| apt hardening (workflow routing)                        | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| apt-install.sh behavior                                 | 30-scanners    | 30-scanners    |           1 |           0 |           0 |           1 |
| Measurement corpus citations                            | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| fetch-corpora.sh behavior                               | 30-scanners    | 30-scanners    |           3 |           3 |           4 |           3 |
| devcontainer post-create .codegraph link                | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| gitleaks config allowlist                               | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| Python unit tests (pytest)                              | 30-scanners    | 30-scanners    |           4 |           4 |           5 |           4 |
| Python test-harness pins                                | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| bsd-probe no-runner retry                               | 30-scanners    | 30-scanners    |           0 |           0 |           0 |           0 |
| golem-gate-watch feed snapshot                          | 20-golem       | 40-delivery    |          37 |          37 |          35 |          37 |
| Lint-gate integrity (resolution + skip reporting)       | 20-golem       | 40-delivery    |         193 |         193 |         165 |         198 |
| Skip visibility (step summary + agnix install branches) | 20-golem       | 40-delivery    |           3 |           3 |           2 |           2 |
| run-all verdict reporting (pipe-safe failure)           | 20-golem       | 40-delivery    |           0 |           0 |           0 |           1 |
| pre-push pure-delete guard                              | 20-golem       | 40-delivery    |           0 |           0 |           0 |           0 |
| Release toolchain coverage                              | 20-golem       | 40-delivery    |          31 |          30 |          30 |          31 |
| journal partial-recovery helper                         | 20-golem       | 40-delivery    |           0 |           0 |           0 |           0 |
| workflow wall-time stop decision                        | 20-golem       | 40-delivery    |           0 |           0 |           1 |           1 |
| CI-wait stop decision                                   | 20-golem       | 40-delivery    |           1 |           1 |           0 |           0 |
| CI-wait bounded poll loop                               | 20-golem       | 40-delivery    |          52 |          52 |          47 |          54 |
| CI-wait ignored checks (tiered CI)                      | 20-golem       | 40-delivery    |           3 |           4 |           3 |           4 |
| CI-wait GitLab pipeline waiter                          | 20-golem       | 40-delivery    |           9 |           9 |           8 |           9 |
| bounded waiters (deploy, container, HTTP, command)      | 20-golem       | 40-delivery    |          35 |          36 |          33 |          37 |
| merge-queue rebase-retry + lock                         | 20-golem       | 40-delivery    |          29 |          29 |          26 |          30 |
| shared threshold-check library units                    | 20-golem       | 40-delivery    |           0 |           0 |           0 |           0 |
| review convergence stop decision                        | 20-golem       | 40-delivery    |          14 |          13 |          12 |          13 |
| review dimension engagement measurement                 | 20-golem       | 40-delivery    |           1 |           1 |           1 |           2 |
| review routing decision                                 | 20-golem       | 40-delivery    |           1 |           1 |           1 |           1 |
| review scratch dir per run                              | 20-golem       | 40-delivery    |           1 |           1 |           0 |           0 |
| autonomy-resolver decision table + parity               | 20-golem       | 40-delivery    |           1 |           1 |           1 |           2 |
| ephemeral-port allocation + retry                       | 20-golem       | 40-delivery    |           2 |           1 |           2 |           1 |
| status-label transition ordering                        | 20-golem       | 40-delivery    |           0 |           1 |           0 |           1 |
| escalation premise checker                              | 20-golem       | 40-delivery    |           3 |           2 |           2 |           2 |
| shared forge platform detector                          | 20-golem       | 40-delivery    |           2 |           3 |           3 |           3 |
| Test tiers (smoke/full + weekly regression tier)        | 30-scanners    | 40-delivery    |          26 |          26 |          26 |          32 |
| bounded_run behavior (capture bound)                    | 30-scanners    | 40-delivery    |          46 |          47 |          48 |          49 |
| pre-push stage narrowing                                | 30-scanners    | 40-delivery    |          42 |          43 |          43 |          51 |
| run-all --parallel shard runner                         | 30-scanners    | 40-delivery    |           2 |           2 |           3 |           2 |
| pre-push quality-gates wrapper                          | 30-scanners    | 40-delivery    |           1 |           1 |           1 |           1 |
| CI run selection                                        | 30-scanners    | 40-delivery    |           1 |           1 |           1 |           1 |
| CI full run for the merge head                          | 30-scanners    | 40-delivery    |           4 |           4 |           4 |           5 |
