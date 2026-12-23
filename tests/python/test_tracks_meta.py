"""Unit tests for plugins/workflow/scripts/tracks_meta.py (#1647)."""

from __future__ import annotations

import json
import re
import subprocess
from types import SimpleNamespace

import pytest
from conftest import load_tool

tm = load_tool("plugins/workflow/scripts/tracks_meta.py")


@pytest.mark.parametrize(
    ("body", "source"),
    [
        ("Follow-up to #1585.", 1585),
        ("follow up of #7", 7),
        ("Deferred from PR #1628 (review cycle 0, finding 1).", 1628),
        ("Found while shipping #1611 (PR #1613).", 1611),
        ("Found in the pre-PR review of #1587.", 1587),
        ("Refs #12", 12),
        # The clearer phrase wins, wherever it stands.
        ("Refs #12\nFollow-up to #13", 13),
        ("Related: #1626, #1058", None),
        ("It was found. Later #4 broke", None),
        ("", None),
    ],
)
def test_body_source(body, source):
    assert tm.body_source(body) == source


@pytest.mark.parametrize(
    ("body", "deps"),
    [
        ("Blocked by #1 and #2, #3", {1, 2, 3}),
        ("depends-on: #4\nDepends on #5", {4, 5}),
        ("Depends on the weather, see #6", set()),
        ("Related: #7", set()),
    ],
)
def test_body_deps(body, deps):
    assert tm.body_deps(body) == deps


def test_body_paths():
    body = (
        "`plugins/workflow/scripts/ci-wait.sh:12` and/or ci-full-run.sh, "
        "under tests/golem-scripts/, never plugins/ alone. "
        "See https://github.com/o/r/blob/main/x.py for v0.23.0."
    )
    assert tm.body_paths(body) == {
        "plugins/workflow/scripts/ci-wait.sh",
        "ci-full-run.sh",
        "tests/golem-scripts/",
    }


@pytest.mark.parametrize(
    ("a", "b", "hit"),
    [
        ("x.sh", "dir/x.sh", 1),
        ("ax.sh", "dir/x.sh", 0),
        ("a/b/", "a/b/c.py", 1),
        ("a/b/", "a/bc/c.py", 0),
        ("a/x.sh", "b/x.sh", 0),
    ],
)
def test_overlap(a, b, hit):
    assert tm.overlap(frozenset({a}), frozenset({b})) == hit
    assert tm.overlap(frozenset({b}), frozenset({a})) == hit


@pytest.mark.parametrize(
    ("labels", "weight"),
    [
        (["effort/trivial"], 1),
        (["effort/small"], 2),
        (["effort/medium"], 4),
        (["effort/large"], 8),
        (["type/bug"], 4),
    ],
)
def test_weight(labels, weight):
    assert tm.make_issue(1, "OPEN", labels, "").weight == weight


def test_branch_issue():
    assert tm.branch_issue("feature/issue-12", "feature/issue-") == 12
    assert tm.branch_issue("feature/issue-12-x", "feature/issue-") is None
    assert tm.branch_issue("main", "feature/issue-") is None


def test_from_file(tmp_path):
    path = tmp_path / "meta.json"
    path.write_text('{"issues": {"1": {"body": "Refs #2"}}, "prs": {"1": ["a.sh"]}}')
    meta = tm.from_file(path)
    assert meta.get(1).source == 2
    assert meta.prs == {1: frozenset({"a.sh"})}
    with pytest.raises(tm.MetaError, match="no metadata for #9"):
        meta.get(9)
    path.write_text("[]")
    with pytest.raises(tm.MetaError, match="cannot read"):
        tm.from_file(path)


def test_run_failures_are_loud(monkeypatch):
    def answer(rc, out="", err=""):
        done = SimpleNamespace(returncode=rc, stdout=out, stderr=err)
        monkeypatch.setattr(tm.subprocess, "run", lambda *a, **k: done)

    answer(1, err="HTTP 502")
    with pytest.raises(tm.MetaError, match="exited 1: HTTP 502"):
        tm.run(["gh"])
    answer(1, out='{"data": {}}', err="partial")
    assert tm.run(["gh"], partial=True) == '{"data": {}}'
    answer(0, out="<html>")
    with pytest.raises(tm.MetaError, match="did not answer with JSON"):
        tm.call_json(["gh"])

    def boom(exc):
        def raiser(*_, **__):
            raise exc

        monkeypatch.setattr(tm.subprocess, "run", raiser)

    boom(FileNotFoundError())
    with pytest.raises(tm.MetaError, match="not found on PATH"):
        tm.run(["gh"])
    boom(subprocess.TimeoutExpired("gh", 1))
    with pytest.raises(tm.MetaError, match="no answer"):
        tm.run(["gh"])


class FakeGh:
    """Answers GraphQL queries from a table, recording every call."""

    def __init__(self, issues, prs=None, branches=None):
        self.issues, self.prs, self.branches = issues, prs or {}, branches or {}
        self.calls = []

    def __call__(self, argv, partial=False):
        query = argv[-1]
        self.calls.append(query)
        repo = {}
        for n in map(int, re.findall(r"i\d+:issue\(number:(\d+)\)", query)):
            item = self.issues.get(n)
            repo[f"i{n}"] = item and {
                "state": item[0],
                "body": item[1],
                "labels": {"nodes": [{"name": "effort/small"}]},
            }
        for n in map(int, re.findall(r"n\d+:issueOrPullRequest\(number:(\d+)", query)):
            repo[f"n{n}"] = (
                {"headRefName": self.branches[n]} if n in self.branches else {}
            )
        found = re.search(r'headRefName:"feature/issue-(\d+)"', query)
        if found:
            pages = self.prs.get(int(found[1]))
            at = 1 if "after:" in query else 0
            repo["pullRequests"] = {
                "nodes": pages
                and [
                    {
                        "files": {
                            "nodes": [{"path": p} for p in pages[at]],
                            "pageInfo": {
                                "hasNextPage": at + 1 < len(pages),
                                "endCursor": "c",
                            },
                        }
                    }
                ]
                or []
            }
        return json.dumps({"data": {"repository": repo}})


def test_github_fetch(monkeypatch):
    fake = FakeGh(
        {
            1: ("OPEN", "Deferred from PR #50"),
            2: ("CLOSED", None),
            3: ("OPEN", "Refs #51"),
        },
        prs={1: [["a.sh"], ["b.sh"]]},
        branches={50: "feature/issue-40", 51: "other"},
    )
    monkeypatch.setattr(tm, "run", fake)
    meta = tm.fetch(tm.GitHub("feature/issue-"), {3}, {1, 2})
    assert meta.get(1).source == 40, "a PR source resolves to its issue"
    assert meta.get(3).source == 51, "a source that is no golem PR is kept"
    assert meta.get(2).closed
    assert meta.prs == {1: frozenset({"a.sh", "b.sh"})}, "every page is read"
    assert not any("issue-2" in q for q in fake.calls), "a closed head has no PR"


@pytest.mark.parametrize(("size", "calls"), [(1, 2), (50, 2), (51, 3)])
def test_github_call_count_does_not_follow_the_queue(monkeypatch, size, calls):
    fake = FakeGh({n: ("OPEN", "Refs #999") for n in range(1, size + 1)})
    monkeypatch.setattr(tm, "run", fake)
    tm.fetch(tm.GitHub("feature/issue-"), set(range(1, size + 1)), set())
    assert len(fake.calls) == calls


def test_github_missing_issue_and_empty_answer(monkeypatch):
    monkeypatch.setattr(tm, "run", FakeGh({}))
    with pytest.raises(tm.MetaError, match="no issue #1"):
        tm.fetch(tm.GitHub("p"), {1}, set())
    monkeypatch.setattr(tm, "run", lambda *a: '{"data": null}')
    with pytest.raises(tm.MetaError, match="without repository data"):
        tm.fetch(tm.GitHub("p"), {1}, set())


def test_gitlab_fetch(monkeypatch):
    calls = []

    def fake(argv, partial=False):
        calls.append(argv[-1])
        if "/issues?" in argv[-1]:
            row = {"iid": 1, "state": "opened", "labels": ["effort::large"]}
            return json.dumps([row | {"description": None}])
        if "source_branch=feature%2Fissue-1" in argv[-1]:
            return '[{"iid": 9}]'
        page = 100 if argv[-1].endswith("page=1") else 1
        return json.dumps([{"new_path": f"f{page}-{i}.py"} for i in range(page)])

    monkeypatch.setattr(tm, "run", fake)
    meta = tm.fetch(tm.GitLab("feature/issue-"), set(), {1})
    assert meta.get(1).weight == 8 and not meta.get(1).closed
    assert len(meta.prs[1]) == 101
    with pytest.raises(tm.MetaError, match="no issue #2"):
        tm.fetch(tm.GitLab("p"), {2}, set())


def test_unexpected_shape_is_a_meta_error(monkeypatch):
    monkeypatch.setattr(tm, "run", lambda *a: '[{"iid": 1}]')
    with pytest.raises(tm.MetaError, match="unexpected answer"):
        tm.fetch(tm.GitLab("p"), {1}, set())
