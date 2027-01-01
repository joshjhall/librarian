#!/usr/bin/env python3
"""librarian-setup: detect, recommend and write librarian.toml (#1385).

Run it through librarian-setup.sh. skills/setup/SKILL.md holds the conversation with
the user; this holds everything that must come out the same each time.
"""

from __future__ import annotations

import argparse
import difflib
import hashlib
import importlib.util
import json
import os
import re
import sys
import tempfile
from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from pathlib import Path
from types import ModuleType

# Run with `python3 -I`, which leaves this file's directory off sys.path.
_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

import setup_detect  # noqa: E402
import setup_questions  # noqa: E402
import setup_redact  # noqa: E402
import setup_toml  # noqa: E402


def _loader() -> ModuleType:
    """librarian-config.py, whose hyphen keeps `import` from finding it."""
    path = os.path.join(_HERE, "librarian-config.py")
    spec = importlib.util.spec_from_file_location("librarian_config", path)
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules["librarian_config"] = module  # dataclasses look their module up
    spec.loader.exec_module(module)
    return module


lc = _loader()

Value = str | list[str]
EPILOG = """\
detect prints JSON: `facts`, `files`, `questions` and `notes`. `files` holds every value
that each file sets now, with only the host of an event sink's URL. A question with
`recommended` null has no recommendation; `reason` says why. Pass the answers so far
with --set, and later questions take them into account.

plan shows the diff of both files and prints changes= and digest=. apply takes the same
--set and --unset and that digest, and writes. Nothing else writes, and nothing here
changes a setting on the forge.

VALUE is the plain text of a string, number or true/false. A list is a JSON array:
  --set 'review.human_merge_paths=["/.github/workflows/"]'
A key goes in the file it belongs to. golem.level and golem.model go in the
system-level one. Keys: docs/librarian-config.md.

--set refuses events.sinks: its URLs can hold a token, and other users can see a command
line. Edit that key in the system-level file by hand. The diff shows only the scheme and
host of any URL. It cuts a comment at a word such as a/b, which may be one.

Exit: 0 done  1 the files changed since `plan`  2 usage
  3 unknown: the forge did not answer  4 a config this cannot use or edit"""


# What merge-policy.sh refuses in a pattern. With one in the list, nothing merges.
BAD_PATTERN = re.compile(r"[\[\]\\]|^[\s#!]|\s$|//|(^|/)\.{1,2}(/|$)|^/$")


class UsageError(Exception):
    """The command line is wrong (exit 2)."""


class Unknown(Exception):
    """The forge did not give the answer that is needed (exit 3)."""


class Stale(Exception):
    """The digest is not that of what would be written now (exit 1)."""


@dataclass(frozen=True)
class File:
    """One of the two files: what it holds now."""

    level: str  # system | repo
    path: Path
    text: str | None  # None: there is no such file
    values: dict[str, Value]


@dataclass(frozen=True)
class Edit:
    file: File
    text: str

    @property
    def changed(self) -> bool:
        return self.text != self.file.text


def level_of(key: object) -> str:
    """The file that setup writes a key to."""
    return "repo" if key.scope == "repo" else "system"  # type: ignore[attr-defined]


def read_files(env: Mapping[str, str], cwd: Path) -> tuple[Path, list[File]]:
    """Both files, fully checked by the loader: an unusable one stops setup."""
    registry = lc.load_registry()
    root = lc.find_repo_root(cwd)
    if root is None:
        raise lc.ConfigError("not in a repository; run setup inside the checkout")
    layers = dict(lc.load_layers(env, cwd, registry))
    system = lc.system_file(env)
    if root == system.parent or lc.same_file(root, system.parent):
        raise lc.ConfigError(
            f"{root} is the Claude config directory, whose librarian.toml is the"
            " system-level file; run setup in another repository"
        )
    check_link(root, system)
    files = []
    for level, path in (("system", system), ("repo", root / lc.FILE_NAME)):
        text = None
        if lc.exists(path):
            text = path.read_bytes().decode("utf-8")
        files.append(File(level, path, text, layers[level]))
    return root, files


def check_link(root: Path, system: Path) -> None:
    """Refuse a repo file that is a link to somewhere else.

    Git can commit a link, and `apply` would follow it and write outside this repo.
    """
    path = root / lc.FILE_NAME
    if lc.same_file(path, system):
        raise lc.ConfigError(f"{path} is the same file as the system-level {system}")
    target = Path(os.path.realpath(path))
    if not target.is_relative_to(os.path.realpath(root)):
        raise lc.ConfigError(
            f"{path} is a link to {target}, outside this repo; run setup"
            " there, or replace the link with a file"
        )


def check_items(name: str, value: Value) -> None:
    """Refuse a list item that the key's own reader would refuse later."""
    if name == "review.human_merge_paths":
        for item in value:
            if BAD_PATTERN.search(item):
                raise UsageError(f"--set {name}: merge-policy.sh refuses {item!r}")
    if name == "review.expected_rules":
        known = [rule for rule, _ in setup_questions.RULES]
        for item in value:
            if item not in known:
                raise UsageError(f"--set {name}: {item!r} is not {', '.join(known)}")


def parse_set(pair: str, registry: Mapping[str, object]) -> tuple[str, Value]:
    """One KEY=VALUE, checked as the loader would check it."""
    name, equals, raw = pair.partition("=")
    if not equals:
        raise UsageError(f"--set takes KEY=VALUE, got {lc.printable(pair)}")
    key = registry.get(name)
    if key is None:
        raise UsageError(f"no such key: {lc.printable(name)}")
    if name == "events.sinks":
        raise UsageError(
            "--set events.sinks: not accepted, because a sink's URL can hold a token"
            " and other users can see a command line. Edit the system-level"
            f" {lc.FILE_NAME} by hand"
        )
    try:
        if key.type == "list":  # type: ignore[attr-defined]
            try:
                items = json.loads(raw)
            except ValueError:
                raise UsageError(f"--set {name}: a list is a JSON array") from None
            value = lc.from_toml(items, key, f"--set {name}")
        else:
            value = lc.from_text(raw, key, f"--set {name}")
        # The scripts read such a key as a variable, which has stricter rules.
        if key.env != "-":  # type: ignore[attr-defined]
            lc.as_env(key, value, level_of(key))
    except lc.ConfigError as exc:
        raise UsageError(str(exc)) from exc
    check_items(name, value)
    return name, value


def answers(
    sets: list[str], unsets: list[str], registry: Mapping[str, object]
) -> dict[str, Value | None]:
    """What the user decided, by key. None means unset."""
    found: dict[str, Value | None] = {}
    for pair in sets:
        name, value = parse_set(pair, registry)
        if name in found:
            raise UsageError(f"{name} is given twice")
        found[name] = value
    for name in unsets:
        if name not in registry:
            raise UsageError(f"no such key: {lc.printable(name)}")
        if name in found:
            raise UsageError(f"{name} is given twice")
        found[name] = None
    return found


def overlay(
    values: Mapping[str, Value], given: Mapping[str, Value | None]
) -> dict[str, Value]:
    merged = {**values, **given}
    return {name: value for name, value in merged.items() if value is not None}


def verify(
    edit: Edit, wanted: dict[str, Value], registry: Mapping[str, object]
) -> None:
    """The loader must read the new text as exactly the values that were asked for."""
    with tempfile.TemporaryDirectory() as folder:
        copy = Path(folder) / lc.FILE_NAME
        copy.write_bytes(edit.text.encode("utf-8"))
        try:
            same = lc.read_layer(copy, edit.file.level, registry) == wanted
        except lc.ConfigError:
            same = False
    if not same:
        raise setup_toml.CannotEdit("the edited text would not hold the new values")


def edit_file(
    file: File, given: Mapping[str, Value | None], registry: Mapping[str, object]
) -> Edit:
    """The new text of one file. A file that does not exist is always created."""
    text = setup_toml.NEW_FILE if file.text is None else file.text
    mine = {k: v for k, v in given.items() if level_of(registry[k]) == file.level}
    changed = {k: v for k, v in mine.items() if file.values.get(k) != v}
    try:
        for name, value in changed.items():
            if value is None:
                text = setup_toml.unset_key(text, name)
                continue
            kind = registry[name].type  # type: ignore[attr-defined]
            bare = kind == "bool" or kind.startswith("int:")
            text = setup_toml.set_key(text, name, setup_toml.render(value, bare))
        edit = Edit(file, text)
        if edit.changed:
            verify(edit, overlay(file.values, mine), registry)
    except setup_toml.CannotEdit as exc:
        raise lc.ConfigError(
            f"{file.path}: cannot edit it safely ({exc}). Change it by hand:"
            f" {', '.join(changed)}"
        ) from exc
    return edit


def check_readable(
    root: Path, edits: list[Edit], env: Mapping[str, str], registry: Mapping
) -> None:
    """Refuse to create a repo file that every script would then refuse to read."""
    system = next(e for e in edits if e.file.level == "system")
    repo = next(e for e in edits if e.file.level == "repo")
    if repo.file.text is not None:
        return  # the loader has checked its owner
    with tempfile.TemporaryDirectory() as folder:
        copy = Path(folder) / lc.FILE_NAME
        copy.write_bytes(system.text.encode("utf-8"))
        values = lc.read_layer(copy, "system", registry)
    trusted = lc.is_trusted(root, lc.trusted_roots(registry, env, values))
    if not trusted and lc.owner_uid(root / ".git") != os.geteuid():
        raise lc.ConfigError(
            f"{root / '.git'} is owned by another user, so a librarian.toml there"
            f" would not be read. If you trust everyone who can write to {root}, add"
            f" it to {lc.TRUST_KEY}"
        )


def digest(edits: list[Edit]) -> str:
    """Identifies what is there now and what would replace it."""
    whole = json.dumps([[str(e.file.path), e.file.text, e.text] for e in edits])
    return hashlib.sha256(whole.encode("utf-8")).hexdigest()[:16]


def shown_values(values: Mapping[str, Value]) -> dict[str, Value]:
    if "events.sinks" not in values:
        return dict(values)
    sinks = [setup_redact.url(url) for url in values["events.sinks"]]
    return {**values, "events.sinks": sinks}


def show(edit: Edit) -> str:
    """The diff, with URLs cut to their host and hidden characters made visible."""

    def lines_of(text: str | None) -> list[str]:
        return text.removesuffix("\n").split("\n") if text else []

    # By line, so that the diff compares what the files really hold.
    safe: dict[str, str] = {}
    for text in (edit.file.text, edit.text):
        hidden = setup_redact.toml(text) if text else None
        for raw, shown in zip(lines_of(text), lines_of(hidden), strict=True):
            if raw != shown:
                safe[raw] = shown

    def visible(line: str) -> str:
        # A CRLF file's line ends in \r, which is not news.
        line = (line[:1] + safe.get(line[1:], line[1:])).rstrip("\r")
        return "\t".join(lc.printable(part) for part in line.split("\t"))

    name = str(edit.file.path)
    before = "/dev/null" if edit.file.text is None else name
    lines = difflib.unified_diff(
        lines_of(edit.file.text), lines_of(edit.text), before, name, lineterm=""
    )
    return "".join(visible(line) + "\n" for line in lines)


def overridden(
    given: Mapping[str, Value | None], env: Mapping[str, str], registry: Mapping
) -> list[str]:
    return [
        f"note: {registry[name].env} is set in the environment, and outranks {name}"
        for name in given
        if env.get(registry[name].env)
    ]


def outranked(
    names: Iterable[str],
    system: Mapping[str, Value],
    repo: Mapping[str, Value],
    registry: Mapping,
) -> list[str]:
    """Keys whose system-level value does not hold here, because the repo sets one."""
    found = []
    for name in names:
        key, here = registry[name], repo.get(name)
        if here is None or level_of(key) == "repo":
            continue
        host = system.get(name, key.default)
        if here == host or (key.scope == "both:min" and int(here) > int(host)):
            continue
        found.append(
            f"note: this repo's {lc.FILE_NAME} sets {name} to {here}, which holds here"
            " instead of the system-level value"
        )
    return found


def write(edit: Edit) -> None:
    """Replace the file in one step. A symlinked config stays a symlink."""
    path = edit.file.path.resolve()
    path.parent.mkdir(parents=True, exist_ok=True)
    handle, name = tempfile.mkstemp(prefix=f".{lc.FILE_NAME}.", dir=path.parent)
    try:
        with os.fdopen(handle, "wb") as out:
            out.write(edit.text.encode("utf-8"))
        if path.exists():
            mode = path.stat().st_mode & 0o777
        else:
            umask = os.umask(0)
            os.umask(umask)
            mode = 0o666 & ~umask
        os.chmod(name, mode)
        os.replace(name, path)
    except BaseException:
        Path(name).unlink(missing_ok=True)
        raise


def base_ref(current: Mapping[str, Value], env: Mapping[str, str]) -> str:
    """The base ref in effect, or an empty string for origin's default branch."""
    key = lc.load_registry()["branch.base_ref"]
    return str(env.get(key.env) or current.get(key.name) or "")


def detect(
    root: Path, files: list[File], given: dict[str, Value | None], env: Mapping
) -> str:
    """The report. ``given`` holds the answers so far."""
    registry = lc.load_registry()
    # A level or model that only the repo sets is not the host's answer.
    own = {
        name: value
        for file in files
        for name, value in file.values.items()
        if level_of(registry[name]) == file.level
    }
    current = overlay(own, given)
    key = registry["worktree.dir"]
    folder = env.get(key.env) or current.get(key.name) or key.default
    run = setup_detect.runner(root)
    facts = setup_detect.detect(root, run, str(folder), base_ref(current, env))
    levels = [env.get(registry["golem.level"].env), current.get("golem.level")]
    strictest = min((str(n) for n in levels if n in ("1", "2", "3", "4")), default="")
    asked = setup_questions.questions(facts, current, strictest)
    for item in asked:
        row = registry[str(item["key"])]
        item["file"] = level_of(row)
        item["default"] = None if row.default == "-" else row.default
    found = setup_questions.notes(facts, current | {key.name: str(folder)})
    found += overridden({str(item["key"]): None for item in asked}, env, registry)
    found += outranked(registry, current, files[1].values, registry)
    report = {
        "facts": facts.as_json(),
        "files": {
            file.level: {"path": str(file.path), "values": shown_values(file.values)}
            for file in files
        },
        "questions": asked,
        "notes": found,
    }
    return json.dumps(report, indent=2) + "\n"


def forge_commands(
    root: Path, current: dict[str, Value], checks: list[str], env: Mapping[str, str]
) -> str:
    run = setup_detect.runner(root)
    answer = setup_detect.forge_of(run)
    if answer.value is None:
        raise Unknown(answer.unknown)
    forge = str(answer.value)
    facts = setup_detect.Facts(forge=forge)
    if forge == "none":
        return "# Nothing to print: the repo has no remote.\n"
    if forge == "gitlab":
        setup_detect.read_gitlab(run, facts, base_ref(current, env))
        if facts.protected.value is None:
            raise Unknown(facts.protected.unknown)
        return setup_questions.gitlab_commands(facts, current)
    if not setup_questions.wanted_rules(current):
        return (
            "# Nothing was compared: the repo's file has no review.expected_rules, and"
            " its commit.default_branch is not pr-only.\n"
        )
    setup_detect.read_github(run, facts, base_ref(current, env))
    if facts.rules.value is None:
        raise Unknown(facts.rules.unknown)
    missing = setup_questions.missing_rules(facts, current)
    if not missing:
        return "# Nothing to change: GitHub has every rule that is expected.\n"
    names = list(checks)
    for key in ("ci_wait.required_checks", "ci_tiering.merge_gate_check"):
        value = current.get(key, [])
        names += value if isinstance(value, list) else [value]
    names = list(dict.fromkeys(names))
    branch = str(facts.base_branch.value)
    return setup_questions.github_commands(branch, missing, names)


def parser() -> argparse.ArgumentParser:
    top = argparse.ArgumentParser(
        prog="librarian-setup.sh",
        description="Detect, recommend and write librarian.toml.",
        epilog=EPILOG,
        formatter_class=argparse.RawDescriptionHelpFormatter,
        allow_abbrev=False,
    )
    commands = top.add_subparsers(dest="command", required=True)
    for name, text in (
        ("detect", "print what was found, and the questions to ask"),
        ("plan", "show the change, and write nothing"),
        ("apply", "write the change that plan showed"),
    ):
        sub = commands.add_parser(name, help=text, allow_abbrev=False)
        sub.add_argument("--set", action="append", default=[], metavar="KEY=VALUE")
        sub.add_argument("--unset", action="append", default=[], metavar="KEY")
        if name == "apply":
            sub.add_argument("--digest", required=True, help="from plan")
    sub = commands.add_parser(
        "forge-commands",
        help="print the gh or glab commands for rules that are missing",
        allow_abbrev=False,
    )
    sub.add_argument("--check", action="append", default=[], metavar="NAME")
    return top


def run(argv: list[str], env: Mapping[str, str], cwd: Path) -> str:
    """Stdout for one command line."""
    args = parser().parse_args(argv)
    registry = lc.load_registry()
    given: dict[str, Value | None] = {}
    if args.command != "forge-commands":
        given = answers(args.set, args.unset, registry)
    root, files = read_files(env, cwd)
    if args.command == "detect":
        return detect(root, files, given, env)
    if args.command == "forge-commands":
        return forge_commands(root, files[1].values, args.check, env)

    edits = [edit_file(file, given, registry) for file in files]
    check_readable(root, edits, env, registry)
    changed = [edit for edit in edits if edit.changed]
    if args.command == "plan":
        lines = [show(edit) for edit in changed]
        system = overlay(files[0].values, given)
        found = overridden(given, env, registry)
        found += outranked(given, system, files[1].values, registry)
        lines += [f"{line}\n" for line in found]
        return "".join(lines) + f"changes={len(changed)}\ndigest={digest(edits)}\n"
    if args.digest != digest(edits):
        raise Stale("this is not the change that plan showed; run plan again")
    out = ""
    for edit in changed:
        try:
            write(edit)
        except OSError as exc:
            sys.stdout.write(out)  # the first file may be written already
            raise lc.ConfigError(
                f"{edit.file.path}: cannot write: {exc.strerror}"
            ) from exc
        out += f"wrote={edit.file.path}\n"
    return out or "wrote=nothing\n"


def main() -> int:
    try:
        sys.stdout.write(run(sys.argv[1:], dict(os.environ), Path.cwd()))
    except UsageError as exc:
        code, text = 2, str(exc)
    except Stale as exc:
        code, text = 1, str(exc)
    except Unknown as exc:
        code, text = 3, str(exc)
    except (lc.ConfigError, OSError) as exc:
        code, text = 4, str(exc)
    else:
        return 0
    sys.stderr.write(f"librarian-setup: {lc.printable(text)}\n")
    return code


if __name__ == "__main__":
    sys.exit(main())
