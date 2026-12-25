"""A small reader for the YAML that hook and CI configs use (#1592, #1746).

`flatten` turns a file into a flat list of (line number, path, value) rows, which
ci_jobs.py and ci_hook_rules.py ask their questions of. It reads maps, dash lists,
block scalars and continued values; a flow map or list stays raw text. It is not a
YAML parser, and a rule that cannot read a value stays silent.

Every size here is bounded, because the scanned repo writes the file. The bash twin
is `flatten` in ci-hook-rules.sh; keep every regex readable the same way by POSIX awk.
"""

from __future__ import annotations

import re
from collections.abc import Iterable

Row = tuple[int, str, str]  # line number, `a/b/0/c` path, value

_KEY = re.compile(r"""("[^"]*"|'[^']*'|[^]"'{}[,:&*!|>%@`]([^:]|:+[^ :])*):( |$)""")
_DASH = re.compile(r"-( +|$)")
_BLOCK = re.compile(r"[|>][-+0-9]*$")
# List levels one line may open. Each repeats the whole path, so a line of nothing
# but dashes would otherwise cost its length squared.
MAX_DASHES = 16
# Lines one backslash-continued command may span, for the same reason.
MAX_JOINED = 64
# Characters read of a line, and kept of a path. Some patterns take time with the
# square of a line; paths would take memory with the square of the nesting depth.
MAX_LINE = 2000
MAX_PATH = 500
# Characters read of a key, which every row below it repeats.
MAX_KEY = 200
_ANCHOR = re.compile(r"^&[A-Za-z0-9_-]+ *")


def cut(text: str, size: int) -> str:
    """The first SIZE bytes, the unit the bash twin counts in. Like awk there, it keeps
    the bytes of a character it cuts through, and bytes that are not UTF-8."""
    if len(text) * 4 <= size or (text.isascii() and len(text) <= size):
        return text
    return (
        text[:size]
        .encode("utf-8", "surrogateescape")[:size]
        .decode("utf-8", "surrogateescape")
    )


def _unquote(value: str) -> str:
    if len(value) > 1 and value[0] == value[-1] and value[0] in "\"'":
        quote, value = value[0], value[1:-1]
        return value.replace('\\"', '"') if quote == '"' else value
    return value


def flatten(lines: Iterable[str]) -> list[Row]:
    """LINES as (line number, path, value). A map key with no value still gets a
    row; each line of a `|` scalar gets one, all with the scalar's path. A line that
    ends in a backslash takes the next one in, as the shell reads it, and so does
    one that YAML folds: in a `>` scalar, or a value that runs over its line."""
    out: list[Row] = []
    stack: list[tuple[int, bool, str]] = []  # indent, is a list item, full path
    counts: dict[str, int] = {}
    block, last, joined = -1, "", 0
    # The block scalar's first indent, whether it folds, whether the last line sat
    # at that indent, and whether a blank line came since.
    base, folds, level, gap = -1, False, False, False

    def add(number: int, value: str, fold: bool, plain: bool) -> None:
        nonlocal joined
        start, path, head = out[-1] if out else (0, "", "")
        joins = head.endswith("\\")
        if path == last and head and (joins or fold) and joined < MAX_JOINED:
            value = f"{head[:-1].rstrip(' ') if joins else head} {value}"
            out[-1] = (start, last, cut(_unquote(value) if plain else value, MAX_LINE))
            joined += 1
            return
        out.append((number, last, _unquote(value) if plain else value))
        joined = 0

    def pop(indent: int, items_only: bool) -> str:
        while stack and (
            stack[-1][0] > indent
            or (stack[-1][0] == indent and (stack[-1][1] or not items_only))
        ):
            stack.pop()
        return stack[-1][2] + "/" if stack else ""

    for number, line in enumerate(lines, 1):
        dashes = 0
        line = cut(line, MAX_LINE).replace("\t", " ").rstrip(" ")
        text = line.lstrip(" ")
        indent = len(line) - len(text)
        if not text:
            gap = True
            continue
        near, gap = not gap, False
        if block >= 0:
            if indent > block:
                base = indent if base < 0 else base
                fold = folds and near and level and indent == base
                level = indent == base
                add(number, text, fold, False)
                continue
            block = -1
        if text == "---":
            continue
        fresh = False
        while dashes < MAX_DASHES and (m := _DASH.match(text)):
            dashes += 1
            parent = pop(indent, True)
            index = counts.get(parent, 0)
            counts[parent] = index + 1
            last = cut(f"{parent}{index}", MAX_PATH)
            stack.append((indent, True, last))
            holder, indent = indent, indent + m.end()
            text, fresh = text[m.end() :], True
        if m := _KEY.match(text):
            key = cut(_unquote(m.group(1).rstrip(" ")).replace("/", "_"), MAX_KEY)
            last = cut(pop(indent, False) + key, MAX_PATH)
            stack.append((indent, False, last))
            holder, text, fresh = indent, text[m.end() :].lstrip(" "), True
        text = _ANCHOR.sub("", text)
        if fresh and _BLOCK.match(text):
            block, base, folds, level = holder, -1, text[0] == ">", False
            text = ""
        add(number, text, near and not fresh, True)
    return out
