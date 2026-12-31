# Delivery policy and the release PR route: issue #1386

Evidence for [#1386](https://github.com/joshjhall/librarian/issues/1386): the
`commit.default_branch` and `merge.method` keys, `delivery-policy.sh`, and
`bin/release.sh --pr` / `--finish`.

## VERIFIED: offline, in-session

| AC | Evidence |
| -- | -------- |
| Under `pr-only`, `release.sh` never pushes the default branch, and completes through a PR | `tests/release/55-pr-route.sh`: real git against a bare origin whose hook logs every ref the script pushes. The log holds the release branch and the tag, never `main`, and the tag is on the merge commit |
| Under `direct`, today's flow is unchanged | the same fragment, for `direct`, `either` and unset: `main`, then the tag, and `gh` is never called. `40-git-automation.sh` passes with no edit |
| Delivery menus offer exactly the configured routes | `tests/validate-delivery-policy.sh`: each policy's `routes=`, and the options in ship-issue Step 3 match the full list |

`gh`, the CI waiters and the merge itself are stubs in the release cases.

## VERIFIED: live, GitHub, read-only (2026-12-31)

`delivery-policy.sh merge-method` with each method configured in a throwaway clone
whose origin is this repo:

```text
== squash    flag=--squash    source=config    exit 0
== merge     flag=--merge     source=config    exit 0
== rebase    flag=--rebase    source=config    exit 0
```

That agrees with the repo's settings as `gh api` printed them: all three merge buttons
on, and the `pull_request` rule on `main` with
`allowed_merge_methods = ["merge", "squash", "rebase"]`. A refusal was not seen live,
because this repo forbids no method.

## DEFERRED: a real release through a PR

It publishes a release, so it waits for the next one. From an up-to-date `main` with a
clean tree:

```bash
bin/release.sh --full-auto --pr patch; echo "exit $?"
```

Expect, in order: a PR titled `chore(release): release version X.Y.Z`, a full CI run on
its head, the merge, the tag on the merge commit, and the publish check. Exit `3` means
that a human must merge the PR; do that, then:

```bash
bin/release.sh --finish X.Y.Z; echo "exit $?"
```

Record both exit codes, and that `git rev-parse 'vX.Y.Z^{commit}'` is the PR's merge
commit.

## DEFERRED: GitLab

The GitLab answers are canned, with field names from `tests/lib/glab-api-fields.tsv`.
On a GitLab project whose `librarian.toml` sets `merge.method`, run
`delivery-policy.sh merge-method --base origin/main --pr N` and compare it with the
project's merge settings.
