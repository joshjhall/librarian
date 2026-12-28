"""token_attribute_shapes -- what kind of Bash output fills a golem's window.

`bash-class` says how much Bash output came from reads. This says WHAT was read,
counting only the work before the pull request is opened, which is when a golem's
context window fills up (#1080).

Scope: one worktree per project directory named `...issue-<N>`, and only if a
session there ran `gh pr create`. Everything before the first such call counts,
over all the worktree's sessions, since a handoff splits one issue across several.

--since/--until select whole WORKTREES, by when they opened their PR. The other
reports select turns, but half a worktree would lower its per-worktree figure and
make two windows incomparable.

Limits. A call gets one shape from its command text. A call whose parts print
different shapes is `mixed`, because the transcript does not say which part
printed what, so every other share is a lower bound. A search beside a dump is
not `mixed`: it takes the dump's shape, since searches print little next to one.
`skill-docs` counts any read of a skill or agent file, including
one the session was editing.

Runtime: Python 3.11+. Imported by the token-attribute.py CLI.
"""

from __future__ import annotations

import collections
import datetime
import pathlib
import posixpath
import re
import sys

from bash_segments import split_commands
from token_attribute_engine import (
    CHARS_PER_TOKEN,
    SHELL_PREFIXES,
    Window,
    _model_of,
    _text_of,
    _window_start,
    emit,
    iter_turns,
    main_sessions,
)

SHAPES = (
    "skill-docs",
    "file-reads",
    "captured-output",
    "tests-and-lint",
    "git-diff",
    "scans",
    "gh",
    "search",
    "mixed",
    "other",
)

# These name a call only when it ran nothing else that prints.
_WEAK_SHAPES = ("search", "other")

_WORKTREE_DIR = re.compile(r"issue-\d+$")
_ASSIGNMENT = re.compile(r"([A-Za-z_]\w*)=(.*)", re.DOTALL)
_VARIABLE = re.compile(r"\$(?:\{(\w+)\}|(\w+))")

_KEYWORDS = frozenset("do then else elif if while until ! { time".split())
_PRINTS_LITTLE = frozenset(
    "cd echo printf true false : export set unset mkdir touch rm mv cp chmod test"
    " [ [[ exit return sleep wait for case esac fi done } trap source . local"
    " read shift break continue pushd popd".split()
)
_READERS = frozenset(
    "cat head tail less more bat nl sed awk jq sort uniq cut tr column tac".split()
)
# Their first operand is a program or a pattern, not a file.
_SCRIPT_FIRST = frozenset("sed awk jq tr grep egrep fgrep rg ag".split())
_SEARCHERS = frozenset("grep egrep fgrep rg ag find fd ls tree wc du".split())
# The rest of the pipeline's plumbing: it reprints what another command wrote.
_FILTERS = frozenset("tee xargs".split())
_INTERPRETERS = frozenset("bash sh zsh python python3 node".split())
_READER_VALUE_FLAGS = frozenset(
    "-n -c -e -f -A -B -C -m -d -k -F -v --arg --argjson --include --exclude".split()
)
# For these commands the flag is a bare switch, so it consumes nothing.
_BARE_SWITCHES = {
    "sed": frozenset("-n".split()),
    "cat": frozenset("-n -e -v".split()),
    "grep": frozenset("-n -c -v -F".split()),
    "egrep": frozenset("-n -c -v".split()),
    "fgrep": frozenset("-n -c -v".split()),
    "rg": frozenset("-n -c -v -F".split()),
    "sort": frozenset("-n -c -f -d".split()),
    "uniq": frozenset("-c -d".split()),
    "jq": frozenset("-n -c -e".split()),
    "tr": frozenset("-d -c".split()),
}

_TEST_TOOLS = frozenset(
    "pytest shellcheck ruff rumdl typos dprint taplo shfmt lefthook".split()
)
# With one of these a diff prints a line per file, not the change.
_DIFF_SUMMARY = frozenset(
    "--stat --shortstat --numstat --name-only --name-status --quiet --check".split()
)
_TEST_SCRIPT = re.compile(r"(^|/)(run-all\.sh|tests/[^\s]*\.(sh|mjs|py))$")
_JUST_TESTS = re.compile(r"(test|lint|validate|pytest)")
_SCAN_SCRIPT = re.compile(
    r"(^|/)(pre-review-gates\.sh|patterns\.(sh|py)|plan-lens\.sh|split-verify\.\w+)$"
)
_SKILL_DOC = re.compile(r"(^|/)(skills|agents)/.*\.md$")
_CAPTURED = re.compile(r"(^|/)(tool-results|tasks)/|\.(log|output)$")


def opens_pr(command: str) -> bool:
    """Whether `command` runs `gh pr create`. A mention in a heredoc is not one."""
    return any(
        _strip_prefixes(words)[:3] == ["gh", "pr", "create"]
        for words, _writes in split_commands(command)
    )


def _strip_prefixes(words: list[str]) -> list[str]:
    """Drop leading keywords, assignments and wrappers such as `command`."""
    while words:
        if words[0] in _KEYWORDS or words[0] in SHELL_PREFIXES:
            words = words[1:]
        elif _ASSIGNMENT.fullmatch(words[0]):
            words = words[1:]
        elif words[0] == "timeout":
            words = words[1:]
            while words and words[0].startswith("-"):
                words = words[2 if words[0] in ("-k", "-s") else 1 :]
            words = words[1:]  # the duration
        else:
            break
    return words


def _path_shape(path: str) -> str:
    if _CAPTURED.search(path):
        return "captured-output"
    if _SKILL_DOC.search(path):
        return "skill-docs"
    return "file-reads"


def _operands(head: str, args: list[str]) -> list[str]:
    """The file operands of a reader or searcher; empty when it reads a pipe."""
    found: list[str] = []
    script_given = False
    bare = _BARE_SWITCHES.get(head, frozenset())
    index = 0
    while index < len(args):
        arg = args[index]
        if arg in ("-e", "-f") and head in _SCRIPT_FIRST and arg not in bare:
            script_given = True
        if arg in _READER_VALUE_FLAGS and arg not in bare:
            index += 2
            continue
        if not arg.startswith("-"):
            found.append(arg)
        index += 1
    if head in _SCRIPT_FIRST and not script_given:
        found = found[1:]
    return found


def _segment_shapes(words: list[str], cwd: str) -> set[str]:
    """The shapes one simple command can print; empty when it prints little."""
    head = posixpath.basename(words[0])
    args = words[1:]
    if words[0] in _PRINTS_LITTLE or head in _FILTERS:
        return set()
    if head in _INTERPRETERS:
        script = next((a for a in args if not a.startswith("-")), "")
        if "pytest" in args:
            return {"tests-and-lint"}
        if not script or "-c" in args:
            return {"other"}
        return _program_shape(script)
    if head in ("uv", "uvx", "npx"):
        ran_test = any(posixpath.basename(a) in _TEST_TOOLS for a in args)
        return {"tests-and-lint"} if ran_test else {"other"}
    if head == "just":
        ran_test = any(_JUST_TESTS.match(a) for a in args)
        return {"tests-and-lint"} if ran_test else {"other"}
    if head == "git":
        whole_diff = {"diff", "show"} & set(args[:4]) and not _DIFF_SUMMARY & set(args)
        return {"git-diff"} if whole_diff else {"other"}
    if head == "gh":
        return {"gh"}
    if head in _READERS or head in _SEARCHERS:
        paths = [posixpath.join(cwd, p) for p in _operands(head, args)]
        if head in _SEARCHERS:
            if any(_CAPTURED.search(p) for p in paths):
                return {"captured-output"}
            # A grep with no file filters a pipe, unless it walks the tree.
            walks = head not in ("grep", "egrep", "fgrep", "wc") or any(
                re.match(r"-\w*[rR]", a) or a == "--recursive" for a in args
            )
            return {"search"} if paths or walks else set()
        return {_path_shape(p) for p in paths}
    return _program_shape(words[0])


def _program_shape(path: str) -> set[str]:
    if _SCAN_SCRIPT.search(path):
        return {"scans"}
    if _TEST_SCRIPT.search(path) or posixpath.basename(path) in _TEST_TOOLS:
        return {"tests-and-lint"}
    return {"other"}


def classify_shape(command: str) -> str:
    """The one shape in SHAPES that `command`'s output belongs to.

    Follows `cd DIR`, `NAME=value` and the first item of a `for`, so that
    `cd skills/x && cat a.md` is seen as a skill-doc read. A command redirected
    into a file prints nothing here, and _WEAK_SHAPES give way to any other.
    """
    cwd = ""
    variables: dict[str, str] = {}

    def resolve(word: str) -> str:
        return _VARIABLE.sub(
            lambda m: variables.get(m.group(1) or m.group(2), m.group(0)), word
        )

    shapes: set[str] = set()
    for raw_words, writes_file in split_commands(command):
        words = [resolve(word) for word in raw_words]
        for word in words:
            assigned = _ASSIGNMENT.fullmatch(word)
            if assigned is None:
                break
            variables[assigned.group(1)] = assigned.group(2)
        words = _strip_prefixes(words)
        if not words:
            continue
        if words[0] == "cd":
            cwd = posixpath.join(cwd, words[1]) if len(words) > 1 else ""
        elif words[0] == "for" and words[2:3] == ["in"] and len(words) > 3:
            variables[words[1]] = words[3]
        elif not writes_file:
            shapes |= _segment_shapes(words, cwd)

    strong = shapes.difference(_WEAK_SHAPES)
    if len(strong) > 1:
        return "mixed"
    if strong:
        return strong.pop()
    return "search" if "search" in shapes else "other"


def _bash_calls(turn: dict) -> list[tuple[str, str]]:
    """The (tool_use id, command) of each Bash call in a turn."""
    calls = []
    for block in turn["blocks"]:
        if block.get("type") == "tool_use" and block.get("name") == "Bash":
            command = (block.get("input") or {}).get("command", "")
            calls.append((block.get("id"), command if isinstance(command, str) else ""))
    return calls


def _pre_pr_turns(
    sessions: list[pathlib.Path], tz: datetime.tzinfo, window: Window
) -> list[dict]:
    """A worktree's turns before its first `gh pr create`.

    Empty when it never opened one, or opened it outside the window.
    """
    turns = [turn for path in sessions for turn in iter_turns(path, tz)]
    opened = [
        turn["timestamp"]
        for turn in turns
        if turn["timestamp"] and any(opens_pr(c) for _id, c in _bash_calls(turn))
    ]
    if not opened or not window.contains(min(opened)):
        return []
    return [t for t in turns if t["timestamp"] and t["timestamp"] < min(opened)]


def cmd_bash_shape(root: pathlib.Path, tz: datetime.tzinfo, window: Window) -> int:
    """Bash output before the pull request, by shape, per model."""
    by_project: dict[pathlib.Path, list[pathlib.Path]] = collections.defaultdict(list)
    for jsonl in main_sessions(root):
        if _WORKTREE_DIR.search(jsonl.parent.name):
            by_project[jsonl.parent].append(jsonl)

    per_key: dict[tuple, dict[str, int]] = collections.defaultdict(
        lambda: {"calls": 0, "chars": 0}
    )
    worktrees: dict[str, set] = collections.defaultdict(set)
    kept: list[dict] = []

    for project, sessions in sorted(by_project.items()):
        turns = _pre_pr_turns(sessions, tz, window)
        kept.extend(turns)
        results = {
            block["tool_use_id"]: len(_text_of(block))
            for turn in turns
            for block in turn["blocks"]
            if block.get("type") == "tool_result" and block.get("tool_use_id")
        }
        for turn in turns:
            for call_id, command in _bash_calls(turn):
                model = _model_of(turn)
                worktrees[model].add(project)
                entry = per_key[(model, classify_shape(command))]
                entry["calls"] += 1
                entry["chars"] += results.get(call_id, 0)

    if not per_key:
        print(
            f"token-attribute: no worktree under {root} ran Bash and then opened a"
            " pull request in this window.",
            file=sys.stderr,
        )
        return 3

    start_key = _window_start(kept, window)
    rows = []
    for model in sorted(worktrees):
        total = sum(e["chars"] for (m, _s), e in per_key.items() if m == model)
        count = len(worktrees[model])
        for shape in SHAPES:
            entry = per_key.get((model, shape), {"calls": 0, "chars": 0})
            tokens = entry["chars"] // CHARS_PER_TOKEN
            share = round(100.0 * entry["chars"] / total, 1) if total else 0.0
            rows.append(
                [
                    start_key,
                    model,
                    shape,
                    count,
                    entry["calls"],
                    tokens,
                    tokens // count,
                    share,
                ]
            )
    emit(
        [
            "window_start",
            "model",
            "shape",
            "worktrees",
            "calls",
            "result_tokens",
            "tokens_per_worktree",
            "token_share_pct",
        ],
        rows,
        "bash-shape (Bash output before the pull request)",
        window,
    )
    return 0
