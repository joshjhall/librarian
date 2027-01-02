#!/usr/bin/env bash
# delivery-policy — how may work reach this branch, and how is a PR merged? (#1386)
#
# Two repo keys of librarian.toml decide: commit.default_branch (direct | pr-only |
# either) and merge.method (squash | merge | rebase). Both are read from the base branch
# as last fetched, never from the checkout, so a PR cannot loosen its own policy.
#
# Usage:
#   delivery-policy.sh routes --base REF
#   delivery-policy.sh merge-method --base REF [--pr N] [--platform github|gitlab]
#
#   --base      origin/BRANCH, or refs/remotes/REMOTE/BRANCH; anything else is refused
#   --pr        the PR or MR about to be merged. GitLab only: squashing is also a setting
#               of each MR, and `merge` or `rebase` is refused for an MR that has it on
#   --platform  the forge; default: detected from the remote
#
# Stdout: key=value lines, read bare (worktree-safe-recipes.md Pattern 1).
#   routes:
#     policy      direct | pr-only | either | unset
#     routes      the delivery routes to offer, comma-separated: pr, direct, commit-only.
#                 commit-only is always there: it delivers nothing, and ^agent branches need it
#     auto_route  the one an L3-L4 run takes: pr | direct
#   merge-method:
#     method      squash | merge | rebase | project (GitLab, key unset: the MR's own setting)
#     flag        the option for `gh pr merge` or `glab mr merge`; may be empty
#     source      config | default
#
# With merge.method set, the method is checked against what the forge allows. GitHub: the
# repo's merge buttons, and the branch's pull_request, merge_queue and
# required_linear_history rules. Those rules leave out a queue that classic branch
# protection sets up (#1943), so without a merge_queue rule GraphQL is asked for one; a
# queue whose method the token may not read is exit 3. GitLab: the project's merge method
# and squash option. Unset, the forge is not asked.
#
# Exit codes:
#   0  answered
#   1  merge-method: the forge does not allow the configured method; stderr names both
#   2  usage error
#   3  --base cannot be read in this clone, or the forge gave no usable answer
#   4  an unusable librarian.toml
# NEVER read 3 or 4 as "no policy".
#
# Runtime: bash-3.2 clean; jq, and gh or glab, only when merge.method is set.
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(command dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./librarian-config-ref.sh
. "$SCRIPT_DIR/librarian-config-ref.sh"
# shellcheck source=./forge-platform.sh
. "$SCRIPT_DIR/forge-platform.sh"
USAGE="Usage: delivery-policy.sh routes --base REF
       delivery-policy.sh merge-method --base REF [--pr N] [--platform github|gitlab]"

die() { # die CODE MESSAGE
    command printf 'delivery-policy: %s\n' "$2" >&2
    [ "$1" -ne 2 ] || command printf '%s\n' "$USAGE" >&2
    exit "$1"
}

sub="${1:-}"
case "$sub" in
    routes | merge-method) shift ;;
    -h | --help)
        command printf '%s\n' "$USAGE"
        exit 0
        ;;
    *) die 2 "expected 'routes' or 'merge-method', got '$sub'" ;;
esac
base=""
pr=""
platform=""
while [ "$#" -gt 0 ]; do
    case "$sub:$1" in
        *:--base | merge-method:--pr | merge-method:--platform)
            [ "$#" -ge 2 ] && [ -n "$2" ] || die 2 "$1 needs a value"
            case "$1" in
                --base) base="$2" ;;
                --pr) pr="$2" ;;
                --platform) platform="$2" ;;
            esac
            shift 2
            ;;
        *) die 2 "unknown argument '$1'" ;;
    esac
done
case "$base" in
    origin/?*) branch="${base#origin/}" ;;
    refs/remotes/?*/?*)
        branch="${base#refs/remotes/}"
        branch="${branch#*/}"
        ;;
    *) die 2 "--base must be a remote-tracking ref, such as origin/main, got '$base'" ;;
esac
case "$pr" in *[!0-9]*) die 2 "--pr must be a number, got '$pr'" ;; esac
case "$platform" in
    '' | github | gitlab) ;;
    *) die 2 "--platform must be github or gitlab, got '$platform'" ;;
esac

rc=0
cr_read "$base" || rc=$?
[ "$rc" -eq 0 ] || die "$rc" "$CR_WHY, so cannot tell what the repo's delivery policy is"

if [ "$sub" = routes ]; then
    policy="unset"
    ! cr_repo_value commit.default_branch "$CR_ROWS" || policy="$CR_VALUE"
    case "$policy" in
        direct) routes=direct,commit-only auto=direct ;;
        pr-only) routes=pr,commit-only auto=pr ;;
        either | unset) routes=pr,direct,commit-only auto=pr ;;
        *) die 4 "$CR_TOML at $base: commit.default_branch is '$policy'" ;;
    esac
    command printf 'policy=%s\nroutes=%s\nauto_route=%s\n' "$policy" "$routes" "$auto"
    exit 0
fi

if [ -z "$platform" ]; then
    case "$(fp_detect)" in glab) platform=gitlab ;; *) platform=github ;; esac
fi
answer() { # METHOD FLAG SOURCE
    command printf 'method=%s\nflag=%s\nsource=%s\n' "$1" "$2" "$3"
    exit 0
}
if ! cr_repo_value merge.method "$CR_ROWS"; then
    [ "$platform" = github ] || answer project "" default
    answer squash --squash default
fi
method="$CR_VALUE"
case "$method" in squash | merge | rebase) ;; *) die 4 "$CR_TOML at $base: merge.method is '$method'" ;; esac
command -v jq >/dev/null 2>&1 || die 3 "jq is required to check merge.method against what the forge allows"

# refuse WHAT — the mismatch, naming both sides.
refuse() {
    die 1 "$CR_TOML at $base sets merge.method = \"$method\", but $1. Change one of the two"
}
# ask CLI ARGS… — sets BODY to what `CLI api ARGS…` prints.
ask() {
    local cli="$1"
    shift
    BODY="$(bounded_run "$CR_TIMEOUT_SECS" "$cli" api "$@" 2>/dev/null)" ||
        die 3 "$cli cannot read ${!#}, so cannot tell whether merge.method = \"$method\" is allowed"
}
# pick FILTER WHAT — sets VALUE to what jq's FILTER makes of BODY. FILTER must raise an
# error for an answer of another shape: a proxy's page must not read as "allowed".
pick() {
    VALUE="$(command printf '%s' "$BODY" | command jq -rs "$1" 2>/dev/null)" && [ -n "$VALUE" ] ||
        die 3 "the forge's answer about $2 is not usable, so cannot tell whether merge.method = \"$method\" is allowed"
}

if [ "$platform" = gitlab ]; then
    ask glab "projects/:id"
    pick '.[0] | if (.merge_method | type) == "string" and (.squash_option | type) == "string" then "\(.merge_method) \(.squash_option)" else error("shape") end' "the project"
    project_method="${VALUE% *}"
    squash_option="${VALUE#* }"
    case "$method" in
        squash)
            [ "$squash_option" != never ] || refuse "the GitLab project never squashes (squash_option = never)"
            answer squash --squash config
            ;;
        # GitLab merges by the project's method; no option of glab changes it.
        merge) case "$project_method" in merge | rebase_merge) ;; *) refuse "the GitLab project's merge method is $project_method" ;; esac ;;
        rebase) [ "$project_method" = ff ] || refuse "the GitLab project's merge method is $project_method, not ff" ;;
    esac
    [ "$squash_option" != always ] || refuse "the GitLab project always squashes (squash_option = always)"
    if [ -n "$pr" ]; then
        ask glab "projects/:id/merge_requests/$pr"
        pick '.[0] | if (.squash | type) == "boolean" then .squash else error("shape") end' "MR !$pr"
        [ "$VALUE" = false ] || refuse "MR !$pr has squashing turned on"
    fi
    answer "$method" "" config
fi

# gh fills in {owner} and {repo} itself.
ask gh "repos/{owner}/{repo}"
pick '.[0] | [.allow_squash_merge, .allow_merge_commit, .allow_rebase_merge] | if all(.[]; type == "boolean") then
    [if .[0] then "squash" else empty end, if .[1] then "merge" else empty end, if .[2] then "rebase" else empty end] | "=" + join(",")
    else error("shape") end' "the repo's merge buttons"
allowed="${VALUE#=}"
case ",$allowed," in *",$method,"*) ;; *) refuse "the GitHub repo allows only: ${allowed:-nothing}" ;; esac

encoded="$(command printf '%s' "$branch" | command jq -sRr @uri)" || die 3 "cannot encode the branch name $branch"
# --paginate prints one array per page; `jq -s` collects them.
ask gh --paginate "repos/{owner}/{repo}/rules/branches/$encoded"
rules='if length > 0 and all(.[]; type == "array") then add else error("shape") end'
pick "$rules"' | "=" + ([.[] | select(.type == "pull_request") | .parameters.allowed_merge_methods | select(. != null and (index("'"$method"'") | not)) | join(",")] | first // "")' "the rules for $branch"
[ "$VALUE" = "=" ] || refuse "a GitHub rule on $branch allows only: ${VALUE#=}"
pick "$rules"' | "=" + ([.[] | select(.type == "merge_queue") | .parameters.merge_method // "unknown" | ascii_downcase | select(. != "'"$method"'")] | first // "")' "the rules for $branch"
[ "$VALUE" = "=" ] || refuse "the GitHub merge queue on $branch uses: ${VALUE#=}"
if [ "$method" = merge ]; then
    pick "$rules"' | any(.[]; .type == "required_linear_history")' "the rules for $branch"
    [ "$VALUE" = false ] || refuse "a GitHub rule on $branch requires linear history, which refuses merge commits"
fi
# Last, because it replaces BODY, which holds the rules.
pick "$rules"' | any(.[]; .type == "merge_queue")' "the rules for $branch"
if [ "$VALUE" = false ]; then
    # gh fails when one field is refused, yet prints the rest. So a failure is no reason to
    # drop a queue that it did print, but its "no queue" does not count.
    failed=false
    # shellcheck disable=SC2016 # GraphQL variables, not shell expansions
    BODY="$(bounded_run "$CR_TIMEOUT_SECS" gh api graphql -F o='{owner}' -F n='{repo}' -f b="$branch" \
        -f query='query($o:String!,$n:String!,$b:String!){repository(owner:$o,name:$n){mergeQueue(branch:$b){configuration{mergeMethod}}}}' 2>/dev/null)" || failed=true
    # A queue is null too when it was refused, and then the answer has errors.
    # shellcheck disable=SC2016 # $errors is jq's
    pick '.[0] | (.errors // []) as $errors | .data.repository
        | if type != "object" or (has("mergeQueue") | not) then error("shape")
          elif .mergeQueue != null then .mergeQueue.configuration.mergeMethod // "hidden" | ascii_downcase
          elif $errors == [] and ('"$failed"' | not) then "none" else error("shape") end' "a merge queue on $branch"
    case "$VALUE" in
        none | "$method") ;;
        hidden) die 3 "$branch has a GitHub merge queue, but this token may not read how it merges, so cannot tell whether merge.method = \"$method\" is allowed" ;;
        *) refuse "the GitHub merge queue on $branch uses: $VALUE" ;;
    esac
fi
answer "$method" "--$method" config
