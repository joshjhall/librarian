# shellcheck shell=bash
# Column-zero lines inside a test container are body, so dropping one is a
# loss (#1546).
#
# Split-verify suite fragment (#1499), sourced by tests/validate-split-verify.sh.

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
