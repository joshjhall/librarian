"""Unit tests for ship-issue/split_members.py (#1570)."""

from __future__ import annotations

import pytest
from conftest import load_tool

sm = load_tool("plugins/workflow/skills/ship-issue/split_members.py")
# Its siblings, importable because load_tool puts the tool's directory first.
from py_line_kinds import line_kinds, without_text  # noqa: E402
from sizing import find_units  # noqa: E402


def scan(src: str, lang: str) -> tuple[list[str], list, list[str]]:
    """(lines, units, kinds), with units found in string-blanked lines."""
    lines = src.split("\n")
    kinds = line_kinds(lines, lang)
    return lines, find_units(without_text(lines, kinds), lang), kinds


def spans(src: str, lang: str) -> list[tuple[str, int, int]]:
    lines, units, _kinds = scan(src, lang)
    return [(u.name, s, e) for u, s, e in sm.test_containers(lines, lang, units)]


def demanded(src: str, lang: str) -> dict[str, list[str]]:
    lines, units, _kinds = scan(src, lang)
    return sm.test_container_members(lines, lang, units)


def supplied(src: str, lang: str) -> list[str]:
    lines, units, kinds = scan(src, lang)
    return sm.nested_unit_keys(without_text(lines, kinds), lang, units, kinds)


@pytest.mark.parametrize(
    ("lang", "src", "want"),
    [
        ("rs", "#[cfg(test)]\nmod tests {\n    fn a() {}\n}", [("tests", 2, 4)]),
        ("rs", "#[cfg(test)] mod tests {\n    fn a() {}\n}", [("tests", 1, 3)]),
        (
            "rs",
            '#[doc = "a ] b"] #[cfg(test)] mod tests {\n    fn a() {}\n}',
            [("tests", 1, 3)],
        ),
        ("rs", "mod prod {\n    fn a() {}\n}", []),
        ("rs", "#[test]\nfn a() {\n}", []),
        ("py", "class TestA:\n    x = 1\ndef f(): pass", [("TestA", 1, 2)]),
        ("py", "class Prod:\n    x = 1", []),
        ("py", "def test_a():\n    pass", []),
        ("swift", "class A: XCTestCase {\n    func testX() {}\n}", [("A", 1, 3)]),
        ("swift", "class A: Base {\n    func testX() {}\n}", []),
        ("go", "func TestA(t *testing.T) {\n}", []),
    ],
)
def test_container_selection(lang: str, src: str, want: list) -> None:
    assert spans(src, lang) == want


@pytest.mark.parametrize(
    ("src", "want"),
    [
        # The guard ends the class.
        ("class TestA:\n    x = 1\nif __name__ == 'm':\n    y()", (1, 2)),
        # Any other column-zero statement does not.
        ("class TestA:\n    x = 1\ny = 2\n    z()", (1, 4)),
        # An odd triple quote before the guard might hold it in a string.
        ('class TestA:\n    s = """\nif __name__ == \'m\':\n"""', (1, 4)),
        ("class TestA:\n    s = '''\nif __name__ == 'm':\n'''", (1, 4)),
        # A balanced one does not.
        ('class TestA:\n    """Doc."""\nif __name__ == \'m\':\n    y()', (1, 2)),
        # A wrapped header's bases are not body; unclosed, nothing is read.
        ("class TestA(\n    Base,\n):\n    x = 1", (3, 4)),
        ("class TestA(\n    Base,\n    x = 1", (3, 3)),
    ],
)
def test_py_container_span(src: str, want: tuple[int, int]) -> None:
    assert spans(src, "py") == [("TestA", *want)]


@pytest.mark.parametrize(
    ("indent", "want"),
    [
        ("    ", []),
        ("     ", ["    "]),
        ("        ", ["    "]),
        ("", []),
        # Shorter than the member indent, but not a prefix of it.
        ("\t", ["    ", "        "]),
    ],
)
def test_close_levels(indent: str, want: list[str]) -> None:
    stack = [("    ", "A"), ("        ", "b")]
    sm.close_levels(stack, indent)
    assert [i for i, _name in stack] == want


def test_member_headers_reports_index_indent_and_chain() -> None:
    src = (
        "class TestA:\n    class In:\n        def b(self): pass\n    def c(self): pass"
    )
    lines, _units, kinds = scan(src, "py")
    assert sm.member_headers(lines, "py", 1, 4, kinds) == [
        (1, "    ", ["In"]),
        (2, "        ", ["In", "b"]),
        (3, "    ", ["c"]),
    ]


@pytest.mark.parametrize(
    ("lang", "src", "want"),
    [
        ("py", "class TestA:\n    x = 1", []),
        # Repeats stay countable, and a nested member keeps its parent.
        (
            "rs",
            "#[cfg(test)]\nmod tests {\n    struct F;\n    impl F {\n"
            "        fn new() {}\n    }\n}",
            ["F", "F", "F::new"],
        ),
        (
            "py",
            "class TestA:\n    class O:\n        class I:\n"
            "            def m(self): pass",
            ["O", "O::I", "O::I::m"],
        ),
        # A statement that dedents out of a member closes it (#1560) ...
        (
            "py",
            "class TestA:\n    def a(self):\n        pass\n    if X:\n"
            "        def b(self): pass",
            ["a", "b"],
        ),
        # ... string text does neither that nor define a member.
        (
            "py",
            'class TestA:\n    class O:\n        s = """\n    def no(): pass\n"""\n'
            "        def m(self): pass",
            ["O", "O::m"],
        ),
        # A member nested before the first shallower one keeps its parent (#1537).
        (
            "rs",
            "#[cfg(test)]\nmod tests {\n    wrap! {\n        mod helpers {\n"
            "            fn x() {}\n        }\n    }\n    fn t_one() {}\n}",
            ["helpers", "helpers::x", "t_one"],
        ),
        (
            "swift",
            "class A: XCTestCase {\n    #if DEBUG\n        struct F {\n"
            "            func make() {}\n        }\n    #endif\n"
            "    func testA() {}\n}",
            ["F", "F::make", "testA"],
        ),
        # A form feed is not an indent (#1536).
        ("py", "class TestA:\n\f    def a(self): pass\n    def b(self): pass", ["b"]),
        (
            "py",
            "class TestA:\n    def a(self): pass\n\tdef b(self): pass",
            [sm.MIXED_INDENT_MEMBER, "a", "b"],
        ),
        # A modifier keyword is never a member name (#728).
        (
            "swift",
            "class A: XCTestCase {\n    open class override Foo\n"
            "    func testX() {}\n}",
            ["testX"],
        ),
    ],
)
def test_container_members(lang: str, src: str, want: list[str]) -> None:
    (members,) = demanded(src, lang).values()
    assert members == want


@pytest.mark.parametrize(
    ("lang", "src", "want"),
    [
        ("rs", "impl F {\n    fn new() {}\n}", ["F::new"]),
        ("rs", "impl F {}\nfn new() {}", []),
        # Header continuations and comments do not close the block ...
        ("rs", "impl F\nwhere\n    T: X,\n{\n    fn new() {}\n}", ["F::new"]),
        ("py", "class O(\n    B,\n):\n# note\n\n    def m(self): pass", ["O::m"]),
        # ... but any other column-zero line does: a hoisted member has left it.
        ("py", "class O:\n    x = 1\nif X:\n    def m(self): pass", []),
        (
            "py",
            "class O:\n    class I:\n        def m(self): pass\n    def n(self): pass",
            ["O::I", "O::I::m", "O::n"],
        ),
        ("py", 'class O:\n    s = """\n    def m(): pass\n    """', []),
        # Mixed header indents supply nothing.
        ("py", "class O:\n    def a(self): pass\n\tdef b(self): pass", []),
        ("md", "# A\n\n## B", []),
        ("", "anything", []),
    ],
)
def test_nested_unit_keys(lang: str, src: str, want: list[str]) -> None:
    assert supplied(src, lang) == want


def test_moved_parent_supplies_what_the_container_demands() -> None:
    before = (
        "class TestA:\n    class O:\n        class I:\n            def m(self): pass"
    )
    after = "class O:\n    class I:\n        def m(self): pass"
    (members,) = demanded(before, "py").values()
    assert members == ["O", *supplied(after, "py")]


P, T = {"h"}, {"h"}
NONE: set[str] = set()


@pytest.mark.parametrize(
    ("orig", "result", "preserved", "want"),
    [
        # Held by one kind: any survivor of the name, or PRESERVED, settles it.
        ((P, NONE), (P, NONE), NONE, {}),
        ((P, NONE), (NONE, T), NONE, {}),
        ((P, NONE), (NONE, NONE), NONE, {"h": "h"}),
        ((NONE, T), (P, NONE), NONE, {}),
        ((NONE, T), (NONE, NONE), {"h"}, {}),
        ((NONE, T), (NONE, NONE), NONE, {"h": "h"}),
        # Held by both (#1586): one survivor settles only its own side.
        ((P, T), (P, T), NONE, {}),
        ((P, T), (P, NONE), {"h"}, {}),
        ((P, T), (NONE, NONE), {"h"}, {"h": "h (production)"}),
        ((P, T), (NONE, T), NONE, {"h": "h (production)"}),
        ((P, T), (P, NONE), NONE, {"h": "h (test)"}),
        ((P, T), (NONE, NONE), NONE, {"h": "h"}),
    ],
)
def test_lost_units(orig: tuple, result: tuple, preserved: set, want: dict) -> None:
    assert sm.lost_units(orig, result, preserved) == want


def test_lost_units_judges_each_name_on_its_own() -> None:
    orig = ({"a", "h", "u", "k"}, {"h", "u", "t"})
    result = ({"u", "k"}, {"h"})
    want = {"a": "a", "h": "h (production)", "u": "u (test)", "t": "t"}
    assert sm.lost_units(orig, result, set()) == want
