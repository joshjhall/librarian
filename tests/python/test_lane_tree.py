"""Unit tests for plugins/workflow/scripts/lane_tree.py (#1777). Git is real."""

from __future__ import annotations

import os

import pytest
from lane_helpers import Done, LaneError, add_worktree, git, make_env, tree

FILE_OK = ("-c", "protocol.file.allow=always")


@pytest.fixture
def env(tmp_path):
    return make_env(tmp_path)


@pytest.fixture
def top(env):
    add_worktree(env.root, 7)
    return env.worktree(7)


def commit(where, message="files"):
    git(where, "add", ".")
    git(where, "commit", "-q", "--allow-empty", "-m", message)
    return git(where, "rev-parse", "HEAD")


def work(env, top):
    return tree.look(env, top)[0]


def test_a_clean_worktree_holds_nothing(env, top):
    assert tree.look(env, top) == (0, 0)


def test_changed_and_untracked_files_are_work_and_ignored_ones_are_counted(env, top):
    (top / ".gitignore").write_text("*.log\n")
    commit(top)
    (top / "a.log").touch()
    assert tree.look(env, top) == (0, 1)
    (top / "new.txt").touch()
    (top / ".gitignore").write_text("*.log\n#\n")
    assert tree.look(env, top) == (2, 1)


def test_a_rename_is_one_change(env, top):
    (top / "a.txt").write_text("text")
    commit(top)
    git(top, "mv", "a.txt", "b.txt")
    assert work(env, top) == 1


def test_an_unchanged_link_that_git_calls_modified_is_clean(env, top, monkeypatch):
    link = top / "AGENTS.md"
    link.symlink_to("CLAUDE.md")
    commit(top)
    real, stale = type(env).git, " M AGENTS.md\0"

    def stat_is_stale(self, where, *args):
        return Done(0, stale) if "status" in args else real(self, where, *args)

    monkeypatch.setattr(type(env), "git", stat_is_stale)
    assert work(env, top) == 0
    stale += " M other.txt\0"
    assert work(env, top) == 1
    stale = " M AGENTS.md\0"
    link.unlink()
    link.symlink_to("elsewhere")
    assert work(env, top) == 1


@pytest.mark.parametrize("flag", ["--skip-worktree", "--assume-unchanged"])
def test_an_edit_that_an_index_flag_hides_is_work(env, top, flag):
    (top / "a b.txt").write_text("text")
    (top / "link").symlink_to("a")
    commit(top)
    git(top, "update-index", flag, "a b.txt", "link")
    assert work(env, top) == 0, "the flag alone changes nothing"
    (top / "a b.txt").write_text("edited")
    assert work(env, top) == 1
    (top / "link").unlink()
    (top / "link").symlink_to("b")
    assert work(env, top) == 2
    (top / "a b.txt").unlink()
    (top / "link").unlink()
    assert work(env, top) == 0, "an absent file holds no work"


def test_a_hidden_edit_in_a_file_with_an_odd_name_is_work(env, top):
    names = ["a\rb", os.fsdecode(b"c\xffd")]
    try:
        for name in names:
            (top / name).write_text("text")
    except OSError:
        pytest.skip("this file system takes no such name")
    commit(top)
    git(top, "update-index", "--skip-worktree", *names)
    assert work(env, top) == 0
    for name in names:
        (top / name).write_text("edited")
    assert work(env, top) == 2


@pytest.fixture
def source(tmp_path):
    """The remote of the submodule."""
    where = tmp_path / "source"
    where.mkdir()
    git(where, "init", "-q", "-b", "main")
    (where / "f.txt").write_text("text")
    commit(where)
    return where


@pytest.fixture
def module(top, source):
    git(top, *FILE_OK, "submodule", "add", "-q", str(source), "sub")
    commit(top)
    return top / "sub"


def test_a_submodule_that_its_remote_has_is_clean(env, top, module):
    assert work(env, top) == 0


def test_a_change_in_a_submodule_is_work_whatever_git_is_configured_to_hide(
    env, top, module
):
    git(env.root, "config", "diff.ignoreSubmodules", "all")
    git(module, "config", "status.showUntrackedFiles", "no")
    (module / "new.txt").touch()
    assert work(env, top) > 0
    (module / "new.txt").unlink()
    git(module, "update-index", "--skip-worktree", "f.txt")
    (module / "f.txt").write_text("edited")
    assert work(env, top) > 0


def detached(module):
    was = git(module, "rev-parse", "HEAD")
    git(module, "checkout", "-q", "--detach")
    commit(module, "work")
    git(module, "checkout", "-q", was)


def tagged(module):
    detached(module)
    git(module, "tag", "keep", "HEAD@{1}")


def stashed(module):
    (module / "f.txt").write_text("edited")
    git(module, "stash", "-q")


def recorded(module):
    commit(module, "work")
    commit(module.parent, "bump")


@pytest.mark.parametrize("make", [detached, tagged, stashed, recorded])
@pytest.mark.parametrize("gone", ["", "deinit", "rm"])
def test_a_commit_that_only_the_worktrees_submodule_has_is_work(
    env, top, module, make, gone
):
    make(module)
    if gone == "deinit":
        git(top, "submodule", "--quiet", "deinit", "-f", "sub")
    elif gone == "rm":
        git(top, "rm", "-qf", "sub")
        commit(top, "without")
    assert git(top, "status", "--porcelain") == ""
    assert work(env, top) == 1


def test_a_commit_that_the_main_checkout_also_has_is_safe(env, top, module):
    recorded(module)
    git(env.root, "merge", "-q", "feature/issue-7")
    git(env.root, *FILE_OK, "submodule", "update", "-q", "--init", check=False)
    assert work(env, top) == 1
    git(env.root / "sub", *FILE_OK, "fetch", "-q", str(module), "HEAD")
    assert work(env, top) == 0


def test_a_commit_that_was_pushed_is_safe(env, top, module):
    recorded(module)
    git(module, *FILE_OK, "push", "-q", "origin", "HEAD:refs/heads/topic")
    assert work(env, top) == 0


def test_a_nested_submodule_is_looked_at_too(env, top, module, tmp_path):
    deep = tmp_path / "deep"
    deep.mkdir()
    git(deep, "init", "-q")
    commit(deep)
    git(module, *FILE_OK, "submodule", "add", "-q", str(deep), "deep")
    commit(module, "deep")
    git(module, *FILE_OK, "push", "-q", "origin", "HEAD:refs/heads/topic")
    commit(top, "bump")
    assert work(env, top) == 0
    detached(module / "deep")
    assert work(env, top) == 1


def test_a_submodule_with_its_own_git_directory_is_looked_at(env, top):
    inner = top / "inner"
    inner.mkdir()
    git(inner, "init", "-q")
    commit(inner)
    commit(top)
    assert work(env, top) == 1, "no remote has it"


@pytest.mark.parametrize("command", ["status", "ls-files", "rev-parse", "rev-list"])
def test_a_failed_git_command_is_an_error(env, top, module, monkeypatch, command):
    real = type(env).git

    def broken(self, where, *args):
        failed = command in args
        return Done(128, "", "fatal: bad") if failed else real(self, where, *args)

    monkeypatch.setattr(type(env), "git", broken)
    with pytest.raises(LaneError, match="fatal: bad"):
        tree.look(env, top)


@pytest.mark.parametrize("how", ["deinit", "never"])
def test_a_file_in_a_submodule_without_a_checkout_is_work(env, top, module, how):
    if how == "deinit":
        git(top, "submodule", "--quiet", "deinit", "-f", "sub")
    else:
        git(env.root, "merge", "-q", "feature/issue-7")
        git(env.root, "worktree", "add", "-q", "-b", "feature/issue-8", "wt8")
        top = env.root / "wt8"
    assert list((top / "sub").iterdir()) == []
    assert work(env, top) == 0
    (top / "sub/new.txt").touch()
    assert git(top, "status", "--porcelain", "--ignore-submodules=none") == ""
    assert work(env, top) == 1


def test_a_symlink_in_place_of_a_submodule_is_never_clean(env, top, module, tmp_path):
    git(top, "submodule", "--quiet", "deinit", "-f", "sub")
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    (elsewhere / "a.txt").touch()
    (top / "sub").rmdir()
    (top / "sub").symlink_to(elsewhere)
    try:
        assert work(env, top) > 0
    except LaneError as exc:
        assert "symbolic link" in str(exc)  # git 2.56 refuses to look


def test_a_file_in_a_nested_submodule_without_a_checkout_is_work(
    env, top, module, source
):
    git(module, *FILE_OK, "submodule", "add", "-q", str(source), "deep")
    commit(module, "deep")
    git(module, *FILE_OK, "push", "-q", "origin", "HEAD:refs/heads/topic")
    commit(top, "bump")
    git(module, "submodule", "--quiet", "deinit", "-f", "deep")
    assert work(env, top) == 0
    (module / "deep/new.txt").touch()
    assert work(env, top) == 1


def test_an_unreadable_submodule_directory_is_an_error(env, top, module, monkeypatch):
    git(top, "submodule", "--quiet", "deinit", "-f", "sub")

    def fail(_):
        raise PermissionError(13, "denied")

    monkeypatch.setattr(tree.os, "listdir", fail)
    with pytest.raises(LaneError, match="sub: denied"):
        work(env, top)


def test_too_many_commits_to_look_at_are_work(env, top, module, monkeypatch):
    recorded(module)
    git(env.root, "merge", "-q", "feature/issue-7")
    git(env.root, *FILE_OK, "submodule", "update", "-q", "--init", check=False)
    git(env.root / "sub", *FILE_OK, "fetch", "-q", str(module), "HEAD")
    assert work(env, top) == 0, "the main checkout has the commit"
    monkeypatch.setattr(tree, "_MOST_COMMITS", 0)
    assert work(env, top) == 1


def test_an_unreadable_module_directory_is_an_error(env, top, module, monkeypatch):
    real = os.walk

    def walk(where, onerror=None):
        if onerror:
            onerror(PermissionError(13, "denied", f"{where}/sub"))
        return real(where)

    monkeypatch.setattr(tree.os, "walk", walk)
    with pytest.raises(LaneError, match="modules/sub: denied"):
        work(env, top)
