#!/usr/bin/env python3
"""gitlab-batch — every parse for the GitLab batch tools (#1434).

merge-when-green.sh merges a batch of MRs, each pinned to its reviewed sha;
wait-merged-batch.sh then waits for the merge commits' default-branch pipelines.
Their bash owns the clock, the bounded `glab` calls and the ceiling. The input
file and all JSON are read HERE, unit tested in tests/python/test_gitlab_batch.py.
Anything this module cannot read with certainty is exit 3, NEVER pending.

Page chains and field checks come from the sibling gitlab-pipelines.py, so the
"is this list complete?" rule has one copy.

Subcommands:

  entries --kind mr|sha FILE
      Validates the whole batch file and prints one line per entry:
      `<project> <url-encoded project> <mr> <expected sha>` for `mr`, or
      `<project> <url-encoded project> <sha>` for `sha`. Fields are separated by
      spaces or tabs. Any blank, malformed or duplicate line is exit 2, naming
      every bad line number: a skipped line would be an MR nobody merged and
      nobody reported.

  mr --sha EXPECTED FILE
      FILE is one `projects/<p>/merge_requests/<iid>` document. Prints
      `state=merged|closed|moved|locked|open`, `head=<sha>`,
      `landed=<sha>|-` (the commit that landed on the target branch: the merge
      commit, else the squash commit, else the head after a fast-forward), and
      for an open MR `gate=ready|blocked|wait`, `status=<detailed status>` and
      `target=<url-encoded target branch>`.
      A head other than EXPECTED is `moved`, in any state but closed.

  accepted FILE
      FILE is the body of a SUCCESSFUL merge PUT. Prints `state=merged|unknown`
      and `landed=<sha>|-`. The head is not compared: the server checked the
      pin, and a project with automatic rebase may rewrite the head as it merges.

  green --sha SHA --mr FILE [--merge-commit COMMIT:FILE]... --page-size N
        --max-pages M --chain ... [--chain ...]
      May the MR in FILE be merged at SHA, as far as CI goes? Prints
      `result=pass|fail|skipped|pending` and `summary=<id:ref:status,...>`.
      It counts the pipelines for SHA, and merged-results ones whose
      --merge-commit was built from SHA (#1699), as `gitlab-pipelines.py reduce`
      does without --mr: a merge-train pipeline whose sha IS SHA counts here.
      It is stricter about them, because a pass here merges:
      - at least one pipeline must have succeeded. All skipped (`[ci skip]`) is
        `skipped`: nothing ran, so nothing vouches for the commit;
      - a later pipeline replaces an earlier one only on the same ref AND source,
        only for push and merge_request_event (two api or web runs may run
        different jobs), and never when the later one was skipped;
      - the MR's `head_pipeline` must be green too. When it is not one of those
        pipelines (a merge train's, or a merged-results one nothing ties to SHA),
        it can only withhold a pass, never supply one.

  project FILE
      Prints `branch=<url-encoded default branch>`.

  settled --sha SHA --page-size N --max-pages M --chain F1[,F2...]
      The pipelines of one sha on the default branch. Prints
      `result=pass|fail|skipped|manual|pending`, `ids=<id,id>` and
      `summary=<...>`. EVERY pipeline counts: a green scheduled run never hides
      the failed push pipeline on the same ref. Pending beats fail here, because
      the question is whether everything has settled. `manual`: nothing failed,
      and all that is left waits for a click (a blocking manual job), so the jobs
      must be read. `skipped`: every pipeline was skipped, so nothing ran.

  deploy --stage NAME [--job NAME]... --page-size N --max-pages M --chain ...
      The jobs of those pipelines (one --chain per pipeline). A deploy job is
      one in stage NAME, or named by --job; the jobs list carries no
      environment. Prints `deploy=<state>` and `jobs=<name:status,...>`, where
      the state is the first of these that applies:
        failed   a deploy job failed or was canceled, even with allow_failure
        running  a deploy job is unfinished, or has a status not known here
        manual   a deploy job waits for a click
        skipped  a deploy job was skipped
        success  every deploy job succeeded
        none     no deploy job at all

Text from GitLab (refs, job names) is reduced to printable characters without
spaces, because each batch line is a space-separated run of key=value pairs.

Exit codes: 0 ok; 2 usage or a bad batch file; 3 unreadable input.
"""

from __future__ import annotations

import importlib.util
import re
import sys
from collections.abc import Iterable
from pathlib import Path
from types import ModuleType
from urllib.parse import quote


def _load_pipelines() -> ModuleType:
    # By path: the sibling's name has a hyphen, and `python3 -I` (how the
    # waiters run this file) leaves the script's directory off sys.path.
    path = Path(__file__).with_name("gitlab-pipelines.py")
    spec = importlib.util.spec_from_file_location("gitlab_pipelines", path)
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


try:
    gp = _load_pipelines()
except Exception as exc:  # noqa: BLE001 — an uncaught one exits 1, "it failed"
    print(f"gitlab-batch: cannot load gitlab-pipelines.py: {exc}", file=sys.stderr)
    sys.exit(3)

InputError = gp.InputError
UsageError = gp.UsageError

# A numeric project id, or a full path with at least one namespace.
PROJECT_RE = re.compile(r"[1-9][0-9]*|\.?\w[\w.-]*(?:/\.?\w[\w.-]*)+", re.A)
MR_RE = re.compile(r"[1-9][0-9]*", re.A)

# detailed_merge_status values (GitLab's documented list, read 2026-12-22) that
# need a person or a new commit: waiting does not clear them. Everything else
# but `mergeable` (checking, ci_still_running, a value added later) waits, so an
# unknown value ends at the ceiling with its name in the output, never merged.
BLOCKED = frozenset(
    {
        "commits_status",
        "conflict",
        "discussions_not_resolved",
        "draft_status",
        "jira_association_missing",
        "locked_lfs_files",
        "locked_paths",
        "merge_request_blocked",
        "merge_time",
        "need_rebase",
        "not_approved",
        "requested_changes",
        "security_policy_violations",
        "status_checks_must_pass",
        "title_regex",
    }
)
MR_STATES = frozenset({"opened", "closed", "locked", "merged"})
# Sources whose newer pipeline on one ref and sha is a re-run of the older one.
RERUN_SOURCES = frozenset({"push", "merge_request_event"})
JOB_FIELDS = ("name", "stage", "status")
JOB_FAILED = frozenset({"failed", "canceled"})

USAGE = """Usage: gitlab-batch.py entries --kind mr|sha FILE
       gitlab-batch.py mr --sha SHA FILE
       gitlab-batch.py accepted FILE
       gitlab-batch.py green --sha SHA --mr FILE [--merge-commit COMMIT:FILE]...
                             --page-size N --max-pages M
                             --chain F1[,F2...] [--chain ...]
       gitlab-batch.py project FILE
       gitlab-batch.py settled --sha SHA --page-size N --max-pages M --chain F1[,F2...]
       gitlab-batch.py deploy --stage NAME [--job NAME]... --page-size N
                              --max-pages M --chain F1[,F2...] [--chain ...]"""


def token(text: str) -> str:
    """TEXT as one printable, space-free token."""
    return re.sub(r"[^\w./:@+()\[\]-]", "_", text, flags=re.A) or "-"


# --- the batch file --------------------------------------------------------------


def parse_entries(text: str, kind: str) -> list[tuple[str, ...]]:
    shape = "project mr expected_sha" if kind == "mr" else "project merge_sha"
    width = len(shape.split())
    lines = text.split("\n")
    if lines[-1] == "":  # the final newline, not a blank line
        lines.pop()
    if not lines:
        raise UsageError(f"the batch file is empty; expected lines of `{shape}`")
    problems: list[str] = []
    seen: dict[tuple[str, ...], int] = {}
    out: list[tuple[str, ...]] = []
    for n, line in enumerate(lines, 1):
        fields = re.split(r"[ \t]+", line)
        problem = ""
        if not line.strip():
            problem = "blank line"
        elif "\r" in line:
            problem = "carriage return (CRLF file?)"
        elif len(fields) != width:
            problem = f"{len(fields)} field(s), expected `{shape}`"
        elif not PROJECT_RE.fullmatch(fields[0]):
            problem = f"project must be group/name or a numeric id, got {fields[0]!r}"
        elif kind == "mr" and not MR_RE.fullmatch(fields[1]):
            problem = f"mr must be a number, got {fields[1]!r}"
        elif not gp.SHA_RE.fullmatch(fields[-1]):
            problem = f"sha must be 40 lowercase hex characters, got {fields[-1]!r}"
        else:
            # One MR listed with two shas is as ambiguous as the same line
            # twice. GitLab paths are case-insensitive.
            key = (fields[0].lower(), fields[1])
            if key in seen:
                problem = f"duplicates line {seen[key]}"
            seen.setdefault(key, n)
        if problem:
            problems.append(f"line {n}: {problem}")
        else:
            out.append((fields[0], quote(fields[0], safe=""), *fields[1:]))
    if problems:
        raise UsageError("bad batch file:\n  " + "\n  ".join(problems))
    return out


# --- one merge request -----------------------------------------------------------


def optional_sha(doc: dict, key: str, where: str) -> str | None:
    if key not in doc:
        raise InputError(f"{where}: missing field '{key}'")
    value = doc[key]
    if value is None:
        return None
    if not isinstance(value, str) or not gp.SHA_RE.fullmatch(value):
        raise InputError(f"{where}: field '{key}' is not a sha or null: {value!r}")
    return value


def landed_sha(doc: dict, where: str) -> str:
    return (
        optional_sha(doc, "merge_commit_sha", where)
        or optional_sha(doc, "squash_commit_sha", where)
        or gp.head_sha(doc, where)
    )


def as_object(doc: object, where: str) -> dict:
    if not isinstance(doc, dict):
        raise InputError(f"{where}: expected a JSON object, got {type(doc).__name__}")
    return doc


def mr_state(doc: dict, where: str) -> str:
    state = gp.require(doc, "state", str, where)
    if state not in MR_STATES:
        raise InputError(f"{where}: unknown merge request state {state!r}")
    return state


def classify_mr(raw: object, expected: str, where: str) -> list[str]:
    doc = as_object(raw, where)
    state = mr_state(doc, where)
    head = gp.head_sha(doc, where)
    if state == "closed":
        return ["state=closed", f"head={head}", "landed=-"]
    if head != expected:
        landed = landed_sha(doc, where) if state == "merged" else "-"
        return ["state=moved", f"head={head}", f"landed={landed}"]
    if state == "merged":
        return ["state=merged", f"head={head}", f"landed={landed_sha(doc, where)}"]
    if state == "locked":
        return ["state=locked", f"head={head}", "landed=-"]
    status = gp.require(doc, "detailed_merge_status", str, where)
    target = gp.require(doc, "target_branch", str, where)
    if status == "mergeable":
        gate = "ready"
    else:
        gate = "blocked" if status in BLOCKED else "wait"
    return [
        "state=open",
        f"head={head}",
        "landed=-",
        f"gate={gate}",
        f"status={token(status)}",
        f"target={quote(target, safe='')}",
    ]


def classify_accepted(raw: object, where: str) -> list[str]:
    doc = as_object(raw, where)
    if mr_state(doc, where) != "merged":
        return ["state=unknown", "landed=-"]
    return ["state=merged", f"landed={landed_sha(doc, where)}"]


# --- pipelines and deploy jobs ---------------------------------------------------


def parse_sourced(page: list, where: str) -> list[dict]:
    rows = gp.parse_pipelines(page, where)
    for i, row in enumerate(rows):
        row["source"] = gp.require(page[i], "source", str, f"{where}[{i}]")
    return rows


def head_pipeline(raw: object, where: str) -> dict | None:
    doc = as_object(raw, where)
    if "head_pipeline" not in doc:
        raise InputError(f"{where}: missing field 'head_pipeline'")
    if doc["head_pipeline"] is None:
        return None
    return gp.parse_pipelines([doc["head_pipeline"]], f"{where}: head_pipeline")[0]


def green(
    pipelines: list[dict],
    sha: str,
    head: dict | None,
    merge_shas: frozenset[str] = frozenset(),
) -> tuple[str, list[dict]]:
    """May `sha` merge? `merge_shas` are the merged-results commits built from it."""
    own = {p["id"]: p for p in pipelines if p["sha"] == sha or p["sha"] in merge_shas}
    latest: dict[object, dict] = {}
    for i in sorted(own):
        p = own[i]
        key = (p["ref"], p["source"]) if p["source"] in RERUN_SOURCES else i
        if p["status"] != "skipped" or key not in latest:
            latest[key] = p
    kept = sorted(latest.values(), key=lambda p: p["id"])
    if kept and all(p["status"] == "skipped" for p in kept):
        return "skipped", kept
    # Only once SHA's own pipelines pass: before that, head_pipeline may still be
    # the previous head's, and its failure is not this head's.
    if not head or gp.reduce_state(kept) != "pass":
        return gp.reduce_state(kept), kept
    if head["id"] not in own:
        kept.append(head)
        return gp.reduce_state(kept), kept
    # A listed pipeline the MR reports otherwise (a job retried, a cancel) changed
    # between the two reads, and either read can be the newer one: withhold the
    # pass, and let the next poll's lists decide.
    seen = [head if p["id"] == head["id"] else p for p in kept]
    if gp.reduce_state(seen) != "pass":
        return "pending", seen
    return "pass", kept


def settle(pipelines: list[dict], sha: str) -> tuple[str, list[dict]]:
    by_id = {p["id"]: p for p in pipelines if p["sha"] == sha}
    kept = [by_id[i] for i in sorted(by_id)]
    statuses = {p["status"] for p in kept}
    if not kept or statuses - gp.GREEN - gp.RED - {"manual"}:
        return "pending", kept
    if statuses & gp.RED:
        return "fail", kept
    if statuses == {"skipped"}:
        return "skipped", kept
    return ("manual" if "manual" in statuses else "pass"), kept


def parse_jobs(page: list, where: str) -> list[dict]:
    out = []
    for i, item in enumerate(page):
        at = f"{where}[{i}]"
        job = as_object(item, at)
        out.append(
            {k: gp.require(job, k, str, at) for k in ("name", "stage", "status")}
        )
    return out


def deploy_state(jobs: list[dict]) -> str:
    statuses = {j["status"] for j in jobs}
    if not statuses:
        return "none"
    if statuses & JOB_FAILED:
        return "failed"
    if statuses - {"manual", "skipped", "success"}:
        return "running"
    for state in ("manual", "skipped"):
        if state in statuses:
            return state
    return "success"


# --- commands --------------------------------------------------------------------


def one_file(files: list[str], cmd: str) -> str:
    if len(files) != 1:
        raise UsageError(f"{cmd} takes exactly one FILE")
    return files[0]


def need(flags: dict[str, list[str]], flag: str) -> str:
    if not flags.get(flag, [""])[-1]:
        raise UsageError(f"needs {flag}")
    return flags[flag][-1]


def need_sha(flags: dict[str, list[str]]) -> str:
    sha = need(flags, "--sha")
    if not gp.SHA_RE.fullmatch(sha):
        raise UsageError(f"--sha must be a 40-char lowercase hex sha, got {sha!r}")
    return sha


def chain_args(flags: dict[str, list[str]]) -> tuple[list[list[str]], int, int]:
    need(flags, "--chain")
    return (
        [c.split(",") for c in flags["--chain"]],
        gp.positive_int("--page-size", need(flags, "--page-size")),
        gp.positive_int("--max-pages", need(flags, "--max-pages")),
    )


def cmd_entries(args: list[str]) -> list[str]:
    flags, files = gp.parse_flags(args, {"--kind"})
    kind = need(flags, "--kind")
    if kind not in ("mr", "sha"):
        raise UsageError(f"--kind must be mr or sha, got {kind!r}")
    path = one_file(files, "entries")
    try:
        # newline="": a CRLF file must reach the check above, not be normalized.
        with open(path, encoding="utf-8", newline="") as fh:
            text = fh.read()
    except (OSError, UnicodeDecodeError) as exc:
        raise UsageError(f"cannot read the batch file {path}: {exc}") from exc
    return [" ".join(e) for e in parse_entries(text, kind)]


def cmd_mr(args: list[str]) -> list[str]:
    flags, files = gp.parse_flags(args, {"--sha"})
    path = one_file(files, "mr")
    return classify_mr(gp.load_json(path), need_sha(flags), path)


def cmd_accepted(args: list[str]) -> list[str]:
    path = one_file(gp.parse_flags(args, set())[1], "accepted")
    return classify_accepted(gp.load_json(path), path)


def cmd_green(args: list[str]) -> list[str]:
    flags, _ = gp.parse_flags(
        args,
        {"--sha", "--mr", "--merge-commit", "--chain", "--page-size", "--max-pages"},
    )
    sha, path = need_sha(flags), need(flags, "--mr")
    merge_shas = gp.tied_merge_shas(flags.get("--merge-commit", []), sha)
    chains, size, cap = chain_args(flags)
    pipelines = [
        p
        for chain in chains
        for f, page in gp.read_pages(chain, size, cap)
        for p in parse_sourced(page, f)
    ]
    head = head_pipeline(gp.load_json(path), path)
    result, kept = green(pipelines, sha, head, merge_shas)
    listed = token_list(f"{p['id']}:{p['ref']}:{p['status']}" for p in kept)
    return [f"result={result}", f"summary={listed}"]


def cmd_project(args: list[str]) -> list[str]:
    path = one_file(gp.parse_flags(args, set())[1], "project")
    doc = as_object(gp.load_json(path), path)
    branch = gp.require(doc, "default_branch", str, path)
    if not branch:
        raise InputError(f"{path}: the project has no default branch")
    return [f"branch={quote(branch, safe='')}"]


def cmd_settled(args: list[str]) -> list[str]:
    flags, _ = gp.parse_flags(args, {"--sha", "--chain", "--page-size", "--max-pages"})
    sha = need_sha(flags)
    chains, size, cap = chain_args(flags)
    pipelines = [p for c in chains for p in gp.read_chain(c, size, cap)]
    result, kept = settle(pipelines, sha)
    return [
        f"result={result}",
        f"ids={','.join(str(p['id']) for p in kept)}",
        "summary=" + token_list(f"{p['id']}:{p['status']}" for p in kept),
    ]


def token_list(items: Iterable[str]) -> str:
    return ",".join(token(i) for i in items) or "-"


def cmd_deploy(args: list[str]) -> list[str]:
    flags, _ = gp.parse_flags(
        args, {"--stage", "--job", "--chain", "--page-size", "--max-pages"}
    )
    stage = need(flags, "--stage")
    names = set(flags.get("--job", []))
    chains, size, cap = chain_args(flags)
    jobs = [
        job
        for chain in chains
        for path, page in gp.read_pages(chain, size, cap)
        for job in parse_jobs(page, path)
        if job["stage"] == stage or job["name"] in names
    ]
    missing = names - {j["name"] for j in jobs}
    state = deploy_state(jobs)
    # A named job that never appeared is not covered by its siblings' success.
    if missing and state == "success":
        state = "none"
    listed = [f"{j['name']}:{j['status']}" for j in jobs]
    listed += [f"{name}:absent" for name in sorted(missing)]
    return [f"deploy={state}", f"jobs={token_list(listed)}"]


COMMANDS = {
    "entries": cmd_entries,
    "mr": cmd_mr,
    "accepted": cmd_accepted,
    "green": cmd_green,
    "project": cmd_project,
    "settled": cmd_settled,
    "deploy": cmd_deploy,
}


def main(argv: list[str]) -> int:
    if not argv or argv[0] in ("-h", "--help"):
        print(USAGE)
        return 0 if argv else 2
    try:
        if argv[0] not in COMMANDS:
            raise UsageError(f"unknown subcommand {argv[0]!r}")
        lines = COMMANDS[argv[0]](argv[1:])
    except UsageError as exc:
        print(f"gitlab-batch: {exc}", file=sys.stderr)
        return 2
    except InputError as exc:
        print(f"gitlab-batch: {exc}", file=sys.stderr)
        return 3
    except Exception as exc:  # noqa: BLE001 — the exit-code contract is the point
        # Backstop: an uncaught exception exits 1, which means "one failed".
        print(f"gitlab-batch: unexpected error: {exc!r}", file=sys.stderr)
        return 3
    for line in lines:
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
