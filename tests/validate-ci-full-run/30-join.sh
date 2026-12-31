# shellcheck shell=bash
# Join: an in-flight pull_request run is waited on, not duplicated.
#
# Sourced, not executed: dispatched by tests/validate-ci-full-run.sh, which
# defines $CFR and sources tests/lib/ci-full-run-sandbox.sh first.

test_in_flight_run_is_joined() {
    need_jq || return 0
    reset "[$(run_json 300 in_progress "" pull_request 2026-12-07T11:00:00Z)]"
    {
        view_json in_progress "" 2
        view_json completed success 2
    } >"$SB/state/view.300"
    legs 300 full
    run_cfr
    assert_exit 0 "$RC" "the joined run passed"
    assert_contains "$OUT" "source=joined" "reported as joined"
    assert_contains "$OUT" "run_id=300" "the in-flight run"
    assert_not_contains "$(gh_log)" "run rerun" "no second full run was started"
}

test_joined_attempt_1_failure_is_rerun() {
    need_jq || return 0
    reset "[$(run_json 300 in_progress "" pull_request 2026-12-07T11:00:00Z)]"
    {
        view_json in_progress "" 1
        view_json completed failure 1
    } >"$SB/state/view.300"
    # No leg listed until the run is over, so nothing is cancelled first.
    command printf 'Validate manifests + action pins\n' >"$SB/state/jobs.300"
    legs 300.next narrowed
    view_json completed success 2 >"$SB/state/view.300.rerun"
    run_cfr
    assert_exit 0 "$RC" "a joined narrowed run that failed is re-run full"
    assert_contains "$OUT" "source=rerun" "reported as a re-run"
    assert_contains "$(gh_log)" "run rerun 300" "the joined run was re-run"
}
