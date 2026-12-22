"""Unit tests for plugins/workflow/scripts/autonomy-resolve.py (#1409 seed).

The CLI's byte parity with the bash fallback stays pinned by
tests/validate-autonomy-resolve.sh; this module tests the functions and the
decision table directly.
"""

from __future__ import annotations

import pytest
from conftest import load_tool

ar = load_tool("plugins/workflow/scripts/autonomy-resolve.py")


def kv(stdout: str) -> dict[str, str]:
    """Parse the resolver's key=value stdout contract."""
    return dict(line.split("=", 1) for line in stdout.splitlines())


# --- opt ---------------------------------------------------------------------


@pytest.mark.parametrize(
    ("args", "name", "allow", "expected"),
    [
        (["--level", "3"], "--level", False, "3"),
        (["x", "--level", "2", "y"], "--level", False, "2"),
        (["--other", "1"], "--level", False, None),
        ([], "--level", False, None),
        (["--level"], "--level", False, ""),
        (["--level", "--dead-end"], "--level", False, ""),
        (["--from-args", "--level 4"], "--from-args", True, "--level 4"),
        (["--from-args", "--level 4"], "--from-args", False, ""),
    ],
)
def test_opt(args, name, allow, expected):
    assert ar.opt(args, name, allow_flag_value=allow) == expected


# --- parse_level / is_critical -------------------------------------------------


@pytest.mark.parametrize("value", ["1", "2", "3", "4"])
def test_parse_level_accepts_1_to_4(value):
    assert ar.parse_level(value) == int(value)


def test_parse_level_none_passes_through():
    assert ar.parse_level(None) is None


@pytest.mark.parametrize("value", ["", "0", "5", "L3", " 3", "3.0", "-1"])
def test_parse_level_rejects(value):
    with pytest.raises(ValueError):
        ar.parse_level(value)


@pytest.mark.parametrize(
    ("severity", "expected"),
    [
        ("critical", True),
        ("severity/critical", True),
        ("high", False),
        ("severity/high", False),
        ("", False),
        ("critical-ish", False),
    ],
)
def test_is_critical(severity, expected):
    assert ar.is_critical(severity) is expected


# --- level -------------------------------------------------------------------


@pytest.mark.parametrize(
    ("argv", "level", "capped"),
    [
        ([], "1", "false"),
        (["--from-args", "--level 2"], "2", "false"),
        (["--chosen-level", "3"], "3", "false"),
        # An explicit --level flag beats a level chosen at setup.
        (["--from-args", "--level 2", "--chosen-level", "4"], "2", "false"),
        # The critical cap: L4 -> L3 and capped, in either label form.
        (["--from-args", "--level 4", "--severity", "critical"], "3", "true"),
        (["--chosen-level", "4", "--severity", "severity/critical"], "3", "true"),
        # Below L4 a critical issue is untouched, so not "capped".
        (["--from-args", "--level 3", "--severity", "critical"], "3", "false"),
        # A NON-critical severity at L4 must not cap (a cap firing on any
        # severity would pass every row above).
        (["--chosen-level", "4", "--severity", "low"], "4", "false"),
        (["--chosen-level", "4", "--severity", "severity/high"], "4", "false"),
        # The boolean aliases were removed (#215). Reading one as L4 would drop
        # the plan gate on a stale command line, so each leaves the L1 default.
        (["--from-args", "--autonomous"], "1", "false"),
        (["--from-args", "--auto"], "1", "false"),
        (["--from-args", "--force-auto"], "1", "false"),
        (["--from-args", "--skip-plan"], "1", "false"),
        (["--env-autonomous", "1"], "1", "false"),
    ],
)
def test_level_selection_and_cap(run_main, argv, level, capped):
    rc, out, err = run_main(ar, ["ar", "level", *argv])
    assert rc == 0, err
    got = kv(out)
    assert got["autonomy_level"] == level
    assert got["capped"] == capped


@pytest.mark.parametrize(
    ("level", "autonomous", "plan_gated", "perm_mode"),
    [
        ("1", "false", "true", "acceptEdits"),
        ("2", "false", "true", "auto"),
        ("3", "false", "true", "auto"),
        ("4", "true", "false", "auto"),
    ],
)
def test_level_derived_dispositions(run_main, level, autonomous, plan_gated, perm_mode):
    rc, out, _ = run_main(ar, ["ar", "level", "--chosen-level", level])
    assert rc == 0
    assert kv(out) == {
        "autonomy_level": level,
        "autonomous": autonomous,
        "plan_gated": plan_gated,
        "capped": "false",
        "perm_mode": perm_mode,
    }


@pytest.mark.parametrize("removed", ["--plan-gate", "--no-skip-plan"])
def test_a_removed_plan_flag_does_not_gate_l4(run_main, removed):
    rc, out, _ = run_main(ar, ["ar", "level", "--from-args", f"--level 4 {removed}"])
    assert rc == 0
    assert kv(out)["plan_gated"] == "false"


def test_level_output_key_order_is_the_contract(run_main):
    _, out, _ = run_main(ar, ["ar", "level"])
    keys = [line.split("=", 1)[0] for line in out.splitlines()]
    assert keys == ["autonomy_level", "autonomous", "plan_gated", "capped", "perm_mode"]


@pytest.mark.parametrize(
    "argv",
    [
        ["--from-args", "--level 5"],
        ["--from-args", "--level"],
        ["--chosen-level", "0"],
        ["--from-args", "--level abc"],
    ],
)
def test_level_rejects_out_of_range(run_main, argv):
    rc, out, err = run_main(ar, ["ar", "level", *argv])
    assert rc == 2
    assert out == ""
    assert "level must be 1-4" in err
    assert "Usage:" in err


# --- gate --------------------------------------------------------------------


# A LITERAL table, not logic recomputed in the test: a re-derivation could share
# a mistake with the tool and pass all 16 cases while pinning nothing.
# (level, gate class, dead_end) -> disposition
GATE_TABLE = [
    (1, "routine", False, "human"),
    (2, "routine", False, "human"),
    (3, "routine", False, "auto"),
    (4, "routine", False, "auto"),
    (1, "escalation", False, "human"),
    (2, "escalation", False, "human"),
    (3, "escalation", False, "human"),
    (4, "escalation", False, "auto"),
    # A dead-end defers to a human at every level, L4 included.
    (1, "routine", True, "human"),
    (2, "routine", True, "human"),
    (3, "routine", True, "human"),
    (4, "routine", True, "human"),
    (1, "escalation", True, "human"),
    (2, "escalation", True, "human"),
    (3, "escalation", True, "human"),
    (4, "escalation", True, "human"),
]


@pytest.mark.parametrize(("level", "gate_class", "dead_end", "expected"), GATE_TABLE)
def test_gate_table(run_main, level, gate_class, dead_end, expected):
    argv = ["ar", "gate", gate_class, "--level", str(level)]
    if dead_end:
        argv.append("--dead-end")
    rc, out, _ = run_main(ar, argv)
    assert rc == 0
    assert out == f"disposition={expected}\n"


@pytest.mark.parametrize(
    ("argv", "message"),
    [
        (["gate"], "needs a class"),
        (["gate", "--level", "3"], "needs a class"),
        (["gate", "plan", "--level", "3"], "must be routine|escalation"),
        (["gate", "routine"], "needs --level N"),
        (["gate", "routine", "--level", "9"], "level must be 1-4"),
    ],
)
def test_gate_usage_errors(run_main, argv, message):
    rc, out, err = run_main(ar, ["ar", *argv])
    assert rc == 2
    assert out == ""
    assert message in err


# --- sweep-interval / read ------------------------------------------------------


@pytest.mark.parametrize(
    ("level", "seconds"), [("1", "180"), ("2", "300"), ("3", "480"), ("4", "900")]
)
def test_sweep_interval(run_main, level, seconds):
    rc, out, _ = run_main(ar, ["ar", "sweep-interval", "--level", level])
    assert rc == 0
    assert out == f"sweep_interval_seconds={seconds}\n"


def test_sweep_interval_table_covers_every_level():
    assert sorted(ar.SWEEP_INTERVAL_SECONDS) == [1, 2, 3, 4]


@pytest.mark.parametrize("argv", [[], ["--level", "7"]])
def test_sweep_interval_usage_errors(run_main, argv):
    rc, _, _ = run_main(ar, ["ar", "sweep-interval", *argv])
    assert rc == 2


@pytest.mark.parametrize(
    ("argv", "expected"),
    [
        ([], "1"),
        (["--state-level", "4"], "4"),
        # A bare --state-level (empty value) is "absent", not an error.
        (["--state-level"], "1"),
    ],
)
def test_read(run_main, argv, expected):
    rc, out, _ = run_main(ar, ["ar", "read", *argv])
    assert rc == 0
    assert out == f"autonomy_level={expected}\n"


def test_read_rejects_bad_state_level(run_main):
    rc, _, err = run_main(ar, ["ar", "read", "--state-level", "8"])
    assert rc == 2
    assert "state-level must be 1-4" in err


# --- main --------------------------------------------------------------------


@pytest.mark.parametrize(
    ("argv", "message"),
    [
        (["ar"], "missing subcommand"),
        (["ar", "nope"], "unknown subcommand 'nope'"),
    ],
)
def test_main_usage_errors(run_main, argv, message):
    rc, out, err = run_main(ar, argv)
    assert rc == 2
    assert out == ""
    assert message in err
