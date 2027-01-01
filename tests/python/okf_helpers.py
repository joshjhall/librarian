"""Shared bundle fixtures for the OKF tool tests (#1412).

Imported by test_transforms, test_moves, test_apply, test_migrate,
test_migrate_apply and test_bundle_graph. Holds no assertions of its own.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

SKILLS = "plugins/review-audit/skills"
INDEX_NAMES = ["MEMORY.md", "index.md", "index-*.md"]

# Every variable the OKF tools read. An operator's setting must not reach a case.
OKF_ENV = (
    "MEMORY_BUNDLE_ROOT",
    "OKF_BUNDLE_ROOT",
    "OKF_INDEX_NAMES",
    "OKF_MIGRATE_CONFIG_DIR",
    "OKF_PINNED_VERSION",
    "OKF_TODAY",
)


def scrub_env(monkeypatch) -> None:
    """Drop the OKF settings and any git hook's GIT_* variables.

    The pre-push hook exports GIT_DIR and friends, which would point a case's
    ``git -C <tmp>`` at this repository instead of its fixture.
    """
    for name in [*OKF_ENV, *(n for n in os.environ if n.startswith("GIT_"))]:
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("GIT_ALLOW_PROTOCOL", "file")


def write_bundle(root: Path, files: dict[str, str]) -> Path:
    """Write FILES (relative name -> exact text) under ROOT and return ROOT."""
    root.mkdir(parents=True, exist_ok=True)
    for name, text in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(text.encode("utf-8"))
    return root


def snapshot(root: Path) -> dict[str, bytes]:
    """Every regular file under ROOT mapped to its bytes, .git excluded."""
    return {
        str(p.relative_to(root)): p.read_bytes()
        for p in sorted(root.rglob("*"))
        if p.is_file() and ".git" not in p.relative_to(root).parts
    }


def concept(body: str = "Body.", type_: str = "reference") -> str:
    """A conformant concept file."""
    return f"---\ntype: {type_}\n---\n\n{body}\n"


def edit_fields(edits: list) -> list[dict]:
    """EDITS as plain dicts, so two plans can be compared by value."""
    return [vars(e) for e in edits]


def git(root: Path, *args: str) -> str:
    """Run git in ROOT with a fixed identity and no host config."""
    env = {
        "PATH": os.environ["PATH"],
        "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_ALLOW_PROTOCOL": "file",
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_AUTHOR_NAME": "t",
        "GIT_AUTHOR_EMAIL": "t@example.com",
        "GIT_COMMITTER_NAME": "t",
        "GIT_COMMITTER_EMAIL": "t@example.com",
    }
    proc = subprocess.run(
        ["git", "-C", str(root), *args],
        env=env,
        capture_output=True,
        text=True,
        check=True,
        timeout=30,
    )
    return proc.stdout


def commit_all(root: Path) -> None:
    """Make ROOT a git repo with everything in it committed."""
    git(root, "init", "-q")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "fixture")
