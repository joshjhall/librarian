#!/usr/bin/env python3
"""container-health — read raw `docker inspect` JSON for wait-container.sh (#1433).

The container waiter's bash loop (wait-loop.sh) owns the clock and the bounded
`docker` / `incus exec … docker` calls; every JSON parse lives HERE, where it is
unit tested (tests/python/test_container_health.py). A hand-rolled
`until docker inspect … | grep healthy` loop reads a daemon that is down, a
permission error or a renamed field as "not healthy yet" and waits out the
ceiling. So any input this module cannot read with certainty is exit 3, NEVER
pending.

Subcommand (stdout is bare `key=value` lines):

  state [--allow-no-healthcheck] FILE
      FILE is the raw stdout of `docker inspect --type container NAME`: a JSON
      array of exactly one object. Prints `result=pass|fail|pending` and
      `detail=<name>:<status>[/<health>]`.

Rules, from .State.Status and .State.Health.Status:
  * exited / dead / paused / removing           -> fail (it will not come up)
  * created / restarting                        -> pending
  * running + healthy                           -> pass
  * running + starting                          -> pending
  * running + unhealthy                         -> fail
  * running with no healthcheck (Health absent, null, or Health.Status `none`)
      -> exit 3 "has no healthcheck", unless --allow-no-healthcheck, which
         accepts running as pass. "Running" is not "ready"; passing on it
         silently is the false pass this waiter exists to prevent.
  * any other Status or Health.Status value     -> exit 3 (never guessed at)
  * missing/mistyped Name, State or State.Status -> exit 3

The shape is Docker Engine API's ContainerInspect `State` object
(docs.docker.com/reference/api/engine), e.g.
  {"Status": "running", "Running": true, "Paused": false, "Restarting": false,
   "OOMKilled": false, "Dead": false, "Pid": 1, "ExitCode": 0, "Error": "",
   "StartedAt": "...", "FinishedAt": "...",
   "Health": {"Status": "healthy", "FailingStreak": 0, "Log": []}}
It was taken from those docs, NOT measured: the host this was written on has no
docker. Combining several containers is the waiter's job (any fail -> fail,
else any pending -> pending, else pass).

Exit codes: 0 ok; 2 usage; 3 unreadable input.
"""

from __future__ import annotations

import json
import sys

FAIL_STATUS = frozenset({"exited", "dead", "paused", "removing"})
PENDING_STATUS = frozenset({"created", "restarting"})
HEALTH_STATES = frozenset({"healthy", "starting", "unhealthy", "none"})

USAGE = "Usage: container-health.py state [--allow-no-healthcheck] FILE"


class InputError(Exception):
    """Input that cannot be read with certainty: always exit 3."""


class UsageError(Exception):
    """Bad arguments: exit 2."""


def load_json(path: str) -> object:
    try:
        with open(path, encoding="utf-8") as fh:
            text = fh.read()
    except (OSError, UnicodeDecodeError) as exc:
        raise InputError(f"cannot read {path}: {exc}") from exc
    if not text.strip():
        raise InputError(f"{path}: empty response")
    try:
        return json.loads(text)
    except json.JSONDecodeError as exc:
        raise InputError(f"{path}: not JSON ({exc.msg} at line {exc.lineno})") from exc
    except RecursionError as exc:
        raise InputError(f"{path}: JSON nested too deeply to parse") from exc


def require_str(obj: dict, key: str, where: str) -> str:
    if key not in obj:
        raise InputError(f"{where}: missing field '{key}'")
    value = obj[key]
    if not isinstance(value, str):
        raise InputError(
            f"{where}: field '{key}' is {type(value).__name__}, expected str"
        )
    return value


def the_container(doc: object) -> dict:
    """The one object of a `docker inspect NAME` array."""
    if not isinstance(doc, list):
        raise InputError(f"expected a JSON array, got {type(doc).__name__}")
    if len(doc) != 1:
        raise InputError(f"expected exactly one container, got {len(doc)}")
    obj = doc[0]
    if not isinstance(obj, dict):
        raise InputError(f"container entry is {type(obj).__name__}, expected object")
    return obj


def health_status(state: dict, where: str) -> str | None:
    """State.Health.Status, or None when no healthcheck is defined."""
    health = state.get("Health")
    if health is None:
        return None
    if not isinstance(health, dict):
        raise InputError(
            f"{where}: State.Health is {type(health).__name__}, expected object"
        )
    status = require_str(health, "Status", f"{where} State.Health")
    if status not in HEALTH_STATES:
        raise InputError(f"{where}: unknown State.Health.Status {status!r}")
    return None if status == "none" else status


def classify(doc: object, allow_no_healthcheck: bool = False) -> tuple[str, str]:
    """Return (result, detail) for one container's inspect output."""
    obj = the_container(doc)
    name = require_str(obj, "Name", "container").lstrip("/")
    where = f"container {name!r}"
    if "State" not in obj:
        raise InputError(f"{where}: missing field 'State'")
    state = obj["State"]
    if not isinstance(state, dict):
        raise InputError(
            f"{where}: field 'State' is {type(state).__name__}, expected object"
        )
    status = require_str(state, "Status", f"{where} State")
    # Read (and validate) health for every status, so a garbled Health is
    # never hidden behind an exited container.
    health = health_status(state, where)
    detail = f"{name}:{status}" + (f"/{health}" if health else "")
    if status in FAIL_STATUS:
        return "fail", detail
    if status in PENDING_STATUS:
        return "pending", detail
    if status != "running":
        raise InputError(f"{where}: unknown State.Status {status!r}")
    if health is None:
        if allow_no_healthcheck:
            return "pass", detail
        raise InputError(
            f"{where} has no healthcheck; pass --allow-no-healthcheck to accept running"
        )
    if health == "healthy":
        return "pass", detail
    if health == "starting":
        return "pending", detail
    return "fail", detail


def cmd_state(args: list[str]) -> list[str]:
    allow = False
    files = []
    for arg in args:
        if arg == "--allow-no-healthcheck":
            allow = True
        elif arg.startswith("-"):
            raise UsageError(f"unknown flag {arg!r}")
        else:
            files.append(arg)
    if len(files) != 1:
        raise UsageError("state takes exactly one FILE")
    result, detail = classify(load_json(files[0]), allow)
    return [f"result={result}", f"detail={detail}"]


def main(argv: list[str]) -> int:
    if not argv or argv[0] in ("-h", "--help"):
        print(USAGE)
        return 0 if argv else 2
    cmd, rest = argv[0], argv[1:]
    try:
        if cmd == "state":
            lines = cmd_state(rest)
        else:
            raise UsageError(f"unknown subcommand {cmd!r}")
    except UsageError as exc:
        print(f"container-health: {exc}\n{USAGE}", file=sys.stderr)
        return 2
    except Exception as exc:  # noqa: BLE001 — the exit-code contract is the point
        # InputError, and the backstop: an exception nobody anticipated must
        # still be exit 3, because an uncaught one exits 1 — "fail".
        msg = str(exc) if isinstance(exc, InputError) else f"unexpected error: {exc!r}"
        print(f"container-health: {msg}", file=sys.stderr)
        return 3
    for line in lines:
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
