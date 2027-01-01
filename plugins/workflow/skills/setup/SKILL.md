---
description: Guided librarian setup for a host and repo. Detects the forge, branch rules and merge methods, recommends settings with reasons, and writes librarian.toml after showing the diff. Use when setting up librarian in a repo or on a new host, or when reviewing or changing its configuration later. Never changes forge settings.
---

# Setup

`/workflow:setup` helps the user choose how librarian works on this host and in this
repo, and records the choices in two `librarian.toml` files. It can be run again at any
time.

`scripts/librarian-setup.sh` does the detecting, recommending and writing. You hold the
conversation. Take each recommendation and its reason from the script, and don't add
your own.

**Limits:**

- Never edit `librarian.toml` yourself. Only `apply` writes it.
- Never change a setting on the forge, even if asked during setup. Print the command
  and let the user run it.
- Every question here is for the user, at every autonomy level. Wait for the answer, and
  never take a recommendation on their behalf.

Run each command bare, from inside the repo, and read what it prints. Below, `SETUP` is
`<skill-base-dir>/../../scripts/librarian-setup.sh`, with this skill's own directory
filled in.

## 1. Detect

```bash
SETUP detect
```

It prints JSON. Tell the user briefly what was found: the forge, the default branch, the
base branch that PRs merge into with its rules, the allowed merge methods, and every
entry of `notes`. A fact with `unknown`
could not be read, so give its cause and don't guess the value. If `files` has any
`values`, show them too: they are all the current settings, including those that no
question is about.

| Exit | Do |
| --- | --- |
| 3 | Python 3.11+ is missing. Show the message and stop |
| 4 | A `librarian.toml` is unusable, or the repo belongs to another user. Show the message and stop. The user decides the fix, above all whether to trust the repo's owner |

## 2. Ask

Ask about each entry of `questions` with `AskUserQuestion`, up to four at a time, in
order. Show for each:

- the question, the `meaning` of each option, and `current`. If `current` is null, say
  that the key is unset, and give `default` if there is one;
- `recommended`, marked as the recommendation, with its `reason`. If it is null, say
  that there is no recommendation, and why;
- a choice to keep things as they are. Declining is always allowed.

`AskUserQuestion` takes at most four options, and adds a free-text one itself. If the
keep choice does not fit, as for `golem.level`, say in the question that typing `keep`
there leaves things as they are. If the values alone are more than four, ask in plain
text. Never drop one.

For `review.human_merge_paths`, also show `facts.ci_scripts`: scripts that the CI files
name. None is recommended, because most only run a check. Ask which of them decide
whether a PR may merge, and add each with a leading `/`. If the fact is unknown, give its
cause, and ask the user which scripts decide that.

If `multiple` is true, several values may be chosen, and the user may add their own.

**Run `detect` again** with a `--set` for every answer so far, before you ask about the
keys that depend on it:

- after a new `branch.base_ref`, before `merge.method` and the later keys: the rules and
  merge methods are those of that branch;
- after `identity.golem`, before `review.human_merge_paths` and `review.expected_rules`.

Turn the answers into flags:

| Answer | Flag |
| --- | --- |
| A new value | `--set 'KEY=VALUE'` |
| Several values | `--set 'KEY=["a", "b"]'` |
| Back to the default | `--unset KEY` |
| Keep as it is, or declined | none |

Values and check names can come from the repo's own files. Inside the single quotes,
write each `'` of a value as `'\''`, so that the shell never runs part of it.

Other keys exist for timeouts, caches, event sinks and CI. Don't ask about them. Tell the
user that `docs/librarian-config.md` lists them, and pass any they want as flags too.

`events.sinks` is the exception: `--set` refuses it, because a sink's URL can hold a token
and other users can see a command line. Ask the user to edit the system-level file by hand,
and not to paste the URL into the chat. `--unset events.sinks` works.

## 3. Show the diff, then write

```bash
SETUP plan --set 'golem.level=3' --set 'merge.method=squash'
```

- `changes=0`: both files already say this. Tell the user and go to step 4.
- Otherwise show the whole diff and any `note:` line, and ask whether to write it. The
  diff shows only the scheme and host of a URL, and `(hidden)` for the rest of a comment
  that may hold one. On a new host or repo a file is created even with no answers in it.

After a yes, run `apply` with the same flags and the digest that `plan` printed:

```bash
SETUP apply --set 'golem.level=3' --set 'merge.method=squash' --digest DIGEST
```

Exit 1 means that a file or an answer changed since `plan`. Nothing was written: run
`plan` again and show the new diff.

If the repo's file was written, tell the user to commit it and merge it. The rules about
merging and delivery are read from the base branch, so until then they have no effect.

## 4. Plugin access (separate, opt-in)

Golems read librarian's files from outside their worktree, and stop at a prompt unless
the settings allow it. `facts.plugin_access.value.status` says where this stands:

- `covered` or `declined`: say so and go on. To be asked again after a decline, the user
  can run `golem-launch.sh plugin-dir undecline`.
- `missing`: ask, as its own question. Say that the entry also covers edits in that
  directory, not only reads. Offer:
  - **on this host**: merge `add_global` into `~/.claude/settings.json`;
  - **in this repo only**: merge `add_project` into `.claude/settings.local.json` of the
    main checkout;
  - **decline and remember**: run
    `<skill-base-dir>/../../scripts/golem-launch.sh plugin-dir decline`.
- `unverifiable`, or the fact is unknown: show the cause. It is not a pass.

Make the settings edit yourself after a yes. Add the directory to the
`permissions.additionalDirectories` array, and keep everything else in the file.

## 5. Forge commands (printed only)

```bash
SETUP forge-commands
```

It compares GitHub's rulesets with `review.expected_rules` and `commit.default_branch`,
and prints commands for what is missing. On GitLab it only checks that the base branch
is protected. Show them with their comments and say that
running them is the user's choice. **Don't run them**, except the read-only one that
lists check names. If the user picks a name from that list, run `forge-commands` again
with `--check 'NAME'`, quoted as in step 2.

Exit 3 means that the forge did not answer, so say that the rules are unknown.

## Finish

Summarize which files were written, what was declined, and what is left for the user:
merging the repo's file, a `.gitignore` line from `notes`, and any forge command.
