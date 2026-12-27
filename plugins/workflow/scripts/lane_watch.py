"""lane_watch — one line per event of a tracks run (#1777).

  event=merged     a lane head's PR merged: the lane can be refilled
  event=closed     a lane head's PR was closed without a merge
  event=gone       a lane head has no session, and its PR did not merge
  event=handoff    a golem checkpointed for a handoff and waits for its relaunch
  event=asking     a golem's turn ended on a question to the operator
  event=new-issue  an issue filed during the run that the plan does not hold
  event=unknown    a source could not be read, so its silence means nothing
  event=recovered  that source answers again

What was reported is saved in run-watch.json, in one slot per subject, so a
restarted watch repeats nothing. Lines are printed before they are saved: a crash
between the two repeats an event, and never loses one.
"""

from __future__ import annotations

import datetime
import json
import os
import time
from collections.abc import Iterator
from dataclasses import dataclass, field
from pathlib import Path

import lane_asking as la
import lane_forge as lf
import tracks_meta as tm
import tracks_plan as tp
import tracks_report as tr
import tracks_store as ts
from lane_env import Env, LaneError, live_golems, one_line, write_atomic

STATE_VERSION = 1
# One failed read is often a blip; the second in a row is reported.
PATIENCE = 2
TEXT_LIMIT = 240
UNKNOWN = 3


class Unread(Exception):
    """One source could not be read this time."""


def quote(text: str) -> str:
    """Text from an issue or a transcript, safe on one line of a terminal.

    ASCII-only JSON escapes every control and bidirectional character.
    """
    return json.dumps(one_line(text, TEXT_LIMIT))


@dataclass
class State:
    path: Path
    since: str
    # slot -> what was last reported there
    reported: dict[str, str] = field(default_factory=dict)
    # source -> how many polls in a row could not read it
    failing: dict[str, int] = field(default_factory=dict)

    @classmethod
    def load(cls, path: Path) -> tuple[State, str | None]:
        """The saved state, and why it had to start fresh, if it did."""
        fresh = cls(path, tr.stamp(tr.clock()))
        try:
            raw = json.loads(path.read_text(encoding="utf-8"))
            if raw["version"] != STATE_VERSION:
                raise ValueError(f"version {raw['version']}")
            tm.parse_time(raw["since"])
            state = cls(
                path,
                raw["since"],
                {str(k): str(v) for k, v in raw["reported"].items()},
                {str(k): int(v) for k, v in raw["failing"].items()},
            )
        except FileNotFoundError:
            return fresh, None
        except (OSError, ValueError, LookupError, TypeError, AttributeError) as exc:
            return fresh, one_line(repr(exc))
        except tm.MetaError as exc:
            return fresh, one_line(str(exc))
        return state, None

    def save(self) -> None:
        doc = {
            "version": STATE_VERSION,
            "since": self.since,
            "reported": self.reported,
            "failing": self.failing,
        }
        try:
            write_atomic(self.path, json.dumps(doc, indent=1) + "\n")
        except OSError as exc:
            raise LaneError(f"cannot write {self.path}: {exc.strerror}") from exc


@dataclass(frozen=True)
class Event:
    slot: str
    value: str
    line: str


class Poll:
    """One look at every source."""

    def __init__(self, env: Env, forge: tm.GitHub, state: State, patience: int):
        self.env = env
        self.forge = forge
        self.state = state
        self.patience = patience
        self.unread = False
        self.asked: set[str] = set()

    # --- reporting -----------------------------------------------------------

    def emit(self, event: Event) -> None:
        if self.state.reported.get(event.slot) == event.value:
            return
        print(event.line, flush=True)
        self.state.reported[event.slot] = event.value

    def clear(self, slot: str) -> None:
        self.state.reported.pop(slot, None)

    def failed(self, source: str, why: str) -> None:
        self.unread = True
        count = self.state.failing.get(source, 0) + 1
        self.state.failing[source] = count
        if count >= self.patience:
            line = f"event=unknown source={source} reason={quote(why)}"
            self.emit(Event(f"unknown:{source}", "told", line))

    def answered(self, source: str) -> None:
        self.state.failing.pop(source, None)
        if self.state.reported.pop(f"unknown:{source}", None):
            print(f"event=recovered source={source}", flush=True)

    def ask(self, source: str, read, *args):
        """``read(*args)``, or None after noting that the source did not answer."""
        self.asked.add(source)
        try:
            found = read(*args)
        except (tm.MetaError, ts.StoreError, LaneError, Unread, OSError) as exc:
            self.failed(source, str(exc))
            return None
        self.answered(source)
        return found

    def forget_unasked(self) -> None:
        """Drop the failures of a golem's sources that no longer apply.

        Kept, they would count towards a later failure, or hide it.
        """
        told = {
            s.removeprefix("unknown:")
            for s in self.state.reported
            if s.startswith("unknown:")
        }
        for source in {*self.state.failing, *told} - self.asked:
            if ":" in source:
                self.state.failing.pop(source, None)
                self.clear(f"unknown:{source}")

    # --- sources -------------------------------------------------------------

    def run(self) -> None:
        doc = self.ask("plan", ts.load, self.env.status_dir / "tracks.json")
        sessions = self.ask("sessions", self.sessions)
        if doc is not None:
            log = tr.read_log(doc)
            self.heads(doc, log, sessions)
            self.new_issues(doc, log)
        if sessions is not None:
            live, me = sessions
            for issue in sorted(n for n, owner in live.items() if visible(owner, me)):
                self.golem(issue)
        if doc is not None and sessions is not None:
            self.forget_unasked()

    def sessions(self) -> tuple[dict[int, str], str]:
        me = self.env.script("golem-owner.sh", "self")
        if me.rc != 0:
            raise Unread(f"golem-owner.sh self: {me.why}")
        return live_golems(self.env), me.out.strip()

    def heads(self, doc: dict, log: tr.Log, sessions) -> None:
        lanes = {
            tp.head(t): t["lane"]
            for t in doc["tracks"]
            if t["issues"] and not tp.pending(t)
        }
        if sessions is not None:
            live, me = sessions
            owners = {
                n: live[n] if n in live else self.ask(f"owner:{n}", self.owner, n)
                for n in lanes
            }
            lanes = {
                n: lane
                for n, lane in lanes.items()
                # An owner that could not be read hides nothing.
                if owners[n] is None or visible(owners[n], me)
            }
        branches = self.ask("forge", lf.read_branches, self.forge, lanes)
        for issue, lane in sorted(lanes.items()):
            if sessions is not None and issue in sessions[0]:
                self.clear(f"gone:{issue}")
            if branches is None:
                continue
            since = self.dispatched(log, lane, issue)
            pull = branches[issue].pull
            # An earlier run can have used the same branch name.
            ended = pull and pull.ended and pull.ended >= since
            if ended:
                line = f"event={pull.state} golem=golem-{issue} lane={lane}"
                line += f" pr={pull.number}"
                value = f"{pull.state} {pull.number}"
                self.emit(Event(f"pull:{issue}", value, line))
            merged = ended and pull.state == "merged"
            if sessions is not None and issue not in sessions[0] and not merged:
                line = f"event=gone golem=golem-{issue} lane={lane}"
                self.emit(Event(f"gone:{issue}", "told", line))

    def owner(self, issue: int) -> str:
        done = self.env.script("golem-owner.sh", "of", issue)
        if done.rc != 0:
            raise Unread(f"golem-owner.sh of {issue}: {done.why}")
        return done.out.strip()

    def start(self, log: tr.Log) -> datetime.datetime:
        # A plan that was not made by `tracks.sh init` does not say when it began.
        return log.started or tm.parse_time(self.state.since)

    def dispatched(self, log: tr.Log, lane: int, issue: int) -> datetime.datetime:
        """When this run started the golem: a PR from before that is not its own.

        `refill` launches before it advances, and a failed advance can be repeated
        much later, so golem-N.json can know an earlier time than the plan's log.
        """
        start = self.start(log)
        advanced = log.advanced.get((lane, issue))
        if advanced is None:
            return start
        try:
            path = self.env.status_dir / f"golem-{issue}.json"
            launched = tm.parse_time(json.loads(path.read_text("utf-8"))["started"])
        except (OSError, ValueError, LookupError, TypeError, tm.MetaError):
            return advanced
        # An older file is from an earlier run.
        return min(launched, advanced) if launched >= start else advanced

    def new_issues(self, doc: dict, log: tr.Log) -> None:
        seen = self.ask("followup-seen", ts.read_seen, self.env.status_dir)
        found = self.ask("issues", lf.new_issues, self.forge, self.start(log))
        planned = {
            n for t in doc["tracks"] for i in t["issues"] for n in tp.members_of(doc, i)
        }
        for issue in found or []:
            if issue.number not in planned | (seen or set()):
                line = f"event=new-issue issue={issue.number}"
                line += f" title={quote(issue.title)}"
                self.emit(Event(f"issue:{issue.number}", "told", line))

    def golem(self, issue: int) -> None:
        for event in (
            self.ask(f"handoff:golem-{issue}", self.handoff, issue),
            self.ask(f"transcript:golem-{issue}", self.asking, issue),
        ):
            if event is not None:
                self.emit(event)

    def handoff(self, issue: int) -> Event | None:
        saved = f".claude/memory/tmp/next-issue-{issue}.json"
        path = self.env.worktree(issue) / saved
        try:
            state = json.loads(path.read_text(encoding="utf-8"))
        except FileNotFoundError:
            return None  # the golem has not written its state yet
        except ValueError as exc:
            raise Unread(f"{path}: {exc}") from exc
        checkpoint = state.get("checkpoint") if isinstance(state, dict) else state
        if checkpoint is None:
            return None
        if not isinstance(state, dict) or not isinstance(checkpoint, dict):
            raise Unread(f"{path}: not a golem's state")
        marker = checkpoint.get("handoff_marker")
        if not isinstance(marker, dict) or marker.get("r_measured") is not None:
            return None
        done = self.env.script("golem-handoff-relaunch.sh", "check", issue)
        verdict = done.value("state")
        if done.rc != 0 or verdict in ("", "unknown"):
            raise Unread(done.value("reason") or done.why)
        if verdict not in ("due", "resume-due"):
            return None
        line = f"event=handoff golem=golem-{issue} state={verdict}"
        return Event(f"handoff:{issue}", f"{verdict} {marker.get('at')}", line)

    def asking(self, issue: int) -> Event | None:
        worktree = self.env.worktree(issue)
        path = la.newest_transcript(worktree)
        if path is None:
            raise Unread(f"no transcript in {la.transcripts_dir(worktree)}")
        if not os.access(path, os.R_OK):
            raise Unread(f"cannot read {path}")
        found = la.read(path)
        if found is None:
            return None
        line = f"event=asking golem=golem-{issue} text={quote(found.text)}"
        return Event(f"asking:{issue}", found.key, line)


def visible(owner: str, me: str) -> bool:
    """golem-owner.sh's read view: mine and unknown; a human sees every golem."""
    return not me or owner in (me, "unknown")


def watch(env: Env, forge: tm.GitHub, interval: float, once: bool) -> int:
    ts.load(env.status_dir / "tracks.json")  # no plan, nothing to watch
    with env.lock("lane-watch"):
        state, lost = State.load(env.status_dir / "run-watch.json")
        if lost:
            text = f"starting fresh, so old events repeat: {lost}"
            print(f"event=unknown source=state reason={quote(text)}", flush=True)
        for _ in _ticks(interval, once):
            poll = Poll(env, forge, state, 1 if once else PATIENCE)
            poll.run()
            state.save()
    return UNKNOWN if poll.unread else 0


def _ticks(interval: float, once: bool) -> Iterator[None]:
    yield
    while not once:
        time.sleep(interval)
        yield
