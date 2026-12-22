#!/usr/bin/env python3
"""ship-issue — non-lossy split verification (Python primary implementation).

A reviewer that suggests a decomposition is cheap to ignore; a reviewer that
suggests one AND can PROVE the split lost nothing is cheap to accept. This tool
is that proof (issue #695, AC8).

Given the ORIGINAL file (pre-split, read from git or a copy) and the files it was
split INTO, it mechanically checks four properties:

  1. LOC CONSERVATION  — production LOC across the results ~= the original,
     modulo new import/mod/__init__ boilerplate (tolerance is configurable and
     defaults generously, because re-export scaffolding is real).
  2. UNIT PRESERVATION — every top-level unit present before is present after,
     TEST units included (#1495). This is the one that catches an actually-lost
     function, and a lost test case is lost content just as much. A test
     CONTAINER whose members ALL survive is preserved — an inline Rust test
     module (#1497), a py `class Test…` or a Swift XCTestCase class (#1509):
     its tests moved out of the container, not out of the codebase. A nested
     member must survive inside its moved parent (#1510).
  3. FAN-IN RESOLUTION — every unit that was REFERENCED before is still
     referenced-or-defined somewhere in the result set, so a call site cannot
     dangle.
  4. MARKDOWN REACHABILITY — every heading that MOVED out of a markdown file is
     reachable by a link from the original. A split that moves prose out but
     leaves no link has LOST content, not decomposed it — and that is the case
     the mechanical check is easiest to get wrong.
  5. MEMORY-BUNDLE INDEX LINE (#729) — a concept extracted from a memory bundle
     is named by an index. This turns the scanner's "AND add its index line"
     from advisory prose into a checkable rule: half-following it produces a
     memory that is written but never recallable (#697), silently.

Usage:
    split-verify.py <original-file> <post-split-original> [<result-file> ...]

ARGUMENT CONTRACT. `<original-file>` is the PRE-split snapshot (typically
`git show HEAD:path > /tmp/before.ext`). The FIRST result argument is the
POST-split original — the same logical file after the split, which usually kept
part of its content. Remaining results are the files content moved INTO. The
first/rest distinction is load-bearing for the markdown check: a file linking to
itself proves nothing about reachability, so only the "moved into" files count
as link destinations.

Output: TSV to stdout: file<TAB>line<TAB>category<TAB>evidence<TAB>certainty
  category is one of: split-loc-drift, split-unit-lost, split-fanin-dangling,
  split-heading-unreachable, split-memory-orphan, split-verified

Exit codes:
  0 = verification ran (findings may or may not exist)
  1 = usage error, or a named file is missing
"""

from __future__ import annotations

import os
import re
import sys

# Reuse the sibling scanner's segmenters so "what is a unit" cannot drift between
# the tool that PROPOSES a split and the tool that VERIFIES one. Importing the
# sibling is safe here (same directory, same plugin) — unlike the cross-plugin
# case, which is why THAT sharing uses sentinel regions instead.
#
# ASSESSED AND KEPT AS AN IMPORT (#730 AC6). Sentinel regions are a workaround
# for a constraint that does not exist here: CLAUDE_PLUGIN_ROOT is plugin-scoped
# and the plugins declare no dependency on each other, so check-decomposition and
# ship-issue genuinely cannot share a module. These two files can. Deliberate
# duplication is strictly worse than an import whenever an import is available —
# it needs a gate, tamper fixtures, and a reviewer who remembers both copies
# exist. So this pair must NOT acquire `# >>> shared:` regions; the .sh halves
# use them only because bash has no import.
_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

from loc_engine import (  # noqa: E402
    ATTR_TEST_RE,
    COMMENT_RE,
    RESERVED_UNIT_NAME,
    TEST_REGION_RE,
    UNIT_RE,
)
from py_line_kinds import (  # noqa: E402
    CODE,
    TEXT,
    UNKNOWN,
    line_kinds,
    without_text,
)
from sizing import (  # noqa: E402
    _bundle_root,
    _int_env,
    bundle_kind,
    emit,
    find_units,
    is_test_file,
    lang_of,
    measure,
)

TOKEN_RE = re.compile(r"[A-Za-z0-9_$]+")

# Markdown link/heading shapes. A moved heading counts as reachable when the
# original links either to the destination FILE or to the heading's anchor.
MD_HEADING_RE = re.compile(r"^(#{1,6})[ \t]+(.*)$")
MD_LINK_RE = re.compile(r"\]\(([^)]+)\)")


def read_lines(path: str) -> list[str]:
    r"""PATH's lines under grep's line model: split on `\n` ONLY.

    `newline=""` disables universal-newline translation, which otherwise
    rewrites a lone `\r` to `\n` inside read() -- before this split can see it,
    so the split alone does not match grep (#980). A CRLF's `\r` stays in the
    line, as it does under grep. The trailing empty from a final newline is
    dropped so the count matches `grep -n` at both ends.
    """
    with open(path, encoding="utf-8", errors="replace", newline="") as fh:
        lines = fh.read().split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return lines


def md_headings(lines: list[str]) -> list[str]:
    """Heading TEXTS outside fenced code blocks, in file order."""
    out: list[str] = []
    fenced = False
    for line in lines:
        if line.startswith("```") or line.startswith("~~~"):
            fenced = not fenced
            continue
        if fenced:
            continue
        m = MD_HEADING_RE.match(line)
        if m:
            out.append(m.group(2).strip())
    return out


def md_anchor(text: str) -> str:
    """GitHub-style anchor slug for a heading, used to resolve `#anchor` links."""
    slug = text.lower()
    slug = re.sub(r"[^a-z0-9 \-]", "", slug)
    return slug.strip().replace(" ", "-")


def unit_names(lines: list[str], lang: str) -> tuple[set[str], set[str]]:
    """(all top-level unit names, the subset that are test units).

    Markdown is EXCLUDED deliberately, and the reason OUTLIVED its original
    wording (#730). It used to be "find_units names every md unit 'section', so
    a set of them carries no identity"; md units are now slugged from their
    heading text, so they DO carry identity. The exclusion stands on the stronger
    ground underneath it: a heading that was reworded rather than lost would read
    as a lost unit here, and a set of slugs still cannot distinguish "moved" from
    "deleted". Markdown content is verified by the heading-reachability check
    instead, which compares real heading TEXT against the links left behind.

    Pass without_text()'s lines (#1569): a `def` inside a py string is not a
    unit, so it is neither demanded of a split nor able to stand in for one.
    """
    if lang == "md":
        return set(), set()
    # TEST UNITS ARE UNITS, at every path (#1495). Until then they were dropped
    # unless the file was a test file by path (#851), so a test-suite split
    # whose pre-split snapshot sat at a temp path verified only its helpers: a
    # deleted `test_*` case reported `split-verified`. Whether LOC counts a test
    # line as production is a sizing question; whether a function survived the
    # split is not, so the path predicate governs LOC alone.
    units = find_units(lines, lang)
    return set(u.name for u in units), set(u.name for u in units if u.is_test)


# A test CONTAINER's header, per language: one top-level test unit whose tests
# are indented members (#1497 rs, #1509 py/swift). The test mark itself is read
# from Unit.is_test (TEST_UNIT_RE / ATTR_TEST_RE), never re-matched here, so
# "what is a test" stays single-sourced; these only say which test units hold
# members rather than being one test.
#   rs    — `#[cfg(test)] mod NAME`, with an optional visibility.
#   py    — `class Test…:` (TEST_UNIT_RE["py"] already demands the Test prefix).
#   swift — `class NAME: … XCTestCase`. The name must be followed by `:`, so a
#           `class func testX()` modifier spelling is never a container.
TEST_CONTAINER_HEADER_RE = {
    "rs": re.compile(r"^(?:pub(?:\([a-z:_ ]+\))?[ \t]+)?mod[ \t]+"),
    "py": re.compile(r"^class[ \t]"),
    "swift": re.compile(
        r"(?:^|[ \t])class[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*:[^{]*XCTestCase"
    ),
}

# A py method moved to a top-level function loses its `self` receiver, so a
# member header is compared with it removed (#1509). Only the receiver: the body
# of a one-liner `def test_a(self): assert x` stays content-checked. A
# formatter-wrapped signature puts it on its own line (`def test_b(` / `self,` /
# ...), so that lone line is blanked too. A method nested in a moved class keeps
# its receiver, so its header is compared as written (#1537).
# KNOWN LIMIT, loud: an annotated receiver (`self: "TestFoo"`) is not
# recognized, and a `@classmethod`/`@staticmethod` member's decorator line is
# demanded as content although the move drops it, so such a class keeps
# reporting lost. Normalizing `cls` alone would not change that.
PY_RECV_ONLY_RE = re.compile(r"\([ \t]*self[ \t]*\)")
PY_RECV_FIRST_RE = re.compile(r"\([ \t]*self[ \t]*,[ \t]*")
PY_RECV_LINE = ("self", "self,")


def test_containers(lines: list[str], lang: str, units: list) -> list:
    """(unit, start, end) per test CONTAINER (see TEST_CONTAINER_HEADER_RE).

    `start`..`end` is the half-open line-index range its members and body are
    read from; for rs/swift it is the whole unit span. Two py adjustments, both
    built to FAIL SAFE: every doubt widens what is demanded (an over-report,
    loud) and never narrows it (a hidden loss).

    END: a py class ends early only at a column-zero `if __name__` guard
    (TEST_REGION_RE["py"], the same marker LOC exclusion uses), which the
    unittest -> pytest move drops. It does NOT end there once any earlier line
    in the span held an odd number of either triple-quote kind (counted per
    kind, so one of each still counts as odd): that line may
    have opened a string the guard sits inside, and quote state cannot be
    tracked by counting (a delimiter quoted as a one-line literal is odd too).
    Any other column-zero line keeps the span open, so the members and body
    after it stay demanded, and the column-zero line itself is body too
    (#1546; see test_container_body for the shapes that are not).

    START: a formatter-wrapped header (`class TestFoo(` / bases / `):`) puts
    its base list on indented lines that are header, not body, and the move
    drops them. Reading starts after the first column-zero `)` line; with no
    such line nothing is read, so the class vouches for nothing.

    UNITS come from without_text()'s lines (#1569): a column-zero `def` in a
    string would otherwise end the span, and nothing would demand the members
    after it.
    """
    rx = TEST_CONTAINER_HEADER_RE.get(lang)
    if rx is None:
        return []
    out = []
    for u in units:
        header = lines[u.start - 1]
        if not u.is_test or not rx.search(header):
            continue
        start, end = u.start, u.end
        if lang == "py":
            odd_quote = False
            for i in range(u.start, u.end):
                line = lines[i]
                if not odd_quote and TEST_REGION_RE["py"].match(line):
                    end = i
                    break
                if line.count('"""') % 2 or line.count("'''") % 2:
                    odd_quote = True
            if header.rstrip(" \t\r").endswith("("):
                start = next(
                    (i + 1 for i in range(u.start, end) if lines[i].startswith(")")),
                    end,
                )
        out.append((u, start, end))
    return out


def close_levels(stack: list[tuple[str, str]], indent: str) -> None:
    """Pop the open members a statement at INDENT has dedented out of (#1560).

    INDENT must be a prefix of the member's own, not merely shorter: a tab
    counts as one character, so length alone could close a level still open.
    """
    while stack and stack[-1][0].startswith(indent):
        stack.pop()


def member_headers(
    lines: list[str], lang: str, start: int, end: int, kinds: list[str]
) -> list[tuple[int, str, list[str]]]:
    """(line index, indent text, name chain) per indented unit header in START..END.

    The chain is the header's open ancestors, outermost first, then its own
    name; a chain of one is a member no other member encloses. The one scan
    behind both the member keys and container_view(), so the two cannot
    disagree on which member the move makes top-level (#1537). KINDS is
    line_kinds() of the whole file: a statement closes the levels it dedents out
    of, and string text is never a header (#1560).
    """
    rx = UNIT_RE[lang]
    reserved = RESERVED_UNIT_NAME.get(lang, ())
    found: list[tuple[int, str, list[str]]] = []
    # (indent, name) of the open ancestors, outermost first (#1536).
    stack: list[tuple[str, str]] = []
    for i in range(start, end):
        line = lines[i]
        # Indented means led by a space or tab, the bash twin's `^[ \t]`
        # (#1536): str.isspace() would also take a form feed.
        if line[:1] not in (" ", "\t") or kinds[i] == TEXT:
            continue
        body = line.lstrip(" \t")
        indent = line[: len(line) - len(body)]
        if kinds[i] == CODE:
            close_levels(stack, indent)
        m = rx.match(body)
        if not m:
            continue
        name = "_".join(g for g in m.groups() if g)
        if name and name not in reserved:
            while stack and len(stack[-1][0]) >= len(indent):
                stack.pop()
            stack.append((indent, name))
            found.append((i, indent, [n for _, n in stack]))
    return found


def test_container_members(
    lines: list[str], lang: str, units: list
) -> dict[str, list[str]]:
    """Nested unit names of each test CONTAINER, keyed by its name (#1497, #1509).

    An inline `#[cfg(test)] mod tests { ... }` — or a py `class TestFoo:`, or a
    Swift `XCTestCase` subclass — is one top-level unit whose members are
    indented, so the segmenter never sees them. When the idiomatic restructure
    deletes the container and moves its tests to top level (an integration file
    under `tests/`; pytest functions), the container name vanishes although
    nothing was lost. These members are what can vouch for it.

    EVERY nested unit counts, not only `#[test]` fns: a helper dropped on the way
    out is lost content too, so it must keep the container reported. A container
    with no members maps to an empty list, which vouches for nothing. A list,
    not a set: a name repeated inside one container must stay countable.

    NESTING IS KEPT (#1510, #1536). A member no other member encloses keeps
    its bare name, whatever its indent: the move makes it top-level. A
    member's level closes at the next member header or, in py, the next
    STATEMENT at its indent or shallower, so a method under a class-level `if`
    is bare also after a sibling (#1560). Closing on any dedented LINE would
    read a multi-line string's text as one and could key a nested member bare,
    a hidden loss; line_kinds() tells the two apart. nested_unit_keys() follows
    the same rule, or an intact move would not match. An enclosed member is
    keyed by its FULL ancestor chain, `Outer::A::name`, because it stays
    nested inside the moved parent, also when that parent comes before the
    container's first shallower member (#1537). Flattening every depth under
    the outermost member would let a level-3 member move from `Outer::A` to
    `Outer::B` unseen. So `struct Fixture` + `impl Fixture { fn new }` yields
    `Fixture`, `Fixture`, `Fixture::new`, and nested_unit_keys() supplies
    `Fixture::new` from the moved impl, while a gutted `impl Fixture {}`
    supplies nothing and keeps the container lost.
    The body-line clause in main() already catches a member dropped outright;
    the qualified key is what catches one whose lines SURVIVE outside its
    parent (a bare top-level `fn new`, or `new` inside `impl Other`), which
    the content check cannot see.
    """
    out: dict[str, list[str]] = {}
    kinds = line_kinds(lines, lang)
    for u, start, end in test_containers(lines, lang, units):
        members = out.setdefault(u.name, [])
        headers = member_headers(lines, lang, start, end, kinds)
        if not headers:
            continue
        tabs = any("\t" in indent for _i, indent, _n in headers)
        spaces = any(" " in indent for _i, indent, _n in headers)
        # Depth is a character count, so MIXED tab/space member indents can rank
        # a nested member shallower than its parent and key it bare — letting a
        # hoisted member vouch for itself (a hidden loss). Such a container gets
        # MIXED_INDENT_MEMBER, which no unit can supply: it stays reported.
        if tabs and spaces:
            members.append(MIXED_INDENT_MEMBER)
        members.extend("::".join(chain) for _i, _indent, chain in headers)
    return out


# A member key no unit can ever supply: every supplied key is a bare unit name
# or `Top::name` with a non-empty Top, never a leading `::`.
MIXED_INDENT_MEMBER = "::mixed-indent"

# A column-zero line that continues a unit's HEADER rather than closing its
# block: the `):` of a wrapped py class header, a Rust `where` clause or the
# `{` that follows it. Mirrors the `^[){]` / `^where` test in nested_units()
# of the bash twin.
BLOCK_CONTINUATION_RE = re.compile(r"^(?:[){]|where(?:[ \t]|$))")


def nested_unit_keys(
    lines: list[str], lang: str, units: list, kinds: list[str]
) -> list[str]:
    """`Top::name` for every indented unit header inside each top-level unit (#1510).

    The supply side of a test container's qualified members: a moved
    `impl Fixture { fn new }` yields `Fixture::new`, and a deeper header its
    full chain, `Outer::A::name`, matching the member keying above (#1536). A
    list, so a key held twice is supplied twice. Depth is ranked by indent, so
    the chain assumes conventional formatting; a unit whose block mixes tab and
    space header indents, the one mis-ranking shape detected, supplies nothing.

    Only the unit's OWN block supplies. A unit's span runs to the next unit
    header, so it can also hold top-level code that is not a unit (a py
    `if ...:` block, a Rust macro call); a member hoisted out of its parent into
    such a block has left the parent and must not be credited to it. The block
    ends at the first column-zero line that is not blank, a comment, or a
    header continuation (`)…`, `{…`, `where`: a wrapped py class header or a
    Rust `where` clause), so a closing `}` or the next top-level statement
    ends it. Every doubt ends the block early, which under-supplies: an
    over-report, never a hidden loss.

    Pass without_text()'s lines and the units found in THEM: string text must
    not supply a key, since test_container_members() no longer demands one
    for it (#1560).
    """
    rx = UNIT_RE.get(lang)
    if rx is None or lang == "md":
        return []
    reserved = RESERVED_UNIT_NAME.get(lang, ())
    comment = COMMENT_RE.get(lang)
    out: list[str] = []
    for u in units:
        keys: list[str] = []
        stack: list[tuple[str, str]] = []
        tabs = spaces = False
        for i in range(u.start, u.end):
            line = lines[i]
            # Column zero means "not led by a space or tab", byte for byte the
            # bash twin's `^[ \t]` test: str.isspace() would also count a
            # form-feed or CR lead as indented and split the two runtimes.
            if line[:1] not in (" ", "\t"):
                if (
                    not line.strip(" \t\r")
                    or (comment is not None and comment.match(line))
                    or BLOCK_CONTINUATION_RE.match(line)
                ):
                    continue
                break
            body = line.lstrip(" \t")
            indent = line[: len(line) - len(body)]
            if kinds[i] == CODE:
                close_levels(stack, indent)
            m = rx.match(body)
            if not m:
                continue
            name = "_".join(g for g in m.groups() if g)
            if name and name not in reserved:
                tabs = tabs or "\t" in indent
                spaces = spaces or " " in indent
                while stack and len(stack[-1][0]) >= len(indent):
                    stack.pop()
                keys.append("::".join([u.name] + [n for _, n in stack] + [name]))
                stack.append((indent, name))
        # Chain keys rank depth by indent character count, which assumes
        # conventionally formatted code: a brace-language member mis-indented
        # under a closed sibling is still credited to that sibling (as the
        # flat key was before #1536). MIXED tab/space header indents are the
        # one shape detected: such a unit supplies nothing (an over-report).
        if not (tabs and spaces):
            out.extend(keys)
    return out


def significant_line(line: str) -> str | None:
    """LINE trimmed for content comparison, or None when it carries no content.

    Blank lines, comments, `use` imports (rewritten by the move: `use super::*`
    becomes `use mycrate::...`), and lone braces are dropped. Trims only space,
    tab and CR so the bash twin's `[ \\t\\r]` trim agrees byte for byte.
    """
    t = line.strip(" \t\r").replace("\t", " ")
    if not t or t in ("{", "}", "};"):
        return None
    # A lone form feed is the page-break convention, not content (#1546).
    if not t.strip(" \r\f\v"):
        return None
    # A bare leading `*` is NOT a comment marker: `*counter += 1;` is a real
    # statement. Only `//` and `/*` open a comment; a block comment's `* ...`
    # continuation lines are compared as content, which can only over-report.
    if t.startswith(("//", "/*", "use ", "pub use ")):
        return None
    return t


def line_counts(lines: list[str]) -> dict[str, int]:
    out: dict[str, int] = {}
    for line in lines:
        t = significant_line(line)
        if t is not None:
            out[t] = out.get(t, 0) + 1
    return out


# One attribute's opening, per language (#1546): a decorator NAME, or rs `#[`.
ATTRIBUTE_RE = {
    "py": re.compile(r"@[A-Za-z_][A-Za-z0-9_.]*"),
    "swift": re.compile(r"@[A-Za-z_][A-Za-z0-9_.]*"),
    "rs": re.compile(r"#(?=\[)"),
}


def scan_attributes(line: str, lang: str, depth: int) -> int:
    """Bracket depth after LINE, or -1 when LINE holds more than attributes.

    DEPTH is the depth LINE starts at. At depth zero only a further attribute
    or a trailing comment may follow, so `@MainActor var x = f()` is -1.
    Brackets are counted, not parsed. Mirrors scan_attributes() in the bash
    twin.
    """
    i = 0
    while True:
        if depth == 0:
            line = line[i:].lstrip(" \t\r")
            if not line or line.startswith("#" if lang == "py" else "//"):
                return 0
            m = ATTRIBUTE_RE[lang].match(line)
            if m is None:
                return -1
            i = m.end()
            if lang != "rs" and line[i : i + 1] != "(":
                continue
        if i >= len(line):
            return depth
        if line[i] in "([{":
            depth += 1
        elif line[i] in ")]}":
            depth -= 1
        i += 1


def test_container_body(
    lines: list[str], lang: str, units: list, kinds: list[str]
) -> dict[str, list[str]]:
    """Significant body lines of each test container (#1497, #1509, #1546).

    Same container selection and span as test_container_members(). Names alone
    cannot see content that is not a unit — test cases written as macro
    invocations (`check!(a, 1);`) — so a split dropping those while every
    named member moved would read as preserved. The body lines close that gap.
    Pass container_view()'s lines, so a py member header is compared without
    the `self` parameter the method-to-function move removes. KINDS is
    line_kinds() of the whole file: string text is body, never a header (#1569).

    COLUMN-ZERO LINES ARE BODY TOO (#1546). A statement at column zero inside
    the span (a module statement between a py class and the next unit, a
    form-feed-led line) was demanded by neither runtime, so a split dropping
    it verified under LOC conservation's tolerance: a hidden loss. Three
    column-zero shapes stay out, as in the bash twin:
    - a unit-header line the span does not end at (nameless, or a reserved
      name);
    - a line holding only a test attribute (`#[cfg(test)]`, `@Test`), which
      marks the NEXT unit and is dropped when an rs module is dissolved;
    - an ATTRIBUTE RUN that ends directly at a unit header, since it decorates
      THAT unit. Its lines hold only attributes (scan_attributes); it
      continues over any line while its brackets are unclosed, and it is
      dropped only when they balance at the header. Otherwise every line of it
      is body.
    KNOWN over-reports: a column-zero py `#` comment and an rs `} // end`
    line are body, since significant_line() keeps them (as it does indented
    ones); a blank or comment line between a decorator and its header ends the
    run; so does a decorator that is not a plain dotted call (`@a(b).c(d)`).
    KNOWN LIMIT: a quoted opener that a later quoted closer happens to
    rebalance right before a header would hide the lines between them.
    Column zero is "not led by a space or tab", the bash `^[ \t]` byte for
    byte, never str.isspace() (#1536).
    """
    out: dict[str, list[str]] = {}
    unit_rx = UNIT_RE.get(lang)
    attr_rx = ATTR_TEST_RE.get(lang)

    def column_zero(line: str) -> bool:
        return line[:1] not in (" ", "\t")

    def is_header(i: int) -> bool:
        return (
            unit_rx is not None and kinds[i] != TEXT and bool(unit_rx.match(lines[i]))
        )

    def opens_run(line: str) -> bool:
        # A one-line `@MainActor class X` holds more than attributes: -1.
        return line.startswith(("@", "#[")) and scan_attributes(line, lang, 0) >= 0

    def is_test_attribute(line: str) -> bool:
        return (
            attr_rx is not None
            and bool(attr_rx.search(line))
            and scan_attributes(line, lang, 0) == 0
        )

    def scan_run(i: int, end: int) -> tuple[int, bool]:
        """(first index after the run opened at I, does it decorate a unit)."""
        depth = scan_attributes(lines[i], lang, 0)
        j = i + 1
        while j < end and not is_header(j):
            if depth == 0 and not opens_run(lines[j]):
                return j, False
            after = scan_attributes(lines[j], lang, depth)
            if after < 0:
                return j, False
            depth = after
            j += 1
        return j, depth == 0 and j < len(lines) and is_header(j)

    for u, start, end in test_containers(lines, lang, units):
        body = out.setdefault(u.name, [])
        i = start
        while i < end:
            # A run is taken or dropped WHOLE, never re-opened at its second
            # line, as the bash buffer does.
            j, decorates = i + 1, False
            if opens_run(lines[i]):
                j, decorates = scan_run(i, end)
            for k in range(i, j) if not decorates else ():
                line = lines[k]
                if column_zero(line) and (is_header(k) or is_test_attribute(line)):
                    continue
                t = significant_line(line)
                if t is not None:
                    body.append(t)
            i = j
    return out


def container_view(lines: list[str], lang: str, units: list) -> list[str]:
    """LINES with each py test-container member header minus `self` (#1509).

    The ONE place the normalization happens, and the body rule reads BOTH of
    its sides from this view: the container's body lines and the original's
    line counts. Normalizing only the body would leave the rewritten header
    with an original count of zero, so its demand could never fail — a
    vacuous check, not a relaxed one. Line numbers are unchanged, so `units`
    spans still apply. Every other language returns LINES as-is.

    ONLY A MEMBER THE MOVE MAKES TOP-LEVEL (#1537): one no other member
    encloses, which test_container_members() keys by its bare name. An enclosed
    one stays inside its moved parent and keeps `self`, so removing it there
    reported an intact move as lost and let a move that dropped a needed
    receiver verify.
    """
    if lang != "py":
        return lines
    out = list(lines)
    kinds = line_kinds(lines, lang)
    for _u, start, end in test_containers(lines, lang, units):
        for i, _indent, chain in member_headers(lines, lang, start, end, kinds):
            if len(chain) > 1:
                continue
            line = PY_RECV_ONLY_RE.sub("()", lines[i], count=1)
            out[i] = PY_RECV_FIRST_RE.sub("(", line, count=1)
            # Only the line DIRECTLY after a header ending in `(` can hold the
            # wrapped receiver, and only when it is itself indented.
            if (
                lines[i].rstrip(" \t\r").endswith("(")
                and i + 1 < end
                and lines[i + 1][:1] in (" ", "\t")
                and lines[i + 1].strip(" \t\r") in PY_RECV_LINE
            ):
                out[i + 1] = ""
    return out


def referenced_tokens(lines: list[str]) -> set[str]:
    toks: set[str] = set()
    for line in lines:
        toks.update(TOKEN_RE.findall(line))
    return toks


def main(argv: list[str]) -> int:
    if len(argv) < 3:
        sys.stderr.write(
            "Usage: split-verify.py <original-file> <post-split-original> "
            "[<result-file> ...]\n"
        )
        return 1

    original = argv[1]
    results = argv[2:]
    for path in [original] + results:
        if not os.path.isfile(path):
            sys.stderr.write(f"Error: file not found: {path}\n")
            return 1

    orig_lines = read_lines(original)
    orig_lang = lang_of(original)
    orig_units = find_units(orig_lines, orig_lang)
    # CLASSIFIED ON original OR results[0] (#1495). `original` is the pre-split
    # snapshot and is typically a temp path (`git show HEAD:path >
    # /tmp/before.sh`), which is never a test path — so a tests/ file measured
    # 237 production LOC before and 945 after, an asymmetry that hid any loss
    # smaller than the excluded test code. results[0] is the same logical file
    # at its REAL path; check 5 below makes the same call for the same reason.
    orig_test_file = is_test_file(original) or is_test_file(results[0])
    orig_measure = measure(orig_lines, orig_lang, orig_units, orig_test_file)
    # String text is not a unit on EITHER side (#1569); only LOC reads the raw
    # segmentation. An original that does not scan cleanly blanks nothing, so
    # its raw names stay demanded: an over-report, never a hidden loss.
    orig_kinds = line_kinds(orig_lines, orig_lang)
    orig_code = without_text(orig_lines, orig_kinds)
    orig_code_units = find_units(orig_code, orig_lang)
    orig_names, orig_test_names = unit_names(orig_code, orig_lang)

    # --- gather the result side ---------------------------------------------
    result_production = 0
    result_names: set[str] = set()
    result_tokens: set[str] = set()
    result_lines: dict[str, int] = {}
    # Per-key counts of top-level names AND qualified nested keys (#1510): the
    # supply a test container's members are matched against.
    result_keys: dict[str, int] = {}
    for path in results:
        lines = read_lines(path)
        for t, n in line_counts(lines).items():
            result_lines[t] = result_lines.get(t, 0) + n
        lang = lang_of(path)
        units = find_units(lines, lang)
        tf = is_test_file(path)
        result_production += measure(lines, lang, units, tf)["production"]
        result_tokens |= referenced_tokens(lines)
        if lang != "md":
            kinds = line_kinds(lines, lang)
            # String text could pose as a unit or a member here, so supply
            # nothing: such a file is a syntax error, and "lost" is the loud
            # answer (#1560, #1569).
            if UNKNOWN in kinds:
                continue
            code = without_text(lines, kinds)
            result_names |= unit_names(code, lang)[0]
            code_units = find_units(code, lang)
            keys = [u.name for u in code_units]
            for key in keys + nested_unit_keys(code, lang, code_units, kinds):
                result_keys[key] = result_keys.get(key, 0) + 1

    # A lost test container is PRESERVED when it has members and every one of
    # them survives in the results (#1497) — its tests moved out of the module
    # rather than out of the codebase. Applies to checks 2 and 3. A first-level
    # member must be a top-level result unit; a deeper one (`Fixture::new`) must
    # sit inside a same-named result unit (#1510, nested_unit_keys()).
    #
    # Only a name that was NOT already a top-level unit before the split may
    # vouch. Names carry no location, so an unrelated top-level `helper` that
    # merely survived would otherwise vouch for a nested `helper` that was
    # dropped — reporting a loss as verified. A member that shares a name with
    # an original top-level unit keeps its container reported: an
    # over-report, never a hidden loss. Qualified keys need no exclusion of
    # their own: a `P::x` member always comes with its bare parent `P` as a
    # member, so an original top-level `P` (the only source of an original
    # `P::x`) already keeps the container reported.
    #
    # COUNTS, not a set (#1510): a key the containers hold N times needs N new
    # copies in the results — two modules that each define `setup` need two
    # surviving `setup`s, and `struct Fixture` + `impl Fixture` need both.
    containers = test_container_members(orig_lines, orig_lang, orig_code_units)
    demand: dict[str, int] = {}
    for members in containers.values():
        for m in members:
            demand[m] = demand.get(m, 0) + 1

    def supplied(key: str) -> bool:
        return key not in orig_names and result_keys.get(key, 0) >= demand[key]

    #
    # CONTENT, not only names: every significant body line must appear in the
    # results at least as often as in the WHOLE original. A line the original
    # held N times needs N copies after the split, so one surviving copy cannot
    # vouch for a dropped one, and a dropped macro-invocation case is missed.
    # Both sides come from container_view() so a py header rewritten to drop
    # `self` is demanded at its real count, not at zero (#1509).
    orig_view = container_view(orig_lines, orig_lang, orig_code_units)
    orig_lines_count = line_counts(orig_view)
    bodies = test_container_body(orig_view, orig_lang, orig_code_units, orig_kinds)
    preserved = {
        name
        for name, members in containers.items()
        if name not in result_names
        and members
        and all(supplied(m) for m in members)
        and all(
            result_lines.get(t, 0) >= orig_lines_count[t] for t in bodies.get(name, [])
        )
    }

    findings = 0

    # --- 1. LOC conservation -------------------------------------------------
    # Boilerplate allowance: a split adds imports, `mod` lines, __init__ re-exports.
    # Generous by default — the check exists to catch a LOST HALF, not to police
    # a few scaffold lines.
    tolerance = _int_env("SPLIT_LOC_TOLERANCE", 40)
    orig_production = orig_measure["production"]
    delta = result_production - orig_production
    if delta < -tolerance:
        findings += 1
        emit(
            original,
            1,
            "split-loc-drift",
            f"split lost {-delta} production LOC: {orig_production} before, "
            f"{result_production} across {len(results)} result file(s) "
            f"(tolerance {tolerance}) — content may have been dropped "
            f"rather than moved",
            "HIGH",
        )

    # --- 2. unit preservation ------------------------------------------------
    lost = sorted(orig_names - result_names - preserved)
    if lost:
        findings += 1
        shown = ", ".join(lost[:5])
        more = f" (+{len(lost) - 5} more)" if len(lost) > 5 else ""
        emit(
            original,
            1,
            "split-unit-lost",
            f"{len(lost)} top-level unit(s) present before the split are absent "
            f"after: {shown}{more}",
            "HIGH",
        )

    # --- 3. fan-in resolution ------------------------------------------------
    # A unit that is still CALLED in the result set but no longer DEFINED there
    # has a dangling call site: the caller survived the split, the callee did not.
    #
    # THE PREDICATE IS "referenced AND NOT defined", not "neither defined nor
    # referenced" (the shape this started as, which could never fire). A name that
    # is neither defined nor referenced after the split is simply GONE — real, but
    # already reported by check 2 as a lost unit, with nothing dangling behind it.
    # The genuinely dangerous case is the opposite: live callers pointing at a
    # definition that no longer exists, which is a broken split rather than an
    # incomplete one. It is reported IN ADDITION to check 2's lost-unit row,
    # because the two say different things to whoever fixes it.
    for name in sorted(orig_names):
        if name in result_names or name in preserved:
            continue
        if name not in result_tokens:
            continue
        findings += 1
        emit(
            original,
            1,
            "split-fanin-dangling",
            f"unit '{name}' is still referenced after the split but is no longer "
            f"defined in any result file — its callers dangle",
            "HIGH",
        )

    # --- 4. markdown reachability -------------------------------------------
    # The case the issue calls out: a split that moves prose out but leaves no
    # link has LOST content. Only meaningful when the original is markdown AND
    # something actually moved out of it.
    if orig_lang == "md":
        # CONTRACT: results[0] is the POST-SPLIT original — the file that kept
        # part of the content. It is read separately from `original` (the
        # pre-split snapshot, typically `git show HEAD:path`) because the two are
        # the same logical file at two points in time and so cannot share a path.
        post_lines = read_lines(results[0])
        surviving = set(md_headings(post_lines))
        moved = [h for h in md_headings(orig_lines) if h not in surviving]
        if moved:
            # Links present in the post-split original — the pointers that make
            # moved content reachable.
            link_targets = set()
            for line in post_lines:
                link_targets.update(MD_LINK_RE.findall(line))
            linked_files = set(
                os.path.basename(t.split("#")[0]) for t in link_targets if t
            )
            linked_anchors = set(t.split("#", 1)[1] for t in link_targets if "#" in t)

            # PER-HEADING DESTINATIONS, not a flattened set. Reachability is a
            # claim about ONE heading and the ONE file it landed in, so it must
            # be resolved per heading: which file received it, and does the
            # post-split original link to THAT file?
            #
            # The flattened form — "does the original link to any moved-into
            # file at all?" — passes a split where heading A moved into a linked
            # file and heading B moved into a file nothing points at: A's link
            # vouches for B, and the tool reports `split-verified` while B's
            # content is genuinely unreachable. That is precisely the loss this
            # check exists to catch, and it needed two destination files to
            # appear, which no fixture had.
            #
            # results[0] is the post-split original itself and is excluded: a
            # file linking to itself proves nothing about reachability.
            heading_dest = {}
            for path in results[1:]:
                if lang_of(path) != "md":
                    continue
                base = os.path.basename(path)
                for h in md_headings(read_lines(path)):
                    heading_dest.setdefault(h, base)

            unreachable = []
            for heading in moved:
                dest = heading_dest.get(heading)
                if dest is None:
                    # Present in no result file at all — lost outright.
                    unreachable.append(heading)
                    continue
                # It survived — but is it REACHABLE from the post-split original?
                if md_anchor(heading) in linked_anchors:
                    continue
                if dest in linked_files:
                    continue
                unreachable.append(heading)
            if unreachable:
                findings += 1
                shown = "; ".join(unreachable[:3])
                extra = len(unreachable) - 3
                more = f" (+{extra} more)" if extra > 0 else ""
                emit(
                    original,
                    1,
                    "split-heading-unreachable",
                    f"{len(unreachable)} heading(s) moved out of the original with "
                    f"no link left behind: {shown}{more} — progressive disclosure "
                    f"requires a one-line pointer, or the content is lost",
                    "HIGH",
                )

    # --- 5. MEMORY-BUNDLE INDEX LINE (#729) ---------------------------------
    # The scanner's concept-split row ends "AND add its index line (an extracted
    # concept with no index line is an orphan)". Until now that was advisory
    # English inside an evidence string: nothing verified the second half was
    # done, and an agent that followed the first half only produced #697's
    # documented failure — memories on disk, absent from the index, written but
    # never recallable. Nothing errors; the memory simply never loads.
    #
    # This makes the invariant CHECKABLE, which is what #699 can call rather
    # than re-deriving the reasoning from prose.
    #
    # DECOMPOSITION-SIDE ONLY, deliberately. The claim is "the split you were
    # just told to make must not orphan ITS OWN output" — every newly-created
    # concept in `results` must be reachable from an index. Orphan detection
    # over a WHOLE bundle (including files this split never touched) ships in
    # check-okf-conformance's health pass (bundle_graph.py, #669); pulling it in
    # here would silently widen this tool's contract. The two are complementary:
    # that pass audits the bundle as it stands, this one judges a single split at
    # the moment it is proposed.
    #
    # Reads the index from disk rather than from `results`, because the index
    # line is usually added to an index file the split did not otherwise touch —
    # requiring it to be passed as a result would make the common correct split
    # look like a failure.
    #
    # CLASSIFIED ON results[0], NOT `original`. Per the argument contract at the
    # top of this file, `original` is the PRE-split snapshot and is typically a
    # temp path (`git show HEAD:path > /tmp/before.md`) — which is never under
    # the bundle root, so classifying it would make this check silently never
    # fire. results[0] is the same logical file at its REAL path. Found by
    # running the fixture rather than by reading the code.
    if bundle_kind(results[0]) == "concept":
        # results[0] is the post-split original; the rest are what content moved
        # INTO. Only NEW concept files can be orphaned by this split.
        new_concepts = [p for p in results[1:] if bundle_kind(p) == "concept"]
        if new_concepts:
            root = _bundle_root()
            index_text = ""
            if os.path.isdir(root):
                for name in sorted(os.listdir(root)):
                    if not name.endswith(".md"):
                        continue
                    if not (
                        name == "MEMORY.md"
                        or name == "index.md"
                        or name.startswith("index-")
                    ):
                        continue
                    index_text += "\n".join(read_lines(os.path.join(root, name)))
            orphans = [p for p in new_concepts if os.path.basename(p) not in index_text]
            if orphans:
                findings += 1
                shown = "; ".join(os.path.basename(p) for p in orphans[:3])
                extra = len(orphans) - 3
                more = f" (+{extra} more)" if extra > 0 else ""
                emit(
                    original,
                    1,
                    "split-memory-orphan",
                    f"{len(orphans)} extracted concept(s) with no index line: "
                    f"{shown}{more} — an extracted concept absent from the index "
                    f"is written but never recallable; add its pointer line",
                    "HIGH",
                )

    if findings == 0:
        # The evidence names what it checked (#1495): a bare "237 LOC" was read
        # as the whole file when it excluded 40 test functions.
        n_test = len(orig_test_names)
        loc_note = (
            f" ({n_test} test unit(s) excluded from LOC)"
            if n_test and not orig_test_file
            else ""
        )
        unit_note = f" ({n_test} test)" if n_test else ""
        if preserved:
            unit_note += (
                f", {len(preserved)} test container(s) verified by their members"
            )
        emit(
            original,
            1,
            "split-verified",
            f"split is non-lossy: {orig_production} -> {result_production} production "
            f"LOC across {len(results)} file(s){loc_note}, all {len(orig_names)} "
            f"top-level unit(s) preserved{unit_note}, no dangling references",
            "HIGH",
        )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
