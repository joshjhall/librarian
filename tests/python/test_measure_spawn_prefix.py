"""Unit tests for plugins/workflow/scripts/measure-spawn-prefix.py (#1414).

docs/verification/subagent-prefix-e2e-787.md and the delegation break-even are
derived from these figures, so the cases pin exact numbers. Unreadable and
undecodable transcripts are covered for every reader at once in
test_transcript_records.py.
"""

from __future__ import annotations

import datetime

import pytest
from conftest import load_tool
from transcripts import assistant, usage, write_spawn

prefix = load_tool("plugins/workflow/scripts/measure-spawn-prefix.py")

T0 = datetime.datetime(2026, 9, 1, 10, 0, 0, tzinfo=datetime.timezone.utc)
HIT = {"cached": 11_000, "written": 18_000}
MISS = {"cached": 0, "written": 30_000}


def row(agent_type="narrow", *, cached=0, written=0, turns=1, **fields) -> dict:
    """One iter_spawns record, billed ``turns`` times at its full prefix."""
    size = cached + written
    return {
        "agent_type": agent_type,
        "prefix": size,
        "cached": cached,
        "written": written,
        "turns": turns,
        "cache_read": cached * turns,
        "input_total": size * turns,
        "prompt_tokens_est": 0,
        "session": None,
        "started": None,
        **fields,
    }


def at(seconds: float, session="A", **fields) -> dict:
    """A row whose first billed turn is ``seconds`` after T0."""
    started = T0 + datetime.timedelta(seconds=seconds)
    return row(session=session, started=started, **{**HIT, **fields})


def labelled(out: str, label: str) -> str:
    """The value printed after ``label``, on the one line that carries it."""
    (line,) = [text for text in out.splitlines() if text.strip().startswith(label)]
    return line.strip().removeprefix(label).strip()


# --- reading one record --------------------------------------------------------


@pytest.mark.parametrize(
    ("record", "expected"),
    [
        ({"message": {"usage": {"input_tokens": 1}}}, {"input_tokens": 1}),
        ({"usage": {"input_tokens": 2}}, {"input_tokens": 2}),
        ({"message": {}, "usage": {"input_tokens": 3}}, {"input_tokens": 3}),
        ({"message": None}, {}),
        ({}, {}),
    ],
)
def test_usage_sits_under_message_or_at_the_top(record, expected):
    assert prefix._usage(record) == expected


@pytest.mark.parametrize(
    ("raw", "expected"),
    [
        ("2026-09-01T10:00:00Z", T0),
        ("2026-09-01T10:00:00.000Z", T0),
        ("2026-09-01T12:00:00+02:00", T0),
        ("yesterday", None),
        ("", None),
        (None, None),
        (1_756_720_800, None),
    ],
)
def test_parse_ts(raw, expected):
    assert prefix._parse_ts(raw) == expected


@pytest.mark.parametrize(
    ("meta", "expected"),
    [
        ('{"agentType": "Explore"}', "Explore"),
        ('{"subagent_type": "Explore"}', "Explore"),
        ("{}", "(unknown)"),
        # Valid JSON with no .get() must not abort the scan.
        ("[1, 2, 3]", "(unknown)"),
        ("42", "(unknown)"),
        ('"text"', "(unknown)"),
        ("not json", "(unknown)"),
        (None, "(unknown)"),
    ],
)
def test_agent_type_from_the_sidecar(tmp_path, meta, expected):
    if meta is not None:
        (tmp_path / "agent.meta.json").write_text(meta)
    assert prefix._agent_type(tmp_path / "agent.jsonl") == expected


# --- one transcript ------------------------------------------------------------


def prompt(content) -> dict:
    return {"type": "user", "message": {"role": "user", "content": content}}


def only_spawn(tmp_path) -> dict:
    (found,) = prefix.iter_spawns(tmp_path)
    return found


def test_spawn_totals_and_first_turn(tmp_path):
    records = [
        prompt("x" * 400),
        assistant("m1", ts="2026-09-01T10:00:00Z", use=usage(100, fresh=2, created=50)),
        assistant("m2", ts="2026-09-01T10:01:00Z", use=usage(150, fresh=3, created=7)),
    ]
    write_spawn(tmp_path, records)
    assert only_spawn(tmp_path) == {
        "file": "proj/sess/subagents/wf/agent-one.jsonl",
        "agent_type": "(unknown)",
        "prefix": 152,
        "cached": 100,
        "written": 50,
        "turns": 2,
        "cache_read": 250,
        "input_total": 312,
        "prompt_tokens_est": 100,
        "session": "s1",
        "started": T0,
    }


def test_the_first_billed_turn_gives_the_identity(tmp_path):
    # A spawn's place in a barrier is when it was billed, not when its file
    # opened, so the unbilled record's earlier time must not be used.
    unbilled = assistant("m0", ts="2026-09-01T09:50:00Z", use=usage())
    unbilled["sessionId"] = "other"
    billed = assistant("m1", ts="2026-09-01T10:00:00Z", use=usage(10))
    write_spawn(tmp_path, [unbilled, billed])
    found = only_spawn(tmp_path)
    assert (found["session"], found["started"], found["turns"]) == ("s1", T0, 1)


@pytest.mark.parametrize(
    ("records", "tokens"),
    [
        ([prompt("x" * 40), prompt("x" * 4_000)], 10),
        # A block list is sized by its JSON: 33 characters here.
        ([prompt([{"type": "text", "text": "hey"}])], 8),
        ([], 0),
    ],
)
def test_prompt_size_is_the_first_user_message(tmp_path, records, tokens):
    write_spawn(tmp_path, [*records, assistant("m1", use=usage(10)), prompt("late")])
    assert only_spawn(tmp_path)["prompt_tokens_est"] == tokens


def test_top_level_usage_is_billed(tmp_path):
    write_spawn(tmp_path, [{"type": "assistant", "usage": usage(11_000)}])
    assert only_spawn(tmp_path)["prefix"] == 11_000


def test_unbilled_and_journal_files_are_not_spawns(tmp_path):
    write_spawn(tmp_path, [prompt("never answered")], "agent-unbilled")
    write_spawn(tmp_path, [assistant("m1", use=usage(10))], "journal")
    assert list(prefix.iter_spawns(tmp_path)) == []


# --- summary -------------------------------------------------------------------


@pytest.mark.parametrize(
    ("count", "fraction", "expected"),
    [
        # Where n * fraction is an integer, one rank too high returns the max.
        (10, 0.9, 9),
        (100, 0.9, 90),
        (4, 0.5, 2),
        (4, 0.9, 4),
        (1, 0.9, 1),
        (5, 0.0, 1),
        (5, 1.0, 5),
    ],
)
def test_percentile_is_nearest_rank(count, fraction, expected):
    descending = list(range(count, 0, -1))
    assert prefix._percentile(descending, fraction) == expected


def test_summary_report(capsys):
    prefix.cmd_summary(
        [
            row(cached=11_000, written=17_000, turns=3),
            row(cached=11_000, written=19_000),
            row(written=29_000),
            row("broad", written=31_000),
        ]
    )
    assert capsys.readouterr().out == (
        "spawns                 4\n"
        "prefix min             28,000\n"
        "prefix median          29,500\n"
        "prefix p90             31,000\n"
        "prefix max             31,000\n"
        "total subagent turns   6\n"
        "subagent cache_read    44,000\n"
        "prefix x turns         174,000\n"
        "prefix share of input  100.0% (upper bound)\n"
        "one-shot spawn cost    118,000\n"
        "\nper-agent-type prefix (median):\n"
        f"  {'broad':<40} n=1    31,000\n"
        f"  {'narrow':<40} n=3    29,000\n"
    )


@pytest.mark.parametrize(
    ("input_total", "expected"),
    [
        # 200 = prefix x turns throughout.
        (400, "50.0% (upper bound)"),
        (200, "100.0% (upper bound)"),
        (
            110,
            ">100% (bound 181.8%) — prefix x turns exceeds measured input; "
            "short transcripts",
        ),
    ],
)
def test_share_of_input_is_qualified_as_a_bound(capsys, input_total, expected):
    prefix.cmd_summary([row(written=100, turns=2, input_total=input_total)])
    out = capsys.readouterr().out
    assert labelled(out, "prefix share of input") == expected


# --- split ---------------------------------------------------------------------


def test_split_report_weights_reads_and_writes(capsys):
    prefix.cmd_split(
        [
            row(cached=11_000, written=17_000, prompt_tokens_est=1_234),
            row(cached=11_000, written=19_000),
            row(written=29_000),
            row("broad", written=31_000),
        ]
    )
    out = capsys.readouterr().out
    assert [line.split() for line in out.splitlines()[:3]] == [
        ["agent_type", "cached", "written", "prompt~"],
        ["narrow", "11,000", "17,000", "1,234"],
        ["narrow", "11,000", "19,000", "0"],
    ]
    # cached 0.1 x 22,000 = 2,200; written 1.25 x 96,000 = 120,000.
    assert labelled(out, "cached  median") == "5,500"
    assert labelled(out, "written median") == "24,000"
    assert labelled(out, "median weighted tokens") == "30,550"
    assert labelled(out, "cached share") == "1.8%"
    assert labelled(out, "written share") == "98.2%"


def test_split_without_any_cache_traffic_prints_no_share(capsys):
    # A spawn billed on plain input tokens alone: the shares would divide by 0.
    prefix.cmd_split([row(prefix=100)])
    assert "share" not in capsys.readouterr().out


# --- cache ---------------------------------------------------------------------


def test_cache_report_prices_the_miss(capsys):
    prefix.cmd_cache(
        [
            row(cached=11_000, written=17_000),
            row(cached=11_000, written=19_000),
            row(written=29_000),
            row(written=31_000),
        ]
    )
    assert capsys.readouterr().out == (
        "spawns                4\n"
        "cache HIT             2  (50%)\n"
        "cache MISS            2  (50%)\n"
        "\nmean cache_creation on HIT   18,000\n"
        "mean cache_creation on MISS  30,000\n"
        "implied shared block         12,000 tokens\n"
        "\ncost of shared block, HIT    1,200 tok-equiv\n"
        "cost of shared block, MISS   15,000 tok-equiv\n"
        "miss penalty per spawn       13,800 tok-equiv (12x)\n"
        "total penalty paid           27,600 tok-equiv\n"
    )


@pytest.mark.parametrize("hit_written", [30_000, 50_000])
def test_a_miss_group_that_wrote_no_more_is_not_priced(capsys, hit_written):
    # Without the guard an inverted sample prints negative token counts.
    prefix.cmd_cache([row(cached=11_000, written=hit_written), row(**MISS)])
    out = capsys.readouterr().out
    assert labelled(out, "implied shared block").startswith("n/a")
    assert "tok-equiv" not in out


@pytest.mark.parametrize(
    ("sample", "hits", "misses"),
    [(HIT, "1  (100%)", "0  (0%)"), (MISS, "0  (0%)", "1  (100%)")],
)
def test_one_sided_sample_is_not_priced(capsys, sample, hits, misses):
    prefix.cmd_cache([row(**sample)])
    out = capsys.readouterr().out
    assert labelled(out, "cache HIT") == hits
    assert labelled(out, "cache MISS") == misses
    assert "need both hits and misses" in out
    assert "tok-equiv" not in out


# --- barriers ------------------------------------------------------------------


def shape(barriers) -> list:
    """Each barrier as (session, member offsets from T0, gap before it)."""
    return [
        (
            barrier[0]["session"],
            [(member["started"] - T0).total_seconds() for member in barrier],
            barrier[0]["gap_before"],
        )
        for barrier in barriers
    ]


@pytest.mark.parametrize(
    ("spawns", "expected"),
    [
        ([], []),
        ([at(0)], [("A", [0], None)]),
        # The threshold itself is still one fan-out.
        ([at(0), at(20)], [("A", [0, 20], None)]),
        ([at(0), at(20.5)], [("A", [0], None), ("A", [20.5], 20.5)]),
        # Distance is from the predecessor, not from the leader.
        ([at(0), at(15), at(30)], [("A", [0, 15, 30], None)]),
        # The gap runs from the previous barrier's LAST member.
        ([at(0), at(10), at(70)], [("A", [0, 10], None), ("A", [70], 60)]),
        # Overlapping in time, but another session.
        ([at(0), at(2, "B"), at(4)], [("A", [0, 4], None), ("B", [2], None)]),
        ([at(4), at(0)], [("A", [0, 4], None)]),
        # Neither can be placed, and a guess would invent the signal.
        ([at(0), at(1, None), row(session="A")], [("A", [0], None)]),
    ],
)
def test_build_barriers(spawns, expected):
    assert shape(prefix.build_barriers(spawns)) == expected


def test_rank_restarts_in_each_barrier():
    barriers = prefix.build_barriers([at(0), at(1), at(2), at(100), at(101)])
    assert [[member["rank"] for member in b] for b in barriers] == [[0, 1, 2], [0, 1]]


@pytest.mark.parametrize(
    ("misses", "total", "rate"), [(1, 3, "33%"), (0, 2, "0%"), (0, 0, "n/a")]
)
def test_rate_row(misses, total, rate):
    line = prefix._rate_row("label", misses, total)
    assert line.split() == ["label", f"{misses}/{total}", rate]


# --- timing --------------------------------------------------------------------


def timing(capsys, spawns) -> str:
    prefix.cmd_timing(spawns)
    return capsys.readouterr().out


def rates(out: str, heading: str) -> dict[str, str]:
    """``label -> miss/total`` for the rate table under ``heading``."""
    table = out.split(heading)[1].split("rate\n")[1].split("\n\n")[0]
    rows = [line.rsplit(maxsplit=2) for line in table.splitlines()]
    return {label.strip(): counts for label, counts, _rate in rows}


def causes(out: str) -> dict[str, int]:
    """``category -> count`` from the miss-attribution table."""
    table = out.split("miss attribution:\n")[1].split("\n\n")[0]
    rows = [line.split("  (")[0].rsplit(maxsplit=1) for line in table.splitlines()]
    return {name.strip(): int(count) for name, count in rows}


def test_timing_report(capsys):
    # Two fan-outs of session A six minutes apart, and one of B overlapping the
    # first. Leaders miss; followers hit.
    out = timing(
        capsys,
        [
            at(0, **MISS),
            at(4),
            at(8),
            at(360, **MISS),
            at(365),
            at(2, "B", **MISS),
        ],
    )
    assert out == (
        "spawns placed in barriers   6 of 6\n"
        "barriers                    3\n"
        "barrier gap threshold       20s\n\n"
        "rank within barrier (0 = the spawn that opens the fan-out):\n"
        "  rank                      miss/n      rate\n"
        "  0                            3/3      100%\n"
        "  1                            0/2        0%\n"
        "  2                            0/1        0%\n"
        "\nleader miss rate by gap since the session's previous barrier\n"
        "  (TTL is 300s — a pure-TTL cause would step there and\n"
        "   be flat below it):\n"
        "  gap                       miss/n      rate\n"
        "  300-600s                     1/1      100%\n"
        "  cold (session's first)       2/2      100%\n"
        "\nmiss attribution:\n"
        "  leader, session cold start       2  ( 67%)        27,600 tok-equiv\n"
        "  leader, gap >= TTL               1  ( 33%)        13,800 tok-equiv\n"
        "\n  total penalty              41,400 tok-equiv\n"
    )


@pytest.mark.parametrize(
    ("gap", "bucket", "cause"),
    [
        (25, "0-30s", "leader, gap < TTL"),
        (30, "30-60s", "leader, gap < TTL"),
        (60, "60-120s", "leader, gap < TTL"),
        (120, "120-300s", "leader, gap < TTL"),
        (299.5, "120-300s", "leader, gap < TTL"),
        # Both tables must put a gap of exactly the TTL past it.
        (300, "300-600s", "leader, gap >= TTL"),
        (600, "600s+", "leader, gap >= TTL"),
        (86_400, "600s+", "leader, gap >= TTL"),
    ],
)
def test_a_leader_miss_is_bucketed_and_attributed(capsys, gap, bucket, cause):
    out = timing(capsys, [at(0), at(gap, **MISS)])
    assert rates(out, "leader miss rate") == {
        bucket: "1/1",
        "cold (session's first)": "0/1",
    }
    assert causes(out) == {cause: 1}


def test_a_follower_miss_is_its_own_cause(capsys):
    out = timing(capsys, [at(0), at(4, **MISS)])
    assert causes(out) == {"follower (within a barrier)": 1}


def test_ranks_past_the_fifth_are_pooled(capsys):
    out = timing(capsys, [*(at(n) for n in range(6)), at(6, **MISS)])
    assert rates(out, "rank within barrier") == {
        "0": "0/1",
        "1": "0/1",
        "2": "0/1",
        "3": "0/1",
        "4": "0/1",
        "5+": "1/2",
    }


def test_timing_counts_what_it_could_not_place(capsys):
    out = timing(capsys, [at(0), row(**HIT), at(1, None)])
    assert labelled(out, "spawns placed in barriers") == "1 of 3"


def test_timing_with_nothing_to_place(capsys):
    out = timing(capsys, [row(**HIT)])
    assert out.startswith("no spawn carries both a sessionId and a timestamp")


def test_timing_without_a_miss(capsys):
    out = timing(capsys, [at(0), at(4)])
    assert out.endswith("miss attribution:\n  no misses in this corpus\n")


@pytest.mark.parametrize(
    "spawns",
    [
        pytest.param([at(0, **MISS), at(4, **MISS)], id="no-hits"),
        pytest.param([at(0, written=50_000), at(4, **MISS)], id="inverted"),
    ],
)
def test_timing_refuses_to_price_an_unsizable_sample(capsys, spawns):
    out = timing(capsys, spawns)
    assert "cost per miss unavailable" in out
    assert "tok-equiv" not in out


# --- main ----------------------------------------------------------------------


@pytest.mark.parametrize(
    ("argv", "report"),
    [
        ([], "prefix median"),
        (["summary"], "prefix median"),
        (["split"], "Billing-weighted first turn"),
        (["cache"], "cache HIT"),
        (["timing"], "spawns placed in barriers"),
    ],
)
def test_main_dispatches_each_subcommand(tmp_path, run_main, argv, report):
    write_spawn(tmp_path, [assistant("m1", use=usage(10))])
    rc, out, err = run_main(prefix, [*argv, "--root", str(tmp_path)])
    assert (rc, err) == (0, "")
    assert report in out


@pytest.mark.parametrize(
    ("folder", "message"),
    [("gone", "no transcript root"), ("empty", "no subagent transcripts")],
)
def test_nothing_to_measure_exits_three(tmp_path, run_main, folder, message):
    (tmp_path / "empty").mkdir()
    rc, out, err = run_main(prefix, ["--root", str(tmp_path / folder)])
    assert (rc, out) == (3, "")
    assert message in err


def test_root_defaults_to_the_home_transcripts(tmp_path, run_main, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    write_spawn(tmp_path / ".claude" / "projects", [assistant("m1", use=usage(10))])
    rc, out, _ = run_main(prefix, [])
    assert rc == 0
    assert labelled(out, "spawns") == "1"


def test_old_python_is_refused(monkeypatch):
    monkeypatch.setattr(prefix.sys, "version_info", (3, 10, 4))
    with pytest.raises(SystemExit) as refused:
        prefix.main([])
    assert "needs Python >= 3.11, got 3.10.4" in str(refused.value)
