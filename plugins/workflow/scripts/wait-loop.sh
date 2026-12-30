# shellcheck shell=bash
# wait-loop — the ONE poll loop every bounded waiter shares (#1433, part of
# #1246). Sourced, not executed, by wait-merged.sh, wait-container.sh,
# wait-http.sh and wait-cmd.sh.
#
# Agents kept hand-rolling `until …; do sleep N; done`, and every hand-rolled
# loop got the same two things wrong: a probe that could not be READ (a CLI
# error, garbage output, a missing field, an auth refusal) was read as "not
# ready yet", and nothing bounded the wait. ci-wait-gitlab.sh (#1432) fixed that
# for one forge; this file is its loop with the probe made pluggable, so the
# four waiters cannot drift apart on the contract below.
#
# A waiter sets WL_NAME and WL_USAGE, parses its own flags into the WL_* knobs,
# defines `probe`, then calls `wl_main`. `probe` runs in a subshell each poll and
# prints `key=value` lines: `result=pass|fail|pending` and `detail=<one line>`.
# Any probe that cannot read its answer exits 3 (wl_die_tool) — the loop re-raises
# it. It never prints result=pending for an answer it could not read.
#
# Ceiling, one of two modes:
#   timeout mode (WL_LEVEL empty) — WL_TIMEOUT seconds of wall clock. Still
#     pending at the ceiling is exit 9. Never exit 8: a readiness wait has no
#     human checkpoint.
#   level mode (WL_LEVEL set) — ci-wait-timeout.sh decides, exactly as
#     ci-wait.sh / ci-wait-gitlab.sh do: continue / extend (L3-L4) / checkpoint
#     (exit 8, L1-L2) / stop (exit 9). WL_CARRIED_MIN / WL_EXT_USED resume one.
#
# Env: LIBRARIAN_WAIT_PROBE_TIMEOUT — seconds per probe call (default 30).
#
# Stdout (read bare, worktree-safe-recipes.md Pattern 1):
#   result=pass|fail|pending  polls=N  detail=<last probe detail>
#   timeout mode: elapsed_s=N ceiling_s=N
#   level mode:   verdict=… elapsed_min=N extensions_used=K ceiling_min=N
# Stderr: `<name>: <detail>` once per CHANGE of detail.
#
# Exit codes (ci-wait.sh's): 0 pass  1 fail  2 usage  3 tool error (NEVER
# pending)  8 checkpoint (level mode, L1-L2)  9 still pending at the ceiling.
#
# bash-3.2 clean, BSD-clean, coreutils via `command`.

WL_NAME="${WL_NAME:-wait}"
WL_USAGE="${WL_USAGE:-}"
WL_TIMEOUT="300"
WL_INTERVAL="5"
WL_LEVEL=""
WL_CARRIED_MIN="0"
WL_EXT_USED="0"
WL_WORK=""
# wl_on_exit — runs from the loop's EXIT trap, after WL_WORK is gone. A waiter
# that must print something on EVERY way out (exit 3 included) redefines it.
wl_on_exit() { :; }
# shellcheck source=./librarian-config-env.sh
. "$WL_DIR/librarian-config-env.sh" || exit 3
# Per-probe-call bound (seconds): a CLI that hangs is a tool error, exit 3.
WL_PROBE_TIMEOUT="${LIBRARIAN_WAIT_PROBE_TIMEOUT:-30}"

# shellcheck source=./bounded-run.sh
. "$WL_DIR/bounded-run.sh"

wl_die_usage() {
    command printf '%s: %s\n%s\n' "$WL_NAME" "$1" "$WL_USAGE" >&2
    exit 2
}

# wl_die_tool MSG — exit 3. Every unreadable answer ends here, never at pending.
wl_die_tool() {
    command printf '%s: %s\n' "$WL_NAME" "$1" >&2
    exit 3
}

wl_is_nonneg_int() {
    case "$1" in
        '' | *[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

wl_is_pos_int() { wl_is_nonneg_int "$1" && [ "$1" -gt 0 ]; }

# wl_val KEY TEXT — the value of a `key=value` line. Pure bash.
wl_val() {
    local line
    while IFS= read -r line; do
        case "$line" in
            "$1="*)
                command printf '%s' "${line#"$1"=}"
                return 0
                ;;
        esac
    done <<EOF
$2
EOF
    return 1
}

# wl_in_list CODE LIST — CODE is one of the comma-separated LIST.
wl_in_list() {
    case ",$2," in
        *",$1,"*) return 0 ;;
        *) return 1 ;;
    esac
}

# wl_check_codes FLAG LIST — LIST is a comma list of integers, else exit 2.
wl_check_codes() {
    local rest="$2" c
    [ -n "$rest" ] || wl_die_usage "$1 needs a value"
    while [ -n "$rest" ]; do
        c="${rest%%,*}"
        wl_is_nonneg_int "$c" || wl_die_usage "$1 must be a comma list of integers, got '$2'"
        case "$rest" in *,*) rest="${rest#*,}" ;; *) rest="" ;; esac
    done
}

# wl_python_reducer FILE — fail loud (exit 3) unless FILE can run under
# python3 >= 3.11. Parsing JSON in bash is the bug these waiters replace.
wl_python_reducer() {
    [ -f "$1" ] || wl_die_tool "missing $1 — the plugin install is incomplete"
    command -v python3 >/dev/null 2>&1 ||
        wl_die_tool "python3 not found; this waiter parses JSON with Python 3.11+ (macOS: brew install python@3.11)"
    python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null ||
        wl_die_tool "python3 is older than 3.11; refusing to guess at the JSON (macOS: brew install python@3.11)"
}

# wl_capture OUT ERR CMD… — CMD with stdout and stderr in SEPARATE files, so a
# CLI's stderr warning never reaches the text a parser reads (#1424's shape).
# `exec`, because bounded_run signals the pid it backgrounded: without it that
# pid is this function's subshell, and a timed-out CMD would outlive the TERM and
# keep running after the waiter reported a tool error. Only ever run it through
# bounded_run, which backgrounds it.
wl_capture() {
    local out="$1" err="$2"
    shift 2
    { :; } >"$out.ran" || exit 1
    exec "$@" >"$out" 2>"$err"
}

# wl_bounded SECS OUT ERR CMD… — one bounded probe call (SECS is normally
# $WL_PROBE_TIMEOUT). Returns CMD's own exit
# status; a hang past SECS is exit 3 here (a probe that gave no answer is not
# "pending"). bounded_run's own relay carries nothing the caller needs.
wl_bounded() {
    local secs="$1" rc=0
    shift
    command rm -f "$1.ran"
    bounded_run "$secs" wl_capture "$@" >/dev/null 2>&1 || rc=$?
    [ "$rc" -ne 124 ] || wl_die_tool "$3 gave no answer within ${secs}s"
    # bounded_run fails with a status of its own (2) when it cannot start the
    # command, and that must not be read as the command's exit code.
    [ -e "$1.ran" ] || wl_die_tool "$3 was never run (bounded_run exit $rc; is TMPDIR full or unwritable?)"
    return "$rc"
}

# wl_validate — the shared knobs. Call after the waiter's own parse.
wl_validate() {
    wl_is_pos_int "$WL_PROBE_TIMEOUT" || wl_die_usage "LIBRARIAN_WAIT_PROBE_TIMEOUT must be a positive integer, got '$WL_PROBE_TIMEOUT'"
    local hrc=0 decision
    wl_is_nonneg_int "$WL_INTERVAL" || wl_die_usage "--interval must be a non-negative integer, got '$WL_INTERVAL'"
    # 10# strips leading zeros, here and below: `$(( ))` reads 09 as bad octal, and dying there
    # exits 1, which the contract says means "the thing failed".
    WL_INTERVAL="$((10#$WL_INTERVAL))"
    WL_PROBE_TIMEOUT="$((10#$WL_PROBE_TIMEOUT))"
    if [ -n "$WL_LEVEL" ]; then
        wl_is_nonneg_int "$WL_CARRIED_MIN" || wl_die_usage "--elapsed-min must be a non-negative integer, got '$WL_CARRIED_MIN'"
        wl_is_nonneg_int "$WL_EXT_USED" || wl_die_usage "--extensions-used must be a non-negative integer, got '$WL_EXT_USED'"
        WL_CARRIED_MIN="$((10#$WL_CARRIED_MIN))"
        WL_EXT_USED="$((10#$WL_EXT_USED))"
        # Ask the helper once up front: it owns the --level and env rules, and a
        # bad value must be refused even when the first poll would pass.
        decision="$("$WL_DIR/ci-wait-timeout.sh" check --elapsed-min 0 --level "$WL_LEVEL" 2>&1)" || hrc=$?
        [ "$hrc" -ne 2 ] || wl_die_usage "$decision"
        [ "$hrc" -eq 0 ] || wl_die_tool "ci-wait-timeout.sh failed (exit $hrc): $decision"
    else
        wl_is_pos_int "$WL_TIMEOUT" || wl_die_usage "--timeout must be a positive integer (seconds), got '$WL_TIMEOUT'"
        WL_TIMEOUT="$((10#$WL_TIMEOUT))"
    fi
    bounded_run_available ||
        wl_die_tool "cannot bound probe calls on this host (bounded_run unavailable)"
}

wl_emit() {
    command printf 'result=%s\npolls=%s\ndetail=%s\n' "$1" "$wl_polls" "$wl_detail"
    if [ -n "$WL_LEVEL" ]; then
        command printf 'verdict=%s\nelapsed_min=%s\nextensions_used=%s\nceiling_min=%s\n' \
            "$wl_verdict" "$wl_elapsed_min" "$WL_EXT_USED" "$wl_ceiling"
    else
        command printf 'elapsed_s=%s\nceiling_s=%s\n' "$wl_elapsed_s" "$WL_TIMEOUT"
    fi
}

# wl_level_decide — ask ci-wait-timeout.sh; exits on checkpoint/stop.
wl_level_decide() {
    local hrc=0 decision new_ext
    decision="$("$WL_DIR/ci-wait-timeout.sh" check --elapsed-min "$wl_elapsed_min" \
        --level "$WL_LEVEL" --extensions-used "$WL_EXT_USED" 2>&1)" || hrc=$?
    if [ "$hrc" -ne 0 ]; then
        command printf '%s: ci-wait-timeout.sh refused (exit %s):\n%s\n' "$WL_NAME" "$hrc" "$decision" >&2
        [ "$hrc" -eq 2 ] && exit 2
        exit 3
    fi
    wl_verdict="$(wl_val verdict "$decision" || true)"
    wl_ceiling="$(wl_val ceiling_min "$decision" || true)"
    new_ext="$(wl_val extensions_used "$decision" || true)"
    case "$wl_verdict" in
        continue) ;;
        extend)
            wl_is_nonneg_int "$new_ext" || wl_die_tool "extend without a numeric extensions_used: $decision"
            WL_EXT_USED="$new_ext"
            ;;
        checkpoint)
            wl_emit pending
            exit 8
            ;;
        stop)
            wl_emit pending
            exit 9
            ;;
        *) wl_die_tool "unknown verdict from ci-wait-timeout.sh: $decision" ;;
    esac
}

# wl_main — poll `probe` until pass / fail / tool error / ceiling.
wl_main() {
    local start now polled state nap last_detail=""
    WL_WORK="$(command mktemp -d 2>/dev/null)" || wl_die_tool "mktemp failed"
    # shellcheck disable=SC2064  # expand WL_WORK now: it is fixed for the run
    trap "command rm -rf '$WL_WORK'; wl_on_exit" EXIT
    start="$(command date +%s)"
    wl_polls=0
    wl_detail="-"
    wl_verdict="-"
    wl_ceiling="-"
    wl_elapsed_s=0
    wl_elapsed_min="$WL_CARRIED_MIN"
    while :; do
        wl_polls=$((wl_polls + 1))
        # A `$( )` swallows an `exit` inside it, so probe's exit 3 is re-raised here.
        polled="$(probe)" || exit 3
        state="$(wl_val result "$polled")" || wl_die_tool "probe printed no result"
        wl_detail="$(wl_val detail "$polled" || true)"
        [ -n "$wl_detail" ] || wl_detail="-"
        if [ "$wl_detail" != "$last_detail" ]; then
            command printf '%s: %s\n' "$WL_NAME" "$wl_detail" >&2
            last_detail="$wl_detail"
        fi
        now="$(command date +%s)"
        wl_elapsed_s=$((now - start))
        wl_elapsed_min=$((WL_CARRIED_MIN + wl_elapsed_s / 60))
        case "$state" in
            pass)
                wl_emit pass
                exit 0
                ;;
            fail)
                wl_emit fail
                exit 1
                ;;
            pending) ;;
            *) wl_die_tool "probe printed an unknown result: $state" ;;
        esac
        nap="$WL_INTERVAL"
        if [ -n "$WL_LEVEL" ]; then
            wl_level_decide
        else
            if [ "$wl_elapsed_s" -ge "$WL_TIMEOUT" ]; then
                wl_emit pending
                exit 9
            fi
            # Never sleep past the ceiling: the last poll lands ON it.
            [ "$nap" -le $((WL_TIMEOUT - wl_elapsed_s)) ] || nap=$((WL_TIMEOUT - wl_elapsed_s))
        fi
        command sleep "$nap"
    done
}
