# shellcheck shell=bash
# Language lint and bash<->python parity stages (#1772): shellcheck, the two
# parity gates, and the gate that checks the lint gates themselves.
#
# Split out of 30-scanners and 40-delivery because 30-scanners was cancelled at
# its 1200s cap twice in a row on slow runners (run 51743142881) with every
# stage passing. The pre-scan differential is more than half of the leg. Measure
# all the leg sums within one run before adding to it. Numbers per run:
# docs/verification/shard-balance-e2e-1862.md.
#
# Never put a suite that sources tests/lib/golem-sandbox.sh here: those stay
# together in 20-golem (validate-shards.sh enforces it), because `--parallel`
# runs every shard against one checkout.
#
# SOURCED by tests/run-all.sh (and by tests/validate-shards.sh with a stub
# run_stage), never executed — hence no shebang.
#
# Add a stage HERE, not in run-all.sh — and add it to exactly one shard.

run_stage "Python-port contract + bash parity" bash "$SCRIPT_DIR/validate-python-ports.sh"
run_stage "Pre-scan bash<->python differential" bash "$SCRIPT_DIR/validate-prescan-differential.sh"
run_stage "Shellcheck (bundled shell scripts)" bash "$SCRIPT_DIR/lint-shellcheck.sh"
run_stage "Shellcheck gate: several files at once" bash "$SCRIPT_DIR/validate-shellcheck-gate.sh"
run_stage "Lint-gate integrity (resolution + skip reporting)" bash "$SCRIPT_DIR/validate-lint-gates.sh"

# No test command can run in the real checkout through an empty sandbox path
# (#1926): a source scan, plus the harness's `cd` guard and git transport limit. ~1s.
run_stage "Sandbox paths refuse to be empty" bash "$SCRIPT_DIR/lint-sandbox-entry.sh"
