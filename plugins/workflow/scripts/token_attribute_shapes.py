"""token_attribute_shapes -- what kind of Bash output fills a golem's window.

`bash-class` says how much Bash output came from reads. This says WHAT was read,
counting only the work before the pull request is opened, which is when a golem's
context window fills up (#1080).

Scope: one worktree per project directory named `...issue-<N>`, and only if a
session there ran `gh pr create`, `glab mr create`, or the `glab api` call that opens
an MR. Everything before the first such call counts, over all the worktree's sessions,
since a handoff splits one issue across several.

--since/--until select whole WORKTREES, by when they opened their PR. The other
reports select turns, but half a worktree would lower its per-worktree figure and
make two windows incomparable.

Limits. A call gets one shape from its command text. A call whose parts print
different shapes is `mixed`, because the transcript does not say which part
printed what, so the other shares run low. A search beside a dump is
not `mixed`: it takes the dump's shape, since searches print little next to one.
`skill-docs` counts any read of a skill or agent file, including
one the session was editing.

The text is read, not run, so some calls are credited with output they did not
print. A redirect on a whole group or loop (`{ cat f; } > o`), or at the end of a
pipe (`cat f | sort > o`), does not reach the commands before it. Output captured
by `$( ... )` or backticks counts as shown. A pipe into a counter
(`cat f | wc -l`) keeps the shape of what was counted. A `cd` inside `( ... )`
also applies to what follows it. And a file named only by `<` is not seen.
A program passed as text (`bash -c '...'`, `python3 -c '...'`) or on standard input
is not read, so its output is `other`. Nor is a command inside more than MAX_DEPTH
nested `xargs` or `find -exec`.

Runtime: Python 3.11+. Imported by the token-attribute.py CLI.
"""

from __future__ import annotations

import collections
import datetime
import pathlib
import posixpath
import re
import sys

from bash_segments import MAX_DEPTH, split_commands
from token_attribute_engine import (
    CHARS_PER_TOKEN,
    SHELL_PREFIXES,
    VALUE_FLAGS,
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
_DECLARERS = frozenset("export local declare readonly typeset".split())
_PRINTS_LITTLE = _DECLARERS | frozenset(
    "cd echo printf true false : set unset mkdir touch rm mv cp chmod test"
    " [ [[ exit return sleep wait for case esac fi done } trap source ."
    " read shift break continue pushd popd tr".split()
)
_READERS = frozenset(
    "cat head tail less more bat nl sed awk jq sort uniq cut column tac".split()
)
# Their first operand is a program or a pattern, not a file.
_SCRIPT_FIRST = frozenset("sed awk jq grep egrep fgrep rg ag".split())
_SEARCHERS = frozenset("grep egrep fgrep rg ag find fd ls tree wc du".split())
_SHELLS = frozenset("bash sh zsh".split())
_INTERPRETERS = _SHELLS | frozenset("python python3 node".split())
_INTERPRETER_VALUES = frozenset(
    "--rcfile --init-file --require --import --loader --conditions -r -C"
    " --check-hash-based-pycs".split()
)
_NODE_INLINE = frozenset("-e -p -pe --eval --print".split())
# Python's switches can share a dash: `-Im pytest`, `-Wignore`, `-uc '...'`.
_PYTHON_FLAG = re.compile(r"-[^-cmWX]*([cmWX])(.*)", re.DOTALL)
_EXEC_FLAGS = {
    "find": frozenset("-exec -execdir".split()),
    "fd": frozenset("-x -X --exec --exec-batch".split()),
}
_FIND_PRINTS = frozenset("-print -print0 -printf -ls".split())
_GREPS = frozenset("grep egrep fgrep rg ag".split())
_GREP_VALUES = frozenset(
    "-e -f -A -B -C -m --regexp --file --include --exclude --exclude-dir".split()
)
# The flags that take the next word as their value, per command. The same letter
# is a bare switch elsewhere: `tail -f FILE` and `cat -A FILE` name a file.
_READER_VALUES = {
    "head": frozenset("-n -c --lines --bytes".split()),
    "tail": frozenset("-n -c -s --lines --bytes --pid".split()),
    "sed": frozenset("-e -f -l --expression --file".split()),
    "awk": frozenset("-f -v -F --file --assign --field-separator".split()),
    "jq": frozenset(
        "-f -L --from-file --indent --arg --argjson --slurpfile --rawfile".split()
    ),
    "sort": frozenset("-k -t -o -S -T".split()),
    "uniq": frozenset("-f -s -w".split()),
    "cut": frozenset("-d -f -c -b".split()),
    "nl": frozenset("-b -d -f -h -i -l -n -s -v -w".split()),
    "column": frozenset("-c -s -o -N".split()),
    "bat": frozenset("-l -r -H --language --line-range --style --theme".split()),
    "grep": _GREP_VALUES | {"-d", "-D"},
    "egrep": _GREP_VALUES,
    "fgrep": _GREP_VALUES,
    "rg": _GREP_VALUES | {"-g", "-t", "-T", "-M", "-j", "-d", "--glob", "--type"},
    "ag": frozenset("-A -B -C -m -G".split()),
}
_TWO_VALUES = frozenset("--arg --argjson --slurpfile --rawfile".split())
_SCRIPT_FLAGS = frozenset("-e -f --expression --regexp --file --from-file".split())
# `-i`, `-i.bak`, `-ni`, but not `-es/i/j/`, where the `i` is in the script.
_SED_IN_PLACE = re.compile(r"-[nErsuz]*i|--in-place(=|$)")

# Commands that run the rest of their line, with their value-taking flags.
_WRAPPERS = {
    "env": frozenset("-u -C --unset --chdir".split()),
    "sudo": frozenset("-u -g -C -D -h -p".split()),
    "timeout": frozenset("-k -s --kill-after --signal".split()),
    "bounded_run": frozenset(),  # the function bin/bounded-run.sh defines
    "xargs": frozenset("-a -d -E -I -L -n -P -s".split()),
}
_TAKES_DURATION = frozenset("timeout bounded_run".split())
_FORGE_VALUES = frozenset("-R --repo".split())

# A longer value is cut. `a=$a$a` doubles its value each time, so 30 of them in
# one odd command would otherwise need gigabytes.
MAX_VALUE = 1024

_TEST_TOOLS = frozenset(
    "pytest shellcheck ruff rumdl typos dprint taplo shfmt lefthook".split()
)
# With one of these a diff prints a line per file, not the change.
_DIFF_SUMMARY = frozenset(
    "--stat --shortstat --numstat --dirstat --summary --compact-summary --raw"
    " --name-only --name-status --quiet --check --no-patch -s".split()
)
_PATCH = frozenset("-p -u --patch".split())
_TEST_SCRIPT = re.compile(r"(^|/)(run-all\.sh|tests/[^\s]*\.(sh|mjs|py))$")
_JUST_TESTS = re.compile(r"(test|lint|validate|pytest)")
_SCAN_SCRIPT = re.compile(
    r"(^|/)(pre-review-gates\.sh|patterns\.(sh|py)|plan-lens\.sh|split-verify\.\w+)$"
)
_SKILL_DOC = re.compile(r"(^|/)(skills|agents)/.*\.md$")
_SOURCE_BRANCH = re.compile(r"(-[fF]|--(raw-)?field=)?source_branch=")
_CAPTURED = re.compile(r"(^|/)tool-results/|\.(log|output)$")


def _skip_flags(args: list[str], value_flags: frozenset[str]) -> list[str]:
    """`args` from its first operand on."""
    index = 0
    while index < len(args) and args[index].startswith("-"):
        index += 2 if args[index] in value_flags else 1
    return args[index:]


def opens_pr(command: str) -> bool:
    """Whether `command` opens a pull or merge request.

    A mention in a heredoc is not one, nor is asking for help or a dry run.
    """
    for segment in split_commands(command):
        words = _strip_prefixes(segment.words)
        noun = {"gh": "pr", "glab": "mr"}.get(words[0] if words else "")
        if noun is None or {"--help", "-h", "--dry-run"} & set(words):
            continue
        rest = _skip_flags(words[1:], _FORGE_VALUES)
        if rest[:1] == [noun]:
            verb = _skip_flags(rest[1:], _FORGE_VALUES)[:1]
            if verb in (["create"], ["new"]):
                return True
        if words[0] == "glab" and rest[:1] == ["api"] and _creates_mr(rest[1:]):
            return True
    return False


def _creates_mr(args: list[str]) -> bool:
    """Whether `glab api` arguments create a merge request (#1954).

    A list of MRs has the same path, but sends no `source_branch`, or sends it as a
    filter with an explicit GET.
    """
    for index, arg in enumerate(args):
        method = "".join(args[index : index + 2]) if arg in ("-X", "--method") else arg
        if method.replace("=", "").upper() in ("-XGET", "--METHODGET"):
            return False
    return any(a.endswith("/merge_requests") for a in args) and any(
        _SOURCE_BRANCH.match(a) for a in args
    )


def _strip_prefixes(words: list[str]) -> list[str]:
    """Drop leading keywords, assignments and wrappers such as `command`.

    `xargs` stays, because its command reads files that the line does not name.
    """
    while words:
        head = posixpath.basename(words[0])
        if head in _WRAPPERS and head != "xargs":
            words = _skip_flags(words[1:], _WRAPPERS[head])
            if head in _TAKES_DURATION:
                words = words[1:]
        elif words[0] in _KEYWORDS or words[0] in SHELL_PREFIXES:
            words = words[1:]
        elif _ASSIGNMENT.fullmatch(words[0]):
            words = words[1:]
        else:
            break
    return words


def _path_shape(path: str) -> str:
    if _CAPTURED.search(path):
        return "captured-output"
    if _SKILL_DOC.search(path):
        return "skill-docs"
    return "file-reads"


def _value_flag(arg: str, value_flags: frozenset[str]) -> tuple[str, bool]:
    """The value-taking flag in `arg`, and whether its value is attached.

    `-nePAT` is `-n -e PAT` and `--file=F` is `--file F`. Empty when `arg` has none.
    """
    if arg.startswith("--"):
        name, equals, _value = arg.partition("=")
        return (name if name in value_flags else ""), bool(equals)
    for index, letter in enumerate(arg[1:], start=2):
        if f"-{letter}" in value_flags:
            return f"-{letter}", index < len(arg)
    return "", False


def _operands(head: str, args: list[str]) -> list[str]:
    """The file operands of a reader or grep; empty when it reads a pipe."""
    found: list[str] = []
    script_given = False
    value_flags = _READER_VALUES.get(head, frozenset())
    index = 0
    while index < len(args):
        arg = args[index]
        index += 1
        if arg == "--":
            found += args[index:]
            break
        if not arg.startswith("-"):
            found.append(arg)
            continue
        flag, attached = _value_flag(arg, value_flags)
        script_given = script_given or flag in _SCRIPT_FLAGS
        if flag and not attached:
            index += 2 if flag in _TWO_VALUES else 1
    if head in _SCRIPT_FIRST and not script_given:
        found = found[1:]
    return found


def _git_shapes(args: list[str]) -> set[str]:
    """A whole diff, a file at a revision, a search, or anything else git prints."""
    subcommand, *rest = _skip_flags(args, VALUE_FLAGS["git"]) or [""]
    flags = {arg.split("=")[0] for arg in rest}
    if subcommand == "log":
        patch = _PATCH & flags or any(a[:2] == "-L" for a in rest)
        return {"git-diff"} if patch else {"other"}
    if subcommand == "grep":
        return {"search"}
    if subcommand not in ("diff", "show"):
        return {"other"}
    if _DIFF_SUMMARY & flags and not _PATCH & flags:
        return {"other"}
    if subcommand == "show":
        files = [a.partition(":")[2] for a in rest if ":" in a and a[0] != "-"]
        if files:
            return {_path_shape(path) for path in files}
    return {"git-diff"}


def _edits_in_place(head: str, args: list[str]) -> bool:
    return head == "sed" and any(_SED_IN_PLACE.match(a) for a in args)


def _xargs_shapes(args: list[str], cwd: str, depth: int) -> set[str]:
    """What the command xargs runs prints. The files it reads are not named.

    `depth` counts the `xargs` and `find -exec` around this one. That command can be
    another of them, so without a limit one odd line raises RecursionError.
    """
    if depth >= MAX_DEPTH:
        return {"other"}
    words = _strip_prefixes(_skip_flags(args, _WRAPPERS["xargs"]))
    if not words:
        return set()
    head = posixpath.basename(words[0])
    if _edits_in_place(head, words[1:]):
        return set()
    shapes = _segment_shapes(words, cwd, depth + 1)
    if not shapes and head in _READERS:
        return {"file-reads"}
    return {"search"} if not shapes and head in _SEARCHERS else shapes


def _exec_shapes(head: str, args: list[str], cwd: str, depth: int) -> set[str]:
    """What a `find` or `fd` that runs a command on each match prints."""
    shapes: set[str] = set()
    index = 0
    while index < len(args):
        arg = args[index]
        index += 1
        if arg in _EXEC_FLAGS[head]:
            start = index
            while index < len(args) and args[index] not in (";", "+"):
                index += 1
            shapes |= _xargs_shapes(args[start:index], cwd, depth)
        elif head == "find" and arg in _FIND_PRINTS:
            shapes.add("search")
    return shapes


def _interpreter_shapes(head: str, args: list[str]) -> set[str]:
    """The shape of the script or module an interpreter runs."""
    index = 0
    while index < len(args) and args[index].startswith(("-", "+")):
        flag = args[index]
        index += 1
        if flag == "--" or (flag == "-" and head in _SHELLS):
            break
        if flag == "-":
            return {"other"}  # the program is on standard input
        if flag in _INTERPRETER_VALUES:
            index += 1
        elif flag.startswith("--") and flag not in _NODE_INLINE:
            continue
        elif head in _SHELLS:
            if "c" in flag or "s" in flag:
                return {"other"}
            index += flag.count("o") + flag.count("O")  # `-euo pipefail`
        elif head == "node":
            if flag in _NODE_INLINE:
                return {"other"}
        elif match := _PYTHON_FLAG.match(flag):
            letter, attached = match.groups()
            if letter == "c":
                return {"other"}
            if letter == "m":
                return _program_shape(attached or "".join(args[index : index + 1]))
            index += not attached
    return _program_shape(args[index]) if index < len(args) else {"other"}


def _segment_shapes(words: list[str], cwd: str, depth: int) -> set[str]:
    """The shapes one simple command can print; empty when it prints little."""
    head = posixpath.basename(words[0])
    args = words[1:]
    if words[0] in _PRINTS_LITTLE or head == "tee":
        return set()  # tee reprints what another command wrote
    if _edits_in_place(head, args):
        return set()  # it edits the file and prints nothing
    if head == "xargs":
        return _xargs_shapes(args, cwd, depth)
    if head in _INTERPRETERS:
        return _interpreter_shapes(head, args)
    if _EXEC_FLAGS.get(head, frozenset()) & set(args):
        return _exec_shapes(head, args, cwd, depth)
    if head in ("uv", "uvx", "npx"):
        ran_test = any(posixpath.basename(a) in _TEST_TOOLS for a in args)
        return {"tests-and-lint"} if ran_test else {"other"}
    if head == "just":
        ran_test = any(_JUST_TESTS.match(a) for a in args)
        return {"tests-and-lint"} if ran_test else {"other"}
    if head == "git":
        return _git_shapes(args)
    if head in ("gh", "glab"):
        return {"gh"}
    if head in _READERS or head in _SEARCHERS:
        paths = [posixpath.join(cwd, p) for p in _operands(head, args)]
        if head in _SEARCHERS:
            if head in _GREPS and any(_CAPTURED.search(p) for p in paths):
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
    `cd skills/x && cat a.md` is seen as a skill-doc read. A command whose own
    stdout is redirected prints nothing here, and _WEAK_SHAPES give way to any other.
    """
    cwd = ""
    variables: dict[str, str] = {}

    def resolve(word: str) -> str:
        return _VARIABLE.sub(
            lambda m: variables.get(m.group(1) or m.group(2), m.group(0)), word
        )

    shapes: set[str] = set()
    for segment in split_commands(command):
        words = [resolve(word) for word in segment.words]
        for name, value in _assignments(words):
            variables[name] = value[:MAX_VALUE]
        words = _strip_prefixes(words)
        if not words:
            continue
        if words[0] == "cd":
            cwd = posixpath.join(cwd, words[1]) if len(words) > 1 else ""
        elif words[0] == "for" and words[2:3] == ["in"] and len(words) > 3:
            variables[words[1]] = words[3][:MAX_VALUE]
        elif not segment.hides_stdout:
            shapes |= _segment_shapes(words, cwd, 0)

    strong = shapes.difference(_WEAK_SHAPES)
    if len(strong) > 1:
        return "mixed"
    if strong:
        return strong.pop()
    return "search" if "search" in shapes else "other"


def _assignments(words: list[str]) -> list[tuple[str, str]]:
    """The variables a command sets, as in `A=1 cmd` or `then export A=1 B=2`."""
    found = []
    declares = False
    for word in words:
        assigned = _ASSIGNMENT.fullmatch(word)
        if assigned:
            found.append((assigned.group(1), assigned.group(2)))
        elif word in _DECLARERS:
            declares = True
        elif word not in _KEYWORDS and not (declares and word.startswith("-")):
            break
    return found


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
        counted: set[str] = set()  # session files can repeat a call
        for turn in turns:
            for call_id, command in _bash_calls(turn):
                if call_id in counted:
                    continue
                if call_id:
                    counted.add(call_id)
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
