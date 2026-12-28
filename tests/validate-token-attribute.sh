#!/usr/bin/env bash
# token-attribute CLI contract gate (issues #788, #1413).
#
# WHAT LIVES HERE: what only a real process can show. Exit codes, which stream a
# message lands on, the TSV output format, the .sh shim's runtime refusals, and
# one end-to-end path from a transcript on disk to exact rows. One documentation
# check rides along: the recorded no-bash-fallback decision (#788 AC8).
#
# WHAT DOES NOT: everything about how a number is computed. The four
# transcript-parsing traps, Bash classification, window filtering, percentiles
# and per-model grouping are function-level cases in
# tests/python/test_token_attribute{,_engine,_reports,_shapes}.py. Add a case there
# unless it needs a process.
#
# Pure bash + coreutils via the `command` builtin; python3 for the tool itself.
# bash-3.2 clean, BSD-regex clean. Uses the shared harness assertions.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

TA_PY="$REPO_ROOT/plugins/workflow/scripts/token-attribute.py"
TA_SH="$REPO_ROOT/plugins/workflow/scripts/token-attribute.sh"

# PHYSICAL path: macOS $TMPDIR is under /var, a symlink to /private/var, so
# `mktemp -d` returns /var/... while realpath-based code resolves the same dir
# to /private/var/.... Any prefix match between the two spellings fails (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

test_suite "token-attribute CLI contract (#788, #1413)"

# The tool is Python-3.11+ only BY DESIGN — it parses JSONL and has no bash
# fallback (the decision is recorded in the tool's own header, #788 AC8). With
# no such runtime the WHOLE gate reports the reserved 77 sentinel rather than
# passing vacuously: a silent skip is indistinguishable from a pass, which is
# how a gate sits inert unnoticed (CLAUDE.md § gates; #538/#571).
if ! command -v python3 >/dev/null 2>&1 ||
    ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    command printf '%s\n' \
        "token-attribute gate: no python3 >= 3.11 — gate DID NOT RUN." >&2
    exit 77
fi

# --- helpers -----------------------------------------------------------------

# run_ta [ARGS...] — stdout into OUT, stderr into ERR, status into RC. Globals
# rather than a subshell, so assertions land in the caller's shell.
run_ta() {
    set +e
    OUT="$(python3 "$TA_PY" "$@" 2>"$WORKDIR/stderr")"
    RC=$?
    set -e
    ERR="$(command cat "$WORKDIR/stderr")"
}

# data_rows — OUT with the `#` lines stripped, as the TSV contract tells a
# consumer to read it.
data_rows() {
    command printf '%s\n' "$OUT" | command grep -v '^#'
}

# --- the corpus --------------------------------------------------------------
#
# One session and one spawn: enough for every subcommand to emit a row. The
# assistant turn spans TWO lines with the same id and usage, the shape real
# transcripts have, so the end-to-end case crosses the turn grouping.
CORPUS="$WORKDIR/corpus"
command mkdir -p "$CORPUS/proj/sess/subagents/wf"
_pad="$(command printf 'z%.0s' $(command seq 1 12000))"
{
    command printf '{"type":"attachment","timestamp":"2026-08-23T09:00:00Z","attachment":{"type":"prompt_snapshot","systemPrompt":"sys"}}\n'
    command printf '{"type":"assistant","timestamp":"2026-08-23T09:00:02Z","message":{"id":"c1","model":"claude-opus-5","content":[{"type":"thinking","thinking":""}],"usage":{"input_tokens":10,"cache_read_input_tokens":2000,"output_tokens":50,"output_tokens_details":{"thinking_tokens":20}}}}\n'
    command printf '{"type":"assistant","timestamp":"2026-08-23T09:00:02Z","message":{"id":"c1","model":"claude-opus-5","content":[{"type":"tool_use","id":"tu1","name":"Bash","input":{"command":"grep -rn x ."}}],"usage":{"input_tokens":10,"cache_read_input_tokens":2000,"output_tokens":50,"output_tokens_details":{"thinking_tokens":20}}}}\n'
    command printf '{"type":"user","timestamp":"2026-08-23T09:00:03Z","message":{"content":[{"type":"tool_result","tool_use_id":"tu1","content":"%s"}]}}\n' "$_pad"
} >"$CORPUS/proj/session.jsonl"
command printf '{"type":"assistant","timestamp":"2026-08-23T09:00:05Z","message":{"id":"s1","model":"claude-opus-5","content":[],"usage":{"input_tokens":2,"cache_read_input_tokens":20000,"output_tokens":40}}}\n' \
    >"$CORPUS/proj/sess/subagents/wf/agent-one.jsonl"
unset _pad

# bash-shape reads only a worktree that opened a pull request. Its own root, so
# the extra turn cannot change the exact figures asserted on the corpus above.
command mkdir -p "$WORKDIR/shapes/repo-issue-7"
{
    command printf '{"type":"assistant","timestamp":"2026-08-23T09:00:02Z","message":{"id":"b1","model":"claude-opus-5","content":[{"type":"tool_use","id":"tu1","name":"Bash","input":{"command":"git diff"}}]}}\n'
    command printf '{"type":"user","timestamp":"2026-08-23T09:00:03Z","message":{"content":[{"type":"tool_result","tool_use_id":"tu1","content":"diff"}]}}\n'
    command printf '{"type":"assistant","timestamp":"2026-08-23T09:00:04Z","message":{"id":"b2","model":"claude-opus-5","content":[{"type":"tool_use","id":"tu2","name":"Bash","input":{"command":"gh pr create"}}]}}\n'
} >"$WORKDIR/shapes/repo-issue-7/session.jsonl"

# --- end to end --------------------------------------------------------------

test_end_to_end_rows_are_exact() {
    # Through the shim, so its exec and argument pass-through are covered too.
    local out rc first turns
    set +e
    out="$(command bash "$TA_SH" debt --root "$CORPUS" \
        --since 2026-08-23T00:00:00Z --until 2026-08-24T00:00:00Z 2>&1)"
    rc=$?
    set -e
    assert_equals "0" "$rc" "a windowed debt run through the shim succeeds"
    # 12000 chars = 3000 tokens, resident for the last turn only.
    assert_equals "# token-attribute debt (result tokens x turns remaining)
# columns: window_start	model	tool	results	result_tokens	reread_debt	debt_share_pct
2026-08-23T00:00:00+00:00	claude-opus-5	Bash	1	3000	3000	100.0" "$out" \
        "the whole output is the declared TSV contract"

    run_ta growth --root "$CORPUS"
    first="$(data_rows | command head -1)"
    assert_equals "2026-08-23T09:00:02+00:00	claude-opus-5	1	1	2010	50	20	1.0" "$first" \
        "the growth row carries the turn's own usage"
    # Summed over every decile: a second billed turn would land in decile 6 and
    # leave the first row unchanged.
    turns="$(data_rows | command awk -F'\t' '{n += $4} END {print n}')"
    assert_equals "1" "$turns" "two lines of one turn are billed once, end to end"
}

# --- output format -----------------------------------------------------------

test_every_subcommand_emits_the_tsv_contract() {
    # The join against token-report.sh is POSITIONAL on (window_start, model), so
    # one divergent subcommand, or one empty field, breaks it silently.
    local sub bad
    for sub in debt floor growth prefix bash-class attachments bash-shape; do
        run_ta "$sub" --root "$WORKDIR/$([ "$sub" = bash-shape ] && echo shapes || echo corpus)"
        assert_equals "0" "$RC" "$sub reports on the corpus"
        assert_equals "" "$ERR" "$sub writes nothing to stderr on success"
        assert_contains "$OUT" "# columns: window_start	model	" \
            "$sub declares the join key first"
        assert_contains "$OUT" "# WARNING: no --since/--until" \
            "$sub warns that an unscoped key is not joinable"
        assert_contains "$(data_rows | command head -1)" "	claude-opus-5	" \
            "$sub emits a data row keyed by the transcript's model"
        bad="$(data_rows | command awk -F'\t' '{for (i = 1; i <= NF; i++) if ($i == "") print NR}')"
        assert_equals "" "$bad" "$sub emits no empty field"
    done
}

# --- exit codes --------------------------------------------------------------

# expect_refusal RC MESSAGE ARGS... — the run exits RC, says MESSAGE on stderr,
# and leaves stdout EMPTY, so a consumer piping stdout never reads a partial table.
expect_refusal() {
    local want_rc="$1" want_msg="$2"
    shift 2
    run_ta "$@"
    assert_equals "$want_rc" "$RC" "exit $want_rc for: $*"
    assert_contains "$ERR" "$want_msg" "stderr names the cause for: $*"
    assert_equals "" "$OUT" "stdout is empty for: $*"
}

test_usage_errors_exit_two() {
    # One representative per exit code. main() returning 2 for each bad window is
    # a function-level table in tests/python/test_token_attribute.py.
    expect_refusal 2 "invalid choice" dbet --root "$CORPUS"
}

test_unknown_timezone_exits_nonzero() {
    expect_refusal 1 "unknown timezone" growth --root "$CORPUS" --tz Not/AZone
}

test_absent_measurements_exit_three() {
    # Nothing to measure and a measured zero are different claims.
    command mkdir -p "$WORKDIR/empty/proj"
    expect_refusal 3 "no billed turns" growth --root "$WORKDIR/empty"
}

# --- the shim's 77 sentinel --------------------------------------------------

test_shim_reports_77_without_python() {
    # The shim must exit the reserved 77 sentinel, never 0, when its runtime is
    # missing — reporting nothing beats reporting wrong attribution.
    #
    # Forcing python3 absent needs BOTH an emptied PATH and BASH_ENV unset:
    # /etc/bash_env re-seeds PATH in every non-interactive bash here, so a
    # PATH-only override silently leaves python3 findable and the test proves
    # nothing (a measured trap — see the sibling gate).
    local runner="$WORKDIR/no-python.sh" out rc
    {
        command printf '#!/usr/bin/env bash\n'
        # Resolve bash BEFORE emptying PATH: the fixture removes python3, not
        # the shell, and an unresolvable interpreter would fail as 127 for a
        # reason that has nothing to do with the sentinel under test.
        command printf '_sh="$(command -v bash)"\n'
        command printf 'export PATH=%s/empty-bin\n' "$WORKDIR"
        command printf 'unset BASH_ENV\n'
        command printf 'exec "$_sh" "$1" debt\n'
    } >"$runner"
    command mkdir -p "$WORKDIR/empty-bin"
    set +e
    out="$(command bash "$runner" "$TA_SH" 2>&1)"
    rc=$?
    set -e
    assert_equals "77" "$rc" "an absent python3 exits the 77 sentinel"
    assert_contains "$out" "python3 not found" "and names the real cause"
}

test_shim_reports_77_on_old_python() {
    # A PRESENT but too-old interpreter is a different branch from an absent
    # one, and the absent-python test cannot reach it. The stub satisfies
    # `command -v` and fails the version probe.
    local stub_dir="$WORKDIR/oldpy" runner="$WORKDIR/old-python.sh" out rc
    command mkdir -p "$stub_dir"
    {
        command printf '#!/usr/bin/env sh\n'
        command printf 'exit 1\n'
    } >"$stub_dir/python3"
    command chmod +x "$stub_dir/python3"
    {
        command printf '#!/usr/bin/env bash\n'
        command printf 'export PATH=%s:/usr/bin:/bin\n' "$stub_dir"
        command printf 'unset BASH_ENV\n'
        command printf 'exec bash "$1" debt\n'
    } >"$runner"
    set +e
    out="$(command bash "$runner" "$TA_SH" 2>&1)"
    rc=$?
    set -e
    assert_equals "77" "$rc" "a too-old python3 exits the 77 sentinel"
    assert_contains "$out" "older than 3.11" "and names the version as the cause"
}

test_shim_diagnoses_a_missing_tool_correctly() {
    # A missing .py and a missing python3 both exit 77 but need DIFFERENT
    # messages: the operator action is "reinstall the plugin" versus "install
    # python". One message for both would send them down the wrong path.
    local fake="$WORKDIR/fakedir" out rc
    command mkdir -p "$fake"
    command cp "$TA_SH" "$fake/token-attribute.sh"
    set +e
    out="$(command bash "$fake/token-attribute.sh" debt 2>&1)"
    rc=$?
    set -e
    assert_equals "77" "$rc" "a missing .py exits the 77 sentinel"
    assert_contains "$out" "plugin install is incomplete" \
        "and diagnoses the install, not the runtime"
}

# --- the decision the issue asked to be recorded (AC8) -----------------------

test_bash_fallback_decision_is_recorded() {
    # #788 AC8: "the bash-fallback decision is recorded with its reason" — and
    # asks for it to be STATED rather than defaulted either way. A reader
    # reaching for a .sh twin must find the reason there is none, in the two
    # files they would open.
    assert_file_contains "$TA_SH" "BASH-FALLBACK DECISION" \
        "the shim states the decision under a findable heading"
    assert_file_contains "$TA_SH" "pre-scan family" \
        "and distinguishes this tool from the family that keeps one"
    assert_file_contains "$TA_PY" "NO bash fallback" \
        "the tool's own header states it too"
    # The 77 sentinel is half the decision: having chosen not to degrade, the
    # tool must refuse loudly. A shim that exited 0 here would make the recorded
    # reason false in practice.
    assert_file_contains "$TA_SH" "exit 77" \
        "and the refusal path the decision implies is present"
}

run_test test_end_to_end_rows_are_exact "END TO END: a transcript on disk becomes exact rows"
run_test test_every_subcommand_emits_the_tsv_contract "every subcommand emits the joinable TSV contract"
run_test test_usage_errors_exit_two "usage errors exit 2 with an empty stdout"
run_test test_unknown_timezone_exits_nonzero "an unknown --tz fails loudly"
run_test test_absent_measurements_exit_three "an absent measurement exits 3, not a measured zero"
run_test test_shim_reports_77_without_python "the shim exits 77 when python3 is absent"
run_test test_shim_reports_77_on_old_python "the shim exits 77 when python3 is too old"
run_test test_shim_diagnoses_a_missing_tool_correctly "the shim diagnoses a missing .py distinctly"
run_test test_bash_fallback_decision_is_recorded "AC8: the bash-fallback decision is recorded with its reason"

generate_report
