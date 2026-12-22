"""Unit tests for plugins/workflow/scripts/token_attribute_reports.py (#1413).

Each report is called directly on a small synthetic transcript tree, and its rows
are read back by column NAME. Exact arithmetic is asserted, because every known
defect in these reports was a plausible wrong number rather than a crash.
"""

from __future__ import annotations

import datetime
import json
import zoneinfo

import pytest
from conftest import load_tool
from transcripts import (
    MODEL,
    TS,
    assistant,
    attachment,
    result,
    tool_use,
    usage,
    write_session,
    write_spawn,
)

rep = load_tool("plugins/workflow/scripts/token_attribute_reports.py")

UTC = datetime.timezone.utc
REPORTS = {
    "debt": rep.cmd_debt,
    "floor": rep.cmd_floor,
    "growth": rep.cmd_growth,
    "prefix": rep.cmd_prefix,
    "bash-class": rep.cmd_bash_class,
    "attachments": rep.cmd_attachments,
}


def window(since=None, until=None):
    def day(n):
        return datetime.datetime(2026, 8, n, tzinfo=UTC) if n else None

    return rep.Window(day(since), day(until))


@pytest.fixture
def report(tmp_path, capsys):
    """Return ``call(name, window) -> rows as dicts``, asserting a 0 exit."""

    def call(name, win=None, tz=UTC) -> list[dict[str, str]]:
        assert REPORTS[name](tmp_path, tz, win or window()) == 0
        lines = capsys.readouterr().out.splitlines()
        (header,) = [ln for ln in lines if ln.startswith("# columns: ")]
        columns = header.removeprefix("# columns: ").split("\t")
        rows = [ln.split("\t") for ln in lines if not ln.startswith("#")]
        # The join is positional: a row of another width is a shifted row.
        assert all(len(row) == len(columns) and all(row) for row in rows)
        return [dict(zip(columns, row, strict=True)) for row in rows]

    return call


def pick(rows, *columns):
    return [tuple(row[c] for c in columns) for row in rows]


# --- shared contract -----------------------------------------------------------


def write_full_corpus(root, ts=TS, name="a"):
    """A tree on which every report has at least one row."""
    write_session(
        root,
        [
            attachment("prompt_snapshot", ts=ts, systemPrompt="x" * 400),
            assistant("m", [tool_use("a", command="ls")], ts=ts, use=usage(100, 5)),
            result("a", 12000, ts=ts),
        ],
        name,
    )
    write_spawn(root, [assistant("s", ts=ts, use=usage(20000))], name)


@pytest.mark.parametrize("name", REPORTS)
def test_rows_lead_with_the_join_key(name, tmp_path, report):
    write_full_corpus(tmp_path)
    rows = report(name, window(since=20))
    assert list(rows[0])[:2] == ["window_start", "model"]
    assert {(r["window_start"], r["model"]) for r in rows} == {
        ("2026-08-20T00:00:00+00:00", MODEL)
    }


@pytest.mark.parametrize("name", REPORTS)
def test_naive_transcript_stamps_are_read_in_tz(name, tmp_path, report):
    write_full_corpus(tmp_path, ts="2026-08-23T22:30:00")
    # Read last: window_start is the earliest stamp of ANY file, not this one's.
    write_full_corpus(tmp_path, ts="2026-08-24T22:30:00", name="z")
    rows = report(name, tz=zoneinfo.ZoneInfo("America/New_York"))
    assert {r["window_start"] for r in rows} == {"2026-08-24T02:30:00+00:00"}


@pytest.mark.parametrize("name", REPORTS)
def test_a_window_excluding_everything_is_absent_not_zero(name, tmp_path, capsys):
    write_full_corpus(tmp_path)
    assert REPORTS[name](tmp_path, UTC, window(since=24)) == 3
    out = capsys.readouterr()
    assert out.out == ""
    assert out.err.startswith("token-attribute: no ")


@pytest.mark.parametrize("name", REPORTS)
def test_an_empty_root_exits_three(name, tmp_path):
    assert REPORTS[name](tmp_path, UTC, window()) == 3


@pytest.mark.parametrize(
    ("name", "column"),
    [("debt", "tool"), ("growth", "model"), ("attachments", "attachment_type")],
)
def test_a_tab_in_a_name_cannot_shift_columns(name, column, tmp_path, report):
    evil = "evil\tname"
    call = assistant("m", [tool_use("a", evil)], model=evil, use=usage(10))
    write_session(tmp_path, [attachment(evil), call, result("a", 12000)])
    assert report(name)[0][column] == "evil name"


COUNTS = {"debt": "results", "growth": "turns", "bash-class": "calls"}
ALL_COUNTS = COUNTS | {"floor": "occurrences", "attachments": "occurrences"}


@pytest.mark.parametrize(("name", "count"), ALL_COUNTS.items())
def test_a_straddling_session_is_windowed(name, count, tmp_path, report):
    records = []
    for day in (20, 25, 27):
        ts, uid = f"2026-08-{day}T09:00:00Z", f"t{day}"
        call = assistant(uid, [tool_use(uid, command="ls")], ts=ts, use=usage(10))
        records += [attachment("memory", ts=ts), call, result(uid, 12000, ts=ts)]
    write_session(tmp_path, records)
    rows = report(name, window(24, 26))
    assert sum(int(r[count]) for r in rows) == 1
    if name == "debt":  # turns after --until are not turns remaining
        assert pick(rows, "reread_debt") == [("3000",)]


@pytest.mark.parametrize(("name", "count"), COUNTS.items())
def test_main_session_reports_exclude_spawns(name, count, tmp_path, report):
    call = assistant("m", [tool_use("a", command="ls")], use=usage(10))
    for write in (write_session, write_spawn):
        write(tmp_path, [call, result("a", 12000)])
    assert sum(int(r[count]) for r in report(name)) == 1


@pytest.mark.parametrize(("name", "count"), ALL_COUNTS.items())
def test_each_session_is_counted_once(name, count, tmp_path, report):
    for file in ("a", "z"):
        call = assistant("m", [tool_use(file, command="ls")], use=usage(10))
        records = [attachment("memory"), call, result(file, 12000)]
        write_session(tmp_path, records, name=file)
    assert sum(int(r[count]) for r in report(name)) == 2


# --- debt ----------------------------------------------------------------------


def test_debt_is_size_times_turns_remaining(tmp_path, report):
    write_session(
        tmp_path,
        [
            assistant("m1", [tool_use("a", "Bash")]),
            result("a", 12000),  # 3000 tokens, 5 of 6 turns remaining
            assistant("m2"),
            assistant("m3"),
            assistant("m4", [tool_use("b", "Read")]),
            result("b", 20000),  # 5000 tokens, last turn
        ],
    )
    # The larger result carries less debt, and rows are ordered by debt.
    assert pick(
        report("debt"), "tool", "result_tokens", "reread_debt", "debt_share_pct"
    ) == [("Bash", "3000", "15000", "75.0"), ("Read", "5000", "5000", "25.0")]


def test_debt_sums_every_result_of_a_tool_and_sorts_by_debt(tmp_path, report):
    write_session(
        tmp_path,
        [
            assistant("m", [tool_use("a"), tool_use("b"), tool_use("c", "Read")]),
            result("c", 12000),  # first seen, less debt: 3000 tokens, 3 turns
            result("a", 12000),  # 3000 tokens, 2 turns remaining
            result("b", 16000),  # 4000 tokens, 1 turn remaining
        ],
    )
    assert [list(row.values())[2:] for row in report("debt")] == [
        ["Bash", "2", "7000", "10000", "52.6"],
        ["Read", "1", "3000", "9000", "47.4"],
    ]


def test_debt_floor_is_inclusive_at_the_threshold(tmp_path, report):
    limit = rep.RESULT_FLOOR_TOKENS * rep.CHARS_PER_TOKEN
    write_session(
        tmp_path,
        [
            assistant("m", [tool_use("a", "Bash"), tool_use("b", "Read")]),
            result("a", limit - 1),
            result("b", limit),
        ],
    )
    assert pick(report("debt"), "tool", "results") == [("Read", "1")]


def test_debt_result_without_a_call_is_unknown(tmp_path, report):
    write_session(tmp_path, [result("orphan", 12000)])
    assert pick(report("debt"), "model", "tool") == [("-", "(unknown)")]


def test_debt_keeps_models_apart_with_shares_within_each(tmp_path, report):
    for model, tool, chars in (("alpha", "Read", 12000), ("beta", "Bash", 16000)):
        call = assistant(f"m-{model}", [tool_use("a", tool)], model=model)
        write_session(tmp_path, [call, result("a", chars)], name=model)
    # Turns remaining are counted per session: one each, not pooled across files.
    assert pick(report("debt"), "model", "tool", "reread_debt", "debt_share_pct") == [
        ("alpha", "Read", "3000", "100.0"),
        ("beta", "Bash", "4000", "100.0"),
    ]


def test_debt_credits_the_model_that_issued_the_call(tmp_path, report):
    write_session(
        tmp_path,
        [
            assistant("m1", [tool_use("a")], model="alpha"),
            assistant("m2", model="beta"),
            assistant("m3", model="beta"),
            result("a", 12000),
        ],
    )
    assert pick(report("debt"), "model") == [("alpha",)]


# --- floor and attachments -----------------------------------------------------


def tokens_of(record) -> int:
    return len(json.dumps(record["attachment"])) // rep.CHARS_PER_TOKEN


def test_floor_is_fixed_vocabulary_and_attachments_is_open(tmp_path, report):
    # Smallest first, so row order is the sort's and not the transcript's.
    records = [attachment("hook_success"), attachment("prompt_snapshot", p="x" * 400)]
    write_session(tmp_path, records)
    assert pick(report("floor"), "component", "label", "floor_share_pct") == [
        ("prompt_snapshot", "system prompt + tool schemas", "100.0")
    ]
    kinds = pick(report("attachments"), "attachment_type")
    assert kinds == [("prompt_snapshot",), ("hook_success",)]


def test_floor_sizes_counts_and_orders_components(tmp_path, report):
    small = attachment("memory", p="x" * 40)
    large = attachment("instructions", p="x" * 4000)
    write_session(tmp_path, [small, small, large])
    rows = report("floor")
    assert pick(rows, "component", "occurrences", "tokens") == [
        ("instructions", "1", str(tokens_of(large))),
        ("memory", "2", str(2 * tokens_of(small))),
    ]
    assert pick(rows, "floor_share_pct") == [("96.9",), ("3.1",)]


@pytest.mark.parametrize("name", ["floor", "attachments"])
def test_attachments_take_the_sessions_dominant_model(name, tmp_path, report):
    write_session(
        tmp_path,
        [
            attachment("memory", p="x" * 40),
            assistant("m1", model="minor"),
            assistant("m2", model="major"),
            assistant("m3", model="major"),
        ],
    )
    assert pick(report(name), "model") == [("major",)]


@pytest.mark.parametrize(
    ("name", "share"), [("floor", "floor_share_pct"), ("attachments", "share_pct")]
)
def test_attachment_shares_are_within_each_model(name, share, tmp_path, report):
    # Read in file-name order, beta first: rows are still ordered by model.
    for file, model in (("1", "beta"), ("2", "alpha")):
        records = [attachment("memory", p="x" * 40), assistant("m", model=model)]
        write_session(tmp_path, records, name=file)
    assert pick(report(name), "model", share) == [
        ("alpha", "100.0"),
        ("beta", "100.0"),
    ]


def test_attachments_share_is_by_tokens(tmp_path, report):
    small, large = attachment("a", p="x" * 40), attachment("b", p="x" * 800)
    write_session(tmp_path, [small, large])
    sizes = [tokens_of(large), tokens_of(small)]
    assert pick(report("attachments"), "share_pct") == [
        (str(round(100 * size / sum(sizes), 1)),) for size in sizes
    ]


def test_attachments_include_spawns_but_floor_does_not(tmp_path, report):
    record = attachment("memory", p="x" * 40)
    write_session(tmp_path, [record])
    write_spawn(tmp_path, [record])
    assert pick(report("attachments"), "occurrences") == [("2",)]
    assert pick(report("floor"), "occurrences") == [("1",)]


def test_attachments_mean_and_untyped(tmp_path, report):
    short, long = attachment(None, p="x" * 40), attachment(None, p="x" * 400)
    write_session(tmp_path, [short, long])
    total = tokens_of(short) + tokens_of(long)
    assert pick(report("attachments"), "attachment_type", "tokens", "mean_tokens") == [
        ("(untyped)", str(total), str(total // 2))
    ]


# --- growth --------------------------------------------------------------------


def billed(count, *, prefix="g", model=MODEL, step=1000):
    return [
        assistant(f"{prefix}{n}", model=model, use=usage(n * step, output=5))
        for n in range(1, count + 1)
    ]


def test_growth_ratio_across_ten_deciles(tmp_path, report):
    write_session(tmp_path, billed(10))
    assert pick(
        report("growth"), "decile", "turns", "mean_input_tokens", "growth_vs_first"
    ) == [(str(n), "1", str(n * 1000), f"{n}.0") for n in range(1, 11)]


def test_growth_places_every_turn_when_deciles_are_uneven(tmp_path, report):
    write_session(tmp_path, billed(25))
    turns = [int(r["turns"]) for r in report("growth")]
    assert turns == [3, 2, 3, 2, 3, 2, 3, 2, 3, 2]


def test_growth_aggregates_every_turn_of_a_decile(tmp_path, report):
    turns = [
        assistant(f"g{n}", use=usage(n * 1000, output=n, thinking=2 * n))
        for n in range(1, 21)
    ]
    write_session(tmp_path, turns)
    rows = report("growth")
    columns = ("mean_input_tokens", "output_tokens", "thinking_tokens")
    assert pick(rows, *columns, "growth_vs_first")[0] == ("1500", "3", "6", "1.0")
    assert pick(rows, *columns, "growth_vs_first")[1] == ("3500", "7", "14", "2.33")


def test_growth_deciles_are_per_session_not_pooled(tmp_path, report):
    write_session(tmp_path, billed(10), name="long")
    write_session(tmp_path, billed(1, prefix="h"), name="short")
    turns = [r["turns"] for r in report("growth")]
    assert turns == ["2"] + ["1"] * 9


def test_growth_empty_decile_is_a_sentinel_not_a_zero(tmp_path, report):
    write_session(tmp_path, billed(2))
    rows = report("growth")
    assert list(rows[8].values())[2:] == ["9", "0", "-", "0", "0", "-"]
    assert list(rows[5].values())[2:] == ["6", "1", "2000", "5", "0", "2.0"]


def test_growth_has_no_ratio_without_a_first_decile_cost(tmp_path, report):
    write_session(tmp_path, billed(9) + billed(1, prefix="z", model="late"))
    write_session(tmp_path, billed(10, model="free", step=0), name="free")
    rows = pick(report("growth"), "model", "decile", "turns", "growth_vs_first")
    assert ("late", "10", "1", "-") in rows  # no first decile at all
    assert ("free", "1", "1", "-") in rows  # one whose context is zero


def test_growth_context_sums_all_three_input_kinds(tmp_path, report):
    use = usage(1000, output=100, thinking=700, fresh=10, created=100)
    write_session(tmp_path, [assistant("m", use=use), assistant("unbilled")])
    first = report("growth")[0]
    assert list(first.values())[2:] == ["1", "1", "1110", "100", "700", "1.0"]


def test_growth_without_stamps_model_or_counts(tmp_path, report):
    use = {"service_tier": "standard"}
    write_session(tmp_path, [assistant("m", ts=None, model=None, use=use)])
    row = list(report("growth")[0].values())
    assert row == ["-", "-", "1", "1", "0", "0", "0", "-"]


# --- prefix --------------------------------------------------------------------


def test_prefix_distribution(tmp_path, report):
    for n in range(1, 11):
        use = usage(n * 1000, thinking=2)
        write_spawn(tmp_path, [assistant("m", use=use)], name=f"agent-{n}")
    (row,) = report("prefix")
    assert list(row.values())[2:] == [
        "10",  # spawns
        "5000",  # median, nearest rank
        "9000",  # p90, not the maximum
        "1000",
        "10000",
        "55000",
        "20",  # thinking
    ]


def test_prefix_uses_only_the_first_turn_with_context(tmp_path, report):
    write_spawn(
        tmp_path,
        [
            assistant("unbilled"),
            assistant("empty", use=usage(0, output=1)),
            assistant("first", use=usage(20000, fresh=2, created=4000)),
            assistant("later", use=usage(90000)),
        ],
    )
    assert pick(report("prefix"), "spawns", "total_prefix") == [("1", "24002")]


def test_prefix_window_tests_the_dispatch_turn(tmp_path, report):
    old, new = "2026-08-20T09:00:00Z", "2026-08-25T09:00:00Z"
    # The old spawn also has an in-window later turn, which must not count.
    write_spawn(
        tmp_path,
        [
            assistant("o1", ts=old, use=usage(11000)),
            assistant("o2", ts=new, use=usage(12000)),
        ],
        name="agent-old",
    )
    write_spawn(tmp_path, [assistant("n1", ts=new, use=usage(22000))], name="agent-new")
    rows = report("prefix", window(since=24, until=26))
    assert pick(rows, "spawns", "median_prefix") == [("1", "22000")]
    assert pick(report("prefix"), "spawns") == [("2",)]


def test_prefix_groups_by_model(tmp_path, report):
    for model, size in (("beta", 200), ("alpha", 100)):
        first = assistant("m", model=model, use={"input_tokens": size})
        write_spawn(tmp_path, [first], name=model)
    assert pick(report("prefix"), "model", "median_prefix") == [
        ("alpha", "100"),
        ("beta", "200"),
    ]


# --- bash-class ----------------------------------------------------------------


def test_bash_class_calls_and_tokens_have_separate_shares(tmp_path, report):
    write_session(
        tmp_path,
        [
            assistant(
                "m",
                [
                    tool_use("a", command="grep x"),
                    tool_use("b", command="rm x"),
                    tool_use("d", command="git push"),
                    tool_use("e", "Read", file_path="/x"),
                ],
            ),
            result("a", 1200),
            result("b", 600),
        ],
    )
    columns = ("class", "calls", "call_share_pct", "result_tokens", "token_share_pct")
    assert pick(report("bash-class"), *columns) == [
        ("read", "1", "33.3", "300", "66.7"),
        ("mutate", "2", "66.7", "150", "33.3"),
        ("other", "0", "0.0", "0", "0.0"),
    ]


def test_bash_class_keeps_models_apart_within_one_session(tmp_path, report):
    alpha = [tool_use("a", command="grep x"), tool_use("b", command="rm x")]
    write_session(
        tmp_path,
        [
            assistant("m1", alpha, model="alpha"),
            assistant("m2", [tool_use("c", command="ls")], model="beta"),
            result("a", 1200),
            result("b", 400),
            result("c", 800),
        ],
    )
    columns = ("model", "class", "call_share_pct", "token_share_pct")
    rows = [r for r in report("bash-class") if r["calls"] != "0"]
    assert sorted(pick(rows, *columns)) == [
        ("alpha", "mutate", "50.0", "25.0"),
        ("alpha", "read", "50.0", "75.0"),
        ("beta", "read", "100.0", "100.0"),
    ]


@pytest.mark.parametrize("bad", [{"input": None}, {"input": {"command": 7}}, {}])
def test_bash_class_malformed_command_is_other(bad, tmp_path, report):
    block = {"type": "tool_use", "id": "a", "name": "Bash", **bad}
    write_session(tmp_path, [assistant("m", [block])])
    rows = report("bash-class")
    assert pick(rows, "class", "calls")[2] == ("other", "1")
    # No result at all: a 0.0 share, not a division by zero.
    assert {r["token_share_pct"] for r in rows} == {"0.0"}
