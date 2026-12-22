"""Unit tests for ship-issue/py_line_kinds.py (#1560)."""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest
from conftest import load_tool

pk = load_tool("plugins/workflow/skills/ship-issue/py_line_kinds.py")


SPLIT_VERIFY_SH = (
    Path(__file__).resolve().parents[2]
    / "plugins/workflow/skills/ship-issue/split-verify.sh"
)


def kinds(src: str, lang: str = "py") -> str:
    return "".join(pk.line_kinds(src.split("\n"), lang))


def awk_kinds(src: str, tmp_path: Path) -> str:
    """The same answer from the bash fallback's own awk source (SV_KIND_AWK)."""
    sh = SPLIT_VERIFY_SH.read_text(encoding="utf-8")
    lib = sh.split("\nSV_KIND_AWK='\n", 1)[1].split("\n}'\n", 1)[0] + "\n}\n"
    show = '{ printf "%s", kunk ? "?" : kind[FNR] }'
    path = tmp_path / "src.py"
    path.write_bytes(src.encode() + b"\n")
    return subprocess.run(
        ["awk", lib + 'BEGIN { load_kinds(ARGV[1], "py") }\n' + show, str(path)],
        env={**os.environ, "LC_ALL": "C"},
        capture_output=True,
        text=True,
        check=True,
    ).stdout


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
        ("x = 1\n    \f\n    \f# c\n  \v\n  \fy = 1", "knnnn"),
        ("v = 1\nf = 1", "kk"),
    ],
)
def test_kinds(src: str, want: str, tmp_path: Path) -> None:
    assert kinds(src) == want
    assert awk_kinds(src, tmp_path) == want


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
def test_unscannable_is_all_unknown(src: str, tmp_path: Path) -> None:
    assert set(kinds(src)) == {pk.UNKNOWN}
    assert awk_kinds(src, tmp_path) == kinds(src)


@pytest.mark.parametrize(
    ("src", "want"),
    [
        ("x = f'{d['a']}'\ny = 1", "kk"),
        ('x = f"{d["a"]}"\ns = """\nt"""\ny = 1', "kksk"),
        # In each of these the stray quotes in the comment hid `y = 1` as text
        # while the scanner only paired quotes up (#1569).
        ('x = f"{"""a"""}"\ny = 1\n# """\nz = 1', "kknk"),
        ('x = rF"{"""a"""}"\ny = 1\n# """\nz = 1', "kknk"),
        ('x = Fr"{"""a"""}"\ny = 1\n# """\nz = 1', "kknk"),
        ('x = t"{"""a"""}"\ny = 1\n# """\nz = 1', "kknk"),
        ('x = f"{\'}\' + """a"""}"\ny = 1\n# """\nz = 1', "kknk"),
        ('x = f"{d["#"]}" + """\na\n"""\ny = 1\n# """\nz = 1', "kssknk"),
        ('x = [f"{d["a"]}",\n"""a"""]\ny = 1', "kck"),
        # Code in a field is still inside the string; its own strings are too.
        ('x = f"""{ """\ndef f(): pass\n""" }"""\ny = 1', "kssk"),
        ('x = f"{(\n1)}"\ny = 1', "ksk"),
        # A format spec is literal text again, and may hold a field.
        ('x = f"{a:\'>{w}}"\ny = 1', "kk"),
        ("x = f\"{a[b:c]:'>9}\" + f'{ {1: 2}[1]}'\ny = 1", "kk"),
        # Escapes: a named character, and a backslash before a field.
        ('x = f"\\N{DASH}\\{d["\'"]}"\ny = 1', "kk"),
        # No field: not an f-string, `if` before a quote, or a literal brace.
        ('x = "{" """a"""\ny = 1', "kk"),
        ('x = 1 if"{" """a""" else 2\ny = 1', "kk"),
        ('x = f"{{" """a"""\ny = 1', "kk"),
        ('x = f"{{{a}" """a"""\ny = 1', "kk"),
        # Not valid Python, so nothing in the file is trusted.
        ('x = f"{a"\ny = 1', "??"),
        ('x = f"{a:"\ny = 1', "??"),
        ("x = (1]\ny = 1", "??"),
    ],
)
def test_f_string_fields_nest(src: str, want: str, tmp_path: Path) -> None:
    assert kinds(src) == want
    assert awk_kinds(src, tmp_path) == want


def test_other_languages_are_all_none() -> None:
    assert kinds("let x = 1;\nfn f() {}", "rs") == "nn"


def test_without_text_blanks_only_string_lines() -> None:
    lines = ['s = """', "def f():", '"""', "x = 1"]
    assert pk.without_text(lines, pk.line_kinds(lines, "py")) == [
        's = """',
        "",
        "",
        "x = 1",
    ]
