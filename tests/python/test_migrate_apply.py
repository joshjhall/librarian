"""Unit tests for okf-migrate/migrate.py's `apply` command line (#1412).

The refusals main() makes, and one whole migration. What apply_edits itself does
is in test_apply.py, and the rest of the tool is in test_migrate.py.
"""

from __future__ import annotations

import pytest
from conftest import load_tool
from okf_helpers import (
    INDEX_NAMES,
    SKILLS,
    commit_all,
    concept,
    scrub_env,
    snapshot,
    write_bundle,
)

migrate = load_tool(f"{SKILLS}/okf-migrate/migrate.py")


@pytest.fixture(autouse=True)
def clean_env(monkeypatch):
    scrub_env(monkeypatch)
    monkeypatch.setenv("OKF_PINNED_VERSION", "0.2")
    monkeypatch.setenv("OKF_INDEX_NAMES", " ".join(INDEX_NAMES))


# --- main apply ----------------------------------------------------------------

UNTYPED = "---\nname: x\n---\n"


@pytest.mark.parametrize(
    ("files", "args", "rc", "messages"),
    [
        ({"a.md": concept()}, [], 2, ["requires --confirm"]),
        (
            {"a.md": concept()},
            ["--transform", "split-index", "--confirm"],
            2,
            ["'split-index' is plan-only", "did not make"],
        ),
        (
            {"a.md": concept("[[a]]"), "odd.md": UNTYPED},
            ["--confirm"],
            3,
            ["1 file(s) need a human choice", "odd.md: no inference rule", "feedback"],
        ),
    ],
    ids=["unconfirmed", "plan-only", "ambiguous"],
)
def test_main_apply_refuses(tmp_path, monkeypatch, run_main, files, args, rc, messages):
    root = write_bundle(tmp_path, files)
    monkeypatch.setenv("OKF_BUNDLE_ROOT", str(root))
    before = snapshot(root)
    got, out, err = run_main(migrate, ["migrate.py", "apply", *args])
    assert (got, out) == (rc, "")
    for message in messages:
        assert message in err
    assert snapshot(root) == before


def test_main_apply_needs_a_clean_tree_or_allow_dirty(tmp_path, monkeypatch, run_main):
    root = write_bundle(tmp_path, {"a.md": concept()})
    commit_all(root)
    (root / "a.md").write_text(concept("[[a]]"))
    monkeypatch.setenv("OKF_BUNDLE_ROOT", str(root))
    before = snapshot(root)

    rc, _, err = run_main(migrate, ["migrate.py", "apply", "--confirm"])
    assert rc == 2 and "uncommitted changes" in err and "a.md" in err
    assert snapshot(root) == before

    args = ["migrate.py", "apply", "--confirm", "--allow-dirty"]
    assert run_main(migrate, args) == (0, "", "")
    assert (root / "a.md").read_text() == concept("[a](/a.md)")


def test_main_apply_migrates_once_and_then_finds_nothing(
    tmp_path, monkeypatch, run_main
):
    files = {
        "feedback/a.md": UNTYPED + "\none\n[[b]]\nthree\n",
        "b.md": "---\nmetadata:\n  type: project\n---\n",
    }
    root = write_bundle(tmp_path, files)
    monkeypatch.setenv("OKF_BUNDLE_ROOT", str(root))
    args = ["migrate.py", "apply", "--confirm"]

    assert run_main(migrate, args) == (0, "", "")
    after = snapshot(root)
    assert after["feedback/a.md"].decode() == (
        "---\ntype: feedback\nname: x\n---\n\none\n[b](/b.md)\nthree\n"
    )
    assert after["b.md"].decode() == (
        "---\ntype: project\nmetadata:\n  type: project\n---\n"
    )
    assert after["index.md"].endswith(b"- [b](b.md)\n")

    assert run_main(migrate, args) == (0, "", "")
    assert snapshot(root) == after


def test_main_apply_runs_only_the_named_transform(tmp_path, monkeypatch, run_main):
    root = write_bundle(tmp_path, {"odd.md": UNTYPED + "[[odd]]\n"})
    monkeypatch.setenv("OKF_BUNDLE_ROOT", str(root))
    args = ["migrate.py", "apply", "--transform", "wikilink-convert", "--confirm"]
    assert run_main(migrate, args) == (0, "", "")
    assert snapshot(root) == {"odd.md": (UNTYPED + "[odd](/odd.md)\n").encode()}
