"""Unit tests for check-repo-baseline/ci_jobs.py (#1592, #1746).

tests/validate-repo-baseline-ci-hook-rules.sh owns the bash twin and the row that a
gap becomes.
"""

from __future__ import annotations

import pytest
from conftest import load_tool

ci_jobs = load_tool("plugins/review-audit/skills/check-repo-baseline/ci_jobs.py")
yaml_paths = load_tool("plugins/review-audit/skills/check-repo-baseline/yaml_paths.py")

SHA = "3d3c42e5aac5ba805825da76410c181273ba90b1"


def rows(text: str) -> list[tuple[int, str, str]]:
    return yaml_paths.flatten(text.splitlines())


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        ("on: pull_request", True),
        ("on: [push, pull_request]", True),
        ("on:\n  pull_request:\n    branches: [main]", True),
        ("on:\n  - pull_request", True),
        ("on:\n  pull_request_target:", False),
        ("on: push\njobs:\n  pull_request:\n    needs: x", False),
    ],
)
def test_triggered_by(text, expected):
    assert ci_jobs.triggered_by(rows(text), "pull_request") is expected


def test_read_jobs_leaves_out_gitlab_keywords():
    text = "stages: [a]\nvariables:\n  X: 1\nlint:\n  script: [x]"
    assert list(ci_jobs.read_jobs(rows(text), gitlab=True)) == ["lint"]


def gaps(text: str, gitlab: bool = False) -> str:
    """Why TEXT's gitleaks jobs miss part of a change."""
    found = rows(text)
    return "; ".join(
        ci_jobs.secret_range_gaps(found, ci_jobs.read_jobs(found, gitlab), gitlab)
    )


def secret_job(event: str, depth: str, run: str) -> str:
    return f"""\
on: {event}
jobs:
  s:
    steps:
      - uses: actions/checkout@{SHA} # v7.0.1
        with:
          fetch-depth: {depth}
      - run: {run}"""


@pytest.mark.parametrize(
    ("event", "depth", "run", "cause"),
    [
        ("pull_request", "0", "gitleaks git --log-opts=main..HEAD", None),
        ("pull_request", "1", "gitleaks git --log-opts=main..HEAD", "is shallow"),
        ("push", "0", "gitleaks git --log-opts=main..HEAD", "no full-history branch"),
        ("push", "0", "gitleaks detect", None),
        (
            "push",
            "0",
            "gitleaks detect --log-opts=HEAD~1..HEAD",
            "only the last commit",
        ),
        ("push", "0", "gitleaks git --log-opts=HEAD^..HEAD", "only the last commit"),
        ("push", "0", "gitleaks git --log-opts='HEAD~ HEAD'", "only the last commit"),
        ("push", "0", "gitleaks git --log-opts=HEAD~..HEAD", "only the last commit"),
        ("push", "0", "gitleaks git --log-opts=HEAD~~..HEAD", "no full-history"),
        ("push", "0", "gitleaks dir; true", "reads files and no commits"),
        ("push", "1", "x=$(gitleaks detect)", "is shallow"),
        ("push", "0", 'gitleaks git --log-opts="-n 1"', "only the last commit"),
        ("push", "0", "gitleaks git --log-opts=a..HEAD || true", "no full-history"),
        ("push", "0", "[ -n $BASE ] || BASE=x; gitleaks git --log-opts=$BASE..", None),
        ("push", "0", "gitleaks git --log-opts=${BASE:-x}..HEAD", None),
        ("push", "0", "gitleaks dir .", "reads files and no commits"),
        ("push", "1", "echo gitleaks detect", None),
        ("push", "0", "gitleaks detect --log-opts=HEAD~10..HEAD", "no full-history"),
        ("push", "0", "gitleaks --config x.toml dir .", "reads files and no commits"),
        ("push", "0", "gitleaks -c x.toml protect", "reads files and no commits"),
        ("push", "0", "gitleaks detect --no-git", "reads files and no commits"),
        ("push", "0", "gitleaks git --staged", "reads files and no commits"),
        ("push", "0", "gitleaks --verbose detect --source dir", None),
        ("push", "1", "git fetch --unshallow; gitleaks detect", None),
    ],
)
def test_secret_scan_range(event, depth, run, cause):
    found = gaps(secret_job(event, depth, run))
    assert found == "" if cause is None else cause in found


GIVE_UPS = ["true", ":", "exit", "exit 1", "return 0", "echo no base", "printf base"]


@pytest.mark.parametrize(
    ("step", "fires"),
    [
        *((f"mkdir x || {word}", True) for word in GIVE_UPS),
        *((f"x || {word}; test $BASE || BASE=y", False) for word in GIVE_UPS),
        ("x || true && test $BASE || BASE=y", False),
        ("x || returned $BASE", False),
        ("x || echo 'no; if base'", True),
        ('x || echo "no; if base" || test $BASE || y', False),
        ("if [ -f y ]; then z; fi", True),
        ('if [ -z "$BASE_SHA" ]; then z; fi', False),
    ],
)
def test_only_a_choice_of_range_counts_as_a_fallback(step, fires):
    text = secret_job("push", "0", "gitleaks git --log-opts=main..HEAD")
    assert bool(gaps(f"{text}\n      - run: {step}")) is fires


def test_a_scan_is_read_across_continued_lines():
    text = secret_job("push", "0", "|\n          gitleaks git \\\n            --no-git")
    assert "reads files and no commits" in gaps(text)


MR = "if: $CI_PIPELINE_SOURCE == 'merge_request_event'"


@pytest.mark.parametrize(
    ("rule", "fires"),
    [
        ("rules:\n    - if: $CI_PIPELINE_SOURCE == 'merge_request_event'", False),
        ("only: [merge_requests]", False),
        ("rules:\n    - if: $CI_PIPELINE_SOURCE != 'merge_request_event'", True),
        ("only: [main]", True),
        ("only: merge_requests", False),
        ("only: [main, merge_requests]", True),
        ("only:\n    - merge_requests\n    - main", True),
        ("only: {refs: [merge_requests]}", False),
        ("only: {refs: [merge_requests], changes: [a]}", False),
        ("only: {refs: [main, merge_requests]}", True),
        ("only: {refs: merge_requests}", False),
        ("only: {changes: [merge_requests]}", True),
        (f"rules:\n    - {MR}\n    - if: $CI_COMMIT_BRANCH", True),
        (f"rules:\n    - {MR}\n    - when: always", True),
        (f"rules:\n    - when: never\n    - {MR}", False),
        (f"rules:\n    - {{if: $CI_COMMIT_TAG, when: never}}\n    - {MR}", False),
        (f"rules:\n    - {MR}\n      when: never\n    - when: always", True),
        (f"rules:\n    - {MR}\n    - !reference [.x, rules]", False),
        ("rules:\n    - if: $X\n      variables: {BASE: main}", True),
        ("rules:\n    - if: $X\n      variables:\n        BASE: ${A:-b}", True),
        (f"rules: [{{{MR}}}]", False),
        (f"rules: [{{{MR}}}, {{when: always}}]", True),
        (f"rules: [{{when: never, if: $X}}, {{{MR}}}]", False),
        (f'rules: [{{if: "${{X}}", when: never}}, {{{MR}}}]', False),
        (f"rules:\n    - {{variables: {{A: b}}, when: never}}\n    - {MR}", False),
        (f"rules:\n    - *other\n    - {MR}", False),
        ("rules: [{if: $X, changes: [merge_request_templates/a]}]", True),
        ('rules: [{changes: [a], if: "$S == \\"merge_request_event\\""}]', False),
        ("only: {variables: [$S == 'merge_request_event']}", True),
        ("rules:\n    - if: $CI_MERGE_REQUEST_IID == null", True),
        ('rules:\n    - if: $CI_MERGE_REQUEST_IID == ""', True),
        ("rules:\n    - if: $CI_MERGE_REQUEST_IID != null", False),
        ('rules:\n    - if: $CI_MERGE_REQUEST_IID != ""', False),
        ('rules:\n    - if: $CI_MERGE_REQUEST_TARGET_BRANCH_NAME == "main"', False),
        ("rules:\n    - if: $CI_PIPELINE_SOURCE =~ /merge_request_event|web/", True),
        ("rules:\n    - if: $S =~ /^(merge_request_event|merge_group)$/", False),
        ("rules:\n    - if: $S !~ /merge_request_event/", True),
    ],
)
def test_a_gitlab_merge_request_job_always_has_a_base(rule, fires):
    text = f"""\
variables:
  GIT_DEPTH: 0
secret:scan:
  {rule}
  script:
    - gitleaks git --log-opts=main..HEAD"""
    found = gaps(text, gitlab=True)
    assert bool(found) is fires


@pytest.mark.parametrize(
    ("step", "text"),
    [
        ("echo scanning && gitleaks dir .", "reads files and no commits"),
        ("x=$(echo a) gitleaks dir .", "reads files and no commits"),
        ("echo start; gitleaks detect --log-opts=-1", "only the last commit"),
        (">\n          gitleaks\n          dir .", "reads files and no commits"),
        ("gitleaks git\n          --log-opts=-1", "only the last commit"),
    ],
)
def test_a_scan_is_found_after_a_message_or_over_lines(step, text):
    assert text in gaps(secret_job("push", "0", step))


def test_a_printed_scan_is_not_one():
    assert gaps(secret_job("push", "0", "echo gitleaks dir .")) == ""


@pytest.mark.parametrize(
    ("args", "ranged"),
    [
        ("--log-opts=main..HEAD", True),
        ("--log-opts=main...HEAD", True),
        ('--log-opts="$BASE..HEAD"', True),
        ('--log-opts "$BASE".."$HEAD"', True),
        ("--log-opts=${{ github.base_ref }}..HEAD", True),
        ("--log-opts=..HEAD", True),
        ("--log-opts=main..", True),
        ("--config ../.gitleaks.toml", False),
        ("--report-path=../out.json", False),
        ("--config a/../b.toml", False),
        ("--config '../b.toml'", False),
        ("..", False),
    ],
)
def test_a_parent_directory_is_not_a_commit_range(args, ranged):
    found = gaps(secret_job("push", "0", f"gitleaks git {args}"))
    assert bool(found) is ranged


def test_a_step_name_is_not_a_scan():
    text = secret_job("push", "0", "gitleaks git --log-opts=main..HEAD")
    text += "\n        name: Run gitleaks detect"
    assert "no full-history" in gaps(text)


def test_a_long_run_of_flags_is_read_in_linear_time():
    # Exponential backtracking would never finish this one.
    line = "gitleaks " + "-c " * 5000 + "x"
    assert gaps(secret_job("push", "1", line)) == ""


PR = "github.event_name == 'pull_request'"


def named(events):
    """The condition that the event is one of a JSON list."""
    return f"contains(fromJSON('{events}'), github.event_name)"


@pytest.mark.parametrize(
    ("condition", "fires"),
    [
        (PR, False),
        (f"${{{{ {PR} && (a || b) }}}}", False),
        (f"always() && ({PR} || github.event_name == 'merge_group')", False),
        (f"|\n      {PR} &&\n      github.actor != 'x'", False),
        (f"{PR} && !contains(github.actor, 'bot')", False),
        ("contains(fromJSON('[\"pull_request\"]'), github.event_name)", False),
        (f"github.event_name == 'push' || {PR}", True),
        (f"{PR} || github.ref == 'refs/heads/main'", True),
        (f"(a && {PR}) || b", True),
        ('contains(fromJSON(\'["push", "pull_request"]\'), github.event_name)', True),
        (named('["pull_request","schedule"]'), True),
        (named('["workflow_dispatch", "pull_request"]'), True),
        (named('["pull_request", "merge_group"]'), False),
        (named("[]"), True),
        (named('["pull_request"]') + " || " + named('["merge_group"]'), False),
        (named('["pull_request"]') + " || " + named('["schedule"]'), True),
        (named('["schedule"]') + " || " + named('["pull_request"]'), True),
        ("github['event_name'] == 'pull_request'", False),
        ("github.event['pull_request'].number", False),
        (f'{PR} && contains(fromJSON(\'["a", "b"]\'), github.actor)', False),
        (
            'contains(fromJSON(\'["a", "b"]\'), github.event.pull_request.base.ref)',
            False,
        ),
        ("${{ !github.event.pull_request.draft }}", True),
        ("github.event_name != 'pull_request'", True),
        ("github.event.pull_request", False),
        ("github.event.pull_request != null", False),
        ("github.event.pull_request == null", True),
        ("github.event.pull_request.draft == false", True),
        ("github.event.pull_request.number == 0", True),
        ("github.event.pull_request.title == ''", True),
        ("null == github.event.pull_request", True),
        ("github.event.pull_request.number <= 0", True),
        ("github.event.pull_request.number > 0", False),
        ("'pull_request' == github.event_name", False),
        ("github.event.pull_request.head.repo.fork != true", True),
        ("github.event.pull_request.head.repo.full_name == github.repository", False),
        (f"{PR} && github.event.pull_request.draft == false", False),
    ],
)
def test_a_job_that_only_pull_requests_start_always_has_a_base(condition, fires):
    text = secret_job("push", "0", "gitleaks git --log-opts=main..HEAD")
    guard = f"  s:\n    if: {condition}\n"
    assert bool(gaps(text.replace("  s:\n", guard))) is fires


def test_a_step_condition_chooses_no_range():
    text = secret_job("push", "0", "gitleaks git --log-opts=main..HEAD")
    text += f"\n        if: github.event_name == 'push' || {PR}"
    assert "no full-history" in gaps(text)


@pytest.mark.parametrize(
    ("extra", "fires"),
    [
        ("", True),
        ("\n  extends: .x", False),
        ('\n  variables: {GIT_DEPTH: "0"}', False),
        ("\n  variables: {GIT_DEPTH: 20}", True),
    ],
)
def test_a_gitlab_job_may_set_or_inherit_its_depth(extra, fires):
    text = f"leaks:\n  script: [x]{extra}\n  before_script:\n    - gitleaks detect"
    found = gaps(text, gitlab=True)
    assert bool(found) is fires
