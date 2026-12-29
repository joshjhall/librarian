"""Unit tests for plugins/workflow/scripts/github-runs.py (#1433).

The reducer is the only place wait-merged.sh parses `gh api .../actions/runs`
JSON, so its contract is: every unreadable input is exit 3, never pending. The
waiter's CLI contract and end-to-end paths (stubbed gh) live in
tests/waiters/20-merged.sh.
"""

from __future__ import annotations

import json

import pytest
from conftest import load_tool

gr = load_tool("plugins/workflow/scripts/github-runs.py")

SHA = "a" * 40
OLD = "b" * 40


def run(
    rid,
    status="completed",
    conclusion="success",
    wid=None,
    name=None,
    sha=SHA,
    event="push",
    branch="main",
):
    wid = rid if wid is None else wid
    return {
        "id": rid,
        "workflow_id": wid,
        "name": name or f"wf{wid}",
        "head_sha": sha,
        "status": status,
        "conclusion": conclusion,
        "path": f".github/workflows/{(name or f'wf{wid}').lower()}.yml",
        "event": event,
        "head_branch": branch,
    }


def page(runs, total=None):
    return {"total_count": len(runs) if total is None else total, "workflow_runs": runs}


def kv(stdout: str) -> dict[str, str]:
    return dict(line.split("=", 1) for line in stdout.splitlines())


def write(tmp_path, name, doc):
    path = tmp_path / name
    path.write_text(doc if isinstance(doc, str) else json.dumps(doc))
    return str(path)


def reduce_main(tmp_path, capsys, pages, *extra, size=100, max_pages=10):
    files = [write(tmp_path, f"p{i}.json", p) for i, p in enumerate(pages, 1)]
    args = ["reduce", "--sha", SHA, "--page-size", str(size)]
    args += ["--max-pages", str(max_pages), *extra, "--chain", ",".join(files)]
    rc = gr.main(args)
    out, err = capsys.readouterr()
    return rc, out, err


# --- run_state ----------------------------------------------------------------


@pytest.mark.parametrize(
    ("status", "conclusion", "expected"),
    [
        ("completed", "success", "pass"),
        ("completed", "skipped", "pass"),
        ("completed", "neutral", "pass"),
        ("completed", "failure", "fail"),
        ("completed", "cancelled", "fail"),
        ("completed", "timed_out", "fail"),
        ("completed", "action_required", "fail"),
        ("completed", "startup_failure", "fail"),
        ("completed", "stale", "fail"),
        ("queued", None, "pending"),
        ("in_progress", None, "pending"),
        ("waiting", None, "pending"),
        ("requested", None, "pending"),
        ("pending", None, "pending"),
    ],
)
def test_run_state(status, conclusion, expected):
    assert gr.run_state(run(1, status, conclusion)) == expected


@pytest.mark.parametrize(
    ("status", "conclusion"),
    [
        ("completed", None),  # completed but no verdict: cannot be read
        ("completed", "some_future_conclusion"),
        ("some_future_status", None),
        ("COMPLETED", "success"),
    ],
)
def test_run_state_unknown_is_input_error(status, conclusion):
    with pytest.raises(gr.InputError):
        gr.run_state(run(1, status, conclusion))


# --- select / reduce_state ----------------------------------------------------


@pytest.mark.parametrize(
    ("runs", "expected"),
    [
        ([], "pending"),
        ([run(1)], "pass"),
        ([run(1), run(2, conclusion="skipped")], "pass"),
        ([run(1), run(2, "in_progress", None)], "pending"),
        ([run(1), run(2, conclusion="failure")], "fail"),
        # fail beats pending
        ([run(1, "queued", None), run(2, conclusion="cancelled")], "fail"),
    ],
)
def test_reduce_state(runs, expected):
    assert gr.reduce_state(gr.select(runs, SHA), [])[0] == expected


def test_select_keeps_latest_per_workflow():
    # Measured: workflow_run-triggered workflows put several runs with one
    # workflow_id on a sha. The newer run supersedes the older one.
    kept = gr.select([run(5, conclusion="failure", wid=9), run(7, wid=9)], SHA)
    assert [r["id"] for r in kept] == [7]
    assert gr.reduce_state(kept, [])[0] == "pass"


def test_select_newer_failure_beats_older_success():
    kept = gr.select([run(5, wid=9), run(7, conclusion="failure", wid=9)], SHA)
    assert gr.reduce_state(kept, [])[0] == "fail"


@pytest.mark.parametrize(
    ("runs", "expected"),
    [
        # A newer run that did nothing cannot clear an older failure.
        (
            [run(5, conclusion="failure", wid=9), run(7, conclusion="skipped", wid=9)],
            "fail",
        ),
        (
            [run(5, conclusion="failure", wid=9), run(7, conclusion="neutral", wid=9)],
            "fail",
        ),
        # Only skipped runs: nothing failed, but nothing worked either.
        (
            [run(5, conclusion="skipped", wid=9), run(7, conclusion="skipped", wid=9)],
            "pending",
        ),
        # A still-running sibling is not hidden by a newer finished one.
        ([run(5, "in_progress", None, wid=9), run(7, wid=9)], "pending"),
        (
            [run(5, "in_progress", None, wid=9), run(7, conclusion="failure", wid=9)],
            "fail",
        ),
        # A newer unfinished run is about to supersede the old failure.
        (
            [run(5, conclusion="failure", wid=9), run(7, "queued", None, wid=9)],
            "pending",
        ),
        # Another event's run of the same workflow is a separate question.
        (
            [run(5, conclusion="failure", wid=9), run(7, wid=9, event="schedule")],
            "fail",
        ),
    ],
)
def test_select_never_hides_a_failure_or_a_running_sibling(runs, expected):
    assert gr.reduce_state(gr.select(runs, SHA), [])[0] == expected


def test_select_keeps_refs_apart():
    # A green tag push on the merge commit must not hide main's failed push.
    main = run(5, conclusion="failure", wid=9)
    tag = run(7, wid=9, branch="v1.2.3")
    assert gr.reduce_state(gr.select([main, tag], SHA), [])[0] == "fail"
    assert (
        gr.reduce_state(gr.select([run(5, wid=9, branch=None)], SHA), [])[0] == "pass"
    )


def test_main_fewer_runs_than_total_count_is_4(tmp_path, capsys):
    rc, out, err = reduce_main(tmp_path, capsys, [page([run(1)], total=2)])
    assert (rc, out) == (4, "")
    assert "read 1 runs but total_count is 2" in err


def test_select_ignores_other_sha():
    kept = gr.select([run(1, conclusion="failure", sha=OLD), run(2)], SHA)
    assert [r["id"] for r in kept] == [2]


def test_select_unions_by_id():
    kept = gr.select([run(1), run(1), run(2)], SHA)
    assert [r["id"] for r in kept] == [1, 2]


@pytest.mark.parametrize(
    ("runs", "names", "expected"),
    [
        # Only the named workflow counts: an unnamed failure is ignored.
        (
            [run(1, name="Deploy"), run(2, conclusion="failure", name="Lint")],
            ["Deploy"],
            "pass",
        ),
        # A named workflow with no run yet is pending, never a pass.
        ([run(1, name="CI")], ["Deploy"], "pending"),
        ([run(1, name="CI")], ["CI", "Deploy"], "pending"),
        ([], ["Deploy"], "pending"),
        # ...but a named failure still beats a missing one.
        ([run(1, conclusion="failure", name="CI")], ["CI", "Deploy"], "fail"),
        ([run(1, name="CI"), run(2, name="Deploy")], ["CI", "Deploy"], "pass"),
    ],
)
def test_reduce_state_named_workflows(runs, names, expected):
    assert gr.reduce_state(gr.select(runs, SHA), names)[0] == expected


@pytest.mark.parametrize("event", ["workflow_run", "schedule", "dynamic"])
def test_an_unnamed_wait_needs_a_push_run(event):
    # Measured on main: only `workflow_run` follow-ons existed, all green, while
    # the merge's own CI had no run.
    green = run(1, name="retry", event=event)
    red = run(1, "completed", "failure", name="retry", event=event)
    result, detail = gr.reduce_state([green], [])
    assert result == "pending"
    assert detail[-1] == "no push run did work yet"
    assert gr.reduce_state([red], [])[0] == "fail"
    assert gr.reduce_state([green, run(2, name="CI")], [])[0] == "pass"
    # Named explicitly, any event is what was asked for.
    assert gr.reduce_state([green], ["retry"])[0] == "pass"


@pytest.mark.parametrize(
    ("wanted", "expected"),
    [
        ("deployment.yml", "pass"),
        (".github/workflows/deployment.yml", "pass"),
        ("v2.1 / production", "pass"),
        # GitHub reports the run-name, so the workflow's own name cannot match.
        ("Deployment", "pending"),
        ("yment.yml", "pending"),
    ],
)
@pytest.mark.parametrize("ref", ["", "@refs/heads/main"])
def test_named_workflow_matches_name_or_file(wanted, expected, ref):
    r = run(1, name="v2.1 / production")
    r["path"] = f".github/workflows/deployment.yml{ref}"
    assert gr.reduce_state([r], [wanted])[0] == expected


@pytest.mark.parametrize(
    "wanted", ["deploy.yml", ".github/workflows/deploy.yml", "deploy.yaml"]
)
def test_run_name_never_matches_a_file(wanted):
    # Another workflow's rendered run-name spells the deploy file's name.
    other = run(1, name="CI")
    other["name"] = wanted
    assert gr.reduce_state([other], [wanted]) == ("pending", [f"{wanted}:none"])


@pytest.mark.parametrize("conclusion", ["skipped", "neutral"])
def test_a_run_that_did_no_work_never_passes_alone(conclusion):
    # A workflow_run deploy skipped for Lint, before CI has triggered the real one.
    idle = run(1, conclusion=conclusion, name="Deploy", event="workflow_run")
    result, detail = gr.reduce_state([idle], ["Deploy"])
    assert result == "pending"
    assert detail[-1] == "no work done yet by Deploy"
    # Every named workflow needs its own run that worked.
    ci = run(2, name="CI")
    assert gr.reduce_state([idle, ci], ["CI", "Deploy"])[0] == "pending"
    assert gr.reduce_state([idle, ci], ["CI"])[0] == "pass"
    # Unnamed: the push run must have worked too.
    push = run(3, conclusion=conclusion, name="Lint")
    assert gr.reduce_state([push], [])[0] == "pending"
    assert gr.reduce_state([push, idle, ci], [])[0] == "pass"


def test_detail_names_missing_workflow():
    _, detail = gr.reduce_state(gr.select([run(1, name="CI")], SHA), ["CI", "Deploy"])
    assert detail == ["CI:completed/success", "Deploy:none"]


def test_clean_keeps_detail_one_line():
    assert gr.clean("a\nb\tc") == "a?b?c"


# --- reduce via main ------------------------------------------------------------


def test_main_reduce_pass(tmp_path, capsys):
    rc, out, _ = reduce_main(tmp_path, capsys, [page([run(1, name="CI")])])
    assert rc == 0
    assert kv(out) == {"result": "pass", "runs": "1", "detail": "CI:completed/success"}


def test_main_reduce_pending_detail_null_conclusion(tmp_path, capsys):
    rc, out, _ = reduce_main(
        tmp_path, capsys, [page([run(1, "queued", None, name="CI")])]
    )
    assert rc == 0
    assert kv(out)["result"] == "pending"
    assert kv(out)["detail"] == "CI:queued/-"


def test_main_reduce_no_runs_is_pending(tmp_path, capsys):
    rc, out, _ = reduce_main(tmp_path, capsys, [page([])])
    assert rc == 0
    assert kv(out) == {"result": "pending", "runs": "0", "detail": "-"}


def test_main_reduce_workflow_filter(tmp_path, capsys):
    rc, out, _ = reduce_main(
        tmp_path, capsys, [page([run(1, name="CI")])], "--workflow", "Deploy"
    )
    assert rc == 0
    assert kv(out)["result"] == "pending"
    assert kv(out)["detail"] == "Deploy:none"


def test_main_reduce_multi_page(tmp_path, capsys):
    pages = [page([run(1), run(2)], 3), page([run(3, conclusion="failure")], 3)]
    rc, out, _ = reduce_main(tmp_path, capsys, pages, size=2)
    assert rc == 0
    assert kv(out)["result"] == "fail"
    assert kv(out)["runs"] == "3"


def test_main_reduce_empty_page_after_full_one(tmp_path, capsys):
    rc, out, _ = reduce_main(
        tmp_path, capsys, [page([run(1), run(2)]), page([])], size=2
    )
    assert rc == 0
    assert kv(out)["result"] == "pass"


@pytest.mark.parametrize(
    ("pages", "size", "max_pages", "needle"),
    [
        ([page([run(1), run(2)])], 2, 1, "page cap hit"),
        ([page([run(1), run(2)])], 2, 10, "incomplete read"),
        ([page([run(1)]), page([run(2)])], 2, 10, "more pages follow"),
        ([page([run(1)]), page([run(2)])], 2, 1, "exceeds the 1-page cap"),
    ],
)
def test_main_reduce_incomplete_chain_is_3(
    tmp_path, capsys, pages, size, max_pages, needle
):
    rc, out, err = reduce_main(tmp_path, capsys, pages, size=size, max_pages=max_pages)
    assert rc == 3
    assert out == ""
    assert needle in err


# --- unreadable input: exit 3 ----------------------------------------------------

GARBAGE = [
    "<html>502 Bad Gateway</html>",
    "",
    "   \n",
    "[]",
    '"text"',
    "null",
    '{"message":"Bad credentials","documentation_url":"https://docs.github.com/rest","status":"401"}',
    '{"workflow_runs":[]}',  # total_count missing
    '{"total_count":0}',  # workflow_runs missing
    '{"total_count":"0","workflow_runs":[]}',
    '{"total_count":0,"workflow_runs":{}}',
    '{"total_count":true,"workflow_runs":[]}',
    '{"total_count":1,"workflow_runs":[7]}',
    "[" * 100000,
]


@pytest.mark.parametrize("doc", GARBAGE)
def test_main_garbage_is_3(tmp_path, capsys, doc):
    rc, out, err = reduce_main(tmp_path, capsys, [doc])
    assert rc == 3
    assert out == ""
    assert err.startswith("github-runs: ")


@pytest.mark.parametrize(
    "field",
    [
        "id",
        "workflow_id",
        "name",
        "path",
        "head_sha",
        "event",
        "head_branch",
        "status",
        "conclusion",
    ],
)
def test_main_missing_field_is_3(tmp_path, capsys, field):
    r = run(1)
    del r[field]
    rc, out, err = reduce_main(tmp_path, capsys, [page([r])])
    assert rc == 3
    assert f"missing field '{field}'" in err


@pytest.mark.parametrize(
    ("field", "value"),
    [
        ("id", "1"),
        ("id", True),
        ("id", None),
        ("workflow_id", 1.5),
        ("name", 3),
        ("head_sha", None),
        ("status", None),
        ("conclusion", 0),
    ],
)
def test_main_wrong_type_is_3(tmp_path, capsys, field, value):
    r = run(1)
    r[field] = value
    rc, _, err = reduce_main(tmp_path, capsys, [page([r])])
    assert rc == 3
    assert f"field '{field}'" in err


def test_main_unknown_conclusion_is_3(tmp_path, capsys):
    rc, _, err = reduce_main(tmp_path, capsys, [page([run(1, conclusion="brand_new")])])
    assert rc == 3
    assert "unknown conclusion" in err


def test_main_missing_file_is_3(tmp_path, capsys):
    rc = gr.main(["reduce", "--sha", SHA, "--chain", str(tmp_path / "nope.json")])
    assert rc == 3


def test_main_unexpected_exception_is_3(monkeypatch, capsys):
    def boom(_args):
        raise KeyError("x")

    monkeypatch.setattr(gr, "cmd_rows", boom)
    assert gr.main(["rows", "--page-size", "1", "f"]) == 3
    assert "unexpected error" in capsys.readouterr().err


# --- rows -----------------------------------------------------------------------


@pytest.mark.parametrize(("n", "size", "full"), [(0, 2, "0"), (1, 2, "0"), (2, 2, "1")])
def test_main_rows(tmp_path, capsys, n, size, full):
    f = write(tmp_path, "p.json", page([run(i) for i in range(1, n + 1)]))
    assert gr.main(["rows", "--page-size", str(size), f]) == 0
    assert kv(capsys.readouterr().out) == {"rows": str(n), "full": full}


def test_main_rows_error_body_is_3(tmp_path, capsys):
    f = write(tmp_path, "p.json", {"message": "Bad credentials", "status": "401"})
    assert gr.main(["rows", "--page-size", "100", f]) == 3
    assert "Bad credentials" in capsys.readouterr().err


# --- usage: exit 2 ----------------------------------------------------------------


@pytest.mark.parametrize(
    "argv",
    [
        [],
        ["bogus"],
        ["rows", "f"],
        ["rows", "--page-size", "0", "f"],
        ["rows", "--page-size", "²", "f"],
        ["rows", "--page-size", "9" * 5000, "f"],
        ["rows", "--page-size", "1", "f", "g"],
        ["reduce", "--chain", "f"],
        ["reduce", "--sha", "A" * 40, "--chain", "f"],
        ["reduce", "--sha", SHA + "\n", "--chain", "f"],
        ["reduce", "--sha", SHA],
        ["reduce", "--sha", SHA, "--chain", "f", "--chain", "g"],
        ["reduce", "--sha", SHA, "--chain", "f,,g"],
        ["reduce", "--sha", SHA, "--workflow", "", "--chain", "f"],
        ["reduce", "--sha", SHA, "--max-pages", "0", "--chain", "f"],
        ["reduce", "--sha", SHA, "--chain", "f", "extra"],
        ["reduce", "--sha", SHA, "--bogus", "x", "--chain", "f"],
        ["reduce", "--sha"],
    ],
)
def test_main_usage_is_2(argv, capsys):
    assert gr.main(argv) == 2
    capsys.readouterr()


def test_main_help_is_0(capsys):
    assert gr.main(["--help"]) == 0
    assert "Usage" in capsys.readouterr().out


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        ("a\ufe0fb", "a\ufe0fb"),  # one after a visible character stays
        ("a\ufe0f\ufe00b", "a??b"),
        ("a\u2800b\u2800\u034fc", "a\u2800b??c"),  # so does one filler, not a run
        ("a\U000e0100b\U000e01efc", "a?b?c"),
        ("\ufe0fa\n\ufe0f", "?a??"),
    ],
)
def test_clean_replaces_hidden_selectors(text, expected):
    assert gr.clean(text) == expected
