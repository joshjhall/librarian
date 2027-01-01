"""setup_questions: what librarian-setup asks, recommends and prints (#1385).

The recommendations live here, not in the skill's text, so that every run gives the
same advice for the same repo. Each carries its reason, and each can be declined.
"""

from __future__ import annotations

import json
import posixpath
import shlex
from collections.abc import Callable, Mapping
from urllib.parse import quote

from setup_detect import Facts, parameters

Value = str | list[str]
Question = dict[str, object]

LEVELS = [
    ("1", "Every step asks you, and so does each change to the host"),
    ("2", "Steps such as push, PR and merge ask you"),
    ("3", "Routine steps run alone. You approve each plan and each design decision"),
    ("4", "Nothing asks you, except a dead end or a critical issue's plan"),
]
DELIVERY = [
    ("pr-only", "Work reaches the default branch only through a PR"),
    ("direct", "Work is pushed to the default branch. No CI runs before the push"),
    ("either", "Each run may do either. Golems at levels 3 and 4 open a PR"),
]
METHOD_TEXT = {
    "squash": "One commit per PR",
    "merge": "All of the PR's commits, and a merge commit",
    "rebase": "All of the PR's commits, and no merge commit",
}
IDENTITY = [
    (
        "operator",
        "Golems use your own account. Every bypass you have is theirs too, so a"
        " ruleset with an admin bypass does not hold their merges",
    ),
    (
        "separate",
        "Golems use a bot or app that is on no bypass list. Code-owner review then"
        " holds their PRs, and you approve as yourself. You must create that account"
        " and give golems its token",
    ),
]
RULES = [
    ("required-checks", "Require status checks to pass"),
    ("code-owner-review", "Require review from Code Owners"),
    ("unattributed-approval", "Require an extra approval for unattributed changes"),
]


def question(
    key: str,
    ask: str,
    options: list[tuple[str, str]],
    recommended: Value | None,
    reason: str,
    multiple: bool = False,
) -> Question:
    return {
        "key": key,
        "question": ask,
        "options": [{"value": value, "meaning": text} for value, text in options],
        "multiple": multiple,
        "recommended": recommended,
        "reason": reason,
    }


def worktree_dir(facts: Facts, _: Mapping[str, Value]) -> Question:
    return question(
        "worktree.dir",
        "Where should the worktrees of this host go?",
        [(".worktrees", "Inside each repo")],
        ".worktrees",
        "It is what the scripts use when the key is unset, and it keeps each worktree"
        " beside its repo.",
    )


def level(facts: Facts, current: Mapping[str, Value]) -> Question:
    ask = "How much may a golem do on this host without asking you?"
    had = current.get("golem.level")
    if had in ("1", "2"):
        return question(
            "golem.level",
            ask,
            LEVELS,
            had,
            f"This host is already set to {had}. At 3, which setup recommends"
            " otherwise, push, PR and merge would no longer ask you.",
        )
    return question(
        "golem.level",
        ask,
        LEVELS,
        "3",
        "You approve each plan before any code is written. Unset, the level is 4,"
        " where a golem approves its own plan. A repo may set a lower level.",
    )


def base_ref(facts: Facts, current: Mapping[str, Value]) -> Question | None:
    branch = facts.default_branch.value
    if branch in (None, "main") and "branch.base_ref" not in current:
        return None
    if branch is None:
        return question(
            "branch.base_ref",
            "Which ref should new worktrees fork from?",
            [],
            None,
            "No recommendation: the default branch could not be read.",
        )
    ref = f"origin/{branch}"
    had = current.get("branch.base_ref")
    if had not in (None, ref):
        return question(
            "branch.base_ref",
            "Which ref should new worktrees fork from, and work be delivered to?",
            [(ref, "The default branch")],
            None,
            f"No recommendation: yours is {had}, and the default branch is {branch}."
            " Both can be right.",
        )
    return question(
        "branch.base_ref",
        "Which ref should new worktrees fork from, and work be delivered to?",
        [(ref, "The default branch")],
        ref,
        f"The default branch is {branch}. Unset, new worktrees fork from origin/main.",
    )


def delivery(facts: Facts, _: Mapping[str, Value]) -> Question:
    ask = "How may work reach the default branch?"
    if facts.forge == "none":
        reason = "No recommendation: a PR needs a remote, and this repo has none."
        return question("commit.default_branch", ask, DELIVERY, None, reason)
    if facts.forge == "unknown":
        reason = "No recommendation: the repo's forge could not be read."
        return question("commit.default_branch", ask, DELIVERY, None, reason)
    reason = "CI and review then run before anything lands on the default branch."
    if any(rule.get("type") == "pull_request" for rule in facts.rule_list()):
        reason += f" A ruleset on {facts.base_branch.value} already requires a PR."
    return question("commit.default_branch", ask, DELIVERY, "pr-only", reason)


def merge_method(facts: Facts, current: Mapping[str, Value]) -> Question:
    ask = "How should a PR be merged?"
    allowed = facts.merge_methods.value
    if not isinstance(allowed, list):
        return question(
            "merge.method",
            ask,
            list(METHOD_TEXT.items()),
            None,
            "No recommendation: which methods the forge allows could not be read"
            f" ({facts.merge_methods.unknown}). One that it does not allow stops every"
            " merge.",
        )
    options = [(name, METHOD_TEXT[name]) for name in allowed]
    if not allowed:
        reason = "No recommendation: the forge's settings together allow no method."
        return question("merge.method", ask, options, None, reason)
    if "squash" in allowed:
        reason = "Each PR becomes one commit, which is simple to revert."
    else:
        reason = f"The forge does not allow squash here. It allows {allowed[0]}."
    had = current.get("merge.method")
    if had is not None and had not in allowed:
        reason += f" It does not allow your current value, {had}, so merges stop."
    return question("merge.method", ask, options, allowed[0], reason)


def identity(facts: Facts, _: Mapping[str, Value]) -> Question:
    return question(
        "identity.golem",
        "Whose account on the forge do golems use?",
        IDENTITY,
        None,
        "No recommendation: answer with what is true today. A separate account is the"
        " stronger setup, but only once it exists.",
    )


def merge_paths(facts: Facts, current: Mapping[str, Value]) -> Question:
    paths = [f"/{name}" for name in facts.codeowners]
    if any(name.startswith(".github/workflows/") for name in facts.ci_files):
        paths.append("/.github/workflows/")
    if ".gitlab-ci.yml" in facts.ci_files:
        paths.append("/.gitlab-ci.yml")
    # These two name the checks that a merge waits for.
    gates = (".claude/ci-tiering.yml", ".claude/ci-wait.yml")
    paths += [f"/{name}" for name in facts.legacy_yaml if name in gates]
    had = current.get("review.human_merge_paths")
    kept = had if isinstance(had, list) else []
    wanted = [*kept, *(path for path in paths if path not in kept)]
    if not wanted:
        reason = "No recommendation: no CI or CODEOWNERS file was found."
    else:
        reason = (
            "These files decide whether a PR may merge, so a golem that could merge a"
            " change to them could weaken its own checks."
        )
        if facts.ci_scripts.value:
            reason += (
                " The CI files also name scripts of this repo. Add those that decide"
                " whether a PR may merge, such as one that picks the tests to run."
            )
        elif facts.ci_scripts.value is None:
            reason += (
                " Which scripts the CI files name is unknown:"
                f" {facts.ci_scripts.unknown}. Add those that decide whether a PR may"
                " merge."
            )
        if current.get("identity.golem") == "operator":
            reason += (
                " Golems use your account, so this list is all that stops them:"
                " a GitHub rule that you can bypass does not."
            )
    return question(
        "review.human_merge_paths",
        "Which files may only a human merge?",
        [(path, "Kept" if path in kept else "Found in this repo") for path in wanted],
        wanted or None,
        reason,
        multiple=True,
    )


def expected_rules(facts: Facts, current: Mapping[str, Value]) -> Question | None:
    if facts.forge != "github":
        return None
    had = current.get("review.expected_rules")
    kept = had if isinstance(had, list) else []
    wanted = ["required-checks"] if facts.ci_files else []
    reasons = []
    if kept:
        reasons.append(f"Your current rules are kept: {', '.join(kept)}.")
    if wanted:
        reasons.append("The repo has CI, so GitHub should refuse a PR that fails it.")
    who = current.get("identity.golem")
    if who == "separate":
        if facts.codeowners:
            wanted.append("code-owner-review")
        wanted.append("unattributed-approval")
        reasons.append("Golems have their own account, so you can approve their PRs.")
    elif who == "operator":
        reasons.append(
            "The two review rules are not added: golems open PRs as you, and GitHub"
            " does not let an author approve their own PR."
        )
    else:
        reasons.append(
            "The two review rules depend on identity.golem. Answer it first."
        )
    wanted = [*kept, *(rule for rule in wanted if rule not in kept)]
    if not wanted:
        reasons.insert(0, "No recommendation: no CI file was found.")
    reasons.append("A missing rule is a warning before a merge, never a refusal.")
    return question(
        "review.expected_rules",
        "Which GitHub rules should the branch that PRs merge into have?",
        RULES,
        wanted or None,
        " ".join(reasons),
        multiple=True,
    )


ASKED: tuple[Callable[[Facts, Mapping[str, Value]], Question | None], ...] = (
    worktree_dir,
    level,
    base_ref,
    delivery,
    merge_method,
    identity,
    merge_paths,
    expected_rules,
)


def questions(
    facts: Facts, current: Mapping[str, Value], strictest: str = ""
) -> list[Question]:
    """Every question that applies. ``current`` holds the files' values, by key.

    ``strictest`` is the lowest golem.level set on the host, by the file or the
    environment. The recommendation never goes above it.
    """
    basis = {**current, "golem.level": strictest} if strictest else current
    found = []
    for build in ASKED:
        item = build(facts, basis)
        if item is not None:
            found.append(item | {"current": current.get(str(item["key"]))})
    return found


def notes(facts: Facts, current: Mapping[str, Value]) -> list[str]:
    """What the user should know, and setup does not do for them."""
    found = []
    folder = str(current.get("worktree.dir", ".worktrees"))
    if facts.worktree_ignored.value is False:
        text = f"Git does not ignore {folder}."
        plain = posixpath.normpath(folder)
        if not plain.startswith(("/", "..")):
            text += f" Add this line to .gitignore: /{plain}/"
        found.append(text)
    if facts.default_branch.value is None and facts.base_branch.value is None:
        found.append(
            "The default branch is unknown. If it is not main, set branch.base_ref."
        )
    if facts.legacy_yaml:
        found.append(
            f"{', '.join(facts.legacy_yaml)}: deprecated, still read, and not changed"
            " by setup. docs/librarian-config.md says how to move them."
        )
    return found


# --- commands for the operator ---------------------------------------------------


def present_rules(facts: Facts) -> set[str]:
    """The expected_rules names that an active ruleset has (see merge-policy-drift)."""
    found = set()
    for rule in facts.rule_list():
        given = parameters(rule)
        if rule.get("type") == "pull_request":
            found.add("pull-request")
            if given.get("require_code_owner_review") is True:
                found.add("code-owner-review")
            if given.get("require_extra_approval_for_unattributed_changes") is True:
                found.add("unattributed-approval")
        elif rule.get("type") == "required_status_checks":
            if given.get("required_status_checks"):
                found.add("required-checks")
    return found


def wanted_rules(current: Mapping[str, Value]) -> list[str]:
    """The rules that the repo's file calls for."""
    expected = current.get("review.expected_rules")
    wanted = list(expected) if isinstance(expected, list) else []
    if current.get("commit.default_branch") == "pr-only":
        wanted.append("pull-request")
    return list(dict.fromkeys(wanted))


def missing_rules(facts: Facts, current: Mapping[str, Value]) -> list[str]:
    have = present_rules(facts)
    return [name for name in wanted_rules(current) if name not in have]


def ruleset(branch: str, missing: list[str], checks: list[str]) -> dict[str, object]:
    """A ruleset with the missing rules, and nobody on its bypass list.

    GitHub wants each name once, so the name says which rules it holds. A later run
    for other rules then does not collide with it.
    """
    held = [name for name in missing if name != "required-checks" or checks]
    rules: list[dict[str, object]] = []
    if {"pull-request", "code-owner-review", "unattributed-approval"} & set(missing):
        given: dict[str, object] = {
            "required_approving_review_count": 0,
            "dismiss_stale_reviews_on_push": False,
            "require_code_owner_review": "code-owner-review" in missing,
            "require_last_push_approval": False,
            "required_review_thread_resolution": False,
        }
        if "unattributed-approval" in missing:
            given["require_extra_approval_for_unattributed_changes"] = True
        rules.append({"type": "pull_request", "parameters": given})
    if "required-checks" in missing and checks:
        given = {
            "strict_required_status_checks_policy": False,
            "required_status_checks": [{"context": name} for name in checks],
        }
        rules.append({"type": "required_status_checks", "parameters": given})
    return {
        "name": f"librarian: {branch}: {', '.join(held)}",
        "target": "branch",
        "enforcement": "active",
        "bypass_actors": [],
        "conditions": {
            "ref_name": {"include": [f"refs/heads/{branch}"], "exclude": []}
        },
        "rules": rules,
    }


def gitlab_commands(facts: Facts, current: Mapping[str, Value]) -> str:
    """The same for GitLab, where a protected branch is what keeps work on MRs."""
    branch = str(facts.base_branch.value)
    if current.get("commit.default_branch") != "pr-only":
        return "# Nothing to print: commit.default_branch is not pr-only.\n"
    if facts.protected.value is True:
        return (
            f"# Nothing to print: {branch} is protected. Setup does not read who may"
            " push to it.\n"
        )
    name = shlex.quote(f"name={branch}")
    return (
        f"# Protects {branch}: nobody may push to it, and maintainers may merge MRs.\n"
        "# merge_access_level 30 lets developers merge too.\n"
        f"glab api --method POST projects/:id/protected_branches -f {name}"
        " -f push_access_level=0 -f merge_access_level=40\n"
    )


def github_commands(branch: str, missing: list[str], checks: list[str]) -> str:
    """Commands for the operator to read, edit and run. Setup never runs them."""
    lines = []
    if "required-checks" in missing and not checks:
        ref = quote(branch, safe="")
        path = shlex.quote(f"repos/{{owner}}/{{repo}}/commits/{ref}/check-runs")
        lines += [
            "# required-checks needs the name of a check. A name that never reports",
            "# blocks every merge, so list the real ones, then run forge-commands",
            "# again with --check NAME:",
            f"gh api {path} --jq '.check_runs[].name'",
        ]
    body = ruleset(branch, missing, checks)
    if body["rules"]:
        lines += [
            f"# Adds a ruleset to {branch}. Nobody can bypass it, you included.",
        ]
        if {"code-owner-review", "unattributed-approval"} & set(missing):
            lines.append("# The author of a PR cannot give the approval it asks for.")
        lines += [
            "gh api --method POST 'repos/{owner}/{repo}/rulesets' --input - <<'JSON'",
            json.dumps(body, indent=2),
            "JSON",
        ]
    return "".join(f"{line}\n" for line in lines)
