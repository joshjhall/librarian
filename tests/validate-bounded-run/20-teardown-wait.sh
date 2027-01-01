# shellcheck shell=bash
# bounded_run teardown wait (#1508): the watcher's $ready wait is bounded when
# the watcher is stopped before or after $ready, for odd bound spellings, under
# an integer-only sleep and POSIX sh, and the escalation sleep is reaped.
#
# Sourced, not executed: dispatched by tests/validate-bounded-run.sh, which
# defines the shared outer_bound / have_outer_bound helpers and $BR first.

# stop_watcher_script <statement> <pidlog> <body> — a script that SIGSTOPs the
# watcher subshell just before it runs <statement>, then runs <body>. `set -T`
# makes the subshell inherit the DEBUG trap, and `$BASHPID != $$` restricts the
# stop to a subshell. Within one call the only subshell that runs `s=$!` or
# `wait "$s"` is the watcher. Each stopped pid goes to <pidlog>, so a
# regression that leaves a stopped watcher behind can be cleaned up.
stop_watcher_script() {
    command printf '%s\n' "
        source '$BR'
        set -T
        trap '[ \"\$BASHPID\" != \"\$\$\" ] && [ \"\$BASH_COMMAND\" = \"\$STOP_AT\" ] &&
            echo \"\$BASHPID\" >>\"$2\" && kill -STOP \"\$BASHPID\"' DEBUG
        STOP_AT='$1'
        $3
    "
}

# have_bashpid — true when $REAL_BASH has BASHPID (bash 4+). Base macOS bash
# 3.2 does not, and without it the fixture cannot tell the watcher from the
# caller, so the two stop cases skip there.
have_bashpid() {
    [ -n "$("$REAL_BASH" -c 'printf %s "$BASHPID"' 2>/dev/null)" ]
}

# kill_logged_pids <pidlog> — KILL every pid in <pidlog>, then remove it.
kill_logged_pids() {
    local p
    while read -r p; do
        command kill -KILL "$p" 2>/dev/null || :
    done <"$1"
    command rm -f "$1"
}

# A watcher STOPPED before it publishes $ready answers `kill -0` forever. The
# old spin had no other exit, so it busy-looped at 100% CPU until something
# resumed the watcher. Now the wait yields after its fast spins and gives up
# after a poll budget of about the bound, then KILLs the watcher. That is the
# only signal a stopped process acts on, and it runs no trap. Asserting the caller's
# own CPU time (`times`, first line) pins the yield as well as the cap. It is
# read through a file: `$(times)` would report the fresh subshell's zero.
#
# MUTATION-VERIFIED: removing the poll-budget break makes this case hit
# the outer bound, and so does dropping the capped KILL: a stopped watcher left
# alive blocks `wait "$watcher"`. Replacing the yielding `sleep 0.01` with `:`
# makes the caller burn about 2s of user CPU, against 0.07s with the yield.
test_watcher_stopped_before_ready_is_bounded() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    if ! have_bashpid; then
        skip_test "bash has no BASHPID (3.2), so the watcher cannot be singled out"
        return 0
    fi
    local log tf out cpu
    log="$(command mktemp)" || return 1
    tf="$(command mktemp)" || return 1
    out="$(outer_bound 20 "$(stop_watcher_script 's=$!' "$log" "
        start=\$SECONDS
        bounded_run 2 true
        printf 'rc=%s elapsed=%s\\n' \"\$?\" \"\$((SECONDS - start))\"
        times >'$tf'
        read -r u s <'$tf'
        printf 'cpu=%s/%s\\n' \"\$u\" \"\$s\"
    ")")"
    assert_equals "1" "$(command wc -l <"$log" | command tr -d ' ')" \
        "staging: the watcher was stopped before \$ready (got: $out)"
    assert_contains "$out" "rc=0" "the call returned the subject's status, not a hang (got: $out)"
    assert_not_contains "$out" "TIMEDOUT" "a stopped watcher does not hold the caller indefinitely"
    # Under a second of user CPU over a ~3s wait: the yield measured 0.07s, a
    # spin 1.8-2s. The margin both ways absorbs a loaded host.
    cpu="${out##*cpu=}"
    assert_true "case '$cpu' in 0m0.*s/*) true ;; *) false ;; esac" \
        "the wait yields instead of spinning (shell cpu user/sys: $cpu)"
    kill_logged_pids "$log"
    command rm -f "$tf"
}

# The poll budget is integer arithmetic over a bound that `sleep` reads more
# loosely. A `0.5` bound must reach the budget rather than abort on `0.5 + 1`,
# a zero-padded `08` must not abort as an invalid octal constant, and a
# suffixed `1m` (GNU sleep reads it) must fall back to the one-second slack
# rather than abort on `1m + 1`. A bare word would prove nothing: arithmetic
# reads `abc` as an unset variable, which is 0 either way. Each spelling runs
# its own stopped-before-ready call and must poll exactly its budget: 100 polls
# per second of bound, plus 100 for the second of slack.
#
# The case counts polls and never measures seconds (#1558). A poll costs 10ms
# plus a fork, so 900 of them took 10s on an idle host and 18s under a parallel
# pre-push, past a 15s limit. A PATH-stub `sleep` logs each `0.01` and returns
# at once, so load cannot move the count. It execs the real sleep for anything
# else. The outer bound only catches a wait that never ends.
#
# MUTATION-VERIFIED: using "$secs" unstripped fails the `0.5` row, dropping
# the leading-zero strip fails the `08` row, and dropping the non-numeric
# fallback fails the `1m` row. Dropping the second of slack, or charging two
# polls per sleep, fails every row.
test_odd_bound_spellings_still_cap_the_wait() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    if ! have_bashpid; then
        skip_test "bash has no BASHPID (3.2), so the watcher cannot be singled out"
        return 0
    fi
    local bound budget log out stub real_sleep
    real_sleep="$(command -v sleep)"
    stub="$(command mktemp -d)" || return 1
    command cat >"$stub/sleep" <<STUB
#!/bin/sh
[ "\$*" = 0.01 ] || exec '$real_sleep' "\$@"
echo poll >>'$stub/polls'
STUB
    command chmod +x "$stub/sleep"
    for bound in 0.5:100 08:900 1m:100; do
        budget="${bound#*:}"
        bound="${bound%%:*}"
        log="$(command mktemp)" || return 1
        : >"$stub/polls"
        out="$(outer_bound 60 "$(stop_watcher_script 's=$!' "$log" "
            PATH='$stub':\$PATH
            bounded_run $bound true
            printf 'rc=%s\\n' \"\$?\"
        ")")"
        assert_equals "1" "$(command wc -l <"$log" | command tr -d ' ')" \
            "staging [$bound]: the watcher was stopped before \$ready (got: $out)"
        assert_equals "rc=0" "$out" "bound $bound returns the subject's status, not a hang"
        assert_equals "$budget" "$(command wc -l <"$stub/polls" | command tr -d ' ')" \
            "bound $bound caps the wait at exactly $budget polls"
        kill_logged_pids "$log"
    done
    command rm -rf "$stub"
}

# The watcher can be gone before any teardown signal is sent: the TERM ends it before the
# CONT, its bound elapses before the TERM, or something else ends it before the KILL. That
# `kill` then fails, and it used to
# end a caller that runs under `set -e`: 33 of 36 loops of 40 calls died under load. A
# DEBUG trap holds the caller at the signal until the watcher is gone.
#
# MUTATION-VERIFIED: dropping the `|| :` from any of the three fails that signal's row.
test_signalling_a_gone_watcher_does_not_end_the_caller() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    local dir row sig bound want out
    dir="$(command mktemp -d)" || return 1
    command cat >"$dir/case.sh" <<'CASE'
source "$1"
SIGNAL="$2"
SEEN="$3"
set -eT
trap 'if [[ "$BASH_COMMAND" == *"kill -$SIGNAL \"\$watcher\""* ]]; then
    [ "$SIGNAL" != KILL ] || kill -KILL "$watcher" 2>/dev/null
    seen=alive
    for i in {1..200}; do
        kill -0 "$watcher" 2>/dev/null || { seen=dead; break; }
        sleep 0.05
    done
    echo "$seen" >"$SEEN"
elif [ "$SIGNAL" = KILL ] && [ "$BASHPID" != "$$" ] && [ "$BASH_COMMAND" = "s=\$!" ]; then
    kill -STOP "$BASHPID"
fi' DEBUG
trap 'echo "rc=$?"; exit 0' EXIT # outer_bound reads an exit of 124 as its own timeout
bounded_run "$4" true
CASE
    # <signal>:<bound>:<status>. At the TERM only the bound can have ended the watcher,
    # so that call reports a timeout. The KILL is sent only to a watcher that never got
    # ready, so that row stops it first.
    for row in CONT:5:0 TERM:1:124 KILL:0:0; do
        IFS=: read -r sig bound want <<<"$row"
        # Singling out the watcher needs BASHPID, which bash 3.2 lacks.
        [ "$sig" != KILL ] || have_bashpid || continue
        : >"$dir/seen"
        out="$(outer_bound 30 "source '$dir/case.sh' '$BR' $sig '$dir/seen' $bound")"
        assert_equals "dead" "$(command cat "$dir/seen")" \
            "staging [$sig]: the watcher was gone before the signal (got: $out)"
        assert_equals "rc=$want" "$out" "[$sig] the caller gets bounded_run's status"
    done
    command rm -rf "$dir"
}

# Bash announces a job killed by a signal ("line N: PID Killed ...") when it next
# cleans up its job table. A functrace DEBUG trap makes it do that after every
# command, so a watcher already dead when its `wait` started used to be announced
# on the caller's stderr, past a redirect on the `wait` alone (#1627). The
# odd-bound case above hit that by chance, in about 5% of runs under load. Here
# the trap holds the CALLER at the first command after the KILL until the watcher
# is gone, and logs once whether it saw the death. Keying on the KILL, not on the
# `wait`, matters: bounded_run's last `wait "$watcher"` follows the reap, so the
# watcher is always gone there.
#
# The caller runs under `set -e`: that `wait` returns 137 inside the function, so
# without its `|| :` such a caller would abort there instead of getting rc=0.
#
# MUTATION-VERIFIED: moving the group's `2>/dev/null` onto its `wait` fails this
# case, and so does dropping the `|| :`.
test_killed_watcher_is_not_announced() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    if ! have_bashpid; then
        skip_test "bash has no BASHPID (3.2), so the watcher cannot be singled out"
        return 0
    fi
    local dir out
    dir="$(command mktemp -d)" || return 1
    command cat >"$dir/case.sh" <<'CASE'
source "$1"
LOGS="$2" # the trap runs inside bounded_run, where $2 is that function's own
killed=""
set -eT
trap 'if [ "$BASHPID" != "$$" ]; then
    [ "$BASH_COMMAND" != "s=\$!" ] || { echo "$BASHPID" >>"$LOGS/pids" && kill -STOP "$BASHPID"; }
elif [[ "$BASH_COMMAND" == *"kill -KILL \"\$watcher\""* ]]; then
    killed=1
elif [ -n "$killed" ]; then
    killed=""
    seen=alive
    for i in {1..200}; do
        kill -0 "$watcher" 2>/dev/null || { seen=dead; break; }
        command sleep 0.05
    done
    echo "$seen" >>"$LOGS/deaths"
fi' DEBUG
bounded_run 0 true
echo "rc=$?"
CASE
    : >"$dir/pids"
    : >"$dir/deaths"
    out="$(outer_bound 30 "source '$dir/case.sh' '$BR' '$dir'")"
    assert_equals "1" "$(command wc -l <"$dir/pids" | command tr -d ' ')" \
        "staging: the watcher was stopped before \$ready (got: $out)"
    assert_equals "dead" "$(command cat "$dir/deaths")" \
        "staging: the watcher was dead before its wait began (got: $out)"
    assert_equals "rc=0" "$out" "a KILLed watcher is not announced on the caller's stderr"
    kill_logged_pids "$dir/pids"
    command rm -rf "$dir"
}

# The redirect that hides that notice must not reach the subject's launch or its
# `wait`. There it discards what the caller's own traps print while bounded_run
# blocks. It also hands a shell-function subject bash's saved copy of the
# caller's stderr, so a descendant holds a `2>&1` capture open. The descendant
# writes its marker when it ends, so a capture that returned first proves the
# point without an elapsed-time limit.
#
# MUTATION-VERIFIED: one `{ ...; } 2>/dev/null` around the launch and the
# subject's `wait` fails both assertions.
test_subject_wait_keeps_the_callers_stderr() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    local dir out
    dir="$(command mktemp -d)" || return 1
    # The subject sends TERM only once the caller has reached `wait "$pid"` and
    # the watcher is set up, so the signal cannot land early on a slow host. Both
    # traps run inside bounded_run, so they read its $ready and $mark_dir. The
    # caller exits from its TERM trap, past bounded_run's teardown, so that trap
    # ends the watcher and removes the mark dir.
    command cat >"$dir/case.sh" <<'CASE'
source "$1"
LOGS="$2" # the trap runs inside bounded_run, where $2 is that function's own
set -T
trap 'if [[ "$BASH_COMMAND" == "wait \"\$pid\""* ]] && [ ! -e "$LOGS/waiting" ]; then
    for i in {1..100}; do
        [ ! -e "$ready" ] || { : >"$LOGS/waiting"; break; }
        command sleep 0.1
    done
fi' DEBUG
trap 'echo TERM-diag >&2; kill -TERM "$watcher"; command rm -rf "$mark_dir"; exit 3' TERM
trap 'echo EXIT-diag >&2' EXIT
bounded_run 20 sh -c '
    i=0
    until [ -e "$1/waiting" ]; do
        i=$((i + 1))
        [ "$i" -lt 150 ] || exit 1
        sleep 0.1
    done
    sleep 0.3
    : >"$1/signalled"
    kill -TERM "$2"
    sleep 1
' sh "$LOGS" "$$"
CASE
    out="$(outer_bound 30 "source '$dir/case.sh' '$BR' '$dir'")"
    assert_true "[ -e '$dir/signalled' ]" \
        "staging: TERM was sent once the caller was waiting on the subject (got: $out)"
    assert_equals "TERM-diag EXIT-diag" "$(command printf '%s' "$out" | command tr '\n' ' ')" \
        "the caller's traps still reach its stderr when a signal lands during the wait"
    out="$(outer_bound 30 "
        source '$BR'
        subject() { ( sleep 5; : >'$dir/ended' ) >/dev/null 2>&1 & echo hi; }
        x=\$( { bounded_run 10 subject; } 2>&1 )
        [ -e '$dir/ended' ] && echo held
        echo \"x=\$x\"
    ")"
    assert_equals "x=hi" "$out" \
        "a function subject's descendant does not hold a 2>&1 capture open"
    # Let the descendant finish before its directory goes.
    local i=0
    while [ ! -e "$dir/ended" ] && [ "$i" -lt 100 ]; do
        command sleep 0.1
        i=$((i + 1))
    done
    assert_true "[ -e '$dir/ended' ]" \
        "staging: the subject's descendant ran and outlived the capture"
    command rm -rf "$dir"
}

# POSIX `sleep` only guarantees integer seconds. Where `sleep 0.01` fails, the
# $ready wait falls back to `sleep 1` and must charge that as 100 polls, or a
# stopped watcher holds the caller ~100x past the bound. A PATH-stub `sleep`
# rejects (and logs) any fractional argument and execs the real sleep
# otherwise, so the watcher's own integer sleep is unaffected. The stub goes on
# PATH after the fixture sources $BR, and assigning PATH clears bash's command
# hash, so bounded_run's `command sleep` resolves to it.
#
# A bound of 1 gives a budget of (1 + 1) * 100 = 200 polls, so a correct charge
# of 100 per fallback allows exactly two fallback trips. Each trip is one
# rejected `0.01`, so the case counts them. The stub also logs each integer
# sleep, which pins the fallback at one second without an elapsed-time limit.
#
# MUTATION-VERIFIED: charging `polls=$((polls - 1))` in the fallback arm makes
# the 200-poll budget last ~200s, and this case hits the outer bound. Charging
# `polls=$((polls - 200))` ends the wait after one trip, and the count fails.
# A fallback of `sleep 5` fails the logged-sleeps assertion.
test_integer_only_sleep_fallback_is_charged_a_second() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    if ! have_bashpid; then
        skip_test "bash has no BASHPID (3.2), so the watcher cannot be singled out"
        return 0
    fi
    local stub real_sleep log out
    real_sleep="$(command -v sleep)"
    stub="$(command mktemp -d)" || return 1
    log="$(command mktemp)" || return 1
    command cat >"$stub/sleep" <<STUB
#!/bin/sh
case "\$*" in
*.*)
    printf '%s\n' "\$*" >>'$stub/rejected'
    exit 1
    ;;
esac
printf '%s\n' "\$*" >>'$stub/accepted'
exec '$real_sleep' "\$@"
STUB
    command chmod +x "$stub/sleep"
    out="$(outer_bound 20 "$(stop_watcher_script 's=$!' "$log" "
        PATH='$stub':\$PATH
        bounded_run 1 true
        printf 'rc=%s\\n' \"\$?\"
    ")")"
    assert_equals "1" "$(command wc -l <"$log" | command tr -d ' ')" \
        "staging: the watcher was stopped before \$ready (got: $out)"
    assert_equals "2" "$(command grep -cx '0.01' "$stub/rejected" 2>/dev/null)" \
        "the 200-poll budget buys exactly two fallback trips at 100 polls each"
    assert_equals "1 1 1" "$(command tr '\n' ' ' <"$stub/accepted" | command sed 's/ $//')" \
        "each fallback sleeps one second (two of them, plus the watcher's own 1s bound)"
    assert_contains "$out" "rc=0" "the call returned the subject's status (got: $out)"
    assert_not_contains "$out" "TIMEDOUT" "an integer-only sleep does not stretch the wait ~100x"
    kill_logged_pids "$log"
    command rm -rf "$stub"
}

# The justfile sources bin/bounded-run.sh under POSIX sh, which is dash on
# Debian and Ubuntu. A bashism in the function body ($SECONDS, `10#`) breaks
# `just lint` there, and only the lint-gate suite would notice, far from here.
# So the helper runs under `sh` directly: fast, zero-padded, and timed out.
#
# MUTATION-VERIFIED: a `10#$polls` in the budget arithmetic fails this case
# under dash. Where sh is bash, as on macOS, the case passes either way.
test_runs_under_posix_sh() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    local out
    out="$(command timeout 30 sh -c "
        . '$BR'
        bounded_run 5 echo fast; echo \"rc=\$?\"
        bounded_run 08 echo padded; echo \"rc=\$?\"
        bounded_run 1 sleep 5; echo \"rc=\$?\"
    " 2>&1)"
    assert_contains "$out" "fast" "a fast subject's output is relayed under sh (got: $out)"
    assert_contains "$out" "padded" "a zero-padded bound runs under sh (got: $out)"
    assert_equals "rc=0 rc=0 rc=124" "$(command printf '%s\n' "$out" | command grep '^rc=' | command tr '\n' ' ' | command sed 's/ $//')" \
        "exit statuses under sh: 0, 0, then the timeout's 124 (got: $out)"
}

# A watcher STOPPED after $ready holds the TERM pending, so the parent's
# `wait "$watcher"` used to block until something resumed it. A CONT after the
# TERM lets it run its trap. CONT does nothing to a watcher that is running.
# The bound (60s) is longer than the outer bound (20s), so a call that waits
# out its bound, or never returns, reads TIMEDOUT. No tighter limit is needed.
#
# MUTATION-VERIFIED: removing the `kill -CONT` makes this case hit the outer
# bound.
test_watcher_stopped_after_ready_is_bounded() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    if ! have_bashpid; then
        skip_test "bash has no BASHPID (3.2), so the watcher cannot be singled out"
        return 0
    fi
    local log out
    log="$(command mktemp)" || return 1
    # `wait "$s"` is the watcher's first statement after it publishes $ready.
    # The 1s subject keeps the parent's TERM from racing the stop, so the
    # watcher is always stopped, not exiting, when the teardown reaches it.
    out="$(outer_bound 20 "$(stop_watcher_script 'wait "$s"' "$log" "
        bounded_run 60 sleep 1
        printf 'rc=%s\\n' \"\$?\"
    ")")"
    assert_equals "1" "$(command wc -l <"$log" | command tr -d ' ')" \
        "staging: the watcher was stopped after \$ready (got: $out)"
    assert_equals "rc=0" "$out" \
        "a watcher stopped after \$ready is released, and the call returns the subject's status"
    kill_logged_pids "$log"
}

# The 2s escalation `sleep` on the TIMEOUT path must be reaped too.
# test_watcher_sleep_is_reaped covers only the fast path, and a fixed `sleep 2`
# cannot be counted by a unique value. So a PATH-stub `sleep` logs its own pid
# and args, then execs the real sleep in place. The subject runs the real sleep
# by absolute path, so only the watcher's sleeps are logged. On TERM it waits
# for the escalation's log line: a subject that dies at once lets the teardown
# KILL the stub before it has logged anything, and the case would assert
# nothing. The 3s bound leaves the subject time to arm its TERM trap.
#
# MUTATION-VERIFIED: a watcher trap of `exit 0`, with no KILL of `$s`, leaves the
# escalation sleep alive here.
test_timeout_escalation_sleep_is_reaped() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    local stub real_sleep out pid stat alive=""
    real_sleep="$(command -v sleep)"
    stub="$(command mktemp -d)" || return 1
    command cat >"$stub/sleep" <<STUB
#!/bin/sh
printf '%s %s\n' "\$\$" "\$*" >>'$stub/log'
exec '$real_sleep' "\$@"
STUB
    command chmod +x "$stub/sleep"
    write_lingering_subject "$stub/subject" "$real_sleep" "$stub/log" '[0-9]+ 2'
    out="$(outer_bound 30 "
        source '$BR'
        PATH='$stub':\$PATH
        bounded_run 3 '$REAL_BASH' '$stub/subject'
        printf 'rc=%s\\n' \"\$?\"
    ")"
    assert_contains "$out" "rc=124" "staging: the bound fired (got: $out)"
    pid="$(command awk '$2 == "2" && NF == 2 { print $1 }' "$stub/log" 2>/dev/null)"
    assert_true "[ -n '$pid' ]" "staging: the escalation sleep ran and was logged"
    command sleep 0.5
    if [ -n "$pid" ]; then
        stat="$(command ps -p "$pid" -o stat= 2>/dev/null)"
        case "$stat" in '' | Z*) ;; *) alive="$pid" ;; esac
    fi
    assert_equals "" "$alive" "no escalation sleep outlives a timed-out call"
    [ -z "$alive" ] || command kill -KILL "$alive" 2>/dev/null || :
    command rm -rf "$stub"
}
