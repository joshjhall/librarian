#!/usr/bin/env bash
# review-result.sh — a review cycle's result reaches attempt<k>.json without the
# golem writing it (issue #1314).
#
# A clean cycle used to end with no attempt<k>.json: the harness has no
# filesystem, and the classifier blocks a golem writing its own verdict. Every
# refusal below starts from the fixture the clean case saves, with one thing
# changed, so a refusal cannot pass because the fixture was unusable anyway.
#
# Pure bash + jq via `command`. bash-3.2 clean, BSD-regex clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SCRIPTS="$REPO_ROOT/plugins/workflow/scripts"
RR="$SCRIPTS/review-result.sh"
SHIP="$REPO_ROOT/plugins/workflow/skills/ship-issue"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "review-result.sh saves the harness's own result (#1314)"

SANDBOX="$(command mktemp -d)"
SANDBOX="$(cd "$SANDBOX" && command pwd -P)"
trap 'command chmod -R u+w "$SANDBOX"; command rm -rf "$SANDBOX"' EXIT

GIT_SCRUB=(GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX
    GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)
REPO="$SANDBOX/repo"
SESSION="$SANDBOX/home/.claude/projects/-repo/session-1"
command mkdir -p "$REPO" "$SESSION/workflows" "$SESSION/subagents/workflows"

# sb <cmd...> — run in the sandbox repo and HOME. Combined output in OUT, status in RC.
sb() {
    RC=0
    OUT="$(cd "$REPO" && command env "${GIT_SCRUB[@]/#/-u}" -uGOLEM_ID -uCLAUDE_CONFIG_DIR \
        HOME="$SANDBOX/home" "$@" 2>&1)" || RC=$?
}
sb git init -q
val() { command printf '%s\n' "$OUT" | command sed -n "s/^$1=//p"; }

# fresh — start a review run for issue 7. Sets D (scratch dir) and NONCE.
fresh() {
    sb "$SCRIPTS/review-scratch.sh" init --issue 7
    D="$(val dir)"
    NONCE="$(val run)"
}

# host_run <id> [jq-filter] — write what Claude Code leaves behind for a finished
# review run: a transcript dir with one engaged reviewer, and the run record. The
# filter edits the record, whose default is a clean cycle 1. Sets T.
host_run() {
    T="$SESSION/subagents/workflows/$1"
    command mkdir -p "$T"
    command printf '{"description":"review:security","model":"sonnet"}\n' >"$T/agent-a1.meta.json"
    command printf '{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","name":"Read"}],"usage":{"output_tokens":9}}}\n' \
        >"$T/agent-a1.jsonl"
    command jq -n --arg id "$1" --arg run "$NONCE" '{
        runId: $id, workflowName: "next-issue-review", status: "completed",
        result: {cycle: 1, issue: 7, run: $run, blocking: [], deferrable: [],
            budget_exhausted: false, dimensions_skipped: [], clean: true,
            dimension_engagement: {security: {requires_code_reading: true}}}
        } | '"${2:-.}" >"$SESSION/workflows/$1.json"
}

save() { sb "$RR" save --issue 7 --attempt "${1:-1}" --transcript-dir "$T"; }

# refused <reason> <label> — the last save failed, said why, said to rerun, and
# left no result file and no temp file.
refused() {
    assert_exit 1 "$RC" "$2: exits 1"
    assert_contains "$OUT" "$1" "$2: names the reason"
    assert_contains "$OUT" "rerun the cycle" "$2: says to rerun the cycle"
    assert_not_contains "$OUT" "clean=" "$2: reports no clean cycle"
    assert_equals "" "$(command find "$D" -name 'attempt*.json' -o -name '.result.*')" "$2: leaves no file"
}

test_clean_cycle_leaves_its_result_on_disk() {
    fresh
    host_run wf_clean
    save
    assert_exit 0 "$RC" "a clean cycle is saved"
    assert_equals "$D/attempt1.json" "$(val result)" "result= names the attempt file"
    assert_equals "true" "$(val clean)" "clean= is the harness's verdict"
    assert_equals "true" "$(val measured)" "the engagement was measured"
    assert_equals "$(command jq -cS '.result' "$SESSION/workflows/wf_clean.json")" \
        "$(command jq -cS 'del(.saved_from, .dimension_metrics, .engagement_measured, .unengaged_dimensions)' "$D/attempt1.json")" \
        "the file holds exactly what the harness returned"

    # The consumer the missing file used to strand.
    sb "$SCRIPTS/review-convergence.sh" check --issue 7 --run "$NONCE" --cycle 1 --max-cycles 5 \
        --result "$D/attempt1.json" --delta-lines 40
    assert_equals "stop" "$(val verdict)" "the stop check reads the saved file"
}

test_every_returning_exit_path_is_saved() {
    fresh
    host_run wf_find '.result.clean = false | .result.blocking = [{severity: "high", file: "a", line_start: 1, category: "c", title: "t", dimension: "security"}]'
    save 1
    assert_exit 0 "$RC" "a cycle with findings is saved"
    assert_equals "1" "$(command jq '.blocking | length' "$D/attempt1.json")" "with its finding"
    host_run wf_budget '.result.clean = false | .result.budget_exhausted = true | .result.dimensions_skipped = ["tests"]'
    save 2
    assert_exit 0 "$RC" "a budget-exhausted cycle is saved"
    assert_equals "true" "$(command jq '.budget_exhausted' "$D/attempt2.json")" "still marked partial"
}

test_an_unengaged_dimension_is_folded_in() {
    fresh
    host_run wf_idle
    command printf '{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","name":"StructuredOutput"}],"usage":{"output_tokens":53}}}\n' \
        >"$T/agent-a1.jsonl"
    save
    assert_exit 0 "$RC" "the cycle is saved"
    assert_equals "false" "$(val clean)" "but a dimension that read nothing makes it unclean"
    assert_equals "false" "$(command jq '.clean' "$D/attempt1.json")" "in the file too"
}

test_unusable_records_are_refused() {
    local row filter reason
    # reason|filter
    for row in \
        'status "killed"|.status = "killed" | del(.result)' \
        'returned no result object|del(.result)' \
        'returned no result object|.result = "{\"clean\":true}"' \
        'other than a review cycle|.result = {clean: true}' \
        'not the review harness|.workflowName = "orchestrate-monitor"' \
        'reviewed issue 8, not 7|.result.issue = 8' \
        'carries run stamp "0123456789abcdef"|.result.run = "0123456789abcdef"' \
        'carries run stamp null|del(.result.run)' \
        'not for run wf_bad|.runId = "wf_other"'; do
        reason="${row%%|*}"
        filter="${row#*|}"
        fresh
        host_run wf_bad "$filter"
        save
        refused "$reason" "$filter"
    done
    fresh
    host_run wf_bad
    command printf '{"runId":' >"$SESSION/workflows/wf_bad.json"
    save
    refused "not valid JSON" "a truncated record"
    command rm -f "$SESSION/workflows/wf_bad.json"
    save
    refused "no record of run wf_bad" "a missing record"
}

test_a_failed_save_removes_the_old_file() {
    fresh
    host_run wf_first
    save
    assert_exit 0 "$RC" "precondition: attempt 1 is saved"
    host_run wf_second '.status = "failed" | del(.result)'
    save
    refused 'status "failed"' "a failed re-save"
}

test_an_earlier_attempts_run_is_refused() {
    fresh
    host_run wf_old
    save 1
    save 1
    assert_exit 0 "$RC" "saving the same attempt again is allowed"
    save 2
    assert_exit 1 "$RC" "attempt 1's run cannot be saved as attempt 2"
    assert_contains "$OUT" "already saved as" "and the message says why"
    assert_true "[ ! -e '$D/attempt2.json' ]" "no attempt 2 file"

    # Attempt 1 never saved: only the .head file tells its run from attempt 2's.
    fresh
    host_run wf_old
    command touch -t 202001010000 "$SESSION/workflows/wf_old.json"
    command printf 'abc\n' >"$D/attempt2.head"
    save 2
    refused "finished before attempt 2 started" "a run older than the attempt's .head"
}

test_a_failed_write_is_not_a_clean_cycle() {
    if [ "$(command id -u)" = "0" ]; then
        skip_test "root ignores directory permissions"
        return 0
    fi
    fresh
    host_run wf_ro
    command chmod a-w "$D"
    save
    command chmod u+w "$D"
    refused "cannot write to" "an unwritable scratch dir"
}

test_a_failed_measurement_is_not_saved() {
    fresh
    host_run wf_meas
    # A copy of the scripts whose measurement fails, as an unreadable transcript would.
    local bin="$SANDBOX/scripts"
    command mkdir -p "$bin"
    command cp "$SCRIPTS/review-result.sh" "$SCRIPTS/review-scratch.sh" "$SCRIPTS/config.sh" "$bin/"
    command printf '#!/usr/bin/env bash\nexit 2\n' >"$bin/review-engagement.sh"
    command chmod +x "$bin/review-engagement.sh"
    sb "$bin/review-result.sh" save --issue 7 --attempt 1 --transcript-dir "$T"
    refused "engagement measurement failed" "a failed measurement"
}

test_only_the_session_store_is_a_source() {
    fresh
    host_run wf_forged
    # The same valid tree, outside the store.
    command mkdir -p "$SANDBOX/forged"
    command cp -R "$SESSION/." "$SANDBOX/forged/"
    T="$SANDBOX/forged/subagents/workflows/wf_forged"
    save
    refused "not a Workflow transcript dir under" "a tree outside the session store"
    T="$SESSION/workflows"
    save
    refused "not a Workflow transcript dir under" "a dir that is not a transcript dir"
}

test_usage_errors_touch_nothing() {
    fresh
    host_run wf_use
    save
    local args
    for args in "" "check" "save --issue 7 --attempt 1" "save --issue 7 --attempt 01 --transcript-dir $T" \
        "save --issue 7 --attempt x --transcript-dir $T" "save --issue 9 --attempt 1 --transcript-dir $T" \
        "save --issue 7 --attempt 1 --transcript-dir $T --result x" "save --issue"; do
        # shellcheck disable=SC2086  # word-split into arguments on purpose
        sb "$RR" $args
        assert_exit 2 "$RC" "usage error: '$args'"
    done
    assert_true "[ -f '$D/attempt1.json' ]" "a usage error leaves the saved result alone"
}

test_both_loops_save_through_the_script() {
    local f flat
    for f in adversarial-review-step.md ci-review-protocol.md; do
        assert_file_contains "$SHIP/$f" 'review-result.sh save --issue {N} --attempt {attempt}' "$f calls the script"
        assert_file_contains "$SHIP/$f" 'Never write or edit that file yourself' "$f forbids a hand-written result"
        flat="$(command tr -s ' \n' ' ' <"$SHIP/$f")"
        assert_not_contains "$flat" "harness result to \`{dir}" "$f no longer tells the golem to write it"
    done
}

run_test test_clean_cycle_leaves_its_result_on_disk "a clean cycle leaves attempt<k>.json on disk"
run_test test_every_returning_exit_path_is_saved "findings and budget exhaustion are saved too"
run_test test_an_unengaged_dimension_is_folded_in "an unengaged dimension is folded in"
run_test test_unusable_records_are_refused "unusable run records are refused"
run_test test_a_failed_save_removes_the_old_file "a failed save removes the old file"
run_test test_an_earlier_attempts_run_is_refused "an earlier attempt's run is refused"
run_test test_a_failed_write_is_not_a_clean_cycle "a failed write is not a clean cycle"
run_test test_a_failed_measurement_is_not_saved "a failed measurement is not saved"
run_test test_only_the_session_store_is_a_source "only the session store is a source"
run_test test_usage_errors_touch_nothing "usage errors touch nothing"
run_test test_both_loops_save_through_the_script "both review loops save through the script"

generate_report
