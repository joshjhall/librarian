"""Test-selector rules for check-repo-baseline (#1591, #1747).

test-tiers.md asks pre-push and CI to choose tests through ONE selector, with a
full-suite fallback and a label that forces it. A `Side` is what one of them shows of
its selector, and `scan_selector` compares the two.

selector-rules.sh is the bash twin; keep every regex here readable the same way by
grep and POSIX awk.
"""

from __future__ import annotations

import re
from collections.abc import Callable

from shell_text import TEST_CALL_RX, TEST_ENTRIES, has, paths, spoken

Emit = Callable[[str, str, str, str], None]

# `^(?>.*?a).*b` is `a.*b` from the first `a` only. Trying each `a` in turn takes time
# with the square of the line, and the scanned repo writes the line. The bash twin has
# the plain form, which grep reads in one pass.
SELECTOR_RX = (
    "changed[-_]|[-_]changed|affected|narrow|testmon|paths-filter"
    "|ci::full-tests|^(?>.*?diff ).*--name-only"
)
# A tool that is itself the selector: two sides that run the same one share it.
SELECTOR_TOOL_RX = "testmon|nx +affected|--changedSince|--changed-since"
FALLBACK_RX = "full[-_ ]?(suite|run|matrix)|run[-_ ]?full|fall(s|ing)?[-_ ]?(back|open)"
# `--all` is a fallback only on a line that runs something (`git fetch --all`).
ALL_RX = "--all([^-a-z]|$)"
# The lookbehind is for time too: `has` lets a name start after any `-` inside it.
ALL_CALL_RX = (
    TEST_CALL_RX + "|run-many"
    "|(?<![A-Za-z0-9_-])[A-Za-z0-9_-]+[.](sh|bash|py|js|mjs|ts|rb)"
)
LABEL_RX = "ci::full-tests|^(?>.*?labels).*full|^(?>.*?full).*labels"

_BLANK = " \t\v\f"
# What YAML puts around a command: a list dash, `run:` or `script:`, and quotes.
_YAML_WRAP = re.compile(r"""^(- +)?((run|script): *)?["']?|["']$""")
_PLAIN_PATH = re.compile(r"^[A-Za-z0-9_./@+-]+$")


class Side:
    """One side's (pre-push's or CI's) test selector, as far as text shows it.

    A line that only feeds a linter (`git diff --name-only | xargs shellcheck`)
    selects no tests. `files` are the scripts the side names whose own text selects.
    CLEAN gives a tracked file's lines without comments.
    """

    def __init__(
        self,
        config: str,
        text: list[str],
        tracked: list[str],
        lint: str,
        clean: Callable[[str], list[str]],
    ) -> None:
        self.config, self.lint = config, lint
        self.tracked = [p for p in tracked if _PLAIN_PATH.match(p)]
        # Indexed once: the scanned repo picks both how many scripts a line names and
        # how many files there are.
        self.known = set(self.tracked)
        self.named: dict[str, list[str]] = {}
        for p in self.tracked:
            self.named.setdefault(p.rsplit("/", 1)[-1], []).append(p)
        self.lines = self.selecting(text)
        names = self.programs(text)
        self.files = [
            p for p in self.tracked if p in names and self.selecting(clean(p))
        ]
        # The fallback may sit in a selecting script or next to the call to it.
        body = [ln for p in self.files for ln in clean(p)]
        self.body = text + body
        self.found = bool(self.lines or self.files)
        # Selecting lines outside those files: in the config or a recipe. TEXT holds
        # a followed script's lines as `spoken` leaves them, so match both forms.
        inside = {self.command(ln) for ln in [*body, *map(spoken, body)]}
        self.inline = {self.command(ln) for ln in self.lines} - inside
        self.where = f"{config} via {self.files[0]}" if self.files else config

    @staticmethod
    def command(line: str) -> str:
        return _YAML_WRAP.sub("", line.strip(_BLANK))

    def selecting(self, lines: list[str]) -> list[str]:
        rx = re.compile(SELECTOR_RX)
        return [ln for ln in lines if rx.search(ln) and not has([ln], self.lint)]

    def programs(self, lines: list[str]) -> set[str]:
        """The tracked scripts LINES name: the path as written, or without its first
        part (`$ROOT/x.sh` arrives as `ROOT/x.sh`). A directory the scan cannot read
        leaves only the basename, which every tracked script of that name matches.
        One that matches nothing is `?` and its basename."""
        found: set[str] = set()
        for name in paths(lines, "sh|bash|py|js|mjs|ts|rb"):
            while name.startswith(("./", "/")):
                name = name.split("/", 1)[1]
            base = name.rsplit("/", 1)[-1]
            exact = [name, name.split("/", 1)[-1]] if ".." not in name else []
            hits = [p for p in exact if p in self.known][:1]
            found.update(hits or self.named.get(base) or ["?" + base])
        return found

    def falls_back(self) -> bool:
        # The label's own line shows the override, not the fallback.
        rx, label, every = (
            re.compile(r, re.I | re.A) for r in (FALLBACK_RX, LABEL_RX, ALL_RX)
        )
        return any(
            rx.search(ln) or (every.search(ln) and has([ln], ALL_CALL_RX))
            for ln in self.body
            if not label.search(ln)
        )

    def tools(self) -> set[str]:
        """Selecting tools run, with `--changedSince` spelled one way."""
        rx = re.compile(SELECTOR_TOOL_RX)
        found = {m.group(0) for ln in self.lines for m in rx.finditer(ln)}
        return {re.sub("[ -]", "", tool).lower() for tool in found}

    def shares(self, other: Side) -> bool:
        """Both reach one selecting script, hand their selection to one script
        that is not just the test entry point, run the same selecting tool, or run the
        same line outside a script (one recipe). Two scripts holding the same line
        are two copies."""
        entries = {f.rsplit("/", 1)[-1] for f in TEST_ENTRIES}
        both = self.programs(self.lines) & other.programs(other.lines)
        return bool(
            set(self.files) & set(other.files)
            or {p for p in both if re.split("[/?]", p)[-1] not in entries}
            or self.tools() & other.tools()
            or self.inline & other.inline
        )


def scan_selector(push: Side, ci: Side, both_exist: bool, emit: Emit) -> None:
    """Rows for a selector the two sides do not share, or an incomplete one.

    BOTH_EXIST is false when there is no pre-push stage or no CI. That gap has its
    own row, so only the selector that does exist is checked."""
    shared = push.shares(ci)
    if not both_exist:
        pass
    elif push.found and ci.found and not shared:
        emit(
            push.config,
            "unshared-test-selector",
            f"pre-push ({push.where}) and CI ({ci.where}) select tests in different"
            " ways: call one selector script from both [test-tiers.md]",
            "MEDIUM",
        )
    elif ci.found and not shared:
        emit(
            push.config,
            "unshared-test-selector",
            f"CI ({ci.where}) selects tests but pre-push ({push.config}) shows no"
            " test selector: call one selector script from both [test-tiers.md]",
            "MEDIUM",
        )
    elif not shared:
        emit(
            ci.config,
            "unshared-test-selector",
            f"pre-push ({push.where}) selects tests but CI ({ci.config}) shows no"
            " test selector: call one selector script from both [test-tiers.md]",
            "MEDIUM",
        )
    sides = [s for s in (push, ci) if s.found]
    unsafe = [s for s in sides if not s.falls_back()]
    if shared and len(unsafe) < len(sides):
        unsafe = []
    for side in unsafe[:1] if shared else unsafe:
        emit(
            side.config,
            "incomplete-test-selector",
            f"The test selector in {side.where} shows no full-suite fallback: run"
            " everything on an unmapped, deleted or cross-cutting path"
            " [test-tiers.md]",
            "MEDIUM",
        )
    label = re.compile(LABEL_RX, re.I | re.A)
    if ci.found and not any(map(label.search, ci.body)):
        emit(
            ci.config,
            "incomplete-test-selector",
            f"CI selects tests ({ci.where}) but shows no label that forces the full"
            " suite: honor ci::full-tests [test-tiers.md]",
            "MEDIUM",
        )
