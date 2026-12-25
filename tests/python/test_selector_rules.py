"""Unit tests for check-repo-baseline/selector_rules.py (#1591, #1747).

tests/validate-repo-baseline-selector.sh owns the CLI, the bash twin and the fixtures.
"""

from __future__ import annotations

import re
import time

import pytest
from conftest import load_tool

rules = load_tool("plugins/review-audit/skills/check-repo-baseline/selector_rules.py")

DIFF = "git diff --name-only main"
WHOLE = [DIFF, "echo full suite", "case $L in *ci::full-tests*) ;; esac"]


def side(config: str, *text: str, files: dict[str, list[str]] | None = None):
    files = files or {}
    return rules.Side(config, list(text), list(files), "shellcheck", files.__getitem__)


def scan(push, ci, both_exist: bool = True) -> list[tuple[str, str, str]]:
    """(file, category, evidence) of each row."""
    out: list[tuple[str, str, str]] = []
    rules.scan_selector(push, ci, both_exist, lambda *row: out.append(row[:3]))
    return out


@pytest.mark.parametrize(
    ("line", "found"),
    [
        (DIFF, True),
        ("pytest --testmon", True),
        ("nx affected -t test", True),
        (f"{DIFF} | xargs shellcheck", False),  # it only feeds a linter
        ("bash tests/run.sh", False),
    ],
)
def test_a_side_selects_when_a_line_picks_tests(line, found):
    assert side("x.yml", line).found is found


def test_a_side_selects_through_a_script_it_names():
    files = {"bin/pick.sh": [DIFF], "bin/other.sh": ["true"]}
    found = side("x.yml", "bash bin/pick.sh; bash bin/other.sh", files=files)
    assert found.files == ["bin/pick.sh"]
    assert found.where == "x.yml via bin/pick.sh"


@pytest.mark.parametrize(
    ("line", "names"),
    [
        ("bash ./a/x.sh", {"a/x.sh"}),
        ("bash $ROOT/a/x.sh", {"a/x.sh"}),
        ("bash $A/$B/x.sh", {"a/x.sh", "b/x.sh"}),  # only the name can be read
        ("bash a/../x.sh", {"a/x.sh", "b/x.sh"}),
        ("bash gen/y.sh", {"?y.sh"}),
        ("cat x.sha256", set()),
    ],
)
def test_programs_finds_the_tracked_script(line, names):
    files = {"a/x.sh": [], "b/x.sh": []}
    assert side("x.yml", files=files).programs([line]) == names


@pytest.mark.parametrize(
    ("line", "expected"),
    [
        ("echo full-suite", True),
        ("run_full=1", True),
        ("falls back to all", True),
        ("bash tests/run.sh --all", True),
        ("git fetch --all", False),
        ("bash tests/run.sh --all-targets", False),
        ("ci::full-tests) full_suite=1", False),  # the label's line is the override
    ],
)
def test_a_fallback_is_not_the_label(line, expected):
    assert side("x.yml", line).falls_back() is expected


@pytest.mark.parametrize(
    ("push", "ci", "expected"),
    [
        ("jest --changedSince=a", "jest --changed-since=b", True),
        ("pytest --testmon", "nx affected", False),
        (f"{DIFF} | bash gen/pick.sh", "git diff --name-only | bash gen/pick.sh", True),
        # The entry point runs every test, so sharing it is not sharing a selector.
        (f"{DIFF} | bash tests/run.sh", "git diff --name-only | tests/run.sh", False),
        (f"  run: {DIFF}", f'- run: "{DIFF}"', True),
    ],
)
def test_shares(push, ci, expected):
    assert side("p", push).shares(side("c", ci)) is expected


def test_two_copies_of_a_script_are_two_selectors():
    files = {"a.sh": WHOLE, "b.sh": WHOLE}
    push = side("p", "bash a.sh", *WHOLE, files=files)
    ci = side("c", "bash b.sh", *WHOLE, files=files)
    assert not push.shares(ci)


def test_one_whole_selector_is_silent():
    assert scan(side("p", *WHOLE), side("c", *WHOLE)) == []


@pytest.mark.parametrize(
    ("push", "ci", "target", "evidence"),
    [
        (
            WHOLE,
            ["pytest --testmon full-suite ci::full-tests", "full-run"],
            "p",
            "in different ways",
        ),
        (["true"], WHOLE, "p", "CI (c) selects tests but pre-push (p) shows no"),
        (WHOLE, ["true"], "c", "pre-push (p) selects tests but CI (c) shows no"),
    ],
)
def test_an_unshared_selector_is_named_from_the_side_that_lacks_it(
    push, ci, target, evidence
):
    ((file, category, text),) = scan(side("p", *push), side("c", *ci))
    assert (file, category) == (target, "unshared-test-selector")
    assert evidence in text


def test_with_one_side_absent_only_the_selector_is_checked():
    ((file, category, text),) = scan(side("p", DIFF), side("c"), both_exist=False)
    assert (file, category) == ("p", "incomplete-test-selector")
    assert "no full-suite fallback" in text


def test_a_shared_selector_gets_one_fallback_row_and_ci_the_label_row():
    rows = scan(side("p", DIFF), side("c", DIFF))
    assert [(file, "fallback" in text, "label" in text) for file, _, text in rows] == [
        ("p", True, False),
        ("c", False, True),
    ]


@pytest.mark.parametrize(
    ("line", "expected"),
    [
        ("if labels has full", True),
        ("full run from labels", True),
        ("x labels labels y full", True),
        ("full fullabels", True),  # from the first `full`, not the last
        ("fullabels", False),
        ("labels only", False),
    ],
)
def test_the_label_pairs_two_words_in_either_order(line, expected):
    assert bool(re.search(rules.LABEL_RX, line)) is expected


def test_a_diff_selects_from_its_first_word():
    assert side("x.yml", "diff diff a --name-only").found
    assert not side("x.yml", "--name-only diff a").found


@pytest.mark.parametrize(
    ("line", "expected"),
    [
        ("tests/pick-x.sh --all", True),
        ("--all $(-x.py)", True),
        ("--all a.b.js", True),
        ("git fetch --all a-b", False),
        ("git fetch --all a.shell", False),
    ],
)
def test_all_is_a_fallback_only_where_something_runs(line, expected):
    assert side("x.yml", DIFF, line).falls_back() is expected


def test_many_names_and_many_files_are_looked_up_once():
    # One pass over the files per name takes over 15 seconds here, an index far under 1.
    tracked = {f"d/{i}.sh": [] for i in range(20000)}
    names = " ".join(f"z{i}.sh" for i in range(20000))
    start = time.monotonic()
    assert len(side("x.yml", files=tracked).programs([names])) == 20000
    assert time.monotonic() - start < 5
