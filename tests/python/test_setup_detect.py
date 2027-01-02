"""Unit tests for plugins/workflow/scripts/setup_detect.py (#1385)."""

from __future__ import annotations

import json
import os
import time

import pytest
from conftest import PLUGINS_DIR, load_tool

sd = load_tool("plugins/workflow/scripts/setup_detect.py")

BUTTONS = {
    "default_branch": "main",
    "allow_squash_merge": True,
    "allow_merge_commit": True,
    "allow_rebase_merge": True,
}


NO_QUEUE = {"data": {"repository": {"mergeQueue": None}}}
# What an app token got for bevyengine/bevy on 2027-01-01.
HIDDEN_QUEUE = {
    "data": {"repository": {"mergeQueue": {"configuration": None}}},
    "errors": [
        {
            "type": "FORBIDDEN",
            "path": ["repository", "mergeQueue", "configuration"],
            "message": "Resource not accessible by integration",
        }
    ],
}


def queue_of(method):
    configuration = {"mergeMethod": method}
    return {"data": {"repository": {"mergeQueue": {"configuration": configuration}}}}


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
        sd.QUEUE_QUERY: NO_QUEUE,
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
    names = ["-F", "o={owner}", "-F", "n={repo}", "-f", "b=main"]
    query = ["gh", "api", "graphql", *names, "-f", sd.QUEUE_QUERY]
    assert run.calls.count(query) == 1
    assert sd.QUEUE_QUERY.startswith("query=query(")
    # A field makes any other `gh api` call a POST.
    rest = [call for call in run.calls if call != query]
    flags = {word for call in rest for word in call if word.startswith("-")}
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
    queue = sd.Fact("none")
    fact = sd.github_methods(sd.Fact(BUTTONS), sd.Fact([rule]), queue)
    assert fact.value == expected


@pytest.mark.parametrize("method", ["squash", "merge", "rebase"])
def test_a_queue_that_no_rule_names_narrows_the_merge_methods(method):
    facts, run = read(github(**{sd.QUEUE_QUERY: queue_of(method.upper())}))
    assert facts.merge_methods.value == [method]
    assert "b=main" in next(call for call in run.calls if "graphql" in call)


def test_the_queue_query_is_the_one_delivery_policy_asks():
    # tests/validate-delivery-policy.sh pins the text itself.
    script = PLUGINS_DIR / "workflow/scripts/delivery-policy.sh"
    assert f"'{sd.QUEUE_QUERY.removeprefix('query=')}'" in script.read_text()


def test_the_queue_is_asked_for_by_the_plain_branch_name():
    encoded = "repos/{owner}/{repo}/rules/branches/release%2F1.x"
    facts, run = sd.Facts(forge="github"), fake(github(**{encoded: []}))
    sd.read_github(run, facts, "origin/release/1.x")
    assert facts.rules.value == []
    assert "b=release/1.x" in next(call for call in run.calls if "graphql" in call)


def test_a_queue_that_a_failed_call_prints_still_counts():
    printed = sd.Done(1, json.dumps(queue_of("REBASE")), "gh: one field refused")
    facts, _ = read(github(**{sd.QUEUE_QUERY: printed}))
    assert facts.merge_methods.value == ["rebase"]


def test_a_queue_that_hides_its_method_leaves_the_methods_unknown():
    refused = sd.Done(1, json.dumps(HIDDEN_QUEUE), "gh: Resource not accessible")
    facts, _ = read(github(**{sd.QUEUE_QUERY: refused}))
    assert facts.merge_methods.value is None
    assert "main has a merge queue" in facts.merge_methods.unknown


@pytest.mark.parametrize(
    "answer",
    [
        sd.Done(1, "", "no answer"),
        sd.Done(1, json.dumps(NO_QUEUE), "no answer"),
        sd.Done(0, "<html>"),
        NO_QUEUE | {"errors": [{"type": "FORBIDDEN"}]},
        {"data": {"repository": None}},
        {"data": {"repository": {}}},
        {"data": {"repository": {"mergeQueue": "odd"}}},
        {"message": "odd"},
        [],
    ],
)
def test_an_unread_queue_is_not_no_queue(answer):
    facts, _ = read(github(**{sd.QUEUE_QUERY: answer}))
    assert facts.merge_methods.value is None
    assert "cannot tell whether main has a merge queue" in facts.merge_methods.unknown


def test_a_queue_that_a_rule_names_is_not_asked_about_again():
    path = "repos/{owner}/{repo}/rules/branches/main"
    rule = {"type": "merge_queue", "parameters": {"merge_method": "REBASE"}}
    facts, run = read(github(**{path: [rule], sd.QUEUE_QUERY: sd.Done(1, "")}))
    assert facts.merge_methods.value == ["rebase"]
    assert not any("graphql" in call for call in run.calls)


def test_a_queue_rule_without_a_method_leaves_the_methods_unknown():
    fact = sd.github_methods(
        sd.Fact(BUTTONS), sd.Fact([{"type": "merge_queue"}]), sd.Fact("none")
    )
    assert fact.value is None
    assert "merge queue" in fact.unknown


def test_a_token_that_cannot_see_the_buttons_leaves_them_unknown():
    fact = sd.github_methods(
        sd.Fact({"default_branch": "main"}), sd.Fact([]), sd.Fact("none")
    )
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


@pytest.mark.parametrize(
    ("ref", "expected"),
    [
        ("", "main"),
        ("origin/develop", "develop"),
        ("origin/a/b", "a/b"),
        ("refs/remotes/origin/develop", "develop"),
        ("develop", None),
        ("upstream/develop", None),
        ("origin/", None),
    ],
)
def test_base_of(ref, expected):
    fact = sd.base_of(ref, sd.Fact("main"))
    assert fact.value == expected
    assert (ref in fact.unknown) if expected is None else not fact.unknown


def test_github_reads_the_rules_of_the_base_branch():
    linear = [{"type": "required_linear_history"}]
    answers = github(
        **{
            "repos/{owner}/{repo}/rules/branches/develop": linear,
            "repos/{owner}/{repo}/branches/develop": {"protected": False},
        }
    )
    facts = sd.Facts(forge="github")
    sd.read_github(fake(answers), facts, "origin/develop")
    assert facts.default_branch.value == "main"
    assert facts.base_branch.value == "develop"
    assert facts.rules.value == linear
    assert facts.protected.value is False
    assert facts.merge_methods.value == ["squash", "rebase"]


def test_a_base_ref_that_is_no_branch_of_origin_leaves_the_rules_unknown():
    for forge, reader in (("github", sd.read_github), ("gitlab", sd.read_gitlab)):
        facts = sd.Facts(forge=forge)
        answers = github() | {"projects/:id": {"default_branch": "main"}}
        reader(fake(answers), facts, "develop")
        assert facts.protected.value is None
        assert "not a branch of origin" in facts.protected.unknown


def test_gitlab_looks_for_the_base_branch():
    answers = {
        "projects/:id": {"default_branch": "main"},
        "projects/:id/protected_branches": [{"name": "main"}],
    }
    for ref, expected in (("", True), ("origin/develop", False)):
        facts = sd.Facts(forge="gitlab")
        sd.read_gitlab(fake(answers), facts, ref)
        assert facts.protected.value is expected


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


@pytest.mark.parametrize(
    ("rules", "expected"),
    [
        ([{"name": "main"}], True),
        ([{"name": "release/*"}, {"name": "m*n"}], True),
        ([{"name": "*"}], True),
        ([{"name": "mai"}, {"name": "m.in"}, {"name": "main2"}], False),
        ([], False),
        (sd.Done(1, "", "HTTP 404"), None),
        ({"message": "odd"}, None),
    ],
)
def test_gitlab_protected(rules, expected):
    answers = {
        "projects/:id": {"default_branch": "main"},
        "projects/:id/protected_branches": rules,
    }
    facts = sd.Facts(forge="gitlab")
    sd.read_gitlab(fake(answers), facts)
    assert facts.protected.value is expected
    assert facts.merge_methods.unknown


@pytest.mark.parametrize(
    ("remotes", "platform", "expected"),
    [
        (sd.Done(0, "origin\n"), sd.Done(0, "gh"), "github"),
        (sd.Done(0, "origin\n"), sd.Done(0, "glab"), "gitlab"),
        (sd.Done(0, ""), sd.Done(0, "gh"), "none"),
        # A command that failed says nothing about the remotes.
        (sd.Done(124, "", "no answer in 30s"), sd.Done(0, "gh"), None),
        (sd.Done(0, "origin\n"), sd.Done(1, "", "no such file"), None),
        (sd.Done(0, "origin\n"), sd.Done(0, ""), None),
    ],
)
def test_forge_of(remotes, platform, expected):
    fact = sd.forge_of(lambda argv: remotes if argv[0] == "git" else platform)
    assert fact.value == expected
    assert bool(fact.unknown) is (expected is None)


def test_an_unknown_forge_leaves_its_cause_on_every_forge_fact(tmp_path):
    facts = sd.detect(tmp_path, lambda _: sd.Done(124, "", "no answer"), ".worktrees")
    assert facts.forge == "unknown"
    for item in (facts.base_branch, facts.protected, facts.merge_methods):
        assert item.unknown == "git cannot list the remotes: no answer"


@pytest.mark.parametrize("head", [None, "origin/trunk"])
def test_an_answer_without_its_field_is_unknown(head):
    clone = sd.Done(0, f"{head}\n") if head else sd.Done(1, "")
    for forge, reader, repo in (
        ("github", sd.read_github, "repos/{owner}/{repo}"),
        ("gitlab", sd.read_gitlab, "projects/:id"),
    ):
        answers = {
            repo: {},
            "refs/remotes/origin/HEAD": clone,
            f"{repo}/branches/trunk": {},
            f"{repo}/rules/branches/trunk": [],
        }
        facts = sd.Facts(forge=forge)
        reader(fake(answers), facts)
        assert facts.default_branch.value == (head and "trunk")
        assert facts.protected.value is None
        assert facts.protected.unknown


def test_scripts_that_the_ci_files_name(tmp_path):
    (tmp_path / "bin").mkdir()
    for name in ("bin/pick.sh", "gate.py", "unnamed.sh"):
        (tmp_path / name).touch()
    (tmp_path / "ci.yml").write_text(
        "run: ./bin/pick.sh && python3 gate.py\nrun: bin/gone.sh /etc/x.sh ../y.sh\n"
    )
    assert sd.named_scripts(tmp_path, ["ci.yml"]).value == ["bin/pick.sh", "gate.py"]


def dangling(path):
    path.symlink_to("gone.yml")


def looping(path):
    path.symlink_to(path.name)


def outside(path):
    path.symlink_to("/dev/zero")


def too_big(path):
    path.write_bytes(b"#" * (sd.CI_FILE_LIMIT + 1))


@pytest.mark.parametrize(
    ("make", "cause"),
    [
        (dangling, "cannot read"),
        (looping, "cannot read"),
        (outside, "outside this repo"),
        (type(sd.SCRIPTS).mkdir, "not a regular file"),
        (os.mkfifo, "not a regular file"),
        (too_big, "larger than"),
    ],
)
def test_a_ci_file_that_cannot_be_used_leaves_only_the_scripts_unknown(
    tmp_path, make, cause
):
    flows = tmp_path / ".github" / "workflows"
    flows.mkdir(parents=True)
    (tmp_path / "gate.py").touch()
    (flows / "a.yml").write_text("run: gate.py\n")
    make(flows / "x.yml")
    facts = sd.detect(tmp_path, fake({"remote": sd.Done(0, "")}), ".worktrees")
    assert facts.ci_scripts.value is None
    assert cause in facts.ci_scripts.unknown
    assert ".github/workflows/x.yml" in facts.ci_scripts.unknown
    assert facts.ci_scripts.unknown.endswith("; the other CI files name gate.py")
    assert facts.as_json()["ci_scripts"]["unknown"]
    assert len(facts.ci_files) == 2


def test_every_ci_file_that_cannot_be_used_is_named(tmp_path):
    fact = sd.named_scripts(tmp_path, ["a.yml", "b.yml"])
    assert fact.value is None
    assert "a.yml" in fact.unknown
    assert "b.yml" in fact.unknown
    assert "the other" not in fact.unknown


def test_a_ci_file_may_link_inside_the_repo_and_name_any_word(tmp_path):
    (tmp_path / "gate.py").touch()
    long = "x" * 5000
    (tmp_path / "real.yml").write_text(f"run: {long}.sh gate.py\n")
    (tmp_path / "ci.yml").symlink_to("real.yml")
    assert sd.named_scripts(tmp_path, ["ci.yml"]).value == ["gate.py"]


def test_one_long_word_in_a_ci_file_is_read_in_good_time(tmp_path):
    (tmp_path / "ci.yml").write_text("x" * sd.CI_FILE_LIMIT)
    started = time.monotonic()
    assert sd.named_scripts(tmp_path, ["ci.yml"]).value == []
    assert time.monotonic() - started < 10


@pytest.mark.parametrize(
    ("ref", "branch", "protected"),
    [("", "main", True), ("origin/develop", "develop", False)],
)
def test_detect_reads_the_base_branch_on_gitlab(tmp_path, ref, branch, protected):
    forge = fake(
        {
            "remote": sd.Done(0, "origin\n"),
            str(sd.SCRIPTS / "forge-platform.sh"): sd.Done(0, "glab"),
            "projects/:id": {"default_branch": "main"},
            "projects/:id/protected_branches": [{"name": "main"}],
        }
    )
    facts = sd.detect(tmp_path, forge, ".worktrees", ref)
    assert facts.forge == "gitlab"
    assert facts.base_branch.value == branch
    assert facts.protected.value is protected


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
    facts = sd.detect(tmp_path, fake({"remote": sd.Done(0, "")}), ".worktrees")
    assert facts.forge == "none"
    assert facts.ci_files == [".github/workflows/ci.yml", ".gitlab-ci.yml"]
    assert facts.codeowners == ["CODEOWNERS"]
    assert facts.legacy_yaml == [".claude/ci-wait.yml"]
