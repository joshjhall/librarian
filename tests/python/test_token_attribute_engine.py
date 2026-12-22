"""Unit tests for plugins/workflow/scripts/token_attribute_engine.py (#1413).

The four transcript-parsing traps of #788 live in this module. Each one yields a
number that is plausible and wrong, so each has a fixture on which the wrong
reading and the right one differ, and the exact right value is asserted.
"""

from __future__ import annotations

import datetime
import json
import zoneinfo

import pytest
from conftest import load_tool
from transcripts import assistant, result, tool_use, usage, write_session, write_spawn

eng = load_tool("plugins/workflow/scripts/token_attribute_engine.py")

UTC = datetime.timezone.utc
NEW_YORK = zoneinfo.ZoneInfo("America/New_York")


def at(day, hour=0) -> datetime.datetime:
    return datetime.datetime(2026, 8, day, hour, tzinfo=UTC)


def turns_of(tmp_path, records, tz=UTC) -> list[dict]:
    return eng.iter_turns(write_session(tmp_path, records), tz)


# --- iter_turns: traps 1 and 2 -------------------------------------------------


def duplicate_id_lines() -> list[dict]:
    """One turn over three lines: the same usage, different blocks on each."""
    use = usage(1000, output=900, thinking=700)
    return [
        assistant("dup", [{"type": "thinking", "thinking": ""}], use=use),
        assistant("dup", [tool_use("a")], use=use),
        assistant("dup", [tool_use("b"), tool_use("c")], use=use),
    ]


def test_trap1_usage_is_read_once_per_message_id(tmp_path):
    turns = turns_of(tmp_path, duplicate_id_lines())
    assert len(turns) == 1
    # A per-line sum would give 2700.
    assert sum(t["usage"]["output_tokens"] for t in turns) == 900


def test_trap2_blocks_are_unioned_across_lines(tmp_path):
    (turn,) = turns_of(tmp_path, duplicate_id_lines())
    ids = [b["id"] for b in turn["blocks"] if b["type"] == "tool_use"]
    # Line 1 alone has no tool_use; the richest single line has two.
    assert ids == ["a", "b", "c"]
    assert len(turn["records"]) == 3


def test_interleaved_lines_of_one_id_still_group(tmp_path):
    turns = turns_of(
        tmp_path,
        [
            assistant("m1", [tool_use("a")]),
            assistant("m2", [tool_use("b")]),
            assistant("m1", [tool_use("c")]),
        ],
    )
    assert [t["id"] for t in turns] == ["m1", "m2"]
    assert [b["id"] for b in turns[0]["blocks"]] == ["a", "c"]


@pytest.mark.parametrize(
    "block",
    [
        pytest.param(tool_use("a"), id="call-by-id"),
        pytest.param(
            {"type": "tool_result", "tool_use_id": "a", "content": "x"},
            id="result-by-tool_use_id",
        ),
    ],
)
def test_a_block_repeated_across_lines_counts_once(tmp_path, block):
    (turn,) = turns_of(tmp_path, [assistant("m", [block]), assistant("m", [block])])
    assert len(turn["blocks"]) == 1


def test_blocks_without_an_id_are_never_deduped(tmp_path):
    text = {"type": "text", "text": "same"}
    (turn,) = turns_of(tmp_path, [assistant("m", [text]), assistant("m", [text])])
    assert len(turn["blocks"]) == 2


def test_lines_without_a_message_id_are_separate_turns(tmp_path):
    turns = turns_of(
        tmp_path, [result("a", 1), result("b", 1), {"uuid": "u1", "type": "system"}]
    )
    assert [t["id"] for t in turns] == ["__line_0", "__line_1", "__line_u1"]


def test_later_lines_backfill_missing_model_usage_and_timestamp(tmp_path):
    (turn,) = turns_of(
        tmp_path,
        [
            assistant("m", model=None, ts=None),
            assistant("m", model="late", ts="2026-08-23T00:00:00Z", use=usage(7)),
        ],
    )
    assert turn["model"] == "late"
    assert turn["timestamp"] == at(23)
    assert turn["usage"]["cache_read_input_tokens"] == 7


def test_later_lines_never_replace_the_first_model_or_timestamp(tmp_path):
    # Last-line-wins would move a turn that straddles a --since/--until boundary
    # into another window (#1581).
    (turn,) = turns_of(
        tmp_path,
        [
            assistant("m", model="first", ts="2026-08-22T00:00:00Z"),
            assistant("m", model="late", ts="2026-08-23T00:00:00Z"),
        ],
    )
    assert turn["model"] == "first"
    assert turn["timestamp"] == at(22)


def test_turn_metadata_and_no_leaked_bookkeeping(tmp_path):
    record = {"type": "user", "session_id": "alt", "isSidechain": True}
    (turn,) = turns_of(tmp_path, [record])
    assert (turn["session"], turn["is_sidechain"]) == ("alt", True)
    assert "_seen_blocks" not in turn


# --- record reading ------------------------------------------------------------


@pytest.mark.parametrize(
    ("record", "expected"),
    [
        ({"message": {"content": [{"type": "text"}]}}, [{"type": "text"}]),
        # A bare string is legal content; returning [] would drop the turn's text.
        ({"message": {"content": "hi"}}, [{"type": "text", "text": "hi"}]),
        ({"message": {"content": ""}}, []),
        ({"message": {"content": None}}, []),
        ({"message": None}, []),
        ({}, []),
    ],
)
def test_blocks(record, expected):
    assert eng._blocks(record) == expected


@pytest.mark.parametrize(
    ("block", "expected"),
    [
        ({"content": "plain"}, "plain"),
        ({"content": [{"a": 1}]}, '[{"a": 1}]'),
        ({"text": "body"}, "body"),
        ({"type": "x"}, '{"type": "x"}'),
    ],
)
def test_text_of(block, expected):
    assert eng._text_of(block) == expected


@pytest.mark.parametrize(
    ("record", "expected"),
    [
        ({"message": {"usage": {"output_tokens": 1}}}, {"output_tokens": 1}),
        ({"usage": {"output_tokens": 2}}, {"output_tokens": 2}),
        ({"message": None}, {}),
    ],
)
def test_usage(record, expected):
    assert eng._usage(record) == expected


# --- trap 3: thinking tokens ---------------------------------------------------


@pytest.mark.parametrize(
    ("block", "expected"),
    [
        # output_tokens differs, so substituting one for the other fails here.
        (usage(output=100, thinking=700), 700),
        (usage(output=100), 0),
        ({"output_tokens_details": None}, 0),
        ({"output_tokens_details": "junk"}, 0),
        ({"output_tokens_details": {"thinking_tokens": "700"}}, 0),
    ],
)
def test_trap3_thinking_tokens_come_from_usage(block, expected):
    assert eng._thinking_tokens(block) == expected


# --- trap 4: timestamps --------------------------------------------------------


@pytest.mark.parametrize(
    ("raw", "tz", "expected"),
    [
        # Naive in UTC-4 crosses into the next UTC day.
        ("2026-08-23T22:30:00", NEW_YORK, "2026-08-24T02:30:00+00:00"),
        ("2026-08-23T22:30:00", UTC, "2026-08-23T22:30:00+00:00"),
        # Aware stamps ignore the assumed zone.
        ("2026-08-24T02:30:00Z", NEW_YORK, "2026-08-24T02:30:00+00:00"),
        ("2026-08-23T22:30:00-04:00", UTC, "2026-08-24T02:30:00+00:00"),
        # Winter is UTC-5: a real zone, not a fixed offset.
        ("2026-01-10T22:30:00", NEW_YORK, "2026-01-11T03:30:00+00:00"),
    ],
)
def test_trap4_parse_ts_normalizes_to_utc(raw, tz, expected):
    assert eng.parse_ts(raw, tz).isoformat() == expected


@pytest.mark.parametrize("first_ts", ["2026-08-23T22:30:00", None])
def test_trap4_iter_turns_reads_naive_stamps_in_the_given_zone(first_ts, tmp_path):
    # None: only a later line of the id is stamped, which is a second parse site.
    later = assistant("m", ts="2026-08-23T22:30:00")
    (turn,) = turns_of(tmp_path, [assistant("m", ts=first_ts), later], tz=NEW_YORK)
    assert turn["timestamp"].isoformat() == "2026-08-24T02:30:00+00:00"


@pytest.mark.parametrize("raw", [None, 1692781200, "", "not-a-date"])
def test_parse_ts_returns_none_for_unparseable(raw):
    assert eng.parse_ts(raw, UTC) is None


@pytest.mark.parametrize("name", ["UTC", "utc"])
def test_resolve_tz_utc_needs_no_tzdata(name):
    assert eng.resolve_tz(name) is UTC


def test_resolve_tz_named_zone():
    assert eng.resolve_tz("America/New_York") == NEW_YORK


def test_resolve_tz_unknown_zone_is_fatal():
    with pytest.raises(SystemExit, match="unknown timezone 'Not/AZone'"):
        eng.resolve_tz("Not/AZone")


# --- discovery -----------------------------------------------------------------


def test_main_sessions_and_spawns_are_disjoint(tmp_path):
    second = write_session(tmp_path, [], name="b")
    first = write_session(tmp_path, [], name="a")
    spawn = write_spawn(tmp_path, [])
    write_spawn(tmp_path, [], name="journal")
    assert eng.main_sessions(tmp_path) == [first, second]
    assert eng.spawn_transcripts(tmp_path) == [spawn]


def test_main_sessions_skips_a_subagents_dir_at_session_depth(tmp_path):
    write_session(tmp_path, [], project="subagents")
    assert eng.main_sessions(tmp_path) == []


def test_transcript_root_is_under_home(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    assert eng.transcript_root() == tmp_path / ".claude" / "projects"


# --- Bash classification -------------------------------------------------------


@pytest.mark.parametrize(
    ("command", "expected"),
    [
        ("grep -rn foo .", "read"),
        ("/usr/bin/grep foo", "read"),
        ("rm -rf build", "mutate"),
        ("frobnicate --wild", "other"),
        ("", "other"),
        # Prefixes and env assignments are stripped before classifying.
        ("command grep -rn x .", "read"),
        ("FOO=1 BAR=2 grep x", "read"),
        ("sudo env A=1 rm x", "mutate"),
        ("command", "other"),
        # Any mutating segment wins, whichever separator joins it.
        ("cat a | tee out.txt", "mutate"),
        ("git status && rm x", "mutate"),
        ("rm x || ls", "mutate"),
        ("ls; rm x", "mutate"),
        ("ls || pwd", "read"),
        # An unknown segment does not cancel a read.
        ("frobnicate | head", "read"),
        # Subcommand-resolved heads.
        ("git log --oneline", "read"),
        ("git --no-pager diff", "read"),
        ("git --no-pager -C some/dir log", "read"),
        ("git push origin main", "mutate"),
        ("git", "mutate"),
        ("npm ls", "read"),
        ("npm install left-pad", "mutate"),
        ("ruff check .", "read"),
        ("ruff format .", "mutate"),
        # gh is noun-then-verb: the verb decides.
        ("gh pr view 12", "read"),
        ("gh issue list", "read"),
        ("gh pr", "read"),
        ("gh pr merge 12 --squash", "mutate"),
        ("gh pr create --fill", "mutate"),
        ("gh api repos/o/r", "read"),
        ("gh auth login", "mutate"),
        # Writes that used to count as reads (#1576).
        ("sed -i s/a/b/ f", "mutate"),
        ("ls\nrm x", "mutate"),
        ("echo hi > f", "mutate"),
        ("cat a > b", "mutate"),
        ("frobnicate > f", "mutate"),
        ("(ls; pwd) > f", "mutate"),
        ("> f", "mutate"),
        ("FOO=1 > f", "mutate"),
        ("echo $(rm x)", "mutate"),
        # Discarding output is not a write, and a quoted `>` is not a redirect.
        ("grep x f 2>/dev/null", "read"),
        ("ls >/dev/null 2>&1", "read"),
        ("grep '>' f", "read"),
        ("awk '$1 > 3' f", "read"),
        # Quoted separators do not start a command.
        ("grep 'a; rm x|git push' f", "read"),
        # A heredoc body is data; the command after it is not.
        ("cat <<EOF\nrm x > y\nEOF", "read"),
        ("cat <<EOF\nls\nEOF\nrm x", "mutate"),
        ("frobnicate <<EOF\nls\nEOF", "other"),
        # Nor are array elements and case patterns commands.
        ("x=(cat rm)\nfrobnicate", "other"),
        ("case $x in cat) frobnicate;; rm) frobnicate;; esac", "other"),
    ],
)
def test_classify_bash(command, expected):
    assert eng.classify_bash(command) == expected


@pytest.mark.parametrize(
    ("args", "expected"),
    [
        ("-i.bak s/a/b/ f", "mutate"),
        ("-Ei s/a/b/ f", "mutate"),
        ("-n -i p f", "mutate"),
        ("--in-place s/a/b/ f", "mutate"),
        ("--in-place=.bak s/a/b/ f", "mutate"),
        ("-I '' s/a/b/ f", "mutate"),
        ("s/a/b/ f", "read"),
        ("-n 1,5p file-i", "read"),
        ("--quiet p f", "read"),
        # The letters after -e, -f and -l are that flag's value.
        ("-es/i/j/ f", "read"),
        ("-nfscript.i f", "read"),
        ("-l9i f", "read"),
    ],
)
def test_sed_mutates_only_in_place(args, expected):
    assert eng.classify_bash(f"sed {args}") == expected


# Spelled out rather than read from VALUE_FLAGS, so a typo there fails.
FLAG_CASES = {
    "git": ("log", "push", ["-C", "-c", "--git-dir", "--work-tree", "--namespace"]),
    "gh": ("pr view 1", "pr merge 1", ["-R", "--repo"]),
    "npm": ("ls", "install x", ["-w", "--workspace", "--prefix"]),
    "ruff": ("check .", "format .", ["--config"]),
}


@pytest.mark.parametrize(
    ("head", "flag", "read", "mutate"),
    [(h, f, r, m) for h, (r, m, flags) in FLAG_CASES.items() for f in flags],
)
def test_value_flags_do_not_eat_the_subcommand(head, flag, read, mutate):
    assert eng.classify_bash(f"{head} {flag} some/value {read}") == "read"
    assert eng.classify_bash(f"{head} {flag}=some/value {read}") == "read"
    # Skipping the value must not swallow the real verb.
    assert eng.classify_bash(f"{head} {flag} some/value {mutate}") == "mutate"


def test_every_value_flag_has_a_case():
    assert {h: set(f) for h, f in eng.VALUE_FLAGS.items()} == {
        h: set(flags) for h, (_r, _m, flags) in FLAG_CASES.items()
    }


def test_command_vocabularies_do_not_overlap():
    assert not eng.READ_COMMANDS & eng.MUTATE_COMMANDS
    assert not eng.SHELL_PREFIXES & (eng.READ_COMMANDS | eng.MUTATE_COMMANDS)


def test_tool_name_by_id(tmp_path):
    unnamed = {"type": "tool_use", "id": "b"}
    turns = turns_of(
        tmp_path, [assistant("m", [tool_use("a", "Read"), unnamed]), result("a", 1)]
    )
    assert eng._tool_name_by_id(turns) == {"a": "Read", "b": "(unknown)"}


# --- models and percentiles ----------------------------------------------------


@pytest.mark.parametrize(
    ("turn", "expected"), [({"model": "m"}, "m"), ({"model": None}, "-"), ({}, "-")]
)
def test_model_of(turn, expected):
    assert eng._model_of(turn) == expected


@pytest.mark.parametrize(
    ("models", "expected"),
    [(["a", "b", "b"], "b"), ([None, None, "a"], "a"), ([None], "-"), ([], "-")],
)
def test_dominant_model(models, expected):
    assert eng._dominant_model([{"model": m} for m in models]) == expected


@pytest.mark.parametrize(
    ("values", "fraction", "expected"),
    [
        (range(1, 11), 0.5, 5),
        # One rank too high would report 10, the maximum.
        (range(1, 11), 0.9, 9),
        (range(1, 11), 1.0, 10),
        (range(1, 11), 0.0, 1),
        ([7], 0.9, 7),
        ([], 0.5, 0),
    ],
)
def test_percentile(values, fraction, expected):
    assert eng._percentile(list(values), fraction) == expected


# --- window --------------------------------------------------------------------


@pytest.mark.parametrize(
    ("since", "until", "stamp", "expected"),
    [
        (None, None, at(23), True),
        (None, None, None, True),
        # A declared window drops a turn it cannot place.
        (at(20), None, None, False),
        (at(20), None, at(19), False),
        (at(20), None, at(20), True),
        (at(20), at(25), at(24, 23), True),
        (at(20), at(25), at(25), False),
        (None, at(25), at(1), True),
    ],
)
def test_window_contains(since, until, stamp, expected):
    assert eng.Window(since, until).contains(stamp) is expected


def test_window_declared():
    assert not eng.Window().declared
    assert eng.Window(since=at(1)).declared
    assert eng.Window(until=at(1)).declared


def test_window_start_is_the_declared_boundary():
    turns = [{"timestamp": at(23)}]
    assert eng._window_start(turns, eng.Window(at(20))) == at(20).isoformat()


def test_window_start_falls_back_to_the_earliest_stamp():
    turns = [{"timestamp": s} for s in (at(23), None, at(21))]
    assert eng._window_start(turns, eng.Window()) == at(21).isoformat()


def test_window_start_is_a_sentinel_without_stamps():
    assert eng._window_start([{"timestamp": None}], eng.Window()) == "-"


# --- output --------------------------------------------------------------------


@pytest.mark.parametrize(
    ("field", "expected"),
    [("a\tb", "a b"), ("a\r\nb", "a  b"), ("", "-"), (0, "0"), ("plain", "plain")],
)
def test_tsv_safe(field, expected):
    assert eng._tsv_safe(field) == expected


def test_emit_declared_window(capsys):
    eng.emit(["a", "b"], [["x\ty", ""], [1, 2.5]], "title", eng.Window(at(20)))
    assert capsys.readouterr().out.splitlines() == [
        "# token-attribute title",
        "# columns: a\tb",
        "x y\t-",
        "1\t2.5",
    ]


def test_emit_warns_on_an_undeclared_window(capsys):
    eng.emit(["a"], [], "title", eng.Window())
    lines = capsys.readouterr().out.splitlines()
    assert lines[1].startswith("# WARNING: no --since/--until given")
    assert all(line.startswith("#") for line in lines)


# --- runtime gate --------------------------------------------------------------


def test_require_python(monkeypatch):
    eng._require_python()
    monkeypatch.setattr(eng, "MIN_PYTHON", (99, 0))
    with pytest.raises(SystemExit, match=r"needs Python >= 99\.0"):
        eng._require_python()


def test_fixture_builder_writes_json_lines(tmp_path):
    path = write_session(tmp_path, [assistant("evil\tid")])
    assert json.loads(path.read_text())["message"]["id"] == "evil\tid"
