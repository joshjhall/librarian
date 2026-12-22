# shellcheck shell=bash
# 40-http.sh — wait-http.sh (#1433). Sourced by tests/validate-waiters.sh.
#
# curl is served by the shared PATH stub, keyed on the waiter's exact argv
# (`curl -q -g -sS -o /dev/null -w %{http_code} --max-time 10 URL`), with the raw
# stdout / stderr / exit code a real curl gives. Every case runs in timeout mode
# (--timeout 1 --interval 1) so a pending answer reaches exit 9 in ~1 s — which
# is also what lets the mutation fragment tell a tool error (3) from a mutant
# that reads it as pending (9).

WH_URL="http://localhost:8080/health"
WH_ARGV="curl -q -g -sS -o /dev/null -w %{http_code} --max-time 10 $WH_URL"

# wh_fx CONTENT [SUFFIX] — the curl answer for this file's URL.
wh_fx() { wfx "$WH_ARGV" "$1" "${2:-}"; }

# wh_run ARGS… — wait-http.sh on $WH_URL, fast ceiling.
wh_run() { run_waiter wait-http.sh "$WH_URL" --timeout 1 --interval 1 "$@"; }

test_wait_http_pass() {
    new_case
    wh_fx 200
    wh_run
    assert_exit 0 "$RC" "200 is ready: $ERR"
    assert_equals pass "$(val result)" "result=pass"
    assert_equals "status 200" "$(val detail)" "detail names the status"
}

test_wait_http_status_set() {
    new_case
    wh_fx 204
    wh_run --status 200,204
    assert_exit 0 "$RC" "204 is in --status 200,204: $ERR"
    assert_equals "status 204" "$(val detail)" "detail names 204"
}

test_wait_http_fail_status() {
    new_case
    wh_fx 500
    wh_run --fail-status 500,502
    assert_exit 1 "$RC" "500 is in --fail-status: $ERR"
    assert_equals fail "$(val result)" "result=fail"
}

test_wait_http_not_ready_forever() {
    new_case
    wh_fx 503
    WF_FAST_CLOCK=1 wh_run
    assert_exit 9 "$RC" "503 (up, not ready) until the ceiling: $ERR"
    assert_equals pending "$(val result)" "result=pending"
    assert_equals "status 503" "$(val detail)" "detail names 503"
}

test_wait_http_refused_forever() {
    new_case
    wh_fx 000
    wh_fx 7 .rc
    wh_fx 'curl: (7) Failed to connect to localhost port 8080' .err
    WF_FAST_CLOCK=1 wh_run
    assert_exit 9 "$RC" "connection refused is not-up-yet: $ERR"
    assert_contains "$(val detail)" "refused" "detail names the refusal"
}

test_wait_http_not_answering_yet() {
    local rc why msg
    for rc in 28 52 56; do
        case "$rc" in
            28) why="request timed out" ;;
            52) why="empty reply" ;;
            56) why="connection reset" ;;
        esac
        new_case
        wh_fx 000
        wh_fx "$rc" .rc
        wh_fx "curl: ($rc) $why" .err
        WF_FAST_CLOCK=1 wh_run
        assert_exit 9 "$RC" "curl $rc is not-ready-yet: $ERR"
        assert_contains "$(val detail)" "$why" "detail names curl $rc"
    done
    # A proxy whose backend is not listening yet drops the TLS handshake.
    for msg in 'TLS connect error: error:0A000126:SSL routines::unexpected eof while reading' \
        'Recv failure: Connection reset by peer' 'OpenSSL SSL_connect: SSL_ERROR_SYSCALL'; do
        new_case
        wh_fx 000
        wh_fx 35 .rc
        wh_fx "curl: (35) $msg" .err
        WF_FAST_CLOCK=1 wh_run
        assert_exit 9 "$RC" "a dropped handshake is not-ready-yet: $ERR"
        assert_contains "$(val detail)" "TLS handshake dropped" "detail names the drop"
    done
}

test_wait_http_missing_curl() {
    local p
    new_case
    p="$(wf_path_without)" # never includes curl
    WF_PATH="$p" wh_run
    assert_exit 3 "$RC" "no curl on PATH -> 3: $ERR"
    assert_contains "$ERR" "curl exited 127" "the missing CLI is what failed"
    assert_equals "" "$OUT" "no result block without curl"
}

test_wait_http_auth_code_can_be_listed() {
    new_case
    wh_fx 401
    wh_run --status 401
    assert_exit 0 "$RC" "a listed 401 is ready: $ERR"
    wh_run --fail-status 401
    assert_exit 1 "$RC" "a 401 in --fail-status is a failure: $ERR"
}

test_wait_http_never_prints_the_url() {
    local url="https://user:s3cret@localhost/h?token=s3cret" # gitleaks:allow (fake credential the test asserts is never printed)
    new_case
    wfx "${WH_ARGV%"$WH_URL"}$url" 401
    run_waiter wait-http.sh "$url" --timeout 1
    assert_exit 3 "$RC" "401 is a tool error"
    assert_not_contains "$ERR" "s3cret" "the refusal does not print the URL"
    run_waiter wait-http.sh "$url" "$url"
    assert_exit 2 "$RC" "two URLs"
    assert_not_contains "$ERR" "s3cret" "a usage error does not print the URL"
}

test_wait_http_default_request_timeout_fits_the_bound() {
    new_case
    wfx "${WH_ARGV/--max-time 10/--max-time 4}" 200
    PROBE=5 wh_run
    assert_exit 0 "$RC" "the default max-time drops below a 5 s probe bound: $ERR"
    wfx "${WH_ARGV/--max-time 10/--max-time 8}" 200
    PROBE=09 wh_run
    assert_exit 0 "$RC" "a 09 bound is nine, not bad octal (exit 1): $ERR"
    wfx "${WH_ARGV/--max-time 10/--max-time 3}" 204
    wh_run --request-timeout 3 --status 204
    assert_exit 0 "$RC" "an explicit --request-timeout reaches curl: $ERR"
    PROBE=1 wh_run
    assert_exit 2 "$RC" "a 1 s bound leaves no room for a request"
}

test_wait_http_not_ready_then_ready() {
    new_case
    wh_fx 503 .1
    wh_fx 200 .2
    wh_fx 503
    wh_run --timeout 20 --interval 0
    assert_exit 0 "$RC" "503 then 200 on the 2nd poll: $ERR"
    assert_equals 2 "$(val polls)" "passed on poll 2"
}

# The stub's exit code is per-argv, not per-call, so a refused-then-up server
# needs its own curl: call 1 is curl 7, call 2 answers 200. It checks its argv
# the way the stub does, so an unexpected call still cannot pass.
test_wait_http_refused_then_ready() {
    new_case
    local bin="$WF_FX/bin"
    command mkdir -p "$bin"
    command cat >"$bin/curl" <<CURL
#!/usr/bin/env bash
line="curl \$*"
if [ "\$line" != "$WH_ARGV" ]; then echo "unexpected: \$line" >&2; exit 99; fi
n=\$(( \$(cat "$WF_FX/n" 2>/dev/null || echo 0) + 1 ))
echo "\$n" >"$WF_FX/n"
if [ "\$n" -eq 1 ]; then echo 'curl: (7) Failed to connect to localhost port 8080' >&2; printf 000; exit 7; fi
printf 200
CURL
    command chmod +x "$bin/curl"
    RC=0
    # shellcheck disable=SC2034  # OUT is read by the sandbox's val()
    OUT="$(PATH="$bin:$PATH" LIBRARIAN_WAIT_PROBE_TIMEOUT=15 \
        bash "$WAITERS/wait-http.sh" "$WH_URL" --timeout 20 --interval 0 2>"$WF_FX/stderr")" || RC=$?
    ERR="$(command cat "$WF_FX/stderr")"
    assert_exit 0 "$RC" "refused, then 200 on the 2nd call: $ERR"
    assert_equals 2 "$(val polls)" "passed on poll 2"
    assert_contains "$ERR" "refused" "the refused poll was reported"
}

test_wait_http_usage() {
    new_case
    run_waiter wait-http.sh --timeout 1
    assert_exit 2 "$RC" "no URL"
    run_waiter wait-http.sh ftp://example.com/x --timeout 1
    assert_exit 2 "$RC" "ftp:// is not http(s)"
    run_waiter wait-http.sh "" --timeout 1
    assert_exit 2 "$RC" "an empty URL (failed substitution)"
    wh_run --status ""
    assert_exit 2 "$RC" "an empty --status is not an opt-out"
    wh_run --status 99
    assert_exit 2 "$RC" "99 is not an HTTP code"
    wh_run --status 200,abc
    assert_exit 2 "$RC" "non-integer code"
    wh_run --status 200,503 --fail-status 503
    assert_exit 2 "$RC" "503 in both lists"
    wh_run --request-timeout 0
    assert_exit 2 "$RC" "--request-timeout 0"
    wh_run --request-timeout 15
    assert_exit 2 "$RC" "a request allowed to outlast the 15 s probe bound would read as a hang"
    assert_contains "$ERR" "LIBRARIAN_WAIT_PROBE_TIMEOUT" "the refusal names the bound"
    wh_run --status
    assert_exit 2 "$RC" "--status without a value"
    assert_output_empty "$(command cat "$WF_FX/calls")" "usage errors never call curl"
}

# wait_http_tool_error_cases EXPECT — every exit-3 case. The mutation fragment
# calls it with 9: under a loop that reads a tool error as pending, each case
# must instead reach the ceiling.
wait_http_tool_error_cases() {
    local expect="$1"

    new_case
    wh_fx 000
    wh_fx 6 .rc
    wh_fx 'curl: (6) Could not resolve host: localhost' .err
    wh_run
    assert_exit "$expect" "$RC" "curl 6 (DNS) is a tool error: $ERR"
    [ "$expect" != 3 ] || assert_contains "$ERR" "Could not resolve host" "curl's stderr is relayed"

    new_case
    wh_fx 000
    wh_fx 35 .rc
    wh_fx 'curl: (35) TLS connect error: error:0A00010B:SSL routines::wrong version number' .err
    wh_run
    assert_exit "$expect" "$RC" "curl 35 (TLS) is a tool error: $ERR"

    new_case
    wh_fx '<html>ok</html>'
    wh_run
    assert_exit "$expect" "$RC" "curl 0 with garbage output: $ERR"

    new_case
    wh_fx 000
    wh_run
    assert_exit "$expect" "$RC" "curl 0 with 000: $ERR"

    new_case
    wh_fx ''
    wh_run
    assert_exit "$expect" "$RC" "curl 0 with empty output: $ERR"

    local msg
    for msg in 'CONNECT tunnel failed, response 407' 'Received HTTP code 403 from proxy after CONNECT' \
        'OpenSSL SSL_read: tlsv13 alert certificate required'; do
        new_case
        wh_fx 000
        wh_fx 56 .rc
        wh_fx "curl: (56) $msg" .err
        wh_run
        assert_exit "$expect" "$RC" "a curl 56 that is a refusal is a tool error: $ERR"
    done

    local code
    for code in 401 403 407; do
        new_case
        wh_fx "$code"
        wh_run
        assert_exit "$expect" "$RC" "an auth refusal ($code) is a tool error: $ERR"
    done

    new_case
    wfx "${WH_ARGV/--max-time 10/--max-time 1}" '' .hang
    PROBE=2 wh_run
    assert_exit "$expect" "$RC" "a hung curl is a tool error: $ERR"
}

test_wait_http_tool_errors() { wait_http_tool_error_cases 3; }
