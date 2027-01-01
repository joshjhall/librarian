"""Unit tests for plugins/workflow/scripts/librarian-setup.py (#1385).

tests/validate-librarian-setup.sh covers the wrapper, the exit codes and one run from
an empty host and repo.
"""

from __future__ import annotations

import json
import os
import re
import subprocess

import pytest
from conftest import REPO_ROOT, load_tool

ls = load_tool("plugins/workflow/scripts/librarian-setup.py")
REGISTRY = ls.lc.load_registry()


@pytest.fixture
def host(tmp_path):
    """An empty home and repo. Returns run(*argv), which gives stdout."""
    home, repo = tmp_path / "home", tmp_path / "repo"
    home.mkdir()
    (repo / ".git").mkdir(parents=True)

    def run(*argv, **env):
        return ls.run(list(argv), {"HOME": str(home)} | env, repo)

    run.system = home / ".claude" / "librarian.toml"
    run.repo = repo / "librarian.toml"
    return run


def digest_of(text):
    return re.search(r"^digest=(\w+)$", text, re.MULTILINE)[1]


def write(run, *flags):
    return run("apply", *flags, "--digest", digest_of(run("plan", *flags)))


@pytest.mark.parametrize(
    ("pair", "expected"),
    [
        ("golem.level=3", ("golem.level", "3")),
        ("merge.method=squash", ("merge.method", "squash")),
        (
            'review.expected_rules=["required-checks"]',
            ("review.expected_rules", ["required-checks"]),
        ),
        (
            'review.human_merge_paths=["/a b/", "*.sh"]',
            ("review.human_merge_paths", ["/a b/", "*.sh"]),
        ),
        ("golem.model=a=b", ("golem.model", "a=b")),
    ],
)
def test_parse_set_accepts(pair, expected):
    assert ls.parse_set(pair, REGISTRY) == expected


@pytest.mark.parametrize(
    "pair",
    [
        "golem.level",
        "no.such=1",
        "golem.level=9",
        "merge.method=octopus",
        "branch.base_ref=-x",
        "branch.base_ref=a..b",
        "review.expected_rules=required-checks",
        'review.expected_rules=["other"]',
        'review.human_merge_paths=["/a[b]"]',
        'review.human_merge_paths=["./a"]',
        'review.human_merge_paths=["!/a"]',
        "golem.model=a\u202eb",
    ],
)
def test_parse_set_refuses(pair):
    with pytest.raises(ls.UsageError):
        ls.parse_set(pair, REGISTRY)


@pytest.mark.parametrize(
    ("item", "usable"),
    [
        ("/a/.github/", True),
        ("*.sh", True),
        ("a b#c!", True),
        ("/a...b/..c", True),
        ("/a[b", False),
        ("/a]b", False),
        ("/a\\b", False),
        ("#a", False),
        ("!a", False),
        (" a", False),
        ("a ", False),
        ("", False),
        ("/", False),
        ("//a", False),
        ("a//b", False),
        ("a//", False),
        ("./a", False),
        ("a/.", False),
        ("a/../b", False),
        ("..", False),
    ],
)
def test_a_pattern_is_refused_exactly_when_merge_policy_refuses_it(
    tmp_path, item, usable
):
    line = json.dumps([item])
    try:
        ls.parse_set(f"review.human_merge_paths={line}", REGISTRY)
        accepted = True
    except ls.UsageError:
        accepted = False
    assert accepted is usable
    toml = tmp_path / "librarian.toml"
    toml.write_text(f"schema_version = 1\n[review]\nhuman_merge_paths = {line}\n")
    (tmp_path / "paths").write_text("zzz\0")
    script = REPO_ROOT / "plugins/workflow/scripts/merge-policy.sh"
    argv = ["bash", script, "match", "--toml", toml, "--paths", tmp_path / "paths"]
    done = subprocess.run(argv, capture_output=True, text=True, check=False)
    assert done.returncode == (0 if usable else 4), done.stderr


@pytest.mark.parametrize(
    ("sets", "unsets"),
    [
        (["golem.level=3"], ["golem.level"]),
        (["golem.level=3", "golem.level=2"], []),
        ([], ["golem.level", "golem.level"]),
    ],
)
def test_a_key_is_given_once(sets, unsets):
    with pytest.raises(ls.UsageError, match="twice"):
        ls.answers(sets, unsets, REGISTRY)


def test_each_key_goes_to_its_own_file(host):
    write(host, "--set", "golem.level=3", "--set", "merge.method=squash")
    assert host.system.read_text() == "schema_version = 1\n\n[golem]\nlevel = 3\n"
    assert 'method = "squash"' in host.repo.read_text()
    assert "golem" not in host.repo.read_text()


def test_a_new_file_gets_the_usual_mode(host):
    old = os.umask(0o027)
    try:
        write(host)
    finally:
        os.umask(old)
    for path in (host.system, host.repo):
        assert path.stat().st_mode & 0o777 == 0o640


def test_unset_goes_back_to_the_default(host):
    write(host, "--set", "golem.level=3")
    write(host, "--unset", "golem.level")
    assert "level" not in host.system.read_text()


def test_a_stale_digest_writes_nothing(host):
    old = digest_of(host("plan"))
    with pytest.raises(ls.Stale):
        host("apply", "--set", "golem.level=3", "--digest", old)
    assert not host.system.exists()
    host.repo.write_text("schema_version = 1\n[merge]\nmethod = 'merge'\n")
    with pytest.raises(ls.Stale):
        host("apply", "--digest", old)


def test_plan_names_a_variable_that_outranks_the_answer(host):
    out = host("plan", "--set", "golem.level=3", GOLEM_LEVEL="2")
    assert "GOLEM_LEVEL is set" in out


def test_a_layout_it_cannot_edit_is_left_alone(host):
    text = "schema_version = 1\nmerge = {method = 'merge'}\n"
    host.repo.write_text(text)
    with pytest.raises(ls.lc.ConfigError, match="by hand: merge.method"):
        host("plan", "--set", "merge.method=squash")
    assert host.repo.read_text() == text


def test_an_edit_that_the_loader_reads_otherwise_is_refused(host, monkeypatch):
    monkeypatch.setattr(ls.setup_toml, "set_key", lambda text, *_: text + "# x\n")
    with pytest.raises(ls.lc.ConfigError, match="cannot edit it safely"):
        host("plan", "--set", "golem.level=3")


def test_a_symlinked_config_stays_a_symlink_and_keeps_its_mode(host, tmp_path):
    real = tmp_path / "dotfiles.toml"
    real.write_text("schema_version = 1\n")
    real.chmod(0o600)
    host.system.parent.mkdir()
    host.system.symlink_to(real)
    write(host, "--set", "golem.level=3")
    assert host.system.is_symlink()
    assert "level = 3" in real.read_text()
    assert real.stat().st_mode & 0o777 == 0o600


def test_a_system_file_that_links_into_the_repo_is_refused(host):
    host.repo.write_text("schema_version = 1\n")
    host.system.parent.mkdir()
    host.system.symlink_to(host.repo)
    with pytest.raises(ls.lc.ConfigError, match="same file"):
        host("plan", "--set", "merge.method=squash")


@pytest.mark.parametrize(
    ("target", "why"),
    [
        ("../other.toml", "outside this repo"),
        ("../home/.claude/librarian.toml", "same file"),
    ],
)
def test_a_repo_file_that_links_elsewhere_is_refused(host, target, why):
    host.system.parent.mkdir()
    host.system.write_text("schema_version = 1\n")
    other = host.repo.parent.parent / "other.toml"
    other.write_text("schema_version = 1\n")
    host.repo.symlink_to(target)
    with pytest.raises(ls.lc.ConfigError, match=why):
        host("plan", "--set", "merge.method=squash")


def test_a_repo_file_that_links_inside_the_repo_is_followed(host):
    real = host.repo.parent / "conf.toml"
    real.write_text("schema_version = 1\n")
    host.repo.symlink_to("conf.toml")
    write(host, "--set", "merge.method=squash")
    assert host.repo.is_symlink()
    assert "squash" in real.read_text()


def test_a_repo_file_that_links_to_itself_is_an_error(host):
    host.repo.symlink_to("librarian.toml")
    with pytest.raises((ls.lc.ConfigError, OSError)):
        host("plan")


def test_a_failed_second_write_says_what_was_written(host, monkeypatch, capsys):
    flags = ["--set", "golem.level=3", "--set", "merge.method=squash"]
    stamp = digest_of(host("plan", *flags))
    replace = os.replace

    def fail_on_repo(source, target):
        if target == host.repo.resolve():
            raise PermissionError(13, "Permission denied")
        replace(source, target)

    monkeypatch.setattr(ls.os, "replace", fail_on_repo)
    with pytest.raises(ls.lc.ConfigError, match="repo/librarian.toml: cannot write"):
        host("apply", *flags, "--digest", stamp)
    assert capsys.readouterr().out == f"wrote={host.system}\n"
    assert [item.name for item in host.repo.parent.iterdir()] == [".git"]


@pytest.fixture
def offline(monkeypatch):
    """No forge and no commands: detect then reports the files only."""
    blank = ls.setup_detect.Facts()
    monkeypatch.setattr(ls.setup_detect, "detect", lambda *_: blank)


def detected(run, *flags):
    report = json.loads(run("detect", *flags))
    return report, {item["key"]: item["current"] for item in report["questions"]}


def test_detect_does_not_take_the_repos_level_for_the_hosts(host, offline):
    host.repo.write_text("schema_version = 1\n[golem]\nlevel = 2\n")
    report, current = detected(host)
    assert current["golem.level"] is None
    assert "sets golem.level to 2" in " ".join(report["notes"])
    write(host, "--set", "golem.level=3")
    assert detected(host)[1]["golem.level"] == "3"
    assert detected(host, "--set", "golem.level=1")[1]["golem.level"] == "1"


@pytest.mark.parametrize(
    ("flags", "env", "folder"),
    [
        ([], {}, ".worktrees"),
        (["--set", "worktree.dir=asked"], {}, "asked"),
        (["--set", "worktree.dir=asked"], {"GOLEM_WORKTREE_DIR": "env"}, "env"),
    ],
)
def test_detect_looks_at_the_worktree_folder_in_effect(
    host, monkeypatch, flags, env, folder
):
    seen = []

    def detect(_root, _run, directory, _base):
        seen.append(directory)
        return ls.setup_detect.Facts()

    monkeypatch.setattr(ls.setup_detect, "detect", detect)
    out = host("detect", *flags, **env)
    assert seen == [folder]
    assert ("GOLEM_WORKTREE_DIR is set" in out) is bool(env)


def test_detect_lists_every_value_even_without_a_question(host, offline):
    write(host, "--set", "golem.model=opus", "--set", 'ci_wait.required_checks=["a"]')
    files = detected(host)[0]["files"]
    assert files["system"] == {
        "path": str(host.system),
        "values": {"golem.model": "opus"},
    }
    assert files["repo"]["values"] == {"ci_wait.required_checks": ["a"]}


@pytest.mark.parametrize(
    ("repo", "answer", "noted"),
    [
        ("level = 2", "golem.level=3", True),
        ("level = 4", "golem.level=3", False),
        ("level = 3", "golem.level=3", False),
        ("model = 'x'", "golem.model=y", True),
        ("model = 'x'", "golem.model=x", False),
        ("level = 2", "golem.model=y", False),
    ],
)
def test_plan_says_when_the_repos_value_holds_instead(host, repo, answer, noted):
    host.repo.write_text(f"schema_version = 1\n[golem]\n{repo}\n")
    out = host("plan", "--set", answer)
    assert ("which holds here" in out) is noted


def test_a_repo_of_another_user_is_refused_until_it_is_trusted(host, monkeypatch):
    monkeypatch.setattr(ls.lc, "owner_uid", lambda _: os.geteuid() + 1)
    with pytest.raises(ls.lc.ConfigError, match="repo.trusted_roots"):
        host("plan")
    root = host.repo.parent
    assert "changes=2" in host("plan", "--set", f'repo.trusted_roots=["{root}"]')


def test_outside_a_repo_and_in_the_config_dir_are_refused(tmp_path):
    with pytest.raises(ls.lc.ConfigError, match="not in a repository"):
        ls.run(["plan"], {"HOME": str(tmp_path)}, tmp_path)
    (tmp_path / ".claude" / ".git").mkdir(parents=True)
    with pytest.raises(ls.lc.ConfigError, match="Claude config directory"):
        ls.run(["plan"], {"HOME": str(tmp_path)}, tmp_path / ".claude")


def test_the_diff_shows_a_hidden_character(host):
    host.repo.write_text("schema_version = 1\n\n# a\u202eb\n", encoding="utf-8")
    out = host("plan", "--set", "merge.method=squash")
    assert " # a?b\n" in out
    assert "\u202e" not in out


@pytest.mark.parametrize(
    ("forge", "rules", "expected"),
    [
        ("none", [], "no remote"),
        ("github", [], "--input -"),
        ("github", None, None),
    ],
)
def test_forge_commands(host, monkeypatch, forge, rules, expected):
    def read(_, facts, _base):
        facts.base_branch = ls.setup_detect.Fact("main")
        facts.rules = ls.setup_detect.Fact(rules, "no answer")

    monkeypatch.setattr(
        ls.setup_detect, "forge_of", lambda _: ls.setup_detect.Fact(forge)
    )
    monkeypatch.setattr(ls.setup_detect, "read_github", read)
    write(host, "--set", "commit.default_branch=pr-only")
    if expected is None:
        with pytest.raises(ls.Unknown, match="no answer"):
            host("forge-commands")
    else:
        assert expected in host("forge-commands")


@pytest.mark.parametrize("protected", [False, None])
def test_forge_commands_on_gitlab(host, monkeypatch, protected):
    def read(_, facts, _base):
        facts.base_branch = ls.setup_detect.Fact("main")
        facts.protected = ls.setup_detect.Fact(protected, "no answer")

    monkeypatch.setattr(
        ls.setup_detect, "forge_of", lambda _: ls.setup_detect.Fact("gitlab")
    )
    monkeypatch.setattr(ls.setup_detect, "read_gitlab", read)
    write(host, "--set", "commit.default_branch=pr-only")
    if protected is None:
        with pytest.raises(ls.Unknown, match="no answer"):
            host("forge-commands")
    else:
        assert "glab api --method POST" in host("forge-commands")


def test_forge_commands_do_not_call_an_empty_wish_fulfilled(host, monkeypatch):
    fact = ls.setup_detect.Fact

    def read(_, facts, _base):
        facts.rules = fact([])

    monkeypatch.setattr(ls.setup_detect, "read_github", read)
    monkeypatch.setattr(ls.setup_detect, "forge_of", lambda _: fact("github"))
    assert "Nothing was compared" in host("forge-commands")
    monkeypatch.setattr(ls.setup_detect, "forge_of", lambda _: fact(None, "no git"))
    with pytest.raises(ls.Unknown, match="no git"):
        host("forge-commands")


def test_forge_commands_use_the_configured_check_names(host, monkeypatch):
    def read(_, facts, _base):
        facts.base_branch = ls.setup_detect.Fact("main")
        facts.rules = ls.setup_detect.Fact(rules)

    rules = []
    monkeypatch.setattr(
        ls.setup_detect, "forge_of", lambda _: ls.setup_detect.Fact("github")
    )
    monkeypatch.setattr(ls.setup_detect, "read_github", read)
    write(
        host,
        *("--set", 'review.expected_rules=["required-checks"]'),
        *("--set", 'ci_wait.required_checks=["a", "b"]'),
        *("--set", "ci_tiering.merge_gate_check=gate"),
    )
    out = host("forge-commands", "--check", "b", "--check", "c")
    body = json.loads(out.split("<<'JSON'\n")[1].split("\nJSON\n")[0])
    given = body["rules"][0]["parameters"]["required_status_checks"]
    assert [item["context"] for item in given] == ["b", "c", "a", "gate"]
    rules = body["rules"]
    assert "Nothing to change" in host("forge-commands")


@pytest.mark.parametrize(
    ("flags", "env", "branch"),
    [
        ([], {}, "main"),
        (["--set", "branch.base_ref=origin/develop"], {}, "develop"),
        (
            ["--set", "branch.base_ref=origin/develop"],
            {"GOLEM_BASE_REF": "origin/next"},
            "next",
        ),
    ],
)
@pytest.mark.parametrize("command", ["detect", "forge-commands"])
def test_the_rules_are_those_of_the_branch_that_prs_merge_into(
    host, monkeypatch, flags, env, branch, command
):
    sd = ls.setup_detect
    asked = []

    def run(argv):
        asked.append(argv[-1])
        if argv[-1] == "repos/{owner}/{repo}":
            return sd.Done(0, '{"default_branch": "main"}')
        return sd.Done(0, "[]" if "/rules/" in argv[-1] else "{}")

    monkeypatch.setattr(sd, "runner", lambda _: run)
    monkeypatch.setattr(sd, "forge_of", lambda _: sd.Fact("github"))
    write(host, "--set", "commit.default_branch=pr-only", *flags)
    out = host(command, **env)
    rules = [path for path in asked if "/rules/" in path]
    assert rules == [f"repos/{{owner}}/{{repo}}/rules/branches/{branch}"]
    if command == "forge-commands":
        assert f"refs/heads/{branch}" in out


def test_neither_detect_nor_plan_prints_a_sinks_token(host, offline):
    sinks = ["https://h.example/a", "https://h.example/a/s3cret"]
    host.system.parent.mkdir()
    host.system.write_text(
        "schema_version = 1\n[golem]\nlevel = 2\n"
        f"[events]\nsinks = {json.dumps(sinks)}\n"
    )
    hidden = "https://h.example/(hidden)"
    values = detected(host)[0]["files"]["system"]["values"]
    assert values["events.sinks"] == [hidden, hidden]
    out = host("plan", "--set", "golem.level=3")
    assert f'sinks = ["{hidden}", "{hidden}"]' in out
    write(host, "--set", "golem.level=3")
    assert json.dumps(sinks) in host.system.read_text()


@pytest.mark.parametrize(
    "value",
    ['["https://h.example/s3cret"]', "https://h.example/s3cret", "[]"],
)
@pytest.mark.parametrize("command", ["detect", "plan", "apply"])
def test_set_refuses_event_sinks_without_repeating_the_url(host, command, value):
    more = ["--digest", "x"] if command == "apply" else []
    with pytest.raises(ls.UsageError, match="by hand") as caught:
        host(command, "--set", f"events.sinks={value}", *more)
    assert "h.example" not in str(caught.value)


def test_event_sinks_can_be_unset_and_the_diff_hides_them(host):
    host.system.parent.mkdir()
    host.system.write_text(
        'schema_version = 1\n[events]\nsinks = ["https://h.example/s3cret"]\n'
    )
    out = host("plan", "--unset", "events.sinks")
    assert '-sinks = ["https://h.example/(hidden)"]' in out
    assert "s3cret" not in out
    write(host, "--unset", "events.sinks")
    assert "sinks" not in host.system.read_text()


def test_neither_detect_nor_plan_prints_a_sink_that_has_no_scheme(host, offline):
    host.system.parent.mkdir()
    host.system.write_text(
        'schema_version = 1\n[events]\nsinks = ["h.example/s3cret"]\n'
        "[golem]\nlevel = 2\n"
    )
    assert "s3cret" not in host("detect")
    for flags in (["--set", "golem.level=3"], ["--unset", "events.sinks"]):
        out = host("plan", *flags)
        assert 'sinks = ["(hidden)"]' in out
        assert "s3cret" not in out


@pytest.mark.parametrize("end", ["\n", "\r\n"])
def test_the_diff_hides_urls_in_comments_and_escaped_ones(host, end):
    lines = [
        "schema_version = 1",
        "[events]",
        '# sinks = ["https://old.example/s3cret"]',
        r'sinks = ["https:\u002f\u002fnew.example\u002fs3cret"]',
        "[golem]",
        "level = 2",
        "",
    ]
    host.system.parent.mkdir()
    host.system.write_bytes(end.join(lines).encode())
    out = host("plan", "--set", "golem.level=1")
    assert ' # sinks = ["https://old.example/(hidden)\n' in out
    assert ' sinks = ["https://new.example/(hidden)"]\n' in out
    assert "-level = 2\n+level = 1\n" in out
    assert "s3cret" not in out
    write(host, "--set", "golem.level=1")
    kept = host.system.read_bytes().decode()
    assert kept == end.join(lines).replace("level = 2", "level = 1")


@pytest.mark.parametrize(
    ("file_level", "env_level", "expected"),
    [
        (None, None, "3"),
        (None, "2", "2"),
        ("1", "2", "1"),
        ("4", "1", "1"),
        ("2", "4", "2"),
        ("2", "0", "2"),
        ("4", "4", "3"),
    ],
)
def test_the_level_recommended_is_never_looser_than_the_hosts(
    host, offline, file_level, env_level, expected
):
    if file_level:
        host.system.parent.mkdir()
        host.system.write_text(f"schema_version = 1\n[golem]\nlevel = {file_level}\n")
    env = {"GOLEM_LEVEL": env_level} if env_level else {}
    report = json.loads(host("detect", **env))
    item = next(q for q in report["questions"] if q["key"] == "golem.level")
    assert item["recommended"] == expected
    assert item["current"] == file_level
