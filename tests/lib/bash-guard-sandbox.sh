# shellcheck shell=bash
# Shared runner + assertions for the bash-guard test fragments (issue #1914 —
# extracted from tests/validate-bash-guard.sh).
#
# Sourced by tests/validate-bash-guard.sh BEFORE its area fragments under
# tests/bash-guard/. Sourcing it creates $WORKDIR, removed by the EXIT trap.
# GUARD and REAL_BASH are defined by the entry point before it sources this file.
# A helper that only one area uses belongs in that area's fragment, not here.

# shellcheck disable=SC2034  # GUARD_OUT / GUARD_RC are read by the area fragments

# Module-level scratch dir for the no-jq stub, cleaned up once at exit.
# PHYSICAL path: macOS $TMPDIR is under /var, a symlink to /private/var, so
# `mktemp -d` returns /var/... while git and realpath-based code resolve the
# same dir to /private/var/... Any prefix match between the two spellings
# fails, silently dropping rows or refusing valid paths (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

# --- Runner -----------------------------------------------------------------
# run_guard <payload-json> [nojq] — pipe the payload to the REAL hook; capture
# stdout in GUARD_OUT and exit code in GUARD_RC. In "nojq" mode the child runs
# under a PATH containing only a bash symlink (no jq, no coreutils on PATH) to
# force the pure-bash fallback; the hook reaches its own tools via absolute paths,
# so it still functions.
GUARD_OUT=""
GUARD_RC=0
run_guard() {
    local payload="$1" mode="${2:-}"
    GUARD_RC=0
    if [ "$mode" = "nojq" ]; then
        local stub="$WORKDIR/stub-bin"
        command mkdir -p "$stub"
        command ln -sf "$REAL_BASH" "$stub/bash"
        GUARD_OUT="$(printf '%s' "$payload" |
            /usr/bin/env -i PATH="$stub" "$REAL_BASH" "$GUARD" 2>/dev/null)" || GUARD_RC=$?
    else
        GUARD_OUT="$(printf '%s' "$payload" | "$REAL_BASH" "$GUARD" 2>/dev/null)" || GUARD_RC=$?
    fi
}

# decision <stdout> — echo the permissionDecision, or "allow" when the hook
# emitted nothing (the allow path). Requires jq; callers that use it are guarded
# by the jq-availability check.
decision() {
    local out="$1"
    if [ -z "$out" ]; then
        printf 'allow\n'
        return 0
    fi
    printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // "allow"' 2>/dev/null || printf 'parse-error\n'
}

# jsonpayload <agent-field-json> <command> — build a PreToolUse Bash payload.
# <agent-field-json> is either '' (main session) or e.g. '"agent_id":"a1",'.
jsonpayload() {
    printf '{"tool_name":"Bash",%s"tool_input":{"command":"%s"}}' "$1" "$2"
}

# assert_deny/assert_allow <desc>: judge $CUR_CMD as sent by $CUR_AGENT.
CUR_CMD=""
CUR_AGENT='"agent_id":"a1",'
assert_deny() {
    local desc="$1"
    run_guard "$(jsonpayload "$CUR_AGENT" "$CUR_CMD")"
    assert_valid_json "$GUARD_OUT" "deny output is valid JSON ($desc)"
    assert_equals "deny" "$(decision "$GUARD_OUT")" "denied ($desc)"
}
assert_allow() {
    local desc="$1"
    run_guard "$(jsonpayload "$CUR_AGENT" "$CUR_CMD")"
    assert_equals "allow" "$(decision "$GUARD_OUT")" "allowed ($desc)"
    assert_output_empty "$GUARD_OUT" "allow path emits nothing ($desc)"
}

# Wrap each case so run_test drives it and jq-dependent asserts skip cleanly.
jq_required() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq unavailable"
        return 1
    fi
    return 0
}

# deny_cmd/allow_cmd <command> <desc>: a raw command from a subagent. jq builds the
# payload, so backslashes, quotes and newlines are encoded correctly.
deny_cmd() {
    jq_required || return 0
    local out
    out="$(printf '%s' "$(jq -cn --arg c "$1" '{tool_name:"Bash",agent_id:"a1",tool_input:{command:$c}}')" | "$REAL_BASH" "$GUARD" 2>/dev/null)"
    assert_equals "deny" "$(decision "$out")" "denied ($2)"
}
allow_cmd() {
    jq_required || return 0
    local out
    out="$(printf '%s' "$(jq -cn --arg c "$1" '{tool_name:"Bash",agent_id:"a1",tool_input:{command:$c}}')" | "$REAL_BASH" "$GUARD" 2>/dev/null)"
    assert_equals "allow" "$(decision "$out")" "allowed ($2)"
}

# typed_* carry an agent_type, which the helpers above do not.
typed_payload() { jq -cn --arg c "$2" --arg t "$1" '{tool_name:"Bash",agent_id:"a1",agent_type:$t,tool_input:{command:$c}}'; }
typed_decision() {
    local out
    out="$(printf '%s' "$(typed_payload "$1" "$2")" | "$REAL_BASH" "$GUARD" 2>/dev/null)"
    decision "$out"
}
typed_reason() {
    printf '%s' "$(typed_payload "$1" "$2")" | "$REAL_BASH" "$GUARD" 2>/dev/null |
        jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null
}
