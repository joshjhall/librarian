"""Unit tests for plugins/workflow/scripts/tracks.py, the CLI (#1647).

The placement and rebalance rules are tested in test_tracks_plan.py. These cases
cover what the CLI adds: what it writes, what it refuses, and its exit codes.
"""

from __future__ import annotations

import io
import json
import re

import pytest
from conftest import load_tool

tracks = load_tool("plugins/workflow/scripts/tracks.py")

BASE = {
    "tracks": [
        {"lane": 0, "issues": [1, 2, 3, 4, 5, 6], "head": 1, "dispatched": True},
        {"lane": 1, "issues": [10, 11], "head": 10, "dispatched": True},
    ],
    "rationale": ["composed"],
}


class Plan:
    """A status dir holding one plan, and a way to run the CLI on it."""

    def __init__(self, tmp_path, run_main):
        self.dir = tmp_path / "status"
        self.dir.mkdir()
        self.path = self.dir / "tracks.json"
        self.seen = self.dir / ".followup-seen"
        self.meta = tmp_path / "meta.json"
        self._run_main = run_main
        self.write(BASE)
        self.issues()

    def write(self, doc):
        self.path.write_text(json.dumps(doc), encoding="utf-8")

    def issues(self, prs=None, **fields):
        """Issues 1-29, open and small; ``i9={...}`` overrides one of them."""
        found = {
            str(n): {"state": "open", "labels": ["effort/small"], "body": ""}
            for n in range(1, 30)
        }
        for name, change in fields.items():
            found[name[1:]].update(change)
        doc = {"issues": found, "prs": prs or {}}
        self.meta.write_text(json.dumps(doc), encoding="utf-8")

    def apply(self, command):
        """Apply what the command proposes now; with no proposal, an unused id."""
        found = re.search(r"^proposal=(\w+)$", self.run(command)[1], re.M)
        return self.run(command, "--apply", "--expect", found[1] if found else "x")

    def run(self, *argv, meta=True):
        flags = ["--status-dir", str(self.dir)]
        if meta:
            flags += ["--meta", str(self.meta)]
        return self._run_main(tracks, [*flags, *[str(a) for a in argv]])

    @property
    def doc(self):
        return json.loads(self.path.read_text(encoding="utf-8"))

    def lane(self, number):
        return next(t for t in self.doc["tracks"] if t["lane"] == number)


@pytest.fixture
def plan(tmp_path, run_main):
    return Plan(tmp_path, run_main)


@pytest.fixture
def unchanged(plan):
    """Fail the test if it changed a byte of the plan."""
    before = plan.path.read_bytes()
    yield plan
    assert plan.path.read_bytes() == before


def drain_lane_1(plan):
    doc = plan.doc
    doc["tracks"][1]["issues"] = [10]
    plan.write(doc)


def set_levels(plan, *levels):
    doc = plan.doc
    for track, level in zip(doc["tracks"], levels, strict=True):
        track["autonomy_level"] = level
    plan.write(doc)


# --- every write ---------------------------------------------------------------


def test_each_write_appends_one_dated_line(plan):
    assert plan.run("note", "  operator:\n lane 1   first ")[0] == 0
    first, line = plan.doc["rationale"]
    assert first == "composed"
    stamp = r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ"
    assert re.fullmatch(rf"{stamp} tracks\.sh note: operator: lane 1 first", line)
    assert line.startswith(plan.doc["updated"])


WRITES = [
    ("note", "x"),
    ("place", 9, "--lane", 1),
    ("advance", 0, 2),
    ("batch", 2, 3),
    ("policy", "add", "--on-drain", 1, "--from", 0, "--issues", 6),
    ("rebalance", "--apply", "--expect", "x"),
    ("suggest-split", "--apply", "--expect", "x"),
    ("status",),
]


@pytest.mark.parametrize("argv", WRITES, ids=lambda a: " ".join(map(str, a[:2])))
@pytest.mark.parametrize(
    ("text", "message"),
    [
        ("{ nope", "not valid JSON"),
        ('{"tracks": [{"lane": 0, "issues": []}]}', "at least 1 item"),
        ('{"tracks": [{"lane": 0, "issues": [1], "head": 2}]}', "head #2"),
    ],
)
def test_malformed_plan_is_exit_3_and_untouched(plan, argv, text, message):
    plan.path.write_text(text, encoding="utf-8")
    rc, _, err = plan.run(*argv)
    assert rc == 3
    assert message in err
    assert plan.path.read_text(encoding="utf-8") == text
    assert not plan.seen.exists()


def test_an_empty_note_is_refused(unchanged):
    rc, _, err = unchanged.run("note", " \n ")
    assert rc == 1
    assert "the note is empty" in err


def test_missing_plan_and_metadata(plan):
    plan.meta.unlink()
    assert plan.run("status")[0] == 4
    plan.path.unlink()
    rc, _, err = plan.run("status")
    assert rc == 3
    assert "/workflow:orchestrate tracks" in err


def test_a_held_lock_refuses_writes_but_not_reads(unchanged):
    with tracks.ts.locked(unchanged.dir):
        assert unchanged.run("note", "x")[0] == 3
        for command in ("rebalance", "suggest-split"):
            assert unchanged.run(command, "--apply", "--expect", "x")[0] == 3
        assert unchanged.run("status")[0] == 0
        assert unchanged.run("rebalance")[0] == 0


@pytest.mark.parametrize(
    "argv",
    [
        (),
        ("place", 9),
        ("place", "x", "--lane", 1),
        ("place", 0, "--lane", 1),
        ("place", 9, "--lane", 1, "--after", 2),
        ("place", 9, "--lane", 1, "--source", 2),
        ("batch", 2),
        ("advance", 0),
        ("rebalance", "--tolerance", "-1"),
        ("policy",),
    ],
)
def test_usage_errors_are_exit_2(unchanged, argv):
    assert unchanged.run(*argv)[0] == 2


# --- init ----------------------------------------------------------------------


def test_init_from_file_and_stdin(plan, tmp_path, monkeypatch):
    composition = tmp_path / "composed.json"
    composition.write_text(json.dumps(BASE), encoding="utf-8")
    plan.path.unlink()
    assert plan.run("init", "--from", composition)[:2] == (
        0,
        "result=written\nlanes=2\n",
    )
    assert plan.doc["tracks"] == BASE["tracks"]
    assert "init: 2 lane(s)" in plan.doc["rationale"][-1]

    plan.path.unlink()
    monkeypatch.setattr("sys.stdin", io.StringIO(json.dumps(BASE)))
    assert plan.run("init", "--from", "-")[0] == 0
    assert plan.doc["tracks"] == BASE["tracks"]


def test_init_makes_the_status_dir_and_other_writes_do_not(plan, run_main):
    composition = plan.dir.parent / "composed.json"
    composition.write_text(json.dumps(BASE), encoding="utf-8")
    fresh = plan.dir.parent / "a/.status"
    flags = ["--status-dir", str(fresh)]
    assert run_main(tracks, [*flags, "note", "x"])[0] == 3
    assert not fresh.exists()
    assert run_main(tracks, [*flags, "init", "--from", str(composition)])[0] == 0
    assert (fresh / "tracks.json").exists()


def test_init_replaces_only_when_told_and_keeps_a_backup(plan, tmp_path):
    before = plan.path.read_bytes()
    composition = tmp_path / "composed.json"
    composition.write_text('{"tracks": [{"lane": 0, "issues": [7]}]}', "utf-8")
    rc, _, err = plan.run("init", "--from", composition)
    assert rc == 1
    assert "--replace" in err
    assert plan.path.read_bytes() == before

    rc, out, _ = plan.run("init", "--from", composition, "--replace")
    assert rc == 0
    (backup,) = plan.dir.glob("tracks.json.bak-*")
    assert f"backup={backup}" in out
    assert backup.read_bytes() == before
    assert plan.lane(0)["issues"] == [7]


def test_backups_never_overwrite_each_other(plan, tmp_path, monkeypatch):
    monkeypatch.setattr(tracks, "now", lambda: "2026-12-23T00:00:00Z")
    first = plan.path.read_bytes()
    composition = tmp_path / "composed.json"
    composition.write_text('{"tracks": [{"lane": 0, "issues": [7]}]}', "utf-8")
    for _ in range(3):
        assert plan.run("init", "--from", composition, "--replace")[0] == 0
    backups = sorted(plan.dir.glob("tracks.json.bak-*"))
    assert [b.name[-7:] for b in backups] == ["000000Z", "0000Z-1", "0000Z-2"]
    assert backups[0].read_bytes() == first


def test_a_failed_replace_leaves_the_old_plan_live(unchanged, tmp_path, monkeypatch):
    composition = tmp_path / "composed.json"
    composition.write_text('{"tracks": [{"lane": 0, "issues": [7]}]}', "utf-8")

    def full(*_args, **_kwargs):
        raise OSError("disk full")

    with monkeypatch.context() as patch:
        patch.setattr(tracks.ts.os, "replace", full)
        rc, _, err = unchanged.run("init", "--from", composition, "--replace")
    assert rc == 3
    assert "disk full" in err

    monkeypatch.setattr(tracks, "open", full, raising=False)
    rc, _, err = unchanged.run("init", "--from", composition, "--replace")
    assert rc == 3
    assert "cannot back up" in err


def test_init_refuses_a_malformed_composition(unchanged, tmp_path):
    composition = tmp_path / "composed.json"
    composition.write_text('{"tracks": [{"lane": 0}]}', encoding="utf-8")
    rc, _, err = unchanged.run("init", "--from", composition, "--replace")
    assert rc == 3
    assert "missing 'issues'" in err
    assert unchanged.run("init", "--from", tmp_path / "absent")[0] == 3
    assert not list(unchanged.dir.glob("*.bak-*"))


# --- place ---------------------------------------------------------------------


def test_place_after_source_records_everything(plan):
    plan.issues(i9={"body": "Follow-up of #2"})
    rc, out, _ = plan.run("place", "#9", "--after-source")
    assert rc == 0
    assert out.splitlines()[:4] == ["result=placed", "issue=9", "lane=0", "position=2"]
    assert plan.lane(0)["issues"] == [1, 2, 9, 3, 4, 5, 6]
    assert plan.doc["lineage"] == {"9": 2}
    assert plan.seen.read_text() == "9\n"
    assert "place: #9 placed on lane 0 (follow-up of #2" in plan.doc["rationale"][-1]


def test_place_source_argument(plan):
    assert plan.run("place", 9, "--after-source", "--source", 10)[0] == 0
    assert plan.lane(1)["issues"] == [10, 9, 11]
    assert plan.doc["lineage"] == {"9": 10}


def test_place_again_is_unchanged_and_repairs_followup_seen(unchanged):
    rc, out, _ = unchanged.run("place", 3, "--after-source")
    assert (rc, out) == (0, "result=unchanged\nissue=3\nlane=0\n")
    assert unchanged.seen.read_text() == "3\n"
    unchanged.run("place", 3, "--after-source")
    assert unchanged.seen.read_text() == "3\n"


def test_operator_placement_moves_a_queued_issue(plan):
    rc, out, _ = plan.run("place", 6, "--after", 2)
    assert rc == 0
    assert "result=moved" in out
    assert plan.lane(0)["issues"] == [1, 2, 6, 3, 4, 5]
    assert plan.run("place", 6, "--lane", 1)[0] == 0
    assert plan.lane(0)["issues"] == [1, 2, 3, 4, 5]
    assert plan.lane(1)["issues"] == [10, 11, 6]


def test_moving_a_pending_lanes_head_promotes_the_next_issue(plan):
    doc = plan.doc
    doc["tracks"][1]["dispatched"] = False
    plan.write(doc)
    assert plan.run("place", 10, "--lane", 0)[0] == 0
    assert plan.lane(1)["issues"] == [11]
    assert plan.lane(1)["head"] == 11
    rc, _, err = plan.run("place", 11, "--lane", 0)
    assert rc == 1
    assert "only issue" in err
    assert plan.lane(1)["issues"] == [11]


@pytest.mark.parametrize(
    ("argv", "message"),
    [
        ((9, "--after-source"), "#9 is closed"),
        ((1, "--lane", 1), "already dispatched"),
        ((3, "--after", 3), "after itself"),
        ((8, "--after", 7), "#7 is in no lane"),
        ((8, "--lane", 5), "no lane 5"),
    ],
)
def test_place_refusals(unchanged, argv, message):
    unchanged.issues(i9={"state": "closed"})
    rc, _, err = unchanged.run("place", *argv)
    assert rc == 1
    assert message in err
    assert not unchanged.seen.exists()


def test_a_batch_member_is_placed_only_through_its_anchor(plan):
    doc = plan.doc
    doc["batches"] = {"3": [3, 7]}
    plan.write(doc)
    before = plan.path.read_bytes()
    rc, _, err = plan.run("place", 7, "--lane", 1)
    assert rc == 1
    assert "batched under #3; move the anchor" in err
    assert plan.run("place", 7, "--after-source")[1].startswith("result=unchanged")
    assert plan.path.read_bytes() == before


ORDER = [
    (("place", 3, "--after", 5), {"i4": {"body": "Depends on #3"}}, "#4, queued ahead"),
    (("place", 3, "--lane", 1), {"i3": {"body": "Depends on #2"}}, "#2, in lane 0"),
    (("batch", 2, 5), {"i5": {"body": "Depends on #4"}}, "#2 depends on #4"),
]


@pytest.mark.parametrize(("argv", "facts", "message"), ORDER)
def test_a_broken_build_order_needs_force(plan, argv, facts, message):
    plan.issues(**facts)
    before = plan.path.read_bytes()
    rc, _, err = plan.run(*argv)
    assert rc == 1
    assert message in err
    assert plan.path.read_bytes() == before
    rc, out, _ = plan.run(*argv, "--force")
    assert rc == 0
    assert "note=" in out and message in out


def test_after_source_reports_a_broken_order_and_goes_on(plan):
    plan.issues(i9={"body": "Follow-up of #2\nDepends on #11"})
    rc, out, _ = plan.run("place", 9, "--after-source")
    assert rc == 0
    assert "note=#9 depends on #11, in lane 1" in out


def test_place_reports_its_result_when_the_seen_file_fails(plan):
    plan.seen.mkdir()
    plan.issues(i9={"body": "Follow-up of #2\nDepends on #11"})
    rc, out, err = plan.run("place", 9, "--after-source")
    assert rc == 3
    assert "#9 is placed, but .followup-seen was not updated" in err
    assert "result=placed" in out and "note=#9 depends on #11" in out
    assert 9 in plan.lane(0)["issues"]


def test_moving_to_a_looser_lane_is_noted(plan):
    set_levels(plan, 2, 4)
    out = plan.run("place", 6, "--lane", 1)[1]
    assert "note=lane 1 runs at L4, looser than lane 0's L2" in out


@pytest.mark.parametrize(("levels", "noted"), [((2, 4), True), ((4, 4), False)])
@pytest.mark.parametrize("body", ["", "Refs #11"], ids=["sourceless", "by source"])
def test_a_follow_up_in_a_looser_lane_is_noted(plan, body, levels, noted):
    set_levels(plan, *levels)
    plan.issues(i9={"body": body})
    out = plan.run("place", 9, "--after-source")[1]
    assert "lane=1\n" in out
    note = "note=no operator chose this lane; lane 1 runs at L4, looser than lane 0's"
    assert (note in out) is noted


def test_batching_into_a_looser_lane_is_noted(plan):
    set_levels(plan, 2, 4)
    out = plan.run("batch", 11, 3)[1]
    assert "note=#3: lane 1 runs at L4, looser than lane 0's L2" in out
    assert "note=" not in plan.run("batch", 2, 4)[1]


def test_leaving_or_reordering_a_lane_drops_its_false_edges(plan):
    doc = plan.doc
    doc["tracks"][0]["deps_honored"] = ["#2->#3", "#3->#4", "#5->#6"]
    plan.write(doc)
    plan.run("place", 3, "--after", 4)
    assert plan.lane(0)["deps_honored"] == ["#2->#3", "#5->#6"]
    plan.run("batch", 2, 5)
    assert plan.lane(0)["deps_honored"] == ["#2->#3"]


# --- advance -------------------------------------------------------------------


def test_advance_sets_head_and_marks_the_lane_dispatched(plan):
    doc = plan.doc
    doc["tracks"][0]["dispatched"] = False
    plan.write(doc)
    assert plan.run("advance", 0, 1)[0] == 0
    assert plan.lane(0)["dispatched"] is True
    rc, out, _ = plan.run("advance", 0, 2)
    assert (rc, out) == (0, "result=advanced\nlane=0\nhead=2\nskipped=none\n")
    assert plan.lane(0)["head"] == 2
    before = plan.path.read_bytes()
    assert plan.run("advance", 0, 2)[1].startswith("result=unchanged")
    assert plan.path.read_bytes() == before


@pytest.mark.parametrize(
    ("lane", "issue", "message"),
    [
        (0, 11, "#11 is not in lane 0"),
        (0, 7, "batched under #3"),
        (0, 4, "skip #3"),
        (0, 1, "behind lane 0's head #2"),
        (7, 1, "no lane 7"),
    ],
)
def test_advance_refusals(plan, lane, issue, message):
    doc = plan.doc
    doc["tracks"][0]["head"] = 2
    doc["batches"] = {"3": [3, 7]}
    plan.write(doc)
    before = plan.path.read_bytes()
    rc, _, err = plan.run("advance", lane, issue)
    assert rc == 1
    assert message in err
    assert plan.path.read_bytes() == before


def test_advance_counts_a_pending_lanes_head_as_skipped(plan):
    doc = plan.doc
    doc["tracks"][0]["dispatched"] = False
    plan.write(doc)
    before = plan.path.read_bytes()
    rc, _, err = plan.run("advance", 0, 2)
    assert rc == 1
    assert "skip #1" in err
    assert plan.path.read_bytes() == before
    assert "skipped=#1\n" in plan.run("advance", 0, 2, "--force")[1]


def test_advance_passes_closed_issues(plan):
    plan.issues(i2={"state": "closed"}, i3={"state": "closed"})
    rc, out, _ = plan.run("advance", 0, 4)
    assert rc == 0
    assert "skipped=none" in out
    assert "skip" not in plan.doc["rationale"][-1]


def test_advance_force_says_what_it_skipped(plan):
    assert plan.run("advance", 0, 3, "--force")[0] == 0
    assert "(forced, skipping #2)" in plan.doc["rationale"][-1]
    assert plan.run("advance", 0, 2, "--force")[0] == 0
    assert plan.lane(0)["head"] == 2


# --- batch ---------------------------------------------------------------------


def test_batch_drops_members_from_their_lanes(plan):
    rc, out, _ = plan.run("batch", 2, 4, 11, 9, 4)
    assert rc == 0
    assert "members=#2, #4, #11, #9" in out
    assert plan.doc["batches"] == {"2": [2, 4, 11, 9]}
    assert plan.lane(0)["issues"] == [1, 2, 3, 5, 6]
    assert plan.lane(1)["issues"] == [10]
    before = plan.path.read_bytes()
    assert "result=unchanged" in plan.run("batch", 2, 4)[1]
    assert plan.path.read_bytes() == before


@pytest.mark.parametrize(
    ("argv", "message"),
    [
        ((2, 2), "member besides its anchor"),
        ((9, 3), "#9 is in no lane"),
        ((1, 3), "anchor #1 was already dispatched"),
        ((2, 10), "#10 was already dispatched"),
        ((2, 7), "already in another batch"),
        ((2, 3), "already in another batch"),
    ],
)
def test_batch_refusals(plan, argv, message):
    doc = plan.doc
    doc["batches"] = {"3": [3, 7]}
    plan.write(doc)
    before = plan.path.read_bytes()
    rc, _, err = plan.run("batch", *argv)
    assert rc == 1
    assert message in err
    assert plan.path.read_bytes() == before


@pytest.mark.parametrize("closed", ["i2", "i3"], ids=["anchor", "member"])
def test_batch_refuses_a_closed_issue(unchanged, closed):
    unchanged.issues(**{closed: {"state": "closed"}})
    rc, _, err = unchanged.run("batch", 2, 3, "--force")
    assert rc == 1
    assert f"#{closed[1:]} closed already" in err


def test_a_batch_can_grow(plan):
    plan.run("batch", 2, 3)
    assert "members=#2, #3, #4" in plan.run("batch", 2, 4)[1]
    assert plan.doc["batches"] == {"2": [2, 3, 4]}
    assert plan.lane(0)["issues"] == [1, 2, 5, 6]


def test_batch_comment_failure_keeps_the_batch_and_can_be_retried(plan, monkeypatch):
    posted = []

    def broken(self, number, body):
        raise tracks.tm.MetaError("gh: offline")

    monkeypatch.setattr(tracks.tm.GitHub, "comment", broken)
    rc, _, err = plan.run("batch", 2, 3, "--comment")
    assert rc == 4
    assert "the batch is recorded" in err
    assert plan.doc["batches"] == {"2": [2, 3]}

    monkeypatch.setattr(
        tracks.tm.GitHub, "comment", lambda self, n, body: posted.append((n, body))
    )
    before = plan.path.read_bytes()
    rc, out, _ = plan.run("batch", 2, 3, "--comment")
    assert rc == 0
    assert "comment=posted" in out
    assert plan.path.read_bytes() == before
    ((number, body),) = posted
    assert number == 2
    assert "also resolves #3 in the same PR" in body


# --- status --------------------------------------------------------------------


def test_status_weighs_by_effort_and_skips_closed_issues(unchanged):
    unchanged.issues(
        i2={"labels": ["effort/large"]}, i3={"labels": []}, i4={"state": "closed"}
    )
    rc, out, _ = unchanged.run("status", "--json")
    report = json.loads(out)
    lane = report["lanes"][0]
    assert rc == 0
    assert (lane["head"], lane["head_state"]) == (1, "in-flight")
    assert lane["remaining"] == [2, 3, 5, 6]
    assert lane["remaining_weight"] == 8 + 4 + 2 + 2
    assert lane["unlabelled"] == [3]
    assert (report["total_count"], report["total_weight"]) == (5, 18)
    text = unchanged.run("status")[1]
    assert "lane 0: head #1 (in-flight), 4 left, weight 16: #2, #3, #5, #6" in text
    assert "no effort label, counted as medium: #3" in text


def test_status_head_states(plan):
    plan.issues(i10={"state": "closed"})
    doc = plan.doc
    doc["tracks"][0]["dispatched"] = False
    plan.write(doc)
    rows = json.loads(plan.run("status", "--json")[1])["lanes"]
    assert [r["head_state"] for r in rows] == ["pending", "done"]
    assert rows[0]["remaining_count"] == 6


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


# --- metadata from the forge ---------------------------------------------------


@pytest.fixture
def forge(monkeypatch):
    """A forge that knows only the bodies given, and records what was asked."""

    class Forge:
        bodies: dict[int, str] = {}
        closed: set[int] = set()
        asked: list = []

        def issue(self, number):
            state = "closed" if number in self.closed else "open"
            return tracks.tm.make_issue(number, state, [], self.bodies.get(number, ""))

    fake = Forge()
    fake.asked = []

    def fetch(_, numbers, heads):
        fake.asked.append((sorted(numbers), sorted(heads)))
        return tracks.tm.Meta(issues={n: fake.issue(n) for n in numbers | heads})

    def fetch_source(_, number):
        fake.asked.append(number)
        return fake.issue(number) if number in fake.bodies else None

    monkeypatch.setattr(tracks.tm, "fetch", fetch)
    monkeypatch.setattr(tracks.tm, "fetch_source", fetch_source)
    return fake


ALL = [1, 2, 3, 4, 5, 6, 10, 11]


def test_metadata_is_asked_for_what_the_command_needs(plan, forge):
    plan.run("place", 9, "--lane", 1, meta=False)
    assert forge.asked == [(sorted([*ALL, 9]), [])]
    forge.asked.clear()
    plan.run("place", 8, "--after-source", meta=False)
    assert forge.asked == [(sorted([*ALL, 8, 9]), [1, 10])]
    assert plan.lane(1)["issues"] == [10, 11, 9, 8]


def test_a_batched_anchor_can_be_moved(plan, forge):
    assert plan.run("batch", 3, 9, meta=False)[0] == 0
    assert plan.run("place", 3, "--after", 5, meta=False)[0] == 0
    assert plan.lane(0)["issues"] == [1, 2, 4, 5, 3, 6]


def test_a_source_in_no_lane_is_traced_to_its_own_source(plan, forge):
    forge.bodies = {9: "Follow-up of #20", 20: "Refs #21", 21: "Refs #3"}
    out = plan.run("place", 9, "--after-source", meta=False)[1]
    assert "lane=0\nposition=3\nreason=follow-up of #20, after #3" in out
    assert forge.asked[1:] == [20, 21]


def test_tracing_a_source_ends_on_a_cycle(plan, forge):
    forge.bodies = {9: "Refs #20", 20: "Refs #21", 21: "Refs #20"}
    assert plan.run("place", 9, "--after-source", meta=False)[0] == 0
    assert forge.asked[1:] == [20, 21]


def test_a_recorded_source_is_not_fetched(plan, forge):
    doc = plan.doc
    doc["lineage"] = {"20": 3}
    plan.write(doc)
    forge.bodies = {9: "Refs #20"}
    out = plan.run("place", 9, "--after-source", meta=False)[1]
    assert "after #3" in out
    assert forge.asked[1:] == []


def test_a_source_the_forge_does_not_have_is_not_an_error(plan, forge):
    forge.bodies = {9: "Refs #99"}
    rc, out, _ = plan.run("place", 9, "--after-source", meta=False)
    assert rc == 0
    assert "source #99 is in no lane" in out


def test_forge_choice(tmp_path):
    for name, kind in (("gh", tracks.tm.GitHub), ("glab", tracks.tm.GitLab)):
        argv = ["--status-dir", str(tmp_path), "--forge", name, "status"]
        args = tracks.build_parser().parse_args(argv)
        assert isinstance(tracks.Tool(args).forge, kind)


def test_the_branch_prefix_can_be_overridden(plan, monkeypatch):
    prefixes = []

    def fetch(forge, numbers, heads):
        prefixes.append(forge.prefix)
        raise tracks.tm.MetaError("stop here")

    monkeypatch.setattr(tracks.tm, "fetch", fetch)
    monkeypatch.setenv("GOLEM_BRANCH_PREFIX", "work/")
    assert plan.run("status", meta=False)[0] == 4
    assert prefixes == ["work/"]
