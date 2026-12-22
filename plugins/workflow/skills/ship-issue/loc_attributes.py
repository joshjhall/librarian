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
one, the reader that drops a Swift attribute's arguments, and the rules for how
long an attribute waits for its item. The unit segmenter and the LOC count that
act on the answer stay in loc_engine.py, as does TEST_UNIT_RE, the table for
units whose own header line marks them as tests.

loc_engine imports this module, which imports nothing from it, so there is no
cycle.

COLUMN-ZERO RULE applies here too; see loc_engine.py.
"""

from __future__ import annotations

import re

# >>> shared:loc-attributes-py (sync: check-decomposition/loc_attributes.py)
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
        r"#\[(?:cfg\(test\)|test)\]"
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
ATTR_ARG_RE = re.compile(r'#+"|/\*|"(?:[^"\\]|\\.)*"|[()"]')


def args_end(text: str) -> int:
    """Length of the parenthesized argument list TEXT opens with, or 0 when it
    does not close on this line. A string, a raw string (`#"a 5" b"#`) or a
    block comment is skipped whole, so a parenthesis or quote inside it does not
    count; one left open makes the rest unreadable."""
    depth = at = 0
    while m := ATTR_ARG_RE.search(text, at):
        tok = m.group(0)
        at = m.end()
        if tok == '"':
            return 0
        if tok == "/*" or tok[0] == "#":
            closer = "*/" if tok == "/*" else '"' + tok[:-1]
            at = text.find(closer, at)
            if at < 0:
                return 0
            at += len(closer)
        elif tok == "(":
            depth += 1
        elif tok == ")":
            depth -= 1
            if depth == 0:
                return at
    return 0


def bare_attributes(line: str, lang: str) -> str:
    """LINE with the arguments of its leading Swift attributes dropped (#1587):
    `@Test(.disabled("flaky")) func t()` reads as `@Test  func t()`.

    The Swift patterns match bare `@Name` attributes only, so every line must go
    through this before one of them sees it. Arguments nest to any depth, which
    a regex cannot count: a pattern that read a fixed depth lost a deeper item
    AND left its `@Test` waiting to mark the next, production, unit. An argument
    list that continues on the next line is left as it is."""
    if lang != "swift" or "@" not in line:
        return line
    out = ""
    while m := ATTR_WORD_RE.match(line):
        out += m.group(0)
        line = line[m.end() :]
        if "@" not in m.group(0) or not line.startswith("("):
            continue
        end = args_end(line)
        if not end:
            break
        out += " "
        line = line[end:]
    return out + line


def attr_pending(line: str, lang: str, is_header: bool, pending: bool) -> bool:
    """Whether a test attribute is waiting to mark a unit once LINE is read.

    On a unit header the caller consumes the flag for THAT unit. Any other
    column-zero item takes the attribute with it (#1511): `#[cfg(test)]` over
    `use std::fmt;` marks the import, so leaving the flag set would mark the
    next unit, a PRODUCTION one, as test code.

    KNOWN LIMIT: column-zero prose inside a block comment or a multi-line string
    between an attribute and its unit clears the flag too.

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
