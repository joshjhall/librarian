#!/usr/bin/env bash
# wait-cmd — bounded wait on a command whose EXIT CODE says ready / not yet /
# failed (#1433, part of #1246). The poll loop, the ceiling and the exit
# contract are wait-loop.sh's; this file owns only the probe.
#
# The generic waiter for a readiness check none of the typed waiters cover. The
# caller names which exit codes mean what, so an exit code nobody mapped — a
# crash, a usage error, a missing binary — is a tool error, never "not yet".
# That is the bug a hand-rolled `until cmd; do sleep; done` has: every non-zero
# reads as pending until the ceiling.
#
# Usage:
#   wait-cmd.sh --done CODES --pending CODES [--fail CODES]
#               [--timeout S] [--interval S] [--probe-timeout S] --cmd PROG [ARG...]
#
#   --done / --pending  required comma lists of exit codes 0-255
#   --fail              exit codes that end the wait as a failure
#   --probe-timeout     seconds per run of the command (overrides
#                       LIBRARIAN_WAIT_PROBE_TIMEOUT, default 30)
#   --cmd               MUST be last: everything after it is the argv, run
#                       directly — never through a shell, never eval'd. A shell
#                       given -c (`--cmd sh -c '…'`, `--cmd bash -ec …`) is
#                       refused as a usage error: that is a shell string by
#                       another name. Write a script and pass its path instead.
#                       This catches the common spelling only (not `env sh -c`,
#                       nor other shells): it is a nudge, not a security boundary.
#                       wait-cmd runs whatever program it is given.
#   One code in two lists is exit 2.
#
# Each poll runs the argv: a --done code is pass, --pending pending, --fail
# fail; any other exit code is a tool error (exit 3) naming the code and the
# last line of the command's stderr. PROG not found or not executable, or a run
# past the probe bound, is exit 3 too. detail is `exit N`.
#
# Known limit: bounded_run reports a run past the bound as exit 124, so a
# command that itself exits 124 is read as a hang (exit 3). Mapping 124 could
# never take effect, so it is refused as a usage error.
#
# Stdout / stderr / exit codes: wait-loop.sh's (0 pass, 1 fail, 2 usage,
# 3 tool error, 9 still pending at --timeout).
#
# bash-3.2 clean, BSD-clean, coreutils via `command`.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

WL_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
WL_NAME="wait-cmd"
WL_USAGE="Usage: wait-cmd.sh --done CODES --pending CODES [--fail CODES]
         [--timeout S] [--interval S] [--probe-timeout S] --cmd PROG [ARG...]"
# shellcheck source=./wait-loop.sh
. "$WL_DIR/wait-loop.sh"

DONE=""
PENDING=""
FAIL=""
HAVE_DONE=0
HAVE_PENDING=0
HAVE_CMD=0
PROG=""
ARGS=()

need() { [ "$2" -ge 2 ] || wl_die_usage "$1 needs a value"; }

# check_exit_codes FLAG LIST — integers (wl_check_codes), each 0-255.
check_exit_codes() {
    local rest="$2" c
    wl_check_codes "$1" "$2"
    while [ -n "$rest" ]; do
        c="${rest%%,*}"
        [ "${#c}" -le 3 ] && [ "$c" -le 255 ] ||
            wl_die_usage "$1 codes must be exit codes 0-255, got '$c'"
        [ "$((10#$c))" -ne 124 ] ||
            wl_die_usage "$1 cannot map 124: it is how a run past the probe bound is reported"
        case "$rest" in *,*) rest="${rest#*,}" ;; *) rest="" ;; esac
    done
}

# in_codes RC LIST — RC (no leading zeros) is in LIST (which may carry them).
in_codes() {
    local rest="$2" c
    [ -n "$rest" ] || return 1
    while [ -n "$rest" ]; do
        c="${rest%%,*}"
        [ "$((10#$c))" -ne "$1" ] || return 0
        case "$rest" in *,*) rest="${rest#*,}" ;; *) rest="" ;; esac
    done
    return 1
}

# no_overlap NAME_A LIST_A NAME_B LIST_B — no exit code in both lists.
no_overlap() {
    local rest="$2" c
    [ -n "$2" ] && [ -n "$4" ] || return 0
    while [ -n "$rest" ]; do
        c="${rest%%,*}"
        ! in_codes "$((10#$c))" "$4" || wl_die_usage "exit code $((10#$c)) is in both $1 and $3"
        case "$rest" in *,*) rest="${rest#*,}" ;; *) rest="" ;; esac
    done
}

while [ $# -gt 0 ]; do
    case "$1" in
        --done)
            need "$1" $#
            DONE="$2"
            HAVE_DONE=1
            check_exit_codes --done "$DONE"
            shift 2
            ;;
        --pending)
            need "$1" $#
            PENDING="$2"
            HAVE_PENDING=1
            check_exit_codes --pending "$PENDING"
            shift 2
            ;;
        --fail)
            need "$1" $#
            FAIL="$2"
            check_exit_codes --fail "$FAIL"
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
        --probe-timeout)
            need "$1" $#
            wl_is_pos_int "$2" || wl_die_usage "--probe-timeout must be a positive integer (seconds), got '$2'"
            WL_PROBE_TIMEOUT="$2"
            shift 2
            ;;
        --cmd)
            HAVE_CMD=1
            shift
            [ $# -gt 0 ] || wl_die_usage "--cmd needs a program (and must be the last flag)"
            PROG="$1"
            shift
            ARGS=("$@")
            break
            ;;
        -h | --help)
            command printf '%s\n' "$WL_USAGE"
            exit 0
            ;;
        *) wl_die_usage "unknown argument: $1 (the command goes after --cmd, which must be last)" ;;
    esac
done

[ "$HAVE_DONE" -eq 1 ] || wl_die_usage "--done is required"
[ "$HAVE_PENDING" -eq 1 ] || wl_die_usage "--pending is required"
[ "$HAVE_CMD" -eq 1 ] || wl_die_usage "--cmd PROG [ARG...] is required, and must be last"
[ -n "$PROG" ] || wl_die_usage "--cmd program is empty"
no_overlap --done "$DONE" --pending "$PENDING"
no_overlap --done "$DONE" --fail "$FAIL"
no_overlap --pending "$PENDING" --fail "$FAIL"

# A shell handed -c is a shell string by another name: refuse it.
case "${PROG##*/}" in
    sh | bash | zsh | dash | ksh)
        # Only the shell's own options: they end at the script path, and what
        # follows is the script's. An option that takes a value skips it.
        skip=0
        for a in ${ARGS[@]+"${ARGS[@]}"}; do
            if [ "$skip" = 1 ]; then
                skip=0
                continue
            fi
            case "$a" in
                --rcfile | --init-file) skip=1 ;;
                --) break ;;
                --*) ;;
                -*c*)
                    wl_die_usage "refusing '${PROG##*/} $a': a shell string is not a command. Put it in a script and pass the script's path"
                    ;;
                [-+]*[oO]) skip=1 ;;
                [-+]*) ;;
                *) break ;;
            esac
        done
        ;;
esac
wl_validate

probe() {
    local out="$WL_WORK/cmd.out" err="$WL_WORK/cmd.err" rc=0 exe last
    # Resolve to an executable FILE, so the argv can never reach a function or
    # builtin of this script (`--cmd wl_main` would otherwise run one).
    case "$PROG" in
        */*) exe="$PROG" ;;
        *) exe="$(type -P "$PROG" 2>/dev/null || true)" ;;
    esac
    [ -n "$exe" ] && [ -f "$exe" ] && [ -x "$exe" ] ||
        wl_die_tool "command not found or not executable: $PROG"
    wl_bounded "$WL_PROBE_TIMEOUT" "$out" "$err" "$exe" ${ARGS[@]+"${ARGS[@]}"} || rc=$?
    if in_codes "$rc" "$DONE"; then
        command printf 'result=pass\ndetail=exit %s\n' "$rc"
    elif in_codes "$rc" "$PENDING"; then
        command printf 'result=pending\ndetail=exit %s\n' "$rc"
    elif in_codes "$rc" "$FAIL"; then
        command printf 'result=fail\ndetail=exit %s\n' "$rc"
    else
        last="$(command tail -n 1 "$err")"
        wl_die_tool "$PROG exited $rc, which no --done/--pending/--fail list maps (stderr: ${last:-none})"
    fi
}

wl_main
