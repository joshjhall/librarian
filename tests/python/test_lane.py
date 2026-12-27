"""Unit tests for plugins/workflow/scripts/lane.py (#1777)."""

from __future__ import annotations

import pytest
from lane_helpers import lane


@pytest.fixture
def wrapped(monkeypatch, tmp_path):
    monkeypatch.setenv("LANE_ROOT", str(tmp_path))
    monkeypatch.setenv("LANE_STATUS_DIR", str(tmp_path / "status"))
    monkeypatch.setenv("LANE_FORGE", "gh")
    return tmp_path


@pytest.mark.parametrize("command", [["check", "7"], ["refill", "0"], ["watch"]])
def test_gitlab_is_refused_before_any_work(wrapped, run_main, monkeypatch, command):
    monkeypatch.setenv("LANE_FORGE", "glab")
    monkeypatch.setattr(lane, "dispatch", lambda *_: pytest.fail("it ran"))
    code, out, err = run_main(lane, command)
    assert (code, out) == (3, "")
    assert "GitLab is not supported" in err


def test_without_the_wrapper_nothing_runs(run_main, monkeypatch):
    monkeypatch.delenv("LANE_ROOT", raising=False)
    code, _, err = run_main(lane, ["check", "7"])
    assert code == 3 and "lane.sh" in err


def test_a_watch_without_a_plan(wrapped, run_main):
    code, _, err = run_main(lane, ["watch", "--once"])
    assert code == 3 and "no plan" in err


@pytest.mark.parametrize(
    "argv",
    [
        [],
        ["check"],
        ["check", "0"],
        ["check", "7", "--allow-open", "x"],
        ["check", "7", "--wait", "-1"],
        ["refill", "0", "--level", "5"],
        ["watch", "--interval", "0"],
    ],
)
def test_usage_errors_exit_2(argv):
    with pytest.raises(SystemExit) as stop:
        lane.main(argv)
    assert stop.value.code == 2


def test_the_flags_reach_the_command(wrapped, monkeypatch):
    seen = {}

    def refill(env, forge, want):
        seen.update(env=env, forge=forge, want=want)
        return 5

    monkeypatch.setenv("LANE_BRANCH_PREFIX", "work/")
    monkeypatch.setattr(lane.lr, "refill", refill)
    argv = "refill 2 --level 3 --vetted 6 --dry-run --allow-open 4,5 --no-ci --wait 9"
    argv += " --session-ended"
    assert lane.main(argv.split()) == 5
    options = lane.lc.Options(frozenset({4, 5}), True, 9, True)
    assert seen["want"] == lane.lr.Request(2, 3, frozenset({6}), True, options)
    assert seen["forge"].prefix == "work/"
