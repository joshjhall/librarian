# `librarian.toml`: format, locations and loader

`librarian.toml` records how librarian should work on a host and in a repo.
Scripts read it through one command, `scripts/librarian-config.sh`.

> **Nothing consumes it yet.** The loader works, but the existing scripts still
> read only their environment variables until #1388 routes them through it. A key
> set today changes what `librarian-config.sh` prints and nothing else.

## Files

| Level | Path | Holds |
| --- | --- | --- |
| system | `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/librarian.toml` | Choices about this host |
| repo | `librarian.toml` at the root of the checkout | That repo's working policy |

Both are optional. `CLAUDE_CONFIG_DIR`, or `HOME` without it, must be an absolute
path, so that a checkout cannot supply the system-level file.

The repo root is the nearest directory at or above the current one that contains
`.git`. Outside a repo there is no repo level.

A linked worktree reads **its own** copy, so a branch can change the policy that
applies to it. A check that must resist that, such as a merge gate, should read
the file from the base branch instead.

A `.librarian.toml` at the repo root is an error: it would otherwise look like
configuration and do nothing.

## Example

```toml
schema_version = 1

[golem]
level = 3

[branch]
prefix = "issue/"
```

`schema_version` is required in each file, and is `1`. A higher number is refused
as written for a newer librarian.

## Keys

| Key | Type | File | Env override | Default |
| --- | --- | --- | --- | --- |
| `worktree.dir` | string | system | `GOLEM_WORKTREE_DIR` | `.worktrees` |
| `worktree.local_files` | list | system | `GOLEM_WORKTREE_LOCAL_FILES` | `.env .claude/settings.local.json` |
| `golem.model` | string | both | `GOLEM_MODEL` | none |
| `golem.level` | int:1-4 | both | `GOLEM_LEVEL` | `4` |
| `branch.prefix` | string | repo | `GOLEM_BRANCH_PREFIX` | `feature/issue-` |
| `branch.base_ref` | string | repo | `GOLEM_BASE_REF` | `origin/main` |

The source of this table is `scripts/librarian-config.keys.tsv`, which both
runtimes read. To add a key, add its row there and here.
`tests/validate-librarian-config.sh` fails when the two differ.

- A **list** is an array of strings. In an env override or a default, its items
  are separated by whitespace. `[]` is a set, empty list.
- An empty string is refused. Remove the key to get the default.
- Control characters are refused in every value, as are Unicode line separators
  and bidirectional controls.
- Nothing else about a string is checked. A repo's file is written by whoever can
  commit to it, so a consumer must quote the value and refuse a leading `-` before
  passing it to `git` or a launch command.

## Precedence

Environment, then repo, then system, then the default. An environment variable
set to the empty string counts as unset.

Both files are checked in full on every call, even when the environment supplies
the value.

## Command

```bash
"${CLAUDE_PLUGIN_ROOT}/scripts/librarian-config.sh" get golem.level
"${CLAUDE_PLUGIN_ROOT}/scripts/librarian-config.sh" list
```

`get` prints the value, one item per line for a list. `list` prints
`key<TAB>value<TAB>source` for every key. The source is `env`, `repo`, `system`,
`default` or `unset`. A list prints as a TOML array, and an unset key as `-`.

| Exit | Meaning |
| --- | --- |
| 0 | The value was printed. An empty list prints nothing |
| 2 | Usage error, or no such key |
| 3 | The key is unset and has no default |
| 4 | The configuration is unusable, and stderr names the file and the problem |

**Never treat exit 4 as "use the default".** It covers an unreadable or malformed
file, an unknown key, a key in the wrong file, a wrong type or value, a bad
`schema_version`, and an invalid environment override. Exit 1 is never
deliberate, so treat it as a crash.

## TOML the bash fallback reads

With Python 3.11 or newer, any valid TOML works. Without it, as on a stock Mac,
the bash fallback reads this subset and refuses anything else with exit 4:

- blank lines and `#` comments
- `[table]` headers with a bare name
- `key = value` with a bare key, where the value is one of:
  - a string in `"double"` quotes with no backslash, or in `'single'` quotes
  - a plain decimal integer
  - an array of such strings on one line
- LF line endings

Stay inside it if the file is shared with hosts that lack Python 3.11.
