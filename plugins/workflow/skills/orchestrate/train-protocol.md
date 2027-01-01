# Orchestrate — Phase T: Integration Train

Companion to `orchestrate/pool-train-protocol.md`, split out of it in #973 when
that file passed its prose budget. It carries **Phase T** in full: landing a
batch of green, approved PRs end-to-end (merge → rebase the next → merge) under
one up-front authorization, with CI re-run cost bounded.

The seam is the pool/train boundary the protocol already names: **the pool feeds
work in, the train lands it.** They run at different times, are invoked by
different commands (`pool`/`tracks` vs `train`), and share only the set of PRs
that have gone green.

Sequencing and CI-subset policy live in `merge-protocol.md` § *Integration Train
— Sequencing & CI-Subset Policy*; this file is the step-by-step.

## Phase T — Integration Train

Land a **batch** of already-green, already-approved PRs end-to-end —
merge → rebase the next → merge — with **one up-front authorization** instead of
one human gate per merge/rebase/push, and with CI re-run cost bounded. This is
the automation of the merge→rebase→merge chain the human used to drive by hand
(see `merge-protocol.md` § *Integration Train — Sequencing & CI-Subset Policy*).

The train is **not** a new merge mechanism — it is **sequencing + batch
authorization** layered over the existing pieces: the order is computed by
`workflow.js` (`mode: 'train'`), each rebase is the existing Phase R
(`poll+rebase`), and every outward action still flows through the live session's
`ask` gates. The orchestrator still never merges a golem branch into its own.

1. **Assemble the batch.** Run Phase M and take the PRs that are merge-ready
   (`ci: passing`, `review: approved`/`none`, `blocking: false`) — or the
   explicit `<N…>` list. A PR that is not green + review-clean is **excluded**
   from the train (the train lands approved work; it does not wait on red CI or
   open review). Report the excluded PRs so the human sees what is held back.

   Leave out every PR that a human must merge (#1387). After `git fetch origin`,
   ask for each one, with its full head SHA. `{base}`, in this file, is that PR's own target
   (`ship-issue/base-branch.md`, `--pr`); a name holding a `'` is reported, never used:

   ```bash
   ${CLAUDE_PLUGIN_ROOT}/scripts/merge-policy.sh check --head {head} --base 'origin/{base}'
   ```

   Only exit `0` may join the batch. Exit `1` lists the paths that
   `review.human_merge_paths` reserves: report the PR with them. The batch approval
   below never covers it. Any other exit means unknown: leave the PR out and report
   the message.

   Then check once per base that GitHub has the rules the repo expects. This never
   blocks: repeat its stderr lines in the train report.

   ```bash
   ${CLAUDE_PLUGIN_ROOT}/scripts/merge-policy-drift.sh check --base 'origin/{base}'
   ```

1. **One up-front batch approval.** Authorize "**land this batch**" **once** via
   `AskUserQuestion` (skipped when autonomous — see below). This single consent
   replaces the per-step merge/rebase/push prompts. It does **not** dissolve the
   safety boundary: the outward-action `ask` rules on `git push` /
   `gh pr merge` / `gh pr create` remain in force for every individual action —
   the operator simply grants the batch once rather than N times.

1. **Compute the merge order.** Gather each PR's changed-file list
   (`gh pr view <N> --json files`), stage the harness
   (`${CLAUDE_PLUGIN_ROOT}/scripts/harness-stage.sh stage orchestrate`, #973)
   and invoke the Workflow tool on its `path=` with:

   ```text
   args: {
     prs:  [{ number, branch, issue, golem, files: [<changed paths>] }, …],
     base: "{base}",   // the PRs' own target, as above; one call per target
     mode: "train"
   }
   ```

   **Bound this invocation in wall-time (#224)** — `train` spends a read-only
   subagent per PR that arrived without a `files` list; invoke it as a background
   task with the caller-side timeout. A timed-out train run is **partial** —
   re-run it to recompute the order rather than landing a batch from an
   incomplete graph. See `mode-protocol.md` § *Bounding a Workflow invocation in
   wall-time*. (Passing each PR's `files` up front avoids the fetch agents.)

   The harness returns `train` = `{ independents, chains, waves, order, unresolved }`
   computed purely from pairwise file-overlap (no merge, no push, no rebase):

   - **`independents`** — PRs that share no changed file with any other; land in
     any order, **no rebase between them**.
   - **`chains`** — overlap components (≥2 PRs touching a common file), each
     ordered; land **in sequence**, rebasing each onto the prior merge.
   - **`waves`** — wave 0 = all independents + every chain head (mergeable
     immediately, in parallel); wave *k* = the *k*-th link of each chain (only
     mergeable after the (*k*−1)-th merges).
   - **`unresolved`** — `[{ pr, reason }]`: PRs whose changed-file set could
     **not** be fetched this run (`reason` ∈ `budget-skipped` / `tainted-ref` /
     `fetch-failed`). These are **fail-closed** (#272): excluded from the overlap
     graph entirely, so they never appear in `independents`/`chains`/`waves`/
     `order`. An unknown file set means unknown overlap — treating it as
     no-overlap (wave 0) would merge it out of order ahead of a chain it might
     collide with. **Do not merge these in wave 0.** Re-fetch each PR's files
     (`gh pr view <N> --json files`) and re-run train to place it, or land them
     **last and one at a time** after every wave, re-polling for CI/behind-base
     between each. When `budget_exhausted` is also true, the budget floor was
     hit mid-fetch — prefer re-running train (with a fresh budget or the files
     supplied) over trusting a partial order.

1. **Ownership.** Train only golems you own: per PR, before the first merge, run
   `${CLAUDE_PLUGIN_ROOT}/scripts/golem-owner.sh require {N} --action train-merge`;
   any non-zero exit, or a guard that cannot run, drops that PR (`ownership-protocol.md`).

1. **Drive the loop** (loop-until-dry, resumable):

   1. **Merge wave 0** — every independent + each chain head. Each
      goes through § *The merge gate* below. Independents need no rebase, so
      their CI and review normally already cover the head.

   1. **For each chain, advance one link:** after the chain's current head
      merges, the next link is now behind base → run **Phase R**
      (`mode: "poll+rebase"`, scoped to that PR) to rebase it onto the new base.
      Post-#601 union handling resolves complementary same-region edits without
      escalation; only genuinely contradictory conflicts surface to the human.

   1. **Push** the rebased branch (the harness never pushes), chained on the
      check that the forge will not merge it by itself:

      ```bash
      ${CLAUDE_PLUGIN_ROOT}/scripts/merge-queue.sh armed {pr} &&
        git push --force-with-lease origin <branch>
      ```

      A non-zero `armed` means do not push: `ship-issue/ci-monitor-protocol.md`
      § *Check before every push* says what each exit needs. Then run § *The
      merge gate* on the new head, with `--rebased 'origin/{base}'`.

   1. **Repeat** until every PR in every wave is merged or dropped. Re-poll between waves to confirm CI
      stayed green and pick up any newly-behind PR.

   1. **Land `unresolved` PRs last.** After the waves are done, handle
      `train.unresolved` (if non-empty) **one at a time**: re-fetch the PR's
      files (`gh pr view <N> --json files`) and re-run train to sequence it
      against `main` as it now stands, or, once it is
      behind-base-clean against the post-train base, land it through
      § *The merge gate*. Never fold an `unresolved` PR into wave 0 — its overlap
      is unknown, so it must land after the sequenced batch, not in parallel
      with it.

1. **Bound CI cost.** A force-push after a rebase replays CI. The repo's own CI
   may run less than the full matrix (path filters, tiering), but the train
   never waives a check itself (`merge-protocol.md` § *CI-subset policy*). Run
   the CI waits of a wave at the same time, except for PRs that had to be rebased
   because they were `behind`: those go one at a time (§ *The merge gate*).

   Merging is the level-aware routine gate (auto at L3–L4 after green CI + clean
   review; human-authorized at L1–L2 — see `orchestrate/autonomy-levels.md`).
   The train's single batch approval authorizes the *sequence*; it does **not**
   override the per-PR merge invariant.

1. **Honor stop/drain.** Between iterations, check the pool stop/drain signal —
   `pool.json` `queue` (Phase P). If it is `draining` (or `paused`), finish
   the in-flight merge/rebase, then halt the train cleanly (leaving remaining PRs
   open and labeled) rather than starting the next wave. When `pool.json` is
   absent (the pool was never engaged), there is no drain signal and the train
   runs every wave to completion — the check defaults to "keep going."

1. **Report** the train result: merged PRs (with order/wave), rebases
   auto-resolved (with strategy), and any escalations surfaced **verbatim** for
   the human. Never merge a golem branch into the orchestrator branch.

## The merge gate

Run this before **every** train merge: wave 0, each chain link, each `unresolved`
PR. The batch was assembled from a poll, which cannot say whether the review
covered the commit you are about to merge (#1616). Run the scripts from the main
checkout, and stop at the first step that does not pass.

**Dropping a PR drops the rest of its chain:** later links were sequenced on top
of it. Leave them open, and report each with the reason.

1. **Pin the head.** `gh pr view {pr} --json headRefOid -q .headRefOid`. Use the
   literal SHA as `{head}` in every step below. If it changes, start over.

1. **Find the review.** `{N}` is the issue number, not the PR:

   ```bash
   ${CLAUDE_PLUGIN_ROOT}/scripts/review-scratch.sh evidence --issue {N}
   ```

   It prints the last cycle's `result=` and `verdict=`. The files belong to the
   golem and last until `worktree-rm.sh`, so do not tear a golem down before its
   PR merges. Exit `1` means there is no finished review to read here: go to
   *A PR that needs a new review*.

1. **Wait for CI yourself**, in the background. Do not look for the golem's copy.
   Its output file is `{ci_out}`:

   ```bash
   ${CLAUDE_PLUGIN_ROOT}/scripts/ci-wait.sh {pr} --level {L} --expect-head {head}
   ```

   If `${CLAUDE_PLUGIN_ROOT}/scripts/ci-tiering.sh --ref 'origin/{base}'` prints
   settings (`git fetch origin` first), add `--ignore-check` with the value of its
   first `merge_gate_check:` line here, in single quotes in place of any around it, and
   with a `'` in it written as `'\''`. A non-zero
   exit is unknown, not untiered: drop the PR with its message.
   A copy only in the PR never earns that flag (#1618). If they are there, in `{head}`
   or in this checkout, then run `ci-full-run.sh` (`ship-issue/merge-step.md` § *Full run first*) and
   pass its output as a second `--ci-out`.

   **Only a pass or a failed check goes on to the next step.** On anything else,
   read the PR's head again first, and start over if it moved. If it did not:
   exit `8` of `ci-wait.sh` (L1–L2) asks the human whether to extend, as
   `ship-issue/ci-monitor-protocol.md` says. Exit `9` of either script means CI
   is still running, which is not a failure: hold the PR, land the others, and
   wait again on the next re-poll. If nothing else is left to land, report it as
   still pending. Exit `5` of either script means the PR conflicts with its base
   and no CI will run: rebase it (Phase R), then start over on the new head. Exit `6`
   of `ci-full-run.sh` means no run has registered yet: re-invoke it once. A second
   `6`, or any other exit, drops the PR with its message.

1. **Check both on that head.** Read the review again first: the golem may have
   started another cycle during the CI wait. Use only what this second read
   prints, and treat its exit `1` as in step 2:

   ```bash
   ${CLAUDE_PLUGIN_ROOT}/scripts/review-scratch.sh evidence --issue {N}
   ${CLAUDE_PLUGIN_ROOT}/scripts/merge-ready.sh check --head {head} --base 'origin/{base}' \
     --ci-out {ci_out} --result {result} --verdict {verdict}
   ```

   Run `git fetch origin` first, since an unread head is exit `3`. After a Phase
   R rebase add `--rebased 'origin/{base}'`. Merge only on exit `0`. On exit `1`,
   `review-*` reasons go to *A PR that needs a new review*;
   `human-merge-path` drops the PR for a human to merge, with the paths printed;
   `ci-full-run-missing` alone means do that full run and check again; any other
   `ci-*` reason drops the PR. Exit `2` or `3` is never a pass: drop the PR and
   report the message.

1. **Merge that head**, with the `flag=` that the second command prints as `{flag}`. If
   either script does not exit `0`, drop the PR and report its output:

   ```bash
   ${CLAUDE_PLUGIN_ROOT}/scripts/closing-keywords.sh check --base 'origin/{base}' --head {head} --pr {pr}
   ${CLAUDE_PLUGIN_ROOT}/scripts/delivery-policy.sh merge-method --base 'origin/{base}' --pr {pr}
   gh pr merge {pr} {flag} --match-head-commit {head}
   ```

   Then read the PR's state and prune the branch as `ship-issue/merge-step.md`
   § *Merge, then prune* does. The golem's worktree holds the branch, so leave
   out `--delete-branch`. For a batch (`tracks.sh batch-scope {N}`), then do
   `next-issue/batch-scope.md` § *After the merge*. If the first script printed
   `policy=forbid`, or `{base}` is not the forge's default branch, the issue stays
   open: `ship-issue/closing-keywords.md` § *After a
   merge that leaves the issue open*. If the pin is refused, the head moved: start over. If
   the base moved (`merge-queue.sh classify {pr}` says `behind`), run Phase R on
   it, push with the `armed`-chained command in § *Drive the loop* (Phase R never
   pushes), and start over with `--rebased 'origin/{base}'`. Take such PRs **one at
   a time**, and land each before you rebase the next: every merge puts the
   others `behind` again. Drop a PR that is still `behind` after the
   `max_attempts=` rebases that `classify` prints.

   **Never enable auto-merge here.** The forge would do the merge, and it cannot
   run this check. The one exception is a native merge queue, which accepts
   nothing else: if `merge-queue.sh native '{base}'` prints
   `native=github-merge-queue` or `native=gitlab-merge-train`, run
   `merge-queue.sh arm {pr} --head {head} --base 'origin/{base}'` instead, only after `ready=true`,
   and wait for `MERGED` before you advance that chain. If it
   exits non-zero, whatever `armed=` says, or the queue ejects the PR, disarm it
   (`ship-issue/merge-step.md` step 5, *Once `arm` has run*) and drop it. On
   `read_back=human-merge-path` or `closing-keywords`, report the PR for a human with the
   lines printed.

### A PR that needs a new review

Links of a chain share a changed file, so after a rebase `--rebased` usually
answers `review-other-head`: the file under the reviewed change moved. A PR that
was never rebased lands here too, when its review is missing or not clean. You
cannot run the review yourself, because reviewers read the session's
own working tree and yours is the main checkout. Ask the golem that owns it.
**If it is still working, wait first:** it may be running that review already, and
a message would restart it. Hold the PR, run the gate again once the golem is idle,
and send this only if the gate still asks for a review:

```bash
${CLAUDE_PLUGIN_ROOT}/scripts/golem-mode-check.sh verify-text {N} "MERGE TRAIN REQUEST: PR {pr} needs a new review of its head {head}. If your worktree is not at that commit, stop and say so. Otherwise run the PR review loop in ci-review-protocol.md again from attempt 1 (review-scratch.sh init), full scope, and fix what it finds. Do not merge: the train merges it."
```

Keep that label: no human wrote this message, so it must not claim to be an
operator directive.

**Send it once, and again only after another Phase R rebase.** A second copy
restarts the review and empties its evidence, and the golem's own fix pushes
move the head without needing one. A non-zero `verify-text` means it was not
delivered: read the pane, and if it cannot be delivered, drop the PR with that
reason. Once it is delivered, hold that chain and keep landing the others.

**Do not run the gate on a held PR while its golem is working.** The review may
push fixes, so the head, its CI and its evidence are all still moving, and a red
CI run may be one the golem is about to repair. An open background item counts as
working. Once the golem is idle, run the gate again from step 1. If you have sent
the request since the last Phase R rebase, a review that is still missing,
unfinished or refused then will not appear by waiting: drop the PR and report what
the gate said.

Drop it too when the golem's session is gone, or runs in a container (its own
`$HOME`, so its evidence is unreachable here). Never merge a dropped PR on the
old review.

## Autonomous train

When the orchestrator runs autonomously, skip the `AskUserQuestion` batch
approval (the batch is authorized by the autonomous invocation) but keep every
outward-action `ask` gate. A genuine conflict
escalation still stops the train for the human — the train automates the
*sequencing*, not the judgment.
