#!/usr/bin/env bash
# bin/bsd-probe-retry.sh and ci-full-run.sh agree on when CI retries itself (#1814).
#
# bsd-probe-retry.sh re-runs a CI run whose only red is a bsd-probe that never got
# a runner. ci-full-run.sh's retry_pending predicts that re-run, to wait for it
# rather than report a fail. They are two copies of one predicate: if only one
# changes, ci-full-run.sh reports a fail before the retry registers, or waits for a
# retry that never comes. Each has its own suite; this one gives both the SAME jobs
# and asserts that "re-runs" matches "waits". Each case also states the right
# answer, so a defect both copies share does not pass as agreement.
#
# Both scripts run whole, on this repo's own .claude/ci-tiering.yml and the retry
# script's own defaults. Offline: gh is a stub that applies each script's own --jq.
#
# Pure bash + jq + git; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CFR="$REPO_ROOT/plugins/workflow/scripts/ci-full-run.sh"
RETRY="$REPO_ROOT/bin/bsd-probe-retry.sh"
CFG="$REPO_ROOT/.claude/ci-tiering.yml"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "CI auto-retry: the retry and the wait for it agree (#1814)"

if ! command -v jq >/dev/null 2>&1; then
    printf 'jq not installed; the gh stubs filter through it\n' >&2
    exit 77
fi

# shellcheck source=tests/lib/ci-full-run-sandbox.sh
source "$SCRIPT_DIR/lib/ci-full-run-sandbox.sh"

PROBE="$(command sed -n 's/^auto_retry_job: //p' "$CFG")"
BOUND="$(command sed -n 's/^auto_retry_max_attempts: //p' "$CFG")"
GATE="$(command sed -n 's/^merge_gate_check: //p' "$CFG")"
NO_RUNNER="cancelled 0 $PROBE"
RED_GATE="failure 1 $GATE"

command env "${GIT_SCRUB[@]/#/-u}" git init -q "$SB/repo"
commit_config "$(command cat "$CFG")"

# bsd-probe-retry.sh reads the REST API, not `gh run view`, so it gets its own gh.
REST_BIN="$SB/rest-bin"
command mkdir -p "$REST_BIN"
command cat >"$REST_BIN/gh" <<'STUB'
#!/usr/bin/env bash
sb="${CFR_SB:?}"
echo "$*" >>"$sb/rest.log"
case "$1 $2" in
    "api "*/runs/100/attempts/*/jobs*)
        att="${2#*/attempts/}"
        [ "$3" = --jq ] || { echo "stub: expected --jq, got: $*" >&2; exit 64; }
        "${CFR_JQ:?}" -r "$4" "$sb/rest.a${att%%/*}"
        ;;
    # Not superseded: that check is the retry script's own (validate-bsd-probe-retry.sh).
    "api "*/actions/runs/100) echo "42 pull_request feature/x aaaa o/r" ;;
    "api -X") echo "aaaa o/r" ;;
    "run rerun") ;;
    *) echo "stub: unexpected gh $*" >&2; exit 64 ;;
esac
STUB
command chmod +x "$REST_BIN/gh"

# payload <unset conclusion, as JSON> ["<conclusion|null> <steps> <name>"...]
# Two green legs and a skipped job, plus these, as a `{"jobs": [...]}` answer.
payload() {
    local unset_as="$1"
    shift
    command printf '%s\n' "success 6 Skill/agent quality gates (10-portability, full)" \
        "success 6 Skill/agent quality gates (20-golem, full)" \
        "skipped 0 Pre-push pass reused (prepush)" "$@" |
        "$JQ" -Rn --argjson unset "$unset_as" '{jobs: [inputs
            | capture("^(?<c>[^ ]+) (?<n>[0-9]+) (?<name>.*)$")
            | {name, conclusion: (if .c == "null" then $unset else .c end), steps: [range(.n | tonumber) | {}]}]}'
}

# retry_verdict <attempt> — what bsd-probe-retry.sh does: rerun, none, or error.
retry_verdict() {
    local rc=0 n
    : >"$SB/state/rest.log"
    command env -uBASH_ENV -uBSD_JOB_NAME -uBSD_RETRY_MAX_ATTEMPTS CFR_SB="$SB/state" CFR_JQ="$JQ" \
        PATH="$REST_BIN:$PATH" bash "$RETRY" 100 "$1" >"$SB/state/retry.out" 2>&1 || rc=$?
    n="$(command grep -c '^run rerun 100 --failed$' "$SB/state/rest.log" || true)"
    case "$rc $n" in
        "0 1") echo rerun ;;
        "0 0") echo none ;;
        *) echo "error (exit $rc, $n re-runs): $(command cat "$SB/state/retry.out")" ;;
    esac
}

# wait_verdict <attempt> — what ci-full-run.sh expects: rerun if it waited for the
# next attempt and joined it, none if it reported the fail at once, or error.
wait_verdict() {
    local rc=0 naps
    (cd "$SB/repo" && command env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV CFR_SB="$SB/state" CFR_JQ="$JQ" \
        PATH="$STUB_BIN:$PATH" "$CFR" 7 --head "$SHA_A" --base "$SHA" --interval 0) \
        >"$SB/state/wait.out" 2>&1 || rc=$?
    naps="$(gh_log | command grep -c '^sleep 5$' || true)"
    case "$rc $naps" in
        "0 1") echo rerun ;;
        "1 0") echo none ;;
        *) echo "error (exit $rc, $naps naps): $(command cat "$SB/state/wait.out")" ;;
    esac
}

# both <rerun|none> <attempt> <what> [job...] — both scripts, on the same jobs.
# $EARLIER is how the probe ended on each earlier attempt, "<conclusion> <steps>",
# one per line; an attempt without a line passed. $EARLIER_OTHER is one more job row
# on each of them.
EARLIER=""
EARLIER_OTHER="success 5 Coverage"
both() {
    local want="$1" att="$2" what="$3" next=$(($2 + 1))
    shift 3
    reset "[$NARROWED_RED]"
    legs 100 full
    # The next attempt registers on the second read of the window: one nap.
    {
        view_json completed failure "$att"
        view_json completed failure "$att"
        view_json queued "" "$next"
        view_json completed success "$next"
    } >"$SB/state/view.100"
    # A job with no conclusion is null in the REST API and "" in `gh run view`.
    payload null "$@" >"$SB/state/rest.a$att"
    payload '""' "$@" >"$SB/state/jobs.100.a$att"
    local prev=1 was
    while [ "$prev" -lt "$att" ]; do
        was="$(command sed -n "${prev}p" <<<"$EARLIER")"
        payload null "${was:-success 7} $PROBE" "$EARLIER_OTHER" "$RED_GATE" >"$SB/state/rest.a$prev"
        payload '""' "${was:-success 7} $PROBE" "$EARLIER_OTHER" "$RED_GATE" >"$SB/state/jobs.100.a$prev"
        prev=$((prev + 1))
    done
    assert_equals "$want" "$(retry_verdict "$att")" "$what: bsd-probe-retry.sh"
    assert_equals "$want" "$(wait_verdict "$att")" "$what: ci-full-run.sh"
}

test_config_is_read() {
    assert_not_empty "$PROBE" "auto_retry_job is declared"
    assert_not_empty "$BOUND" "auto_retry_max_attempts is declared"
    assert_not_empty "$GATE" "merge_gate_check is declared"
}

test_probe_shapes() {
    local row
    both rerun 1 "no runner" "$NO_RUNNER" "$RED_GATE"
    for row in "cancelled 1" "cancelled 3" "failure 0" "failure 4" "success 4" "skipped 0" \
        "timed_out 0" "neutral 0" "null 0"; do
        both none 1 "probe '$row'" "$row $PROBE" "$RED_GATE"
    done
    both none 1 "no probe job" "$RED_GATE"
    both none 1 "another job never got a runner" "cancelled 0 $PROBE 2" "$RED_GATE"
}

test_other_job_shapes() {
    local row
    for row in "success 5" "skipped 0"; do
        both rerun 1 "another job '$row'" "$NO_RUNNER" "$row Coverage" "$RED_GATE"
    done
    for row in "failure 7" "cancelled 0" "cancelled 2" "timed_out 3" "neutral 1" "action_required 0" "null 0" "null 2"; do
        both none 1 "another job '$row'" "$NO_RUNNER" "$row Coverage" "$RED_GATE"
        # Also listed before the probe: neither may stop at the first match.
        both none 1 "another job '$row', listed first" "$row Coverage" "$NO_RUNNER" "$RED_GATE"
    done
}

test_gate_shapes() {
    local row
    for row in "failure 1" "cancelled 0" "success 1" "skipped 0" "null 0"; do
        both rerun 1 "gate '$row'" "$NO_RUNNER" "$row $GATE"
    done
    both rerun 1 "no gate job" "$NO_RUNNER"
    both none 1 "a red job only named like the gate" "$NO_RUNNER" "failure 1 $GATE 2"
}

test_attempt_bound() {
    local lost="cancelled 0" row
    EARLIER="$lost"$'\n'"$lost"$'\n'"$lost"$'\n'"$lost"
    both rerun $((BOUND - 1)) "one lost attempt below the bound" "$NO_RUNNER" "$RED_GATE"
    both none "$BOUND" "lost attempts at the bound" "$NO_RUNNER" "$RED_GATE"
    both none $((BOUND + 1)) "lost attempts past the bound" "$NO_RUNNER" "$RED_GATE"
    # The attempt number alone never matters (#1851).
    for row in "success 7" "failure 0" "failure 4" "cancelled 3" "skipped 0" "null 0"; do
        EARLIER="$row"$'\n'"$row"$'\n'"$row"$'\n'"$row"
        both rerun $((BOUND + 1)) "the first lost attempt, after others that ended '$row'" "$NO_RUNNER" "$RED_GATE"
    done
    EARLIER="$lost"$'\n'"success 7"$'\n'"$lost"
    both rerun 3 "attempts 1 and 3 lost" "$NO_RUNNER" "$RED_GATE"
    both none 4 "attempts 1, 3 and 4 lost" "$NO_RUNNER" "$RED_GATE"
    EARLIER=""
    # Only the probe's own losses count.
    EARLIER_OTHER="cancelled 0 Coverage"
    both rerun $((BOUND + 1)) "another job never got a runner on the earlier attempts" "$NO_RUNNER" "$RED_GATE"
    EARLIER_OTHER="success 5 Coverage"
}

run_test test_config_is_read "this repo declares the retry both scripts read"
run_test test_probe_shapes "parity: only a probe cancelled with 0 steps is retried"
run_test test_other_job_shapes "parity: any other job that is not green blocks the retry"
run_test test_gate_shapes "parity: the merge gate's own result never matters"
run_test test_attempt_bound "parity: the bound on lost attempts"

generate_report
