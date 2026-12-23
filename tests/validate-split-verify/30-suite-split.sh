# shellcheck shell=bash
# Splitting a TEST file or a test suite: suites and test_* cases are units
# (#851, #1495), and the snapshot is classified by its real path.
#
# Split-verify suite fragment (#1499), sourced by tests/validate-split-verify.sh.

# --- #851: splitting a TEST FILE is verified like any other split -------------
# Until #851 a separate-file test measured ~0 production LOC and yielded no
# units, so BOTH halves of this tool went blind on it in the same direction: LOC
# conservation compared 0 against 0 and unit conservation compared an empty set
# against an empty one. A split that dropped an entire suite verified clean.
#
# That mutual blindness is why the two assertions below must be read together —
# `all N top-level unit(s) preserved` is what gives the sound case teeth, since
# a regression that zeroed the units again would still print "split-verified".
setup_testfile_fixtures() {
    TF_DIR="$WORKDIR/tf"
    command mkdir -p "$TF_DIR"

    TF_ORIG="$TF_DIR/app.test.ts"
    {
        command printf 'describe("alpha", () => {\n  it("a", () => { expect(1).toBe(1); });\n});\n\n'
        command printf 'describe("beta", () => {\n  it("b", () => { expect(2).toBe(2); });\n});\n\n'
        command printf 'describe("gamma", () => {\n  it("c", () => { expect(3).toBe(3); });\n});\n'
    } >"$TF_ORIG"

    # Sound: alpha stays, beta+gamma move to a sibling test file.
    TF_KEPT="$TF_DIR/app-kept.test.ts"
    {
        command printf 'describe("alpha", () => {\n  it("a", () => { expect(1).toBe(1); });\n});\n'
    } >"$TF_KEPT"
    TF_MOVED="$TF_DIR/rest.test.ts"
    {
        command printf 'describe("beta", () => {\n  it("b", () => { expect(2).toBe(2); });\n});\n\n'
        command printf 'describe("gamma", () => {\n  it("c", () => { expect(3).toBe(3); });\n});\n'
    } >"$TF_MOVED"

    # Lossy: gamma is dropped on the way.
    TF_LOSSY="$TF_DIR/rest-lossy.test.ts"
    {
        command printf 'describe("beta", () => {\n  it("b", () => { expect(2).toBe(2); });\n});\n'
    } >"$TF_LOSSY"
}

test_testfile_sound_split_verifies() {
    setup_testfile_fixtures
    run_verify "$TF_ORIG" "$TF_KEPT" "$TF_MOVED"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "test file: a sound by-suite split is reported as non-lossy (#851)"
    # THE teeth. Before #851 this read "all 0" — the describe blocks were not
    # units at all — and every other assertion here still passed.
    assert_contains "$VERIFY_OUT" "all 3 top-level unit(s) preserved" \
        "test file: describe() suites are seen as units by split-verify (#851)"
}

test_testfile_lost_suite_is_detected() {
    setup_testfile_fixtures
    run_verify "$TF_ORIG" "$TF_KEPT" "$TF_LOSSY"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "test file: a dropped describe() suite is reported as a lost unit (#851)"
    assert_contains "$VERIFY_OUT" "gamma" \
        "test file: the report NAMES the suite that went missing (#851)"
    assert_not_contains "$VERIFY_OUT" "split-verified" \
        "test file: a lossy split of a test file is not reported as verified (#851)"
}

# The COUNTERPART, and the reason the pair exists: the same content at a
# NON-test path keeps the suites out of LOC, where they are test units. Since
# #1495 they are still UNITS — a dropped suite is lost content at any path — so
# the path predicate governs LOC alone, and the evidence says what LOC excluded.
# A regression dropping the path predicate entirely — or dropping AWK_PATH from
# production_loc(), which makes is_test_file() see an empty string — turns
# exactly one of these two cases red, which is what tells the two failures apart.
test_non_testfile_suites_count_as_units_not_loc() {
    setup_testfile_fixtures
    local orig kept moved
    orig="$WORKDIR/tf-prod/helpers.ts"
    kept="$WORKDIR/tf-prod/helpers-kept.ts"
    moved="$WORKDIR/tf-prod/rest.ts"
    command mkdir -p "$WORKDIR/tf-prod"
    command cp "$TF_ORIG" "$orig"
    command cp "$TF_KEPT" "$kept"
    command cp "$TF_MOVED" "$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "(3 test unit(s) excluded from LOC)" \
        "non-test path: describe() suites stay out of production LOC, and it says so (#1495)"
    assert_contains "$VERIFY_OUT" "all 3 top-level unit(s) preserved (3 test)" \
        "non-test path: describe() suites are still units for preservation (#1495)"
}

# A name whose backslash escape would EXPAND into a test-file name is not a test
# file (#1651): `t\145st` is not `test`. awk -v expanded it, so bash classified
# the split as test code where python did not.
test_backslash_path_is_classified_verbatim() {
    setup_testfile_fixtures
    local d="$WORKDIR/tf-esc"
    command mkdir -p "$d"
    command cp "$TF_ORIG" "$d/a.t\\145st.ts"
    command cp "$TF_KEPT" "$d/b.t\\145st.ts"
    command cp "$TF_MOVED" "$d/c.t\\145st.ts"
    run_verify "$d/a.t\\145st.ts" "$d/b.t\\145st.ts" "$d/c.t\\145st.ts"
    assert_parity
    assert_contains "$VERIFY_OUT" "(3 test unit(s) excluded from LOC)" \
        "backslash path: classified by its literal name, not the expanded one (#1651)"
}

# --- #1495: a TEST-SUITE split verifies its test cases, not only its helpers ---
# Two causes, both measured on tests/validate-merge-queue.sh before its split
# (#1493): the unit set dropped `test_*` functions outside a test path, and the
# pre-split snapshot is classified by its TEMP path (the documented recipe is
# `git show HEAD:path > /tmp/before.sh`), which is never a test path. So the
# tool reported "237 -> 945 production LOC, all 12 units" for a 52-function
# file, and a deleted test case verified clean.
setup_suite_split_fixtures() {
    SS_DIR="$WORKDIR/ss"
    command mkdir -p "$SS_DIR/snap" "$SS_DIR/tests/suite"

    # The snapshot lives OUTSIDE any test path, as `git show … > /tmp/x` does.
    SS_ORIG="$SS_DIR/snap/before.sh"
    {
        command printf 'make_sandbox() {\n    echo sandbox\n}\n\n'
        command printf 'assert_ok() {\n    [ "$1" = ok ]\n}\n\n'
        command printf 'test_alpha() {\n    make_sandbox\n    assert_ok ok\n}\n\n'
        command printf 'test_beta() {\n    make_sandbox\n    assert_ok ok\n}\n\n'
        command printf 'test_gamma() {\n    make_sandbox\n    assert_ok ok\n}\n'
    } >"$SS_ORIG"

    # Post-split: the entry point keeps the helpers and test_alpha, a fragment
    # takes beta+gamma. Real test paths, as the split leaves them on disk.
    SS_KEPT="$SS_DIR/tests/validate-suite.sh"
    {
        command printf 'make_sandbox() {\n    echo sandbox\n}\n\n'
        command printf 'assert_ok() {\n    [ "$1" = ok ]\n}\n\n'
        command printf 'test_alpha() {\n    make_sandbox\n    assert_ok ok\n}\n'
    } >"$SS_KEPT"
    SS_MOVED="$SS_DIR/tests/suite/10-rest.sh"
    {
        command printf 'test_beta() {\n    make_sandbox\n    assert_ok ok\n}\n\n'
        command printf 'test_gamma() {\n    make_sandbox\n    assert_ok ok\n}\n'
    } >"$SS_MOVED"
    # Lossy: test_gamma is dropped on the way.
    SS_LOSSY="$SS_DIR/tests/suite/10-rest-lossy.sh"
    command printf 'test_beta() {\n    make_sandbox\n    assert_ok ok\n}\n' >"$SS_LOSSY"
}

test_suite_split_counts_test_units() {
    setup_suite_split_fixtures
    run_verify "$SS_ORIG" "$SS_KEPT" "$SS_MOVED"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "suite split: a sound split of a test suite verifies (#1495)"
    # Every unit, test cases included — before #1495 this read "all 2".
    assert_contains "$VERIFY_OUT" "all 5 top-level unit(s) preserved (3 test)" \
        "suite split: test_* functions are counted as units (#1495)"
    # The snapshot is classified by results[0]'s real path, so both sides count
    # the test code. Before #1495 this read "6 -> 18": a phantom GAIN that
    # would mask a real loss on the LOC check.
    assert_contains "$VERIFY_OUT" "18 -> 18 production LOC" \
        "suite split: a temp-path snapshot is measured like its real path (#1495)"
    assert_not_contains "$VERIFY_OUT" "excluded from LOC" \
        "suite split: nothing is excluded from LOC for a test file (#1495)"
}

test_suite_split_lost_test_is_detected() {
    setup_suite_split_fixtures
    run_verify "$SS_ORIG" "$SS_KEPT" "$SS_LOSSY"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "suite split: a dropped test_* case is a lost unit (#1495)"
    assert_contains "$VERIFY_OUT" "test_gamma" \
        "suite split: the report NAMES the test case that went missing (#1495)"
    assert_not_contains "$VERIFY_OUT" "split-verified" \
        "suite split: a lossy test-suite split is not reported as verified (#1495)"
}

# The issue's own repro shape: snapshot AND results at non-test paths. LOC
# excludes the tests on both sides, but the unit check must still see them.
test_suite_split_lost_test_at_nontest_paths() {
    setup_suite_split_fixtures
    local kept lossy
    kept="$SS_DIR/snap/kept.sh"
    lossy="$SS_DIR/snap/lossy.sh"
    command cp "$SS_KEPT" "$kept"
    command cp "$SS_LOSSY" "$lossy"
    run_verify "$SS_ORIG" "$kept" "$lossy"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "non-test paths: a dropped test_* case is still a lost unit (#1495)"
    assert_contains "$VERIFY_OUT" "test_gamma" \
        "non-test paths: the report NAMES the lost test case (#1495)"
}

# The DRIFT VERDICT the reclassification exists for, not just the printed figure.
# Every other fixture here moves under 40 LOC, so the default tolerance hides
# LOC drift and only `split-unit-lost` fires. At tolerance 0 the pre-#1495 code
# read the temp snapshot as 6 LOC against 14 after: a phantom GAIN, reported
# `split-verified` with test_gamma gone. Classified by results[0] it
# reads 18 -> 14, and the 4 lost lines surface as drift.
test_suite_split_loss_surfaces_as_loc_drift() {
    setup_suite_split_fixtures
    # Prefix assignment: bash scopes it to this one function call, so a
    # caller's own SPLIT_LOC_TOLERANCE survives for the cases after this one.
    SPLIT_LOC_TOLERANCE=0 run_verify "$SS_ORIG" "$SS_KEPT" "$SS_LOSSY"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-loc-drift" \
        "suite split: a temp-path snapshot's lost test code is LOC drift (#1495)"
    assert_contains "$VERIFY_OUT" "split lost 4 production LOC: 18 before, 14" \
        "suite split: drift is measured against the snapshot's real classification (#1495)"
}

# A malformed tolerance falls back to 40, and an integer in any spelling int()
# accepts is honored, in both runtimes (#1661). The split keeps its one unit and
# loses 100 lines, so LOC drift is the only finding that can catch it: bash used to
# print `split-verified` for every value here but the plain `40`.
test_malformed_tolerance_still_reports_drift() {
    local orig="$WORKDIR/tol-orig.py" lossy="$WORKDIR/tol-lossy.py" value want
    { command printf 'def f():\n' && command seq -f '    x = %g' 1 150; } >"$orig"
    { command printf 'def f():\n' && command seq -f '    x = %g' 1 50; } >"$lossy"
    while IFS='|' read -r value want; do
        SPLIT_LOC_TOLERANCE="$value" run_verify "$orig" "$lossy"
        assert_parity
        assert_contains "$VERIFY_OUT" "split lost 100 production LOC" \
            "SPLIT_LOC_TOLERANCE='$value' reports the lost lines"
        assert_contains "$VERIFY_OUT" "(tolerance $want)" "SPLIT_LOC_TOLERANCE='$value' reads as $want"
        assert_not_contains "$VERIFY_OUT" "split-verified" "SPLIT_LOC_TOLERANCE='$value' is not a pass"
    done <<'EOF'
40|40
abc|40
 40 |40
+40|40
+99|99
-10|-10
EOF

    # An honored override still loosens the check, so the default is not simply
    # always in force.
    SPLIT_LOC_TOLERANCE=' +100 ' run_verify "$orig" "$lossy"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" "a tolerance of 100 allows a loss of 100"
}

# Duplicate unit names: two same-named suites are ONE name in the unit set, so
# the test count must dedupe the same way in both runtimes (a python set vs the
# bash `!seen[$1]++`). Parity alone cannot see a divergence no fixture triggers.
test_duplicate_test_unit_names_count_once() {
    local dir="$WORKDIR/dup"
    command mkdir -p "$dir"
    {
        command printf 'describe("alpha", () => {\n  it("a", () => { expect(1).toBe(1); });\n});\n\n'
        command printf 'describe("alpha", () => {\n  it("b", () => { expect(2).toBe(2); });\n});\n\n'
        command printf 'describe("beta", () => {\n  it("c", () => { expect(3).toBe(3); });\n});\n'
    } >"$dir/app.test.ts"
    command cp "$dir/app.test.ts" "$dir/app-kept.test.ts"
    run_verify "$dir/app.test.ts" "$dir/app-kept.test.ts"
    assert_parity
    assert_contains "$VERIFY_OUT" "all 2 top-level unit(s) preserved (2 test)" \
        "duplicate names: a repeated suite name counts once, as units and as tests (#1495)"
}

# The LEFT operand of the OR: the snapshot already sits at a test path (a copy
# kept under tests/) while the results do not. Every other #1495 case has a
# non-test snapshot, so dropping `is_test_file(original)` would pass them all.
# With it, the original counts its test code (18); without it, the original
# would classify by results[0] and read 6 with an "excluded" note.
#
# The 18 -> 6 that follows is ACCEPTED, not desirable: each RESULT is classified
# by its own path, so moving a test suite out of a test path drops its test code
# from LOC on the result side. That shape is not a real split (tests leaving
# tests/), and at a larger size it would report split-loc-drift, which is the
# loud direction. It passes here only because 12 LOC is inside the default
# tolerance of 40.
test_suite_split_snapshot_at_test_path() {
    setup_suite_split_fixtures
    local orig kept moved
    orig="$SS_DIR/tests/snapshot-before.sh"
    kept="$SS_DIR/snap/kept.sh"
    moved="$SS_DIR/snap/moved.sh"
    command cp "$SS_ORIG" "$orig"
    command cp "$SS_KEPT" "$kept"
    command cp "$SS_MOVED" "$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "18 -> 6 production LOC" \
        "test-path snapshot: the original is classified by its own path (#1495)"
    assert_not_contains "$VERIFY_OUT" "excluded from LOC" \
        "test-path snapshot: no exclusion note when the original is a test file (#1495)"
    assert_contains "$VERIFY_OUT" "all 5 top-level unit(s) preserved (3 test)" \
        "test-path snapshot: every unit is still checked (#1495)"
    # The "loud direction" the comment above relies on, pinned rather than
    # asserted: past the tolerance this shape reports drift, never a pass.
    SPLIT_LOC_TOLERANCE=0 run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split lost 12 production LOC: 18 before, 6" \
        "test-path snapshot: the accepted asymmetry is loud past the tolerance (#1495)"
    # And a LOSSY split of the same shape, at the default tolerance, still
    # names the dropped test case: the unit check does not depend on which
    # operand of the classifier fired.
    local lossy="$SS_DIR/snap/moved-lossy.sh"
    command cp "$SS_LOSSY" "$lossy"
    run_verify "$orig" "$kept" "$lossy"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "test-path snapshot: a dropped test_* case is still a lost unit (#1495)"
    assert_contains "$VERIFY_OUT" "test_gamma" \
        "test-path snapshot: the report NAMES the lost test case (#1495)"
}

# The `(N test)` count comes from a different classifier in each runtime
# (#1500): Unit.is_test in python, the unit_names() awk loop in bash. The unit
# SETS no longer depend on it, so only an asserted count can see the two drift.
test_test_unit_count_for_py_and_go() {
    local dir="$WORKDIR/test-count" ext alpha tests
    command mkdir -p "$dir"
    for ext in py go; do
        if [ "$ext" = py ]; then
            alpha='def helper():\n    return 1\n'
            tests='def test_a():\n    assert True\n\n\ndef test_b():\n    assert True\n'
        else
            alpha='func helper() int {\n\treturn 1\n}\n'
            tests='func TestA(t *testing.T) {\n\tt.Log("a")\n}\n\nfunc TestB(t *testing.T) {\n\tt.Log("b")\n}\n'
        fi
        command printf "$alpha\n\n$tests" >"$dir/before.$ext"
        command printf "$alpha" >"$dir/kept.$ext"
        command printf "$tests" >"$dir/moved.$ext"
        run_verify "$dir/before.$ext" "$dir/kept.$ext" "$dir/moved.$ext"
        assert_parity
        assert_contains "$VERIFY_OUT" "all 3 top-level unit(s) preserved (2 test)" \
            "$ext: the test units are counted (#1500)"
        assert_contains "$VERIFY_OUT" "(2 test unit(s) excluded from LOC)" \
            "$ext: the evidence says what LOC left out (#1500)"
    done

    # With no test units, the evidence carries neither note.
    setup_code_fixtures
    run_verify "$ORIG" "$KEPT" "$MOVED"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" "no test units: the split verifies (#1500)"
    assert_not_contains "$VERIFY_OUT" "test unit(s) excluded" \
        "no test units: no exclusion note (#1500)"
    assert_not_contains "$VERIFY_OUT" "(0 test)" \
        "no test units: no zero count (#1500)"
}
