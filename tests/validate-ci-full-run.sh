#!/usr/bin/env bash
# ci-full-run.sh — the merge-queue step's full CI run (#1329).
#
# The merge step trusts this script's exit 0 to mean "the head about to merge
# has a passed FULL run that the required check accepts". Since #1456 that run
# is a RE-RUN of the PR's own pull_request run: the ruleset ignored a
# workflow_dispatch run's Merge gate (PR #1454). The cases pin every way
# exit 0 could be false:
#
#   - REUSE only the LATEST pull_request run, and only when it passed. A green
#     run of another event (the #1454 dispatch) is never reused;
#   - JOIN an in-flight pull_request run rather than start a second one, and
#     CANCEL it only when that very attempt is narrowed (#1860);
#   - RE-RUN a failure whose legs say narrowed, all jobs, and wait until the
#     attempt number moves. A failure whose legs say full is exit 1, whatever
#     the attempt number ("Re-run failed jobs" keeps attempt 2 narrowed);
#   - the PIN: a PR head other than --head, a run for another SHA, no
#     pull_request run at all (exit 6), a re-run that never registers. None may
#     read as a pass;
#   - the BOUND: a run still going at --timeout-min is exit 9, never 0.
#
# `gh`, `date` and `sleep` are stubbed on PATH. The gh stub applies the
# SCRIPT'S OWN --jq expressions with a real jq, so the reductions under test
# are the shipped ones (validate-ci-wait.sh records why a stub-side reduction
# hid a mutation).
#
# Pure bash + jq; bash-3.2 clean.
#
# THIS FILE IS A THIN ENTRY POINT (issue #1461, the #564 split-suite shape). The
# cases live in per-area fragments under tests/validate-ci-full-run/, and the
# stubs and state builders in tests/lib/ci-full-run-sandbox.sh. The explicit
# fragment list below fixes the source order and is guarded, so an unwired
# fragment cannot silently contribute zero tests.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CFR="$REPO_ROOT/plugins/workflow/scripts/ci-full-run.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "ci-full-run.sh (#1329, #1456)"

# shellcheck source=tests/lib/ci-full-run-sandbox.sh
source "$SCRIPT_DIR/lib/ci-full-run-sandbox.sh"

# --- Area fragments ----------------------------------------------------------------

# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"

source_fragments "$SCRIPT_DIR/validate-ci-full-run" \
    10-reuse.sh \
    20-rerun.sh \
    30-join.sh \
    35-cancel-narrowed.sh \
    40-pin.sh \
    50-conflict.sh \
    60-bound-and-gh.sh \
    70-usage.sh \
    80-workflow.sh

# --- Run all tests -----------------------------------------------------------------

run_fragment_test test_latest_green_run_is_reused "reuse: a head whose latest pull_request run passed re-runs nothing"
run_fragment_test test_green_dispatch_run_is_not_reused "reuse: a green workflow_dispatch run is never reused (#1454, #1456)"
run_fragment_test test_older_green_under_newer_red_is_not_reused "reuse: an older green run under a newer red one is not reused"
run_fragment_test test_narrowed_head_reruns_and_waits_on_the_new_attempt "re-run: all jobs of the PR's own run, waiting on the NEW attempt"
run_fragment_test test_failed_rerun_is_exit_1 "fail: a failed full re-run is exit 1"
run_fragment_test test_failed_full_attempt_is_exit_1_without_rerun "fail: a FULL run's failure (attempt 1 or 2) is exit 1, never re-run"
run_fragment_test test_failed_jobs_only_rerun_is_rerun_in_full "re-run: a narrowed attempt 2 (re-run failed jobs) is re-run in full"
run_fragment_test test_prepush_run_is_rerun_in_full "re-run: a prepush run is not full; its job counts only when it ran (#1606)"
run_fragment_test test_unknown_mode_gets_one_rerun "re-run: an unknown mode gets one re-run on attempt 1, none after"
run_fragment_test test_mixed_legs_are_classified_by_every_leg "re-run: mixed legs are classified by every leg, not the first or last"
run_fragment_test test_lost_rerun_race_joins_the_new_attempt "re-run: losing a re-run race joins the winner's attempt"
run_fragment_test test_in_flight_run_is_joined "join: an in-flight run is waited on, not duplicated"
run_fragment_test test_joined_attempt_1_failure_is_rerun "join: a joined attempt-1 failure is re-run"
run_fragment_test test_in_flight_narrowed_run_is_cancelled_and_rerun "cancel: an in-flight narrowed run is cancelled once and re-run full (#1860)"
run_fragment_test test_in_flight_full_run_is_never_cancelled "cancel: an in-flight full run is joined, never cancelled"
run_fragment_test test_unknown_mode_is_read_again_not_cancelled "cancel: an unknown mode is read again on a later poll"
run_fragment_test test_in_flight_prepush_run_counts_once_started "cancel: a prepush job counts as narrowed only once it started"
run_fragment_test test_in_flight_prepush_run_is_cancelled_while_running "cancel: a prepush job still running is enough to cancel"
run_fragment_test test_verdict_after_a_cancel_belongs_to_its_attempt "cancel: after a cancel, only the cancelled attempt is re-run"
run_fragment_test test_a_second_narrowed_attempt_is_cancelled_too "cancel: a later attempt that is narrowed too is cancelled as well"
run_fragment_test test_narrowed_attempt_joined_after_a_lost_race_is_cancelled "cancel: a narrowed attempt joined after a lost re-run race is cancelled"
run_fragment_test test_mode_is_read_from_the_attempt_that_finished "cancel: a finished attempt is judged by its own jobs"
run_fragment_test test_our_own_rerun_is_never_cancelled "cancel: the re-run this script started is never cancelled"
run_fragment_test test_changed_attempt_is_not_cancelled "cancel: an attempt that moved or finished since the mode read is not cancelled"
run_fragment_test test_refused_cancel_falls_back_to_waiting "cancel: a refused cancel waits, asks once, and is never a pass by itself"
run_fragment_test test_unreadable_mode_in_flight_keeps_waiting "cancel: an unreadable mode keeps waiting"
run_fragment_test test_slow_cancel_is_bounded "cancel: the wait for the cancelled attempt is bounded"
run_fragment_test test_moved_head_is_exit_4_without_rerun "pin: a moved PR head is exit 4 and re-runs nothing"
run_fragment_test test_late_head_is_waited_for "pin: a just-pushed head that shows late is waited for, within a bound (#1901)"
run_fragment_test test_no_pull_request_run_fails_loud "pin: no pull_request run on the head is exit 6"
run_fragment_test test_late_run_is_waited_for "pin: a run that registers late is waited for, within a bound (#1626)"
run_fragment_test test_rerun_that_never_registers_fails_loud "pin: a re-run that never registers is exit 3"
run_fragment_test test_run_for_another_sha_fails_loud "pin: a run for another SHA is exit 3"
run_fragment_test test_still_running_at_the_bound_is_exit_9 "bound: still running at --timeout-min is exit 9 (join and re-run)"
run_fragment_test test_gh_failures_are_exit_3 "gh: every failed gh call is exit 3, never a pass"
run_fragment_test test_gh_hint_block_does_not_become_the_head "gh: a gh 2.106 hint block (stderr or stdout) never becomes the head (#1424)"
run_fragment_test test_a_head_with_no_sha_is_exit_3_never_head_moved "gh: a head answer with no SHA line is exit 3, never head-moved"
run_fragment_test test_usage_errors_exit_2 "usage: malformed invocations exit 2"
run_fragment_test test_workflow_is_read_from_the_base_only "workflow: --base reads the name from the base, never from the PR's own copy"
run_fragment_test test_workflow_from_librarian_toml "workflow: the base's librarian.toml names it too (#1388)"
run_fragment_test test_a_bad_configured_workflow_is_refused "workflow: an unusable configured name is refused before any gh call"
run_fragment_test test_a_base_without_config_is_refused "workflow: a base without the config is exit 3, whether or not ci.yml exists"
run_fragment_test test_conflicting_pr_is_exit_5 "conflict: a PR conflicting with its base is exit 5, with or without a run (#1642)"
run_fragment_test test_conflict_while_waiting_is_exit_5 "conflict: one that appears mid-wait is exit 5 (join and re-run)"
run_fragment_test test_conflict_at_the_timeout_is_confirmed "conflict: one first seen just before the timeout is confirmed, not a timeout"
run_fragment_test test_unknown_mergeability_is_not_a_conflict "conflict: UNKNOWN and a single stale read are not conflicts"
run_fragment_test test_unreadable_mergeability_does_not_end_the_run "conflict: an unreadable mergeability is noted, never a verdict"

generate_report
