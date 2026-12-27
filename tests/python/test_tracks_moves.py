"""Unit tests for plugins/workflow/scripts/tracks_moves.py (#1646)."""

from __future__ import annotations

import pytest
from tracks_helpers import Plan, tracks

mv = tracks.mv
tm = tracks.tm
tp = tracks.tp


def make(**lane):
    track = {"lane": 0, "issues": [1, 2, 3], "head": 1, "dispatched": True}
    return {"tracks": [track | lane], "batches": {"2": [2, 7]}}


def test_a_proposal_id_names_one_exact_set_of_moves():
    steps = [(0, 1, [2, 3])]
    shown = mv.proposal_id(steps)
    mv.check_expected(shown, [(0, 1, [2, 3])])
    for other in ([], [(0, 1, [3, 2])], [(1, 1, [2, 3])]):
        with pytest.raises(tp.PlanError, match="the proposal changed"):
            mv.check_expected(shown, other)


def test_unqueue_takes_a_waiting_issue_out():
    doc = make()
    assert mv.unqueue(doc, 3) is True
    assert doc["tracks"][0]["issues"] == [1, 2]
    assert mv.unqueue(doc, 9) is False, "in no lane, so there is nothing to do"


def test_unqueue_moves_a_pending_lanes_head_on():
    doc = make(dispatched=False)
    mv.unqueue(doc, 1)
    assert doc["tracks"][0]["head"] == 2


@pytest.mark.parametrize(
    ("lane", "issue", "message"),
    [
        ({}, 7, "#7 is batched under #2"),
        ({}, 1, "#1 was already dispatched in lane 0"),
        ({"issues": [3], "head": 3, "dispatched": False}, 3, "lane 0's only issue"),
    ],
)
def test_unqueue_refusals(lane, issue, message):
    with pytest.raises(tp.PlanError, match=message):
        mv.unqueue(make(**lane), issue)


def test_a_broken_build_order_is_refused_or_reported():
    issues = {n: tm.make_issue(n, "open", [], "") for n in (1, 2, 3, 7)}
    issues[2] = tm.make_issue(2, "open", [], "Depends on #3")
    meta = tm.Meta(issues=issues)
    with pytest.raises(tp.PlanError, match=r"#2 depends on #3.*--force"):
        mv.check_order(make(), meta, 2, force=False)
    assert len(mv.check_order(make(), meta, 2, force=True)) == 1
    assert mv.check_order(make(), meta, 1, force=False) == []


@pytest.mark.parametrize("force", [False, True])
@pytest.mark.parametrize(
    ("doubt", "loose", "said"),
    [
        (None, None, []),
        ("eve cannot push", None, ["eve cannot push"]),
        (None, "lane 1 looser", ["lane 1 looser"]),
        ("eve cannot push", "lane 1 looser", ["eve cannot push", "lane 1 looser"]),
    ],
)
def test_only_a_doubted_author_in_a_looser_lane_is_refused(doubt, loose, said, force):
    if doubt and loose and not force:
        with pytest.raises(tp.PlanError, match=r"eve cannot push; lane 1.*--force"):
            mv.check_author(doubt, loose, force)
    else:
        assert mv.check_author(doubt, loose, force) == said


# Through the real writer, so its wording and the reader's cannot drift apart.
@pytest.mark.parametrize("answer", [("mallory", False), tm.MetaError("a; b"), None])
def test_doubted_reads_what_place_writes(tmp_path, run_main, monkeypatch, answer):
    plan = Plan(tmp_path, run_main)

    def author(_forge, _issue):
        if isinstance(answer, Exception):
            raise answer
        return answer

    if answer is None:
        plan.issues(i9={"author_can_push": False})
    else:
        monkeypatch.setattr(tm, "issue_author", author)
        real = tracks.Tool.distrust

        def ask_the_forge(tool, meta, issue):
            monkeypatch.setattr(tool.args, "meta", None)
            return real(tool, meta, issue)

        monkeypatch.setattr(tracks.Tool, "distrust", ask_the_forge)
    code, out, err = plan.run("place", 9, "--after-source")
    assert code == 0, out + err
    assert mv.doubted(plan.doc, {2, 9}) == [9]
    assert mv.doubted(plan.doc, {2, 3}) == []


def test_a_trusted_author_or_a_note_is_no_doubt(tmp_path, run_main):
    plan = Plan(tmp_path, run_main)
    plan.run("place", 9, "--after-source")
    plan.run("note", "#9's author, x, cannot push here")
    assert mv.doubted(plan.doc, {9}) == []
