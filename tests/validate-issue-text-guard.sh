#!/usr/bin/env bash
# Coverage for the PreToolUse hook plugins/workflow/hooks/issue-text-guard.sh
# (#1889), which lets issue-filer and issue-writer write only the files directly
# inside an existing `.claude/tmp/issue-text.*` directory.
#
# The files each agent's recipe writes are read from the agent file, so a recipe that
# gains a file the hook would deny fails here.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
GUARD="$REPO_ROOT/plugins/workflow/hooks/issue-text-guard.sh"
HOOKS_JSON="$REPO_ROOT/plugins/workflow/hooks/hooks.json"
REAL_BASH="$(command -v bash)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

if ! command -v jq >/dev/null 2>&1; then
    printf 'validate-issue-text-guard: jq not found; cannot build payloads, so not enforcing.\n' >&2
    exit 77
fi

test_suite "issue-text-guard.sh PreToolUse hook (#1889)"

WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

REPO="$WORKDIR/repo"
SCRATCH="$REPO/.claude/tmp/issue-text.AbC123"
command mkdir -p "$SCRATCH/nested" "$REPO/src" "$REPO/.claude/tmp/other" \
    "$REPO/.claude/tmp/issue-text." "$REPO/issue-text.x" "$WORKDIR/nojq-bin"
: >"$REPO/src/app.py"
command ln -s "$REPO/src" "$REPO/.claude/tmp/issue-text.link"
command ln -s "$REPO/src/app.py" "$SCRATCH/link.md"
command ln -s "$REPO/src/new.py" "$SCRATCH/dangling.md"
# A checkout whose .claude/tmp is a symlink to another place.
LINKED="$WORKDIR/linked"
command mkdir -p "$LINKED/.claude" "$WORKDIR/volume/issue-text.Vol1" "$WORKDIR/elsewhere/issue-text.out"
command ln -s "$WORKDIR/volume" "$LINKED/.claude/tmp"
command ln -s "$WORKDIR/elsewhere/issue-text.out" "$WORKDIR/volume/issue-text.out"
command ln -s "$REAL_BASH" "$WORKDIR/nojq-bin/bash"

AGENTS="issue-filer workflow:issue-filer issue-writer review-audit:issue-writer"

# payload <agent-type or ''> <target or ''> [cwd] [path-key]
payload() {
    command jq -cn --arg t "$1" --arg p "$2" --arg c "${3-$REPO}" --arg k "${4:-file_path}" '
        {tool_name: "Write", tool_input: {content: "mentions issue-filer"}}
        + (if $c == "" then {} else {cwd: $c} end)
        + (if $t == "" then {} else {agent_id: "a1", agent_type: $t} end)
        | if $p == "" then . else .tool_input[$k] = $p end'
}

# decide <payload> [nojq]: "allow" when the hook prints nothing, else its decision.
# `nojq` leaves only bash on PATH; the hook finds its other tools by directory.
decide() {
    local out
    if [ "${2:-}" = nojq ]; then
        out="$(command printf '%s' "$1" |
            /usr/bin/env -i PATH="$WORKDIR/nojq-bin" "$REAL_BASH" "$GUARD" 2>/dev/null)"
    else
        out="$(command printf '%s' "$1" | "$REAL_BASH" "$GUARD" 2>/dev/null)"
    fi
    if [ -z "$out" ]; then
        echo allow
    else
        command printf '%s' "$out" | command jq -r '.hookSpecificOutput.permissionDecision' 2>/dev/null || echo bad-json
    fi
}

# recipe_files <agent>: the `{dir}/<name>` files named in the agent's instructions.
recipe_files() {
    command grep -ohE '[{]dir[}]/[A-Za-z0-9_.-]+' "$REPO_ROOT"/plugins/*/agents/"${1#*:}.md" |
        command sed 's,^[{]dir[}]/,,' | LC_ALL=C command sort -u
}

test_recipe_writes_allowed() {
    local agent name names mode
    for agent in $AGENTS; do
        names="$(recipe_files "$agent" | command tr '\n' ' ')"
        assert_equals ".gitignore body.md title.txt " "$names" "$agent: the recipe's files were read"
        for name in $names; do
            for mode in jq nojq; do
                assert_equals "allow" "$(decide "$(payload "$agent" "$SCRATCH/$name")" "$mode")" \
                    "$agent may write $name ($mode)"
            done
        done
        assert_equals "allow" "$(decide "$(payload "$agent" .claude/tmp/issue-text.AbC123/body.md)")" \
            "$agent may use a path relative to the cwd"
        assert_equals "allow" "$(decide "$(payload "$agent" "$LINKED/.claude/tmp/issue-text.Vol1/body.md")")" \
            "$agent may write when .claude/tmp is a symlink"
    done
}

# One target per way out of the scratch directory. Each denies with and without jq.
test_other_writes_denied() {
    local agent target why mode
    for agent in $AGENTS; do
        while IFS='|' read -r target why; do
            for mode in jq nojq; do
                assert_equals "deny" "$(decide "$(payload "$agent" "$target")" "$mode")" "$agent: $why ($mode)"
            done
        done <<EOF
$REPO/src/app.py|a tracked file
src/app.py|a relative tracked file
$SCRATCH/../../../src/app.py|a .. path to a tracked file
$SCRATCH/../issue-text.AbC123/body.md|a .. path back into the directory
$SCRATCH/..|the parent directory
$REPO/.claude/tmp/issue-text.link/app.py|a symlinked directory
$SCRATCH/link.md|a symlink to a tracked file
$SCRATCH/dangling.md|a symlink to a new tracked file
$SCRATCH/nested/body.md|a nested directory
$REPO/.claude/tmp/issue-text.missing/body.md|a directory that does not exist
$REPO/.claude/tmp/issue-text./body.md|a directory with no suffix
$REPO/.claude/tmp/other/body.md|another scratch directory
$REPO/issue-text.x/body.md|the directory name outside .claude/tmp
$SCRATCH/|the directory itself
$LINKED/.claude/tmp/issue-text.out/body.md|a symlinked directory inside a symlinked tmp
$LINKED/.claude/tmp/other.md|a file directly in a symlinked tmp
$WORKDIR/volume/issue-text.Vol1/body.md|the directory a symlinked tmp points to, by its own path
EOF
    done
}

test_unreadable_target_denied() {
    local mode
    for mode in jq nojq; do
        assert_equals "deny" "$(decide "$(payload issue-filer "")" "$mode")" "no target path ($mode)"
        assert_equals "deny" "$(decide "$(payload issue-filer .claude/tmp/issue-text.AbC123/body.md "")" "$mode")" \
            "a relative path with no cwd ($mode)"
        assert_equals "deny" "$(decide "$(payload issue-filer "$REPO/src/n.ipynb" "$REPO" notebook_path)" "$mode")" \
            "a notebook path is checked too ($mode)"
    done
    assert_equals "deny" "$(decide "$(payload issue-filer "$SCRATCH/a\"b.md")" nojq)" \
        "without jq, a path cut at an escaped quote is not trusted"
    assert_equals "deny" "$(decide "{\"agentType\":\"issue-filer\",\"tool_input\":{\"file_path\":\"$REPO/src/app.py\"}}")" \
        "the camelCase agentType spelling is read"
    assert_equals "deny" "$(decide "{\"agentType\":\"issue-filer\",\"tool_input\":{\"file_path\":\"$REPO/src/app.py\"}}" nojq)" \
        "the camelCase agentType spelling is read without jq"
}

# The payload's content names issue-filer, so these get past the early exit.
test_other_callers_allowed() {
    local agent mode
    for agent in "" workflow:ci-fixer review-audit:artifact-writer not-issue-filer; do
        for mode in jq nojq; do
            assert_equals "allow" "$(decide "$(payload "$agent" "$REPO/src/app.py")" "$mode")" \
                "'${agent:-main session}' is not confined ($mode)"
        done
    done
}

test_empty_input_is_loud() {
    local err
    err="$("$REAL_BASH" "$GUARD" </dev/null 2>&1 >/dev/null)"
    assert_contains "$err" "NOT enforcing" "empty input is reported on stderr"
    assert_equals "allow" "$(decide "")" "empty input allows"
}

test_reason_names_the_rule() {
    local out
    out="$(payload issue-writer "$REPO/src/app.py" | "$REAL_BASH" "$GUARD")"
    assert_contains "$out" ".claude/tmp/issue-text.*" "the reason names the allowed directory"
    assert_contains "$out" "$REPO/src/app.py" "the reason names the blocked path"
}

test_hook_registered() {
    assert_true "[ -x \"$GUARD\" ]" "the hook is executable"
    assert_equals "Write|Edit|MultiEdit|NotebookEdit" "$(command jq -r '
        .hooks.PreToolUse[] | select(any(.hooks[]; .command | test("/issue-text-guard\\.sh"))) | .matcher
    ' "$HOOKS_JSON")" "hooks.json runs it for every edit tool"
}

run_test test_recipe_writes_allowed "each agent may write its recipe's files"
run_test test_other_writes_denied "each agent is denied every other path"
run_test test_unreadable_target_denied "a target the hook cannot read is denied"
run_test test_other_callers_allowed "other agents and the main session are not confined"
run_test test_empty_input_is_loud "empty input fails open, loudly"
run_test test_reason_names_the_rule "the deny reason says what is allowed"
run_test test_hook_registered "the hook is registered and executable"

generate_report
