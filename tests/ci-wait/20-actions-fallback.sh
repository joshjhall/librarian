# shellcheck shell=bash
# ci-wait.sh fine-grained-PAT -> Actions-runs fallback (#1272).
#
# Sourced, not executed: dispatched by tests/validate-ci-wait.sh, which sources
# the shared stubs/helpers (tests/lib/ci-wait-sandbox.sh) first.

# --- 5. Fine-grained PAT -> Actions-runs fallback (#1272) ---------------------------

test_pat_fallback_pass() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success),$(run_json Lint 2026-01-01T00:00:00Z completed skipped),$(run_json Docs 2026-01-01T00:00:00Z completed neutral)]"
    run_cw 7 --level 3
    assert_exit 0 "$RC" "a fine-grained PAT reads green Actions runs -> exit 0, not exit 3"
    assert_equals "pass" "$(val result "$OUT")" "result=pass"
    assert_equals "actions" "$(val source "$OUT")" "source=actions names the surface that decided"
    assert_contains "$OUT" "falling back to GitHub Actions runs" "the fallback is announced"
    assert_contains "$OUT" "NOT covered" "the announcement names what the fallback cannot see"
}

test_pat_fallback_fail_and_cancel() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success),$(run_json Lint 2026-01-01T00:00:00Z completed failure)]"
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a failed Actions run -> exit 1"
    assert_equals "fail" "$(val result "$OUT")" "result=fail"
    local c
    for c in cancelled timed_out action_required startup_failure; do
        reset 'PAT403'
        runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed "$c")]"
        run_cw 7 --level 3
        assert_exit 1 "$RC" "a '$c' Actions run -> exit 1"
    done
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z in_progress),$(run_json Lint 2026-01-01T00:00:00Z completed timed_out)]"
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a red run is final even while another is in progress"
}

test_pat_fallback_in_progress_is_pending() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z in_progress)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "an in-progress run is pending (L2 reaches the checkpoint)"
    assert_equals "pending" "$(val result "$OUT")" "result=pending"
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z queued)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "a queued run is pending"
    # Green is an allowlist: an unknown conclusion waits, never passes.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed stale)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "an unknown conclusion (stale) is pending, not pass"
}

test_pat_fallback_zero_runs_is_pending() {
    need_jq || return 0
    reset 'PAT403'
    run_cw 7 --level 2
    assert_exit 8 "$RC" "zero runs on the head is pending, never pass"
    assert_true "[ $(runs_calls) -ge 2 ]" "it kept polling the runs API"
}

test_pat_fallback_latest_run_per_workflow_wins() {
    need_jq || return 0
    # One SHA, one workflow, two runs: an older failure (e.g. the push trigger,
    # or a run cancelled and re-dispatched) and a newer success. The newer run
    # is the workflow's verdict — the PR is green.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed failure),$(run_json CI 2026-01-01T00:05:00Z completed success)]"
    run_cw 7 --level 3
    assert_exit 0 "$RC" "an older red run of the same workflow is superseded by a newer green one"
    # And the reverse order must still fail: the dedup keeps the LATEST, not
    # the greenest.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:05:00Z completed failure),$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a newer red run beats an older green one"
    # A different workflow's failure is NOT superseded by CI's success.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json Lint 2026-01-01T00:00:00Z completed failure),$(run_json CI 2026-01-01T00:05:00Z completed success)]"
    run_cw 7 --level 3
    assert_exit 1 "$RC" "dedup is per workflow, never across workflows"
    # Two workflow FILES sharing a name are two workflows: the newer green run
    # of one must not hide the older red run of the other.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed failure 1),$(run_json CI 2026-01-01T00:05:00Z completed success 2)]"
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a same-named workflow in another file is not deduped away"
}

test_pat_fallback_follows_the_current_head() {
    need_jq || return 0
    # Poll 1 sees head A (in progress); a push moves the head to B, whose run
    # failed. A cached SHA would watch A forever and stop at the ceiling.
    reset 'PAT403'
    command printf '%s\n' "$SHA_A" "$SHA_B" >"$SB/heads"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z in_progress)]"
    runs "$SHA_B" "[$(run_json CI 2026-01-01T00:10:00Z completed failure)]"
    run_cw 7 --level 3
    assert_exit 1 "$RC" "the new head's red run is read -> exit 1"
    assert_equals "$SHA_B" "$(command tail -n 1 "$SB/runs.log" | command cut -d' ' -f1)" \
        "the last runs query used the CURRENT head SHA"
    assert_equals "2" "$(command wc -l <"$SB/view.log" | command tr -d ' ')" "the head was re-resolved every poll"
    # And a stale green head never passes the new one.
    reset 'PAT403'
    command printf '%s\n' "$SHA_B" >"$SB/heads"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "the old head's green runs say nothing about the new head"
}

test_pat_fallback_is_sticky() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z in_progress)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "pending until the checkpoint"
    assert_equals "1" "$(polls)" "the checks API was asked once, then skipped"
    assert_true "[ $(runs_calls) -ge 2 ]" "later polls went straight to the runs API"
    local notes
    notes="$(command printf '%s\n' "$OUT" | command grep -c 'falling back to GitHub Actions runs' || true)"
    assert_equals "1" "$notes" "the fallback is announced once, not every poll"
}

test_checks_readable_stays_primary() {
    need_jq || return 0
    reset '[{"bucket":"pass"}]'
    run_cw 7 --level 3
    assert_exit 0 "$RC" "a token that can read checks still uses them"
    assert_equals "checks" "$(val source "$OUT")" "source=checks"
    # The only runs read is the #1338 rerun cross-check on the would-be pass —
    # one call, not a switch of source.
    assert_equals "1" "$(runs_calls)" "the runs API was read once, by the cross-check"
    assert_not_contains "$OUT" "falling back" "no fallback announcement"
}

test_require_checks_api_disables_fallback() {
    reset 'PAT403'
    run_cw 7 --level 3 --require-checks-api
    assert_exit 3 "$RC" "--require-checks-api keeps the PAT refusal fail-loud"
    assert_contains "$OUT" "--require-checks-api forbids" "the refusal names the opt-out"
    assert_equals "0" "$(runs_calls)" "no runs query under --require-checks-api"
    reset 'PAT403'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API=1 \
        "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "the env var opts out the same way"
    reset 'PAT403'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API=yes \
        "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 2 "$RC" "a non-0/1 opt-out value is a usage error"
    assert_equals "0" "$(polls)" "and stops before polling"
    # The flag must not launder a malformed env value (#1393): it overwrites the
    # variable with 1, so validating that instead of the env would pass 'yes'.
    reset 'PAT403'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API=yes \
        "$CW" 7 --level 3 --require-checks-api --interval 0 2>&1)" || RC=$?
    assert_exit 2 "$RC" "a malformed opt-out env is reported even with the flag"
    assert_contains "$OUT" "LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API must be 0 or 1, got 'yes'" \
        "the usage error names the env value"
    assert_equals "0" "$(polls)" "and stops before polling (flag + bad env)"
    # The echoed value is an excerpt: bounded at 200 chars, like every other
    # operator-supplied string in the waiter's messages.
    local long
    long="$(command printf '%0300d' 0)"
    reset 'PAT403'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API="$long" \
        "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 2 "$RC" "a long malformed opt-out env is a usage error"
    assert_contains "$OUT" "got '${long:0:200}...'" "the echoed value is cut at 200 chars"
}

test_fallback_trigger_is_narrow() {
    reset 'ERROR'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a non-PAT gh error still fails loud"
    assert_equals "0" "$(runs_calls)" "and never reaches the fallback"
    reset 'PAT403_RC2'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "the PAT phrase at an exit other than 1 fails loud"
    assert_equals "0" "$(runs_calls)" "no fallback off a non-1 exit"
}

test_fallback_head_errors_fail_loud() {
    need_jq || return 0
    # Read 1 is the checks path's pre-read (#1271); it must SUCCEED so the PAT
    # refusal is reached and read 2 — the fallback's own — is the one that fails.
    reset 'PAT403'
    command printf '%s\n' "$SHA_A" VIEWERR >"$SB/heads"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "gh pr view failing -> exit 3"
    assert_not_contains "$OUT" "result=" "no result on a head-resolution error"
    assert_contains "$OUT" "falling back to GitHub Actions runs" "the failing read was the fallback's, after the switch"
    reset 'PAT403'
    command printf '%s\n' "$SHA_A" not-a-sha >"$SB/heads"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a malformed head SHA -> exit 3"
    assert_equals "0" "$(runs_calls)" "no runs query against a malformed SHA"
    reset 'PAT403'
    command printf '%s\n' "$SHA_A" "${SHA_A%a}" >"$SB/heads"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a 39-char hex SHA -> exit 3 (length guard)"
    assert_equals "0" "$(runs_calls)" "no runs query against a short SHA"
    reset 'PAT403'
    runs "$SHA_A" 'RUNERR'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "gh run list failing -> exit 3, never a pass"
    assert_contains "$OUT" "Internal Server Error" "gh's own error is relayed"
    assert_not_contains "$OUT" "result=" "no result on a runs-API error"
    reset 'PAT403'
    runs "$SHA_A" 'RUNHANG'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_POLL_TIMEOUT=1 \
        "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "a hung gh run list is bounded -> exit 3"
    assert_contains "$OUT" "gh run list --commit $SHA_A did not answer" "the bound is what fired, and it is named"
}

test_fallback_full_page_fails_loud() {
    need_jq || return 0
    # A full page of runs may be truncated: a failing workflow's latest run
    # could sit past it. 1000 green runs of distinct workflows must NOT pass —
    # while 999 (one under the page) are still judged normally.
    local i body=""
    i=0
    while [ "$i" -lt 999 ]; do
        body="$body${body:+,}$(run_json "W$i" 2026-01-01T00:00:00Z completed success)"
        i=$((i + 1))
    done
    reset 'PAT403'
    runs "$SHA_A" "[$body]"
    run_cw 7 --level 3
    assert_exit 0 "$RC" "999 runs (one under the page) are judged, not refused"
    body="$body,$(run_json W999 2026-01-01T00:00:00Z completed success)"
    reset 'PAT403'
    runs "$SHA_A" "[$body]"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a full page of runs fails loud, never reads green"
    assert_contains "$OUT" "may be truncated" "the truncation is named"
    assert_not_contains "$OUT" "result=pass" "no pass on a possibly-truncated read"
}

test_fallback_forwards_repo() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --repo octo/demo
    assert_exit 0 "$RC" "--repo fallback run passes"
    assert_equals "view octo/demo" "$(command head -n 1 "$SB/view.log")" "--repo reaches gh pr view"
    assert_equals "$SHA_A octo/demo" "$(command head -n 1 "$SB/runs.log")" "--repo reaches gh run list"
}
