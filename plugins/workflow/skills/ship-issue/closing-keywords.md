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

## After a merge that leaves the issue open

A merge, or a direct push, closes nothing in two cases:

- **`trailer=Refs`:** a person closes the issue.
- **`{base}` is not the forge's default branch:** a keyword acts only when it reaches
  that branch, so the issue closes later. `gh repo view --json defaultBranchRef`
  (GitLab: `glab repo view`) names the default branch. If that fails, do the steps
  below, and say that it is unknown whether the issue closes.

Without a status label, `/workflow:next-issue` would pick the issue again, so keep
`status/pr-pending` where a protocol says to remove the in-flight labels. Do this for
each issue, every member of a batch included:

```bash
<skill-base-dir>/../../scripts/label-transition.sh set {N} \
    --add status/pr-pending --remove status/in-progress
```

Then comment, and say the same in the completion summary. A branch
name can hold shell characters, so write the text to a file and never put it in
`--body` or `--message`: `gh issue comment {N} --body-file {file}` (GitLab:
`glab issue note {N} < {file}`).

- `trailer=Refs`, whatever the base: "Merged in PR #{pr}. This repo closes issues by hand: close this one
  when you accept the work, and remove `status/pr-pending`."
- Any other trailer, on another base: "Merged into {base} in PR #{pr}. This issue closes when that reaches the
  default branch: remove `status/pr-pending` then."

After a direct push, write "in commit {sha}" in place of "in PR #{pr}".

What an open issue means to the other protocols, in both cases:

- **Batch:** `tracks.sh check-closed` reports every member as open. That is
  expected, so skip it.
- **Teardown:** an open issue does not mean that the work is undelivered. The merged
  PR is the evidence. After a direct push it is that comment, and the commit it names
  being on the base.
- **Lanes and dependents:** an issue that waits for this one waits until it is closed.
