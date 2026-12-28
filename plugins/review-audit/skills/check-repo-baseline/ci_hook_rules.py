"""Hook-entry and CI-config rules for check-repo-baseline (#1592).

patterns.py asks whether a tool runs at all. This module asks whether the hooks
and CI around it have the shape core.md section 8 lists: skip guards, staged-file
scoping, one version source, pinned actions and images, a merge gate, a secret
scan over the whole range, the listed stage, and a CI security stage.

Those are questions about one hook entry or one CI job, so yaml_paths.py reads the
text as YAML paths first, and ci_jobs.py folds a CI file's paths into jobs.

Evidence never quotes the scanned repo. It holds tool names from baseline.tsv,
counts and line numbers. ci-hook-rules.sh is the bash twin; keep every regex here
readable the same way by POSIX awk.
"""

from __future__ import annotations

import re
from collections.abc import Callable
from dataclasses import dataclass, field

from ci_jobs import Job, read_jobs, secret_range_gaps, triggered_by
from shell_text import MESSAGE, PRINTS
from yaml_paths import MAX_LINE, Row, cut, flatten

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
# What the shell reads as one piece, left to right: an escaped character, a redirect,
# a quoted text. In one pattern, so none can cut into another. Comments are gone.
_PIECE = re.compile(
    r"""\\.|[0-9&]?>(&[0-9]| *(\\.|"([^"\\]|\\.)*"|'[^']*'|[^ ;&|()`"'\\])+)"""
    r"""|"([^"\\]|\\.)*"|'[^']*'"""
)
_CHECK_ONLY = re.compile(r"--(check|diff|dry-run)([ =;&|)]|$)")
_OWN_LIST = re.compile(r"--(cached|staged)|[{]staged_files[}]")
# Characters read of a hook setting, which some patterns search from each position.
MAX_SETTING = 1000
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
                    out.append((number, path[: m.start()], key, cut(part, MAX_SETTING)))
                continue
        elif "/" in rest:
            continue
        # The key counts even with no value: `glob: package.json` arrives empty,
        # since the caller blanks bare config names.
        out.append((number, path[: m.start()], key, cut(value, MAX_SETTING)))
    return out


def invokes(line: str, pattern: str) -> bool:
    """LINE runs PATTERN itself: in command position, not printed, not probed."""
    line = _INDIRECT.sub(" ", PRINTS.sub(" ", line))
    return bool(re.search(f"(^|[ ;&|({{])({pattern})([@ ;&|)]|$)", line))


def unquoted(line: str, fix: str) -> str:
    """LINE with no redirect, and each quoted text that holds a separator or a
    parenthesis made one word. One that runs a rewrite FIX is a command
    (`sh -c 'set -e; ...'`): it stays."""

    def word(m: re.Match[str]) -> str:
        mark, text = m.group(0)[0], m.group(0)[1:-1]
        if mark not in "\\\"'":  # a redirect
            return ""
        if mark == "\\":  # an escaped separator parts nothing
            return re.sub(r"\\[;&|()]", "x", m.group(0))
        if not re.search("[;&|()]", text):
            return m.group(0)
        if mark == '"':  # the inner shell reads each escaped quote as a plain one
            text = text.replace('\\"', '"')
        if not any(re.search(fix, part) for part in commands(text, fix)):
            return "x"
        return mark + unquoted(text, fix) + mark

    return _PIECE.sub(word, line)


def commands(line: str, fix: str) -> list[str]:
    """The commands of LINE, with no message or redirect. A separator in a quoted
    argument parts nothing, and a `$(...)` moves to the end as commands of its own."""
    line = PRINTS.sub(" ", line)
    # Before the substitutions, so a quoted paren cannot hide a `$(...)`. The words
    # with no space go first: they may sit in a `$(...)` that is itself quoted. An
    # escaped quote is hidden from that step, since it neither opens nor ends a word.
    line = _WORD.sub("x", line.replace('\\"', "\1").replace("\\'", "\2"))
    line = unquoted(line.replace("\1", '\\"').replace("\2", "\\'"), fix)
    while m := _SUBSTITUTION.search(line):
        line = f"{line[: m.start()]}x{line[m.end() :]};{m.group(0)[1:-1]}"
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
            _GUARD.search(PRINTS.sub(" ", value))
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
                for part in commands(ln, tool.fix)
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
                (cut(ln, MAX_LINE).replace("\t", " ") for ln in lines), 1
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
# Text that says "security" and scans nothing: a token permission, an option of
# another tool (`docker run --security-opt`), a printed message.
_NOT_A_SCAN = re.compile("security-events *:|--security[a-z-]*|" + MESSAGE)


def pinned_image(image: str) -> bool:
    """IMAGE has a version tag or digest, or holds a variable we cannot read."""
    if "$" in image or "@sha256:" in image:
        return True
    name = image.rsplit("/", 1)[-1]
    return ":" in name and bool(_GOOD_TAG.search(name.split(":", 1)[1]))


def scan_secret_range(
    path: str, rows: list[Row], jobs: dict[str, Job], gitlab: bool, emit: Emit
) -> None:
    if causes := secret_range_gaps(rows, jobs, gitlab):
        emit(
            path,
            "partial-secret-scan",
            "The gitleaks job does not cover the whole change:"
            f" {'; '.join(causes)}. Scan base..HEAD on a full checkout,"
            " or everything with no base [core.md section 3]",
            "MEDIUM",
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
