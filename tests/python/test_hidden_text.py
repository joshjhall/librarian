"""Unit tests for plugins/workflow/scripts/hidden_text.py (#1836)."""

from __future__ import annotations

import pytest
from conftest import load_tool

ht = load_tool("plugins/workflow/scripts/hidden_text.py")
sizing = load_tool("plugins/workflow/skills/ship-issue/sizing.py")

VS = "\ufe0f"
EXT = "\U000e0100"


def shown(text, **kwargs):
    return ht.replace_hidden(text, lambda _: "?", **kwargs)


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        ("", ""),
        ("plain \u2603", "plain \u2603"),
        ("a\x1b\u200bb", "a??b"),
        (f"\u2603{VS} \u4e00\ufe00", f"\u2603{VS} \u4e00\ufe00"),
        (f"a{VS}{VS}{VS}b", "a???b"),
        (f"a{VS}{EXT}b", "a??b"),
        (f"a{EXT}{VS}b", "a??b"),
        (f"a{EXT}b", "a?b"),
        (f"{VS}a", "?a"),
        (f"a {VS}b", "a ?b"),
        (f"a\u200b{VS}b", "a??b"),  # a replaced character is not a visible one
        (f"a?{VS}b", f"a?{VS}b"),
        ("a\u2800 \u2800b", "a\u2800 \u2800b"),  # split by a space: not a run
        ("a\u2800\u200b\u2800b", "a\u2800?\u2800b"),
    ],
)
def test_replace_hidden(text, expected):
    assert shown(text) == expected


FILLERS = (
    "\u034f\u115f\u1160\u17b4\u17b5\u180b\u180c\u180d\u180f\u2800\u3164\uffa0"
    "\U00016fe4\U0001d159"
)


@pytest.mark.parametrize("char", FILLERS)
def test_a_run_of_fillers_is_hidden_and_one_alone_stays(char):
    assert shown(f"a{char}b {char}") == f"a{char}b {char}"
    for other in (char, "\u034f", "\u2800", VS, EXT):
        assert shown(f"a{char}{other}b") == "a??b"
        assert shown(f"a{other}{char}b") == "a??b"
    assert shown(f"a{char}{VS}{char}b") == "a???b"


def test_show_gets_the_original_character():
    assert ht.replace_hidden(f"a\n{EXT}", lambda c: f"<{ord(c):x}>") == "a<a><e0100>"


def test_hidden_decides_everything_but_the_selectors():
    # U+00A0 is unprintable to python, but this caller keeps it. It is still blank.
    text = f"\xa0{VS}\x1b"
    assert shown(text, hidden=lambda c: c == "\x1b") == "\xa0??"


def test_the_selector_rule_is_the_one_of_sizing():
    # Only printable characters: sizing.py deletes the others, so a selector after
    # one then follows the character before it.
    chars = [chr(n) for n in range(0x110000) if chr(n).isprintable()]
    texts = [f"a{c}{VS}b" for c in chars]
    for n in [*range(0xFDFF, 0xFE11), *range(0xE0100, 0xE01F0)]:
        texts += [f"a{chr(n)}b", f"a{VS}{chr(n)}b", f"a{chr(n)}{VS}b"]
    texts += [f"a{c}{d}b" for c in FILLERS for d in FILLERS]
    # sizing.py keeps the first 1000 characters, and no text here is longer than 4.
    for i in range(0, len(texts), 250):
        batch = "".join(texts[i : i + 250])
        assert ht.replace_hidden(batch, lambda _: "") == sizing._strip_control(batch)
    assert len(texts) > 100_000
