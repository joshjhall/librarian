#!/usr/bin/env bash
# ci-select.sh — decide whether a CI run is FULL, NARROWED or PREPUSH (#1329, #1606).
#
# Usage:
#   bin/ci-select.sh --event NAME --out FILE [--base SHA] [--head SHA]
#                    [--tiering VALUE] [--full-reason TEXT] [--root DIR]
#                    [--record-remote NAME --record-branch BRANCH]
#
# Prints two key=value lines on stdout and, under GitHub Actions, appends the
# same two to $GITHUB_OUTPUT:
#   mode=full|narrowed|prepush
#   reason=<one line: why>
# On mode=narrowed, FILE holds the sorted, de-duplicated changed paths for
# `tests/run-all.sh --changed-files FILE`, and GITHUB_OUTPUT also gets them as
# a multi-line `changed` output for the matrix legs, plus `base`, the merge-base
# that list was measured from (`run-all.sh --changed-base`, #1875). On mode=full, FILE is
# written empty, neither output is written, and nothing may be passed to
# run-all.sh.
#
# mode=prepush (#1606) replaces a NARROWED verdict, never a full one, when the
# pre-push hook left a record on --record-remote that it already passed on
# exactly --head, covering every changed path (bin/prepush-record.sh; earlier
# pushes' passes may supply part of that coverage, #1614). ci.yml
# then skips the narrowed legs. They are not an exact repeat: the hook tested the
# branch head, the legs test GitHub's merge ref, so a conflict in meaning with a
# newer main shows only in the full run before the merge. Like
# mode=full it leaves FILE empty and writes no `changed` output. Any doubt about
# the record is mode=narrowed, with the doubt in the reason. The Merge gate
# refuses prepush exactly as it refuses narrowed.
#
# ONE MAPPING SOURCE. The narrowed/full verdict is tests/lib/narrow.sh's own
# narrow_init over the same shard manifest run-all.sh enumerates. This script
# adds only the CI-side inputs the pre-push hook gets from git's stdin, and
# restates no fail-open rule. That matters for the Merge gate. Each matrix leg
# re-runs narrow_init on the same list and tree and reaches the same verdict,
# so "mode=narrowed" here means the legs really narrowed. A second
# implementation could disagree with them and report a full run that was not.
#
# RANGE: merge-base form, `git diff <base>...<head>`, so a PR is measured
# against the commit it forked from, never against a base tip that has moved
# since (#1318's lesson, applied from the start).
#
# FAIL TOWARD RUNNING MORE. Every case this script cannot decide is mode=full:
# tiering off, a forced full run, a non-PR event, a missing or absent SHA, a
# failed merge-base or diff, an empty range, and an unreadable runner. So are
# narrow_init's own fail-open cases (shared plumbing incl. .github/**, an
# unmapped path). A usage error exits 2, and the workflow treats a missing
# `mode` output as full, so even this script crashing runs MORE, never less.
#
# Pure bash-3.2 + git + coreutils.

set -uo pipefail

EVENT=""
OUT=""
BASE=""
HEAD=""
TIERING=""
FULL_REASON=""
REC_REMOTE=""
REC_BRANCH=""
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SELF_DIR/.." && pwd)"

usage() {
    command printf 'usage: ci-select.sh --event NAME --out FILE [--base SHA] [--head SHA] [--tiering VALUE] [--full-reason TEXT] [--root DIR] [--record-remote NAME --record-branch BRANCH]\n' >&2
    exit 2
}

while [ $# -gt 0 ]; do
    case "$1" in
        --event | --out | --base | --head | --tiering | --full-reason | --root | --record-remote | --record-branch)
            [ $# -ge 2 ] || usage
            case "$1" in
                --event) EVENT="$2" ;;
                --out) OUT="$2" ;;
                --base) BASE="$2" ;;
                --head) HEAD="$2" ;;
                --tiering) TIERING="$2" ;;
                --full-reason) FULL_REASON="$2" ;;
                --root) ROOT="$2" ;;
                --record-remote) REC_REMOTE="$2" ;;
                --record-branch) REC_BRANCH="$2" ;;
            esac
            shift 2
            ;;
        *) usage ;;
    esac
done
[ -n "$EVENT" ] && [ -n "$OUT" ] || usage

if ! : >"$OUT" 2>/dev/null; then
    command printf 'ci-select: FATAL: cannot write the change list %s\n' "$OUT" >&2
    exit 2
fi

# emit <mode> <reason> — the verdict, on stdout and (under Actions) in
# GITHUB_OUTPUT and the job summary. A summary/output write failure is loud on
# stderr but does not change the verdict.
emit() {
    local mode="$1" reason="$2"
    # A newline would split one output into two keys; keep the reason one line.
    reason="$(command printf '%s' "$reason" | command tr '\n\r' '  ')"
    command printf 'mode=%s\nreason=%s\n' "$mode" "$reason"
    if [ -n "${GITHUB_OUTPUT:-}" ]; then
        command printf 'mode=%s\nreason=%s\n' "$mode" "$reason" >>"$GITHUB_OUTPUT" ||
            command printf 'ci-select: WARNING: could not append to GITHUB_OUTPUT\n' >&2
    fi
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        if [ "$mode" = "narrowed" ]; then
            command printf '### CI selection: NARROWED\n\n%s\n\nThe full matrix runs once per merge, as the merge-queue step. The Merge gate stays red until it does.\n' \
                "$reason" >>"$GITHUB_STEP_SUMMARY" 2>/dev/null || :
        elif [ "$mode" = "prepush" ]; then
            command printf '### CI selection: PREPUSH (test legs skipped)\n\n%s\n\nThe full matrix runs once per merge, as the merge-queue step. The Merge gate stays red until it does.\n' \
                "$reason" >>"$GITHUB_STEP_SUMMARY" 2>/dev/null || :
        else
            command printf '### CI selection: FULL\n\n%s\n' "$reason" >>"$GITHUB_STEP_SUMMARY" 2>/dev/null || :
        fi
    fi
}

full() {
    : >"$OUT"
    emit full "$1"
    exit 0
}

[ "$TIERING" = "on" ] || full "CI tiering is off (vars.CI_TIERING='$TIERING', not 'on')"
[ -z "$FULL_REASON" ] || full "$FULL_REASON"
[ "$EVENT" = "pull_request" ] || full "event '$EVENT' always runs the full matrix"
[ -n "$BASE" ] && [ -n "$HEAD" ] || full "range undecidable: base or head SHA is empty"

has_commit() {
    git -C "$ROOT" cat-file -e "$1^{commit}" 2>/dev/null
}
has_commit "$BASE" || full "range undecidable: base $BASE is not a commit in this checkout (shallow?)"
has_commit "$HEAD" || full "range undecidable: head $HEAD is not a commit in this checkout (shallow?)"
mb="$(git -C "$ROOT" merge-base "$BASE" "$HEAD" 2>/dev/null)" && [ -n "$mb" ] ||
    full "range undecidable: no merge-base for $BASE and $HEAD"

raw="$(git -C "$ROOT" diff --no-renames --name-only "$BASE...$HEAD" 2>/dev/null)" ||
    full "range undecidable: git diff $BASE...$HEAD failed"
sorted="$(command printf '%s\n' "$raw" | command awk 'NF' | LC_ALL=C command sort -u)" ||
    full "cannot build the changed-path list"
[ -n "$sorted" ] || full "empty change range $mb...$HEAD (nothing to map)"
command printf '%s\n' "$sorted" >"$OUT" || full "cannot write the changed-path list"
count="$(command printf '%s\n' "$sorted" | command awk 'END { print NR }')"

# The shard manifest is run-all.sh's column-0 `SHARDS="..."` assignment. Read
# it rather than restating it: a copy here would drift the first time a shard
# is added, and narrow_init would then call a path mapped by no stage.
runall="$ROOT/tests/run-all.sh"
narrowlib="$ROOT/tests/lib/narrow.sh"
[ -r "$runall" ] && [ -r "$narrowlib" ] || full "cannot read $runall or $narrowlib"
shards=""
while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
        SHARDS=\"*\")
            shards="${line#SHARDS=\"}"
            shards="${shards%\"}"
            ;;
    esac
done <"$runall"
[ -n "$shards" ] || full "no column-0 SHARDS=\"...\" assignment in $runall"

# shellcheck source=tests/lib/narrow.sh
. "$narrowlib"
log="$(command mktemp "${TMPDIR:-/tmp}/ci-select.XXXXXX")" || full "cannot create a temp file"
# narrow_init sets globals, so it must not run in a subshell; its stdout (the
# fallback line, if any) goes to a file and is read back.
# shellcheck disable=SC2086  # shards is a list
narrow_init "$OUT" "$ROOT" "$ROOT/tests" "$ROOT/tests/shards" $shards >"$log" 2>&1
why="$(command sed -n 's/^narrow: FULL SUITE — //p' "$log" | command tail -n 1)"
command rm -f "$log"

if [ -z "${NARROW_ACTIVE:-}" ]; then
    full "${why:-narrow_init declined to narrow} ($count changed path(s))"
fi
skipped="$(command printf '%s' "${_NARROW_SKIP:-}" | command awk 'NF' | command awk 'END { print NR }')"
verdict="$count changed path(s) in $mb...$HEAD; $skipped of ${_NARROW_TOTAL:-?} stage(s) narrowed out"

if [ -n "$REC_REMOTE" ] && [ -n "$REC_BRANCH" ]; then
    rec_rc=0
    rec="$(bash "$SELF_DIR/prepush-record.sh" covers --root "$ROOT" --remote "$REC_REMOTE" \
        --branch "$REC_BRANCH" --sha "$HEAD" --paths "$OUT" 2>&1)" || rec_rc=$?
    if [ "$rec_rc" -eq 0 ]; then
        : >"$OUT"
        emit prepush "$rec; $count changed path(s) already tested, narrowed legs skipped"
        exit 0
    fi
    verdict="$verdict; no pre-push pass to reuse: $(command printf '%s' "$rec" | command head -n 1)"
fi
emit narrowed "$verdict"

# The list itself, for the matrix legs: a multi-line `changed` output in
# GITHUB_OUTPUT's heredoc form. The delimiter is grown until no path equals it,
# so a crafted filename cannot close the block early and inject a `mode=` key.
# A fixed base rather than a random one: deterministic, so the collision is testable.
# Written ONLY on mode=narrowed. A leg that finds it empty runs full.
if [ -n "${GITHUB_OUTPUT:-}" ]; then
    command printf 'base=%s\n' "$mb" >>"$GITHUB_OUTPUT" ||
        command printf 'ci-select: WARNING: could not append the range base to GITHUB_OUTPUT\n' >&2
    delim="CI_SELECT_EOF"
    while command grep -qxF -- "$delim" "$OUT"; do
        delim="${delim}_"
    done
    {
        command printf 'changed<<%s\n' "$delim"
        command cat "$OUT"
        command printf '%s\n' "$delim"
    } >>"$GITHUB_OUTPUT" ||
        command printf 'ci-select: WARNING: could not append the change list to GITHUB_OUTPUT\n' >&2
fi
