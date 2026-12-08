# shellcheck shell=bash
# ci-wait.sh head pinning (#1271).
#
# Sourced, not executed: dispatched by tests/validate-ci-wait.sh, which sources
# the shared stubs/helpers (tests/lib/ci-wait-sandbox.sh) first.

# --- 6. Head pinning (#1271) ----------------------------------------------------------
# The race itself: the push landed (B) but GitHub's PR head still names the old
# green commit (A). Unpinned, poll 1 reads A's checks and passes at elapsed 0.
test_stale_head_with_green_checks_is_pending() {
    need_jq || return 0
    reset '[]'
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "the old head's green checks never pass the expected head"
    assert_equals "pending" "$(val result "$OUT")" "result=pending, not pass"
    assert_equals "$SHA_A" "$(val head "$OUT")" "head= names the commit actually read"
    assert_contains "$OUT" "not the expected $SHA_B" "the mismatch is named"
    local notes
    notes="$(command printf '%s\n' "$OUT" | command grep -c 'waiting for it to catch up' || true)"
    assert_equals "1" "$notes" "the mismatch note is printed once, not every poll"
    assert_true "[ $(polls) -ge 2 ]" "once-only is measured over several polls"
    # A stale head's RED checks are about another commit too: pending, not fail.
    reset '[]'
    command printf '%s\n' '[{"bucket":"fail"}]' >"$SB/checks.$SHA_A"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "the old head's red checks never fail the expected head"
    assert_equals "pending" "$(val result "$OUT")" "stale red -> result=pending"
}

# The PR catches up to B, whose checks have not registered: A's green checks
# are read on poll 1 (and overridden), then B's ZERO checks stay pending.
test_new_head_with_no_checks_is_pending() {
    need_jq || return 0
    reset '[]'
    command printf '%s\n' "$SHA_A" "$SHA_A" "$SHA_B" >"$SB/heads"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    command printf '[]\n' >"$SB/checks.$SHA_B"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "0 check runs on the head SHA is pending"
    assert_equals "$SHA_B" "$(val head "$OUT")" "head=B"
}

# The PR head catches up mid-wait: pending while A, pass once B is green.
test_head_catches_up_then_passes() {
    need_jq || return 0
    reset '[]'
    # Two head reads per poll: poll 1 sees A, A; poll 2 onward sees B.
    command printf '%s\n' "$SHA_A" "$SHA_A" "$SHA_B" >"$SB/heads"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_B"
    run_cw 7 --level 3 --expect-head "$SHA_B"
    assert_exit 0 "$RC" "pass once the expected head is green"
    assert_equals "$SHA_B" "$(val head "$OUT")" "the pass is for B"
    assert_equals "2" "$(polls)" "poll 1 (stale head) did not decide"
}

# The head moves between the two bracket reads: the checks state may be
# either commit's, so it is pending — even with no --expect-head.
test_head_moving_mid_read_is_pending() {
    need_jq || return 0
    reset '[]'
    command printf '%s\n' "$SHA_A" "$SHA_B" >"$SB/heads"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    command printf '[]\n' >"$SB/checks.$SHA_B"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "A's green checks read while the head moved to B never pass"
    assert_equals "$SHA_B" "$(val head "$OUT")" "head= is the post-read head"
    # Pinned: the post-read head MATCHES --expect-head, so only the bracket
    # rule stands between A's green checks and a pass for B.
    reset '[]'
    command printf '%s\n' "$SHA_A" "$SHA_B" >"$SB/heads"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    command printf '[]\n' >"$SB/checks.$SHA_B"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "pinned: a head that moved mid-read never passes"
    assert_equals "pending" "$(val result "$OUT")" "pinned: result=pending"
    assert_equals "$SHA_B" "$(val head "$OUT")" "pinned: head=B"
}

# Every verdict names its head, on both sources and every exit that emits one.
test_every_verdict_names_its_head() {
    need_jq || return 0
    local spec want lvl
    for spec in "0:3:$GREEN" '1:3:[{"bucket":"fail"}]' '8:2:[]' '9:3:[]'; do
        want="${spec%%:*}"
        lvl="${spec#*:}"
        lvl="${lvl%%:*}"
        reset "${spec#*:*:}"
        run_cw 7 --level "$lvl" --expect-head "$SHA_A"
        assert_exit "$want" "$RC" "checks source, exit $want"
        assert_equals "$SHA_A" "$(val head "$OUT")" "checks source, exit $want carries head="
    done
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "actions source passes"
    assert_equals "$SHA_A" "$(val head "$OUT")" "actions source carries head="
    # The fallback honors --expect-head too.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "actions source: a stale head's green runs never pass"
}

# The PAT switch re-resolves the head: the checks pre-read saw A, the fallback
# reads B, and the verdict is pinned to B — the commit it actually judged.
test_pat_transition_pins_the_fallback_head() {
    need_jq || return 0
    reset 'PAT403'
    command printf '%s\n' "$SHA_A" "$SHA_B" >"$SB/heads"
    runs "$SHA_B" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --expect-head "$SHA_B"
    assert_exit 0 "$RC" "B's green runs pass once the fallback reads B"
    assert_equals "$SHA_B" "$(val head "$OUT")" "head= is the fallback's head, not the pre-read's"
    assert_equals "actions" "$(val source "$OUT")" "source=actions"
}

test_expect_head_must_be_a_sha() {
    local bad
    for bad in '' nope "${SHA_A%a}" "${SHA_A}a" "$(command printf '%s' "$SHA_A" | command tr a A)"; do
        reset '[]'
        run_cw 7 --level 3 --expect-head "$bad"
        assert_exit 2 "$RC" "--expect-head '$bad' is a usage error"
        assert_equals "0" "$(polls)" "no poll on a bad --expect-head"
    done
}

# The checks path resolves the head twice per poll; a failure at EITHER read is
# exit 3 with no result — an unpinned state must never stand in for a pinned one.
test_checks_path_head_errors_fail_loud() {
    need_jq || return 0
    local heads
    for heads in 'VIEWERR' 'not-a-sha' "$SHA_A VIEWERR" "$SHA_A not-a-sha"; do
        reset "$GREEN"
        # shellcheck disable=SC2086 # word-split on purpose: one head per line
        command printf '%s\n' $heads >"$SB/heads"
        run_cw 7 --level 3
        assert_exit 3 "$RC" "head read sequence '$heads' on the checks path -> exit 3"
        assert_not_contains "$OUT" "result=" "no result for head sequence '$heads'"
    done
    reset "$GREEN"
    command printf '%s\n' "$SHA_A" "$SHA_A" "VIEWERR" >"$SB/heads"
    # Make poll 1 pending so a poll 2 happens and its first read is the one that fails.
    command printf '[]\n' >"$SB/checks.$SHA_A"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a head read failing on a LATER poll -> exit 3"
    assert_not_contains "$OUT" "result=" "no result when a later poll's head read fails"
}

# gh >= 2.106 appends a `hint:` block to `pr view` on stderr, which bounded_run
# merges into the capture. Seen live on PR #1293: every poll died at exit 3.
test_gh_hint_does_not_break_head_reads() {
    need_jq || return 0
    reset "$GREEN"
    command printf '%s\n' "HINT:$SHA_A" >"$SB/heads"
    run_cw 7 --level 3 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "a hinted head read still passes (checks path)"
    assert_equals "$SHA_A" "$(val head "$OUT")" "head= is the SHA, not the hint"
    reset 'PAT403'
    command printf '%s\n' "HINT:$SHA_A" >"$SB/heads"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "a hinted head read still passes (actions fallback)"
    assert_equals "$SHA_A" "$(command head -n 1 "$SB/runs.log" | command cut -d' ' -f1)" "runs queried for the bare SHA"
    # Two DIFFERENT SHAs in one answer cannot be pinned: fail loud.
    reset "$GREEN"
    command printf '%s\n' "TWO:$SHA_A:$SHA_B" >"$SB/heads"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "two different head SHAs -> exit 3"
    assert_contains "$OUT" "two head SHAs" "the ambiguity is named"
    assert_not_contains "$OUT" "result=" "no result on an ambiguous head"
}

# Operator rule: without --expect-head, warn ONCE that the verdict is unpinned;
# with it, never. Exit codes are identical either way.
test_unpinned_warning_once_without_flag() {
    need_jq || return 0
    local n
    reset '[]' '[]' "$GREEN"
    run_cw 7 --level 3
    assert_exit 0 "$RC" "unpinned run still passes with exit 0"
    n="$(command printf '%s\n' "$OUT" | command grep -c 'not pinned to a pushed SHA' || true)"
    assert_equals "1" "$n" "the unpinned warning appears exactly once over a 3-poll wait"
    reset '[]' '[]' "$GREEN"
    run_cw 7 --level 3 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "pinned run passes with the same exit 0"
    assert_not_contains "$OUT" "not pinned to a pushed SHA" "no unpinned warning with --expect-head"
    reset '[]'
    run_cw 7 --level 2
    assert_exit 8 "$RC" "unpinned checkpoint exit unchanged"
    reset '[]'
    run_cw 7 --level 2 --expect-head "$SHA_A"
    assert_exit 8 "$RC" "pinned checkpoint exit unchanged"
}
