"""Which members a unit holds, and under what key (#1570).

split-verify lets a vanished test container (an inline Rust test module, a py
`class Test...`, a Swift XCTestCase class) count as preserved when every member
it held survives. This module is both sides of that match:
test_container_members() is the demand, read from the original, and
nested_unit_keys() is the supply, read from the results. They live together
because they must key a nested member the same way, or an intact move would not
match.

The bash twins are test_container_members() and nested_units() in
split-verify.sh; tests/validate-split-verify.sh pins the two runtimes against
each other.
"""

from __future__ import annotations

import re

from loc_attributes import bare_attributes, fold_attributes
from loc_engine import (
    COMMENT_RE,
    RESERVED_UNIT_NAME,
    TEST_REGION_RE,
    UNIT_RE,
)
from py_line_kinds import CODE, TEXT, line_kinds

# A test CONTAINER's header, per language: one top-level test unit whose tests
# are indented members (#1497 rs, #1509 py/swift). The test mark itself is read
# from Unit.is_test (TEST_UNIT_RE / ATTR_TEST_RE), never re-matched here, so
# "what is a test" stays single-sourced; these only say which test units hold
# members rather than being one test.
#   rs    — `mod NAME`, with an optional visibility and same-line attributes.
#   py    — `class Test…:` (TEST_UNIT_RE["py"] already demands the Test prefix).
#   swift — `class NAME: … XCTestCase`. The name must be followed by `:`, so a
#           `class func testX()` modifier spelling is never a container.
TEST_CONTAINER_HEADER_RE = {
    "rs": re.compile(
        r'^(?:#\[(?:[^\]"]|"(?:[^"\\]|\\.)*")*\][ \t]*)*'
        r"(?:pub(?:\([a-z:_ ]+\))?[ \t]+)?mod[ \t]+"
    ),
    "py": re.compile(r"^class[ \t]"),
    "swift": re.compile(
        r"(?:^|[ \t])class[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*:[^{]*XCTestCase"
    ),
}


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
    (#1546; see split-verify's test_container_body for the shapes that are not).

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
    folded = fold_attributes(lines, lang, UNIT_RE.get(lang))
    for u in units:
        header = folded[u.start - 1]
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
    behind both the member keys and split-verify's container_view(), so the two cannot
    disagree on which member the move makes top-level (#1537). KINDS is
    line_kinds() of the whole file: a statement closes the levels it dedents out
    of, and string text is never a header (#1560).
    """
    rx = UNIT_RE[lang]
    reserved = RESERVED_UNIT_NAME.get(lang, ())
    found: list[tuple[int, str, list[str]]] = []
    # (indent, name) of the open ancestors, outermost first (#1536).
    stack: list[tuple[str, str]] = []
    folded = fold_attributes(lines, lang, rx)
    for i in range(start, end):
        line = folded[i]
        # Indented means led by a space or tab, the bash twin's `^[ \t]`
        # (#1536): str.isspace() would also take a form feed.
        if line[:1] not in (" ", "\t") or kinds[i] == TEXT:
            continue
        body = line.lstrip(" \t")
        indent = line[: len(line) - len(body)]
        if kinds[i] == CODE:
            close_levels(stack, indent)
        m = rx.match(bare_attributes(body, lang))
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
    The body-line clause in split-verify's main() already catches a member
    dropped outright; the qualified key is what catches one whose lines
    SURVIVE outside its parent (a bare top-level `fn new`, or `new` inside
    `impl Other`), which the content check cannot see.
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


def lost_units(
    orig: tuple[set[str], set[str]],
    result: tuple[set[str], set[str]],
    preserved: set[str],
) -> dict[str, str]:
    """Every lost top-level name, mapped to how the evidence shows it (#1586).

    ORIG and RESULT are (production names, test names). A name only one kind
    held is lost when no result unit has it and it is not PRESERVED (a test
    container vouched for by its members).

    A name BOTH kinds held before the split (`mod helpers` beside a
    `#[cfg(test)] mod helpers`) is two demands, and one survivor must not settle
    both: production needs a production unit of that name, and test needs a test
    unit or PRESERVED. Shown as `helpers (production)` or `helpers (test)` when
    one side is lost, since the name itself may still be there.

    KNOWN over-report: a test unit that lost its test mark in a file no path
    rule calls a test reads as production, so its test side stays lost.

    KNOWN over-report: a snapshot of a test file that moved something to a
    non-test path looks like a production original to the callers, so an
    unmarked production unit left at a test path reads as test.
    """
    production, test = orig
    shared = production & test
    lost: dict[str, str] = {}
    for name in production | test:
        if name not in shared:
            if name not in result[0] | result[1] | preserved:
                lost[name] = name
            continue
        no_production = name not in result[0]
        no_test = name not in result[1] | preserved
        if no_production and no_test:
            lost[name] = name
        elif no_production or no_test:
            lost[name] = f"{name} ({'production' if no_production else 'test'})"
    return lost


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
    folded = fold_attributes(lines, lang, rx)
    for u in units:
        keys: list[str] = []
        stack: list[tuple[str, str]] = []
        tabs = spaces = False
        for i in range(u.start, u.end):
            line = folded[i]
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
            m = rx.match(bare_attributes(body, lang))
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
