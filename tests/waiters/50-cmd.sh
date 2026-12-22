# shellcheck shell=bash
# 50-cmd.sh — wait-cmd.sh (#1433). Sourced by tests/validate-waiters.sh.
#
# No stub: the argv is a tiny script written into the case's $WF_FX, so the
# waiter runs a real process and reads its real exit code. Every case runs in
# timeout mode (--timeout 1 --interval 1) so pending reaches exit 9 in ~1 s —
# which is also what lets the mutation fragment tell a tool error (3) from a
# mutant that reads it as pending (9).

# wcmd_script NAME BODY — an executable bash script $WF_FX/NAME.
wcmd_script() {
    command printf '#!/usr/bin/env bash\n%s\n' "$2" >"$WF_FX/$1"
    command chmod +x "$WF_FX/$1"
}

# wcmd_run ARGS… — wait-cmd.sh with a fast ceiling; ARGS end with --cmd ….
wcmd_run() { run_waiter wait-cmd.sh --timeout 1 --interval 1 "$@"; }

test_wait_cmd_done() {
    new_case
    wcmd_script s 'exit 0'
    wcmd_run --done 0 --pending 1 --cmd "$WF_FX/s"
    assert_exit 0 "$RC" "exit 0 is --done: $ERR"
    assert_equals pass "$(val result)" "result=pass"
    assert_equals "exit 0" "$(val detail)" "detail names the code"
}

test_wait_cmd_fail() {
    new_case
    wcmd_script s 'exit 2'
    wcmd_run --done 0 --pending 1 --fail 2 --cmd "$WF_FX/s"
    assert_exit 1 "$RC" "exit 2 is --fail: $ERR"
    assert_equals fail "$(val result)" "result=fail"
}

test_wait_cmd_pending_forever() {
    new_case
    wcmd_script s 'exit 1'
    WF_FAST_CLOCK=1 wcmd_run --done 0 --pending 1 --cmd "$WF_FX/s"
    assert_exit 9 "$RC" "exit 1 until the ceiling: $ERR"
    assert_equals pending "$(val result)" "result=pending"
    assert_equals "exit 1" "$(val detail)" "detail names the code"
}

test_wait_cmd_pending_then_done() {
    new_case
    wcmd_script s "n=\$(( \$(cat '$WF_FX/n' 2>/dev/null || echo 0) + 1 ))
echo \"\$n\" >'$WF_FX/n'
[ \"\$n\" -ge 2 ] && exit 0
exit 1"
    run_waiter wait-cmd.sh --timeout 20 --interval 0 --done 0 --pending 1 --cmd "$WF_FX/s"
    assert_exit 0 "$RC" "pending, then done on poll 2: $ERR"
    assert_equals 2 "$(val polls)" "passed on poll 2"
}

test_wait_cmd_code_lists() {
    new_case
    wcmd_script s 'exit 3'
    wcmd_run --done 0,3 --pending 1,4 --cmd "$WF_FX/s"
    assert_exit 0 "$RC" "3 is in --done 0,3: $ERR"
    new_case
    wcmd_script s 'exit 4'
    wcmd_run --done 0,3 --pending 1,4 --cmd "$WF_FX/s"
    assert_exit 9 "$RC" "4 is in --pending 1,4: $ERR"
    new_case
    wcmd_script s 'exit 7'
    wcmd_run --done 0 --pending 1 --fail 6,7 --cmd "$WF_FX/s"
    assert_exit 1 "$RC" "7 is in --fail 6,7: $ERR"
}

# Everything after --cmd is argv, never parsed — and passed through verbatim.
test_wait_cmd_argv_after_cmd() {
    new_case
    wcmd_script s "printf '%s|' \"\$@\" >'$WF_FX/args'; exit 0"
    wcmd_run --done 0 --pending 1 --cmd "$WF_FX/s" --timeout 'a b' '$(x)'
    assert_exit 0 "$RC" "flags after --cmd are argv: $ERR"
    assert_equals '--timeout|a b|$(x)|' "$(command cat "$WF_FX/args")" "argv reached the command verbatim"

    new_case
    wcmd_script s 'exit 0'
    wcmd_run --pending 1 --cmd "$WF_FX/s" --done 0
    assert_exit 2 "$RC" "--done after --cmd is argv, so --done is missing"

    new_case
    wcmd_script s 'exit 0'
    wcmd_run --done 0 --pending 1 --cmd bash "$WF_FX/s"
    assert_exit 0 "$RC" "a shell running a script path (no -c) is allowed: $ERR"
}

test_wait_cmd_usage() {
    new_case
    wcmd_script s "touch '$WF_FX/ran'; exit 0"
    wcmd_run --pending 1 --cmd "$WF_FX/s"
    assert_exit 2 "$RC" "missing --done"
    wcmd_run --done 0 --cmd "$WF_FX/s"
    assert_exit 2 "$RC" "missing --pending"
    wcmd_run --done 0 --pending 1
    assert_exit 2 "$RC" "missing --cmd"
    wcmd_run --done 0 --pending 1 --cmd
    assert_exit 2 "$RC" "--cmd with no argv"
    wcmd_run --done 0 --pending 1 --cmd ""
    assert_exit 2 "$RC" "--cmd with an empty program"
    wcmd_run --done "" --pending 1 --cmd "$WF_FX/s"
    assert_exit 2 "$RC" "an empty --done is not an opt-out"
    wcmd_run --done 0 --pending 1,0 --cmd "$WF_FX/s"
    assert_exit 2 "$RC" "0 in --done and --pending"
    wcmd_run --done 0,2 --pending 1 --fail 2 --cmd "$WF_FX/s"
    assert_exit 2 "$RC" "2 in --done and --fail"
    wcmd_run --done 0 --pending 1 --fail 01 --cmd "$WF_FX/s"
    assert_exit 2 "$RC" "1 and 01 are the same code"
    wcmd_run --done 256 --pending 1 --cmd "$WF_FX/s"
    assert_exit 2 "$RC" "256 is not an exit code"
    wcmd_run --done 0 --pending 124 --cmd "$WF_FX/s"
    assert_exit 2 "$RC" "124 is the hang sentinel and cannot be mapped"
    wcmd_run --done 0 --pending 1 --probe-timeout 0 --cmd "$WF_FX/s"
    assert_exit 2 "$RC" "--probe-timeout 0"
    wcmd_run --done 0 --pending 1 --cmd sh -c 'exit 0'
    assert_exit 2 "$RC" "sh -c is a shell string by another name"
    assert_contains "$ERR" "shell string" "the refusal says why"
    wcmd_run --done 0 --pending 1 --cmd bash -ec 'exit 0'
    assert_exit 2 "$RC" "bash -ec (combined flag) is refused too"
    wcmd_run --done 0 --pending 1 --cmd bash -o pipefail -c 'exit 0'
    assert_exit 2 "$RC" "-c after an option that takes a value is still refused"
    wcmd_run --done 0 --pending 1 --cmd bash --rcfile x -c 'exit 0'
    assert_exit 2 "$RC" "-c after --rcfile FILE is still refused"
    wcmd_run --done 0 --pending 1 --cmd bash --norc -c 'exit 0'
    assert_exit 2 "$RC" "-c after a plain long option is still refused"
    wcmd_run --done 0 --pending 1 --cmd "$WF_FX/dash" -xc 'exit 0'
    assert_exit 2 "$RC" "a shell is refused by basename, not only by bare name"
    [ ! -e "$WF_FX/ran" ] || _fail "a usage error ran the command"
}

test_wait_cmd_unstartable_bound_is_tool_error() {
    # bounded_run exits 2 itself when its mktemp fails, and 2 is mapped here: it
    # must not be taken for the command's own code. mktemp breaks after poll 1.
    local p list
    for list in "--done 0,2 --pending 1" "--done 0 --pending 1,2"; do
        new_case
        p="$(wf_path_without)"
        command printf '#!%s\n[ ! -e "%s/broken" ] || exit 1\nexec "%s" "$@"\n' \
            "$(type -P sh)" "$WF_FX" "$(type -P mktemp)" >"$p/mktemp"
        wcmd_script s ": >'$WF_FX/broken'; exit 1"
        # shellcheck disable=SC2086  # LIST is flag pairs
        WF_PATH="$p" run_waiter wait-cmd.sh --timeout 5 --interval 0 $list --cmd "$WF_FX/s"
        assert_exit 3 "$RC" "a command that was never run is a tool error ($list): $ERR"
        assert_contains "$ERR" "never run" "names the cause"
    done
}

test_wait_cmd_script_args_are_not_shell_options() {
    new_case
    wcmd_script s '[ "$*" = "-c 3 -check" ]'
    wcmd_run --done 0 --pending 1 --cmd bash -e "$WF_FX/s" -c 3 -check
    assert_exit 0 "$RC" "-c after the script path belongs to the script: $ERR"
}

test_wait_cmd_timeout_kills_the_command() {
    new_case
    wcmd_script s "sleep 2; touch '$WF_FX/survived'"
    wcmd_run --done 0 --pending 1 --probe-timeout 1 --cmd "$WF_FX/s"
    assert_exit 3 "$RC" "a run past the bound is a tool error: $ERR"
    command sleep 2
    [ ! -e "$WF_FX/survived" ] || _fail "the timed-out command kept running after exit 3"
}

# wait_cmd_tool_error_cases EXPECT — every exit-3 case. The mutation fragment
# calls it with 9: under a loop that reads a tool error as pending, each case
# must instead reach the ceiling.
wait_cmd_tool_error_cases() {
    local expect="$1"

    new_case
    wcmd_script s 'echo "warming up" >&2; echo "boom: bad config" >&2; exit 5'
    wcmd_run --done 0 --pending 1 --fail 2 --cmd "$WF_FX/s"
    assert_exit "$expect" "$RC" "an unmapped exit code is a tool error: $ERR"
    if [ "$expect" = 3 ]; then
        assert_contains "$ERR" "exited 5" "names the code"
        assert_contains "$ERR" "boom: bad config" "names stderr's last line"
    fi

    new_case
    wcmd_run --done 0 --pending 1 --cmd "$WF_FX/no-such-program" x
    assert_exit "$expect" "$RC" "a missing program is a tool error: $ERR"
    new_case
    wcmd_run --done 0 --pending 1 --cmd no-such-program-1433
    assert_exit "$expect" "$RC" "a missing program on PATH is a tool error: $ERR"

    # A function of the waiter itself, with its likely exit code mapped to done:
    # only the resolve-to-a-file guard makes this a tool error.
    new_case
    wcmd_run --done 0 --pending 1 --cmd wl_is_pos_int 5
    assert_exit "$expect" "$RC" "--cmd never runs a shell function: $ERR"

    new_case
    wcmd_script s 'exit 0'
    command chmod -x "$WF_FX/s"
    wcmd_run --done 0 --pending 1 --cmd "$WF_FX/s"
    assert_exit "$expect" "$RC" "a file without the execute bit is a tool error: $ERR"
    [ "$expect" != 3 ] || assert_contains "$ERR" "not executable" "names the cause"

    new_case
    wcmd_script s 'exec sleep 5'
    wcmd_run --done 0 --pending 1 --probe-timeout 1 --cmd "$WF_FX/s"
    assert_exit "$expect" "$RC" "a hung command is a tool error: $ERR"
}

test_wait_cmd_tool_errors() { wait_cmd_tool_error_cases 3; }
