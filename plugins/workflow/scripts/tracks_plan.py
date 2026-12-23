"""tracks_plan — the placement, rebalance and split rules (#1647).

Pure: a plan document plus issue metadata in, a decision out. Nothing here reads
a file, calls a forge, or writes. The functions that edit a plan (`move`,
`insert`, `open_lane`) change the document they are given, so tracks.py passes a
copy.

Terms:
  head       the issue a lane is working on now
  queue      the issues after the head
  pending    a lane that was never dispatched; its head is still to do
  remaining  the queue, plus the head of a pending lane
Lane sizes are compared by effort weight, never by issue count. Only the
`min_items` thresholds count issues. A closed issue left in a queue counts as done.
"""

from __future__ import annotations

from collections.abc import Iterable
from dataclasses import dataclass, field

from tracks_body import overlap
from tracks_meta import Meta


class PlanError(Exception):
    """The request is refused; the plan is unchanged: exit 1."""


# --- reading a plan ----------------------------------------------------------


def find_lane(doc: dict, lane: int) -> dict:
    for track in doc["tracks"]:
        if track["lane"] == lane:
            return track
    known = ", ".join(str(t["lane"]) for t in doc["tracks"])
    raise PlanError(f"no lane {lane} (lanes: {known})")


def pending(track: dict) -> bool:
    # Absent means dispatched: every plan written before #673 was.
    return track.get("dispatched") is False


def head_index(track: dict) -> int:
    if pending(track) or "head" not in track:
        return 0
    return track["issues"].index(track["head"])


def queue(track: dict) -> list[int]:
    return track["issues"][head_index(track) + 1 :]


def remaining(track: dict) -> list[int]:
    return track["issues"][head_index(track) + (0 if pending(track) else 1) :]


def head(track: dict) -> int | None:
    return track["issues"][head_index(track)] if track["issues"] else None


def anchor_of(doc: dict, issue: int) -> int:
    """The issue whose golem resolves ``issue``: its batch anchor, or itself."""
    for anchor, members in doc.get("batches", {}).items():
        if issue in members:
            return int(anchor)
    return issue


def members_of(doc: dict, issue: int) -> set[int]:
    return {issue, *doc.get("batches", {}).get(str(issue), [])}


def track_of(doc: dict, issue: int) -> dict | None:
    """The lane holding ``issue``, directly or through its batch anchor."""
    anchor = anchor_of(doc, issue)
    for track in doc["tracks"]:
        if anchor in track["issues"]:
            return track
    return None


def source_of(doc: dict, meta: Meta, issue: int) -> int | None:
    recorded = doc.get("lineage", {}).get(str(issue))
    if recorded is not None:
        return recorded
    found = meta.issues.get(issue)
    return found.source if found else None


def ancestors(doc: dict, meta: Meta, issue: int) -> list[int]:
    """``issue``'s source, that issue's source, and so on, nearest first."""
    chain: list[int] = []
    at = source_of(doc, meta, issue)
    while at is not None and at not in chain and at != issue:
        chain.append(at)
        at = source_of(doc, meta, at)
    return chain


# --- effort, dependencies and file area --------------------------------------


def weight(doc: dict, meta: Meta, issue: int) -> int:
    """A batch weighs the sum of its members; a closed issue weighs nothing."""
    found = [meta.get(n) for n in sorted(members_of(doc, issue))]
    return sum(i.weight for i in found if not i.closed)


def open_items(doc: dict, meta: Meta, items: Iterable[int]) -> list[int]:
    return [i for i in items if any(not meta.get(n).closed for n in members_of(doc, i))]


def lane_weight(doc: dict, meta: Meta, track: dict) -> int:
    return sum(weight(doc, meta, i) for i in remaining(track))


def paths_of(doc: dict, meta: Meta, issue: int) -> frozenset[str]:
    return frozenset().union(*(meta.get(n).paths for n in members_of(doc, issue)))


def deps_of(doc: dict, meta: Meta, issue: int) -> set[int]:
    """Lane items ``issue`` must follow: its own and its members' dependencies."""
    members = members_of(doc, issue)
    deps = {d for n in members for d in meta.get(n).deps}
    return {anchor_of(doc, d) for d in deps} - {issue}


def in_flight(doc: dict, meta: Meta, track: dict) -> int | None:
    """The dispatched head, unless every issue it resolves is already closed."""
    top = head(track)
    if top is None or pending(track):
        return None
    return top if open_items(doc, meta, [top]) else None


def in_flight_area(doc: dict, meta: Meta, track: dict) -> frozenset[str]:
    """Files the lane's golem is changing: its open PR's, plus those predicted."""
    top = in_flight(doc, meta, track)
    if top is None:
        return frozenset()
    return meta.prs.get(top, frozenset()) | paths_of(doc, meta, top)


def drained(doc: dict, meta: Meta, track: dict) -> bool:
    return not open_items(doc, meta, remaining(track))


# --- place -------------------------------------------------------------------


@dataclass(frozen=True)
class Placement:
    lane: int
    index: int
    source: int | None
    why: str


def _after(doc: dict, meta: Meta, track: dict, issue: int, index: int) -> int:
    """Clamp an insertion point: past the head, and past in-lane dependencies."""
    index = max(index, 0 if pending(track) else head_index(track) + 1)
    for dep in deps_of(doc, meta, issue):
        if dep in track["issues"]:
            index = max(index, track["issues"].index(dep) + 1)
    return index


def place_after_source(
    doc: dict, meta: Meta, issue: int, source: int | None
) -> Placement:
    """After the source and its earlier follow-ups, in the source's lane.

    A source that is in no lane (it merged under an earlier plan) is represented
    by its own source, or by a follow-up of it that is queued. With no such
    anchor the issue goes to the least-overlap lane.
    """
    source = source if source is not None else source_of(doc, meta, issue)
    queued = [i for track in doc["tracks"] for i in track["issues"]]
    if source is not None:
        for near in (source, *ancestors(doc, meta, source)):
            kin = [
                i
                for i in queued
                if i == anchor_of(doc, near)
                or any(near in ancestors(doc, meta, n) for n in members_of(doc, i))
            ]
            if not kin:
                continue
            track = track_of(doc, near) or track_of(doc, kin[-1])
            last = max(track["issues"].index(i) for i in kin if i in track["issues"])
            after = track["issues"][last]
            index = _after(doc, meta, track, issue, last + 1)
            why = f"follow-up of #{source}, after #{after}"
            return Placement(track["lane"], index, source, why)
    return _least_overlap(doc, meta, issue, source)


def _least_overlap(doc: dict, meta: Meta, issue: int, source: int | None) -> Placement:
    """The lane that leaves the least file overlap with the OTHER lanes.

    Work in one lane is serial, so overlap inside it is harmless. This is
    composeTracks' rule. Ties go to the lightest lane, then the lowest number.
    """
    paths = paths_of(doc, meta, issue)
    shared = {}
    for track in doc["tracks"]:
        work = open_items(doc, meta, remaining(track))
        area = frozenset().union(
            in_flight_area(doc, meta, track), *(paths_of(doc, meta, i) for i in work)
        )
        shared[track["lane"]] = overlap(paths, area)
    total = sum(shared.values())
    best = min(
        doc["tracks"],
        key=lambda t: (
            total - shared[t["lane"]],
            lane_weight(doc, meta, t),
            t["lane"],
        ),
    )
    origin = f"source #{source} is in no lane" if source else "no source named"
    left = total - shared[best["lane"]]
    why = f"{origin}; least overlap with other lanes ({left} path(s))"
    end = len(best["issues"])
    return Placement(best["lane"], end, source, why)


def place_after(doc: dict, meta: Meta, issue: int, target: int) -> Placement:
    track = track_of(doc, target)
    if track is None:
        raise PlanError(f"#{target} is in no lane")
    want = track["issues"].index(anchor_of(doc, target)) + 1
    index = _after(doc, meta, track, issue, want)
    why = f"operator: after #{track['issues'][index - 1]}"
    return Placement(track["lane"], index, None, why)


def place_in_lane(doc: dict, issue: int, lane: int) -> Placement:
    end = len(find_lane(doc, lane)["issues"])
    return Placement(lane, end, None, f"operator: end of lane {lane}")


def insert(doc: dict, issue: int, spot: Placement) -> None:
    find_lane(doc, spot.lane)["issues"].insert(spot.index, issue)
    if spot.source is not None and spot.source != issue:
        doc.setdefault("lineage", {})[str(issue)] = spot.source


def broken_order(doc: dict, meta: Meta, issue: int) -> list[str]:
    """Open work that ``issue``'s place in the plan runs out of build order."""
    home = track_of(doc, issue)
    needs = deps_of(doc, meta, issue)
    found = []
    for track in doc["tracks"]:
        items = open_items(doc, meta, remaining(track))
        top = in_flight(doc, meta, track)
        if top is not None:
            items.insert(0, top)
        for item in items:
            if item == issue:
                continue
            apart = f"in lane {track['lane']}" if track is not home else ""
            ahead = track["issues"].index(item) < (
                home["issues"].index(issue) if track is home else 0
            )
            if item in needs and (apart or not ahead):
                found.append(
                    f"#{issue} depends on #{item}, {apart or 'queued after it'}"
                )
            if issue in deps_of(doc, meta, item) and (apart or ahead):
                found.append(f"#{item}, {apart or 'queued ahead'}, depends on #{issue}")
    return found


# --- moving a block ----------------------------------------------------------


def level(track: dict) -> int:
    # No recorded level means L1, as everywhere else in the pipeline.
    return track.get("autonomy_level", 1)


def loosens(donor: dict, target: dict) -> str | None:
    """Why moving work would drop a human gate the operator chose, or None."""
    if level(target) <= level(donor):
        return None
    return (
        f"lane {target['lane']} runs at L{level(target)}, looser than"
        f" lane {donor['lane']}'s L{level(donor)}"
    )


def unvetted_level(doc: dict, lane: int) -> str | None:
    """Why a lane that no operator picked needs a look, or None.

    The issue's own text decides such a lane, by its source or its paths, and
    anyone who can edit the issue can write that text.
    """
    loose = loosens(min(doc["tracks"], key=level), find_lane(doc, lane))
    return f"no operator chose this lane; {loose}" if loose else None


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


def _ends(edge: str) -> list[int]:
    return [int(n) for n in edge.replace("#", "").split("->")]


def prune_edges(track: dict) -> None:
    """Drop each deps_honored edge the lane's current order no longer honors."""
    at = {issue: n for n, issue in enumerate(track["issues"])}
    if "deps_honored" in track:
        track["deps_honored"] = [
            edge
            for edge in track["deps_honored"]
            if all(n in at for n in _ends(edge))
            and at[_ends(edge)[0]] < at[_ends(edge)[1]]
        ]


def move(doc: dict, donor: dict, target: dict, block: list[int]) -> None:
    donor["issues"] = [i for i in donor["issues"] if i not in block]
    target["issues"] += block
    # deps_honored lists in-lane edges, so an edge leaves with its endpoints.
    kept, gone = [], []
    for edge in donor.get("deps_honored", []):
        ends = set(_ends(edge))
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
