"""tracks_store — load, validate and atomically write tracks.json (#1647).

Imported by tracks.py, the only writer of `.worktrees/.status/tracks.json`.

The schema is READ from skills/orchestrate/schemas/tracks.schema.json rather
than restated here, so the documented shape and the enforced one cannot drift.
`check_schema` interprets the draft-07 keywords that file uses and raises on any
other, because an ignored keyword would be a rule that silently does nothing.

`check_invariants` adds what a schema cannot say: no duplicate lane or issue, a
head that is in its own lane, batches whose anchor is queued and whose members
are not.
"""

from __future__ import annotations

import contextlib
import fcntl
import json
import os
import re
import tempfile
from collections.abc import Iterator
from pathlib import Path

SCHEMA_PATH = (
    Path(__file__).resolve().parent.parent
    / "skills/orchestrate/schemas/tracks.schema.json"
)

# Keywords with no validation effect here. `format` is an annotation in draft-07.
ANNOTATIONS = frozenset({"$schema", "$id", "title", "description", "format"})
TYPES = {
    "object": dict,
    "array": list,
    "string": str,
    "boolean": bool,
    "integer": int,
}


class StoreError(Exception):
    """tracks.json is missing, malformed, or cannot be written: exit 3."""


def _is_type(value: object, name: str) -> bool:
    if name not in TYPES:
        raise StoreError(f"tracks schema uses unsupported type {name!r}")
    # bool is an int subclass in Python, but not an integer in JSON.
    if name == "integer" and isinstance(value, bool):
        return False
    return isinstance(value, TYPES[name])


def check_schema(value: object, schema: dict, where: str = "tracks.json") -> list[str]:
    """Every violation of ``schema`` in ``value``, as readable strings."""
    errors: list[str] = []
    if "type" in schema and not _is_type(value, schema["type"]):
        return [f"{where}: expected {schema['type']}, got {json.dumps(value)[:60]}"]
    props = schema.get("properties", {})
    for key, rule in schema.items():
        if key in ANNOTATIONS or key in ("type", "properties"):
            continue
        if key == "required":
            errors += [f"{where}: missing '{k}'" for k in rule if k not in value]
        elif key == "minimum":
            if value < rule:
                errors.append(f"{where}: {value} is below {rule}")
        elif key == "maximum":
            if value > rule:
                errors.append(f"{where}: {value} is above {rule}")
        elif key == "minItems":
            if len(value) < rule:
                errors.append(f"{where}: needs at least {rule} item(s)")
        elif key == "pattern":
            if not re.search(rule, value):
                errors.append(f"{where}: {value!r} does not match {rule}")
        elif key == "items":
            for i, item in enumerate(value):
                errors += check_schema(item, rule, f"{where}[{i}]")
        elif key == "propertyNames":
            for name in value:
                errors += check_schema(name, rule, f"{where} key")
        elif key == "additionalProperties":
            for name in value:
                if name in props:
                    continue
                if rule is False:
                    errors.append(f"{where}: unknown field '{name}'")
                elif isinstance(rule, dict):
                    errors += check_schema(value[name], rule, f"{where}.{name}")
        else:
            raise StoreError(f"tracks schema uses unsupported keyword {key!r}")
    for name, sub in props.items():
        if name in value:
            errors += check_schema(value[name], sub, f"{where}.{name}")
    return errors


def check_invariants(doc: dict) -> list[str]:
    """Rules across fields. Assumes ``check_schema`` already passed."""
    errors: list[str] = []
    lanes: set[int] = set()
    home: dict[int, int] = {}
    for track in doc["tracks"]:
        lane = track["lane"]
        if lane in lanes:
            errors.append(f"lane {lane} appears twice")
        lanes.add(lane)
        for issue in track["issues"]:
            if issue in home:
                errors.append(f"#{issue} is in lane {home[issue]} and lane {lane}")
            home[issue] = lane
        if "head" in track and track["head"] not in track["issues"]:
            errors.append(f"lane {lane}: head #{track['head']} is not in the lane")
    batched: dict[int, str] = {}
    for anchor, members in doc.get("batches", {}).items():
        if int(anchor) not in home:
            errors.append(f"batch anchor #{anchor} is in no lane")
        for member in members:
            if member == int(anchor):
                continue
            if member in home:
                errors.append(
                    f"#{member} is batched under #{anchor} but still in lane"
                    f" {home[member]}"
                )
            if member in batched:
                errors.append(
                    f"#{member} is in two batches (#{batched[member]}, #{anchor})"
                )
            batched[member] = anchor
    ids = [policy["id"] for policy in doc.get("policies", [])]
    errors += [
        f"policy id {i} is used twice" for i in sorted(set(ids)) if ids.count(i) > 1
    ]
    return errors


def validate(doc: object, what: str) -> dict:
    """Return ``doc`` if it is a valid plan, else raise naming every problem."""
    try:
        schema = json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise StoreError(f"cannot read the tracks schema: {exc}") from exc
    errors = check_schema(doc, schema)
    if not errors:
        errors = check_invariants(doc)
    if errors:
        raise StoreError(f"{what}:\n  " + "\n  ".join(errors))
    return doc


def parse(text: str, what: str) -> dict:
    try:
        doc = json.loads(text)
    except ValueError as exc:
        raise StoreError(f"{what} is not valid JSON: {exc}") from exc
    return validate(doc, f"{what} is malformed; nothing was written")


def load(path: Path) -> dict:
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError as exc:
        raise StoreError(
            f"no plan at {path}; compose one with /workflow:orchestrate tracks"
        ) from exc
    except (OSError, ValueError) as exc:
        raise StoreError(f"cannot read {path}: {exc}") from exc
    return parse(text, str(path))


def save(path: Path, doc: dict) -> None:
    """Validate, then replace ``path`` in one rename.

    The temp file sits beside the plan: a rename across filesystems is a copy,
    and an interrupted copy would leave half a plan.
    """
    validate(doc, "refusing to write a malformed plan; the file is unchanged")
    try:
        mode = path.stat().st_mode & 0o777 if path.exists() else 0o644
        fd, tmp = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                handle.write(json.dumps(doc, indent=2, ensure_ascii=False) + "\n")
                handle.flush()
                os.fsync(handle.fileno())
            os.chmod(tmp, mode)
            os.replace(tmp, path)
        except BaseException:
            with contextlib.suppress(OSError):
                os.unlink(tmp)
            raise
    except OSError as exc:
        raise StoreError(f"cannot write {path}: {exc}") from exc


@contextlib.contextmanager
def locked(status_dir: Path, create: bool = False) -> Iterator[None]:
    """Hold the plan's lock, so two sessions cannot lose each other's edit.

    ``create`` makes the status dir first: `init` can be the first thing that
    ever writes there.
    """
    try:
        if create:
            status_dir.mkdir(parents=True, exist_ok=True)
        handle = open(status_dir / ".tracks.lock", "a", encoding="utf-8")
    except OSError as exc:
        raise StoreError(f"cannot lock {status_dir}: {exc}") from exc
    with handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as exc:
            raise StoreError(
                f"another tracks.sh holds {status_dir}/.tracks.lock; try again"
            ) from exc
        yield


def read_seen(status_dir: Path) -> set[int]:
    """The issues listed in .followup-seen; none when there is no such file."""
    path = status_dir / ".followup-seen"
    try:
        old = path.read_text(encoding="utf-8") if path.exists() else ""
    except (OSError, ValueError) as exc:
        raise StoreError(f"cannot read {path}: {exc}") from exc
    return {int(word) for word in old.split() if word.isascii() and word.isdigit()}


def append_seen(status_dir: Path, issue: int) -> bool:
    """Add ``issue`` to .followup-seen unless listed. True when it was added."""
    path = status_dir / ".followup-seen"
    try:
        old = path.read_text(encoding="utf-8") if path.exists() else ""
        if str(issue) in old.split():
            return False
        with open(path, "a", encoding="utf-8") as handle:
            if old and not old.endswith("\n"):
                handle.write("\n")
            handle.write(f"{issue}\n")
    except (OSError, ValueError) as exc:
        raise StoreError(f"cannot append #{issue} to {path}: {exc}") from exc
    return True
