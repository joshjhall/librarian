#!/usr/bin/env python3
"""gitlab-merge-paths — what does a GitLab MR change, and may it close an issue? (#1898)

Every parse behind gitlab-merge-policy.sh, which asks GitLab alone whether a human
must merge an MR: the target's tip, whether it has a librarian.toml, and the changed
paths that merge-policy.sh then matches. Also the texts that closing-keywords.sh matches
when the target forbids a merge that closes an issue (#1931). Unit tested in
tests/python/test_gitlab_merge_paths.py.

A list of paths that GitLab cut short is `unknown=<why>`, never a shorter list: a
reserved path could be in the part that is missing. Anything else this module cannot
read with certainty is exit 3. Page chains and field checks are gitlab-pipelines.py's.

Subcommands:

  branch FILE
      FILE is `repository/branches/<name>`. Prints `commit=<sha>`, its tip.

  config --page-size N --max-pages M --chain F1[,F2...]
      The pages of `repository/tree`, the root at that tip. Prints
      `config=file|absent|hidden|not-a-file`. Only `file` can be read and only
      `absent` means "no settings". `hidden` is a .librarian.toml, a misspelling
      that the loader refuses too; `not-a-file` is a symlink, a directory or a
      submodule. A 404 for the file itself would not tell absent from forbidden.

  version --sha SHA --page-size N --max-pages M --chain F1[,F2...]
      The pages of `merge_requests/<iid>/versions`. Prints `version=<id>`, the
      newest diff version, or `version=-` while the newest is not SHA's: GitLab
      makes it in the background after a push.

  trial FILE
      FILE is `merge_requests/<iid>/merge_ref`. Prints `commit=<sha>`, the trial
      merge of the MR into its target.

  tied --target SHA --sha SHA --commit SHA FILE
      FILE is `repository/commits/<the trial merge>`. Prints `tied=1` when it
      merges exactly SHA into exactly the target's tip, else `tied=0`.

  paths --sha SHA --version FILE --compare FILE --out FILE
      --version is `merge_requests/<iid>/versions/<id>`, what the MR changes, and
      --compare is `repository/compare` from the target's tip to the trial merge, what
      the merge changes. They differ when the target moved a file: the merge puts the
      change in its new place. Writes the paths of both to --out, each ended by a NUL
      and both sides of a rename, a submodule with a trailing slash. Prints
      `paths=<n>`, or `unknown=<why>` and writes nothing:
        diff-incomplete     GitLab cut the MR's diff, or cannot say it did not
        compare-incomplete  it cut the comparison

  closing --sha SHA --mr FILE --commits F1[,F2...] --issues F1[,F2...]
          --page-size N --max-pages M --out FILE
      --mr is `merge_requests/<iid>`, --commits the pages of `repository/commits` for
      the range from the target's tip to SHA, and --issues those of
      `merge_requests/<iid>/closes_issues`. Writes each text to --out as its source, a
      newline, the text and a NUL: the commit messages, the title and the description.
      Prints `commits=<n>` and `issues=<#1,#2...>`, or `issues=-` for none. Prints
      `commits=-` alone, and writes nothing, when the list does not start at SHA: for
      a range that GitLab cannot resolve it answers with an empty list, not an error.

  text FILE
      FILE is `merge_requests/<iid>`. Prints `text=<digest>` of its title and
      description, which tells an edit from none.

Exit codes: 0 ok; 2 usage; 3 unreadable input.
"""

from __future__ import annotations

import hashlib
import importlib.util
import re
import sys
from pathlib import Path
from types import ModuleType


def _load_pipelines() -> ModuleType:
    # By path, as gitlab-batch.py does: the name has a hyphen, and `python3 -I`
    # leaves the script's directory off sys.path.
    path = Path(__file__).with_name("gitlab-pipelines.py")
    spec = importlib.util.spec_from_file_location("gitlab_pipelines", path)
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


try:
    gp = _load_pipelines()
except Exception as exc:  # noqa: BLE001 — an uncaught one exits 1
    print(
        f"gitlab-merge-paths: cannot load gitlab-pipelines.py: {exc}", file=sys.stderr
    )
    sys.exit(3)

InputError = gp.InputError
UsageError = gp.UsageError

CONFIG = "librarian.toml"
SUBMODULE = "160000"
# An issue's number, or its key in another tracker. It goes into a line split at spaces
# and commas.
ISSUE_RE = re.compile(r"[A-Za-z0-9_.-]+")

USAGE = """Usage: gitlab-merge-paths.py branch FILE
       gitlab-merge-paths.py config --page-size N --max-pages M --chain F1[,F2...]
       gitlab-merge-paths.py version --sha SHA --page-size N --max-pages M
                                     --chain F1[,F2...]
       gitlab-merge-paths.py trial FILE
       gitlab-merge-paths.py tied --target SHA --sha SHA --commit SHA FILE
       gitlab-merge-paths.py paths --sha SHA --version FILE --compare FILE --out FILE
       gitlab-merge-paths.py closing --sha SHA --mr FILE --commits F1[,F2...]
                                     --issues F1[,F2...] --page-size N --max-pages M
                                     --out FILE
       gitlab-merge-paths.py text FILE"""


def as_object(doc: object, where: str) -> dict:
    if not isinstance(doc, dict):
        raise InputError(f"{where}: expected a JSON object, got {type(doc).__name__}")
    return doc


def sha_field(doc: dict, key: str, where: str) -> str:
    value = gp.require(doc, key, str, where)
    if not gp.SHA_RE.fullmatch(value):
        raise InputError(f"{where}: field '{key}' is not a 40-char hex sha: {value!r}")
    return value


def branch_tip(raw: object, where: str) -> str:
    commit = gp.require(as_object(raw, where), "commit", dict, where)
    return sha_field(commit, "id", f"{where}: commit")


def config_kind(entries: list[dict]) -> str:
    """ENTRIES are the root tree's rows, each with a str `name` and `mode`."""
    modes = {e["name"]: e["mode"] for e in entries}
    if f".{CONFIG}" in modes:
        return "hidden"
    if CONFIG not in modes:
        return "absent"
    return "file" if modes[CONFIG].startswith("100") else "not-a-file"


def newest_version(rows: list[dict], sha: str) -> str:
    """ROWS each hold an int `id` and the version's `head_commit_sha`."""
    newest = max(rows, key=lambda r: r["id"], default=None)
    if newest is None or newest["head_commit_sha"] != sha:
        return "-"
    return str(newest["id"])


def diff_paths(diffs: list, where: str) -> set[str]:
    out: set[str] = set()
    for i, raw in enumerate(diffs):
        at = f"{where}[{i}]"
        entry = as_object(raw, at)
        modes = {gp.require(entry, k, str, at) for k in ("a_mode", "b_mode")}
        for key in ("old_path", "new_path"):
            path = gp.require(entry, key, str, at)
            if not path or "\0" in path:
                raise InputError(f"{at}: field '{key}' is not a path: {path!r}")
            # A pattern with a trailing slash matches a submodule only as a directory.
            out.add(f"{path}/" if SUBMODULE in modes else path)
    return out


def version_complete(doc: dict, diffs: list, where: str) -> bool:
    """Does the version list every file? GitLab writes `1000+` when it cut the list."""
    state = gp.require(doc, "state", str, where)
    if "real_size" not in doc:
        raise InputError(f"{where}: missing field 'real_size'")
    size = doc["real_size"]
    if state == "empty":
        return not diffs and size in (None, "", "0")
    return state == "collected" and size == str(len(diffs))


def changed_paths(
    version: object, compare: object, sha: str, names: tuple[str, str]
) -> tuple[set[str], str]:
    """The paths of both documents, and why they are not all of them (or "")."""
    mr = as_object(version, names[0])
    if sha_field(mr, "head_commit_sha", names[0]) != sha:
        raise InputError(f"{names[0]}: asked for the diff of {sha}, got another")
    diffs = gp.require(mr, "diffs", list, names[0])
    merge = as_object(compare, names[1])
    timed_out = gp.require(merge, "compare_timeout", bool, names[1])
    merged = gp.require(merge, "diffs", list, names[1])
    if not version_complete(mr, diffs, names[0]):
        return set(), "diff-incomplete"
    if timed_out:
        return set(), "compare-incomplete"
    return diff_paths(diffs, names[0]) | diff_paths(merged, names[1]), ""


def mr_texts(raw: object, where: str) -> list[tuple[str, str]]:
    doc = as_object(raw, where)
    title = gp.require(doc, "title", str, where)
    if "description" not in doc:
        raise InputError(f"{where}: missing field 'description'")
    # An MR created without one has null.
    body = doc["description"]
    if body is not None:
        body = gp.require(doc, "description", str, where)
    return [("pr-title", title), ("pr-body", body or "")]


def issue_ref(row: dict, where: str) -> str:
    # An issue of another tracker has no iid.
    key = row.get("iid", row.get("id"))
    if isinstance(key, bool) or not isinstance(key, (int, str)):
        raise InputError(f"{where}: an issue without a number: {key!r}")
    if not ISSUE_RE.fullmatch(str(key)):
        raise InputError(f"{where}: not an issue's number: {key!r}")
    return f"#{key}"


# --- commands --------------------------------------------------------------------

CHAIN_FLAGS = {"--chain", "--page-size", "--max-pages"}


def parse(args: list[str], own: set[str], files: int) -> tuple[dict[str, str], list]:
    """ARGS as one value per flag, every flag in OWN given, and FILES file names."""
    flags, rest = gp.parse_flags(args, own)
    for flag in sorted(own):
        if len(flags.get(flag, [])) != 1 or not flags[flag][0]:
            raise UsageError(f"needs {flag} once, with a value")
    if len(rest) != files:
        raise UsageError(f"takes {files} FILE argument(s), got {len(rest)}")
    return {k: v[0] for k, v in flags.items()}, rest


def need_sha(flags: dict[str, str], flag: str = "--sha") -> str:
    if not gp.SHA_RE.fullmatch(flags[flag]):
        raise UsageError(f"{flag} must be a 40-char hex sha, got {flags[flag]!r}")
    return flags[flag]


def read_rows(flags: dict[str, str], chain: str = "--chain") -> list[tuple[dict, str]]:
    """Every row of the chain, each with its place, once it is proven complete."""
    pages = gp.read_pages(
        flags[chain].split(","),
        gp.positive_int("--page-size", flags["--page-size"]),
        gp.positive_int("--max-pages", flags["--max-pages"]),
    )
    return [
        (as_object(row, f"{path}[{i}]"), f"{path}[{i}]")
        for path, page in pages
        for i, row in enumerate(page)
    ]


def cmd_branch(args: list[str]) -> str:
    path = parse(args, set(), 1)[1][0]
    return f"commit={branch_tip(gp.load_json(path), path)}"


def cmd_config(args: list[str]) -> str:
    flags, _ = parse(args, CHAIN_FLAGS, 0)
    rows = [
        {k: gp.require(row, k, str, at) for k in ("name", "mode")}
        for row, at in read_rows(flags)
    ]
    return f"config={config_kind(rows)}"


def cmd_version(args: list[str]) -> str:
    flags, _ = parse(args, CHAIN_FLAGS | {"--sha"}, 0)
    rows = [
        {
            "id": gp.require(row, "id", int, at),
            "head_commit_sha": sha_field(row, "head_commit_sha", at),
        }
        for row, at in read_rows(flags)
    ]
    return f"version={newest_version(rows, need_sha(flags))}"


def cmd_trial(args: list[str]) -> str:
    path = parse(args, set(), 1)[1][0]
    return f"commit={sha_field(as_object(gp.load_json(path), path), 'commit_id', path)}"


def cmd_tied(args: list[str]) -> str:
    flags, files = parse(args, {"--target", "--sha", "--commit"}, 1)
    target, commit = need_sha(flags, "--target"), need_sha(flags, "--commit")
    doc = gp.load_json(files[0])
    # Checks the answer's id, and that there are two parents.
    head_is_second = gp.merges_head(doc, commit, need_sha(flags), files[0])
    return f"tied={int(head_is_second and doc['parent_ids'][0] == target)}"


def cmd_paths(args: list[str]) -> str:
    flags, _ = parse(args, {"--sha", "--version", "--compare", "--out"}, 0)
    names = (flags["--version"], flags["--compare"])
    docs = [gp.load_json(name) for name in names]
    paths, why = changed_paths(docs[0], docs[1], need_sha(flags), names)
    if why:
        return f"unknown={why}"
    try:
        data = "".join(f"{p}\0" for p in sorted(paths)).encode()
        Path(flags["--out"]).write_bytes(data)
    except (OSError, UnicodeEncodeError) as exc:
        raise InputError(f"cannot write the changed paths: {exc}") from exc
    return f"paths={len(paths)}"


def cmd_closing(args: list[str]) -> str:
    own = {"--sha", "--mr", "--commits", "--issues", "--page-size", "--max-pages"}
    flags, _ = parse(args, own | {"--out"}, 0)
    pinned = need_sha(flags)
    commits = [
        (sha_field(row, "id", at), gp.require(row, "message", str, at))
        for row, at in read_rows(flags, "--commits")
    ]
    issues = [issue_ref(row, at) for row, at in read_rows(flags, "--issues")]
    texts = mr_texts(gp.load_json(flags["--mr"]), flags["--mr"])
    if not commits or commits[0][0] != pinned:
        return "commits=-"
    texts = [(f"commit {sha[:12]}", message) for sha, message in commits] + texts
    # A NUL would end the text early, and hide what follows it.
    data = "".join(
        "{}\n{}\0".format(source, text.replace("\0", "\n")) for source, text in texts
    )
    try:
        Path(flags["--out"]).write_bytes(data.encode(errors="replace"))
    except OSError as exc:
        raise InputError(f"cannot write the texts: {exc}") from exc
    return f"commits={len(commits)}\nissues={','.join(issues) or '-'}"


def cmd_text(args: list[str]) -> str:
    path = parse(args, set(), 1)[1][0]
    texts = repr(mr_texts(gp.load_json(path), path))
    return f"text={hashlib.sha256(texts.encode()).hexdigest()}"


COMMANDS = {
    "branch": cmd_branch,
    "config": cmd_config,
    "version": cmd_version,
    "trial": cmd_trial,
    "tied": cmd_tied,
    "paths": cmd_paths,
    "closing": cmd_closing,
    "text": cmd_text,
}


def main(argv: list[str]) -> int:
    if not argv or argv[0] in ("-h", "--help"):
        print(USAGE)
        return 0 if argv else 2
    try:
        if argv[0] not in COMMANDS:
            raise UsageError(f"unknown subcommand {argv[0]!r}")
        line = COMMANDS[argv[0]](argv[1:])
    except UsageError as exc:
        print(f"gitlab-merge-paths: {exc}\n{USAGE}", file=sys.stderr)
        return 2
    except InputError as exc:
        print(f"gitlab-merge-paths: {exc}", file=sys.stderr)
        return 3
    except Exception as exc:  # noqa: BLE001 — the exit-code contract is the point
        print(f"gitlab-merge-paths: unexpected error: {exc!r}", file=sys.stderr)
        return 3
    print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
