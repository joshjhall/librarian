"""Shared pytest plumbing for the plugin Python tools (#1409).

One module per tool: ``tests/python/test_<stem>.py``, where ``<stem>`` is the
tool's basename minus ``.py`` with ``-`` mapped to ``_``
(``autonomy-resolve.py`` -> ``test_autonomy_resolve.py``).
``tests/lint-python-unit-tests.sh`` enforces that mapping, so keep the two in step.

Tools are scripts, not packages: many have hyphenated names, and several import a
same-directory sibling (``prose_spec`` imports ``loc_engine``). ``load_tool``
handles both. A synced pair of copies (``loc_engine.py``, ``prose_spec.py``) gets
ONE test module parametrized over ``synced_copies(stem)``, so the two copies are
held to the same assertions.
"""

from __future__ import annotations

import importlib.util
import os
import sys
from pathlib import Path
from types import ModuleType

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
PLUGINS_DIR = REPO_ROOT / "plugins"

# Git in a fixture reaches local repositories only (#1926), as in
# tests/lib/hermetic-env.sh. A helper that drops GIT_* from the environment sets
# it again.
os.environ["GIT_ALLOW_PROTOCOL"] = "file"


def load_tool(relpath: str) -> ModuleType:
    """Import a plugin tool by its repo-relative path and return the module.

    The tool's own directory goes on ``sys.path`` first, so its sibling imports
    resolve to the copy beside it. Note that ``sys.modules`` caches siblings by
    their bare name, so tests of TWO copies of a pair must not rely on the
    sibling being re-imported per copy. ``load_tool_with_own_siblings`` does that.
    """
    path = REPO_ROOT / relpath
    if not path.is_file():
        raise FileNotFoundError(f"no tool at {path}")
    tool_dir = str(path.parent)
    if tool_dir in sys.path:
        sys.path.remove(tool_dir)
    sys.path.insert(0, tool_dir)
    # Prefixed with the parent dir so a tool named like a stdlib module cannot
    # replace it, and two same-named copies get distinct module objects.
    stem = path.stem.replace("-", "_")
    module_name = f"tool_{path.parent.name.replace('-', '_')}_{stem}"
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot build an import spec for {path}")
    module = importlib.util.module_from_spec(spec)
    # Register before exec so dataclasses/pickling can resolve the module, and
    # unregister on failure so no half-initialized module lingers.
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    return module


def load_tool_with_own_siblings(relpath: str) -> ModuleType:
    """``load_tool``, but every sibling import resolves to the copy beside the tool.

    For a synced tool that imports another synced tool: plain ``load_tool`` would
    hand the second copy the siblings the first one cached, so a defect in the
    second copy's sibling would go untested. The cache is put back afterwards.
    """
    names = {p.stem for p in (REPO_ROOT / relpath).parent.glob("*.py")}
    saved = {name: sys.modules.pop(name) for name in names & sys.modules.keys()}
    try:
        return load_tool(relpath)
    finally:
        for name in names:
            sys.modules.pop(name, None)
        sys.modules.update(saved)


def synced_copies(basename: str) -> list[str]:
    """Return every tracked repo-relative path of a synced tool, sorted.

    Fails loud when fewer than two copies exist: a parametrization over one
    copy would silently stop testing the pair as a pair.
    """
    paths = sorted(str(p.relative_to(REPO_ROOT)) for p in PLUGINS_DIR.rglob(basename))
    if len(paths) < 2:
        raise LookupError(f"expected >=2 synced copies of {basename}, found {paths}")
    return paths


@pytest.fixture
def run_main(capsys):
    """Return ``call(module, argv) -> (rc, stdout, stderr)`` for a tool's main()."""

    def call(module: ModuleType, argv: list[str]) -> tuple[int, str, str]:
        rc = module.main(argv)
        out = capsys.readouterr()
        return rc, out.out, out.err

    return call
