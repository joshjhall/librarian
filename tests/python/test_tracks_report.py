"""Unit tests for plugins/workflow/scripts/tracks_report.py (#1645).

`status`, which also lives there, is tested through the CLI in test_tracks.py.
"""

from __future__ import annotations

import datetime
import json
import sys
from types import SimpleNamespace

import pytest
from conftest import load_tool

tracks = load_tool("plugins/workflow/scripts/tracks.py")
# The copy the CLI uses, so that a patched clock reaches it.
tr = sys.modules["tracks_report"]
tl, tm = tr.tl, tr.tm

NOW = datetime.datetime(2026, 12, 10, 12, tzinfo=datetime.UTC)


def ago(hours):
    return NOW - datetime.timedelta(hours=hours)


def text(hours):
    return ago(hours).strftime(tr.STAMP)


class Run:
    """A plan and its forge state, in memory."""

    def __init__(self, *lanes, start=100):
        self.doc = {
            "tracks": [
                {"lane": n, "issues": list(issues), "head": head, "dispatched": True}
                for n, (issues, head) in enumerate(lanes)
            ],
            "rationale": [],
        }
        if start is not None:
            self.log(start, f"init: {len(lanes)} lane(s)")
        self.meta, self.pulls, self.seen = tm.Meta(), {}, set()
        for issues, _ in lanes:
            for n in issues:
                self.issue(n)

    def log(self, hours, line):
        self.doc["rationale"].append(f"{text(hours)} tracks.sh {line}")

    def issue(self, n, effort="small", closed=None, created=200, source=None, sev=None):
        labels = [f"effort/{effort}"] + ([f"severity/{sev}"] if sev else [])
        self.meta.issues[n] = tm.Issue(
            n,
            "open" if closed is None else "closed",
            frozenset(labels),
            source=source,
            created=None if created is None else ago(created),
            closed_at=None if closed is None else ago(closed),
        )

    def merged(self, n, number, hours):
        self.pulls.setdefault(n, []).append(tl.Pull(number, "merged", ago(hours)))

    def open(self, n, number, **fields):
        self.pulls.setdefault(n, []).append(tl.Pull(number, **fields))

    def report(self, window=6):
        setup = tr.Setup(NOW, window, 3, 4, self.seen)
        return tr.build(self.doc, self.meta, self.pulls, setup)


# --- lanes and head stage ------------------------------------------------------


def test_head_stage_comes_from_the_pr():
    run = Run(([1, 2], 1))
    lane = run.report()["lanes"][0]
    assert (lane["stage"], lane["pr"], lane["ci"]) == ("no-pr", None, None)
    run.merged(1, 40, 3)
    lane = run.report()["lanes"][0]
    assert (lane["stage"], lane["pr"], lane["ci"]) == ("merged", 40, None)
    run.open(1, 41, ci="failing", cycle=6, draft=True)
    run.open(1, 42, ci="pending")
    lane = run.report()["lanes"][0]
    assert (lane["stage"], lane["pr"]) == ("open", 42), "the newest open PR wins"
    assert (lane["ci"], lane["review_cycle"], lane["draft"]) == ("pending", None, False)
    assert "head_state" not in lane


def test_a_closed_head_without_a_pr_and_a_pending_lane():
    run = Run(([1, 2], 1), ([5, 6], 5))
    run.issue(1, closed=2)
    run.doc["tracks"][1]["dispatched"] = False
    first, second = run.report()["lanes"]
    assert (first["stage"], first["open_issues"]) == ("closed", 1)
    assert (second["stage"], second["open_issues"]) == ("pending", 2)


def test_a_merge_from_before_the_dispatch_is_an_earlier_slice():
    run = Run(([1, 2], 1))
    run.merged(1, 40, 9)
    run.log(10, "advance: lane 0 head -> #1")
    run.log(8, "advance: lane 0 head -> #1 (forced, skipping #7)")
    run.log(7, "advance: lane 1 head -> #1")
    lane = run.report()["lanes"][0]
    assert (lane["stage"], lane["open_issues"]) == ("no-pr", 2)
    run.merged(1, 41, 1)
    lane = run.report()["lanes"][0]
    assert (lane["stage"], lane["pr"], lane["open_issues"]) == ("merged", 41, 1)


def test_a_first_head_ignores_merges_from_before_the_run():
    # `init` dispatches it and writes no advance line.
    run = Run(([1, 2], 1), start=10)
    run.merged(1, 40, 11)
    lane = run.report()["lanes"][0]
    assert (lane["stage"], lane["open_issues"]) == ("no-pr", 2)
    run.merged(1, 41, 9)
    lane = run.report()["lanes"][0]
    assert (lane["stage"], lane["pr"]) == ("merged", 41)


def test_without_a_known_start_any_merge_finishes_the_head():
    run = Run(([1, 2], 1), start=None)
    run.merged(1, 40, 500)
    lane = run.report()["lanes"][0]
    assert (lane["stage"], lane["pr"], lane["open_issues"]) == ("merged", 40, 1)


def test_a_contributes_merge_is_done_though_the_issue_is_open():
    run = Run(([1, 2, 3], 2))
    run.merged(1, 40, 2)
    run.merged(2, 41, 1)
    report = run.report()
    assert report["lanes"][0]["open_issues"] == 1
    assert report["lanes"][0]["remaining"] == [3]
    assert report["flow"]["count"]["finished"] == 2
    assert report["notes"] == []


def test_a_passed_open_issue_without_a_pr_is_named():
    run = Run(([1, 2], 2))
    report = run.report()
    assert report["lanes"][0]["open_issues"] == 1
    assert "lane 0: #1 counted as done" in report["notes"][0]
    lines = tr.render(report).splitlines()
    assert f"note: {report['notes'][0]}" in lines


def test_a_rebalance_note_is_printed():
    run = Run(([1, 2], 1), ([5, 6], 5))
    assert "rebalance: no lane has drained" in tr.render(run.report()).splitlines()


def test_a_batch_counts_every_member():
    run = Run(([1, 2], 1))
    run.doc["batches"] = {"1": [1, 8], "2": [2, 9]}
    run.issue(8, "large")
    run.issue(9, "trivial", closed=50)
    lane = run.report()["lanes"][0]
    assert (lane["open_issues"], lane["open_weight"]) == (3, 2 + 8 + 2)
    assert (lane["remaining_count"], lane["remaining_weight"]) == (1, 2)
    run.merged(1, 40, 1)
    report = run.report()
    assert (report["flow"]["count"]["finished"], report["throughput"]["merged"]) == (
        2,
        [40],
    )
    assert report["flow"]["weight"]["finished"] == 10


# --- throughput and inflow -----------------------------------------------------


def test_throughput_is_over_the_window_or_the_run_if_shorter():
    run = Run(([1, 2, 3, 4], 4))
    for n, hours in ((1, 1), (2, 5), (3, 7)):
        run.issue(n, closed=hours)
        run.merged(n, 40 + n, hours)
    assert run.report()["throughput"] == {"merged": [41, 42], "per_hour": 0.33}
    assert run.report(window=10)["throughput"]["merged"] == [41, 42, 43]
    run.doc["rationale"] = []
    run.log(2, "init: 1 lane(s)")
    report = run.report()
    assert report["window_hours"] == 2
    assert report["run_started_at"] == text(2)
    assert report["throughput"] == {"merged": [41], "per_hour": 0.5}
    run.log(0, "init: 1 lane(s)")
    assert run.report()["throughput"]["per_hour"] == 0, "a new run divides by a minute"


@pytest.mark.parametrize(
    ("closed", "merges", "finished"),
    [
        (9, [1], 0),  # the close time wins over the merge time
        (1, [9], 1),
        (None, [9, 1], 1),  # no close time: the latest slice counts
        (None, [1, 9], 1),
        (None, [9], 0),
    ],
)
def test_finish_time_is_the_close_or_else_the_latest_merge(closed, merges, finished):
    run = Run(([1, 2], 2))
    run.issue(1, closed=closed)
    for number, hours in enumerate(merges, 40):
        run.merged(1, number, hours)
    assert run.report()["flow"]["count"]["finished"] == finished


def test_inflow_with_a_known_start():
    run = Run(([1, 2, 3, 4, 5, 6], 1), start=10)
    run.log(3, "place: #2 placed on lane 0 (operator: end of lane 0)")
    run.log(2, "place: #3 moved on lane 0 (operator: after #1)")
    run.log(2, "note: place: #6 placed on lane 0")
    run.issue(4, created=1)
    run.issue(5, created=8)
    run.seen = {1, 6}  # left over from an earlier run
    assert run.report()["inflow"] == {"issues": [2, 4], "weight": 4, "total": 3}


def test_inflow_without_a_start_uses_the_seen_file_and_lineage():
    run = Run(([1, 2, 3, 4], 1), start=None)
    run.doc["lineage"] = {"3": 1}
    run.seen = {2}
    for n in (2, 3, 4):
        run.issue(n, created=2)
    report = run.report()
    assert report["inflow"]["issues"] == [2, 3]
    assert report["run_started_at"] is None
    assert "no `tracks.sh init` line" in report["notes"][-1]


def test_an_undated_issue_is_original():
    run = Run(([1], 1))
    run.issue(1, created=None)
    assert run.report()["inflow"]["total"] == 0


# --- flow and ETA --------------------------------------------------------------


@pytest.mark.parametrize(
    ("finished", "added", "verdict"),
    [
        (0, 0, "flat"),
        (11, 9, "flat"),
        (12, 9, "converging"),
        (9, 12, "growing"),
        (1, 0, "converging"),
    ],
)
def test_flow(finished, added, verdict):
    trend = tr.flow(finished, added, 6)
    assert trend["verdict"] == verdict
    assert trend["per_hour"] == round((finished - added) / 6, 2)


def busy_run(merges=3, inflow=0, effort="small"):
    """One lane: ``merges`` done in the window, ``inflow`` placed in it."""
    done = list(range(1, merges + 1))
    new = list(range(20, 20 + inflow))
    run = Run(([*done, 10, *new], 10))
    for n in done:
        run.issue(n, closed=1)
        run.merged(n, 40 + n, 1)
    for n in new:
        run.issue(n, effort)
        run.log(1, f"place: #{n} placed on lane 0 (x)")
    run.issue(10, "large")
    return run


@pytest.mark.parametrize(
    ("merges", "inflow", "reason"),
    [
        (3, 0, None),
        (3, 3, "flat"),
        (3, 5, "growing"),
        (2, 0, "too few merges (2 of 3)"),
    ],
)
def test_eta_verdicts(merges, inflow, reason):
    report = busy_run(merges, inflow).report()
    assert report["eta"]["reason"] == reason
    assert (report["eta"]["hours"] is None) == (reason is not None)
    line = next(x for x in tr.render(report).splitlines() if x.startswith("ETA"))
    assert line.endswith(f"none ({reason})" if reason else "(rough)")


def test_eta_is_open_weight_over_net_weight_per_hour():
    # 8 open; 6 finished in 6 h.
    eta = busy_run().report()["eta"]
    assert (eta["hours"], eta["at"]) == (8.0, "2026-12-10T20:00:00Z")


def test_no_eta_when_nothing_is_left():
    run = busy_run()
    run.issue(10, closed=1)
    report = run.report()
    assert report["eta"]["reason"] == "nothing left"
    assert report["headline"]["verdict"] == "done"
    assert report["imbalance"]["last_lane"] is None


def test_an_eta_past_the_calendar_has_no_date():
    eta = tr.estimate(10**9, tr.flow(1, 0, 8760), 3, 8760, NOW)
    assert eta["at"] is None and eta["hours"] > 0


def test_count_and_weight_trends_can_disagree():
    run = busy_run(merges=3, inflow=5, effort="trivial")
    trend = run.report()["flow"]
    assert trend["count"]["verdict"] == "growing"
    assert trend["weight"]["verdict"] == "flat"
    for n in (1, 2, 3):
        run.issue(n, "large", closed=1)
    trend = run.report()["flow"]
    assert (trend["count"]["verdict"], trend["weight"]["verdict"]) == (
        "growing",
        "converging",
    )


# --- lineages ------------------------------------------------------------------


def generation(count, weight, still_open=1):
    return {"count": count, "weight": weight, "open": [1] * still_open}


@pytest.mark.parametrize(
    ("generations", "verdict"),
    [
        ([generation(1, 4, 0), generation(2, 2, 0)], "done"),
        ([generation(1, 4)], "converging"),
        ([generation(2, 8), generation(2, 4)], "converging"),
        ([generation(1, 8), generation(2, 4)], "flat"),
        ([generation(1, 4), generation(1, 4)], "flat"),
        ([generation(1, 4), generation(2, 4)], "growing"),
        ([generation(3, 4), generation(1, 8)], "growing"),
        # Only the last two generations count, and finished work counts in both.
        ([generation(1, 1), generation(5, 9, 0), generation(2, 3)], "converging"),
    ],
)
def test_lineage_verdict(generations, verdict):
    assert tr.lineage_verdict(generations) == verdict


def test_lineages_follow_sources_up_to_an_original():
    run = Run(([1, 2, 3, 4, 5, 6, 7], 2), start=10)
    run.issue(1, "large", closed=5)
    run.issue(2, "medium", created=6, source=1, sev="high")
    run.issue(3, "trivial", created=5, source=2, sev="low")
    run.issue(4, created=5, source=2)
    run.issue(5, created=300, source=1)  # composed into the first batch
    run.issue(6, created=4, source=99)  # its source merged under an earlier plan
    run.issue(7, created=4)
    found = {f["root"]: f for f in run.report()["lineages"]}
    assert sorted(found) == [1, 5, 7, 99]
    assert found[1]["generations"] == [
        {
            "generation": 0,
            "count": 1,
            "weight": 8,
            "open": [],
            "open_weight": 0,
            "open_severities": [],
        },
        {
            "generation": 1,
            "count": 1,
            "weight": 4,
            "open": [2],
            "open_weight": 4,
            "open_severities": ["high"],
        },
        {
            "generation": 2,
            "count": 2,
            "weight": 3,
            "open": [3, 4],
            "open_weight": 3,
            "open_severities": ["low", "none"],
        },
    ]
    assert found[1]["verdict"] == "flat"
    assert (found[99]["in_plan"], found[99]["generations"][0]["generation"]) == (
        False,
        1,
    )


def test_a_chain_runs_through_an_issue_in_no_lane():
    run = Run(([1, 2, 3], 1), start=10)
    run.issue(1, "large")
    run.issue(2, created=5, source=98)
    run.issue(3, created=4, source=99)
    run.issue(98, created=6, source=1)  # filed in this run, never placed
    run.issue(99, created=300, source=1)  # older than the run, so an original
    found = {f["root"]: f for f in run.report()["lineages"]}
    assert sorted(found) == [1, 99]
    depths = [(g["generation"], g["open"]) for g in found[1]["generations"]]
    assert depths == [(0, [1]), (2, [2])], "#98 links the chain and is not counted"
    assert not found[99]["in_plan"]


def test_outside_sources_are_read_once_per_generation(monkeypatch):
    run = Run(([1, 2, 3, 4, 5], 1), start=10)
    run.issue(2, created=5, source=98)
    run.issue(3, created=5, source=97)
    run.issue(4, created=5, source=1)
    run.issue(5, created=300, source=96)  # an original's source is not needed
    outside = {
        98: tm.Issue(98, source=95, created=ago(6)),
        97: tm.Issue(97, source=98, created=ago(6)),
        95: tm.Issue(95, source=94, created=ago(300)),
    }
    asked = []

    def fetch(_forge, numbers):
        asked.append(numbers)
        return {n: outside[n] for n in numbers if n in outside}

    monkeypatch.setattr(tm, "fetch_sources", fetch)
    tool = SimpleNamespace(forge=None)
    log = tr.read_log(run.doc)
    assert tr.outside_sources(tool, run.doc, run.meta, log, set()) == outside
    assert asked == [{98, 97}, {95}]
    outside.clear()
    asked.clear()
    assert tr.outside_sources(tool, run.doc, run.meta, log, set()) == {}
    assert asked == [{98, 97}], "a source that does not exist is asked for once"


def test_a_new_run_forgets_the_log_it_replaced():
    run = Run(([1, 2], 1), start=None)
    run.log(30, "init: 1 lane(s)")
    run.log(20, "place: #2 placed on lane 0 (x)")
    run.log(20, "advance: lane 0 head -> #1")
    run.log(10, "init: 1 lane(s)")
    assert tr.read_log(run.doc) == tr.Log(ago(10))
    assert run.report()["inflow"]["total"] == 0


def test_a_source_cycle_ends():
    run = Run(([1, 2], 1), start=10)
    run.issue(1, created=5, source=2)
    run.issue(2, created=5, source=1)
    assert sum(len(f["generations"]) for f in run.report()["lineages"]) == 2


@pytest.mark.parametrize(
    ("parts", "verdict"),
    [
        ([("converging", 6), ("growing", 4)], "converging"),
        ([("converging", 5), ("growing", 5)], "flat"),
        ([("growing", 6), ("converging", 5)], "growing"),
        ([("done", 0)], "done"),
        ([], "done"),
    ],
)
def test_headline(parts, verdict):
    families = [{"verdict": v, "open_weight": w} for v, w in parts]
    assert tr.headline(families)["verdict"] == verdict


def test_the_queue_can_grow_while_the_headline_converges():
    # One large issue is worked on; two trivial follow-ups arrive, nothing closes.
    run = Run(([1, 2, 3], 1), start=10)
    run.issue(1, "large")
    for n in (2, 3):
        run.issue(n, "trivial", created=2, source=1)
    report = run.report()
    assert report["flow"]["count"]["verdict"] == "growing"
    assert report["flow"]["weight"]["verdict"] == "growing"
    assert report["headline"]["verdict"] == "flat", "two issues followed one"
    run.issue(3, "trivial", created=200)  # an original instead
    report = run.report()
    assert report["flow"]["count"]["verdict"] == "growing"
    assert report["headline"]["verdict"] == "converging"


# --- imbalance -----------------------------------------------------------------


def test_last_lane_counts_the_head_and_the_rebalance_is_only_proposed():
    run = Run((list(range(1, 9)), 1), ([20], 20))
    run.issue(20, "large")
    before = json.dumps(run.doc)
    report = run.report()
    assert report["imbalance"] == {
        "last_lane": 0,
        "last_weight": 16,
        "lightest_lane": 1,
        "lightest_weight": 8,
        "spread": 8,
    }
    (move,) = report["rebalance"]["moves"]
    assert (move["from"], move["to"]) == (0, 1)
    assert json.dumps(run.doc) == before
    text_lines = tr.render(report).splitlines()
    assert any(line.startswith("rebalance would move") for line in text_lines)
    last = "finishes last: lane 0 (weight 16); lightest: lane 1 (8); spread 8"
    assert last in text_lines


def test_a_root_outside_the_plan_is_marked():
    run = Run(([6], 6), start=10)
    run.issue(6, created=4, source=99)
    assert "  #99 (not in the plan) converging: gen 1:" in tr.render(run.report())


# --- which PRs are read --------------------------------------------------------


def test_only_heads_and_recent_or_open_passed_items_are_asked_for():
    run = Run(([1, 2, 3, 4, 5], 4), ([8, 9], 8))
    run.issue(1, closed=50)
    run.issue(2, closed=1)
    run.doc["tracks"][1]["dispatched"] = False
    assert tr.asked_pulls(run.doc, run.meta, ago(6)) == ({4}, {2, 3})
    run.doc["batches"] = {"1": [1, 7]}
    run.issue(7)
    assert tr.asked_pulls(run.doc, run.meta, ago(6))[1] == {1, 2, 3}


# --- text and command line -----------------------------------------------------


def test_text():
    run = Run(
        ([1, 2, 3], 1), ([4], 4), ([5], 5), ([6], 6), ([7], 7), ([11], 11), start=10
    )
    run.issue(1, sev="low")
    run.issue(2, created=2, source=1, sev="low")
    run.meta.issues[3] = tm.Issue(3)
    run.open(1, 40, ci="narrowed", cycle=2)
    run.open(4, 41, ci="failing", draft=True)
    run.merged(5, 42, 1)
    run.issue(6, closed=1)
    run.doc["tracks"][5]["dispatched"] = False
    lines = tr.render(run.report()).splitlines()
    assert lines[0] == "queue report 2026-12-10T12:00:00Z, window 6 h"
    for line in (
        "lane 0: #1 PR #40, CI narrowed, review cycle 2; 2 queued, 3 issue(s) open,"
        " weight 8",
        "  no effort label, counted as medium: #3",
        "lane 1: #4 draft PR #41, CI failing, no review-cycle commit; 0 queued,"
        " 1 issue(s) open, weight 2",
        "lane 2: #5 PR #42 merged, waiting for advance; 0 queued, 0 issue(s) open,"
        " weight 0",
        "lane 3: #6 closed, waiting for advance; 0 queued, 0 issue(s) open, weight 0",
        "lane 4: #7 no PR yet; 0 queued, 1 issue(s) open, weight 2",
        "lane 5: #11 not dispatched; 1 queued, 1 issue(s) open, weight 2",
        "merged: 1 PR(s), 0.17 per hour",
        "added: 1 issue(s), weight 2; 1 since the run began",
        "  by count: converging (2 finished, 1 added, net +0.17 per hour)",
        "lineages: 5 open, 2 done",
        "  #1 flat: gen 0: 1 of 1 open, weight 2, severity low; gen 1: 1 of 1 open,"
        " weight 2, severity low; gen 0 -> 1: 1 -> 1 filed, weight 2 -> 2",
        "  no follow-ups: #3, #4, #7, #11",
    ):
        assert line in lines, line


def test_a_blocked_policy_is_named():
    run = Run(([1, 2, 3], 1), ([5], 5))
    run.meta.issues[3] = tm.Issue(3, deps=frozenset({2}))
    run.doc["policies"] = [{"id": 1, "on_drain": [1], "from": 0, "issues": [3]}]
    report = run.report()
    assert report["rebalance"]["blocked_lanes"] == [1]
    assert "a stored policy is blocked for lane 1" in tr.render(report)


@pytest.fixture
def cli(tmp_path, run_main, monkeypatch):
    monkeypatch.setattr(tr, "clock", lambda: NOW)
    meta = tmp_path / "meta.json"

    def call(*argv, offline=True):
        flags = ["--status-dir", str(tmp_path)]
        if offline:
            flags += ["--meta", str(meta)]
        return run_main(tracks, [*flags, *map(str, argv)])

    call.dir, call.meta = tmp_path, meta
    issues = {str(n): {"created_at": text(200)} for n in range(1, 6)}
    pulls = {"2": [{"number": 40, "ci": "passing", "cycle": 1}]}
    meta.write_text(json.dumps({"issues": issues, "pulls": pulls}))
    composed = tmp_path / "composed.json"
    composed.write_text(json.dumps({"tracks": [{"lane": 0, "issues": [1, 2, 3]}]}))
    assert call("init", "--from", composed)[0] == 0
    return call


def test_the_log_formats_are_the_ones_the_writer_uses(cli):
    assert cli("advance", 0, 2)[0] == 0
    assert cli("place", 4, "--after-source")[0] == 0
    assert cli("place", 5, "--lane", 0)[0] == 0
    assert cli("place", 5, "--after", 2)[0] == 0  # a move, so not an addition
    log = tr.read_log(json.loads((cli.dir / "tracks.json").read_text()))
    assert log == tr.Log(NOW, {4: NOW, 5: NOW}, {(0, 2): NOW})


def test_the_command_prints_text_or_json_and_writes_nothing(cli):
    assert cli("advance", 0, 2)[0] == 0
    before = (cli.dir / "tracks.json").read_bytes()
    rc, out, _ = cli("report")
    assert rc == 0
    assert "lane 0: #2 PR #40, CI passing, review cycle 1; 1 queued" in out
    report = json.loads(cli("report", "--json", "--window", 12)[1])
    assert list(report) == [
        "version",
        "generated_at",
        "run_started_at",
        "window_hours",
        "headline",
        "lanes",
        "throughput",
        "inflow",
        "flow",
        "lineages",
        "eta",
        "imbalance",
        "rebalance",
        "notes",
    ]
    assert (cli.dir / "tracks.json").read_bytes() == before


@pytest.mark.parametrize(("flags", "hours"), [((), 6), (("--window", 12), 12)])
def test_the_window_reaches_the_report(cli, monkeypatch, flags, hours):
    monkeypatch.setattr(tr, "clock", lambda: ago(-100))
    assert json.loads(cli("report", "--json", *flags)[1])["window_hours"] == hours


@pytest.mark.parametrize("window", ["0", "8761", "1.5", "x", "9" * 5000])
def test_a_bad_window_is_a_usage_error(cli, window):
    assert cli("report", "--window", window)[0] == 2


def test_failures_are_loud(cli):
    cli.meta.write_text("{}")
    assert cli("report")[0] == 4
    (cli.dir / ".followup-seen").mkdir()
    rc, _, err = cli("report")
    assert (rc, "cannot read" in err) == (3, True)
    (cli.dir / ".followup-seen").rmdir()
    (cli.dir / "tracks.json").write_text("{ nope")
    rc, _, err = cli("report")
    assert (rc, "tracks.json" in err) == (3, True)


def test_an_outside_source_reaches_the_report(cli, monkeypatch):
    assert cli("place", 4, "--after-source", "--source", 98)[0] == 0
    meta = tm.from_file(cli.meta)
    monkeypatch.setattr(tm, "fetch", lambda *a: meta)
    monkeypatch.setattr(tl, "fetch", lambda *a: {})
    late = tm.Issue(98, source=1, created=ago(-1))
    monkeypatch.setattr(tm, "fetch_sources", lambda *a: {98: late})
    report = json.loads(cli("report", "--json", offline=False)[1])
    first = report["lineages"][0]
    assert (first["root"], len(first["generations"])) == (1, 2)


def test_the_merge_gate_name_reaches_the_forge_reader(cli, monkeypatch):
    asked = []
    meta = tm.from_file(cli.meta)
    monkeypatch.setattr(tm, "fetch", lambda *a: meta)
    monkeypatch.setattr(tl, "fetch", lambda *a: asked.append(a[1:]) or {})
    monkeypatch.setenv("TRACKS_MERGE_GATE", "Merge gate")
    assert cli("report", offline=False)[0] == 0
    assert asked == [({1}, set(), "Merge gate")]
