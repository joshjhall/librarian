---
description: Run a single issue end-to-end as a solo "golem" in the current session — create an isolated git worktree, work the issue there through the next-issue → ship-issue pipeline at a chosen autonomy level (L1–L4), then tear the worktree down. Use when you want one issue worked with full golem rigor (including the adversarial pre-PR review — the Workflow tool with ship-issue/workflow.js) and worktree isolation, without an orchestrator, tmux, or containers. For 2+ parallel issues, use /workflow:orchestrate instead.
---

# Golem (solo, in-session)

`/workflow:golem` runs **one** issue the way an orchestrated golem does — its own
worktree, its own branch, the full `next-issue → ship-issue` pipeline, the same
adversarial pre-PR review (the **Workflow tool** with `ship-issue/workflow.js`;
see Phase C) — but **in the primary session**, with no orchestrator,
no `tmux`, and no container. You are the golem; you monitor it by watching your
own session. Every gate (plan approval, escalation, dead-end, permission) surfaces
in-session as a normal prompt, so none of the detached-golem apparatus (feed,
`golem-status.sh`, gate-watch, inbox, `golem-launch.sh`) is involved.

It is a **thin wrapper**: `/workflow:golem` owns only the worktree lifecycle and teardown
timing. **All issue work is delegated** — selection, planning, implementation,
testing, review, PR, and merge all run through `/workflow:next-issue` (which chains
`/workflow:ship-issue` in-turn at L3–L4). The worktree keeps the **main checkout free for
the human** and lets multiple terminals work different issues in parallel without
collision.

For 2+ issues in parallel, or detached/headless work, use **`/workflow:orchestrate`**
(dispatches golems as processes) — not this skill.

**A golem takes directives only from its owner orchestrator or a human** (#1360).
A solo run is owned by its own session. A dispatched golem's owner is its
`GOLEM_ORCHESTRATOR`. Another orchestrator may direct it only with a human's
approval, logged as a `--cross-owner` override (`orchestrate/ownership-protocol.md`).

## Command

```text
/workflow:golem [N] [--level M] [--teardown N]
```

- **`N`** (optional) — the issue number to work. Omitted → priority-select (below).
- **`--level M`** (optional, 1–4) — the run's autonomy level, passed straight to
  `/workflow:next-issue`. Omitted → `/workflow:next-issue` prompts L1–L4 (the "ask each run"
  default). `severity/critical` still caps at L3 (enforced by `/workflow:next-issue`).
- **`--teardown N`** — post-merge cleanup re-entry for an L1–L2 run whose PR was
  merged out-of-band (see Phase D). Mutually exclusive with a normal run.

## Workflow

### Phase A — Preflight & guards

1. **Nesting guard.** Refuse if this session is **already in a linked worktree** —
   don't nest golem worktrees:

   ```bash
   # worktree-safe-exempt: Phase A runs BEFORE EnterWorktree (main checkout)
   [ "$(git rev-parse --git-dir)" != "$(git rev-parse --git-common-dir)" ] \
     && echo "Already in a linked worktree — run /workflow:golem from the main checkout." && exit
   ```

   (`git rev-parse --git-dir` != `--git-common-dir` means a linked worktree; equal
   means the primary checkout — the same idiom `ship-issue/execute-protocol.md`
   uses.)

1. **Plugin-root read access (#1281).** Run
   `${CLAUDE_PLUGIN_ROOT}/scripts/golem-launch.sh plugin-dir`. If it reports
   `plugin_dir_status=missing`, ask the operator to choose one of: add globally,
   add for this project, or decline and remember. `unverifiable` is a loud
   warning, never a pass. The full rule is in `orchestrate/dispatch-protocol.md`,
   in the preflight step.

1. **Detect platform** from `git remote get-url origin` — no origin: the first
   `git remote -v` line (same table `/workflow:next-issue` uses):
   `github.com`/`ghe.` → GitHub (`gh`); `gitlab.com`/`gitlab.` → GitLab (`glab`).

1. **Resolve the issue number `N` up front** — the worktree needs a concrete
   target before it is created:

   - **`N` given** → use it.
   - **Bare `/workflow:golem` (no `N`)** → **priority-select**. Run `/workflow:next-issue`'s priority
     query read-only (see `next-issue/selection.md` § Priority Ordering for the
     exact `gh`/`glab` commands — the nested severity × effort walk, excluding
     `status/in-progress` etc. and applying the blocked-by exclusion). Take the
     first open, unassigned, unblocked issue, **show it** (number, title, labels),
     and **confirm with the operator** before creating the worktree. Do not
     re-implement the full selection loop — reuse those commands only to resolve
     `N`.

1. **Worktree collision guard.** If `.worktrees/issue-N` already exists, offer to
   **resume into it** (`EnterWorktree`, skip Phase B's create) rather than
   recreate — a prior `/workflow:golem` run for this issue may have paused. This
   is the primary `/clear` resume path (#1059).

   <!-- contract: golem-collision-guard-autoresume -->

   Under `--level 3` or `--level 4` it is a routine gate
   (with no flag the level is not yet known here, so it asks):
   resume **without asking** when the worktree is on `feature/issue-N`
   **and** holds `.claude/memory/tmp/next-issue-N.json`.
   Any mismatch still asks, at every level — a worktree that disagrees with its
   state is not safe to assume.

   <!-- contract: end-golem-collision-guard-autoresume -->

### Phase B — Create + enter the worktree

1. Create the golem-standard worktree (branch `feature/issue-N` from
   `branch.base_ref`, by default `origin/main`, with machine-local files copied in, workspace trust seeded, and
   submodules initialized — all handled by the script):

   ```bash
   # worktree-safe-exempt: Phase B runs BEFORE EnterWorktree — this command is
   # what CREATES the worktree, so it cannot already be inside one
   ${CLAUDE_PLUGIN_ROOT}/scripts/worktree-new.sh N
   ```

1. Move **this session** into it:

   ```text
   EnterWorktree({ path: ".worktrees/issue-N" })
   ```

   The branch prefix is `feature/` on purpose — it does **not** match
   `ship-issue`'s `^agent` commit-only detection, so a solo run pushes and opens a
   PR normally (unlike a container golem's `agent{N}` branch).

1. **Stay inside the worktree — never edit the main checkout (#475).** From here
   on this session's cwd is the worktree. Address every `Edit`/`Write`/`Bash`
   file target by a **worktree-relative** path (`plugins/...`) or a
   **`$PWD`-anchored** absolute path — **never** a bare main-checkout root path
   (`/workspace/<repo>/plugins/...`, or a path copied from a doc/grep result that
   is rooted at the main checkout). Git worktrees share no filesystem-level
   protection, so an absolute path aimed at the main tree writes there
   **silently**: the worktree's `git status` stays clean and the leak only
   surfaces as a stray dirty file on `main` (which is often on a *stale* base, so
   a blind recovery can revert an already-merged PR). The bundled
   `hooks/worktree-guard.sh` PreToolUse guard **blocks** an `Edit`/`Write` whose
   absolute target lands in the main checkout outside this worktree — if you hit
   that denial, re-issue the edit against the worktree path it names.

   **If a file was already leaked into the main checkout** (e.g. from a `Bash`
   `>` redirect, which the guard does not cover): restore **only** that file in
   main — `git -C <main-root> checkout -- <leaked-file>` — then re-apply the
   change **fresh in the worktree** on the correct base. **Never** blind-copy the
   leaked file from main into the worktree: the main checkout may be behind
   `origin/main`, so copying stale bytes can revert a since-merged PR
   (the stale-base-squash-reverts-merged-pr class).

1. **Wear the blinders — never read a PEER golem's worktree (#630).** The rule
   above governs where you *write*; this one governs what you *read*. In a
   parallel `/workflow:orchestrate` batch the sibling worktrees
   (`<worktree-dir>/issue-*` other than your own) belong to other golems. Do not
   `Read`/`Grep`/`Glob` into them, and do not reason about their work. Their
   files are on a **different branch at a different base**, so a conclusion drawn
   from them is stale in a way nothing in your own tree will contradict — the
   same stale-base class as above, arriving through the read path instead of the
   write path. It also burns budget on another issue's context.

   The bundled `hooks/read-scope-guard.sh` PreToolUse guard **denies** a
   `Read`/`Grep`/`Glob` whose absolute target resolves inside a peer worktree.
   **On a denial, do not go looking for a spelling that gets through** — re-issue
   the read against the **same path in your own worktree**, which is what you
   almost certainly wanted. Three things stay deliberately readable: your own
   worktree, the shared `<worktree-dir>/.status/` feed (the escalation path
   depends on it), and the main checkout — the read guard is narrower than the
   write guard on purpose, because a wrongly-denied read has no recovery path
   mid-turn. If you genuinely need to know something about a peer's work, that is
   the **orchestrator's** to answer: escalate rather than reading it.

   **What the guard does NOT cover: `Bash`.** Enforcement is a PreToolUse hook on
   `Read`/`Grep`/`Glob`/`NotebookRead` only, so a `cat`/`head`/`rg` of an absolute
   peer path from `Bash` is not blocked — `.gitignore` keeps repo-rooted searches
   out of peer trees, but it does not touch a direct absolute-path read. Treat the
   rule above as binding on you regardless of which tool would enforce it; the
   hook is a backstop for the common cases, not a complete boundary.

   The guard also denies a search rooted at the **worktree directory itself**
   (`<worktree-dir>`, the parent holding every `issue-*`), because a `Grep`/`Glob`
   there descends into all of them at once — the peer read that a per-peer rule
   would miss. Root your searches at **your own worktree**; a repo-rooted search
   is fine and does not reach peers (the worktree dir is gitignored).

   Likewise, do not run `git worktree list` to orient yourself — it is
   repo-global, so it hands you the whole roster of peers as a side effect. Your
   own root is simply your **cwd** (`$PWD`), which is what the guard itself
   trusts. `git rev-parse --show-toplevel` also answers, but treat it as
   advisory: a worktree-scoped `core.worktree` can redirect it, which is exactly
   why `read-scope-guard.sh` derives its own root from the gitdir-pointer file
   and cross-checks the result against `cwd` (#501).

### Phase C — Run the pipeline

Invoke `/workflow:next-issue` via the **Skill tool**, passing `N` and any `--level`:

```text
Skill(next-issue)  with args:  N [--level M]
```

`/workflow:next-issue` then owns everything: it prompts L1–L4 if no level was given, builds
the plan (human gate at L1–L3, auto at L4), implements, tests, and:

- **L3–L4** — chains `/workflow:ship-issue` **in the same turn** → Branch + PR (or the repo's
  only route, #1386) → wait for CI + adversarial review (the **Workflow tool** with `ship-issue/workflow.js`) →
  **auto-merge** on green + clean (a direct push has no PR or CI). Control returns here
  for Phase D.
- **L1–L2** — stops at the routine ship gates. The human runs `/workflow:ship-issue` (now
  or later); it stops again for the human to merge. `/workflow:golem` does not force it.

**Register background work.** When a phase starts work that outlives its turn — a
`run_in_background` Bash task, a `Monitor`, or the review `Workflow` harness —
register it so the liveness read does not report this golem as idle while it
works (#949). One call before, one after; see **`background-work.md`** in this
skill directory. Forgetting is safe (the classifier degrades to indeterminate,
never to idle) but costs the orchestrator a usable signal.

The adversarial pre-PR review runs identically to an orchestrated golem's — that
parity now holds across **all** shipping modes (see `ship-issue/pre-ship-validation.md`
check #6), so a solo run cannot skip it by choosing commit-only.

**"Adversarial pre-PR review" is a named artifact, not a description of a kind of
review.** It means: invoke the **Workflow tool** with
`ship-issue/workflow.js` — `ship-issue` **Step 3.5 item 6**. That harness fans
**five** dimensions (security, correctness, tests, decomposition,
scope-drift) out as
one parallel barrier under a shared budget, then runs a **fresh judge** whose ordered
rule list computes blocking-vs-deferrable.

A single **`dev-core:code-reviewer` dispatch is NOT a substitute** — it is *one
dimension of five*, with no judge, no shared budget, and no pre-scan handoff. It is a
tempting wrong answer precisely because the harness fans out that very agent
(`ship-issue/workflow.js` sets `agentType: 'dev-core:code-reviewer'`), and because
that agent's own description advertises itself for use "before creating pull
requests". So the substitution looks like the right tool and fails silently rather
than loudly, at real cost: **5.4 min** for a harness cycle versus **9–61 min** per
serial subagent cycle (measured on PR #642). Reach for the harness by name; do not
pattern-match on the adjective. `tests/lint-harness-refs.sh` enforces that every
mention of this review names the harness beside it.

**Context budget (#784, #1057).** The check runs at the pipeline's own
boundaries — `next-issue/phase2-plan.md` (plan approved, implementation done) and
`ship-issue/ci-review-protocol.md` (each review cycle) — so this session runs it
by executing Phase C; there is no separate golem-only site. Spell it with a
literal path and `.` (worktree-isolated, #809/#815); on `handoff` write the
checkpoint with `handoff_marker` and end the turn. Full protocol, the one-line
report, and the relaunch: `next-issue/handoff-protocol.md` § *Where the check runs*.

### Phase D — Teardown (auto after merge, prompt otherwise)

- **L3–L4 (the PR auto-merged this turn):** leave the worktree, then prune it —
  in that order, automatically —

  ```text
  ExitWorktree({ action: "keep" })
  ```

  ```bash
  # worktree-safe-exempt: runs AFTER ExitWorktree — the session is back in the
  # main checkout by then, which is exactly why the order is load-bearing below
  ${CLAUDE_PLUGIN_ROOT}/scripts/worktree-rm.sh N
  ```

  Report the merged PR URL.

  **`keep` + `worktree-rm.sh` IS the complete teardown — not a workaround, and
  not a step to "correct" back to `remove`.** Two independent reasons, both
  load-bearing:

  - **`remove` is unavailable.** `ExitWorktree` only removes a worktree *it*
    created via `EnterWorktree({ name })`. Phase B enters an **existing** one by
    **path** (`worktree-new.sh N` created it first), and the `ExitWorktree`
    contract says of that entry method: *"ExitWorktree will not remove a worktree
    entered this way; use `action: "keep"` to return to the original
    directory."* So `remove` refuses by contract, every run.
  - **The order is not cosmetic.** `worktree-rm.sh` performs the entire teardown
    itself — `git worktree remove` **plus** `branch -D` plus the `golem-N` tmux
    kill — so running it first deletes this session's own cwd out from under it.
    `keep` returns the session to the main checkout; the prune then runs from
    there. A consumer repo's per-checkout artifact cleanup belongs in its
    post-remove hook (`GOLEM_POST_REMOVE_HOOK` or `.golem/post-remove`, #1092),
    which this teardown runs — contract in `worktree-rm.sh`'s header.

  **Cross-ref #626** (move the golem worktree root to `.claude/worktrees/`). If
  that lands, golem worktrees sit where `EnterWorktree` natively places its own,
  which may make `EnterWorktree({ name })` viable and would make `remove`
  correct. Whichever lands second must **re-check** this sequence rather than
  assume it.

- **No PR, because the repo allows only direct pushes (#1386):** two things are
  the evidence, here and for `--teardown N`: the issue is **closed** (the push closes it),
  and after `git fetch origin`, `git merge-base --is-ancestor feature/issue-N 'origin/{base}'`
  exits `0`. `{base}` is found as `ship-issue/base-branch.md` says; a name holding a `'` is
  reported, never used. Where `closing-keywords.sh policy` prints `trailer=Refs`, or
  `{base}` is not the forge's default branch, ship's comment naming
  the pushed commit replaces the first. A branch with no commits passes the second alone.
  Both hold: tear down as above. Otherwise, such as after ship's commit-only fallback, `ExitWorktree` with `keep`,
  remove nothing, and say so.

- **L1–L2 (human merges later):** the PR is **not** merged, so do **not** remove
  the worktree. Return the session to the main checkout so it's free for other
  work, and tell the human how to finish:

  ```text
  ExitWorktree({ action: "keep" })
  ```

  > PR open, awaiting your merge. When it lands, run `/workflow:golem --teardown N` to
  > prune the worktree and branch **and remove the now-stale `status/pr-pending`
  > label** — the squash commit closes the issue, but nothing takes the label off
  > on its own (#654). If you finish by hand instead, that label removal is part
  > of the job.

  Where the repo forbids closing keywords (#1911), say instead that the issue stays open,
  and to close it and remove the label once the work is accepted. Otherwise, where
  `{base}` is not the forge's default branch, say that the issue closes, and the label
  comes off, only when the work reaches that branch.

- **`--teardown N` re-entry:** verify the PR/branch actually **merged** before
  removing anything — key off the **merged PR / branch**, never the state file
  (`/workflow:ship-issue` deletes `next-issue-N.json` on completion, so it is already gone):

  ```bash
  gh pr view --json state,url --head feature/issue-N   # state == MERGED  (GitHub)
  glab mr view --source-branch feature/issue-N          # merged           (GitLab)
  ```

  If merged, **first sweep the stale `status/pr-pending` label off the issue and
  prune the orphaned remote branch**, then `ExitWorktree({ action: "keep" })`,
  then `worktree-rm.sh N`.

  `/workflow:golem --teardown N` **owns** the label sweep (#654). The label is
  added when the PR opens and is correct for as long as the PR sits unmerged, but on
  the parked and L1–L2 paths the merge happens *after* `/workflow:ship-issue` has
  already exited — no step of ship is left to clean up, and the squash commit's
  `Closes #{N}` trailer closes the issue with the label still on it. This
  re-entry is the natural owner because it is already the documented post-merge
  step and has **already verified `state == MERGED`** immediately above:

  ```bash
  gh issue edit {N} --remove-label "status/pr-pending"        # GitHub
  ```

  ```bash
  glab issue update {N} --unlabel "status/pr-pending"         # GitLab
  ```

  **Where `closing-keywords.sh policy --base 'origin/{base}'` prints `trailer=Refs`,
  or `{base}` is not the forge's default branch**
  (#1911), a merged issue is still open: keep its label, and do
  `ship-issue/closing-keywords.md` § *After a merge that leaves the issue open* instead of this sweep.
  On any exit but `0` the policy is unknown: keep the label, and report the message.

  **A batch golem** (`tracks.sh batch-scope N` names several members) needs the
  sweep on every member, then the check that each one closed:
  `next-issue/batch-scope.md` § *After the merge*.

  **Prune the orphaned REMOTE branch here too (#653 AC4).** `worktree-rm.sh`
  deletes the worktree and the **local** branch (`git branch -D`); nothing in
  this path touches the remote. On the same parked / L1–L2 paths, ship's own
  remote prune never runs either, so this re-entry is the last step that could
  do it — without it the remote keeps a stale `feature/issue-N`, the same
  orphaned-branch symptom #653 fixes on the in-turn merge path, reached by the
  other route:

  ```bash
  <skill-base-dir>/../../scripts/prune-remote-branch.sh feature/issue-N   # and its refs/prepush/ record (#1638)
  ```

  So this re-entry owns **two** post-merge sweeps — the stale label (#654) and
  the orphaned remote branch (#653). Three properties they share:

  - **Merged-only.** Both run **only** on the verified-MERGED branch; the
    `state == MERGED` check above is what makes each legitimate. The
    not-yet-merged branch below stops without removing anything, and must
    **keep** the label — an unmerged PR is genuinely awaiting merge, which is
    exactly what the label is for — and must not delete the remote branch of a
    PR that has not landed.
  - **Idempotent.** Removing an already-absent label is a clean no-op:
    `gh issue edit --remove-label` exits 0 when the label exists in the repo but
    is not on the issue, and errors only when the label does not exist in the
    **repo** at all. Likewise the prune reports an already-pruned ref as `absent`.
    So a re-run of `--teardown N`, or a PR that reached merge without ever being
    parked, costs nothing.
  - **Guarded differently, on purpose.** The label removal takes **no**
    `|| true` — that would swallow the repo-missing case, a real
    misconfiguration worth surfacing. The prune script exits 0 by
    itself, because a missing ref is the expected outcome whenever ship already
    pruned it; report a `present` or `unknown` verdict.

  Then prune the worktree — same order and same action as the L3–L4 block above,
  for the same two reasons (`remove` refuses on a path-entered worktree;
  prune-first deletes the cwd). A
  `--teardown` re-entry usually runs from the **main checkout** already, where
  `ExitWorktree` is a documented no-op — call it anyway, so the one case that
  matters (re-entry from inside the worktree) is covered. If not yet merged, say
  so and stop (do not remove an unmerged worktree —
  `worktree-rm.sh` also refuses on uncommitted changes as a backstop).

## When to Use

- One issue you want worked with **full golem rigor** — the adversarial pre-PR
  review (the **Workflow tool** with `ship-issue/workflow.js`, never a lone
  `dev-core:code-reviewer` dispatch), the plan gate, the drift/pre-review checks —
  and **worktree isolation**, but without standing up an orchestrator or containers.
- You want to **watch the work directly** in your own session instead of attaching
  to a detached `tmux`/container golem.
- Keeping the **main checkout free** for your own edits (or another terminal's
  `/workflow:golem`) while this issue runs in its own worktree.
- **Smoothest at L3–L4** (chains straight through to merge + auto-teardown) or on
  `effort/trivial`/`small` issues. At **L1–L2 on a medium/large** issue,
  `/workflow:next-issue` reaches its "After plan approval" context reset that suggests
  `/clear` (`next-issue/reset-points.md`); inside an `EnterWorktree` session a
  `/clear` may drop the worktree cwd. `/workflow:next-issue` now emits a **worktree-aware**
  resume hint for that case — its `/clear` suggestion names `/workflow:golem N`
  from the main checkout (the collision guard re-enters this worktree), with
  `/workflow:next-issue N` as the fallback when you are still inside it, so the
  run resumes from implementation without your having to reconstruct the cwd by
  hand. L3–L4 remains the smoothest hands-off run (it bypasses the reset
  entirely); `/workflow:golem --teardown N` still prunes the worktree once the PR merges.

## When NOT to Use

- **2+ issues in parallel**, a fixed worker pool, or an integration train — use
  **`/workflow:orchestrate`** (dispatches golems as processes and monitors them centrally).
- **Detached / headless** work you won't watch live — again `/workflow:orchestrate`
  (tmux/container golems).
- **From inside an existing worktree** — the nesting guard refuses; run from the
  main checkout.
- A quick, isolation-free fix on the current branch — plain `/workflow:next-issue` (Mode 1)
  is lighter.
