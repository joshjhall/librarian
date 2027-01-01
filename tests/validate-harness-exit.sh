#!/usr/bin/env bash
# A suite that aborts once its tests have started must not exit 0 (#1942).
#
# In bash 3.2, a suite with its own EXIT trap that aborts on `${x:?}` or an unset
# variable exits 0. run_test takes over that trap to correct it. Each case here writes a
# small suite, runs it in a fresh bash, and reads its exit code and output.
#
# Write fixture bodies out in the file, never through `eval`: an abort inside `eval`
# exits 1 even in bash 3.2, so the case would pass without the fix.
#
# The false 0 needs a real bash 3.2: $LIBRARIAN_BASH32, or /bin/bash when it is 3.2
# (macOS). Without one those cases skip, unless LIBRARIAN_BASH32_REQUIRED=1. The other
# cases reach the same code on any bash, with `exit 0` inside a test.
#
# Pure bash + coreutils; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "Harness exit verdict (#1942)"

WORKDIR="$(command mktemp -d)"
trap 'command rm -rf "${WORKDIR:?}"' EXIT

CLEANUP_TRAP="trap 'echo \"cleanup saw \$?\"' EXIT"

# _is_bash32 <path>
_is_bash32() {
    # shellcheck disable=SC2016 # expanded by the bash under test
    [ "$("$1" -c 'echo "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"' 2>/dev/null)" = "3.2" ]
}

BASH32=""
for _candidate in "${LIBRARIAN_BASH32:-}" /bin/bash; do # lint-allow-path: the stock macOS bash is the subject
    if [ -n "$_candidate" ] && _is_bash32 "$_candidate"; then
        BASH32="$_candidate"
        break
    fi
done

# need_bash32 — return 1, with the test skipped or failed, when there is no bash 3.2.
need_bash32() {
    [ -z "$BASH32" ] || return 0
    if [ "${LIBRARIAN_BASH32_REQUIRED:-}" = "1" ]; then
        _fail "no bash 3.2 to run this with, and LIBRARIAN_BASH32_REQUIRED=1"
    else
        skip_test "no bash 3.2 here; set LIBRARIAN_BASH32 to one"
    fi
    return 1
}

# run_suite <bash> <trap line> <test body> [line after the test]
# Sets OUT to the suite's output and RC to its exit code.
run_suite() {
    command printf '%s\n' ". \"$SCRIPT_DIR/lib/harness.sh\"" "$2" 'test_suite "fixture"' \
        'probe() {' '    local empty=""' "    $3" '}' \
        'run_test probe "probe"' "${4:-}" 'generate_report' >"$WORKDIR/suite.sh"
    RC=0
    OUT="$("$1" "$WORKDIR/suite.sh" 2>&1)" || RC=$?
}

# assert_aborted <what> — the suite failed, said so, and ran its own cleanup.
assert_aborted() {
    assert_equals 1 "$RC" "$1: the suite exits 1"
    assert_contains "$OUT" "ABORTED" "$1: the output says the suite aborted"
    assert_contains "$OUT" "cleanup saw 1" "$1: its own cleanup runs, and sees the failure"
}

# --- bash 3.2 ---------------------------------------------------------------

# The control: without the harness, this bash has the defect. If this fails, the cases
# below prove nothing.
# shellcheck disable=SC2016 # fixture text, expanded in the child
test_bash32_has_the_defect() {
    local out rc=0
    need_bash32 || return 0
    command printf '%s\n' 'set -euo pipefail' "$CLEANUP_TRAP" 'empty=""' ': "${empty:?}"' \
        >"$WORKDIR/plain.sh"
    out="$("$BASH32" "$WORKDIR/plain.sh" 2>&1)" || rc=$?
    assert_equals 0 "$rc" "a plain script gives the false 0"
    assert_contains "$out" "cleanup saw 0" "and its cleanup cannot see the failure"
}

# shellcheck disable=SC2016 # fixture text, expanded in the child
test_bash32_abort_in_a_test_fails() {
    need_bash32 || return 0
    run_suite "$BASH32" "$CLEANUP_TRAP" ': "${empty:?}"'
    assert_aborted 'empty ${x:?}'
    assert_contains "$OUT" "in probe" "the message names the test"
    run_suite "$BASH32" "$CLEANUP_TRAP" ': "$never_set"'
    assert_aborted 'unset variable'
}

# shellcheck disable=SC2016 # fixture text, expanded in the child
test_bash32_abort_between_tests_fails() {
    need_bash32 || return 0
    run_suite "$BASH32" "$CLEANUP_TRAP" 'true' ': "$never_set"'
    assert_aborted 'abort after a test'
    assert_not_contains "$OUT" "in probe" "a finished test is not blamed"
}

# harness.sh leaves a suite with no EXIT trap alone, because it already fails.
# shellcheck disable=SC2016 # fixture text, expanded in the child
test_bash32_abort_without_a_trap_fails() {
    need_bash32 || return 0
    run_suite "$BASH32" "" ': "${empty:?}"'
    assert_equals 1 "$RC" "a suite with no EXIT trap exits 1"
}

test_bash32_healthy_suite_passes() {
    need_bash32 || return 0
    check_healthy_suite "$BASH32"
}

# --- any bash ---------------------------------------------------------------

test_exit_0_in_a_test_fails() {
    run_suite "$BASH" "$CLEANUP_TRAP" 'exit 0'
    assert_aborted 'exit 0 inside a test'
}

test_exit_0_between_tests_fails() {
    run_suite "$BASH" "$CLEANUP_TRAP" 'true' 'exit 0'
    assert_aborted 'exit 0 after a test'
    assert_not_contains "$OUT" "in probe" "a finished test is not blamed"
}

# On macOS the 3.2 cases must not skip, so check both halves of that here.
test_bash32_can_be_required() {
    local job step
    # shellcheck disable=SC2030,SC2031 # the changes must not leave the subshell
    assert_equals "failed" "$(
        BASH32="" LIBRARIAN_BASH32_REQUIRED=1
        need_bash32 >/dev/null 2>&1 || :
        echo "$TEST_STATUS"
    )" "with LIBRARIAN_BASH32_REQUIRED=1, no bash 3.2 is a failure"
    # shellcheck disable=SC2030,SC2031
    assert_equals "skipped" "$(
        BASH32="" LIBRARIAN_BASH32_REQUIRED=""
        need_bash32 >/dev/null 2>&1 || :
        echo "$TEST_STATUS"
    )" "without it, a skip"

    job="$(command awk '/^  [a-z]/ { on = ($1 == "bsd-probe:") } on' "$SCRIPT_DIR/../.github/workflows/ci.yml")"
    step='          LIBRARIAN_BASH32_REQUIRED: "1"
        run: bash tests/validate-harness-exit.sh'
    assert_contains "$job" "$step" "the macOS job runs this suite and sets it"
}

test_other_exit_codes_are_kept() {
    run_suite "$BASH" "$CLEANUP_TRAP" 'exit 77'
    assert_equals 77 "$RC" "the suite keeps its own exit code"
    assert_contains "$OUT" "cleanup saw 77" "and its cleanup sees it"
    assert_not_contains "$OUT" "ABORTED" "and nothing is reported as aborted"
}

# The suite's own action must not decide the verdict.
test_action_cannot_change_the_verdict() {
    run_suite "$BASH" "trap 'echo \"cleanup saw \$?\"; exit 0' EXIT" 'exit 0'
    assert_aborted 'an action that calls exit 0'
    run_suite "$BASH" "trap 'exit 0' EXIT" 'exit 3'
    assert_equals 3 "$RC" "an action that calls exit 0 does not hide a real failure"
    run_suite "$BASH" "trap 'exit 5' EXIT" 'exit 3'
    assert_equals 3 "$RC" "an action that fails does not replace the exit code"
    run_suite "$BASH" "trap 'echo began; false; echo went-on' EXIT" 'exit 3'
    assert_equals 3 "$RC" "a cleanup that stops early keeps the exit code"
    assert_contains "$OUT" "began" "a cleanup with a failing step starts"
    assert_not_contains "$OUT" "went-on" "a failed cleanup step still stops the action"
    run_suite "$BASH" "set +e; trap 'false; echo went-on' EXIT" 'exit 3'
    assert_contains "$OUT" "went-on" "but not in a suite that turned set -e off"

    run_suite "$BASH" "trap '[ -n \"\" ] && echo no' EXIT" 'true'
    assert_equals 0 "$RC" "a passing suite whose action ends in a false && exits 0"
    run_suite "$BASH" "trap '[ -n \"\" ] && echo no' EXIT" 'exit 77'
    assert_equals 77 "$RC" "and a skip code is kept"
}

# check_healthy_suite <bash> — subshells that set an EXIT trap and exit 0 are not the
# suite ending.
check_healthy_suite() {
    run_suite "$1" "$CLEANUP_TRAP" \
        '(trap "echo from-subshell" EXIT; exit 0); { trap "echo from-job" EXIT; exit 0; } & wait'
    assert_equals 0 "$RC" "a suite that reports exits 0"
    assert_contains "$OUT" "cleanup saw 0" "its cleanup runs"
    assert_contains "$OUT" "from-subshell" "a subshell's own trap runs"
    assert_contains "$OUT" "from-job" "a background job's own trap runs"
    assert_not_contains "$OUT" "ABORTED" "and nothing is reported as aborted"
}

test_healthy_suite_passes() { check_healthy_suite "$BASH"; }

# A subshell must not run the suite's cleanup, which would delete a live sandbox.
test_subshell_leaves_the_cleanup_alone() {
    command printf '%s\n' ". \"$SCRIPT_DIR/lib/harness.sh\"" "$CLEANUP_TRAP" \
        'probe() { :; }' '(run_test probe "in a subshell")' 'echo after-subshell' \
        'run_test probe "probe"' 'generate_report' >"$WORKDIR/suite.sh"
    RC=0
    OUT="$("$BASH" "$WORKDIR/suite.sh" 2>&1)" || RC=$?
    assert_equals 0 "$RC" "the suite passes"
    assert_equals 1 "$(command printf '%s\n' "$OUT" | command grep -c 'cleanup saw')" \
        "the cleanup runs once"
    assert_contains "${OUT#*after-subshell}" "cleanup saw 0" "and only when the suite ends"
}

test_trap_set_inside_a_test() {
    run_suite "$BASH" "" "$CLEANUP_TRAP" 'exit 0'
    assert_aborted 'a trap set inside a test'
}

# A trap set later replaces the first, as in plain bash, and is taken over in turn.
test_replaced_and_removed_traps() {
    run_suite "$BASH" "$CLEANUP_TRAP" "trap 'echo \"it'\\''s second\"' EXIT" \
        'run_test probe "again"; exit 0'
    assert_equals 1 "$RC" "the second trap is taken over"
    assert_contains "$OUT" "it's second" "its action runs, quotes intact"
    assert_not_contains "$OUT" "cleanup saw" "the first action does not"

    run_suite "$BASH" "$CLEANUP_TRAP" 'trap - EXIT'
    assert_equals 0 "$RC" "a suite may remove its trap"
    assert_not_contains "$OUT" "cleanup saw" "and its action then does not run"
}

run_test test_bash32_has_the_defect "bash 3.2 has the false exit 0 (control)"
run_test test_bash32_abort_in_a_test_fails "bash 3.2: an abort inside a test fails the suite"
run_test test_bash32_abort_between_tests_fails "bash 3.2: an abort between tests fails the suite"
run_test test_bash32_abort_without_a_trap_fails "bash 3.2: an abort with no EXIT trap already fails"
run_test test_bash32_healthy_suite_passes "bash 3.2: a healthy suite still passes"
run_test test_exit_0_in_a_test_fails "exit 0 inside a test fails the suite"
run_test test_exit_0_between_tests_fails "exit 0 between tests fails the suite"
run_test test_bash32_can_be_required "the macOS job cannot skip the bash 3.2 cases"
run_test test_other_exit_codes_are_kept "a non-zero exit code is kept"
run_test test_action_cannot_change_the_verdict "the suite's own action cannot change the verdict"
run_test test_healthy_suite_passes "a healthy suite still passes"
run_test test_subshell_leaves_the_cleanup_alone "a subshell does not run the suite's cleanup"
run_test test_trap_set_inside_a_test "a trap set inside a test is taken over when it ends"
run_test test_replaced_and_removed_traps "a replaced or removed EXIT trap is honored"

generate_report
