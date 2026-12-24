"""Unit tests for prose_spec.py, both synced copies (#1410).

The two copies are expected to behave identically, so every case holds for both.
Which of these rows each lens emits stays in validate-decomposition-detectors.sh
and validate-sizing-scanner.sh, which also cover the bash fallbacks.
"""

from __future__ import annotations

from pathlib import Path
from types import ModuleType

import pytest
from conftest import REPO_ROOT, load_tool_with_own_siblings, synced_copies

COPIES = {p: load_tool_with_own_siblings(p) for p in synced_copies("prose_spec.py")}

BUDGETS = [
    # path, warn, high, label, category, environment prefix
    (".claude/memory/MEMORY.md", 150, 250, "memory index", "ai", "MEMORY_INDEX"),
    (".claude/memory/a.md", 200, 350, "memory concept", "ai", "MEMORY_CONCEPT"),
    ("a/CLAUDE.md", 400, 600, "CLAUDE.md", "ai", "CLAUDE_MD"),
    ("p/skills/s/SKILL.md", 300, 500, "skill definition", "ai", "SKILL"),
    ("p/agents/a.md", 250, 400, "agent definition", "ai", "AGENT"),
    ("p/skills/s/ref.md", 400, 650, "skill companion", "ai", "COMPANION"),
    ("p/docs/a.md", 500, 800, "documentation", "doc", "DOC"),
]


@pytest.fixture(params=COPIES)
def ps(request, monkeypatch) -> ModuleType:
    monkeypatch.delenv("MEMORY_BUNDLE_ROOT", raising=False)
    for row in BUDGETS:
        monkeypatch.delenv(row[5] + "_WARN", raising=False)
        monkeypatch.delenv(row[5] + "_HIGH", raising=False)
    return COPIES[request.param]


@pytest.mark.parametrize("relpath", COPIES)
def test_each_copy_uses_its_own_sibling(relpath: str) -> None:
    sibling = Path(COPIES[relpath].md_slug.__code__.co_filename)
    assert sibling == (REPO_ROOT / relpath).parent / "loc_engine.py"


# --- bundle classification ---------------------------------------------------


@pytest.mark.parametrize(
    ("value", "want"),
    [
        (None, ".claude/memory"),
        (".claude/memory", ".claude/memory"),
        ("./.claude/memory", ".claude/memory"),
        ("././notes//", "notes"),
        (" notes ", "notes"),
        ("/abs/notes/", "/abs/notes"),
        ("", ""),
        ("   ", ""),
        ("./", ""),
    ],
)
def test_bundle_root(ps: ModuleType, monkeypatch, value: str | None, want: str) -> None:
    if value is not None:
        monkeypatch.setenv("MEMORY_BUNDLE_ROOT", value)
    assert ps._bundle_root() == want


@pytest.mark.parametrize(
    ("root", "path", "want"),
    [
        (None, ".claude/memory/MEMORY.md", "index"),
        (None, ".claude/memory/index.md", "index"),
        (None, ".claude/memory/index-git.md", "index"),
        (None, ".claude/memory/topics/index-git.md", "index"),
        (None, ".claude/memory/indexes.md", "concept"),
        (None, ".claude/memory/a.md", "concept"),
        (None, "/repo/.claude/memory/a.md", "concept"),
        (None, ".claude/memory/docs/a.md", "concept"),
        # Only markdown under the root is bundle prose.
        (None, ".claude/memory/a.py", ""),
        (None, ".claude/memory/index-a.sh", ""),
        (None, ".claude/memory", ""),
        (None, ".claude/memory-old/a.md", ""),
        (None, "x.claude/memory/a.md", ""),
        (None, "MEMORY.md", ""),
        ("notes/", "notes/a.md", "concept"),
        ("notes", ".claude/memory/a.md", ""),
        ("", ".claude/memory/MEMORY.md", ""),
        # The root is literal text, not a glob.
        ("weird[x]root", "weird[x]root/a.md", "concept"),
        ("weird[x]root", "weirdxroot/a.md", ""),
        ("n*s", "notes/a.md", ""),
    ],
)
def test_bundle_kind(
    ps: ModuleType, monkeypatch, root: str | None, path: str, want: str
) -> None:
    if root is not None:
        monkeypatch.setenv("MEMORY_BUNDLE_ROOT", root)
    assert ps.bundle_kind(path) == want


# --- bloat_spec --------------------------------------------------------------


@pytest.mark.parametrize(("path", "warn", "high", "label", "cat", "env"), BUDGETS)
def test_bloat_spec_budget(
    ps: ModuleType,
    monkeypatch,
    path: str,
    warn: int,
    high: int,
    label: str,
    cat: str,
    env: str,
) -> None:
    category = cat + "-file-bloat"
    assert ps.bloat_spec(path) == (warn, high, label, category)
    monkeypatch.setenv(env + "_WARN", "11")
    monkeypatch.setenv(env + "_HIGH", "22")
    assert ps.bloat_spec(path) == (11, 22, label, category)
    monkeypatch.setenv(env + "_WARN", "many")
    assert ps.bloat_spec(path) == (warn, 22, label, category)


@pytest.mark.parametrize(
    ("path", "label"),
    [
        ("a/AGENTS.md", "CLAUDE.md"),
        ("p/agents/a/a.md", "agent definition"),
        ("p/skills/s/sub/ref.md", "skill companion"),
        ("p/docs/deep/a.md", "documentation"),
        # Arm order: the earlier, narrower arm wins.
        (".claude/memory/docs/a.md", "memory concept"),
        (".claude/memory/agents/a.md", "memory concept"),
        ("p/docs/CLAUDE.md", "CLAUDE.md"),
        ("p/skills/s/agents/a.md", "agent definition"),
        ("p/skills/s/docs/a.md", "skill companion"),
        # A top-level path matches like a nested one. The first three rows here
        # expected None until #1724: they recorded a defect, not a choice.
        ("CLAUDE.md", "CLAUDE.md"),
        ("docs/a.md", "documentation"),
        ("agents/a.md", "agent definition"),
        ("AGENTS.md", "CLAUDE.md"),
        ("agents/a/a.md", "agent definition"),
        ("skills/s/SKILL.md", "skill definition"),
        ("skills/s/ref.md", "skill companion"),
        ("./docs/a.md", "documentation"),
        ("/abs/CLAUDE.md", "CLAUDE.md"),
        # A name that only ends the same way does not match.
        ("MYCLAUDE.md", None),
        ("mydocs/a.md", None),
        ("myagents/a.md", None),
        ("myskills/s/SKILL.md", None),
        ("p/skills/s/run.sh", None),
        ("p/docs/a.txt", None),
        ("p/README.md", None),
        ("p/claude.md", None),
    ],
)
def test_bloat_spec_arm(ps: ModuleType, path: str, label: str | None) -> None:
    spec = ps.bloat_spec(path)
    assert (spec and spec[2]) == label


def test_bloat_spec_without_a_bundle(ps: ModuleType, monkeypatch) -> None:
    monkeypatch.setenv("MEMORY_BUNDLE_ROOT", "")
    assert ps.bloat_spec(".claude/memory/a.md") is None
    assert ps.bloat_spec(".claude/memory/docs/a.md")[2] == "documentation"


# --- bundle seams ------------------------------------------------------------


@pytest.mark.parametrize(
    ("path", "want"),
    [
        (".claude/memory/a.md", ".claude/memory"),
        # The file's own directory, not the bundle root (#713).
        (".claude/memory/topics/a.md", ".claude/memory/topics"),
        ("a.md", ".claude/memory"),
    ],
)
def test_concept_dir(ps: ModuleType, path: str, want: str) -> None:
    assert ps.concept_dir(path) == want


@pytest.mark.parametrize(
    ("src", "want"),
    [
        # The shallowest depth with two headings, so a lone title is skipped.
        ("# T\n## A one\n## B", ["a_one", "b"]),
        ("## A\n## B\n### C\n### D", ["a", "b"]),
        ("# T\n## A\n### B\n### C", ["b", "c"]),
        ("# T\n# U\n## A\n## B", ["t", "u"]),
        # Nothing repeats: the shallowest depth.
        ("# T\n## A", ["t"]),
        ("## A\n# T", ["t"]),
        ("# T\n## A\n```\n## no\n```\n## B", ["a", "b"]),
        ("# T\n~~~\n## no\n~~~\n## A", ["t"]),
        ("## ---\n## B", ["section", "b"]),
        ("#no\n  ## no\nbody", []),
        ("", []),
    ],
)
def test_bundle_sections(ps: ModuleType, src: str, want: list[str]) -> None:
    assert ps.bundle_sections(src.split("\n")) == want


@pytest.mark.parametrize(
    ("kind", "src", "evidence", "certainty"),
    [
        (
            "index",
            "# T\n## A\n## B\n## C\n## D\n## E\n## F",
            "index split: 6 topic clusters (a, b, c, d, e) -> index-<topic>.md; "
            "root keeps one pointer line per sub-index",
            "HIGH",
        ),
        # Two sections is the fewest that can split, in both arms.
        (
            "index",
            "## A\n## B",
            "index split: 2 topic clusters (a, b) -> index-<topic>.md; "
            "root keeps one pointer line per sub-index",
            "HIGH",
        ),
        (
            "index",
            "# T",
            "declined: index has no topic clusters to split on "
            "(1 sections) — trim entries instead",
            "LOW",
        ),
        (
            "concept",
            "# T\n## First\n## Second one\n## Third",
            "concept split: extract second_one to notes/topics/second_one.md AND add "
            "its index line (an extracted concept with no index line is an orphan)",
            "HIGH",
        ),
        (
            "concept",
            "## A\n## B",
            "concept split: extract b to notes/topics/b.md AND add "
            "its index line (an extracted concept with no index line is an orphan)",
            "HIGH",
        ),
        (
            "concept",
            "# T",
            "declined: single lesson — no second concept to extract "
            "(1 sections); tighten the prose instead",
            "LOW",
        ),
        (
            "concept",
            "body",
            "declined: single lesson — no second concept to extract "
            "(0 sections); tighten the prose instead",
            "LOW",
        ),
    ],
)
def test_bundle_seam_rows(
    ps: ModuleType, kind: str, src: str, evidence: str, certainty: str
) -> None:
    rows = ps.bundle_seam_rows("notes/topics/a.md", src.split("\n"), kind)
    assert rows == [("decomposition-seam", evidence, certainty)]
