"""Unit tests for transcript_dirs.py and transcript-dir.sh (#1786).

Every case runs through both, so the two cannot drift apart.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest
from conftest import REPO_ROOT, load_tool

SCRIPTS = "plugins/workflow/scripts"
td = load_tool(f"{SCRIPTS}/transcript_dirs.py")
NAMES = ("CLAUDE_PROJECTS_DIR", "CLAUDE_CONFIG_DIR")


@pytest.fixture(autouse=True)
def clean(monkeypatch):
    for name in NAMES:
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("HOME", "/h")


def shell(path, **env):
    lib = REPO_ROOT / SCRIPTS / "transcript-dir.sh"
    return subprocess.run(
        ["bash", "-c", '. "$1"; transcript_dir "$2"', "_", str(lib), path],
        env={**os.environ, **env},
        capture_output=True,
        text=True,
        check=False,
    )


def both(path):
    done = shell(path)
    assert done.returncode == 0, done.stderr
    assert done.stdout.rstrip("\n") == str(td.transcripts_dir(Path(path)))
    return done.stdout.rstrip("\n")


# The folders that Claude Code 2.1.358 made for these directories.
A200 = "/tmp/tmp.KmAfg5nnoI/w/" + "a" * 230
B200 = "/tmp/tmp.6aTofLoFDs/w/" + "b" * 200  # its hash is negative in JavaScript
MEASURED = [
    ("/w/repo/.worktrees/issue-7", "-w-repo--worktrees-issue-7"),
    ("/w/sp ace", "-w-sp-ace"),
    ("/w/und_er", "-w-und-er"),
    ("/w/pl+us@at", "-w-pl-us-at"),
    ("/w/co:lon,com", "-w-co-lon-com"),
    ("/w/UPPER~t", "-w-UPPER-t"),
    ("/w/h\u00e9", "-w-h-"),
    ("/w/nfd-e\u0301x", "-w-nfd-e-x"),
    ("/w/CJK\u6f22\u5b57", "-w-CJK--"),
    ("/w/emo\U0001f600ji", "-w-emo--ji"),
    (A200, "-tmp-tmp-KmAfg5nnoI-w-" + "a" * 178 + "-i4m2gq"),
    (B200, "-tmp-tmp-6aTofLoFDs-w-" + "b" * 178 + "-ky4xm1"),
]


@pytest.mark.parametrize(("path", "name"), MEASURED)
def test_the_measured_names(path, name):
    assert both(path) == f"/h/.claude/projects/{name}"


@pytest.mark.parametrize(
    ("path", "cut"),
    [
        ("/" + "a" * 199, False),
        ("/" + "a" * 200, True),
        # 200 units, but more bytes.
        ("/" + "\u00e9" * 199, False),
        ("/" + "\u00e9" * 200, True),
        ("/" + "\U0001f600" * 99 + "a", False),
        ("/" + "\U0001f600" * 100, True),
        ("/a\tb\nc", False),
        # One whose hash is negative in JavaScript, and one whose hash is not.
        ("/" + "ab" * 120, True),
        ("/" + "xyz" * 80, True),
    ],
)
def test_a_long_name_is_cut_and_hashed(path, cut):
    name = Path(both(path)).name
    assert (len(name) > 200) == cut
    assert not cut or name[200] == "-"


@pytest.mark.parametrize(
    ("env", "base"),
    [
        ({}, "/h/.claude/projects"),
        ({"CLAUDE_CONFIG_DIR": "/c"}, "/c/projects"),
        ({"CLAUDE_PROJECTS_DIR": "/p"}, "/p"),
        ({"CLAUDE_PROJECTS_DIR": "/p", "CLAUDE_CONFIG_DIR": "/c"}, "/p"),
        ({"CLAUDE_PROJECTS_DIR": "", "CLAUDE_CONFIG_DIR": ""}, "/h/.claude/projects"),
    ],
)
def test_where_the_projects_are(monkeypatch, env, base):
    for name, value in env.items():
        monkeypatch.setenv(name, value)
    assert both("/w") == f"{base}/-w"


def test_the_shell_version_does_not_depend_on_the_locale():
    for locale in ("C", "C.UTF-8", "en_US.UTF-8"):
        assert shell("/w/h\u00e9", LC_ALL=locale).stdout.endswith("/-w-h-\n")


def test_the_shell_version_never_answers_with_the_folder_of_all_projects(tmp_path):
    bash = subprocess.run(
        ["bash", "-c", "command -v bash"], capture_output=True, text=True, check=True
    ).stdout.strip()
    (tmp_path / "bash").symlink_to(bash)
    # No od and no awk. BASH_ENV could bring PATH back.
    for path, env in (("w", {}), ("/h\u00e9", {"PATH": str(tmp_path), "BASH_ENV": ""})):
        done = shell(path, **env)
        assert (done.returncode, done.stdout) == (1, "")
        assert "transcript-dir: " in done.stderr


READERS = ["golem-token-scrape.sh", "golem-transcript-liveness.sh", "context-budget.sh"]


@pytest.mark.parametrize("script", READERS)
def test_the_shell_readers_look_in_that_folder(tmp_path, monkeypatch, script):
    """Without a transcript each one names the folder it looked in."""
    # Liveness also asks the registry, and a golem that runs this has work in its own.
    monkeypatch.setenv("GOLEM_STATUS_DIR", str(tmp_path / "status"))
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "config"))
    monkeypatch.delenv("CLAUDE_CODE_SESSION_ID", raising=False)
    worktree = tmp_path / "my repo_1/.worktrees/issue-7"
    args = ["check"] if script == "context-budget.sh" else []
    done = subprocess.run(
        [str(REPO_ROOT / SCRIPTS / script), *args, str(worktree)],
        capture_output=True,
        text=True,
        check=False,
    )
    assert done.returncode in (2, 3)
    if done.returncode == 3:
        pytest.skip("jq is not installed")
    assert f"({td.transcripts_dir(worktree)})" in done.stderr


def test_a_session_id_is_looked_up_under_the_config_folder(tmp_path, monkeypatch):
    """A solo golem's session started elsewhere, so only its id finds the transcript."""
    worktree = tmp_path / "worktree"
    worktree.mkdir()
    folder = tmp_path / "config/projects/-started-elsewhere"
    folder.mkdir(parents=True)
    usage = {"input_tokens": 1234, "output_tokens": 0}
    record = {"type": "assistant", "message": {"role": "assistant", "usage": usage}}
    (folder / "id-1.jsonl").write_text(json.dumps(record) + "\n", encoding="utf-8")
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "config"))
    monkeypatch.setenv("CLAUDE_CODE_SESSION_ID", "id-1")
    done = subprocess.run(
        [str(REPO_ROOT / SCRIPTS / "context-budget.sh"), "check", "."],
        capture_output=True,
        text=True,
        check=False,
        cwd=worktree,
    )
    if done.returncode == 3:
        pytest.skip("jq is not installed")
    assert "context_tokens=1234" in done.stdout.splitlines(), done.stderr


@pytest.fixture
def copied(tmp_path):
    """The scripts in a folder of their own, where one can be changed."""
    return shutil.copytree(REPO_ROOT / SCRIPTS, tmp_path / "scripts")


@pytest.mark.parametrize("script", READERS)
def test_a_reader_without_the_helper_fails_loudly(tmp_path, copied, script):
    (copied / "transcript-dir.sh").unlink()
    args = ["check"] if script == "context-budget.sh" else []
    done = subprocess.run(
        [str(copied / script), *args, str(tmp_path)],
        capture_output=True,
        text=True,
        check=False,
    )
    if done.returncode == 3:
        pytest.skip("jq is not installed")
    assert (done.returncode, done.stdout) == (2, "")
    # The script's own message: bash also names a file that it cannot source.
    assert f"{script[:-3]}: cannot load {copied}/transcript-dir.sh" in done.stderr


@pytest.fixture
def no_name(tmp_path, monkeypatch):
    """A worktree whose folder cannot be named: it needs od, and od fails."""
    stubs = tmp_path / "stubs"
    stubs.mkdir()
    (stubs / "od").write_text("#!/bin/sh\nexit 1\n")
    (stubs / "od").chmod(0o755)
    monkeypatch.setenv("PATH", f"{stubs}:{os.environ['PATH']}")
    monkeypatch.setenv("BASH_ENV", "")  # could bring PATH back
    worktree = tmp_path / "h\u00e9/.worktrees/issue-7"
    (worktree / ".git").mkdir(parents=True)
    assert shell(str(worktree)).returncode == 1
    return worktree


def test_liveness_still_asks_the_registry_when_there_is_no_name(copied, no_name):
    if not shutil.which("jq"):
        pytest.skip("jq is not installed")
    (copied / "golem-work.sh").write_text("#!/bin/sh\necho 1\n")
    done = subprocess.run(
        [str(copied / "golem-transcript-liveness.sh"), str(no_name)],
        capture_output=True,
        text=True,
        check=False,
    )
    assert (done.returncode, done.stdout) == (0, "background\n")


@pytest.mark.parametrize("script", ["golem-token-scrape.sh", "context-budget.sh"])
def test_the_other_readers_stop_when_there_is_no_name(monkeypatch, no_name, script):
    monkeypatch.delenv("CLAUDE_CODE_SESSION_ID", raising=False)
    args = ["check"] if script == "context-budget.sh" else []
    done = subprocess.run(
        [str(REPO_ROOT / SCRIPTS / script), *args, str(no_name)],
        capture_output=True,
        text=True,
        check=False,
    )
    if done.returncode == 3:
        pytest.skip("jq is not installed")
    assert (done.returncode, done.stdout) == (2, "")
    assert done.stderr.startswith("transcript-dir: cannot name")
    assert len(done.stderr.splitlines()) == 1, "it did not go on to look anywhere"


def recent_activity(root):
    """What the gate watcher says of golem 7's last ten minutes."""
    code = (
        '. "$1"; set -e; idle_activity_window=600 GOLEM_WORKTREE_DIR=.worktrees;'
        ' _golem_recent_activity 7 "$2"; echo recent'
    )
    gate_watch = REPO_ROOT / SCRIPTS / "golem-gate-watch.sh"
    done = subprocess.run(
        ["bash", "-c", code, "_", str(gate_watch), str(root)],
        capture_output=True,
        text=True,
        check=False,
    )
    assert done.stdout in ("recent\n", ""), done.stderr
    return done.stdout == "recent\n"


@pytest.mark.parametrize("has_index", [True, False])
def test_recent_activity_still_reads_the_git_index_when_there_is_no_name(
    no_name, has_index
):
    if has_index:
        (no_name / ".git/index").touch()
    assert recent_activity(no_name.parent.parent) == has_index


def test_recent_activity_reads_the_transcript_in_that_folder(tmp_path, monkeypatch):
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "config"))
    root = tmp_path / "my repo_1"
    assert not recent_activity(root)
    folder = td.transcripts_dir(root / ".worktrees/issue-7")
    folder.mkdir(parents=True)
    (folder / "s.jsonl").touch()
    assert recent_activity(root)


@pytest.mark.parametrize(
    "tool", ["delegation-adoption.py", "measure-spawn-prefix.py", "token-attribute.py"]
)
def test_the_reports_look_there_too(tmp_path, monkeypatch, tool, capsys):
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "config"))
    assert load_tool(f"{SCRIPTS}/{tool}").main([]) != 0
    assert (
        f"no transcript root at {tmp_path}/config/projects" in capsys.readouterr().err
    )
