"""Unit tests for ship-issue's sizing.py (#1411).

sizing.sh keeps a bash body for hosts without Python 3.11, so
tests/validate-sizing-scanner.sh stays the parity contract between the two. These
cases cover the Python functions one at a time. The LOC engine and the prose spec
have their own modules, test_loc_engine.py and test_prose_spec.py.
"""

from __future__ import annotations

import os

import pytest
from conftest import load_tool

sizing = load_tool("plugins/workflow/skills/ship-issue/sizing.py")

NO_SEAM = "no low-coupling seam found — units are mutually referential"
COHESIVE = "single cohesive unit — no internal seam to cut"


@pytest.fixture(autouse=True)
def default_environment(monkeypatch):
    """Drop every knob a caller's shell could carry into the scanner."""
    prefixes = (
        "REVIEW_",
        "MEMORY_",
        "AGENT_",
        "SKILL_",
        "DOC_",
        "CLAUDE_MD_",
        "COMPANION_",
    )
    for name in list(os.environ):
        if name.startswith(prefixes):
            monkeypatch.delenv(name)


def py_defs(count: int) -> list[str]:
    """COUNT two-line functions, so 2 * COUNT production lines."""
    return [line for i in range(count) for line in (f"def u{i}():", f"    return {i}")]


def prose(count: int) -> list[str]:
    return [f"Prose line {i}." for i in range(count)]


def bundle(sections: int, per: int) -> list[str]:
    lines = ["# Title"]
    for i in range(sections):
        lines += [f"## Topic {i}", *prose(per)]
    return lines


@pytest.fixture
def scan(capsys):
    """Run scan_file and return its rows split into columns."""

    def call(path, lines, added=0, have_growth=True):
        sizing.scan_file(path, lines, added, have_growth)
        rows = [r.split("\t") for r in capsys.readouterr().out.splitlines()]
        assert all(len(r) == 5 and r[:2] == [path, "1"] for r in rows)
        return [tuple(r[2:]) for r in rows]

    return call


@pytest.fixture
def write(tmp_path):
    """Write lines to a file under tmp_path and return its path as a string."""

    def call(name, *lines) -> str:
        path = tmp_path / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("".join(f"{line}\n" for line in lines), encoding="utf-8")
        return str(path)

    return call


# --- read_lines (#980) ---------------------------------------------------------


@pytest.mark.parametrize(
    ("data", "expected"),
    [
        (b"", []),
        (b"a\nb\n", ["a", "b"]),
        (b"a\nb", ["a", "b"]),
        (b"a\n\n", ["a", ""]),
        (b"a\r\nb\n", ["a\r", "b"]),
        (b"a\rb\n", ["a\rb"]),
        (b"a\x0bb\x0cc\n", ["a\x0bb\x0cc"]),
        ("a\u2028b\n".encode(), ["a\u2028b"]),
        (b"\xff\n", ["\ufffd"]),
    ],
    ids=[
        "empty",
        "final-newline",
        "no-final-newline",
        "trailing-blank",
        "crlf",
        "lone-cr",
        "vt-ff",
        "line-separator",
        "not-utf8",
    ],
)
def test_read_lines(tmp_path, data, expected):
    path = tmp_path / "f"
    path.write_bytes(data)
    assert sizing.read_lines(str(path)) == expected


# --- thresholds_for ------------------------------------------------------------


@pytest.mark.parametrize(
    ("lang", "expected"),
    [
        ("sh", (700, 1000)),
        ("md", (700, 1000)),
        ("rs", (400, 700)),
        ("go", (400, 700)),
        ("swift", (400, 700)),
        ("py", (500, 800)),
        ("", (500, 800)),
    ],
)
def test_default_thresholds(lang, expected):
    assert sizing.thresholds_for(lang) == expected


def test_generic_override_leaves_a_listed_language_alone(monkeypatch):
    monkeypatch.setenv("REVIEW_LOC_WARN", "10")
    monkeypatch.setenv("REVIEW_LOC_HIGH", "20")
    assert sizing.thresholds_for("py") == (10, 20)
    assert sizing.thresholds_for("rs") == (400, 700)


@pytest.mark.parametrize("lang", ["sh", "md", "rs", "go", "swift"])
def test_each_language_reads_its_own_override(monkeypatch, lang):
    monkeypatch.setenv(f"REVIEW_LOC_WARN_{lang.upper()}", "10")
    monkeypatch.setenv(f"REVIEW_LOC_HIGH_{lang.upper()}", "20")
    assert sizing.thresholds_for(lang) == (10, 20)
    assert sizing.thresholds_for("py") == (500, 800)


# --- decline_reason ------------------------------------------------------------


@pytest.mark.parametrize(
    ("path", "lines", "units", "comment_pct", "expected"),
    [
        # Every later reason also applies here, so these pin the ORDER.
        ("a.d.ts", ["// @generated"], 1, 90, "type declaration file"),
        ("a.py", ["# @generated"], 1, 90, "generated file"),
        ("a.py", ["x"], 1, 90, "single cohesive unit"),
        ("a.py", ["x"], 2, 0, "single cohesive unit"),
        ("a.py", ["x"], 3, 50, "majority prose/comment"),
        ("a.py", ["x"], 3, 49, NO_SEAM),
        ("a.py", ["x"] * 19 + ["DO NOT EDIT"], 3, 0, "generated file"),
        ("a.py", ["x"] * 20 + ["DO NOT EDIT"], 3, 0, NO_SEAM),
    ],
    ids=[
        "declaration-first",
        "generated-second",
        "cohesive-third",
        "two-units",
        "half-comment",
        "under-half-comment",
        "marker-on-line-20",
        "marker-on-line-21",
    ],
)
def test_decline_reason(path, lines, units, comment_pct, expected):
    measured = {"units": units, "comment_pct": comment_pct}
    assert sizing.decline_reason(path, lines, measured).startswith(expected)


@pytest.mark.parametrize(
    "marker",
    [
        "@generated",
        "Code generated by protoc.",
        "do not edit",
        "AutoGenerated",
        "auto-generated",
    ],
)
def test_generated_markers(marker):
    measured = {"units": 9, "comment_pct": 0}
    reason = sizing.decline_reason("a.py", [f"# {marker}"], measured)
    assert reason.startswith("generated file")


@pytest.mark.parametrize(("limit", "expected"), [("5", COHESIVE), ("4", NO_SEAM)])
def test_cohesive_limit_is_configurable(monkeypatch, limit, expected):
    monkeypatch.setenv("REVIEW_COHESIVE_MAX_UNITS", limit)
    measured = {"units": 5, "comment_pct": 0}
    assert sizing.decline_reason("a.py", [], measured) == expected


# --- the numstat sidecar -------------------------------------------------------


@pytest.mark.parametrize(
    ("field", "expected"),
    [
        ("a/b.py", "a/b.py"),
        ("a/{b}.py", "a/{b}.py"),
        ("old.py => new.py", "new.py"),
        ("a/{x => y}/f.py", "a/y/f.py"),
        ("a/{x => }/f.py", "a/f.py"),
        ("a/{ => y}/f.py", "a/y/f.py"),
        ("{x => y}/f.py", "y/f.py"),
        ("a/{x => y", "y"),
        ("a{b}.py => c.py", "c.py"),
        ("a{b}.py => c{d}.py", "c{d}.py"),
        ("a.py => {b}.py", "{b}.py"),
        ("a{b}/{x => y}/f.py", "a{b}/y/f.py"),
        ("a/{x{1}.py => y.py}", "a/y.py"),
        ("a/{z.py => w{2}.py}", "a/w{2}.py"),
        ("{d}/g.py => h/{i}", "h/{i}"),
        ("{e}.py => {j}.py", "{j}.py"),
        ("x=>y/{a.py => b.py}", "x=>y/b.py"),
        ("x => y/{a.py => b.py}", "x => y/b.py"),
        ("{a.py => b.py}/x => y", "b.py/x => y"),
        ("x=>y.py", "x=>y.py"),
    ],
)
def test_numstat_path(field, expected):
    assert sizing.numstat_path(field) == expected


def test_read_numstat_skips_what_is_not_a_count(write):
    sidecar = write(
        "ns",
        "10\t2\ta.py",
        "-\t-\tlogo.png",
        "7\tb.py",
        "",
        "3\t0\told.py => new.py",
    )
    assert sizing.read_numstat(sidecar) == {"a.py": 10, "new.py": 3}


def test_read_numstat_of_a_missing_sidecar(tmp_path):
    assert sizing.read_numstat(str(tmp_path / "none")) == {}


# --- scan_file: the growth disposition -----------------------------------------


@pytest.mark.parametrize(
    ("defs", "added", "have_growth", "certainty", "wording"),
    [
        (300, 100, True, "MEDIUM", "added 100 lines and pushed it over the 500"),
        (300, 99, True, "MEDIUM", "already over before this diff"),
        (400, 300, True, "MEDIUM", "(>500 warning); this diff added 300"),
        (401, 302, True, "HIGH", "(>800 high); this diff added 302"),
        (450, 50, True, "MEDIUM", "which added 50 more lines"),
        (450, 49, True, "LOW", "this diff added only 49 lines"),
        (450, 0, False, "LOW", "no diff growth data supplied"),
    ],
    ids=[
        "prior-on-the-budget",
        "prior-just-over",
        "exactly-high",
        "over-high",
        "on-the-floor",
        "under-the-floor",
        "no-sidecar",
    ],
)
def test_growth_disposition(scan, defs, added, have_growth, certainty, wording):
    size, seam = scan("src/a.py", py_defs(defs), added, have_growth)
    assert (size[0], size[2]) == ("file-length", certainty)
    assert wording in size[1]
    # Only an actionable row says how to split; the others say why not.
    if certainty == "LOW":
        assert seam == (
            "decomposition-seam",
            f"declined: {NO_SEAM} ({2 * defs} production LOC, {defs} top-level units)",
            "LOW",
        )
    else:
        assert seam[0] == "decomposition-seam"
        assert seam[1].startswith("split shape for py: ")
        assert seam[2] == "MEDIUM"


@pytest.mark.parametrize(("defs", "rows"), [(250, 0), (251, 2)])
def test_a_file_on_the_budget_is_silent(scan, defs, rows):
    assert len(scan("src/a.py", py_defs(defs), 500)) == rows


@pytest.mark.parametrize(("floor", "certainty"), [("10", "MEDIUM"), ("11", "LOW")])
def test_growth_floor_is_configurable(scan, monkeypatch, floor, certainty):
    monkeypatch.setenv("REVIEW_GROWTH_MIN_ADDED", floor)
    assert scan("src/a.py", py_defs(300), 10)[0][2] == certainty


def test_added_blank_lines_do_not_fake_a_crossing(scan):
    # 860 production lines plus 900 blanks: at most 5 of the 905 added are code.
    size, _ = scan("src/a.py", py_defs(430) + [""] * 900, 905)
    assert "already over before this diff" in size[1]
    assert size[2] == "MEDIUM"


def test_metrics_in_the_evidence(scan):
    lines = ["# note", "", *py_defs(300)]
    evidence = scan("src/a.py", lines, 0)[0][1]
    assert evidence.startswith("600 production LOC (>500 warning)")
    assert "602 total, 1 comment (0%), 1 blank, 0 test-excluded" in evidence
    assert evidence.endswith("300 top-level units")


def test_a_language_without_a_segmenter_still_gets_a_shape(scan):
    size, seam = scan("src/a.rb", ["x = 1"] * 600, 600)
    assert size[0] == "file-length"
    assert seam[1].startswith("split shape for this file: ")
    assert seam[2] == "MEDIUM"


def test_a_grown_declaration_file_declines(scan):
    _, seam = scan("src/a.d.ts", ["export type A = string;"] * 600, 600)
    assert seam[1].startswith("declined: type declaration file")
    assert seam[2] == "LOW"


def test_test_code_counts_in_a_test_file(scan):
    lines = [
        line for i in range(300) for line in (f"def test_u{i}():", "    assert True")
    ]
    assert scan("src/a.py", lines, 600) == []
    assert scan("tests/test_a.py", lines, 600)[0][0] == "file-length"


# --- scan_prose: classified prose ----------------------------------------------


@pytest.mark.parametrize(
    ("total", "added", "have_growth", "certainty", "wording"),
    [
        (300, 50, True, "MEDIUM", "added 50 lines and pushed it over the 250 budget"),
        (400, 150, True, "MEDIUM", "(>250); this diff added 150"),
        (401, 151, True, "HIGH", "(>400); this diff added 151"),
        (500, 50, True, "MEDIUM", "which added 50 more lines"),
        (500, 49, True, "LOW", "this diff added only 49 lines"),
        (500, 0, False, "LOW", "no diff growth data supplied"),
        # A sidecar that claims more lines than the file has.
        (300, 900, True, "MEDIUM", "pushed it over"),
    ],
)
def test_prose_disposition(scan, total, added, have_growth, certainty, wording):
    rows = scan("p/agents/a.md", prose(total), added, have_growth)
    category, evidence, got = rows[0]
    assert (category, got) == ("ai-file-bloat", certainty)
    assert evidence.startswith("agent definition exceeds ")
    assert f": {total} lines (>" in evidence
    assert wording in evidence
    seams = [] if certainty == "LOW" else ["MEDIUM"]
    assert [r[2] for r in rows[1:]] == seams
    assert all(r[1].startswith("split shape for agent definition: ") for r in rows[1:])


@pytest.mark.parametrize(("total", "rows"), [(250, 0), (251, 2)])
def test_prose_on_the_budget_is_silent(scan, total, rows):
    assert len(scan("p/agents/a.md", prose(total), total)) == rows


def test_prose_over_both_budgets_gets_one_size_row(scan):
    # 900 lines is over the generic markdown budget too.
    rows = scan("p/agents/a.md", prose(900), 0)
    assert [r[0] for r in rows] == ["ai-file-bloat"]


def test_prose_counts_every_line(scan):
    # Blank lines are not production, but they are loaded into context.
    assert scan("p/agents/a.md", [""] * 300, 300)[0][0] == "ai-file-bloat"


def test_docs_keep_their_own_category(scan):
    assert scan("p/docs/guide.md", prose(900), 0)[0][0] == "doc-file-bloat"


def test_unclassified_markdown_is_sized_on_production_lines(scan):
    size, seam = scan("notes.md", prose(900), 900)
    assert size[0] == "file-length"
    assert seam[1].startswith("split shape for md: ")


@pytest.mark.parametrize(
    ("name", "sections", "opening", "phrase"),
    [
        ("MEMORY.md", 4, "index split:", "topic clusters"),
        ("lesson.md", 2, "concept split:", "AND add its index line"),
    ],
)
def test_bundle_file_gets_only_the_bundle_seam(scan, name, sections, opening, phrase):
    path = f".claude/memory/{name}"
    size, *seams = scan(path, bundle(sections, 200), 900)
    assert size[0] == "ai-file-bloat"
    assert seams
    assert all(s[0] == "decomposition-seam" and s[2] != "LOW" for s in seams)
    assert seams[0][1].startswith(opening)
    assert phrase in seams[0][1]
    assert not any("split shape for" in s[1] for s in seams)


@pytest.mark.parametrize("name", ["MEMORY.md", "lesson.md"])
def test_unsplittable_bundle_file_gets_no_seam(scan, name):
    rows = scan(f".claude/memory/{name}", bundle(1, 500), 500)
    assert [r[0] for r in rows] == ["ai-file-bloat"]


# --- measure_record ------------------------------------------------------------


@pytest.mark.parametrize(
    ("path", "lines", "expected"),
    [
        (
            "src/a.py",
            ["# @generated", *py_defs(2)],
            ["5", "4", "2", "20", "1", "py", "500", "800", "0", "0", "", ""],
        ),
        (
            "Makefile",
            [],
            ["0", "0", "0", "0", "0", "", "500", "800", "0", "0", "", ""],
        ),
    ],
    ids=["code", "empty-unknown"],
)
def test_measure_record(path, lines, expected):
    assert sizing.measure_record(path, lines).split("\t") == [path, *expected]


def test_measure_record_carries_the_prose_budget():
    fields = sizing.measure_record("p/agents/a.md", prose(3)).split("\t")
    assert len(fields) == 13
    assert fields[1] == "3"
    assert fields[6:] == [
        "md",
        "700",
        "1000",
        "250",
        "400",
        "agent definition",
        "ai-file-bloat",
    ]


@pytest.mark.parametrize(("before", "generated"), [(19, "1"), (20, "0")])
def test_measure_record_reads_the_marker_in_the_first_20_lines(before, generated):
    lines = ["x = 1"] * before + ["# DO NOT EDIT"]
    assert sizing.measure_record("a.py", lines).split("\t")[5] == generated


# --- the input-shape guard (#816) ----------------------------------------------


@pytest.mark.parametrize(
    "line",
    ["diff --git a/x b/x", "--- a/x", "+++ b/x", "@@ -1 +1 @@"],
)
def test_a_diff_is_refused(run_main, write, line):
    listing = write("list", "", line)
    rc, out, err = run_main(sizing, ["sizing.py", listing])
    assert (rc, out) == (1, "")
    assert f"looks like a DIFF, not a file list: {listing}" in err
    assert f"Offending line: {line}\n" in err


def test_diff_error_strips_terminal_escapes(capsys):
    line = "--- a\x1b[31m\x07\x7f\u202e\tb"
    assert sizing.assert_file_list_shape([line], "list", "sizing.py") == 1
    assert "Offending line: --- a[31m\tb\n" in capsys.readouterr().err


@pytest.mark.parametrize(
    ("paths", "warning"),
    [
        ([], None),
        (["", ""], None),
        (["gone.py", "", "gone2.py"], "(2 non-empty lines)"),
        (["gone.py", os.devnull], None),
        (["---", "@@"], "(2 non-empty lines)"),
    ],
    ids=["empty", "blank-lines", "none-exist", "one-exists", "not-a-diff"],
)
def test_unresolved_list_warns_but_is_accepted(capsys, paths, warning):
    assert sizing.assert_file_list_shape(paths, "list", "sizing.py") == 0
    err = capsys.readouterr().err
    if warning is None:
        assert err == ""
    else:
        assert "Warning: sizing.py: no path listed in list exists" in err
        assert warning in err


# --- main ----------------------------------------------------------------------


@pytest.mark.parametrize(
    ("argv", "message"),
    [
        ([], "Usage:"),
        (["--measure"], "Usage:"),
        (["/nonexistent/list"], "file list not found: /nonexistent/list"),
        (["--measure", "/nonexistent/list"], "file list not found"),
    ],
)
def test_usage_errors(run_main, argv, message):
    rc, out, err = run_main(sizing, ["sizing.py", *argv])
    assert (rc, out) == (1, "")
    assert message in err


def test_empty_list_is_silent(run_main, write):
    assert run_main(sizing, ["sizing.py", write("list")]) == (0, "", "")


def test_main_joins_the_sidecar_to_the_file(run_main, write):
    grown = write("grown.py", *py_defs(300))
    untouched = write("untouched.py", *py_defs(300))
    listing = write("list", grown, "", untouched)
    sidecar = write("ns", f"600\t0\t{grown}")
    rc, out, err = run_main(sizing, ["sizing.py", listing, sidecar])
    rows = [line.split("\t") for line in out.splitlines()]
    assert (rc, err) == (0, "")
    # A file the sidecar does not name had no growth; it is not "no data".
    assert [(r[0], r[2], r[4]) for r in rows] == [
        (grown, "file-length", "MEDIUM"),
        (grown, "decomposition-seam", "MEDIUM"),
        (untouched, "file-length", "LOW"),
        (untouched, "decomposition-seam", "LOW"),
    ]
    assert "added only 0 lines" in rows[2][3]


@pytest.mark.parametrize("sidecar_rows", [None, []], ids=["absent", "empty"])
def test_main_without_growth_data_is_informational(run_main, write, sidecar_rows):
    argv = ["sizing.py", write("list", write("a.py", *py_defs(300)))]
    if sidecar_rows is not None:
        argv.append(write("ns", *sidecar_rows))
    _, out, _ = run_main(sizing, argv)
    assert "no diff growth data supplied" in out


@pytest.mark.parametrize(
    "name",
    [
        "Cargo.lock",
        "a.json",
        "a.YAML",
        "a.yml",
        "a.toml",
        "a.ini",
        "a.cfg",
        "a.conf",
        "notes.txt",
        "x-lock.json",
        "go.sum",
    ],
)
@pytest.mark.parametrize("mode", [[], ["--measure"]], ids=["review", "measure"])
def test_data_files_are_skipped(run_main, write, name, mode):
    listing = write("list", write(name, *py_defs(600)))
    assert run_main(sizing, ["sizing.py", *mode, listing]) == (0, "", "")


def test_measure_mode_sizes_a_planned_file_as_empty(run_main, write, tmp_path):
    real = write("real.py", *py_defs(2))
    planned = str(tmp_path / "planned.go")
    directory = str(tmp_path)
    listing = write("list", real, planned, directory)
    rc, out, _ = run_main(sizing, ["sizing.py", "--measure", listing])
    records = [line.split("\t") for line in out.splitlines()]
    assert rc == 0
    assert [r[:4] for r in records] == [[real, "4", "4", "2"], [planned, "0", "0", "0"]]
    assert records[1][6:9] == ["go", "400", "700"]


def test_review_mode_skips_what_is_not_a_file(run_main, write, tmp_path):
    big = write("big.py", *py_defs(300))
    listing = write("list", str(tmp_path / "deleted.py"), str(tmp_path), big)
    rc, out, _ = run_main(sizing, ["sizing.py", listing])
    assert rc == 0
    assert {line.split("\t")[0] for line in out.splitlines()} == {big}


@pytest.mark.parametrize("mode", [[], ["--measure"]], ids=["review", "measure"])
def test_a_path_that_is_not_a_regular_file_is_never_opened(
    run_main, write, tmp_path, monkeypatch, mode
):
    # Opening a FIFO blocks forever, so the skip must come before the read.
    fifo = tmp_path / "pipe.py"
    os.mkfifo(fifo)

    def never(path):
        raise AssertionError(f"opened {path}")

    monkeypatch.setattr(sizing, "read_lines", never)
    listing = write("list", str(fifo), str(tmp_path))
    assert run_main(sizing, ["sizing.py", *mode, listing]) == (0, "", "")


def test_an_unreadable_file_does_not_stop_the_scan(run_main, write, monkeypatch):
    bad = write("bad.py", *py_defs(300))
    good = write("good.py", *py_defs(300))
    real_read = sizing.read_lines

    # Raised here rather than with chmod, which does not stop root.
    def read(path):
        if path == bad:
            raise PermissionError(path)
        return real_read(path)

    monkeypatch.setattr(sizing, "read_lines", read)
    rc, out, _ = run_main(sizing, ["sizing.py", write("list", bad, good)])
    assert rc == 0
    assert {line.split("\t")[0] for line in out.splitlines()} == {good}


def test_bundle_root_is_reexported():
    # split-verify.py imports it from here (#772).
    assert sizing._bundle_root() == ".claude/memory"
