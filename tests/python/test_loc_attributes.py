"""Unit tests for loc_attributes.py, both synced copies (#1611)."""

from __future__ import annotations

from types import ModuleType

import pytest
from conftest import load_tool, synced_copies


@pytest.fixture(params=synced_copies("loc_attributes.py"))
def la(request) -> ModuleType:
    return load_tool(request.param)


@pytest.mark.parametrize(
    ("text", "want"),
    [
        ("(a) tail", 3),
        ("(a(b)c) tail", 7),
        ('(")") tail', 5),
        (r'("\")") tail', 7),
        ('(#"a 5" b)"#) tail', 13),
        ("(/* ) */) tail", 9),
        ("(a", 0),
        ('("open) tail', 0),
        ('(#"open") tail', 0),
        ("(/* open) tail", 0),
        ("", 0),
    ],
)
def test_args_end(la: ModuleType, text: str, want: int) -> None:
    assert la.args_end(text) == want


@pytest.mark.parametrize(
    ("line", "lang", "want"),
    [
        ('@Test(.disabled("flaky")) func t()', "swift", "@Test  func t()"),
        ("@A(1) @Test(.tags(.x(2))) func t()", "swift", "@A  @Test  func t()"),
        ("public @Test(1) func t()", "swift", "public @Test  func t()"),
        # A declaration's own parameter list is not an attribute's arguments.
        ("func t(_ x: @escaping (Int) -> Void)", "swift", None),
        ("@Test(.disabled(", "swift", None),
        ("func t()", "swift", None),
        ("@Test(1) func t()", "rs", None),
    ],
)
def test_bare_attributes(la: ModuleType, line: str, lang: str, want: str) -> None:
    assert la.bare_attributes(line, lang) == (line if want is None else want)


@pytest.mark.parametrize(
    ("line", "lang", "is_header", "pending", "want"),
    [
        # Setting the flag.
        ("#[test]", "rs", False, False, True),
        ("#[cfg(test)]", "rs", False, False, True),
        ('#[doc = "]"] #[cfg(test)]', "rs", False, False, True),
        ("#[allow(dead_code)] #[cfg(test)] mod t {", "rs", True, False, True),
        ('@Test(.disabled("x"))', "swift", False, False, True),
        ("@Test func t() {", "swift", True, False, True),
        ("#[derive(Debug)]", "rs", False, False, False),
        # Only a column-zero attribute may set it (#727).
        ("    #[test]", "rs", False, False, False),
        ("\t@Test", "swift", False, False, False),
        # Lines that may sit between an attribute and its item keep it.
        ("", "rs", False, True, True),
        ("    indented", "rs", False, True, True),
        ("// comment", "rs", False, True, True),
        ("/* note */", "rs", False, True, True),
        ("#[allow(dead_code)]", "rs", False, True, True),
        (")]", "rs", False, True, True),
        ("fn a() {", "rs", True, True, True),
        # A column-zero item spends it (#1511), on the next line or the same one.
        ("use std::fmt;", "rs", False, True, False),
        ("#[cfg(test)] use std::fmt;", "rs", False, False, False),
        ("#[cfg(test)] use std::fmt;", "rs", False, True, False),
        ('#[doc = "]"] use a;', "rs", False, True, False),
        ("@Test(1) import Foo", "swift", False, True, False),
        # A language with no test attribute never changes it.
        ("#[test]", "py", False, False, False),
        ("x = 1", "py", False, True, True),
    ],
)
def test_attr_pending(
    la: ModuleType, line: str, lang: str, is_header: bool, pending: bool, want: bool
) -> None:
    assert la.attr_pending(line, lang, is_header, pending) is want


@pytest.mark.parametrize(
    ("src", "limit", "want"),
    [
        ("proptest! {\n    a\n}\nfn b() {}", 4, 3),
        ("static X: &[u8] = &[\n    1,\n];", 3, 3),
        ("thing!(\n    a\n);", 3, 3),
        ("proptest! { // why {\n}", 2, 2),
        ("thing!( /* why */\n);", 2, 2),
        # Opens no block: the bracket is absent, or is not code.
        ("use std::fmt;\n}", 2, 0),
        ("use a; // {\n}", 2, 0),
        ("use a; /* {\n}", 2, 0),
        ("use a; /* { */\n}", 2, 0),
        ('const A: &str = "{\n}', 2, 0),
        ('const A: &str = r#"" {\n}', 2, 0),
        ("const A: char = '{'\n}", 2, 0),
        # An escaped quote is one char literal, so it opens no string.
        (r"m!('\"', {" + "\n}", 2, 2),
        # An indented closer does not count, nor does one past LIMIT.
        ("proptest! {\n    }", 2, 0),
        ("proptest! {\n    a\n}", 2, 0),
    ],
)
def test_marked_block_end(la: ModuleType, src: str, limit: int, want: int) -> None:
    assert la.marked_block_end(src.split("\n"), 1, limit) == want


def test_marked_block_end_reads_from_item(la: ModuleType) -> None:
    # Line 1 opens no block and line 2 is an earlier closer, so reading either
    # one instead of the marked item gives a different answer.
    lines = ["use a;", "}", "proptest! {", "}"]
    assert la.marked_block_end(lines, 3, 4) == 4
