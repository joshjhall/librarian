"""Unit tests for plugins/review-audit/skills/okf-migrate/move_links.py (#1743).

What one link becomes when a concept moves. test_moves.py covers the whole move.
"""

from __future__ import annotations

import pytest
from conftest import load_tool
from okf_helpers import SKILLS, write_bundle

move_links = load_tool(f"{SKILLS}/okf-migrate/move_links.py")


@pytest.mark.parametrize(
    ("target", "here", "expected"),
    [
        ("t.md", "MEMORY.md", "g/t.md"),
        ("./t.md", "MEMORY.md", "g/t.md"),
        ("/t.md", "sub/x.md", "/g/t.md"),
        ("../t.md", "sub/x.md", "../g/t.md"),
        ("t.md", "sub/x.md", ""),
        ("other.md", "MEMORY.md", ""),
        ("https://x.test/t.md", "MEMORY.md", ""),
        ("t.png", "MEMORY.md", ""),
        # The referring file moves too, so the link is relative to its landing spot.
        ("t.md", "mate.md", "t.md"),
        ("t.md", "far.md", "../g/t.md"),
        # A section link follows its file and keeps the suffix.
        ("t.md#x", "MEMORY.md", "g/t.md#x"),
        ("/t.md#x", "sub/x.md", "/g/t.md#x"),
        ("../t.md#x", "sub/x.md", "../g/t.md#x"),
        ("t.md#x", "mate.md", "t.md#x"),
        ("t.md#", "MEMORY.md", "g/t.md#"),
        # So does a titled one.
        ('t.md "T"', "MEMORY.md", 'g/t.md "T"'),
        ("/t.md#x 'T'", "sub/x.md", "/g/t.md#x 'T'"),
        ("other.md#x", "MEMORY.md", ""),
        ("https://x.test/t.md#x", "MEMORY.md", ""),
    ],
)
def test_rewritten_target(tmp_path, target, here, expected):
    mapping = {"t.md": "g/t.md", "mate.md": "g/mate.md", "far.md": "h/far.md"}
    assert move_links.rewritten_target(target, here, mapping, str(tmp_path)) == expected


@pytest.mark.parametrize(
    ("target", "here", "expected"),
    [
        ("s.md", "t.md", "../s.md"),
        ("./s.md#x", "t.md", "../s.md#x"),
        ("pic.png", "t.md", "../pic.png"),
        ("run.py#L3", "t.md", "../run.py#L3"),
        ("docs/", "t.md", "../docs/"),
        ("docs", "t.md", "../docs"),
        ("golem", "t.md", "."),
        ("golem/", "t.md", "./"),
        ("golem/z.md", "t.md", "z.md"),
        # The bundle root itself.
        (".", "t.md", ".."),
        ("./", "t.md", "../"),
        ("..", "docs/u.md", "."),
        ("../", "docs/u.md", "./"),
        ('s.md "T"', "t.md", '../s.md "T"'),
        ('docs/ "T"', "t.md", '../docs/ "T"'),
        ("../s.md", "docs/u.md", "s.md"),
        ("d.md", "docs/u.md", "docs/d.md"),
        # Above the bundle, whatever directory the tool runs in.
        ("../outside.md", "t.md", "../../outside.md"),
        # Unchanged: rooted, absent, not a path, or read from a file that stays.
        ("/s.md", "t.md", ""),
        ("/s.md#x", "t.md", ""),
        ("absent.md", "t.md", ""),
        ("#x", "t.md", ""),
        ("https://x.test/s.md", "t.md", ""),
        ("s.md", "s2.md", ""),
    ],
)
def test_a_moving_files_link_to_a_file_that_stays(
    tmp_path, monkeypatch, target, here, expected
):
    names = ["s.md", "t.md", "pic.png", "run.py", "docs/d.md", "docs/u.md"]
    root = write_bundle(tmp_path / "b", dict.fromkeys([*names, "golem/z.md"], "x"))
    (tmp_path / "outside.md").write_text("x")
    monkeypatch.chdir("/")
    mapping = {"t.md": "golem/t.md", "docs/u.md": "u.md"}
    assert move_links.rewritten_target(target, here, mapping, str(root)) == expected


@pytest.mark.parametrize(
    ("target", "parts"),
    [
        ("t.md", ("t.md", "")),
        ("t.md#x", ("t.md", "#x")),
        ("a#b.md", ("a#b.md", "")),
        ("a#b.md#x", ("a#b.md", "#x")),
        ("t.md#x.md", ("t.md", "#x.md")),
        ("run.py#L3", ("run.py", "#L3")),
        ("#x", ("", "#x")),
        ("p.png", ("p.png", "")),
        ('t.md "T"', ("t.md", ' "T"')),
        ("t.md#x \t'T'", ("t.md", "#x \t'T'")),
        ('p.png "see a.md#x"', ("p.png", ' "see a.md#x"')),
        ("a b.md", ("a b.md", "")),
    ],
)
def test_split_target(target, parts):
    assert move_links.split_target(target) == parts


@pytest.mark.parametrize(
    ("line", "targets"),
    [
        ('[a](t.md "x (y)") [b](u.md)', ['t.md "x (y)"', "u.md"]),
        ("[a](t.md\t'(x)' ) b)", ["t.md\t'(x)' "]),
        # The other kind of quote, and an escaped one, do not close the title.
        ('[a](t.md "it\'s (x)")', ['t.md "it\'s (x)"']),
        (r'[a](t.md "q \" (x) \\") b")', [r't.md "q \" (x) \\"']),
        # No whole title before the `)`, so the link ends at the first `)`.
        ('[a](t.md "x) [b](u.md)', ['t.md "x', "u.md"]),
        ('[a](t.md "x) [b](u.md "y")', ['t.md "x', 'u.md "y"']),
        ('[a](t.md "x (y)" z)', ['t.md "x (y']),
        ('[a](t.md "x)\\', ['t.md "x']),
        # The quote stands after the link, not in it.
        ('[a](t.md) (see "x (y)")', ["t.md"]),
        ('[a](t"x(y)")', ['t"x(y']),
        ("[a]() [b](u.md)", ["u.md"]),
    ],
)
def test_link_re_reads_a_quoted_title_whole(line, targets):
    assert [m.group(2) for m in move_links.LINK_RE.finditer(line)] == targets


@pytest.mark.parametrize(
    ("line", "here", "expected"),
    [
        ("- [T](t.md) — hook", "MEMORY.md", "- [T](t.md) — hook"),
        # Another concept, moving or not, keeps only its label.
        ("[A](a.md) and [T](/t.md)", "MEMORY.md", "A and [T](t.md)"),
        ("[S](s.md) [T]( t.md )", "MEMORY.md", "S [T](t.md)"),
        ("[T](t.md) [T2](./t.md) [U](u.md)", "MEMORY.md", "[T](t.md) [T2](t.md) U"),
        ("[S](s.md#part) [](u.md) [T](t.md)", "MEMORY.md", "S  [T](t.md)"),
        ("[T](t.md) see [more](t.md#x)", "MEMORY.md", "[T](t.md) see [more](t.md#x)"),
        ("[T](/t.md) [more](/t.md#x)", "MEMORY.md", "[T](t.md) [more](t.md#x)"),
        ("[T](../t.md) [more](../t.md#x)", "sub/index.md", "[T](t.md) [more](t.md#x)"),
        # A title is kept on the concept's own link and dropped with another's target.
        ('[T](/t.md "T") [S](s.md "S")', "MEMORY.md", '[T](t.md "T") S'),
        ('[T](t.md) `[S](s.md "S")`', "MEMORY.md", '[T](t.md) `[S](s.md "S")`'),
        # Whatever the title holds (#1762).
        ('[T](t.md) [S](s.md "x (y)") h', "MEMORY.md", "[T](t.md) S h"),
        ('[T](/t.md "x (y)") h', "MEMORY.md", '[T](t.md "x (y)") h'),
        # The concept's own link is rewritten even in a code span, so the entry
        # always names it.
        ("see `[T](/t.md)` [S](s.md)", "MEMORY.md", "see `[T](t.md)` S"),
        # Another concept's code sample stays as written; a backticked label is a link.
        ("[T](t.md) `[S](s.md)` [S](s.md)", "MEMORY.md", "[T](t.md) `[S](s.md)` S"),
        ("[`S`](s.md) a ` [S](s.md) [T](t.md)", "MEMORY.md", "`S` a ` S [T](t.md)"),
        # A span closes at a run of the SAME length, whatever other runs it holds.
        ("[T](t.md) ``[S](s.md)`` b", "MEMORY.md", "[T](t.md) ``[S](s.md)`` b"),
        ("`` ` [S](s.md) `` [T](t.md)", "MEMORY.md", "`` ` [S](s.md) `` [T](t.md)"),
        ("[T](t.md) `` a ` [S](s.md) `", "MEMORY.md", "[T](t.md) `` a ` [S](s.md) `"),
        ("[T](t.md) `` a ` [S](s.md) b", "MEMORY.md", "[T](t.md) `` a ` S b"),
        ("[T](t.md) `a [S`](s.md) b", "MEMORY.md", "[T](t.md) `a S` b"),
        # Same filename, different concept.
        ("[X](t.md) [T](../t.md)", "sub/index.md", "X [T](t.md)"),
        # Not a concept link.
        (
            "[W](https://x.test/a.md) [P](p.png) [T](t.md)",
            "MEMORY.md",
            "[W](https://x.test/a.md) [P](p.png) [T](t.md)",
        ),
        ("(t.md) [T](t.md)", "MEMORY.md", "(t.md) [T](t.md)"),
    ],
)
def test_entry_line(line, here, expected):
    mapping = {"a.md": "ops/a.md", "t.md": "g/t.md", "u.md": "g/u.md"}
    assert move_links.entry_line(line, here, "g/t.md", mapping, "/none") == expected


@pytest.mark.parametrize(
    ("link", "here", "expected"),
    [
        ("[d](docs/)", "MEMORY.md", "[d](../docs/)"),
        ("[up](..)", "MEMORY.md", "[up](../..)"),
        ("[g](g/)", "MEMORY.md", "[g](./)"),
        ('[p]( pic.png#v "P" )', "MEMORY.md", '[p](../pic.png#v "P")'),
        ("[d](./)", "docs/index.md", "[d](../docs/)"),
        # From an index already in the destination nothing moves.
        ("[p](../pic.png)", "g/index-extra.md", "[p](../pic.png)"),
        # Kept: rooted, missing, a section of this page, a URL, a code sample.
        ("[r](/pic.png)", "MEMORY.md", "[r](/pic.png)"),
        ("[n](no.png)", "MEMORY.md", "[n](no.png)"),
        ("[h](#h)", "MEMORY.md", "[h](#h)"),
        ("[w](https://x.test/)", "MEMORY.md", "[w](https://x.test/)"),
        ("`[d](docs/)`", "MEMORY.md", "`[d](docs/)`"),
    ],
)
def test_entry_line_recomputes_a_link_to_a_file_that_is_no_concept(
    tmp_path, link, here, expected
):
    root = write_bundle(tmp_path, {"docs/k.md": "k", "pic.png": "p", "g/z.md": "z"})
    mapping = {"t.md": "g/t.md"}
    line = "[T](/t.md) " + link
    got = move_links.entry_line(line, here, "g/t.md", mapping, str(root))
    assert got == "[T](t.md) " + expected


@pytest.mark.parametrize(
    ("link", "here", "claim"),
    [
        ('[T](t.md "T")', "MEMORY.md", ("g/t.md", "a [T](t.md) b")),
        ("[T]( /t.md  'T' )", "sub/index.md", ("g/t.md", "a [T](/t.md) b")),
        ('[R](r.md "R")', "MEMORY.md", ("r2.md", "a [R](r.md) b")),
        ("[T](t.md)", "MEMORY.md", ("", "")),
        ('[T](t.md#x "T")', "MEMORY.md", ("", "")),
        # A `)` inside the title does not end the link.
        ('[T](t.md "T (old)")', "MEMORY.md", ("g/t.md", "a [T](t.md) b")),
        ('[T](t.md ")")', "MEMORY.md", ("g/t.md", "a [T](t.md) b")),
        ('[S](s.md "S")', "MEMORY.md", ("", "")),
        ('[P](p.png "P")', "MEMORY.md", ("", "")),
        # The destination index already holds the line.
        ('[T](../t.md "T")', "g/index.md", ("", "")),
        ('[R](r.md "R")', "index.md", ("", "")),
    ],
)
def test_titled_claim(link, here, claim):
    line = "a " + link + " b"
    match = move_links.LINK_RE.search(line)
    mapping = {"t.md": "g/t.md", "r.md": "r2.md"}
    assert move_links.titled_claim(line, match, here, mapping) == claim


@pytest.mark.parametrize(
    ("line", "here", "expected", "used"),
    [
        # Two movers with different destinations, the second in the rooted form.
        (
            "[A](a.md) [T](/t.md)",
            "MEMORY.md",
            "[A](ops/index.md) [T](g/index.md)",
            ["ops", "g"],
        ),
        # Two movers sharing one destination name it once in the plan's note.
        ("[T](t.md) [U](u.md)", "MEMORY.md", "[T](g/index.md) [U](g/index.md)", ["g"]),
        # From a nested index, beside the destination and inside it.
        ("[T](../t.md)", "sub/index.md", "[T](../g/index.md)", ["g"]),
        ("[T](/t.md)", "sub/index.md", "[T](../g/index.md)", ["g"]),
        ("[T](../t.md)", "g/index-extra.md", "[T](index.md)", ["g"]),
        ("[T](../t.md)", "g/index.md", "[T](t.md)", []),
        # A mover landing at the root has no sub-index, so it is named directly.
        ("[R](old/r.md) [T](t.md)", "MEMORY.md", "[R](r.md) [T](g/index.md)", ["g"]),
        ("[S](s.md) [W](https://x.test/t.md)", "MEMORY.md", None, []),
        # A section link names the concept itself: g/index.md has no such heading.
        ("[T](t.md) [m](t.md#x)", "MEMORY.md", "[T](g/index.md) [m](g/t.md#x)", ["g"]),
        ("[m](/t.md#x)", "sub/index.md", "[m](/g/t.md#x)", []),
        # So does a titled link.
        (
            '[T](t.md) [m](t.md "M")',
            "MEMORY.md",
            '[T](g/index.md) [m](g/t.md "M")',
            ["g"],
        ),
    ],
)
def test_follow_links_from_an_index(line, here, expected, used):
    mapping = {
        "a.md": "ops/a.md",
        "t.md": "g/t.md",
        "u.md": "g/u.md",
        "old/r.md": "r.md",
    }
    assert move_links.follow_links(line, here, mapping, {"ops", "g"}, "") == (
        expected or line,
        used,
    )


def test_a_code_sample_follows_only_a_concept_that_moves(tmp_path):
    root = write_bundle(tmp_path, {"s.md": "s", "t.md": "t", "u.md": "u"})
    mapping = {"t.md": "g/t.md", "u.md": "h/u.md"}
    line = "`[S](s.md)` [S](s.md) `[U](u.md)` `[U](u.md#x)`"
    assert move_links.follow_links(line, "t.md", mapping, set(), str(root)) == (
        "`[S](s.md)` [S](../s.md) `[U](../h/u.md)` `[U](../h/u.md#x)`",
        [],
    )


def test_follow_links_never_rewrites_a_link_twice():
    """The first rewrite spells the second link's original text."""
    mapping = {"a.md": "b/a.md", "b/a.md": "c/a.md"}
    line = "[x](a.md) [x](b/a.md)"
    assert move_links.follow_links(line, "body.md", mapping, set(), "") == (
        "[x](b/a.md) [x](c/a.md)",
        [],
    )
