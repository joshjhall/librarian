"""tracks_batch — one golem for several small, related issues (#1646).

A golem costs the same to run for a one-line fix as for a feature, so small
issues from one source or one area are worth a single branch and PR. `suggest`
decides which; the commands record a batch, read its scope back, and check that
every member closed. Reference: skills/orchestrate/tracks-cli.md.

Issues qualify for the same batch when all of these hold:
  small    Each has an effort label, and only `effort/trivial` or `effort/small`.
  minor    None is `severity/high` or `severity/critical`.
  free     None has a `status/*` label, is reserved by a waiting policy, or
           depends on open work outside the plan.
  related  Each shares the anchor's source, or a component label and a path.
  capped   Together they weigh at most the cap, by default three small issues.
  in place They are queued in one lane, and nothing that must land first is
           queued behind the anchor, the earliest of them.
Only an operator's own `batch` call can go outside these rules.
"""

from __future__ import annotations

import argparse
import copy
import re
import time
from collections.abc import Iterable
from dataclasses import dataclass
from typing import TYPE_CHECKING

import tracks_meta as tm
import tracks_moves as mv
import tracks_plan as tp
import tracks_rebalance as rb
from tracks_body import overlap
from tracks_render import refs

if TYPE_CHECKING:
    from tracks import Tool

# The operator's choice (#1646): three small issues fit in one golem.
MAX_WEIGHT = 3 * tm.EFFORT_WEIGHT["small"]
SMALL = frozenset({"effort/trivial", "effort/small"})
SEVERE = frozenset({"severity/high", "severity/critical"})
# The level at which a batch needs no approval.
AUTO_LEVEL = 4
POLL_SECONDS = 5

MARKER = "<!-- tracks-batch:"
_MARKER = re.compile(rf"^{MARKER}((?: [1-9]\d{{0,8}})+) -->\s*$", re.M)


# --- the rules ---------------------------------------------------------------


def scope_of(doc: dict, anchor: int) -> list[int]:
    """Every issue the anchor's golem resolves, the anchor first."""
    members = doc.get("batches", {}).get(str(anchor), [])
    return [anchor, *(m for m in members if m != anchor)]


def join(doc: dict, anchor: int, issue: int) -> dict | None:
    """Put ``issue`` in the anchor's batch. Returns the lane it left, if any."""
    left = tp.track_of(doc, issue)
    if mv.unqueue(doc, issue):
        tp.prune_edges(left)
    doc.setdefault("batches", {}).setdefault(str(anchor), [anchor]).append(issue)
    return left


def leave(doc: dict, issue: int) -> int | None:
    """Take a member out of its batch, in no lane yet. Returns the anchor it left."""
    anchor = tp.anchor_of(doc, issue)
    if anchor == issue:
        return None
    batches = doc["batches"]
    batches[str(anchor)].remove(issue)
    if scope_of(doc, anchor) == [anchor]:
        del batches[str(anchor)]
    return anchor


def unfit(doc: dict, meta: tm.Meta, issue: int) -> str | None:
    """Why the rules may not batch ``issue``, or None when they may."""
    found = meta.get(issue)
    efforts = {n for n in found.labels if n.startswith("effort/")}
    held = sorted(n for n in found.labels if n.startswith("status/"))
    if found.closed:
        return "closed"
    if not efforts:
        return "no effort label"
    if efforts - SMALL:
        return min(efforts - SMALL)
    if found.labels & SEVERE:
        return min(found.labels & SEVERE)
    if held:
        return held[0]
    track = tp.track_of(doc, issue)
    if track and tp.anchor_of(doc, issue) in rb.reserved(doc, track["lane"]):
        return "reserved by a policy"
    for dep in sorted(found.deps):
        # An unknown one may be a PR or a private issue: not known to be done.
        known = meta.issues.get(dep)
        if tp.track_of(doc, dep) is None and not (known and known.closed):
            return f"depends on #{dep}, which is in no lane and not known to be closed"
    return None


def relation(doc: dict, meta: tm.Meta, anchor: int, issue: int) -> str | None:
    """What ties ``issue`` to the anchor, or None."""
    source = tp.source_of(doc, meta, anchor)
    if source is not None and source == tp.source_of(doc, meta, issue):
        return f"#{issue} shares source #{source}"
    a, b = meta.get(anchor), meta.get(issue)
    labels = a.components & b.components
    paths = [p for p in sorted(b.paths) if overlap(frozenset({p}), a.paths)]
    if labels and paths:
        return f"#{issue} shares {min(labels)} and {paths[0]}"
    return None


def approval_level(doc: dict) -> int:
    """The level that decides whether a batch needs approval: the strictest lane's.

    Issue text can choose a follow-up's lane, so a looser lane is not approval.
    """
    return min(tp.level(t) for t in doc["tracks"])


def can_grow(doc: dict, meta: tm.Meta, anchor: int) -> bool:
    """An operator's batch that is outside the rules is left as they made it."""
    others = [n for n in scope_of(doc, anchor)[1:] if not meta.get(n).closed]
    return all(unfit(doc, meta, n) is None for n in (anchor, *others))


def try_join(
    doc: dict, meta: tm.Meta, anchor: int, issue: int, cap: int
) -> tuple[dict | None, str]:
    """A copy of the plan with ``issue`` in the anchor's batch, and why.

    (None, "") when it does not qualify, and (None, reason) when only the build
    order keeps it out.
    """
    if len(tp.members_of(doc, issue)) > 1 or unfit(doc, meta, issue):
        return None, ""
    why = relation(doc, meta, anchor, issue)
    if why is None:
        return None, ""
    if tp.weight(doc, meta, anchor) + tp.weight(doc, meta, issue) > cap:
        return None, ""
    plan = copy.deepcopy(doc)
    join(plan, anchor, issue)
    broken = tp.broken_order(plan, meta, anchor)
    if broken:
        return None, f"#{issue} stays out of batch #{anchor}: {'; '.join(broken)}"
    return plan, why


@dataclass
class Batch:
    lane: int
    level: int
    anchor: int
    added: list[int]
    members: list[int]
    weight: int
    why: str


def suggest(
    doc: dict, meta: tm.Meta, lanes: Iterable[dict], cap: int
) -> tuple[dict, list[Batch], list[str]]:
    """The plan with every proposed batch in it, the batches, and notes."""
    found: list[Batch] = []
    level = approval_level(doc)
    notes: dict[int, str] = {}
    for lane in [t["lane"] for t in lanes]:
        items = tp.open_items(doc, meta, tp.remaining(tp.find_lane(doc, lane)))
        for at, anchor in enumerate(items):
            if tp.anchor_of(doc, anchor) != anchor or not can_grow(doc, meta, anchor):
                continue
            added, reasons = [], []
            for issue in items[at + 1 :]:
                if tp.anchor_of(doc, issue) != issue:
                    continue
                plan, why = try_join(doc, meta, anchor, issue, cap)
                if plan is not None:
                    doc = plan
                    added.append(issue)
                    reasons.append(why)
                elif why:
                    notes[issue] = why
            if added:
                total = tp.weight(doc, meta, anchor)
                scope = scope_of(doc, anchor)
                why = "; ".join(reasons)
                found.append(Batch(lane, level, anchor, added, scope, total, why))
    batched = {n for b in found for n in b.members}
    return doc, found, [text for n, text in notes.items() if n not in batched]


# --- commands ----------------------------------------------------------------


def learn_deps(tool: Tool, doc: dict, meta: tm.Meta, issues: Iterable[int]) -> None:
    """Add to ``meta`` the dependencies of ``issues`` that are in no lane."""
    wanted = {
        dep
        for n in issues
        for dep in meta.get(n).deps
        if dep not in meta.issues and tp.track_of(doc, dep) is None
    }
    if wanted and not tool.args.meta:
        meta.issues |= tm.fetch_sources(tool.forge, wanted)


def post_scope(tool: Tool, doc: dict, anchor: int) -> None:
    """Tell a golem that cannot read the plan what it resolves."""
    scope = scope_of(doc, anchor)
    text = (
        f"the golem for #{anchor} also resolves {refs(scope[1:])} in the same PR."
        " Cover each issue's acceptance criteria, and give each its own closing"
        " line in the PR body."
        if scope[1:]
        else f"the golem for #{anchor} resolves only this issue now."
    )
    marker = f"{MARKER} {' '.join(str(n) for n in scope)} -->"
    body = f"{marker}\n**Batch scope:** {text}"
    try:
        tool.forge.comment(anchor, body)
    except tm.MetaError as exc:
        again = " ".join(str(n) for n in scope)
        raise tm.MetaError(
            f"the plan is written, but the comment did not post ({exc});"
            f" run `tracks.sh batch {again} --comment` to retry"
        ) from exc
    print("comment=posted")


def cmd_batch(tool: Tool) -> int:
    anchor, args = tool.args.anchor, tool.args
    members = [m for m in dict.fromkeys(args.members) if m != anchor]
    if not members and not args.comment:
        raise tp.PlanError("a batch needs a member besides its anchor")
    doc = tool.load()
    home = next((t for t in doc["tracks"] if anchor in t["issues"]), None)
    if home is None:
        raise tp.PlanError(f"anchor #{anchor} is in no lane; place it first")
    known = scope_of(doc, anchor)
    fresh = [m for m in members if m not in known]
    notes: list[str] = []
    if fresh and anchor not in tp.remaining(home):
        raise tp.PlanError(f"anchor #{anchor} was already dispatched")
    for member in fresh:
        anchors = doc.get("batches", {})
        if str(member) in anchors or tp.anchor_of(doc, member) != member:
            raise tp.PlanError(f"#{member} is already in another batch")
        left = join(doc, anchor, member)
        loose = tp.loosens(left, home) if left else None
        notes += [f"#{member}: {loose}"] if loose else []
    if fresh:
        meta = tool.meta(doc, prs=False)
        done = [i for i in (anchor, *fresh) if meta.get(i).closed]
        if done:
            raise tp.PlanError(f"{refs(done)} closed already; batch only open issues")
        notes += mv.check_order(doc, meta, anchor, args.force)
        tool.commit(doc, f"batch: #{anchor} also resolves {refs(fresh)}")
    print(f"result={'batched' if fresh else 'unchanged'}\nanchor={anchor}")
    print(f"members={refs(scope_of(doc, anchor))}")
    for note in notes:
        print(f"note={note}")
    if args.comment:
        post_scope(tool, doc, anchor)
    return 0


def cmd_suggest_batches(tool: Tool) -> int:
    args = tool.args
    doc = tool.load()
    lanes = doc["tracks"] if args.lane is None else [tp.find_lane(doc, args.lane)]
    meta = tool.meta(doc, prs=False)
    queued = {i for t in lanes for i in tp.open_items(doc, meta, tp.remaining(t))}
    learn_deps(tool, doc, meta, {n for i in queued for n in tp.members_of(doc, i)})
    plan, found, notes = suggest(doc, meta, lanes, args.max_weight)
    steps = [(b.lane, b.anchor, b.added) for b in found]
    for note in notes:
        print(f"note={note}")
    if args.apply:
        mv.check_expected(args.expect, steps)
    for batch in found:
        print(f"batch={refs(batch.members)}\nlane={batch.lane}\nlevel={batch.level}")
        print(f"weight={batch.weight}\nreason={batch.why}")
    if not found:
        print("result=none")
        return 0
    print(f"proposal={mv.proposal_id(steps)}")
    if not args.apply:
        print("result=proposed")
        return 0
    made = "; ".join(f"#{b.anchor} also resolves {refs(b.added)}" for b in found)
    whys = "; ".join(b.why for b in found)
    tool.commit(plan, f"suggest-batches: {made} ({whys})")
    print("result=applied")
    if args.comment:
        failed = []
        for batch in found:
            try:
                post_scope(tool, plan, batch.anchor)
            except tm.MetaError as exc:
                failed.append(str(exc))
        if failed:
            raise tm.MetaError("\n".join(failed))
    return 0


def offer(tool: Tool, doc: dict, meta: tm.Meta, issue: int) -> tuple[dict, int, str]:
    """Join a just-placed issue to a batch that is still waiting in its lane.

    Returns the plan, the anchor joined (0 for none), and why or what to ask.
    """
    track = tp.track_of(doc, issue)
    # Not one queued behind it: the anchor is the earliest, so that would delay it.
    ahead = track["issues"][: track["issues"].index(issue)]
    waiting = [
        a for a in tp.remaining(track) if a in ahead and len(scope_of(doc, a)) > 1
    ]
    if waiting:
        learn_deps(
            tool, doc, meta, {issue, *(n for a in waiting for n in scope_of(doc, a))}
        )
    for anchor in waiting:
        if not can_grow(doc, meta, anchor):
            continue
        plan, why = try_join(doc, meta, anchor, issue, MAX_WEIGHT)
        if plan is None:
            continue
        if approval_level(doc) >= AUTO_LEVEL:
            return plan, anchor, why
        ask = f"`tracks.sh batch {anchor} {issue} --comment`"
        return doc, 0, f"it fits batch #{anchor} ({why}); once approved, run {ask}"
    return doc, 0, ""


def marked(body: str, anchor: int) -> list[int]:
    """The scope a comment sets for ``anchor``, or [] when it sets none.

    Only the first line counts: further down, a trusted author may be quoting
    someone else's text.
    """
    found = _MARKER.match(body)
    scope = list(dict.fromkeys(int(n) for n in found[1].split())) if found else []
    return scope if scope[:1] == [anchor] else []


def read_scope(tool: Tool, issue: int) -> tuple[list[int], str]:
    """The batch ``issue`` belongs to, anchor first, and where that was read.

    The plan decides for every issue it holds. A golem that cannot see the plan
    reads the anchor's scope comment.
    """
    if tool.path.exists():
        doc = tool.load()
        if tp.track_of(doc, issue) is not None:
            return scope_of(doc, tp.anchor_of(doc, issue)), "plan"
    if not tool.args.meta:
        try:
            body = tool.forge.trusted_comment(issue, lambda b: bool(marked(b, issue)))
        except (KeyError, TypeError) as exc:
            raise tm.MetaError(f"unexpected answer from the forge: {exc!r}") from exc
        if body is not None:
            return marked(body, issue), "comment"
    return [issue], "none"


def cmd_batch_scope(tool: Tool) -> int:
    scope, source = read_scope(tool, tool.args.issue)
    print(f"anchor={scope[0]}\nmembers={refs(scope)}\nsource={source}")
    return 0


def cmd_check_closed(tool: Tool) -> int:
    args = tool.args
    scope = list(dict.fromkeys([args.issue, *args.members]))
    if not args.members:
        scope = read_scope(tool, args.issue)[0]
    # The forge closes an issue some seconds after the merge that names it.
    deadline = time.monotonic() + args.wait
    while True:
        meta = tool.facts(set(scope), set())
        left = [n for n in scope if not meta.get(n).closed]
        if not left or time.monotonic() >= deadline:
            break
        time.sleep(POLL_SECONDS)
    print(f"closed={refs([n for n in scope if n not in left])}\nopen={refs(left)}")
    print(f"result={'open' if left else 'closed'}")
    return 1 if left else 0


def left_open(tool: Tool, doc: dict, anchor: int | None) -> str | None:
    """What a lane leaves unfinished as it moves on from a batch, or None."""
    if anchor is None or len(scope_of(doc, anchor)) == 1:
        return None
    scope = scope_of(doc, anchor)
    try:
        meta = tool.facts(set(scope), set())
        left = [n for n in scope if not meta.get(n).closed]
    except tm.MetaError as exc:
        return f"could not check that batch #{anchor} closed every member: {exc}"
    if not left:
        return None
    # The forge closes an issue some seconds after the merge that names it.
    names = " ".join(str(n) for n in scope)
    again = f"`tracks.sh check-closed {names} --wait 60`"
    return f"batch #{anchor} left {refs(left)} open so far; confirm with {again}"


def add_parsers(add, number, count) -> None:
    """The batch subcommands; ``add`` and the two types are tracks.py's own."""
    sub = add("batch", cmd_batch, "let one golem resolve several issues")
    sub.add_argument("anchor", type=number)
    sub.add_argument("members", type=number, nargs="*")
    text = "post the scope on the anchor; without members, only that"
    sub.add_argument("--comment", action="store_true", help=text)
    sub.add_argument("--force", action="store_true")

    sub = add("suggest-batches", cmd_suggest_batches, "propose batches", writes=False)
    sub.add_argument("--lane", type=count)
    sub.add_argument("--max-weight", type=count, default=MAX_WEIGHT)
    sub.add_argument("--apply", action="store_true")
    sub.add_argument("--expect", metavar="ID", help="the proposal= being applied")
    sub.add_argument("--comment", action="store_true", help="with --apply")

    sub = add("batch-scope", cmd_batch_scope, "the batch of an issue", writes=False)
    sub.add_argument("issue", type=number)

    text = "exit 1 unless every member closed"
    sub = add("check-closed", cmd_check_closed, text, writes=False)
    sub.add_argument("issue", type=number)
    sub.add_argument("members", type=number, nargs="*")
    sub.add_argument("--wait", type=count, default=0, metavar="SECONDS")


def check_args(parser: argparse.ArgumentParser, args: argparse.Namespace) -> None:
    if getattr(args, "comment", False) and getattr(args, "apply", True) is False:
        parser.error("--comment goes with --apply")
    if getattr(args, "anchor", None) and not (args.members or args.comment):
        parser.error("batch needs a member, or --comment to post the scope again")
