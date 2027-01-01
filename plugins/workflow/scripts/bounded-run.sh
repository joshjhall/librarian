#!/usr/bin/env bash
# bounded_run — run a command under a wall-clock bound WITHOUT GNU coreutils.
#
# ┌──────────────────────────────────────────────────────────────────────────┐
# │ DUPLICATE OF bin/bounded-run.sh — KEEP THE FUNCTION BODIES IDENTICAL.    │
# │ The plugin installs standalone (a user gets plugins/workflow/ without    │
# │ the repo's bin/), so it cannot source the repo-level copy. Editing one   │
# │ without the other is caught by tests/lint-bounded-run-sync.sh.          │
# └──────────────────────────────────────────────────────────────────────────┘
#
# Sourced, not executed. Provides one function, `bounded_run`, with `timeout(1)`
# semantics on every host this repo targets — including base macOS, which ships
# no `timeout` and no `gtimeout` unless the user installed coreutils.
#
# WHY THIS EXISTS (#543). Callers used to write:
#
#     if command -v timeout >/dev/null 2>&1; then timeout N cmd; else cmd; fi
#
# which drops the bound on exactly the host most likely to need it: a bare macOS
# box with `uv` installed but no coreutils. The guard evaporated in the scenario
# it was written for. The other spelling — give up and skip when `timeout` is
# absent — is safe but costs the feature outright.
#
# The classic shell watchdog needs neither: background the command, background a
# killer that sleeps and then signals it, and race them.
#
# Exit status matches `timeout(1)`: the command's own status normally, or 124
# when the bound fired. 124 is reported from a MARKER FILE rather than inferred
# from the 128+SIGTERM wait status, because a command may legitimately die of
# SIGTERM from elsewhere and the two cases call for different handling.
#
# SIX non-obvious details, each of which broke a draft of this:
#
#   1. The watcher subshell MUST have stdout redirected away from the caller's.
#      When bounded_run is used inside a command substitution — `out="$(bounded_run
#      …)"` — the substitution does not return until every process holding the
#      pipe's write end has closed it. The watcher's `sleep` inherits that pipe,
#      so without the redirect a FAST command still blocks the caller for the
#      full bound. The bound would appear to work while making everything slow.
#
#   2. TERM then KILL, not KILL alone: a signal-handling child gets to clean up,
#      and a child that ignores TERM still cannot survive. Without the KILL
#      escalation the bound is advisory.
#
#   3. Killing the watcher does NOT kill the `sleep` it is blocked in. That
#      sleep was orphaned to live out its remaining seconds, and note (5) now
#      reaps it, along with the 2s escalation sleep on the timeout path. An
#      orphan held no descriptors once (1) was in place, which is why the
#      redirect in (1) is load-bearing rather than cosmetic.
#
#   4. THE BOUND MUST COVER THE CAPTURE, NOT ONLY THE PROCESS (#961). Note (1)
#      closes the WATCHER's hold on the caller's stdout, and says nothing about
#      the SUBJECT's descendants — which is the hole. `"$@" &` used to inherit
#      the caller's stdout, which inside `out="$(bounded_run …)"` IS the command
#      substitution's pipe, so a grandchild surviving the signal blocked `$( )`
#      long after the bounded process was dead.
#
#      Measured on PR #963's CI: a `--watch` case PASSed at 20:01:27 and the
#      next line appeared at 20:16:27 — fifteen minutes on an idle runner,
#      ending in the job's timeout-minutes cap. Note (3) used to call the
#      orphaned sleep "harmless": true of the watcher, false of the system.
#      This helper's own watchdog is a grandchild of exactly that shape.
#
#      Fixed by giving the subject temp files for stdout and stderr and
#      relaying them after the wait, so no descendant ever holds the caller's
#      pipe. NOT via `setsid` + group-kill, which validate-golem-watch.sh
#      records as tried and abandoned (#397/#390) for wedging the suite it
#      guards.
#
#      The relay keeps the streams APART: stdout to stdout, stderr to stderr,
#      the same as the unbounded branch every caller falls back to. It used to
#      merge them into one file on the claim that "every caller captures
#      `2>&1`". That was false: ci-full-run.sh's `2>"$GH_ERR"` got nothing, and
#      gh 2.106's stderr `hint:` block landed in the parsed PR head, which failed
#      every tiered merge (#1424). What a `2>&1` caller loses is interleaving. It
#      now gets all of stdout and then all of stderr.
#
#   5. NEVER SIGNAL THE WATCHER IN ITS FORK WINDOW (#1488). A watcher TERMed
#      before bash finished its post-fork setup RAN THE CALLER'S EXIT TRAP.
#      verify_ci_release's `rm -f "$errf"; rm -rf "$dl"` deleted its own
#      evidence that way: 676 of 4800 calls under 16-way load, and about 1%
#      unloaded. KILL alone would orphan the watcher's sleep: 246 of 1500, and
#      the old TERM left 496. So the watcher arms its own TERM trap and starts
#      the sleep as a tracked child, then touches $ready. The parent signals
#      only after $ready exists, and the trap reaps the sleep. Measured after
#      the fix: 0 leaked traps and 0 orphans. Full account in the repo copy.
#      The $ready wait is bounded by a poll budget, not by `kill -0` (#1508):
#      a stopped watcher answers it forever, and a reaped pid can be reused. It
#      yields after 2000 spins and KILLs the watcher past about the bound. A
#      CONT follows the TERM, so a watcher stopped after $ready still exits.
#
#   6. THE CAPPED KILL AND ITS REAP SHARE ONE REDIRECT (#1627). With a functrace
#      DEBUG trap in the caller, bash can announce a KILLed watcher before its
#      `wait` begins. The redirect does not extend to the subject's `wait`: there
#      it also discarded what the caller's own signal and EXIT traps print.
#
# bash-3.2 clean, per CLAUDE.md § Runtime policy.

# bounded_run SECONDS COMMAND [ARG...]
#   Runs COMMAND with stdin closed, relaying its stdout to stdout and its
#   stderr to stderr once it exits. Returns the command's
#   exit status, or 124 if SECONDS elapsed first.
bounded_run() {
    local secs="$1"
    shift
    [ "$#" -gt 0 ] || return 2

    # The marker lives in a private temp dir so concurrent bounded_run calls in
    # one shell cannot read each other's verdict.
    local mark_dir mark ready out err rc=0 pid watcher
    mark_dir="$(command mktemp -d 2>/dev/null)" || return 2
    mark="$mark_dir/fired"
    ready="$mark_dir/ready"
    out="$mark_dir/out"
    err="$mark_dir/err"

    # See note (4). The subject's stdout and stderr go to two FILES, not to the
    # caller's descriptors, so no descendant of it can hold a command
    # substitution's pipe open past the bound. Two files, not one: a caller that
    # routes the streams apart (`2>/dev/null`, `2>"$err_file"`) must get them
    # apart, or a diagnostic lands in the parsed value (#1424). stdin is closed
    # for the same reason in reverse: a subject that inherits and blocks on the
    # caller's stdin is a second way to outlive the bound.
    "$@" >"$out" 2>"$err" </dev/null &
    pid=$!

    # See note (1): the redirect is what keeps a fast command fast.
    (
        # See note (5). The watcher's OWN TERM trap reaps its sleep, so a
        # teardown leaves no orphan. It is armed, and the sleep started, BEFORE
        # $ready exists, and the parent never signals before $ready: a TERM
        # landing in the fork window would instead run the CALLER's inherited
        # EXIT trap. `s` is cleared the statement after wait reaps a sleep, so
        # the trap signals only a live child it owns. The exception is a
        # one-statement window: a sleep that ended on its own (the bound
        # elapsed) at the instant the parent's TERM lands. The trap could then
        # signal a just-freed pid, but only if the kernel reused it within that
        # statement.
        s=""
        trap '[ -z "$s" ] || command kill -KILL "$s" 2>/dev/null; exit 0' TERM
        # Not `command sleep`: on bash 3.2 a caller may define `command` as a function
        # (#1950), and $! would then be a wrapper that the trap kills instead of the sleep.
        sleep "$secs" &
        s=$!
        # No $ready means the parent's spin below only ends when this watcher
        # dies. So a failed write ends the watcher now, and degrades to
        # unbounded-but-correct instead of holding the parent for the bound.
        # A brace group, not a bare `: >file`: `:` is a POSIX special builtin, so
        # under `set -o posix` its redirect failure would exit this subshell
        # before the recovery below runs, orphaning the sleep.
        { :; } >"$ready" || {
            command kill -KILL "$s" 2>/dev/null
            exit 0
        }
        # `|| exit 0` is load-bearing, not defensive noise. If `sleep` is absent
        # or fails, it returns IMMEDIATELY — and without this guard the watcher
        # would fall straight through to mark-and-kill, so EVERY command would be
        # reported as timed out the instant it started. That is fail-CLOSED in
        # the worst way: a missing POSIX tool would turn every bounded call into
        # a spurious 124. Bailing out of the watcher instead degrades to
        # unbounded-but-correct, and bounded_run_available() below is how a
        # caller detects that condition up front rather than discovering it here.
        wait "$s" || exit 0
        s=""
        # Record the verdict BEFORE signalling, so the waiting parent can never
        # observe the death without the reason.
        { :; } >"$mark"
        command kill -TERM "$pid" 2>/dev/null
        # The escalation sleep is tracked too. Bash runs a trap only after the
        # current FOREGROUND command, so a plain `sleep 2` here would make the
        # parent's teardown TERM wait out the full 2s on every timed-out call.
        sleep 2 &
        s=$!
        wait "$s" || exit 0
        s=""
        command kill -KILL "$pid" 2>/dev/null
    ) >/dev/null 2>&1 &
    watcher=$!

    wait "$pid" 2>/dev/null || rc=$?

    # Note (5): signal the watcher only once it has published $ready. The wait is
    # the watcher's fork-and-setup time: measured at most 44 spins idle and 1287
    # under 16-way load, about 6us each. So the first 2000 spins are pure, and
    # only a slower handshake starts yielding. The BOUND is a poll budget of
    # about the bound (#1508): `kill -0` is only a fast exit for a watcher that
    # died, because a reaped pid can be reused, and a STOPPED watcher answers
    # `kill -0` forever. A reused pid is still followed until the budget runs
    # out and then KILLed. That needs the pid to wrap between two probes and the
    # new process to outlive the bound: bounded now, where it was open.
    #
    # POSIX sh on purpose: the justfile sources this file under dash. So no
    # $SECONDS, which dash lacks, and no `10#`: the integer part's leading zeros
    # are stripped instead, because `08` is a valid sleep but an octal error.
    local spins=0 capped="" polls="${secs%%.*}"
    polls="${polls#"${polls%%[!0]*}"}"
    case "$polls" in '' | *[!0-9]*) polls=0 ;; esac
    # 100 polls of 10ms per second of bound, plus one second of slack.
    polls=$(((polls + 1) * 100))
    while [ ! -e "$ready" ] && command kill -0 "$watcher" 2>/dev/null; do
        spins=$((spins + 1))
        [ "$spins" -gt 2000 ] || continue
        [ "$polls" -gt 0 ] || {
            capped=1
            break
        }
        # A sleep with no fractional support costs a whole second, so it is
        # charged as one.
        if command sleep 0.01 2>/dev/null; then
            polls=$((polls - 1))
        else
            command sleep 1
            polls=$((polls - 100))
        fi
    done
    if [ -e "$ready" ]; then
        # Setup is over, so the TERM trap is armed. CONT lets a STOPPED watcher
        # act on that TERM; without it the wait below blocks until it resumes.
        # Either can find the watcher already gone, which must not end a `set -e` caller.
        command kill -TERM "$watcher" 2>/dev/null || :
        command kill -CONT "$watcher" 2>/dev/null || :
    elif [ -n "$capped" ]; then
        # Alive but still not set up at the cap. KILL runs no trap, so it is
        # safe in the fork window, and it ends a stopped watcher. The cost is
        # that the watcher's sleep, if it started one, is orphaned. A watcher
        # that `kill -0` found dead gets no signal: its pid may already be
        # someone else's.
        #
        # The reap shares the KILL's redirect: note (6).
        {
            command kill -KILL "$watcher"
            wait "$watcher" || :
        } 2>/dev/null
    fi
    wait "$watcher" 2>/dev/null || :

    [ -e "$mark" ] && rc=124

    # Relay what the subject wrote. AFTER the wait and the 124 verdict, so the
    # output is complete and the exit status is already decided — and `cat`
    # cannot block, because the file has no writer left that we care about.
    [ -s "$out" ] && command cat "$out"
    [ -s "$err" ] && command cat "$err" >&2

    command rm -rf "$mark_dir" 2>/dev/null

    return "$rc"
}

# bounded_run_available — true when bounded_run can actually bound anything.
#
# It needs only `sleep`, `kill`, `mktemp` and `cat`, all POSIX, so this is very
# nearly always true. It exists so callers can FAIL LOUD rather than degrade
# silently on the pathological host where it is not — the failure mode #543 is
# about. `cat` is on the list because it RELAYS the subject's output: without it
# `out="$(bounded_run …)"` comes back EMPTY at rc 0 — a silent loss, not an
# error (#1097 measured it under a stripped PATH).
bounded_run_available() {
    command -v sleep >/dev/null 2>&1 &&
        command -v mktemp >/dev/null 2>&1 &&
        command -v cat >/dev/null 2>&1
}
