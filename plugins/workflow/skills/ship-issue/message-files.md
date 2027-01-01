# Ship Issue: Commit and PR Text

Companion to `execute-protocol.md`. Load it before the first commit, and follow it for
every later commit, review fixes and CI fixes included.

**Never put a commit message, a PR title or a PR body in a command, even in quotes.**
The text often comes from an issue title, which anyone can write. Inside double quotes,
a backtick or `$(…)` in it runs as shell and `$name` is expanded; inside single quotes, a
`'` ends the string (#1954). So write the text to a file, and give the command the path.

## Write the file

1. If `.claude/tmp/.gitignore` does not exist, `Write` it with the one line `*`, so a
   leftover file is never committed.
1. With the `Write` tool, write the text to its file below. Never build the file with a
   shell command such as `echo` or a heredoc. `Write` needs an absolute path, so put the
   current directory in front. If it refuses because an earlier run left the file, `Read`
   it, then write again. Run the command only after the write succeeds.

| Text | File |
| --- | --- |
| Commit message | `.claude/tmp/ship-commit-{N}.txt` |
| PR or MR body | `.claude/tmp/ship-body-{N}.md` |
| PR or MR title: one line, no newline at the end | `.claude/tmp/ship-title-{N}.txt` |

**On GitLab, put `>` and a space before every body line that starts with `/`.** GitLab
runs such a line (`/close`, `/merge`) as a quick action, with your rights.

## Commit

```bash
git commit -F .claude/tmp/ship-commit-{N}.txt
```

To change the message of the last commit, write the whole new message, then:

```bash
git commit --amend -F .claude/tmp/ship-commit-{N}.txt
```

## The PR body

```text
## Summary
- {what changed and why}

## Test plan
- {how this was tested}

Closes #{N}
```

Under `trailer=Refs` (`closing-keywords.md`), the last line is `Refs #{N}`.

## Change a PR title

`gh pr create --fill-first` takes the title from the subject of the branch's **first**
commit. When the PR needs another one, for example in a batch with one commit per issue,
write the title file, then set it right after the PR opens. `{host}` is the host in the
PR's URL; `gh` fills in `{owner}` and `{repo}`:

```bash
gh api -X PATCH repos/{owner}/{repo}/pulls/{pr} --hostname {host} -F title=@.claude/tmp/ship-title-{N}.txt --jq .title
```

On GitLab:

```bash
glab api -X PUT projects/:id/merge_requests/{pr} -F title=@.claude/tmp/ship-title-{N}.txt
```

## Clean up

Once the PR is open, remove the files, in a command of its own. Do it again after a later
commit:

```bash
rm -f .claude/tmp/ship-commit-{N}.txt .claude/tmp/ship-body-{N}.md .claude/tmp/ship-title-{N}.txt
```

If the PR or MR command fails, keep the files and check the forge before you retry: the
PR may exist already.
