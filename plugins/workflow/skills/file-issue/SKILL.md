---
description: Structured GitHub/GitLab issue creation with auto-labeling and scope enforcement. Use when filing new issues, enriching existing issues, or preparing issues for agentic workflows like /workflow:next-issue.
---

# File Issue

**Companion files**: See `templates.md` for issue body templates — load when
creating or updating issues. See `label-guide.md` for the full label taxonomy
and component convention — load when assigning labels.

## Modes

- **Create** (default): `/workflow:file-issue` or `/workflow:file-issue "short description"`
- **Update**: `/workflow:file-issue update 123` — enrich existing issue with labels,
  structured sections, and scope check

## Platform Detection

Detect from `git remote get-url origin` (no origin: the first `git remote -v` line):

| Pattern in remote URL     | Platform | CLI    |
| ------------------------- | -------- | ------ |
| `github.com` or `ghe.`    | GitHub   | `gh`   |
| `gitlab.com` or `gitlab.` | GitLab   | `glab` |

## Create Workflow

### Step 1 — Gather Context

- If user provided a description, use it as seed
- If on a branch with uncommitted changes, offer to infer from the diff
- Ask the user for:
  - **Type**: bug, feature, refactor, docs, test, chore, operations, compliance
  - **Brief description**: what needs to change and why
  - **Severity**: critical, high, medium, low (default: medium)
  - **Affected files/areas**: specific paths or module names (if known)

### Step 2 — Auto-Label

Apply labels using the rules in `label-guide.md`. A label may hold only letters,
digits and `_./:-`, because a path or an existing issue body can suggest one that
would run as shell. If one has any other character, run no command with it: ask the
user for another label. This covers the Update workflow too.

- **`type/*`**: From user's type answer
- **`severity/*`**: From user's severity answer
- **`effort/*`**: Estimate from Step 3 scope check (user can override)
- **`component/*`**: Derive from affected file paths. Create label if it
  does not exist:
  - GitHub: `gh label create "component/<name>" --color 1D76DB --force`
  - GitLab: `glab label create "component/<name>" --color '#1D76DB'`

### Step 3 — Scope Check

Count distinct files and directories from affected files:

| Files | Directories | Effort    |
| ----- | ----------- | --------- |
| 1     | 1           | `trivial` |
| 2-3   | 1           | `small`   |
| 4-8   | 2-3         | `medium`  |
| 9+    | 4+          | `large`   |

If `effort/large`: warn the user and offer to split into smaller issues.
This is advisory — the user can proceed with a large issue.

### Step 4 — Format and Create

1. Build the issue body from `templates.md` (base template + type-specific
   sections)

1. Put the title and body in files (see § Title and Body Files)

1. Create the issue with all labels applied. Each label must already exist.

   GitHub. `gh` fills in `{owner}/{repo}` itself, so leave that as it is, but it
   posts to github.com unless told otherwise: `{host}` is the host in the URL
   `gh repo view --json url` prints.

   ```bash
   gh api repos/{owner}/{repo}/issues --hostname {host} \
     -F title=@{dir}/title.txt -F body=@{dir}/body.md \
     -f 'labels[]=type/{type}' -f 'labels[]=severity/{sev}' \
     -f 'labels[]=effort/{eff}' -f 'labels[]=component/{comp}' \
     --jq '.html_url, .labels[].name'
   ```

   GitLab (`:id` is also filled in for you; the URL is `web_url` in the output):

   ```bash
   glab api projects/:id/issues -F title=@{dir}/title.txt -F description=@{dir}/body.md \
     -F labels='type/{type},severity/{sev},effort/{eff},component/{comp}'
   ```

1. Compare the labels in the output with the ones you sent. The API can create or drop
   an unknown label without an error, so tell the user about any difference

1. Remove the files, then show the issue URL to the user

## Title and Body Files

**Never put a title or body in a command, even in quotes or a HEREDOC.** The text
often comes from code, logs or review findings, and a backtick, `$(...)` or quote
in it can run as shell. `gh issue create` and `glab issue create` take the title
only as an argument, so use the `api` commands here instead.

1. Make a new directory for this issue. The command prints its path, which is
   `{dir}` in every command here:

   ```bash
   mkdir -p .claude/tmp && mktemp -d .claude/tmp/issue-text.XXXXXX
   ```

   `Write` needs an absolute path, so put the current directory in front of `{dir}` there.

1. With the `Write` tool, write `*` to `{dir}/.gitignore` first, which keeps git from
   picking the files up. Then write the title to `{dir}/title.txt` (one line, no
   newline at the end) and the body to `{dir}/body.md`. If a write fails, stop and report it.

   **On GitLab, put `>` and a space before every body line that starts with `/`**, in an update too.
   GitLab runs such a line (`/close`, `/merge`) as a quick action, with your rights.

1. After the issue is created or updated, remove what you wrote. A subagent skips
   this, because it may not run `rm` in the working tree:

   ```bash
   rm -f {dir}/title.txt {dir}/body.md {dir}/.gitignore && rmdir {dir}
   ```

If the create command fails, keep the files and check the tracker before you
retry: the issue may exist already.

## Update Workflow

### Step 1 — Fetch Existing Issue

- GitHub: `gh issue view {N} --json title,body,labels`
- GitLab: `glab issue view {N}`

### Step 2 — Enrich

- Identify missing label namespaces (type, severity, effort, component)
- Ask user for any missing required labels (type, severity)
- Auto-detect effort and component from the issue body, then check every label as in
  Create Step 2
- Reformat body into the structured template if not already formatted —
  preserve existing content as the "Context" section

### Step 3 — Apply

Add the `.gitignore`, then write the new body to `{dir}/body.md` (see § Title and Body Files), then:

- GitHub: `gh issue edit {N} --add-label "{labels}" --body-file {dir}/body.md`
- GitLab: `glab issue update {N} --label "{labels}"`, then
  `glab api -X PUT projects/:id/issues/{N} -F description=@{dir}/body.md`

Remove the files and show what changed (labels added, sections restructured)

## When to Use

- Filing a new issue for work you have identified
- Enriching poorly-labeled issues before running `/workflow:next-issue`
- Preparing issues for multi-agent orchestration (need component labels)
- Converting informal notes or Slack threads into structured issues

## When NOT to Use

- Bulk issue creation from audit findings (use `/review-audit:codebase-audit`)
- Closing or shipping issues (use `/workflow:ship-issue`)
- Triaging existing issues without changes (just read with `gh issue view`)
