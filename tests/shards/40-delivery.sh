# shellcheck shell=bash
#
# Delivery and suite-infrastructure stages (#1332): the CI waiters, merge queue,
# pre-review gates and review/stop decisions, label/forge helpers and release toolchain, plus the
# gates over the test runner itself (skip visibility, narrowing, tiers,
# --parallel, bounded_run). Lint-gate integrity moved to 50-lint-parity (#1772).
#
# Split out of 20-golem and 30-scanners because 20-golem had reached 1041s of
# its 1200s cap. Evidence: docs/verification/shard-balance-e2e-1332.md.
#
# Never put a suite that sources tests/lib/golem-sandbox.sh here: those stay
# together in 20-golem (validate-shards.sh enforces it), because `--parallel`
# runs every shard against one checkout.
#
# SOURCED by tests/run-all.sh (and by tests/validate-shards.sh with a stub
# run_stage), never executed — hence no shebang.
#
# Add a stage HERE, not in run-all.sh — and add it to exactly one shard.

# A golem stage by theme, here for BALANCE (37s in run 50941280588): 20-golem is
# already at the floor without it. It does not source golem-sandbox.sh.
run_stage "golem-gate-watch feed snapshot" bash "$SCRIPT_DIR/golem-gate-watch.sh"
run_stage "Skip visibility (step summary + agnix install branches)" bash "$SCRIPT_DIR/validate-skip-visibility.sh"
run_stage "run-all verdict reporting (pipe-safe failure)" bash "$SCRIPT_DIR/validate-run-all-reporting.sh"
run_stage "pre-push pure-delete guard" bash "$SCRIPT_DIR/validate-push-delete-guard.sh"
run_stage "Release toolchain coverage" bash "$SCRIPT_DIR/validate-release.sh"
run_stage "journal partial-recovery helper" bash "$SCRIPT_DIR/validate-recover-journal-partials.sh"
run_stage "workflow wall-time stop decision" bash "$SCRIPT_DIR/validate-workflow-wall-timeout.sh"
run_stage "CI-wait stop decision" bash "$SCRIPT_DIR/validate-ci-wait-timeout.sh"
run_stage "CI-wait bounded poll loop" bash "$SCRIPT_DIR/validate-ci-wait.sh"
run_stage "CI-wait ignored checks (tiered CI)" bash "$SCRIPT_DIR/validate-ci-wait-ignore.sh"
run_stage "CI-wait GitLab pipeline waiter" bash "$SCRIPT_DIR/validate-ci-wait-gitlab.sh"
run_stage "bounded waiters (deploy, container, HTTP, command)" bash "$SCRIPT_DIR/validate-waiters.sh"
run_stage "merge-queue rebase-retry + lock" bash "$SCRIPT_DIR/validate-merge-queue.sh"
run_stage "shared threshold-check library units" bash "$SCRIPT_DIR/validate-threshold-check.sh"
run_stage "pre-review-gates scan categories + skip policy" bash "$SCRIPT_DIR/validate-pre-review-gates.sh"
run_stage "review convergence stop decision" bash "$SCRIPT_DIR/validate-review-convergence.sh"
run_stage "review dimension engagement measurement" bash "$SCRIPT_DIR/validate-review-engagement.sh"
run_stage "review result saved from the host record" bash "$SCRIPT_DIR/validate-review-result.sh"
run_stage "review routing decision" bash "$SCRIPT_DIR/validate-review-route.sh"
run_stage "review scratch dir per run" bash "$SCRIPT_DIR/validate-review-scratch.sh"
run_stage "autonomy-resolver decision table + parity" bash "$SCRIPT_DIR/validate-autonomy-resolve.sh"
run_stage "librarian.toml loader: precedence, fail-loud, parity" bash "$SCRIPT_DIR/validate-librarian-config.sh"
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

# Test tiers (#1331): tests/lib/tier.sh resolution, that each tiered gate's SMOKE
# subset still fires on a defect seeded in a changed file, and the weekly
# regression-tier.yml's run/report logic (bin/regression-tier.sh).
run_stage "Test tiers (smoke/full + weekly regression tier)" bash "$SCRIPT_DIR/validate-test-tiers.sh"
# The BEHAVIOR of bounded_run, not just the byte-sync of its two copies (#961).
# `bounded-run.sh copy sync` (still in 10-portability) pins that the copies match
# and depend on no GNU coreutils; neither is a claim that the bound works. That
# gap is what let a bound that had stopped bounding the CAPTURE sit unnoticed
# until it cost a 15-minute CI stall. The two are now in different shards — they
# check different things and neither depends on the other's outcome.
run_stage "bounded_run behavior (capture bound)" bash "$SCRIPT_DIR/validate-bounded-run.sh"
# The narrowed + parallel pre-push hook (#1020): the stage selection
# (tests/lib/narrow.sh), the --parallel shard runner sliced out of run-all.sh,
# and the bin/prepush-quality-gates.sh wrapper that turns git's pre-push stdin
# into a change list. None sources golem-sandbox.sh.
run_stage "pre-push stage narrowing" bash "$SCRIPT_DIR/validate-prepush-narrowing.sh"
run_stage "run-all --parallel shard runner" bash "$SCRIPT_DIR/validate-run-all-parallel.sh"
run_stage "pre-push quality-gates wrapper" bash "$SCRIPT_DIR/validate-prepush-quality-gates.sh"
# How many of those hooks may run a suite at once on one host (#1604). ~10s.
run_stage "pre-push slots" bash "$SCRIPT_DIR/validate-prepush-slots.sh"
# The record that wrapper leaves for CI after a green run (#1606).
run_stage "pre-push pass record" bash "$SCRIPT_DIR/validate-prepush-record.sh"
# The CI-side twin of the pre-push narrowing (#1329): bin/ci-select.sh decides a
# PR run's full/narrowed mode from the merge-base range via narrow.sh. ~1s.
run_stage "CI run selection" bash "$SCRIPT_DIR/validate-ci-select.sh"
# Where a repo says that it tiers its CI (#1388): the reader under the next stages. ~5s.
run_stage "CI tiering settings" bash "$SCRIPT_DIR/validate-ci-tiering.sh"
# Its merge-queue half: plugins/workflow/scripts/ci-full-run.sh, the full run the
# ship merge step requires on the merge head.
run_stage "CI full run for the merge head" bash "$SCRIPT_DIR/validate-ci-full-run.sh"
run_stage "CI full run: waiting for an automatic retry" bash "$SCRIPT_DIR/validate-ci-full-run-retry.sh"
# That wait predicts what bin/bsd-probe-retry.sh does: the same jobs, fed to both
# scripts, must get the same answer (#1814).
run_stage "CI auto-retry predicate parity" bash "$SCRIPT_DIR/validate-ci-retry-parity.sh"
# The other half of the same step (#1603): CI and the review run concurrently, so
# merge-ready.sh checks that both passed on the exact head being merged. ~1s.
run_stage "merge readiness on the exact head" bash "$SCRIPT_DIR/validate-merge-ready.sh"
# Which PRs a human must merge (#1387): merge-policy.sh, which merge-ready.sh and
# `merge-queue.sh arm` ask, and the merge-policy-drift.sh warning. ~10s.
run_stage "human-merge paths" bash "$SCRIPT_DIR/validate-merge-policy.sh"
# How work may reach the default branch, and how a PR is merged (#1386):
# delivery-policy.sh, and that each delivery and merge site asks it. ~5s.
run_stage "delivery routes and merge method" bash "$SCRIPT_DIR/validate-delivery-policy.sh"
# The orchestrate train is the other merge path (#1616): review-scratch.sh evidence
# finds the golem's last review cycle, and the protocol runs merge-ready.sh on the
# exact head before every train merge. ~1s.
run_stage "orchestrate train merge gate" bash "$SCRIPT_DIR/validate-train-merge.sh"
# After the merge (#1638): prune-remote-branch.sh deletes the branch and its
# refs/prepush/ record, and never fails a landed merge. ~1s.
run_stage "post-merge remote prune" bash "$SCRIPT_DIR/validate-prune-remote-branch.sh"
# The only writer of the orchestrate plan (#1647): the tracks.sh wrapper contract,
# and that no workflow doc shows another way to write tracks.json. ~2s.
run_stage "tracks.json single writer" bash "$SCRIPT_DIR/validate-tracks.sh"

# The lane.sh wrapper contract, and one refill that drives the real sibling
# scripts against stub gh, tmux and claude (#1777). ~5s.
run_stage "lane.sh check, refill and watch" bash "$SCRIPT_DIR/validate-lane.sh"

# release.yml, which otherwise only a pushed tag exercises (#1066): it must run the
# suite as ci.yml does, and its publish steps run here against stub cosign and gh. ~5s.
run_stage "release workflow (suite parity + publish path)" bash "$SCRIPT_DIR/validate-release-workflow.sh"

# Every plugin python3 launch passes -I (#1784): a source scan, plus each exec
# shim run against a planted sitecustomize.py. ~10s.
run_stage "Isolated python3 launches in plugins" bash "$SCRIPT_DIR/lint-python-isolation.sh"
