"""okf-migrate — the apply step: the only code in this skill that writes.

Split from migrate.py on size (#1048). migrate.py plans the edits and owns the
command line; this module checks them, writes them and renames the moved files.
The bash twin keeps both halves in migrate.sh.

AN UNREADABLE FILE STOPS THE APPLY before anything is written. Planning is the
tolerant half: transforms.read_lines answers [] there. Do not swap the two.

This module never imports migrate.py, which imports it.

Python 3.11+.
"""

from __future__ import annotations

import os
import subprocess
import sys

from transforms import Edit


# NOT transforms.read_lines, which answers [] for an unreadable file. That suits a
# plan, where no lines means no edits, but the apply path WRITES what it read:
# there an unreadable index was replaced by only the lines being added (#1727).
def read_lines_or_raise(path: str) -> list[str]:
    r"""PATH's lines under grep's line model: split on `\n` ONLY (#980).

    `newline=""` disables universal-newline translation. Without it a lone `\r`
    is rewritten to `\n` by read() BEFORE any split can see it, so even
    `.split("\n")` reports two lines where `grep -n` reports one -- and the bash
    twin reaches every line through grep. str.splitlines(), which this replaced,
    additionally splits on `\x0b`, `\x0c`, `\x1c`-`\x1e` and U+2028/2029, none of
    which grep treats as a separator. The trailing empty from a final newline is
    dropped so the count matches `grep -n` at both ends.

    Raises OSError on an unreadable path; a caller that can tolerate one catches it.
    """
    with open(path, "r", encoding="utf-8", errors="replace", newline="") as fh:
        lines = fh.read().split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return lines


def fail(message: str, code: int = 1) -> int:
    """Print an actionable TOOL-side error and return the non-zero code."""
    sys.stderr.write("ERROR: " + message + "\n")
    return code


def tree_is_dirty(root: str) -> tuple[bool, str]:
    """(dirty, detail) for the git tree containing ROOT.

    A NON-REPO IS NOT DIRTY. This tool migrates any repo's bundle, including a
    plain directory that is not under version control at all, and refusing there
    would make the safety gate a portability bug. The gate exists so an applied
    change is reviewable as a diff; where there is no git there is no diff to
    muddy.

    `-C <root>` IS LOAD-BEARING: git is run inside the BUNDLE's directory, not
    the caller's. Without it the status is taken in whatever repo the process
    happens to sit in, so a bundle passed as an absolute path elsewhere is
    checked against the WRONG tree — and when that path lies outside the current
    repo, git errors, the error reads as "not a repo", and the gate silently
    passes a genuinely dirty bundle. Measured: the gate reported clean for a
    dirty fixture bundle whenever the caller's cwd was a different repository,
    which is the normal case for a tool whose whole purpose is running against
    someone else's bundle.
    """
    try:
        proc = subprocess.run(
            ["git", "-C", root, "status", "--porcelain", "--", "."],
            capture_output=True,
            text=True,
            check=False,
        )
    except OSError:
        return (False, "")
    if proc.returncode != 0:
        return (False, "")
    out = proc.stdout.strip()
    return (bool(out), out)


def under_root(path: str, root: str) -> bool:
    """True when PATH resolves to a location inside ROOT.

    RESOLVED, not lexical: `os.path.realpath` expands every symlink in the path,
    which is the point — a lexically-fine `<root>/x.md` that is a symlink to
    `/etc/x` is not inside the bundle in any sense that matters to a writer.

    `os.path.realpath` rather than the GNU-only `realpath -m` its bash twin
    cannot use; the twin's own note records that trap (#932).
    """
    real_root = os.path.realpath(root)
    real_path = os.path.realpath(path)
    return real_path == real_root or real_path.startswith(real_root + os.sep)


def _with_ending(line: str, crlf: bool) -> str:
    """LINE carrying the `\\r` of a CRLF terminator when CRLF, else without one.

    read_lines_or_raise splits on `\\n` only, so a CRLF line keeps its `\\r` as content.
    """
    return line.removesuffix("\r") + ("\r" if crlf else "")


def _is_unterminated(path: str) -> bool:
    """True when PATH's last line has no newline (an empty file has no line).

    A read error propagates: answering False would write a bare LF unnoticed.
    """
    with open(path, "rb") as fh:
        data = fh.read()
    return bool(data) and not data.endswith(b"\n")


def non_directory_parent(path: str) -> str:
    """The nearest ancestor of `path` that exists but is not a directory, or "".

    A regular file or a dangling symlink where a directory belongs makes
    makedirs fail, and it runs once writing has begun.
    """
    parent = os.path.dirname(path)
    while parent and not os.path.isdir(parent):
        if os.path.lexists(parent):
            return parent
        parent = os.path.dirname(parent)
    return ""


def climbs(path: str, root: str) -> bool:
    """True when PATH, a path under ROOT, holds a `..` component below ROOT.

    The root check resolves the nearest EXISTING ancestor, so it cannot see a
    `..` after a directory that does not exist yet: `<root>/new/../../x` passes
    it and is written outside. Every transform normalizes its paths, so refusing
    one costs nothing. ROOT itself may hold a `..`: the caller chose it.
    """
    return ".." in path.removeprefix(root).split(os.sep)


def apply_edits(edits: list[Edit], allowlist: set, root: str) -> int:
    """Write EDITS, refusing any path not in ALLOWLIST or not under ROOT.

    THE ALLOWLIST IS THE PLAN (AC7). A transform that discovered a new file
    between plan and apply is a bug, not a permitted widening, so the refusal is
    a hard error rather than a skip: silently writing more than was reviewed is
    exactly what the plan/apply split exists to prevent.

    THE ROOT CHECK IS THE SECOND, INDEPENDENT HALF, and it is the one that can
    actually fail. The allowlist is derived from these same edits by the caller,
    so on its own it is a tautology — it documents the contract without
    enforcing it. The resolved-root check enforces a claim the caller cannot
    launder: whatever a transform nominated, a write that would land outside the
    bundle is refused. Both are kept: the allowlist states the contract at the
    boundary a future caller might pass a wider set through, the root check
    holds the line today.

    Edits are applied per file, highest line first, so an insert cannot shift
    the line numbers of edits not yet applied.
    """
    # PRE-FLIGHT: EVERY edit is validated before ANY of them is written.
    #
    # "Partial application is not a thing" (contract.md) is a claim about the
    # whole apply, and a check that runs when its own edit's turn comes cannot
    # make it. move-concept is what forced this: renames run LAST (a link rewrite
    # must read the file at its old path), so a destination check inside the
    # rename loop fired only after every link rewrite had already been written to
    # disk. Measured: a taxonomy rule spelled `= ../../../escaped` exited 2 with
    # the right message and left the bundle's links rewritten to point outside
    # it — a refusal that had already done most of the damage.
    for edit in edits:
        # A SYMLINK IS NEVER WRITTEN THROUGH, as in the bash twin. The walk below
        # cannot see a DANGLING one: it does not "exist", so the walk checks its
        # in-root parent, and open() would then create the target outside.
        if edit.kind != "move" and os.path.islink(edit.path):
            return fail(
                "apply refused: "
                + edit.path
                + " is a symlink — refusing to write through it",
                2,
            )
        # Resolved through the nearest EXISTING ancestor: move-concept creates
        # `<root>/<dir>/index.md` for a directory that does not exist yet, so
        # requiring the path itself to resolve would refuse a legitimate
        # in-bundle create. Still fail-closed — an escaping path resolves
        # outside the root no matter how much of it exists.
        anchor = edit.path
        while anchor != root and not os.path.exists(anchor):
            parent = os.path.dirname(anchor)
            if not parent or parent == anchor:
                break
            anchor = parent
        if not under_root(anchor, root):
            return fail(
                "apply refused: "
                + edit.path
                + " resolves outside the bundle root "
                + root
                + " — refusing to write through it",
                2,
            )
        if edit.path not in allowlist:
            return fail(
                "apply refused: " + edit.path + " is not in the reviewed plan", 2
            )
        written = os.path.join(root, edit.new) if edit.kind == "move" else edit.path
        blocker = non_directory_parent(written)
        if blocker:
            return fail(
                "apply refused: "
                + blocker
                + " is not a directory — refusing to write under it",
                2,
            )
        if edit.kind == "move":
            # THE DESTINATION IS THE NEW SURFACE A MOVE INTRODUCES — every other
            # transform only ever writes a path that already existed in the bundle.
            # It is where a taxonomy rule spelled `= ../../etc` would aim, so it is
            # resolved through its nearest EXISTING ancestor (the directory itself
            # need not exist yet) and required to land under the root.
            probe = os.path.dirname(os.path.join(root, edit.new)) or root
            while probe != root and not os.path.isdir(probe):
                parent = os.path.dirname(probe) or root
                if parent == probe:
                    break
                probe = parent
            if not under_root(probe, root):
                return fail(
                    "apply refused: "
                    + edit.new
                    + " resolves outside the bundle root "
                    + root
                    + " — refusing to move through it",
                    2,
                )
        if climbs(written, root):
            return fail(
                "apply refused: " + written + " holds a `..` — refusing to follow it",
                2,
            )

    by_file: dict[str, list[Edit]] = {}
    moves: list[Edit] = []
    for edit in edits:
        if edit.kind == "move":
            moves.append(edit)
            continue
        by_file.setdefault(edit.path, []).append(edit)

    # RENDER EVERY FILE, THEN WRITE. A read that fails on a later file must not
    # leave the earlier ones already rewritten (contract.md: no partial apply).
    rendered: dict[str, str] = {}
    for path in sorted(by_file):
        group = by_file[path]
        creates = [e for e in group if e.kind == "create"]
        if creates:
            rendered[path] = creates[0].new
            continue
        lines = read_lines_or_raise(path)
        # THE FILE'S OWN LINE ENDING, read from its first line (#1727). An
        # inserted line takes it; a replaced line keeps the ending of the line it
        # replaces, so a mixed file is not normalized behind the plan's back.
        crlf = bool(lines) and lines[0].endswith("\r")
        if crlf and _is_unterminated(path):
            # The write below terminates the last line, so it needs its `\r` too.
            lines[-1] = _with_ending(lines[-1], True)
        for edit in sorted(group, key=lambda e: e.line, reverse=True):
            idx = edit.line - 1
            if edit.kind == "replace-line":
                if 0 <= idx < len(lines):
                    lines[idx] = _with_ending(edit.new, lines[idx].endswith("\r"))
            elif edit.kind == "insert-line":
                lines.insert(min(max(idx, 0), len(lines)), _with_ending(edit.new, crlf))
            elif edit.kind == "insert-block":
                # SEVERAL lines as ONE edit. move-concept appends a whole ordered
                # block this way because N separate appends interleave — edits
                # apply highest-line-first against a growing list, so len+1,
                # len+2, len+3 do not land in that order. The distinct KIND (not
                # a payload convention) is what keeps a line whose content holds
                # the two characters `\n` from being split.
                at = min(max(idx, 0), len(lines))
                for offset, piece in enumerate(edit.new.split("\n")):
                    lines.insert(at + offset, _with_ending(piece, crlf))
        rendered[path] = "\n".join(lines) + "\n"

    for path, text in rendered.items():
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(text)

    # RENAMES RUN LAST, after every link rewrite. A rewrite reads the file at
    # its OLD path, so renaming first would leave those edits pointed at a path
    # that no longer exists — the edits would silently no-op and every inbound
    # link would be left dangling, which is the exact failure this transform
    # exists to prevent.
    return apply_moves(moves, root)


def apply_moves(moves: list[Edit], root: str) -> int:
    """Rename each moved concept, preserving git history where there is any.

    `git mv` RATHER THAN delete+create (AC7), because the history is the reason
    a memory can be trusted: `git log --follow` on a relocated concept must still
    reach the commit that explains why it was written. A delete+create severs
    that at exactly the moment the file becomes hardest to place.

    A NON-REPO FALLS BACK TO os.rename, the same line tree_is_dirty draws: this
    tool migrates any repo's bundle including a plain directory under no version
    control, and refusing there would make a history guarantee into a
    portability bug. A `git mv` that fails for any other reason also falls back —
    the move is the contract, the history is the bonus.
    """
    for edit in sorted(moves, key=lambda e: e.old):
        src = edit.path
        dest = os.path.join(root, edit.new)
        if not os.path.exists(src):
            continue
        os.makedirs(os.path.dirname(dest) or root, exist_ok=True)
        moved = False
        try:
            proc = subprocess.run(
                ["git", "-C", root, "mv", "--", edit.old, edit.new],
                capture_output=True,
                text=True,
                check=False,
            )
            moved = proc.returncode == 0
        except OSError:
            moved = False
        if not moved:
            os.rename(src, dest)
    return 0
