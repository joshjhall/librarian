"""lane_check — is a golem finished, and safe to tear down? (#1777) Read-only.

Prints one `key=value` line per fact, then the verdict:

  safe=yes|no|unknown
  reasons=…   what is known to be wrong
  unknown=…   what could not be read

A fact that could not be read is never counted as good. The worktree is the last
copy of anything the golem did not push, so a wrong "safe" loses work.
"""

from __future__ import annotations

import time
from collections.abc import Iterable
from dataclasses import dataclass, field
from pathlib import Path

import lane_asking
import lane_forge as lf
import lane_tasks
import lane_tree
import tracks_meta as tm
import tracks_pulls as tl
from lane_env import Env, LaneError, live_golems, one_line

# How golem-transcript-liveness.sh describes most finished golems: the turn called
# a tool that can leave work running. lane_tasks then says whether it did.
_TURN_ENDED = "turn ended after a background-capable tool"
# A gate that did not run. GitHub counts these as passed.
_NOT_RUN = {"SKIPPED", "NEUTRAL"}
EXIT = {"yes": 0, "no": 1, "unknown": 3}
# Between two looks at a golem that still works.
POLL_SECONDS = 5


@dataclass(frozen=True)
class Options:
    # Issues that may stay open: the PR only contributes to them.
    allow_open: frozenset[int] = frozenset()
    # The repository runs no CI on a PR.
    no_ci: bool = False
    # Seconds to wait, once the PR merged, for its issues to close, and then again
    # for the golem to end its turn.
    wait: float = 0
    # An operator looked: no process of this golem is left. It has no effect on a
    # golem with a tmux session.
    session_ended: bool = False


@dataclass
class Verdict:
    facts: dict[str, object] = field(default_factory=dict)
    reasons: list[str] = field(default_factory=list)
    unknown: list[str] = field(default_factory=list)

    @property
    def safe(self) -> str:
        if self.reasons:
            return "no"
        return "unknown" if self.unknown else "yes"

    @property
    def code(self) -> int:
        return EXIT[self.safe]

    def lines(self) -> list[str]:
        return [
            *(f"{key}={value}" for key, value in self.facts.items()),
            f"safe={self.safe}",
            f"reasons={','.join(self.reasons) or 'none'}",
            f"unknown={'; '.join(self.unknown) or 'none'}",
        ]


def ci_word(checks: dict | None, gate: str) -> str:
    """What the checks on the PR's head prove about the full CI.

    With tiered CI only the merge gate of the PR's own run says that every leg
    ran (ci-full-run.sh): a green one from another event does not count, and
    neither does a green leg or a skipped gate. Without a gate every check has to pass.
    """
    if not gate:
        word = tl.ci_state(checks, "", "")
        if word == "passing" and all(
            node.get("conclusion") in _NOT_RUN for node in checks["nodes"]
        ):
            return "none"
        return word
    if not checks or not checks["nodes"]:
        return "none"
    if checks["totalCount"] > len(checks["nodes"]):
        return "unknown"
    found = [
        tl.outcome(node)
        for node in tl.latest(checks["nodes"])
        if tl.check_name(node) == gate
        and node.get("conclusion") not in _NOT_RUN
        and ((node.get("checkSuite") or {}).get("workflowRun") or {}).get("event")
        == "pull_request"
    ]
    if not found:
        return "no-gate"
    # Two workflows can name a job alike; every one has to pass.
    return next((o for o in ("failing", "pending") if o in found), "passing")


def _worktree(env: Env, issue: int, pull: lf.Pull | None, out: Verdict) -> None:
    path = env.worktree(issue)
    if not path.exists():
        out.facts["worktree"] = "absent"
        return
    out.facts["worktree"] = path
    top = env.git(path, "rev-parse", "--show-toplevel")
    # A directory that lost its .git gets the answer of the main checkout.
    if top.rc != 0 or Path(top.out.strip()).resolve() != path.resolve():
        out.unknown.append(f"worktree: git does not read {path} as a worktree")
        return
    head = env.git(path, "rev-parse", "HEAD")
    if head.rc != 0:
        out.unknown.append(f"worktree: git failed ({head.why})")
        return
    out.facts["worktree_head"] = head.out.strip()
    try:
        out.facts["dirty"], out.facts["ignored"] = lane_tree.look(env, path)
    except LaneError as exc:
        out.unknown.append(f"worktree: {exc}")
        return
    if out.facts["dirty"]:
        out.reasons.append("worktree-dirty")
    if pull and head.out.strip() != pull.head:
        out.reasons.append("worktree-other-head")


def _local_branch(env: Env, issue: int, pull: lf.Pull, out: Verdict) -> None:
    """Teardown deletes this branch, also when the worktree is already gone."""
    ref = f"refs/heads/{env.branch(issue)}"
    done = env.git(env.root, "for-each-ref", "--format=%(objectname)", ref)
    if done.rc != 0:
        out.unknown.append(f"local branch: git failed ({done.why})")
        return
    tip = done.out.strip()
    out.facts["local_branch"] = tip or "absent"
    if tip and tip != pull.head:
        out.reasons.append("local-branch-other-head")


def _look(env: Env, issue: int) -> tuple[str, list[str]]:
    """What a golem does, and the tasks it still has.

    Only an ended turn with no task left is finished. An API error is not: the
    golem stopped in the middle of something.
    """
    done = env.script("golem-transcript-liveness.sh", env.worktree(issue))
    word = done.out.strip()
    if done.rc == 0 and word in ("working", "background"):
        return word, []
    if done.rc == 0 and word != "idle":
        raise LaneError(f"its last turn did not end normally ({one_line(word)})")
    if done.rc != 0 and _TURN_ENDED not in done.err:
        raise LaneError(done.why)
    tasks = lane_tasks.read(env.worktree(issue))
    if tasks is None:
        raise LaneError("cannot read its transcripts")
    if running := tasks.running(time.time()):
        return "background", running
    # A message or a notification came, and the golem has not answered yet.
    return ("idle" if tasks.ended else "working"), []


def _session(env: Env, issue: int, options: Options, wait: float, out: Verdict) -> None:
    """Teardown kills the session, and a golem still has steps after its merge.

    A golem without a tmux session gets the same look: somebody may have resumed
    it by hand, or its tmux server is one that this shell does not see.
    """
    deadline = time.monotonic() + wait
    live = False
    try:
        live = issue in live_golems(env)
        if not live and (options.session_ended or not env.worktree(issue).exists()):
            out.facts["session"] = "none"
            return
        while True:
            word, running = _look(env, issue)
            if word == "idle" or time.monotonic() >= deadline:
                break
            time.sleep(POLL_SECONDS)
    except LaneError as exc:
        out.facts["session"] = "live" if live else "not-in-tmux"
        out.unknown.append(f"session: {exc}")
        return
    out.facts["session"] = word
    if running:
        out.facts["tasks"] = one_line(",".join(running))
    if word != "idle":
        out.reasons.append("golem-busy")
    elif question := lane_asking.pending(env.worktree(issue)):
        out.facts["asks"] = one_line(question.text)
        out.reasons.append("golem-asking")


def _woke_up(env: Env, issue: int, out: Verdict) -> None:
    """Look once more: a golem can start again while the rest is read."""
    if out.facts.get("session") != "idle" or out.reasons or out.unknown:
        return
    try:
        out.facts["session"] = _look(env, issue)[0]
    except LaneError as exc:
        out.unknown.append(f"session: {exc}")
    if out.facts["session"] != "idle":
        out.reasons.append("golem-busy")


def _issues(env: Env, issue: int, options: Options, wait: float, out: Verdict) -> None:
    done = env.script(
        "tracks.sh",
        *("--status-dir", env.status_dir, "check-closed", issue, "--wait", int(wait)),
        timeout=wait + 120,
    )
    named = done.value("open")
    try:
        # 0 and 1 are its answers, and both name the open issues; a crash is 1 too.
        if done.rc not in (0, 1):
            raise ValueError
        left = set() if named == "none" else numbers(named)
    except ValueError:
        out.unknown.append(f"issues: {done.why}")
        return
    out.facts["issues_closed"] = done.value("closed")
    out.facts["issues_open"] = named
    if left - options.allow_open:
        out.reasons.append("issue-open")


def check(env: Env, forge: tm.GitHub, issue: int, options: Options) -> Verdict:
    out = Verdict(facts={"golem": f"golem-{issue}"})
    branch = None
    try:
        branch = lf.read_branch(forge, issue)
    except tm.MetaError as exc:
        out.unknown.append(f"forge: {one_line(str(exc))}")
    pull = branch.pull if branch else None
    if pull:
        out.facts |= {
            "pr": pull.number,
            "pr_state": pull.state,
            "pr_head": pull.head,
            "merge_commit": pull.merge_commit or "none",
        }
        if pull.state != "merged":
            out.reasons.append(f"pr-{pull.state}")
    elif branch:
        out.facts["pr"] = "none"
        out.reasons.append("pr-none")
    merged = pull is not None and pull.state == "merged"
    # Nothing is about to close the issues of a PR that is not merged.
    wait = options.wait if merged else 0
    _issues(env, issue, options, wait, out)
    # A wait of its own: an issue that may stay open uses up the first one.
    _session(env, issue, options, wait, out)
    # After the waits, so that a commit made during them is seen.
    _worktree(env, issue, pull, out)
    if pull:
        _local_branch(env, issue, pull, out)
    if pull:
        word = ci_word(pull.checks, env.gate)
        out.facts["ci"] = word
        if word == "unknown":
            out.unknown.append("ci: the head has more checks than one page")
        elif word != "passing" and not (word == "none" and options.no_ci):
            out.reasons.append(f"ci-{word}")
    if branch:
        out.facts["branch"] = "present" if branch.exists else "gone"
        if branch.exists:
            out.reasons.append("branch-present")
    _woke_up(env, issue, out)
    return out


def report(verdict: Verdict) -> int:
    print("\n".join(verdict.lines()))
    return verdict.code


def numbers(text: str) -> frozenset[int]:
    """The issues of a `--allow-open 12,#13` value."""
    refs: Iterable[str] = (ref.strip().lstrip("#") for ref in text.split(","))
    found = frozenset(int(ref) for ref in refs)
    if not all(n > 0 for n in found):
        raise ValueError(text)
    return found
