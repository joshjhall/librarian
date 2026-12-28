"""Where Claude Code keeps the transcripts of a directory (#1786).

The Python version of transcript-dir.sh, whose header says how the rule was
measured. tests/python/test_transcript_dirs.py holds both to the same answers.
"""

from __future__ import annotations

import os
import re
from pathlib import Path

# A longer name is cut to this, and a hash of the whole path follows.
_LONGEST = 200
_DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"


def projects_dir() -> Path:
    """The folder that holds one folder per project.

    CLAUDE_PROJECTS_DIR names it directly; CLAUDE_CONFIG_DIR is Claude Code's own.
    """
    if named := os.environ.get("CLAUDE_PROJECTS_DIR"):
        return Path(named)
    config = os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude"
    return Path(config) / "projects"


def _hash(units: list[int]) -> str:
    """JavaScript's usual string hash, without its sign and in base 36."""
    value = 0
    for unit in units:
        value = (value * 31 + unit) % 2**32
    value = min(value, 2**32 - value)
    text = ""
    while True:
        value, digit = divmod(value, 36)
        text = _DIGITS[digit] + text
        if not value:
            return text


def project_name(path: Path) -> str:
    """The name of the folder for the sessions started in ``path``."""
    # Claude Code counts UTF-16 units, so an emoji is two characters.
    raw = str(path).encode("utf-16-le", errors="surrogatepass")
    units = [int.from_bytes(raw[i : i + 2], "little") for i in range(0, len(raw), 2)]
    name = re.sub(r"[^a-zA-Z0-9]", "-", "".join(map(chr, units)))
    if len(name) <= _LONGEST:
        return name
    return f"{name[:_LONGEST]}-{_hash(units)}"


def transcripts_dir(path: Path) -> Path:
    return projects_dir() / project_name(path)
