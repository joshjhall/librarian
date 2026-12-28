"""lane_refill — start a lane's next issue once its head is finished (#1777).

  preflight   ownership, the author of the next issue, `check` of the head, and
              that the head was torn down
  create      worktree-new.sh for the next issue
  launch      golem-launch.sh, then the status cache
  advance     tracks.sh advance, the only writer of the plan

It never removes a worktree, a branch or a session. For a finished head that is
still there it prints the worktree-rm.sh command and stops.

A refusal in the preflight changes nothing. A later step that fails stops the
run with the lane unmoved, and running the same command again goes on from there:
what is already created or launched is left as it is. If that golem closed its
issue in the meantime, the lane moves to it first, and it is checked like any head.
"""

from __future__ import annotations

import datetime
import json
import shlex
import time
from dataclasses import dataclass

import tracks_meta as tm
import tracks_moves as mv
import tracks_plan as tp
import tracks_store as ts
from lane_check import Options, Verdict, check
from lane_env import Env, LaneError, live_golems, one_line, write_atomic
from tracks_render import refs

REFUSED, UNKNOWN, NOT_OWNED, STOPPED = 1, 3, 4, 5
# golem-owner.sh's own refusal code.
OWNER_REFUSED = 4
# A fetch can be slow.
STEP_TIMEOUT = 900
# A session whose command dies at once is gone within this time.
SETTLE_SECONDS = 2
# What `check` says of a head whose PR did not merge, or that never had one.
_UNMERGED = {"pr-none", "pr-closed"}


class Refused(Exception):
    """Nothing was changed. ``code`` is the exit code."""

    def __init__(self, code: int, reason: str) -> None:
        super().__init__(reason)
        self.code = code


class Stopped(Exception):
    """A step failed after something may have changed: exit 5."""

    def __init__(self, step: str, reason: str) -> None:
        super().__init__(reason)
        self.step = step


@dataclass(frozen=True)
class Request:
    lane: int
    level: int | None = None
    # Issues with a doubted author that an operator read.
    vetted: frozenset[int] = frozenset()
    dry_run: bool = False
    options: Options = Options()


@dataclass(frozen=True)
class Move:
    """What a refill of one lane would do."""

    done: int | None
    next: int | None
    level: int = 0
    live: bool = False  # the next golem already runs
    leftover: bool = False  # the next golem ran, and its issue is closed


def _facts(forge: tm.GitHub, doc: dict, items: list[int]) -> tm.Meta:
    wanted = {n for item in items for n in tp.members_of(doc, item)}
    return tm.fetch(forge, wanted, set())


def _level(env: Env, doc: dict, meta: tm.Meta, track: dict, item: int, asked) -> int:
    """The level to launch at; the resolver caps a critical issue."""
    members = tp.members_of(doc, item)
    critical = any(meta.get(n).severity == "critical" for n in members)
    done = env.script(
        "autonomy-resolve.sh",
        *("level", "--chosen-level", asked or tp.level(track)),
        *("--severity", "critical" if critical else ""),
    )
    found = done.value("autonomy_level")
    if done.rc != 0 or not found.isdigit():
        raise Refused(UNKNOWN, f"cannot resolve the autonomy level: {done.why}")
    return int(found)


def _require_owned(env: Env, issue: int, action: str) -> None:
    done = env.script("golem-owner.sh", "require", issue, "--action", action)
    if done.rc == OWNER_REFUSED:
        raise Refused(NOT_OWNED, one_line(done.err))
    if done.rc != 0:
        raise Refused(UNKNOWN, f"cannot check who owns golem-{issue}: {done.why}")


def prepare(env: Env, forge: tm.GitHub, doc: dict, want: Request) -> Move:
    track = tp.find_lane(doc, want.lane)
    done = None if tp.pending(track) else tp.head(track)
    queued = tp.remaining(track)
    meta = _facts(forge, doc, queued) if queued else tm.Meta()
    if done is not None:
        _require_owned(env, done, "lane-refill")
    live = live_golems(env) if queued else {}
    still_open = tp.open_items(doc, meta, queued)
    # `advance` passes issues that were closed elsewhere, so skip them here too.
    # One with a worktree or a session was launched by a run that then failed to
    # move the lane, so it has to become the head, where `check` looks at it.
    item = next(
        (n for n in queued if n in still_open or n in live or env.worktree(n).exists()),
        None,
    )
    if item is None:
        return Move(done, None)
    _require_owned(env, item, "lane-refill")
    if item not in still_open:
        return Move(done, item, live=item in live, leftover=True)
    members = tp.members_of(doc, item)
    doubted = [n for n in mv.doubted(doc, members) if n not in want.vetted]
    if doubted:
        raise Refused(
            REFUSED,
            f"the plan's log doubts the author of {refs(doubted)}; ask the operator"
            f" to read it, then pass --vetted {','.join(map(str, doubted))}",
        )
    level = _level(env, doc, meta, track, item, want.level)
    return Move(done, item, level, item in live)


def _run(env: Env, step: str, script: str, *args: object) -> None:
    done = env.script(script, *args, timeout=STEP_TIMEOUT)
    if done.rc != 0:
        raise Stopped(step, f"{script}: {done.why}")


def _create(env: Env, issue: int) -> None:
    path = env.worktree(issue)
    if not path.exists():
        _run(env, "create", "worktree-new.sh", issue)
        return
    # Left by an earlier run that stopped. Launching in anything else would put
    # the golem on the wrong branch, or in the main checkout.
    top = env.git(path, "rev-parse", "--show-toplevel", "--abbrev-ref", "HEAD")
    want = [str(path.resolve()), env.branch(issue)]
    if top.rc != 0 or top.out.splitlines() != want:
        raise Stopped("create", f"{path} exists but is not on {env.branch(issue)}")


def _launch(env: Env, issue: int, level: int) -> None:
    _run(env, "launch", "golem-launch.sh", "launch", issue, "--level", level)
    time.sleep(SETTLE_SECONDS)
    try:
        live = live_golems(env)
    except LaneError as exc:
        raise Stopped("launch", str(exc)) from exc
    if issue not in live:
        raise Stopped("launch", f"golem-{issue}'s session ended right after its start")


def _write_cache(env: Env, issue: int, level: int) -> str | None:
    """Write golem-N.json; what is missing from it, if anything.

    The golem already runs, so a cache that cannot be written is only a note.
    """
    path = env.status_dir / f"golem-{issue}.json"
    now = datetime.datetime.now(datetime.UTC)
    row = {
        "golem": f"golem-{issue}",
        "kind": "worktree",
        "issue": issue,
        "branch": env.branch(issue),
        "state": "starting",
        "autonomy_level": level,
        "started": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    # Empty for a human at a plain terminal: then the golem has no owner.
    owner = env.script("golem-owner.sh", "self")
    if owner.rc == 0 and owner.out.strip():
        row["orchestrator"] = owner.out.strip()
    try:
        write_atomic(path, json.dumps(row, indent=2) + "\n")
    except OSError as exc:
        return f"{path} was not written: {exc.strerror}"
    if owner.rc != 0:
        return f"{path} names no owner: golem-owner.sh self: {owner.why}"
    return None


def _advance(env: Env, lane: int, issue: int) -> None:
    plan = ("--status-dir", env.status_dir)
    _run(env, "advance", "tracks.sh", *plan, "advance", lane, issue)


def carry_out(env: Env, want: Request, move: Move) -> list[str]:
    """Do what ``move`` says. Returns notes for the operator."""
    notes = []
    if move.next is None:
        return notes
    if move.leftover:
        _advance(env, want.lane, move.next)
        return notes
    if not move.live:
        _create(env, move.next)
        _launch(env, move.next, move.level)
    cached = (env.status_dir / f"golem-{move.next}.json").exists()
    if not move.live or not cached:
        if note := _write_cache(env, move.next, move.level):
            notes.append(note)
    _advance(env, want.lane, move.next)
    return notes


def _say(**facts: object) -> None:
    for key, value in facts.items():
        print(f"{key}={value}", flush=True)


def _name(issue: int | None) -> object:
    return "none" if issue is None else issue


def refill(env: Env, forge: tm.GitHub, want: Request) -> int:
    try:
        # Also reports a status dir that is not there, before the lock needs it.
        ts.load(env.status_dir / "tracks.json")
        with env.lock("lane-refill"):
            return _refill(env, forge, want)
    except (Refused, tp.PlanError) as exc:
        code = getattr(exc, "code", REFUSED)
        result = {UNKNOWN: "unknown", NOT_OWNED: "not-owned"}.get(code, "refused")
        _say(result=result, lane=want.lane, reason=one_line(str(exc)))
        return code
    except (LaneError, tm.MetaError, ts.StoreError) as exc:
        _say(result="unknown", lane=want.lane, reason=one_line(str(exc)))
        return UNKNOWN


def _closed_unmerged(verdict: Verdict) -> bool:
    """Its issues are all closed, and its newest PR did not merge or never was."""
    closed = verdict.facts.get("issues_open") == "none"
    return closed and not _UNMERGED.isdisjoint(verdict.reasons)


def _given_up(verdict: Verdict) -> bool:
    """Nothing speaks against passing it but its missing merge.

    Without this a lane whose head was closed as not planned refuses for ever.
    """
    rest = {r for r in verdict.reasons if not r.startswith("ci-")}
    allowed = _UNMERGED | {"local-branch-other-head"}
    return _closed_unmerged(verdict) and not verdict.unknown and rest <= allowed


def _refill(env: Env, forge: tm.GitHub, want: Request) -> int:
    doc = ts.load(env.status_dir / "tracks.json")
    move = prepare(env, forge, doc, want)
    if move.done is not None:
        verdict = check(env, forge, move.done, want.options)
        print("\n".join(verdict.lines()))
        left = verdict.facts.get("worktree"), verdict.facts.get("session")
        gone = left == ("absent", "none")
        if verdict.code != 0 and not (gone and _given_up(verdict)):
            if _closed_unmerged(verdict):
                hint = "its issue closed without a merged PR; ask the operator, and"
                hint += " once its worktree and session are gone, run this again"
                _say(hint=hint)
            why = f"golem-{move.done} is not safe to tear down"
            raise Refused(verdict.code, why)
        if not gone:
            remove = [str(env.scripts / "worktree-rm.sh"), str(move.done)]
            _say(result="teardown-needed", lane=want.lane, done=move.done)
            _say(run=shlex.join(remove))
            _say(hint="refill deletes nothing; run that, then this command again")
            return REFUSED
    facts = {"lane": want.lane, "done": _name(move.done), "next": _name(move.next)}
    if move.leftover:
        facts["leftover"] = "yes"
    elif move.next is not None:
        facts["level"] = move.level
    if want.dry_run:
        _say(result="dry-run", **facts)
        return 0
    try:
        notes = carry_out(env, want, move)
    except Stopped as exc:
        _say(result="stopped", step=exc.step, **facts, reason=one_line(str(exc)))
        _say(hint="the lane was not moved; run the same command again")
        return STOPPED
    if move.leftover:
        # Each round moves the lane on by one, so this ends.
        _say(moved_to=move.next)
        return _refill(env, forge, want)
    _say(result="refilled" if move.next is not None else "drained", **facts)
    if move.next is None:
        _say(hint="nothing is queued; see `tracks.sh rebalance`")
    for note in notes:
        _say(note=note)
    return 0
