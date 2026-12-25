"""Hook-entry and CI-config rules for check-repo-baseline (#1592).

patterns.py asks whether a tool runs at all. This module asks whether the hooks
and CI around it have the shape core.md section 8 lists: skip guards, staged-file
scoping, one version source, pinned actions and images, a merge gate, a secret
scan over the whole range, the listed stage, and a CI security stage.

Those are questions about one hook entry or one CI job, so the text is read as
YAML paths first. `flatten` is a small reader for the YAML these files use: maps,
dash lists, block scalars and continued values. A flow map or list stays raw text.
It is not a YAML parser, and a rule that cannot read a value stays silent.

Evidence never quotes the scanned repo. It holds tool names from baseline.tsv,
counts and line numbers. ci-hook-rules.sh is the bash twin; keep every regex here
readable the same way by POSIX awk.
"""

from __future__ import annotations

import re
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field

Row = tuple[int, str, str]  # line number, `a/b/0/c` path, value
Emit = Callable[[str, str, str, str], None]
Runs = Callable[[list[str], list[str], str], bool]

SECURITY_RX = (
    "gitleaks|trufflehog|detect-secrets|git-secrets|trivy|grype|semgrep|codeql"
    "|osv-scanner|snyk|bandit|pip-audit|govulncheck|dependency-review|sast"
    "|cargo[ -](audit|deny)|(npm|pnpm|yarn) +audit|[Ss]ecurity"
    "|secret[-_ ]?(scan|detection)[a-z]*"
    # GitLab's own CI templates and components
    "|[SD]AST|dast|Secret-Detection|(dependency|Dependency|container|Container)-[Ss]canning"
)


@dataclass
class Tool:
    """One applicable baseline.tsv row, as far as these rules need it."""

    name: str
    pattern: str
    stages: list[str]
    ref: str
    staged: bool  # it checks files, so a hook should pass it the staged ones
    fix: str  # ERE for a run that rewrites files, or ""


@dataclass
class Inputs:
    tools: list[Tool]
    tracked: set[str]
    hook_file: str = ""
    hooks: list[str] = field(default_factory=list)
    # stage -> (its own text, what that text runs); an absent stage has no key
    stages: dict[str, tuple[list[str], list[str]]] = field(default_factory=dict)
    hook_certainty: str = "HIGH"
    # CI file -> its raw lines; `clean` drops comments and keeps line numbers
    github: dict[str, list[str]] = field(default_factory=dict)
    gitlab: dict[str, list[str]] = field(default_factory=dict)
    # every file that may hold a tool version -> its clean lines, in scan order
    versioned: dict[str, list[str]] = field(default_factory=dict)
    ci_target: str = ""
    ci_own: list[str] = field(default_factory=list)
    ci_run: list[str] = field(default_factory=list)
    ci_certainty: str = "HIGH"


_KEY = re.compile(r"""("[^"]*"|'[^']*'|[^]"'{}[,:&*!|>%@`]([^:]|:+[^ :])*):( |$)""")
_DASH = re.compile(r"-( +|$)")
_BLOCK = re.compile(r"[|>][-+0-9]*$")
# List levels one line may open. Each repeats the whole path, so a line of nothing
# but dashes would otherwise cost its length squared.
MAX_DASHES = 16
# Lines one backslash-continued command may span, for the same reason.
MAX_JOINED = 64
# Characters read of a line, and kept of a path. Some patterns take time with the
# square of a line; paths would take memory with the square of the nesting depth.
MAX_LINE = 2000
MAX_PATH = 500
# Characters read of a key, which every row below it repeats, and of a hook setting,
# which some patterns search from each position.
MAX_KEY = 200
MAX_SETTING = 1000
_ANCHOR = re.compile(r"^&[A-Za-z0-9_-]+ *")


def _cut(text: str, size: int) -> str:
    """The first SIZE bytes, the unit the bash twin counts in."""
    if len(text) * 4 <= size or (text.isascii() and len(text) <= size):
        return text
    return text[:size].encode("utf-8")[:size].decode("utf-8", "ignore")


# A printed message, up to the next command or the end of its `$(...)`.
_MESSAGE = (
    "(^|[^A-Za-z0-9_-])(echo|printf) "
    """([$][(][^()]*[)]|[^;&|()"']|"[^"]*"|'[^']*')*(["'][^;&|()]*)?"""
)
_PRINTS = re.compile(_MESSAGE)


def _unquote(value: str) -> str:
    if len(value) > 1 and value[0] == value[-1] and value[0] in "\"'":
        quote, value = value[0], value[1:-1]
        return value.replace('\\"', '"') if quote == '"' else value
    return value


def flatten(lines: Iterable[str]) -> list[Row]:
    """LINES as (line number, path, value). A map key with no value still gets a
    row; each line of a `|` scalar gets one, all with the scalar's path. A line that
    ends in a backslash takes the next one in, as the shell reads it, and so does
    one that YAML folds: in a `>` scalar, or a value that runs over its line."""
    out: list[Row] = []
    stack: list[tuple[int, bool, str]] = []  # indent, is a list item, full path
    counts: dict[str, int] = {}
    block, last, joined = -1, "", 0
    # The block scalar's first indent, whether it folds, whether the last line sat
    # at that indent, and whether a blank line came since.
    base, folds, level, gap = -1, False, False, False

    def add(number: int, value: str, fold: bool, plain: bool) -> None:
        nonlocal joined
        start, path, head = out[-1] if out else (0, "", "")
        cut = head.endswith("\\")
        if path == last and head and (cut or fold) and joined < MAX_JOINED:
            value = f"{head[:-1].rstrip(' ') if cut else head} {value}"
            out[-1] = (start, last, _cut(_unquote(value) if plain else value, MAX_LINE))
            joined += 1
            return
        out.append((number, last, _unquote(value) if plain else value))
        joined = 0

    def pop(indent: int, items_only: bool) -> str:
        while stack and (
            stack[-1][0] > indent
            or (stack[-1][0] == indent and (stack[-1][1] or not items_only))
        ):
            stack.pop()
        return stack[-1][2] + "/" if stack else ""

    for number, line in enumerate(lines, 1):
        dashes = 0
        line = _cut(line, MAX_LINE).replace("\t", " ").rstrip(" ")
        text = line.lstrip(" ")
        indent = len(line) - len(text)
        if not text:
            gap = True
            continue
        near, gap = not gap, False
        if block >= 0:
            if indent > block:
                base = indent if base < 0 else base
                fold = folds and near and level and indent == base
                level = indent == base
                add(number, text, fold, False)
                continue
            block = -1
        if text == "---":
            continue
        fresh = False
        while dashes < MAX_DASHES and (m := _DASH.match(text)):
            dashes += 1
            parent = pop(indent, True)
            index = counts.get(parent, 0)
            counts[parent] = index + 1
            last = _cut(f"{parent}{index}", MAX_PATH)
            stack.append((indent, True, last))
            holder, indent = indent, indent + m.end()
            text, fresh = text[m.end() :], True
        if m := _KEY.match(text):
            key = _cut(_unquote(m.group(1).rstrip(" ")).replace("/", "_"), MAX_KEY)
            last = _cut(pop(indent, False) + key, MAX_PATH)
            stack.append((indent, False, last))
            holder, text, fresh = indent, text[m.end() :].lstrip(" "), True
        text = _ANCHOR.sub("", text)
        if fresh and _BLOCK.match(text):
            block, base, folds, level = holder, -1, text[0] == ">", False
            text = ""
        add(number, text, near and not fresh, True)
    return out


def some(numbers: list[int]) -> str:
    """`line 3` or `lines 3, 9, ...`, five at most."""
    shown = ", ".join(map(str, numbers[:5])) + (", ..." if len(numbers) > 5 else "")
    return ("line " if len(numbers) == 1 else "lines ") + shown


# --- hooks -------------------------------------------------------------------
_ENTRY = re.compile(
    r"^((pre-commit|commit-msg|pre-push)(/.*)?)/(run|script)$"
    r"|^((pre-commit|commit-msg|pre-push)/scripts/[^/]+)(/|$)"
)
# An entry may be named `glob` or `run`; a mark keeps its name from reading as one.
_NAMED = re.compile("^([a-z-]+/(commands|scripts)/)")
_ATTR = re.compile(r"/(skip|only|glob|files|file_types|stage_fixed)(/|$)")
# Words whose argument is not a tool this line itself runs: a recipe, a probe.
_INDIRECT = re.compile(
    r"(^|[ ;&|({!])(just|make|command +-v|which|type|hash)( +-[^ ;&|]*)* +[^ ;&|]+"
)
# A runner that finds or fetches the tool, so the host need not have it. The flags
# named here take the next word as their value; no value starts with a dash.
_FETCHED = re.compile(
    r"(^|[ ;&|({!])(uvx|npx|bunx|pipx run|uv run|poetry run)"
    r"( +(-[pwcCP]|--(from|with|with-editable|with-requirements|package|python|spec"
    r"|pip-args|extra|group|only-group|directory|project|env-file|index|default-index"
    r"|index-url|workspace)) +[^- ;&|][^ ;&|]*| +-[^ ;&|]*)* +[^ ;&|]+"
)
_PROBE = re.compile(
    r"(^|[^A-Za-z0-9_-])(command +-v|which|type|hash) +[\"']?[A-Za-z0-9_./-]+"
)
# `x version` and `x --version` probe too; `--target-version` is an option.
_GUARD = re.compile(
    r"(^|[^A-Za-z0-9_-])(command +-v|which|type|hash) | (--)?version([ ;&|)>]|$)"
)
_REDIRECT = re.compile(r"[0-9&]?>(&[0-9]| *[^ ;&|]+)")
_SKIPS_PRESENT = re.compile(r"^(command +-v|which|type|hash) +[^;&|]*$")
_ONLY_ABSENT = re.compile(r"^! *(command +-v|which|type|hash) +[^;&|]*$")
# A script whose presence is tested; one that is run instead decides by itself.
_SCRIPT = re.compile(
    r"((^|[ ;&|(!])(test|\[\[?) +(! +)?-[efrsx]"
    r"|(^|[^A-Za-z0-9_-])(command +-v|which|type|hash))"
    r""" +["']?([.]/)?([A-Za-z0-9_./-]+[.](sh|bash|py|js|mjs))(?![A-Za-z0-9_./-])"""
)
_SUBSTITUTION = re.compile("[$][(][^()]*[)]|`[^`]*`")
_WORD = re.compile(""""[^" ]*[;&|][^" ]*"|'[^' ]*[;&|][^' ]*'""")
_CHECK_ONLY = re.compile(r"--(check|diff|dry-run)([ =;&|)]|$)")
_OWN_LIST = re.compile(r"--(cached|staged)|[{]staged_files[}]")
STAGES = "pre-commit commit-msg pre-push".split()
TOOLCHAINS = {"cargo": "Cargo.toml", "go": "go.mod", "swift": "Package.swift"}


@dataclass
class Entry:
    path: str
    run: list[str] = field(default_factory=list)


def hook_entries(rows: list[Row]) -> list[Entry]:
    found: dict[str, Entry] = {}
    for _, path, value in rows:
        if re.search("/(skip|only)(/|$)", path):
            continue
        if m := _ENTRY.match(path):
            entry = found.setdefault(m.group(1) or m.group(5), Entry(""))
            entry.path = m.group(1) or m.group(5)
            if m.group(4) == "run":
                entry.run.append(value)
    return list(found.values())


def attributes(rows: list[Row]) -> list[tuple[int, str, str, str]]:
    """(line, owner path, key, value) for each setting an entry can inherit."""
    out = []
    for number, path, value in rows:
        m = _ATTR.search(path)
        if not m:
            continue
        key, rest = m.group(1), path[m.end() :]
        if key in ("skip", "only"):
            if not (path.endswith("/run") or "run:" in value):
                continue
            if not path.endswith("/run"):  # a flow map or list, one `run:` or more
                for part in value.split("run:")[1:]:
                    part = re.sub(r"""["'}{ ,\]]*$""", "", part.lstrip(" \"'"))
                    out.append(
                        (number, path[: m.start()], key, _cut(part, MAX_SETTING))
                    )
                continue
        elif "/" in rest:
            continue
        # The key counts even with no value: `glob: package.json` arrives empty,
        # since the caller blanks bare config names.
        out.append((number, path[: m.start()], key, _cut(value, MAX_SETTING)))
    return out


def invokes(line: str, pattern: str) -> bool:
    """LINE runs PATTERN itself: in command position, not printed, not probed."""
    line = _INDIRECT.sub(" ", _PRINTS.sub(" ", line))
    return bool(re.search(f"(^|[ ;&|({{])({pattern})([@ ;&|)]|$)", line))


def commands(line: str) -> list[str]:
    """The commands of LINE, with no message or redirect. A separator in a quoted
    word parts nothing. A quoted text with a space may be a command, so it stays, and a
    `$(...)` moves to the end as commands of its own."""
    line = _REDIRECT.sub("", _PRINTS.sub(" ", line))
    line = _WORD.sub("x", line)  # first, so a quoted paren cannot hide a `$(...)`
    while m := _SUBSTITUTION.search(line):
        line = f"{line[: m.start()]}x{line[m.end() :]};{m.group(0)[1:-1]}"
    line = _WORD.sub("x", line)
    return re.split("[;&|]+", line)


def scan_entries(inp: Inputs, emit: Emit) -> None:
    rows = [(n, _NAMED.sub(r"\1=", path), v) for n, path, v in flatten(inp.hooks)]
    attrs = attributes(rows)
    unguarded: list[str] = []
    unscoped: list[str] = []
    whole: list[str] = []
    unstaged: list[str] = []

    def note(names: list[str], tool: Tool) -> None:
        if tool.name not in names:
            names.append(tool.name)

    owned: dict[str, list[tuple[int, str, str, str]]] = {}
    for attr in attrs:
        owned.setdefault(attr[1], []).append(attr)
    for entry in hook_entries(rows):
        parts = entry.path.split("/")
        mine = [
            attr
            for depth in range(1, len(parts) + 1)
            for attr in owned.get("/".join(parts[:depth]), ())
        ]
        keys = {key for _, _, key, _ in mine}
        guarded = any(
            _GUARD.search(_PRINTS.sub(" ", value))
            for value in entry.run + [v for _, _, k, v in mine if k in ("skip", "only")]
        )
        own_list = any(map(_OWN_LIST.search, entry.run))
        cached = any("--cached" in ln or "--staged" in ln for ln in entry.run)
        files = "files" in keys and any("{files}" in ln for ln in entry.run)
        restage = any(k == "stage_fixed" and v == "true" for _, _, k, v in mine)
        restage = restage or any("git add" in ln for ln in entry.run)
        for tool in inp.tools:
            lines = [ln for ln in entry.run if invokes(ln, tool.pattern)]
            if not lines:
                continue
            on_host = any(invokes(_FETCHED.sub(" ", ln), tool.pattern) for ln in lines)
            if on_host and not guarded:
                note(unguarded, tool)
            if not entry.path.startswith(STAGES[0]):
                continue
            if tool.staged and not (keys & {"glob", "file_types"} or files or cached):
                note(unscoped, tool)
            if tool.staged and not (own_list or files):
                note(whole, tool)
            # One command at a time: a check beside a rewrite does not excuse it.
            fixes = tool.fix and any(
                re.search(tool.fix, part) and not _CHECK_ONLY.search(part)
                for ln in lines
                for part in commands(ln)
            )
            if fixes and not restage:
                note(unstaged, tool)

    target = inp.hook_file
    if unguarded:
        emit(
            target,
            "misguarded-hook-tool",
            f"No skip guard for: {', '.join(unguarded)}. A host without the tool"
            " cannot commit or push: skip the entry when it is absent"
            " [core.md section 1]",
            "MEDIUM",
        )
    inverted: list[int] = []
    needless: list[int] = []
    for number, owner, key, value in attrs:
        if key not in ("skip", "only"):
            continue
        if owner.split("/")[0] not in STAGES:
            continue
        bare = _REDIRECT.sub("", value).strip(" ")
        if (_SKIPS_PRESENT if key == "skip" else _ONLY_ABSENT).match(bare):
            inverted.append(number)
        if any(core_part(m.group(0), inp.tracked) for m in _PROBE.finditer(value)):
            needless.append(number)
        elif any(m.group(8) in inp.tracked for m in _SCRIPT.finditer(value)):
            needless.append(number)
    if inverted:
        emit(
            target,
            "misguarded-hook-tool",
            f"Inverted skip guard ({some(inverted)}): it skips the check when the tool"
            " is present [core.md section 1]",
            "MEDIUM",
        )
    if needless:
        emit(
            target,
            "misguarded-hook-tool",
            f"Skip guard for the build toolchain or an in-repo script"
            f" ({some(needless)}): its absence must fail, not skip"
            " [core.md section 1]",
            "MEDIUM",
        )
    for names, problem in (
        (unscoped, "Pre-commit entry with no glob: for"),
        (whole, "Pre-commit entry that does not pass {staged_files} to"),
        (unstaged, "Pre-commit formatter with no stage_fixed: true for"),
    ):
        if names:
            emit(
                target,
                "unscoped-hook-command",
                f"{problem}: {', '.join(names)} [core.md section 1]",
                "MEDIUM",
            )


def core_part(probe: str, tracked: set[str]) -> bool:
    """PROBE (`command -v x`) looks for something the repo cannot work without."""
    name = re.split("[ \"']+", probe)[-1]
    if name in ("git", "sh", "bash"):
        return True
    return TOOLCHAINS.get(name, "") in tracked


def scan_stages(inp: Inputs, runs: Runs, emit: Emit) -> None:
    for tool in inp.tools:
        at = [s for s, text in inp.stages.items() if runs(*text, tool.pattern)]
        gaps = [s for s in tool.stages if s in inp.stages and s not in at]
        where = "the hooks" if at else "CI"
        if gaps and (at or runs(inp.ci_own, inp.ci_run, tool.pattern)):
            emit(
                inp.hook_file,
                "misplaced-hook-tool",
                f"{tool.name} runs in {where} but not at {' or '.join(gaps)}: add it"
                f" there [{tool.ref}]",
                inp.hook_certainty,
            )


# --- versions ----------------------------------------------------------------
_RUFF_PIN = re.compile(r"^ *required-version *=.*[0-9]+[.][0-9]+")


def scan_versions(inp: Inputs, emit: Emit) -> None:
    for tool in inp.tools:
        rx = re.compile(
            f"(^|[^a-z0-9])({tool.pattern})[a-z_-]*[] =:@/\"']*v?"
            "[0-9]+[.][0-9]+[.][0-9]+"
        )
        hits = [
            (path, number)
            for path, lines in inp.versioned.items()
            for number, line in enumerate(
                (_cut(ln, MAX_LINE).replace("\t", " ") for ln in lines), 1
            )
            if rx.search(line.lower())
            or (
                tool.name == "ruff"
                and path in ("ruff.toml", ".ruff.toml")
                and _RUFF_PIN.search(line)
            )
        ]
        if len(hits) > 1:
            path, number = hits[1]
            emit(
                path,
                "duplicated-tool-version",
                f"{tool.name} has a literal version on {len(hits)} lines (here: line"
                f" {number}): keep one pin and read it through one accessor"
                " [core.md section 4]",
                "MEDIUM",
            )


# --- CI ----------------------------------------------------------------------
_SHA = re.compile(r"^[0-9a-f]+$")
_PIN_COMMENT = re.compile(r"^[^#]*#.*([0-9]|branch|main|master|stable|nightly)")
_GITHUB_IMAGE = re.compile(
    r"^jobs/[^/]+/(container|container/image|services/[^/]+/image)$"
)
_GITLAB_IMAGE = re.compile(
    r"^([^/]+/)?(image|image/name|services|services/[0-9]+|services/[0-9]+/name)$"
)
_GOOD_TAG = re.compile("[0-9][.][0-9]|[0-9]{8}")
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
# Text that says "security" and scans nothing: a token permission, an option of
# another tool (`docker run --security-opt`), a printed message.
_NOT_A_SCAN = re.compile("security-events *:|--security[a-z-]*|" + _MESSAGE)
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


def pinned_image(image: str) -> bool:
    """IMAGE has a version tag or digest, or holds a variable we cannot read."""
    if "$" in image or "@sha256:" in image:
        return True
    name = image.rsplit("/", 1)[-1]
    return ":" in name and bool(_GOOD_TAG.search(name.split(":", 1)[1]))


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
        self.starts[way] = _cut(f"{self.starts.get(way, '')} {text}", MAX_LINE)

    def always_has_base(self) -> bool:
        """Only change requests start the job, whichever way it starts."""
        ways = [text for way, text in self.starts.items() if way not in self.never]
        return bool(ways) and all(map(only_requests, ways))


def only_requests(text: str) -> bool:
    """TEXT, a condition, holds for a change request only: each alternative asks for
    one, whether `||` or the `|` of a pattern parts them. Groups are replaced by their
    own answer, the innermost first."""

    def asks(part: str) -> bool:
        return all(
            any(_REQUEST.search(t) and not _NO_REQUEST.search(t) for t in alt)
            for alt in (either.split("&&") for either in re.split("[|]+", part))
        )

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
        run = _PRINTS.sub(" ", value)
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


def scan_secret_range(
    path: str, rows: list[Row], jobs: dict[str, Job], gitlab: bool, emit: Emit
) -> None:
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
    if causes:
        emit(
            path,
            "partial-secret-scan",
            "The gitleaks job does not cover the whole change:"
            f" {'; '.join(sorted(causes))}. Scan base..HEAD on a full checkout,"
            " or everything with no base [core.md section 3]",
            "MEDIUM",
        )


def triggered_by(rows: list[Row], event: str) -> bool:
    rx = re.compile(f"(^|[^a-z_]){event}([^a-z_]|$)")
    return any(
        re.match("on(/[^/]*)?$", path) and rx.search(path[2:] + " " + value)
        for _, path, value in rows
    )


def scan_pins(
    path: str, raw: list[str], rows: list[Row], gitlab: bool, emit: Emit
) -> None:
    loose: list[int] = []
    silent: list[int] = []
    floating: list[int] = []
    for number, where, value in rows:
        images: list[str] = []
        if where.split("/")[-1] == "uses" and not gitlab:
            if value.startswith("docker://"):
                images = [value[9:]]
            elif value and not value.startswith("./") and "$" not in value:
                ref = value.rsplit("@", 1)[1] if "@" in value else ""
                if len(ref) != 40 or not _SHA.match(ref):
                    loose.append(number)
                elif not _PIN_COMMENT.search(raw[number - 1]):
                    silent.append(number)
        elif (_GITLAB_IMAGE if gitlab else _GITHUB_IMAGE).match(where):
            if not where.startswith("variables/") and not value.startswith("{"):
                # Only a flow list is split: `${{ vars.X }}` has spaces of its own.
                images = re.split("[][,\"' ]+", value) if value[:1] == "[" else [value]
        if any(image and not pinned_image(image) for image in images):
            floating.append(number)
    for numbers, problem in (
        (loose, "action(s) not pinned to a 40-character commit SHA"),
        (silent, "pinned action(s) with no version comment"),
        (floating, "CI image(s) with no exact version tag or digest"),
    ):
        if numbers:
            emit(
                path,
                "unpinned-ci-dependency",
                f"{len(numbers)} {problem} ({some(numbers)}) [core.md section 3]",
                "MEDIUM",
            )


def scan_ci(inp: Inputs, clean: Callable[[list[str]], list[str]], emit: Emit) -> None:
    gated = False
    first: tuple[str, int] | None = None  # a pull-request workflow, its job count
    near: tuple[str, Job] | None = None
    for source, gitlab in ((inp.github, False), (inp.gitlab, True)):
        for path, raw in source.items():
            rows = flatten(clean(raw))
            jobs = read_jobs(rows, gitlab)
            scan_pins(path, raw, rows, gitlab, emit)
            scan_secret_range(path, rows, jobs, gitlab, emit)
            if gitlab or not triggered_by(rows, "pull_request"):
                continue
            if len(jobs) > 1 and first is None:
                first = (path, len(jobs))
            for job in jobs.values():
                if job.needs and job.always and job.result:
                    gated = True
                elif near is None and (
                    job.named or (job.needs and (job.always or job.result))
                ):
                    near = (path, job)
    if gated or first is None:
        return
    if near:
        path, job = near
        gaps = [] if job.needs else ["needs"]
        gaps += [] if job.always else ["if: always()"]
        gaps += [] if job.result else ["a check of every needs result"]
        text = f"The job at line {job.line} looks like the merge gate but lacks"
        text += f" {', '.join(gaps)}: a skipped or unread result counts as passed"
    else:
        path, count = first
        text = f"{count} pull-request jobs and no merge gate: add one job with needs,"
        text += " if: always() and a check of every needs result"
    emit(path, "incomplete-merge-gate", f"{text} [core.md section 3]", "MEDIUM")


def scan(
    inp: Inputs, runs: Runs, clean: Callable[[list[str]], list[str]], emit: Emit
) -> None:
    if inp.hook_file:
        scan_entries(inp, emit)
        scan_stages(inp, runs, emit)
    scan_versions(inp, emit)
    scan_ci(inp, clean, emit)
    own, reached = (
        [_NOT_A_SCAN.sub(" ", ln) for ln in lines] for lines in (inp.ci_own, inp.ci_run)
    )
    if inp.ci_target and not runs(own, reached, SECURITY_RX):
        emit(
            inp.ci_target,
            "missing-ci-config",
            "CI has no security stage: add a job that scans the change for secrets"
            " and audits dependencies [core.md section 3]",
            inp.ci_certainty,
        )
