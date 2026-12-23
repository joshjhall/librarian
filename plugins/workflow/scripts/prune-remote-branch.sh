#!/usr/bin/env bash
# prune-remote-branch.sh — delete a MERGED branch from the remote, together with
# its pre-push record, and verify that both are gone.
#
# Usage: prune-remote-branch.sh BRANCH [REMOTE]        (REMOTE default: origin)
#
# THE CALLER MUST HAVE READ THE PR STATE AS `MERGED`. This script does not check
# it, and deleting the source branch of an unmerged PR is hard to recover.
#
# Deletes, when present:
#   refs/heads/BRANCH     the PR's source branch (#653)
#   refs/prepush/BRANCH   the record a repo's pre-push hook may leave for CI
#                         (#1606). A forge's delete-branch setting and
#                         `gh pr merge --delete-branch` do not know about it, so
#                         one was left behind per merged branch (#1638). A repo
#                         without such records gets no second push.
#
# Two pushes, not one: git aborts a whole `--delete` push when one of its refs is
# already gone, so a combined push could leave the branch behind. Both run the
# repo's hooks as usual.
#
# FAIL-OPEN. The merge has landed, so a refused, unreachable or already-deleted
# ref is a warning on stderr and never a non-zero exit. The verdicts come from
# re-reading the remote, not from an exit code:
#   branch=deleted|absent|present|unknown
#   record=deleted|absent|present|unknown
# absent: it was not there to begin with. present: it survived. unknown: the
# remote could not be read, which is never reported as gone.
#
# Exit codes: 0 done, whatever the verdicts; 2 usage error.
#
# Env: PRUNE_REMOTE_TIMEOUT, seconds one remote READ may take (default 30). The
# pushes are not bounded, because the repo's own pre-push hook sets their length.
#
# bash-3.2 + git + coreutils.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./bounded-run.sh
. "$SCRIPT_DIR/bounded-run.sh"

die_usage() {
    command printf 'prune-remote-branch: %s\nUsage: prune-remote-branch.sh BRANCH [REMOTE]\n' "$1" >&2
    exit 2
}

[ $# -ge 1 ] && [ $# -le 2 ] || die_usage "expected 1 or 2 arguments, got $#"
BRANCH="$1"
REMOTE="${2:-origin}"
READ_TIMEOUT="${PRUNE_REMOTE_TIMEOUT:-30}"
case "$BRANCH" in -* | refs/*) die_usage "pass a plain branch name, got '$BRANCH'" ;; esac
git check-ref-format "refs/heads/$BRANCH" 2>/dev/null || die_usage "bad branch name '$BRANCH'"
case "$REMOTE" in '' | -*) die_usage "bad remote '$REMOTE'" ;; esac
case "$READ_TIMEOUT" in '' | 0 | *[!0-9]*) die_usage "PRUNE_REMOTE_TIMEOUT must be a positive integer" ;; esac

HEAD_REF="refs/heads/$BRANCH"
RECORD_REF="refs/prepush/$BRANCH"
export GIT_TERMINAL_PROMPT=0

# list — the remote's copies of the two refs, one name per line. On failure git's
# reason, or the timeout, is on stderr.
list() {
    local out rc=0
    out="$(bounded_run "$READ_TIMEOUT" git ls-remote "$REMOTE" "$HEAD_REF" "$RECORD_REF")" || rc=$?
    if [ "$rc" -ne 0 ]; then
        [ "$rc" -ne 124 ] ||
            command printf 'prune-remote-branch: no answer from %s within %ss\n' "$REMOTE" "$READ_TIMEOUT" >&2
        return 1
    fi
    command printf '%s\n' "$out" | command awk '{ print $2 }'
}

# has <list> <ref> — exact match: ls-remote also matches a ref that merely ENDS
# in the name it was given.
has() {
    case "
$1
" in
        *"
$2
"*) return 0 ;;
    esac
    return 1
}

# drop <ref> — delete it if it was listed; git's reason goes to stderr on failure.
drop() {
    local err
    has "$before" "$1" || return 0
    err="$(git push "$REMOTE" --delete "$1" </dev/null 2>&1)" ||
        command printf 'prune-remote-branch: deleting %s failed: %s\n' "$1" \
            "$(command printf '%s\n' "$err" | command tail -n 10)" >&2
}

# verdict <ref>
verdict() {
    if ! has "$before" "$1"; then
        command printf 'absent'
    elif [ "$after_ok" -eq 0 ]; then
        command printf 'unknown'
    elif has "$after" "$1"; then
        command printf 'present'
    else
        command printf 'deleted'
    fi
}

if ! before="$(list)"; then
    command printf 'branch=unknown\nrecord=unknown\n'
    command printf 'prune-remote-branch: WARNING: cannot list refs on %s; nothing deleted\n' "$REMOTE" >&2
    exit 0
fi
drop "$HEAD_REF"
drop "$RECORD_REF"

after="$before"
after_ok=1
if has "$before" "$HEAD_REF" || has "$before" "$RECORD_REF"; then
    after="$(list)" || after_ok=0
fi

branch="$(verdict "$HEAD_REF")"
record="$(verdict "$RECORD_REF")"
command printf 'branch=%s\nrecord=%s\n' "$branch" "$record"
case "$branch:$record" in
    *present* | *unknown*)
        command printf 'prune-remote-branch: WARNING: not confirmed gone from %s: %s=%s %s=%s\n' \
            "$REMOTE" "$HEAD_REF" "$branch" "$RECORD_REF" "$record" >&2
        ;;
esac
exit 0
