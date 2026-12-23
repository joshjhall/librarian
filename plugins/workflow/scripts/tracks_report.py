"""tracks_report — the read-only `tracks.sh status` and `tracks.sh report`.

`status` lists the work left per lane. `report` (#1645) adds what each lane head's
PR is doing, how fast PRs merge, and whether the run converges. Reference, with
the JSON shape: skills/orchestrate/tracks-cli.md.

How `report` decides:
  done      A closed issue, and every issue at or before its lane's merged head,
            open or not: a PR that only contributes to an issue leaves it open.
  added     An issue placed, or filed, after the run began. The rest are original.
  finished  When the issue closed, or else when its PR merged.
  flow      Finished minus added, in the window. Counted in issues and in effort
            weight, because a queue of small follow-ups can grow in count while
            the work left shrinks.
  lineage   An original issue and the follow-ups that descend from it, by
            generation. Follow-ups complete the intent of the first batch, so
            growth is healthy while each generation is smaller than the last. The
            headline is the roll-up of the lineages, never the queue length.
"""

from __future__ import annotations

import copy
import datetime
import json
import os
import re
from collections.abc import Iterable
from dataclasses import dataclass, field
from pathlib import Path
from typing import TYPE_CHECKING

import tracks_meta as tm
import tracks_plan as tp
import tracks_pulls as tl
import tracks_store as ts

if TYPE_CHECKING:
    from tracks import Tool

JSON_VERSION = 1
# Fewer merges than this in the window say nothing about the rate.
MIN_MERGES = 3
STAMP = "%Y-%m-%dT%H:%M:%SZ"

# The lines tracks.py writes; the tests run the real writer against these.
_LINE = r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ) tracks\.sh "
_INIT = re.compile(_LINE + r"init: ")
_PLACED = re.compile(_LINE + r"place: #(\d+) placed on lane ")
_ADVANCED = re.compile(_LINE + r"advance: lane (\d+) head -> #(\d+)\b")

Time = datetime.datetime


def clock() -> Time:
    return datetime.datetime.now(datetime.UTC)


def refs(issues: Iterable[int]) -> str:
    return ", ".join(f"#{i}" for i in issues) or "none"


def stamp(time: Time | None) -> str | None:
    return time and time.astimezone(datetime.UTC).strftime(STAMP)


# --- status ------------------------------------------------------------------


def lane_report(doc: dict, meta: tm.Meta, track: dict) -> dict:
    left = tp.open_items(doc, meta, tp.remaining(track))
    top = tp.head(track)
    if tp.pending(track):
        state = "pending"
    else:
        state = "done" if tp.in_flight(doc, meta, track) is None else "in-flight"
    everyone = [n for i in left for n in sorted(tp.members_of(doc, i))]
    return {
        "lane": track["lane"],
        "head": top,
        "head_state": state,
        "remaining": left,
        "remaining_count": len(left),
        "remaining_weight": tp.lane_weight(doc, meta, track),
        "drained": not left,
        "unlabelled": [
            n for n in everyone if meta.get(n).effort is None and not meta.get(n).closed
        ],
    }


def cmd_status(tool: Tool) -> int:
    doc = tool.load()
    meta = tool.meta(doc)
    lanes = [lane_report(doc, meta, t) for t in doc["tracks"]]
    waiting = [p["id"] for p in doc.get("policies", []) if "applied" not in p]
    if tool.args.json:
        report = {
            "lanes": lanes,
            "total_count": sum(r["remaining_count"] for r in lanes),
            "total_weight": sum(r["remaining_weight"] for r in lanes),
            "policies_waiting": waiting,
        }
        print(json.dumps(report, indent=2))
        return 0
    for row in lanes:
        print(
            f"lane {row['lane']}: head #{row['head']} ({row['head_state']}),"
            f" {row['remaining_count']} left, weight {row['remaining_weight']}:"
            f" {refs(row['remaining'])}"
        )
        if row["unlabelled"]:
            print(f"  no effort label, counted as medium: {refs(row['unlabelled'])}")
    if waiting:
        print(f"policies waiting: {', '.join(str(i) for i in waiting)}")
    return 0


# --- what the plan's own log says --------------------------------------------


@dataclass
class Log:
    started: Time | None = None
    placed: dict[int, Time] = field(default_factory=dict)
    advanced: dict[tuple[int, int], Time] = field(default_factory=dict)


def read_log(doc: dict) -> Log:
    log = Log()
    for line in doc.get("rationale", []):
        if found := _INIT.match(line):
            log.started = tm.parse_time(found[1])
        elif found := _PLACED.match(line):
            log.placed.setdefault(int(found[2]), tm.parse_time(found[1]))
        elif found := _ADVANCED.match(line):
            log.advanced[int(found[2]), int(found[3])] = tm.parse_time(found[1])
    return log


# --- one fact sheet per issue ------------------------------------------------


@dataclass
class Item:
    """One issue in a lane. A batch gives one per member."""

    issue: tm.Issue
    done: bool
    finished: Time | None
    added: bool
    added_at: Time | None

    @property
    def number(self) -> int:
        return self.issue.number

    @property
    def weight(self) -> int:
        return self.issue.weight


def weigh(items: Iterable[Item]) -> int:
    return sum(i.weight for i in items)


def head_stage(track: dict, meta: tm.Meta, doc: dict, pulls: tl.Pulls, log: Log):
    """The head's stage and the PR that decides it. Read from PR state only."""
    top = tp.head(track)
    if tp.pending(track):
        return "pending", None
    mine = pulls.get(top, [])
    live = [p for p in mine if p.state == "open"]
    if live:
        return "open", max(live, key=lambda p: p.number)
    # An issue worked in several slices has older merged PRs on the same branch.
    # A lane's first head has no `advance` line: `init` dispatched it.
    since = log.advanced.get((track["lane"], top), log.started)
    merged = [p for p in mine if p.state == "merged"]
    if since is not None:
        merged = [p for p in merged if p.merged_at >= since]
    if merged:
        return "merged", max(merged, key=lambda p: p.merged_at)
    if not tp.open_items(doc, meta, [top]):
        return "closed", None
    return "no-pr", None


def asked_pulls(doc: dict, meta: tm.Meta, since: Time) -> tuple[set[int], set[int]]:
    """The dispatched heads, and the passed items whose PRs still matter.

    An item that closed before the window has nothing left to report, so the
    number of PRs read does not follow the length of the queue.
    """
    heads, others = set(), set()
    for track in doc["tracks"]:
        if tp.pending(track):
            continue
        heads.add(tp.head(track))
        for item in track["issues"][: tp.head_index(track)]:
            members = [meta.get(n) for n in tp.members_of(doc, item)]
            if any(m.closed_at is None or m.closed_at >= since for m in members):
                others.add(item)
    return heads, others - heads


def read_items(
    doc: dict, meta: tm.Meta, track: dict, stage: str, pulls: tl.Pulls, log: Log, seen
) -> list[Item]:
    at = -1 if stage == "pending" else tp.head_index(track)
    found = []
    for index, anchor in enumerate(track["issues"]):
        passed = index < at or (index == at and stage in ("merged", "closed"))
        merges = [p.merged_at for p in pulls.get(anchor, []) if p.state == "merged"]
        for n in sorted(tp.members_of(doc, anchor)):
            issue = meta.get(n)
            done = passed or issue.closed
            finished = None
            if done:
                finished = issue.closed_at or max(merges, default=None)
            added, when = _added(doc, issue, log, seen)
            found.append(Item(issue, done, finished, added, when))
    return found


def _added(
    doc: dict, issue: tm.Issue, log: Log, seen: set[int]
) -> tuple[bool, Time | None]:
    n = issue.number
    if n in log.placed:
        return True, log.placed[n]
    if log.started is not None:
        # .followup-seen outlives a run, so it cannot say what THIS run added.
        late = issue.created is not None and issue.created > log.started
    else:
        late = n in seen or str(n) in doc.get("lineage", {})
    return late, issue.created if late else None


# --- trend -------------------------------------------------------------------


def flow(finished: int, added: int, hours: float) -> dict:
    """Net change with a verdict. Within 10% of the traffic is flat."""
    net = finished - added
    if abs(net) * 10 <= finished + added:
        verdict = "flat"
    else:
        verdict = "converging" if net > 0 else "growing"
    return {
        "finished": finished,
        "added": added,
        "net": net,
        "per_hour": round(net / hours, 2),
        "verdict": verdict,
    }


def estimate(left: int, trend: dict, merges: int, hours: float, now: Time) -> dict:
    """A rough finish time, or the reason there is none."""
    reason = None
    if not left:
        reason = "nothing left"
    elif trend["verdict"] != "converging":
        reason = trend["verdict"]
    elif merges < MIN_MERGES:
        reason = f"too few merges ({merges} of {MIN_MERGES})"
    if reason:
        return {"hours": None, "at": None, "reason": reason}
    need = left * hours / trend["net"]
    try:
        at = stamp(now + datetime.timedelta(hours=need))
    except OverflowError:
        at = None
    return {"hours": round(need, 1), "at": at, "reason": None}


def lineages(doc: dict, meta: tm.Meta, items: list[Item]) -> list[dict]:
    """Every root issue with its descendants grouped by generation."""
    known = {i.number: i for i in items}
    families: dict[int, dict[int, list[Item]]] = {}
    for item in items:
        chain = [item.number]
        while chain[-1] in known and known[chain[-1]].added:
            source = tp.source_of(doc, meta, chain[-1])
            if source is None or source in chain:
                break
            chain.append(source)
        family = families.setdefault(chain[-1], {})
        family.setdefault(len(chain) - 1, []).append(item)
    found = []
    for root, family in sorted(families.items()):
        generations = []
        for depth, members in sorted(family.items()):
            left = [m for m in members if not m.done]
            severities = {m.issue.severity or "none" for m in left}
            generations.append(
                {
                    "generation": depth,
                    "count": len(members),
                    "weight": weigh(members),
                    "open": sorted(m.number for m in left),
                    "open_weight": weigh(left),
                    "open_severities": [
                        s for s in (*tm.SEVERITIES, "none") if s in severities
                    ],
                }
            )
        found.append(
            {
                "root": root,
                "in_plan": root in known,
                "verdict": lineage_verdict(generations),
                "open_weight": sum(g["open_weight"] for g in generations),
                "generations": generations,
            }
        )
    return found


def lineage_verdict(generations: list[dict]) -> str:
    """Compares the last two generations by everything ever filed in them.

    Counting only what is open would call a lineage growing just because its
    older generation got finished.
    """
    if not any(g["open"] for g in generations):
        return "done"
    if len(generations) < 2:
        return "converging"
    before, last = generations[-2:]
    if last["weight"] < before["weight"] and last["count"] <= before["count"]:
        return "converging"
    if last["weight"] > before["weight"] or (
        last["weight"] == before["weight"] and last["count"] > before["count"]
    ):
        return "growing"
    return "flat"


def headline(families: list[dict]) -> dict:
    """The verdict that holds over half of all open effort; flat without one."""
    total = sum(f["open_weight"] for f in families)
    share = {
        verdict: sum(f["open_weight"] for f in families if f["verdict"] == verdict)
        for verdict in ("converging", "flat", "growing")
    }
    if not total:
        verdict = "done"
    else:
        verdict = next((v for v, held in share.items() if held * 2 > total), "flat")
    return {"verdict": verdict, "open_weight": total, "by_verdict": share}


# --- the report --------------------------------------------------------------


@dataclass
class Setup:
    """What `build` needs besides the plan and the forge's answers."""

    now: Time
    window: int
    min_items: int
    tolerance: int
    seen: set[int] = field(default_factory=set)

    def since(self, log: Log) -> Time:
        """The window's start, never before the run's own start."""
        start = self.now - datetime.timedelta(hours=self.window)
        # A run a few seconds old must not divide by zero.
        latest = self.now - datetime.timedelta(minutes=1)
        return min(max(start, log.started or start), latest)


def build(doc: dict, meta: tm.Meta, pulls: tl.Pulls, setup: Setup) -> dict:
    log = read_log(doc)
    since = setup.since(log)
    hours = (setup.now - since).total_seconds() / 3600
    lanes, items, notes = [], [], []
    for track in doc["tracks"]:
        stage, pull = head_stage(track, meta, doc, pulls, log)
        mine = read_items(doc, meta, track, stage, pulls, log, setup.seen)
        items += mine
        lanes.append(_lane(doc, meta, track, stage, pull, mine))
        stuck = [i.number for i in mine if i.done and i.finished is None]
        if stuck:
            notes.append(
                f"lane {track['lane']}: {refs(stuck)} counted as done, being behind"
                " the head, but still open with no merged PR"
            )
    if log.started is None:
        notes.append(
            "the plan has no `tracks.sh init` line, so follow-ups are dated by when"
            " they were filed"
        )
    finished = [i for i in items if i.finished and i.finished >= since]
    added = [i for i in items if i.added_at and i.added_at >= since]
    merges = {
        p.number
        for found in pulls.values()
        for p in found
        if p.merged_at is not None and p.merged_at >= since
    }
    trend = {
        "count": flow(len(finished), len(added), hours),
        "weight": flow(weigh(finished), weigh(added), hours),
    }
    families = lineages(doc, meta, items)
    left = sum(row["open_weight"] for row in lanes)
    last = max(lanes, key=lambda r: (r["open_weight"], -r["lane"]))
    least = min(lanes, key=lambda r: (r["open_weight"], r["lane"]))
    return {
        "version": JSON_VERSION,
        "generated_at": stamp(setup.now),
        "run_started_at": stamp(log.started),
        "window_hours": round(hours, 1),
        "headline": headline(families),
        "lanes": lanes,
        "throughput": {
            "merged": sorted(merges),
            "per_hour": round(len(merges) / hours, 2),
        },
        "inflow": {
            "issues": sorted(i.number for i in added),
            "weight": weigh(added),
            "total": sum(i.added for i in items),
        },
        "flow": trend,
        "lineages": families,
        "eta": estimate(left, trend["weight"], len(merges), hours, setup.now),
        "imbalance": {
            "last_lane": last["lane"] if left else None,
            "last_weight": last["open_weight"],
            "lightest_lane": least["lane"],
            "lightest_weight": least["open_weight"],
            "spread": last["open_weight"] - least["open_weight"],
        },
        "rebalance": _rebalance(doc, meta, setup),
        "notes": notes,
    }


def _lane(
    doc: dict,
    meta: tm.Meta,
    track: dict,
    stage: str,
    pull: tl.Pull | None,
    items: list[Item],
) -> dict:
    row = lane_report(doc, meta, track)
    del row["head_state"]  # it reads only issue state, which `stage` corrects
    left = [i for i in items if not i.done]
    is_open = stage == "open"
    return row | {
        "stage": stage,
        "pr": pull.number if pull else None,
        "draft": pull.draft if is_open else None,
        "ci": pull.ci if is_open else None,
        "review_cycle": pull.cycle if is_open else None,
        "open_issues": len(left),
        "open_weight": weigh(left),
    }


def _rebalance(doc: dict, meta: tm.Meta, setup: Setup) -> dict:
    """What `tracks.sh rebalance` would propose now, on a copy of the plan."""
    plan = copy.deepcopy(doc)
    outcome = tp.rebalance(plan, meta, setup.min_items, setup.tolerance)
    return {
        "moves": [
            {"issues": m.issues, "from": m.source, "to": m.to, "reason": m.why}
            for m in outcome.moves
        ],
        "blocked_lanes": outcome.blocked,
        "notes": outcome.notes,
    }


# --- text --------------------------------------------------------------------


def _head_text(row: dict) -> str:
    head = f"#{row['head']}"
    if row["stage"] == "pending":
        return f"{head} not dispatched"
    if row["stage"] == "no-pr":
        return f"{head} no PR yet"
    if row["stage"] == "closed":
        return f"{head} closed, waiting for advance"
    if row["stage"] == "merged":
        return f"{head} PR #{row['pr']} merged, waiting for advance"
    cycle = row["review_cycle"]
    review = "no review-cycle commit" if cycle is None else f"review cycle {cycle}"
    draft = "draft " if row["draft"] else ""
    return f"{head} {draft}PR #{row['pr']}, CI {row['ci']}, {review}"


def _flow_text(name: str, trend: dict) -> str:
    return (
        f"  by {name}: {trend['verdict']}"
        f" ({trend['finished']} finished, {trend['added']} added,"
        f" net {trend['per_hour']:+g} per hour)"
    )


def _family_text(family: dict) -> str:
    parts = [
        f"gen {row['generation']}: {len(row['open'])} of {row['count']} open,"
        f" weight {row['open_weight']}, severity {'/'.join(row['open_severities'])}"
        for row in family["generations"]
        if row["open"]
    ]
    if len(family["generations"]) > 1:
        before, last = family["generations"][-2:]
        parts.append(
            f"gen {before['generation']} -> {last['generation']}:"
            f" {before['count']} -> {last['count']} filed,"
            f" weight {before['weight']} -> {last['weight']}"
        )
    outside = "" if family["in_plan"] else " (not in the plan)"
    return f"  #{family['root']}{outside} {family['verdict']}: {'; '.join(parts)}"


def render(report: dict) -> str:
    top, eta, uneven = report["headline"], report["eta"], report["imbalance"]
    window = f"{report['window_hours']:g} h"
    lines = [f"queue report {report['generated_at']}, window {window}"]
    share = ", ".join(f"{k} {v}" for k, v in top["by_verdict"].items())
    lines.append(
        f"headline: {top['verdict']} (open weight {top['open_weight']}: {share})"
    )
    for row in report["lanes"]:
        lines.append(
            f"lane {row['lane']}: {_head_text(row)}; {row['remaining_count']} queued,"
            f" {row['open_issues']} issue(s) open, weight {row['open_weight']}"
        )
        if row["unlabelled"]:
            lines.append(
                f"  no effort label, counted as medium: {refs(row['unlabelled'])}"
            )
    done, new = report["throughput"], report["inflow"]
    lines.append(f"merged: {len(done['merged'])} PR(s), {done['per_hour']:g} per hour")
    lines.append(
        f"added: {len(new['issues'])} issue(s), weight {new['weight']};"
        f" {new['total']} since the run began"
    )
    lines.append("net flow:")
    lines += [_flow_text(k, report["flow"][k]) for k in ("count", "weight")]
    if eta["reason"]:
        lines.append(f"ETA: none ({eta['reason']})")
    else:
        lines.append(f"ETA: about {eta['hours']:g} h, {eta['at']} (rough)")
    if uneven["last_lane"] is not None:
        lines.append(
            f"finishes last: lane {uneven['last_lane']} (weight"
            f" {uneven['last_weight']}); lightest: lane {uneven['lightest_lane']}"
            f" ({uneven['lightest_weight']}); spread {uneven['spread']}"
        )
    moves = report["rebalance"]
    for move in moves["moves"]:
        lines.append(
            f"rebalance would move {refs(move['issues'])} from lane {move['from']}"
            f" to lane {move['to']}: {move['reason']}"
        )
    lines += [f"rebalance: {note}" for note in moves["notes"]]
    if moves["blocked_lanes"]:
        lanes = ", ".join(str(n) for n in moves["blocked_lanes"])
        lines.append(f"rebalance: a stored policy is blocked for lane {lanes}")
    lines += _lineage_lines(report["lineages"])
    return "\n".join(lines + [f"note: {note}" for note in report["notes"]])


def _lineage_lines(families: list[dict]) -> list[str]:
    live = [f for f in families if f["verdict"] != "done"]
    plain = [f for f in live if [g["generation"] for g in f["generations"]] == [0]]
    lines = [f"lineages: {len(live)} open, {len(families) - len(live)} done"]
    lines += [_family_text(f) for f in live if f not in plain]
    if plain:
        lines.append(f"  no follow-ups: {refs(f['root'] for f in plain)}")
    return lines


def cmd_report(tool: Tool) -> int:
    args = tool.args
    doc = tool.load()
    setup = Setup(
        clock(), args.window, args.min_items, args.tolerance, ts.read_seen(tool.dir)
    )
    meta = tool.meta(doc)
    if args.meta:
        pulls = tl.from_file(Path(args.meta))
    else:
        heads, others = asked_pulls(doc, meta, setup.since(read_log(doc)))
        gate = os.environ.get("TRACKS_MERGE_GATE", "")
        pulls = tl.fetch(tool.forge, heads, others, gate)
    report = build(doc, meta, pulls, setup)
    print(json.dumps(report, indent=2) if args.json else render(report))
    return 0
