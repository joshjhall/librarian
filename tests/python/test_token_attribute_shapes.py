"""Unit tests for plugins/workflow/scripts/token_attribute_shapes.py (#1080)."""

from __future__ import annotations

import datetime

import pytest
from conftest import load_tool
from transcripts import MODEL, assistant, result, tool_use, write_session

shp = load_tool("plugins/workflow/scripts/token_attribute_shapes.py")

UTC = datetime.timezone.utc
WORKTREE = "-w-repo--worktrees-issue-7"


@pytest.mark.parametrize(
    ("command", "shape"),
    [
        # Skill docs, however the path is spelled.
        ("cat plugins/workflow/skills/x/a.md", "skill-docs"),
        ("cat plugins/dev-core/agents/debugger.md", "skill-docs"),
        ("cd plugins/w/skills/x && sed -n 1,80p a.md", "skill-docs"),
        ("cd plugins/w; cd skills/x; cat a.md | head -420", "skill-docs"),
        ("cd skills/x; cd; cat a.md", "file-reads"),
        ("D=plugins/w/skills/x; cat $D/a.md ${D}/b.md", "skill-docs"),
        ("for f in skills/x/a.md skills/x/b.md; do cat $f; done", "skill-docs"),
        ("cat plugins/w/skills/x/run.sh", "file-reads"),
        # Readers: only a named file is a read, and a pattern is not a file.
        ("sed -n '1,80p' src/a.py", "file-reads"),
        ("head -n 20 src/a.py", "file-reads"),
        ("awk '{print $1}' src/a.py", "file-reads"),
        ("command cat a.py", "file-reads"),
        ("cat -n src/a.py", "file-reads"),
        ("sed -e p src/a.py", "file-reads"),
        ("tail -40 .claude/tmp/run.log", "captured-output"),
        ("cat /p/tool-results/abc.txt", "captured-output"),
        ("grep FAIL .claude/tmp/run.log", "captured-output"),
        ("cat src/tasks/models.py", "file-reads"),
        ("tail -n 5 /tmp/claude-1/s/tasks/ab.output", "captured-output"),
        # One letter is a value flag for one command and a switch for another.
        ("cat -A skills/a/SKILL.md", "skill-docs"),
        ("tail -f run.log", "captured-output"),
        ("cut -d : -f 1 src/a.py", "file-reads"),
        ("cut -d : -f 1", "other"),
        # tr names no file: its operands are two sets of characters.
        ("echo x | tr a b", "other"),
        ("pytest -q 2>&1 | tr '\\n' ' '", "tests-and-lint"),
        # An in-place edit prints nothing.
        ("sed -i 's/a/b/' skills/a/SKILL.md", "other"),
        ("sed -i.bak s/a/b/ src/x.py && pytest -q", "tests-and-lint"),
        ("sed -ni p src/x.py", "other"),
        ("sed --in-place=.bak s/a/b/ src/x.py", "other"),
        ("sed -es/i/j/ src/x.py", "file-reads"),
        ("jq --arg n v .x src/a.json", "file-reads"),
        ("jq -f prog.jq src/a.json", "file-reads"),
        # With no file named, a flag's value must not be taken for one.
        ("gh api x | jq --arg n v .x", "gh"),
        ("gh api x | jq -f prog.jq", "gh"),
        ("git diff | head -n 50", "git-diff"),
        ("git diff | tail -n 20", "git-diff"),
        # Attached and bundled values.
        ("grep --regexp=FAIL run.log", "captured-output"),
        ("grep --regexp FAIL run.log", "captured-output"),
        ("grep -eFAIL run.log", "captured-output"),
        ("grep -ne FAIL run.log", "captured-output"),
        ("sed -ne 5p src/a.py", "file-reads"),
        ("git diff | sed -ne 5p", "git-diff"),
        ("grep -- -x run.log", "captured-output"),
        ("grep -e FAIL run.log", "captured-output"),
        # Naming a log is not reading it.
        ("find . -name '*.log'", "search"),
        ("ls run.log", "search"),
        # A pipeline is what its source printed.
        ("git diff | head -50", "git-diff"),
        ("git log --oneline | grep fix | sed 's/a/b/'", "other"),
        ("gh pr view 3 --json body | jq .body", "gh"),
        ("git diff | tee d.txt", "git-diff"),
        # A diff, whatever comes before the subcommand; a file at a revision is not.
        ("git -C /w -c core.pager=cat diff", "git-diff"),
        ("git show HEAD", "git-diff"),
        ("git log -p -3", "git-diff"),
        ("git log -L1,9:a.py", "git-diff"),
        ("git -C /w show HEAD:a.py", "file-reads"),
        ("git show origin/main:plugins/w/skills/x/a.md", "skill-docs"),
        ("git show --stat=80 HEAD", "other"),
        ("git show -s HEAD", "other"),
        ("git show --no-patch HEAD", "other"),
        ("git show --stat -p HEAD", "git-diff"),
        ("git", "other"),
        ("glab mr view 3", "gh"),
        ("git diff --stat origin/main", "other"),
        # Tests and scans, through their wrappers.
        ("timeout 580 bash tests/validate-x.sh", "tests-and-lint"),
        ("timeout -k 5 580 just test-parallel", "tests-and-lint"),
        ("uv run --no-project python -m pytest -q", "tests-and-lint"),
        ("python3 -m pytest", "tests-and-lint"),
        ("tests/run-all.sh", "tests-and-lint"),
        ("env -u FOO -uBAR X=1 tests/run-all.sh", "tests-and-lint"),
        ("sudo -u me ruff check .", "tests-and-lint"),
        (". bin/bounded-run.sh; bounded_run 600 tests/run-all.sh", "tests-and-lint"),
        ("ruff check .", "tests-and-lint"),
        ("bash /opt/p/skills/ship-issue/pre-review-gates.sh f n", "scans"),
        ("plugins/p/skills/check-x/patterns.sh f", "scans"),
        ("plugins/p/skills/check-x/patterns.py f", "scans"),
        ("bash p/plan-lens.sh a.md", "scans"),
        ("python3 p/split-verify.py a b", "scans"),
        ("node tests/validate-x.mjs", "tests-and-lint"),
        # An interpreter flag's value is not the script.
        ("bash -euo pipefail tests/run-all.sh", "tests-and-lint"),
        ("bash +o history -O extglob tests/run-all.sh", "tests-and-lint"),
        ("bash -x tests/run-all.sh", "tests-and-lint"),
        ("bash --rcfile f tests/run-all.sh", "tests-and-lint"),
        ("bash --norc -- tests/run-all.sh", "tests-and-lint"),
        ("bash - tests/run-all.sh", "tests-and-lint"),
        ("python3 -W ignore tests/a.py", "tests-and-lint"),
        ("python3 -Wignore -X dev -I tests/a.py", "tests-and-lint"),
        ("python3 -Im pytest -q", "tests-and-lint"),
        ("python3 -mpytest", "tests-and-lint"),
        ("python3 -m http.server", "other"),
        ("python3 -m", "other"),
        ("node -r ./x.js tests/validate-x.mjs", "tests-and-lint"),
        # A flag after the script belongs to the script.
        ("python3 tests/x.py -c cfg", "tests-and-lint"),
        ("python3 p/tool.py pytest", "other"),
        # A program given as text or on standard input is not read.
        ("bash -c tests/run-all.sh", "other"),
        ("bash -lc tests/run-all.sh", "other"),
        ("bash -s tests/run-all.sh", "other"),
        ("python3 -uc 'x' tests/a.py", "other"),
        ("python3 - tests/a.py", "other"),
        # Its text looks like a test here, so taking it for the script would show.
        ("node -e tests/a.mjs", "other"),
        ("node --eval tests/a.mjs", "other"),
        ("node -p tests/a.mjs", "other"),
        ("node -pe tests/a.mjs", "other"),
        ("node --print tests/a.mjs", "other"),
        ("bash", "other"),
        ("python3 tests/check-x.py", "tests-and-lint"),
        ("uvx ruff check .", "tests-and-lint"),
        ("npx dprint check", "tests-and-lint"),
        ("just --list", "other"),
        ("python3 -c 'print(1)'", "other"),
        ("uv pip list", "other"),
        # Searches.
        ("grep -rn foo", "search"),
        ("grep -n foo a.py", "search"),
        ("grep --recursive foo", "search"),
        ("git grep -n foo", "search"),
        ("git -C /w grep foo && cat a.py", "file-reads"),
        ("rg foo", "search"),
        ("ls -la", "search"),
        ("cat a.txt | grep foo", "file-reads"),
        # A search that runs a command prints what the command does.
        ("find . -exec cat {} +", "file-reads"),
        ("find . -name x -exec head -5 {} \\;", "file-reads"),
        ("find . -execdir grep foo {} +", "search"),
        ("find . -execdir cat {} +", "file-reads"),
        ("find . -exec sed -i s/a/b/ {} + && pytest -q", "tests-and-lint"),
        ("find . -exec rm {} \\; -exec cat {} +", "file-reads"),
        ("find . -exec rm {} +", "other"),
        ("find . -exec rm {} + -print", "search"),
        ("find . -exec rm {} + -print0", "search"),
        ("find . -exec rm {} + -printf %p", "search"),
        ("find . -exec rm {} + -ls", "search"),
        ("find . -exec", "other"),
        ("find . -name x", "search"),
        ("fd -e md -x cat", "file-reads"),
        ("fd -e md -X cat", "file-reads"),
        ("fd foo --exec ruff check", "tests-and-lint"),
        ("fd foo --exec-batch ruff check", "tests-and-lint"),
        ("fd foo", "search"),
        # xargs hides which files its command read, not that it read some.
        ("find . -name '*.md' | xargs cat", "file-reads"),
        ("git ls-tree -r HEAD | xargs env X=1 cat", "file-reads"),
        ("git ls-tree -r HEAD | xargs -n 1 grep foo", "search"),
        ("git ls-tree -r HEAD | xargs -I{} rm {}", "other"),
        ("git ls-tree -r HEAD | xargs sed -i s/a/b/", "other"),
        ("git ls-tree -r HEAD | xargs sed -i s/a/b/ && pytest -q", "tests-and-lint"),
        ("git ls-tree -r HEAD | xargs sed -n 1p", "file-reads"),
        ("git ls-tree -r HEAD | xargs ruff check", "tests-and-lint"),
        ("git diff | xargs", "git-diff"),
        # Redirected output never reached the window.
        ("tests/run-all.sh > run.log 2>&1; echo $?", "other"),
        ("tests/run-all.sh >/dev/null", "other"),
        # Redirecting only stderr leaves the output in it.
        ("cat skills/x/a.md 2>err.txt", "skill-docs"),
        ("tests/run-all.sh 2>err.txt", "tests-and-lint"),
        ("export D=skills/x; cat $D/a.md", "skill-docs"),
        ("declare -r A=1 D=skills/x; cat $D/a.md", "skill-docs"),
        ("if x; then D=skills/x; fi; cat $D/a.md", "skill-docs"),
        ("tests/run-all.sh > run.log 2>&1; tail -5 run.log", "captured-output"),
        # Weak shapes give way; two strong ones do not.
        ("cat src/a.py; grep -n foo b.py; git status", "file-reads"),
        ("grep -n foo b.py; git status", "search"),
        ("cat src/a.py; git diff", "mixed"),
        ("cat src/a.py skills/x/a.md", "mixed"),
        # Nothing to classify.
        ("", "other"),
        ("X=1", "other"),
        ("cd", "other"),
        ("timeout", "other"),
    ],
)
def test_classify_shape(command, shape):
    assert shp.classify_shape(command) == shape


@pytest.mark.parametrize("wrapper", ["xargs ", "find . -exec ", "fd x -x "])
def test_nested_wrappers_are_read_to_a_limit(wrapper):
    def nested(levels):
        return shp.classify_shape(wrapper * levels + "cat a.py")

    assert nested(shp.MAX_DEPTH) == "file-reads"
    assert nested(shp.MAX_DEPTH + 1) == "other"
    assert nested(2000) == "other"


def test_a_self_doubling_variable_stays_small():
    # Uncapped, 40 doublings of 8 characters would need terabytes.
    doubling = "a=xxxxxxxx\n" + "a=$a$a\n" * 40
    assert shp.classify_shape(doubling + "cat skills/x/a.md") == "skill-docs"
    looped = "for a in xxxxxxxx; do :; done\n" + "for a in $a$a; do :; done\n" * 40
    assert shp.classify_shape(looped + "cat skills/x/a.md") == "skill-docs"


@pytest.mark.parametrize(
    ("command", "expected"),
    [
        ("gh pr create --fill", True),
        ("git push && GH_TOKEN=x command gh pr create", True),
        ("cat <<'E'\ngh pr create\nE", False),
        ("echo 'gh pr create'", False),
        ("gh pr view", False),
        ("glab mr create --fill", True),
        ("glab pr create", False),
        (
            "glab api projects/:id/merge_requests -F title=@t -f source_branch='b'",
            True,
        ),
        ("glab api projects/:id/merge_requests", False),
        ("glab api projects/:id/merge_requests/5/notes -F body=@b", False),
        ("gh api projects/:id/merge_requests -f source_branch=b", False),
        ("glab api projects/:id/pipelines -f source_branch=b", False),
        *(
            (f"glab api projects/:id/merge_requests {flag}source_branch=b", True)
            for flag in ("-f", "-F", "--field=", "--raw-field=", "--field ")
        ),
        *(
            (f"glab api {get} projects/:id/merge_requests -f source_branch=b", False)
            for get in ("-X GET", "-XGET", "--method GET", "--method=get")
        ),
        ("glab api -X POST projects/:id/merge_requests -f source_branch=b", True),
        (
            "glab api projects/:id/merge_requests -f title='-X GET' -f source_branch=b",
            True,
        ),
        ("gh -R o/r pr create --fill", True),
        ("gh pr -R o/r new", True),
        ("env -u GH_TOKEN gh pr create", True),
        ("gh pr create --help", False),
        ("gh pr create --dry-run", False),
        ("gh", False),
    ],
)
def test_opens_pr(command, expected):
    assert shp.opens_pr(command) is expected


def at(minute, day=23):
    return f"2026-08-{day}T09:{minute:02d}:00Z"


def call(uid, command, chars, minute, *, day=23, model=MODEL):
    stamp = at(minute, day)
    block = tool_use(uid, command=command)
    return [
        assistant(f"m-{uid}", [block], ts=stamp, model=model),
        result(uid, chars, ts=stamp),
    ]


def pr(minute, day=23):
    return call(f"pr{day}{minute}", "gh pr create --fill", 40, minute, day=day)


def window(since=None, until=None):
    days = [
        datetime.datetime(2026, 8, d, tzinfo=UTC) if d else None for d in (since, until)
    ]
    return shp.Window(*days)


@pytest.fixture
def report(tmp_path, capsys):
    """Return ``call(window) -> {(model, shape): row}``, asserting a 0 exit."""

    def run(win=None):
        assert shp.cmd_bash_shape(tmp_path, UTC, win or window()) == 0
        lines = capsys.readouterr().out.splitlines()
        (header,) = [ln for ln in lines if ln.startswith("# columns: ")]
        columns = header.removeprefix("# columns: ").split("\t")
        rows = [
            dict(zip(columns, ln.split("\t"), strict=True))
            for ln in lines
            if not ln.startswith("#")
        ]
        assert list(rows[0])[:2] == ["window_start", "model"]
        return {(r["model"], r["shape"]): r for r in rows}

    return run


def test_counts_only_what_came_before_the_pull_request(tmp_path, report):
    # The first session handed off; the second opened the PR. File names sort
    # against time, so the cut must come from the stamps.
    first = call("a", "cat skills/x/a.md", 4000, 1)
    second = call("b", "git diff", 12000, 5) + pr(6) + call("c", "git diff", 80000, 7)
    write_session(tmp_path, first, "z", WORKTREE)
    write_session(tmp_path, second, "a", WORKTREE)
    rows = report()
    assert {shape for _model, shape in rows} == set(shp.SHAPES)
    docs, diff = rows[MODEL, "skill-docs"], rows[MODEL, "git-diff"]
    assert (docs["calls"], docs["result_tokens"], docs["token_share_pct"]) == (
        "1",
        "1000",
        "25.0",
    )
    assert (diff["calls"], diff["result_tokens"], diff["token_share_pct"]) == (
        "1",
        "3000",
        "75.0",
    )


def test_a_call_repeated_in_another_session_counts_once(tmp_path, report):
    repeated = call("a", "git diff", 4000, 1)
    write_session(tmp_path, repeated, "a", WORKTREE)
    write_session(tmp_path, repeated + pr(2), "b", WORKTREE)
    row = report()[MODEL, "git-diff"]
    assert (row["calls"], row["result_tokens"]) == ("1", "1000")


def test_calls_with_missing_fields_are_still_counted(tmp_path, report):
    # A call with no id has no result to find, and is never taken for a repeat.
    no_id = {"type": "tool_use", "name": "Bash", "input": {"command": "git diff"}}
    odd = [
        no_id,
        {**no_id},
        {"type": "tool_use", "name": "Bash", "id": "x"},
        tool_use("y", command=["ls"]),
    ]
    turns = [
        assistant(f"m-{n}", [block], ts=at(1), model=MODEL)
        for n, block in enumerate(odd)
    ]
    write_session(tmp_path, turns + pr(2), "a", WORKTREE)
    rows = report()
    assert (rows[MODEL, "git-diff"]["calls"], rows[MODEL, "other"]["calls"]) == (
        "2",
        "2",
    )


def test_a_turn_with_no_timestamp_is_left_out(tmp_path, report):
    # It cannot be placed before or after the pull request.
    unstamped = [
        assistant("m-u", [tool_use("u", command="git diff")], ts=None),
        result("u", 8000, ts=None),
        assistant("m-p", [tool_use("p", command="gh pr create")], ts=None),
    ]
    records = unstamped + call("a", "git diff", 4000, 1) + pr(2)
    write_session(tmp_path, records, "a", WORKTREE)
    row = report()[MODEL, "git-diff"]
    assert (row["calls"], row["result_tokens"]) == ("1", "1000")


def test_figures_are_per_worktree_and_per_model(tmp_path, report):
    write_session(tmp_path, call("a", "git diff", 4000, 1) + pr(2), "a", WORKTREE)
    other = call("b", "git diff", 8000, 1) + call("c", "ls", 40, 1, model="m2") + pr(2)
    write_session(tmp_path, other, "a", WORKTREE + "8")
    rows = report()
    diff = rows[MODEL, "git-diff"]
    assert (diff["worktrees"], diff["tokens_per_worktree"]) == ("2", "1500")
    assert (rows["m2", "search"]["worktrees"], rows["m2", "search"]["calls"]) == (
        "1",
        "1",
    )


def test_a_window_selects_whole_worktrees_by_pr_time(tmp_path, report):
    # Work on day 23, PR on day 24: all of it belongs to a window that opens at 24.
    records = call("a", "git diff", 4000, 1) + pr(1, day=24)
    write_session(tmp_path, records, "a", WORKTREE)
    row = report(window(since=24))[MODEL, "git-diff"]
    assert row["result_tokens"] == "1000"
    assert row["window_start"] == "2026-08-24T00:00:00+00:00"
    assert report(window(until=25))[MODEL, "git-diff"]["result_tokens"] == "1000"


@pytest.mark.parametrize(
    ("records", "project", "win"),
    [
        (call("a", "ls", 40, 1), WORKTREE, window()),  # never opened a PR
        (call("a", "ls", 40, 1) + pr(2), "-w-repo", window()),  # not a worktree
        (call("a", "ls", 40, 1) + pr(2), WORKTREE, window(since=24)),
        # --until is exclusive.
        (call("a", "ls", 40, 1) + pr(0, day=24), WORKTREE, window(until=24)),
    ],
)
def test_nothing_to_report_exits_3(records, project, win, tmp_path, capsys):
    write_session(tmp_path, records, "a", project)
    assert shp.cmd_bash_shape(tmp_path, UTC, win) == 3
    out = capsys.readouterr()
    assert out.out == ""
    assert "opened a pull request" in out.err


def test_output_too_small_to_round_is_zero_not_a_crash(tmp_path, report):
    write_session(tmp_path, call("a", "ls", 0, 1) + pr(2), "a", WORKTREE)
    assert report()[MODEL, "search"]["token_share_pct"] == "0.0"
