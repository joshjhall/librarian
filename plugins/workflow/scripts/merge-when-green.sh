#!/usr/bin/env bash
# merge-when-green — wait, then merge, over a batch of GitLab MRs (#1434, part of
# #1246).
#
# A 24-MR sweep needed this: for each MR, wait until EVERY pipeline of its
# reviewed sha is green, merge it pinned to that sha, skip and report a red one,
# refuse one whose head moved. The hand-rolled versions broke five different ways
# in the shell. Here the caller passes a data file, never code; the loop is
# wait-loop.sh's, the batch plumbing gitlab-batch.sh's, every parse Python's.
#
# Usage:
#   merge-when-green.sh --file FILE --level L [--merged-out FILE] [--any-target]
#       [--elapsed-min N] [--extensions-used K] [--interval S]
#
#   --file        one MR per line: `project mr expected_sha`. project is
#                 group/name or a numeric id, expected_sha the 40-hex commit that
#                 was REVIEWED. A blank, malformed or duplicate line refuses the
#                 whole file (exit 2) before anything is contacted.
#   --merged-out  add `project merge_sha` per merged MR: the input of
#                 wait-merged-batch.sh. Lines already there are kept, because a
#                 re-run can find an MR it merged earlier at a rewritten head and
#                 no longer vouch for it. Use a new file for each batch.
#   --any-target  also merge an MR whose target is not the project's default
#                 branch. Off by default: the sha pin does not cover a retarget
#                 after the review, and wait-merged-batch.sh reads only the
#                 default branch.
#   --level, --elapsed-min, --extensions-used: as for ci-wait.sh. The ceiling
#                 covers the whole batch and is checked between polls.
#
# GitLab only. The host is glab's own choice: GITLAB_HOST, else the host of the git
# checkout this runs in, else gitlab.com. The batch file names no host, so set
# GITLAB_HOST when running from another project's checkout.
#
# What happens to each MR, in file order, every poll until it has ended:
#   merged           at the expected sha. detail=merged-by-this-run (GitLab's
#                    own answer), merged-after-this-run-asked, or already-merged
#   head-moved       its head is not the expected sha; never merged from here.
#                    With merge_sha=, it was merged at that other head, and is
#                    NOT in --merged-out. If this run had asked for the merge
#                    (detail=…-after-this-run-asked), an automatic rebase may have
#                    rewritten the head, or someone pushed: look before trusting it
#   closed           closed without merging
#   skipped-red      a pipeline for the sha failed or was canceled
#   skipped-blocked  green, but a person or a new commit is needed first
#                    (conflict, need_rebase, draft_status, not_approved, …), or
#                    every pipeline was skipped, so no CI ran (pipelines-skipped),
#                    or it targets another branch (target-branch:…)
#                    or whether a human must merge it cannot be told
#                    (human-merge-unknown:…, below),
#                    or it would close an issue where that is forbidden
#                    (closes-issue, below). matched= counts where, in= names at most 20
#   human-merge      green, but it changes a path that the target branch reserves for
#                    a human. matched= counts them, paths= names at most 20
#   waiting          anything else: pipelines unfinished or not created yet, a
#                    mergeability check still running, a merge in progress
# "Green" counts the pipelines ci-wait-gitlab.sh counts: every one for the sha, and
# a merged-results one whose merge commit was built from the sha, so an MR with
# only those can merge. One on the sha itself counts here even when it is a merge
# train's, which that script drops (#1701). It is stricter about them, because
# here it merges: only a push or MR re-run replaces the run before it, a skipped
# run replaces nothing, at least one must have succeeded, AND the MR's head
# pipeline must be green even when it is none of them (a merge train's). An MR
# with no such pipeline waits to the ceiling. A merged-results pipeline ran
# against the target branch as it was then; whether that is still good enough is
# GitLab's mergeability check to say. As in GitLab's own check, an MR from a fork
# can be green on pipelines that ran in the fork, under its owner's CI settings.
#
# Right before its merge, each MR is checked against `review.human_merge_paths` in the
# librarian.toml of its TARGET branch, over the API (gitlab-merge-policy.sh, #1898). The
# MR's own copy has no effect. The list is enforced as merge-policy.sh does for one PR:
# at every level, with no flag to override it, and librarian.toml itself is reserved
# while the list has an entry. An unusable file, or a list of changed paths that GitLab
# cut short, is `skipped-blocked`, never "not reserved". A path that the target reserves
# between that check and the merge call is missed.
#
# The same file's `merge.closing_keywords = "forbid"` is obeyed there too (#1931): an MR is
# not merged while a commit, its title, its description or GitLab's own list says that it
# closes an issue. stderr has the words. Commits or issues that cannot be read are exit 3,
# and so is a list with more pages than LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES.
# A title or description edited after that check is checked again; an issue linked by hand
# after it is missed.
#
# The merge call always carries `sha=`, so GitLab itself refuses a head that moves
# after the last read, and `should_remove_source_branch=false`: the branch stays
# until the caller has verified the merge. Squash follows the MR's own setting.
# Every MR is read once before the first merge, so a mistyped project or
# missing READ access stops the run with nothing merged. Missing merge access
# shows only at the merge call: exit 3, with earlier MRs already merged. A merge call that fails
# or times out is not judged by its error text: the MR is read again, and only an
# MR that is still open and mergeable is a tool error.
#
# Safe to re-run with the same file after any exit: an MR already merged at its
# expected sha is `merged`, and is not merged twice. A re-run does not remember a
# merge GitLab accepted but had not landed (a merge train): it asks again, still
# pinned, and a refusal of that second call is exit 3.
#
# Stdout: one line per state change, as it happens —
#     project=g/p mr=7 sha=<expected> state=merged merge_sha=<sha> detail=<why>
#   then wait-loop.sh's level-mode block (absent on exit 3), then always
#     summary=batch total=N waiting=N merged=N skipped_red=N …
#
# Exit codes: 0 every MR merged   1 every MR ended, at least one not merged
#   2 usage, or a refused batch file   3 tool error, NEVER pending: glab
#   non-zero, a hang, unreadable output. MRs merged before it stay merged and
#   were printed.   8 checkpoint (L1-L2)   9 MRs still waiting at the ceiling
#
# Env: LIBRARIAN_WAIT_PROBE_TIMEOUT (seconds per read, default 30),
#   LIBRARIAN_MERGE_TIMEOUT (seconds per merge call, default 120: GitLab merges
#   inside the request).
#
# bash-3.2 clean, BSD-clean, coreutils via `command`; python3 >= 3.11. git only for a
# project that sets human_merge_paths.
set -euo pipefail

WL_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
WL_NAME="merge-when-green"
WL_USAGE="Usage: merge-when-green.sh --file FILE --level L [--merged-out FILE]
         [--any-target] [--elapsed-min N] [--extensions-used K] [--interval S]
FILE holds one MR per line: project mr expected_sha
env: LIBRARIAN_WAIT_PROBE_TIMEOUT, LIBRARIAN_MERGE_TIMEOUT,
     LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE, LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES,
     LIBRARIAN_CI_WAIT_TIMEOUT, LIBRARIAN_CI_WAIT_MAX_EXTENSIONS"
# shellcheck source=./wait-loop.sh
. "$WL_DIR/wait-loop.sh"
# shellcheck source=./gitlab-batch.sh
. "$WL_DIR/gitlab-batch.sh"
# shellcheck source=./gitlab-merge-policy.sh
. "$WL_DIR/gitlab-merge-policy.sh"

# shellcheck disable=SC2034  # read by gitlab-batch.sh
GB_STATES="waiting merged skipped-red skipped-blocked human-merge head-moved closed"
MERGE_TIMEOUT="${LIBRARIAN_MERGE_TIMEOUT:-120}"
merged_out=""
any_target=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --file | --level | --merged-out | --elapsed-min | --extensions-used | --interval)
            [ "$#" -ge 2 ] || wl_die_usage "$1 needs a value"
            # An explicitly passed but EMPTY value is a failed substitution.
            [ -n "$2" ] || wl_die_usage "$1 was given an empty value"
            gb_flag "$1" "$2" || merged_out="$2"
            shift 2
            ;;
        --any-target)
            any_target=1
            shift
            ;;
        -h | --help)
            command printf '%s\n' "$WL_USAGE"
            exit 0
            ;;
        *) wl_die_usage "unknown argument '$1'" ;;
    esac
done

wl_is_pos_int "$MERGE_TIMEOUT" ||
    wl_die_usage "LIBRARIAN_MERGE_TIMEOUT must be a positive integer, got '$MERGE_TIMEOUT'"
gb_load mr
wl_python_reducer "$GM_PY"
if [ -n "$merged_out" ]; then
    [ ! "$merged_out" -ef "$GB_FILE" ] || wl_die_usage "--merged-out would overwrite the batch file"
    { command printf '' >>"$merged_out"; } 2>/dev/null ||
        wl_die_usage "cannot write --merged-out '$merged_out'"
fi

gb_label() {
    command printf 'project=%s mr=%s sha=%s' "${GB_PROJ[$1]}" "${GB_MR[$1]}" "${GB_SHA[$1]}"
}

# read_mr I — fetch and classify one MR; prints gitlab-batch.py's `mr` block.
read_mr() {
    local doc="$WL_WORK/mr.$1.json"
    gb_get "projects/${GB_ENC[$1]}/merge_requests/${GB_MR[$1]}" "$doc"
    gb_py mr --sha "${GB_SHA[$1]}" "$doc" || exit 3
}

# set_merged I LANDED DETAIL
set_merged() {
    # Printed before it is recorded: a merge must never go unreported.
    gb_set "$1" merged "merge_sha=$2 detail=$3"
    [ -n "$merged_out" ] || return 0
    # Two fast-forward MRs can land the same commit; the verifier takes it once,
    # and like GitLab it ignores the case of a project path.
    ! command grep -qixF "${GB_PROJ[$1]} $2" "$merged_out" || return 0
    command printf '%s %s\n' "${GB_PROJ[$1]}" "$2" >>"$merged_out" ||
        wl_die_tool "merged, but could not write --merged-out '$merged_out'"
}

# end_mr I BLOCK — record the state a classified MR has reached. Returns 1 while
# the MR is still open.
end_mr() {
    local landed head how=already-merged
    # Any read can be the one that finds an earlier, failed merge call landed.
    [ ! -e "$GB_STATE/$1.asked" ] || how=merged-after-this-run-asked
    landed="$(wl_val landed "$2")" || wl_die_tool "the parser printed no landed sha"
    case "$(wl_val state "$2" || true)" in
        merged) set_merged "$1" "$landed" "$how" ;;
        closed) gb_set "$1" closed ;;
        moved)
            head="head=$(wl_val head "$2" || true)"
            # No merge_sha= at all unless it merged: callers read its presence.
            if [ "$landed" != - ]; then
                head="$head merge_sha=$landed detail=merged-at-another-head"
                [ "$how" = already-merged ] || head="$head-after-this-run-asked"
            fi
            gb_set "$1" head-moved "$head"
            ;;
        locked) gb_set "$1" waiting "detail=merge-in-progress" ;;
        open) return 1 ;;
        *) wl_die_tool "the parser printed an unknown MR state: $2" ;;
    esac
}

# gate_mr I BLOCK — record an open MR that GitLab will not merge now. Returns 1
# when it is ready.
gate_mr() {
    local status
    status="$(wl_val status "$2" || true)"
    case "$(wl_val gate "$2" || true)" in
        ready) return 1 ;;
        blocked) gb_set "$1" skipped-blocked "detail=$status" ;;
        wait) gb_set "$1" waiting "detail=merge-status:$status" ;;
        *) wl_die_tool "the parser printed an unknown gate: $2" ;;
    esac
}

# target_mr I BLOCK — record an open MR that targets a branch not asked for.
# Returns 1 when the target is fine.
target_mr() {
    local target branch
    [ "$any_target" = 0 ] || return 1
    target="$(wl_val target "$2")" || wl_die_tool "the parser printed no target branch"
    branch="$(gb_default_branch "$1")" || exit 3
    [ "$target" != "$branch" ] || return 1
    gb_set "$1" skipped-blocked "detail=target-branch:$target"
}

# green_mr I MRP SHAP — judge the pipelines in the two fetched chains together
# with the last-read MR's head pipeline, and record anything but green. Returns 1
# when it is green.
green_mr() {
    local polled summary
    gb_ties "$1" "$2"
    polled="$(gb_py green --sha "${GB_SHA[$1]}" --mr "$WL_WORK/mr.$1.json" --page-size "$GB_PAGE_SIZE" \
        --max-pages "$GB_MAX_PAGES" ${GB_TIES[@]+"${GB_TIES[@]}"} --chain "$2" --chain "$3")" || exit 3
    summary="$(wl_val summary "$polled")" || wl_die_tool "the reducer printed no summary"
    case "$(wl_val result "$polled" || true)" in
        pass) return 1 ;;
        fail) gb_set "$1" skipped-red "detail=$summary" ;;
        skipped) gb_set "$1" skipped-blocked "detail=pipelines-skipped:$summary" ;;
        pending)
            [ "$summary" != - ] || summary=no-pipelines-yet
            gb_set "$1" waiting "detail=$summary"
            ;;
        *) wl_die_tool "the reducer printed an unknown result: $polled" ;;
    esac
}

# confirm_mr I MRP SHAP TARGET — read a green MR once more, right before the merge call:
# paging through its pipelines took time, and `sha=` pins neither the target
# branch nor the head pipeline (merged-results and train pipelines come and go at
# one head). TARGET is the branch whose reserved paths were checked. Returns 0 when the
# MR should no longer be merged (and records why).
confirm_mr() {
    local block
    block="$(read_mr "$1")" || exit 3
    ! end_mr "$1" "$block" || return 0
    ! target_mr "$1" "$block" || return 0
    if [ "$(wl_val target "$block" || true)" != "$4" ]; then
        # Only under --any-target. The next poll checks the new branch.
        gb_set "$1" waiting "detail=target-branch-changed"
        return 0
    fi
    if text_changed "$1"; then
        gb_set "$1" waiting "detail=mr-text-changed"
        return 0
    fi
    ! green_mr "$1" "$2" "$3" || return 0
    gate_mr "$1" "$block"
}

# merge_mr I — the pinned merge, then whatever the MR itself says happened.
merge_mr() {
    local i="$1" rc=0 out="$WL_WORK/put.$1.json" ans block
    # This runs in the loop's command substitution, which outlives a killed
    # parent. Stopping the tool must stop the merging.
    command kill -0 "$$" 2>/dev/null || wl_die_tool "the parent process is gone; not merging"
    # Before the call: one that times out may still land, polls later.
    { :; } >"$GB_STATE/$i.asked"
    # --raw-field for the sha: --field would turn an all-digit one into a number.
    # A subshell, because a timed-out call exits, and must be looked into first.
    (wl_bounded "$MERGE_TIMEOUT" "$out" "$out.err" \
        glab api "projects/${GB_ENC[$i]}/merge_requests/${GB_MR[$i]}/merge" --method PUT \
        --raw-field "sha=${GB_SHA[$i]}" --field should_remove_source_branch=false 3>&-) || rc=$?
    # A success nobody can read is a failure here: the MR decides below.
    [ "$rc" -ne 0 ] || ans="$(gb_py accepted "$out")" || rc=$?
    if [ "$rc" -eq 0 ] && [ "$(wl_val state "$ans" || true)" = merged ]; then
        set_merged "$i" "$(wl_val landed "$ans")" merged-by-this-run
        return 0
    fi
    if [ "$rc" -ne 0 ]; then
        command printf '%s: the merge call for %s!%s failed (exit %s); reading the MR again:\n' \
            "$WL_NAME" "${GB_PROJ[$i]}" "${GB_MR[$i]}" "$rc" >&2
        [ ! -s "$out.err" ] || command cat "$out.err" >&2
    fi
    # Accepted but not landed (a merge train, or a slow merge): wait for it, and
    # do not ask twice, whatever state the next read finds it in.
    [ "$rc" -ne 0 ] || { :; } >"$GB_STATE/$i.accepted"
    block="$(read_mr "$i")" || exit 3
    ! end_mr "$i" "$block" || return 0
    if [ "$rc" -eq 0 ]; then
        gb_set "$i" waiting "detail=merge-accepted-not-landed"
        return 0
    fi
    ! gate_mr "$i" "$block" || return 0
    wl_die_tool "could not merge ${GB_PROJ[$i]}!${GB_MR[$i]}, and GitLab still calls it open and mergeable; re-run with the same file once the cause is fixed"
}

# step_mr I — one poll of one MR.
step_mr() {
    local i="$1" ep block mrp shap status target
    ep="projects/${GB_ENC[$i]}"
    block="$(read_mr "$i")" || exit 3
    ! end_mr "$i" "$block" || return 0
    if [ -e "$GB_STATE/$i.accepted" ]; then
        # Still open. A merge train can drop an MR it accepted.
        status="$(wl_val status "$block" || true)"
        if [ "$(wl_val gate "$block" || true)" = blocked ]; then
            gb_set "$i" skipped-blocked "detail=merge-accepted-then:$status"
        else
            gb_set "$i" waiting "detail=merge-accepted-not-landed:$status"
        fi
        return 0
    fi

    ! target_mr "$i" "$block" || return 0

    mrp="$(gb_chain mrp "$ep/merge_requests/${GB_MR[$i]}/pipelines")" || exit 3
    shap="$(gb_chain shap "$ep/pipelines?sha=${GB_SHA[$i]}")" || exit 3
    ! green_mr "$i" "$mrp" "$shap" || return 0
    ! gate_mr "$i" "$block" || return 0
    target="$(wl_val target "$block")" || wl_die_tool "the parser printed no target branch"
    policy_mr "$i" "$target" || confirm_mr "$i" "$mrp" "$shap" "$target" || merge_mr "$i"
}

# probe — one poll of the batch, for wl_main. Runs inside `$(probe) || exit 3`
# where set -e is OFF, so every step that can fail carries its own exit.
probe() {
    local i=0
    if [ ! -e "$GB_STATE/preflight" ]; then
        while [ "$i" -lt "$GB_N" ]; do
            read_mr "$i" >/dev/null || exit 3
            i=$((i + 1))
        done
        { :; } >"$GB_STATE/preflight"
        i=0
    fi
    while [ "$i" -lt "$GB_N" ]; do
        [ "$(gb_state "$i")" != waiting ] || step_mr "$i"
        i=$((i + 1))
    done
    gb_result merged
}

gb_run
