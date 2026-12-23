#!/usr/bin/env python3
"""Test-attribute reading, the shared attribute half of the sizing scanners.

Extracted from the sibling loc_engine.py in #1611, when that file passed the 500
production-LOC py warning. The code moved here VERBATIM.

WHY THIS IS A SIBLING MODULE AND NOT A SHARED LIBRARY: see loc_engine.py. The
`shared:` regions of the two copies are kept in sync by
tests/validate-shared-scanner-sync.sh; text outside them is not compared.

WHAT LIVES HERE: the shared `loc-attributes-py` region (named without its
sentinel markers on purpose: the gate counts marker occurrences per file, so
quoting one in prose would read as a second copy of the region). It answers
which lines a Rust or Swift test ATTRIBUTE marks: the patterns that recognize
one, the readers that drop a Swift attribute's arguments and fold a multi-line
attribute into the item line that closes it, and the rules for how long
an attribute waits for its item. The unit segmenter and the LOC count that act
on the answer stay in loc_engine.py, as does TEST_UNIT_RE, the table for
units whose own header line marks them as tests.

loc_engine imports this module, which imports nothing from it, so there is no
cycle.

COLUMN-ZERO RULE applies here too; see loc_engine.py.
"""

from __future__ import annotations

import re

# >>> shared:loc-attributes-py (sync: check-decomposition/loc_attributes.py)
# A Rust `cfg` that holds in test builds only (#1221): `cfg(test)`, or `cfg(all(...))`
# with `test` as one of its direct arguments, in any position. `any(test, unix)` and
# `not(test)` compile into other builds, so they are production code. A `test` nested
# under a further combinator is read as production too.
#
# Both readers of the attribute use this one pattern: ATTR_TEST_RE below, and
# TEST_REGION_RE in loc_engine.py. The other arguments may nest brackets three levels
# deep, since a regex cannot count them; a deeper `cfg` is read as production.
#
# The arguments before the first `test` are barred from being `test` themselves. That
# leaves one way to read a list, so a long `test, test, ..` that never closes is not
# rescanned from each `test`.
_CFG_STRING = r'"(?:[^"\\]|\\.)*"'
_CFG_NESTED = r"\((?:[^()\"]|" + _CFG_STRING + r")*\)"
for _ in range(2):
    _CFG_NESTED = r"\((?:[^()\"]|" + _CFG_STRING + "|" + _CFG_NESTED + r")*\)"
_CFG_ARG = r"(?:[^(),\"]|" + _CFG_STRING + "|" + _CFG_NESTED + ")*"
CFG_TEST_SRC = (
    r"cfg\([ \t]*(?:test|all\((?:(?![ \t]*test[ \t]*[,)])" + _CFG_ARG + r",)*"
    r"[ \t]*test[ \t]*(?:," + _CFG_ARG + r")*\))[ \t]*\)"
)

# An ATTRIBUTE line that marks the NEXT unit as test code (#728).
#
# Generalized from a hardcoded `lang == "rs"` branch in find_units(). Rust's
# `#[test]` and swift-testing's `@Test` are the same construct — a marker on the
# line BEFORE the unit header — and hardcoding a second language would have made
# three copies of one idea across four files. Table membership now drives the
# `pending_test` path, so a third attribute-marking language is one entry.
#
# A language may appear in BOTH tables: Swift does, since XCTest is same-line
# while swift-testing is attribute-marked, which is why find_units() checks the
# two paths independently rather than as an either/or.
#
# The test attribute need not come first on its line (#1511):
# `#[allow(dead_code)] #[cfg(test)] mod tests {` marks the module just the same.
ATTR_TEST_RE = {
    "rs": re.compile(
        r'^[ \t]*(?:#\[(?:[^\]"]|"(?:[^"\\]|\\.)*")*\][ \t]*)*'
        r"#\[(?:" + CFG_TEST_SRC + r"|test)\]"
    ),
    "swift": re.compile(r"^[ \t]*(?:@[A-Za-z_][A-Za-z0-9_.]*[ \t]+)*@Test\b"),
}

# An attribute sharing its LINE with the item it marks (#1511):
# `#[cfg(test)] use std::fmt;`. Such an attribute is spent on that line, so it
# cannot also mark the next unit. Consulted only for a line that is NOT a unit
# header. Strings are matched as a whole so a bracket inside one does not end
# the attribute; a Rust attribute with a bracket nested in it simply does not
# match, and is then treated as standing alone. Swift arguments are already gone
# (bare_attributes).
ATTR_ITEM_RE = {
    "rs": re.compile(r'^(?:#\[(?:[^\]"]|"(?:[^"\\]|\\.)*")*\][ \t]*)+[A-Za-z_:]'),
    "swift": re.compile(r"^(?:@[A-Za-z_][A-Za-z0-9_.]*[ \t]+)+[A-Za-z_]"),
}

# A line that may sit BETWEEN an attribute and the item it marks (#1511): blank,
# indented, a comment, a further attribute, or the closing bracket of a wrapped
# one (rustfmt puts `)]` at column zero). Decided by line SHAPE rather than by
# counting brackets, so an unbalanced bracket in a string cannot strand it.
ATTR_KEEP_RE = re.compile(r"^(?:[])}#@ \t\r]|//|/?\*|$)")

# An item line that opens a block: its last code character is an opening bracket.
# What is not code goes in ONE left-to-right pass, so whichever of a comment, a
# raw string, a string or a char literal starts first owns the text inside it.
# One left open runs to the end of the line.
NON_CODE_RE = re.compile(
    r"//.*"
    r"|/\*(?:.*?\*/|.*)"
    r'|r(#*)"(?:.*?"\1|.*)'
    r'|"(?:[^"\\]|\\.)*(?:"|\\?$)'
    r"|'(?:\\.[^']*|[^'\\]|[^ -~]+)'"
)
BLOCK_OPEN_RE = re.compile(r"[\[({][ \t\r]*$")

# A word at the start of a Swift declaration line, attribute or modifier, and the
# tokens that decide where an attribute's arguments end.
ATTR_WORD_RE = re.compile(r"[ \t]*@?[A-Za-z_][A-Za-z0-9_.]*")
# A run of `#` is a token with or without the quote after it: tried again from
# each of its positions, a long one takes quadratic time (#1635).
ATTR_ARG_RE = re.compile(r'#+"?|/\*|"(?:[^"\\]|\\.)*"|[()"]')

# The most tokens an attribute reader takes (#1636): from one line, or from one
# attribute over all its lines in read_attributes(), where the end of a line
# counts as one too. For each token the awk half copies the rest of the line and
# the attribute so far, so without a limit a long one takes quadratic time. It
# counts tokens, not length: awk counts bytes and this file characters, so a
# length limit would not be the same one in both.
ATTR_TOKEN_LIMIT = 10000

# What may lead a line that an attribute is on, for fold_attributes(): a Rust
# attribute, or a Swift word with the parenthesis that opens its arguments. Then
# the tokens inside the attribute, and the rest of an ordinary string. A Rust
# character literal is a token only when it quotes one of the others: `'('`. The
# `r` of a Rust raw string is part of its token: no backslash escapes in there. A
# run of `#` is tried from its start only, or a long one takes quadratic time.
ATTR_LEAD_RE = {
    "rs": re.compile(r"[ \t]*#\["),
    "swift": re.compile(r"[ \t]*@?[A-Za-z_][A-Za-z0-9_.]*\(?"),
}
ATTR_TOKEN_RE = re.compile(r'"""|r#*"|(?<!#)#*"|//|/\*|[()\[\]]|\'\\?[()\[\]"]\'')
STRING_REST_RE = re.compile(r'(?:[^"\\]|\\.)*"')
# A block comment between two attributes, or between one and its item.
ATTR_GAP_RE = re.compile(r"[ \t]*/\*.*?\*/")


def args_end(text: str, left: int) -> tuple[int, int]:
    """Length of the parenthesized argument list TEXT opens with, or 0 when it
    does not close on this line, or not within LEFT tokens. Also how many of
    those remain. A string, a raw string (`#"a 5" b"#`) or a block comment is
    skipped whole, so a parenthesis or quote inside it does not count; one left
    open makes the rest unreadable."""
    depth = at = 0
    while left > 0:
        left -= 1
        m = ATTR_ARG_RE.search(text, at)
        if m is None:
            break
        tok = m.group(0)
        at = m.end()
        if tok == '"':
            return 0, left
        if tok == "/*" or (tok[0] == "#" and tok[-1] == '"'):
            closer = "*/" if tok == "/*" else '"' + tok[:-1]
            at = text.find(closer, at)
            if at < 0:
                return 0, left
            at += len(closer)
        elif tok == "(":
            depth += 1
        elif tok == ")":
            depth -= 1
            if depth == 0:
                return at, left
    return 0, left


def bare_attributes(line: str, lang: str) -> str:
    """LINE with the arguments of its leading Swift attributes dropped (#1587):
    `@Test(.disabled("flaky")) func t()` reads as `@Test  func t()`.

    The Swift patterns match bare `@Name` attributes only, so every line must go
    through this before one of them sees it. Arguments nest to any depth, which
    a regex cannot count: a pattern that read a fixed depth lost a deeper item
    AND left its `@Test` waiting to mark the next, production, unit. An argument
    list that continues on the next line is left as it is; read_attributes()
    handles the line that closes it."""
    if lang != "swift" or "@" not in line:
        return line
    out = ""
    left = ATTR_TOKEN_LIMIT
    while left > 0:
        left -= 1
        m = ATTR_WORD_RE.match(line)
        if m is None:
            break
        out += m.group(0)
        line = line[m.end() :]
        if "@" not in m.group(0) or not line.startswith("("):
            continue
        end, left = args_end(line, left)
        if not end:
            break
        out += " "
        line = line[end:]
    return out + line


def read_attributes(
    lines: list[str], lang: str, header_rx: re.Pattern[str] | None
) -> tuple[list[str], dict[int, int]]:
    """LINES as a segmenter should read them: where an item starts on the line
    that closes a multi-line attribute, that line reads as if the attribute had
    been written on one line (#1612). Also {index of such a line: index of the
    line its attributes opened on}.

        @Test(                       @Test(
            "n"             ->           "n"
        ) func t() {                 @Test() func t() {

    Every single-line rule then applies to it unchanged. The lines between those
    two are argument text, so one at column zero reads as indented and cannot
    pass for an item. That holds with no item on the closing line too, and for a
    closing line that starts with argument text (#1629). No other line changes,
    and none is added or removed, so line numbers hold. Read content (blank and
    comment counts, body comparison) from the original lines, not from this.

    The folded attribute drops its blanks, strings, quoted brackets, comments
    and inner square brackets, so `#[cfg(` / `test` / `)]` is still
    `#[cfg(test)]` and no pattern has to read past a nested bracket. A closing
    line with no item on it is not folded: attr_pending() follows it to a later
    line. That needs a test attribute whole on one line: `#[cfg(` / `test` /
    `)]` over an item on the next line marks nothing.

    HEADER_RX is the language's UNIT_RE entry. A column-zero unit header while
    an attribute is still open means the brackets were misread, so the reader
    starts afresh there instead of losing the rest of the file. So does a line
    that starts another attribute no deeper than the open one: the open one was
    commented out, or never closes. An attribute over ATTR_TOKEN_LIMIT is
    dropped, and its lines stay as they are."""
    opened: dict[int, int] = {}
    if lang not in ATTR_LEAD_RE:
        return lines, opened
    lead_rx = ATTR_LEAD_RE[lang]
    opener = "@" if lang == "swift" else "#["
    out = list(lines)
    head = closer = ""
    depth = mark = open_indent = start = steps = 0
    for i, line in enumerate(lines):
        indent = len(line) - len(line.lstrip(" \t"))
        if not closer and indent <= open_indent and line.startswith(opener, indent):
            depth = 0
        if depth and line[:1] not in (" ", "\t"):
            if header_rx is not None and header_rx.match(bare_attributes(line, lang)):
                depth = 0
        if not depth:
            if opener not in line:
                continue
            head = closer = ""
            open_indent = indent
            start = i
            steps = 0
        was_open = depth > 0
        rest = line
        while True:
            steps += 1
            if steps > ATTR_TOKEN_LIMIT:
                was_open = False
                depth = 0
                closer = ""
                break
            if closer:
                if closer == "\\":
                    m = STRING_REST_RE.match(rest)
                    end = m.end() if m else 0
                else:
                    end = rest.find(closer) + len(closer) if closer in rest else 0
                if not end:
                    break
                rest = rest[end:]
                closer = ""
            elif depth:
                m = ATTR_TOKEN_RE.search(rest)
                text = rest[: m.start()] if m else rest
                head += re.sub(r"[ \t\r]+", "", text)
                if m is None or m.group(0) == "//":
                    break
                tok = m.group(0)
                rest = rest[m.end() :]
                if tok[0] == "'":
                    continue
                if tok == "/*":
                    closer = "*/"
                elif tok[-1] == '"':
                    # A backslash stands for the end of a string with escapes.
                    closer = {'"': "\\", '"""': tok}.get(tok, '"' + tok.strip('r"'))
                elif tok in "([":
                    depth += 1
                    head += "(" if tok == "(" else ""
                else:
                    depth -= 1
                    head += tok if tok == ")" or not depth else ""
                    mark = len(head)
            elif head and (m := ATTR_GAP_RE.match(rest)):
                rest = rest[m.end() :]
            else:
                m = lead_rx.match(rest)
                if m is None:
                    break
                tok = m.group(0)
                if tok[-1] in "([":
                    if lang == "swift" and "@" not in tok:
                        break
                    depth = 1
                head += tok
                rest = rest[m.end() :]
        if was_open and not depth:
            item = (head + rest)[mark:].lstrip(" \t\r")
            if item and not item.startswith(("//", "/*")):
                out[i] = head + rest
                opened[i] = start
                inside = i
            else:
                inside = i if line[0] in ")]" else i + 1
            for k in range(start + 1, inside):
                if out[k][:1] not in (" ", "\t"):
                    out[k] = " " + out[k]
    return out, opened


def fold_attributes(
    lines: list[str], lang: str, header_rx: re.Pattern[str] | None
) -> list[str]:
    """The lines of read_attributes(), for a caller that needs only those."""
    return read_attributes(lines, lang, header_rx)[0]


def attr_pending(line: str, lang: str, is_header: bool, pending: bool) -> bool:
    """Whether a test attribute is waiting to mark a unit once LINE is read.

    On a unit header the caller consumes the flag for THAT unit. Any other
    column-zero item takes the attribute with it (#1511): `#[cfg(test)]` over
    `use std::fmt;` marks the import, so leaving the flag set would mark the
    next unit, a PRODUCTION one, as test code.

    KNOWN LIMIT: column-zero text inside a block comment between an attribute and
    its unit clears the flag too. Inside a multi-line attribute it does not:
    read_attributes() has indented it (#1629).

    Only a COLUMN-ZERO attribute may set the flag (#727). Both ATTR_TEST_RE
    patterns tolerate leading whitespace, so an INDENTED attribute inside a
    block (`#[test]` within `mod tests { ... }`) would otherwise mark the next
    TOP-LEVEL unit. The guard is language-agnostic because the invariant is:
    units are column-zero anchored, so an indented attribute cannot mark one.
    """
    attr_rx = ATTR_TEST_RE.get(lang)
    if attr_rx is None or line[:1] in (" ", "\t"):
        return pending
    line = bare_attributes(line, lang)
    if not is_header and ATTR_ITEM_RE[lang].match(line):
        return False
    if attr_rx.match(line):
        return True
    return pending and (is_header or bool(ATTR_KEEP_RE.match(line)))


def marked_block_end(lines: list[str], item: int, limit: int) -> int:
    """Last line of the block a marked non-unit item at line ITEM opens, or 0.

    `#[cfg(test)]` over `proptest! {` marks that whole block and nothing after
    it (#1511). The block closes at the first column-zero closer. An item that
    opens no block, or none that closes by LIMIT, stays production."""
    if not BLOCK_OPEN_RE.search(NON_CODE_RE.sub("", lines[item - 1])):
        return 0
    for n in range(item + 1, limit + 1):
        if lines[n - 1][:1] in ("}", ")", "]"):
            return n
    return 0


# <<< shared:loc-attributes-py
