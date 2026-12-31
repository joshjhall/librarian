#!/usr/bin/env python3
"""librarian-config: read one setting from env, repo, system or default (#1384).

Primary implementation; ``librarian-config.sh`` execs it on python3 >= 3.11 and
is otherwise a bash fallback over a strict TOML subset. The contract (locations,
precedence, exit codes, subset) is in ``docs/librarian-config.md``; parity is
pinned by ``tests/validate-librarian-config.sh``.

Exit codes: 0 value printed, 2 usage error or no such key, 3 unset with no
default, 4 config unusable. 1 is never deliberate, so a crash is not an answer.
"""

from __future__ import annotations

import os
import re
import stat
import sys
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path

if sys.version_info < (3, 11):  # noqa: UP036  # run by hand on an older python3
    sys.stderr.write(
        "librarian-config: needs python3 >= 3.11; run librarian-config.sh instead\n"
    )
    sys.exit(4)

import tomllib

# Run with `python3 -I`, which leaves this file's directory off sys.path.
_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

from hidden_text import replace_hidden  # noqa: E402

SCHEMA_VERSION = 1
FILE_NAME = "librarian.toml"
TRUST_KEY = "repo.trusted_roots"
REGISTRY = Path(__file__).resolve().parent / "librarian-config.keys.tsv"
REPO_FILE_FLAG = "--repo-file"
USAGE = """Usage: librarian-config <get KEY|list> [--repo-file PATH]
       librarian-config env
  get KEY   print the key's value (a list prints one item per line)
  list      print key<TAB>value<TAB>source for every key
            --repo-file reads PATH as the repo's file, whoever owns it
  env       print variable<TAB>value for every key that a file sets and the
            environment does not (librarian-config-env.sh exports them)"""

Value = str | list[str]


class ConfigError(Exception):
    """The configuration cannot be trusted (exit 4)."""


class UsageError(Exception):
    """The command line is wrong (exit 2)."""


@dataclass(frozen=True)
class Key:
    """One row of the registry. An ``env`` of ``-`` means no variable."""

    name: str
    type: str
    scope: str
    env: str
    default: str


def load_registry(path: Path = REGISTRY) -> dict[str, Key]:
    """Read the key registry; a missing or misshapen one is a ConfigError."""
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, ValueError) as exc:
        raise ConfigError(f"{path}: cannot read the key registry: {exc}") from exc
    keys: dict[str, Key] = {}
    for line in text.split("\n"):
        if not line or line.startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) != 6 or not all(fields):
            raise ConfigError(f"{path}: malformed registry row: {line}")
        keys[fields[0]] = Key(*fields[:5])
    if not keys:
        raise ConfigError(f"{path}: the key registry is empty")
    return keys


def printable(text: str) -> str:
    """Replace what a hostile key name could drive the terminal with, or hide."""
    return replace_hidden(text, lambda _: "?")


# C0, DEL, C1, the Unicode line separators and every invisible character of category
# Cf: what can drive a terminal, or make a value differ from what a reader sees. No
# value here needs one, so it is refused, not stripped. Left out: Cf characters that
# draw or arrange visible text (Arabic number signs, hieroglyph joiners), and the
# variation selectors, which are not Cf (error text replaces the hidden ones, see
# hidden_text.py). HIDDEN in librarian-config.sh is the same set.
CONTROL_RE = re.compile(
    r"[\x00-\x1f\x7f-\x9f\u00ad\u061c\u180e\u200b-\u200f\u2028-\u202e"
    r"\u2060-\u2064\u2066-\u206f\ufeff\ufff9-\ufffb"
    r"\U0001bca0-\U0001bca3\U0001d173-\U0001d17a\U000e0000-\U000e007f]"
)


# What `env` accepts in a string from a repo's file: enough for a branch name and a
# model id, and nothing a shell gives a meaning to. git still reads `:/text` as a search
# of commit messages and `a...b` as a merge base, so NOT_PLAIN refuses those.
PLAIN_RE = re.compile(r"[]A-Za-z0-9._/:@+[-]+")
NOT_PLAIN = re.compile(r"\A:|\.\.")
PLAIN_TEXT = "letters, digits and . _ / : @ + [ ] - in a repo's file"


def has_control(text: str) -> bool:
    return CONTROL_RE.search(text) is not None


def split_items(text: str) -> list[str]:
    """Split an env or registry list the way an unquoted shell expansion does."""
    return [item for item in re.split(r"[ \t\n]+", text) if item]


def check_text(text: str, where: str) -> str:
    if not text:
        raise ConfigError(f"{where}: is empty; remove it to use the default")
    if has_control(text):
        raise ConfigError(f"{where}: contains a control or invisible character")
    return text


def check_int(number: int, key: Key, where: str) -> str:
    low, high = key.type.removeprefix("int:").split("-")
    if not int(low) <= number <= int(high):
        raise ConfigError(f"{where}: must be an integer from {low} to {high}")
    return str(number)


def check_enum(text: str, key: Key, where: str) -> str:
    allowed = key.type.removeprefix("enum:").split(",")
    if text not in allowed:
        raise ConfigError(f"{where}: must be one of {', '.join(allowed)}")
    return text


def from_toml(raw: object, key: Key, where: str) -> Value:
    """Check a parsed TOML value against the key's type."""
    if key.type == "string":
        if not isinstance(raw, str):
            raise ConfigError(f"{where}: must be a string")
        return check_text(raw, where)
    if key.type == "list":
        if not isinstance(raw, list) or not all(isinstance(item, str) for item in raw):
            raise ConfigError(f"{where}: must be an array of strings")
        return [check_text(item, f"{where}: item") for item in raw]
    if key.type == "bool":
        if not isinstance(raw, bool):
            raise ConfigError(f"{where}: must be true or false")
        return str(raw).lower()
    if key.type.startswith("enum:"):
        if not isinstance(raw, str):
            raise ConfigError(f"{where}: must be a string")
        return check_enum(raw, key, where)
    if not isinstance(raw, int) or isinstance(raw, bool):
        raise ConfigError(f"{where}: must be an integer")
    return check_int(raw, key, where)


def from_text(raw: str, key: Key, where: str) -> Value:
    """Check a value that arrives as text: an env var or a registry default."""
    if key.type == "string":
        return check_text(raw, where)
    if key.type == "list":
        return [check_text(item, f"{where}: item") for item in split_items(raw)]
    if key.type == "bool":
        if raw not in ("true", "false"):
            raise ConfigError(f"{where}: must be true or false")
        return raw
    if key.type.startswith("enum:"):
        return check_enum(raw, key, where)
    if not re.fullmatch(r"0|-?[1-9][0-9]{0,8}", raw):
        raise ConfigError(f"{where}: must be an integer")
    return check_int(int(raw), key, where)


def exists(path: Path) -> bool:
    """Whether anything is at path, dangling symlinks included.

    Only "no such file" means absent. A permission error must not, or a config
    behind an unsearchable directory would read as all defaults.
    """
    try:
        path.lstat()
    except FileNotFoundError:
        return False
    except OSError as exc:
        raise ConfigError(
            f"{path}: cannot tell whether it exists: {exc.strerror}"
        ) from exc
    return True


def find_repo_root(start: Path) -> Path | None:
    """The nearest directory at or above start holding a .git, or None."""
    for directory in (start, *start.parents):
        if exists(directory / ".git"):
            return directory
    return None


def parse_file(path: Path) -> dict[str, object]:
    try:
        if not stat.S_ISREG(path.stat().st_mode):
            raise ConfigError(f"{path}: is not a regular file")
        with path.open("rb") as handle:
            return tomllib.load(handle)
    except OSError as exc:
        raise ConfigError(f"{path}: cannot read: {exc.strerror}") from exc
    except (ValueError, RecursionError) as exc:
        raise ConfigError(f"{path}: malformed TOML: {printable(str(exc))}") from exc


def check_schema_version(data: dict[str, object], path: Path) -> None:
    version = data.get("schema_version")
    if version is None:
        raise ConfigError(
            f"{path}: schema_version is missing;"
            f" add `schema_version = {SCHEMA_VERSION}`"
        )
    if not isinstance(version, int) or isinstance(version, bool) or version < 1:
        raise ConfigError(f"{path}: schema_version must be {SCHEMA_VERSION}")
    if version > SCHEMA_VERSION:
        # Not echoed: formatting a huge hex integer raises ValueError.
        raise ConfigError(
            f"{path}: schema_version was written for a newer librarian"
            f" (this one reads {SCHEMA_VERSION}); update the plugin"
        )


def read_layer(path: Path, layer: str, registry: Mapping[str, Key]) -> dict[str, Value]:
    """Read and fully validate one file. An absent file is an empty layer."""
    if not exists(path):
        return {}
    data = parse_file(path)
    check_schema_version(data, path)
    tables = {name.split(".")[0] for name in registry}
    values: dict[str, Value] = {}
    for table, body in data.items():
        if table == "schema_version":
            continue
        if table not in tables:
            raise ConfigError(f"{path}: unknown key or table: {printable(table)}")
        if not isinstance(body, dict):
            raise ConfigError(f"{path}: {table} must be a table")
        for name, raw in body.items():
            full = f"{table}.{name}"
            key = registry.get(full)
            if key is None:
                raise ConfigError(f"{path}: unknown key: {printable(full)}")
            if key.scope not in ("both", "both:min", layer):
                raise ConfigError(
                    f"{path}: {full} belongs in the {key.scope}-level file"
                )
            values[full] = from_toml(raw, key, f"{path}: {full}")
    return values


def system_file(env: Mapping[str, str]) -> Path:
    name = next((n for n in ("CLAUDE_CONFIG_DIR", "HOME") if env.get(n)), None)
    if name is None:
        raise ConfigError(
            "cannot locate the system-level file: CLAUDE_CONFIG_DIR and HOME are unset"
        )
    # main() decoded the environment as UTF-8, but a path must use the filesystem's
    # encoding, or a non-ASCII one would look absent in another locale.
    base = Path(os.fsdecode(env[name].encode("utf-8", "surrogateescape")))
    # Relative to a checkout, it would let the repo supply the system-level file.
    if not base.is_absolute():
        raise ConfigError(
            f"cannot locate the system-level file: {name} is not an absolute path"
        )
    return (base if name == "CLAUDE_CONFIG_DIR" else base / ".claude") / FILE_NAME


def same_file(one: Path, other: Path) -> bool:
    try:
        return one.samefile(other)
    except OSError:
        return False


def owner_uid(path: Path) -> int:
    """Who owns path itself: a planted symlink must not borrow its target's owner."""
    try:
        return path.lstat().st_uid
    except OSError as exc:
        raise ConfigError(f"{path}: cannot read its owner: {exc.strerror}") from exc


def trusted_roots(
    registry: Mapping[str, Key], env: Mapping[str, str], system: dict[str, Value]
) -> list[str]:
    """The directories the host trusts. The repo file is never consulted."""
    if TRUST_KEY not in registry:
        raise ConfigError(f"{REGISTRY}: the key registry has no {TRUST_KEY}")
    value, _ = resolve(registry[TRUST_KEY], env, [("system", system)])
    entries = value if isinstance(value, list) else []
    for entry in entries:
        if not entry.startswith("/"):
            raise ConfigError(f"{TRUST_KEY}: {entry} is not an absolute path")
    return entries


def is_trusted(root: Path, entries: list[str]) -> bool:
    """Whether root is one of the entries or below one. Compared as bytes."""
    path = os.fsencode(root).rstrip(b"/") + b"/"
    return any(
        path.startswith(entry.encode("utf-8", "surrogateescape").rstrip(b"/") + b"/")
        for entry in entries
    )


def check_owner(root: Path, trusted: list[str]) -> None:
    """Refuse a repo file that another user could have planted (#1783)."""
    if is_trusted(root, trusted):
        return
    for path in (root / ".git", root / FILE_NAME):
        if owner_uid(path) != os.geteuid():
            raise ConfigError(
                f"{path}: is owned by another user, so {root / FILE_NAME} is not"
                f" read; if you trust everyone who can write to {root}, add it to"
                f" {TRUST_KEY} in the system-level file or to LIBRARIAN_TRUSTED_ROOTS"
            )


def load_layers(
    env: Mapping[str, str],
    cwd: Path,
    registry: Mapping[str, Key],
    repo_file: Path | None = None,
) -> list[tuple[str, dict[str, Value]]]:
    """Both file layers, highest precedence first.

    ``repo_file`` stands in for the checkout's file. The caller vouches for it, so
    its owner is not checked, and a missing one is an error.
    """
    system_path = system_file(env)
    system = read_layer(system_path, "system", registry)
    trusted = trusted_roots(registry, env, system)
    repo: dict[str, Value] = {}
    if repo_file is not None:
        if not exists(repo_file):
            raise ConfigError(f"{repo_file}: does not exist")
        repo = read_layer(repo_file, "repo", registry)
        return [("repo", repo), ("system", system)]
    root = find_repo_root(cwd)
    if root is not None:
        hidden = root / f".{FILE_NAME}"
        if exists(hidden):
            raise ConfigError(f"{hidden}: is not read; rename it to {FILE_NAME}")
        # A config dir that is itself a repo has one file, not two.
        if exists(root / FILE_NAME) and not same_file(root / FILE_NAME, system_path):
            check_owner(root, trusted)
            repo = read_layer(root / FILE_NAME, "repo", registry)
    return [("repo", repo), ("system", system)]


def resolve(
    key: Key, env: Mapping[str, str], layers: list[tuple[str, dict[str, Value]]]
) -> tuple[Value | None, str]:
    """The key's value and where it came from: env > repo > system > default.

    A ``both:min`` key takes the smaller of the two files' values instead (#1782).
    """
    raw = None if key.env == "-" else env.get(key.env)
    if raw:  # an empty variable is unset, as in config.sh's `:=`
        return from_text(raw, key, f"environment: {key.env}"), "env"
    found = [(values[key.name], name) for name, values in layers if key.name in values]
    if found and key.scope == "both:min":
        return min(found, key=lambda item: int(item[0]))  # a tie keeps the first
    if found:
        return found[0]
    if key.default == "-":
        return None, "unset"
    return from_text(key.default, key, f"registry default of {key.name}"), "default"


def render(value: Value | None) -> str:
    """One-line form for `list`: a list as a TOML array, an unset key as `-`."""
    if value is None:
        return "-"
    if isinstance(value, str):
        return value
    quoted = (item.replace("\\", "\\\\").replace('"', '\\"') for item in value)
    return "[" + ", ".join(f'"{item}"' for item in quoted) + "]"


def as_env(key: Key, value: Value, source: str) -> str:
    """The value as the text of key's variable, or a ConfigError if it can't be."""
    where = f"{source}-level {FILE_NAME}: {key.name}"
    if isinstance(value, str):
        # Many of these end up as a word of a git or claude command line.
        if value.startswith("-"):
            raise ConfigError(f"{where}: must not start with `-`")
        # Anyone who can commit to a repo writes its file, and scripts print these
        # in commands for a person to paste.
        if source == "repo" and not PLAIN_RE.fullmatch(value):
            raise ConfigError(f"{where}: may hold only {PLAIN_TEXT}")
        if source == "repo" and NOT_PLAIN.search(value):
            raise ConfigError(
                f"{where}: must not start with `:` or contain `..` in a repo's file"
            )
        return value
    # A script splits the variable on whitespace, so such an item would become two.
    if any(" " in item for item in value):
        raise ConfigError(f"{where}: an item must not contain a space")
    return " ".join(value)


def env_rows(
    registry: Mapping[str, Key],
    env: Mapping[str, str],
    layers: list[tuple[str, dict[str, Value]]],
) -> str:
    """`env`: what the files add to the environment, one variable per line."""
    rows = []
    for key in registry.values():
        # The trust list is the loader's own; exported, it would outrank the file.
        if key.env == "-" or key.name == TRUST_KEY or env.get(key.env):
            continue
        value, source = resolve(key, env, layers)
        if value is not None and source in ("repo", "system"):
            rows.append(f"{key.env}\t{as_env(key, value, source)}\n")
    return "".join(rows)


def run(argv: list[str], env: Mapping[str, str], cwd: Path) -> tuple[int, str]:
    """Return the exit code and stdout for one command line."""
    registry = load_registry()
    repo_file = None
    if len(argv) > 2 and argv[-2] == REPO_FILE_FLAG and argv[0] in ("get", "list"):
        if not argv[-1]:
            raise UsageError(f"{REPO_FILE_FLAG} is empty")
        repo_file = Path(argv[-1])
        argv = argv[:-2]
    if argv == ["list"]:
        layers = load_layers(env, cwd, registry, repo_file)
        rows = []
        for key in registry.values():
            value, source = resolve(key, env, layers)
            rows.append(f"{key.name}\t{render(value)}\t{source}\n")
        return 0, "".join(rows)
    if argv == ["env"]:
        return 0, env_rows(registry, env, load_layers(env, cwd, registry))
    if len(argv) != 2 or argv[0] != "get":
        raise UsageError("expected `get KEY`, `list` or `env`")
    if argv[1] not in registry:
        raise UsageError(f"no such key: {printable(argv[1])}")
    layers = load_layers(env, cwd, registry, repo_file)
    value, _ = resolve(registry[argv[1]], env, layers)
    if value is None:
        return 3, ""
    items = [value] if isinstance(value, str) else value
    return 0, "".join(f"{item}\n" for item in items)


def main() -> int:
    # Bytes in, bytes out: a non-UTF-8 value in the environment must round-trip.
    env = {
        name.decode("utf-8", "surrogateescape"): value.decode(
            "utf-8", "surrogateescape"
        )
        for name, value in os.environb.items()
    }
    try:
        try:
            cwd = Path.cwd()
        except OSError as exc:
            raise ConfigError(
                f"cannot read the current directory: {exc.strerror}"
            ) from exc
        code, out = run(sys.argv[1:], env, cwd)
    except UsageError as exc:
        code, out, err = 2, "", f"{exc}\n{USAGE}"
    except ConfigError as exc:
        # Another user can choose the paths in a message.
        code, out, err = 4, "", replace_hidden(str(exc), lambda _: "?", has_control)
    else:
        err = ""
    if err:
        sys.stderr.buffer.write(
            f"librarian-config: {err}\n".encode("utf-8", "backslashreplace")
        )
    sys.stdout.buffer.write(out.encode("utf-8", "surrogateescape"))
    return code


if __name__ == "__main__":
    sys.exit(main())
