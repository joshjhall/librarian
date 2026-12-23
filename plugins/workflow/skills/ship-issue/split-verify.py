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

from loc_attributes import (  # noqa: E402
    ATTR_TEST_RE,
    bare_attributes,
    read_attributes,
)
from loc_engine import UNIT_RE, Unit, find_test_lines  # noqa: E402
from py_line_kinds import (  # noqa: E402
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
from split_members import (  # noqa: E402
    lost_units,
    member_headers,
    nested_unit_keys,
    test_container_members,
    test_containers,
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
    """(production unit names, test unit names), top level only.

    A name can be in BOTH: `mod helpers` beside `#[cfg(test)] mod helpers`
    (#1586). See lost_units() for why the two must stay apart.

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
    return (
        set(u.name for u in units if not u.is_test),
        set(u.name for u in units if u.is_test),
    )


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
      is body, except the attribute a header line itself closes (#1612): that
      one is dropped from the line it opened on.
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
    # Headers are read from the folded lines (#1612), content from LINES.
    folded, opened = read_attributes(lines, lang, unit_rx)

    def column_zero(line: str) -> bool:
        return line[:1] not in (" ", "\t")

    def is_header(i: int) -> bool:
        return (
            unit_rx is not None
            and kinds[i] != TEXT
            and bool(unit_rx.match(bare_attributes(folded[i], lang)))
        )

    def opens_run(line: str) -> bool:
        # A one-line `@MainActor class X` holds more than attributes: -1.
        return line.startswith(("@", "#[")) and scan_attributes(line, lang, 0) >= 0

    def is_test_attribute(line: str) -> bool:
        return (
            attr_rx is not None
            and bool(attr_rx.search(bare_attributes(line, lang)))
            and scan_attributes(line, lang, 0) == 0
        )

    def scan_run(i: int, end: int) -> tuple[int, int]:
        """(first index after the run opened at I, first index of it that
        decorates a unit): lines before the second are body."""
        depth = scan_attributes(lines[i], lang, 0)
        j = i + 1
        while j < end and not is_header(j):
            if depth == 0 and not opens_run(lines[j]):
                return j, j
            after = scan_attributes(lines[j], lang, depth)
            if after < 0:
                return j, j
            depth = after
            j += 1
        if j >= len(lines) or not is_header(j):
            return j, j
        if depth == 0:
            return j, i
        # A folded header line closes the attribute the run is still in. A
        # bracket quoted in an earlier one leaves DEPTH above 0, so DEPTH cannot
        # tell where that one opened, but OPENED can.
        return j, max(i, opened[j]) if j in opened else j

    for u, start, end in test_containers(lines, lang, units):
        body = out.setdefault(u.name, [])
        i = start
        while i < end:
            # A run is taken or dropped WHOLE, never re-opened at its second
            # line, as the bash buffer does.
            j = keep = i + 1
            if opens_run(lines[i]):
                j, keep = scan_run(i, end)
            for k in range(i, keep):
                line = lines[k]
                if is_header(k) or (column_zero(line) and is_test_attribute(line)):
                    continue
                t = significant_line(line)
                if t is not None:
                    body.append(t)
            i = j
    return out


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


WORD_RE = re.compile(r"[A-Za-z0-9_]")


def mark_moved_tests(
    lines: list[str], units: list[Unit], prod_names: set[str], prod_lines: set[str]
) -> list[Unit]:
    """UNITS of a result at a test path, with its test code marked (#1498).

    The original was measured as a production file, so its test code is out of
    its LOC. A unit the original did not count as production (a helper out of
    `mod tests`, or from under a `# --- tests ---` banner) is test code here. So
    is a line ahead of the first unit that the original did not count as
    production: a `use super::*;` or an `import pytest`. Production code that
    moved here still counts, because moving it is not a loss. So does an import
    line that both files keep, which SPLIT_LOC_TOLERANCE covers as in any split.

    A line of punctuation only (`});`) recurs everywhere, so its text says nothing
    about where it came from: it goes with the line before it. Any other line
    whose exact text is also in the original's production code still counts.

    Matched by bare name, so a helper out of `mod tests` that shares its name with
    a production unit still counts. That cannot verify a lossy split: such a
    member never vouches for its container, which is then reported as lost.
    """
    for u in units:
        u.is_test = u.is_test or u.name not in prod_names
    first = units[0].start if units else len(lines) + 1
    marked = list(units)
    if not units:
        # measure() runs a test-region marker to the next unit. This empty one
        # past the end keeps it from stopping at a preamble unit added below.
        marked.append(Unit("", first))
        marked[0].end = len(lines)
    counts = False
    for i in range(1, first):
        line = lines[i - 1]
        if line.strip(" \t\r"):
            counts = line in prod_lines and (counts or bool(WORD_RE.search(line)))
        if not counts:
            u = Unit("", i)
            u.is_test = True
            marked.append(u)
    return marked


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
    # Does a result's test PATH make its unmarked units tests (#1586)? Moving
    # tests under tests/ drops their `#[cfg(test)]`, so yes, unless the original
    # was a test file, whose production helpers move to test paths too. Asked of
    # ALL results rather than results[0], so argument order cannot flip it: a
    # production original always keeps a result at a non-test path.
    path_marks_tests = not is_test_file(original) and not all(
        is_test_file(path) for path in results
    )
    orig_measure = measure(orig_lines, orig_lang, orig_units, orig_test_file)
    # String text is not a unit on EITHER side (#1569); only LOC reads the raw
    # segmentation. An original that does not scan cleanly blanks nothing, so
    # its raw names stay demanded: an over-report, never a hidden loss.
    orig_kinds = line_kinds(orig_lines, orig_lang)
    orig_code = without_text(orig_lines, orig_kinds)
    orig_code_units = find_units(orig_code, orig_lang)
    orig_prod_names, orig_test_names = unit_names(orig_code, orig_lang)
    orig_names = orig_prod_names | orig_test_names
    orig_test_at = find_test_lines(orig_lines, orig_lang, orig_units)
    orig_prod_lines = {
        line for i, line in enumerate(orig_lines, start=1) if i not in orig_test_at
    }
    # The units LOC counted as production. Not orig_prod_names: a helper under a
    # test-region banner carries no test mark of its own, so it is in there.
    orig_counted_names = {u.name for u in orig_units if u.start not in orig_test_at}

    # --- gather the result side ---------------------------------------------
    result_production = 0
    result_prod_names: set[str] = set()
    result_test_names: set[str] = set()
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
        # LIKE WITH LIKE (#1498): the original left its test code out of LOC, so a
        # result at a test path does too, or moved tests would mask an equal
        # production loss. See mark_moved_tests(). Markdown has no test units, so
        # its sections under tests/ or spec/ stay counted.
        moved_tests = tf and not orig_test_file and lang not in ("", "md")
        if moved_tests:
            units = mark_moved_tests(lines, units, orig_counted_names, orig_prod_lines)
        result_production += measure(lines, lang, units, tf and not moved_tests)[
            "production"
        ]
        result_tokens |= referenced_tokens(lines)
        if lang != "md":
            kinds = line_kinds(lines, lang)
            # String text could pose as a unit or a member here, so supply
            # nothing: such a file is a syntax error, and "lost" is the loud
            # answer (#1560, #1569).
            if UNKNOWN in kinds:
                continue
            code = without_text(lines, kinds)
            prod_names, test_names = unit_names(code, lang)
            if tf and path_marks_tests:
                prod_names, test_names = set(), prod_names | test_names
            result_prod_names |= prod_names
            result_test_names |= test_names
            code_units = find_units(code, lang)
            keys = [u.name for u in code_units]
            for key in keys + nested_unit_keys(code, lang, code_units, kinds):
                result_keys[key] = result_keys.get(key, 0) + 1

    result_names = result_prod_names | result_test_names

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
    # A production unit of the same name is not the container surviving (#1586).
    preserved = {
        name
        for name, members in containers.items()
        if name not in (result_test_names if name in orig_prod_names else result_names)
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
    lost_shown = lost_units(
        (orig_prod_names, orig_test_names),
        (result_prod_names, result_test_names),
        preserved,
    )
    lost = sorted(lost_shown)
    if lost:
        findings += 1
        shown = ", ".join(lost_shown[name] for name in lost[:5])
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
    for name in lost:
        # Deliberate UNDER-report (#1586): when the other kind still defines the
        # name, that definition is itself a token, so a caller of the lost unit
        # cannot be told from it. Check 2's row still names the lost unit.
        if name in result_names:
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
