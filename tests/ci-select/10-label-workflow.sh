# shellcheck shell=bash
# ci-full-label.yml, the workflow that re-runs a PR's CI in full when the
# `ci::full-tests` label is added (#1329, #1456).
#
# Sourced by tests/validate-ci-select.sh, not executed. From there it uses
# step_body, CI_YML, LABEL_YML, SANDBOX and REAL_BASH. The stub `gh` and its
# helpers serve only these cases, so they live here and not in tests/lib/.

test_label_workflow_reruns_only_on_its_label() {
    local cond body
    cond="$(command grep -v '^[[:space:]]*#' "$LABEL_YML" | command awk '/^[[:space:]]+if:/ { inb = 1 } inb { print } inb && /runs-on:/ { exit }')"
    assert_contains "$cond" "github.event.label.name == 'ci::full-tests'" "the re-run is keyed on exactly this label"
    assert_contains "$cond" "vars.CI_TIERING == 'on'" "and gated on tiering"
    assert_contains "$cond" "head.repo.full_name == github.repository" "and fork-guarded"
    body="$(step_body "$LABEL_YML" "$LABEL_STEP")"
    assert_contains "$body" 'gh run rerun "$run_id" --repo "$REPO"' "it re-runs the run (all jobs)"
    assert_contains "$body" "--event pull_request" "it picks the head's own pull_request run"
    assert_not_contains "$body" "--failed" "never --failed: select must run again to go full"
    assert_not_contains "$(command grep -v '^[[:space:]]*#' "$LABEL_YML")" "gh workflow run" \
        "it never dispatches: R1 ignores a dispatched run's Merge gate"
    assert_contains "$(command grep -v '^[[:space:]]*#' "$LABEL_YML")" "actions: write" "with the scope a re-run needs"
    assert_not_contains "$(command grep -v '^[[:space:]]*#' "$CI_YML" | command sed -n '1,/^jobs:/p')" "labeled" \
        "ci.yml itself does not trigger on labeled (every label would start a red narrowed run)"
}

# THE LABEL WORKFLOW'S RE-RUN STEP, EXECUTED (#1460). Its branches decide whether a
# real full failure is re-run (hiding a flake) or a narrowed run is left red, so
# the body runs under a stub `gh`. The stub cuts each payload down to the --json
# fields asked for and applies the step's OWN --jq with real jq.
LABEL_STEP="Re-run the head's pull_request ci.yml run"
LBL="$SANDBOX/label"
LABEL_RUNS='[{"databaseId":11,"createdAt":"2026-01-01T00:00:00Z"},
    {"databaseId":22,"createdAt":"2026-01-02T00:00:00Z"},
    {"databaseId":10,"createdAt":"2025-12-31T00:00:00Z"}]'
command mkdir -p "$LBL/bin"
command cat >"$LBL/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"$LBL/calls"
verb="$1 $2"
fields="" prog=""
while [ $# -gt 0 ]; do
    case "$1" in
        --json) fields="$2" && shift ;;
        --jq) prog="$2" && shift ;;
    esac
    shift
done
cut='def cut: with_entries(select(.key as $k | $f | split(",") | index($k)));'
seen() { grep -c "^$1" "$LBL/calls"; }
case "$verb" in
    "run list") jq --arg f "$fields" "$cut map(cut)" "$LBL/list.json" | jq -r "$prog" ;;
    "run view")
        [ "$(seen 'run view')" -gt "$BAD_VIEWS" ] || exit 1
        [ "$fields" != attempt ] || [ "$(seen 'run view .*--json attempt ')" -gt "$BAD_REREADS" ] || exit 1
        edit=.
        [ "$(seen 'run watch')" -ge "$WATCHES" ] || edit='.status = "in_progress" | .conclusion = ""'
        if [ "$(seen 'run rerun')" -gt 0 ]; then
            [ -z "$LOST_VIEW" ] || exit 1
            [ -z "$RACED_TO" ] || [ "$(seen sleep)" -lt "$RACE_LAG" ] || edit=".attempt = $RACED_TO"
        fi
        if [ -n "$NEXT" ]; then
            [ "$fields" != attempt ] && [ "$(seen 'run watch')" -le "$SPANS" ] || edit=". + $NEXT"
        fi
        jq --arg f "$fields" "$cut $edit | cut" "$LBL/view.json" | jq -r "$prog"
        ;;
    "run watch") exit "$WATCH_RC" ;;
    "run rerun")
        [ "$RERUN_RC" = 0 ] || echo "run cannot be rerun; This workflow is already running" >&2
        exit "$RERUN_RC"
        ;;
    *) echo "stub gh: unexpected: $verb" >&2 && exit 64 ;;
esac
STUB
command printf '#!/usr/bin/env bash\necho "sleep $*" >>"$LBL/calls"\n' >"$LBL/bin/sleep"
command chmod +x "$LBL/bin/gh" "$LBL/bin/sleep"

# leg_job <mode text> [conclusion] — one shard leg as `gh run view --json jobs` has it.
leg_job() {
    command printf '{"name":"Skill/agent quality gates (10-a, %s)","conclusion":"%s"}' "$1" "${2:-failure}"
}

# label_step <status> <conclusion> <attempt> <jobs, comma-joined> — run the REAL
# step over one run, 22. Prints its output, then `rc=`. Run 11 is older and listed
# around it. LIST overrides the run list; these drive the stub:
#   WATCHES    the run reads in_progress until watched this many times (default 1)
#   WATCH_RC, RERUN_RC   exit codes of `run watch` and `run rerun`
#   RACED_TO   the attempt someone else started; shows after RACE_LAG sleeps (0)
#   BAD_VIEWS  this many first reads of the run fail (0)
#   BAD_REREADS  this many first attempt-only reads fail (0)
#   LOST_VIEW  non-empty: every read after the re-run call fails
#   NEXT       the fields of a newer attempt, as JSON. Every attempt-only read sees
#              it; the full reads see it after the first SPANS watches (1)
label_step() {
    local rc=0 o body
    body="$(step_body "$LABEL_YML" "$LABEL_STEP")"
    : >"$LBL/calls"
    : >"$LBL/summary"
    command printf '%s\n' "${LIST:-$LABEL_RUNS}" >"$LBL/list.json"
    command printf '{"status":"%s","conclusion":"%s","attempt":%s,"jobs":[%s]}\n' "$1" "$2" "$3" "$4" >"$LBL/view.json"
    o="$(env -uBASH_ENV PATH="$LBL/bin:$PATH" LBL="$LBL" WATCH_RC="${WATCH_RC:-0}" \
        WATCHES="${WATCHES:-1}" RERUN_RC="${RERUN_RC:-0}" RACED_TO="${RACED_TO:-}" \
        RACE_LAG="${RACE_LAG:-0}" LOST_VIEW="${LOST_VIEW:-}" BAD_VIEWS="${BAD_VIEWS:-0}" \
        NEXT="${NEXT:-}" SPANS="${SPANS:-1}" BAD_REREADS="${BAD_REREADS:-0}" \
        GH_TOKEN=x REPO=o/r HEAD_SHA=abc123 \
        GITHUB_STEP_SUMMARY="$LBL/summary" "$REAL_BASH" -e -c "$body" 2>&1)" || rc=$?
    command printf '%s\nrc=%s\n' "$o" "$rc"
}

# expect_label <label> <exit> <re-runs: 0|1> <message fragment> <label_step output>
# The re-run is compared whole, so a `--failed` or a wrong run id is caught too.
expect_label() {
    local want=""
    [ "$3" = 0 ] || want="run rerun 22 --repo o/r"
    assert_contains "$5" "rc=$2" "$1: exits $2"
    assert_contains "$5" "$4" "$1: says why"
    assert_equals "$want" "$(command grep '^run rerun' "$LBL/calls" || true)" "$1: $3 re-run(s)"
}

need_jq() {
    command -v jq >/dev/null 2>&1 && return 0
    skip_test "jq not installed"
    return 1
}

test_label_step_reruns_a_narrowed_run() {
    need_jq || return 0
    local full narrowed
    full="$(leg_job full)"
    narrowed="$(leg_job narrowed)"
    expect_label "narrowed leg first" 0 1 "Re-ran run 22" "$(label_step completed failure 1 "$narrowed,$full")"
    assert_contains "$(command cat "$LBL/calls")" "--workflow ci.yml --event pull_request --commit abc123" "it looks for the head's own pull_request run"
    assert_contains "$(command cat "$LBL/summary")" "Full CI run started" "the job summary says so"
    assert_contains "$(command cat "$LBL/calls")" "run watch 22 --repo o/r" "and waits that run out first"
    expect_label "narrowed leg last" 0 1 "Re-ran run 22" "$(label_step completed failure 1 "$full,$narrowed")"
    # On attempt 1 an unknown mode is re-run too, so only attempt 2 shows that the
    # narrowed leg itself was read, wherever it sits.
    expect_label "narrowed leg first, attempt 2" 0 1 "Re-ran run 22" "$(label_step completed failure 2 "$narrowed,$full")"
    expect_label "narrowed leg last, attempt 2" 0 1 "Re-ran run 22" "$(label_step completed failure 2 "$full,$narrowed")"
}

test_label_step_refuses_a_real_full_failure() {
    need_jq || return 0
    local full
    full="$(leg_job full)"
    expect_label "full legs failed" 1 0 "that is a real failure" "$(label_step completed failure 1 "$full,$full")"
    expect_label "full, with a skipped narrowed leg" 1 0 "that is a real failure" \
        "$(label_step completed failure 1 "$full,$(leg_job narrowed skipped)")"
}

test_label_step_reruns_an_unknown_mode_once() {
    need_jq || return 0
    local m
    # The second is the name GitHub shows for a leg whose template never expanded.
    for m in no-mode "\${{ needs.select.outputs.mode || 'no-mode' }}"; do
        expect_label "$m, attempt 1" 0 1 "Re-ran run 22" "$(label_step completed failure 1 "$(leg_job full),$(leg_job "$m")")"
        expect_label "$m, attempt 2" 1 0 "not re-run" "$(label_step completed failure 2 "$(leg_job full),$(leg_job "$m")")"
    done
    # A leg name with no mode field at all must count as unknown, not drop out and
    # leave the other legs reading full.
    m='{"name":"Skill/agent quality gates (10-a)","conclusion":"failure"}'
    expect_label "no mode field, attempt 1" 0 1 "Re-ran run 22" "$(label_step completed failure 1 "$(leg_job full),$m")"
    expect_label "no mode field, attempt 2" 1 0 "not re-run" "$(label_step completed failure 2 "$(leg_job full),$m")"
    expect_label "no leg, attempt 1" 0 1 "Re-ran run 22" "$(label_step completed failure 1 '{"name":"Merge gate","conclusion":"failure"}')"
}

test_label_step_leaves_other_runs_alone() {
    need_jq || return 0
    # A narrowed leg throughout: only the branch under test stops the re-run.
    local narrowed
    narrowed="$(leg_job narrowed)"
    expect_label "green run" 0 0 "already passed" "$(label_step completed success 1 "$narrowed")"
    expect_label "no run" 1 0 "No pull_request ci.yml run on abc123" "$(LIST='[]' label_step completed failure 1 "$narrowed")"
    expect_label "watch ends early" 1 0 "still 'in_progress' after the watch" "$(label_step in_progress "" 1 "$narrowed")"
    assert_equals "3" "$(command grep -c '^sleep 30' "$LBL/calls")" "with a pause after each try"
    expect_label "one read fails" 0 1 "Re-ran run 22" "$(BAD_VIEWS=1 label_step completed failure 1 "$narrowed")"
    expect_label "every read fails" 1 0 "still 'unreadable' after the watch" \
        "$(BAD_VIEWS=9 label_step completed failure 1 "$narrowed")"
    expect_label "watch errors, run unfinished" 1 0 "still 'queued' after the watch" \
        "$(WATCH_RC=1 label_step queued "" 1 "$narrowed")"
    expect_label "watch errors, run finished" 0 1 "Re-ran run 22" "$(WATCH_RC=1 label_step completed failure 1 "$narrowed")"
}

# Two label events, or the merge step's ci-full-run.sh, can ask for the same
# re-run (#1462). The group serialises the first pair; the step tolerates the second.
test_label_workflow_survives_a_rerun_race() {
    local job
    job="$(command grep -v '^[[:space:]]*#' "$LABEL_YML" | command awk '/^  rerun-full:/ { inb = 1 } inb { print } inb && /^    steps:/ { exit }')"
    assert_contains "$job" "    concurrency:
      group: ci-full-label-\${{ github.event.pull_request.number }}-\${{ github.event.pull_request.head.sha }}-\${{ github.event.label.name }}
      cancel-in-progress: false" "one job per PR head and label, never cancelled mid-call"
    need_jq || return 0
    local narrowed
    narrowed="$(leg_job narrowed)"
    expect_label "lost the race" 0 1 "already has a newer attempt (2)" \
        "$(RERUN_RC=1 RACED_TO=2 label_step completed failure 1 "$narrowed")"
    assert_contains "$(command cat "$LBL/summary")" "If that attempt is narrowed, re-add the label" "the job summary does not claim that attempt is full"
    expect_label "lost the race, attempt lags" 0 1 "already has a newer attempt (2)" \
        "$(RERUN_RC=1 RACED_TO=2 RACE_LAG=3 label_step completed failure 1 "$narrowed")"
    # Someone re-ran it right after the first watch ended: follow that attempt.
    expect_label "re-run under the watch, passed" 0 0 "already passed" \
        "$(WATCHES=2 label_step completed success 2 "$(leg_job full success)")"
    expect_label "re-run under the watch, still narrowed" 0 1 "Re-ran run 22" \
        "$(WATCHES=2 label_step completed failure 2 "$narrowed")"
    expect_label "refused, attempt unreadable" 1 1 "Could not re-run run 22" \
        "$(RERUN_RC=1 LOST_VIEW=1 label_step completed failure 1 "$narrowed")"
    expect_label "refused, attempt unmoved" 1 1 "Could not re-run run 22" \
        "$(RERUN_RC=1 label_step completed failure 1 "$narrowed")"
    assert_equals "7" "$(command grep -c '^sleep 5$' "$LBL/calls")" "after allowing 30s for a lagging number"
}

# One read can join the old attempt's status to the new attempt's jobs, whose legs
# have no mode yet (#1917). Attempt 2 with no readable mode counts as full, so the
# step must see that the attempt moved before it reports a real failure.
test_label_step_follows_an_attempt_that_started_mid_read() {
    need_jq || return 0
    local unnamed full
    unnamed='{"name":"Select","conclusion":""}'
    full="$(leg_job full)"
    expect_label "new attempt passed" 0 0 "already passed" \
        "$(NEXT='{"attempt":3,"conclusion":"success"}' label_step completed failure 2 "$unnamed")"
    assert_equals "2" "$(command grep -c '^run watch' "$LBL/calls")" "after watching the new attempt"
    expect_label "new attempt failed in full" 1 0 "(attempt 3) was not narrowed and failed" \
        "$(NEXT="{\"attempt\":3,\"jobs\":[$full]}" label_step completed failure 2 "$unnamed")"
    expect_label "new attempt is narrowed" 0 1 "Re-ran run 22" \
        "$(NEXT="{\"attempt\":3,\"jobs\":[$(leg_job narrowed)]}" label_step completed failure 2 "$unnamed")"
    expect_label "a newer attempt every time" 1 0 "still 'superseded by attempt 3' after the watch" \
        "$(SPANS=9 NEXT='{"attempt":3}' label_step completed failure 2 "$unnamed")"
    assert_equals "3" "$(command grep -c '^run watch' "$LBL/calls")" "and the tries are bounded"
    # A second read that fails has not shown that the attempt is unchanged.
    expect_label "second read fails once, attempt moved" 0 0 "already passed" \
        "$(BAD_REREADS=1 NEXT='{"attempt":3,"conclusion":"success"}' label_step completed failure 2 "$unnamed")"
    expect_label "second read fails once, attempt unmoved" 1 0 "that is a real failure" \
        "$(BAD_REREADS=1 label_step completed failure 1 "$full")"
    expect_label "second read always fails" 1 0 "could not be read again to confirm that" \
        "$(BAD_REREADS=9 label_step completed failure 1 "$full")"
    # A pass or a narrowed run is not a real failure, so it never needs that read.
    expect_label "full pass, second read would fail" 0 0 "already passed" \
        "$(BAD_REREADS=9 label_step completed success 1 "$(leg_job full success)")"
    expect_label "narrowed, second read would fail" 0 1 "Re-ran run 22" \
        "$(BAD_REREADS=9 label_step completed failure 1 "$(leg_job narrowed)")"
}

# label_verdict <jobs JSON array> — the label workflow's OWN jq over a payload.
label_verdict() {
    local prog
    prog="$(step_body "$LABEL_YML" "$LABEL_STEP" |
        command awk '/--json status,conclusion,attempt,jobs --jq/ { inb = 1; sub(/.*--jq \047/, "") } inb { if (sub(/\047$/, "")) { print; exit } print }')"
    command printf '{"status":"completed","conclusion":"failure","attempt":2,"jobs":%s}' "$1" | jq -r "$prog"
}

test_label_workflow_reads_a_prepush_run_as_not_full() {
    command -v jq >/dev/null 2>&1 || {
        skip_test "jq not installed"
        return 0
    }
    local leg='{"name":"Skill/agent quality gates (20-golem, full)","conclusion":"failure"}'
    assert_equals "completed failure narrowed 2" \
        "$(label_verdict '[{"name":"Pre-push pass reused (prepush)","conclusion":"success"},{"name":"Skill/agent quality gates (x, full)","conclusion":"skipped"}]')" \
        "a prepush run is re-run"
    assert_equals "completed failure full 2" \
        "$(label_verdict "[$leg,{\"name\":\"Pre-push pass reused (prepush)\",\"conclusion\":\"skipped\"}]")" \
        "a full failure with that job skipped is not"
    assert_equals "completed failure unknown 2" "$(label_verdict '[{"name":"Merge gate","conclusion":"failure"}]')" "no leg at all is unknown"
}
