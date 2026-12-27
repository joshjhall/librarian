"""tracks_moves — what every tracks.sh command that moves queued issues shares.

A proposal's id, taking an issue out of its lane, and the build-order and author
checks.
"""

from __future__ import annotations

import hashlib
import json
import re
from collections.abc import Iterable

import tracks_meta as tm
import tracks_plan as tp

# What `Tool.distrust` in tracks.py says, as `place` keeps it in the plan's log.
# The tests run the real writer against this.
_DOUBT = re.compile(
    r"#(\d+)'s author"
    r"(?:, [^;]*?, cannot push here| could not be checked| can push here)"
)


def proposal_id(steps: list[tuple]) -> str:
    """Names one exact set of moves, so --apply can tell it is still that one."""
    return hashlib.sha256(json.dumps(steps).encode()).hexdigest()[:12]


def check_expected(expected: str, steps: list[tuple]) -> None:
    if expected != proposal_id(steps):
        raise tp.PlanError(
            "the proposal changed since it was shown; run without --apply and get"
            " what it prints approved"
        )


def unqueue(doc: dict, issue: int) -> bool:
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


def check_order(doc: dict, meta: tm.Meta, issue: int, force: bool) -> list[str]:
    """Refuse a place that breaks the build order; forced, return the breaks."""
    broken = tp.broken_order(doc, meta, issue)
    if broken and not force:
        raise tp.PlanError("; ".join(broken) + " (--force to do it anyway)")
    return broken


def check_author(doubt: str | None, loose: str | None, force: bool) -> list[str]:
    """Refuse a lane that the text of an author we do not trust made looser.

    ``doubt`` is why the author is not trusted, and ``loose`` why the lane needs a
    look; None when there is no such reason. Returns what to tell the operator.
    """
    if doubt and loose and not force:
        raise tp.PlanError(f"{doubt}; {loose} (--force to do it anyway)")
    return [why for why in (doubt, loose) if why]


def doubted(doc: dict, issues: Iterable[int]) -> list[int]:
    """Those of ``issues`` that the plan's log says an unvetted author wrote.

    `tracks.sh place` accepts such an issue, but an operator has to look at it
    before it is dispatched (tracks-cli.md § Placing a follow-up).
    """
    named = {
        int(number)
        for line in doc.get("rationale", [])
        if " tracks.sh place: " in line
        for number in _DOUBT.findall(line)
    }
    return sorted(named & set(issues))
