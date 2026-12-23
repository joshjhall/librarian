#!/usr/bin/env bash
# ship-issue non-lossy split verification gate (issue #695, AC8).
#
# A reviewer that suggests a decomposition is cheap to ignore; a reviewer that
# suggests one AND can PROVE the split lost nothing is cheap to accept. That
# proof is split-verify.{py,sh}, and this gate pins its four checks:
#
#   1. LOC CONSERVATION       — content moved, not dropped
#   2. UNIT PRESERVATION      — every top-level unit survives
#   3. FAN-IN RESOLUTION      — no call site left dangling
#   4. MARKDOWN REACHABILITY  — a moved heading is still linked
#
# EVERY CHECK IS PAIRED WITH ITS COUNTER-FIXTURE. A verifier that always reports
# "verified" and one that always reports "lost" are equally useless, and a suite
# that only exercises one direction cannot tell them apart. So each property has
# a lossy fixture that MUST fire and a sound fixture that MUST stay silent, over
# the same shape of split — the fixture pair differs only in the defect.
#
# The markdown pair is the sharpest instance and the one the issue calls out as
# easiest to get wrong: the SAME content is moved out in both cases, and the only
# difference is whether a one-line pointer was left behind. A check that merely
# noticed "content moved" would pass both and prove nothing.
#
# Every case runs against BOTH the Python primary and the bash fallback
# (SPLIT_VERIFY_FORCE_BASH=1), with parity asserted per case.
#
# MUTATION-VERIFIED. Each check was proven tested by breaking it and confirming
# this gate goes red, then reverting:
#   unit preservation  — the `lost` set forced empty        -> unit case red
#   loc conservation   — tolerance raised past the drop     -> loc case red
#   md reachability    — link scan forced to "found"        -> md case red
#   md reachability    — moved-heading set forced empty     -> md case red
#
# Pure bash + coreutils; no node/jq. Uses the shared harness assertions.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

VERIFY_SH="$REPO_ROOT/plugins/workflow/skills/ship-issue/split-verify.sh"
VERIFY_PY="$REPO_ROOT/plugins/workflow/skills/ship-issue/split-verify.py"

# PHYSICAL path: macOS $TMPDIR is under /var, a symlink to /private/var, so
# `mktemp -d` returns /var/... while git and realpath-based code resolve the
# same dir to /private/var/... Any prefix match between the two spellings
# fails, silently dropping rows or refusing valid paths (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

test_suite "ship-issue non-lossy split verification (#695 AC8)"

HAVE_PY=0
if command -v python3 >/dev/null 2>&1 &&
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    HAVE_PY=1
fi

# run_verify ORIGINAL POST_ORIGINAL [RESULTS...] — run BOTH impls, leaving output
# in the GLOBAL `VERIFY_OUT` and parity in `VERIFY_PARITY`.
#
# A GLOBAL, not an echo: command substitution would run this in a subshell, where
# a failed assertion flips a TEST_STATUS that dies with the child and never
# reaches the parent's counters — an inert check is indistinguishable from a
# passing one. (This is not hypothetical; the sibling sizing suite shipped that
# bug and the mutation round caught it.)
run_verify() {
    local py_out
    VERIFY_PARITY="ok"
    VERIFY_OUT="$(SPLIT_VERIFY_FORCE_BASH=1 command bash "$VERIFY_SH" "$@" 2>&1 || true)"
    if [ "$HAVE_PY" = "1" ]; then
        py_out="$(command python3 "$VERIFY_PY" "$@" 2>&1 || true)"
        [ "$VERIFY_OUT" = "$py_out" ] || VERIFY_PARITY="drift"
        VERIFY_PY_OUT="$py_out"
    fi
}

assert_parity() {
    [ "$HAVE_PY" = "1" ] || return 0
    if [ "$VERIFY_PARITY" != "ok" ]; then
        _fail "bash and python impls disagree (parity drift)" \
            "The TSV contract is the language boundary — a port is a drop-in only while the output matches." \
            "bash: $VERIFY_OUT" "python: $VERIFY_PY_OUT"
    fi
}

# --- fixtures ----------------------------------------------------------------
# One original, split three ways: soundly, with a unit dropped, and with a large
# chunk dropped. Built once so every case below splits the SAME original — the
# fixtures differ only in the defect under test.
setup_code_fixtures() {
    ORIG="$WORKDIR/orig.py"
    {
        command printf 'def parse_entry(x):\n    return x + 1\n\n'
        command printf 'def parse_header(x):\n    return x + 2\n\n'
        command printf 'def parse_body(x):\n    return x + 3\n\n'
        command printf 'def render_all(x):\n    return parse_entry(x) + parse_header(x) + parse_body(x)\n'
    } >"$ORIG"

    # Sound: the parse_* family moved out, the original keeps render_all and
    # imports what it moved.
    KEPT="$WORKDIR/kept.py"
    {
        command printf 'from parse import parse_entry, parse_header, parse_body\n\n'
        command printf 'def render_all(x):\n    return parse_entry(x) + parse_header(x) + parse_body(x)\n'
    } >"$KEPT"
    MOVED="$WORKDIR/parse.py"
    {
        command printf 'def parse_entry(x):\n    return x + 1\n\n'
        command printf 'def parse_header(x):\n    return x + 2\n\n'
        command printf 'def parse_body(x):\n    return x + 3\n'
    } >"$MOVED"

    # Lossy: parse_body never made it into the destination file.
    LOSSY="$WORKDIR/parse-lossy.py"
    {
        command printf 'def parse_entry(x):\n    return x + 1\n\n'
        command printf 'def parse_header(x):\n    return x + 2\n'
    } >"$LOSSY"
}

setup_md_fixtures() {
    MD_ORIG="$WORKDIR/doc.md"
    {
        command printf '# Guide\n\nIntro text.\n\n'
        command printf '## Installation\n\nInstall steps here.\n\n'
        command printf '## Configuration\n\nConfig details here.\n\n'
        command printf '## Troubleshooting\n\nTrouble details here.\n'
    } >"$MD_ORIG"

    # The destination both markdown cases move content INTO — identical in both,
    # so the only variable is the pointer left behind.
    MD_DETAIL="$WORKDIR/doc-detail.md"
    {
        command printf '# Details\n\n'
        command printf '## Configuration\n\nConfig details here.\n\n'
        command printf '## Troubleshooting\n\nTrouble details here.\n'
    } >"$MD_DETAIL"

    # BAD: content moved out, no link left behind — the content is lost, not
    # decomposed.
    MD_BAD="$WORKDIR/doc-bad.md"
    {
        command printf '# Guide\n\nIntro text.\n\n'
        command printf '## Installation\n\nInstall steps here.\n'
    } >"$MD_BAD"

    # GOOD: same move, plus the one-line pointer that makes it progressive
    # disclosure rather than deletion.
    MD_GOOD="$WORKDIR/doc-good.md"
    {
        command printf '# Guide\n\nIntro text.\n\n'
        command printf '## Installation\n\nInstall steps here.\n\n'
        command printf 'See [Details](doc-detail.md) for configuration and troubleshooting.\n'
    } >"$MD_GOOD"
}

# --- check 2: unit preservation ----------------------------------------------
test_lost_unit_is_detected() {
    setup_code_fixtures
    run_verify "$ORIG" "$KEPT" "$LOSSY"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" "a dropped top-level unit is reported"
    assert_contains "$VERIFY_OUT" "parse_body" "the report NAMES the unit that went missing"
    assert_not_contains "$VERIFY_OUT" "split-verified" "a lossy split is not reported as verified"
}

test_sound_split_verifies() {
    setup_code_fixtures
    run_verify "$ORIG" "$KEPT" "$MOVED"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" "a sound split is reported as non-lossy"
    assert_not_contains "$VERIFY_OUT" "split-unit-lost" "a sound split reports no lost units"
    assert_not_contains "$VERIFY_OUT" "split-fanin-dangling" "a sound split reports no dangling callers"
}

# --- Mixed-case extensions (#754) --------------------------------------------
# Every fixture above is lower-case, so this tool's `lang_of` was exercised in
# exactly one spelling. It matched the extension LITERALLY in a `case` while
# split-verify.py lowercased before the EXT_LANG lookup, so `Orig.PY` resolved
# to py under python and to NO LANGUAGE under bash.
#
# That is not a cosmetic label: `ORIG_LANG` feeds both `production_loc` and
# `unit_names`, so under bash a mixed-case original had ZERO extractable units —
# and a tool whose entire job is proving no unit was lost then had nothing to
# compare. It reported a lossy split as fine. Silent, exit 0.
#
# split-verify is deliberately OUT of validate-python-ports.sh's corpus (its argv
# is `<original> <post-split> [results...]`, not a file list), so its parity is
# asserted here per-case — which is exactly why the corpus fixture added in #754
# could not reach it, and why this case has to exist separately. Found by the
# mutation round, not by inspection: with only the corpus fixture, reverting this
# file's ts arm to a literal `case` left the whole suite green.
#
# BOTH arms are needed. The sound arm alone would pass on a broken tool that
# found no units at all (nothing lost because nothing seen), so the LOSSY arm is
# what gives the pair teeth, and the sound arm is what proves the tool is not
# simply reporting loss unconditionally.
setup_mixed_case_fixtures() {
    MC_ORIG="$WORKDIR/Orig.PY"
    {
        command printf 'def parse_entry(x):\n    return x + 1\n\n'
        command printf 'def parse_header(x):\n    return x + 2\n\n'
        command printf 'def parse_body(x):\n    return x + 3\n\n'
        command printf 'def render_all(x):\n    return parse_entry(x) + parse_header(x) + parse_body(x)\n'
    } >"$MC_ORIG"

    MC_KEPT="$WORKDIR/Orig-kept.PY"
    {
        command printf 'from parse import parse_entry, parse_header, parse_body\n\n'
        command printf 'def render_all(x):\n    return parse_entry(x) + parse_header(x) + parse_body(x)\n'
    } >"$MC_KEPT"

    MC_MOVED="$WORKDIR/Parse.PY"
    {
        command printf 'def parse_entry(x):\n    return x + 1\n\n'
        command printf 'def parse_header(x):\n    return x + 2\n\n'
        command printf 'def parse_body(x):\n    return x + 3\n'
    } >"$MC_MOVED"

    # parse_body dropped on the way out.
    MC_LOSSY="$WORKDIR/Parse-lossy.PY"
    {
        command printf 'def parse_entry(x):\n    return x + 1\n\n'
        command printf 'def parse_header(x):\n    return x + 2\n'
    } >"$MC_LOSSY"
}

test_mixed_case_lost_unit_is_detected() {
    setup_mixed_case_fixtures
    run_verify "$MC_ORIG" "$MC_KEPT" "$MC_LOSSY"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "mixed-case: a dropped unit in an .PY split is reported (#754)"
    assert_contains "$VERIFY_OUT" "parse_body" \
        "mixed-case: the report NAMES the unit that went missing (#754)"
}

test_mixed_case_sound_split_verifies() {
    setup_mixed_case_fixtures
    run_verify "$MC_ORIG" "$MC_KEPT" "$MC_MOVED"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "mixed-case: a sound .PY split is reported as non-lossy (#754)"
    assert_not_contains "$VERIFY_OUT" "split-unit-lost" \
        "mixed-case: a sound split reports no lost units (#754)"
}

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

# --- checks 2/3 over the Rust and Go segmenters (#727) -----------------------
# Every case above drives .py fixtures, so split-verify's OWN use of unit_name
# was exercised for one language only. The rs/go arms are the most-edited lines
# in the shared unit-segmenters-awk region, and the sync gate that covers them
# is a DRIFT detector, not a behavior detector: three copies wrong in the same
# way still compare equal ([[parity-gate-hides-shared-defect]]). These two cases
# pin the behavior here, where the region is actually consumed.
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

test_py_swift_test_class_moved_to_top_level() {
    # #1509: a py `class Test...` and a Swift XCTestCase class are test
    # CONTAINERS with the same shape as a Rust test module (#1497). Moving their
    # methods to top-level functions (class -> pytest functions) must verify,
    # under the same member and body-content rules.
    local dir="$WORKDIR/class-containers"
    command mkdir -p "$dir/tests"
    {
        command printf 'from foo import add\n\n\nclass TestFoo:\n'
        command printf '    def test_a(self):\n        assert add(1, 2) == 3\n\n'
        command printf '    def test_b(self, tmp_path):\n        assert add(2, 2) == 4\n'
    } >"$dir/before.py"
    {
        command printf 'from foo import add\n\n\n'
        command printf 'def test_a():\n    assert add(1, 2) == 3\n\n\n'
        command printf 'def test_b(tmp_path):\n    assert add(2, 2) == 4\n'
    } >"$dir/tests/test_foo.py"
    run_verify "$dir/before.py" "$dir/tests/test_foo.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: test class methods moved to top-level functions verify (#1509)"
    assert_contains "$VERIFY_OUT" "1 test container(s) verified by their members" \
        "py: the evidence names the class its members vouched for (#1509)"

    # Counter (AC2): one moved method dropped -> the class is still lost.
    {
        command printf 'from foo import add\n\n\n'
        command printf 'def test_a():\n    assert add(1, 2) == 3\n'
    } >"$dir/tests/test_dropped.py"
    run_verify "$dir/before.py" "$dir/tests/test_dropped.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestFoo" \
        "py: a dropped moved method still reports the test class lost (#1509)"

    # Counter: every name moved but an assertion changed -> the body rule fires.
    {
        command printf 'from foo import add\n\n\n'
        command printf 'def test_a():\n    assert add(1, 2) == 99\n\n\n'
        command printf 'def test_b(tmp_path):\n    assert add(2, 2) == 4\n'
    } >"$dir/tests/test_body.py"
    run_verify "$dir/before.py" "$dir/tests/test_body.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestFoo" \
        "py: a changed body line keeps the test class lost (#1509)"

    # Counter: the header ITSELF is content. Only `self` is normalized away, so
    # a moved header that also lost `tmp_path` keeps the class lost — the
    # rewritten header is demanded at its real count, never at zero.
    {
        command printf 'from foo import add\n\n\n'
        command printf 'def test_a():\n    assert add(1, 2) == 3\n\n\n'
        command printf 'def test_b():\n    assert add(2, 2) == 4\n'
    } >"$dir/tests/test_header.py"
    run_verify "$dir/before.py" "$dir/tests/test_header.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestFoo" \
        "py: a moved header that lost a parameter keeps the test class lost (#1509)"

    # A formatter-wrapped signature puts `self,` on its own line; it is blanked
    # like an inline receiver, so the ruff/black-shaped move verifies.
    {
        command printf 'from foo import add\n\n\nclass TestWrap:\n'
        command printf '    def test_w(\n        self,\n        tmp_path,\n    ):\n        assert add(1, 1) == 2\n'
    } >"$dir/before-wrap.py"
    {
        command printf 'from foo import add\n\n\n'
        command printf 'def test_w(\n    tmp_path,\n):\n    assert add(1, 1) == 2\n'
    } >"$dir/tests/test_wrap.py"
    run_verify "$dir/before-wrap.py" "$dir/tests/test_wrap.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a formatter-wrapped self, line is normalized like an inline one (#1509)"
    # Counter: only the receiver line is blanked — a dropped wrapped parameter
    # is still lost content.
    {
        command printf 'from foo import add\n\n\n'
        command printf 'def test_w(\n):\n    assert add(1, 1) == 2\n'
    } >"$dir/tests/test_wrap_dropped.py"
    run_verify "$dir/before-wrap.py" "$dir/tests/test_wrap_dropped.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestWrap" \
        "py: a wrapped parameter dropped by the move keeps the class lost (#1509)"

    # A py class ENDS at a column-zero line: a trailing `if __name__` guard is
    # not class content, so dropping it in the unittest -> pytest move verifies.
    {
        command printf 'import unittest\n\n\nclass TestGuard(unittest.TestCase):\n'
        command printf '    def test_g(self):\n        assert 1 == 1\n\n\n'
        command printf 'if __name__ == "__main__":\n    unittest.main()\n'
    } >"$dir/before-guard.py"
    command printf 'def test_g():\n    assert 1 == 1\n' >"$dir/tests/test_guard.py"
    run_verify "$dir/before-guard.py" "$dir/tests/test_guard.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a trailing __main__ guard is outside the class span (#1509)"

    # A column-zero line INSIDE a triple-quoted string does not end the class:
    # the test after it is still demanded. Ending there hid the loss below.
    {
        command printf 'class TestDoc:\n    def test_s(self):\n        s = """\n'
        command printf 'col zero text\n"""\n        assert s\n\n'
        command printf '    def test_t(self):\n        assert 2\n'
    } >"$dir/before-doc.py"
    {
        command printf 'def test_s():\n    s = """\ncol zero text\n"""\n    assert s\n\n\n'
        command printf 'def test_t():\n    assert 2\n'
    } >"$dir/tests/test_doc.py"
    run_verify "$dir/before-doc.py" "$dir/tests/test_doc.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a column-zero line in a docstring is class content; the full move verifies (#1509)"
    command printf 'def test_s():\n    s = """\ncol zero text\n"""\n    assert s\n' >"$dir/tests/test_doc_dropped.py"
    run_verify "$dir/before-doc.py" "$dir/tests/test_doc_dropped.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestDoc" \
        "py: a test dropped after a column-zero docstring line is still lost (#1509)"

    # The reviewer's repro: a quoted '"""' literal is an odd-quote line, so it
    # cannot flip any string state; a dropped test after a later docstring
    # holding a column-zero line stays lost.
    {
        command printf "class TestQ:\n    def test_q(self):\n        assert x.count('\"\"\"') == 1\n\n"
        command printf '    def test_s(self):\n        s = """\ncol zero\n"""\n        assert s\n\n'
        command printf '    def test_t(self):\n        assert 2\n'
    } >"$dir/before-q.py"
    {
        command printf "def test_q():\n    assert x.count('\"\"\"') == 1\n\n\n"
        command printf 'def test_s():\n    s = """\ncol zero\n"""\n    assert s\n'
    } >"$dir/tests/test_q.py"
    run_verify "$dir/before-q.py" "$dir/tests/test_q.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestQ" \
        "py: a quoted triple-quote literal cannot hide a dropped test (#1509)"

    # A guard-shaped line INSIDE a string never ends the class: after an
    # odd-quote line the span runs to the unit end, so a test dropped after it
    # is still lost while the full move still verifies.
    {
        command printf 'class TestG2:\n    def test_s(self):\n        s = """\n'
        command printf 'if __name__ == "__main__":\n"""\n        assert s\n\n'
        command printf '    def test_t(self):\n        assert 2\n'
    } >"$dir/before-g2.py"
    {
        command printf 'def test_s():\n    s = """\nif __name__ == "__main__":\n"""\n    assert s\n\n\n'
        command printf 'def test_t():\n    assert 2\n'
    } >"$dir/tests/test_g2.py"
    run_verify "$dir/before-g2.py" "$dir/tests/test_g2.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a guard-shaped line inside a string is class content; the full move verifies (#1509)"
    command printf 'def test_s():\n    s = """\nif __name__ == "__main__":\n"""\n    assert s\n' >"$dir/tests/test_g2_dropped.py"
    run_verify "$dir/before-g2.py" "$dir/tests/test_g2_dropped.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestG2" \
        "py: a guard-shaped line inside a string cannot hide a dropped test (#1509)"

    # A one-line docstring (an EVEN delimiter count) keeps the guard rule live.
    {
        command printf 'import unittest\n\n\nclass TestOne(unittest.TestCase):\n'
        command printf '    """Tests for one."""\n\n    def test_o(self):\n        assert 1\n\n\n'
        command printf 'if __name__ == "__main__":\n    unittest.main()\n'
    } >"$dir/before-one.py"
    command printf '"""Tests for one."""\n\n\ndef test_o():\n    assert 1\n' >"$dir/tests/test_one.py"
    run_verify "$dir/before-one.py" "$dir/tests/test_one.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a one-line docstring does not disable the guard span end (#1509)"

    # Fail-safe direction, single-quote branch: after an odd ''' line the guard
    # is no longer trusted, so its unittest.main() is demanded -- a loud
    # over-report, never a hidden loss.
    {
        command printf "import unittest\n\n\nclass TestTri(unittest.TestCase):\n"
        command printf "    def test_r(self):\n        s = '''\n        x\n        '''\n        assert s\n\n\n"
        command printf 'if __name__ == "__main__":\n    unittest.main()\n'
    } >"$dir/before-tri.py"
    command printf "def test_r():\n    s = '''\n    x\n    '''\n    assert s\n" >"$dir/tests/test_tri.py"
    run_verify "$dir/before-tri.py" "$dir/tests/test_tri.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestTri" \
        "py: after an odd single-quote triple line the guard is demanded (fail-safe) (#1509)"

    # A formatter-wrapped class header's base list is header, not body: the
    # move that drops it verifies.
    {
        command printf 'import unittest\n\n\nclass TestWrapHdr(\n    unittest.TestCase,\n):\n'
        command printf '    def test_a(self):\n        assert 1\n'
    } >"$dir/before-whdr.py"
    command printf 'def test_a():\n    assert 1\n' >"$dir/tests/test_whdr.py"
    run_verify "$dir/before-whdr.py" "$dir/tests/test_whdr.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a wrapped class header's base list is not demanded as body (#1509)"

    # One delimiter of EACH kind on a line totals 2, yet a string is open: the
    # kinds are counted separately, so the guard inside it never ends the class
    # and a test dropped after it stays lost.
    {
        command printf "class TestMix:\n    def test_s(self):\n        s = \"\"\" '''\n"
        command printf 'if __name__ == "__main__":\n"""\n        assert s\n\n'
        command printf '    def test_t(self):\n        assert 2\n'
    } >"$dir/before-mix.py"
    command printf "def test_s():\n    s = \"\"\" '''\nif __name__ == \"__main__\":\n\"\"\"\n    assert s\n" >"$dir/tests/test_mix.py"
    run_verify "$dir/before-mix.py" "$dir/tests/test_mix.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestMix" \
        "py: one delimiter of each triple-quote kind cannot hide a dropped test (#1509)"

    # The verifying side of TestMix: the full move still verifies. An EVEN
    # count of each kind on one line keeps the guard trusted.
    command printf "def test_s():\n    s = \"\"\" '''\nif __name__ == \"__main__\":\n\"\"\"\n    assert s\n\n\ndef test_t():\n    assert 2\n" >"$dir/tests/test_mix_full.py"
    run_verify "$dir/before-mix.py" "$dir/tests/test_mix_full.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: the full move of a mixed-delimiter class verifies (#1509)"
    {
        command printf 'import unittest\n\n\nclass TestEven(unittest.TestCase):\n'
        command printf "    def test_e(self):\n        x = \"\"\"a\"\"\" + '''b'''\n        assert x\n\n\n"
        command printf 'if __name__ == "__main__":\n    unittest.main()\n'
    } >"$dir/before-even.py"
    command printf "def test_e():\n    x = \"\"\"a\"\"\" + '''b'''\n    assert x\n" >"$dir/tests/test_even.py"
    run_verify "$dir/before-even.py" "$dir/tests/test_even.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: an even count of each triple-quote kind keeps the guard trusted (#1509)"

    # KNOWN LIMITs, pinned as loud over-reports: an annotated receiver and a
    # classmethod member keep the class lost rather than normalizing guesses.
    command printf 'class TestAnn:\n    def test_a(self: "TestAnn"):\n        assert 1\n' >"$dir/before-ann.py"
    command printf 'def test_a():\n    assert 1\n' >"$dir/tests/test_ann.py"
    run_verify "$dir/before-ann.py" "$dir/tests/test_ann.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestAnn" \
        "py: an annotated self receiver stays a loud over-report (KNOWN LIMIT) (#1509)"
    command printf 'class TestCls:\n    @classmethod\n    def test_c(cls):\n        assert 1\n' >"$dir/before-cls.py"
    command printf 'def test_c():\n    assert 1\n' >"$dir/tests/test_cls.py"
    run_verify "$dir/before-cls.py" "$dir/tests/test_cls.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestCls" \
        "py: a classmethod member stays a loud over-report (KNOWN LIMIT) (#1509)"

    # Fail-safe side of the START rule: a wrapped-header class still demands
    # every test after its `):`, so a dropped one is lost.
    {
        command printf 'class TestWrapDrop(\n    object,\n):\n'
        command printf '    def test_a(self):\n        assert 1\n\n    def test_b(self):\n        assert 2\n'
    } >"$dir/before-wdrop.py"
    command printf 'def test_a():\n    assert 1\n' >"$dir/tests/test_wdrop.py"
    run_verify "$dir/before-wdrop.py" "$dir/tests/test_wdrop.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestWrapDrop" \
        "py: a test dropped from a wrapped-header class is still lost (#1509)"

    # Fail-safe side of the END rule: a class that ends at a trusted guard
    # still demands every test before it.
    {
        command printf 'import unittest\n\n\nclass TestGDrop(unittest.TestCase):\n'
        command printf '    def test_a(self):\n        assert 1\n\n    def test_b(self):\n        assert 2\n\n\n'
        command printf 'if __name__ == "__main__":\n    unittest.main()\n'
    } >"$dir/before-gdrop.py"
    command printf 'def test_a():\n    assert 1\n' >"$dir/tests/test_gdrop.py"
    run_verify "$dir/before-gdrop.py" "$dir/tests/test_gdrop.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestGDrop" \
        "py: a test dropped from a guard-ended class is still lost (#1509)"

    # Counter: a column-zero comment and a wrapped `class X(` header's `):` do
    # NOT end the span, so the method after them is still demanded.
    {
        command printf 'class TestBase(\n    object,\n):\n    def test_a(self):\n        assert 1\n'
        command printf '# a column-zero comment\n    def test_b(self):\n        assert 2\n'
    } >"$dir/before-base.py"
    command printf 'def test_a():\n    assert 1\n' >"$dir/tests/test_base.py"
    run_verify "$dir/before-base.py" "$dir/tests/test_base.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestBase" \
        "py: a column-zero comment or closing bracket keeps the class span open (#1509)"

    # Counter: a lone `self` line NOT directly after a `(`-ending member header
    # is ordinary content, never blanked.
    command printf 'class TestSelf:\n    def test_s(self):\n        return (\n            self\n        )\n' >"$dir/before-self.py"
    command printf 'def test_s():\n    return (\n    )\n' >"$dir/tests/test_self.py"
    run_verify "$dir/before-self.py" "$dir/tests/test_self.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestSelf" \
        "py: a self line outside the wrapped-receiver window is still demanded (#1509)"

    # Counter: only a TEST class is a container — a plain class is still lost.
    command printf 'class Helper:\n    def make(self):\n        return 1\n' >"$dir/before-plain.py"
    command printf 'def make():\n    return 1\n' >"$dir/tests/test_plain.py"
    run_verify "$dir/before-plain.py" "$dir/tests/test_plain.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: Helper" \
        "py: a non-test class is not eligible for member vouching (#1509)"

    # Swift: an XCTestCase class whose test moved to a top-level @Test func.
    {
        command printf 'import XCTest\n\nfinal class FooTests: XCTestCase {\n'
        command printf '    func testA() {\n        XCTAssertEqual(add(1, 2), 3)\n    }\n}\n'
    } >"$dir/before.swift"
    {
        command printf 'import Testing\n\n@Test\n'
        command printf 'func testA() {\n    XCTAssertEqual(add(1, 2), 3)\n}\n'
    } >"$dir/tests/FooTests.swift"
    run_verify "$dir/before.swift" "$dir/tests/FooTests.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: an XCTestCase test moved to a top-level @Test func verifies (#1509)"
    assert_contains "$VERIFY_OUT" "1 test container(s) verified by their members" \
        "swift: the evidence names the XCTestCase class (#1509)"

    command printf 'import Testing\n' >"$dir/tests/FooDropped.swift"
    run_verify "$dir/before.swift" "$dir/tests/FooDropped.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: FooTests" \
        "swift: a dropped moved test keeps the XCTestCase class lost (#1509)"

    # Counter: every name moved but an assertion changed -> the body rule fires
    # for Swift too.
    {
        command printf 'import Testing\n\n@Test\n'
        command printf 'func testA() {\n    XCTAssertEqual(add(1, 2), 99)\n}\n'
    } >"$dir/tests/FooChanged.swift"
    run_verify "$dir/before.swift" "$dir/tests/FooChanged.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: FooTests" \
        "swift: a changed body line keeps the XCTestCase class lost (#1509)"

    # Counter: `class` as a MODIFIER (`class func testX()`) is a test unit, not
    # a container, so its nested helper cannot vouch for it.
    command printf 'class func testX() {\n    func helper() {}\n}\n' >"$dir/before-classfunc.swift"
    command printf 'func helper() {}\n' >"$dir/tests/ClassFunc.swift"
    run_verify "$dir/before-classfunc.swift" "$dir/tests/ClassFunc.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: testX" \
        "swift: a class func test is never a container (#1509)"

    # Counter: a Swift class that is not an XCTestCase is not a container.
    command printf 'final class Helpers {\n    func make() -> Int {\n        1\n    }\n}\n' >"$dir/before-plain.swift"
    command printf 'func make() -> Int {\n    1\n}\n' >"$dir/tests/Plain.swift"
    run_verify "$dir/before-plain.swift" "$dir/tests/Plain.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: Helpers" \
        "swift: a non-XCTestCase class is not eligible for member vouching (#1509)"
}

test_column_zero_container_body_is_demanded() {
    # #1546: a column-zero statement inside a test container's span is body,
    # in both runtimes. Before, only a space/tab-led line was, so a split
    # dropping a column-zero line verified under LOC conservation's tolerance.
    # Each loss case also asserts NO split-loc-drift, so it is the body check
    # that fires, not LOC conservation.
    local dir="$WORKDIR/col-zero-body"
    command mkdir -p "$dir/src" "$dir/tests"

    # py: a module statement between the class and the next unit is in the
    # class's span. Kept -> verifies (control); dropped -> the class is lost.
    {
        command printf 'class TestCol:\n    def test_a(self):\n        assert TABLE[1] == 2\n\n\n'
        command printf 'TABLE = {1: 2}\n\n\ndef other():\n    return 1\n'
    } >"$dir/before.py"
    {
        command printf 'TABLE = {1: 2}\n\n\ndef test_a():\n    assert TABLE[1] == 2\n\n\n'
        command printf 'def other():\n    return 1\n'
    } >"$dir/tests/test_kept.py"
    run_verify "$dir/before.py" "$dir/tests/test_kept.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a kept column-zero statement in the span verifies (#1546)"
    {
        command printf 'def test_a():\n    assert TABLE[1] == 2\n\n\n'
        command printf 'def other():\n    return 1\n'
    } >"$dir/tests/test_dropped.py"
    run_verify "$dir/before.py" "$dir/tests/test_dropped.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestCol" \
        "py: a dropped column-zero statement in the span is a loss (#1546)"
    assert_not_contains "$VERIFY_OUT" "split-loc-drift" \
        "py: the body check catches it, not LOC conservation (#1546)"

    # rs: a column-zero macro invocation after the module's closing brace is
    # in its span (the brace itself is not significant).
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    use super::*;\n    #[test]\n    fn t_one() {\n        assert_eq!(alpha(), 1);\n    }\n}\n'
        command printf 'check!(alpha, 1);\n'
    } >"$dir/before.rs"
    command printf 'pub fn alpha() -> u32 {\n    1\n}\n' >"$dir/src/lib.rs"
    command printf 'use mycrate::alpha;\n#[test]\nfn t_one() {\n    assert_eq!(alpha(), 1);\n}\ncheck!(alpha, 1);\n' >"$dir/tests/kept.rs"
    run_verify "$dir/before.rs" "$dir/src/lib.rs" "$dir/tests/kept.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a kept column-zero statement in the span verifies (#1546)"
    command printf 'use mycrate::alpha;\n#[test]\nfn t_one() {\n    assert_eq!(alpha(), 1);\n}\n' >"$dir/tests/dropped.rs"
    run_verify "$dir/before.rs" "$dir/src/lib.rs" "$dir/tests/dropped.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a dropped column-zero statement in the span is a loss (#1546)"
    assert_not_contains "$VERIFY_OUT" "split-loc-drift" \
        "rust: the body check catches it, not LOC conservation (#1546)"

    # Negative control: the NEXT module's column-zero `#[cfg(test)]` sits in
    # the first module's span, and dissolving both into tests/ drops it. It
    # marks the next unit, so it is not body: the split still verifies.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests_a {\n    use super::*;\n    #[test]\n    fn t_one() {\n        assert_eq!(alpha(), 1);\n    }\n}\n\n'
        command printf '#[cfg(test)]\nmod tests_b {\n    use super::*;\n    #[test]\n    fn t_two() {\n        assert_eq!(alpha(), 1);\n    }\n}\n'
    } >"$dir/before-two.rs"
    {
        command printf 'use mycrate::alpha;\n#[test]\nfn t_one() {\n    assert_eq!(alpha(), 1);\n}\n'
        command printf '#[test]\nfn t_two() {\n    assert_eq!(alpha(), 1);\n}\n'
    } >"$dir/tests/two.rs"
    run_verify "$dir/before-two.rs" "$dir/src/lib.rs" "$dir/tests/two.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: the next unit's dropped #[cfg(test)] is not body (#1546)"

    # A decorator run ending at a unit header decorates THAT unit, so it is not
    # the previous container's body: dissolving the next container drops it,
    # and the previous one must not read as lost.
    {
        command printf 'class TestA:\n    def test_a(self):\n        assert 1 == 1\n\n\n'
        command printf '@pytest.mark.slow\n@pytest.mark.usefixtures("db")\nclass TestB:\n    def test_b(self):\n        assert 2 == 2\n'
    } >"$dir/before-deco.py"
    {
        command printf 'def test_a():\n    assert 1 == 1\n\n\n'
        command printf 'def test_b():\n    assert 2 == 2\n'
    } >"$dir/tests/test_deco.py"
    run_verify "$dir/before-deco.py" "$dir/tests/test_deco.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: the next class's decorators are not the previous class's body (#1546)"
    # A multi-line decorator: its indented args and column-zero `)` continue
    # the run, so it still decorates the next unit.
    {
        command printf 'class TestA:\n    def test_a(self):\n        assert 1 == 1\n\n\n'
        command printf '@pytest.mark.parametrize(\n    "n",\n    [1, 2],\n)\ndef test_n(n):\n    assert n\n'
    } >"$dir/before-multi.py"
    {
        command printf 'def test_a():\n    assert 1 == 1\n\n\n'
        command printf '@pytest.mark.parametrize("n", [1, 2])\ndef test_n(n):\n    assert n\n'
    } >"$dir/tests/test_multi.py"
    run_verify "$dir/before-multi.py" "$dir/tests/test_multi.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a multi-line decorator on the next unit is not body (#1546)"
    # Inside unclosed brackets ANY line continues the run: a blank line, a
    # column-zero comment, and a `])` closer.
    {
        command printf 'class TestA:\n    def test_a(self):\n        assert 1 == 1\n\n\n'
        command printf '@pytest.mark.parametrize("n", [\n    1,\n\n# two\n    2,\n])\ndef test_n(n):\n    assert n\n'
    } >"$dir/before-list.py"
    run_verify "$dir/before-list.py" "$dir/tests/test_multi.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: blank, comment and ]) lines inside a decorator's brackets are not body (#1546)"
    # HIDDEN-LOSS guard: a column-zero `@@` line inside a string looks like a
    # decorator, but its brackets are closed, so the indented statements after
    # it are NOT its arguments. They stay demanded.
    {
        command printf 'class TestA:\n    def test_a(self):\n        d = """\n@@ -1 +1 @@\n        """\n'
        command printf '        check_one(d)\n        check_two(d)\ndef other():\n    return 1\n'
    } >"$dir/before-hunk.py"
    command printf 'def test_a():\n    d = """\n@@ -1 +1 @@\n    """\n    check_one(d)\ndef other():\n    return 1\n' >"$dir/tests/test_hunk.py"
    run_verify "$dir/before-hunk.py" "$dir/tests/test_hunk.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestA" \
        "py: statements after an @-led string line stay demanded (#1546)"
    # An unbalanced run that reaches a header is doubt, so all of it is body,
    # including the balanced decorator stacked under the unbalanced one.
    {
        command printf 'class TestA:\n    def test_a(self):\n        assert 1 == 1\n'
        command printf '@odd("(")\n@even\ndef other():\n    return 1\n'
    } >"$dir/before-odd.py"
    command printf 'def test_a():\n    assert 1 == 1\n\n\n@odd("(")\ndef other():\n    return 1\n' >"$dir/tests/test_odd.py"
    run_verify "$dir/before-odd.py" "$dir/tests/test_odd.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestA" \
        "py: a run whose brackets do not balance is body as a whole (#1546)"
    # A surplus CLOSER: the quoted `)` closes the call, so what follows it is
    # more than attributes. The line opens no run and is plain body.
    {
        command printf 'class TestA:\n    def test_a(self):\n        assert 1 == 1\n'
        command printf '@odd(")")\ndef other():\n    return 1\n'
    } >"$dir/before-neg.py"
    command printf 'def test_a():\n    assert 1 == 1\n\n\ndef other():\n    return 1\n' >"$dir/tests/test_neg.py"
    run_verify "$dir/before-neg.py" "$dir/tests/test_neg.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestA" \
        "py: a run with a surplus closing bracket is body (#1546)"
    # `@reg[0]` is not a plain dotted call, so it is body too (a KNOWN
    # over-report); a line holding only `v` is content, not a vertical tab.
    local plain_
    for plain_ in '@reg[0]' 'v'; do
        {
            command printf 'class TestA:\n    def test_a(self):\n        assert 1 == 1\n'
            command printf '%s\ndef other():\n    return 1\n' "$plain_"
        } >"$dir/before-plain.py"
        run_verify "$dir/before-plain.py" "$dir/tests/test_neg.py"
        assert_parity
        assert_contains "$VERIFY_OUT" "absent after: TestA" \
            "py: a dropped column-zero line is a loss: $plain_ (#1546)"
    done
    # A trailing `#` comment does not stop a line from being a decorator.
    {
        command printf 'class TestA:\n    def test_a(self):\n        assert 1 == 1\n'
        command printf '@bare  # why\n@call(1)  # why\ndef other():\n    return 1\n'
    } >"$dir/before-trail.py"
    run_verify "$dir/before-trail.py" "$dir/tests/test_neg.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a commented decorator on the next unit is not body (#1546)"
    # A lone form feed (the page-break convention) carries no content.
    command printf 'class TestA:\n    def test_a(self):\n        assert 1 == 1\n\n\f\ndef other():\n    return 1\n' >"$dir/before-ff.py"
    run_verify "$dir/before-ff.py" "$dir/tests/test_neg.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a dropped lone form-feed line is not a loss (#1546)"
    # ...nor does a lone vertical tab, spelled `\013` in the awk class.
    command printf 'class TestA:\n    def test_a(self):\n        assert 1 == 1\n\n\013\ndef other():\n    return 1\n' >"$dir/before-vt.py"
    run_verify "$dir/before-vt.py" "$dir/tests/test_neg.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a dropped lone vertical-tab line is not a loss (#1552)"
    # A column-zero line inside a wrapped header's base list is header.
    command printf 'class TestA(\n# bases\n    Base,\n):\n    def test_a(self):\n        assert 1 == 1\n\n\ndef other():\n    return 1\n' >"$dir/before-wrap.py"
    run_verify "$dir/before-wrap.py" "$dir/tests/test_neg.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a column-zero line in a wrapped class header is not body (#1546)"
    # ...but a decorator run NOT ending at a header (a blank line breaks it)
    # is body, so dropping it is still a loss.
    {
        command printf 'class TestA:\n    def test_a(self):\n        assert 1 == 1\n'
        command printf '@register\n\ndef other():\n    return 1\n'
    } >"$dir/before-stray.py"
    command printf 'def test_a():\n    assert 1 == 1\n\n\ndef other():\n    return 1\n' >"$dir/tests/test_stray.py"
    run_verify "$dir/before-stray.py" "$dir/tests/test_stray.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestA" \
        "py: a decorator run not ending at a header is body (#1546)"
    # The other ways a run ends without a header, each a distinct flush path
    # in the bash twin: EOF, a column-zero statement, and the line after a
    # multi-line decorator's args. Dropping the run is a loss in every one.
    command printf 'def test_a():\n    assert 1 == 1\n' >"$dir/tests/test_only_a.py"
    local tail_
    for tail_ in '@register\n' '@register\nX = 1\n' '@register(\n    1,\n)\nX = 1\n'; do
        {
            command printf 'class TestA:\n    def test_a(self):\n        assert 1 == 1\n'
            # shellcheck disable=SC2059  # the fixture tail IS a format string
            command printf "$tail_"
        } >"$dir/before-flush.py"
        if [ "$tail_" = '@register\n' ]; then
            run_verify "$dir/before-flush.py" "$dir/tests/test_only_a.py"
        else
            command printf 'def test_a():\n    assert 1 == 1\n\n\nX = 1\n' >"$dir/tests/test_flush.py"
            run_verify "$dir/before-flush.py" "$dir/tests/test_flush.py"
        fi
        assert_parity
        assert_contains "$VERIFY_OUT" "absent after: TestA" \
            "py: a dropped decorator run not ending at a header is a loss: $tail_ (#1546)"
    done

    # KNOWN over-report, pinned so it is a recorded choice and not drift: a
    # column-zero `#` comment in the span is body (significant_line() drops
    # only `//`/`/*` comments), so dropping one reads as a loss.
    {
        command printf 'class TestA:\n    def test_a(self):\n        assert 1 == 1\n\n\n'
        command printf '# --- helpers ---\n\n\ndef other():\n    return 1\n'
    } >"$dir/before-comment.py"
    run_verify "$dir/before-comment.py" "$dir/tests/test_stray.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestA" \
        "py: KNOWN over-report: a dropped column-zero # comment reads as a loss (#1546)"

    # rs: a non-test attribute stacked on the next module's #[cfg(test)].
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests_a {\n    use super::*;\n    #[test]\n    fn t_one() {\n        assert_eq!(alpha(), 1);\n    }\n}\n\n'
        command printf '#[allow(dead_code)]\n#[cfg(test)]\nmod tests_b {\n    use super::*;\n    #[test]\n    fn t_two() {\n        assert_eq!(alpha(), 1);\n    }\n}\n'
    } >"$dir/before-attr.rs"
    run_verify "$dir/before-attr.rs" "$dir/src/lib.rs" "$dir/tests/two.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: the next module's non-test attribute is not body (#1546)"
    # The #[cfg(test)] swallowed by that run must still mark tests_b as a
    # container: a macro case dropped from it is a loss.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests_a {\n    #[test]\n    fn t_one() {\n        assert_eq!(alpha(), 1);\n    }\n}\n\n'
        command printf '#[allow(dead_code)]\n#[cfg(test)]\nmod tests_b {\n    check!(alpha, 2);\n    #[test]\n    fn t_two() {\n        assert_eq!(alpha(), 1);\n    }\n}\n'
    } >"$dir/before-mark.rs"
    run_verify "$dir/before-mark.rs" "$dir/src/lib.rs" "$dir/tests/two.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests_b" \
        "rust: a test attribute inside a decorator run still marks its module (#1546)"
    # A run holding #[cfg(test)] that ends at no header: the plain attribute
    # is body, the test attribute never is.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    #[test]\n    fn t_one() {\n        assert_eq!(alpha(), 1);\n    }\n}\n'
        command printf '#[allow(dead_code)]\n#[cfg(test)]\n'
    } >"$dir/before-flushed.rs"
    command printf '#[test]\nfn t_one() {\n    assert_eq!(alpha(), 1);\n}\n#[allow(dead_code)]\n' >"$dir/tests/flushed.rs"
    run_verify "$dir/before-flushed.rs" "$dir/src/lib.rs" "$dir/tests/flushed.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a test attribute in a flushed run is not body (#1546)"
    # ...but a stray attribute at EOF ends no header: body, so a loss.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    use super::*;\n    #[test]\n    fn t_one() {\n        assert_eq!(alpha(), 1);\n    }\n}\n'
        command printf '#[allow(dead_code)]\n'
    } >"$dir/before-stray.rs"
    command printf 'use mycrate::alpha;\n#[test]\nfn t_one() {\n    assert_eq!(alpha(), 1);\n}\n' >"$dir/tests/stray.rs"
    run_verify "$dir/before-stray.rs" "$dir/src/lib.rs" "$dir/tests/stray.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a stray attribute ending no header is body (#1546)"

    # swift: an attribute line before the next XCTestCase, and a one-line
    # `@MainActor final class` header, which ends the run itself.
    {
        command printf 'final class ATests: XCTestCase {\n    func testA() {\n        XCTAssertEqual(1, 1)\n    }\n}\n\n'
        command printf '@MainActor\nfinal class BTests: XCTestCase {\n    func testB() {\n        XCTAssertEqual(2, 2)\n    }\n}\n\n'
        command printf '@MainActor final class CTests: XCTestCase {\n    func testC() {\n        XCTAssertEqual(3, 3)\n    }\n}\n'
    } >"$dir/before-attr.swift"
    {
        command printf 'func testA() {\n    XCTAssertEqual(1, 1)\n}\n\n'
        command printf 'func testB() {\n    XCTAssertEqual(2, 2)\n}\n\n'
        command printf 'func testC() {\n    XCTAssertEqual(3, 3)\n}\n'
    } >"$dir/tests/Attr.swift"
    run_verify "$dir/before-attr.swift" "$dir/tests/Attr.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: the next class's attribute lines are not body (#1546)"
    # A one-line `@MainActor final class` header directly under an attribute
    # line ends the run and opens its own container: its body stays demanded.
    {
        command printf 'final class ATests: XCTestCase {\n    func testA() {\n        XCTAssertEqual(1, 1)\n    }\n}\n'
        command printf '@available(iOS 13, *)\n@MainActor final class BTests: XCTestCase {\n    func testB() {\n        XCTAssertEqual(2, 2)\n        extra(2)\n    }\n}\n'
    } >"$dir/before-oneline.swift"
    run_verify "$dir/before-oneline.swift" "$dir/tests/Attr.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: BTests" \
        "swift: a one-line attributed header ends a run and keeps its body demanded (#1546)"
    # An attribute sharing its line with a statement is that statement, not a
    # decorator of the next unit: dropping it is a loss (swift, then rs).
    {
        command printf 'final class ATests: XCTestCase {\n    func testA() {\n        XCTAssertEqual(1, 1)\n    }\n}\n'
        command printf '@MainActor var shared = Store()\nfunc helper() {\n    go()\n}\n'
    } >"$dir/before-inline.swift"
    command printf 'func testA() {\n    XCTAssertEqual(1, 1)\n}\nfunc helper() {\n    go()\n}\n' >"$dir/tests/Inline.swift"
    run_verify "$dir/before-inline.swift" "$dir/tests/Inline.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: ATests" \
        "swift: an attributed one-line statement before a header is body (#1546)"
    local inline_
    for inline_ in '#[rustfmt::skip] check!(alpha, 1);' '#[cfg(test)] check!(alpha, 1);'; do
        {
            command printf '#[cfg(test)]\nmod tests {\n    #[test]\n    fn t_one() {\n        assert_eq!(alpha(), 1);\n    }\n}\n'
            command printf '%s\npub fn alpha() -> u32 {\n    1\n}\n' "$inline_"
        } >"$dir/before-inline.rs"
        run_verify "$dir/before-inline.rs" "$dir/src/lib.rs" "$dir/tests/dropped.rs"
        assert_parity
        assert_contains "$VERIFY_OUT" "absent after: tests" \
            "rust: an attributed one-line statement is body: $inline_ (#1546)"
    done
    # A multi-line attribute, test or not, is one run: reformatting it with the
    # next unit is not a loss for the previous container.
    {
        command printf 'final class ATests: XCTestCase {\n    func testA() {\n        XCTAssertEqual(1, 1)\n    }\n}\n'
        command printf '@Test(arguments: [\n    1,\n]) // cases\nfunc testN(n: Int) {\n    go()\n}\n'
    } >"$dir/before-targs.swift"
    command printf 'func testA() {\n    XCTAssertEqual(1, 1)\n}\n@Test(arguments: [1])\nfunc testN(n: Int) {\n    go()\n}\n' >"$dir/tests/Targs.swift"
    run_verify "$dir/before-targs.swift" "$dir/tests/Targs.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: a multi-line @Test attribute on the next unit is not body (#1546)"
    {
        command printf '#[cfg(test)]\nmod tests {\n    #[test]\n    fn t_one() {\n        assert_eq!(alpha(), 1);\n    }\n}\n'
        command printf '#[cfg_attr(\n    feature = "x",\n    inline\n)] #[must_use]\npub fn alpha() -> u32 {\n    1\n}\n'
    } >"$dir/before-cfgattr.rs"
    run_verify "$dir/before-cfgattr.rs" "$dir/src/lib.rs" "$dir/tests/dropped.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a multi-line attribute on the next unit is not body (#1546)"
    # A header whose captured name is a reserved word opens no unit, so it sits
    # inside the span; it is still a header line, not body.
    {
        command printf 'final class ATests: XCTestCase {\n    func testA() {\n        XCTAssertEqual(1, 1)\n    }\n}\n'
        command printf 'open class override Foo\n'
    } >"$dir/before-reserved.swift"
    command printf 'func testA() {\n    XCTAssertEqual(1, 1)\n}\n' >"$dir/tests/Reserved.swift"
    run_verify "$dir/before-reserved.swift" "$dir/tests/Reserved.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: a reserved-name header line in the span is not body (#1546)"
    # ...but a stray attribute followed by a statement is body, so a loss.
    {
        command printf 'final class ATests: XCTestCase {\n    func testA() {\n        XCTAssertEqual(1, 1)\n    }\n}\n'
        command printf '@available(*, deprecated)\nlet kLimit = 3\n'
    } >"$dir/before-stray.swift"
    command printf 'func testA() {\n    XCTAssertEqual(1, 1)\n}\n\nlet kLimit = 3\n' >"$dir/tests/Stray.swift"
    run_verify "$dir/before-stray.swift" "$dir/tests/Stray.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: ATests" \
        "swift: a stray attribute ending no header is body (#1546)"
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

test_py_nested_method_keeps_its_self_receiver() {
    # Only a member the move makes TOP-LEVEL loses `self`; one nested in a
    # moved class keeps it (#1537). Removing it at every depth reported an
    # intact move as lost and verified one that dropped a needed receiver.
    local dir="$WORKDIR/nested-self"
    command mkdir -p "$dir/tests"

    {
        command printf 'class TestThing:\n    class Fixture:\n'
        command printf '        def new(self):\n            return 1\n\n'
        command printf '    def test_a(self):\n        assert 1 == 1\n'
    } >"$dir/before.py"
    {
        command printf 'class Fixture:\n    def new(self):\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_ok.py"
    run_verify "$dir/before.py" "$dir/tests/test_ok.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a nested class method using self, moved intact, verifies (#1537)"

    # Hoisted with its header unchanged: every body line survives, so only the
    # parent-qualified key can fail it.
    {
        command printf 'class Fixture:\n    pass\n\n\ndef new(self):\n    return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_hoisted.py"
    run_verify "$dir/before.py" "$dir/tests/test_hoisted.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestThing" \
        "py: a self method hoisted out of its nested class stays lost (#1537)"

    # The hidden-loss side: the nested method still needs its receiver.
    {
        command printf 'class Fixture:\n    def new():\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_noself.py"
    run_verify "$dir/before.py" "$dir/tests/test_noself.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestThing" \
        "py: a nested method that lost its self is reported (#1537)"

    # The formatter-wrapped receiver line follows the same rule: blanked for
    # the first-level test_b, demanded for the nested `new`.
    {
        command printf 'class TestWrap:\n    class Fixture:\n'
        command printf '        def new(\n            self,\n            a,\n        ):\n            return a\n\n'
        command printf '    def test_b(\n        self,\n        b,\n    ):\n        assert b\n'
    } >"$dir/before-wrap.py"
    {
        command printf 'class Fixture:\n    def new(\n        self,\n        a,\n    ):\n        return a\n\n\n'
        command printf 'def test_b(\n    b,\n):\n    assert b\n'
    } >"$dir/tests/test_wrap.py"
    run_verify "$dir/before-wrap.py" "$dir/tests/test_wrap.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a nested wrapped signature moved intact verifies (#1537)"
    {
        command printf 'class Fixture:\n    def new(\n        a,\n    ):\n        return a\n\n\n'
        command printf 'def test_b(\n    b,\n):\n    assert b\n'
    } >"$dir/tests/test_wrap_noself.py"
    run_verify "$dir/before-wrap.py" "$dir/tests/test_wrap_noself.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestWrap" \
        "py: a nested wrapped signature that lost its self line is reported (#1537)"

    # A deeper member BEFORE any first-level one is keyed bare, so it becomes
    # top-level and loses `self` too.
    {
        command printf 'class TestEarly:\n    if X:\n        def test_a(self):\n            assert 1\n\n'
        command printf '    def test_b(self):\n        assert 2\n'
    } >"$dir/before-early.py"
    {
        command printf 'if X:\n    pass\n\n\ndef test_a():\n    assert 1\n\n\n'
        command printf 'def test_b():\n    assert 2\n'
    } >"$dir/tests/test_early.py"
    run_verify "$dir/before-early.py" "$dir/tests/test_early.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a deeper test before any first-level member still drops self (#1537)"

    # The `if` AFTER a sibling: the statement closes test_a's level, so test_b is
    # bare too (#1560; a known limit until then).
    {
        command printf 'class TestLate:\n    def test_a(self):\n        assert 1\n\n'
        command printf '    if X:\n        def test_b(self):\n            assert 2\n'
    } >"$dir/before-late.py"
    {
        command printf 'def test_a():\n    assert 1\n\n\nif X:\n    pass\n\n\n'
        command printf 'def test_b():\n    assert 2\n'
    } >"$dir/tests/test_late.py"
    run_verify "$dir/before-late.py" "$dir/tests/test_late.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a test under a class-level if after a sibling, moved intact, verifies (#1560)"

    # A class nested BEFORE any first-level member still encloses its methods:
    # `new` is demanded as `Fixture::new` and keeps self. Its own first member
    # is bare, so the class may leave the `if`.
    {
        command printf 'class TestEarlyBox:\n    if X:\n        class Fixture:\n'
        command printf '            def new(self):\n                return 1\n\n'
        command printf '    def test_b(self):\n        assert 2\n'
    } >"$dir/before-early-box.py"
    {
        command printf 'class Fixture:\n    def new(self):\n        return 1\n\n\n'
        command printf 'def test_b():\n    assert 2\n\n\nif X:\n    pass\n'
    } >"$dir/tests/test_early_box.py"
    run_verify "$dir/before-early-box.py" "$dir/tests/test_early_box.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a class nested before any first-level member keeps its method's self (#1537)"
    {
        command printf 'class Fixture:\n    def new():\n        return 1\n\n\n'
        command printf 'def test_b():\n    assert 2\n\n\nif X:\n    pass\n'
    } >"$dir/tests/test_early_box_noself.py"
    run_verify "$dir/before-early-box.py" "$dir/tests/test_early_box_noself.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestEarlyBox" \
        "py: an early nested method that lost its self is reported (#1537)"
    {
        command printf 'class Fixture:\n    pass\n\n\ndef new(self):\n    return 1\n\n\n'
        command printf 'def test_b():\n    assert 2\n\n\nif X:\n    pass\n'
    } >"$dir/tests/test_early_box_hoisted.py"
    run_verify "$dir/before-early-box.py" "$dir/tests/test_early_box_hoisted.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestEarlyBox" \
        "py: a method hoisted out of an early nested class stays lost (#1537)"

    # Nesting is tracked PER CONTAINER: the second class indents by 8, deeper
    # than the first one's `test_a` at 4. An ancestor stack left open across the
    # two would enclose test_c in test_a and wrongly keep its self.
    {
        command cat "$dir/before.py"
        command printf '\n\nclass TestDeep:\n        def test_c(self):\n                assert 3\n\n'
        command printf '        class Inner:\n                def make(self):\n                        return 3\n'
    } >"$dir/before-two.py"
    {
        command cat "$dir/tests/test_ok.py"
        command printf '\n\ndef test_c():\n    assert 3\n'
        command printf '\n\nclass Inner:\n    def make(self):\n        return 3\n'
    } >"$dir/tests/test_two.py"
    run_verify "$dir/before-two.py" "$dir/tests/test_two.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: nesting in one container does not carry into the next (#1537)"
}

test_py_statement_dedent_closes_a_member() {
    # A STATEMENT that dedents out of a member closes it; string text and
    # bracket continuations do not (#1560). Each fixture pairs the intact move
    # with one that lifts `new` out of Fixture and drops its self, which only
    # the parent-qualified key can fail.
    local dir="$WORKDIR/dedent"
    command mkdir -p "$dir/tests"

    # Several members under the `if`, and the else branch; dropping one is lost.
    {
        command printf 'class TestLate:\n    def test_a(self):\n        assert 1\n\n'
        command printf '    if X:  # why\n        def test_b(self):\n            assert 2\n\n'
        command printf '    else:\n        def test_c(self):\n            assert 3\n'
    } >"$dir/before-late.py"
    {
        command printf 'def test_a():\n    assert 1\n\n\nif X:  # why\n    pass\nelse:\n    pass\n\n\n'
        command printf 'def test_b():\n    assert 2\n'
    } >"$dir/tests/test_late_dropped.py"
    {
        command cat "$dir/tests/test_late_dropped.py"
        command printf '\n\ndef test_c():\n    assert 3\n'
    } >"$dir/tests/test_late.py"
    run_verify "$dir/before-late.py" "$dir/tests/test_late.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: tests under a class-level if/else after a sibling verify (#1560)"
    run_verify "$dir/before-late.py" "$dir/tests/test_late_dropped.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestLate" \
        "py: a test dropped from under a class-level else is still lost (#1560)"

    # Dedented `def` and `if` text in a string: not a member, closes nothing.
    {
        command printf 'class TestStr:\n    class Fixture:\n        def doc(self):\n            return """\n'
        command printf '    def fake(self):\n    if X:\n"""\n\n'
        command printf '        def new(self):\n            return 1\n\n'
        command printf '    def test_a(self):\n        assert 1\n'
    } >"$dir/before-str.py"
    {
        command printf 'class Fixture:\n    def doc(self):\n        return """\n'
        command printf '    def fake(self):\n    if X:\n"""\n\n'
        command printf '    def new(self):\n        return 1\n\n\ndef test_a():\n    assert 1\n'
    } >"$dir/tests/test_str.py"
    {
        command printf 'class Fixture:\n    def doc(self):\n        return """\n'
        command printf '    def fake(self):\n    if X:\n"""\n\n\n'
        command printf 'def fake():\n    pass\n\n\n'
        command printf 'def new():\n    return 1\n\n\ndef test_a():\n    assert 1\n'
    } >"$dir/tests/test_str_hoisted.py"
    run_verify "$dir/before-str.py" "$dir/tests/test_str.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: def text dedented inside a string is not a member header (#1560)"
    run_verify "$dir/before-str.py" "$dir/tests/test_str_hoisted.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestStr" \
        "py: string text cannot close a level and hide a hoisted method (#1560)"

    # String text must not SUPPLY a key either: Fixture keeps only the text of
    # `new`, the method itself (self kept, so every body line survives) left.
    {
        command printf 'class TestSup:\n    class Fixture:\n        DOC = """\n'
        command printf '    def new(self):\n"""\n\n'
        command printf '        def new(self):\n            return 1\n\n'
        command printf '    def test_a(self):\n        assert 1\n'
    } >"$dir/before-sup.py"
    {
        command printf 'class Fixture:\n    DOC = """\n    def new(self):\n"""\n\n\n'
        command printf 'def new(self):\n    return 1\n\n\ndef test_a():\n    assert 1\n'
    } >"$dir/tests/test_sup.py"
    run_verify "$dir/before-sup.py" "$dir/tests/test_sup.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestSup" \
        "py: string text does not supply a nested key (#1560)"
    # The same at column zero, where the text would supply a bare `test_z`; the
    # real one ended up inside another function.
    {
        command printf 'class TestZero:\n    def test_a(self):\n        s = """\n    def test_z():\n"""\n        assert s\n\n'
        command printf '    def test_z(self):\n        assert 1\n'
    } >"$dir/before-zero.py"
    {
        command printf 'def test_a():\n    s = """\ndef test_z():\n"""\n    assert s\n\n\n'
        command printf 'def other():\n    def test_z():\n        assert 1\n\n    def test_z():\n        assert 1\n'
    } >"$dir/tests/test_zero.py"
    run_verify "$dir/before-zero.py" "$dir/tests/test_zero.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestZero" \
        "py: column-zero string text does not supply a top-level name (#1560)"

    # Continuation lines dedent freely; a tab-led one is shorter without being
    # an outer level. Neither closes Fixture.
    local shape text
    for shape in bracket backslash tab formfeed; do
        case "$shape" in
            bracket) text='X = [\n    1,\n    ]' ;;
            backslash) text='X = 1 + \\\n    2' ;;
            tab) text='X = 1\n\tY = 2' ;;
            formfeed) text='X = 1\n    \f' ;;
        esac
        {
            command printf "class TestCont:\n    class Fixture:\n        $text\n\n"
            command printf '        def new(self):\n            return 1\n\n'
            command printf '    def test_a(self):\n        assert 1\n'
        } >"$dir/before-$shape.py"
        {
            command printf "class Fixture:\n    $text\n\n"
            command printf '    def new(self):\n        return 1\n\n\ndef test_a():\n    assert 1\n'
        } >"$dir/tests/test_$shape.py"
        {
            command printf "class Fixture:\n    $text\n\n\n"
            command printf 'def new():\n    return 1\n\n\ndef test_a():\n    assert 1\n'
        } >"$dir/tests/test_${shape}_hoisted.py"
        run_verify "$dir/before-$shape.py" "$dir/tests/test_$shape.py"
        assert_parity
        assert_contains "$VERIFY_OUT" "split-verified" \
            "py: a dedented $shape line closes no level; the intact move verifies (#1560)"
        run_verify "$dir/before-$shape.py" "$dir/tests/test_${shape}_hoisted.py"
        assert_parity
        assert_contains "$VERIFY_OUT" "absent after: TestCont" \
            "py: a dedented $shape line cannot hide a hoisted method (#1560)"
    done

    # The supply side follows the same rule: `b` is Fixture::b on both sides.
    # Nesting it in `a` instead is a different place, so it is lost.
    {
        command printf 'class TestSide:\n    class Fixture:\n        def a(self):\n            return 1\n\n'
        command printf '        if X:\n            def b(self):\n                return 2\n\n'
        command printf '    def test_a(self):\n        assert 1\n'
    } >"$dir/before-side.py"
    {
        command printf 'class Fixture:\n    def a(self):\n        return 1\n\n'
        command printf '    if X:\n        def b(self):\n            return 2\n\n\ndef test_a():\n    assert 1\n'
    } >"$dir/tests/test_side.py"
    {
        command printf 'class Fixture:\n    def a(self):\n        return 1\n'
        command printf '        if X:\n            def b(self):\n                return 2\n\n\ndef test_a():\n    assert 1\n'
    } >"$dir/tests/test_side_nested.py"
    run_verify "$dir/before-side.py" "$dir/tests/test_side.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a method under an if in a moved nested class verifies (#1560)"
    run_verify "$dir/before-side.py" "$dir/tests/test_side_nested.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestSide" \
        "py: a method moved into its sibling is lost (#1560)"

    # A file that does not scan cleanly closes no level early: loud, not hidden.
    # The result scans, so only the original can be the reason.
    {
        command cat "$dir/before-late.py"
        command printf '\n\nBROKEN = (\n'
    } >"$dir/before-broken.py"
    {
        command cat "$dir/tests/test_late.py"
        command printf '\n\nBROKEN = (\n)\n'
    } >"$dir/tests/test_broken.py"
    run_verify "$dir/before-broken.py" "$dir/tests/test_broken.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestLate" \
        "py: an unscannable original falls back to the loud over-report (#1560)"
    # An unscannable RESULT supplies nothing: its string text could otherwise
    # pose as the hoisted Fixture::new, or as the misplaced test_z.
    local case_name
    for case_name in sup zero; do
        {
            command cat "$dir/tests/test_$case_name.py"
            command printf '\n\nBROKEN = (\n'
        } >"$dir/tests/test_${case_name}_broken.py"
        run_verify "$dir/before-$case_name.py" "$dir/tests/test_${case_name}_broken.py"
        assert_parity
        assert_contains "$VERIFY_OUT" "split-unit-lost" \
            "py: string text in an unscannable result supplies nothing ($case_name) (#1560)"
    done
}

test_py_string_text_is_not_a_unit() {
    # A column-zero `def` inside a py string defines nothing, so it can neither
    # stand in for a dropped unit nor be demanded of an intact move (#1569).
    local dir="$WORKDIR/string-units"
    command mkdir -p "$dir/tests"
    local keep='def keep():\n    s = """\n    x\n"""\n    return s\n'
    local gone='def gone():\n    return 1\n'
    local other='def other():\n    return 3\n'

    # `gone` survives only as text.
    command printf "$gone\n\n$keep\n\n$other" >"$dir/before.py"
    command printf "$keep\n\nDOC = \"\"\"\n$gone\"\"\"\n" >"$dir/a.py"
    command printf "$other" >"$dir/b.py"
    run_verify "$dir/before.py" "$dir/a.py" "$dir/b.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "1 top-level unit(s) present before the split are absent after: gone" \
        "py: def text in a string does not stand in for a dropped unit (#1569)"

    # A result that does not scan cleanly cannot tell text from code, so it
    # supplies no names.
    {
        command cat "$dir/a.py"
        command printf '\n\nBROKEN = (\n'
    } >"$dir/a-broken.py"
    run_verify "$dir/before.py" "$dir/a-broken.py" "$dir/b.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: gone, keep" \
        "py: an unscannable result supplies no unit names (#1569)"

    # The same text in the ORIGINAL is not demanded: a result never supplies it,
    # so only the original's own blanking can verify this.
    command printf "$keep\n\nDOC = \"\"\"\n$gone\"\"\"\n\n\n$other" >"$dir/before-text.py"
    run_verify "$dir/before-text.py" "$dir/a.py" "$dir/b.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "all 2 top-level unit(s) preserved" \
        "py: an intact move of a file with def text in a string verifies (#1569)"

    # An original that does not scan keeps demanding its raw names.
    {
        command cat "$dir/before.py"
        command printf '\n\nBROKEN = (\n'
    } >"$dir/before-broken.py"
    command printf "$keep\n\n$gone" >"$dir/no-other.py"
    run_verify "$dir/before-broken.py" "$dir/no-other.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: other" \
        "py: an unscannable original still demands its units (#1569)"

    # A 3.12 f-string may nest its own quotes. Pairing quotes up instead would
    # let the stray ones in the comment hide `gone` as text, dropping the demand.
    local nest='a = f"{"""x"""}"\n'
    command printf "$nest\n\n$gone\n\n# \"\"\"\n$other" >"$dir/before-fstr.py"
    command printf "$nest\n\n# \"\"\"\n$other" >"$dir/fstr.py"
    run_verify "$dir/before-fstr.py" "$dir/fstr.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: gone" \
        "py: a nested-quote f-string cannot hide a dropped unit (#1569)"
    # Such a file still scans, so an intact split of one verifies.
    command printf "$nest\n\n$gone\n\n$other" >"$dir/before-fstr-ok.py"
    command printf "$nest\n\n$gone" >"$dir/fstr-ok.py"
    run_verify "$dir/before-fstr-ok.py" "$dir/fstr-ok.py" "$dir/b.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "all 2 top-level unit(s) preserved" \
        "py: an f-string nesting a plain quote still verifies (#1569)"

    # The text must not end a test container's span either: test_b sits after
    # it, and nothing else would demand test_b.
    {
        command printf 'class TestDoc:\n    def test_a(self):\n        s = """\n'
        command printf '@mark\ndef fake():\n"""\n        assert s\n\n'
        command printf '    def test_b(self):\n        assert 2\n'
    } >"$dir/before-box.py"
    command printf 'def test_a():\n    s = """\n@mark\ndef fake():\n"""\n    assert s\n' \
        >"$dir/tests/test_box_dropped.py"
    {
        command cat "$dir/tests/test_box_dropped.py"
        command printf '\n\ndef test_b():\n    assert 2\n'
    } >"$dir/tests/test_box.py"
    run_verify "$dir/before-box.py" "$dir/tests/test_box.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "all 1 top-level unit(s) preserved" \
        "py: a test class holding def text in a string verifies when moved intact (#1569)"
    run_verify "$dir/before-box.py" "$dir/tests/test_box_dropped.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestDoc" \
        "py: a test after def text in a string is still demanded (#1569)"
    # Every line of test_b survives, but nested: only its name can report it.
    {
        command cat "$dir/tests/test_box_dropped.py"
        command printf '\n\ndef outer():\n    def test_b():\n        assert 2\n'
    } >"$dir/tests/test_box_nested.py"
    run_verify "$dir/before-box.py" "$dir/tests/test_box_nested.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestDoc" \
        "py: a member after def text in a string is demanded by name (#1569)"
    # The text is content: a decorator line in it is not an attribute run.
    local line
    for line in '@mark' 'def fake():'; do
        command grep -vxF -- "$line" "$dir/tests/test_box.py" >"$dir/tests/test_box_text.py"
        run_verify "$dir/before-box.py" "$dir/tests/test_box_text.py"
        assert_parity
        assert_contains "$VERIFY_OUT" "absent after: TestDoc" \
            "py: string text '$line' in a test class is demanded as content (#1569)"
    done
}

test_nested_container_members_keep_their_parent() {
    # #1510's nested keying is language-agnostic: py and Swift containers, a
    # three-level Rust module, a deeper-before-first-level member, and a key
    # that already existed before the split. Every counter keeps its body
    # lines in the results, so only the parent-qualified key can fail it.
    local dir="$WORKDIR/nested-keys"
    command mkdir -p "$dir/src" "$dir/tests"

    # py: a test method holding a nested helper def.
    {
        command printf 'class TestFoo:\n'
        command printf '    def test_a(self):\n        def helper():\n            return 1\n'
        command printf '        assert helper() == 1\n'
    } >"$dir/before.py"
    command printf 'def test_a():\n    def helper():\n        return 1\n    assert helper() == 1\n' \
        >"$dir/tests/test_nested.py"
    run_verify "$dir/before.py" "$dir/tests/test_nested.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a nested helper def moved inside its method verifies (#1510)"
    command printf 'def helper():\n    return 1\n\n\ndef test_a():\n    assert helper() == 1\n' \
        >"$dir/tests/test_hoisted.py"
    run_verify "$dir/before.py" "$dir/tests/test_hoisted.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestFoo" \
        "py: a nested helper hoisted to top level cannot vouch for itself (#1510)"

    # Swift: an XCTestCase holding a nested helper type with a method.
    {
        command printf 'import XCTest\n\nfinal class FooTests: XCTestCase {\n'
        command printf '    struct Fixture {\n        func make() -> Int {\n            return 1\n        }\n    }\n'
        command printf '    func testA() {\n        XCTAssertEqual(Fixture().make(), 1)\n    }\n}\n'
    } >"$dir/before.swift"
    {
        command printf 'import Testing\n\n'
        command printf 'struct Fixture {\n    func make() -> Int {\n        return 1\n    }\n}\n'
        command printf '@Test\nfunc testA() {\n    XCTAssertEqual(Fixture().make(), 1)\n}\n'
    } >"$dir/tests/FooNested.swift"
    run_verify "$dir/before.swift" "$dir/tests/FooNested.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: a nested helper type moved intact verifies (#1510)"
    {
        command printf 'import Testing\n\n'
        command printf 'struct Fixture {\n}\n'
        command printf 'func make() -> Int {\n    return 1\n}\n'
        command printf '@Test\nfunc testA() {\n    XCTAssertEqual(Fixture().make(), 1)\n}\n'
    } >"$dir/tests/FooHoisted.swift"
    run_verify "$dir/before.swift" "$dir/tests/FooHoisted.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: FooTests" \
        "swift: a method hoisted out of its nested type keeps the class lost (#1510)"

    # rust: three levels deep, flattened under the first-level parent.
    command printf 'pub fn alpha() -> u32 {\n    1\n}\n' >"$dir/src/lib.rs"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    mod helpers {\n        mod deep {\n            fn x() {}\n        }\n    }\n'
        command printf '    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before-deep.rs"
    {
        command printf 'mod helpers {\n    mod deep {\n        fn x() {}\n    }\n}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/deep.rs"
    run_verify "$dir/before-deep.rs" "$dir/src/lib.rs" "$dir/tests/deep.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a three-level nested module moved intact verifies (#1510)"
    {
        command printf 'mod helpers {\n    mod deep {\n    }\n}\n'
        command printf 'fn x() {}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/deep-hoisted.rs"
    run_verify "$dir/before-deep.rs" "$dir/src/lib.rs" "$dir/tests/deep-hoisted.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a deep member hoisted to top level stays lost (#1510)"

    # rust: a member deeper than one that FOLLOWS it has no parent yet, so it
    # stays bare and is vouched for by a top-level unit (the pre-#1510 rule).
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n        fn early() {}\n    fn t_one() {}\n}\n'
    } >"$dir/before-early.rs"
    command printf 'fn early() {}\nfn t_one() {}\n' >"$dir/tests/early.rs"
    run_verify "$dir/before-early.rs" "$dir/src/lib.rs" "$dir/tests/early.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a deeper member before any first-level one stays bare (#1510)"

    # rust: `Fixture` and `Fixture::new` already existed before the split (a
    # production impl that stays in src/), so neither may vouch for the test
    # module's own `impl Fixture { fn new }` even when it moves intact: an
    # over-report, pinned. A pre-existing qualified key always implies its bare
    # parent existed too, so the bare-name exclusion is what blocks this; no
    # separate qualified-key exclusion exists (it could never fire).
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf 'impl Fixture {\n    fn new() -> Self {\n        Fixture { v: 2 }\n    }\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    impl Fixture {\n        fn new() -> Self {\n            Fixture { v: 1 }\n        }\n    }\n'
        command printf '    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before-collide.rs"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf 'impl Fixture {\n    fn new() -> Self {\n        Fixture { v: 2 }\n    }\n}\n'
    } >"$dir/src/collide.rs"
    {
        command printf 'impl Fixture {\n    fn new() -> Self {\n        Fixture { v: 1 }\n    }\n}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/collide.rs"
    run_verify "$dir/before-collide.rs" "$dir/src/collide.rs" "$dir/tests/collide.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a key that existed before the split never vouches (#1510)"

    # rust: MIXED tab/space member indents. Depth is a character count, so a
    # one-tab `fn t_one` ranks first-level and the two-tab `fn new` and
    # four-space `impl Fixture` both key bare; a gutted impl plus a hoisted
    # bare `fn new` would then supply every key with every body line intact.
    # A mixed container is never vouched for: it stays lost (#1510).
    command printf 'impl Fixture {\n}\nfn new() -> Self {\n    Fixture { v: 1 }\n}\n#[test]\nfn t_one() {}\n' \
        >"$dir/tests/mixed.rs"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    impl Fixture {\n\t\tfn new() -> Self {\n\t\t\tFixture { v: 1 }\n\t\t}\n    }\n'
        command printf '\t#[test]\n\tfn t_one() {}\n}\n'
    } >"$dir/before-mixed.rs"
    run_verify "$dir/before-mixed.rs" "$dir/src/lib.rs" "$dir/tests/mixed.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: mixed tab/space member indents never vouch (#1510)"

    # Uniform tabs are fine: the same module tab-indented, moved intact, verifies.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n\timpl Fixture {\n\t\tfn new() -> Self {\n\t\t\tFixture { v: 1 }\n\t\t}\n\t}\n'
        command printf '\t#[test]\n\tfn t_one() {}\n}\n'
    } >"$dir/before-tabs.rs"
    command printf 'impl Fixture {\n\tfn new() -> Self {\n\t\tFixture { v: 1 }\n\t}\n}\n#[test]\nfn t_one() {}\n' \
        >"$dir/tests/tabs.rs"
    run_verify "$dir/before-tabs.rs" "$dir/src/lib.rs" "$dir/tests/tabs.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a uniformly tab-indented module moved intact verifies (#1510)"

    # Only the parent's OWN block supplies `Parent::name`. A unit's span runs to
    # the next unit header, so a member hoisted out of its parent into a
    # following top-level non-unit block (a py `if`, a Rust macro call) must
    # not be credited to the parent; body lines survive, so only the span rule
    # can fail these (#1510).
    {
        command printf 'class TestThing:\n    class Fixture:\n        x = 2\n\n'
        command printf '        def new():\n            return 1\n\n'
        command printf '    def test_a(self):\n        assert 1 == 1\n'
    } >"$dir/before-block.py"
    {
        command printf 'import os\n\n\nclass Fixture:\n    x = 2\n\n'
        command printf '    def new():\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_block_ok.py"
    run_verify "$dir/before-block.py" "$dir/tests/test_block_ok.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a nested class moved intact with its method verifies (#1510)"
    {
        command printf 'import os\n\n\nclass Fixture:\n    x = 2\n\n\n'
        command printf 'if os.environ:\n    def new():\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_block_if.py"
    run_verify "$dir/before-block.py" "$dir/tests/test_block_if.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestThing" \
        "py: a method hoisted into a top-level if block is not its class's (#1510)"
    {
        command printf 'impl Fixture {\n}\n'
        command printf 'helpers! {\n    fn new() -> Self {\n        Fixture { v: 1 }\n    }\n}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/block-macro.rs"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    impl Fixture {\n        fn new() -> Self {\n            Fixture { v: 1 }\n        }\n    }\n'
        command printf '    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before-block.rs"
    run_verify "$dir/before-block.rs" "$dir/src/lib.rs" "$dir/tests/block-macro.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a fn moved into a macro block after its emptied impl stays lost (#1510)"

    # The block does NOT end at a header continuation or a column-zero
    # comment: a wrapped py class header's `):`, a Rust `where` clause and its
    # `{`, and a `//` line all keep the parent's block open, so each nested
    # member moved intact behind one still verifies (#1510).
    {
        command printf 'class TestWrap:\n    class Fixture(\n        Base,\n    ):\n'
        command printf '        def new():\n            return 1\n\n'
        command printf '    def test_a(self):\n        assert 1 == 1\n'
    } >"$dir/before-wrap.py"
    {
        command printf 'class Fixture(\n    Base,\n):\n'
        command printf '    def new():\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_wrap.py"
    run_verify "$dir/before-wrap.py" "$dir/tests/test_wrap.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a wrapped class header's ): keeps the block open (#1510)"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    impl<T> Fixture<T>\n    where\n        T: Copy,\n    {\n'
        command printf '        // build one\n        fn new() -> u32 {\n            7\n        }\n    }\n'
        command printf '    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before-where.rs"
    {
        command printf 'impl<T> Fixture<T>\nwhere\n    T: Copy,\n{\n'
        command printf '// build one\n    fn new() -> u32 {\n        7\n    }\n}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/where.rs"
    run_verify "$dir/before-where.rs" "$dir/src/lib.rs" "$dir/tests/where.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a where clause, its { and a column-zero comment keep the block open (#1510)"

    # A form-feed-led line is column zero in BOTH runtimes (bash reads `^[ \t]`,
    # the .py the same two bytes), so it ends the block identically: parity,
    # and the safe under-supply (#1510).
    {
        command printf 'class Fixture:\n    x = 2\n\f\n'
        command printf '    def new():\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_formfeed.py"
    run_verify "$dir/before-block.py" "$dir/tests/test_formfeed.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestThing" \
        "py: a form-feed line ends the block in both runtimes (#1510)"

    # A column-zero py `#` comment keeps the block open in both runtimes.
    {
        command printf 'class Fixture:\n    x = 2\n# note\n'
        command printf '    def new():\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_comment.py"
    run_verify "$dir/before-block.py" "$dir/tests/test_comment.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a column-zero comment keeps the block open (#1510)"

    # CRLF line endings: blank lines are a lone CR and every header ends in
    # one; both runtimes still read the same blocks and agree.
    # awk, not `sed 's/$/\r/'`: BSD sed writes a literal `r` for `\r`.
    command awk '{ printf "%s\r\n", $0 }' "$dir/before-block.py" >"$dir/before-crlf.py"
    command awk '{ printf "%s\r\n", $0 }' "$dir/tests/test_block_ok.py" >"$dir/tests/test_crlf.py"
    run_verify "$dir/before-crlf.py" "$dir/tests/test_crlf.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a CRLF nested move verifies in both runtimes (#1510)"

    # rust: a level-3 member keeps its FULL chain (#1536). `fn x` moving from
    # `outer::a` to `outer::b` keeps every body line and every unit name, so
    # only the chain key `outer::a::x` can fail it; flattened under the
    # first-level `outer` it read `outer::x` on both sides and verified.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    mod outer {\n        mod a {\n            fn x() {}\n        }\n'
        command printf '        mod b {\n        }\n    }\n    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before-reparent.rs"
    command printf 'mod outer {\n    mod a {\n        fn x() {}\n    }\n    mod b {\n    }\n}\n#[test]\nfn t_one() {}\n' \
        >"$dir/tests/reparent-ok.rs"
    run_verify "$dir/before-reparent.rs" "$dir/src/lib.rs" "$dir/tests/reparent-ok.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a level-3 member moved with its level-2 parent verifies (#1536)"
    command printf 'mod outer {\n    mod a {\n    }\n    mod b {\n        fn x() {}\n    }\n}\n#[test]\nfn t_one() {}\n' \
        >"$dir/tests/reparent.rs"
    run_verify "$dir/before-reparent.rs" "$dir/src/lib.rs" "$dir/tests/reparent.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a level-3 member re-parented under the same first-level member is lost (#1536)"

    # The chain has no depth cap: a level-4 `fn x` moving from `outer::a::b`
    # to `outer::a::c` is lost too, while the intact move verifies (#1536).
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    mod outer {\n        mod a {\n            mod b {\n                fn x() {}\n            }\n'
        command printf '            mod c {\n            }\n        }\n    }\n    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before-deep4.rs"
    command printf 'mod outer {\n    mod a {\n        mod b {\n            fn x() {}\n        }\n        mod c {\n        }\n    }\n}\n#[test]\nfn t_one() {}\n' \
        >"$dir/tests/deep4-ok.rs"
    run_verify "$dir/before-deep4.rs" "$dir/src/lib.rs" "$dir/tests/deep4-ok.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a level-4 member moved with its parents verifies (#1536)"
    command printf 'mod outer {\n    mod a {\n        mod b {\n        }\n        mod c {\n            fn x() {}\n        }\n    }\n}\n#[test]\nfn t_one() {}\n' \
        >"$dir/tests/deep4.rs"
    run_verify "$dir/before-deep4.rs" "$dir/src/lib.rs" "$dir/tests/deep4.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a level-4 member re-parented under the same level-2 member is lost (#1536)"

    # py: the same re-parenting inside a test class (#1536).
    {
        command printf 'class TestChain:\n    class Outer:\n        class A:\n            def x():\n                return 1\n\n'
        command printf '        class B:\n            y = 2\n\n    def test_a(self):\n        assert 1 == 1\n'
    } >"$dir/before-chain.py"
    {
        command printf 'class Outer:\n    class A:\n        def x():\n            return 1\n\n'
        command printf '    class B:\n        y = 2\n\n\ndef test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_chain_ok.py"
    run_verify "$dir/before-chain.py" "$dir/tests/test_chain_ok.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a level-3 method moved with its level-2 class verifies (#1536)"
    {
        command printf 'class Outer:\n    class A:\n        z = 0\n\n'
        command printf '    class B:\n        y = 2\n\n        def x():\n            return 1\n\n\ndef test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_chain.py"
    run_verify "$dir/before-chain.py" "$dir/tests/test_chain.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestChain" \
        "py: a level-3 method re-parented under the same first-level class is lost (#1536)"

    # rust: the supply chain ranks depth by character count, so a unit whose
    # header indents MIX tabs and spaces supplies nothing (#1536). Here a
    # five-tab `fn x` sits after `mod a` closed and would rank under it,
    # supplying `outer::a::x` for a member that left `a`.
    {
        command printf 'mod outer {\n    mod a {\n    }\n\t\t\t\t\tfn x() {}\n    mod b {\n    }\n}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/reparent-mixed.rs"
    run_verify "$dir/before-reparent.rs" "$dir/src/lib.rs" "$dir/tests/reparent-mixed.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a supplied unit with mixed tab/space header indents never vouches (#1536)"

    # The guard is per UNIT: a conventionally indented unit AFTER the mixed one
    # still supplies, so only the first of two test containers is lost (#1536).
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests_a {\n    mod outer {\n        mod a {\n            fn x() {}\n        }\n'
        command printf '        mod b {\n        }\n    }\n}\n\n'
        command printf '#[cfg(test)]\nmod tests_b {\n    mod helper {\n        fn h() {}\n    }\n}\n'
    } >"$dir/before-mixed-two.rs"
    {
        command printf 'mod outer {\n    mod a {\n    }\n\t\t\t\t\tfn x() {}\n    mod b {\n    }\n}\n'
        command printf 'mod helper {\n    fn h() {}\n}\n'
    } >"$dir/tests/mixed-two.rs"
    run_verify "$dir/before-mixed-two.rs" "$dir/src/lib.rs" "$dir/tests/mixed-two.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests_a" \
        "rust: the mixed unit's container is lost (#1536)"
    assert_not_contains "$VERIFY_OUT" "tests_b" \
        "rust: the mixed-indent guard resets for the next unit (#1536)"

    # py: a form-feed-led line inside a test container is column zero in both
    # runtimes (#1536: the .py once read it as indented via str.isspace, a
    # parity drift). Column zero no longer means "not body" (#1546): a
    # dropped column-zero statement inside the span is demanded by BOTH
    # runtimes' body check, not left to LOC conservation and its tolerance.
    {
        command printf 'class TestFeed:\n    def test_a(self):\n        assert 1 == 1\n'
        command printf '\fcheck(1)\n'
    } >"$dir/before-feed.py"
    command printf 'def test_a():\n    assert 1 == 1\n' >"$dir/tests/test_feed.py"
    run_verify "$dir/before-feed.py" "$dir/tests/test_feed.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestFeed" \
        "py: a dropped form-feed-led container line is a loss in both runtimes (#1546)"
}

test_early_nested_container_keeps_its_parent() {
    # #1537 for the brace languages: a member nested BEFORE the container's
    # first shallower member still keeps its parent, `helpers::x`. The py pair
    # is in test_py_nested_method_keeps_its_self_receiver. Each hoisted result
    # keeps every body line, so only the qualified key can fail it (#1563).
    local dir="$WORKDIR/early-nested"
    command mkdir -p "$dir/src" "$dir/tests"

    # rust: `mod helpers` sits deeper than `t_one`, inside a macro block.
    command printf 'pub fn alpha() -> u32 {\n    1\n}\n' >"$dir/src/lib.rs"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    wrap! {\n        mod helpers {\n            fn x() {}\n        }\n    }\n'
        command printf '    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before.rs"
    {
        command printf 'wrap! {\n}\nmod helpers {\n    fn x() {}\n}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/early.rs"
    run_verify "$dir/before.rs" "$dir/src/lib.rs" "$dir/tests/early.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a module nested before any first-level member, moved intact, verifies (#1563)"
    {
        command printf 'wrap! {\n}\nmod helpers {\n}\nfn x() {}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/early-hoisted.rs"
    run_verify "$dir/before.rs" "$dir/src/lib.rs" "$dir/tests/early-hoisted.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a fn hoisted out of an early nested module stays lost (#1563)"

    # swift: `struct Fixture` sits deeper than `testA`, under `#if DEBUG`.
    {
        command printf 'import XCTest\n\nfinal class FooTests: XCTestCase {\n    #if DEBUG\n'
        command printf '        struct Fixture {\n            func make() -> Int {\n                return 1\n            }\n        }\n    #endif\n'
        command printf '    func testA() {\n        XCTAssertEqual(Fixture().make(), 1)\n    }\n}\n'
    } >"$dir/before.swift"
    {
        command printf 'import Testing\n\n#if DEBUG\n'
        command printf 'struct Fixture {\n    func make() -> Int {\n        return 1\n    }\n}\n#endif\n'
        command printf '@Test\nfunc testA() {\n    XCTAssertEqual(Fixture().make(), 1)\n}\n'
    } >"$dir/tests/FooEarly.swift"
    run_verify "$dir/before.swift" "$dir/tests/FooEarly.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: a type nested before any first-level member, moved intact, verifies (#1563)"
    {
        command printf 'import Testing\n\n#if DEBUG\n'
        command printf 'struct Fixture {\n}\nfunc make() -> Int {\n    return 1\n}\n#endif\n'
        command printf '@Test\nfunc testA() {\n    XCTAssertEqual(Fixture().make(), 1)\n}\n'
    } >"$dir/tests/FooEarlyHoisted.swift"
    run_verify "$dir/before.swift" "$dir/tests/FooEarlyHoisted.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: FooTests" \
        "swift: a method hoisted out of an early nested type stays lost (#1563)"
}

test_rust_split_is_verified_by_unit_name() {
    local orig kept moved lossy
    orig="$WORKDIR/rs-orig.rs"
    {
        command printf 'pub fn render_all(x: u32) -> u32 {\n    parse_entry(x)\n}\n\n'
        command printf 'pub fn parse_entry(x: u32) -> u32 {\n    x + 1\n}\n\n'
        command printf 'impl Display for Doc {\n    fn fmt(&self) -> R {\n        w()\n    }\n}\n'
    } >"$orig"

    kept="$WORKDIR/rs-kept.rs"
    {
        command printf 'use parse::parse_entry;\n\n'
        command printf 'pub fn render_all(x: u32) -> u32 {\n    parse_entry(x)\n}\n'
    } >"$kept"

    # The impl block moves as ONE unit — the granularity decision #727 records.
    # Its unit name is the TYPE (`Doc`), not the trait, so a regression that
    # reverted to trait-capture would look for `Display` and report it lost.
    moved="$WORKDIR/rs-parse.rs"
    {
        command printf 'pub fn parse_entry(x: u32) -> u32 {\n    x + 1\n}\n\n'
        command printf 'impl Display for Doc {\n    fn fmt(&self) -> R {\n        w()\n    }\n}\n'
    } >"$moved"

    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a sound impl/fn split verifies clean"

    # Lossy: the impl block never reached the destination.
    lossy="$WORKDIR/rs-lossy.rs"
    command printf 'pub fn parse_entry(x: u32) -> u32 {\n    x + 1\n}\n' >"$lossy"

    run_verify "$orig" "$kept" "$lossy"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "rust: a dropped impl block is detected as a lost unit"
    assert_contains "$VERIFY_OUT" "Doc" \
        "rust: the lost impl is NAMED by its type, not by its trait"
}

test_go_method_split_is_verified_by_receiver_name() {
    local orig kept moved lossy
    orig="$WORKDIR/go-orig.go"
    {
        command printf 'package app\n\n'
        command printf 'func MainEntry(s string) string {\n\treturn s\n}\n\n'
        command printf 'func (r *Repo) GetOne(id string) string {\n\treturn id\n}\n\n'
        command printf 'func (r *Repo) PutOne(id string) error {\n\treturn nil\n}\n'
    } >"$orig"

    kept="$WORKDIR/go-kept.go"
    {
        command printf 'package app\n\n'
        command printf 'func MainEntry(s string) string {\n\treturn s\n}\n'
    } >"$kept"

    moved="$WORKDIR/go-repo.go"
    {
        command printf 'package app\n\n'
        command printf 'func (r *Repo) GetOne(id string) string {\n\treturn id\n}\n\n'
        command printf 'func (r *Repo) PutOne(id string) error {\n\treturn nil\n}\n'
    } >"$moved"

    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "go: a sound receiver-method split verifies clean"

    # Lossy: PutOne never reached the destination. Before #727 methods were
    # INVISIBLE to unit_name, so neither method was a unit and this loss was
    # undetectable — the split would have verified clean.
    lossy="$WORKDIR/go-lossy.go"
    {
        command printf 'package app\n\n'
        command printf 'func (r *Repo) GetOne(id string) string {\n\treturn id\n}\n'
    } >"$lossy"

    run_verify "$orig" "$kept" "$lossy"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "go: a dropped receiver method is detected as a lost unit"
    assert_contains "$VERIFY_OUT" "Repo_PutOne" \
        "go: the lost method is NAMED receiver-first, proving the receiver join"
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

# --- check 3: fan-in resolution ----------------------------------------------
# The positive fixture for the one check that would otherwise appear ONLY as a
# negative assertion inside the sound-split case. Per this suite's own rule,
# a check asserted only silent is indistinguishable from a check that never
# fires — so this engineers a genuinely dangling call site.
#
# The shape matters: `helper` must be DROPPED from the result set while a
# SURVIVING unit still calls it by name. A fixture that merely deleted an
# unreferenced unit would trip check 2 (unit preservation) instead and prove
# nothing about fan-in.
test_dangling_reference_is_detected() {
    local orig="$WORKDIR/fanin-orig.py" kept="$WORKDIR/fanin-kept.py" moved="$WORKDIR/fanin-moved.py"
    {
        command printf 'def helper(x):\n    return x * 2\n\n'
        command printf 'def compute(x):\n    return helper(x) + 1\n\n'
        command printf 'def report(x):\n    return compute(x)\n'
    } >"$orig"
    # The post-split original keeps report + compute — and compute STILL calls
    # helper by name...
    {
        command printf 'def compute(x):\n    return helper(x) + 1\n\n'
        command printf 'def report(x):\n    return compute(x)\n'
    } >"$kept"
    # ...but the destination file never received helper. The call now dangles.
    command printf 'def unrelated(x):\n    return x\n' >"$moved"

    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-fanin-dangling" "a dangling call site is reported"
    assert_contains "$VERIFY_OUT" "helper" "the report NAMES the unit whose callers dangle"
    assert_not_contains "$VERIFY_OUT" "split-verified" "a split with a dangling reference is not verified"
}

# --- check 4: markdown reachability ------------------------------------------
# THE pair the issue calls out. Same content moved in both; only the pointer
# differs. A check that merely noticed "content moved" would pass both.
test_unreachable_moved_heading_is_detected() {
    setup_md_fixtures
    run_verify "$MD_ORIG" "$MD_BAD" "$MD_DETAIL"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-heading-unreachable" \
        "prose moved out with no link left behind is reported"
    assert_contains "$VERIFY_OUT" "Configuration" "the report NAMES an unreachable heading"
    assert_not_contains "$VERIFY_OUT" "split-verified" "a lossy prose split is not verified"
}

# A heading dropped from EVERY result file is unreachable no matter how many
# links the original carries. This is the bash/python divergence cycle 2 caught:
# the bash port checked only "does the original link to a moved-into file?" and
# never "did the heading survive anywhere?", so a genuinely LOST section passed
# as `split-verified` while python flagged it.
#
# The fixture is shaped to make link-presence and heading-survival DISAGREE — the
# original links to detail.md (real, and it did receive Configuration) while
# Troubleshooting exists nowhere. The MD_BAD/MD_GOOD pair above cannot catch this:
# both put every moved heading in MD_DETAIL, so survival is always true there and
# the two conditions never separate. That is precisely why this fixture is its own
# case rather than an assertion bolted onto an existing one.
test_dropped_heading_is_unreachable_despite_a_link() {
    local orig="$WORKDIR/drop-orig.md" post="$WORKDIR/drop-post.md" detail="$WORKDIR/drop-detail.md"
    {
        command printf '# Guide\n\nIntro text.\n\n'
        command printf '## Installation\n\nInstall steps here.\n\n'
        command printf '## Configuration\n\nConfig details here.\n\n'
        command printf '## Troubleshooting\n\nTrouble details here.\n'
    } >"$orig"
    # A real, resolvable link to the moved-into file...
    {
        command printf '# Guide\n\nIntro text.\n\n'
        command printf '## Installation\n\nInstall steps here.\n\n'
        command printf 'See [Details](drop-detail.md) for configuration.\n'
    } >"$post"
    # ...which received Configuration but NOT Troubleshooting.
    {
        command printf '# Details\n\n'
        command printf '## Configuration\n\nConfig details here.\n'
    } >"$detail"

    run_verify "$orig" "$post" "$detail"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-heading-unreachable" \
        "a heading present in NO result file is unreachable even when the original links elsewhere"
    assert_contains "$VERIFY_OUT" "Troubleshooting" "the report names the genuinely lost heading"
    assert_not_contains "$VERIFY_OUT" "Configuration" \
        "the heading that DID survive and is linked is not falsely reported"
    assert_not_contains "$VERIFY_OUT" "split-verified" "a split that lost a section is not verified"
}

# MULTI-DESTINATION reachability, the gap that let a shared defect ship.
#
# Every markdown fixture above passes exactly ONE moved-into file, so "is this
# heading's own destination linked?" and "is any destination linked?" are the
# same question and no fixture could tell them apart. With TWO destinations they
# diverge: a link to A wrongly vouched for content in B, and the tool reported
# `split-verified` while B was unreachable. BOTH impls had it, so the parity
# assertion was green throughout — the parity-gate-hides-a-shared-defect class,
# which only a fixture asserting the INTENDED behavior can catch.
#
# The pair differs solely in whether the second destination is linked.
setup_multi_dest_fixtures() {
    MULTI_ORIG="$WORKDIR/multi.md"
    {
        command printf '# Guide\n\nIntro.\n\n'
        command printf '## Alpha\n\nAlpha body.\n\n'
        command printf '## Beta\n\nBeta body.\n'
    } >"$MULTI_ORIG"
    MULTI_A="$WORKDIR/multi-a.md"
    command printf '# A\n\n## Alpha\n\nAlpha body.\n' >"$MULTI_A"
    MULTI_B="$WORKDIR/multi-b.md"
    command printf '# B\n\n## Beta\n\nBeta body.\n' >"$MULTI_B"
}

test_second_destination_needs_its_own_link() {
    setup_multi_dest_fixtures
    local post="$WORKDIR/multi-post-bad.md"
    # Links ONLY to multi-a.md; nothing points at multi-b.md.
    {
        command printf '# Guide\n\nIntro.\n\n'
        command printf 'See [Alpha](multi-a.md) for details.\n'
    } >"$post"

    run_verify "$MULTI_ORIG" "$post" "$MULTI_A" "$MULTI_B"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-heading-unreachable" \
        "a link to one destination does not vouch for a heading in another"
    assert_contains "$VERIFY_OUT" "Beta" "the report names the heading whose destination is unlinked"
    assert_not_contains "$VERIFY_OUT" "Alpha" "the properly-linked heading is not falsely reported"
    assert_not_contains "$VERIFY_OUT" "split-verified" "a partially-linked split is not verified"
}

test_all_destinations_linked_verifies() {
    setup_multi_dest_fixtures
    local post="$WORKDIR/multi-post-good.md"
    {
        command printf '# Guide\n\nIntro.\n\n'
        command printf 'See [Alpha](multi-a.md) and [Beta](multi-b.md) for details.\n'
    } >"$post"

    run_verify "$MULTI_ORIG" "$post" "$MULTI_A" "$MULTI_B"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "linking every destination makes a multi-file split sound"
    assert_not_contains "$VERIFY_OUT" "split-heading-unreachable" \
        "no heading is reported unreachable when each destination is linked"
}

test_linked_moved_heading_passes() {
    setup_md_fixtures
    run_verify "$MD_ORIG" "$MD_GOOD" "$MD_DETAIL"
    assert_parity
    assert_not_contains "$VERIFY_OUT" "split-heading-unreachable" \
        "a one-line pointer makes the moved content reachable (progressive disclosure)"
    assert_contains "$VERIFY_OUT" "split-verified" "a sound prose split is reported as non-lossy"
}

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

# --- Check 5: the memory-bundle index line (#729) ---------------------------
# The scanner's concept-split row ends "AND add its index line (an extracted
# concept with no index line is an orphan)". That was advisory English inside an
# evidence string: nothing verified the second half was done. An agent following
# the first half only produces #697 — the lesson on disk, absent from the index,
# never recalled, nothing erroring.
#
# The fixture must be built so the ONLY difference between firing and not is the
# index line itself; if any other check also fired, the counter-case would go
# green for the wrong reason and prove nothing.
sv_bundle_fixture() {
    local root="$1"
    command mkdir -p "$root/.claude/memory"
    # Pre-split snapshot: two lessons in one file. Deliberately at a TEMP path
    # OUTSIDE the bundle, exactly as the argument contract describes
    # (`git show HEAD:path > /tmp/before.md`) — this is what makes the
    # classify-on-results[0] behavior load-bearing rather than incidental.
    command printf '# First lesson\n\nalpha text\n\n# Second lesson\n\nbeta text\n' \
        >"$root/before.md"
    # Post-split original keeps lesson 1 AND links to the extracted half, so
    # check 4 (markdown reachability) is satisfied and cannot be the thing that
    # fires.
    command printf '# First lesson\n\nalpha text\n\nSee [second](second-lesson.md).\n' \
        >"$root/.claude/memory/two-lessons.md"
    command printf '# Second lesson\n\nbeta text\n' \
        >"$root/.claude/memory/second-lesson.md"
}

test_extracted_concept_without_index_line_is_orphaned() {
    local root="$WORKDIR/orphan" out sv_prev
    sv_bundle_fixture "$root"
    # An index that does NOT name the extracted concept.
    command printf '# Memory index\n\n- [two-lessons](two-lessons.md) — hook\n' \
        >"$root/.claude/memory/MEMORY.md"

    # cd in THIS shell, not a subshell: run_verify sets VERIFY_OUT, which a
    # subshell would discard. Relative paths matter — the bundle root is
    # relative, so the tool must be run from the fixture root.
    sv_prev="$PWD"
    cd "$root" || return 1
    run_verify before.md .claude/memory/two-lessons.md .claude/memory/second-lesson.md
    cd "$sv_prev" || return 1
    out="$VERIFY_OUT"
    assert_parity

    assert_contains "$out" "split-memory-orphan" \
        "an extracted concept absent from the index is reported"
    assert_contains "$out" "second-lesson.md" \
        "the orphaned concept is NAMED, so the fix is actionable"
    assert_not_contains "$out" "split-verified" \
        "a split with an orphaned concept does not verify clean"
}

# THE COUNTER-CASE, and the reason this pair is not a tautology: the ONLY change
# is the index line. If the check were keyed off anything else — the link, the
# file existing, the heading — this case would stay red.
test_extracted_concept_with_index_line_verifies() {
    local root="$WORKDIR/indexed" out sv_prev
    sv_bundle_fixture "$root"
    command printf '# Memory index\n\n- [two-lessons](two-lessons.md) — hook\n- [second-lesson](second-lesson.md) — the second lesson\n' \
        >"$root/.claude/memory/MEMORY.md"

    # cd in THIS shell, not a subshell: run_verify sets VERIFY_OUT, which a
    # subshell would discard. Relative paths matter — the bundle root is
    # relative, so the tool must be run from the fixture root.
    sv_prev="$PWD"
    cd "$root" || return 1
    run_verify before.md .claude/memory/two-lessons.md .claude/memory/second-lesson.md
    cd "$sv_prev" || return 1
    out="$VERIFY_OUT"
    assert_parity

    assert_not_contains "$out" "split-memory-orphan" \
        "an extracted concept named by the index is not an orphan"
    assert_contains "$out" "split-verified" \
        "the same split verifies clean once the index line exists"
}

# A topic SUB-INDEX counts, not just the root MEMORY.md. This repo's own bundle
# routes most entries through `index-*.md` files, so a check that only read
# MEMORY.md would false-positive on the common correct layout here.
test_subindex_pointer_satisfies_the_invariant() {
    local root="$WORKDIR/subindex" out sv_prev
    sv_bundle_fixture "$root"
    command printf '# Memory index\n\n- [Runtime](index-runtime.md) — sub-index\n' \
        >"$root/.claude/memory/MEMORY.md"
    command printf '# Runtime\n\n- [second-lesson](second-lesson.md) — the second lesson\n' \
        >"$root/.claude/memory/index-runtime.md"

    # cd in THIS shell, not a subshell: run_verify sets VERIFY_OUT, which a
    # subshell would discard. Relative paths matter — the bundle root is
    # relative, so the tool must be run from the fixture root.
    sv_prev="$PWD"
    cd "$root" || return 1
    run_verify before.md .claude/memory/two-lessons.md .claude/memory/second-lesson.md
    cd "$sv_prev" || return 1
    out="$VERIFY_OUT"
    assert_parity

    assert_not_contains "$out" "split-memory-orphan" \
        "a pointer from a topic sub-index satisfies the invariant"
}

# SCOPE FENCE (#669 slice B stays out). The check is decomposition-side only:
# "the split you were just told to make must not orphan ITS OWN output". A
# pre-existing orphan the split never touched is NOT this tool's business —
# reporting it here would silently widen the contract and make every split of an
# imperfect bundle fail for reasons unrelated to the split.
test_preexisting_orphan_is_not_this_tools_business() {
    local root="$WORKDIR/preexisting" out sv_prev
    sv_bundle_fixture "$root"
    command printf '# Memory index\n\n- [two-lessons](two-lessons.md) — hook\n- [second-lesson](second-lesson.md) — the second lesson\n' \
        >"$root/.claude/memory/MEMORY.md"
    # An unrelated orphan that this split neither created nor was passed.
    command printf '# Unrelated\n\nnobody points at me\n' \
        >"$root/.claude/memory/stray-lesson.md"

    # cd in THIS shell, not a subshell: run_verify sets VERIFY_OUT, which a
    # subshell would discard. Relative paths matter — the bundle root is
    # relative, so the tool must be run from the fixture root.
    sv_prev="$PWD"
    cd "$root" || return 1
    run_verify before.md .claude/memory/two-lessons.md .claude/memory/second-lesson.md
    cd "$sv_prev" || return 1
    out="$VERIFY_OUT"
    assert_parity

    assert_not_contains "$out" "split-memory-orphan" \
        "a pre-existing orphan outside this split is not reported (#669 slice B)"
    assert_contains "$out" "split-verified" \
        "the split itself still verifies clean"
}

# A NON-BUNDLE split must be untouched by check 5. Without the bundle_kind guard
# the check would demand an index line for every markdown split in the repo.
test_non_bundle_split_is_unaffected() {
    local root="$WORKDIR/nonbundle" out sv_prev
    command mkdir -p "$root/docs"
    command printf '# First\n\nalpha\n\n# Second\n\nbeta\n' >"$root/before.md"
    command printf '# First\n\nalpha\n\nSee [second](second.md).\n' >"$root/docs/guide.md"
    command printf '# Second\n\nbeta\n' >"$root/docs/second.md"

    sv_prev="$PWD"
    cd "$root" || return 1
    run_verify before.md docs/guide.md docs/second.md
    cd "$sv_prev" || return 1
    out="$VERIFY_OUT"
    assert_parity

    assert_not_contains "$out" "split-memory-orphan" \
        "a split outside any memory bundle never asks for an index line"
}

# The '+N more' TRUNCATION arm (#729). Both impls cap the named orphans at 3 and
# append a `(+N more)` suffix. That is hand-rolled twice — a Python slice on one
# side, a bash counter on the other — so the two can disagree on the boundary
# (is the 4th name included?) or on the suffix text, and the TSV contract would
# break in a way no single-orphan fixture can see. `assert_parity` is doing real
# work here rather than being ceremony.
test_orphan_list_truncates_at_three_with_a_count() {
    local root="$WORKDIR/trunc" out sv_prev i
    command mkdir -p "$root/.claude/memory"
    command printf '# Lesson one\n\nalpha\n' >"$root/before.md"
    command printf '# Lesson one\n\nalpha\n' >"$root/.claude/memory/source.md"
    # An index naming NONE of the extracted concepts, so all four are orphans.
    command printf '# Memory index\n\n- [source](source.md) — hook\n' \
        >"$root/.claude/memory/MEMORY.md"
    i=1
    while [ "$i" -le 4 ]; do
        command printf '# Extracted %d\n\nbeta\n' "$i" \
            >"$root/.claude/memory/extracted-$i.md"
        i=$((i + 1))
    done

    sv_prev="$PWD"
    cd "$root" || return 1
    run_verify before.md .claude/memory/source.md \
        .claude/memory/extracted-1.md .claude/memory/extracted-2.md \
        .claude/memory/extracted-3.md .claude/memory/extracted-4.md
    cd "$sv_prev" || return 1
    out="$VERIFY_OUT"
    assert_parity

    assert_contains "$out" "split-memory-orphan" "four unindexed concepts are orphans"
    assert_contains "$out" "4 extracted concept(s)" "the COUNT reports all four, not just the listed three"
    assert_contains "$out" "(+1 more)" "the overflow suffix names how many were withheld"
    # The BOUNDARY: three names listed, the fourth withheld. Asserting the
    # absence of the 4th is what pins the cap — a `[:4]` slice would still
    # satisfy every other assertion here.
    assert_contains "$out" "extracted-3.md" "the third orphan is still named"
    assert_not_contains "$out" "extracted-4.md" "the fourth orphan is withheld behind the count"
}

run_test test_lost_unit_is_detected "Check 2: a dropped top-level unit is detected and named"
run_test test_sound_split_verifies "Check 2 counter: a sound split verifies clean"
run_test test_mixed_case_lost_unit_is_detected "mixed-case: a dropped unit in an .PY split is detected and named (#754)"
run_test test_mixed_case_sound_split_verifies "mixed-case counter: a sound .PY split verifies clean (#754)"
run_test test_swift_sound_split_verifies "swift: a sound Type+Concern split verifies clean (#728)"
run_test test_swift_lost_unit_is_detected "swift: a dropped Swift declaration is detected and named (#728)"
run_test test_swift_reserved_name_and_attribute_paths "swift: reserved-name filter and attribute path in split-verify's own loop (#728)"
run_test test_swift_attribute_arguments_name_the_unit "swift: an attribute with arguments does not hide its unit (#1587)"
run_test test_item_on_the_line_closing_an_attribute "swift/rust: a multi-line attribute does not hide the unit on its closing line (#1612)"
run_test test_ts_sound_split_verifies "ts: a sound types/ + barrel split verifies clean (#755)"
run_test test_ts_lost_unit_is_detected "ts: a dropped type alias is detected, named, and dangles (#755)"
run_test test_testfile_sound_split_verifies "Test file: a sound by-suite split of a .test.ts verifies (#851)"
run_test test_testfile_lost_suite_is_detected "Test file: a dropped describe() suite is named as lost (#851)"
run_test test_non_testfile_suites_count_as_units_not_loc "Non-test path: describe() suites are units, excluded from LOC only (#851/#1495)"
run_test test_suite_split_counts_test_units "Suite split: test_* units counted; temp snapshot classified by real path (#1495)"
run_test test_suite_split_lost_test_is_detected "Suite split: a dropped test_* case is named as lost (#1495)"
run_test test_backslash_path_is_classified_verbatim "Backslash in a path is not expanded before test-file classification (#1651)"
run_test test_suite_split_lost_test_at_nontest_paths "Suite split at non-test paths: a dropped test_* is still lost (#1495)"
run_test test_suite_split_loss_surfaces_as_loc_drift "Suite split: lost test code surfaces as LOC drift at tolerance 0 (#1495)"
run_test test_malformed_tolerance_still_reports_drift "A malformed SPLIT_LOC_TOLERANCE never passes a lossy split (#1661)"
run_test test_duplicate_test_unit_names_count_once "Duplicate unit names count once in both runtimes (#1495)"
run_test test_test_unit_count_for_py_and_go "py/go: the test-unit count agrees across runtimes; none is reported for zero (#1500)"
run_test test_moved_inline_tests_do_not_mask_a_loc_loss "Tests moved to a test path do not mask a production LOC loss (#1498)"
run_test test_rust_mod_tests_extraction_verifies "rust: a mod tests; extraction to tests.rs verifies (#1495)"
run_test test_rust_inline_tests_moved_to_integration "rust: inline mod tests moved to tests/ verifies; a dropped member is lost (#1497)"
run_test test_shared_production_and_test_name "rust: a name held by a production and a test module is vouched for per kind (#1586)"
run_test test_py_nested_method_keeps_its_self_receiver "py: a nested class method keeps its self receiver; a first-level one drops it (#1537)"
run_test test_py_statement_dedent_closes_a_member "py: a statement that dedents out of a member closes it; string text and continuations do not (#1560)"
run_test test_py_string_text_is_not_a_unit "py: def text inside a string is neither a surviving nor a demanded unit (#1569)"
run_test test_nested_container_members_keep_their_parent "nested test-container members keep their parent: py, swift, deep, early, collision, chain, form feed (#1510, #1536)"
run_test test_early_nested_container_keeps_its_parent "rust/swift: a member nested before any first-level one keeps its parent (#1563)"
run_test test_py_swift_test_class_moved_to_top_level "py/swift: a test class whose tests moved to top level verifies; a dropped one is lost (#1509)"
run_test test_column_zero_container_body_is_demanded "column-zero statements in a test container span are body; a test attribute is not (#1546)"
run_test test_suite_split_snapshot_at_test_path "Suite split: a test-path snapshot is classified by its own path (#1495)"
run_test test_rust_split_is_verified_by_unit_name "Check 2 (rust): impl moves as one unit, named by type (#727)"
run_test test_go_method_split_is_verified_by_receiver_name "Check 2 (go): a lost receiver method is named Receiver_Method (#727)"
run_test test_rust_midfile_test_region_in_production_loc "Check 1 (rust): a mid-file test module excludes only itself (#727)"
run_test test_loc_drift_is_detected "Check 1: a large content drop is detected as LOC drift"
run_test test_boilerplate_does_not_trip_loc_check "Check 1 counter: re-export boilerplate is tolerated"
run_test test_dangling_reference_is_detected "Check 3: a dangling call site is detected and named"
run_test test_unreachable_moved_heading_is_detected "Check 4: prose moved with no link left behind is detected"
run_test test_dropped_heading_is_unreachable_despite_a_link "Check 4: a heading in NO result file is unreachable despite an unrelated link"
run_test test_second_destination_needs_its_own_link "Check 4: a link to one destination does not vouch for another (multi-file)"
run_test test_all_destinations_linked_verifies "Check 4 counter: every destination linked verifies (multi-file)"
run_test test_linked_moved_heading_passes "Check 4 counter: a one-line pointer makes the move sound"
run_test test_extracted_concept_without_index_line_is_orphaned "Check 5: an extracted concept with no index line is an orphan (#729)"
run_test test_extracted_concept_with_index_line_verifies "Check 5 counter: the index line alone clears it (#729)"
run_test test_subindex_pointer_satisfies_the_invariant "Check 5: a topic sub-index pointer satisfies the invariant (#729)"
run_test test_preexisting_orphan_is_not_this_tools_business "Check 5 scope: a pre-existing orphan is #669 slice B, not this tool (#729)"
run_test test_non_bundle_split_is_unaffected "Check 5 guard: a non-bundle split never asks for an index line (#729)"
run_test test_orphan_list_truncates_at_three_with_a_count "Check 5: the orphan list truncates at 3 with a (+N more) count (#729)"
run_test test_tsv_contract_is_five_columns "Output honors the 5-column TSV contract"
run_test test_usage_contract "Usage / missing-file contract"
run_test test_missing_fragment_fails_loud "A missing sourced fragment fails loud (#1570, #1623, #1661)"

generate_report
