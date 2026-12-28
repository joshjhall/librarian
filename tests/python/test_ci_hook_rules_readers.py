"""The two readers of a hook command in check-repo-baseline, on generated lines (#1812).

ci_hook_rules.py and the awk in ci-hook-rules.sh each have a loop for quotes, escapes
and redirects. Every pair of ARGUMENTS goes through both here. One awk process reads
all the lines: a fixture repo for each would be too slow.
"""

from __future__ import annotations

import os
import re
import subprocess
from collections.abc import Iterator

import pytest
from conftest import REPO_ROOT, load_tool

SKILL = "plugins/review-audit/skills/check-repo-baseline"
rules = load_tool(f"{SKILL}/ci_hook_rules.py")

FIX = "shfmt -w"

# Each argument is one the shell reads as a single piece, whatever it holds.
ARGUMENTS = [
    "",
    "'a b'",
    '"a|b"',
    "'a b|c'",
    '"a (b) c"',
    r"'don'\''t'",
    r"\'a",
    r"\"a",
    r"a\;b",
    r'"a \"b|c"',
    '">x"',
    "'a > b; c'",
    "2>&1",
    ">out",
    '> "a b"',
    ">'x;y'",
    "$(ls a | grep b)",
    "$(ls a 2>/dev/null | grep b)",
    '$(ls "x y" 2>/dev/null; ls)',
    "`ls a 2>/dev/null; ls`",
]


def generated(own: str, other: str) -> Iterator[tuple[str, bool]]:
    """(line, whether its rewrite has a --check of its own) for one pair."""
    for mine, beside in (("", ""), ("", " --check"), (" --check", "")):
        write, read = f"{FIX} {own} f{mine}", f"ls {other}{beside}"
        yield f"{write}; {read}", bool(mine)
        yield f"{read} && {write}", bool(mine)
        if "'" not in own + other:
            yield f"sh -c 'set -e; {write}; {read}'", bool(mine)
        if "\\" not in own + other:  # so that one escape for each quote is enough
            inner = f"set -e; {write}; {read}".replace('"', r"\"")
            yield f'sh -c "{inner}"', bool(mine)


def rewrites(line: str) -> bool:
    """LINE holds a rewrite with no check of its own, as scan_entries asks it."""
    parts = [p for p in rules.commands(line, FIX) if re.search(FIX, p)]
    assert parts, line
    return not all(rules._CHECK_ONLY.search(p) for p in parts)


@pytest.mark.parametrize("other", ARGUMENTS)
@pytest.mark.parametrize("own", ARGUMENTS)
def test_no_argument_moves_a_check_to_another_command(own, other):
    for line, checked in generated(own, other):
        assert rewrites(line) is not checked, line


# --- the awk twin ----------------------------------------------------------------

LINES = [line for a in ARGUMENTS for b in ARGUMENTS for line, _ in generated(a, b)]


def awk_functions() -> str:
    """The awk reader, cut from the shipped script."""
    script = (REPO_ROOT / SKILL / "ci-hook-rules.sh").read_text()
    found = []
    for name in ("unsaid", "unquoted", "rewrites"):
        cut = re.findall(rf"^( +)(function {name}\(.*?^\1\}})$", script, re.M | re.S)
        assert len(cut) == 1, f"ci-hook-rules.sh has {len(cut)} functions {name}()"
        found.append(cut[0][1])
    return "\n".join(found)


def first_difference(functions: str) -> str:
    """The first of LINES that awk and Python read differently, or ""."""
    main = '{ print rewrites($0, ENVIRON["FIX"]) "\\t" unquoted($0, ENVIRON["FIX"]) }'
    done = subprocess.run(
        ["awk", f"{functions}\n{main}"],
        input="".join(f"{line}\n" for line in LINES),
        env={**os.environ, "FIX": FIX},
        capture_output=True,
        text=True,
        timeout=60,
    )
    assert (done.returncode, done.stderr) == (0, "")
    read = done.stdout.splitlines()
    assert len(read) == len(LINES)
    for line, awk in zip(LINES, read, strict=True):
        python = f"{int(rewrites(line))}\t{rules.unquoted(line, FIX)}"
        if awk != python:
            return f"{line}\n  awk:    {awk}\n  python: {python}"
    return ""


def test_awk_and_python_read_every_generated_line_alike():
    difference = first_difference(awk_functions())
    assert not difference, f"the two readers differ on: {difference}"


@pytest.mark.parametrize(
    "branch",
    [
        pytest.param(r"\\.|", id="escape"),
        pytest.param(
            r"[0-9&]?>(&[0-9]| *(\\.|"
            r""""([^"\\]|\\.)*"|\047[^\047]*\047|[^ ;&|()`"\047\\])+)|""",
            id="redirect",
        ),
        pytest.param(
            r"""if (mark == "\"") gsub(/\\"/, "\"", text)""", id="inner-quote"
        ),
    ],
)
def test_a_branch_missing_from_awk_alone_is_a_difference(branch):
    # The escape leads the pattern in unquoted(), so the first match is that branch.
    functions = awk_functions()
    start = functions.index("match(line, /", functions.index("function unquoted("))
    at = functions.index(branch, start)
    assert first_difference(functions[:at] + functions[at + len(branch) :])
