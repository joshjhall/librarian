# Step 4 — Execute (protocol detail)

Companion to `ship-issue/SKILL.md`. Load this during Step 4. SKILL.md keeps
**Option 1's create → commit → push → open-PR** happy path inline; this file
carries the rest: Option 1's post-PR loop (CI → review → merge gate → labeling →
completion summary) and the two alternate shipping modes (Option 2 — commit to
the default branch + push; Option 3 — commit only). The merge invariant and the level-aware
merge dispatch are authoritative in `orchestrate/autonomy-levels.md` and
summarized in SKILL.md `## Autonomy Level`.

## Option 1 — Branch + PR: opening the PR

The mechanical half of Option 1 — branch, commit, verify, push, open the PR.
Moved here from `SKILL.md` in #503 so the whole of Option 1 reads as one
procedure in one file instead of breaking mid-sequence across two.

1. **Ensure on a feature branch**. `{base}`, here and below, is the name from Step 2.5
   (`base-branch.md`); a name holding a `'` is reported, never used:

   - If currently on `{base}`, `main` or the forge's default branch, create and switch to a
     new branch using the naming convention from `next-issue/state-format.md`:

     ```bash
     git fetch origin '{base}'
     git checkout -b {prefix}/issue-{N}-{slug} 'origin/{base}'
     ```

   - If already on a feature branch, stay on it

1. **Batch?** If the state file's `batch` names several issues (SKILL.md Step 1
   fills it in), load `next-issue/batch-scope.md` first: each `Closes #{N}`, label
   change and issue comment below applies to **every** member.

1. **Which trailer?** (#1911) Run
   `<skill-base-dir>/../../scripts/closing-keywords.sh policy --base 'origin/{base}'`.
   On `trailer=Refs`, load `closing-keywords.md`: write `Refs #{N}` wherever this file
   says `Closes #{N}`, and run its check before each push. On any exit but `0`, do what that file says.

1. **Stage and commit**. Load `message-files.md`: the message goes in a file, never in
   the command (#1954). It MUST include `Closes #{N}` in the body:

   ```text
   {type}({scope}): {description}

   {optional body explaining the change}

   Closes #{N}
   ```

   Where `{type}` matches the branch prefix: `fix/` → `fix:`,
   `feature/` → `feat:`, `docs/` → `docs:`, `test/` → `test:`,
   `refactor/` → `refactor:`, `chore/` → `chore:`.

   **Resolving `{scope}`** — every commit this pipeline makes (this one, the
   review-fix and CI-fix commits later) resolves it the same way, from the
   **files the commit touches**, never from what triggered it (#1243):

   - The repo restricts scopes (`.conform.yaml` `scopes:`, a commitlint
     `scope-enum`) → pick the allowed scope matching those files.
   - Otherwise → the plugin, package, or subsystem those files belong to.
   - Nothing fits → omit it: `fix: …`.

   Never write a process scope such as `review` or `ci` because a review cycle or
   a CI fix prompted the commit — a scope-restricted repo rejects it at
   commit-msg time, and `tests/lint-commit-scope-templates.sh` fails any workflow
   template that hardcodes one.

1. **Verify** the commit message: run `git log -1 --format=%B` and confirm
   `Closes #{N}` is present. If missing, amend to add it (`message-files.md`).

1. **Push** the branch:

   ```bash
   git push -u origin HEAD
   ```

   The push runs the lefthook pre-push suite — measured 461 s, and #890 recorded
   one at 6m38s reported as `⚠ idle at prompt`. If you background it, **register
   it** — and `finish` when it returns. The pid is what reaps a crashed push in
   seconds rather than at the hour-long age bound. Protocol:
   `golem/background-work.md`.

   ```bash
   # substitute <skill-base-dir>: next-issue/worktree-safe-recipes.md (#815)
   <skill-base-dir>/../../scripts/golem-work.sh register bash "pre-push suite" --pid {pid}
   # -> id=work-…   read it from the output; when the push returns:
   <skill-base-dir>/../../scripts/golem-work.sh finish {id}
   ```

1. **Create a PR** against the base just reviewed, which need not be the forge's default:

   Write the body to its file first (`message-files.md` § *The PR body*).

   - GitHub, where the title is the subject of the branch's first commit:

     ```bash
     gh pr create --base '{base}' --fill-first --body-file .claude/tmp/ship-body-{N}.md
     ```

   - GitLab, where `glab mr create` takes the title only as an argument. Write the title
     file too. `{branch}` is the current branch; the `'` rule for `{base}` holds for it.
     The output's `iid` is the MR number and `web_url` its address:

     ```bash
     glab api projects/:id/merge_requests -F title=@.claude/tmp/ship-title-{N}.txt \
       -F description=@.claude/tmp/ship-body-{N}.md \
       -f source_branch='{branch}' -f target_branch='{base}'
     ```

   **Check the title** in the PR. If it is not the one you want, such as in a batch,
   change it as `message-files.md` says.

## Option 1 — Branch + PR: after the PR is open

Continue here once the PR or MR is open. Under
`trailer=Refs`, first run `closing-keywords.md`'s check with `--pr`.

1. **Monitor CI, run the multi-cycle review loop, and file deferred findings**
   — **Companion file**: `ci-review-protocol.md` in this skill directory carries
   the full protocol for these three post-PR-creation steps. This loop always
   runs before any merge — there is no path that skips it. The CI wait and the
   review cycle **start together on every push** (#1603;
   `ci-monitor-protocol.md` § *Run CI and the review together*). In brief:

   - **Monitor CI and remediate failures** (advisory; `ci-fixer` caps fixes at 3
     attempts per check). An L3–L4 run always waits. Run `scripts/ci-wait.sh
     {pr} --level {N} --expect-head {sha}` (the literal pushed SHA, #1271) as a
     `run_in_background` Bash task: one isolation-safe bounded poll loop calling
     `ci-wait-timeout.sh` each poll (#1244). Its `head=` is the only commit to
     merge (`--match-head-commit`; ci-monitor-protocol.md). Exit `5` = the PR
     conflicts with its base: rebase, push, re-wait (#1642).
     Never hand-write the loop or use `--watch` alone. It is background work: `golem-work.sh register
     monitor "CI wait"` before it, `finish` once it exits (#1203).
     On failure, **triage
     infra-flake vs real first** (classify by failing-step name vs the diff;
     auto-retry an infra flake once via `gh run rerun --failed`; collapse cascade
     failures to their root cause), then hand real failures to the `ci-fixer`
     `workflow.js` harness — applying its commits (hard-filtered against the
     CI-config denylist), pushing, and re-polling. Its `args` are the ci-fixer
     `checks` shape (`ci-review-protocol.md`), **not** the review keys below.

   - **Multi-cycle PR review loop** (alongside CI) — re-run the `workflow.js`
     harness (`phase: "pr-cycle"`) folding in open PR comments, resolve `blocking`
     / file `deferrable`, commit + push each cycle with any known CI fix, terminate when
     clean + green + every comment resolved-or-deferred **and** the convergence
     predicate says stop (ceiling `REVIEW_MAX_CYCLES`; #596). Its `args` keys:

     <!-- contract: args-keys-execute-summary -->

     `phase`, `cycle`, `maxCycles`, `files`, `diff`, `baseRef`, `prComments`,
     `issue`, `preScan`, `conventionsDigest`, `reviewRoute`, plus opt-in `tokenCeiling`
     and the conditional delta trio
     (`deltaFiles`/`deltaDiff`/`priorBlockingDimensions`).

     <!-- contract: end-args-keys-execute-summary -->

     Unknown keys are rejected and **none has a path/file variant** — pass
     `diff` inline at any size. Full block: `ci-review-protocol.md` step c.

   - **File deferred review findings** — file each with `gh issue create --body-file`
     (`deferred-findings.md`), never interpolating LLM text into a shell arg, link
     them on the PR, and append a "Review findings" section to the PR body.
     Nothing is silently dropped.

   Every sub-step degrades gracefully (a missing harness/`gh` is skipped with a
   note, never a hard-fail) and never prompts at L3–L4. See
   `ci-review-protocol.md` for the commands, triage, and loop-termination rule,
   and `deferred-findings.md` for the deferred-filing safety contract.

1. **Merge gate — level-aware, merge on green CI + clean review.** Reached only
   once the loop above **terminated green + clean** (CI green, `clean` true, every
   PR comment resolved-or-deferred). This is the **routine-gate merge** — merge
   *because* CI is green AND the review loop ran AND came back clean, **on the
   same head**: `scripts/merge-ready.sh` printed `ready=true` for it (#1603), or on
   a tiered repo only `reasons=ci-full-run-missing`. That is enough to dispatch
   below, and never enough to merge (#1618). `human-merge-path` dispatches too, but
   to the **L1–L2** branch at every level, after any missing full run (#1387,
   `merge-step.md` § *A path reserved for a human*).

   **The merge invariant is checked first, at every level (incl. L4):** if the
   loop did **not** reach green + clean — CI still red after `ci-fixer`'s cap, an
   unresolved blocking finding, an unaddressed comment, **or a review that was
   skipped rather than run** — this is a **dead-end**
   (`orchestrate/autonomy-levels.md`; #181). Do **NOT** merge at any level. Park
   the PR, emit the dead-end summary (what is un-green/unclean, what was
   attempted, what remains), leave `status/pr-pending` on the issue, and STOP for
   a human. Then skip the rest of this step.

   **A skipped review is not a clean review (#637).** A `Review status` of
   `skipped: {reason}` fails this invariant exactly like `stopped-with-blocking`:
   at **L3–L4**, park with `status/pr-pending` and never auto-merge. `clean` was
   never established — no review ran to establish it. This is the `lint-python.sh`
   exit-77 rule applied to the review harness: a silent skip is indistinguishable
   from a pass, so it must render as a skip and gate like a failure, never fall
   through to `clean` because that is the only other value available. The
   mechanical-failure-only conditions under which a skip is even legitimate are in
   `pre-ship-validation.md` Step 3.5 item 6 and `ci-review-protocol.md`.

   **An unavailable review does not reach delivery at all (#973).** `unavailable:
   {reason}` is the narrower status for a harness that could not be resolved or
   staged — a broken environment rather than an absent plugin. It does not park
   and it does not fall back: **stop**, report the probe list, and leave delivery
   for after the environment is fixed. The distinction exists because the old
   single condition was permanently satisfied, so the skip fired on every run and
   the review silently never happened.

   With the invariant satisfied, dispatch by level:

   - **L3–L4 — auto-merge, then prune (worktree-aware).** Load
     `merge-step.md` and follow it: the head-pinned merge (#1291), the
     rebase-retry loop for a base that moved under a green PR (#1277), and the
     worktree-aware prune (#653). Only a `MERGED` result reaches the steps below.

     The cleanup steps below run on **both** the clean-merge and the
     MERGED-after-cleanup-failure paths. Steps a and b hit the API, not the local
     tree, so a failed local checkout can never strand the label swap (the exact
     half-finish issue #225 reports):

     a. **Clear the in-flight status labels.** Under `trailer=Refs`, or when
     `{base}` is not the forge's default branch, the issue stays open: do
     `closing-keywords.md` § *After a merge that leaves the issue open* in place of a and b.
     Otherwise the merge has already landed by
     the time this step runs, so the `Closes #{N}` in the PR body is closing the
     issue right now — do **NOT** add `status/pr-pending` here. That label means
     "a PR exists and is awaiting merge"; on this path the wait is already over,
     so adding it would stamp a closed issue with a stale in-flight label that
     nothing later removes (#654). Remove both instead:

        ```bash
        gh issue edit {N} --remove-label "status/in-progress" --remove-label "status/pr-pending"
        ```

        ```bash
        # GitLab
        glab issue update {N} --unlabel "status/in-progress" --unlabel "status/pr-pending"
        ```

     The `status/pr-pending` removal covers a PR that picked the label up in an
     earlier parked cycle (a dead-end that a human later un-parked, or an L1–L2
     ship whose merge gate was crossed by hand). When the label was never
     applied this is a **clean no-op**: `gh issue edit --remove-label` exits 0
     for a label that exists in the repo but is absent from the issue, and only
     errors when the label does not exist in the **repo** at all (which is not
     this case — ship applies it on the L1–L2 path). No `|| true` guard is
     needed, and adding one would only mask a genuinely missing label.

     b. Comment on the issue:

        ```bash
        gh issue comment {N} --body "Fix merged in PR #{pr_number} after green CI + clean review."
        ```

     c. **Primary checkout only:** `git checkout '{base}'` (then `git pull` to
     fast-forward the merge). **Skip in a linked worktree** — its HEAD need not
     move and the golem worktree is torn down by `worktree-rm.sh`. This is the
     one step that genuinely turns on **session location**, so detect it here
     with the repo-standard idiom (`git rev-parse --git-dir` != `git rev-parse
     --git-common-dir` means a linked worktree; equal means the primary
     checkout) — the same check `hooks/golem-notify.sh` and
     `scripts/seed-worktree-trust.sh` use. Do **not** reuse it to decide
     `--delete-branch` above: that is a question about the branch, not the
     caller (#653).
     d. **Batch only:** check that every member closed (`batch-scope.md` § *After the
     merge*), then delete the state file (`.claude/memory/tmp/next-issue-{N}.json`)
     e. Show the PR URL, then **exit** — skip the L1–L2 labeling/comment steps
     below and Step 5.

   - **L1–L2, or `human-merge-path` at any level — stop for a human merge.** Do NOT merge. Emit the completion
     summary (CI green, review clean, PR URL) and hand off to a human to merge —
     today's default behavior. On `ci-full-run-missing` nothing here runs the full
     run, so the summary must say CI passed **narrowed only** and give the
     `ci-full-run.sh` command (`merge-step.md` § *Full run first*) to run before
     merging. Continue to the labeling + comment steps below, then Step 5.

   **Merge method**: the repo's `merge.method`, else squash (`merge-step.md`), which
   keeps history linear: these PRs are single-issue units.

1. **Label the issue** `status/pr-pending` and remove `status/in-progress`
   (L1–L2 path; the L3–L4 path already did this inline above). Use the shared
   transition script — it adds FIRST and removes only if the add succeeded, so a
   failed add can never strip the existing status label and leave the issue
   briefly re-selectable by another golem (#636/#921):

   ```bash
   <skill-base-dir>/../../scripts/label-transition.sh set {N} \
       --add status/pr-pending --remove status/in-progress
   ```

   Substitute `<skill-base-dir>` with this skill's invocation-header path — this
   recipe runs worktree-isolated when ship is chained in-turn at L3–L4 (#815,
   `next-issue/worktree-safe-recipes.md`). The script detects GitHub vs GitLab
   from the remote; pass `--platform gh|glab` to force it. **Never** collapse
   this back into one `gh issue edit --add-label … --remove-label …` call:
   measured against real `gh`, that call applies the **remove** and then fails
   on the add, leaving the issue with no status label at all — the exact #636
   exposure.

1. **Comment on the issue**:

   If CI remediation was performed, include a summary in the comment:

   - GitHub: `gh issue comment {N} --body "Fix submitted in PR #{pr_number}. CI remediation: {N} fix(es) applied automatically."`
   - GitLab: `glab issue note {N} --message "Fix submitted in MR !{mr_number}. CI remediation: {N} fix(es) applied automatically."`

   If no CI remediation was needed or CI was skipped:

   - GitHub: `gh issue comment {N} --body "Fix submitted in PR #{pr_number}"`
   - GitLab: `glab issue note {N} --message "Fix submitted in MR !{mr_number}"`

1. **Checkout the base**: `git checkout '{base}'` — **skip in a linked worktree**
   (`git rev-parse --git-dir` != `--git-common-dir`; see the L3–L4 detection
   above), where `{base}` is checked out in the primary worktree and the checkout
   would fail with `'{base}' is already used by worktree at …`.

1. **Delete state file** (remove `.claude/memory/tmp/next-issue-{N}.json`)

1. **Show the PR/MR URL** to the user

1. **Completion summary** (L2 only; L1 falls through to the interactive Step 5) —
   after green CI + clean review, labeling, and the issue comment, emit a
   STRUCTURED COMPLETION SUMMARY and STOP for a human to merge. (An L3–L4 run
   already merged and exited above; an L1 interactive run uses Step 5's prompt.)
   Format as a markdown block:

   ```markdown
   ## Ship summary (L{1-2} — ready for human merge)

   - **Issue**: #{N} — {title}
   - **PR/MR**: {pr_or_mr_url}
   - **Branch**: {branch}
   - **CI**: {green | green, narrowed only — full run outstanding: {command} | stopped-with-failure: {detail}}
   - **CI fixes applied**: {count} — {one-line summaries}
   - **Review cycles**: {cycles} run (ceiling {REVIEW_MAX_CYCLES}); stopped on
     {deciding `rule` from review-convergence.sh, e.g. `C4-zero` or `C1-cap`}
   - **Review status**: {clean | stopped-with-blocking: {detail} | skipped: {reason} | unavailable: {reason}}
   - **Findings fixed**: {count} blocking, on this PR
   - **Findings deferred**: {#A, #B (filed), or "none"}
   - **Comments resolved-or-deferred**: {n}/{total}
   - **Deferred notes**: {drift / branch-freshness / pre-review findings, or "none"}
   - **Plan comment**: {plan_comment_url, if present}

   CI green + review clean. At L1–L2 the merge gate is a human's — ready for
   human merge. (An L3–L4 run would have auto-merged.)

   **After you merge:** remove `status/pr-pending` from #{N}. The squash
   commit's `Closes #{N}` closes the issue, but nothing takes the label off —
   ship has already exited by then (#654). `/workflow:golem --teardown {N}`
   does it for you on a golem run; finishing by hand means
   `gh issue edit {N} --remove-label "status/pr-pending"`
   (GitLab: `glab issue update {N} --unlabel "status/pr-pending"`).
   {under `trailer=Refs`, say instead: the issue stays open; close it and remove the
   label once you accept the work; otherwise, where `{base}` is not the forge's default
   branch: the issue closes, and the label comes off, only when the work reaches that branch}
   {batch only: do that for every member, then run
   `tracks.sh check-closed {N} --wait 60`, which names any still open}
   ```

   Then STOP — do not proceed to Step 5.

## Option 2 — Commit to the default branch + push

`{base}` is the branch that Step 2.5 named (`base-branch.md`).

**Review gate — check BEFORE the push (#637).** The adversarial review — the
**Workflow tool** with `ship-issue/workflow.js`, `args` keys and full block in
`pre-ship-validation.md` Step 3.5 b — runs on
Options 1, 2 and 3 alike (`pre-ship-validation.md` Step 3.5 item 6), so the
"a skipped review is not a clean review" invariant binds here too — and binds
*harder*, because this option has no PR to park: an ungated push puts unreviewed
code directly on `{base}`, where the only remedy is a revert. So if the review
ended `skipped: {reason}` or `stopped-with-blocking`:

- **Do NOT `git push` to `{base}`.**
- **Fall back to Option 3** (commit only, no push): the commit is already made,
  so keep it local, label the issue `status/commit-pending`, and STOP for a
  human with the reason. Nothing is lost — a human can push or open a PR once
  the review has actually run.

Proceed with the steps below only when the review ran and came back `clean`, and at
**L3–L4** only when the targeted tests passed too: no CI gate stands behind this push.

1. The commit may be on any branch: the push below names its target. Every commit that
   `{base}` lacks goes with it, so read `git log --oneline 'origin/{base}..HEAD'`. One
   that is not this issue's (or batch's): at L1–L2 confirm first, at L3–L4 do the
   fallback above

1. **Stage and commit** with the trailer in the body (do Option 1's *Which trailer?*
   step first; same format, from a file as `message-files.md` says) — for a
   batch, in the state file's `batch`, one such line and each label change and comment
   below **per member** (`next-issue/batch-scope.md`)

1. **Verify** the commit message includes that trailer: `Closes #{N}`, or `Refs #{N}`

1. **Is this route still open?** `{base}` can have changed since Step 2.5. On any exit but
   `0`, or when `routes=` no longer lists `direct`, do the fallback above:

   ```bash
   git fetch origin
   <skill-base-dir>/../../scripts/delivery-policy.sh routes --base 'origin/{base}'
   ```

1. **L3–L4: is a human needed?** (#1387) `{sha}`, here and below, is the literal `git rev-parse HEAD`.
   On any exit but `0`, do the fallback above with its message as the reason:

   ```bash
   <skill-base-dir>/../../scripts/merge-policy.sh check --head {sha} --base 'origin/{base}'
   ```

1. **May it close an issue?** (#1911) On any exit but `0`, do the fallback above:

   ```bash
   <skill-base-dir>/../../scripts/closing-keywords.sh check --head {sha} --base 'origin/{base}'
   ```

1. **Push** the commit just checked, never with force. It must be the one that the clean
   review judged: after any later commit, such as a fix for the pre-push hook, repeat
   Step 3.5 first:

   ```bash
   git push origin '{sha}:refs/heads/{base}'
   ```

   Refused because `{base}` moved: `git fetch origin`, rebase onto `origin/{base}`, then
   repeat Step 3.5 and the checks above with the new `{sha}`. Refused by a rule of the
   forge: do the fallback.

   Same pre-push suite as Option 1's push, so the same rule: backgrounded, it is
   `golem-work.sh register bash "pre-push suite" --pid {pid}` then `finish {id}`
   (`golem/background-work.md`, #1203).

1. **Remove `status/in-progress` label**. Under `trailer=Refs`, or when
   `{base}` is not the forge's default branch, the push closes nothing:
   do `closing-keywords.md` § *After a merge that leaves the issue open* here, then delete the state file
   and skip the other steps:

   - GitHub: `gh issue edit {N} --remove-label "status/in-progress"`
   - GitLab: `glab issue update {N} --unlabel "status/in-progress"`

1. **Batch only:** check that every member closed (`batch-scope.md` § *After the
   merge*; here the push is the merge)

1. **Delete state file** (remove `.claude/memory/tmp/next-issue-{N}.json`;
   the `Closes` keyword auto-closes the issue on a push to the default branch)

1. Tell the user the issue will auto-close when the push is processed

## Option 3 — Commit only (no push)

1. **Stage and commit** with the trailer in the body (do Option 1's *Which trailer?*
   step first; same format, from a file as `message-files.md` says) — for a
   batch, in the state file's `batch`, one such line and each label change and comment
   below **per member** (`next-issue/batch-scope.md`)

1. **Verify** the commit message includes that trailer: `Closes #{N}`, or `Refs #{N}`

1. **Do NOT push**

1. **Label the issue** `status/commit-pending` and remove `status/in-progress`.
   Use the shared transition script — add first, remove only on success, so a
   failed add cannot leave the issue with no status label at all (#636/#921).
   **This is the exact call that failed on #636**, so it must not be collapsed
   back into a single `gh issue edit --add-label … --remove-label …`:

   ```bash
   <skill-base-dir>/../../scripts/label-transition.sh set {N} \
       --add status/commit-pending --remove status/in-progress
   ```

   Substitute `<skill-base-dir>` with this skill's invocation-header path
   (#815, `next-issue/worktree-safe-recipes.md`).

1. **Comment on the issue** with the commit SHA:
   - **Agent mode** (branch matches `^agent`). Keep the single quotes, and leave out a
     `{branch}` that holds a `'` (`base-branch.md` § *Writing the name into a command*):
     - GitHub: `gh issue comment {N} --body 'Agent {branch} committed fix. Ready for orchestrator review. Commit: {sha}'`
     - GitLab: `glab issue note {N} --message 'Agent {branch} committed fix. Ready for orchestrator review. Commit: {sha}'`
   - **Normal mode**:
     - GitHub: `gh issue comment {N} --body "Fix committed locally (not yet pushed). Commit: {sha}"`
     - GitLab: `glab issue note {N} --message "Fix committed locally (not yet pushed). Commit: {sha}"`

1. **Delete state file** (remove `.claude/memory/tmp/next-issue-{N}.json`)

1. Tell the user the commit is local and needs to be pushed later
