# Ship Issue: The Base Branch

Companion to every protocol whose commands hold `{base}`. It says where that name comes
from, once, for `ship-issue`, `next-issue`, `golem` and `orchestrate` (#1928).

`{base}` is the branch the work lands on: `main` in many repos, `develop` or `master` in
others. Never assume it. Run one of these, bare, and read `base=` from the output. The
first is for work with no PR yet: it reads `branch.base_ref` from `librarian.toml`, and
asks `origin` for its default branch when that is not set. The second is for an open PR or
MR: it asks the forge which branch that one targets.

```bash
<skill-base-dir>/../../scripts/base-ref.sh
<skill-base-dir>/../../scripts/base-ref.sh --pr {pr}
# -> base=develop  base_ref=origin/develop  source=pr|config|default
```

`<skill-base-dir>` is the path in the skill's invocation header. A recipe that already
reads `baseRefName` from the PR has the same answer as `--pr`.

## When to ask

- **Before the PR exists**, ask once, at the first step that needs it.
- **Once the PR is open**, ask again with `--pr` and use that answer from then on. A human
  can retarget a PR, and the PR's base is what the forge will merge into.
- In a batch or a train, each PR has its own base.

## Changing the setting

A branch must not choose what it is reviewed against. So before a PR exists, the setting in
the checkout counts only when it leads to the same base as the one on `origin`'s default
branch. Change it there first. Until then an operator can set `GOLEM_BASE_REF=origin/BRANCH`
for the run. Never set that yourself to get past the refusal: report it.

New worktrees do not ask `origin`: with nothing set they fork from `origin/main`. A repo
whose default branch is not `main` must set `branch.base_ref` to `origin/BRANCH` there first.

## Opening the PR

A forge opens a PR against its own default branch unless told otherwise. Always tell it,
so that the PR targets the branch the work was reviewed against:

- GitHub: add `--base '{base}'` to `gh pr create`.
- GitLab: add `-f target_branch='{base}'` to the `glab api` call in `execute-protocol.md`.

## Writing the name into a command

Keep the single quotes that each recipe shows: `'origin/{base}'`, `'{base}'`. Git allows
`;`, `|` and `$(…)` in a branch name, and double quotes do not stop the last one. Inside
single quotes the shell gives only a `'` a meaning, but git still reads a leading `-` as an
option and a leading `+` as part of a refspec. So a name that holds a `'`, or starts with
`-` or `+`, is reported and never used. `base-ref.sh` refuses it with exit `5`. Apply the
whole rule yourself to a name read from anywhere else, such as `gh pr view`.

## When it does not answer

On any exit but `0` it prints no name and says why on stderr. Report that message. Push,
open and merge nothing, and do not fall back to `main`: a review against the wrong branch
looks like a real one. At L3–L4, stop for a human.

| Exit | Meaning |
| ---- | ------- |
| `2` | usage error |
| `3` | the forge did not name the PR's target, or `origin` its default branch. The lines above the message are the tool's own error: try again only if it can pass |
| `4` | `librarian.toml` is unusable, here or on `origin`'s default branch |
| `5` | `branch.base_ref` is not a branch of `origin`, or the name is unsafe, or it is unset and `origin` has a `main` that is not its default branch: set it. Or it differs from the one on the default branch (§ *Changing the setting*) |

`tests/lint-base-branch-recipes.sh` fails on a recipe that spells `origin/main`, that uses
`{base}` without single quotes, or that does not point here.
