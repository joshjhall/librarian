#!/usr/bin/env python3
"""check-code-health — Deterministic Pre-Scan (Python primary implementation).

Detects code-health patterns catchable by regex: tech-debt markers, debug
statements, and empty error handlers. Results are passed to the LLM for
context-dependent confirmation/dismissal.

Python 3.11+ primary implementation behind the language-agnostic TSV contract;
the sibling patterns.sh is the portable bash fallback (it exec's this file when a
python3>=3.11 is present). Both emit byte-identical findings — the parity is
pinned by tests/validate-python-ports.sh, and the classification behavior by
tests/validate-scanner-classification.sh. See CLAUDE.md § Key conventions.

Note on the shared bash regions: patterns.sh carries three `>>> shared:` blocks
(`is-test-file`, `debug-print-scan`, `debugger-scan`) kept byte-identical with
ship-issue/pre-review-gates.sh by tests/validate-shared-scanner-sync.sh. Those
blocks live in the BASH fallback; this file re-expresses the same logic in
Python, and the parity test guarantees it stays equivalent to the bash (and thus
to the shared copy). A further region, `scanner-pattern-line`, was retired from
this pair by #604 — the predicate now lives only in pre-review-gates.sh, whose
unanchored ai-slop arms are the sole place it earns its keep.

The debug detection is split into two families (#680), mirroring the bash:
prints (stdout — a CLI's actual output) and debuggers (never output). Both this
scanner and pre-review-gates.sh act on the distinction (#686): a project may
declare files under `stdout_is_output`, in the [pre_review] table of its
librarian.toml or in the deprecated `.claude/pre-review.yml`. That exempts the
PRINT family only — a declared file's breakpoints still fire.

Input:  argv[1] = file containing paths to scan (one per line)
Output: TSV to stdout: file<TAB>line<TAB>category<TAB>evidence<TAB>certainty

Exit codes:
  0 = success (zero or more findings)
  1 = usage error (missing argument), file list not found, or a librarian.toml
      that cannot be read. Nothing is scanned then
"""

from __future__ import annotations

import atexit
import os
import re
import shutil
import stat
import string
import subprocess
import sys
import tempfile
import tomllib
from fnmatch import fnmatch

CERTAINTY = "HIGH"
EVIDENCE_CAP = 80  # matches printf '%.80s' in patterns.sh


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


# Non-source files skipped wholesale (lock files before generic extensions) —
# mirrors the leading `case "$file"` skip arms in patterns.sh.
SKIP_GLOBS = (
    "*.lock",
    "*lock.json",
    "*go.sum",
    "*.md",
    "*.txt",
    "*.json",
    "*.yaml",
    "*.yml",
    "*.toml",
    "*.ini",
    "*.cfg",
    "*.conf",
)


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


def is_test_file(path: str) -> bool:
    """Return True if PATH is a test file by path/name convention. Mirrors the
    `>>> shared:is-test-file` block in patterns.sh exactly (segment-anchored so
    contest.py / latest.js are NOT matched, while tests/helper.py IS). PATH-only:
    content-colocated tests are not this function's concern.

    The name arms match on the BASENAME, which is the semantics the bash copies
    adopted in #568: a bash `case` glob's `*` crosses `/`, so their old
    `*/test_*.*` arm also matched a DIRECTORY named `test_helpers/`. This impl
    was already basename-anchored and so was already correct — the bash side
    moved to match it, not the reverse."""
    # Directory-segment arms: a `tests`/`test`/`__tests__`/`spec`/`__pycache__`
    # segment anywhere in the path (leading or after a slash).
    for seg in ("tests", "test", "__tests__", "spec", "__pycache__"):
        if path.startswith(seg + "/") or ("/" + seg + "/") in path:
            return True
    # Basename arms: test_*.*  and  *_test.* / *_spec.* / *.test.* / *.spec.*
    base = path.rsplit("/", 1)[-1]
    if fnmatch(base, "test_*.*"):
        return True
    for pat in ("*_test.*", "*_spec.*", "*.test.*", "*.spec.*"):
        if fnmatch(base, pat):
            return True
    return False


def emit(path: str, line_no: int, category: str, label: str, content: str) -> None:
    """Write one TSV finding row: '<label>: <first 80 chars of the code line>'."""
    evidence = label + ": " + truncate_chars(strip_eol_cr(content))
    sys.stdout.write(
        "\t".join((path, str(line_no), category, evidence, CERTAINTY)) + "\n"
    )


def _first_nonblank_after(lines: list[str], idx_1: int) -> str:
    """First non-blank line (any content) at or after 1-indexed idx_1, matching
    `sed -n 'N,$p' | grep -m1 -E '\\S' | head -1`. Empty string if none."""
    for ln in lines[idx_1 - 1 :]:
        if re.search(r"\S", ln):
            return ln
    return ""


# --- declared `stdout_is_output` support (#686) ------------------------------
#
# A project declares the files whose print()/console.log IS the program's output
# rather than a debug leftover (#680), in librarian.toml (#1388) or in
# .claude/pre-review.yml, which is deprecated. This is the PRIMARY runtime —
# patterns.sh exec's this file whenever a python3>=3.11 exists — so the behaviour
# has to live here, not only in the bash fallback.
#
# WHY SHELL OUT TO `git check-ignore` INSTEAD OF MATCHING IN PYTHON. The bash
# copy delegates matching to git, and tests/validate-python-ports.sh pins the two
# impls to byte-identical output. Reimplementing gitignore semantics here
# (`**`, negation, directory-only patterns, anchoring) would make parity a thing
# to maintain by hand, and any divergence is a silent wrong answer rather than an
# error. Using the same engine makes agreement structural. Precedent for the
# subprocess-to-git shape: check-docs-examples/patterns.py and
# check-docs-organization/patterns.py already do it.

_STDOUT_POLICY_LOADED = False
_PROJECT_ROOT = ""
_STDOUT_PATTERN_REPO = ""

# Wall-clock bound on every git call below. These are local, repo-metadata-only
# operations that finish in milliseconds, so a multi-second wait already means
# something is wrong — a credential prompt from a misconfigured remote, a
# blocking hook, a stalled filesystem. Without a bound the scan would hang with
# no diagnostic, and the check-ignore call runs once per scanned file, so the
# stall would be per-file. On timeout each caller takes the same path as an
# OSError: the scan continues with the exemption simply not applied, which is
# the pre-#686 behaviour rather than a wrong answer.
_GIT_TIMEOUT_S = 5


NO_CHECKOUT_NOTICE = (
    "patterns.py: git finds no checkout here, so librarian.toml is not read\n"
)
YAML_NOTICE = (
    "patterns.py: .claude/pre-review.yml is deprecated; move its settings to the"
    " [pre_review] table of librarian.toml\n"
)


class PolicyError(Exception):
    """librarian.toml cannot be used, so the declared files are unknown."""


def _read_toml_patterns(path: str) -> list[str] | None:
    """`stdout_is_output` of the [pre_review] table, or None when it is not set.

    The full loader is in the workflow plugin, which may not be installed. This
    reads the one key that this scanner needs and checks nothing else, so a key
    from a newer librarian does no harm. For this key it accepts what the loader
    accepts, except that it does not refuse invisible characters.
    """
    if not os.path.lexists(path):
        return None
    try:
        # A symlink to a device such as /dev/zero would never stop reading.
        if not stat.S_ISREG(os.stat(path).st_mode):
            raise PolicyError("cannot read it: not a regular file")
        with open(path, "rb") as fh:
            table = tomllib.load(fh).get("pre_review", {})
    except (OSError, ValueError, RecursionError) as exc:
        raise PolicyError(f"cannot read it: {_strip_control(str(exc))}") from exc
    if not isinstance(table, dict):
        raise PolicyError("pre_review must be a table")
    if "stdout_is_output" not in table:
        return None
    items = table["stdout_is_output"]
    if not isinstance(items, list) or not all(
        isinstance(item, str) and item and not re.search(r"[\x00-\x1f\x7f]", item)
        for item in items
    ):
        raise PolicyError(
            "pre_review.stdout_is_output must be an array of plain, non-empty strings"
        )
    return items


def _read_yaml_list(key: str, path: str) -> list[str]:
    """The values of top-level list `key` in a flat YAML scalar list.

    The Python twin of the bash `shared:yaml-list-parser` region. Deliberately
    NOT a YAML library: the format is a flat list of scalars, the bash copy
    parses it without one, and adding a dependency here would put the two impls
    on different parsers — the one thing parity cannot absorb.

    Trailing whitespace comes off unconditionally, whitespace inside quotes is
    kept: the #684 rule, mirrored so a config resolves the same either side.
    """
    try:
        raw = read_lines(path)
    except OSError:
        return []

    out: list[str] = []
    in_section = False
    for line in raw:
        if line.startswith(key + ":"):
            in_section = True
            continue
        # Any other line starting in column 0 with a letter/underscore is the
        # NEXT top-level key, which ends this section.
        #
        # ASCII-only, matching the bash glob `[a-zA-Z_]*` exactly. NOT
        # `str.isalpha()`, which is Unicode-aware: `café:` in column 0 would end
        # the section in Python and not in bash, so the two runtimes would read
        # the same config differently. Narrow, but the parity contract's whole
        # value is that neither impl gets to be slightly different — and a
        # divergence here is a silent wrong answer, not an error.
        #
        # `line[:1]` is guarded against "" first: the empty string is a substring
        # of every string, so `"" in string.ascii_letters` is TRUE and a BLANK
        # line would end the section. bash's glob does not match an empty line,
        # and a blank line inside a list is ordinary YAML.
        first = line[:1]
        if first and (first in string.ascii_letters or first == "_"):
            in_section = False
            continue
        if not in_section:
            continue

        item = line
        unindented = item.lstrip()
        if unindented.startswith("-"):
            item = unindented[1:].lstrip()

        # One layer of surrounding quotes, each side independent.
        if item.startswith('"'):
            item = item[1:]
        elif item.startswith("'"):
            item = item[1:]
        item = item.rstrip()
        if item.endswith('"'):
            item = item[:-1]
        elif item.endswith("'"):
            item = item[:-1]

        if item:
            out.append(item)
    return out


def _cleanup_stdout_policy() -> None:
    """Remove the throwaway match repo. Registered with atexit the moment the
    repo is created — the bash copy's 'one cleanup branch per mktemp' rule, whose
    absence is silent (a stray /tmp dir, no error, no wrong output)."""
    if _STDOUT_PATTERN_REPO:
        shutil.rmtree(_STDOUT_PATTERN_REPO, ignore_errors=True)


def _load_stdout_policy() -> None:
    """Read `stdout_is_output` into a throwaway git repo, once per process.

    Raises PolicyError when librarian.toml cannot be used.
    """
    global _STDOUT_POLICY_LOADED, _PROJECT_ROOT, _STDOUT_PATTERN_REPO
    if _STDOUT_POLICY_LOADED:
        return
    _STDOUT_POLICY_LOADED = True

    # The git subcommand and flags below are written as SPLIT string literals on
    # purpose. validate-scanner-category-parity.sh scrapes this file for
    # double-quoted lowercase-kebab literals and treats each as a declared
    # finding category; a hyphenated git flag matches that shape exactly and
    # would be reported as a phantom category present in the python impl and
    # missing from the bash one. Splitting the token keeps the flag out of the
    # scrape. Same workaround, same reason, as check-docs-examples/patterns.py.
    #
    # The gate reads raw text, so this comment must not spell those flags out
    # either — which is why they are described rather than quoted here.
    try:
        out = subprocess.run(
            ["git", "rev" + "-parse", "--show" + "-toplevel"],
            capture_output=True,
            text=True,
            timeout=_GIT_TIMEOUT_S,
        )
        checkout = out.stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        checkout = ""
    _PROJECT_ROOT = checkout or os.getcwd()

    config = os.path.join(_PROJECT_ROOT, ".claude", "pre-review.yml")
    has_yaml = os.path.isfile(config)
    if has_yaml:
        sys.stderr.write(YAML_NOTICE)
    toml = os.path.join(_PROJECT_ROOT, "librarian.toml")
    # The loader refuses this name too: its settings would silently do nothing.
    hidden = os.path.join(_PROJECT_ROOT, ".librarian.toml")
    if checkout and os.path.lexists(hidden):
        raise PolicyError(
            f"{_strip_control(hidden)}: is not read; rename it to librarian.toml"
        )
    patterns = None
    try:
        if checkout:
            patterns = _read_toml_patterns(toml)
        elif os.path.lexists(toml) or os.path.lexists(hidden):
            # As the loader: outside a repo there is no repo-level file.
            sys.stderr.write(NO_CHECKOUT_NOTICE)
    except PolicyError as exc:
        raise PolicyError(f"{_strip_control(toml)}: {exc}") from exc
    if patterns is None:
        patterns = _read_yaml_list("stdout_is_output", config) if has_yaml else []
    # No declaration -> no repo -> the predicate is false for every file, and
    # this scanner behaves exactly as it did before #686.
    if not patterns:
        return

    repo = tempfile.mkdtemp()
    try:
        subprocess.run(
            ["git", "init", "-q", repo],
            capture_output=True,
            text=True,
            check=False,
            timeout=_GIT_TIMEOUT_S,
        )
        with open(
            os.path.join(repo, ".git", "info", "exclude"), "w", encoding="utf-8"
        ) as fh:
            fh.write("\n".join(patterns) + "\n")
    except (OSError, subprocess.TimeoutExpired):
        # Remove the dir before returning: the atexit hook is registered below,
        # so on this path nothing else would ever clean it up.
        shutil.rmtree(repo, ignore_errors=True)
        return

    _STDOUT_PATTERN_REPO = repo
    atexit.register(_cleanup_stdout_policy)


def _matches_declared_stdout(path: str) -> bool:
    """True when the project declared `path` under `stdout_is_output`.

    Always False when nothing was declared, so a repo with no config keeps the
    pre-#686 behaviour exactly.
    """
    _load_stdout_policy()
    if not _STDOUT_PATTERN_REPO:
        return False

    relpath = path
    if _PROJECT_ROOT and _PROJECT_ROOT != ".":
        prefix = _PROJECT_ROOT + os.sep
        if relpath.startswith(prefix):
            relpath = relpath[len(prefix) :]
    relpath = relpath.lstrip("/")

    try:
        res = subprocess.run(
            [
                "git",
                "-C",
                _STDOUT_PATTERN_REPO,
                "check" + "-ignore",
                "-q",
                "--no" + "-index",
                relpath,
            ],
            capture_output=True,
            text=True,
            timeout=_GIT_TIMEOUT_S,
        )
    except (OSError, subprocess.TimeoutExpired):
        # False, not True: a call that could not answer must not grant an
        # exemption. Failing closed keeps a hung git from silently deleting
        # findings — it costs a false positive, never a false negative.
        return False
    return res.returncode == 0


def _scan_debug_print(path: str, idx: int, line: str, ext: str) -> None:
    """Emit debug-statement rows for the stdout-writing family.

    Mirrors the `>>> shared:debug-print-scan` bash region. These are what a CLI
    legitimately uses to produce its output, which is why a project may exempt
    them via `stdout_is_output` (#680/#686). The caller applies that exemption
    per FILE — see scan_file; this function itself is unconditional.

    No scanner-pattern-literal skip, matching the bash copies after #604: every
    pattern is `^\\s*`-anchored, so a scanner's own literal — always nested
    inside an indented grep call — can never match line-start. The old guard
    suppressed nothing real (measured: 0 rows) and silently dropped genuine
    debug statements whose ARGUMENT looked like a regex, e.g.
    `print(re.search(r"\\d+", data))`. Keep new patterns anchored.
    """
    if ext == "py":
        if re.search(r"^\s*print\(", line) and not re.search(
            r"(logging|logger|log\.)", line
        ):
            emit(path, idx, "debug-statement", "Debug print statement", line)
    elif ext in ("js", "ts", "jsx", "tsx", "mjs", "cjs"):
        if re.search(r"^\s*console\.(log|debug|warn|info|trace)\(", line):
            emit(path, idx, "debug-statement", "Console debug statement", line)
    elif ext == "go":
        if re.search(r"^\s*fmt\.Print(ln|f)?\(", line):
            emit(path, idx, "debug-statement", "Debug print statement", line)
    elif ext in ("java", "kt"):
        if re.search(r"^\s*System\.(out|err)\.print(ln)?\(", line):
            emit(path, idx, "debug-statement", "Debug print statement", line)
    elif ext == "rs":
        # Rust writes to stdout/stderr with the print!/println!/eprintln! macro
        # family (#838). The `!` is part of the macro name, so it anchors the
        # match without a word boundary.
        if re.search(r"^\s*e?print(ln)?!\s*\(", line):
            emit(path, idx, "debug-statement", "Debug print statement", line)
    elif ext == "swift":
        # Swift writes to stdout with print() and debugPrint() (#839). Both are
        # the stdout family, so both are exemptible via `stdout_is_output` — a
        # Swift CLI's print() IS its output, exactly as Python's is.
        #
        # `debugPrint` is listed FIRST in the alternation and the whole group is
        # closed with `\(`: `print` is a proper prefix of neither, but writing
        # `print|debugPrint` would still match the `Print(` tail of a
        # `debugPrint(` line at a DIFFERENT offset were the anchor ever relaxed.
        # Ordering longest-first keeps the arm correct under that edit.
        if re.search(r"^\s*(debugPrint|print)\s*\(", line):
            emit(path, idx, "debug-statement", "Debug print statement", line)


def _scan_debugger(path: str, idx: int, line: str, ext: str) -> None:
    """Emit debug-statement rows for the breakpoint family.

    Mirrors the `>>> shared:debugger-scan` bash region. NEVER exempted by any
    declaration: a breakpoint is never a program's output, so exempting one
    would be a real false negative (#680 AC3). Same anchoring rule as
    _scan_debug_print.
    """
    if ext == "py":
        if re.search(r"^\s*(breakpoint\(\)|import pdb|pdb\.set_trace)", line):
            emit(path, idx, "debug-statement", "Debugger statement", line)
    elif ext in ("js", "ts", "jsx", "tsx", "mjs", "cjs"):
        if re.search(r"^\s*debugger\s*;?\s*$", line):
            emit(path, idx, "debug-statement", "Debugger keyword", line)
    elif ext == "rb":
        if re.search(r"^\s*(binding\.pry|binding\.irb|byebug)\b", line):
            emit(path, idx, "debug-statement", "Ruby debugger", line)
    elif ext == "rs":
        # Rust's dbg! macro is a debugging aid, never program output — so it
        # belongs in this never-exempted family rather than the print one
        # (#680 AC3, #838).
        if re.search(r"^\s*dbg!\s*\(", line):
            emit(path, idx, "debug-statement", "Rust debug macro", line)


def scan_file(path: str, lines: list[str]) -> None:
    ext = path.rsplit(".", 1)[-1].lower() if "." in path else ""
    test_file = is_test_file(path)
    # Resolved ONCE PER FILE, not per line (#686). The declaration is a property
    # of the file, and the predicate shells out to `git check-ignore` — evaluating
    # it inside the loop below would spawn one subprocess per line of every file
    # scanned. Hoisted here alongside test_file, which is per-file for the same
    # reason.
    stdout_declared = not test_file and _matches_declared_stdout(path)

    for idx, line in enumerate(lines, start=1):
        # --- Category: tech-debt-marker (all source files) ---
        if re.search(r"\b(TODO|FIXME|HACK|XXX|WORKAROUND)\b", line, re.IGNORECASE):
            emit(path, idx, "tech-debt-marker", "Tech debt marker", line)

        # --- Category: debug-statement (non-test files only) ---
        # Split into the same two families as the bash regions (#680); see the
        # module docstring. Called in this order — prints then debuggers — to
        # match the bash arms' emission order within a language.
        #
        # The print family is skipped for a declared file; the debugger family
        # is NOT (#680 AC3). Two separate statements, mirroring the bash
        # dispatcher: there is no control path on which the declaration reaches
        # the debugger call, which is the property AC3 asks for.
        if not test_file:
            if not stdout_declared:
                _scan_debug_print(path, idx, line, ext)
            _scan_debugger(path, idx, line, ext)

        # --- Category: empty-handler (all files) ---
        if ext == "py":
            if re.search(r"^\s*except", line):
                nxt = _first_nonblank_after(lines, idx + 1)
                if re.search(r"^\s*pass\s*$", nxt):
                    emit(path, idx, "empty-handler", "Empty except block (pass)", line)
        elif ext in ("js", "ts", "jsx", "tsx", "mjs", "cjs"):
            if re.search(r"catch\s*\([^)]*\)\s*\{\s*\}", line):
                emit(path, idx, "empty-handler", "Empty catch block", line)
        elif ext in ("java", "kt"):
            if re.search(r"catch\s*\([^)]*\)\s*\{\s*\}", line):
                emit(path, idx, "empty-handler", "Empty catch block", line)
        elif ext == "rb":
            if re.search(r"^\s*rescue\b", line):
                nxt = _first_nonblank_after(lines, idx + 1)
                if re.search(r"^\s*(end|rescue)\s*$", nxt):
                    emit(path, idx, "empty-handler", "Empty rescue block", line)
        elif ext == "go":
            if re.search(r"if err != nil\s*\{\s*\}", line):
                emit(path, idx, "empty-handler", "Swallowed error", line)
        elif ext == "rs":
            # An empty `Err(_) => {}` match arm: caught the error, did nothing.
            # `Err(_) => ()` is the same swallow with a unit body.
            if re.search(r"Err\s*\(\s*_\s*\)\s*=>\s*(\{\s*\}|\(\s*\))", line):
                emit(path, idx, "empty-handler", "Empty Err match arm", line)
            # NOT IMPLEMENTED, deliberately: `let _ = fallible();`.
            #
            # The issue (#838) names it as a Rust swallow idiom, and it can be
            # one — but this scanner emits at CERTAINTY = HIGH with a declared
            # confidence >= 0.9 (contract.md), and `let _ =` does not come close
            # to earning that. Measured over the Rust available on this machine:
            # 723 `let _ =` lines against 2 empty `Err(_)` arms, and the sampled
            # `let _ =` lines are overwhelmingly DELIBERATE — `write!` into a
            # String (infallible by construction), `let _ = runner;` to extend an
            # RAII guard's lifetime, `let _ = path;` to silence an unused
            # parameter. Shipping it here would add ~721 HIGH-certainty false
            # positives to make 2 true ones reachable.
            #
            # It is a real signal at a LOWER tier — the shape check-lifecycle
            # emits at MEDIUM for the LLM pass-2 to confirm — but this scanner
            # has no per-detector certainty, so the honest options were "wrong
            # tier" or "not yet". Revisit if check-code-health gains one.
        elif ext == "swift":
            # Swift's `catch` takes NO parenthesized parameter, so the js/java
            # arm above (`catch\s*\([^)]*\)\s*\{\s*\}`) CANNOT match it — this
            # needs its own arm rather than a widened one (#839). That mismatch
            # is why a Swift `catch { }` emitted nothing at all, the motivating
            # false negative of #622.
            #
            # Three catch forms, all of which swallow when the body is empty:
            #
            #   catch { }               the bare form — binds the implicit `error`
            #   catch let e { }         an explicit binding
            #   catch is FooError { }   a typed pattern
            #
            # The optional `[^{}]*` between `catch` and the brace covers the
            # binding/pattern forms. It excludes BOTH brace characters so the
            # match cannot run past the opening brace of a non-empty handler and
            # find some later `{}` on the same line — without that exclusion
            # `catch { log() }` followed by an empty closure would false-fire.
            if re.search(r"\bcatch\b[^{}]*\{\s*\}", line):
                emit(path, idx, "empty-handler", "Empty catch block", line)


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

    # Before the first row: an unusable policy must stop the scan, not end it early.
    try:
        if paths:
            _load_stdout_policy()
    except PolicyError as exc:
        sys.stderr.write(f"Error: patterns.py: {exc}\n  Nothing was scanned.\n")
        return 1

    for path in paths:
        if not path:
            continue
        try:
            lines = read_lines(path)
        except OSError:
            continue
        if any(fnmatch(path, g) for g in SKIP_GLOBS):
            continue
        scan_file(path, lines)

    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
