#!/usr/bin/env python3
"""check-ai-config — Deterministic Pre-Scan (Python primary implementation).

Validates Claude Code configuration files: agent/skill frontmatter, file bloat
thresholds, config consistency, MCP settings, and hook safety.

Python 3.11+ primary implementation behind the language-agnostic TSV contract;
the sibling patterns.sh is the portable bash fallback (it exec's this file when a
python3>=3.11 is present). Both emit byte-identical findings — the parity is
pinned by tests/validate-python-ports.sh. See CLAUDE.md § Key conventions.

Input:  argv[1] = file containing paths to scan (one per line)
Output: TSV to stdout: file<TAB>line<TAB>category<TAB>evidence<TAB>certainty

Exit codes:
  0 = success (zero or more findings)
  1 = usage error (missing argument) or file list not found

File-size/bloat is NOT this scanner's concern: the ai-file-bloat and
doc-file-bloat categories, and their env-overridable per-file-type thresholds,
moved to check-decomposition (issue #663) so that one tool owns line counting.
Two scanners emitting a line-limit finding at line 1 of the same file with
different numbers are two genuinely different messages, which ADR-0001 § 3
identifies as the failure mode to avoid.
"""

from __future__ import annotations

import fnmatch as _fnmatch
import os
import re
import sys

EVIDENCE_CAP = 80  # printf '%.80s' for the grep-derived evidence rows


def strip_eol_cr(content: str) -> str:
    r"""One trailing CR off a line before it becomes evidence (#902, #980).

    Mirrors truncate_chars() in the bash fallback, which has stripped it since
    #902 -- same strip, same before-the-slice order. read_lines() deliberately
    KEEPS a CRLF's `\r` in the line so `$`-anchored regexes behave as they do
    under grep (#980); without this the retained `\r` would reach the TSV and
    the two runtimes' evidence would differ by one byte on any CRLF match.
    """
    return content[:-1] if content.endswith("\r") else content


def read_lines(path: str) -> list[str]:
    r"""PATH's lines under grep's line model: split on `\n` ONLY (#980).

    `newline=""` disables universal-newline translation. Without it a lone `\r`
    is rewritten to `\n` by read() BEFORE any split can see it, so even
    `.split("\n")` reports two lines where `grep -n` reports one -- the bash
    fallback reaches every line through grep, so grep's model is the contract.
    str.splitlines(), which this replaced, additionally splits on `\x0b`,
    `\x0c`, `\x1c`-`\x1e` and U+2028/2029, none of which grep treats as a
    separator.

    The trailing empty left by a final newline is dropped so the count matches
    `grep -n` at both ends (a file with no trailing newline keeps its last line;
    a file that is a bare newline still has one, empty, line).

    A CRLF's `\r` STAYS in the line, exactly as it does under grep -- stripping
    it here would silently change every `$`-anchored regex in every scanner.
    It comes off at the evidence cap instead, mirroring truncate_chars (#902).
    """
    with open(path, "r", encoding="utf-8", errors="replace", newline="") as fh:
        lines = fh.read().split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return lines


def truncate_chars(s: str) -> str:
    """First EVIDENCE_CAP characters of `s`, with a marker when it actually cut.

    THE MARKER IS THE POINT (#786). A silently trimmed evidence field reads as a
    complete one, so a reader reasons about a line that does not end where the
    text stops. The ellipsis REPLACES the last character rather than extending
    past the cap, so the column stays bounded at exactly EVIDENCE_CAP.

    Byte-for-byte equivalent to `truncate_chars` in the sibling patterns.sh --
    tests/validate-python-ports.sh pins the two runtimes' TSV output.
    """
    if len(s) <= EVIDENCE_CAP:
        return s
    return s[: EVIDENCE_CAP - 1] + "\u2026"


def emit(path: str, line_no: str, category: str, message: str, certainty: str) -> None:
    sys.stdout.write("\t".join((path, line_no, category, message, certainty)) + "\n")


def _glob(path: str, pattern: str) -> bool:
    """`case "/$path" in <pattern>)` — a shell glob over the full path. The leading
    slash lets a top-level `agents/b.md` satisfy `*/agents/*.md` like a nested one
    (#1734); callers still emit `path` as given.
    Shell globs are whole-string matches, so `*/agents/*/*.md` etc. work as in
    bash; fnmatch treats `*` as not crossing... it DOES cross '/', matching shell
    `case` semantics here (bash `case` globs are not path-aware)."""
    return _fnmatch.fnmatchcase("/" + path, pattern)


def get_frontmatter(lines: list[str], key: str) -> str:
    """Extract a YAML frontmatter value, mirroring get_frontmatter() in
    patterns.sh: within the first `---`..`---` block, the first `^<key>:` line,
    value trimmed and stripped of one layer of surrounding single/double quotes."""
    # sed -n '/^---$/,/^---$/p' — the inclusive span from the first '---' line to
    # the next '---' line (bash sed prints the block including both fences; if no
    # closing fence, to EOF).
    in_block = False
    block: list[str] = []
    seen_open = False
    for ln in lines:
        if ln == "---":
            if not seen_open:
                seen_open = True
                in_block = True
                block.append(ln)
                continue
            else:
                block.append(ln)
                in_block = False
                break
        if in_block:
            block.append(ln)
    # grep -E "^<key>:" | first; then strip "<key>:" prefix + surrounding quotes.
    key_re = re.compile("^" + re.escape(key) + ":")
    for ln in block:
        if key_re.search(ln):
            # sed "s/^<key>:[[:space:]]*//"
            val = re.sub("^" + re.escape(key) + r":[ \t]*", "", ln, count=1)
            # sed 's/^["\x27]//' then 's/["\x27]\s*$//'  (leading/trailing quote).
            # Here the bash uses a REAL quote class ["'] (written ["'\'']), so a
            # single or double leading/trailing quote is stripped.
            val = re.sub(r"""^["']""", "", val, count=1)
            val = re.sub(r"""["']\s*$""", "", val, count=1)
            return val
    return ""


def check_agent_frontmatter(path: str, lines: list[str]) -> None:
    # BOTH agent layouts (#525). Claude Code discovers PLUGIN agents only as flat
    # `agents/<name>.md`; the nested `agents/<name>/<name>.md` form appears in
    # project-local `.claude/agents/`. Gating on the nested glob alone — as this
    # did — meant the layout this repo mandates got NO frontmatter validation at
    # all, which is the blind spot #494 fixed for the bloat detector and left
    # here.
    nested = _glob(path, "*/agents/*/*.md")
    if not (nested or _glob(path, "*/agents/*.md")):
        return
    basename = path.rsplit("/", 1)[-1]
    dirname = path.rsplit("/", 1)[0] if "/" in path else ""
    dirbase = dirname.rsplit("/", 1)[-1] if dirname else ""

    # NESTED ONLY. The convention being checked is "the file matches its own
    # directory" — meaningless for a flat agent, whose parent dir is always
    # `agents/`. Applying it there would demand `agents.md` and flag every
    # correctly-named flat agent, turning a widened detector into a false-positive
    # generator.
    if nested:
        expected = dirbase + ".md"
        if basename != expected:
            emit(
                path,
                "1",
                "agent-frontmatter",
                f"Agent file should be named {expected}, found {basename}",
                "HIGH",
            )

    if not lines or lines[0] != "---":
        emit(
            path,
            "1",
            "agent-frontmatter",
            "Missing YAML frontmatter (no opening ---)",
            "HIGH",
        )
        return

    name = get_frontmatter(lines, "name")
    desc = get_frontmatter(lines, "description")
    tools = get_frontmatter(lines, "tools")
    model = get_frontmatter(lines, "model")

    if not name:
        emit(
            path,
            "1",
            "agent-frontmatter",
            "Missing required frontmatter field: name",
            "HIGH",
        )
    if not desc:
        emit(
            path,
            "1",
            "agent-frontmatter",
            "Missing required frontmatter field: description",
            "HIGH",
        )
    if not tools:
        emit(
            path,
            "1",
            "agent-frontmatter",
            "Missing required frontmatter field: tools",
            "HIGH",
        )
    if not model:
        emit(
            path,
            "1",
            "agent-frontmatter",
            "Missing required frontmatter field: model",
            "HIGH",
        )
    elif model not in ("fable", "opus", "sonnet", "haiku", "inherit"):
        emit(
            path,
            "1",
            "agent-frontmatter",
            f"Invalid model value: {model} "
            "(expected fable, opus, sonnet, haiku, or inherit)",
            "HIGH",
        )

    if tools == "*":
        emit(
            path,
            "1",
            "agent-frontmatter",
            "Agent uses wildcard tools (*) — scope to specific tools",
            "MEDIUM",
        )


def check_skill_frontmatter(path: str, lines: list[str]) -> None:
    if not _glob(path, "*/skills/*/SKILL.md"):
        return
    dirname = path.rsplit("/", 1)[0] if "/" in path else ""

    if not lines or lines[0] != "---":
        emit(
            path,
            "1",
            "skill-frontmatter",
            "Missing YAML frontmatter (no opening ---)",
            "HIGH",
        )
        return

    desc = get_frontmatter(lines, "description")
    if not desc:
        emit(
            path,
            "1",
            "skill-frontmatter",
            "Missing required frontmatter field: description",
            "HIGH",
        )

    if not any(
        re.search(
            r"^## (Workflow|Step|Phase|Categories|Conventions|Rules|Patterns|When to)",
            ln,
        )
        for ln in lines
    ):
        emit(
            path,
            "1",
            "skill-frontmatter",
            "No structural section found "
            "(expected ## Workflow, ## Categories, or similar)",
            "MEDIUM",
        )

    if not os.path.isfile(os.path.join(dirname, "metadata.yml")):
        emit(
            path,
            "1",
            "skill-frontmatter",
            "Missing metadata.yml in skill directory",
            "MEDIUM",
        )


# Backtick-quoted relative path with a source-file extension and at least one
# `/`. The char class [A-Za-z0-9_.-] excludes `$ { } * :`, so `${VAR}` templates,
# globs, and `scheme://` URLs cannot match — the skip is built into the pattern.
DRIFT_PATH_RE = re.compile(
    r"`([A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)+\.(?:sh|py|js|mjs|ts|json|ya?ml|md|toml))`"
)
# Backtick-quoted `<plugin>:<name>` cross-reference (lowercase kebab both sides).
CROSSREF_RE = re.compile(r"`([a-z0-9][a-z0-9-]*):([a-z0-9][a-z0-9-]*)`")


def check_claude_md_drift(path: str, lines: list[str]) -> None:
    """CLAUDE.md / AGENTS.md referencing a relative file path that does not exist
    (resolved against the document's own directory, like check-docs-deadlinks).
    MEDIUM — the LLM pass separates literal drift from illustrative paths and
    verifies referenced *commands* (which this deterministic pass does not check).
    """
    if not (_glob(path, "*/CLAUDE.md") or _glob(path, "*/AGENTS.md")):
        return
    file_dir = path.rsplit("/", 1)[0] if "/" in path else "."
    for idx, content in enumerate(lines, start=1):
        for m in DRIFT_PATH_RE.finditer(content):
            target = m.group(1)
            if not os.path.exists(file_dir + "/" + target):
                emit(
                    path,
                    str(idx),
                    "claude-md-drift",
                    "Referenced path not found: "
                    + truncate_chars(strip_eol_cr(target)),
                    "MEDIUM",
                )


def _plugins_dir_for(path: str) -> str | None:
    """The `<root>/plugins` directory for a file living under it, or None."""
    # Leading `plugins/` first: the outermost root wins, as it does for `./plugins/`.
    if path.startswith("plugins/"):
        return "plugins"
    if "/plugins/" in path:
        return path.split("/plugins/")[0] + "/plugins"
    return None


def check_config_inconsistency(path: str, lines: list[str]) -> None:
    """Skill/agent markdown citing a `<plugin>:<name>` agent or skill that does
    not exist. Only fires when `<plugins>/<plugin>/` is a real plugin dir but
    neither `agents/<name>.md` nor `skills/<name>/SKILL.md` resolves under it —
    so non-plugin `foo:bar` tokens (e.g. `go:generate`) are ignored. MEDIUM.
    """
    if not (_glob(path, "*/skills/*.md") or _glob(path, "*/agents/*.md")):
        return
    plugins_dir = _plugins_dir_for(path)
    if plugins_dir is None:
        return
    for idx, content in enumerate(lines, start=1):
        for m in CROSSREF_RE.finditer(content):
            plugin, name = m.group(1), m.group(2)
            if not os.path.isdir(plugins_dir + "/" + plugin):
                continue  # not a plugin reference — leave it alone
            agent_md = plugins_dir + "/" + plugin + "/agents/" + name + ".md"
            skill_md = plugins_dir + "/" + plugin + "/skills/" + name + "/SKILL.md"
            if not os.path.isfile(agent_md) and not os.path.isfile(skill_md):
                emit(
                    path,
                    str(idx),
                    "config-inconsistency",
                    "Referenced agent/skill not found: "
                    + truncate_chars(strip_eol_cr((plugin + ":" + name))),
                    "MEDIUM",
                )


def check_mcp_config(path: str, lines: list[str]) -> None:
    if not _glob(path, "*.json"):
        return
    for idx, line in enumerate(lines, start=1):
        if not re.search(r'"http://', line):
            continue
        if re.search(r"(localhost|127\.0\.0\.1|host\.docker\.internal)", line):
            continue
        emit(
            path,
            str(idx),
            "mcp-misconfiguration",
            "Insecure HTTP URL in config (use HTTPS): "
            + truncate_chars(strip_eol_cr(line)),
            "HIGH",
        )


def check_hook_safety(path: str, lines: list[str]) -> None:
    if not (_glob(path, "*.json") or _glob(path, "*.sh")):
        return
    destructive = re.compile(
        r"(rm\s+-rf\s|git\s+reset\s+--hard|git\s+clean\s+-fd|docker\s+system\s+prune)"
    )
    secret_leak = re.compile(
        r"(echo|printf).*\$(ANTHROPIC_|GITHUB_TOKEN|GITLAB_TOKEN|API_KEY|SECRET|PASSWORD|OP_.*_REF)"
    )
    for idx, line in enumerate(lines, start=1):
        if destructive.search(line):
            emit(
                path,
                str(idx),
                "hook-safety",
                "Destructive command in hook without confirmation: "
                + truncate_chars(strip_eol_cr(line)),
                "HIGH",
            )
        if secret_leak.search(line):
            emit(
                path,
                str(idx),
                "hook-safety",
                "Potential secret leak in hook output: "
                + truncate_chars(strip_eol_cr(line)),
                "HIGH",
            )


def check_harness_logic(path: str, lines: list[str]) -> None:
    if not _glob(path, "*workflow.js"):
        return
    # Non-unique finding ref: `${a}:${b}:${c}` template, no per-finding `#${...}`.
    ref_collide = re.compile(r"`\$\{[^}]+\}:\$\{[^}]+\}:\$\{[^}]+\}`")
    # Bare agentType — a quoted value with no `:` namespace.
    bare_agent = re.compile(r"""agentType:[ \t]*['"][^'":]+['"]""")
    unsafe_interp = re.compile(r"dangerously-skip-permissions.*\$\{")
    install = re.compile(r"(npm install|pnpm install|composer update|yarn install)")
    install_safe = re.compile(
        r"(package-lock-only|ignore-scripts|no-scripts|lockfile-only|update-lockfile)"
    )
    for idx, line in enumerate(lines, start=1):
        if ref_collide.search(line) and not re.search(r"#\$\{", line):
            emit(
                path,
                str(idx),
                "harness-logic",
                "Finding ref may collide (no per-finding index): "
                + truncate_chars(strip_eol_cr(line)),
                "MEDIUM",
            )
        if bare_agent.search(line):
            emit(
                path,
                str(idx),
                "harness-logic",
                "Bare agentType (needs <plugin>:<name> for the Workflow tool): "
                + truncate_chars(strip_eol_cr(line)),
                "MEDIUM",
            )
        if unsafe_interp.search(line):
            emit(
                path,
                str(idx),
                "harness-logic",
                "Interpolation into --dangerously-skip-permissions (validate first): "
                + truncate_chars(strip_eol_cr(line)),
                "HIGH",
            )
        if install.search(line) and not install_safe.search(line):
            emit(
                path,
                str(idx),
                "harness-logic",
                "Install/regen may run lifecycle scripts (use lockfile-only): "
                + truncate_chars(strip_eol_cr(line)),
                "MEDIUM",
            )


def scan_file(path: str, lines: list[str]) -> None:
    check_agent_frontmatter(path, lines)
    check_skill_frontmatter(path, lines)
    check_claude_md_drift(path, lines)
    check_config_inconsistency(path, lines)
    check_mcp_config(path, lines)
    check_hook_safety(path, lines)
    check_harness_logic(path, lines)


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


def main(argv: list[str]) -> int:
    if len(argv) < 2 or not argv[1]:
        sys.stderr.write("Usage: patterns.py <file-list>\n")
        return 1

    file_list = argv[1]
    try:
        # LF only, as bash reads it: "" would still split on a lone CR. A CR
        # before the LF is part of the line ending (#1809).
        with open(
            file_list, "r", encoding="utf-8", errors="replace", newline="\n"
        ) as fh:
            paths = [ln.removesuffix("\n").removesuffix("\r") for ln in fh]
    except OSError:
        sys.stderr.write("Error: file list not found: " + file_list + "\n")
        return 1

    if assert_file_list_shape(paths, file_list, os.path.basename(__file__)):
        return 1

    for path in paths:
        if not path:
            continue
        try:
            lines = read_lines(path)
        except OSError:
            continue
        scan_file(path, lines)

    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
