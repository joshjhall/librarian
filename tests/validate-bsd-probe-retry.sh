#!/usr/bin/env bash
# bin/bsd-probe-retry.sh behavior (#1431).
#
# The script re-runs a CI run only when bsd-probe never got a macOS runner
# (cancelled, 0 steps), nothing else is red, the run's lost attempts are under the
# bound, and no newer commit superseded the run.
# Each guard has a case here where it alone must hold the line. The cases
# matter most where a retry would be WRONG: a real BSD failure, a cancellation
# after steps ran, another red job, a run past its bound. A retry there would hide a
# real result behind a fresh attempt, or loop forever on an outage.
#
# `gh` is a PATH stub. `api` returns a fixture payload filtered through the
# script's OWN --jq expression by real jq (so the filter is exercised, not
# copied), and `run rerun` is only recorded. Offline; jq is the one dependency.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
RETRY="$REPO_ROOT/bin/bsd-probe-retry.sh"
WORKFLOW="$REPO_ROOT/.github/workflows/bsd-probe-retry.yml"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "bsd-probe no-runner retry (#1431)"

if ! command -v jq >/dev/null 2>&1; then
    printf 'jq not installed; the gh stub filters through it\n' >&2
    exit 77
fi

STUB_DIR="$(mktemp -d)"
trap 'rm -rf "$STUB_DIR"' EXIT
GH_LOG="$STUB_DIR/gh.log"
# Every attempt's jobs, unless $FIXTURE.a<N> overrides attempt N.
FIXTURE="$STUB_DIR/jobs.json"
# The branch's CI runs, newest first: "<sha> <repo>" per line. Run 777 itself is
# for $OWN_SHA in o/r, on branch feature/x of workflow 42.
BRANCH_RUNS="$STUB_DIR/branch-runs"
OWN_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
NEW_SHA="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
printf '%s o/r\n' "$OWN_SHA" >"$BRANCH_RUNS"

cat >"$STUB_DIR/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_LOG"
# gh >= 2.106 hints on stderr even on success; no parse may read it (#1302).
printf 'hint: use this instead of polling:\n    gh event listen --resource x\n' >&2
case "$1" in
    api)
        [ "${GH_STUB_FAIL:-}" = "1" ] && { echo "gh: HTTP 502" >&2; exit 1; }
        expr=""
        path=""
        branch=""
        method=""
        while [ $# -gt 0 ]; do
            case "$1" in
                --jq) expr="$2"; shift ;;
                -X) method="$2"; shift ;;
                branch=*) branch="${1#branch=}" ;;
                repos/*) path="$1" ;;
            esac
            shift
        done
        case "$path" in
            */attempts/*/jobs*)
                att="${path#*/attempts/}"
                att="${att%%/*}"
                [ "${GH_STUB_FAIL_AT:-}" != "attempt$att" ] || { echo "gh: HTTP 502" >&2; exit 1; }
                [ ! -e "$FIXTURE.a$att" ] || FIXTURE="$FIXTURE.a$att"
                jq -r "$expr" <"$FIXTURE"
                ;;
            */actions/runs/777)
                [ "${GH_STUB_FAIL_AT:-}" != run ] || { echo "gh: HTTP 502" >&2; exit 1; }
                printf '{"workflow_id":42,"event":"%s","head_branch":"feature/x","head_sha":"%s","head_repository":{"full_name":"o/r"}}' \
                    "${GH_STUB_EVENT:-pull_request}" "$OWN_SHA" | jq -r "$expr"
                ;;
            */actions/workflows/42/runs)
                [ "${GH_STUB_FAIL_AT:-}" != list ] || { echo "gh: HTTP 502" >&2; exit 1; }
                # gh turns a call with fields into a POST unless it is told GET.
                [ "$method" = GET ] || { echo "stub: listing runs needs -X GET" >&2; exit 64; }
                [ "$branch" = feature/x ] || { echo "stub: wrong branch '$branch'" >&2; exit 64; }
                jq -Rn '{workflow_runs: [inputs | split(" ") | {head_sha: .[0], head_repository: {full_name: .[1]}}]}' \
                    <"$BRANCH_RUNS" | jq -r "$expr"
                ;;
            *) echo "unexpected gh api path: $path" >&2; exit 64 ;;
        esac
        ;;
    run) [ "${GH_STUB_RERUN_FAIL:-}" = "1" ] && { echo "gh: HTTP 403" >&2; exit 1; }; exit 0 ;;
    *) echo "unexpected gh call: $*" >&2; exit 64 ;;
esac
STUB
chmod +x "$STUB_DIR/gh"

# job <name> <conclusion|null> <steps> — one job object.
job() {
    local steps="" i=0 concl
    while [ "$i" -lt "$3" ]; do
        steps="${steps:+$steps,}{\"name\":\"s$i\"}"
        i=$((i + 1))
    done
    if [ "$2" = "null" ]; then concl=null; else concl="\"$2\""; fi
    printf '{"name":"%s","conclusion":%s,"steps":[%s]}' "$1" "$concl" "$steps"
}

# fixture <job-json>... — write the jobs payload, for every attempt.
fixture() {
    local IFS=,
    rm -f "$FIXTURE".a*
    printf '{"jobs":[%s]}\n' "$*" >"$FIXTURE"
}

# earlier <attempt> <conclusion> <steps> — how bsd-probe ended on an earlier attempt.
earlier() {
    printf '{"jobs":[%s]}\n' "$(job "BSD/macOS regex probe" "$2" "$3")" >"$FIXTURE.a$1"
}

# The green-elsewhere baseline: every job passed except the two under test.
green_others() {
    printf '%s,%s,%s' \
        "$(job "Validate manifests + action pins" success 4)" \
        "$(job "Skill/agent quality gates (10-portability)" success 6)" \
        "$(job "Coverage (python + mjs) → Codecov" success 5)"
}

# retry <run_id> <attempt> — run the script; print output then rc=<exit>.
retry() {
    local rc=0 out
    : >"$GH_LOG"
    out="$(env PATH="$STUB_DIR:$PATH" GH_LOG="$GH_LOG" FIXTURE="$FIXTURE" \
        BRANCH_RUNS="$BRANCH_RUNS" OWN_SHA="$OWN_SHA" GH_STUB_FAIL_AT="${GH_STUB_FAIL_AT:-}" \
        GH_STUB_EVENT="${GH_STUB_EVENT:-}" \
        GH_STUB_FAIL="${GH_STUB_FAIL:-}" GH_STUB_RERUN_FAIL="${GH_STUB_RERUN_FAIL:-}" bash "$RETRY" "$@" 2>&1)" || rc=$?
    printf '%s\nrc=%s\n' "$out" "$rc"
}

reran() { command grep -c '^run rerun' "$GH_LOG" || true; }

# --- cases ------------------------------------------------------------------

test_no_runner_cancellation_is_retried() {
    local out
    fixture "$(green_others)" "$(job "BSD/macOS regex probe" cancelled 0)" "$(job "Merge gate" failure 1)"
    out="$(retry 777 1)"
    assert_contains "$out" "rc=0" "exits 0"
    assert_equals "1" "$(reran)" "re-runs exactly once"
    assert_contains "$(cat "$GH_LOG")" "run rerun 777 --failed" "re-runs THIS run's failed jobs only"
    assert_contains "$(cat "$GH_LOG")" "runs/777/attempts/1/jobs" "reads the jobs of THIS attempt"
}

test_cancellation_after_steps_is_not_retried() {
    local out
    fixture "$(green_others)" "$(job "BSD/macOS regex probe" cancelled 3)" "$(job "Merge gate" failure 1)"
    out="$(retry 777 1)"
    assert_contains "$out" "rc=0" "exits 0"
    assert_equals "0" "$(reran)" "a cancellation after steps ran is not retried"
    assert_contains "$out" "after 3 step(s)" "and says why"
}

test_real_bsd_failure_is_never_retried() {
    local out
    fixture "$(green_others)" "$(job "BSD/macOS regex probe" failure 0)" "$(job "Merge gate" failure 1)"
    out="$(retry 777 1)"
    assert_equals "0" "$(reran)" "a bsd-probe FAILURE is never retried, even with 0 steps"
    assert_contains "$out" "concluded 'failure'" "and says why"
}

test_other_red_job_blocks_the_retry() {
    local out
    fixture "$(green_others)" "$(job "Skill/agent quality gates (20-golem)" failure 7)" \
        "$(job "BSD/macOS regex probe" cancelled 0)" "$(job "Merge gate" failure 1)"
    out="$(retry 777 1)"
    assert_equals "0" "$(reran)" "another red job means no retry"
    assert_contains "$out" "Skill/agent quality gates (20-golem) (failure)" "naming the other red job"

    # A missing conclusion (still running, or null from the API) is red too: the
    # sentinel must not collapse the tab-split and slip past as green.
    fixture "$(green_others)" "$(job "Skill/agent quality gates (20-golem)" null 0)" \
        "$(job "BSD/macOS regex probe" cancelled 0)" "$(job "Merge gate" failure 1)"
    out="$(retry 777 1)"
    assert_equals "0" "$(reran)" "a job with no conclusion blocks the retry"
    assert_contains "$out" "(none)" "and is reported with the none sentinel"
}

# A skipped job (a fork-only or tier-gated leg) is not red and must not block.
test_skipped_job_does_not_block_the_retry() {
    fixture "$(green_others)" "$(job "Skill/agent quality gates (20-golem)" skipped 0)" \
        "$(job "BSD/macOS regex probe" cancelled 0)" "$(job "Merge gate" failure 1)"
    retry 777 1 >/dev/null
    assert_equals "1" "$(reran)" "a skipped job elsewhere still lets the retry fire"
}

test_attempt_bound_stops_the_loop() {
    local out
    fixture "$(green_others)" "$(job "BSD/macOS regex probe" cancelled 0)" "$(job "Merge gate" failure 1)"
    # Every attempt was lost: attempts 1 and 2 are retried, attempt 3 is not.
    retry 777 2 >/dev/null
    assert_equals "1" "$(reran)" "a second lost attempt is retried"
    out="$(retry 777 3)"
    assert_contains "$out" "rc=0" "exits 0"
    assert_equals "0" "$(reran)" "a third is not: a persistent outage ends red"
    assert_contains "$out" "gh run rerun 777 --failed" "and names the manual retry"
    out="$(retry 777 9)"
    assert_equals "0" "$(reran)" "any later lost attempt is refused too"
    out="$(BSD_RETRY_MAX_ATTEMPTS=2 retry 777 2)"
    assert_equals "0" "$(reran)" "the bound is configurable"
}

# The full run before a merge is a re-run, so its number says nothing about how
# often the runner was missing (#1851).
test_bound_counts_lost_attempts_only() {
    local out row
    fixture "$(green_others)" "$(job "BSD/macOS regex probe" cancelled 0)" "$(job "Merge gate" failure 1)"
    for row in "success 7" "failure 4" "failure 0" "cancelled 3" "skipped 0"; do
        # shellcheck disable=SC2086  # two words
        earlier 1 $row
        # shellcheck disable=SC2086
        earlier 2 $row
        out="$(BSD_RETRY_MAX_ATTEMPTS=2 retry 777 3)"
        assert_equals "1" "$(reran)" "attempt 3, the first lost one, is retried after two '$row'"
    done
    # Lost attempts need not be the latest ones, nor adjacent.
    earlier 1 cancelled 0
    out="$(BSD_RETRY_MAX_ATTEMPTS=2 retry 777 3)"
    assert_equals "0" "$(reran)" "attempts 1 and 3 lost: at a bound of 2"
    assert_contains "$out" "2 attempt(s)" "and says how many were lost"
}

# A newer push replaced the commit: its retry would only take a macOS slot (#1441).
test_superseded_run_is_not_retried() {
    local out at
    fixture "$(green_others)" "$(job "BSD/macOS regex probe" cancelled 0)" "$(job "Merge gate" failure 1)"
    printf '%s o/r\n' "$NEW_SHA" "$OWN_SHA" >"$BRANCH_RUNS"
    out="$(retry 777 1)"
    assert_contains "$out" "rc=0" "exits 0"
    assert_equals "0" "$(reran)" "a superseded run is not retried"
    assert_contains "$out" "superseded" "and says why"
    assert_contains "$out" "$NEW_SHA" "naming the newer head"
    # On main each commit keeps its own result, so a later merge supersedes nothing.
    GH_STUB_EVENT=push retry 777 1 >/dev/null
    assert_equals "1" "$(reran)" "a push run is retried, whatever ran after it"
    # The check only saves cost, so an unreadable answer never blocks the retry.
    for at in run list; do
        GH_STUB_FAIL_AT="$at" retry 777 1 >/dev/null
        assert_equals "1" "$(reran)" "a failed read of the $at does not block the retry"
    done

    printf '%s o/r\n' "$OWN_SHA" "$NEW_SHA" >"$BRANCH_RUNS"
    retry 777 1 >/dev/null
    assert_equals "1" "$(reran)" "the current head is retried, whatever older runs there are"
    # A fork's branch of the same name is another branch.
    printf '%s\n' "$NEW_SHA fork/r" "$OWN_SHA o/r" >"$BRANCH_RUNS"
    retry 777 1 >/dev/null
    assert_equals "1" "$(reran)" "a newer run from a fork does not supersede it"
    printf '%s o/r\n' "$OWN_SHA" >"$BRANCH_RUNS"
}

test_missing_job_is_a_noop() {
    local out
    fixture "$(green_others)" "$(job "Merge gate" failure 1)"
    out="$(retry 777 1)"
    assert_contains "$out" "rc=0" "exits 0"
    assert_equals "0" "$(reran)" "no bsd-probe job (renamed?) means no retry"
}

test_gh_error_is_loud() {
    local out
    fixture "$(green_others)" "$(job "BSD/macOS regex probe" cancelled 0)"
    out="$(GH_STUB_FAIL=1 retry 777 1)"
    assert_contains "$out" "rc=1" "an unreadable API exits with gh's own status"
    assert_equals "0" "$(reran)" "and never re-runs blind"

    fixture "$(green_others)" "$(job "BSD/macOS regex probe" cancelled 0)" "$(job "Merge gate" failure 1)"
    out="$(GH_STUB_FAIL_AT=attempt1 retry 777 2)"
    assert_contains "$out" "rc=1" "an unreadable earlier attempt is loud too"
    assert_equals "0" "$(reran)" "since the count of lost attempts is then unknown"

    out="$(GH_STUB_RERUN_FAIL=1 retry 777 1)"
    assert_contains "$out" "rc=1" "a refused re-run (e.g. a missing actions: write) is loud, not a silent no-op"
}

test_bad_arguments_are_refused() {
    local out
    out="$(retry 777)"
    assert_contains "$out" "rc=2" "one argument is a usage error"
    out="$(retry 777 abc)"
    assert_contains "$out" "rc=2" "a non-integer attempt is refused"
    out="$(BSD_RETRY_MAX_ATTEMPTS=abc retry 777 1)"
    assert_contains "$out" "rc=2" "a non-integer bound is refused"
    out="$(BSD_RETRY_MAX_ATTEMPTS='' retry 777 1)"
    assert_contains "$out" "rc=0" "an EMPTY bound falls back to the default (the :- expansion), not an error"
    out="$(retry "" 1)"
    assert_contains "$out" "rc=2" "an empty run id is refused"
}

# The script's default job name must be bsd-probe's display name in ci.yml,
# or every real no-runner cancellation reads as "no such job" and is skipped.
test_default_job_name_matches_ci() {
    local actual
    actual="$(command grep -v '^[[:space:]]*#' "$REPO_ROOT/.github/workflows/ci.yml" |
        command awk '
            /^[[:space:]]{2}bsd-probe:[[:space:]]*$/ { inb = 1; next }
            inb && /^[[:space:]]{2}[a-zA-Z_-]+:[[:space:]]*$/ { exit }
            inb && /^[[:space:]]{4}name:/ { sub(/^[[:space:]]{4}name:[[:space:]]*/, ""); print; exit }')"
    assert_not_empty "$actual" "bsd-probe's name: is found (vacuity guard)"
    assert_file_defines "$RETRY" "BSD_JOB_NAME=\"\${BSD_JOB_NAME:-$actual}\"" \
        "the script's default job name equals bsd-probe's display name"
}

# ci-full-run.sh waits for this retry before it reports a failure, on the values in
# .claude/ci-tiering.yml (#1440). A value that drifts from the script's either
# reports the failure too early or waits for a retry that never comes.
test_ci_tiering_declares_the_same_retry() {
    local cfg="$REPO_ROOT/.claude/ci-tiering.yml" job max gate
    job="$(command sed -n 's/^auto_retry_job: //p' "$cfg")"
    max="$(command sed -n 's/^auto_retry_max_attempts: //p' "$cfg")"
    gate="$(command sed -n 's/^merge_gate_check: //p' "$cfg")"
    assert_not_empty "$job" "the job is declared"
    assert_not_empty "$max" "the bound is declared"
    assert_not_empty "$gate" "the gate is declared"
    assert_file_defines "$RETRY" "BSD_JOB_NAME=\"\${BSD_JOB_NAME:-$job}\"" "the same job"
    assert_file_defines "$RETRY" "max_attempts=\"\${BSD_RETRY_MAX_ATTEMPTS:-$max}\"" "the same attempt bound"
    assert_file_defines "$RETRY" "GATE_JOB_NAME=\"$gate\"" "the same merge gate"
    assert_not_contains "$(command grep -v '^[[:space:]]*#' "$WORKFLOW")" "BSD_" "the workflow overrides neither default"
}

# The workflow is what gives the script `actions: write`; pin its trust shape.
test_workflow_wiring() {
    local body
    body="$(command grep -v '^[[:space:]]*#' "$WORKFLOW")"
    assert_contains "$body" "workflows: [CI]" "triggered by the CI workflow"
    assert_contains "$body" "types: [completed]" "on completion"
    assert_contains "$body" "github.event.workflow_run.conclusion == 'failure'" "only for a failed run"
    assert_contains "$body" "head_repository.full_name == github.repository" "never for a fork's run"
    assert_contains "$body" "persist-credentials: false" "no persisted token in .git/config"
    assert_contains "$(printf '%s\n' "$body" | command awk '/^jobs:/ { inb = 1 } inb { print }')" \
        "actions: write" "the retry job grants itself actions: write (gh run rerun needs it)"
    assert_contains "$body" 'bin/bsd-probe-retry.sh "$RUN_ID" "$RUN_ATTEMPT"' "passes the run id and attempt"
    assert_contains "$body" 'RUN_ATTEMPT: ${{ github.event.workflow_run.run_attempt }}' "the attempt comes from the event"
    assert_not_contains "$(printf '%s\n' "$body" | command awk '/^jobs:/ { exit } { print }')" "actions: write" \
        "actions: write is job-scoped, not workflow-level"
}

run_test test_no_runner_cancellation_is_retried "a 0-step cancellation, only red job, is retried"
run_test test_cancellation_after_steps_is_not_retried "a cancellation after steps ran is not retried"
run_test test_real_bsd_failure_is_never_retried "a real bsd-probe failure is never retried"
run_test test_other_red_job_blocks_the_retry "another red job blocks the retry"
run_test test_skipped_job_does_not_block_the_retry "a skipped job does not block the retry"
run_test test_attempt_bound_stops_the_loop "the attempt bound stops the loop"
run_test test_bound_counts_lost_attempts_only "the bound counts lost attempts, not the attempt number (#1851)"
run_test test_superseded_run_is_not_retried "a superseded commit's run is not retried (#1441)"
run_test test_missing_job_is_a_noop "no bsd-probe job is a no-op"
run_test test_gh_error_is_loud "a gh error is loud and never re-runs"
run_test test_bad_arguments_are_refused "bad arguments are refused"
run_test test_default_job_name_matches_ci "the default job name matches ci.yml"
run_test test_ci_tiering_declares_the_same_retry "ci-tiering.yml declares the same job, bound and gate (#1440)"
run_test test_workflow_wiring "the retry workflow's trigger and trust shape"

generate_report
