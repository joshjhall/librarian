"""Git in a Python fixture reaches local repositories only (#1926).

conftest.py exports the limit. A helper that drops GIT_* has to set it again, so
each one is a case here.
"""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

import lane_helpers
import okf_helpers
import pytest

# .invalid never resolves, so even a broken limit makes no connection.
URL = "https://host.invalid/x.git"
REFUSED = "transport 'https' not allowed"


def test_conftest_sets_the_limit():
    # A child without the variable: the shell harness exports it to this process.
    env = {k: v for k, v in os.environ.items() if k != "GIT_ALLOW_PROTOCOL"}
    code = f"import conftest, subprocess; subprocess.run(['git', 'ls-remote', '{URL}'])"
    done = subprocess.run(
        [sys.executable, "-c", code],
        cwd=Path(__file__).parent,
        env=env,
        capture_output=True,
        text=True,
    )
    assert REFUSED in done.stderr


def test_scrub_env_keeps_the_limit(monkeypatch):
    okf_helpers.scrub_env(monkeypatch)
    done = subprocess.run(["git", "ls-remote", URL], capture_output=True, text=True)
    assert REFUSED in done.stderr


@pytest.mark.parametrize("git", [lane_helpers.git, okf_helpers.git])
def test_a_helper_that_drops_git_variables_keeps_the_limit(git, tmp_path):
    with pytest.raises(subprocess.CalledProcessError) as error:
        git(tmp_path, "ls-remote", URL)
    assert REFUSED in error.value.stderr
