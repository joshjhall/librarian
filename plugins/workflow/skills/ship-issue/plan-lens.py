#!/usr/bin/env python3
"""next-issue — plan-lens sizing pre-scan (Python primary implementation).

THE THIRD LENS (issue #756). File-size discipline had two lenses, both reactive:

    lens    | question                      | growth signal
    --------|-------------------------------|--------------------
    audit   | is this file too long?        | none
    review  | did this diff make it worse?  | git diff --numstat
    plan    | will this plan make it worse? | PLANNER ESTIMATE   <- this file

The audit lens (check-decomposition) sweeps a whole repo and produces a backlog
nobody works through. The review lens (ship-issue/sizing.{py,sh}) runs per-PR and
fires only once the work already exists, when reworking means unpicking a
finished implementation. Neither runs during PLANNING, which is the one moment a
decomposition is cheap.

WHY THIS CANNOT BE A THRESHOLD TWEAK ON THE REVIEW LENS. Both existing lenses
return early for a file UNDER its threshold, so the case that matters most here
produces no row at all today: a file at 640 lines against a 700 budget is silent,
and it is exactly the file a planner needs warned about when the plan will add
200 lines to it. Answering "will this plan make it worse?" requires projecting
`current + estimate` against the budget — an arithmetic neither lens performs.

THE ESTIMATE IS THE WEAK INPUT, deliberately. It is a planner's guess made before
implementation and will sometimes be wrong. That is acceptable because the output
is advisory — it expands a plan a human still approves — and it is the reason
this lens must never become blocking.

THE LOC ENGINE IS NOT RE-DERIVED. This scanner shells out to
`sizing.{py,sh} --measure`, which emits the 13-field metrics record computed by
the SAME code the review lens uses (and which is itself pinned byte-for-byte
against check-decomposition through the `# >>> shared:loc-*` sentinel regions).
A fourth hand-copy of the counting rules is precisely what #663 was filed to
kill, and a sentinel region cannot pin text in a file it does not cover — it
could not have stopped this scanner from counting production LOC its own way.
So measure mode is a SEAM: sizing owns "how big is it and by which budget", this
file owns only the projection on top.

Input:  argv[1] = file containing paths to scan (one per line)
        argv[2] = OPTIONAL estimate sidecar: `added<TAB>path` rows, the planner's
                  per-file estimate of lines this plan will add. Deliberately
                  the same shape numstat uses (count first, path last) so the
                  rename-aware parser is reused rather than re-derived.
                  ABSENT => no growth signal, so already-over files are reported
                  LOW/informational and NO headroom row is emitted (there is
                  nothing to project).
Output: TSV to stdout: file<TAB>line<TAB>category<TAB>evidence<TAB>certainty

The 5-column contract is NOT widened — it is the language boundary every check-*
skill and all three parity gates depend on.

Exit codes:
  0 = success (zero or more findings)
  1 = usage error (missing argument), file list not found, or a file list of the
      wrong shape (a diff, or a line carrying a tab)
  2 = required runtime absent, or the sizing engine failed or returned a record
      that does not parse (fail loud — never a silent "no findings")
"""

from __future__ import annotations

import io
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))

# Headroom band. A file is a headroom candidate when it is UNDER its budget today
# but the planner's estimate would carry it over. PLAN_HEADROOM_MIN_ESTIMATE is
# the floor below which a projection is not worth acting on: without it, a file
# one line under budget would fire on a 1-line estimate, which is noise and gets
# the lens turned off. Mirrors thresholds.yml § plan_size_thresholds.
DEFAULT_MIN_ESTIMATE = 25


def _int_env(name: str, default: int) -> int:
    """Read an integer threshold from the environment, falling back to DEFAULT.

    Parses like _int_env in loc_engine.py, except that a negative also falls back.
    """
    val = os.environ.get(name, "")
    try:
        parsed = int(val)
    except ValueError:
        return default
    # A NEGATIVE threshold is nonsense and must not silently invert the gate: a
    # floor below zero would make every estimate clear it. plan-lens.sh falls back
    # the same way.
    return parsed if parsed >= 0 else default


def emit(path: str, line_no: int, category: str, evidence: str, certainty: str) -> None:
    """Write one TSV finding row."""
    sys.stdout.write(
        "\t".join((path, str(line_no), category, evidence, certainty)) + "\n"
    )


def unpaired_brace(text: str, brace: str, partner: str) -> int:
    """Index of the first `brace` with no `partner` before it, or -1."""
    depth = 0
    for i, char in enumerate(text):
        if char == partner:
            depth += 1
        elif char == brace:
            if depth == 0:
                return i
            depth -= 1
    return -1


def sidecar_path(field: str) -> str:
    """The POST-rename path from a sidecar path field.

    Reused verbatim from sizing.py's numstat_path() rationale: git prints a
    rename as `old.py => new.py` or `a/{x => y}/f.py`, neither of which matches
    the plain path in the caller's file list. Left unresolved the lookup misses,
    the estimate silently reads 0, and the file can never be reported — the one
    case the lens most wants to see.

    The plan lens's own sidecar is hand-written by a planner and will rarely
    carry a rename, but accepting the same shape means a caller can feed a real
    numstat file (e.g. estimates derived from a prior branch) without surprise.
    """
    arrow = " => "
    if arrow not in field:
        return field
    # The rename's own braces are the pair its arrow splits, so each is unpaired
    # on its side. A filename may hold balanced ones (`a/{x{1}.py => y.py}`), and
    # a directory may hold an arrow (`x => y/{a.py => b.py}`), so every arrow is
    # tried. A name holding a lone brace is ambiguous in git's output and is not
    # resolved.
    at = field.find(arrow)
    while at != -1:
        before, after = field[:at], field[at + len(arrow) :]
        from_end = unpaired_brace(before[::-1], "{", "}")
        end = unpaired_brace(after, "}", "{")
        if from_end != -1 and end != -1:
            start = len(before) - 1 - from_end
            return (before[:start] + after[:end].strip() + after[end + 1 :]).replace(
                "//", "/"
            )
        at = field.find(arrow, at + 1)
    return field.split(arrow, 1)[1].strip()


def read_estimates(path: str) -> dict[str, int]:
    """Per-file estimated added lines from the sidecar.

    Accepts both the 2-column plan shape (`added<TAB>path`) and the 3-column
    numstat shape (`added<TAB>deleted<TAB>path`), keying off field count, so a
    caller may hand this a real `git diff --numstat` file unchanged.

    A missing/unreadable sidecar yields {} — which the caller treats as 'no
    growth signal', NOT as 'no growth'. The distinction is the whole disposition
    table below.
    """
    counts: dict[str, int] = {}
    try:
        # Same line rule as the file list, in main().
        with open(path, encoding="utf-8", errors="replace", newline="\n") as fh:
            for row in fh:
                parts = row.removesuffix("\n").removesuffix("\r").split("\t")
                if len(parts) < 2:
                    continue
                added, name = parts[0], parts[-1]
                try:
                    value = int(added)
                except ValueError:
                    continue
                # NON-NEGATIVE ONLY, matching awk's /^[0-9]+$/ guard in the bash
                # twin and in sizing.sh's added_for(). Python's int() happily
                # parses "-5", awk's regex does not — so a sidecar of only
                # negative rows made have_estimate TRUE here and FALSE there,
                # and the same input produced two different evidence strings
                # ("this plan does not add to it" vs "no plan estimate
                # supplied"). That is a TSV-contract violation, the one thing a
                # port may never do. An estimate is a count of lines a plan will
                # ADD; a negative is malformed input, not a shrink signal, and
                # numstat never emits one.
                if value < 0:
                    continue
                counts[sidecar_path(name)] = value
    except OSError:
        return {}
    return counts


# The metrics record's width, and the columns scan_record() reads as integers:
# total, production and units, then the four budgets. Mirrored in the bash fallback.
RECORD_FIELDS = 13
_COUNT_COLUMNS = (1, 2, 3)
_BUDGET_COLUMNS = (7, 8, 9, 10)


def record_is_valid(fields: list[str]) -> bool:
    """Whether FIELDS is a metrics record scan_record() can read.

    The width is EXACT: an extra field means a tab got into one of the others and
    every later column has shifted. isascii() because isdigit() alone accepts
    digits the bash twin's [0-9] does not. A budget may be negative: the engine
    passes an override such as REVIEW_LOC_WARN=-1 through as given.
    """
    if len(fields) != RECORD_FIELDS:
        return False
    numbers = [fields[i] for i in _COUNT_COLUMNS]
    numbers += [fields[i].removeprefix("-") for i in _BUDGET_COLUMNS]
    return all(n.isascii() and n.isdigit() for n in numbers)


def measure_all(file_list: str) -> list[list[str]]:
    """The 13-field metrics record per file, from sizing's measure mode.

    FAIL LOUD (exit 2) rather than returning nothing when the engine cannot be
    reached: a scanner with no runtime must never report 'no findings', because
    a clean empty report is indistinguishable from 'everything is fine' and lets
    the gate sit inert unnoticed (the #538/#571 sentinel discipline). The
    PLANNER's tolerance for that failure is a separate matter — it catches this
    exit and proceeds with a note (#756 AC12) — but the scanner itself refuses.
    """
    engine_py = os.path.join(HERE, "sizing.py")
    engine_sh = os.path.join(HERE, "sizing.sh")
    if os.path.isfile(engine_py):
        cmd = [sys.executable, "-I", engine_py, "--measure", file_list]
    elif os.path.isfile(engine_sh):
        cmd = ["bash", engine_sh, "--measure", file_list]
    else:
        sys.stderr.write(
            "Error: plan-lens requires the sibling sizing.{py,sh} LOC engine; "
            "found neither.\n"
            "  This scanner refuses to report 'no findings' when it cannot scan.\n"
        )
        raise SystemExit(2)

    try:
        raw = subprocess.run(cmd, capture_output=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError) as exc:
        sys.stderr.write(f"Error: plan-lens could not run the sizing engine: {exc}\n")
        raise SystemExit(2) from exc

    # Not text=True: that turns a CR held by a path into a line break.
    out = io.TextIOWrapper(io.BytesIO(raw), newline="\n").read()

    # Every record is checked before main() emits a single row, so a bad one never
    # leaves a partial report behind it.
    rows = []
    for line in out.split("\n"):
        if not line:
            continue
        fields = line.split("\t")
        if not record_is_valid(fields):
            sys.stderr.write(
                "Error: plan-lens: the sizing engine returned a record that does "
                "not parse:\n"
                f"  Offending record: {_strip_control(line)}\n"
                f"  Expected {RECORD_FIELDS} tab-separated fields with numeric "
                "counts. Nothing was sized.\n"
            )
            raise SystemExit(2)
        rows.append(fields)
    return rows


def scan_record(fields: list[str], estimate: int, have_estimate: bool) -> None:
    """Emit plan-lens rows for one candidate file.

    THE DISPOSITION TABLE — and note it is NOT the review lens's:

      under budget, projection crosses    -> size-headroom, MEDIUM/HIGH  (AC2)
      already over budget                 -> file-length/bloat, MEDIUM   (AC3)
      already over, no estimate supplied  -> same category, LOW          (AC4)
      under budget, projection stays under-> nothing

    AC3 reports an already-over file REGARDLESS of estimate, which is the
    deliberate difference from the review lens. There, a one-line touch to a
    pre-existing oversized file is explicitly not the author's debt. Here the
    planner is about to open the file anyway, and that is the cheapest moment the
    split will ever have — so it is raised, with evidence that distinguishes it
    from a projected crossing.
    """
    (
        path,
        s_total,
        s_production,
        s_units,
        _comment_pct,
        _generated,
        lang,
        s_warn,
        s_high,
        s_bwarn,
        s_bhigh,
        b_type,
        b_cat,
    ) = fields

    total = int(s_total)
    production = int(s_production)
    units = int(s_units)
    b_warn = int(s_bwarn)

    # Classified prose is measured on TOTAL lines by its own per-type budget;
    # everything else on production LOC by the code thresholds. The choice is
    # made in sizing's shared bloat-spec region, not re-derived here — what a
    # file IS is a fact about its path and must not fork (#724).
    if b_warn > 0:
        current, warn, high = total, b_warn, int(s_bhigh)
        category, label, unit = b_cat, b_type, "lines"
    else:
        current, warn, high = production, int(s_warn), int(s_high)
        category = "file-length"
        label = lang if lang else "this file"
        unit = "production LOC"

    min_estimate = _int_env("PLAN_HEADROOM_MIN_ESTIMATE", DEFAULT_MIN_ESTIMATE)

    # ---- a planned NEW file (#1279) ----------------------------------------
    # sizing's measure mode reports a missing path as a zero-line record, so the
    # estimate IS the projection. Silence here used to mean "skipped", which
    # reads exactly like "under budget" -- the #538/#571 inert-gate shape, on the
    # file a decomposition plan is most likely to create. Under budget stays
    # silent (that one genuinely is fine); NO estimate says so on stderr, because
    # an unsized file must never read as a clean one.
    if not os.path.exists(path):
        if estimate <= 0:
            # Flush first: stdout is block-buffered under a pipe, and without it
            # the note jumps ahead of earlier rows -- the bash twin emits in
            # record order, and parity compares the interleaved stream.
            sys.stdout.flush()
            sys.stderr.write(
                f"Note: plan-lens: {_strip_control(path)} does not exist and has "
                f"no estimate -- not sized\n"
            )
            return
        if estimate < min_estimate or estimate <= warn:
            return
        band = "high" if estimate > high else "warning"
        limit = high if estimate > high else warn
        certainty = "HIGH" if estimate > high else "MEDIUM"
        evidence = (
            f"new file ({label}): this plan adds ~{estimate} {unit}, over the "
            f"{limit} {band} budget. Split it before creating it — plan it as "
            f"several files"
        )
        emit(path, 1, "size-headroom", evidence, certainty)
        return

    # ---- already over budget today (AC3) -----------------------------------
    if current > warn:
        band = "high" if current > high else "warning"
        limit = high if current > high else warn
        if have_estimate and estimate > 0:
            certainty = "HIGH" if current > high else "MEDIUM"
            evidence = (
                f"{label} is already over its {band} budget: {current} {unit} "
                f"(>{limit}); this plan adds ~{estimate} more. Decompose before "
                f"implementing — the seam is cheapest now, while the file is "
                f"already open"
            )
        elif have_estimate:
            # A sidecar EXISTS but names no growth for this file. Distinct from
            # the no-sidecar case below and must not borrow its wording: saying
            # "no estimate supplied" here would be false, and would hide that
            # the planner did size this file and expects it not to grow.
            certainty = "LOW"
            evidence = (
                f"{label} is already over its {band} budget: {current} {unit} "
                f"(>{limit}); this plan does not add to it — informational only"
            )
        else:
            certainty = "LOW"
            evidence = (
                f"{label} is already over its {band} budget: {current} {unit} "
                f"(>{limit}); no plan estimate supplied — informational only"
            )
        emit(path, 1, category, evidence, certainty)
        return

    # ---- headroom: under budget, but the plan would cross it (AC2) ---------
    # THE ROW NEITHER OTHER LENS CAN PRODUCE. Both return early above their
    # threshold check; this arm exists precisely for the file they skip.
    if not have_estimate or estimate < min_estimate:
        return

    projected = current + estimate
    if projected <= warn:
        return

    band = "high" if projected > high else "warning"
    limit = high if projected > high else warn
    certainty = "HIGH" if projected > high else "MEDIUM"
    headroom = warn - current
    evidence = (
        f"{label} has {headroom} {unit} of headroom ({current}/{warn}); this "
        f"plan adds ~{estimate}, projecting {projected} — over the {limit} "
        f"{band} budget. Fold the decomposition into the plan before adding to "
        f"this file ({units} top-level units)"
    )
    emit(path, 1, "size-headroom", evidence, certainty)


# --- input-shape guard (#816) -----------------------------------------------
# Mirrors assert_file_list_shape() in the bash fallback. Same checks, same
# severities, same messages -- the two runtimes must agree on WHEN they fail or
# their exit codes diverge under tests/validate-python-ports.sh parity. Both
# write to stderr ONLY, so the stdout TSV that parity compares is untouched.
#
# Why the diff and nothing-resolves checks differ in severity: a diff is an
# unambiguous wrong shape and its silent-zero scan is exactly the #816 defect, so
# it is fatal. A list whose
# paths do not resolve may be legitimate (a diff that only deletes files), and
# an EMPTY list must stay silent -- tests/validate-prescans.sh pins that for
# every pre-scan -- so that one warns and lets the scan proceed.
#
# A TAB is fatal too (#1639), and only here: this scanner re-reads its paths out
# of a TSV record, where a tab in the path shifts every later column.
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


def assert_file_list_shape(
    paths: list[str], list_path: str, tool: str, planned: dict[str, int] | None = None
) -> int:
    """Return 1 on a diff or a tab-carrying line (caller must exit), else 0.

    Warns on stderr when nothing in a non-empty list resolves. A path with a
    positive estimate in PLANNED resolves too: it is a planned new file, sized
    from that estimate.
    """
    total = 0
    resolved = 0
    for line_no, line in enumerate(paths, start=1):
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
        if "\t" in line:
            sys.stderr.write(
                f"Error: {tool}: line {line_no} of {list_path} contains a tab\n"
                f"  Offending line: {_strip_control(line)}\n"
                "  Expected one path per line, with no other columns -- did you "
                "pass a TSV?\n"
                "  Per-file estimates go in the second argument, as "
                "added<TAB>path rows.\n"
            )
            return 1
        if os.path.exists(line) or (planned or {}).get(line, 0) > 0:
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
    if len(argv) < 2:
        sys.stderr.write("Usage: plan-lens.py <file-list> [estimate-sidecar]\n")
        return 1
    file_list = argv[1]
    if not os.path.isfile(file_list):
        sys.stderr.write(f"Error: file list not found: {file_list}\n")
        return 1

    # Estimates are read BEFORE the shape guard: a planned new file named in the
    # sidecar is sized from its estimate (#1279), so it counts as resolved.
    estimates = read_estimates(argv[2]) if len(argv) > 2 else {}

    # LF only, as bash reads it: "" would still split on a lone CR. A CR
    # before the LF is part of the line ending (#1809).
    with open(file_list, encoding="utf-8", errors="replace", newline="\n") as _fh:
        _paths = [ln.removesuffix("\n").removesuffix("\r") for ln in _fh]
    if assert_file_list_shape(
        _paths, file_list, os.path.basename(__file__), planned=estimates
    ):
        return 1

    have_estimate = bool(estimates)

    for fields in measure_all(file_list):
        scan_record(fields, estimates.get(fields[0], 0), have_estimate)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
