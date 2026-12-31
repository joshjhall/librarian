"""Unit tests for plugins/workflow/scripts/librarian-config.py (#1384).

The CLI contract and the bash fallback's agreement are pinned by
tests/validate-librarian-config.sh; this module tests the functions directly.
"""

from __future__ import annotations

import sys
import unicodedata

import pytest
from conftest import load_tool

lc = load_tool("plugins/workflow/scripts/librarian-config.py")

STRING = lc.Key("t.s", "string", "both", "T_S", "-")
LIST = lc.Key("t.l", "list", "both", "T_L", "a b")
INT = lc.Key("t.i", "int:1-4", "both", "T_I", "4")
BOOL = lc.Key("t.b", "bool", "both", "T_B", "-")
ENUM = lc.Key("t.e", "enum:one,two", "both", "T_E", "-")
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
        assert key.scope in ("system", "repo", "both", "both:min")
        assert key.scope != "both:min" or key.type.startswith("int:")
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
        (BOOL, True, "true"),
        (BOOL, False, "false"),
        (ENUM, "one", "one"),
        (ENUM, "two", "two"),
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
        (STRING, "a\u200bb"),  # zero-width space
        (LIST, ["a\U000e0041"]),  # a tag character, hidden ASCII
        (LIST, "a"),
        (LIST, [1]),
        (LIST, [""]),
        (LIST, ["a\nb"]),
        (INT, "2"),
        (INT, 2.0),
        (INT, True),  # a bool is an int in Python, not in TOML
        (INT, 0),
        (INT, 5),
        (BOOL, "true"),
        (BOOL, 1),
        (ENUM, "three"),
        (ENUM, "one,two"),
        (ENUM, ""),
        (ENUM, 1),
        (ENUM, ["one"]),
    ],
)
def test_from_toml_refuses(key, raw):
    with pytest.raises(lc.ConfigError, match="^w: "):
        lc.from_toml(raw, key, "w")


# Cf characters a value may hold: each one draws or arranges visible text.
VISIBLE_CF = {
    *range(0x600, 0x606),
    *(0x6DD, 0x70F, 0x890, 0x891, 0x8E2, 0x110BD, 0x110CD),
    *range(0x13430, 0x13440),
}


def test_refused_set_is_exact():
    """A Cf character new to Unicode fails here until it is put on one side."""
    chars = [chr(n) for n in range(sys.maxunicode + 1)]
    invisible = {
        ord(c)
        for c in chars
        if unicodedata.category(c) in ("Cc", "Cf", "Zl", "Zp")
        and ord(c) not in VISIBLE_CF
    }
    tag_block = set(range(0xE0000, 0xE0080))  # whole: some are unassigned
    assert {ord(c) for c in chars if lc.has_control(c)} == invisible | tag_block


@pytest.mark.parametrize(
    ("key", "raw", "expected"),
    [
        (STRING, " x ", " x "),
        (LIST, " a\n\tb ", ["a", "b"]),
        (LIST, " ", []),
        (INT, "3", "3"),
        (BOOL, "true", "true"),
        (BOOL, "false", "false"),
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


def test_from_text_checks_enum():
    assert lc.from_text("two", ENUM, "w") == "two"
    with pytest.raises(lc.ConfigError, match="must be one of one, two"):
        lc.from_text("One", ENUM, "w")


@pytest.mark.parametrize("raw", ["True", "1", "yes", " true", ""])
def test_from_text_refuses_bool(raw):
    with pytest.raises(lc.ConfigError, match="must be true or false"):
        lc.from_text(raw, BOOL, "w")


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


def test_system_file_uses_the_filesystem_encoding(monkeypatch):
    # An ISO-8859-1 locale: the path must come out as the bytes that went in.
    monkeypatch.setattr(lc.os, "fsdecode", lambda raw: raw.decode("latin-1"))
    path = lc.system_file({"CLAUDE_CONFIG_DIR": "/h\u00e9"})
    assert str(path).encode("latin-1") == b"/h\xc3\xa9/librarian.toml"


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


@pytest.mark.parametrize(
    ("repo", "system", "expected"),
    [
        ("4", "1", ("1", "system")),
        ("2", "3", ("2", "repo")),
        ("2", "2", ("2", "repo")),
        ("10", "9", ("9", "system")),  # numbers, not strings
    ],
)
def test_resolve_both_min_takes_the_smaller(repo, system, expected):
    key = lc.Key("t.i", "int:1-20", "both:min", "T_I", "4")
    layers = [("repo", {"t.i": repo}), ("system", {"t.i": system})]
    assert lc.resolve(key, {}, layers) == expected
    assert lc.resolve(key, {}, layers[:1]) == (repo, "repo")
    assert lc.resolve(key, {}, layers[1:]) == (system, "system")
    assert lc.resolve(key, {"T_I": "20"}, layers) == ("20", "env")


def test_an_empty_list_layer_beats_the_default():
    assert lc.resolve(LIST, {}, [("repo", {"t.l": []})]) == ([], "repo")


# --- whole runs ----------------------------------------------------------------


@pytest.fixture
def host(tmp_path):
    """An empty home and an empty repo: (env, repo root, system-level file)."""
    system = tmp_path / "home" / ".claude" / "librarian.toml"
    system.parent.mkdir(parents=True)
    repo = tmp_path / "repo"
    (repo / ".git").mkdir(parents=True)
    return {"HOME": str(tmp_path / "home")}, repo, system


def test_run_get(host):
    env, repo, system = host
    system.write_text("schema_version = 1\n[golem]\nlevel = 1\nmodel = 'm'\n")
    (repo / "librarian.toml").write_text("schema_version = 1\n[golem]\nlevel = 2\n")
    assert lc.run(["get", "golem.level"], env, repo) == (0, "1\n")
    assert lc.run(["get", "golem.model"], env, repo) == (0, "m\n")
    assert lc.run(["get", "golem.level"], env, system.parent) == (0, "1\n")


def test_run_get_unset_and_list_values(host):
    env, repo, _ = host
    assert lc.run(["get", "golem.model"], env, repo) == (3, "")
    env["GOLEM_WORKTREE_LOCAL_FILES"] = "a b"
    assert lc.run(["get", "worktree.local_files"], env, repo) == (0, "a\nb\n")


def test_run_list_has_a_row_per_key(host):
    env, repo, _ = host
    code, out = lc.run(["list"], env, repo)
    rows = [line.split("\t") for line in out.splitlines()]
    assert code == 0
    assert [row[0] for row in rows] == list(lc.load_registry())
    assert ["golem.model", "-", "unset"] in rows
    assert ["golem.level", "4", "default"] in rows


def test_run_env_prints_what_the_files_add(host):
    env, repo, system = host
    assert lc.run(["env"], env, repo) == (0, "")
    system.write_text(
        "schema_version = 1\n[worktree]\nlocal_files = ['a', 'b']\n"
        "[golem]\nlevel = 1\nmodel = 'm'\n[repo]\ntrusted_roots = ['/t']\n"
    )
    env |= {"GOLEM_MODEL": "e", "GOLEM_LEVEL": ""}
    rows = "GOLEM_WORKTREE_LOCAL_FILES\ta b\nGOLEM_LEVEL\t1\n"
    assert lc.run(["env"], env, repo) == (0, rows)


@pytest.mark.parametrize(
    ("key", "value", "source", "expected"),
    [
        (STRING, "a -b", "system", "a -b"),
        (STRING, "]Az09._/:@+[-", "repo", "]Az09._/:@+[-"),
        (LIST, [], "repo", ""),
        (LIST, ["-a", "b"], "repo", "-a b"),
    ],
)
def test_as_env(key, value, source, expected):
    assert lc.as_env(key, value, source) == expected


@pytest.mark.parametrize(
    ("key", "value"),
    [
        (STRING, "-b"),
        (STRING, "--x=y"),
        (STRING, "a;b"),
        (STRING, "a\n"),
        (LIST, ["a", "b c"]),
    ],
)
def test_as_env_refuses(key, value):
    with pytest.raises(lc.ConfigError, match=f"^repo-level librarian.toml: {key.name}"):
        lc.as_env(key, value, "repo")


@pytest.mark.parametrize(
    "argv",
    [
        [],
        ["get"],
        ["get", "a", "b"],
        ["list", "x"],
        ["get", "no.such"],
        ["list", "--repo-file"],
        ["list", "--repo-file", ""],
        ["get", "--repo-file", "x"],
        ["env", "--repo-file", "x"],
        ["list", "--repo-file", "x", "--repo-file", "y"],
    ],
)
def test_run_usage_errors(host, argv):
    env, repo, _ = host
    with pytest.raises(lc.UsageError):
        lc.run(argv, env, repo)


def test_repo_file_replaces_the_checkouts_file(host, tmp_path, monkeypatch):
    env, repo, _ = host
    (repo / "librarian.toml").write_text("broken")
    other = tmp_path / "other.toml"
    other.write_text("schema_version = 1\n[golem]\nlevel = 2\n")
    monkeypatch.setattr(lc, "owner_uid", lambda _: -1)  # its owner is not checked
    argv = ["get", "golem.level", "--repo-file", str(other)]
    assert lc.run(argv, env, repo) == (0, "2\n")
    other.unlink()
    with pytest.raises(lc.ConfigError, match="other.toml: does not exist"):
        lc.run(argv, env, repo)


def test_a_key_without_a_variable():
    key = lc.Key("t.k", "list", "repo", "-", "-")
    layers = [("repo", {"t.k": ["a b"]}), ("system", {})]
    assert lc.resolve(key, {"-": "x"}, layers) == (["a b"], "repo")
    assert lc.resolve(key, {"-": "x"}, []) == (None, "unset")
    assert lc.env_rows({"t.k": key}, {}, layers) == ""


def test_a_hidden_repo_file_is_refused(host):
    env, repo, _ = host
    (repo / ".librarian.toml").write_text("")
    with pytest.raises(lc.ConfigError, match="rename it to librarian.toml"):
        lc.load_layers(env, repo, lc.load_registry())


# --- ownership -----------------------------------------------------------------


@pytest.mark.parametrize("foreign", [".git", "librarian.toml"])
def test_a_foreign_owner_is_refused_unless_trusted(host, monkeypatch, foreign):
    env, repo, _ = host
    (repo / "librarian.toml").write_text("schema_version = 1\n[golem]\nlevel = 2\n")
    me = lc.os.geteuid()
    monkeypatch.setattr(lc, "owner_uid", lambda p: me + (p.name == foreign))
    with pytest.raises(lc.ConfigError, match=f"{foreign}: is owned by another user"):
        lc.run(["get", "golem.level"], env, repo)
    env["LIBRARIAN_TRUSTED_ROOTS"] = str(repo)
    assert lc.run(["get", "golem.level"], env, repo) == (0, "2\n")


def test_owner_uid_does_not_follow_a_symlink(tmp_path):
    link = tmp_path / "link"
    link.symlink_to(tmp_path / "nowhere")
    assert lc.owner_uid(link) == lc.os.geteuid()
    with pytest.raises(lc.ConfigError, match="cannot read its owner"):
        lc.owner_uid(tmp_path / "none")


@pytest.mark.parametrize(
    ("root", "entries", "expected"),
    [
        ("/a/repo", ["/a/repo"], True),
        ("/a/repo", ["/x", "/a//"], True),
        ("/a/repo", ["/"], True),
        ("/", ["/"], True),
        ("/a/repo2", ["/a/repo"], False),
        ("/a", ["/a/repo"], False),
        ("/a/repo", ["/a/*", "/a/rep?"], False),
        ("/a", [], False),
    ],
)
def test_is_trusted(root, entries, expected):
    assert lc.is_trusted(lc.Path(root), entries) is expected


def test_trusted_roots_needs_its_registry_row():
    with pytest.raises(lc.ConfigError, match="has no repo.trusted_roots"):
        lc.trusted_roots(KEYS, {}, {})


def test_a_config_dir_that_is_a_repo_is_read_once(host):
    env, _, system = host
    (system.parent / ".git").mkdir()
    system.write_text("schema_version = 1\n[worktree]\ndir = 'wt'\n")
    layers = lc.load_layers(env, system.parent, lc.load_registry())
    assert layers == [("repo", {}), ("system", {"worktree.dir": "wt"})]


def test_a_path_that_cannot_be_checked_is_not_absent(tmp_path):
    (tmp_path / "file").write_text("")
    with pytest.raises(lc.ConfigError, match="cannot tell whether it exists"):
        lc.exists(tmp_path / "file" / "librarian.toml")


def test_a_directory_is_not_a_config_file(tmp_path):
    with pytest.raises(lc.ConfigError, match="is not a regular file"):
        lc.parse_file(tmp_path)


def test_main_reports_on_stderr_and_exits(host, monkeypatch, capfdbinary):
    env, repo, _ = host
    monkeypatch.setenv("HOME", env["HOME"])
    monkeypatch.delenv("CLAUDE_CONFIG_DIR", raising=False)
    monkeypatch.setenv("GOLEM_LEVEL", "3")
    monkeypatch.chdir(repo)
    monkeypatch.setattr(lc.sys, "argv", ["librarian-config", "get", "golem.level"])
    assert lc.main() == 0
    monkeypatch.setenv("GOLEM_LEVEL", "9")
    assert lc.main() == 4
    monkeypatch.setattr(lc.sys, "argv", ["librarian-config", "frob"])
    assert lc.main() == 2
    lc.sys.stdout.flush()
    lc.sys.stderr.flush()
    out, err = capfdbinary.readouterr()
    assert out == b"3\n"
    assert b"GOLEM_LEVEL: must be an integer from 1 to 4" in err
    assert b"Usage: librarian-config" in err


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        ("a\ufe0fb", "a\ufe0fb"),  # one after a visible character stays
        ("a\ufe0f\ufe00b", "a??b"),
        ("a\u2800b\u2800\u034fc", "a\u2800b??c"),  # so does one filler, not a run
        ("a\U000e0100b\U000e01efc", "a?b?c"),
        ("\ufe0fa\u200b\ufe0f", "?a??"),
    ],
)
def test_printable_replaces_hidden_selectors(text, expected):
    assert lc.printable(text) == expected


def test_main_replaces_hidden_selectors_in_a_path(tmp_path, monkeypatch, capfdbinary):
    # U+3000 is unprintable to python, but the bash twin keeps it, so this does too.
    repo = tmp_path / "a\ufe0fb\ufe0f\ufe0f\u3000c"
    (repo / ".git").mkdir(parents=True)
    (repo / lc.FILE_NAME).write_text("x", encoding="utf-8")
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.delenv("CLAUDE_CONFIG_DIR", raising=False)
    monkeypatch.chdir(repo)
    monkeypatch.setattr(lc.sys, "argv", ["librarian-config", "list"])
    assert lc.main() == 4
    lc.sys.stderr.flush()
    err = capfdbinary.readouterr()[1].decode()
    assert "/a\ufe0fb??\u3000c/librarian.toml: malformed" in err
