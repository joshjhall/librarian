# shellcheck shell=bash
# ci-wait.sh checks-API areas: state reduction, the bound, delegation, fail-loud.
#
# Sourced, not executed: dispatched by tests/validate-ci-wait.sh, which sources
# the shared stubs/helpers (tests/lib/ci-wait-sandbox.sh) first.

# --- 1. State reduction --------------------------------------------------------

test_all_pass_exits_0() {
    need_jq || return 0
    reset '[{"bucket":"pass"},{"bucket":"skipping"}]'
    run_cw 7 --level 3
    assert_exit 0 "$RC" "all checks passed -> exit 0"
    assert_equals "pass" "$(val result "$OUT")" "result=pass"
    assert_equals "1" "$(polls)" "a resolved state needs one poll"
}

test_fail_exits_1() {
    need_jq || return 0
    reset '[{"bucket":"pass"},{"bucket":"fail"}]'
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a failed check -> exit 1 (triage), not a pass"
    assert_equals "fail" "$(val result "$OUT")" "result=fail"
}

test_cancel_is_a_fail() {
    need_jq || return 0
    reset '[{"bucket":"pass"},{"bucket":"cancel"}]'
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a cancelled check is a failure, never a pass"
}

test_fail_beats_pending() {
    need_jq || return 0
    reset '[{"bucket":"pending"},{"bucket":"fail"}]'
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a red check is final even while others are pending"
}

test_pending_then_pass() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]' '[{"bucket":"pending"}]' '[{"bucket":"pass"}]'
    run_cw 7 --level 3
    assert_exit 0 "$RC" "pending resolves to pass -> exit 0"
    assert_equals "3" "$(polls)" "the waiter kept polling until CI resolved"
}

test_empty_check_list_is_pending_not_pass() {
    need_jq || return 0
    reset '[]' '[{"bucket":"pass"}]'
    run_cw 7 --level 3
    assert_exit 0 "$RC" "eventually passes once checks register"
    assert_equals "2" "$(polls)" "an empty check list was NOT read as green on poll 1"
}

# --- 2. The bound -----------------------------------------------------------------

test_stuck_ci_stops_at_ceiling() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    run_cw 7 --level 4
    assert_exit 9 "$RC" "never-finishing CI -> stop, exit 9"
    assert_equals "pending" "$(val result "$OUT")" "result=pending at the stop"
    assert_equals "stop" "$(val verdict "$OUT")" "verdict=stop"
    assert_equals "45" "$(val ceiling_min "$OUT")" "default ceiling is 45 min"
    assert_equals "2" "$(val extensions_used "$OUT")" "both L4 extensions were carried forward"
    assert_true "[ $(polls) -le 12 ]" "stops at the ceiling (~10 polls of 5 min), not by running away"
}

test_timeout_env_moves_the_ceiling() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_TIMEOUT=5 \
        LIBRARIAN_CI_WAIT_MAX_EXTENSIONS=0 "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 9 "$RC" "a 5-min, no-extension budget stops"
    assert_equals "5" "$(val ceiling_min "$OUT")" "the env override reached the bound"
    # The stub clock reads 5 min at the first poll (start costs one tick), so
    # the first pending answer is already at the 5-min ceiling.
    assert_equals "1" "$(polls)" "stopped on the first poll that reached 5 min"
}

test_l2_exits_at_checkpoint() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    run_cw 7 --level 2
    assert_exit 8 "$RC" "L1-L2 crossing the checkpoint -> exit 8 for the human"
    assert_equals "checkpoint" "$(val verdict "$OUT")" "verdict=checkpoint"
    assert_equals "0" "$(val extensions_used "$OUT")" "an L2 wait never auto-extends"
}

test_resume_after_checkpoint_extend() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    run_cw 7 --level 2 --elapsed-min 15 --extensions-used 1
    assert_exit 8 "$RC" "the resumed wait reaches the next checkpoint"
    assert_equals "1" "$(val extensions_used "$OUT")" "the granted extension was honoured"
    assert_true "[ $(val elapsed_min "$OUT") -ge 30 ]" "carried minutes count toward the next checkpoint"
}

test_resumed_elapsed_counts_toward_ceiling() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    run_cw 7 --level 4 --elapsed-min 44 --extensions-used 2
    assert_exit 9 "$RC" "44 carried minutes + one poll crosses the 45-min ceiling"
    assert_equals "1" "$(polls)" "stopped on poll 1 — the carried time was not discarded"
}

# --- 3. Delegation ------------------------------------------------------------------

test_verdict_comes_from_the_timeout_helper() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_TIMEOUT=abc \
        "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 2 "$RC" "a bad env var surfaces through ci-wait-timeout.sh as exit 2"
    assert_contains "$OUT" "LIBRARIAN_CI_WAIT_TIMEOUT" "the helper's own diagnostic is relayed"
}

test_bad_level_fails_loud_via_helper() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    run_cw 7 --level 9
    assert_exit 2 "$RC" "--level 9 is refused by the helper that owns the rule"
}

# --- 4. Fail loud ---------------------------------------------------------------------

test_gh_error_is_exit_3_not_pass() {
    reset 'ERROR'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a gh failure -> exit 3, never a pass"
    assert_contains "$OUT" "bad gateway" "gh's own error is relayed"
    assert_not_contains "$OUT" "result=pass" "no pass is printed on a gh error"
}

test_hung_gh_is_bounded() {
    reset 'HANG'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_POLL_TIMEOUT=1 \
        "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "a gh call that never answers is bounded -> exit 3"
    assert_contains "$OUT" "did not answer" "the timeout is named"
}

test_no_checks_reported_is_pending() {
    need_jq || return 0
    reset 'NOCHECKS' '[{"bucket":"pass"}]'
    run_cw 7 --level 3
    assert_exit 0 "$RC" "gh's 'no checks reported' error is pending, not exit 3"
    assert_equals "2" "$(polls)" "it kept polling past the not-yet-registered state"
}

test_no_checks_match_is_anchored_and_rc_gated() {
    reset 'NOCHECKS_RC2'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "the no-checks message at an exit other than 1 fails loud"
    reset 'EMBEDDED'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a real error that merely contains the phrase fails loud"
    assert_not_contains "$OUT" "result=" "neither case emitted a result"
}

test_repo_flag_reaches_gh() {
    need_jq || return 0
    reset '[{"bucket":"pass"}]'
    run_cw 7 --level 3 --repo octo/demo
    assert_exit 0 "$RC" "--repo run passes"
    assert_equals "octo/demo" "$(command cat "$SB/gh.repo")" "--repo is forwarded to gh"
}

test_extend_without_numeric_k_fails_loud() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    # A copy of the waiter beside a helper that answers `extend` with no K —
    # SCRIPT_DIR resolves the sibling, so no test-only override is needed.
    local d="$SB/badhelper"
    command mkdir -p "$d"
    command cp "$CW" "$REPO_ROOT/plugins/workflow/scripts/bounded-run.sh" \
        "$REPO_ROOT/plugins/workflow/scripts/pr-conflict.sh" \
        "$REPO_ROOT/plugins/workflow/scripts/ci-wait-platform.sh" \
        "$REPO_ROOT/plugins/workflow/scripts/ci-wait-config.sh" \
        "$REPO_ROOT/plugins/workflow/scripts/librarian-config-ref.sh" \
        "$REPO_ROOT/plugins/workflow/scripts/forge-platform.sh" \
        "$REPO_ROOT/plugins/workflow/scripts/librarian-config-env.sh" "$d/"
    command printf '#!/usr/bin/env bash\necho verdict=extend\necho ceiling_min=45\necho extensions_used=\n' \
        >"$d/ci-wait-timeout.sh"
    command chmod +x "$d/ci-wait-timeout.sh" "$d/ci-wait.sh"
    RC=0
    OUT="$(cw_env "$d/ci-wait.sh" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "an extend with an empty extensions_used fails loud"
    assert_contains "$OUT" "without a numeric extensions_used" "the guard names the problem"
}

test_usage_errors() {
    reset '[{"bucket":"pass"}]'
    run_cw --level 3
    assert_exit 2 "$RC" "missing PR -> exit 2"
    run_cw 7
    assert_exit 2 "$RC" "missing --level -> exit 2"
    run_cw abc --level 3
    assert_exit 2 "$RC" "non-numeric PR -> exit 2"
    run_cw 7 --level 3 --elapsed-min -1
    assert_exit 2 "$RC" "negative --elapsed-min -> exit 2"
    run_cw 7 --level 3 --bogus
    assert_exit 2 "$RC" "unknown flag -> exit 2"
    assert_equals "0" "$(polls)" "no usage error ever reached gh"
}

test_bad_poll_timeout_env_fails_loud() {
    reset '[{"bucket":"pass"}]'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_POLL_TIMEOUT=0 \
        "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 2 "$RC" "a zero poll timeout is refused, not run unbounded"
}
