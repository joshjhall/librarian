"""Unit tests for plugins/workflow/scripts/tracks_rebalance.py (#1655)."""

from __future__ import annotations

import copy

import pytest
from conftest import load_tool
from tracks_helpers import lanes, meta, plan

rb = load_tool("plugins/workflow/scripts/tracks_rebalance.py")


# --- rebalance ---------------------------------------------------------------


def balance(doc, facts, min_items=2, tolerance=2):
    return rb.rebalance(doc, facts, min_items, tolerance)


def test_no_drained_lane_is_no_move():
    doc = plan([1, 2, 3, 4, 5], [6, 7])
    assert balance(doc, meta()).moves == []


def test_tail_moves_until_balanced():
    doc = plan([1, 2, 3, 4, 5], [6])
    result = balance(doc, meta(), tolerance=0)
    assert lanes(doc) == [[1, 2, 3], [6, 4, 5]]
    assert result.moves[0].issues == [4, 5]


def test_tolerance_stops_the_move():
    doc = plan([1, 2, 3, 4, 5], [6])
    balance(doc, meta(), tolerance=4)
    assert lanes(doc) == [[1, 2, 3, 4], [6, 5]], "gap 8 - 2*2 = 4 is enough"
    doc = plan([1, 2, 3, 4, 5], [6])
    assert balance(doc, meta(), tolerance=8).moves == []


def test_heaviest_lane_is_by_effort():
    doc = plan([1], [2, 3, 4, 5, 6], [7, 8, 9, 10])
    facts = meta(
        efforts={3: "trivial", 4: "trivial", 5: "trivial", 6: "trivial"}
        | {8: "large", 9: "large", 10: "large"}
    )
    assert balance(doc, facts).moves[0].source == 2


def test_a_closed_queue_counts_as_drained():
    doc = plan([1, 2, 3, 4, 5], [6, 7])
    assert balance(doc, meta(closed={7})).moves


def test_too_few_items_is_no_move():
    doc = plan([1, 2, 3], [6])
    result = balance(doc, meta(), min_items=2)
    assert result.moves == [] and "more than 2 queued" in result.notes[0]


def test_lineage_moves_whole():
    # A cut between 4 and 5 would balance best, but they share a source.
    doc = plan([1, 2, 3, 4, 5], [6], lineage={"4": 3, "5": 3})
    balance(doc, meta(), tolerance=0)
    assert lanes(doc) == [[1, 2], [6, 3, 4, 5]]


def test_lineage_of_the_in_flight_head_stays():
    doc = plan([1, 2, 3, 4], [6], lineage={"4": 1})
    assert balance(doc, meta(), tolerance=0).moves == []


def test_batch_moves_whole_by_its_combined_weight():
    doc = plan([1, 2, 3, 4], [6], batches={"4": [4, 7, 8]})
    balance(doc, meta(), tolerance=2)
    assert lanes(doc) == [[1, 2, 3], [6, 4]]
    assert doc["batches"] == {"4": [4, 7, 8]}


def test_dependency_blocks_the_cut():
    doc = plan([1, 2, 3, 4, 5], [6])
    result = balance(doc, meta({5: "Depends on #1"}), tolerance=0)
    assert result.moves == [], "a tail item waits for the in-flight head"
    doc = plan([1, 2, 3, 4, 5], [6])
    balance(doc, meta({5: "Blocked by #1"}, closed={1}), tolerance=0)
    assert lanes(doc)[1] == [6, 4, 5], "a finished dependency blocks nothing"


def test_dependency_moves_with_its_dependent():
    doc = plan([1, 2, 3, 4, 5], [6])
    doc["tracks"][0]["deps_honored"] = ["#3->#5", "#90->#91"]
    balance(doc, meta({5: "Depends on #3"}), tolerance=0)
    assert lanes(doc) == [[1, 2], [6, 3, 4, 5]]
    assert doc["tracks"][0]["deps_honored"] == ["#90->#91"]
    assert doc["tracks"][1]["deps_honored"] == ["#3->#5"]


def test_an_edge_the_move_cuts_is_dropped():
    doc = plan([1, 2, 3, 4, 5], [6])
    doc["tracks"][0]["deps_honored"] = ["#2->#5", "#4->#5"]
    rb.move(doc, *doc["tracks"], [4, 5])
    assert [t["deps_honored"] for t in doc["tracks"]] == [[], ["#4->#5"]]


def test_in_flight_pr_overlap_blocks():
    doc = plan([1, 2, 3, 4, 5], [6])
    facts = meta({5: "touches x.sh"}, prs={1: ["plugins/x.sh"]})
    assert balance(doc, facts).moves == []


POLICY = {"id": 1, "on_drain": [1], "from": 0, "issues": [5, 3]}


def test_closed_issues_do_not_count_toward_the_donor_minimum():
    doc = plan([1, 2, 3, 4, 5], [6])
    facts = meta(efforts={4: "large", 5: "large"}, closed=(2, 3))
    result = balance(doc, facts)
    assert result.moves == [] and lanes(doc)[0] == [1, 2, 3, 4, 5]
    assert result.notes == ["lane 1 drained; no lane has more than 2 queued"]


def test_policy_wins_and_keeps_lane_order():
    doc = plan([1, 2, 3, 4, 5], [6], policies=[copy.deepcopy(POLICY)])
    result = balance(doc, meta())
    assert lanes(doc) == [[1, 2, 4], [6, 3, 5]]
    assert result.moves[0].policy == 1


@pytest.mark.parametrize(
    ("bodies", "prs", "why"),
    [
        ({3: "Depends on #2"}, {}, "#3 depends on #2"),
        ({4: "Depends on #3"}, {}, "#4 stays but depends on #3"),
        ({3: "x.sh"}, {1: ["d/x.sh"]}, "#3 overlaps in-flight #1"),
    ],
)
def test_unsafe_policy_is_blocked_without_a_fallback(bodies, prs, why):
    doc = plan([1, 2, 3, 4, 5], [6], policies=[copy.deepcopy(POLICY)])
    before = copy.deepcopy(doc)
    result = balance(doc, meta(bodies, prs=prs))
    assert result.blocked == [1] and result.moves == [] and doc == before
    assert any(why in n for n in result.notes)


@pytest.mark.parametrize(
    "change", [{"applied": "2026-12-22T00:00:00Z"}, {"issues": [40]}, {"from": 9}]
)
def test_policy_that_does_not_apply_leaves_the_default_rule(change):
    doc = plan([1, 2, 3, 4, 5], [6], policies=[POLICY | change])
    result = balance(doc, meta(), tolerance=0)
    assert result.moves[0].policy is None and lanes(doc)[1] == [6, 4, 5]


def test_a_policy_with_nothing_left_says_how_to_remove_it():
    doc = plan([1, 2, 3, 4, 5], [6], policies=[POLICY | {"issues": [4, 40]}])
    result = balance(doc, meta(closed=(4,)))
    (note,) = [n for n in result.notes if "nothing left" in n]
    assert note.endswith("tracks.sh policy rm 1")
    assert "applied" not in doc["policies"][0]


def test_a_policy_for_two_drained_lanes_fires_once():
    doc = plan([1, 2, 3, 4, 5], [6], [7], policies=[POLICY | {"on_drain": [1, 2]}])
    result = balance(doc, meta())
    assert [(m.to, m.policy) for m in result.moves] == [(1, 1)]
    assert not any("policy 1" in n for n in result.notes)


def test_policy_with_no_such_donor_is_noted():
    doc = plan([1, 2, 3, 4, 5], [6], policies=[POLICY | {"from": 9}])
    assert "lane 9 cannot supply lane 1" in balance(doc, meta()).notes[0]


def test_default_rule_passes_over_issues_a_waiting_policy_names():
    # The policy waits for lane 1, but lane 2 drains first.
    doc = plan([1, 2, 3, 4, 5], [6, 7], [8], policies=[POLICY | {"issues": [5]}])
    balance(doc, meta(), tolerance=0)
    assert lanes(doc) == [[1, 2, 5], [6, 7], [8, 3, 4]]
    doc["tracks"][1]["issues"] = [6]
    balance(doc, meta())
    assert lanes(doc)[1] == [6, 5], "the policy still has its issue to move"


def test_the_default_block_is_contiguous_around_reserved_issues():
    doc = plan([1, 2, 3, 4, 5, 6], [7], policies=[POLICY | {"issues": [5]}])
    doc["policies"][0]["on_drain"] = [9]
    balance(doc, meta(), tolerance=0)
    assert lanes(doc) == [[1, 2, 3, 4, 5], [7, 6]], "#4 would leave from behind #5"


def test_next_donor_is_tried_when_the_heaviest_cannot_give():
    doc = plan([1, 2, 3, 4, 5, 6], [10, 11, 12, 13], [20])
    result = balance(doc, meta({6: "x.sh"}, prs={1: ["d/x.sh"]}), tolerance=0)
    assert result.moves[0].source == 1
    assert lanes(doc)[2] == [20, 13]
    assert "lane 0 has no tail block" in result.notes[0]


@pytest.mark.parametrize(
    ("donor", "target", "moves"),
    [(2, 4, False), (None, 4, False), (None, 1, True), (3, 3, True), (4, 2, True)],
)
@pytest.mark.parametrize("policies", [[], [POLICY]], ids=["default", "policy"])
def test_work_never_moves_to_a_looser_level(donor, target, moves, policies):
    doc = plan([1, 2, 3, 4, 5], [6], policies=copy.deepcopy(policies))
    for track, level in zip(doc["tracks"], (donor, target), strict=True):
        if level is not None:
            track["autonomy_level"] = level
    result = balance(doc, meta())
    assert bool(result.moves) is moves
    assert result.blocked == ([1] if policies and not moves else [])
    if not moves:
        assert any("looser than lane 0's" in n for n in result.notes)


# --- suggest-split -----------------------------------------------------------

AREA = {n: ["component/ui"] for n in range(2, 7)}
SAME = {n: "edit ui/app.ts" for n in range(2, 7)}


def split(doc, facts, min_items=5, min_weight=12):
    return rb.suggest_split(doc, facts, min_items, min_weight)


def test_split_by_count():
    doc = plan([1, 2, 3, 4, 20], [10, 5, 6])
    found = split(doc, meta(SAME, labels=AREA))
    assert [s.issues for s in found] == [[2, 3, 4, 5, 6]]
    assert found[0].rejected == [] and found[0].weight == 10
    assert found[0].components == ["component/ui"]


def test_split_by_weight():
    doc = plan([1, 2, 3])
    facts = meta(SAME, efforts={2: "large", 3: "medium"}, labels=AREA)
    assert [s.issues for s in split(doc, facts)] == [[2, 3]]


@pytest.mark.parametrize(
    ("bodies", "labels"),
    [(SAME, {}), ({}, AREA), ({2: "ui/app.ts", 3: "ui/app.ts"}, AREA)],
    ids=["no shared component", "no shared path", "below both thresholds"],
)
def test_no_cluster_no_split(bodies, labels):
    assert split(plan([1, 2, 3, 4, 5, 6]), meta(bodies, labels=labels)) == []


def test_split_keeps_a_lineage_together():
    doc = plan([1, 2, 3, 4, 5, 6, 7], lineage={"7": 4})
    assert split(doc, meta(SAME, labels=AREA))[0].issues == [2, 3, 4, 5, 6, 7]


def test_split_survives_a_dependency_cycle():
    loop = {2: "ui/app.ts\nDepends on #3", 3: "ui/app.ts\nDepends on #2"}
    found = split(plan([1, 2, 3, 4, 5, 6]), meta(SAME | loop, labels=AREA))
    assert found[0].issues == [4, 5, 6, 2, 3]


def test_split_collision_is_rejected():
    doc = plan([1, 2, 3, 4], [10, 5, 6])
    found = split(doc, meta(SAME, labels=AREA, prs={10: ["ui/app.ts"]}))
    assert "overlaps lane 1's in-flight #10" in found[0].rejected[0]


def test_split_leaves_a_waiting_policy_its_issues():
    doc = plan([1, 2, 3, 4, 5, 6], [7], policies=[POLICY | {"issues": [5]}])
    found = split(doc, meta(SAME, labels=AREA))
    assert found[0].rejected == ["#5 is reserved by policy 1"]


def test_split_counts_an_unset_level_as_the_strictest():
    doc = plan([1, 2, 3, 4], [10, 5, 6])
    doc["tracks"][0]["autonomy_level"] = 4
    found = split(doc, meta(SAME, labels=AREA))
    rb.open_lane(doc, found[0])
    assert doc["tracks"][2]["autonomy_level"] == 1


def test_split_that_breaks_a_dependency_is_rejected():
    doc = plan([1, 2, 3, 4, 5, 6])
    found = split(doc, meta(SAME | {4: "ui/app.ts\nDepends on #1"}, labels=AREA))
    assert found[0].rejected == ["#4 depends on #1, which stays in the lane"]


def test_split_that_strands_a_dependent_is_rejected():
    doc = plan([1, 2, 3, 4, 5, 6, 7])
    found = split(doc, meta(SAME | {7: "Depends on #4"}, labels=AREA))
    assert found[0].issues == [2, 3, 4, 5, 6]
    assert found[0].rejected == ["#7 stays but depends on #4"]


def test_splits_are_ordered_heaviest_first_with_rejected_ones_last():
    doc = plan([1, 2, 3, 4, 5, 6, 7])
    areas = {2: "a/x.sh", 4: "b/x.sh", 6: "c/x.sh\nDepends on #1"}
    bodies = {n: areas[n - n % 2] for n in range(2, 8)}
    efforts = {2: "medium", 3: "medium", 4: "large", 5: "medium"}
    efforts |= {6: "large", 7: "large"}
    labels = {n: ["component/x"] for n in bodies}
    found = split(doc, meta(bodies, efforts, labels), min_weight=8)
    assert [s.issues for s in found] == [[4, 5], [2, 3], [6, 7]]
    assert [bool(s.rejected) for s in found] == [False, False, True]
    assert found[2].weight > found[0].weight > found[1].weight


def test_split_orders_dependencies_and_opens_a_pending_lane():
    doc = plan([1, 2, 3, 4], [10, 5, 6])
    doc["tracks"][0]["autonomy_level"] = 4
    doc["tracks"][1]["autonomy_level"] = 2
    found = split(doc, meta(SAME | {2: "ui/app.ts\nDepends on #6"}, labels=AREA))
    assert found[0].issues == [3, 4, 5, 6, 2] and not found[0].rejected
    assert rb.open_lane(doc, found[0]) == 2
    assert doc["tracks"][2] == {
        "lane": 2,
        "dispatched": False,
        "issues": [3, 4, 5, 6, 2],
        "autonomy_level": 2,
    }
    assert lanes(doc)[:2] == [[1], [10]]
