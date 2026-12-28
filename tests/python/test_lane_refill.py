"""Unit tests for plugins/workflow/scripts/lane_refill.py (#1777)."""

from __future__ import annotations

import json

import pytest
from conftest import REPO_ROOT
from lane_helpers import (
    START,
    Done,
    FakeForge,
    add_worktree,
    closed,
    contexts,
    git,
    lc,
    lr,
    make_env,
    pull,
    run,
    ts,
    write_plan,
)

STEPS = ["worktree-new.sh", "golem-launch.sh", "tracks.sh"]
SCHEMA = REPO_ROOT / "plugins/workflow/skills/orchestrate/schemas"


class Host:
    """Sibling scripts that keep just enough state to be re-run."""

    def __init__(self, env):
        self.env = env
        self.me = "me"
        self.live = {}
        self.owners = {}
        self.fail = {}  # script name -> Done
        self.dies = False
        env.answers.update(
            {
                "golem-owner.sh": self.owner,
                "autonomy-resolve.sh": self.level,
                "worktree-new.sh": self.step("worktree-new.sh"),
                "golem-launch.sh": self.step("golem-launch.sh"),
                "tracks.sh": self.tracks,
            }
        )

    def owner(self, command, issue="", *_):
        if command == "self":
            return self.fail.get("self") or Done(0, f"{self.me}\n")
        if command == "list":
            rows = [f"golem-{n}\t{o}\n" for n, o in self.live.items()]
            return self.fail.get("list") or Done(0, "".join(rows))
        mine = self.owners.get(int(issue), "me") == "me"
        refused = Done(4, "", f"REFUSED lane-refill on golem-{issue} — owner: other")
        return self.fail.get("require") or (Done(0) if mine else refused)

    def level(self, _command, _flag, level, _severity, severity):
        capped = min(int(level), 3) if severity == "critical" else int(level)
        return self.fail.get("level") or Done(0, f"autonomy_level={capped}\n")

    def step(self, name):
        def answer(*args):
            if name in self.fail:
                return self.fail[name]
            if name == "golem-launch.sh" and not self.dies:
                self.live[int(args[1])] = "me"
            return Done(0)

        return answer

    def tracks(self, *args):
        if "check-closed" in args:
            return self.fail.get("check-closed") or closed(1)
        return self.fail.get("advance") or Done(0, "result=advanced\n")


@pytest.fixture(autouse=True)
def no_waiting(monkeypatch):
    monkeypatch.setattr(lr.time, "sleep", lambda _: None)


@pytest.fixture
def env(tmp_path):
    env = make_env(tmp_path)
    write_plan(env, lane())
    return env


@pytest.fixture
def host(env):
    return Host(env)


@pytest.fixture
def forge():
    found = FakeForge()
    found.pulls[1] = [pull()]
    return found


def lane(**fields):
    base = {"lane": 0, "issues": [1, 2, 3], "head": 1, "dispatched": True}
    return base | {"autonomy_level": 4} | fields


@pytest.fixture
def refill(env, host, forge, capsys):
    def call(**fields):
        code = lr.refill(env, forge, lr.Request(0, **fields))
        lines = capsys.readouterr().out.splitlines()
        return code, dict(line.split("=", 1) for line in lines)

    return call


def test_a_finished_head_is_replaced_in_order(env, refill):
    code, said = refill()
    assert (code, said["result"], said["done"], said["next"]) == (
        0,
        "refilled",
        "1",
        "2",
    )
    assert env.ran() == STEPS
    launch = next(c for c in env.calls if c[0] == "golem-launch.sh")
    assert launch == ("golem-launch.sh", "launch", "2", "--level", "4")
    assert env.calls[-1][-3:] == ("advance", "0", "2")


def test_the_status_cache_follows_its_schema(env, refill):
    refill()
    row = json.loads((env.status_dir / "golem-2.json").read_text())
    schema = json.loads((SCHEMA / "golem-status.schema.json").read_text())
    unknown = set(row) - set(schema["properties"])
    assert not unknown and set(schema["required"]) <= set(row)
    assert row["state"] in schema["properties"]["state"]["enum"]
    assert row["golem"] == "golem-2" and row["orchestrator"] == "me"


def test_a_golem_that_a_human_started_has_no_owner(env, host, refill):
    host.me = ""
    assert refill()[0] == 0
    row = json.loads((env.status_dir / "golem-2.json").read_text())
    assert row["issue"] == 2 and "orchestrator" not in row


def test_an_unread_owner_is_noted_and_does_not_stop_the_advance(env, host, refill):
    host.fail["self"] = Done(2, "", "no repo root")
    code, said = refill()
    assert (code, said["result"]) == (0, "refilled")
    assert "names no owner" in said["note"] and "no repo root" in said["note"]
    row = json.loads((env.status_dir / "golem-2.json").read_text())
    assert "orchestrator" not in row


def test_an_unsafe_head_changes_nothing(env, forge, refill):
    forge.pulls[1] = [pull(state="OPEN")]
    code, said = refill()
    assert (code, said["result"], said["reasons"]) == (1, "refused", "pr-open")
    assert env.ran() == []


def test_an_unread_forge_changes_nothing(env, forge, refill):
    forge.error = "gh exited 1"
    code, said = refill()
    assert (code, said["result"]) == (3, "unknown")
    assert env.ran() == []


def test_an_unknown_in_the_check_changes_nothing(env, host, refill):
    host.fail["check-closed"] = Done(4, "", "gh exited 1")
    code, said = refill()
    assert (code, said["result"], said["reasons"]) == (3, "unknown", "none")
    assert env.ran() == []


@pytest.mark.parametrize("issue", [1, 2])
def test_another_orchestrators_golem_is_left_alone(env, host, refill, issue):
    host.owners[issue] = "other"
    code, said = refill()
    assert (code, said["result"]) == (4, "not-owned")
    assert f"golem-{issue}" in said["reason"]
    assert env.ran() == []


@pytest.mark.parametrize("what", ["require", "list", "level"])
def test_a_preflight_that_cannot_answer_changes_nothing(env, host, refill, what):
    host.fail[what] = Done(2, "", "cannot look")
    code, said = refill()
    assert (code, said["result"]) == (3, "unknown")
    assert "cannot look" in said["reason"]
    assert env.ran() == []


@pytest.mark.parametrize(
    ("broken", "step", "ran"),
    [
        ("worktree-new.sh", "create", STEPS[:1]),
        ("golem-launch.sh", "launch", STEPS[:2]),
        ("advance", "advance", STEPS),
    ],
)
def test_a_failed_step_stops_before_the_next_one(env, host, refill, broken, step, ran):
    host.fail[broken] = Done(1, "", "broken")
    code, said = refill()
    assert (code, said["result"], said["step"]) == (5, "stopped", step)
    assert "broken" in said["reason"]
    assert env.ran() == ran, "a failed launch leaves the lane where it was"


def test_a_session_that_dies_at_once_is_a_failed_launch(env, host, refill):
    host.dies = True
    code, said = refill()
    assert (code, said["step"]) == (5, "launch")
    assert "tracks.sh" not in env.ran()
    assert not (env.status_dir / "golem-2.json").exists()


def test_an_unread_session_list_after_the_launch_is_a_stop(env, host, refill):
    launch = env.answers["golem-launch.sh"]

    def answer(*args):
        host.fail["list"] = Done(2, "", "no repo root")
        return launch(*args)

    env.answers["golem-launch.sh"] = answer
    code, said = refill()
    assert (code, said["result"], said["step"]) == (5, "stopped", "launch")
    assert "tracks.sh" not in env.ran()


def test_a_rerun_after_a_failed_advance_does_not_launch_twice(env, host, refill):
    host.fail["advance"] = Done(3, "", "locked")
    assert refill()[0] == 5
    env.calls.clear()
    del host.fail["advance"]
    assert refill()[0] == 0
    assert env.ran() == ["tracks.sh"]


def test_a_rerun_records_a_live_golem_that_has_no_cache(env, host, refill):
    host.live = {2: "me"}
    assert refill()[0] == 0
    assert env.ran() == ["tracks.sh"]
    path = env.status_dir / "golem-2.json"
    assert json.loads(path.read_text())["orchestrator"] == "me"
    path.write_text("kept")
    assert refill()[0] == 0
    assert path.read_text() == "kept"


def test_a_rerun_after_a_failed_launch_keeps_the_new_worktree(env, host, refill):
    add_worktree(env.root, 2)
    assert refill()[0] == 0
    assert env.ran() == ["golem-launch.sh", "tracks.sh"]


@pytest.mark.parametrize("damage", ["other branch", "no git"])
def test_a_leftover_directory_is_not_launched_in(env, host, refill, damage):
    add_worktree(env.root, 2)
    if damage == "no git":
        (env.worktree(2) / ".git").unlink()
    else:
        git(env.worktree(2), "checkout", "-q", "-b", "else")
    code, said = refill()
    assert (code, said["step"]) == (5, "create")
    assert "golem-launch.sh" not in env.ran()


@pytest.mark.parametrize("issues", [[1, 2], [1]])
@pytest.mark.parametrize("dry_run", [False, True])
def test_a_finished_head_that_is_still_there_is_left_to_the_operator(
    env, host, forge, refill, monkeypatch, tmp_path, issues, dry_run
):
    monkeypatch.setenv("CLAUDE_PROJECTS_DIR", str(tmp_path / "projects"))
    write_plan(env, lane(issues=issues))
    forge.pulls[1] = [pull(head=add_worktree(env.root, 1))]
    folder = lc.lane_tasks.transcripts_dir(env.worktree(1))
    folder.mkdir(parents=True)
    ended = {"type": "assistant", "message": {"stop_reason": "end_turn"}}
    (folder / "s.jsonl").write_text(json.dumps(ended), encoding="utf-8")
    env.answers["golem-transcript-liveness.sh"] = Done(0, "idle\n")
    # With its session, without it, and with only the session left.
    for live, there in ((True, True), (False, True), (True, False)):
        host.live = {1: "me"} if live else {}
        if not there:
            git(env.root, "worktree", "remove", str(env.worktree(1)))
        code, said = refill(dry_run=dry_run)
        assert (code, said["safe"], said["result"]) == (1, "yes", "teardown-needed")
        assert said["run"] == f"{env.scripts / 'worktree-rm.sh'} 1"
        assert env.ran() == [], "nothing is removed, created or launched"
        assert env.worktree(1).exists() == there
    host.live = {}
    assert refill(dry_run=dry_run)[0] == 0


def test_an_unsafe_head_gets_no_teardown_command(env, forge, refill):
    add_worktree(env.root, 1)
    forge.pulls[1] = [pull(state="OPEN")]
    env.answers["golem-transcript-liveness.sh"] = Done(0, "working\n")
    said = refill()[1]
    assert said["result"] == "refused" and "run" not in said


def test_an_empty_lane_is_drained(env, refill):
    write_plan(env, lane(issues=[1]))
    code, said = refill()
    assert (code, said["result"], said["next"]) == (0, "drained", "none")
    assert env.ran() == []


def test_issues_closed_elsewhere_are_passed(env, host, forge, refill):
    forge.closed = {2}
    assert refill()[1]["next"] == "3"
    host.live = {}
    forge.closed = {2, 3}
    assert refill()[1]["result"] == "drained"


@pytest.fixture
def moving(env, host):
    """tracks.sh advance that really moves the lane."""

    def tracks(*args):
        done = host.tracks(*args)
        if "advance" in args and done.rc == 0:
            write_plan(env, lane(head=int(args[-1])))
        return done

    env.answers["tracks.sh"] = tracks


def finish(env, forge, issue):
    """The golem ended its turn, its PR merged, and its issue closed."""
    env.answers["golem-transcript-liveness.sh"] = Done(0, "idle\n")
    folder = lc.lane_tasks.transcripts_dir(env.worktree(issue))
    folder.mkdir(parents=True)
    ended = {"type": "assistant", "message": {"stop_reason": "end_turn"}}
    (folder / "s.jsonl").write_text(json.dumps(ended), encoding="utf-8")
    forge.closed = {issue}
    head = git(env.worktree(issue), "rev-parse", "HEAD")
    forge.pulls[issue] = [pull(head=head)]


@pytest.fixture
def leftover(env, host, forge, moving, monkeypatch, tmp_path):
    """Golem 2 was launched, `advance` failed, and then its issue closed."""
    monkeypatch.setenv("CLAUDE_PROJECTS_DIR", str(tmp_path / "projects"))
    env.answers["worktree-new.sh"] = lambda n: Done(0, add_worktree(env.root, int(n)))
    host.fail["advance"] = Done(3, "", "locked")
    assert lr.refill(env, forge, lr.Request(0)) == 5
    del host.fail["advance"]
    finish(env, forge, 2)
    env.calls.clear()


@pytest.mark.parametrize("live", [True, False])
def test_a_launched_golem_whose_issue_closed_is_not_passed(
    env, host, leftover, capsys, refill, live
):
    capsys.readouterr()
    if not live:
        host.live = {}
    code, said = refill()
    assert (code, said["result"], said["done"]) == (1, "teardown-needed", "2")
    assert (said["moved_to"], said["golem"], said["safe"]) == ("2", "golem-2", "yes")
    assert said["run"] == f"{env.scripts / 'worktree-rm.sh'} 2"
    assert env.ran() == ["tracks.sh"], "nothing is launched"
    # After the teardown the lane goes on.
    git(env.root, "worktree", "remove", str(env.worktree(2)))
    host.live = {}
    code, said = refill()
    assert (code, said["result"], said["done"], said["next"]) == (
        0,
        "refilled",
        "2",
        "3",
    )


def test_leftovers_are_taken_one_at_a_time_and_the_last_one_drains_the_lane(
    env, host, forge, leftover, capsys, refill
):
    capsys.readouterr()
    add_worktree(env.root, 3)
    finish(env, forge, 3)
    forge.closed = {2, 3}
    for issue in (2, 3):
        code, said = refill()
        assert (code, said["result"], said["done"], said["moved_to"]) == (
            1,
            "teardown-needed",
            str(issue),
            str(issue),
        )
        git(env.root, "worktree", "remove", str(env.worktree(issue)))
        host.live = {}
    code, said = refill()
    assert (code, said["result"], said["done"], said["next"]) == (
        0,
        "drained",
        "3",
        "none",
    )
    assert env.ran() == ["tracks.sh"] * 2, "nothing is launched"


def test_a_leftover_session_without_a_worktree_is_not_passed(
    env, leftover, capsys, refill
):
    capsys.readouterr()
    git(env.root, "worktree", "remove", str(env.worktree(2)))
    code, said = refill()
    assert (code, said["result"], said["done"]) == (1, "teardown-needed", "2")


def test_a_leftover_first_golem_of_a_lane_becomes_its_head(
    env, forge, moving, refill, monkeypatch, tmp_path
):
    # The first dispatch launched golem 1, `advance` failed, and its issue closed.
    write_plan(env, lane(dispatched=False))
    monkeypatch.setenv("CLAUDE_PROJECTS_DIR", str(tmp_path / "projects"))
    add_worktree(env.root, 1)
    finish(env, forge, 1)
    code, said = refill()
    assert (code, said["result"], said["done"]) == (1, "teardown-needed", "1")
    assert (said["moved_to"], said["golem"], said["safe"]) == ("1", "golem-1", "yes")
    assert env.ran() == ["tracks.sh"], "nothing is launched"


def test_a_leftover_golem_with_unmerged_work_refuses(
    env, forge, leftover, capsys, refill
):
    capsys.readouterr()
    forge.pulls[2] = [pull(state="OPEN")]
    code, said = refill()
    assert (code, said["result"], said["golem"]) == (1, "refused", "golem-2")
    assert said["moved_to"] == "2", "the refusal does not hide that the lane moved"
    assert "run" not in said and env.ran() == ["tracks.sh"]


@pytest.mark.parametrize("branch", [True, False])
@pytest.mark.parametrize(
    "pulls",
    [
        [],
        [pull(state="CLOSED")],
        [pull(state="CLOSED", checks=[run(conclusion="FAILURE")])],
        # More checks than one page shows, so `check` cannot tell.
        [pull(state="CLOSED", checks=contexts(run(), total=200))],
    ],
)
def test_a_golem_whose_issue_closed_without_a_merge_does_not_block_the_lane(
    env, host, forge, leftover, capsys, refill, pulls, branch
):
    capsys.readouterr()
    forge.branches = {2} if branch else set()
    forge.pulls[2] = pulls
    code, said = refill()
    assert (code, said["result"], said["golem"]) == (1, "refused", "golem-2")
    assert "without a merged PR" in said["hint"] and "run" not in said
    # The operator gave the work up and removed the golem; its branches may stay.
    git(env.root, "worktree", "remove", "--force", str(env.worktree(2)))
    assert refill()[1]["result"] == "refused", "its session still runs"
    host.live = {}
    code, said = refill()
    assert (code, said["result"], said["done"], said["next"]) == (
        0,
        "refilled",
        "2",
        "3",
    )


@pytest.mark.parametrize("why", ["issue open", "PR open", "unknown"])
def test_a_head_that_is_gone_but_not_given_up_still_refuses(
    env, host, forge, refill, why
):
    forge.pulls[1] = [pull(state="OPEN")] if why == "PR open" else []
    if why == "issue open":
        host.fail["check-closed"] = Done(1, "closed=none\nopen=1\n")
    if why == "unknown":
        host.fail["check-closed"] = Done(3, "", "no gh")
    code, said = refill()
    assert (code, said["result"]) == (1, "refused")
    assert "hint" not in said and env.ran() == []


def test_another_orchestrators_leftover_is_left_alone(
    env, host, leftover, capsys, refill
):
    capsys.readouterr()
    host.owners[2] = "other"
    assert refill()[0] == 4
    assert env.ran() == []


def test_a_dry_run_names_a_leftover_and_changes_nothing(env, leftover, capsys, refill):
    capsys.readouterr()
    code, said = refill(dry_run=True)
    assert (code, said["next"], said["leftover"]) == (0, "2", "yes")
    assert "level" not in said and env.ran() == []


def test_a_stop_after_a_leftover_was_passed_does_not_deny_the_move(
    env, host, forge, leftover, capsys, refill
):
    capsys.readouterr()
    forge.pulls[2] = []
    git(env.root, "worktree", "remove", "--force", str(env.worktree(2)))
    # A directory is enough for the lane to move to #2, and it goes before `check`.
    env.worktree(2).mkdir()
    host.live = {}
    host.fail["golem-launch.sh"] = Done(1, "", "no tmux")
    moved = env.answers["tracks.sh"]

    def tracks(*args):
        if "advance" in args:
            env.worktree(2).rmdir()
        return moved(*args)

    env.answers["tracks.sh"] = tracks
    code, said = refill()
    assert (code, said["result"], said["moved_to"]) == (5, "stopped", "2")
    assert said["hint"].startswith("the lane is not at #3 yet")


def test_a_leftover_that_cannot_become_the_head_is_a_stop(
    env, host, leftover, capsys, refill
):
    capsys.readouterr()
    host.fail["advance"] = Done(3, "", "locked")
    code, said = refill()
    assert (code, said["result"], said["step"]) == (5, "stopped", "advance")


def test_a_lane_never_dispatched_starts_at_its_head(env, refill):
    write_plan(env, lane(dispatched=False))
    code, said = refill()
    assert (code, said["done"], said["next"]) == (0, "none", "1")
    assert env.ran() == STEPS, "there is no golem to check"


@pytest.mark.parametrize(
    ("plan", "asked", "labels", "level"),
    [
        ({"autonomy_level": 3}, None, {}, "3"),
        ({}, 2, {}, "2"),
        ({}, None, {2: ["severity/critical"]}, "3"),
        # The worst severity of the batch counts.
        ({}, None, {9: ["severity/critical"]}, "3"),
    ],
)
def test_the_level(env, forge, refill, plan, asked, labels, level):
    write_plan(env, lane(**plan), batches={"2": [2, 9]})
    forge.labels = labels
    assert refill(level=asked)[1]["level"] == level


def test_no_recorded_level_means_l1(env, refill):
    track = lane()
    del track["autonomy_level"]
    write_plan(env, track)
    assert refill()[1]["level"] == "1"


def test_a_doubted_author_needs_an_operator(env, refill):
    line = f"{START} tracks.sh place: #2 placed on lane 0 (x); #2's author, m, cannot"
    write_plan(env, lane(), rationale=[f"{line} push here"])
    code, said = refill()
    assert (code, said["result"]) == (1, "refused")
    assert "#2" in said["reason"] and "--vetted" in said["reason"]
    assert env.ran() == []
    assert refill(vetted=frozenset({3}))[0] == 1, "another issue was read"
    assert refill(vetted=frozenset({2}))[0] == 0


def test_a_dry_run_changes_nothing(env, refill):
    code, said = refill(dry_run=True)
    assert (code, said["result"], said["next"]) == (0, "dry-run", "2")
    assert env.ran() == []


def test_an_unwritable_cache_does_not_stop_the_advance(env, refill, monkeypatch):
    def fail(*_):
        raise PermissionError(13, "denied")

    monkeypatch.setattr(lr, "write_atomic", fail)
    code, said = refill()
    assert code == 0 and "denied" in said["note"]
    assert env.ran() == STEPS


def test_a_missing_plan_or_lane(env, host, forge, refill, capsys):
    want = lr.Request(5)
    assert lr.refill(env, forge, want) == 1
    assert "no lane 5" in capsys.readouterr().out
    (env.status_dir / "tracks.json").unlink()
    code, said = refill()
    assert (code, said["result"]) == (3, "unknown")


def test_two_refills_cannot_run_at_once(env, refill):
    with env.lock("lane-refill"):
        code, said = refill()
    assert (code, said["result"]) == (3, "unknown")
    assert env.ran() == []


def test_the_plan_itself_is_never_written(env, refill):
    path = env.status_dir / "tracks.json"
    before = path.read_bytes()
    refill()
    assert path.read_bytes() == before
    assert ts.load(path)


def test_check_options_reach_the_check(env, host, forge, refill):
    forge.pulls[1] = [pull(checks={"totalCount": 0, "nodes": []})]
    assert refill()[1]["reasons"] == "ci-none"
    assert refill(options=lc.Options(no_ci=True))[0] == 0


def test_an_unreadable_session_list_is_not_an_empty_one(env, host):
    env.answers["golem-owner.sh"] = Done(0, "golem-x\tme\n")
    with pytest.raises(lr.LaneError, match="cannot read"):
        lr.live_golems(env)
