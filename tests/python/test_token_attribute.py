"""Unit tests for plugins/workflow/scripts/token-attribute.py (#1413).

``main()`` only parses arguments, validates the window and dispatches, so most
cases replace the reports with a recorder. The process-level contract (exit
codes through a real interpreter, the .sh shim) is in
tests/validate-token-attribute.sh.
"""

from __future__ import annotations

import pytest
from conftest import load_tool
from transcripts import assistant, usage, write_session

ta = load_tool("plugins/workflow/scripts/token-attribute.py")


@pytest.fixture
def calls(monkeypatch):
    """Record ``(subcommand, root, tz, window)`` instead of running a report."""
    seen = []

    def recorder(name):
        def fake(root, tz, window):
            seen.append((name, root, tz, window))
            return 0

        return fake

    monkeypatch.setattr(ta, "SUBCOMMANDS", {n: recorder(n) for n in ta.SUBCOMMANDS})
    return seen


def test_subcommands_map_to_their_reports():
    assert {name: fn.__name__ for name, fn in ta.SUBCOMMANDS.items()} == {
        "debt": "cmd_debt",
        "floor": "cmd_floor",
        "growth": "cmd_growth",
        "prefix": "cmd_prefix",
        "bash-class": "cmd_bash_class",
        "attachments": "cmd_attachments",
    }


@pytest.mark.parametrize("name", ta.SUBCOMMANDS)
def test_dispatch(name, calls, tmp_path):
    assert ta.main([name, "--root", str(tmp_path)]) == 0
    assert [(c[0], c[1]) for c in calls] == [(name, tmp_path)]


def test_defaults(calls, tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    root = tmp_path / ".claude" / "projects"
    root.mkdir(parents=True)
    assert ta.main([]) == 0
    ((name, used_root, tz, window),) = calls
    assert (name, used_root, str(tz)) == ("debt", root, "UTC")
    assert not window.declared


def test_window_boundaries_are_read_in_tz(calls, tmp_path):
    argv = ["--root", str(tmp_path), "--tz", "America/New_York"]
    argv += ["--since", "2026-08-23T22:30:00", "--until", "2026-08-25T00:00:00Z"]
    assert ta.main(argv) == 0
    window = calls[0][3]
    assert window.since.isoformat() == "2026-08-24T02:30:00+00:00"
    assert window.until.isoformat() == "2026-08-25T00:00:00+00:00"


@pytest.mark.parametrize(
    ("argv", "message"),
    [
        (["--since", "not-a-date"], "unparseable --since 'not-a-date'"),
        (
            ["--since", "2026-08-20", "--until", "not-a-date"],
            "unparseable --until 'not-a-date'",
        ),
        # Would otherwise emit an undeclared key with no warning.
        (["--until", "2026-08-26"], "needs a --since"),
        (["--since", "2026-08-25", "--until", "2026-08-20"], "selects nothing"),
        (["--since", "2026-08-25", "--until", "2026-08-25"], "selects nothing"),
    ],
)
def test_bad_windows_exit_two(argv, message, calls, tmp_path, run_main):
    rc, out, err = run_main(ta, [*argv, "--root", str(tmp_path)])
    assert (rc, out, calls) == (2, "", [])
    assert message in err


def test_unknown_subcommand_exits_two(calls):
    with pytest.raises(SystemExit) as exc:
        ta.main(["dbet"])
    assert exc.value.code == 2


def test_unknown_timezone_is_fatal(calls, tmp_path):
    with pytest.raises(SystemExit, match="unknown timezone"):
        ta.main(["--root", str(tmp_path), "--tz", "Not/AZone"])
    assert calls == []


def test_missing_root_exits_three(calls, tmp_path, run_main):
    rc, out, err = run_main(ta, ["--root", str(tmp_path / "gone")])
    assert (rc, out, calls) == (3, "", [])
    assert "no transcript root" in err


def test_a_reports_exit_code_is_returned(tmp_path, run_main):
    write_session(tmp_path, [assistant("m", use=usage(10))])
    assert run_main(ta, ["growth", "--root", str(tmp_path)])[0] == 0
    # No tool results in this corpus: an absent measurement.
    assert run_main(ta, ["debt", "--root", str(tmp_path)])[0] == 3
