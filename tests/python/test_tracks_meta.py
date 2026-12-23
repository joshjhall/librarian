"""Unit tests for plugins/workflow/scripts/tracks_meta.py (#1647)."""

from __future__ import annotations

import json
import re
import subprocess
import time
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
        (f"Refs #{'9' * 5000}", None),
        ("Follow-up of #0\nRefs #0", None),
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
        ("**Blocked by:** #5", {5}),
        ("**Depends on**: **#5**, #6", {5, 6}),
        ("_Blocked by_ #5", {5}),
        ("## Depends on\n\n- #5\n- [ ] #6 (also #7)\n\nText #8", {5, 6}),
        ("Blocked by:\r\n* #5\r\n2. #6, #7\r\n- see #8", {5, 6, 7}),
        ("Blocked by:\n#5", {5}),
        ("Depends on #5\n- #6 is a sibling", {5}),
        ("unblocked by #5", set()),
        ("Depends on:\n- #5\n\n#6 was the first report", {5}),
        ("Depends on:\n- #5\n\n- #6\n#7", {5, 6, 7}),
        ("Blocked by:\n- #5 depends on\n- #6\n\nDepends on:\n- #7", {5, 6, 7}),
        ("Blocked by:\n- #5 depends on #8\n- #6", {5, 6, 8}),
        ("Depends on:\n- #1,\n- #2,\r\n- #3\n", {1, 2, 3}),
        ("Depends on:\n- #1,\n  #2\n- #3", {1, 2, 3}),
        ("Depends on:\n- #1,\n\n#2 was the first report", {1}),
        ("Depends on:\n- #1,\n  and #2\n- #3", {1, 2, 3}),
        ("Depends on:\n- #1 and\n  #2\n- #3", {1, 2, 3}),
        ("Depends on:\n- #1\n  and #2\n- #3", {1, 2, 3}),
        ("Blocked by #1,\n\n#2 was the first report", {1}),
        ("Blocked by #1,\r\n\r\n#2 was the first report", {1}),
        ("Blocked by #1,\n#2 and\n#3\nand #4", {1, 2, 3, 4}),
        ("Blocked by #1,\n- #2,\n- #3", {1, 2, 3}),
        ("Blocked by #1 and\n- #2\n- #3", {1, 2, 3}),
        ("Blocked by #1, and\r\n- #2", {1, 2}),
        ("**Blocked by #1,**\n- #2", {1, 2}),
        ("**Blocked by #1 and**\n\n* #2", {1, 2}),
        ("Blocked by **#1**, **and**\n#2", {1, 2}),
        ("Blocked by #1 and\n\n#2 was the first report", {1}),
        ("Blocked by #1 and\n- see #2", {1}),
        ("**Blocked by #1**\n- #2 is a sibling", {1}),
        ("Blocked by #1,,\n- #2", {1, 2}),
        ("Blocked by #1 and see #2", {1}),
        ("Depends on #0, #5", {5}),
        (f"Depends on #{'9' * 5000}", set()),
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


@pytest.mark.parametrize(
    "body", ["a" * 65_000, "- #1 depends on\n" * 4_000], ids=["word", "list"]
)
def test_a_hostile_body_parses_fast(body):
    start = time.process_time()
    tm.make_issue(9, "OPEN", [], body)
    took = time.process_time() - start
    assert took < 1, f"parsing took {took:.1f} s"


def test_parse_time():
    assert tm.parse_time(None) is None
    utc = tm.parse_time("2026-12-01T10:00:00Z")
    assert tm.parse_time("2026-12-01T10:00:00") == utc, "no offset means UTC"
    assert tm.parse_time("2026-12-01T12:00:00+02:00") == utc
    with pytest.raises(tm.MetaError, match="not a timestamp: 'soon'"):
        tm.parse_time("soon")


@pytest.mark.parametrize(
    ("labels", "severity"),
    [
        (["severity/low"], "low"),
        (["severity/low", "severity/high"], "high"),
        (["effort/low"], None),
    ],
)
def test_severity(labels, severity):
    assert tm.make_issue(1, "OPEN", labels, "").severity == severity


def test_branch_issue():
    assert tm.branch_issue("feature/issue-12", "feature/issue-") == 12
    assert tm.branch_issue("feature/issue-12-x", "feature/issue-") is None
    assert tm.branch_issue("main", "feature/issue-") is None
    assert tm.branch_issue("feature/issue-0", "feature/issue-") is None


def test_from_file(tmp_path):
    path = tmp_path / "meta.json"
    times = {"created_at": "2026-12-01T10:00:00Z", "closed_at": "2026-12-02T10:00:00Z"}
    issue = {"body": "Refs #2. Depends on #3", "blocked_by": [4]} | times
    path.write_text(json.dumps({"issues": {"1": issue}, "prs": {"1": ["a.sh"]}}))
    meta = tm.from_file(path)
    assert meta.get(1).deps == {3, 4}
    assert meta.get(1).source == 2
    assert meta.get(1).created == tm.parse_time(times["created_at"])
    assert meta.get(1).closed_at == tm.parse_time(times["closed_at"])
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
    """Answers GraphQL and PR-file queries from a table, recording every call."""

    def __init__(self, issues, prs=None, branches=None, blocked=None, more=False):
        self.blocked, self.more = blocked or {}, more
        self.issues, self.prs, self.branches = issues, prs or {}, branches or {}
        self.calls = []

    def __call__(self, argv, partial=False):
        query = argv[-1]
        self.calls.append(query)
        found = re.search(r"/pulls/(\d+)/files\?per_page=100&page=(\d+)", query)
        if found:
            at = 100 * (int(found[2]) - 1)
            rows = []
            for name in self.prs[int(found[1]) - 100][at : at + 100]:
                old, _, new = name.rpartition(" -> ")
                rows.append({"filename": new})
                if old:
                    rows[-1]["previous_filename"] = old
            return json.dumps(rows)
        repo = {"nameWithOwner": "o/r"}
        for n in map(int, re.findall(r"i\d+:issue\(number:(\d+)\)", query)):
            item = self.issues.get(n)
            repo[f"i{n}"] = item and {
                "state": item[0],
                "body": item[1],
                "createdAt": "2026-12-01T10:00:00Z",
                "closedAt": item[2] if len(item) > 2 else None,
                "labels": {"nodes": [{"name": "effort/small"}]},
                "blockedBy": {
                    "pageInfo": {"hasNextPage": self.more},
                    "nodes": [
                        {"number": b, "repository": {"nameWithOwner": name}}
                        for b, name in self.blocked.get(n, [])
                    ],
                },
            }
        for n in map(int, re.findall(r"n\d+:issueOrPullRequest\(number:(\d+)", query)):
            repo[f"n{n}"] = (
                {
                    "headRefName": self.branches[n].removeprefix("fork:"),
                    "isCrossRepository": self.branches[n].startswith("fork:"),
                }
                if n in self.branches
                else {}
            )
        found = re.search(r'headRefName:"feature/issue-(\d+)"', query)
        if found:
            # Always a fork's PR first; ours is numbered 100 + the issue.
            nodes = [{"number": 99, "isCrossRepository": True}]
            if int(found[1]) in self.prs:
                ours = 100 + int(found[1])
                nodes.append({"number": ours, "isCrossRepository": False})
            page = {"hasNextPage": self.more}
            repo["pullRequests"] = {"nodes": nodes, "pageInfo": page}
        return json.dumps({"data": {"repository": repo}})


def test_github_fetch(monkeypatch):
    fake = FakeGh(
        {
            1: ("OPEN", "Deferred from PR #50"),
            2: ("CLOSED", None, "2026-12-02T10:00:00Z"),
            3: ("OPEN", "Refs #51"),
        },
        prs={1: [f"f{n}.sh" for n in range(100)] + ["old.sh -> new.sh"]},
        branches={50: "feature/issue-40", 51: "other"},
    )
    monkeypatch.setattr(tm, "run", fake)
    meta = tm.fetch(tm.GitHub("feature/issue-"), {3}, {1, 2})
    assert meta.get(1).source == 40, "a PR source resolves to its issue"
    assert meta.get(3).source == 51, "a source that is no golem PR is kept"
    assert meta.get(2).closed
    assert meta.get(1).created == tm.parse_time("2026-12-01T10:00:00Z")
    assert meta.get(1).closed_at is None
    assert meta.get(2).closed_at == tm.parse_time("2026-12-02T10:00:00Z")
    files = {f"f{n}.sh" for n in range(100)} | {"old.sh", "new.sh"}
    assert meta.prs == {1: files}, "every page is read, and both names of a rename"
    assert not any("issue-2" in q for q in fake.calls), "a closed head has no PR"


@pytest.mark.parametrize(("size", "calls"), [(1, 2), (200, 2), (201, 3)])
def test_github_call_count_does_not_follow_the_queue(monkeypatch, size, calls):
    fake = FakeGh({n: ("OPEN", "Refs #999") for n in range(1, size + 1)})
    monkeypatch.setattr(tm, "run", fake)
    tm.fetch(tm.GitHub("feature/issue-"), set(range(1, size + 1)), set())
    assert len(fake.calls) == calls


def test_a_pr_that_ships_the_citing_issue_is_no_source(monkeypatch):
    fake = FakeGh({1: ("OPEN", "Refs #50")}, branches={50: "feature/issue-1"})
    monkeypatch.setattr(tm, "run", fake)
    assert tm.fetch(tm.GitHub("feature/issue-"), {1}, set()).get(1).source is None


def test_native_blockers_count_as_dependencies(monkeypatch):
    issues = {1: ("OPEN", "Depends on #2")}
    fake = FakeGh(issues, blocked={1: [(3, "o/r"), (4, "other/repo")]})
    monkeypatch.setattr(tm, "run", fake)
    assert tm.fetch(tm.GitHub("p"), {1}, set()).get(1).deps == {2, 3}


def test_a_cut_off_list_is_an_error(monkeypatch):
    monkeypatch.setattr(tm, "run", FakeGh({1: ("OPEN", "")}, more=True))
    with pytest.raises(tm.MetaError, match="blocked by over 50"):
        tm.GitHub("p").issues([1])
    with pytest.raises(tm.MetaError, match="over 100 open PRs"):
        tm.GitHub("feature/issue-").open_pr_files(1)
    row = {"iid": 9, "source_project_id": 2, "target_project_id": 1}
    monkeypatch.setattr(tm, "run", lambda *a: json.dumps([row] * 100))
    with pytest.raises(tm.MetaError, match="100 or more open MRs"):
        tm.GitLab("p").open_pr_files(1)


def test_a_pr_over_the_file_limit_is_an_error(monkeypatch):
    pages = []
    rows = json.dumps([{"filename": "x"}] * 100)
    monkeypatch.setattr(tm, "run", lambda argv, *a: pages.append(argv) or rows)
    with pytest.raises(tm.MetaError, match="3000 or more files"):
        tm.GitHub("p")._pr_files(7)
    assert len(pages) == 30


def test_a_fork_pr_is_never_the_golems(monkeypatch):
    fake = FakeGh({1: ("OPEN", "Refs #50")}, branches={50: "fork:feature/issue-40"})
    monkeypatch.setattr(tm, "run", fake)
    meta = tm.fetch(tm.GitHub("feature/issue-"), set(), {1})
    assert meta.prs == {}, "the only PR on the branch comes from a fork"
    assert meta.get(1).source == 50, "a fork's branch names no issue"

    row = {"iid": 9, "source_project_id": 2, "target_project_id": 1}
    monkeypatch.setattr(tm, "run", lambda *a: json.dumps([row]))
    assert tm.GitLab("p").open_pr_files(1) is None
    monkeypatch.setattr(tm, "run", lambda *a: "[]")
    assert tm.GitLab("p").open_pr_files(1) is None


def test_only_not_found_reads_as_absent(monkeypatch):
    def answer(kind):
        body = {"data": {"repository": {"n5": None, "i5": None}}}
        body["errors"] = [{"type": kind, "message": "m"}]
        monkeypatch.setattr(tm, "run", lambda *a: json.dumps(body))

    forge = tm.GitHub("p")
    answer("NOT_FOUND")
    assert forge.pr_issues([5]) == {}
    assert tm.fetch_source(forge, 5) is None
    with pytest.raises(tm.MetaError, match="NOT_FOUND"):
        forge.issues([5])
    answer("FORBIDDEN")
    with pytest.raises(tm.MetaError, match="FORBIDDEN"):
        forge.pr_issues([5])


def test_fetch_sources_reads_every_number_together(monkeypatch):
    fake = FakeGh(
        {7: ("CLOSED", "Refs #50"), 8: ("OPEN", "Refs #3")},
        branches={50: "feature/issue-2"},
    )
    monkeypatch.setattr(tm, "run", fake)
    found = tm.fetch_sources(tm.GitHub("feature/issue-"), {7, 8, 9})
    assert {n: issue.source for n, issue in found.items()} == {7: 2, 8: 3}
    assert sum("issue(number:" in query for query in fake.calls) == 1


def test_fetch_source_names_the_issue_behind_a_pr(monkeypatch):
    fake = FakeGh({7: ("CLOSED", "Refs #50")}, branches={50: "feature/issue-2"})
    monkeypatch.setattr(tm, "run", fake)
    assert tm.fetch_source(tm.GitHub("feature/issue-"), 7).source == 2


@pytest.mark.parametrize(
    ("forge", "argv"),
    [
        (tm.GitHub, ["gh", "issue", "comment", "2", "--body", "b"]),
        (tm.GitLab, ["glab", "issue", "note", "2", "--message", "b"]),
    ],
)
def test_comment(monkeypatch, forge, argv):
    calls = []
    monkeypatch.setattr(tm, "run", calls.append)
    forge("p").comment(2, "b")
    assert calls == [argv]


class FakeComments:
    """gh answering the comment pages, then each author's permission."""

    def __init__(self, pages, permission=None):
        self.pages = pages  # oldest page first, as the forge numbers them
        self.permission = permission or {}
        self.asked = []

    def __call__(self, argv, partial=False):
        if argv[2] != "graphql":
            login = argv[2].split("/")[-2]
            self.asked.append(login)
            level = self.permission.get(login)
            if level is None:
                raise tm.MetaError(f"gh exited 1: {login} is not a user (HTTP 404)")
            return json.dumps({"permission": level})
        cursor = re.search(r'before:"(\d+)"', argv[-1])
        at = int(cursor[1]) if cursor else len(self.pages) - 1
        nodes = [
            {
                "body": body,
                "viewerDidAuthor": login == "me",
                "author": {"login": login} if login else None,
            }
            for body, login in self.pages[at]
        ]
        info = {"hasPreviousPage": at > 0, "startCursor": str(at - 1)}
        found = {"issue": {"comments": {"pageInfo": info, "nodes": nodes}}}
        return json.dumps({"data": {"repository": found}})


def wanted(body):
    return body.startswith("MARK")


@pytest.mark.parametrize(
    ("login", "permission", "trusted"),
    [
        ("ann", "admin", True),
        ("ann", "write", True),
        # An organization member or a collaborator can be limited to this.
        ("ann", "read", False),
        ("ann", "none", False),
        ("ann", None, False),
        ("me", None, True),
        (None, None, False),
    ],
)
def test_github_scope_needs_push_access(monkeypatch, login, permission, trusted):
    page = [("MARK old", "me"), ("other", "eve"), ("MARK new", login)]
    fake = FakeComments([page], {login: permission})
    monkeypatch.setattr(tm, "run", fake)
    found = tm.GitHub("p").trusted_comment(2, wanted)
    assert found == ("MARK new" if trusted else "MARK old")
    assert "eve" not in fake.asked, "only the author of a wanted comment"


def test_each_author_is_looked_up_once():
    asked = []

    def trusted(who):
        asked.append(who)
        return who == "ann"

    comments = [(f"MARK {n}", "eve") for n in range(50)] + [("MARK", "ann")]
    assert tm._newest(comments, wanted, trusted) == "MARK"
    assert asked == ["eve", "ann"]


def test_github_an_unknown_permission_is_loud(monkeypatch):
    fake = FakeComments([[("MARK", "ann")]])

    def forbidden(argv, partial=False):
        if argv[2] == "graphql":
            return fake(argv)
        raise tm.MetaError("gh exited 1: Must have push access (HTTP 403)")

    monkeypatch.setattr(tm, "run", forbidden)
    with pytest.raises(tm.MetaError, match="HTTP 403"):
        tm.GitHub("p").trusted_comment(2, wanted)


def test_github_reads_back_to_the_first_comment(monkeypatch):
    pages = [[("MARK", "me")], [("x", "me")], [("y MARK", "me")]]
    monkeypatch.setattr(tm, "run", FakeComments(pages))
    assert tm.GitHub("p").trusted_comment(2, wanted) == "MARK"
    assert tm.GitHub("p").trusted_comment(2, lambda body: False) is None
    monkeypatch.setattr(tm, "COMMENT_PAGES", 2)
    with pytest.raises(tm.MetaError, match="over 200 comments"):
        tm.GitHub("p").trusted_comment(2, wanted)


def fake_notes(monkeypatch, pages, levels, error="404 Not found (HTTP 404)"):
    """glab answering the note pages, newest first, then each author's level."""

    def fake(argv, partial=False):
        if "/notes?" in argv[-1]:
            page = int(argv[-1].rsplit("page=", 1)[1])
            rows = pages[page - 1]
            return json.dumps([{"body": b, "author": {"id": n}} for b, n in rows])
        user = int(argv[-1].rsplit("/", 1)[1])
        if user not in levels:
            raise tm.MetaError(f"glab exited 1: {error}")
        return json.dumps({"access_level": levels[user]})

    monkeypatch.setattr(tm, "run", fake)


def test_gitlab_scope_notes_need_a_developer(monkeypatch):
    page = [(f"MARK {n}", n) for n in (3, 2, 1)]
    fake_notes(monkeypatch, [page], {1: 30, 2: 20})
    assert tm.GitLab("p").trusted_comment(2, wanted) == "MARK 1"
    fake_notes(monkeypatch, [page], {}, "HTTP 502 for user 4041")
    with pytest.raises(tm.MetaError, match="HTTP 502 for user 4041"):
        tm.GitLab("p").trusted_comment(2, wanted)


def test_gitlab_reads_back_to_the_first_note(monkeypatch):
    full = [("x", 1)] * 100
    fake_notes(monkeypatch, [full, [("MARK", 1)]], {1: 40})
    assert tm.GitLab("p").trusted_comment(2, wanted) == "MARK"
    fake_notes(monkeypatch, [full, []], {1: 40})
    assert tm.GitLab("p").trusted_comment(2, wanted) is None
    monkeypatch.setattr(tm, "COMMENT_PAGES", 1)
    with pytest.raises(tm.MetaError, match="100 or more notes"):
        tm.GitLab("p").trusted_comment(2, wanted)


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
            row |= {"created_at": "2026-12-01T10:00:00.123+01:00", "closed_at": None}
            row["description"] = None
            shut = row | {"iid": 3, "state": "closed"}
            shut["closed_at"] = "2026-12-02T10:00:00.000Z"
            return json.dumps([row, shut])
        if "source_branch=feature%2Fissue-1" in argv[-1]:
            row = {"iid": 9, "source_project_id": 1, "target_project_id": 1}
            fork = {"iid": 8, "source_project_id": 2, "target_project_id": 1}
            return json.dumps([fork, row])
        assert "/merge_requests/9/" in argv[-1]
        page = 100 if argv[-1].endswith("page=1") else 1
        names = [f"f{page}-{i}.py" for i in range(page)]
        rows = [{"old_path": n, "new_path": n} for n in names]
        rows[0]["old_path"] = f"old{page}.py"
        return json.dumps(rows)

    monkeypatch.setattr(tm, "run", fake)
    meta = tm.fetch(tm.GitLab("feature/issue-"), {3}, {1})
    assert meta.get(1).weight == 8 and not meta.get(1).closed
    assert meta.get(1).created == tm.parse_time("2026-12-01T09:00:00.123Z")
    assert meta.get(1).closed_at is None
    assert meta.get(3).closed_at == tm.parse_time("2026-12-02T10:00:00Z")
    assert len(meta.prs[1]) == 103
    assert {"old1.py", "f1-0.py"} <= meta.prs[1], "both names of a renamed file"
    with pytest.raises(tm.MetaError, match="no issue #2"):
        tm.fetch(tm.GitLab("p"), {2}, set())


def test_unexpected_shape_is_a_meta_error(monkeypatch):
    monkeypatch.setattr(tm, "run", lambda *a: '[{"iid": 1}]')
    with pytest.raises(tm.MetaError, match="unexpected answer"):
        tm.fetch(tm.GitLab("p"), {1}, set())
