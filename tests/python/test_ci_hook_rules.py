"""Unit tests for check-repo-baseline/ci_hook_rules.py (#1592).

The YAML reader and the predicates are tested as functions, and each rule through
`scan` with a collected list of rows. tests/validate-repo-baseline-ci-hook-rules.sh
owns the CLI, the bash twin and the rendered-scaffold fixtures.
"""

from __future__ import annotations

import re

import pytest
from conftest import load_tool

rules = load_tool("plugins/review-audit/skills/check-repo-baseline/ci_hook_rules.py")

SHA = "3d3c42e5aac5ba805825da76410c181273ba90b1"
CI = ".github/workflows/ci.yml"


def rows(text: str) -> list[tuple[int, str, str]]:
    return rules.flatten(text.splitlines())


# --- the YAML reader -----------------------------------------------------------


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        ("", []),
        ("a:\n  b: 1", [(1, "a", ""), (2, "a/b", "1")]),
        ("---\n\na: 1", [(3, "a", "1")]),
        ("a:\n  b: 1\nc: 2", [(1, "a", ""), (2, "a/b", "1"), (3, "c", "2")]),
        # A list may sit at its key's own indent.
        (
            "a:\n- run: x\n- run: y",
            [(1, "a", ""), (2, "a/0/run", "x"), (3, "a/1/run", "y")],
        ),
        ("a:\n  - x\n  - y", [(1, "a", ""), (2, "a/0", "x"), (3, "a/1", "y")]),
        # A block scalar's lines are text, even when they look like keys.
        (
            "run: |\n  a\n  b: c\nnext: 1",
            [(1, "run", ""), (2, "run", "a"), (3, "run", "b: c"), (4, "next", "1")],
        ),
        # YAML folds a value that runs over its line, quoted or not ...
        ("a: x\n  y\n  z\nb: 1", [(1, "a", "x y z"), (4, "b", "1")]),
        ("a: 'x\n  y'", [(1, "a", "x y")]),
        ("a: [x,\n  y]", [(1, "a", "[x, y]")]),
        ("a:\n  x\n  y", [(1, "a", ""), (2, "a", "x y")]),
        # ... and a `>` scalar, but not over a blank or a deeper line.
        (
            "a: >-\n  x\n  y\n\n  z\n    deep\n  w\n  v",
            [
                (1, "a", ""),
                (2, "a", "x y"),
                (5, "a", "z"),
                (6, "a", "deep"),
                (7, "a", "w v"),
            ],
        ),
        (
            "a: >\n  x\nb: |\n  y\n  z",
            [(1, "a", ""), (2, "a", "x"), (3, "b", ""), (4, "b", "y"), (5, "b", "z")],
        ),
        ("a: &anchor 1", [(1, "a", "1")]),
        ("a: 'x'\nb: \"y\"", [(1, "a", "x"), (2, "b", "y")]),
        # A slash in a key would read as another path level.
        ('"a/b": 1', [(1, "a_b", "1")]),
        ("skip: [{run: x}]", [(1, "skip", "[{run: x}]")]),
        ("- - x", [(1, "0/0", "x")]),
        # A key may hold a colon; the one before a space or the end closes it.
        ("lint:md:\n  run: a:b: c", [(1, "lint:md", ""), (2, "lint:md/run", "a:b: c")]),
        ("url: http://h:80/x", [(1, "url", "http://h:80/x")]),
        # A trailing backslash takes the next line in.
        (
            "run: |\n  x \\\n    -y \\\n  z\n  w",
            [(1, "run", ""), (2, "run", "x -y z"), (5, "run", "w")],
        ),
        ("a: x \\\nb: y", [(1, "a", "x \\"), (2, "b", "y")]),
        # Only a leading `&name` is an anchor.
        ("a: x\n  && y 2>&1", [(1, "a", "x && y 2>&1")]),
    ],
)
def test_flatten(text, expected):
    assert rows(text) == expected


def test_long_keys_and_settings_are_cut():
    ((_, path, _),) = rules.flatten(["k" * 1500 + ": x"])
    assert path == "k" * rules.MAX_KEY
    setting = (1, "pre-commit/commands/a/skip/0/run", "x" * 5000)
    ((_, _, _, value),) = rules.attributes([setting])
    assert value == "x" * rules.MAX_SETTING


def test_flatten_bounds_the_lines_one_command_spans():
    found = rules.flatten(["run: |", *["  x \\"] * (rules.MAX_JOINED + 2)])
    assert [number for number, _, _ in found] == [1, 2, rules.MAX_JOINED + 3]


def test_flatten_bounds_the_path_a_deep_file_builds():
    deep = [" " * i + "k" * 150 + ":" for i in range(1000)]
    assert max(len(path) for _, path, _ in rules.flatten(deep)) == rules.MAX_PATH
    nested = [" " * (2 * i) + "-" for i in range(600)]
    assert max(len(path) for _, path, _ in rules.flatten(nested)) == rules.MAX_PATH


def test_flatten_bounds_a_line_and_a_joined_command():
    long = "x" * rules.MAX_LINE
    assert len(rules.flatten(["k: |", "  " + long])[1][2]) == rules.MAX_LINE - 2
    joined = rules.flatten(["k: |", f"  {long[:1500]} \\", f"  {long[:1500]}"])
    assert len(joined[1][2]) == rules.MAX_LINE


def test_flatten_bounds_the_levels_one_line_opens():
    ((_, path, value),) = rules.flatten(["- " * 5000 + "x"])
    assert path.count("/") == rules.MAX_DASHES - 1
    assert value.startswith("- ")


@pytest.mark.parametrize(
    ("numbers", "text"),
    [
        ([3], "line 3"),
        ([3, 9], "lines 3, 9"),
        ([1, 2, 3, 4, 5], "lines 1, 2, 3, 4, 5"),
        ([1, 2, 3, 4, 5, 6], "lines 1, 2, 3, 4, 5, ..."),
    ],
)
def test_some_lists_at_most_five(numbers, text):
    assert rules.some(numbers) == text


# --- predicates ----------------------------------------------------------------


@pytest.mark.parametrize(
    ("line", "expected"),
    [
        ("shfmt -w x.sh", True),
        ("set -e; shfmt -d x.sh", True),
        ("(shfmt)", True),
        ("echo shfmt is missing", False),
        ("@printf 'no; shfmt'", False),
        ("true || echo shfmt is missing", False),
        ("echo formatting; shfmt -w x.sh", True),
        ("uvx shfmt@3.14 -d x.sh", True),
        ("just shfmt", False),
        ("make -j; shfmt -d x.sh", True),
        ("command -v shfmt", False),
        ("command -v shfmt && shfmt -d x.sh", True),
        ("my-shfmt x.sh", False),
        ("shfmt.sh", False),
    ],
)
def test_invokes_needs_the_tool_in_command_position(line, expected):
    assert rules.invokes(line, "shfmt") is expected


@pytest.mark.parametrize(
    ("line", "expected"),
    [
        ("uvx shfmt -d x.sh", False),
        ("uv run --frozen shfmt -d x.sh", False),
        ("npx --yes -q shfmt -d x.sh", False),
        ("npx x; shfmt -d x.sh", True),
        ("uvx --from shfmt shfmt -d x.sh", False),
        ("uv run --with shfmt --frozen shfmt -d x.sh", False),
        ("npx -p shfmt shfmt -d x.sh", False),
        ("uvx --isolated shfmt -d x.sh", False),
        ("uvx --from a b; shfmt -d x.sh", True),
    ],
)
def test_a_runner_brings_its_own_tool(line, expected):
    assert rules.invokes(rules._FETCHED.sub(" ", line), "shfmt") is expected


@pytest.mark.parametrize(
    ("guard", "fires"),
    [
        ("shfmt --version >/dev/null", False),
        ("shfmt version", False),
        ("shfmt --target-version 3", True),
        ("cat .shfmt-version", True),
        ("echo 'shfmt version is old'", True),
        ("echo unknown file type found", True),
        ("echo a; command -v shfmt || echo b", False),
    ],
)
def test_a_version_probe_is_a_guard(guard, fires):
    text = HOOK.replace("! command -v shfmt", f"! {guard}")
    assert ["No skip guard" in row[2] for row in scan_hook(text)] == [True] * fires


@pytest.mark.parametrize("order", [1, -1])
def test_one_host_run_needs_a_guard_whatever_else_is_fetched(order):
    runs = ["uvx shfmt -d {staged_files}", "shfmt -d {staged_files}"][::order]
    text = HOOK.replace("command -v shfmt", "true").replace(
        "run: shfmt -w {staged_files}", "run: |\n        " + "\n        ".join(runs)
    )
    assert "No skip guard for: shfmt" in only(scan_hook(text))[1]


@pytest.mark.parametrize(
    "runner", ["uvx", "uv run --frozen", "npx --yes", "bunx", "pipx run", "poetry run"]
)
def test_a_fetched_tool_needs_scoping_but_no_guard(runner):
    text = HOOK.replace("run: shfmt", f"run: {runner} shfmt")
    text = text.replace('      glob: "*.sh"\n', "").replace("command -v shfmt", "true")
    assert "no glob: for: shfmt" in only(scan_hook(text))[1]


@pytest.mark.parametrize(
    ("flag", "fires"),
    [
        ("--check", False),
        ("--diff", False),
        ("--dry-run", False),
        ("--diff-filter=d", True),
    ],
)
def test_a_formatter_in_check_mode_changes_nothing(flag, fires):
    text = HOOK.replace("      stage_fixed: true\n", "")
    text = text.replace("shfmt -w", f"shfmt {flag} -w")
    assert ["stage_fixed" in row[2] for row in scan_hook(text)] == [True] * fires


@pytest.mark.parametrize(
    ("run", "fires"),
    [
        ("shfmt -w {staged_files} && shfmt --check {staged_files}", True),
        ("shfmt --check {staged_files}; shfmt -w {staged_files}", True),
        ("shfmt --check -w {staged_files} | cat", False),
        ("shfmt -w {staged_files} 2>&1 --check", False),
        ("shfmt -w --exclude 'a|b' --check {staged_files}", False),
        ("sh -c 'set -e; shfmt -w {staged_files}'", True),
        ("shfmt -w $(ls a | grep $(b | c)) --check {staged_files}", False),
        ("shfmt '-w' {staged_files}", True),
        ("shfmt \"-w\" -w '' {staged_files}", True),
        ("shfmt -w `ls a | grep b` --check {staged_files}", False),
        ("shfmt -w $(ls a | grep -E '(a|b)') --check {staged_files}", False),
        ("shfmt -w $(ls a | grep -E '(a|b)') {staged_files}", True),
        ("x=$(shfmt -w {staged_files}) --check", True),
        ("shfmt -d {staged_files} || echo 'no; run shfmt -w'", False),
    ],
)
def test_a_check_excuses_only_its_own_command(run, fires):
    text = HOOK.replace("      stage_fixed: true\n", "")
    text = text.replace("shfmt -w {staged_files}", run)
    assert ["stage_fixed" in row[2] for row in scan_hook(text)] == [True] * fires


@pytest.mark.parametrize(
    ("probe", "found"),
    [
        ("test ! -f app.js", ["app.js"]),
        ("test ! -f app.json", []),
        ("test ! -f app.js.bak", []),
        ("test ! -f app.js/x", []),
        ("[ -f a.sh ];test -f 'b.py'", ["a.sh", "b.py"]),
        ("test -f a.sh;test -f b.sh", ["a.sh", "b.sh"]),
    ],
)
def test_a_script_test_names_the_whole_path(probe, found):
    assert [m.group(8) for m in rules._SCRIPT.finditer(probe)] == found


@pytest.mark.parametrize("glob", ["", '""', "\n        -"])
def test_a_glob_blanked_by_the_caller_still_scopes_the_entry(glob):
    assert scan_hook(HOOK.replace('glob: "*.sh"', f"glob: {glob}")) == []


def test_every_run_in_a_flow_list_is_read():
    block = '      skip:\n        - run: "! command -v shfmt"\n'
    assert block in HOOK
    both = "[{run: '! command -v git'}, {run: '! command -v shfmt'}, merge]"
    found = scan_hook(HOOK.replace(block, f"      skip: {both}\n"))
    assert "build toolchain" in only(found)[1]
    split = both.replace(", ", ",\n        ")
    assert scan_hook(HOOK.replace(block, f"      skip: {split}\n")) == found


@pytest.mark.parametrize(
    ("probe", "tracked", "expected"),
    [
        ("command -v git", set(), True),
        ("command -v cargo", {"Cargo.toml"}, True),
        ("command -v cargo", set(), False),
        ('command -v "go', {"go.mod"}, True),
        ("command -v swift", {"Package.swift"}, True),
        ("command -v node", {"package.json"}, False),
    ],
)
def test_core_part_depends_on_what_the_repo_builds_with(probe, tracked, expected):
    assert rules.core_part(probe, tracked) is expected


@pytest.mark.parametrize(
    ("image", "expected"),
    [
        ("node", False),
        ("node:latest", False),
        ("node:22", False),
        ("node:22.11.0", True),
        ("debian:trixie-20261104-slim", True),
        ("node@sha256:abc", True),
        ("${{ vars.IMAGE }}", True),
        # The colon belongs to the registry's port, not to a tag.
        ("reg:5000/node", False),
        ("reg:5000/node:22.11", True),
    ],
)
def test_pinned_image(image, expected):
    assert rules.pinned_image(image) is expected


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
    assert rules.triggered_by(rows(text), "pull_request") is expected


def test_hook_entries_reads_nested_jobs_and_skips_guards():
    found = rules.hook_entries(
        rows(
            "pre-commit:\n  jobs:\n    - group:\n        jobs:\n"
            "          - skip:\n              - run: no\n            run: yes-1\n"
            "commit-msg:\n  scripts:\n    check.sh:\n      runner: bash\n"
            "colors:\n  run: not a hook"
        )
    )
    assert [(e.path, e.run) for e in found] == [
        ("pre-commit/jobs/0/group/jobs/0", ["yes-1"]),
        ("commit-msg/scripts/check.sh", []),
    ]


@pytest.mark.parametrize(
    "guard",
    ["skip:\n  - run: test -x a", "skip: [{run: test -x a}]"],
)
def test_attributes_reads_block_and_flow_guards_alike(guard):
    assert [(a[1:]) for a in rules.attributes(rows("p:\n" + indent(guard)))] == [
        ("p", "skip", "test -x a")
    ]


def test_attributes_ignores_a_skip_that_runs_nothing():
    assert rules.attributes(rows("p:\n  skip:\n    - merge")) == []


def test_read_jobs_leaves_out_gitlab_keywords():
    text = "stages: [a]\nvariables:\n  X: 1\nlint:\n  script: [x]"
    assert list(rules.read_jobs(rows(text), gitlab=True)) == ["lint"]


# --- the rules, through scan ---------------------------------------------------

SHFMT = rules.Tool("shfmt", "shfmt", ["pre-commit"], "ref", True, "shfmt .*-w")
HOOK = """\
pre-commit:
  commands:
    shfmt:
      glob: "*.sh"
      skip:
        - run: "! command -v shfmt"
      stage_fixed: true
      run: shfmt -w {staged_files}"""


def indent(text: str) -> str:
    return "\n".join("  " + line for line in text.splitlines())


def scan(**given) -> list[tuple[str, str, str, str]]:
    out: list[tuple[str, str, str, str]] = []
    given.setdefault("tools", [])
    given.setdefault("tracked", set())
    rules.scan(
        rules.Inputs(**given),
        lambda own, run, rx: any(re.search(rx, line) for line in own + run),
        lambda lines: [re.sub(" +#.*", "", line) for line in lines],
        lambda *row: out.append(row),
    )
    return out


def scan_hook(text: str, tracked: frozenset[str] = frozenset()):
    return scan(
        tools=[SHFMT],
        tracked=set(tracked),
        hook_file="lefthook.yml",
        hooks=text.splitlines(),
    )


def scan_workflow(text: str):
    return scan(github={CI: text.splitlines()})


def only(found) -> tuple[str, str]:
    """The single row's (category, evidence)."""
    assert len(found) == 1, found
    return found[0][1], found[0][2]


def test_a_well_formed_hook_entry_is_silent():
    assert scan_hook(HOOK) == []


@pytest.mark.parametrize(
    "text",
    [
        # A setting with no value, and a key that only sits below one.
        HOOK.replace(
            "      stage_fixed",
            "      files:\n        a:\n          b: c\n      stage_fixed",
        ),
        # An entry that names no checked tool.
        HOOK + "\n    other:\n      run: make x",
        # A formatter outside pre-commit owes a guard, but no scoping.
        HOOK + "\npre-push:\n  commands:\n    f:\n"
        '      skip: [{run: "! command -v shfmt"}]\n      run: shfmt -w .',
        # A guard under a key that is no hook stage.
        HOOK + "\nextra:\n  f:\n    skip:\n      - run: command -v git",
    ],
)
def test_a_hook_file_part_outside_the_rules_is_silent(text):
    assert text != HOOK
    assert scan_hook(text) == []


def test_a_glob_on_the_stage_covers_its_entries():
    text = HOOK.replace('      glob: "*.sh"\n', "").replace(
        "  commands:", '  glob: "*.sh"\n  commands:'
    )
    assert scan_hook(text) == []


@pytest.mark.parametrize(
    ("old", "new", "category", "evidence"),
    [
        (
            '      skip:\n        - run: "! command -v shfmt"\n',
            "",
            "misguarded-hook-tool",
            "No skip guard for: shfmt.",
        ),
        (
            "! command",
            "command",
            "misguarded-hook-tool",
            "Inverted skip guard (line 6)",
        ),
        ("-v shfmt", "-v git", "misguarded-hook-tool", "in-repo script (line 6)"),
        ('      glob: "*.sh"\n', "", "unscoped-hook-command", "no glob: for: shfmt"),
        (
            "{staged_files}",
            "bin/*.sh",
            "unscoped-hook-command",
            "does not pass {staged_files} to: shfmt",
        ),
        (
            "      stage_fixed: true\n",
            "",
            "unscoped-hook-command",
            "no stage_fixed: true for: shfmt",
        ),
    ],
)
def test_each_hook_entry_fault_is_named(old, new, category, evidence):
    assert old in HOOK
    found = only(scan_hook(HOOK.replace(old, new)))
    assert found[0] == category
    assert evidence in found[1]


def test_a_guard_for_a_tracked_script_is_needless():
    text = HOOK.replace("! command -v shfmt", "! test -x ./bin/fmt.sh || version")
    assert scan_hook(text) == []
    assert "in-repo script" in only(scan_hook(text, frozenset({"bin/fmt.sh"})))[1]


@pytest.mark.parametrize(
    ("stages", "expected"),
    [
        ({"pre-commit": ["typos"], "pre-push": ["typos"]}, None),
        ({"pre-commit": ["typos"], "pre-push": ["x"]}, "not at pre-push"),
        # No such stage at all: missing-hook-config says so, not this rule.
        ({"pre-commit": ["typos"]}, None),
        # The tool runs nowhere: missing-baseline-tool or missing-ci-check.
        ({"pre-commit": ["x"], "pre-push": ["x"]}, None),
    ],
)
def test_the_listed_stage(stages, expected):
    tool = rules.Tool("typos", "typos", ["pre-push"], "ref", False, "")
    found = scan(
        tools=[tool],
        hook_file="lefthook.yml",
        stages={name: (text, []) for name, text in stages.items()},
        hook_certainty="MEDIUM",
    )
    if expected is None:
        assert found == []
    else:
        assert expected in only(found)[1]
        assert found[0][3] == "MEDIUM"


@pytest.mark.parametrize(("ci", "fires"), [(["run: typos"], True), (["x"], False)])
def test_a_tool_only_ci_runs_is_misplaced(ci, fires):
    found = scan(
        tools=[rules.Tool("typos", "typos", ["pre-push"], "ref", False, "")],
        hook_file="lefthook.yml",
        stages={"pre-push": (["x"], [])},
        ci_own=ci,
    )
    assert [row[2] for row in found] == (
        ["typos runs in CI but not at pre-push: add it there [ref]"] if fires else []
    )


def test_a_second_literal_version_is_reported_where_it_is():
    pins = {"tools.versions": ["shfmt=3.14.1"]}
    assert scan(tools=[SHFMT], versioned=pins) == []
    found = scan(tools=[SHFMT], versioned={**pins, "justfile": ["", "shfmt@v3.14.1"]})
    assert found[0][0] == "justfile"
    assert "2 lines (here: line 2)" in only(found)[1]


def test_a_version_after_a_tab_counts():
    versioned = {"tools.versions": ["shfmt=3.14.1"], "Makefile": ["SHFMT\t= 3.14.1"]}
    assert only(scan(tools=[SHFMT], versioned=versioned))[0] == (
        "duplicated-tool-version"
    )


def test_ruffs_own_required_version_is_a_pin():
    ruff = rules.Tool("ruff", "ruff", ["pre-commit"], "ref", True, "")
    versioned = {
        "ruff.toml": ['required-version = "==0.16.10"'],
        "justfile": ["uvx ruff@0.16.10"],
    }
    assert only(scan(tools=[ruff], versioned=versioned))[0] == "duplicated-tool-version"


@pytest.mark.parametrize(
    ("step", "evidence"),
    [
        (f"uses: a/b@{SHA} # v4.2.0", None),
        (f"uses: a/b@{SHA} # stable branch", None),
        ("uses: ./.github/actions/x", None),
        ("uses: a/b@v4", "1 action(s) not pinned"),
        ("uses: a/b", "1 action(s) not pinned"),
        (f"uses: a/b@{SHA[:7]} # v4.2.0", "1 action(s) not pinned"),
        (f"uses: a/b@{SHA}", "no version comment"),
        (f"uses: a/b@{SHA} # checkout action", "no version comment"),
        ("uses: docker://alpine", "no exact version tag"),
        ("uses: docker://alpine:3.20.1", None),
    ],
)
def test_action_pins(step, evidence):
    found = scan_workflow(f"on: push\njobs:\n  a:\n    steps:\n      - {step}")
    if evidence is None:
        assert found == []
    else:
        assert evidence in only(found)[1]


GATE = """\
on: pull_request
jobs:
  lint:
    run: x
  merge-gate:
    needs: [lint]
    if: always()
    env:
      RESULTS: ${{ join(needs.*.result) }}"""


@pytest.mark.parametrize(
    ("drop", "lacks"),
    [
        ("    needs: [lint]\n", "lacks needs:"),
        ("    if: always()\n", "lacks if: always():"),
        ("${{ join(needs.*.result) }}", "lacks a check of every needs result:"),
    ],
)
def test_a_merge_gate_needs_all_three_parts(drop, lacks):
    assert scan_workflow(GATE) == []
    category, evidence = only(scan_workflow(GATE.replace(drop, "")))
    assert category == "incomplete-merge-gate"
    assert lacks in evidence


@pytest.mark.parametrize(
    ("name", "near"),
    [
        *(
            (n, True)
            for n in (
                "gate",
                "pr_gate",
                "all-green",
                "ci-ok",
                "ci-passed",
                "ci-success",
                "required-checks",
            )
        ),
        ("done", True),  # known by its needs and always(), not by its name
        ("deploy", False),
        ("ci-gateway", False),
    ],
)
def test_a_near_gate_is_known_by_name_or_shape(name, near):
    text = f"on: pull_request\njobs:\n  lint:\n    run: x\n  {name}:\n    run: y"
    if name == "done":
        text += "\n    needs: [lint]\n    if: always()"
    evidence = only(scan_workflow(text))[1]
    assert ("looks like the merge gate" in evidence) is near


def test_a_merge_gate_may_read_all_results_as_json():
    for call in ("toJSON(needs)", "toJson( needs )"):
        assert scan_workflow(GATE.replace("join(needs.*.result)", call)) == []
    assert scan_workflow(GATE.replace("always()", "Always( )")) == []


def test_only_two_or_more_pull_request_jobs_need_a_gate():
    jobs = "jobs:\n  a:\n    run: x\n  b:\n    run: y"
    assert "2 pull-request jobs" in only(scan_workflow(f"on: pull_request\n{jobs}"))[1]
    assert scan_workflow(f"on: push\n{jobs}") == []
    assert scan_workflow("on: pull_request\njobs:\n  a:\n    run: x") == []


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
    found = scan_workflow(secret_job(event, depth, run))
    if cause is None:
        assert found == []
    else:
        category, evidence = only(found)
        assert category == "partial-secret-scan"
        assert cause in evidence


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
    assert bool(scan_workflow(f"{text}\n      - run: {step}")) is fires


def test_a_scan_is_read_across_continued_lines():
    text = secret_job("push", "0", "|\n          gitleaks git \\\n            --no-git")
    assert "reads files and no commits" in only(scan_workflow(text))[1]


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
    found = scan(gitlab={".gitlab-ci.yml": text.splitlines()})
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
    assert text in only(scan_workflow(secret_job("push", "0", step)))[1]


def test_a_printed_scan_is_not_one():
    assert scan_workflow(secret_job("push", "0", "echo gitleaks dir .")) == []


@pytest.mark.parametrize(
    ("guard", "fires"),
    [
        ("[ ! -x bin/x.sh ]", True),
        ("! test -f ./bin/x.sh", True),
        ("[[ ! -e 'bin/x.sh' ]]", True),
        ("! command -v bin/x.sh", True),
        ("bin/x.sh", False),  # it runs, and its answer decides
        ("bash -e bin/x.sh --docs-only", False),
    ],
)
def test_only_a_presence_test_of_a_script_is_needless(guard, fires):
    text = HOOK.replace('"! command -v shfmt"', f'"{guard}"')
    text = text.replace("run: shfmt", "run: command -v shfmt && shfmt")
    found = scan_hook(text, frozenset({"bin/x.sh"}))
    assert ["in-repo script" in row[2] for row in found] == ([True] if fires else [])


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
    found = scan_workflow(secret_job("push", "0", f"gitleaks git {args}"))
    assert bool(found) is ranged


def test_a_step_name_is_not_a_scan():
    text = secret_job("push", "0", "gitleaks git --log-opts=main..HEAD")
    text += "\n        name: Run gitleaks detect"
    assert "no full-history" in only(scan_workflow(text))[1]


def test_a_long_run_of_flags_is_read_in_linear_time():
    # Exponential backtracking would never finish this one.
    line = "gitleaks " + "-c " * 5000 + "x"
    assert scan_workflow(secret_job("push", "1", line)) == []


@pytest.mark.parametrize(
    ("job", "fires"),
    [
        ("container: node:latest", True),
        ("container: node:22.11.0", False),
        ("container:\n      image: node", True),
        ("services:\n      db:\n        image: redis:7", True),
        ("container: ${{ vars.IMAGE || 'x' }}", False),
        ("container: {image: node:latest}", False),  # a flow map is not read
    ],
)
def test_a_github_job_image_needs_an_exact_version(job, fires):
    found = scan_workflow(f"on: push\njobs:\n  a:\n    {job}")
    assert ["CI image(s)" in row[2] for row in found] == ([True] if fires else [])


@pytest.mark.parametrize(
    ("text", "fires"),
    [
        ("image: debian:latest", True),
        ("job:\n  image:\n    name: node:latest", True),
        ("job:\n  services: [postgres:16.4, redis:7]", True),
        ("job:\n  services: [postgres:16.4, 'redis:7.4.1']", False),
        ("variables:\n  image: demo", False),
    ],
)
def test_a_gitlab_image_needs_an_exact_version(text, fires):
    found = scan(gitlab={".gitlab-ci.yml": text.splitlines()})
    assert ["CI image(s)" in row[2] for row in found] == ([True] if fires else [])


@pytest.mark.parametrize("fill", ["x", "é"])
def test_a_line_is_cut_at_the_same_byte_as_in_bash(fill):
    pad = fill * (rules.MAX_LINE // len(fill.encode()) - 20)
    kept, lost = f"{pad} shfmt 3.14.1", f"{pad}{fill * 20} shfmt 3.14.1"
    assert len(scan(tools=[SHFMT], versioned={"a": [kept, kept]})) == 1
    assert scan(tools=[SHFMT], versioned={"a": [lost, lost]}) == []


@pytest.mark.parametrize(
    "line", ["-shfmt" * 50000, "required-version =" + "9" * 200000]
)
def test_a_long_line_is_searched_for_versions_in_bounded_time(line):
    ruff = rules.Tool("ruff", "ruff", ["pre-commit"], "ref", True, "")
    assert scan(tools=[SHFMT, ruff], versioned={"ruff.toml": [line, line]}) == []


PR = "github.event_name == 'pull_request'"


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
    assert bool(scan_workflow(text.replace("  s:\n", guard))) is fires


def test_a_step_condition_chooses_no_range():
    text = secret_job("push", "0", "gitleaks git --log-opts=main..HEAD")
    text += f"\n        if: github.event_name == 'push' || {PR}"
    assert "no full-history" in only(scan_workflow(text))[1]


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
    found = scan(gitlab={".gitlab-ci.yml": text.splitlines()})
    assert bool(found) is fires


@pytest.mark.parametrize(
    ("text", "fires"),
    [
        ("run: make lint", True),
        ("run: trivy fs .", False),
        ("security:", False),
        ("security-events: write", True),
        ("run: docker run --security-opt seccomp=unconfined img", True),
        ('run: echo "TODO security scan"', True),
        ('run: echo "add lint & security; soon"', True),
        ("run: echo 'a | security scan' \"b; security\"", True),
        ('run: "echo security scan"', True),
        ("run: printf 'security scan'", True),
        ("run: echo start; gitleaks detect", False),
        ('run: "echo start; gitleaks detect"', False),
        ("run: echo don't scan security", True),
        ("run: echo $(date) no security scan", True),
        ("run: echo don't scan; gitleaks detect", False),
        ('run: echo "a; b" && gitleaks detect', False),
        ("name: security scan", False),
        *(
            (f"run: {tool}", False)
            for tool in (
                "cargo deny check",
                "cargo-audit",
                "npm audit",
                "pnpm audit",
                "yarn  audit",
                "semgrep ci",
                "codeql database create",
                "pip-audit",
                "govulncheck ./...",
                "secret_scanning",
                "secret-detection",
            )
        ),
        ("run: cargo build", True),
        ("- template: Jobs/SAST.gitlab-ci.yml", False),
        ("- template: Jobs/Secret-Detection.gitlab-ci.yml", False),
        ("- template: Jobs/Dependency-Scanning.gitlab-ci.yml", False),
        ("- template: Jobs/Container-Scanning.gitlab-ci.yml", False),
        ("- template: DAST.gitlab-ci.yml", False),
        ("- component: gitlab.com/components/dast/x@5.1", False),
        ("- template: API-Security.gitlab-ci.yml", False),
        ("- component: gitlab.com/components/container-scanning/x@5.1", False),
    ],
)
def test_ci_needs_a_security_stage(text, fires):
    found = scan(ci_target=CI, ci_own=[text], ci_certainty="MEDIUM")
    assert [row[1:2] + row[3:] for row in found] == (
        [("missing-ci-config", "MEDIUM")] if fires else []
    )


def test_a_message_in_a_reached_script_is_no_security_stage():
    found = scan(ci_target=CI, ci_run=['echo "no security scan yet"'])
    assert [row[1] for row in found] == ["missing-ci-config"]
    assert scan(ci_target=CI, ci_run=["trivy fs ."]) == []


def test_a_repo_with_no_hooks_and_no_ci_gets_no_row_here():
    assert scan(tools=[SHFMT]) == []
