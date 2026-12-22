#!/usr/bin/env bash
# measure-spawn-prefix CLI contract gate (issues #787, #1414).
#
# WHAT LIVES HERE: what only a real process can show. Exit codes, which stream a
# message lands on, the shim's runtime refusals, and one end-to-end path from
# transcripts on disk to exact report lines.
#
# WHAT DOES NOT: the arithmetic, the barrier reconstruction, the miss
# attribution, and how odd transcripts are read. Those are function-level cases
# in tests/python/test_measure_spawn_prefix.py and test_transcript_records.py.
# Add a case there unless it needs a process.
#
# Pure bash + coreutils via the `command` builtin; python3 for the tool itself.
# bash-3.2 clean. Uses the shared harness assertions.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

MEASURE_PY="$REPO_ROOT/plugins/workflow/scripts/measure-spawn-prefix.py"
MEASURE_SH="$REPO_ROOT/plugins/workflow/scripts/measure-spawn-prefix.sh"

# PHYSICAL path: macOS $TMPDIR is under /var, a symlink to /private/var, so
# `mktemp -d` returns /var/... while git and realpath-based code resolve the
# same dir to /private/var/... Any prefix match between the two spellings
# fails, silently dropping rows or refusing valid paths (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

test_suite "measure-spawn-prefix CLI contract (#787, #1414)"

# The tool is Python-3.11+ only BY DESIGN (it parses JSONL; there is no bash
# fallback). With no such runtime the whole gate reports the reserved 77
# sentinel rather than passing vacuously — a silent skip is indistinguishable
# from a pass, which is how a gate sits inert unnoticed (CLAUDE.md § gates).
if ! command -v python3 >/dev/null 2>&1 ||
    ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    command printf '%s\n' \
        "measure-spawn-prefix gate: no python3 >= 3.11 — gate DID NOT RUN." >&2
    exit 77
fi

# run_measure [ARGS...] — stdout into OUT, stderr into ERR, status into RC.
# Globals rather than a subshell, so assertions land in the caller's shell.
run_measure() {
    set +e
    OUT="$(python3 "$MEASURE_PY" "$@" 2>"$WORKDIR/stderr")"
    RC=$?
    set -e
    ERR="$(command cat "$WORKDIR/stderr")"
}

# --- the corpus --------------------------------------------------------------
#
# One fan-out of two: the leader misses the cache, its follower hits.
CORPUS="$WORKDIR/corpus"

# spawn_file NAME SECOND CACHE_READ CACHE_CREATION
spawn_file() {
    local dir="$CORPUS/proj/sess/subagents/wf"
    command mkdir -p "$dir"
    {
        command printf '{"type":"user","message":{"role":"user","content":"dispatch"}}\n'
        command printf '{"type":"assistant","sessionId":"s1","timestamp":"2026-09-01T10:00:0%s.000Z","message":{"role":"assistant","usage":{"input_tokens":2,"cache_read_input_tokens":%s,"cache_creation_input_tokens":%s}}}\n' \
            "$2" "$3" "$4"
    } >"$dir/agent-$1.jsonl"
    command printf '{"agentType":"dev-core:code-reviewer"}\n' >"$dir/agent-$1.meta.json"
}
spawn_file leader 0 0 30000
spawn_file follower 4 11000 18000

# --- end to end --------------------------------------------------------------

test_end_to_end_reports() {
    # Through the shim, so its exec and argument pass-through are covered too.
    # No subcommand: summary is the default.
    local out rc sub want
    set +e
    out="$(command bash "$MEASURE_SH" --root "$CORPUS" 2>&1)"
    rc=$?
    set -e
    assert_equals "0" "$rc" "the bare invocation runs through the shim"
    assert_contains "$out" "spawns                 2
prefix min             29,002
prefix median          29,502" "the default report is the summary, with exact figures"

    for sub in split cache timing; do
        case "$sub" in
            split) want="written median             24,000" ;;
            cache) want="implied shared block         12,000 tokens" ;;
            timing) want="leader, session cold start       1  (100%)        13,800 tok-equiv" ;;
        esac
        run_measure "$sub" --root "$CORPUS"
        assert_equals "0" "$RC" "$sub exits 0"
        assert_equals "" "$ERR" "$sub writes nothing to stderr"
        assert_contains "$OUT" "$want" "$sub reports its own figure"
    done
}

# --- exit codes --------------------------------------------------------------

# expect_refusal RC MESSAGE ARGS... — the run exits RC, says MESSAGE on stderr,
# and leaves stdout EMPTY, so nothing downstream reads a partial report.
expect_refusal() {
    local want_rc="$1" want_msg="$2"
    shift 2
    run_measure "$@"
    assert_equals "$want_rc" "$RC" "exit $want_rc for: $*"
    assert_contains "$ERR" "$want_msg" "stderr names the cause for: $*"
    assert_equals "" "$OUT" "stdout is empty for: $*"
}

test_unknown_subcommand_exits_two() {
    expect_refusal 2 "invalid choice" bogus-report --root "$CORPUS"
}

test_nothing_to_measure_exits_three() {
    command mkdir -p "$WORKDIR/empty"
    expect_refusal 3 "no subagent transcripts" summary --root "$WORKDIR/empty"
}

# --- the shim's fail-loud contract -------------------------------------------

test_shim_reports_77_without_python() {
    # The shim must exit the reserved 77 sentinel, never 0, when its runtime is
    # missing — reporting nothing beats reporting wrong token accounting.
    #
    # Forcing python3 absent needs BOTH an emptied PATH and BASH_ENV unset:
    # /etc/bash_env re-seeds PATH in every non-interactive bash here, so a
    # PATH-only override silently leaves python3 findable and the test proves
    # nothing (measured — it passed while testing the opposite of its name).
    local runner="$WORKDIR/no-python.sh" out rc
    {
        command printf '#!/usr/bin/env bash\n'
        # Resolve bash BEFORE emptying PATH: the fixture removes python3, not
        # the shell, and an unresolvable interpreter would fail as 127 for a
        # reason that has nothing to do with the sentinel under test.
        command printf '_sh="$(command -v bash)"\n'
        command printf 'export PATH=%s/empty-bin\n' "$WORKDIR"
        command printf 'unset BASH_ENV\n'
        command printf 'exec "$_sh" "$1" summary\n'
    } >"$runner"
    command mkdir -p "$WORKDIR/empty-bin"
    set +e
    out="$(command bash "$runner" "$MEASURE_SH" 2>&1)"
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
        command printf 'exec bash "$1" summary\n'
    } >"$runner"
    set +e
    out="$(command bash "$runner" "$MEASURE_SH" 2>&1)"
    rc=$?
    set -e
    assert_equals "77" "$rc" "a too-old python3 exits the 77 sentinel"
    assert_contains "$out" "older than 3.11" "and names the version, not a guess"
}

test_shim_diagnoses_a_missing_tool_correctly() {
    # A missing .py and a missing python3 both exit 77 but need DIFFERENT
    # messages: "reinstall the plugin" versus "install python". The absent-python
    # test above covers the other direction, that a broken PATH is not blamed on
    # the install (#787).
    local fake="$WORKDIR/fakedir" out rc
    command mkdir -p "$fake"
    command cp "$MEASURE_SH" "$fake/measure-spawn-prefix.sh"
    set +e
    out="$(command bash "$fake/measure-spawn-prefix.sh" 2>&1)"
    rc=$?
    set -e
    assert_equals "77" "$rc" "a missing .py exits the 77 sentinel"
    assert_contains "$out" "plugin install is incomplete" \
        "and diagnoses the install, not the runtime"
}

run_test test_end_to_end_reports "END TO END: transcripts on disk become the four reports"
run_test test_unknown_subcommand_exits_two "An unknown subcommand exits 2"
run_test test_nothing_to_measure_exits_three "A root with no spawn exits 3"
run_test test_shim_reports_77_without_python "The shim exits 77 when python3 is absent"
run_test test_shim_reports_77_on_old_python "The shim exits 77 when python3 is too old"
run_test test_shim_diagnoses_a_missing_tool_correctly "The shim diagnoses a missing .py distinctly"

generate_report
