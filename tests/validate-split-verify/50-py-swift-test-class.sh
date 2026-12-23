# shellcheck shell=bash
# A py `class Test...` or Swift XCTestCase class whose tests moved to top
# level (#1509).
#
# Split-verify suite fragment (#1499), sourced by tests/validate-split-verify.sh.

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
