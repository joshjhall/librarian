"""Unit tests for check-ai-config's agnix-normalize.py (#1414).

agnix-normalize.sh keeps a bash body for hosts without Python 3.11, so
tests/validate-agnix-normalize.sh stays the parity contract between the two.
These cases cover the Python functions one at a time.
"""

from __future__ import annotations

import json
import os
import shlex
from types import SimpleNamespace

import pytest
from conftest import load_tool

agnix = load_tool("plugins/review-audit/skills/check-ai-config/agnix-normalize.py")


def diagnostic(**fields) -> dict:
    return {
        "rule": "CC-AG-001",
        "file": "agents/a.md",
        "line": 1,
        "message": "missing name",
        "rule_severity": "HIGH",
        **fields,
    }


def rows(capsys, *diagnostics) -> list[list[str]]:
    agnix.normalize(list(diagnostics))
    return [line.split("\t") for line in capsys.readouterr().out.splitlines()]


# --- fields --------------------------------------------------------------------


@pytest.mark.parametrize(
    ("rule", "category"),
    [
        ("CC-AG-001", "agent-frontmatter"),
        ("CC-SK-001", "skill-frontmatter"),
        ("CC-HK-009", "hook-safety"),
        ("CC-MCP-001", "mcp-misconfiguration"),
        ("MCP-008", "mcp-misconfiguration"),
        ("CC-PL-001", "config-inconsistency"),
        ("CC-MEM-001", "claude-md-drift"),
        # Outside the overlap set, so not this repo's to report.
        ("VER-001", None),
        ("AS-042", None),
        ("CC-XX-001", None),
        ("cc-ag-001", None),
        ("X-CC-AG-001", None),
        ("", None),
    ],
)
def test_map_rule(rule, category):
    assert agnix.map_rule(rule) == category


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        ("", ""),
        ("x" * 80, "x" * 80),
        # The marker replaces the last character, so the cap still holds.
        ("x" * 81, "x" * 79 + "…"),
        ("é" * 80, "é" * 80),
        ("é" * 200, "é" * 79 + "…"),
    ],
)
def test_truncate_chars(text, expected):
    assert agnix.truncate_chars(text) == expected


@pytest.mark.parametrize(
    ("diag", "expected"),
    [
        ({"k": "text"}, "text"),
        ({"k": 7}, "7"),
        ({"k": 0}, "0"),
        ({"k": ""}, ""),
        # Not the literal "None": a null file must read as no file.
        ({"k": None}, ""),
        ({}, ""),
    ],
)
def test_field_reads_null_as_absent(diag, expected):
    assert agnix._field(diag, "k") == expected


# --- rows ----------------------------------------------------------------------


@pytest.mark.parametrize("severity", ["HIGH", "MEDIUM", "LOW", "CRITICAL"])
def test_severity_rides_in_the_evidence_not_the_certainty(capsys, severity):
    # A HIGH certainty would skip the checker's confirmation pass.
    assert rows(capsys, diagnostic(rule_severity=severity)) == [
        [
            "agents/a.md",
            "1",
            "agent-frontmatter",
            f"[CC-AG-001|{severity}] missing name",
            "MEDIUM",
        ]
    ]


def test_null_fields_leave_empty_columns(capsys):
    sent = diagnostic(line=None, message=None, rule_severity=None)
    assert rows(capsys, sent) == [
        ["agents/a.md", "", "agent-frontmatter", "[CC-AG-001|] ", "MEDIUM"]
    ]


@pytest.mark.parametrize(
    "dropped", [{"rule": "AS-042"}, {"rule": None}, {"file": ""}, {"file": None}]
)
def test_a_diagnostic_with_no_category_or_file_is_dropped(capsys, dropped):
    kept = diagnostic(file="kept.md")
    assert [row[0] for row in rows(capsys, diagnostic(**dropped), kept)] == ["kept.md"]


def test_the_tag_counts_towards_the_evidence_cap(capsys):
    ((_, _, _, evidence, _),) = rows(capsys, diagnostic(message="m" * 200))
    assert evidence == "[CC-AG-001|HIGH] " + "m" * 62 + "…"
    assert len(evidence) == agnix.EVIDENCE_CAP


@pytest.mark.parametrize("framing", ["\t", "\n", "\r"])
@pytest.mark.parametrize("field", ["file", "message", "rule_severity", "line"])
def test_quoted_text_cannot_forge_a_column_or_a_row(capsys, field, framing):
    # The text comes from the audited repo's own files.
    agnix.normalize([diagnostic(**{field: f"a{framing}b"})])
    out = capsys.readouterr().out
    assert "a b" in out
    assert (out.count("\n"), out.count("\t"), out.count("\r")) == (1, 4, 0)


# --- running agnix -------------------------------------------------------------


@pytest.fixture
def agnix_run(monkeypatch):
    """Replace the subprocess call; ``calls`` records each command."""
    calls = []

    def install(stdout="{}", stderr="", returncode=0):
        def run(cmd, **_kwargs):
            calls.append(cmd)
            return SimpleNamespace(stdout=stdout, stderr=stderr, returncode=returncode)

        monkeypatch.setattr(agnix.subprocess, "run", run)
        return calls

    monkeypatch.delenv("AGNIX_CONFIG", raising=False)
    return install


BASE = ["agnix", "--format", "json", "--target", "claude-code"]


@pytest.mark.parametrize(
    ("config", "flags"),
    # agnix takes --config as a global flag, so only before `validate`.
    [(None, []), ("", []), ("/etc/agnix.toml", ["--config", "/etc/agnix.toml"])],
)
def test_command_line(monkeypatch, agnix_run, config, flags):
    calls = agnix_run()
    if config is not None:
        monkeypatch.setenv("AGNIX_CONFIG", config)
    # `--` keeps a file named like a flag from being read as one.
    paths = ["a b.md", "--fix-unsafe"]
    agnix.run_agnix("agnix", paths)
    assert calls == [[*BASE, *flags, "validate", "--", *paths]]


def test_a_failing_exit_with_output_is_not_an_error(agnix_run):
    # agnix exits non-zero whenever it finds something.
    agnix_run(stdout='{"diagnostics": []}', returncode=1)
    assert agnix.run_agnix("agnix", ["a.md"]) == '{"diagnostics": []}'


@pytest.mark.parametrize(
    ("stderr", "detail"), [("bad flag\n", "bad flag"), ("", "empty stdout")]
)
def test_no_output_is_an_error_that_quotes_stderr(agnix_run, stderr, detail):
    agnix_run(stdout=" \n", stderr=stderr)
    with pytest.raises(RuntimeError, match=rf"no JSON output \({detail}\)"):
        agnix.run_agnix("agnix", ["a.md"])


def test_a_binary_that_cannot_start_is_an_error(tmp_path):
    with pytest.raises(RuntimeError, match="failed to execute agnix"):
        agnix.run_agnix(str(tmp_path / "gone"), ["a.md"])


# --- the file list -------------------------------------------------------------


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        ("plain\ttabbed", "plain\ttabbed"),
        ("\x1b[31mred\x07\x7f", "[31mred"),
        ("a\r\nb", "ab"),
        ("é", "é"),
    ],
)
def test_strip_control(text, expected):
    assert agnix._strip_control(text) == expected


@pytest.mark.parametrize(
    "line", ["diff --git a/x b/x", "--- a/x", "+++ b/x", "@@ -1 +1 @@"]
)
def test_a_diff_is_refused(capsys, line):
    paths = ["a.md", line + "\x1b[2J"]
    assert agnix.assert_file_list_shape(paths, "list.txt", "tool") == 1
    err = capsys.readouterr().err
    assert "tool: input looks like a DIFF, not a file list: list.txt" in err
    assert f"Offending line: {line}[2J\n" in err


@pytest.mark.parametrize(
    ("paths", "warned"),
    [
        ([], None),
        ([""], None),
        (["here.md"], None),
        (["here.md", "gone.md"], None),
        (["gone.md", "", "gone2.md"], "(2 non-empty lines)"),
        # Close to a diff line, but paths.
        (["--fix-unsafe", "diff"], "(2 non-empty lines)"),
    ],
)
def test_a_list_that_resolves_to_nothing_warns(
    tmp_path, monkeypatch, capsys, paths, warned
):
    monkeypatch.chdir(tmp_path)
    (tmp_path / "here.md").write_text("")
    assert agnix.assert_file_list_shape(paths, "list.txt", "tool") == 0
    err = capsys.readouterr().err
    assert (warned in err) if warned else (err == "")


# --- main ----------------------------------------------------------------------


@pytest.fixture
def run_tool(tmp_path, monkeypatch, run_main):
    """Run main() on a manifest, against a real stub agnix printing ``stdout``."""

    def call(stdout="", manifest="agents/a.md\n", binary=None):
        monkeypatch.chdir(tmp_path)
        (tmp_path / "agents").mkdir()
        (tmp_path / "agents/a.md").write_text("")
        stub = tmp_path / "agnix"
        argv_log = tmp_path / "argv"
        stub.write_text(
            f'#!/bin/sh\nprintf "%s\\n" "$@" >{shlex.quote(str(argv_log))}\n'
            f"printf %s {shlex.quote(stdout)}\n"
        )
        stub.chmod(0o755)
        monkeypatch.setenv("AGNIX_BIN", binary or str(stub))
        monkeypatch.delenv("AGNIX_CONFIG", raising=False)
        (tmp_path / "list.txt").write_text(manifest)
        rc, out, err = run_main(agnix, ["agnix-normalize.py", "list.txt"])
        sent = argv_log.read_text().splitlines() if argv_log.exists() else None
        return SimpleNamespace(rc=rc, out=out, err=err, argv=sent)

    return call


def test_main_maps_findings_to_rows(run_tool):
    ran = run_tool(
        json.dumps({"diagnostics": [diagnostic()]}), "agents/a.md\n\n  \nb c.md\n"
    )
    assert (ran.rc, ran.err) == (0, "")
    assert ran.out == (
        "agents/a.md\t1\tagent-frontmatter\t[CC-AG-001|HIGH] missing name\tMEDIUM\n"
    )
    assert ran.argv[-3:] == ["--", "agents/a.md", "b c.md"]


@pytest.mark.parametrize("answer", ["{}", '{"diagnostics": null}'])
def test_no_diagnostics_is_a_clean_result(run_tool, answer):
    ran = run_tool(answer)
    assert (ran.rc, ran.out, ran.err) == (0, "", "")


@pytest.mark.parametrize(
    ("answer", "message"),
    [
        ("not json {{{", "could not parse agnix JSON"),
        ("", "agnix produced no JSON output (empty stdout)"),
        ("[1, 2, 3]", "agnix JSON is not an object"),
        ('{"diagnostics": "text"}', "agnix JSON has no diagnostics array"),
        # Refused before the good row is printed, so no partial table.
        (json.dumps({"diagnostics": [diagnostic(), 42]}), "holds a non-object"),
    ],
)
def test_malformed_output_exits_two(run_tool, answer, message):
    ran = run_tool(answer)
    assert (ran.rc, ran.out) == (2, "")
    assert message in ran.err


def test_an_absent_binary_is_a_skip_not_an_error(run_tool):
    ran = run_tool(binary="/nonexistent/agnix")
    assert (ran.rc, ran.out) == (0, "")
    assert "[skip] agnix-normalize: agnix binary not found" in ran.err


def test_a_binary_that_is_not_executable_exits_two(run_tool, tmp_path):
    # It exists, so it is not the "absent" skip; running it still fails.
    (tmp_path / "notes").write_text("not runnable\n")
    ran = run_tool(binary=str(tmp_path / "notes"))
    assert (ran.rc, ran.out) == (2, "")
    assert "failed to execute agnix" in ran.err


@pytest.mark.parametrize("manifest", ["", "\n \n"])
def test_an_empty_manifest_does_not_run_agnix(run_tool, manifest):
    ran = run_tool("not json", manifest)
    assert (ran.rc, ran.out, ran.err, ran.argv) == (0, "", "", None)


def test_a_diff_as_the_manifest_exits_one(run_tool):
    ran = run_tool(manifest="--- a/x\n+++ b/x\n")
    assert (ran.rc, ran.out, ran.argv) == (1, "", None)
    assert "agnix-normalize.py: input looks like a DIFF" in ran.err


@pytest.mark.parametrize(
    ("argv", "message"),
    [
        (["agnix-normalize.py"], "Usage: "),
        (["agnix-normalize.py", ""], "Usage: "),
        (["agnix-normalize.py", os.devnull + "/gone"], "file list not found"),
    ],
)
def test_a_bad_argument_exits_one(run_main, argv, message):
    rc, out, err = run_main(agnix, argv)
    assert (rc, out) == (1, "")
    assert message in err
