#!/usr/bin/env bash
# Python test-harness pins (#1409): bin/python-test-pin.sh is the one reader of
# tests/requirements.txt (pytest, pytest-cov) and the repo-baseline slice's uv
# pin. Pins (1) it resolves every name to an exact X.Y.Z, (2) it FAILS LOUD on a
# missing file, a missing/duplicated pin, a range, or an unknown name — an empty
# answer would degrade CI to a floating install — and (3) this repo's pytest pin
# equals the repo-baseline python slice's, since both are the same standard.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "Python test-harness pins"

PIN="$REPO_ROOT/bin/python-test-pin.sh"
SLICE_REQS="$REPO_ROOT/plugins/dev-core/skills/repo-baseline/templates/python/requirements.txt"

WORKDIR="$(command mktemp -d)"
trap 'command rm -rf "$WORKDIR"' EXIT

PIN_RC=0
PIN_OUT=""
pin() {
    PIN_RC=0
    PIN_OUT="$(bash "$PIN" "$@" 2>&1)" || PIN_RC=$?
}

test_resolves_every_name() {
    local name
    for name in pytest pytest-cov uv; do
        pin "$name"
        assert_equals "0" "$PIN_RC" "$name resolves"
        assert_true "command printf '%s\n' '$PIN_OUT' | command grep -Ex '[0-9]+\.[0-9]+\.[0-9]+' >/dev/null" \
            "$name is a bare exact X.Y.Z (got '$PIN_OUT')"
    done
}

test_pytest_does_not_match_pytest_cov() {
    local f="$WORKDIR/only-cov.txt"
    command printf 'pytest-cov==7.1.0\n' >"$f"
    pin pytest "$f"
    assert_equals "1" "$PIN_RC" "a file with only pytest-cov has NO pytest pin"
}

test_fails_loud() {
    local f="$WORKDIR/bad.txt"
    pin pytest "$WORKDIR/missing.txt"
    assert_equals "1" "$PIN_RC" "a missing file fails"
    command printf 'pytest>=9.0\n' >"$f"
    pin pytest "$f"
    assert_equals "1" "$PIN_RC" "a range (no ==) is no pin"
    command printf 'pytest==9.2\n' >"$f"
    pin pytest "$f"
    assert_equals "1" "$PIN_RC" "a non-X.Y.Z pin fails"
    assert_contains "$PIN_OUT" "not an exact X.Y.Z" "and says why"
    command printf 'pytest==9.2.0,<10\n' >"$f"
    pin pytest "$f"
    assert_equals "1" "$PIN_RC" "a compound specifier fails"
    command printf 'pytest==9.2.0\npytest==9.3.0\n' >"$f"
    pin pytest "$f"
    assert_equals "1" "$PIN_RC" "a duplicated pin fails"
    command printf 'required-version = ">=0.13"\n' >"$f"
    pin uv "$f"
    assert_equals "1" "$PIN_RC" "a uv range fails"
    pin nose
    assert_equals "1" "$PIN_RC" "an unknown name fails"
    pin
    assert_equals "1" "$PIN_RC" "no name fails"
}

test_parses_quoted_uv_pin() {
    local f="$WORKDIR/uv.toml"
    command printf 'required-version = "==0.13.10"\n' >"$f"
    pin uv "$f"
    assert_equals "0.13.10" "$PIN_OUT" "the uv.toml quoted form parses"
}

test_pytest_equals_repo_baseline_slice() {
    local ours slice
    pin pytest
    ours="$PIN_OUT"
    pin pytest "$SLICE_REQS"
    slice="$PIN_OUT"
    assert_equals "0" "$PIN_RC" "the repo-baseline slice's pytest pin resolves"
    assert_equals "$slice" "$ours" \
        "tests/requirements.txt pytest equals the repo-baseline slice's (same standard)"
}

run_test test_resolves_every_name "pytest, pytest-cov and uv resolve to exact pins"
run_test test_pytest_does_not_match_pytest_cov "the pytest pin is not satisfied by pytest-cov"
run_test test_fails_loud "missing, range, malformed, duplicated and unknown pins fail"
run_test test_parses_quoted_uv_pin "a quoted uv required-version parses"
run_test test_pytest_equals_repo_baseline_slice "pytest pin equals the repo-baseline slice"

generate_report
