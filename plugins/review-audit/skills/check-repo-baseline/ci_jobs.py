"""CI jobs as check-repo-baseline's rules see them (#1592, #1746).

`read_jobs` folds a file's YAML rows into one `Job` per job, for the merge-gate rule
in ci_hook_rules.py and for `secret_range_gaps`, which decides whether the gitleaks
jobs scan every commit of a change.

This module returns answers and emits no row: the category gates read only the
modules patterns.py imports, so a slug written here would be missed. The bash twin of
all of it is in ci-hook-rules.sh; keep every regex readable the same way by POSIX awk.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field

from shell_text import PRINTS
from yaml_paths import MAX_LINE, Row, cut

# Flags may precede the subcommand; these take their value as the next word. No
# value starts with a dash: two ways to read one flag would cost exponential time.
_GITLEAKS_FLAGS = (
    "((-[bcfilrs]|--(baseline-path|config|exit-code|gitleaks-ignore-path|log-level"
    "|report-format|report-path|source)) +[^- ][^ ]* +|-[^ ]+ +)*"
)
_GITLEAKS = re.compile(
    f"(^|[ ;&|(/])gitleaks +{_GITLEAKS_FLAGS}"
    "(detect|git|dir|directory|file|protect)([ ;&|)]|$)"
)
_TREE_ONLY = re.compile(
    f"gitleaks +{_GITLEAKS_FLAGS}(dir|directory|file|protect)([ ;&|)]|$)"
    "|--no-git|--staged"
)
_LAST_COMMIT = re.compile(
    r"""HEAD~1?([^0-9~]|$)|HEAD\^|--log-opts[= ]["']?-(n *)?1(["' ]|$)"""
)
# A commit range (`base..HEAD`), and not a path through `../`.
_RANGE = re.compile(r"""([^ /.="']|[^ =]["'])[.][.]([^/]|$)|=["']?[.][.][^/ ."']""")
# A branch that can choose the scan's range: it names a commit, and `|| true` or
# its like does not choose anything.
_DECIDES = re.compile(r"(^|[ ;&|])(if|case) |:-|:[+]|[|][|]")
_GIVES_UP = re.compile(
    "[|][|] *(true|:|exit|return|echo|printf)"
    """([;&]|[^A-Za-z0-9_;&|"']([^;&|"']|"[^"]*"|'[^']*')*|$)"""
)
_RANGE_WORD = re.compile(
    "(^|[^a-z])(base|before|after|from|since|start|first|prev|previous|parent|sha"
    "|ref|range|commits?|event|log-opts)([^a-z]|$)"
)
_GATE_NAME = re.compile(
    "^gate$|(^|[^a-z])((merge|pr|ci)[-_]?gate|all-green|ci-(ok|success|pass(ed)?)"
    "|required-checks)([^a-z]|$)"
)
# A job for change requests has a base; one for every other event has none.
_REQUEST = re.compile("(pull|merge)_request|merge_group|CI_MERGE_REQUEST_")
# A term that also holds with no request: `!= x`, `== null` and what GitHub takes for
# null, a negation, or a push named beside the request. `!= null` asks for one.
_NO_REQUEST = re.compile(
    """!= *([^n"' ]|n[^u]|["'][^"'])|== *(null|false|0([^0-9]|$)|""|'')"""
    """|(null|false|""|''|(^|[^0-9])0) *==|<"""
    "|(^|[ {])![^=]|(^|[^a-z_])push([^a-z_]|$)"
)
_LIST = re.compile(r"\[[^][]*\]")
_GROUP = re.compile("[(][^()]*[)]")
_ONLY_REF = re.compile("^only(/refs)?(/[0-9]+)?$")
_FLOW_IF = re.compile(r"""(^|[^a-z_])if: *("([^"\\]|\\.)*"|'[^']*'|[^,]*)""")
_FLOW_REFS = re.compile(r"refs: *(\[[^]]*|[^,}]*)")
_NEVER = re.compile("""when: *["']?never""")
# Matched in lower case: GitHub reads function names in any.
_NEEDS_RESULT = re.compile(r"needs[^ ]*result|tojson *[(] *needs *[)]")
_ALWAYS = re.compile(r"always *[(] *[)]")
_NOT_JOBS = (
    "stages default variables include workflow image services cache before_script"
    " after_script spec"
).split()


@dataclass
class Job:
    line: int
    needs: bool = False
    always: bool = False
    result: bool = False
    named: bool = False
    checkout: bool = False
    deep: bool = False
    decides: bool = False
    action: bool = False
    scans: list[str] = field(default_factory=list)
    # each way to start it -> its condition; `never` holds the ways that do not
    starts: dict[str, str] = field(default_factory=dict)
    never: set[str] = field(default_factory=set)

    def start(self, way: str, text: str) -> None:
        self.starts[way] = cut(f"{self.starts.get(way, '')} {text}", MAX_LINE)

    def always_has_base(self) -> bool:
        """Only change requests start the job, whichever way it starts."""
        ways = [text for way, text in self.starts.items() if way not in self.never]
        return bool(ways) and all(map(only_requests, ways))


def only_requests(text: str) -> bool:
    """TEXT, a condition, holds for a change request only: each alternative asks for
    one, whether `||` or the `|` of a pattern parts them. Groups are replaced by their
    own answer, the innermost first. A JSON list that names another event asks for none:
    `contains(fromJSON('["pull_request", "schedule"]'), github.event_name)`."""

    def asks(part: str) -> bool:
        return all(
            any(_REQUEST.search(t) and not _NO_REQUEST.search(t) for t in alt)
            for alt in (either.split("&&") for either in re.split("[|]+", part))
        )

    def listed(m: re.Match[str]) -> str:
        names = m.group(0)[1:-1].split(",")
        return m.group(0) if all(map(_REQUEST.search, names)) else " other "

    text = _LIST.sub(listed, text)
    while m := _GROUP.search(text):
        answer = " pull_request " if asks(m.group(0)[1:-1]) else " other "
        text = text[: m.start()] + answer + text[m.end() :]
    return asks(text)


def read_start(job: Job, inner: str, value: str) -> None:
    """Note a GitHub `if`, a GitLab `rules` item or an `only` ref."""
    parts = inner.split("/")
    if inner == "if":
        job.start(inner, value)
    elif _ONLY_REF.match(inner):
        if value[:1] == "{":
            value = m.group(1) if (m := _FLOW_REFS.search(value)) else ""
        refs = re.split("[][,\"' ]+", value) if value[:1] == "[" else [value]
        for ref in filter(None, refs):
            job.start("only " + ref, ref)
    elif parts[0] == "rules" and value[:1] not in ("*", "!"):  # not an alias
        if len(parts) < 3:  # a flow map, or a flow list of them
            items = re.split("[}] *, *[{]", value) if "{" in value else []
            for index, item in enumerate(items):
                asked = _FLOW_IF.search(item)
                text = asked.group(0).replace("\\", "") if asked else ""
                job.start(f"{inner} {index}", text)
                if _NEVER.search(item):
                    job.never.add(f"{inner} {index}")
            return
        way = "/".join(parts[:2])
        job.start(way, value if parts[2] == "if" else "")
        if parts[2] == "when" and value == "never":
            job.never.add(way)


def read_jobs(rows: list[Row], gitlab: bool) -> dict[str, Job]:
    jobs: dict[str, Job] = {}
    for number, path, value in rows:
        parts = path.split("/")
        if gitlab:
            if parts[0] in _NOT_JOBS:
                continue
            name, inner = parts[0], "/".join(parts[1:])
        else:
            if parts[0] != "jobs" or len(parts) < 2:
                continue
            name, inner = parts[1], "/".join(parts[2:])
        job = jobs.setdefault(name, Job(number))
        job.named = bool(_GATE_NAME.search(name))
        if inner.split("/")[-1] == "name":
            continue  # a label, whatever command it quotes
        job.needs |= inner.split("/")[0] == "needs"
        job.always |= inner == "if" and bool(_ALWAYS.search(value.lower()))
        job.result |= bool(_NEEDS_RESULT.search(value.lower()))
        read_start(job, inner, value)
        # A condition says whether something runs, not which range it scans.
        if not re.search("(^|/)if$|^(rules|only)(/|$)", inner):
            choice = _GIVES_UP.sub(" ", value)
            job.decides |= bool(
                _DECIDES.search(choice) and _RANGE_WORD.search(choice.lower())
            )
        if inner.endswith("uses"):
            job.checkout |= "/checkout@" in value
            job.action |= "/gitleaks-action" in value
        job.deep |= inner.endswith("/fetch-depth") and value == "0"
        job.deep |= inner.endswith("/with") and bool(
            re.search(r"""fetch-depth: *["']?0|^[*]""", value)
        )
        # What a job inherits is not followed, so it may well be the full depth.
        job.deep |= "--unshallow" in value or inner in ("extends", "<<")
        job.deep |= full_depth(inner, value)
        run = PRINTS.sub(" ", value)
        if _GITLEAKS.search(run):
            job.scans.append(run)
    return jobs


def full_depth(path: str, value: str) -> bool:
    """A GitLab setting that clones the whole history, or an alias that may."""
    if path == "variables/GIT_DEPTH":
        return value == "0"
    return path == "variables" and bool(
        re.search(r"""GIT_DEPTH: *["']?0|^[*]""", value)
    )


def triggered_by(rows: list[Row], event: str) -> bool:
    rx = re.compile(f"(^|[^a-z_]){event}([^a-z_]|$)")
    return any(
        re.match("on(/[^/]*)?$", path) and rx.search(path[2:] + " " + value)
        for _, path, value in rows
    )


def secret_range_gaps(rows: list[Row], jobs: dict[str, Job], gitlab: bool) -> list[str]:
    """Why the gitleaks jobs miss part of a change, or nothing."""
    on_push = gitlab or triggered_by(rows, "push")
    deep = any(
        full_depth(p, v)
        or (p.split("/")[0] in ("before_script", "default") and "--unshallow" in v)
        for _, p, v in rows
    )
    causes = set()
    for job in jobs.values():
        if not job.scans and not job.action:
            continue
        tree = [ln for ln in job.scans if _TREE_ONLY.search(ln)]
        if job.scans and len(tree) == len(job.scans):
            causes.add("it reads files and no commits")
            continue
        if (gitlab or job.checkout) and not (deep or job.deep):
            causes.add("the checkout is shallow")
        if any(map(_LAST_COMMIT.search, job.scans)):
            causes.add("it reads only the last commit")
        elif (
            job.scans
            and on_push
            and not (job.decides or job.always_has_base())
            and all(_RANGE.search(ln) for ln in job.scans if ln not in tree)
        ):
            causes.add("it has no full-history branch for a push with no base")
    return sorted(causes)
