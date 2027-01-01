"""Stand-ins that the tests of lane*.py share (#1777).

`FakeEnv` answers for the sibling scripts and records each call; git is real.
`FakeForge` answers GraphQL queries from plain rows, through the real parsing.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from dataclasses import dataclass, field

from conftest import load_tool

lane = load_tool("plugins/workflow/scripts/lane.py")
lc, lr, lw, tm, ts = lane.lc, lane.lr, lane.lw, lane.tm, lane.ts
lf, tl = lc.lf, lc.tl
le = load_tool("plugins/workflow/scripts/lane_env.py")
tree = lc.lane_tree
# The copy of lane_env that the tools themselves use.
used = sys.modules[lc.Env.__module__]
Done, Env, LaneError = used.Done, used.Env, used.LaneError

START = "2026-12-01T10:00:00Z"
LATER = "2026-12-01T12:00:00Z"
BEFORE = "2026-11-01T10:00:00Z"
HEAD = "a" * 40


def git(where, *args, check=True):
    clean = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    clean["GIT_ALLOW_PROTOCOL"] = "file"
    who = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
    argv = ["git", *who, "-c", "commit.gpgsign=false", *args]
    done = subprocess.run(
        argv, cwd=where, env=clean, check=check, capture_output=True, text=True
    )
    return done.stdout.strip()


@dataclass(frozen=True)
class FakeEnv(Env):
    # script name -> a Done, or a function of the arguments that returns one
    answers: dict = field(default_factory=dict)
    calls: list = field(default_factory=list)
    tmux: list = field(default_factory=lambda: [Done(0)])

    def script(self, name, *args, timeout=0):
        self.calls.append((name, *(str(a) for a in args)))
        answer = self.answers.get(name)
        if answer is None:
            raise AssertionError(f"unexpected call of {name} {args}")
        return answer(*(str(a) for a in args)) if callable(answer) else answer

    def tmux_ls(self):
        return self.tmux[-1]

    def ran(self):
        """The calls that change something, without their options."""
        writers = ("worktree-rm.sh", "worktree-new.sh", "golem-launch.sh")
        found = [c for c in self.calls if c[0] in writers or "advance" in c]
        return [c[0] for c in found]


class FakeForge(tm.GitHub):
    def __init__(self):
        super().__init__("feature/issue-")
        self.pulls = {}  # issue -> list of PR nodes
        self.branches = set()  # issues whose branch still exists
        self.issues_new = []  # newest first
        self.labels = {}
        self.closed = set()
        self.error = None
        self.queries = []

    def query(self, fields, partial=False):
        self.queries.append(fields)
        if self.error:
            raise tm.MetaError(self.error)
        repo = {"nameWithOwner": "o/r"}
        for n in re.findall(r"\br(\d+):ref\(", fields):
            repo[f"r{n}"] = {"name": "x"} if int(n) in self.branches else None
        for n in re.findall(r"\bp(\d+):pullRequests\(", fields):
            nodes = self.pulls.get(int(n), [])
            repo[f"p{n}"] = {"totalCount": len(nodes), "nodes": nodes}
        for n in re.findall(r"\bi(\d+):issue\(", fields):
            names = [{"name": name} for name in self.labels.get(int(n), [])]
            repo[f"i{n}"] = {
                "state": "CLOSED" if int(n) in self.closed else "OPEN",
                "body": "",
                "createdAt": START,
                "closedAt": None,
                "labels": {"nodes": names},
                "blockedBy": {"pageInfo": {"hasNextPage": False}, "nodes": []},
            }
        if "issues(first" in fields:
            repo["issues"] = {
                "pageInfo": {"hasNextPage": False, "endCursor": None},
                "nodes": self.issues_new,
            }
        return repo


def run(name="lint", conclusion="SUCCESS", event="pull_request", **fields):
    suite = {
        "app": {"slug": "actions"},
        "workflowRun": {"event": event, "workflow": {"id": "w"}},
    }
    return {
        "__typename": "CheckRun",
        "name": name,
        "status": "COMPLETED",
        "conclusion": conclusion,
        "startedAt": START,
        "checkSuite": suite,
    } | fields


def contexts(*nodes, total=None):
    count = len(nodes) if total is None else total
    return {"totalCount": count, "nodes": list(nodes)}


def pull(number=40, state="MERGED", head=HEAD, checks=(), ended=LATER, **fields):
    nodes = checks if isinstance(checks, dict) else contexts(*(checks or [run()]))
    commit = {"oid": head, "statusCheckRollup": {"contexts": nodes}}
    return {
        "number": number,
        "state": state,
        "isCrossRepository": False,
        "headRefOid": head,
        "mergedAt": ended if state == "MERGED" else None,
        "closedAt": None if state == "OPEN" else ended,
        "mergeCommit": {"oid": "b" * 40} if state == "MERGED" else None,
        "commits": {"nodes": [{"commit": commit}]},
    } | fields


def closed(*issues):
    names = ", ".join(f"#{n}" for n in issues)
    return Done(0, f"closed={names}\nopen=none\nresult=closed\n")


def still_open(*issues):
    names = ", ".join(f"#{n}" for n in issues)
    return Done(1, f"closed=none\nopen={names}\nresult=open\n")


def add_worktree(root, issue):
    """A real linked worktree on the issue's branch; returns its HEAD."""
    path = root / ".worktrees" / f"issue-{issue}"
    git(root, "worktree", "add", "-q", "-b", f"feature/issue-{issue}", str(path))
    return git(path, "rev-parse", "HEAD")


def write_plan(env, *lanes, **extra):
    env.status_dir.mkdir(parents=True, exist_ok=True)
    doc = {"tracks": list(lanes), "rationale": [f"{START} tracks.sh init: 1"]}
    path = env.status_dir / "tracks.json"
    path.write_text(json.dumps(doc | extra), encoding="utf-8")
    return path


def make_env(tmp_path, **fields):
    root = tmp_path / "repo"
    root.mkdir()
    git(root, "init", "-q")
    git(root, "commit", "-q", "--allow-empty", "-m", "init")
    status = root / ".worktrees" / ".status"
    return FakeEnv(root=root, status_dir=status, **fields)
