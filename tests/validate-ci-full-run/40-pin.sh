# shellcheck shell=bash
# The pin: a moved head, a missing or late run, a re-run that never registers and
# a run for another SHA never read as a pass.
#
# Sourced, not executed: dispatched by tests/validate-ci-full-run.sh, which
# defines $CFR and sources tests/lib/ci-full-run-sandbox.sh first.

# --- The pin -----------------------------------------------------------------------

test_moved_head_is_exit_4_without_rerun() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    command printf '%s\n' "$SHA_B" >"$SB/state/heads"
    run_cfr
    assert_exit 4 "$RC" "a PR head other than --head is exit 4"
    assert_contains "$OUT" "result=head-moved" "result=head-moved"
    assert_not_contains "$(gh_log)" "run rerun" "nothing is re-run for a commit that will not merge"
}

# Right after a push GitHub still shows the previous head (#1901). The date stub
# adds 60s per call and the sleep stub returns at once, so nothing really waits.
test_late_head_is_waited_for() {
    need_jq || return 0
    local before
    narrowed_then "$(view_json completed success 2)"
    command printf '%s\n' "$SHA_B" "$SHA_B" "$SHA_A" >"$SB/state/heads"
    run_cfr --head-wait 600
    assert_exit 0 "$RC" "a head shown on the 3rd read is carried on with"
    assert_contains "$OUT" "source=rerun" "and gets its full run"
    before="$(gh_log | command sed '/^run /,$d')"
    assert_equals "3" "$(command grep -c 'headRefOid,headRefName' <<<"$before")" \
        "no run is read, started or cancelled before the head matched"
    # It never shows: the same verdict as before, once the bound is reached.
    reset "[$NARROWED_RED]"
    command printf '%s\n' "$SHA_B" >"$SB/state/heads"
    run_cfr --head-wait 240
    assert_exit 4 "$RC" "a head that never shows is exit 4"
    assert_contains "$STDOUT" "result=head-moved" "result=head-moved"
    # 60s per clock read: 240s is 4 reads, with a nap between them.
    assert_equals "4" "$(gh_log | command grep -c 'headRefOid,headRefName')" "the wait is bounded by elapsed time"
    assert_equals "3" "$(gh_log | command grep -c '^sleep 5')" "with a nap between reads"
    assert_not_contains "$(gh_log)" "run " "no run is read, started or cancelled"
    # No flag: 30s at 10s per clock read is 3 reads. Callers rely on this default.
    reset "[$NARROWED_RED]"
    command printf '%s\n' "$SHA_B" >"$SB/state/heads"
    echo 10 >"$SB/state/clock-step"
    run_cfr
    assert_exit 4 "$RC" "a head that never shows is exit 4 without --head-wait too"
    assert_equals "3" "$(gh_log | command grep -c 'headRefOid,headRefName')" "the default bound is applied"
    assert_contains "$OUT" "after waiting up to 30s" "the default wait is 30s"
    # 0 means do not wait: one read, no nap.
    reset "[$NARROWED_RED]"
    command printf '%s\n' "$SHA_B" >"$SB/state/heads"
    run_cfr --head-wait 0
    assert_exit 4 "$RC" "--head-wait 0 reports another head at once"
    assert_equals "1" "$(gh_log | command grep -c 'headRefOid,headRefName')" "after one read"
    assert_not_contains "$(gh_log)" "sleep" "and no nap"
}

test_no_pull_request_run_fails_loud() {
    need_jq || return 0
    reset "[$(run_json 200 completed success workflow_dispatch 2026-12-07T11:00:00Z)]"
    run_cfr
    assert_exit 6 "$RC" "no pull_request run on the head is exit 6, never a pass"
    assert_contains "$OUT" "no pull_request run" "and says so"
    # A caller that lost the exit code to a pipe still reads this line (#1626).
    assert_contains "$STDOUT" "result=no-run" "on stdout too"
    assert_not_contains "$OUT" "run_id=" "and names no run"
}

# The #1625 shape: mergeable, but asked before GitHub created the run (#1626).
test_late_run_is_waited_for() {
    need_jq || return 0
    reset "[]"
    echo 3 >"$SB/state/runs.late"
    command printf '[%s]\n' "$(run_json 300 in_progress "" pull_request 2026-12-07T11:00:00Z)" >"$SB/state/runs.next"
    {
        view_json in_progress "" 1
        view_json completed success 1
    } >"$SB/state/view.300"
    run_cfr --rerun-wait 600
    assert_exit 0 "$RC" "a run registered on the 4th listing is followed to its pass"
    assert_contains "$OUT" "source=joined" "it was still running, so joined"
    assert_contains "$OUT" "run_id=300" "naming it"
    assert_equals "4" "$(gh_log | command grep -c '^run list')" "listed until it appeared, no more"
    # It never appears: the wait ends at the bound.
    reset "[]"
    run_cfr --rerun-wait 240
    assert_exit 6 "$RC" "a run that never registers is exit 6"
    # The date stub adds 60s per call: 240s is 3 polls after the first listing.
    assert_equals "4" "$(gh_log | command grep -c '^run list')" "the wait is bounded by elapsed time"
    # A later listing that fails (not JSON, so the stub's jq exits non-zero).
    reset "[]"
    echo "not json" >"$SB/state/runs.next"
    run_cfr --rerun-wait 240
    assert_exit 3 "$RC" "a gh failure while waiting is exit 3, not the retryable no-run"
    assert_not_contains "$OUT" "result=" "and gives no verdict"
    # One CONFLICTING read leaves a found run unconfirmed: ask again first.
    reset "[]"
    command printf '%s\n' "MERGEABLE CLEAN" "CONFLICTING DIRTY" >"$SB/state/merge"
    command printf '[%s]\n' "$(run_json 300 completed success pull_request 2026-12-07T11:00:00Z)" >"$SB/state/runs.next"
    view_json completed success 1 >"$SB/state/view.300"
    run_cfr --rerun-wait 240
    assert_exit 5 "$RC" "a conflict seen while waiting is confirmed before a late run is accepted"
}

test_rerun_that_never_registers_fails_loud() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    run_cfr
    assert_exit 3 "$RC" "a re-run whose attempt never moves is exit 3"
    assert_contains "$OUT" "attempt was still 1" "and says so"
    assert_not_contains "$OUT" "result=fail" "attempt 1's narrowed failure is never reported as the full verdict"
}

test_run_for_another_sha_fails_loud() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    view_json completed success 1 "$SHA_B" >"$SB/state/view.100"
    run_cfr
    assert_exit 3 "$RC" "a green run of ANOTHER commit is exit 3"
    assert_not_contains "$OUT" "result=pass" "never a pass"
}
