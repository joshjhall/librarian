"""Read the JSON records of a Claude Code transcript (JSONL).

The one reader behind token_attribute_engine.py, delegation-adoption.py,
measure-spawn-prefix.py, lane_asking.py and lane_tasks.py. The first three used
to carry their own copies, and the copies drifted: one tolerated undecodable
bytes and two crashed on them (#1575).
"""

from __future__ import annotations

import json
import os
import pathlib
import sys


def _read(path: pathlib.Path, tail_bytes: int | None) -> bytes:
    with open(path, "rb") as handle:
        size = handle.seek(0, os.SEEK_END)
        handle.seek(max(0, size - tail_bytes) if tail_bytes else 0)
        return handle.read()


def iter_records(jsonl: pathlib.Path, tail_bytes: int | None = None):
    """Yield each JSON object of a transcript, skipping junk lines.

    A transcript being written while this runs can end mid-line, and one bad
    line is not a reason to abandon the other thousands. Valid JSON that is not
    an object is junk too: every caller goes straight to record.get().

    ``tail_bytes`` reads only the end of the file. The first line of that is
    usually cut, and is then one more junk line.
    """
    try:
        # errors="replace": the cut can land inside a multibyte character, and
        # strict decoding raises UnicodeDecodeError -- a ValueError, NOT an
        # OSError -- which would abort the scan of every other transcript too.
        text = _read(jsonl, tail_bytes).decode("utf-8", errors="replace")
    except OSError as exc:
        print(f"warning: unreadable {jsonl}: {exc}", file=sys.stderr)
        return
    # Not splitlines(): it also splits on U+2028, U+2029 and U+0085, which JSON
    # allows unescaped inside a string, so a valid record would become two
    # invalid halves and vanish without a warning.
    for line in text.split("\n"):
        if not line.strip():
            continue
        try:
            record = json.loads(line)
        except ValueError:
            continue
        if isinstance(record, dict):
            yield record
