"""lane_env — where a lane.sh command runs, and how it calls its siblings (#1777).

`Env` holds what lane.sh resolved. `Env.script` runs another script of this
plugin from the main checkout. A call that could not run comes back as a failed
`Done`, so every caller has one thing to check and none can read it as an answer.
"""

from __future__ import annotations

import contextlib
import fcntl
import os
import subprocess
import tempfile
from collections.abc import Iterator, Mapping
from dataclasses import dataclass
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
CALL_TIMEOUT = 120
# The exit code of a call that never ran, or never finished.
NOT_RUN = -1


class LaneError(Exception):
    """The command cannot go on, and nothing was changed: exit 3."""


def one_line(text: str, limit: int = 300) -> str:
    return " ".join(text.split())[:limit]


@dataclass(frozen=True)
class Done:
    rc: int
    out: str = ""
    err: str = ""

    @property
    def why(self) -> str:
        """What a failed call said, on one line."""
        said = one_line(self.err) or one_line(self.out) or "no output"
        return said if self.rc == NOT_RUN else f"exit {self.rc}: {said}"

    def value(self, key: str) -> str:
        """The value of a `key=value` line, or "" when there is none."""
        for line in self.out.splitlines():
            if line.startswith(f"{key}="):
                return line[len(key) + 1 :]
        return ""


def call(argv: list[str], cwd: Path, timeout: float = CALL_TIMEOUT) -> Done:
    try:
        done = subprocess.run(
            argv,
            cwd=cwd,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            errors="replace",
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return Done(NOT_RUN, err=f"{Path(argv[0]).name} gave no answer in {timeout}s")
    except OSError as exc:
        return Done(NOT_RUN, err=f"cannot run {argv[0]}: {exc.strerror}")
    return Done(done.returncode, done.stdout, done.stderr)


@dataclass(frozen=True)
class Env:
    root: Path
    status_dir: Path
    worktree_dir: str = ".worktrees"
    prefix: str = "feature/issue-"
    gate: str = ""
    forge: str = "gh"
    scripts: Path = SCRIPTS

    @classmethod
    def read(cls, environ: Mapping[str, str]) -> Env:
        if missing := [n for n in ("LANE_ROOT", "LANE_STATUS_DIR") if n not in environ]:
            raise LaneError(f"{', '.join(missing)} not set; run this through lane.sh")
        return cls(
            root=Path(environ["LANE_ROOT"]),
            status_dir=Path(environ["LANE_STATUS_DIR"]),
            worktree_dir=environ.get("GOLEM_WORKTREE_DIR") or cls.worktree_dir,
            prefix=environ.get("GOLEM_BRANCH_PREFIX") or cls.prefix,
            gate=environ.get("LANE_GATE", ""),
            forge=environ.get("LANE_FORGE") or cls.forge,
        )

    def worktree(self, issue: int) -> Path:
        # An absolute worktree dir replaces the root, as in the shell scripts.
        return self.root / self.worktree_dir / f"issue-{issue}"

    def branch(self, issue: int) -> str:
        return f"{self.prefix}{issue}"

    def script(self, name: str, *args: object, timeout: float = CALL_TIMEOUT) -> Done:
        argv = [str(self.scripts / name), *(str(a) for a in args)]
        return call(argv, self.root, timeout)

    def git(self, where: Path, *args: str) -> Done:
        return call(["git", *args], where)

    @contextlib.contextmanager
    def lock(self, name: str) -> Iterator[None]:
        """Hold ``name`` for this process; refuse when another one has it."""
        path = self.status_dir / f".{name}.lock"
        try:
            handle = open(path, "a", encoding="utf-8")
        except OSError as exc:
            raise LaneError(f"cannot open {path}: {exc.strerror}") from exc
        with handle:
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError as exc:
                raise LaneError(f"another {name} holds {path}") from exc
            yield


def live_golems(env: Env) -> dict[int, str]:
    """Every live golem of this repository, and its owner."""
    done = env.script("golem-owner.sh", "list", "--all")
    if done.rc != 0:
        raise LaneError(f"cannot list the golem sessions: {done.why}")
    rows = (line.split("\t") for line in done.out.splitlines() if line)
    try:
        return {int(name.removeprefix("golem-")): owner for name, owner in rows}
    except ValueError as exc:
        raise LaneError(f"cannot read golem-owner.sh list: {one_line(done.out)}") from (
            exc
        )


def write_atomic(path: Path, text: str) -> None:
    """Replace ``path`` in one rename, so no reader sees half a file."""
    fd, tmp = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.replace(tmp, path)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(tmp)
        raise
