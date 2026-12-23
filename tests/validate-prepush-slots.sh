#!/usr/bin/env bash
# bin/prepush-slots.sh — at most N pre-push suites at once on a host (#1604).
#
# What is pinned, most of it through the real bin/prepush-quality-gates.sh with
# the suite replaced by a stub (PREPUSH_RUN_ALL):
#   - concurrent pushes never run more than N suites, and every suite runs
#   - a slot left by a SIGKILLed push, or whose pid was reused, is reclaimed, but
#     not while that push's suite still runs
#   - Ctrl-C ends the suite too and frees the slot, but a signal to the hook alone
#     leaves the slot held until the suite ends
#   - a live pid that `ps` cannot describe still holds its slot
#   - a slot that changed hands while being reclaimed is left alone
#   - a wait that runs out, or an unusable slot directory, still runs the suite
#   - a push on an idle host takes a slot without waiting and leaves none behind
#
# Every case uses its own slot directory, never the host's real one: this suite
# itself runs inside a pre-push that holds a slot there.
#
# Pure bash + coreutils + ps; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WRAPPER="$REPO_ROOT/bin/prepush-quality-gates.sh"
REAL_BASH="$(command -v bash)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

# shellcheck source=bin/prepush-slots.sh
source "$REPO_ROOT/bin/prepush-slots.sh"

test_suite "pre-push slots (#1604)"

unset LIBRARIAN_PREPUSH_SLOTS LIBRARIAN_PREPUSH_SLOT_WAIT LIBRARIAN_PREPUSH_SLOT_DIR \
    LIBRARIAN_PREPUSH_SERIAL

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/prepush-slots-test.XXXXXX")"
HELPERS=""
HELD="" # a stub suite that runs until it is signalled
cleanup() {
    # TERM, so that the stub ends its sleep too. Its hook then ends by itself.
    [ -z "$HELD" ] || kill -TERM "$HELD" 2>/dev/null || :
    # shellcheck disable=SC2086  # a list of pids
    [ -z "$HELPERS" ] || { kill -KILL $HELPERS && wait $HELPERS; } 2>/dev/null || :
    command rm -rf "$SANDBOX"
}
trap cleanup EXIT

# The stub suite: note how many suites are running, then hold for a moment.
# MEET=<n> holds until n are running at once (or 20 s), so that "they overlap"
# does not depend on the machine's speed. HOLD=1 holds until killed.
STUB="$SANDBOX/run-all-stub.sh"
cat >"$STUB" <<'STUB_EOF'
#!/usr/bin/env bash
count() { set -- "$RUNS"/running.*; [ -e "$1" ] && echo "$#" || echo 0; }
: >"$RUNS/running.$$"
echo "$$" >"$RUNS/stub-pid"
count >>"$RUNS/seen"
if [ -n "${HOLD:-}" ]; then
    # Not exec: the suite must still look like run-all. Its sleep ends with it.
    trap 'kill "$!"; exit 143' TERM INT
    sleep 60 &
    wait
fi
i=0
while [ -n "${MEET:-}" ] && [ "$i" -lt 200 ] && [ ! -e "$RUNS/met" ]; do
    [ "$(count)" -lt "$MEET" ] || : >"$RUNS/met"
    sleep 0.1
    i=$((i + 1))
done
[ -n "${MEET:-}" ] || sleep 0.5
count >>"$RUNS/seen"
rm -f "$RUNS/running.$$"
echo ran >>"$RUNS/ran"
exit "${STUB_RC:-0}"
STUB_EOF

# fresh <name> — an empty slot directory ($D) and stub log directory ($RUNS).
fresh() {
    D="$SANDBOX/$1/slots"
    RUNS="$SANDBOX/$1/runs"
    command mkdir -p "$D" "$RUNS"
    export RUNS
}

# push [VAR=value...] — one push through the real wrapper. FULL skips the range
# computation, and no remote name means nothing is recorded. The wait is short of
# the default so that a slot which is never freed fails a case, not stalls it.
push() {
    env LIBRARIAN_PREPUSH_FULL=1 LIBRARIAN_PREPUSH_SLOT_WAIT=60 PREPUSH_RUN_ALL="$STUB" LIBRARIAN_PREPUSH_SLOT_DIR="$D" \
        "$@" "$REAL_BASH" "$WRAPPER" </dev/null 2>&1
}

# pushes <count> [VAR=value...] — that many at once; wait for all of them.
pushes() {
    local n="$1" i=0 pids=""
    shift
    while [ "$i" -lt "$n" ]; do
        push "$@" >"$RUNS/out.$i" &
        pids="$pids $!"
        i=$((i + 1))
    done
    for i in $pids; do wait "$i" || :; done
}

most_at_once() { command sort -n "$RUNS/seen" | command tail -n 1; }
suites_run() { command wc -l <"$RUNS/ran" | command tr -d ' '; }

# live_holder — set $LIVE to the pid of a process that looks like the hook.
live_holder() {
    "$REAL_BASH" -c 'exec -a prepush-quality-gates.sh sleep 120' >/dev/null 2>&1 &
    LIVE=$!
    HELPERS="$HELPERS $LIVE"
    local i=0
    while [ "$i" -lt 100 ]; do
        case "$(command ps -ww -o args= -p "$LIVE")" in prepush-quality-gates*) return 0 ;; esac
        command sleep 0.1
        i=$((i + 1))
    done
    fail_test "the fake holder never started"
}

# dead_pid — set $DEAD to a pid that has just exited.
dead_pid() {
    command true &
    DEAD=$!
    wait "$DEAD" || :
}

test_no_more_than_n_run_at_once() {
    fresh cap
    pushes 6 LIBRARIAN_PREPUSH_SLOTS=2
    assert_equals "6" "$(suites_run)" "every push ran its suite"
    assert_true "[ $(most_at_once) -le 2 ]" "never more than 2 at once (saw $(most_at_once))"
    assert_contains "$(command cat "$RUNS"/out.*)" "waiting for a pre-push slot, 2 of 2 in use" \
        "a push that waits says so"
    assert_contains "$(command cat "$RUNS"/out.*)" "got a pre-push slot after" "and says when it is over"
    assert_equals "" "$(command ls -A "$D")" "no slot is left behind"
}

test_n_really_run_at_once() {
    # The other bound: a cap of 2 must not turn into one at a time.
    fresh both
    pushes 2 LIBRARIAN_PREPUSH_SLOTS=2 MEET=2
    assert_equals "2" "$(most_at_once)" "2 slots let 2 suites run together"
}

test_without_the_cap_they_overlap() {
    # The control: the same pushes do overlap when nothing stops them.
    fresh control
    pushes 4 LIBRARIAN_PREPUSH_SLOTS=0 MEET=4
    assert_equals "4" "$(most_at_once)" "LIBRARIAN_PREPUSH_SLOTS=0 lets all 4 run at once"
}

test_a_killed_push_frees_its_slot() {
    local hook suite i=0 out
    fresh killed
    # Not through push(): $! must be the hook itself. TMPDIR, because a SIGKILLed
    # hook cannot remove its own temp file.
    TMPDIR="$SANDBOX" LIBRARIAN_PREPUSH_FULL=1 PREPUSH_RUN_ALL="$STUB" LIBRARIAN_PREPUSH_SLOT_DIR="$D" \
        LIBRARIAN_PREPUSH_SLOTS=1 HOLD=1 "$REAL_BASH" "$WRAPPER" </dev/null >/dev/null 2>&1 &
    hook=$!
    while [ ! -s "$RUNS/stub-pid" ] && [ "$i" -lt 200 ]; do
        command sleep 0.1
        i=$((i + 1))
    done
    suite="$(command cat "$RUNS/stub-pid")"
    HELD="$suite"
    assert_equals "$hook" "$(command readlink "$D/slot.0")" "the running push holds the slot"
    kill -KILL "$hook"
    wait "$hook" 2>/dev/null || :
    assert_equals "$hook" "$(command readlink "$D/slot.0")" "SIGKILL leaves the slot behind"
    # The suite did not get the signal and runs on, so the slot is still in use.
    assert_true "kill -0 $suite" "the suite outlives the hook"
    out="$(push LIBRARIAN_PREPUSH_SLOTS=1 LIBRARIAN_PREPUSH_SLOT_WAIT=2)"
    assert_not_contains "$out" "reclaimed" "a slot whose suite still runs is not reclaimed"
    assert_contains "$out" "no pre-push slot after" "the next push waits for it"
    assert_equals "$hook" "$(command readlink "$D/slot.0")" "and leaves it in place"
    kill -TERM "$suite"
    i=0
    while kill -0 "$suite" 2>/dev/null && [ "$i" -lt 200 ]; do
        command sleep 0.1
        i=$((i + 1))
    done
    HELD=""
    out="$(push LIBRARIAN_PREPUSH_SLOTS=1 LIBRARIAN_PREPUSH_SLOT_WAIT=5)"
    assert_contains "$out" "reclaimed a pre-push slot left by pid $hook" "once the suite has ended it is reclaimed"
    assert_not_contains "$out" "waiting for" "without waiting"
    assert_equals "2" "$(suites_run)" "both pushes ran their suite"
    assert_equals "" "$(command ls -A "$D")" "and no record of the dead suite is left"
}

test_a_suite_seen_only_under_the_guard_keeps_the_slot() {
    # The first look misses the suite, the one under the guard sees it.
    local kept
    fresh late-suite
    dead_pid
    command ln -s "$DEAD" "$D/slot.0"
    kept="$(
        looks=0
        _prepush_suite_alive() {
            looks=$((looks + 1))
            [ "$looks" -gt 1 ]
        }
        _prepush_reclaim "$D/slot.0"
        command printf '%s after %s looks' "$(command readlink "$D/slot.0")" "$looks"
    )"
    assert_equals "$DEAD after 2 looks" "$kept" "the slot is kept"
}

test_the_suite_gets_its_arguments_in_a_slot() {
    local echo_args="$SANDBOX/run-all-args.sh" want
    fresh args
    command printf '#!/usr/bin/env bash\nprintf "[%%s]" "$@"\nexit 3\n' >"$echo_args"
    want="[--parallel][--changed-files][a list] rc=3"
    assert_equals "$want" "$(
        LIBRARIAN_PREPUSH_SLOT_DIR="$D" LIBRARIAN_PREPUSH_SLOTS=1 prepush_slot_take
        rc=0
        prepush_slot_run "$echo_args" --parallel --changed-files "a list" || rc=$?
        [ -L "$D/suite.0.$$" ] && command printf ' rc=%s' "$rc"
    )" "arguments and status pass through, and the suite is recorded"
    assert_equals "$want" "$(
        _PREPUSH_SLOT="$D/missing/slot.0" rc=0
        prepush_slot_run "$echo_args" --parallel --changed-files "a list" || rc=$?
        command printf ' rc=%s' "$rc"
    )" "a record that cannot be made does not stop the suite"
}

test_a_reused_suite_pid_does_not_hold_a_slot() {
    local other
    fresh reused-suite
    command sleep 120 >/dev/null 2>&1 &
    other=$!
    HELPERS="$HELPERS $other"
    dead_pid
    command ln -s "$DEAD" "$D/slot.0"
    command ln -s "$other" "$D/suite.0.$DEAD"
    assert_contains "$(push LIBRARIAN_PREPUSH_SLOTS=1 LIBRARIAN_PREPUSH_SLOT_WAIT=5)" \
        "reclaimed a pre-push slot left by pid $DEAD" \
        "a live pid that is not a suite does not keep a dead push's slot"
}

test_a_reused_hook_pid_does_not_free_a_running_suites_slot() {
    # This process stands for both hooks: the dead one whose suite runs on in slot 0,
    # and a later one that got the same pid.
    local i=0 taken
    fresh reused-hook
    command ln -s "$$" "$D/slot.0"
    (_PREPUSH_SLOT="$D/slot.0" && HOLD=1 prepush_slot_run "$STUB") >/dev/null 2>&1 &
    while [ ! -s "$RUNS/stub-pid" ] && [ "$i" -lt 200 ]; do
        command sleep 0.1
        i=$((i + 1))
    done
    HELD="$(command cat "$RUNS/stub-pid")"
    taken="$(
        LIBRARIAN_PREPUSH_SLOT_DIR="$D" LIBRARIAN_PREPUSH_SLOTS=2 prepush_slot_take
        command printf '%s' "$_PREPUSH_SLOT"
        prepush_slot_run -c : run-all
        prepush_slot_release
    )"
    assert_equals "$D/slot.1" "$taken" "the later push takes the other slot"
    assert_true "[ ! -L $D/slot.1 ]" "and frees it"
    assert_equals "" "$(_prepush_reclaim "$D/slot.0")" "slot 0 is not reclaimed"
    assert_equals "$$" "$(command readlink "$D/slot.0")" "while the first suite runs"
    kill -TERM "$HELD"
    assert_true "gone $HELD" "the first suite ends"
    HELD=""
    assert_contains "$(_prepush_reclaim "$D/slot.0")" "reclaimed" "and then it is"
    assert_equals "" "$(command ls -A "$D")" "leaving nothing behind"
}

test_a_reused_pid_does_not_hold_a_slot() {
    local other
    fresh reused
    command sleep 120 >/dev/null 2>&1 &
    other=$!
    HELPERS="$HELPERS $other"
    command ln -s "$other" "$D/slot.0"
    assert_contains "$(push LIBRARIAN_PREPUSH_SLOTS=1 LIBRARIAN_PREPUSH_SLOT_WAIT=5)" \
        "reclaimed a pre-push slot left by pid $other" \
        "a live pid that is not a pre-push hook is stale"
}

# ps_stub <body> — a directory holding a `ps` that runs <body>; prints its path.
ps_stub() {
    command mkdir -p "$SANDBOX/ps"
    command printf '#!/usr/bin/env sh\n%s\n' "$1" >"$SANDBOX/ps/ps"
    command chmod +x "$SANDBOX/ps/ps"
    command printf '%s' "$SANDBOX/ps"
}

test_our_own_pid_does_not_hold_a_slot() {
    # A dead push can have had the pid this one has now. ps then describes us, and
    # we do look like a pre-push hook.
    local stub
    fresh own
    stub="$(ps_stub 'echo bash bin/prepush-quality-gates.sh')"
    command ln -s "$$" "$D/slot.0"
    command ln -s "$$" "$D/reclaim"
    assert_equals "$D/slot.0" "$(
        PATH="$stub:$PATH" LIBRARIAN_PREPUSH_SLOT_DIR="$D" LIBRARIAN_PREPUSH_SLOTS=1 \
            LIBRARIAN_PREPUSH_SLOT_WAIT=5
        prepush_slot_take >"$RUNS/out"
        command printf '%s' "$_PREPUSH_SLOT"
    )" "the slot is taken"
    assert_contains "$(command cat "$RUNS/out")" "reclaimed a pre-push slot left by pid $$" "after reclaiming it"
}

test_an_undescribed_live_pid_holds_its_slot() {
    # The holder does not look like a hook, so a stub that is not used fails this.
    local body stub other
    fresh undescribed
    command sleep 120 >/dev/null 2>&1 &
    other=$!
    HELPERS="$HELPERS $other"
    command ln -s "$other" "$D/slot.0"
    for body in 'exit 1' 'exit 0'; do
        stub="$(ps_stub "$body")"
        (PATH="$stub:$PATH" && _prepush_reclaim "$D/slot.0")
        assert_equals "$other" "$(command readlink "$D/slot.0")" "ps doing '$body': the slot is kept"
    done
}

# held_push [command...] — start a push whose suite runs until it is signalled, in its
# own process group, as from a terminal. A command given must exec the rest of its
# arguments, so that $! is the hook. Sets $HOOK and $SUITE.
held_push() {
    local i=0
    set -m
    TMPDIR="$SANDBOX" LIBRARIAN_PREPUSH_FULL=1 PREPUSH_RUN_ALL="$STUB" LIBRARIAN_PREPUSH_SLOT_DIR="$D" \
        LIBRARIAN_PREPUSH_SLOTS=1 HOLD=1 "$@" "$REAL_BASH" "$WRAPPER" </dev/null >/dev/null 2>&1 &
    HOOK=$!
    set +m
    while [ ! -s "$RUNS/stub-pid" ] && [ "$i" -lt 200 ]; do
        command sleep 0.1
        i=$((i + 1))
    done
    SUITE="$(command cat "$RUNS/stub-pid")"
    HELD="$SUITE"
    assert_equals "$HOOK" "$(command readlink "$D/slot.0")" "the running push holds the slot"
}

# gone <pid> — wait up to 20 s for it to end.
gone() {
    local i=0
    while kill -0 "$1" 2>/dev/null; do
        [ "$i" -lt 200 ] || return 1
        command sleep 0.1
        i=$((i + 1))
    done
}

test_ctrl_c_ends_the_suite_and_frees_the_slot() {
    # A terminal signals the whole group. A suite in the background would ignore it.
    # If this test run was itself started with `&` from a script, SIGINT is ignored
    # here and in every child, and bash cannot undo that. perl can.
    local ended=no
    if ! command -v perl >/dev/null 2>&1; then
        skip_test "no perl to restore the default SIGINT action"
        return
    fi
    fresh ctrl-c
    # shellcheck disable=SC2016  # perl's variables
    held_push perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV or die' --
    kill -INT -- "-$HOOK"
    gone "$SUITE" && ended=yes
    # TERM, so that the stub ends its sleep too.
    kill -TERM "$SUITE" 2>/dev/null || :
    wait "$HOOK" 2>/dev/null || :
    HELD=""
    assert_equals "yes" "$ended" "the suite got the signal"
    assert_equals "" "$(command ls -A "$D")" "and the slot is free"
}

test_a_terminated_push_keeps_its_slot_while_its_suite_runs() {
    # bash runs the EXIT trap at once on TERM, without waiting for the suite.
    local rc=0 out
    fresh terminated
    held_push
    kill -TERM "$HOOK"
    wait "$HOOK" 2>/dev/null || rc=$?
    assert_equals "143" "$rc" "the hook died of SIGTERM"
    assert_true "kill -0 $SUITE" "its suite runs on"
    assert_equals "$HOOK" "$(command readlink "$D/slot.0")" "so the slot is still held"
    kill -TERM "$SUITE"
    assert_true "gone $SUITE" "the suite ends"
    HELD=""
    out="$(push LIBRARIAN_PREPUSH_SLOTS=1 LIBRARIAN_PREPUSH_SLOT_WAIT=5)"
    assert_contains "$out" "reclaimed a pre-push slot left by pid $HOOK" "and the next push takes the slot"
    assert_equals "" "$(command ls -A "$D")" "leaving nothing behind"
}

test_waiters_share_one_reclaimed_slot() {
    fresh stampede
    dead_pid
    command ln -s "$DEAD" "$D/slot.0"
    pushes 5 LIBRARIAN_PREPUSH_SLOTS=1
    assert_equals "5" "$(suites_run)" "every push ran"
    assert_equals "1" "$(most_at_once)" "one at a time, though all of them saw the dead holder"
}

test_a_slot_that_changed_hands_is_kept() {
    local kept
    fresh handover
    live_holder
    dead_pid
    command ln -s "$DEAD" "$D/slot.0"
    kept="$(
        # The first look finds the holder dead. Before the second, another push
        # reclaims the slot and takes it.
        looks=0
        _prepush_holder_alive() {
            looks=$((looks + 1))
            [ "$looks" -eq 1 ] || { [ "$1" = "$LIVE" ] && return 0 || return 1; }
            command rm -f "$D/slot.0"
            command ln -s "$LIVE" "$D/slot.0"
            return 1
        }
        _prepush_reclaim "$D/slot.0"
        command readlink "$D/slot.0"
    )"
    assert_equals "$LIVE" "$kept" "the new holder keeps its slot"
}

test_an_abandoned_guard_is_cleared() {
    fresh guard
    dead_pid
    command ln -s "$DEAD" "$D/slot.0"
    command ln -s "$DEAD" "$D/reclaim"
    assert_contains "$(push LIBRARIAN_PREPUSH_SLOTS=1 LIBRARIAN_PREPUSH_SLOT_WAIT=10)" \
        "reclaimed a pre-push slot" "a guard left by a dead push does not block reclaiming"
}

test_a_live_guard_is_respected() {
    fresh busy
    live_holder
    dead_pid
    command ln -s "$DEAD" "$D/slot.0"
    command ln -s "$LIVE" "$D/reclaim"
    _prepush_reclaim "$D/slot.0"
    assert_equals "$LIVE" "$(command readlink "$D/reclaim")" "the guard of a push still reclaiming is kept"
    assert_equals "$DEAD" "$(command readlink "$D/slot.0")" "and the slot is left to that push"
}

test_release_only_frees_its_own_slot() {
    local rc=0
    fresh release
    live_holder
    prepush_slot_release || rc=$?
    assert_equals "0" "$rc" "releasing with none held is fine"
    LIBRARIAN_PREPUSH_SLOT_DIR="$D" LIBRARIAN_PREPUSH_SLOTS=1 prepush_slot_take
    assert_equals "$$" "$(command readlink "$D/slot.0")" "the slot is ours"
    command ln -sfn "$LIVE" "$D/slot.0"
    prepush_slot_release
    assert_equals "$LIVE" "$(command readlink "$D/slot.0")" "a slot that is no longer ours is kept"
    prepush_slot_release || rc=$?
    assert_equals "0" "$rc" "releasing twice is fine"
}

test_the_slot_is_freed_when_the_suite_ends() {
    # Not when the hook exits: recording the pass comes in between, and pushes.
    local body
    fresh ends
    body="$(command sed -n '/^run_suite() {/,/^}/p' "$WRAPPER")"
    assert_contains "$body" "prepush_slot_take" "run_suite was found in the hook"
    assert_equals "3 free" "$(
        eval "$body"
        clean_head() { :; }
        # shellcheck disable=SC2034  # read by run_suite
        RUN_ALL="$STUB" mode="" skip_log="" tested_head=""
        export STUB_RC=3 LIBRARIAN_PREPUSH_SLOT_DIR="$D" LIBRARIAN_PREPUSH_SLOTS=1
        rc=0
        run_suite || rc=$?
        [ -L "$D/slot.0" ] && echo "$rc held" || echo "$rc free"
    )" "run_suite returns the suite's status with the slot already free"
}

test_a_wait_that_runs_out_still_runs() {
    local out rc=0
    fresh timeout
    live_holder
    command ln -s "$LIVE" "$D/slot.0"
    out="$(push LIBRARIAN_PREPUSH_SLOTS=1 LIBRARIAN_PREPUSH_SLOT_WAIT=1 STUB_RC=3)" || rc=$?
    assert_contains "$out" "no pre-push slot after" "it says the wait ran out"
    assert_contains "$out" "running anyway" "and that the suite runs"
    assert_equals "1" "$(suites_run)" "the suite ran"
    assert_equals "3" "$rc" "and its status is the hook's"
    assert_equals "$LIVE" "$(command readlink "$D/slot.0")" "the holder keeps its slot"
}

test_the_waiting_line_is_not_repeated_every_poll() {
    # Polls come once a second, the line once per 60 s.
    local out
    fresh once
    live_holder
    command ln -s "$LIVE" "$D/slot.0"
    out="$(push LIBRARIAN_PREPUSH_SLOTS=1 LIBRARIAN_PREPUSH_SLOT_WAIT=3)"
    assert_contains "$out" "no pre-push slot after" "it waited to the end"
    assert_equals "1" "$(command printf '%s\n' "$out" | command grep -c 'waiting for a pre-push slot')" \
        "and said so once"
}

test_an_unusable_directory_still_runs() {
    local out
    fresh unusable
    command rmdir "$D"
    : >"$D"
    out="$(push)"
    assert_contains "$out" "cannot use the slot directory $D" "a file in its place is reported"
    command rm -f "$D"
    command ln -s "$RUNS" "$D"
    out="$(push)"
    assert_contains "$out" "cannot use the slot directory $D" "so is a symlink, which someone else could aim"
    assert_equals "2" "$(suites_run)" "the suite ran both times"
}

test_slots_that_cannot_be_made_do_not_cost_the_wait() {
    # A plain file in the slot's place: ln fails, though nobody holds the slot.
    local out
    fresh unmakeable
    : >"$D/slot.0"
    out="$(push LIBRARIAN_PREPUSH_SLOTS=1 LIBRARIAN_PREPUSH_SLOT_WAIT=20)"
    assert_contains "$out" "cannot make a slot in $D, running without a slot" "the real cause is given"
    assert_not_contains "$out" "in use" "and not that the slot is in use"
    assert_equals "1" "$(suites_run)" "the suite ran"
}

test_a_passing_slot_failure_does_not_cost_the_slot() {
    # 2 is "no slot made, though none is held". Only twice in a row means that
    # slots cannot be made here: a held slot (1) in between starts the count again.
    local got
    fresh passing
    got="$(
        LIBRARIAN_PREPUSH_SLOT_DIR="$D" LIBRARIAN_PREPUSH_SLOTS=1 LIBRARIAN_PREPUSH_SLOT_WAIT=20
        tries=0
        _prepush_try() {
            tries=$((tries + 1))
            case "$tries" in
                1 | 3) return 2 ;;
                2) return 1 ;;
            esac
            _PREPUSH_SLOT="$1/slot.0"
        }
        prepush_slot_take >"$RUNS/out"
        command printf '%s after %s tries' "$_PREPUSH_SLOT" "$tries"
    )"
    assert_equals "$D/slot.0 after 4 tries" "$got" "the push gets a slot"
    assert_not_contains "$(command cat "$RUNS/out")" "cannot make a slot" "and does not give up on slots"
}

test_an_idle_push_does_not_wait() {
    local out rc=0
    fresh idle
    out="$(push STUB_RC=1)" || rc=$?
    assert_not_contains "$out" "slot" "nothing is said about slots"
    assert_equals "1" "$rc" "a red suite is still red"
    assert_equals "" "$(command ls -A "$D")" "and its slot is freed"
}

# default_slots <cores> — how many slots a push sees with nothing configured.
default_slots() {
    (
        eval "_prepush_cores() { command printf '%s' '$1'; }"
        LIBRARIAN_PREPUSH_SLOT_DIR="$D" LIBRARIAN_PREPUSH_SLOT_WAIT=0
        n=0
        while [ "$n" -lt 20 ]; do
            _PREPUSH_SLOT=""
            prepush_slot_take >/dev/null
            [ -n "$_PREPUSH_SLOT" ] || break
            command ln -sfn "$LIVE" "$_PREPUSH_SLOT"
            n=$((n + 1))
        done
        command rm -f "$D"/slot.*
        command printf '%s' "$n"
    )
}

test_the_default_is_a_quarter_of_the_cores() {
    fresh default
    live_holder
    assert_equals "2" "$(default_slots 10)" "10 cores: 2"
    assert_equals "4" "$(default_slots 16)" "16 cores: 4"
    assert_equals "1" "$(default_slots 2)" "2 cores: still 1"
    assert_true "[ $(_prepush_cores) -ge 1 ]" "the real core count is a number"
}

# cores_with <getconf body> <sysctl body> — what _prepush_cores says when those
# two commands are these sh scripts.
cores_with() {
    local bin="$SANDBOX/cores-bin"
    command mkdir -p "$bin"
    command printf '#!/usr/bin/env sh\n%s\n' "$1" >"$bin/getconf"
    command printf '#!/usr/bin/env sh\n%s\n' "$2" >"$bin/sysctl"
    command chmod +x "$bin/getconf" "$bin/sysctl"
    (PATH="$bin:$PATH" && _prepush_cores)
}

test_the_core_count_falls_back() {
    assert_equals "12" "$(cores_with 'echo 12' 'echo 8')" "getconf is asked first"
    assert_equals "8" "$(cores_with 'exit 1' 'echo 8')" "sysctl when getconf fails"
    assert_equals "1" "$(cores_with 'exit 1' 'exit 1')" "1 when both fail"
    assert_equals "1" "$(cores_with 'echo undefined' 'echo 8')" "1 when the answer is not a number"
}

test_a_bad_setting_is_reported() {
    local out
    fresh bad
    out="$(push LIBRARIAN_PREPUSH_SLOTS=two LIBRARIAN_PREPUSH_SLOT_WAIT=-5)"
    assert_contains "$out" "LIBRARIAN_PREPUSH_SLOTS=two is not a usable number" "slots"
    assert_contains "$out" "LIBRARIAN_PREPUSH_SLOT_WAIT=-5 is not a usable number, using 600" "wait"
    assert_equals "1" "$(suites_run)" "and the suite runs"
    out="$(push LIBRARIAN_PREPUSH_SLOTS=09 LIBRARIAN_PREPUSH_SLOT_WAIT=1234567)"
    assert_not_contains "$out" "LIBRARIAN_PREPUSH_SLOTS" "09 is nine, not a bad octal number"
    assert_contains "$out" "LIBRARIAN_PREPUSH_SLOT_WAIT=1234567 is not a usable number, using 600" "too long"
    assert_equals "9" "$(_prepush_number X 09 1)" "and nine is what it reads as"
}

run_test test_no_more_than_n_run_at_once "concurrent pushes: at most N suites at once"
run_test test_n_really_run_at_once "concurrent pushes: N suites do run together"
run_test test_without_the_cap_they_overlap "control: with the cap off they overlap"
run_test test_a_killed_push_frees_its_slot "a SIGKILLed push's slot is reclaimed once its suite ends"
run_test test_a_suite_seen_only_under_the_guard_keeps_the_slot "a suite seen only under the guard keeps the slot"
run_test test_the_suite_gets_its_arguments_in_a_slot "the suite gets its arguments and runs, recorded or not"
run_test test_a_reused_suite_pid_does_not_hold_a_slot "a reused suite pid does not hold a slot"
run_test test_a_reused_hook_pid_does_not_free_a_running_suites_slot "a reused hook pid does not free a running suite's slot"
run_test test_a_reused_pid_does_not_hold_a_slot "a reused pid does not hold a slot"
run_test test_our_own_pid_does_not_hold_a_slot "a stale slot with our own pid is reclaimed"
run_test test_an_undescribed_live_pid_holds_its_slot "a live pid that ps cannot describe holds its slot"
run_test test_ctrl_c_ends_the_suite_and_frees_the_slot "Ctrl-C ends the suite and frees the slot"
run_test test_a_terminated_push_keeps_its_slot_while_its_suite_runs "a terminated push keeps its slot while its suite runs"
run_test test_waiters_share_one_reclaimed_slot "several waiters, one stale slot: still one at a time"
run_test test_a_slot_that_changed_hands_is_kept "a slot that changed hands is not removed"
run_test test_an_abandoned_guard_is_cleared "an abandoned reclaim guard is cleared"
run_test test_a_live_guard_is_respected "a reclaim guard whose holder is alive is kept"
run_test test_release_only_frees_its_own_slot "release frees only its own slot, and is safe to repeat"
run_test test_the_slot_is_freed_when_the_suite_ends "the slot is freed when the suite ends, before recording"
run_test test_a_wait_that_runs_out_still_runs "a wait that runs out runs the suite and says so"
run_test test_the_waiting_line_is_not_repeated_every_poll "the waiting line is printed once, not at every poll"
run_test test_an_unusable_directory_still_runs "an unusable slot directory runs the suite and says so"
run_test test_slots_that_cannot_be_made_do_not_cost_the_wait "slots that cannot be made: the suite runs at once"
run_test test_a_passing_slot_failure_does_not_cost_the_slot "a passing slot failure does not cost the push its slot"
run_test test_an_idle_push_does_not_wait "an idle push neither waits nor leaves a slot"
run_test test_the_default_is_a_quarter_of_the_cores "the default is a quarter of the cores, at least 1"
run_test test_the_core_count_falls_back "the core count: getconf, then sysctl, then 1"
run_test test_a_bad_setting_is_reported "a bad setting is reported and replaced"

generate_report
