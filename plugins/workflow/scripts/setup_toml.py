"""setup_toml: change single keys in TOML text and leave the rest alone (#1385).

Python's tomllib only reads. librarian-setup.py needs an edit that keeps the user's
comments and layout, so this works on the lines of the text. It knows enough TOML to
find a statement, and refuses a layout it cannot edit. The caller re-reads the result
with the loader, so a wrong edit is caught before anything is written.
"""

from __future__ import annotations

import json
import re
import tomllib
from dataclasses import dataclass

NEW_FILE = "schema_version = 1\n"
WIDTH = 80


class CannotEdit(Exception):
    """The layout of the file is one this module does not edit."""


@dataclass(frozen=True)
class Statement:
    """Lines [start, end) of the text: one table header, or one key and its value."""

    start: int
    end: int
    table: str  # the table in effect, "" before the first header
    header: bool
    data: dict[str, object]


def quote(text: str) -> str:
    """A basic string. JSON's escapes are all valid TOML ones."""
    return json.dumps(text, ensure_ascii=False)


def render(value: str | list[str], bare: bool) -> str:
    """The TOML for a value as the loader holds it. ``bare`` is an int or a bool."""
    if isinstance(value, str):
        return value if bare else quote(value)
    line = "[" + ", ".join(quote(item) for item in value) + "]"
    if len(line) <= WIDTH:
        return line
    return "[\n" + "".join(f"  {quote(item)},\n" for item in value) + "]"


def _parse(lines: list[str]) -> dict[str, object] | None:
    try:
        return tomllib.loads("\n".join(lines))
    except tomllib.TOMLDecodeError:
        return None


def statements(lines: list[str]) -> list[Statement]:
    """Every statement. Walking them keeps a string's text from passing for a key."""
    found: list[Statement] = []
    table = ""
    at = 0
    while at < len(lines):
        bare = lines[at].strip()
        if not bare or bare.startswith("#"):
            at += 1
            continue
        header = bare.startswith("[")
        end = at + 1
        data = _parse(lines[at:end])
        while data is None and end < len(lines) and not header:
            end += 1
            data = _parse(lines[at:end])
        if data is None:
            raise CannotEdit(f"line {at + 1} is not a statement this can read")
        if header:
            table = next(iter(data))
        found.append(Statement(at, end, table, header, data))
        at = end
    return found


def _find(found: list[Statement], table: str, name: str) -> Statement | None:
    """The one statement that sets table.name, and nothing else."""
    for item in found:
        if item.header:
            continue
        if item.table == table and name in item.data:
            return item
        if item.table == "" and table in item.data:
            body = item.data[table]
            if isinstance(body, dict) and name in body:
                if len(body) > 1:
                    raise CannotEdit(f"{table} is an inline table")
                return item
    return None


def _comments(lines: list[str], item: Statement) -> list[str]:
    """Each comment in a statement, with the space before it.

    A # starts a comment when the statement means the same without the rest of its line.
    """
    found = []
    body = lines[item.start : item.end]
    for row, line in enumerate(body):
        for at, char in enumerate(line):
            if char != "#":
                continue
            if _parse([*body[:row], line[:at], *body[row + 1 :]]) == item.data:
                found.append(line[len(line[:at].rstrip()) :])
                break
    return found


def _split(text: str) -> tuple[list[str], list[str]]:
    """The lines of TEXT with their own endings, and the same lines without them."""
    raw = re.findall(r"[^\n]*\n|[^\n]+", text)
    return raw, [line.removesuffix(_ending(line)) for line in raw]


def _ending(line: str) -> str:
    if line.endswith("\r\n"):
        return "\r\n"
    return "\n" if line.endswith("\n") else ""


def _splice(raw: list[str], start: int, end: int, new: list[str]) -> str:
    """The text of RAW with the lines [start, end) replaced by NEW.

    Every other line keeps its own ending, since a file may mix them. A new line gets
    the ending of the line that it replaces or follows. A last line without an ending
    stays without one.
    """
    before, after = raw[:start], raw[end:]
    near = raw[start] if start < end else "".join(before[-1:])
    ending = _ending(near) or _ending("".join(raw[:1])) or "\n"
    added = [line + ending for line in new]
    if added and not after and raw and not _ending(raw[-1]):
        added[-1] = new[-1]
        if start == end:
            before[-1] += ending
    return "".join([*before, *added, *after])


def set_key(text: str, key: str, value: str) -> str:
    """TEXT with ``key`` (table.name) set to ``value``, which is rendered TOML.

    Comments of the old statement stay. If it or the new one takes several lines, they
    move above it.
    """
    table, name = key.split(".")
    raw, lines = _split(text)
    found = statements(lines)
    old = _find(found, table, name)
    new = f"{name} = {value}".split("\n")
    if old is not None:
        if old.table != table:
            raise CannotEdit(f"{key} is set outside a [{table}] table")
        comments = _comments(lines, old)
        if old.end - old.start == 1 and len(new) == 1:
            new[0] += "".join(comments)
        else:
            new = [*(comment.strip() for comment in comments), *new]
        return _splice(raw, old.start, old.end, new)
    inside = [item.end for item in found if item.table == table]
    if inside:
        return _splice(raw, max(inside), max(inside), new)
    while raw and not raw[-1].strip():
        raw.pop()
    if raw and not _ending(raw[-1]):
        raw[-1] += _ending(raw[0]) or "\n"
    return _splice(raw, len(raw), len(raw), ["", f"[{table}]", *new])


def unset_key(text: str, key: str) -> str:
    """TEXT without ``key``. A table left empty stays, and so does every comment."""
    table, name = key.split(".")
    raw, lines = _split(text)
    old = _find(statements(lines), table, name)
    if old is None:
        return text
    comments = [item.strip() for item in _comments(lines, old)]
    return _splice(raw, old.start, old.end, comments)
