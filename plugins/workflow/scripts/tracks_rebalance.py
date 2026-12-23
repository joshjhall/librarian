"""tracks_rebalance — the rebalance and split rules: which block moves where (#1655).

Pure, like tracks_plan.py, which defines the terms and reads the plan. `move`,
`rebalance` and `open_lane` change the document they are given, so tracks.py
passes a copy.
"""

from __future__ import annotations

from dataclasses import dataclass, field

from tracks_body import overlap
from tracks_meta import Meta
from tracks_plan import (
    ancestors,
    anchor_of,
    deps_of,
    drained,
    edge_ends,
    head,
    in_flight,
    in_flight_area,
    lane_weight,
    level,
    loosens,
    members_of,
    open_items,
    paths_of,
    queue,
    remaining,
    track_of,
    weight,
)

# --- moving a block ----------------------------------------------------------


def reserved(doc: dict, lane: int) -> dict[int, int]:
    """Lane items a waiting policy will move out of ``lane`` -> its policy id."""
    return {
        anchor_of(doc, i): policy["id"]
        for policy in doc.get("policies", [])
        if "applied" not in policy and policy["from"] == lane
        for i in policy["issues"]
    }


def blockers(doc: dict, meta: Meta, track: dict, block: list[int]) -> list[str]:
    """Why ``block`` may not leave ``track``; empty when it may."""
    reasons = []
    top = in_flight(doc, meta, track)
    staying = [i for i in open_items(doc, meta, remaining(track)) if i not in block]
    if top is not None:
        staying.insert(0, top)
    area = in_flight_area(doc, meta, track)
    for item in block:
        for dep in sorted(deps_of(doc, meta, item) & set(staying)):
            reasons.append(f"#{item} depends on #{dep}, which stays in the lane")
        if overlap(paths_of(doc, meta, item), area):
            reasons.append(f"#{item} overlaps in-flight #{top}")
    for item in staying:
        for dep in sorted(deps_of(doc, meta, item) & set(block)):
            reasons.append(f"#{item} stays but depends on #{dep}")
    return reasons


def _kin(doc: dict, meta: Meta, a: int, b: int) -> bool:
    """Same lineage: one descends from the other, or both share a source."""
    for x in members_of(doc, a):
        up_x = ancestors(doc, meta, x)
        for y in members_of(doc, b):
            up_y = ancestors(doc, meta, y)
            if x in up_y or y in up_x or (up_x and up_y and up_x[0] == up_y[0]):
                return True
    return False


def splits_lineage(doc: dict, meta: Meta, track: dict, block: list[int]) -> bool:
    staying = [i for i in open_items(doc, meta, remaining(track)) if i not in block]
    top = in_flight(doc, meta, track)
    if top is not None:
        staying.insert(0, top)
    return any(_kin(doc, meta, a, b) for a in staying for b in block)


def move(doc: dict, donor: dict, target: dict, block: list[int]) -> None:
    donor["issues"] = [i for i in donor["issues"] if i not in block]
    target["issues"] += block
    # deps_honored lists in-lane edges, so an edge leaves with its endpoints.
    kept, gone = [], []
    for edge in donor.get("deps_honored", []):
        ends = set(edge_ends(edge))
        if ends <= set(block):
            gone.append(edge)
        elif not ends & set(block):
            kept.append(edge)
    if "deps_honored" in donor:
        donor["deps_honored"] = kept
    if gone:
        target.setdefault("deps_honored", []).extend(gone)


# --- rebalance ---------------------------------------------------------------


@dataclass
class Move:
    to: int
    source: int
    issues: list[int]
    why: str
    policy: int | None = None


@dataclass
class Rebalance:
    moves: list[Move] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)
    # Lanes whose stored policy is unsafe now.
    blocked: list[int] = field(default_factory=list)


def rebalance(doc: dict, meta: Meta, min_items: int, tolerance: int) -> Rebalance:
    """Refill every drained lane, editing ``doc``. Lowest lane first."""
    result = Rebalance()
    empty = [t for t in doc["tracks"] if drained(doc, meta, t)]
    if not empty:
        result.notes.append("no lane has drained")
    for target in sorted(empty, key=lambda t: t["lane"]):
        _refill(doc, meta, target, min_items, tolerance, result)
    return result


def _refill(
    doc: dict, meta: Meta, target: dict, min_items: int, tolerance: int, out: Rebalance
) -> None:
    lane = target["lane"]
    fired = {m.policy for m in out.moves}
    for policy in doc.get("policies", []):
        if "applied" in policy or policy["id"] in fired:
            continue
        if lane not in policy["on_drain"]:
            continue
        verdict = _policy_move(doc, meta, target, policy, out)
        if verdict is None:
            continue
        if not verdict:
            out.blocked.append(lane)
        return
    donors = [
        t
        for t in doc["tracks"]
        if t is not target and len(open_items(doc, meta, queue(t))) > min_items
    ]
    donors.sort(key=lambda t: (-lane_weight(doc, meta, t), t["lane"]))
    if not donors:
        out.notes.append(
            f"lane {lane} drained; no lane has more than {min_items} queued"
        )
    for donor in donors:
        gap = lane_weight(doc, meta, donor) - lane_weight(doc, meta, target)
        if gap <= tolerance:
            out.notes.append(
                f"lane {lane} drained; lane {donor['lane']} is in tolerance"
            )
            return
        loose = loosens(donor, target)
        if loose:
            out.notes.append(f"nothing moved from lane {donor['lane']}: {loose}")
            continue
        block = _tail_block(doc, meta, donor, gap, tolerance)
        if not block:
            out.notes.append(f"lane {donor['lane']} has no tail block that can move")
            continue
        before = lane_weight(doc, meta, donor)
        move(doc, donor, target, block)
        why = (
            f"lane {donor['lane']} weight {before} -> {lane_weight(doc, meta, donor)},"
            f" lane {lane} -> {lane_weight(doc, meta, target)}"
        )
        out.moves.append(Move(lane, donor["lane"], block, why))
        return


def _policy_move(
    doc: dict, meta: Meta, target: dict, policy: dict, out: Rebalance
) -> bool | None:
    """True when moved, False when blocked, None when nothing is left to move."""
    pid, lane = policy["id"], target["lane"]
    donor = next((t for t in doc["tracks"] if t["lane"] == policy["from"]), None)
    if donor is None or donor is target:
        out.notes.append(
            f"policy {pid}: lane {policy['from']} cannot supply lane {lane}"
        )
        return None
    wanted = {anchor_of(doc, i) for i in policy["issues"]}
    # Lane order, not the policy's order: it already honors the dependencies.
    block = [i for i in open_items(doc, meta, queue(donor)) if i in wanted]
    missing = sorted(wanted - set(block))
    if missing:
        names = ", ".join(f"#{i}" for i in missing)
        out.notes.append(
            f"policy {pid}: no longer queued in lane {donor['lane']}: {names}"
        )
    if not block:
        # It waits until the operator says otherwise: an issue can be re-queued.
        out.notes.append(
            f"policy {pid} has nothing left to move; if the rule is finished, run"
            f" tracks.sh policy rm {pid}"
        )
        return None
    reasons = blockers(doc, meta, donor, block)
    loose = loosens(donor, target)
    if loose:
        reasons.append(loose)
    if reasons:
        out.notes += [f"policy {pid} blocked: {r}" for r in reasons]
        return False
    move(doc, donor, target, block)
    out.moves.append(Move(lane, donor["lane"], block, f"policy {pid}", policy=pid))
    return True


def _tail_block(
    doc: dict, meta: Meta, donor: dict, gap: int, tolerance: int
) -> list[int]:
    """The shortest legal tail that brings the gap within tolerance.

    When no tail does, the one that leaves the smallest gap, provided that is an
    improvement. Moving weight w turns a gap g into g - 2w. Items a waiting policy
    names are promised to the lane it names: those at the very end are passed
    over, and one further up ends the scan, so the block is always contiguous.
    """
    kept = reserved(doc, donor["lane"])
    items = open_items(doc, meta, queue(donor))
    while items and items[-1] in kept:
        items.pop()
    bar = max((n for n, i in enumerate(items) if i in kept), default=-1)
    items = items[bar + 1 :]
    best: list[int] = []
    best_gap = gap
    moved = 0
    for start in range(len(items) - 1, -1, -1):
        moved += weight(doc, meta, items[start])
        left = abs(gap - 2 * moved)
        block = items[start:]
        if left >= best_gap or splits_lineage(doc, meta, donor, block):
            continue
        if blockers(doc, meta, donor, block):
            continue
        best, best_gap = block, left
        if left <= tolerance:
            break
    return best


# --- suggest-split -----------------------------------------------------------


@dataclass
class Split:
    issues: list[int]
    weight: int
    components: list[str]
    rejected: list[str] = field(default_factory=list)


def clusters(doc: dict, meta: Meta) -> list[list[int]]:
    """Queued items joined by a shared component label AND a shared path.

    Items of one lineage are joined too, so a split never separates them.
    """
    items = [i for t in doc["tracks"] for i in open_items(doc, meta, queue(t))]
    label = {
        i: frozenset().union(*(meta.get(n).components for n in members_of(doc, i)))
        for i in items
    }
    group = {i: i for i in items}
    for at, a in enumerate(items):
        for b in items[at + 1 :]:
            if group[a] == group[b]:
                continue
            alike = label[a] & label[b] and overlap(
                paths_of(doc, meta, a), paths_of(doc, meta, b)
            )
            if alike or _kin(doc, meta, a, b):
                old, new = group[b], group[a]
                group = {i: new if g == old else g for i, g in group.items()}
    found: dict[int, list[int]] = {}
    for i in items:
        found.setdefault(group[i], []).append(i)
    return list(found.values())


def _dependency_order(doc: dict, meta: Meta, group: list[int]) -> list[int]:
    """``group`` with each dependency first, otherwise in its given order.

    Its items can come from several lanes, so lane order alone does not do this.
    A dependency cycle falls back to the given order.
    """
    left, done = list(group), []
    while left:
        ready = (i for i in left if not deps_of(doc, meta, i) & (set(left) - {i}))
        done.append(next(ready, left[0]))
        left.remove(done[-1])
    return done


def suggest_split(
    doc: dict, meta: Meta, min_items: int, min_weight: int
) -> list[Split]:
    """Clusters big enough for their own lane, heaviest first.

    ``rejected`` says why a cluster that is big enough still cannot be split off.
    """
    found = []
    for group in clusters(doc, meta):
        total = sum(weight(doc, meta, i) for i in group)
        if len(group) < min_items and total < min_weight:
            continue
        group = _dependency_order(doc, meta, group)
        names = sorted({c for i in group for c in meta.get(i).components})
        split = Split(group, total, names)
        for track in doc["tracks"]:
            area = in_flight_area(doc, meta, track)
            kept = reserved(doc, track["lane"])
            split.rejected += [
                f"#{i} is reserved by policy {kept[i]}" for i in group if i in kept
            ]
            split.rejected += [
                f"#{i} overlaps lane {track['lane']}'s in-flight #{head(track)}"
                for i in group
                if overlap(paths_of(doc, meta, i), area)
            ]
            if track["lane"] in {track_of(doc, i)["lane"] for i in group}:
                split.rejected += [
                    r
                    for r in blockers(
                        doc, meta, track, [i for i in group if i in track["issues"]]
                    )
                    if "depends on" in r
                ]
        found.append(split)
    return sorted(found, key=lambda s: (bool(s.rejected), -s.weight, s.issues[0]))


def open_lane(doc: dict, split: Split) -> int:
    """Move the cluster into a new, not yet dispatched lane; return its number."""
    donors = [t for t in doc["tracks"] if set(t["issues"]) & set(split.issues)]
    lane = max(t["lane"] for t in doc["tracks"]) + 1
    new = {"lane": lane, "dispatched": False, "issues": []}
    if any("autonomy_level" in t for t in donors):
        # The strictest donor level: a new lane never loosens a gate.
        new["autonomy_level"] = min(level(t) for t in donors)
    for donor in donors:
        move(doc, donor, new, [i for i in donor["issues"] if i in split.issues])
    new["issues"] = list(split.issues)
    doc["tracks"].append(new)
    return lane
