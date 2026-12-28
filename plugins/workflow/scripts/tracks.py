#!/usr/bin/env python3
"""tracks — the only writer of `.worktrees/.status/tracks.json` (#1647).

Run it through tracks.sh, which finds the main checkout's status dir and the
forge. Reference, with examples: skills/orchestrate/tracks-cli.md.

Every write validates the plan before and after the edit, replaces the file in
one rename, sets `updated`, and appends one dated `rationale` line. A refused or
failed command leaves the file as it was.

Exit codes: 0 done, or nothing to do; 1 refused, the plan is unchanged, or
`check-closed` found an open issue; 2 usage; 3 tracks.json missing, malformed or
unwritable; 4 issue metadata unavailable, or a scope comment that did not post.
"""

from __future__ import annotations

import argparse
import copy
import json
import os
import sys
from collections.abc import Callable, Iterable
from pathlib import Path

# The shim runs this file with `python3 -I`, which leaves its directory off sys.path.
_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

import tracks_batch as tb  # noqa: E402
import tracks_meta as tm  # noqa: E402
import tracks_moves as mv  # noqa: E402
import tracks_plan as tp  # noqa: E402
import tracks_rebalance as rb  # noqa: E402
import tracks_report as tr  # noqa: E402
import tracks_store as ts  # noqa: E402
from tracks_render import refs  # noqa: E402

# Lane trigger: another lane must have MORE than this many items queued.
MIN_ITEMS = 3
# One medium issue: closer than this, moving work gains nothing.
TOLERANCE = tm.EFFORT_WEIGHT["medium"]
SPLIT_ITEMS = 5
SPLIT_WEIGHT = 12
# The trailing window that `report` measures rates over.
WINDOW_HOURS = 6


def now() -> str:
    return tr.clock().strftime("%Y-%m-%dT%H:%M:%SZ")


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

    def distrust(self, meta: tm.Meta, issue: int) -> str | None:
        """Why the issue's author may not pick its lane, or None when they may."""
        if self.args.meta:
            if meta.get(issue).author_can_push:
                return None
            return f"--meta does not say that #{issue}'s author can push here"
        try:
            who, can_push = tm.issue_author(self.forge, issue)
        except tm.MetaError as exc:
            # Not knowing the author is not trusting them. One line, for `note=`.
            why = " ".join(str(exc).split())
            return f"#{issue}'s author could not be checked ({why})"
        return None if can_push else f"#{issue}'s author, {who}, cannot push here"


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
    left = tb.leave(doc, issue)
    moved = left is not None or mv.unqueue(doc, issue)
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
    joined, why, vetting = 0, "", []
    if not explicit:
        loose = tp.unvetted_level(doc, spot.lane)
        vetting = mv.check_author(tool.distrust(meta, issue), loose, args.force)
        doc, joined, why = tb.offer(tool, doc, meta, issue)
    # --after-source has no operator to ask about the order, so it reports and goes on.
    notes = mv.check_order(doc, meta, joined or issue, args.force or not explicit)
    notes += [why] if why and not joined else []
    notes += vetting
    if moved:
        tp.prune_edges(track)
        loose = tp.loosens(track, tp.find_lane(doc, spot.lane))
        notes += [loose] if loose else []
    if left is not None and left not in tp.remaining(track):
        notes.append(f"batch #{left} was dispatched; check that its golem dropped it")
    changed = joined or left
    again = f"`tracks.sh batch {changed} --comment`"
    if changed and not args.comment:
        notes.append(f"a scope comment on #{changed} is out of date; run {again}")
    source = args.source or meta.get(issue).source
    if source is not None and source != issue:
        doc.setdefault("lineage", {}).setdefault(str(issue), source)
    verb = "moved" if moved else "placed"
    line = f"place: #{issue} {verb} on lane {spot.lane} ({spot.why})"
    if joined:
        line += f"; joined batch #{joined} ({why})"
    if left is not None:
        line += f"; left batch #{left}"
    # In the plan too: a later session dispatches the issue without this output.
    line += "".join(f"; {why}" for why in vetting)
    tool.commit(doc, line)
    print(f"result={verb}\nissue={issue}\nlane={spot.lane}")
    if joined:
        print(f"batch={refs(tb.scope_of(doc, joined))}\nreason={why}")
    else:
        print(f"position={spot.index}\nreason={spot.why}")
    for note in notes:
        print(f"note={note}")
    try:
        ts.append_seen(tool.dir, issue)
    except ts.StoreError as exc:
        text = f"#{issue} is placed, but .followup-seen was not updated: {exc}"
        if changed and args.comment:
            text += f". The scope comment was not posted either; run {again}"
        raise ts.StoreError(text) from exc
    if changed and args.comment:
        tb.post_scope(tool, doc, changed)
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
    left = None if tp.pending(track) else tp.head(track)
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
    note = tb.left_open(tool, doc, left)
    if note:
        print(f"note={note}")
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


# --- proposals ---------------------------------------------------------------


def cmd_rebalance(tool: Tool) -> int:
    doc = tool.load()
    meta = tool.meta(doc)
    plan = copy.deepcopy(doc)
    outcome = rb.rebalance(plan, meta, tool.args.min_items, tool.args.tolerance)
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
        print(f"proposal={mv.proposal_id(steps)}")
    if tool.args.apply:
        mv.check_expected(tool.args.expect, steps)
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
    found = rb.suggest_split(doc, meta, args.min_items, args.min_weight)
    for split in found:
        if split.rejected:
            why = "; ".join(split.rejected)
            print(f"note={refs(split.issues)} cannot split: {why}")
    good = [s for s in found if not s.rejected]
    steps = [(s.issues, "split") for s in good[:1]]
    if args.apply:
        mv.check_expected(args.expect, steps)
    if not good:
        print("result=none")
        return 0
    best = good[0]
    print(f"split={refs(best.issues)}")
    print(f"weight={best.weight}\ncomponents={','.join(best.components) or '-'}")
    print(f"proposal={mv.proposal_id(steps)}")
    if not args.apply:
        print("result=proposed")
        return 0
    lane = rb.open_lane(doc, best)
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


def hours(text: str) -> int:
    # At most a year: a longer window says nothing, and a huge one overflows.
    value = count(text)
    if not 1 <= value <= 8760:
        raise argparse.ArgumentTypeError(f"not between 1 and 8760 hours: {text!r}")
    return value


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
    sub.add_argument("--comment", action="store_true", help="when it changes a batch")

    sub = add("advance", cmd_advance, "set a lane's head as dispatched")
    sub.add_argument("lane", type=count)
    sub.add_argument("issue", type=number)
    sub.add_argument("--force", action="store_true")

    tb.add_parsers(add, number, count)

    sub = add("note", cmd_note, "append a rationale line")
    sub.add_argument("text")

    sub = add("status", tr.cmd_status, "remaining work per lane", writes=False)
    sub.add_argument("--json", action="store_true")

    sub = add("report", tr.cmd_report, "queue status and trend", writes=False)
    sub.add_argument("--json", action="store_true")
    sub.add_argument("--window", type=hours, default=WINDOW_HOURS, metavar="HOURS")
    sub.set_defaults(min_items=MIN_ITEMS, tolerance=TOLERANCE)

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
        tb.check_args(parser, args)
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
