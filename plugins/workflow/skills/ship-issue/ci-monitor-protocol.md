# Next Issue — CI Monitor Protocol

Companion to `ship-issue/ci-review-protocol.md`, split out of it in #973 when
that file passed its prose budget. It carries monitoring CI checks after the PR
is created, triaging failures, and driving the `ci-fixer` harness. The
multi-cycle PR review loop and finding classification stay in
`ci-review-protocol.md`; filing deferred findings is `deferred-findings.md`.
Load both when the PR opens: the two run side by side (next section).

Environment variables (`LIBRARIAN_CI_WAIT_TIMEOUT`,
`LIBRARIAN_CI_WAIT_MAX_EXTENSIONS`, `LIBRARIAN_CI_INFRA_STEPS`,
`LIBRARIAN_CI_INFRA_RETRIES`) are defined in `ship-protocol.md` § Environment
Variables.

**Two kinds of variable appear below, and the difference is load-bearing.** The
`LIBRARIAN_CI_WAIT_*` pair is read by `scripts/ci-wait-timeout.sh`, which you
**call** — set it and it provably takes effect. The `LIBRARIAN_CI_INFRA_*` pair
is **agent-interpreted**: no script reads it, and it takes effect only because
you honor it while triaging below (#588).

## Run CI and the review together (#1603)

The review harness reads the diff and never reads a CI result, so waiting for
green before each cycle paid one full CI run per cycle for nothing.

<!-- contract: ci-review-concurrent -->

**On every push** (the PR opening, and each step (e) push) start two background
items, each registered with `golem-work.sh` (`golem/background-work.md`): the CI
wait on the pushed SHA, then the review cycle. **Do not wait for CI** before
starting the review. Then act on whichever reports first:

| First to report | Do |
| --- | --- |
| CI green | Note it. The review decides what happens next. |
| CI red | Triage now (step c): fetch logs, classify, re-run an infra flake. **Do not edit**, commit, or start `ci-fixer` until the harness returns, because its reviewers read this working tree. Then fix CI with the cycle's findings, in the **same commit**. |
| Review with fixes to make | Make them, adding a CI failure that is already known. Do not wait for a CI run still in flight: the push supersedes it. |
| Review clean | Wait for CI. Green → step (g). Red → fix and push; that head is unreviewed, so it needs another cycle even after `verdict=stop`. |

**A push supersedes the old head's CI wait.** `TaskStop` that waiter and
`finish` its registry item: pinned to a head the PR no longer has, it would stay
pending to its ceiling. Never act on a result whose `head=` is not the current
one.

**Check before every push to an open PR** that the forge will not merge it by
itself. A resumed session cannot remember whether an earlier one armed it:

```bash
<skill-base-dir>/../../scripts/merge-queue.sh armed {pr}
```

Push on exit `0`. On exit `1`, disarm first (`merge-step.md` step 5; `merged`
means the work already landed). On exit `3`, retry once, then dead-end.
On GitLab `armed` cannot see merge-train membership, so with
`native=gitlab-merge-train` a push to an MR that was, or may have been, put on
the train is a dead-end whatever it prints.

Merging still needs both halves on one head. `scripts/merge-ready.sh` checks
that (`ci-review-protocol.md` step g).

<!-- contract: end-ci-review-concurrent -->

## Monitor CI and remediate failures

Advisory; the `ci-fixer` Workflow harness caps fixes at 3 attempts per check.
Before labeling the issue, optionally monitor CI checks and auto-fix failures.
Ask the user:

- **Wait for CI** — monitor checks and auto-fix failures if possible
- **Skip CI monitoring** — proceed to labeling immediately

At **L3–L4**, do not prompt — ALWAYS wait for CI and auto-fix (proceed
as if the user chose "Wait for CI"). **L1–L2** asks. (The CI-wait is a routine
gate; `<skill-base-dir>/../../scripts/autonomy-resolve.sh gate routine --level {N}`
→ `disposition=auto|human` is the shared source of the L3–L4-auto cutoff, #190.)

If the user chooses to wait:

a. **Poll for check completion** against a wait threshold (so a stuck or
slow CI run never blocks indefinitely):

- **Run the bundled waiter (#1244) — one recipe for GitHub and GitLab.** It is
  the whole poll loop as one plain command: it polls `gh pr checks` every 30 s
  and calls `scripts/ci-wait-timeout.sh` each poll for the
  continue/extend/checkpoint/stop verdict, so the `LIBRARIAN_CI_WAIT_*` ceiling
  (default 45 min) is enforced in code. On a GitLab remote the same command
  hands off to the pipeline waiter (see **GitLab** below). Run it as a
  **`run_in_background` Bash task**, registered as background work
  (`golem-work.sh register monitor "CI wait"` before it, `finish` after;
  `golem/background-work.md`):

  ```bash
  # substitute <skill-base-dir>: next-issue/worktree-safe-recipes.md (#815)
  <skill-base-dir>/../../scripts/ci-wait.sh {pr_or_mr} --level {N} --expect-head {sha}
  ```

  `{sha}` is the commit you just pushed: run `git rev-parse HEAD` as its **own**
  command and paste the literal 40-char value, because a `$(…)` in the recipe is
  refused (#815). **Without `--expect-head` a just-pushed head can pass on the
  previous commit's green checks** (#1271). GitHub's PR head lags the push, so
  the waiter warns once on stderr that the result is unpinned. Every verdict
  prints `head=<sha>`. Merge only that commit, as `merge-step.md` does with
  `--match-head-commit {head}`.
  A repo with an aggregate gate job declares it once in its `librarian.toml`
  (`required_checks = ["Merge gate"]` under `[ci_wait]`; `.claude/ci-wait.yml` is
  deprecated). The waiter reads it from the PR's base branch, so this recipe stays as
  written, and a PR cannot change its own gate (#1870). `--require-check "{name}"`
  (repeatable) and `LIBRARIAN_CI_WAIT_REQUIRED_CHECKS` add more. An unlisted declared
  check is pending, never pass (#1338). Under the PAT fallback below, which
  cannot see check names, a declared check **fails closed at exit 3** (#1347).
  `--allow-unverified-required` accepts the fallback's verdict instead, and
  `required_verified=0` marks it as unchecked. Never merge on `0` as if the gate
  had passed. The file's `allow_unverified_required = true` makes the same choice,
  but only for the file's own names.

  **Tiered CI (#1329).** A repo narrows its PR runs when its base branch has
  CI-tiering settings: run `git fetch origin`, then
  `<skill-base-dir>/../../scripts/ci-tiering.sh --ref 'origin/{base}'`. `{base}` is
  the PR's target (`base-branch.md`, `--pr`); a name holding a `'` is reported, never
  used. No output means the base does not; a non-zero exit is unknown, so report it. Its aggregate gate
  (the first `merge_gate_check:` line, e.g. `Merge gate`, without any quotes around
  the value) is **red on every narrowed run
  by design**: only a full run may satisfy the required check. On every
  review-cycle wait, add `--ignore-check '{merge_gate_check}'` so that red is
  not read as a failure. Keep the single quotes, and write a `'` in the name as `'\''` (#1954).
  Never take the name from the head or the checkout: a PR could name its own failing
  check (#1618). If only they have the settings,
  ignore nothing, and a red gate is a dead-end for a human. Every other check
  still counts, and names match exactly. Never ignore a check for any other
  reason: the excuse exists for this one designed red. The full run is the
  merge step's job (`merge-step.md` § *Full run first*). Do not also require
  the ignored name, by flag or by an exported
  `LIBRARIAN_CI_WAIT_REQUIRED_CHECKS`: that is a usage error (exit 2). Under a
  fine-grained PAT, `--ignore-check` does not lift #1347's fail-closed exit 3
  for a *different* required check.

  **Do not hand-write the loop, and never use `gh pr checks --watch` alone.**
  A loop that reads the check state into a variable (`s=$(gh pr checks …)`)
  is refused in a worktree-isolated session, and `--watch` is accepted but has
  **no ceiling** — it never consults `ci-wait-timeout.sh`, which is the #327
  wedge shape. Read the waiter's exit code and its `key=value` output
  (`result`, `verdict`, `elapsed_min`, `extensions_used`, `ceiling_min`, `head`):

  | exit | Do |
  | --- | --- |
  | `0` | CI green on `head=` — step b. |
  | `1` | A check failed (or was cancelled) — triage in step c. |
  | `5` | The PR **conflicts with its base** (GitHub), so no CI will ever run on this head (#1642). Rebase, then re-wait: *Base conflict* below. Not a CI failure, a review cycle, or a park. |
  | `8` | `checkpoint` (L1–L2 only): prompt — **Cut short** (stop waiting; proceed to labeling, noting CI was still pending) or **Extend** (re-run with `--elapsed-min {elapsed_min} --extensions-used {extensions_used+1}`). |
  | `9` | `stop` at the ceiling — proceed to the completion summary with a STOP note ("CI still pending after `{ceiling_min}` min — not waited further"), mirroring the L3–L4 CI-failure STOP below. |
  | `2` / `3` | Usage error / `gh` failed or hung past `LIBRARIAN_CI_WAIT_POLL_TIMEOUT` (default 60 s per call), or a declared required check the PAT fallback cannot verify (#1347: deterministic, so do not retry). Report it; **never** read it as green. |

  **Base conflict (exit `5`, #1642).** The base moved under the PR and now
  touches the same lines. Let a review harness still in flight return first,
  because its reviewers read this working tree. Then `git fetch origin`,
  `git rebase 'origin/{base}'`, and resolve: usually both sides' lines are kept,
  and the `rebase-agent` handles the mechanical cases. Only a resolution that
  must choose between two contradictory changes is an escalation. Re-run the
  tests covering the resolved files, do the pre-push check above, push with
  `--force-with-lease`, and restart this wait with `--expect-head` on the
  **new** SHA. Whether the finished review still counts is `merge-ready.sh`'s
  call (`--rebased 'origin/{base}'`), not a reason to start a cycle here.

  **Fine-grained PAT (#1272).** `gh pr checks` needs `checks=read`, which only
  GitHub Apps can hold, so a fine-grained PAT gets `Resource not accessible by
  personal access token`. On exactly that refusal the waiter falls back, for
  the rest of the wait, to the **Actions runs** of the PR's **current** head
  SHA (re-resolved every poll), keeping only the latest run per workflow, and
  prints `source=actions` plus one stderr note. Same exit codes; zero runs is
  pending. Limit: Actions workflows only — commit statuses and third-party app
  checks are invisible, so a repo that gates on them passes
  `--require-checks-api` (or `LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API=1`) to keep
  the refusal at exit 3. Exit 3 is never a green; do not report it as one.

  An empty check list counts as pending, not green, because a PR whose
  workflows have not registered yet reports zero checks. L3–L4 extensions are
  auto-granted inside the waiter. Never hang waiting on a prompt at L3–L4. The
  `stop` verdict is a machine timer for **pending CI**, not a human gate — the
  never-time-out rule governs human gates, not this bounded wait.

- **GitLab — the same recipe (#1450).** On a GitLab `origin` (or with
  `--platform glab`), `ci-wait.sh` execs `ci-wait-gitlab.sh` (#1432) with the
  same arguments; stdout, exit codes and the table above are unchanged, with
  `{mr_iid}` as the number. **Every** pipeline for the MR's head sha must pass,
  the latest one per ref, because one push can start both a branch `push`
  pipeline and a `merge_request_event` pipeline, so `head_pipeline` alone can
  pass while the other is red. A merged-results pipeline counts too when its
  merge commit was built from that head (#1451, #1698). A merge-train pipeline
  never counts (#1701). Earlier shas' pipelines are ignored, and no pipeline yet
  is pending. The GitHub-only knobs (`--require-check`, `--ignore-check`,
  `--require-checks-api`, `--allow-unverified-required`, `--repo`, the matching
  env vars, and `required_checks` in either settings file) are a usage error
  (exit 2) there, never silently
  dropped. Exit `3` also covers unparseable `glab` output, a missing field, an
  auth error, and a pipeline list past `LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES`
  pages (default 10). It needs `python3` ≥ 3.11 and exits 3 without it.
  **Never hand-write a `glab` poll loop**: each one hand-rolled so far broke on
  quoting, and one read a parse error as "pending" until the ceiling.

- **Anything else — never a hand-rolled loop (#1433).** The merge commit's
  pipelines (the deploy), container health, an HTTP endpoint, or any
  command-testable condition each have a bounded waiter with this same exit
  contract: see `waiting-on-things.md`.

b. **If all checks pass** (CI green): inform the user and keep the output file.
Green CI is one half of the merge invariant; the merge gate (SKILL.md Step 4)
fires only once the review loop, already running, is also clean on this head.

c. **If checks fail — triage infra-flake vs real regression FIRST**
(classification, not a new retry layer). Before handing anything to
`ci-fixer`, classify each failing check so a known infra/setup flake is not
surfaced as a code regression, and collapse cascade failures to their root
cause:

- **Fetch the failing STEP name and the PR's changed-file set:**

  ```bash
  gh pr checks {pr_number} --json name,state,bucket,link \
    | jq '[.[] | select(.bucket == "fail")]'
  gh run view {run_id} --json jobs \
    --jq '.jobs[] | select(.conclusion=="failure")
          | {job:.name, step:([.steps[] | select(.conclusion=="failure") | .name] | first)}'
  git diff --name-only 'origin/{base}...HEAD'     # the PR's changed files
  ```

- **Classify each failure:**
  - **Likely infra/flake** — the failing step matches a known
    setup/provisioning step (the env-overridable, **agent-interpreted** list
    `LIBRARIAN_CI_INFRA_STEPS`, default
    `Set up Docker Buildx|Checkout|checkout|Login|login|cache|Cache|Set up job`),
    OR the failing job type cannot be affected by the PR's changed files
    (e.g. a Docker `Build` job on a docs/tests-only diff). → **auto-retry
    once**: `gh run rerun --failed`, then re-poll from (a) — `ci-wait.sh` with
    the **same** `--expect-head` — and re-evaluate. The head is unchanged, so
    the waiter's Actions-runs cross-check is what keeps the queued rerun pending
    rather than passing on the carried-over green jobs (#1338);
    escalate only if it **re-fails**. This auto-retry is bounded by
    `LIBRARIAN_CI_INFRA_RETRIES` (default `1`, also agent-interpreted) and is
    INDEPENDENT of — it does not consume or duplicate — the `ci-fixer` 3-attempt
    cap (that cap covers *code* fixes; this covers *re-running* an unchanged
    infra step).
  - **Likely real** — the failing step exercises the change (a test / lint /
    build step touching the diff). → skip the retry; go straight to the
    `ci-fixer` handoff below (today's behavior).

- **Collapse cascade failures.** An aggregation/summary job (e.g.
  `PR Tier > Summarize`) that failed only because an upstream job it depends
  on failed is NOT an independent failure — attribute it to its upstream
  root cause and report it once, under that cause, rather than as a second
  failing check.

- **Degrade gracefully.** If step names or the changed-file set can't be
  fetched (API error, unrecognized step), do NOT hard-fail and do NOT auto-
  retry blindly — fall through to the `ci-fixer` handoff and, when
  autonomous, record an escalate-with-note ("CI triage unavailable —
  classified as real") in the completion summary. Never block shipping on the
  triage step itself.

For any failure classified **real** (or an infra failure that re-failed after
its bounded retry), hand it to the `ci-fixer` Workflow harness, which owns the
code-fix retry loop (hard-capped at 3 attempts per check) and fans independent
checks in parallel under one shared token budget — you no longer track an
iteration counter by hand.

- Collect every failing check into a `checks` array. For each one, grab the
  name and its run-failed logs:

  ```bash
  gh pr checks {pr_number} --json name,state,bucket,link \
    | jq '[.[] | select(.bucket == "fail")]'
  gh run view {run_id} --log-failed 2>&1 | tail -200   # one per failing check
  ```

- **Stage the `ci-fixer` harness**, then **Invoke the `Workflow` tool** on the
  `path=` it prints — **already opted in**, like every harness call this skill
  mandates (`ship-protocol.md` § *Workflow authority*, #637). Same staging
  requirement and same reason as the review harness (#973):

  ```bash
  <skill-base-dir>/../../scripts/harness-stage.sh stage ci-fixer
  # -> path=…  source=…  staged=true|false
  ```

  Run bare, read `path=`, never `eval "$(…)"` (#815). Pass it as `scriptPath`,
  passing
  `args: { checks: [{ name, logs, pr: {pr_number} }, …] }`. The harness runs
  a capped `parse → fix → verify` loop per check and returns
  `{ results: [{ check, fixed, summary, files_changed, remainingFailures, … }] }`.
  **Bound this invocation in wall-time** exactly as the pre-PR review does
  (`pre-ship-validation.md` Step 3.5 b, `LIBRARIAN_WORKFLOW_WALL_TIMEOUT`): the
  `ci-fixer` harness is budget-bounded but not wall-clock-bounded, and a stuck
  fixer agent would otherwise hang the ship (#224). Invoke it as a background
  task — **register it** with `golem-work.sh` (`register workflow`/`finish`;
  runnable recipe in `golem/background-work.md`), since a backgrounded harness is
  the shape #890 measured as a false idle — and, at each poll, **call**
  `${CLAUDE_PLUGIN_ROOT}/scripts/workflow-wall-timeout.sh check`
  with `--elapsed-min <acc> --level {N} --extensions-used <k>` for the stop
  `verdict` rather than
  re-deriving the threshold in prose (#327) — on `stop`, `TaskStop` it. Treat a
  stopped run as **no fix applied** for any check whose result never arrived
  (those `check`s stay red → the dead-end path below), and record a `timed_out`
  STOP note. Agents never push — applying the commits is your job:

  - For each result with `fixed: true`: stage its `files_changed`, then make
    one commit `fix({scope}): {summary}` (`{scope}` per `execute-protocol.md`
    § *Resolving `{scope}`* — never a literal `ci`; the message goes in a file,
    `message-files.md`; combine multiple fixed checks into a
    single commit, and with this cycle's review fixes), `git push`, and go back
    to (a) and to a new review cycle on that head. **Before staging, hard-filter `files_changed` against the
    CI-config denylist** — drop any path matching `.github/workflows/`,
    `.gitlab-ci.yml`, `.github/actions/`, or `*/action.yml`. The `ci-fixer`
    agent is instructed not to touch CI config, but it has tree-wide edit
    access, so enforce it here rather than trusting the guardrail: if a
    result's `files_changed` contains a denylisted path, do NOT stage that
    path, and surface it to the user (autonomous: record as a STOP note in
    the completion summary) as "ci-fixer attempted a CI-config edit
    ({path}) — skipped; manual review required." Never let an automated CI
    fix rewrite the CI definition that gates it.

  - For each result with `fixed: false`: red CI that `ci-fixer` cannot resolve
    is a **dead-end** — the merge invariant forbids merging it at every level,
    L4 included, so **no path merges here**. Emit the **dead-end summary
    template** (`orchestrate/autonomy-levels.md` § *The dead-end summary
    template*) — the three sections *why it's a dead-end* (this CI check is red
    after `ci-fixer` exhausted its cap and the failure exercises the diff, not
    infra), *what was attempted* (the fix attempts + infra-flake triage already
    run, so the human does not redo them), and *options that remain* (e.g. the
    test expectation may be wrong; re-scope; ship-with-failing-CI is NOT an
    option). Surface it on the feed as a `dead-end` event so the orchestrator
    flags it distinctly (message begins `DEAD-END:`). **The check name never goes
    in the command, even in quotes**: it comes from the branch under test, and an
    apostrophe in it ends the string, so the rest runs as shell (#1949).

    If `.claude/tmp/.gitignore` does not exist, `Write` it with the one line `*`.
    Then `Write` this one line to `.claude/tmp/dead-end-notify-{N}.json`. In the
    check name, write each `"` as `\"`, each `\` as `\\`, and each tab or other
    control character as a space: the hook cannot read broken JSON, and would report
    a plain permission gate instead.

    ```json
    {"message":"DEAD-END: CI check {check} red after ci-fixer cap — see summary"}
    ```

    `Write` needs an absolute path, so put the current directory in front. If it
    refuses because an earlier dead-end left the file, `Read` it, then write again.
    Send it only after the write succeeds:

    ```bash
    <skill-base-dir>/../../hooks/golem-notify.sh < .claude/tmp/dead-end-notify-{N}.json
    ```

    Then remove it, in a command of its own:

    ```bash
    rm -f .claude/tmp/dead-end-notify-{N}.json
    ```

    Substitute `<skill-base-dir>` per `next-issue/worktree-safe-recipes.md`
    (#815). The feed's *reader* (the orchestrator) is in the main checkout; its
    **writer — this golem — is isolated**, so the plain spelling is refused here.

    At **L1–L2** additionally ask the user, after presenting the summary: **Fix
    manually now, or ship with failing CI (no merge)?** If fix manually, pause
    then go back to (a); if ship-as-is, push the branch and stop for a human (the
    PR is parked, not merged). At **L3–L4**: do NOT prompt — STOP with the
    dead-end summary folded into the completion summary (see "Completion summary"
    in SKILL.md). In all cases leave the PR parked with `status/pr-pending`, do
    not merge, do not leave the run in a prompting state, and **wait indefinitely
    for the human** — never lapse-and-default (`autonomy-levels.md` § *Standing
    rule*).

    `status/pr-pending` is correct **while** the PR is parked — it is exactly the
    "awaiting merge" signal. Say in the hand-off that it must come **off** once
    the PR eventually lands: the merge happens after this run has exited, so no
    step of ship is left to clean it up and the squash commit closes the issue
    with the label still attached (#654). `/workflow:golem --teardown {N}` owns
    the sweep on a golem run; a human finishing by hand runs
    `gh issue edit {N} --remove-label "status/pr-pending"`
    (GitLab: `glab issue update {N} --unlabel "status/pr-pending"`).
    Under `trailer=Refs` (#1911), or when `{base}` is not the forge's default branch,
    the merge leaves the issue open: say instead to keep the label until it is closed
    (`closing-keywords.md` § *After a merge that leaves the issue open*).

The harness stops on its own once the per-check cap or the shared budget is
reached, so there is no separate "after 3 attempts" step — surface any
still-failing results to the user as above.

**Graceful degradation**: If `gh pr checks` is unavailable or errors,
skip CI monitoring with a note and proceed to labeling. CI monitoring
never blocks shipping.
