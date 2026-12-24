# shellcheck shell=bash
# Plan-lens sizing scanner: a missing or failing part exits non-zero, plus the usage contract (#1308).
#
# Sourced, not executed: dispatched by tests/validate-plan-lens.sh, which
# sources tests/lib/plan-lens-sandbox.sh (run_plan and friends) first.

# --- fail loud, never a silent "no findings" ---------------------------------
# The #538/#571 sentinel discipline. A scanner that cannot reach its LOC engine
# must exit non-zero: a clean exit 0 with no rows is indistinguishable from a
# clean repo, which is how a gate sits inert unnoticed. (The PLANNER's tolerance
# is separate and lives in plan-sizing.md — it catches this and proceeds.)
test_plan_lens_fails_loud_without_engine() {
    local iso="$WORKDIR/isolated" rc=0
    command mkdir -p "$iso"
    setup_near_budget

    # BOTH RUNTIMES, and the pairing is the point. Copying only plan-lens.sh
    # leaves the shim with no sibling .py to exec, so it silently falls through
    # to the bash body and the PYTHON fail-loud arm — the one that actually runs
    # in production, since the shim prefers python3>=3.11 — is never exercised.
    # That is the [[self-skipping-test-hides-the-risky-branch]] shape: the test
    # passes while covering only the arm that does not run.
    command cp "$PLAN_SH" "${PLAN_SH%/*}/int-env.sh" "$iso/"
    rc=0
    PLAN_LENS_FORCE_BASH=1 command bash "$iso/plan-lens.sh" "$PLAN_LIST" >/dev/null 2>&1 || rc=$?
    assert_equals "2" "$rc" \
        "bash fallback: with no sibling sizing engine the scanner exits 2, NOT 0-with-no-findings"

    if [ "$HAVE_PY" = "1" ]; then
        command cp "$PLAN_PY" "$iso/"
        rc=0
        command python3 "$iso/plan-lens.py" "$PLAN_LIST" >/dev/null 2>&1 || rc=$?
        assert_equals "2" "$rc" \
            "python primary: with no sibling sizing engine the scanner exits 2, NOT 0-with-no-findings"

        # And through the SHIM, which is how a caller actually reaches it: with
        # both files present the shim exec's python, so this pins the real path.
        rc=0
        command bash "$iso/plan-lens.sh" "$PLAN_LIST" >/dev/null 2>&1 || rc=$?
        assert_equals "2" "$rc" \
            "via the shim (python primary selected): the scanner still exits 2"
    fi
}

test_plan_lens_usage_contract() {
    local rc=0 empty="$WORKDIR/empty-plan.txt" out
    : >"$empty"

    # BOTH RUNTIMES. A bare `bash "$PLAN_SH"` is exec'd straight to the python
    # primary by the shim whenever a python3>=3.11 is present, so without the
    # FORCE_BASH arm the bash body's own usage handling is never reached — the
    # same asymmetry the fail-loud case had. The CLI contract is what
    # validate-python-ports.sh keys the whole corpus on, so it must hold in each
    # impl independently, not merely in whichever one the shim happened to pick.
    rc=0
    PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "plan-lens (bash): no argument exits 1"

    rc=0
    PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$WORKDIR/does-not-exist.txt" >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "plan-lens (bash): a missing file list exits 1"

    rc=0
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$empty" 2>&1)" || rc=$?
    assert_equals "0" "$rc" "plan-lens (bash): an empty file list exits 0"
    assert_equals "" "$out" "plan-lens (bash): an empty file list emits nothing"

    if [ "$HAVE_PY" = "1" ]; then
        rc=0
        command python3 "$PLAN_PY" >/dev/null 2>&1 || rc=$?
        assert_equals "1" "$rc" "plan-lens (python): no argument exits 1"

        rc=0
        command python3 "$PLAN_PY" "$WORKDIR/does-not-exist.txt" >/dev/null 2>&1 || rc=$?
        assert_equals "1" "$rc" "plan-lens (python): a missing file list exits 1"

        rc=0
        out="$(command python3 "$PLAN_PY" "$empty" 2>&1)" || rc=$?
        assert_equals "0" "$rc" "plan-lens (python): an empty file list exits 0"
        assert_equals "" "$out" "plan-lens (python): an empty file list emits nothing"
    fi
}

# plan-lens.sh sources int_env from a sibling fragment (#1661). Without it the scan
# must refuse (exit 2, no row). The intact copy is the control.
test_plan_lens_missing_fragment_fails_loud() {
    local iso="$WORKDIR/iso-no-fragment" rc=0 out src="${PLAN_SH%/*}"
    command mkdir -p "$iso"
    setup_over_threshold
    command cp "$PLAN_SH" "$src/sizing.sh" "$src/loc-attributes-awk.sh" "$src/int-env.sh" "$iso/"
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$iso/plan-lens.sh" "$LIST" 2>/dev/null)" || rc=$?
    assert_equals "0" "$rc" "control: the copied script runs with its fragment beside it"
    assert_contains "$out" "file-length" "control: and it sizes the file"

    command rm "${iso:?}/int-env.sh"
    rc=0
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$iso/plan-lens.sh" "$LIST" 2>"$iso/err")" || rc=$?
    assert_equals "2" "$rc" "a missing int-env.sh exits 2"
    assert_equals "" "$out" "a missing int-env.sh prints no row"
    assert_contains "$(command cat "$iso/err")" "plan-lens: cannot load $iso/int-env.sh" "the error names the fragment"
}

# An engine that is PRESENT but FAILS is distinct from an absent one (pinned by
# test_plan_lens_fails_loud_without_engine). plan-lens.sh now captures the
# engine's output; a failed run must exit 2 with no rows in BOTH runtimes, never
# an empty scan at exit 0.
test_plan_lens_fails_loud_when_engine_fails() {
    local iso="$WORKDIR/iso-failing" rc=0 out
    command mkdir -p "$iso"
    setup_near_budget
    command cp "$PLAN_SH" "${PLAN_SH%/*}/int-env.sh" "$iso/"
    command printf '#!/usr/bin/env bash\necho "stub engine failure" >&2\nexit 3\n' >"$iso/sizing.sh"
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$iso/plan-lens.sh" "$PLAN_LIST" 2>/dev/null)" || rc=$?
    assert_equals "2" "$rc" "bash: a failing engine exits 2"
    assert_equals "" "$out" "bash: a failing engine emits no rows"
    if [ "$HAVE_PY" = "1" ]; then
        command cp "$PLAN_PY" "$iso/"
        command printf 'import sys\nsys.stderr.write("stub engine failure\\n")\nsys.exit(3)\n' >"$iso/sizing.py"
        rc=0
        out="$(command python3 "$iso/plan-lens.py" "$PLAN_LIST" 2>/dev/null)" || rc=$?
        assert_equals "2" "$rc" "python: a failing engine exits 2"
        assert_equals "" "$out" "python: a failing engine emits no rows"
    fi
}
