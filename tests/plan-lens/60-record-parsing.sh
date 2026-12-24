# shellcheck shell=bash
# Plan-lens sizing scanner: odd paths and garbled sizing records (#1639, #1308).
#
# Sourced, not executed: dispatched by tests/validate-plan-lens.sh, which
# sources tests/lib/plan-lens-sandbox.sh (run_plan and friends) first.

# A line carrying a tab is refused before sizing, in BOTH runtimes (#1639). The
# python primary crashed on it; the bash fallback was worse: it dropped the
# shifted record and exited 0, so the bad list read as a clean scan.
test_plan_lens_rejects_a_tab_in_the_file_list() {
    local list="$WORKDIR/tab-list.txt" out rc=0
    setup_over_threshold
    command printf '%s\n\n%s\t10\tx\n' "$OVER_FILE" "$OVER_FILE" >"$list"
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$list" 2>&1)" || rc=$?
    assert_equals "1" "$rc" "bash: a tab in the file list exits 1"
    assert_contains "$out" "line 3 of $list contains a tab" "bash: the error names the line"
    assert_contains "$out" "Expected one path per line" "bash: the error says what was expected"
    assert_not_contains "$out" "file-length" "bash: the valid first line is not sized either"
    if [ "$HAVE_PY" = "1" ]; then
        rc=0
        # Parity on everything but the tool's own name.
        PLAN_PY_OUT="$(command python3 "$PLAN_PY" "$list" 2>&1)" || rc=$?
        assert_equals "1" "$rc" "python: a tab in the file list exits 1"
        assert_equals "${out//plan-lens.sh/plan-lens}" "${PLAN_PY_OUT//plan-lens.py/plan-lens}" \
            "the tab error is worded identically in both runtimes"
    fi
}

# The tab error echoes caller input, so it must strip terminal controls in bash
# too; and a diff header that carries a tab is still reported as a DIFF.
test_plan_lens_tab_error_is_sanitized_and_yields_to_the_diff_error() {
    local list="$WORKDIR/tab-hostile.txt" out esc rtlo
    esc="$(command printf '\033')"
    rtlo="$(command printf '\342\200\256')"
    command printf 'a%s[31m%sb.py\t10\n' "$esc" "$rtlo" >"$list"
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$list" 2>&1 || true)"
    assert_contains "$out" "Offending line: a[31mb.py" "bash: the hostile line is still named"
    assert_not_contains "$out" "$esc" "bash: the ESC byte is stripped from the tab error"
    assert_not_contains "$out" "$rtlo" "bash: the bidi override is stripped from the tab error"
    if [ "$HAVE_PY" = "1" ]; then
        PLAN_PY_OUT="$(command python3 "$PLAN_PY" "$list" 2>&1 || true)"
        assert_equals "${out//plan-lens.sh/plan-lens}" "${PLAN_PY_OUT//plan-lens.py/plan-lens}" \
            "the sanitized tab error is identical in both runtimes"
    fi
    command printf -- '--- a/x.py\t2026-01-01\n' >"$list"
    out="$(PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$list" 2>&1 || true)"
    assert_contains "$out" "looks like a DIFF" "bash: a diff header with a tab is reported as a diff"
}

# A name holding a literal backslash-t has no tab, so it must be sized like any
# other. awk -v expanded it into a real one, and the bash record check then
# refused the whole list. The estimate row covers the lookup by path as well.
test_plan_lens_backslash_path_is_kept_verbatim() {
    local odd="$WORKDIR/a\\tb.py" list="$WORKDIR/bs-list.txt" est="$WORKDIR/bs-est.tsv"
    local stat="$WORKDIR/bs-numstat.tsv" review
    make_py_file "$odd" 780
    command printf '%s\n' "$odd" >"$list"
    command printf '100\t%s\n' "$odd" >"$est"
    # The review lens reads a real 3-column numstat, not the plan's 2-column shape.
    command printf '100\t0\t%s\n' "$odd" >"$stat"
    # SIZING_FORCE_BASH too, or sizing.sh hands the measurement to python.
    SIZING_FORCE_BASH=1 run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "$odd" "the path is reported verbatim"
    assert_contains "$PLAN_OUT" "this plan adds ~100 more" "the estimate for the path is found"
    review="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" "$list" "$stat" 2>&1 || true)"
    assert_contains "$review" "$odd" "the review lens reports the path verbatim (bash)"
    assert_contains "$review" "which added 100 more lines" "the numstat row for the path is found (bash)"
    if [ "$HAVE_PY" = "1" ]; then
        assert_equals "$(command python3 "$SIZING_PY" "$list" "$stat" 2>&1 || true)" "$review" \
            "the review lens agrees across runtimes on a backslash path"
    fi
}

# A record the engine garbled is fatal and named, never dropped and never a
# traceback (#1639). The GOOD record comes first and is over budget, so a scanner
# that validated row by row would leak its finding before failing.
test_plan_lens_malformed_record_is_fatal_and_named() {
    local iso="$WORKDIR/iso-garbled" rc out shape esc rtlo
    esc="$(command printf '\033')"
    rtlo="$(command printf '\342\200\256')"
    command mkdir -p "$iso"
    setup_over_threshold
    command cp "$PLAN_SH" "${PLAN_SH%/*}/int-env.sh" "$PLAN_PY" "$iso/"
    for shape in word negative decimal budget sign empty hostile short long; do
        {
            command printf '%s\t900\t900\t4\t0\t0\tpy\t500\t800\t0\t0\t\t\n' "$OVER_FILE"
            case "$shape" in
                word) command printf 'garbled.py\t9\tx\t4\t0\t0\tpy\t500\t800\t0\t0\t\t\n' ;;
                negative) command printf 'garbled.py\t9\t-1\t4\t0\t0\tpy\t500\t800\t0\t0\t\t\n' ;;
                decimal) command printf 'garbled.py\t9\t9\t4\t0\t0\tpy\t500\t800.0\t0\t0\t\t\n' ;;
                sign) command printf 'garbled.py\t9\t9\t4\t0\t0\tpy\t500\t800\t-\t0\t\t\n' ;;
                budget) command printf 'garbled.py\t9\t9\t4\t0\t0\tpy\t500\t800\t0\tn/a\t\t\n' ;;
                empty) command printf 'garbled.py\t\t9\t4\t0\t0\tpy\t500\t800\t0\t0\t\t\n' ;;
                hostile) command printf 'garbled.py\t9\t%s[31m%sx\n' "$esc" "$rtlo" ;;
                short) command printf 'garbled.py\t9\t9\n' ;;
                long) command printf 'garbled.py\t9\t9\t4\t0\t0\tpy\t500\t800\t0\t0\t\t\textra\n' ;;
            esac
        } >"$iso/records.tsv"
        command printf 'cat "%s"\n' "$iso/records.tsv" >"$iso/sizing.sh"
        command printf 'import sys\nsys.stdout.write(open("%s").read())\n' "$iso/records.tsv" >"$iso/sizing.py"
        rc=0
        out="$(PLAN_LENS_FORCE_BASH=1 command bash "$iso/plan-lens.sh" "$LIST" 2>&1)" || rc=$?
        assert_equals "2" "$rc" "bash: a malformed record exits 2 ($shape)"
        assert_contains "$out" "Offending record: garbled.py" "bash: the error names the record ($shape)"
        assert_not_contains "$out" "file-length" "bash: no partial report ($shape)"
        assert_not_contains "$out" "$esc" "bash: no ESC byte in the record error ($shape)"
        assert_not_contains "$out" "$rtlo" "bash: no bidi override in the record error ($shape)"
        if [ "$HAVE_PY" = "1" ]; then
            rc=0
            PLAN_PY_OUT="$(command python3 "$iso/plan-lens.py" "$LIST" 2>&1)" || rc=$?
            assert_equals "2" "$rc" "python: a malformed record exits 2 ($shape)"
            assert_equals "$out" "$PLAN_PY_OUT" "the record error is identical in both runtimes ($shape)"
        fi
    done
}

# The bash body splits records on \037 with the path last, so a \037 in the path
# itself stays in the path instead of shifting the columns.
test_plan_lens_unit_separator_path_is_kept_verbatim() {
    local odd list="$WORKDIR/us-list.txt"
    odd="$WORKDIR/a$(command printf '\037')b.py"
    make_py_file "$odd" 900
    command printf '%s\n' "$odd" >"$list"
    SIZING_FORCE_BASH=1 run_plan "$list"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "$(command printf '%s\t1\tfile-length\t' "$odd")" \
        "a path holding a unit separator is reported verbatim"
}

# The record check itself failing is not a clean scan (#1639). The stub fails only
# that awk call, recognised by its field-count test, and passes the rest through.
test_plan_lens_record_check_failure_is_fatal() {
    local stub="$WORKDIR/awk-stub" real rc=0 out
    real="$(command -v awk)"
    setup_over_threshold
    command mkdir -p "$stub"
    command printf '#!/usr/bin/env bash\ncase "$*" in *"NF == 13"*) cat >/dev/null; exit 1 ;; esac\nexec "%s" "$@"\n' \
        "$real" >"$stub/awk"
    command chmod +x "$stub/awk"
    out="$(command env -uBASH_ENV PATH="$stub:$PATH" PLAN_LENS_FORCE_BASH=1 \
        bash "$PLAN_SH" "$LIST" 2>&1)" || rc=$?
    assert_equals "2" "$rc" "bash: a failed record check exits 2"
    assert_contains "$out" "could not check the sizing records (awk exit 1)" "bash: the error says which step failed"
    assert_not_contains "$out" "file-length" "bash: no finding is reported"
}

# An EMPTY field must not shift the record (#1639). A file of no known language
# has an empty `lang`; bash's tab-IFS `read` collapsed it, and the file was graded
# against a budget of 0 ("500 is already over its high budget ... (>0)").
test_plan_lens_unknown_language_keeps_its_columns() {
    local mk="$WORKDIR/Makefile" list="$WORKDIR/mk-list.txt"
    make_md_file "$mk" 900
    command printf '%s\n' "$mk" >"$list"
    run_plan "$list"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "this file is already over its high budget: 900 production LOC (>800)" \
        "a file with no language is graded against the default budget"
    make_md_file "$mk" 20
    run_plan "$list"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" "a small file with no language is silent"
}
