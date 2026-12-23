"""Unit tests for plugins/workflow/scripts/tracks_pulls.py (#1645)."""

from __future__ import annotations

import json
import re

import pytest
from conftest import load_tool

tl = load_tool("plugins/workflow/scripts/tracks_pulls.py")
tm = tl.tm

GATE = "Merge gate"
T0 = "2026-12-01T10:00:00Z"
T1 = "2026-12-01T11:00:00Z"


def app_run(slug, conclusion, at):
    """A check from an app that is not GitHub Actions has no workflow run."""
    suite = {"app": {"slug": slug}, "workflowRun": None}
    return run_of("lint", conclusion, at) | {"checkSuite": suite}


def run_of(name, conclusion="SUCCESS", at=T0, workflow="CI", event="pull_request"):
    return {
        "__typename": "CheckRun",
        "name": name,
        "status": "COMPLETED" if conclusion else "IN_PROGRESS",
        "conclusion": conclusion,
        "startedAt": at,
        "checkSuite": {"workflowRun": {"event": event, "workflow": {"name": workflow}}},
    }


def status_of(context, state):
    return {"__typename": "StatusContext", "context": context, "state": state}


OK = run_of("a")
BAD = run_of("b", "FAILURE")
BUSY = run_of("c", None)
RED_GATE = run_of(GATE, "FAILURE")
NO_SUITE = run_of("a", "NEUTRAL") | {"checkSuite": None}


@pytest.mark.parametrize(
    ("nodes", "state"),
    [
        ([], "none"),
        ([OK, run_of("s", "SKIPPED")], "passing"),
        ([NO_SUITE], "passing"),
        ([OK, BUSY], "pending"),
        ([OK, BUSY, BAD], "failing"),
        ([run_of("a", "CANCELLED")], "failing"),
        ([OK, RED_GATE], "narrowed"),
        ([BUSY, RED_GATE], "pending"),
        ([BAD, RED_GATE], "failing"),
        ([status_of("ext", "SUCCESS")], "passing"),
        ([status_of("ext", "EXPECTED")], "pending"),
        ([status_of("ext", "ERROR")], "failing"),
        # Only the newest run of one check counts, whatever order they come in.
        ([run_of("a", "FAILURE", T0), run_of("a", "SUCCESS", T1)], "passing"),
        ([run_of("a", "SUCCESS", T1), run_of("a", "FAILURE", T0)], "passing"),
        ([run_of("a", None, None), run_of("a", "FAILURE", T1)], "pending"),
        # The same job name in another workflow, or for another event, is another check.
        ([run_of("a", "FAILURE"), run_of("a", at=T1, workflow="W2")], "failing"),
        ([run_of("a", "FAILURE"), run_of("a", at=T1, event="push")], "failing"),
        # So is one from another app, but not a rerun by the same app.
        ([app_run("x", "FAILURE", T0), app_run("y", "SUCCESS", T1)], "failing"),
        ([app_run("x", "FAILURE", T0), app_run("x", "SUCCESS", T1)], "passing"),
    ],
)
def test_ci_state(nodes, state):
    contexts = {"totalCount": len(nodes), "nodes": nodes}
    assert tl.ci_state(contexts, "MERGEABLE", GATE) == state


def test_ci_state_beyond_the_checks():
    good = {"totalCount": 1, "nodes": [OK]}
    assert tl.ci_state(None, "UNKNOWN", GATE) == "none"
    assert tl.ci_state(good, "CONFLICTING", GATE) == "conflict"
    assert tl.ci_state(good | {"totalCount": 101}, "MERGEABLE", GATE) == "unknown"
    cut = {"totalCount": 101, "nodes": [BAD]}
    assert tl.ci_state(cut, "MERGEABLE", GATE) == "failing", "a seen failure is certain"
    gate = {"totalCount": 1, "nodes": [RED_GATE]}
    assert tl.ci_state(gate, "MERGEABLE", "") == "failing", "no tiered CI here"


@pytest.mark.parametrize(
    ("headlines", "cycle"),
    [
        (["fix(x): address review cycle 2 findings", "Review cycle 10", "x"], 10),
        (["fix: review cycles", "fix: preview cycle 3", "review cycle"], None),
        ([], None),
    ],
)
def test_review_cycle(headlines, cycle):
    assert tl.review_cycle(headlines) == cycle


class FakeGh:
    """Answers the aliased pullRequests query from tables, recording each call."""

    def __init__(self, merged=None, live=None, total=0):
        self.merged, self.live, self.total = merged or {}, live or {}, total
        self.calls = []

    def __call__(self, argv, partial=False):
        self.calls.append(argv[-1])
        repo = {}
        aliases = re.findall(r'(([mo])(\d+)):pullRequests\(headRefName:"p\3"', argv[-1])
        for alias, kind, n in aliases:
            nodes = (self.merged if kind == "m" else self.live).get(int(n), [])
            total = max(len(nodes), self.total if nodes else 0)
            repo[alias] = {"nodes": nodes, "totalCount": total}
        return json.dumps({"data": {"repository": repo}})


def merged_pr(number, at=T0, fork=False):
    return {"number": number, "mergedAt": at, "isCrossRepository": fork}


def open_pr(number, checks=(OK,), headlines=("feat: x",), **fields):
    rollup = {"contexts": {"totalCount": len(checks), "nodes": list(checks)}}
    return {
        "number": number,
        "isDraft": False,
        "mergeable": "MERGEABLE",
        "isCrossRepository": False,
        "commits": {"nodes": [{"commit": {"messageHeadline": h}} for h in headlines]},
        "head": {
            "nodes": [{"commit": {"statusCheckRollup": rollup if checks else None}}]
        },
    } | fields


def test_github(monkeypatch):
    fake = FakeGh(
        merged={1: [merged_pr(10), merged_pr(11, fork=True)], 2: [merged_pr(20)]},
        live={
            1: [
                open_pr(12, [RED_GATE], ["fix: review cycle 3"], isDraft=True),
                open_pr(13, isCrossRepository=True),
            ],
            3: [open_pr(30, checks=())],
        },
    )
    monkeypatch.setattr(tm, "run", fake)
    pulls = tl.fetch(tm.GitHub("p"), {1, 3}, {2, 3}, GATE)
    when = tm.parse_time(T0)
    assert pulls == {
        1: [
            tl.Pull(10, "merged", when),
            tl.Pull(12, "open", None, True, "narrowed", 3),
        ],
        2: [tl.Pull(20, "merged", when)],
        3: [tl.Pull(30, ci="none")],
    }
    assert len(fake.calls) == 1
    assert "o2:" not in fake.calls[0], "only a head is asked for open PRs"


@pytest.mark.parametrize(("size", "calls"), [(0, 0), (1, 1), (200, 1), (201, 2)])
def test_github_call_count(monkeypatch, size, calls):
    fake = FakeGh()
    monkeypatch.setattr(tm, "run", fake)
    assert len(tl.fetch(tm.GitHub("p"), set(), set(range(1, size + 1)))) == size
    assert len(fake.calls) == calls


def test_forks_cannot_hide_or_block_our_pr(monkeypatch):
    forks = [open_pr(n, isCrossRepository=True) for n in range(50, 69)]
    fake = FakeGh(live={1: [*forks, open_pr(70)]}, total=40)
    monkeypatch.setattr(tm, "run", fake)
    assert [p.number for p in tl.fetch(tm.GitHub("p"), {1}, set())[1]] == [70]

    def rows(argv, partial=False):
        row = {"state": "merged", "merged_at": T0, "target_project_id": 1}
        mine = row | {"iid": 1, "source_project_id": 1}
        # GitLab has merged MRs without a merge time.
        undated = mine | {"iid": 2, "merged_at": None}
        theirs = [row | {"iid": n, "source_project_id": 2} for n in range(3, 101)]
        return json.dumps([*theirs, mine, undated])

    monkeypatch.setattr(tm, "run", rows)
    assert [p.number for p in tl.fetch(tm.GitLab("p"), set(), {1})[1]] == [1]


def test_bad_forge_answers_are_loud(monkeypatch):
    fork_only = FakeGh(live={1: [open_pr(9, isCrossRepository=True)]}, total=21)
    monkeypatch.setattr(tm, "run", fork_only)
    with pytest.raises(tm.MetaError, match="over 20 open PRs"):
        tl.fetch(tm.GitHub("p"), {1}, set())
    monkeypatch.setattr(tm, "run", FakeGh({1: [merged_pr(9, fork=True)]}, total=11))
    with pytest.raises(tm.MetaError, match="over 10 merged PRs"):
        tl.fetch(tm.GitHub("p"), set(), {1})
    monkeypatch.setattr(tm, "run", lambda *a: '{"data": {"repository": {}}}')
    with pytest.raises(tm.MetaError, match="unexpected answer"):
        tl.fetch(tm.GitHub("p"), {1}, set())
    fork = {"source_project_id": 2, "target_project_id": 1}
    monkeypatch.setattr(tm, "run", lambda *a: json.dumps([fork] * 100))
    with pytest.raises(tm.MetaError, match="100 or more MRs"):
        tl.fetch(tm.GitLab("p"), {1}, set())


@pytest.mark.parametrize(
    ("pipeline", "conflicts", "ci"),
    [
        ({"status": "success"}, False, "passing"),
        ({"status": "failed"}, False, "failing"),
        ({"status": "canceled"}, False, "failing"),
        ({"status": "canceling"}, False, "failing"),
        ({"status": "running"}, False, "pending"),
        ({"status": "manual"}, False, "pending"),
        ({"status": "skipped"}, False, "none"),
        (None, False, "none"),
        ({"status": "success"}, True, "conflict"),
    ],
)
@pytest.mark.parametrize("live", ["opened", "locked"])
def test_gitlab(monkeypatch, pipeline, conflicts, ci, live):
    calls = []

    def fake(argv, partial=False):
        path = argv[-1]
        calls.append(path)
        if path.endswith("/commits?per_page=100"):
            return json.dumps([{"title": "fix: review cycle 4"}])
        if path.endswith("/merge_requests/7"):
            row = {"head_pipeline": pipeline, "has_conflicts": conflicts}
            return json.dumps(row | {"draft": True})
        ours = {"source_project_id": 1, "target_project_id": 1, "merged_at": None}
        return json.dumps(
            [
                ours | {"iid": 5, "state": "merged", "merged_at": T0},
                ours | {"iid": 6, "state": "closed"},
                ours | {"iid": 7, "state": live},
                ours | {"iid": 8, "state": "opened", "source_project_id": 2},
            ]
        )

    monkeypatch.setattr(tm, "run", fake)
    pulls = tl.fetch(tm.GitLab("work/"), {1}, {2})
    done = tl.Pull(5, "merged", tm.parse_time(T0))
    assert pulls == {1: [done, tl.Pull(7, "open", None, True, ci, 4)], 2: [done]}
    assert calls[0].endswith("source_branch=work%2F1")
    assert len(calls) == 4, "a passed item's open MR is not opened"


def test_from_file(tmp_path):
    path = tmp_path / "meta.json"
    rows = [
        {"number": 4, "state": "merged", "merged_at": T0},
        {"number": 5, "cycle": 2},
    ]
    path.write_text(json.dumps({"pulls": {"1": rows}}))
    merged = tl.Pull(4, "merged", tm.parse_time(T0))
    assert tl.from_file(path) == {1: [merged, tl.Pull(5, cycle=2)]}
    path.write_text("{}")
    assert tl.from_file(path) == {}


@pytest.mark.parametrize(
    "row",
    [
        {"number": 4, "state": "merged"},
        {"number": 4, "merged_at": T0},
        {"number": 4, "state": "closed"},
        {"number": 4, "colour": "red"},
        {"state": "open"},
    ],
)
def test_from_file_refuses_a_bad_row(tmp_path, row):
    path = tmp_path / "meta.json"
    path.write_text(json.dumps({"pulls": {"1": [row]}}))
    with pytest.raises(tm.MetaError, match="cannot read --meta"):
        tl.from_file(path)
