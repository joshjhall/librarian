"""Unit tests for plugins/workflow/scripts/setup_toml.py (#1385)."""

from __future__ import annotations

import tomllib

import pytest
from conftest import load_tool

st = load_tool("plugins/workflow/scripts/setup_toml.py")

FILE = """\
# my host
schema_version = 1

[golem]
level = 4  # full speed
# model is unset on purpose

[review]
human_merge_paths = [
  "/a]/",  # [golem]
  "/b/",
]
"""


@pytest.mark.parametrize(
    ("value", "bare", "expected"),
    [
        ("3", True, "3"),
        ("true", True, "true"),
        ("x", False, '"x"'),
        ('a"\\b', False, '"a\\"\\\\b"'),
        ([], False, "[]"),
        (["a", "b"], False, '["a", "b"]'),
    ],
)
def test_render(value, bare, expected):
    assert st.render(value, bare) == expected


def test_a_long_list_is_one_item_per_line_and_still_toml():
    items = [f"/some/long/path/{n}/" for n in range(6)]
    text = st.render(items, False)
    assert text.count("\n") == 7
    assert tomllib.loads(f"a = {text}")["a"] == items


def test_changing_a_value_keeps_every_other_byte():
    assert st.set_key(FILE, "golem.level", "3") == FILE.replace("= 4", "= 3")


def test_a_new_key_joins_its_table():
    text = st.set_key(FILE, "golem.model", '"opus"')
    assert 'level = 4  # full speed\nmodel = "opus"\n# model is' in text
    assert tomllib.loads(text)["golem"] == {"level": 4, "model": "opus"}


def test_a_new_table_goes_last():
    text = st.set_key(FILE, "merge.method", '"squash"')
    assert text == FILE + '\n[merge]\nmethod = "squash"\n'


def test_a_multi_line_array_is_replaced_whole():
    text = st.set_key(FILE, "review.human_merge_paths", '["/c/"]')
    assert text.endswith('[review]\n# [golem]\nhuman_merge_paths = ["/c/"]\n')


def test_comments_outlive_a_value_that_takes_several_lines():
    text = 'schema_version = 1\n[review]\nhuman_merge_paths = ["/#a"]  # why # so\n'
    new = st.set_key(text, "review.human_merge_paths", '[\n  "/b",\n]')
    assert new.endswith('[review]\n# why # so\nhuman_merge_paths = [\n  "/b",\n]\n')
    text = '[review]\nhuman_merge_paths = [\n  # first\n  "/#a", # second\n] # last\n'
    new = st.set_key(text, "review.human_merge_paths", '["/b"]')
    above = "# first\n# second\n# last\n"
    assert new == f'[review]\n{above}human_merge_paths = ["/b"]\n'


def test_unset_removes_only_its_key():
    text = st.unset_key(FILE, "review.human_merge_paths")
    assert text.endswith("[review]\n# [golem]\n")
    text = st.unset_key(FILE, "golem.level")
    assert "[golem]\n# full speed\n# model is unset" in text
    assert st.unset_key(FILE, "merge.method") == FILE


def test_a_header_with_no_keys_is_reused():
    text = st.set_key("schema_version = 1\n[merge]\n", "merge.method", '"merge"')
    assert text == 'schema_version = 1\n[merge]\nmethod = "merge"\n'


def test_text_inside_a_string_is_not_a_key():
    text = 'schema_version = 1\n[branch]\nprefix = """\n[golem]\nlevel = 1\n"""\n'
    new = st.set_key(text, "golem.level", "2")
    assert new == text + "\n[golem]\nlevel = 2\n"


def test_crlf_line_endings_are_kept():
    text = FILE.replace("\n", "\r\n")
    new = st.set_key(st.set_key(text, "golem.level", "3"), "merge.method", '"merge"')
    assert new.count("\n") == new.count("\r\n")
    assert tomllib.loads(new)["golem"]["level"] == 3


MIXED = "schema_version = 1\n[golem]\r\nlevel = 4\n\n[merge]\r\n# why\n"


@pytest.mark.parametrize(
    ("key", "value", "expected"),
    [
        ("golem.level", "3", MIXED.replace("4", "3")),
        ("golem.model", '"x"', MIXED.replace("4\n", '4\nmodel = "x"\n')),
        (
            "merge.method",
            '"merge"',
            MIXED.replace("[merge]\r\n", '[merge]\r\nmethod = "merge"\r\n'),
        ),
        ("branch.prefix", '"p"', MIXED + '\n[branch]\nprefix = "p"\n'),
        ("golem.level", None, MIXED.replace("level = 4\n", "")),
    ],
)
def test_mixed_line_endings_stay_on_the_lines_that_had_them(key, value, expected):
    new = st.unset_key(MIXED, key) if value is None else st.set_key(MIXED, key, value)
    assert new == expected


@pytest.mark.parametrize("end", ["\n", "\r\n"])
@pytest.mark.parametrize(
    ("key", "expected"),
    [
        ("golem.level", "[golem]|level = 9"),
        ("golem.model", "[golem]|level = 4|model = 9"),
        ("merge.method", "[golem]|level = 4||[merge]|method = 9|"),
    ],
)
def test_a_last_line_without_an_ending(end, key, expected):
    text = f"[golem]{end}level = 4"
    assert st.set_key(text, key, "9") == expected.replace("|", end)


@pytest.mark.parametrize("end", ["\n", "\r\n"])
@pytest.mark.parametrize(("comment", "kept"), [("", ""), ("  # why", "# why")])
def test_unset_of_a_last_line_without_an_ending(end, comment, kept):
    text = f"[golem]{end}level = 4{comment}"
    assert st.unset_key(text, "golem.level") == f"[golem]{end}{kept}"


@pytest.mark.parametrize(
    "body", ["golem.level = 4", "golem = { level = 4, model = 'x' }"]
)
def test_a_layout_it_does_not_know_is_refused(body):
    with pytest.raises(st.CannotEdit):
        st.set_key(f"schema_version = 1\n{body}\n", "golem.level", "3")


def test_malformed_text_is_refused():
    with pytest.raises(st.CannotEdit, match="line 1"):
        st.set_key("a = [\n", "golem.level", "3")
