#!/usr/bin/env bash
# lefthook pre-push `quality-gates`: run the suite NARROWED to what this push
# changes, with its shards in PARALLEL (#1020).
#
# WHY. The hook used to run a bare `bash tests/run-all.sh`: every stage,
# serially — ~748s measured on one box, 26-35 min when three golems pushed at
# once. CI already runs the FULL suite as a sharded matrix, and the merge
# invariant (green CI before any merge) is what guarantees coverage. So the hook
# only has to be a FAST EARLY SIGNAL for what this push's own changes can break.
#
# WHAT IT RUNS, decided in this order:
#   1. every pushed ref is a deletion  -> nothing (#1054, bin/push-is-pure-delete.sh)
#   2. LIBRARIAN_PREPUSH_FULL=1        -> the full suite
#   3. no refs, and the remote has HEAD -> nothing. git runs this hook for an
#      up-to-date push too, with an empty stdin. Without the second half, a hook
#      that lost its stdin would skip every push.
#   4. the pushed range is undecidable -> the full suite (says why)
#   5. no changed path starts the suite -> nothing. plugins/, tests/ and every path
#      narrow_failopen_reason names start it; docs/ does not, since no stage maps
#      most of docs/ and a prose-only push would run the full suite (#1692). CI
#      checks such a push before the merge. The choice is made here and not by a
#      lefthook `glob:`, which never sees a deleted path (#1702).
#   6. otherwise                       -> run-all.sh --changed-files <list>, which
#      narrows by text match and itself falls back to the full suite on any
#      path it cannot map (tests/lib/narrow.sh — read its header for the
#      approximation's limits). --changed-base goes with it when every pushed ref
#      has the same range base, so a split suite can read its own diff (#1875).
# Each runs `--parallel` (all shards at once) unless LIBRARIAN_PREPUSH_SERIAL=1,
# for a memory-tight host.
#
# THE PUSHED RANGE COMES FROM STDIN, not lefthook's {push_files}, which is
# `git diff HEAD @{push}` and never looks at the ref actually being pushed (the
# same blind spot #1054 hit). Per ref line `<local-ref> <local-sha> <remote-ref>
# <remote-sha>`:
#   - remote sha an ancestor of local sha (fast-forward)
#       -> git diff <remote-sha> <local-sha>
#   - remote sha NOT an ancestor (rewritten push: rebase + --force-with-lease),
#     or remote sha all-zero (new branch/tag)
#       -> diff from the merge-base of <local-sha> with PREPUSH_BASE_REF, else
#          origin/HEAD, else origin/main (#1318)
# The rewritten case must not diff from <remote-sha>: that is the old tip on
# the OLD base, so the range would carry every commit main gained meanwhile —
# often a bin/ or tests/lib/ path that forces the full suite for work that is
# not on this branch and that CI already tested on main. Two consequences:
#   - REPLACE, not union: a path the old tip changed and the new tip reverted
#     no longer differs from base, so not running its gates is correct.
#   - A stale local origin/main (the rebase used a newer main than was fetched)
#     yields an OLDER merge-base, so the list is WIDER — it runs more, never
#     less.
# Any step that cannot be resolved FAILS OPEN to the full suite — never to
# running less.
#
# AFTER A GREEN RUN it records the pass on the remote (#1606, $1 = the remote's
# name, from lefthook), so the PR's first CI attempt can skip repeating it. See
# bin/prepush-record.sh, which also carries over what an earlier push's
# record still covers (#1614). Only when what ran IS what is pushed: HEAD is
# the pushed sha and the tree was clean before and after. And only when no gate
# skipped (exit 77), bar SKIPS_OK below: the suite is green over a gate that did
# not run, but CI must not reuse that. A record that cannot be written costs a
# repeated CI run and never fails the push.
# LIBRARIAN_PREPUSH_RECORD=0 turns it off. Set it for `git push --dry-run` too:
# git runs this hook then and does not say so, so the record is still pushed.
# Not seen here: single cases a green suite skipped (skip_test, e.g. no tmux).
# Those first run in the full run before the merge.
#
# AT MOST N SUITES RUN AT ONCE on this host (#1604). A push waits for a slot just
# before the suite starts and frees it as soon as the suite ends. The wait is
# bounded, and the suite then runs anyway. See bin/prepush-slots.sh for the
# LIBRARIAN_PREPUSH_SLOTS and LIBRARIAN_PREPUSH_SLOT_WAIT settings.
#
# PREPUSH_RUN_ALL overrides the runner path (tests stub it).

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN_ALL="${PREPUSH_RUN_ALL:-$ROOT/tests/run-all.sh}"

# shellcheck source=bin/prepush-slots.sh
. "$ROOT/bin/prepush-slots.sh"

REMOTE="${1:-}"

refs="$(cat)"

if command printf '%s\n' "$refs" | bash "$ROOT/bin/push-is-pure-delete.sh"; then
    command printf 'quality-gates: skipped — this push only deletes refs (#1054)\n'
    exit 0
fi

mode=""
if [ "${LIBRARIAN_PREPUSH_SERIAL:-}" != "1" ]; then
    mode="--parallel"
fi

is_zero() {
    case "$1" in
        "" | *[!0]*) return 1 ;;
    esac
    return 0
}

# clean_head — print HEAD's sha when the working tree matches it exactly
# (untracked files count: the suite walks the tree). Otherwise print nothing.
clean_head() {
    local st
    st="$(git -C "$ROOT" status --porcelain --untracked-files=normal 2>/dev/null)" && [ -z "$st" ] || return 0
    git -C "$ROOT" rev-parse --verify -q HEAD 2>/dev/null || return 0
}
tested_head="$(clean_head)"

# SKIPS_OK — stages whose skip does not stop a pass being recorded, one label per
# line exactly as tests/shards/ spells it. The first two skip in CI's own legs as
# well. agnix is different: a CI leg normally does run it, so a pass from a box
# without agnix gives up that early result, and only the full run before the merge
# checks it. Accepted, since otherwise such a box could never record a pass. Any
# other skipped stage is one a CI leg would have run.
SKIPS_OK="repo-baseline pins agree with the containers build
gitleaks config allowlist
agnix error-free"

# run-all.sh appends the label of every skipped stage here.
skip_log="$(command mktemp "${TMPDIR:-/tmp}/prepush-skips.XXXXXX")" || skip_log=""
list=""
trap 'prepush_slot_release; command rm -rf ${skip_log:+"$skip_log"} ${list:+"$list"}' EXIT

# record_pass <full|narrowed> <paths file> — after a green run, one record per
# pushed branch whose tip is the commit the suite ran on. Always returns 0.
record_pass() {
    local lref lsha rref rsha skipped pushed
    [ "${LIBRARIAN_PREPUSH_RECORD:-1}" != "0" ] || return 0
    [ -n "$REMOTE" ] && git -C "$ROOT" remote get-url "$REMOTE" >/dev/null 2>&1 || return 0
    if [ -z "$tested_head" ] || [ "$(clean_head)" != "$tested_head" ]; then
        command printf 'quality-gates: pass not recorded for CI — the working tree is not a clean checkout of HEAD\n'
        return 0
    fi
    # A forced smoke tier swept less than a CI leg would (tests/lib/tier.sh).
    if [ "${LIBRARIAN_TEST_TIER:-}" = smoke ] && [ "${LIBRARIAN_PREPUSH_FULL:-}" != 1 ]; then
        command printf 'quality-gates: pass not recorded for CI — LIBRARIAN_TEST_TIER=smoke\n'
        return 0
    fi
    if [ -z "$skip_log" ] || [ ! -f "$skip_log" ] || [ ! -r "$skip_log" ]; then
        command printf 'quality-gates: pass not recorded for CI — cannot tell whether a gate was skipped\n'
        return 0
    fi
    skipped="$(SKIPS_OK="$SKIPS_OK" command awk '
        BEGIN { n = split(ENVIRON["SKIPS_OK"], a, "\n"); for (i = 1; i <= n; i++) fine[a[i]] = 1 }
        NF && !($0 in fine) && !seen[$0]++ { printf "%s%s", sep, $0; sep = "; " }' "$skip_log")" || {
        command printf 'quality-gates: pass not recorded for CI — cannot read which gates were skipped\n'
        return 0
    }
    if [ -n "$skipped" ]; then
        command printf 'quality-gates: pass not recorded for CI — did not run here: %s\n' "$skipped"
        return 0
    fi
    # None of these need exist on the remote yet, so no write may sweep another's.
    pushed="$(command printf '%s\n' "$refs" | command awk '
        $1 != "(delete)" && index($3, "refs/heads/") == 1 { print substr($3, 12) }')"
    # shellcheck disable=SC2034  # lref and rsha are positional
    while read -r lref lsha rref rsha; do
        [ "$lsha" = "$tested_head" ] || continue
        case "$rref" in refs/heads/*) ;; *) continue ;; esac
        bash "$ROOT/bin/prepush-record.sh" write --remote "$REMOTE" --branch "${rref#refs/heads/}" \
            --sha "$lsha" --scope "$1" --paths "$2" --keep "$pushed" || :
    done <<<"$refs"
    return 0
}

# run_suite [flag...] — the suite, in a slot. Returns the suite's status.
run_suite() {
    local rc=0
    prepush_slot_take
    # The wait can be long. If the tree changed during it, the suite does not test
    # what was pushed, and record_pass must not say it did.
    [ "$(clean_head)" = "$tested_head" ] || tested_head=""
    # shellcheck disable=SC2086  # mode is empty or one flag
    LIBRARIAN_SKIP_LOG="$skip_log" prepush_slot_run "$RUN_ALL" $mode "$@" || rc=$?
    prepush_slot_release
    return "$rc"
}

run_full() {
    command printf 'quality-gates: FULL SUITE — %s\n' "$1"
    run_suite || return $?
    record_pass full /dev/null
}

if [ "${LIBRARIAN_PREPUSH_FULL:-}" = "1" ]; then
    run_full "LIBRARIAN_PREPUSH_FULL=1"
    exit $?
fi

if [ -z "$refs" ] && [ -n "$REMOTE" ] &&
    [ -n "$(git -C "$ROOT" for-each-ref --count=1 --contains HEAD "refs/remotes/$REMOTE/" 2>/dev/null)" ]; then
    command printf 'quality-gates: skipped — nothing to push, %s already has HEAD\n' "$REMOTE"
    exit 0
fi

has_commit() {
    git -C "$ROOT" cat-file -e "$1^{commit}" 2>/dev/null
}

base_for_new_ref() {
    local cand mb
    for cand in ${PREPUSH_BASE_REF:-} origin/HEAD origin/main; do
        has_commit "$cand" || continue
        mb="$(git -C "$ROOT" merge-base "$cand" "$1" 2>/dev/null)" || continue
        [ -n "$mb" ] || continue
        command printf '%s' "$mb"
        return 0
    done
    return 1
}

# changed_paths — print the union of changed paths over every non-delete ref;
# returns non-zero with the reason in $why when the range is undecidable. Sets
# $range_base to the commit the range starts at, or "" when refs disagree on it.
why=""
range_base=""
changed_paths() {
    local line lref lsha rref rsha base saw=0 out rewritten
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        read -r lref lsha rref rsha <<<"$line"
        if [ -z "${rsha:-}" ]; then
            why="malformed ref line: $line"
            return 1
        fi
        [ "$lref" = "(delete)" ] && continue
        [ "$saw" -ne 0 ] || saw=1
        rewritten=""
        if ! has_commit "$lsha"; then
            why="local sha $lsha is not a commit here"
            return 1
        fi
        if is_zero "$rsha"; then
            base="$(base_for_new_ref "$lsha")" || {
                why="new ref $lref has no resolvable base (set PREPUSH_BASE_REF)"
                return 1
            }
        else
            if ! has_commit "$rsha"; then
                why="remote sha $rsha for $rref is not present locally"
                return 1
            fi
            if git -C "$ROOT" merge-base --is-ancestor "$rsha" "$lsha" 2>/dev/null; then
                base="$rsha"
            else
                # Rewritten push (rebase + force-push): rsha is the OLD tip on
                # the OLD base, so rsha..lsha would carry main's commits too.
                rewritten=1
                base="$(base_for_new_ref "$lsha")" || {
                    why="non-fast-forward push of $rref has no resolvable base (set PREPUSH_BASE_REF)"
                    return 1
                }
            fi
        fi
        if [ "$saw" -eq 1 ]; then
            range_base="$base"
        elif [ "$range_base" != "$base" ]; then
            range_base=""
        fi
        saw=2
        # --no-renames: a rename must list its OLD path too, so a gate that
        # still names the old file is selected (or the path falls back to full).
        out="$(git -C "$ROOT" diff --no-renames --name-only "$base" "$lsha" 2>/dev/null)" || {
            why="git diff $base $lsha failed"
            return 1
        }
        # A branch rewound to a commit its base already has: the remote's files do
        # change, and this range cannot say which.
        if [ -n "$rewritten" ] && [ -z "$out" ]; then
            why="non-fast-forward push of $rref adds nothing to its base"
            return 1
        fi
        [ -z "$out" ] || command printf '%s\n' "$out" || {
            why="cannot write the change list"
            return 1
        }
    done <<<"$refs"
    if [ "$saw" -eq 0 ]; then
        why="no ref lines on stdin"
        return 1
    fi
    return 0
}

list="$(command mktemp "${TMPDIR:-/tmp}/prepush-changed.XXXXXX")" || {
    run_full "cannot create a temp file for the change list"
    exit $?
}

# Called in THIS shell (redirected, not inside $(...)) so the `why` and
# `range_base` it sets survive.
if ! changed_paths >"$list"; then
    run_full "${why:-pushed range undecidable}"
    exit $?
fi
sorted="$(command awk 'NF' "$list" | LC_ALL=C command sort -u)" || {
    run_full "cannot read the change list"
    exit $?
}

command printf '%s\n' "$sorted" >"$list" || {
    run_full "cannot write the sorted change list"
    exit $?
}

# starts_suite — 0 when some path in the list starts the suite, 1 when none does, 2
# when the list cannot be read. An empty list starts nothing: the range is known
# here, and the push changes no file (a tag on a commit the remote has, say).
starts_suite() {
    local p
    while IFS= read -r p; do
        p="${p#\"}" # git quotes a path with unusual characters
        case "$p" in plugins/* | tests/*) return 0 ;; esac
        [ -z "$(narrow_failopen_reason "$p")" ] || return 0
    done <"$list" || return 2
    return 1
}

# shellcheck source=tests/lib/narrow.sh
if ! . "$ROOT/tests/lib/narrow.sh" || ! command -v narrow_failopen_reason >/dev/null; then
    run_full "cannot read tests/lib/narrow.sh"
    exit $?
fi
starts=0
starts_suite || starts=$?
if [ "$starts" -gt 1 ]; then
    run_full "cannot read the sorted change list"
    exit $?
elif [ "$starts" -eq 1 ]; then
    command printf 'quality-gates: skipped — no changed path starts the suite; CI checks this push before the merge\n'
    exit 0
fi

command printf 'quality-gates: %s changed path(s) in the pushed range\n' \
    "$(command awk 'NF' "$list" | command wc -l | command tr -d ' ')"
run_suite --changed-files "$list" ${range_base:+--changed-base "$range_base"} || exit $?
record_pass narrowed "$list"
