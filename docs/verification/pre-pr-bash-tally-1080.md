# Pre-PR Bash output by shape (#1080)

**Status: OPEN.** The before column is measured. The after column needs golems that
ran the new docs, and is owned by
[#1795](https://github.com/joshjhall/librarian/issues/1795).

Figures are percentages, per-worktree averages and ratios, because this repo is
public.

## What was measured

```bash
plugins/workflow/scripts/token-attribute.sh bash-shape
```

Bash output that landed in the main session before the worktree's first
`gh pr create`, over all of that worktree's sessions. n = 5 worktrees (15
sessions), all on 2026-12-27, all `claude-opus-5-6`. Token figures are chars/4.

| shape | before: share | before: tokens per worktree | after |
| --- | ---: | ---: | --- |
| skill docs | 39.7% | 66,465 | |
| file reads | 28.3% | 47,337 | |
| mixed | 19.0% | 31,890 | |
| captured output | 5.2% | 8,661 | |
| search | 3.1% | 5,137 | |
| git diff | 2.1% | 3,466 | |
| gh | 1.8% | 3,011 | |
| other | 0.5% | 841 | |
| tests and lint | 0.2% | 408 | |
| scans | 0.2% | 306 | |

`mixed` is a call that printed two different kinds of output. The transcript does
not say which part printed what, so every other share is a lower bound.

The classifier was tightened during review. A re-run on the same worktrees moved one
call from `mixed` to captured output, and the table has the re-run's figures.

## What it changed

The issue expected test runs, diffs and scans. Together they are 2.5%, plus
whatever part of `mixed` and captured output is theirs. The largest shape is the
pipeline's own instructions, and those cannot be delegated: the session has to
follow the text.

## Fix chosen per shape

The break-even for a spawn is ~24,650 tokens (`delegating-investigation` § *The
break-even*). A shape above it per worktree is not automatically worth
delegating: the test applies to one question, not to a day's reads added up.

| shape | above it per worktree? | fix | why |
| --- | --- | --- | --- |
| skill docs | yes | narrow the docs each run loads | a summary loses the rules the session must follow |
| file reads | yes | narrow the range; delegate only an unlocated search | most reads name their file, and editing needs the exact text |
| mixed | yes | none of its own | it is the shapes above, batched |
| the rest | no | capture, then read the verdict | a capture costs nothing, so a spawn cannot beat it |

## Replay: what the doc split would have saved

Not an observed saving. It counts the lines this change moved out of
`state-format.md` and `worktree-safe-recipes.md` that these same worktrees had
loaded before their PR.

| | moved text, share of all pre-PR Bash | share of skill-doc output |
| --- | ---: | ---: |
| all five | 3.0% | 7.7% |
| lowest worktree | 1.9% | 6.5% |
| highest worktree | 8.1% | 10.7% |

That is about 5,100 tokens per worktree. It is an upper bound: a run that picks its
own issue, suggests a `/clear`, or edits a recipe still loads the moved file. The
replay cannot show any effect of the new guidance on file reads.

## Confounds for the after window

- One worktree (#1314) was editing `adversarial-review-step.md`, so part of its
  skill-doc reading was its subject, not its instructions.
- The figure grows with the number of sessions, since a resumed session loads the
  docs again. Report sessions per worktree beside it.
- `--since` must follow the installed plugin's update, not the merge. A golem reads
  its docs from the installed copy.
