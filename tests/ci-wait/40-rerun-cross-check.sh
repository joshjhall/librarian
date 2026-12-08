# shellcheck shell=bash
# ci-wait.sh same-head-after-rerun cross-check (#1338).
#
# Sourced, not executed: dispatched by tests/validate-ci-wait.sh, which sources
# the shared stubs/helpers (tests/lib/ci-wait-sandbox.sh) first.

# --- 7. Same head after a rerun (#1338) -----------------------------------------------
# After `gh run rerun --failed` the head is unchanged and `gh pr checks` lists the
# attempt-1 jobs carried over green, while the rerun job and the aggregate gate
# have not been created yet. Checks alone read that as pass. The workflow RUN,
# though, is back to queued at once — that is what the cross-check keys on.
POST_RERUN_CHECKS='[{"bucket":"pass","name":"lint"},{"bucket":"pass","name":"tests"}]'

test_post_rerun_shape_keeps_waiting() {
    need_jq || return 0
    reset "$POST_RERUN_CHECKS"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z queued),$(run_json 'Code scanning' 2026-01-01T00:00:00Z completed success 2)]"
    run_cw 7 --level 2 --expect-head "$SHA_A"
    assert_exit 8 "$RC" "a queued rerun on the same head keeps the wait going"
    assert_equals "pending" "$(val result "$OUT")" "result=pending, never pass"
    assert_equals "$(polls)" "$(runs_calls)" "one cross-check read per would-be-pass poll"
    assert_equals "$SHA_A" "$(command head -n 1 "$SB/runs.log" | command cut -d' ' -f1)" "runs read for the pinned head"
    # The rerun finishes: the same checks now pass.
    reset "$POST_RERUN_CHECKS"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 2 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "a completed rerun lets the green checks pass"
}

test_cross_check_zero_runs_keeps_pass() {
    need_jq || return 0
    reset "$GREEN"
    run_cw 7 --level 3
    assert_exit 0 "$RC" "zero Actions runs adds no information (external CI) -> pass"
}

test_cross_check_only_on_a_pass() {
    need_jq || return 0
    reset '[{"bucket":"fail"}]'
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a red check still fails"
    assert_equals "0" "$(runs_calls)" "a fail word never reads the runs"
    reset '[{"bucket":"pending"}]'
    run_cw 7 --level 2
    assert_exit 8 "$RC" "pending still checkpoints"
    assert_equals "0" "$(runs_calls)" "a pending word never reads the runs"
}

test_cross_check_errors_fail_loud() {
    need_jq || return 0
    reset "$GREEN"
    runs "$SHA_A" 'RUNERR'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a failed cross-check read is exit 3, never pass"
    assert_not_contains "$OUT" "result=pass" "no pass without the cross-check"
    reset "$GREEN"
    runs "$SHA_A" 'RUNHANG'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_POLL_TIMEOUT=1 "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "a hung cross-check is bounded -> exit 3"
    local i body=""
    i=0
    while [ "$i" -lt 1000 ]; do
        body="$body${body:+,}$(run_json "W$i" 2026-01-01T00:00:00Z completed success)"
        i=$((i + 1))
    done
    reset "$GREEN"
    runs "$SHA_A" "[$body]"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a full page in the cross-check fails loud"
    assert_contains "$OUT" "may be truncated" "the truncation is named"
}

# Only the LATEST run per workflow counts: an old attempt left in_progress beside
# a newer completed one must not hold the pass, and a newer queued run beside an
# older completed one must. Same name AND id, so the grouping is what decides.
test_cross_check_latest_run_per_workflow_wins() {
    need_jq || return 0
    reset "$GREEN"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z in_progress),$(run_json CI 2026-01-01T01:00:00Z completed success)]"
    run_cw 7 --level 2
    assert_exit 0 "$RC" "an older unfinished run beside a newer completed one does not block the pass"
    reset "$GREEN"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T01:00:00Z queued),$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "a newer queued run beside an older completed one keeps it pending"
    # Two workflow FILES sharing a name are two groups: the other file's
    # unfinished run is not hidden by this file's newer completed one.
    reset "$GREEN"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z in_progress '' 2),$(run_json CI 2026-01-01T01:00:00Z completed success 1)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "same name, different workflow id: grouped apart"
}

test_missing_required_check_is_pending() {
    need_jq || return 0
    reset "$POST_RERUN_CHECKS" "$POST_RERUN_CHECKS" \
        '[{"bucket":"pass","name":"lint"},{"bucket":"pass","name":"Merge gate"}]'
    run_cw 7 --level 3 --require-check "Merge gate"
    assert_exit 0 "$RC" "passes once the required check is listed green"
    assert_equals "3" "$(polls)" "the two polls without it were pending, not pass"
    # Same through the env, with two names, one never listed: never a pass.
    reset '[{"bucket":"pass","name":"Merge gate"}]'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_REQUIRED_CHECKS='Merge gate,Deploy' \
        "$CW" 7 --level 2 --interval 0 2>&1)" || RC=$?
    assert_exit 8 "$RC" "a required name absent from the list is pending"
    # A listed required check keeps its own bucket.
    reset '[{"bucket":"fail","name":"Merge gate"}]'
    run_cw 7 --level 3 --require-check "Merge gate"
    assert_exit 1 "$RC" "a listed required check that failed is a fail"
    # A red check is final even while a required one is still unlisted: the
    # fail rule precedes the missing-required rule (reordered, this is exit 8).
    reset '[{"bucket":"fail","name":"lint"}]'
    run_cw 7 --level 2 --require-check "Merge gate"
    assert_exit 1 "$RC" "a red check beats a missing required check"
    # Listed but still running: pending, like any other pending check.
    reset '[{"bucket":"pass","name":"lint"},{"bucket":"pending","name":"Merge gate"}]'
    run_cw 7 --level 2 --require-check "Merge gate"
    assert_exit 8 "$RC" "a listed required check still pending keeps the wait going"
    # Flag and env are a union: the env's name is still required with a flag set.
    reset '[{"bucket":"pass","name":"Merge gate"}]'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_REQUIRED_CHECKS='Deploy' \
        "$CW" 7 --level 2 --interval 0 --require-check "Merge gate" 2>&1)" || RC=$?
    assert_exit 8 "$RC" "the env name is required alongside the flag's"
}

test_require_check_usage_errors() {
    reset "$GREEN"
    run_cw 7 --level 3 --require-check ""
    assert_exit 2 "$RC" "an empty --require-check is a usage error"
    run_cw 7 --level 3 --require-check 'a"b'
    assert_exit 2 "$RC" "a quote in a check name is refused (it would break the jq literal)"
    run_cw 7 --level 3 --require-check 'a\b'
    assert_exit 2 "$RC" "a backslash in a check name is refused"
    run_cw 7 --level 3 --require-check "$(command printf 'a\nb')"
    assert_exit 2 "$RC" "a newline in a check name is refused"
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_REQUIRED_CHECKS='ok,,x' "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 2 "$RC" "an empty name in the env list is a usage error"
    assert_equals "0" "$(polls)" "usage errors stop before any poll"
}

test_required_checks_noted_in_fallback() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --require-check "Merge gate"
    assert_exit 0 "$RC" "the fallback still judges by Actions runs"
    assert_contains "$OUT" "cannot see job names" "the unverifiable required check is named, not faked"
}
