# shellcheck shell=bash
# Plan-lens sizing scanner: the `sizing --measure` seam shared with the review lens (#1308).
#
# Sourced, not executed: dispatched by tests/validate-plan-lens.sh, which
# sources tests/lib/plan-lens-sandbox.sh (run_plan and friends) first.

# make_numstat PATH FILE ADDED — a one-row `git diff --numstat` sidecar, for the
# review-lens regression case (AC6) below.
make_numstat() {
    command printf '%s\t0\t%s\n' "$3" "$2" >"$1"
}

# run_scan / assert_parity — the REVIEW lens, needed only by the AC6 case below.
# Same subshell rationale as run_plan (in the sandbox): assigning to a global
# keeps assertions in the caller's shell, where TEST_STATUS is real.
run_scan() {
    local list="$1" numstat="${2:-}" py_out
    SCAN_PARITY="ok"
    SCAN_OUT="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" "$list" $numstat 2>&1 || true)"
    if [ "$HAVE_PY" = "1" ]; then
        py_out="$(command python3 "$SIZING_PY" "$list" $numstat 2>&1 || true)"
        [ "$SCAN_OUT" = "$py_out" ] || SCAN_PARITY="drift"
        SCAN_PY_OUT="$py_out"
    fi
}

assert_parity() {
    [ "$HAVE_PY" = "1" ] || return 0
    if [ "$SCAN_PARITY" != "ok" ]; then
        _fail "bash and python impls disagree (parity drift)" \
            "The TSV contract is the language boundary — a port is a drop-in only while the output matches." \
            "bash: $SCAN_OUT" "python: $SCAN_PY_OUT"
    fi
}

# --- AC6: the REVIEW lens is byte-identical after the measure-mode seam -------
# The regression tripwire. `sizing --measure` was added so the plan lens could
# reuse the LOC engine; the risk is that the seam perturbs the review lens's own
# output. Asserted as an explicit property rather than by inspection.
test_measure_mode_does_not_disturb_review_output() {
    setup_over_threshold
    local numstat="$WORKDIR/ns-ac6.txt"
    make_numstat "$numstat" "$OVER_FILE" 120

    run_scan "$LIST" "$numstat"
    assert_parity
    assert_contains "$SCAN_OUT" "file-length" \
        "the review lens still emits its rows with measure mode present"
    assert_not_contains "$SCAN_OUT" "size-headroom" \
        "the review lens NEVER emits the plan lens's category"

    # Measure mode itself must be inert unless explicitly asked for.
    local m_out
    m_out="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" --measure "$LIST" 2>&1 || true)"
    assert_not_contains "$m_out" "file-length" \
        "measure mode emits metrics, not findings"
    assert_contains "$m_out" "$OVER_FILE" \
        "measure mode emits a record for the scanned file"
}

# The measure record's `generated` and `comment_pct` fields carry NO assertion
# from the plan lens, which consumes neither (they feed the review lens's
# decline-reason arms). That makes them the record's soft spot: a drift between
# the two runtimes there changes no plan-lens output, so every existing test
# stays green while the shared contract silently forks — and the review lens,
# which DOES read them, would then disagree with itself across runtimes.
#
# Pinned here because this suite owns the --measure seam. Positional too, not
# just valued: the whole point of a 13-field record is that field N means the
# same thing to every consumer.
test_measure_record_fields_agree_across_runtimes() {
    local gen="$WORKDIR/gen.py" com="$WORKDIR/com.py" list="$WORKDIR/measure-list.txt"
    local i=0

    command printf '# @generated\n# DO NOT EDIT\ndef a():\n    return 1\n' >"$gen"

    # Majority-comment file: 60 comment lines against 20 production lines.
    : >"$com"
    while [ "$i" -lt 60 ]; do
        command printf '# comment %d\n' "$i" >>"$com"
        i=$((i + 1))
    done
    make_py_file "$WORKDIR/tmp-defs.py" 10
    command cat "$WORKDIR/tmp-defs.py" >>"$com"

    command printf '%s\n%s\n' "$gen" "$com" >"$list"

    local sh_out py_out
    sh_out="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" --measure "$list" 2>&1 || true)"
    assert_not_empty "$sh_out" "measure mode emits a record (the gate is not a no-op)"

    # generated=1 on the marked file, 0 on the other — asserted by VALUE, so a
    # detector that always answered the same way fails here.
    assert_contains "$sh_out" "$(command printf '%s\t4\t' "$gen")" \
        "the generated fixture's record starts with its path and total"
    local gen_flag com_flag gen_pct com_pct
    gen_flag="$(command printf '%s\n' "$sh_out" | command awk -F'\t' -v f="$gen" '$1 == f { print $6 }')"
    com_flag="$(command printf '%s\n' "$sh_out" | command awk -F'\t' -v f="$com" '$1 == f { print $6 }')"
    assert_equals "1" "$gen_flag" "a @generated file reports generated=1"
    assert_equals "0" "$com_flag" "an ordinary file reports generated=0 (the flag discriminates)"

    com_pct="$(command printf '%s\n' "$sh_out" | command awk -F'\t' -v f="$com" '$1 == f { print $5 }')"
    gen_pct="$(command printf '%s\n' "$sh_out" | command awk -F'\t' -v f="$gen" '$1 == f { print $5 }')"
    assert_equals "75" "$com_pct" "a 60-comment/20-code file reports comment_pct=75"
    assert_equals "50" "$gen_pct" "the generated fixture reports comment_pct=50"

    if [ "$HAVE_PY" = "1" ]; then
        py_out="$(command python3 "$SIZING_PY" --measure "$list" 2>&1 || true)"
        assert_equals "$sh_out" "$py_out" \
            "the FULL 13-field measure record is byte-identical across runtimes (incl. fields plan-lens ignores)"
    fi
}
