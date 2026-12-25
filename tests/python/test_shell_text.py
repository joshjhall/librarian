"""Unit tests for check-repo-baseline/shell_text.py (#1218, #1747).

tests/validate-repo-baseline-detectors.sh compares these readers with their bash
twins, through whole scans.
"""

from __future__ import annotations

import pytest
from conftest import load_tool

text = load_tool("plugins/review-audit/skills/check-repo-baseline/shell_text.py")


@pytest.mark.parametrize(
    ("line", "expected"),
    [
        ("typos # and dprint", "typos"),
        ("a#b", "a#b"),
        ("watch: dprint.json", "watch: "),
        # A reusable workflow named after the tool is the tool.
        ("uses: org/x/gitleaks.yml", "uses: org/x/gitleaks.yml"),
    ],
)
def test_clean_lines_drops_comments_and_config_names(line, expected):
    assert text.clean_lines([line]) == [expected]


@pytest.mark.parametrize(
    ("line", "expected"),
    [("typos", True), ("run: typos .", True), ("mytypos", False), ("typos2", False)],
)
def test_has_wants_a_whole_word(line, expected):
    assert text.has(["x", line], "typos") is expected


@pytest.mark.parametrize(
    ("own", "reached", "expected"),
    [
        (["install typos"], [], True),  # a config that names it runs it
        ([], ["typos ."], True),
        ([], ["(cd . && typos)"], True),
        ([], ["typos) check ;;"], False),  # a case label
        ([], ["typos|x) : ;;"], False),
        ([], ["'typos'"], False),
    ],
)
def test_runs_wants_an_invocation_in_reached_text(own, reached, expected):
    assert text.runs(own, reached, "typos") is expected


def test_section_is_the_top_level_block():
    lines = ["a:", "  x", "b:", "  y", "", "c:"]
    assert text.section(lines, "b") == ["b:", "  y", ""]
    assert text.section(lines, "d") == []


def test_recipe_has_its_dependencies_and_body():
    lines = ["lint: fmt (x)", "    typos", "y := 1", "@test:", "    # to do"]
    assert text.recipe(lines, "just", "lint") == ["just fmt", "just x", "    typos"]
    assert text.recipe(lines, "just", "y") == []
    assert text.has_recipe(["test:", "    x"], "just", "test")
    assert not text.has_recipe(["test:", "", "x:"], "just", "test")


@pytest.mark.parametrize(
    ("line", "expected"),
    [
        ("lefthook run pre-push", {("lefthook", "pre-push")}),
        ("- run: just lint", {("just", "lint")}),
        ('- run: "just lint"', {("just", "lint")}),
        ("x && make test", {("make", "test")}),
        ("then just lint; fi", {("just", "lint")}),
        ("please run just lint", set()),
        ('    "just lint" x', set()),
        ("bash $D/a.sh b.bash", {("file", "D/a.sh"), ("file", "b.bash")}),
        ("cat a.sha256 a.sh_old", set()),
    ],
)
def test_refs_are_what_a_line_runs(line, expected):
    assert text.refs([line]) == expected


@pytest.mark.parametrize(
    ("line", "expected"),
    [
        ("a.sh/b.sh c.py", {"a.sh/b.sh"}),  # the longest path in a run
        ("$D/a.sh-old", {"D/a.sh"}),
        (".sh x.shell", set()),
        ("a" * (text.MAX_PATH - 3) + ".sh", {"a" * (text.MAX_PATH - 3) + ".sh"}),
        ("a" * (text.MAX_PATH - 2) + ".sh", set()),  # longer than a file's path
    ],
)
def test_paths_are_whole_runs_of_path_characters(line, expected):
    assert text.paths([line], "sh|bash") == expected


@pytest.mark.parametrize(
    ("line", "left"),
    [
        ("typos .", "typos ."),
        ("echo a b", ""),
        ('echo "a; b" | xargs typos', "| xargs typos"),
        ("echo start && typos", "&& typos"),
        ("command echo 'x; y'", ""),
        ('echo "$(typos)"', ";typos"),
        ("echo '$(typos)'", ""),
        ("echo \\$(typos)", ""),
        ('echo "open; typos', ""),
        ("echo $(typos |", "typos |"),
    ],
)
def test_spoken_keeps_only_what_runs(line, left):
    assert text.spoken(line) == left


@pytest.mark.parametrize(
    "line",
    [
        "echo (a $(typos |",
        'echo "a (b" $(typos |',
        'echo "a (b $(typos |',
        'echo "cost $" $(typos |',
        "echo $HOME: $(typos |",
    ],
)
def test_text_after_an_open_substitution_runs(line):
    assert text.spoken(line) == "typos |"


@pytest.mark.parametrize("fill", ["x", "é", "\udce9"])  # the last: not UTF-8
def test_a_long_message_is_left_whole_and_reported_once(fill, capsys, monkeypatch):
    monkeypatch.setattr(text, "_told", set())
    room = text.MAX_MESSAGE - len("echo ")
    fits = "echo " + fill * (room // len(fill.encode("utf-8", "surrogateescape")))
    long = fits + "yy"
    assert text.spoken(fits) == ""
    assert capsys.readouterr().err == ""
    assert [text.spoken(long), text.spoken(long)] == [long, long]
    assert capsys.readouterr().err.count("over 2000 bytes") == 1


def test_a_long_line_that_prints_nothing_is_not_reported(capsys):
    line = "typos " + "x" * text.MAX_MESSAGE
    assert text.spoken(line) == line
    assert capsys.readouterr().err == ""
