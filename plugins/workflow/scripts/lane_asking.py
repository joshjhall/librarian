"""lane_asking — did a golem's turn end on a question to the operator? (#1777)

golem-gate-watch.sh reads the pane, and a pane whose golem still has a background
shell looks busy, so a golem that asked and stopped went unnoticed. The transcript
shows it: the last top-level record is an assistant message that ended its turn.
"""

from __future__ import annotations

import os
import re
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path

from transcript_records import iter_records

# A turn's last message is near the end; a long run's transcript is many MB.
TAIL_BYTES = 1_000_000
# A question further up was usually answered in the text below it.
LAST_PARAGRAPHS = 3

_CODE = re.compile(r"```.*?(?:```|\Z)|`[^`\n]*`", re.S)
_URL = re.compile(r"https?://\S+")
# A sentence up to its end. The dot in `config.yaml` or `v1.2` does not end one.
_SENTENCE = r"(?:[^.!?\n]|\.(?=\S))*"
_QUESTION = re.compile(_SENTENCE + r"\?(?=[\s\"')\]*_]|$)")
_REQUEST = re.compile(
    _SENTENCE + r"\b(?:let me know|please (?:confirm|advise|choose|decide)"
    r"|(?:waiting|wait) for your|need your (?:decision|approval|input|go-ahead)"
    r"|your call)\b" + _SENTENCE,
    re.I,
)


@dataclass(frozen=True)
class Asking:
    key: str  # names this one message
    text: str


def transcripts_dir(worktree: Path) -> Path:
    base = os.environ.get("CLAUDE_PROJECTS_DIR") or Path.home() / ".claude/projects"
    return Path(base) / re.sub(r"[/.]", "-", str(worktree))


def newest_transcript(worktree: Path) -> Path | None:
    dated = []
    for path in transcripts_dir(worktree).glob("*.jsonl"):
        try:
            dated.append((path.stat().st_mtime, path))
        except OSError:
            continue  # removed since the listing
    return max(dated)[1] if dated else None


def find_question(text: str) -> str | None:
    """The question or request in the last paragraphs of ``text``."""
    prose = _URL.sub("", _CODE.sub("", text))
    tail = "\n".join(re.split(r"\n\s*\n", prose.strip())[-LAST_PARAGRAPHS:])
    found = _QUESTION.findall(tail) or _REQUEST.findall(tail)
    return " ".join(found[-1].split()).lstrip("-*#> ") if found else None


def _text(record: dict) -> str:
    content = record["message"].get("content")
    if isinstance(content, str):
        return content
    blocks = content if isinstance(content, list) else []
    texts = (b.get("text") for b in blocks if isinstance(b, dict))
    return "".join(text for text in texts if isinstance(text, str))


def last_question(records: Iterable[dict]) -> Asking | None:
    """The question the newest top-level turn ended on, or None.

    One message spans several records, one per content block, that share its id.
    """
    key, text, ended = "", "", False
    for record in records:
        if record.get("isSidechain") or record.get("type") not in ("assistant", "user"):
            continue
        message = record.get("message")
        if record["type"] == "user" or not isinstance(message, dict):
            # An answer, a tool result or a notification: the turn went on.
            key, text, ended = "", "", False
            continue
        name = str(message.get("id") or record.get("uuid"))
        if name != key:
            key, text = name, ""
        text += _text(record)
        # An API error also ends the turn, but asks nothing.
        ended = message.get("stop_reason") == "end_turn" and not record.get(
            "isApiErrorMessage"
        )
    question = find_question(text) if ended else None
    return Asking(key, question) if question else None


def pending(worktree: Path) -> Asking | None:
    """The question that the golem of ``worktree`` waits on, if any."""
    newest = newest_transcript(worktree)
    return read(newest) if newest else None


def read(transcript: Path) -> Asking | None:
    return last_question(iter_records(transcript, tail_bytes=TAIL_BYTES))
