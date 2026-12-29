"""Unit tests for plugins/workflow/scripts/lane_env.py (#1777)."""

from __future__ import annotations

from pathlib import Path

import pytest
from conftest import load_tool

le = load_tool("plugins/workflow/scripts/lane_env.py")

BASE = {"LANE_ROOT": "/r", "LANE_STATUS_DIR": "/s"}


def script(tmp_path, body):
    path = tmp_path / "x.sh"
    path.write_text(f"#!/bin/sh\n{body}\n", encoding="utf-8")
    path.chmod(0o755)
    return le.Env(root=tmp_path, status_dir=tmp_path, scripts=tmp_path)


def test_env_reads_what_the_wrapper_resolved():
    env = le.Env.read(
        BASE
        | {
            "LANE_WORKTREE_DIR": "wt",
            "LANE_BRANCH_PREFIX": "work/",
            "LANE_GATE": "Merge gate",
            "LANE_FORGE": "glab",
        }
    )
    assert env.worktree(7) == Path("/r/wt/issue-7")
    assert env.branch(7) == "work/7"
    assert (env.gate, env.forge) == ("Merge gate", "glab")


def test_an_absolute_worktree_dir_replaces_the_root():
    env = le.Env.read(BASE | {"LANE_WORKTREE_DIR": "/abs"})
    assert env.worktree(7) == Path("/abs/issue-7")


def test_env_refuses_to_guess_the_root():
    with pytest.raises(le.LaneError, match="LANE_ROOT.*lane.sh"):
        le.Env.read({"LANE_STATUS_DIR": "/s"})


def test_a_script_runs_in_the_main_checkout_and_its_output_is_read(tmp_path):
    env = script(tmp_path, 'echo "cwd=$(pwd -P)"; echo "arg=$1"; echo oops >&2; exit 4')
    done = env.script("x.sh", 12)
    assert done.rc == 4
    assert done.value("cwd") == str(tmp_path.resolve())
    assert (done.value("arg"), done.value("absent")) == ("12", "")
    assert done.why == "exit 4: oops"


def test_a_call_that_cannot_run_or_finish_is_a_failure(tmp_path):
    env = script(tmp_path, "exec sleep 30")
    slow = env.script("x.sh", timeout=0.2)
    assert slow.rc == le.NOT_RUN and "no answer in 0.2s" in slow.why
    gone = env.script("absent.sh")
    assert gone.rc == le.NOT_RUN and "cannot run" in gone.why


def test_a_second_holder_of_a_lock_is_refused(tmp_path):
    env = le.Env(root=tmp_path, status_dir=tmp_path)
    with env.lock("lane-watch"):
        with pytest.raises(le.LaneError, match="another lane-watch"):
            with env.lock("lane-watch"):
                pass
        with env.lock("lane-refill"):
            pass
    with env.lock("lane-watch"):
        pass


def test_a_lock_in_a_missing_status_dir_is_reported(tmp_path):
    env = le.Env(root=tmp_path, status_dir=tmp_path / "gone")
    with pytest.raises(le.LaneError, match="cannot open"):
        with env.lock("lane-watch"):
            pass


def test_write_atomic_leaves_the_old_file_when_it_fails(tmp_path, monkeypatch):
    path = tmp_path / "f.json"
    le.write_atomic(path, "old")

    def fail(*_):
        raise OSError("no")

    monkeypatch.setattr(le.os, "replace", fail)
    with pytest.raises(OSError):
        le.write_atomic(path, "new")
    assert path.read_text() == "old"
    assert [p.name for p in tmp_path.iterdir()] == ["f.json"], "no temp file is left"


def test_a_script_does_not_inherit_what_lane_sh_passed(tmp_path, monkeypatch):
    monkeypatch.setenv("LANE_ROOT", "/r")
    monkeypatch.setenv("GOLEM_LEVEL", "3")
    env = script(tmp_path, 'echo "lane=${LANE_ROOT-unset}"; echo "level=$GOLEM_LEVEL"')
    done = env.script("x.sh")
    assert (done.value("lane"), done.value("level")) == ("unset", "3")


def test_one_line_cannot_reach_the_terminal():
    assert le.one_line("a\n b\x1b[2J\u202ec é") == r"a b\x1b[2J\u202ec é"
    assert le.one_line("abc", 2) == "ab"


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        ("a\ufe0fb", "a\ufe0fb"),  # one after a visible character stays
        ("a\ufe0f\ufe00b", r"a\ufe0f\ufe00b"),
        ("a\u2800b\u2800\u034fc", "a\u2800b\\u2800\\u034fc"),  # so does one filler
        ("a\U000e0100b\U000e01efc", r"a\U000e0100b\U000e01efc"),
        ("a\n\ufe0f\x1b", r"a \ufe0f\x1b"),
    ],
)
def test_one_line_escapes_hidden_selectors(text, expected):
    assert le.one_line(text) == expected
