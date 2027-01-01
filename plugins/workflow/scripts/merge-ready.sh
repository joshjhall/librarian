#!/usr/bin/env bash
# merge-ready — does ONE commit satisfy both halves of the merge invariant?
#
# Issue #1603. ship-issue used to wait for green CI before each review cycle, so
# "CI and the review judged the same commit" held by ordering. CI and the review
# now run concurrently, and nothing about the order implies it any more: CI can
# go red after a clean review, and the fix is then a commit no reviewer saw. The
# caller runs this once CI and the review have both reported, and again directly
# before the merge. It reads the evidence files, not the caller's memory of them.
#
# Usage:
#   merge-ready.sh check --head SHA --ci-out FILE --result FILE --verdict V
#                        [--base REF] [--rebased BASE]
#
#   --head     the commit about to be merged (full lowercase SHA-1 or SHA-256)
#   --ci-out   saved output of ci-wait.sh or ci-full-run.sh. Repeatable, and every
#              file must be a pass on --head. One must be ci-wait.sh's (exit 3
#              without it), because only it reports an unverified required check.
#              A tiered repo also needs ci-full-run.sh's (#1618): tiered means
#              CI-tiering settings (ci-tiering.sh) are in this checkout, in
#              --head, or on the base as last fetched (--base, else --rebased, else
#              origin/HEAD, origin/main and origin/master). A --head or named base
#              git cannot read, or a settings file it cannot use, is exit 3 unless
#              tiering was found elsewhere. The background
#              task's own output file works: only line-anchored `result=` and
#              `head=` are read, so stderr mixed into it is harmless.
#   --result   the review cycle's result JSON, {dir}/attempt<n>.json. The commit
#              it reviewed is read from the sibling {dir}/attempt<n>.head, written
#              when that cycle's diff was captured.
#   --verdict  the `verdict=` review-convergence.sh printed for that cycle. A
#              clean cycle with verdict=continue has not ended the review.
#   --base     the PR's base ref, e.g. origin/main. Read for tiering and for the
#              repo's human-merge paths (merge-policy.sh): without it, a PR into a
#              non-default branch is judged by the default one. A remote-tracking ref,
#              as merge-policy.sh requires; so is --rebased's when --base is omitted.
#   --rebased  only after merge-queue.sh rebased the branch: accept a review of
#              the pre-rebase head IF the branch's own diff against BASE (e.g.
#              origin/main) is byte-identical at both heads. The diff carries full
#              blob ids, so a base advance that touched any file this branch
#              changes makes them differ, and the change needs a new review.
#
# Stdout: key=value lines, read bare (worktree-safe-recipes.md Pattern 1):
#   ready    true | false
#   reasons  comma-separated, every failed condition; empty when ready:
#              ci-not-green | ci-other-head | ci-required-unverified (ci-wait.sh
#              passed without seeing a declared required check)
#              | ci-full-run-missing (tiered repo, and no --ci-out is
#              ci-full-run.sh's: CI may have passed only a narrowed run)
#              | review-not-clean | review-partial
#              | review-not-converged | review-other-head
#              | human-merge-path (the PR touches a path that the base's librarian.toml
#              reserves for a human, #1387; stderr names it. No later check clears
#              it: leave the PR open for a human)
#   head, review_head
#   ci_head  the head CI judged; with several --ci-out, the first that is not --head
#   review   exact | rebased | none — how the review covers --head
#   tiering  none | <ref> | checkout — where CI-tiering settings were found,
#            the base before --head before the checkout. Take their values
#            from the base only
#
# Exit codes:
#   0  ready     -> merge with --match-head-commit <head>
#   1  not ready -> act on reasons= (ci-review-protocol.md step g)
#   2  usage error
#   3  evidence missing or unreadable, the human-merge policy included. Fail loud,
#      NEVER read as ready.
#
# Runtime: bash-3.2 clean, needs jq and git, run from inside the repo's checkout.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
USAGE="Usage: merge-ready.sh check --head SHA --ci-out FILE... --result FILE --verdict V [--base REF] [--rebased BASE]"

die_usage() {
    command printf 'merge-ready: %s\n%s\n' "$1" "$USAGE" >&2
    exit 2
}
die_evidence() {
    command printf 'merge-ready: %s\n' "$1" >&2
    exit 3
}
is_sha() {
    case "$1" in
        '' | *[!0-9a-f]*) return 1 ;;
    esac
    [ "${#1}" -eq 40 ] || [ "${#1}" -eq 64 ]
}

# field <key> <file> — the value of the one `key=` line. Zero or several is
# unreadable evidence: two concatenated waits would leave the verdict ambiguous.
field() {
    local line value="" n=0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "$1="*)
                value="${line#*=}"
                n=$((n + 1))
                ;;
        esac
    done <"$2"
    [ "$n" -eq 1 ] || die_evidence "'$2' has $n '$1=' lines, need exactly 1 — not one finished ci-wait.sh / ci-full-run.sh output"
    command printf '%s' "$value"
}

# full_ref <ref> — origin/x as refs/remotes/origin/x. Git tries tags and local
# branches before remote-tracking refs, so either one named origin/main would
# otherwise be read as the base.
full_ref() {
    case "$1" in
        origin/*) command printf 'refs/remotes/%s\n' "$1" ;;
        *) command printf '%s\n' "$1" ;;
    esac
}

# own_diff <head> — a hash of the branch's own change relative to $rebased.
# --raw as well as -p: a pure rename or mode change has no blob ids in the patch,
# so a base edit to that file would otherwise go unseen.
# --ignore-submodules=none: a repo that configures `ignore = all` would otherwise
# hide a submodule bump, and an unreviewed one would compare equal. --no-relative:
# diff.relative would drop every path outside the current directory.
own_diff() {
    command git diff --raw --no-abbrev -p --full-index --binary --no-color --no-ext-diff --no-textconv \
        --ignore-submodules=none --no-relative \
        "$(full_ref "$rebased")...$1" | command git hash-object --stdin
}

case "${1:-}" in
    check) shift ;;
    -h | --help)
        command printf '%s\n' "$USAGE"
        exit 0
        ;;
    *) die_usage "expected the 'check' subcommand, got '${1:-}'" ;;
esac

head=""
ci_outs=()
result=""
verdict=""
base=""
rebased=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --head | --ci-out | --result | --verdict | --base | --rebased)
            # An empty value is a failed substitution, never an omitted flag.
            [ "$#" -ge 2 ] && [ -n "$2" ] || die_usage "$1 needs a value"
            case "$1" in
                --head) head="$2" ;;
                --ci-out) ci_outs+=("$2") ;;
                --result) result="$2" ;;
                --verdict) verdict="$2" ;;
                --base) base="$2" ;;
                --rebased) rebased="$2" ;;
            esac
            shift 2
            ;;
        *) die_usage "unknown argument '$1'" ;;
    esac
done
is_sha "$head" || die_usage "--head must be a full lowercase hex SHA, got '$head'"
[ "${#ci_outs[@]}" -gt 0 ] || die_usage "--ci-out is required"
case "$result" in
    *.json) ;;
    *) die_usage "--result must be the cycle's attempt<n>.json, got '$result'" ;;
esac
case "$verdict" in
    stop | continue) ;;
    *) die_usage "--verdict must be stop or continue, got '$verdict'" ;;
esac
case "$base" in
    -*) die_usage "--base must be a base ref, got '$base'" ;;
esac
case "$rebased" in
    -*) die_usage "--rebased must be a base ref, got '$rebased'" ;;
esac

head_file="${result%.json}.head"
[ -f "$result" ] && [ -r "$result" ] ||
    die_evidence "cannot read evidence file '$result' — save it with review-result.sh, and if that fails rerun the cycle"
for f in "${ci_outs[@]}" "$head_file"; do
    [ -f "$f" ] && [ -r "$f" ] || die_evidence "cannot read evidence file '$f'"
done
# The head is recorded before the cycle runs, so a newer one belongs to a re-run
# that never wrote its result: this JSON judged some earlier commit.
[ ! "$head_file" -nt "$result" ] || die_evidence "'$head_file' is newer than '$result' — that cycle has no result yet"
command -v jq >/dev/null 2>&1 || die_evidence "jq is required to read the review result"

# Detected, not a flag: the caller that forgets the full run would forget a flag
# too (#1618). A root git cannot name is unknown tiering, never "untiered".
root="$(command git rev-parse --show-toplevel)" && [ -n "$root" ] ||
    die_evidence "not inside a git checkout — cannot tell whether this repo tiers its CI"
# Any one source that has the settings is enough: a checkout cut before tiering was
# switched on, or a head that deletes them, must not read as untiered.
# origin/HEAD is often unset, hence the names beside it. ci-tiering.sh tells a tree
# without settings (no output) from a ref it cannot read (exit 3) and from a file it
# cannot use (exit 4). The last is never a guess gone wrong, so it always counts.
# Bases first: the head, and a golem's checkout of it, are the PR author's. They
# can only make the repo tiered. The VALUES are taken from the base alone.
tiering=none
bases=(origin/HEAD origin/main origin/master)
named_base="${base:-$rebased}"
[ -z "$named_base" ] || bases=("$named_base")
unread=""
unusable=""
tiering_of() { "${BASH:-bash}" "$SCRIPT_DIR/ci-tiering.sh" "$@" --quiet; }
for ref in "${bases[@]}" "$head"; do
    rc=0
    entry="$(tiering_of --ref "$ref" 2>/dev/null)" || rc=$?
    if [ "$rc" -eq 0 ]; then
        [ -z "$entry" ] || [ "$tiering" != none ] || tiering="$ref"
    elif [ "$rc" -ne 3 ]; then
        unusable="${unusable:-$ref}"
    elif [ "$ref" = "$head" ] || [ -n "$named_base" ]; then
        unread="${unread:+$unread, }$ref"
    fi
done
if [ "$tiering" = none ]; then
    entry="$(tiering_of --checkout "$root")" ||
        die_evidence "cannot use this checkout's CI-tiering settings, so cannot tell whether the repo tiers its CI"
    [ -z "$entry" ] || tiering=checkout
fi
if [ "$tiering" = none ] && [ -n "$unusable" ]; then
    # Again, to show what is wrong with it.
    tiering_of --ref "$unusable" >/dev/null || true
    die_evidence "cannot use the CI-tiering settings at $unusable, so cannot tell whether the repo tiers its CI"
fi
if [ "$tiering" = none ]; then
    # A commit the caller named must be readable. The default bases are guesses: one of
    # them is enough, and the human-merge check below stops when there is none.
    [ -z "$unread" ] || die_evidence "cannot read $unread in this clone, so cannot tell whether the repo tiers its CI — git fetch it and re-run"
fi

# Asked of the bases only: the head and the checkout are the PR author's. A default
# base that is not in this clone is skipped, unless they all are. Any other failure to
# tell stops.
human_merge=false
policy_read=false
for ref in "${bases[@]}"; do
    rc=0
    policy="$("${BASH:-bash}" "$SCRIPT_DIR/merge-policy.sh" check --head "$head" --base "$ref" 2>&1)" || rc=$?
    case "$rc:$policy" in
        0:*human_merge=false*) policy_read=true ;;
        1:*human_merge=true*)
            human_merge=true
            policy_read=true
            command printf 'merge-ready: a human must merge this, says librarian.toml at %s:\n%s\n' "$ref" "$policy" >&2
            break
            ;;
        3:*)
            # Only a default base whose ref does not resolve is skipped, not one whose
            # commit git could not read this time.
            if [ -n "$named_base" ] || command git rev-parse --verify --quiet "refs/remotes/$ref" >/dev/null; then
                die_evidence "$policy"
            fi
            ;;
        *) die_evidence "merge-policy.sh failed at $ref (exit $rc): $policy" ;;
    esac
done
[ "$policy_read" = true ] ||
    die_evidence "none of ${bases[*]} is in this clone, so cannot tell whether a human must merge this — git fetch, and name the PR's base with --base"

ci_result=pass
ci_head="$head"
ci_unverified=false
ci_waited=false
ci_full=false
for f in "${ci_outs[@]}"; do
    r="$(field result "$f")"
    h="$(field head "$f")"
    [ "$r" = pass ] || ci_result="$r"
    [ "$h" = "$head" ] || [ "$ci_head" != "$head" ] || ci_head="$h"
    # Only ci-wait.sh prints this line, and only its PAT fallback prints 0.
    if command grep -q '^required_verified=0$' "$f"; then ci_unverified=true; fi
    # Both waiters (GitHub, GitLab) print verdict=; ci-full-run.sh does not.
    if command grep -q '^verdict=' "$f"; then ci_waited=true; fi
    # ...and only ci-full-run.sh prints run_id=.
    if command grep -q '^run_id=' "$f"; then ci_full=true; fi
done
[ "$ci_waited" = true ] || die_evidence "no --ci-out is ci-wait.sh output — a full run cannot show an unverified required check"
review_head="$(command cat "$head_file")"
is_sha "$review_head" || die_evidence "'$head_file' does not hold one full SHA"

# Both must be real booleans: an absent `clean` or `budget_exhausted` is a file
# the harness did not write, not a cycle that came back unclean.
flags="$(command jq -r '
    if (type == "object") and (.clean | type) == "boolean"
        and (.budget_exhausted | type) == "boolean"
        and (.blocking | type) == "array"
    then "\(.clean and (.blocking | length) == 0) \(.budget_exhausted)"
    else "malformed" end' "$result" 2>/dev/null)" || flags="malformed"
case "$flags" in
    "true "* | "false "*) ;;
    *) die_evidence "'$result' is not a review cycle result (needs boolean clean and budget_exhausted, and a blocking array)" ;;
esac

reasons=""
add() { reasons="${reasons:+$reasons,}$1"; }

[ "$ci_result" = pass ] || add ci-not-green
[ "$ci_head" = "$head" ] || add ci-other-head
[ "$ci_unverified" = false ] || add ci-required-unverified
[ "$tiering" = none ] || [ "$ci_full" = true ] || add ci-full-run-missing
[ "${flags% *}" = true ] || add review-not-clean
[ "${flags#* }" = false ] || add review-partial
[ "$verdict" = stop ] || add review-not-converged

review=none
if [ "$review_head" = "$head" ]; then
    review=exact
elif [ -n "$rebased" ]; then
    before="$(own_diff "$review_head")" || die_evidence "git could not diff $rebased...$review_head"
    after="$(own_diff "$head")" || die_evidence "git could not diff $rebased...$head"
    # An empty diff means BASE already contains the head (a wrong --rebased), and
    # two empty diffs would match whatever was committed in between.
    [ "$after" != "$(command git hash-object --stdin </dev/null)" ] ||
        die_evidence "$rebased...$head is empty — --rebased must be the PR's base branch"
    [ "$before" != "$after" ] || review=rebased
fi
[ "$review" != none ] || add review-other-head
[ "$human_merge" = false ] || add human-merge-path

ready=true
[ -z "$reasons" ] || ready=false
command printf 'ready=%s\nreasons=%s\nhead=%s\nci_head=%s\nreview_head=%s\nreview=%s\ntiering=%s\n' \
    "$ready" "$reasons" "$head" "$ci_head" "$review_head" "$review" "$tiering"
[ "$ready" = true ]
