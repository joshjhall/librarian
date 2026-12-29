#!/usr/bin/env python3
"""drift-detect — Deterministic Pre-Scan (Python primary implementation).

Compares planned files (from an issue body) against actual changed files (from
git diff) to detect file-level drift.

Python 3.11+ primary implementation behind the language-agnostic TSV contract;
the sibling patterns.sh is the portable bash fallback (it exec's this file when a
python3>=3.11 is present). Both emit byte-identical findings — the parity is
pinned by tests/validate-python-ports.sh. See CLAUDE.md § Key conventions.

Input:
  argv[1] = file containing actual changed file paths (one per line)
  argv[2] = file containing planned file paths (one per line)

This tool is the two-argument outlier in the pre-scan family (every other tool
takes a single file-list arg).

Output: TSV to stdout: file<TAB>line<TAB>category<TAB>evidence<TAB>certainty

Exit codes:
  0 = success (zero or more findings)
  1 = usage error (missing argument) or a list file not found
"""

from __future__ import annotations

import os
import re
import sys

# Known side-effect files commonly modified as a consequence of other changes
# (not scope drift) — mirrors SIDE_EFFECT_PATTERNS in patterns.sh.
SIDE_EFFECT_PATTERNS = (
    "package-lock.json",
    "yarn.lock",
    "pnpm-lock.yaml",
    "go.sum",
    "Cargo.lock",
    "Gemfile.lock",
    "poetry.lock",
    "composer.lock",
    ".gitignore",
)


def emit(name: str, category: str, evidence: str, certainty: str) -> None:
    """Emit one TSV row. drift-detect always reports line 0 (file-level)."""
    sys.stdout.write("\t".join((name, "0", category, evidence, certainty)) + "\n")


def _trim(s: str) -> str:
    """sed 's/^[[:space:]]*//;s/[[:space:]]*$//' — strip leading/trailing space."""
    return s.strip(" \t\r\v\f")


def _read_lines(path: str) -> list[str]:
    # LF only, as bash reads it: "" would still split on a lone CR. A CR
    # before the LF is part of the line ending (#1809).
    with open(path, "r", encoding="utf-8", errors="replace", newline="\n") as fh:
        return [ln.removesuffix("\n").removesuffix("\r") for ln in fh]


def _basename_no_ext(path: str) -> str:
    """basename PATH | sed 's/\\.[^.]*$//' — file name minus a final extension."""
    base = path.rsplit("/", 1)[-1]
    return re.sub(r"\.[^.]*$", "", base)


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
        sys.stderr.write("Usage: patterns.py <actual-files> <planned-files>\n")
        return 1
    if len(argv) < 3 or not argv[2]:
        sys.stderr.write("Usage: patterns.py <actual-files> <planned-files>\n")
        return 1

    actual_path, planned_path = argv[1], argv[2]
    if not os.path.isfile(actual_path):
        sys.stderr.write("Error: actual files list not found: " + actual_path + "\n")
        return 1
    if not os.path.isfile(planned_path):
        sys.stderr.write("Error: planned files list not found: " + planned_path + "\n")
        return 1

    actual_raw = _read_lines(actual_path)
    planned_raw = _read_lines(planned_path)

    _tool = os.path.basename(__file__)
    if assert_file_list_shape(actual_raw, actual_path, _tool):
        return 1
    if assert_file_list_shape(planned_raw, planned_path, _tool):
        return 1

    # --- Category: planned-not-touched ---
    # A planned file (or a file within a planned directory) absent from the diff.
    for planned in planned_raw:
        if not planned:
            continue
        planned = _trim(planned)
        if not planned:
            continue
        found = False
        for actual in actual_raw:
            if not actual:
                continue
            if actual == planned or actual.startswith(planned + "/"):
                found = True
                break
        if not found:
            emit(
                planned,
                "planned-not-touched",
                "Planned file not found in git diff",
                "HIGH",
            )

    # --- Category: unplanned-modification ---
    # A changed file not in the plan (side-effect / test → LOW; else MEDIUM).
    for actual in actual_raw:
        if not actual:
            continue
        found = False
        for planned in planned_raw:
            if not planned:
                continue
            planned = _trim(planned)
            if not planned:
                continue
            if actual == planned or actual.startswith(planned + "/"):
                found = True
                break
        if found:
            continue

        is_side_effect = any(actual.endswith(pat) for pat in SIDE_EFFECT_PATTERNS)

        is_test_for_planned = False
        for planned in planned_raw:
            if not planned:
                continue
            planned = _trim(planned)
            if not planned:
                continue
            pb = _basename_no_ext(planned)
            # case: *test*<pb>* | *<pb>*test* | *<pb>*spec*
            if (
                re.search(r"test.*" + re.escape(pb), actual)
                or re.search(re.escape(pb) + r".*test", actual)
                or re.search(re.escape(pb) + r".*spec", actual)
            ):
                is_test_for_planned = True
                break

        if is_side_effect or is_test_for_planned:
            emit(
                actual,
                "unplanned-modification",
                "Modified but not in plan (side-effect or test)",
                "LOW",
            )
        else:
            emit(
                actual,
                "unplanned-modification",
                "Modified but not listed in plan",
                "MEDIUM",
            )

    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
