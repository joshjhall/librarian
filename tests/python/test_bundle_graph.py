"""Unit tests for check-okf-conformance/bundle_graph.py (#1412).

The parsers are tested as functions, and scan_bundle through a collected list of
rows. tests/validate-okf-detectors.sh owns the CLI and the bash twin.
"""

from __future__ import annotations

import datetime

import pytest
from conftest import REPO_ROOT, load_tool
from okf_helpers import INDEX_NAMES, SKILLS, concept, scrub_env, write_bundle

graph = load_tool(f"{SKILLS}/check-okf-conformance/bundle_graph.py")
SHIPPED = str(REPO_ROOT / SKILLS / "check-okf-conformance/thresholds.yml")

NOW = "2026-06-15"


@pytest.fixture(autouse=True)
def clean_env(monkeypatch):
    scrub_env(monkeypatch)
    monkeypatch.setenv("OKF_TODAY", NOW)


# --- reading and config --------------------------------------------------------


@pytest.mark.parametrize(
    ("raw", "lines"),
    [
        (b"", []),
        (b"a\nb\n", ["a", "b"]),
        (b"a\rb\r\n", ["a\rb\r"]),
        ("a\x0bb\x0c\u2028c\n".encode(), ["a\x0bb\x0c\u2028c"]),
    ],
)
def test_read_lines_splits_on_newline_only(tmp_path, raw, lines):
    path = tmp_path / "f.md"
    path.write_bytes(raw)
    assert graph.read_lines(str(path)) == lines


def test_read_lines_raises_for_its_callers_to_handle(tmp_path):
    with pytest.raises(OSError):
        graph.read_lines(str(tmp_path / "missing"))


@pytest.mark.parametrize(
    ("text", "items"),
    [
        ("health:\n  k:\n    - a\n    - 'b' # note\n    - \"c\"\n", ["a", "b", "c"]),
        ("health:\n  # c\n\n  k:\n    # c\n    - a\n  other:\n    - z\n", ["a"]),
        # Present with no items turns a rule off. Absent means "use the default".
        ("health:\n  k:\n", []),
        ("health:\n  other:\n    - a\n", None),
        ("other:\n  k:\n    - a\n", None),
        ("health:\n  x:\n    - a\nother:\n  k:\n    - b\n", None),
        ("", None),
    ],
)
def test_read_config_list(tmp_path, text, items):
    path = tmp_path / "t.yml"
    path.write_text(text)
    assert graph.read_config_list(str(path), "k") == items


def test_config_readers_survive_a_missing_file(tmp_path):
    missing = str(tmp_path / "none.yml")
    assert graph.read_config_list(missing, "k") is None
    assert graph.read_index_names(missing) == list(graph.DEFAULT_INDEX_NAMES)
    assert graph.read_body_requirements(missing) == {}


def test_shipped_config_parses():
    assert graph.read_index_names(SHIPPED) == INDEX_NAMES
    assert graph.read_body_requirements(SHIPPED)["feedback"] == [
        "**Why:**",
        "**How to apply:**",
    ]


@pytest.mark.parametrize(
    ("override", "names"),
    [("catalog.md  toc.md", ["catalog.md", "toc.md"]), ("", []), ("  ", [])],
)
def test_index_names_override(monkeypatch, override, names):
    monkeypatch.setenv("OKF_INDEX_NAMES", override)
    assert graph.read_index_names(SHIPPED) == names


def test_read_body_requirements_skips_malformed_entries(tmp_path):
    path = tmp_path / "t.yml"
    entries = ["a = X | Y ", "no equals", " = X", "empty = |", "b = Z"]
    path.write_text(
        "health:\n  body_requirements:\n" + "".join(f"    - {e}\n" for e in entries)
    )
    assert graph.read_body_requirements(str(path)) == {"a": ["X", "Y"], "b": ["Z"]}


@pytest.mark.parametrize(
    ("base", "names", "expected"),
    [
        ("index-extra.md", ["index-*.md"], True),
        ("MEMORY.md", ["index-*.md"], False),
        # A name that is also a valid glob must still match itself.
        ("notes[1].md", ["notes[1].md"], True),
        ("notes1.md", ["notes[1].md"], True),
        ("a?b.md", ["a?b.md"], True),
        ("x.md", [], False),
    ],
)
def test_is_index(base, names, expected):
    assert graph.is_index(base, names) is expected


# --- parsing an index and a concept --------------------------------------------


@pytest.mark.parametrize(
    ("line", "targets"),
    [
        ("- [A](a.md) and [B](./sub/b.md)", ["a.md", "b.md"]),
        ("- a.md and b.md", ["a.md", "b.md"]),
        # A bare mention counts only on a line with no link.
        ("- [A](a.md), unlike b.md", ["a.md"]),
        ("- [S](sub/index.md)", ["sub/index.md"]),
        ("- [S](./sub/index.md)", ["sub/index.md"]),
        # A leading `/` is kept: it means "from the bundle root".
        ("- [S](/sub/index.md)", ["/sub/index.md"]),
        ("- [S](x/sub/index.md)", ["x/sub/index.md"]),
        ("- [S](//x/y/sub/index.md)", ["/x/y/sub/index.md"]),
        ("- [S](.//x/./sub/index.md)", ["x/./sub/index.md"]),
        ("- [S](../x/index.md)", ["../x/index.md"]),
        # A target holding a tab is dropped, and its line has no bare mention.
        ("- [S](a\tb/index.md) [A](a\tb.md) [B](b.md)", ["b.md"]),
        ("- [S](a\tb.md)", []),
        # A URL names no file in the bundle.
        ("- [S](https://x.test/sub/index.md)", ["index.md"]),
        ("- [P](p.png) only", []),
        ("", []),
    ],
)
def test_index_targets(line, targets):
    assert graph.index_targets(["", line]) == [(t, 2) for t in targets]


@pytest.mark.parametrize(
    ("lines", "fields"),
    [
        (["---", "type: 'x'", "---", "after: no"], {"type": "x"}),
        (["---", "metadata:", "  status: ok", "---"], {"metadata.status": "ok"}),
        (
            ["---", "metadata:", "  sub:", "    status: ok", "---"],
            {"metadata.sub": "", "metadata.status": "ok"},
        ),
        (["---", "a: 1", "  b: 2", "---"], {"a": "1"}),
        (["---", "# c: 1", "", "no colon", "a: 1"], {"a": "1"}),
        (["type: x"], {}),
        ([], {}),
    ],
)
def test_frontmatter_fields(lines, fields):
    assert graph.frontmatter_fields(lines) == fields


@pytest.mark.parametrize(
    ("fields", "value"),
    [
        ({"status": "top", "metadata.status": "nested"}, "top"),
        ({"metadata.status": "nested"}, "nested"),
        ({}, ""),
    ],
)
def test_field(fields, value):
    assert graph.field(fields, "status") == value


def test_today_prefers_the_argument_then_the_env_then_the_clock(monkeypatch):
    assert graph.today("2001-01-01") == "2001-01-01"
    assert graph.today() == NOW
    monkeypatch.delenv("OKF_TODAY")
    before = datetime.date.today().isoformat()
    assert before <= graph.today() <= datetime.date.today().isoformat()


# --- scan_bundle ---------------------------------------------------------------


def scan(root, thresholds="/nonexistent.yml"):
    """Rows as (path under root, line, category, evidence, certainty)."""
    rows = []

    def emit(path, line, category, evidence, certainty):
        rel = path.removeprefix(str(root) + "/")
        rows.append((rel, line, category, evidence, certainty))

    graph.scan_bundle(str(root), emit, thresholds)
    return rows


def orphan(name):
    return (name, 1, "memory-orphan", graph.L_ORPHAN, "HIGH")


def dangling(index, line, target):
    evidence = f"{graph.L_DANGLING}: {target}"
    return (index, line, "memory-dangling-index", evidence, "HIGH")


def test_a_missing_root_reports_nothing(tmp_path):
    assert scan(tmp_path / "none") == []
    graph.scan_bundle("", pytest.fail, SHIPPED)


def test_a_healthy_nested_bundle_is_clean(tmp_path):
    files = {
        "MEMORY.md": "- [A](a.md)\n- [Topics](index-t.md)\n- [S](sub/index.md)\n",
        "index-t.md": "- [B](b.md)\n",
        "a.md": concept(),
        "b.md": concept(),
        "log.md": "# Log\n",
        "notes.txt": "not markdown",
        "sub/index.md": "- [C](c.md)\n- [Self](index.md)\n",
        "sub/c.md": concept(),
        "sub/log.md": "# Log\n",
        # No index.md, so this directory has not adopted routing.
        "loose/d.md": concept(),
        ".hidden/e.md": concept(),
    }
    assert scan(write_bundle(tmp_path, files)) == []


def test_orphans_and_dangling_lines_at_both_levels(tmp_path):
    files = {
        "MEMORY.md": "# M\n- [Gone](gone.md)\n- [S](sub/index.md)\n",
        "a.md": concept(),
        "sub/index.md": "# S\n\n- [Lost](lost.md)\n",
        "sub/b.md": concept(),
    }
    assert scan(write_bundle(tmp_path, files)) == [
        dangling("MEMORY.md", 2, "gone.md"),
        orphan("a.md"),
        dangling("sub/index.md", 3, "lost.md"),
        orphan("sub/b.md"),
    ]


def test_every_directory_depth_is_walked(tmp_path):
    files = {
        "MEMORY.md": "# M\n",
        "a/index.md": "# A\n",
        "a/one.md": concept(),
        "a/b/index.md": "- [Lost](lost.md)\n- [Old](old.md)\n",
        "a/b/two.md": concept(),
        "a/b/old.md": "---\nstatus: deprecated\n---\n",
        # x/ and x/y/ have no index.md: neither is judged, but x/y/z/ is.
        "x/skip.md": concept(),
        "x/y/skip.md": "---\nstatus: deprecated\n---\n",
        "x/y/z/index.md": "# Z\n",
        "x/y/z/deep.md": concept(),
        "a/.hidden/index.md": "# H\n",
        "a/.hidden/h.md": concept(),
    }
    root = write_bundle(tmp_path / "b", files)
    outside = {"index.md": "# O\n", "leak.md": concept()}
    (root / "a/b/ln").symlink_to(write_bundle(tmp_path / "out", outside))
    assert scan(root) == [
        orphan("a/one.md"),
        dangling("a/b/index.md", 1, "lost.md"),
        orphan("a/b/two.md"),
        orphan("x/y/z/deep.md"),
        ("a/b/old.md", 1, "memory-stale", graph.L_STALE_DEPRECATED, "MEDIUM"),
    ]


@pytest.mark.parametrize("char", ["\n", "\t"])
def test_a_name_no_row_can_carry_is_skipped(tmp_path, char):
    files = {
        "MEMORY.md": "# M\n",
        f"x{char}.md": concept(),
        "a/index.md": "# A\n",
        f"a/x{char}.md": concept(),
        f"a/y{char}z/index.md": "# Z\n",
        f"a/y{char}z/c.md": concept(),
    }
    assert scan(write_bundle(tmp_path, files)) == []


def test_a_subdirectory_index_reports_a_missing_sub_index(tmp_path):
    lines = [
        "- [B](b/index.md) [Gone](gone/index.md)",
        "- [Again](./gone/index.md)",
        # Up to an index that exists, down from the bundle root, and itself.
        "- [Top](../index.md) [Abs](/a/b/index.md) [Self](index.md)",
        # From the bundle root these exist under a/ only, and the reverse.
        "- [Abs](/b/index.md) [Rel](a/b/index.md)",
        # Out of the bundle, and through a symlink, whatever sits there.
        "- [Out](../../b/a/b/index.md) [Ln](ln/index.md)",
        "- [U](https://x.test/s/index.md)",
    ]
    files = {
        "index.md": "- [A](a/index.md)\n",
        "a/index.md": "\n".join(lines) + "\n",
        "a/b/index.md": "- [Up](../c/index.md)\n- [A](../index.md)\n",
    }
    root = write_bundle(tmp_path / "b", files)
    (root / "a/ln").symlink_to(root / "a/b")

    def missing(index, line, target):
        evidence = f"{graph.L_DANGLING_SUB}: {target}"
        return (index, line, "memory-dangling-index", evidence, "HIGH")

    assert scan(root) == [
        missing("a/index.md", 5, "../../b/a/b/index.md"),
        missing("a/index.md", 4, "/b/index.md"),
        missing("a/index.md", 4, "a/b/index.md"),
        missing("a/index.md", 1, "gone/index.md"),
        missing("a/index.md", 5, "ln/index.md"),
        missing("a/b/index.md", 1, "../c/index.md"),
    ]


def test_a_bundle_without_an_index_has_no_orphans(tmp_path):
    assert scan(write_bundle(tmp_path, {"a.md": concept()})) == []


def test_multi_index_counts_indexes_not_mentions(tmp_path):
    files = {
        "MEMORY.md": "- [A](a.md)\n- [A](a.md)\n- [B](b.md)\n",
        "index-t.md": "- [B](b.md)\n",
        "a.md": concept(),
        "b.md": concept(),
    }
    evidence = f"{graph.L_MULTI}: MEMORY.md, index-t.md"
    assert scan(write_bundle(tmp_path, files)) == [
        ("b.md", 1, "memory-multi-index", evidence, "HIGH")
    ]


@pytest.mark.parametrize("symlinked", [False, True])
def test_a_sub_index_that_will_not_be_walked_is_dangling(tmp_path, symlinked):
    root = write_bundle(tmp_path / "b", {"MEMORY.md": "- [S](sub/index.md)\n"})
    (root / "sub").mkdir()
    if symlinked:
        (tmp_path / "real.md").write_text("- [Lost](lost.md)\n")
        (root / "sub/index.md").symlink_to(tmp_path / "real.md")
    ((path, line, category, evidence, _),) = scan(root)
    assert (path, line, category) == ("MEMORY.md", 1, "memory-dangling-index")
    assert evidence.endswith("does not exist: sub/index.md")


@pytest.mark.parametrize(
    ("target", "missing"),
    [
        ("a/b/index.md", False),
        ("a/../a/./b//index.md", False),
        ("a/index.md", True),
        ("a/b", True),
        # Out of the bundle, though the path leads back to a real file.
        ("../root/a/b/index.md", True),
        ("a/../../root/a/b/index.md", True),
        # Through a symlinked directory, though it points inside the bundle.
        ("ln/b/index.md", True),
        ("ln/../a/b/index.md", True),
        ("a/b/ln.md", True),
    ],
)
def test_sub_index_missing(tmp_path, target, missing):
    root = tmp_path / "root"
    (root / "a/b").mkdir(parents=True)
    (root / "a/b/index.md").write_text("# B\n")
    (root / "ln").symlink_to(root / "a")
    (root / "a/b/ln.md").symlink_to(root / "a/b/index.md")
    assert graph.sub_index_missing(str(root), target) is missing


def test_symlinks_are_never_followed(tmp_path):
    secret = "---\nstatus: deprecated\n---\n"
    outside = write_bundle(tmp_path / "out", {"x.md": secret, "index.md": "# I\n"})
    root = write_bundle(tmp_path / "b", {"MEMORY.md": "# M\n", "sub/index.md": "# S\n"})
    (root / "leak.md").symlink_to(outside / "x.md")
    (root / "sub/leak.md").symlink_to(outside / "x.md")
    (root / "linkdir").symlink_to(outside)
    assert scan(root) == []


@pytest.mark.parametrize(
    ("frontmatter", "evidence"),
    [
        ("status: deprecated", graph.L_STALE_DEPRECATED),
        ("metadata:\n  status: deprecated", graph.L_STALE_DEPRECATED),
        ("stale_after: 2026-06-14", f"{graph.L_STALE_DATE} (2026-06-14)"),
        (
            "stale_after: 2026-06-14\nstale_check: the pin",
            f"{graph.L_STALE_DATE} (2026-06-14): the pin",
        ),
        # Stale from the day AFTER the date.
        ("stale_after: 2026-06-15", None),
        ("stale_after: June 2020", None),
        ("status: stable", None),
    ],
)
@pytest.mark.parametrize("where", ["a.md", "sub/a.md"])
def test_staleness(tmp_path, where, frontmatter, evidence):
    files = {
        where: f"---\ntype: reference\n{frontmatter}\n---\n",
        "sub/index.md": "- [A](a.md)\n" if where == "sub/a.md" else "# S\n",
    }
    expected = [(where, 1, "memory-stale", evidence, "MEDIUM")] if evidence else []
    assert scan(write_bundle(tmp_path, files)) == expected


@pytest.mark.parametrize(
    ("type_", "body", "missing"),
    [
        ("feedback", "**Why:** x **How to apply:** y", None),
        ("feedback", "**Why:** x", "**How to apply:**"),
        ("feedback", "x", "**Why:**, **How to apply:**"),
        ("reference", "x", None),
    ],
)
def test_required_body_sections(tmp_path, type_, body, missing):
    root = write_bundle(tmp_path, {"a.md": concept(body, type_)})
    evidence = f"{graph.L_MISSING_WHY}: {missing}"
    expected = [("a.md", 1, "memory-missing-why", evidence, "MEDIUM")]
    assert scan(root, SHIPPED) == (expected if missing else [])


def test_a_configured_index_name_routes_the_bundle(tmp_path, monkeypatch):
    files = {"notes[1].md": "- [A](a.md)\n", "a.md": concept(), "b.md": concept()}
    root = write_bundle(tmp_path, files)
    monkeypatch.setenv("OKF_INDEX_NAMES", "notes[1].md")
    assert scan(root) == [orphan("b.md")]


def test_a_sub_index_line_number_counts_newlines_only(tmp_path):
    root = write_bundle(tmp_path, {"sub/index.md": "a\x0cb\n- [Gone](gone.md)\n"})
    assert scan(root) == [dangling("sub/index.md", 2, "gone.md")]
