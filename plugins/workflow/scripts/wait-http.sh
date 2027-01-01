#!/usr/bin/env bash
# wait-http — bounded wait for an HTTP endpoint to answer with a ready status
# (#1433, part of #1246). The poll loop, the ceiling and the exit contract are
# wait-loop.sh's; this file owns only the probe.
#
# Agents hand-rolled `until curl -sf URL; do sleep 2; done`, which waits
# forever and reads EVERY curl failure as "not up yet" — a typo'd host (DNS), a
# bad certificate, or a malformed URL spins until someone notices. Here only the
# failures that mean "the server is not answering YET" are pending; the rest is
# a tool error, exit 3.
#
# Usage:
#   wait-http.sh URL [--status CODES] [--fail-status CODES]
#                [--request-timeout S] [--timeout S] [--interval S]
#
#   URL               must start http:// or https://
#   --status          comma list of ready codes (default 200)
#   --fail-status     comma list of codes that end the wait as a failure
#   --request-timeout curl --max-time per request, seconds (default 10)
#   --timeout         wall-clock ceiling, seconds (default 300)
#   --interval        seconds between polls (default 5)
#   CODES are 3-digit HTTP codes 100-599; one code in both lists is exit 2.
#
# Each poll: `curl -q -g -sS -o /dev/null -w '%{http_code}' --max-time RT URL`
# (-q, first: ignore ~/.curlrc, whose `insecure` or `location` would change the
# verdict; -g: [] and {} in the URL are literal, not curl's glob syntax).
#   a --status code              pass
#   a --fail-status code         fail
#   401 / 403 / 407              tool error (waiting never fixes a refusal)
#   any other code               pending (`status NNN`: the server is up, not ready)
#   curl 7 / 28 / 52 / 56        pending (refused, timed out, empty reply, reset),
#                                except a 56 that is a proxy's 401/403/407 or a
#                                TLS alert: tool error
#   curl 35 on a dropped         pending: a proxy whose backend is not up yet
#   connection (EOF, reset)      closes the socket mid-handshake
# No message prints the URL: it can carry credentials.
#   any other curl exit (DNS 6, any other TLS 35, 60, bad URL 3, …), or rc 0 with output
#   that is not a 3-digit code (or is 000)   tool error, exit 3
#
# Stdout / stderr / exit codes: wait-loop.sh's (0 pass, 1 fail, 2 usage,
# 3 tool error, 9 still pending at --timeout). Env:
# LIBRARIAN_WAIT_PROBE_TIMEOUT bounds each curl call (default 30 s).
#
# bash-3.2 clean, BSD-clean, coreutils via `command`. `curl` is called by name
# so a test can stub it on PATH.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

WL_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
WL_NAME="wait-http"
WL_USAGE="Usage: wait-http.sh URL [--status CODES] [--fail-status CODES]
         [--request-timeout S] [--timeout S] [--interval S]"
# shellcheck source=./wait-loop.sh
. "$WL_DIR/wait-loop.sh"

URL=""
STATUS="200"
FAIL_STATUS=""
REQUEST_TIMEOUT="10"
REQUEST_TIMEOUT_SET=0

# need FLAG ARGC — a flag's value must be present (an empty one is caught by
# the per-flag check: an explicitly passed empty value is a usage error).
need() { [ "$2" -ge 2 ] || wl_die_usage "$1 needs a value"; }

# check_http_codes FLAG LIST — integers (wl_check_codes), each 100-599.
check_http_codes() {
    local rest="$2" c
    wl_check_codes "$1" "$2"
    while [ -n "$rest" ]; do
        c="${rest%%,*}"
        case "$c" in
            [1-5][0-9][0-9]) ;;
            *) wl_die_usage "$1 codes must be 3-digit HTTP codes 100-599, got '$c'" ;;
        esac
        case "$rest" in *,*) rest="${rest#*,}" ;; *) rest="" ;; esac
    done
}

while [ $# -gt 0 ]; do
    case "$1" in
        --status)
            need "$1" $#
            STATUS="$2"
            check_http_codes --status "$STATUS"
            shift 2
            ;;
        --fail-status)
            need "$1" $#
            FAIL_STATUS="$2"
            check_http_codes --fail-status "$FAIL_STATUS"
            shift 2
            ;;
        --request-timeout)
            need "$1" $#
            REQUEST_TIMEOUT="$2"
            REQUEST_TIMEOUT_SET=1
            shift 2
            ;;
        --timeout)
            need "$1" $#
            WL_TIMEOUT="$2"
            shift 2
            ;;
        --interval)
            need "$1" $#
            WL_INTERVAL="$2"
            shift 2
            ;;
        -h | --help)
            command printf '%s\n' "$WL_USAGE"
            exit 0
            ;;
        -*) wl_die_usage "unknown flag: $1" ;;
        *)
            [ -z "$URL" ] || wl_die_usage "one URL only"
            URL="$1"
            [ -n "$URL" ] || wl_die_usage "URL is empty"
            shift
            ;;
    esac
done

[ -n "$URL" ] || wl_die_usage "URL is required"
case "$URL" in
    http://?* | https://?*) ;;
    *) wl_die_usage "URL must start http:// or https://" ;;
esac
wl_is_pos_int "$REQUEST_TIMEOUT" ||
    wl_die_usage "--request-timeout must be a positive integer (seconds), got '$REQUEST_TIMEOUT'"
if [ -n "$FAIL_STATUS" ]; then
    rest="$FAIL_STATUS"
    while [ -n "$rest" ]; do
        c="${rest%%,*}"
        ! wl_in_list "$c" "$STATUS" || wl_die_usage "code $c is in both --status and --fail-status"
        case "$rest" in *,*) rest="${rest#*,}" ;; *) rest="" ;; esac
    done
fi
wl_validate
# A request allowed to outlast the probe bound would be killed as a hang (exit
# 3) when it is only a slow server (curl 28, pending).
# The unset default is lowered to fit; an explicit value is refused, not changed.
if [ "$REQUEST_TIMEOUT" -ge "$WL_PROBE_TIMEOUT" ]; then
    [ "$REQUEST_TIMEOUT_SET" = 0 ] ||
        wl_die_usage "--request-timeout ($REQUEST_TIMEOUT) must be below LIBRARIAN_WAIT_PROBE_TIMEOUT ($WL_PROBE_TIMEOUT)"
    REQUEST_TIMEOUT=$((WL_PROBE_TIMEOUT - 1))
    # curl reads --max-time 0 as "no limit".
    [ "$REQUEST_TIMEOUT" -gt 0 ] ||
        wl_die_usage "LIBRARIAN_WAIT_PROBE_TIMEOUT must be at least 2 for wait-http, got '$WL_PROBE_TIMEOUT'"
fi

probe() {
    local out="$WL_WORK/curl.out" err="$WL_WORK/curl.err" rc=0 code msg why
    wl_bounded "$WL_PROBE_TIMEOUT" "$out" "$err" \
        curl -q -g -sS -o /dev/null -w '%{http_code}' --max-time "$REQUEST_TIMEOUT" "$URL" || rc=$?
    code="$(command cat "$out")"
    msg="$(command tr '\n' ' ' <"$err")"
    # The curl failures that mean "nothing is answering YET".
    why=""
    case "$rc" in
        0) ;;
        7) why="connection refused" ;;
        28) why="request timed out" ;;
        52) why="empty reply from server" ;;
        56)
            # 56 is any receive failure, a refusal included.
            case "$msg" in
                *CONNECT*40[137]* | *40[137]*CONNECT* | *alert*) wl_die_tool "curl exited 56: $msg" ;;
            esac
            why="connection reset"
            ;;
        35)
            # MEASURED (curl + OpenSSL 3): a dropped handshake says "unexpected
            # eof" or "Connection reset by peer"; a plain-HTTP port says "wrong
            # version number". SSL_ERROR_SYSCALL is OpenSSL 1.1's and LibreSSL's
            # wording for the drop.
            case "$msg" in
                *"unexpected eof"* | *"reset by peer"* | *SSL_ERROR_SYSCALL*) why="TLS handshake dropped" ;;
                *) wl_die_tool "curl exited 35: ${msg:-no stderr}" ;;
            esac
            ;;
        *) wl_die_tool "curl exited $rc: ${msg:-no stderr}" ;;
    esac
    if [ -n "$why" ]; then
        command printf 'result=pending\ndetail=%s (curl %s)\n' "$why" "$rc"
        return 0
    fi
    case "$code" in
        000) wl_die_tool "curl exited 0 but reported no HTTP status (000)" ;;
        [0-9][0-9][0-9]) ;;
        *) wl_die_tool "curl exited 0 with unparseable status '$code'" ;;
    esac
    if wl_in_list "$code" "$STATUS"; then
        command printf 'result=pass\ndetail=status %s\n' "$code"
    elif [ -n "$FAIL_STATUS" ] && wl_in_list "$code" "$FAIL_STATUS"; then
        command printf 'result=fail\ndetail=status %s\n' "$code"
    else
        # An auth refusal never becomes ready by waiting: a tool error, like
        # every waiter's, unless the caller listed the code.
        case "$code" in
            401 | 403 | 407) wl_die_tool "the server refused the request (status $code): an auth error is not 'not ready yet'; list it in --status or --fail-status to accept it" ;;
        esac
        command printf 'result=pending\ndetail=status %s\n' "$code"
    fi
}

wl_main
