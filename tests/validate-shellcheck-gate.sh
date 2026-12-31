#!/usr/bin/env bash
# Behavior of tests/lint-shellcheck.sh when it checks several files at once
# (#1876). Runs the real gate in a small copy of the tree, with a stub
# `shellcheck` whose result depends on the name of the file it is given. That
# makes the failures a real shellcheck rarely has (a crash, a worker that dies)
# repeatable, and needs no shellcheck on the host.
#
# The skip sentinel and the run against the real tree are covered by
# tests/validate-lint-gates.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "Shellcheck gate: several files at once (#1876)"

WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

# plant_stub <name> — an executable stub in $TREE/stub, first on the gate's PATH,
# with its text on stdin.
plant_stub() {
    command cat >"$TREE/stub/$1"
    command chmod +x "$TREE/stub/$1"
}

# new_tree <script names...> — a fresh tree in $TREE holding the real gate, its
# libraries, and the named scripts under plugins/.
TREE=""
new_tree() {
    local name
    TREE="$(command mktemp -d "$WORKDIR/tree.XXXXXX")"
    command mkdir -p "$TREE/plugins" "$TREE/bin" "$TREE/tests/lib" "$TREE/stub" "$TREE/live"
    command cp "$SCRIPT_DIR/lint-shellcheck.sh" "$TREE/tests/"
    command cp "$SCRIPT_DIR/lib/harness.sh" "$SCRIPT_DIR/lib/hermetic-env.sh" \
        "$SCRIPT_DIR/lib/narrow.sh" "$TREE/tests/lib/"
    for name in "$@"; do
        command printf ':\n' >"$TREE/plugins/$name"
    done
    # The last argument is the file. Each run logs it, all its arguments, and how
    # many runs are live.
    plant_stub shellcheck <<'STUB'
#!/bin/sh
for file in "$@"; do :; done
name="${file##*/}"
: >"$STUB_TREE/live/$$"
ls "$STUB_TREE/live" | wc -l >>"$STUB_TREE/live-counts"
echo "$name" >>"$STUB_TREE/checked"
echo "$*" >>"$STUB_TREE/arguments"
case "$name" in
    *pair*)
        # Wait (at most 10 s) until a second run has started.
        i=0
        while [ "$(wc -l <"$STUB_TREE/checked")" -lt 2 ] && [ "$i" -lt 100 ]; do
            sleep 0.1
            i=$((i + 1))
        done
        ;;
    *slow*) sleep 0.4 ;;
esac
rm -f "$STUB_TREE/live/$$"
case "$name" in
    *finding*)
        echo "In $file line 1: SC9999 stub finding in $name"
        exit 1
        ;;
    *crash*) kill -SEGV "$$" ;;
    *lostworker*) kill -KILL "$PPID" ;;
esac
exit 0
STUB
}

# run_gate [changed-files list] — runs the gate in $TREE; sets OUT and RC.
OUT=""
RC=0
run_gate() {
    local scope="-uPREPUSH_CHANGED_FILES"
    [ "$#" -eq 0 ] || scope="PREPUSH_CHANGED_FILES=$1"
    RC=0
    OUT="$(command env -uBASH_ENV "$scope" STUB_TREE="$TREE" PATH="$TREE/stub:$PATH" \
        bash "$TREE/tests/lint-shellcheck.sh" 2>&1)" || RC=$?
}

# result_of <script name> — PASS or FAIL as the gate printed it for that file.
result_of() {
    command printf '%s\n' "$OUT" | command sed -n "s|^  plugins/$1: .*\\(PASS\\).*|\\1|p; s|^  plugins/$1: .*\\(FAIL\\).*|\\1|p"
}

test_clean_tree_passes() {
    new_tree a.sh "b with space.sh" c.sh
    run_gate
    assert_equals "0" "$RC" "a clean tree passes"
    assert_equals "PASS" "$(result_of 'b with space.sh')" "a path with a space is checked as one file"
    # Three planted scripts, plus the gate and its three libraries.
    assert_equals "7" "$(command wc -l <"$TREE/checked" | command tr -d ' ')" "every script is checked once"
    assert_equals "7" "$(command grep -c '^--severity=warning /' "$TREE/arguments")" "each at --severity=warning"
}

test_finding_fails() {
    new_tree a.sh b-finding.sh c.sh d-finding.sh
    run_gate
    assert_equals "1" "$RC" "a finding fails the gate"
    assert_equals "FAIL" "$(result_of b-finding.sh)" "the file with the finding fails"
    assert_equals "PASS" "$(result_of c.sh)" "its neighbour still passes"
    assert_contains "$OUT" "must pass for plugins/b-finding.sh" "the failure names its file"
    assert_contains "$OUT" "SC9999 stub finding in b-finding.sh" "shellcheck's output is shown"
    assert_contains "$OUT" "SC9999 stub finding in d-finding.sh" "so is a second file's"
}

test_crash_fails() {
    new_tree a.sh b-crash.sh c.sh
    run_gate
    assert_equals "1" "$RC" "a crash fails the gate"
    assert_equals "FAIL" "$(result_of b-crash.sh)" "the file it crashed on fails"
    assert_equals "PASS" "$(result_of c.sh)" "the other files are still reported"
}

test_cannot_start_fails() {
    local block
    new_tree a.sh
    # A bad interpreter line would not do: the shell then goes on along PATH
    # and may find a real one.
    plant_stub shellcheck <<'STUB'
#!/bin/sh
exec /no/such/shellcheck "$@"
STUB
    run_gate
    assert_equals "1" "$RC" "a shellcheck that cannot start fails the gate"
    assert_equals "FAIL" "$(result_of a.sh)" "each file fails"
    # Only a.sh's own block: every file after it fails the same way.
    block="${OUT#*must pass for plugins/a.sh}"
    assert_contains "${block%%: shellcheck --severity=warning ...*}" "/no/such/shellcheck" \
        "its error output is shown under the file"
    assert_not_contains "$OUT" "GATE DID NOT RUN" "it is a failure, not a skip"
}

# The worker dies before it records a status, so nothing says the file failed.
test_lost_worker_fails() {
    new_tree a.sh b-lostworker.sh
    run_gate
    assert_equals "1" "$RC" "a lost worker fails the gate"
    assert_equals "FAIL" "$(result_of b-lostworker.sh)" "its file fails"
    assert_contains "$OUT" "no exit status recorded" "the failure says why"
}

test_xargs_failure_fails() {
    new_tree a.sh
    plant_stub xargs <<'STUB'
#!/bin/sh
exit 1
STUB
    run_gate
    assert_equals "1" "$RC" "an xargs that runs nothing fails the gate"
    assert_equals "FAIL" "$(result_of a.sh)" "the unchecked file fails"
    assert_contains "$OUT" "lint-shellcheck.sh: xargs exited 1" "the output says xargs failed"
}

test_results_are_removed() {
    new_tree a-finding.sh
    plant_stub mktemp <<'STUB'
#!/bin/sh
mkdir "$STUB_TREE/results" && echo "$STUB_TREE/results" | tee "$STUB_TREE/results-made"
STUB
    run_gate
    assert_equals "FAIL" "$(result_of a-finding.sh)" "the run used its results directory"
    assert_file_exists "$TREE/results-made" "the gate made that directory with mktemp"
    assert_true "[ ! -e '$TREE/results' ]" "and removed it, though the run failed"
}

test_order_is_the_list_order() {
    local first want got
    # The first two finish last.
    new_tree a-slow.sh b-slow-finding.sh c.sh d-finding.sh e.sh
    run_gate
    first="$OUT"
    want="a-slow.sh b-slow-finding.sh c.sh d-finding.sh e.sh"
    got="$(command printf '%s\n' "$OUT" | command sed -n 's|^  plugins/\([^:]*\): .*|\1|p' | command tr '\n' ' ')"
    assert_equals "$want" "${got% }" "results are in list order, not finishing order"
    run_gate
    assert_equals "$first" "$OUT" "a second run prints the same output"
}

test_runs_several_up_to_the_cap() {
    local cap peak
    new_tree a-pair-slow.sh b-pair-slow.sh c-slow.sh d-slow.sh e-slow.sh f-slow.sh g-slow.sh h-slow.sh
    cap="$(command sed -n 's/^MAX_PROCS=\([0-9][0-9]*\)$/\1/p' "$TREE/tests/lint-shellcheck.sh")"
    assert_not_empty "$cap" "the gate declares its cap"
    run_gate
    peak="$(command sort -n "$TREE/live-counts" | command tail -1 | command tr -d ' ')"
    assert_equals "0" "$RC" "the run passes"
    assert_true "[ '$peak' -ge 2 ]" "files are checked at the same time (peak $peak)"
    assert_true "[ '$peak' -le '$cap' ]" "never more than $cap at once (peak $peak)"
}

test_narrowed_run_checks_only_changed() {
    new_tree a.sh b.sh c-finding.sh
    command printf 'plugins/b.sh\nREADME.md\n' >"$TREE/changed"
    run_gate "$TREE/changed"
    assert_equals "0" "$RC" "an unchanged file's finding is out of scope"
    assert_equals "b.sh" "$(command cat "$TREE/checked")" "only the changed script is checked"

    command printf 'README.md\n' >"$TREE/changed"
    command rm -f "$TREE/checked"
    run_gate "$TREE/changed"
    assert_equals "0" "$RC" "a push with no changed script passes"
    assert_true "[ ! -e '$TREE/checked' ]" "and starts no shellcheck"
}

run_test test_clean_tree_passes "a clean tree passes and every file is checked"
run_test test_finding_fails "a finding in one file fails the gate and is shown"
run_test test_crash_fails "a shellcheck that crashes fails its file"
run_test test_cannot_start_fails "a shellcheck that cannot start fails the gate"
run_test test_lost_worker_fails "a file with no recorded status fails"
run_test test_xargs_failure_fails "an xargs that runs nothing fails the gate"
run_test test_results_are_removed "a failing run removes its results directory"
run_test test_order_is_the_list_order "output is in list order on every run"
run_test test_runs_several_up_to_the_cap "several files run at once, up to the cap"
run_test test_narrowed_run_checks_only_changed "a narrowed run checks only the changed scripts"

generate_report
