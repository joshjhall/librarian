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
