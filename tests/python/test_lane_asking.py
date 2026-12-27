"""Unit tests for plugins/workflow/scripts/lane_asking.py (#1777)."""

from __future__ import annotations

import json
import os

import pytest
from conftest import load_tool

la = load_tool("plugins/workflow/scripts/lane_asking.py")


def says(text, key="m1", stop="end_turn", **fields):
    message = {"id": key, "stop_reason": stop, "content": [{"type": "text"}]}
    message["content"][0]["text"] = text
    return {"type": "assistant", "message": message} | fields


def user(content="go on", **fields):
    return {"type": "user", "message": {"content": content}} | fields


def asked(*records):
    found = la.last_question(records)
    return found and found.text


@pytest.mark.parametrize(
    ("text", "question"),
    [
        ("Done. Shall I merge it?", "Shall I merge it?"),
        ("**Which one do you want?** A is faster.", "Which one do you want?"),
        # The prototype missed a question that something follows.
        ("Should I merge?\n\nThe suite still runs.", "Should I merge?"),
        ("First?\nSecond?", "Second?"),
        (
            "Ok. Update config.yaml to v1.2 or not?",
            "Update config.yaml to v1.2 or not?",
        ),
        ("Done. Let me know if lane.sh is ok.", "Let me know if lane.sh is ok"),
        ("All done. Please confirm the plan.", "Please confirm the plan"),
        ("I am waiting for your approval.", "I am waiting for your approval"),
        ("Let me know which one", "Let me know which one"),
    ],
)
def test_questions(text, question):
    assert la.find_question(text) == question


@pytest.mark.parametrize(
    "text",
    [
        "",
        "Merged and cleaned up.",
        "Waiting for CI to finish.",
        "See https://example.invalid/?q=1 for the run.",
        "The glob is `a?` now.",
        "Ran:\n```\nis it ok?\n```\nIt passed.",
        "Why did it fail?\n\nA race.\n\nFixed it.\n\nTests pass.",
    ],
)
def test_not_questions(text):
    assert la.find_question(text) is None


def test_a_turn_that_ended_on_a_question():
    found = la.last_question([user(), says("Merge?", key="m9")])
    assert (found.key, found.text) == ("m9", "Merge?")


def test_the_blocks_of_one_message_are_read_together():
    thinking = says("", stop="end_turn")
    thinking["message"]["content"] = [{"type": "thinking", "thinking": "hm?"}]
    assert asked(says("Merge?"), thinking) == "Merge?"
    assert asked(says("Merge?", key="m1"), says("Done.", key="m2")) is None


def test_string_content():
    record = says("")
    record["message"]["content"] = "Merge?"
    assert asked(record) == "Merge?"


@pytest.mark.parametrize(
    "records",
    [
        [],
        [says("Merge?", stop="tool_use")],
        [says("Merge?", stop=None)],
        [says("Merge?", isSidechain=True)],
        [says("Rate limited, retry?", isApiErrorMessage=True)],
        [says("Merge?"), user("yes")],
        [says("Merge?"), user([{"type": "tool_result", "content": "x"}])],
        [{"type": "assistant", "message": None}],
    ],
)
def test_no_open_question(records):
    assert asked(*records) is None


def test_later_records_of_other_kinds_do_not_answer_it():
    noise = [{"type": "system", "subtype": "turn_duration"}, user(isSidechain=True)]
    assert asked(says("Merge?"), *noise) == "Merge?"


def test_the_newest_transcript_of_the_worktree_is_read(tmp_path, monkeypatch):
    monkeypatch.setenv("CLAUDE_PROJECTS_DIR", str(tmp_path))
    worktree = la.Path("/w/repo/.worktrees/issue-7")
    assert la.newest_transcript(worktree) is None
    folder = tmp_path / "-w-repo--worktrees-issue-7"
    folder.mkdir()
    for age, name in enumerate(("new", "old")):
        path = folder / f"{name}.jsonl"
        path.write_text(json.dumps(says(f"{name}?")) + "\n")
        os.utime(path, (1000 - age, 1000 - age))
    newest = la.newest_transcript(worktree)
    assert la.read(newest).text == "new?"


def test_only_the_end_of_a_long_transcript_is_read(tmp_path, monkeypatch):
    monkeypatch.setattr(la, "TAIL_BYTES", 400)
    path = tmp_path / "t.jsonl"
    old = [json.dumps(user("x" * 300)) for _ in range(5)]
    path.write_text("\n".join([*old, json.dumps(says("Merge?"))]) + "\n")
    assert la.read(path).text == "Merge?"
    monkeypatch.setattr(la, "TAIL_BYTES", 40)
    assert la.read(path) is None, "the record is longer than what is read"


def test_transcripts_are_under_home_by_default(tmp_path, monkeypatch):
    monkeypatch.delenv("CLAUDE_PROJECTS_DIR", raising=False)
    monkeypatch.setenv("HOME", str(tmp_path))
    found = la.transcripts_dir(la.Path("/w/repo/.worktrees/issue-7"))
    assert found == tmp_path / ".claude/projects/-w-repo--worktrees-issue-7"
