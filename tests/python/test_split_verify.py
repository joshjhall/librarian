"""Unit tests for ship-issue/split-verify.py (#1499).

split-verify.sh keeps a bash body for hosts without Python 3.11, so
tests/validate-split-verify.sh stays the parity contract between the two. These
cases cover the Python functions one at a time. The member helpers it imports
have their own module, test_split_members.py.
"""

from __future__ import annotations

from pathlib import Path

import pytest
from conftest import load_tool

sv = load_tool("plugins/workflow/skills/ship-issue/split-verify.py")


def units_of(lines: list[str], lang: str) -> list:
    return sv.find_units(lines, lang)


def body_of(src: str, lang: str) -> dict[str, list[str]]:
    """test_container_body() called the way main() calls it."""
    lines = src.split("\n")
    kinds = sv.line_kinds(lines, lang)
    units = units_of(sv.without_text(lines, kinds), lang)
    return sv.test_container_body(
        sv.container_view(lines, lang, units), lang, units, kinds
    )


# --- reading and markdown ----------------------------------------------------


@pytest.mark.parametrize(
    ("raw", "want"),
    [
        (b"", []),
        (b"a\nb\n", ["a", "b"]),
        (b"a\nb", ["a", "b"]),
        (b"a\n\n", ["a", ""]),
        # Only \n splits: a lone \r, \f or U+2028 stays inside its line (#980).
        (b"a\rb\n", ["a\rb"]),
        (b"a\r\nb\r\n", ["a\r", "b\r"]),
        (b"a\x0cb\n", ["a\x0cb"]),
        ("a\u2028b\n".encode(), ["a\u2028b"]),
        (b"\xff\n", ["\ufffd"]),
    ],
)
def test_read_lines(tmp_path: Path, raw: bytes, want: list[str]) -> None:
    path = tmp_path / "f.txt"
    path.write_bytes(raw)
    assert sv.read_lines(str(path)) == want


def test_md_headings_skip_fenced_blocks() -> None:
    lines = [
        "# One ",
        "```sh",
        "# not a heading",
        "```",
        "## Two",
        "~~~",
        "## nor this",
        "~~~",
        "####### seven",
        "#nospace",
        "###### Six",
    ]
    assert sv.md_headings(lines) == ["One", "Two", "Six"]


@pytest.mark.parametrize(
    ("text", "want"),
    [
        ("Usage", "usage"),
        ("Two Words", "two-words"),
        ("What's new, 2.0?", "whats-new-20"),
        ("already-dashed", "already-dashed"),
    ],
)
def test_md_anchor(text: str, want: str) -> None:
    assert sv.md_anchor(text) == want


# --- units, lines and tokens -------------------------------------------------


@pytest.mark.parametrize(
    ("lang", "src", "want"),
    [
        ("py", "def a():\n    pass\ndef test_b():\n    pass", ({"a"}, {"test_b"})),
        (
            "rs",
            "mod h {\n}\n#[cfg(test)]\nmod h {\n}",
            ({"h"}, {"h"}),
        ),
        ("md", "# Title\n\n## Part", (set(), set())),
        ("", "def a():", (set(), set())),
    ],
)
def test_unit_names(lang: str, src: str, want: tuple) -> None:
    assert sv.unit_names(src.split("\n"), lang) == want


@pytest.mark.parametrize(
    ("line", "want"),
    [
        ("  x = 1\r", "x = 1"),
        ("a\tb", "a b"),
        ("*counter += 1;", "*counter += 1;"),
        ("# a py comment", "# a py comment"),
        ("user = 1", "user = 1"),
        ("", None),
        (" \t", None),
        ("\f", None),
        ("{", None),
        ("  }", None),
        ("};", None),
        ("// note", None),
        ("/* note", None),
        ("use super::*;", None),
        ("pub use a::b;", None),
    ],
)
def test_significant_line(line: str, want: str | None) -> None:
    assert sv.significant_line(line) == want


def test_line_counts_folds_indentation_and_drops_noise() -> None:
    assert sv.line_counts(["x();", "    x();", "}", "", "y();"]) == {
        "x();": 2,
        "y();": 1,
    }


def test_referenced_tokens() -> None:
    assert sv.referenced_tokens(["a.b($c)", "a-d_1"]) == {"a", "b", "$c", "d_1"}


# --- attributes and container bodies -----------------------------------------


@pytest.mark.parametrize(
    ("line", "lang", "depth", "want"),
    [
        ("@Test", "swift", 0, 0),
        ("@Test @MainActor", "swift", 0, 0),
        ("@Test // why", "swift", 0, 0),
        ("@MainActor var x = f()", "swift", 0, -1),
        ("@pytest.mark.skip # why", "py", 0, 0),
        ("@a(b, [c", "py", 0, 2),
        ("d])", "py", 2, 0),
        ("still open", "py", 1, 1),
        ("@a(b).c(d)", "py", 0, -1),
        ("#[cfg(test)]", "rs", 0, 0),
        ("#[cfg(test)] mod t {", "rs", 0, -1),
        ("#[cfg(", "rs", 0, 2),
        ("", "py", 0, 0),
        ("x = 1", "py", 0, -1),
    ],
)
def test_scan_attributes(line: str, lang: str, depth: int, want: int) -> None:
    assert sv.scan_attributes(line, lang, depth) == want


@pytest.mark.parametrize(
    ("lang", "src", "want"),
    [
        # A macro case is not a unit, so only the body can demand it.
        (
            "rs",
            "#[cfg(test)]\nmod tests {\n    use super::*;\n    check!(a, 1);\n}",
            {"tests": ["check!(a, 1);"]},
        ),
        # The header a method becomes when it moves out, without `self`.
        (
            "py",
            "class TestA:\n    def test_a(self):\n        assert x",
            {"TestA": ["def test_a():", "assert x"]},
        ),
        # A column-zero statement in the span is body (#1546).
        (
            "py",
            "class TestA:\n    x = 1\nsetup()\ndef f():\n    pass",
            {"TestA": ["x = 1", "setup()"]},
        ),
        # A decorator run that ends at the next header decorates that unit...
        (
            "py",
            "class TestA:\n    x = 1\n@deco(\n    1,\n)\ndef f():\n    pass",
            {"TestA": ["x = 1"]},
        ),
        # ...and one that ends anywhere else is body.
        (
            "py",
            "class TestA:\n    x = 1\n@deco\n\ndef f():\n    pass",
            {"TestA": ["x = 1", "@deco"]},
        ),
        # A run whose brackets never balance, or that meets code, is body too.
        (
            "py",
            "class TestA:\n    x = 1\n@deco(\n    1,",
            {"TestA": ["x = 1", "@deco(", "1,"]},
        ),
        (
            "py",
            "class TestA:\n    x = 1\n@deco(\n) + 1\ndef f():\n    pass",
            {"TestA": ["x = 1", "@deco(", ") + 1"]},
        ),
        # An attribute the next header's own line closes belongs to that header.
        (
            "swift",
            "class A: XCTestCase {\n    x()\n}\n@Foo(\n    1\n) func b() {\n}",
            {"A": ["x()"]},
        ),
        ("py", "class Prod:\n    x = 1", {}),
    ],
)
def test_container_body_lines(lang: str, src: str, want: dict) -> None:
    assert body_of(src, lang) == want


@pytest.mark.parametrize(
    ("src", "want"),
    [
        ("    def test_a(self):", "    def test_a():"),
        ("    def test_a(self, x):", "    def test_a(x):"),
        ("    def test_a(cls):", "    def test_a(cls):"),
        ('    def test_a(self: "T"):', '    def test_a(self: "T"):'),
    ],
)
def test_container_view_drops_the_receiver(src: str, want: str) -> None:
    lines = ["class TestA:", src, "        pass"]
    assert sv.container_view(lines, "py", units_of(lines, "py"))[1] == want


def test_container_view_blanks_a_wrapped_receiver() -> None:
    lines = ["class TestA:", "    def test_a(", "        self,", "        x,", "    ):"]
    view = sv.container_view(lines, "py", units_of(lines, "py"))
    assert view == ["class TestA:", "    def test_a(", "", "        x,", "    ):"]


def test_container_view_keeps_a_nested_receiver() -> None:
    lines = [
        "class TestA:",
        "    class Fake:",
        "        def go(self):",
        "            pass",
    ]
    assert sv.container_view(lines, "py", units_of(lines, "py")) == lines


def test_container_view_leaves_other_languages_and_production_alone() -> None:
    rust = ["#[cfg(test)]", "mod tests {", "    fn a(self) {}", "}"]
    assert sv.container_view(rust, "rs", units_of(rust, "rs")) is rust
    prod = ["class Prod:", "    def a(self):", "        pass"]
    assert sv.container_view(prod, "py", units_of(prod, "py")) == prod


# --- mark_moved_tests --------------------------------------------------------


def marked(src: str, names: set[str], prod_lines: set[str]) -> list[tuple[str, int]]:
    """(name, start) of each unit marked as test code."""
    lines = src.split("\n")
    units = sv.mark_moved_tests(lines, units_of(lines, "py"), names, prod_lines)
    return sorted((u.name, u.start) for u in units if u.is_test)


def test_mark_moved_tests_marks_units_the_original_did_not_count() -> None:
    src = "def prod():\n    pass\ndef helper():\n    pass\ndef test_a():\n    pass"
    assert marked(src, {"prod"}, set()) == [("helper", 3), ("test_a", 5)]


def test_mark_moved_tests_judges_the_preamble_by_its_text() -> None:
    # `import kept` was production in the original. `)` has no word of its own,
    # so it goes with the line before it, whatever the original held.
    src = "import kept\nimport pytest\n)\ndef test_a():\n    pass"
    assert marked(src, set(), {"import kept", ")"}) == [
        ("", 2),
        ("", 3),
        ("test_a", 4),
    ]


def test_mark_moved_tests_without_units_measures_only_known_lines() -> None:
    lines = ["import kept", "import pytest"]
    units = sv.mark_moved_tests(lines, [], set(), {"import kept"})
    assert [u.start for u in units if u.is_test] == [2]
    assert sv.measure(lines, "py", units, False)["production"] == 1


# --- main: one verdict per check ---------------------------------------------

PROD = "def parse(x):\n    return x\n\n\n"
CALLER = "def render(x):\n    return parse(x)\n"


@pytest.fixture
def verify(tmp_path: Path, monkeypatch, run_main):
    """Write {name: text}, run main() over them, return (rc, rows, stderr)."""
    monkeypatch.chdir(tmp_path)
    monkeypatch.delenv("SPLIT_LOC_TOLERANCE", raising=False)
    monkeypatch.setenv("MEMORY_BUNDLE_ROOT", ".claude/memory")

    def call(files: dict[str, str], *extra: str) -> tuple[int, list, str]:
        for name, text in files.items():
            path = tmp_path / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")
        rc, out, err = run_main(sv, ["split-verify.py", *files, *extra])
        return rc, [line.split("\t") for line in out.splitlines()], err

    return call


def categories(rows: list) -> list[str]:
    return [row[2] for row in rows]


def test_main_sound_split(verify) -> None:
    rc, rows, _err = verify(
        {"orig.py": PROD + CALLER, "kept.py": CALLER, "moved.py": PROD}
    )
    assert rc == 0
    assert [row[:3] + row[4:] for row in rows] == [
        ["orig.py", "1", "split-verified", "HIGH"]
    ]
    assert "all 2 top-level unit(s) preserved, no dangling" in rows[0][3]


def test_main_lost_unit_with_a_live_caller_dangles(verify) -> None:
    rc, rows, _err = verify({"orig.py": PROD + CALLER, "kept.py": CALLER})
    assert rc == 0
    assert categories(rows) == ["split-unit-lost", "split-fanin-dangling"]
    assert "absent after: parse" in rows[0][3]


def test_main_lost_unit_without_a_caller_does_not_dangle(verify) -> None:
    _rc, rows, _err = verify({"orig.py": PROD + CALLER, "kept.py": PROD})
    assert categories(rows) == ["split-unit-lost"]


def test_main_lists_five_lost_units_and_counts_the_rest(verify) -> None:
    orig = "".join(f"def u{i}():\n    pass\n" for i in range(7))
    _rc, rows, _err = verify({"orig.py": orig, "kept.py": "x = 1\n"})
    assert rows[0][3].endswith("absent after: u0, u1, u2, u3, u4 (+2 more)")


@pytest.mark.parametrize(
    ("dropped", "want"), [(40, "split-verified"), (41, "split-loc-drift")]
)
def test_main_loc_tolerance_boundary(verify, dropped: int, want: str) -> None:
    head = "def big():\n"
    line = "    x = 1\n"
    _rc, rows, _err = verify(
        {"orig.py": head + line * (dropped + 1), "kept.py": head + line}
    )
    assert categories(rows) == [want]


def test_main_test_class_is_vouched_for_by_its_members(verify) -> None:
    orig = PROD + "class TestP:\n    def test_a(self):\n        assert parse(1)\n"
    moved = "def test_a():\n    assert parse(1)\n"
    _rc, rows, _err = verify(
        {"orig.py": orig, "kept.py": PROD, "tests/test_p.py": moved}
    )
    assert categories(rows) == ["split-verified"]
    assert "1 test container(s) verified by their members" in rows[0][3]


def test_main_test_class_missing_a_body_line_is_lost(verify) -> None:
    orig = PROD + "class TestP:\n    def test_a(self):\n        assert parse(1)\n"
    _rc, rows, _err = verify(
        {"orig.py": orig, "kept.py": PROD, "tests/test_p.py": "def test_a():\n    1\n"}
    )
    assert categories(rows) == ["split-unit-lost"]
    assert "TestP" in rows[0][3]


TEST_CLASS = """\
class TestP:
    def check(self, x):
        y = x
        assert y

    def test_a(self):
        assert parse(1)
"""
MOVED_TESTS = """\
def check(x):
    y = x
    assert y


def test_a():
    assert parse(1)
"""


def test_main_moved_tests_do_not_mask_a_production_loss(verify, monkeypatch) -> None:
    # `check` has no test mark of its own once it is at top level (#1498).
    monkeypatch.setenv("SPLIT_LOC_TOLERANCE", "0")
    orig = "def parse(x):\n    a = x\n    b = a\n    return b\n\n\n" + TEST_CLASS
    _rc, rows, _err = verify(
        {"orig.py": orig, "kept.py": PROD, "tests/test_p.py": MOVED_TESTS}
    )
    assert categories(rows) == ["split-loc-drift"]
    assert "split lost 2 production LOC: 4 before, 2 across" in rows[0][3]


def test_main_snapshot_is_classified_by_its_real_path(verify) -> None:
    # orig.py is a temp name; tests/test_p.py is the same file's real path (#1495),
    # and a test file's cases are its own LOC (#851).
    _rc, rows, _err = verify(
        {"orig.py": HELPER + CASE, "tests/test_p.py": HELPER, "tests/test_q.py": CASE}
    )
    assert categories(rows) == ["split-verified"]
    assert "4 -> 4 production LOC" in rows[0][3]


HELPER = "def helper():\n    return 1\n"
CASE = "def test_a():\n    assert helper()\n"


def test_main_test_file_original_counts_its_cases_as_loc(verify) -> None:
    # results[0] is not a test path, so only the original's own path says that
    # its cases are its LOC (#851).
    util = "def util():\n    return 2\n"
    _rc, rows, _err = verify(
        {
            "tests/test_o.py": HELPER + util + CASE,
            "kept.py": util,
            "tests/test_q.py": HELPER + CASE,
        }
    )
    assert categories(rows) == ["split-verified"]
    assert "6 -> 6 production LOC" in rows[0][3]


def test_main_markdown_under_tests_stays_counted(verify) -> None:
    orig = "# Guide\n\ntext\n\n## Far Away\n\nmore\n"
    kept = "# Guide\n\n[x](detail.md)\n"
    detail = "## Far Away\n\nmore\n"
    _rc, rows, _err = verify(
        {"orig.md": orig, "kept.md": kept, "tests/detail.md": detail}
    )
    _rc, plain, _err = verify({"orig.md": orig, "kept.md": kept, "detail.md": detail})
    assert categories(rows) == ["split-verified"]
    assert rows == plain


def test_main_memberless_container_is_not_vouched_for(verify) -> None:
    # Its one body line survives, but no member does, because it has none.
    _rc, rows, _err = verify(
        {
            "orig.py": PROD + "class TestP:\n    x = 1\n",
            "kept.py": PROD,
            "tests/test_p.py": "x = 1\n",
        }
    )
    assert categories(rows) == ["split-unit-lost"]
    assert rows[0][3].endswith("absent after: TestP")


def test_main_body_lines_are_summed_across_results(verify) -> None:
    body = "        assert parse(1)\n"
    orig = f"class TestP:\n    def test_a(self):\n{body}    def test_b(self):\n{body}"
    _rc, rows, _err = verify(
        {
            "orig.py": PROD + orig,
            "kept.py": PROD,
            "tests/test_a.py": "def test_a():\n    assert parse(1)\n",
            "tests/test_b.py": "def test_b():\n    assert parse(1)\n",
        }
    )
    assert categories(rows) == ["split-verified"]


def test_main_verified_row_names_what_it_checked(verify) -> None:
    _rc, rows, _err = verify(
        {"orig.py": HELPER + CASE, "kept.py": HELPER, "tests/test_p.py": CASE}
    )
    assert rows[0][3] == (
        "split is non-lossy: 2 -> 2 production LOC across 2 file(s) "
        "(1 test unit(s) excluded from LOC), all 2 top-level unit(s) preserved "
        "(1 test), no dangling references"
    )


def test_main_test_file_row_does_not_claim_an_exclusion(verify) -> None:
    _rc, rows, _err = verify(
        {"orig.py": HELPER + CASE, "tests/test_p.py": HELPER, "tests/test_q.py": CASE}
    )
    assert "excluded from LOC" not in rows[0][3]
    assert "all 2 top-level unit(s) preserved (1 test)," in rows[0][3]


def test_main_nested_member_is_matched_by_its_qualified_key(verify) -> None:
    fake = "class Fake:\n    def go(self):\n        return 1\n"
    nested = "".join(f"    {line}\n" for line in fake.splitlines())
    _rc, rows, _err = verify(
        {
            "orig.py": PROD + "class TestP:\n" + nested,
            "kept.py": PROD,
            "tests/test_p.py": fake,
        }
    )
    assert categories(rows) == ["split-verified"]


SETUP = "    def setup(self):\n        pass\n"
# Holds the text of a dropped `setup`, so only the unit count can tell it is gone.
DECOY = "def wrap():\n    def setup():\n        pass\n"


@pytest.mark.parametrize(
    ("orig", "kept", "lost"),
    [
        # Two containers each hold a `setup`; one survives (#1510).
        (
            f"class TestP:\n{SETUP}class TestQ:\n{SETUP}",
            "def setup():\n    pass\n",
            "TestP, TestQ",
        ),
        # The survivor was a top-level unit all along, so it cannot vouch (#1497).
        (
            f"def setup():\n    pass\nclass TestP:\n{SETUP}",
            "def setup():\n    pass\n",
            "TestP",
        ),
    ],
)
def test_main_surviving_copy_does_not_vouch_for_a_dropped_member(
    verify, orig: str, kept: str, lost: str
) -> None:
    _rc, rows, _err = verify({"orig.py": orig, "kept.py": kept, "moved.py": DECOY})
    assert categories(rows) == ["split-unit-lost"]
    assert rows[0][3].endswith(f"absent after: {lost}")


RS_PROD = "mod h {\n    pub fn go() {}\n}\n"
RS_CASE = "#[test]\nfn t_1() {\n    assert!(true);\n}\n"
RS_TEST_MOD = "mod h {\n    #[test]\n    fn t_1() {\n        assert!(true);\n    }\n}\n"
RS_ORIG = f"{RS_PROD}#[cfg(test)]\n{RS_TEST_MOD}"


@pytest.mark.parametrize(
    ("moved", "want"),
    [
        # The test module moved whole: its path is what marks it as a test.
        (RS_TEST_MOD, ["split-verified"]),
        # Only its members moved: the production `h` is not that module surviving.
        (RS_CASE, ["split-verified"]),
        # It is gone. The production `h` still resolves callers, so none dangle.
        ("#[test]\nfn t_2() {}\n", ["split-unit-lost"]),
    ],
)
def test_main_name_shared_by_production_and_test(
    verify, moved: str, want: list[str]
) -> None:
    _rc, rows, _err = verify(
        {"orig.rs": RS_ORIG, "src/lib.rs": RS_PROD, "tests/it.rs": moved}
    )
    assert categories(rows) == want


@pytest.mark.parametrize(
    ("orig", "test_result"),
    [
        # The original is a test file, so its production `h` moves to one too.
        ("tests/orig.rs", "src/lib.rs"),
        # Every result is at a test path: the original was a snapshot of one.
        ("orig.rs", "tests/lib.rs"),
    ],
)
def test_main_test_path_does_not_mark_a_test_files_own_helper(
    verify, orig: str, test_result: str
) -> None:
    _rc, rows, _err = verify(
        {
            orig: RS_ORIG,
            test_result: f"#[cfg(test)]\n{RS_TEST_MOD}",
            "tests/helpers.rs": RS_PROD,
        }
    )
    assert categories(rows) == ["split-verified"]


def test_main_result_that_does_not_scan_supplies_nothing(verify) -> None:
    # An unclosed string: the `def` after it cannot be told from string text.
    _rc, rows, _err = verify(
        {"orig.py": PROD + CALLER, "kept.py": CALLER, "moved.py": 's = """\n' + PROD}
    )
    assert "split-unit-lost" in categories(rows)


MD_ORIG = "# Guide\n\n## Setup\n\ntext\n\n## Far Away\n\nmore\n"
MD_KEPT = "# Guide\n\n## Setup\n\ntext\n"
MD_MOVED = "## Far Away\n\nmore\n"


@pytest.mark.parametrize(
    ("link", "want"),
    [
        ("", "split-heading-unreachable"),
        ("[x](other.md)", "split-heading-unreachable"),
        ("[x](detail.md)", "split-verified"),
        ("[x](sub/detail.md#top)", "split-verified"),
        ("[x](#far-away)", "split-verified"),
    ],
)
def test_main_markdown_reachability(verify, link: str, want: str) -> None:
    _rc, rows, _err = verify(
        {"orig.md": MD_ORIG, "kept.md": MD_KEPT + link + "\n", "detail.md": MD_MOVED}
    )
    assert categories(rows) == [want]


@pytest.mark.parametrize(
    ("linked", "want"),
    [("one.md", "split-verified"), ("two.md", "split-heading-unreachable")],
)
def test_main_heading_in_two_results_resolves_to_the_first(
    verify, linked: str, want: str
) -> None:
    _rc, rows, _err = verify(
        {
            "orig.md": MD_ORIG,
            "kept.md": f"{MD_KEPT}[x]({linked})\n",
            "one.md": MD_MOVED,
            "two.md": MD_MOVED,
        }
    )
    assert categories(rows) == [want]


def test_main_lists_three_unreachable_headings_and_counts_the_rest(verify) -> None:
    moved = "## A\n\n## B\n\n## C\n\n## D\n"
    _rc, rows, _err = verify(
        {"orig.md": "# Guide\n\n" + moved, "kept.md": "# Guide\n", "d.md": moved}
    )
    assert categories(rows) == ["split-heading-unreachable"]
    assert "no link left behind: A; B; C (+1 more) " in rows[0][3]


def test_main_heading_in_no_result_is_unreachable(verify) -> None:
    kept = MD_KEPT + "[x](detail.md)\n"
    _rc, rows, _err = verify({"orig.md": MD_ORIG, "kept.md": kept, "detail.md": "a\n"})
    assert categories(rows) == ["split-heading-unreachable"]
    assert "Far Away" in rows[0][3]


@pytest.mark.parametrize(
    ("index", "want"),
    [
        ("# Index\n", "split-memory-orphan"),
        ("# Index\n\n- [b](second.md) - hook\n", "split-verified"),
    ],
)
@pytest.mark.parametrize("index_name", ["MEMORY.md", "index.md", "index-topic.md"])
def test_main_memory_concept_needs_an_index_line(
    verify, tmp_path: Path, index_name: str, index: str, want: str
) -> None:
    root = tmp_path / ".claude/memory"
    root.mkdir(parents=True)
    (root / index_name).write_text(index, encoding="utf-8")
    (root / "notes.txt").write_text("second.md", encoding="utf-8")
    _rc, rows, _err = verify(
        {
            "before.md": "# A\n\n# B\n",
            ".claude/memory/first.md": "# A\n\n[b](second.md)\n",
            ".claude/memory/second.md": "# B\n",
        }
    )
    assert categories(rows) == [want]


def test_main_lists_three_orphans_and_counts_the_rest(verify) -> None:
    root = ".claude/memory"
    links = "".join(f"[{n}]({n}.md)\n" for n in "bcde")
    _rc, rows, _err = verify(
        {
            "before.md": "# A\n\n# B\n\n# C\n\n# D\n\n# E\n",
            f"{root}/a.md": "# A\n\n" + links,
            **{f"{root}/{n}.md": f"# {n.upper()}\n" for n in "bcde"},
        }
    )
    assert categories(rows) == ["split-memory-orphan"]
    assert "no index line: b.md; c.md; d.md (+1 more) " in rows[0][3]


def test_main_index_among_the_results_is_not_an_orphan(verify) -> None:
    root = ".claude/memory"
    _rc, rows, _err = verify(
        {
            "before.md": "# A\n\n# B\n",
            f"{root}/first.md": "# A\n\n[b](second.md)\n",
            f"{root}/second.md": "# B\n",
            f"{root}/index-topic.md": "- [b](second.md) - hook\n",
        }
    )
    assert categories(rows) == ["split-verified"]


@pytest.mark.parametrize("files", [{}, {"orig.py": PROD}])
def test_main_usage_error(verify, files: dict[str, str]) -> None:
    rc, rows, err = verify(files)
    assert (rc, rows) == (1, [])
    assert err.startswith("Usage: split-verify.py")


def test_main_names_a_missing_file(verify) -> None:
    rc, rows, err = verify({"orig.py": PROD}, "gone.py")
    assert (rc, rows) == (1, [])
    assert err == "Error: file not found: gone.py\n"
