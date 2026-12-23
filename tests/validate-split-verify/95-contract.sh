# shellcheck shell=bash
# The output and invocation contract: five TSV columns, usage errors, and a
# missing sourced fragment.
#
# Split-verify suite fragment (#1499), sourced by tests/validate-split-verify.sh.

# --- the TSV contract --------------------------------------------------------
test_tsv_contract_is_five_columns() {
    setup_code_fixtures
    run_verify "$ORIG" "$KEPT" "$MOVED"
    local line cols
    assert_not_empty "$VERIFY_OUT" "there is output to check the shape of"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        cols="$(command printf '%s' "$line" | command awk -F'\t' '{print NF}')"
        assert_equals "5" "$cols" "row has exactly 5 tab-separated columns"
    done <<EOF
$VERIFY_OUT
EOF
}

# --- usage contract ----------------------------------------------------------
test_usage_contract() {
    local rc=0
    command bash "$VERIFY_SH" >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "no arguments exits 1"

    setup_code_fixtures
    rc=0
    command bash "$VERIFY_SH" "$ORIG" >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "a single argument (no results) exits 1"

    rc=0
    command bash "$VERIFY_SH" "$ORIG" "$WORKDIR/nope.py" >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "a missing result file exits 1"
}

# The bash fallback sources three sibling fragments: the py line scanner (#1570), the
# attribute readers (#1623) and int_env (#1661). Without any one of them the run must refuse (exit 2, no
# row), never report a verdict. The intact copy is the control: the same copied
# script verifies when all are there.
test_missing_fragment_fails_loud() {
    local dir="$WORKDIR/no-fragment" src rc=0 out frag
    src="$(command dirname "$VERIFY_SH")"
    setup_code_fixtures
    command mkdir -p "$dir"
    command cp "$VERIFY_SH" "$src/split-verify-kinds.sh" "$src/loc-attributes-awk.sh" "$src/int-env.sh" "$dir/"
    out="$(SPLIT_VERIFY_FORCE_BASH=1 command bash "$dir/split-verify.sh" "$ORIG" "$KEPT" "$MOVED" 2>/dev/null)" || rc=$?
    assert_equals "0" "$rc" "control: the copied script runs with its fragments beside it"
    assert_contains "$out" "split-verified" "control: and it verifies the sound split"

    for frag in split-verify-kinds.sh loc-attributes-awk.sh int-env.sh; do
        command rm "$dir/$frag"
        rc=0
        out="$(SPLIT_VERIFY_FORCE_BASH=1 command bash "$dir/split-verify.sh" "$ORIG" "$KEPT" "$MOVED" 2>"$dir/err")" || rc=$?
        assert_equals "2" "$rc" "a missing $frag exits 2"
        assert_equals "" "$out" "a missing $frag prints no row"
        assert_contains "$(command cat "$dir/err")" "cannot load $dir/$frag" "the error names $frag"
        command cp "$src/$frag" "$dir/"
    done
}
