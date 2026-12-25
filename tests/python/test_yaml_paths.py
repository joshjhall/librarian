"""Unit tests for check-repo-baseline/yaml_paths.py (#1592, #1746).

tests/validate-repo-baseline-ci-hook-rules.sh compares this reader with its bash twin.
"""

from __future__ import annotations

import pytest
from conftest import load_tool

yaml_paths = load_tool("plugins/review-audit/skills/check-repo-baseline/yaml_paths.py")


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        ("", []),
        ("a:\n  b: 1", [(1, "a", ""), (2, "a/b", "1")]),
        ("---\n\na: 1", [(3, "a", "1")]),
        ("a:\n  b: 1\nc: 2", [(1, "a", ""), (2, "a/b", "1"), (3, "c", "2")]),
        # A list may sit at its key's own indent.
        (
            "a:\n- run: x\n- run: y",
            [(1, "a", ""), (2, "a/0/run", "x"), (3, "a/1/run", "y")],
        ),
        ("a:\n  - x\n  - y", [(1, "a", ""), (2, "a/0", "x"), (3, "a/1", "y")]),
        # A block scalar's lines are text, even when they look like keys.
        (
            "run: |\n  a\n  b: c\nnext: 1",
            [(1, "run", ""), (2, "run", "a"), (3, "run", "b: c"), (4, "next", "1")],
        ),
        # YAML folds a value that runs over its line, quoted or not ...
        ("a: x\n  y\n  z\nb: 1", [(1, "a", "x y z"), (4, "b", "1")]),
        ("a: 'x\n  y'", [(1, "a", "x y")]),
        ("a: [x,\n  y]", [(1, "a", "[x, y]")]),
        ("a:\n  x\n  y", [(1, "a", ""), (2, "a", "x y")]),
        # ... and a `>` scalar, but not over a blank or a deeper line.
        (
            "a: >-\n  x\n  y\n\n  z\n    deep\n  w\n  v",
            [
                (1, "a", ""),
                (2, "a", "x y"),
                (5, "a", "z"),
                (6, "a", "deep"),
                (7, "a", "w v"),
            ],
        ),
        (
            "a: >\n  x\nb: |\n  y\n  z",
            [(1, "a", ""), (2, "a", "x"), (3, "b", ""), (4, "b", "y"), (5, "b", "z")],
        ),
        ("a: &anchor 1", [(1, "a", "1")]),
        ("a: 'x'\nb: \"y\"", [(1, "a", "x"), (2, "b", "y")]),
        # A slash in a key would read as another path level.
        ('"a/b": 1', [(1, "a_b", "1")]),
        ("skip: [{run: x}]", [(1, "skip", "[{run: x}]")]),
        ("- - x", [(1, "0/0", "x")]),
        # A key may hold a colon; the one before a space or the end closes it.
        ("lint:md:\n  run: a:b: c", [(1, "lint:md", ""), (2, "lint:md/run", "a:b: c")]),
        ("url: http://h:80/x", [(1, "url", "http://h:80/x")]),
        # A trailing backslash takes the next line in.
        (
            "run: |\n  x \\\n    -y \\\n  z\n  w",
            [(1, "run", ""), (2, "run", "x -y z"), (5, "run", "w")],
        ),
        ("a: x \\\nb: y", [(1, "a", "x \\"), (2, "b", "y")]),
        # Only a leading `&name` is an anchor.
        ("a: x\n  && y 2>&1", [(1, "a", "x && y 2>&1")]),
    ],
)
def test_flatten(text, expected):
    assert yaml_paths.flatten(text.splitlines()) == expected


def test_a_long_key_is_cut():
    ((_, path, _),) = yaml_paths.flatten(["k" * 1500 + ": x"])
    assert path == "k" * yaml_paths.MAX_KEY


def test_flatten_bounds_the_lines_one_command_spans():
    found = yaml_paths.flatten(["run: |", *["  x \\"] * (yaml_paths.MAX_JOINED + 2)])
    assert [number for number, _, _ in found] == [1, 2, yaml_paths.MAX_JOINED + 3]


def test_flatten_bounds_the_path_a_deep_file_builds():
    deep = [" " * i + "k" * 150 + ":" for i in range(1000)]
    assert (
        max(len(path) for _, path, _ in yaml_paths.flatten(deep)) == yaml_paths.MAX_PATH
    )
    nested = [" " * (2 * i) + "-" for i in range(600)]
    assert (
        max(len(path) for _, path, _ in yaml_paths.flatten(nested))
        == yaml_paths.MAX_PATH
    )


def test_flatten_bounds_a_line_and_a_joined_command():
    long = "x" * yaml_paths.MAX_LINE
    assert (
        len(yaml_paths.flatten(["k: |", "  " + long])[1][2]) == yaml_paths.MAX_LINE - 2
    )
    joined = yaml_paths.flatten(["k: |", f"  {long[:1500]} \\", f"  {long[:1500]}"])
    assert len(joined[1][2]) == yaml_paths.MAX_LINE


def test_flatten_bounds_the_levels_one_line_opens():
    ((_, path, value),) = yaml_paths.flatten(["- " * 5000 + "x"])
    assert path.count("/") == yaml_paths.MAX_DASHES - 1
    assert value.startswith("- ")


@pytest.mark.parametrize(
    ("text", "size", "expected"),
    [
        ("abc", 5, "abc"),
        ("abcdef", 5, "abcde"),
        ("ééé", 4, "éé"),
        ("ééé", 5, "éé\udcc3"),  # the half character stays, as a raw byte
        ("\udce9" * 4, 3, "\udce9" * 3),  # so does a byte that is not UTF-8
    ],
)
def test_cut_counts_bytes(text, size, expected):
    assert yaml_paths.cut(text, size) == expected
