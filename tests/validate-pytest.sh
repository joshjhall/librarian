#!/usr/bin/env bash
# Python unit-test gate (#1409): runs tests/python/ through bin/run-pytest.sh.
#
# Verdicts:
#   pass   pytest exit 0 AND at least one test PASSED — an all-skipped run also
#          exits 0, and would assert nothing
#   FAIL   any non-zero pytest exit, INCLUDING 5 (no tests collected): an empty
#          collection is the vacuous-green shape (#538/#571), never a pass
#   SKIP   exit 77 only when no runner resolved (no uv, no python3>=3.11 with
#          pytest). LIBRARIAN_PYTEST_REQUIRED=1 (set in CI) turns that into a FAIL
#          inside the runner, so CI cannot go green with the gate inert.
#
# The runner's resolution rules are pinned here too, against a stub PATH: no
# runner -> 77, REQUIRED -> fail, a hanging uv probe is bounded, and an empty
# test dir fails on exit 5.
#
# Always-run on narrowed pushes (tests/lib/narrow.sh): test modules load tools
# that import their siblings, which a text match of changed paths cannot follow.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "Python unit tests (pytest)"

RUNNER="$REPO_ROOT/bin/run-pytest.sh"
REAL_BASH="$(command -v bash)"

# Duplicated from the runner on purpose: importing it would make the
# sentinel assertions tautological.
SKIP_EXIT_CODE=77

WORKDIR="$(command mktemp -d)"
trap 'command rm -rf "$WORKDIR"' EXIT

# --- stub-PATH plumbing (pattern from tests/validate-lint-gates.sh) ----------

# stub_dir <outvar> — a dir whose bin/ becomes the ENTIRE PATH, holding only the
# tools the runner itself needs, so no case can reach a real uv/python3.
# sleep/kill/mktemp/rm are load-bearing: bin/bounded-run.sh's watchdog needs them.
stub_dir() {
    local __out="$1" dir tool src
    dir="$(command mktemp -d "$WORKDIR/stub.XXXXXX")" || return 1
    command mkdir -p "$dir/bin"
    for tool in bash env cat printf grep mktemp rm dirname sleep kill; do
        src="$(command -v "$tool" 2>/dev/null)" || continue
        command ln -sf "$src" "$dir/bin/$tool"
    done
    printf -v "$__out" '%s' "$dir"
}

# plant <dir> <name> <body> — an executable stub at <dir>/bin/<name>.
plant() {
    command printf '#!/usr/bin/env bash\n%s\n' "$3" >"$1/bin/$2"
    command chmod +x "$1/bin/$2"
}

RUN_RC=0
RUN_OUT=""

# run_stubbed <dir> [VAR=val...] — the REAL runner with PATH pinned to the stub.
run_stubbed() {
    local dir="$1"
    shift
    RUN_RC=0
    RUN_OUT="$(/usr/bin/env -uBASH_ENV -uLIBRARIAN_PYTEST_REQUIRED \
        HOME="$dir" PATH="$dir/bin" "$@" \
        "$REAL_BASH" "$RUNNER" 2>&1)" || RUN_RC=$?
}

test_no_runner_exits_77() {
    local sb
    stub_dir sb
    run_stubbed "$sb"
    assert_equals "$SKIP_EXIT_CODE" "$RUN_RC" "no uv and no python3 -> the 77 sentinel"
    assert_contains "$RUN_OUT" "no runner" "the skip names its cause"
}

test_required_turns_skip_into_failure() {
    local sb
    stub_dir sb
    run_stubbed "$sb" LIBRARIAN_PYTEST_REQUIRED=1
    assert_equals "1" "$RUN_RC" "REQUIRED=1 with no runner fails (CI cannot go green inert)"
    assert_contains "$RUN_OUT" "FAILURE" "the failure says why"
}

test_failing_uv_probe_falls_through() {
    local sb
    stub_dir sb
    plant "$sb" uv 'exit 1'
    run_stubbed "$sb"
    assert_equals "$SKIP_EXIT_CODE" "$RUN_RC" "a uv whose probe fails (offline, cold cache) skips, not hard-fails"
}

test_python3_without_pytest_is_no_runner() {
    local sb
    stub_dir sb
    plant "$sb" python3 'exit 1'
    run_stubbed "$sb"
    assert_equals "$SKIP_EXIT_CODE" "$RUN_RC" "python3 lacking pytest (or <3.11) is not a runner"
}

test_hanging_uv_probe_is_bounded() {
    local sb start elapsed
    stub_dir sb
    # exec, so the watchdog's kill lands on the sleep itself, not an orphan's parent.
    plant "$sb" uv 'exec sleep 30'
    start="$(command date +%s)"
    run_stubbed "$sb" UV_PROBE_TIMEOUT=1
    elapsed=$(($(command date +%s) - start))
    assert_equals "$SKIP_EXIT_CODE" "$RUN_RC" "a stalled uv probe degrades to the skip"
    assert_contains "$RUN_OUT" "exceeded UV_PROBE_TIMEOUT=1s" \
        "the message names the probe timeout, not just 'no runner'"
    assert_true "[ $elapsed -lt 15 ]" "the probe was bounded (took ${elapsed}s, stub sleeps 30s)"
}

# A REAL python3 >= 3.11 cut off from site-packages (-I -S), so pytest is NOT
# importable. The stub above exits 1 unconditionally and so could not catch a
# probe that passes without importing anything; this one can (#1409 review).
test_real_python3_without_pytest_is_no_runner() {
    local sb real
    real="$(command -v python3 2>/dev/null)" || {
        skip_test "no python3 on this host"
        return 0
    }
    if ! "$real" -c 'import sys; sys.exit(sys.version_info < (3, 11))'; then
        skip_test "python3 is older than 3.11"
        return 0
    fi
    stub_dir sb
    plant "$sb" python3 "exec '$real' -I -S \"\$@\""
    run_stubbed "$sb"
    assert_equals "$SKIP_EXIT_CODE" "$RUN_RC" \
        "python3>=3.11 with no importable pytest is not a runner (the probe imports it)"
}

# --- the real run ------------------------------------------------------------

REAL_RC=0
REAL_OUT="$("$RUNNER" 2>&1)" || REAL_RC=$?

test_real_run_passes() {
    assert_equals "0" "$REAL_RC" "pytest exits 0 over tests/python"
    if [ "$REAL_RC" -ne 0 ]; then
        command printf '%s\n' "$REAL_OUT" | command tail -40
    fi
    # Non-vacuity: exit 0 also covers an all-SKIPPED run.
    assert_true "command printf '%s\n' \"\$REAL_OUT\" | command grep -E '(^|[^0-9])[1-9][0-9]* passed' >/dev/null" \
        "at least one test PASSED (an all-skipped run asserts nothing)"
}

test_empty_collection_fails() {
    local empty="$WORKDIR/empty-tests" rc=0 out
    command mkdir -p "$empty"
    out="$(PYTEST_TEST_DIR="$empty" "$RUNNER" 2>&1)" || rc=$?
    assert_equals "5" "$rc" "an empty test dir surfaces pytest's exit 5"
    assert_contains "$out" "NO TESTS COLLECTED" "and names it a failure"
}

run_test test_no_runner_exits_77 "no runner resolves -> exit 77"
run_test test_required_turns_skip_into_failure "LIBRARIAN_PYTEST_REQUIRED=1 makes a skip fail"
run_test test_failing_uv_probe_falls_through "a failing uv probe falls through to the skip"
run_test test_python3_without_pytest_is_no_runner "python3 without pytest is not a runner"
run_test test_hanging_uv_probe_is_bounded "a hanging uv probe is bounded"
run_test test_real_python3_without_pytest_is_no_runner "a real python3 without pytest is not a runner"

if [ "$REAL_RC" -eq "$SKIP_EXIT_CODE" ]; then
    skip_test "GATE DID NOT RUN — no pytest runner (install uv, or pytest under python3>=3.11)"
    generate_report
    return "$SKIP_EXIT_CODE" 2>/dev/null || exit "$SKIP_EXIT_CODE"
fi

run_test test_real_run_passes "tests/python passes with at least one passing test"
run_test test_empty_collection_fails "an empty collection is a failure (exit 5)"

generate_report
