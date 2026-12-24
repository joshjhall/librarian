# shellcheck shell=bash
# Plan-lens sizing scanner: planned new files and the measure-mode missing-path seam (#1279, #1308).
#
# Sourced, not executed: dispatched by tests/validate-plan-lens.sh, which
# sources tests/lib/plan-lens-sandbox.sh (run_plan and friends) first.

# --- planned NEW files (#1279) ----------------------------------------------
# A planned file that does not exist yet used to be dropped by the measure
# engine, so its estimate was never graded: a 1500-line new file passed the lens
# clean, at exit 0, indistinguishable from a file under budget (the #538/#571
# inert-gate shape). These pin all three dispositions — over budget emits, under
# budget is silent, no estimate says "not sized" — on BOTH runtimes, plus the
# issue's own mixed list.

# The issue's repro: one existing file and one new file in the SAME list. The
# existing file's row must survive (the fix may not trade one row for another).
test_plan_lens_sizes_a_planned_new_file() {
    setup_near_budget
    local new="$WORKDIR/brand_new_main.py" est="$WORKDIR/est-new.tsv"
    # The trailing UNSIZED file puts a stderr note AFTER two stdout rows, so
    # parity (which compares the interleaved stream) pins the emission order --
    # python's block-buffered stdout otherwise hoists the note above the rows.
    local unsized="$WORKDIR/unsized_new.py"
    command printf '%s\n%s\n%s\n' "$NEAR_FILE" "$new" "$unsized" >"$PLAN_LIST"
    command printf '200\t%s\n1500\t%s\n' "$NEAR_FILE" "$new" >"$est"

    run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    local new_row
    new_row="$(command printf '%s\n' "$PLAN_OUT" | command awk -F'\t' -v f="$new" '$1 == f')"
    assert_contains "$new_row" "size-headroom" \
        "a planned new file whose estimate is over budget gets a size-headroom row"
    assert_contains "$new_row" "new file (py)" \
        "the row says it is a NEW file and names the language the budget came from"
    assert_contains "$new_row" "over the 800 high budget" \
        "a 1500-line estimate is graded against the py HIGH budget"
    assert_contains "$new_row" "HIGH" "over the high budget is HIGH"
    assert_contains "$PLAN_OUT" "projecting 660" \
        "the existing file's headroom row still fires beside the new one"
    assert_contains "$PLAN_OUT" "$unsized does not exist and has no estimate" \
        "the unsized new file in the same list is named, not dropped"
}

# Under budget is genuinely fine and stays silent; a new file with no estimate
# cannot be sized at all and says so. Asserted on the same list so the estimate,
# not the fixture, is the variable.
test_plan_lens_new_file_under_budget_or_unsized() {
    local small="$WORKDIR/small_new.py" bare="$WORKDIR/bare_new.py"
    local list="$WORKDIR/new-list.txt" est="$WORKDIR/est-new-small.tsv"
    command printf '%s\n%s\n' "$small" "$bare" >"$list"
    make_estimate "$est" "$small" 300

    run_plan "$list" "$est"
    assert_plan_parity
    assert_not_contains "$PLAN_OUT" "size-headroom" \
        "a new file whose estimate stays under budget emits no row"
    assert_not_contains "$PLAN_OUT" "$small does not exist" \
        "a new file WITH an estimate is sized, not reported as unsized"
    assert_contains "$PLAN_OUT" "$bare does not exist and has no estimate -- not sized" \
        "a new file with no estimate says it was not sized, never reads as fine"
    assert_not_contains "$PLAN_OUT" "no path listed" \
        "a list of planned new files with an estimate is not 'scanning nothing'"
}

# Prose classification is a fact about the PATH, so it reaches a file that does
# not exist yet: a new agent definition is graded by the agent budget.
test_plan_lens_new_prose_file_is_classified() {
    local agents="$WORKDIR/newp/agents" list="$WORKDIR/new-prose.txt"
    local est="$WORKDIR/est-new-prose.tsv"
    command mkdir -p "$agents"
    command printf '%s\n' "$agents/fresh.md" >"$list"
    make_estimate "$est" "$agents/fresh.md" 900

    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "new file (agent definition)" \
        "a new agent definition is classified by type, not sized as generic md"
}

# The new-file arm's other two outcomes: an estimate between the warn and high
# budgets is the MEDIUM warning band, and the min-estimate floor still silences.
test_plan_lens_new_file_warning_band_and_floor() {
    local new="$WORKDIR/mid_new.py" list="$WORKDIR/mid-list.txt" est="$WORKDIR/est-mid.tsv"
    command printf '%s\n' "$new" >"$list"
    make_estimate "$est" "$new" 600

    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "over the 500 warning budget" \
        "an estimate between warn and high is graded against the WARNING budget"
    assert_contains "$PLAN_OUT" "MEDIUM" "the warning band is MEDIUM"

    PLAN_HEADROOM_MIN_ESTIMATE=700 run_plan "$list" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "a new-file estimate under PLAN_HEADROOM_MIN_ESTIMATE stays silent"

    # The floor is inclusive: an estimate EQUAL to it clears it (`< min`).
    PLAN_HEADROOM_MIN_ESTIMATE=600 run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "over the 500 warning budget" \
        "an estimate exactly AT the floor still fires"
}

# The new-file arm's exact boundaries, against the py 500/800 budgets: AT the
# warning budget is silent (`<= warn`), one over is MEDIUM; AT the high budget
# is still MEDIUM (`> high`), one over is HIGH. Parity pins both runtimes.
test_plan_lens_new_file_band_boundaries() {
    local new="$WORKDIR/edge_new.py" list="$WORKDIR/edge-list.txt" est="$WORKDIR/est-edge.tsv"
    command printf '%s\n' "$new" >"$list"

    make_estimate "$est" "$new" 500
    run_plan "$list" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" "an estimate AT the warning budget is silent"

    make_estimate "$est" "$new" 501
    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "over the 500 warning budget" "one over the warning budget fires"
    assert_contains "$PLAN_OUT" "MEDIUM" "one over the warning budget is MEDIUM"

    make_estimate "$est" "$new" 800
    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "MEDIUM" "an estimate AT the high budget is still MEDIUM"

    make_estimate "$est" "$new" 801
    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "over the 800 high budget" "one over the high budget is graded HIGH"
    assert_contains "$PLAN_OUT" "HIGH" "one over the high budget is HIGH"
}

# The "not sized" note reflects a caller-supplied path to the terminal, so it is
# sanitized like the shape guard: control bytes and bidi overrides are stripped,
# identically in both runtimes (parity compares the interleaved stderr).
test_plan_lens_unsized_note_is_sanitized() {
    local rtlo esc bad list="$WORKDIR/hostile-list.txt"
    rtlo="$(command printf '\342\200\256')"
    esc="$(command printf '\033')"
    bad="$WORKDIR/evil${rtlo}yp.${esc}[31mnew.py"
    # An existing (silent, no-estimate) file keeps the shape guard quiet: its
    # warning names its own file, which differs by runtime by design.
    setup_near_budget
    command printf '%s\n%s\n' "$NEAR_FILE" "$bad" >"$list"
    run_plan "$list"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "does not exist and has no estimate" \
        "the hostile unsized path still gets its note"
    assert_not_contains "$PLAN_OUT" "$rtlo" "the bidi override is stripped from the note"
    assert_not_contains "$PLAN_OUT" "$esc" "the ESC byte is stripped from the note"
}

# The guard's widening is scoped to ESTIMATED paths: a list of missing paths
# with no estimate still warns that nothing resolves, and still exits 0.
test_plan_lens_unestimated_missing_list_still_warns() {
    local list="$WORKDIR/gone-list.txt" rc=0
    command printf '%s\n' "$WORKDIR/gone_a.py" "$WORKDIR/gone_b.py" >"$list"
    # No parity assertion: the guard names its own file (plan-lens.sh vs
    # plan-lens.py), so the warning differs by design -- assert it in each.
    run_plan "$list"
    assert_contains "$PLAN_OUT" "no path listed" \
        "missing paths with no estimate are not counted as resolved (bash)"
    if [ "$HAVE_PY" = "1" ]; then
        assert_contains "$PLAN_PY_OUT" "no path listed" \
            "missing paths with no estimate are not counted as resolved (python)"
    fi
    PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$list" >/dev/null 2>&1 || rc=$?
    assert_equals "0" "$rc" "the nothing-resolves warning leaves the exit code at 0"
}

# A listed DIRECTORY exists but is not a file: measure mode skips it (it is not
# a planned new file), so it is neither sized as 0 lines nor called "new".
test_measure_mode_skips_a_directory() {
    # A regular file rides in the same list as the POSITIVE CONTROL: without it,
    # an engine that crashed or never ran would also emit nothing for the
    # directory, and the assertion could not tell a correct skip from no scan.
    local dir="$WORKDIR/a_dir.py" ctl="$WORKDIR/ctl.py" list="$WORKDIR/dir-list.txt"
    local m_out rc=0
    command mkdir -p "$dir"
    make_py_file "$ctl" 3
    command printf '%s\n%s\n' "$dir" "$ctl" >"$list"
    m_out="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" --measure "$list" 2>/dev/null)" || rc=$?
    assert_equals "0" "$rc" "measure mode exits 0 on a list holding a directory (bash)"
    assert_contains "$m_out" "$(command printf '%s\t' "$ctl")" \
        "the regular file in the same list IS measured (the scan ran)"
    assert_not_contains "$m_out" "$dir" "measure mode emits no record for a directory (bash)"
    if [ "$HAVE_PY" = "1" ]; then
        assert_equals "$m_out" "$(command python3 "$SIZING_PY" --measure "$list" 2>/dev/null || true)" \
            "the directory is skipped identically in python"
    fi
}

# The seam itself: measure mode emits a zero-line record for a missing path, in
# both runtimes, while the REVIEW lens still skips it (a deleted file there).
test_measure_mode_records_a_missing_path() {
    local gone="$WORKDIR/not_yet.py" list="$WORKDIR/missing-list.txt" m_out r_out
    command printf '%s\n' "$gone" >"$list"
    m_out="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" --measure "$list" 2>/dev/null || true)"
    assert_contains "$m_out" "$(command printf '%s\t0\t0\t0\t0\t0\tpy\t' "$gone")" \
        "measure mode records a missing path as a zero-line py file"
    if [ "$HAVE_PY" = "1" ]; then
        assert_equals "$m_out" "$(command python3 "$SIZING_PY" --measure "$list" 2>/dev/null || true)" \
            "the missing-path record is byte-identical across runtimes"
    fi
    r_out="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" "$list" 2>/dev/null || true)"
    assert_equals "" "$r_out" "review mode still emits nothing for a missing path"
}
