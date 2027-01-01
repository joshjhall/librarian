#!/usr/bin/env bash
# The `command` guard line, run on a real bash 3.2 (#1950).
#
# In bash 3.2, a failing `command x` ends a `set -e` script even where the failure is
# tested. Each `set -e` script here has one line that fixes it. This suite takes that
# line from a shipped script and runs it. lint-shell-portability.sh checks that every
# script which needs the line has it, character for character.
#
# The bash 3.2 cases use $LIBRARIAN_BASH32, or /bin/bash when it is 3.2 (macOS), and skip
# without one, unless LIBRARIAN_BASH32_REQUIRED=1.
#
# Pure bash + coreutils; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=tests/lib/bash32.sh
. "$SCRIPT_DIR/lib/bash32.sh"
# shellcheck source=tests/lib/command-errexit-forms.sh
. "$SCRIPT_DIR/lib/command-errexit-forms.sh"

test_suite "command under set -e on bash 3.2 (#1950)"

WORKDIR="$(command mktemp -d)"
trap 'command rm -rf "${WORKDIR:?}"' EXIT

GUARD="$(command grep -F '] || command() {' "$SCRIPT_DIR/../plugins/workflow/scripts/worktree-rm.sh")"

# run_form <bash> <guard line or ""> <body>
# Runs the body under `set -e`. Sets OUT to its output, which ends in CARRIED-ON if the
# script got past the body, and RC to its exit code.
run_form() {
    command printf '%s\n' 'set -euo pipefail' "$2" "$3" 'echo CARRIED-ON' >"$WORKDIR/form.sh"
    RC=0
    OUT="$("$1" "$WORKDIR/form.sh" 2>/dev/null)" || RC=$?
}

# check_untested_failures <bash> — with the guard, an untested failure still ends the script.
check_untested_failures() {
    local body
    for body in 'command false' 'f() { command false; echo PAST; }; f' 'command cd /no/such/dir'; do
        run_form "$1" "$GUARD" "$body"
        assert_equals "1:" "$RC:$OUT" "the script ends with the failure: $body"
    done
}

# check_same_behavior <bash> — the guard changes nothing else about `command`.
check_same_behavior() {
    run_form "$1" "$GUARD" 'command sh -c "exit 7" || echo "rc=$?"'
    assert_contains "$OUT" "rc=7" "the exit code is kept"
    run_form "$1" "$GUARD" 'command printf -v x %s set; echo "x=$x"'
    assert_contains "$OUT" "x=set" "command printf -v sets the variable"
    run_form "$1" "$GUARD" 'command read -r x <<<"set"; echo "x=$x"'
    assert_contains "$OUT" "x=set" "command read sets the variable"
    run_form "$1" "$GUARD" 'command -v sh; command -v no_such_tool || echo "rc=$?"'
    assert_contains "$OUT" "/sh"$'\n'"rc=1" "command -v finds a tool, and fails for a missing one"
    run_form "$1" "$GUARD" 'command cd / && pwd'
    assert_contains "$OUT" "/"$'\n'"CARRIED-ON" "command cd changes directory"
    run_form "$1" "$GUARD" 'uname() { echo FUNCTION; }; command uname'
    assert_contains "$OUT" "CARRIED-ON" "command finds the tool"
    assert_not_contains "$OUT" "FUNCTION" "command still skips a function of that name"
    run_form "$1" "$GUARD" 'X=set command sh -c "echo x=\$X"; echo in | command cat'
    assert_contains "$OUT" "x=set"$'\n'"in" "variables and stdin reach the tool"
}

test_guard_found() {
    assert_equals 1 "$(command grep -c . <<<"$GUARD" || true)" "worktree-rm.sh has one guard line"
}

# The control. If an unsafe form carries on without the guard, this bash does not have the
# defect and the cases below prove nothing.
test_bash32_has_the_defect() {
    local form
    need_bash32 || return 0
    for form in "${COMMAND_UNSAFE_FORMS[@]}"; do
        run_form "$BASH32" "" "$form"
        assert_not_contains "$OUT" "CARRIED-ON" "ends the script: $form"
    done
    for form in "${COMMAND_SAFE_FORMS[@]}"; do
        run_form "$BASH32" "" "$form"
        assert_contains "$OUT" "CARRIED-ON" "carries on: $form"
    done
}

test_bash32_guard_carries_on() {
    local form
    need_bash32 || return 0
    for form in "${COMMAND_UNSAFE_FORMS[@]}" "${COMMAND_SAFE_FORMS[@]}"; do
        run_form "$BASH32" "$GUARD" "$form"
        assert_contains "$OUT" "CARRIED-ON" "carries on with the guard: $form"
    done
    run_form "$BASH32" "$GUARD" '(command false || echo REACHED)'
    assert_contains "$OUT" "REACHED" "the || branch runs inside ( )"
}

test_bash32_untested_failures() {
    need_bash32 || return 0
    check_untested_failures "$BASH32"
}

test_bash32_same_behavior() {
    need_bash32 || return 0
    check_same_behavior "$BASH32"
}

test_this_bash() {
    local form
    for form in "${COMMAND_UNSAFE_FORMS[@]}" "${COMMAND_SAFE_FORMS[@]}"; do
        run_form "$BASH" "$GUARD" "$form"
        assert_contains "$OUT" "CARRIED-ON" "carries on: $form"
    done
    check_untested_failures "$BASH"
    check_same_behavior "$BASH"
}

# The guard line defines nothing on bash 5, so define its function here. Without this, a
# broken function passes wherever there is no bash 3.2.
test_function_on_this_bash() {
    local GUARD="${GUARD#*'|| '}"
    run_form "$BASH" "$GUARD" 'type -t command'
    assert_contains "$OUT" "function" "the function is defined"
    check_untested_failures "$BASH"
    check_same_behavior "$BASH"
}

# The forms that the gate reports in every file. Each one fails under the guard.
test_what_the_guard_breaks() {
    local GUARD="${GUARD#*'|| '}"
    run_form "$BASH" "$GUARD" 'command export A=set; echo "a=${A-}"'
    assert_contains "$OUT" "a="$'\n' "command export sets nothing in the script"
    run_form "$BASH" "$GUARD" 'cd /; command -- cd /tmp; pwd'
    assert_contains "$OUT" "/"$'\n'"CARRIED-ON" "command -- cd stays where it was"
    run_form "$BASH" "$GUARD" "command sleep 5.$$ >/dev/null & sleep 0.2; kill -KILL \$!; sleep 0.2
        ps -eo args | command grep '^sleep 5[.]$$\$' || true"
    assert_contains "$OUT" "sleep 5.$$" "the tool outlives a kill of \$!"
}

# Under the guard, $! of `command x &` is a wrapper, and `command kill` takes long enough
# for the watcher it signals to be gone. bounded_run must leave no sleep, and must return
# to a `set -e` caller, in spite of both.
test_bash32_bounded_run() {
    local copy secs count
    need_bash32 || return 0
    secs="23.$$" # so that a sleep left by another run is not counted
    count="ps -eo ppid,args | command grep '^ *[0-9]* sleep 23[.]$$\$' | command sed 's/.*/LEFT/' || true"
    run_form "$BASH32" "$GUARD" "sleep $secs & sleep 0.2; $count; kill \$!"
    assert_contains "$OUT" "LEFT" "a sleep that is left is found (control)"
    for copy in bin plugins/workflow/scripts; do
        run_form "$BASH32" "$GUARD" ". '$SCRIPT_DIR/../$copy/bounded-run.sh'
            for i in 1 2 3 4 5 6 7 8 9 10; do bounded_run $secs true; done
            sleep 0.2; $count"
        assert_contains "$OUT" "CARRIED-ON" "$copy: bounded_run returns"
        assert_not_contains "$OUT" "LEFT" "$copy: no sleep is left"
        run_form "$BASH32" "$GUARD" ". '$SCRIPT_DIR/../$copy/bounded-run.sh'
            bounded_run 0.3 sleep $secs || echo rc=\$?
            bounded_run 0.3 sh -c 'trap \"\" TERM; exec sleep $secs' || echo rc=\$?
            sleep 0.2; $count"
        assert_equals "rc=124"$'\n'"rc=124"$'\n'"CARRIED-ON" "$OUT" \
            "$copy: a tool past the bound is stopped, also one that ignores TERM"
    done
}

test_new_bash_keeps_the_builtin() {
    if [ "${BASH_VERSINFO[0]}" -lt 5 ]; then
        skip_test "this bash is older than 5"
        return 0
    fi
    run_form "$BASH" "$GUARD" 'type -t command'
    assert_contains "$OUT" "builtin" "bash 5 does not define the function"
}

test_macos_job_requires_bash32() {
    local job step
    job="$(command awk '/^  [a-z]/ { on = ($1 == "bsd-probe:") } on' "$SCRIPT_DIR/../.github/workflows/ci.yml")"
    step='          LIBRARIAN_BASH32_REQUIRED: "1"
        run: bash tests/validate-command-errexit.sh'
    assert_contains "$job" "$step" "the macOS job runs this suite and sets it"
}

run_test test_guard_found "the guard line is found in a shipped script"
run_test test_bash32_has_the_defect "bash 3.2: the unsafe forms end the script, the safe ones do not (control)"
run_test test_bash32_guard_carries_on "bash 3.2: with the guard, every form carries on"
run_test test_bash32_untested_failures "bash 3.2: with the guard, an untested failure still ends the script"
run_test test_bash32_same_behavior "bash 3.2: the guard changes nothing else about command"
run_test test_this_bash "the bash running this suite behaves the same with the guard"
run_test test_function_on_this_bash "the guard's function behaves the same on the bash running this suite"
run_test test_what_the_guard_breaks "the guard's function breaks the forms that the gate reports in every file"
run_test test_bash32_bounded_run "bash 3.2: under the guard, bounded_run returns and leaves no sleep"
run_test test_new_bash_keeps_the_builtin "bash 5 keeps the builtin"
run_test test_macos_job_requires_bash32 "the macOS job cannot skip the bash 3.2 cases"

generate_report
