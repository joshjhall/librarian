"""tracks_meta — the issue facts tracks.py plans with (#1647).

One `Issue` per number: effort, labels, state, the paths its body
names, the issues it depends on, and the issue it is a follow-up of. For an
in-flight lane head, also the files its open PR/MR changes.

GitHub is read with one GraphQL query per GITHUB_CHUNK issues, more than a real
queue holds, so the call count does not grow with it. GitLab is read with one
`issues?iids[]=` call per GITLAB_CHUNK plus the MR lookups. Dependencies come from
the body, plus GitHub's native blocked-by links; GitLab has no such field on every
tier, so there only the body counts. `--meta FILE` replaces both for an offline run
(`blocked_by` and the two times are optional):

  {"issues": {"12": {"state": "closed", "labels": ["effort/small"], "body": "",
                     "blocked_by": [11], "created_at": "2026-12-01T10:00:00Z",
                     "closed_at": "2026-12-02T10:00:00Z"}},
   "prs": {"12": ["plugins/x.sh"]}}

An issue the forge does not return is an error, never a guess: a missing weight
or a missed dependency would move the wrong work.
"""

from __future__ import annotations

import datetime
import functools
import json
import re
import subprocess
from collections.abc import Callable, Iterable, Iterator
from dataclasses import dataclass, field, replace
from pathlib import Path
from urllib.parse import quote

# Measured: 122 issues answer in 0.9 s, as one query of about 20 KB.
GITHUB_CHUNK = 200
# GitLab caps per_page at 100.
GITLAB_CHUNK = 50
CALL_TIMEOUT = 60
# Who may set a golem's scope in a comment: those who can push. GitHub reports
# `maintain` as write and `triage` as read.
GITHUB_PUSH = ("admin", "write")
GITLAB_DEVELOPER = 30
# Pages of 100 comments to read before giving up.
COMMENT_PAGES = 50
# A comment's author as the forge names one, and a test of a comment's body.
Author = int | str | None
Wanted = Callable[[str], bool]

EFFORT_WEIGHT = {"trivial": 1, "small": 2, "medium": 4, "large": 8}
SEVERITIES = ("critical", "high", "medium", "low")
# An unlabelled issue counts as medium, so unknown work is not read as free.
DEFAULT_WEIGHT = EFFORT_WEIGHT["medium"]

# No #0, and at most 9 digits: neither is an issue, and int() refuses a huge run.
_REF = r"#([1-9]\d{0,8})\b"
# Emphasis and a colon may follow the phrase: `**Blocked by:** #5`.
_DEP = re.compile(r"(?<![^\W_])(?:blocked[ -]by|depends[ -]on)[*_: \t]*", re.I)
# References joined by commas and `and`, which may sit on either side of a line break.
_DEP_RUN = re.compile(r"(?:[ \t*_]|,\s*|\s*\band\b\s*(?=[*_]*#\d)|#\d{1,9}\b)*", re.I)
_PARAGRAPH_END = re.compile(r"\n[ \t\r]*\n")
_BULLET = r"(?:(?:[-*+]|\d+[.)])[ \t]+)"
_BOX = r"(?:\[[ xX]\][ \t]+)?(?=[*_]*#\d)"
# The first line under the phrase, and each line after it. Past a blank line only a
# bullet continues the list: `#2 was the first report` there is a new paragraph.
_DEP_ITEM = re.compile(rf"\s*{_BULLET}?{_BOX}")
_DEP_NEXT = re.compile(
    rf"(?:\n[ \t]*(?:{_BULLET}|and[ \t]+)?|\s*{_BULLET}){_BOX}", re.I
)
# What leaves an inline run open, so that the lines below continue it: a trailing
# comma, `and`, or both, with or without closing emphasis around them.
_DEP_OPEN = re.compile(r"[*_ \t]*(?:,[,*_ \t\r]*(?:and\b)?|and\b)[*_ \t\r]*", re.I)
# In order of how clearly the phrase names a source. `Refs` is last because it is
# also used for loose cross-references.
_SOURCE = [
    re.compile(r"\bfollow-?\s?up\s+(?:of|to|from)\s+(?:PR\s+)?" + _REF, re.I),
    re.compile(r"\bdeferred\s+from\s+(?:PR\s+)?" + _REF, re.I),
    re.compile(r"\bfound\s+(?:in|on|by|while|during)\b[^.\n#]{0,60}" + _REF, re.I),
    re.compile(r"\brefs:?\s+(?:PR\s+)?" + _REF, re.I),
]
# Bounded and anchored, so one long word is not rescanned from each letter.
_URL = re.compile(r"\b\w{1,32}://\S+")
_EXT = "sh|py|js|mjs|cjs|ts|tsx|jsx|md|yml|yaml|json|jsonl|toml|css|html|rs|go|rb|swift"
_PATH = re.compile(
    rf"(?<![\w./-])(?:[\w.-]+/)+(?:[\w.-]*\w)?|(?<![\w./-])[\w.-]*\w\.(?:{_EXT})\b"
)


class MetaError(Exception):
    """Issue metadata is unavailable or unreadable: exit 4."""


@dataclass(frozen=True)
class Issue:
    number: int
    state: str = "open"
    labels: frozenset[str] = frozenset()
    paths: frozenset[str] = frozenset()
    deps: frozenset[int] = frozenset()
    source: int | None = None
    created: datetime.datetime | None = None
    closed_at: datetime.datetime | None = None

    @property
    def closed(self) -> bool:
        return self.state == "closed"

    @property
    def effort(self) -> str | None:
        for name in EFFORT_WEIGHT:
            if f"effort/{name}" in self.labels:
                return name
        return None

    @property
    def weight(self) -> int:
        return EFFORT_WEIGHT.get(self.effort or "", DEFAULT_WEIGHT)

    @property
    def severity(self) -> str | None:
        for name in SEVERITIES:
            if f"severity/{name}" in self.labels:
                return name
        return None

    @property
    def components(self) -> frozenset[str]:
        return frozenset(n for n in self.labels if n.startswith("component/"))


@dataclass
class Meta:
    issues: dict[int, Issue] = field(default_factory=dict)
    prs: dict[int, frozenset[str]] = field(default_factory=dict)

    def get(self, number: int) -> Issue:
        if number not in self.issues:
            raise MetaError(f"no metadata for #{number}")
        return self.issues[number]


def parse_time(text: str | None) -> datetime.datetime | None:
    """A forge timestamp; one without an offset is UTC."""
    if text is None:
        return None
    try:
        found = datetime.datetime.fromisoformat(text)
    except (TypeError, ValueError) as exc:
        raise MetaError(f"not a timestamp: {text!r}") from exc
    return found if found.tzinfo else found.replace(tzinfo=datetime.UTC)


def body_paths(body: str) -> frozenset[str]:
    """Repo paths the body names: `dir/`, `dir/file`, or a bare `file.ext`."""
    found = set()
    for token in _PATH.findall(_URL.sub(" ", body)):
        token = token.removeprefix("./")
        # Prose such as `and/or` is not a path: require a file extension, or a
        # trailing slash marking a directory.
        # `plugins/` alone would overlap nearly every issue, so a directory needs
        # two levels to say anything.
        deep = token.endswith("/") and token.count("/") > 1
        if deep or re.search(rf"\.(?:{_EXT})$", token):
            found.add(token)
    return frozenset(found)


def body_deps(body: str) -> frozenset[int]:
    """Issues named after "Blocked by" or "Depends on", inline or as a list."""
    found: set[int] = set()
    listed = 0  # where the last list ended; a phrase before it is inside that list
    for phrase in _DEP.finditer(body):
        stop = _PARAGRAPH_END.search(body, phrase.end())
        run = _DEP_RUN.match(body, phrase.end(), stop.start() if stop else len(body))
        found.update(int(n) for n in re.findall(_REF, run[0]))
        if phrase.start() < listed:
            continue
        refs = run[0].rstrip(", \t\r\n*_")
        is_open = _DEP_OPEN.match(body, run.start() + len(refs))
        if is_open:  # `Depends on #1,` or `Depends on #1 and`, then bullets
            item = _DEP_NEXT.match(body, is_open.end())
        elif "#" not in refs and body[run.end() : run.end() + 1] in ("\n", "\r"):
            item = _DEP_ITEM.match(body, run.end())
        else:
            continue
        while item:
            # An item is one line: a run past a trailing comma would eat the next
            # item. The rest of the line may mention other issues in passing.
            end = body.find("\n", item.end())
            listed = end if end >= 0 else len(body)
            run = _DEP_RUN.match(body, item.end(), listed)
            found.update(int(n) for n in re.findall(_REF, run[0]))
            item = _DEP_NEXT.match(body, end) if end >= 0 else None
    return frozenset(found)


def body_source(body: str) -> int | None:
    for pattern in _SOURCE:
        match = pattern.search(body)
        if match:
            return int(match.group(1))
    return None


def make_issue(
    number: int,
    state: str,
    labels: list[str],
    body: str,
    native: Iterable[int] = (),
    times: tuple[str | None, str | None] = (None, None),
) -> Issue:
    """``native`` is the forge's own blocked-by links, added to the body's.

    ``times`` is when the issue was created and closed.
    """
    return Issue(
        number=number,
        state="closed" if state.lower() in ("closed", "merged") else "open",
        labels=frozenset(labels),
        paths=body_paths(body),
        deps=(body_deps(body) | set(native)) - {number},
        source=body_source(body),
        created=parse_time(times[0]),
        closed_at=parse_time(times[1]),
    )


def _same(a: str, b: str) -> bool:
    if a == b:
        return True
    short, long = sorted((a, b), key=len)
    if short.endswith("/"):
        return long.startswith(short) or f"/{short}" in f"/{long}"
    return long.endswith(f"/{short}")


def overlap(a: frozenset[str], b: frozenset[str]) -> int:
    """How many of ``a``'s paths touch ``b``.

    A body often names a file without its directory, so `x.sh` matches
    `dir/x.sh`, and `dir/` matches everything below it.
    """
    return sum(1 for p in a if any(_same(p, q) for q in b))


def from_file(path: Path) -> Meta:
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
        meta = Meta()
        for key, item in raw.get("issues", {}).items():
            meta.issues[int(key)] = make_issue(
                int(key),
                item.get("state", "open"),
                list(item.get("labels", [])),
                item.get("body", ""),
                [int(n) for n in item.get("blocked_by", [])],
                (item.get("created_at"), item.get("closed_at")),
            )
        for key, files in raw.get("prs", {}).items():
            meta.prs[int(key)] = frozenset(files)
    except (OSError, ValueError, AttributeError, TypeError) as exc:
        raise MetaError(f"cannot read --meta {path}: {exc}") from exc
    return meta


def run(argv: list[str], partial: bool = False) -> str:
    """One bounded forge call. Any failure is loud, with the tool's own words.

    ``partial`` accepts a non-zero exit that still printed something: gh does
    that when one GraphQL alias of many resolves to nothing.
    """
    try:
        done = subprocess.run(
            argv, capture_output=True, text=True, timeout=CALL_TIMEOUT, check=False
        )
    except FileNotFoundError as exc:
        raise MetaError(f"{argv[0]} not found on PATH") from exc
    except subprocess.TimeoutExpired as exc:
        raise MetaError(f"{argv[0]} gave no answer in {CALL_TIMEOUT}s") from exc
    if done.returncode != 0 and not (partial and done.stdout.strip()):
        why = done.stderr.strip() or done.stdout.strip() or "(no output)"
        raise MetaError(f"{argv[0]} exited {done.returncode}: {why[:400]}")
    return done.stdout


def call_json(argv: list[str], partial: bool = False) -> object:
    out = run(argv, partial)
    try:
        return json.loads(out)
    except ValueError as exc:
        raise MetaError(f"{argv[0]} did not answer with JSON: {out[:200]}") from exc


def _member(argv: list[str]) -> dict | None:
    """The forge's record of one member, or None when it knows no such member."""
    try:
        return call_json(argv)
    except MetaError as exc:
        # Not a member at all is an answer; any other failure is not.
        if re.search(r"\b404 not found|\bHTTP 404\b", str(exc), re.I):
            return None
        raise


def _newest(
    comments: Iterable[tuple[str, Author]],
    wanted: Wanted,
    trusted: Callable[[Author], bool],
) -> str | None:
    """The first ``wanted`` comment by a trusted author.

    Only the author of a wanted one is looked up, and only once: each lookup
    costs a call, and anyone can post many wanted comments on a public issue.
    """
    vetted = functools.cache(trusted)
    return next((b for b, who in comments if wanted(b) and vetted(who)), None)


class GitHub:
    """Reads through `gh api graphql`; `{owner}`/`{repo}` are filled in by gh."""

    def __init__(self, branch_prefix: str) -> None:
        self.prefix = branch_prefix

    def query(self, fields: str, partial: bool = False) -> dict:
        text = (
            "query($owner:String!,$repo:String!)"
            "{repository(owner:$owner,name:$repo){" + fields + "}}"
        )
        argv = ["gh", "api", "graphql", "-F", "owner={owner}", "-F", "repo={repo}"]
        data = call_json([*argv, "-f", f"query={text}"], partial)
        for error in data.get("errors") or []:
            # Only a number that does not exist may read as an absent answer.
            if not partial or error.get("type") != "NOT_FOUND":
                raise MetaError(f"gh answered with an error: {str(error)[:200]}")
        repo = (data.get("data") or {}).get("repository")
        if repo is None:
            raise MetaError(f"gh answered without repository data: {str(data)[:200]}")
        return repo

    def issues(self, numbers: list[int], absent_ok: bool = False) -> dict[int, Issue]:
        found = {}
        for at in range(0, len(numbers), GITHUB_CHUNK):
            repo = self.query(
                "nameWithOwner "
                + " ".join(
                    f"i{n}:issue(number:{n})"
                    "{state body createdAt closedAt labels(first:50){nodes{name}}"
                    "blockedBy(first:50){pageInfo{hasNextPage}"
                    "nodes{number repository{nameWithOwner}}}}"
                    for n in numbers[at : at + GITHUB_CHUNK]
                ),
                partial=absent_ok,
            )
            for n in numbers[at : at + GITHUB_CHUNK]:
                item = repo.get(f"i{n}")
                if item is None and absent_ok:
                    continue
                if item is None:
                    raise MetaError(f"the forge has no issue #{n}")
                labels = [node["name"] for node in item["labels"]["nodes"]]
                blocked = item["blockedBy"]
                if blocked["pageInfo"]["hasNextPage"]:
                    raise MetaError(f"#{n} is blocked by over 50 issues")
                # Another repository's number would name the wrong issue here.
                native = [
                    node["number"]
                    for node in blocked["nodes"]
                    if node["repository"]["nameWithOwner"] == repo["nameWithOwner"]
                ]
                found[n] = make_issue(
                    n,
                    item["state"],
                    labels,
                    item["body"] or "",
                    native,
                    (item["createdAt"], item["closedAt"]),
                )
        return found

    def open_pr_files(self, number: int) -> frozenset[str] | None:
        """Files of the open PR on the issue's branch, or None without one.

        A fork can use the same branch name, so only PRs from this repository
        count: anyone can open the other kind.
        """
        branch = json.dumps(f"{self.prefix}{number}")
        repo = self.query(
            f"pullRequests(headRefName:{branch},states:OPEN,first:100)"
            "{pageInfo{hasNextPage} nodes{number isCrossRepository}}"
        )
        if repo["pullRequests"]["pageInfo"]["hasNextPage"]:
            raise MetaError(f"over 100 open PRs use the branch name of #{number}")
        ours = [
            node["number"]
            for node in repo["pullRequests"]["nodes"]
            if not node["isCrossRepository"]
        ]
        if not ours:
            return None
        return frozenset().union(*(self._pr_files(pull) for pull in ours))

    def _pr_files(self, pull: int) -> set[str]:
        """Both names of a renamed file: GraphQL would give only the new one."""
        files: set[str] = set()
        for page in range(1, 31):
            path = f"repos/{{owner}}/{{repo}}/pulls/{pull}/files"
            rows = call_json(["gh", "api", f"{path}?per_page=100&page={page}"])
            files.update(row["filename"] for row in rows)
            files.update(
                row["previous_filename"] for row in rows if "previous_filename" in row
            )
            if len(rows) < 100:
                return files
        # The endpoint stops at 3000 files without saying so.
        raise MetaError(f"PR #{pull} changes 3000 or more files")

    def pr_issues(self, numbers: list[int]) -> dict[int, int]:
        """PR number -> the issue its branch ships, for those that are PRs."""
        found = {}
        for at in range(0, len(numbers), GITHUB_CHUNK):
            repo = self.query(
                " ".join(
                    f"n{n}:issueOrPullRequest(number:{n})"
                    "{... on PullRequest{headRefName isCrossRepository}}"
                    for n in numbers[at : at + GITHUB_CHUNK]
                ),
                # A body may cite a number that does not exist; that is no PR.
                partial=True,
            )
            for n in numbers[at : at + GITHUB_CHUNK]:
                pull = repo.get(f"n{n}") or {}
                if not pull or pull["isCrossRepository"]:
                    continue
                issue = branch_issue(pull["headRefName"], self.prefix)
                if issue is not None:
                    found[n] = issue
        return found

    def trusted_comment(self, number: int, wanted: Wanted) -> str | None:
        """The newest ``wanted`` comment by someone who can push here, or None.

        Anyone can comment on a public issue, so nobody else's may set scope.
        """
        return _newest(self._comments(number), wanted, self._can_push)

    def _comments(self, number: int) -> Iterator[tuple[str, str | None]]:
        """(body, author) newest first; the author is None for our own comment."""
        before = ""
        for _ in range(COMMENT_PAGES):
            repo = self.query(
                f"issue(number:{number}){{comments(last:100{before}){{"
                "pageInfo{hasPreviousPage startCursor}"
                " nodes{body viewerDidAuthor author{login}}}}"
            )
            comments = repo["issue"]["comments"]
            for node in reversed(comments["nodes"]):
                # A deleted account has no author, and can push nowhere.
                login = (node["author"] or {"login": ""})["login"]
                yield node["body"], None if node["viewerDidAuthor"] else login
            if not comments["pageInfo"]["hasPreviousPage"]:
                return
            before = f",before:{json.dumps(comments['pageInfo']['startCursor'])}"
        raise MetaError(f"#{number} has over {COMMENT_PAGES * 100} comments")

    def _can_push(self, login: str | None) -> bool:
        if login is None:
            return True
        if not login:
            return False
        path = f"repos/{{owner}}/{{repo}}/collaborators/{quote(login, safe='')}"
        row = _member(["gh", "api", f"{path}/permission"])
        return row is not None and row["permission"] in GITHUB_PUSH

    def comment(self, number: int, body: str) -> None:
        run(["gh", "issue", "comment", str(number), "--body", body])


class GitLab:
    """Reads through `glab api`; `:id` is the current project."""

    def __init__(self, branch_prefix: str) -> None:
        self.prefix = branch_prefix

    def issues(self, numbers: list[int], absent_ok: bool = False) -> dict[int, Issue]:
        found = {}
        for at in range(0, len(numbers), GITLAB_CHUNK):
            chunk = numbers[at : at + GITLAB_CHUNK]
            query = "&".join(f"iids[]={n}" for n in chunk)
            rows = call_json(
                ["glab", "api", f"projects/:id/issues?per_page=100&{query}"]
            )
            for item in rows:
                # Scoped labels are spelled `effort::small` on GitLab.
                labels = [name.replace("::", "/") for name in item["labels"]]
                n = item["iid"]
                found[n] = make_issue(
                    n,
                    item["state"],
                    labels,
                    item["description"] or "",
                    times=(item["created_at"], item["closed_at"]),
                )
            for n in chunk:
                if n not in found and not absent_ok:
                    raise MetaError(f"the forge has no issue #{n}")
        return found

    def open_pr_files(self, number: int) -> frozenset[str] | None:
        branch = quote(f"{self.prefix}{number}", safe="")
        rows = call_json(
            [
                "glab",
                "api",
                "projects/:id/merge_requests?state=opened&per_page=100"
                f"&source_branch={branch}",
            ]
        )
        if len(rows) == 100:
            raise MetaError(f"100 or more open MRs use the branch name of #{number}")
        # As on GitHub: a fork's MR can carry the same branch name.
        ours = [
            row["iid"]
            for row in rows
            if row["source_project_id"] == row["target_project_id"]
        ]
        if not ours:
            return None
        return frozenset().union(*(self._mr_files(iid) for iid in ours))

    def _mr_files(self, iid: int) -> set[str]:
        files: set[str] = set()
        page = 1
        while True:
            diffs = call_json(
                [
                    "glab",
                    "api",
                    f"projects/:id/merge_requests/{iid}/diffs?per_page=100&page={page}",
                ]
            )
            files.update(d[key] for d in diffs for key in ("old_path", "new_path"))
            if len(diffs) < 100:
                return files
            page += 1

    def pr_issues(self, numbers: list[int]) -> dict[int, int]:
        # GitLab numbers issues and MRs separately, so `#N` is always an issue.
        return {}

    def trusted_comment(self, number: int, wanted: Wanted) -> str | None:
        """As on GitHub: the newest ``wanted`` note by a developer or above."""
        return _newest(self._comments(number), wanted, self._is_developer)

    def _comments(self, number: int) -> Iterator[tuple[str, int]]:
        path = f"projects/:id/issues/{number}/notes?per_page=100"
        for page in range(1, COMMENT_PAGES + 1):
            order = f"sort=desc&order_by=created_at&page={page}"
            rows = call_json(["glab", "api", f"{path}&{order}"])
            for row in rows:
                yield row["body"], row["author"]["id"]
            if len(rows) < 100:
                return
        raise MetaError(f"#{number} has {COMMENT_PAGES * 100} or more notes")

    def _is_developer(self, user: int) -> bool:
        row = _member(["glab", "api", f"projects/:id/members/all/{user}"])
        return row is not None and row["access_level"] >= GITLAB_DEVELOPER

    def comment(self, number: int, body: str) -> None:
        run(["glab", "issue", "note", str(number), "--message", body])


def branch_issue(branch: str, prefix: str) -> int | None:
    rest = branch.removeprefix(prefix) if branch.startswith(prefix) else ""
    return (int(rest) or None) if rest.isascii() and rest.isdigit() else None


def _name_sources(forge: GitHub | GitLab, issues: dict[int, Issue]) -> dict[int, Issue]:
    """Replace a source that is a golem's PR with the issue that PR ships.

    "Deferred from PR #N" names a PR; the lanes hold issues.
    """
    cited = {i.source for i in issues.values() if i.source is not None}
    shipped = forge.pr_issues(sorted(cited - set(issues)))
    named = dict(issues)
    for n, issue in issues.items():
        if issue.source in shipped:
            source = shipped[issue.source]
            named[n] = replace(issue, source=None if source == n else source)
    return named


def fetch(forge: GitHub | GitLab, numbers: set[int], heads: set[int]) -> Meta:
    """Metadata for ``numbers``, plus PR files for the open issues in ``heads``."""
    try:
        meta = Meta(issues=_name_sources(forge, forge.issues(sorted(numbers | heads))))
        for head in sorted(heads):
            if meta.issues[head].closed:
                continue
            files = forge.open_pr_files(head)
            if files is not None:
                meta.prs[head] = files
    except (KeyError, TypeError, AttributeError) as exc:
        raise MetaError(f"unexpected answer from the forge: {exc!r}") from exc
    return meta


def fetch_source(forge: GitHub | GitLab, number: int) -> Issue | None:
    """A cited source, or None: a body may cite a PR or a number that is unused."""
    return fetch_sources(forge, {number}).get(number)


def fetch_sources(forge: GitHub | GitLab, numbers: set[int]) -> dict[int, Issue]:
    """The cited sources that exist, read together."""
    try:
        return _name_sources(forge, forge.issues(sorted(numbers), absent_ok=True))
    except (KeyError, TypeError, AttributeError) as exc:
        raise MetaError(f"unexpected answer from the forge: {exc!r}") from exc
