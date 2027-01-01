#!/usr/bin/env bash
# base-ref — name the branch this work is compared with and lands on (#1928).
#
# The shipping recipes write it as {base}. This script is where the name comes from, so
# no recipe has to assume `main`. The rules for a caller are in
# skills/ship-issue/base-branch.md.
#
# Usage:
#   base-ref.sh            no PR yet: branch.base_ref in librarian.toml, or GOLEM_BASE_REF
#                          (the environment wins), or origin's default branch when neither
#                          is set, as origin says now: a clone's origin/HEAD can be old
#   base-ref.sh --pr N     an open PR or MR: the branch it targets, as the forge says
#
# Stdout, all three lines or none:
#   base=develop
#   base_ref=origin/develop
#   source=pr | config | default
#
# branch.base_ref comes from the checkout, so the work under review can change it. It counts
# only when it leads to the same base as the setting on origin's default branch does: a
# branch must not choose what it is reviewed against. GOLEM_BASE_REF is the operator's, and
# is not compared with anything.
#
# It never falls back to main when it cannot tell: a review against the wrong branch looks
# like a review. Nothing is printed on stdout then, and stderr says why, after what gh,
# glab or git said themselves.
#
# The name goes into a shell command between single quotes, so a name holding a single
# quote is refused. So is one starting with - or +, which git fetch would not read as a
# plain branch name.
#
# Exit codes:
#   0  the base is known
#   2  usage error
#   3  the forge did not say which branch the PR targets, or origin which is its default
#   4  the librarian.toml configuration is unusable, here or on origin's default branch
#   5  the base is not a branch of origin, or its name is not safe to put in a command,
#      or nothing is set and origin has both a main and another default branch, or the
#      checkout's branch.base_ref leads to another base than the one on the default branch
#
# Runtime: bash-3.2 clean. --pr needs gh, or glab and jq. Run from inside the checkout.
set -uo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(command dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./bounded-run.sh
. "$SCRIPT_DIR/bounded-run.sh"
# shellcheck source=./forge-platform.sh
. "$SCRIPT_DIR/forge-platform.sh"
# shellcheck source=./librarian-config-ref.sh
. "$SCRIPT_DIR/librarian-config-ref.sh"
USAGE="Usage: base-ref.sh [--pr N]"
REMOTE_TIMEOUT_SECS=60

die() { # CODE MESSAGE
    command printf 'base-ref: %s\n' "$2" >&2
    exit "$1"
}
die_usage() { die 2 "$1"$'\n'"$USAGE"; }

pr=""
case "$#:${1:-}" in
    0:) ;;
    1:-h | 1:--help)
        command printf '%s\n' "$USAGE"
        exit 0
        ;;
    2:--pr)
        pr="$2"
        case "$pr" in '' | 0* | *[!0-9]*) die_usage "--pr needs a PR number, got '$pr'" ;; esac
        ;;
    *) die_usage "expected no argument, or --pr N" ;;
esac

if [ -n "$pr" ]; then
    source="pr"
    where="the target branch of #$pr"
    if [ "$(fp_detect)" = gh ]; then
        base="$(bounded_run "$REMOTE_TIMEOUT_SECS" gh pr view "$pr" --json baseRefName --jq .baseRefName)" ||
            die 3 "gh cannot read which branch PR #$pr targets"
    else
        command -v jq >/dev/null 2>&1 || die 3 "jq is required to read which branch MR !$pr targets"
        answer="$(bounded_run "$REMOTE_TIMEOUT_SECS" glab api "projects/:id/merge_requests/$pr")" ||
            die 3 "glab cannot read which branch MR !$pr targets"
        base="$(command printf '%s' "$answer" | command jq -r '.target_branch | strings' 2>/dev/null)" || base=""
    fi
    [ -n "$base" ] || die 3 "the forge's answer about #$pr names no target branch"
else
    # Asked before the files are loaded: then the variable no longer says who set it.
    rows="$("${BASH:-bash}" "$SCRIPT_DIR/librarian-config.sh" list)" || exit 4
    # shellcheck source=./librarian-config-env.sh
    . "$SCRIPT_DIR/librarian-config-env.sh" || exit 4
    source=config
    where="branch.base_ref (GOLEM_BASE_REF)"
    if cr_repo_value branch.base_ref "$rows" || [ -z "${GOLEM_BASE_REF:-}" ]; then
        here="$CR_VALUE"
        unset GOLEM_BASE_REF # or the loader would read it in place of origin's file
        answer="$(bounded_run "$REMOTE_TIMEOUT_SECS" env GIT_TERMINAL_PROMPT=0 git ls-remote --symref origin HEAD refs/heads/main)" ||
            die 3 "cannot ask origin for its default branch. An operator can set GOLEM_BASE_REF to origin/BRANCH to do without"
        # "ref: refs/heads/BRANCH<TAB>HEAD", and no such line when HEAD is detached. The
        # commit is on a line of its own.
        default="$(command printf '%s\n' "$answer" | command awk -F'\t' '$2 == "HEAD" && sub(/^ref: refs\/heads\//, "", $1) { print $1 }')"
        commit="$(command printf '%s\n' "$answer" | command awk -F'\t' '$2 == "HEAD" && $1 !~ /^ref:/ { print $1 }')"
        [ -n "$default" ] && [ -n "$commit" ] ||
            die 3 "origin names no default branch. An operator can set GOLEM_BASE_REF to origin/BRANCH to do without"
        # The setting as origin has it now: this clone's copy of the branch can be old.
        # cr_git: in a partial clone this probe itself fetches the commit from origin.
        cr_git cat-file -e "$commit^{commit}" 2>/dev/null ||
            bounded_run "$REMOTE_TIMEOUT_SECS" env GIT_TERMINAL_PROMPT=0 git fetch -q origin "refs/heads/$default" ||
            die 3 "cannot fetch origin's default branch '$default' to read its librarian.toml"
        rc=0
        cr_read "$commit" || rc=$?
        [ "$rc" -eq 0 ] || die "$rc" "${CR_WHY//$commit/origin/$default}, so cannot tell which base the repo sets"
        there=""
        ! cr_repo_value branch.base_ref "$CR_ROWS" || there="$CR_VALUE"
        here_base="${here:-origin/$default}"
        there_base="${there:-origin/$default}"
        [ "${here_base#refs/remotes/}" = "${there_base#refs/remotes/}" ] ||
            die 5 "branch.base_ref is '${here:-not set}' in this checkout but '${there:-not set}' on origin's default branch '$default', and work cannot choose its own base. Change it on '$default' first, or an operator can set GOLEM_BASE_REF for this run"
        GOLEM_BASE_REF="$here_base"
        if [ -z "$here" ]; then
            source=default
            where="origin's default branch"
            # worktree-new.sh forks from origin/main when nothing is set (config.sh), so a PR
            # against another branch would also carry what only main has. Origin's answer says
            # whether it has one: the local origin/main can be left over, or never fetched.
            has_main="$(command printf '%s\n' "$answer" | command awk -F'\t' '$2 == "refs/heads/main" { print "yes" }')"
            if [ "$default" != main ] && [ -n "$has_main" ]; then
                die 5 "origin's default branch is '$default' but it also has a main, which new worktrees fork from: on '$default', set branch.base_ref to the one that work lands on, as origin/BRANCH"
            fi
        fi
    fi
    case "$GOLEM_BASE_REF" in
        origin/?*) base="${GOLEM_BASE_REF#origin/}" ;;
        refs/remotes/origin/?*) base="${GOLEM_BASE_REF#refs/remotes/origin/}" ;;
        *) die 5 "$where is '$GOLEM_BASE_REF', which is not a branch of origin. Work can be compared with it but not delivered to it: set it to origin/BRANCH" ;;
    esac
fi

case "$base" in
    HEAD) die 5 "$where is HEAD, which is not a branch name: name the branch" ;;
    *\'*) die 5 "$where holds a single quote, so it cannot be put in a command safely: $base" ;;
    -* | +*) die 5 "$where starts with a character git reads as an option or a refspec: $base" ;;
esac
command git check-ref-format "refs/heads/$base" 2>/dev/null ||
    die 5 "$where is not a valid branch name: $base"

command printf 'base=%s\nbase_ref=origin/%s\nsource=%s\n' "$base" "$base" "$source"
