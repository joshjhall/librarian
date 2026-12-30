# shellcheck shell=bash
# Re-run: which failed runs are re-run in full (by their legs' mode, not their
# attempt number), and the wait for the new attempt.
#
# Sourced, not executed: dispatched by tests/validate-ci-full-run.sh, which
# defines $CFR and sources tests/lib/ci-full-run-sandbox.sh first.

test_narrowed_head_reruns_and_waits_on_the_new_attempt() {
    need_jq || return 0
    # The first TWO post-rerun views still show attempt 1: the re-run has not
    # registered yet. A waiter that read "completed" there would report attempt
    # 1's narrowed failure. Two, because the registration wait itself consumes
    # one before it compares attempts; a waiter that skipped the comparison
    # would read the second.
    narrowed_then "$(view_json completed failure 1)" "$(view_json completed failure 1)" "$(view_json queued "" 2)" \
        "$(view_json in_progress "" 2)" "$(view_json completed success 2)"
    run_cfr
    assert_exit 0 "$RC" "the re-run full attempt passed"
    assert_contains "$OUT" "result=pass" "pass"
    assert_contains "$OUT" "source=rerun" "reported as a re-run"
    assert_contains "$OUT" "run_id=100" "the verdict is for the PR's own run"
    assert_contains "$OUT" "head=$SHA_A" "the verdict names the head"
    assert_contains "$(gh_log)" "run rerun 100" "re-ran the PR's own run"
    assert_not_contains "$(gh_log)" "--failed" "ALL jobs: select must run again to go full"
}

test_failed_rerun_is_exit_1() {
    need_jq || return 0
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json completed failure 2)"
    run_cfr
    assert_exit 1 "$RC" "a failed full re-run is exit 1"
    assert_contains "$OUT" "result=fail" "result=fail"
    assert_not_contains "$OUT" "result=pass" "never a pass"
}

test_failed_full_attempt_is_exit_1_without_rerun() {
    need_jq || return 0
    local att
    # Attempt 2 of an all-jobs re-run, and attempt 1 of a run that was full
    # from the start (the label at push, tiering off): both really failed.
    for att in 2 1; do
        reset "[$NARROWED_RED]"
        view_json completed failure "$att" >"$SB/state/view.100"
        legs 100 full
        run_cfr
        assert_exit 1 "$RC" "attempt $att, full legs: a real failure is exit 1"
        assert_contains "$OUT" "result=fail" "attempt $att: result=fail"
        assert_contains "$OUT" "source=existing" "attempt $att: named as the existing run, not 'reused'"
        assert_not_contains "$(gh_log)" "run rerun" "attempt $att: a full failure is never re-run (flake-masking, cost)"
    done
}

# "Re-run failed jobs" reuses select's attempt-1 output: the attempt reads 2,
# but the legs ran narrowed and the gate is still red. That is not a full run.
test_failed_jobs_only_rerun_is_rerun_in_full() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    view_json completed failure 2 >"$SB/state/view.100"
    view_json completed success 3 >"$SB/state/view.100.rerun"
    legs 100 narrowed
    run_cfr
    assert_exit 0 "$RC" "a narrowed attempt 2 is re-run, all jobs, and passes"
    assert_contains "$OUT" "source=rerun" "reported as a re-run"
    assert_contains "$(gh_log)" "run rerun 100" "re-ran it"
}

test_unknown_mode_gets_one_rerun() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    view_json completed success 2 >"$SB/state/view.100.rerun"
    legs 100 ""
    run_cfr
    assert_exit 0 "$RC" "attempt 1 with no readable mode gets one re-run"
    assert_contains "$(gh_log)" "run rerun 100" "re-ran it"

    reset "[$NARROWED_RED]"
    view_json completed failure 2 >"$SB/state/view.100"
    : >"$SB/state/jobs.100"
    run_cfr
    assert_exit 1 "$RC" "attempt 2 with no readable mode is a failure, so invocations never loop"
    assert_not_contains "$(gh_log)" "run rerun" "no further re-run"
}

# run_mode reads EVERY leg, not the first or last: one narrowed leg makes the
# run narrowed, and one leg with no mode makes it unknown even beside full ones.
test_mixed_legs_are_classified_by_every_leg() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    view_json completed failure 2 >"$SB/state/view.100"
    view_json completed success 3 >"$SB/state/view.100.rerun"
    command printf '%s\n' "Skill/agent quality gates (10-portability, full)" \
        "Skill/agent quality gates (20-golem, full)" "Skill/agent quality gates (30-scanners, narrowed)" \
        "Merge gate" >"$SB/state/jobs.100"
    run_cfr
    assert_contains "$(gh_log)" "run rerun 100" "full, full, narrowed (last) is narrowed: re-run"

    reset "[$NARROWED_RED]"
    view_json completed failure 2 >"$SB/state/view.100"
    command printf '%s\n' "Skill/agent quality gates (10-portability, narrowed)" \
        "Skill/agent quality gates (20-golem, full)" "Merge gate" >"$SB/state/jobs.100"
    view_json completed success 3 >"$SB/state/view.100.rerun"
    run_cfr
    assert_contains "$(gh_log)" "run rerun 100" "narrowed (first), full is narrowed: re-run"

    reset "[$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    view_json completed success 2 >"$SB/state/view.100.rerun"
    command printf '%s\n' "Skill/agent quality gates (10-portability, full)" \
        "Skill/agent quality gates (20-golem, no-mode)" "Merge gate" >"$SB/state/jobs.100"
    run_cfr
    assert_contains "$(gh_log)" "run rerun 100" "full beside no-mode is unknown, not full: one re-run on attempt 1"

    # A narrowed leg AFTER an unreadable one still wins, as in the label
    # workflow's jq: on attempt 2 an unknown run is a failure, a narrowed one
    # is re-run. A leg with no ", mode" at all is unreadable, never skipped.
    reset "[$NARROWED_RED]"
    view_json completed failure 2 >"$SB/state/view.100"
    view_json completed success 3 >"$SB/state/view.100.rerun"
    command printf '%s\n' "Skill/agent quality gates (10-portability, no-mode)" \
        "Skill/agent quality gates (20-golem, narrowed)" "Merge gate" >"$SB/state/jobs.100"
    run_cfr
    assert_contains "$(gh_log)" "run rerun 100" "unreadable then narrowed is narrowed (parity with the label jq)"

    reset "[$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    view_json completed success 2 >"$SB/state/view.100.rerun"
    command printf '%s\n' "Skill/agent quality gates (10-portability)" \
        "Skill/agent quality gates (20-golem, full)" "Merge gate" >"$SB/state/jobs.100"
    run_cfr
    assert_contains "$(gh_log)" "run rerun 100" "a leg with no ', mode' beside full is unknown, not skipped: one re-run on attempt 1"
}

# #1606. On attempt 2 on purpose: "Re-run failed jobs" keeps a prepush run's
# skipped legs, and an unknown mode there would read as a real full failure.
test_prepush_run_is_rerun_in_full() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    view_json completed failure 2 >"$SB/state/view.100"
    view_json completed success 3 >"$SB/state/view.100.rerun"
    command printf '%s\n' "Pre-push pass reused (prepush)" \
        'skipped:Skill/agent quality gates (${{ matrix.shard }}, full)' "Merge gate" >"$SB/state/jobs.100"
    run_cfr
    assert_exit 0 "$RC" "a prepush attempt 2 is re-run in full and passes"
    assert_contains "$(gh_log)" "run rerun 100" "re-ran it"

    # On every other run the same job is listed as skipped, and says nothing.
    reset "[$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    legs 100 full
    command printf 'skipped:Pre-push pass reused (prepush)\n' >>"$SB/state/jobs.100"
    run_cfr
    assert_exit 1 "$RC" "a full failure with that job SKIPPED is still a real failure"
    assert_not_contains "$(gh_log)" "run rerun" "and is not re-run"
}

# The label workflow and this script can both re-run the same run. The loser's
# refusal is fine once the attempt has moved: it joins that attempt.
test_lost_rerun_race_joins_the_new_attempt() {
    need_jq || return 0
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json completed success 2)"
    : >"$SB/state/raced.100"
    run_cfr
    assert_exit 0 "$RC" "a re-run refused because someone else re-ran it joins their attempt"
    assert_contains "$OUT" "already re-run" "and says so"
    assert_contains "$OUT" "result=pass" "pass"
}
