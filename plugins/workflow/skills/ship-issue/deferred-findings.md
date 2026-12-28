# Ship Issue — File Deferred Review Findings

Companion to `ship-issue/ci-review-protocol.md`, split out of it in #1425 when
that file reached its prose budget. Load it when a review cycle (or the pre-PR
pass, Step 3.5 item 6) leaves `deferrable` findings to file.

File each deferrable finding collected in the pre-PR pass and every loop cycle
with the steps below, at every autonomy level. Take its labels from
`file-issue/label-guide.md`. Do **not** hand a finding to `/workflow:file-issue`:
its create command takes the title and body as shell arguments.

**No finding text goes into a shell argument, in any recipe here** (#1437). A
finding's title and description are LLM-generated and may contain backticks,
`$(...)`, quotes, or newlines that would break out of a quoted string and
execute — and this path runs unattended at **L4** with no human gate. Such text
goes into a file with the **`Write` tool** and is passed by `--body-file`, so it
never reaches a shell. The placeholders in the fenced commands below are
numbers and existing label names only. `tests/validate-shared-tmp-body.sh` fails
on any other `{…}` or `<…>` there, on any `$` or backtick, on any placeholder
in an inline `gh` or `glab` command, and on `gh` or `glab` outside a command
fence or code span. A `text` fence is not a command fence.

**Put every `@name` from a finding in backticks** in the issue body and the report,
or drop the `@`. A bare one, such as a decorator, notifies whoever holds that login.

## The body file: unique, in the worktree, checked twice

The body file lives in **this worktree**, never in host `/tmp` (#1425). A fixed
`deferred-finding-{n}.md` there is shared by every golem and every repo on the
host; the `Write` tool refuses to overwrite a file it has not read, so the write
fails and `gh issue create` posts **another golem's stale body** — at exit 0.
`mktemp` does not fix it: an existing unread file fails `Write` the same way.
`tests/lint-shared-tmp-body.sh` fails any recipe that publishes a body file
from host `/tmp`, or keeps scratch at a fixed name there (#1426).

Spell every path literally — this runs worktree-isolated
(`next-issue/worktree-safe-recipes.md`). With `{pr_number}`, the review
`{cycle}` (`0` for the pre-PR pass), and the finding's index `{n}` substituted:

1. `Write` the body to `.claude/tmp/deferred-finding-{pr_number}-c{cycle}-{n}.md`
   — the finding's title as the first line, a blank line, its description, a
   blank line, then exactly this trailer line:
   `Deferred from PR #{pr_number} (review cycle {cycle}, finding {n}).`
   `.claude/tmp/` is the git-ignored scratch directory the review harness
   staging already excludes (`**/.claude/tmp/`), so the file never dirties the
   worktree. **If `Write` errors for any reason, do not create the issue** —
   record the finding as **NOT filed** and go to the next one.

2. **Check before creating** — THIS finding's trailer must be the file's last
   line (last, so a description that quotes a trailer cannot satisfy it):

   ```bash
   tail -n 1 .claude/tmp/deferred-finding-{pr_number}-c{cycle}-{n}.md | command grep -Fx 'Deferred from PR #{pr_number} (review cycle {cycle}, finding {n}).'
   ```

   Non-zero → **NOT filed**, same as a failed write. Never fall through to
   `gh issue create` on a body you have not just verified.

3. Create the issue from that file. The `--title` is fixed apart from its
   numbers; the finding's real title is already the body's first line. Each label
   must be one the repo already has (`gh label list --limit 200`; the default
   stops at 30), never text copied from the finding. Leave out a label the repo
   lacks. Keep `effort/`: `/workflow:next-issue` selects by severity and effort:

   ```bash
   gh issue create --title "Deferred review finding {n} from PR #{pr_number} (review cycle {cycle})" \
     --body-file .claude/tmp/deferred-finding-{pr_number}-c{cycle}-{n}.md \
     --label "type/{type},severity/{sev},effort/{eff},component/{comp}"
   ```

   It prints the new issue's URL (`…/issues/1430`); its trailing number is
   `{issue_number}` below. Non-zero exit, or no URL → **NOT filed (state
   unknown)**: `gh` can fail after the server created the issue, so keep the
   body file and never retry blind — a human checks for the issue, then
   removes the file. Never guess the number.

4. **Check after creating** — the published body must carry the trailer:

   ```bash
   gh issue view {issue_number} --json body --jq .body | command grep -Fx 'Deferred from PR #{pr_number} (review cycle {cycle}, finding {n}).'
   ```

   Non-zero → report **mis-filed #{issue_number}** (or **unverified** when
   `gh issue view` itself errored) and keep the body file as evidence; do not
   delete it. A kept file makes step 1's `Write` fail on a
   re-run of the same `{cycle}`/`{n}` — that finding then reads NOT filed until
   a human reads the evidence and removes it, never silently overwritten.

5. Only after step 4 passes, remove the body file:

   ```bash
   rm .claude/tmp/deferred-finding-{pr_number}-c{cycle}-{n}.md
   ```

### On GitLab

`glab issue create` takes the body only as an argument, so use `glab api`, whose
`-F name=@file` reads the value from the file. Steps 1, 2 and 5 are the same,
except that the trailer (and step 2's check) says `MR !{pr_number}` where GitHub's
says `PR #{pr_number}`: `#` would link an issue.

**Start every line taken from a finding with `> `**, in the body file and in the
report below. GitLab runs a line that starts with `/` (`/close`, `/merge`) as a
quick action, with your rights. The trailer is not finding text: leave it bare.

For step 3, with labels from `glab label list --per-page 100`:

```bash
glab api projects/:id/issues -F title='Deferred review finding {n} from MR !{pr_number} (review cycle {cycle})' \
  -F description=@.claude/tmp/deferred-finding-{pr_number}-c{cycle}-{n}.md \
  -F labels='type/{type},severity/{sev},effort/{eff},component/{comp}'
```

`{issue_number}` is the `iid` in the JSON it prints. For step 4:

```bash
glab api projects/:id/issues/{issue_number} | command grep -F 'Deferred from MR !{pr_number} (review cycle {cycle}, finding {n}).'
```

A failure in either means what it means in steps 3 and 4 above.

### With no PR (shipping Options 2 and 3)

File after the commit lands, with the same steps and two substitutions, where
`{sha}` is that commit's short SHA, copied from `git rev-parse --short=12 HEAD`:

- `commit {sha}` for `PR #{pr_number}` or `MR !{pr_number}`, in the title, the
  trailer and both checks.
- `{sha}` for `{pr_number}` in the body file's name.

Skip the report below. Name each filed, NOT filed and mis-filed finding in the
completion summary instead.

## Report on the PR

On GitLab, `Write` the report below and the "Review findings" section into the one
report file, post it as an MR note, and leave the MR description alone. As on
GitHub: if `Write` refuses, `Read` the file and write again, post only after the
write succeeds, and remove the file once the post succeeds.

```bash
glab api projects/:id/merge_requests/{pr_number}/notes -F body=@.claude/tmp/deferred-report-{pr_number}-c{cycle}.md
```

On GitHub:

- After filing, link the deferred issues on the PR in one comment, naming any
  finding that was NOT filed or mis-filed rather than omitting it. Those names
  are finding titles, so `Write` the comment (`{cycle}`: the last cycle run) to
  `.claude/tmp/deferred-report-{pr_number}-c{cycle}.md`:

  ```text
  Deferred review findings filed: #{A}, #{B}. Not filed: {titles or none}. Mis-filed: {#N or none}. Addressed on this PR: {count} blocking finding(s) across {cycles} review cycle(s).
  ```

  If `Write` refuses because an earlier run on this PR left the file, `Read` it
  and write again. Post only after the write succeeds:

  ```bash
  gh pr comment {pr_number} --body-file .claude/tmp/deferred-report-{pr_number}-c{cycle}.md
  ```

  Once that succeeds, remove the file:

  ```bash
  rm .claude/tmp/deferred-report-{pr_number}-c{cycle}.md
  ```

- Append a "Review findings" section to the PR body (mirrors the
  "Pre-review findings" convention), listing fixed-on-PR vs deferred-to-#. Name
  each finding by its dimension, file and line, **never by its title**: a title
  such as `never closes #12` in a PR body closes issue 12 on merge. Fetch the
  body to a file:

  ```bash
  gh pr view {pr_number} --json body --jq .body > .claude/tmp/pr-body-{pr_number}.md && command grep '[^[:space:]]' .claude/tmp/pr-body-{pr_number}.md
  ```

  Non-zero → the fetch failed or came back empty. **Do not run `gh pr edit`**: it
  would erase the PR body. Put the section in a PR comment file instead, posted
  like the report above. Zero → add the section with the `Edit` tool, and publish
  only after that edit succeeds:

  ```bash
  gh pr edit {pr_number} --body-file .claude/tmp/pr-body-{pr_number}.md
  ```

  Once that succeeds, remove the file:

  ```bash
  rm .claude/tmp/pr-body-{pr_number}.md
  ```

Nothing is silently dropped: every confirmed finding is either fixed on the PR,
filed as a linked issue, or named on the PR as not filed.
