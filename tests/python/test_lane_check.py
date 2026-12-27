"""Unit tests for plugins/workflow/scripts/lane_check.py (#1777)."""

from __future__ import annotations

import json
import os

import pytest
from lane_helpers import (
    Done,
    FakeForge,
    add_worktree,
    closed,
    contexts,
    git,
    lc,
    make_env,
    pull,
    run,
    still_open,
)

GATE = "Merge gate"


@pytest.fixture
def env(tmp_path):
    return make_env(
        tmp_path,
        answers={
            "tracks.sh": closed(7),
            "golem-owner.sh": Done(0),
            "golem-transcript-liveness.sh": Done(2, "", "no transcript dir"),
        },
    )


@pytest.fixture
def forge():
    found = FakeForge()
    found.pulls[7] = [pull()]
    return found


ENDED = {"type": "assistant", "message": {"stop_reason": "end_turn", "content": []}}


@pytest.fixture(autouse=True)
def projects(tmp_path, monkeypatch):
    monkeypatch.setenv("CLAUDE_PROJECTS_DIR", str(tmp_path / "projects"))


@pytest.fixture
def transcript(env):
    """Writes golem 7's transcript; at first it is one ended turn."""
    folder = lc.lane_tasks.transcripts_dir(env.worktree(7))
    folder.mkdir(parents=True)

    def write(*records):
        text = "".join(json.dumps(record) + "\n" for record in records)
        (folder / "s.jsonl").write_text(text, encoding="utf-8")

    write(ENDED)
    return write


def check(env, forge, **options):
    return lc.check(env, forge, 7, lc.Options(**options))


def test_a_finished_golem_is_safe(env, forge):
    head = add_worktree(env.root, 7)
    forge.pulls[7] = [pull(head=head)]
    out = check(env, forge)
    assert (out.safe, out.code) == ("yes", 0)
    lines = out.lines()
    for line in (
        "pr=40",
        "pr_state=merged",
        f"pr_head={head}",
        "dirty=0",
        "ci=passing",
    ):
        assert line in lines
    assert lines[-3:] == ["safe=yes", "reasons=none", "unknown=none"]


def test_an_absent_worktree_has_nothing_to_lose(env, forge):
    out = check(env, forge)
    assert out.safe == "yes" and out.facts["worktree"] == "absent"


@pytest.mark.parametrize(
    ("pulls", "reason"),
    [
        ([], "pr-none"),
        ([pull(state="OPEN")], "pr-open"),
        ([pull(state="CLOSED")], "pr-closed"),
        ([pull(checks=[run(conclusion="FAILURE")])], "ci-failing"),
        ([pull(checks=[run(status="IN_PROGRESS")])], "ci-pending"),
        ([pull(checks=contexts())], "ci-none"),
    ],
)
def test_each_forge_reason_refuses(env, forge, pulls, reason):
    forge.pulls[7] = pulls
    out = check(env, forge)
    assert (out.reasons, out.code) == ([reason], 1)


def test_a_branch_that_still_exists_refuses(env, forge):
    forge.branches.add(7)
    assert check(env, forge).reasons == ["branch-present"]


def test_an_open_issue_refuses_unless_allowed(env, forge):
    env.answers["tracks.sh"] = still_open(7, 8)
    out = check(env, forge, allow_open=frozenset({7}))
    assert out.reasons == ["issue-open"]
    assert out.facts["issues_open"] == "#7, #8"
    assert check(env, forge, allow_open=frozenset({7, 8})).safe == "yes"


def test_a_worktree_with_uncommitted_or_other_work_refuses(env, forge):
    head = add_worktree(env.root, 7)
    (env.worktree(7) / "new.txt").write_text("x")
    forge.pulls[7] = [pull(head=head)]
    out = check(env, forge)
    assert (out.reasons, out.facts["dirty"]) == (["worktree-dirty"], 1)
    git(env.worktree(7), "add", ".")
    git(env.worktree(7), "commit", "-qm", "not pushed")
    assert check(env, forge).reasons == [
        "worktree-other-head",
        "local-branch-other-head",
    ]


def test_a_local_branch_with_unpushed_work_refuses_without_its_worktree(env, forge):
    head = add_worktree(env.root, 7)
    forge.pulls[7] = [pull(head=head)]
    git(env.root, "worktree", "remove", str(env.worktree(7)))
    out = check(env, forge)
    assert (out.safe, out.facts["local_branch"]) == ("yes", head)
    tree = git(env.root, "rev-parse", "HEAD^{tree}")
    ahead = git(env.root, "commit-tree", tree, "-p", head, "-m", "not pushed")
    git(env.root, "update-ref", "refs/heads/feature/issue-7", ahead)
    out = check(env, forge)
    assert (out.reasons, out.code) == (["local-branch-other-head"], 1)


@pytest.mark.parametrize("command", ["HEAD", "status", "ls-files", "for-each-ref"])
def test_a_failed_git_command_is_unknown(env, forge, monkeypatch, command):
    head = add_worktree(env.root, 7)
    forge.pulls[7] = [pull(head=head)]
    real = type(env).git

    def broken(self, where, *args):
        if command in args:
            return Done(128, "", "fatal: bad index")
        return real(self, where, *args)

    monkeypatch.setattr(type(env), "git", broken)
    out = check(env, forge)
    assert (out.safe, out.code) == ("unknown", 3)
    assert "git failed" in out.unknown[0] and "bad index" in out.unknown[0]


def test_a_worktree_git_cannot_read_is_unknown(env, forge):
    forge.pulls[7] = [pull(head=add_worktree(env.root, 7))]
    # Without its .git the directory gets the main checkout's answers.
    (env.worktree(7) / ".git").unlink()
    out = check(env, forge)
    assert (out.safe, out.code) == ("unknown", 3)
    assert "does not read" in out.unknown[0]


def test_a_failed_forge_call_is_unknown_never_safe(env, forge):
    forge.error = "gh exited 1: no network"
    out = check(env, forge)
    assert (out.safe, out.code, out.reasons) == ("unknown", 3, [])
    assert "no network" in out.lines()[-1]


@pytest.mark.parametrize(
    "answer",
    [
        Done(4, "", "gh exited 1"),
        Done(-1, "", "no answer"),
        # A crash also exits 1, the code for "an issue is open".
        Done(1, "", "Traceback"),
        Done(0, "open=what\n"),
    ],
)
def test_an_unread_issue_state_is_unknown(env, forge, answer):
    env.answers["tracks.sh"] = answer
    out = check(env, forge)
    assert out.safe == "unknown" and out.unknown[0].startswith("issues: ")


def test_a_known_reason_wins_over_an_unknown(env, forge):
    env.answers["tracks.sh"] = Done(4)
    forge.branches.add(7)
    out = check(env, forge)
    assert (out.safe, out.code) == ("no", 1)
    assert len(out.unknown) == 1, "and the unknown is still listed"


def test_waiting_is_only_for_a_merged_pull(env, forge):
    check(env, forge, wait=30)
    forge.pulls[7] = [pull(state="OPEN")]
    check(env, forge, wait=30)
    waits = [call[-1] for call in env.calls if call[0] == "tracks.sh"]
    assert waits == ["30", "0"]


@pytest.fixture
def clock(monkeypatch):
    """A clock that only sleeping moves; ``naps`` holds what to do at each."""

    class Clock:
        now = 0
        naps = ()

        def sleep(self, seconds):
            self.now += seconds
            for nap in self.naps:
                nap()

    clock = Clock()
    monkeypatch.setattr(lc.time, "sleep", clock.sleep)
    monkeypatch.setattr(lc.time, "monotonic", lambda: clock.now)
    return clock


@pytest.mark.parametrize(
    ("answer", "word", "reasons"),
    [
        (Done(0, "working\n"), "working", ["golem-busy"]),
        (Done(0, "background\n"), "background", ["golem-busy"]),
        (Done(0, "idle\n"), "idle", []),
        # How most finished golems read.
        (Done(2, "", f"x: {lc._TURN_ENDED} (Bash,Read) — y"), "idle", []),
    ],
)
def test_a_golem_that_still_works_refuses(
    env, forge, transcript, answer, word, reasons
):
    env.answers["golem-owner.sh"] = Done(0, "golem-7\tme\n")
    env.answers["golem-transcript-liveness.sh"] = answer
    out = check(env, forge)
    assert (out.facts["session"], out.reasons) == (word, reasons)


@pytest.mark.parametrize(
    "answer",
    [
        Done(3, "", "jq not on PATH"),
        Done(1),
        Done(-1, "", "no answer"),
        Done(2, "", "no transcript dir for /w"),
        # Stopped in the middle of something.
        Done(0, "errored\n"),
        Done(0, ""),
        Done(0, "a new word\n"),
        Done(2, "", "stale 'working' transcript (1300s > 1200s)"),
    ],
)
def test_a_live_golem_whose_state_was_not_read_is_unknown(
    env, forge, transcript, answer
):
    env.answers["golem-owner.sh"] = Done(0, "golem-7\tme\n")
    env.answers["golem-transcript-liveness.sh"] = answer
    out = check(env, forge)
    assert (out.safe, out.code) == ("unknown", 3)
    assert out.unknown[0].startswith("session: ")


@pytest.mark.parametrize("said", [Done(0, "idle\n"), Done(2, "", lc._TURN_ENDED)])
def test_a_golem_with_a_task_left_is_busy_whatever_its_last_turn_did(
    env, forge, transcript, said
):
    env.answers["golem-owner.sh"] = Done(0, "golem-7\tme\n")
    env.answers["golem-transcript-liveness.sh"] = said
    launch = {"type": "tool_use", "id": "c1", "name": "Monitor", "input": {}}
    transcript(
        {
            "type": "assistant",
            "message": {"stop_reason": "tool_use", "content": [launch]},
        },
        ENDED,
    )
    out = check(env, forge)
    assert (out.safe, out.reasons) == ("no", ["golem-busy"])
    assert (out.facts["session"], out.facts["tasks"]) == ("background", "Monitor:c1")


def test_a_golem_that_was_just_told_something_is_busy(env, forge, transcript):
    env.answers["golem-owner.sh"] = Done(0, "golem-7\tme\n")
    env.answers["golem-transcript-liveness.sh"] = Done(0, "idle\n")
    transcript(ENDED, {"type": "user", "message": {"content": "one more thing"}})
    assert check(env, forge).reasons == ["golem-busy"]


def test_a_finished_golem_without_a_readable_transcript_is_unknown(env, forge):
    env.answers["golem-owner.sh"] = Done(0, "golem-7\tme\n")
    env.answers["golem-transcript-liveness.sh"] = Done(0, "idle\n")
    assert check(env, forge).safe == "unknown"


def test_the_words_of_the_liveness_script_are_still_its_words():
    script = lc.Env.scripts / "golem-transcript-liveness.sh"
    assert lc._TURN_ENDED in script.read_text(encoding="utf-8")


def test_a_wait_lets_the_golem_finish_and_sees_what_it_did(
    env, forge, clock, transcript
):
    head = add_worktree(env.root, 7)
    forge.pulls[7] = [pull(head=head)]
    env.answers["golem-owner.sh"] = Done(0, "golem-7\tme\n")
    env.answers["golem-transcript-liveness.sh"] = lambda *_: Done(
        0, "idle\n" if clock.now >= 10 else "working\n"
    )
    assert check(env, forge, wait=5).reasons == ["golem-busy"]
    clock.now = 0
    assert check(env, forge, wait=30).safe == "yes"
    clock.now = 0
    clock.naps = [(env.worktree(7) / "late.txt").touch]
    assert check(env, forge, wait=30).reasons == ["worktree-dirty"]


def test_an_issue_that_stays_open_does_not_use_up_the_golems_wait(
    env, forge, clock, transcript
):
    def closing(*args):
        clock.now += int(args[-1])
        return still_open(7)

    env.answers["tracks.sh"] = closing
    env.answers["golem-owner.sh"] = Done(0, "golem-7\tme\n")
    env.answers["golem-transcript-liveness.sh"] = lambda *_: Done(
        0, "idle\n" if clock.now >= 40 else "working\n"
    )
    assert check(env, forge, wait=30, allow_open=frozenset({7})).safe == "yes"


def test_an_unread_session_list_is_unknown(env, forge):
    env.answers["golem-owner.sh"] = Done(2, "", "no repo root")
    out = check(env, forge)
    assert out.safe == "unknown" and out.unknown[0].startswith("session: ")


@pytest.mark.parametrize(
    ("said", "safe"),
    [
        ("no server running on /tmp/tmux-1/default", "yes"),
        ("error connecting to /tmp/tmux-1/default (No such file or directory)", "yes"),
        ("error connecting to /tmp/tmux-1/default (Permission denied)", "unknown"),
        ("cannot run tmux: No such file or directory", "unknown"),
    ],
)
def test_only_an_absent_tmux_server_means_no_session(env, forge, said, safe):
    env.tmux.append(Done(1, "", said))
    assert check(env, forge).safe == safe


def test_an_unchanged_link_that_git_calls_modified_is_clean(env, forge, monkeypatch):
    add_worktree(env.root, 7)
    link = env.worktree(7) / "AGENTS.md"
    link.symlink_to("CLAUDE.md")
    git(env.worktree(7), "add", ".")
    git(env.worktree(7), "commit", "-qm", "link")
    forge.pulls[7] = [pull(head=git(env.worktree(7), "rev-parse", "HEAD"))]
    real, stale = type(env).git, " M AGENTS.md\0"

    def stat_is_stale(self, where, *args):
        return Done(0, stale) if "status" in args else real(self, where, *args)

    monkeypatch.setattr(type(env), "git", stat_is_stale)
    out = check(env, forge)
    assert (out.safe, out.facts["dirty"]) == ("yes", 0)
    stale += " M other.txt\0"
    out = check(env, forge)
    assert (out.reasons, out.facts["dirty"]) == (["worktree-dirty"], 1)
    stale = " M AGENTS.md\0"
    link.unlink()
    link.symlink_to("elsewhere")
    assert check(env, forge).reasons == ["worktree-dirty"]


def test_a_rename_is_one_change(env, forge):
    add_worktree(env.root, 7)
    (env.worktree(7) / "a.txt").write_text("text")
    git(env.worktree(7), "add", ".")
    git(env.worktree(7), "commit", "-qm", "file")
    git(env.worktree(7), "mv", "a.txt", "b.txt")
    assert check(env, forge).facts["dirty"] == 1


def test_work_in_a_submodule_counts_whatever_git_is_configured_to_ignore(env, forge):
    add_worktree(env.root, 7)
    inner = env.worktree(7) / "sub"
    inner.mkdir()
    git(inner, "init", "-q")
    (inner / "a.txt").write_text("text")
    git(inner, "add", ".")
    git(inner, "commit", "-qm", "inner")
    git(env.worktree(7), "add", ".")
    git(env.worktree(7), "commit", "-qm", "outer")
    git(env.root, "config", "diff.ignoreSubmodules", "all")
    forge.pulls[7] = [pull(head=git(env.worktree(7), "rev-parse", "HEAD"))]
    assert check(env, forge).safe == "yes"
    (inner / "a.txt").write_text("changed")
    assert check(env, forge).reasons == ["worktree-dirty"]


def test_untracked_files_count_whatever_git_is_configured_to_show(env, forge):
    head = add_worktree(env.root, 7)
    forge.pulls[7] = [pull(head=head)]
    git(env.root, "config", "status.showUntrackedFiles", "no")
    (env.worktree(7) / "new.txt").touch()
    assert check(env, forge).reasons == ["worktree-dirty"]


def test_no_ci_accepts_only_the_absence_of_checks(env, forge):
    forge.pulls[7] = [pull(checks=contexts())]
    assert check(env, forge, no_ci=True).safe == "yes"
    forge.pulls[7] = [pull(checks=[run(conclusion="FAILURE")])]
    assert check(env, forge, no_ci=True).reasons == ["ci-failing"]


def test_more_checks_than_one_page_is_unknown(env, forge):
    forge.pulls[7] = [pull(checks=contexts(run(), total=101))]
    out = check(env, forge)
    assert out.safe == "unknown" and "more checks" in out.unknown[0]


def other_workflow(conclusion):
    node = run(GATE, conclusion)
    node["checkSuite"]["workflowRun"]["workflow"] = {"id": "other"}
    return node


OLD, NEW = "2026-12-01T09:00:00Z", "2026-12-01T11:00:00Z"


@pytest.mark.parametrize(
    ("nodes", "word"),
    [
        ([run(GATE), run()], "passing"),
        ([run(GATE, "FAILURE"), run()], "failing"),
        ([run(GATE, status="QUEUED")], "pending"),
        ([run()], "no-gate"),
        # The ruleset ignores a dispatched run's gate, so it proves nothing.
        ([run(GATE, event="workflow_dispatch")], "no-gate"),
        ([run(GATE, "FAILURE"), run(GATE, event="workflow_dispatch")], "failing"),
        # A re-run replaces the narrowed run's red gate.
        ([run(GATE, "FAILURE", startedAt=OLD), run(GATE, startedAt=NEW)], "passing"),
        ([run(GATE, startedAt=OLD), run(GATE, "FAILURE", startedAt=NEW)], "failing"),
        # A gate that did not run proves nothing.
        ([run(GATE, "SKIPPED"), run()], "no-gate"),
        ([run(GATE, "NEUTRAL")], "no-gate"),
        # Two workflows with one job name: both have to pass.
        ([run(GATE), other_workflow("FAILURE")], "failing"),
        ([run(GATE), other_workflow("SUCCESS")], "passing"),
        # Checks that the gate does not cover are not the full CI.
        ([run(GATE), run("coverage", "FAILURE")], "passing"),
    ],
)
def test_with_tiered_ci_the_gate_of_the_pull_request_run_decides(nodes, word):
    assert lc.ci_word(contexts(*nodes), GATE) == word


def test_with_tiered_ci_no_checks_or_a_cut_page():
    assert lc.ci_word(None, GATE) == lc.ci_word(contexts(), GATE) == "none"
    assert lc.ci_word(contexts(run(GATE), total=101), GATE) == "unknown"


def test_numbers():
    assert lc.numbers("12, #13") == {12, 13}
    for bad in ("", "0", "x", "1,,2"):
        with pytest.raises(ValueError):
            lc.numbers(bad)


@pytest.mark.parametrize("flag", ["--skip-worktree", "--assume-unchanged"])
def test_an_edit_that_an_index_flag_hides_is_dirty(env, forge, flag):
    add_worktree(env.root, 7)
    top = env.worktree(7)
    (top / "a b.txt").write_text("text")
    (top / "link").symlink_to("a")
    git(top, "add", ".")
    git(top, "commit", "-qm", "files")
    forge.pulls[7] = [pull(head=git(top, "rev-parse", "HEAD"))]
    git(top, "update-index", flag, "a b.txt", "link")
    assert check(env, forge).safe == "yes", "the flag alone changes nothing"
    (top / "a b.txt").write_text("edited")
    out = check(env, forge)
    assert (out.reasons, out.facts["dirty"]) == (["worktree-dirty"], 1)
    (top / "link").unlink()
    (top / "link").symlink_to("b")
    assert check(env, forge).facts["dirty"] == 2
    (top / "a b.txt").unlink()
    (top / "link").unlink()
    assert check(env, forge).facts["dirty"] == 0, "an absent file holds no work"


def test_a_golem_that_asked_something_is_not_finished(env, forge, transcript):
    env.answers["golem-owner.sh"] = Done(0, "golem-7\tme\n")
    env.answers["golem-transcript-liveness.sh"] = Done(0, "idle\n")
    said = [{"type": "text", "text": "Merged. Shall I file the follow-ups?"}]
    transcript(
        {"type": "assistant", "message": {"stop_reason": "end_turn", "content": said}}
    )
    out = check(env, forge)
    assert (out.safe, out.reasons) == ("no", ["golem-asking"])
    assert out.facts["asks"] == "Shall I file the follow-ups?"


@pytest.mark.parametrize("word", ["working", "background"])
def test_a_golem_outside_tmux_is_seen_while_it_writes(env, forge, word):
    forge.pulls[7] = [pull(head=add_worktree(env.root, 7))]
    env.answers["golem-transcript-liveness.sh"] = Done(0, f"{word}\n")
    out = check(env, forge)
    assert (out.facts["session"], out.reasons) == (word, ["golem-busy"])
    env.answers["golem-transcript-liveness.sh"] = Done(0, "idle\n")
    assert check(env, forge).safe == "yes"


def test_ignored_files_are_counted_but_do_not_refuse(env, forge):
    add_worktree(env.root, 7)
    top = env.worktree(7)
    (top / ".gitignore").write_text("*.log\n")
    git(top, "add", ".")
    git(top, "commit", "-qm", "ignore")
    forge.pulls[7] = [pull(head=git(top, "rev-parse", "HEAD"))]
    (top / "a.log").touch()
    out = check(env, forge)
    assert (out.safe, out.facts["dirty"], out.facts["ignored"]) == ("yes", 0, 1)


def test_a_hidden_edit_in_a_file_with_an_odd_name_is_dirty(env, forge):
    add_worktree(env.root, 7)
    top = env.worktree(7)
    names = ["a\rb", os.fsdecode(b"c\xffd")]
    try:
        for name in names:
            (top / name).write_text("text")
    except OSError:
        pytest.skip("this file system takes no such name")
    git(top, "add", ".")
    git(top, "commit", "-qm", "files")
    forge.pulls[7] = [pull(head=git(top, "rev-parse", "HEAD"))]
    git(top, "update-index", "--skip-worktree", *names)
    assert check(env, forge).safe == "yes"
    for name in names:
        (top / name).write_text("edited")
    assert check(env, forge).facts["dirty"] == 2


def test_checks_that_were_all_skipped_prove_nothing():
    skipped = [run(conclusion="SKIPPED"), run("b", conclusion="NEUTRAL")]
    assert lc.ci_word(contexts(*skipped), "") == "none"
    assert lc.ci_word(contexts(*skipped, run("c")), "") == "passing"


@pytest.fixture
def module(env, forge, tmp_path):
    """The checkout of a submodule in golem 7's worktree."""
    source = tmp_path / "source"
    source.mkdir()
    git(source, "init", "-q")
    (source / "f.txt").write_text("text")
    git(source, "add", ".")
    git(source, "commit", "-qm", "init")
    add_worktree(env.root, 7)
    top = env.worktree(7)
    allow = ("-c", "protocol.file.allow=always")
    git(top, *allow, "submodule", "add", "-q", str(source), "sub")
    git(top, "commit", "-qm", "sub")
    forge.pulls[7] = [pull(head=git(top, "rev-parse", "HEAD"))]
    return top / "sub"


def test_a_commit_that_only_a_submodule_has_is_dirty(env, forge, module):
    assert check(env, forge).safe == "yes"
    recorded = git(module, "rev-parse", "HEAD")
    git(module, "checkout", "-q", "--detach")
    git(module, "commit", "-q", "--allow-empty", "-m", "work")
    git(module, "checkout", "-q", recorded)
    assert git(env.worktree(7), "status", "--porcelain") == ""
    out = check(env, forge)
    assert (out.reasons, out.facts["dirty"]) == (["worktree-dirty"], 1)


def test_a_hidden_edit_in_a_submodule_is_dirty(env, forge, module):
    git(module, "update-index", "--skip-worktree", "f.txt")
    (module / "f.txt").write_text("edited")
    assert check(env, forge).reasons == ["worktree-dirty"]


def test_a_submodule_that_git_cannot_read_is_unknown(env, forge, module, monkeypatch):
    real = type(env).git

    def broken(self, where, *args):
        failed = "rev-list" in args
        return Done(128, "", "fatal: bad") if failed else real(self, where, *args)

    monkeypatch.setattr(type(env), "git", broken)
    assert check(env, forge).safe == "unknown"
