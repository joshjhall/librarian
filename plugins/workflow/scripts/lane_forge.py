"""lane_forge — what GitHub says about golem branches and new issues (#1777).

Reads only. A question that GitHub did not fully answer raises `MetaError`: a
short page or an odd shape must never read as "no PR" or "no new issue".

A PR belongs to an issue by its branch name, and only when the branch is in this
repository, because anyone can open a fork's PR with the same name. Of several,
the newest counts.
"""

from __future__ import annotations

import datetime
import json
from collections.abc import Iterable
from dataclasses import dataclass

import tracks_meta as tm

MAX_PULLS = 20
ISSUE_PAGES = 10

_CHECKS = (
    " commits(last:1){nodes{commit{oid statusCheckRollup{contexts(first:100)"
    "{totalCount nodes{__typename"
    " ... on CheckRun{name status conclusion startedAt"
    " checkSuite{app{slug} workflowRun{event workflow{id}}}}"
    " ... on StatusContext{context state}}}}}}}"
)


@dataclass(frozen=True)
class Pull:
    number: int
    state: str  # open | closed | merged
    head: str
    merge_commit: str | None = None
    # When it was merged or closed; None while it is open.
    ended: datetime.datetime | None = None
    # The checks of `head`, or None when it has none. Only `read_branch` asks.
    checks: dict | None = None


@dataclass(frozen=True)
class Branch:
    exists: bool
    pull: Pull | None


@dataclass(frozen=True)
class NewIssue:
    number: int
    title: str


def _pull(node: dict) -> Pull:
    checks = None
    if "commits" in node:
        commit = node["commits"]["nodes"][0]["commit"]
        if commit["oid"] != node["headRefOid"]:
            raise tm.MetaError(
                f"PR #{node['number']}: its checks are for {commit['oid']},"
                f" not its head {node['headRefOid']}"
            )
        rollup = commit["statusCheckRollup"]
        checks = rollup and rollup["contexts"]
    return Pull(
        number=node["number"],
        state=node["state"].lower(),
        head=node["headRefOid"],
        merge_commit=(node["mergeCommit"] or {}).get("oid"),
        ended=tm.parse_time(node["mergedAt"] or node["closedAt"]),
        checks=checks,
    )


def _newest(found: dict, branch: str) -> Pull | None:
    ours = [node for node in found["nodes"] if not node["isCrossRepository"]]
    if not ours:
        if found["totalCount"] > len(found["nodes"]):
            raise tm.MetaError(f"the newest PRs from {branch} are all from forks")
        return None
    return _pull(max(ours, key=lambda node: node["number"]))


def _read(forge: tm.GitHub, issues: list[int], checks: str) -> dict[int, Branch]:
    fields = []
    for n in issues:
        branch = f"{forge.prefix}{n}"
        fields.append(
            f"r{n}:ref(qualifiedName:{json.dumps(f'refs/heads/{branch}')}){{name}}"
            f" p{n}:pullRequests(headRefName:{json.dumps(branch)},last:{MAX_PULLS})"
            "{totalCount nodes{number state isCrossRepository headRefOid"
            f" mergedAt closedAt mergeCommit{{oid}}{checks}}}}}"
        )
    try:
        repo = forge.query(" ".join(fields))
        return {
            n: Branch(
                exists=repo[f"r{n}"] is not None,
                pull=_newest(repo[f"p{n}"], f"{forge.prefix}{n}"),
            )
            for n in issues
        }
    except (KeyError, IndexError, TypeError, AttributeError) as exc:
        raise tm.MetaError(f"unexpected answer from the forge: {exc!r}") from exc


def read_branch(forge: tm.GitHub, issue: int) -> Branch:
    """The issue's branch and newest PR, with the checks of the PR's head."""
    return _read(forge, [issue], _CHECKS)[issue]


def read_branches(forge: tm.GitHub, issues: Iterable[int]) -> dict[int, Branch]:
    """The same for many issues in one call, without the checks."""
    wanted = sorted(set(issues))
    return _read(forge, wanted, "") if wanted else {}


def new_issues(forge: tm.GitHub, since: datetime.datetime) -> list[NewIssue]:
    """Issues created at ``since`` or later, oldest first."""
    found: list[NewIssue] = []
    after = ""
    try:
        for _ in range(ISSUE_PAGES):
            page = forge.query(
                f"issues(first:100{after},orderBy:{{field:CREATED_AT,direction:DESC}})"
                "{pageInfo{hasNextPage endCursor} nodes{number title createdAt}}"
            )["issues"]
            for node in page["nodes"]:
                if tm.parse_time(node["createdAt"]) < since:
                    return found[::-1]
                found.append(NewIssue(node["number"], node["title"]))
            if not page["pageInfo"]["hasNextPage"]:
                return found[::-1]
            after = f",after:{json.dumps(page['pageInfo']['endCursor'])}"
    except (KeyError, TypeError, AttributeError) as exc:
        raise tm.MetaError(f"unexpected answer from the forge: {exc!r}") from exc
    raise tm.MetaError(
        f"over {ISSUE_PAGES * 100} issues since {since.isoformat()}; not all were read"
    )
