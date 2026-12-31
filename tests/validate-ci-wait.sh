#!/usr/bin/env bash
# Coverage for plugins/workflow/scripts/ci-wait.sh (issue #1244).
#
# ci-wait.sh is the CI-wait poll loop moved out of prose and into one plain
# command, so a worktree-isolated session can run it (the hand-written loop
# needs a `$(…)` the isolation refuses) WITHOUT falling back to an unbounded
# `gh pr checks --watch`. What a regression here would cost is exactly what #1244
# was filed against: a wait with no ceiling, or a CI state misread as green.
#
# So this gate pins eight things:
#   1. the state reduction — fail beats pending, cancel is a fail, and an EMPTY
#      check list is pending (never a pass);
#   2. the bound — a never-finishing CI run reaches `stop` (exit 9), L3-L4
#      extensions are carried between polls, L1-L2 exits at the checkpoint;
#   3. delegation — the verdict comes from ci-wait-timeout.sh, not a private
#      copy of its arithmetic (a poisoned env var must surface through it);
#   4. fail-loud — a gh error or a hung gh is exit 3, never a pass;
#   5. the fine-grained-PAT fallback (#1272) — only the PAT refusal triggers it,
#      runs are read for the CURRENT head, the latest run per workflow decides,
#      and zero runs is pending;
#   6. head pinning (#1271) — a verdict is only ever about the head it names, so
#      a stale PR head with green checks is pending, never a pass;
#   7. the same-head-after-rerun cross-check (#1338) — a would-be pass is
#      re-checked against the Actions runs, so a queued rerun keeps waiting;
#   8. the base-conflict exit (#1642) — a PR that conflicts with its base ends the
#      wait at exit 5, and nothing short of a confirmed conflict does.
#
# `gh`, `date` and `sleep` are stubbed on PATH. The `date` stub advances a
# file-backed clock 5 minutes per call, so a 45-minute ceiling is crossed in a
# handful of polls and the suite never actually waits. The `sleep` stub is a
# no-op EXCEPT for bounded-run's watcher, which needs a real sleep to bound the
# hung-gh case — so it delegates to the real binary for anything but our poll
# interval (marked with the sentinel value 0).
#
# Pure bash + coreutils. bash-3.2 clean.
#
# THIS FILE IS A THIN ENTRY POINT (issue #1290, the #564 split-suite shape). The
# cases live in per-area fragments under tests/ci-wait/, and the shared stubs and
# helpers (gh/date/sleep, reset, cw_env, run_cw, runs, ...) live in
# tests/lib/ci-wait-sandbox.sh. The explicit fragment list below fixes the source
# order and is guarded, so an unwired fragment cannot silently contribute zero
# tests.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck disable=SC2034  # consumed by the sourced sandbox/fragments, not by this file
CW="$REPO_ROOT/plugins/workflow/scripts/ci-wait.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "ci-wait.sh (#1244)"

# --- Shared plumbing + area fragments ---------------------------------------

# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"
# shellcheck source=tests/lib/ci-wait-sandbox.sh
source "$SCRIPT_DIR/lib/ci-wait-sandbox.sh"

source_fragments "$SCRIPT_DIR/ci-wait" \
    10-checks-api.sh \
    20-actions-fallback.sh \
    30-head-pinning.sh \
    40-rerun-cross-check.sh \
    50-repo-config.sh \
    55-base-config.sh \
    60-gitlab-dispatch.sh \
    70-base-conflict.sh

# --- Run all tests ----------------------------------------------------------

run_fragment_test test_all_pass_exits_0 "all checks pass -> exit 0"
run_fragment_test test_fail_exits_1 "a failed check -> exit 1"
run_fragment_test test_cancel_is_a_fail "a cancelled check -> exit 1"
run_fragment_test test_fail_beats_pending "fail beats pending"
run_fragment_test test_pending_then_pass "pending then pass keeps polling"
run_fragment_test test_empty_check_list_is_pending_not_pass "empty check list is pending, never pass"
run_fragment_test test_stuck_ci_stops_at_ceiling "stuck CI stops at the 45-min ceiling (exit 9)"
run_fragment_test test_timeout_env_moves_the_ceiling "LIBRARIAN_CI_WAIT_* reach the bound"
run_fragment_test test_l2_exits_at_checkpoint "L2 exits at the checkpoint (exit 8)"
run_fragment_test test_resume_after_checkpoint_extend "resume after a checkpoint Extend"
run_fragment_test test_resumed_elapsed_counts_toward_ceiling "carried --elapsed-min counts toward the ceiling"
run_fragment_test test_verdict_comes_from_the_timeout_helper "verdict is delegated to ci-wait-timeout.sh"
run_fragment_test test_bad_level_fails_loud_via_helper "bad --level fails loud via the helper"
run_fragment_test test_gh_error_is_exit_3_not_pass "gh error -> exit 3, never pass"
run_fragment_test test_hung_gh_is_bounded "a hung gh call is bounded -> exit 3"
run_fragment_test test_no_checks_reported_is_pending "gh 'no checks reported' -> pending"
run_fragment_test test_no_checks_match_is_anchored_and_rc_gated "no-checks match is anchored and rc-gated"
run_fragment_test test_repo_flag_reaches_gh "--repo is forwarded to gh"
run_fragment_test test_extend_without_numeric_k_fails_loud "extend with no numeric K -> exit 3"
run_fragment_test test_usage_errors "usage errors -> exit 2 before any poll"
run_fragment_test test_bad_poll_timeout_env_fails_loud "bad LIBRARIAN_CI_WAIT_POLL_TIMEOUT -> exit 2"
run_fragment_test test_pat_fallback_pass "PAT 403 -> Actions runs green -> exit 0"
run_fragment_test test_pat_fallback_fail_and_cancel "PAT 403 -> failed/cancelled run -> exit 1"
run_fragment_test test_pat_fallback_in_progress_is_pending "PAT 403 -> in-progress run is pending"
run_fragment_test test_pat_fallback_zero_runs_is_pending "PAT 403 -> zero runs is pending"
run_fragment_test test_pat_fallback_latest_run_per_workflow_wins "PAT 403 -> latest run per workflow decides"
run_fragment_test test_pat_fallback_follows_the_current_head "PAT 403 -> runs matched to the CURRENT head SHA"
run_fragment_test test_pat_fallback_is_sticky "PAT 403 -> fallback is sticky and announced once"
run_fragment_test test_checks_readable_stays_primary "readable checks API stays primary"
run_fragment_test test_require_checks_api_disables_fallback "--require-checks-api disables the fallback"
run_fragment_test test_fallback_trigger_is_narrow "only the PAT refusal at exit 1 triggers the fallback"
run_fragment_test test_fallback_head_errors_fail_loud "head-SHA errors fail loud"
run_fragment_test test_fallback_full_page_fails_loud "a full page of runs fails loud (truncation)"
run_fragment_test test_fallback_forwards_repo "--repo reaches the fallback calls"
run_fragment_test test_stale_head_with_green_checks_is_pending "stale PR head with green checks -> pending (#1271)"
run_fragment_test test_new_head_with_no_checks_is_pending "new head with 0 checks -> pending"
run_fragment_test test_head_catches_up_then_passes "head catches up mid-wait -> pass for B"
run_fragment_test test_head_moving_mid_read_is_pending "head moving between reads -> pending"
run_fragment_test test_every_verdict_names_its_head "every verdict carries head="
run_fragment_test test_pat_transition_pins_the_fallback_head "PAT switch pins head= to the fallback's read"
run_fragment_test test_expect_head_must_be_a_sha "--expect-head must be a full SHA"
run_fragment_test test_checks_path_head_errors_fail_loud "checks-path head read errors (either bracket read) -> exit 3"
run_fragment_test test_gh_hint_on_every_verb "gh's stderr hint on every verb leaves every verdict intact (#1418)"
run_fragment_test test_gh_stderr_temp_files_are_removed "gh stderr temp files are removed, incl. on a 124"
run_fragment_test test_gh_bounded_missing_stderr_file_by_rc "no stderr file: 124 stays a timeout, other rc is not-started"
run_fragment_test test_unpinned_warning_once_without_flag "unpinned warning: once without --expect-head, never with"
run_fragment_test test_post_rerun_shape_keeps_waiting "post-rerun shape (same head, rerun queued) -> pending (#1338)"
run_fragment_test test_cross_check_zero_runs_keeps_pass "cross-check: zero Actions runs keeps a pass"
run_fragment_test test_cross_check_only_on_a_pass "cross-check runs only on a would-be pass"
run_fragment_test test_cross_check_errors_fail_loud "cross-check errors / hang / full page -> exit 3"
run_fragment_test test_cross_check_latest_run_per_workflow_wins "cross-check: latest run per workflow decides"
run_fragment_test test_missing_required_check_is_pending "missing required check -> pending, not pass"
run_fragment_test test_require_check_usage_errors "bad --require-check / env names -> exit 2"
run_fragment_test test_required_checks_fail_closed_in_fallback "declared required checks fail closed under the PAT fallback (#1347)"
run_fragment_test test_allow_unverified_required_opt_in "--allow-unverified-required / env opt-in -> required_verified=0"
run_fragment_test test_required_verified_on_checks_path "checks-API pass -> required_verified=1, none declared -> -"
run_fragment_test test_repo_config_reaches_worktree ".claude/ci-wait.yml reaches the waiter from a linked worktree (#1342)"
run_fragment_test test_repo_config_absent_is_unchanged "no file / no repo / --repo -> unchanged"
run_fragment_test test_repo_config_comma_list "ci-wait.yml comma list declares every name, once"
run_fragment_test test_repo_config_ignored_name_is_dropped "a file name the caller ignores is dropped, a flag name is not"
run_fragment_test test_repo_config_pat_fallback "allow_unverified_required covers the file's names only (#1347)"
run_fragment_test test_repo_config_malformed_is_usage_error "a malformed ci-wait.yml is exit 2, never 'none declared'"
run_fragment_test test_repo_config_excerpts_are_sanitized "quoted ci-wait.yml lines and git errors are sanitized and bounded (#1404)"
run_fragment_test test_repo_config_unreadable_fails_closed "an unreadable ci-wait.yml or a git failure is exit 3, never 'none declared'"
run_fragment_test test_repo_config_parser_shapes "ci-wait.yml parser: CRLF, quotes, column-0 keys, opt-in alone"
run_fragment_test test_repo_config_git_warning_on_success "a git warning on success does not drop the declaration"
run_fragment_test test_repo_config_librarian_declares_merge_gate "librarian's committed ci-wait.yml declares Merge gate (AC1)"
run_fragment_test test_repo_config_bare_and_git_dir "a bare repo declares nothing; every other layout reads the base (AC2)"
run_fragment_test test_base_pr_cannot_change_its_gate "a PR that edits, deletes or adds a settings file changes nothing (#1870)"
run_fragment_test test_base_toml_declares "librarian.toml alone declares, with no notice"
run_fragment_test test_base_toml_wins_per_key "librarian.toml wins over ci-wait.yml for each key it sets"
run_fragment_test test_base_toml_opt_in "the opt-in and the refusal name the file that holds the setting"
run_fragment_test test_base_unusable_toml "an unusable librarian.toml is exit 3, a bad name exit 2"
run_fragment_test test_base_relative_config_dir "a relative CLAUDE_CONFIG_DIR does not hide the base's librarian.toml"
run_fragment_test test_base_same_named_refs_are_not_read "a tag or local branch named like the base is not read"
run_fragment_test test_base_other_names "the PR's own base and a remote that is not origin"
run_fragment_test test_base_missing_is_fetched "a base that is not in the clone is fetched once"
run_fragment_test test_base_unknown_fails_closed "a base that cannot be looked up or fetched is exit 3"
run_fragment_test test_base_linked_claude_dir "a .claude that links to a directory in the repo is followed"
run_fragment_test test_base_unreadable_claude_dir "a .claude that git cannot look into is exit 3, unless the base has a librarian.toml"
run_fragment_test test_base_git_failures_fail_closed "git failing on the remotes or on librarian.toml is exit 3"
run_fragment_test test_base_lookup_is_bounded "a gh or git that hangs on the base is cut off, exit 3"
run_fragment_test test_base_no_remotes "no remotes: nothing declared, unless the checkout has a settings file"
run_fragment_test test_gitlab_remote_dispatches_verbatim "GitLab remote -> ci-wait-gitlab.sh, args/stdout/exit verbatim (#1450)"
run_fragment_test test_platform_override "--platform gh|glab overrides detection; bad value -> exit 2"
run_fragment_test test_github_and_no_repo_stay_on_github "GitHub origin / no repo stay on the GitHub path"
run_fragment_test test_platform_equals_form_and_eq_flags "--platform=glab dispatches; GitHub-only --flag=value refused; swallowed --platform -> exit 2"
run_fragment_test test_zero_remotes_stays_on_github "a repo with zero remotes stays on the GitHub path"
run_fragment_test test_github_only_declarations_refused_on_gitlab "GitHub-only flags/env on GitLab -> exit 2, never dropped"
run_fragment_test test_repo_config_required_checks_refused_on_gitlab "ci-wait.yml required_checks on GitLab -> exit 2"
run_fragment_test test_toml_required_checks_refused_on_gitlab "librarian.toml required_checks on GitLab -> exit 2 (#1870)"
run_fragment_test test_repo_config_layouts_on_gitlab "GitLab ci-wait.yml check shares the locator: indent, .git cwd, dangling symlink"
run_fragment_test test_flag_shaped_value_is_not_a_flag "a flag-shaped value is forwarded, not classified"
run_fragment_test test_no_origin_falls_back_to_first_remote "no origin: the first remote decides the forge"
run_fragment_test test_detection_matches_the_host_only "gitlab. is matched on the URL host, never the path"
run_fragment_test test_real_gitlab_waiter_accepts_the_recipe "end to end: the real GitLab waiter accepts the forwarded recipe"
run_fragment_test test_missing_gitlab_waiter_is_exit_3 "a missing or non-executable GitLab waiter -> exit 3"
run_fragment_test test_repo_config_bare_and_separate_gitdir_on_gitlab "GitLab: bare repo dispatches, separate gitdir fails closed"
run_fragment_test test_conflicting_pr_exits_5 "CONFLICTING PR -> exit 5 after two reads (#1642)"
run_fragment_test test_unknown_mergeability_keeps_waiting "UNKNOWN mergeability is never a conflict"
run_fragment_test test_unknown_settles_into_conflict "UNKNOWN that settles into CONFLICTING -> exit 5"
run_fragment_test test_conflict_on_the_last_poll_is_confirmed "a conflict first seen on the last poll is confirmed, not reported pending"
run_fragment_test test_last_poll_confirmation_is_spaced "that confirming read waits one poll interval"
run_fragment_test test_one_conflicting_read_is_not_enough "a single CONFLICTING read does not end the wait"
run_fragment_test test_streak_restarts_on_a_new_head "conflicting reads of two different heads do not add up"
run_fragment_test test_mergeable_pr_is_unchanged "MERGEABLE PR -> pass, fail and ceiling unchanged"
run_fragment_test test_conflict_of_another_head_is_ignored "a conflict read for another head is ignored"
run_fragment_test test_unreadable_mergeability_keeps_waiting "unreadable mergeability: noted once, wait goes on"
run_fragment_test test_mergeability_is_read_from_stdout_only "mergeability is parsed from stdout only (#1302)"
run_fragment_test test_hung_mergeability_read_is_bounded "a hung mergeability read is bounded"
run_fragment_test test_conflict_in_actions_fallback "PAT fallback: a conflicting PR still exits 5"

generate_report
