"""setup_detect: what librarian-setup can find out about a repo and its host (#1385).

Read-only: every forge call is a GET or a GraphQL query, and nothing here writes a
file. A fact that cannot be read is unknown, with the cause. It is never replaced by a
guess.
"""

from __future__ import annotations

import json
import os
import re
import stat
import subprocess
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path, PurePosixPath
from urllib.parse import quote

SCRIPTS = Path(__file__).resolve().parent
TIMEOUT = 30
CI_FILE_LIMIT = 1024 * 1024  # bytes
METHODS = ("squash", "merge", "rebase")
CODEOWNERS = (
    "CODEOWNERS",
    ".github/CODEOWNERS",
    ".gitlab/CODEOWNERS",
    "docs/CODEOWNERS",
)
# delivery-policy.sh asks the same.
QUEUE_QUERY = (
    "query=query($o:String!,$n:String!,$b:String!){repository(owner:$o,name:$n)"
    "{mergeQueue(branch:$b){configuration{mergeMethod}}}}"
)
LEGACY_YAML = ("ci-tiering.yml", "ci-wait.yml", "pre-review.yml")


@dataclass(frozen=True)
class Done:
    rc: int
    out: str
    err: str = ""


Runner = Callable[[list[str]], Done]


@dataclass(frozen=True)
class Fact:
    """A value, or None with the reason it is unknown."""

    value: object
    unknown: str = ""

    def as_json(self) -> dict[str, object]:
        if self.value is None:
            return {"value": None, "unknown": self.unknown}
        return {"value": self.value}


@dataclass
class Facts:
    forge: str = "none"  # github | gitlab | none | unknown
    default_branch: Fact = Fact(None, "not read")
    base_branch: Fact = Fact(None, "not read")  # where PRs merge; has the rules below
    protected: Fact = Fact(None, "not read")
    merge_methods: Fact = Fact(None, "not read")
    rules: Fact = Fact(None, "not read")  # the raw GitHub rules
    worktree_ignored: Fact = Fact(None, "not read")
    plugin_access: Fact = Fact(None, "not read")
    ci_scripts: Fact = Fact(None, "not read")
    codeowners: list[str] = field(default_factory=list)
    ci_files: list[str] = field(default_factory=list)
    legacy_yaml: list[str] = field(default_factory=list)

    def as_json(self) -> dict[str, object]:
        rules = self.rules
        if rules.value is not None:
            rules = Fact(sorted({str(rule.get("type")) for rule in self.rule_list()}))
        return {
            "forge": self.forge,
            "default_branch": self.default_branch.as_json(),
            "base_branch": self.base_branch.as_json(),
            "protected": self.protected.as_json(),
            "ruleset_rules": rules.as_json(),
            "merge_methods": self.merge_methods.as_json(),
            "worktree_dir_ignored": self.worktree_ignored.as_json(),
            "plugin_access": self.plugin_access.as_json(),
            "codeowners": self.codeowners,
            "ci_files": self.ci_files,
            "ci_scripts": self.ci_scripts.as_json(),
            "legacy_yaml": self.legacy_yaml,
        }

    def rule_list(self) -> list[dict]:
        return self.rules.value if isinstance(self.rules.value, list) else []


def runner(root: Path) -> Runner:
    """Run a command in ROOT, with a time limit and nothing to read from."""
    # A git hook's GIT_DIR and the like would make git answer for another repository.
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env |= {"GH_PROMPT_DISABLED": "1", "NO_COLOR": "1", "NO_PROMPT": "1"}

    def run(argv: list[str]) -> Done:
        try:
            done = subprocess.run(
                argv,
                cwd=root,
                env=env,
                stdin=subprocess.DEVNULL,
                capture_output=True,
                encoding="utf-8",
                errors="replace",
                timeout=TIMEOUT,
                check=False,
            )
        except subprocess.TimeoutExpired:
            return Done(124, "", f"no answer in {TIMEOUT}s")
        except OSError as exc:
            return Done(127, "", f"{argv[0]}: {exc.strerror}")
        return Done(done.returncode, done.stdout, done.stderr)

    return run


def why(done: Done) -> str:
    """The first line of stderr, or the exit code."""
    lines = done.err.strip().splitlines()
    return lines[0] if lines else f"exit {done.rc}"


def documents(text: str) -> list[object]:
    """Every JSON document in TEXT: --paginate may print one per page."""
    decoder = json.JSONDecoder()
    found = []
    rest = text.strip()
    while rest:
        value, end = decoder.raw_decode(rest)
        found.append(value)
        rest = rest[end:].strip()
    return found


def ask(run: Runner, cli: str, path: str, kind: type, *flags: str) -> Fact:
    """GET one path of the forge's API. An answer of another shape is unknown."""
    done = run([cli, "api", *flags, path])
    if done.rc != 0:
        return Fact(None, f"{cli} cannot read {path}: {why(done)}")
    try:
        pages = documents(done.out)
    except ValueError:
        pages = []
    if not pages or not all(isinstance(page, kind) for page in pages):
        return Fact(None, f"{cli}'s answer for {path} is not usable")
    if kind is list:
        rows = [row for page in pages for row in page]
        if not all(isinstance(row, dict) for row in rows):
            return Fact(None, f"{cli}'s answer for {path} is not usable")
        return Fact(rows)
    return Fact(pages[0])


def text_field(answer: Fact, name: str) -> Fact:
    if not isinstance(answer.value, dict):
        return answer
    value = answer.value.get(name)
    if isinstance(value, str) and value:
        return Fact(value)
    return Fact(None, f"the forge's answer has no {name}")


def local_default_branch(run: Runner, because: str) -> Fact:
    """What the clone recorded for origin, when the forge did not say."""
    done = run(["git", "symbolic-ref", "--short", "refs/remotes/origin/HEAD"])
    name = done.out.strip().removeprefix("origin/")
    return Fact(name) if done.rc == 0 and name else Fact(None, because)


def base_of(ref: str, default: Fact) -> Fact:
    """The branch that work is delivered to: REF as base-ref.sh reads it, or DEFAULT."""
    if not ref:
        return default
    for prefix in ("origin/", "refs/remotes/origin/"):
        if ref.startswith(prefix) and ref != prefix:
            return Fact(ref.removeprefix(prefix))
    return Fact(None, f"branch.base_ref is {ref}, which is not a branch of origin")


def parameters(rule: dict) -> dict:
    value = rule.get("parameters")
    return value if isinstance(value, dict) else {}


def has_queue_rule(rules: Fact) -> bool:
    found = rules.value if isinstance(rules.value, list) else []
    return any(rule.get("type") == "merge_queue" for rule in found)


def member(value: object, name: str) -> object:
    return value.get(name) if isinstance(value, dict) else None


def unruled_queue(run: Runner, branch: str) -> Fact:
    """How BRANCH's merge queue merges, or "none" if it has no queue.

    The branch's rules leave out a queue that classic protection sets up (#1943).
    """
    names = ["-F", "o={owner}", "-F", "n={repo}", "-f", f"b={branch}"]
    done = run(["gh", "api", "graphql", *names, "-f", QUEUE_QUERY])
    # gh fails when one field is refused, yet prints the rest.
    try:
        answer = json.loads(done.out)
    except ValueError:
        answer = None
    repo = member(member(answer, "data"), "repository")
    queue = member(repo, "mergeQueue")
    if isinstance(queue, dict):
        method = member(queue.get("configuration"), "mergeMethod")
        if isinstance(method, str) and method:
            return Fact(method.lower())
        return Fact(
            None,
            f"{branch} has a merge queue, but this token cannot read how it merges",
        )
    # A refused queue is null too, and then the answer has errors.
    asked = isinstance(repo, dict) and "mergeQueue" in repo and queue is None
    if asked and done.rc == 0 and not member(answer, "errors"):
        return Fact("none")
    cause = why(done) if done.rc != 0 else "the answer is not usable"
    return Fact(None, f"gh cannot tell whether {branch} has a merge queue: {cause}")


def github_methods(repo: Fact, rules: Fact, queue: Fact) -> Fact:
    """The methods that the repo's buttons and the branch's rules all allow.

    QUEUE is unruled_queue's answer. It counts only when no rule names a queue.
    """
    if not isinstance(repo.value, dict):
        return repo
    if not isinstance(rules.value, list):
        return rules
    buttons = [
        repo.value.get(f"allow_{name}")
        for name in ("squash_merge", "merge_commit", "rebase_merge")
    ]
    if not all(isinstance(button, bool) for button in buttons):
        return Fact(None, "this token cannot read the repo's merge settings")
    allowed = [m for m, on in zip(METHODS, buttons, strict=True) if on]
    if not has_queue_rule(rules):
        if queue.value is None:
            return queue
        if queue.value != "none":
            allowed = [m for m in allowed if m == queue.value]
    for rule in rules.value:
        kind, given = rule.get("type"), parameters(rule)
        if kind == "pull_request":
            only = given.get("allowed_merge_methods")
            if isinstance(only, list):
                allowed = [m for m in allowed if m in only]
        elif kind == "merge_queue":
            method = given.get("merge_method")
            if not isinstance(method, str):
                return Fact(None, "the merge queue's rule does not say how it merges")
            allowed = [m for m in allowed if m == method.lower()]
        elif kind == "required_linear_history":
            allowed = [m for m in allowed if m != "merge"]
    return Fact(allowed)


def gitlab_methods(project: Fact) -> Fact:
    """Same reading as delivery-policy.sh: GitLab merges by the project's method."""
    if not isinstance(project.value, dict):
        return project
    method = project.value.get("merge_method")
    squash = project.value.get("squash_option")
    if not isinstance(method, str) or not isinstance(squash, str):
        return Fact(None, "the project's answer has no merge_method or squash_option")
    allowed = [] if squash == "never" else ["squash"]
    if squash != "always":
        allowed.append("rebase" if method == "ff" else "merge")
    return Fact(allowed)


def read_github(run: Runner, facts: Facts, base_ref: str = "") -> None:
    repo = ask(run, "gh", "repos/{owner}/{repo}", dict)
    facts.default_branch = text_field(repo, "default_branch")
    if facts.default_branch.value is None:
        facts.default_branch = local_default_branch(run, facts.default_branch.unknown)
    branch = facts.base_branch = base_of(base_ref, facts.default_branch)
    if branch.value is None:
        unread = Fact(None, f"the base branch is unknown: {branch.unknown}")
        facts.rules = facts.protected = facts.merge_methods = unread
        return
    name = quote(str(branch.value), safe="")
    facts.rules = ask(
        run, "gh", f"repos/{{owner}}/{{repo}}/rules/branches/{name}", list, "--paginate"
    )
    answer = ask(run, "gh", f"repos/{{owner}}/{{repo}}/branches/{name}", dict)
    facts.protected = answer
    if isinstance(answer.value, dict):
        on = answer.value.get("protected")
        facts.protected = (
            Fact(on)
            if isinstance(on, bool)
            else Fact(None, "the answer does not say whether the branch is protected")
        )
    queue = Fact(None, "a rule names the merge queue")
    if not has_queue_rule(facts.rules):
        queue = unruled_queue(run, str(branch.value))
    facts.merge_methods = github_methods(repo, facts.rules, queue)


def read_gitlab(run: Runner, facts: Facts, base_ref: str = "") -> None:
    facts.rules = Fact(None, "GitLab has no rulesets")
    project = ask(run, "glab", "projects/:id", dict)
    facts.default_branch = text_field(project, "default_branch")
    if facts.default_branch.value is None:
        facts.default_branch = local_default_branch(run, facts.default_branch.unknown)
    facts.merge_methods = gitlab_methods(project)
    facts.base_branch = base_of(base_ref, facts.default_branch)
    if facts.base_branch.value is None:
        why_not = f"the base branch is unknown: {facts.base_branch.unknown}"
        facts.protected = Fact(None, why_not)
        return
    # The whole list, because asking for one name misses a wildcard such as `ma*`.
    answer = ask(run, "glab", "projects/:id/protected_branches", list, "--paginate")
    facts.protected = answer
    if isinstance(answer.value, list):
        names = [str(rule.get("name")) for rule in answer.value]
        branch = str(facts.base_branch.value)
        facts.protected = Fact(any(covers(name, branch) for name in names))


def covers(rule: str, branch: str) -> bool:
    """Whether a GitLab protection rule, in which * is any text, names BRANCH."""
    pattern = ".*".join(re.escape(part) for part in rule.split("*"))
    return re.fullmatch(pattern, branch) is not None


def forge_of(run: Runner) -> Fact:
    """github, gitlab, or none for a repo with no remote."""
    remotes = run(["git", "remote"])
    if remotes.rc != 0:
        return Fact(None, f"git cannot list the remotes: {why(remotes)}")
    if not remotes.out.strip():
        return Fact("none")
    helper = str(SCRIPTS / "forge-platform.sh")
    done = run(["bash", "-c", '. "$1" && fp_detect', "_", helper])
    name = {"gh": "github", "glab": "gitlab"}.get(done.out.strip())
    if done.rc != 0 or name is None:
        return Fact(None, f"forge-platform.sh names no forge: {why(done)}")
    return Fact(name)


def ignored(run: Runner, directory: str) -> Fact:
    """Whether git ignores a worktree made in DIRECTORY."""
    done = run(["git", "check-ignore", "-q", "--", f"{directory}/issue-1"])
    if done.rc in (0, 1):
        return Fact(done.rc == 0)
    return Fact(None, f"git check-ignore: {why(done)}")


def plugin_access(run: Runner) -> Fact:
    """golem-launch.sh's own answer. It writes no settings either."""
    done = run(["bash", str(SCRIPTS / "golem-launch.sh"), "plugin-dir", "check"])
    rows = dict(line.split("=", 1) for line in done.out.splitlines() if "=" in line)
    if "plugin_dir_status" not in rows:
        return Fact(None, f"golem-launch.sh plugin-dir: {why(done)}")
    return Fact({key.removeprefix("plugin_dir_"): rows[key] for key in rows})


def workflow_files(root: Path) -> list[str]:
    found = []
    folder = root / ".github" / "workflows"
    if folder.is_dir():
        found = [
            f".github/workflows/{item.name}"
            for item in sorted(folder.iterdir())
            if item.suffix in (".yml", ".yaml")
        ]
    if (root / ".gitlab-ci.yml").is_file():
        found.append(".gitlab-ci.yml")
    return found


def ci_text(root: Path, name: str) -> Fact:
    """The text of one CI file. Git can commit a link, so it may lead anywhere."""
    try:
        real = Path(os.path.realpath(root / name, strict=True))
        if not real.is_relative_to(os.path.realpath(root)):
            return Fact(None, f"{name} is a link to a place outside this repo")
        if not stat.S_ISREG(real.stat().st_mode):
            return Fact(None, f"{name} is not a regular file")
        with real.open("rb") as source:
            data = source.read(CI_FILE_LIMIT + 1)
    except OSError as exc:
        return Fact(None, f"cannot read {name}: {exc.strerror}")
    if len(data) > CI_FILE_LIMIT:
        return Fact(None, f"{name} is larger than {CI_FILE_LIMIT} bytes")
    return Fact(data.decode("utf-8", errors="replace"))


def named_scripts(root: Path, files: list[str]) -> Fact:
    """Scripts of this repo whose path is written in one of FILES.

    Unknown if a file cannot be used. The cause then lists what the others name.
    """
    found = set()
    causes = []
    for name in files:
        text = ci_text(root, name)
        if text.value is None:
            causes.append(text.unknown)
            continue
        # Starting only where a word starts keeps one long word from taking minutes.
        words = r"(?<![\w./-])[\w./-]+\.(?:sh|py|rb|ts|[cm]?js)\b"
        for word in re.findall(words, str(text.value)):
            path = PurePosixPath(word)
            inside = not path.is_absolute() and ".." not in path.parts
            # os.path.isfile, because Path.is_file raises for a name that is too long.
            if inside and os.path.isfile(root / path):
                found.add(str(path))
    if causes:
        if found:
            causes.append(f"the other CI files name {', '.join(sorted(found))}")
        return Fact(None, "; ".join(causes))
    return Fact(sorted(found))


def detect(root: Path, run: Runner, worktree_dir: str, base_ref: str = "") -> Facts:
    forge = forge_of(run)
    facts = Facts(forge=str(forge.value or "unknown"))
    if facts.forge == "github":
        read_github(run, facts, base_ref)
    elif facts.forge == "gitlab":
        read_gitlab(run, facts, base_ref)
    else:
        unread = Fact(None, forge.unknown or "the repo has no remote")
        facts.protected = facts.merge_methods = facts.rules = unread
        facts.default_branch = local_default_branch(run, unread.unknown)
        facts.base_branch = base_of(base_ref, facts.default_branch)
    facts.worktree_ignored = ignored(run, worktree_dir)
    facts.plugin_access = plugin_access(run)
    facts.codeowners = [name for name in CODEOWNERS if (root / name).is_file()]
    facts.ci_files = workflow_files(root)
    facts.ci_scripts = named_scripts(root, facts.ci_files)
    facts.legacy_yaml = [
        f".claude/{name}" for name in LEGACY_YAML if (root / ".claude" / name).is_file()
    ]
    return facts
