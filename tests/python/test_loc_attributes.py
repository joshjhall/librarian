"""Unit tests for loc_attributes.py, both synced copies (#1611)."""

from __future__ import annotations

import re
import time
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
        # A # that opens no string is skipped, next to one that does (#1635).
        ("(##) tail", 4),
        ('(#"a"##"b)"#) tail', 13),
        ('(###"a"#)"###) tail', 14),
        ("(a", 0),
        ('("open) tail', 0),
        ('(#"open") tail', 0),
        ("(/* open) tail", 0),
        ("", 0),
    ],
)
def test_args_end(la: ModuleType, text: str, want: int) -> None:
    assert la.args_end(text, la.ATTR_TOKEN_LIMIT)[0] == want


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
    ("cfg", "want"),
    [
        ("cfg(test)", True),
        ("cfg(all(test))", True),
        ("cfg(all(test, unix))", True),
        ("cfg(all(unix, test))", True),
        ("cfg(all(unix, test,))", True),
        ("cfg(all(test,unix))", True),
        ("cfg(all(any(all(not(a), b), c), test))", True),
        (r'cfg(all(feature = "a\"),(", test))', True),
        ("cfg(all(test, test))", True),
        ('cfg(all(target_os = "linux", test))', True),
        ("cfg(all(t, te, tes, test))", True),
        ("cfg(all(test_utils, test))", True),
        ("cfg( all( unix, test ) )", True),
        ("cfg(any(test, unix))", False),
        ("cfg(not(test))", False),
        ("cfg(all(unix, any(test, x)))", False),
        ("cfg(all(unix, all(test, x)))", False),
        ("cfg(any(all(test, unix), x))", False),
        ('cfg(all(unix, feature = "test"))', False),
        ("cfg(all(unix, test_utils))", False),
        ("cfg(all(unix, a_test))", False),
        ("cfg(all(unix, test)", False),
        # Known limit: a fourth nested level is not read.
        ("cfg(all(any(all(any(not(a), b), c), d), test))", False),
    ],
)
def test_cfg_test_src(la: ModuleType, cfg: str, want: bool) -> None:
    assert (re.fullmatch(la.CFG_TEST_SRC, cfg) is not None) is want


def test_loop_make_it_tested_copy_is_equal(la: ModuleType) -> None:
    """dev-core cannot import from the workflow plugin, so it holds a copy (#1676)."""
    tested = load_tool("plugins/dev-core/skills/loop-make-it-tested/patterns.py")
    assert tested.CFG_TEST_SRC == la.CFG_TEST_SRC


@pytest.mark.parametrize(
    "cfg",
    [
        "cfg(all(" + "a, " * 50000 + "unix))",
        "cfg(all(" + "test, " * 50000,
        "cfg(all(" + "any(a, not(b)), " * 20000 + "unix))",
        "cfg(all(" + "(" * 50000,
        "cfg(all(" + '"a", ' * 50000,
        "cfg(all(" + " " * 50000 + "unix))",
    ],
    ids=["arguments", "tests", "nested", "open", "strings", "blanks"],
)
def test_cfg_test_src_is_linear(la: ModuleType, cfg: str) -> None:
    start = time.monotonic()
    assert re.match(la.CFG_TEST_SRC, cfg) is None
    assert time.monotonic() - start < 5


@pytest.mark.parametrize(
    ("line", "lang", "is_header", "pending", "want"),
    [
        # Setting the flag.
        ("#[test]", "rs", False, False, True),
        ("#[cfg(test)]", "rs", False, False, True),
        ('#[doc = "]"] #[cfg(test)]', "rs", False, False, True),
        ("#[cfg(all(test, unix))]", "rs", False, False, True),
        ("#[cfg(any(test, unix))]", "rs", False, False, False),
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


SWIFT_HEADER = re.compile(r"^(?:@[A-Za-z]+[ ]+)*func ")


@pytest.mark.parametrize(
    ("lang", "src", "want"),
    [
        # WANT is the closing line, the last of SRC, as the segmenter reads it.
        ("swift", '@Test(\n    "n"\n) func t() {', "@Test() func t() {"),
        ("swift", "@Test(1,\n      2) func t() {", "@Test(1,2) func t() {"),
        ("swift", "@A(\n1\n) @B(\n2\n) func t()", "@A(1) @B(2) func t()"),
        ("swift", "public @A(\n1\n) class T", "public @A(1) class T"),
        ("swift", "@A(f(\n[1]\n)) func t()", "@A(f(1)) func t()"),
        # The item's own open parenthesis is not an attribute's.
        ("swift", "@Test(\n1\n) func t(", "@Test(1) func t("),
        # The indent is the opening line's, which ranks a nested member.
        ("swift", "    @A(1,\n        2) func t()", "    @A(1,2) func t()"),
        # A closer that is not code does not close.
        ("swift", '@A(\n")", // )\n/* )\n) */ 1) func t()', "@A(,1) func t()"),
        ("swift", '@A("""\n) "x"\n""") func t()', "@A() func t()"),
        ("swift", '@A(#"a " )"#,\n1) func t()', "@A(,1) func t()"),
        ("rs", '#[a = "x\n \\" ]"\n] fn t() {', "#[a=] fn t() {"),
        ("rs", '#[a = r#"x\n " ]"#\n] fn t() {', "#[a=] fn t() {"),
        # A raw string has no escapes: a backslash does not keep it open.
        ("rs", '#[a(r"\\", br"\\",\n1\n)] fn t()', "#[a(,b,1)] fn t()"),
        ("rs", '#[a(r"x\n) \\", 1)] fn t()', "#[a(,1)] fn t()"),
        ("rs", "#[cfg(\n    test\n)] mod t {", "#[cfg(test)] mod t {"),
        ("rs", "#[a(\n[1]\n)] #[b] fn t()", "#[a(1)] #[b] fn t()"),
        # CRLF (#1637): no carriage return from inside the attribute is kept.
        ("rs", "#[cfg(\r\ntest\r\n)] mod t {\r", "#[cfg(test)] mod t {\r"),
        # A character literal quotes a bracket or a quote; a lifetime does not.
        ("rs", "#[a('(', b'\\\"',\n1\n)] fn t()", "#[a(,b,1)] fn t()"),
        ("rs", "#[a(X<'a>, ']',\n1\n)] fn t()", "#[a(X<'a>,,1)] fn t()"),
        ("rs", "    #[a('(')]\n    #[b(\n1\n    )] fn t()", "    #[b(1)] fn t()"),
        ("rs", "    #[a('\"')]\n    #[b(\n1\n    )] fn t()", "    #[b(1)] fn t()"),
        # A block comment around the attributes is dropped, but not the indent.
        ("swift", "@A(\n1\n) /* a */ /* b */ func t()", "@A(1) func t()"),
        ("rs", "#[a] /* ( */ #[b(\n1\n)] /**/ fn t()", "#[a] #[b(1)] fn t()"),
        ("swift", "    /* a */ @A(\n1\n    ) func t()", None),
        # An attribute no deeper than an open one replaces it: that one was
        # commented out. A deeper one, or one in a string, is inner text.
        ("rs", "/*\n#[a(\n*/\n#[b(\n1\n)] fn t()", "#[b(1)] fn t()"),
        ("rs", "  /*\n  #[a(\n  */\n  #[b(\n1\n  )] fn t()", "  #[b(1)] fn t()"),
        ("swift", "/*\n@A(\n*/\n@B(\n1\n) func t()", "@B(1) func t()"),
        ("rs", "#[a(\n  #[b]\n)] fn t()", "#[a(#b)] fn t()"),
        ("rs", '#[a = "\n#[b(\n"] fn t()', "#[a=] fn t()"),
        # No item on the closing line: it stays as it is.
        ("swift", "@Test(\n1\n)", None),
        ("swift", "@Test(\n1\n) // why", None),
        ("swift", "@Test(\n1\n) /* why */", None),
        ("swift", "@Test(\n1\n) /* a */ /* why", None),
        ("rs", "#[a(\n1\n)] #[b]\t\r", None),
        # Never closed, or no attribute opened it.
        ("swift", "@Test(\n1\nfoo", None),
        ("swift", "let x: @escaping (\n1\n) func t()", None),
        ("rs", "foo(\n1\n)] fn t()", None),
        # Closed on its own line: bare_attributes() reads that.
        ("swift", "@Test(1) func t()", None),
        ("py", "@a(\n1\n) def t()", None),
    ],
)
def test_fold_attributes(la: ModuleType, lang: str, src: str, want: str | None) -> None:
    lines = src.split("\n")
    folded, opened = la.read_attributes(lines, lang, None)
    assert folded == la.fold_attributes(lines, lang, None)
    assert folded[-1] == (lines[-1] if want is None else want)
    assert (want is None) == (not opened)
    if want is None:
        return
    # Only the lines between the opening and the closing one change, and only at
    # column zero.
    start = opened[len(lines) - 1]
    for i, line in enumerate(lines[:-1]):
        inside = i > start and line[:1] not in (" ", "\t")
        assert folded[i] == (" " + line if inside else line)


@pytest.mark.parametrize(
    ("lang", "src", "want"),
    [
        # Closed with no item: argument text at column zero is indented (#1629).
        ("swift", "@Test\n@A(\n1\n)\nfunc t()", "@Test\n@A(\n 1\n)\nfunc t()"),
        ("rs", "#[test]\n#[a(\n1\n)]\nfn t()", "#[test]\n#[a(\n 1\n)]\nfn t()"),
        ("rs", "#[a(\n1\n)\n]\nfn t()", "#[a(\n 1\n )\n]\nfn t()"),
        # So is a closing line that starts with it.
        ("rs", "#[a(\n1,\n2)]\nfn t()", "#[a(\n 1,\n 2)]\nfn t()"),
        ("rs", '#[a = "\n#[test]"]\nfn t()', '#[a = "\n #[test]"]\nfn t()'),
        ("rs", "#[a(\n1\n)] // why\nfn t()", "#[a(\n 1\n)] // why\nfn t()"),
        # Never closed: nothing changes.
        ("rs", "#[a(\n1\nfn t()", "#[a(\n1\nfn t()"),
    ],
)
def test_read_attributes_closed_without_an_item(
    la: ModuleType, lang: str, src: str, want: str
) -> None:
    folded, opened = la.read_attributes(src.split("\n"), lang, None)
    assert "\n".join(folded) == want
    assert opened == {}


@pytest.mark.parametrize(
    ("lang", "src", "want"),
    [
        ("swift", "@Test\n@A(\n1\n) func t()", {3: 1}),
        ("swift", "@A(\n1\n) @B(\n2\n) func t()", {4: 0}),
        # The attribute starts after a modifier, or below one that quotes a bracket.
        ("swift", '@A("(")\nx\npublic @B(\n1\n) func t()', {4: 2}),
        ("rs", "/*\n#[a(\n*/\n#[b(\n1\n)] fn t()", {5: 3}),
        ("rs", "#[a(\n1\n)] fn t() {}\n#[b(\n1\n)] fn u()", {2: 0, 5: 3}),
        ("rs", "#[a(\n1\n)]\nfn t()", {}),
        ("py", "@a(\n1\n) def t()", {}),
    ],
)
def test_read_attributes_opening_line(
    la: ModuleType, lang: str, src: str, want: dict[int, int]
) -> None:
    assert la.read_attributes(src.split("\n"), lang, None)[1] == want


def test_fold_attributes_reads_a_long_hash_run_in_linear_time(la: ModuleType) -> None:
    # Takes milliseconds. Trying the run from each of its positions took over 10 s.
    lines = ["#[a(" + "#" * 200_000]
    start = time.perf_counter()
    assert la.fold_attributes(lines, "rs", None) == lines
    assert time.perf_counter() - start < 3


def test_fold_attributes_restarts_at_a_header(la: ModuleType) -> None:
    # The first attribute never closes. Without the restart the second one's
    # parentheses would be counted inside it. It follows a modifier, so only the
    # header restarts the fold: a line STARTING with an attribute would too.
    lines = ["@A(", "func a() {", "}", "final @B(", "1", ") func b() {"]
    folded = la.fold_attributes(lines, "swift", SWIFT_HEADER)
    assert folded[-1] == "final @B(1) func b() {"
    assert la.fold_attributes(lines, "swift", None)[-1] == ") func b() {"


def test_fold_attributes_restart_drops_an_open_string(la: ModuleType) -> None:
    # The string never closes either (#1637). Left open, it would hide line 4.
    lines = ['@A("""', "func c() {", "}", "@Test(", "1", ") func t() {"]
    folded = la.fold_attributes(lines, "swift", SWIFT_HEADER)
    assert folded[-1] == "@Test(1) func t() {"


def test_args_end_reads_a_long_hash_run_in_linear_time(la: ModuleType) -> None:
    # Takes milliseconds. Trying the run from each of its positions took seconds
    # at this length (#1635).
    text = "(" + "#" * 200_000 + ")"
    start = time.perf_counter()
    assert la.args_end(text, 3) == (len(text), 0)
    assert time.perf_counter() - start < 3


def test_token_limit(la: ModuleType) -> None:
    # Two for the first line, two closing brackets, and the look past them.
    pairs = la.ATTR_TOKEN_LIMIT // 2 - 3
    lines = ["#[a(", "()" * pairs + ")] fn t()"]
    assert la.read_attributes(lines, "rs", None)[1] == {1: 0}
    lines[1] = "()" + lines[1]
    assert la.read_attributes(lines, "rs", None) == (lines, {})
    # The limit is on the attribute, not on each line of it.
    lines[1:] = ["()" * (pairs // 2)] * 2 + ["()", ")] fn t()"]
    assert la.read_attributes(lines, "rs", None) == (lines, {})
    # Over the limit it is dropped, so a later closing line closes nothing.
    lines = ["#[a(", "()" * la.ATTR_TOKEN_LIMIT, ")] fn t()"]
    assert la.read_attributes(lines, "rs", None) == (lines, {})
    # The next attribute has the whole limit again. It is indented, so it starts
    # one only where none is open.
    lines += ["  #[b(", "()" * pairs + ")] fn u()"]
    assert la.read_attributes(lines, "rs", None)[1] == {4: 3}

    assert la.args_end("(()) tail", 4) == (4, 0)
    assert la.args_end("(()) tail", 3) == (0, 0)
    line = "@A " * la.ATTR_TOKEN_LIMIT + "@B(1)"
    assert la.bare_attributes(line, "swift") == line
    # All the attributes on a line share one limit.
    args = "(" + "()" * (la.ATTR_TOKEN_LIMIT // 4) + ")"
    line = f"@A{args} @B{args} func t()"
    assert la.bare_attributes(line, "swift") == f"@A  @B{args} func t()"
