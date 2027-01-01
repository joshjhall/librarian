"""setup_toml: change single keys in TOML text and leave the rest alone (#1385).

Python's tomllib only reads. librarian-setup.py needs an edit that keeps the user's
comments and layout, so this works on the lines of the text. It knows enough TOML to
find a statement, and refuses a layout it cannot edit. The caller re-reads the result
with the loader, so a wrong edit is caught before anything is written.
"""

from __future__ import annotations

import json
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


def _comment(lines: list[str], item: Statement) -> str:
    """The comment at the end of a one-line statement, with its leading space."""
    line = lines[item.start]
    for at, char in enumerate(line):
        if char == "#" and _parse([line[:at]]) == item.data:
            return " " * (at - len(line[:at].rstrip())) + line[at:]
    return ""


def _join(lines: list[str], text: str) -> str:
    """Join edited lines, with the line ending that the file used."""
    joined = "\n".join(lines)
    return joined.replace("\n", "\r\n") if "\r\n" in text else joined


def set_key(text: str, key: str, value: str) -> str:
    """TEXT with ``key`` (table.name) set to ``value``, which is rendered TOML."""
    table, name = key.split(".")
    lines = text.replace("\r\n", "\n").split("\n")
    found = statements(lines)
    old = _find(found, table, name)
    new = f"{name} = {value}".split("\n")
    if old is not None:
        if old.table != table:
            raise CannotEdit(f"{key} is set outside a [{table}] table")
        if old.end - old.start == 1 and len(new) == 1:
            new[0] += _comment(lines, old)
        lines[old.start : old.end] = new
        return _join(lines, text)
    inside = [item.end for item in found if item.table == table]
    if inside:
        lines[max(inside) : max(inside)] = new
        return _join(lines, text)
    while lines and not lines[-1].strip():
        lines.pop()
    return _join([*lines, "", f"[{table}]", *new, ""], text)


def unset_key(text: str, key: str) -> str:
    """TEXT without ``key``. A table left empty stays, and so do comment lines."""
    table, name = key.split(".")
    lines = text.replace("\r\n", "\n").split("\n")
    old = _find(statements(lines), table, name)
    if old is None:
        return text
    del lines[old.start : old.end]
    return _join(lines, text)
