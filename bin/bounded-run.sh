#!/usr/bin/env bash
# bounded_run — run a command under a wall-clock bound WITHOUT GNU coreutils.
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
#      closes the WATCHER's hold on the caller's stdout. It says nothing about
#      the SUBJECT's descendants, and that is the hole: `"$@" &` inherits the
#      caller's stdout, which inside `out="$(bounded_run …)"` IS the command
#      substitution's pipe. Kill the subject and any grandchild it spawned still
#      holds that write end, so `$( )` blocks until the grandchild exits — even
#      though the process being bounded is already dead, and even though the
#      124-normalization below is sitting one line away, unreached.
#
#      Measured on PR #963's CI: a `--watch` case PASSed at 20:01:27 and the
#      next line appeared at 20:16:27 — fifteen minutes, on an idle GitHub
#      runner with no contention, ending in the job's timeout-minutes cap. The
#      holders were three `sleep 3600` watchdogs reparented to init, identified
#      by walking /proc/*/fd for the pipe's inode.
#
#      Note (3) used to call the orphaned sleep "harmless". That was true of
#      the watcher and false of the system: this helper's OWN watchdog is a
#      grandchild of exactly the shape that hangs the capture. A comment
#      asserting a safety property the code does not have — which is the same
#      defect #961 was filed about, one layer down.
#
#      THE FIX: run the subject with its stdout and stderr on TEMP FILES rather
#      than on the caller's descriptors, then relay them after the wait. No
#      descendant ever holds the caller's pipe, so the substitution returns as
#      soon as bounded_run itself is done — whatever survives the signal.
#
#      NOT `setsid` + a process-group kill, which is the other obvious answer.
#      tests/validate-golem-watch.sh records that being tried and abandoned
#      (#397/#390): group-signalling from inside the suite is unreliable on a
#      headless runner, where the signal can land on run-all.sh itself and wedge
#      the whole job — trading this hang for a worse one. run-all.sh's own header
#      says the same about wrapping stages in `timeout`. Redirecting the capture
#      needs no signal topology at all, which is why it is the safe half of
#      #961's suggested direction.
#
#      The relay keeps the streams APART: stdout to stdout, stderr to stderr,
#      the same as the unbounded branch every caller falls back to. It used to
#      merge them into one file on the claim that "every caller in this repo
#      captures `2>&1`". That was false: ci-full-run.sh's `2>"$GH_ERR"` got
#      nothing, and gh 2.106's stderr `hint:` block landed in the parsed PR head,
#      which failed every tiered merge (#1424). What a `2>&1` caller loses is
#      interleaving. It now gets all of stdout and then all of stderr.
#
#   5. NEVER SIGNAL THE WATCHER IN ITS FORK WINDOW (#1488). The teardown used to
#      send `kill -TERM "$watcher"` the moment the subject exited. A fast subject
#      (a stub) often exits before the forked watcher has finished bash's
#      post-fork setup. A child TERMed in that window still carries the
#      CALLER's EXIT trap, and RUNS it. verify_ci_release's trap is
#      `rm -f "$errf"; rm -rf "$dl"`. A watcher deleted the downloaded assets,
#      or cosign's relayed verdict, out from under the verifier. That surfaced
#      as a "(cosign printed nothing)" flake under the parallel pre-push.
#      Measured: 676 of 4800 calls leaked a caller's trap under 16-way load,
#      and about 1% unloaded. A TERM sent once the watcher has settled leaked 0.
#
#      `trap - EXIT` inside the watcher cannot close this, because the window is
#      before its first line. KILL alone does close it, but it leaves the
#      watcher's sleep orphaned. 1500 fast calls left 246 live `sleep`s, and
#      the old TERM left 496. That is enough to pressure a per-user process
#      limit (macOS maxprocperuid). So the watcher arms its own TERM trap and
#      starts the sleep as a tracked child, and only then touches $ready. The
#      parent signals only after $ready exists, which proves setup is over, and
#      the trap KILLs the still-unreaped sleep. Measured after the fix: 0/4800
#      leaked traps and 0 orphaned sleeps.
#
#      The wait for $ready is itself bounded, by a poll budget (#1508). Its
#      first version spun on `kill -0 "$watcher"` with no other exit, which
#      had three faults. It never yielded, under exactly the load #1488 was
#      found in. A reaped watcher's pid can be reused, and the spin then follows
#      the new process. A STOPPED watcher answers `kill -0` forever, so the
#      caller burned a core until something resumed it. Now the first 2000
#      spins are pure, which covers the measured handshake (at most 1287 spins
#      under 16-way load), and later ones sleep 10ms. After about the bound's
#      worth of those polls the wait gives up and KILLs the watcher. KILL runs
#      no trap, so it is safe in the fork window, and it ends a stopped
#      process; an orphaned sleep is the accepted cost. A watcher stopped
#      AFTER $ready held the parent's TERM pending and blocked its `wait`, so
#      the TERM is followed by a CONT.
#
#   6. THE CAPPED KILL AND ITS REAP SHARE ONE REDIRECT (#1627). Bash announces a
#      job that a signal killed ("line N: PID Killed ...") on the shell's stderr
#      when it next cleans up its job table. A functrace DEBUG trap in the caller
#      makes it clean up after every command. A watcher already dead when its
#      `wait` began was then announced to a caller that may be capturing stderr.
#      Measured with such a trap under 24-way load: 22 of 400 KILLed watchers
#      leaked the notice, and 0 of 400 with the trap disarmed first.
#
#      The redirect covers nothing else on purpose. Held across the subject's
#      `wait`, it also discarded what the CALLER's own signal and EXIT traps
#      print there. And a subject launched under it is forked with bash's saved
#      copy of the caller's stderr, so a shell-function subject's descendant held
#      a `2>&1` capture open, against note (4). So a subject that dies of a
#      signal before its `wait` begins can still be announced under such a DEBUG
#      trap.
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
