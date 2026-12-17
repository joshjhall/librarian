#!/usr/bin/env bash
# ci-full-run — make sure ONE commit has a passed FULL CI run, as the
# merge-queue step (#1329).
#
# A repo that tiers its CI runs a narrowed selection on each PR push and proves
# the PR with the full matrix once, before it merges. Its required Merge gate is
# red on any run that was not full, so a narrowed-only head cannot merge. This
# script is how the ship merge step gets the full run for the head it is about
# to merge: after the rebase, before `arm` and before the pinned
# `gh pr merge --match-head-commit`.
#
# Usage:
#   ci-full-run.sh <pr> --head SHA [--workflow FILE] [--repo OWNER/NAME]
#                  [--interval S] [--timeout-min M] [--dispatch-wait S]
#
# What it does, in order:
#   1. Pin: the PR's head must BE --head. Otherwise it reports result=head-moved,
#      because a full run of any other commit proves nothing about this merge.
#   2. Reuse: when the LATEST run of the workflow on that SHA concluded success,
#      the head already has its full run (the gate passes only on full), so
#      nothing is dispatched. With tiering off, the PR's own run is full, and
#      this answers at once.
#   3. Join: when a workflow_dispatch run on the SHA is still in flight (a
#      retried merge step, the ci::full-tests label), wait on THAT run rather
#      than start a second one.
#   4. Dispatch: otherwise `gh workflow run FILE --ref <head branch>`, then
#      find the new run by ID: a workflow_dispatch run on the SHA that was not
#      there before. A dispatch that never shows up within --dispatch-wait is
#      result=head-moved when the branch moved meanwhile, else exit 3.
#   5. Wait on that run ID until it completes, bounded by --timeout-min.
#
# Why wait on a run ID, not on the PR's checks: the head carries TWO "Merge
# gate" check runs by then, the narrowed (red) one and the full one. How the
# forge's check rollup orders same-named checks is exactly what this design
# must not lean on, so the wait reads the one run it is about.
#
# Stdout: key=value lines, read bare (worktree-safe-recipes.md Pattern 1):
#   result    pass | fail | timeout | head-moved
#   source    reused | joined | dispatched
#   run_id    the run the verdict is for (absent on head-moved before a run)
#   head      the SHA the verdict covers. Merge on THIS.
#   elapsed_s seconds spent waiting
#
# Exit codes, one next action each:
#   0  the full run passed       -> arm / the pinned merge with head=
#   1  the full run failed       -> ci-monitor-protocol.md triage, lock released
#   2  usage error
#   3  gh failed or answered nonsense, or the dispatch never appeared. Fail
#      loud, NEVER read as a pass.
#   4  head moved                -> re-run ci-wait.sh --expect-head on the new head
#   9  still running at --timeout-min -> re-invoke (it joins the same run)
#
# Env: LIBRARIAN_CI_FULL_RUN_POLL_TIMEOUT, the seconds one gh call may take
# (default 60).
#
# Runtime: bash-3.2 clean, no GNU-only flags. `gh`, `date` and `sleep` are
# called by name so a test can stub them on PATH.
set -euo pipefail

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./bounded-run.sh
. "$SCRIPT_DIR/bounded-run.sh"

POLL_TIMEOUT_SECS="${LIBRARIAN_CI_FULL_RUN_POLL_TIMEOUT:-60}"
USAGE="Usage: ci-full-run.sh <pr> --head SHA [--workflow FILE] [--repo OWNER/NAME]
                     [--interval S] [--timeout-min M] [--dispatch-wait S]"

die_usage() {
    command printf 'ci-full-run: %s\n%s\n' "$1" "$USAGE" >&2
    exit 2
}
die_gh() {
    command printf 'ci-full-run: %s\n' "$1" >&2
    exit 3
}
is_nonneg_int() {
    case "$1" in
        '' | *[!0-9]*) return 1 ;;
    esac
    return 0
}
is_sha() {
    case "$1" in
        '' | *[!0-9a-f]*) return 1 ;;
    esac
    [ "${#1}" -eq 40 ]
}

pr=""
head=""
workflow="ci.yml"
repo=""
interval=30
timeout_min=45
dispatch_wait=120
while [ "$#" -gt 0 ]; do
    case "$1" in
        --head | --workflow | --repo | --interval | --timeout-min | --dispatch-wait)
            [ "$#" -ge 2 ] || die_usage "$1 needs a value"
            case "$1" in
                --head) head="$2" ;;
                --workflow) workflow="$2" ;;
                --repo) repo="$2" ;;
                --interval) interval="$2" ;;
                --timeout-min) timeout_min="$2" ;;
                --dispatch-wait) dispatch_wait="$2" ;;
            esac
            shift 2
            ;;
        -h | --help)
            command printf '%s\n' "$USAGE"
            exit 0
            ;;
        -*) die_usage "unknown flag '$1'" ;;
        *)
            [ -z "$pr" ] || die_usage "unexpected argument '$1'"
            pr="$1"
            shift
            ;;
    esac
done
[ -n "$pr" ] || die_usage "needs a PR number"
is_nonneg_int "$pr" || die_usage "PR must be a number, got '$pr'"
# An empty --head is a failed substitution, never an opt-out of the pin.
is_sha "$head" || die_usage "--head must be a full 40-char lowercase hex SHA, got '$head'"
[ -n "$workflow" ] || die_usage "--workflow is empty"
is_nonneg_int "$interval" || die_usage "--interval must be a non-negative integer"
is_nonneg_int "$timeout_min" || die_usage "--timeout-min must be a non-negative integer"
is_nonneg_int "$dispatch_wait" || die_usage "--dispatch-wait must be a non-negative integer"
is_nonneg_int "$POLL_TIMEOUT_SECS" && [ "$POLL_TIMEOUT_SECS" -ge 1 ] ||
    die_usage "LIBRARIAN_CI_FULL_RUN_POLL_TIMEOUT must be an integer >= 1"
bounded_run_available || die_gh "cannot bound gh calls on this host (bounded_run unavailable)"

repo_args=()
[ -z "$repo" ] || repo_args=(--repo "$repo")

# gh_q <gh args>... — one bounded gh call; stdout only on success, exit 3 on any
# failure. stderr goes to $GH_ERR, so gh's `hint:` blocks (stderr, gh >= 2.106)
# never reach a parse. That holds only because bounded_run keeps the streams
# apart; before #1424 it merged them, and this redirect received nothing.
GH_ERR="$(command mktemp "${TMPDIR:-/tmp}/ci-full-run.XXXXXX")"
trap 'command rm -f "$GH_ERR"' EXIT
gh_q() {
    local rc=0 out
    out="$(bounded_run "$POLL_TIMEOUT_SECS" gh "$@" ${repo_args[@]+"${repo_args[@]}"} 2>"$GH_ERR")" || rc=$?
    if [ "$rc" -eq 124 ]; then
        die_gh "gh $1 $2 did not answer within ${POLL_TIMEOUT_SECS}s"
    elif [ "$rc" -ne 0 ]; then
        die_gh "gh $1 $2 failed (exit $rc): $(command cat "$GH_ERR")"
    fi
    command printf '%s\n' "$out"
}

start="$(command date +%s)"
elapsed() { command printf '%s' "$(($(command date +%s) - start))"; }

emit() { # emit <result> <source> <run_id> <exit>
    command printf 'result=%s\nsource=%s\n' "$1" "$2"
    [ -z "$3" ] || command printf 'run_id=%s\n' "$3"
    command printf 'head=%s\nelapsed_s=%s\n' "$head" "$(elapsed)"
    exit "$4"
}

# current_head — "<headRefOid> <headRefName>" of the PR: the first line whose
# first field is a full SHA. gh's hint goes to stderr today; picking the line
# keeps a future hint on stdout from becoming the head (#1424). No such line is
# exit 3, never an empty head, which the post-dispatch caller would misreport as
# the branch having moved.
current_head() {
    local out line
    out="$(gh_q pr view "$pr" --json headRefOid,headRefName --jq '.headRefOid + " " + .headRefName')" || return $?
    while IFS= read -r line; do
        is_sha "${line%% *}" && command printf '%s\n' "$line" && return 0
    done <<<"$out"
    die_gh "gh pr view $pr returned no head SHA"
}

# runs_on_sha [event] — "<id> <status> <conclusion> <event>" per run of the
# workflow on the head SHA, NEWEST FIRST. A conclusion is `-` while unset, so
# the four columns never collapse under `read` (empty TSV/space fields do).
runs_on_sha() {
    local ev=()
    [ -z "${1:-}" ] || ev=(--event "$1")
    gh_q run list --workflow "$workflow" --commit "$head" ${ev[@]+"${ev[@]}"} --limit 50 \
        --json databaseId,status,conclusion,event,createdAt \
        --jq 'sort_by(.createdAt) | reverse | .[] | "\(.databaseId) \(.status) \(if (.conclusion // "") == "" then "-" else .conclusion end) \(.event)"'
}

# --- 1. Pin ----------------------------------------------------------------------
read -r cur branch <<<"$(current_head)" || true
is_sha "${cur:-}" || die_gh "gh pr view $pr returned no head SHA"
[ -n "${branch:-}" ] || die_gh "gh pr view $pr returned no head branch"
if [ "$cur" != "$head" ]; then
    command printf 'ci-full-run: PR #%s head is %s, not %s\n' "$pr" "$cur" "$head" >&2
    emit head-moved - "" 4
fi

# --- 2. Reuse / 3. Join ------------------------------------------------------------
run_id=""
src=""
# Each listing is captured on its own line so a gh failure (die_gh, exit 3)
# propagates: inside a pipeline, an awk/sed tail, or a here-string, the
# substitution's status is lost and a failed lookup reads as "no runs".
listing="$(runs_on_sha)" || exit $?
latest="${listing%%$'\n'*}"
if [ -n "$latest" ]; then
    read -r l_id l_status l_concl _ <<<"$latest"
    if [ "$l_status" = "completed" ] && [ "$l_concl" = "success" ]; then
        command printf 'ci-full-run: the latest %s run on %s (%s) already passed\n' "$workflow" "$head" "$l_id" >&2
        emit pass reused "$l_id" 0
    fi
fi
dispatched="$(runs_on_sha workflow_dispatch)" || exit $?
while read -r r_id r_status _ _; do
    [ -n "${r_id:-}" ] || continue
    if [ "$r_status" != "completed" ]; then
        run_id="$r_id"
        src=joined
        break
    fi
done <<<"$dispatched"

# --- 4. Dispatch -------------------------------------------------------------------
if [ -z "$run_id" ]; then
    before=" $(command printf '%s\n' "$dispatched" | command awk '{ printf "%s ", $1 }')"
    gh_q workflow run "$workflow" --ref "$branch" >/dev/null
    command printf 'ci-full-run: dispatched %s on %s for %s\n' "$workflow" "$branch" "$head" >&2
    waited=0
    while [ -z "$run_id" ]; do
        dispatched="$(runs_on_sha workflow_dispatch)" || exit $?
        while read -r r_id _ _ _; do
            [ -n "${r_id:-}" ] || continue
            case "$before" in
                *" $r_id "*) ;;
                *)
                    run_id="$r_id"
                    break
                    ;;
            esac
        done <<<"$dispatched"
        [ -z "$run_id" ] || break
        if [ "$waited" -ge "$dispatch_wait" ]; then
            cur_line="$(current_head)" || exit $?
            read -r cur _ <<<"$cur_line" || true
            if [ "${cur:-}" != "$head" ]; then
                command printf 'ci-full-run: the branch moved to %s while the dispatch registered\n' "${cur:-?}" >&2
                emit head-moved dispatched "" 4
            fi
            die_gh "dispatched $workflow on $branch, but no workflow_dispatch run on $head appeared within ${dispatch_wait}s"
        fi
        command sleep 5
        waited=$((waited + 5))
    done
    src=dispatched
fi
command printf 'ci-full-run: waiting on run %s (%s)\n' "$run_id" "$src" >&2

# --- 5. Wait ----------------------------------------------------------------------
deadline=$((start + timeout_min * 60))
while :; do
    state="$(gh_q run view "$run_id" --json status,conclusion,headSha \
        --jq '"\(.status) \(if (.conclusion // "") == "" then "-" else .conclusion end) \(.headSha)"')"
    read -r s_status s_concl s_sha <<<"$state" || true
    # A run of another commit can never stand in for this one.
    [ "${s_sha:-}" = "$head" ] || die_gh "run $run_id is for ${s_sha:-?}, not $head"
    if [ "$s_status" = "completed" ]; then
        case "$s_concl" in
            success) emit pass "$src" "$run_id" 0 ;;
            *)
                command printf 'ci-full-run: run %s concluded %s\n' "$run_id" "$s_concl" >&2
                emit fail "$src" "$run_id" 1
                ;;
        esac
    fi
    if [ "$(command date +%s)" -ge "$deadline" ]; then
        command printf 'ci-full-run: run %s still %s after %s min; re-invoke to keep waiting (it joins the same run)\n' \
            "$run_id" "$s_status" "$timeout_min" >&2
        emit timeout "$src" "$run_id" 9
    fi
    command sleep "$interval"
done
