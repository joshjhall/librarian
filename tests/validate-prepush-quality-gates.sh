#!/usr/bin/env bash
# bin/prepush-quality-gates.sh — the lefthook pre-push entry point (#1020).
#
# The wrapper turns git's pre-push stdin into a changed-path list and hands it
# to `run-all.sh --parallel --changed-files <list>`. Its safety property is one
# direction only: when it cannot decide the pushed range it must run the FULL
# suite, never less. So every undecidable input below is a required full run,
# and the decidable ones must produce exactly the right list.
#
#   - fast-forward push         -> diff <remote-sha> <local-sha>
#   - rewritten push (remote sha not an ancestor: rebase + force-push)
#                               -> diff from the merge-base with the base ref,
#                                  so main's commits never widen the list (#1318)
#   - new branch (zero sha)     -> diff from the merge-base with the base ref
#   - pure delete               -> nothing runs (#1054 short-circuit kept)
#   - empty stdin, and the remote has HEAD (up-to-date push) -> nothing runs
#   - any other empty stdin, garbage stdin, an unknown local or remote sha,
#     a new ref with no resolvable base (new or rewritten) -> FULL suite, with the
#     reason printed
#   - no path that starts the suite (docs/ only, or an empty range) -> nothing
#     runs (#1692, #1702)
#   - LIBRARIAN_PREPUSH_FULL=1  -> FULL suite
#   - LIBRARIAN_PREPUSH_SERIAL=1 -> no --parallel
#
# The wrapper and the delete guard are COPIED into a sandbox repo (the wrapper
# derives its repo from its own location), and run-all.sh is replaced by a stub
# via PREPUSH_RUN_ALL that records the argv and the list it was handed. No
# network; git only against the sandbox.
#
# Pure bash + coreutils + git; bash-3.2 clean.
#
# THIS FILE IS A THIN ENTRY POINT (#1707, the #564 split-suite shape). The cases
# live in tests/prepush-quality-gates/, and the fixture repo and shared helpers in
# tests/lib/prepush-quality-gates-sandbox.sh. The cases share that one repo and
# change it, so keep the dispatch order below.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck disable=SC2034  # read by the sourced sandbox and fragments
{
    WRAPPER="$REPO_ROOT/bin/prepush-quality-gates.sh"
    GUARD="$REPO_ROOT/bin/push-is-pure-delete.sh"
}

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "pre-push quality-gates wrapper (#1020)"

# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"
# shellcheck source=tests/lib/prepush-quality-gates-sandbox.sh
source "$SCRIPT_DIR/lib/prepush-quality-gates-sandbox.sh"

source_fragments "$SCRIPT_DIR/prepush-quality-gates" \
    10-range.sh \
    20-selection.sh \
    30-record.sh \
    40-lefthook.sh

run_fragment_test test_existing_branch_diffs_remote_to_local "existing branch: the list is remote..local"
run_fragment_test test_new_branch_diffs_from_the_merge_base "new branch: the list is merge-base..local"
run_fragment_test test_range_base_reaches_the_runner "the range base reaches the runner, unless refs disagree on it (#1875)"
run_fragment_test test_pure_delete_runs_nothing "pure delete: nothing runs (#1054)"
run_fragment_test test_empty_stdin_runs_full "empty stdin: full suite"
run_fragment_test test_garbage_stdin_runs_full "garbage stdin: full suite"
run_fragment_test test_unknown_local_sha_runs_full "unknown local sha: full suite"
run_fragment_test test_unknown_remote_sha_runs_full "unknown remote sha: full suite"
run_fragment_test test_new_ref_without_base_runs_full "new ref with no resolvable base: full suite"
run_fragment_test test_base_ref_override_is_honoured "PREPUSH_BASE_REF overrides the merge-base ref"
run_fragment_test test_full_override_forces_full_suite "LIBRARIAN_PREPUSH_FULL=1 forces the full suite"
run_fragment_test test_serial_override_drops_parallel "LIBRARIAN_PREPUSH_SERIAL=1 runs serially"
run_fragment_test test_runner_exit_code_propagates "the runner's failure fails the hook"
run_fragment_test test_multi_ref_push_unions_and_skips_deletes "multi-ref push: union of ranges, deletes contribute nothing"
run_fragment_test test_rename_lists_both_paths "rename: both the old and the new path are listed"
run_fragment_test test_deleted_file_is_listed "deleted file: its path is listed"
run_fragment_test test_empty_range_starts_nothing "empty range: nothing runs (#1702)"
run_fragment_test test_paths_that_start_the_suite "start: plugins/, tests/ and every full-suite path, changed or deleted (#1692, #1702)"
run_fragment_test test_paths_that_do_not_start_the_suite "start: docs/ and root config files do not"
run_fragment_test test_a_new_full_suite_path_starts_the_suite "start: a new narrow.sh arm starts the suite with no second edit"
run_fragment_test test_an_undecidable_selection_runs_full "start: an undecidable selection runs the full suite"
run_fragment_test test_a_full_disk_runs_full "start: a change list that cannot be written runs the full suite"
run_fragment_test test_rewound_branch_runs_full "rewound branch: an empty rewritten range runs the full suite"
run_fragment_test test_rebased_force_push_diffs_from_merge_base "rebased force-push: the list is merge-base..local, not old-tip..local (#1318)"
run_fragment_test test_rebase_past_a_stale_origin_main_only_widens "rebase past a stale origin/main: the list only widens"
run_fragment_test test_rewritten_push_replaces_not_unions "rewritten push: the merge-base replaces the old tip, never unions with it"
run_fragment_test test_non_ancestor_without_base_runs_full "non-ancestor remote sha with no resolvable base: full suite"
run_fragment_test test_non_ancestor_honours_base_ref "non-ancestor remote sha: PREPUSH_BASE_REF overrides the merge-base ref"
run_fragment_test test_green_run_is_recorded "record: a green run records its SHA, scope and paths (#1606)"
run_fragment_test test_a_skipped_suite_is_not_recorded "record: a push that starts nothing records nothing"
run_fragment_test test_an_up_to_date_push_starts_nothing "up-to-date push: nothing runs, unless the remote lacks HEAD"
run_fragment_test test_a_follow_up_push_adds_to_the_record "record: a follow-up push adds to the record; an unrecorded one ends the chain"
run_fragment_test test_a_rewritten_push_drops_the_old_record "record: a rewritten push drops the old record"
run_fragment_test test_only_branches_are_recorded "record: a tag push records nothing"
run_fragment_test test_a_run_with_a_skipped_gate_is_not_recorded "record: none when a gate skipped"
run_fragment_test test_an_unreadable_skip_list_is_not_recorded "record: a failed skip filter is not read as no skips"
run_fragment_test test_two_new_branches_keep_both_records "record: two new branches in one push both keep theirs"
run_fragment_test test_a_forced_smoke_run_is_not_recorded "record: a forced smoke tier leaves none"
run_fragment_test test_skips_ok_names_real_stages "record: every SKIPS_OK label is a real stage"
run_fragment_test test_red_run_is_not_recorded "record: a red run leaves none"
run_fragment_test test_untested_tree_is_not_recorded "record: none when the suite did not run on the pushed commit"
run_fragment_test test_a_narrowed_push_waits_for_a_slot "slots: a narrowed push waits for one too (#1604)"
run_fragment_test test_a_tree_changed_during_the_wait_is_not_recorded "record: none when the tree changed while waiting for a slot"
run_fragment_test test_record_failure_never_fails_the_push "record: a failed or disabled record never fails the push"
run_fragment_test test_lefthook_does_not_filter_paths "lefthook: no path filter on the hook, and it is a script"
run_fragment_test test_lefthook_entry_is_exact "lefthook: the entry reads stdin, and only a missing node skips it (#1709)"
run_fragment_test test_lefthook_finds_the_script "lefthook: source_dir leads to the script"
run_fragment_test test_script_passes_everything_through "lefthook: the script passes the remote, the refs and the exit code through"
run_fragment_test test_a_missing_tool_fails_where_required "lefthook: a missing lefthook or node fails where CI requires it (#1708)"
run_fragment_test test_real_lefthook_push "lefthook: a deletion-only push runs the hook; any remote arrives literally; red stays red (#1702)"
run_fragment_test test_lefthook_shows_the_wait "slots: lefthook shows the waiting line at once"
run_fragment_test test_wrapper_is_executable "the wrapper is executable"

generate_report
