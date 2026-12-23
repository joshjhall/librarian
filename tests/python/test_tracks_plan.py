"""Unit tests for plugins/workflow/scripts/tracks_plan.py (#1647)."""

from __future__ import annotations

import pytest
from conftest import load_tool
from tracks_helpers import lanes, meta, plan

tp = load_tool("plugins/workflow/scripts/tracks_plan.py")


# --- place -------------------------------------------------------------------

PLACE = [
    # name, lanes, extra plan fields, bodies, source argument, lane, index
    ("source in a lane", ([1, 2, 3], [4, 5]), {}, {9: "Refs #2"}, None, 0, 2),
    ("--source beats the body", ([1, 2, 3], [4, 5]), {}, {9: "Refs #2"}, 5, 1, 2),
    (
        "after the source's earlier follow-ups",
        ([1, 2, 6, 7, 3], [4]),
        {"lineage": {"6": 2, "7": 6}},
        {9: "Refs #2"},
        None,
        0,
        4,
    ),
    (
        "earlier follow-ups known from their bodies",
        ([1, 2, 6, 3], [4]),
        {},
        {9: "Refs #2", 6: "Refs #2"},
        None,
        0,
        3,
    ),
    ("in-flight source", ([1, 2], [4]), {}, {9: "Refs #1"}, None, 0, 1),
    (
        "source resolved by a batch",
        ([1, 2, 3], [4]),
        {"batches": {"2": [2, 8]}},
        {9: "Refs #8"},
        None,
        0,
        2,
    ),
    (
        "source gone, its own source is queued",
        ([1, 2], [4, 5, 3]),
        {"lineage": {"20": 5}},
        {9: "Refs #20"},
        None,
        1,
        2,
    ),
    (
        "source gone, a sibling is queued",
        ([1, 2], [4, 5, 3]),
        {},
        {9: "Refs #20", 5: "Refs #20"},
        None,
        1,
        2,
    ),
    (
        "never ahead of its own dependency",
        ([1, 2, 3, 6], [4]),
        {},
        {9: "Refs #2\nDepends on #3"},
        None,
        0,
        3,
    ),
    (
        "no source: joins the lane it overlaps",
        ([1, 2, 3], [4]),
        {},
        {9: "x.sh", 2: "`a/x.sh`"},
        None,
        0,
        3,
    ),
    ("no source, no overlap: lightest lane", ([1, 2, 3], [4]), {}, {}, None, 1, 1),
]


@pytest.mark.parametrize("case", PLACE, ids=[c[0] for c in PLACE])
def test_place_after_source(case):
    _, issues, extra, bodies, source, lane, index = case
    doc = plan(*issues, **extra)
    spot = tp.place_after_source(doc, meta(bodies), 9, source)
    assert (spot.lane, spot.index) == (lane, index)


def test_place_without_source_joins_the_lane_whose_open_pr_overlaps():
    doc = plan([1, 2, 3], [4])
    # Lane 1 is lighter, so only the in-flight PR's files can pick lane 0.
    spot = tp.place_after_source(doc, meta({9: "x.sh"}, prs={1: ["a/x.sh"]}), 9, None)
    assert (spot.lane, spot.index) == (0, 3)


def test_place_merged_source_uses_its_lane_past_the_head():
    doc = plan([1, 2, 3, 6], [4])
    doc["tracks"][0]["head"] = 3
    spot = tp.place_after_source(doc, meta({9: "Refs #1"}, closed={1, 2}), 9, None)
    assert (spot.lane, spot.index) == (0, 3)
    tp.insert(doc, 9, spot)
    assert lanes(doc)[0] == [1, 2, 3, 9, 6]
    assert doc["lineage"] == {"9": 1}


def test_lightest_lane_is_by_effort_not_count():
    doc = plan([1, 2], [4, 5, 6, 7])
    facts = meta(efforts={2: "large", 5: "trivial", 6: "trivial", 7: "trivial"})
    assert tp.place_after_source(doc, facts, 9, None).lane == 1


def test_place_after_and_in_lane():
    doc = plan([1, 2, 3], [4])
    doc["tracks"][0]["head"] = 2
    assert tp.place_after(doc, meta(), 9, 1).index == 2, "never behind the head"
    assert tp.place_in_lane(doc, 9, 1).index == 1
    with pytest.raises(tp.PlanError, match="#8 is in no lane"):
        tp.place_after(doc, meta(), 9, 8)
    with pytest.raises(tp.PlanError, match="no lane 5"):
        tp.place_in_lane(doc, 9, 5)


def test_a_source_cycle_ends():
    doc = plan([1], lineage={"2": 3, "3": 2})
    assert tp.ancestors(doc, meta(), 2) == [3]


# --- sizes -------------------------------------------------------------------


def test_remaining_and_weight():
    doc = plan([1, 2, 3, 4], batches={"3": [3, 8]})
    track = doc["tracks"][0]
    facts = meta(efforts={8: "large"}, closed={4})
    assert tp.remaining(track) == [2, 3, 4]
    assert tp.lane_weight(doc, facts, track) == 2 + 2 + 8
    track["dispatched"] = False
    assert tp.remaining(track) == [1, 2, 3, 4], "a pending head is still to do"
    assert tp.queue(track) == [2, 3, 4]


# --- order and edges ---------------------------------------------------------


def test_prune_edges():
    track = {"issues": [3, 1, 2], "deps_honored": ["#1->#2", "#1->#3", "#4->#1"]}
    tp.prune_edges(track)
    assert track["deps_honored"] == ["#1->#2"]


@pytest.mark.parametrize(
    ("bodies", "closed", "broken"),
    [
        ({3: "Depends on #4"}, (), ["#3 depends on #4, queued after it"]),
        ({3: "Depends on #6"}, (), ["#3 depends on #6, in lane 1"]),
        ({2: "Depends on #3"}, (), ["#2, queued ahead, depends on #3"]),
        ({7: "Depends on #3"}, (), ["#7, in lane 1, depends on #3"]),
        ({3: "Depends on #1", 4: "Depends on #3"}, (), []),
        ({3: "Depends on #4"}, (4,), []),
    ],
)
def test_broken_order(bodies, closed, broken):
    doc = plan([1, 2, 3, 4], [6, 7])
    assert tp.broken_order(doc, meta(bodies, closed=closed), 3) == broken
