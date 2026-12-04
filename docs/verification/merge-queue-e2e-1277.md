# Merge queue / rebase-retry — issue #1277

Evidence for
[#1277](https://github.com/joshjhall/librarian/issues/1277)
("merge queue for L3–L4 ship — parallel golems keep invalidating each other's
fast-forward merges") and the folded-in
[#1291](https://github.com/joshjhall/librarian/issues/1291) (pin every L3–L4
merge with `--match-head-commit`).

The mechanics live in `plugins/workflow/scripts/merge-queue.sh` and are pinned
offline by `tests/validate-merge-queue.sh`. Tests run against real git in
throwaway repos, with `gh`/`glab` stubbed. What they cannot show is the forge
side of a real race. That half is recorded here as **DEFERRED**, with a recipe.

## VERIFIED — offline, in-session

| AC | Evidence |
| -- | -------- |
| Rebase + re-push + re-arm with no operator input, capped | `rebase: moved base -> rebased + leased push`; `classify` carries `max_attempts=` (default 3, `MERGE_QUEUE_MAX_ATTEMPTS`) |
| Re-arm is read back | `arm (GitHub): read-back + one re-arm`, `arm (GitLab): merge_when_pipeline_succeeds read-back` |
| Concurrent golems serialize | `lock: second acquire is busy`, `lock: worktrees share one lock`, `lock: survives the acquire process exiting (owner pid)` |
| Native queue / train preferred | `native: queue/train detection, failed probe -> none` |
| Signatures survive (no server-side rebase) | `rebase: signature loss pushes nothing` (an SSH-signed branch; an unsigned rebase result is refused and nothing is pushed); `no server-side rebase anywhere (AC5)` |

**Owner-pid mutation check.** The operator flagged one defect in the original
plan: the lock recorded `acquire`'s own `$$`. To check the fix, the recorded pid
was mutated to `owner_pid=$$`. That mutation turned four lock cases red,
including the child-exits-then-second-acquire case. With the fix restored, all
22 cases pass.

**Measured while building it: `%G?` is blind to SSH signatures.** With
`gpg.ssh.allowedSignersFile` unset, `git log --format=%G?` prints `N` for an
SSH-signed commit. A guard built on `%G?` would therefore have read every signed
branch as unsigned and never fired. The script reads the commit object's
`gpgsig` header instead.

## DEFERRED — live forge race

Recipe:

1. On a GitHub repo, enable branch protection with "Require branches to be up to
   date before merging" and allow auto-merge.
2. Open two PRs, A and B, that touch disjoint files. Both should be green.
3. Merge A. B now reads `mergeStateStatus: BEHIND`.
4. In B's worktree:
   1. Run `merge-queue.sh classify {B}`. Expect `state=behind`.
   2. Run `acquire {issue}`, then `rebase main`. Expect `result=rebased` and
      `overlap=no`.
   3. Run `arm {B} --head {head}`. Expect `armed=true`.
   4. Run `ci-wait.sh {B} --level 3 --expect-head {head}`. Expect B to merge on
      green.
   5. Run `release {issue}`.
5. Record the outputs here and flip this section to VERIFIED. Tracked in
   [#1316](https://github.com/joshjhall/librarian/issues/1316).

Also outstanding:

- the same recipe on GitLab with fast-forward merge (`need_rebase`, and the
  silent re-arm the issue observed);
- a project with merge trains enabled (`native=gitlab-merge-train`);
- a repo with a GitHub merge queue (`native=github-merge-queue`, `mode=queued`).
