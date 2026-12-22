# shellcheck shell=bash
# The shared poll loop (plugins/workflow/scripts/wait-loop.sh) on its own: the
# contract every waiter inherits, pinned once here against a fake waiter whose
# probe prints whatever the case's fixture says. The per-waiter fragments pin
# each waiter's probe; this one pins what no single probe can — the ceiling,
# the stdout block, and that the loop itself never turns an unreadable probe
# into "pending".
#
# Sourced, not executed: dispatched by tests/validate-waiters.sh.

# fake_waiter — write a waiter whose probe serves $WF_FX/probe (or probe.N for
# the Nth poll) and exits with $WF_FX/probe.rc when present.
fake_waiter() {
    command cat >"$WF_SB/fake-waiter.sh" <<'FAKE'
set -euo pipefail
WL_DIR="${FAKE_WL_DIR:?}"
WL_NAME=fake-waiter
WL_USAGE="Usage: fake-waiter.sh [--timeout S] [--interval S] [--level L] [--elapsed-min N]"
# shellcheck source=/dev/null
. "$WL_DIR/wait-loop.sh"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --timeout) WL_TIMEOUT="$2" ;;
        --interval) WL_INTERVAL="$2" ;;
        --level) WL_LEVEL="$2" ;;
        --elapsed-min) WL_CARRIED_MIN="$2" ;;
        --extensions-used) WL_EXT_USED="$2" ;;
        *) wl_die_usage "unknown '$1'" ;;
    esac
    shift 2
done
wl_validate
probe() {
    local n src
    n="$(command cat "$WF_FX/polls" 2>/dev/null || echo 0)"
    n=$((n + 1))
    echo "$n" >"$WF_FX/polls"
    src="$WF_FX/probe"
    [ ! -e "$src.$n" ] || src="$src.$n"
    command cat "$src"
    [ ! -e "$WF_FX/probe.rc" ] || exit "$(command cat "$WF_FX/probe.rc")"
}
wl_main
FAKE
}

run_fake() {
    RC=0
    OUT="$(FAKE_WL_DIR="$WAITERS" WF_FX="$WF_FX" bash "$WF_SB/fake-waiter.sh" "$@" 2>"$WF_FX/stderr")" || RC=$?
    ERR="$(command cat "$WF_FX/stderr")"
}

probe_says() { command printf '%b' "$1" >"$WF_FX/probe${2:-}"; }

test_loop_pass_block() {
    fake_waiter
    new_case
    probe_says 'result=pass\ndetail=ok'
    run_fake --timeout 1 --interval 1
    assert_exit 0 "$RC" "pass -> 0"
    assert_equals "pass" "$(val result)" "result=pass"
    assert_equals "1" "$(val polls)" "polls=1"
    assert_equals "ok" "$(val detail)" "detail carried"
    assert_equals "1" "$(val ceiling_s)" "ceiling_s echoes --timeout"
    assert_contains "$OUT" "elapsed_s=" "elapsed_s present"
}

test_loop_setup_failures() {
    # Setup that cannot work is a tool error before the first poll, never exit 1.
    local p
    fake_waiter
    new_case
    probe_says 'result=pass\ndetail=ok'
    p="$(wf_path_without sleep)"
    PATH="$p" run_fake --timeout 1 --interval 1
    assert_exit 3 "$RC" "no sleep on PATH -> 3: $ERR"
    assert_contains "$ERR" "cannot bound probe calls" "names the cause"
    assert_equals "" "$OUT" "no result block"
    new_case
    probe_says 'result=pass\ndetail=ok'
    p="$(wf_path_without)"
    command printf '#!%s\nexit 1\n' "$(type -P sh)" >"$p/mktemp"
    PATH="$p" run_fake --timeout 1 --interval 1
    assert_exit 3 "$RC" "mktemp failing -> 3: $ERR"
    assert_contains "$ERR" "mktemp failed" "names the cause"
    assert_equals "" "$OUT" "no result block"
}

test_loop_fail() {
    fake_waiter
    new_case
    probe_says 'result=fail\ndetail=broke'
    run_fake --timeout 1 --interval 1
    assert_exit 1 "$RC" "fail -> 1"
    assert_equals "fail" "$(val result)" "result=fail"
}

test_loop_pending_hits_ceiling_without_oversleeping() {
    fake_waiter
    new_case
    probe_says 'result=pending\ndetail=wait'
    run_fake --timeout 2 --interval 30
    assert_exit 9 "$RC" "pending at the ceiling -> 9"
    assert_equals "pending" "$(val result)" "result=pending"
    # --interval 30 against --timeout 2: the nap is clipped to the ceiling, so
    # this returns in ~2 s, not 30.
    [ "$(val elapsed_s)" -le 15 ] || _fail "slept past the ceiling: elapsed_s=$(val elapsed_s)"
}

test_loop_pending_then_pass() {
    fake_waiter
    new_case
    probe_says 'result=pending\ndetail=wait'
    probe_says 'result=pass\ndetail=ok' .2
    run_fake --timeout 20 --interval 1
    assert_exit 0 "$RC" "pending then pass -> 0"
    assert_equals "2" "$(val polls)" "polls=2"
    assert_contains "$ERR" "fake-waiter: wait" "first detail on stderr"
    assert_contains "$ERR" "fake-waiter: ok" "changed detail on stderr"
}

test_loop_probe_exit_is_tool_error() {
    fake_waiter
    new_case
    probe_says 'result=pending\ndetail=lie'
    echo 3 >"$WF_FX/probe.rc"
    run_fake --timeout 1 --interval 1
    assert_exit 3 "$RC" "a probe that exits non-zero -> 3, even if it printed pending"
}

test_loop_unreadable_probe_is_tool_error() {
    local body
    for body in 'detail=no result line' 'result=maybe\ndetail=x' ''; do
        fake_waiter
        new_case
        probe_says "$body"
        run_fake --timeout 1 --interval 1
        assert_exit 3 "$RC" "probe '$body' -> 3, never pending"
    done
}

test_loop_level_mode() {
    fake_waiter
    new_case
    probe_says 'result=pending\ndetail=wait'
    run_fake --level 3 --elapsed-min 45 --interval 1
    assert_exit 9 "$RC" "level mode: pending at the ceiling -> 9 (stop)"
    assert_equals "stop" "$(val verdict)" "verdict=stop"
    assert_equals "45" "$(val ceiling_min)" "ceiling_min from ci-wait-timeout.sh"
    new_case
    probe_says 'result=pending\ndetail=wait'
    run_fake --level 1 --elapsed-min 15 --interval 1
    assert_exit 8 "$RC" "level mode: L1 checkpoint -> 8"
    assert_equals "checkpoint" "$(val verdict)" "verdict=checkpoint"
}

test_loop_level_mode_repolls() {
    fake_waiter
    new_case
    probe_says 'result=pending\ndetail=wait'
    probe_says 'result=pass\ndetail=ok' .2
    run_fake --level 3 --elapsed-min 15 --interval 0
    assert_exit 0 "$RC" "L3 past a checkpoint extends and polls again: $ERR"
    assert_equals "extend" "$(val verdict)" "verdict=extend"
    assert_equals "1" "$(val extensions_used)" "the granted extension is carried"
    command rm -f "$WF_FX/polls"
    run_fake --level 1 --elapsed-min 0 --interval 0
    assert_exit 0 "$RC" "continue polls again: $ERR"
    assert_equals "continue" "$(val verdict)" "verdict=continue"
    # 30 min is a checkpoint with 1 extension used and not with 2, so the flag
    # must reach the helper for this to continue.
    command rm -f "$WF_FX/polls"
    run_fake --level 1 --elapsed-min 30 --extensions-used 2 --interval 0
    assert_exit 0 "$RC" "--extensions-used 2 is inside the extended window: $ERR"
    command rm -f "$WF_FX/polls"
    run_fake --level 1 --elapsed-min 30 --extensions-used 1 --interval 0
    assert_exit 8 "$RC" "--extensions-used 1 is at its checkpoint: $ERR"
}

# helper_copy — a scripts copy whose ci-wait-timeout.sh answers the up-front
# --elapsed-min 0 check normally, then prints $WF_FX/helper and exits with
# $WF_FX/helper.rc. Prints the dir.
helper_copy() {
    local d="$WF_SB/helper-copy"
    command rm -rf "$d"
    command cp -R "$WAITERS" "$d"
    command cat >"$d/ci-wait-timeout.sh" <<'HELPER'
#!/usr/bin/env bash
case "$*" in *"--elapsed-min 0 "*) [ ! -e "$WF_FX/helper.always" ] && exit 0 ;; esac
cat "$WF_FX/helper"
exit "$(cat "$WF_FX/helper.rc")"
HELPER
    command chmod +x "$d/ci-wait-timeout.sh"
    command printf '%s' "$d"
}

test_loop_unreadable_verdict_is_tool_error() {
    local WAITERS_REAL="$WAITERS" out rc
    # shellcheck disable=SC2034  # WAITERS is read by run_fake (dynamic scope)
    local WAITERS
    WAITERS="$(WAITERS="$WAITERS_REAL" helper_copy)"
    fake_waiter
    while IFS='|' read -r rc out; do
        new_case
        probe_says 'result=pending\ndetail=wait'
        command printf '%b' "$out" >"$WF_FX/helper"
        echo "$rc" >"$WF_FX/helper.rc"
        run_fake --level 3 --elapsed-min 5 --interval 0
        assert_exit 3 "$RC" "helper exit $rc printing '$out' -> 3, never another poll"
        assert_equals "" "$OUT" "no result block"
    done <<'CASES'
1|broken
0|verdict=bogus\n
0|verdict=extend\n
0|
CASES
    new_case
    probe_says 'result=pass\ndetail=ok'
    command printf 'broken' >"$WF_FX/helper"
    echo 1 >"$WF_FX/helper.rc"
    : >"$WF_FX/helper.always"
    run_fake --level 3
    assert_exit 3 "$RC" "a helper that fails the up-front check -> 3"
}

test_loop_leading_zeros_are_decimal() {
    fake_waiter
    new_case
    probe_says 'result=pending\ndetail=wait'
    probe_says 'result=pass\ndetail=ok' .2
    run_fake --timeout 09 --interval 00
    assert_exit 0 "$RC" "--timeout 09 is 9 s, not bad octal (exit 1): $ERR"
    assert_equals "9" "$(val ceiling_s)" "ceiling_s is decimal"
    command rm -f "$WF_FX/polls"
    run_fake --level 3 --elapsed-min 08 --interval 0
    assert_exit 0 "$RC" "--elapsed-min 08 is 8: $ERR"
    assert_equals "8" "$(val elapsed_min)" "elapsed_min is decimal"
}

test_loop_usage_errors() {
    fake_waiter
    new_case
    probe_says 'result=pass'
    run_fake --timeout 0
    assert_exit 2 "$RC" "--timeout 0 -> 2"
    run_fake --timeout x
    assert_exit 2 "$RC" "--timeout x -> 2"
    run_fake --timeout ''
    assert_exit 2 "$RC" "--timeout '' (a failed substitution) -> 2"
    run_fake --interval -1
    assert_exit 2 "$RC" "--interval -1 -> 2"
    run_fake --level 3 --elapsed-min x
    assert_exit 2 "$RC" "--elapsed-min x -> 2"
    run_fake --level 3 --extensions-used -1
    assert_exit 2 "$RC" "--extensions-used -1 -> 2"
    run_fake --level 9
    assert_exit 2 "$RC" "a bad --level -> 2 even though the probe would pass"
    run_fake --level banana
    assert_exit 2 "$RC" "a non-numeric --level -> 2"
    RC=0
    OUT="$(LIBRARIAN_WAIT_PROBE_TIMEOUT=0 FAKE_WL_DIR="$WAITERS" WF_FX="$WF_FX" bash "$WF_SB/fake-waiter.sh" 2>/dev/null)" || RC=$?
    assert_exit 2 "$RC" "LIBRARIAN_WAIT_PROBE_TIMEOUT=0 -> 2"
}
