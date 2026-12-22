"""Which lines of a Python file start a statement, and which are string text (#1560).

split-verify ranks a class member's nesting by indentation. Indentation means
something only on a line that STARTS a statement: a dedented line inside a
triple-quoted string or an open bracket closes no block, and `def` text inside a
string defines nothing. This is the one place that is decided.

The bash twin is SV_KIND_AWK in split-verify.sh; tests/validate-split-verify.sh
pins the two against each other through split-verify's output.
"""

from __future__ import annotations

import re

CODE = "k"  # starts a statement: its indent opens or closes blocks
CONT = "c"  # continues one (open bracket, or a trailing backslash)
TEXT = "s"  # starts inside a string literal
NONE = "n"  # blank, comment-only, or not py: says nothing about nesting
UNKNOWN = "?"  # every line of a py file that does not scan cleanly


# The f-string prefix right before an opening quote.
F_PREFIX_RE = re.compile(r"(?:^|[^A-Za-z0-9_])(?:[rR]?[fF]|[fF][rR])$")


def line_kinds(lines: list[str], lang: str) -> list[str]:
    """One kind per line of LINES; all NONE for any language but py.

    A file that does not scan cleanly (an unterminated string, an unbalanced
    bracket, a stray backslash) is all UNKNOWN, so the caller can fail safe: it
    ignores no header it demands, closes no level on a guess, and takes no
    member from a result file it cannot read.

    A Python 3.12 f-string may nest its own quote kind (`f"{d["a"]}"`). Quotes
    pair up as plain strings there, which is harmless until a triple quote
    follows in the same statement: it may be read the wrong way round and turn
    the code after it into text. Such a file is UNKNOWN too (#1569).

    A form feed (or vertical tab) in the indent makes the line NONE: Python
    restarts the column there, so the text before it is not the indent.
    """
    if lang != "py":
        return [NONE] * len(lines)
    unknown = [UNKNOWN] * len(lines)
    kinds: list[str] = []
    quote = ""
    depth = 0
    joined = False
    # field: unclosed `{` in the open one-line f-string, or -1 outside one.
    # nested: this statement has an f-string that "closed" inside its field.
    field = -1
    nested = False
    for raw in lines:
        line = raw.removesuffix("\r")
        start = line.lstrip(" \t\r")
        if quote:
            kinds.append(TEXT)
        elif depth or joined:
            kinds.append(CONT)
        else:
            kinds.append(NONE if start[:1] in ("", "#", "\f", "\v") else CODE)
            nested = False
        joined = False
        i, n = 0, len(line)
        while i < n:
            c = line[i]
            if quote:
                if c == "\\":
                    joined = i == n - 1
                    i += 2
                elif line.startswith(quote, i):
                    i += len(quote)
                    quote = ""
                    nested = nested or field > 0
                elif field == 0 and line.startswith("{{", i):
                    i += 2
                else:
                    if field >= 0 and c == "{":
                        field += 1
                    elif field > 0 and c == "}":
                        field -= 1
                    i += 1
                continue
            if c == "#":
                break
            if c in "\"'":
                quote = c * 3 if line.startswith(c * 3, i) else c
                if len(quote) == 3 and nested:
                    return unknown
                one_line_f = len(quote) == 1 and F_PREFIX_RE.search(line[:i])
                field = 0 if one_line_f else -1
                i += len(quote)
                continue
            if c == "\\":
                if i < n - 1:
                    return unknown
                joined = True
            elif c in "([{":
                depth += 1
            elif c in ")]}":
                depth -= 1
                if depth < 0:
                    return unknown
            i += 1
        # A one-line string may only cross the line end through a backslash.
        if len(quote) == 1 and not joined:
            return unknown
    return unknown if quote or depth else kinds


def without_text(lines: list[str], kinds: list[str]) -> list[str]:
    """LINES with every string-text line blanked; line numbers are unchanged."""
    return [
        "" if kind == TEXT else line for line, kind in zip(lines, kinds, strict=True)
    ]
