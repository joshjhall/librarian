"""lane_tree — what would deleting a golem's worktree lose? (#1777) Read-only.

`worktree-rm.sh` deletes the files, and with them every submodule's repository.
A file or a commit counts as work here when nothing that stays has a copy of it.
"""

from __future__ import annotations

import os
from pathlib import Path

from lane_env import Env, LaneError

# Whatever status.* and submodule.* are configured to leave out.
_STATUS = ("--untracked-files=normal", "--ignore-submodules=none", "--ignored")
# More commits than this are work, without a look at each one.
_MOST_COMMITS = 500


def _git(env: Env, top: Path, *args: str) -> str:
    done = env.git(top, *args)
    if done.rc != 0:
        raise LaneError(f"git failed ({done.why})")
    return done.out


def _same_link(env: Env, top: Path, path: str) -> bool:
    """Whether a "modified" symlink still has its committed target.

    On a macOS bind mount git can report an unchanged link as modified for good.
    worktree-rm.sh passes those too (#768).
    """
    try:
        target = os.readlink(top / path)
    except OSError:
        return False
    blob = env.git(top, "cat-file", "blob", f":{path}")
    return blob.rc == 0 and blob.out == target


def _shown(env: Env, top: Path) -> tuple[int, int]:
    """How many changed paths `git status` names, and how many ignored ones.

    An unchanged link is neither, and a rename is one change.
    """
    rows = iter(_git(env, top, "status", "--porcelain", "-z", *_STATUS).split("\0"))
    changed = ignored = 0
    for row in rows:
        kind, path = row[:2], row[3:]
        if "R" in kind or "C" in kind:
            next(rows, None)  # the old name
        if kind == "!!":
            ignored += 1
        elif row:
            changed += not (kind == " M" and _same_link(env, top, path))
    return changed, ignored


def _hidden(env: Env, top: Path) -> int:
    """How many changed files `status` leaves out because of an index flag.

    These are skip-worktree and assume-unchanged. An absent file holds no work.
    """
    count = 0
    for row in _git(env, top, "ls-files", "-v", "-z").split("\0")[:-1]:
        tag, path = row[0], row[2:]
        if not (tag == "S" or tag.islower()) or not os.path.lexists(top / path):
            continue
        if os.path.islink(top / path):
            count += not _same_link(env, top, path)
            continue
        want = env.git(top, "rev-parse", f":{path}")
        have = env.git(top, "hash-object", "--", path)
        count += want.rc != 0 or have.rc != 0 or want.out != have.out
    return count


def _submodules(env: Env, top: Path) -> tuple[list[Path], int]:
    """Every submodule of ``top`` with a checkout, at any depth.

    Also how many without one have files: `git status` says nothing about those.
    """
    found, stray = [], 0
    for row in _git(env, top, "ls-files", "-s", "-z").split("\0")[:-1]:
        meta, _, path = row.partition("\t")
        where = top / path
        if not meta.startswith("160000 "):
            continue
        if (where / ".git").exists():
            deeper, more = _submodules(env, where)
            found += [where, *deeper]
            stray += more
        elif where.is_dir() and not where.is_symlink():
            stray += _has_files(where)
    return found, stray


def _has_files(where: Path) -> bool:
    try:
        return bool(os.listdir(where))
    except OSError as exc:
        raise LaneError(f"cannot read {where}: {exc.strerror}") from exc


def _git_dir(env: Env, top: Path, which: str) -> Path:
    where = _git(env, top, "rev-parse", "--path-format=absolute", which)
    return Path(where.removesuffix("\n"))


def _module_repos(modules: Path) -> list[Path]:
    """Every repository below a `modules` directory.

    One stays there after `submodule deinit`, or after its submodule is removed.
    """

    def fail(error: OSError) -> None:
        raise LaneError(f"cannot read {error.filename}: {error.strerror}")

    if not modules.exists():
        return []
    walk = os.walk(modules, onerror=fail)
    return [
        Path(at) for at, dirs, files in walk if "HEAD" in files and "objects" in dirs
    ]


def _unpushed(env: Env, repo: Path, copy: Path | None) -> bool:
    """Whether ``repo`` has a commit that neither its remote nor ``copy`` has.

    Stashes, detached commits and local tags count: they go with the repository.
    """
    # git refuses to start when the checkout that the repository names is gone.
    at = (f"--git-dir={repo}", f"--work-tree={repo}")
    own = _git(env, repo, *at, "rev-list", "--all", "--reflog", "--not", "--remotes")
    commits = own.split()
    if not commits or copy is None or not (copy / "HEAD").exists():
        return bool(commits)
    if len(commits) > _MOST_COMMITS:
        return True
    have = ("rev-list", "--no-walk", "--ignore-missing", *commits)
    there = _git(env, copy, f"--git-dir={copy}", f"--work-tree={copy}", *have)
    return bool(set(commits) - set(there.split()))


def look(env: Env, top: Path) -> tuple[int, int]:
    """How much work the worktree ``top`` holds, and how many ignored paths.

    Ignored files do not count as work: every worktree has some.
    """
    work, ignored = _shown(env, top)
    work += _hidden(env, top)
    modules = _git_dir(env, top, "--git-dir") / "modules"
    # The main checkout's own copies, which teardown leaves.
    kept = _git_dir(env, top, "--git-common-dir") / "modules"
    repos: dict[Path, Path | None] = {
        repo: kept / repo.relative_to(modules) for repo in _module_repos(modules)
    }
    checkouts, stray = _submodules(env, top)
    work += stray
    for checkout in checkouts:
        changed, more = _shown(env, checkout)
        work += changed + _hidden(env, checkout)
        ignored += more
        repos.setdefault(_git_dir(env, checkout, "--git-dir"), None)
    work += sum(_unpushed(env, repo, copy) for repo, copy in repos.items())
    return work, ignored
