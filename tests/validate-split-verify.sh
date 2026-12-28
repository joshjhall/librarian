#!/usr/bin/env bash
# ship-issue non-lossy split verification gate (issue #695, AC8).
#
# A reviewer that suggests a decomposition is cheap to ignore; a reviewer that
# suggests one AND can PROVE the split lost nothing is cheap to accept. That
# proof is split-verify.{py,sh}, and this gate pins its four checks:
#
#   1. LOC CONSERVATION       — content moved, not dropped
#   2. UNIT PRESERVATION      — every top-level unit survives
#   3. FAN-IN RESOLUTION      — no call site left dangling
#   4. MARKDOWN REACHABILITY  — a moved heading is still linked
#
# EVERY CHECK IS PAIRED WITH ITS COUNTER-FIXTURE. A verifier that always reports
# "verified" and one that always reports "lost" are equally useless, and a suite
# that only exercises one direction cannot tell them apart. So each property has
# a lossy fixture that MUST fire and a sound fixture that MUST stay silent, over
# the same shape of split — the fixture pair differs only in the defect.
#
# The markdown pair is the sharpest instance and the one the issue calls out as
# easiest to get wrong: the SAME content is moved out in both cases, and the only
# difference is whether a one-line pointer was left behind. A check that merely
# noticed "content moved" would pass both and prove nothing.
#
# Every case runs against BOTH the Python primary and the bash fallback
# (SPLIT_VERIFY_FORCE_BASH=1), with parity asserted per case.
#
# MUTATION-VERIFIED. Each check was proven tested by breaking it and confirming
# this gate goes red, then reverting:
#   unit preservation  — the `lost` set forced empty        -> unit case red
#   loc conservation   — tolerance raised past the drop     -> loc case red
#   md reachability    — link scan forced to "found"        -> md case red
#   md reachability    — moved-heading set forced empty     -> md case red
#
# Pure bash + coreutils; no node/jq. Uses the shared harness assertions.
#
# THIS FILE IS A THIN ENTRY POINT (#1499, the #564 convention). The cases live in
# per-area fragments under tests/validate-split-verify/, and the shared plumbing
# in tests/lib/split-verify-sandbox.sh. Add a case to the fragment that owns the
# area and dispatch it below. A new fragment also goes in the source_fragments
# list, which fails the suite if a file on disk is unlisted.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

# shellcheck disable=SC2034  # read by the sourced sandbox and fragments
{
    VERIFY_SH="$REPO_ROOT/plugins/workflow/skills/ship-issue/split-verify.sh"
    VERIFY_PY="$REPO_ROOT/plugins/workflow/skills/ship-issue/split-verify.py"
}

test_suite "ship-issue non-lossy split verification (#695 AC8)"

# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"
# Creates $WORKDIR and its cleanup trap, and defines run_verify / assert_parity.
# shellcheck source=tests/lib/split-verify-sandbox.sh
source "$SCRIPT_DIR/lib/split-verify-sandbox.sh"

source_fragments "$SCRIPT_DIR/validate-split-verify" \
    10-units.sh \
    20-swift-ts.sh \
    25-rust-go.sh \
    30-suite-split.sh \
    40-rust-inline-tests.sh \
    50-py-swift-test-class.sh \
    55-container-body.sh \
    60-py-members.sh \
    65-nested-keying.sh \
    70-loc.sh \
    80-fanin-markdown.sh \
    90-memory-bundle.sh \
    95-contract.sh

run_fragment_test test_lost_unit_is_detected "Check 2: a dropped top-level unit is detected and named"
run_fragment_test test_long_lost_list_is_still_reported "Check 2: a lost list larger than the pipe buffer is still reported (#1839)"
run_fragment_test test_sound_split_verifies "Check 2 counter: a sound split verifies clean"
run_fragment_test test_mixed_case_lost_unit_is_detected "mixed-case: a dropped unit in an .PY split is detected and named (#754)"
run_fragment_test test_mixed_case_sound_split_verifies "mixed-case counter: a sound .PY split verifies clean (#754)"
run_fragment_test test_swift_sound_split_verifies "swift: a sound Type+Concern split verifies clean (#728)"
run_fragment_test test_swift_lost_unit_is_detected "swift: a dropped Swift declaration is detected and named (#728)"
run_fragment_test test_swift_reserved_name_and_attribute_paths "swift: reserved-name filter and attribute path in split-verify's own loop (#728)"
run_fragment_test test_swift_attribute_arguments_name_the_unit "swift: an attribute with arguments does not hide its unit (#1587)"
run_fragment_test test_item_on_the_line_closing_an_attribute "swift/rust: a multi-line attribute does not hide the unit on its closing line (#1612)"
run_fragment_test test_ts_sound_split_verifies "ts: a sound types/ + barrel split verifies clean (#755)"
run_fragment_test test_ts_lost_unit_is_detected "ts: a dropped type alias is detected, named, and dangles (#755)"
run_fragment_test test_testfile_sound_split_verifies "Test file: a sound by-suite split of a .test.ts verifies (#851)"
run_fragment_test test_testfile_lost_suite_is_detected "Test file: a dropped describe() suite is named as lost (#851)"
run_fragment_test test_non_testfile_suites_count_as_units_not_loc "Non-test path: describe() suites are units, excluded from LOC only (#851/#1495)"
run_fragment_test test_suite_split_counts_test_units "Suite split: test_* units counted; temp snapshot classified by real path (#1495)"
run_fragment_test test_suite_split_lost_test_is_detected "Suite split: a dropped test_* case is named as lost (#1495)"
run_fragment_test test_backslash_path_is_classified_verbatim "Backslash in a path is not expanded before test-file classification (#1651)"
run_fragment_test test_suite_split_lost_test_at_nontest_paths "Suite split at non-test paths: a dropped test_* is still lost (#1495)"
run_fragment_test test_suite_split_loss_surfaces_as_loc_drift "Suite split: lost test code surfaces as LOC drift at tolerance 0 (#1495)"
run_fragment_test test_malformed_tolerance_still_reports_drift "A malformed SPLIT_LOC_TOLERANCE never passes a lossy split (#1661)"
run_fragment_test test_duplicate_test_unit_names_count_once "Duplicate unit names count once in both runtimes (#1495)"
run_fragment_test test_test_unit_count_for_py_and_go "py/go: the test-unit count agrees across runtimes; none is reported for zero (#1500)"
run_fragment_test test_moved_inline_tests_do_not_mask_a_loc_loss "Tests moved to a test path do not mask a production LOC loss (#1498)"
run_fragment_test test_rust_mod_tests_extraction_verifies "rust: a mod tests; extraction to tests.rs verifies (#1495)"
run_fragment_test test_rust_inline_tests_moved_to_integration "rust: inline mod tests moved to tests/ verifies; a dropped member is lost (#1497)"
run_fragment_test test_shared_production_and_test_name "rust: a name held by a production and a test module is vouched for per kind (#1586)"
run_fragment_test test_py_nested_method_keeps_its_self_receiver "py: a nested class method keeps its self receiver; a first-level one drops it (#1537)"
run_fragment_test test_py_statement_dedent_closes_a_member "py: a statement that dedents out of a member closes it; string text and continuations do not (#1560)"
run_fragment_test test_py_string_text_is_not_a_unit "py: def text inside a string is neither a surviving nor a demanded unit (#1569)"
run_fragment_test test_nested_container_members_keep_their_parent "nested test-container members keep their parent: py, swift, deep, early, collision, chain, form feed (#1510, #1536)"
run_fragment_test test_early_nested_container_keeps_its_parent "rust/swift: a member nested before any first-level one keeps its parent (#1563)"
run_fragment_test test_py_swift_test_class_moved_to_top_level "py/swift: a test class whose tests moved to top level verifies; a dropped one is lost (#1509)"
run_fragment_test test_column_zero_container_body_is_demanded "column-zero statements in a test container span are body; a test attribute is not (#1546)"
run_fragment_test test_suite_split_snapshot_at_test_path "Suite split: a test-path snapshot is classified by its own path (#1495)"
run_fragment_test test_rust_split_is_verified_by_unit_name "Check 2 (rust): impl moves as one unit, named by type (#727)"
run_fragment_test test_go_method_split_is_verified_by_receiver_name "Check 2 (go): a lost receiver method is named Receiver_Method (#727)"
run_fragment_test test_rust_midfile_test_region_in_production_loc "Check 1 (rust): a mid-file test module excludes only itself (#727)"
run_fragment_test test_loc_drift_is_detected "Check 1: a large content drop is detected as LOC drift"
run_fragment_test test_boilerplate_does_not_trip_loc_check "Check 1 counter: re-export boilerplate is tolerated"
run_fragment_test test_dangling_reference_is_detected "Check 3: a dangling call site is detected and named"
run_fragment_test test_unreachable_moved_heading_is_detected "Check 4: prose moved with no link left behind is detected"
run_fragment_test test_dropped_heading_is_unreachable_despite_a_link "Check 4: a heading in NO result file is unreachable despite an unrelated link"
run_fragment_test test_second_destination_needs_its_own_link "Check 4: a link to one destination does not vouch for another (multi-file)"
run_fragment_test test_all_destinations_linked_verifies "Check 4 counter: every destination linked verifies (multi-file)"
run_fragment_test test_linked_moved_heading_passes "Check 4 counter: a one-line pointer makes the move sound"
run_fragment_test test_extracted_concept_without_index_line_is_orphaned "Check 5: an extracted concept with no index line is an orphan (#729)"
run_fragment_test test_extracted_concept_with_index_line_verifies "Check 5 counter: the index line alone clears it (#729)"
run_fragment_test test_subindex_pointer_satisfies_the_invariant "Check 5: a topic sub-index pointer satisfies the invariant (#729)"
run_fragment_test test_preexisting_orphan_is_not_this_tools_business "Check 5 scope: a pre-existing orphan is #669 slice B, not this tool (#729)"
run_fragment_test test_non_bundle_split_is_unaffected "Check 5 guard: a non-bundle split never asks for an index line (#729)"
run_fragment_test test_orphan_list_truncates_at_three_with_a_count "Check 5: the orphan list truncates at 3 with a (+N more) count (#729)"
run_fragment_test test_tsv_contract_is_five_columns "Output honors the 5-column TSV contract"
run_fragment_test test_usage_contract "Usage / missing-file contract"
run_fragment_test test_missing_fragment_fails_loud "A missing sourced fragment fails loud (#1570, #1623, #1661)"

generate_report
