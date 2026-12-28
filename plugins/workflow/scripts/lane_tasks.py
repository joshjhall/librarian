"""lane_tasks — what did a golem's session start that has not ended? (#1777)

golem-transcript-liveness.sh looks at the tools of the last turn. A task can
outlive that turn, and its own events start new ones, so a golem that waits can
look finished there. This pairs every launch in the transcripts with its end.

A launch without a visible end counts as running. That includes the tasks of an
earlier process that died: only a person can tell those apart.
"""

from __future__ import annotations

import datetime
import re
from collections.abc import Iterable
from dataclasses import dataclass, field
from pathlib import Path

from transcript_dirs import transcripts_dir
from transcript_records import iter_records

# These go on after the call returns. A Bash call does so only when its input or
# its result says that it is in the background.
_LAUNCHES = {"Agent", "CronCreate", "Monitor", "ScheduleWakeup", "Task", "Workflow"}
_STOPS = {"CronDelete": "id", "KillShell": "shell_id", "TaskStop": "task_id"}
_AGENTS = {"Agent", "Task"}
_ID_KEYS = ("backgroundTaskId", "taskId", "agentId", "id")
_ENDED = {"completed", "failed", "killed", "stopped"}
_NOTE = "<task-notification>"
_LATE = 60


def _blocks(content: object, kind: str) -> list[dict]:
    rows = content if isinstance(content, list) else []
    return [b for b in rows if isinstance(b, dict) and b.get("type") == kind]


def _prompt(record: dict, content: object) -> str:
    """The text that a record gives to the golem, or ""."""
    attached = record.get("attachment")
    if isinstance(attached, dict):
        content = attached.get("prompt")
    if isinstance(content, str):
        return content
    return "".join(str(b.get("text", "")) for b in _blocks(content, "text"))


def _tag(text: str, name: str) -> str:
    found = re.search(rf"<{name}>([^<]*)</{name}>", text)
    return found[1].strip() if found else ""


def _expiry(record: dict, name: str, given: dict) -> float | None:
    """When a call ends by itself, as epoch seconds: only these two do."""
    result = record["toolUseResult"]
    limit = None
    if name == "Monitor" and result.get("persistent") is False:
        limit = result.get("timeoutMs")
    elif name == "ScheduleWakeup":
        limit = given.get("delaySeconds")
        if isinstance(limit, int | float):
            # The harness keeps the delay in this range, and can be a bit late.
            limit = (min(max(limit, 60), 3600) + _LATE) * 1000
    if not isinstance(limit, int | float):
        return None
    try:
        start = datetime.datetime.fromisoformat(str(record.get("timestamp")))
    except ValueError:
        return None
    return start.timestamp() + limit / 1000


@dataclass
class Tasks:
    """Feed it records in order; ``running`` names what has no end yet."""

    # Whether the last message of the golem ended its turn, with none after it.
    ended: bool = False
    _calls: dict[str, dict] = field(default_factory=dict)
    _open: dict[str, str] = field(default_factory=dict)  # call id -> tool name
    _call_of: dict[str, str] = field(default_factory=dict)  # task id -> call id
    _expires: dict[str, float] = field(default_factory=dict)

    def running(self, now: float) -> list[str]:
        ids = {call: task for task, call in self._call_of.items()}  # the last one
        return [
            f"{name}:{ids.get(call, call)}"
            for call, name in self._open.items()
            if self._expires.get(call, now) >= now
        ]

    def add(self, record: dict) -> None:
        # A subagent's own tasks count too, but its turns are not the golem's.
        ended = self.ended
        self._add(record)
        if record.get("isSidechain"):
            self.ended = ended

    def _add(self, record: dict) -> None:
        message = record.get("message")
        content = message.get("content") if isinstance(message, dict) else None
        if record.get("type") == "assistant":
            stop = message.get("stop_reason") if isinstance(message, dict) else None
            self.ended = stop not in (None, "tool_use")
            for block in _blocks(content, "tool_use"):
                self._called(block)
        elif record.get("type") == "user":
            self.ended = False
            results = _blocks(content, "tool_result")
            for block in results:
                self._returned(record, block)
            if not results:
                self._told(_prompt(record, content))
        elif record.get("type") == "attachment":
            self._told(_prompt(record, None))

    def _called(self, block: dict) -> None:
        given = block.get("input")
        given = given if isinstance(given, dict) else {}
        call, name = str(block.get("id")), str(block.get("name"))
        self._calls[call] = {"name": name, "input": given}
        if name == "ScheduleWakeup" and given.get("stop"):
            for other in [c for c, n in self._open.items() if n == name]:
                del self._open[other]
        elif name in _LAUNCHES or given.get("run_in_background"):
            self._open[call] = name

    def _returned(self, record: dict, block: dict) -> None:
        call = str(block.get("tool_use_id"))
        made = self._calls.get(call, {"name": "task", "input": {}})
        name, given = made["name"], made["input"]
        if block.get("is_error"):
            self._open.pop(call, None)  # it never started
            return
        if name in _STOPS:
            self._end(str(given.get(_STOPS[name])))
            return
        if name == "SendMessage":
            # Wakes a subagent that had ended.
            if (agent := self._call_of.get(str(given.get("to")))) is not None:
                self._open[agent] = "Agent"
            return
        result = record.get("toolUseResult")
        if not isinstance(result, dict):
            return
        if result.get("backgroundTaskId"):
            self._open[call] = name
        if name in _AGENTS and isinstance(given.get("name"), str):
            self._call_of[given["name"]] = call
        if call in self._open or name in _AGENTS:
            for key in _ID_KEYS:
                if isinstance(result.get(key), str):
                    self._call_of[result[key]] = call
        if name in _AGENTS and result.get("status") == "completed":
            self._open.pop(call, None)  # it ran in the foreground
        if (end := _expiry(record, name, given)) is not None:
            self._expires[call] = end

    def _told(self, text: str) -> None:
        if not text.startswith(_NOTE):
            return
        # What follows is text of the task, which can hold any tag.
        head = text.split("<summary>")[0]
        if _tag(head, "status") in _ENDED:
            self._end(_tag(head, "task-id"))
            self._open.pop(_tag(head, "tool-use-id"), None)

    def _end(self, task: str) -> None:
        self._open.pop(self._call_of.get(task, ""), None)


def collect(records: Iterable[dict]) -> Tasks:
    tasks = Tasks()
    for record in records:
        tasks.add(record)
    return tasks


def read(worktree: Path) -> Tasks | None:
    """The tasks of every session of ``worktree``; None when one is unreadable.

    All of them, because `/clear` starts a new transcript in the same process and
    leaves its tasks running.
    """
    try:
        folder = transcripts_dir(worktree)
        if not any(folder.glob("*.jsonl")):
            return None
        paths = [*folder.glob("*.jsonl"), *folder.glob("*/subagents/**/*.jsonl")]
        paths.sort(key=lambda path: path.stat().st_mtime)
        for path in paths:
            path.open("rb").close()  # iter_records only warns
    except OSError:
        return None
    return collect(record for path in paths for record in iter_records(path))
