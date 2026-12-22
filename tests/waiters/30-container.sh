# shellcheck shell=bash
# wait-container.sh (plugins/workflow/scripts): wait until docker containers
# report healthy. Every case serves RAW `docker inspect` output through the
# sandbox stub, so container-health.py's parse is exercised end to end; the
# reducer's own state table lives in tests/python/test_container_health.py.
# This file pins the CLI contract: exit codes, the per-container combine, the
# "not created yet" pending path, the incus argv, and that every unreadable
# answer is exit 3, never pending.
#
# Sourced, not executed: dispatched by tests/validate-waiters.sh.

WC_ARGV="docker inspect --type container"
WC_FAST="--timeout 1 --interval 1"

# wc_inspect NAME STATUS [HEALTH] — raw `docker inspect` output for one
# container, in Docker Engine API's ContainerInspect shape. HEALTH omitted
# means no healthcheck defined (no Health key).
wc_inspect() {
    local health=""
    [ -z "${3:-}" ] || health=",\"Health\":{\"Status\":\"$3\",\"FailingStreak\":0,\"Log\":[]}"
    command printf '[{"Id":"%s","Name":"/%s","State":{"Status":"%s","Running":%s,"Paused":false,"Restarting":false,"OOMKilled":false,"Dead":false,"Pid":1,"ExitCode":0,"Error":"","StartedAt":"2026-12-21T10:00:00Z","FinishedAt":"0001-01-01T00:00:00Z"%s}}]' \
        "0123456789abcdef" "$1" "$2" "$([ "$2" = running ] && echo true || echo false)" "$health"
}

# wc_run ARGS… — run the waiter with the fast ceiling. Word-splits WC_FAST.
wc_run() {
    # WC_FAST first, so a case can override it: the last flag wins.
    # shellcheck disable=SC2086  # WC_FAST is two flag pairs
    run_waiter wait-container.sh $WC_FAST "$@"
}

test_wait_container_healthy() {
    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web running healthy)"
    wc_run web
    assert_exit 0 "$RC" "healthy is exit 0 ($ERR)"
    assert_equals pass "$(val result)" "result=pass"
    assert_equals "web:running/healthy" "$(val detail)" "detail names the container"
}

test_wait_container_stderr_warning_is_not_parsed() {
    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web running healthy)"
    wfx "$WC_ARGV web" 'WARNING: Error loading config file' .err
    wc_run web
    assert_exit 0 "$RC" "a warning beside good output still passes ($ERR)"
}

test_wait_container_two_healthy() {
    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web running healthy)"
    wfx "$WC_ARGV db" "$(wc_inspect db running healthy)"
    wc_run web db
    assert_exit 0 "$RC" "both healthy is exit 0 ($ERR)"
    assert_equals "web:running/healthy,db:running/healthy" "$(val detail)" "detail joins both"
}

test_wait_container_unhealthy() {
    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web running healthy)"
    wfx "$WC_ARGV db" "$(wc_inspect db running unhealthy)"
    wc_run web db
    assert_exit 1 "$RC" "one unhealthy is exit 1 ($ERR)"
    assert_equals fail "$(val result)" "result=fail"
    assert_contains "$(val detail)" "db:running/unhealthy" "detail names the unhealthy one"
}

test_wait_container_combine_order() {
    # The container that is not ready comes FIRST: the last one must not win.
    # shellcheck disable=SC2034  # read by run_waiter (dynamic scope)
    local WF_FAST_CLOCK=1
    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web running starting)"
    wfx "$WC_ARGV db" "$(wc_inspect db running healthy)"
    wc_run web db
    assert_exit 9 "$RC" "starting then healthy is still pending ($ERR)"
    assert_equals pending "$(val result)" "result=pending"
    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web running unhealthy)"
    wfx "$WC_ARGV db" "$(wc_inspect db running healthy)"
    wc_run web db
    assert_exit 1 "$RC" "unhealthy then healthy is a failure ($ERR)"
    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web exited)"
    wfx "$WC_ARGV db" "$(wc_inspect db running starting)"
    wc_run web db
    assert_exit 1 "$RC" "a failure beats a later pending ($ERR)"
}
test_wait_container_exited() {
    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web exited)"
    wc_run web
    assert_exit 1 "$RC" "exited is exit 1 ($ERR)"
    assert_equals "web:exited" "$(val detail)" "detail says exited"
}

test_wait_container_fail_beats_pending() {
    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web running starting)"
    wfx "$WC_ARGV db" "$(wc_inspect db exited)"
    wc_run web db
    assert_exit 1 "$RC" "a failure beats pending ($ERR)"
}

test_wait_container_starting() {
    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web running starting)"
    WF_FAST_CLOCK=1 wc_run web
    assert_exit 9 "$RC" "starting at the ceiling is exit 9 ($ERR)"
    assert_equals pending "$(val result)" "result=pending"
}

test_wait_container_not_created_yet() {
    new_case
    wfx "$WC_ARGV web" 1 .rc
    wfx "$WC_ARGV web" 'Error: No such object: web' .err
    WF_FAST_CLOCK=1 wc_run web
    assert_exit 9 "$RC" "not created yet is pending, exit 9 ($ERR)"
    assert_equals "web:absent" "$(val detail)" "detail says absent"
    new_case
    wfx "$WC_ARGV web" 1 .rc
    wfx "$WC_ARGV web" 'Error response from daemon: No such container: web' .err
    WF_FAST_CLOCK=1 wc_run web
    assert_exit 9 "$RC" "the other 'No such container' wording is pending too ($ERR)"
    new_case
    wfx "$WC_ARGV web" 1 .rc
    wfx "$WC_ARGV web" 'error: no such object: web' .err
    WF_FAST_CLOCK=1 wc_run web
    assert_exit 9 "$RC" "a lowercase 'no such object' is pending too ($ERR)"
    wfx "$WC_ARGV web" 'error: no such container: web' .err
    WF_FAST_CLOCK=1 wc_run web
    assert_exit 9 "$RC" "a lowercase 'no such container' is pending too ($ERR)"
}

test_wait_container_missing_cli() {
    # A CLI that is not installed must not read as "not created yet".
    local p
    new_case
    p="$(wf_path_without docker)"
    WF_PATH="$p" wc_run web
    assert_exit 3 "$RC" "no docker on PATH -> 3: $ERR"
    assert_contains "$ERR" "exited 127" "the missing CLI is what failed"
    assert_contains "$ERR" "docker: " "the shell names docker"
    assert_equals "" "$OUT" "no result block without docker"
    WF_PATH="$p" wc_run web --incus box
    assert_exit 3 "$RC" "no incus on PATH -> 3: $ERR"
    assert_contains "$ERR" "exited 127" "the missing CLI is what failed"
    assert_contains "$ERR" "incus: " "the shell names incus"
    assert_equals "" "$OUT" "no result block without incus"
}

test_wait_container_becomes_healthy() {
    # A roomy ceiling: it returns on poll 2 at once, and a loaded box must not
    # reach the ceiling before that poll.
    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web running starting)"
    wfx "$WC_ARGV web" "$(wc_inspect web running healthy)" .2
    wc_run web --timeout 20 --interval 0
    assert_exit 0 "$RC" "starting then healthy is exit 0 ($ERR)"
    assert_equals 2 "$(val polls)" "passed on the second poll"
}

test_wait_container_allow_no_healthcheck() {
    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web running)"
    wc_run web --allow-no-healthcheck
    assert_exit 0 "$RC" "--allow-no-healthcheck accepts running ($ERR)"
    assert_equals "web:running" "$(val detail)" "detail has no health"
}

test_wait_container_incus() {
    new_case
    wfx "incus exec box -- $WC_ARGV web" "$(wc_inspect web running healthy)"
    wc_run web --incus box
    assert_exit 0 "$RC" "incus path is exit 0 ($ERR)"
    assert_contains "$(command cat "$WF_FX/calls")" "incus exec box -- $WC_ARGV web" "docker ran inside the instance"
}

test_wait_container_usage() {
    local args
    for args in "" "-web" "_web" ".web" "we/b" "--incus" "web --incus=box" "web --timeout 0" "web --bogus"; do
        new_case
        # shellcheck disable=SC2086  # each case is a word list
        run_waiter wait-container.sh $args
        assert_exit 2 "$RC" "usage: '$args' is exit 2 ($ERR)"
    done
    new_case
    run_waiter wait-container.sh web --incus ""
    assert_exit 2 "$RC" "empty --incus is exit 2 ($ERR)"
    run_waiter wait-container.sh web --incus --project=x
    assert_exit 2 "$RC" "an --incus value incus would read as an option is exit 2 ($ERR)"
    run_waiter wait-container.sh web --incus "a b"
    assert_exit 2 "$RC" "a space in the instance name is exit 2 ($ERR)"
    assert_equals "" "$(command cat "$WF_FX/calls")" "a bad instance name calls no CLI"
    new_case
    run_waiter wait-container.sh "web;rm" --incus box
    assert_exit 2 "$RC" "a name with ';' is exit 2 ($ERR)"
    assert_equals "" "$(command cat "$WF_FX/calls")" "usage errors call no CLI"
}

# Exit-3 cases whose 3 comes from container-health.py.
wait_container_reducer_error_cases() {
    local expect="$1"
    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web running)"
    wc_run web
    assert_exit "$expect" "$RC" "no healthcheck without the flag ($ERR)"
    [ "$expect" != 3 ] || assert_contains "$ERR" "has no healthcheck; pass --allow-no-healthcheck" "names the flag"

    new_case
    wfx "$WC_ARGV web" "not json at all"
    wc_run web
    assert_exit "$expect" "$RC" "unparseable inspect output ($ERR)"

    new_case
    wfx "$WC_ARGV web" '[{"Id":"0123","Name":"/web","State":{"Running":true,"Health":{"Status":"healthy","FailingStreak":0,"Log":[]}}}]'
    wc_run web
    assert_exit "$expect" "$RC" "missing State.Status ($ERR)"
    [ "$expect" != 3 ] || assert_contains "$ERR" "missing field 'Status'" "names the field"
}

# Every exit-3 case (the mutation fragment replays these expecting 9).
wait_container_tool_error_cases() {
    local expect="$1"
    new_case
    wfx "$WC_ARGV web" 1 .rc
    wfx "$WC_ARGV web" 'Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?' .err
    wc_run web
    assert_exit "$expect" "$RC" "daemon down ($ERR)"
    [ "$expect" != 3 ] || assert_contains "$ERR" "Cannot connect to the Docker daemon" "relays docker's stderr"

    new_case
    wfx "$WC_ARGV web" 1 .rc
    wfx "$WC_ARGV web" 'permission denied while trying to connect to the Docker daemon socket at unix:///var/run/docker.sock' .err
    wc_run web
    assert_exit "$expect" "$RC" "permission denied ($ERR)"

    new_case
    wfx "incus exec gone -- $WC_ARGV web" 1 .rc
    wfx "incus exec gone -- $WC_ARGV web" 'Error: Instance not found' .err
    wc_run web --incus gone
    assert_exit "$expect" "$RC" "incus instance missing ($ERR)"

    new_case
    wfx "$WC_ARGV web" "$(wc_inspect web running healthy)"
    wfx "$WC_ARGV db" '' .hang
    PROBE=1 wc_run web db
    assert_exit "$expect" "$RC" "a hung docker call ($ERR)"

    wait_container_reducer_error_cases "$expect"
}

test_wait_container_tool_errors() { wait_container_tool_error_cases 3; }
