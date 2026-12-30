# shellcheck shell=bash
# Reuse: only the LATEST pull_request run counts, and only when it passed. A
# green run of another event is never the verdict (#1454, #1456).
#
# Sourced, not executed: dispatched by tests/validate-ci-full-run.sh, which
# defines $CFR and sources tests/lib/ci-full-run-sandbox.sh first.

test_latest_green_run_is_reused() {
    need_jq || return 0
    reset "[$(run_json 101 completed success pull_request 2026-12-07T10:00:00Z)]"
    view_json completed success >"$SB/state/view.101"
    run_cfr
    assert_exit 0 "$RC" "a head whose latest pull_request run passed needs no new run"
    assert_contains "$OUT" "result=pass" "pass"
    assert_contains "$OUT" "source=reused" "reported as reused"
    assert_contains "$OUT" "run_id=101" "naming the run"
    assert_not_contains "$(gh_log)" "run rerun" "nothing was re-run"
}

# The #1454 regression. A NEWER green workflow_dispatch run sat beside the red
# narrowed pull_request run, and the ruleset still refused the merge. Reusing
# it would report a pass the forge then rejects.
test_green_dispatch_run_is_not_reused() {
    need_jq || return 0
    reset "[$NARROWED_RED,$(run_json 200 completed success workflow_dispatch 2026-12-07T11:00:00Z)]"
    view_json completed failure 1 >"$SB/state/view.100"
    {
        view_json queued "" 2
        view_json completed success 2
    } >"$SB/state/view.100.rerun"
    run_cfr
    assert_exit 0 "$RC" "the re-run passed"
    assert_not_contains "$OUT" "run_id=200" "a green DISPATCH run is never the verdict (#1454)"
    assert_contains "$OUT" "source=rerun" "the PR's own run was re-run instead"
    assert_not_contains "$(gh_log)" "workflow run" "nothing is dispatched: the ruleset ignores a dispatch"
}

test_older_green_under_newer_red_is_not_reused() {
    need_jq || return 0
    reset "[$(run_json 90 completed success pull_request 2026-12-07T09:00:00Z),$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    view_json completed success 2 >"$SB/state/view.100.rerun"
    run_cfr
    assert_contains "$OUT" "source=rerun" "only the LATEST pull_request run counts: a newer red run is re-run"
    assert_contains "$OUT" "run_id=100" "the run re-run is the latest one"
}
