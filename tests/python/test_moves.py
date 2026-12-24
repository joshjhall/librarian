"""Unit tests for plugins/review-audit/skills/okf-migrate/moves.py (#1412).

A move is only safe when every inbound link and the index pointer follow it, so
most cases here are about link rewriting. tests/okf-migrate/70-move-concept.sh
owns the bash twin and the parity between the two.
"""

from __future__ import annotations

import pytest
from conftest import load_tool
from okf_helpers import (
    INDEX_NAMES,
    SKILLS,
    concept,
    edit_fields,
    scrub_env,
    snapshot,
    write_bundle,
)

moves = load_tool(f"{SKILLS}/okf-migrate/moves.py")
migrate = load_tool(f"{SKILLS}/okf-migrate/migrate.py")

GOLEM_RULE = "index:index-golem.md = golem"


@pytest.fixture(autouse=True)
def clean_env(monkeypatch):
    scrub_env(monkeypatch)


def plan(root, raw_rules):
    """The whole move plan, assembled in build_plan's order."""
    top = str(root)
    concepts, every = migrate.collect_bundle(top)
    rules = moves.parse_taxonomy_rules(raw_rules)
    renames, mapping = moves.plan_moves(top, concepts, every, rules, INDEX_NAMES)
    indexes, claimed = moves.plan_directory_indexes(top, every, mapping, INDEX_NAMES)
    links = moves.rewrite_inbound_links(top, every, mapping, claimed, INDEX_NAMES)
    return indexes + links + renames


def move(root, *raw_rules):
    """Plan and apply RAW_RULES, returning the resulting tree as text."""
    edits = plan(root, raw_rules)
    assert migrate.apply_edits(edits, {e.path for e in edits}, str(root)) == 0
    return {name: raw.decode() for name, raw in snapshot(root).items()}


# --- rules ---------------------------------------------------------------------


@pytest.mark.parametrize(
    ("raw", "rules"),
    [
        ("index:index-g.md = golem", [("index", "index-g.md", "golem")]),
        (" file : g-*.md = /a/b/ ", [("file", "g-*.md", "a/b")]),
        ("dir:x/* = y", [("dir", "x/*", "y")]),
        ("file:x.md = /", []),
        ("file:x.md =", []),
        ("no equals", []),
        ("nocolon = a:b", []),
    ],
)
def test_parse_taxonomy_rules(raw, rules):
    assert moves.parse_taxonomy_rules([raw]) == rules


@pytest.mark.parametrize(
    ("rel", "rules", "directory"),
    [
        ("t.md", [("index", "index-g*.md", "g")], "g"),
        ("t.md", [("index", "other.md", "g")], ""),
        # EVERY naming index is a candidate, so rule order decides, not path order.
        ("t.md", [("index", "index-golem.md", "g"), ("index", "MEMORY.md", "m")], "g"),
        ("t.md", [("index", "MEMORY.md", "m"), ("index", "index-golem.md", "g")], "m"),
        ("unnamed.md", [("index", "*", "g")], ""),
        ("d/x.md", [("file", "x.md", "f")], "f"),
        ("d/x.md", [("file", "d/*", "f")], ""),
        ("d/x.md", [("dir", "d/*", "f")], "f"),
        ("d/x.md", [("dir", "d", "f")], "f"),
        ("x.md", [("dir", "*", "f")], ""),
        ("x.md", [("nosuch", "*", "f")], ""),
        ("x.md", [], ""),
    ],
)
def test_resolve_destination(rel, rules, directory):
    members = {"t.md": ["MEMORY.md", "index-golem.md"]}
    assert moves.resolve_destination(rel, rules, members) == directory


@pytest.mark.parametrize(
    ("base", "names", "expected"),
    [
        ("MEMORY.md", INDEX_NAMES, True),
        ("index-x.md", INDEX_NAMES, True),
        ("x.md", INDEX_NAMES, False),
        ("catalog.md", ["catalog.md"], True),
        # A configured name matches the file literally called that.
        ("notes[1].md", ["notes[1].md"], True),
        ("x.md", [], False),
    ],
)
def test_is_index_name(base, names, expected):
    assert moves.is_index_name(base, names) is expected


# --- who names what ------------------------------------------------------------


def test_index_members(tmp_path):
    files = {
        "MEMORY.md": (
            "- [A](a.md) [A again](a.md)\n- [B](/sub/b.md)\n"
            "- [Web](https://x.test/w.md) [Pic](p.png)\n"
            "```\n- [Sample](sample.md)\n```\n"
        ),
        "index-g.md": "- [A](./a.md)\n",
        "sub/index.md": "- [A](../a.md)\n- [B](b.md)\n",
        "body.md": "[Ignored](ignored.md)\n",
    }
    root = write_bundle(tmp_path, files)
    every = [str(root / n) for n in files]
    assert moves.index_members(str(root), every, INDEX_NAMES) == {
        "a.md": ["MEMORY.md", "index-g.md", "sub/index.md"],
        "sub/b.md": ["MEMORY.md", "sub/index.md"],
    }


# --- which files move ----------------------------------------------------------


def mapping_for(root, *raw_rules):
    concepts, every = migrate.collect_bundle(str(root))
    rules = moves.parse_taxonomy_rules(raw_rules)
    edits, mapping = moves.plan_moves(str(root), concepts, every, rules, INDEX_NAMES)
    assert {e.old: e.new for e in edits} == mapping
    assert all(e.path == str(root / e.old) and e.kind == "move" for e in edits)
    return mapping


def test_no_rules_means_no_moves(tmp_path):
    root = write_bundle(tmp_path, {"index-golem.md": "- [T](t.md)\n", "t.md": "x"})
    assert mapping_for(root) == {}


def test_only_matching_concepts_move_and_an_index_never_does(tmp_path):
    files = {
        # MEMORY.md is linked by the index, so it is a "member" of it.
        "index-golem.md": "- [T](t.md)\n- see [root](MEMORY.md)\n",
        "MEMORY.md": "# M\n",
        "t.md": "x",
        "other.md": "x",
    }
    root = write_bundle(tmp_path, files)
    assert mapping_for(root, GOLEM_RULE) == {"t.md": "golem/t.md"}


def test_a_file_already_in_place_does_not_move(tmp_path):
    root = write_bundle(tmp_path, {"g/a.md": "x"})
    assert mapping_for(root, "file:a.md = g") == {}


def test_a_collision_keeps_the_incumbent_and_the_first_arrival(tmp_path):
    names = ["g/a.md", "a.md", "x/b.md", "y/b.md"]
    root = write_bundle(tmp_path, dict.fromkeys(names, "x"))
    assert mapping_for(root, "file:*.md = g") == {"x/b.md": "g/b.md"}


@pytest.mark.parametrize("dangling", [False, True])
def test_a_symlink_at_the_destination_skips_that_move(tmp_path, dangling):
    """The link is not a concept, so only lexists can see it."""
    outside = tmp_path / "outside"
    if not dangling:
        outside.mkdir()
    root = write_bundle(tmp_path / "b", {"a.md": "x", "c.md": "x", "g/z.md": "z"})
    (root / "g/a.md").symlink_to(outside)

    move(root, "file:*.md = g")

    assert (root / "a.md").read_text() == "x"
    assert (root / "g/a.md").is_symlink()
    assert (root / "g/c.md").read_text() == "x", "the sibling still moves"
    assert dangling or list(outside.iterdir()) == []


# --- one link ------------------------------------------------------------------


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
    ],
)
def test_rewritten_target(target, here, expected):
    mapping = {"t.md": "g/t.md", "mate.md": "g/mate.md", "far.md": "h/far.md"}
    assert moves._rewritten_target(target, here, mapping) == expected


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
    assert moves._entry_line(line, here, "g/t.md", mapping) == expected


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
    ],
)
def test_follow_links_from_an_index(line, here, expected, used):
    mapping = {
        "a.md": "ops/a.md",
        "t.md": "g/t.md",
        "u.md": "g/u.md",
        "old/r.md": "r.md",
    }
    assert moves._follow_links(line, here, mapping, {"ops", "g"}) == (
        expected or line,
        used,
    )


def test_follow_links_never_rewrites_a_link_twice():
    """The first rewrite spells the second link's original text."""
    mapping = {"a.md": "b/a.md", "b/a.md": "c/a.md"}
    line = "[x](a.md) [x](b/a.md)"
    assert moves._follow_links(line, "body.md", mapping, set()) == (
        "[x](b/a.md) [x](c/a.md)",
        [],
    )


# --- links follow the move -----------------------------------------------------


def test_every_inbound_link_follows_in_the_form_it_was_written(tmp_path):
    root = write_bundle(
        tmp_path,
        {
            "t.md": "T\n",
            "a.md": "[1](t.md) [2](/t.md) [stay](b.md)\n",
            "b.md": "```\n[sample](t.md)\n```\n[live](t.md)\n",
            "sub/c.md": "[3](../t.md)\n",
        },
    )
    tree = move(root, "file:t.md = g")
    assert tree["a.md"] == "[1](g/t.md) [2](/g/t.md) [stay](b.md)\n"
    assert tree["b.md"] == "```\n[sample](t.md)\n```\n[live](g/t.md)\n"
    assert tree["sub/c.md"] == "[3](../g/t.md)\n"


def test_concepts_moving_together_keep_a_valid_relative_link(tmp_path):
    root = write_bundle(tmp_path, {"g-a.md": "[B](g-b.md)\n", "g-b.md": "b\n"})
    tree = move(root, "file:g-*.md = g")
    assert tree["g/g-a.md"] == "[B](g-b.md)\n"


def test_an_index_line_is_repointed_and_its_hook_moves_to_the_sub_index(tmp_path):
    files = {"index-golem.md": "# G\n\n- [T](t.md) — the hook\n", "t.md": concept()}
    tree = move(write_bundle(tmp_path, files), GOLEM_RULE)
    assert tree["index-golem.md"] == "# G\n\n- [T](golem/index.md) — the hook\n"
    assert tree["golem/index.md"] == "# golem\n\n- [T](t.md) — the hook\n"
    assert tree["golem/t.md"] == concept()
    assert "t.md" not in tree


def test_two_indexes_with_different_hooks_both_reach_the_sub_index(tmp_path):
    files = {
        "MEMORY.md": "- [T](t.md) — terse\n",
        "index-golem.md": "- [T](/t.md) — a longer hook\n",
        "t.md": "x\n",
    }
    tree = move(write_bundle(tmp_path, files), GOLEM_RULE)
    assert tree["MEMORY.md"] == "- [T](golem/index.md) — terse\n"
    assert tree["index-golem.md"] == "- [T](golem/index.md) — a longer hook\n"


def test_a_stationary_first_link_does_not_veto_the_repoint(tmp_path):
    line = "- [Web](https://x.test/w.md) see [Stay](stay.md) then [T](t.md)\n"
    root = write_bundle(tmp_path, {"MEMORY.md": line, "stay.md": "s", "t.md": "x"})
    tree = move(root, "file:t.md = g")
    assert tree["MEMORY.md"] == line.replace("(t.md)", "(g/index.md)")


def test_a_body_line_equal_to_an_index_line_still_names_the_concept(tmp_path):
    line = "- [T](t.md) — hook\n"
    files = {"index-golem.md": line, "body.md": line, "t.md": "x\n"}
    tree = move(write_bundle(tmp_path, files), GOLEM_RULE)
    assert tree["body.md"] == "- [T](golem/t.md) — hook\n"


def test_no_mapping_plans_no_link_or_index_edits(tmp_path):
    root = write_bundle(tmp_path, {"MEMORY.md": "[T](t.md)\n"})
    every = [str(root / "MEMORY.md")]
    assert moves.rewrite_inbound_links(str(root), every, {}) == []
    assert moves.plan_directory_indexes(str(root), every, {}) == ([], {})


# --- the directory index -------------------------------------------------------


def index_edits(root, mapping):
    _, every = migrate.collect_bundle(str(root))
    return moves.plan_directory_indexes(str(root), every, mapping, INDEX_NAMES)


def test_a_new_index_names_unclaimed_concepts_plainly(tmp_path):
    root = write_bundle(tmp_path, {"b.md": "x", "a.md": "x"})
    (edit,), claimed = index_edits(root, {"b.md": "g/b.md", "a.md": "g/a.md"})
    assert (edit.kind, edit.path) == ("create", str(root / "g/index.md"))
    assert edit.new == "# g\n\n- [a](a.md)\n- [b](b.md)\n"
    assert claimed == {}


def test_a_move_to_the_bundle_root_creates_no_index(tmp_path):
    root = write_bundle(tmp_path, {"sub/x.md": "x"})
    assert index_edits(root, {"sub/x.md": "x.md"}) == ([], {})


def test_only_a_live_index_line_claims_the_entry(tmp_path):
    files = {
        "aaa-body.md": "Prose about [T](t.md), which sorts first.\n",
        "index-golem.md": (
            "```\n- [Sample](t.md) — an example\n```\n"
            "- [Web](https://x.test/t.md)\n- [T](/t.md) — the real hook\n"
        ),
        "t.md": "x",
    }
    root = write_bundle(tmp_path, files)
    (edit,), claimed = index_edits(root, {"t.md": "golem/t.md"})
    assert claimed == {"golem/t.md": "- [T](t.md) — the real hook"}
    assert edit.new == "# golem\n\n- [T](t.md) — the real hook\n"


def test_arrivals_are_appended_to_an_existing_index_in_order(tmp_path):
    """Three arrivals, because separate appends only scramble from three up."""
    hooks = "".join(f"- [C{i}](c{i}.md) — hook {i}\n" for i in (1, 2, 3))
    files = {
        "index-golem.md": hooks,
        "golem/index.md": "# golem\n\n- [Zero](zero.md) — kept",
        "golem/zero.md": "z",
        **{f"c{i}.md": "x" for i in (1, 2, 3)},
    }
    tree = move(write_bundle(tmp_path, files), GOLEM_RULE)
    assert tree["golem/index.md"] == "# golem\n\n- [Zero](zero.md) — kept\n" + hooks


@pytest.mark.parametrize(
    ("existing", "appended"),
    [
        ("- [T](t.md) — already here\n", False),
        ("The file is called (t.md) by convention.\n", True),
        ("```\n- [T](t.md)\n```\n", True),
    ],
    ids=["real-link", "prose", "fenced"],
)
def test_only_a_real_link_suppresses_the_append(tmp_path, existing, appended):
    root = write_bundle(tmp_path, {"t.md": "x", "g/index.md": existing})
    edits, _ = index_edits(root, {"t.md": "g/t.md"})
    assert [e.new for e in edits] == (["- [t](t.md)"] if appended else [])


def test_a_symlinked_index_is_never_written_through(tmp_path):
    outside = tmp_path / "outside.md"
    outside.write_text("untouched\n")
    root = write_bundle(tmp_path / "b", {"t.md": "x\n", "g/z.md": "z\n"})
    (root / "g/index.md").symlink_to(outside)
    before = snapshot(root)

    edits = plan(root, ["file:t.md = g"])
    rc = migrate.apply_edits(edits, {e.path for e in edits}, str(root))

    assert rc == 2
    assert outside.read_text() == "untouched\n"
    assert snapshot(root) == before


# --- pure, deterministic, idempotent -------------------------------------------

CORPUS = {
    "by-index": (
        {
            "MEMORY.md": "- [G](index-golem.md)\n- [T](t.md) — root hook\n",
            "index-golem.md": "- [T](t.md) — hook\n- [U](/u.md)\n",
            "t.md": "[U](u.md)\n",
            "u.md": "[T](/t.md) [S](stay.md)\n",
            "stay.md": "[T](t.md)\n",
        },
        [GOLEM_RULE],
    ),
    "by-file": ({"g-a.md": "a", "sub/b.md": "[A](../g-a.md)\n"}, ["file:g-*.md = g"]),
    "by-dir": ({"old/a.md": "[B](b.md)\n", "old/b.md": "b"}, ["dir:old = new/deep"]),
    "existing-index": (
        {"t.md": "x", "g/index.md": "# g\n\n- [Z](z.md)", "g/z.md": "z"},
        ["file:t.md = g"],
    ),
    "collision": ({"x/b.md": "1", "y/b.md": "2"}, ["file:b.md = g"]),
}


@pytest.mark.parametrize("name", CORPUS)
def test_move_is_pure_deterministic_and_idempotent(tmp_path, name):
    files, rules = CORPUS[name]
    root = write_bundle(tmp_path, files)
    before = snapshot(root)

    edits = plan(root, rules)
    assert edits, "the fixture must give the transform work"
    assert edit_fields(plan(root, rules)) == edit_fields(edits)
    assert snapshot(root) == before, "planning wrote to the bundle"

    move(root, *rules)
    assert snapshot(root) != before
    assert edit_fields(plan(root, rules)) == [], "a second pass still finds work"


@pytest.mark.parametrize(
    ("rules", "landed"),
    [
        ([GOLEM_RULE, "file:*.md = core"], "golem/t.md"),
        (["index:index-golem.md = a/b", "file:*.md = core"], "a/b/t.md"),
        (["index:index-golem.md = ./golem", "file:*.md = core"], "golem/t.md"),
        # The generated golem/index.md names the concept, and matches this rule.
        (["index:index.md = core", GOLEM_RULE], "golem/t.md"),
        # Rule order still decides: an earlier match wins on both runs.
        (["file:t.md = core", GOLEM_RULE], "core/t.md"),
    ],
)
def test_an_index_rule_with_a_fallback_is_idempotent(tmp_path, rules, landed):
    """The move repoints the index line that the first rule matched on."""
    root = write_bundle(tmp_path, {"index-golem.md": "- [T](t.md)\n", "t.md": "x"})
    assert landed in move(root, *rules)
    assert edit_fields(plan(root, rules)) == []


@pytest.mark.parametrize(
    ("rules", "directory"),
    [
        ([("index", "index-golem.md", "golem"), ("file", "*", "core")], "golem"),
        # Reaching the concept through golem/index.md never moves it out of golem/.
        ([("index", "index-golem.md", "ops"), ("file", "*", "core")], "core"),
        ([("index", "index.md", "core")], ""),
        ([("index", "index.md", "golem"), ("file", "*", "core")], "golem"),
        # Another index naming it directly still routes it.
        ([("index", "MEMORY.md", "core")], "core"),
        ([("dir", "golem", "ops"), ("index", "index-golem.md", "golem")], "ops"),
    ],
)
def test_resolve_destination_of_a_placed_concept(rules, directory):
    members = {
        "golem/t.md": ["MEMORY.md", "golem/index.md"],
        "golem/index.md": ["index-golem.md"],
    }
    assert moves.resolve_destination("golem/t.md", rules, members) == directory


def test_a_concept_its_directory_index_does_not_name_is_not_held():
    """Sitting in golem/ is not the same as having been routed there."""
    members = {"golem/index.md": ["index-golem.md"], "golem/t.md": ["MEMORY.md"]}
    rules = [("index", "index-golem.md", "golem"), ("index", "MEMORY.md", "core")]
    assert moves.resolve_destination("golem/t.md", rules, members) == "core"


def test_an_unconfigured_directory_index_names_only_its_siblings(tmp_path):
    files = {
        "catalog.md": "- [G](golem/index.md)\n",
        "index.md": "- [R](r.md)\n",
        "golem/index.md": "- [T](t.md)\n- [R](../r.md)\n",
    }
    root = write_bundle(tmp_path, files)
    every = [str(root / n) for n in files]
    assert moves.index_members(str(root), every, ["catalog.md"]) == {
        "golem/index.md": ["catalog.md"],
        "golem/t.md": ["golem/index.md"],
    }


def test_a_nested_index_is_repointed_relative_to_itself(tmp_path):
    files = {"sub/index.md": "- [T](../t.md) — hook\n", "t.md": "x\n"}
    tree = move(write_bundle(tmp_path, files), "file:t.md = golem")
    assert tree["sub/index.md"] == "- [T](../golem/index.md) — hook\n"


@pytest.mark.parametrize("target", ["../t.md", "/t.md"])
def test_the_destination_index_lists_an_arrival_it_already_named_once(tmp_path, target):
    files = {"g/index.md": f"- [T]({target}) — hook\n", "t.md": "x\n"}
    tree = move(write_bundle(tmp_path, files), "file:t.md = g")
    landed = "/g/t.md" if target.startswith("/") else "t.md"
    assert tree["g/index.md"] == f"- [T]({landed}) — hook\n"


@pytest.mark.parametrize("target", ["./golem", "golem/.", "x/../golem"])
@pytest.mark.parametrize(
    ("index", "becomes"),
    [("sub/index.md", "../golem/index.md"), ("golem/index.md", "t.md")],
)
def test_a_redundant_spelling_of_the_target_changes_nothing(
    tmp_path, target, index, becomes
):
    files = {index: "- [T](../t.md) — hook\n", "t.md": "x\n"}
    root = write_bundle(tmp_path, files)
    tree = move(root, f"file:t.md = {target}")
    assert tree[index] == f"- [T]({becomes}) — hook\n"
    assert "- [T](t.md) — hook\n" in tree["golem/index.md"]
    assert mapping_for(root, f"file:t.md = {target}") == {}


def test_a_target_naming_the_bundle_root_moves_a_concept_up(tmp_path):
    root = write_bundle(tmp_path, {"sub/t.md": "x\n", "a.md": "[T](sub/t.md)\n"})
    assert mapping_for(root, "file:t.md = .") == {"sub/t.md": "t.md"}
    assert move(root, "file:t.md = .")["a.md"] == "[T](t.md)\n"


def test_every_mover_on_an_index_line_is_repointed(tmp_path):
    rules = ["file:a.md = ops", GOLEM_RULE, "file:*.md = core"]
    files = {
        "index-golem.md": "- [A](a.md) and [T](t.md) — h\n",
        "a.md": "a",
        "t.md": "t",
    }
    root = write_bundle(tmp_path, files)
    tree = move(root, *rules)
    assert tree["index-golem.md"] == "- [A](ops/index.md) and [T](golem/index.md) — h\n"
    assert {"ops/a.md", "golem/t.md"} <= set(tree)
    assert tree["ops/index.md"] == "# ops\n\n- [A](a.md) and T — h\n"
    assert tree["golem/index.md"] == "# golem\n\n- A and [T](t.md) — h\n"
    assert edit_fields(plan(root, rules)) == []


def test_co_movers_are_appended_to_an_existing_index_one_entry_each(tmp_path):
    files = {
        "MEMORY.md": "- [A](a.md) and [T](t.md) — h\n",
        "body.md": "[A](a.md)\n",
        "g/index.md": "# g\n\n- [Z](z.md)\n",
        "g/z.md": "z",
        "a.md": "a",
        "t.md": "t",
    }
    rules = ["file:a.md = g", "file:t.md = g"]
    root = write_bundle(tmp_path, files)
    tree = move(root, *rules)
    assert tree["g/index.md"] == (
        "# g\n\n- [Z](z.md)\n- [A](a.md) and T — h\n- A and [T](t.md) — h\n"
    )
    assert edit_fields(plan(root, rules)) == []


@pytest.mark.parametrize(
    ("name", "rules", "note"),
    [
        (
            "MEMORY.md",
            ["file:a.md = ops", "file:t.md = g"],
            "point at the §8 directory index for ops/, g/",
        ),
        ("MEMORY.md", ["file:?.md = g"], "point at the §8 directory index for g/"),
        ("body.md", ["file:?.md = g"], "follow moved concept(s) to their new path"),
    ],
)
def test_the_plan_note_names_each_sub_index_once(tmp_path, name, rules, note):
    files = {name: "- [A](a.md) and [T](t.md)\n", "a.md": "a", "t.md": "t"}
    root = write_bundle(tmp_path, files)
    (edit,) = [e for e in plan(root, rules) if e.kind == "replace-line"]
    assert edit.note == note
