#!/usr/bin/env bash
# Coverage for plugins/workflow/scripts/merge-queue.sh (issue #1277).
#
# merge-queue.sh is what lets an L3-L4 ship recover from "the base moved" without
# an operator, and what stops parallel golems racing each other's merges. What a
# regression here costs is the #1277 incident shape (four lost rebase+CI cycles)
# or worse — a lock that LOOKS held but serializes nothing. So this gate pins:
#
#   1. classify — only a genuine moved base reads `behind`; an unreadable or
#      not-yet-computed answer is `unknown`, never retried on a guess;
#   2. native — a failed probe answers `none` (fall back to our lock: the safe
#      direction);
#   3. the lock — and above all the OWNER PID: `acquire` is a short-lived
#      process, so recording its own $$ would let the next golem reap the lock
#      the instant acquire returned. test_lock_survives_acquirer_exit is the
#      operator-requested pin; it was mutation-checked by changing the recorded
#      pid to the script's $$ (the case then fails: the second acquire reaps
#      and wins);
#   4. rebase — a LOCAL rebase, pushed with a lease pinned to the pre-rebase
#      SHA; conflict aborts cleanly; a rebase that would drop signatures pushes
#      nothing;
#   5. arm — the armed state is READ BACK, with one re-arm on a false read;
#   6. no server-side rebase is ever issued (AC5).
#
# gh/glab (and, in the ancestry case, ps) are PATH stubs; git is real, in
# throwaway repos with global/system config isolated. bash-3.2 clean.
#
# THIS FILE IS A THIN ENTRY POINT (issue #1489, the #564 split-suite shape). The
# cases live in per-area fragments under tests/merge-queue/, and the shared
# stubs and helpers (gh/glab/sleep, reset_logs, mq, kv) live in
# tests/lib/merge-queue-sandbox.sh. The explicit fragment list below fixes the
# source order and is guarded, so an unwired fragment cannot silently
# contribute zero tests.
#
# Only jq is a whole-gate prerequisite (the gh stub runs the script's own --jq
# with it). python3, which the glab stub's field check needs, is probed by
# 60-gitlab.sh and skips just those cases.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck disable=SC2034  # consumed by the sourced sandbox/fragments, not by this file
MQ="$REPO_ROOT/plugins/workflow/scripts/merge-queue.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "merge-queue.sh (#1277)"

if ! command -v jq >/dev/null 2>&1; then
    echo "jq not found — the gh stub evaluates the script's own --jq with it" >&2
    exit 77
fi

# --- Shared plumbing + area fragments ---------------------------------------

# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"
# shellcheck source=tests/lib/merge-queue-sandbox.sh
source "$SCRIPT_DIR/lib/merge-queue-sandbox.sh"

source_fragments "$SCRIPT_DIR/merge-queue" \
    10-classify.sh \
    30-lock.sh \
    40-rebase.sh \
    50-arm.sh \
    60-gitlab.sh

# --- Run all tests ----------------------------------------------------------

run_fragment_test test_classify_github "classify (GitHub): only BEHIND is behind"
run_fragment_test test_classify_rereads_lazy_unknown "classify (GitHub): lazy UNKNOWN is re-read (#1316)"
run_fragment_test test_classify_fails_loud "classify: gh failure / bad input fail loud"
run_fragment_test test_classify_gitlab "classify (GitLab): detailed_merge_status mapping"
run_fragment_test test_native_queue_detection "native (GitHub): queue detection, failed probe -> none"
run_fragment_test test_native_queue_detection_gitlab "native (GitLab): train detection, failed probe -> none"
run_fragment_test test_second_acquire_is_busy "lock: second acquire is busy"
run_fragment_test test_lock_survives_acquirer_exit "lock: survives the acquire process exiting (owner pid)"
run_fragment_test test_owner_pid_is_the_claude_ancestor "lock: owner pid is the claude ancestor"
run_fragment_test test_dead_owner_pid_is_reaped "lock: dead owner pid is reaped"
run_fragment_test test_foreign_host_pid_is_not_reaped "lock: foreign-host pid is not reaped"
run_fragment_test test_aged_lock_is_reaped "lock: aged lock is reaped"
run_fragment_test test_ownerless_lock_grace "lock: owner-less lock gets a grace minute"
run_fragment_test test_release_and_reentry "lock: release ownership + re-entry"
run_fragment_test test_worktrees_share_one_lock "lock: worktrees share one lock"
run_fragment_test test_waiter_acquires_after_release "lock: a waiter acquires after release; bounded wait ends busy"
run_fragment_test test_reentry_requires_same_owner "lock: re-entry needs the same owner, not just the issue"
run_fragment_test test_reapers_serialize "lock: reapers serialize on a mutex"
run_fragment_test test_rebase_signature_read_fails_closed "rebase: unreadable commits fail closed"
run_fragment_test test_pid0_owner_is_never_reentrant "lock: a pid-0 owner is never re-entrant"
run_fragment_test test_rebase_empty_after_rebase "rebase: all commits upstream -> empty-after-rebase"
run_fragment_test test_rebase_moved_base "rebase: moved base -> rebased + leased push"
run_fragment_test test_rebase_reports_overlap "rebase: overlap with the PR's files"
run_fragment_test test_rebase_conflict_aborts_cleanly "rebase: conflict aborts cleanly"
run_fragment_test test_rebase_lease_refuses_a_foreign_push "rebase: lease refuses a foreign push"
run_fragment_test test_rebase_refuses_option_shaped_args "rebase: option-shaped remote/base refused"
run_fragment_test test_rebase_ignores_a_stale_tracking_ref "rebase: fork point read after fetch (stale ref)"
run_fragment_test test_rebase_refuses_whitespace_args "rebase: whitespace in base/remote refused"
run_fragment_test test_rebase_refuses_refspec_shaped_base "rebase: refspec-shaped base refused"
run_fragment_test test_rebase_empty_branch "rebase: no commits of its own -> empty-branch"
run_fragment_test test_rebase_requires_a_configured_remote "rebase: --remote must be a configured remote"
run_fragment_test test_rebase_refuses_a_dirty_tree "rebase: dirty tree refused"
run_fragment_test test_rebase_guards_signatures "rebase: signature loss pushes nothing"
run_fragment_test test_arm_reads_back_and_rearms_once "arm (GitHub): read-back + one re-arm"
run_fragment_test test_arm_refuses_a_human_merge_path "arm: a path reserved for a human is refused before the forge is asked to merge (#1387)"
run_fragment_test test_arm_refuses_a_closing_keyword "arm refuses a closing keyword the repo forbids (#1911)"
run_fragment_test test_arm_gitlab_closing_keyword "arm (GitLab): a keyword that only GitLab has (#1911)"
run_fragment_test test_arm_uses_the_repos_merge_method "arm (GitHub): the repo's merge.method (#1386)"
run_fragment_test test_arm_gitlab_merge_method "arm (GitLab): the repo's merge.method (#1386)"
run_fragment_test test_arm_refusal_reads_gitlab_auto_merge "arm (GitLab): a refusal reports an auto-merge that is still on (#1387)"
run_fragment_test test_armed_reads_queue_and_auto_merge "armed (GitHub): queue membership and auto-merge, read-only"
run_fragment_test test_armed_gitlab_needs_both_fields "armed (GitLab): an unread field is exit 3, never unarmed"
run_fragment_test test_arm_gitlab_reads_merge_when_pipeline_succeeds "arm (GitLab): merge_when_pipeline_succeeds read-back"
run_fragment_test test_never_server_side_rebase "no server-side rebase (GitHub) + none in merge-queue.sh (AC5)"
run_fragment_test test_never_server_side_rebase_gitlab "no server-side rebase (GitLab) (AC5)"
run_fragment_test test_glab_stub_refuses_unreal_field "glab stub: a fixture key real GitLab does not return is refused (#1479)"
run_fragment_test test_glab_stub_check_crash_is_loud "glab stub: a field check that cannot run refuses and records"
run_fragment_test test_glab_stub_refuses_unmeasured_mr_subresource "glab stub: an unmeasured MR sub-resource is not read as an MR"
run_fragment_test test_glab_stub_default_records_to_shared_file "glab stub: with MQ_VIOLATIONS unset a refusal lands in the shared file"
run_fragment_test test_python3_absence_skips_only_glab_cases "python3 absent: only the glab cases skip (#1489)"
run_fragment_test test_no_case_served_an_unreal_field "glab stub: no case served a field real GitLab does not return"

generate_report
