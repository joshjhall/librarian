# shellcheck shell=bash
# Check 1, LOC conservation: drift, boilerplate tolerance, a mid-file Rust
# test module (#727), and moved tests that must not mask a loss (#1498).
#
# Split-verify suite fragment (#1499), sourced by tests/validate-split-verify.sh.

# LOC conservation compares like with like (#1498). The original is a production
# file, so its inline tests are out of its LOC. A result at a test path used to
# count them, which raised the total by the size of the moved tests and hid an
# equal production loss. The dropped code here is a function BODY: its unit
# survives by name, so only the LOC check can see the loss.
test_moved_inline_tests_do_not_mask_a_loc_loss() {
    local dir="$WORKDIR/loc-mask" i body='' tests='' helper=''
    command mkdir -p "$dir/src" "$dir/tests"
    for i in 1 2 3 4 5 6 7 8; do
        body="$body    let v$i = $i;\n"
        tests="$tests    #[test]\n    fn t_$i() {\n        assert_eq!($i, $i);\n    }\n"
    done
    # An UNMARKED helper: only its absence from the original's production units
    # says that it is test code once it sits at a test path.
    helper='    fn check(x: u32) -> u32 {\n        let y = x;\n        let z = y;\n        z\n    }\n'
    command printf "pub fn alpha() {\n$body}\n\n#[cfg(test)]\nmod tests {\n$helper$tests}\n" >"$dir/before.rs"
    command printf "$helper$tests" | command sed 's/^    //' >"$dir/tests/integration.rs"
    command printf "pub fn alpha() {\n$body}\n" >"$dir/src/lib.rs"
    command printf 'pub fn alpha() {\n}\n' >"$dir/src/gutted.rs"

    SPLIT_LOC_TOLERANCE=5 run_verify "$dir/before.rs" "$dir/src/gutted.rs" "$dir/tests/integration.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split lost 8 production LOC: 10 before, 2 across" \
        "rust: tests moved to tests/ do not mask a dropped body (#1498)"
    assert_not_contains "$VERIFY_OUT" "split-verified" \
        "rust: the masked loss is not reported as verified (#1498)"

    # Counter: the sound split of the same shape is exact, not merely tolerated.
    SPLIT_LOC_TOLERANCE=0 run_verify "$dir/before.rs" "$dir/src/lib.rs" "$dir/tests/integration.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "10 -> 10 production LOC" \
        "rust: moved tests and their helper stay out of LOC on both sides (#1498)"

    # Python, with a PRODUCTION unit (`make`) that moves to the test path too. It
    # was counted before the split, so it still counts: no false drift.
    command printf 'def alpha():\n    a = 1\n    b = 2\n    return a + b\n\n\ndef make():\n    return 1\n\n\ndef test_a():\n    assert alpha() == 3\n    assert make() == 1\n    assert True\n' >"$dir/before.py"
    command printf 'def make():\n    return 1\n\n\ndef test_a():\n    assert alpha() == 3\n    assert make() == 1\n    assert True\n' >"$dir/tests/test_lib.py"
    command printf 'def alpha():\n    a = 1\n    b = 2\n    return a + b\n' >"$dir/src/lib.py"
    command printf 'def alpha():\n    pass\n' >"$dir/src/gutted.py"
    SPLIT_LOC_TOLERANCE=0 run_verify "$dir/before.py" "$dir/src/lib.py" "$dir/tests/test_lib.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "6 -> 6 production LOC" \
        "py: a production unit moved to a test path still counts (#1498)"
    SPLIT_LOC_TOLERANCE=1 run_verify "$dir/before.py" "$dir/src/gutted.py" "$dir/tests/test_lib.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split lost 2 production LOC: 6 before, 4 across" \
        "py: a dropped body beside moved tests is LOC drift (#1498)"

    # Lines ahead of the first unit. New ones (imports, a `#[test]`) are test
    # code; one the original held as production (`LIMIT`) moved and still counts.
    command printf 'LIMIT = 3\n\n\ndef alpha():\n    a = 1\n    b = 2\n    return a + b\n\n\ndef test_a():\n    assert alpha() == LIMIT\n' >"$dir/before.py"
    command printf 'import pytest\nfrom lib import alpha\n\nLIMIT = 3\n\n\ndef test_a():\n    assert alpha() == LIMIT\n' >"$dir/tests/test_lib.py"
    SPLIT_LOC_TOLERANCE=0 run_verify "$dir/before.py" "$dir/src/lib.py" "$dir/tests/test_lib.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "5 -> 5 production LOC" \
        "py: new imports in a moved test file are not production (#1498)"
    # A file of no known language has no units to classify, so all of it counts.
    command printf 'one\ntwo\n' >"$dir/tests/notes.txt"
    SPLIT_LOC_TOLERANCE=0 run_verify "$dir/before.py" "$dir/src/lib.py" "$dir/tests/test_lib.py" "$dir/tests/notes.txt"
    assert_parity
    assert_contains "$VERIFY_OUT" "5 -> 7 production LOC" \
        "an unknown language under tests/ still counts in full (#1498)"
    command printf 'import pytest\n\nLIMIT = 3\n' >"$dir/tests/conftest.py"
    SPLIT_LOC_TOLERANCE=0 run_verify "$dir/before.py" "$dir/src/lib.py" "$dir/tests/conftest.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" "py: a result with no units is still checked (#1498)"
    assert_not_contains "$VERIFY_OUT" "split-loc-drift" \
        "py: the same rule holds in a file with no units (#1498)"
    # With no unit after it, a region marker still runs to the end of the file.
    command printf 'import pytest\n\nif __name__ == "__main__":\n    pytest.main()\nLIMIT = 3\n' >"$dir/tests/conftest.py"
    SPLIT_LOC_TOLERANCE=0 run_verify "$dir/before.py" "$dir/src/lib.py" "$dir/tests/conftest.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split lost 1 production LOC: 5 before, 4 across" \
        "py: a marker in a file with no units covers its tail (#1498)"

    # A helper that only a region banner puts among the tests. It carries no test
    # mark of its own, so it must be judged by the original's LOC, not its header.
    helper='helper() {\n    echo 1\n    echo 2\n    echo 3\n}\n'
    tests='test_a() {\n    helper\n}\n'
    command printf "keep() {\n    echo a\n    echo b\n    echo c\n}\n\n# --- tests ---\n$helper\n$tests" >"$dir/before.sh"
    command printf 'keep() {\n    echo a\n    echo b\n    echo c\n}\n' >"$dir/src/lib.sh"
    command printf 'keep() {\n    :\n}\n' >"$dir/src/gutted.sh"
    command printf "$helper\n$tests" >"$dir/tests/t.sh"
    SPLIT_LOC_TOLERANCE=1 run_verify "$dir/before.sh" "$dir/src/gutted.sh" "$dir/tests/t.sh"
    assert_parity
    assert_contains "$VERIFY_OUT" "split lost 2 production LOC: 5 before, 3 across" \
        "sh: a helper from under a test banner does not mask a dropped body (#1498)"
    SPLIT_LOC_TOLERANCE=0 run_verify "$dir/before.sh" "$dir/src/lib.sh" "$dir/tests/t.sh"
    assert_parity
    assert_contains "$VERIFY_OUT" "5 -> 5 production LOC" \
        "sh: the sound split of the same shape is exact (#1498)"
    command printf '#[cfg(test)]\nuse lib::alpha;\nuse std::fmt;\n\n#[test]\nfn t_1() {\n    assert!(true);\n}\n' >"$dir/tests/integration.rs"
    command printf 'pub fn alpha() {\n%s}\n\n#[cfg(test)]\nmod tests {\n    use super::*;\n\n    #[test]\n    fn t_1() {\n        assert!(true);\n    }\n}\n' "$(command printf "$body")
" >"$dir/before.rs"
    SPLIT_LOC_TOLERANCE=0 run_verify "$dir/before.rs" "$dir/src/lib.rs" "$dir/tests/integration.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "10 -> 10 production LOC" \
        "rust: use lines and the first #[test] are not production (#1498)"

    # A test helper that shares its name with a production unit is matched as that
    # unit. The split is still not verified: its container is reported lost.
    command printf 'pub fn config() -> u32 {\n    1\n}\n\npub fn alpha() {\n    a();\n    b();\n}\n\n#[cfg(test)]\nmod tests {\n    fn config() -> u32 {\n        2\n    }\n    #[test]\n    fn t_1() {\n        assert!(config() == 2);\n    }\n}\n' >"$dir/before.rs"
    command printf 'pub fn config() -> u32 {\n    1\n}\n\npub fn alpha() {\n}\n' >"$dir/src/gutted.rs"
    command printf 'fn config() -> u32 {\n    2\n}\n#[test]\nfn t_1() {\n    assert!(config() == 2);\n}\n' >"$dir/tests/integration.rs"
    SPLIT_LOC_TOLERANCE=0 run_verify "$dir/before.rs" "$dir/src/gutted.rs" "$dir/tests/integration.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" "rust: a name collision reports the container (#1498)"
    assert_not_contains "$VERIFY_OUT" "split-verified" "rust: a name collision never verifies a loss (#1498)"

    # A setup call ahead of the first unit is no unit, so it is judged line by
    # line. Its `});` lines also occur in the original, and must not count for it.
    command printf 'function alpha() {\n  a(() => {\n    x();\n  });\n  b(() => {\n    y();\n  });\n}\n' >"$dir/before.js"
    command printf 'function alpha() {\n}\n' >"$dir/src/gutted.js"
    command printf "beforeEach(() => {\n  one(() => {\n    ok(1);\n  });\n  two(() => {\n    ok(2);\n  });\n});\n\ndescribe('alpha', () => {\n  ok(3);\n});\n" >"$dir/tests/lib.test.js"
    SPLIT_LOC_TOLERANCE=5 run_verify "$dir/before.js" "$dir/src/gutted.js" "$dir/tests/lib.test.js"
    assert_parity
    assert_contains "$VERIFY_OUT" "split lost 6 production LOC: 8 before, 2 across" \
        "js: closing brackets of a moved setup call do not mask a dropped body (#1498)"

    # The closing bracket of a constant that did move goes with it, and counts.
    command printf 'LIMITS = [\n    1,\n]\n\n\ndef alpha():\n    a = 1\n    b = 2\n    return a + b\n' >"$dir/before.py"
    command printf 'import pytest\n\nLIMITS = [\n    1,\n]\n\n\ndef test_a():\n    assert LIMITS\n' >"$dir/tests/test_lib.py"
    SPLIT_LOC_TOLERANCE=0 run_verify "$dir/before.py" "$dir/src/lib.py" "$dir/tests/test_lib.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "7 -> 7 production LOC" \
        "py: a constant that moved counts with its closing bracket (#1498)"

    # Markdown has no test units: its sections under a test path (`spec/`) are
    # prose that still counts, in both runtimes.
    command mkdir -p "$dir/docs/spec"
    command printf '# Guide\n\nIntro.\n\n## Setup\n\nOne.\nTwo.\n\n## Usage\n\nThree.\nFour.\n' >"$dir/before.md"
    command printf '# Guide\n\nIntro.\n[Details](spec/detail.md)\n' >"$dir/docs/guide.md"
    command printf '## Setup\n\nOne.\nTwo.\n\n## Usage\n\nThree.\nFour.\n' >"$dir/docs/spec/detail.md"
    SPLIT_LOC_TOLERANCE=1 run_verify "$dir/before.md" "$dir/docs/guide.md" "$dir/docs/spec/detail.md"
    assert_parity
    assert_contains "$VERIFY_OUT" "8 -> 9 production LOC" \
        "md: sections moved under spec/ still count (#1498)"
}

# production_loc() is this tool's OWN measurement loop, outside the shared
# unit-segmenters-awk region — so the sync gate cannot see it, and #727's
# unit-bounded test-region sweep had to be applied here as a fourth sibling
# ([[harden-one-knob-grep-every-sibling]]). Unbounded, a mid-file
# `#[cfg(test)] mod tests` excluded every production unit after it: measured on
# this fixture, 3 -> 10 production LOC instead of 9 -> 10. A phantom seven-line
# GAIN, which is what would mask a real loss on the LOC-conservation check.
test_rust_midfile_test_region_in_production_loc() {
    local orig kept moved
    orig="$WORKDIR/rs-mid-orig.rs"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    #[test]\n    fn t_one() {\n        assert!(true);\n    }\n}\n\n'
        command printf 'pub fn beta() -> u32 {\n    2\n}\n\n'
        command printf 'pub fn gamma() -> u32 {\n    3\n}\n'
    } >"$orig"

    kept="$WORKDIR/rs-mid-kept.rs"
    {
        command printf 'use beta::{beta, gamma};\n\n'
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    #[test]\n    fn t_one() {\n        assert!(true);\n    }\n}\n'
    } >"$kept"

    moved="$WORKDIR/rs-mid-beta.rs"
    {
        command printf 'pub fn beta() -> u32 {\n    2\n}\n\n'
        command printf 'pub fn gamma() -> u32 {\n    3\n}\n'
    } >"$moved"

    run_verify "$orig" "$kept" "$moved"
    assert_parity
    # The ORIGINAL side must measure 9, not 3 — the test module alone is
    # excluded, not everything after it. Asserting the rendered number rather
    # than merely "verified": both the fixed and unbounded impls report
    # verified here, and only the LOC figure tells them apart.
    assert_contains "$VERIFY_OUT" "9 -> 10 production LOC" \
        "rust: a mid-file test module excludes only itself in production_loc()"
    # 4, not 3, since #1495: the `mod tests` module is a unit too. It moved
    # intact here, so it counts toward the preserved set as a test unit.
    assert_contains "$VERIFY_OUT" "all 4 top-level unit(s) preserved (1 test)" \
        "rust: units after a mid-file test module survive split verification"
}

# --- check 1: LOC conservation -----------------------------------------------
# Uses a LARGE drop so the loss clears the boilerplate tolerance — the tolerance
# exists precisely so a few import/mod/__init__ lines are not reported as drift.
test_loc_drift_is_detected() {
    local orig="$WORKDIR/big-orig.py" kept="$WORKDIR/big-kept.py" moved="$WORKDIR/big-moved.py" i
    : >"$orig"
    i=0
    while [ "$i" -lt 100 ]; do
        command printf 'def unit_%d(x):\n    return x + %d\n' "$i" "$i" >>"$orig"
        i=$((i + 1))
    done
    command printf 'from moved import unit_0\n' >"$kept"
    # Only the first 10 units survive: ~180 production LOC dropped, far past the
    # 40-line default tolerance.
    : >"$moved"
    i=0
    while [ "$i" -lt 10 ]; do
        command printf 'def unit_%d(x):\n    return x + %d\n' "$i" "$i" >>"$moved"
        i=$((i + 1))
    done

    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-loc-drift" "a large content drop is reported as LOC drift"
    assert_contains "$VERIFY_OUT" "production LOC" "the evidence quantifies the loss"
}

# --- the tolerance is real: boilerplate does NOT trip the LOC check ----------
# Without this, the LOC check could be a bare equality test and the previous case
# would still pass — while every real split (which adds imports) reported drift.
test_boilerplate_does_not_trip_loc_check() {
    setup_code_fixtures
    run_verify "$ORIG" "$KEPT" "$MOVED"
    assert_parity
    assert_not_contains "$VERIFY_OUT" "split-loc-drift" \
        "import/re-export boilerplate does not count as lost content"
}
