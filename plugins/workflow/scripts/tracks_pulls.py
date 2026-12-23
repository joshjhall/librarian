"""tracks_pulls — PR/MR state for `tracks.sh report` (#1645).

Answers, for the lane items it is asked about: is there an open PR, what does its
CI say, which review cycle is it on, and which PRs merged when. Everything comes
from the forge. The `.worktrees/.status/golem-N.json` cache is never read: it
showed `planning` for lanes that had been in review for hours.

A PR belongs to an issue by its branch name, and only when the branch is in this
repository, because anyone can open a fork's PR with the same name.

The review cycle is the highest N in a `review cycle N` commit headline, the only
trace a cycle leaves on the PR. Without one the cycle is None, never a guess.

`--meta FILE` replaces the forge with an optional key; all fields but `number`
are optional:

  {"pulls": {"12": [{"number": 40, "state": "open", "draft": false,
                     "ci": "passing", "cycle": 2, "merged_at": null}]}}
"""

from __future__ import annotations

import datetime
import json
import re
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import quote

import tracks_meta as tm

MAX_MERGED = 10
MAX_OPEN = 20
_CYCLE = re.compile(r"\breview cycle (\d{1,4})\b", re.I)
_PASSED = {"SUCCESS", "NEUTRAL", "SKIPPED"}
_WAITING = {"PENDING", "EXPECTED"}
_GITLAB_CI = {
    "success": "passing",
    "failed": "failing",
    "canceled": "failing",
    "canceling": "failing",
    "skipped": "none",
}

_MERGED = (
    f"(headRefName:%s,states:MERGED,last:{MAX_MERGED})"
    "{totalCount nodes{number mergedAt isCrossRepository}}"
)
_OPEN = (
    f"(headRefName:%s,states:OPEN,last:{MAX_OPEN})"
    "{totalCount nodes{number isDraft mergeable isCrossRepository"
    " commits(last:100){nodes{commit{messageHeadline}}}"
    " head:commits(last:1){nodes{commit{statusCheckRollup{contexts(first:100)"
    "{totalCount nodes{__typename"
    " ... on CheckRun{name status conclusion startedAt"
    " checkSuite{app{slug} workflowRun{event workflow{id}}}}"
    " ... on StatusContext{context state}}}}}}}}}"
)


@dataclass(frozen=True)
class Pull:
    number: int
    state: str = "open"  # open | merged
    merged_at: datetime.datetime | None = None
    draft: bool = False
    # conflict | failing | unknown | pending | narrowed | passing | none
    ci: str = "none"
    cycle: int | None = None


Pulls = dict[int, list[Pull]]


def review_cycle(headlines: Iterable[str]) -> int | None:
    return max((int(n) for h in headlines for n in _CYCLE.findall(h)), default=None)


def _latest(nodes: list[dict]) -> list[dict]:
    """Drop the superseded runs of a check; the forge lists every run.

    Two jobs of one workflow that share a name cannot be told from a re-run.
    """
    kept: dict[tuple, dict] = {}
    for node in nodes:
        suite = node.get("checkSuite") or {}
        app = (suite.get("app") or {}).get("slug")
        run = suite.get("workflowRun") or {}
        workflow = (run.get("workflow") or {}).get("id")
        key = (check_name(node), app, workflow, run.get("event"))
        old = kept.get(key)
        # A run that has not started yet is the newest one.
        if old is None or _started(node) >= _started(old):
            kept[key] = node
    return list(kept.values())


def _started(node: dict) -> str:
    return node.get("startedAt") or "~"


def check_name(node: dict) -> str:
    return node["name"] if node["__typename"] == "CheckRun" else node["context"]


def _outcome(node: dict) -> str:
    if node["__typename"] == "CheckRun":
        if node["status"] != "COMPLETED":
            return "pending"
        return "passing" if node["conclusion"] in _PASSED else "failing"
    if node["state"] in _WAITING:
        return "pending"
    return "passing" if node["state"] in _PASSED else "failing"


def ci_state(contexts: dict | None, mergeable: str, gate: str) -> str:
    """One word for a PR's checks.

    ``gate`` names the merge gate of a repository with tiered CI. It is red by
    design after a narrowed run, so on its own it reads as `narrowed`.
    """
    if mergeable == "CONFLICTING":
        return "conflict"  # GitHub starts no pull_request run on such a head
    if not contexts or not contexts["nodes"]:
        return "none"
    if contexts["totalCount"] > len(contexts["nodes"]):
        # A failure on this page may have been re-run on a page not read.
        return "unknown"
    found = [(check_name(n), _outcome(n)) for n in _latest(contexts["nodes"])]
    failed = {name for name, outcome in found if outcome == "failing"}
    if failed - {gate}:
        return "failing"
    if any(outcome == "pending" for _, outcome in found):
        return "pending"
    return "narrowed" if failed else "passing"


def _ours(found: dict, limit: int, what: str) -> list[dict]:
    """The PRs that are not from a fork.

    The page holds the newest ones. When forks alone fill it, ours may be missing.
    """
    ours = [node for node in found["nodes"] if not node["isCrossRepository"]]
    if found["totalCount"] > limit and not ours:
        raise tm.MetaError(f"over {limit} {what}, and the newest are all from forks")
    return ours


def _github(forge: tm.GitHub, heads: set[int], items: list[int], gate: str) -> Pulls:
    pulls: Pulls = {}
    for at in range(0, len(items), tm.GITHUB_CHUNK):
        chunk = items[at : at + tm.GITHUB_CHUNK]
        fields = []
        for n in chunk:
            branch = json.dumps(f"{forge.prefix}{n}")
            fields.append(f"m{n}:pullRequests{_MERGED % branch}")
            if n in heads:
                fields.append(f"o{n}:pullRequests{_OPEN % branch}")
        repo = forge.query(" ".join(fields))
        for n in chunk:
            what = f"PRs use the branch name of #{n}"
            pulls[n] = [
                Pull(node["number"], "merged", tm.parse_time(node["mergedAt"]))
                for node in _ours(repo[f"m{n}"], MAX_MERGED, f"merged {what}")
            ]
            if n not in heads:
                continue
            live = _ours(repo[f"o{n}"], MAX_OPEN, f"open {what}")
            pulls[n] += [_github_open(node, gate) for node in live]
    return pulls


def _github_open(node: dict, gate: str) -> Pull:
    rollup = node["head"]["nodes"][0]["commit"]["statusCheckRollup"]
    return Pull(
        node["number"],
        draft=node["isDraft"],
        ci=ci_state(rollup and rollup["contexts"], node["mergeable"], gate),
        cycle=review_cycle(
            c["commit"]["messageHeadline"] for c in node["commits"]["nodes"]
        ),
    )


def _gitlab(forge: tm.GitLab, heads: set[int], items: list[int]) -> Pulls:
    pulls: Pulls = {}
    base = "projects/:id/merge_requests"
    for n in items:
        branch = quote(f"{forge.prefix}{n}", safe="")
        rows = tm.call_json(
            ["glab", "api", f"{base}?per_page=100&source_branch={branch}"]
        )
        ours = [r for r in rows if r["source_project_id"] == r["target_project_id"]]
        if len(rows) == 100 and not ours:
            raise tm.MetaError(
                f"100 or more MRs use the branch name of #{n}, and the newest are"
                " all from forks"
            )
        pulls[n] = []
        for row in ours:
            iid = row["iid"]
            if row["state"] == "merged":
                # GitLab has no merge time for some very old MRs. Those say
                # nothing about this run.
                if merged := tm.parse_time(row["merged_at"]):
                    pulls[n].append(Pull(iid, "merged", merged))
            elif row["state"] in ("opened", "locked") and n in heads:
                full = tm.call_json(["glab", "api", f"{base}/{iid}"])
                commits = tm.call_json(
                    ["glab", "api", f"{base}/{iid}/commits?per_page=100"]
                )
                status = (full["head_pipeline"] or {}).get("status")
                ci = _GITLAB_CI.get(status, "pending") if status else "none"
                pulls[n].append(
                    Pull(
                        iid,
                        draft=full["draft"],
                        ci="conflict" if full["has_conflicts"] else ci,
                        cycle=review_cycle(c["title"] for c in commits),
                    )
                )
    return pulls


def fetch(
    forge: tm.GitHub | tm.GitLab, heads: set[int], others: set[int], gate: str = ""
) -> Pulls:
    """Merged PRs of every item, and also the open ones of ``heads``."""
    items = sorted(heads | others)
    if not items:
        return {}
    try:
        if isinstance(forge, tm.GitLab):
            return _gitlab(forge, heads, items)
        return _github(forge, heads, items, gate)
    except (KeyError, IndexError, TypeError, AttributeError) as exc:
        raise tm.MetaError(f"unexpected answer from the forge: {exc!r}") from exc


def from_file(path: Path) -> Pulls:
    try:
        raw = json.loads(path.read_text(encoding="utf-8")).get("pulls", {})
        pulls = {
            int(key): [
                Pull(**row | {"merged_at": tm.parse_time(row.get("merged_at"))})
                for row in rows
            ]
            for key, rows in raw.items()
        }
        for pull in (p for found in pulls.values() for p in found):
            if pull.state not in ("open", "merged"):
                raise ValueError(f"PR {pull.number} is neither open nor merged")
            if (pull.state == "merged") != (pull.merged_at is not None):
                raise ValueError(f"PR {pull.number}: state and merged_at disagree")
        return pulls
    except (OSError, ValueError, AttributeError, TypeError) as exc:
        raise tm.MetaError(f"cannot read --meta {path}: {exc}") from exc
