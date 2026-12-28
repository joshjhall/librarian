#!/usr/bin/env python3
"""github-runs — parse raw `gh api .../actions/runs` JSON for wait-merged.sh (#1433).

wait-merged.sh waits for the post-merge pipeline: every GitHub Actions run on
the MERGE commit (the deploy). Its bash loop (wait-loop.sh) owns the clock, the
bounded `gh` calls and the ci-wait-timeout.sh verdicts; every JSON parse lives
HERE, where it is unit tested (tests/python/test_github_runs.py). A hand-rolled
`--jq` or `python3 -c` probe that cannot read its answer reads as "not deployed
yet" until the ceiling, so any input this module cannot read with certainty is
exit 3, NEVER pending.

Subcommands (stdout is bare `key=value` lines):

  rows --page-size N FILE
      FILE is one raw `actions/runs?head_sha=…&per_page=N&page=K` page. Prints
      `rows=<n>` and `full=0|1` (full = the page holds page-size runs, so another
      page may follow). The waiter's paging loop decides whether to fetch page
      K+1 from this.

  reduce --sha SHA [--workflow NAME]... [--page-size N] [--max-pages M]
         --chain F1[,F2...]
      The --chain is the endpoint's pages, in page order. Prints
      `result=pass|fail|pending`, `runs=<n>` and
      `detail=<name:status/conclusion,...>` (a null conclusion prints `-`).

Pagination: the chain must be COMPLETE before it is reduced — each page but the
last is full, and the last is short (an empty page after an exactly-full one
counts). A chain whose last page is still full is incomplete: exit 3, and when
it already holds M pages that is the page cap. A chain holding fewer distinct
runs than its last page's `total_count` is incomplete too, but that one is exit
4: a run created between two page reads causes it, so reading again can fix it.

Reduction rules:
  * Runs from every page are unioned by `id`, then only those whose `head_sha`
    equals SHA are kept.
  * Runs are grouped by (`workflow_id`, `event`, `head_branch`), because a tag
    pushed on the merge commit is a second `push` run that says nothing about
    main's (ci-wait-gitlab.sh keeps the latest per ref too), and the latest finished run
    (highest id) that did work decides its group. MEASURED on this repo
    (2026-12-21): a `workflow_run`-triggered workflow puts several runs with the
    same workflow_id on one sha, so an older failed run is superseded by a newer
    one. (A re-run keeps its id and bumps run_attempt, so it updates the same
    row.) Two things never hide a sibling: a skipped or neutral run (its jobs
    did nothing, so it cannot clear an earlier failure), and any finished run
    while another in the group is unfinished (that one still counts, pending).
  * --workflow NAME (repeatable) matches a run's `name`, or its workflow file
    (`deploy.yml` or the full `path`). The file is the only spelling that works
    for a workflow that sets `run-name`: MEASURED (2026-12-21, cli/cli's
    deployment.yml), GitHub then reports the rendered run-name as `name`.
    A `.yml`/`.yaml` value is never compared with `name`.
    Only the named workflows count, and a named workflow with no run yet is
    pending (it may not have been created yet — never a pass).
  * With no --workflow, green also needs at least one `push` run, the merge's
    own CI. MEASURED (2026-12-21, main at b565f760): the only runs on a
    just-merged sha were `workflow_run` follow-ons triggered by some OTHER run
    finishing, all green while the merge's own CI had no run at all. A
    `schedule` or `dynamic` run on that sha says as little, so without a push
    run the answer is pending; a failed run still fails.
  * A skipped or neutral run is green but proves nothing on its own: that push
    run, and at least one run of each named workflow, must have done work. A
    deploy on `workflow_run: [CI, Lint]` whose job runs only for CI leaves a
    skipped run when Lint finishes first, before the real deploy run exists.
  * zero runs -> pending (the deploy has not registered yet; never a pass);
    status other than `completed` (queued, in_progress, …) -> pending;
    completed + success/skipped/neutral -> pass (see the rule above);
    completed + failure/cancelled/timed_out/action_required/startup_failure/
    stale -> fail. Any OTHER status or conclusion value (a completed run with a
    null conclusion included) is unreadable: exit 3, not a guess.
    A failure beats pending; pending beats pass.

Exit codes: 0 ok; 2 usage; 3 unreadable input (bad JSON, an error body, wrong
shape, a missing or mistyped field, an unknown status/conclusion, or a page
chain that is incomplete or hit the page cap); 4 a chain short of `total_count`
(also unreadable, but worth one more read).
"""

from __future__ import annotations

import json
import os
import re
import sys
from collections.abc import Iterable

# Run with `python3 -I`, which leaves this file's directory off sys.path.
_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

from hidden_text import replace_hidden  # noqa: E402

PENDING_STATUS = frozenset({"requested", "queued", "pending", "waiting", "in_progress"})
GREEN = frozenset({"success", "skipped", "neutral"})
# Green, but the run did no work, so it cannot supersede one that did.
NO_WORK = frozenset({"skipped", "neutral"})
RED = frozenset(
    {"failure", "cancelled", "timed_out", "action_required", "startup_failure", "stale"}
)
# The event of the runs the merge itself starts.
MERGE_EVENT = "push"
# Applied with fullmatch: `$` would also accept a trailing newline.
SHA_RE = re.compile(r"[0-9a-f]{40}")
DEFAULT_PAGE_SIZE = 100
DEFAULT_MAX_PAGES = 10

USAGE = """Usage: github-runs.py rows --page-size N FILE
       github-runs.py reduce --sha SHA [--workflow NAME]... [--page-size N]
                             [--max-pages M] --chain F1[,F2...]"""


class InputError(Exception):
    """Input that cannot be read with certainty: exit 3 (ShortChainError: 4)."""


class ShortChainError(InputError):
    """Fewer runs than `total_count`: the list moved while it was being read."""


class UsageError(Exception):
    """Bad arguments: exit 2."""


def load_json(path: str) -> object:
    try:
        with open(path, encoding="utf-8") as fh:
            text = fh.read()
    except (OSError, UnicodeDecodeError) as exc:
        raise InputError(f"cannot read {path}: {exc}") from exc
    if not text.strip():
        raise InputError(f"{path}: empty response")
    try:
        return json.loads(text)
    except json.JSONDecodeError as exc:
        raise InputError(f"{path}: not JSON ({exc.msg} at line {exc.lineno})") from exc
    except RecursionError as exc:
        raise InputError(f"{path}: JSON nested too deeply to parse") from exc


def require(obj: dict, key: str, kind: type | tuple, where: str) -> object:
    if key not in obj:
        raise InputError(f"{where}: missing field '{key}'")
    value = obj[key]
    kinds = kind if isinstance(kind, tuple) else (kind,)
    # bool is an int subclass; an id of `true` is not an id.
    if not isinstance(value, kinds) or (int in kinds and isinstance(value, bool)):
        names = "/".join("null" if k is type(None) else k.__name__ for k in kinds)
        raise InputError(
            f"{where}: field '{key}' is {type(value).__name__}, expected {names}"
        )
    return value


def as_page(doc: object, where: str) -> tuple[list, int]:
    """One page's `workflow_runs` and `total_count`; an error body is unreadable."""
    if not isinstance(doc, dict):
        raise InputError(f"{where}: expected a JSON object, got {type(doc).__name__}")
    if "message" in doc and "workflow_runs" not in doc:
        raise InputError(f"{where}: GitHub error: {clean(str(doc['message']))[:200]}")
    total = require(doc, "total_count", int, where)
    return require(doc, "workflow_runs", list, where), total


def clean(text: str) -> str:
    """One line with nothing hidden, so a run name cannot break the key=value block."""
    return replace_hidden(text, lambda _: "?")


def parse_runs(page: list, where: str) -> list[dict]:
    out = []
    for i, item in enumerate(page):
        at = f"{where}: workflow_runs[{i}]"
        if not isinstance(item, dict):
            raise InputError(f"{at}: expected an object, got {type(item).__name__}")
        run = {
            "id": require(item, "id", int, at),
            "workflow_id": require(item, "workflow_id", int, at),
            "name": require(item, "name", str, at),
            "path": require(item, "path", str, at),
            "event": require(item, "event", str, at),
            "head_branch": require(item, "head_branch", (str, type(None)), at),
            "head_sha": require(item, "head_sha", str, at),
            "status": require(item, "status", str, at),
            # Present on every run, null until it completes.
            "conclusion": require(item, "conclusion", (str, type(None)), at),
        }
        run_state(run, at)  # an unknown status/conclusion is exit 3 even if filtered
        out.append(run)
    return out


def read_chain(files: list[str], page_size: int, max_pages: int) -> list[dict]:
    """Parse the pages; exit-3 unless the chain is provably complete."""
    if len(files) > max_pages:
        raise InputError(f"{len(files)} pages exceeds the {max_pages}-page cap")
    out: list[dict] = []
    total = 0
    for n, f in enumerate(files, 1):
        page, total = as_page(load_json(f), f)
        last = n == len(files)
        rows = len(page)
        if not last and rows < page_size:
            raise InputError(
                f"{f}: page {n} holds {rows} < {page_size} runs but more pages follow"
            )
        if last and rows >= page_size:
            if n >= max_pages:
                raise InputError(
                    f"page cap hit: {n} full pages of {page_size}; "
                    "the run list may continue past it"
                )
            raise InputError(
                f"{f}: last page {n} is full ({rows} runs); "
                "the list may continue — incomplete read"
            )
        out.extend(parse_runs(page, f))
    seen = len({r["id"] for r in out})
    if seen < total:
        raise ShortChainError(f"read {seen} runs but total_count is {total}")
    return out


def run_state(run: dict, where: str = "run") -> str:
    status, conclusion = run["status"], run["conclusion"]
    if status in PENDING_STATUS:
        return "pending"
    if status != "completed":
        raise InputError(f"{where}: unknown status {clean(status)[:40]!r}")
    if conclusion in GREEN:
        return "pass"
    if conclusion in RED:
        return "fail"
    shown = "null" if conclusion is None else repr(clean(conclusion)[:40])
    raise InputError(f"{where}: completed with unknown conclusion {shown}")


def select(runs: Iterable[dict], sha: str) -> list[dict]:
    """The runs that decide `sha`, sorted by id (see the module's rules).

    Per (workflow_id, event, head_branch): every unfinished run, plus the latest
    finished run that did work, unless a newer unfinished run is about to
    supersede it. A skipped/neutral run counts only when nothing in its group
    did work.
    """
    by_id = {r["id"]: r for r in runs if r["head_sha"] == sha}
    groups: dict[tuple[int, str, str | None], list[dict]] = {}
    for rid in sorted(by_id):
        r = by_id[rid]
        key = (r["workflow_id"], r["event"], r["head_branch"])
        groups.setdefault(key, []).append(r)
    kept: list[dict] = []
    for group in groups.values():
        unfinished = [r for r in group if r["status"] != "completed"]
        finished = [r for r in group if r["status"] == "completed"]
        worked = [r for r in finished if r["conclusion"] not in NO_WORK]
        latest = (worked or finished)[-1:]
        if latest and unfinished and unfinished[-1]["id"] > latest[0]["id"]:
            latest = []
        kept += unfinished + latest
    return sorted(kept, key=lambda r: r["id"])


def is_workflow(run: dict, wanted: str) -> bool:
    """`wanted` names this run's workflow: by name, file name, or full path.

    A `.yml`/`.yaml` value matches the file only: with `run-name`, `name` is
    rendered text (a commit title, say) that could spell another file's name.
    """
    path = run["path"].partition("@")[0]  # a path may carry an `@ref`
    if wanted in (path, path.rpartition("/")[2]):
        return True
    return not wanted.endswith((".yml", ".yaml")) and wanted == run["name"]


def reduce_state(runs: list[dict], workflows: list[str]) -> tuple[str, list[str]]:
    """The verdict and the detail entries for the runs that count."""
    if workflows:
        counted = [r for r in runs if any(is_workflow(r, w) for w in workflows)]
        missing = [
            w
            for w in dict.fromkeys(workflows)
            if not any(is_workflow(r, w) for r in runs)
        ]
    else:
        counted, missing = runs, []
    states = [run_state(r) for r in counted] + ["pending"] * len(missing)
    detail = [
        f"{clean(r['name'])}:{r['status']}/{r['conclusion'] or '-'}" for r in counted
    ] + [f"{clean(w)}:none" for w in missing]
    if "fail" in states:
        return "fail", detail
    if not states or "pending" in states:
        return "pending", detail
    # Green so far, but a run that did no work proves nothing on its own.
    worked = [r for r in counted if r["conclusion"] not in NO_WORK]
    if not workflows and all(r["event"] != MERGE_EVENT for r in worked):
        return "pending", [*detail, "no push run did work yet"]
    idle = [
        clean(w)
        for w in dict.fromkeys(workflows)
        if not any(is_workflow(r, w) for r in worked)
    ]
    if idle:
        return "pending", [*detail, f"no work done yet by {' '.join(idle)}"]
    return "pass", detail


def positive_int(flag: str, v: str) -> int:
    # isdigit() alone admits Unicode digits ("²") that int() then rejects with
    # an uncaught ValueError; a digit run past int()'s limit raises it too.
    try:
        n = int(v) if v.isascii() and v.isdigit() else 0
    except ValueError:
        n = 0
    if n < 1:
        raise UsageError(f"{flag} must be a positive integer, got {v[:40]!r}")
    return n


Flags = dict[str, list[str]]


def parse_flags(args: list[str], allowed: set[str]) -> tuple[Flags, list[str]]:
    flags: dict[str, list[str]] = {}
    files: list[str] = []
    i = 0
    while i < len(args):
        a = args[i]
        if a in allowed:
            if i + 1 >= len(args):
                raise UsageError(f"{a} needs a value")
            flags.setdefault(a, []).append(args[i + 1])
            i += 2
        elif a.startswith("-"):
            raise UsageError(f"unknown flag {a!r}")
        else:
            files.append(a)
            i += 1
    return flags, files


def cmd_rows(args: list[str]) -> list[str]:
    flags, files = parse_flags(args, {"--page-size"})
    if "--page-size" not in flags or len(files) != 1:
        raise UsageError("rows takes --page-size N and exactly one FILE")
    size = positive_int("--page-size", flags["--page-size"][-1])
    page, _ = as_page(load_json(files[0]), files[0])
    return [f"rows={len(page)}", f"full={1 if len(page) >= size else 0}"]


def cmd_reduce(args: list[str]) -> list[str]:
    allowed = {"--sha", "--workflow", "--page-size", "--max-pages", "--chain"}
    flags, files = parse_flags(args, allowed)
    if files:
        raise UsageError(f"unexpected argument {files[0]!r}; pass pages with --chain")
    sha = flags.get("--sha", [None])[-1]
    if sha is None or not SHA_RE.fullmatch(sha):
        raise UsageError(f"--sha must be a 40-char lowercase hex sha, got {sha!r}")
    workflows = flags.get("--workflow", [])
    if any(not w for w in workflows):
        raise UsageError("--workflow needs a non-empty name")
    page_size = positive_int(
        "--page-size", flags.get("--page-size", [str(DEFAULT_PAGE_SIZE)])[-1]
    )
    max_pages = positive_int(
        "--max-pages", flags.get("--max-pages", [str(DEFAULT_MAX_PAGES)])[-1]
    )
    chains = flags.get("--chain", [])
    if len(chains) != 1:
        raise UsageError("reduce needs exactly one --chain")
    pages = chains[0].split(",")
    if any(not f for f in pages):
        raise UsageError(f"--chain has an empty page path: {chains[0]!r}")
    kept = select(read_chain(pages, page_size, max_pages), sha)
    result, detail = reduce_state(kept, workflows)
    return [
        f"result={result}",
        f"runs={len(kept)}",
        f"detail={','.join(detail) or '-'}",
    ]


def main(argv: list[str]) -> int:
    if not argv or argv[0] in ("-h", "--help"):
        print(USAGE)
        return 0 if argv else 2
    cmd, rest = argv[0], argv[1:]
    try:
        if cmd == "rows":
            lines = cmd_rows(rest)
        elif cmd == "reduce":
            lines = cmd_reduce(rest)
        else:
            raise UsageError(f"unknown subcommand {cmd!r}")
    except UsageError as exc:
        print(f"github-runs: {exc}\n{USAGE}", file=sys.stderr)
        return 2
    except ShortChainError as exc:
        print(f"github-runs: {exc}", file=sys.stderr)
        return 4
    except Exception as exc:  # noqa: BLE001 — the exit-code contract is the point
        # InputError, and the backstop: an exception nobody anticipated must
        # still be exit 3, because an uncaught one exits 1, which the waiter
        # reads as "a run failed". ONE `return 3` line: the mutation test seds it.
        msg = str(exc) if isinstance(exc, InputError) else f"unexpected error: {exc!r}"
        print(f"github-runs: {msg}", file=sys.stderr)
        return 3
    for line in lines:
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
