#!/usr/bin/env bash
# base-ref.sh — which branch the work is compared with and lands on (#1928).
#
# The gh and glab stubs below serve canned answers; no case reaches the network.
#
# Pure bash + git + jq via `command`. bash-3.2 clean, BSD clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SCRIPTS="$REPO_ROOT/plugins/workflow/scripts"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "the repo's base branch (#1928)"

SANDBOX="$(command mktemp -d)"
trap 'command rm -rf "$SANDBOX"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY GOLEM_BASE_REF
export GIT_CONFIG_GLOBAL="$SANDBOX/gitconfig" GIT_CONFIG_NOSYSTEM=1 CLAUDE_CONFIG_DIR="$SANDBOX/no-config"
command printf '[user]\n\tname = t\n\temail = t@t\n[commit]\n\tgpgsign = false\n[init]\n\tdefaultBranch = develop\n' >"$GIT_CONFIG_GLOBAL"

REPO="$SANDBOX/repo"
ANSWERS="$SANDBOX/answers"
export ANSWERS
GITHUB=https://github.com/acme/widgets.git
GITLAB=https://gitlab.com/acme/widgets.git

# The stubs print the canned answer, or fail when there is none.
command mkdir -p "$SANDBOX/bin" "$ANSWERS"
command cat >"$SANDBOX/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s %s\n' "${0##*/}" "$*" >>"$ANSWERS/log"
[ -f "$ANSWERS/pr" ] && cat "$ANSWERS/pr"
STUB
command cp "$SANDBOX/bin/gh" "$SANDBOX/bin/glab"
command chmod +x "$SANDBOX/bin/gh" "$SANDBOX/bin/glab"

# repo REMOTE_URL [BASE_REF] — a new repo, with branch.base_ref in librarian.toml if given.
repo() {
    command rm -rf "$REPO" "$ANSWERS/pr"
    command git init -q "$REPO"
    command git -C "$REPO" remote add origin "$1"
    [ "$#" -lt 2 ] || command printf 'schema_version = 1\n[branch]\nbase_ref = "%s"\n' "$2" >"$REPO/librarian.toml"
}

RC=0
OUT=""
ERR=""
ask() {
    RC=0
    : >"$ANSWERS/log"
    OUT="$(cd "$REPO" && PATH="$SANDBOX/bin:$PATH" "$SCRIPTS/base-ref.sh" "$@" 2>"$SANDBOX/err")" || RC=$?
    ERR="$(command cat "$SANDBOX/err")"
}
named() { # BRANCH SOURCE LABEL
    assert_exit 0 "$RC" "$3"
    assert_equals "base=$1"$'\n'"base_ref=origin/$1"$'\n'"source=$2" "$OUT" "$3: output"
}
refused() { # CODE LABEL TEXT
    assert_exit "$1" "$RC" "$2"
    assert_equals "" "$OUT" "$2: names no base"
    assert_contains "$ERR" "$3" "$2: says '$3'"
}

test_unset_is_main() {
    repo "$GITHUB"
    ask
    named main default "nothing set"
    assert_equals "" "$(command cat "$ANSWERS/log")" "nothing set: the forge is not asked"
    # The two other places that state the default.
    assert_equals origin/main "$(command awk -F'\t' '$1 == "branch.base_ref" { print $5 }' "$SCRIPTS/librarian-config.keys.tsv")" "the documented default"
    assert_file_contains "$SCRIPTS/config.sh" 'GOLEM_BASE_REF:=origin/main' "config.sh's default"
}

test_config() {
    repo "$GITHUB" origin/develop
    ask
    named develop config "librarian.toml"
    GOLEM_BASE_REF=origin/release/2.x ask
    named release/2.x config "the environment wins, and a branch may hold a slash"
    GOLEM_BASE_REF=refs/remotes/origin/trunk ask
    named trunk config "the full ref"
}

test_pr_decides() {
    repo "$GITHUB" origin/develop
    command printf 'release-3\n' >"$ANSWERS/pr"
    ask --pr 12
    named release-3 pr "GitHub: the PR's target, not the config"
    assert_contains "$(command cat "$ANSWERS/log")" "gh pr view 12 --json baseRefName" "GitHub: asks about that PR"
    repo "$GITLAB" origin/develop
    command printf '{"iid":12,"target_branch":"release-3","source_branch":"x"}\n' >"$ANSWERS/pr"
    ask --pr 12
    named release-3 pr "GitLab: the MR's target"
    assert_contains "$(command cat "$ANSWERS/log")" "glab api projects/:id/merge_requests/12" "GitLab: asks about that MR"
}

test_no_forge_answer() {
    local url body
    for url in "$GITHUB" "$GITLAB"; do
        repo "$url" origin/develop
        ask --pr 12
        refused 3 "$url: the read fails" "cannot read"
        : >"$ANSWERS/pr"
        ask --pr 12
        refused 3 "$url: an empty answer" "names no target branch"
    done
    for body in '<html>login</html>' '{"message":"404"}' '{"target_branch":null}' '[]'; do
        command printf '%s\n' "$body" >"$ANSWERS/pr"
        ask --pr 12
        refused 3 "GitLab answers $body" "names no target branch"
    done
}

test_unusable_base() {
    local ref
    repo "$GITHUB"
    for ref in main upstream/main origin/ refs/heads/main 0123456789abcdef; do
        GOLEM_BASE_REF="$ref" ask
        refused 5 "base_ref $ref" "not a branch of origin"
    done
    while IFS='|' read -r ref want; do
        GOLEM_BASE_REF="origin/$ref" ask
        refused 5 "configured name $ref" "$want"
        command printf '%s\n' "$ref" >"$ANSWERS/pr"
        ask --pr 12
        refused 5 "PR target $ref" "$want"
    done <<'ROWS'
HEAD|is HEAD
a'b|single quote
-x|an option or a refspec
+x|an option or a refspec
a..b|not a valid branch name
a b|not a valid branch name
ROWS
    # Legal in a branch name, and harmless between single quotes.
    GOLEM_BASE_REF='origin/a;b|$(c)' ask
    named 'a;b|$(c)' config "other shell characters"
}

test_unusable_config() {
    repo "$GITHUB"
    command printf 'garbage\n' >"$REPO/librarian.toml"
    ask
    refused 4 "an unusable librarian.toml" "librarian"
}

test_usage() {
    local args
    repo "$GITHUB"
    for args in "--pr" "--pr x" "--pr 0" "--pr 1 2" "12" "--base main"; do
        # shellcheck disable=SC2086
        ask $args
        refused 2 "usage: '$args'" "Usage:"
    done
    ask --pr ""
    refused 2 "usage: an empty number" "Usage:"
}

# The recipes' git commands, in a repo that has no `main` at all.
test_recipes_without_main() {
    local up="$SANDBOX/up" base
    command git init -q "$up"
    command git -C "$up" commit -q --allow-empty -m base
    command rm -rf "$REPO"
    command git clone -q "$up" "$REPO"
    command printf 'schema_version = 1\n[branch]\nbase_ref = "origin/develop"\n' >"$REPO/librarian.toml"
    ask
    base="$(command printf '%s\n' "$OUT" | command sed -n 's/^base=//p')"
    command git -C "$REPO" checkout -q -b fix/issue-1-x "origin/$base"
    command git -C "$REPO" add librarian.toml
    command git -C "$REPO" commit -q -m change
    command git -C "$REPO" fetch -q origin "$base"
    assert_equals librarian.toml "$(command git -C "$REPO" diff --name-only "origin/$base...HEAD")" "the review scope is the branch's own change"
    assert_equals 0 "$(command git -C "$REPO" rev-list --count "HEAD..origin/$base")" "the freshness check runs"
    assert_true "! command git -C '$REPO' rev-parse --verify --quiet origin/main" "this repo has no origin/main"
}

run_test test_unset_is_main "unset: origin/main"
run_test test_config "branch.base_ref and GOLEM_BASE_REF"
run_test test_pr_decides "an open PR decides"
run_test test_no_forge_answer "no answer from the forge is not main"
run_test test_unusable_base "a base that is not a branch of origin, or is unsafe to write"
run_test test_unusable_config "an unusable librarian.toml"
run_test test_usage "usage errors"
run_test test_recipes_without_main "the recipes in a repo based on develop"

generate_report
