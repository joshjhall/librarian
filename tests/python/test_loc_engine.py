"""Unit tests for loc_engine.py, both synced copies (#1410).

The two copies are expected to behave identically, so every case holds for both.
The entry scanners' CLI output, and its parity with the bash fallbacks, stay in
validate-decomposition-detectors.sh, validate-sizing-scanner.sh and
validate-python-ports.sh.
"""

from __future__ import annotations

import time
from pathlib import Path
from types import ModuleType

import pytest
from conftest import REPO_ROOT, load_tool_with_own_siblings, synced_copies

COPIES = {p: load_tool_with_own_siblings(p) for p in synced_copies("loc_engine.py")}


@pytest.fixture(params=COPIES)
def le(request) -> ModuleType:
    return COPIES[request.param]


def units(le: ModuleType, src: str, lang: str) -> list[tuple[str, int, int, bool]]:
    found = le.find_units(src.split("\n"), lang)
    return [(u.name, u.start, u.end, u.is_test) for u in found]


def excluded_lines(le: ModuleType, src: str, lang: str) -> list[int]:
    lines = src.split("\n")
    return sorted(le.find_test_lines(lines, lang, le.find_units(lines, lang)))


@pytest.mark.parametrize("relpath", COPIES)
def test_each_copy_uses_its_own_sibling(relpath: str) -> None:
    sibling = Path(COPIES[relpath].fold_attributes.__code__.co_filename)
    assert sibling == (REPO_ROOT / relpath).parent / "loc_attributes.py"


# --- tables ------------------------------------------------------------------


def test_every_language_has_a_shape_and_an_indent(le: ModuleType) -> None:
    langs = set(le.EXT_LANG.values())
    assert set(le.SPLIT_SHAPE) == langs
    assert set(le.NEST_UNIT) == langs
    # Markdown is segmented by heading, not by UNIT_RE, and has no comments.
    assert set(le.UNIT_RE) == set(le.COMMENT_RE) == langs - {"md"}


def test_split_shape(le: ModuleType) -> None:
    shapes = [le.split_shape(lang) for lang in le.SPLIT_SHAPE]
    assert len(set(shapes)) == len(shapes)
    assert le.split_shape("go") == le.SPLIT_SHAPE["go"]
    assert le.split_shape("") == le.split_shape("rb") == le.SPLIT_SHAPE_FALLBACK
    assert le.SPLIT_SHAPE_FALLBACK not in shapes


# --- helpers -----------------------------------------------------------------


@pytest.mark.parametrize(
    ("value", "want"),
    [
        (None, 9),
        ("", 9),
        ("abc", 9),
        ("1.5", 9),
        ("12", 12),
        ("0", 0),
        ("-3", -3),
        (" 8 ", 8),
    ],
)
def test_int_env(le: ModuleType, monkeypatch, value: str | None, want: int) -> None:
    monkeypatch.delenv("LOC_ENGINE_TEST", raising=False)
    if value is not None:
        monkeypatch.setenv("LOC_ENGINE_TEST", value)
    assert le._int_env("LOC_ENGINE_TEST", 9) == want


def test_emit(le: ModuleType, capsys) -> None:
    le.emit("a b.py", 7, "file-length", "812 lines", "HIGH")
    assert capsys.readouterr().out == "a b.py\t7\tfile-length\t812 lines\tHIGH\n"


@pytest.mark.parametrize(
    ("path", "want"),
    [
        ("a/b.py", "py"),
        ("a.js", "js"),
        ("a.jsx", "js"),
        ("a.mjs", "js"),
        ("a.cjs", "js"),
        ("a.ts", "ts"),
        ("a.tsx", "ts"),
        ("a.rs", "rs"),
        ("a.go", "go"),
        ("a.sh", "sh"),
        ("a.bash", "sh"),
        ("a.md", "md"),
        ("a.markdown", "md"),
        ("a.swift", "swift"),
        ("A.PY", "py"),
        ("a.test.ts", "ts"),
        ("a.rb", ""),
        ("Makefile", ""),
        ("py", ""),
        ("a.", ""),
        # The dot belongs to a directory, so there is no extension.
        ("dir.py/Makefile", ""),
    ],
)
def test_lang_of(le: ModuleType, path: str, want: str) -> None:
    assert le.lang_of(path) == want


@pytest.mark.parametrize(
    ("path", "want"),
    [
        ("a/foo.d.ts", True),
        ("Foo.D.TS", True),
        ("foo.ts", False),
        ("food.ts", False),
        ("foo.d.tsx", False),
        ("foo.d.ts/a.ts", False),
    ],
)
def test_is_decl_file(le: ModuleType, path: str, want: bool) -> None:
    assert le.is_decl_file(path) is want


@pytest.mark.parametrize(
    ("path", "want"),
    [
        # A directory segment, leading or nested.
        ("tests/helper.py", True),
        ("a/tests/helper.py", True),
        ("a/test/b/c.py", True),
        ("src/__tests__/x.ts", True),
        ("spec/x.rb", True),
        ("a/__pycache__/x.pyc", True),
        # A basename glob.
        ("a/test_x.py", True),
        ("x_test.go", True),
        ("x_spec.rb", True),
        ("x.test.ts", True),
        ("x.spec.ts", True),
        # Near misses: segments and globs are anchored.
        ("contest.py", False),
        ("latest.js", False),
        ("attestation.go", False),
        ("mytests/x.py", False),
        ("a/tests.py", False),
        ("a/tests", False),
        ("Tests/x.py", False),
        ("test_noext", False),
        # The globs read the basename, so a directory cannot match one (#568).
        ("test_helpers/x.py", False),
        ("a.test.d/x.ts", False),
    ],
)
def test_is_test_file(le: ModuleType, path: str, want: bool) -> None:
    assert le.is_test_file(path) is want


# --- names -------------------------------------------------------------------


@pytest.mark.parametrize(
    ("name", "want"),
    [
        ("parse_entry", "parse"),
        ("parse_header_body", "parse"),
        ("Parse_entry", "parse"),
        ("parseEntry", "parse"),
        # A leading run of one capital is not an acronym.
        ("ParseEntry", "parse"),
        ("parse", "parse"),
        # A leading run of capitals is one word (#778). It gives back its last
        # capital when a lowercase letter follows.
        ("HTTPServer", "http"),
        ("XMLParser", "xml"),
        ("IOError", "io"),
        ("XMLHttpRequest", "xml"),
        ("PARSE", "parse"),
        ("MAX", "max"),
        ("IO", "io"),
        ("X", "x"),
        # The underscore rule runs first.
        ("MAX_RETRIES", "max"),
        ("HTTPServer_get", "httpserver"),
        # A leading underscore is not a split.
        ("_private", "_private"),
        ("_privateThing", "_private"),
        ("", ""),
    ],
)
def test_family_prefix(le: ModuleType, name: str, want: str) -> None:
    assert le.family_prefix(name) == want


@pytest.mark.parametrize(
    ("text", "want"),
    [
        ("Install on Linux", "install_on_linux"),
        ("  Leading space", "leading_space"),
        ("\tLeading tab", "leading_tab"),
        ("Trailing space   ", "trailing_space"),
        ("MiXeD CaSe", "mixed_case"),
        ("punctuation!!! here", "punctuation_here"),
        ("digits 123 kept", "digits_123_kept"),
        ("`code` first", "code_first"),
        ("snake_case", "snake_case"),
        # Only ASCII letters are kept.
        ("café au lait", "caf_au_lait"),
        ("---", ""),
        ("", ""),
    ],
)
def test_md_slug(le: ModuleType, text: str, want: str) -> None:
    assert le.md_slug(text) == want


# --- unit headers ------------------------------------------------------------

HEADERS = [
    ("py", "def f():", "f"),
    ("py", "async def f():", "f"),
    ("py", "class A(B):", "A"),
    ("py", "    def f():", None),
    ("py", "define(1)", None),
    ("py", "x = 1", None),
    ("js", "function f() {", "f"),
    ("js", "async function f() {", "f"),
    ("js", "export default class A {", "A"),
    ("js", "export const $a = 1", "$a"),
    ("js", "let b", "b"),
    ("js", "var c", "c"),
    ("js", "  const a = 1", None),
    ("js", "interface A {", None),
    # A suite call is named for the first word of its title (#851).
    ("js", 'describe("scoring rules", () => {', "scoring"),
    ("js", "it('adds', () => {", "adds"),
    ("js", "suite(`area one`, () => {", "area"),
    ("js", 'describe("1st", () => {', None),
    ("js", "describe(title, () => {", None),
    ("js", '  it("nested", () => {', None),
    ("ts", "interface A {", "A"),
    ("ts", "export type B = {}", "B"),
    ("ts", "export declare namespace N {", "N"),
    ("ts", "declare module M {", "M"),
    ("ts", "enum E {", "E"),
    # The two-word forms are not named `enum` and `class` (#726).
    ("ts", "export const enum Delta {", "Delta"),
    ("ts", "export abstract class Base {", "Base"),
    ("ts", 'test("adds", () => {', "adds"),
    ("rs", "fn a() {", "a"),
    ("rs", "pub fn a() {", "a"),
    ("rs", "pub(crate) async unsafe fn a() {", "a"),
    ("rs", "pub(in crate::foo) struct S;", "S"),
    ("rs", 'extern "C" fn c() {', "c"),
    ("rs", "extern crate serde;", "serde"),
    ("rs", "const fn k() {", "k"),
    ("rs", "const MAX: u8 = 1;", "MAX"),
    ("rs", "macro_rules! mac {", "mac"),
    ("rs", "#[inline] fn a() {", "a"),
    ("rs", '#[doc = "]"] #[cfg(test)] mod t {', "t"),
    ("rs", "    fn nested() {", None),
    ("rs", "use a::b;", None),
    # An impl is named for its type, never for its trait or a keyword (#727).
    ("rs", "impl Foo {", "Foo"),
    ("rs", "impl Display for Foo {", "Foo"),
    ("rs", "impl<T: Into<String>> Foo<T> {", "Foo"),
    ("rs", "impl<T: A<B<C>>> Foo<T> {", "Foo"),
    ("rs", "impl A for crate::m::Foo {", "Foo"),
    ("rs", "impl<'a> A for &'a mut Foo {", "Foo"),
    ("rs", "impl A for dyn Foo {", "Foo"),
    ("go", "func Get() {", "Get"),
    ("go", "type T struct {", "T"),
    # A method is Receiver_Method; a grouped declaration is its keyword (#727).
    ("go", "func (r *Repo) Get() {", "Repo_Get"),
    ("go", "func (Repo) Get() {", "Repo_Get"),
    ("go", "func (r *Repo[T]) Get() {", "Repo_Get"),
    ("go", "var (", "var"),
    ("go", "const (", "const"),
    ("go", "type (", "type"),
    ("go", "\tvar x int", None),
    ("sh", "f() {", "f"),
    ("sh", "f ( ) {", "f"),
    ("sh", "function f {", "f"),
    ("sh", "function f() {", "f"),
    ("sh", "  f() {", None),
    ("sh", "f arg", None),
    ("swift", "struct S {", "S"),
    ("swift", "public final class C {", "C"),
    ("swift", "@objc private static func f() {", "f"),
    ("swift", "indirect enum E {", "E"),
    ("swift", "extension Foo {", "Foo"),
    ("swift", "actor A {", "A"),
    ("swift", "typealias T = Int", "T"),
    ("swift", '@Test(.tags("x")) func t() {', "t"),
    # Only legal inside a protocol, so never a top-level unit (#728).
    ("swift", "associatedtype Item", None),
    # A keyword is not a name (#728).
    ("swift", "open class override Foo", None),
]


@pytest.mark.parametrize(("lang", "line", "want"), HEADERS)
def test_unit_header(le: ModuleType, lang: str, line: str, want: str | None) -> None:
    assert [u[0] for u in units(le, line, lang)] == ([want] if want else [])


@pytest.mark.parametrize(
    ("line", "matches"),
    [
        ("impl " + " " * 16_000 + "!", False),
        ("impl A for " + "a::" * 8_000 + "B", True),
    ],
    ids=["blanks", "path"],
)
def test_rust_header_matches_in_linear_time(
    le: ModuleType, line: str, matches: bool
) -> None:
    # Takes milliseconds. A cubic match took 14 s on 4000 blanks (#727).
    start = time.monotonic()
    assert (le.UNIT_RE["rs"].match(line) is not None) is matches
    assert time.monotonic() - start < 3


@pytest.mark.parametrize(
    ("lang", "line", "want"),
    [
        ("py", "def test_a():", True),
        ("py", "async def test_a():", True),
        ("py", "class TestA:", True),
        ("py", "def testing():", False),
        ("py", "class Contest:", False),
        ("js", 'describe("a", () => {', True),
        ("js", "function describeIt() {", False),
        ("ts", 'it("a", () => {', True),
        ("ts", "const test = 1", False),
        ("go", "func TestA(t *testing.T) {", True),
        ("go", "func Test(t *testing.T) {", True),
        ("go", "func Benchmark_a(b *testing.B) {", True),
        ("go", "func FuzzA(f *testing.F) {", True),
        ("go", "func ExampleA() {", True),
        ("go", "func (s *Suite) TestA() {", True),
        # The prefix needs a boundary (#727).
        ("go", "func Testify() {", False),
        ("go", "func (s *Suite) Exampler() {", False),
        ("sh", "test_a() {", True),
        ("sh", "function test_a() {", True),
        ("sh", "run_test_a() {", False),
        ("swift", "func testA() {", True),
        ("swift", "final class A: Base, XCTestCase {", True),
        ("swift", "@Test func a() {", True),
        ("swift", "class XCTestCaseHelper {", False),
        ("rs", "#[test] fn a() {", True),
        ("rs", "fn test_a() {", False),
    ],
)
def test_unit_is_test(le: ModuleType, lang: str, line: str, want: bool) -> None:
    assert [u[3] for u in units(le, line, lang)] == [want]


# --- find_units --------------------------------------------------------------


def test_unit_span_and_prefix(le: ModuleType) -> None:
    src = "import a\n\ndef parse_a():\n    1\n\n\nclass B:\n    def m(self):\n        1"
    assert units(le, src, "py") == [("parse_a", 3, 6, False), ("B", 7, 9, False)]
    assert [u.prefix for u in le.find_units(src.split("\n"), "py")] == ["parse", "b"]


@pytest.mark.parametrize("lang", ["", "rb"])
def test_no_units_without_a_segmenter(le: ModuleType, lang: str) -> None:
    assert le.find_units(["def a():"], lang) == []


@pytest.mark.parametrize("lang", ["py", "md"])
def test_no_units_in_an_empty_file(le: ModuleType, lang: str) -> None:
    assert le.find_units([], lang) == []


@pytest.mark.parametrize(
    ("lang", "src", "want"),
    [
        # An attribute marks the next unit, and only that one.
        (
            "rs",
            "#[test]\nfn a() {}\nfn b() {}",
            [("a", 2, 2, True), ("b", 3, 3, False)],
        ),
        ("rs", "#[test]\n#[ignore]\n\nfn a() {}", [("a", 4, 4, True)]),
        ("rs", "#[test]\nuse a;\nfn b() {}", [("b", 3, 3, False)]),
        (
            "rs",
            "fn a() {\n    #[test]\n}\nfn b() {}",
            [("a", 1, 3, False), ("b", 4, 4, False)],
        ),
        # The attribute on a header's own line does not leak to the next unit.
        (
            "swift",
            "@Test func a() {}\nfunc b() {}",
            [("a", 1, 1, True), ("b", 2, 2, False)],
        ),
        # A dropped header spends the attribute that marked it (#728).
        ("swift", "@Test\nopen class override Foo\nfunc b() {}", [("b", 3, 3, False)]),
        # The unit starts on the line that closes a multi-line attribute (#1612).
        ("swift", '@Test(\n  "n"\n) func a() {\n}', [("a", 3, 4, True)]),
        ("rs", "#[cfg(\n    test\n)] mod t {\n}", [("t", 3, 4, True)]),
    ],
)
def test_test_attributes(le: ModuleType, lang: str, src: str, want: list) -> None:
    assert units(le, src, lang) == want


@pytest.mark.parametrize(
    ("src", "want"),
    [
        (
            "# Install on Linux\nbody\n# Configure the Daemon\nbody",
            [("install_on_linux", 1, 2, False), ("configure_the_daemon", 3, 4, False)],
        ),
        # Units are the shallowest depth present, wherever it first appears.
        ("## A\n### B\n## C", [("a", 1, 2, False), ("c", 3, 3, False)]),
        ("## A\n# B\n## C", [("b", 2, 3, False)]),
        # A heading inside a fence is not one.
        ("# A\n```\n# no\n```\n# B", [("a", 1, 4, False), ("b", 5, 5, False)]),
        ("# A\n~~~\n# no\n~~~", [("a", 1, 4, False)]),
        ("# ---\nbody", [("section", 1, 2, False)]),
        ("###### Six\n####### seven", [("six", 1, 2, False)]),
        ("#nospace\n  # indented\nbody", []),
    ],
)
def test_markdown_units(le: ModuleType, src: str, want: list) -> None:
    assert units(le, src, "md") == want


# --- find_test_lines ---------------------------------------------------------


@pytest.mark.parametrize(
    ("lang", "src", "want"),
    [
        ("py", "def a():\n    pass\ndef test_a():\n    pass", [3, 4]),
        ("py", "def a():\n    pass", []),
        # A region with no unit after it runs to the end of the file.
        (
            "py",
            "def a():\n    pass\nif __name__ == '__main__':\n    a()\n    b()",
            [3, 4, 5],
        ),
        ("py", "def a():\n    if __name__:\n        pass", []),
        ("sh", "a() { :; }\n# --- tests ---\nx=1\ny=2", [2, 3, 4]),
        # A region ends with the unit it introduces (#727).
        ("sh", "# --- test ---\na() {\n}\nb() {\n}", [1, 2, 3]),
        (
            "rs",
            "fn a() {}\n#[cfg(test)]\nmod t {\n    fn x() {}\n}\nfn b() {}",
            [2, 3, 4, 5],
        ),
        ("rs", "fn a() {}\n#[cfg(all(test, unix))]\nmod t {\n}", [2, 3, 4]),
        # A nested marker belongs to its enclosing unit (#727).
        ("rs", "mod o {\n    #[cfg(test)]\n    mod t {\n    }\n}\nfn b() {}", []),
        # A marker spent on another item covers that item's own block, if it
        # opens one (#1511), and the next marker is still read.
        ("rs", "#[cfg(test)]\nuse a;\nfn b() {}", []),
        ("rs", "#[cfg(test)]\nm! {\n    x\n}\nfn b() {}", [1, 2, 3, 4]),
        (
            "rs",
            "#[cfg(test)]\nuse a;\nfn b() {}\n#[cfg(test)]\nmod t {\n}",
            [4, 5, 6],
        ),
        ("rs", "fn b() {}\n#[cfg(test)]\nuse a;\nuse c;", []),
        # A marker with nothing after it.
        ("rs", "fn b() {}\n#[cfg(test)]", [2]),
        # A marker spread over lines counts from the line that opened it.
        ("rs", "fn a() {}\n#[cfg(\n    test\n)] mod t {\n}\nfn b() {}", [2, 3, 4, 5]),
    ],
)
def test_find_test_lines(le: ModuleType, lang: str, src: str, want: list[int]) -> None:
    assert excluded_lines(le, src, lang) == want


# --- measure -----------------------------------------------------------------

PY = """\
# comment

def a():
    if x:
        return 1

def test_a():
    # note

    assert a()"""


def measure(le: ModuleType, src: str, lang: str, **kwargs) -> dict:
    lines = src.split("\n") if src else []
    return le.measure(lines, lang, le.find_units(lines, lang), **kwargs)


def test_measure_subtracts_test_code(le: ModuleType) -> None:
    want = {
        "total": 10,
        "blank": 2,
        "comment": 1,
        "test_excluded": 4,
        "production": 3,
        "max_depth": 2,
        "units": 1,
        "comment_pct": 10,
    }
    assert measure(le, PY, "py") == want
    assert measure(le, PY, "py", test_file=False) == want


def test_measure_keeps_test_code_in_a_test_file(le: ModuleType) -> None:
    # Classification is still reported; it no longer subtracts (#851). The test
    # unit's own blank and comment lines are not production.
    assert measure(le, PY, "py", test_file=True) == {
        "total": 10,
        "blank": 3,
        "comment": 2,
        "test_excluded": 4,
        "production": 5,
        "max_depth": 2,
        "units": 2,
        "comment_pct": 20,
    }


def test_measure_an_empty_file(le: ModuleType) -> None:
    assert set(measure(le, "", "py").values()) == {0}


@pytest.mark.parametrize(
    ("lang", "src", "want"),
    [
        ("py", "# a\n  # b\nx = '# c'", 2),
        ("sh", "# a\nx=1 # b", 1),
        ("js", "// a\n/* b\n * c\n */\nx()", 4),
        ("ts", "// a\nx()", 1),
        ("rs", "/// a\n//! b\nfn a() {}", 2),
        ("go", "// a\nvar x int", 1),
        ("swift", "/// a\n/** b */\nstruct S {}", 2),
        # Neither markdown nor an unknown language has a comment rule.
        ("md", "# a\n// b", 0),
        ("", "# a\n// b", 0),
    ],
)
def test_measure_comments(le: ModuleType, lang: str, src: str, want: int) -> None:
    assert measure(le, src, lang)["comment"] == want


@pytest.mark.parametrize(
    ("lang", "src", "want"),
    [
        ("py", "x\n        y", 2),
        ("js", "x\n        y", 4),
        ("ts", "x\n    y", 2),
        ("md", "x\n    y", 2),
        ("", "x\n        y", 2),
        # A partial step does not count, and neither does a comment's indent.
        ("py", "x\n       y", 1),
        ("py", "x\n                # y", 0),
    ],
)
def test_measure_depth(le: ModuleType, lang: str, src: str, want: int) -> None:
    assert measure(le, src, lang)["max_depth"] == want


def test_measure_blank_is_spaces_and_tabs_only(le: ModuleType) -> None:
    # awk reads a form feed or an NBSP as text, so this must too.
    got = measure(le, "\n \t\n\x0c\n\u00a0", "py")
    assert (got["blank"], got["production"]) == (2, 2)
