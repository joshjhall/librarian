# shellcheck shell=bash
# Plan-lens sizing scanner: environment overrides of the floor and the budgets (#1308).
#
# Sourced, not executed: dispatched by tests/validate-plan-lens.sh, which
# sources tests/lib/plan-lens-sandbox.sh (run_plan and friends) first.

# A malformed or negative env override must FALL BACK to the default, never
# change the gate. The two bad spellings fail in OPPOSITE directions in awk, and
# getting that wrong is how this test first shipped unable to fail:
#
#   'abc'  — awk compares as STRINGS, and every number sorts before "abc", so an
#            unvalidated floor silences EVERYTHING. A test asserting silence
#            therefore passes with and without the fix — the fixture both arms
#            and satisfies the gate ([[gate-and-evidence-converge-tautology]]).
#   '-10'  — numeric, so the floor COLLAPSES and an estimate that should be
#            below it fires instead. This is the spelling that discriminates.
#
# So the '-10' arm carries an estimate BELOW the default floor and asserts
# SILENCE (proving the default still governs), while 'abc' is kept only for
# cross-runtime agreement. Found by mutation: reverting the bash validation left
# the original test green.
test_plan_lens_env_override_is_validated() {
    # THE FIXTURE MUST CLEAR TWO GUARDS, not one. An estimate below the floor is
    # silent for TWO independent reasons — the floor check AND the projection
    # check — so a fixture whose projection also stays under budget passes with
    # and without the validation, which is how the first version of this test
    # shipped unable to fail. This file sits 10 LOC under its warning, so an
    # estimate of 20 (below the 25 floor) WOULD cross the budget if the floor
    # were collapsed: the floor is then the only thing keeping it quiet.
    local tight="$WORKDIR/tight.py" est="$WORKDIR/est-envfloor.tsv"
    make_py_file "$tight" 245 # ~490 production LOC against the 500 warning
    PLAN_LIST="$WORKDIR/tight-list.txt"
    command printf '%s\n' "$tight" >"$PLAN_LIST"
    make_estimate "$est" "$tight" 20

    # THE DISCRIMINATING ARM. Unvalidated, awk reads -10 numerically, 20 clears
    # it, and a headroom row appears. Validated, the floor stays 25 and 20 is
    # below it, so the file is silent.
    PLAN_HEADROOM_MIN_ESTIMATE=-10 run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "PLAN_HEADROOM_MIN_ESTIMATE=-10 falls back to the default floor rather than collapsing it"

    # Non-numeric: both runtimes must agree, whichever way they degrade.
    PLAN_HEADROOM_MIN_ESTIMATE=abc run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "PLAN_HEADROOM_MIN_ESTIMATE=abc falls back to the default floor"

    # A signed or padded integer is honored, as int() does (#1661). The estimate of
    # 20 is under the default floor, so a row here means the override was read.
    local value
    for value in '+5' ' 5 '; do
        PLAN_HEADROOM_MIN_ESTIMATE="$value" run_plan "$PLAN_LIST" "$est"
        assert_plan_parity
        assert_contains "$PLAN_OUT" "size-headroom" "PLAN_HEADROOM_MIN_ESTIMATE='$value' reads as 5"
    done
}

# A negative threshold override reaches the record as given. It is not a garbled
# record: the list is still sized (#1639 review).
test_plan_lens_negative_threshold_is_not_a_garbled_record() {
    local src="$WORKDIR/negbudget.py" list="$WORKDIR/negbudget-list.txt"
    make_py_file "$src" 20
    command printf '%s\n' "$src" >"$list"
    REVIEW_LOC_WARN=-1 SIZING_FORCE_BASH=1 run_plan "$list"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "already over its warning budget: 40 production LOC (>-1)" \
        "a negative warning budget is graded, not refused"
}

# A malformed threshold override falls back to the default, and an integer in any
# spelling int() accepts is honored, on the all-bash path (#1652). The 20-line
# fixture is under every honored budget, so awk grading `abc` against 0 shows as a
# false `(>0)` row. The 1000-line one is over 500 and 600, so it shows which
# budget was used.
test_plan_lens_malformed_threshold_override_matches_python() {
    local small="$WORKDIR/ovr-small.py" big="$WORKDIR/ovr-big.py"
    local list="$WORKDIR/ovr-list.txt" value want rc
    make_py_file "$small" 10
    make_py_file "$big" 500
    command printf '%s\n' "$small" "$big" >"$list"
    while IFS='|' read -r value want; do
        REVIEW_LOC_WARN="$value" REVIEW_LOC_HIGH=5000 SIZING_FORCE_BASH=1 run_plan "$list"
        assert_plan_parity
        assert_not_contains "$PLAN_OUT" "$small" "REVIEW_LOC_WARN='$value' leaves a small file silent"
        if [ -n "$want" ]; then
            assert_contains "$PLAN_OUT" "1000 production LOC (>$want)" "REVIEW_LOC_WARN='$value' grades against $want"
        else
            assert_equals "" "$PLAN_OUT" "REVIEW_LOC_WARN='$value' is over every file"
        fi
        rc=0
        REVIEW_LOC_WARN="$value" SIZING_FORCE_BASH=1 PLAN_LENS_FORCE_BASH=1 \
            command bash "$PLAN_SH" "$list" >/dev/null 2>&1 || rc=$?
        assert_equals "0" "$rc" "bash: REVIEW_LOC_WARN='$value' exits 0"
        if [ "$HAVE_PY" = "1" ]; then
            rc=0
            REVIEW_LOC_WARN="$value" command python3 "$PLAN_PY" "$list" >/dev/null 2>&1 || rc=$?
            assert_equals "0" "$rc" "python: REVIEW_LOC_WARN='$value' exits 0"
        fi
    done <<'EOF'
abc|500
12abc|500
5.5|500
1__0|500
_600|500
600_|500
+|500
500 |500
 +600 |600
0600|600
6_00|600
99999999999999999999|
EOF

    # Zero is a real budget, not a missing one: every file is over it.
    for value in 0 000 -0; do
        REVIEW_LOC_WARN="$value" REVIEW_LOC_HIGH=5000 SIZING_FORCE_BASH=1 run_plan "$list"
        assert_plan_parity
        assert_contains "$PLAN_OUT" "20 production LOC (>0" "REVIEW_LOC_WARN='$value' grades against 0"
    done
}
