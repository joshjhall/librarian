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
    OUT="$(cd "$REPO" && command env "${GIT_SCRUB[@]/#/-u}" -uGOLEM_ID -uCLAUDE_CONFIG_DIR -uLIBRARIAN_HARNESS_SHIP_ISSUE \
        HOME="$SANDBOX/home" "$@" 2>&1)" || RC=$?
}
sb git init -q

# What the harness returns for a clean cycle 1, built by its own constructor: a
# key it renames or drops then fails here, not on every live save.
CLEAN_RESULT="$(command node --input-type=module -e '
    const { extractHelpers, SHIP } = await import(process.argv[1]);
    const args = { cycle: 1, issue: { number: 7 }, run: "placeholder" };
    const { emptyResult } = extractHelpers(SHIP, ["emptyResult"], args);
    console.log(JSON.stringify(emptyResult({
        dimensionsRun: 1,
        dimensionEngagement: { security: { requires_code_reading: true } },
    })));
' "$SCRIPT_DIR/lib/extract-helpers.mjs")"
val() { command printf '%s\n' "$OUT" | command sed -n "s/^$1=//p"; }

# fresh — start a review run for issue 7, with the .head file each loop writes
# before the harness starts. Sets D (scratch dir) and NONCE.
fresh() {
    local k
    sb "$SCRIPTS/review-scratch.sh" init --issue 7
    D="$(val dir)"
    NONCE="$(val run)"
    for k in 1 2; do
        command printf 'abc\n' >"$D/attempt$k.head"
        command touch -t 202001010000 "$D/attempt$k.head"
    done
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
    command jq -n --arg id "$1" --arg run "$NONCE" --rawfile script "$SHIP/workflow.js" --argjson clean "$CLEAN_RESULT" '{
        runId: $id, workflowName: "next-issue-review", status: "completed", script: $script,
        startTime: (now * 1000 | floor),
        result: ($clean | .run = $run)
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
    assert_equals "1" "$(val cycle)" "cycle= is the harness's cycle stamp"
    assert_equals "1" "$(val dimensions)" "dimensions= counts the reviewers"
    assert_equals "0" "$(val unengaged)" "unengaged= counts none"
    assert_equals "$(command jq -cS '.result' "$SESSION/workflows/wf_clean.json")" \
        "$(command jq -cS 'del(.saved_from, .dimension_metrics, .engagement_measured)' "$D/attempt1.json")" \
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
    assert_equals "1" "$(val unengaged)" "unengaged= counts it"
    assert_equals "false" "$(command jq '.clean' "$D/attempt1.json")" "in the file too"
}

test_unusable_records_are_refused() {
    local row filter reason
    # reason|filter
    for row in \
        'status "killed"|.status = "killed" | del(.result)' \
        'returned no result object|del(.result)' \
        'returned no result object|.result = "{\"clean\":true}"' \
        'other than a review cycle|del(.result.blocking)' \
        'other than a review cycle|del(.result.deferrable)' \
        'other than a review cycle|.result.clean = "true"' \
        'other than a review cycle|del(.result.budget_exhausted)' \
        'other than a review cycle|del(.result.cycle)' \
        'did not run the bundled review harness|.script = "export const meta = {name: \"next-issue-review\"}"' \
        'did not run the bundled review harness|.script += " "' \
        'did not run the bundled review harness|del(.script)' \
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
    host_run wf_bad '.script += " "'
    save
    assert_not_contains "$OUT" "LIBRARIAN_HARNESS" "no override hint when the override is unset"
    sb env LIBRARIAN_HARNESS_SHIP_ISSUE=/x/workflow.js "$RR" save --issue 7 --attempt 1 --transcript-dir "$T"
    refused "LIBRARIAN_HARNESS_SHIP_ISSUE is set" "a harness substituted by the override"
    fresh
    host_run wf_bad
    command printf '{"runId":' >"$SESSION/workflows/wf_bad.json"
    save
    refused "not valid JSON" "a truncated record"
    : >"$SESSION/workflows/wf_bad.json"
    save
    refused "is empty" "an empty record"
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

    # The earliest failures must remove it too.
    local saved="$T" bare="$SANDBOX/bare/scripts" nojq="$SANDBOX/nojq" tool
    resave_first() {
        fresh
        host_run wf_first
        saved="$T"
        save
        assert_exit 0 "$RC" "precondition: attempt 1 is saved"
    }
    resave_first
    T="$SANDBOX/no-such-dir"
    save
    refused "cannot enter the transcript dir" "a missing transcript dir"

    resave_first
    sb env CLAUDE_CONFIG_DIR="$SANDBOX/no-config" "$RR" save --issue 7 --attempt 1 --transcript-dir "$saved"
    refused "no Claude Code session store at '$SANDBOX/no-config/projects'" "a missing session store"

    resave_first
    command mkdir -p "$bare"
    command cp "$SCRIPTS"/review-*.sh "$SCRIPTS/config.sh" "$SCRIPTS/librarian-config-env.sh" "$bare/"
    sb "$bare/review-result.sh" save --issue 7 --attempt 1 --transcript-dir "$saved"
    refused "cannot read the bundled harness" "a missing bundled harness"

    resave_first
    command mkdir -p "$nojq"
    for tool in env bash git dirname basename rm cat sed awk tr cut head cksum mkdir chmod stat id ls od; do
        command ln -sf "$(command -v "$tool")" "$nojq/$tool"
    done
    sb env -uBASH_ENV PATH="$nojq" "$RR" save --issue 7 --attempt 1 --transcript-dir "$saved"
    refused "jq is required" "no jq on PATH"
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
    # Its record is written last, as when an abandoned run finishes late.
    command touch "$D/attempt2.head"
    host_run wf_old '.startTime = 1577836800000'
    save 2
    refused "started before attempt 2 did" "a run started before the attempt's .head"
    host_run wf_old 'del(.startTime)'
    save 2
    refused "has no start time" "a record with no start time"

    command rm -f "$D/attempt2.head"
    save 2
    refused "attempt2.head' is missing" "an attempt with no .head"
}

# boundary_runs <label> <cmd...> — with attempt 1's .head at a known second, <cmd>
# saves a run that started within that second and refuses one from just before it.
boundary_runs() {
    local label="$1"
    shift
    fresh
    # 1577836800 is this UTC time as an epoch, so no `stat` is needed to know it.
    command env TZ=UTC touch -t 202001010000 "$D/attempt1.head"
    host_run wf_same '.startTime = 1577836800 * 1000 + 500'
    sb "$@" "$RR" save --issue 7 --attempt 1 --transcript-dir "$T"
    assert_exit 0 "$RC" "$label: a run started in the same second as the .head is saved"
    assert_equals "$D/attempt1.json" "$(val result)" "$label: and its file is named"
    host_run wf_before '.startTime = 1577836800 * 1000 - 1'
    sb "$@" "$RR" save --issue 7 --attempt 1 --transcript-dir "$T"
    refused "started before attempt 1 did" "$label: a run started 1 ms before that second"
}

test_the_start_time_boundary_is_the_heads_second() {
    boundary_runs "host stat" env
}

# Linux always takes the GNU arm, so stubs stand in for the others. -uBASH_ENV
# stops a profile from restoring PATH, and each stub logs its calls to prove it ran.
test_the_bsd_stat_arm_and_an_unreadable_mtime() {
    local bsd="$SANDBOX/bsd-stat" none="$SANDBOX/no-stat" log="$SANDBOX/stat.log" real
    real="$(command -v stat)"
    command mkdir -p "$bsd" "$none"
    # BSD stat: no -c, and `-f %m FILE` prints the mtime.
    command cat >"$bsd/stat" <<EOF
#!/bin/sh
echo "\$1 \$2" >>'$log'
[ "\$1 \$2" = "-f %m" ] && [ "\$#" -eq 3 ] || { echo "stat: illegal option" >&2; exit 1; }
'$real' -c %Y "\$3" 2>/dev/null || '$real' -f %m "\$3"
EOF
    command cat >"$none/stat" <<EOF
#!/bin/sh
echo "\$1 \$2" >>'$log'
exit 1
EOF
    command chmod +x "$bsd/stat" "$none/stat"

    : >"$log"
    boundary_runs "BSD stat" env -uBASH_ENV PATH="$bsd:$PATH"
    assert_equals "-c %Y,-f %m,-c %Y,-f %m," "$(command tr '\n' ',' <"$log")" "both runs reached the BSD arm"

    : >"$log"
    fresh
    host_run wf_nostat
    sb env -uBASH_ENV PATH="$none:$PATH" "$RR" save --issue 7 --attempt 1 --transcript-dir "$T"
    refused "cannot read the modification time of '$D/attempt1.head'" "a stat that fails both ways"
    assert_equals "-c %Y,-f %m," "$(command tr '\n' ',' <"$log")" "both arms were tried"
}

test_a_run_without_reviewers_is_refused() {
    fresh
    host_run wf_empty
    command rm -f "$T"/agent-*
    save
    refused "holds no reviewer transcript" "dimensions reported, no reviewer transcript"
    host_run wf_noreport 'del(.result.token_report)'
    command rm -f "$T"/agent-*
    save
    refused "holds no reviewer transcript" "no dimension count, no reviewer transcript"

    # A narrowed cycle whose delta touches no dimension is complete with none run.
    host_run wf_none '.result.token_report.dimensions_run = 0 | .result.dimension_engagement = {}'
    command rm -f "$T"/agent-*
    save
    assert_exit 0 "$RC" "a cycle that selected no dimension is saved"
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
    command mkdir -p "$bin" "$SANDBOX/skills/ship-issue"
    command cp "$SHIP/workflow.js" "$SANDBOX/skills/ship-issue/"
    command cp "$SCRIPTS/review-result.sh" "$SCRIPTS/review-scratch.sh" "$SCRIPTS/config.sh" \
        "$SCRIPTS/librarian-config-env.sh" "$bin/"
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
    # Deeper in the store, such as a project's memory dir, which agents may write.
    command mkdir -p "$SESSION/memory/x"
    command cp -R "$SANDBOX/forged/." "$SESSION/memory/x/"
    T="$SESSION/memory/x/subagents/workflows/wf_forged"
    save
    refused "not a Workflow transcript dir under" "a tree nested deeper in the store"
    # Symlinks inside the store that lead out of it.
    command ln -s "$SANDBOX/forged/subagents/workflows/wf_forged" "$SESSION/subagents/workflows/wf_link"
    T="$SESSION/subagents/workflows/wf_link"
    save
    refused "not a Workflow transcript dir under" "a symlinked transcript dir"
    host_run wf_reclink
    command mv "$SESSION/workflows/wf_reclink.json" "$SANDBOX/forged/rec.json"
    command ln -s "$SANDBOX/forged/rec.json" "$SESSION/workflows/wf_reclink.json"
    save
    refused "no record of run wf_reclink" "a symlinked record"
}

test_config_dir_moves_the_store() {
    fresh
    host_run wf_cfg
    command mkdir -p "$SANDBOX/cfg"
    command cp -R "$SANDBOX/home/.claude/projects" "$SANDBOX/cfg/"
    T="$SANDBOX/cfg/projects/-repo/session-1/subagents/workflows/wf_cfg"
    sb env CLAUDE_CONFIG_DIR="$SANDBOX/cfg" "$RR" save --issue 7 --attempt 1 --transcript-dir "$T"
    assert_exit 0 "$RC" "a store under CLAUDE_CONFIG_DIR is read"
    save
    refused "not a Workflow transcript dir under" "the same dir without CLAUDE_CONFIG_DIR"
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
        assert_not_contains "$flat" "cycle's result as \`{dir}" "$f no longer tells the golem to write it (pre-PR wording)"
        assert_not_contains "$flat" "budget_exhausted or wall-timed-out" "$f does not check a stopped run, which has no result"
        assert_contains "$flat" "git rev-parse HEAD > \"{dir}/attempt{attempt}.head\"" "$f writes the .head file"
        assert_contains "$flat" "§ *No result*" "$f points at the rerun bound"
    done
}

run_test test_clean_cycle_leaves_its_result_on_disk "a clean cycle leaves attempt<k>.json on disk"
run_test test_every_returning_exit_path_is_saved "findings and budget exhaustion are saved too"
run_test test_an_unengaged_dimension_is_folded_in "an unengaged dimension is folded in"
run_test test_unusable_records_are_refused "unusable run records are refused"
run_test test_a_failed_save_removes_the_old_file "a failed save removes the old file"
run_test test_an_earlier_attempts_run_is_refused "an earlier attempt's run is refused"
run_test test_the_start_time_boundary_is_the_heads_second "a run in the .head's own second is accepted"
run_test test_the_bsd_stat_arm_and_an_unreadable_mtime "the BSD stat arm works, and an unreadable mtime is refused"
run_test test_a_run_without_reviewers_is_refused "a run without reviewers is refused"
run_test test_a_failed_write_is_not_a_clean_cycle "a failed write is not a clean cycle"
run_test test_a_failed_measurement_is_not_saved "a failed measurement is not saved"
run_test test_only_the_session_store_is_a_source "only the session store is a source"
run_test test_config_dir_moves_the_store "CLAUDE_CONFIG_DIR moves the store"
run_test test_usage_errors_touch_nothing "usage errors touch nothing"
run_test test_both_loops_save_through_the_script "both review loops save through the script"

generate_report
