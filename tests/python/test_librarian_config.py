"""Unit tests for plugins/workflow/scripts/librarian-config.py (#1384).

The CLI contract and the bash fallback's agreement are pinned by
tests/validate-librarian-config.sh; this module tests the functions directly.
"""

from __future__ import annotations

import pytest
from conftest import load_tool

lc = load_tool("plugins/workflow/scripts/librarian-config.py")

STRING = lc.Key("t.s", "string", "both", "T_S", "-")
LIST = lc.Key("t.l", "list", "both", "T_L", "a b")
INT = lc.Key("t.i", "int:1-4", "both", "T_I", "4")
SYSTEM_ONLY = lc.Key("h.d", "string", "system", "H_D", "x")
KEYS = {k.name: k for k in (STRING, LIST, INT, SYSTEM_ONLY)}


@pytest.fixture
def write(tmp_path):
    """Write a TOML file with a valid schema_version and return its path."""

    def _write(body: str):
        path = tmp_path / "librarian.toml"
        path.write_text(f"schema_version = 1\n{body}", encoding="utf-8")
        return path

    return _write


# --- registry ------------------------------------------------------------------


def test_shipped_registry_loads_and_every_default_is_valid():
    registry = lc.load_registry()
    assert "golem.level" in registry
    for key in registry.values():
        assert key.scope in ("system", "repo", "both")
        assert key.name.count(".") == 1
        lc.resolve(key, {}, [])  # raises when a default fails its own type


@pytest.mark.parametrize(
    "text", ["", "# only a comment\n", "a.b\tstring\n", "a.b\t\tboth\tE\t-\td\n"]
)
def test_bad_registry_is_refused(tmp_path, text):
    path = tmp_path / "keys.tsv"
    path.write_text(text)
    with pytest.raises(lc.ConfigError):
        lc.load_registry(path)


def test_missing_registry_is_refused(tmp_path):
    with pytest.raises(lc.ConfigError, match="registry"):
        lc.load_registry(tmp_path / "none.tsv")


# --- values --------------------------------------------------------------------


@pytest.mark.parametrize(
    ("key", "raw", "expected"),
    [
        (STRING, "x", "x"),
        (LIST, [], []),
        (LIST, ["a b"], ["a b"]),
        (INT, 1, "1"),
        (INT, 4, "4"),
    ],
)
def test_from_toml_accepts(key, raw, expected):
    assert lc.from_toml(raw, key, "w") == expected


@pytest.mark.parametrize(
    ("key", "raw"),
    [
        (STRING, 1),
        (STRING, ""),
        (STRING, "a\nb"),
        (STRING, "a\x7f"),
        (STRING, "a\u009b"),  # C1: a one-character escape sequence
        (LIST, ["a\u202e"]),  # a bidi override
        (LIST, "a"),
        (LIST, [1]),
        (LIST, [""]),
        (LIST, ["a\nb"]),
        (INT, "2"),
        (INT, 2.0),
        (INT, True),  # a bool is an int in Python, not in TOML
        (INT, 0),
        (INT, 5),
    ],
)
def test_from_toml_refuses(key, raw):
    with pytest.raises(lc.ConfigError, match="^w: "):
        lc.from_toml(raw, key, "w")


@pytest.mark.parametrize(
    ("key", "raw", "expected"),
    [
        (STRING, " x ", " x "),
        (LIST, " a\n\tb ", ["a", "b"]),
        (LIST, " ", []),
        (INT, "3", "3"),
    ],
)
def test_from_text_accepts(key, raw, expected):
    assert lc.from_text(raw, key, "w") == expected


@pytest.mark.parametrize(
    "raw", ["x", "03", "+3", "3 ", "3\n", "1_0", "\u0663", "5", "-1", "9" * 5000]
)
def test_from_text_refuses_int(raw):
    with pytest.raises(lc.ConfigError):
        lc.from_text(raw, INT, "w")


@pytest.mark.parametrize(
    ("value", "expected"),
    [(None, "-"), ("x", "x"), ([], "[]"), (['a"b', "c\\d"], '["a\\"b", "c\\\\d"]')],
)
def test_render(value, expected):
    assert lc.render(value) == expected


# --- one file ------------------------------------------------------------------


def test_absent_file_is_an_empty_layer(tmp_path):
    assert lc.read_layer(tmp_path / "none.toml", "repo", KEYS) == {}


def test_read_layer(write):
    path = write('[t]\ns = "x"\ni = 2\n')
    assert lc.read_layer(path, "repo", KEYS) == {"t.s": "x", "t.i": "2"}


@pytest.mark.parametrize(
    ("body", "message"),
    [
        ("[t]\nq = 1\n", "unknown key: t.q"),
        ("[q]\n", "unknown key or table: q"),
        ("t = 1\n", "t must be a table"),
        ("[[t]]\ns = 'x'\n", "t must be a table"),
        ('"t.s" = "x"\n', "unknown key or table: t.s"),
        ("[t.s]\nx = 1\n", "t.s: must be a string"),
        ("[h]\nd = 'x'\n", "belongs in the system-level file"),
        ('[t]\n"\\u001b[2J" = 1\n', r"unknown key: t\.\?\[2J"),
        ("[t\n", "malformed TOML"),
        ("x = " + "[" * 100_000, "malformed TOML"),
        ("[t]\ni = 0x" + "f" * 5000, "from 1 to 4"),
    ],
)
def test_read_layer_refuses(write, body, message):
    with pytest.raises(lc.ConfigError, match=message):
        lc.read_layer(write(body), "repo", KEYS)


@pytest.mark.parametrize(
    ("version", "message"),
    [
        (None, "missing"),
        (0, "must be 1"),
        (True, "must be 1"),
        ("1", "must be 1"),
        (2, "newer"),
        # Too long for str(), and tomllib reads it as hex.
        pytest.param(16**5000, "newer", id="huge"),
    ],
)
def test_schema_version_refuses(tmp_path, version, message):
    data = {} if version is None else {"schema_version": version}
    with pytest.raises(lc.ConfigError, match=message):
        lc.check_schema_version(data, tmp_path)


# --- locations -----------------------------------------------------------------


@pytest.mark.parametrize(
    ("env", "expected"),
    [
        ({"HOME": "/h"}, "/h/.claude/librarian.toml"),
        ({"HOME": "/h", "CLAUDE_CONFIG_DIR": ""}, "/h/.claude/librarian.toml"),
        ({"HOME": "/h", "CLAUDE_CONFIG_DIR": "/c"}, "/c/librarian.toml"),
    ],
)
def test_system_file(env, expected):
    assert str(lc.system_file(env)) == expected


def test_system_file_needs_a_home():
    with pytest.raises(lc.ConfigError, match="cannot locate"):
        lc.system_file({"HOME": ""})


@pytest.mark.parametrize("name", ["HOME", "CLAUDE_CONFIG_DIR"])
def test_system_file_refuses_a_relative_directory(name):
    with pytest.raises(lc.ConfigError, match=f"{name} is not an absolute path"):
        lc.system_file({name: ".claude"})


def test_find_repo_root_takes_the_nearest(tmp_path):
    inner = tmp_path / "a" / "b"
    inner.mkdir(parents=True)
    (tmp_path / ".git").mkdir()
    assert lc.find_repo_root(inner) == tmp_path
    (tmp_path / "a" / ".git").write_text("gitdir: x\n")
    assert lc.find_repo_root(inner) == tmp_path / "a"


# --- precedence ----------------------------------------------------------------


def test_resolve_order():
    layers = [("repo", {"t.i": "2"}), ("system", {"t.i": "1"})]
    assert lc.resolve(INT, {"T_I": "3"}, layers) == ("3", "env")
    assert lc.resolve(INT, {"T_I": ""}, layers) == ("2", "repo")
    assert lc.resolve(INT, {}, layers[1:]) == ("1", "system")
    assert lc.resolve(INT, {}, []) == ("4", "default")
    assert lc.resolve(STRING, {}, []) == (None, "unset")


def test_an_empty_list_layer_beats_the_default():
    assert lc.resolve(LIST, {}, [("repo", {"t.l": []})]) == ([], "repo")
