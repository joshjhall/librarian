"""Unit tests for the writing half of okf-migrate/migrate.py (#1412).

A refusal is only safe if it happens before the first write, so every refusal
case also asserts that the tree is unchanged. The rest of the tool is covered in
test_migrate.py.
"""

from __future__ import annotations

import pytest
from conftest import load_tool
from okf_helpers import (
    INDEX_NAMES,
    SKILLS,
    commit_all,
    concept,
    git,
    scrub_env,
    snapshot,
    write_bundle,
)

migrate = load_tool(f"{SKILLS}/okf-migrate/migrate.py")


@pytest.fixture(autouse=True)
def clean_env(monkeypatch):
    scrub_env(monkeypatch)
    monkeypatch.setenv("OKF_PINNED_VERSION", "0.2")
    monkeypatch.setenv("OKF_INDEX_NAMES", " ".join(INDEX_NAMES))


def edit(root, name, kind, **fields):
    return migrate.Edit("t", str(root / name), kind, **fields)


def apply(root, *edits):
    return migrate.apply_edits(list(edits), {e.path for e in edits}, str(root))


# --- under_root ----------------------------------------------------------------


def test_under_root_resolves_symlinks(tmp_path):
    root = write_bundle(tmp_path / "b", {"a.md": ""})
    write_bundle(tmp_path, {"out.md": "", "b-sibling/x.md": ""})
    (root / "leak.md").symlink_to(tmp_path / "out.md")
    (root / "alias.md").symlink_to(root / "a.md")
    (tmp_path / "root-link").symlink_to(root)

    def inside(path):
        return migrate.under_root(str(path), str(root))

    assert inside(root)
    assert inside(root / "a.md")
    assert inside(root / "alias.md")
    assert inside(tmp_path / "root-link/a.md")
    assert not inside(root / "leak.md")
    assert not inside(root / "../out.md")
    # A shared name prefix is not containment.
    assert not inside(tmp_path / "b-sibling/x.md")


# --- apply_edits: writing ------------------------------------------------------


@pytest.mark.parametrize(
    ("kind", "line", "new", "after"),
    [
        ("replace-line", 2, "X", "1\nX\n3\n"),
        ("replace-line", 9, "X", "1\n2\n3\n"),
        ("replace-line", 0, "X", "1\n2\n3\n"),
        ("insert-line", 1, "X", "X\n1\n2\n3\n"),
        ("insert-line", 2, "X", "1\nX\n2\n3\n"),
        ("insert-line", 99, "X", "1\n2\n3\nX\n"),
        ("insert-block", 2, "X\nY", "1\nX\nY\n2\n3\n"),
        ("insert-block", 99, "X\nY", "1\n2\n3\nX\nY\n"),
        # Two characters, not a line break: only a real newline splits a block.
        ("insert-block", 4, "a \\n b", "1\n2\n3\na \\n b\n"),
    ],
)
def test_apply_one_edit(tmp_path, kind, line, new, after):
    root = write_bundle(tmp_path, {"a.md": "1\n2\n3\n"})
    assert apply(root, edit(root, "a.md", kind, line=line, new=new)) == 0
    assert (root / "a.md").read_text() == after


@pytest.mark.parametrize(
    ("before", "kind", "line", "new", "after"),
    [
        ("1\r\n2\r\n", "insert-line", 2, "X", "1\r\nX\r\n2\r\n"),
        ("1\r\n2\r\n", "insert-block", 3, "X\nY\r", "1\r\n2\r\nX\r\nY\r\n"),
        ("1\r\n2\r\n", "replace-line", 2, "X", "1\r\nX\r\n"),
        ("1\r\n2\r\n", "replace-line", 2, "X\r", "1\r\nX\r\n"),
        # An unterminated last line gains a whole CRLF, not a bare LF.
        ("1\r\n2", "insert-line", 1, "X", "X\r\n1\r\n2\r\n"),
        ("1\r\n2", "replace-line", 2, "X", "1\r\nX\r\n"),
        # A lone CR at the end needs only the LF.
        ("1\r\n2\r", "insert-line", 1, "X", "X\r\n1\r\n2\r\n"),
        # A CRLF line moved into an LF file takes the LF.
        ("1\n", "insert-block", 2, "X\r", "1\nX\n"),
        # A mixed file: a replaced line keeps its own ending.
        ("1\r\n2\n3\r\n", "replace-line", 2, "X", "1\r\nX\n3\r\n"),
        ("1\n2\r\n", "replace-line", 2, "X", "1\nX\r\n"),
        # An inserted line takes the FIRST line's ending.
        ("1\r\n2\n", "insert-line", 2, "X", "1\r\nX\r\n2\n"),
        ("1\n2\r\n", "insert-line", 2, "X", "1\nX\n2\r\n"),
        ("", "insert-line", 1, "X", "X\n"),
    ],
)
def test_an_edit_follows_the_files_line_ending(
    tmp_path, before, kind, line, new, after
):
    root = write_bundle(tmp_path, {})
    root.mkdir(parents=True, exist_ok=True)
    (root / "a.md").write_bytes(before.encode())
    assert apply(root, edit(root, "a.md", kind, line=line, new=new)) == 0
    assert (root / "a.md").read_bytes() == after.encode()


def test_a_failed_ending_check_is_not_read_as_terminated(tmp_path):
    """Answering False would write a bare LF after the last line."""
    with pytest.raises(OSError):
        migrate._is_unterminated(str(tmp_path / "missing.md"))


def test_a_failed_ending_check_writes_no_file(tmp_path, monkeypatch):
    """The second file's check fails; the first must not be written either."""
    root = write_bundle(tmp_path, {})
    root.mkdir(parents=True, exist_ok=True)
    names = ("a.md", "b.md")
    for name in names:
        (root / name).write_bytes(b"1\r\n2")

    def check(path):
        if path.endswith("b.md"):
            raise OSError("unreadable")
        return True

    monkeypatch.setattr(migrate, "_is_unterminated", check)
    edits = [edit(root, name, "insert-line", line=1, new="X") for name in names]
    edits.append(edit(root, "a-new/index.md", "create", new="N\n"))
    with pytest.raises(OSError, match="unreadable"):
        apply(root, *edits)
    assert [(root / name).read_bytes() for name in names] == [b"1\r\n2"] * 2
    assert not (root / "a-new").exists()


def test_an_unreadable_file_writes_no_file(tmp_path):
    """Read as empty, b.md would be replaced by just the inserted line."""
    root = write_bundle(tmp_path, {"a.md": "1\n"})
    (root / "b.md").mkdir()  # open() raises for any user, root included
    names = ("a.md", "b.md")
    edits = [edit(root, name, "insert-line", line=1, new="X") for name in names]
    with pytest.raises(OSError):
        apply(root, *edits)
    assert (root / "a.md").read_text() == "1\n"


@pytest.mark.parametrize("shape", ["file", "dangling"])
@pytest.mark.parametrize("name", ["z/index.md", "z/y/index.md"])
def test_a_parent_that_is_not_a_directory_is_refused(tmp_path, capsys, shape, name):
    root = write_bundle(tmp_path, {"a.md": "1\n"})
    if shape == "file":
        (root / "z").write_text("x\n")
    else:
        (root / "z").symlink_to("missing")
    good = edit(root, "a.md", "replace-line", line=1, new="WRITTEN")
    assert apply(root, good, edit(root, name, "create", new="N\n")) == 2
    assert apply(root, good, edit(root, "a.md", "move", old="a.md", new=name)) == 2
    assert capsys.readouterr().err.count("z is not a directory") == 2
    assert (root / "a.md").read_text() == "1\n"


@pytest.mark.parametrize("target", ["../out.md", "missing.md", "a.md"])
def test_a_symlink_is_never_written_through(tmp_path, capsys, target):
    """A dangling link does not "exist", so the root check alone misses it."""
    root = write_bundle(tmp_path / "b", {"a.md": "1\n"})
    (root / "index.md").symlink_to(root / target)
    assert apply(root, edit(root, "index.md", "create", new="N\n")) == 2
    assert "is a symlink" in capsys.readouterr().err
    assert (root / "a.md").read_text() == "1\n"
    assert not (root / "missing.md").exists()
    assert not (root / "../out.md").exists()


@pytest.mark.parametrize("order", [1, -1])
def test_line_numbers_refer_to_the_file_as_planned(tmp_path, order):
    """An insert must not shift the target of an edit further down."""
    root = write_bundle(tmp_path, {"a.md": "1\n2\n3\n4\n"})
    edits = [
        edit(root, "a.md", "insert-line", line=2, new="new"),
        edit(root, "a.md", "replace-line", line=3, new="THREE"),
        edit(root, "a.md", "insert-block", line=5, new="p\nq"),
    ]
    assert apply(root, *edits[::order]) == 0
    assert (root / "a.md").read_text() == "1\nnew\n2\nTHREE\n4\np\nq\n"


def test_create_makes_missing_directories(tmp_path):
    root = write_bundle(tmp_path, {})
    assert apply(root, edit(root, "x/y/index.md", "create", new="# Y\n")) == 0
    assert snapshot(root) == {"x/y/index.md": b"# Y\n"}


def test_a_file_is_edited_at_its_old_path_and_then_moved(tmp_path):
    root = write_bundle(tmp_path, {"a.md": "1\n"})
    move = edit(root, "a.md", "move", old="a.md", new="g/a.md")
    replace = edit(root, "a.md", "replace-line", line=1, new="X")
    assert apply(root, move, replace) == 0
    assert snapshot(root) == {"g/a.md": b"X\n"}


# --- apply_edits: refusing -----------------------------------------------------


def test_every_refusal_happens_before_the_first_write(tmp_path, capsys):
    root = write_bundle(tmp_path / "b", {"a.md": "1\n", "b.md": "1\n"})
    write_bundle(tmp_path, {"out.md": "outside\n"})
    (root / "leak.md").symlink_to(tmp_path / "out.md")
    good = edit(root, "a.md", "replace-line", line=1, new="WRITTEN")
    bad = {
        "leak.md is a symlink": edit(root, "leak.md", "replace-line", line=1, new="X"),
        "../new/x.md resolves outside": edit(root, "../new/x.md", "create", new="X"),
        "to move through it": edit(
            root, "b.md", "move", old="b.md", new="../../escaped/b.md"
        ),
    }
    before = snapshot(tmp_path)
    for message, escaping in bad.items():
        assert apply(root, good, escaping) == 2, message
        assert message in capsys.readouterr().err
        assert snapshot(tmp_path) == before


def test_a_path_missing_from_the_plan_is_refused(tmp_path, capsys):
    root = write_bundle(tmp_path, {"a.md": "1\n", "b.md": "1\n"})
    edits = [
        edit(root, name, "replace-line", line=1, new="X") for name in ("a.md", "b.md")
    ]
    assert migrate.apply_edits(edits, {str(root / "a.md")}, str(root)) == 2
    assert "b.md is not in the reviewed plan" in capsys.readouterr().err
    assert snapshot(root) == {"a.md": b"1\n", "b.md": b"1\n"}


# --- apply_moves ---------------------------------------------------------------


def test_a_move_in_a_repo_keeps_its_history(tmp_path):
    root = write_bundle(tmp_path, {"a.md": "one\ntwo\nthree\n"})
    commit_all(root)
    assert apply(root, edit(root, "a.md", "move", old="a.md", new="g/a.md")) == 0
    # Staged as a rename, which a delete plus create would not be.
    assert git(root, "status", "--porcelain").strip() == "R  a.md -> g/a.md"


def test_a_move_git_refuses_still_happens(tmp_path):
    """`git mv` fails on an untracked file, and the rename is the contract."""
    root = write_bundle(tmp_path, {"tracked.md": ""})
    commit_all(root)
    write_bundle(root, {"new.md": "x"})
    assert apply(root, edit(root, "new.md", "move", old="new.md", new="g/n.md")) == 0
    assert snapshot(root) == {"g/n.md": b"x", "tracked.md": b""}


def test_a_move_without_git_installed(tmp_path, monkeypatch):
    root = write_bundle(tmp_path / "b", {"a.md": "x"})
    monkeypatch.setenv("PATH", str(tmp_path / "no-bin"))
    assert apply(root, edit(root, "a.md", "move", old="a.md", new="g/a.md")) == 0
    assert snapshot(root) == {"g/a.md": b"x"}


def test_a_vanished_source_is_skipped(tmp_path):
    root = write_bundle(tmp_path, {"b.md": "x"})
    gone = edit(root, "a.md", "move", old="a.md", new="g/a.md")
    present = edit(root, "b.md", "move", old="b.md", new="g/b.md")
    assert migrate.apply_moves([gone, present], str(root)) == 0
    assert snapshot(root) == {"g/b.md": b"x"}


# --- tree_is_dirty -------------------------------------------------------------


def test_tree_is_dirty_looks_only_at_the_bundle(tmp_path, monkeypatch):
    repo = write_bundle(tmp_path / "repo", {"mem/a.md": "x", "src.py": "x"})
    commit_all(repo)
    root = str(repo / "mem")
    # Run from another directory: the status must be the bundle's own.
    monkeypatch.chdir(tmp_path)
    assert migrate.tree_is_dirty(root) == (False, "")

    (repo / "src.py").write_text("changed")
    assert migrate.tree_is_dirty(root) == (False, "")

    (repo / "mem/a.md").write_text("changed")
    dirty, detail = migrate.tree_is_dirty(root)
    assert dirty and "mem/a.md" in detail


def test_no_repo_or_no_git_is_not_dirty(tmp_path, monkeypatch):
    root = write_bundle(tmp_path / "b", {"a.md": "x"})
    assert migrate.tree_is_dirty(str(root)) == (False, "")
    monkeypatch.setenv("PATH", str(tmp_path / "no-bin"))
    assert migrate.tree_is_dirty(str(root)) == (False, "")


# --- main apply ----------------------------------------------------------------

UNTYPED = "---\nname: x\n---\n"


@pytest.mark.parametrize(
    ("files", "args", "rc", "messages"),
    [
        ({"a.md": concept()}, [], 2, ["requires --confirm"]),
        (
            {"a.md": concept()},
            ["--transform", "split-index", "--confirm"],
            2,
            ["'split-index' is plan-only", "did not make"],
        ),
        (
            {"a.md": concept("[[a]]"), "odd.md": UNTYPED},
            ["--confirm"],
            3,
            ["1 file(s) need a human choice", "odd.md: no inference rule", "feedback"],
        ),
    ],
    ids=["unconfirmed", "plan-only", "ambiguous"],
)
def test_main_apply_refuses(tmp_path, monkeypatch, run_main, files, args, rc, messages):
    root = write_bundle(tmp_path, files)
    monkeypatch.setenv("OKF_BUNDLE_ROOT", str(root))
    before = snapshot(root)
    got, out, err = run_main(migrate, ["migrate.py", "apply", *args])
    assert (got, out) == (rc, "")
    for message in messages:
        assert message in err
    assert snapshot(root) == before


def test_main_apply_needs_a_clean_tree_or_allow_dirty(tmp_path, monkeypatch, run_main):
    root = write_bundle(tmp_path, {"a.md": concept()})
    commit_all(root)
    (root / "a.md").write_text(concept("[[a]]"))
    monkeypatch.setenv("OKF_BUNDLE_ROOT", str(root))
    before = snapshot(root)

    rc, _, err = run_main(migrate, ["migrate.py", "apply", "--confirm"])
    assert rc == 2 and "uncommitted changes" in err and "a.md" in err
    assert snapshot(root) == before

    args = ["migrate.py", "apply", "--confirm", "--allow-dirty"]
    assert run_main(migrate, args) == (0, "", "")
    assert (root / "a.md").read_text() == concept("[a](/a.md)")


def test_main_apply_migrates_once_and_then_finds_nothing(
    tmp_path, monkeypatch, run_main
):
    files = {
        "feedback/a.md": UNTYPED + "\none\n[[b]]\nthree\n",
        "b.md": "---\nmetadata:\n  type: project\n---\n",
    }
    root = write_bundle(tmp_path, files)
    monkeypatch.setenv("OKF_BUNDLE_ROOT", str(root))
    args = ["migrate.py", "apply", "--confirm"]

    assert run_main(migrate, args) == (0, "", "")
    after = snapshot(root)
    assert after["feedback/a.md"].decode() == (
        "---\ntype: feedback\nname: x\n---\n\none\n[b](/b.md)\nthree\n"
    )
    assert after["b.md"].decode() == (
        "---\ntype: project\nmetadata:\n  type: project\n---\n"
    )
    assert after["index.md"].endswith(b"- [b](b.md)\n")

    assert run_main(migrate, args) == (0, "", "")
    assert snapshot(root) == after


def test_main_apply_runs_only_the_named_transform(tmp_path, monkeypatch, run_main):
    root = write_bundle(tmp_path, {"odd.md": UNTYPED + "[[odd]]\n"})
    monkeypatch.setenv("OKF_BUNDLE_ROOT", str(root))
    args = ["migrate.py", "apply", "--transform", "wikilink-convert", "--confirm"]
    assert run_main(migrate, args) == (0, "", "")
    assert snapshot(root) == {"odd.md": (UNTYPED + "[odd](/odd.md)\n").encode()}
