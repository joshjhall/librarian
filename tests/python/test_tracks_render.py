"""Unit tests for plugins/workflow/scripts/tracks_render.py (#1645).

The whole text is tested on built reports in test_tracks_report.py.
"""

from __future__ import annotations

import pytest
from conftest import load_tool

tx = load_tool("plugins/workflow/scripts/tracks_render.py")


@pytest.mark.parametrize(
    ("issues", "text"), [([], "none"), ([3], "#3"), (iter([3, 1]), "#3, #1")]
)
def test_refs(issues, text):
    assert tx.refs(issues) == text


@pytest.mark.parametrize(
    ("fields", "text"),
    [
        ({"stage": "pending"}, "#1 not dispatched"),
        ({"stage": "no-pr"}, "#1 no PR yet"),
        ({"stage": "closed"}, "#1 closed, waiting for advance"),
        ({"stage": "merged"}, "#1 PR #40 merged, waiting for advance"),
        ({}, "#1 PR #40, CI passing, no review-cycle commit"),
        (
            {"draft": True, "ci": "failing", "review_cycle": 0},
            "#1 draft PR #40, CI failing, review cycle 0",
        ),
    ],
)
def test_head_text(fields, text):
    row = {"head": 1, "stage": "open", "pr": 40, "draft": False, "ci": "passing"}
    assert tx._head_text(row | {"review_cycle": None} | fields) == text


@pytest.mark.parametrize(("rate", "text"), [(0.5, "+0.5"), (-0.5, "-0.5"), (0, "+0")])
def test_flow_text_signs_the_rate(rate, text):
    trend = {"verdict": "flat", "finished": 2, "added": 1, "per_hour": rate}
    want = f"  by count: flat (2 finished, 1 added, net {text} per hour)"
    assert tx._flow_text("count", trend) == want


@pytest.mark.parametrize(
    ("hours", "at", "reason", "text"),
    [
        (None, None, "growing", "none (growing)"),
        (
            4.5,
            "2026-12-23T12:00:00Z",
            None,
            "about 4.5 h, 2026-12-23T12:00:00Z (rough)",
        ),
        (9e9, None, None, "about 9e+09 h (rough)"),
    ],
)
def test_eta_text(hours, at, reason, text):
    line = tx._eta_text({"hours": hours, "at": at, "reason": reason})
    assert line == f"ETA: {text}"


def family(root, verdict, *depths):
    row = {"count": 1, "weight": 2, "open": [root], "open_weight": 2}
    row["open_severities"] = ["low"]
    generations = [row | {"generation": depth} for depth in depths]
    return {
        "root": root,
        "verdict": verdict,
        "in_plan": True,
        "generations": generations,
    }


def test_lineage_lines_collapse_the_ones_without_follow_ups():
    families = [
        family(1, "flat", 0, 1),
        family(2, "converging", 0),
        family(3, "converging", 0),
        family(4, "done", 0),
    ]
    assert tx._lineage_lines(families) == [
        "lineages: 3 open, 1 done",
        "  #1 flat: gen 0: 1 of 1 open, weight 2, severity low;"
        " gen 1: 1 of 1 open, weight 2, severity low;"
        " gen 0 -> 1: 1 -> 1 filed, weight 2 -> 2",
        "  no follow-ups: #2, #3",
    ]
    assert tx._lineage_lines([]) == ["lineages: 0 open, 0 done"]


def generation(number, count, weight, still_open, open_weight, *severities):
    return {
        "generation": number,
        "count": count,
        "weight": weight,
        "open": still_open,
        "open_weight": open_weight,
        "open_severities": list(severities),
    }


def test_render_puts_every_value_in_its_place():
    """No two values in a line are equal, so a swapped or dropped field shows."""
    lane = {"draft": False, "review_cycle": None, "unlabelled": []}
    report = {
        "generated_at": "2026-12-23T12:00:00Z",
        "window_hours": 6,
        "headline": {
            "verdict": "growing",
            "open_weight": 30,
            "by_verdict": {"growing": 21, "converging": 9},
        },
        "lanes": [
            lane
            | {"lane": 0, "head": 11, "stage": "open", "pr": 40, "ci": "pending"}
            | {"remaining_count": 5, "open_issues": 7, "open_weight": 19}
            | {"review_cycle": 3, "unlabelled": [12, 13]},
            lane
            | {"lane": 1, "head": 14, "stage": "pending", "pr": None, "ci": None}
            | {"remaining_count": 2, "open_issues": 4, "open_weight": 8},
        ],
        "throughput": {"merged": [31, 32, 33], "per_hour": 0.5},
        "inflow": {"issues": [15, 16], "weight": 6, "total": 9},
        "flow": {
            "count": {"verdict": "flat", "finished": 4, "added": 3, "per_hour": 0.17},
            "weight": {"verdict": "growing", "finished": 5, "added": 8, "per_hour": -2},
        },
        "eta": {"hours": None, "at": None, "reason": "growing"},
        "imbalance": {
            "last_lane": 0,
            "last_weight": 19,
            "lightest_lane": 1,
            "lightest_weight": 8,
            "spread": 11,
        },
        "rebalance": {
            "moves": [{"issues": [17, 18], "from": 0, "to": 1, "reason": "evens out"}],
            "blocked_lanes": [2, 3],
            "notes": ["#19 stays with its dependency"],
        },
        "lineages": [
            {
                "root": 20,
                "in_plan": False,
                "verdict": "growing",
                "generations": [
                    generation(0, 1, 2, [], 0),
                    generation(1, 6, 10, [21, 22], 5, "high", "low"),
                    generation(2, 4, 12, [23], 3, "medium"),
                ],
            }
        ],
        "notes": ["the run start is unknown"],
    }
    assert tx.render(report).splitlines() == [
        "queue report 2026-12-23T12:00:00Z, window 6 h",
        "headline: growing (open weight 30: growing 21, converging 9)",
        "lane 0: #11 PR #40, CI pending, review cycle 3; 5 queued, 7 issue(s) open,"
        " weight 19",
        "  no effort label, counted as medium: #12, #13",
        "lane 1: #14 not dispatched; 2 queued, 4 issue(s) open, weight 8",
        "merged: 3 PR(s), 0.5 per hour",
        "added: 2 issue(s), weight 6; 9 since the run began",
        "net flow:",
        "  by count: flat (4 finished, 3 added, net +0.17 per hour)",
        "  by weight: growing (5 finished, 8 added, net -2 per hour)",
        "ETA: none (growing)",
        "finishes last: lane 0 (weight 19); lightest: lane 1 (8); spread 11",
        "rebalance would move #17, #18 from lane 0 to lane 1: evens out",
        "rebalance: #19 stays with its dependency",
        "rebalance: a stored policy is blocked for lane 2, 3",
        "lineages: 1 open, 0 done",
        "  #20 (not in the plan) growing: gen 1: 2 of 6 open, weight 5, severity"
        " high/low; gen 2: 1 of 4 open, weight 3, severity medium;"
        " gen 1 -> 2: 6 -> 4 filed, weight 10 -> 12",
        "note: the run start is unknown",
    ]


def test_render_skips_the_last_lane_when_there_is_none():
    report = {
        "generated_at": "t",
        "window_hours": 1.5,
        "headline": {"verdict": "done", "open_weight": 0, "by_verdict": {"done": 0}},
        "lanes": [],
        "throughput": {"merged": [], "per_hour": 0},
        "inflow": {"issues": [], "weight": 0, "total": 0},
        "flow": dict.fromkeys(
            ("count", "weight"),
            {"verdict": "flat", "finished": 0, "added": 0, "per_hour": 0},
        ),
        "eta": {"hours": None, "at": None, "reason": "nothing left"},
        "imbalance": {"last_lane": None},
        "rebalance": {"moves": [], "blocked_lanes": [], "notes": []},
        "lineages": [],
        "notes": [],
    }
    lines = tx.render(report).splitlines()
    assert lines[0] == "queue report t, window 1.5 h"
    assert lines[-2:] == ["ETA: none (nothing left)", "lineages: 0 open, 0 done"]
