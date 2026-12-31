# shellcheck shell=bash
# Usage: malformed invocations are exit 2.
#
# Sourced, not executed: dispatched by tests/validate-ci-full-run.sh, which
# defines $CFR and sources tests/lib/ci-full-run-sandbox.sh first.

test_usage_errors_exit_2() {
    local rc
    for args in "" "7" "7 --head abc" "7 --head $SHA_A --bogus" "x --head $SHA_A" "7 --head $SHA_A --interval -1" "7 --head $SHA_A --rerun-wait x" "7 --head $SHA_A --head-wait x" "7 --head $SHA_A --dispatch-wait 5"; do
        rc=0
        # shellcheck disable=SC2086  # deliberate word splitting of the case
        "$CFR" $args --workflow ci.yml >/dev/null 2>&1 || rc=$?
        assert_exit 2 "$rc" "usage error: '$args'"
    done
    rc=0
    "$CFR" 7 --head "" --workflow ci.yml >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "an EMPTY --head is a failed substitution, never an unpinned run"
    local name out
    for name in 'x;id;.yml' '../x.yml' '-x.yml' 'a b.yml' 'Full CI' ci.txt; do
        rc=0
        out="$("$CFR" 7 --head "$SHA_A" --workflow "$name" 2>&1)" || rc=$?
        assert_exit 2 "$rc" "refused workflow name: '$name'"
        assert_contains "$out" "the workflow must" "and says why: '$name'"
    done
    for name in --base --workflow; do
        rc=0
        "$CFR" 7 --head "$SHA_A" "$name" "" >/dev/null 2>&1 || rc=$?
        assert_exit 2 "$rc" "an empty $name"
    done
    rc=0
    "$CFR" 7 --head "$SHA_A" --base --output=x >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "a git option passed as --base"
    rc=0
    "$CFR" 7 --head "$SHA_A" --base main --workflow ci.yml >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "--base with --workflow"
    rc=0
    out="$("$CFR" 7 --head "$SHA_A" 2>&1)" || rc=$?
    assert_exit 2 "$rc" "neither --base nor --workflow: never a silent ci.yml"
    assert_contains "$out" "pass --base" "and says what is missing"
}
