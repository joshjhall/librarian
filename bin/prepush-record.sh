#!/usr/bin/env bash
# prepush-record.sh — the "pre-push already passed on this SHA" record (#1606).
#
# Usage:
#   bin/prepush-record.sh write  --remote NAME --branch B --sha SHA
#                                --scope full|narrowed --paths FILE
#                                [--keep "B2 B3"] [--root DIR]
#   bin/prepush-record.sh covers --remote NAME --branch B --sha SHA
#                                --paths FILE [--root DIR]
#
# WHY. The pre-push hook and a PR's first CI attempt run the same narrowed
# selection (tests/lib/narrow.sh) over nearly the same range. The hook writes
# this record after a green run; bin/ci-select.sh reads it and skips the
# narrowed test legs. It is a TIME SAVER ONLY: the Merge gate still passes on
# nothing but a full run, so a forged or wrong record can hide an early signal
# and can never merge anything. Anyone who can push can write one.
#
# FORMAT. refs/prepush/<branch> on the remote, a parentless commit with an empty
# tree whose message is:
#     prepush-record v1
#     sha=<40-hex commit the suite passed on>
#     scope=full|narrowed
#     paths:
#     <one changed path per line, sorted, as `git diff --name-only` prints it>
# scope=full covers every path. scope=narrowed covers only the listed ones. Both
# describe what is covered, which CUMULATIVE below may build from several runs.
#
# WHY A REF AND NOT A COMMIT STATUS (measured 2026-12-22). A status needs
# `statuses=write`, which the token that pushes from the dev container does not
# have (403), and it needs the commit to exist on the forge, which it does not
# until after the hook. A ref needs only the push access the pusher is already
# using, and it is in place before CI starts. Its three costs are handled here:
#   - RECURSION: a push runs pre-push. This one runs with hooks off
#     (core.hooksPath=/dev/null), for this command only. It carries an empty
#     tree, so no gate has anything to check.
#   - PILE-UP: one ref per branch, overwritten by each push. The merge step
#     deletes it with the branch (the workflow plugin's prune-remote-branch.sh,
#     #1638). For branches that go any other way, `write` also deletes every
#     record whose branch is gone from the remote, except those named in --keep:
#     branches the same push creates. That can still race another clone's FIRST
#     push of a new branch; the loser's CI runs narrowed.
#   - RULESETS: this repo's target the default branch only, and Actions `push`
#     triggers fire only for branches and tags.
#
# CUMULATIVE (#1614). A fast-forward push tests only <remote-sha>..<sha>, so
# `write` adds what the existing record covers to what this run covered, and a
# follow-up push can still cover the whole PR. It does so only when
#   - the existing record's commit is an ancestor of --sha, and
#   - every path that differs between those two commits is in this run's list.
# Every other path then has the content the recorded pass ran on. That one test
# holds for the ordinary follow-up push and for a retry after a failed push, and
# fails when a push in between left no record (skipped gate, dirty tree,
# --no-verify): its paths differ and are not in the list. A list is a net diff, so
# a change that was later reverted can be missing from it too. That also fails.
# A push that rewrites the recorded commit fails the first test. One that rewrites
# only later commits does not: the recorded commit is still an ancestor, and the
# second test decides. A record that is missing or cannot be read carries nothing
# either. Whenever nothing is carried, `write` records this run alone.
# A narrowed run that carries a full pass is recorded as scope=full.
# REUSED BRANCH NAME (#1638). A record left by an earlier branch of the same name
# needs no extra check, because nothing is trusted by name. `covers` requires the
# exact commit, and the two tests above decide what `write` may carry: after a
# squash merge the old commit is not an ancestor, and after a merge commit only
# paths whose content is unchanged since the recorded pass are left.
# TRADE-OFF, accepted: stages mapped only to earlier paths are not re-run on later
# commits until the full run before the merge. A later commit that breaks one
# shows up there, not in the PR's first CI attempt.
#
# Exit codes:
#   write   0 recorded; 1 not recorded (reason on stderr). Callers must not
#           fail a push over it.
#   covers  0 the record covers every path in FILE; 1 it does not, or could not
#           be read. One line on stdout says why, both ways.
#   both    2 usage error
#
# Env: PREPUSH_RECORD_TIMEOUT, the seconds one network call may take (default 20).
#
# bash-3.2 + git + coreutils.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/bounded-run.sh
. "$SELF_DIR/bounded-run.sh"

NET_TIMEOUT="${PREPUSH_RECORD_TIMEOUT:-20}"
REF_PREFIX="refs/prepush/"

usage() {
    [ -z "${1:-}" ] || command printf 'prepush-record: %s\n' "$1" >&2
    command printf 'usage: prepush-record.sh write|covers --remote NAME --branch B --sha SHA --paths FILE [--scope full|narrowed] [--keep BRANCHES] [--root DIR]\n' >&2
    exit 2
}

CMD="${1:-}"
case "$CMD" in
    write | covers) shift ;;
    *) usage "first argument must be write or covers" ;;
esac

REMOTE=""
BRANCH=""
SHA=""
SCOPE=""
PATHS=""
KEEP=""
ROOT="$(cd "$SELF_DIR/.." && pwd)"
while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || usage "$1 needs a value"
    case "$1" in
        --remote) REMOTE="$2" ;;
        --branch) BRANCH="$2" ;;
        --sha) SHA="$2" ;;
        --scope) SCOPE="$2" ;;
        --paths) PATHS="$2" ;;
        --keep) KEEP="$2" ;;
        --root) ROOT="$2" ;;
        *) usage "unknown flag '$1'" ;;
    esac
    shift 2
done

is_sha() {
    case "$1" in
        '' | *[!0-9a-f]*) return 1 ;;
    esac
    [ "${#1}" -eq 40 ]
}

case "$REMOTE" in '' | -*) usage "bad --remote '$REMOTE'" ;; esac
git check-ref-format "$REF_PREFIX$BRANCH" 2>/dev/null || usage "bad --branch '$BRANCH'"
is_sha "$SHA" || usage "--sha must be a full lowercase hex SHA, got '$SHA'"
[ -r "$PATHS" ] || usage "cannot read --paths '$PATHS'"
case "$NET_TIMEOUT" in '' | 0 | *[!0-9]*) usage "PREPUSH_RECORD_TIMEOUT must be a positive integer" ;; esac
if [ "$CMD" = write ]; then
    case "$SCOPE" in full | narrowed) ;; *) usage "--scope must be full or narrowed" ;; esac
fi

REF="$REF_PREFIX$BRANCH"

# net <git args> — one bounded git network call: no hooks, no credential prompt.
net() {
    GIT_TERMINAL_PROMPT=0 bounded_run "$NET_TIMEOUT" \
        git -C "$ROOT" -c core.hooksPath=/dev/null "$@" </dev/null
}

# read_record — fetch $REF and set REC_SHA, REC_SCOPE and the file REC_PATHS.
# Returns 1 with the reason in $why. The object is read by the ID the remote
# listed, never through FETCH_HEAD, which another process may rewrite.
why=""
REC_SHA=""
REC_SCOPE=""
read_record() {
    local listing oid body
    listing="$(net ls-remote "$REMOTE" "$REF" 2>/dev/null)" || {
        why="cannot list $REF on $REMOTE"
        return 1
    }
    oid="$(command printf '%s\n' "$listing" | command awk -v r="$REF" '$2 == r { print $1 }')"
    if [ -z "$oid" ]; then
        why="no record"
        return 1
    fi
    if ! git -C "$ROOT" cat-file -e "$oid^{commit}" 2>/dev/null; then
        net fetch -q --no-tags --no-recurse-submodules --no-write-fetch-head \
            "$REMOTE" "$REF" >/dev/null 2>&1 || {
            why="cannot fetch $REF"
            return 1
        }
    fi
    body="$(git -C "$ROOT" cat-file commit "$oid" 2>/dev/null | command sed '1,/^$/d')"
    # Fixed line positions: a path can then never be read as a header.
    if [ "$(command printf '%s\n' "$body" | command sed -n 1p)" != "prepush-record v1" ] ||
        [ "$(command printf '%s\n' "$body" | command sed -n 4p)" != "paths:" ]; then
        why="unreadable record"
        return 1
    fi
    REC_SHA="$(command printf '%s\n' "$body" | command sed -n '2s/^sha=//p')"
    REC_SCOPE="$(command printf '%s\n' "$body" | command sed -n '3s/^scope=//p')"
    # Checked before anything prints it: anyone who can push can write a record.
    is_sha "$REC_SHA" || {
        why="unreadable record"
        return 1
    }
    case "$REC_SCOPE" in
        full | narrowed) ;;
        *)
            why="unreadable record"
            return 1
            ;;
    esac
    command printf '%s\n' "$body" | command sed '1,4d' | command awk 'NF' | LC_ALL=C command sort -u >"$REC_PATHS" || {
        why="cannot read the recorded paths"
        return 1
    }
}

fail() {
    command printf 'prepush-record: not recorded: %s\n' "$1" >&2
    exit 1
}

# refuse <reason> — exit 1 before the two commands part ways: `covers` gives its
# reason on stdout, `write` on stderr.
refuse() {
    [ "$CMD" = covers ] || fail "$1"
    command printf '%s\n' "$1"
    exit 1
}

TMP="$(command mktemp -d "${TMPDIR:-/tmp}/prepush-record.XXXXXX" 2>/dev/null)" ||
    refuse "cannot create a temp directory"
trap 'command rm -rf "$TMP"' EXIT
REC_PATHS="$TMP/recorded"
WANT="$TMP/want"
# A list cut short here would read as covered.
command awk 'NF' "$PATHS" | LC_ALL=C command sort -u >"$WANT" ||
    refuse "cannot build the path list"

if [ "$CMD" = covers ]; then
    if ! read_record; then
        command printf '%s\n' "$why"
        exit 1
    fi
    if [ "$REC_SHA" != "$SHA" ]; then
        command printf 'the record is for %s, not %s\n' "$REC_SHA" "$SHA"
        exit 1
    fi
    # An empty list has nothing to prove, and would read as covered.
    if [ ! -s "$WANT" ]; then
        command printf 'no paths to check\n'
        exit 1
    fi
    if [ "$REC_SCOPE" = narrowed ]; then
        LC_ALL=C command comm -23 "$WANT" "$REC_PATHS" >"$TMP/missing" || {
            command printf 'cannot compare the path lists\n'
            exit 1
        }
        if [ -s "$TMP/missing" ]; then
            command printf 'the record does not cover %s path(s), first: %s\n' \
                "$(command awk 'END { print NR }' "$TMP/missing")" "$(command sed -n 1p "$TMP/missing")"
            exit 1
        fi
    fi
    command printf 'pre-push passed on %s, coverage: %s\n' "$SHA" "$REC_SCOPE"
    exit 0
fi

# --- write -----------------------------------------------------------------------
# carry — add the existing record's coverage to COVER and WANT (see CUMULATIVE).
# Returns 1 with the reason in $why, leaving both as they were.
COVER="$SCOPE"
carry() {
    local untested
    read_record || return 1
    if ! git -C "$ROOT" merge-base --is-ancestor "$REC_SHA" "$SHA" 2>/dev/null; then
        why="the record is for $REC_SHA, which is not an ancestor"
        return 1
    fi
    # --no-renames, as the hook lists paths.
    git -C "$ROOT" diff --no-renames --name-only "$REC_SHA" "$SHA" >"$TMP/diff" 2>/dev/null &&
        LC_ALL=C command sort -u "$TMP/diff" >"$TMP/since" &&
        LC_ALL=C command comm -23 "$TMP/since" "$WANT" >"$TMP/untested" &&
        LC_ALL=C command sort -u "$WANT" "$REC_PATHS" >"$TMP/union" || {
        why="cannot compare with the record for $REC_SHA"
        return 1
    }
    if [ -s "$TMP/untested" ]; then
        untested="$(command sed -n 1p "$TMP/untested")"
        why="this run did not test $untested, changed since the record for $REC_SHA"
        return 1
    fi
    WANT="$TMP/union"
    [ "$REC_SCOPE" = narrowed ] || COVER=full
}
note=""
# A full run already covers everything.
if [ "$SCOPE" = narrowed ]; then
    if carry; then
        note=", with the $REC_SCOPE coverage recorded on $REC_SHA"
    elif [ "$why" != "no record" ]; then # the normal case on a first push
        note=" (nothing carried over: $why)"
    fi
fi

# Drop records whose branch is gone. First, because a stale `x` blocks `x/y`.
if net ls-remote "$REMOTE" 'refs/heads/*' "$REF_PREFIX*" >"$TMP/refs" 2>/dev/null; then
    stale=()
    while IFS= read -r r; do
        [ -z "$r" ] || stale+=(":$r")
    done <<<"$(KEEP="$KEEP" command awk -v own="$REF" '
        BEGIN { n = split(ENVIRON["KEEP"], k); for (i = 1; i <= n; i++) live[k[i]] = 1 }
        index($2, "refs/heads/") == 1 { live[substr($2, 12)] = 1 }
        index($2, "refs/prepush/") == 1 && $2 != own { rec[substr($2, 14)] = 1 }
        END { for (b in rec) if (!(b in live)) print "refs/prepush/" b }' "$TMP/refs")"
    if [ "${#stale[@]}" -gt 0 ]; then
        net push -q "$REMOTE" "${stale[@]}" >/dev/null 2>&1 ||
            command printf 'prepush-record: could not delete %s stale record(s)\n' "${#stale[@]}" >&2
    fi
else
    fail "cannot list refs on $REMOTE"
fi

{
    command printf 'prepush-record v1\nsha=%s\nscope=%s\npaths:\n' "$SHA" "$COVER"
    command cat "$WANT"
} >"$TMP/message"
tree="$(git -C "$ROOT" hash-object -t tree -w --stdin </dev/null 2>/dev/null)" && [ -n "$tree" ] ||
    fail "cannot write the empty tree"
# A fixed identity: the record must not depend on (or publish) the user's.
commit="$(GIT_AUTHOR_NAME=prepush-record GIT_AUTHOR_EMAIL=prepush-record@localhost \
    GIT_COMMITTER_NAME=prepush-record GIT_COMMITTER_EMAIL=prepush-record@localhost \
    git -C "$ROOT" commit-tree "$tree" -F "$TMP/message" 2>/dev/null)" && [ -n "$commit" ] ||
    fail "cannot create the record commit"
net push -q "$REMOTE" "+$commit:$REF" >/dev/null 2>"$TMP/err" ||
    fail "push of $REF failed: $(command tail -n 1 "$TMP/err")"
command printf 'prepush-record: recorded a %s pass on %s at %s%s\n' "$SCOPE" "$SHA" "$REF" "$note"
