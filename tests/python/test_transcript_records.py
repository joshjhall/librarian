"""Unit tests for plugins/workflow/scripts/transcript_records.py (#1575).

The reader's own cases come first. The second half runs the inputs that used to
crash a tool or lose its data through each tool that reads transcripts, so a tool
that goes back to its own read loop fails here.
"""

from __future__ import annotations

import datetime
import json

import pytest
from conftest import load_tool
from transcripts import assistant, usage, write_session, write_spawn

SCRIPTS = "plugins/workflow/scripts"
reader = load_tool(f"{SCRIPTS}/transcript_records.py")
engine = load_tool(f"{SCRIPTS}/token_attribute_engine.py")
adoption = load_tool(f"{SCRIPTS}/delegation-adoption.py")
spawn_prefix = load_tool(f"{SCRIPTS}/measure-spawn-prefix.py")

# Everything str.splitlines() splits on that JSON allows raw inside a string.
RAW_SEPARATORS = ["\u2028", "\u2029", "\u0085"]


def read_bytes(tmp_path, data: bytes) -> list:
    path = tmp_path / "t.jsonl"
    path.write_bytes(data)
    return list(reader.iter_records(path))


# --- the reader ----------------------------------------------------------------


def test_junk_and_blank_lines_are_skipped(tmp_path):
    assert read_bytes(tmp_path, b'{"n": 1}\n{"trunc\n\n \n{"n": 2}\n') == [
        {"n": 1},
        {"n": 2},
    ]


NON_OBJECTS = ["42", "[1, 2]", '"text"', "null", "true"]


@pytest.mark.parametrize("line", NON_OBJECTS)
def test_json_that_is_not_an_object_is_skipped(tmp_path, line):
    data = f'{{"n": 1}}\n{line}\n{{"n": 2}}\n'.encode()
    assert read_bytes(tmp_path, data) == [{"n": 1}, {"n": 2}]


def test_last_line_needs_no_newline(tmp_path):
    assert read_bytes(tmp_path, b'{"n": 1}\n{"n": 2}') == [{"n": 1}, {"n": 2}]


def test_crlf_lines_are_read(tmp_path):
    assert read_bytes(tmp_path, b'{"n": 1}\r\n{"n": 2}\r\n') == [{"n": 1}, {"n": 2}]


def test_unreadable_transcript_warns_and_yields_nothing(tmp_path, capsys):
    assert list(reader.iter_records(tmp_path / "gone.jsonl")) == []
    assert "warning: unreadable" in capsys.readouterr().err


# "é" is 2 bytes, "€" 3 and "😀" 4: cut after every byte but the last.
@pytest.mark.parametrize(
    ("char", "kept"), [("é", 1), ("€", 1), ("€", 2), ("😀", 1), ("😀", 2), ("😀", 3)]
)
def test_cut_multibyte_character_keeps_the_complete_records(tmp_path, char, kept):
    cut = b'{"s": "' + char.encode()[:kept]
    assert read_bytes(tmp_path, b'{"n": 1}\n{"n": 2}\n' + cut) == [{"n": 1}, {"n": 2}]


def test_undecodable_byte_inside_a_complete_record_keeps_the_record(tmp_path):
    assert read_bytes(tmp_path, b'{"s": "a\xffb"}\n') == [{"s": "a\ufffdb"}]


@pytest.mark.parametrize("sep", RAW_SEPARATORS, ids=ascii)
def test_raw_separator_inside_a_string_is_one_record(tmp_path, sep):
    line = json.dumps({"s": f"a{sep}b"}, ensure_ascii=False)
    assert read_bytes(tmp_path, f"{line}\n".encode()) == [{"s": f"a{sep}b"}]


def test_tail_reads_only_the_end_and_drops_the_cut_line(tmp_path):
    path = tmp_path / "t.jsonl"
    path.write_bytes(b'{"n": 1}\n{"n": 2}\n{"n": 3}\n')
    assert list(reader.iter_records(path, tail_bytes=13)) == [{"n": 3}]
    whole = [{"n": 1}, {"n": 2}, {"n": 3}]
    assert list(reader.iter_records(path, tail_bytes=1000)) == whole
    assert list(reader.iter_records(path)) == whole


# --- through each tool ---------------------------------------------------------


def record(n: int, text: str = "") -> str:
    """One raw line that every tool below counts exactly once.

    It is billed (measure-spawn-prefix counts it as a turn) and carries a tool
    result above delegation-adoption's size floor.
    """
    size = adoption.RESULT_FLOOR_TOKENS * adoption.CHARS_PER_TOKEN
    block = {
        "type": "tool_result",
        "tool_use_id": f"u{n}",
        "content": text + "x" * size,
    }
    message = {"id": f"m{n}", "role": "user", "content": [block], "usage": usage(10)}
    return json.dumps({"type": "user", "message": message}, ensure_ascii=False)


def count_turns(root) -> int:
    (path,) = engine.main_sessions(root)
    return len(engine.iter_turns(path, datetime.timezone.utc))


def count_opportunities(root) -> int:
    return len(list(adoption.iter_opportunities(root)))


def count_spawn_turns(root) -> int:
    return sum(spawn["turns"] for spawn in spawn_prefix.iter_spawns(root))


each_tool = pytest.mark.parametrize(
    ("write", "count"),
    [
        pytest.param(write_session, count_turns, id="token_attribute_engine"),
        pytest.param(write_session, count_opportunities, id="delegation-adoption"),
        pytest.param(write_spawn, count_spawn_turns, id="measure-spawn-prefix"),
    ],
)


@each_tool
def test_tool_survives_a_cut_multibyte_character(tmp_path, write, count):
    path = write(tmp_path, [])
    whole = f"{record(1)}\n{record(2)}\n".encode()
    path.write_bytes(whole + b'{"s": "' + "€".encode()[:2])
    assert count(tmp_path) == 2


@each_tool
@pytest.mark.parametrize("sep", RAW_SEPARATORS, ids=ascii)
def test_tool_counts_a_record_with_a_raw_separator(tmp_path, write, count, sep):
    path = write(tmp_path, [])
    path.write_bytes(f"{record(1)}\n{record(2, sep)}\n".encode())
    assert count(tmp_path) == 2


@each_tool
@pytest.mark.parametrize("line", NON_OBJECTS)
def test_tool_skips_json_that_is_not_an_object(tmp_path, write, count, line):
    path = write(tmp_path, [])
    path.write_bytes(f"{record(1)}\n{line}\n{record(2)}\n".encode())
    assert count(tmp_path) == 2


@pytest.mark.parametrize("sep", RAW_SEPARATORS, ids=ascii)
def test_delegation_return_value_keeps_a_raw_separator(tmp_path, sep):
    # delegation-adoption's second read site: dropping the last record would
    # score the spawn on its earlier message.
    answers = [assistant("m1", "earlier"), assistant("m2", f"final{sep}answer")]
    lines = [json.dumps(answer, ensure_ascii=False) for answer in answers]
    path = write_spawn(tmp_path, [])
    path.write_bytes("\n".join(lines).encode())
    assert adoption._return_value(path) == f"final{sep}answer"
