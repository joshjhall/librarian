"""Unit tests for the tracks.py commands that propose moves (#1647).

`rebalance`, `policy` and `suggest-split`, run through the CLI. The rules they
apply are tested in test_tracks_rebalance.py.
"""

from __future__ import annotations

import json
import re

import pytest
from tracks_helpers import Plan, drain_lane_1


@pytest.fixture
def plan(tmp_path, run_main):
    return Plan(tmp_path, run_main)


@pytest.fixture
def unchanged(plan):
    """Fail the test if it changed a byte of the plan."""
    before = plan.path.read_bytes()
    yield plan
    assert plan.path.read_bytes() == before


# --- rebalance and policies ----------------------------------------------------


def test_rebalance_proposes_without_writing_then_applies(plan):
    drain_lane_1(plan)
    before = plan.path.read_bytes()
    rc, proposal, _ = plan.run("rebalance")
    assert rc == 0
    assert "move=#5, #6 lane 0 -> lane 1" in proposal
    assert proposal.endswith("result=proposed\n")
    assert plan.path.read_bytes() == before
    assert not (plan.dir / ".tracks.lock").exists()

    applied = plan.apply("rebalance")[1]
    assert applied == proposal.replace("result=proposed", "result=applied")
    assert plan.lane(0)["issues"] == [1, 2, 3, 4]
    assert plan.lane(1)["issues"] == [10, 5, 6]
    assert "rebalance: #5, #6 lane 0 -> 1" in plan.doc["rationale"][-1]


@pytest.mark.parametrize(
    ("queued", "flags", "result"),
    [
        (3, (), "none"),
        (4, (), "proposed"),
        (3, ("--min-items", 2), "proposed"),
        # Small issues weigh 2, so the default tolerance of 4 is two of them.
        (2, ("--min-items", 0), "none"),
        (2, ("--min-items", 0, "--tolerance", 3), "proposed"),
    ],
)
def test_rebalance_thresholds(plan, queued, flags, result):
    drain_lane_1(plan)
    doc = plan.doc
    doc["tracks"][0]["issues"] = list(range(1, queued + 2))
    plan.write(doc)
    assert plan.run("rebalance", *flags)[1].endswith(f"result={result}\n")


def test_rebalance_with_nothing_to_do_does_not_write(unchanged):
    rc, out, _ = unchanged.run("rebalance")
    assert (rc, out) == (0, "note=no lane has drained\nresult=none\n")


def test_policy_is_applied_once(plan):
    add = ("policy", "add", "--on-drain", "1", "--from", 0, "--issues", "6,#3")
    assert plan.run(*add, "--note", "operator")[1] == "result=added\npolicy=1\n"
    listing = plan.run("policy", "list")[1]
    assert "when lane 1 drains, move #6, #3 from lane 0 [waiting] - operator" in listing
    assert "policies waiting: 1" in plan.run("status")[1]
    drain_lane_1(plan)
    out = plan.apply("rebalance")[1]
    assert "reason=policy 1" in out
    assert plan.lane(1)["issues"] == [10, 3, 6]
    assert "applied" in json.loads(plan.run("policy", "list", "--json")[1])[0]
    assert json.loads(plan.run("status", "--json")[1])["policies_waiting"] == []


def test_blocked_policy_writes_nothing(plan):
    plan.run("policy", "add", "--on-drain", 1, "--from", 0, "--issues", 6)
    drain_lane_1(plan)
    plan.issues(i6={"body": "Depends on #2"})
    before = plan.path.read_bytes()
    rc, out, _ = plan.run("rebalance")
    assert rc == 0
    assert "note=policy 1 blocked: #6 depends on #2" in out
    assert out.endswith("blocked_lanes=1\nresult=blocked\n")
    assert plan.path.read_bytes() == before


@pytest.mark.parametrize(
    ("argv", "message"),
    [
        (("add", "--on-drain", 0, "--from", 0, "--issues", 6), "from itself"),
        (("add", "--on-drain", 1, "--from", 0, "--issues", 1), "#1 is not queued"),
        (("add", "--on-drain", 1, "--from", 4, "--issues", 6), "no lane 4"),
        (("rm", 3), "no policy 3"),
    ],
)
def test_policy_refusals(unchanged, argv, message):
    rc, _, err = unchanged.run("policy", *argv)
    assert rc == 1
    assert message in err


def test_policy_rm(plan):
    for issue in (5, 6):
        plan.run("policy", "add", "--on-drain", 1, "--from", 0, "--issues", issue)
    assert plan.run("policy", "rm", 1)[0] == 0
    assert [p["id"] for p in plan.doc["policies"]] == [2]


# --- suggest-split -------------------------------------------------------------


def test_a_blocked_lane_is_named_beside_another_lanes_move(plan):
    drain_lane_1(plan)
    doc = plan.doc
    doc["tracks"].append({"lane": 2, "issues": [20], "head": 20})
    plan.write(doc)
    plan.run("policy", "add", "--on-drain", 1, "--from", 0, "--issues", 2)
    plan.issues(i3={"body": "Depends on #2"})
    out = plan.run("rebalance", "--tolerance", 0)[1]
    assert "-> lane 2\n" in out
    assert "blocked_lanes=1\n" in out
    assert out.endswith("result=proposed\n")


def test_suggest_split_only_writes_with_apply(plan):
    alike = {"labels": ["effort/large", "component/x"], "body": "plugins/a/x.sh"}
    plan.issues(i4=alike, i5=alike)
    before = plan.path.read_bytes()
    rc, out, _ = plan.run("suggest-split")
    assert rc == 0
    assert out.startswith("split=#4, #5\nweight=16\ncomponents=component/x\n")
    assert out.endswith("result=proposed\n")
    assert plan.path.read_bytes() == before

    assert "lane=2\nresult=applied" in plan.apply("suggest-split")[1]
    assert plan.lane(2) == {"lane": 2, "dispatched": False, "issues": [4, 5]}
    assert plan.lane(0)["issues"] == [1, 2, 3, 6]


@pytest.mark.parametrize(
    ("efforts", "flags", "result"),
    [
        (["small"] * 4, (), "none"),
        (["small"] * 5, (), "proposed"),
        (["large", "small", "trivial"], (), "none"),
        (["large", "medium"], (), "proposed"),
        (["small"] * 4, ("--min-items", 4), "proposed"),
        (["small"] * 4, ("--min-weight", 8), "proposed"),
    ],
)
def test_suggest_split_thresholds(plan, efforts, flags, result):
    alike = {
        f"i{n}": {"labels": [f"effort/{e}", "component/x"], "body": "plugins/a/x.sh"}
        for n, e in enumerate(efforts, start=2)
    }
    plan.issues(**alike)
    assert plan.run("suggest-split", *flags)[1].endswith(f"result={result}\n")


@pytest.mark.parametrize(
    ("command", "change"),
    [
        ("rebalance", {"state": "closed"}),
        ("suggest-split", {"labels": ["component/x"], "body": "plugins/a/x.sh"}),
    ],
)
def test_apply_does_only_what_was_shown(plan, command, change):
    alike = {"labels": ["effort/large", "component/x"], "body": "plugins/a/x.sh"}
    drain_lane_1(plan)
    plan.issues(i4=alike, i5=alike)
    shown = re.search(r"proposal=(\w+)", plan.run(command)[1])[1]
    plan.issues(i4=alike, i5=alike, i6=change)
    before = plan.path.read_bytes()
    rc, _, err = plan.run(command, "--apply", "--expect", shown)
    assert rc == 1
    assert "the proposal changed" in err
    assert plan.run(command, "--apply")[0] == 2, "--apply alone names no proposal"
    assert plan.run(command, "--expect", shown)[0] == 2
    assert plan.path.read_bytes() == before


@pytest.mark.parametrize("command", ["rebalance", "suggest-split"])
def test_apply_refuses_when_the_proposal_is_gone(unchanged, command):
    rc, out, err = unchanged.run(command, "--apply", "--expect", "0123456789ab")
    assert rc == 1
    assert "the proposal changed" in err
    assert "result=" not in out


def test_every_blocked_lane_is_named(plan):
    drain_lane_1(plan)
    doc = plan.doc
    doc["tracks"].append({"lane": 2, "issues": [20], "head": 20})
    plan.write(doc)
    plan.run("policy", "add", "--on-drain", "1,2", "--from", 0, "--issues", 2)
    plan.issues(i3={"body": "Depends on #2"})
    out = plan.run("rebalance")[1]
    assert out.endswith("blocked_lanes=1,2\nresult=blocked\n")


def test_suggest_split_collision_is_explained_and_not_applied(unchanged):
    alike = {"labels": ["effort/large", "component/x"], "body": "plugins/a/x.sh"}
    unchanged.issues(prs={"10": ["plugins/a/x.sh"]}, i4=alike, i5=alike)
    rc, out, _ = unchanged.run("suggest-split")
    assert rc == 0
    assert "overlaps lane 1's in-flight #10" in out
    assert out.endswith("result=none\n")
