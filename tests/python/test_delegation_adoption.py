"""Unit tests for plugins/workflow/scripts/delegation-adoption.py (#1414).

The tool's headline result is a ZERO, so the regression to fear is a
correct-looking one: every spawn filed in the wrong bucket, or a denominator
that quietly lost rows. Unreadable and undecodable transcripts are covered for
every reader at once in test_transcript_records.py.
"""

from __future__ import annotations

import json
import time

import pytest
from conftest import load_tool
from transcripts import assistant, result, write_session, write_spawn

adoption = load_tool("plugins/workflow/scripts/delegation-adoption.py")

FLOOR_CHARS = adoption.RESULT_FLOOR_TOKENS * adoption.CHARS_PER_TOKEN


def spawn(root, name, *, agent_type="general-purpose", harness=False, records=()):
    """One spawn transcript plus its sidecar; harness ones sit under workflows/."""
    folder = "workflows/wf_abc" if harness else "wf"
    path = write_spawn(root, records or [assistant("m1", "answer")], name, folder)
    path.with_suffix(".meta.json").write_text(json.dumps({"agentType": agent_type}))
    return path


# --- harness or direct ---------------------------------------------------------


@pytest.mark.parametrize(
    ("relpath", "harness"),
    [
        ("proj/sess/subagents/workflows/wf_abc/agent-1.jsonl", True),
        ("proj/sess/subagents/agent-1.jsonl", False),
        # A segment, never a substring: a worktree named for the workflow plugin
        # must not turn its direct spawns into harness traffic.
        ("my-workflows-notes/sess/subagents/agent-1.jsonl", False),
        ("proj/sess/subagents/workflows.jsonl", False),
    ],
)
def test_harness_is_a_workflows_path_segment(tmp_path, relpath, harness):
    assert adoption._is_harness(tmp_path / relpath, tmp_path) is harness


def test_directories_above_the_root_do_not_decide_the_kind(tmp_path):
    root = tmp_path / "workflows" / "corpus"
    spawn(root, "agent-1")
    assert [s["kind"] for s in adoption.iter_spawns(root)] == ["direct"]


def test_a_path_outside_the_root_is_not_harness(tmp_path):
    outside = tmp_path / "workflows" / "agent-1.jsonl"
    assert adoption._is_harness(outside, tmp_path / "corpus") is False


def test_iter_spawns_describes_each_transcript(tmp_path):
    direct = spawn(tmp_path, "agent-d")
    harness = spawn(tmp_path, "agent-h", agent_type="reviewer", harness=True)
    (direct.parent / "journal.jsonl").write_text('{"journal": true}\n')
    assert list(adoption.iter_spawns(tmp_path)) == [
        {
            "file": "proj/sess/subagents/wf/agent-d.jsonl",
            "agent_type": "general-purpose",
            "kind": "direct",
            "path": direct,
        },
        {
            "file": "proj/sess/subagents/workflows/wf_abc/agent-h.jsonl",
            "agent_type": "reviewer",
            "kind": "harness",
            "path": harness,
        },
    ]


# --- the sidecar ---------------------------------------------------------------


@pytest.mark.parametrize(
    ("meta", "expected"),
    [
        ('{"agentType": "Explore"}', "Explore"),
        ('{"subagent_type": "Explore"}', "Explore"),
        ('{"agentType": "Plan", "subagent_type": "Explore"}', "Plan"),
        ('{"agentType": "", "subagent_type": "Explore"}', "Explore"),
        ("{}", "(unknown)"),
        # Valid JSON with no .get() must not abort the scan.
        ("[1, 2, 3]", "(unknown)"),
        ("42", "(unknown)"),
        ("null", "(unknown)"),
        ("{not json", "(unknown)"),
        ("", "(unknown)"),
    ],
)
def test_agent_type_from_the_sidecar(tmp_path, meta, expected):
    (tmp_path / "agent.meta.json").write_text(meta)
    assert adoption._agent_type(tmp_path / "agent.jsonl") == expected


def test_agent_type_without_a_sidecar(tmp_path):
    assert adoption._agent_type(tmp_path / "agent.jsonl") == "(unknown)"


# --- message content -----------------------------------------------------------

TEXT_BLOCK = {"type": "text", "text": "hello"}


@pytest.mark.parametrize(
    ("record", "expected"),
    [
        ({"message": {"content": [TEXT_BLOCK]}}, [TEXT_BLOCK]),
        ({"message": {"content": "hello"}}, [TEXT_BLOCK]),
        ({"message": {"content": ""}}, []),
        ({"message": {"content": 42}}, []),
        ({"message": {"content": {}}}, []),
        ({"message": {"content": None}}, []),
        ({"message": {}}, []),
        ({"message": None}, []),
        ({}, []),
    ],
)
def test_blocks_normalizes_every_content_shape(record, expected):
    assert adoption._blocks(record) == expected


@pytest.mark.parametrize(
    ("content", "expected"),
    [
        ("plain", "plain"),
        ([TEXT_BLOCK], '[{"type": "text", "text": "hello"}]'),
        (None, "null"),
    ],
)
def test_text_of_flattens_a_tool_result(content, expected):
    assert adoption._text_of({"content": content}) == expected


# --- opportunities -------------------------------------------------------------


def turns(count: int) -> list:
    return [assistant(f"m{n}", "t") for n in range(count)]


def test_main_sessions_exclude_subagent_transcripts(tmp_path):
    # What a subagent read is the volume a delegation keeps OUT of the parent.
    second = write_session(tmp_path, turns(1), "b")
    first = write_session(tmp_path, turns(1), "a")
    write_spawn(tmp_path, [result("u1", FLOOR_CHARS)])
    write_session(tmp_path, turns(1), "loose", project="subagents")
    assert adoption.main_sessions(tmp_path) == [first, second]


def test_opportunity_is_tokens_times_turns_resident(tmp_path):
    write_session(tmp_path, [*turns(2), result("u1", 12_000), *turns(20)])
    assert list(adoption.iter_opportunities(tmp_path)) == [
        {
            "session": "proj",
            "tokens": 3_000,
            "turns_resident": 21,
            "product": 63_000,
        }
    ]


@pytest.mark.parametrize(("chars", "count"), [(FLOOR_CHARS - 1, 0), (FLOOR_CHARS, 1)])
def test_result_floor_is_inclusive(tmp_path, chars, count):
    write_session(tmp_path, [result("u1", chars), *turns(50)])
    assert len(list(adoption.iter_opportunities(tmp_path))) == count


def test_only_tool_results_are_opportunities(tmp_path):
    write_session(tmp_path, [assistant("m1", "x" * FLOOR_CHARS), *turns(50)])
    assert list(adoption.iter_opportunities(tmp_path)) == []


def test_every_result_in_one_record_is_sized(tmp_path):
    record = result("u1", FLOOR_CHARS)
    record["message"]["content"] *= 2
    write_session(tmp_path, [record])
    assert len(list(adoption.iter_opportunities(tmp_path))) == 2


def test_opportunities_report_counts_products_not_sizes(tmp_path, capsys):
    # The bigger result is resident for one turn and stays under the break-even;
    # the smaller one is resident for 21 and clears it.
    write_session(tmp_path, [result("u1", 40_000)], "big")
    write_session(tmp_path, [result("u2", 12_000), *turns(20)], "small")
    adoption.cmd_opportunities(tmp_path)
    assert capsys.readouterr().out == (
        "break-even             24,650 tokens (tok x turns)\n"
        "results >= 2,000 tok     2\n"
        "  clearing break-even  1 (50%)\n"
        "  across sessions      1\n"
        "\nlargest: 3,000 tok resident 21 turns = 63,000\n"
    )


@pytest.mark.parametrize(("over", "clearing"), [(0, 0), (1, 1)])
def test_a_product_equal_to_the_break_even_does_not_clear(
    tmp_path, capsys, over, clearing
):
    tokens = adoption.BREAK_EVEN_TOKENS + over
    write_session(tmp_path, [result("u1", tokens * adoption.CHARS_PER_TOKEN)])
    adoption.cmd_opportunities(tmp_path)
    out = capsys.readouterr().out
    assert f"clearing break-even  {clearing} " in out
    assert ("largest:" in out) is bool(clearing)


def test_no_result_above_the_floor_is_said_in_words(tmp_path, capsys):
    write_session(tmp_path, [result("u1", 400), *turns(50)])
    adoption.cmd_opportunities(tmp_path)
    out = capsys.readouterr().out
    assert out.startswith("no inline tool results at or above 2,000 tokens")


# --- anchors -------------------------------------------------------------------


@pytest.mark.parametrize(
    "text",
    [
        "Found it at plugins/workflow/scripts/config.sh:41, the default is unset.",
        # pytest and mypy put a colon straight after the line number.
        "Found it in src/app.py:42: the assertion fails",
        # ripgrep --vimgrep, and many linters: file:line:col.
        "Traced to pkg/mod.py:42:5 in the vimgrep output",
        "The fix is (src/app.py:42) per the trace",
        '"src/app.py:42"',
        "[src/app.py:42](link)",
        "see\nsrc/app.py:42\nfor detail",
        "/abs/path/app.py:42",
        "./app.py:42",
        "../lib/app.py:42",
        # A rejected token must not end the scan. One case per rejecting arm.
        "See https://example.com/docs, the fix is in src/app.py:42 upstream",
        "Loaded from //cdn.example.com/lib/app.js:12 but see src/app.py:42",
        "Mirrored at example.com/org/src/app.py:42 from src/app.py:42",
        "It calls database.io:5432 and the bug is in src/app.py:42",
    ],
)
def test_a_path_and_line_is_an_anchor(text):
    assert adoption._has_anchor(text) is True


@pytest.mark.parametrize(
    "text",
    [
        "",
        "I read many files and here is everything I saw with no citations",
        "src/app.py has the bug",
        "src/app.py:main",
        # No separator, so nothing tells a file from a host.
        "config.sh:41",
        "The service listens on database.io:5432 in prod",
        # No source extension is a number.
        "The artifact is deployed at build/app.v2:8080 now",
        # A link is not a citation, however it is spelled. Each path ends in a
        # real source extension, so only the URL guards can reject it.
        "at https://github.com/org/repo/blob/main/src/app.py:42 upstream",
        "Loaded from //cdn.example.com/lib/app.js:12 at runtime",
        "Upstream at example.com/org/repo/blob/main/src/app.py:42 has it",
        "See api.example.com:8080/v1/src/app.py:42 for detail",
        # Wrapped, the first character is not the host's.
        "Upstream (example.com/org/src/app.py:42) is the source",
        "Loaded from (//cdn.example.com/lib/app.js:12) at runtime",
    ],
)
def test_not_an_anchor(text):
    assert adoption._has_anchor(text) is False


def test_anchor_scan_is_linear_on_a_long_dotted_token():
    # Measured on this token: 0.4 ms, against 8.5 s when both sides of the slash
    # can match dots. The bound fails the slow spelling with room for a busy box.
    token = "a" * 20_000 + "/" + "b." * 20_000 + "c"
    start = time.perf_counter()
    assert adoption._has_anchor(token) is False
    assert time.perf_counter() - start < 3


# --- the return value ----------------------------------------------------------


def user(text: str) -> dict:
    return {"type": "user", "message": {"role": "user", "content": text}}


@pytest.mark.parametrize(
    ("records", "expected"),
    [
        ([assistant("m1", "first"), assistant("m2", "last")], "last"),
        ([assistant("m1", [TEXT_BLOCK])], "hello"),
        ([assistant("m1", [TEXT_BLOCK, {"type": "tool_use"}])], "hello"),
        # A blank closing turn is not the answer.
        ([assistant("m1", "answer"), assistant("m2", " \n")], "answer"),
        ([assistant("m1", "answer"), user("thanks")], "answer"),
        ([user("investigate")], None),
        ([assistant("m1", [{"type": "text"}])], None),
    ],
)
def test_return_value_is_the_last_assistant_text(tmp_path, records, expected):
    path = write_spawn(tmp_path, records)
    assert adoption._return_value(path) == expected


# --- reports -------------------------------------------------------------------


def test_adoption_report_splits_the_kinds(tmp_path, capsys):
    spawn(tmp_path, "agent-1")
    spawn(tmp_path, "agent-2", agent_type="reviewer", harness=True)
    spawn(tmp_path, "agent-3", agent_type="reviewer", harness=True)
    adoption.cmd_adoption(list(adoption.iter_spawns(tmp_path)))
    assert capsys.readouterr().out == (
        "spawns total           3\n"
        "  harness (workflow.js) 2\n"
        "  direct  (Agent tool)  1\n"
        "\nper-agent-type (harness / direct):\n"
        f"  {'reviewer':<40}     2 / 0    \n"
        f"  {'general-purpose':<40}     0 / 1    \n"
        "\ndelegated investigations (direct spawns): 1\n"
    )


def test_adoption_report_states_a_zero_in_words(tmp_path, capsys):
    spawn(tmp_path, "agent-1", harness=True)
    adoption.cmd_adoption(list(adoption.iter_spawns(tmp_path)))
    out = capsys.readouterr().out
    assert "delegated investigations (direct spawns): 0\nNONE." in out


def ac5_rows(root, capsys) -> list[list[str]]:
    adoption.cmd_ac5(list(adoption.iter_spawns(root)))
    table = capsys.readouterr().out.split("\n\n")[0].splitlines()
    return [line.split() for line in table[1:]]


def test_ac5_scores_size_and_anchor_per_direct_spawn(tmp_path, capsys):
    spawn(tmp_path, "agent-1", records=[assistant("m1", "at src/app.py:42 yes")])
    spawn(tmp_path, "agent-2", records=[assistant("m1", "x" * 4_000)])
    # Killed before answering: neither a dump nor a zero-token conclusion.
    spawn(tmp_path, "agent-3", records=[user("investigate")])
    spawn(tmp_path, "agent-4", harness=True)
    assert ac5_rows(tmp_path, capsys) == [
        ["general-purpose", "5", "yes"],
        ["general-purpose", "1,000", "no"],
        ["general-purpose", "n/a", "n/a"],
    ]


def test_ac5_without_a_direct_spawn_is_untested(tmp_path, capsys):
    spawn(tmp_path, "agent-1", harness=True)
    adoption.cmd_ac5(list(adoption.iter_spawns(tmp_path)))
    assert "AC5 is UNTESTED here" in capsys.readouterr().out


# --- main ----------------------------------------------------------------------


@pytest.mark.parametrize(
    ("argv", "report"),
    [
        ([], "spawns total"),
        (["adoption"], "spawns total"),
        (["ac5"], "agent_type"),
        (["opportunities"], "no inline tool results"),
    ],
)
def test_main_dispatches_each_subcommand(tmp_path, run_main, argv, report):
    spawn(tmp_path, "agent-1")
    write_session(tmp_path, turns(1))
    rc, out, err = run_main(adoption, [*argv, "--root", str(tmp_path)])
    assert (rc, err) == (0, "")
    assert out.startswith(report)


@pytest.mark.parametrize("subcommand", ["adoption", "ac5"])
def test_no_spawns_is_an_absent_measurement(tmp_path, run_main, subcommand):
    write_session(tmp_path, turns(1))
    rc, out, err = run_main(adoption, [subcommand, "--root", str(tmp_path)])
    assert (rc, out) == (3, "")
    assert "ABSENT measurement, not a measured zero" in err


def test_opportunities_needs_no_spawn(tmp_path, run_main):
    # The denominator is what makes a zero mean something, so it must survive a
    # corpus with no spawns at all.
    write_session(tmp_path, [result("u1", 12_000), *turns(20)])
    rc, out, _ = run_main(adoption, ["opportunities", "--root", str(tmp_path)])
    assert rc == 0
    assert "clearing break-even  1 " in out


def test_opportunities_without_a_session_exits_three(tmp_path, run_main):
    spawn(tmp_path, "agent-1")
    rc, out, err = run_main(adoption, ["opportunities", "--root", str(tmp_path)])
    assert (rc, out) == (3, "")
    assert "no session transcripts" in err


def test_missing_root_exits_three(tmp_path, run_main):
    rc, out, err = run_main(adoption, ["--root", str(tmp_path / "gone")])
    assert (rc, out) == (3, "")
    assert "no transcript root" in err


def test_root_defaults_to_the_home_transcripts(tmp_path, run_main, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    spawn(tmp_path / ".claude" / "projects", "agent-1")
    rc, out, _ = run_main(adoption, [])
    assert rc == 0
    assert "spawns total           1\n" in out


def test_old_python_is_refused(monkeypatch):
    monkeypatch.setattr(adoption.sys, "version_info", (3, 10, 4))
    with pytest.raises(SystemExit) as refused:
        adoption.main([])
    assert "needs Python >= 3.11, got 3.10.4" in str(refused.value)
