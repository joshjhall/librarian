#!/usr/bin/env python3
"""gitlab-pipelines — parse raw `glab api` JSON for ci-wait-gitlab.sh (#1432).

The GitLab waiter's bash loop owns the clock, the bounded `glab` calls and the
ci-wait-timeout.sh verdicts; every JSON parse lives HERE, where it is unit
tested (tests/python/test_gitlab_pipelines.py). `glab api` has no `--jq`, and a
caller-supplied `python3 -c` one-liner is the exact shape that broke: on
2026-12-17 a SyntaxError on every poll read as "pending" until the ceiling.
So any input this module cannot read with certainty is exit 3, NEVER pending.

Subcommands (stdout is bare `key=value` lines):

  head FILE
      FILE is `glab api projects/:id/merge_requests/<iid>`. Prints
      `sha=<40-hex>` — the MR's current head commit.

  rows --page-size N FILE
      FILE is one raw pipeline-list page. Prints `rows=<n>` and `full=0|1`
      (full = the page holds page-size rows, so another page may follow). The
      waiter's paging loop decides whether to fetch page N+1 from this.

  merge-ref --mr IID --sha SHA [--merge-commit COMMIT:FILE]...
            [--page-size N] [--max-pages M] --chain F1[,F2...]...
      Prints `merge_sha=<40-hex>`, the next merged-results commit (of a pipeline
      on ref `refs/merge-requests/<iid>/merge`) the caller must read, or
      `merge_sha=-` when it has read enough. The caller fetches it, adds it as a
      --merge-commit, and asks again. Commits are taken newest pipeline first,
      until one was built from SHA and has a pipeline that was not skipped (#1698),
      and at most MAX_MERGE_COMMITS of them. A skipped run must not hide an older
      failure for SHA from `gitlab-batch.py green`, where it replaces nothing.

  reduce --sha SHA [--mr IID] [--merge-commit COMMIT:FILE]...
         [--page-size N] [--max-pages M] --chain F1[,F2...]...
      Each --chain is ONE endpoint's pages, in page order (repeatable; one per
      endpoint read). Prints `result=pass|fail|pending`, `pipelines=<n>` and
      `summary=<...>`. --mr drops that MR's merge-train pipelines.

--merge-commit is a commit `merge-ref` named, and the file holding what
`glab api projects/:id/repository/commits/<COMMIT>` returned for it. An answer
about any other commit is exit 3.

Pagination (#1432 amendment): the MR pipeline list is not sha-filterable, so a
long-lived MR can exceed one page. Every chain must be COMPLETE before it is
reduced: each page but the last is full, and the last is short (an empty page
after an exactly-full one counts). A chain whose last page is still full is
incomplete — exit 3, and when it already holds M pages that is the page cap.
Only a read that could not be completed is exit 3; a long list is not.

Reduction rules:
  * Pipelines from every FILE are unioned by `id`, then only those whose `sha`
    equals SHA are kept: the list endpoints also return pipelines for earlier
    shas after a fix push, and those say nothing about this head.
  * A merged-results pipeline (#1451) runs on a merge commit, so its `sha` is
    never SHA. It is kept when a --merge-commit is its commit AND that commit's
    second parent is SHA: GitLab merges the MR head (second parent) into the
    target branch (first). One built for an earlier head is dropped like any
    other earlier pipeline, and a commit without exactly two parents is exit 3,
    because its source head cannot be told. The MR's current `merge_ref` is NOT
    the test: GitLab recomputes it when the target branch moves, so it stops
    matching a pipeline that is still the valid one for this head (measured on
    gitlab-org/gitlab).
  * A merge-train pipeline (`refs/merge-requests/<iid>/train`) is not counted
    (#1701). It runs after the wait this answers, and a red one is no verdict on
    SHA: its commit can include MRs ahead in the queue, and only rejoining the
    train replaces it. Nor can the second-parent rule tie it to SHA: with squash
    on, that parent is a squash commit (17 of 23 squash MRs sampled on
    gitlab-org/gitlab). Its sha normally differs from SHA, which already drops
    it; --mr also drops one whose sha IS SHA, as a fast-forward project, which
    makes no merge commit, might produce. Without --mr that one counts: after
    a fast-forward merge it can be the only pipeline the landed commit has.
  * The latest pipeline (highest id) per `ref` is kept. One push routinely
    creates a branch `push` pipeline AND a `merge_request_event` pipeline on
    `refs/merge-requests/<iid>/head` — different refs, so BOTH must be green;
    reading only one of them can pass while the other runs or has failed. A
    newer pipeline on the SAME ref (a re-run) supersedes the older one.
  * zero pipelines -> pending (CI has not registered yet; never a pass);
    any failed/canceled -> fail (a failure beats pending);
    any status outside the green ALLOWLIST (success, skipped) -> pending,
    which covers running/created/manual and any status GitLab adds later;
    otherwise -> pass.

Limit: a merged-results pipeline behind MAX_MERGE_COMMITS newer merge commits
that were all built from other heads is ignored.

Exit codes: 0 ok; 2 usage; 3 unreadable input (bad JSON, wrong shape, a missing
or mistyped field, or a page chain that is incomplete or hit the page cap).
"""

from __future__ import annotations

import json
import re
import sys
from collections.abc import Iterable

GREEN = frozenset({"success", "skipped"})
RED = frozenset({"failed", "canceled"})
# Applied with fullmatch: `$` would also accept a trailing newline.
SHA_RE = re.compile(r"[0-9a-f]{40}")
DEFAULT_PAGE_SIZE = 100
DEFAULT_MAX_PAGES = 10
# How many merged-results commits to look through for one built from the head.
MAX_MERGE_COMMITS = 5

USAGE = """Usage: gitlab-pipelines.py head FILE
       gitlab-pipelines.py rows --page-size N FILE
       gitlab-pipelines.py merge-ref --mr IID --sha SHA
                                  [--merge-commit COMMIT:FILE]...
                                  [--page-size N] [--max-pages M]
                                  --chain F1[,F2...] [--chain ...]
       gitlab-pipelines.py reduce --sha SHA [--mr IID]
                                  [--merge-commit COMMIT:FILE]...
                                  [--page-size N] [--max-pages M]
                                  --chain F1[,F2...] [--chain ...]"""


class InputError(Exception):
    """Input that cannot be read with certainty: always exit 3."""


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


def require(obj: dict, key: str, kind: type, where: str) -> object:
    if key not in obj:
        raise InputError(f"{where}: missing field '{key}'")
    value = obj[key]
    # bool is an int subclass; an id of `true` is not an id.
    if not isinstance(value, kind) or (kind is int and isinstance(value, bool)):
        got = type(value).__name__
        raise InputError(f"{where}: field '{key}' is {got}, expected {kind.__name__}")
    return value


def head_sha(doc: object, where: str = "merge request") -> str:
    if not isinstance(doc, dict):
        raise InputError(f"{where}: expected a JSON object, got {type(doc).__name__}")
    sha = require(doc, "sha", str, where)
    if not SHA_RE.fullmatch(sha):
        raise InputError(f"{where}: sha is not a 40-char hex commit: {sha!r}")
    return sha


def merges_head(commit: object, requested: str, sha: str, where: str) -> bool:
    """Does `commit`, the answer for `requested`, merge `sha` into a target?"""
    if not isinstance(commit, dict):
        raise InputError(
            f"{where}: expected a JSON object, got {type(commit).__name__}"
        )
    merge_sha = require(commit, "id", str, where)
    parents = require(commit, "parent_ids", list, where)
    # Dropping a pipeline whose source cannot be told would hide a red one.
    if len(parents) != 2:
        raise InputError(
            f"{where}: merge-ref commit has {len(parents)} parents, expected 2; "
            "cannot tell which head it was built from"
        )
    for value in (merge_sha, *parents):
        if not isinstance(value, str) or not SHA_RE.fullmatch(value):
            raise InputError(f"{where}: not a 40-char hex commit: {value!r}")
    if merge_sha != requested:
        raise InputError(f"{where}: asked for commit {requested}, got {merge_sha}")
    return parents[1] == sha


def read_ties(specs: Iterable[str], sha: str) -> dict[str, bool]:
    """Each `COMMIT:FILE` value's commit, and whether it was built from `sha`."""
    ties: dict[str, bool] = {}
    for spec in specs:
        requested, _, path = spec.partition(":")
        if not SHA_RE.fullmatch(requested) or not path:
            raise UsageError(f"--merge-commit must be COMMIT:FILE, got {spec!r}")
        ties[requested] = merges_head(load_json(path), requested, sha, path)
    return ties


def tied_merge_shas(specs: Iterable[str], sha: str) -> frozenset[str]:
    """Every --merge-commit built from `sha`. gitlab-batch.py uses it too."""
    return frozenset(c for c, tied in read_ties(specs, sha).items() if tied)


def as_page(doc: object, where: str) -> list:
    if not isinstance(doc, list):
        raise InputError(f"{where}: expected a JSON array, got {type(doc).__name__}")
    return doc


def parse_pipelines(doc: object, where: str) -> list[dict]:
    out = []
    for i, item in enumerate(as_page(doc, where)):
        at = f"{where}[{i}]"
        if not isinstance(item, dict):
            raise InputError(f"{at}: expected an object, got {type(item).__name__}")
        out.append(
            {
                "id": require(item, "id", int, at),
                "sha": require(item, "sha", str, at),
                "ref": require(item, "ref", str, at),
                "status": require(item, "status", str, at),
            }
        )
    return out


def read_pages(files: list[str], page_size: int, max_pages: int) -> list[tuple]:
    """One endpoint's (file, rows) pages; exit-3 unless provably complete.

    gitlab-batch.py reads its job lists through this too, so the rule has one copy.
    """
    if len(files) > max_pages:
        raise InputError(f"{len(files)} pages exceeds the {max_pages}-page cap")
    out: list[tuple] = []
    for n, f in enumerate(files, 1):
        page = as_page(load_json(f), f)
        last = n == len(files)
        rows = len(page)
        if not last and rows < page_size:
            raise InputError(
                f"{f}: page {n} holds {rows} < {page_size} rows but more pages follow"
            )
        if last and rows >= page_size:
            if n >= max_pages:
                raise InputError(
                    f"page cap hit: {n} full pages of {page_size}; "
                    "the list may continue past it"
                )
            raise InputError(
                f"{f}: last page {n} is full ({rows} rows); "
                "the list may continue — incomplete read"
            )
        out.append((f, page))
    return out


def read_chain(files: list[str], page_size: int, max_pages: int) -> list[dict]:
    """Parse one endpoint's pipeline pages, once the chain is proven complete."""
    pages = read_pages(files, page_size, max_pages)
    return [p for f, page in pages for p in parse_pipelines(page, f)]


def merge_commits(pipelines: Iterable[dict], mr: int) -> list[str]:
    """The MR's distinct merged-results commits, newest pipeline first, bounded."""
    ref = f"refs/merge-requests/{mr}/merge"
    rows = sorted(
        (p for p in pipelines if p["ref"] == ref), key=lambda p: p["id"], reverse=True
    )
    shas = list(dict.fromkeys(p["sha"] for p in rows))[:MAX_MERGE_COMMITS]
    for sha in shas:
        # The waiter puts this in a URL and a file name.
        if not SHA_RE.fullmatch(sha):
            raise InputError(
                f"merged-results pipeline sha is not a 40-char hex commit: {sha!r}"
            )
    return shas


def drop_train(pipelines: Iterable[dict], mr: int) -> list[dict]:
    """Without the MR's merge-train pipelines, which never judge its head (#1701)."""
    ref = f"refs/merge-requests/{mr}/train"
    return [p for p in pipelines if p["ref"] != ref]


def next_merge_sha(
    commits: list[str], ties: dict[str, bool], ran: set[str]
) -> str | None:
    """The next commit to read; None once a tied one is in `ran`, or all are read."""
    for commit in commits:
        if commit not in ties:
            return commit
        if ties[commit] and commit in ran:
            return None
    return None


def select(
    pipelines: Iterable[dict], sha: str, merge_shas: frozenset[str] = frozenset()
) -> list[dict]:
    """Union by id, keep `sha` and `merge_shas`, then the latest per ref; by id."""
    by_id = {p["id"]: p for p in pipelines}
    latest: dict[str, dict] = {}
    for p in by_id.values():
        if p["sha"] != sha and p["sha"] not in merge_shas:
            continue
        cur = latest.get(p["ref"])
        if cur is None or p["id"] > cur["id"]:
            latest[p["ref"]] = p
    return sorted(latest.values(), key=lambda p: p["id"])


def reduce_state(pipelines: list[dict]) -> str:
    if not pipelines:
        return "pending"
    statuses = [p["status"] for p in pipelines]
    if any(s in RED for s in statuses):
        return "fail"
    if any(s not in GREEN for s in statuses):
        return "pending"
    return "pass"


def summary(pipelines: list[dict]) -> str:
    return ",".join(f"{p['id']}:{p['ref']}:{p['status']}" for p in pipelines) or "-"


def cmd_head(args: list[str]) -> list[str]:
    if len(args) != 1:
        raise UsageError("head takes exactly one FILE")
    return [f"sha={head_sha(load_json(args[0]), args[0])}"]


def positive_int(flag: str, v: str) -> int:
    # isdigit() alone admits Unicode digits ("²") that int() then rejects with
    # an uncaught ValueError, i.e. exit 1 — the waiter's "a pipeline failed".
    # A digit run past int()'s 4300-char limit also raises ValueError.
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
    page = as_page(load_json(files[0]), files[0])
    return [f"rows={len(page)}", f"full={1 if len(page) >= size else 0}"]


def parse_chain_flags(args: list[str], own: set[str]) -> Flags:
    flags, files = parse_flags(args, own | {"--page-size", "--max-pages", "--chain"})
    if files:
        raise UsageError(f"unexpected argument {files[0]!r}; pass pages with --chain")
    return flags


def read_chains(flags: Flags) -> list[dict]:
    """Every --chain's pipelines, each chain proven complete."""
    size_arg = flags.get("--page-size", [str(DEFAULT_PAGE_SIZE)])[-1]
    pages_arg = flags.get("--max-pages", [str(DEFAULT_MAX_PAGES)])[-1]
    page_size = positive_int("--page-size", size_arg)
    max_pages = positive_int("--max-pages", pages_arg)
    chains = flags.get("--chain", [])
    if not chains:
        raise UsageError("needs at least one --chain")
    pipelines: list[dict] = []
    for chain in chains:
        pages = chain.split(",")
        if any(not f for f in pages):
            raise UsageError(f"--chain has an empty page path: {chain!r}")
        pipelines.extend(read_chain(pages, page_size, max_pages))
    return pipelines


def need_sha(flags: Flags) -> str:
    sha = flags.get("--sha", [None])[-1]
    if sha is None or not SHA_RE.fullmatch(sha):
        raise UsageError(f"--sha must be a 40-char lowercase hex sha, got {sha!r}")
    return sha


def cmd_merge_ref(args: list[str]) -> list[str]:
    flags = parse_chain_flags(args, {"--mr", "--sha", "--merge-commit"})
    sha = need_sha(flags)
    if "--mr" not in flags:
        raise UsageError("merge-ref needs --mr IID")
    mr = positive_int("--mr", flags["--mr"][-1])
    pipelines = read_chains(flags)
    commits = merge_commits(pipelines, mr)
    ties = read_ties(flags.get("--merge-commit", []), sha)
    ran = {p["sha"] for p in pipelines if p["status"] != "skipped"}
    return [f"merge_sha={next_merge_sha(commits, ties, ran) or '-'}"]


def cmd_reduce(args: list[str]) -> list[str]:
    flags = parse_chain_flags(args, {"--mr", "--sha", "--merge-commit"})
    sha = need_sha(flags)
    pipelines = read_chains(flags)
    if "--mr" in flags:
        pipelines = drop_train(pipelines, positive_int("--mr", flags["--mr"][-1]))
    merge_shas = tied_merge_shas(flags.get("--merge-commit", []), sha)
    kept = select(pipelines, sha, merge_shas)
    return [
        f"result={reduce_state(kept)}",
        f"pipelines={len(kept)}",
        f"summary={summary(kept)}",
    ]


def main(argv: list[str]) -> int:
    if not argv or argv[0] in ("-h", "--help"):
        print(USAGE)
        return 0 if argv else 2
    cmd, rest = argv[0], argv[1:]
    try:
        if cmd == "head":
            lines = cmd_head(rest)
        elif cmd == "rows":
            lines = cmd_rows(rest)
        elif cmd == "merge-ref":
            lines = cmd_merge_ref(rest)
        elif cmd == "reduce":
            lines = cmd_reduce(rest)
        else:
            raise UsageError(f"unknown subcommand {cmd!r}")
    except UsageError as exc:
        print(f"gitlab-pipelines: {exc}\n{USAGE}", file=sys.stderr)
        return 2
    except InputError as exc:
        print(f"gitlab-pipelines: {exc}", file=sys.stderr)
        return 3
    except Exception as exc:  # noqa: BLE001 — the exit-code contract is the point
        # Backstop: an exception nobody anticipated must still be exit 3. An
        # uncaught one exits 1, which the waiter's contract reads as "a pipeline
        # failed" — three review cycles each found a new path to it (#1432).
        print(f"gitlab-pipelines: unexpected error: {exc!r}", file=sys.stderr)
        return 3
    for line in lines:
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
