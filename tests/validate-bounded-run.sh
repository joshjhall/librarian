#!/usr/bin/env bash
# bounded_run BEHAVIOR (issue #961).
#
# tests/lint-bounded-run-sync.sh pins that the two copies are byte-identical and
# depend on no GNU coreutils. Neither is a claim that the bound WORKS — that was
# the gap #961 fell through: the helper was well-tested as text and untested as
# behaviour, so a bound that stopped bounding was invisible for as long as it
# took someone to sit through a 15-minute stall.
#
# THE DEFECT THIS PINS. `bounded_run` kills the process it is bounding, but a
# command substitution does not return until every descendant has closed the
# pipe's write end. The subject used to inherit the caller's stdout — which
# inside `out="$(bounded_run …)"` IS that pipe — so any grandchild outliving the
# signal blocked `$( )` indefinitely, and the 124-normalization one line later
# never ran.
#
# Measured on PR #963's CI: a --watch case PASSed at 20:01:27, the next line
# appeared at 20:16:27, and the job died at its timeout-minutes cap. On an idle
# runner: contention makes it likelier, it is not required. The holders were
# `sleep 3600` watchdogs reparented to init — forked by bounded_run itself.
#
# EVERY CASE HERE IS OUTER-BOUNDED. A regression makes these hang by
# construction, and a test that can wedge the suite it guards is worse than the
# bug (validate-golem-watch.sh § the retired INT case). The outer bound is
# `timeout` where present, and the case SKIPS where it is not — deliberately the
# one place in this repo that may depend on GNU timeout, because bounding a test
# OF bounded_run with bounded_run would be circular.
#
# Pure bash + coreutils. bash-3.2 clean.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

REAL_BASH="$(command -v bash)"
BR="$REPO_ROOT/bin/bounded-run.sh"

test_suite "bounded_run behavior (#961)"

# outer_bound <secs> <script> — run <script> under an INDEPENDENT bound and
# print "TIMEDOUT" if it did not finish. Uses timeout(1) on purpose; see header.
outer_bound() {
    local secs="$1" script="$2" rc=0
    command timeout "$secs" "$REAL_BASH" -c "$script" 2>&1 || rc=$?
    [ "$rc" = "124" ] && command printf 'TIMEDOUT\n'
    return 0
}

have_outer_bound() { command -v timeout >/dev/null 2>&1; }

# --- THE #961 CASE ----------------------------------------------------------

# A subject that spawns a child outliving SIGTERM. Before the fix this hung
# until the grandchild exited on its own; after it, the substitution returns as
# soon as bounded_run does.
#
# MUTATION-VERIFIED (AC1): reverting the redirect in bin/bounded-run.sh to a
# bare `"$@" &` makes this case report TIMEDOUT rather than passing — confirmed
# by hand before this test was committed, and reproducible by making that one
# edit. Without that check the case would be green against both the fixed and
# the broken helper, which is the failure mode it exists to prevent.
test_capture_returns_when_a_grandchild_survives() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself (see header)"
        return 0
    fi
    local out
    out="$(outer_bound 30 "
        source '$BR'
        # The subject ignores TERM and leaves a long-lived child behind.
        captured=\"\$(bounded_run 2 $REAL_BASH -c 'sleep 300 & trap \"\" TERM; sleep 60' 2>&1)\"
        printf 'rc=%s\n' \"\$?\"
    ")"
    assert_not_contains "$out" "TIMEDOUT" \
        "the command substitution RETURNS when a grandchild outlives the bound (#961: this hung ~15 min on CI)"
    # AC2: the 124-normalization is reached, not merely skipped past. It sits one
    # line after the wait, so a hang means it never runs — asserting the code is
    # what proves the branch is live.
    assert_contains "$out" "rc=124" \
        "the bound is reported as 124, proving the normalization after the wait is reachable"
}

# The orphan must not outlive the call either — every interrupted run used to
# leave an hour-long `sleep 3600` behind, and a later suite inheriting that
# descriptor stalled for the remainder of a sleep it had nothing to do with.
test_no_long_lived_orphan_holds_the_pipe() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    local out
    out="$(outer_bound 30 "
        source '$BR'
        captured=\"\$(bounded_run 2 $REAL_BASH -c 'sleep 120 & sleep 30' 2>&1)\"
        printf 'done\n'
    ")"
    assert_contains "$out" "done" \
        "a backgrounded grandchild does not hold the capture open"
    assert_not_contains "$out" "TIMEDOUT" "the call completes within the outer bound"
}

# --- the properties the fix must not break ----------------------------------

test_fast_command_is_not_delayed() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    # The note-(1) property: a fast command must not be held for the full bound.
    local out
    out="$(outer_bound 20 "
        source '$BR'
        s=\$(date +%s)
        captured=\"\$(bounded_run 15 $REAL_BASH -c 'printf hello' 2>&1)\"
        e=\$(date +%s)
        printf 'elapsed=%s out=%s\n' \"\$((e - s))\" \"\$captured\"
    ")"
    assert_not_contains "$out" "TIMEDOUT" "a fast command returns promptly"
    assert_contains "$out" "out=hello" "the subject's stdout still reaches the caller"
    assert_true "! command grep -qE 'elapsed=(1[0-9]|[2-9][0-9])' <<<\"$out\"" \
        "a fast command is NOT held for the full bound (note 1)"
}

test_exit_status_is_the_subjects() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    local out
    out="$(outer_bound 20 "
        source '$BR'
        captured=\"\$(bounded_run 10 $REAL_BASH -c 'printf x; exit 3' 2>&1)\"
        printf 'rc=%s out=%s\n' \"\$?\" \"\$captured\"
    ")"
    assert_contains "$out" "rc=3" "an unbounded command's own exit status is returned"
    assert_contains "$out" "out=x" "its output is relayed"
}

test_stderr_is_relayed() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    # A 2>&1 caller still gets both streams, concatenated rather than interleaved.
    local out
    out="$(outer_bound 20 "
        source '$BR'
        captured=\"\$(bounded_run 10 $REAL_BASH -c 'printf oops >&2' 2>&1)\"
        printf 'out=%s\n' \"\$captured\"
    ")"
    assert_contains "$out" "out=oops" "the subject's stderr reaches a 2>&1 caller"

    # A subject writing BOTH streams: a 2>&1 caller gets every byte, stdout
    # first then stderr (the order both headers document), never a dropped half.
    out="$(outer_bound 20 "
        source '$BR'
        captured=\"\$(bounded_run 10 $REAL_BASH -c 'printf A; printf B >&2; printf C' 2>&1)\"
        printf 'both=[%s]\n' \"\$captured\"
    ")"
    assert_contains "$out" "both=[ACB]" "a 2>&1 caller gets all of stdout, then all of stderr"
}

# The relay keeps stdout and stderr APART (#1424). A merged relay put gh 2.106's
# stderr `hint:` block into ci-full-run.sh's parsed PR head, because the caller's
# `2>"$GH_ERR"` applied to bounded_run, not to the subject. Both halves are
# asserted: stdout carries no stderr text, and the caller's stderr gets it.
test_streams_stay_apart() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    local out errf
    errf="$(command mktemp)" || return 1
    out="$(outer_bound 20 "
        source '$BR'
        captured=\"\$(bounded_run 10 $REAL_BASH -c 'printf hint >&2; printf value' 2>'$errf')\"
        printf 'out=[%s]\n' \"\$captured\"
        printf 'null=[%s]\n' \"\$(bounded_run 10 $REAL_BASH -c 'printf hint >&2; printf value' 2>/dev/null)\"
    ")"
    assert_contains "$out" "out=[value]" "a 2>file caller's capture is the subject's stdout alone"
    assert_contains "$out" "null=[value]" "a 2>/dev/null caller's capture is the subject's stdout alone"
    assert_equals "hint" "$(command cat "$errf")" "the subject's stderr reaches the caller's stderr"

    # The same split on the two non-success paths, where a diagnostic matters
    # most: a nonzero exit, and the bound firing (rc 124).
    out="$(outer_bound 30 "
        source '$BR'
        rc=0
        captured=\"\$(bounded_run 10 $REAL_BASH -c 'printf hint >&2; printf value; exit 3' 2>'$errf')\" || rc=\$?
        printf 'fail=[%s] rc=%s err=[%s]\n' \"\$captured\" \"\$rc\" \"\$(command cat '$errf')\"
        rc=0
        captured=\"\$(bounded_run 2 $REAL_BASH -c 'printf hint >&2; printf value; sleep 30' 2>'$errf')\" || rc=\$?
        printf 'bound=[%s] rc=%s err=[%s]\n' \"\$captured\" \"\$rc\" \"\$(command cat '$errf')\"
    ")"
    assert_contains "$out" "fail=[value] rc=3 err=[hint]" "a failing subject: stdout alone captured, stderr relayed, rc kept"
    assert_contains "$out" "bound=[value] rc=124 err=[hint]" "a bounded-out subject: stdout alone captured, stderr relayed, rc 124"
    command rm -f "$errf"
}

# bounded_run relays the subject's output with `cat`. Without `cat` the capture
# comes back EMPTY at rc 0 — indistinguishable from a subject that printed
# nothing — so bounded_run_available must report false there, letting a caller
# take its unbounded-but-correct path instead (#1097). Both halves are asserted:
# the availability verdict, AND that the stripped PATH really does lose the
# output (otherwise the first assertion guards a hazard that does not exist).
test_available_requires_the_relay() {
    local d out
    d="$(command mktemp -d)" || return 1
    command mkdir -p "$d/no-cat" "$d/with-cat"
    for b in bash sleep mktemp; do
        command ln -s "$(command -v "$b")" "$d/no-cat/$b"
        command ln -s "$(command -v "$b")" "$d/with-cat/$b"
    done
    command ln -s "$(command -v cat)" "$d/with-cat/cat"
    out="$(/usr/bin/env -uBASH_ENV PATH="$d/no-cat" "$REAL_BASH" -c "
        source '$BR'
        bounded_run_available && echo avail=yes || echo avail=no
        printf 'out=[%s]\n' \"\$(bounded_run 5 bash -c 'echo 1' 2>/dev/null)\"
    " 2>/dev/null)"
    assert_contains "$out" "avail=no" "no cat on PATH: bounded_run_available is false"
    assert_contains "$out" "out=[]" "...and bounded_run really does lose the output there"
    out="$(/usr/bin/env -uBASH_ENV PATH="$d/with-cat" "$REAL_BASH" -c "
        source '$BR'
        bounded_run_available && echo avail=yes || echo avail=no
    " 2>/dev/null)"
    assert_contains "$out" "avail=yes" "with cat on PATH: bounded_run_available is true"
    command rm -rf "$d"
}

# --- NOTE (5): THE WATCHER TEARDOWN (#1488) -----------------------------------

# A watcher TERMed inside its fork window ran the CALLER's EXIT trap. In
# verify_ci_release that trap deleted the downloaded assets and cosign's relayed
# verdict, and the release suite flaked under the parallel pre-push. The race
# hits about 1% of fast calls on an idle box, so 1500 calls make a miss
# vanishingly unlikely (an expected ~15 hits before the fix). Each leak appends
# the leaking child's pid. The subshell clears its trap before exiting, so its
# own legitimate run never counts.
#
# MUTATION-VERIFIED: restoring the old teardown (an immediate
# `kill -TERM "$watcher"` with no $ready wait) makes this case report leaked
# trap runs.
test_watcher_teardown_runs_no_inherited_exit_trap() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    local log out
    log="$(command mktemp)" || return 1
    out="$(outer_bound 120 "
        source '$BR'
        (
            trap 'echo \"leak \$BASHPID\" >>\"$log\"' EXIT
            i=0
            while [ \"\$i\" -lt 1500 ]; do bounded_run 30 true; i=\$((i + 1)); done
            trap - EXIT
        )
        echo finished
    ")"
    assert_contains "$out" "finished" "1500 fast bounded_run calls completed"
    assert_equals "0" "$(command wc -l <"$log" | command tr -d ' ')" \
        "no watcher ran the caller's inherited EXIT trap"
    command rm -f "$log"
}

# Each fast call used to leave its watcher's `sleep SECS` orphaned for the
# full bound. 1500 calls left 496 live sleeps (246 with a bare KILL), which is
# enough to pressure a per-user process limit. SECS mixes this shell's pid with
# $RANDOM, so only this run's sleeps are counted and cleaned up. They are
# listed with `ps -A -o args=`, which BSD and procps both support.
#
# MUTATION-VERIFIED: the old teardown leaves about a third of these sleeps alive.
test_watcher_sleep_is_reaped() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    local secs=$((100000 + ($$ % 1000) * 1000 + RANDOM % 1000)) out n
    out="$(outer_bound 120 "
        source '$BR'
        i=0
        while [ \"\$i\" -lt 300 ]; do bounded_run $secs true; i=\$((i + 1)); done
        echo finished
    ")"
    assert_contains "$out" "finished" "300 fast bounded_run calls completed"
    command sleep 1
    n="$(command ps -A -o args= | command grep -cx "sleep $secs")"
    assert_equals "0" "$n" "no watcher sleep outlives its bounded_run call"
    # Clean up after a regression so the orphans do not outlive the suite.
    [ "$n" = 0 ] || command pkill -fx "sleep $secs" 2>/dev/null || :
}

# The watcher's TERM trap must not stretch a TIMED-OUT call. Bash runs a trap
# only after the current foreground command, so an untracked `sleep 2` in the
# escalation stage held every timeout for SECS+2 (measured: 3s for a 1s
# bound). SECONDS has 1s resolution, and a loaded host adds about a second, so
# the case uses a 3s bound. Correct reads 3-4, and the bug reads 5-6. A 1s bound
# would leave only one tick between a slow host and the regression.
#
# MUTATION-VERIFIED: an untracked foreground `command sleep 2` in the
# escalation stage makes this case read 5s.
test_timeout_is_not_stretched_by_the_watcher() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    local out elapsed
    out="$(outer_bound 30 "
        source '$BR'
        start=\$SECONDS
        bounded_run 3 $REAL_BASH -c 'sleep 30'
        printf 'rc=%s elapsed=%s\\n' \"\$?\" \"\$((SECONDS - start))\"
    ")"
    assert_contains "$out" "rc=124" "the bound fired"
    elapsed="${out##*elapsed=}"
    case "$elapsed" in '' | *[!0-9]*) elapsed=99 ;; esac
    assert_true "[ '$elapsed' -le 4 ]" \
        "a 3s bound returns within 4s, not SECS+2 (got: $out)"
}

# unwritable_mktemp_stub <dir> — write <dir>/mktemp, which calls the real
# mktemp and then makes the directory mode 500, so bounded_run's private dir
# exists but nothing can be written into it. Used by the two $ready cases.
unwritable_mktemp_stub() {
    command cat >"$1/mktemp" <<STUB
#!/bin/sh
d="\$(PATH='$PATH' command mktemp "\$@")" || exit 1
command chmod 500 "\$d"
printf '%s\n' "\$d"
STUB
    command chmod +x "$1/mktemp"
}

# If the watcher cannot write $ready, the parent's spin ends only when the
# watcher dies. So the watcher must exit at once, not sleep out the bound. A
# PATH-stubbed mktemp hands bounded_run a directory it cannot write into. The
# subject's own redirect fails as well, so the call returns non-124 at once.
# Without the guard it returns only after SECS. Root ignores directory
# permissions, so the case skips there.
#
# MUTATION-VERIFIED: a bare `: >"$ready"` with no `|| { kill; exit 0; }` makes
# this case take the full 5s bound.
test_unwritable_ready_does_not_hold_the_bound() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    if [ "$(command id -u)" = 0 ]; then
        skip_test "root writes into a mode-500 directory, so the failure cannot be staged"
        return 0
    fi
    local stub out elapsed
    stub="$(command mktemp -d)" || return 1
    unwritable_mktemp_stub "$stub"
    out="$(outer_bound 30 "
        source '$BR'
        PATH='$stub':\$PATH
        start=\$SECONDS
        bounded_run 5 true 2>/dev/null
        printf 'rc=%s elapsed=%s\\n' \"\$?\" \"\$((SECONDS - start))\"
    ")"
    elapsed="${out##*elapsed=}"
    case "$elapsed" in '' | *[!0-9]*) elapsed=99 ;; esac
    # Positive control: an unwritable private dir also fails the subject's own
    # `>"$out"` redirect, so exactly rc=1 proves the failure was really staged.
    # Without it, a stub that stopped taking effect would pass via the normal path.
    assert_contains "$out" "rc=1 " "staging: bounded_run's private dir was unwritable (got: $out)"
    assert_not_contains "$out" "rc=124" "a failed ready write is not reported as a timeout"
    assert_true "[ '$elapsed' -le 2 ]" \
        "an unwritable ready file ends the call at once, not after the 5s bound (got: $out)"
    command rm -rf "$stub"
}

# The same failure under `set -o posix`. `:` is a POSIX special builtin, and in
# posix mode a failed redirect on it EXITS the subshell before any `||` runs.
# The watcher still dies, so the call returns at once either way. What tells
# the two apart is the sleep: a bare `: >"$ready"` leaves the watcher's
# `sleep SECS` orphaned, and the brace group lets the recovery kill it. So this
# case counts sleeps by a SECS value unique to this run.
#
# MUTATION-VERIFIED: a bare `: >"$ready" || { ...; }` leaves one orphaned
# sleep here, and the default-mode case above stays green.
test_unwritable_ready_reaps_the_sleep_in_posix_mode() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    if [ "$(command id -u)" = 0 ]; then
        skip_test "root writes into a mode-500 directory, so the failure cannot be staged"
        return 0
    fi
    local stub out n secs=$((200000 + ($$ % 1000) * 1000 + RANDOM % 1000))
    stub="$(command mktemp -d)" || return 1
    unwritable_mktemp_stub "$stub"
    out="$(outer_bound 30 "
        source '$BR'
        set -o posix
        PATH='$stub':\$PATH
        bounded_run $secs true 2>/dev/null
        printf 'rc=%s\\n' \"\$?\"
    ")"
    # Positive control, as in the case above: rc=1 proves the dir was unwritable.
    # An exact match on the parsed code, since a substring would accept rc=127.
    assert_equals "1" "${out##*rc=}" "staging: bounded_run's private dir was unwritable (got: $out)"
    assert_not_contains "$out" "rc=124" "a failed ready write is not reported as a timeout"
    command sleep 1
    n="$(command ps -A -o args= | command grep -cx "sleep $secs")"
    assert_equals "0" "$n" "posix mode: the failed-ready recovery reaps the watcher's sleep"
    [ "$n" = 0 ] || command pkill -fx "sleep $secs" 2>/dev/null || :
    command rm -rf "$stub"
}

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
# reads `abc` as an unset variable, which is 0 either way. Each
# spelling runs its own stopped-before-ready call and must return within about
# the bound: 100 polls of 10ms per second, plus one second, plus fork overhead.
#
# MUTATION-VERIFIED: using "$secs" unstripped fails the `0.5` row, dropping
# the leading-zero strip fails the `08` row, and dropping the non-numeric
# fallback fails the `1m` row.
test_odd_bound_spellings_still_cap_the_wait() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    if ! have_bashpid; then
        skip_test "bash has no BASHPID (3.2), so the watcher cannot be singled out"
        return 0
    fi
    local bound limit log out elapsed
    for bound in 0.5:3 08:15 1m:3; do
        limit="${bound#*:}"
        bound="${bound%%:*}"
        log="$(command mktemp)" || return 1
        out="$(outer_bound 40 "$(stop_watcher_script 's=$!' "$log" "
            start=\$SECONDS
            bounded_run $bound true
            printf 'rc=%s elapsed=%s\\n' \"\$?\" \"\$((SECONDS - start))\"
        ")")"
        assert_equals "1" "$(command wc -l <"$log" | command tr -d ' ')" \
            "staging [$bound]: the watcher was stopped before \$ready (got: $out)"
        assert_contains "$out" "rc=0" "bound $bound returns the subject's status (got: $out)"
        elapsed="${out##*elapsed=}"
        case "$elapsed" in '' | *[!0-9]*) elapsed=99 ;; esac
        assert_true "[ '$elapsed' -le $limit ]" \
            "bound $bound caps the wait within ${limit}s (got: $out)"
        kill_logged_pids "$log"
    done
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
# rejected `0.01`, so the case counts them.
#
# MUTATION-VERIFIED: charging `polls=$((polls - 1))` in the fallback arm makes
# the 200-poll budget last ~200s, and this case hits the outer bound. Charging
# `polls=$((polls - 200))` ends the wait after one trip, and the count fails.
test_integer_only_sleep_fallback_is_charged_a_second() {
    if ! have_outer_bound; then
        skip_test "timeout(1) unavailable to bound the TEST itself"
        return 0
    fi
    if ! have_bashpid; then
        skip_test "bash has no BASHPID (3.2), so the watcher cannot be singled out"
        return 0
    fi
    local stub real_sleep log out elapsed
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
exec '$real_sleep' "\$@"
STUB
    command chmod +x "$stub/sleep"
    out="$(outer_bound 20 "$(stop_watcher_script 's=$!' "$log" "
        PATH='$stub':\$PATH
        start=\$SECONDS
        bounded_run 1 true
        printf 'rc=%s elapsed=%s\\n' \"\$?\" \"\$((SECONDS - start))\"
    ")")"
    assert_equals "1" "$(command wc -l <"$log" | command tr -d ' ')" \
        "staging: the watcher was stopped before \$ready (got: $out)"
    assert_equals "2" "$(command grep -cx '0.01' "$stub/rejected" 2>/dev/null)" \
        "the 200-poll budget buys exactly two fallback trips at 100 polls each"
    assert_contains "$out" "rc=0" "the call returned the subject's status (got: $out)"
    assert_not_contains "$out" "TIMEDOUT" "an integer-only sleep does not stretch the wait ~100x"
    elapsed="${out##*elapsed=}"
    case "$elapsed" in '' | *[!0-9]*) elapsed=99 ;; esac
    # Two 1s fallback sleeps, plus fork slack.
    assert_true "[ '$elapsed' -le 5 ]" \
        "each fallback sleep is charged a second, capping the wait near the bound (got: $out)"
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
    local log out elapsed
    log="$(command mktemp)" || return 1
    # `wait "$s"` is the watcher's first statement after it publishes $ready.
    # The 1s subject keeps the parent's TERM from racing the stop, so the
    # watcher is always stopped, not exiting, when the teardown reaches it.
    out="$(outer_bound 20 "$(stop_watcher_script 'wait "$s"' "$log" "
        start=\$SECONDS
        bounded_run 10 sleep 1
        printf 'rc=%s elapsed=%s\\n' \"\$?\" \"\$((SECONDS - start))\"
    ")")"
    assert_equals "1" "$(command wc -l <"$log" | command tr -d ' ')" \
        "staging: the watcher was stopped after \$ready (got: $out)"
    assert_contains "$out" "rc=0" "the call returned the subject's status (got: $out)"
    elapsed="${out##*elapsed=}"
    case "$elapsed" in '' | *[!0-9]*) elapsed=99 ;; esac
    assert_true "[ '$elapsed' -le 2 ]" \
        "a watcher stopped after \$ready is released at once (got: $out)"
    kill_logged_pids "$log"
}

# The 2s escalation `sleep` on the TIMEOUT path must be reaped too.
# test_watcher_sleep_is_reaped covers only the fast path, and a fixed `sleep 2`
# cannot be counted by a unique value. So a PATH-stub `sleep` logs its own pid
# and args, then execs the real sleep in place. The subject runs the real sleep
# by absolute path, so only the watcher's sleeps are logged. It also lingers
# 0.5s on TERM: a subject that dies at once lets the teardown KILL the stub
# before it has logged anything, and the case would assert nothing.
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
    command cat >"$stub/subject" <<SUBJECT
trap '"$real_sleep" 0.5; exit 1' TERM
'$real_sleep' 30 &
wait
SUBJECT
    out="$(outer_bound 30 "
        source '$BR'
        PATH='$stub':\$PATH
        bounded_run 1 '$REAL_BASH' '$stub/subject'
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

run_test test_capture_returns_when_a_grandchild_survives \
    "the capture returns when a grandchild outlives the bound (#961)"
run_test test_no_long_lived_orphan_holds_the_pipe \
    "no backgrounded grandchild holds the capture open (#961)"
run_test test_fast_command_is_not_delayed \
    "a fast command is not held for the full bound (note 1)"
run_test test_exit_status_is_the_subjects \
    "the subject's own exit status is returned"
run_test test_stderr_is_relayed \
    "the subject's stderr is relayed to a 2>&1 caller"
run_test test_streams_stay_apart \
    "stdout and stderr are relayed apart, never merged (#1424)"
run_test test_available_requires_the_relay \
    "bounded_run_available is false when cat (the output relay) is missing (#1097)"
run_test test_watcher_teardown_runs_no_inherited_exit_trap \
    "the watcher teardown never runs the caller's EXIT trap (note 5, #1488)"
run_test test_watcher_sleep_is_reaped \
    "the watcher's sleep is reaped, not orphaned (note 5, #1488)"
run_test test_timeout_is_not_stretched_by_the_watcher \
    "a timed-out call is not held for the escalation sleep (note 5, #1488)"
run_test test_unwritable_ready_does_not_hold_the_bound \
    "an unwritable ready file ends the watcher, not the bound (note 5, #1488)"
run_test test_unwritable_ready_reaps_the_sleep_in_posix_mode \
    "under set -o posix, an unwritable ready file still reaps the sleep (note 5, #1488)"
run_test test_watcher_stopped_before_ready_is_bounded \
    "a watcher stopped before \$ready neither spins nor holds the caller (#1508)"
run_test test_odd_bound_spellings_still_cap_the_wait \
    "fractional and zero-padded bounds still reach the poll budget (#1508)"
run_test test_integer_only_sleep_fallback_is_charged_a_second \
    "an integer-only sleep's fallback is charged a full second of budget"
run_test test_runs_under_posix_sh \
    "the helper sources and runs under POSIX sh, as the justfile uses it (#1508)"
run_test test_watcher_stopped_after_ready_is_bounded \
    "a watcher stopped after \$ready is released by CONT (#1508)"
run_test test_timeout_escalation_sleep_is_reaped \
    "a timed-out call leaves no escalation sleep behind (#1508)"

generate_report
