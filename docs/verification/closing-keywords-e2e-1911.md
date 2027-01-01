# Closing keywords policy: issue #1911

Evidence for [#1911](https://github.com/joshjhall/librarian/issues/1911): the
`merge.closing_keywords` key and `closing-keywords.sh`.

## VERIFIED: offline, in-session

| AC | Evidence |
| -- | -------- |
| Unset: the squash commit still closes its issue | `tests/validate-closing-keywords.sh`: with the key unset or `allow`, the trailer is `Closes`, a commit that has it may merge, and the forge is not asked |
| Forbidden: no closing keyword reaches the squash commit | the same suite refuses a keyword in any commit, the PR title or its body, and an issue that the forge would close. `tests/merge-queue/50-arm.sh`: auto-merge is not turned on then |
| An unreadable config is an error | exit 4 for an unusable `librarian.toml`, exit 3 for a base, commit or PR that cannot be read, and never a verdict |

`gh` and `glab` are stubs in those cases.

## VERIFIED: live, GitHub, read-only (2026-12-31)

`closing-keywords.sh check --pr 1920` in a throwaway clone whose `origin/main` was
given `closing_keywords = "forbid"`. Commit lines are shortened to two of 16:

```text
policy=forbid
closing=found
hit=commit 947152cc418c: Closes #1386
hit=commit d526e641192f: Closes #1386
hit=pr-body: Closes #1386
hit=forge: #1386
exit 1
```

So real `gh` output is read, linked issues included.

## DEFERRED: an issue that stays open after a real merge

This repo leaves the key unset. In a GitHub repo whose default branch has
`closing_keywords = "forbid"`, ship an issue with `/workflow:ship-issue`, then:

```bash
gh issue view {N} --json state,labels
git log -1 --format=%B origin/main
```

Expect the state `OPEN`, the label `status/pr-pending`, and `Refs #{N}` with no closing
keyword in the squash commit.

## VERIFIED: live, GitLab batch checks, read-only (2027-01-01, #1931)

`merge-when-green.sh` has no clone, so it asks the GitLab API. The same requests were made
by hand for four open MRs of `gitlab-org/cli`, and their answers went through
`gitlab-merge-paths.py closing` and `closing-keywords.sh match`. Two of the four:

```text
== !4898 state=opened commits=3 issues=1
commits=3
issues=#8592
closing=found
hit=commit bff28a2f85fd: Closes https://gitlab.com/gitlab-org/cli/-/issues/8592
hit=pr-body: Closes https://gitlab.com/gitlab-org/cli/-/issues/8592
match exit=1
== !4897 state=opened commits=1 issues=1
commits=1
issues=#7855
closing=found
hit=pr-body: Closes #7855
match exit=1
```

So real commit lists, MR texts and `closes_issues` answers are read. No merge was asked
for, and `merge-when-green.sh` itself was not run.

## DEFERRED: GitLab

- With a clone, the GitLab answers are canned. On a GitLab project whose default branch has
  `closing_keywords = "forbid"`, run `closing-keywords.sh check` with `--pr` for an MR that
  says `Closes #N`, and expect both `hit=pr-body:` and `hit=forge:`.
- In the batch, put that MR and one that closes nothing in a file for `merge-when-green.sh`.
  Expect `state=skipped-blocked detail=closes-issue` for the first, which stays open, and
  `state=merged` for the second.
