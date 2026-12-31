#!/usr/bin/env bash
# merge-policy-drift — does GitHub have the rules this repo says it relies on? (#1387)
#
# A warning, never a gate: it compares [review] expected_rules and [identity] golem in
# librarian.toml with the active rulesets of the base branch. merge-policy.sh is what
# stops a merge. Nothing here changes a GitHub setting.
#
# Usage:
#   merge-policy-drift.sh check --base REF
#
#   --base  the PR's base as a remote-tracking ref, e.g. origin/main, as last fetched.
#           Both keys are read there.
#
# expected_rules values, and what satisfies each:
#   code-owner-review      a pull_request rule with code-owner review
#   unattributed-approval  a pull_request rule with extra approval for unattributed
#                          changes
#   required-checks        a required_status_checks rule that names a check
#
# It warns when a rule is missing, and when every ruleset that has it lets this token
# bypass it. With identity.golem = "operator" (or unset) that is expected of an admin's
# account: GitHub then does not hold a golem's merge. With "separate" it means the golem
# is not running as the account the repo expects, or that account can bypass.
#
# Only rulesets are read. Classic branch protection is not, and GitLab has neither.
#
# Stdout: drift=none | warn | unknown | not-configured | unsupported
# Stderr: one line per warning, or why the answer is unknown.
# Exit codes: 0 for every answer above; 2 usage error.
#
# Runtime: bash-3.2 clean, needs git and gh, and jq. Run from inside the checkout.
set -uo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(command dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./librarian-config-ref.sh
. "$SCRIPT_DIR/librarian-config-ref.sh"
# shellcheck source=./forge-platform.sh
. "$SCRIPT_DIR/forge-platform.sh"
USAGE="Usage: merge-policy-drift.sh check --base REF"

die_usage() {
    command printf 'merge-policy-drift: %s\n%s\n' "$1" "$USAGE" >&2
    exit 2
}
note() { command printf 'merge-policy-drift: %s\n' "$1" >&2; }
finish() { # ANSWER [NOTE]
    [ -z "${2:-}" ] || note "$2"
    command printf 'drift=%s\n' "$1"
    exit 0
}

[ "${1:-}" != -h ] && [ "${1:-}" != --help ] || {
    command printf '%s\n' "$USAGE"
    exit 0
}
[ "$#" -eq 3 ] && [ "$1" = check ] && [ "$2" = --base ] || die_usage "expected: check --base REF"
base="$3"
case "$base" in
    -* | /* | */ | '') die_usage "--base must be a remote-tracking ref such as origin/main, got '$base'" ;;
    */*) branch="${base#refs/remotes/}" ;;
    *) die_usage "--base must be a remote-tracking ref such as origin/main, got '$base'" ;;
esac
branch="${branch#*/}"

cr_read "$base" || finish unknown "$CR_WHY"
identity=""
! cr_repo_value identity.golem "$CR_ROWS" || identity="$CR_VALUE"
if ! cr_repo_value review.expected_rules "$CR_ROWS" || [ "$CR_VALUE" = '[]' ]; then
    finish not-configured
fi
[ "$(fp_detect)" = gh ] || finish unsupported "review.expected_rules is checked on GitHub only"
command -v jq >/dev/null 2>&1 || finish unknown "jq is required to read GitHub's rules"

# gh_get PATH — sets BODY. gh fills in {owner} and {repo} itself.
gh_get() {
    BODY="$(bounded_run "$CR_TIMEOUT_SECS" gh api --paginate "$1" 2>/dev/null)"
}
encoded="$(command printf '%s' "$branch" | command jq -sRr @uri)" || finish unknown "cannot encode the branch name $branch"
gh_get "repos/{owner}/{repo}/rules/branches/$encoded" || finish unknown "cannot read GitHub's rules for $branch"
# --paginate prints one array per page.
rules="$(command printf '%s' "$BODY" | command jq -sc 'if length > 0 and all(.[]; type == "array") then add else error("shape") end' 2>/dev/null)" ||
    finish unknown "GitHub's answer about the rules for $branch is not a list of rules"

# can_bypass ID — sets BYPASS to GitHub's current_user_can_bypass, or to "" if unread.
can_bypass() {
    BYPASS=""
    gh_get "repos/{owner}/{repo}/rulesets/$1" || return 0
    BYPASS="$(command printf '%s' "$BODY" | command jq -r '.current_user_can_bypass // empty' 2>/dev/null)" || BYPASS=""
}

answer=none
raise() { # ANSWER NOTE — a warning outranks "unknown", which outranks "none"
    note "$2"
    [ "$answer" = warn ] || answer="$1"
}

CR_REST="$CR_VALUE"
while cr_next_item; do
    rule="$CR_ITEM"
    case "$rule" in
        code-owner-review) select='.type == "pull_request" and .parameters.require_code_owner_review == true' ;;
        unattributed-approval) select='.type == "pull_request" and .parameters.require_extra_approval_for_unattributed_changes == true' ;;
        required-checks) select='.type == "required_status_checks" and ((.parameters.required_status_checks // []) | length) > 0' ;;
        *)
            raise warn "review.expected_rules: '$rule' is not a rule this script knows (code-owner-review, unattributed-approval, required-checks)"
            continue
            ;;
    esac
    ids="$(command printf '%s' "$rules" | command jq -r "[.[] | select($select) | .ruleset_id] | unique[]" 2>/dev/null)" || {
        raise unknown "cannot read GitHub's rules for $branch"
        continue
    }
    if [ -z "$ids" ]; then
        raise warn "$rule: expected on $branch, but no active ruleset has it (classic branch protection is not read)"
        continue
    fi
    # One ruleset this token cannot bypass is enough to hold the rule.
    how="" unread="" held=false
    for id in $ids; do
        can_bypass "$id"
        case "$BYPASS" in
            never) held=true ;;
            '') unread="$id" ;;
            *) how="$BYPASS" ;;
        esac
    done
    [ "$held" = false ] || continue
    if [ -n "$unread" ]; then
        raise unknown "$rule: cannot read whether this token can bypass ruleset $unread"
    elif [ "$identity" = separate ]; then
        raise warn "$rule: this token can bypass it ($how), though identity.golem is \"separate\". Either it is not the golems' own account, or that account is on the bypass list"
    else
        raise warn "$rule: this token can bypass it ($how), so GitHub does not hold a golem's merge. Only review.human_merge_paths does"
    fi
done
finish "$answer"
