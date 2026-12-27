"""Unit tests for plugins/workflow/scripts/lane_watch.py (#1777)."""

from __future__ import annotations

import json

import pytest
from lane_helpers import (
    BEFORE,
    LATER,
    START,
    Done,
    FakeForge,
    lw,
    make_env,
    pull,
    write_plan,
)


class Golems:
    """The live sessions, their owners, and what a handoff check answers."""

    def __init__(self, env):
        self.me = "me"
        self.live = {1: "me"}
        self.cached = {}
        self.handoff = "state=due\nreason=x\n"
        self.broken = set()
        env.answers["golem-owner.sh"] = self.owner
        env.answers["golem-handoff-relaunch.sh"] = self.check_handoff

    def check_handoff(self, *_):
        return self.handoff if isinstance(self.handoff, Done) else Done(0, self.handoff)

    def owner(self, command, issue="", *_):
        if command in self.broken:
            return Done(2, "", "no repo root")
        if command == "self":
            return Done(0, f"{self.me}\n")
        if command == "of":
            return Done(0, self.cached.get(int(issue), "me") + "\n")
        rows = [f"golem-{n}\t{owner}\n" for n, owner in self.live.items()]
        return Done(0, "".join(rows))


@pytest.fixture
def env(tmp_path, monkeypatch):
    monkeypatch.setenv("CLAUDE_PROJECTS_DIR", str(tmp_path / "projects"))
    env = make_env(tmp_path)
    write_plan(env, {"lane": 0, "issues": [1, 2], "head": 1})
    say(env, 1, "Working on it.")
    say(env, 5, "Working on it.")
    return env


@pytest.fixture
def golems(env):
    return Golems(env)


@pytest.fixture
def forge():
    return FakeForge()


@pytest.fixture
def poll(env, golems, forge, capsys):
    """Each call is a new process: only the state file carries over."""

    def call(once=True):
        if once:
            code = lw.watch(env, forge, 1, True)
        else:
            state, _ = lw.State.load(env.status_dir / "run-watch.json")
            look = lw.Poll(env, forge, state, lw.PATIENCE)
            look.run()
            state.save()
            code = 0
        return code, capsys.readouterr().out.splitlines()

    return call


def say(env, issue, text, key="m1"):
    folder = lw.la.transcripts_dir(env.worktree(issue))
    folder.mkdir(parents=True, exist_ok=True)
    block = {"type": "text", "text": text}
    message = {"id": key, "stop_reason": "end_turn", "content": [block]}
    record = {"type": "assistant", "message": message}
    (folder / "s.jsonl").write_text(json.dumps(record) + "\n")


def light(*args, **fields):
    node = pull(*args, **fields)
    del node["commits"]
    return node


def mark_handoff(env, at=START, measured=None):
    folder = env.worktree(1) / ".claude/memory/tmp"
    folder.mkdir(parents=True, exist_ok=True)
    marker = {"at": at, "r_measured": measured}
    state = {"checkpoint": {"handoff_marker": marker}}
    (folder / "next-issue-1.json").write_text(json.dumps(state))


def test_a_quiet_run_says_nothing(poll):
    assert poll() == (0, [])


def test_a_restart_repeats_nothing(env, golems, forge, poll):
    write_plan(
        env,
        {"lane": 0, "issues": [1, 2], "head": 1},
        {"lane": 1, "issues": [3], "head": 3},
        {"lane": 2, "issues": [4], "head": 4},
    )
    forge.pulls = {1: [light(40)], 3: [light(41, "CLOSED")]}
    forge.issues_new = [{"number": 9, "title": "new", "createdAt": LATER}]
    say(env, 1, "Merge it?")
    mark_handoff(env)
    code, lines = poll()
    assert code == 0
    assert lines == [
        "event=merged golem=golem-1 lane=0 pr=40",
        "event=closed golem=golem-3 lane=1 pr=41",
        "event=gone golem=golem-3 lane=1",
        "event=gone golem=golem-4 lane=2",
        'event=new-issue issue=9 title="new"',
        "event=handoff golem=golem-1 state=due",
        'event=asking golem=golem-1 text="Merge it?"',
    ]
    assert poll() == (0, [])


def test_a_merge_from_before_the_dispatch_is_not_this_golems(env, forge, poll):
    forge.pulls = {1: [light(40, ended=BEFORE)]}
    assert poll() == (0, [])
    forge.pulls = {1: [light(40, ended=LATER)]}
    advanced = "2026-12-01T13:00:00Z tracks.sh advance: lane 0 head -> #1"
    log = [f"{START} tracks.sh init: 1", advanced]
    write_plan(env, {"lane": 0, "issues": [1, 2], "head": 1}, rationale=log)
    assert poll() == (0, []), "merged before the lane moved to it"


@pytest.mark.parametrize(
    ("cache", "told"),
    [
        ({"started": "2026-12-01T11:00:00Z"}, True),
        ({"started": "2026-12-01T12:30:00Z"}, False),
        ({"started": BEFORE}, False),  # from an earlier run
        ({"started": "soon"}, False),
        ({}, False),
        ([], False),
    ],
)
def test_a_merge_between_the_launch_and_a_late_advance(env, forge, poll, cache, told):
    forge.pulls = {1: [light(40, ended=LATER)]}
    advanced = "2026-12-01T13:00:00Z tracks.sh advance: lane 0 head -> #1"
    log = [f"{START} tracks.sh init: 1", advanced]
    write_plan(env, {"lane": 0, "issues": [1, 2], "head": 1}, rationale=log)
    (env.status_dir / "golem-1.json").write_text(json.dumps(cache))
    assert [line.split()[0] for line in poll()[1]] == ["event=merged"] * told


def test_a_lane_that_was_never_dispatched_is_not_watched(env, golems, poll):
    golems.live = {}
    write_plan(env, {"lane": 0, "issues": [1], "head": 1, "dispatched": False})
    assert poll() == (0, [])


def test_a_merged_head_without_a_session_is_not_gone(golems, forge, poll):
    golems.live = {}
    forge.pulls = {1: [light(40)]}
    assert poll()[1] == ["event=merged golem=golem-1 lane=0 pr=40"]


def test_gone_is_said_again_only_after_the_golem_was_back(golems, poll):
    golems.live = {}
    assert poll()[1] == ["event=gone golem=golem-1 lane=0"]
    # A failed read is not "back".
    golems.broken = {"list"}
    poll()
    golems.broken = set()
    assert "event=gone golem=golem-1 lane=0" not in poll()[1]
    golems.live = {1: "me"}
    poll()
    golems.live = {}
    assert poll()[1] == ["event=gone golem=golem-1 lane=0"]


def test_an_unread_forge_never_says_gone(golems, forge, poll):
    golems.live = {}
    forge.error = "no network"
    code, lines = poll()
    assert code == 3
    assert [line.split()[1] for line in lines] == ["source=forge", "source=issues"]


def test_another_orchestrators_golems_are_not_reported(env, golems, forge, poll):
    golems.live = {1: "other", 5: "other"}
    forge.pulls = {1: [light(40)]}
    say(env, 1, "Merge it?")
    say(env, 5, "Merge it?")
    assert poll() == (0, [])
    golems.live = {}
    golems.cached = {1: "other"}
    assert poll() == (0, []), "nor is one whose session ended"
    golems.live = {5: "unknown"}
    assert poll()[1] == ['event=asking golem=golem-5 text="Merge it?"']


def test_a_human_sees_every_golem(env, golems, poll):
    golems.me = ""
    golems.live = {1: "a", 5: "b"}
    say(env, 5, "Merge it?")
    assert poll()[1] == ['event=asking golem=golem-5 text="Merge it?"']


def test_a_second_question_is_a_new_event(env, poll):
    say(env, 1, "Merge it?", key="m1")
    assert len(poll()[1]) == 1
    say(env, 1, "Merge it?", key="m2")
    assert len(poll()[1]) == 1


def test_a_handoff_is_reported_per_marker(env, golems, poll):
    mark_handoff(env)
    assert poll()[1] == ["event=handoff golem=golem-1 state=due"]
    mark_handoff(env, measured=6)
    assert poll()[1] == []
    mark_handoff(env, at=LATER)
    golems.handoff = "state=not-due\nreason=working\n"
    assert poll()[1] == []
    golems.handoff = "state=resume-due\nreason=x\n"
    assert poll()[1] == ["event=handoff golem=golem-1 state=resume-due"]


@pytest.mark.parametrize(
    ("answer", "why"),
    [
        ("state=unknown\nreason=pane unreadable\n", "pane unreadable"),
        (Done(2, "", "boom"), "boom"),
        (Done(1, "state=due\n"), "exit 1"),
        ("", "no output"),
    ],
)
def test_a_handoff_that_cannot_be_read_is_unknown(env, golems, poll, answer, why):
    mark_handoff(env)
    golems.handoff = answer
    code, lines = poll()
    assert (code, len(lines)) == (3, 1)
    assert "event=unknown source=handoff:golem-1" in lines[0] and why in lines[0]


def test_a_failure_is_forgotten_once_its_source_no_longer_applies(golems, poll):
    golems.live, golems.broken = {}, {"of"}
    assert "source=owner:1" in poll()[1][0]
    golems.live = {1: "me"}
    assert poll() == (0, []), "with a session its owner is not looked up"
    golems.live = {}
    lines = poll(once=False)[1]
    assert not any("owner:1" in line for line in lines), "one new failure is a blip"
    assert "source=owner:1" in poll(once=False)[1][0], "the second is told again"


@pytest.mark.parametrize(
    "state",
    ["{}", '{"checkpoint": {}}', '{"checkpoint": {"handoff_marker": null}}'],
)
def test_a_golem_without_a_handoff_is_quiet(env, poll, state):
    mark_handoff(env)
    path = env.worktree(1) / ".claude/memory/tmp/next-issue-1.json"
    path.write_text(state)
    assert poll() == (0, [])
    assert not [call for call in env.calls if call[0] == "golem-handoff-relaunch.sh"]


@pytest.mark.parametrize("state", ['{"checkpoint": "text"}', "[1]", "7", "{"])
def test_a_malformed_golem_state_is_unknown_and_ends_nothing(env, golems, poll, state):
    mark_handoff(env)
    path = env.worktree(1) / ".claude/memory/tmp/next-issue-1.json"
    path.write_text(state)
    golems.live[5] = "me"
    say(env, 5, "Merge it?")
    code, lines = poll()
    assert (code, len(lines)) == (3, 2)
    assert "event=unknown source=handoff:golem-1" in lines[0]
    assert "golem-5" in lines[1], "the other golems are still read"


def test_an_unread_owner_hides_nothing(golems, poll):
    golems.live = {}
    golems.broken = {"of"}
    code, lines = poll()
    assert code == 3
    assert "event=unknown source=owner:1" in lines[0]
    assert lines[1:] == ["event=gone golem=golem-1 lane=0"]


def test_an_unread_self_reads_no_golem(env, golems, poll):
    golems.broken = {"self"}
    say(env, 1, "Merge it?")
    code, lines = poll()
    assert (code, len(lines)) == (3, 1)
    assert "event=unknown source=sessions" in lines[0]


def test_only_issues_the_plan_does_not_know_are_new(env, forge, poll):
    lane = {"lane": 0, "issues": [1, 2], "head": 1}
    write_plan(env, lane, batches={"2": [2, 6]})
    (env.status_dir / ".followup-seen").write_text("7\n")
    row = {"title": "t", "createdAt": LATER}
    forge.issues_new = [row | {"number": n} for n in (9, 7, 6, 2)]
    assert poll()[1] == ['event=new-issue issue=9 title="t"']


def test_an_unread_followup_list_is_unknown_and_hides_no_issue(env, forge, poll):
    (env.status_dir / ".followup-seen").mkdir()
    forge.issues_new = [{"number": 9, "title": "t", "createdAt": LATER}]
    code, lines = poll()
    assert code == 3
    assert "event=unknown source=followup-seen" in lines[0]
    assert lines[1:] == ['event=new-issue issue=9 title="t"']


def test_a_title_cannot_forge_a_line_or_reach_the_terminal(forge, poll):
    title = 'x"\nevent=merged golem=golem-2\x1b[2J\u202e' + "y" * 500
    forge.issues_new = [{"number": 9, "title": title, "createdAt": LATER}]
    (line,) = poll()[1]
    assert line.isascii() and line.isprintable()
    assert line.startswith('event=new-issue issue=9 title="x\\" event=merged')
    assert len(line) < 400


def test_a_blip_is_quiet_and_a_failure_is_told_once(forge, poll):
    forge.error = "no network"
    assert poll(once=False)[1] == []
    forge.error = None
    assert poll(once=False)[1] == [], "one bad read is not worth a line"
    forge.error = "no network"
    poll(once=False)
    lines = poll(once=False)[1]
    assert [line.split()[:2] for line in lines] == [
        ["event=unknown", "source=forge"],
        ["event=unknown", "source=issues"],
    ]
    assert 'reason="no network"' in lines[0]
    assert poll(once=False)[1] == []
    forge.error = None
    assert poll(once=False)[1] == [
        "event=recovered source=forge",
        "event=recovered source=issues",
    ]


def test_a_broken_plan_is_unknown_and_golems_are_still_read(env, poll):
    look_at = env.status_dir / "tracks.json"
    poll()
    look_at.write_text("{ nope")
    say(env, 1, "Merge it?")
    poll(once=False)
    lines = poll(once=False)[1]
    assert lines[0].startswith("event=unknown source=plan")
    state = json.loads((env.status_dir / "run-watch.json").read_text())
    assert state["reported"]["asking:1"] == "m1"


def test_a_golem_without_a_transcript_is_unknown(golems, poll):
    golems.live = {1: "me", 6: "me"}
    code, (line,) = poll()
    assert code == 3 and "source=transcript:golem-6" in line


def test_an_unreadable_transcript_is_unknown(poll, monkeypatch):
    # Not by chmod: root reads everything.
    monkeypatch.setattr(lw.os, "access", lambda *_: False)
    code, (line,) = poll()
    assert code == 3
    assert "source=transcript:golem-1" in line and "cannot read" in line


def test_a_plan_without_a_start_counts_from_the_first_watch(env, forge, poll):
    write_plan(env, {"lane": 0, "issues": [1, 2], "head": 1}, rationale=[])
    forge.issues_new = [{"number": 9, "title": "old", "createdAt": LATER}]
    forge.pulls = {1: [light(40)]}
    assert poll() == (0, []), "both are older than this watch"
    later = "2100-01-01T00:00:00Z"
    forge.issues_new = [{"number": 10, "title": "new", "createdAt": later}]
    forge.pulls = {1: [light(40, ended=later)]}
    assert [line.split()[0] for line in poll()[1]] == [
        "event=merged",
        "event=new-issue",
    ]


def test_no_plan_at_the_start_is_an_error(env, golems, forge):
    (env.status_dir / "tracks.json").unlink()
    with pytest.raises(lw.ts.StoreError, match="no plan"):
        lw.watch(env, forge, 1, True)


@pytest.mark.parametrize(
    "text",
    [
        "{ nope",
        "[]",
        '{"version": 9}',
        '{"version": 1, "since": "x", "reported": {}, "failing": {}}',
        '{"version": 1, "since": null, "reported": [], "failing": {}}',
    ],
)
def test_a_damaged_state_file_is_said_and_replaced(env, poll, text):
    path = env.status_dir / "run-watch.json"
    path.write_text(text)
    (line,) = poll()[1]
    assert line.startswith("event=unknown source=state")
    assert json.loads(path.read_text())["version"] == lw.STATE_VERSION
    assert poll()[1] == []


def test_a_state_that_cannot_be_saved_ends_the_watch(env, golems, forge, monkeypatch):
    def fail(*_):
        raise PermissionError(13, "denied")

    monkeypatch.setattr(lw, "write_atomic", fail)
    with pytest.raises(lw.LaneError, match="cannot write"):
        lw.watch(env, forge, 1, True)


def test_two_watches_cannot_run_at_once(env, golems, forge):
    with env.lock("lane-watch"):
        with pytest.raises(lw.LaneError, match="another lane-watch"):
            lw.watch(env, forge, 1, True)


def test_the_loop_waits_between_polls(monkeypatch):
    waits = []
    monkeypatch.setattr(lw.time, "sleep", waits.append)
    ticks = lw._ticks(30, once=False)
    for _ in range(3):
        next(ticks)
    assert waits == [30, 30]
    assert len(list(lw._ticks(30, once=True))) == 1


def test_a_running_watch_tells_the_second_failure_and_saves_each_poll(
    env, golems, forge, monkeypatch, capsys
):
    forge.pulls = {1: [light(40)]}
    seen = []

    def between_polls(_):
        saved = json.loads((env.status_dir / "run-watch.json").read_text())
        seen.append((capsys.readouterr().out.splitlines(), saved["reported"]))
        forge.error = "gh exited 1: no network"
        if len(seen) == 3:
            raise KeyboardInterrupt

    monkeypatch.setattr(lw.time, "sleep", between_polls)
    with pytest.raises(KeyboardInterrupt):
        lw.watch(env, forge, 1, False)
    (first, saved), (second, _), (third, _) = seen
    assert first == ["event=merged golem=golem-1 lane=0 pr=40"]
    assert saved == {"pull:1": "merged 40"}
    assert second == [], "one failure is a blip"
    assert [line.split()[1] for line in third] == ["source=forge", "source=issues"]
