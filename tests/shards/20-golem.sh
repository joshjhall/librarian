# shellcheck shell=bash
# Golem, worktree, hook and workflow-decision stages (#960, re-balanced #964).
#
# Carries the second-largest stage: golem/worktree helper scripts, 234s after
# #961 fixed the unbounded capture that had it reading as 1175s, and 474s on CI
# by 2026-12-06 — growth, 362 -> 616 tests (#1330, per-fragment table in
# docs/verification/golem-scripts-narrowing-e2e-1330.md). On a narrowed push it
# now runs only the fragments naming a changed path (tests/lib/fragment-select.sh);
# its plugins/-walking checks live in the always-run tree-invariants stage. Grouped by
# area — the golem lifecycle, the PreToolUse hooks, the stop/route decision
# helpers and the release toolchain all exercise the same sandbox machinery in
# tests/lib/golem-sandbox.sh.
#
# `Lint-gate integrity` (54-62s) STAYS HERE, and is not golem-specific. #964
# named it as movable and measured the move: shifting it to 30-scanners would
# have made that shard the critical path and given back most of the win. It is
# parked here for BALANCE. If the shards are ever re-cut, this is the first stage
# to reconsider — but re-measure all three sums before moving it, rather than
# moving it because it reads as out of place here. It is.
#
# NOTE: after #964's move this shard is the narrow critical path (350s against
# 337s and 260s, run 34187725583) — the three are within ~90s, so which one leads
# varies with runner speed. That is the intended end state, not a defect: the
# floor is `Shell portability` in 10-portability, and no partition beats it by
# more than the slack between these sums.
#
# DO NOT MOVE A STAGE OUT OF HERE IF ITS SUITE SOURCES golem-sandbox.sh.
# That sandbox creates and removes git worktrees in the repo under test, and two
# suites doing that against the SAME checkout contend on shared worktree state.
# The symptom is not a failure but a STALL at an arbitrary point — measured on
# pristine main with 13 GB free and healthy load, so it is contention rather
# than resource starvation, and it cost ~1h of wall clock across two lanes.
#
# It presents exactly like the symptom that motivated this whole issue: a job
# cancelled at `timeout-minutes` with nothing having failed. On GitHub Actions
# each matrix leg gets its own runner and checkout so the hazard does not apply,
# but `run-all.sh --shard N` run twice LOCALLY shares one checkout — that is the
# live case. Keeping these stages together makes them sequential, which is what
# makes them safe. tests/validate-shards.sh enforces it. See #961 for the
# unbounded capture that turns the contention into an unrecoverable hang.
#
# SOURCED by tests/run-all.sh (and by tests/validate-shards.sh with a stub
# run_stage), never executed — hence no shebang. Sourcing with a stub run_stage
# is what lets the partition be checked WITHOUT running the suite: the stub
# records each label instead of dispatching it. There is deliberately no
# second spelling of the label to keep in sync — one call site per stage.
#
# Add a stage HERE, not in run-all.sh — and add it to exactly one shard.

run_stage "golem-gate-watch feed snapshot" bash "$SCRIPT_DIR/golem-gate-watch.sh"
run_stage "Lint-gate integrity (resolution + skip reporting)" bash "$SCRIPT_DIR/validate-lint-gates.sh"
run_stage "Skip visibility (step summary + agnix install branches)" bash "$SCRIPT_DIR/validate-skip-visibility.sh"
run_stage "run-all verdict reporting (pipe-safe failure)" bash "$SCRIPT_DIR/validate-run-all-reporting.sh"
run_stage "pre-push pure-delete guard" bash "$SCRIPT_DIR/validate-push-delete-guard.sh"
run_stage "Release toolchain coverage" bash "$SCRIPT_DIR/validate-release.sh"
run_stage "seed-worktree-trust path validation" bash "$SCRIPT_DIR/validate-seed-worktree-trust.sh"
run_stage "golem/worktree helper scripts" bash "$SCRIPT_DIR/validate-golem-scripts.sh"
run_stage "golem tree-walking invariants" bash "$SCRIPT_DIR/validate-golem-tree-invariants.sh"
# Golem tmux targets must be exact (#1417): a bare `-t golem-N` prefix-matches a
# live golem-N… sibling when golem-N is gone, so send-keys can hit the wrong golem.
run_stage "Exact tmux golem targets" bash "$SCRIPT_DIR/lint-tmux-targets.sh"
run_stage "golem-scripts per-fragment selection" bash "$SCRIPT_DIR/validate-fragment-select.sh"
run_stage "journal partial-recovery helper" bash "$SCRIPT_DIR/validate-recover-journal-partials.sh"
run_stage "workflow wall-time stop decision" bash "$SCRIPT_DIR/validate-workflow-wall-timeout.sh"
run_stage "CI-wait stop decision" bash "$SCRIPT_DIR/validate-ci-wait-timeout.sh"
run_stage "CI-wait bounded poll loop" bash "$SCRIPT_DIR/validate-ci-wait.sh"
run_stage "CI-wait ignored checks (tiered CI)" bash "$SCRIPT_DIR/validate-ci-wait-ignore.sh"
run_stage "CI-wait GitLab pipeline waiter" bash "$SCRIPT_DIR/validate-ci-wait-gitlab.sh"
run_stage "bounded waiters (deploy, container, HTTP, command)" bash "$SCRIPT_DIR/validate-waiters.sh"
run_stage "merge-queue rebase-retry + lock" bash "$SCRIPT_DIR/validate-merge-queue.sh"
run_stage "shared threshold-check library units" bash "$SCRIPT_DIR/validate-threshold-check.sh"
run_stage "review convergence stop decision" bash "$SCRIPT_DIR/validate-review-convergence.sh"
run_stage "review dimension engagement measurement" bash "$SCRIPT_DIR/validate-review-engagement.sh"
run_stage "review routing decision" bash "$SCRIPT_DIR/validate-review-route.sh"
run_stage "review scratch dir per run" bash "$SCRIPT_DIR/validate-review-scratch.sh"
run_stage "autonomy-resolver decision table + parity" bash "$SCRIPT_DIR/validate-autonomy-resolve.sh"
run_stage "measure-spawn-prefix accounting" bash "$SCRIPT_DIR/validate-measure-spawn-prefix.sh"
run_stage "delegation-adoption measurement" bash "$SCRIPT_DIR/validate-delegation-adoption.sh"
run_stage "golem-notify Notification hook" bash "$SCRIPT_DIR/validate-golem-notify.sh"
run_stage "golem-event-listener receiver" bash "$SCRIPT_DIR/validate-golem-event-listener.sh"
run_stage "bash-guard PreToolUse hook" bash "$SCRIPT_DIR/validate-bash-guard.sh"
run_stage "bash-guard main-session worktree rule" bash "$SCRIPT_DIR/validate-bash-guard-worktree.sh"
run_stage "worktree-scope PreToolUse hook" bash "$SCRIPT_DIR/validate-worktree-guard.sh"
run_stage "read-scope PreToolUse hook" bash "$SCRIPT_DIR/validate-read-scope-guard.sh"
run_stage "golem-resolve clearing-signal helper" bash "$SCRIPT_DIR/validate-golem-resolve.sh"
run_stage "golem-inbox brokered gate reverse channel" bash "$SCRIPT_DIR/validate-golem-inbox.sh"
run_stage "golem-watch streaming dispatcher" bash "$SCRIPT_DIR/validate-golem-watch.sh"
run_stage "token-cost reconciliation harness" bash "$SCRIPT_DIR/validate-token-report.sh"
# The transcript side of the same question (#788): the gate above covers the
# gateway's "how much", this one the "where did it go". Its subject is four
# transcript-parsing traps, each of which yields a CONFIDENTLY WRONG number
# rather than an error, so every fixture is mutation-verified to fail when its
# guard is removed.
run_stage "token attribution trap fixtures" bash "$SCRIPT_DIR/validate-token-attribute.sh"
run_stage "context-budget session-length signal" bash "$SCRIPT_DIR/validate-context-budget.sh"
run_stage "context-budget check sites + relaunch step" bash "$SCRIPT_DIR/lint-budget-check-sites.sh"
run_stage "handoff-marker read side (fail-open)" bash "$SCRIPT_DIR/validate-handoff-marker.sh"
run_stage "ephemeral-port allocation + retry" bash "$SCRIPT_DIR/validate-free-port.sh"
# The ORDERING of a status-label transition (#636/#921): add first, remove only
# on success, so a failed add can never strip the existing label and leave an
# issue briefly re-selectable by another golem. Its fixtures point at a label
# that does not exist, which is what keeps them discriminating now that #921 has
# created the two that were missing.
run_stage "status-label transition ordering" bash "$SCRIPT_DIR/validate-label-transition.sh"
# The escalation premise checker (#911): an option proposing work that is
# already filed, closed, or ruled out must never reach the operator as offered.
# Its fixtures stub `gh` rather than querying the live backlog, so the closed-hit
# case (#860) stays a fixed reproduction instead of drifting with the tracker.
run_stage "escalation premise checker" bash "$SCRIPT_DIR/validate-premise-check.sh"
# The one gh/glab detector (#1471): every forge-picking script sources
# forge-platform.sh, and a GitHub repo whose PATH holds `gitlab.` must stay on gh
# in all of them — labels and the CI wait can never split across two forges.
run_stage "shared forge platform detector" bash "$SCRIPT_DIR/validate-forge-platform.sh"
# The main-checkout stale index.lock detector (#1193): a ghost lock the
# bindfs mount leaves behind must read stale+identical, and a check that could
# not look must say unavailable, never none. Read-only by assertion.
run_stage "main index.lock stale detector" bash "$SCRIPT_DIR/validate-main-index-lock-check.sh"
run_stage "fuse rename probe" bash "$SCRIPT_DIR/validate-probe-fuse-rename.sh"
