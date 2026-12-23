#!/usr/bin/env python3
"""tracks — the only writer of `.worktrees/.status/tracks.json` (#1647).

Run it through tracks.sh, which finds the main checkout's status dir and the
forge. Reference, with examples: skills/orchestrate/tracks-cli.md.

Every write validates the plan before and after the edit, replaces the file in
one rename, sets `updated`, and appends one dated `rationale` line. A refused or
failed command leaves the file as it was.

Exit codes: 0 done, or nothing to do; 1 refused, the plan is unchanged;
2 usage; 3 tracks.json missing, malformed or unwritable; 4 issue metadata
unavailable, or a scope comment that did not post.
"""

from __future__ import annotations

import argparse
import copy
import datetime
import hashlib
import json
import os
import sys
from collections.abc import Callable, Iterable
from pathlib import Path

import tracks_meta as tm
import tracks_plan as tp
import tracks_store as ts

# Lane trigger: another lane must have MORE than this many items queued.
MIN_ITEMS = 3
# One medium issue: closer than this, moving work gains nothing.
TOLERANCE = tm.EFFORT_WEIGHT["medium"]
SPLIT_ITEMS = 5
SPLIT_WEIGHT = 12


def now() -> str:
    return datetime.datetime.now(datetime.UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def refs(issues: list[int]) -> str:
    return ", ".join(f"#{i}" for i in issues) or "none"


def proposal_id(steps: list[tuple]) -> str:
    """Names one exact set of moves, so --apply can tell it is still that one."""
    return hashlib.sha256(json.dumps(steps).encode()).hexdigest()[:12]


def check_expected(expected: str, steps: list[tuple]) -> None:
    if expected != proposal_id(steps):
        raise tp.PlanError(
            "the proposal changed since it was shown; run without --apply and get"
            " what it prints approved"
        )


def write_backup(path: Path, stamp: str) -> Path:
    """Copy ``path`` beside itself, never over an earlier backup."""
    tries = 0
    while True:
        extra = f"-{tries}" if tries else ""
        backup = path.with_name(f"{path.name}.bak-{stamp}{extra}")
        try:
            with open(backup, "xb") as out:
                out.write(path.read_bytes())
            return backup
        except FileExistsError:
            tries += 1
        except OSError as exc:
            raise ts.StoreError(f"cannot back up to {backup}: {exc}") from exc


class Tool:
    """One invocation: the plan it reads, and how it gets issue metadata."""

    def __init__(self, args: argparse.Namespace) -> None:
        self.args = args
        self.dir = Path(args.status_dir)
        self.path = self.dir / "tracks.json"
        prefix = os.environ.get("GOLEM_BRANCH_PREFIX", "feature/issue-")
        self.forge = tm.GitLab(prefix) if args.forge == "glab" else tm.GitHub(prefix)

    def load(self) -> dict:
        return ts.load(self.path)

    def commit(self, doc: dict, line: str) -> None:
        doc["updated"] = now()
        doc.setdefault("rationale", []).append(f"{doc['updated']} tracks.sh {line}")
        ts.save(self.path, doc)

    def facts(self, numbers: set[int], heads: set[int]) -> tm.Meta:
        if self.args.meta:
            return tm.from_file(Path(self.args.meta))
        return tm.fetch(self.forge, numbers, heads)

    def meta(self, doc: dict, extra: Iterable[int] = (), prs: bool = True) -> tm.Meta:
        """Metadata for every lane item, batch member and ``extra`` issue.

        ``prs`` also reads the files of each in-flight PR.
        """
        wanted = set(extra)
        for track in doc["tracks"]:
            for issue in track["issues"]:
                wanted |= tp.members_of(doc, issue)
        heads = {tp.head(t) for t in doc["tracks"] if t["issues"] and not tp.pending(t)}
        return self.facts(wanted, heads if prs else set())

    def trace(self, doc: dict, meta: tm.Meta, source: int | None) -> None:
        """Add to ``meta`` each ancestor from ``source`` up to one in a lane.

        A source that merged under an earlier plan is in no lane, so nothing
        else has read which issue it came from.
        """
        seen: set[int] = set()
        while source is not None and source not in seen:
            if tp.track_of(doc, source) is not None:
                return
            seen.add(source)
            recorded = str(source) in doc.get("lineage", {})
            if source not in meta.issues and not recorded and not self.args.meta:
                found = tm.fetch_source(self.forge, source)
                if found is not None:
                    meta.issues[source] = found
            source = tp.source_of(doc, meta, source)


# --- edits -------------------------------------------------------------------


def cmd_init(tool: Tool) -> int:
    source = tool.args.source
    try:
        text = sys.stdin.read() if source == "-" else Path(source).read_text("utf-8")
    except (OSError, ValueError) as exc:
        raise ts.StoreError(f"cannot read {source}: {exc}") from exc
    doc = ts.parse(text, "the composition")
    if tool.path.exists():
        if not tool.args.replace:
            raise tp.PlanError(f"{tool.path} exists; pass --replace to back it up")
        stamp = now().replace("-", "").replace(":", "")
        # Copied, not renamed: a failed write must leave the old plan live.
        print(f"backup={write_backup(tool.path, stamp)}")
    tool.commit(doc, f"init: {len(doc['tracks'])} lane(s)")
    print(f"result=written\nlanes={len(doc['tracks'])}")
    return 0


def _unqueue(doc: dict, issue: int) -> bool:
    """Take a queued issue out of its lane so it can be placed again."""
    track = tp.track_of(doc, issue)
    if track is None:
        return False
    if issue not in track["issues"]:
        anchor = tp.anchor_of(doc, issue)
        raise tp.PlanError(f"#{issue} is batched under #{anchor}; move the anchor")
    if issue not in tp.remaining(track):
        raise tp.PlanError(f"#{issue} was already dispatched in lane {track['lane']}")
    if track["issues"] == [issue]:
        raise tp.PlanError(f"#{issue} is lane {track['lane']}'s only issue")
    track["issues"].remove(issue)
    if track.get("head") == issue:
        # Only a pending lane's head is movable; the next issue takes its place.
        track["head"] = track["issues"][0]
    return True


def _check_order(doc: dict, meta: tm.Meta, issue: int, force: bool) -> list[str]:
    """Refuse a place that breaks the build order; forced, return the breaks."""
    broken = tp.broken_order(doc, meta, issue)
    if broken and not force:
        raise tp.PlanError("; ".join(broken) + " (--force to do it anyway)")
    return broken


def cmd_place(tool: Tool) -> int:
    args = tool.args
    issue = args.issue
    doc = tool.load()
    track = tp.track_of(doc, issue)
    explicit = args.after is not None or args.lane is not None
    if track is not None and not explicit:
        # Also repairs a run that wrote the plan but not .followup-seen.
        ts.append_seen(tool.dir, issue)
        print(f"result=unchanged\nissue={issue}\nlane={track['lane']}")
        return 0
    meta = tool.meta(doc, tp.members_of(doc, issue), prs=not explicit)
    if meta.get(issue).closed:
        raise tp.PlanError(f"#{issue} is closed")
    moved = _unqueue(doc, issue)
    if args.after is not None:
        if args.after == issue:
            raise tp.PlanError(f"#{issue} cannot be placed after itself")
        spot = tp.place_after(doc, meta, issue, args.after)
    elif args.lane is not None:
        spot = tp.place_in_lane(doc, issue, args.lane)
    else:
        tool.trace(doc, meta, args.source or tp.source_of(doc, meta, issue))
        spot = tp.place_after_source(doc, meta, issue, args.source)
    tp.insert(doc, issue, spot)
    # --after-source has no operator to refuse to, so it reports and goes on.
    notes = _check_order(doc, meta, issue, args.force or not explicit)
    loose = None
    if moved:
        tp.prune_edges(track)
        loose = tp.loosens(track, tp.find_lane(doc, spot.lane))
    elif not explicit:
        loose = tp.unvetted_level(doc, spot.lane)
    notes += [loose] if loose else []
    source = args.source or meta.get(issue).source
    if source is not None and source != issue:
        doc.setdefault("lineage", {}).setdefault(str(issue), source)
    verb = "moved" if moved else "placed"
    tool.commit(doc, f"place: #{issue} {verb} on lane {spot.lane} ({spot.why})")
    print(f"result={verb}\nissue={issue}\nlane={spot.lane}")
    print(f"position={spot.index}\nreason={spot.why}")
    for note in notes:
        print(f"note={note}")
    try:
        ts.append_seen(tool.dir, issue)
    except ts.StoreError as exc:
        raise ts.StoreError(
            f"#{issue} is placed, but .followup-seen was not updated: {exc}"
        ) from exc
    return 0


def cmd_advance(tool: Tool) -> int:
    lane, issue, force = tool.args.lane, tool.args.issue, tool.args.force
    doc = tool.load()
    track = tp.find_lane(doc, lane)
    if issue not in track["issues"]:
        anchor = tp.anchor_of(doc, issue)
        hint = f"; it is batched under #{anchor}" if anchor != issue else ""
        raise tp.PlanError(f"#{issue} is not in lane {lane}{hint}")
    at = track["issues"].index(issue)
    if track.get("head") == issue and track.get("dispatched") is not False:
        print(f"result=unchanged\nlane={lane}\nhead={issue}")
        return 0
    old = tp.head_index(track)
    skipped = track["issues"][old + (0 if tp.pending(track) else 1) : at]
    if skipped:
        # An issue closed elsewhere is done, so passing it skips nothing.
        between = {n for i in skipped for n in tp.members_of(doc, i)}
        skipped = tp.open_items(doc, tool.facts(between, set()), skipped)
    if at < old and not force:
        raise tp.PlanError(
            f"#{issue} is behind lane {lane}'s head #{tp.head(track)}; going back"
            " would dispatch finished work again (--force to do it)"
        )
    if skipped and not force:
        raise tp.PlanError(
            f"advancing to #{issue} would skip {refs(skipped)} in lane {lane}"
            " (--force to do it, or `place --after` to reorder)"
        )
    track["head"] = issue
    track["dispatched"] = True
    note = f" (forced, skipping {refs(skipped)})" if skipped else ""
    tool.commit(doc, f"advance: lane {lane} head -> #{issue}{note}")
    print(f"result=advanced\nlane={lane}\nhead={issue}\nskipped={refs(skipped)}")
    return 0


def cmd_batch(tool: Tool) -> int:
    anchor, args = tool.args.anchor, tool.args
    members = [m for m in dict.fromkeys(args.members) if m != anchor]
    if not members:
        raise tp.PlanError("a batch needs a member besides its anchor")
    doc = tool.load()
    home = next((t for t in doc["tracks"] if anchor in t["issues"]), None)
    if home is None:
        raise tp.PlanError(f"anchor #{anchor} is in no lane; place it first")
    batches = doc.setdefault("batches", {})
    known = batches.get(str(anchor), [anchor])
    fresh = [m for m in members if m not in known]
    notes: list[str] = []
    if fresh and anchor not in tp.remaining(home):
        raise tp.PlanError(f"anchor #{anchor} was already dispatched")
    for member in fresh:
        if str(member) in batches or tp.anchor_of(doc, member) != member:
            raise tp.PlanError(f"#{member} is already in another batch")
        left = tp.track_of(doc, member)
        if _unqueue(doc, member):
            tp.prune_edges(left)
            loose = tp.loosens(left, home)
            notes += [f"#{member}: {loose}"] if loose else []
    if fresh:
        batches[str(anchor)] = known + fresh
        meta = tool.meta(doc, prs=False)
        done = [i for i in (anchor, *fresh) if meta.get(i).closed]
        if done:
            raise tp.PlanError(f"{refs(done)} closed already; batch only open issues")
        notes += _check_order(doc, meta, anchor, args.force)
        tool.commit(doc, f"batch: #{anchor} also resolves {refs(fresh)}")
    print(f"result={'batched' if fresh else 'unchanged'}\nanchor={anchor}")
    print(f"members={refs(batches[str(anchor)])}")
    for note in notes:
        print(f"note={note}")
    if args.comment:
        scope = [m for m in batches[str(anchor)] if m != anchor]
        body = (
            f"**Batch scope:** the golem for #{anchor} also resolves {refs(scope)}"
            " in the same PR. Cover each issue's acceptance criteria, and give"
            " each its own closing line in the PR body."
        )
        try:
            tool.forge.comment(anchor, body)
        except tm.MetaError as exc:
            raise tm.MetaError(
                f"the batch is recorded, but the comment did not post ({exc});"
                " run the same command again to retry"
            ) from exc
        print("comment=posted")
    return 0


def cmd_note(tool: Tool) -> int:
    text = " ".join(tool.args.text.split())
    if not text:
        raise tp.PlanError("the note is empty")
    tool.commit(tool.load(), f"note: {text}")
    print("result=written")
    return 0


def cmd_policy(tool: Tool) -> int:
    args = tool.args
    doc = tool.load()
    policies = doc.setdefault("policies", [])
    if args.action == "list":
        if args.json:
            print(json.dumps(policies, indent=2))
        for policy in [] if args.json else policies:
            lanes = ",".join(str(n) for n in policy["on_drain"])
            state = f"applied {policy['applied']}" if "applied" in policy else "waiting"
            note = f" - {policy['note']}" if "note" in policy else ""
            print(
                f"policy {policy['id']}: when lane {lanes} drains, move"
                f" {refs(policy['issues'])} from lane {policy['from']} [{state}]{note}"
            )
        return 0
    if args.action == "rm":
        kept = [p for p in policies if p["id"] != args.id]
        if len(kept) == len(policies):
            raise tp.PlanError(f"no policy {args.id}")
        doc["policies"] = kept
        tool.commit(doc, f"policy rm: {args.id}")
        print(f"result=removed\npolicy={args.id}")
        return 0
    donor = tp.find_lane(doc, args.source_lane)
    for lane in args.on_drain:
        if tp.find_lane(doc, lane) is donor:
            raise tp.PlanError(f"lane {lane} cannot be refilled from itself")
    for issue in args.issues:
        if tp.anchor_of(doc, issue) not in tp.queue(donor):
            raise tp.PlanError(f"#{issue} is not queued in lane {args.source_lane}")
    pid = max([p["id"] for p in policies], default=0) + 1
    policy = {
        "id": pid,
        "on_drain": args.on_drain,
        "from": args.source_lane,
        "issues": args.issues,
    }
    if args.note:
        policy["note"] = args.note
    policies.append(policy)
    lanes = ",".join(str(n) for n in args.on_drain)
    tool.commit(
        doc,
        f"policy add: {pid}, when lane {lanes} drains move {refs(args.issues)}"
        f" from lane {args.source_lane}",
    )
    print(f"result=added\npolicy={pid}")
    return 0


# --- reports and proposals ---------------------------------------------------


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


def cmd_rebalance(tool: Tool) -> int:
    doc = tool.load()
    meta = tool.meta(doc)
    plan = copy.deepcopy(doc)
    outcome = tp.rebalance(plan, meta, tool.args.min_items, tool.args.tolerance)
    steps = [(s.issues, s.source, s.to) for s in outcome.moves]
    for note in outcome.notes:
        print(f"note={note}")
    for step in outcome.moves:
        print(f"move={refs(step.issues)} lane {step.source} -> lane {step.to}")
        print(f"reason={step.why}")
        if step.policy is not None:
            for policy in plan["policies"]:
                if policy["id"] == step.policy:
                    policy["applied"] = now()
    if outcome.blocked:
        print(f"blocked_lanes={','.join(str(n) for n in outcome.blocked)}")
    if steps:
        print(f"proposal={proposal_id(steps)}")
    if tool.args.apply:
        check_expected(tool.args.expect, steps)
        moves = "; ".join(
            f"{refs(s.issues)} lane {s.source} -> {s.to} ({s.why})"
            for s in outcome.moves
        )
        tool.commit(plan, f"rebalance: {moves}")
        print("result=applied")
    elif outcome.moves:
        print("result=proposed")
    else:
        print(f"result={'blocked' if outcome.blocked else 'none'}")
    return 0


def cmd_suggest_split(tool: Tool) -> int:
    doc = tool.load()
    meta = tool.meta(doc)
    args = tool.args
    found = tp.suggest_split(doc, meta, args.min_items, args.min_weight)
    for split in found:
        if split.rejected:
            why = "; ".join(split.rejected)
            print(f"note={refs(split.issues)} cannot split: {why}")
    good = [s for s in found if not s.rejected]
    steps = [(s.issues, "split") for s in good[:1]]
    if args.apply:
        check_expected(args.expect, steps)
    if not good:
        print("result=none")
        return 0
    best = good[0]
    print(f"split={refs(best.issues)}")
    print(f"weight={best.weight}\ncomponents={','.join(best.components) or '-'}")
    print(f"proposal={proposal_id(steps)}")
    if not args.apply:
        print("result=proposed")
        return 0
    lane = tp.open_lane(doc, best)
    tool.commit(doc, f"suggest-split: {refs(best.issues)} -> new lane {lane}")
    print(f"lane={lane}\nresult=applied")
    return 0


# --- command line ------------------------------------------------------------


def number(text: str) -> int:
    value = text.removeprefix("#")
    if not (value.isascii() and value.isdigit() and int(value) > 0):
        raise argparse.ArgumentTypeError(f"not an issue number: {text!r}")
    return int(value)


def count(text: str) -> int:
    if not (text.isascii() and text.isdigit()):
        raise argparse.ArgumentTypeError(f"not a whole number: {text!r}")
    return int(text)


def listed(kind: Callable[[str], int]) -> Callable[[str], list[int]]:
    def parse(text: str) -> list[int]:
        return list(dict.fromkeys(kind(part.strip()) for part in text.split(",")))

    return parse


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="tracks.sh", allow_abbrev=False)
    parser.add_argument("--status-dir", required=True)
    parser.add_argument("--forge", choices=("gh", "glab"), default="gh")
    parser.add_argument("--meta", help="read issue metadata from FILE, not the forge")
    subs = parser.add_subparsers(dest="command", required=True)

    def add(name: str, run: Callable[[Tool], int], text: str, writes: bool = True):
        sub = subs.add_parser(name, help=text, allow_abbrev=False)
        sub.set_defaults(run=run, writes=writes)
        return sub

    sub = add("init", cmd_init, "write an approved composition")
    sub.add_argument("--from", dest="source", required=True, metavar="FILE")
    sub.add_argument("--replace", action="store_true")

    sub = add("place", cmd_place, "queue an issue, or move a queued one")
    sub.add_argument("issue", type=number)
    where = sub.add_mutually_exclusive_group(required=True)
    where.add_argument("--after-source", action="store_true")
    where.add_argument("--after", type=number)
    where.add_argument("--lane", type=count)
    sub.add_argument("--source", type=number)
    sub.add_argument("--force", action="store_true")

    sub = add("advance", cmd_advance, "set a lane's head as dispatched")
    sub.add_argument("lane", type=count)
    sub.add_argument("issue", type=number)
    sub.add_argument("--force", action="store_true")

    sub = add("batch", cmd_batch, "let one golem resolve several issues")
    sub.add_argument("anchor", type=number)
    sub.add_argument("members", type=number, nargs="+")
    sub.add_argument("--comment", action="store_true")
    sub.add_argument("--force", action="store_true")

    sub = add("note", cmd_note, "append a rationale line")
    sub.add_argument("text")

    sub = add("status", cmd_status, "remaining work per lane", writes=False)
    sub.add_argument("--json", action="store_true")

    sub = add("rebalance", cmd_rebalance, "refill a drained lane", writes=False)
    sub.add_argument("--apply", action="store_true")
    sub.add_argument("--expect", metavar="ID", help="the proposal= being applied")
    sub.add_argument("--min-items", type=count, default=MIN_ITEMS)
    sub.add_argument("--tolerance", type=count, default=TOLERANCE)

    sub = add("suggest-split", cmd_suggest_split, "propose a new lane", writes=False)
    sub.add_argument("--apply", action="store_true")
    sub.add_argument("--expect", metavar="ID", help="the proposal= being applied")
    sub.add_argument("--min-items", type=count, default=SPLIT_ITEMS)
    sub.add_argument("--min-weight", type=count, default=SPLIT_WEIGHT)

    policy = subs.add_parser("policy", help="standing rules for rebalance")
    actions = policy.add_subparsers(dest="action", required=True)
    sub = actions.add_parser("add", allow_abbrev=False)
    sub.add_argument("--on-drain", type=listed(count), required=True)
    sub.add_argument("--from", dest="source_lane", type=count, required=True)
    sub.add_argument("--issues", type=listed(number), required=True)
    sub.add_argument("--note")
    sub.set_defaults(run=cmd_policy, writes=True)
    sub = actions.add_parser("list", allow_abbrev=False)
    sub.add_argument("--json", action="store_true")
    sub.set_defaults(run=cmd_policy, writes=False)
    sub = actions.add_parser("rm", allow_abbrev=False)
    sub.add_argument("id", type=count)
    sub.set_defaults(run=cmd_policy, writes=True)
    return parser


def main(argv: list[str]) -> int:
    parser = build_parser()
    try:
        args = parser.parse_args(argv)
        if getattr(args, "source", None) and getattr(args, "after_source", 1) is False:
            parser.error("--source goes with --after-source")
        if hasattr(args, "apply") and args.apply != (args.expect is not None):
            parser.error("--apply and --expect ID (the proposal= line) go together")
    except SystemExit as exc:
        return int(exc.code or 0)
    tool = Tool(args)
    try:
        if args.writes or getattr(args, "apply", False):
            with ts.locked(tool.dir, create=args.command == "init"):
                return args.run(tool)
        return args.run(tool)
    except tp.PlanError as exc:
        print(f"tracks: refused: {exc}", file=sys.stderr)
        return 1
    except ts.StoreError as exc:
        print(f"tracks: {exc}", file=sys.stderr)
        return 3
    except tm.MetaError as exc:
        print(f"tracks: {exc}", file=sys.stderr)
        return 4


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
