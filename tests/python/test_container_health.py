"""Unit tests for plugins/workflow/scripts/container-health.py (#1433).

The reducer is the only place wait-container.sh parses `docker inspect` JSON,
so its contract is: every unreadable input is exit 3, never pending. The
waiter's CLI contract and end-to-end paths (stubbed docker/incus) live in
tests/waiters/30-container.sh.
"""

from __future__ import annotations

import json

import pytest
from conftest import load_tool

ch = load_tool("plugins/workflow/scripts/container-health.py")

_MISSING = object()


def state(status="running", health=_MISSING):
    """Docker Engine API's ContainerInspect State object."""
    s = {
        "Status": status,
        "Running": status == "running",
        "Paused": status == "paused",
        "Restarting": status == "restarting",
        "OOMKilled": False,
        "Dead": status == "dead",
        "Pid": 1,
        "ExitCode": 0,
        "Error": "",
        "StartedAt": "2026-12-21T10:00:00.000000000Z",
        "FinishedAt": "0001-01-01T00:00:00Z",
    }
    if health is not _MISSING:
        s["Health"] = (
            {"Status": health, "FailingStreak": 0, "Log": []}
            if isinstance(health, str)
            else health
        )
    return s


def inspect(st, name="/web"):
    return [{"Id": "f" * 64, "Name": name, "State": st}]


def kv(stdout: str) -> dict[str, str]:
    return dict(line.split("=", 1) for line in stdout.splitlines())


def write(tmp_path, doc, name="inspect.json"):
    path = tmp_path / name
    path.write_text(doc if isinstance(doc, str) else json.dumps(doc))
    return str(path)


# --- classify: the state table --------------------------------------------------


@pytest.mark.parametrize(
    ("status", "health", "expected", "detail"),
    [
        ("running", "healthy", "pass", "web:running/healthy"),
        ("running", "starting", "pending", "web:running/starting"),
        ("running", "unhealthy", "fail", "web:running/unhealthy"),
        ("created", _MISSING, "pending", "web:created"),
        ("created", "starting", "pending", "web:created/starting"),
        ("restarting", "unhealthy", "pending", "web:restarting/unhealthy"),
        ("exited", _MISSING, "fail", "web:exited"),
        ("exited", "unhealthy", "fail", "web:exited/unhealthy"),
        ("dead", _MISSING, "fail", "web:dead"),
        ("paused", "healthy", "fail", "web:paused/healthy"),
        ("removing", _MISSING, "fail", "web:removing"),
    ],
)
def test_state_table(status, health, expected, detail):
    assert ch.classify(inspect(state(status, health))) == (expected, detail)


@pytest.mark.parametrize("health", [_MISSING, None, "none"])
def test_running_without_healthcheck_is_input_error(health):
    with pytest.raises(
        ch.InputError, match="has no healthcheck; pass --allow-no-healthcheck"
    ):
        ch.classify(inspect(state("running", health)))


@pytest.mark.parametrize("health", [_MISSING, None, "none"])
def test_allow_no_healthcheck_accepts_running(health):
    assert ch.classify(
        inspect(state("running", health)), allow_no_healthcheck=True
    ) == (
        "pass",
        "web:running",
    )


def test_allow_no_healthcheck_does_not_override_health():
    doc = inspect(state("running", "unhealthy"))
    assert ch.classify(doc, allow_no_healthcheck=True)[0] == "fail"


def test_name_without_leading_slash():
    assert (
        ch.classify(inspect(state("running", "healthy"), name="db"))[1]
        == "db:running/healthy"
    )


# --- classify: unreadable shapes ------------------------------------------------


def _drop(d, key):
    d = dict(d)
    del d[key]
    return d


@pytest.mark.parametrize(
    ("doc", "needle"),
    [
        ([], "exactly one container, got 0"),
        (inspect(state()) * 2, "exactly one container, got 2"),
        ({"Name": "/web", "State": state()}, "expected a JSON array"),
        ("text", "expected a JSON array"),
        ([None], "container entry is NoneType"),
        ([_drop(inspect(state())[0], "State")], "missing field 'State'"),
        ([_drop(inspect(state())[0], "Name")], "missing field 'Name'"),
        (inspect(None), "field 'State' is NoneType"),
        (inspect(_drop(state(), "Status")), "missing field 'Status'"),
        (inspect({**state(), "Status": 1}), "field 'Status' is int"),
        (inspect(state("running", "healthy"), name=None), "field 'Name' is NoneType"),
        (inspect(state("sleeping", "healthy")), "unknown State.Status 'sleeping'"),
        (inspect(state("running", "great")), "unknown State.Health.Status 'great'"),
        (inspect(state("exited", "great")), "unknown State.Health.Status 'great'"),
        (inspect(state("running", {"FailingStreak": 0})), "missing field 'Status'"),
        (inspect(state("running", {"Status": None})), "field 'Status' is NoneType"),
        (inspect(state("running", "x")), "unknown State.Health.Status"),
        (inspect(state("running", ["healthy"])), "State.Health is list"),
    ],
)
def test_unreadable_shapes(doc, needle):
    with pytest.raises(ch.InputError, match=needle):
        ch.classify(doc)


# --- CLI ------------------------------------------------------------------------


def test_cli_state_prints_result_and_detail(tmp_path, run_main):
    f = write(tmp_path, inspect(state("running", "healthy")))
    rc, out, err = run_main(ch, ["state", f])
    assert (rc, kv(out), err) == (
        0,
        {"result": "pass", "detail": "web:running/healthy"},
        "",
    )


def test_cli_allow_flag(tmp_path, run_main):
    f = write(tmp_path, inspect(state("running")))
    rc, out, _ = run_main(ch, ["state", "--allow-no-healthcheck", f])
    assert (rc, kv(out)) == (0, {"result": "pass", "detail": "web:running"})


@pytest.mark.parametrize(
    "doc",
    [
        "{not json",
        "",
        "   \n",
        "[]",
        "null",
        '{"message": "permission denied"}',
        json.dumps(inspect(_drop(state(), "Status"))),
        json.dumps(inspect(state("running"))),
        "[" * 100000,
    ],
)
def test_cli_unreadable_is_exit_3(tmp_path, run_main, doc):
    f = write(tmp_path, doc)
    rc, out, err = run_main(ch, ["state", f])
    assert rc == 3
    assert out == ""
    assert err.startswith("container-health: ")


def test_cli_missing_file_is_exit_3(tmp_path, run_main):
    rc, out, err = run_main(ch, ["state", str(tmp_path / "nope.json")])
    assert (rc, out) == (3, "")
    assert "cannot read" in err


def test_cli_non_utf8_is_exit_3(tmp_path, run_main):
    path = tmp_path / "bin.json"
    path.write_bytes(b"\xff\xfe[")
    rc, _, err = run_main(ch, ["state", str(path)])
    assert rc == 3
    assert "cannot read" in err


def test_cli_unexpected_exception_is_exit_3(tmp_path, run_main, monkeypatch):
    def boom(*_a, **_k):
        raise KeyError("surprise")

    monkeypatch.setattr(ch, "classify", boom)
    rc, out, err = run_main(ch, ["state", write(tmp_path, "[]")])
    assert (rc, out) == (3, "")
    assert "unexpected error" in err


@pytest.mark.parametrize(
    "argv",
    [
        [],
        ["bogus"],
        ["state"],
        ["state", "a", "b"],
        ["state", "--nope", "a"],
    ],
)
def test_cli_usage_is_exit_2(run_main, argv):
    rc, out, err = run_main(ch, argv)
    assert rc == 2
    assert "Usage:" in out + err


def test_cli_help_is_exit_0(run_main):
    rc, out, _ = run_main(ch, ["--help"])
    assert rc == 0
    assert "Usage:" in out
