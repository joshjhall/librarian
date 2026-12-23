"""Unit tests for plugins/workflow/scripts/gitlab-pipelines.py (#1432).

The reducer is the only place ci-wait-gitlab.sh parses glab JSON, so its
contract is: every unreadable input is exit 3, never pending. The waiter's own
CLI contract and end-to-end paths (stubbed glab) live in
tests/validate-ci-wait-gitlab.sh.
"""

from __future__ import annotations

import json

import pytest
from conftest import load_tool

gp = load_tool("plugins/workflow/scripts/gitlab-pipelines.py")

HEAD = "a" * 40
OLD = "b" * 40
BRANCH = "feature/x"
MR_REF = "refs/merge-requests/7/head"
MERGE_REF = "refs/merge-requests/7/merge"
MERGE_C = "c" * 40
TARGET = "d" * 40


def pl(pid, status, ref=BRANCH, sha=HEAD):
    return {"id": pid, "sha": sha, "ref": ref, "status": status}


def kv(stdout: str) -> dict[str, str]:
    return dict(line.split("=", 1) for line in stdout.splitlines())


def write(tmp_path, name, doc):
    path = tmp_path / name
    path.write_text(doc if isinstance(doc, str) else json.dumps(doc))
    return str(path)


# --- reduce_state / select ----------------------------------------------------


@pytest.mark.parametrize(
    ("pipelines", "expected"),
    [
        ([], "pending"),
        ([pl(1, "success")], "pass"),
        ([pl(1, "skipped")], "pass"),
        ([pl(1, "failed")], "fail"),
        ([pl(1, "canceled")], "fail"),
        ([pl(1, "running")], "pending"),
        ([pl(1, "created")], "pending"),
        ([pl(1, "manual")], "pending"),
        ([pl(1, "some_future_status")], "pending"),
        # Two pipelines for one sha (push + MR event): BOTH must be green.
        ([pl(1, "success"), pl(2, "running", MR_REF)], "pending"),
        ([pl(1, "success"), pl(2, "failed", MR_REF)], "fail"),
        # A failure beats pending.
        ([pl(1, "running"), pl(2, "failed", MR_REF)], "fail"),
        ([pl(1, "success"), pl(2, "success", MR_REF)], "pass"),
    ],
)
def test_reduce_state(pipelines, expected):
    assert gp.reduce_state(gp.select(pipelines, HEAD)) == expected


def test_select_ignores_older_sha():
    kept = gp.select([pl(1, "failed", sha=OLD), pl(2, "success")], HEAD)
    assert [p["id"] for p in kept] == [2]


def test_select_only_older_sha_is_no_pipeline_yet():
    assert gp.select([pl(1, "success", sha=OLD)], HEAD) == []


def test_select_latest_per_ref_supersedes_rerun():
    kept = gp.select([pl(5, "failed"), pl(9, "success")], HEAD)
    assert [(p["id"], p["status"]) for p in kept] == [(9, "success")]


def test_select_unions_by_id():
    kept = gp.select(
        [pl(3, "success"), pl(3, "success"), pl(4, "running", MR_REF)], HEAD
    )
    assert [p["id"] for p in kept] == [3, 4]


def test_summary():
    assert gp.summary([]) == "-"
    assert gp.summary([pl(1, "success"), pl(2, "running", MR_REF)]) == (
        f"1:{BRANCH}:success,2:{MR_REF}:running"
    )


# --- head -----------------------------------------------------------------------


def test_head_prints_sha(tmp_path, run_main):
    f = write(tmp_path, "mr.json", {"iid": 7, "sha": HEAD})
    rc, out, _ = run_main(gp, ["head", f])
    assert (rc, kv(out)) == (0, {"sha": HEAD})


@pytest.mark.parametrize(
    "doc",
    [
        "{not json",
        "",
        "[]",
        {"iid": 7},
        {"sha": None},
        {"sha": "short"},
        {"message": "401 Unauthorized"},
    ],
)
def test_head_unreadable_is_exit_3(tmp_path, run_main, doc):
    f = write(tmp_path, "mr.json", doc)
    rc, out, err = run_main(gp, ["head", f])
    assert rc == 3
    assert out == ""
    assert "gitlab-pipelines:" in err


# --- reduce CLI -----------------------------------------------------------------


def reduce(run_main, *chains, extra=()):
    argv = ["reduce", "--sha", HEAD, *extra]
    for c in chains:
        argv += ["--chain", ",".join(c)]
    return run_main(gp, argv)


def test_reduce_two_chains(tmp_path, run_main):
    a = write(
        tmp_path, "mrp.json", [pl(2, "success", MR_REF), pl(1, "failed", sha=OLD)]
    )
    b = write(tmp_path, "shap.json", [pl(3, "success")])
    rc, out, _ = reduce(run_main, [a], [b])
    assert rc == 0
    assert kv(out) == {
        "result": "pass",
        "pipelines": "2",
        "summary": f"2:{MR_REF}:success,3:{BRANCH}:success",
    }


@pytest.mark.parametrize(
    ("doc", "needle"),
    [
        ("not json at all", "not JSON"),
        ("", "empty response"),
        ({"message": "401 Unauthorized"}, "expected a JSON array"),
        ([{"id": 1, "sha": HEAD, "ref": BRANCH}], "missing field 'status'"),
        ([{"id": 1, "sha": HEAD, "status": "success"}], "missing field 'ref'"),
        ([{"id": "1", "sha": HEAD, "ref": BRANCH, "status": "success"}], "is str"),
        ([{"id": True, "sha": HEAD, "ref": BRANCH, "status": "success"}], "is bool"),
        ([["not", "an", "object"]], "expected an object"),
    ],
)
def test_reduce_unreadable_is_exit_3(tmp_path, run_main, doc, needle):
    f = write(tmp_path, "p.json", doc)
    rc, out, err = reduce(run_main, [f])
    assert rc == 3, "an unreadable answer must be a tool error, never pending"
    assert out == ""
    assert needle in err


def test_reduce_missing_file_is_exit_3(tmp_path, run_main):
    rc, _, err = reduce(run_main, [str(tmp_path / "absent.json")])
    assert rc == 3
    assert "cannot read" in err


# --- merged-results pipelines (#1451) ---------------------------------------------


def merge_commit(*parents, sha=MERGE_C):
    return {"id": sha, "parent_ids": list(parents)}


@pytest.mark.parametrize(
    ("commit", "expected"),
    [
        (merge_commit(TARGET, HEAD), True),
        # Built for an earlier head.
        (merge_commit(TARGET, OLD), False),
        # The head as FIRST parent is the target side, not the merged source.
        (merge_commit(HEAD, OLD), False),
    ],
)
def test_merges_head(commit, expected):
    assert gp.merges_head(commit, MERGE_C, HEAD, "c") is expected


def merge_ref(run_main, chain, mr="7", extra=()):
    argv = ["merge-ref", "--mr", mr, "--sha", HEAD, "--chain", chain, *extra]
    return run_main(gp, argv)


@pytest.mark.parametrize(
    ("pipelines", "expected"),
    [
        ([], "-"),
        ([pl(1, "success"), pl(2, "success", MR_REF)], "-"),
        ([pl(9, "success", MERGE_REF, MERGE_C), pl(5, "failed", MERGE_REF, OLD)], "c"),
        ([pl(5, "success", MERGE_REF, MERGE_C), pl(9, "failed", MERGE_REF, OLD)], "b"),
        # Another MR's merge ref, and this MR's train, are not this MR's result.
        ([pl(9, "success", "refs/merge-requests/77/merge", MERGE_C)], "-"),
        ([pl(9, "success", "refs/merge-requests/7/train", MERGE_C)], "-"),
    ],
)
def test_merge_ref(tmp_path, run_main, pipelines, expected):
    rc, out, _ = merge_ref(run_main, write(tmp_path, "p.json", pipelines))
    want = expected if expected == "-" else expected * 40
    assert (rc, kv(out)) == (0, {"merge_sha": want})


def test_merge_ref_walks_back_to_the_heads_commit(tmp_path, run_main):
    # Newest pipeline first; a commit with two pipelines is read once.
    newer, older = "e" * 40, "f" * 40
    rows = [(9, newer), (8, newer), (5, MERGE_C), (4, older)]
    f = write(tmp_path, "p.json", [pl(i, "success", MERGE_REF, c) for i, c in rows])
    parents = {newer: OLD, MERGE_C: HEAD, older: HEAD}
    asked, extra = [], []
    for _ in rows:
        rc, out, _ = merge_ref(run_main, f, extra=extra)
        assert rc == 0
        sha = kv(out)["merge_sha"]
        if sha == "-":
            break
        asked.append(sha)
        doc = merge_commit(TARGET, parents[sha], sha=sha)
        extra += ["--merge-commit", f"{sha}:{write(tmp_path, sha, doc)}"]
    assert asked == [newer, MERGE_C]


@pytest.mark.parametrize(
    ("statuses", "want"),
    [(["skipped"], "f" * 40), (["skipped", "failed"], "-"), (["success"], "-")],
)
def test_merge_ref_reads_past_a_skipped_tied_commit(tmp_path, run_main, statuses, want):
    rows = [pl(9 - i, s, MERGE_REF, MERGE_C) for i, s in enumerate(statuses)]
    f = write(tmp_path, "p.json", [*rows, pl(4, "failed", MERGE_REF, "f" * 40)])
    c = write(tmp_path, "c.json", merge_commit(TARGET, HEAD))
    out = merge_ref(run_main, f, extra=("--merge-commit", f"{MERGE_C}:{c}"))[1]
    assert kv(out) == {"merge_sha": want}


def test_merge_ref_is_bounded(tmp_path, run_main):
    shas = [f"{i:040x}" for i in range(gp.MAX_MERGE_COMMITS + 1)]
    rows = [pl(100 - i, "success", MERGE_REF, c) for i, c in enumerate(shas)]
    f = write(tmp_path, "p.json", rows)
    extra = []
    for sha in shas[:-1]:
        assert kv(merge_ref(run_main, f, extra=extra)[1]) == {"merge_sha": sha}
        doc = merge_commit(TARGET, OLD, sha=sha)
        extra += ["--merge-commit", f"{sha}:{write(tmp_path, sha, doc)}"]
    assert kv(merge_ref(run_main, f, extra=extra)[1]) == {"merge_sha": "-"}


@pytest.mark.parametrize("value", ["c.json", f"{MERGE_C}:", "short:c.json"])
def test_merge_commit_flag_shape_is_exit_2(tmp_path, run_main, value):
    f = write(tmp_path, "p.json", [])
    for run in (merge_ref, lambda m, c, extra: reduce(m, [c], extra=extra)):
        rc, out, err = run(run_main, f, extra=("--merge-commit", value))
        assert (rc, out) == (2, "")
        assert "COMMIT:FILE" in err


def test_merge_ref_needs_sha(tmp_path, run_main):
    f = write(tmp_path, "p.json", [])
    assert run_main(gp, ["merge-ref", "--mr", "7", "--chain", f])[0] == 2


def test_reduce_older_pipeline_of_the_current_head(tmp_path, run_main):
    # #1698: the higher id belongs to an earlier head, the red one to this head.
    newer = "e" * 40
    rows = [
        pl(1, "success"),
        pl(9, "success", MERGE_REF, newer),
        pl(5, "failed", MERGE_REF, MERGE_C),
    ]
    extra = []
    for sha, source in ((newer, OLD), (MERGE_C, HEAD)):
        path = write(tmp_path, sha, merge_commit(TARGET, source, sha=sha))
        extra += ["--merge-commit", f"{sha}:{path}"]
    rc, out, _ = reduce(run_main, [write(tmp_path, "p.json", rows)], extra=extra)
    assert rc == 0
    assert (kv(out)["result"], kv(out)["pipelines"]) == ("fail", "2")


def test_reduce_skipped_merge_commit_supersedes_an_older_failure(tmp_path, run_main):
    # Deliberately looser than `gitlab-batch.py green`, where a skipped run
    # replaces nothing: the wait takes the latest pipeline per ref, whatever it is.
    newer = "e" * 40
    rows = [
        pl(1, "success"),
        pl(5, "failed", MERGE_REF, MERGE_C),
        pl(9, "skipped", MERGE_REF, newer),
    ]
    extra = []
    for sha in (newer, MERGE_C):
        path = write(tmp_path, sha, merge_commit(TARGET, HEAD, sha=sha))
        extra += ["--merge-commit", f"{sha}:{path}"]
    rc, out, _ = reduce(run_main, [write(tmp_path, "p.json", rows)], extra=extra)
    assert (rc, kv(out)["result"]) == (0, "pass")
    assert f"{MERGE_REF}:skipped" in kv(out)["summary"]
    assert "failed" not in kv(out)["summary"]


def test_merge_ref_bad_sha_is_exit_3(tmp_path, run_main):
    f = write(tmp_path, "p.json", [pl(1, "success", MERGE_REF, "../../user")])
    rc, out, err = merge_ref(run_main, f)
    assert (rc, out) == (3, "")
    assert "not a 40-char hex commit" in err


@pytest.mark.parametrize(
    ("source", "status", "result", "count"),
    [
        (HEAD, "success", "pass", "2"),
        (HEAD, "failed", "fail", "2"),
        (HEAD, "running", "pending", "2"),
        (OLD, "failed", "pass", "1"),
    ],
)
def test_reduce_merge_commit(tmp_path, run_main, source, status, result, count):
    # Pipeline 2 is an earlier failed run on the same merge commit: when the
    # commit is tied, the newer run must supersede it.
    f = write(
        tmp_path,
        "p.json",
        [
            pl(1, "success"),
            pl(2, "failed", MERGE_REF, MERGE_C),
            pl(3, status, MERGE_REF, MERGE_C),
        ],
    )
    c = write(tmp_path, "c.json", merge_commit(TARGET, source))
    rc, out, _ = reduce(run_main, [f], extra=("--merge-commit", f"{MERGE_C}:{c}"))
    assert rc == 0
    assert (kv(out)["result"], kv(out)["pipelines"]) == (result, count)


# --- merge-train pipelines (#1701) ------------------------------------------------

TRAIN_REF = "refs/merge-requests/7/train"


@pytest.mark.parametrize("status", ["failed", "running", "success"])
@pytest.mark.parametrize("sha", [MERGE_C, HEAD])
def test_reduce_mr_never_counts_its_train(tmp_path, run_main, status, sha):
    train = pl(9, status, TRAIN_REF, sha)
    green = write(tmp_path, "p.json", [pl(1, "success"), train])
    rc, out, _ = reduce(run_main, [green], extra=("--mr", "7"))
    assert (rc, kv(out)["result"], kv(out)["pipelines"]) == (0, "pass", "1")
    alone = write(tmp_path, "t.json", [train])
    rc, out, _ = reduce(run_main, [alone], extra=("--mr", "7"))
    assert (rc, kv(out)["result"], kv(out)["pipelines"]) == (0, "pending", "0")


@pytest.mark.parametrize("extra", [(), ("--mr", "77")])
def test_reduce_train_on_the_sha_counts_unless_it_is_the_mrs(tmp_path, run_main, extra):
    # Sha mode: a landed fast-forward commit may have only its train pipeline.
    f = write(tmp_path, "p.json", [pl(9, "failed", TRAIN_REF)])
    rc, out, _ = reduce(run_main, [f], extra=extra)
    assert (rc, kv(out)["result"], kv(out)["pipelines"]) == (0, "fail", "1")


def test_reduce_bad_mr_is_exit_2(tmp_path, run_main):
    f = write(tmp_path, "p.json", [])
    assert reduce(run_main, [f], extra=("--mr", "x"))[:2] == (2, "")


@pytest.mark.parametrize(
    ("doc", "needle"),
    [
        ("<html>", "not JSON"),
        ([], "expected a JSON object"),
        ({"message": "404 Commit Not Found"}, "missing field 'id'"),
        ({"id": MERGE_C}, "missing field 'parent_ids'"),
        ({"id": MERGE_C, "parent_ids": HEAD}, "is str"),
        (merge_commit(TARGET, None), "not a 40-char hex commit: None"),
        (merge_commit(TARGET, "short"), "not a 40-char hex commit"),
        (merge_commit(TARGET, HEAD, sha="x"), "not a 40-char hex commit"),
        # GitLab answered about another commit than the one asked for.
        (merge_commit(TARGET, HEAD, sha=OLD), f"asked for commit {MERGE_C}"),
        (merge_commit(HEAD), "has 1 parents"),
        (merge_commit(TARGET, OLD, HEAD), "has 3 parents"),
    ],
)
def test_reduce_unreadable_merge_commit_is_exit_3(tmp_path, run_main, doc, needle):
    f = write(tmp_path, "p.json", [pl(1, "success")])
    c = write(tmp_path, "c.json", doc)
    rc, out, err = reduce(run_main, [f], extra=("--merge-commit", f"{MERGE_C}:{c}"))
    assert (rc, out) == (3, "")
    assert needle in err


# --- pagination -----------------------------------------------------------------


def page(start, n, status="success", sha=OLD):
    return [pl(start + i, status, ref=f"r{start + i}", sha=sha) for i in range(n)]


def test_two_page_chain_reads_both_pages(tmp_path, run_main):
    # The head's failing pipeline sits on page 2: a one-page read would pass.
    p1 = write(tmp_path, "p1.json", page(100, 3))
    p2 = write(tmp_path, "p2.json", [pl(1, "failed")])
    rc, out, _ = reduce(run_main, [p1, p2], extra=["--page-size", "3"])
    assert rc == 0
    assert kv(out)["result"] == "fail"


def test_exactly_full_page_then_empty_page_is_complete(tmp_path, run_main):
    p1 = write(tmp_path, "p1.json", page(100, 2, sha=HEAD))
    p2 = write(tmp_path, "p2.json", [])
    rc, out, _ = reduce(run_main, [p1, p2], extra=["--page-size", "2"])
    assert (rc, kv(out)["result"], kv(out)["pipelines"]) == (0, "pass", "2")


def test_page_cap_hit_is_exit_3(tmp_path, run_main):
    p1 = write(tmp_path, "p1.json", page(100, 2))
    p2 = write(tmp_path, "p2.json", page(200, 2))
    rc, out, err = reduce(
        run_main, [p1, p2], extra=["--page-size", "2", "--max-pages", "2"]
    )
    assert rc == 3
    assert out == ""
    assert "page cap hit" in err


def test_single_full_page_is_incomplete(tmp_path, run_main):
    p1 = write(tmp_path, "p1.json", page(100, 2))
    rc, _, err = reduce(run_main, [p1], extra=["--page-size", "2", "--max-pages", "5"])
    assert rc == 3
    assert "incomplete read" in err


def test_short_page_before_the_last_is_exit_3(tmp_path, run_main):
    p1 = write(tmp_path, "p1.json", page(100, 1))
    p2 = write(tmp_path, "p2.json", [])
    rc, _, err = reduce(run_main, [p1, p2], extra=["--page-size", "2"])
    assert rc == 3
    assert "more pages follow" in err


def test_more_pages_than_cap_is_exit_3(tmp_path, run_main):
    files = [write(tmp_path, f"p{i}.json", page(i * 10, 2)) for i in range(3)]
    files.append(write(tmp_path, "last.json", []))
    rc, _, err = reduce(run_main, files, extra=["--page-size", "2", "--max-pages", "3"])
    assert rc == 3
    assert "exceeds the 3-page cap" in err


@pytest.mark.parametrize(("n", "full"), [(0, "0"), (2, "0"), (3, "1")])
def test_rows(tmp_path, run_main, n, full):
    f = write(tmp_path, "p.json", page(1, n))
    rc, out, _ = run_main(gp, ["rows", "--page-size", "3", f])
    assert (rc, kv(out)) == (0, {"rows": str(n), "full": full})


def test_rows_unreadable_is_exit_3(tmp_path, run_main):
    f = write(tmp_path, "p.json", "<html>502 Bad Gateway</html>")
    rc, _, _ = run_main(gp, ["rows", "--page-size", "3", f])
    assert rc == 3


# --- usage ----------------------------------------------------------------------


@pytest.mark.parametrize(
    "argv",
    [
        [],
        ["bogus"],
        ["head"],
        ["head", "a", "b"],
        ["rows", "x.json"],
        ["rows", "--page-size", "0", "x.json"],
        ["reduce", "--chain", "x.json"],
        ["reduce", "--sha", "short", "--chain", "x.json"],
        ["reduce", "--sha", HEAD],
        ["reduce", "--sha", HEAD, "loose.json"],
        ["reduce", "--sha", HEAD, "--chain", "a.json,,b.json"],
        ["reduce", "--sha", HEAD, "--max-pages", "x", "--chain", "a.json"],
        ["reduce", "--sha", HEAD, "--bogus", "1", "--chain", "a.json"],
        ["reduce", "--sha"],
        # Non-ASCII digits: "²" passes isdigit() but crashes int(), and "٣" would
        # silently read as 3. Both are usage errors (exit 2), never a crash.
        ["reduce", "--sha", HEAD, "--page-size", "\u00b2", "--chain", "a.json"],
        ["rows", "--page-size", "\u0663", "x.json"],
    ],
)
def test_usage_errors_are_exit_2(run_main, argv):
    rc, _, _ = run_main(gp, argv)
    assert rc == 2


@pytest.mark.parametrize(
    ("argv", "needle"),
    [
        (["--chain", "x.json"], "needs --mr IID"),
        (["--mr", "x", "--chain", "x.json"], "--mr must be a positive integer"),
        (["--mr", "7"], "needs at least one --chain"),
        (["--mr", "7", "loose.json"], "loose.json"),
    ],
)
def test_merge_ref_usage_errors_are_exit_2(run_main, argv, needle):
    # The needle proves each row reaches its own guard, not an earlier one.
    rc, out, err = run_main(gp, ["merge-ref", "--sha", HEAD, *argv])
    assert (rc, out) == (2, "")
    assert needle in err.splitlines()[0]


def test_help_is_exit_0(run_main):
    rc, out, _ = run_main(gp, ["--help"])
    assert rc == 0
    assert "Usage" in out


def test_page_cap_of_one_on_a_full_page_is_exit_3(tmp_path, run_main):
    p1 = write(tmp_path, "p1.json", page(100, 2))
    rc, _, err = reduce(run_main, [p1], extra=["--page-size", "2", "--max-pages", "1"])
    assert rc == 3
    assert "page cap hit" in err


def test_page_cap_applies_per_chain(tmp_path, run_main):
    ok = write(tmp_path, "ok.json", [pl(1, "success")])
    c1 = write(tmp_path, "c1.json", page(100, 2))
    c2 = write(tmp_path, "c2.json", page(200, 2))
    rc, out, err = reduce(
        run_main, [ok], [c1, c2], extra=["--page-size", "2", "--max-pages", "2"]
    )
    assert rc == 3, "one capped chain makes the whole read incomplete"
    assert out == ""
    assert "page cap hit" in err


@pytest.mark.parametrize(
    ("raw", "needle"),
    [
        (b"\xff\xfe<html>proxy error</html>", "cannot read"),
        (b"[" * 200_000 + b"]" * 200_000, "nested too deeply"),
    ],
)
def test_undecodable_or_deep_input_is_exit_3(tmp_path, run_main, raw, needle):
    f = tmp_path / "p.json"
    f.write_bytes(raw)
    for argv in (
        ["rows", "--page-size", "3", str(f)],
        ["head", str(f)],
        ["reduce", "--sha", HEAD, "--chain", str(f)],
    ):
        rc, out, err = run_main(gp, argv)
        assert rc == 3, f"{argv[0]}: never a traceback (exit 1 means 'pipeline failed')"
        assert out == ""
        assert needle in err


@pytest.mark.parametrize(
    "argv",
    [
        ["rows", "--page-size", "9" * 5000, "x.json"],
        ["reduce", "--sha", HEAD, "--max-pages", "9" * 5000, "--chain", "x.json"],
    ],
)
def test_overlong_digit_run_is_usage_error(run_main, argv):
    rc, _, err = run_main(gp, argv)
    assert rc == 2
    assert len(err) < 2000, "the bad value is truncated in the message"


def test_head_sha_with_trailing_newline_is_exit_3(tmp_path, run_main):
    f = write(tmp_path, "mr.json", {"sha": HEAD + "\n"})
    rc, out, _ = run_main(gp, ["head", f])
    assert (rc, out) == (3, "")


def test_sha_arg_with_trailing_newline_is_usage_error(run_main):
    rc, _, _ = run_main(gp, ["reduce", "--sha", HEAD + "\n", "--chain", "x.json"])
    assert rc == 2


def test_unexpected_exception_is_exit_3(monkeypatch, run_main):
    def boom(_args):
        raise KeyError("surprise")

    monkeypatch.setattr(gp, "cmd_rows", boom)
    rc, out, err = run_main(gp, ["rows"])
    assert rc == 3
    assert out == ""
    assert "unexpected error" in err
