# `librarian.toml`: format, locations and loader

`librarian.toml` records how librarian should work on a host and in a repo.
Most settings are also environment variables, which outrank both files. With no
`librarian.toml`, the scripts use the environment and the defaults below.
`/workflow:setup` recommends values for the main keys and writes both files.

It replaces `.claude/pre-review.yml`, `.claude/ci-tiering.yml` and `.claude/ci-wait.yml`,
which are deprecated but still read. See [Moving from the YAML files](#moving-from-the-yaml-files).

## Files

| Level | Path | Holds |
| --- | --- | --- |
| system | `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/librarian.toml` | Choices about this host |
| repo | `librarian.toml` at the root of the checkout | That repo's working policy |

Both are optional. `CLAUDE_CONFIG_DIR`, or `HOME` without it, must be an absolute
path, so that a checkout cannot supply the system-level file.

The repo root is the nearest directory at or above the current one that contains
`.git`. Outside a repo there is no repo level: the scanners that find a
`librarian.toml` there say on stderr that they do not read it.

A linked worktree reads **its own** copy, so a branch can change the policy that
applies to it. A check that must resist that, such as a merge gate, reads
the file from the base branch instead (`--repo-file`, below).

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

<!-- BEGIN GENERATED config keys: edit librarian-config.keys.tsv, then `just gen-config-docs` -->

| Key | Type | File | Env override | Default | Meaning |
| --- | --- | --- | --- | --- | --- |
| `worktree.dir` | string | system | `GOLEM_WORKTREE_DIR` | `.worktrees` | Directory holding per-issue worktrees, relative to the repo root |
| `worktree.status_dir` | string | system | `GOLEM_STATUS_DIR` | none | Directory holding golem status files and `feed.jsonl`; unset means `.status` inside `worktree.dir` |
| `worktree.local_files` | list | system | `GOLEM_WORKTREE_LOCAL_FILES` | `.env .claude/settings.local.json` | Gitignored files copied into a new worktree |
| `worktree.base_fetch_timeout` | int:1-86400 | system | `GOLEM_BASE_FETCH_TIMEOUT` | `30` | Limit in seconds on fetching the base ref before a worktree forks |
| `worktree.rename_timeout` | int:1-86400 | system | `GOLEM_RENAME_TIMEOUT` | `30` | Limit in seconds on moving a stuck worktree aside |
| `worktree.post_remove_hook` | string | system | `GOLEM_POST_REMOVE_HOOK` | none | Program run after a worktree is removed; unset means `.golem/post-remove` in the main checkout, if there is one |
| `worktree.post_remove_hook_timeout` | int:1-86400 | system | `GOLEM_POST_REMOVE_HOOK_TIMEOUT` | `300` | Limit in seconds on that program |
| `cache.cargo_dir` | string | system | `GOLEM_CARGO_CACHE_DIR` | `/cache/target` | Root of the per-worktree Rust build directories; a path that does not exist turns them off |
| `cache.uv_dir` | string | system | `GOLEM_UV_CACHE_DIR` | `/cache/venv` | Root of the per-worktree Python virtualenvs; a path that does not exist turns them off |
| `golem.model` | string | both | `GOLEM_MODEL` | none | Model a golem runs on; unset inherits the session default |
| `golem.level` | int:1-4 | both:min | `GOLEM_LEVEL` | `4` | Autonomy level a golem launches at |
| `branch.prefix` | string | repo | `GOLEM_BRANCH_PREFIX` | `feature/issue-` | Prefix of an issue branch name |
| `branch.base_ref` | string | repo | `GOLEM_BASE_REF` | `origin/main` | Ref that new worktree branches fork from, and the branch that shipping compares with and delivers to. Unset, shipping uses `origin`'s default branch, but new worktrees still fork from `origin/main`: a repo whose default branch is not `main` must set this first. Before a PR exists, a change counts once it is on that branch |
| `events.sinks` | list | system | `GOLEM_EVENT_SINKS` | none | `http(s)://` endpoints each golem event is POSTed to, besides `feed.jsonl`; the variable also accepts commas. An event can quote a permission request, so list only endpoints you control |
| `events.sink_timeout` | int:1-300 | system | `GOLEM_EVENT_SINK_TIMEOUT` | `2` | Limit in seconds on each of those POSTs |
| `events.listen_addr` | string | system | `GOLEM_EVENT_LISTEN_ADDR` | `127.0.0.1` | Address `golem-event-listener.sh` binds |
| `events.listen_port` | int:1-65535 | system | `GOLEM_EVENT_LISTEN_PORT` | `8787` | Port it binds |
| `events.max_body` | int:1-999999999 | system | `GOLEM_EVENT_MAX_BODY` | `65536` | Largest request body in bytes it accepts |
| `watch.gate_ttl` | int:1-999999999 | system | `GOLEM_BLOCK_TTL` | `3600` | Seconds a gate in the feed counts as current |
| `watch.poll_interval` | int:1-86400 | system | `GOLEM_WATCH_INTERVAL` | `5` | Seconds between polls of the `--stream` modes of `golem-gate-watch.sh` |
| `watch.stall_threshold` | int:1-999999999 | system | `GOLEM_STALL_THRESHOLD` | `1200` | Seconds without progress before a golem is reported as possibly stalled |
| `watch.heartbeat_interval` | int:1-86400 | system | `GOLEM_HEARTBEAT_INTERVAL` | `60` | Seconds between polls of the liveness stream |
| `watch.summary_interval` | int:0-999999999 | system | `GOLEM_LIVENESS_SUMMARY_INTERVAL` | `900` | Seconds between the liveness stream's summary lines; 0 turns them off |
| `watch.sweep_interval` | int:1-86400 | system | `GOLEM_SWEEP_INTERVAL` | none | Seconds between `golem-status.sh --watch` sweeps; unset means the autonomy level decides |
| `watch.work_max_age` | int:1-999999999 | system | `GOLEM_WORK_MAX_AGE` | `3600` | Seconds before a registered background task counts as leaked |
| `inbox.wait` | int:1-86400 | system | `GOLEM_INBOX_WAIT` | `300` | Seconds one `golem-inbox.sh consume` call waits for an answer; keep it under the Bash tool's 600 |
| `inbox.poll` | int:1-86400 | system | `GOLEM_INBOX_POLL` | `3` | Seconds between its reads |
| `mode_check.fix_attempts` | int:1-1000 | system | `GOLEM_MODE_FIX_ATTEMPTS` | `3` | Keystrokes `golem-mode-check.sh --fix` sends one golem before it escalates |
| `mode_check.interval` | int:1-86400 | system | `GOLEM_MODE_CHECK_INTERVAL` | `60` | Seconds between `golem-mode-check.sh --watch` polls |
| `commit.default_branch` | enum:direct,pr-only,either | repo | none | none | How work may reach the default branch: pushed to it (`direct`), only through a PR (`pr-only`), or `either`. Unset means `either`, except that `bin/release.sh` then pushes. Read from the remote's copy of that branch |
| `merge.max_attempts` | int:1-1000 | system | `MERGE_QUEUE_MAX_ATTEMPTS` | `3` | Rebases tried when the base branch moves during a merge |
| `merge.lock_max_age` | int:1-999999999 | system | `MERGE_QUEUE_LOCK_MAX_AGE` | `7200` | Seconds before another golem may take over the merge lock |
| `merge.lock_wait` | int:0-86400 | system | `MERGE_QUEUE_WAIT` | `300` | Seconds one `merge-queue.sh acquire` call waits for the lock; keep it under the Bash tool's 600 |
| `merge.unknown_polls` | int:0-1000 | system | `MERGE_QUEUE_UNKNOWN_POLLS` | `3` | Extra reads while GitHub has not yet computed whether a PR can merge |
| `merge.unknown_sleep` | int:0-86400 | system | `MERGE_QUEUE_UNKNOWN_SLEEP` | `3` | Seconds between those reads |
| `merge.method` | enum:squash,merge,rebase | repo | none | none | How a PR is merged. Checked against what the forge allows, and a mismatch stops the merge. Unset means squash on GitHub and each MR's own setting on GitLab. Read from the PR's base branch |
| `merge.closing_keywords` | enum:allow,forbid | repo | none | none | Whether a merge may close issues through a keyword such as `Closes #12`. `forbid` stops a merge that would. Unset means `allow`. Read from the PR's base branch |
| `merge.timeout` | int:1-86400 | system | `LIBRARIAN_MERGE_TIMEOUT` | `120` | Limit in seconds on one merge call of `merge-when-green.sh` |
| `ci_wait.timeout` | int:1-10080 | system | `LIBRARIAN_CI_WAIT_TIMEOUT` | `15` | Minutes to wait for CI before the wait is extended or put to a human |
| `ci_wait.max_extensions` | int:0-1000 | system | `LIBRARIAN_CI_WAIT_MAX_EXTENSIONS` | `2` | Extra intervals of that length granted at L3 and L4 |
| `ci_wait.poll_timeout` | int:1-86400 | system | `LIBRARIAN_CI_WAIT_POLL_TIMEOUT` | `60` | Limit in seconds on one `gh` or `glab` call of the CI wait |
| `ci_wait.full_run_poll_timeout` | int:1-86400 | system | `LIBRARIAN_CI_FULL_RUN_POLL_TIMEOUT` | `60` | Limit in seconds on one `gh` call of `ci-full-run.sh` |
| `ci_wait.probe_timeout` | int:1-86400 | system | `LIBRARIAN_WAIT_PROBE_TIMEOUT` | `30` | Limit in seconds on one probe of the other `wait-*.sh` scripts and `merge-when-green.sh` |
| `ci_wait.required_checks` | list | repo | none | none | Display names of the checks that must be listed before CI may pass. Read from the PR's base branch |
| `ci_wait.allow_unverified_required` | bool | repo | none | none | `true` lets a token that cannot read checks judge the wait by workflow runs, for the names in `ci_wait.required_checks` only. Read from the PR's base branch |
| `ci_tiering.full_run_workflow` | string | repo | none | none | Workflow file that runs the repo's full CI, such as `ci.yml`. Setting any `ci_tiering` key says that the repo narrows its CI on a PR |
| `ci_tiering.merge_gate_check` | string | repo | none | none | Display name of the check that is red on a narrowed run by design |
| `ci_tiering.auto_retry_job` | string | repo | none | none | Display name of the job whose run is retried automatically when it never got a runner; needs the next key and `ci_tiering.merge_gate_check` |
| `ci_tiering.auto_retry_max_attempts` | int:0-1000 | repo | none | none | The automatic retry happens while fewer than this many attempts of the run, the failed one included, lost the job that way |
| `workflow.wall_timeout` | int:1-10080 | system | `LIBRARIAN_WORKFLOW_WALL_TIMEOUT` | `20` | Minutes one Workflow run gets before it is extended or put to a human |
| `workflow.wall_max_extensions` | int:0-1000 | system | `LIBRARIAN_WORKFLOW_WALL_MAX_EXTENSIONS` | `1` | Extra intervals of that length granted at L3 and L4 |
| `review.route` | string | system | `LIBRARIAN_REVIEW_ROUTE` | `auto` | `auto` lets a documentation-only diff take the cheap review; any other value always runs the full one |
| `review.route_max_lines` | int:0-999999999 | system | `LIBRARIAN_REVIEW_ROUTE_MAX_LINES` | `2000` | Diff lines above which the cheap review is refused |
| `review.surface_ratio` | int:1-100 | system | `REVIEW_CONVERGENCE_SURFACE_RATIO` | `50` | Percent of the previous cycle's reviewed lines that a cycle with no findings must cover to count as converged |
| `review.max_attempts` | int:1-1000 | system | `REVIEW_MAX_ATTEMPTS` | none | Ceiling on review attempts, including ones that produced no review; unset means twice the cycle cap |
| `review.human_merge_paths` | list | repo | none | none | Gitignore-style patterns. A PR that touches a matching file, or `librarian.toml` itself, is merged by a human at every autonomy level. Read from the PR's base branch |
| `review.expected_rules` | list | repo | none | none | GitHub rules the base branch should have: `code-owner-review`, `unattributed-approval`, `required-checks`. A missing one is a warning before the merge, never a refusal |
| `identity.golem` | enum:operator,separate | repo | none | none | Whose GitHub account golems use: the `operator`'s own, or a `separate` bot or app. Decides which bypasses that warning reports |
| `pre_review.test_skip_patterns` | list | repo | none | none | Gitignore-style patterns of files that need no test of their own, added to the built-in ones |
| `pre_review.test_patterns` | list | repo | none | none | Gitignore-style patterns of files that are tests |
| `pre_review.test_discovery` | list | repo | none | none | Paths where a source file's test is found; each holds `{name}`, the file's name without its extension |
| `pre_review.stdout_is_output` | list | repo | none | none | Gitignore-style patterns of files whose print statements are the program's output |
| `token_report.timeout` | int:1-86400 | system | `TOKEN_REPORT_TIMEOUT` | `30` | Limit in seconds on each `token-report.sh` request |
| `token_report.reconcile_pct` | string | system | `TOKEN_REPORT_RECONCILE_PCT` | `0.5` | Percent by which per-model request counts may differ from the total; a string, such as `"0.5"` |
| `context_budget.threshold` | int:1-999999999 | system | `CONTEXT_BUDGET_THRESHOLD` | `175000` | Context size in tokens at which a golem hands off to a fresh session (#784, #1056) |
| `context_budget.floor` | int:1-999999999 | system | `CONTEXT_BUDGET_FLOOR` | `104000` | Tokens a fresh golem session costs before it does anything, which is the price of a handoff (#1056) |
| `repo.trusted_roots` | list | system | `LIBRARIAN_TRUSTED_ROOTS` | none | Directories whose checkouts are read whoever owns them |

<!-- END GENERATED config keys -->

The source of this table is `scripts/librarian-config.keys.tsv`, which both
runtimes read. To add a key, add its row there and run `just gen-config-docs`.
`tests/validate-librarian-config.sh` fails when the table is out of date.

- **`none`** under "Env override" means that only the file can set the key.
- **`both:min`** means either file may set the key, and the smaller value wins.
  See [Precedence](#precedence).
- A **list** is an array of strings. In an env override or a default, its items
  are separated by whitespace. `[]` is a set, empty list.
- A **bool** is `true` or `false`, without quotes.
- An **enum** is a string that must be one of the values listed after `enum:`.
- An empty string is refused. Remove the key to get the default.
- Control characters are refused in every value. So are Unicode line separators and
  invisible format characters (category Cf): bidirectional controls, zero-width
  characters (including the joiner in some emoji), the soft hyphen and tag
  characters. They can make a value differ from what a reviewer sees. Other
  characters that draw nothing, such as variation selectors and the Hangul fillers,
  are accepted.
- Most keys belong to the system-level file: they run a program, send data out, or
  name a directory that gets deleted. A repo's file is written by whoever can commit
  to it, so it may set only `branch.*`, `golem.model`, `golem.level`, `ci_tiering.*`,
  `pre_review.*`, `ci_wait.required_checks`, `ci_wait.allow_unverified_required`,
  `review.human_merge_paths`, `review.expected_rules` and `identity.golem`.
- Nothing else about a string is checked by `get`, so a caller must quote the value
  and refuse a leading `-` before passing it to `git`. `env` refuses one itself, and
  in a repo's file it accepts only letters, digits and `. _ / : @ + [ ] -` in a string,
  with no leading `:` and no `..`.

## Precedence

Environment, then repo, then system, then the default. An environment variable
set to the empty string counts as unset.

`golem.level` is the exception between the two files. When both set it, the
**smaller** value wins, so a repo or a branch can ask for more oversight but can
never exceed the level the host's file sets. `list` names the file whose value won.
The environment still outranks both, and with only one file setting the key, that
file's value is used.

Both files are checked in full on every call, even when the environment supplies
the value.

## Who owns the repo's file

Another user of the same host can plant a `.git` and a `librarian.toml` in a
shared directory such as `/tmp`. So when a repo has a `librarian.toml`, both it
and `.git` must belong to the current user, or every call exits 4. For a symlink,
the owner of the link counts, not that of its target. A checkout with no
`librarian.toml` is not checked.

A checkout mounted into a container can have a different owner. To trust it, list
it in the system-level file:

```toml
schema_version = 1

[repo]
trusted_roots = ["/workspace"]
```

Or set `LIBRARIAN_TRUSTED_ROOTS=/workspace`, for example in the container's
environment. A path containing a space needs the file.

- Each entry is an absolute path with symlinks resolved, as `pwd -P` prints it.
  A relative one is refused.
- An entry covers every checkout at or below it, so one covers a repo and its
  worktrees. `/` turns the check off.
- Don't list a directory that other users can write to.

## Command

```bash
"${CLAUDE_PLUGIN_ROOT}/scripts/librarian-config.sh" get golem.level
"${CLAUDE_PLUGIN_ROOT}/scripts/librarian-config.sh" list
"${CLAUDE_PLUGIN_ROOT}/scripts/librarian-config.sh" env
"${CLAUDE_PLUGIN_ROOT}/scripts/librarian-config.sh" list --repo-file .claude/tmp/base.toml
```

`get` prints the value, one item per line for a list. `list` prints
`key<TAB>value<TAB>source` for every key. The source is `env`, `repo`, `system`,
`default` or `unset`. A list prints as a TOML array, and an unset key as `-`.

`--repo-file PATH` makes `get` and `list` read PATH as the repo's file, in place of
the checkout's. Its owner is not checked, because the caller chose it. A missing
PATH is exit 4.

`env` prints `variable<TAB>value` for every key that a file sets and the environment
does not. The items of a list are joined by spaces, so an item that contains one is
refused. `repo.trusted_roots` is never printed.

| Exit | Meaning |
| --- | --- |
| 0 | The value was printed. An empty list prints nothing |
| 2 | Usage error, or no such key |
| 3 | The key is unset and has no default |
| 4 | The configuration is unusable, and stderr names the file and the problem |

**Never treat exit 4 as "use the default".** It covers an unreadable or malformed
file, a repo file owned by another user, an unknown key, a key in the wrong file, a wrong type or value, a bad
`schema_version`, and an invalid environment override. Exit 1 is never
deliberate, so treat it as a crash.

## How the scripts read it

`scripts/config.sh` sources `librarian-config-env.sh` before it applies its defaults.
That helper exports what `env` prints. A script that does not source `config.sh`
sources the helper itself, and so does the notification hook. When neither file
exists, the helper runs a few file tests and nothing else.

A script that finds the configuration unusable stops with its own exit code for
"cannot tell", and never continues on defaults. The notification hook must not
block a session, so it exits 0 and says on stderr that the event was not recorded.

A long-running watch reads the files once, when it starts. `golem-launch.sh` does
not pass file values on to the golem's tmux session. The golem reads the files
itself, the repo-level one from its own worktree.

The keys with no variable are read by the scripts that need them.
`scripts/ci-tiering.sh` is the one reader of `ci_tiering.*`, and
`scripts/ci-wait-config.sh` of the two `ci_wait` keys below. `scripts/merge-policy.sh`
reads `review.human_merge_paths`, and `scripts/merge-policy-drift.sh` reads
`review.expected_rules` and `identity.golem`.

## The checks a CI wait requires

```toml
schema_version = 1

[ci_wait]
required_checks = ["Merge gate"]
allow_unverified_required = false
```

`ci-wait.sh` reads both keys from the PR's **base branch**, so a PR cannot change
which checks its own wait requires. A PR that adds or edits them has no effect on any
wait until it merges.

- The base is read as this clone last fetched it, from `origin`, or from the first
  remote if there is no `origin`. A base that is not in the clone is fetched once. If
  that fails, or the file is unusable, the wait stops with exit 3.
- That lookup also runs in a repo that declares nothing, because only the base can say
  so. There a base that cannot be named or fetched stops the wait too. So does a base
  with no `librarian.toml` whose `.claude` is a submodule, or a symlink to no directory
  in the repo: a `.claude/ci-wait.yml` could be in it. See
  [below](#moving-from-the-yaml-files).
- The names are added to those of `--require-check` and
  `LIBRARIAN_CI_WAIT_REQUIRED_CHECKS`. A name that the caller ignores with
  `--ignore-check` is dropped, with a note on stderr.
- `allow_unverified_required = true` covers only the names in the file. A name from a
  flag or a variable still needs `--allow-unverified-required`.
- `--repo` skips both keys, because they describe this checkout's repository.
- On GitLab every pipeline must pass, so there `required_checks` is refused as a
  mistake (exit 2). It is read from the checkout.

Four `ci-wait.sh` variables have no key:

| Variable | Why it stays in the environment |
| --- | --- |
| `LIBRARIAN_CI_WAIT_REQUIRED_CHECKS` | It adds to `ci_wait.required_checks`. A key's variable would replace the file's names, which would loosen the check |
| `LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED` | It covers every name, and the key only the file's |
| `LIBRARIAN_CI_WAIT_IGNORED_CHECKS` | It loosens one wait, so it is the caller's choice. A file must not make it for them |
| `LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API` | A repo gets the same protection by naming its external checks in `ci_wait.required_checks`: a token that cannot read checks then fails the wait |

## Paths that only a human merges

```toml
schema_version = 1

[review]
human_merge_paths = [
  "/.github/workflows/",
  "/bin/ci-select.sh",
  "/tests/lib/narrow.sh",
  "/plugins/workflow/scripts/ci-full-run.sh",
]
expected_rules = ["code-owner-review", "unattributed-approval", "required-checks"]

[identity]
golem = "operator"
```

This example reserves the files that decide whether a narrowed CI run may merge
(#1368). A PR that touches one is reviewed and tested as usual, then left open for a
human, at every autonomy level. `merge-ready.sh` refuses it as `human-merge-path`, and
`merge-queue.sh arm` does not arm it. Neither has a flag to override that.

- The list is read from the PR's **base branch**, as last fetched. A PR that adds,
  edits or removes it changes nothing until it merges. The scripts take the base only
  as a remote-tracking ref (`origin/main`), not as a local branch or a commit.
- While the list has an entry, `librarian.toml` itself is reserved too.
- Patterns are gitignore-style. Start one with `/` to match only from the repo root. A
  pattern is refused when it holds a `[`, `]` or backslash, is blank, starts or ends with
  a space, starts with `#` or `!`, or has an empty, `.` or `..` path segment (`//x`,
  `./x`). `?` stands for one ASCII character, so `/app/?id?/` reserves `app/[id]/`. Write
  any other character, such as `é`, as it is, or cover it with `*`.
- The case of ASCII letters does not count, because on a Mac `bin/Gate.sh` overwrites
  `bin/gate.sh`. Other spellings that a filesystem may treat as the same name, such as
  `É` and `é`, are not recognised.
- Every path that the PR changes counts: both sides of a rename, a deletion, a mode
  change and a submodule bump. If the base moved a file while the PR was open, its new
  place counts too, because the merge puts the change there. This needs git 2.38 or later.
- If the base's file or the diff cannot be read, nothing merges until that is fixed.
- `merge-when-green.sh`, the GitLab batch, asks the GitLab API instead: the list at the
  tip of each MR's target branch, and every path that the MR and its merge change (#1898).
  A reserved MR ends as `human-merge` and the batch goes on. One whose list or paths
  cannot be told, such as a diff that GitLab cut short, is `skipped-blocked`.
- **Not covered:** a path that the base reserves after the check: on a native merge queue
  it runs when the PR is put on it, and in `merge-when-green.sh` right before the merge
  call. Nor is anything that merges without librarian's scripts. The list guides golems
  that follow the protocol. It cannot stop someone with a token that the forge lets merge.

### Which account golems use

`identity.golem` records a choice that decides what GitHub's own rules can do:

| Value | What it means for rulesets |
| --- | --- |
| `operator` | Golems use your account, so every bypass you have is theirs. A ruleset with an admin bypass does not hold their merges, and GitHub cannot tell your approval from theirs. A rule with no bypass holds you as well |
| `separate` | Golems use a bot or app that is on no bypass list. Code-owner review then holds their PRs, and you approve as yourself. You must create the account and give golems its token |

Before a merge, `merge-policy-drift.sh` compares `expected_rules` with the active
rulesets of the base branch. It warns when a rule is missing, and when the token in
use can bypass every ruleset that has it. The warning never stops a merge, and nothing
here changes a GitHub setting. It reads rulesets only, not classic branch protection,
and does nothing on GitLab.

| `expected_rules` value | Ruleset setting |
| --- | --- |
| `code-owner-review` | Require review from Code Owners |
| `unattributed-approval` | Require an extra approval for unattributed changes |
| `required-checks` | Require status checks to pass, with at least one check named |

## How work reaches the default branch

```toml
schema_version = 1

[commit]
default_branch = "pr-only"

[merge]
method = "squash"
closing_keywords = "forbid"
```

`scripts/delivery-policy.sh` answers for the first two keys, from the **base branch** as last
fetched, so a PR cannot loosen its own policy (#1386).

| `commit.default_branch` | `/workflow:ship-issue` offers at L1-L2 | L3-L4 takes |
| --- | --- | --- |
| `pr-only` | Branch + PR, Commit only | Branch + PR |
| `direct` | Commit to the default branch + push, Commit only | the push, if the tests pass, the review is clean and no `human_merge_paths` entry is touched; otherwise the commit stays local and the run stops |
| `either`, or unset | all three | Branch + PR |

- "Commit only" is always there, because it delivers nothing. Under `direct` no CI runs
  before the push, so the review and the local tests are the only gate.
- `merge.method` is `squash`, `merge` or `rebase`. Before a merge it is checked against
  what the forge allows: on GitHub the repo's merge buttons and the branch's rulesets,
  on GitLab the project's merge method and squash option. A mismatch stops the merge and
  names both. GitHub's classic branch protection is not read; GitHub then refuses the
  merge itself.
- GitLab merges by the project's own method, so there `merge` means `merge` or
  `rebase_merge`, and `rebase` means `ff`. Both are refused for an MR with squashing on.
- Unset, `merge.method` is squash on GitHub and each MR's own setting on GitLab.
- **Not covered:** `merge-when-green.sh`, the GitLab batch across projects, has no
  checkout to read the keys from, and follows each MR's own setting. Nor do the keys stop
  a person who pushes by hand: a forge rule does that.
- The branch prefix and the ref that branches fork from are `branch.prefix` and
  `branch.base_ref`.

This repo's own `bin/release.sh` obeys these two keys too.

### Whether a merge closes issues

`merge.closing_keywords` says whether words such as `Closes #12` may reach the default
branch (#1911). `scripts/closing-keywords.sh` reads it from the base branch too.

| Value | `/workflow:ship-issue` writes | A merge |
| --- | --- | --- |
| `allow`, or unset | `Closes #N` | is not checked, and closes the issue |
| `forbid` | `Refs #N` | is refused while anything in it would close an issue, which stays open for a person to close |

- Under `forbid` the check reads every commit of the branch, the PR's title and body, and
  the forge's own list of issues that the merge closes. That covers every merge method,
  a merge queue, an issue linked by hand, and a sentence that only mentions the keyword.
- It runs before each push and each merge, and before auto-merge is turned on. The words
  are those that GitHub or GitLab documents, so a GitLab project with its own closing
  pattern is covered only through the forge's list for the MR.
- `merge-when-green.sh`, the GitLab batch, checks the same things over the GitLab API
  (#1931). An MR that would close an issue ends as `skipped-blocked detail=closes-issue`.
- A merged issue keeps `status/pr-pending`, so that `/workflow:next-issue` does not pick it
  again. Whoever closes it removes the label.
- **Not covered:** a person who merges by hand, this repo's
  own `bin/release.sh`, whose commit and PR text name no issue, fixed text
  in a GitLab squash template, a Jira key such as `Closes ABC-1` in a commit, a PR whose
  title, body or linked issues change after auto-merge is turned on, and an issue linked
  by hand after the batch's check.

## Moving from the YAML files

| Deprecated file | Table |
| --- | --- |
| `.claude/ci-tiering.yml` | `[ci_tiering]` |
| `.claude/ci-wait.yml` | `[ci_wait]` |
| `.claude/pre-review.yml` | `[pre_review]` |

The keys keep their names:

```toml
schema_version = 1

[ci_tiering]
full_run_workflow = "ci.yml"
merge_gate_check = "Merge gate"

[pre_review]
test_skip_patterns = [
  "scripts/lib.sh", # sourced, no entry point
]
stdout_is_output = ["src/cli.py"]
```

`required_checks: A, B` in `.claude/ci-wait.yml` becomes an array, as shown
[above](#the-checks-a-ci-wait-requires).

- For each key, `librarian.toml` wins. The YAML file supplies the keys that
  `librarian.toml` does not set, so a file can be moved one key at a time. An empty
  list counts as set.
- While a YAML file is there, the scripts that read it print one line on stderr that
  names its table. `tracks.sh`, `merge-ready.sh` and `lane.sh watch` do not.
- A repo tiers its CI if any `ci_tiering` key is set, or if the YAML file exists.
- `merge_gate_check` must not contain `'`, `"`, `$`, a backtick or `\`, in either file: an
  agent passes it to `ci-wait.sh` on a command line.
- Two forms of `.claude/ci-tiering.yml` that `lane.sh` and `tracks.sh` used to accept
  now stop every script that reads it: a symlink, and a `merge_gate_check` that is
  indented or whose key is quoted. Write a regular file with a plain
  `merge_gate_check: VALUE` line.
- `ci-wait.sh` now reads `.claude/ci-wait.yml` from the PR's base branch too.
- On a branch, `ci-wait.sh` and `ci-tiering.sh --ref` read the two YAML files the same
  way. A `.claude` that links to another directory of the repo is followed. A YAML file
  that is itself a symlink is refused. If `.claude` is a submodule, or links to
  anything else, they cannot tell whether the file exists, so they stop. Put a
  `librarian.toml` on that branch, if only with `schema_version = 1`: it is then used
  alone, and a line on stderr says so.
- `ci-full-run.sh` takes the values from the PR's base branch. The PR that adds them
  still needs its first full run named with `--workflow`.
- Every host that works on the repo needs a librarian that knows these keys. An older
  one reads only the YAML files, and refuses a `librarian.toml` with a key it does not
  know.

`check-code-health` in the `review-audit` plugin reads `pre_review.stdout_is_output`
itself, because that plugin installs without this one. It checks nothing else in the
file, nor who owns it.

## Settings that stay in the environment

These have no key on purpose. They adjust how a script reads a changed Claude Code
screen, a slow host or a large forge, and are not policy for a host or a repo:

- `GOLEM_PANE_FOOTER_LINES`, `GOLEM_PANE_ERROR_LINES`, `GOLEM_PANE_SCROLLBACK_LINES`
- `GOLEM_IDLE_ACTIVITY_WINDOW`
- `GOLEM_PANE_REGISTRY_TIMEOUT`, `GOLEM_PLUGIN_PROBE_TIMEOUT`
- `GOLEM_MARKETPLACE`
- `LIBRARIAN_WAIT_GH_PAGE_SIZE`, `LIBRARIAN_WAIT_GH_MAX_PAGES`
- `LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE`, `LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES`

## TOML the bash fallback reads

With Python 3.11 or newer, any valid TOML works. Without it, as on a stock Mac,
the bash fallback reads this subset and refuses anything else with exit 4:

- blank lines and `#` comments
- `[table]` headers with a bare name
- `key = value` with a bare key, where the value is one of:
  - a string in `"double"` quotes with no backslash, or in `'single'` quotes
  - a plain decimal integer
  - `true` or `false`
  - an array of such strings, which may span lines and hold comments
- LF line endings

Stay inside it if the file is shared with hosts that lack Python 3.11.
