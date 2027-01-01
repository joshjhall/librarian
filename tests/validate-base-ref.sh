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
[ -f "$ANSWERS/pr" ] && exec cat "$ANSWERS/pr"
echo "HTTP 401: bad token" >&2
exit 1
STUB
command cp "$SANDBOX/bin/gh" "$SANDBOX/bin/glab"
command chmod +x "$SANDBOX/bin/gh" "$SANDBOX/bin/glab"

toml() { command printf 'schema_version = 1\n[branch]\nbase_ref = "%s"\n' "$1"; } # BASE_REF

# repo REMOTE_URL [BASE_REF] — a new repo, with branch.base_ref in librarian.toml if given.
repo() {
    command rm -rf "$REPO" "$ANSWERS/pr"
    command git init -q "$REPO"
    command git -C "${REPO:?}" remote add origin "$1"
    [ "$#" -lt 2 ] || toml "$2" >"$REPO/librarian.toml"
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

# upstream BRANCH [BASE_REF] — a remote whose default branch, and only branch, is BRANCH,
# with branch.base_ref in its librarian.toml if given.
upstream() {
    command rm -rf "$SANDBOX/forge"
    command git init -q "$SANDBOX/forge"
    command git -C "$SANDBOX/forge" checkout -q -b "$1"
    [ "$#" -lt 2 ] || toml "$2" >"$SANDBOX/forge/librarian.toml"
    command git -C "$SANDBOX/forge" add .
    command git -C "$SANDBOX/forge" commit -q --allow-empty -m base
}

test_unset_is_the_default_branch() {
    upstream main
    repo "$SANDBOX/forge"
    ask
    named main default "the default is main"
    assert_equals "" "$(command cat "$ANSWERS/log")" "nothing set: the forge is not asked"
    upstream release/2.x
    ask
    named release/2.x default "the default holds a slash"
    upstream "a'b"
    ask
    refused 5 "an unsafe default branch" "single quote"
}

# A clone from before main was renamed still has origin/main, and origin/HEAD names it.
test_old_clone() {
    upstream main
    command rm -rf "$REPO"
    command git clone -q "$SANDBOX/forge" "$REPO"
    command git -C "$SANDBOX/forge" branch -m main trunk
    command git -C "${REPO:?}" fetch -q origin
    assert_equals refs/remotes/origin/main "$(command git -C "${REPO:?}" symbolic-ref refs/remotes/origin/HEAD)" "the clone remembers main"
    assert_true "command git -C '${REPO:?}' rev-parse --verify --quiet refs/remotes/origin/main >/dev/null" "and still has it"
    ask
    named trunk default "main was renamed"
}

# New worktrees fork from origin/main when nothing is set.
test_main_beside_another_default() {
    assert_file_contains "$SCRIPTS/config.sh" 'GOLEM_BASE_REF:=origin/main' "config.sh's default, which the refusal is about"
    upstream trunk
    command git -C "$SANDBOX/forge" branch main
    repo "$SANDBOX/forge" # never fetched, so only origin knows that it has a main
    ask
    refused 5 "a main that is not the default" "set branch.base_ref"
    GOLEM_BASE_REF=origin/trunk ask
    named trunk config "set to the default"
    GOLEM_BASE_REF=origin/main ask
    named main config "set to main"
}

test_no_default_branch() {
    upstream trunk
    repo "$SANDBOX/forge"
    command git -C "$SANDBOX/forge" checkout -q --detach
    ask
    refused 3 "a detached HEAD" "names no default branch"
    repo "$SANDBOX/nowhere"
    ask
    refused 3 "origin does not answer" "cannot ask origin"
    assert_contains "$ERR" "$SANDBOX/nowhere" "git's own error is shown"
    command git -C "${REPO:?}" remote remove origin
    ask
    refused 3 "no origin" "cannot ask origin"
}

# A skill that stops running the script leaves an agent to guess the name.
test_the_skills_ask() {
    local skills="$SCRIPTS/../skills" run='<skill-base-dir>/../../scripts/base-ref.sh' file
    for file in ship-issue/SKILL.md ship-issue/base-branch.md; do
        assert_equals 1 "$(command grep -cFx -- "$run" "$skills/$file" || true)" "$file runs base-ref.sh"
    done
    assert_equals 1 "$(command grep -cFx -- "$run --pr {pr}" "$skills/ship-issue/base-branch.md" || true)" "base-branch.md runs it for an open PR"
    assert_file_contains "$skills/next-issue/state-format.md" "$run" "state-format.md runs base-ref.sh"
    assert_file_contains "$skills/ship-issue/execute-protocol.md" "gh pr create --base '{base}'" "the PR targets the base that was reviewed"
    assert_file_contains "$skills/orchestrate/mode-protocol.md" "gh pr create --base '{base}'" "also after a takeover"
    assert_file_contains "$skills/ship-issue/execute-protocol.md" "glab mr create --target-branch '{base}'" "and so does the MR"
}

test_config() {
    upstream main origin/develop
    repo "$SANDBOX/forge" origin/develop
    ask
    named develop config "librarian.toml"
    GOLEM_BASE_REF=origin/release/2.x ask
    named release/2.x config "the environment wins, and a branch may hold a slash"
    GOLEM_BASE_REF=refs/remotes/origin/trunk ask
    named trunk config "the full ref"
}

# The checkout's librarian.toml is the work's own, so a branch could name a base that
# already holds its commits and get an empty review (#1928).
test_the_work_cannot_choose_its_base() {
    upstream main origin/develop
    repo "$SANDBOX/forge" origin/other
    ask
    refused 5 "a changed setting" "'origin/other' in this checkout but 'origin/develop' on origin's default branch 'main'"
    GOLEM_BASE_REF=origin/other ask
    named other config "unless the operator says so"
    repo "$SANDBOX/forge"
    ask
    refused 5 "a removed setting" "'not set' in this checkout but 'origin/develop'"
    repo "$SANDBOX/forge" refs/remotes/origin/develop
    ask
    named develop config "the same branch, spelled in full"

    upstream main
    repo "$SANDBOX/forge" origin/other
    ask
    refused 5 "an added setting" "'origin/other' in this checkout but 'not set'"
    repo "$SANDBOX/forge" origin/main
    ask
    named main config "an added setting that changes nothing"
}

# The setting is read as origin has it now, not as this clone last saw it.
test_the_default_branch_is_read_fresh() {
    upstream main origin/other
    command rm -rf "$REPO"
    command git clone -q "$SANDBOX/forge" "$REPO"
    ask
    named other config "before it changes"
    toml origin/develop >"$SANDBOX/forge/librarian.toml"
    command git -C "$SANDBOX/forge" commit -qam changed
    ask
    refused 5 "origin has changed it since" "but 'origin/develop' on origin's default branch"
    command printf 'garbage\n' >"$SANDBOX/forge/librarian.toml"
    command git -C "$SANDBOX/forge" commit -qam broken
    ask
    refused 4 "origin's file is unusable" "librarian.toml at origin/main is unusable"
}

# stub_git COMMAND BODY — a git that runs BODY for COMMAND, and is the real git otherwise.
stub_git() {
    command rm -rf "$SANDBOX/gitbin"
    command mkdir -p "$SANDBOX/gitbin"
    command cat >"$SANDBOX/gitbin/git" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = "$1" ]; then
    $2
fi
exec "$(command -v git)" "\$@"
STUB
    command chmod +x "$SANDBOX/gitbin/git"
}

test_the_fetch_fails() {
    upstream main
    repo "$SANDBOX/forge" # never fetched, so the commit has to be
    stub_git fetch 'echo "fatal: early EOF" >&2; exit 128'
    PATH="$SANDBOX/gitbin:$PATH" ask
    refused 3 "ls-remote answers, then the fetch fails" "cannot fetch origin's default branch 'main'"
    assert_contains "$ERR" "early EOF" "git's own error is shown"
}

# The clone has the commit that origin names, but not what is in it.
test_the_commit_cannot_be_read() {
    local tree
    upstream main origin/develop
    command rm -rf "$REPO"
    command git clone -q "$SANDBOX/forge" "$REPO"
    tree="$(command git -C "${REPO:?}" rev-parse 'HEAD^{tree}')"
    command rm -f "$REPO/.git/objects/${tree:0:2}/${tree:2}"
    ask
    refused 3 "the commit's tree is missing" "cannot read origin/main in this clone"
}

# In a partial clone the probe for the commit fetches it, so it can hang or prompt (#1951).
# The stubbed sleep ends the time limit as soon as the probe hangs, and only for the probe:
# the fetch that follows gets the commit.
test_the_probe_is_bounded() {
    local start sleep
    sleep="$(command -v sleep)"
    upstream main
    repo "$SANDBOX/forge"
    command rm -f "$SANDBOX/probed" "$SANDBOX/hanging"
    stub_git cat-file "echo \"\${GIT_TERMINAL_PROMPT:-unset}\" >'$SANDBOX/probed'; : >'$SANDBOX/hanging'; exec '$sleep' 30"
    command cat >"$SANDBOX/gitbin/sleep" <<STUB
#!/usr/bin/env bash
[ "\$1" = 60 ] || exec '$sleep' "\$@"
for ((i = 0; i < 200; i++)); do
    ! command rm '$SANDBOX/hanging' 2>/dev/null || exit 0
    '$sleep' 0.1
done
STUB
    command chmod +x "$SANDBOX/gitbin/sleep"
    start=$SECONDS
    PATH="$SANDBOX/gitbin:$PATH" ask
    assert_true "[ $((SECONDS - start)) -lt 20 ]" "a hanging probe is cut off"
    assert_equals 0 "$(command cat "$SANDBOX/probed")" "the probe cannot prompt"
    named main default "the fetch got the commit"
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
        assert_contains "$ERR" "HTTP 401" "$url: the tool's own error is shown"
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
    for args in -h --help; do
        ask "$args"
        assert_exit 0 "$RC" "$args"
        assert_contains "$OUT" "Usage: base-ref.sh" "$args prints the usage"
    done
}

test_gitlab_without_jq() {
    local tool
    command mkdir -p "$SANDBOX/nojq"
    for tool in bash env dirname git grep sed awk tr cat head mktemp; do
        command ln -sf "$(command -v "$tool")" "$SANDBOX/nojq/$tool"
    done
    repo "$GITLAB"
    RC=0
    OUT="$(cd "$REPO" && PATH="$SANDBOX/nojq" "$SCRIPTS/base-ref.sh" --pr 12 2>"$SANDBOX/err")" || RC=$?
    ERR="$(command cat "$SANDBOX/err")"
    refused 3 "GitLab without jq" "jq is required"
}

# recipe START — run the fenced command of pre-ship-validation.md that starts with START, as
# written there, with the base filled in and without its redirect.
recipe() {
    local line
    line="$(command grep -m1 -E "^ *$1" "$SCRIPTS/../skills/ship-issue/pre-ship-validation.md" | command sed -e 's/^ *//' -e 's/ > .*//')"
    [ -n "$line" ] || { command printf 'no such recipe: %s\n' "$1" && return 1; }
    (cd "$REPO" && eval "${line//\{base\}/$base}")
}

# The documented commands, in a repo that has no `main` at all.
test_recipes_without_main() {
    local up="$SANDBOX/up" base
    command git init -q "$up"
    command git -C "${up:?}" commit -q --allow-empty -m base
    command rm -rf "$REPO"
    command git clone -q "$up" "$REPO"
    command printf 'schema_version = 1\n[branch]\nbase_ref = "origin/develop"\n' >"$REPO/librarian.toml"
    ask
    base="$(command printf '%s\n' "$OUT" | command sed -n 's/^base=//p')"
    command git -C "${REPO:?}" checkout -q -b fix/issue-1-x "origin/$base"
    command git -C "${REPO:?}" add librarian.toml
    command git -C "${REPO:?}" commit -q -m change
    command git -C "${up:?}" commit -q --allow-empty -m moved
    assert_true "recipe 'git fetch origin' 2>/dev/null" "the fetch runs"
    assert_equals 1 "$(recipe 'git rev-list --count')" "the freshness check sees that the base moved"
    assert_equals librarian.toml "$(recipe 'git diff --name-only')" "the review scope is the branch's own change"
    assert_true "! command git -C '${REPO:?}' rev-parse --verify --quiet origin/main" "this repo has no origin/main"
}

run_test test_unset_is_the_default_branch "unset: origin's default branch"
run_test test_old_clone "unset, in a clone that is older than the default branch"
run_test test_main_beside_another_default "unset, with a main that is not the default"
run_test test_no_default_branch "unset, and origin names no default branch"
run_test test_the_skills_ask "the skills run base-ref.sh"
run_test test_config "branch.base_ref and GOLEM_BASE_REF"
run_test test_the_work_cannot_choose_its_base "a branch cannot choose its own base"
run_test test_the_default_branch_is_read_fresh "origin's setting is read fresh"
run_test test_the_fetch_fails "the fetch of origin's default branch fails"
run_test test_the_commit_cannot_be_read "origin's commit cannot be read in this clone"
run_test test_the_probe_is_bounded "the probe for origin's commit is bounded"
run_test test_pr_decides "an open PR decides"
run_test test_no_forge_answer "no answer from the forge is not main"
run_test test_unusable_base "a base that is not a branch of origin, or is unsafe to write"
run_test test_unusable_config "an unusable librarian.toml"
run_test test_usage "usage"
run_test test_gitlab_without_jq "GitLab needs jq"
run_test test_recipes_without_main "the recipes in a repo based on develop"

generate_report
