#!/usr/bin/env bash
# pr-conflict — does this PR conflict with its base? (#1642)
#
# Sourced by ci-wait.sh and ci-full-run.sh, not executed; the sourcing script
# must already have sourced bounded-run.sh.
#
# WHY. GitHub builds a `pull_request` run from the PR's merge ref. A PR that
# conflicts with its base has no merge ref, so no run is created and no check
# ever registers. A waiter that only reads checks sees "not registered yet"
# until its ceiling: 33 idle minutes on PR #1633, for a wait that could not end.
#
# WHEN IT COUNTS. Two rules, both against ending a wait that was fine:
#   - The read must name the head the caller waits on. Right after a push the PR
#     still describes the previous commit (#1271), whose conflict may be the one
#     the push just resolved.
#   - Two consecutive reads of that head must agree. `mergeable` is computed
#     lazily after a push or a base move, so one CONFLICTING may be the old
#     answer. Without this a rebase could be answered with "rebase" again.
# UNKNOWN is GitHub still computing: never a conflict, and it breaks a streak.
#
# A read that fails or makes no sense is `unreadable`, noted once on stderr. It
# never ends the wait: a probe that could not run learned nothing, and the
# caller's own bound still holds.

# shellcheck disable=SC2034  # both callers' exit code for a confirmed conflict
PR_CONFLICT_EXIT=5
PR_CONFLICT_WORD=""  # the last read: conflicting | clear | unknown | unreadable
PR_CONFLICT_STREAK=0 # consecutive `conflicting` reads of PR_CONFLICT_HEAD
PR_CONFLICT_HEAD=""
PR_CONFLICT_NOTED=0

# pr_conflict_poll <who> <secs> <pr> <head> [gh args]... — one bounded read.
# Returns 0 only on a CONFIRMED conflict. Call it bare or in a condition, never
# inside `$( )`: the streak lives in the globals.
pr_conflict_poll() {
    local who="$1" secs="$2" pr="$3" head="$4" rc=0 out errf err="" line oid mergeable mss why
    shift 4
    # An unpinned wait can follow the PR to a new head: count that one afresh.
    [ "$PR_CONFLICT_HEAD" = "$head" ] || PR_CONFLICT_STREAK=0
    PR_CONFLICT_HEAD="$head"
    # gh's stderr goes to a file, for the note below. It must never reach the
    # parse: gh writes hints there on a SUCCESSFUL call (#1302). With no temp file
    # the read still counts; only gh's own words are lost.
    errf="$(command mktemp "${TMPDIR:-/tmp}/pr-conflict.XXXXXX" 2>/dev/null)" || errf=""
    out="$(bounded_run "$secs" gh pr view "$pr" "$@" \
        --json headRefOid,mergeable,mergeStateStatus \
        --jq '.headRefOid + " " + .mergeable + " " + .mergeStateStatus' 2>"${errf:-/dev/null}")" || rc=$?
    if [ -n "$errf" ]; then
        err="$(command cat "$errf" 2>/dev/null)" || err=""
        command rm -f "$errf"
    fi
    PR_CONFLICT_WORD=unreadable
    if [ "$rc" -eq 0 ]; then
        # Take the line shaped like the answer, so extra text on STDOUT is
        # skipped rather than parsed (#1424).
        while IFS= read -r line; do
            read -r oid mergeable mss <<<"$line" || true
            case "${mergeable:-}" in
                CONFLICTING) PR_CONFLICT_WORD=conflicting ;;
                UNKNOWN) PR_CONFLICT_WORD=unknown ;;
                MERGEABLE)
                    PR_CONFLICT_WORD=clear
                    [ "${mss:-}" != DIRTY ] || PR_CONFLICT_WORD=conflicting
                    ;;
                *) continue ;;
            esac
            # An answer about another commit says nothing about this one.
            [ "$oid" = "$head" ] || PR_CONFLICT_WORD=unknown
            break
        done <<<"$out"
    fi
    if [ "$PR_CONFLICT_WORD" = unreadable ] && [ "$PR_CONFLICT_NOTED" = 0 ]; then
        PR_CONFLICT_NOTED=1
        # gh's own words, as one bounded line of printable ASCII.
        why="$(command printf '%s' "$out${out:+${err:+ }}$err" | LC_ALL=C command tr -c ' -~' ' ')" || why=""
        command printf '%s: could not read whether PR #%s conflicts with its base (gh exit %s: %s); waiting without that check\n' \
            "$who" "$pr" "$rc" "${why:0:200}" >&2
    fi
    if [ "$PR_CONFLICT_WORD" != conflicting ]; then
        PR_CONFLICT_STREAK=0
        return 1
    fi
    PR_CONFLICT_STREAK=$((PR_CONFLICT_STREAK + 1))
    [ "$PR_CONFLICT_STREAK" -ge 2 ] || return 1
    command printf '%s: PR #%s conflicts with base; no CI will run; rebase %s onto the base, push, and wait on the new head\n' \
        "$who" "$pr" "$head" >&2
}

# pr_conflict_confirm <interval> <pr_conflict_poll args>... — call it where a
# wait is about to end some other way. When the last read was a first
# CONFLICTING, there is no next poll to confirm it, so wait one interval and read
# again. Otherwise it costs nothing. Returns 0 only on a CONFIRMED conflict.
pr_conflict_confirm() {
    [ "$PR_CONFLICT_WORD" = conflicting ] || return 1
    command sleep "$1"
    shift
    pr_conflict_poll "$@"
}
