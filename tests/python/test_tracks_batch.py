"""Unit tests for plugins/workflow/scripts/tracks_batch.py (#1646).

Run through the CLI, so each case also covers the plan that was written.
`tracks.sh batch` itself is tested in test_tracks.py.
"""

from __future__ import annotations

import json

import pytest
from tracks_helpers import Plan, set_levels, tracks

tb = tracks.tb
tm = tracks.tm

AREA = {
    "labels": ["effort/small", "component/workflow"],
    "body": "Fix `scripts/tracks.py`.",
}


def small(body="Follow-up of #1", *labels):
    return {"labels": ["effort/trivial", *labels], "body": body}


@pytest.fixture
def plan(tmp_path, run_main):
    return Plan(tmp_path, run_main)


def values(out, key):
    return [x.partition("=")[2] for x in out.splitlines() if x.startswith(f"{key}=")]


def batches(plan, *flags):
    rc, out, err = plan.run("suggest-batches", *flags)
    assert rc == 0, err
    return values(out, "batch")


# --- which issues qualify ------------------------------------------------------


@pytest.mark.parametrize(
    ("facts", "expected"),
    [
        pytest.param({"i2": small(), "i4": small()}, ["#2, #4"], id="shared source"),
        pytest.param({"i2": small(), "i4": small("Refs #9")}, [], id="other source"),
        pytest.param({"i2": AREA, "i4": AREA}, ["#2, #4"], id="label and path"),
        pytest.param(
            {"i2": AREA, "i4": AREA | {"body": "Fix `tracks.py`."}},
            ["#2, #4"],
            id="a path named without its directory",
        ),
        pytest.param(
            {"i2": AREA, "i4": AREA | {"labels": ["effort/small"]}}, [], id="path only"
        ),
        pytest.param({"i2": AREA, "i4": AREA | {"body": ""}}, [], id="label only"),
        pytest.param(
            {"i2": small(), "i4": {"body": "Follow-up of #1", "labels": []}},
            [],
            id="no effort label",
        ),
        pytest.param(
            {"i2": small(), "i4": small("Follow-up of #1", "status/blocked")},
            [],
            id="held",
        ),
        pytest.param(
            {"i2": small(), "i4": small() | {"state": "closed"}}, [], id="closed"
        ),
    ],
)
def test_related_issues_are_batched(plan, facts, expected):
    plan.issues(**facts)
    assert batches(plan) == expected


@pytest.mark.parametrize("which", ["i2", "i4"], ids=["anchor", "member"])
@pytest.mark.parametrize(
    "label", ["effort/medium", "effort/large", "severity/high", "severity/critical"]
)
def test_large_and_severe_issues_are_never_batched(plan, which, label):
    facts = {"i2": small(), "i4": small()}
    # Beside effort/trivial: the smaller of two effort labels must not win.
    facts[which] = small("Follow-up of #1", label)
    plan.issues(**facts)
    assert batches(plan, "--max-weight", 99) == []
    facts[which] = small("Follow-up of #1", "severity/medium")
    plan.issues(**facts)
    assert batches(plan) == ["#2, #4"], "the control: the label is what decided"


@pytest.mark.parametrize(
    ("flags", "expected"),
    [
        ([], ["#2, #3, #4, #5"]),
        (["--max-weight", 4], ["#2, #3, #5", "#4, #6"]),
        (["--max-weight", 3], ["#2, #3"]),
        (["--max-weight", 99], ["#2, #3, #4, #5, #6"]),
        (["--max-weight", 1], []),
    ],
)
def test_the_cap_bounds_the_combined_weight(plan, flags, expected):
    source = "Follow-up of #1"
    two = {"labels": ["effort/small"], "body": source}
    plan.issues(i2=two, i3=small(), i4=two, i5=small(), i6=two)
    if flags == ["--max-weight", 3]:
        plan.issues(i2=two, i3=small(), i4=two, i5=two, i6=two)
    assert batches(plan, *flags) == expected


def test_three_small_issues_fit_the_default_cap_and_a_fourth_does_not(plan):
    two = {"labels": ["effort/small"], "body": "Follow-up of #1"}
    plan.issues(i2=two, i3=two, i4=two, i5=two)
    out = plan.run("suggest-batches")[1]
    assert values(out, "batch") == ["#2, #3, #4"]
    assert values(out, "weight") == ["6"]


def test_a_source_recorded_by_place_counts(plan):
    doc = plan.doc
    doc["lineage"] = {"2": 1, "4": 1}
    plan.write(doc)
    assert batches(plan) == ["#2, #4"]


# --- where it slots, and what stays out ----------------------------------------


@pytest.mark.parametrize(
    ("facts", "expected", "note"),
    [
        pytest.param(
            {"i4": small("Follow-up of #1. Depends on #3")},
            [],
            "#4 stays out of batch #2: #2 depends on #3",
            id="on work queued between",
        ),
        pytest.param(
            {"i4": small("Follow-up of #1. Depends on #11")},
            [],
            "in lane 1",
            id="on work in another lane",
        ),
        pytest.param(
            {"i4": small("Follow-up of #1. Depends on #1")},
            ["#2, #4"],
            None,
            id="on the lane's head",
        ),
        pytest.param(
            {"i4": small("Follow-up of #1. Depends on #2")},
            ["#2, #4"],
            None,
            id="on the anchor",
        ),
        pytest.param(
            {"i4": small("Follow-up of #1. Depends on #20")},
            [],
            None,
            id="on open work outside the plan",
        ),
        pytest.param(
            {
                "i4": small("Follow-up of #1. Depends on #20"),
                "i20": {"state": "closed"},
            },
            ["#2, #4"],
            None,
            id="on finished work outside the plan",
        ),
        pytest.param(
            {"i4": small("Follow-up of #1. Depends on #999")},
            [],
            None,
            id="on a number nobody knows",
        ),
    ],
)
def test_dependencies(plan, facts, expected, note):
    plan.issues(i2=small(), **facts)
    out = plan.run("suggest-batches")[1]
    assert values(out, "batch") == expected
    notes = values(out, "note")
    assert len(notes) == (1 if note else 0)
    if note:
        assert note in notes[0]


def test_an_issue_batched_later_has_no_stays_out_note(plan):
    """#5 depends on #3, so it cannot join #2; it can join #4."""
    five = small("Follow-up of #1. Depends on #3. `tracks.py`", "component/workflow")
    facts = {"i2": small(), "i3": small("Refs #8"), "i5": five}
    plan.issues(**facts)
    out = plan.run("suggest-batches")[1]
    assert "#5 stays out of batch #2" in out, "the control: #2 turns it away"
    plan.issues(**facts, i4=AREA)
    out = plan.run("suggest-batches")[1]
    assert values(out, "batch") == ["#4, #5"]
    assert values(out, "note") == []


def test_lanes_dispatched_work_and_policies_are_left_alone(plan):
    facts = {f"i{n}": small("Follow-up of #9") for n in (1, 2, 3, 11)}
    plan.issues(**facts)
    assert batches(plan) == ["#2, #3"], "not the head #1, nor #11 in lane 1"
    assert batches(plan, "--lane", 1) == []
    assert plan.run("suggest-batches", "--lane", 7)[0] == 1
    plan.run("policy", "add", "--on-drain", 1, "--from", 0, "--issues", 3)
    assert batches(plan) == []


def test_a_pending_lanes_head_can_anchor(plan):
    doc = plan.doc
    doc["tracks"][0]["dispatched"] = False
    plan.write(doc)
    plan.issues(i1=small("Refs #9"), i2=small("Refs #9"))
    assert batches(plan) == ["#1, #2"]


def test_a_batch_never_takes_in_another_batch(plan):
    plan.issues(**{f"i{n}": small() for n in (2, 3, 4, 5)})
    plan.run("batch", 2, 3)
    plan.run("batch", 4, 5)
    assert batches(plan) == []


def test_a_waiting_batch_grows_but_an_operators_medium_one_does_not(plan):
    plan.issues(i2=small(), i3=small("Refs #9"), i5=small())
    plan.run("batch", 2, 3)
    assert batches(plan) == ["#2, #3, #5"]
    plan.issues(i2=small(), i3={"labels": ["effort/medium"]}, i5=small())
    assert batches(plan, "--max-weight", 99) == []


# --- proposing and applying ----------------------------------------------------


def test_a_proposal_is_shown_then_applied(plan):
    set_levels(plan, 3, 4)
    plan.issues(i2=small(), i4=small(), i5=small())
    before = plan.path.read_bytes()
    out = plan.run("suggest-batches")[1]
    assert "batch=#2, #4, #5\nlane=0\nlevel=3\nweight=3\n" in out
    assert "reason=#4 shares source #1; #5 shares source #1\n" in out
    assert "result=proposed" in out
    assert plan.path.read_bytes() == before
    rc, out, _ = plan.apply("suggest-batches")
    assert rc == 0
    assert "result=applied" in out
    assert plan.doc["batches"] == {"2": [2, 4, 5]}
    assert plan.lane(0)["issues"] == [1, 2, 3, 6]
    line = plan.doc["rationale"][-1]
    assert "suggest-batches: #2 also resolves #4, #5 (#4 shares source #1" in line


def test_a_proposal_needs_no_approval_when_every_lane_is_l4(plan):
    set_levels(plan, 4, 4)
    plan.issues(i2=small(), i4=small())
    assert values(plan.run("suggest-batches")[1], "level") == ["4"]


def test_apply_refuses_a_changed_or_absent_proposal(plan):
    before = plan.path.read_bytes()
    assert plan.apply("suggest-batches")[0] == 1
    plan.issues(i2=small(), i4=small())
    shown = values(plan.run("suggest-batches")[1], "proposal")[0]
    plan.issues(i2=small(), i4=small(), i5=small())
    rc, _, err = plan.run("suggest-batches", "--apply", "--expect", shown)
    assert rc == 1
    assert "the proposal changed" in err
    assert plan.path.read_bytes() == before


@pytest.fixture
def posted(monkeypatch):
    found = []
    monkeypatch.setattr(
        tm.GitHub, "comment", lambda _, n, body: found.append((n, body))
    )
    return found


def comments(monkeypatch, *bodies):
    """The trusted comments on an issue, newest first."""

    def newest(_, number, wanted):
        return next((body for body in bodies if wanted(body)), None)

    monkeypatch.setattr(tm.GitHub, "trusted_comment", newest)


def test_apply_posts_a_scope_that_batch_scope_reads_back(plan, posted, monkeypatch):
    plan.issues(i2=small(), i4=small())
    shown = values(plan.run("suggest-batches")[1], "proposal")[0]
    out = plan.run("suggest-batches", "--apply", "--expect", shown, "--comment")[1]
    assert "comment=posted" in out
    ((number, body),) = posted
    assert number == 2
    plan.path.unlink()
    comments(monkeypatch, body)
    out = plan.run("batch-scope", 2, meta=False)[1]
    assert out == "anchor=2\nmembers=#2, #4\nsource=comment\n"


def test_every_comment_is_tried_and_each_failure_named(plan, monkeypatch):
    def broken(_, number, body):
        raise tm.MetaError(f"offline {number}")

    monkeypatch.setattr(tm.GitHub, "comment", broken)
    plan.issues(i2=small(), i3=small(), i5=small("Refs #9"), i6=small("Refs #9"))
    shown = values(plan.run("suggest-batches")[1], "proposal")[0]
    rc, _, err = plan.run("suggest-batches", "--apply", "--expect", shown, "--comment")
    assert rc == 4
    assert "tracks.sh batch 2 3 --comment" in err
    assert "tracks.sh batch 5 6 --comment" in err
    assert plan.doc["batches"] == {"2": [2, 3], "5": [5, 6]}


def test_comment_needs_apply(plan):
    assert plan.run("suggest-batches", "--comment")[0] == 2


# --- a follow-up placed mid-run ------------------------------------------------


@pytest.fixture
def waiting(plan):
    """#2 and #3 wait in lane 0 as one batch from #1; #9 is a new follow-up."""
    plan.issues(i2=small(), i3=small(), i9=small())
    plan.run("batch", 2, 3)
    set_levels(plan, 4, 4)
    return plan


def test_a_follow_up_joins_a_waiting_batch_at_l4(waiting, posted):
    rc, out, _ = waiting.run("place", 9, "--after-source", "--comment")
    assert rc == 0
    assert "result=placed\nissue=9\nlane=0\nbatch=#2, #3, #9\n" in out
    assert waiting.doc["batches"] == {"2": [2, 3, 9]}
    assert waiting.lane(0)["issues"] == [1, 2, 4, 5, 6]
    assert waiting.doc["lineage"] == {"9": 1}
    assert waiting.seen.read_text() == "9\n"
    assert "joined batch #2" in waiting.doc["rationale"][-1]
    assert [n for n, _ in posted] == [2]
    assert tracks.tr.read_log(waiting.doc).placed.keys() == {9}, "report still dates it"


@pytest.mark.parametrize(
    "levels", [(1, 1), (2, 2), (3, 3), (4, 3)], ids=["L1", "L2", "L3", "looser L4"]
)
def test_the_operator_is_asked_unless_every_lane_is_l4(waiting, posted, levels):
    """Issue text picks the lane, so an L4 lane beside an L3 one is no approval."""
    set_levels(waiting, *levels)
    out = waiting.run("place", 9, "--after-source", "--comment")[1]
    assert "it fits batch #2" in out
    assert "once approved, run `tracks.sh batch 2 9 --comment`" in out
    assert waiting.doc["batches"] == {"2": [2, 3]}
    assert 9 in waiting.lane(0)["issues"]
    assert posted == []
    proposal = waiting.run("suggest-batches")[1]
    assert values(proposal, "batch") == ["#2, #3, #9"]
    assert values(proposal, "level") == [str(min(levels))], "it asks as well"
    assert waiting.run("batch", 2, 9)[0] == 0, "the printed command works"


@pytest.mark.parametrize(
    "facts",
    [
        {"i9": small("Follow-up of #1", "severity/high")},
        {"i9": {"labels": ["effort/medium"], "body": "Follow-up of #1"}},
        {"i9": small("Follow-up of #1. Depends on #4")},
        {"i2": {"labels": ["effort/medium"], "body": "Follow-up of #1"}},
    ],
    ids=["severe", "medium", "dependency", "operator's batch"],
)
def test_a_follow_up_that_does_not_qualify_is_only_placed(waiting, facts):
    waiting.issues(**({"i2": small(), "i3": small(), "i9": small()} | facts))
    out = waiting.run("place", 9, "--after-source")[1]
    assert "position=" in out
    assert waiting.doc["batches"] == {"2": [2, 3]}


@pytest.mark.parametrize(("effort", "joins"), [("trivial", True), ("small", False)])
def test_a_follow_up_joins_only_up_to_the_cap(waiting, effort, joins):
    two = {"labels": ["effort/small"], "body": "Follow-up of #1"}
    waiting.issues(i2=two, i3=two, i4=small(), i9=two)
    waiting.run("batch", 2, 4)
    waiting.issues(
        i2=two, i3=two, i4=small(), i9=two | {"labels": [f"effort/{effort}"]}
    )
    waiting.run("place", 9, "--after-source")
    assert waiting.doc["batches"] == {"2": [2, 3, 4] + ([9] if joins else [])}


def test_joining_without_a_comment_says_the_scope_is_out_of_date(waiting):
    out = waiting.run("place", 9, "--after-source")[1]
    assert "note=a scope comment on #2 is out of date; run `tracks.sh batch 2" in out


def test_a_follow_up_does_not_join_a_batch_queued_behind_it(plan):
    """#9 belongs right after #1; joining #4 would run it after #2 and #3."""
    set_levels(plan, 4, 4)
    plan.issues(i4=AREA, i5=AREA, i9=AREA | {"body": "Follow-up of #1. `tracks.py`"})
    plan.run("batch", 4, 5)
    assert "position=1\n" in plan.run("place", 9, "--after-source")[1]
    assert plan.doc["batches"] == {"4": [4, 5]}
    plan.run("place", 9, "--after", 4)
    assert batches(plan) == ["#4, #5, #9"], "the control: they are related"


def test_a_closed_member_does_not_stop_a_batch_growing(waiting):
    waiting.issues(i2=small(), i3=small() | {"state": "closed"}, i9=small())
    waiting.run("place", 9, "--after-source")
    assert waiting.doc["batches"] == {"2": [2, 3, 9]}


def test_a_batch_whose_anchor_closed_does_not_grow(waiting):
    waiting.issues(i2=small() | {"state": "closed"}, i3=small(), i9=small())
    waiting.run("place", 9, "--after-source")
    assert waiting.doc["batches"] == {"2": [2, 3]}


@pytest.mark.parametrize(
    "first",
    [{"labels": ["effort/medium"]}, {"labels": ["effort/small"], "body": "Refs #8"}],
    ids=["cannot grow", "not related"],
)
def test_a_follow_up_tries_every_waiting_batch(plan, first):
    set_levels(plan, 4, 4)
    plan.issues(i2=first, i3=small("Refs #8"), i4=small(), i5=small(), i9=small())
    plan.run("batch", 2, 3)
    plan.run("batch", 4, 5)
    plan.run("place", 9, "--after-source")
    assert plan.doc["batches"] == {"2": [2, 3], "4": [4, 5, 9]}


def test_a_dispatched_batch_takes_no_more(waiting):
    waiting.run("advance", 0, 2)
    waiting.run("place", 9, "--after-source")
    assert waiting.doc["batches"] == {"2": [2, 3]}


def test_an_operators_place_never_joins(waiting):
    waiting.run("place", 9, "--after", 3)
    assert waiting.doc["batches"] == {"2": [2, 3]}


# --- a member taken out again --------------------------------------------------


@pytest.mark.parametrize("where", [("--lane", 1), ("--after", 2)])
def test_place_takes_a_member_out_of_its_batch(waiting, posted, where):
    rc, out, err = waiting.run("place", 3, *where, "--comment")
    assert rc == 0, err
    assert "result=moved\nissue=3\n" in out
    assert "note=" not in out
    assert "batches" not in waiting.doc or waiting.doc["batches"] == {}
    lane = waiting.lane(1 if where[0] == "--lane" else 0)["issues"]
    assert lane == ([10, 11, 3] if where[0] == "--lane" else [1, 2, 3, 4, 5, 6])
    assert waiting.doc["rationale"][-1].endswith("left batch #2")
    ((number, body),) = posted
    assert number == 2
    assert tb.marked(body, 2) == [2]


def test_the_rest_of_the_batch_stays(waiting):
    waiting.run("batch", 2, 4)
    out = waiting.run("place", 3, "--lane", 1)[1]
    assert waiting.doc["batches"] == {"2": [2, 4]}
    assert "a scope comment on #2 is out of date; run `tracks.sh batch 2" in out


def test_a_member_left_open_by_a_dispatched_batch_is_queued_again(waiting):
    waiting.run("advance", 0, 2)
    rc, out, _ = waiting.run("place", 3, "--after", 2)
    assert rc == 0
    assert "note=batch #2 was dispatched; check that its golem dropped it" in out
    assert waiting.lane(0)["issues"] == [1, 2, 3, 4, 5, 6]


def test_a_closed_member_is_not_queued_again(waiting):
    waiting.issues(i3={"state": "closed"})
    assert waiting.run("place", 3, "--lane", 1)[0] == 1
    assert waiting.doc["batches"] == {"2": [2, 3]}


def test_batch_alone_posts_the_scope_again(waiting, posted):
    before = waiting.path.read_bytes()
    assert waiting.run("batch", 2)[0] == 2, "nothing to do without --comment"
    rc, out, _ = waiting.run("batch", 2, "--comment")
    assert rc == 0
    assert "result=unchanged" in out
    assert [n for n, _ in posted] == [2]
    assert waiting.path.read_bytes() == before


def test_dependencies_outside_the_plan_are_fetched(waiting, monkeypatch):
    raw = json.loads(waiting.meta.read_text())["issues"]
    raw["9"]["body"] += ". Depends on #20"
    asked = []

    def issue(n):
        return tm.make_issue(n, "open", raw[str(n)]["labels"], raw[str(n)]["body"])

    def fetch(_, numbers, heads):
        return tm.Meta(issues={n: issue(n) for n in numbers | heads})

    def fetch_sources(_, numbers):
        asked.append(numbers)
        return {20: tm.make_issue(20, "closed", [], "")}

    monkeypatch.setattr(tm, "fetch", fetch)
    monkeypatch.setattr(tm, "fetch_sources", fetch_sources)
    monkeypatch.setattr(tm, "issue_author", lambda *_: ("golem", True))
    waiting.run("place", 9, "--after-source", meta=False)
    assert asked == [{20}]
    assert waiting.doc["batches"] == {"2": [2, 3, 9]}


def test_suggest_batches_fetches_dependencies_outside_the_plan(plan, monkeypatch):
    asked = []

    def fetch(_, numbers, heads):
        bodies = {2: "Follow-up of #1", 4: "Follow-up of #1. Depends on #20"}
        labels = ["effort/trivial"]
        found = {n: bodies.get(n, "") for n in numbers | heads}
        return tm.Meta(
            issues={n: tm.make_issue(n, "open", labels, b) for n, b in found.items()}
        )

    def fetch_sources(_, numbers):
        asked.append(numbers)
        return {20: tm.make_issue(20, "closed", [], "")}

    monkeypatch.setattr(tm, "fetch", fetch)
    monkeypatch.setattr(tm, "fetch_sources", fetch_sources)
    rc, out, err = plan.run("suggest-batches", meta=False)
    assert rc == 0, err
    assert asked == [{20}]
    assert values(out, "batch") == ["#2, #4"]


# #1657: the author check covers the lane, not the batch waiting in it.
@pytest.mark.parametrize(("levels", "rc"), [((4, 4), 0), ((4, 2), 1)])
def test_an_untrusted_author_joins_a_batch_only_where_the_lane_allows(
    waiting, levels, rc
):
    set_levels(waiting, *levels)
    stranger = small() | {"author_can_push": False}
    waiting.issues(i2=small(), i3=small(), i9=stranger)
    before = waiting.path.read_bytes()
    got, out, err = waiting.run("place", 9, "--after-source")
    assert got == rc, err
    assert "#9's author can push" in (err if rc else out)
    if rc:
        assert waiting.path.read_bytes() == before
    else:
        assert waiting.doc["batches"] == {"2": [2, 3, 9]}


def test_a_failed_followup_seen_names_the_comment_that_was_not_posted(waiting, posted):
    waiting.seen.unlink(missing_ok=True)
    waiting.seen.mkdir()
    rc, _, err = waiting.run("place", 9, "--after-source", "--comment")
    assert rc == 3
    assert "run `tracks.sh batch 2 --comment`" in err
    assert waiting.doc["batches"] == {"2": [2, 3, 9]}
    rc, _, err = waiting.run("place", 3, "--lane", 1)
    assert rc == 3
    assert ".followup-seen was not updated" in err
    assert "scope comment was not posted" not in err, "none was asked for"


# --- scope ---------------------------------------------------------------------


@pytest.mark.parametrize(
    ("issue", "out"),
    [
        (2, "anchor=2\nmembers=#2, #3\nsource=plan\n"),
        (3, "anchor=2\nmembers=#2, #3\nsource=plan\n"),
        (4, "anchor=4\nmembers=#4\nsource=plan\n"),
        (25, "anchor=25\nmembers=#25\nsource=none\n"),
    ],
)
def test_scope_from_the_plan(waiting, issue, out):
    assert waiting.run("batch-scope", issue)[1] == out


@pytest.mark.parametrize(
    ("bodies", "members"),
    [
        (["<!-- tracks-batch: 25 26 -->\r\ntext"], "#25, #26"),
        (["<!-- tracks-batch: 25 27 -->", "<!-- tracks-batch: 25 26 -->"], "#25, #27"),
        (["<!-- tracks-batch: 26 25 -->"], "#25"),
        (["as in `<!-- tracks-batch: 25 26 -->`"], "#25"),
        (["<!-- tracks-batch: 25 x -->"], "#25"),
        (
            ["`<!-- tracks-batch: 25 27 -->`", "<!-- tracks-batch: 25 26 -->"],
            "#25, #26",
        ),
        (["<!-- tracks-batch: 25 -->", "<!-- tracks-batch: 25 26 -->"], "#25"),
        (["The body says:\n```\n<!-- tracks-batch: 25 26 -->\n```"], "#25"),
        ([], "#25"),
    ],
    ids=[
        "marker",
        "newest wins",
        "another anchor",
        "quoted",
        "malformed",
        "a quote does not hide an older marker",
        "a batch since emptied",
        "quoted in a code block",
        "none",
    ],
)
def test_scope_from_a_comment(waiting, monkeypatch, bodies, members):
    comments(monkeypatch, *bodies)
    out = waiting.run("batch-scope", 25, meta=False)[1]
    assert values(out, "members") == [members]


def test_a_broken_plan_or_answer_is_not_read_as_no_batch(waiting, monkeypatch):
    monkeypatch.setattr(tm, "run", lambda *_: '{"data": {"repository": {}}}')
    assert waiting.run("batch-scope", 25, meta=False)[0] == 4
    waiting.path.write_text("{ nope")
    assert waiting.run("batch-scope", 2)[0] == 3


# --- did every member close? ---------------------------------------------------


def test_check_closed_names_each_open_member(waiting):
    waiting.issues(i2={"state": "closed"})
    rc, out, _ = waiting.run("check-closed", 2)
    assert (rc, out) == (1, "closed=#2\nopen=#3\nresult=open\n")
    waiting.issues(i2={"state": "closed"}, i3={"state": "closed"})
    rc, out, _ = waiting.run("check-closed", 2)
    assert (rc, out) == (0, "closed=#2, #3\nopen=none\nresult=closed\n")


def test_check_closed_takes_a_list_without_a_plan(waiting):
    waiting.path.unlink()
    waiting.issues(i7={"state": "closed"})
    assert values(waiting.run("check-closed", 7, 8)[1], "open") == ["#8"]


def test_check_closed_cannot_answer_when_the_forge_fails(waiting, monkeypatch):
    def down(*_):
        raise tm.MetaError("offline")

    monkeypatch.setattr(tm, "fetch", down)
    rc, out, err = waiting.run("check-closed", 2, meta=False)
    assert rc == 4
    assert out == ""
    assert "offline" in err


@pytest.mark.parametrize(("wait", "rc", "slept"), [(0, 1, 0), (5, 1, 1), (60, 0, 3)])
def test_check_closed_waits_for_the_forge(waiting, monkeypatch, wait, rc, slept):
    clock = [0.0]
    naps = []

    def sleep(seconds):
        naps.append(seconds)
        clock[0] += seconds
        if len(naps) == 3:
            waiting.issues(i2={"state": "closed"}, i3={"state": "closed"})

    monkeypatch.setattr(tb.time, "monotonic", lambda: clock[0])
    monkeypatch.setattr(tb.time, "sleep", sleep)
    waiting.issues(i2={"state": "closed"})
    assert waiting.run("check-closed", 2, "--wait", wait)[0] == rc
    assert len(naps) == slept


def test_leaving_a_batch_names_what_it_left_open(waiting):
    out = waiting.run("advance", 0, 2)[1]
    assert "note=" not in out, "#1 is no batch"
    waiting.issues(i2={"state": "closed"})
    out = waiting.run("advance", 0, 4)[1]
    assert "note=batch #2 left #3 open so far" in out
    assert "confirm with `tracks.sh check-closed 2 3 --wait 60`" in out
    assert waiting.lane(0)["head"] == 4


def test_leaving_a_batch_that_closed_says_nothing(waiting):
    waiting.run("advance", 0, 2)
    waiting.issues(i2={"state": "closed"}, i3={"state": "closed"})
    rc, out, _ = waiting.run("advance", 0, 4)
    assert rc == 0
    assert "note=" not in out


@pytest.mark.parametrize("flags", [(2,), (4, "--force")], ids=["dispatch", "skip"])
def test_a_batch_that_never_ran_is_not_reported_as_left_open(waiting, flags):
    doc = waiting.doc
    doc["tracks"][0] |= {"issues": [2, 4, 5, 6], "head": 2, "dispatched": False}
    waiting.write(doc)
    rc, out, _ = waiting.run("advance", 0, *flags)
    assert rc == 0
    assert "note=" not in out


def test_a_forge_failure_does_not_stop_the_lane(waiting, monkeypatch):
    waiting.run("advance", 0, 2)

    def down(*_):
        raise tm.MetaError("offline")

    monkeypatch.setattr(tm, "fetch", down)
    rc, out, _ = waiting.run("advance", 0, 4, meta=False)
    assert rc == 0
    assert "could not check that batch #2 closed every member: offline" in out
