"""Unit tests for plugins/workflow/scripts/setup_questions.py (#1385)."""

from __future__ import annotations

import json

import pytest
from conftest import load_tool

sq = load_tool("plugins/workflow/scripts/setup_questions.py")


def fact(value, unknown=""):
    return type(sq.Facts().rules)(value, unknown)


def facts(**changes):
    base = {
        "forge": "github",
        "default_branch": fact("main"),
        "base_branch": fact("main"),
        "merge_methods": fact(["squash", "merge", "rebase"]),
        "rules": fact([]),
        "ci_files": [".github/workflows/ci.yml"],
        "codeowners": ["CODEOWNERS"],
    }
    return sq.Facts(**(base | changes))


def asked(given, current=None):
    return {item["key"]: item for item in sq.questions(given, current or {})}


CASES = [
    facts(),
    facts(forge="none", default_branch=fact(None, "x"), merge_methods=fact(None, "x")),
    facts(forge="gitlab", ci_files=[], codeowners=[]),
    facts(merge_methods=fact([]), default_branch=fact("trunk")),
]


@pytest.mark.parametrize("given", CASES)
@pytest.mark.parametrize("who", [None, "operator", "separate"])
def test_every_question_has_a_reason_and_says_when_it_recommends_nothing(given, who):
    found = asked(given, {"identity.golem": who} if who else {})
    for item in found.values():
        assert item["reason"]
        if item["recommended"] is None:
            assert "No recommendation" in item["reason"]


@pytest.mark.parametrize(
    ("methods", "expected"),
    [
        (["squash", "merge"], "squash"),
        (["rebase"], "rebase"),
        ([], None),
        (None, None),
    ],
)
def test_the_merge_method_is_one_the_forge_allows(methods, expected):
    item = asked(facts(merge_methods=fact(methods, "x")))["merge.method"]
    assert item["recommended"] == expected


def test_unknown_merge_methods_are_offered_with_the_cause():
    given = facts(merge_methods=fact(None, "main has a merge queue"))
    item = asked(given, {"merge.method": "squash"})["merge.method"]
    assert item["recommended"] is None
    assert "could not be read (main has a merge queue)" in item["reason"]


def test_a_current_method_that_is_not_allowed_is_named():
    given = facts(merge_methods=fact(["squash"]))
    item = asked(given, {"merge.method": "rebase"})["merge.method"]
    assert item["current"] == "rebase"
    assert "rebase, so merges stop" in item["reason"]


def test_base_ref_is_asked_only_when_it_matters():
    assert "branch.base_ref" not in asked(facts())
    item = asked(facts(default_branch=fact("trunk")))["branch.base_ref"]
    assert item["recommended"] == "origin/trunk"
    given = facts(default_branch=fact(None, "x"))
    assert "branch.base_ref" not in asked(given)
    assert asked(given, {"branch.base_ref": "origin/x"})["branch.base_ref"]["current"]


@pytest.mark.parametrize(
    ("who", "expected"),
    [
        (None, ["required-checks"]),
        ("operator", ["required-checks"]),
        ("separate", ["required-checks", "code-owner-review", "unattributed-approval"]),
    ],
)
def test_review_rules_need_someone_else_to_approve(who, expected):
    item = asked(facts(), {"identity.golem": who} if who else {})
    assert item["review.expected_rules"]["recommended"] == expected


@pytest.mark.parametrize(
    ("forge", "rules", "expected", "ruled"),
    [
        ("none", [], None, False),
        ("unknown", [], None, False),
        ("gitlab", [], "pr-only", False),
        ("github", [], "pr-only", False),
        ("github", [{"type": "pull_request"}], "pr-only", True),
    ],
)
def test_delivery(forge, rules, expected, ruled):
    item = asked(facts(forge=forge, rules=fact(rules)))["commit.default_branch"]
    assert item["recommended"] == expected
    assert ("already requires a PR" in item["reason"]) is ruled


@pytest.mark.parametrize("who", ["operator", "separate", None])
@pytest.mark.parametrize("files", [[], [".github/workflows/ci.yml"]])
def test_expected_rules_keep_what_the_user_has(who, files):
    current = {"review.expected_rules": ["code-owner-review"]}
    current |= {"identity.golem": who} if who else {}
    item = asked(facts(ci_files=files), current)["review.expected_rules"]
    assert item["recommended"][0] == "code-owner-review"
    assert item["recommended"].count("code-owner-review") == 1
    assert ("required-checks" in item["recommended"]) is bool(files)
    assert "kept: code-owner-review" in item["reason"]


def test_a_base_ref_of_the_users_own_is_not_argued_with():
    item = asked(facts(), {"branch.base_ref": "origin/develop"})["branch.base_ref"]
    assert item["recommended"] is None
    assert "origin/develop" in item["reason"]
    item = asked(facts(), {"branch.base_ref": "origin/main"})["branch.base_ref"]
    assert item["recommended"] == "origin/main"


def test_expected_rules_are_a_github_matter():
    assert "review.expected_rules" not in asked(facts(forge="gitlab"))


def test_merge_paths_keep_what_the_user_has():
    current = {"review.human_merge_paths": ["/mine", "/CODEOWNERS"]}
    item = asked(facts(), current)["review.human_merge_paths"]
    assert item["recommended"] == ["/mine", "/CODEOWNERS", "/.github/workflows/"]


def test_merge_paths_name_each_file_that_gates_a_merge():
    given = facts(
        codeowners=[],
        ci_files=[".gitlab-ci.yml"],
        legacy_yaml=[".claude/ci-wait.yml", ".claude/pre-review.yml"],
        ci_scripts=fact(["bin/pick.sh"]),
    )
    item = asked(given)["review.human_merge_paths"]
    assert item["recommended"] == ["/.gitlab-ci.yml", "/.claude/ci-wait.yml"]
    assert "name scripts" in item["reason"]
    assert "all that stops them" not in item["reason"]
    item = asked(facts(), {"identity.golem": "operator"})["review.human_merge_paths"]
    assert "all that stops them" in item["reason"]
    assert "name scripts" not in item["reason"]


@pytest.mark.parametrize(
    ("scripts", "said"),
    [
        (fact(["a.sh"]), "also name scripts"),
        (fact([]), None),
        (fact(None, "cannot read x.yml"), "is unknown: cannot read x.yml. Add"),
    ],
)
def test_merge_paths_tell_unknown_scripts_from_none(scripts, said):
    item = asked(facts(ci_scripts=scripts))["review.human_merge_paths"]
    assert item["recommended"] == ["/CODEOWNERS", "/.github/workflows/"]
    assert ("script" in item["reason"]) is bool(said)
    assert (said or "") in item["reason"]


@pytest.mark.parametrize(
    ("policy", "protected", "expected"),
    [
        ("pr-only", False, "-f 'name=a b' -f push_access_level=0"),
        ("pr-only", True, "is protected"),
        ("either", False, "not pr-only"),
    ],
)
def test_gitlab_commands(policy, protected, expected):
    given = facts(base_branch=fact("a b"), protected=fact(protected))
    text = sq.gitlab_commands(given, {"commit.default_branch": policy})
    assert expected in text
    assert ("POST" in text) is (policy == "pr-only" and not protected)


def test_notes():
    given = facts(
        worktree_ignored=fact(False),
        default_branch=fact(None, "x"),
        base_branch=fact(None, "x"),
        legacy_yaml=[".claude/ci-wait.yml"],
    )
    found = sq.notes(given, {"worktree.dir": "wt"})
    assert "/wt/" in found[0]
    assert "branch.base_ref" in found[1]
    assert ".claude/ci-wait.yml" in found[2]
    assert sq.notes(facts(), {}) == []
    assert sq.notes(facts(default_branch=fact(None, "x")), {}) == []


@pytest.mark.parametrize(
    ("folder", "line"),
    [
        ("wt/", ": /wt/"),
        ("./wt", ": /wt/"),
        ("a//b", ": /a/b/"),
        ("/abs/wt", None),
        ("../wt", None),
    ],
)
def test_the_gitignore_line_matches_the_folder(folder, line):
    given = facts(worktree_ignored=fact(False))
    (note,) = sq.notes(given, {"worktree.dir": folder})
    assert note.endswith(line) if line else ".gitignore" not in note


PULL = {"type": "pull_request", "parameters": {"require_code_owner_review": True}}
CHECKS = {
    "type": "required_status_checks",
    "parameters": {"required_status_checks": [{"context": "ci"}]},
}


@pytest.mark.parametrize(
    ("rules", "missing"),
    [
        ([], ["required-checks", "code-owner-review", "pull-request"]),
        ([PULL], ["required-checks"]),
        ([CHECKS], ["code-owner-review", "pull-request"]),
        ([PULL, CHECKS], []),
    ],
)
def test_missing_rules(rules, missing):
    current = {
        "review.expected_rules": ["required-checks", "code-owner-review"],
        "commit.default_branch": "pr-only",
    }
    assert sq.missing_rules(facts(rules=fact(rules)), current) == missing


EXTRA = "require_extra_approval_for_unattributed_changes"


@pytest.mark.parametrize(
    ("rule", "name", "missing"),
    [
        ({"type": "pull_request", "parameters": {EXTRA: True}}, 1, []),
        ({"type": "pull_request", "parameters": {EXTRA: False}}, 1, [1]),
        (
            {
                "type": "required_status_checks",
                "parameters": {"required_status_checks": []},
            },
            0,
            [0],
        ),
    ],
)
def test_a_rule_counts_only_when_it_is_on(rule, name, missing):
    names = ["required-checks", "unattributed-approval"]
    current = {"review.expected_rules": [names[name]]}
    found = sq.missing_rules(facts(rules=fact([rule])), current)
    assert found == [names[n] for n in missing]


def payload(text):
    return json.loads(text.split("<<'JSON'\n")[1].split("\nJSON\n")[0])


def test_the_printed_ruleset_has_only_what_is_missing():
    text = sq.github_commands("main", ["required-checks"], ["Merge gate"])
    body = payload(text)
    assert [rule["type"] for rule in body["rules"]] == ["required_status_checks"]
    assert body["bypass_actors"] == []
    assert body["conditions"]["ref_name"]["include"] == ["refs/heads/main"]
    body = payload(sq.github_commands("main", ["code-owner-review"], []))
    given = body["rules"][0]["parameters"]
    assert given["require_code_owner_review"] is True
    assert "require_extra_approval_for_unattributed_changes" not in given


def test_the_printed_ruleset_asks_for_the_unattributed_approval():
    body = payload(sq.github_commands("main", ["unattributed-approval"], []))
    assert body["rules"][0]["parameters"][EXTRA] is True


def test_a_second_ruleset_does_not_reuse_the_first_ones_name():
    missing = ["pull-request", "required-checks"]
    first = payload(sq.github_commands("main", missing, []))
    second = payload(sq.github_commands("main", ["required-checks"], ["ci"]))
    assert first["name"] == "librarian: main: pull-request"
    assert second["name"] == "librarian: main: required-checks"


def test_an_unnamed_check_is_looked_up_and_never_invented():
    text = sq.github_commands("main", ["required-checks"], [])
    assert "POST" not in text
    assert "check-runs" in text


def test_the_check_runs_path_encodes_the_branch():
    text = sq.github_commands("fix/a#1%", ["required-checks"], [])
    assert "/commits/fix%2Fa%231%25/check-runs'" in text


@pytest.mark.parametrize("who", [None, "operator", "separate"])
def test_whose_account_golems_use_is_never_recommended(who):
    item = asked(facts(), {"identity.golem": who} if who else {})["identity.golem"]
    assert item["recommended"] is None
    assert [option["value"] for option in item["options"]] == ["operator", "separate"]


@pytest.mark.parametrize(
    ("current", "strictest", "expected"),
    [
        (None, "", "3"),
        ("1", "", "1"),
        ("2", "", "2"),
        ("3", "", "3"),
        ("4", "", "3"),
        ("4", "2", "2"),
        (None, "1", "1"),
    ],
)
def test_the_level_recommended_is_never_looser(current, strictest, expected):
    values = {"golem.level": current} if current else {}
    found = {q["key"]: q for q in sq.questions(facts(), values, strictest)}
    item = found["golem.level"]
    assert item["recommended"] == expected
    assert item["current"] == current
    if expected != "3":
        assert f"already set to {expected}" in item["reason"]
