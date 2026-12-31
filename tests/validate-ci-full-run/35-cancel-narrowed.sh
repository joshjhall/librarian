# shellcheck shell=bash
# Cancel: an in-flight NARROWED attempt can only end red, so it is cancelled and
# re-run in full instead of waited out (#1860). Nothing else is ever cancelled.
#
# Sourced, not executed: dispatched by tests/validate-ci-full-run.sh, which
# defines $CFR and sources tests/lib/ci-full-run-sandbox.sh first.

# in_flight <view lines...> — run 300 is in flight. Its views come from the
# arguments, and after a re-run it passes on attempt 2. The clock moves 1 s a read,
# so --timeout-min 1 ends a run that should have been cancelled and was not.
in_flight() {
    reset "[$(run_json 300 in_progress "" pull_request 2026-12-07T11:00:00Z)]"
    command printf '%s\n' "$@" >"$SB/state/view.300"
    view_json completed success 2 >"$SB/state/view.300.rerun"
    command printf '1\n' >"$SB/state/clock-step"
}
# count <gh verb> — how many times the script called it.
count() { command grep -c "^$1" "$SB/state/gh.log" || true; }
# running <attempt> <job name> [run id] — that attempt of the run (default 300) has
# one job, still running. Reads without --attempt keep answering from jobs.<id>.
running() {
    command printf '{"jobs":[{"name":"%s","status":"in_progress","conclusion":""}]}\n' "$2" >"$SB/state/jobs.${3:-300}.a$1"
}

# mode_gone <attempt> [run id] — after one read, that attempt's jobs show no mode.
mode_gone() {
    command printf '{"jobs":[{"name":"Merge gate","status":"completed","conclusion":"failure"}]}\n' \
        >"$SB/state/jobs.${2:-300}.a$1.next"
}

test_in_flight_narrowed_run_is_cancelled_and_rerun() {
    need_jq || return 0
    # Without a cancel this run never completes, so only the cancel can pass.
    in_flight "$(view_json in_progress "" 1)"
    {
        view_json in_progress "" 1
        view_json completed cancelled 1
    } >"$SB/state/view.300.cancel"
    legs 300 narrowed
    run_cfr --repo o/r --timeout-min 1
    assert_exit 0 "$RC" "the full re-run passed"
    assert_contains "$OUT" "source=rerun" "reported as a re-run"
    assert_equals 1 "$(count 'run cancel 300 --repo o/r')" "cancelled once, in the named repo"
    assert_equals 1 "$(count 'run rerun 300')" "and re-run once"
    assert_contains "$(gh_log)" "run view 300 --attempt 1 --json jobs" "the mode was read from the attempt in flight"
}

test_in_flight_full_run_is_never_cancelled() {
    need_jq || return 0
    in_flight "$(view_json in_progress "" 1)" "$(view_json in_progress "" 1)" \
        "$(view_json in_progress "" 1)" "$(view_json completed success 1)"
    legs 300 full
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "the joined full run passed"
    assert_contains "$OUT" "source=joined" "reported as joined"
    assert_equals 0 "$(count 'run cancel')" "never cancelled"
    assert_equals 1 "$(count 'run view 300 --attempt 1 --json jobs')" "a full attempt's mode is read once"
}

test_unknown_mode_is_read_again_not_cancelled() {
    need_jq || return 0
    # Select has not decided at first; the legs appear on the second read.
    in_flight "$(view_json in_progress "" 1)"
    view_json completed cancelled 1 >"$SB/state/view.300.cancel"
    command printf 'Select CI tier (full / narrowed / prepush)\n' >"$SB/state/jobs.300"
    legs 300.next narrowed
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "cancelled once its legs were listed, then passed in full"
    assert_equals 2 "$(count 'run view 300 --attempt 1 --json jobs')" "the mode was read twice"
    assert_equals 1 "$(count 'run cancel')" "and cancelled once"

    # A mode that stays unknown is never cancelled.
    in_flight "$(view_json in_progress "" 1)" "$(view_json in_progress "" 1)" "$(view_json completed success 1)"
    legs 300 ""
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "a run of unknown mode was waited for"
    assert_equals 0 "$(count 'run cancel')" "and never cancelled"
}

test_in_flight_prepush_run_counts_once_started() {
    need_jq || return 0
    in_flight "$(view_json in_progress "" 1)" "$(view_json in_progress "" 1)" "$(view_json completed success 1)"
    command printf 'queued:Pre-push pass reused (prepush)\n' >"$SB/state/jobs.300"
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "the run was waited for"
    assert_equals 0 "$(count 'run cancel')" "a prepush job that has not started proves no mode"

    in_flight "$(view_json in_progress "" 1)"
    view_json completed cancelled 1 >"$SB/state/view.300.cancel"
    command printf 'Pre-push pass reused (prepush)\n' >"$SB/state/jobs.300"
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "re-run in full"
    assert_equals 1 "$(count 'run cancel')" "a started one is not a full run: cancelled"
}

test_in_flight_prepush_run_is_cancelled_while_running() {
    need_jq || return 0
    in_flight "$(view_json in_progress "" 1)"
    view_json completed cancelled 1 >"$SB/state/view.300.cancel"
    running 1 "Pre-push pass reused (prepush)"
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "re-run in full"
    assert_equals 1 "$(count 'run cancel')" "a prepush job still running is enough to cancel"
}

test_verdict_after_a_cancel_belongs_to_its_attempt() {
    need_jq || return 0
    # Someone else re-ran the run after our cancel, and that full attempt failed.
    # It is a real failure, not the attempt we cancelled.
    in_flight "$(view_json in_progress "" 1)"
    view_json completed failure 2 >"$SB/state/view.300.cancel"
    running 1 "Skill/agent quality gates (20-golem, narrowed)"
    legs 300 full
    run_cfr --timeout-min 1
    assert_equals 1 "$(count 'run cancel')" "attempt 1 was cancelled"
    assert_exit 1 "$RC" "the full attempt's failure is reported"
    assert_equals 0 "$(count 'run rerun')" "and not re-run"

    # The attempt we cancelled is re-run even if its jobs no longer show a mode,
    # which on attempt 2 would otherwise read as a full failure.
    in_flight "$(view_json in_progress "" 2)"
    view_json completed cancelled 2 >"$SB/state/view.300.cancel"
    view_json completed success 3 >"$SB/state/view.300.rerun"
    running 2 "Skill/agent quality gates (20-golem, narrowed)"
    mode_gone 2
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "the cancelled attempt was re-run in full"
    assert_equals 1 "$(count 'run rerun 300')" "once"

    # The same when the cancel call failed: it may have landed all the same.
    in_flight "$(view_json in_progress "" 2)" "$(view_json in_progress "" 2)" "$(view_json completed cancelled 2)"
    view_json completed success 3 >"$SB/state/view.300.rerun"
    running 2 "Skill/agent quality gates (20-golem, narrowed)"
    mode_gone 2
    command printf 'stub: no answer\n' >"$SB/state/refuse-cancel"
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "an attempt whose cancel failed was re-run in full"
}

test_a_second_narrowed_attempt_is_cancelled_too() {
    need_jq || return 0
    # After our cancel someone used "Re-run failed jobs": attempt 2 is narrowed too.
    in_flight "$(view_json in_progress "" 1)"
    {
        view_json in_progress "" 2
        view_json in_progress "" 2
        view_json completed cancelled 2
    } >"$SB/state/view.300.cancel"
    view_json completed success 3 >"$SB/state/view.300.rerun"
    running 1 "Skill/agent quality gates (20-golem, narrowed)"
    running 2 "Skill/agent quality gates (20-golem, narrowed)"
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "re-run in full"
    assert_equals 2 "$(count 'run cancel')" "each narrowed attempt was cancelled once"
    assert_equals 1 "$(count 'run rerun 300')" "with one re-run"
}

test_narrowed_attempt_joined_after_a_lost_race_is_cancelled() {
    need_jq || return 0
    # Our re-run was refused because someone else's attempt 2 had started. In the
    # `gone` pass its jobs show no mode once it is cancelled.
    local mode want
    for mode in narrowed gone full; do
        narrowed_then "$(view_json in_progress "" 2)" "$(view_json in_progress "" 2)" \
            "$(view_json in_progress "" 2)" "$(view_json completed cancelled 2)" \
            "$(view_json completed success 3)"
        : >"$SB/state/raced.100"
        legs 100 narrowed
        legs 100.raced "$mode"
        command mv "$SB/state/jobs.100.raced" "$SB/state/raced-jobs.100"
        if [ "$mode" = gone ]; then
            running 2 "Skill/agent quality gates (20-golem, narrowed)" 100
            mode_gone 2 100
        fi
        run_cfr
        want=0
        [ "$mode" = full ] || want=1
        assert_equals "$want" "$(count 'run cancel 100')" "$mode attempt: cancelled $want time(s)"
        assert_equals "$((want + 1))" "$(count 'run rerun 100')" "$mode attempt: $want re-run(s) after the refused one"
        assert_exit "$((1 - want))" "$RC" "$mode attempt: a full one that did not pass is a fail, a narrowed one is re-run"
    done
}

test_mode_is_read_from_the_attempt_that_finished() {
    need_jq || return 0
    # A narrowed attempt 1 is red, and someone re-runs it in full before its jobs
    # are read. The refused re-run then joins attempt 2, which passes.
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json completed success 2)"
    : >"$SB/state/raced.100"
    running 1 "Skill/agent quality gates (20-golem, narrowed)" 100
    legs 100 full
    run_cfr
    assert_exit 0 "$RC" "attempt 1 was judged by its own jobs, not by the newer attempt's"
    assert_contains "$OUT" "joining it" "and the newer attempt was joined"
}

test_our_own_rerun_is_never_cancelled() {
    need_jq || return 0
    # Its legs still read narrowed here, so only "we started it" protects it.
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json in_progress "" 2)" \
        "$(view_json in_progress "" 2)" "$(view_json completed success 2)"
    run_cfr
    assert_exit 0 "$RC" "the re-run passed"
    assert_equals 0 "$(count 'run cancel')" "and was not cancelled"
}

test_changed_attempt_is_not_cancelled() {
    need_jq || return 0
    # The second view is the check right before the cancel.
    in_flight "$(view_json in_progress "" 1)" "$(view_json in_progress "" 2)" "$(view_json completed success 2)"
    legs 300 narrowed
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "the attempt someone else started passed"
    assert_equals 0 "$(count 'run cancel')" "the new attempt was not cancelled"

    in_flight "$(view_json in_progress "" 1)" "$(view_json in_progress "" 1 "$SHA_B")" "$(view_json completed success 1)"
    legs 300 narrowed
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "the run was waited for"
    assert_equals 0 "$(count 'run cancel')" "a run that answers for another commit is not cancelled"

    in_flight "$(view_json in_progress "" 1)" "$(view_json completed failure 1)"
    legs 300 narrowed
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "a run that just finished is re-run as before"
    assert_equals 0 "$(count 'run cancel')" "and not cancelled"
    assert_equals 1 "$(count 'run rerun 300')" "re-run once"
}

test_refused_cancel_falls_back_to_waiting() {
    need_jq || return 0
    in_flight "$(view_json in_progress "" 1)" "$(view_json in_progress "" 1)" \
        "$(view_json in_progress "" 1)" "$(view_json completed failure 1)"
    view_json completed failure 2 >"$SB/state/view.300.rerun"
    legs 300 narrowed
    command printf 'stub: cancel refused\n' >"$SB/state/refuse-cancel"
    run_cfr --timeout-min 1
    assert_exit 1 "$RC" "the verdict is the full run's own"
    assert_equals 1 "$(count 'run cancel')" "a refused cancel is not repeated"
    assert_equals 1 "$(count 'run rerun 300')" "the finished run was re-run"
    assert_contains "$OUT" "could not cancel narrowed run 300 (gh exit 1: stub: cancel refused)" "gh's reason is on stderr"

    # No answer at all: the call itself is bounded, then the run is waited for.
    in_flight "$(view_json in_progress "" 1)" "$(view_json in_progress "" 1)" "$(view_json completed failure 1)"
    legs 300 narrowed
    : >"$SB/state/hang-cancel"
    LIBRARIAN_CI_FULL_RUN_POLL_TIMEOUT=3 run_cfr --timeout-min 1
    assert_exit 0 "$RC" "the finished run was re-run and passed"
    assert_contains "$OUT" "could not cancel narrowed run 300 (gh exit 124" "the cancel call timed out"

    # Refused and never finishing: the overall bound still holds.
    in_flight "$(view_json in_progress "" 1)"
    command printf '60\n' >"$SB/state/clock-step"
    legs 300 narrowed
    command printf 'stub: cancel refused\n' >"$SB/state/refuse-cancel"
    run_cfr --timeout-min 5
    assert_exit 9 "$RC" "exit 9, not a pass"
    assert_not_contains "$OUT" "result=pass" "never a pass"
}

test_unreadable_mode_in_flight_keeps_waiting() {
    need_jq || return 0
    in_flight "$(view_json in_progress "" 1)" "$(view_json completed success 1)"
    # Not JSON, so the jobs read fails.
    command printf 'garbage\n' >"$SB/state/jobs.300.a1"
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "a mode that cannot be read does not end the wait"
    assert_equals 0 "$(count 'run cancel')" "and cancels nothing"

    # The mode is narrowed, but the check right before the cancel cannot be read.
    in_flight "$(view_json in_progress "" 1)" garbage "$(view_json completed success 1)"
    legs 300 narrowed
    run_cfr --timeout-min 1
    assert_exit 0 "$RC" "an attempt that cannot be checked does not end the wait"
    assert_equals 0 "$(count 'run cancel')" "and is not cancelled"
}

test_slow_cancel_is_bounded() {
    need_jq || return 0
    # Accepted, but the attempt never completes: --rerun-wait (10) ends the fast
    # polls, and --timeout-min ends the wait.
    in_flight "$(view_json in_progress "" 1)"
    legs 300 narrowed
    run_cfr --timeout-min 1
    assert_exit 9 "$RC" "a cancel that never lands is exit 9, not a pass"
    assert_contains "$OUT" "after the cancel; waiting for it to finish" "says it went back to waiting"
    assert_equals 1 "$(count 'run cancel')" "asked once"
    assert_equals 0 "$(count 'run rerun')" "an attempt still running is not re-run"
    assert_contains "$(gh_log)" "sleep 5" "polled fast at first"
    assert_equals "sleep 0" "$(command grep '^sleep' "$SB/state/gh.log" | command tail -n 1)" "then at --interval"
}
