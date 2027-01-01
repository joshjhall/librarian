# shellcheck shell=bash
# Scanner, detector, contract and prose stages (#960, re-balanced #964, #1332,
# #1772 and #1862).
#
# The long tail: the check-* detector fixtures, the skill and agent structural
# gates, the doc/prose budgets and the manifest sync checks. This leg hit its
# 1200s cap on slow runners, so #1772 moved shellcheck and the bash<->python
# parity gates to 50-lint-parity, and #1862 moved the check-repo-baseline fixtures
# to 10-portability.
#
# NO SHARD ABSORBS A HEAVY GATE FOR FREE. Measure all the leg sums within one
# run before adding one, and never compare across runs: each leg gets its own
# runner, and this one's stages took 1.5 times as long on a slow runner as on a
# fast one. Numbers: docs/verification/shard-balance-e2e-1862.md.
#
# SOURCED by tests/run-all.sh (and by tests/validate-shards.sh with a stub
# run_stage), never executed — hence no shebang. Sourcing with a stub run_stage
# is what lets the partition be checked WITHOUT running the suite: the stub
# records each label instead of dispatching it. There is deliberately no
# second spelling of the label to keep in sync — one call site per stage.
#
# Add a stage HERE, not in run-all.sh — and add it to exactly one shard.

if command -v node >/dev/null 2>&1; then
    run_stage "Manifest validation" node "$SCRIPT_DIR/validate-manifests.mjs"
    run_stage "Workflow helper unit tests" node "$SCRIPT_DIR/validate-workflow-helpers.mjs"
else
    # The ONE skip path that does not flow through run_stage, so it needs the
    # step-summary call explicitly (#741). Without it, an absent node would skip
    # these two stages invisibly on the run page while every other skip-if-absent
    # gate reported itself there — the precise asymmetry this change exists to
    # remove, surviving in the one branch that takes a different route to the
    # same outcome.
    printf '[SKIP] Manifest validation — did not run (node not available)\n'
    note_skip_in_step_summary "Manifest validation"
    printf '[SKIP] Workflow helper unit tests — did not run (node not available)\n'
    note_skip_in_step_summary "Workflow helper unit tests"
fi

run_stage "Harness self-test" bash "$SCRIPT_DIR/validate-harness.sh"
run_stage "Skill/agent structural lint" bash "$SCRIPT_DIR/lint-skills-agents.sh"
run_stage "Skill contract validation" bash "$SCRIPT_DIR/validate-contracts.sh"
run_stage "SKILL.md ↔ agent cross-reference integrity" bash "$SCRIPT_DIR/validate-crossrefs.sh"
run_stage "next-issue->ship-issue hand-off ordering" bash "$SCRIPT_DIR/validate-next-issue-handoff.sh"
run_stage "review-harness authority + loud skip" bash "$SCRIPT_DIR/validate-review-authority.sh"
run_stage "status/pr-pending label lifecycle" bash "$SCRIPT_DIR/validate-label-lifecycle.sh"
run_stage "Pre-scan empty/missing-input robustness" bash "$SCRIPT_DIR/validate-prescans.sh"
run_stage "repo-baseline slice contract conformance" bash "$SCRIPT_DIR/validate-repo-baseline-slices.sh"
run_stage "repo-baseline scaffold templates" bash "$SCRIPT_DIR/validate-repo-baseline-templates.sh"
run_stage "repo-baseline test tiers" bash "$SCRIPT_DIR/validate-repo-baseline-test-tiers.sh"
# The template tool pins must agree with the containers build at the pinned
# submodule commit, or the devcontainer's tools fail the rendered repo's own
# version gates (the rendered-repo hooks case in the stage above, in pre-push).
# 77 where the submodule is absent (CI).
run_stage "repo-baseline pins agree with the containers build" bash "$SCRIPT_DIR/lint-containers-tool-pins.sh"
# The half of the check above that needs no submodule, so CI runs it (#1674).
run_stage "devcontainer build args match the tool pins" bash "$SCRIPT_DIR/lint-devcontainer-tool-args.sh"
run_stage "baseline tool-pin reader + CI rumdl install" bash "$SCRIPT_DIR/validate-baseline-tool-pin.sh"
run_stage "containers tool-pin gate behavior" bash "$SCRIPT_DIR/validate-containers-tool-pins.sh"
run_stage "review-lens sizing scanner (growth-aware)" bash "$SCRIPT_DIR/validate-sizing-scanner.sh"
run_stage "plan-lens sizing scanner (projection-aware)" bash "$SCRIPT_DIR/validate-plan-lens.sh"
run_stage "non-lossy split verification" bash "$SCRIPT_DIR/validate-split-verify.sh"
run_stage "codebase-audit issue-template sync" bash "$SCRIPT_DIR/validate-template-sync.sh"
run_stage "audit project-source integrity gate" bash "$SCRIPT_DIR/validate-audit-trust-gate.sh"
run_stage "shared scanner sync" bash "$SCRIPT_DIR/validate-shared-scanner-sync.sh"
run_stage "scanner test-file classification" bash "$SCRIPT_DIR/validate-scanner-classification.sh"
run_stage "check-ai-config detector fixtures" bash "$SCRIPT_DIR/validate-checker-detectors.sh"
run_stage "agnix→TSV normalizer" bash "$SCRIPT_DIR/validate-agnix-normalize.sh"
run_stage "agnix→checker wiring" bash "$SCRIPT_DIR/validate-agnix-checker-wiring.sh"
run_stage "agnix error-free" bash "$SCRIPT_DIR/lint-agnix-clean.sh"
run_stage "agnix gate helper units" bash "$SCRIPT_DIR/validate-agnix-helpers.sh"
run_stage "ship-issue autonomy-level contract" bash "$SCRIPT_DIR/lint-ship-autonomy-contract.sh"
run_stage "check-docs-* detector fixtures" bash "$SCRIPT_DIR/validate-docs-detectors.sh"
run_stage "check-security + check-code-health detector fixtures" bash "$SCRIPT_DIR/validate-source-detectors.sh"
run_stage "OWASP Top 10 coverage map" bash "$SCRIPT_DIR/validate-owasp-coverage.sh"
run_stage "check-lifecycle detector fixtures" bash "$SCRIPT_DIR/validate-lifecycle-detectors.sh"
run_stage "check-decomposition detector fixtures" bash "$SCRIPT_DIR/validate-decomposition-detectors.sh"
run_stage "check-okf-conformance detector fixtures" bash "$SCRIPT_DIR/validate-okf-detectors.sh"
run_stage "audit-memory semantic-pass contract" bash "$SCRIPT_DIR/validate-memory-semantics.sh"
run_stage "okf-author + okf-librarian authoring loop" bash "$SCRIPT_DIR/validate-okf-authoring.sh"
run_stage "okf-migrate migration engine" bash "$SCRIPT_DIR/validate-okf-migrate.sh"
run_stage "dev-core loop-* + drift-detect detector fixtures" bash "$SCRIPT_DIR/validate-loop-detectors.sh"
run_stage "Namespaced slash-command refs" bash "$SCRIPT_DIR/lint-command-refs.sh"
run_stage "READONLY harness wording" bash "$SCRIPT_DIR/lint-readonly-harness.sh"
run_stage "Prose-vs-code env var drift" bash "$SCRIPT_DIR/lint-env-var-drift.sh"
run_stage "Adversarial-review harness refs" bash "$SCRIPT_DIR/lint-harness-refs.sh"
# #681's sibling, one layer down (#973): lint-harness-refs.sh checks that the
# review prose NAMES the harness; this checks that the named path is REACHABLE.
# Eleven sites spelled `~/.claude/…/workflow.js`, which resolves on no tree, and
# the Workflow tool refuses any scriptPath outside the session cwd — so the
# review was skipped on every run and read as a pass. Its R3 resolvability arm
# is what makes this assert truth rather than self-consistency.
run_stage "Harness-path reachability" bash "$SCRIPT_DIR/lint-harness-paths.sh"
run_stage "harness-stage.sh units" bash "$SCRIPT_DIR/validate-harness-stage.sh"
# #1382: in a CONSUMER repo (no `tmp/` ignore rule) the stage must leave
# `git status` clean, or worktree-rm.sh refuses every golem teardown.
run_stage "harness-stage.sh git-ignore" bash "$SCRIPT_DIR/validate-harness-stage-exclude.sh"
# #1405: review-audit ships a byte-identical copy so codebase-audit can stage
# without the `workflow` plugin. ~1s.
run_stage "harness-stage.sh review-audit copy" bash "$SCRIPT_DIR/validate-harness-stage-review-audit.sh"
# The same prose-drift class as the line above (#890): background-work.md named
# ship-issue/ as a consumer while ship-issue referenced it ZERO times, and all
# five measured false-idles happened there. The classifier fix (#954) and the
# registry (#949) both landed; this gate covers whether the skills that START
# background work actually say so.
run_stage "Background-work registration refs" bash "$SCRIPT_DIR/lint-background-work-refs.sh"
# The same prose-drift class, one contract over (#886): KNOWN_ARG_KEYS is the
# authority for the review harness's accepted `args` keys, and six prose copies
# restate it. The #597 runtime guard catches an INVENTED key but is structurally
# blind to a MISSING one, so the subset direction has no other backstop.
run_stage "Review-harness accepted-args-key refs" bash "$SCRIPT_DIR/lint-args-contract-refs.sh"
# Two invariants over the status/* label vocabulary (#921): every label named in
# plugins/**/*.md is declared in some metadata.yml, and no markdown recipe puts
# an add and a remove in ONE call — measured against real gh, that call applies
# the remove and then fails the add, leaving the issue with no status label.
# Offline by construction — a gate that needed `gh` auth would sit on the 77
# sentinel in CI and pre-push alike.
run_stage "Status-label refs + transition shape" bash "$SCRIPT_DIR/lint-status-label-refs.sh"
# No workflow template may hardcode a commit scope (#1243): `fix(review)` is not
# in a scope-restricted repo's enum, so a golem following the skill text had its
# review-fix commit rejected. The behavior suite proves the gate fires.
run_stage "Commit-scope templates" bash "$SCRIPT_DIR/lint-commit-scope-templates.sh"
run_stage "Commit-scope template gate behavior" bash "$SCRIPT_DIR/validate-commit-scope-templates.sh"
run_stage "No publish body or fixed-name scratch in shared host /tmp" bash "$SCRIPT_DIR/lint-shared-tmp-body.sh"
run_stage "Shared-/tmp body gate behavior" bash "$SCRIPT_DIR/validate-shared-tmp-body.sh"
# The instruction files that create or edit issues pass the title and body as
# files, never as shell arguments (#1849).
run_stage "Issue text stays out of shell commands" bash "$SCRIPT_DIR/validate-issue-text-recipes.sh"
run_stage "Commit, PR and comment text stays out of shell commands" bash "$SCRIPT_DIR/validate-message-scan.sh"
# The ONLINE half of that same contract (#938). The gate above is offline by
# construction and therefore blind to the drift that CAUSED #921 — a label deleted
# or renamed in the repo changes nothing under plugins/**. That direction needs
# `gh` auth, so the scan runs on a schedule
# (.github/workflows/label-vocab-reconcile.yml) and only its BEHAVIOR is gated
# here, against a stubbed `gh`. Same gate-vs-meta-gate split as the ai-config
# pre-scan row below; both halves read one parser, bin/lib/label-vocab.sh.
run_stage "status/* vocabulary reconciler behavior" bash "$SCRIPT_DIR/validate-label-vocab-reconcile.sh"
run_stage "Plugin prose budget (ratchet)" bash "$SCRIPT_DIR/lint-prose-budget.sh"
run_stage "Worktree-safe recipes" bash "$SCRIPT_DIR/lint-worktree-recipes.sh"
# No recipe hard-codes origin/main or leaves {base} unquoted (#1928, #1906). ~1s.
run_stage "Base branch recipes" bash "$SCRIPT_DIR/lint-base-branch-recipes.sh"
run_stage "Prose-budget gate behavior" bash "$SCRIPT_DIR/validate-prose-budget.sh"
# The BEHAVIOR of bin/ai-config-prescan.sh, not the scan itself (#907). The scan
# runs on a schedule (.github/workflows/ai-config-prescan.yml) because #551
# deliberately moved that coverage off the per-PR path; registering the scan here
# would reverse that decision. Same gate-vs-meta-gate split as the two rows above.
run_stage "ai-config pre-scan ratchet behavior" bash "$SCRIPT_DIR/validate-ai-config-prescan.sh"
run_stage "Hook no-op silence" bash "$SCRIPT_DIR/lint-hook-silence.sh"
# Steers definition-shaped assertions to assert_file_defines, so the comment
# explaining a setting can never satisfy the test that the setting exists (#830).
run_stage "Definition-shaped assertions" bash "$SCRIPT_DIR/lint-definition-assertions.sh"
# The same silence-reads-as-a-pass family, one layer up: that gate stops a COMMENT
# satisfying an assertion, this one stops a whole SUITE whose failing assertions
# are never collected. A suite that sources harness.sh and drops its trailing
# `generate_report` prints FAIL lines and exits 0, so run_stage renders it [ok]
# (#899) — the shape a suite split is most likely to introduce (#564, #859).
run_stage "Suite verdict reporting" bash "$SCRIPT_DIR/lint-suite-reporting.sh"
# Structural backstop for the extension-dispatch half of that parity (#754). The
# behavioral suites below can only pin the languages their corpus happens to
# contain, and a mutation round showed arms revert INDEPENDENTLY — so this reads
# the source instead, and covers every arm at every site.
run_stage "Scanner extension-dispatch case parity" bash "$SCRIPT_DIR/lint-scanner-case-dispatch.sh"
run_stage "Pre-scan input-shape guard" bash "$SCRIPT_DIR/lint-prescan-input-guard.sh"
# What that guard echoes back must carry no control or invisible character (#1024).
run_stage "Pre-scan echoed-line strip" bash "$SCRIPT_DIR/validate-prescan-strip.sh"

# The evidence-field twin of the guard above, and warranted for the same two
# reasons (#902): truncate_chars is copied byte-identically into 15 files, and
# pre-review-gates.sh carries it with NO .py sibling — so the parity corpus,
# which pairs a .py with its .sh, structurally cannot reach that one.
run_stage "Evidence-field CR strip" bash "$SCRIPT_DIR/lint-evidence-cr-strip.sh"

# Same corpus, same copy-spreads-the-defect argument, one property over: the
# clamp must SAY it cut (#786). Cheap — greps plus a sourced helper per copy,
# ~2s — so it does not disturb the leg balance this shard's header
# warns about. It also pins the #267 byte-faithful exemption, which is the
# boundary on every ceiling in the repo.
run_stage "Truncation markers" bash "$SCRIPT_DIR/lint-truncation-markers.sh"

# The same shape, one predicate over: is_test_file's name arms must match the
# BASENAME, so a DIRECTORY named test_helpers/ can never make real source
# beneath it read as test code. Fixed by hand twice (#568, #836) before anything
# swept the class; byte-identity was the wrong contract for these copies (#836),
# which is what left anchoring unenforced (#866).
run_stage "is_test_file basename anchoring" bash "$SCRIPT_DIR/lint-test-file-anchoring.sh"

# The companion to the stage above: that one pins HOW an extension is spelled in
# bash, this one pins WHICH LANGUAGE it means and that the contract matrix and
# both runtimes agree about it (#622 Phase 0, ADR 0002).
run_stage "Scanner language-table consistency" bash "$SCRIPT_DIR/lint-language-table-sync.sh"
# The same ADR 0002 subset rule, one consumer over (#913). The stage above scans
# the four check-* scanners only, and review-route.sh — which decides whether the
# review fan-out RUNS AT ALL — followed the rule by hand, ungated. Its own gate
# rather than a fifth entry there: that one is shaped around a patterns.{py,sh}
# pair plus a `## Language Support` matrix this file has neither of.
run_stage "review-route.sh extension table" bash "$SCRIPT_DIR/lint-review-route-lang.sh"
# The third consumer of the same ADR 0002 rule (#1073). The two stages above
# cover the executable copies; these two are PROSE tables an LLM reads —
# code-reviewer.md's Step 2 classifier and codebase-audit's orchestration
# protocol — and both were ungated, which is how `.swift` went missing from the
# one copy that decides whether a file is reviewed at all.
run_stage "Prose classifier extension tables" bash "$SCRIPT_DIR/lint-classifier-lang.sh"
# The guard-of-the-guard over the five stages above (#1078). Each builds its
# whole report from an embedded python3 analyzer captured under `set -e`, so an
# analyzer crash aborted the gate BEFORE generate_report — red, but with a bare
# traceback in place of the assertion that names itself. This runs each real gate
# against a crashing python3 stub and asserts the crash surfaces as a named row
# carrying the analyzer's stderr. Placed here, beside its subjects.
#
# COST: it runs each of the five gates TWICE (crash case plus positive control),
# so it is worth about two extra passes of them plus a stub PATH built per case.
# Deliberately stated as a shape rather than a number — measured 2026-09-17 it
# ranged 6s idle to 36s under load (three concurrent sessions, load avg ~7) for
# byte-identical code, so any single figure carried forward here would be wrong
# most of the time. Re-measure all the legs, in one run, before adding another
# heavy gate to this shard — per this shard's header.
run_stage "Analyzer-crash guards on lint gates" bash "$SCRIPT_DIR/validate-analyzer-guards.sh"
run_stage "check-* deterministic coverage tool" bash "$SCRIPT_DIR/validate-patterns-coverage.sh"
run_stage "Coverage-corpus completeness" bash "$SCRIPT_DIR/validate-coverage-corpus.sh"
run_stage "Coverage runner resolution + fail-loud" bash "$SCRIPT_DIR/validate-coverage-runner.sh"
run_stage "Generated workflow.js freshness" bash "$SCRIPT_DIR/lint-workflow-js-generated.sh"
run_stage "Shared workflow.js prelude sync" bash "$SCRIPT_DIR/validate-prelude-sync.sh"
run_stage "Markdown lint (.claude/memory/)" bash "$SCRIPT_DIR/lint-markdown.sh"
run_stage "OKF bundle conformance + health (.claude/memory/)" bash "$SCRIPT_DIR/validate-okf-bundle.sh"
run_stage "OKF bundle gate behavior" bash "$SCRIPT_DIR/validate-okf-bundle-gate.sh"
# The TIME-driven half (memory stale_after). The gate above pins its date so a
# tree's verdict never changes overnight; real-date staleness is reported weekly
# by .github/workflows/memory-staleness.yml, and only its BEHAVIOR is gated here.
run_stage "Memory staleness reporter + clock-free OKF gate" bash "$SCRIPT_DIR/validate-memory-staleness-report.sh"
run_stage "Memory baseline pre-commit guard" bash "$SCRIPT_DIR/validate-check-memory-baselines.sh"

# apt hardening (#983). Two gates over one fix: the lint checks that every
# workflow apt-get is ROUTED through bin/apt-install.sh (the acceptance criterion
# is a property of the workflow files, not of the script), the validate suite
# checks that what they route to actually disables the runner image's bundled
# third-party sources. Both are ~1s.
#
# Here rather than beside lint-action-pins/validate-merge-gate in 10-portability,
# which would be the thematic home as the other structural readers of
# .github/workflows/: that leg was full when these gates were added, and at this
# size neither placement can reorder the matrix.
run_stage "apt hardening (workflow routing)" bash "$SCRIPT_DIR/lint-apt-hardening.sh"
run_stage "apt-install.sh behavior" bash "$SCRIPT_DIR/validate-apt-install.sh"

# Pinned test corpora (#1075). Same two-gate split as the apt pair directly
# above, for the same reason: the lint checks a PROPERTY of the committed files
# (every published measurement cites a manifest SHA), the validate suite checks
# that the fetch script's SHA verification actually works. One gate doing both
# would pass on a tree where the script had been emptied.
#
# BOTH ARE OFFLINE AND CORPUS-INDEPENDENT, which is what lets them live in the
# suite at all (#1075 AC8 — `just test` and pre-push must never fetch). Neither
# may exit 77 for absent corpora: they need none, so keying them on one would
# make them inert, the #538/#571 shape. The 77 sentinel belongs to the
# corpus-CONSUMING gates that #1069/#1071/#1072/#1074 will ship, which key it on
# fetch-corpora.sh's corpora_present helper.
#
# ~1s each, so the leg balance this shard's header warns about is undisturbed.
run_stage "Measurement corpus citations" bash "$SCRIPT_DIR/lint-measurement-citations.sh"
run_stage "fetch-corpora.sh behavior" bash "$SCRIPT_DIR/validate-fetch-corpora.sh"
# .devcontainer/post-create.sh's `.codegraph -> /cache/codegraph` link (#1173):
# the real helper sliced out and driven in a sandbox, since the script itself
# only runs on a container create. ~1s.
run_stage "devcontainer post-create .codegraph link" bash "$SCRIPT_DIR/validate-post-create.sh"
# .gitleaks.toml's prose allowlist (#872), driven through gitleaks' own root
# auto-discovery — the path the pre-commit hook takes. Exits 77 where gitleaks
# is absent (CI does not install it; the hook is local). ~1s.
run_stage "gitleaks config allowlist" bash "$SCRIPT_DIR/validate-gitleaks-config.sh"
# taplo.toml's excludes (#1856). Exits 77 where taplo is absent (CI does not
# install it). <1s.
run_stage "taplo config excludes" bash "$SCRIPT_DIR/validate-taplo-config.sh"

# Python unit tests (#1409): pytest over tests/python/ via the pinned uv path,
# plus the runner's resolution self-tests. Measured locally ~2s with a warm uv
# cache.
run_stage "Python unit tests (pytest)" bash "$SCRIPT_DIR/validate-pytest.sh"
run_stage "Python test-harness pins" bash "$SCRIPT_DIR/validate-python-test-pin.sh"

# bsd-probe no-runner retry (#1431). Pins bin/bsd-probe-retry.sh's guards (a
# 0-step cancellation is retried; a real failure, a cancellation after steps
# ran, another red job, a superseded commit, or a run past its bound of lost
# attempts is not) and its workflow's trust shape. Offline with a stubbed gh, ~1s.
# Its thematic home is 10-portability beside validate-merge-gate, but that leg was
# full when this gate was added.
run_stage "bsd-probe no-runner retry" bash "$SCRIPT_DIR/validate-bsd-probe-retry.sh"

# Here for BALANCE, from 40-delivery (#1862).
# The BEHAVIOR of bounded_run, not just the byte-sync of its two copies (#961).
# `bounded-run.sh copy sync` (still in 10-portability) pins that the copies match
# and depend on no GNU coreutils; neither is a claim that the bound works. That
# gap is what let a bound that had stopped bounding the CAPTURE sit unnoticed
# until it cost a 15-minute CI stall. The two are now in different shards — they
# check different things and neither depends on the other's outcome.
run_stage "bounded_run behavior (capture bound)" bash "$SCRIPT_DIR/validate-bounded-run.sh"
