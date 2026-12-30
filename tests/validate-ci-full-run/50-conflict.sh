# shellcheck shell=bash
# A PR that conflicts with its base is exit 5; an unknown, stale or unreadable
# mergeability is not a conflict (#1642).
#
# Sourced, not executed: dispatched by tests/validate-ci-full-run.sh, which
# defines $CFR and sources tests/lib/ci-full-run-sandbox.sh first.

# --- A PR that conflicts with its base (#1642) --------------------------------------

# reads_and_sleeps — the mergeability reads and the script's own sleeps, in call
# order: "read,sleep 5,read,".
reads_and_sleeps() {
    gh_log | command sed -n -e 's/.*mergeable.*/read/p' -e '/^sleep /p' | command tr '\n' ','
}

test_conflicting_pr_is_exit_5() {
    need_jq || return 0
    # The #1633 shape: a conflicting PR gets no pull_request run at all.
    reset "[]"
    command printf 'CONFLICTING DIRTY\n' >"$SB/state/merge"
    run_cfr
    assert_exit 5 "$RC" "no run, CONFLICTING: exit 5, not the no-run exit 6"
    assert_contains "$OUT" "result=conflict" "result=conflict"
    assert_contains "$OUT" "conflicts with base; no CI will run; rebase" "the message names the next action"
    # A narrowed run from before the conflict is not re-run for nothing.
    narrowed_then "$(view_json completed success 2)"
    command printf 'CONFLICTING DIRTY\n' >"$SB/state/merge"
    run_cfr
    assert_exit 5 "$RC" "an existing narrowed run, CONFLICTING: exit 5"
    assert_not_contains "$(gh_log)" "run rerun" "nothing was re-run"
    # Without --repo the read asks about the same PR number in the cwd's repo.
    reset "[]"
    command printf 'CONFLICTING DIRTY\n' >"$SB/state/merge"
    run_cfr --repo o/r
    assert_exit 5 "$RC" "--repo: exit 5"
    assert_equals "2" "$(gh_log | command grep -c -- '--repo o/r .*mergeable' || true)" "--repo reaches both mergeability reads"
    # Back to back, both reads could return the same stale pre-rebase answer.
    reset "[]"
    command printf 'CONFLICTING DIRTY\n' >"$SB/state/merge"
    run_cfr --interval 5
    assert_exit 5 "$RC" "spaced reads: exit 5"
    assert_equals "read,sleep 5,read," \
        "$(reads_and_sleeps)" \
        "the confirming read waits one poll interval"
}

test_conflict_while_waiting_is_exit_5() {
    need_jq || return 0
    # Read 1 (after the pin) is clear; the base moves during the wait.
    reset "[$(run_json 300 in_progress "" pull_request 2026-12-07T11:00:00Z)]"
    view_json in_progress "" 1 >"$SB/state/view.300"
    command printf '%s\n' "MERGEABLE CLEAN" "CONFLICTING DIRTY" >"$SB/state/merge"
    run_cfr
    assert_exit 5 "$RC" "join: a conflict appearing mid-wait is exit 5"
    assert_contains "$OUT" "run_id=300" "join: naming the run"
    narrowed_then "$(view_json in_progress "" 2)"
    command printf '%s\n' "MERGEABLE CLEAN" "CONFLICTING DIRTY" >"$SB/state/merge"
    run_cfr
    assert_exit 5 "$RC" "re-run: a conflict appearing mid-wait is exit 5"
    assert_contains "$OUT" "source=rerun" "re-run: from the re-run wait"
}

# One first seen just before the timeout has no next poll to confirm it.
test_conflict_at_the_timeout_is_confirmed() {
    need_jq || return 0
    local src n i last
    for src in joined rerun; do
        for last in none "CONFLICTING DIRTY" "MERGEABLE CLEAN"; do
            if [ "$src" = joined ]; then
                reset "[$(run_json 300 in_progress "" pull_request 2026-12-07T11:00:00Z)]"
                view_json in_progress "" 1 >"$SB/state/view.300"
            else
                narrowed_then "$(view_json in_progress "" 2)"
            fi
            if [ "$last" = none ]; then
                # How many reads fit in the bound.
                command printf 'UNKNOWN UNKNOWN\n' >"$SB/state/merge"
                run_cfr --timeout-min 10
                assert_exit 9 "$RC" "$src: UNKNOWN runs to the timeout"
                n="$(gh_log | command grep -c mergeable)"
                continue
            fi
            : >"$SB/state/merge"
            for ((i = 1; i < n; i++)); do command printf 'UNKNOWN UNKNOWN\n' >>"$SB/state/merge"; done
            command printf '%s\n' "CONFLICTING DIRTY" "$last" >>"$SB/state/merge"
            run_cfr --timeout-min 10
            if [ "$last" = "MERGEABLE CLEAN" ]; then
                assert_exit 9 "$RC" "$src: a last CONFLICTING not repeated is still the timeout"
            else
                assert_exit 5 "$RC" "$src: CONFLICTING on the last read is confirmed, exit 5"
                assert_contains "$OUT" "source=$src" "$src: reported from that wait"
            fi
            assert_equals "$((n + 1))" "$(gh_log | command grep -c mergeable)" "$src, then $last: one extra read"
        done
    done
}

test_unknown_mergeability_is_not_a_conflict() {
    need_jq || return 0
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json completed success 2)"
    command printf 'UNKNOWN UNKNOWN\n' >"$SB/state/merge"
    run_cfr
    assert_exit 0 "$RC" "UNKNOWN throughout: the full run still decides"
    # With no run, UNKNOWN gets time to settle before the no-run exit 6...
    reset "[]"
    command printf '%s\n' "UNKNOWN UNKNOWN" "CONFLICTING DIRTY" >"$SB/state/merge"
    run_cfr --rerun-wait 240
    assert_exit 5 "$RC" "no run, UNKNOWN settling into CONFLICTING: exit 5"
    assert_equals "read,sleep 5,read,sleep 5,read," "$(reads_and_sleeps)" "every settling read is spaced from the one before"
    # ...which one failed read does not cut short...
    reset "[]"
    command printf '%s\n' "UNKNOWN UNKNOWN" ERR "CONFLICTING DIRTY" >"$SB/state/merge"
    run_cfr --rerun-wait 240
    assert_exit 5 "$RC" "no run, a failed read while settling: still exit 5"
    # ...and a run that registered meanwhile is found, not reported missing...
    reset "[]"
    command printf '%s\n' "UNKNOWN UNKNOWN" "MERGEABLE CLEAN" >"$SB/state/merge"
    command printf '[%s]\n' "$(run_json 300 completed success pull_request 2026-12-07T11:00:00Z)" >"$SB/state/runs.next"
    view_json completed success 2 >"$SB/state/view.300"
    run_cfr --rerun-wait 240
    assert_exit 0 "$RC" "no run, then one registered while settling: its verdict counts"
    assert_contains "$OUT" "run_id=300" "naming that run"
    # ...also when mergeability was clear from the start, so nothing settled...
    reset "[]"
    command printf '[%s]\n' "$(run_json 300 completed success pull_request 2026-12-07T11:00:00Z)" >"$SB/state/runs.next"
    view_json completed success 2 >"$SB/state/view.300"
    run_cfr --rerun-wait 240
    assert_exit 0 "$RC" "no run, MERGEABLE, then one registered: its verdict counts"
    assert_contains "$OUT" "run_id=300" "naming the run that registered between the two listings"
    # ...and when it never becomes clear: only a conflict holds a found run back...
    local word
    for word in "UNKNOWN UNKNOWN" ERR; do
        reset "[]"
        command printf '%s\n' "$word" >"$SB/state/merge"
        command printf '[%s]\n' "$(run_json 300 completed success pull_request 2026-12-07T11:00:00Z)" >"$SB/state/runs.next"
        view_json completed success 2 >"$SB/state/view.300"
        run_cfr --rerun-wait 240
        assert_exit 0 "$RC" "no run, mergeability $word throughout, then one registered: its verdict counts"
        assert_contains "$OUT" "run_id=300" "naming that run ($word)"
    done
    # ...and that time is bounded.
    reset "[]"
    command printf 'UNKNOWN UNKNOWN\n' >"$SB/state/merge"
    run_cfr --rerun-wait 240
    assert_exit 6 "$RC" "no run, UNKNOWN forever: still exit 6"
    # The date stub adds 60s per call: 240s is 3 polls after the first read.
    # Counting only the 5s sleeps would make it 48.
    assert_equals "4" "$(gh_log | command grep -c mergeable)" "the bound is elapsed time, not summed sleeps"
    # A conflict first seen on the last read in bounds gets its confirming read.
    reset "[]"
    command printf '%s\n' "UNKNOWN UNKNOWN" "UNKNOWN UNKNOWN" "UNKNOWN UNKNOWN" "CONFLICTING DIRTY" >"$SB/state/merge"
    run_cfr --rerun-wait 240
    assert_exit 5 "$RC" "no run, CONFLICTING on the last read in bounds: confirmed, exit 5"
    # Only a conflict earns that read, so a retracted one still ends the wait.
    reset "[]"
    command printf '%s\n' "UNKNOWN UNKNOWN" "UNKNOWN UNKNOWN" "UNKNOWN UNKNOWN" "CONFLICTING DIRTY" "UNKNOWN UNKNOWN" >"$SB/state/merge"
    run_cfr --rerun-wait 240
    assert_exit 6 "$RC" "no run, that CONFLICTING not repeated: exit 6"
    assert_equals "5" "$(gh_log | command grep -c mergeable)" "one read past the bound, no more"
    # One conflicting read that does not repeat is a stale answer.
    narrowed_then "$(view_json completed success 2)"
    command printf '%s\n' "CONFLICTING DIRTY" "MERGEABLE CLEAN" >"$SB/state/merge"
    run_cfr
    assert_exit 0 "$RC" "a single CONFLICTING read does not end the run"
}

test_unreadable_mergeability_does_not_end_the_run() {
    need_jq || return 0
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json completed success 2)"
    command printf 'ERR\n' >"$SB/state/merge"
    run_cfr
    assert_exit 0 "$RC" "an unreadable mergeability leaves the verdict to the run"
    assert_equals "1" "$(command grep -c 'could not read whether' <<<"$OUT" || true)" "and is noted once"
}
