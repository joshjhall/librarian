"""okf-migrate — how move-concept reads and rewrites one markdown link.

Split from moves.py on size: moves.py decides WHICH files move and which index
lines are written, and this module decides what each link becomes. The bash twin
keeps both halves in moves.sh, under the same function names except follow_links,
which is inlined in its rewrite_inbound_links.

Nothing here writes. rewritten_target() asks the filesystem one question, whether
a link's target exists.

Python 3.11+.
"""

from __future__ import annotations

import os
import re

# A markdown link's target: the `(...)` of `[label](target)`. Deliberately not
# `\S` or `\w` — both are LITERALS in BSD grep, so the bash twin would match
# nothing on macOS while this matched everything, silently (CLAUDE.md § Runtime
# policy (3)). A negated class agrees across both dialects.
#
# A quoted title is read whole, because it may hold a `)` (#1762). It starts at the
# first blank before a quote, and a backslash escapes the quote that would close it.
# When it never closes, or something other than `)` follows, the link ends at the
# first `)`, as it does without a title.
LINK_RE = re.compile(
    r"""
    \[([^\]]*)\]
    \((
        (?:(?![ \t]["'])[^)])*
        [ \t](?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')[ \t]*
        |[^)]+
    )\)
    """,
    re.VERBOSE,
)

# A fenced code block delimiter. Same rule convert_wikilinks applies and for the
# same reason: a link inside a fence is SAMPLE TEXT. This repo's memories
# document link syntax constantly, and rewriting an example turns documentation
# of a format into a false claim about a bundle's contents.
FENCE_RE = re.compile(r"^[ \t]*(```|~~~)")

# Where a link's quoted title starts: the ` "Title"` of `[a](t.md "Title")`.
TITLE_RE = re.compile(r"[ \t]+[\"']")

# A suffix that is one whole quoted title and nothing else.
WHOLE_TITLE_RE = re.compile(r"""[ \t]+(["']).*\1""")


def split_target(target: str) -> tuple[str, str]:
    """TARGET as (path, suffix): the suffix is its `#section` and quoted title, if any.

    The split is at the first `.md#`, so a `#` inside a filename stays in the path.
    """
    found = TITLE_RE.search(target)
    title = target[found.start() :] if found else ""
    target = target.removesuffix(title)
    concept = re.fullmatch(r"(.*?\.md)(#.*)?", target)
    if concept:
        return (concept.group(1), (concept.group(2) or "") + title)
    path, mark, section = target.partition("#")
    return (path, mark + section + title)


def moved_to(target: str, here_rel: str, mapping: dict[str, str]) -> str:
    """Where the file TARGET names, read from HERE_REL, is moving; "" if it stays.

    A `#section` link names a part of a file, so it gets "" too. That keeps it from
    claiming an index entry or being sent to a directory's index.md, which has no
    such heading (#1743). A titled link gets "" as well. Split the suffix off first
    to follow either.
    """
    if "://" in target or not target.endswith(".md"):
        return ""
    if target.startswith("/"):
        old_rel = os.path.normpath(target.lstrip("/"))
    else:
        old_rel = os.path.normpath(os.path.join(os.path.dirname(here_rel), target))
    return mapping.get(old_rel, "")


def relative_to(dest: str, from_dir: str) -> str:
    """DEST, a bundle-relative path, as a link written in FROM_DIR.

    Not os.path.relpath: it resolves against the working directory, so a DEST above
    the bundle loses its leading `..` when the tool runs near the filesystem root.
    """
    ups = from_dir.split("/") if from_dir else []
    parts = [] if dest == "." else dest.split("/")
    while ups and parts and ups[0] == parts[0]:
        ups, parts = ups[1:], parts[1:]
    return "/".join([".."] * len(ups) + parts) or "."


def rewritten_target(
    target: str,
    here_rel: str,
    mapping: dict[str, str],
    root: str,
    new_here: str = "",
) -> str:
    """TARGET rewritten for the move set, or "" when it needs no change.

    NEW_HERE is the file the link will be read from, when that is not HERE_REL: the
    index a line is being copied into, or by default where HERE_REL itself moves.

    Handles BOTH live link forms, which is not a nicety: #671's wikilink-convert
    emits the `/`-rooted bundle-relative form, while this repo's MEMORY.md and
    index-*.md files were hand-written with plain relative targets. A rewriter
    that understood only one would leave every pointer in the other form
    dangling — and dangling index pointers are precisely the silent un-recall
    this transform exists to prevent.

    The OUTPUT form always matches the INPUT form, `#section` and title included.
    Converting link style is wikilink-convert's job (§6.1); a move transform that
    also restyled links would make its own diff unreviewable.
    """
    path, suffix = split_target(target)
    new_rel = moved_to(path, here_rel, mapping)
    new_here = new_here or mapping.get(here_rel, "")
    if path.startswith("/"):
        return "/" + new_rel + suffix if new_rel else ""
    if not new_rel:
        # The target stays. Its relative link still breaks when the file HOLDING it
        # moves (#1744). Only a target that exists is recomputed: a link that was
        # already broken, a URL and link-shaped prose keep their text.
        if not new_here or not path:
            return ""
        new_rel = os.path.normpath(os.path.join(os.path.dirname(here_rel), path))
        if not os.path.exists(os.path.join(root, new_rel)):
            return ""
    # The REFERRING file may itself be moving, so the relative link is recomputed
    # from where that file will LAND, not from where it sits now. Missing this
    # breaks exactly the links between two files that move together — the common
    # case when a whole bucket relocates at once.
    new_dir = os.path.dirname(new_here or here_rel)
    slash = "/" if path.endswith("/") else ""
    return relative_to(new_rel, new_dir) + slash + suffix


def follow_links(
    line: str, here_rel: str, mapping: dict[str, str], sub_dirs: set[str], root: str
) -> tuple[str, list[str]]:
    """LINE with EVERY link to a moved file repointed, and the sub-indexes used.

    SUB_DIRS holds the directories whose index.md now routes a relocated index
    line, and is empty when HERE_REL is not an index. A link to a concept in one
    of them names that SUB-INDEX (§8's routing: the root names the bucket, the
    bucket names its concepts), because the validator reports an index naming a
    nested concept directly as memory-dangling-index.

    EACH LINK IS DECIDED ON ITS OWN. Deciding once per line repointed only the
    first mover and left the others dangling (#1737).
    """
    used: list[str] = []

    def follow(match: re.Match[str]) -> str:
        target = match.group(2).strip()
        directory = os.path.dirname(moved_to(target, here_rel, mapping))
        sub_index = directory + "/index.md"
        # The sub-index itself names the arriving concept, never itself.
        if directory in sub_dirs and here_rel != sub_index:
            if directory not in used:
                used.append(directory)
            # Resolved from the index holding the link, not the bundle root (#1729).
            new_target = relative_to(sub_index, os.path.dirname(here_rel))
        else:
            new_target = rewritten_target(target, here_rel, mapping, root)
        # A code sample follows a concept that moves, but one naming a file that
        # stays is only an example of the syntax, so it keeps its text.
        stays = not moved_to(split_target(target)[0], here_rel, mapping)
        if stays and in_code_span(line, match.start(), match.end()):
            return match.group(0)
        if not new_target:
            return match.group(0)
        return "[" + match.group(1) + "](" + new_target + ")"

    return (LINK_RE.sub(follow, line), used)


def in_code_span(line: str, start: int, end: int) -> bool:
    """True when LINE[START:END] lies inside one inline code span.

    A span opens at a run of backticks and closes at the next run of the SAME
    length; a run that never closes is ordinary text.
    """
    runs = [(run.start(), len(run.group())) for run in re.finditer("`+", line)]
    i = 0
    while i < len(runs) and runs[i][0] < start:
        later = range(i + 1, len(runs))
        close = next((j for j in later if runs[j][1] == runs[i][1]), None)
        if close is None:
            i += 1
        elif runs[close][0] >= start:
            return runs[close][0] >= end
        else:
            i = close + 1
    return False


def titled_claim(
    line: str, match: re.Match[str], here_rel: str, mapping: dict[str, str]
) -> tuple[str, str]:
    """(new_rel, line) when MATCH, a titled link on LINE, may claim an entry.

    The link loses its title in the returned line. check-okf-conformance does not
    read a titled link, so an entry that kept it would leave its concept a
    memory-orphan (#1755). A link with a `#section` claims nothing, and neither does
    one in the destination index itself, whose line is already there. ("", "") then.
    """
    path, suffix = split_target(match.group(2).strip())
    if not WHOLE_TITLE_RE.fullmatch(suffix):
        return ("", "")
    new_rel = moved_to(path, here_rel, mapping)
    if not new_rel or here_rel == os.path.join(os.path.dirname(new_rel), "index.md"):
        return ("", "")
    link = "[" + match.group(1) + "](" + path + ")"
    return (new_rel, line[: match.start()] + link + line[match.end() :])


def entry_line(
    line: str, here_rel: str, new_rel: str, mapping: dict[str, str], root: str
) -> str:
    """LINE, read from the index HERE_REL, as NEW_REL's entry in its new index.

    The line keeps its prose, but it names ONE concept there. Its link to NEW_REL
    becomes the sibling filename, and a link to any other `.md` file becomes its
    label text: copied unchanged it would resolve from the wrong directory
    (memory-dangling-index), and made relative it would name that concept in a
    second index (memory-multi-index) (#1741). A relative link to anything else, such
    as a directory or an image, is recomputed from the new index's directory (#1755).
    """
    new_index = os.path.join(os.path.dirname(new_rel), "index.md")

    def localize(match: re.Match[str]) -> str:
        target = match.group(2).strip()
        path, suffix = split_target(target)
        if "://" in path:
            return match.group(0)
        if not path.endswith(".md"):
            moved = rewritten_target(target, here_rel, mapping, root, new_index)
            if not moved or in_code_span(line, match.start(), match.end()):
                return match.group(0)
            return "[" + match.group(1) + "](" + moved + ")"
        # Even inside a code span: that link may be the one that claimed this line,
        # and an entry that never names its concept would orphan it.
        if moved_to(path, here_rel, mapping) == new_rel:
            target = os.path.basename(new_rel) + suffix
            return "[" + match.group(1) + "](" + target + ")"
        # A link inside an inline code span is SAMPLE TEXT, like a fenced one.
        if in_code_span(line, match.start(), match.end()):
            return match.group(0)
        return match.group(1)

    return LINK_RE.sub(localize, line)
