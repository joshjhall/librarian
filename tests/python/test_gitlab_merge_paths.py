"""Unit tests for plugins/workflow/scripts/gitlab-merge-paths.py (#1898).

Its contract: a list of changed paths that GitLab cut short is `unknown`, unreadable
JSON is exit 3, and neither is ever a shorter list. What merge-when-green.sh does with
the answers (stubbed glab) is pinned in tests/waiters/65-human-merge.sh.
"""

from __future__ import annotations

import json

import pytest
from conftest import load_tool

gm = load_tool("plugins/workflow/scripts/gitlab-merge-paths.py")

SHA = "a" * 40
TIP = "b" * 40
TRIAL = "c" * 40
OTHER = "d" * 40
PAGES = ["--page-size", "2", "--max-pages", "3"]


def write(tmp_path, name, doc):
    path = tmp_path / name
    path.write_text(doc if isinstance(doc, str) else json.dumps(doc))
    return str(path)


def run(capsys, *args):
    """(exit code, stdout without its newline, stderr)"""
    rc = gm.main(list(args))
    out = capsys.readouterr()
    return rc, out.out.rstrip("\n"), out.err


def diff(old, new=None, a="100644", b="100644"):
    return {"old_path": old, "new_path": new or old, "a_mode": a, "b_mode": b}


def version(diffs, size=None, state="collected", sha=SHA):
    return {
        "head_commit_sha": sha,
        "state": state,
        "real_size": str(len(diffs)) if size is None else size,
        "diffs": diffs,
    }


def compare(diffs, timed_out=False):
    return {"compare_timeout": timed_out, "diffs": diffs}


@pytest.fixture
def paths(tmp_path, capsys):
    """Run `paths` over two documents: (rc, stdout, stderr, the paths or None)."""

    def go(mr, merge):
        out = tmp_path / "out"
        out.unlink(missing_ok=True)
        rc, line, err = run(
            capsys,
            *("paths", "--sha", SHA, "--out", str(out)),
            *("--version", write(tmp_path, "v", mr)),
            *("--compare", write(tmp_path, "c", merge)),
        )
        data = out.read_bytes() if out.exists() else None
        return rc, line, err, data

    return go


# --- the target branch -------------------------------------------------------------


def test_branch(tmp_path, capsys):
    doc = write(tmp_path, "b", {"commit": {"id": TIP}})
    assert run(capsys, "branch", doc)[:2] == (0, f"commit={TIP}")


@pytest.mark.parametrize(
    "doc", [[], {}, {"commit": None}, {"commit": {"id": "abc"}}, "<html>", ""]
)
def test_branch_unreadable(tmp_path, capsys, doc):
    rc, out, err = run(capsys, "branch", write(tmp_path, "b", doc))
    assert (rc, out) == (3, "") and err


@pytest.mark.parametrize(
    ("entries", "want"),
    [
        ([], "absent"),
        ([("README", "100644")], "absent"),
        ([("librarian.toml", "100644")], "file"),
        ([("librarian.toml", "100755")], "file"),
        ([("librarian.toml", "120000")], "not-a-file"),
        ([("librarian.toml", "040000")], "not-a-file"),
        ([("librarian.toml", "160000")], "not-a-file"),
        ([(".librarian.toml", "100644")], "hidden"),
        ([("librarian.toml", "100644"), (".librarian.toml", "100644")], "hidden"),
        ([("Librarian.toml", "100644")], "absent"),
    ],
)
def test_config_kind(entries, want):
    assert gm.config_kind([{"name": n, "mode": m} for n, m in entries]) == want


def test_config_reads_every_page(tmp_path, capsys):
    row = {"name": "a", "mode": "100644"}
    one = write(tmp_path, "1", [row, row])
    two = write(tmp_path, "2", [{"name": "librarian.toml", "mode": "100644"}])
    chain = ["config", *PAGES, "--chain"]
    assert run(capsys, *chain, f"{one},{two}")[:2] == (0, "config=file")
    rc, out, err = run(capsys, *chain, one)
    assert (rc, out) == (3, "") and "incomplete read" in err, "never `absent`"


# --- which diff version --------------------------------------------------------------


@pytest.mark.parametrize(
    ("rows", "want"),
    [
        ([], "-"),
        ([(5, SHA)], "5"),
        ([(4, OTHER), (5, SHA)], "5"),
        ([(5, SHA), (4, OTHER)], "5"),
        ([(5, SHA), (6, OTHER)], "-"),
    ],
)
def test_newest_version(rows, want):
    rows = [{"id": i, "head_commit_sha": s} for i, s in rows]
    assert gm.newest_version(rows, SHA) == want


@pytest.mark.parametrize("row", [{"id": 5}, {"id": "5", "head_commit_sha": SHA}, 7])
def test_version_unreadable(tmp_path, capsys, row):
    chain = write(tmp_path, "v", [row])
    assert run(capsys, "version", "--sha", SHA, *PAGES, "--chain", chain)[0] == 3


# --- the trial merge -----------------------------------------------------------------


def test_trial(tmp_path, capsys):
    good = write(tmp_path, "t", {"commit_id": TRIAL})
    assert run(capsys, "trial", good)[:2] == (0, f"commit={TRIAL}")
    assert run(capsys, "trial", write(tmp_path, "t", {"message": "no"}))[0] == 3


@pytest.mark.parametrize(
    ("commit", "parents", "want"),
    [
        (TRIAL, [TIP, SHA], (0, "tied=1")),
        (TRIAL, [OTHER, SHA], (0, "tied=0")),
        (TRIAL, [TIP, OTHER], (0, "tied=0")),
        (TRIAL, [SHA, TIP], (0, "tied=0")),
        (TRIAL, [TIP], (3, "")),
        (OTHER, [TIP, SHA], (3, "")),
    ],
)
def test_tied(tmp_path, capsys, commit, parents, want):
    doc = write(tmp_path, "c", {"id": commit, "parent_ids": parents})
    args = ["tied", "--target", TIP, "--sha", SHA, "--commit", TRIAL, doc]
    assert run(capsys, *args)[:2] == want


# --- the changed paths ---------------------------------------------------------------


def test_paths_union(paths):
    mr = version([diff("a", "b"), diff("x y"), diff("é")])
    merge = compare([diff("moved/a"), diff("x y")])
    rc, line, _, data = paths(mr, merge)
    assert (rc, line) == (0, "paths=5")
    assert data == "a\0b\0moved/a\0x y\0é\0".encode()


@pytest.mark.parametrize(
    "modes", [("160000", "160000"), ("0", "160000"), ("160000", "0")]
)
def test_paths_submodule_is_a_directory(paths, modes):
    sub = diff("vendor", None, *modes)
    assert paths(version([sub]), compare([]))[3] == b"vendor/\0"


@pytest.mark.parametrize(
    ("mr", "merge", "why"),
    [
        (version([diff("a")], "1+"), compare([]), "diff-incomplete"),
        (version([diff("a")], "1000+"), compare([]), "diff-incomplete"),
        (version([diff("a")], "2"), compare([]), "diff-incomplete"),
        (version([diff("a")], 1), compare([]), "diff-incomplete"),
        (version([], "overflow"), compare([]), "diff-incomplete"),
        (version([diff("a")], state="overflow"), compare([]), "diff-incomplete"),
        (version([], state="without_files"), compare([]), "diff-incomplete"),
        (version([diff("a")], state="empty"), compare([]), "diff-incomplete"),
        (version([], "3", "empty"), compare([]), "diff-incomplete"),
        (version([diff("a")]), compare([], True), "compare-incomplete"),
    ],
)
def test_paths_cut_short(paths, mr, merge, why):
    assert paths(mr, merge) == (0, f"unknown={why}", "", None)


@pytest.mark.parametrize("size", [None, "", "0"])
def test_paths_empty_mr(paths, size):
    mr = version([], state="empty") | {"real_size": size}
    assert paths(mr, compare([]))[1::2] == ("paths=0", b"")


@pytest.mark.parametrize(
    ("mr", "merge"),
    [
        (version([diff("a")], sha=OTHER), compare([])),
        ({k: v for k, v in version([]).items() if k != "real_size"}, compare([])),
        (version([{"old_path": "a"}]), compare([])),
        (version([diff("a\0b")]), compare([])),
        (version([diff("a") | {"new_path": ""}]), compare([])),
        (version([diff("a") | {"b_mode": None}]), compare([])),
        (version([diff("\ud800")]), compare([])),
        (version([]), {"diffs": []}),
        (version([]), {"diffs": [], "compare_timeout": None}),
        (version([]), {"message": "404"}),
        ([], compare([])),
    ],
)
def test_paths_unreadable(paths, mr, merge):
    rc, line, err, data = paths(mr, merge)
    assert (rc, line, data) == (3, "", None) and err


# --- arguments -----------------------------------------------------------------------


@pytest.mark.parametrize(
    "args",
    [
        [],
        ["nope"],
        ["branch"],
        ["branch", "a", "b"],
        ["version", *PAGES, "--chain", "x"],
        ["paths", "--sha", SHA],
        ["tied", "--target", "abc", "--sha", SHA, "--commit", TRIAL, "f"],
        ["config", "--page-size", "0", "--max-pages", "1", "--chain", "x"],
        ["trial", "--sha", SHA, "x"],
    ],
)
def test_usage(capsys, args):
    assert run(capsys, *args)[0] == 2


def test_help(capsys):
    assert run(capsys, "--help")[:2] == (0, gm.USAGE)
