#!/usr/bin/env bash
# The bounded waiters (#1433): wait-merged.sh, wait-container.sh, wait-http.sh,
# wait-cmd.sh, the GitLab batch pair merge-when-green.sh / wait-merged-batch.sh
# (#1434), and the wait-loop.sh they share. Pins the CLI contract — typed
# arguments, exit codes 0/1/2/3/8/9, the key=value block, a ceiling on every
# wait — and that a tool error is exit 3, NEVER pending. The JSON reducers' rules
# are unit tested in tests/python/ (#1408 convention).
#
# THIS FILE IS A THIN ENTRY POINT (the #564 split-suite shape). The cases live in
# tests/waiters/NN-<area>.sh and the CLI stubs in tests/lib/waiters-sandbox.sh.
# Add a case to the fragment that owns the area, never here. 90-mutation.sh
# replays the *_tool_error_cases functions the waiter fragments define, so it
# must stay last. Keep every case's ceiling at 1-2 s: this stage runs in
# 10-portability on every full CI run.
#
# bash-3.2 clean; coreutils via `command`.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# Both are read by the sourced sandbox, not by this file.
# shellcheck disable=SC2034
{
    WF_SCRIPTS="$REPO_ROOT/plugins/workflow/scripts"
    WF_LIB_DIR="$SCRIPT_DIR/lib"
}

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "bounded waiters (#1433)"

if ! command -v python3 >/dev/null 2>&1 ||
    ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    skip_test "python3 >= 3.11 unavailable — the JSON reducers and the stub's field check cannot run"
    generate_report
    exit 77
fi

# shellcheck source=tests/lib/waiters-sandbox.sh
source "$SCRIPT_DIR/lib/waiters-sandbox.sh"

# --- Area fragments ---------------------------------------------------------

# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"

source_fragments "$SCRIPT_DIR/waiters" \
    10-loop.sh \
    20-merged.sh \
    30-container.sh \
    40-http.sh \
    50-cmd.sh \
    60-merge-when-green.sh \
    65-human-merge.sh \
    67-closing.sh \
    70-merged-batch.sh \
    90-mutation.sh

# --- Run all tests ----------------------------------------------------------

run_fragment_test test_loop_pass_block "loop: pass -> 0 with the full stdout block"
run_fragment_test test_loop_setup_failures "loop: setup that cannot work -> 3"
run_fragment_test test_loop_fail "loop: fail -> 1"
run_fragment_test test_loop_pending_hits_ceiling_without_oversleeping "loop: pending -> 9 at the ceiling, nap clipped"
run_fragment_test test_loop_pending_then_pass "loop: pending then pass -> 0"
run_fragment_test test_loop_probe_exit_is_tool_error "loop: a probe that exits non-zero -> 3"
run_fragment_test test_loop_unreadable_probe_is_tool_error "loop: an unreadable probe -> 3"
run_fragment_test test_loop_level_mode "loop: level mode -> 9 / 8"
run_fragment_test test_loop_level_mode_repolls "loop: level mode extends, continues and carries extensions"
run_fragment_test test_loop_unreadable_verdict_is_tool_error "loop: an unreadable ci-wait-timeout.sh verdict -> 3"
run_fragment_test test_loop_leading_zeros_are_decimal "loop: 09 is nine, not octal"
run_fragment_test test_loop_usage_errors "loop: bad knobs -> 2"
run_fragment_test test_wait_merged_pass "wait-merged: every run green -> 0"
run_fragment_test test_wait_merged_fail "wait-merged: a failed run -> 1"
run_fragment_test test_wait_merged_pending_at_ceiling "wait-merged: in progress at the ceiling -> 9"
run_fragment_test test_wait_merged_no_runs_yet "wait-merged: no run on the sha yet -> 9"
run_fragment_test test_wait_merged_named_workflow_not_created "wait-merged: a --workflow with no run yet -> 9"
run_fragment_test test_wait_merged_repeated_workflow_flags "wait-merged: every --workflow counts"
run_fragment_test test_wait_merged_l1_checkpoint "wait-merged: L1 checkpoint -> 8"
run_fragment_test test_wait_merged_latest_per_workflow "wait-merged: newest run per workflow wins"
run_fragment_test test_wait_merged_follow_ons_only "wait-merged: green follow-ons alone -> 9, never a pass"
run_fragment_test test_stub_refuses_invented_gh_fields "sandbox: a gh fixture with an invented field is refused"
run_fragment_test test_wait_merged_multi_page "wait-merged: reads every page"
run_fragment_test test_wait_merged_usage "wait-merged: usage errors -> 2"
run_fragment_test test_wait_merged_glab_dispatch "wait-merged: glab dispatches to ci-wait-gitlab.sh --sha"
run_fragment_test test_wait_merged_stderr_warning_is_not_parsed "wait-merged: a CLI warning is not parsed"
run_fragment_test test_wait_merged_missing_runtime "missing gh, python3 or reducer -> 3"
run_fragment_test test_wait_merged_platform_autodetect "wait-merged: GitLab origin auto-detected"
run_fragment_test test_wait_merged_tool_errors "wait-merged: tool errors -> 3, never pending"
run_fragment_test test_wait_container_healthy "wait-container: healthy -> 0"
run_fragment_test test_wait_container_stderr_warning_is_not_parsed "wait-container: a CLI warning is not parsed"
run_fragment_test test_wait_container_two_healthy "wait-container: every named container healthy -> 0"
run_fragment_test test_wait_container_unhealthy "wait-container: unhealthy -> 1"
run_fragment_test test_wait_container_combine_order "wait-container: a ready last container never wins"
run_fragment_test test_wait_container_missing_cli "wait-container: docker or incus not installed -> 3"
run_fragment_test test_wait_container_exited "wait-container: exited -> 1"
run_fragment_test test_wait_container_fail_beats_pending "wait-container: a failure beats a pending sibling"
run_fragment_test test_wait_container_starting "wait-container: starting until the ceiling -> 9"
run_fragment_test test_wait_container_not_created_yet "wait-container: no such container yet -> 9"
run_fragment_test test_wait_container_becomes_healthy "wait-container: starting then healthy -> 0"
run_fragment_test test_wait_container_allow_no_healthcheck "wait-container: --allow-no-healthcheck accepts running"
run_fragment_test test_wait_container_incus "wait-container: --incus runs docker inspect in the instance"
run_fragment_test test_wait_container_usage "wait-container: usage errors -> 2"
run_fragment_test test_wait_container_tool_errors "wait-container: tool errors -> 3, never pending"
run_fragment_test test_wait_http_pass "wait-http: 200 is ready -> 0"
run_fragment_test test_wait_http_status_set "wait-http: 204 in --status 200,204 -> 0"
run_fragment_test test_wait_http_fail_status "wait-http: --fail-status hit -> 1"
run_fragment_test test_wait_http_not_ready_forever "wait-http: 503 until the ceiling -> 9"
run_fragment_test test_wait_http_refused_forever "wait-http: connection refused (curl 7) -> 9"
run_fragment_test test_wait_http_not_answering_yet "wait-http: curl 28/52/56 -> 9"
run_fragment_test test_wait_http_missing_curl "wait-http: curl not installed -> 3"
run_fragment_test test_wait_http_auth_code_can_be_listed "wait-http: a listed 401 passes or fails as told"
run_fragment_test test_wait_http_never_prints_the_url "wait-http: no message prints the URL"
run_fragment_test test_wait_http_default_request_timeout_fits_the_bound "wait-http: the default max-time fits the probe bound"
run_fragment_test test_wait_http_not_ready_then_ready "wait-http: 503 then 200 -> 0"
run_fragment_test test_wait_http_refused_then_ready "wait-http: refused then 200 -> 0"
run_fragment_test test_wait_http_usage "wait-http: usage errors -> 2"
run_fragment_test test_wait_http_tool_errors "wait-http: DNS/TLS/garbage/000/empty/hang -> 3"
run_fragment_test test_wait_cmd_done "wait-cmd: --done code -> 0"
run_fragment_test test_wait_cmd_fail "wait-cmd: --fail code -> 1"
run_fragment_test test_wait_cmd_pending_forever "wait-cmd: pending until the ceiling -> 9"
run_fragment_test test_wait_cmd_pending_then_done "wait-cmd: pending then done -> 0"
run_fragment_test test_wait_cmd_code_lists "wait-cmd: multi-code lists"
run_fragment_test test_wait_cmd_argv_after_cmd "wait-cmd: everything after --cmd is argv, verbatim"
run_fragment_test test_wait_cmd_usage "wait-cmd: usage errors incl. shell -c refusal -> 2"
run_fragment_test test_wait_cmd_unstartable_bound_is_tool_error "wait-cmd: a command that was never run -> 3"
run_fragment_test test_wait_cmd_script_args_are_not_shell_options "wait-cmd: a script keeps its own -c argument"
run_fragment_test test_wait_cmd_timeout_kills_the_command "wait-cmd: a timed-out command does not survive exit 3"
run_fragment_test test_wait_cmd_tool_errors "wait-cmd: unmapped code / missing prog / hang -> 3"
run_fragment_test test_merge_batch_merged "merge batch: green at the reviewed sha -> merged, pinned"
run_fragment_test test_merge_batch_skipped_red "merge batch: a red pipeline -> skipped-red"
run_fragment_test test_merge_batch_skipped_ci "merge batch: skipped CI never merges"
run_fragment_test test_merge_batch_other_target "merge batch: another target branch needs --any-target"
run_fragment_test test_merge_batch_changes_before_the_merge "merge batch: the MR is read again right before its merge"
run_fragment_test test_merge_batch_head_pipeline_retried_before_the_merge "merge batch: a listed pipeline that stopped being green withholds the merge"
run_fragment_test test_merge_batch_accepted_then_locked "merge batch: accepted, then locked, is asked for once"
run_fragment_test test_stub_refuses_invented_glab_fields "sandbox: a glab fixture with an invented field is refused"
run_fragment_test test_merge_batch_same_commit_twice "merge batch: one landed commit is listed once"
run_fragment_test test_merge_batch_accepted_then_dropped "merge batch: an accepted merge that is dropped"
run_fragment_test test_merge_batch_failed_call_lands_later "merge batch: a timed-out merge that lands a poll later"
run_fragment_test test_merge_batch_head_pipeline_gates "merge batch: a merged-results pipeline withholds the merge"
run_fragment_test test_merge_batch_merged_results_only "merge batch: merged-results pipelines alone can merge an MR"
run_fragment_test test_merge_batch_merged_results_out_of_order "merge batch: a red merged-results pipeline behind a stale one"
run_fragment_test test_merge_batch_skipped_merged_results_hides_nothing "merge batch: a skipped merged-results run hides no failure"
run_fragment_test test_merge_batch_later_pages "merge batch: every page of pipelines counts"
run_fragment_test test_merge_batch_merged_at_another_head "merge batch: merged at an unreviewed head"
run_fragment_test test_merge_batch_head_moved "merge batch: head moved since review -> refused"
run_fragment_test test_merge_batch_head_moves_at_the_merge "merge batch: head moves at the merge call -> refused"
run_fragment_test test_merge_batch_closed "merge batch: closed"
run_fragment_test test_merge_batch_blocked "merge batch: green but unmergeable -> skipped-blocked"
run_fragment_test test_merge_batch_already_merged "merge batch: a re-run recognizes a merged MR"
run_fragment_test test_merge_batch_mixed "merge batch: a red MR does not stop a green one"
run_fragment_test test_merge_batch_waiting "merge batch: waiting -> 9 / 8"
run_fragment_test test_merge_batch_turns_green "merge batch: waits, then merges"
run_fragment_test test_merge_batch_accepted_but_not_landed "merge batch: an accepted merge is asked for once"
run_fragment_test test_merge_batch_failed_call_that_landed "merge batch: a timed-out merge that landed"
run_fragment_test test_merge_batch_failed_call_then_blocked "merge batch: a refused merge that needs a rebase"
run_fragment_test test_merge_batch_tool_error_keeps_the_report "merge batch: exit 3 still reports earlier merges"
run_fragment_test test_merge_batch_reads_all_before_merging "merge batch: every MR is read before the first merge"
run_fragment_test test_merge_batch_tool_errors "merge batch: tool errors -> 3, never waiting"
run_fragment_test test_merge_batch_refuses_bad_files "merge batch: bad batch files -> 2"
run_fragment_test test_merge_batch_merged_out_fails_after_the_merge "merge batch: an unrecorded merge -> 3"
run_fragment_test test_merge_batch_usage "merge batch: usage errors -> 2"
run_fragment_test test_merge_batch_stops_merging_when_killed "merge batch: a killed run stops merging"
run_fragment_test test_human_merge_reserved "human merge: a reserved path is left for a human"
run_fragment_test test_human_merge_config_itself "human merge: librarian.toml is reserved too"
run_fragment_test test_human_merge_reads_the_target "human merge: the MR's own copy has no effect"
run_fragment_test test_human_merge_no_policy "human merge: a project without the key is as before"
run_fragment_test test_human_merge_unusable_config "human merge: an unusable librarian.toml stops the merge"
run_fragment_test test_human_merge_incomplete_lists "human merge: a cut-short list of paths stops the merge"
run_fragment_test test_human_merge_every_kind_of_change "human merge: renames, submodules and moved files"
run_fragment_test test_human_merge_shown_paths "human merge: paths stay one token, at most 20"
run_fragment_test test_human_merge_waits "human merge: GitLab is not ready to say"
run_fragment_test test_human_merge_retarget "human merge: a retarget is checked again"
run_fragment_test test_human_merge_batch_goes_on "human merge: the rest of the batch goes on"
run_fragment_test test_human_merge_tool_errors "human merge: a failed read -> 3"
run_fragment_test test_human_merge_matcher_fails "human merge: a failed match is never a pass"
run_fragment_test test_closing_each_source "closing: each place that can close an issue holds the merge"
run_fragment_test test_closing_nothing_to_close "closing: an MR that closes nothing merges"
run_fragment_test test_closing_allowed "closing: unset or allow: as before, with no extra request"
run_fragment_test test_closing_reads_the_target "closing: the target branch's policy decides"
run_fragment_test test_closing_unusable_policy "closing: an unusable value stops the merge"
run_fragment_test test_closing_with_human_merge "closing: both settings in one librarian.toml"
run_fragment_test test_closing_no_commits "closing: an empty list of commits is not a pass"
run_fragment_test test_closing_edited_before_the_merge "closing: an edited title or description is checked again"
run_fragment_test test_closing_policy_lifted "closing: a policy lifted between polls"
run_fragment_test test_closing_every_page "closing: every page of commits counts"
run_fragment_test test_closing_shown_places "closing: all are counted, at most 20 named"
run_fragment_test test_closing_batch_goes_on "closing: the rest of the batch goes on"
run_fragment_test test_closing_tool_errors "closing: a failed or malformed read -> 3"
run_fragment_test test_closing_matcher_fails "closing: a failed match is never a pass"
run_fragment_test test_closing_parser_fails "closing: a parser that falls short is never a pass"
run_fragment_test test_merged_batch_passed "merged batch: pipeline and deploy green -> 0"
run_fragment_test test_merged_batch_failed "merged batch: red pipeline or deploy -> 1"
run_fragment_test test_merged_batch_waiting "merged batch: unsettled -> 9"
run_fragment_test test_merged_batch_deploy_not_run "merged batch: a deploy that did not run"
run_fragment_test test_merged_batch_two_deploy_jobs "merged batch: two named deploy jobs"
run_fragment_test test_merged_batch_blocking_manual "merged batch: a blocking manual job"
run_fragment_test test_merged_batch_two_pipelines "merged batch: two pipelines' deploy jobs"
run_fragment_test test_merged_batch_later_job_pages "merged batch: every page of jobs counts"
run_fragment_test test_merged_batch_settles_over_polls "merged batch: waits, then passes"
run_fragment_test test_merged_batch_two_merges "merged batch: every merge counts"
run_fragment_test test_merged_batch_tool_errors "merged batch: tool errors -> 3"
run_fragment_test test_merged_batch_usage "merged batch: usage errors -> 2"
run_fragment_test test_mutation_loop_tool_error_to_pending "mutation: loop tool error -> pending flips every waiter's exit-3 cases"
run_fragment_test test_mutation_reducer_tool_error_to_pending "mutation: reducer tool error -> pending flips the exit-3 cases"

run_fragment_test test_mutation_unpinned_merge "mutation: an unpinned merge fails the suite"
run_fragment_test test_mutation_no_human_merge_check "mutation: a merge without the human-merge check fails the suite"
run_fragment_test test_mutation_no_closing_check "mutation: a merge without the closing check fails the suite"

generate_report
