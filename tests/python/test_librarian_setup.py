"""Unit tests for plugins/workflow/scripts/librarian-setup.py (#1385).

tests/validate-librarian-setup.sh covers the wrapper, the exit codes and one run from
an empty host and repo.
"""

from __future__ import annotations

import os
import re

import pytest
from conftest import load_tool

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
        ('review.expected_rules=["required-checks"]', None),
        ('review.human_merge_paths=["/a b/"]', None),
        ("golem.model=a=b", ("golem.model", "a=b")),
    ],
)
def test_parse_set_accepts(pair, expected):
    name, value = ls.parse_set(pair, REGISTRY)
    if expected:
        assert (name, value) == expected
    else:
        assert isinstance(value, list)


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


def test_a_key_is_given_once():
    with pytest.raises(ls.UsageError, match="twice"):
        ls.answers(["golem.level=3"], ["golem.level"], REGISTRY)


def test_each_key_goes_to_its_own_file(host):
    write(host, "--set", "golem.level=3", "--set", "merge.method=squash")
    assert host.system.read_text() == "schema_version = 1\n\n[golem]\nlevel = 3\n"
    assert 'method = "squash"' in host.repo.read_text()
    assert "golem" not in host.repo.read_text()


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
        ("gitlab", [], "GitHub only"),
        ("github", [], "--input -"),
        ("github", None, None),
    ],
)
def test_forge_commands(host, monkeypatch, forge, rules, expected):
    def read(_, facts):
        facts.default_branch = ls.setup_detect.Fact("main")
        facts.rules = ls.setup_detect.Fact(rules, "no answer")

    monkeypatch.setattr(ls.setup_detect, "forge_of", lambda _: forge)
    monkeypatch.setattr(ls.setup_detect, "read_github", read)
    write(host, "--set", "commit.default_branch=pr-only")
    if expected is None:
        with pytest.raises(ls.Unknown, match="no answer"):
            host("forge-commands")
    else:
        assert expected in host("forge-commands")
