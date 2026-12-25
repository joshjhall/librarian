"""What a line of shell, YAML or a recipe names, runs or only prints (#1218, #1747).

patterns.py, selector_rules.py, ci_jobs.py and ci_hook_rules.py read text with these.
The bash twins are in patterns.sh, under the same names; those of MESSAGE and PRINTS
are in ci-hook-rules.sh.
"""

from __future__ import annotations

import re
import sys

TEST_ENTRIES = (
    "tests/run.sh tests/run-all.sh tests/run_all.sh"
    " test/run.sh test/run-all.sh test/run_all.sh"
).split()
PKG = "(npm|pnpm|yarn|bun)( +run)?"
TEST_CALL_RX = (
    "just +test|make +(test|check)|" + PKG + " +test|tests?/run[A-Za-z0-9_-]*[.]sh"
)
# CI that runs the pre-commit framework runs every hook in its config.
PRE_COMMIT_RX = "pre-commit +run|pre-commit/action"
LINT_RX = "[a-z]*lint|clippy|prettier|pre-commit"
DOC_LINT_RX = (
    "(just|make|" + PKG + ") +lint|lefthook +run|pre-commit +run|ruff +check"
    "|dprint +check|rumdl +check|shellcheck +-|cargo +clippy"
)
DOC_TEST_RX = TEST_CALL_RX + "|cargo +(test|nextest)|go +test|pytest|bats +tests?"
DOC_HOOK_RX = "(lefthook|pre-commit) +install|(just|make) +[a-z-]*hooks"

_COMMENT = re.compile(r"(^|[ \t\v\f])#.*$")
# A tool's CONFIG filename (`dprint.json` in a paths filter) is not a run of the
# tool. A path segment before it (a reusable workflow named gitleaks.yml) is kept.
_CONFIG_NAME = re.compile(
    r"(^|[^A-Za-z0-9/_.-])[._]?[a-z]+[.](jsonc|json|toml|yaml|yml)"
)


def clean_lines(lines: list[str]) -> list[str]:
    return [_CONFIG_NAME.sub(r"\1", _COMMENT.sub("", ln)) for ln in lines]


def has(lines: list[str], pattern: str) -> bool:
    """Any line names PATTERN as a whole word."""
    rx = re.compile("(^|[^A-Za-z0-9_])(" + pattern + ")([^A-Za-z0-9_]|$)")
    return any(rx.search(ln) for ln in lines)


def runs(own: list[str], reached: list[str], pattern: str) -> bool:
    """OWN names PATTERN, or REACHED (expansion) invokes it.

    `typos)` is an invocation only when the `(` is on the line, and `typos|` never
    is: both are otherwise case labels, which are data.
    """
    lead = "[^A-Za-z0-9_\"']"
    rx = re.compile(
        f"(^|{lead})({pattern})([@ ;&<>]|$)|[(]([^()]*{lead})?({pattern})[)]"
    )
    return has(own, pattern) or any(rx.search(ln) for ln in reached)


def section(lines: list[str], key: str) -> list[str]:
    """The top-level `KEY:` block."""
    out, on = [], False
    for ln in lines:
        if ln and ln[0] not in " \t":
            on = ln.startswith(key + ":")
        if on:
            out.append(ln)
    return out


_NAME = re.compile(r"^[A-Za-z_][A-Za-z0-9_-]*")
_HEADER = re.compile(r"^[^:]*:([^=]|$)")


def recipe(lines: list[str], tool: str, name: str) -> list[str]:
    """A just/make recipe body, plus `TOOL dep` for each prerequisite."""
    out, on = [], False
    for ln in lines:
        if ln and ln[0] not in " \t":
            head = ln[1:] if ln[0] == "@" else ln
            m = _NAME.match(head)
            on = bool(m and m.group(0) == name and _HEADER.match(head))
            if on:
                deps = head.rsplit(":", 1)[1].replace("(", " ").replace(")", " ")
                out.extend(f"{tool} {dep}" for dep in deps.split())
                continue
        if on:
            out.append(ln)
    return out


def has_recipe(lines: list[str], tool: str, name: str) -> bool:
    """The recipe exists and does something; a comment-only body does not."""
    return any(ln.strip() for ln in recipe(lines, tool, name))


_HOOK_REF = re.compile(r"lefthook run [a-z-]+")
# Command position only: a message that says "run just lint" runs nothing. A quote
# may open the command only after a YAML key or dash; in a script it opens data.
_RECIPE_REF = re.compile(
    r"(^[ \t]*(- +)?((run|script): *)?|^[ \t]*(- +|(- +)?(run|script): *)[\"']"
    r"|[;&|({!] *|(then|do|else|if) +)"
    r"@?(?P<tool>just|make) +[A-Za-z_][A-Za-z0-9_-]*"
)
# A printed message anywhere in a CI or hook command, up to the next command or the
# end of its `$(...)`.
MESSAGE = (
    "(^|[^A-Za-z0-9_-])(echo|printf) "
    """([$][(][^()]*[)]|[^;&|()"']|"[^"]*"|'[^']*')*(["'][^;&|()]*)?"""
)
PRINTS = re.compile(MESSAGE)
# A leading echo/printf and its arguments, up to an unquoted `|`, `;` or `&`.
# Redirections (`>&2`, `&>log`) and escapes (`\;`) are part of the arguments.
_SPEAK = r"^[ \t]*@?(?:command +)?(?:echo|printf) "
_SPEAKS = re.compile(_SPEAK)
_MESSAGE = re.compile(_SPEAK + r"""(>&|&>|\\.|[^"'|;&\\]|"([^"\\]|\\.)*"|'[^']*')*""")
# The shell runs a `$(...)` inside a message unless single quotes or a backslash
# protect it, so the text before one must be whole strings, then at most one open
# double quote, then any substitutions this one is nested in. Backticks stay text:
# in a message they are nearly always markdown (run `just lint`). The `(?>` stops
# `>&>` from being split two ways, which would take exponential time on a long run
# of them. Used only on lines that match _MESSAGE.
_SUBSTITUTION = re.compile(
    r"""(^[ \t]*@?[a-z]+ (?>>&|&>|\\.|[^"'|;&\\]|"(?:[^"\\]|\\.)*"|'[^']*')*"""
    r"""(?:"(?:[^"\\]|\\.)*)?(?:[$][(][^()]*)*)[$][(]([^()]*)[)](.*)$"""
)
# The message up to its FIRST such `$(`: no token here can step over one.
_TO_FIRST_OPEN = re.compile(
    r"""^[ \t]*@?[a-z]+ (?>[$]*(?:>&|&>|\\.|[^"'|;&\\$(]|"""
    r""""(?:[$]*(?:\\.|[^"\\$(])|[(])*[$]*"|'[^']*')|[(])*"""
    r"""(?:"(?:[$]*(?:\\.|[^"\\$(])|[(])*)?[$]*[$][(]"""
)
# Any other pair of parentheses, such as the inner one of `$((n + 1))`.
_PLAIN_PAIR = re.compile(r"([^$])[(]([^()]*)[)]")
# No file has a longer path. Reading one takes time with the square of its length.
MAX_PATH = 4096


def paths(lines: list[str], suffixes: str) -> set[str]:
    """Each path in LINES that ends in one of SUFFIXES."""
    # A path starts where its characters do. Without the lookbehind, a long run of
    # them that ends in no suffix is tried again from each one.
    rx = re.compile(
        f"(?<![A-Za-z0-9_./-])[A-Za-z0-9_./-]+[.]({suffixes})(?![A-Za-z0-9_])"
    )
    found = {m.group(0) for ln in lines for m in rx.finditer(ln)}
    return {path for path in found if len(path) <= MAX_PATH}


def refs(lines: list[str]) -> set[tuple[str, str]]:
    found = set()
    for ln in lines:
        for m in _HOOK_REF.finditer(ln):
            found.add(("lefthook", m.group(0).split()[-1]))
        for m in _RECIPE_REF.finditer(ln):
            found.add((m.group("tool"), m.group(0).split()[-1]))
    return found | {("file", path) for path in paths(lines, "sh|bash")}


# Bytes of a printed line that `spoken` rewrites. The rewriting takes time with the
# square of the line or worse, and the scanned repo writes the line.
MAX_MESSAGE = 2000
_told: set[str] = set()


def _too_long(line: str) -> bool:
    """LINE is over MAX_MESSAGE in bytes, the unit the bash twin counts in."""
    if len(line) * 4 <= MAX_MESSAGE:
        return False
    if len(line.encode("utf-8", "surrogateescape")) <= MAX_MESSAGE:
        return False
    if not _told:
        _told.add("long")
        sys.stderr.write(
            f"Warning: patterns.py: an echo or printf line is over {MAX_MESSAGE}"
            " bytes; its text is read as commands\n"
        )
    return True


def spoken(line: str) -> str:
    """LINE without the text it only prints; what that text feeds is kept. A line that
    is too long stays whole, so a tool it only names may count as run, but no tool it
    runs is reported as missing."""
    if not _SPEAKS.match(line) or _too_long(line):
        return line
    # Innermost first, blank each plain pair of parentheses, so that the `)` that
    # ends a substitution is the next one, and move each substitution to the end
    # as its own command.
    while True:
        line, pairs = _PLAIN_PAIR.subn(r"\1 \2 ", line)
        if pairs:
            continue
        if not (m := _SUBSTITUTION.match(line)):
            break
        line = f"{m.group(1)}{m.group(3)};{m.group(2)}"
    # What is still open continues on the next line, so the rest of this one runs.
    if m := _TO_FIRST_OPEN.match(line):
        return line[m.end() :]
    rest = _MESSAGE.sub("", line)
    # A quote left at the front never closed on this line, so it is all message.
    return "" if rest[:1] in ("'", '"') else rest
