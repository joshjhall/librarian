"""Unit tests for okf-migrate/migrate.py: config, discovery, rendering, CLI (#1412).

Everything that writes is in test_migrate_apply.py. tests/validate-okf-migrate.sh
owns the real process and the bash twin.
"""

from __future__ import annotations

import shutil
import sys
from pathlib import Path

import pytest
from conftest import REPO_ROOT, load_tool
from okf_helpers import (
    INDEX_NAMES,
    SKILLS,
    concept,
    scrub_env,
    snapshot,
    write_bundle,
)

migrate = load_tool(f"{SKILLS}/okf-migrate/migrate.py")
VALIDATOR = REPO_ROOT / SKILLS / "check-okf-conformance"


@pytest.fixture(autouse=True)
def clean_env(monkeypatch):
    scrub_env(monkeypatch)


# --- config --------------------------------------------------------------------


def test_read_lines_is_the_transforms_one():
    """A local `read_lines` would shadow it and raise where it returns [] (#980)."""
    module = sys.modules[migrate.read_lines.__module__]
    assert Path(module.__file__).name == "transforms.py"


def test_config_readers_survive_an_unreadable_file(tmp_path):
    missing = str(tmp_path / "none.yml")
    assert migrate.read_config_list(missing, "s", "k") == []
    assert migrate.read_config_scalar(missing, "s", "k", "dflt") == "dflt"
    with pytest.raises(OSError):
        migrate._read_config_lines(missing)


def test_read_config_lines_splits_on_newline_only(tmp_path):
    path = tmp_path / "t.yml"
    path.write_bytes(b"a\rb\x0cc\r\nd\n")
    assert migrate._read_config_lines(str(path)) == ["a\rb\x0cc\r", "d"]


@pytest.mark.parametrize(
    ("text", "items"),
    [
        ("s:\n  k:\n    - a # note\n    - 'b'\n", ["a", "b"]),
        ("s:\n  # c\n\n  k:\n    - a\n  j:\n    - z\n", ["a"]),
        ("s:\n  j:\n    - z\n", []),
        ("t:\n  k:\n    - z\n", []),
        ("s:\n  j: 1\nt:\n  k:\n    - z\n", []),
    ],
)
def test_read_config_list(tmp_path, text, items):
    path = tmp_path / "t.yml"
    path.write_text(text)
    assert migrate.read_config_list(str(path), "s", "k") == items


@pytest.mark.parametrize(
    ("text", "value"),
    [
        ("s:\n  k: v # note\n", "v"),
        ("s:\n  k: 'a b'\n", "a b"),
        ("s:\n  k:\n", "dflt"),
        ("s:\n  # k: no\n  j: 1\n", "dflt"),
        ("t:\n  k: v\n", "dflt"),
        ("k: v\n", "dflt"),
    ],
)
def test_read_config_scalar(tmp_path, text, value):
    path = tmp_path / "t.yml"
    path.write_text(text)
    assert migrate.read_config_scalar(str(path), "s", "k", "dflt") == value


def test_thresholds_path_can_be_redirected(monkeypatch):
    shipped = REPO_ROOT / SKILLS / "okf-migrate/thresholds.yml"
    assert migrate._thresholds_path() == str(shipped)
    monkeypatch.setenv("OKF_MIGRATE_CONFIG_DIR", "/cfg")
    assert migrate._thresholds_path() == "/cfg/thresholds.yml"


@pytest.mark.parametrize(
    ("env", "root"),
    [
        ({}, ".claude/memory"),
        ({"MEMORY_BUNDLE_ROOT": "mem"}, "mem"),
        ({"MEMORY_BUNDLE_ROOT": "mem", "OKF_BUNDLE_ROOT": "okf"}, "okf"),
        ({"MEMORY_BUNDLE_ROOT": "mem", "OKF_BUNDLE_ROOT": ""}, ""),
        ({"OKF_BUNDLE_ROOT": " ././a/b// "}, "a/b"),
        ({"OKF_BUNDLE_ROOT": "/abs/b/"}, "/abs/b"),
    ],
)
def test_bundle_root(monkeypatch, env, root):
    for name, value in env.items():
        monkeypatch.setenv(name, value)
    assert migrate.bundle_root() == root


# --- settings taken from the validator -----------------------------------------


@pytest.fixture
def unloaded_validator(monkeypatch):
    """No validator on sys.path or in sys.modules, and both restored after.

    Another module's tests may have put the real one on the path, which would
    hide a missing insert in the tool.
    """
    path = [p for p in sys.path if not (Path(p) / "patterns.py").is_file()]
    monkeypatch.setattr(sys, "path", path)
    saved = {n: sys.modules.pop(n, None) for n in ("patterns", "bundle_graph")}
    yield
    for name, module in saved.items():
        sys.modules.pop(name, None)
        if module is not None:
            sys.modules[name] = module


@pytest.fixture
def fake_validator(tmp_path, monkeypatch, unloaded_validator):
    """The real readers beside a config that differs from every fallback."""
    home = tmp_path / "validator"
    home.mkdir()
    for name in ("patterns.py", "bundle_graph.py"):
        shutil.copy(VALIDATOR / name, home)
    (home / "thresholds.yml").write_text(
        'okf:\n  pinned_version: "9.9"\nhealth:\n  index_names:\n    - SENTINEL.md\n'
    )
    monkeypatch.setattr(migrate, "VALIDATOR_DIR", str(home))


def test_index_names_come_from_the_validator(fake_validator):
    assert migrate.read_index_names() == ["SENTINEL.md"]


def test_pinned_version_comes_from_the_validator(fake_validator):
    assert migrate.read_pinned_version() == "9.9"


def test_settings_without_a_validator(tmp_path, monkeypatch, unloaded_validator):
    monkeypatch.setattr(migrate, "VALIDATOR_DIR", str(tmp_path))
    assert migrate.read_index_names() == INDEX_NAMES
    assert migrate.read_pinned_version() == ""


@pytest.mark.parametrize(
    ("override", "names"), [("catalog.md toc.md", ["catalog.md", "toc.md"]), ("", [])]
)
def test_index_names_override_replaces_the_config(
    monkeypatch, fake_validator, override, names
):
    monkeypatch.setenv("OKF_INDEX_NAMES", override)
    assert migrate.read_index_names() == names


def test_pinned_version_override(monkeypatch, fake_validator):
    monkeypatch.setenv("OKF_PINNED_VERSION", " 1.2 ")
    assert migrate.read_pinned_version() == "1.2"


# --- discovery -----------------------------------------------------------------


def test_collect_bundle(tmp_path):
    files = ["b.md", "a.md", "index.md", "log.md", "sub/index.md", "sub/c.md"]
    ignored = [".attic/x.md", "sub/.nested/y.md", "data.json"]
    root = write_bundle(tmp_path / "b", dict.fromkeys(files + ignored, ""))
    # A dot-FILE is a concept. Only dot-directories are pruned.
    write_bundle(root, {".hidden.md": ""})
    outside = write_bundle(tmp_path / "out", {"z.md": ""})
    (root / "link.md").symlink_to(outside / "z.md")
    (root / "linkdir").symlink_to(outside)

    concepts, every = migrate.collect_bundle(str(root))

    def names(paths):
        return [str(Path(p).relative_to(root)) for p in paths]

    assert names(concepts) == [".hidden.md", "a.md", "b.md", "sub/c.md"]
    assert names(every) == sorted([".hidden.md", *files])


# --- build_plan ----------------------------------------------------------------


def configure(tmp_path, monkeypatch, text):
    home = tmp_path / "cfg"
    home.mkdir()
    (home / "thresholds.yml").write_text(text)
    monkeypatch.setenv("OKF_MIGRATE_CONFIG_DIR", str(home))
    monkeypatch.setenv("OKF_INDEX_NAMES", " ".join(INDEX_NAMES))
    monkeypatch.setenv("OKF_PINNED_VERSION", "0.2")


def test_build_plan_runs_only_applicable_transforms(tmp_path, monkeypatch):
    configure(
        tmp_path,
        monkeypatch,
        "transforms:\n  applicable:\n    - wikilink-convert\n"
        "  plan_only:\n    - later\n"
        "links:\n  form: relative\n  convert_unresolvable: false\n",
    )
    files = {"a.md": "---\nname: a\n---\n[[b]] [[never]]\n", "b.md": ""}
    root = write_bundle(tmp_path / "b", files)

    (edit,), ambiguities, (note,) = migrate.build_plan(str(root), "0.2")

    assert edit.new == "[b](./b.md) [[never]]"
    assert ambiguities == []
    assert note.startswith("later: plan-only")


def test_build_plan_reads_each_transform_config(tmp_path, monkeypatch):
    configure(
        tmp_path,
        monkeypatch,
        "transforms:\n  applicable:\n    - adopt-bundle\n    - backfill-type\n"
        "    - move-concept\n"
        "adopt:\n  title: 'Our Notes'\n"
        "type_inference:\n  rules:\n    - file:a.md = note\n"
        "  known_types:\n    - note\n"
        "taxonomy:\n  rules:\n    - file:a.md = g\n",
    )
    untyped = "---\nname: x\n---\n"
    root = write_bundle(tmp_path / "b", {"a.md": untyped, "odd.md": untyped})

    edits, (ambiguity,), notes = migrate.build_plan(str(root), "0.2")

    adopt, backfill, sub_index, rename = edits
    assert "okf_version: 0.2" in adopt.new and "# Our Notes" in adopt.new
    assert backfill.new == "type: note"
    assert sub_index.path == str(root / "g/index.md")
    assert (rename.old, rename.new) == ("a.md", "g/a.md")
    assert (ambiguity.path, ambiguity.candidates) == (str(root / "odd.md"), ["note"])
    assert notes == []


# --- rendering -----------------------------------------------------------------


def edit(transform, path, kind, **fields):
    return migrate.Edit(transform, path, kind, **fields)


def test_render_check_counts_files_and_edits(capsys):
    edits = [
        edit("wikilink-convert", "a.md", "replace-line"),
        edit("wikilink-convert", "a.md", "replace-line"),
        edit("adopt-bundle", "index.md", "create"),
    ]
    ambiguities = [
        migrate.Ambiguity("x.md", "why", ["p", "q"]),
        migrate.Ambiguity("y.md", "why", []),
    ]
    migrate.render_check(edits, ambiguities, ["a note"])
    assert capsys.readouterr().out == (
        "adopt-bundle          1 file(s)     1 edit(s)  [applicable]\n"
        "wikilink-convert      1 file(s)     2 edit(s)  [applicable]\n"
        "a note\n"
        "AMBIGUOUS  x.md  why  candidates: p, q\n"
        "AMBIGUOUS  y.md  why  candidates: (none)\n"
    )


def test_render_check_with_nothing_to_do(capsys):
    migrate.render_check([], [], [])
    assert capsys.readouterr().out == "bundle needs no mechanized migration\n"


def test_render_plan_shows_each_kind_in_line_order(capsys):
    edits = [
        edit("t", "b.md", "replace-line", line=9, old="was", new="now", note="n9"),
        edit("t", "b.md", "insert-line", line=2, new="type: x", note="n2"),
        edit("t", "b.md", "insert-block", line=12, new="one\ntwo", note="n12"),
        edit("t", "a.md", "create", new="# A\n\nx\n", note="new"),
        edit("t", "c.md", "move", old="c.md", new="g/c.md", note="mv"),
    ]
    ambiguities = [
        migrate.Ambiguity("x.md", "why", ["p", "q"]),
        migrate.Ambiguity("y.md", "why", []),
    ]
    migrate.render_plan(edits, ambiguities, ["later"])
    assert capsys.readouterr().out == (
        "--- a/a.md\n+++ b/a.md\n@@ t: new @@\n+# A\n+\n+x\n"
        "--- a/b.md\n+++ b/b.md\n"
        "@@ t: n2 @@\n+type: x\n"
        "@@ t: n9 @@\n-was\n+now\n"
        "@@ t: n12 @@\n+one\n+two\n"
        "--- a/c.md\n+++ b/c.md\n"
        "@@ t: mv @@\nrename from c.md\nrename to g/c.md\n"
        "# later\n"
        "# AMBIGUOUS x.md: why — choose one of: p, q\n"
        "# AMBIGUOUS y.md: why — choose one of: (none offered)\n"
    )


# --- the read-only CLI ---------------------------------------------------------


@pytest.mark.parametrize(
    ("args", "rc", "message"),
    [
        (["bogus"], 1, "unknown mode: bogus"),
        (["check", "--bogus"], 1, "unknown argument: --bogus"),
        (["check", "--transform"], 1, "--transform requires a value"),
        (["--help"], 0, "Usage: migrate.py"),
        (["plan", "-h"], 0, "Usage: migrate.py"),
    ],
)
def test_main_arguments(run_main, args, rc, message):
    got, out, err = run_main(migrate, ["migrate.py", *args])
    assert (got, out) == (rc, "")
    assert message in err


@pytest.mark.parametrize("root", ["", "/nonexistent/okf"])
def test_main_without_a_bundle_is_silent(monkeypatch, run_main, root):
    monkeypatch.setenv("OKF_BUNDLE_ROOT", root)
    assert run_main(migrate, ["migrate.py"]) == (0, "", "")


def test_main_without_a_version_pin_fails(tmp_path, monkeypatch, run_main):
    monkeypatch.setenv("OKF_BUNDLE_ROOT", str(tmp_path))
    monkeypatch.setattr(migrate, "read_pinned_version", lambda: "")
    rc, out, err = run_main(migrate, ["migrate.py"])
    assert (rc, out) == (1, "")
    assert "no OKF version pin" in err


def test_main_check_is_the_default_and_plan_writes_nothing(
    tmp_path, monkeypatch, run_main
):
    monkeypatch.setenv("OKF_PINNED_VERSION", "0.2")
    monkeypatch.setenv("OKF_INDEX_NAMES", " ".join(INDEX_NAMES))
    root = write_bundle(
        tmp_path, {"a.md": concept("[[a]]"), "odd.md": "---\nn: 1\n---\n"}
    )
    monkeypatch.setenv("OKF_BUNDLE_ROOT", str(root))
    before = snapshot(root)

    bare = run_main(migrate, ["migrate.py"])
    assert bare == run_main(migrate, ["migrate.py", "check"])
    assert bare[0] == 0 and "AMBIGUOUS" in bare[1]

    rc, out, _ = run_main(migrate, ["migrate.py", "plan"])
    assert rc == 0
    assert "+[a](/a.md)" in out and "+okf_version: 0.2" in out
    assert snapshot(root) == before


@pytest.mark.parametrize(
    ("transform", "ambiguous"), [("wikilink-convert", False), ("backfill-type", True)]
)
def test_main_transform_filter(tmp_path, monkeypatch, run_main, transform, ambiguous):
    """Ambiguity belongs to backfill-type, so no other transform reports it."""
    monkeypatch.setenv("OKF_PINNED_VERSION", "0.2")
    monkeypatch.setenv("OKF_INDEX_NAMES", " ".join(INDEX_NAMES))
    files = {
        "odd.md": "---\nn: 1\n---\n[[odd]]\n",
        "b.md": "---\nmetadata:\n  type: x\n---\n",
    }
    monkeypatch.setenv("OKF_BUNDLE_ROOT", str(write_bundle(tmp_path, files)))
    _, out, _ = run_main(migrate, ["migrate.py", "check", "--transform", transform])
    applicable = [ln.split()[0] for ln in out.splitlines() if "[applicable]" in ln]
    assert applicable == [transform]
    assert ("AMBIGUOUS" in out) is ambiguous
