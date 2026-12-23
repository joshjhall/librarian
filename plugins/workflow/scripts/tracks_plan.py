"""tracks_plan — how to read a plan, and where an issue is placed (#1647).

Pure: a plan document plus issue metadata in, a decision out. Nothing here reads
a file, calls a forge, or writes. The functions that edit a plan (`insert`,
`prune_edges`) change the document they are given, so tracks.py passes a copy.
The rules that move work between lanes are in tracks_rebalance.py.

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
from dataclasses import dataclass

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


# --- autonomy levels and recorded edges --------------------------------------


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


def edge_ends(edge: str) -> list[int]:
    return [int(n) for n in edge.replace("#", "").split("->")]


def prune_edges(track: dict) -> None:
    """Drop each deps_honored edge the lane's current order no longer honors."""
    at = {issue: n for n, issue in enumerate(track["issues"])}
    if "deps_honored" in track:
        track["deps_honored"] = [
            edge
            for edge in track["deps_honored"]
            if all(n in at for n in edge_ends(edge))
            and at[edge_ends(edge)[0]] < at[edge_ends(edge)[1]]
        ]
