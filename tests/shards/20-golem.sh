# shellcheck shell=bash
# Golem, worktree and hook stages: the golem lifecycle, the PreToolUse guards
# and the token/context tools (#960, re-balanced #964 and #1332).
#
# One stage dominates: golem/worktree helper scripts, 532s of this shard's
# stages in run 50941280588. On a narrowed push it runs only the fragments
# naming a changed path (tests/lib/fragment-select.sh, #1330); its
# plugins/-walking checks live in the always-run tree-invariants stage.
#
# This leg reached 1041s of its 1200s cap (run 50945669159), so #1332 moved the
# delivery and suite-infrastructure stages to 40-delivery. Because the dominant
# stage already sits near the Shell-portability floor, prefer 40-delivery for a
# new gate that is not about golems or hooks. Numbers per run:
# docs/verification/shard-balance-e2e-1332.md.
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

run_stage "seed-worktree-trust path validation" bash "$SCRIPT_DIR/validate-seed-worktree-trust.sh"
run_stage "golem/worktree helper scripts" bash "$SCRIPT_DIR/validate-golem-scripts.sh"
run_stage "golem tree-walking invariants" bash "$SCRIPT_DIR/validate-golem-tree-invariants.sh"
# Golem tmux targets must be exact (#1417): a bare `-t golem-N` prefix-matches a
# live golem-N… sibling when golem-N is gone, so send-keys can hit the wrong golem.
run_stage "Exact tmux golem targets" bash "$SCRIPT_DIR/lint-tmux-targets.sh"
run_stage "golem-scripts per-fragment selection" bash "$SCRIPT_DIR/validate-fragment-select.sh"
run_stage "golem-notify Notification hook" bash "$SCRIPT_DIR/validate-golem-notify.sh"
run_stage "golem-event-listener receiver" bash "$SCRIPT_DIR/validate-golem-event-listener.sh"
run_stage "bash-guard PreToolUse hook" bash "$SCRIPT_DIR/validate-bash-guard.sh"
run_stage "bash-guard main-session worktree rule" bash "$SCRIPT_DIR/validate-bash-guard-worktree.sh"
run_stage "worktree-scope PreToolUse hook" bash "$SCRIPT_DIR/validate-worktree-guard.sh"
run_stage "issue-text PreToolUse hook" bash "$SCRIPT_DIR/validate-issue-text-guard.sh"
run_stage "read-scope PreToolUse hook" bash "$SCRIPT_DIR/validate-read-scope-guard.sh"
run_stage "golem-resolve clearing-signal helper" bash "$SCRIPT_DIR/validate-golem-resolve.sh"
run_stage "golem-inbox brokered gate reverse channel" bash "$SCRIPT_DIR/validate-golem-inbox.sh"
run_stage "golem-watch streaming dispatcher" bash "$SCRIPT_DIR/validate-golem-watch.sh"
run_stage "token-cost reconciliation harness" bash "$SCRIPT_DIR/validate-token-report.sh"
# The transcript side of the same question (#788): the gate above covers the
# gateway's "how much", this one the "where did it go". CLI contract only: the
# four transcript-parsing traps, each of which yields a CONFIDENTLY WRONG number
# rather than an error, are pinned in tests/python/test_token_attribute_engine.py.
run_stage "token attribution CLI contract" bash "$SCRIPT_DIR/validate-token-attribute.sh"
run_stage "measure-spawn-prefix accounting" bash "$SCRIPT_DIR/validate-measure-spawn-prefix.sh"
run_stage "delegation-adoption measurement" bash "$SCRIPT_DIR/validate-delegation-adoption.sh"
run_stage "context-budget session-length signal" bash "$SCRIPT_DIR/validate-context-budget.sh"
run_stage "context-budget check sites + relaunch step" bash "$SCRIPT_DIR/lint-budget-check-sites.sh"
run_stage "handoff-marker read side (fail-open)" bash "$SCRIPT_DIR/validate-handoff-marker.sh"
# One file per handoff row (#1662): two branches that each record one must merge
# without a conflict.
run_stage "handoff R rows (one file each)" bash "$SCRIPT_DIR/validate-handoff-r.sh"
# The main-checkout stale index.lock detector (#1193): a ghost lock the
# bindfs mount leaves behind must read stale+identical, and a check that could
# not look must say unavailable, never none. Read-only by assertion.
run_stage "main index.lock stale detector" bash "$SCRIPT_DIR/validate-main-index-lock-check.sh"
run_stage "fuse rename probe" bash "$SCRIPT_DIR/validate-probe-fuse-rename.sh"
