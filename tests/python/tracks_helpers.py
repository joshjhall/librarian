"""Plans and issue metadata that the tests of tracks*.py share (#1655).

`Plan` runs the CLI on a status dir. `plan`, `meta` and `lanes` build the plain
values that the rule modules take.
"""

from __future__ import annotations

import json
import re

from conftest import load_tool

tracks = load_tool("plugins/workflow/scripts/tracks.py")
tm = tracks.tm

BASE = {
    "tracks": [
        {"lane": 0, "issues": [1, 2, 3, 4, 5, 6], "head": 1, "dispatched": True},
        {"lane": 1, "issues": [10, 11], "head": 10, "dispatched": True},
    ],
    "rationale": ["composed"],
}


class Plan:
    """A status dir holding one plan, and a way to run the CLI on it."""

    def __init__(self, tmp_path, run_main):
        self.dir = tmp_path / "status"
        self.dir.mkdir()
        self.path = self.dir / "tracks.json"
        self.seen = self.dir / ".followup-seen"
        self.meta = tmp_path / "meta.json"
        self._run_main = run_main
        self.write(BASE)
        self.issues()

    def write(self, doc):
        self.path.write_text(json.dumps(doc), encoding="utf-8")

    def issues(self, prs=None, **fields):
        """Issues 1-29, open, small and by a trusted author; ``i9={...}`` overrides."""
        base = {"state": "open", "labels": ["effort/small"], "body": ""}
        found = {str(n): base | {"author_can_push": True} for n in range(1, 30)}
        for name, change in fields.items():
            found[name[1:]].update(change)
        doc = {"issues": found, "prs": prs or {}}
        self.meta.write_text(json.dumps(doc), encoding="utf-8")

    def apply(self, command):
        """Apply what the command proposes now; with no proposal, an unused id."""
        found = re.search(r"^proposal=(\w+)$", self.run(command)[1], re.M)
        return self.run(command, "--apply", "--expect", found[1] if found else "x")

    def run(self, *argv, meta=True):
        flags = ["--status-dir", str(self.dir)]
        if meta:
            flags += ["--meta", str(self.meta)]
        return self._run_main(tracks, [*flags, *[str(a) for a in argv]])

    @property
    def doc(self):
        return json.loads(self.path.read_text(encoding="utf-8"))

    def lane(self, number):
        return next(t for t in self.doc["tracks"] if t["lane"] == number)


def drain_lane_1(plan):
    doc = plan.doc
    doc["tracks"][1]["issues"] = [10]
    plan.write(doc)


def set_levels(plan, *levels):
    doc = plan.doc
    for track, level in zip(doc["tracks"], levels, strict=True):
        track["autonomy_level"] = level
    plan.write(doc)


def plan(*lanes, **extra):
    """Dispatched lanes, each headed by its first issue."""
    tracks = [
        {"lane": n, "issues": list(issues), "head": issues[0], "dispatched": True}
        for n, issues in enumerate(lanes)
    ]
    return {"tracks": tracks, **extra}


def meta(bodies=None, efforts=None, labels=None, closed=(), prs=None, top=60):
    out = tm.Meta(prs={n: frozenset(p) for n, p in (prs or {}).items()})
    for n in range(1, top):
        effort = (efforts or {}).get(n, "small")
        out.issues[n] = tm.make_issue(
            n,
            "closed" if n in closed else "open",
            [f"effort/{effort}", *(labels or {}).get(n, [])],
            (bodies or {}).get(n, ""),
        )
    return out


def lanes(doc):
    return [t["issues"] for t in doc["tracks"]]
