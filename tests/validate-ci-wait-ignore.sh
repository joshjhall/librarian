#!/usr/bin/env bash
# ci-wait.sh --ignore-check — tiered CI's review-cycle wait (#1329).
#
# In a repo that narrows PR runs, the aggregate Merge gate is RED on every
# narrowed run by design. A review cycle must judge the rest of CI without
# reading that red as a failure, and without the excuse widening into a
# mute. The cases pin both halves:
#
#   - checks mode: an ignored check's failure does not fail the wait, but every
#     OTHER failure still does, and names match exactly ("Merge" cannot excuse
#     "Merge gate");
#   - Actions fallback (fine-grained PAT, no job names in the checks API): a
#     failed run is excused only when it has a failing job and EVERY failing
#     job is ignored. A startup failure (no failing job) is never excused, and a
#     job read that fails excuses nothing (exit 3);
#   - a name both required and ignored, or an empty/quoted name, is a usage error.
#
# A separate suite from validate-ci-wait.sh, which is over its size budget. Its
# own gh stub applies the SCRIPT'S jq with a real jq, as that suite does.
#
# Pure bash + jq; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CW="$REPO_ROOT/plugins/workflow/scripts/ci-wait.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "ci-wait.sh --ignore-check (#1329)"

SB="$(command mktemp -d "${TMPDIR:-/tmp}/ci-wait-ignore-test.XXXXXX")"
trap 'command rm -rf "$SB"' EXIT
STUB_BIN="$SB/bin"
command mkdir -p "$STUB_BIN"
JQ="$(command -v jq || true)"
SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

# gh stub, state in $CWI_SB:
#   checks      JSON check array for `pr checks`, or PAT403 (fine-grained PAT)
#   runs.json   JSON run array for `run list`
#   jobs.<id>   JSON {"jobs":[...]} for `run view <id>`, or ERR
# The PR head is always $SHA. Every call is logged.
command cat >"$STUB_BIN/gh" <<'STUB'
#!/usr/bin/env bash
sb="${CWI_SB:?}"
jq="${CWI_JQ:?}"
echo "$1 $2 $3" >>"$sb/gh.log"
expr="."
p=""
for a in "$@"; do
    [ "$p" = "--jq" ] && expr="$a"
    p="$a"
done
case "$1 $2" in
    "pr view") echo "${CWI_SHA:?}" ;;
    "pr checks")
        line="$(cat "$sb/checks")"
        [ "$line" = PAT403 ] && { echo "GraphQL: Resource not accessible by personal access token" >&2; exit 1; }
        out="$(printf '%s' "$line" | "$jq" -r "$expr")" || exit 4
        echo "$out"
        case "$out" in pending) exit 8 ;; fail) exit 1 ;; esac
        ;;
    "run list") "$jq" -r "$expr" "$sb/runs.json" || exit 4 ;;
    "run view")
        f="$sb/jobs.$3"
        [ "$(cat "$f")" = ERR ] && { echo "HTTP 502" >&2; exit 1; }
        "$jq" -r "$expr" "$f" || exit 4
        ;;
    *) echo "stub: unexpected gh $*" >&2; exit 1 ;;
esac
STUB
# date: a clock advancing 300 s per call, so a wait that stays pending reaches
# ci-wait-timeout.sh's ceiling in a few polls (exit 9) instead of waiting it out
# in real time. sleep: the poll interval (0) returns at once; bounded-run's
# watcher keeps the real sleep.
command cat >"$STUB_BIN/date" <<'STUB'
#!/usr/bin/env bash
sb="${CWI_SB:?}"
t="$(cat "$sb/clock" 2>/dev/null || echo 1000000)"
echo "$t"
echo $((t + 300)) >"$sb/clock"
STUB
REAL_SLEEP="$(command -v sleep)"
command cat >"$STUB_BIN/sleep" <<STUB
#!/usr/bin/env bash
[ "\$1" = "0" ] && exit 0
exec "$REAL_SLEEP" "\$@"
STUB
command chmod +x "$STUB_BIN/gh" "$STUB_BIN/date" "$STUB_BIN/sleep"

# reset <checks> <runs json> — fresh state.
reset() {
    command rm -rf "$SB/state"
    command mkdir -p "$SB/state"
    command printf '%s\n' "$1" >"$SB/state/checks"
    command printf '%s\n' "$2" >"$SB/state/runs.json"
    : >"$SB/state/gh.log"
}

OUT=""
RC=0
# run_cw <args> — one wait at L4 under the stubs. A pending result ends at the
# ceiling (exit 9) after a few stub-clock polls.
run_cw() {
    RC=0
    OUT="$(command env -uBASH_ENV -uLIBRARIAN_CI_WAIT_IGNORED_CHECKS -uLIBRARIAN_CI_WAIT_REQUIRED_CHECKS \
        CWI_SB="$SB/state" CWI_JQ="$JQ" CWI_SHA="$SHA" PATH="$STUB_BIN:$PATH" \
        "$CW" 7 --level 4 --interval 0 --expect-head "$SHA" "$@" 2>&1)" || RC=$?
}

need_jq() {
    [ -n "$JQ" ] && return 0
    skip_test "jq not installed — the gh stub applies ci-wait.sh's --jq with it"
    return 1
}

chk() { command printf '{"name":"%s","bucket":"%s"}' "$1" "$2"; }
run() { # run <id> <workflow> <status> <conclusion>
    command printf '{"databaseId":%s,"workflowName":"%s","workflowDatabaseId":1%s,"createdAt":"2026-12-07T10:00:00Z","status":"%s","conclusion":"%s"}' \
        "$1" "$2" "$1" "$3" "$4"
}
job() { command printf '{"name":"%s","conclusion":"%s"}' "$1" "$2"; }

NARROWED="[$(chk 'Skill/agent quality gates (30-scanners)' pass),$(chk 'Merge gate' fail)]"
IDLE_RUNS="[$(run 1 CI completed failure)]"

# --- Checks mode -------------------------------------------------------------------

test_without_ignore_the_red_gate_fails() {
    need_jq || return 0
    reset "$NARROWED" "$IDLE_RUNS"
    run_cw
    assert_exit 1 "$RC" "control: with no --ignore-check the narrowed Merge gate fails the wait"
}

test_ignored_gate_does_not_fail_the_wait() {
    need_jq || return 0
    reset "$NARROWED" "$IDLE_RUNS"
    run_cw --ignore-check "Merge gate"
    assert_exit 0 "$RC" "the ignored Merge gate's red does not fail a review-cycle wait"
    assert_contains "$OUT" "result=pass" "result=pass"
}

test_env_spelling_ignores_too() {
    need_jq || return 0
    reset "$NARROWED" "$IDLE_RUNS"
    RC=0
    OUT="$(command env -uBASH_ENV CWI_SB="$SB/state" CWI_JQ="$JQ" CWI_SHA="$SHA" PATH="$STUB_BIN:$PATH" \
        LIBRARIAN_CI_WAIT_IGNORED_CHECKS="Merge gate" \
        "$CW" 7 --level 4 --interval 0 --expect-head "$SHA" 2>&1)" || RC=$?
    assert_exit 0 "$RC" "LIBRARIAN_CI_WAIT_IGNORED_CHECKS ignores the same way"
}

test_other_failures_still_fail() {
    need_jq || return 0
    reset "[$(chk 'Skill/agent quality gates (30-scanners)' fail),$(chk 'Merge gate' fail)]" "$IDLE_RUNS"
    run_cw --ignore-check "Merge gate"
    assert_exit 1 "$RC" "a red shard still fails the wait when the Merge gate is ignored"
}

test_names_match_exactly_not_as_substrings() {
    need_jq || return 0
    reset "$NARROWED" "$IDLE_RUNS"
    run_cw --ignore-check "Merge"
    assert_exit 1 "$RC" "'Merge' does not excuse 'Merge gate'"
    run_cw --ignore-check "Merge gate (extra)"
    assert_exit 1 "$RC" "a longer name does not excuse a shorter one"
}

test_ignored_check_alone_is_pending_not_pass() {
    need_jq || return 0
    # Only the ignored check is listed: with it removed the list is empty, which
    # is pending (CI not registered), never a pass. Bounded by the ceiling.
    reset "[$(chk 'Merge gate' fail)]" "$IDLE_RUNS"
    run_cw --ignore-check "Merge gate"
    assert_exit 9 "$RC" "an all-ignored check list stays pending to the ceiling (exit 9)"
    assert_contains "$OUT" "result=pending" "never a pass, never a fail"
}

# --- Actions fallback ----------------------------------------------------------------

test_actions_failed_run_excused_when_only_ignored_jobs_failed() {
    need_jq || return 0
    reset PAT403 "[$(run 5 CI completed failure)]"
    command printf '{"jobs":[%s,%s]}\n' "$(job 'Skill/agent quality gates (30-scanners)' success)" "$(job 'Merge gate' failure)" >"$SB/state/jobs.5"
    run_cw --ignore-check "Merge gate"
    assert_exit 0 "$RC" "Actions mode: a run failed only by the ignored Merge gate is excused"
    assert_contains "$OUT" "source=actions" "decided by the Actions fallback"
}

test_actions_control_without_ignore_fails() {
    need_jq || return 0
    reset PAT403 "[$(run 5 CI completed failure)]"
    command printf '{"jobs":[%s]}\n' "$(job 'Merge gate' failure)" >"$SB/state/jobs.5"
    run_cw
    assert_exit 1 "$RC" "control: Actions mode without --ignore-check fails on the same run"
    assert_not_contains "$(command cat "$SB/state/gh.log")" "run view" "and reads no jobs (no excusal path without an ignore)"
}

test_actions_other_failing_job_is_not_excused() {
    need_jq || return 0
    reset PAT403 "[$(run 5 CI completed failure)]"
    command printf '{"jobs":[%s,%s]}\n' "$(job 'Skill/agent quality gates (30-scanners)' failure)" "$(job 'Merge gate' failure)" >"$SB/state/jobs.5"
    run_cw --ignore-check "Merge gate"
    assert_exit 1 "$RC" "Actions mode: a second failing job keeps the run failed"
}

test_actions_failure_without_failing_job_is_not_excused() {
    need_jq || return 0
    reset PAT403 "[$(run 5 CI completed failure)]"
    command printf '{"jobs":[%s]}\n' "$(job 'Merge gate' success)" >"$SB/state/jobs.5"
    run_cw --ignore-check "Merge gate"
    assert_exit 1 "$RC" "Actions mode: a run that failed with NO failing job is never excused"
}

test_actions_only_the_excused_run_is_excused() {
    need_jq || return 0
    reset PAT403 "[$(run 5 CI completed failure),$(run 6 Other completed failure)]"
    command printf '{"jobs":[%s]}\n' "$(job 'Merge gate' failure)" >"$SB/state/jobs.5"
    command printf '{"jobs":[%s]}\n' "$(job 'Lint' failure)" >"$SB/state/jobs.6"
    run_cw --ignore-check "Merge gate"
    assert_exit 1 "$RC" "Actions mode: a second workflow's real failure still fails the wait"
}

test_actions_unreadable_jobs_fail_loud() {
    need_jq || return 0
    reset PAT403 "[$(run 5 CI completed failure)]"
    command printf 'ERR\n' >"$SB/state/jobs.5"
    run_cw --ignore-check "Merge gate"
    assert_exit 3 "$RC" "Actions mode: a job read that fails excuses nothing (exit 3)"
    assert_not_contains "$OUT" "result=pass" "never a pass"
}

# --- Usage ------------------------------------------------------------------------

test_usage_errors() {
    run_cw --ignore-check "Merge gate" --require-check "Merge gate"
    assert_exit 2 "$RC" "a check both required and ignored is a usage error"
    assert_contains "$OUT" "both required and ignored" "and says so"
    run_cw --ignore-check ""
    assert_exit 2 "$RC" "an empty ignored name is a failed substitution, not an opt-out"
    run_cw --ignore-check 'Merge "gate'
    assert_exit 2 "$RC" "a quote cannot break out of the jq literal"
}

run_test test_without_ignore_the_red_gate_fails "checks: control — the narrowed Merge gate fails an unignored wait"
run_test test_ignored_gate_does_not_fail_the_wait "checks: an ignored Merge gate does not fail the wait"
run_test test_env_spelling_ignores_too "checks: LIBRARIAN_CI_WAIT_IGNORED_CHECKS works the same"
run_test test_other_failures_still_fail "checks: every other failure still fails the wait"
run_test test_names_match_exactly_not_as_substrings "checks: names match exactly, never as substrings"
run_test test_ignored_check_alone_is_pending_not_pass "checks: an all-ignored list is pending, never pass"
run_test test_actions_failed_run_excused_when_only_ignored_jobs_failed "actions: a run failed only by ignored jobs is excused"
run_test test_actions_control_without_ignore_fails "actions: control — the same run fails without --ignore-check"
run_test test_actions_other_failing_job_is_not_excused "actions: another failing job keeps the run failed"
run_test test_actions_failure_without_failing_job_is_not_excused "actions: a failure with no failing job is never excused"
run_test test_actions_only_the_excused_run_is_excused "actions: only the excused run is excused"
run_test test_actions_unreadable_jobs_fail_loud "actions: an unreadable job list is exit 3"
run_test test_usage_errors "usage: conflicting, empty or quoted names exit 2"

generate_report
