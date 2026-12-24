#!/usr/bin/env bash
# next-issue plan-lens sizing scanner behavioral gate (issue #756).
#
# THE THIRD LENS. File-size discipline had two lenses and both were reactive:
# the audit lens sweeps a repo and yields a backlog nobody works through; the
# review lens fires per-PR, once the work exists and acting on it means
# unpicking a finished implementation. Neither ran during PLANNING, the one
# moment a decomposition is cheap.
#
# THE CENTRAL PROPERTY is the row NEITHER other lens can produce. Both return
# early for a file UNDER its threshold, so a file at 640 lines against a 700
# budget is silent everywhere else — and it is exactly the file about to gain
# 200 lines. The plan lens projects `current + planner-estimate` against the
# budget and reports that file. Its disposition table:
#
#   under budget, projection crosses     -> size-headroom, MEDIUM/HIGH
#   already over budget, with estimate   -> its size category, MEDIUM/HIGH
#   already over, sidecar names no growth-> LOW, informational
#   no sidecar at all                    -> LOW, and NO headroom rows
#   under budget, projection stays under -> nothing
#
# AC3 is the deliberate DIVERGENCE from the review lens: there, a trivial touch
# to a pre-existing oversized file is explicitly not the author's debt (#695
# AC4). Here the planner is about to open the file anyway, which is the cheapest
# moment its split will ever have — so it is raised regardless of estimate.
#
# Every case is asserted against BOTH the Python primary (plan-lens.py) and the
# bash fallback (PLAN_LENS_FORCE_BASH=1 plan-lens.sh) — free parity
# reinforcement on top of validate-python-ports.sh's whole-corpus diff.
#
# MUTATION-VERIFIED. Ten mutations over the RULES (not merely the tests), each
# reverted after:
#   headroom arm   — the size-headroom emit removed          -> red
#   floor          — min_estimate forced to 0                -> red
#   already-over   — the estimate>0 distinction disabled     -> red
#   zero-vs-absent — the have_estimate arm collapsed         -> red
#   classification — the b_warn>0 prose branch disabled      -> red
#   rename         — sidecar_path() short-circuited          -> red
#   fail loud (sh) — the no-engine exit 2 downgraded to 0    -> red
#   measure seam   — measure mode made to ALSO emit findings -> red
#   projection(sh) — `if (projected <= warn) exit 0` deleted -> SURVIVED, see below
#   projection(py) — the same guard in the python twin       -> red
#
# The #756 cycle-3 round (review-driven), same discipline:
#   negative guard (py) — the `value < 0` skip removed        -> red
#   env validation (sh) — the numeric `case` guard removed    -> SURVIVED TWICE
#
# THE ENV-VALIDATION MUTATION SURVIVED TWO FIXTURES BEFORE BITING, both failing
# the same way as the projection one above: a silence with more than one cause.
# The first fixture used `abc`, which awk compares as a STRING — every number
# sorts before it, so an unvalidated floor silences EVERYTHING and a test
# asserting silence passes with and without the fix. The second used `-10`
# (numeric, so the floor genuinely collapses) but on a file 50 LOC under budget
# with an estimate of 5: the PROJECTION guard caught it downstream, so the row
# stayed silent regardless. Only a file 10 LOC under its warning with an estimate
# of 20 — below the floor, yet enough to cross the budget if the floor were gone —
# makes the floor the SOLE cause of the silence. When a guard is one of several
# in series, the fixture must clear all the others before it can test that one.
#
# THAT ROUND PAID FOR ITSELF. The bash projection guard initially SURVIVED, and
# it was a REAL GAP rather than a no-op: with the guard gone the scanner claims
# a 40-production-LOC file is "over the 500 warning budget" while python stays
# silent — genuine cross-runtime drift. The cause was two guards producing
# indistinguishable silences: the small-estimate case exits at the FLOOR check
# and never reaches the PROJECTION check, so no fixture exercised the latter.
# Diagnosed per [[surviving-mutation-may-be-a-real-no-op]] by driving the mutant
# directly before writing anything; the fix is
# test_plan_lens_ample_headroom_stays_silent, whose estimate deliberately CLEARS
# the floor so the projection is the only thing keeping it quiet.
#
# Pure bash + coreutils; no node/jq. Full /usr/bin/* paths per project shell
# convention. Uses the shared harness assertions.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

SIZING_SH="$REPO_ROOT/plugins/workflow/skills/ship-issue/sizing.sh"
SIZING_PY="$REPO_ROOT/plugins/workflow/skills/ship-issue/sizing.py"
PLAN_SH="$REPO_ROOT/plugins/workflow/skills/ship-issue/plan-lens.sh"
PLAN_PY="$REPO_ROOT/plugins/workflow/skills/ship-issue/plan-lens.py"

# PHYSICAL path: macOS $TMPDIR is under /var, a symlink to /private/var, so
# `mktemp -d` returns /var/... while git and realpath-based code resolve the
# same dir to /private/var/... Any prefix match between the two spellings
# fails, silently dropping rows or refusing valid paths (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

test_suite "next-issue plan-lens sizing scanner (#756)"

HAVE_PY=0
if command -v python3 >/dev/null 2>&1 &&
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    HAVE_PY=1
fi

# make_py_file PATH NDEFS — a Python file with NDEFS trivial top-level defs.
# Each def contributes 2 production lines, so production LOC ~= 2 * NDEFS.
make_py_file() {
    local path="$1" ndefs="$2" i
    : >"$path"
    i=0
    while [ "$i" -lt "$ndefs" ]; do
        command printf 'def unit_%d(x):\n    return x + %d\n' "$i" "$i" >>"$path"
        i=$((i + 1))
    done
}

# make_md_file PATH NLINES — a prose file of NLINES lines.
make_md_file() {
    local path="$1" nlines="$2" i
    : >"$path"
    i=0
    while [ "$i" -lt "$nlines" ]; do
        command printf 'Prose line %d of the document.\n' "$i" >>"$path"
        i=$((i + 1))
    done
}

# make_numstat PATH FILE ADDED — a one-row `git diff --numstat` sidecar, for the
# review-lens regression case (AC6) that rides along in this suite.
make_numstat() {
    command printf '%s\t0\t%s\n' "$3" "$2" >"$1"
}

# run_scan / assert_parity — the REVIEW lens, needed only by the AC6 case below.
# Same subshell rationale as run_plan: assigning to a global keeps assertions in
# the caller's shell, where TEST_STATUS is real.
run_scan() {
    local list="$1" numstat="${2:-}" py_out
    SCAN_PARITY="ok"
    SCAN_OUT="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" "$list" $numstat 2>&1 || true)"
    if [ "$HAVE_PY" = "1" ]; then
        py_out="$(command python3 "$SIZING_PY" "$list" $numstat 2>&1 || true)"
        [ "$SCAN_OUT" = "$py_out" ] || SCAN_PARITY="drift"
        SCAN_PY_OUT="$py_out"
    fi
}

assert_parity() {
    [ "$HAVE_PY" = "1" ] || return 0
    if [ "$SCAN_PARITY" != "ok" ]; then
        _fail "bash and python impls disagree (parity drift)" \
            "The TSV contract is the language boundary — a port is a drop-in only while the output matches." \
            "bash: $SCAN_OUT" "python: $SCAN_PY_OUT"
    fi
}

# A file that is comfortably over the 500-LOC default warning threshold.
setup_over_threshold() {
    OVER_FILE="$WORKDIR/big.py"
    make_py_file "$OVER_FILE" 320 # ~640 production LOC
    LIST="$WORKDIR/files.txt"
    command printf '%s\n' "$OVER_FILE" >"$LIST"
}

# --- plan lens (#756) --------------------------------------------------------
# make_estimate PATH FILE ADDED — a one-row plan-lens estimate sidecar. Two
# columns (`added<TAB>path`), the planner shape; the 3-column numstat shape is
# exercised separately by test_plan_lens_accepts_numstat_shape.
make_estimate() {
    command printf '%s\t%s\n' "$3" "$2" >"$1"
}

# run_plan FILE_LIST [ESTIMATES] — run BOTH plan-lens impls, leaving output in
# the GLOBAL `PLAN_OUT` with parity in `PLAN_PARITY`. Same subshell rationale as
# run_scan above: a command substitution would run the parity assertion in a
# child whose TEST_STATUS the parent never sees, making the check silently inert.
run_plan() {
    local list="$1" est="${2:-}" py_out
    PLAN_PARITY="ok"
    PLAN_OUT="$(PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$list" $est 2>&1 || true)"
    if [ "$HAVE_PY" = "1" ]; then
        py_out="$(command python3 "$PLAN_PY" "$list" $est 2>&1 || true)"
        [ "$PLAN_OUT" = "$py_out" ] || PLAN_PARITY="drift"
        PLAN_PY_OUT="$py_out"
    fi
}

assert_plan_parity() {
    [ "$HAVE_PY" = "1" ] || return 0
    if [ "$PLAN_PARITY" != "ok" ]; then
        _fail "plan-lens bash and python impls disagree (parity drift)" \
            "The TSV contract is the language boundary — a port is a drop-in only while the output matches." \
            "bash: $PLAN_OUT" "python: $PLAN_PY_OUT"
    fi
}

# A file comfortably UNDER the 500-LOC warning but with little headroom left.
# 230 defs ~= 460 production LOC, so 40 LOC of headroom against the 500 warning.
setup_near_budget() {
    NEAR_FILE="$WORKDIR/near.py"
    make_py_file "$NEAR_FILE" 230
    PLAN_LIST="$WORKDIR/plan-files.txt"
    command printf '%s\n' "$NEAR_FILE" >"$PLAN_LIST"
}

# --- AC2: the headroom row, which NEITHER other lens can produce -------------
# THE central plan-lens property. A file UNDER its budget is silent in both the
# audit and review lenses (both return early on the threshold check), so this is
# the one row that justifies a third lens existing at all.
#
# ASSERTED AS A PAIR, deliberately: the SAME fixture with a LARGE estimate must
# emit and with a SMALL estimate must not. A one-sided assertion here would be
# satisfied by a scanner that emits headroom rows unconditionally — which is the
# [[gate-and-evidence-converge-tautology]] shape, where one fixture both arms and
# satisfies the gate. Two estimates over one fixture is what makes the estimate,
# rather than the file, the variable under test.
test_plan_lens_headroom_fires_on_projection() {
    setup_near_budget
    local est="$WORKDIR/est-big.tsv"
    make_estimate "$est" "$NEAR_FILE" 200

    run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "an under-budget file whose projection crosses emits size-headroom"
    assert_contains "$PLAN_OUT" "projecting 660" \
        "the evidence names the PROJECTED total (460 + 200), not just today's size"
    assert_contains "$PLAN_OUT" "MEDIUM" \
        "a projection over the warning threshold is MEDIUM"
}

test_plan_lens_small_estimate_stays_silent() {
    setup_near_budget
    local est="$WORKDIR/est-small.tsv"
    make_estimate "$est" "$NEAR_FILE" 5

    run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "the SAME under-budget file with a small estimate emits nothing (the estimate is the variable)"
}

# A file with AMPLE headroom is silent even when the estimate CLEARS the floor.
#
# WHY THIS IS NOT test_plan_lens_small_estimate_stays_silent. That case uses an
# estimate BELOW the floor, so it exits at the floor check and never reaches the
# projection comparison — the two silences look identical from outside but come
# from different guards. Found by mutation: deleting the bash projection guard
# (`if (projected <= warn) exit 0`) left the whole suite green, because no
# fixture reached it. Unmutated, the mutant claims a 40-LOC file is "over the
# 500 warning budget" while python stays silent — a real gap, not a no-op, so it
# gets a real test rather than a recorded exemption.
test_plan_lens_ample_headroom_stays_silent() {
    local small="$WORKDIR/ample.py" list="$WORKDIR/ample-list.txt"
    make_py_file "$small" 20 # ~40 production LOC
    command printf '%s\n' "$small" >"$list"
    local est="$WORKDIR/est-ample.tsv"
    # 30 clears the default floor of 25, so the ONLY thing keeping this quiet is
    # the projection (40 + 30 = 70) landing far under the 500 warning.
    make_estimate "$est" "$small" 30

    run_plan "$list" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "an estimate above the floor whose projection stays under budget emits nothing"
}

# The floor is a real boundary, not decoration. Mirrors
# test_materiality_floor_is_honored on the review lens: asserted from BOTH sides
# of the same threshold so a scanner ignoring the knob fails one arm.
test_plan_lens_headroom_floor_is_honored() {
    setup_near_budget
    local est="$WORKDIR/est-floor.tsv"
    # 60 LOC of growth crosses the 500 warning from 460 either way, so the ONLY
    # variable is whether the estimate clears the floor.
    make_estimate "$est" "$NEAR_FILE" 60

    PLAN_HEADROOM_MIN_ESTIMATE=50 run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "an estimate at or above the floor is projected"

    PLAN_HEADROOM_MIN_ESTIMATE=100 run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "the same estimate below a raised floor is silent (PLAN_HEADROOM_MIN_ESTIMATE is consulted)"
}

# --- AC3: an already-over file is raised REGARDLESS of estimate --------------
# The deliberate DIVERGENCE from the review lens, and the reason this cannot be
# a shared disposition. There, a trivial touch to a pre-existing oversized file
# is explicitly not the author's debt (AC4 of #695). Here the planner is about to
# open the file anyway, which is the cheapest moment its split will ever have.
test_plan_lens_already_over_is_raised_regardless() {
    setup_over_threshold
    local est="$WORKDIR/est-tiny.tsv"
    make_estimate "$est" "$OVER_FILE" 1

    run_plan "$LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "file-length" \
        "an already-over file is raised even on a 1-line estimate"
    assert_contains "$PLAN_OUT" "already over" \
        "the evidence distinguishes already-over from a projected crossing"
    assert_not_contains "$PLAN_OUT" "size-headroom" \
        "an already-over file takes its size category, NOT size-headroom"
}

# --- AC4: no estimate sidecar -> informational, and NO headroom rows ---------
# Mirrors the review lens's no-numstat behavior. The two halves are separate
# claims: already-over files must still SPEAK (silence is indistinguishable from
# "not examined"), while headroom must go quiet (there is nothing to project).
test_plan_lens_without_estimates_is_informational() {
    setup_over_threshold
    run_plan "$LIST"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "LOW" \
        "with no sidecar an already-over file is LOW/informational"
    assert_contains "$PLAN_OUT" "no plan estimate supplied" \
        "the evidence says WHY it is informational"

    setup_near_budget
    run_plan "$PLAN_LIST"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "with no sidecar there is nothing to project, so no headroom row"
}

# A sidecar that EXISTS but names no growth for this file is a THIRD state, and
# must not borrow the no-sidecar wording — saying "no estimate supplied" there
# would be false and would hide that the planner did size the file.
test_plan_lens_distinguishes_zero_from_absent() {
    setup_over_threshold
    local other="$WORKDIR/other.py" est="$WORKDIR/est-other.tsv"
    make_py_file "$other" 5
    make_estimate "$est" "$other" 200

    run_plan "$LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "does not add to it" \
        "a sidecar naming no growth for this file reads differently from no sidecar"
    assert_not_contains "$PLAN_OUT" "no plan estimate supplied" \
        "the no-sidecar wording is NOT reused when a sidecar exists"
}

# --- prose classification reaches the plan lens ------------------------------
# The plan lens must size an agent definition by its OWN 250/400 budget, not the
# generic md pair — the #724 defect, which would otherwise recur here because
# this is a new consumer of the same classification.
test_plan_lens_classifies_prose_by_type() {
    local agents="$WORKDIR/agents" list="$WORKDIR/prose-list.txt"
    command mkdir -p "$agents"
    make_md_file "$agents/rev.md" 450
    command printf '%s\n' "$agents/rev.md" >"$list"
    local est="$WORKDIR/est-prose.tsv"
    make_estimate "$est" "$agents/rev.md" 30

    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "ai-file-bloat" \
        "an agent definition is classified, not sized as a generic doc"
    assert_contains "$PLAN_OUT" "agent definition" \
        "the evidence names the file TYPE from the shared bloat spec"
}

# The sidecar accepts a real `git diff --numstat` file unchanged (3 columns) and
# is rename-aware. Without the rename handling a renamed file's estimate silently
# reads 0 and it can never be raised — the case the lens most wants to see.
test_plan_lens_accepts_numstat_shape() {
    setup_near_budget
    local est="$WORKDIR/est-numstat.tsv"
    command printf '200\t7\told.py => %s\n' "$NEAR_FILE" >"$est"

    run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "a 3-column numstat row with a rename still resolves to its post-rename path"
}

# --- fail loud, never a silent "no findings" ---------------------------------
# The #538/#571 sentinel discipline. A scanner that cannot reach its LOC engine
# must exit non-zero: a clean exit 0 with no rows is indistinguishable from a
# clean repo, which is how a gate sits inert unnoticed. (The PLANNER's tolerance
# is separate and lives in plan-sizing.md — it catches this and proceeds.)
test_plan_lens_fails_loud_without_engine() {
    local iso="$WORKDIR/isolated" rc=0
    command mkdir -p "$iso"
    setup_near_budget

    # BOTH RUNTIMES, and the pairing is the point. Copying only plan-lens.sh
    # leaves the shim with no sibling .py to exec, so it silently falls through
    # to the bash body and the PYTHON fail-loud arm — the one that actually runs
    # in production, since the shim prefers python3>=3.11 — is never exercised.
    # That is the [[self-skipping-test-hides-the-risky-branch]] shape: the test
    # passes while covering only the arm that does not run.
    command cp "$PLAN_SH" "${PLAN_SH%/*}/int-env.sh" "$iso/"
    rc=0
    PLAN_LENS_FORCE_BASH=1 command bash "$iso/plan-lens.sh" "$PLAN_LIST" >/dev/null 2>&1 || rc=$?
    assert_equals "2" "$rc" \
        "bash fallback: with no sibling sizing engine the scanner exits 2, NOT 0-with-no-findings"

    if [ "$HAVE_PY" = "1" ]; then
        command cp "$PLAN_PY" "$iso/"
        rc=0
        command python3 "$iso/plan-lens.py" "$PLAN_LIST" >/dev/null 2>&1 || rc=$?
        assert_equals "2" "$rc" \
            "python primary: with no sibling sizing engine the scanner exits 2, NOT 0-with-no-findings"

        # And through the SHIM, which is how a caller actually reaches it: with
        # both files present the shim exec's python, so this pins the real path.
        rc=0
        command bash "$iso/plan-lens.sh" "$PLAN_LIST" >/dev/null 2>&1 || rc=$?
        assert_equals "2" "$rc" \
            "via the shim (python primary selected): the scanner still exits 2"
    fi
}

test_plan_lens_usage_contract() {
    local rc=0 empty="$WORKDIR/empty-plan.txt" out
    : >"$empty"

    # BOTH RUNTIMES. A bare `bash "$PLAN_SH"` is exec'd straight to the python
    # primary by the shim whenever a python3>=3.11 is present, so without the
    # FORCE_BASH arm the bash body's own usage handling is never reached — the
    # same asymmetry the fail-loud case had. The CLI contract is what
    # validate-python-ports.sh keys the whole corpus on, so it must hold in each
    # impl independently, not merely in whichever one the shim happened to pick.
    rc=0
    PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "plan-lens (bash): no argument exits 1"

    rc=0
    PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$WORKDIR/does-not-exist.txt" >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "plan-lens (bash): a missing file list exits 1"

    rc=0
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$empty" 2>&1)" || rc=$?
    assert_equals "0" "$rc" "plan-lens (bash): an empty file list exits 0"
    assert_equals "" "$out" "plan-lens (bash): an empty file list emits nothing"

    if [ "$HAVE_PY" = "1" ]; then
        rc=0
        command python3 "$PLAN_PY" >/dev/null 2>&1 || rc=$?
        assert_equals "1" "$rc" "plan-lens (python): no argument exits 1"

        rc=0
        command python3 "$PLAN_PY" "$WORKDIR/does-not-exist.txt" >/dev/null 2>&1 || rc=$?
        assert_equals "1" "$rc" "plan-lens (python): a missing file list exits 1"

        rc=0
        out="$(command python3 "$PLAN_PY" "$empty" 2>&1)" || rc=$?
        assert_equals "0" "$rc" "plan-lens (python): an empty file list exits 0"
        assert_equals "" "$out" "plan-lens (python): an empty file list emits nothing"
    fi
}

# A hand-written sidecar WILL eventually carry a malformed row — the planner
# writes it, not git. The contract is that a bad row is SKIPPED, not fatal and
# not silently treated as growth: an unparseable count must leave the file with
# no estimate rather than crash the scan or invent a number. Pinned in both
# impls because they parse independently (python int()/ValueError, awk's
# /^[0-9]+$/ guard) and could disagree about what "malformed" means.
test_plan_lens_tolerates_malformed_estimate_rows() {
    setup_over_threshold
    local est="$WORKDIR/est-bad.tsv"
    {
        command printf 'notanumber\t%s\n' "$OVER_FILE"
        command printf '\n'
        command printf 'onlyonefield\n'
    } >"$est"

    run_plan "$LIST" "$est"
    assert_plan_parity
    # The file is over budget, so it must still be REPORTED — a malformed
    # sidecar must not silence the scan (that would be the fail-loud inversion).
    assert_contains "$PLAN_OUT" "file-length" \
        "a malformed sidecar does not silence an already-over file"
    assert_contains "$PLAN_OUT" "no plan estimate supplied" \
        "an unparseable count reads as NO estimate, never as growth"
    assert_not_contains "$PLAN_OUT" "size-headroom" \
        "a malformed row cannot manufacture a projection"
}

# --- AC6: the REVIEW lens is byte-identical after the measure-mode seam -------
# The regression tripwire. `sizing --measure` was added so the plan lens could
# reuse the LOC engine; the risk is that the seam perturbs the review lens's own
# output. Asserted as an explicit property rather than by inspection.
test_measure_mode_does_not_disturb_review_output() {
    setup_over_threshold
    local numstat="$WORKDIR/ns-ac6.txt"
    make_numstat "$numstat" "$OVER_FILE" 120

    run_scan "$LIST" "$numstat"
    assert_parity
    assert_contains "$SCAN_OUT" "file-length" \
        "the review lens still emits its rows with measure mode present"
    assert_not_contains "$SCAN_OUT" "size-headroom" \
        "the review lens NEVER emits the plan lens's category"

    # Measure mode itself must be inert unless explicitly asked for.
    local m_out
    m_out="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" --measure "$LIST" 2>&1 || true)"
    assert_not_contains "$m_out" "file-length" \
        "measure mode emits metrics, not findings"
    assert_contains "$m_out" "$OVER_FILE" \
        "measure mode emits a record for the scanned file"
}
# The measure record's `generated` and `comment_pct` fields carry NO assertion
# from the plan lens, which consumes neither (they feed the review lens's
# decline-reason arms). That makes them the record's soft spot: a drift between
# the two runtimes there changes no plan-lens output, so every existing test
# stays green while the shared contract silently forks — and the review lens,
# which DOES read them, would then disagree with itself across runtimes.
#
# Pinned here because this suite owns the --measure seam. Positional too, not
# just valued: the whole point of a 13-field record is that field N means the
# same thing to every consumer.
test_measure_record_fields_agree_across_runtimes() {
    local gen="$WORKDIR/gen.py" com="$WORKDIR/com.py" list="$WORKDIR/measure-list.txt"
    local i=0

    command printf '# @generated\n# DO NOT EDIT\ndef a():\n    return 1\n' >"$gen"

    # Majority-comment file: 60 comment lines against 20 production lines.
    : >"$com"
    while [ "$i" -lt 60 ]; do
        command printf '# comment %d\n' "$i" >>"$com"
        i=$((i + 1))
    done
    make_py_file "$WORKDIR/tmp-defs.py" 10
    command cat "$WORKDIR/tmp-defs.py" >>"$com"

    command printf '%s\n%s\n' "$gen" "$com" >"$list"

    local sh_out py_out
    sh_out="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" --measure "$list" 2>&1 || true)"
    assert_not_empty "$sh_out" "measure mode emits a record (the gate is not a no-op)"

    # generated=1 on the marked file, 0 on the other — asserted by VALUE, so a
    # detector that always answered the same way fails here.
    assert_contains "$sh_out" "$(command printf '%s\t4\t' "$gen")" \
        "the generated fixture's record starts with its path and total"
    local gen_flag com_flag gen_pct com_pct
    gen_flag="$(command printf '%s\n' "$sh_out" | command awk -F'\t' -v f="$gen" '$1 == f { print $6 }')"
    com_flag="$(command printf '%s\n' "$sh_out" | command awk -F'\t' -v f="$com" '$1 == f { print $6 }')"
    assert_equals "1" "$gen_flag" "a @generated file reports generated=1"
    assert_equals "0" "$com_flag" "an ordinary file reports generated=0 (the flag discriminates)"

    com_pct="$(command printf '%s\n' "$sh_out" | command awk -F'\t' -v f="$com" '$1 == f { print $5 }')"
    gen_pct="$(command printf '%s\n' "$sh_out" | command awk -F'\t' -v f="$gen" '$1 == f { print $5 }')"
    assert_equals "75" "$com_pct" "a 60-comment/20-code file reports comment_pct=75"
    assert_equals "50" "$gen_pct" "the generated fixture reports comment_pct=50"

    if [ "$HAVE_PY" = "1" ]; then
        py_out="$(command python3 "$SIZING_PY" --measure "$list" 2>&1 || true)"
        assert_equals "$sh_out" "$py_out" \
            "the FULL 13-field measure record is byte-identical across runtimes (incl. fields plan-lens ignores)"
    fi
}

# --- the HIGH band, in BOTH arms -------------------------------------------
# Every other fixture in this suite lands in the WARNING band (setup_near_budget
# projects to at most 660, setup_over_threshold sits at ~640 — both under the
# 800 default high for .py). So the `current > high` / `projected > high`
# comparison that chooses HIGH-vs-MEDIUM was never exercised: a mutation pinning
# certainty to MEDIUM, or flipping that `>` to `<`, passed the whole suite in
# both runtimes.
#
# Asserted on the CERTAINTY and the band WORDING together, because they are
# computed from the same comparison and a test reading only one would miss a
# half-applied change.
test_plan_lens_high_band_on_projection() {
    local big="$WORKDIR/high-proj.py" list="$WORKDIR/high-list.txt" est="$WORKDIR/high-est.tsv"
    make_py_file "$big" 240 # ~480 production LOC, under the 500 warning
    command printf '%s\n' "$big" >"$list"
    # 480 + 400 = 880, over the 800 high — not merely over the warning.
    make_estimate "$est" "$big" 400

    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" "the headroom row is emitted"
    assert_contains "$PLAN_OUT" "HIGH" \
        "a projection over the HIGH threshold is HIGH, not MEDIUM"
    assert_contains "$PLAN_OUT" "high budget" \
        "the evidence names the high band (certainty and wording agree)"
}

test_plan_lens_high_band_on_already_over() {
    local big="$WORKDIR/high-over.py" list="$WORKDIR/high-over-list.txt" est="$WORKDIR/high-over-est.tsv"
    make_py_file "$big" 420 # ~840 production LOC, already past the 800 high
    command printf '%s\n' "$big" >"$list"
    make_estimate "$est" "$big" 30

    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "HIGH" \
        "an already-over file past the HIGH threshold is HIGH, not MEDIUM"
    assert_contains "$PLAN_OUT" "already over its high budget" \
        "the already-over arm names the high band too"
}

# The sidecar's SECOND rename shape. git prints a rename either as
# `old.py => new.py` (whole path) or `a/{x => y}/f.py` (one segment), and the
# brace branch is a separate code path in both impls — python slices around
# the brace pair, awk does the same by hand. Only the whole-path form was
# fixtured, so a broken brace branch silently read the estimate as 0 and the file
# could never be raised, which is the case the lens most wants to see.
# validate-sizing-scanner.sh fixtures this shape for the review lens; the plan
# lens needs its own.
test_plan_lens_brace_rename_shape() {
    setup_near_budget
    local est="$WORKDIR/est-brace.tsv" dir base
    dir="$(command dirname "$NEAR_FILE")"
    base="$(command basename "$NEAR_FILE")"
    # `a/{oldsub => }/f.py` — the dropped-segment spelling, which also exercises
    # the `//` collapse both impls perform after splicing.
    command printf '200\t0\t%s/{oldsub => }/%s\n' "$dir" "$base" >"$est"

    run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "a {old => new} segment rename resolves to its post-rename path and keeps its estimate"

    # Braces that belong to a filename are not the rename form.
    command printf '200\t0\told{x}.py => %s\n' "$NEAR_FILE" >"$est"
    run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "a rename from a name holding braces resolves to its post-rename path"

    # Both at once: braces in a parent directory and on each side of the segment.
    command mkdir -p "$WORKDIR/b{c}"
    command cp "$NEAR_FILE" "$WORKDIR/b{c}/w{2}.py"
    command printf '%s\n' "$WORKDIR/b{c}/w{2}.py" >"$WORKDIR/brace-list.txt"
    command printf '200\t0\t%s/b{c}/{v{1}.py => w{2}.py}\n' "$WORKDIR" >"$est"
    run_plan "$WORKDIR/brace-list.txt" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "a segment rename between names holding braces resolves to its post-rename path"

    # Whole-path renames whose braces must not be spliced: a pair in both names,
    # then a lone brace that only the old name holds.
    local old
    for old in '{e}.py' 'lone{.py'; do
        command printf '200\t0\t%s => %s\n' "$old" "$WORKDIR/b{c}/w{2}.py" >"$est"
        run_plan "$WORKDIR/brace-list.txt" "$est"
        assert_plan_parity
        assert_contains "$PLAN_OUT" "size-headroom" \
            "a whole-path rename from $old to a name holding braces resolves"
    done

    # A parent directory whose own name holds an arrow, bare or spaced as git
    # spaces the rename: the arrow that counts is the one inside the braces.
    local parent
    for parent in 'p=>q' 'p => q'; do
        command mkdir -p "$WORKDIR/$parent"
        command cp "$NEAR_FILE" "$WORKDIR/$parent/new.py"
        command printf '%s\n' "$WORKDIR/$parent/new.py" >"$WORKDIR/arrow-list.txt"
        command printf '200\t0\t%s/{old.py => new.py}\n' "$WORKDIR/$parent" >"$est"
        run_plan "$WORKDIR/arrow-list.txt" "$est"
        assert_plan_parity
        assert_contains "$PLAN_OUT" "size-headroom" \
            "a rename under the directory $parent resolves to its post-rename path"
    done

    # A bare arrow in a name that was not renamed is not a rename.
    command cp "$NEAR_FILE" "$WORKDIR/x=>y.py"
    command printf '%s\n' "$WORKDIR/x=>y.py" >"$WORKDIR/arrow-list.txt"
    command printf '200\t0\t%s\n' "$WORKDIR/x=>y.py" >"$est"
    run_plan "$WORKDIR/arrow-list.txt" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "a plain path holding a bare arrow is matched whole"
}

run_test test_plan_lens_headroom_fires_on_projection "#756 AC2: an under-budget file whose projection crosses emits size-headroom"
run_test test_plan_lens_small_estimate_stays_silent "#756 AC2: the same file with a small estimate stays silent (estimate is the variable)"
run_test test_plan_lens_ample_headroom_stays_silent "#756: a projection that stays under budget is silent (distinct guard from the floor)"
run_test test_plan_lens_headroom_floor_is_honored "#756: PLAN_HEADROOM_MIN_ESTIMATE is a real boundary"
run_test test_plan_lens_already_over_is_raised_regardless "#756 AC3: an already-over file is raised regardless of estimate"
run_test test_plan_lens_without_estimates_is_informational "#756 AC4: no sidecar -> informational, and no headroom rows"
run_test test_plan_lens_distinguishes_zero_from_absent "#756: a sidecar naming no growth reads differently from no sidecar"
run_test test_plan_lens_classifies_prose_by_type "#756: prose classification reaches the plan lens (#724 does not regress)"
run_test test_plan_lens_high_band_on_projection "#756: a projection over the HIGH threshold is HIGH, not MEDIUM"
run_test test_plan_lens_high_band_on_already_over "#756: an already-over file past HIGH is HIGH (both arms)"
run_test test_plan_lens_brace_rename_shape "#756: the {old => new} segment rename shape resolves (2nd git rename form)"
run_test test_plan_lens_accepts_numstat_shape "#756 AC1: the sidecar accepts a real numstat file and is rename-aware"
run_test test_plan_lens_fails_loud_without_engine "#756: no LOC engine exits 2, never 0-with-no-findings"
# A sidecar of ONLY negative counts. Found by review cycle 3 as genuine
# cross-runtime DRIFT, not a hypothetical: python's int() parses "-5" so
# have_estimate went TRUE, while awk's /^[0-9]+$/ rejected the minus sign so it
# went FALSE — the same input produced two different evidence strings ("this
# plan does not add to it" vs "no plan estimate supplied"). A port may differ in
# speed, never in output; that is the TSV contract.
#
# BASH was right and python was the outlier: sizing.sh's added_for() uses the
# same non-negative guard, numstat never emits a negative, and an estimate is a
# count of lines a plan will ADD — a negative is malformed input, not a shrink.
test_plan_lens_negative_estimates_are_malformed() {
    setup_over_threshold
    local est="$WORKDIR/est-neg.tsv"
    command printf -- '-5\t%s\n' "$OVER_FILE" >"$est"

    run_plan "$LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "no plan estimate supplied" \
        "a sidecar of only negative counts reads as NO estimate, in both runtimes"
    assert_not_contains "$PLAN_OUT" "does not add to it" \
        "a negative row must not register as a present-but-zero estimate"
}

# A malformed or negative env override must FALL BACK to the default, never
# change the gate. The two bad spellings fail in OPPOSITE directions in awk, and
# getting that wrong is how this test first shipped unable to fail:
#
#   'abc'  — awk compares as STRINGS, and every number sorts before "abc", so an
#            unvalidated floor silences EVERYTHING. A test asserting silence
#            therefore passes with and without the fix — the fixture both arms
#            and satisfies the gate ([[gate-and-evidence-converge-tautology]]).
#   '-10'  — numeric, so the floor COLLAPSES and an estimate that should be
#            below it fires instead. This is the spelling that discriminates.
#
# So the '-10' arm carries an estimate BELOW the default floor and asserts
# SILENCE (proving the default still governs), while 'abc' is kept only for
# cross-runtime agreement. Found by mutation: reverting the bash validation left
# the original test green.
test_plan_lens_env_override_is_validated() {
    # THE FIXTURE MUST CLEAR TWO GUARDS, not one. An estimate below the floor is
    # silent for TWO independent reasons — the floor check AND the projection
    # check — so a fixture whose projection also stays under budget passes with
    # and without the validation, which is how the first version of this test
    # shipped unable to fail. This file sits 10 LOC under its warning, so an
    # estimate of 20 (below the 25 floor) WOULD cross the budget if the floor
    # were collapsed: the floor is then the only thing keeping it quiet.
    local tight="$WORKDIR/tight.py" est="$WORKDIR/est-envfloor.tsv"
    make_py_file "$tight" 245 # ~490 production LOC against the 500 warning
    PLAN_LIST="$WORKDIR/tight-list.txt"
    command printf '%s\n' "$tight" >"$PLAN_LIST"
    make_estimate "$est" "$tight" 20

    # THE DISCRIMINATING ARM. Unvalidated, awk reads -10 numerically, 5 clears
    # it, and a headroom row appears. Validated, the floor stays 25 and 5 is
    # below it, so the file is silent.
    PLAN_HEADROOM_MIN_ESTIMATE=-10 run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "PLAN_HEADROOM_MIN_ESTIMATE=-10 falls back to the default floor rather than collapsing it"

    # Non-numeric: both runtimes must agree, whichever way they degrade.
    PLAN_HEADROOM_MIN_ESTIMATE=abc run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "PLAN_HEADROOM_MIN_ESTIMATE=abc falls back to the default floor"

    # A signed or padded integer is honored, as int() does (#1661). The estimate of
    # 20 is under the default floor, so a row here means the override was read.
    local value
    for value in '+5' ' 5 '; do
        PLAN_HEADROOM_MIN_ESTIMATE="$value" run_plan "$PLAN_LIST" "$est"
        assert_plan_parity
        assert_contains "$PLAN_OUT" "size-headroom" "PLAN_HEADROOM_MIN_ESTIMATE='$value' reads as 5"
    done
}

# plan-lens.sh sources int_env from a sibling fragment (#1661). Without it the scan
# must refuse (exit 2, no row). The intact copy is the control.
test_plan_lens_missing_fragment_fails_loud() {
    local iso="$WORKDIR/iso-no-fragment" rc=0 out src="${PLAN_SH%/*}"
    command mkdir -p "$iso"
    setup_over_threshold
    command cp "$PLAN_SH" "$src/sizing.sh" "$src/loc-attributes-awk.sh" "$src/int-env.sh" "$iso/"
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$iso/plan-lens.sh" "$LIST" 2>/dev/null)" || rc=$?
    assert_equals "0" "$rc" "control: the copied script runs with its fragment beside it"
    assert_contains "$out" "file-length" "control: and it sizes the file"

    command rm "${iso:?}/int-env.sh"
    rc=0
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$iso/plan-lens.sh" "$LIST" 2>"$iso/err")" || rc=$?
    assert_equals "2" "$rc" "a missing int-env.sh exits 2"
    assert_equals "" "$out" "a missing int-env.sh prints no row"
    assert_contains "$(command cat "$iso/err")" "plan-lens: cannot load $iso/int-env.sh" "the error names the fragment"
}

# --- planned NEW files (#1279) ----------------------------------------------
# A planned file that does not exist yet used to be dropped by the measure
# engine, so its estimate was never graded: a 1500-line new file passed the lens
# clean, at exit 0, indistinguishable from a file under budget (the #538/#571
# inert-gate shape). These pin all three dispositions — over budget emits, under
# budget is silent, no estimate says "not sized" — on BOTH runtimes, plus the
# issue's own mixed list.

# The issue's repro: one existing file and one new file in the SAME list. The
# existing file's row must survive (the fix may not trade one row for another).
test_plan_lens_sizes_a_planned_new_file() {
    setup_near_budget
    local new="$WORKDIR/brand_new_main.py" est="$WORKDIR/est-new.tsv"
    # The trailing UNSIZED file puts a stderr note AFTER two stdout rows, so
    # parity (which compares the interleaved stream) pins the emission order --
    # python's block-buffered stdout otherwise hoists the note above the rows.
    local unsized="$WORKDIR/unsized_new.py"
    command printf '%s\n%s\n%s\n' "$NEAR_FILE" "$new" "$unsized" >"$PLAN_LIST"
    command printf '200\t%s\n1500\t%s\n' "$NEAR_FILE" "$new" >"$est"

    run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    local new_row
    new_row="$(command printf '%s\n' "$PLAN_OUT" | command awk -F'\t' -v f="$new" '$1 == f')"
    assert_contains "$new_row" "size-headroom" \
        "a planned new file whose estimate is over budget gets a size-headroom row"
    assert_contains "$new_row" "new file (py)" \
        "the row says it is a NEW file and names the language the budget came from"
    assert_contains "$new_row" "over the 800 high budget" \
        "a 1500-line estimate is graded against the py HIGH budget"
    assert_contains "$new_row" "HIGH" "over the high budget is HIGH"
    assert_contains "$PLAN_OUT" "projecting 660" \
        "the existing file's headroom row still fires beside the new one"
    assert_contains "$PLAN_OUT" "$unsized does not exist and has no estimate" \
        "the unsized new file in the same list is named, not dropped"
}

# Under budget is genuinely fine and stays silent; a new file with no estimate
# cannot be sized at all and says so. Asserted on the same list so the estimate,
# not the fixture, is the variable.
test_plan_lens_new_file_under_budget_or_unsized() {
    local small="$WORKDIR/small_new.py" bare="$WORKDIR/bare_new.py"
    local list="$WORKDIR/new-list.txt" est="$WORKDIR/est-new-small.tsv"
    command printf '%s\n%s\n' "$small" "$bare" >"$list"
    make_estimate "$est" "$small" 300

    run_plan "$list" "$est"
    assert_plan_parity
    assert_not_contains "$PLAN_OUT" "size-headroom" \
        "a new file whose estimate stays under budget emits no row"
    assert_not_contains "$PLAN_OUT" "$small does not exist" \
        "a new file WITH an estimate is sized, not reported as unsized"
    assert_contains "$PLAN_OUT" "$bare does not exist and has no estimate -- not sized" \
        "a new file with no estimate says it was not sized, never reads as fine"
    assert_not_contains "$PLAN_OUT" "no path listed" \
        "a list of planned new files with an estimate is not 'scanning nothing'"
}

# Prose classification is a fact about the PATH, so it reaches a file that does
# not exist yet: a new agent definition is graded by the agent budget.
test_plan_lens_new_prose_file_is_classified() {
    local agents="$WORKDIR/newp/agents" list="$WORKDIR/new-prose.txt"
    local est="$WORKDIR/est-new-prose.tsv"
    command mkdir -p "$agents"
    command printf '%s\n' "$agents/fresh.md" >"$list"
    make_estimate "$est" "$agents/fresh.md" 900

    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "new file (agent definition)" \
        "a new agent definition is classified by type, not sized as generic md"
}

# The new-file arm's other two outcomes: an estimate between the warn and high
# budgets is the MEDIUM warning band, and the min-estimate floor still silences.
test_plan_lens_new_file_warning_band_and_floor() {
    local new="$WORKDIR/mid_new.py" list="$WORKDIR/mid-list.txt" est="$WORKDIR/est-mid.tsv"
    command printf '%s\n' "$new" >"$list"
    make_estimate "$est" "$new" 600

    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "over the 500 warning budget" \
        "an estimate between warn and high is graded against the WARNING budget"
    assert_contains "$PLAN_OUT" "MEDIUM" "the warning band is MEDIUM"

    PLAN_HEADROOM_MIN_ESTIMATE=700 run_plan "$list" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "a new-file estimate under PLAN_HEADROOM_MIN_ESTIMATE stays silent"

    # The floor is inclusive: an estimate EQUAL to it clears it (`< min`).
    PLAN_HEADROOM_MIN_ESTIMATE=600 run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "over the 500 warning budget" \
        "an estimate exactly AT the floor still fires"
}

# The new-file arm's exact boundaries, against the py 500/800 budgets: AT the
# warning budget is silent (`<= warn`), one over is MEDIUM; AT the high budget
# is still MEDIUM (`> high`), one over is HIGH. Parity pins both runtimes.
test_plan_lens_new_file_band_boundaries() {
    local new="$WORKDIR/edge_new.py" list="$WORKDIR/edge-list.txt" est="$WORKDIR/est-edge.tsv"
    command printf '%s\n' "$new" >"$list"

    make_estimate "$est" "$new" 500
    run_plan "$list" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" "an estimate AT the warning budget is silent"

    make_estimate "$est" "$new" 501
    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "over the 500 warning budget" "one over the warning budget fires"
    assert_contains "$PLAN_OUT" "MEDIUM" "one over the warning budget is MEDIUM"

    make_estimate "$est" "$new" 800
    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "MEDIUM" "an estimate AT the high budget is still MEDIUM"

    make_estimate "$est" "$new" 801
    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "over the 800 high budget" "one over the high budget is graded HIGH"
    assert_contains "$PLAN_OUT" "HIGH" "one over the high budget is HIGH"
}

# An engine that is PRESENT but FAILS is distinct from an absent one (pinned by
# test_plan_lens_fails_loud_without_engine). plan-lens.sh now captures the
# engine's output; a failed run must exit 2 with no rows in BOTH runtimes, never
# an empty scan at exit 0.
test_plan_lens_fails_loud_when_engine_fails() {
    local iso="$WORKDIR/iso-failing" rc=0 out
    command mkdir -p "$iso"
    setup_near_budget
    command cp "$PLAN_SH" "${PLAN_SH%/*}/int-env.sh" "$iso/"
    command printf '#!/usr/bin/env bash\necho "stub engine failure" >&2\nexit 3\n' >"$iso/sizing.sh"
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$iso/plan-lens.sh" "$PLAN_LIST" 2>/dev/null)" || rc=$?
    assert_equals "2" "$rc" "bash: a failing engine exits 2"
    assert_equals "" "$out" "bash: a failing engine emits no rows"
    if [ "$HAVE_PY" = "1" ]; then
        command cp "$PLAN_PY" "$iso/"
        command printf 'import sys\nsys.stderr.write("stub engine failure\\n")\nsys.exit(3)\n' >"$iso/sizing.py"
        rc=0
        out="$(command python3 "$iso/plan-lens.py" "$PLAN_LIST" 2>/dev/null)" || rc=$?
        assert_equals "2" "$rc" "python: a failing engine exits 2"
        assert_equals "" "$out" "python: a failing engine emits no rows"
    fi
}

# The "not sized" note reflects a caller-supplied path to the terminal, so it is
# sanitized like the shape guard: control bytes and bidi overrides are stripped,
# identically in both runtimes (parity compares the interleaved stderr).
test_plan_lens_unsized_note_is_sanitized() {
    local rtlo esc bad list="$WORKDIR/hostile-list.txt"
    rtlo="$(command printf '\342\200\256')"
    esc="$(command printf '\033')"
    bad="$WORKDIR/evil${rtlo}yp.${esc}[31mnew.py"
    # An existing (silent, no-estimate) file keeps the shape guard quiet: its
    # warning names its own file, which differs by runtime by design.
    setup_near_budget
    command printf '%s\n%s\n' "$NEAR_FILE" "$bad" >"$list"
    run_plan "$list"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "does not exist and has no estimate" \
        "the hostile unsized path still gets its note"
    assert_not_contains "$PLAN_OUT" "$rtlo" "the bidi override is stripped from the note"
    assert_not_contains "$PLAN_OUT" "$esc" "the ESC byte is stripped from the note"
}

# The guard's widening is scoped to ESTIMATED paths: a list of missing paths
# with no estimate still warns that nothing resolves, and still exits 0.
test_plan_lens_unestimated_missing_list_still_warns() {
    local list="$WORKDIR/gone-list.txt" rc=0
    command printf '%s\n' "$WORKDIR/gone_a.py" "$WORKDIR/gone_b.py" >"$list"
    # No parity assertion: the guard names its own file (plan-lens.sh vs
    # plan-lens.py), so the warning differs by design -- assert it in each.
    run_plan "$list"
    assert_contains "$PLAN_OUT" "no path listed" \
        "missing paths with no estimate are not counted as resolved (bash)"
    if [ "$HAVE_PY" = "1" ]; then
        assert_contains "$PLAN_PY_OUT" "no path listed" \
            "missing paths with no estimate are not counted as resolved (python)"
    fi
    PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$list" >/dev/null 2>&1 || rc=$?
    assert_equals "0" "$rc" "the nothing-resolves warning leaves the exit code at 0"
}

# A listed DIRECTORY exists but is not a file: measure mode skips it (it is not
# a planned new file), so it is neither sized as 0 lines nor called "new".
test_measure_mode_skips_a_directory() {
    # A regular file rides in the same list as the POSITIVE CONTROL: without it,
    # an engine that crashed or never ran would also emit nothing for the
    # directory, and the assertion could not tell a correct skip from no scan.
    local dir="$WORKDIR/a_dir.py" ctl="$WORKDIR/ctl.py" list="$WORKDIR/dir-list.txt"
    local m_out rc=0
    command mkdir -p "$dir"
    make_py_file "$ctl" 3
    command printf '%s\n%s\n' "$dir" "$ctl" >"$list"
    m_out="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" --measure "$list" 2>/dev/null)" || rc=$?
    assert_equals "0" "$rc" "measure mode exits 0 on a list holding a directory (bash)"
    assert_contains "$m_out" "$(command printf '%s\t' "$ctl")" \
        "the regular file in the same list IS measured (the scan ran)"
    assert_not_contains "$m_out" "$dir" "measure mode emits no record for a directory (bash)"
    if [ "$HAVE_PY" = "1" ]; then
        assert_equals "$m_out" "$(command python3 "$SIZING_PY" --measure "$list" 2>/dev/null || true)" \
            "the directory is skipped identically in python"
    fi
}

# The seam itself: measure mode emits a zero-line record for a missing path, in
# both runtimes, while the REVIEW lens still skips it (a deleted file there).
test_measure_mode_records_a_missing_path() {
    local gone="$WORKDIR/not_yet.py" list="$WORKDIR/missing-list.txt" m_out r_out
    command printf '%s\n' "$gone" >"$list"
    m_out="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" --measure "$list" 2>/dev/null || true)"
    assert_contains "$m_out" "$(command printf '%s\t0\t0\t0\t0\t0\tpy\t' "$gone")" \
        "measure mode records a missing path as a zero-line py file"
    if [ "$HAVE_PY" = "1" ]; then
        assert_equals "$m_out" "$(command python3 "$SIZING_PY" --measure "$list" 2>/dev/null || true)" \
            "the missing-path record is byte-identical across runtimes"
    fi
    r_out="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" "$list" 2>/dev/null || true)"
    assert_equals "" "$r_out" "review mode still emits nothing for a missing path"
}

# A line carrying a tab is refused before sizing, in BOTH runtimes (#1639). The
# python primary crashed on it; the bash fallback was worse: it dropped the
# shifted record and exited 0, so the bad list read as a clean scan.
test_plan_lens_rejects_a_tab_in_the_file_list() {
    local list="$WORKDIR/tab-list.txt" out rc=0
    setup_over_threshold
    command printf '%s\n\n%s\t10\tx\n' "$OVER_FILE" "$OVER_FILE" >"$list"
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$list" 2>&1)" || rc=$?
    assert_equals "1" "$rc" "bash: a tab in the file list exits 1"
    assert_contains "$out" "line 3 of $list contains a tab" "bash: the error names the line"
    assert_contains "$out" "Expected one path per line" "bash: the error says what was expected"
    assert_not_contains "$out" "file-length" "bash: the valid first line is not sized either"
    if [ "$HAVE_PY" = "1" ]; then
        rc=0
        # Parity on everything but the tool's own name.
        PLAN_PY_OUT="$(command python3 "$PLAN_PY" "$list" 2>&1)" || rc=$?
        assert_equals "1" "$rc" "python: a tab in the file list exits 1"
        assert_equals "${out//plan-lens.sh/plan-lens}" "${PLAN_PY_OUT//plan-lens.py/plan-lens}" \
            "the tab error is worded identically in both runtimes"
    fi
}

# The tab error echoes caller input, so it must strip terminal controls in bash
# too; and a diff header that carries a tab is still reported as a DIFF.
test_plan_lens_tab_error_is_sanitized_and_yields_to_the_diff_error() {
    local list="$WORKDIR/tab-hostile.txt" out esc rtlo
    esc="$(command printf '\033')"
    rtlo="$(command printf '\342\200\256')"
    command printf 'a%s[31m%sb.py\t10\n' "$esc" "$rtlo" >"$list"
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$list" 2>&1 || true)"
    assert_contains "$out" "Offending line: a[31mb.py" "bash: the hostile line is still named"
    assert_not_contains "$out" "$esc" "bash: the ESC byte is stripped from the tab error"
    assert_not_contains "$out" "$rtlo" "bash: the bidi override is stripped from the tab error"
    if [ "$HAVE_PY" = "1" ]; then
        PLAN_PY_OUT="$(command python3 "$PLAN_PY" "$list" 2>&1 || true)"
        assert_equals "${out//plan-lens.sh/plan-lens}" "${PLAN_PY_OUT//plan-lens.py/plan-lens}" \
            "the sanitized tab error is identical in both runtimes"
    fi
    command printf -- '--- a/x.py\t2026-01-01\n' >"$list"
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$list" 2>&1 || true)"
    assert_contains "$out" "looks like a DIFF" "bash: a diff header with a tab is reported as a diff"
}

# A name holding a literal backslash-t has no tab, so it must be sized like any
# other. awk -v expanded it into a real one, and the bash record check then
# refused the whole list. The estimate row covers the lookup by path as well.
test_plan_lens_backslash_path_is_kept_verbatim() {
    local odd="$WORKDIR/a\\tb.py" list="$WORKDIR/bs-list.txt" est="$WORKDIR/bs-est.tsv"
    local stat="$WORKDIR/bs-numstat.tsv" review
    make_py_file "$odd" 780
    command printf '%s\n' "$odd" >"$list"
    command printf '100\t%s\n' "$odd" >"$est"
    # The review lens reads a real 3-column numstat, not the plan's 2-column shape.
    command printf '100\t0\t%s\n' "$odd" >"$stat"
    # SIZING_FORCE_BASH too, or sizing.sh hands the measurement to python.
    SIZING_FORCE_BASH=1 run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "$odd" "the path is reported verbatim"
    assert_contains "$PLAN_OUT" "this plan adds ~100 more" "the estimate for the path is found"
    review="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" "$list" "$stat" 2>&1 || true)"
    assert_contains "$review" "$odd" "the review lens reports the path verbatim (bash)"
    assert_contains "$review" "which added 100 more lines" "the numstat row for the path is found (bash)"
    if [ "$HAVE_PY" = "1" ]; then
        assert_equals "$(command python3 "$SIZING_PY" "$list" "$stat" 2>&1 || true)" "$review" \
            "the review lens agrees across runtimes on a backslash path"
    fi
}

# A record the engine garbled is fatal and named, never dropped and never a
# traceback (#1639). The GOOD record comes first and is over budget, so a scanner
# that validated row by row would leak its finding before failing.
test_plan_lens_malformed_record_is_fatal_and_named() {
    local iso="$WORKDIR/iso-garbled" rc out shape esc rtlo
    esc="$(command printf '\033')"
    rtlo="$(command printf '\342\200\256')"
    command mkdir -p "$iso"
    setup_over_threshold
    command cp "$PLAN_SH" "${PLAN_SH%/*}/int-env.sh" "$PLAN_PY" "$iso/"
    for shape in word negative decimal budget sign empty hostile short long; do
        {
            command printf '%s\t900\t900\t4\t0\t0\tpy\t500\t800\t0\t0\t\t\n' "$OVER_FILE"
            case "$shape" in
                word) command printf 'garbled.py\t9\tx\t4\t0\t0\tpy\t500\t800\t0\t0\t\t\n' ;;
                negative) command printf 'garbled.py\t9\t-1\t4\t0\t0\tpy\t500\t800\t0\t0\t\t\n' ;;
                decimal) command printf 'garbled.py\t9\t9\t4\t0\t0\tpy\t500\t800.0\t0\t0\t\t\n' ;;
                sign) command printf 'garbled.py\t9\t9\t4\t0\t0\tpy\t500\t800\t-\t0\t\t\n' ;;
                budget) command printf 'garbled.py\t9\t9\t4\t0\t0\tpy\t500\t800\t0\tn/a\t\t\n' ;;
                empty) command printf 'garbled.py\t\t9\t4\t0\t0\tpy\t500\t800\t0\t0\t\t\n' ;;
                hostile) command printf 'garbled.py\t9\t%s[31m%sx\n' "$esc" "$rtlo" ;;
                short) command printf 'garbled.py\t9\t9\n' ;;
                long) command printf 'garbled.py\t9\t9\t4\t0\t0\tpy\t500\t800\t0\t0\t\t\textra\n' ;;
            esac
        } >"$iso/records.tsv"
        command printf 'cat "%s"\n' "$iso/records.tsv" >"$iso/sizing.sh"
        command printf 'import sys\nsys.stdout.write(open("%s").read())\n' "$iso/records.tsv" >"$iso/sizing.py"
        rc=0
        out="$(PLAN_LENS_FORCE_BASH=1 command bash "$iso/plan-lens.sh" "$LIST" 2>&1)" || rc=$?
        assert_equals "2" "$rc" "bash: a malformed record exits 2 ($shape)"
        assert_contains "$out" "Offending record: garbled.py" "bash: the error names the record ($shape)"
        assert_not_contains "$out" "file-length" "bash: no partial report ($shape)"
        assert_not_contains "$out" "$esc" "bash: no ESC byte in the record error ($shape)"
        assert_not_contains "$out" "$rtlo" "bash: no bidi override in the record error ($shape)"
        if [ "$HAVE_PY" = "1" ]; then
            rc=0
            PLAN_PY_OUT="$(command python3 "$iso/plan-lens.py" "$LIST" 2>&1)" || rc=$?
            assert_equals "2" "$rc" "python: a malformed record exits 2 ($shape)"
            assert_equals "$out" "$PLAN_PY_OUT" "the record error is identical in both runtimes ($shape)"
        fi
    done
}

# A negative threshold override reaches the record as given. It is not a garbled
# record: the list is still sized (#1639 review).
test_plan_lens_negative_threshold_is_not_a_garbled_record() {
    local src="$WORKDIR/negbudget.py" list="$WORKDIR/negbudget-list.txt"
    make_py_file "$src" 20
    command printf '%s\n' "$src" >"$list"
    REVIEW_LOC_WARN=-1 SIZING_FORCE_BASH=1 run_plan "$list"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "already over its warning budget: 40 production LOC (>-1)" \
        "a negative warning budget is graded, not refused"
}

# A malformed threshold override falls back to the default, and an integer in any
# spelling int() accepts is honored, on the all-bash path (#1652). The 20-line
# fixture is under every honored budget, so awk grading `abc` against 0 shows as a
# false `(>0)` row. The 1000-line one is over 500 and 600, so it shows which
# budget was used.
test_plan_lens_malformed_threshold_override_matches_python() {
    local small="$WORKDIR/ovr-small.py" big="$WORKDIR/ovr-big.py"
    local list="$WORKDIR/ovr-list.txt" value want rc
    make_py_file "$small" 10
    make_py_file "$big" 500
    command printf '%s\n' "$small" "$big" >"$list"
    while IFS='|' read -r value want; do
        REVIEW_LOC_WARN="$value" REVIEW_LOC_HIGH=5000 SIZING_FORCE_BASH=1 run_plan "$list"
        assert_plan_parity
        assert_not_contains "$PLAN_OUT" "$small" "REVIEW_LOC_WARN='$value' leaves a small file silent"
        if [ -n "$want" ]; then
            assert_contains "$PLAN_OUT" "1000 production LOC (>$want)" "REVIEW_LOC_WARN='$value' grades against $want"
        else
            assert_equals "" "$PLAN_OUT" "REVIEW_LOC_WARN='$value' is over every file"
        fi
        rc=0
        REVIEW_LOC_WARN="$value" SIZING_FORCE_BASH=1 PLAN_LENS_FORCE_BASH=1 \
            command bash "$PLAN_SH" "$list" >/dev/null 2>&1 || rc=$?
        assert_equals "0" "$rc" "bash: REVIEW_LOC_WARN='$value' exits 0"
        if [ "$HAVE_PY" = "1" ]; then
            rc=0
            REVIEW_LOC_WARN="$value" command python3 "$PLAN_PY" "$list" >/dev/null 2>&1 || rc=$?
            assert_equals "0" "$rc" "python: REVIEW_LOC_WARN='$value' exits 0"
        fi
    done <<'EOF'
abc|500
12abc|500
5.5|500
1__0|500
_600|500
600_|500
+|500
500 |500
 +600 |600
0600|600
6_00|600
99999999999999999999|
EOF

    # Zero is a real budget, not a missing one: every file is over it.
    for value in 0 000 -0; do
        REVIEW_LOC_WARN="$value" REVIEW_LOC_HIGH=5000 SIZING_FORCE_BASH=1 run_plan "$list"
        assert_plan_parity
        assert_contains "$PLAN_OUT" "20 production LOC (>0" "REVIEW_LOC_WARN='$value' grades against 0"
    done
}

# The bash body splits records on \037 with the path last, so a \037 in the path
# itself stays in the path instead of shifting the columns.
test_plan_lens_unit_separator_path_is_kept_verbatim() {
    local odd list="$WORKDIR/us-list.txt"
    odd="$WORKDIR/a$(command printf '\037')b.py"
    make_py_file "$odd" 900
    command printf '%s\n' "$odd" >"$list"
    SIZING_FORCE_BASH=1 run_plan "$list"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "$(command printf '%s\t1\tfile-length\t' "$odd")" \
        "a path holding a unit separator is reported verbatim"
}

# The record check itself failing is not a clean scan (#1639). The stub fails only
# that awk call, recognised by its field-count test, and passes the rest through.
test_plan_lens_record_check_failure_is_fatal() {
    local stub="$WORKDIR/awk-stub" real rc=0 out
    real="$(command -v awk)"
    setup_over_threshold
    command mkdir -p "$stub"
    command printf '#!/usr/bin/env bash\ncase "$*" in *"NF == 13"*) cat >/dev/null; exit 1 ;; esac\nexec "%s" "$@"\n' \
        "$real" >"$stub/awk"
    command chmod +x "$stub/awk"
    out="$(command env -uBASH_ENV PATH="$stub:$PATH" PLAN_LENS_FORCE_BASH=1 \
        bash "$PLAN_SH" "$LIST" 2>&1)" || rc=$?
    assert_equals "2" "$rc" "bash: a failed record check exits 2"
    assert_contains "$out" "could not check the sizing records (awk exit 1)" "bash: the error says which step failed"
    assert_not_contains "$out" "file-length" "bash: no finding is reported"
}

# An EMPTY field must not shift the record (#1639). A file of no known language
# has an empty `lang`; bash's tab-IFS `read` collapsed it, and the file was graded
# against a budget of 0 ("500 is already over its high budget ... (>0)").
test_plan_lens_unknown_language_keeps_its_columns() {
    local mk="$WORKDIR/Makefile" list="$WORKDIR/mk-list.txt"
    make_md_file "$mk" 900
    command printf '%s\n' "$mk" >"$list"
    run_plan "$list"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "this file is already over its high budget: 900 production LOC (>800)" \
        "a file with no language is graded against the default budget"
    make_md_file "$mk" 20
    run_plan "$list"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" "a small file with no language is silent"
}

run_test test_plan_lens_tolerates_malformed_estimate_rows "#756: a malformed estimate row is skipped, not fatal and not growth"
run_test test_plan_lens_negative_estimates_are_malformed "#756: a negative estimate is malformed in BOTH runtimes (cycle-3 drift)"
run_test test_plan_lens_env_override_is_validated "#756: a malformed/negative env override falls back, never inverts the floor"
run_test test_plan_lens_missing_fragment_fails_loud "#1661: a missing int-env.sh exits 2 with no rows"
run_test test_plan_lens_usage_contract "#756: plan-lens usage / missing-file / empty-list contract"
run_test test_measure_record_fields_agree_across_runtimes "#756: the measure record's unconsumed fields are pinned across runtimes"
run_test test_measure_mode_does_not_disturb_review_output "#756 AC6: the review lens is unchanged by the measure-mode seam"
run_test test_plan_lens_sizes_a_planned_new_file "#1279: a planned new file over budget gets a row, beside the existing file's"
run_test test_plan_lens_new_file_under_budget_or_unsized "#1279: a new file under budget is silent; one with no estimate says 'not sized'"
run_test test_plan_lens_new_prose_file_is_classified "#1279: a new prose file is classified by its path"
run_test test_measure_mode_records_a_missing_path "#1279: measure mode records a missing path; review mode still skips it"
run_test test_plan_lens_new_file_warning_band_and_floor "#1279: a new file in the warning band is MEDIUM; the min-estimate floor still silences"
run_test test_plan_lens_unestimated_missing_list_still_warns "#1279: unestimated missing paths still trip the nothing-resolves warning"
run_test test_measure_mode_skips_a_directory "#1279: a listed directory is skipped, not measured as a new file"
run_test test_plan_lens_new_file_band_boundaries "#1279: the new-file arm's warn/high boundaries are exact in both runtimes"
run_test test_plan_lens_fails_loud_when_engine_fails "#1279: a present-but-failing engine exits 2 with no rows in both runtimes"
run_test test_plan_lens_unsized_note_is_sanitized "#1279: the 'not sized' note strips control and bidi bytes identically"
run_test test_plan_lens_rejects_a_tab_in_the_file_list "#1639: a tab in the file list exits 1 and names the line, in both runtimes"
run_test test_plan_lens_tab_error_is_sanitized_and_yields_to_the_diff_error "#1639: the bash tab error strips terminal controls, and a diff header with a tab is still a diff"
run_test test_plan_lens_backslash_path_is_kept_verbatim "#1639: a literal backslash in a path is not an escape, in either runtime"
run_test test_plan_lens_malformed_record_is_fatal_and_named "#1639: a malformed sizing record exits 2, is named, and leaves no partial report"
run_test test_plan_lens_negative_threshold_is_not_a_garbled_record "#1639: a negative threshold override is graded, not refused as a garbled record"
run_test test_plan_lens_malformed_threshold_override_matches_python "#1652: a malformed threshold override falls back to the default in both runtimes"
run_test test_plan_lens_unit_separator_path_is_kept_verbatim "#1639: a unit separator in a path does not shift the bash record"
run_test test_plan_lens_record_check_failure_is_fatal "#1639: a failed record check exits 2 with no rows"
run_test test_plan_lens_unknown_language_keeps_its_columns "#1639: an empty lang field does not shift the bash record"
generate_report
