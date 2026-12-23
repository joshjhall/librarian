# shellcheck shell=bash
# Swift and TypeScript segmenters (#728, #755), and an item on the line
# that closes a multi-line attribute (#1612; its rows cover Rust too).
#
# Split-verify suite fragment (#1499), sourced by tests/validate-split-verify.sh.

# --- Swift (#728) ------------------------------------------------------------
# split-verify is the THIRD consumer of the shared segmenter table, and the one
# whose entire job is proving no unit was lost across a split. Its own scan loop
# — not the shared awk_lib helpers — gained real control flow in #728: the
# header-first `is_attr_test` ordering and the `is_reserved_name` filter are both
# called from `production_loc()`, OUTSIDE the `shared:unit-segmenters-awk`
# region. validate-shared-scanner-sync.sh proves those HELPERS are byte-identical
# to sizing.sh's copies; it says nothing about whether this loop CALLS them
# correctly. That gap is what these cases close: the sibling suites
# (validate-decomposition-detectors.sh, validate-sizing-scanner.sh) each got
# purpose-built Swift fixtures and this one had none.
setup_swift_fixtures() {
    # Four top-level declarations plus a swift-testing unit and a `///` doc
    # comment, so the fixtures exercise the exclusion paths and not merely the
    # unit list.
    SW_ORIG="$WORKDIR/Model.swift"
    {
        command printf '/// Model doc line.\n'
        command printf 'public struct UserProfile {\n    let id: String\n}\n'
        command printf 'public struct UserSettings {\n    let theme: String\n}\n'
        command printf 'extension UserProfile: Codable {\n    func encode() {}\n}\n'
        command printf 'public func loadUser() {\n    _ = UserProfile.self\n}\n'
        command printf '@Test\nfunc testLoadsUser() {\n    _ = loadUser()\n}\n'
    } >"$SW_ORIG"

    # The post-split original: the two Users stay, the extension and loader move.
    SW_KEPT="$WORKDIR/Model-kept.swift"
    {
        command printf '/// Model doc line.\n'
        command printf 'public struct UserProfile {\n    let id: String\n}\n'
        command printf 'public struct UserSettings {\n    let theme: String\n}\n'
        command printf '@Test\nfunc testLoadsUser() {\n    _ = loadUser()\n}\n'
    } >"$SW_KEPT"

    # The Type+Concern destination — the idiomatic Swift split shape this repo
    # now recommends, so the fixture matches the advice the scanners emit.
    SW_MOVED="$WORKDIR/UserProfile+Codable.swift"
    {
        command printf 'extension UserProfile: Codable {\n    func encode() {}\n}\n'
        command printf 'public func loadUser() {\n    _ = UserProfile.self\n}\n'
    } >"$SW_MOVED"

    # LOSSY: loadUser never lands anywhere, though it is still called.
    SW_LOSSY="$WORKDIR/UserProfile+Lossy.swift"
    command printf 'extension UserProfile: Codable {\n    func encode() {}\n}\n' >"$SW_LOSSY"
}

test_swift_sound_split_verifies() {
    setup_swift_fixtures
    run_verify "$SW_ORIG" "$SW_KEPT" "$SW_MOVED"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" "swift: a sound split is reported as non-lossy (#728)"
    assert_not_contains "$VERIFY_OUT" "split-unit-lost" "swift: a sound split reports no lost units (#728)"
}

test_swift_lost_unit_is_detected() {
    setup_swift_fixtures
    run_verify "$SW_ORIG" "$SW_KEPT" "$SW_LOSSY"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" "swift: a dropped Swift declaration is reported (#728)"
    assert_contains "$VERIFY_OUT" "loadUser" "swift: the report NAMES the lost declaration (#728)"
}

# The reserved-name filter and the attribute path both live in THIS tool's loop,
# so they need a case here even though the scanners cover them too. The malformed
# `open class override` header must not become a phantom unit, and — the #728
# review finding — the `@Test` before it must not leak its mark onto the genuine
# unit that follows.
test_swift_reserved_name_and_attribute_paths() {
    local orig="$WORKDIR/Leak.swift" kept="$WORKDIR/Leak-kept.swift"
    {
        command printf '@Test\nopen class override BogusOne {\n    let x: Int\n}\n'
        command printf 'public func realProductionUnit() {\n    work()\n}\n'
        command printf 'public func secondRealUnit() {\n    work()\n}\n'
    } >"$orig"
    # Same file, so a sound split verifies — the assertion is that neither the
    # phantom unit nor a leaked test mark makes this look lossy.
    command cp "$orig" "$kept"
    run_verify "$orig" "$kept"
    assert_parity
    assert_not_contains "$VERIFY_OUT" "override" \
        "swift: no phantom unit named for a captured keyword (#728)"
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: an unchanged file with a reserved-name header still verifies (#728)"
}

# An attribute with ARGUMENTS on the header line (#1587). Absorbed into the unit
# before it, a dropped item was reported under that other unit's name, or not at
# all when the file opened with it.
test_swift_attribute_arguments_name_the_unit() {
    local orig="$WORKDIR/Attr.swift" kept="$WORKDIR/Attr-kept.swift" moved="$WORKDIR/Attr+Moved.swift"
    {
        command printf '@available(iOS 17, *) struct ModernView {\n    let id: String\n}\n'
        command printf 'func keeper() {\n    work()\n}\n'
    } >"$orig"
    command printf 'func keeper() {\n    work()\n}\n' >"$kept"
    command printf '@available(iOS 17, *) struct ModernView {\n    let id: String\n}\n' >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: a moved unit with attribute arguments verifies (#1587)"
    run_verify "$orig" "$kept"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "swift: a dropped unit with attribute arguments is lost (#1587)"
    assert_contains "$VERIFY_OUT" "ModernView" \
        "swift: the report names the unit past its attribute arguments (#1587)"

    # An indented MEMBER of a test class is matched by the same patterns. Its
    # body line survives elsewhere, so only the member's name can report it.
    command printf 'final class FooTests: XCTestCase {\n    @available(iOS 17, *) func testOld() {\n        check()\n    }\n    func testNew() {\n        check()\n    }\n}\n' >"$orig"
    command printf 'func keeper() {\n    work()\n}\n' >"$kept"
    command printf '@Test func testNew() {\n    check()\n}\nfunc other() {\n    @available(iOS 17, *) func testOlder() {\n        check()\n    }\n}\n' >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "FooTests" \
        "swift: a dropped test member with attribute arguments keeps its class lost (#1587)"

    # A NESTED member is keyed from its result unit by a second loop, which has
    # to read the arguments too.
    {
        command printf 'final class FooTests: XCTestCase {\n    struct Fixture {\n        @available(iOS 17, *) func make() {\n            check()\n        }\n    }\n}\n'
        command printf 'func keeper() {\n    work()\n}\n'
    } >"$orig"
    command printf 'struct Fixture {\n    @available(iOS 17, *) func make() {\n        check()\n    }\n}\n' >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: a nested member with attribute arguments moved intact verifies (#1587)"

    # A test attribute a comment separates from its function is still an
    # attribute, not body of the class before it.
    {
        command printf 'final class FooTests: XCTestCase {\n    func testA() {\n        check()\n    }\n}\n'
        command printf '@available(iOS 17, *) @Test(.disabled("flaky"))\n// note\nfunc helper() {\n    work()\n}\n'
    } >"$orig"
    command printf 'func helper() {\n    work()\n}\n' >"$kept"
    command printf 'func testA() {\n    check()\n}\n' >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: a standalone @Test after an attribute with arguments is not the class body before it (#1587)"

    # An attribute line above a header with arguments decorates that unit, so it
    # is not body of the class before it.
    command printf '@available(iOS 17, *) final class FooTests: XCTestCase {\n    func testA() {\n        check()\n    }\n}\n@objc\n@available(iOS 17, *) func keeper() {\n    work()\n}\n' >"$orig"
    command printf '@available(iOS 17, *) func keeper() {\n    work()\n}\n' >"$kept"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: an attribute above a header with arguments is not the class body before it (#1587)"
}

# An item on the line that CLOSES a multi-line attribute (#1612). Every walk here
# reads headers itself, so each needs the folded line.
test_item_on_the_line_closing_an_attribute() {
    local orig="$WORKDIR/Closing.swift" kept="$WORKDIR/Closing-kept.swift" moved="$WORKDIR/Closing+Moved.swift"
    local attr='@available(\n    iOS 17, *\n)' keeper='func keeper() {\n    work()\n}\n'

    # Top level: the unit is demanded by its own name.
    command printf "$keeper$attr struct ModernView {\n    let id: String\n}\n" >"$orig"
    command printf "$keeper" >"$kept"
    command printf "$attr struct ModernView {\n    let id: String\n}\n" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: a moved unit on its attribute's closing line verifies (#1612)"
    run_verify "$orig" "$kept"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "swift: a dropped unit on its attribute's closing line is lost (#1612)"
    assert_contains "$VERIFY_OUT" "ModernView" "swift: and it is named (#1612)"

    # A test class opened on a closing line is a container, and its member is
    # demanded. The member's body survives elsewhere, so only its name tells.
    # The class has its own attribute: a line repeated in the original is demanded
    # as often as it was held there.
    command printf "@objc(\n    Foo\n) final class FooTests: XCTestCase {\n    @available(\n        iOS 17, *\n    ) func testOld() {\n        check()\n    }\n    func testNew() {\n        check()\n    }\n}\n" >"$orig"
    command printf "func testNew() {\n    check()\n}\nfunc other() {\n    @available(\n        iOS 17, *\n    ) func testOlder() {\n        check()\n    }\n}\n) func testOld() {\n" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "FooTests" \
        "swift: a dropped member on its attribute's closing line keeps its class lost (#1612)"
    command printf "$attr func testOld() {\n    check()\n}\nfunc testNew() {\n    check()\n}\n" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: a class opened on a closing line is vouched for by its members (#1612)"

    # A member NESTED in another is keyed on both sides.
    command printf "final class FooTests: XCTestCase {\n    struct Fixture {\n        @available(\n            iOS 17, *\n        ) func make() {\n            check()\n        }\n    }\n}\n$keeper" >"$orig"
    command printf "struct Fixture {\n    @available(\n        iOS 17, *\n    ) func make() {\n        check()\n    }\n}\n" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: a nested member on its attribute's closing line moved intact verifies (#1612)"

    # The attribute belongs to the unit it closes on, not to the class before it.
    command printf "final class FooTests: XCTestCase {\n    func testA() {\n        check()\n    }\n}\n$attr $keeper" >"$orig"
    command printf "@available(iOS 17, *) $keeper" >"$kept"
    command printf "func testA() {\n    check()\n}\n" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: a wrapped attribute closing on a header is not the class body before it (#1612)"

    # Rust: a test module opened on the closing line, and LOC of the unit after.
    orig="$WORKDIR/closing.rs" kept="$WORKDIR/closing_kept.rs" moved="$WORKDIR/closing_moved.rs"
    command printf "fn a() {\n    x();\n}\n#[cfg(test)] #[allow(\n    dead_code\n)] mod tests {\n    #[test]\n    fn t_one() {\n        check();\n    }\n}\nfn b() {\n    z();\n}\n" >"$orig"
    command printf "fn a() {\n    x();\n}\nfn b() {\n    z();\n}\n" >"$kept"
    command printf "#[test]\nfn t_one() {\n    check();\n}\n" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a test module opened on a closing line is vouched for by its members (#1612)"
    assert_contains "$VERIFY_OUT" "non-lossy: 6 -> 7 production LOC" \
        "rust: only that module leaves production LOC (#1612)"
    run_verify "$orig" "$kept"
    assert_parity
    assert_contains "$VERIFY_OUT" "tests" \
        "rust: that module dropped with its members is lost (#1612)"

    # A bracket quoted in an earlier attribute must not hide the column-zero
    # lines after it: only the attribute the header closes decorates it. The
    # member vouches for the module by name, so only those lines can tell.
    local t_one='    #[test]\n    fn t_one() {\n        check();\n    }\n' cases='case!(one);\ncase!(two);\n'
    local t_moved='#[test]\nfn t_one() {\n    check();\n}\n' panics='#[should_panic(expected = "(")]\n' member='#[rstest(\n1\n)] fn y() {\n    work();\n}\n'
    command printf "fn b() {\n    z();\n}\n" >"$kept"
    command printf "#[cfg(test)]\nmod tests {\n$t_one$panics$cases$member" >"$orig"
    command cat "$kept" >>"$orig"
    command printf "$t_moved$panics$cases$member" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: lines between two attributes, moved intact, verify (#1612)"
    command printf "$t_moved$panics$member" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: lines dropped between two attributes are lost (#1612)"

    # The same for a wrapped attribute that opens after a modifier, so its line
    # does not start with one: lines of the class before it are still body.
    local quoted='@available(*, message: "(")\n' helper='public @B(\n    1\n) func testHelper() {}\n'
    orig="$WORKDIR/Modifier.swift" kept="$WORKDIR/Modifier-kept.swift" moved="$WORKDIR/Modifier+Moved.swift"
    command printf "$keeper" >"$kept"
    command printf "class T: XCTestCase {\n$quoted    func testA() {\n        check(1)\n        check(2)\n    }\n$helper}\n$keeper" >"$orig"
    command printf "${quoted}func testA() {\n    check(1)\n    check(2)\n}\n$helper" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: lines before a wrapped attribute after a modifier, moved intact, verify (#1612)"
    command printf "${quoted}func testA() {\n}\n$helper" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: T" \
        "swift: lines dropped before a wrapped attribute after a modifier are lost (#1612)"

    # A marker above a wrapped attribute with unindented arguments still marks the
    # module, so its members vouch for it, and a dropped body line is still lost.
    orig="$WORKDIR/unindented.rs" kept="$WORKDIR/unindented_kept.rs" moved="$WORKDIR/unindented_moved.rs"
    command printf "fn b() {\n    z();\n}\n" >"$kept"
    command printf "#[cfg(test)]\n#[allow(\ndead_code\n)] mod tests {\n$t_one$cases}\n" >"$orig"
    command cat "$kept" >>"$orig"
    command printf "$t_moved$cases" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a module marked above unindented arguments is vouched for by its members (#1612)"
    command printf "$t_moved" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: lines dropped from that module are lost (#1612)"

    # The closing line may be indented while the attribute, so the header, is not.
    command printf "#[cfg(test)]\n#[allow(dead_code,\n        unused)] mod tests {\n$t_one$cases}\n" >"$orig"
    command cat "$kept" >>"$orig"
    command printf "$t_moved$cases" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a module opened on an indented closing line, moved intact, verifies (#1612)"
    command printf "$t_moved" >"$moved"
    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: lines dropped from a module opened on an indented closing line are lost (#1612)"

    # Rust: a marked item that is NOT a unit. Only the LOC figure can tell, and
    # each row fails when a different read of the folded line is dropped: the
    # marker itself, the item that spends it, and the block that item opens.
    local label loc between
    while IFS='|' read -r label loc between; do
        command printf 'fn a() {\n    x();\n}\n%b\n' "$between" >"$kept"
        command printf 'fn b() {\n    z();\n}\n' >"$moved"
        command cat "$kept" "$moved" >"$orig"
        run_verify "$orig" "$kept" "$moved"
        assert_parity
        assert_contains "$VERIFY_OUT" "non-lossy: $loc -> $loc production LOC" "rust: $label (#1612)"
    done <<'EOF'
a wrapped cfg(test) excludes the module it closes on|6|#[cfg(\n    test\n)] mod tests {\n    y();\n}
a wrapped cfg(test) excludes the macro block it closes on|6|#[cfg(\n    test\n)] proptest! {\n    y();\n}
an import on a closing line spends the marker before a macro block|12|#[cfg(test)] #[allow(\n    unused\n)] use std::fmt;\ncheck! {\n    y();\n}
a compound cfg(all(test, ..)) excludes its macro block|6|#[cfg(all(test, unix))]\nproptest! {\n    y();\n}
cfg(any(test, ..)) leaves its macro block in production|10|#[cfg(any(test, unix))]\nproptest! {\n    y();\n}
a macro block opened after a wrapped string is excluded|6|#[cfg(test)] #[doc = "a\n    b"] proptest! {\n    y();\n}
EOF
}

# --- TypeScript (#755) -------------------------------------------------------
# #726 gave split-verify a `ts` arm — in is_unit_header/unit_name inside the
# shared:unit-segmenters-awk region on the bash side, and transitively via
# sizing.py -> loc_engine.py's UNIT_RE["ts"] on the python side — and this suite
# gained no .ts fixture at all. Neither neighbouring gate covers it:
#
#   - validate-shared-scanner-sync.sh proves the `ts` copy here is BYTE-IDENTICAL
#     to sizing.sh's. That is a textual property. Three copies wrong in the same
#     way still compare equal ([[parity-gate-hides-shared-defect]]).
#   - validate-python-ports.sh is scoped to sizing.{py,sh}'s own TSV output and
#     never invokes split-verify — its argv is `<original> <post-split>
#     [results...]`, not a file list. That is the same reason #754's corpus
#     fixture could not reach this tool, and why that issue needed its own case
#     here too.
#
# It matters more for ts than for most languages: #726 made the `types/` dir +
# re-exporting barrel the recommended TS remedy, so a types.ts broken into domain
# modules is now the split shape a decomposition-seam row is MOST likely to hand
# this tool — and it was the one shape never tested.
#
# THE SOUND ARM ASSERTS THE UNIT COUNT, NOT MERELY `split-verified`. Measured by
# reverting the ts arm on a scratch copy: the sound split still reports
# `split-verified`, because with no ts segmenter NOTHING is a unit and nothing
# can be missing — the only tell is the count falling from `all 4` to `all 0`.
# An arm asserting just `split-verified` would pass with AND without the fix
# ([[fixture-must-express-the-divergent-case]]). The lossy arm needs no such care:
# reverting turns a genuinely dropped `type Theme` into a clean `split-verified`.
#
# The declaration mix is deliberate. `interface`/`type`/`enum` are the type-level
# forms the ts arm added OVER the js arm; `function` is the one form js would also
# catch. A fixture of only functions would pass on a tool that classified .ts as
# js, and so could not tell the two arms apart.
setup_ts_fixtures() {
    # The pre-split original: three type-level declarations plus a function that
    # consumes one of them.
    TS_ORIG="$WORKDIR/types.ts"
    {
        command printf 'export interface UserProfile {\n  id: string;\n}\n\n'
        command printf 'export type Theme = "dark" | "light";\n\n'
        command printf 'export enum Role {\n  Admin,\n  Guest,\n}\n\n'
        command printf 'export function describeUser(u: UserProfile): string {\n  return u.id;\n}\n'
    } >"$TS_ORIG"

    # The post-split original: a re-exporting barrel plus the function that
    # stayed — the types/ + barrel shape #726 recommends. It names Theme, so a
    # Theme that lands nowhere leaves a live reference dangling.
    TS_KEPT="$WORKDIR/types-kept.ts"
    {
        command printf 'export type { UserProfile, Theme } from "./user";\n'
        command printf 'export { Role } from "./user";\n\n'
        command printf 'import type { UserProfile } from "./user";\n\n'
        command printf 'export function describeUser(u: UserProfile): string {\n  return u.id;\n}\n'
    } >"$TS_KEPT"

    # The domain module the three type-level declarations moved into.
    TS_MOVED="$WORKDIR/user.ts"
    {
        command printf 'export interface UserProfile {\n  id: string;\n}\n\n'
        command printf 'export type Theme = "dark" | "light";\n\n'
        command printf 'export enum Role {\n  Admin,\n  Guest,\n}\n'
    } >"$TS_MOVED"

    # LOSSY: `type Theme` never made it into the destination, while the barrel
    # still re-exports it.
    TS_LOSSY="$WORKDIR/user-lossy.ts"
    {
        command printf 'export interface UserProfile {\n  id: string;\n}\n\n'
        command printf 'export enum Role {\n  Admin,\n  Guest,\n}\n'
    } >"$TS_LOSSY"
}

test_ts_sound_split_verifies() {
    setup_ts_fixtures
    run_verify "$TS_ORIG" "$TS_KEPT" "$TS_MOVED"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "ts: a sound types/ + barrel split is reported as non-lossy (#755)"
    # THE assertion that gives this arm teeth — see the block comment above.
    # Without the ts segmenter this reads "all 0", and every other assertion
    # here still passes.
    assert_contains "$VERIFY_OUT" "all 4 top-level unit(s) preserved" \
        "ts: interface/type/enum/function are all seen as units (#755)"
    assert_not_contains "$VERIFY_OUT" "split-unit-lost" \
        "ts: a sound split reports no lost units (#755)"
    assert_not_contains "$VERIFY_OUT" "split-fanin-dangling" \
        "ts: a sound split reports no dangling callers (#755)"
}

test_ts_lost_unit_is_detected() {
    setup_ts_fixtures
    run_verify "$TS_ORIG" "$TS_KEPT" "$TS_LOSSY"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "ts: a dropped type alias is reported as a lost unit (#755)"
    assert_contains "$VERIFY_OUT" "Theme" \
        "ts: the report NAMES the type that went missing (#755)"
    # The barrel still re-exports Theme, so the loss ALSO dangles a live
    # reference — check 3 over ts, not just check 2.
    assert_contains "$VERIFY_OUT" "split-fanin-dangling" \
        "ts: the surviving re-export of a dropped type dangles (#755)"
    assert_not_contains "$VERIFY_OUT" "split-verified" \
        "ts: a lossy split is not reported as verified (#755)"
}
