"""tracks_body — what an issue's body text says: paths, dependencies, source (#1646).

Text in, facts out: nothing here calls a forge. Split out of tracks_meta.py.
"""

from __future__ import annotations

import re

# No #0, and at most 9 digits: neither is an issue, and int() refuses a huge run.
_REF = r"#([1-9]\d{0,8})\b"
# Lines that are a block by themselves: blank, heading, rule or heading underline, table
# row, fence, comment. A list item or an HTML tag starts a block that may go on.
_LINE_BLOCK = re.compile(
    r"[ \t>]*(?:\r?$|#{1,6}(?:[ \t]|\r?$)|([-*_])(?:[ \t]*\1){2,}[ \t]*\r?$"
    r"|(?:-+|=+)[ \t]*\r?$|\||```|~~~|<!--)"
)
_BLOCK_START = re.compile(
    r"[ \t>]*(?:(?:[-+*]|\d{1,9}[.)])(?:[ \t]|\r?$)|</?(?:blockquote|center"
    r"|details|div|h[1-6]|hr|li|ol|p|pre|summary|table|tbody|td|th|thead|tr|ul)\b)",
    re.I,
)
_QUOTED = re.compile(r"[ \t]*>")
# Emphasis marks. `_unmarked` removes them first, so no `_DEP*` or `_SOURCE` pattern
# handles them. `keep` stays: an escaped backtick or backslash, so that it opens no
# code span; a code span; a line of marks alone, which is a rule (`***`) and ends a
# list; or a `* ` bullet. An underscore inside a word stays too.
_EMPHASIS = re.compile(
    r"(?P<keep>\\[\\`]|(?<!`)(?P<ticks>`+)(?!`)(?s:.+?)(?<!`)(?P=ticks)(?!`)"
    r"|^[ \t]*[*_][*_ \t]*(?=\r?$)|^[ \t]*\*(?=[ \t]))"
    r"|\*+|(?<!_)_+\b|\b_+",
    re.M,
)
# Stars around the end of a word, as in `cross*refs*`. Not `note**Refs #5**`, where
# they open a phrase, and not after a digit: `Refs #5**now**` still names #5. In
# `note**Refs** #5` they wrap the end of a word too, so it names no source.
_STAR_IN_WORD = re.compile(r"(?<=[^\W\d])\*+(?=\w+:?\*)")
_DEP = re.compile(r"\b(?:blocked[ -]by|depends[ -]on)[: \t]*", re.I)
# References joined by commas and `and`, which may sit on either side of a line break.
_DEP_RUN = re.compile(r"(?:[ \t]|,\s*|\s*\band\b\s*(?=#\d)|#\d{1,9}\b)*", re.I)
_PARAGRAPH_END = re.compile(r"\n[ \t\r]*\n")
_BULLET = r"(?:(?:[-*+]|\d+[.)])[ \t]+)"
_BOX = r"(?:\[[ xX]\][ \t]+)?(?=#\d)"
# The first line under the phrase, and each line after it. Past a blank line only a
# bullet continues the list: `#2 was the first report` there is a new paragraph.
_DEP_ITEM = re.compile(rf"\s*{_BULLET}?{_BOX}")
_DEP_NEXT = re.compile(
    rf"(?:\n[ \t]*(?:{_BULLET}|and[ \t]+)?|\s*{_BULLET}){_BOX}", re.I
)
# What leaves an inline run open, so that the lines below continue it: a trailing
# comma, `and`, or both.
_DEP_OPEN = re.compile(r"[ \t]*(?:,[, \t\r]*(?:and\b)?|and\b)[ \t\r]*", re.I)
# In order of how clearly the phrase names a source. `Refs` is last because it is
# also used for loose cross-references.
_SOURCE = [
    re.compile(r"\bfollow-?\s?up\s+(?:of|to|from)\s+(?:PR\s+)?" + _REF, re.I),
    re.compile(r"\bdeferred\s+from\s+(?:PR\s+)?" + _REF, re.I),
    re.compile(r"\bfound\s+(?:in|on|by|while|during)\b[^.\n#]{0,60}" + _REF, re.I),
    # `**Refs**: #5` has a space before its colon once the marks are gone.
    re.compile(r"\brefs(?: ?:)?\s+(?:PR\s+)?" + _REF, re.I),
]
# Bounded and anchored, so one long word is not rescanned from each letter.
_URL = re.compile(r"\b\w{1,32}://\S+")
_EXT = "sh|py|js|mjs|cjs|ts|tsx|jsx|md|yml|yaml|json|jsonl|toml|css|html|rs|go|rb|swift"
_PATH = re.compile(
    rf"(?<![\w./-])(?:[\w.-]+/)+(?:[\w.-]*\w)?|(?<![\w./-])[\w.-]*\w\.(?:{_EXT})\b"
)


def body_paths(body: str) -> frozenset[str]:
    """Repo paths the body names: `dir/`, `dir/file`, or a bare `file.ext`."""
    found = set()
    for token in _PATH.findall(_URL.sub(" ", body)):
        token = token.removeprefix("./")
        # Prose such as `and/or` is not a path: require a file extension, or a
        # trailing slash marking a directory.
        # `plugins/` alone would overlap nearly every issue, so a directory needs
        # two levels to say anything.
        deep = token.endswith("/") and token.count("/") > 1
        if deep or re.search(rf"\.(?:{_EXT})$", token):
            found.add(token)
    return frozenset(found)


def _blocks(body: str) -> list[str]:
    """The body cut where Markdown starts a new block. No code span crosses a cut."""
    blocks = [""]
    alone = quoted = False
    for line in body.splitlines(keepends=True):
        was_alone, was_quoted = alone, quoted
        alone, quoted = bool(_LINE_BLOCK.match(line)), bool(_QUOTED.match(line))
        opens_quote = quoted and not was_quoted
        if alone or was_alone or opens_quote or _BLOCK_START.match(line):
            blocks.append("")
        blocks[-1] += line
    return blocks


def _unmarked(body: str) -> str:
    """The body with a space in place of each run of emphasis marks."""
    # A space, not nothing: `word**Blocked by` must not become one word.
    return "".join(
        _EMPHASIS.sub(lambda m: m["keep"] or " ", block) for block in _blocks(body)
    )


def body_deps(body: str) -> frozenset[int]:
    """Issues named after "Blocked by" or "Depends on", inline or as a list."""
    body = _unmarked(body)
    found: set[int] = set()
    listed = 0  # where the last list ended; a phrase before it is inside that list
    for phrase in _DEP.finditer(body):
        stop = _PARAGRAPH_END.search(body, phrase.end())
        run = _DEP_RUN.match(body, phrase.end(), stop.start() if stop else len(body))
        found.update(int(n) for n in re.findall(_REF, run[0]))
        if phrase.start() < listed:
            continue
        refs = run[0].rstrip(", \t\r\n")
        is_open = _DEP_OPEN.match(body, run.start() + len(refs))
        if is_open:  # `Depends on #1,` or `Depends on #1 and`, then bullets
            item = _DEP_NEXT.match(body, is_open.end())
        elif "#" not in refs and body[run.end() : run.end() + 1] in ("\n", "\r"):
            item = _DEP_ITEM.match(body, run.end())
        else:
            continue
        while item:
            # An item is one line: a run past a trailing comma would eat the next
            # item. The rest of the line may mention other issues in passing.
            end = body.find("\n", item.end())
            listed = end if end >= 0 else len(body)
            run = _DEP_RUN.match(body, item.end(), listed)
            found.update(int(n) for n in re.findall(_REF, run[0]))
            item = _DEP_NEXT.match(body, end) if end >= 0 else None
    return frozenset(found)


def body_source(body: str) -> int | None:
    """The issue or PR this one came from, by the clearest phrase that names one."""
    # `cross*refs* #5` is one word, not `Refs #5`. An underscore keeps it one.
    body = _unmarked(_STAR_IN_WORD.sub("_", body))
    for pattern in _SOURCE:
        match = pattern.search(body)
        if match:
            return int(match.group(1))
    return None


def _same(a: str, b: str) -> bool:
    if a == b:
        return True
    short, long = sorted((a, b), key=len)
    if short.endswith("/"):
        return long.startswith(short) or f"/{short}" in f"/{long}"
    return long.endswith(f"/{short}")


def overlap(a: frozenset[str], b: frozenset[str]) -> int:
    """How many of ``a``'s paths touch ``b``.

    A body often names a file without its directory, so `x.sh` matches
    `dir/x.sh`, and `dir/` matches everything below it.
    """
    return sum(1 for p in a if any(_same(p, q) for q in b))
