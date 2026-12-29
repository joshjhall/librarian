#!/usr/bin/env python3
"""check-okf-conformance — Deterministic Pre-Scan (Python primary implementation).

Answers ONE question about a memory bundle: is it a conformant Open Knowledge
Format bundle at the SCHEMA FLOOR? Graph health (orphans, index budgets),
semantic quality (near-duplicates), and migration are separate slices of the
OKF epic and deliberately out of scope here.

The floor is OKF §11, and it is small:

  1. every non-reserved `.md` has a parseable YAML frontmatter block,
  2. every such block carries a non-empty `type`,
  3. the reserved files (`index.md`, `log.md`) follow §8 / §9 when present.

TWO KINDS OF FAILURE, KEPT STRICTLY APART. This distinction is the whole design
and conflating it is how this lands wrong:

  * THE BUNDLE is never rejected. Spec §11 says a consumer MUST NOT reject a
    bundle for unknown `type` values, unrecognized extra keys, broken
    cross-links, or a missing `index.md`, and §12 says an unfamiliar declared
    version calls for best-effort consumption rather than refusal. So every
    conformance problem — including version drift — is a FINDING AT EXIT 0.
    Non-conformance is reported, never fatal.

  * THE TOOL fails loud. A missing/malformed version pin, a usage error, or an
    unreadable file list exits NON-ZERO with an actionable message, because a
    tool that cannot do its job must not report a clean bundle it never checked
    (the runtime policy, #538/#571).

Python 3.11+ primary implementation behind the language-agnostic TSV contract;
the sibling patterns.sh is the portable bash fallback (it exec's this file when a
python3>=3.11 is present). Both emit byte-identical findings — parity is pinned by
tests/validate-python-ports.sh, and the classification behavior by
tests/validate-okf-detectors.sh. See CLAUDE.md § Key conventions.

NO LIBRARIAN-SPECIFIC VALUE IS HARDCODED. The reserved names are the spec's
(`index.md`, `log.md`) and nothing else. check-decomposition's `MEMORY.md` /
`index-*.md` index heuristic is one repo's naming convention, and a portable
validator that FIXED it would mis-classify every other repo's bundle — so the
slice-B health pass (bundle_graph.py, #669) takes those three as a CONFIGURABLE
DEFAULT in thresholds.yml § health.index_names, overridable per repo. Default,
never contract: that is the distinction this paragraph exists to hold.

Input:  argv[1] = file containing paths to scan (one per line)
Output: TSV to stdout: file<TAB>line<TAB>category<TAB>evidence<TAB>certainty

Exit codes:
  0 = success (zero or more findings) — including a non-conformant bundle
  1 = usage error, file list not found, or an unresolvable version pin
"""

from __future__ import annotations

import os
import re
import sys

# sys.path seeding rather than a package import: this file is executed directly
# (`python3 patterns.py <list>`), so there is no package context and a relative
# import would fail. Same idiom as check-decomposition/patterns.py's loc_engine
# import, for the same reason.
_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

from bundle_graph import is_index, read_index_names, scan_bundle  # noqa: E402

EVIDENCE_CAP = 80  # matches truncate_chars 80 in patterns.sh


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


# Reserved filenames, OKF §3.1. These have defined meaning at ANY level of the
# hierarchy and are NOT concept documents, so the concept-level rules (§4.1
# frontmatter, required `type`) do not apply to them. Exactly the spec's two —
# see the module docstring on why no repo-specific names join this tuple.
RESERVED = ("index.md", "log.md")

# Category slugs — kept as constants so the bash fallback reuses identical
# literals (byte-parity insurance), same discipline as the L_* labels below.
C_MISSING_TYPE = "okf-missing-type"
C_UNPARSEABLE = "okf-unparseable-frontmatter"
C_VERSION_DRIFT = "okf-version-drift"
C_RESERVED_STRUCTURE = "okf-reserved-file-structure"

# Evidence labels — ONE literal per situation, mirrored verbatim in patterns.sh.
L_NO_FRONTMATTER = "Concept has no frontmatter block"
L_UNTERMINATED = "Frontmatter block is not terminated"
L_BAD_LINE = "Frontmatter line is not parseable"
L_TYPE_ABSENT = "Concept frontmatter has no type key"
L_TYPE_EMPTY = "Concept type is present but empty"
L_DRIFT = "Bundle declares okf_version"
L_INDEX_FRONTMATTER = "index.md carries frontmatter"
L_LOG_DATE = "log.md date heading is not ISO 8601 YYYY-MM-DD"

# A frontmatter delimiter: `---` alone on its line (§4). Trailing whitespace is
# tolerated because editors add it invisibly and rejecting a document over it
# would be exactly the pedantry §11 forbids.
DELIM_RE = re.compile(r"^---[ \t]*$")

# A `key: value` line. The key shape is deliberately permissive — producers MAY
# add any keys (§4.1 Extensions) — but it must look like a key: no leading
# whitespace (that is a nested value, handled separately) and a colon.
KEY_RE = re.compile(r"^([^:#\s][^:]*):(.*)$")

# A nested/continuation line inside the block: indented content, a list item, a
# comment, or blank. We do not interpret these — the floor asks only that the
# block is parseable, and a full YAML model would be a much larger surface with
# a much larger chance of the two impls disagreeing.
NESTED_RE = re.compile(r"^([ \t]+.*|-[ \t].*|#.*|[ \t]*)$")

# §9: log.md date headings MUST be ISO 8601 YYYY-MM-DD. Any `##` heading in a
# log.md is treated as a date heading — that is what the section is for.
LOG_HEADING_RE = re.compile(r"^##[ \t]+(.*?)[ \t]*$")
ISO_DATE_RE = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$")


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


def fail(message: str) -> int:
    """Print an actionable TOOL-side error and return the non-zero code.

    Distinct from every bundle-conformance path, which returns findings at
    exit 0. See the module docstring."""
    sys.stderr.write("ERROR: " + message + "\n")
    return 1


def bundle_root() -> str:
    """The configured bundle root, normalized for matching.

    Resolution order: $OKF_BUNDLE_ROOT -> $MEMORY_BUNDLE_ROOT -> `.claude/memory`.
    MEMORY_BUNDLE_ROOT is check-decomposition's existing convention (#700), so
    one setting moves every bundle-aware scanner together; OKF_BUNDLE_ROOT is
    the escape hatch for a repo whose OKF bundle is not its memory bundle.

    An EMPTY value means no bundle is configured: classification is off and
    nothing errors.

    Normalization strips a leading `./` and any trailing `/` so that every
    spelling of the same root — `.claude/memory`, `./.claude/memory`,
    `.claude/memory/` — decides alike. An unnormalized root would simply fail to
    match, the scan would emit nothing, and it would still exit 0: a silent
    fail-open (the #662 class). Mirrors _bundle_root() in
    check-decomposition/patterns.py.
    """
    root = os.environ.get("OKF_BUNDLE_ROOT")
    if root is None:
        root = os.environ.get("MEMORY_BUNDLE_ROOT", ".claude/memory")
    root = root.strip()
    while root.startswith("./"):
        root = root[2:]
    while root.endswith("/"):
        root = root[:-1]
    return root


def _thresholds_path() -> str:
    """thresholds.yml beside THIS file — resolved from the module location, not
    $PWD, so the scanner works from any working directory."""
    return os.path.join(os.path.dirname(os.path.abspath(__file__)), "thresholds.yml")


def read_pinned_version(path: str) -> str:
    """The pinned OKF version, or "" when it cannot be resolved.

    Resolution order: $OKF_PINNED_VERSION -> `okf.pinned_version` in
    thresholds.yml -> "" (which the caller turns into a loud non-zero exit).

    The parse is intentionally tiny and mirrors the bash twin exactly: find the
    top-level `okf:` key, then read `pinned_version:` from the indented block
    beneath it, stopping at the next top-level key. A full YAML parser would be
    a much bigger surface for the two impls to disagree across, and this file's
    shape is fixed.

    Quotes are stripped and an inline `# comment` is dropped, matching how the
    value is actually written in thresholds.yml.

    The top-level test is `line[0]` not being a space and not being `-`, matching
    the bash twin's globs. Deliberately NOT str.isalpha(), which is
    Unicode-aware where a bash glob is not — that exact divergence cost #686 a
    silent disagreement between the two runtimes reading one config.
    """
    env = os.environ.get("OKF_PINNED_VERSION", "").strip()
    if env:
        return env
    try:
        lines = read_lines(path)
    except OSError:
        return ""
    in_okf = False
    for line in lines:
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        # A column-0 line ends the `okf:` block. A top-level KEY may also open
        # it; a top-level LIST ITEM (`- ...`) only closes it, matching the bash
        # twin's three `case` arms exactly. Leaving `in_okf` untouched on the
        # list-item arm would let python keep reading an indented
        # `pinned_version:` that bash had already stepped out of — same file,
        # different pin, and on the config a consumer repo is invited to
        # override (thresholds.yml § "place a modified copy").
        if not line[0].isspace():
            in_okf = line.startswith("okf:")
            continue
        if not in_okf:
            continue
        stripped = line.strip()
        if not stripped.startswith("pinned_version:"):
            continue
        val = stripped[len("pinned_version:") :]
        # Drop an inline comment before unquoting, so `"0.2" # OKF_PINNED_VERSION`
        # yields `0.2` rather than the whole tail.
        hash_at = val.find("#")
        if hash_at >= 0:
            val = val[:hash_at]
        val = val.strip().strip("\"'").strip()
        return val
    return ""


def emit(path: str, line_no: int, category: str, evidence: str, certainty: str) -> None:
    """Write one TSV finding row.

    Evidence is capped at EVIDENCE_CAP CHARACTERS (not bytes) to match the bash
    twin's truncate_chars; a byte-wise cap can split a UTF-8 character and break
    parity on multibyte content (#17).

    Evidence carries a LABEL plus at most a fragment of the offending line. It
    must never carry a document's body: a memory bundle holds operator-specific
    working notes, and in a consumer repo material this repo has never seen
    (#664 Notes)."""
    sys.stdout.write(
        "\t".join(
            (
                path,
                str(line_no),
                category,
                truncate_chars(strip_eol_cr(evidence)),
                certainty,
            )
        )
        + "\n"
    )


def bundle_dir_of(path: str, root: str) -> str:
    """The CONCRETE bundle directory PATH lives in — its prefix up to and
    including ROOT — or "" when it is not in a bundle.

    The slice-B graph pass needs a directory to enumerate, and it MUST come from
    the file list rather than from `os.path.join(os.getcwd(), root)`. The
    configured root is a RELATIVE fragment matched anywhere in a path
    (`in_bundle` accepts `*/ROOT/*`), so resolving it against the CWD scans a
    different bundle than the one the caller passed whenever the two differ —
    for a scanner given /tmp/fixture/.claude/memory/x.md while sitting in a repo
    that has its own .claude/memory, that means silently reporting on the repo's
    real bundle. Caught by the conformant-bundle fixture, which went from zero
    rows to rows about files it had never heard of."""
    if not root:
        return ""
    if path.startswith(root + "/"):
        return root
    marker = "/" + root + "/"
    at = path.find(marker)
    if at < 0:
        return ""
    return path[: at + len(marker) - 1]


def in_bundle(path: str, root: str) -> bool:
    """True when PATH lies under the configured bundle ROOT.

    LITERAL containment, deliberately not fnmatch. The root is operator
    configuration and may contain glob metacharacters (`[`, `*`, `?`); routing it
    through fnmatch would read those as syntax while the bash twin's QUOTED
    `case` pattern matches them literally — the two impls would then disagree
    about the same file, silently, at exit 0. Mirrors bundle_kind() in
    check-decomposition/patterns.py, which documents the same trap."""
    if not root:
        return False
    return path.startswith(root + "/") or ("/" + root + "/") in path


def is_bundle_root_file(path: str, root: str) -> bool:
    """True when PATH sits at the TOP level of the bundle, not in a subdirectory.

    §8 permits frontmatter in a bundle-ROOT index.md only, so this distinction
    decides whether an `okf_version` is legitimate or a structure finding."""
    if not root:
        return False
    if path.startswith(root + "/"):
        rest = path[len(root) + 1 :]
    else:
        marker = "/" + root + "/"
        at = path.find(marker)
        if at < 0:
            return False
        rest = path[at + len(marker) :]
    return "/" not in rest


def parse_frontmatter(lines: list[str]) -> tuple[dict[str, str], int, str, int]:
    """Parse a leading frontmatter block.

    Returns (keys, end_line, error, error_line) where `keys` maps key -> raw
    value string, `end_line` is the 1-based line of the closing delimiter (0 when
    there is no block), `error` is "" or one of the L_* labels, and `error_line`
    is the 1-based line the error refers to.

    The grammar is deliberately minimal — delimiters, `key: value`, and
    nested/list/comment/blank continuation lines. Anything structurally
    unrecognizable is reported as unparseable; nothing is interpreted beyond the
    keys themselves. Extra keys are collected without judgment: §4.1 says
    consumers MUST NOT reject documents with unrecognized fields.
    """
    keys: dict[str, str] = {}
    if not lines or not DELIM_RE.match(lines[0]):
        return ({}, 0, L_NO_FRONTMATTER, 1)
    for idx in range(1, len(lines)):
        line = lines[idx]
        if DELIM_RE.match(line):
            return (keys, idx + 1, "", 0)
        m = KEY_RE.match(line)
        if m:
            key = m.group(1).rstrip()
            # First occurrence wins, so a duplicated key cannot mask the first
            # value. Duplicates are not themselves a finding — §11 does not make
            # them one.
            if key not in keys:
                keys[key] = m.group(2).strip()
            continue
        if NESTED_RE.match(line):
            continue
        return (keys, 0, L_BAD_LINE, idx + 1)
    return (keys, 0, L_UNTERMINATED, 1)


def scan_concept(path: str, lines: list[str]) -> None:
    """Concept-level rules (§4.1, §11 items 1-2): parseable frontmatter with a
    non-empty `type`. Reserved files never reach here."""
    keys, _end, err, err_line = parse_frontmatter(lines)
    if err:
        emit(path, err_line, C_UNPARSEABLE, err, "HIGH")
        return
    if "type" not in keys:
        emit(path, 1, C_MISSING_TYPE, L_TYPE_ABSENT, "HIGH")
        return
    if not keys["type"].strip():
        emit(path, 1, C_MISSING_TYPE, L_TYPE_EMPTY, "HIGH")
    # An UNKNOWN type value is fully conformant (§4.1: "consumers MUST tolerate
    # unknown types gracefully"), as are any additional producer-defined keys.
    # Nothing more is checked — `type` is the entire floor.


def _okf_version_line(lines: list[str], end: int) -> int:
    """The 1-based line of the `okf_version` key inside the frontmatter block, so
    the finding points at the declaration rather than at line 1. Falls back to 1
    if it cannot be located."""
    limit = end if end > 0 else len(lines)
    for idx in range(1, limit):
        m = KEY_RE.match(lines[idx])
        if m and m.group(1).rstrip() == "okf_version":
            return idx + 1
    return 1


def scan_index(path: str, lines: list[str], root: str, pinned: str) -> None:
    """§8: an index.md carries NO frontmatter, with one exception — a
    bundle-ROOT index.md MAY carry `okf_version` (§12, the only place
    frontmatter is permitted in an index.md).

    An index.md with no frontmatter at all is the normal, conformant case and is
    silent. A MISSING index.md is likewise not a finding: §11 forbids rejecting
    a bundle for one, and a file that does not exist is never in the scan list."""
    if not lines or not DELIM_RE.match(lines[0]):
        return
    keys, end, err, err_line = parse_frontmatter(lines)
    if err:
        emit(path, err_line, C_UNPARSEABLE, err, "HIGH")
        return
    at_root = is_bundle_root_file(path, root)
    extra = [k for k in keys if k != "okf_version"]
    # A non-root index.md may carry no frontmatter at all; a root one may carry
    # okf_version and nothing else.
    if not at_root or extra:
        emit(path, 1, C_RESERVED_STRUCTURE, L_INDEX_FRONTMATTER, "MEDIUM")
    if at_root and "okf_version" in keys:
        declared = keys["okf_version"].strip().strip("\"'").strip()
        # An ABSENT okf_version is not a finding (§12: bundles MAY declare one).
        # A declared version that differs from the pin is LOW and still exit 0 —
        # §12 asks for best-effort consumption, not refusal.
        if declared and declared != pinned:
            emit(
                path,
                _okf_version_line(lines, end),
                C_VERSION_DRIFT,
                L_DRIFT + " " + declared + ", pinned " + pinned,
                "LOW",
            )


def scan_log(path: str, lines: list[str]) -> None:
    """§9: date headings MUST use ISO 8601 YYYY-MM-DD. The entries themselves are
    prose and the leading bold word (`**Update**`) is a convention, not a
    requirement — so nothing else in a log.md is checked."""
    fenced = False
    for idx, line in enumerate(lines, start=1):
        if line.startswith("```") or line.startswith("~~~"):
            fenced = not fenced
            continue
        if fenced:
            continue
        m = LOG_HEADING_RE.match(line)
        if not m:
            continue
        heading = m.group(1)
        if not ISO_DATE_RE.match(heading):
            emit(path, idx, C_RESERVED_STRUCTURE, L_LOG_DATE + ": " + heading, "MEDIUM")


def scan_file(
    path: str,
    lines: list[str],
    root: str,
    pinned: str,
    index_names: list[str],
) -> None:
    """Route one bundle file to the rules that apply to it.

    ROUTED BY THE CONFIGURED INDEX NAMES, not by the literal `index.md`.

    This used to be `if base == "index.md"`, which meant a bundle whose index is
    `MEMORY.md` or `index-<topic>.md` — the two names this scanner's OWN
    `health.index_names` default declares — had every index routed to
    scan_concept, which demands the frontmatter §8 says an index must NOT carry.
    Measured on this repo: all 6 baselined okf-unparseable-frontmatter findings
    were that false positive (MEMORY.md plus five index-*.md); zero were genuine.

    The module disagreed with ITSELF: bundle_graph's health pass already
    partitions indexes from concepts with exactly this predicate, so MEMORY.md
    was an index to slice B and a malformed concept to slice A. Reusing
    is_index() here is what makes the two passes agree — a routing fix, not a new
    rule, and it keeps RESERVED as the spec's two names only.

    SCOPED TO THE BUNDLE ROOT, matching the graph pass it was made to agree with
    (bundle_graph.scan_bundle is root-level only, by its own docstring). is_index()
    compares BASENAMES, and the default config ships a glob (`index-*.md`), so
    without this scoping a nested concept legitimately named
    `sub/index-of-known-issues.md` would route to scan_index() — suppressing its
    §11 `type` check (a false negative) and emitting a spurious
    `okf-reserved-file-structure` row instead (measured: it did). A configured
    index name identifies THIS bundle's routing files, which live at its root; a
    same-named file in a subdirectory is a concept.

    `index.md` keeps routing as an index at ANY depth: §3.1 reserves that name
    hierarchy-wide, so it is never a concept wherever it appears.

    `log.md` stays a literal for the same §3.1 reason: it is a changelog at any
    level, reserved rather than configured, and it is not an index.
    """
    base = path.rsplit("/", 1)[-1]
    if base == "log.md":
        scan_log(path, lines)
    elif base == "index.md" or (
        is_index(base, index_names) and is_bundle_root_file(path, root)
    ):
        scan_index(path, lines, root, pinned)
    else:
        scan_concept(path, lines)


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

    # TOOL-side gate, resolved BEFORE any scanning: without a pin there is
    # nothing to compare a declared okf_version against, so proceeding would
    # emit a findings-free report of a bundle that was never fully checked.
    # Loud and non-zero, never a silent skip (#538/#571).
    pinned = read_pinned_version(_thresholds_path())
    if not pinned:
        return fail(
            "no OKF version pin — set OKF_PINNED_VERSION or provide "
            "`okf.pinned_version` in thresholds.yml. It is the single source "
            "of the pin; without it version drift cannot be judged."
        )
    if not re.match(r"^[0-9]+\.[0-9]+$", pinned):
        return fail(
            "OKF version pin is not a <major>.<minor> version: "
            + pinned
            + " (spec §12). A malformed pin would silently never match a "
            "declared version."
        )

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

    root = bundle_root()
    # Resolved ONCE, not per file: the routing predicate below reads it for every
    # path, and re-reading thresholds.yml per file would make the scan's cost
    # scale with the bundle for no behavioral gain.
    index_names = read_index_names(_thresholds_path())
    # The CONCRETE bundle directories seen in the file list, in first-seen order.
    # One list may span more than one bundle (a fixture tree, a monorepo), so the
    # graph pass runs once per distinct directory.
    bundle_dirs: list[str] = []
    for path in paths:
        if not path:
            continue
        # Only markdown inside the configured bundle is OKF content. A repo with
        # no bundle (or no configured root) simply produces nothing: "nothing to
        # check" is exit 0, not an error.
        if not path.endswith(".md") or not in_bundle(path, root):
            continue
        seen_dir = bundle_dir_of(path, root)
        if seen_dir and seen_dir not in bundle_dirs:
            bundle_dirs.append(seen_dir)
        try:
            lines = read_lines(path)
        except OSError:
            continue
        scan_file(path, lines, root, pinned, index_names)

    # Slice B (#669): the whole-bundle graph + health pass. GATED ON THE FILE
    # LIST, but not DRIVEN by it — see scan_bundle()'s docstring. Running it only
    # for bundles the list actually referenced keeps a non-bundle diff silent
    # (and keeps the empty-list contract: no bundle file, no output), while the
    # pass itself reads the bundle from disk because an index that should name a
    # concept is usually not in the same diff as the concept.
    for bundle_dir in bundle_dirs:
        scan_bundle(bundle_dir, emit, _thresholds_path())

    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
