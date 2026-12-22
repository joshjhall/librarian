# shellcheck shell=bash
# The Shell-portability shard: one indivisible stage, and whatever fits beside
# it (#960, re-balanced #964 and #1332).
#
# THIS SHARD IS SIZED BY ITS FLOOR, NOT BY A THEME. `Shell portability` cannot
# be subdivided and is essentially the whole leg (554s of 557s in run
# 50941280588), so no arrangement of the shards finishes sooner than that one
# stage. The bound is STRUCTURAL, not a number: on near-identical code the stage
# read 464s, 554s and 704s in three same-day runs, because each leg gets its own
# runner. Pair a stage time only with a leg total from the same run. Per-run
# numbers: docs/verification/shard-balance-e2e-1332.md.
#
# The other language-level gates (shellcheck, the bash<->python differential,
# python-port parity) live in 30-scanners for balance, not theme (#964).
#
# TIERED (#1331): on a narrowed pre-push the stage runs its SMOKE subset
# (changed scripts + canaries + every negative fixture; see tests/lib/tier.sh),
# seconds instead of the full-sweep times above. A narrowed PR leg under CI
# tiering (#1329) runs smoke too, but the full run of every merge head, main and
# tags still pay the floor above. Those runs bound merge latency, so the balance
# still matters there. The full sweep also runs weekly in
# .github/workflows/regression-tier.yml.
#
# SO: add nothing heavy here. Any other shard is a better home for a new gate
# unless it genuinely needs to sit beside Shell portability.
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
run_stage "Source-level category-slug parity" bash "$SCRIPT_DIR/validate-scanner-category-parity.sh"
run_stage "Python lint + format (ruff)" bash "$SCRIPT_DIR/lint-python.sh"
# Ratchet: every non-port plugin .py has a tests/python/ module unless baselined
# (#1409). git ls-files + a few greps, ~1s.
run_stage "Python tools have pytest modules (ratchet)" bash "$SCRIPT_DIR/lint-python-unit-tests.sh"
run_stage "Spell check (typos)" bash "$SCRIPT_DIR/lint-typos.sh"
run_stage "bounded-run.sh copy sync" bash "$SCRIPT_DIR/lint-bounded-run-sync.sh"
