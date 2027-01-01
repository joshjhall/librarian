# `librarian.toml`: merge settings

Who merges a PR, how it reaches the default branch, and whether that closes its issue.
For the file's format, locations and full list of keys, see
[`librarian-config.md`](librarian-config.md).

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
  names both. A merge queue counts however it was set up. If the token may not read how
  that queue merges, as with an app token and a queue from classic branch protection, the
  merge stops too (#1943). Nothing else in classic protection is read; GitHub then refuses
  the merge itself.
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
