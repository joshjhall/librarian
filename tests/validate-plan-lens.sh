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

# Read only by the fragments.
# shellcheck disable=SC2034
{
    SIZING_SH="$REPO_ROOT/plugins/workflow/skills/ship-issue/sizing.sh"
    SIZING_PY="$REPO_ROOT/plugins/workflow/skills/ship-issue/sizing.py"
}
PLAN_SH="$REPO_ROOT/plugins/workflow/skills/ship-issue/plan-lens.sh"
PLAN_PY="$REPO_ROOT/plugins/workflow/skills/ship-issue/plan-lens.py"

# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"
# shellcheck source=tests/lib/plan-lens-sandbox.sh
source "$SCRIPT_DIR/lib/plan-lens-sandbox.sh"

test_suite "next-issue plan-lens sizing scanner (#756)"

# Explicit and ordered, never a glob: source_fragments fails the suite when a
# fragment on disk is unlisted or a listed one is missing.
source_fragments "$SCRIPT_DIR/plan-lens" \
    10-dispositions.sh \
    20-estimate-sidecar.sh \
    30-fail-loud.sh \
    40-measure-mode.sh \
    50-planned-new-files.sh \
    60-record-parsing.sh \
    70-budget-overrides.sh

run_fragment_test test_plan_lens_headroom_fires_on_projection "#756 AC2: an under-budget file whose projection crosses emits size-headroom"
run_fragment_test test_plan_lens_small_estimate_stays_silent "#756 AC2: the same file with a small estimate stays silent (estimate is the variable)"
run_fragment_test test_plan_lens_ample_headroom_stays_silent "#756: a projection that stays under budget is silent (distinct guard from the floor)"
run_fragment_test test_plan_lens_headroom_floor_is_honored "#756: PLAN_HEADROOM_MIN_ESTIMATE is a real boundary"
run_fragment_test test_plan_lens_already_over_is_raised_regardless "#756 AC3: an already-over file is raised regardless of estimate"
run_fragment_test test_plan_lens_without_estimates_is_informational "#756 AC4: no sidecar -> informational, and no headroom rows"
run_fragment_test test_plan_lens_distinguishes_zero_from_absent "#756: a sidecar naming no growth reads differently from no sidecar"
run_fragment_test test_plan_lens_classifies_prose_by_type "#756: prose classification reaches the plan lens (#724 does not regress)"
run_fragment_test test_plan_lens_high_band_on_projection "#756: a projection over the HIGH threshold is HIGH, not MEDIUM"
run_fragment_test test_plan_lens_high_band_on_already_over "#756: an already-over file past HIGH is HIGH (both arms)"
run_fragment_test test_plan_lens_brace_rename_shape "#756: the {old => new} segment rename shape resolves (2nd git rename form)"
run_fragment_test test_plan_lens_accepts_numstat_shape "#756 AC1: the sidecar accepts a real numstat file and is rename-aware"
run_fragment_test test_plan_lens_fails_loud_without_engine "#756: no LOC engine exits 2, never 0-with-no-findings"
run_fragment_test test_plan_lens_tolerates_malformed_estimate_rows "#756: a malformed estimate row is skipped, not fatal and not growth"
run_fragment_test test_plan_lens_negative_estimates_are_malformed "#756: a negative estimate is malformed in BOTH runtimes (cycle-3 drift)"
run_fragment_test test_plan_lens_env_override_is_validated "#756: a malformed/negative env override falls back, never inverts the floor"
run_fragment_test test_plan_lens_missing_fragment_fails_loud "#1661: a missing int-env.sh exits 2 with no rows"
run_fragment_test test_plan_lens_usage_contract "#756: plan-lens usage / missing-file / empty-list contract"
run_fragment_test test_measure_record_fields_agree_across_runtimes "#756: the measure record's unconsumed fields are pinned across runtimes"
run_fragment_test test_measure_mode_does_not_disturb_review_output "#756 AC6: the review lens is unchanged by the measure-mode seam"
run_fragment_test test_plan_lens_sizes_a_planned_new_file "#1279: a planned new file over budget gets a row, beside the existing file's"
run_fragment_test test_plan_lens_new_file_under_budget_or_unsized "#1279: a new file under budget is silent; one with no estimate says 'not sized'"
run_fragment_test test_plan_lens_new_prose_file_is_classified "#1279: a new prose file is classified by its path"
run_fragment_test test_measure_mode_records_a_missing_path "#1279: measure mode records a missing path; review mode still skips it"
run_fragment_test test_plan_lens_new_file_warning_band_and_floor "#1279: a new file in the warning band is MEDIUM; the min-estimate floor still silences"
run_fragment_test test_plan_lens_unestimated_missing_list_still_warns "#1279: unestimated missing paths still trip the nothing-resolves warning"
run_fragment_test test_measure_mode_skips_a_directory "#1279: a listed directory is skipped, not measured as a new file"
run_fragment_test test_plan_lens_new_file_band_boundaries "#1279: the new-file arm's warn/high boundaries are exact in both runtimes"
run_fragment_test test_plan_lens_fails_loud_when_engine_fails "#1279: a present-but-failing engine exits 2 with no rows in both runtimes"
run_fragment_test test_plan_lens_unsized_note_is_sanitized "#1279: the 'not sized' note strips control and bidi bytes identically"
run_fragment_test test_plan_lens_rejects_a_tab_in_the_file_list "#1639: a tab in the file list exits 1 and names the line, in both runtimes"
run_fragment_test test_plan_lens_tab_error_is_sanitized_and_yields_to_the_diff_error "#1639: the bash tab error strips terminal controls, and a diff header with a tab is still a diff"
run_fragment_test test_plan_lens_backslash_path_is_kept_verbatim "#1639: a literal backslash in a path is not an escape, in either runtime"
run_fragment_test test_plan_lens_malformed_record_is_fatal_and_named "#1639: a malformed sizing record exits 2, is named, and leaves no partial report"
run_fragment_test test_plan_lens_negative_threshold_is_not_a_garbled_record "#1639: a negative threshold override is graded, not refused as a garbled record"
run_fragment_test test_plan_lens_malformed_threshold_override_matches_python "#1652: a malformed threshold override falls back to the default in both runtimes"
run_fragment_test test_plan_lens_unit_separator_path_is_kept_verbatim "#1639: a unit separator in a path does not shift the bash record"
run_fragment_test test_plan_lens_record_check_failure_is_fatal "#1639: a failed record check exits 2 with no rows"
run_fragment_test test_plan_lens_unknown_language_keeps_its_columns "#1639: an empty lang field does not shift the bash record"
generate_report
