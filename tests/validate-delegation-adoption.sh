#!/usr/bin/env bash
# delegation-adoption CLI contract gate (issues #797, #1414).
#
# WHAT LIVES HERE: what only a real process can show. Exit codes, which stream a
# message lands on, the shim's runtime refusals, and one end-to-end path from
# transcripts on disk to exact report lines.
#
# WHAT DOES NOT: how a spawn is classified, what counts as an anchor, how an
# opportunity is sized, and how odd transcripts are read. Those are
# function-level cases in tests/python/test_delegation_adoption.py and
# test_transcript_records.py. Add a case there unless it needs a process.
#
# THE EXIT CODE THAT MATTERS MOST IS 3. The tool's headline result on the real
# corpus is a zero (docs/verification/delegation-recall-tally-785.md), so an
# absent measurement that exited 0 would read as that finding (#538/#571).
#
# Pure bash + coreutils via the `command` builtin; python3 for the tool itself.
# bash-3.2 clean. Uses the shared harness assertions.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

ADOPTION_PY="$REPO_ROOT/plugins/workflow/scripts/delegation-adoption.py"
ADOPTION_SH="$REPO_ROOT/plugins/workflow/scripts/delegation-adoption.sh"

# PHYSICAL path: macOS $TMPDIR is under /var, a symlink to /private/var, so
# `mktemp -d` returns /var/... while realpath-based code resolves the same dir to
# /private/var/... Any prefix match between the two spellings fails (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

test_suite "delegation-adoption CLI contract (#797, #1414)"

# Python-3.11+ only BY DESIGN (it parses JSONL; there is no bash fallback). With
# no such runtime the whole gate reports the reserved 77 sentinel rather than
# passing vacuously — a silent skip is indistinguishable from a pass (CLAUDE.md).
if ! command -v python3 >/dev/null 2>&1 ||
    ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    command printf '%s\n' \
        "delegation-adoption gate: no python3 >= 3.11 — gate DID NOT RUN." >&2
    exit 77
fi

# run_adoption [ARGS...] — stdout into OUT, stderr into ERR, status into RC.
# Globals rather than a subshell, so assertions land in the caller's shell.
run_adoption() {
    set +e
    OUT="$(python3 "$ADOPTION_PY" "$@" 2>"$WORKDIR/stderr")"
    RC=$?
    set -e
    ERR="$(command cat "$WORKDIR/stderr")"
}

# --- the corpus --------------------------------------------------------------
#
# One main session, one harness spawn and one direct spawn: 1/1, because a
# classifier stuck on either answer would still match a lopsided corpus.
CORPUS="$WORKDIR/corpus"
command mkdir -p "$CORPUS/proj/sess/subagents/workflows/wf_abc"
command printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"%s"}]}}\n' \
    "$(command printf 'z%.0s' $(command seq 1 100000))" >"$CORPUS/proj/session.jsonl"
command printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Found it at plugins/workflow/scripts/config.sh:41"}]}}\n' \
    >"$CORPUS/proj/sess/subagents/agent-d1.jsonl"
command printf '{"agentType":"general-purpose"}\n' >"$CORPUS/proj/sess/subagents/agent-d1.meta.json"
command printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"harness finding"}]}}\n' \
    >"$CORPUS/proj/sess/subagents/workflows/wf_abc/agent-h1.jsonl"
command printf '{"agentType":"dev-core:code-reviewer"}\n' \
    >"$CORPUS/proj/sess/subagents/workflows/wf_abc/agent-h1.meta.json"

# --- end to end --------------------------------------------------------------

test_end_to_end_reports() {
    # Through the shim, so its exec and argument pass-through are covered too.
    # No subcommand: adoption is the default.
    local out rc
    set +e
    out="$(command bash "$ADOPTION_SH" --root "$CORPUS" 2>&1)"
    rc=$?
    set -e
    assert_equals "0" "$rc" "the bare invocation runs through the shim"
    assert_contains "$out" "spawns total           2
  harness (workflow.js) 1
  direct  (Agent tool)  1" "the default report splits the two kinds"

    run_adoption opportunities --root "$CORPUS"
    assert_equals "0" "$RC" "opportunities exits 0"
    assert_equals "" "$ERR" "opportunities writes nothing to stderr"
    assert_contains "$OUT" "clearing break-even  1 (100%)" "and sizes the inline result"

    run_adoption ac5 --root "$CORPUS"
    assert_equals "0" "$RC" "ac5 exits 0"
    assert_equals "" "$ERR" "ac5 writes nothing to stderr"
    assert_contains "$OUT" "general-purpose                          12      yes" \
        "and scores the direct spawn's return value"
}

# --- exit codes --------------------------------------------------------------

# expect_refusal RC MESSAGE ARGS... — the run exits RC, says MESSAGE on stderr,
# and leaves stdout EMPTY, so nothing downstream reads a partial report.
expect_refusal() {
    local want_rc="$1" want_msg="$2"
    shift 2
    run_adoption "$@"
    assert_equals "$want_rc" "$RC" "exit $want_rc for: $*"
    assert_contains "$ERR" "$want_msg" "stderr names the cause for: $*"
    assert_equals "" "$OUT" "stdout is empty for: $*"
}

test_unknown_subcommand_exits_two() {
    expect_refusal 2 "invalid choice" bogus --root "$CORPUS"
}

test_empty_corpus_exits_three() {
    command mkdir -p "$WORKDIR/empty"
    expect_refusal 3 "ABSENT measurement, not a measured zero" adoption --root "$WORKDIR/empty"
}

# --- the shim ----------------------------------------------------------------

test_shim_reports_77_without_python() {
    # Forcing python3 absent needs BOTH an emptied PATH and BASH_ENV unset:
    # /etc/bash_env re-seeds PATH in every non-interactive bash here, so a
    # PATH-only override silently leaves python3 findable and the test proves
    # nothing (measured on the sibling gate — it passed while testing the
    # opposite of its name).
    local runner="$WORKDIR/no-python.sh" out rc
    {
        command printf '#!/usr/bin/env bash\n'
        # Resolve bash BEFORE emptying PATH: the fixture removes python3, not
        # the shell, and an unresolvable interpreter would fail as 127 for a
        # reason unrelated to the sentinel under test.
        command printf '_sh="$(command -v bash)"\n'
        command printf 'export PATH=%s/empty-bin\n' "$WORKDIR"
        command printf 'unset BASH_ENV\n'
        command printf 'exec "$_sh" "$1" adoption\n'
    } >"$runner"
    command mkdir -p "$WORKDIR/empty-bin"
    set +e
    out="$(command bash "$runner" "$ADOPTION_SH" 2>&1)"
    rc=$?
    set -e
    assert_equals "77" "$rc" "an absent python3 exits the 77 sentinel"
    assert_contains "$out" "python3 not found" "and names the real cause"
}

test_shim_reports_77_on_old_python() {
    # A PRESENT but too-old interpreter is a different branch from an absent
    # one, and the absent-python test cannot reach it.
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
        command printf 'exec bash "$1" adoption\n'
    } >"$runner"
    set +e
    out="$(command bash "$runner" "$ADOPTION_SH" 2>&1)"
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
    command cp "$ADOPTION_SH" "$fake/delegation-adoption.sh"
    set +e
    out="$(command bash "$fake/delegation-adoption.sh" 2>&1)"
    rc=$?
    set -e
    assert_equals "77" "$rc" "a missing .py exits the 77 sentinel"
    assert_contains "$out" "plugin install is incomplete" \
        "and diagnoses the install, not the runtime"
}

run_test test_end_to_end_reports "END TO END: transcripts on disk become the three reports"
run_test test_unknown_subcommand_exits_two "An unknown subcommand exits 2"
run_test test_empty_corpus_exits_three "An empty corpus exits 3, not a measured zero"
run_test test_shim_reports_77_without_python "The shim exits 77 when python3 is absent"
run_test test_shim_reports_77_on_old_python "The shim exits 77 when python3 is too old"
run_test test_shim_diagnoses_a_missing_tool_correctly "The shim diagnoses a missing .py distinctly"

generate_report
