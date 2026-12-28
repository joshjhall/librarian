"""Unit tests for ship-issue's plan-lens.py (#1639).

plan-lens.sh keeps a bash body for hosts without Python 3.11, so
tests/validate-plan-lens.sh stays the parity contract between the two. These
cases cover the Python functions one at a time.
"""

from __future__ import annotations

import subprocess
from types import SimpleNamespace

import pytest
from conftest import load_tool

lens = load_tool("plugins/workflow/skills/ship-issue/plan-lens.py")


def record(path="a.py", **fields) -> list[str]:
    """One sizing metrics record: a 100-line Python file against 500/800."""
    values = {
        "total": 100,
        "production": 100,
        "units": 4,
        "comment_pct": 0,
        "generated": 0,
        "lang": "py",
        "warn": 500,
        "high": 800,
        "b_warn": 0,
        "b_high": 0,
        "b_type": "",
        "b_cat": "",
        **fields,
    }
    return [str(path), *(str(v) for v in values.values())]


@pytest.fixture
def engine(monkeypatch):
    """Replace the sizing engine with one that prints the given records."""

    def install(*records: list[str]) -> None:
        out = "".join("\t".join(r) + "\n" for r in records).encode()
        monkeypatch.setattr(
            lens.subprocess, "run", lambda *a, **k: SimpleNamespace(stdout=out)
        )

    return install


@pytest.fixture
def file_list(tmp_path):
    def write(*lines: str) -> str:
        path = tmp_path / "files.txt"
        path.write_text("".join(f"{line}\n" for line in lines), encoding="utf-8")
        return str(path)

    return write


@pytest.fixture
def scan(capsys, tmp_path):
    """Run scan_record on an EXISTING file; return its rows split into columns."""
    existing = tmp_path / "a.py"
    existing.touch()

    def call(estimate=0, have_estimate=True, path=existing, **fields):
        lens.scan_record(record(path, **fields), estimate, have_estimate)
        return [line.split("\t") for line in capsys.readouterr().out.splitlines()]

    return call


# --- a tab in the file list (#1639) --------------------------------------------


@pytest.mark.parametrize(
    "line",
    ["a.py\t10\tx", "10\t0\ta.py", "a.py\t", "\ta.py"],
    ids=["tsv-row", "numstat-row", "trailing", "leading"],
)
def test_tab_in_file_list_is_a_usage_error(run_main, file_list, monkeypatch, line):
    def never(*args, **kwargs):
        raise AssertionError("the sizing engine ran on a rejected list")

    monkeypatch.setattr(lens.subprocess, "run", never)
    # The blank line counts, so the number matches what an editor shows.
    listing = file_list("ok.py", "", line)
    rc, out, err = run_main(lens, ["plan-lens.py", listing])
    assert rc == 1
    assert out == ""
    assert f"line 3 of {listing} contains a tab" in err
    assert f"Offending line: {line}\n" in err
    assert "Expected one path per line" in err


def test_tab_check_accepts_a_path_with_spaces(run_main, file_list, engine):
    engine()
    rc, _, err = run_main(lens, ["plan-lens.py", file_list("my dir/a file.py")])
    assert rc == 0
    assert "contains a tab" not in err


def test_tab_in_a_diff_line_is_still_reported_as_a_diff(run_main, file_list):
    rc, _, err = run_main(lens, ["plan-lens.py", file_list("--- a/x.py\t2026-01-01")])
    assert rc == 1
    assert "looks like a DIFF" in err


def test_tab_error_strips_terminal_escapes(run_main, file_list):
    listing = file_list("a\x1b[31m\u202e.py\t10")
    _, _, err = run_main(lens, ["plan-lens.py", listing])
    assert "Offending line: a[31m.py\t10\n" in err


# --- the sizing record (#1639) -------------------------------------------------


@pytest.mark.parametrize(
    "bad",
    [
        record("bad.py", production="x"),
        record("bad.py", total=""),
        record("bad.py", units="-1"),
        record("bad.py", warn="5.0"),
        record("bad.py", b_high="n/a"),
        record("bad.py", b_warn="-"),
        # ARABIC-INDIC FIVE: isdigit() accepts it, the bash twin's [0-9] does not.
        record("bad.py", total="\u0665"),
        record("bad.py")[:12],
        [*record("bad.py"), "extra"],
    ],
    ids=[
        "word",
        "empty",
        "negative",
        "float",
        "budget",
        "sign",
        "unicode",
        "short",
        "long",
    ],
)
def test_malformed_record_names_the_row_and_emits_nothing(
    capsys, file_list, engine, tmp_path, bad
):
    over = tmp_path / "over.py"
    over.touch()
    # The good record comes FIRST and would produce a row: nothing may be
    # emitted for it once a later record is bad.
    engine(record(over, production=900), bad)
    with pytest.raises(SystemExit) as exc:
        lens.main(["plan-lens.py", file_list(str(over), "bad.py")])
    assert exc.value.code == 2
    captured = capsys.readouterr()
    assert captured.out == ""
    assert "Offending record: bad.py\t" in captured.err


@pytest.mark.parametrize("column", ["warn", "high", "b_warn", "b_high"])
def test_a_negative_budget_is_a_valid_record(column):
    # REVIEW_LOC_WARN=-1 is passed through by the engine as given.
    assert lens.record_is_valid(record(**{column: -1}))


def test_malformed_record_message(capsys, engine):
    bad = record("bad\x1b.py", production="x")
    engine(bad)
    with pytest.raises(SystemExit):
        lens.measure_all("unused")
    captured = capsys.readouterr()
    assert captured.out == ""
    assert "does not parse" in captured.err
    assert "Offending record: bad.py\t100\tx\t" in captured.err


def test_empty_text_fields_are_a_valid_record(engine):
    # A file of no known language, and no prose class: lang, b_type, b_cat empty.
    good = record("Makefile", lang="")
    engine(good)
    assert lens.measure_all("unused") == [good]


def test_a_cr_in_a_path_does_not_end_the_record(engine):
    good = record("a\rb.py")
    engine(good)
    assert lens.measure_all("unused") == [good]


@pytest.mark.parametrize(
    "error",
    [OSError("no python"), subprocess.CalledProcessError(3, "sizing")],
    ids=["cannot-start", "non-zero"],
)
def test_failing_engine_exits_2(monkeypatch, capsys, error):
    def fail(*args, **kwargs):
        raise error

    monkeypatch.setattr(lens.subprocess, "run", fail)
    with pytest.raises(SystemExit) as exc:
        lens.measure_all("unused")
    assert exc.value.code == 2
    assert "could not run the sizing engine" in capsys.readouterr().err


def test_missing_engine_exits_2(monkeypatch, capsys, tmp_path):
    monkeypatch.setattr(lens, "HERE", str(tmp_path))
    with pytest.raises(SystemExit) as exc:
        lens.measure_all("unused")
    assert exc.value.code == 2
    assert "found neither" in capsys.readouterr().err


def test_bash_engine_is_used_when_the_python_one_is_absent(monkeypatch, tmp_path):
    stub = tmp_path / "sizing.sh"
    line = "\t".join(record("b.py"))
    stub.write_text(f"printf '%s\\n' '{line}'\n", encoding="utf-8")
    monkeypatch.setattr(lens, "HERE", str(tmp_path))
    assert lens.measure_all("unused") == [record("b.py")]


# --- main ----------------------------------------------------------------------


@pytest.mark.parametrize(
    ("argv", "message"),
    [([], "Usage:"), (["/nonexistent/list"], "file list not found")],
)
def test_usage_errors(run_main, argv, message):
    rc, out, err = run_main(lens, ["plan-lens.py", *argv])
    assert (rc, out) == (1, "")
    assert message in err


def test_empty_list_is_silent(run_main, file_list):
    assert run_main(lens, ["plan-lens.py", file_list()]) == (0, "", "")


def test_unresolvable_list_warns_but_succeeds(run_main, file_list, engine):
    engine()
    rc, _, err = run_main(lens, ["plan-lens.py", file_list("gone.py", "", "gone2.py")])
    assert rc == 0
    assert "(2 non-empty lines)" in err


@pytest.mark.parametrize(("estimate", "warns"), [("200", False), ("0", True)])
def test_planned_new_file_counts_as_resolved(
    run_main, file_list, engine, tmp_path, estimate, warns
):
    engine()
    sidecar = tmp_path / "est.tsv"
    sidecar.write_text(f"{estimate}\tplanned.py\n", encoding="utf-8")
    rc, _, err = run_main(lens, ["plan-lens.py", file_list("planned.py"), str(sidecar)])
    assert rc == 0
    assert ("(1 non-empty lines)" in err) is warns


def test_real_engine_projects_an_estimate(run_main, file_list, tmp_path):
    source = tmp_path / "near.py"
    source.write_text("x = 1\n" * 460, encoding="utf-8")
    sidecar = tmp_path / "est.tsv"
    sidecar.write_text(f"200\t{source}\n", encoding="utf-8")
    rc, out, _ = run_main(lens, ["plan-lens.py", file_list(str(source)), str(sidecar)])
    assert rc == 0
    path, line, category, evidence, certainty = out.rstrip("\n").split("\t")
    assert (path, line, category, certainty) == (
        str(source),
        "1",
        "size-headroom",
        "MEDIUM",
    )
    assert "projecting 660" in evidence


# --- the estimate sidecar ------------------------------------------------------


@pytest.mark.parametrize(
    ("field", "expected"),
    [
        ("a/b.py", "a/b.py"),
        ("old.py => new.py", "new.py"),
        ("a/{x => y}/f.py", "a/y/f.py"),
        ("a/{x => }/f.py", "a/f.py"),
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
def test_sidecar_path(field, expected):
    assert lens.sidecar_path(field) == expected


def test_read_estimates_skips_what_is_not_a_count(tmp_path):
    sidecar = tmp_path / "est.tsv"
    sidecar.write_text(
        "10\ta.py\n20\t3\tb.py\n-5\tc.py\n-\t-\td.bin\nlonely\n\n", encoding="utf-8"
    )
    assert lens.read_estimates(str(sidecar)) == {"a.py": 10, "b.py": 20}


def test_read_estimates_of_a_missing_sidecar(tmp_path):
    assert lens.read_estimates(str(tmp_path / "none.tsv")) == {}


@pytest.mark.parametrize(
    ("value", "expected"), [("40", 40), ("0", 0), ("-1", 25), ("abc", 25), ("", 25)]
)
def test_int_env(monkeypatch, value, expected):
    monkeypatch.setenv("PLAN_HEADROOM_MIN_ESTIMATE", value)
    assert lens._int_env("PLAN_HEADROOM_MIN_ESTIMATE", 25) == expected


# --- the disposition table -----------------------------------------------------


@pytest.mark.parametrize(
    ("production", "estimate", "have_estimate", "certainty", "wording"),
    [
        (600, 50, True, "MEDIUM", "this plan adds ~50 more"),
        (900, 50, True, "HIGH", "this plan adds ~50 more"),
        (900, 0, True, "LOW", "does not add to it"),
        (900, 0, False, "LOW", "no plan estimate supplied"),
    ],
)
def test_already_over_budget(
    scan, production, estimate, have_estimate, certainty, wording
):
    ((_, _, category, evidence, got),) = scan(
        estimate, have_estimate, production=production
    )
    assert (category, got) == ("file-length", certainty)
    assert wording in evidence


@pytest.mark.parametrize(
    ("production", "estimate", "certainty"),
    [
        (490, 24, None),  # crosses the budget, but is below the floor
        (490, 25, "MEDIUM"),  # exactly on the floor
        (460, 40, None),  # lands exactly on the budget
        (460, 41, "MEDIUM"),
        (460, 340, "MEDIUM"),  # lands exactly on the high budget
        (460, 341, "HIGH"),
    ],
)
def test_headroom_boundaries(scan, production, estimate, certainty):
    found = scan(estimate, production=production)
    assert [(r[2], r[4]) for r in found] == (
        [("size-headroom", certainty)] if certainty else []
    )


def test_prose_is_sized_on_total_lines(scan):
    prose = {"b_warn": 250, "b_high": 400, "b_type": "agent", "b_cat": "ai-file-bloat"}
    ((_, _, category, evidence, _),) = scan(total=300, production=10, **prose)
    assert category == "ai-file-bloat"
    assert "agent is already over its warning budget: 300 lines (>250)" in evidence


def test_unknown_language_is_called_this_file(scan):
    ((_, _, _, evidence, _),) = scan(production=900, lang="")
    assert evidence.startswith("this file is already over its high budget")
    assert "(>800)" in evidence


@pytest.mark.parametrize(
    ("estimate", "certainty"),
    [(500, None), (501, "MEDIUM"), (800, "MEDIUM"), (801, "HIGH")],
)
def test_planned_new_file(scan, tmp_path, estimate, certainty):
    found = scan(estimate, path=tmp_path / "new.py", production=0)
    assert [r[4] for r in found] == ([certainty] if certainty else [])


@pytest.mark.parametrize(("floor", "rows"), [("601", 0), ("600", 1)])
def test_planned_new_file_below_the_floor(scan, tmp_path, monkeypatch, floor, rows):
    monkeypatch.setenv("PLAN_HEADROOM_MIN_ESTIMATE", floor)
    assert len(scan(600, path=tmp_path / "new.py", production=0)) == rows


def test_new_file_without_an_estimate_is_not_sized(capsys, tmp_path):
    lens.scan_record(record(tmp_path / "new.py"), 0, True)
    captured = capsys.readouterr()
    assert captured.out == ""
    assert "has no estimate -- not sized" in captured.err
