#!/usr/bin/env bash
# closing-keywords — may this merge close an issue? (#1911)
#
# A forge closes the issue that `Closes #12` names once those words reach the default
# branch, in a commit or in the merged PR, even where the text only talks about them. The
# repo key merge.closing_keywords of librarian.toml says whether that may happen. It is
# read from the base branch as last fetched, never from the checkout, so a PR cannot
# loosen its own policy.
#
# Usage:
#   closing-keywords.sh policy --base REF
#   closing-keywords.sh check --base REF --head SHA [--pr N] [--platform github|gitlab]
#   closing-keywords.sh policy --toml FILE
#   closing-keywords.sh match --texts FILE
#
#   --base      origin/BRANCH, or refs/remotes/REMOTE/BRANCH; anything else is refused
#   --head      the full id of the commit about to be pushed or merged
#   --pr        the open PR or MR. Leave it out before there is one: only commits are read
#   --platform  the forge; default: detected from the remote. Without it, a host not known
#               to be GitHub is checked for the keywords of GitLab too
#
# The last two forms are for a caller without a clone (gitlab-merge-policy.sh, #1931). It
# fetches the base's librarian.toml and the texts itself. `match` uses GitLab's words.
#
#   --toml   the base's librarian.toml, as a file
#   --texts  what to look at: for each text its source, a newline, the text and a NUL
#
# Stdout: key=value lines, read bare (worktree-safe-recipes.md Pattern 1).
#   policy:
#     policy   allow | forbid | unset
#     trailer  the word to put before the issue in a commit and a PR body: Closes | Refs
#   check:
#     policy   as above
#     closing  unchecked (the policy allows them, so nothing was read) | none | found
#     hit      one line for each source with a keyword: `commit SHA: TEXT`, `pr-title: TEXT`,
#              `pr-body: TEXT`, or `forge: #N`, an issue the forge says the merge closes
#   match:
#     closing  none | found
#     hit      one line for each text with a keyword: `SOURCE: TEXT`
#
# Under `forbid` every commit in base..head is checked, whatever the merge method: a
# squash commit or a merge queue may be composed from any of them.
#
# Exit codes:
#   0  answered; check: nothing would close an issue, or the policy allows it
#      match: no text has a keyword
#   1  check: the policy forbids what was found; match: a text has a keyword
#   2  usage error
#   3  the base, the commits, the PR or the texts cannot be read
#   4  an unusable librarian.toml
#
# bash-3.2 clean, BSD-clean.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./librarian-config-ref.sh
. "$SCRIPT_DIR/librarian-config-ref.sh"
# shellcheck source=./forge-platform.sh
. "$SCRIPT_DIR/forge-platform.sh"
USAGE="Usage: closing-keywords.sh policy --base REF
       closing-keywords.sh check --base REF --head SHA [--pr N] [--platform github|gitlab]
       closing-keywords.sh policy --toml FILE
       closing-keywords.sh match --texts FILE"

die() { # die CODE MESSAGE
    command printf 'closing-keywords: %s\n' "$2" >&2
    [ "$1" -ne 2 ] || command printf '%s\n' "$USAGE" >&2
    exit "$1"
}

sub="${1:-}"
case "$sub" in
    policy | check | match) shift ;;
    -h | --help)
        command printf '%s\n' "$USAGE"
        exit 0
        ;;
    *) die 2 "expected 'policy', 'check' or 'match', got '$sub'" ;;
esac
base=""
head=""
pr=""
platform=""
toml=""
texts=""
while [ "$#" -gt 0 ]; do
    case "$sub:$1" in
        policy:--base | check:--base | check:--head | check:--pr | check:--platform | policy:--toml | match:--texts)
            [ "$#" -ge 2 ] && [ -n "$2" ] || die 2 "$1 needs a value"
            case "$1" in
                --base) base="$2" ;;
                --head) head="$2" ;;
                --pr) pr="$2" ;;
                --platform) platform="$2" ;;
                --toml) toml="$2" ;;
                --texts) texts="$2" ;;
            esac
            shift 2
            ;;
        *) die 2 "unknown argument '$1'" ;;
    esac
done
case "$sub:$base" in
    match:) [ -n "$texts" ] || die 2 "match needs --texts" ;;
    *:origin/?*) full="refs/remotes/$base" ;;
    *:refs/remotes/?*/?*) full="$base" ;;
    policy:) [ -n "$toml" ] || die 2 "policy needs --base or --toml" ;;
    *) die 2 "--base must be a remote-tracking ref, such as origin/main, got '$base'" ;;
esac
[ -z "$base" ] || [ -z "$toml" ] || die 2 "--base and --toml exclude each other"
if [ "$sub" = check ]; then
    case "$head" in '' | *[!0-9a-f]*) die 2 "--head must be a full commit id, got '$head'" ;; esac
    [ "${#head}" -eq 40 ] || [ "${#head}" -eq 64 ] || die 2 "--head must be a full commit id, got '$head'"
fi
case "$pr" in *[!0-9]*) die 2 "--pr must be a number, got '$pr'" ;; esac
case "$platform" in
    '' | github | gitlab) ;;
    *) die 2 "--platform must be github or gitlab, got '$platform'" ;;
esac

if [ "$sub" != match ]; then
    rc=0
    if [ -n "$toml" ]; then
        [ -f "$toml" ] && [ -r "$toml" ] || die 4 "cannot read '$toml'"
        CR_ROWS="$("${BASH:-bash}" "$SCRIPT_DIR/librarian-config.sh" list --repo-file "$toml")" ||
            die 4 "the base's $CR_TOML is unusable, so cannot tell whether a merge may close issues"
    else
        cr_read "$base" || rc=$?
        [ "$rc" -eq 0 ] || die "$rc" "$CR_WHY, so cannot tell whether a merge may close issues"
    fi
    policy="unset"
    ! cr_repo_value merge.closing_keywords "$CR_ROWS" || policy="$CR_VALUE"
    case "$policy" in
        allow | unset) trailer=Closes ;;
        forbid) trailer=Refs ;;
        *) die 4 "$CR_TOML at ${base:-the base}: merge.closing_keywords is '$policy'" ;;
    esac
    command printf 'policy=%s\n' "$policy"
    if [ "$sub" = policy ]; then
        command printf 'trailer=%s\n' "$trailer"
        exit 0
    fi
    if [ "$policy" != forbid ]; then
        command printf 'closing=unchecked\n'
        exit 0
    fi
fi

# The words of each forge's documentation. GitLab has more of them, and allows "issue"
# between the word and the reference. A host that is not known to be GitHub may be a
# self-hosted GitLab, so its commits are checked for GitLab's words, which include GitHub's.
wide=0
if [ "$sub" = match ]; then
    platform=gitlab
elif [ -z "$platform" ]; then
    host="$(fp_remote_host "$(fp_remote_url)")"
    case "$(fp_platform_of_host "$host")" in glab) platform=gitlab ;; *) platform=github ;; esac
    case "$host" in github.com | ssh.github.com | ghe.* | *.ghe.com) ;; *) wide=1 ;; esac
fi
words='close[sd]?|fix(es|ed)?|resolve[sd]?'
filler=''
if [ "$platform" = gitlab ] || [ "$wide" -eq 1 ]; then
    words='close[sd]?|closing|fix(e[sd]|ing)?|resolve[sd]?|resolving|implement(s|ed|ing)?'
    filler='(issues?[[:space:]]+)?'
fi
# #12, owner/repo#12, GH-12, or the URL of an issue.
issue='([[:alnum:]_./-]*#|GH-|https?://[[:alnum:]_.~/:-]+/(issues|work_items)/)[0-9]+'
# `_` is a boundary too: `_Closes #12_` is that text in italics.
CLOSING="(^|[^[:alnum:]])(($words)([[:space:]]*:[[:space:]]*|[[:space:]]+)$filler$issue)(\$|[^[:alnum:]])"

hits=""
# scan SOURCE TEXT — add a hit when TEXT holds a closing keyword. bash's own matcher, so
# there is no child whose failure could read as "no match". LC_ALL=C: in a UTF-8 locale a
# byte that is not UTF-8 makes the match fail when it touches the keyword.
scan() {
    local LC_ALL=C found
    shopt -s nocasematch
    if [[ "$2" =~ $CLOSING ]]; then
        found="${BASH_REMATCH[2]}"
        hits="${hits}hit=$1: ${found//[[:space:]]/ }"$'\n'
    fi
    shopt -u nocasematch
}

if [ "$sub" = match ]; then
    [ -f "$texts" ] && [ -r "$texts" ] || die 3 "cannot read '$texts'"
    n=0
    record=""
    while IFS= read -r -d '' record; do
        n=$((n + 1))
        case "$record" in ?*$'\n'*) ;; *) die 3 "'$texts' has a text without a source" ;; esac
        scan "${record%%$'\n'*}" "${record#*$'\n'}"
    done <"$texts" || die 3 "cannot read '$texts'"
    # What `read` leaves behind when the last text has no NUL: a list that was cut short.
    [ -z "$record" ] || die 3 "'$texts' does not end with a NUL"
    [ "$n" -gt 0 ] || die 3 "'$texts' has no text, so there is nothing to check"
    if [ -n "$hits" ]; then
        command printf 'closing=found\n%s' "$hits"
        exit 1
    fi
    command printf 'closing=none\n'
    exit 0
fi

work="$(command mktemp -d)" || die 3 "cannot make a temporary directory"
trap 'command rm -rf "$work"' EXIT
cr_git log -z --no-show-signature --no-color --no-notes --format='tformat:%H%n%B' "$full..$head" -- \
    >"$work/log" 2>"$work/err" ||
    die 3 "git cannot list the commits of $head that $base lacks: $(command head -n 1 "$work/err")"
# A shallow clone lacks the parents of the commits in this file, and git log ends there
# without an error.
shallow="$(cr_git rev-parse --git-path shallow)" || die 3 "cannot tell whether this clone is shallow"
[ ! -e "$shallow" ] || shallow="$(command cat "$shallow")" || die 3 "cannot read $shallow"
n=0
while IFS= read -r -d '' message; do
    n=$((n + 1))
    sha="${message%%$'\n'*}"
    case $'\n'"$shallow"$'\n' in
        *$'\n'"$sha"$'\n'*) die 3 "this clone is shallow and may lack commits of $head: run git fetch --unshallow" ;;
    esac
    scan "commit ${sha:0:12}" "${message#*$'\n'}"
done <"$work/log"
[ "$n" -gt 0 ] || die 3 "$base lacks no commit of $head, so there is nothing to check"

# ask CLI ARGS… — sets BODY to what CLI prints.
ask() {
    BODY="$(bounded_run "$CR_TIMEOUT_SECS" "$@" 2>/dev/null)" ||
        die 3 "$1 cannot read #$pr, so cannot tell whether merging it closes an issue"
}
# pick FILTER — sets VALUE to what jq's FILTER makes of BODY, after a leading "=". FILTER
# must raise an error for an answer of another shape: a proxy's page is not "no keyword".
pick() {
    VALUE="$(command printf '%s' "$BODY" | command jq -rs "$1" 2>/dev/null)" && [ -n "$VALUE" ] ||
        die 3 "the forge's answer about #$pr is not usable, so cannot tell whether merging it closes an issue"
    VALUE="${VALUE#=}"
}
if [ -n "$pr" ]; then
    command -v jq >/dev/null 2>&1 || die 3 "jq is required to read #$pr"
    if [ "$platform" = github ]; then
        ask gh pr view "$pr" --json title,body,closingIssuesReferences
        body_key=body
        links='.[0].closingIssuesReferences | if type == "array" and all(.[]; .number | type == "number") then "=" + (map("#\(.number)") | join(" ")) else error("shape") end'
    else
        ask glab api "projects/:id/merge_requests/$pr"
        body_key=description
        links='.[0] | if type == "array" and all(.[]; (.iid // .id) != null) then "=" + (map("#\(.iid // .id)") | join(" ")) else error("shape") end'
    fi
    pick '.[0].title | if type == "string" then "=" + . else error("shape") end'
    scan pr-title "$VALUE"
    pick '.[0] | if has("'"$body_key"'") then .'"$body_key"' // "" else error("shape") end | if type == "string" then "=" + . else error("shape") end'
    scan pr-body "$VALUE"
    # The forge's own list also has issues that were linked by hand.
    [ "$platform" = github ] || ask glab api "projects/:id/merge_requests/$pr/closes_issues"
    pick "$links"
    for link in $VALUE; do hits="${hits}hit=forge: $link"$'\n'; done
fi

if [ -n "$hits" ]; then
    command printf 'closing=found\n%s' "$hits"
    command printf 'closing-keywords: %s at %s forbids closing keywords, and this merge would close an issue. Write "Refs #N", and never a closing keyword before an issue number\n' "$CR_TOML" "$base" >&2
    exit 1
fi
command printf 'closing=none\n'
