"""Unit tests for plugins/workflow/scripts/tracks.py, the CLI (#1647).

The rules are tested in test_tracks_plan.py and test_tracks_rebalance.py. These
cases cover what the CLI adds: what it writes, what it refuses, and its exit
codes. `rebalance`, `policy` and `suggest-split` are in test_tracks_proposals.py.
"""

from __future__ import annotations

import io
import json
import re

import pytest
from tracks_helpers import BASE, Plan, set_levels, tracks


@pytest.fixture
def plan(tmp_path, run_main):
    return Plan(tmp_path, run_main)


@pytest.fixture
def unchanged(plan):
    """Fail the test if it changed a byte of the plan."""
    before = plan.path.read_bytes()
    yield plan
    assert plan.path.read_bytes() == before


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


def test_after_source_leaves_a_batch_member_where_it_is(plan):
    doc = plan.doc
    doc["batches"] = {"3": [3, 7]}
    plan.write(doc)
    before = plan.path.read_bytes()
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


# The strictest lane is lane 0; #9 follows #11 onto lane 1.
@pytest.mark.parametrize(
    ("levels", "trusted", "flags", "rc", "doubted"),
    [
        pytest.param((2, 4), True, (), 0, False, id="looser, trusted"),
        pytest.param((2, 4), False, (), 1, True, id="looser, untrusted"),
        pytest.param((2, 4), False, ("--force",), 0, True, id="looser, forced"),
        pytest.param((2, 4), False, ("--source", 11), 1, True, id="looser, --source"),
        pytest.param((4, 4), True, (), 0, False, id="equal, trusted"),
        pytest.param((4, 4), False, (), 0, True, id="equal, untrusted"),
        pytest.param((4, 2), True, (), 0, False, id="stricter, trusted"),
        pytest.param((4, 2), False, (), 0, True, id="stricter, untrusted"),
    ],
)
@pytest.mark.parametrize("offline", [True, False], ids=["--meta", "forge"])
def test_only_an_author_who_can_push_picks_a_looser_lane(
    plan, monkeypatch, levels, trusted, flags, rc, doubted, offline
):
    set_levels(plan, *levels)
    plan.issues(i9={"body": "Refs #11", "author_can_push": trusted})
    if not offline:
        facts = tracks.tm.from_file(plan.meta)
        monkeypatch.setattr(tracks.tm, "fetch", lambda *_: facts)
        # The source gets the opposite answer, so asking about #11 fails here.
        authors = {9: ("eve", trusted), 11: ("golem", not trusted)}
        monkeypatch.setattr(tracks.tm, "issue_author", lambda _, n: authors[n])
    before = plan.path.read_bytes()
    got, out, err = plan.run("place", 9, "--after-source", *flags, meta=offline)
    assert got == rc
    said = "#9's author can push" if offline else "#9's author, eve, cannot push here"
    assert (said in (err if rc else out)) is doubted
    if rc:
        assert "looser than lane 0's L2" in err and "--force" in err
        assert plan.path.read_bytes() == before and not plan.seen.exists()
    else:
        assert plan.lane(1)["issues"] == [10, 11, 9]
        logged = plan.doc["rationale"][-1]
        assert (said in logged) is doubted
        assert ("looser than lane 0's L2" in logged) is (levels == (2, 4))


@pytest.mark.parametrize(("levels", "rc"), [((2, 4), 1), ((4, 4), 0)])
def test_a_failed_author_lookup_fails_closed(plan, monkeypatch, levels, rc):
    def down(*_):
        raise tracks.tm.MetaError("gh exited 1:\nHTTP 403")

    set_levels(plan, *levels)
    plan.issues(i9={"body": "Refs #11"})
    facts = tracks.tm.from_file(plan.meta)
    monkeypatch.setattr(tracks.tm, "fetch", lambda *_: facts)
    monkeypatch.setattr(tracks.tm, "issue_author", down)
    got, out, err = plan.run("place", 9, "--after-source", meta=False)
    assert got == rc
    why = "#9's author could not be checked (gh exited 1: HTTP 403)"
    assert (f"refused: {why};" in err) if rc else (f"note={why}\n" in out)
    assert plan.doc["rationale"][-1].endswith(f"; {why}") is not bool(rc)


def test_an_operator_placement_does_not_ask_who_wrote_the_issue(plan):
    set_levels(plan, 2, 4)
    plan.issues(i9={"author_can_push": False})
    rc, out, _ = plan.run("place", 9, "--lane", 1)
    assert rc == 0 and "note=" not in out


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
    assert "the plan is written" in err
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
    monkeypatch.setattr(tracks.tm, "issue_author", lambda *_: ("golem", True))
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
