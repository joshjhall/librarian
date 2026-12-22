"""Read the JSON records of a Claude Code transcript (JSONL).

The one reader behind token_attribute_engine.py, delegation-adoption.py and
measure-spawn-prefix.py. Each used to carry its own copy, and the copies drifted:
one tolerated undecodable bytes and two crashed on them (#1575).
"""

from __future__ import annotations

import json
import pathlib
import sys


def iter_records(jsonl: pathlib.Path):
    """Yield each JSON object of a transcript, skipping junk lines.

    A transcript being written while this runs can end mid-line, and one bad
    line is not a reason to abandon the other thousands. Valid JSON that is not
    an object is junk too: every caller goes straight to record.get().
    """
    try:
        # errors="replace": the cut can land inside a multibyte character, and
        # strict decoding raises UnicodeDecodeError -- a ValueError, NOT an
        # OSError -- which would abort the scan of every other transcript too.
        text = jsonl.read_text(encoding="utf-8", errors="replace")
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
