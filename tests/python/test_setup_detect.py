"""Unit tests for plugins/workflow/scripts/setup_detect.py (#1385)."""

from __future__ import annotations

import json

import pytest
from conftest import load_tool

sd = load_tool("plugins/workflow/scripts/setup_detect.py")

BUTTONS = {
    "default_branch": "main",
    "allow_squash_merge": True,
    "allow_merge_commit": True,
    "allow_rebase_merge": True,
}


def fake(answers):
    """A runner that answers by the last word of the command, and keeps the calls."""
    calls = []

    def run(argv):
        calls.append(argv)
        answer = answers.get(argv[-1], sd.Done(1, "", "HTTP 404"))
        return answer if isinstance(answer, sd.Done) else sd.Done(0, json.dumps(answer))

    run.calls = calls
    return run


def github(**changes):
    return {
        "repos/{owner}/{repo}": BUTTONS,
        "repos/{owner}/{repo}/rules/branches/main": [],
        "repos/{owner}/{repo}/branches/main": {"protected": True},
    } | changes


def read(answers):
    facts = sd.Facts(forge="github")
    run = fake(answers)
    sd.read_github(run, facts)
    return facts, run


def test_github_facts_come_from_reads_only():
    facts, run = read(github())
    assert facts.default_branch.value == "main"
    assert facts.protected.value is True
    assert facts.merge_methods.value == ["squash", "merge", "rebase"]
    flags = {word for call in run.calls for word in call if word.startswith("-")}
    assert flags <= {"--paginate", "--short"}


@pytest.mark.parametrize(
    ("rule", "expected"),
    [
        (
            {
                "type": "pull_request",
                "parameters": {"allowed_merge_methods": ["rebase"]},
            },
            ["rebase"],
        ),
        (
            {"type": "merge_queue", "parameters": {"merge_method": "MERGE"}},
            ["merge"],
        ),
        ({"type": "required_linear_history"}, ["squash", "rebase"]),
        ({"type": "deletion"}, ["squash", "merge", "rebase"]),
    ],
)
def test_rules_narrow_the_merge_methods(rule, expected):
    assert sd.github_methods(sd.Fact(BUTTONS), sd.Fact([rule])).value == expected


def test_a_token_that_cannot_see_the_buttons_leaves_them_unknown():
    fact = sd.github_methods(sd.Fact({"default_branch": "main"}), sd.Fact([]))
    assert fact.value is None
    assert "token" in fact.unknown


def test_unreadable_rules_leave_the_methods_unknown():
    facts, _ = read(
        github(**{"repos/{owner}/{repo}/rules/branches/main": sd.Done(1, "", "boom")})
    )
    assert facts.rules.value is None
    assert facts.merge_methods.value is None
    assert "boom" in facts.merge_methods.unknown


def test_the_clone_names_the_branch_when_the_forge_is_silent():
    ref = "refs/remotes/origin/HEAD"
    facts, _ = read({ref: sd.Done(0, "origin/trunk\n")})
    assert facts.default_branch.value == "trunk"
    assert facts.protected.value is None


def test_nothing_known_says_why():
    facts, _ = read({})
    assert facts.default_branch.value is None
    assert "HTTP 404" in facts.default_branch.unknown
    assert facts.as_json()["protected"]["value"] is None


@pytest.mark.parametrize("out", ["<html>", "", "[1]", '{"a": 1}'])
def test_an_answer_of_another_shape_is_unknown(out):
    fact = sd.ask(lambda _: sd.Done(0, out), "gh", "x", list)
    assert fact.value is None
    assert "not usable" in fact.unknown


def test_pages_are_joined():
    fact = sd.ask(lambda _: sd.Done(0, '[{"a": 1}]\n[{"b": 2}]'), "gh", "x", list)
    assert fact.value == [{"a": 1}, {"b": 2}]


@pytest.mark.parametrize(
    ("method", "squash", "expected"),
    [
        ("merge", "default_on", ["squash", "merge"]),
        ("rebase_merge", "never", ["merge"]),
        ("ff", "default_off", ["squash", "rebase"]),
        ("ff", "always", ["squash"]),
    ],
)
def test_gitlab_methods(method, squash, expected):
    project = sd.Fact({"merge_method": method, "squash_option": squash})
    assert sd.gitlab_methods(project).value == expected


def test_gitlab_404_means_unprotected_but_another_failure_is_unknown():
    project = {
        "default_branch": "main",
        "merge_method": "ff",
        "squash_option": "never",
    }
    facts = sd.Facts(forge="gitlab")
    sd.read_gitlab(fake({"projects/:id": project}), facts)
    assert facts.protected.value is False
    path = "projects/:id/protected_branches/main"
    sd.read_gitlab(
        fake({"projects/:id": project, path: sd.Done(1, "", "HTTP 500")}), facts
    )
    assert facts.protected.value is None


@pytest.mark.parametrize(
    ("project", "branch", "expected"),
    [
        ({"default_branch": "main"}, {"name": "main"}, True),
        # An error about a branch whose name holds 404 is not a 404.
        ({"default_branch": "r-404"}, sd.Done(1, "", "HTTP 500"), None),
        ({"default_branch": "r-404"}, sd.Done(124, "", "no answer in 30s"), None),
        ({"default_branch": "main"}, sd.Done(1, "", "glab: 404 Not Found"), False),
        # A project that cannot be read makes its branch's 404 mean nothing.
        (sd.Done(1, "", "HTTP 404"), sd.Done(1, "", "HTTP 404"), None),
    ],
)
def test_gitlab_protected(project, branch, expected):
    name = project["default_branch"] if isinstance(project, dict) else "main"
    answers = {
        "projects/:id": project,
        "refs/remotes/origin/HEAD": sd.Done(0, "origin/main\n"),
        f"projects/:id/protected_branches/{name}": branch,
    }
    facts = sd.Facts(forge="gitlab")
    sd.read_gitlab(fake(answers), facts)
    assert facts.protected.value is expected
    assert facts.merge_methods.value is None
    assert facts.merge_methods.unknown


@pytest.mark.parametrize(("rc", "value"), [(0, True), (1, False), (128, None)])
def test_ignored(rc, value):
    assert (
        sd.ignored(lambda _: sd.Done(rc, "", "fatal: x"), ".worktrees").value is value
    )


def test_plugin_access():
    out = "plugin_dir_root=/p\nplugin_dir_status=missing\n"
    fact = sd.plugin_access(lambda _: sd.Done(3, out))
    assert fact.value == {"root": "/p", "status": "missing"}
    assert sd.plugin_access(lambda _: sd.Done(2, "", "bad")).unknown.endswith("bad")


def test_runner_reports_a_missing_command_and_scrubs_git_variables(
    tmp_path, monkeypatch
):
    monkeypatch.setenv("GIT_DIR", "/elsewhere")
    run = sd.runner(tmp_path)
    assert run(["no-such-command-1385"]).rc == 127
    assert run(["sh", "-c", 'echo "[$GIT_DIR]"']).out == "[]\n"


def test_runner_has_a_time_limit(tmp_path, monkeypatch):
    monkeypatch.setattr(sd, "TIMEOUT", 0.05)
    assert sd.runner(tmp_path)(["sleep", "5"]).rc == 124


def test_local_files_of_a_repo_without_a_forge(tmp_path):
    flows = tmp_path / ".github" / "workflows"
    flows.mkdir(parents=True)
    (flows / "ci.yml").touch()
    (flows / "notes.md").touch()
    (tmp_path / ".gitlab-ci.yml").touch()
    (tmp_path / "CODEOWNERS").touch()
    (tmp_path / ".claude").mkdir()
    (tmp_path / ".claude" / "ci-wait.yml").touch()
    facts = sd.detect(tmp_path, fake({}), ".worktrees")
    assert facts.forge == "none"
    assert facts.ci_files == [".github/workflows/ci.yml", ".gitlab-ci.yml"]
    assert facts.codeowners == ["CODEOWNERS"]
    assert facts.legacy_yaml == [".claude/ci-wait.yml"]
