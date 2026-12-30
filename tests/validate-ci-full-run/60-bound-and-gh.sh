# shellcheck shell=bash
# The --timeout-min bound, and gh calls that fail or answer with something else.
#
# Sourced, not executed: dispatched by tests/validate-ci-full-run.sh, which
# defines $CFR and sources tests/lib/ci-full-run-sandbox.sh first.

# --- The bound and gh failures ----------------------------------------------------

test_still_running_at_the_bound_is_exit_9() {
    need_jq || return 0
    local mode
    for mode in join rerun; do
        if [ "$mode" = join ]; then
            reset "[$(run_json 300 in_progress "" pull_request 2026-12-07T11:00:00Z)]"
            view_json in_progress "" 1 >"$SB/state/view.300"
        else
            reset "[$(run_json 300 completed failure pull_request 2026-12-07T11:00:00Z)]"
            view_json completed failure 1 >"$SB/state/view.300"
            view_json in_progress "" 2 >"$SB/state/view.300.rerun"
        fi
        run_cfr --timeout-min 3
        assert_exit 9 "$RC" "$mode: a run still going at --timeout-min is exit 9"
        assert_contains "$OUT" "result=timeout" "$mode: result=timeout"
        assert_contains "$OUT" "run_id=300" "$mode: naming the run to rejoin"
        # The stub clock moves 60 s per read, so a 3-min bound allows a handful
        # of polls. A bound that never fired would poll until the clock wrapped.
        assert_true "[ \"\$(command grep -c '^run view 300' \"$SB/state/gh.log\")\" -le 6 ]" \
            "$mode: the bound fired after a few polls, not eventually"
    done
}

test_gh_failures_are_exit_3() {
    need_jq || return 0
    local verb
    for verb in pr-view run-list run-view run-rerun; do
        narrowed_then "$(view_json completed success 2)"
        : >"$SB/state/fail.$verb"
        run_cfr
        assert_exit 3 "$RC" "a failed gh ${verb/-/ } is exit 3"
        assert_not_contains "$OUT" "result=pass" "gh ${verb/-/ } failing is never a pass"
        # gh's own stderr reaches $GH_ERR and so the exit-3 message. A merged
        # bounded_run relay (#1424) left GH_ERR empty and this diagnostic blank.
        assert_contains "$OUT" "stub: ${verb/-/ } failed" "gh ${verb/-/ } failing: its stderr is in the exit-3 message"
    done
}

# gh 2.106 prints a `gh event listen` hint block on `pr view` for an OPEN PR,
# on stderr. bounded_run used to merge stderr into the capture, so the head
# read as `hint:` and every tiered merge died exit 3 (#1424). Two layers fix
# it, so neither iteration alone pins the stream split: current_head's SHA-line
# pick would survive a merged relay. The split is pinned here by
# test_gh_failures_are_exit_3's GH_ERR assertion; these iterations pin that a
# hint on either stream still resolves the head end to end.
test_gh_hint_block_does_not_become_the_head() {
    need_jq || return 0
    local fd
    for fd in 2 1; do
        reset "[$(run_json 101 completed success pull_request 2026-12-07T10:00:00Z)]"
        view_json completed success >"$SB/state/view.101"
        : >"$SB/state/hint.$fd"
        run_cfr
        assert_exit 0 "$RC" "a hint on fd $fd still resolves the head and reuses its green run"
        assert_contains "$OUT" "result=pass" "hint on fd $fd: pass"
        assert_not_contains "$OUT" "returned no head SHA" "hint on fd $fd: the hint is never parsed as the head"
    done
}

# An answer with no SHA line is a gh failure (exit 3), never a moved branch.
test_a_head_with_no_sha_is_exit_3_never_head_moved() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    command printf 'not-a-sha\n' >"$SB/state/heads"
    run_cfr
    assert_exit 3 "$RC" "no SHA line is exit 3"
    assert_not_contains "$OUT" "result=head-moved" "a garbled answer is never reported as a moved branch"
    assert_contains "$OUT" "returned no head SHA" "and says so"
}
