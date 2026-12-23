# shellcheck shell=bash
# Rust `#[cfg(test)]` modules: moved out to tests.rs or tests/ (#1495,
# #1497), and a name shared by a production and a test module (#1586).
#
# Split-verify suite fragment (#1499), sourced by tests/validate-split-verify.sh.

# A production `mod helpers` beside a `#[cfg(test)] mod helpers` (#1586). Names
# were compared as one set, so one survivor settled both and a lost module
# read as `split-verified` in BOTH runtimes; parity could not see it. Each case
# therefore asserts the row's content.
test_shared_production_and_test_name() {
    local dir="$WORKDIR/shared-name" attr kept
    local prod='mod helpers {\n    fn prod_only() {}\n}\n'
    local cfgtest='#[cfg(test)]\nmod helpers {\n    #[test]\n    fn t_one() {}\n}\n'
    command mkdir -p "$dir/src" "$dir/tests"
    command printf 'pub fn alpha() {}\n' >"$dir/src/lib.rs"
    command printf "pub fn alpha() {}\n\n$prod" >"$dir/src/prod.rs"
    command printf "pub fn alpha() {}\n\n$cfgtest" >"$dir/src/test.rs"
    command printf 'pub fn alpha() {\n    helpers::prod_only()\n}\n' >"$dir/src/calls.rs"
    command printf '#[test]\nfn t_one() {}\n' >"$dir/tests/use.rs"
    command printf 'mod helpers {\n    #[test]\n    fn t_one() {}\n}\n' >"$dir/tests/plain.rs"

    # The issue's repro, bare and as real code spells it.
    for attr in '' '#[cfg(not(test))]\n'; do
        command printf "pub fn alpha() {}\n\n$attr$prod\n$cfgtest" >"$dir/before.rs"
        run_verify "$dir/before.rs" "$dir/src/lib.rs" "$dir/tests/use.rs"
        assert_parity
        assert_contains "$VERIFY_OUT" "split-unit-lost" \
            "shared name: moved test members do not vouch for production '$attr' (#1586)"
        assert_contains "$VERIFY_OUT" "1 top-level unit(s) present before the split are absent after: helpers (production)" \
            "shared name: the lost production module is named '$attr' (#1586)"
        assert_not_contains "$VERIFY_OUT" "split-verified" \
            "shared name: a lost production module is not verified '$attr' (#1586)"
        assert_not_contains "$VERIFY_OUT" "split-fanin-dangling" \
            "shared name: an unreferenced lost module dangles nothing '$attr' (#1586)"
    done

    # A caller left behind dangles once no `helpers` is defined at all.
    run_verify "$dir/before.rs" "$dir/src/calls.rs" "$dir/tests/use.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "unit 'helpers' is still referenced" \
        "shared name: a caller of the lost production module dangles (#1586)"

    # The test MODULE surviving under its own name does not vouch either:
    # marked, or unmarked under tests/ where the path says test.
    run_verify "$dir/before.rs" "$dir/src/test.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: helpers (production)" \
        "shared name: a surviving #[cfg(test)] module is not production (#1586)"
    assert_not_contains "$VERIFY_OUT" "split-fanin-dangling" \
        "shared name: a name the other kind still defines gets no dangling row (#1586)"
    run_verify "$dir/before.rs" "$dir/src/lib.rs" "$dir/tests/plain.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: helpers (production)" \
        "shared name: an unmarked module under tests/ is not production (#1586)"

    # The mirror loss: production survives, the test module is dropped.
    run_verify "$dir/before.rs" "$dir/src/prod.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: helpers (test)" \
        "shared name: a surviving production module does not vouch for the tests (#1586)"

    # Both gone: one name, no qualifier.
    run_verify "$dir/before.rs" "$dir/src/lib.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "1 top-level unit(s) present before the split are absent after: helpers	HIGH" \
        "shared name: losing both kinds names the unit once (#1586)"

    # Counters: every sound way to keep both verifies.
    run_verify "$dir/before.rs" "$dir/src/prod.rs" "$dir/tests/use.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "shared name: production kept and tests dissolved verifies (#1586)"
    assert_contains "$VERIFY_OUT" "1 test container(s) verified by their members" \
        "shared name: the dissolved test module is counted as member-vouched (#1586)"
    run_verify "$dir/before.rs" "$dir/src/prod.rs" "$dir/tests/plain.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "shared name: production kept and the test module moved whole verifies (#1586)"
    assert_not_contains "$VERIFY_OUT" "verified by their members" \
        "shared name: a test module moved whole needs no member vouching (#1586)"
    run_verify "$dir/before.rs" "$dir/before.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "shared name: an unchanged file verifies (#1586)"

    # A test-file original moves production helpers to test paths too, so the
    # path must not turn them into tests.
    command cp "$dir/before.rs" "$dir/tests/before.rs"
    command cp "$dir/src/prod.rs" "$dir/tests/prod.rs"
    run_verify "$dir/tests/before.rs" "$dir/tests/prod.rs" "$dir/tests/use.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "shared name: production kept under tests/ verifies for a test-file original (#1586)"
    # The usual spelling: the original is a snapshot outside tests/, so only the
    # results, all at test paths, say it was a test file.
    run_verify "$dir/before.rs" "$dir/tests/prod.rs" "$dir/tests/use.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "shared name: a snapshot of a test file is judged by its result paths (#1586)"
    # Argument order must not decide it: a test file listed FIRST still names
    # tests while any result sits at a non-test path. The second pair splits the
    # test module in two, which hid the lost production module entirely.
    for kept in lib.rs test.rs; do
        run_verify "$dir/before.rs" "$dir/tests/plain.rs" "$dir/src/$kept"
        assert_parity
        assert_contains "$VERIFY_OUT" "absent after: helpers (production)" \
            "shared name: a test file listed first is not production, with $kept (#1586)"
    done

    # KNOWN over-reports, pinned rather than wanted (see lost_units()): the test
    # module moved unmarked to a non-test path, and a test-file snapshot with one
    # result outside tests/.
    command cp "$dir/tests/plain.rs" "$dir/src/plain.rs"
    run_verify "$dir/before.rs" "$dir/src/prod.rs" "$dir/src/plain.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: helpers (test)" \
        "shared name: KNOWN over-report, an unmarked test module at a non-test path (#1586)"
    command printf "$prod\n$cfgtest" >"$dir/tests/both.rs"
    run_verify "$dir/before.rs" "$dir/tests/both.rs" "$dir/src/lib.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: helpers (production)" \
        "shared name: KNOWN over-report, a test-file snapshot with a non-test result (#1586)"
    # The same split with the original at its REAL test path verifies: only the
    # original's own path separates this pair.
    run_verify "$dir/tests/before.rs" "$dir/tests/both.rs" "$dir/src/lib.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "shared name: a test-path original is a test file whatever its results (#1586)"

    # Not only `mod` pairs: a test-only impl beside its production struct.
    command printf 'struct Foo {\n    x: u8,\n}\n\n#[cfg(test)]\nimpl Foo {\n    fn fixture() -> u8 { 1 }\n}\n' >"$dir/foo.rs"
    command printf 'struct Foo {\n    x: u8,\n}\n' >"$dir/src/foo.rs"
    command printf '#[cfg(test)]\nimpl Foo {\n    fn fixture() -> u8 { 1 }\n}\n' >"$dir/src/fixture.rs"
    run_verify "$dir/foo.rs" "$dir/src/foo.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: Foo (test)" \
        "shared name: a dropped test impl is not vouched for by its struct (#1586)"
    run_verify "$dir/foo.rs" "$dir/src/foo.rs" "$dir/src/fixture.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "shared name: a struct and its test impl in two files verify (#1586)"

    # Swift classifies by its own regexes: an XCTestCase class beside a
    # production extension of the same name.
    local class='class FooTests: XCTestCase {\n    func testOne() {}\n}\n'
    local ext='extension FooTests {\n    func helper() {}\n}\n'
    command printf "$class\n$ext" >"$dir/foo.swift"
    command printf "$class" >"$dir/src/class.swift"
    command printf "$ext" >"$dir/src/ext.swift"
    run_verify "$dir/foo.swift" "$dir/src/class.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: FooTests (production)" \
        "shared name: swift, a dropped extension is not vouched for by its test class (#1586)"
    run_verify "$dir/foo.swift" "$dir/src/ext.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: FooTests (test)" \
        "shared name: swift, a dropped test class is not vouched for by its extension (#1586)"
    run_verify "$dir/foo.swift" "$dir/src/class.swift" "$dir/src/ext.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "shared name: swift, the class and its extension in two files verify (#1586)"

    # A mixed list keeps its order, its qualifiers and the overflow count.
    command printf "$prod\n$cfgtest\nmod util {\n    fn u() {}\n}\n\n#[cfg(test)]\nmod util {\n    #[test]\n    fn t_two() {}\n}\n\nfn a1() {}\n\nfn b2() {}\n\nfn c3() {}\n\nfn z9() {}\n" >"$dir/many.rs"
    command printf "$cfgtest\nmod util {\n    fn u() {}\n}\n" >"$dir/src/many.rs"
    run_verify "$dir/many.rs" "$dir/src/many.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "6 top-level unit(s) present before the split are absent after: a1, b2, c3, helpers (production), util (test) (+1 more)" \
        "shared name: a mixed loss list keeps order, qualifiers and overflow (#1586)"
}

# Since #1495 an inline `#[cfg(test)] mod tests { ... }` is a unit named
# `tests`. The idiomatic extraction leaves `mod tests;` behind and moves the
# body to tests.rs with no `mod tests` header, so the declaration form must
# still define the name, or every such split reads as a lost unit.
test_rust_mod_tests_extraction_verifies() {
    local dir="$WORKDIR/rs-modtests"
    command mkdir -p "$dir/src/lib"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    use super::*;\n    #[test]\n    fn t_one() {\n        assert_eq!(alpha(), 1);\n    }\n}\n'
    } >"$dir/before.rs"
    command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n#[cfg(test)]\nmod tests;\n' >"$dir/src/lib.rs"
    command printf 'use super::*;\n#[test]\nfn t_one() {\n    assert_eq!(alpha(), 1);\n}\n' >"$dir/src/lib/tests.rs"
    run_verify "$dir/before.rs" "$dir/src/lib.rs" "$dir/src/lib/tests.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a mod tests; extraction to tests.rs verifies (#1495)"
    assert_contains "$VERIFY_OUT" "all 2 top-level unit(s) preserved (1 test)" \
        "rust: the declaration form keeps the tests unit defined (#1495)"
    # The container's own name survived, so nothing needed vouching (#1497).
    assert_not_contains "$VERIFY_OUT" "verified by their members" \
        "rust: a surviving container name is not counted as member-vouched (#1497)"
}

test_rust_inline_tests_moved_to_integration() {
    # The other idiomatic restructure (#1497): the inline module is DELETED and
    # its #[test] fns move to an integration file under tests/, so the unit
    # `tests` vanishes although no test was lost. Its members vouch for it.
    local dir="$WORKDIR/rs-integration"
    command mkdir -p "$dir/src" "$dir/tests"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    use super::*;\n    #[test]\n    fn t_one() {\n        assert_eq!(alpha(), 1);\n    }\n}\n'
    } >"$dir/before.rs"
    command printf 'pub fn alpha() -> u32 {\n    1\n}\n' >"$dir/src/lib.rs"
    command printf 'use mycrate::alpha;\n#[test]\nfn t_one() {\n    assert_eq!(alpha(), 1);\n}\n' >"$dir/tests/integration.rs"
    run_verify "$dir/before.rs" "$dir/src/lib.rs" "$dir/tests/integration.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: inline tests moved to tests/ verify (#1497)"
    assert_contains "$VERIFY_OUT" "1 test container(s) verified by their members" \
        "rust: the evidence names the container its members vouched for (#1497)"

    # Counter: t_one never reached the integration file -> still lost.
    command printf 'use mycrate::alpha;\n' >"$dir/tests/dropped.rs"
    run_verify "$dir/before.rs" "$dir/src/lib.rs" "$dir/tests/dropped.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "rust: a dropped moved test still reports the container lost (#1497)"
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: the lost container is named (#1497)"

    # Counter: EVERY member must survive, not only #[test] fns — a helper
    # dropped on the way out keeps the container reported.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    use super::*;\n    fn helper() -> u32 {\n        1\n    }\n'
        command printf '    #[test]\n    fn t_one() {\n        assert_eq!(alpha(), helper());\n    }\n}\n'
    } >"$dir/before-helper.rs"
    run_verify "$dir/before-helper.rs" "$dir/src/lib.rs" "$dir/tests/integration.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a dropped nested helper keeps the container lost (#1497)"

    # Counter: a name that was ALREADY top-level before the split cannot vouch.
    # The nested `helper` is dropped while an unrelated top-level `helper`
    # survives; a name-only match would report this loss as verified.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\npub fn helper() -> u32 {\n    2\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    use super::*;\n    fn helper() -> u32 {\n        1\n    }\n'
        command printf '    #[test]\n    fn t_one() {\n        assert_eq!(alpha(), helper());\n    }\n}\n'
    } >"$dir/before-collide.rs"
    command printf 'pub fn alpha() -> u32 {\n    1\n}\n\npub fn helper() -> u32 {\n    2\n}\n' >"$dir/src/lib-collide.rs"
    run_verify "$dir/before-collide.rs" "$dir/src/lib-collide.rs" "$dir/tests/integration.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a surviving same-named top-level unit cannot vouch for a dropped member (#1497)"

    # Counter: an EMPTY test module has no members and vouches for nothing.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    use super::*;\n}\n'
    } >"$dir/before-empty.rs"
    run_verify "$dir/before-empty.rs" "$dir/src/lib.rs" "$dir/tests/integration.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: an empty test module removed is still reported lost (#1497)"

    # Counter: only a #[cfg(test)] module is a test container — a plain
    # `mod helpers` whose fn moved elsewhere is still a lost unit.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf 'mod helpers {\n    fn t_one() {}\n}\n'
    } >"$dir/before-plain.rs"
    run_verify "$dir/before-plain.rs" "$dir/src/lib.rs" "$dir/tests/integration.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: helpers" \
        "rust: a non-test module is not eligible for member vouching (#1497)"

    # ...including one that merely FOLLOWS a #[cfg(test)] on a non-unit item
    # (#1511): the attribute marks the import, so `helpers` stays production.
    # The result holds the member line verbatim, so a container WOULD verify:
    # pre-fix this deleted module was reported as a clean split.
    local item
    command printf '#[test]\nfn t_one() {}\n' >"$dir/tests/use.rs"
    for item in '#[cfg(test)]\nuse std::fmt;' '#[cfg(test)] use std::fmt;' '#[allow(unused)]\n#[cfg(test)]\nuse std::fmt;'; do
        {
            command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
            command printf '%b\n' "$item"
            command printf 'mod helpers {\n    fn t_one() {}\n}\n'
        } >"$dir/before-use.rs"
        run_verify "$dir/before-use.rs" "$dir/src/lib.rs" "$dir/tests/use.rs"
        assert_parity
        assert_contains "$VERIFY_OUT" "absent after: helpers" \
            "rust: a module after '$item' is not a test container (#1511)"
        # Kept intact, it counts as production in LOC and in the unit tally.
        run_verify "$dir/before-use.rs" "$dir/before-use.rs"
        assert_parity
        assert_contains "$VERIFY_OUT" "all 2 top-level unit(s) preserved, " \
            "rust: a module after '$item' is not a test unit (#1511)"
    done

    # Attribute and module on one line, in either attribute order: still a test
    # container, so an intact move verifies and a dropped member is reported.
    command printf '#[test] fn t_one() {}\n#[test] fn t_two() {}\n' >"$dir/tests/line.rs"
    for item in '#[cfg(test)]' '#[allow(dead_code)] #[cfg(test)]'; do
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n%s mod tests {\n    #[test] fn t_one() {}\n    #[test] fn t_two() {}\n}\n' "$item" >"$dir/before-line.rs"
        run_verify "$dir/before-line.rs" "$dir/src/lib.rs" "$dir/tests/line.rs"
        assert_parity
        assert_contains "$VERIFY_OUT" "1 test container(s) verified by their members" \
            "rust: a same-line '$item' mod is a test container (#1511)"
        run_verify "$dir/before-line.rs" "$dir/src/lib.rs" "$dir/tests/use.rs"
        assert_parity
        assert_contains "$VERIFY_OUT" "absent after: tests" \
            "rust: a member lost from a same-line '$item' mod is reported (#1511)"
    done

    # The LOC tally: a spent marker excludes nothing, and the real one is read
    # even when it is not first on its line.
    command printf 'pub fn alpha() -> u32 {\n    1\n}\n#[cfg(test)]\nuse std::fmt;\nthread_local! {\n    static X: u32 = 1;\n}\n#[allow(dead_code)] #[cfg(test)]\nmod tests {\n    fn t_one() {}\n}\n' >"$dir/before-marker.rs"
    run_verify "$dir/before-marker.rs" "$dir/before-marker.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "8 -> 8 production LOC" \
        "rust: only the marked module leaves production LOC (#1511)"
    command printf 'pub fn alpha() -> u32 {\n    1\n}\n#[cfg(test)]\nproptest! {\n    fn p() {}\n}\ncheck!(alpha, 1);\n' >"$dir/before-block.rs"
    run_verify "$dir/before-block.rs" "$dir/before-block.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "4 -> 4 production LOC" \
        "rust: a marked macro block leaves production LOC (#1511)"

    # The two container walks must apply the rule too. A production module and a
    # real test module sharing a name are the only shape that shows it: the test
    # one makes the name eligible, so a walk that also boxed the production one
    # would demand its members. PARITY ONLY: that the lost production module goes
    # unreported here is a separate, older defect of matching units by name.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nuse std::fmt;\nmod helpers {\n    fn prod_only() {}\n}\n\n'
        command printf '#[cfg(test)]\nmod helpers {\n    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before-dup.rs"
    run_verify "$dir/before-dup.rs" "$dir/src/lib.rs" "$dir/tests/use.rs"
    assert_parity

    # Check 3 (fan-in) honors preservation too. The result still MENTIONS the
    # container name (`tests` in a comment), so the fan-in loop reaches the
    # preserved skip; without it a fully-moved module reads as dangling.
    # `pub(crate)` pins the visibility arm of the mod-header pattern as well.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\npub(crate) mod tests {\n    #[test]\n    fn t_one() {\n        assert_eq!(alpha(), 1);\n    }\n}\n'
    } >"$dir/before-pub.rs"
    command printf '// moved from mod tests\nuse mycrate::alpha;\n#[test]\nfn t_one() {\n    assert_eq!(alpha(), 1);\n}\n' >"$dir/tests/mentioned.rs"
    run_verify "$dir/before-pub.rs" "$dir/src/lib.rs" "$dir/tests/mentioned.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a preserved pub(crate) container that is still mentioned verifies (#1497)"
    assert_not_contains "$VERIFY_OUT" "split-fanin-dangling" \
        "rust: a preserved container is exempt from the fan-in check (#1497)"

    # Counter: the same mention with the member dropped dangles again.
    command printf '// moved from mod tests\nuse mycrate::alpha;\n' >"$dir/tests/mentioned-dropped.rs"
    run_verify "$dir/before-pub.rs" "$dir/src/lib.rs" "$dir/tests/mentioned-dropped.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "unit 'tests' is still referenced after the split" \
        "rust: an unpreserved container that is still mentioned dangles (#1497)"

    # A fully-moved `tests` must not vouch for a sibling `more` whose member
    # was dropped. Both are reported: their shared `#[test]` line is demanded
    # once per occurrence in the original and the split left only one, so the
    # content check cannot attribute the loss — an over-report, never a miss.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    #[test]\n    fn t_one() {}\n}\n\n'
        command printf '#[cfg(test)]\nmod more {\n    #[test]\n    fn t_two() {}\n}\n'
    } >"$dir/before-two.rs"
    run_verify "$dir/before-two.rs" "$dir/src/lib.rs" "$dir/tests/integration.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: more, tests" \
        "rust: a dropped member in one container is reported, never hidden by a sibling (#1497)"

    # Counter: a member name repeated across containers cannot be vouched for
    # by ONE surviving unit. Both modules define `setup`; one moves, one is
    # dropped. Set matching would vouch for both and hide the loss.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    fn setup() {}\n}\n\n'
        command printf '#[cfg(test)]\nmod proptests {\n    fn setup() {}\n}\n'
    } >"$dir/before-dup.rs"
    command printf 'fn setup() {}\n' >"$dir/tests/a.rs"
    run_verify "$dir/before-dup.rs" "$dir/src/lib.rs" "$dir/tests/a.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: proptests, tests" \
        "rust: a duplicated member name keeps every container holding it lost (#1497)"

    # Within ONE container: two nested mods each define `setup`. Since #1510
    # those members are keyed `a::setup` and `b::setup`, so this case now fails
    # on the parent-qualified keys (the results hold empty `mod a`/`mod b` and
    # a bare `setup`), not on the count rule the #1497 wording described.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    mod a {\n        fn setup() {}\n    }\n    mod b {\n        fn setup() {}\n    }\n}\n'
    } >"$dir/before-dup1.rs"
    command printf 'mod a {\n}\nmod b {\n}\nfn setup() {}\n' >"$dir/tests/b.rs"
    run_verify "$dir/before-dup1.rs" "$dir/src/lib.rs" "$dir/tests/b.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a name repeated inside one container is not vouched for twice (#1497)"

    # Another attribute between #[cfg(test)] and `mod` still marks a container,
    # and two fully-moved containers are both counted.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\n#[allow(unused_imports)]\nmod tests {\n    #[test]\n    fn t_one() {}\n}\n\n'
        command printf '#[cfg(test)]\nmod more {\n    #[test]\n    fn t_two() {}\n}\n'
    } >"$dir/before-attr.rs"
    command printf '#[test]\nfn t_one() {}\n#[test]\nfn t_two() {}\n' >"$dir/tests/both.rs"
    run_verify "$dir/before-attr.rs" "$dir/src/lib.rs" "$dir/tests/both.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "2 test container(s) verified by their members" \
        "rust: an extra attribute before mod still marks a container; both counted (#1497)"
    command printf '#[test]\nfn t_two() {}\n' >"$dir/tests/only-two.rs"
    run_verify "$dir/before-attr.rs" "$dir/src/lib.rs" "$dir/tests/only-two.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: more, tests" \
        "rust: the attributed container with a dropped member is lost (#1497)"

    # CONTENT, not only names: a test case written as a macro invocation is
    # not a unit, so dropping it while every named member moved must still be
    # reported. Its counter: the same split carrying the invocation verifies.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    fn helper() -> u32 {\n        1\n    }\n    check!(a, 1);\n}\n'
    } >"$dir/before-macro.rs"
    command printf 'fn helper() -> u32 {\n    1\n}\n' >"$dir/tests/macro-dropped.rs"
    run_verify "$dir/before-macro.rs" "$dir/src/lib.rs" "$dir/tests/macro-dropped.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a dropped macro-invocation test case keeps the container lost (#1497)"
    command printf 'fn helper() -> u32 {\n    1\n}\ncheck!(a, 1);\n' >"$dir/tests/macro-kept.rs"
    run_verify "$dir/before-macro.rs" "$dir/src/lib.rs" "$dir/tests/macro-kept.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a moved macro-invocation test case verifies (#1497)"

    # A statement starting with `*` (a dereference) is content, not a comment
    # continuation: dropping it must keep the container reported.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    #[test]\n    fn t_one() {\n        let mut n = 0;\n        let c = &mut n;\n        *c += 1;\n    }\n}\n'
    } >"$dir/before-deref.rs"
    command printf '#[test]\nfn t_one() {\n    let mut n = 0;\n    let c = &mut n;\n}\n' >"$dir/tests/deref-dropped.rs"
    run_verify "$dir/before-deref.rs" "$dir/src/lib.rs" "$dir/tests/deref-dropped.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a dropped dereference statement keeps the container lost (#1497)"

    # A module holding a helper type with an impl, moved intact, verifies
    # (#1510; pinned lost under #1497). Members keep their nesting: `new` is
    # keyed `Fixture::new` and is supplied by the moved impl, and the two
    # `Fixture` units (struct + impl) are matched by count, not as one name.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    struct Fixture {\n        v: u32,\n    }\n'
        command printf '    impl Fixture {\n        fn new() -> Self {\n            Fixture { v: 1 }\n        }\n    }\n'
        command printf '    #[test]\n    fn t_one() {\n        assert_eq!(Fixture::new().v, 1);\n    }\n}\n'
    } >"$dir/before-impl.rs"
    {
        command printf 'struct Fixture {\n    v: u32,\n}\n'
        command printf 'impl Fixture {\n    fn new() -> Self {\n        Fixture { v: 1 }\n    }\n}\n'
        command printf '#[test]\nfn t_one() {\n    assert_eq!(Fixture::new().v, 1);\n}\n'
    } >"$dir/tests/impl.rs"
    run_verify "$dir/before-impl.rs" "$dir/src/lib.rs" "$dir/tests/impl.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a helper struct + impl moved intact verifies (#1510)"
    assert_contains "$VERIFY_OUT" "1 test container(s) verified by their members" \
        "rust: the helper-type container is vouched for by its members (#1510)"

    # Counter: `impl Fixture` moves gutted and `new` lands in a DIFFERENT impl,
    # so every body line survives and only the parent-qualified key
    # (`Fixture::new` vs `Other::new`) sees the loss. A plain gutting that drops
    # `new` outright is also caught by the body-line clause alone; this case
    # is built so only #1510's keying can fail it (#1510 AC2).
    {
        command printf 'struct Fixture {\n    v: u32,\n}\n'
        command printf 'impl Fixture {\n}\n'
        command printf 'impl Other {\n    fn new() -> Self {\n        Fixture { v: 1 }\n    }\n}\n'
        command printf '#[test]\nfn t_one() {\n    assert_eq!(Fixture::new().v, 1);\n}\n'
    } >"$dir/tests/impl-gutted.rs"
    run_verify "$dir/before-impl.rs" "$dir/src/lib.rs" "$dir/tests/impl-gutted.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a gutted impl whose member moved to another parent stays lost (#1510)"

    # Counter: `new` survives only as a bare top-level fn, outside the impl. Its
    # body lines all survive, so only the qualified key can see that a bare
    # name is not the nested member (#1510).
    {
        command printf 'struct Fixture {\n    v: u32,\n}\n'
        command printf 'impl Fixture {\n}\n'
        command printf 'fn new() -> Self {\n    Fixture { v: 1 }\n}\n'
        command printf '#[test]\nfn t_one() {\n    assert_eq!(Fixture::new().v, 1);\n}\n'
    } >"$dir/tests/impl-bare.rs"
    run_verify "$dir/before-impl.rs" "$dir/src/lib.rs" "$dir/tests/impl-bare.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a bare top-level fn cannot vouch for a nested impl member (#1510)"

    # Counter: the struct stops being a top-level unit (its lines survive inside
    # `mod inner`), the impl moves intact -> lost. Body lines all survive, so
    # only the count rule fails it: `Fixture` is demanded twice and one
    # top-level copy cannot vouch for both (#1510).
    {
        command printf 'mod inner {\n    struct Fixture {\n        v: u32,\n    }\n}\n'
        command printf 'impl Fixture {\n    fn new() -> Self {\n        Fixture { v: 1 }\n    }\n}\n'
        command printf '#[test]\nfn t_one() {\n    assert_eq!(Fixture::new().v, 1);\n}\n'
    } >"$dir/tests/impl-nostruct.rs"
    run_verify "$dir/before-impl.rs" "$dir/src/lib.rs" "$dir/tests/impl-nostruct.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a same-named struct + impl pair needs both copies (#1510)"

    # Count rule, positive side: two containers that each define `setup`
    # verify when BOTH copies moved — the pre-#1510 rule never vouched for a
    # repeated name at all (#1510).
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    fn setup() {}\n}\n\n'
        command printf '#[cfg(test)]\nmod proptests {\n    fn setup() {}\n}\n'
    } >"$dir/before-dup2.rs"
    command printf 'fn setup() {}\n' >"$dir/tests/dup-a.rs"
    command printf 'fn setup() {}\n' >"$dir/tests/dup-b.rs"
    run_verify "$dir/before-dup2.rs" "$dir/src/lib.rs" "$dir/tests/dup-a.rs" "$dir/tests/dup-b.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "2 test container(s) verified by their members" \
        "rust: a name demanded twice verifies when both copies moved (#1510)"
}
