# Ship Issue — L3–L4 Merge Step

Companion to `execute-protocol.md` (Option 1, step *Merge gate*). Load it at the
**L3–L4** dispatch, once the merge invariant is satisfied. It carries the merge
itself (head-pinned, #1291), the **rebase-retry loop** for a base that moved
under a green PR (#1277), and the worktree-aware prune (#653). It was split out
of `execute-protocol.md` to keep that file inside its prose budget; the
post-merge label/comment cleanup (steps a and b) stays there.

## Full run first (tiered CI, #1329)

A repo with CI-tiering settings (`ci-tiering.sh`) runs a **narrowed** CI selection on
each PR push and proves the PR with the **full** matrix once, here, before it
merges. Its required gate is red until the merge head has a passed full run,
so a narrowed-only head cannot merge, by a golem or a human. Before **every**
merge or `arm` below, on the exact head you will merge. `{base}` is the PR's target
(`base-branch.md`, `--pr`); a name holding a `'` is reported, never used:

```bash
<skill-base-dir>/../../scripts/ci-full-run.sh {pr} --head {head} --base 'origin/{base}'
```

Run `git fetch origin` first. The script reads `full_run_workflow` from the
base's settings itself (`ci.yml` when they do not set it), never from the PR's
copy, which could name a workflow that always passes (#1618). It works on the
head's own **`pull_request`** run, the only one the required check reads (a
dispatched run's gate is ignored, #1456). It reuses that run if it passed, joins
it if in flight and full, or re-runs all its jobs (any attempt after the first is
full), then waits on **that run's ID** (~12 min). A narrowed run still in flight is
cancelled first (#1860), so let any `ci-wait.sh` on this head finish before. Run it with `run_in_background`
and register it (`golem/background-work.md`). Read `result=` and `head=`:

| exit | Do |
| --- | --- |
| `0` | Merge (or `arm`) on its `head=`. |
| `1` | The full run failed: CI triage (`ci-monitor-protocol.md` § c), lock released. A narrowed run cannot see indirect dependencies, so this is a real finding. An automatic retry the base's config declares (`auto_retry_job`) was already waited for. |
| `4` | Head moved: `ci-wait.sh --expect-head` on the new head, then this step again. |
| `5` | The PR conflicts with its base: release the lock, then rebase and re-wait (`ci-monitor-protocol.md` § *Base conflict*), then this step again. |
| `6` | `result=no-run`: no run registered on the head, so nothing was checked. Re-invoke once; a second `6` is a dead-end. |
| `9` | Still running, or waiting for that retry, at its bound: re-invoke, which joins the same run. |
| `2` / `3` | Report it, never read it as green. |

No file means CI is not tiered: skip this section. But a
`ci-full-run-missing` refusal below always means run it, even if this checkout
has no file: `tiering=` names where it was found. If that is not the base, this
PR adds the file and `--base` always exits `3`: **STOP for a human** to confirm
the workflow name, then pass it as `--workflow` in place of `--base`.

## Merge, then prune

**Check the head first (#1603).** CI and the review ran concurrently, so confirm
both judged the commit you are about to merge. Fetch first: tiering is read from
the base too, and a stale ref can miss it.

```bash
git fetch origin
<skill-base-dir>/../../scripts/merge-ready.sh check --head {head} --base 'origin/{base}' \
  --ci-out {ci_out} --result {attempt_json} --verdict {verdict}
```

`{ci_out}` is the output file of the `ci-wait.sh` background task that passed on
`{head}`. On a tiered repo add a second `--ci-out` with `ci-full-run.sh`'s:
neither replaces the other, and leaving it out is refused as
`ci-full-run-missing` (#1618). `{attempt_json}`
and `{verdict}` come from the last review cycle (`ci-review-protocol.md` step g).
Merge only on exit `0`. On `ci-full-run-missing`, alone or beside
`human-merge-path`, do the full run above and check again. On `human-merge-path`
alone, stop: § *A path reserved for a human*. Otherwise go back to that step; a fix made after a failed
full run always lands there, because its head is unreviewed.

Then check that GitHub has the rules the repo expects (#1387). This never blocks:
repeat its stderr lines in the completion summary, and carry on whatever it prints.

```bash
<skill-base-dir>/../../scripts/merge-policy-drift.sh check --base 'origin/{base}'
```

Then ask how this repo merges (#1386):

```bash
<skill-base-dir>/../../scripts/delivery-policy.sh merge-method --base 'origin/{base}' --pr {pr}
```

`{flag}` below is its `flag=` value, `--squash` unless the repo's `merge.method` says
otherwise. It is empty on some GitLab projects: then leave it out. Any other exit than
`0` is a **dead-end**: report its message, which on `1` names the configured method and
what the forge allows. Never pick another method.

Last, may this merge close an issue (#1911)? Any exit but `0` stops the merge:
`closing-keywords.md` says what to do.

```bash
<skill-base-dir>/../../scripts/closing-keywords.sh check --base 'origin/{base}' --head {head} --pr {pr}
```

Merge the PR yourself with that flag, then do the cleanup inline.

**Decide `--delete-branch` on whether a worktree HOLDS the branch — not on
where this session is (#653).** `--delete-branch` makes `gh` prune the local
branch, and git refuses to delete a branch that any worktree has checked
out. That is a fact about **the branch**, not about the caller: merging from
the **primary checkout** while the golem worktree still exists fails exactly
the same way. Keying off session location misses that combination — and it
is now the *routine* one, since #640 made golem Phase D park the session in
the main checkout (`ExitWorktree keep`) **before** `worktree-rm.sh` prunes.

```bash
BRANCH="$(gh pr view "$PR_NUM" --json headRefName -q .headRefName)"

# Does ANY worktree hold this branch? (`--porcelain` prints one
# `branch refs/heads/<name>` line per worktree.) Match with `-F -x`, never a
# bare `-x`: `-x` anchors the whole line so `feature/issue-6` cannot match
# `feature/issue-65`, and `-F` makes the branch name a LITERAL. Git allows
# `.`, `[`, `*`, `^`, `$` in a branch name, all of which are regex
# metacharacters — an unescaped `fix/v1.2` would match `fix/v1X2` and could
# withhold `--delete-branch` on a branch no worktree actually holds.
wt_list="$(git worktree list --porcelain)"
# {head} is the LITERAL `head=` value ci-wait.sh printed with its pass verdict
# (#1291) — the one commit CI judged. Never a `$(…)`, never omitted.
if command grep -qFx "branch refs/heads/$BRANCH" <<<"$wt_list"; then
    gh pr merge "$PR_NUM" {flag} --match-head-commit {head}   # a worktree holds it: local prune would fail
else
    gh pr merge "$PR_NUM" {flag} --delete-branch --match-head-commit {head}
fi
```

**Pinning the head (#1291).** Without `--match-head-commit`, a commit pushed
between the CI verdict and the merge — a late CI-fix commit, a peer's push — would
merge without CI ever judging it. A pin refusal means **the head moved**: re-run
`ci-wait.sh` with `--expect-head` set to the new head, then the `merge-ready.sh`
check above for it. No reviewer has seen that commit, so expect
`review-other-head` and another review cycle; a CI pass alone never merges it.
Never drop the pin to get past the refusal. (GitLab: `glab mr merge {pr} {flag}
--sha {head}`.)

**Next, establish the PR's REAL state — before touching any branch.** Do
this whatever `gh pr merge` returned, because its exit code answers a
different question than "did the merge land":

```bash
PR_STATE="$(gh pr view "$PR_NUM" --json state -q .state)"
```

- **`MERGED`** — the merge landed. A non-zero exit here was a post-merge
  **cleanup** failure (e.g. the local checkout of the base in a worktree), NOT a
  merge refusal, so it is **not** a dead-end: proceed to the prune below and
  the cleanup steps.
- **Any other state** (`OPEN`, blank) — **classify the refusal before
  anything else** (§ *Rebase-retry on a moved base* below). Only `state=behind`
  — the base moved under a green PR — enters the retry loop. Every other
  refusal (branch protection needs a human approval the golem can't supply,
  merge is disabled, a real conflict, an unreadable answer) is a **dead-end**:
  log the error, leave the PR open + labeled, emit the dead-end summary, and
  STOP for a human. **Do NOT run the prune below** — deleting the source branch
  of an unmerged PR is destructive and hard to recover once `worktree-rm.sh`
  has torn the worktree down. Never loop-retry anything but a moved base.

**Then, on the `MERGED` path only, prune the remote and VERIFY it is gone
(#653 AC2 + AC3):**

```bash
<skill-base-dir>/../../scripts/prune-remote-branch.sh '{branch}'
```

`{branch}` is the literal `headRefName`. Keep the quotes: git allows `;`, `|` and
`$(…)` in a branch name. If the name contains a `'`, do not run this; report it.
The script deletes the branch and its
pre-push record (`refs/prepush/{branch}`, which `gh` does not know about, #1638),
re-reads the remote, and prints `branch=` and `record=`. It exits `0` even when a
delete is refused: the merge has landed, so report a `present` or `unknown`
verdict and carry on. Its pushes run the repo's pre-push hook and have no time
bound, so give the call a long timeout; if it is cut off, re-run it with
`run_in_background`, registered (`golem/background-work.md`). Then check the
local branch:

```bash
if [ -n "$(git branch --list "$BRANCH")" ]; then
    # Do not ASSERT the reason — check it. A surviving local branch is
    # benign only if a worktree actually holds it; after the
    # `--delete-branch` arm it is the #652 bug itself.
    wt_list="$(git worktree list --porcelain)"
    if command grep -qFx "branch refs/heads/$BRANCH" <<<"$wt_list"; then
        echo "NOTE: local branch $BRANCH still present — a worktree holds it; worktree-rm.sh deletes it at teardown" >&2
    else
        echo "WARNING: local branch $BRANCH still present and NO worktree holds it — the local prune silently failed" >&2
    fi
fi
```

**"Unconditional" means "not gated on `gh`'s exit code" — not "regardless of
whether the merge landed".** Those differ, and only the first is safe. Within
the `MERGED` path the prune must **never** be gated on RC: when `gh` fails
the local branch delete it **aborts the rest of its cleanup** — including the
remote delete — while still **exiting 0**. Observed on PR #652:
`state: MERGED`, `RC=0`, and `feature/issue-640` still on the remote
afterward. A caller trusting `RC` alone concludes the branch was pruned when
it was not — which is exactly why AC3 demands a **verify** rather than an
inference, and why the script reads the actual ref instead of an exit code.
The prune is idempotent: on the `--delete-branch` arm the branch is already
gone (`branch=absent`), but the record is not, so run it there too.

A **local** branch surviving is expected only when a worktree still holds it
(the AC1 arm above) — `worktree-rm.sh` deletes it during teardown. So the
check **re-tests that condition** rather than assuming it: after the
`--delete-branch` arm no worktree holds the branch, and a survivor there is
the #652 bug on the local side, not a benign leftover. Reporting it as a
reassuring NOTE in both cases would tell the operator the one thing that
hides the failure — a message must not assert a cause it did not verify.

> **Why the rest of this section is prose and not a tested script.** Only the
> remote prune is one. The rest runs as the agent's own live `gh`/`git` calls
> against a real PR, so there is nothing for `tests/` to invoke — unlike
> `bash-guard.sh`, whose logic is a script and is pinned by
> `validate-bash-guard-worktree.sh`. That is a real
> tradeoff, not an oversight: a future edit that reorders the prune before
> the state check, or drops the `-F` from the `grep`, would not fail any
> test. Per this repo's convention for logic that cannot be exercised
> in-session, the backstop is `docs/verification/` evidence from a live run
> plus PR review. Treat edits here with the care that implies.

## A path reserved for a human (#1387)

`human-merge-path` means the PR touches a file that `librarian.toml` on the base
lists in `review.human_merge_paths`, or that file itself. It holds at **every**
level, L4 included, and even if GitHub would accept your merge: a golem on the
operator's own account inherits the operator's bypass.

- Do not merge, arm or enqueue the PR by any route, and do not edit the list or
  split the PR to get past it. There is no flag for an approval.
- An earlier arm may still be on. Run `<skill-base-dir>/../../scripts/merge-queue.sh armed {pr}`:
  on anything but exit `0`, disarm as in step 5 below and run it again. If it is still
  not `state=unarmed`, tell the operator at once.
- Take the **L1–L2** branch of the merge gate (`execute-protocol.md`): leave the PR
  open with `status/pr-pending`. Give the operator the PR URL and the `path=` lines
  the check printed, and say that CI and the review are done.
- It is not a failure, so there is nothing to fix. Release the merge lock if you
  hold it.

## Rebase-retry on a moved base (#1277)

When `main` only takes up-to-date merges, every merge by one golem leaves every
other open PR **behind**. Without this loop that was a dead-end; in octarine
!832 it cost four manual rebase → push → full-CI cycles, each lost to a
different golem's merge. All mechanics live in one bundled script, run bare with
literal arguments — read its `key=value` lines (`worktree-safe-recipes.md`,
Pattern 1); `<skill-base-dir>` is this skill's invocation-header path.

1. **Classify.** Never retry on a guess:

   ```bash
   <skill-base-dir>/../../scripts/merge-queue.sh classify {pr}
   ```

   `state=merged` → the prune above. `state=behind` → continue here.
   `conflict`, `blocked`, `clean`, `unknown` → the dead-end above (a `clean`
   PR that still refused is a refusal we cannot name). Note `max_attempts=`.

1. **Ask whether the forge serializes for you:**

   ```bash
   <skill-base-dir>/../../scripts/merge-queue.sh native '{base}'
   ```

   On `native=github-merge-queue` or `native=gitlab-merge-train`, skip the lock
   and the local rebase — the queue rebases and tests each entry itself. Arm
   (step 5) with the current `head=`, wait (step 6), re-classify, and stop
   there. If that arm reads back `armed=false` on `github-merge-queue`, the forge
   did not enqueue the PR: run step 5's disarm check, then fall back to step 3
   (the lock path) rather than waiting on a queue the PR is not in. On
   `gitlab-merge-train` it is a dead-end: the MR may still be on the train, which
   no read here can see, and step 4 would push to it.

1. **Take the per-repo merge lock** (`native=none`; a failed probe also answers
   `none` — falling back to the lock is the safe direction):

   ```bash
   <skill-base-dir>/../../scripts/merge-queue.sh acquire {N}
   ```

   `lock=busy` → re-invoke the same command (each call waits up to
   `MERGE_QUEUE_WAIT`); the holder is running its final pipeline, so rebasing
   now would only burn CI on a base about to move. The lock lives under the
   **main checkout's** status dir, so every worktree of the repo shares it. Its
   owner pid is the nearest `claude` ancestor — the golem session, which lives
   for the whole attempt — never the short-lived `acquire` process (whose pid
   would be dead on return, letting the next golem steal the lock at once); with
   no such ancestor only `MERGE_QUEUE_LOCK_MAX_AGE` reaps it. Pass
   `--owner-pid {pid}` only for a pid that outlives this attempt.

1. **Check that nothing armed the PR, then rebase locally and push with a
   lease.** An earlier session or a human may have armed it. Run `rebase` only
   after `armed` exits `0`; otherwise disarm first (step 5), or on a second exit
   `3` release and dead-end:

   ```bash
   <skill-base-dir>/../../scripts/merge-queue.sh armed {pr} &&
     <skill-base-dir>/../../scripts/merge-queue.sh rebase '{base}'
   ```

   The push runs the pre-push suite — run this with `run_in_background` and
   register it (`golem/background-work.md`). It is a **local** rebase:
   `commit.gpgsign` re-signs and no server-side rebase is ever requested
   (`gh pr update-branch` / `glab mr rebase` strip signatures). Read `result=`:

   | `result=` | Next |
   | --------- | ---- |
   | `rebased` | step 6 with `head=` |
   | `up-to-date` | step 6 with `head=` (the forge's view was stale) |
   | `conflict` | release, dead-end — a real conflict is a human's call |
   | `empty-after-rebase`, `empty-branch` | release, dead-end — every commit is already upstream |
   | `push-refused` | release, dead-end — someone else pushed to this branch |
   | `signature-lost` | release, dead-end — nothing was pushed; fix signing |
   | `dirty`, `fetch-failed`, `signature-unreadable` | release, dead-end with the message |

1. **Arm on a native queue only, never on the lock path (#1603).** An armed PR
   is merged by the forge, which cannot run `merge-ready.sh`, and it stays armed
   when a later CI fix is pushed, so a commit no reviewer saw could land. On the
   lock path skip to step 6; step 7's pinned merge lands the PR. A native queue
   can only be entered this way, so arm there on a `{head}` whose
   `merge-ready.sh` check (§ *Merge, then prune*) exited `0`:

   ```bash
   <skill-base-dir>/../../scripts/merge-queue.sh arm {pr} --head {head} --base 'origin/{base}'
   ```

   The script reads the armed state back (GitHub `autoMergeRequest` /
   merge-queue membership, GitLab `merge_when_pipeline_succeeds`) and re-arms
   once on a false read, because a re-arm right after a push was observed to
   no-op silently. `read_back=human-merge-path` means this call armed nothing:
   § *A path reserved for a human*, and `read_back=closing-keywords` the same:
   `closing-keywords.md`. A failure with no `armed=` line means it could not
   tell: disarm as below, then dead-end with its message.

   **Once `arm` has run, whatever it printed** (`armed=false` can be a failed
   read-back), before pushing anything run
   `gh pr merge {pr} --disable-auto` (GitLab: cancel auto-merge on the MR), then:

   ```bash
   <skill-base-dir>/../../scripts/merge-queue.sh armed {pr}
   ```

   Push only on exit `0` (`state=unarmed`). `state=merged` → the prune above.
   Anything else, `queued` included, means the forge may still merge it: do not
   push, dead-end. The read cannot see GitLab merge-train membership, so on
   `native=gitlab-merge-train` a needed push is always a dead-end.

1. **Re-check, then wait on the new head.** Re-run the cheap base-dependent
   gates (`pre-review-gates.sh`). Re-run the adversarial review — the
   **Workflow tool** with `ship-issue/workflow.js`, as another trip of
   `ci-review-protocol.md`'s loop — **only on `overlap=yes`**: the base advance
   touched a file this PR changes, so the reviewed diff may mean something
   new; on `overlap=no` the prior clean verdict stands. Then `ci-wait.sh {pr} --level {L} --expect-head {head}`
   (with `--ignore-check` on a tiered repo, `ci-monitor-protocol.md`). On
   GitLab the same command waits on the MR's pipelines, pinned to `{head}`
   (#1450); tiering is GitHub-only, so add no `--ignore-check` there (exit 2).

1. **Land and loop.** On a CI pass read `PR_STATE` again. Not yet `MERGED` →
   the pinned merge above with the new `head=`, after its full run (tiered repo),
   its `closing-keywords.sh` check, and its `merge-ready.sh` check with
   `--rebased 'origin/{base}'` added. That accepts the
   pre-rebase review only while the branch's own diff is unchanged. `MERGED` →
   release, then the prune. Still `behind` (another golem's merge won after the
   pipeline started) → release and go again from step 1, up to `max_attempts`.
   A CI failure is the ordinary CI path (`ci-monitor-protocol.md`), lock released.

1. **Always release** on every exit — merged, dead-end, or cap reached:

   ```bash
   <skill-base-dir>/../../scripts/merge-queue.sh release {N}
   ```

   Hitting the cap is a **dead-end** carrying the attempt history (each
   attempt's `base_head=`, how far `main` moved, which step lost the race).
   The live behaviour against a real forge is tracked in
   `docs/verification/merge-queue-e2e-1277.md`.
