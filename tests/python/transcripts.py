"""Builders for synthetic Claude Code transcripts, for the token-attribute tests.

Records go through ``json.dumps``, so a fixture cannot be silently invalid JSON
that the engine skips by design (which would leave a test passing on nothing).
"""

from __future__ import annotations

import json
from pathlib import Path

MODEL = "claude-opus-5"
TS = "2026-08-23T09:00:00Z"


def usage(context=0, output=0, thinking=None, *, fresh=0, created=0) -> dict:
    """A usage block; ``context`` is the cache-read part of the input."""
    block = {
        "input_tokens": fresh,
        "cache_read_input_tokens": context,
        "cache_creation_input_tokens": created,
        "output_tokens": output,
    }
    if thinking is not None:
        block["output_tokens_details"] = {"thinking_tokens": thinking}
    return block


def assistant(mid, content=(), *, ts=TS, model=MODEL, use=None) -> dict:
    """One assistant LINE. Repeat ``mid`` to build a multi-line turn."""
    message = {
        "id": mid,
        "role": "assistant",
        "content": content if isinstance(content, str) else list(content),
    }
    if model is not None:
        message["model"] = model
    if use is not None:
        message["usage"] = use
    record = {"type": "assistant", "sessionId": "s1", "message": message}
    if ts is not None:
        record["timestamp"] = ts
    return record


def tool_use(uid, name="Bash", **inputs) -> dict:
    return {"type": "tool_use", "id": uid, "name": name, "input": inputs}


def result(uid, chars, *, ts=TS) -> dict:
    """A user line answering call ``uid`` with ``chars`` characters of output."""
    block = {"type": "tool_result", "tool_use_id": uid, "content": "x" * chars}
    return {
        "type": "user",
        "timestamp": ts,
        "message": {"role": "user", "content": [block]},
    }


def attachment(kind, *, ts=TS, **fields) -> dict:
    body = dict(fields)
    if kind is not None:
        body["type"] = kind
    return {"type": "attachment", "timestamp": ts, "attachment": body}


def write_session(root: Path, records, name="session", project="proj") -> Path:
    return _write(root / project / f"{name}.jsonl", records)


def write_spawn(root: Path, records, name="agent-one", folder="wf") -> Path:
    """One subagent transcript, in ``folder`` under the session's subagents."""
    path = root / "proj/sess/subagents" / folder / f"{name}.jsonl"
    return _write(path, records)


def _write(path: Path, records) -> Path:
    """Write records as JSONL. A ``str`` record is written raw (junk lines)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    lines = [r if isinstance(r, str) else json.dumps(r) for r in records]
    path.write_text("\n".join(lines) + "\n")
    return path
