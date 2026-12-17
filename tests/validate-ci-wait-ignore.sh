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
#   - under the PAT fallback, how --ignore-check meets #1347's fail-closed
#     required checks (see the section header below).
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
# ci-wait.sh reads <git toplevel of cwd>/.claude/ci-wait.yml (#1342); run from a
# non-git dir so the repo's own declaration cannot leak into these cases. The
# GIT_* unset matters for the same reason: a hook-exported GIT_DIR/GIT_WORK_TREE
# would point that lookup back at this repo whatever the cwd (same list as
# tests/lib/ci-wait-sandbox.sh's CIW_GIT_SCRUB).
cd "$SB"
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR GIT_PREFIX \
    GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
STUB_BIN="$SB/bin"
command mkdir -p "$STUB_BIN"
JQ="$(command -v jq || true)"
SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

# gh stub, state in $CWI_SB:
#   checks      JSON check array for `pr checks`, or PAT403 (fine-grained PAT)
#   runs.json   JSON run array for `run list`, or ERR
#   jobs.<id>   JSON {"jobs":[...]} for `run view <id>`, or ERR
#   hint        present: every call also writes a `hint:` block to stderr
# The PR head is always $SHA. Every call is logged.
command cat >"$STUB_BIN/gh" <<'STUB'
#!/usr/bin/env bash
sb="${CWI_SB:?}"
jq="${CWI_JQ:?}"
echo "$1 $2 $3" >>"$sb/gh.log"
# hint: gh >= 2.106's stderr `hint:` block on every call (#1418).
[ -f "$sb/hint" ] && printf '%s\n' "hint: use 'gh event listen' instead of polling:" \
    "    gh event listen --resource https://github.com/o/r/pull/7 --event x" >&2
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
    "run list")
        [ "$(cat "$sb/runs.json")" = ERR ] && { echo "HTTP 503: Service Unavailable" >&2; exit 1; }
        "$jq" -r "$expr" "$sb/runs.json" || exit 4
        ;;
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
        -uLIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED \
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

# --- Ignore x require under the PAT fallback (#1347) --------------------------------
# #1347 made a declared required check fail closed (exit 3) when the Actions
# fallback engages, since that fallback cannot see job names. These pin how
# that meets --ignore-check, the flag a tiered repo's review wait passes:
#   - --ignore-check alone (what merge-step.md runs) declares nothing, so the
#     fallback and its job-level excusal run exactly as before;
#   - one name both ignored and required is #1329's usage error (exit 2), decided
#     at parse time, so it precedes the fail-closed exit and no gh call is made;
#   - a DIFFERENT required name still fails closed: ignoring one check does not
#     make another visible, and no run or job is read;
#   - with --allow-unverified-required the excusal decides, marked unverified.

# kv <key> — the value of OUT's `key=value` line, matched as a WHOLE line.
# OUT merges stderr, and the opt-in's stderr note itself says
# "required_verified=0", so a substring assertion passed even with the stdout key
# mutated to 1 (caught by mutation testing).
kv() {
    local line
    while IFS= read -r line; do
        case "$line" in "$1="*) command printf '%s' "${line#"$1"=}" && return 0 ;; esac
    done <<KV
$OUT
KV
    return 1
}

# excused_fixture — one failed run whose only failing job is the Merge gate.
excused_fixture() {
    reset PAT403 "[$(run 5 CI completed failure)]"
    command printf '{"jobs":[%s,%s]}\n' "$(job 'Skill/agent quality gates (30-scanners)' success)" "$(job 'Merge gate' failure)" >"$SB/state/jobs.5"
}

# run_cw_required <required-env> <args>... — run_cw with LIBRARIAN_CI_WAIT_REQUIRED_CHECKS set.
run_cw_required() {
    local req="$1"
    shift
    RC=0
    OUT="$(command env -uBASH_ENV -uLIBRARIAN_CI_WAIT_IGNORED_CHECKS -uLIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED \
        LIBRARIAN_CI_WAIT_REQUIRED_CHECKS="$req" \
        CWI_SB="$SB/state" CWI_JQ="$JQ" CWI_SHA="$SHA" PATH="$STUB_BIN:$PATH" \
        "$CW" 7 --level 4 --interval 0 --expect-head "$SHA" "$@" 2>&1)" || RC=$?
}

test_pat_merge_step_ignore_alone_is_unaffected() {
    need_jq || return 0
    excused_fixture
    run_cw --ignore-check "Merge gate"
    assert_exit 0 "$RC" "merge-step's --ignore-check alone still passes on an excused run under a PAT"
    assert_equals "-" "$(kv required_verified)" "nothing declared, so nothing is unverified"
    assert_contains "$(command cat "$SB/state/gh.log")" "run view" "the excusal really ran"
}

# The excusal reads `run list` ids and `run view` words; a gh stderr hint on
# every call must not turn either into "unreadable" (#1418).
test_pat_excusal_survives_gh_hint() {
    need_jq || return 0
    excused_fixture
    : >"$SB/state/hint"
    run_cw --ignore-check "Merge gate"
    assert_exit 0 "$RC" "a hinted excusal still excuses the run"
    assert_contains "$(command cat "$SB/state/gh.log")" "run view" "the excusal really ran"
    # A hinted `run view` failure still fails loud and names gh's diagnostic.
    excused_fixture
    : >"$SB/state/hint"
    command printf 'ERR\n' >"$SB/state/jobs.5"
    run_cw --ignore-check "Merge gate"
    assert_exit 3 "$RC" "a hinted run view failure -> exit 3"
    assert_contains "$OUT" "HTTP 502" "gh's run-view diagnostic is quoted past the hint"
    assert_contains "$OUT" "gh stderr: hint:" "hint mode is live: the hint really reached ci-wait"
    # ...and a hinted `run list` failure (the excusal's first read) likewise.
    reset PAT403 ERR
    : >"$SB/state/hint"
    run_cw --ignore-check "Merge gate"
    assert_exit 3 "$RC" "a hinted excusal run list failure -> exit 3"
    assert_contains "$OUT" "(ignored-check excusal)" "the excusal read is named"
    assert_contains "$OUT" "HTTP 503" "gh's run-list diagnostic is quoted past the hint"
}

test_pat_same_name_required_and_ignored_is_usage() {
    need_jq || return 0
    excused_fixture
    run_cw --ignore-check "Merge gate" --require-check "Merge gate"
    assert_exit 2 "$RC" "flag: same name required + ignored under a PAT is the usage error, not exit 3"
    assert_contains "$OUT" "both required and ignored" "the usage message, not the #1347 refusal"
    assert_equals "" "$(command cat "$SB/state/gh.log")" "decided before any gh call"
    excused_fixture
    run_cw_required "Merge gate" --ignore-check "Merge gate"
    assert_exit 2 "$RC" "env: an exported required Merge gate + merge-step's --ignore-check is the same usage error"
    assert_equals "" "$(command cat "$SB/state/gh.log")" "env spelling: decided before any gh call"
}

# assert_refused_here <label> — the exit 3 is #1347's refusal at the switch, not
# another exit-3 path (a poll_checks failure also exits 3 with no run read):
# the refusal's own text, no verdict on stdout, the switch reached (one
# `pr checks`), and no run or job read.
assert_refused_here() {
    assert_exit 3 "$RC" "$1: a different required check fails closed under a PAT despite --ignore-check"
    assert_contains "$OUT" "cannot be verified — refusing" "$1: it is the #1347 refusal"
    assert_contains "$OUT" "allow-unverified-required" "$1: the refusal names the opt-in"
    assert_not_contains "$OUT" "result=" "$1: no verdict reaches stdout"
    assert_equals "1" "$(command grep -c '^pr checks' "$SB/state/gh.log")" "$1: the switch was reached (one checks read)"
    assert_not_contains "$(command cat "$SB/state/gh.log")" "run " "$1: refused before any run or job read"
}

test_pat_disjoint_required_still_fails_closed() {
    need_jq || return 0
    excused_fixture
    run_cw --ignore-check "Merge gate" --require-check "Deploy"
    assert_refused_here "flag"
    excused_fixture
    run_cw_required "Deploy" --ignore-check "Merge gate"
    assert_refused_here "env"
}

test_pat_disjoint_required_with_opt_in_uses_excusal() {
    need_jq || return 0
    excused_fixture
    run_cw --ignore-check "Merge gate" --require-check "Deploy" --allow-unverified-required
    assert_exit 0 "$RC" "opt-in: the excusal decides the fallback wait"
    assert_equals "0" "$(kv required_verified)" "and the unchecked gate is on stdout"
    assert_contains "$(command cat "$SB/state/gh.log")" "run view" "the excusal really ran"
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
run_test test_pat_merge_step_ignore_alone_is_unaffected "PAT: merge-step's --ignore-check alone is unaffected by #1347"
run_test test_pat_excusal_survives_gh_hint "PAT: a gh stderr hint on every call leaves the excusal intact (#1418)"
run_test test_pat_same_name_required_and_ignored_is_usage "PAT: same name required + ignored -> exit 2 before any gh call"
run_test test_pat_disjoint_required_still_fails_closed "PAT: a different required check still fails closed (#1347)"
run_test test_pat_disjoint_required_with_opt_in_uses_excusal "PAT: opt-in -> excusal decides, required_verified=0"
run_test test_usage_errors "usage: conflicting, empty or quoted names exit 2"

generate_report
