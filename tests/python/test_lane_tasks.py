"""Unit tests for plugins/workflow/scripts/lane_tasks.py (#1777).

The record shapes are those of real Claude Code transcripts.
"""

from __future__ import annotations

import json
import os

import pytest
from conftest import load_tool

lt = load_tool("plugins/workflow/scripts/lane_tasks.py")
NOW = 1_800_000_000.0


def use(name, call="c1", /, **given):
    block = {"type": "tool_use", "id": call, "name": name, "input": given}
    return {
        "type": "assistant",
        "message": {"stop_reason": "tool_use", "content": [block]},
    }


def result(call="c1", error=False, **fields):
    block = {"type": "tool_result", "tool_use_id": call, "is_error": error}
    return {
        "type": "user",
        "timestamp": "2026-12-01T10:00:00.000Z",
        "message": {"content": [block]},
        "toolUseResult": fields,
    }


def told(text):
    return {"type": "user", "message": {"content": text}}


def note(task="t1", status="completed", tail="", call=""):
    row = f"<tool-use-id>{call}</tool-use-id>\n" if call else ""
    row += f"<status>{status}</status>\n" if status else ""
    return (
        f"<task-notification>\n<task-id>{task}</task-id>\n{row}"
        f"<summary>s</summary>\n{tail}</task-notification>"
    )


END = {
    "type": "assistant",
    "message": {"stop_reason": "end_turn", "content": [{"type": "text", "text": "."}]},
}
MONITOR = [use("Monitor"), result(taskId="t1", timeoutMs=1000, persistent=True)]
WORKFLOW = [use("Workflow"), result(taskId="t1", status="async_launched")]
BASH = [use("Bash", run_in_background=True), result(backgroundTaskId="t1")]
AGENT = [use("Agent", name="helper"), result(agentId="t1", status="async_launched")]


def running(*records):
    return lt.collect(records).running(NOW)


@pytest.mark.parametrize("launch", [MONITOR, WORKFLOW, BASH, AGENT])
def test_a_launch_runs_until_its_end_is_told(launch):
    name = launch[0]["message"]["content"][0]["name"]
    assert running(*launch, END) == [f"{name}:t1"]
    # A turn about something else hides nothing.
    later = [told("go on"), use("Read", "c2"), result("c2"), END]
    assert running(*launch, END, *later) == [f"{name}:t1"]
    for status in ("completed", "failed", "killed"):
        assert running(*launch, END, told(note(status=status)), END) == []
    assert running(*launch, END, told(note("other")), END) == [f"{name}:t1"]


def test_an_end_that_came_during_a_turn_counts():
    queued = {"type": "attachment", "attachment": {"prompt": note()}}
    assert running(*BASH, queued, END) == []


def test_an_event_of_a_monitor_is_not_its_end():
    quoted = "<event><status>completed</status></event>\n"
    for tail in ("<event>x</event>", quoted):
        assert running(*MONITOR, END, told(note(status="", tail=tail)), END) == [
            "Monitor:t1"
        ]


def test_an_end_quoted_in_a_tool_result_or_a_queue_record_does_not_count():
    quote = result("c2", stdout=note())
    quote["message"]["content"][0]["content"] = note()
    waiting = {"type": "queue-operation", "operation": "enqueue", "content": note()}
    assert running(*BASH, use("Read", "c2"), quote, waiting, END) == ["Bash:t1"]


def test_a_monitor_with_a_time_limit_ends_by_itself():
    launch = [use("Monitor"), result(taskId="t1", timeoutMs=60_000, persistent=False)]
    start = lt.datetime.datetime.fromisoformat("2026-12-01T10:00:00+00:00").timestamp()
    tasks = lt.collect(launch)
    assert tasks.running(start + 59) == ["Monitor:t1"]
    assert tasks.running(start + 61) == []
    del launch[1]["timestamp"]
    assert running(*launch) == ["Monitor:t1"], "without a start it has no known end"


def test_a_foreground_call_leaves_nothing():
    assert running(use("Bash"), result(stdout=""), END) == []
    assert running(use("Agent"), result(agentId="t1", status="completed"), END) == []
    assert running(use("Monitor"), result(error=True), END) == []


def test_a_bash_call_moved_to_the_background_counts():
    assert running(use("Bash"), result(backgroundTaskId="t1"), END) == ["Bash:t1"]


def test_a_launch_whose_result_is_not_understood_still_counts():
    assert running(use("Workflow"), result(new="shape"), END) == ["Workflow:c1"]
    odd = result() | {"toolUseResult": "text"}
    assert running(use("Workflow"), odd, END) == ["Workflow:c1"]


def test_an_end_can_name_the_call_instead_of_a_known_task():
    odd = [use("Workflow"), result(new="shape"), END]
    assert running(*odd, told(note("t9", call="c1")), END) == []
    kept = [
        note("t9", call="c2"),
        note("t9", call="c1", status=""),
        note("t9", tail="<tool-use-id>c1</tool-use-id>"),
    ]
    for text in kept:
        assert running(*odd, told(text), END) == ["Workflow:c1"]


@pytest.mark.parametrize(
    ("tool", "key"), [("TaskStop", "task_id"), ("KillShell", "shell_id")]
)
def test_a_stopped_task_has_ended_unless_the_stop_failed(tool, key):
    stop = use(tool, "c2", **{key: "t1"})
    assert running(*BASH, stop, result("c2"), END) == []
    assert running(*BASH, stop, result("c2", error=True), END) == ["Bash:t1"]


@pytest.mark.parametrize("to", ["t1", "helper"])
def test_a_message_wakes_an_ended_agent(to):
    send = [use("SendMessage", "c2", to=to), result("c2")]
    assert running(*AGENT, told(note()), *send, END) == ["Agent:t1"]
    other = [use("SendMessage", "c2", to="someone"), result("c2")]
    assert running(*AGENT, told(note()), *other, END) == []


def test_a_wake_up_counts_until_its_time_or_until_it_is_cancelled():
    sleep = [use("ScheduleWakeup", delaySeconds=5), result()]
    # Whatever was said in between: that does not cancel it.
    tasks = lt.collect([*sleep, END, told("go on"), END])
    start = lt.datetime.datetime.fromisoformat("2026-12-01T10:00:00+00:00").timestamp()
    assert tasks.running(start + 119) == ["ScheduleWakeup:c1"]
    assert tasks.running(start + 121) == []
    assert running(*sleep, use("ScheduleWakeup", "c2", stop=True), result("c2")) == []


def test_a_cron_job_counts_until_it_is_deleted():
    cron = [use("CronCreate"), result(id="t1")]
    assert running(*cron, END) == ["CronCreate:t1"]
    assert running(*cron, use("CronDelete", "c2", id="t1"), result("c2"), END) == []


def test_a_subagents_task_counts_but_its_turns_do_not():
    inner = [r | {"isSidechain": True} for r in BASH]
    assert running(*inner, END) == ["Bash:t1"]
    assert running(*inner, END, told(note()), END) == []
    assert lt.collect([END, *inner]).ended
    assert not lt.collect([told("go"), END | {"isSidechain": True}]).ended


def test_a_turn_has_ended_only_when_nothing_came_after_it():
    assert lt.collect([told("go"), END]).ended
    assert not lt.collect([END, told(note())]).ended
    assert not lt.collect([told("go"), use("Read")]).ended
    assert not lt.collect([]).ended


@pytest.fixture
def folder(tmp_path, monkeypatch):
    monkeypatch.setenv("CLAUDE_PROJECTS_DIR", str(tmp_path))
    where = tmp_path / "-w-issue-7"
    where.mkdir()
    return where


def write(path, records, age):
    path.write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")
    os.utime(path, (NOW - age, NOW - age))


def test_a_task_from_before_a_clear_still_runs(folder):
    write(folder / "b.jsonl", BASH, age=100)
    write(folder / "a.jsonl", [told("go"), END], age=1)
    tasks = lt.read(lt.Path("/w/issue-7"))
    assert (tasks.running(NOW), tasks.ended) == (["Bash:t1"], True)
    write(folder / "a.jsonl", [told(note()), END], age=1)
    assert lt.read(lt.Path("/w/issue-7")).running(NOW) == []


def test_a_task_in_a_subagents_own_transcript_counts(folder):
    write(folder / "a.jsonl", [told("go"), END], age=1)
    inner = folder / "a" / "subagents" / "workflows" / "wf_1"
    inner.mkdir(parents=True)
    write(inner / "agent-1.jsonl", [r | {"isSidechain": True} for r in BASH], age=9)
    assert lt.read(lt.Path("/w/issue-7")).running(NOW) == ["Bash:t1"]


def test_a_transcript_that_cannot_be_read_gives_no_answer(folder):
    assert lt.read(lt.Path("/w/issue-7")) is None
    assert lt.read(lt.Path("/w/other")) is None
    write(folder / "a.jsonl", [END], age=1)
    (folder / "gone.jsonl").symlink_to(folder / "nowhere")
    assert lt.read(lt.Path("/w/issue-7")) is None
