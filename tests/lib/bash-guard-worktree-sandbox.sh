# shellcheck shell=bash
# Shared fixture + runner for the bash-guard Rule B fragments (issue #1939 — extracted
# from tests/validate-bash-guard-worktree.sh).
#
# Sourced by that entry point BEFORE its fragments under tests/bash-guard-worktree/.
# Sourcing it builds real repos in $FIXTURE, removed by the EXIT trap. The entry point
# defines GUARD, REAL_BASH, REAL_GIT and GIT_SCRUB first. A helper that only one area
# uses belongs in that area's fragment, not here.

# shellcheck disable=SC2034  # WT2_DIR and GUARD_OUT are read by the area fragments

# --- Fixture: a main checkout + TWO linked worktrees ------------------------
# Two worktrees, not one: the peer-to-peer case (a golem reaching into ANOTHER
# golem's tree) is a real topology in an orchestrate run and must deny, and with
# only one worktree "own" and "peer" cannot be told apart at all.
# PHYSICAL path: macOS $TMPDIR is under /var, a symlink to /private/var, so
# `mktemp -d` returns /var/... while git and realpath-based code resolve the
# same dir to /private/var/... Any prefix match between the two spellings
# fails, silently dropping rows or refusing valid paths (#932).
FIXTURE="$(command mktemp -d)"
FIXTURE="$(cd "$FIXTURE" && command pwd -P)"
trap 'command rm -rf "$FIXTURE"' EXIT
# worktree-rm.sh removes <GOLEM_UV_CACHE_DIR>/issue-N on teardown (#1091); keep
# the AC#4 teardown below from reaching the real default (/cache/venv).
export GOLEM_UV_CACHE_DIR="$FIXTURE/no-uv-cache"
# ...and from running an operator's own post-remove hook (#1092).
export GOLEM_POST_REMOVE_HOOK=""

git_clean() {
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" "$REAL_GIT" "$@"
}

MAIN_DIR="$FIXTURE/repo"
command mkdir -p "$MAIN_DIR"
git_clean -C "${MAIN_DIR:?}" init -q
git_clean -C "${MAIN_DIR:?}" config user.email "test@example.com"
git_clean -C "${MAIN_DIR:?}" config user.name "Test"
printf 'seed\n' >"$MAIN_DIR/seed.txt"
git_clean -C "${MAIN_DIR:?}" add seed.txt
git_clean -C "${MAIN_DIR:?}" -c commit.gpgsign=false commit -qm seed

WT_DIR="$MAIN_DIR/.worktrees/issue-1"
WT2_DIR="$MAIN_DIR/.worktrees/issue-2"
git_clean -C "${MAIN_DIR:?}" worktree add -q -b feature/issue-1 "$WT_DIR" >/dev/null 2>&1
git_clean -C "${MAIN_DIR:?}" worktree add -q -b feature/issue-2 "$WT2_DIR" >/dev/null 2>&1

# Canonicalize (mktemp under /tmp may be a symlink to /private/tmp on macOS); the
# hook resolves roots with `cd … && pwd`, so compare against the same.
MAIN_DIR="$(cd "$MAIN_DIR" && pwd)"
WT_DIR="$(cd "$WT_DIR" && pwd)"
WT2_DIR="$(cd "$WT2_DIR" && pwd)"

# --- Runner -----------------------------------------------------------------
# run_guard <cwd> <command> [guard-path] — build a main-session PreToolUse payload
# (NO agent_id: Rule B's caller signal) and pipe it to the hook with git env
# scrubbed. <guard-path> defaults to the real hook; the mutation sections pass a
# patched copy. Command is JSON-encoded via jq so quotes/backslashes survive.
GUARD_OUT=""
run_guard() {
    local cwd="$1" cmd="$2" guard="${3:-$GUARD}" payload
    payload="$(jq -cn --arg c "$cmd" --arg w "$cwd" \
        '{cwd:$w, tool_name:"Bash", tool_input:{command:$c}}')"
    GUARD_OUT="$(printf '%s' "$payload" |
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            "$REAL_BASH" "$guard" 2>/dev/null)" || true
}

# decision <stdout> — echo the permissionDecision, or "allow" when the hook
# emitted nothing (the allow path).
decision() {
    local out="$1"
    if [ -z "$out" ]; then
        printf 'allow\n'
        return 0
    fi
    printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // "allow"' 2>/dev/null || printf 'parse-error\n'
}

jq_required() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq unavailable"
        return 1
    fi
    return 0
}

# assert_decision <cwd> <command> <want> <desc> [guard] — the workhorse.
assert_decision() {
    local cwd="$1" cmd="$2" want="$3" desc="$4" guard="${5:-$GUARD}"
    run_guard "$cwd" "$cmd" "$guard"
    assert_equals "$want" "$(decision "$GUARD_OUT")" "$desc"
}
