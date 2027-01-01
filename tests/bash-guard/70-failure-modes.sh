# shellcheck shell=bash
# Failure modes and registration — bash-guard tests (issue #1914 split).
#
# Covers unparseable stdin and a missing part (both fail open, loudly), the no-jq
# fallback, and the hooks.json entry that registers the guard.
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

# --- A part that is missing or does not load (#1939): fail open, loudly -------
# copy_guard <name>: a copy of the guard and its parts, so a case can damage it.
copy_guard() {
    COPY_DIR="$WORKDIR/$1"
    command mkdir -p "$COPY_DIR"
    command cp "${GUARD%.sh}"*.sh "$COPY_DIR/"
}
# run_copy <agent-field-json> [nojq] [payload]: send `rm -rf src/`, or the payload, to
# the copy in $COPY_DIR.
run_copy() {
    local real="$GUARD"
    GUARD="$COPY_DIR/bash-guard.sh"
    run_guard "${3-$(jsonpayload "$1" 'rm -rf src/')}" "${2:-}"
    GUARD="$real"
}
# assert_part_reported <part> <desc>: allowed without a decision, and the user and
# stderr are both told which file is at fault.
assert_part_reported() {
    assert_equals "0" "$GUARD_RC" "exits 0 ($2)"
    assert_contains "$GUARD_ERR" "$COPY_DIR/$1" "stderr names the file ($2)"
    assert_not_contains "$GUARD_OUT" "permissionDecision" "makes no permission decision ($2)"
    assert_contains "$GUARD_OUT" '{"systemMessage":"' "warns the user ($2)"
    assert_contains "$GUARD_OUT" "$1" "the warning names the file ($2)"
    ! command -v jq >/dev/null 2>&1 || assert_valid_json "$GUARD_OUT" "the warning is valid JSON ($2)"
}
test_missing_part_is_reported() {
    local path part count=0
    copy_guard intact
    run_copy '"agent_id":"a1",'
    assert_contains "$GUARD_OUT" '"permissionDecision":"deny"' "control: an intact copy denies"
    for path in "${GUARD%.sh}"-*.sh; do
        part="${path##*/}" count=$((count + 1))
        copy_guard "no-$part"
        command rm "$COPY_DIR/$part"
        run_copy '"agent_id":"a1",'
        assert_part_reported "$part" "subagent, no $part"
        run_copy ''
        assert_part_reported "$part" "main session, no $part"
        run_copy '"agent_id":"a1",' nojq
        assert_part_reported "$part" "no jq, no $part"
    done
    assert_true "[ $count -gt 0 ]" "the guard has parts to remove"
}
test_broken_part_is_reported() {
    copy_guard broken
    printf 'is_scratch() {\n' >"$COPY_DIR/bash-guard-scratch.sh"
    run_copy '"agent_id":"a1",'
    assert_part_reported bash-guard-scratch.sh "a part cut short"
}
# An empty file, or one cut between two functions, sources without an error.
test_incomplete_part_is_reported() {
    local path part count=0
    for path in "${GUARD%.sh}"-*.sh; do
        part="${path##*/}" count=$((count + 1))
        copy_guard "empty-$part"
        : >"$COPY_DIR/$part"
        run_copy '"agent_id":"a1",'
        assert_part_reported "$part" "an empty $part"
        copy_guard "cut-$part"
        command sed '$d' "$path" >"$COPY_DIR/$part"
        run_copy '"agent_id":"a1",'
        assert_part_reported "$part" "$part without its last line"
    done
    assert_true "[ $count -gt 0 ]" "the guard has parts to damage"
}
# `bash bash-guard.sh` from its own directory: the path has no slash to cut.
test_parts_load_without_a_slash_in_the_path() {
    local out
    copy_guard slashless
    out="$(cd "$COPY_DIR" && jsonpayload '"agent_id":"a1",' 'rm -rf src/' | "$REAL_BASH" bash-guard.sh 2>/dev/null)"
    assert_contains "$out" '"permissionDecision":"deny"' "the parts load from the current directory"
}
# The parts load only once there is a command to judge.
test_damaged_part_is_quiet_without_a_command() {
    local payload
    copy_guard quiet
    command rm "$COPY_DIR/bash-guard-scratch.sh"
    for payload in '' 'not json' '{"tool_name":"Bash","tool_input":{}}'; do
        run_copy '' '' "$payload"
        assert_equals "0" "$GUARD_RC" "exits 0 (payload: $payload)"
        assert_output_empty "$GUARD_OUT" "no warning (payload: $payload)"
        assert_not_contains "$GUARD_ERR" "cannot load" "names no file (payload: $payload)"
    done
}
# A narrowed push picks suites by the file names in their text, and the worktree suite
# reaches the parts only through bash-guard.sh. Today it is picked anyway, because its
# directory name starts with this one's; do not rely on that.
test_worktree_suite_names_every_part() {
    local path suite
    suite="$(command cat "$REPO_ROOT/tests/validate-bash-guard-worktree.sh")"
    for path in "${GUARD%.sh}"-*.sh; do
        assert_contains "$suite" "${path##*/}" "validate-bash-guard-worktree.sh names ${path##*/}"
    done
}
test_unreadable_part_is_reported() {
    copy_guard unreadable
    command chmod 000 "$COPY_DIR/bash-guard-copy.sh"
    if [ -r "$COPY_DIR/bash-guard-copy.sh" ]; then
        skip_test "this user can read any file"
        return 0
    fi
    run_copy '"agent_id":"a1",'
    assert_part_reported bash-guard-copy.sh "an unreadable part"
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
