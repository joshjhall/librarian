# Ship Issue: Closing Keywords

Companion to `execute-protocol.md` and `merge-step.md`, also used by
`/workflow:golem` and `/workflow:orchestrate`. Load it when
`closing-keywords.sh policy` prints `trailer=Refs`, when a check below exits
non-zero, or when a merge left its issue open.

A forge closes an issue when `Closes #12`, or a word like it, reaches the default
branch in a commit or in the merged PR's body. It does so even where the text only
explains the keyword. A repo can forbid that with `merge.closing_keywords = "forbid"`
in `librarian.toml` (#1911). Unset, or `"allow"`, changes nothing.

## Which trailer to write

Ask once, before the first commit. `{base}` is found as `base-branch.md` says; a name
holding a `'` is reported, never used:

```bash
<skill-base-dir>/../../scripts/closing-keywords.sh policy --base 'origin/{base}'
```

- `trailer=Closes`: write `Closes #{N}` everywhere, as the protocols show it.
- `trailer=Refs`: write `Refs #{N}` in **every** place where a protocol says
  `Closes #{N}`: commits, the PR body, and each member of a batch. It links the issue
  and closes nothing.
- Any exit but `0`: the policy is unknown. Report the message and push nothing.
  Never read it as "no policy". The one exception is a repo with no `origin`, where
  only a local commit is possible: use `Closes`.

Under `Refs`, write no closing keyword before an issue number in prose either:
"the fix for #12", not "fixes #12".

## Check before each push and each merge

```bash
<skill-base-dir>/../../scripts/closing-keywords.sh check --base 'origin/{base}' --head {sha}
```

`{sha}` is the literal full commit id. Run it before every push of the branch, review
fixes and CI fixes included, because a keyword is cheap to remove only until then.
Add `--pr {pr}` once the PR is open: right after opening it, after you edit its body,
and before a merge. That also reads its title, its body and the issues that
the forge says it will close. Auto-merge does not check again: after you edit an armed PR,
run the check yourself, and disarm on any exit but `0`.

| Exit | Do |
| --- | --- |
| `0` | Go on. |
| `1` | Fix each `hit=` line as below, then check again. Do not push or merge. |
| `2`, `3`, `4` | Not a pass. Report the message, and do not push or merge. |

- `commit SHA`: reword that commit. If it is already pushed, the reword makes a new
  head: disarm auto-merge first, push with `--force-with-lease`, then wait for CI and
  repeat the merge checks. Someone else's commit is theirs to reword: stop and ask.
- `pr-title`, `pr-body`: edit the PR.
- `forge: #N` with no other hit: the issue was linked by hand. Only a person should
  unlink it, in the PR's **Development** box. Stop and say so.

## After a merge under `Refs`

The issue stays open on purpose, and a person closes it. Without a status label,
`/workflow:next-issue` would pick it again, so keep `status/pr-pending` where a
protocol says to remove the in-flight labels. For each issue:

```bash
<skill-base-dir>/../../scripts/label-transition.sh set {N} \
    --add status/pr-pending --remove status/in-progress
```

Then comment: "Merged in PR #{pr}. This repo closes issues by hand: close this one
when you accept the work, and remove `status/pr-pending`." A direct push names the
commit in place of the PR. Say the same in the completion summary.

### A base that is not the forge's default branch

A keyword acts only when it reaches the default branch, so a merge into another base
closes nothing yet, even under `trailer=Closes`. Ask after every merge or direct push:

```bash
<skill-base-dir>/../../scripts/tracks.sh check-closed {N} --wait 60
```

On exit `1` with an issue this work completes in `open=`, compare `{base}` with
`gh repo view --json defaultBranchRef` (`glab repo view`). If they differ, do the label
step above for that issue, and comment: "Merged into `{base}` in PR #{pr}. This issue
closes when that reaches the default branch." If they are the same, report the issue as
still open. Any other exit: say that it is unknown whether the issue closed.

In both cases:

- **Batch:** `tracks.sh check-closed` reports every member as open. That is
  expected, so skip it.
- **Teardown:** an open issue does not mean that the work is undelivered. The merged
  PR is the evidence. After a direct push it is that comment, and the commit it names
  being on the base.
- **Lanes and dependents:** an issue that waits for this one waits until a person
  closes it.
