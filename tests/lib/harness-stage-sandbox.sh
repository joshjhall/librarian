# shellcheck shell=bash
# Shared temp-tree and runner helpers for the harness-stage suite (#1820).
#
# Sourced by tests/validate-harness-stage.sh BEFORE its fragments under
# tests/validate-harness-stage/. A helper only one file uses stays in that file.

# new_tree — mktemp -d, or empty on failure (callers skip rather than false-pass).
new_tree() { command mktemp -d 2>/dev/null || true; }

# run_stager <script> <args…> — capture stdout+stderr and the exit code.
# Deliberately NOT a pipeline: a pipeline reports its last command's status and
# would discard the exit code (#854), which is the single most important thing
# these tests assert.
LAST_OUT=""
LAST_RC=0
# shellcheck disable=SC2034  # LAST_RC is read by the entry point and fragments
run_stager() {
    local s="$1"
    shift
    LAST_OUT="$("$s" "$@" 2>&1)" && LAST_RC=0 || LAST_RC=$?
}

# value_of <key> — read one key from the last key=value output.
value_of() {
    command printf '%s\n' "$LAST_OUT" | command sed -n "s/^$1=//p"
}
