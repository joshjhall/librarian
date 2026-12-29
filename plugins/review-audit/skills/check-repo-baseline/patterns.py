#!/usr/bin/env python3
"""check-repo-baseline — Deterministic Pre-Scan (Python primary impl).

Compares a repo's hooks, CI, tool config, test entry point and docs with the
repo-baseline spec, whose tool list is baseline.tsv beside this file. A non-empty
file list triggers ONE repo-wide check from the git root; an empty list emits
nothing (issue #64).

How the evidence is read, because it decides what a silent scan means:
  - Comments are stripped first: a tool named only in a comment is not run.
  - Hook and CI text is EXPANDED two levels through `lefthook run <stage>`,
    `just`/`make <recipe>`, and repo shell scripts, so indirect runs count.
  - In a hook or CI file itself, NAMING a tool counts as running it; an install
    line is enough. That leans toward silence: this scanner must not report as
    missing a tool the repo has.
  - In text reached by expansion the tool must look INVOKED. Scripts also hold
    tool names as data (a version table, a case label, a message), and those
    would hide a real gap.
  - Expansion can stop short: a deeper chain, or a script path it cannot resolve
    (`$SCRIPT_DIR/x.sh`). A tool absent from what WAS read is then MEDIUM. A name
    the repo does not have (a downloaded installer) does not count as stopping.

The sibling patterns.sh is the portable bash fallback and exec's this file when
a python3>=3.11 is present. Both emit byte-identical findings.

Input:  argv[1] = file containing paths to scan (one per line)
Output: TSV to stdout: file<TAB>line<TAB>category<TAB>evidence<TAB>certainty

Exit codes:
  0 = success (zero or more findings)
  1 = usage error, file list not found, baseline.tsv missing/empty, or git cannot
      read the repo (without its file list most checks would silently not run)
"""

from __future__ import annotations

import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
# Seeded for a caller that loads this file by path. Keep the `from X import`
# spelling: the category gates follow it to find the slugs a sibling emits.
if HERE not in sys.path:
    sys.path.insert(0, HERE)

from ci_hook_rules import Inputs, Tool  # noqa: E402
from ci_hook_rules import scan as scan_ci_hooks  # noqa: E402
from selector_rules import Side, scan_selector  # noqa: E402
from shell_text import (  # noqa: E402
    DOC_HOOK_RX,
    DOC_LINT_RX,
    DOC_TEST_RX,
    LINT_RX,
    PRE_COMMIT_RX,
    TEST_CALL_RX,
    TEST_ENTRIES,
    clean_lines,
    has,
    has_recipe,
    recipe,
    refs,
    runs,
    section,
    spoken,
)

STAGES = "pre-commit commit-msg pre-push".split()
HOOK_FILES = "lefthook.yml lefthook.yaml .lefthook.yml .lefthook.yaml".split()
# Other hook runners. Not the baseline's, so they still earn a
# missing-hook-config row, but a tool they run is not a missing tool.
OTHER_HOOKS = (
    ".pre-commit-config.yaml .husky/pre-commit .husky/commit-msg .husky/pre-push"
).split()
OTHER_CI = (
    ".circleci/config.yml .travis.yml azure-pipelines.yml bitbucket-pipelines.yml"
    " Jenkinsfile"
).split()
JUST_FILES = "justfile Justfile .justfile".split()
# Where a tool version may be pinned, besides the hooks, CI and recipes that use it.
PIN_FILES = (
    "tools.versions .tool-versions mise.toml .mise.toml ruff.toml .ruff.toml"
).split()
MAKE_FILES = "Makefile makefile GNUmakefile".split()

VENDORED = re.compile(r"(^|/)(vendor|node_modules|third_party|[.]?venv|dist|build)/")
# The baseline's own scaffold must not make a repo "a shell repo".
SCAFFOLD = re.compile(
    r"^(tests/run[.]sh|tests/conftest[.]py|bin/install-tools[.]sh"
    r"|bin/ruff-version[.]sh)$"
)
LANG = {
    "shell": re.compile(r"[.](sh|bash|bats)$"),
    "python": re.compile(r"([.]py|(^|/)pyproject[.]toml)$"),
}
CODE = re.compile(
    r"[.](sh|bash|bats|py|js|jsx|mjs|cjs|ts|tsx|rs|go|rb|java|kt|swift|c|cc|cpp"
    r"|h|hpp|cs|php|scala|ex|exs|lua|pl)$"
)

ROOT = "."


def emit(rel: str, category: str, evidence: str, certainty: str) -> None:
    sys.stdout.write("\t".join((f"{ROOT}/{rel}", "1", category, evidence, certainty)))
    sys.stdout.write("\n")


def _git(*args: str) -> str:
    try:
        out = subprocess.run(["git", *args], stdout=subprocess.PIPE)
        code = out.returncode
    except OSError:
        code = 127
    if code != 0:
        sys.stderr.write(
            "Error: patterns.py: git cannot read this repo; refusing a partial scan"
            " that would read as clean. Run it inside a git work tree.\n"
        )
        sys.exit(1)
    return out.stdout.decode("utf-8", "surrogateescape")


# --- input-shape guard (#816) -----------------------------------------------
# Mirrors assert_file_list_shape() in the bash fallback. Same two checks, same
# severities, same messages -- the two runtimes must agree on WHEN they fail or
# their exit codes diverge under tests/validate-python-ports.sh parity. Both
# write to stderr ONLY, so the stdout TSV that parity compares is untouched.
#
# Why the two differ in severity: a diff is an unambiguous wrong shape and its
# silent-zero scan is exactly the #816 defect, so it is fatal. A list whose
# paths do not resolve may be legitimate (a diff that only deletes files), and
# an EMPTY list must stay silent -- tests/validate-prescans.sh pins that for
# every pre-scan -- so that one warns and lets the scan proceed.
def _strip_control(text: str) -> str:
    """TEXT with control and hidden characters removed (tab kept).

    The offending line is caller-supplied and may come from an untrusted diff.
    Raw ESC/BEL echoed to the operator's terminal can move the cursor, hide
    following output, or drive an OSC title-bar sequence, so it is stripped
    before it is reflected. Only the first 1000 characters are kept, as in the
    bash fallback, whose strip loop is slow on a long line. In a C locale the
    fallback counts bytes instead.
    """
    shown = "".join(
        c
        if c == "\t" or c.isprintable()
        else ("\x00" if c >= "\xa0" and c.isspace() else "")
        for c in text[:1000]
    )
    # A NUL stands for a Unicode space until the selector after it is judged. Dropping
    # it can bring two hidden characters together, so judge again.
    shown = _HIDDEN_SELECTORS.sub("", shown).replace("\x00", "")
    return _HIDDEN_SELECTORS.sub("", shown)


# The variation selectors are invisible, but isprintable() accepts them (category
# Mn). U+E0100-E01EF go, and so does any run of two or more of either range, which
# can encode bytes the reader never sees. One U+FE00-FE0F that directly follows a
# visible character stays: it can change how an emoji or CJK character is drawn, so
# deleting it would alter legitimate text. A space is not visible. The fillers print
# but draw nothing (U+034F, the Hangul and Khitan fillers, U+17B4-17B5, the Mongolian
# selectors, U+2800, U+1D159). By the operator's decision (#1837) they count in a run,
# in any mix with the selectors, and one alone stays: real Mongolian, Korean and
# braille text has it. So fillers split by an ASCII space or a visible character still
# pass. The bash fallback has the same rule (#1828), but keeps a Unicode space, which
# is dropped here: fillers split by one are a run here and not there.
_HIDDEN_SELECTORS = re.compile(
    r"[\uFE00-\uFE0F\U000E0100-\U000E01EF\u034F\u115F\u1160\u17B4\u17B5"
    r"\u180B-\u180D\u180F\u2800\u3164\uFFA0\U00016FE4\U0001D159]{2,}"
    r"|[\U000E0100-\U000E01EF]"
    r"|(?<![^ \t\x00])[\uFE00-\uFE0F]"
)


_DIFF_PREFIXES = ("diff --git ", "--- ", "+++ ", "@@ ")


def assert_file_list_shape(paths: list[str], list_path: str, tool: str) -> int:
    """Return 1 when PATHS is a diff (caller must exit), else 0. Warns on stderr
    when nothing in a non-empty list resolves."""
    total = 0
    resolved = 0
    for line in paths:
        if not line:
            continue
        total += 1
        if line.startswith(_DIFF_PREFIXES):
            sys.stderr.write(
                "Error: "
                + tool
                + ": input looks like a DIFF, not a file list: "
                + list_path
                + "\n  Offending line: "
                + _strip_control(line)
                + "\n  Expected one path per line -- did you mean"
                + " 'git diff --name-only'?"
                + "\n  Refusing to scan: a diff matches no path, so this"
                + " would emit nothing and exit 0, which reads as a clean"
                + " scan.\n"
            )
            return 1
        if os.path.exists(line):
            resolved += 1

    if total > 0 and resolved == 0:
        sys.stderr.write(
            "Warning: "
            + tool
            + ": no path listed in "
            + list_path
            + " exists ("
            + str(total)
            + " non-empty lines); scanning nothing."
            + "\n  A stale list or a wrong working directory yields an empty"
            + " scan that reads as clean. Findings below (if any) are from a"
            + " partial view.\n"
        )
    return 0


def read_lines(path: str) -> list[str]:
    r"""PATH's lines under grep's line model: split on `\n` ONLY (#980).

    `newline=""` keeps a lone `\r` from becoming a line break. A CRLF's `\r`
    stays in the line, as it does under grep; clean() drops it. A byte that is not
    UTF-8 is kept as it is, so that byte limits count what the bash twin counts.
    """
    with open(path, "r", encoding="utf-8", errors="surrogateescape", newline="") as fh:
        lines = fh.read().split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return lines


def is_file(rel: str) -> bool:
    return os.path.isfile(f"{ROOT}/{rel}")


def raw(rel: str) -> list[str]:
    """REL's lines, or none when it is absent or unreadable."""
    if not is_file(rel):
        return []
    try:
        return [ln.replace("\r", "") for ln in read_lines(f"{ROOT}/{rel}")]
    except OSError:
        sys.stderr.write(f"Warning: patterns.py: cannot read {rel}; skipped\n")
        return []


def clean(rel: str) -> list[str]:
    return clean_lines(raw(rel))


def script(path: str) -> list[str]:
    """A repo script named as PATH; `$ROOT/x.sh` arrives as `ROOT/x.sh`."""
    while path.startswith(("./", "/")):
        path = path.split("/", 1)[1]
    if ".." in path.split("/"):
        return []
    if not is_file(path) and "/" in path:
        path = path.split("/", 1)[1]
    return clean(path)


_SOURCE_DIR = re.compile(r"source_dir: *[\"']?([A-Za-z0-9_./-]+)")
_HOOK_SCRIPT = re.compile(
    r"^([ \t]+(- +)?(script: *)?)[\"']?([A-Za-z0-9_.-]+[.](sh|bash))[\"']?:?[ \t]*$"
)


def hook_scripts(lines: list[str]) -> list[str]:
    """LINES with each lefthook `scripts:` name as the path lefthook runs."""
    source, stage, out = ".lefthook", "", []
    for ln in lines:
        if m := _SOURCE_DIR.match(ln):
            source = m.group(1)
    for ln in lines:
        if ln and ln[0] not in " \t":
            stage = ln.split(":", 1)[0]
        if m := _HOOK_SCRIPT.match(ln):
            path = f"{source}/{stage}/{m.group(4)}"
            ln = f"{m.group(1)}{path}:" if is_file(path) else ln
        out.append(ln)
    return out


class Repo:
    def __init__(self, tracked: list[str]) -> None:
        self.names = {p.rsplit("/", 1)[-1] for p in tracked}
        self.hook_file = next((f for f in HOOK_FILES if is_file(f)), "")
        self.hooks = hook_scripts(clean(self.hook_file)) if self.hook_file else []
        self.just = [ln for f in JUST_FILES for ln in clean(f)]
        self.just += [ln for f in _listing("just", ".just") for ln in clean(f)]
        self.make = [ln for f in MAKE_FILES for ln in clean(f)]

    def resolve(self, ref: tuple[str, str]) -> list[str]:
        kind, name = ref
        if kind == "lefthook":
            return section(self.hooks, name)
        if kind == "just":
            return recipe(self.just, kind, name)
        if kind == "make":
            return recipe(self.make, kind, name)
        return script(name)

    def expand(self, lines: list[str]) -> tuple[list[str], bool]:
        """What LINES run, two levels deep, minus what it only prints.

        The flag is True when that is not everything: a script of this repo that
        did not resolve, or something left to follow after the second level.
        """

        def lost(ref: tuple[str, str]) -> bool:
            path = ref[1].split("/")
            return ref[0] == "file" and (path[-1] in self.names or ".." in path)

        out, frontier, seen, cut = [], lines, set(), False
        for _ in range(2):
            new = refs(frontier) - seen
            seen |= new
            frontier = []
            for ref in sorted(new):
                body = self.resolve(ref)
                cut = cut or (lost(ref) and not any(map(str.strip, body)))
                frontier += map(spoken, body)
            out += frontier
        left = refs(frontier) - seen
        cut = cut or any(
            lost(ref) or any(map(str.strip, self.resolve(ref))) for ref in left
        )
        return out, cut


_CONTROL = re.compile(r"[\x00-\x1f\x7f]")


def _names(rel_dir: str) -> list[str]:
    """REL_DIR's non-hidden entries, sorted.

    A name can reach the `file` column, where a tab or newline in it would forge
    a finding, so a name with a control character is skipped, and said so.
    """
    try:
        names = [n for n in os.listdir(f"{ROOT}/{rel_dir}") if not n.startswith(".")]
    except OSError:
        return []
    safe = sorted(n for n in names if not _CONTROL.search(n))
    if len(safe) != len(names):
        sys.stderr.write(
            f"Warning: patterns.py: {rel_dir} has a name with a control character;"
            " skipped\n"
        )
    return safe


def _listing(rel_dir: str, *suffixes: str) -> list[str]:
    return [
        f"{rel_dir}/{n}"
        for n in _names(rel_dir)
        if n.endswith(suffixes) and is_file(f"{rel_dir}/{n}")
    ]


def load_table() -> list[list[str]]:
    path = os.path.join(HERE, "baseline.tsv")
    try:
        lines = read_lines(path)
    except OSError:
        return []
    return [ln.split("\t") for ln in lines if ln and not ln.startswith("#")]


def has_config(spec: str) -> bool:
    for alt in spec.split("|"):
        name, _, text = alt.partition(":")
        if is_file(name) and (not text or any(text in ln for ln in raw(name))):
            return True
    return False


def scan(table: list[list[str]]) -> None:
    tracked = _git("-C", ROOT, *"ls-files -z".split()).replace("\0", "\n").split("\n")
    tracked = [p for p in tracked if p and not VENDORED.search(p)]
    repo = Repo(tracked)
    own = [p for p in tracked if not SCAFFOLD.search(p)]
    slices = {"core"} | {n for n, rx in LANG.items() if any(map(rx.search, own))}
    has_code = any(map(CODE.search, own))

    # --- hooks ---
    others = [f for f in OTHER_HOOKS if is_file(f)]
    hook_own = repo.hooks + [ln for f in others for ln in clean(f)]
    hook_run, hook_cut = repo.expand(hook_own)
    hook_target = repo.hook_file or "lefthook.yml"
    # `extends`/`remotes` pull in config this scan cannot see.
    hook_opaque = any(re.match(r"(extends|remotes?):", ln) for ln in repo.hooks)
    if not repo.hook_file:
        note = f" (found {others[0]}, not the baseline runner)" if others else ""
        emit(
            hook_target,
            "missing-hook-config",
            f"No lefthook.yml{note}: add one with pre-commit, commit-msg and"
            " pre-push stages [core.md section 1]",
            "HIGH",
        )
    else:
        for stage in STAGES:
            if not section(repo.hooks, stage):
                emit(
                    hook_target,
                    "missing-hook-config",
                    f"{hook_target} has no {stage} stage: add it [core.md section 1]",
                    "MEDIUM" if hook_opaque else "HIGH",
                )

    # --- CI ---
    workflows = _listing(".github/workflows", ".yml", ".yaml")
    gitlab = [".gitlab-ci.yml"] if is_file(".gitlab-ci.yml") else []
    platforms = {"always"}
    platforms |= {"github"} if workflows else set()
    platforms |= {"gitlab"} if gitlab else set()
    ci_files = workflows + gitlab + [f for f in OTHER_CI if is_file(f)]
    ci_target = ".github/workflows/ci.yml"
    if ci_files and ci_target not in ci_files:
        ci_target = ci_files[0]
    includes = _listing(".gitlab/ci", ".yml", ".yaml") if gitlab else []
    actions = [
        f".github/actions/{name}/action.{ext}"
        for name in _names(".github/actions")
        for ext in ("yml", "yaml")
        if is_file(f".github/actions/{name}/action.{ext}")
    ]
    parts = includes + actions
    ci_own = [ln for f in ci_files + parts for ln in clean(f)]
    ci_run, ci_cut = repo.expand(ci_own)
    if has(ci_own + ci_run, PRE_COMMIT_RX):
        ci_own += clean(OTHER_HOOKS[0])
        ci_run, ci_cut = repo.expand(ci_own)
    ci_text = ci_own + ci_run
    ci_opaque = ci_cut or any(
        re.match(r"include:", ln)
        or re.search(r"uses: *[^ .][^ ]*/[.]github/workflows/", ln)
        for ln in ci_own
    )

    checked = [
        row
        for row in table
        if row[5] != "none" and row[0] in slices and row[6] in platforms
    ]
    lint_rx = "|".join([LINT_RX] + [r[2] for r in checked])
    ci_lint = runs(ci_own, ci_run, lint_rx)
    if not ci_files:
        emit(
            ci_target,
            "missing-ci-config",
            "No CI config: add .github/workflows/ci.yml or .gitlab-ci.yml with lint,"
            " test and security stages [core.md section 3]",
            "HIGH",
        )
    elif not ci_lint:
        emit(
            ci_target,
            "missing-ci-config",
            "CI runs no lint: add a lint job that runs every baseline linter"
            " [core.md section 3]",
            "MEDIUM" if ci_opaque else "HIGH",
        )

    # --- tools --- (with neither hooks nor CI lint, the rows above say it once)
    if repo.hook_file or others or ci_lint:
        for row in checked:
            _, tool, pattern, config, need, where, _, stage, ref, _, _ = row
            stage = stage.replace(",", " and ")
            in_hooks = runs(hook_own, hook_run, pattern)
            in_ci = runs(ci_own, ci_run, pattern)
            if not in_hooks and not in_ci:
                emit(
                    hook_target,
                    "missing-baseline-tool",
                    f"{tool} is in neither the hooks nor CI: add it to {stage}"
                    f" in {hook_target} and to CI lint [{ref}]",
                    "MEDIUM" if hook_opaque or hook_cut or ci_opaque else "HIGH",
                )
                continue
            if ci_lint and not in_ci and where == "hooks+ci":
                emit(
                    ci_target,
                    "missing-ci-check",
                    f"{tool} runs in the hooks but CI does not appear to run it:"
                    f" add it to CI lint [{ref}]",
                    "MEDIUM",
                )
            if need == "required" and not has_config(config):
                want = config.split("|")[0]
                emit(
                    want,
                    "missing-tool-config",
                    f"{tool} is used but its config is missing: add {want} [{ref}]",
                    "HIGH",
                )

    # --- the shape of the hook entries and CI jobs ---
    stages = {s: section(repo.hooks, s) for s in STAGES}
    versioned = [*PIN_FILES, repo.hook_file, *ci_files, *parts]
    versioned += [*JUST_FILES, *_listing("just", ".just"), *MAKE_FILES]
    scan_ci_hooks(
        Inputs(
            tools=[
                Tool(
                    name=row[1],
                    pattern=row[2],
                    stages=row[7].split(","),
                    ref=row[8],
                    staged=row[9] == "staged",
                    fix="" if row[10] == "-" else row[10],
                )
                for row in checked
            ],
            tracked=set(tracked),
            hook_file=repo.hook_file,
            hooks=repo.hooks,
            stages={s: (own, repo.expand(own)[0]) for s, own in stages.items() if own},
            hook_certainty="MEDIUM" if hook_opaque or hook_cut else "HIGH",
            github={f: raw(f) for f in workflows + actions},
            gitlab={f: raw(f) for f in gitlab + includes},
            # git's own spelling only: a case-insensitive disk also has `Justfile`
            versioned={f: clean(f) for f in versioned if f in tracked},
            ci_target=ci_target if ci_files else "",
            ci_own=ci_own,
            ci_run=ci_run,
            ci_certainty="MEDIUM" if ci_opaque else "HIGH",
        ),
        runs,
        clean_lines,
        emit,
    )

    # --- tests ---
    prepush = section(repo.hooks, STAGES[2])
    prepush += repo.expand(prepush)[0]
    entry = next((f for f in TEST_ENTRIES if is_file(f)), "")
    if not entry and has_recipe(repo.just, "just", "test"):
        entry = "just test"
    if not entry and has_recipe(repo.make, "make", "test"):
        entry = "make test"
    if not entry and any(re.search(r'"test" *:', ln) for ln in raw("package.json")):
        entry = "npm test"
    push_tests, ci_tests = has(prepush, TEST_CALL_RX), has(ci_text, TEST_CALL_RX)
    push_side = Side(hook_target, prepush, tracked, lint_rx, clean)
    ci_side = Side(ci_target, ci_text, tracked, lint_rx, clean)
    selects = push_side.found or ci_side.found
    if has_code and not entry:
        emit(
            "tests/run.sh",
            "missing-test-entry",
            "No single test entry point: add tests/run.sh, called by pre-push and CI"
            " [core.md section 6]",
            "HIGH",
        )
    elif has_code:
        if prepush and not push_tests:
            emit(
                hook_target,
                "missing-test-entry",
                f"pre-push does not appear to call the test entry point ({entry})"
                " [core.md section 6]",
                "MEDIUM",
            )
        if ci_files and not ci_tests:
            emit(
                ci_target,
                "missing-test-entry",
                f"CI does not appear to call the test entry point ({entry})"
                " [core.md section 6]",
                "MEDIUM",
            )
        if push_tests and ci_tests and not selects:
            emit(
                hook_target,
                "untiered-tests",
                "pre-push and CI both run the full test suite and no test selector"
                " was found: narrow pre-push to the diff [test-tiers.md]",
                "MEDIUM",
            )
    if has_code and selects:
        scan_selector(push_side, ci_side, bool(prepush and ci_files), emit)

    # --- docs --- (a missing README.md is check-docs-organization's finding)
    agent_docs = [f for f in ("CLAUDE.md", "AGENTS.md") if is_file(f)]
    if not agent_docs:
        emit(
            "CLAUDE.md",
            "missing-baseline-docs",
            "No CLAUDE.md or AGENTS.md: add CLAUDE.md with AGENTS.md as a symlink to"
            " it [core.md section 5]",
            "HIGH",
        )
    elif len(agent_docs) == 1:
        gap = "AGENTS.md" if agent_docs == ["CLAUDE.md"] else "CLAUDE.md"
        emit(
            gap,
            "missing-baseline-docs",
            f"No {gap}: add it as a symlink to {agent_docs[0]} [core.md section 5]",
            "HIGH",
        )
    doc_files = [f for f in ("README.md", *agent_docs, "CONTRIBUTING.md") if is_file(f)]
    docs = [ln for f in doc_files for ln in raw(f)]
    if doc_files:
        gaps = [] if has(docs, DOC_LINT_RX) else ["lint"]
        if has_code and not has(docs, DOC_TEST_RX):
            gaps.append("test")
        if repo.hook_file and not has(docs, DOC_HOOK_RX):
            gaps.append("hook install")
        if gaps:
            has_readme = is_file("README.md") or not agent_docs
            emit(
                "README.md" if has_readme else agent_docs[0],
                "missing-baseline-docs",
                "Docs give no exact command for: "
                + ", ".join(gaps)
                + " [core.md section 5]",
                "MEDIUM",
            )


def main(argv: list[str]) -> int:
    global ROOT
    if len(argv) < 2 or not argv[1]:
        sys.stderr.write("Usage: patterns.py <file-list>\n")
        return 1

    file_list = argv[1]
    if not os.path.isfile(file_list):
        sys.stderr.write("Error: file list not found: " + file_list + "\n")
        return 1

    # LF only, as bash reads it: "" would still split on a lone CR. A CR
    # before the LF is part of the line ending (#1809).
    with open(file_list, "r", encoding="utf-8", errors="replace", newline="\n") as fh:
        files = [t for t in (ln.strip() for ln in fh) if t]

    if assert_file_list_shape(files, file_list, os.path.basename(__file__)):
        return 1

    # Empty list -> nothing to evaluate; emit nothing, exit 0 (issue #64).
    if not files:
        return 0

    table = load_table()
    if not table:
        sys.stderr.write("Error: patterns.py: baseline.tsv is missing or empty\n")
        return 1

    # A listed file name need not be UTF-8; write back the bytes git holds.
    sys.stdout.reconfigure(encoding="utf-8", errors="surrogateescape")
    ROOT = _git(*"rev-parse --show-toplevel".split()).rstrip("\n")
    scan(table)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
