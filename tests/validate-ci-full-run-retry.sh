#!/usr/bin/env bash
# ci-full-run.sh — waiting for the repo's own automatic retry (#1440).
#
# bsd-probe-retry.yml re-runs a CI run in place when its only red is a bsd-probe
# that never got a macOS runner. ci-full-run.sh used to report that run as failed
# before the new attempt had started. The two ways to get this wrong:
#
#   - too eager: a fail while a retry is due, which stops the merge step;
#   - too patient: a wait on a REAL failure, which delays its triage. So each
#     condition of the retry has a case where it alone is missing, and each must
#     answer at once.
#
# The job names and bound come from the base's .claude/ci-tiering.yml.
# validate-bsd-probe-retry.sh pins this repo's values to bin/bsd-probe-retry.sh.
#
# Pure bash + jq + git; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CFR="$REPO_ROOT/plugins/workflow/scripts/ci-full-run.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "ci-full-run.sh: waiting for an automatic retry (#1440)"

# shellcheck source=tests/lib/ci-full-run-sandbox.sh
source "$SCRIPT_DIR/lib/ci-full-run-sandbox.sh"

PROBE="Mac probe"
NO_RUNNER="cancelled 0 $PROBE"
DECLARED="auto_retry_job: $PROBE
auto_retry_max_attempts: 2
merge_gate_check: Merge gate"

command env "${GIT_SCRUB[@]/#/-u}" git init -q "$SB/repo"

# jobs <attempt> ["<conclusion|null> <steps> <name>"...] — run 100's jobs on that
# attempt: three green FULL legs, a skipped job and a red Merge gate, plus these.
jobs() {
    local att="$1" row
    shift
    for row in "success 6 Skill/agent quality gates (10-portability, full)" \
        "success 6 Skill/agent quality gates (20-golem, full)" \
        "skipped 0 Pre-push pass reused (prepush)" "failure 1 Merge gate" "$@"; do
        command printf '%s\n' "$row"
    done | "$JQ" -Rn '{jobs: [inputs | capture("^(?<c>[^ ]+) (?<n>[0-9]+) (?<name>.*)$")
        | {name, conclusion: (if .c == "null" then null else .c end), steps: [range(.n | tonumber) | {}]}]}' \
        >"$SB/state/jobs.100.a$att"
}

# narrowed_jobs <attempt> [row...] — the same, with NARROWED legs.
narrowed_jobs() {
    jobs "$@"
    command sed 's/, full)/, narrowed)/' "$SB/state/jobs.100.a$1" >"$SB/renamed"
    command mv "$SB/renamed" "$SB/state/jobs.100.a$1"
}

# failed_full <view line...> — run 100 is a FULL run; its views, in order.
failed_full() {
    local l
    reset "[$NARROWED_RED]"
    legs 100 full
    for l in "$@"; do command printf '%s\n' "$l" >>"$SB/state/view.100"; done
}

# run_declared [flag...] — run with --base on a commit whose config is $CONFIG.
CONFIG="$DECLARED"
run_declared() {
    local SHA
    commit_config "$CONFIG"
    RC=0
    OUT="$(cd "$SB/repo" && command env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV CFR_SB="$SB/state" CFR_JQ="$JQ" \
        PATH="$STUB_BIN:$PATH" "$CFR" 7 --head "$SHA_A" --base "$SHA" --interval 0 "$@" 2>&1)" || RC=$?
}
# waits — how many 5 s naps the run took. Only the retry window naps here.
waits() { gh_log | command grep -c '^sleep 5$' || true; }

A1_RED="$(view_json completed failure 1)"
A2_QUEUED="$(view_json queued "" 2)"

assert_immediate_fail() { # <what>
    assert_exit 1 "$RC" "$1: exit 1"
    assert_contains "$OUT" "result=fail" "$1: result=fail"
    assert_equals "0" "$(waits)" "$1: with no wait"
    assert_not_contains "$OUT" "automatic retry" "$1: and no talk of a retry"
}

test_retry_that_passes_is_a_pass() {
    need_jq || return 0
    # The retry registers only on the third read after the failure.
    failed_full "$A1_RED" "$A1_RED" "$A1_RED" "$A2_QUEUED" "$A2_QUEUED" "$(view_json completed success 2)"
    jobs 1 "$NO_RUNNER"
    run_declared
    assert_exit 0 "$RC" "the retry passed"
    assert_contains "$OUT" "result=pass" "pass"
    assert_contains "$OUT" "source=joined" "someone else's attempt, joined"
    assert_not_contains "$OUT" "result=fail" "no fail was reported on the way"
    assert_equals "2" "$(waits)" "it waited for the attempt to register"
    assert_not_contains "$(gh_log)" "run rerun" "and never re-ran it itself"
}

test_retry_that_fails_is_a_fail() {
    need_jq || return 0
    # Both attempts were lost, which is the bound: no second wait.
    failed_full "$A1_RED" "$A2_QUEUED" "$A2_QUEUED" "$(view_json completed failure 2)"
    jobs 1 "$NO_RUNNER"
    jobs 2 "$NO_RUNNER"
    run_declared
    assert_exit 1 "$RC" "the retry failed"
    assert_contains "$OUT" "result=fail" "fail"
    assert_equals "0" "$(waits)" "no window at the bound"
}

test_window_without_a_retry_is_a_fail() {
    need_jq || return 0
    failed_full "$A1_RED"
    jobs 1 "$NO_RUNNER"
    run_declared
    assert_exit 1 "$RC" "no retry came"
    assert_contains "$OUT" "result=fail" "fail, once the window has passed"
    assert_contains "$OUT" "gh run rerun 100 --failed" "naming the manual retry"
    assert_true "[ '$(waits)' -ge 2 ] && [ '$(waits)' -le 5 ]" "waited, within the default 300 s (60 s per clock read)"
    assert_not_contains "$OUT" "--failed --repo" "with no repo when none was given"
    # The hint names the repo this run was given, or pasting it could miss the run.
    failed_full "$A1_RED"
    jobs 1 "$NO_RUNNER"
    run_declared --repo acme/widgets
    assert_contains "$OUT" "gh run rerun 100 --failed --repo acme/widgets" "and the repo it was given"
    # A longer window waits longer: the flag's value is the one used.
    failed_full "$A1_RED"
    jobs 1 "$NO_RUNNER"
    run_declared --retry-wait 900
    assert_exit 1 "$RC" "no retry came in the longer window either"
    assert_true "[ '$(waits)' -ge 10 ] && [ '$(waits)' -le 15 ]" "--retry-wait 900 waited past the default window"
}

# --timeout-min bounds the window as well, and is never a fail.
test_timeout_inside_the_window_is_exit_9() {
    need_jq || return 0
    failed_full "$A1_RED"
    jobs 1 "$NO_RUNNER"
    run_declared --timeout-min 4 --retry-wait 900
    assert_exit 9 "$RC" "the deadline came before the window closed"
    assert_contains "$OUT" "result=timeout" "result=timeout"
    assert_not_contains "$OUT" "result=fail" "not a fail"
    assert_true "[ '$(waits)' -le 4 ]" "and it stopped at the deadline"
    # One slow poll passes both limits, 90 s after the last: the first one decides.
    # A 120 s window ends on the 300 s deadline, a 150 s window 30 s after it.
    local row
    for row in "120 1 result=fail" "150 9 result=timeout"; do
        # shellcheck disable=SC2086  # three words
        set -- $row
        failed_full "$A1_RED"
        jobs 1 "$NO_RUNNER"
        command printf '90\n' >"$SB/state/clock-step"
        run_declared --timeout-min 5 --retry-wait "$1"
        assert_exit "$2" "$RC" "a $1 s window, with both limits passed in one poll"
        assert_contains "$OUT" "$3" "a $1 s window: $3"
    done
    # The retry registered, and is still queued at the deadline.
    failed_full "$A1_RED" "$A1_RED" "$A2_QUEUED"
    jobs 1 "$NO_RUNNER"
    run_declared --timeout-min 4
    assert_exit 9 "$RC" "the retry is still queued at the deadline"
    assert_contains "$OUT" "source=joined" "after joining it"
}

# The job that may also be red is the one merge_gate_check names, not a fixed name.
test_gate_name_comes_from_the_config() {
    need_jq || return 0
    CONFIG="${DECLARED/Merge gate/CI gate}"
    failed_full "$A1_RED" "$A2_QUEUED" "$(view_json completed success 2)"
    jobs 1 "$NO_RUNNER"
    "$JQ" '.jobs |= map(if .name == "Merge gate" then .name = "CI gate" else . end)' \
        "$SB/state/jobs.100.a1" >"$SB/renamed"
    command mv "$SB/renamed" "$SB/state/jobs.100.a1"
    run_declared
    assert_exit 0 "$RC" "a red 'CI gate' is the declared gate"
    failed_full "$A1_RED"
    jobs 1 "$NO_RUNNER"
    run_declared
    CONFIG="$DECLARED"
    assert_immediate_fail "a red 'Merge gate' that is not the declared gate"
}

# The run fails while this script is already waiting on it: section 6, not 5.
test_failure_seen_while_waiting_gets_the_window() {
    need_jq || return 0
    # A narrowed attempt 1 is re-run, and attempt 2 dies without a runner. Only one
    # attempt was lost, so a bound of 2 still allows its retry (#1851).
    narrowed_then "$(view_json queued "" 2)" "$(view_json completed failure 2)" "$(view_json completed failure 2)" \
        "$(view_json queued "" 3)" "$(view_json completed success 3)"
    jobs 2 "$NO_RUNNER"
    run_declared
    assert_exit 0 "$RC" "attempt 3 passed"
    assert_equals "1" "$(waits)" "after waiting for it"
    # Due here too, but it never comes.
    narrowed_then "$(view_json queued "" 2)" "$(view_json completed failure 2)"
    jobs 2 "$NO_RUNNER"
    run_declared
    assert_exit 1 "$RC" "no retry of attempt 2 came"
    assert_contains "$OUT" "result=fail" "fail, once the window has passed"
    assert_contains "$OUT" "source=rerun" "of the run this script re-ran"
    assert_contains "$OUT" "gh run rerun 100 --failed" "naming the manual retry"
    assert_true "[ '$(waits)' -ge 2 ]" "after waiting for it"
    # The narrowed attempt lost its runner as well: two lost, nothing to wait for.
    narrowed_then "$(view_json queued "" 2)" "$(view_json completed failure 2)"
    narrowed_jobs 1 "$NO_RUNNER"
    jobs 2 "$NO_RUNNER"
    run_declared
    assert_immediate_fail "two lost attempts with a bound of 2"
    # A bound of 3 allows that one.
    narrowed_then "$(view_json queued "" 2)" "$(view_json completed failure 2)" "$(view_json completed failure 2)" \
        "$(view_json queued "" 3)" "$(view_json completed success 3)"
    narrowed_jobs 1 "$NO_RUNNER"
    jobs 2 "$NO_RUNNER"
    CONFIG="${DECLARED/attempts: 2/attempts: 3}"
    run_declared
    CONFIG="$DECLARED"
    assert_exit 0 "$RC" "two lost attempts with a bound of 3: attempt 3 passed"
}

# A newer push makes the repo skip the retry (#1441): the head moved, CI did not fail.
test_head_that_moved_in_the_window_is_exit_4() {
    need_jq || return 0
    failed_full "$A1_RED"
    jobs 1 "$NO_RUNNER"
    command printf '%s\n' "$SHA_A" "$SHA_B" >"$SB/state/heads"
    run_declared
    assert_exit 4 "$RC" "the head moved while waiting"
    assert_contains "$OUT" "result=head-moved" "result=head-moved"
    assert_not_contains "$OUT" "result=fail" "not a fail"
    # A head that cannot be read has not moved.
    failed_full "$A1_RED"
    jobs 1 "$NO_RUNNER"
    command printf '%s\n' "$SHA_A" "no-sha" >"$SB/state/heads"
    run_declared
    assert_exit 3 "$RC" "an unreadable head at the end of the window is exit 3"
    assert_not_contains "$OUT" "result=" "never a verdict"
}

# The automatic retry re-runs only the failed jobs, so on a narrowed attempt 1 it
# starts a second NARROWED attempt. When it beats this script's own re-run, that
# attempt's red gate is not a failed full run.
test_narrowed_attempt_that_won_the_race_is_re_run() {
    need_jq || return 0
    # It finishes just before the cancel (#1860), whose own check reads that first.
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json in_progress "" 2)" "$(view_json completed failure 2)" \
        "$(view_json completed failure 2)" "$(view_json queued "" 3)" "$(view_json completed success 3)"
    : >"$SB/state/raced.100"
    run_declared
    assert_exit 0 "$RC" "the full attempt 3 passed"
    assert_contains "$OUT" "joining it" "after joining the automatic attempt 2"
    assert_not_contains "$OUT" "result=fail" "whose narrowed red was not reported"
    assert_equals "2" "$(gh_log | command grep -c '^run rerun 100')" "one refused re-run, one of the narrowed attempt"
    assert_not_contains "$(gh_log)" "run cancel" "and a finished attempt is not cancelled"
    # This script's own re-run gets no further one, whatever mode its legs show.
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json completed failure 2)" \
        "$(view_json queued "" 3)" "$(view_json completed failure 3)"
    : >"$SB/state/raced.100"
    run_declared
    assert_exit 1 "$RC" "attempt 3, which this script started, failed"
    assert_equals "2" "$(gh_log | command grep -c '^run rerun 100')" "and was not re-run"
    # A joined attempt that WAS full is a real failure: no second full run.
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json completed failure 2)"
    : >"$SB/state/raced.100"
    legs 100 full
    command mv "$SB/state/jobs.100" "$SB/state/raced-jobs.100"
    run_declared
    assert_exit 1 "$RC" "a full attempt someone else started, failed"
    assert_contains "$OUT" "result=fail" "is a fail"
    assert_equals "1" "$(gh_log | command grep -c '^run rerun 100')" "and is not re-run"
    # So is one whose mode is unknown: only a known narrowed attempt is re-run.
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json completed failure 2)"
    : >"$SB/state/raced.100"
    legs 100
    command mv "$SB/state/jobs.100" "$SB/state/raced-jobs.100"
    legs 100 narrowed
    run_declared
    assert_exit 1 "$RC" "a joined attempt of unknown mode, failed"
    assert_contains "$OUT" "result=fail" "is a fail"
    assert_equals "1" "$(gh_log | command grep -c '^run rerun 100')" "and is not re-run either"
}

# The base can move during the window, as in every other wait (#1642).
test_conflict_inside_the_window_is_exit_5() {
    need_jq || return 0
    local flags reads n
    for flags in "--retry-wait 300" "--retry-wait 900 --timeout-min 8"; do
        # A clean run counts the mergeability reads. The conflict then first shows
        # on the second read, and on the very last one, which must be confirmed.
        failed_full "$A1_RED"
        jobs 1 "$NO_RUNNER"
        # shellcheck disable=SC2086  # two words per flag
        run_declared $flags
        reads="$(gh_log | command grep -c mergeable)"
        assert_true "[ '$reads' -ge 3 ]" "$flags: the window reads mergeability ($reads reads)"
        for n in 2 "$reads"; do
            failed_full "$A1_RED"
            jobs 1 "$NO_RUNNER"
            while [ "$n" -gt 1 ]; do
                command printf 'MERGEABLE CLEAN\n' >>"$SB/state/merge"
                n=$((n - 1))
            done
            command printf 'CONFLICTING DIRTY\n' >>"$SB/state/merge"
            # shellcheck disable=SC2086
            run_declared $flags
            assert_exit 5 "$RC" "$flags: a conflict after $(command grep -c CLEAN "$SB/state/merge") clean reads"
            assert_contains "$OUT" "result=conflict" "$flags: result=conflict"
            assert_not_contains "$OUT" "result=fail" "$flags: not a fail"
        done
    done
}

test_real_failures_are_immediate() {
    need_jq || return 0
    local row
    for row in "failure 0 $PROBE" "cancelled 3 $PROBE" "success 4 $PROBE" "cancelled 0 Other probe"; do
        failed_full "$A1_RED"
        jobs 1 "$row"
        run_declared
        assert_immediate_fail "'$row'"
    done
    for row in "failure 7 Skill/agent quality gates (30-scanners, full)" "null 0 Coverage" "cancelled 0 Coverage"; do
        failed_full "$A1_RED"
        jobs 1 "$NO_RUNNER" "$row"
        run_declared
        assert_immediate_fail "another red job, '$row'"
    done
    # Only the merge gate is red and the declared job is not in the run at all.
    failed_full "$A1_RED"
    jobs 1
    run_declared
    assert_immediate_fail "the declared job is absent"
    # The retry workflow fires on a `failure` only, not on a cancelled run.
    failed_full "$(view_json completed cancelled 1)"
    jobs 1 "$NO_RUNNER"
    run_declared
    assert_immediate_fail "a cancelled run"
}

test_undeclared_retry_is_immediate() {
    need_jq || return 0
    failed_full "$A1_RED"
    jobs 1 "$NO_RUNNER"
    CONFIG="merge_gate_check: Merge gate"
    run_declared
    CONFIG="$DECLARED"
    assert_immediate_fail "a repo that declares no retry"
    failed_full "$A1_RED"
    jobs 1 "$NO_RUNNER"
    run_cfr
    assert_immediate_fail "--workflow, which reads no config"
}

test_unreadable_jobs_are_exit_3() {
    need_jq || return 0
    failed_full "$A1_RED"
    command printf 'not json\n' >"$SB/state/jobs.100.a1"
    run_declared
    assert_exit 3 "$RC" "an unreadable job list is exit 3"
    assert_not_contains "$OUT" "result=" "never a verdict"
    # An earlier attempt's, read only to count the lost ones.
    failed_full "$(view_json completed failure 2)"
    command printf 'not json\n' >"$SB/state/jobs.100.a1"
    jobs 2 "$NO_RUNNER"
    run_declared
    assert_exit 3 "$RC" "so is an earlier attempt's"
    assert_not_contains "$OUT" "result=" "never a verdict there either"
}

# A read inside the window that fails says nothing about the retry: not a fail.
test_unreadable_run_in_the_window_is_exit_3() {
    need_jq || return 0
    local row
    for row in "not json" "${A1_RED/\"attempt\":1/\"attempt\":null}"; do
        failed_full "$A1_RED" "$row"
        jobs 1 "$NO_RUNNER"
        run_declared
        assert_exit 3 "$RC" "exit 3 on '$row'"
        assert_contains "$OUT" "automatic retry" "read inside the window: '$row'"
        assert_not_contains "$OUT" "result=" "never a verdict: '$row'"
    done
    # The wait loop reads the attempt too, before it asks whether a retry is due.
    narrowed_then "$(view_json queued "" 2)" "$(view_json completed failure null)"
    run_declared
    assert_exit 3 "$RC" "a failure with no attempt number, seen while waiting"
    assert_not_contains "$OUT" "result=" "never a verdict there either"
}

test_half_a_declaration_is_refused() {
    need_jq || return 0
    local row
    for row in "auto_retry_job: P" "auto_retry_max_attempts: 2" \
        "auto_retry_job: P|auto_retry_max_attempts: 2" \
        "auto_retry_job: P|auto_retry_max_attempts: two|merge_gate_check: G" \
        "auto_retry_job: P|auto_retry_max_attempts:|merge_gate_check: G" \
        "auto_retry_job:|auto_retry_max_attempts: 2|merge_gate_check: G" \
        " auto_retry_job: P|auto_retry_max_attempts: 2|merge_gate_check: G"; do
        failed_full "$A1_RED"
        CONFIG="${row//|/$'\n'}"
        run_declared
        assert_exit 2 "$RC" "refused: '$row'"
        assert_contains "$OUT" ".claude/ci-tiering.yml" "naming the file: '$row'"
        assert_equals "" "$(gh_log)" "before any gh call: '$row'"
    done
    CONFIG="$DECLARED"
    failed_full "$A1_RED"
    run_declared --retry-wait x
    assert_exit 2 "$RC" "a bad --retry-wait"
}

# The three keys may come from librarian.toml, or from both files (#1388).
test_retry_declared_in_librarian_toml() {
    need_jq || return 0
    local split CLAUDE_CONFIG_DIR="$SB/no-config"
    export CLAUDE_CONFIG_DIR
    for split in no yes; do
        failed_full "$A1_RED" "$A2_QUEUED" "$A2_QUEUED" "$(view_json completed success 2)"
        jobs 1 "$NO_RUNNER"
        command printf 'schema_version = 1\n[ci_tiering]\nauto_retry_job = "%s"\n' "$PROBE" >"$SB/repo/librarian.toml"
        if [ "$split" = yes ]; then
            CONFIG=$'auto_retry_job: another job\nauto_retry_max_attempts: 2\nmerge_gate_check: Merge gate'
        else
            CONFIG=-
            command printf 'auto_retry_max_attempts = 2\nmerge_gate_check = "Merge gate"\n' >>"$SB/repo/librarian.toml"
        fi
        run_declared
        assert_exit 0 "$RC" "the retry was waited for, split=$split"
        assert_contains "$OUT" "source=joined" "and joined, split=$split"
    done
    command rm "$SB/repo/librarian.toml"
    CONFIG="$DECLARED"
}

run_test test_retry_that_passes_is_a_pass "retry: a no-runner failure waits for the automatic retry, which passes"
run_test test_retry_that_fails_is_a_fail "retry: a retry that fails is a fail, with no second window at the bound"
run_test test_window_without_a_retry_is_a_fail "retry: no new attempt within --retry-wait is a fail"
run_test test_timeout_inside_the_window_is_exit_9 "retry: --timeout-min reached inside the window is exit 9, not a fail"
run_test test_gate_name_comes_from_the_config "retry: the gate that may be red is the one merge_gate_check names"
run_test test_failure_seen_while_waiting_gets_the_window "retry: a failure seen while waiting gets the window, up to the bound"
run_test test_head_that_moved_in_the_window_is_exit_4 "retry: a head that moved inside the window is exit 4, not a fail"
run_test test_narrowed_attempt_that_won_the_race_is_re_run "retry: a narrowed attempt that beat this script's re-run is re-run, not a fail"
run_test test_conflict_inside_the_window_is_exit_5 "retry: a base conflict that appears inside the window is exit 5"
run_test test_real_failures_are_immediate "retry: a real failure is reported at once"
run_test test_undeclared_retry_is_immediate "retry: without a declared retry nothing waits"
run_test test_unreadable_jobs_are_exit_3 "retry: an unreadable job list is exit 3"
run_test test_unreadable_run_in_the_window_is_exit_3 "retry: an unreadable run inside the window is exit 3"
run_test test_retry_declared_in_librarian_toml "retry: declared in librarian.toml, or split over both files (#1388)"
run_test test_half_a_declaration_is_refused "retry: an incomplete or malformed declaration is refused"

generate_report
