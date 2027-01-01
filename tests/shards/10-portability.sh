# shellcheck shell=bash
# Shell portability and the small language-level gates, plus the CI waiters and
# the check-repo-baseline fixtures (#960, re-balanced #964, #1332 and #1862).
#
# `Shell portability` used to be this whole leg. #1861 cut it to about 70s, so
# #1862 filled the leg with stages from 30-scanners and 40-delivery. It is a full
# leg again: measure all the leg sums within one run before adding to it. Per-run
# numbers: docs/verification/shard-balance-e2e-1862.md.
#
# The other language-level gates (shellcheck, the bash<->python differential,
# python-port parity) live in 50-lint-parity (#1772).
#
# TIERED (#1331): on a narrowed pre-push the stage runs its SMOKE subset
# (changed scripts + canaries + every negative fixture; see tests/lib/tier.sh),
# seconds instead of the full sweep. A narrowed PR leg under CI tiering (#1329)
# runs smoke too, but every merge head, main and tag runs in full. Those runs
# bound merge latency, so the balance matters there. The full sweep also runs
# weekly in .github/workflows/regression-tier.yml.
#
# SOURCED by tests/run-all.sh (and by tests/validate-shards.sh with a stub
# run_stage), never executed — hence no shebang. Sourcing with a stub run_stage
# is what lets the partition be checked WITHOUT running the suite: the stub
# records each label instead of dispatching it. There is deliberately no
# second spelling of the label to keep in sync — one call site per stage.
#
# Add a stage HERE, not in run-all.sh — and add it to exactly one shard.

run_stage "Action pin format" bash "$SCRIPT_DIR/lint-action-pins.sh"
# merge-gate composition (#947). Sits beside the action-pin gate because it is
# the other structural reader of .github/workflows/ci.yml, not because it is
# about portability. merge-gate is the single required branch-protection check,
# so nothing else in the suite notices if bsd-probe falls back out of its
# `needs:` — every shard would stay green while the gate stopped gating.
run_stage "merge-gate composition" bash "$SCRIPT_DIR/validate-merge-gate.sh"
run_stage "Shell portability (bash 3.2 clean)" bash "$SCRIPT_DIR/lint-shell-portability.sh"
# Regex-dialect probe (#684). Here it asserts only the POSIX baseline — the
# spellings #679 migrated TO — which must hold on every host; its word-boundary
# rows are informational and never fail. The answer it exists to produce comes
# from the macOS `bsd-probe` job in ci.yml, since this host is GNU. Run
# locally too so the probe cannot rot unnoticed between macOS runs.
run_stage "Regex dialect probe (POSIX baseline)" bash "$SCRIPT_DIR/probe-bsd-regex.sh"
# ...and the probe's own reporting logic. Running the probe above exercises only
# its SUPPORTED/require-pass paths on a GNU host; this forces the UNSUPPORTED,
# ERROR and require-FAIL branches, which are the ones carrying the signal.
run_stage "Regex-probe reporting integrity" bash "$SCRIPT_DIR/validate-regex-probe.sh"
# An aborted suite must not exit 0 on bash 3.2 (#1942). The 3.2 cases skip here and run
# in the same macOS job.
run_stage "Harness exit verdict" bash "$SCRIPT_DIR/validate-harness-exit.sh"
run_stage "command under set -e (bash 3.2)" bash "$SCRIPT_DIR/validate-command-errexit.sh"
run_stage "Source-level category-slug parity" bash "$SCRIPT_DIR/validate-scanner-category-parity.sh"
run_stage "Python lint + format (ruff)" bash "$SCRIPT_DIR/lint-python.sh"
# Ratchet: every non-port plugin .py has a tests/python/ module unless baselined
# (#1409). git ls-files + a few greps, ~1s.
run_stage "Python tools have pytest modules (ratchet)" bash "$SCRIPT_DIR/lint-python-unit-tests.sh"
run_stage "Spell check (typos)" bash "$SCRIPT_DIR/lint-typos.sh"
run_stage "bounded-run.sh copy sync" bash "$SCRIPT_DIR/lint-bounded-run-sync.sh"

# Here for BALANCE, not by theme (#1862): the CI and deploy waiters, from 40-delivery.
run_stage "CI-wait stop decision" bash "$SCRIPT_DIR/validate-ci-wait-timeout.sh"
run_stage "CI-wait bounded poll loop" bash "$SCRIPT_DIR/validate-ci-wait.sh"
run_stage "CI-wait ignored checks (tiered CI)" bash "$SCRIPT_DIR/validate-ci-wait-ignore.sh"
run_stage "CI-wait GitLab pipeline waiter" bash "$SCRIPT_DIR/validate-ci-wait-gitlab.sh"
run_stage "bounded waiters (deploy, container, HTTP, command)" bash "$SCRIPT_DIR/validate-waiters.sh"
# ...and the check-repo-baseline fixtures, from 30-scanners. Keep the three together.
run_stage "check-repo-baseline detector fixtures" bash "$SCRIPT_DIR/validate-repo-baseline-detectors.sh"
run_stage "check-repo-baseline test-selector rules" bash "$SCRIPT_DIR/validate-repo-baseline-selector.sh"
run_stage "check-repo-baseline hook-entry and CI-config rules" bash "$SCRIPT_DIR/validate-repo-baseline-ci-hook-rules.sh"
