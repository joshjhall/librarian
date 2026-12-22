"""Which lines of a Python file start a statement, and which are string text (#1560).

split-verify ranks a class member's nesting by indentation. Indentation means
something only on a line that STARTS a statement: a dedented line inside a
triple-quoted string or an open bracket closes no block, and `def` text inside a
string defines nothing. This is the one place that is decided.

The bash twin is SV_KIND_AWK in split-verify-kinds.sh; tests/validate-split-verify.sh
pins the two against each other through split-verify's output.
"""

from __future__ import annotations

import re

CODE = "k"  # starts a statement: its indent opens or closes blocks
CONT = "c"  # continues one (open bracket, or a trailing backslash)
TEXT = "s"  # starts inside a string literal
NONE = "n"  # blank, comment-only, or not py: says nothing about nesting
UNKNOWN = "?"  # every line of a py file that does not scan cleanly


# An f-string (or 3.14 t-string) prefix, searched in the three characters
# before the opening quote. The lookaround is spelled out for the awk twin.
F_PREFIX_RE = re.compile(r"(?:^|[^A-Za-z0-9_])(?:[rR]?[fFtT]|[fFtT][rR])$")
CLOSERS = {"(": ")", "[": "]", "{": "}"}
FIELD = "F"


def line_kinds(lines: list[str], lang: str) -> list[str]:
    """One kind per line of LINES; all NONE for any language but py.

    A file that does not scan cleanly (an unterminated string, an unbalanced
    bracket, a stray backslash) is all UNKNOWN, so the caller can fail safe: it
    ignores no header it demands, closes no level on a guess, and takes no
    member from a result file it cannot read.

    Since Python 3.12 an f-string field holds any code, its own quote kind
    included (`f"{d["a"]}"`), so strings and brackets nest in each other. One
    stack tracks both (#1569). Pairing quotes up instead can take a string's end
    for its start, and the code after it then reads as text. An entry is a
    bracket's closer, FIELD for an open `{` field, or a string: its quote after
    "s" (plain), "f" (the literal part of an f-string), or ":" (a format spec).

    A form feed (or vertical tab) in the indent makes the line NONE: Python
    restarts the column there, so the text before it is not the indent.
    """
    if lang != "py":
        return [NONE] * len(lines)
    unknown = [UNKNOWN] * len(lines)
    kinds: list[str] = []
    stack: list[str] = []
    joined = False
    for raw in lines:
        line = raw.removesuffix("\r")
        start = line.lstrip(" \t\r")
        if any(entry[0] in "sf:" for entry in stack):
            kinds.append(TEXT)
        elif stack or joined:
            kinds.append(CONT)
        else:
            kinds.append(NONE if start[:1] in ("", "#", "\f", "\v") else CODE)
        joined = False
        i, n = 0, len(line)
        while i < n:
            c = line[i]
            top = stack[-1] if stack else ""
            if top[:1] in ("s", "f", ":"):
                literal, quote = top[0], top[1:]
                if c == "\\":
                    # `\{` still opens a field: the backslash stands alone.
                    alone = literal != "s" and line[i + 1 : i + 2] == "{"
                    joined = i == n - 1
                    i += 1 if alone else 2
                elif line.startswith(quote, i):
                    if literal == ":":
                        return unknown
                    stack.pop()
                    i += len(quote)
                elif literal == "f" and line.startswith("{{", i):
                    i += 2
                else:
                    if literal != "s" and c == "{":
                        stack.append(FIELD)
                    elif literal == ":" and c == "}":
                        stack.pop()
                    i += 1
                continue
            if c == "#":
                break
            if c in "\"'":
                quote = c * 3 if line.startswith(c * 3, i) else c
                is_f = F_PREFIX_RE.search(line[max(0, i - 3) : i])
                stack.append(("f" if is_f else "s") + quote)
                i += len(quote)
                continue
            if c == "\\":
                if i < n - 1:
                    return unknown
                joined = True
            elif c in CLOSERS:
                stack.append(CLOSERS[c])
            elif c in ")]}":
                if top != c and not (top == FIELD and c == "}"):
                    return unknown
                stack.pop()
            elif c == ":" and top == FIELD:
                stack[-1] = ":" + stack[-2][1:]
            i += 1
        # A one-line string may only cross the line end through a backslash,
        # or inside a field.
        if stack and stack[-1][0] in "sf:" and len(stack[-1]) == 2 and not joined:
            return unknown
    return unknown if stack else kinds


def without_text(lines: list[str], kinds: list[str]) -> list[str]:
    """LINES with every string-text line blanked; line numbers are unchanged."""
    return [
        "" if kind == TEXT else line for line, kind in zip(lines, kinds, strict=True)
    ]
