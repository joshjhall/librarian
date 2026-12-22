# shellcheck shell=bash
# workflow Python tools DRIVERS — python coverage invocations (issue #779).
#
# The `coverage run` driver blocks for the shipped Python tools that are not
# named patterns.py, and so are not reached by the glob-driven loop in
# tests/coverage-python.sh:
#
#   ship-issue/sizing.py             the review-lens size scanner
#   ship-issue/plan-lens.py          the plan-lens projection scanner (#756)
#   ship-issue/split-verify.py       proves a decomposition lost nothing
#
# The scripts/ tools were RETIRED from here (#1409, #1413, #1414): their coverage
# now comes from their pytest modules under tests/python/, uploaded under the
# Codecov `python-unit` flag. Epic #1408's children retire the rest the same way
# as their modules land.
#
# WHY THIS FILE EXISTS. #748 added these drivers straight into the entry point,
# which had declared itself a THIN ENTRY POINT under the #564 split-suite
# contract — so the file grew past its shell budget while quoting the convention
# it was breaking. The fixtures went into a fragment; the ~370 lines of drivers
# did not. This is the other half of that move.
#
# THIS FRAGMENT IS SOURCED IN A DIFFERENT PHASE THAN THE FIXTURE FRAGMENTS, and
# that is the reason it is sourced from its own list rather than appended to the
# `10-…80-` one. Those build fixtures and must run BEFORE the glob driver loop;
# these are drivers and must run AFTER it, once COVERAGE_FILE is exported and the
# ports have been driven. Two phases, two source points — appending this file to
# the fixture list would run every invocation below before COVERAGE_FILE was set,
# scattering the data files outside WORKDIR where `combine` never sees them.
#
# Consumed from the entry point, which establishes ALL of these first:
#   WORKDIR / PLUGINS_DIR   paths
#   run_coverage            the resolved coverage runner (function, not a string)
#   run_count               the tally the final [ok] line reports
# plus the fixture path-list variables that tests/python-corpus/80-workflow-tools.sh
# exports. Under `set -u` an ordering mistake surfaces immediately as an unbound
# variable rather than as a silently smaller measurement.
#
# NOTE: nothing here asserts — coverage-python.sh is a Codecov driver, not a test
# suite. The behavioural gates for these tools are tests/validate-sizing-scanner.sh,
# tests/validate-plan-lens.sh and tests/validate-split-verify.sh.
#
# tests/validate-coverage-corpus.sh's test_declared_tools_have_drivers searches
# THIS FILE as well as the entry point — a declared tool whose driver block is
# deleted from here must still fail that gate (#779 AC3, verified by mutation).

# --- The non-patterns.py workflow tools (#748) -------------------------------
# Each is declared in NON_PATTERNS_TOOLS above and driven here. Neither of the
# first two is file-list shaped in the way the glob loop assumes, which is
# exactly why they fell out of that loop in the first place: split-verify.py
# takes <original> <post-split> [results...]. Driving them means writing their
# real CLI, not extending a glob.

# --- ship-issue/sizing.py — the review-lens size scanner ---------------------
SIZING_PY="$PLUGINS_DIR/workflow/skills/ship-issue/sizing.py"
if [ -f "$SIZING_PY" ]; then
    # Thresholds tuned down so the compact fixtures reach the over-budget and
    # classified-prose arms; the corpus stays small while the branches still fire.
    #
    # They are INLINE assignments on each invocation rather than an
    # `env $VARS run_coverage` prefix: `env` execs a BINARY and cannot invoke a
    # shell function, so that shape would fail every call — silently, since each
    # is `|| true`, leaving the driver looking fine while measuring nothing.

    # No numstat at all -> every over-threshold file reported LOW/informational.
    REVIEW_LOC_WARN=100 REVIEW_LOC_HIGH=200 AGENT_WARN=50 AGENT_HIGH=100 \
        SKILL_WARN=40 SKILL_HIGH=80 DOC_WARN=30 DOC_HIGH=50 \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SIZING_PY" "$SIZING_LIST" >/dev/null 2>&1 || true
    # BIG growth -> the crossed/blocking disposition.
    REVIEW_LOC_WARN=100 REVIEW_LOC_HIGH=200 AGENT_WARN=50 AGENT_HIGH=100 \
        SKILL_WARN=40 SKILL_HIGH=80 DOC_WARN=30 DOC_HIGH=50 \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SIZING_PY" "$SIZING_LIST" "$SIZING_NUMSTAT_BIG" >/dev/null 2>&1 || true
    # TRIVIAL growth -> the pre-existing-debt arm (a one-line touch is not this
    # PR's debt), the disposition that distinguishes this lens from the audit one.
    REVIEW_LOC_WARN=100 REVIEW_LOC_HIGH=200 AGENT_WARN=50 AGENT_HIGH=100 \
        SKILL_WARN=40 SKILL_HIGH=80 DOC_WARN=30 DOC_HIGH=50 \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SIZING_PY" "$SIZING_LIST" "$SIZING_NUMSTAT_TRIVIAL" >/dev/null 2>&1 || true
    # A numstat row matching nothing in the list -> the unmatched-row arm.
    REVIEW_LOC_WARN=100 REVIEW_LOC_HIGH=200 AGENT_WARN=50 AGENT_HIGH=100 \
        SKILL_WARN=40 SKILL_HIGH=80 DOC_WARN=30 DOC_HIGH=50 \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SIZING_PY" "$SIZING_LIST" "$SIZING_NUMSTAT_ORPHAN" >/dev/null 2>&1 || true
    # Default (untuned) thresholds -> the under-budget early-return path.
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SIZING_PY" "$SIZING_LIST" >/dev/null 2>&1 || true
    # --measure mode: the 13-field metrics record plan-lens.py consumes.
    REVIEW_LOC_WARN=100 REVIEW_LOC_HIGH=200 AGENT_WARN=50 AGENT_HIGH=100 \
        SKILL_WARN=40 SKILL_HIGH=80 DOC_WARN=30 DOC_HIGH=50 \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SIZING_PY" --measure "$SIZING_LIST" >/dev/null 2>&1 || true
    # Memory-bundle classification arms (index vs concept), and the opted-out
    # empty-root early return.
    MEMORY_BUNDLE_ROOT=".claude/memory" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SIZING_PY" "$SIZING_LIST" >/dev/null 2>&1 || true
    MEMORY_BUNDLE_ROOT='' \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SIZING_PY" "$SIZING_LIST" >/dev/null 2>&1 || true
    # Negative-path arms: usage (no argument), list-not-found (OSError), empty
    # list (early return), unreadable file (per-file OSError read arm).
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SIZING_PY" >/dev/null 2>&1 || true
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SIZING_PY" "$SIZING_NOFILE_LIST" >/dev/null 2>&1 || true
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SIZING_PY" "$SIZING_EMPTY_LIST" >/dev/null 2>&1 || true
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SIZING_PY" "$SIZING_UNREAD_LIST" >/dev/null 2>&1 || true
    run_count=$((run_count + 1))
fi

# --- ship-issue/plan-lens.py — the plan-lens projection scanner (#756) -------
PLANLENS_PY="$PLUGINS_DIR/workflow/skills/ship-issue/plan-lens.py"
if [ -f "$PLANLENS_PY" ]; then
    # The load-bearing arm: near.py is UNDER budget today and OVER once the
    # estimate lands. Both other lenses return early for it, so this projection
    # is the row only this scanner produces — driving it without an estimate that
    # CROSSES a budget would measure the file while missing its reason to exist.
    REVIEW_LOC_WARN=100 REVIEW_LOC_HIGH=200 AGENT_WARN=50 AGENT_HIGH=100 \
        PLAN_HEADROOM_MIN_ESTIMATE=1 \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$PLANLENS_PY" "$SIZING_LIST" "$PLANLENS_EST_CROSS" >/dev/null 2>&1 || true
    # An estimate that leaves everything under -> the no-row arm.
    REVIEW_LOC_WARN=100 REVIEW_LOC_HIGH=200 AGENT_WARN=50 AGENT_HIGH=100 \
        PLAN_HEADROOM_MIN_ESTIMATE=1 \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$PLANLENS_PY" "$SIZING_LIST" "$PLANLENS_EST_SMALL" >/dev/null 2>&1 || true
    # Malformed estimate rows -> the parse-skip arms.
    REVIEW_LOC_WARN=100 REVIEW_LOC_HIGH=200 AGENT_WARN=50 AGENT_HIGH=100 \
        PLAN_HEADROOM_MIN_ESTIMATE=1 \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$PLANLENS_PY" "$SIZING_LIST" "$PLANLENS_EST_BAD" >/dev/null 2>&1 || true
    # No estimate sidecar at all -> the already-over-budget-only path.
    REVIEW_LOC_WARN=100 REVIEW_LOC_HIGH=200 AGENT_WARN=50 AGENT_HIGH=100 \
        PLAN_HEADROOM_MIN_ESTIMATE=1 \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$PLANLENS_PY" "$SIZING_LIST" >/dev/null 2>&1 || true
    # Below the minimum-estimate floor -> the too-small-to-report arm.
    PLAN_HEADROOM_MIN_ESTIMATE=9999 \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$PLANLENS_PY" "$SIZING_LIST" "$PLANLENS_EST_CROSS" >/dev/null 2>&1 || true
    # Negative-path arms: usage, list-not-found, empty list.
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$PLANLENS_PY" >/dev/null 2>&1 || true
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$PLANLENS_PY" "$SIZING_NOFILE_LIST" >/dev/null 2>&1 || true
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$PLANLENS_PY" "$SIZING_EMPTY_LIST" >/dev/null 2>&1 || true
    run_count=$((run_count + 1))
fi

# --- ship-issue/split-verify.py — <original> <post-split> [results...] -------
SPLITV_PY="$PLUGINS_DIR/workflow/skills/ship-issue/split-verify.py"
if [ -f "$SPLITV_PY" ]; then
    # Sound split -> split-verified (all four properties hold).
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SPLITV_PY" "$SPLIT_ORIG" "$SPLIT_KEPT" "$SPLIT_MOVED" >/dev/null 2>&1 || true
    # A unit dropped -> split-unit-lost (+ the LOC-conservation arm).
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SPLITV_PY" "$SPLIT_ORIG" "$SPLIT_KEPT" "$SPLIT_LOSSY" >/dev/null 2>&1 || true
    # A call site left dangling -> split-fanin-dangling.
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SPLITV_PY" "$SPLIT_ORIG" "$SPLIT_DANGLE" >/dev/null 2>&1 || true
    # Markdown: heading moved out with NO link back -> split-heading-unreachable;
    # then the same split WITH the link -> the reachable arm.
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SPLITV_PY" "$SPLIT_MD_ORIG" "$SPLIT_MD_KEPT_NOLINK" "$SPLIT_MD_MOVED" \
        >/dev/null 2>&1 || true
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SPLITV_PY" "$SPLIT_MD_ORIG" "$SPLIT_MD_KEPT_LINK" "$SPLIT_MD_MOVED" \
        >/dev/null 2>&1 || true
    # Memory bundle (#729): extracted concept with no index line ->
    # split-memory-orphan; then with MEMORY.md naming it -> the indexed arm.
    (cd "$SPLIT_MEM_ROOT" && MEMORY_BUNDLE_ROOT=".claude/memory" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SPLITV_PY" "$SPLIT_MEM_ORIG" "$SPLIT_MEM_KEPT" "$SPLIT_MEM_MOVED" \
        >/dev/null 2>&1) || true
    (cd "$SPLIT_MEM_ROOT" && MEMORY_BUNDLE_ROOT=".claude/memory" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SPLITV_PY" "$SPLIT_MEM_ORIG" "$SPLIT_MEM_KEPT" "$SPLIT_MEM_MOVED" \
        "$SPLIT_MEM_INDEX" >/dev/null 2>&1) || true
    # Negative-path arms: usage (none / one argument) and a named file that does
    # not exist, on both the original and the result side.
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SPLITV_PY" >/dev/null 2>&1 || true
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SPLITV_PY" "$SPLIT_ORIG" >/dev/null 2>&1 || true
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SPLITV_PY" "$SPLIT_GHOST" "$SPLIT_KEPT" >/dev/null 2>&1 || true
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$SPLITV_PY" "$SPLIT_ORIG" "$SPLIT_GHOST" >/dev/null 2>&1 || true
    run_count=$((run_count + 1))
fi

# --- okf-migrate/migrate.py — the OKF migration engine (slice D, #671) -------
#
# THE ONLY WRITING TOOL IN THIS CORPUS, and that changes the driver's shape. Each
# `apply` MUTATES its bundle, so every apply arm gets a FRESH COPY of the
# pristine template built in 70-okf.sh. Reusing one bundle would run the second
# apply against an already-migrated tree — every transform would find nothing to
# do, the arms would report as covered, and the measurement would be of the
# early-return paths rather than the transforms. Quietly wrong coverage, which is
# worse than none.
#
# transforms.py is measured TRANSITIVELY here: migrate.py imports it at module
# load, so its lines execute under every invocation below. That is why it is
# declared in IMPORTED_MODULES rather than given a driver of its own — it has no
# CLI, and a bespoke one would measure a path no caller takes.
MIGRATE_PY="$PLUGINS_DIR/review-audit/skills/okf-migrate/migrate.py"
if [ -f "$MIGRATE_PY" ]; then
    # check + plan over the read-only template: both renderers, every transform's
    # planning arm, and the plan-only notes.
    OKF_BUNDLE_ROOT="$OKF_MIGRATE_SRC" OKF_PINNED_VERSION="0.2" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" check >/dev/null 2>&1 || true
    OKF_BUNDLE_ROOT="$OKF_MIGRATE_SRC" OKF_PINNED_VERSION="0.2" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" plan >/dev/null 2>&1 || true

    # A full apply on a throwaway copy — all three transforms' WRITE arms.
    OKF_MIG_A="$WORKDIR/okf-mig-a/.claude/memory"
    mkdir -p "$(dirname "$OKF_MIG_A")"
    cp -R "$OKF_MIGRATE_SRC" "$OKF_MIG_A"
    OKF_BUNDLE_ROOT="$OKF_MIG_A" OKF_PINNED_VERSION="0.2" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" apply --confirm --allow-dirty >/dev/null 2>&1 || true
    # A SECOND apply on the now-migrated tree — the idempotent no-edit arms.
    OKF_BUNDLE_ROOT="$OKF_MIG_A" OKF_PINNED_VERSION="0.2" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" apply --confirm --allow-dirty >/dev/null 2>&1 || true

    # --transform filtering, on its own fresh copy.
    OKF_MIG_B="$WORKDIR/okf-mig-b/.claude/memory"
    mkdir -p "$(dirname "$OKF_MIG_B")"
    cp -R "$OKF_MIGRATE_SRC" "$OKF_MIG_B"
    OKF_BUNDLE_ROOT="$OKF_MIG_B" OKF_PINNED_VERSION="0.2" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" apply --transform wikilink-convert --confirm --allow-dirty \
        >/dev/null 2>&1 || true

    # Refusal + ambiguity arms: missing --confirm (2), a plan-only transform (2),
    # an unmatched type (3). None writes, so they share a bundle.
    OKF_BUNDLE_ROOT="$OKF_MIGRATE_SRC" OKF_PINNED_VERSION="0.2" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" apply >/dev/null 2>&1 || true
    OKF_BUNDLE_ROOT="$OKF_MIGRATE_SRC" OKF_PINNED_VERSION="0.2" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" apply --transform split-index --confirm >/dev/null 2>&1 || true
    OKF_BUNDLE_ROOT="$OKF_MIGRATE_AMBIG" OKF_PINNED_VERSION="0.2" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" apply --transform backfill-type --confirm --allow-dirty \
        >/dev/null 2>&1 || true
    OKF_BUNDLE_ROOT="$OKF_MIGRATE_AMBIG" OKF_PINNED_VERSION="0.2" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" check >/dev/null 2>&1 || true

    # adopt_bundle's idempotent early return (an index already exists).
    OKF_BUNDLE_ROOT="$OKF_MIGRATE_ADOPTED" OKF_PINNED_VERSION="0.2" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" check >/dev/null 2>&1 || true

    # Negative / edge arms: usage, unknown mode, unknown flag, a flag missing its
    # value, an absent bundle root, an empty root, and an unresolvable pin.
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" --help >/dev/null 2>&1 || true
    run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" bogus-mode >/dev/null 2>&1 || true
    OKF_BUNDLE_ROOT="$OKF_MIGRATE_SRC" run_coverage run --parallel-mode \
        --source="$PLUGINS_DIR" "$MIGRATE_PY" check --bogus-flag >/dev/null 2>&1 || true
    OKF_BUNDLE_ROOT="$OKF_MIGRATE_SRC" run_coverage run --parallel-mode \
        --source="$PLUGINS_DIR" "$MIGRATE_PY" check --transform >/dev/null 2>&1 || true
    OKF_BUNDLE_ROOT="$OKF_MIGRATE_SRC" run_coverage run --parallel-mode \
        --source="$PLUGINS_DIR" "$MIGRATE_PY" check --format >/dev/null 2>&1 || true
    OKF_BUNDLE_ROOT="$OKF_MIGRATE_ABSENT" OKF_PINNED_VERSION="0.2" \
        run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" check >/dev/null 2>&1 || true
    OKF_BUNDLE_ROOT="" run_coverage run --parallel-mode --source="$PLUGINS_DIR" \
        "$MIGRATE_PY" check >/dev/null 2>&1 || true
    run_count=$((run_count + 1))
fi
