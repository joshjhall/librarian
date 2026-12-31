# shellcheck shell=bash
# Failure modes and registration — bash-guard tests (issue #1914 split).
#
# Covers unparseable stdin (fail open, loudly), the no-jq fallback, and the
# hooks.json entry that registers the guard.
#
# Sourced by tests/validate-bash-guard.sh, which defines GUARD / HOOKS_JSON /
# REAL_BASH and sources tests/lib/bash-guard-sandbox.sh BEFORE this file. This
# fragment only DEFINES test functions; the entry point dispatches them from its
# explicit ordered list.

# --- Parse-failure: fail-open + loud stderr ---------------------------------
test_parse_empty_allows() {
    run_guard ""
    assert_equals "0" "$GUARD_RC" "empty stdin exits 0 (fail-open)"
    assert_output_empty "$GUARD_OUT" "empty stdin emits no deny (allow)"
}
test_parse_empty_is_loud() {
    local err
    err="$(printf '' | "$REAL_BASH" "$GUARD" 2>&1 >/dev/null)"
    assert_contains "$err" "bash-guard" "empty stdin logs a loud diagnostic"
}
test_parse_nonjson_allows() {
    run_guard "this is not json"
    assert_equals "allow" "$([ -z "$GUARD_OUT" ] && echo allow || echo other)" "non-JSON stdin allows"
}
test_parse_nonjson_is_loud() {
    local err
    err="$(printf 'not json' | "$REAL_BASH" "$GUARD" 2>&1 >/dev/null)"
    assert_contains "$err" "bash-guard" "non-JSON stdin logs a loud diagnostic"
}

# --- No-jq fallback still enforces the two core safety properties -----------
# Under a PATH with only bash, the pure-bash extractor must still (a) DENY a
# subagent rm and (b) ALLOW a main-session rm. Decision is read WITHOUT jq (the
# child had none), so we assert on the raw stdout shape.
test_nojq_blocks_subagent_rm() {
    run_guard "$(jsonpayload '"agent_id":"a1",' 'rm -rf src/')" nojq
    assert_contains "$GUARD_OUT" '"permissionDecision":"deny"' "no-jq path still denies a subagent rm"
}
test_nojq_allows_main_rm() {
    run_guard "$(jsonpayload '' 'rm -rf .worktrees/issue-1')" nojq
    assert_output_empty "$GUARD_OUT" "no-jq path allows a main-session rm"
}

# --- hooks.json integrity (no other gate checks hook registration) ----------
test_hooks_registered() {
    jq_required || return 0
    assert_file_exists "$HOOKS_JSON" "hooks.json exists"
    local ok
    ok="$(jq -r '
        (.hooks.PreToolUse // [])
        | map(select(.matcher == "Bash"
              and ((.hooks // []) | any(.command | test("bash-guard\\.sh")))))
        | length' "$HOOKS_JSON" 2>/dev/null || echo 0)"
    assert_equals "1" "$ok" "hooks.json registers a PreToolUse Bash matcher invoking bash-guard.sh"
}
test_guard_executable() {
    assert_true "[ -x \"$GUARD\" ]" "bash-guard.sh is executable"
}
