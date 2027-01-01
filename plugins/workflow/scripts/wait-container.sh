#!/usr/bin/env bash
# wait-container — wait, bounded, until one or more docker containers report
# HEALTHY (#1433, part of #1246).
#
# The hand-rolled `until docker inspect … | grep -q healthy; do sleep 5; done`
# reads every failure to ask as "not healthy yet": a stopped daemon, a
# permission error, a container that exited, a missing healthcheck. It then
# waits forever, or passes on "running" when the service inside is not up.
# This waiter polls through wait-loop.sh, which bounds the run and every call.
# It parses nothing itself: each container's raw `docker inspect` output goes
# to container-health.py, which is unit tested.
#
# Usage:
#   wait-container.sh NAME... [--incus INSTANCE] [--allow-no-healthcheck]
#                     [--timeout S] [--interval S]
#
#   NAME        a docker container name or id ([A-Za-z0-9_.-], leading alnum).
#   --incus I   run docker inside incus instance I: `incus exec I -- docker …`.
#   --allow-no-healthcheck
#               accept `running` as ready for a container that defines no
#               healthcheck. Without it such a container is exit 3: running is
#               not ready, and guessing that it is would be a false pass.
#   --timeout S wall-clock ceiling in seconds (default 300).
#   --interval S seconds between polls (default 5).
#
# Per poll, per container: healthy -> pass; starting, created, restarting, or
# not created yet (docker says "No such object/container") -> pending;
# unhealthy, exited, dead, paused, removing -> fail. Combined: any fail -> fail,
# else any pending -> pending, else pass.
#
# Stdout (wait-loop.sh): result= polls= detail=<name:status[/health],...>
#   elapsed_s= ceiling_s=
# Exit: 0 all healthy  1 one failed  2 usage  3 tool error (docker/incus
#   non-zero for any reason but "not created yet", a hang, unparseable output,
#   a missing field, no healthcheck without the flag)  9 pending at ceiling.
#
# bash-3.2 clean, BSD-clean, coreutils via `command`; python3 >= 3.11.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

WL_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
WL_NAME=wait-container
WL_USAGE="Usage: wait-container.sh NAME... [--incus INSTANCE] [--allow-no-healthcheck]
                         [--timeout S] [--interval S]"
# shellcheck source=./wait-loop.sh
. "$WL_DIR/wait-loop.sh"

REDUCER="$WL_DIR/container-health.py"
NAMES=()
INCUS=""
INCUS_SET=0
ALLOW_NO_HC=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --incus)
            [ "$#" -ge 2 ] || wl_die_usage "--incus needs a value"
            INCUS="$2"
            INCUS_SET=1
            shift 2
            ;;
        --allow-no-healthcheck)
            ALLOW_NO_HC=1
            shift
            ;;
        --timeout)
            [ "$#" -ge 2 ] || wl_die_usage "--timeout needs a value"
            WL_TIMEOUT="$2"
            shift 2
            ;;
        --interval)
            [ "$#" -ge 2 ] || wl_die_usage "--interval needs a value"
            WL_INTERVAL="$2"
            shift 2
            ;;
        -h | --help)
            command printf '%s\n' "$WL_USAGE"
            exit 0
            ;;
        -*) wl_die_usage "unknown flag: $1" ;;
        *)
            case "$1" in
                [A-Za-z0-9]*) ;;
                *) wl_die_usage "bad container name '$1' (must start with a letter or digit)" ;;
            esac
            case "$1" in
                *[!A-Za-z0-9_.-]*) wl_die_usage "bad container name '$1' (allowed: A-Z a-z 0-9 _ . -)" ;;
            esac
            NAMES+=("$1")
            shift
            ;;
    esac
done

[ "${#NAMES[@]}" -gt 0 ] || wl_die_usage "at least one container NAME is required"
if [ "$INCUS_SET" -eq 1 ]; then
    case "$INCUS" in
        '') wl_die_usage "--incus needs a non-empty instance name" ;;
        -*) wl_die_usage "bad incus instance '$INCUS' (leading '-')" ;;
        *[!A-Za-z0-9_.:-]*) wl_die_usage "bad incus instance '$INCUS'" ;;
    esac
fi
wl_validate
wl_python_reducer "$REDUCER"

# probe_one I NAME — print `result=…` and `detail=…` for one container.
probe_one() {
    local i="$1" name="$2" out err rc=0 msg
    out="$WL_WORK/inspect.$i.out"
    err="$WL_WORK/inspect.$i.err"
    if [ "$INCUS_SET" -eq 1 ]; then
        wl_bounded "$WL_PROBE_TIMEOUT" "$out" "$err" \
            incus exec "$INCUS" -- docker inspect --type container "$name" || rc=$?
    else
        wl_bounded "$WL_PROBE_TIMEOUT" "$out" "$err" \
            docker inspect --type container "$name" || rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
        msg="$(command cat "$err" 2>/dev/null || true)"
        # Either capitalisation: the wording is docker's, and was not measured
        # here (no docker on the authoring host).
        case "$msg" in
            *[Nn]"o such object"* | *[Nn]"o such container"*)
                command printf 'result=pending\ndetail=%s:absent\n' "$name"
                return 0
                ;;
        esac
        [ -n "$msg" ] || msg="(no stderr)"
        wl_die_tool "docker inspect $name exited $rc: $msg"
    fi
    rc=0
    if [ "$ALLOW_NO_HC" -eq 1 ]; then
        python3 -I "$REDUCER" state --allow-no-healthcheck "$out" 2>"$err" || rc=$?
    else
        python3 -I "$REDUCER" state "$out" 2>"$err" || rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
        msg="$(command cat "$err" 2>/dev/null || true)"
        wl_die_tool "cannot read docker inspect for $name (reducer exit $rc): $msg"
    fi
}

probe() {
    local i=0 name polled r d any_fail=0 any_pending=0 details=""
    for name in "${NAMES[@]}"; do
        i=$((i + 1))
        polled="$(probe_one "$i" "$name")" || exit 3
        r="$(wl_val result "$polled")" || wl_die_tool "no result for $name"
        d="$(wl_val detail "$polled" || true)"
        case "$r" in
            fail) any_fail=1 ;;
            pending) any_pending=1 ;;
            pass) ;;
            *) wl_die_tool "unknown result for $name: $r" ;;
        esac
        details="${details:+$details,}${d:-$name}"
    done
    if [ "$any_fail" -eq 1 ]; then
        r=fail
    elif [ "$any_pending" -eq 1 ]; then
        r=pending
    else
        r=pass
    fi
    command printf 'result=%s\ndetail=%s\n' "$r" "$details"
}

wl_main
