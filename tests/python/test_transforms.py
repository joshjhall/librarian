"""Unit tests for plugins/review-audit/skills/okf-migrate/transforms.py (#1412).

The module promises two things: planning never writes, and each transform is
idempotent. Both are pinned here over a corpus. tests/validate-okf-migrate.sh
owns the CLI and the bash twin.
"""

from __future__ import annotations

import pytest
from conftest import load_tool
from okf_helpers import (
    SKILLS,
    concept,
    edit_fields,
    scrub_env,
    snapshot,
    write_bundle,
)

transforms = load_tool(f"{SKILLS}/okf-migrate/transforms.py")
migrate = load_tool(f"{SKILLS}/okf-migrate/migrate.py")

RULES = [
    ("frontmatter", "metadata.type", "$value"),
    ("dir", "feedback/*", "feedback"),
    ("file", "user-*.md", "user"),
]
KNOWN = ["user", "feedback"]


@pytest.fixture(autouse=True)
def clean_env(monkeypatch):
    scrub_env(monkeypatch)


# --- reading -------------------------------------------------------------------


@pytest.mark.parametrize(
    ("raw", "lines"),
    [
        (b"", []),
        (b"\n", [""]),
        (b"a\nb\n", ["a", "b"]),
        (b"a\nb", ["a", "b"]),
        (b"a\n\n", ["a", ""]),
        # Only \n separates lines, as in the bash twin's grep (#980).
        (b"a\r\nb\n", ["a\r", "b"]),
        (b"a\rb\n", ["a\rb"]),
        ("a\x0bb\x0cc\x1cd\u2028e\n".encode(), ["a\x0bb\x0cc\x1cd\u2028e"]),
        (b"\xff\n", ["\ufffd"]),
    ],
)
def test_read_lines(tmp_path, raw, lines):
    path = tmp_path / "f.md"
    path.write_bytes(raw)
    assert transforms.read_lines(str(path)) == lines


def test_read_lines_of_an_unreadable_path_is_empty(tmp_path):
    assert transforms.read_lines(str(tmp_path / "missing.md")) == []
    assert transforms.read_lines(str(tmp_path)) == []


# --- frontmatter ---------------------------------------------------------------


@pytest.mark.parametrize(
    ("lines", "span"),
    [
        ([], (-1, -1)),
        (["---", "a: b", "---", "x"], (0, 2)),
        (["---", "---"], (0, 1)),
        (["---\r", "a: b\r", "--- "], (0, 2)),
        (["---", "a: b"], (-1, -1)),
        (["", "---", "a: b", "---"], (-1, -1)),
        # The first closing delimiter ends the block, not a later rule.
        (["---", "a: b", "---", "text", "---"], (0, 2)),
    ],
)
def test_frontmatter_span(lines, span):
    assert transforms.frontmatter_span(lines) == span


@pytest.mark.parametrize(
    ("block", "keys"),
    [
        (["type: user"], {"type": "user"}),
        (["url: http://x/y"], {"url": "http://x/y"}),
        (
            ["metadata:", "  type: project", "name: n"],
            {"metadata": "", "metadata.type": "project", "name": "n"},
        ),
        (
            ["a:", "  b:", "    c: 1", "  d: 2"],
            {"a": "", "a.b": "", "a.b.c": "1", "a.d": "2"},
        ),
        # A key that has a value opens no block for what follows it.
        (["a: 1", "  b: 2"], {"a": "1", "b": "2"}),
        (["type: first", "type: second"], {"type": "first"}),
        (["# type: no", "", "- type: no", "no colon", "ok: 1"], {"ok": "1"}),
    ],
)
def test_frontmatter_keys(block, keys):
    lines = ["---", *block, "---", "body: not frontmatter"]
    assert transforms.frontmatter_keys(lines) == keys


def test_frontmatter_keys_without_a_block():
    assert transforms.frontmatter_keys(["type: user"]) == {}


@pytest.mark.parametrize(
    ("value", "bare"),
    [
        ('"x"', "x"),
        ("'x'", "x"),
        ("  x  ", "x"),
        ("\"x'", "\"x'"),
        ('"', '"'),
        ('""', ""),
        ("\"'x'\"", "'x'"),
        ("", ""),
    ],
)
def test_strip_quotes(value, bare):
    assert transforms.strip_quotes(value) == bare


# --- adopt-bundle --------------------------------------------------------------


def test_adopt_bundle_indexes_sorted_root_concepts_only(tmp_path):
    names = ["b.md", "a.md", "sub/nested.md"]
    root = write_bundle(tmp_path, {n: concept() for n in names})

    (edit,) = transforms.adopt_bundle(
        str(root), [str(root / n) for n in names], "0.2", "Notes"
    )

    assert (edit.transform, edit.kind) == ("adopt-bundle", "create")
    assert edit.path == str(root / "index.md")
    assert edit.new == (
        "---\nokf_version: 0.2\n---\n\n# Notes\n\n- [a](a.md)\n- [b](b.md)\n"
    )
    assert "index 2 root-level concept(s)" in edit.note


@pytest.mark.parametrize(
    "files",
    [
        {"index.md": "# Mine\n", "a.md": concept()},
        {"sub/nested.md": concept()},
        {},
    ],
    ids=["already-adopted", "nested-only", "empty"],
)
def test_adopt_bundle_plans_nothing(tmp_path, files):
    root = write_bundle(tmp_path, files)
    concepts = [str(root / n) for n in files if n != "index.md"]
    assert transforms.adopt_bundle(str(root), concepts, "0.2", "T") == []


# --- backfill-type: rules ------------------------------------------------------


@pytest.mark.parametrize(
    ("raw", "rules"),
    [
        ("dir:feedback/* = feedback", [("dir", "feedback/*", "feedback")]),
        ("  file : u-*.md=user ", [("file", "u-*.md", "user")]),
        ("frontmatter:a:b = c", [("frontmatter", "a:b", "c")]),
        ("no equals sign", []),
        ("nocolon = user", []),
        ("nocolon = a:b", []),
        ("", []),
    ],
)
def test_parse_type_rules(raw, rules):
    assert transforms.parse_type_rules([raw]) == rules


def test_a_malformed_rule_does_not_drop_its_siblings():
    got = transforms.parse_type_rules(["file:a = x", "junk", "file:b = y"])
    assert got == [("file", "a", "x"), ("file", "b", "y")]


@pytest.mark.parametrize(
    ("rel", "block", "rules", "inferred"),
    [
        (
            "a.md",
            ["m:", "  t: 'project'"],
            [("frontmatter", "m.t", "$value")],
            "project",
        ),
        ("a.md", ["kind: x"], [("frontmatter", "kind", "fixed")], "fixed"),
        ("a.md", ["kind: ''"], [("frontmatter", "kind", "fixed")], None),
        ("a.md", ["kind: x"], [("frontmatter", "other", "fixed")], None),
        ("a.md", ["k=v: x"], [("frontmatter", "k=v", "fixed")], None),
        ("fb/a.md", [], [("dir", "fb/*", "t")], "t"),
        ("fb/a.md", [], [("dir", "fb", "t")], "t"),
        ("fb/deep/a.md", [], [("dir", "fb/*", "t")], "t"),
        ("other/a.md", [], [("dir", "fb/*", "t")], None),
        # A root-level file has no directory for a dir rule to match.
        ("a.md", [], [("dir", "*", "t")], None),
        ("sub/user-x.md", [], [("file", "user-*.md", "t")], "t"),
        ("sub/user-x.md", [], [("file", "sub/*", "t")], None),
        ("a.md", [], [("nosuch", "*", "t")], None),
        ("a.md", [], [], None),
        ("fb/a.md", [], [("file", "a.md", "one"), ("dir", "fb", "two")], "one"),
        ("fb/a.md", [], [("dir", "fb", "two"), ("file", "a.md", "one")], "two"),
    ],
)
def test_infer_type(tmp_path, rel, block, rules, inferred):
    lines = ["---", *block, "---"]
    got = transforms.infer_type(str(tmp_path / rel), str(tmp_path), lines, rules)
    assert got == ([inferred] if inferred else [])


# --- backfill-type: edits ------------------------------------------------------


def backfill(root, names):
    return transforms.backfill_type(
        str(root), [str(root / n) for n in names], RULES, KNOWN
    )


def test_backfill_inserts_a_missing_type_after_the_opening_delimiter(tmp_path):
    root = write_bundle(tmp_path, {"user-a.md": "---\nname: a\n---\n"})
    (edit,), ambiguities = backfill(root, ["user-a.md"])
    assert (edit.kind, edit.line, edit.new) == ("insert-line", 2, "type: user")
    assert ambiguities == []


def test_backfill_replaces_an_empty_top_level_type_not_a_nested_one(tmp_path):
    text = '---\nmetadata:\n  type: project\ntype: ""\n---\n'
    root = write_bundle(tmp_path, {"a.md": text})
    (edit,), _ = backfill(root, ["a.md"])
    assert (edit.kind, edit.line) == ("replace-line", 4)
    assert (edit.old, edit.new) == ('type: ""', "type: project")


@pytest.mark.parametrize(
    "text",
    [concept(), "No frontmatter.\n", "---\nname: unterminated\n"],
    ids=["typed", "no-frontmatter", "unterminated"],
)
def test_backfill_leaves_a_file_alone(tmp_path, text):
    root = write_bundle(tmp_path, {"user-a.md": text})
    assert backfill(root, ["user-a.md"]) == ([], [])


def test_backfill_reports_an_unmatched_file_and_still_plans_the_rest(tmp_path):
    untyped = "---\nname: a\n---\n"
    root = write_bundle(tmp_path, {"user-a.md": untyped, "odd.md": untyped})
    edits, (ambiguity,) = backfill(root, ["user-a.md", "odd.md"])
    assert [e.path for e in edits] == [str(root / "user-a.md")]
    assert ambiguity.path == str(root / "odd.md")
    assert ambiguity.reason == "no inference rule matched"
    assert ambiguity.candidates == KNOWN


# --- wikilink-convert ----------------------------------------------------------


@pytest.mark.parametrize(
    ("target", "resolved"),
    [
        ("both", ("sub/both.md", True)),
        ("both.md", ("sub/both.md", True)),
        (" both ", ("sub/both.md", True)),
        ("top", ("top.md", True)),
        ("sub/both", ("sub/both.md", True)),
        ("never", ("never.md", False)),
        ("  ", ("", False)),
    ],
)
def test_resolve_target_prefers_the_sibling(tmp_path, target, resolved):
    names = ["both.md", "top.md", "sub/both.md", "sub/from.md"]
    root = write_bundle(tmp_path, dict.fromkeys(names, ""))
    got = transforms.resolve_target(target, str(root / "sub/from.md"), str(root))
    assert got == resolved


@pytest.mark.parametrize(
    ("form", "link"),
    [
        ("bundle_relative", "[L](/a/b.md)"),
        ("relative", "[L](./a/b.md)"),
        ("anything-else", "[L](/a/b.md)"),
    ],
)
def test_render_link(form, link):
    assert transforms.render_link("L", "a/b.md", form) == link


def convert(tmp_path, body, form="bundle_relative", unresolvable=True):
    """BODY's lines after convert_wikilinks, in a bundle that also has b.md."""
    root = write_bundle(tmp_path, {"a.md": body, "b.md": ""})
    path = str(root / "a.md")
    lines = transforms.read_lines(path)
    for edit in transforms.convert_wikilinks(str(root), [path], form, unresolvable):
        assert edit.old == lines[edit.line - 1]
        lines[edit.line - 1] = edit.new
    return "\n".join(lines)


@pytest.mark.parametrize(
    ("body", "converted"),
    [
        ("See [[b]].", "See [b](/b.md)."),
        ("[[b|a label]]", "[a label](/b.md)"),
        ("[[b|]]", "[b](/b.md)"),
        ("[[b]] and [[b]]", "[b](/b.md) and [b](/b.md)"),
        ("[[b]] then [[never]]", "[b](/b.md) then [never](/never.md)"),
        ("[[ ]] [[b]]", "[[ ]] [b](/b.md)"),
        ("[b](b.md) and [single]", "[b](b.md) and [single]"),
        ("```\n[[b]]\n```\n[[b]]", "```\n[[b]]\n```\n[b](/b.md)"),
        ("  ~~~\n[[b]]\n  ~~~\n[[b]]", "  ~~~\n[[b]]\n  ~~~\n[b](/b.md)"),
        ("```\n[[b]]", "```\n[[b]]"),
    ],
)
def test_convert_wikilinks(tmp_path, body, converted):
    assert convert(tmp_path, body) == converted


def test_convert_wikilinks_relative_form(tmp_path):
    assert convert(tmp_path, "[[b]]", form="relative") == "[b](./b.md)"


def test_convert_wikilinks_can_leave_unresolvable_targets(tmp_path):
    got = convert(tmp_path, "[[b]] [[never]]", unresolvable=False)
    assert got == "[b](/b.md) [[never]]"


# --- the contract: pure, deterministic, idempotent -----------------------------

CORPUS = {
    "conformant": {"index.md": "# I\n\n- [a](a.md)\n", "a.md": concept()},
    "nested-type": {"a.md": "---\nmetadata:\n  type: project\n---\n\nBody.\n"},
    "empty-type": {"user-a.md": "---\ntype:\nname: a\n---\n"},
    "directory-rule": {"feedback/a.md": "---\nname: a\n---\n", "b.md": concept()},
    "ambiguous": {"odd.md": "---\nname: odd\n---\n", "user-b.md": "---\nn: b\n---\n"},
    "links": {"a.md": concept("[[b]] [[b|lbl]] [[never]] [[ ]]"), "b.md": concept()},
    "fenced": {"a.md": concept("```\n[[b]]\n```\n[[b]]"), "b.md": concept()},
    "crlf": {"user-a.md": "---\r\nname: a\r\n---\r\n\r\n[[user-a]]\r\n"},
    "crlf-empty-type": {"user-a.md": "---\r\ntype:\r\nname: a\r\n---\r\n"},
    "no-final-newline": {"user-a.md": "---\nname: a\n---\n[[user-a]]"},
    "separators": {"user-a.md": "---\nname: a\n---\nx\x0c\u2028y [[user-a]]\n"},
    "all-at-once": {
        "user-a.md": "---\nname: a\n---\n\none\n[[sub/b]]\nthree\n",
        "sub/b.md": "---\nmetadata:\n  type: project\n---\n[[user-a]]\n",
    },
}


def plan_adopt(root):
    concepts, _ = migrate.collect_bundle(str(root))
    return transforms.adopt_bundle(str(root), concepts, "0.2", "T")


def plan_backfill(root):
    concepts, _ = migrate.collect_bundle(str(root))
    return transforms.backfill_type(str(root), concepts, RULES, KNOWN)[0]


def plan_wikilinks(root):
    _, every = migrate.collect_bundle(str(root))
    return transforms.convert_wikilinks(str(root), every, "bundle_relative", True)


PLANNERS = {
    "adopt-bundle": plan_adopt,
    "backfill-type": plan_backfill,
    "wikilink-convert": plan_wikilinks,
}


@pytest.mark.parametrize("bundle", CORPUS)
@pytest.mark.parametrize("transform", PLANNERS)
def test_transform_is_pure_deterministic_and_idempotent(tmp_path, transform, bundle):
    plan = PLANNERS[transform]
    root = write_bundle(tmp_path, CORPUS[bundle])
    before = snapshot(root)

    edits = plan(root)
    assert edit_fields(plan(root)) == edit_fields(edits)
    assert snapshot(root) == before, "planning wrote to the bundle"

    assert migrate.apply_edits(edits, {e.path for e in edits}, str(root)) == 0
    assert edit_fields(plan(root)) == [], "a second pass still finds work"
    assert (snapshot(root) != before) == bool(edits)


# The bundles each transform must leave alone. Every other one must get an edit, so
# an idempotence case cannot pass because the transform stopped planning anything.
IDLE = {
    "adopt-bundle": {"conformant"},
    "backfill-type": {"conformant", "links", "fenced"},
    "wikilink-convert": {
        "conformant",
        "nested-type",
        "empty-type",
        "directory-rule",
        "ambiguous",
        "crlf-empty-type",
    },
}


@pytest.mark.parametrize("bundle", CORPUS)
@pytest.mark.parametrize("transform", PLANNERS)
def test_transform_plans_an_edit_exactly_where_one_is_due(tmp_path, transform, bundle):
    edits = PLANNERS[transform](write_bundle(tmp_path, CORPUS[bundle]))
    assert bool(edits) == (bundle not in IDLE[transform])


@pytest.mark.parametrize(
    ("transform", "bundle", "expected"),
    [
        pytest.param(
            "backfill-type",
            "crlf",
            "---\r\ntype: user\r\nname: a\r\n---\r\n\r\n[[user-a]]\r\n",
            marks=pytest.mark.xfail(
                strict=True,
                raises=AssertionError,
                reason="#1727: the inserted line ends in a bare LF",
            ),
        ),
        pytest.param(
            "backfill-type",
            "crlf-empty-type",
            "---\r\ntype: user\r\nname: a\r\n---\r\n",
            marks=pytest.mark.xfail(
                strict=True,
                raises=AssertionError,
                reason="#1727: the replaced line ends in a bare LF",
            ),
        ),
        (
            "wikilink-convert",
            "crlf",
            "---\r\nname: a\r\n---\r\n\r\n[user-a](/user-a.md)\r\n",
        ),
        (
            "backfill-type",
            "no-final-newline",
            "---\ntype: user\nname: a\n---\n[[user-a]]\n",
        ),
        (
            "wikilink-convert",
            "no-final-newline",
            "---\nname: a\n---\n[user-a](/user-a.md)\n",
        ),
        (
            "backfill-type",
            "separators",
            "---\ntype: user\nname: a\n---\nx\x0c\u2028y [[user-a]]\n",
        ),
        (
            "wikilink-convert",
            "separators",
            "---\nname: a\n---\nx\x0c\u2028y [user-a](/user-a.md)\n",
        ),
    ],
)
def test_transform_output_bytes_for_odd_line_shapes(
    tmp_path, transform, bundle, expected
):
    root = write_bundle(tmp_path, CORPUS[bundle])
    edits = PLANNERS[transform](root)
    assert migrate.apply_edits(edits, {e.path for e in edits}, str(root)) == 0
    assert (root / "user-a.md").read_bytes() == expected.encode("utf-8")


@pytest.mark.xfail(
    strict=True,
    raises=AssertionError,
    reason="#1726: an empty target is kept as a rule",
)
def test_a_type_rule_with_no_target_is_skipped():
    """Kept, it writes `type: ` and plans the same edit again on every run."""
    assert transforms.parse_type_rules(["file:*.md ="]) == []
