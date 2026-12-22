"""Unit tests for ship-issue/py_line_kinds.py (#1560)."""

from __future__ import annotations

import pytest
from conftest import load_tool

pk = load_tool("plugins/workflow/skills/ship-issue/py_line_kinds.py")


def kinds(src: str, lang: str = "py") -> str:
    return "".join(pk.line_kinds(src.split("\n"), lang))


@pytest.mark.parametrize(
    ("src", "want"),
    [
        ("x = 1\n\n  # c\ny = 2", "knnk"),
        ('s = """\n  def f():\n"""\nx = 1', "kssk"),
        ("s = '''\n\"\"\"\n'''\nx = 1", "kssk"),
        ('x.count(\'"""\')\ny = 1', "kk"),
        ('s = """a\\"""\nb"""\ny = 1', "ksk"),
        ('s = ""\ny = 1', "kk"),
        ("s = 'a\\\nb'\ny = 1", "ksk"),
        ("s = 'it\\'s'\ny = 1", "kk"),
        ("x = [\n1,\n# (\n]\ny = 1", "kccck"),
        ("x = 1 + \\\n2\ny = 1", "kck"),
        ('x = \'(\'  # [ """\ny = 1', "kk"),
        ("if X:\r\n\r\n    x = 'a'\r", "knk"),
        ("x = 1 + \\\r\n2", "kc"),
    ],
)
def test_kinds(src: str, want: str) -> None:
    assert kinds(src) == want


@pytest.mark.parametrize(
    "src",
    [
        'x = 1\ns = """\nopen',
        "x = 1\ns = 'open\ny = 1",
        "x = (\n1",
        "x = 1)\ny = 1",
        "x = \\ 1\ny = 1",
    ],
)
def test_unscannable_is_all_unknown(src: str) -> None:
    assert set(kinds(src)) == {pk.NONE}


def test_other_languages_are_unknown() -> None:
    assert kinds("let x = 1;\nfn f() {}", "rs") == "nn"


def test_without_text_blanks_only_string_lines() -> None:
    lines = ['s = """', "def f():", '"""', "x = 1"]
    assert pk.without_text(lines, pk.line_kinds(lines, "py")) == [
        's = """',
        "",
        "",
        "x = 1",
    ]
