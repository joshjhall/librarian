# shellcheck shell=bash
# ci-wait.sh on a PR that conflicts with its base (#1642).
#
# Sourced, not executed: dispatched by tests/validate-ci-wait.sh, which sources
# the shared stubs/helpers (tests/lib/ci-wait-sandbox.sh) first.

# merge_states <line>... — script the mergeability reads (last one repeats).
merge_states() {
    command printf '%s\n' "$@" >"$SB/merge"
}

merge_reads() {
    [ -f "$SB/merge.log" ] || { command printf '0' && return 0; }
    command wc -l <"$SB/merge.log" | command tr -d ' '
}

# PR #1633's shape: nothing ever registers, because GitHub cannot build the
# merge ref. Before #1642 this ran to the ceiling.
test_conflicting_pr_exits_5() {
    need_jq || return 0
    local states
    for states in '[]' NOCHECKS '[{"bucket":"pending"}]'; do
        reset "$states"
        merge_states "CONFLICTING DIRTY"
        run_cw 7 --level 4 --expect-head "$SHA_A" --repo o/r
        assert_exit 5 "$RC" "$states + CONFLICTING -> exit 5"
        assert_equals "conflict" "$(val result "$OUT")" "$states: result=conflict"
        assert_equals "$SHA_A" "$(val head "$OUT")" "$states: head= names the conflicting commit"
        assert_contains "$OUT" "conflicts with base; no CI will run; rebase" "$states: the message names the next action"
        assert_equals "2" "$(polls)" "$states: decided on the second poll, not at the ceiling"
        assert_equals "merge o/r" "$(command head -n 1 "$SB/merge.log")" "$states: --repo reaches the mergeability read"
    done
    # mergeStateStatus alone can say it, and a gh hint block ahead of the answer
    # does not hide it (#1424).
    for states in "MERGEABLE DIRTY" "HINT:CONFLICTING DIRTY"; do
        reset '[]'
        merge_states "$states"
        run_cw 7 --level 4 --expect-head "$SHA_A"
        assert_exit 5 "$RC" "$states -> exit 5"
        assert_equals "2" "$(merge_reads)" "$states: after two reads"
    done
    # Unpinned waits get the same exit.
    reset '[]'
    merge_states "CONFLICTING DIRTY"
    run_cw 7 --level 4
    assert_exit 5 "$RC" "no --expect-head: still exit 5"
}

test_unknown_mergeability_keeps_waiting() {
    need_jq || return 0
    reset '[]'
    merge_states "UNKNOWN UNKNOWN"
    run_cw 7 --level 4 --expect-head "$SHA_A"
    assert_exit 9 "$RC" "UNKNOWN forever runs to the ceiling, never exit 5"
    assert_true "[ $(merge_reads) -ge 3 ]" "it was asked on every poll"
    reset '[]' '[]' '[]' "$GREEN"
    merge_states "UNKNOWN UNKNOWN"
    run_cw 7 --level 4 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "UNKNOWN, then green checks -> pass"
}

test_unknown_settles_into_conflict() {
    need_jq || return 0
    reset '[]'
    merge_states "UNKNOWN UNKNOWN" "UNKNOWN UNKNOWN" "CONFLICTING DIRTY"
    run_cw 7 --level 4 --expect-head "$SHA_A"
    assert_exit 5 "$RC" "UNKNOWN settling into CONFLICTING -> exit 5"
    assert_equals "4" "$(merge_reads)" "two UNKNOWN reads, then two that agree"
}

# A conflict first seen on the poll that ends the wait has no next poll to
# confirm it. Reported as pending, it would read as slow CI.
test_conflict_on_the_last_poll_is_confirmed() {
    need_jq || return 0
    local level end n i
    for level in 4 2; do
        end=9 && [ "$level" = 4 ] || end=8
        reset '[]'
        merge_states "UNKNOWN UNKNOWN"
        run_cw 7 --level "$level" --expect-head "$SHA_A"
        assert_exit "$end" "$RC" "L$level: UNKNOWN ends the wait at $end"
        n="$(merge_reads)"
        reset '[]'
        : >"$SB/merge"
        for ((i = 1; i < n; i++)); do command printf 'UNKNOWN UNKNOWN\n' >>"$SB/merge"; done
        command printf 'CONFLICTING DIRTY\n' >>"$SB/merge"
        run_cw 7 --level "$level" --expect-head "$SHA_A"
        assert_exit 5 "$RC" "L$level: CONFLICTING on the last poll is confirmed -> exit 5"
        assert_equals "conflict" "$(val result "$OUT")" "L$level: result=conflict"
        assert_equals "$((n + 1))" "$(merge_reads)" "L$level: by one extra read"
        reset '[]'
        : >"$SB/merge"
        for ((i = 1; i < n; i++)); do command printf 'UNKNOWN UNKNOWN\n' >>"$SB/merge"; done
        command printf '%s\n' "CONFLICTING DIRTY" "MERGEABLE CLEAN" >>"$SB/merge"
        run_cw 7 --level "$level" --expect-head "$SHA_A"
        assert_exit "$end" "$RC" "L$level: not repeated -> the wait's own exit $end"
        assert_equals "pending" "$(val result "$OUT")" "L$level: result=pending"
    done
}

# Back to back, both reads could return the same stale pre-rebase answer. The
# last poll has no poll sleep after it, so the confirming read brings its own.
test_last_poll_confirmation_is_spaced() {
    need_jq || return 0
    local level n i want
    for level in 4 2; do
        reset '[]'
        merge_states "UNKNOWN UNKNOWN"
        run_cw 7 --level "$level" --expect-head "$SHA_A"
        n="$(merge_reads)"
        reset '[]'
        : >"$SB/merge"
        want=""
        for ((i = 1; i <= n; i++)); do
            [ "$i" -eq "$n" ] || command printf 'UNKNOWN UNKNOWN\n' >>"$SB/merge"
            want="${want}read,sleep 7,"
        done
        command printf 'CONFLICTING DIRTY\n' >>"$SB/merge"
        # Not run_cw: it pins --interval 0.
        RC=0
        OUT="$(cw_env "$CW" 7 --level "$level" --interval 7 --expect-head "$SHA_A" 2>&1)" || RC=$?
        assert_exit 5 "$RC" "L$level: CONFLICTING on the last poll -> exit 5"
        assert_equals "${want}read," "$(command tr '\n' ',' <"$SB/order.log")" \
            "L$level: the confirming read waits one poll interval"
    done
}

# Right after a rebase the first read can still be the old answer. Ending there
# would answer the rebase with "rebase" again. An UNKNOWN between two
# conflicting reads breaks the streak.
test_one_conflicting_read_is_not_enough() {
    need_jq || return 0
    reset '[]' '[]' '[]' "$GREEN"
    merge_states "CONFLICTING DIRTY" "UNKNOWN UNKNOWN" "CONFLICTING DIRTY" "MERGEABLE CLEAN"
    run_cw 7 --level 4 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "non-consecutive CONFLICTING reads never end the wait"
    assert_equals "3" "$(merge_reads)" "every pending poll asked"
    # A failed read breaks the streak too.
    reset '[]' '[]' '[]' "$GREEN"
    merge_states "CONFLICTING DIRTY" MERGEERR "CONFLICTING DIRTY"
    run_cw 7 --level 4 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "CONFLICTING, failed read, CONFLICTING never ends the wait"
}

# An unpinned wait follows the PR to a new head. One conflicting read of each
# commit is not two reads of either.
test_streak_restarts_on_a_new_head() {
    need_jq || return 0
    reset '[]' '[]' "$GREEN"
    # Each poll reads the head twice, so this is A for poll 1 and B from poll 2.
    command printf '%s\n' "$SHA_A" "$SHA_A" "$SHA_B" >"$SB/heads"
    merge_states "CONFLICTING DIRTY $SHA_A" "CONFLICTING DIRTY $SHA_B"
    run_cw 7 --level 4
    assert_exit 0 "$RC" "one conflicting read per head never ends the wait"
    assert_equals "2" "$(merge_reads)" "both heads were asked about"
}

test_mergeable_pr_is_unchanged() {
    need_jq || return 0
    reset "$GREEN"
    merge_states "CONFLICTING DIRTY"
    run_cw 7 --level 4 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "a pass is reported as a pass"
    assert_equals "0" "$(merge_reads)" "a settled result never asks about conflicts"
    reset '[{"bucket":"fail"}]'
    merge_states "CONFLICTING DIRTY"
    run_cw 7 --level 4 --expect-head "$SHA_A"
    assert_exit 1 "$RC" "a fail is reported as a fail"
    assert_equals "0" "$(merge_reads)" "nor does a fail"
    reset '[]'
    merge_states "MERGEABLE BLOCKED"
    run_cw 7 --level 4 --expect-head "$SHA_A"
    assert_exit 9 "$RC" "MERGEABLE with no checks still ends at the ceiling"
}

# The conflict is asked about the head being waited on, and only that one.
test_conflict_of_another_head_is_ignored() {
    need_jq || return 0
    # The PR still names the pre-rebase commit A, whose conflict B resolved.
    reset '[]'
    merge_states "CONFLICTING DIRTY"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "a stale PR head's conflict does not end the wait for B"
    assert_equals "0" "$(merge_reads)" "and is not even asked"
    # The head moves between the checks read and the mergeability read.
    reset '[]'
    merge_states "CONFLICTING DIRTY $SHA_B"
    run_cw 7 --level 2 --expect-head "$SHA_A"
    assert_exit 8 "$RC" "a conflict read for another commit is ignored"
}

test_unreadable_mergeability_keeps_waiting() {
    need_jq || return 0
    local bad notes
    for bad in MERGEERR "NONSENSE DIRTY"; do
        reset '[]' '[]' '[]' "$GREEN"
        merge_states "$bad"
        run_cw 7 --level 4 --expect-head "$SHA_A"
        assert_exit 0 "$RC" "'$bad': the wait goes on to the real verdict"
        notes="$(command printf '%s\n' "$OUT" | command grep -c 'could not read whether PR #7 conflicts' || true)"
        assert_equals "1" "$notes" "'$bad': noted once, not every poll"
        case "$bad" in
            MERGEERR) assert_contains "$OUT" "(gh exit 1: HTTP 502: bad  gateway)" "the note quotes gh, control bytes blanked" ;;
            *) assert_contains "$OUT" "NONSENSE DIRTY)" "the note quotes the answer it could not read" ;;
        esac
    done
}

# gh's stderr never reaches the parse (#1302). An answer-shaped line there is the
# only text that tells a merged capture from a clean one, because the parse skips
# lines of any other shape.
test_mergeability_is_read_from_stdout_only() {
    need_jq || return 0
    reset '[]' '[]' '[]' "$GREEN"
    merge_states "STDERR:CONFLICTING DIRTY"
    run_cw 7 --level 4 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "a conflict named only on stderr never ends the wait"
    assert_contains "$OUT" "(gh exit 0: $SHA_A CONFLICTING DIRTY" "the note still quotes gh's stderr"
    reset '[]'
    : >"$SB/hint"
    merge_states "CONFLICTING DIRTY"
    local tdir="$SB/tmp"
    command mkdir -p "$tdir"
    RC=0
    OUT="$(cw_env TMPDIR="$tdir" "$CW" 7 --level 4 --interval 0 --expect-head "$SHA_A" 2>&1)" || RC=$?
    assert_exit 5 "$RC" "a stderr hint beside a real conflict -> exit 5"
    assert_equals "" "$(command ls -A "$tdir")" "no temp file left after the mergeability reads"
    # No temp file: the answer still counts, only gh's stderr is lost.
    local d="$SB/no-mktemp"
    command mkdir -p "$d"
    command printf '#!/usr/bin/env bash\ncase "$*" in *pr-conflict*) : >"%s"; exit 1 ;; esac\nexec "%s" "$@"\n' \
        "$d/refused" "$(command -v mktemp)" >"$d/mktemp"
    command chmod +x "$d/mktemp"
    reset '[]'
    merge_states "CONFLICTING DIRTY"
    RC=0
    OUT="$(cw_env PATH="$d:$STUB_BIN:$PATH" "$CW" 7 --level 4 --interval 0 --expect-head "$SHA_A" 2>&1)" || RC=$?
    assert_file_exists "$d/refused" "the mktemp stub refused pr-conflict.sh's temp file"
    assert_exit 5 "$RC" "no temp file for gh's stderr: the conflict is still read"
}

test_hung_mergeability_read_is_bounded() {
    need_jq || return 0
    reset '[]' "$GREEN"
    merge_states MERGEHANG
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_POLL_TIMEOUT=1 \
        "$CW" 7 --level 4 --interval 0 --expect-head "$SHA_A" 2>&1)" || RC=$?
    assert_exit 0 "$RC" "a hung mergeability read is cut off and the wait goes on"
    assert_contains "$OUT" "could not read whether PR #7 conflicts with its base (gh exit 124" "and is noted as a timeout"
}

test_conflict_in_actions_fallback() {
    need_jq || return 0
    reset PAT403
    merge_states "CONFLICTING DIRTY"
    run_cw 7 --level 4 --expect-head "$SHA_A"
    assert_exit 5 "$RC" "zero runs + CONFLICTING under the PAT fallback -> exit 5"
    assert_equals "actions" "$(val source "$OUT")" "source=actions"
}
