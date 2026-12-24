"""Unit tests for plugins/workflow/scripts/gitlab-batch.py (#1434).

Every parse of merge-when-green.sh and wait-merged-batch.sh lives in this tool.
Its contract: a batch line that cannot be trusted is exit 2, unreadable JSON is
exit 3, and neither is ever "still waiting". The two tools' own CLI contract
(stubbed glab) lives in tests/validate-waiters.sh.
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys

import pytest
from conftest import load_tool

gb = load_tool("plugins/workflow/scripts/gitlab-batch.py")

SHA = "a" * 40
OTHER = "b" * 40
MERGE = "c" * 40
SQUASH = "d" * 40


def kv(stdout: str) -> dict[str, str]:
    return dict(line.split("=", 1) for line in stdout.splitlines())


def write(tmp_path, name, doc):
    path = tmp_path / name
    path.write_bytes((doc if isinstance(doc, str) else json.dumps(doc)).encode())
    return str(path)


def mr(state="opened", sha=SHA, status="mergeable", merge=None, squash=None):
    return {
        "state": state,
        "sha": sha,
        "detailed_merge_status": status,
        "target_branch": "release/1",
        "merge_commit_sha": merge,
        "squash_commit_sha": squash,
    }


# --- entries -------------------------------------------------------------------


def test_entries_mr_encodes_the_project():
    text = f"g/sub/app 7 {SHA}\n42\t8   {OTHER}\n"
    assert gb.parse_entries(text, "mr") == [
        ("g/sub/app", "g%2Fsub%2Fapp", "7", SHA),
        ("42", "42", "8", OTHER),
    ]


def test_entries_sha_and_missing_final_newline():
    assert gb.parse_entries(f"g/a {SHA}", "sha") == [("g/a", "g%2Fa", SHA)]


@pytest.mark.parametrize(
    ("line", "reason"),
    [
        ("", "blank line"),
        ("   ", "blank line"),
        (f"g/a 7 {SHA}\r", "carriage return"),
        (f" g/a 7 {SHA}", "field(s)"),
        ("g/a 7", "field(s)"),
        (f"g/a 7 {SHA} x", "field(s)"),
        (f"a 7 {SHA}", "project must be"),
        (f"g/a?x=1 7 {SHA}", "project must be"),
        (f"g/../a 7 {SHA}", "project must be"),
        (f"g/a/ 7 {SHA}", "project must be"),
        (f"g/a 0 {SHA}", "mr must be"),
        (f"g/a !7 {SHA}", "mr must be"),
        (f"g/a ² {SHA}", "mr must be"),
        (f"g/a 7 {SHA[:39]}", "sha must be"),
        (f"g/a 7 {SHA.upper()}", "sha must be"),
        (f"G/A 1 {OTHER}", "duplicates line 1"),
    ],
)
def test_entries_bad_line_is_named(line, reason):
    with pytest.raises(gb.UsageError) as err:
        gb.parse_entries(f"g/a 1 {SHA}\n{line}\ng/b 2 {SHA}\n", "mr")
    assert f"line 2: {reason}" in str(err.value) or (
        "line 2:" in str(err.value) and reason in str(err.value)
    )


def test_entries_reports_every_bad_line():
    with pytest.raises(gb.UsageError) as err:
        gb.parse_entries("x\n\ny\n", "sha")
    assert all(f"line {n}:" in str(err.value) for n in (1, 2, 3))


def test_entries_same_project_two_merges_is_not_a_duplicate():
    assert len(gb.parse_entries(f"g/a {SHA}\ng/a {OTHER}\n", "sha")) == 2


def test_entries_cli(tmp_path, run_main):
    good = write(tmp_path, "good", f"g/a 7 {SHA}\n")
    assert run_main(gb, ["entries", "--kind", "mr", good])[:2] == (
        0,
        f"g/a g%2Fa 7 {SHA}\n",
    )
    crlf = write(tmp_path, "crlf", f"g/a 7 {SHA}\r\n")
    for argv in (
        ["entries", "--kind", "mr", crlf],
        ["entries", "--kind", "mr", write(tmp_path, "empty", "")],
        ["entries", "--kind", "mr", str(tmp_path / "missing")],
        ["entries", "--kind", "nope", good],
        ["entries", good],
    ):
        rc, out, err = run_main(gb, argv)
        assert (rc, out) == (2, ""), argv
        assert err


# --- mr / accepted ---------------------------------------------------------------


@pytest.mark.parametrize(
    ("doc", "want"),
    [
        (mr(), {"state": "open", "gate": "ready", "target": "release%2F1"}),
        (mr(status="conflict"), {"state": "open", "gate": "blocked"}),
        (mr(status="not_approved"), {"state": "open", "gate": "blocked"}),
        (mr(status="checking"), {"state": "open", "gate": "wait"}),
        # A status GitLab adds later is never merged on.
        (mr(status="brand new"), {"gate": "wait", "status": "brand_new"}),
        (mr(sha=OTHER), {"state": "moved", "head": OTHER, "landed": "-"}),
        (mr("closed"), {"state": "closed"}),
        (mr("closed", OTHER), {"state": "closed"}),
        (mr("locked"), {"state": "locked"}),
        (
            mr("merged", merge=MERGE, squash=SQUASH),
            {"state": "merged", "landed": MERGE},
        ),
        (mr("merged", squash=SQUASH), {"state": "merged", "landed": SQUASH}),
        (mr("merged"), {"state": "merged", "landed": SHA}),
        (mr("merged", OTHER, merge=MERGE), {"state": "moved", "landed": MERGE}),
    ],
)
def test_mr_states(doc, want, tmp_path, run_main):
    rc, out, _ = run_main(gb, ["mr", "--sha", SHA, write(tmp_path, "mr", doc)])
    assert rc == 0
    got = kv(out)
    assert {k: got[k] for k in want} == want


@pytest.mark.parametrize(
    "doc",
    [
        "",
        "<html>",
        [],
        {"message": "401 Unauthorized"},
        {**mr(), "state": "reopened"},
        {**mr(), "sha": None},
        {k: v for k, v in mr().items() if k != "detailed_merge_status"},
        {k: v for k, v in mr().items() if k != "target_branch"},
        {k: v for k, v in mr("merged").items() if k != "merge_commit_sha"},
        {**mr("merged"), "merge_commit_sha": "abc"},
    ],
)
def test_mr_unreadable_is_exit_3(doc, tmp_path, run_main):
    rc, out, _ = run_main(gb, ["mr", "--sha", SHA, write(tmp_path, "mr", doc)])
    assert (rc, out) == (3, "")


def test_mr_needs_a_full_sha(tmp_path, run_main):
    path = write(tmp_path, "mr", mr())
    assert run_main(gb, ["mr", path])[0] == 2
    assert run_main(gb, ["mr", "--sha", SHA[:12], path])[0] == 2


@pytest.mark.parametrize(
    ("doc", "want"),
    [
        (mr("merged", merge=MERGE), {"state": "merged", "landed": MERGE}),
        # Automatic rebase rewrites the head while merging.
        (mr("merged", OTHER), {"state": "merged", "landed": OTHER}),
        (mr(), {"state": "unknown", "landed": "-"}),
        (mr("locked"), {"state": "unknown", "landed": "-"}),
    ],
)
def test_accepted(doc, want, tmp_path, run_main):
    rc, out, _ = run_main(gb, ["accepted", write(tmp_path, "put", doc)])
    assert (rc, kv(out)) == (0, want)


def test_accepted_unreadable_is_exit_3(tmp_path, run_main):
    for doc in ("<html>", {"message": "405"}):
        assert run_main(gb, ["accepted", write(tmp_path, "put", doc)])[0] == 3


# --- project / settled / deploy ----------------------------------------------------


def test_project(tmp_path, run_main):
    path = write(tmp_path, "p", {"default_branch": "release/1"})
    assert run_main(gb, ["project", path])[:2] == (0, "branch=release%2F1\n")
    for doc in ({"default_branch": None}, {"default_branch": ""}, {}, []):
        assert run_main(gb, ["project", write(tmp_path, "p", doc)])[0] == 3


def pl(pid, status, sha=SHA):
    return {"id": pid, "sha": sha, "ref": "main", "status": status}


PAGING = ["--page-size", "2", "--max-pages", "3"]


@pytest.mark.parametrize(
    ("pipelines", "result", "ids"),
    [
        ([], "pending", ""),
        ([pl(1, "success", OTHER)], "pending", ""),
        ([pl(1, "success")], "pass", "1"),
        ([pl(1, "skipped")], "skipped", "1"),
        ([pl(1, "skipped"), pl(2, "success")], "pass", "1,2"),
        ([pl(1, "canceled")], "fail", "1"),
        ([pl(1, "manual")], "manual", "1"),
        ([pl(1, "manual"), pl(2, "success")], "manual", "1,2"),
        ([pl(1, "manual"), pl(2, "failed")], "fail", "1,2"),
        ([pl(1, "manual"), pl(2, "running")], "pending", "1,2"),
        # Every pipeline counts, even two on one ref.
        ([pl(1, "failed"), pl(2, "success")], "fail", "1,2"),
        ([pl(1, "failed"), pl(2, "running")], "pending", "1,2"),
    ],
)
def test_settled(pipelines, result, ids, tmp_path, run_main):
    chain = write(tmp_path, "p1", pipelines)
    if len(pipelines) == 2:  # a full page needs a short one after it
        chain += "," + write(tmp_path, "p2", [])
    rc, out, _ = run_main(gb, ["settled", "--sha", SHA, *PAGING, "--chain", chain])
    assert rc == 0
    assert (kv(out)["result"], kv(out)["ids"]) == (result, ids)


def test_settled_incomplete_chain_is_exit_3(tmp_path, run_main):
    full = write(tmp_path, "p1", [pl(1, "success"), pl(2, "success")])
    rc, out, _ = run_main(gb, ["settled", "--sha", SHA, *PAGING, "--chain", full])
    assert (rc, out) == (3, "")


MRE = "merge_request_event"
TRAIN = "refs/merge-requests/7/train"


def src(pid, status, source="push", sha=SHA):
    return {**pl(pid, status, sha), "source": source}


@pytest.mark.parametrize(
    ("pipelines", "head", "result"),
    [
        ([], None, "pending"),
        ([src(1, "success")], None, "pass"),
        ([src(1, "running")], None, "pending"),
        ([src(1, "skipped")], None, "skipped"),
        ([src(1, "skipped")], pl(9, "success", OTHER), "skipped"),
        ([src(1, "skipped"), src(2, "success", "web")], None, "pass"),
        # A re-run of the same kind replaces a failure; another source does not.
        ([src(1, "failed"), src(2, "success")], None, "pass"),
        ([src(1, "failed"), src(2, "success", "schedule")], None, "fail"),
        ([src(1, "failed", "api"), src(2, "success", "api")], None, "fail"),
        (
            [src(1, "failed", MRE), src(2, "success", MRE)],
            None,
            "pass",
        ),
        # Nor does a success on another ref.
        ([{**src(1, "failed"), "ref": "dev"}, src(2, "success")], None, "fail"),
        # A merge-train run on SHA itself counts here; the CI wait drops it (#1701).
        ([src(1, "success"), {**src(2, "failed", MRE), "ref": TRAIN}], None, "fail"),
        # A skipped run replaces nothing.
        ([src(1, "failed"), src(2, "skipped"), src(3, "success", "web")], None, "fail"),
        # Merged-results: head_pipeline is on a synthetic commit.
        ([src(1, "success")], pl(9, "failed", OTHER), "fail"),
        ([src(1, "success")], pl(9, "running", OTHER), "pending"),
        ([src(1, "success")], pl(9, "success", OTHER), "pass"),
        ([src(9, "failed", sha=OTHER)], pl(9, "success", OTHER), "pending"),
        # The previous head's failure, before this head's own have finished.
        ([src(1, "running")], pl(9, "failed", OTHER), "pending"),
        # Already counted, or replaced, through the lists.
        ([src(1, "failed"), src(2, "success")], pl(1, "failed"), "pass"),
        # Listed, but the MR read says otherwise: never a pass, never final.
        ([src(1, "success")], pl(1, "success"), "pass"),
        ([src(1, "success")], pl(1, "running"), "pending"),
        ([src(1, "success")], pl(1, "failed"), "pending"),
        ([src(1, "success"), src(2, "success", "web")], pl(1, "canceled"), "pending"),
    ],
)
def test_green(pipelines, head, result, tmp_path, run_main):
    doc = write(tmp_path, "mr", {"head_pipeline": head})
    argv = ["green", "--sha", SHA, "--mr", doc, "--page-size", "9", "--max-pages", "3"]
    argv += ["--chain", write(tmp_path, "p", pipelines)]
    rc, out, _ = run_main(gb, argv)
    assert (rc, kv(out)["result"]) == (0, result)


@pytest.mark.parametrize(
    ("doc", "page"),
    [
        ({}, [src(1, "success")]),
        ({"head_pipeline": {"id": 1}}, [src(1, "success")]),
        ({"head_pipeline": None}, [pl(1, "success")]),
    ],
)
def test_green_missing_field_is_exit_3(doc, page, tmp_path, run_main):
    argv = ["green", "--sha", SHA, "--mr", write(tmp_path, "mr", doc), *PAGING]
    rc, out, _ = run_main(gb, [*argv, "--chain", write(tmp_path, "p", page)])
    assert (rc, out) == (3, "")


TARGET = "e" * 40


@pytest.mark.parametrize(
    ("source", "pipelines", "head", "result"),
    [
        # Built from SHA: it counts on its own.
        (SHA, [src(1, "success", MRE, MERGE)], None, "pass"),
        (SHA, [src(1, "success", MRE, MERGE)], pl(1, "success", MERGE), "pass"),
        (SHA, [src(1, "failed", MRE, MERGE)], None, "fail"),
        (SHA, [src(1, "running", MRE, MERGE)], None, "pending"),
        (SHA, [src(1, "skipped", MRE, MERGE)], None, "skipped"),
        # Beside SHA's own pipelines, both must be green.
        (SHA, [src(1, "success"), src(2, "failed", MRE, MERGE)], None, "fail"),
        (SHA, [src(1, "failed"), src(2, "success", MRE, MERGE)], None, "fail"),
        # Another merge commit as the head pipeline still withholds.
        (SHA, [src(1, "success", MRE, MERGE)], pl(2, "running", SQUASH), "pending"),
        # Built from an earlier head: it says nothing about SHA.
        (OTHER, [src(1, "success", MRE, MERGE)], pl(1, "success", MERGE), "pending"),
        (OTHER, [src(1, "success"), src(2, "failed", MRE, MERGE)], None, "pass"),
    ],
)
def test_green_merged_results(source, pipelines, head, result, tmp_path, run_main):
    commit = write(tmp_path, "c", {"id": MERGE, "parent_ids": [TARGET, source]})
    argv = ["green", "--sha", SHA, "--page-size", "9", "--max-pages", "3"]
    argv += ["--mr", write(tmp_path, "mr", {"head_pipeline": head})]
    argv += ["--merge-commit", f"{MERGE}:{commit}"]
    argv += ["--chain", write(tmp_path, "p", pipelines)]
    rc, out, _ = run_main(gb, argv)
    assert (rc, kv(out)["result"]) == (0, result)


@pytest.mark.parametrize("older", ["failed", "running"])
def test_green_skipped_merge_commit_replaces_nothing(older, tmp_path, run_main):
    # The target moved: two merge commits of one head, the newer one skipped.
    rows = [
        src(1, "success"),
        src(2, older, MRE, SQUASH),
        src(3, "skipped", MRE, MERGE),
    ]
    argv = ["green", "--sha", SHA, "--page-size", "9", "--max-pages", "3"]
    argv += ["--mr", write(tmp_path, "mr", {"head_pipeline": None})]
    for c in (MERGE, SQUASH):
        path = write(tmp_path, c, {"id": c, "parent_ids": [TARGET, SHA]})
        argv += ["--merge-commit", f"{c}:{path}"]
    out = run_main(gb, [*argv, "--chain", write(tmp_path, "p", rows)])[1]
    assert kv(out)["result"] == ("fail" if older == "failed" else "pending")


def test_green_summary_is_sanitized(tmp_path, run_main):
    page = [{**src(1, "failed"), "ref": "x,state=merged\u202e"}]
    argv = ["green", "--sha", SHA, *PAGING, "--chain", write(tmp_path, "p", page)]
    doc = write(tmp_path, "mr", {"head_pipeline": None})
    out = run_main(gb, [*argv, "--mr", doc])[1]
    assert kv(out)["summary"] == "1:x_state_merged_:failed"


def job(name, status, stage="deploy"):
    return {"name": name, "stage": stage, "status": status}


@pytest.mark.parametrize(
    ("statuses", "want"),
    [
        ([], "none"),
        (["success"], "success"),
        (["success", "skipped"], "skipped"),
        (["skipped", "manual"], "manual"),
        (["manual", "running"], "running"),
        (["success", "some_future_status"], "running"),
        (["running", "failed"], "failed"),
        (["success", "canceled"], "failed"),
    ],
)
def test_deploy_state(statuses, want):
    assert gb.deploy_state([job("d", s) for s in statuses]) == want


def test_deploy_selects_by_stage_or_name(tmp_path, run_main):
    one = write(tmp_path, "j1", [job("unit", "failed", "test")])
    two = write(tmp_path, "j2", [job("go live", "success", "release")])
    argv = ["deploy", *PAGING, "--chain", one, "--chain", two]
    rc, out, _ = run_main(gb, [*argv, "--stage", "deploy", "--job", "go live"])
    assert (rc, kv(out)) == (0, {"deploy": "success", "jobs": "go_live:success"})
    out = run_main(gb, [*argv, "--stage", "deploy", "--stage", "test"])[1]
    assert kv(out)["deploy"] == "failed"


def test_deploy_named_job_that_is_absent_is_not_success(tmp_path, run_main):
    path = write(tmp_path, "j", [job("d1", "success")])
    argv = ["deploy", "--stage", "deploy", "--job", "d2", *PAGING, "--chain", path]
    assert kv(run_main(gb, argv)[1]) == {
        "deploy": "none",
        "jobs": "d1:success,d2:absent",
    }


def test_deploy_unreadable_is_exit_3(tmp_path, run_main):
    for doc in ({"message": "404"}, [{"name": "d", "stage": "deploy"}], ["x"]):
        path = write(tmp_path, "j", doc)
        argv = ["deploy", "--stage", "deploy", *PAGING, "--chain", path]
        assert run_main(gb, argv)[0] == 3


# --- the CLI's exit codes ------------------------------------------------------------


def test_deploy_incomplete_chain_is_exit_3(tmp_path, run_main):
    full = write(tmp_path, "j", [job("d1", "success"), job("d2", "success")])
    argv = ["deploy", "--stage", "deploy", *PAGING, "--chain", full]
    assert run_main(gb, argv)[:2] == (3, "")


def test_text_from_gitlab_stays_one_token():
    assert gb.token("a b\nstate=merged") == "a_b_state_merged"
    assert gb.token("") == "-"


def test_usage_exits(run_main):
    assert run_main(gb, [])[0] == 2
    assert run_main(gb, ["--help"])[0] == 0
    assert run_main(gb, ["nope"])[0] == 2
    assert run_main(gb, ["mr", "--sha", SHA])[0] == 2
    assert run_main(gb, ["settled", "--sha", SHA])[0] == 2


def test_an_unexpected_error_is_exit_3(monkeypatch, run_main):
    monkeypatch.setitem(gb.COMMANDS, "mr", lambda args: 1 / 0)
    rc, _, err = run_main(gb, ["mr"])
    assert rc == 3
    assert "unexpected error" in err


def test_a_missing_sibling_is_exit_3(tmp_path):
    alone = shutil.copy(gb.__file__, tmp_path)
    run = subprocess.run(
        [sys.executable, "-I", alone, "mr"], capture_output=True, text=True
    )
    assert run.returncode == 3
    assert "cannot load gitlab-pipelines.py" in run.stderr
