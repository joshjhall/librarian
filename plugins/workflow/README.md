# workflow

Part of the [librarian](../../README.md) Claude Code plugin marketplace.

Issue-driven and parallel-automation workflow: pick the next issue, run the
`/workflow:next-issue` → `/workflow:ship-issue` pipeline at a chosen **autonomy level** (L1–L4),
and fan work out across per-issue golems (one issue/branch/worktree/PR each) — on
a host, on bare Linux, or inside a devcontainer.

The autonomy level is the single dial for how much the pipeline decides on its
own: routine gates (push, PR-open, merge-on-green, prune) auto-pass at L3–L4 and
ask at L1–L2; escalation gates (plan approval, a mid-flight fork, a dead-end)
auto-pass at L4 only. It is set with `--level {1,2,3,4}` (the sole autonomy dial;
the old `--autonomous` / `--auto` / `NEXT_ISSUE_AUTONOMOUS` aliases were removed
in #215), and `severity/critical` issues cap at L3. A human gate is never timed
out — it waits indefinitely. See
[`skills/orchestrate/autonomy-levels.md`](skills/orchestrate/autonomy-levels.md)
for the authoritative model.

## First-run setup: authorize golem launch permissions

`/workflow:orchestrate dispatch` launches each worktree golem with a bare
`tmux new-session`. The Claude Code auto-mode classifier **denies** that shape
(`[Create Unsafe Agents]`) until the launch rules are authorized — so on a fresh
host the _first_ dispatch fails at an opaque wall before you ever see the
remediation that `golem-launch.sh preflight` would print. Authorize the three
rules once, before your first dispatch, by adding them to `permissions.allow`:

```jsonc
// in one settings scope's "permissions": { "allow": [ … ] }
"Bash(tmux new-session:*)",
"Bash(tmux ls:*)",
"Bash(tmux kill-session:*)"
```

Pick **one** scope:

- **project-local** — `.claude/settings.local.json` (this repo only)
- **global** — `~/.claude/settings.json` (all repos on this host)

Verify the rules are live in either scope with the bundled self-check:

```bash
${CLAUDE_PLUGIN_ROOT}/scripts/golem-launch.sh preflight
```

It is a no-op when the rules are present and prints the exact rules + scope
choice (exit 3) when they are missing. The plugin never writes these for you —
adding settings is itself permission-gated, so the flow is _suggest + ask, never
write silently_.

**The allow-list does not preempt the classifier (#282).** Authorizing these
rules removes the _allow-list_ denial, but the auto-mode **safety classifier**
(`[Create Unsafe Agents]`) is a **separate gate** that re-evaluates each
`tmux new-session` launch on its own judgment — and it is **non-deterministic**
on this launch shape (the same command can be denied once and approved on
immediate retry). So preflight passing is necessary, not sufficient: if a launch
is still denied with `[Create Unsafe Agents]`, **retry the identical command**
(it typically passes) rather than reaching for a manual paste.

**Why this is a manual step:** a Claude Code plugin's bundled `settings.json`
can only carry the `agent` / `subagentStatusLine` keys, not `permissions.allow`,
so the launch rules must live in a user- or project-level scope. **Devcontainer
users get them automatically** — the `containers` image seeds them into the
default `~/.claude/settings.json` (see
[joshjhall/containers#682](https://github.com/joshjhall/containers/issues/682)),
so this manual step is only for host / bare-Linux installs.

## Skills (11)

**User-directed — the entry points a human invokes:**

- `file-issue` — structured GitHub/GitLab issue creation with auto-labeling; the
  front door to the issue-driven pipeline
- `golem` — run **one** issue end-to-end solo in the current session: an isolated
  worktree, the full `next-issue` → `ship-issue` pipeline, and the adversarial
  pre-PR review (the **Workflow tool** with `ship-issue/workflow.js`) — no
  orchestrator, `tmux`, or containers (#410)
- `orchestrate` — master orchestrator for **2+** issues in parallel: PR-per-golem
  dispatch, status monitoring, cross-PR rebase, and a one-approval integration
  train
- `setup` — guided, re-runnable configuration: detects the repo and host, recommends
  settings with reasons, and writes `librarian.toml` after showing the diff (#1385)

**Supporting / automatic — driven by the entry points or as sub-steps:**

- `next-issue` / `ship-issue` — the issue-driven develop + deliver pipeline that
  `golem` and `orchestrate` drive (usable standalone too)
- `provision-agent` — provision headless agent containers (assumes a
  devcontainer-based setup; see its `SKILL.md`)
- `rebase-generated` / `rebase-imports` / `rebase-lockfile` / `rebase-version`
  — targeted merge-conflict resolvers dispatched during integration

## Agents (3)

`issue-filer`, `ci-fixer`, `rebase-agent`.

(The `issue-writer` agent lives in the
[review-audit](../review-audit/README.md) plugin.)

## Hook

- `hooks/golem-notify.sh` — Notification hook that records each golem's
  permission-gate / idle transitions to the central status feed.

Why the feed is the golem→orchestrator baseline (and how an optional HTTP sink
extends it to container golems) is recorded in
[`docs/adr/0001-golem-event-bus-multi-sink-emission.md`](docs/adr/0001-golem-event-bus-multi-sink-emission.md).

## Bundled scripts (`scripts/`)

The golem/worktree flow runs **without `just`** — these standalone scripts
replace the containers justfile recipes the skills used to call. Skills invoke
them as `${CLAUDE_PLUGIN_ROOT}/scripts/<name>.sh`.

| Script | Purpose |
| --- | --- |
| `worktree-new.sh <N>` | Create a push-ready worktree + branch for issue N |
| `worktree-rm.sh <N\|name>` | Remove a worktree + its branch. An issue number resolves `issue-N` / `<prefix>N`; a bare worktree name (`worktree-rm.sh okf-probe`) resolves the branch from `git worktree list` and deletes it only when merged into `GOLEM_BASE_REF`, so an ad-hoc probe worktree has a supported teardown (#1005). Both modes share the same dirty-tree refusal. Issue mode also removes the issue's review scratch dirs (`~/.cache/librarian-review/<repo-key>/{golem,solo}-N/`, via `review-scratch.sh remove`; a legacy unqualified dir goes only when its saved diff points to this repo, #1472) and its `golem-N.{json,work.jsonl}` status files, best-effort after every refusal (#1166) |
| `golem-status.sh` | Central golem status table + BLOCKED list (TTY-free) |
| `golem-attach.sh <N>` | Attach to issue N's golem (worktree tmux or container) |
| `tracks-runbook.sh render` | Render a banked (`dispatched: false`) track composition as an operator runbook — the preflight command once, then per-lane worktree + launch commands built via `golem-launch.sh print*`, serial remainder, staleness flagged. Never dispatches (#673) |
| `tracks.sh <subcommand>` | The only writer of the orchestrate track plan, `tracks.json`: `init`, `place`, `advance`, `batch`, `note`, `policy`, `status`, `report`, `rebalance`, `suggest-split`. `report` prints the queue trend from PR state (#1645). Each write is validated, atomic and logged. Needs Python 3.11+ (`skills/orchestrate/tracks-cli.md`, #1647) |
| `lane.sh check <N>` / `refill <lane>` / `watch` | For a tracks run: say whether a merged golem is safe to tear down, start a lane's next issue once the finished head is torn down (it deletes nothing itself), and print one line per event of the run. GitHub only. Needs Python 3.11+ (`skills/orchestrate/lane-cli.md`, #1777) |
| `golem-watch.sh` | Stream proactive gate notifications until Ctrl-C |
| `golem-gate-watch.sh` | Gate-detection engine shared by status + watch. Its pane classifiers (`pane_is_*`, API-error reads) live in the sourced fragment `golem-gate-watch-classifiers.sh` (#1109); the prompt-line read (`pane_prompt_line_class`) in a second fragment, `golem-gate-watch-prompt-line.sh` (#1502) |
| `golem-mode-check.sh [--once\|--watch] [--fix]` | Plan-mode drift check for live golems, plus the `verify-send` / `verify-text` confirmed-send subcommands (#659, #974). The free-text relay (`verify_text` and its composer / queued-echo readers) lives in the sourced fragment `golem-mode-check-verify-text.sh` (#1477) |
| `golem-resolve.sh <N>` | Emit a `resolved` feed line to clear a golem's send-keys-resolved plan gate from the BLOCKED list on the next sweep (#422) |
| `golem-token-scrape.sh <worktree>` | Scrape a Mode-2 golem's top-level token count from its newest transcript (deduped by `message.id`), feeding `golem-status.sh`'s frozen-counter signal (#371) |
| `golem-work.sh register\|finish\|list\|count` | The background-work registry (#949): a golem records work that outlives its turn (backgrounded Bash, `Monitor`, `Workflow`) so a liveness read reports it working, not `idle at prompt`. Protocol: `skills/golem/background-work.md` |
| `golem-transcript-liveness.sh <worktree>` | Classify a golem working/background/idle/errored from its newest transcript's top-level `stop_reason`/`isApiErrorMessage` plus the background-work registry — the TTY-free headless fallback tier in `golem-gate-watch.sh`'s liveness sweep (#248, #949). The registry arm is the one signal that reaches a Mode-3 container golem |
| `seed-worktree-trust.sh` | Seed Claude Code workspace trust for a worktree |
| `recover-journal-partials.sh <journal>` | Recover finding-shaped partials from a `TaskStop`-ped review harness's `journal.jsonl` (#224) |
| `review-convergence.sh check …` | Decide whether the review loop has converged or should run another cycle — the ordered rule list that replaced the bare `REVIEW_MAX_CYCLES` counter (#596) |
| `review-engagement.sh <transcript-dir> <result.json>` | Measure each review dimension's tool calls and output tokens from the Workflow transcript and mark a code-reading dimension that answered `findings: []` without investigating as unengaged, so the cycle cannot read clean (#1111) |
| `review-result.sh save …` | Save a review cycle's result to `attempt<k>.json` from Claude Code's own record of the Workflow run, then run `review-engagement.sh` on it. Takes no result content and accepts only a run of the bundled harness, so a golem never writes its own verdict; on any failure it leaves no file and says to rerun the cycle (#1314) |
| `review-route.sh check …` | Decide whether a review cycle needs the full fan-out or the cheap doc-only path — an ordered rule list whose every ambiguity resolves to `full` (#550). Inert until a caller passes its verdict to the harness |
| `ci-wait.sh <pr> --level L [--expect-head SHA] [--require-check NAME]…` | The bounded CI-wait poll loop as one worktree-isolation-safe command: polls `gh pr checks` and calls `ci-wait-timeout.sh` each poll; exits 0 pass / 1 fail / 5 PR conflicts with its base, so no CI will run (#1642) / 8 checkpoint / 9 stop (#1244). Every verdict prints `head=<sha>`; with `--expect-head` a PR head that has not caught up to the push stays pending (#1271). A pass is cross-checked against the head's Actions runs, so a queued `gh run rerun` stays pending, and a declared `--require-check` that is not listed is pending (#1338); a repo declares its gate in `[ci_wait]` of `librarian.toml`, read from the PR's base branch (#1342, #1870). Under the fine-grained-PAT Actions fallback, which cannot see job names, a declared required check fails closed at exit 3 unless `--allow-unverified-required` is given; every verdict prints `required_verified=1\|0\|-` (#1347) |
| `ci-wait-timeout.sh check …` | Decide whether to keep polling pending CI, extend, checkpoint, or stop — mechanizes the `LIBRARIAN_CI_WAIT_*` bound that was prose-only until #588 |
| `workflow-wall-timeout.sh check …` | The same decision for one bounded `Workflow` invocation, over `LIBRARIAN_WORKFLOW_WALL_*` (#327) |
| `ci-full-run.sh <pr> --head SHA (--base REF \| --workflow FILE)` | On a repo with tiered CI, make sure the head about to merge has a passed full run: reuses, joins or re-runs its own `pull_request` run, and cancels an in-flight narrowed one so it can re-run it in full; exits 0 pass / 1 fail / 4 head moved / 5 PR conflicts with its base / 6 no run on the head / 9 still running (#1329, #1456, #1860). [When to run it](skills/ship-issue/merge-step.md) |
| `pr-conflict.sh` | The conflicts-with-base check `ci-wait.sh` and `ci-full-run.sh` share (sourced): two consecutive conflicting reads of the waited-on head are exit 5; `UNKNOWN` keeps waiting (#1642) |
| `threshold-check.sh` | Shared verdict arithmetic behind the two above (sourced) |
| `token-report.sh window\|compare\|reconcile` | Per-model token/cost measurement over the Bifrost gateway's aggregate `/api/logs/stats`, with a reconciliation guard that turns a silently-ignored filter param into a loud failure (#781). Emits the TSV baseline/compare contract; exits `77` when the gateway is unreachable. Output carries fleet spend — use `compare --percent-only` for anything published to this public repo |
| `token-attribute.sh debt\|floor\|growth\|prefix\|bash-class\|attachments\|bash-shape` | The transcript side of the same question (#788): the gateway says HOW MUCH, this says WHERE it went — per-tool re-read debt (result size x turns resident), context-floor decomposition, per-decile growth within a session, spawn prefix distribution, Bash read-vs-mutate, attachment volume, and what kind of Bash output filled the window before the pull request (#1080). Emits the same TSV contract keyed on `(window_start, model)` so its rows join against `token-report.sh window` — **pass the same `--since`/`--until`**, since an unscoped scan spans the whole transcript history and joins against nothing (it warns when you omit them). Every aggregation is grouped per model, so a multi-model window never collapses onto the majority one. Python 3.11+ with NO bash fallback by design — exits `77` rather than degrade. Four transcript-parsing traps (dedup by `message.id`, union blocks across its lines, thinking tokens from `usage`, UTC normalization) are pinned by unit tests in `tests/python/test_token_attribute_engine.py`. Ships as four files: the CLI plus `token_attribute_engine.py` (turn grouping, where the traps live), `token_attribute_reports.py` (six reports) and `token_attribute_shapes.py` (`bash-shape`). The engine reads JSONL through `transcript_records.py`, shared with `delegation-adoption` and `measure-spawn-prefix`, and splits Bash commands with `bash_segments.py` |
| `context-budget.sh check <worktree>` | Report a session's CURRENT context size and an `ok`/`advise`/`handoff` verdict against the derived 175k threshold — the session-length bounding signal (#784). A POINT reading of the newest top-level request, deliberately the opposite of `golem-token-scrape.sh`'s cumulative sum; fails loud rather than returning a silent `0` |
| `librarian-config.sh get <key>\|list\|env` | Read a setting from env, the repo's `librarian.toml`, the system `librarian.toml`, or its default; a config it cannot read is exit 4, never the defaults. Contract and keys: [`docs/librarian-config.md`](docs/librarian-config.md). The scripts load `env` through `librarian-config-env.sh` (#1388) |
| `librarian-setup.sh detect\|plan\|apply\|forge-commands` | The script behind `/workflow:setup`. `detect` and `plan` only read. `apply` writes the two `librarian.toml` files, and only the change whose `digest=` `plan` printed. `forge-commands` prints `gh` or `glab` commands for missing rules and never runs them. Needs Python 3.11+ (#1385) |
| `merge-policy.sh check --head SHA --base REF` | Must a human merge this commit? Exit 1, with the paths, when it touches a `review.human_merge_paths` entry of the base's `librarian.toml`. `merge-ready.sh` and `merge-queue.sh arm` obey it at every level (#1387). `match --toml FILE --paths FILE` answers the same without a clone, for `merge-when-green.sh` (#1898) |
| `delivery-policy.sh routes\|merge-method --base REF` | Which delivery routes the base's `commit.default_branch` allows, and how to merge a PR by its `merge.method`. Exit 1, naming both, when the forge does not allow that method (#1386) |
| `base-ref.sh [--pr N]` | The branch the work is compared with and lands on: the PR's target with `--pr`, else `branch.base_ref`, else `origin`'s default branch. Prints nothing and exits non-zero when it cannot tell (#1928) |
| `closing-keywords.sh policy\|check --base REF` | Whether the base's `merge.closing_keywords` lets a merge close issues, and which trailer to write. `check` exits 1, naming each commit, PR text or linked issue that would close one where that is forbidden (#1911). `policy --toml FILE` and `match --texts FILE` answer without a clone, for `merge-when-green.sh` (#1931) |
| `merge-policy-drift.sh check --base REF` | Warn when GitHub's rulesets lack a rule from `review.expected_rules`, or let this token bypass it. Never blocks (#1387) |
| `ci-tiering.sh --ref REF\|--checkout DIR` | Print a repo's CI-tiering settings, from `[ci_tiering]` in `librarian.toml` and the deprecated `.claude/ci-tiering.yml`. No output means the repo does not tier its CI; settings it cannot use are exit 4 (#1388) |
| `config.sh` | Shared env-overridable config + `repo_root` helper (sourced) |

### Bare repositories

A bare repo is its own root (#1585): issue N of `srv/a.git` lives in
`srv/a.git/.worktrees/issue-N`, so sibling bare repos share no worktree path,
session name or scratch directory. A bare repo named by a `.git` file beside it
(`hub/.bare` plus `hub/.git`) keeps `hub` as its root.

With git's `safe.bareRepository=explicit`, `worktree-new.sh` and `worktree-rm.sh`
stop with git's own error on a plain bare repo, before they change anything
(#1608).

Before #1585 the root was the parent, `srv`. The scripts do not use a worktree
you placed there by hand. `worktree-rm.sh` refuses to tear it down, removes
nothing, and prints the commands that move it (#1595). Move it once:

```bash
mkdir -p /srv/a.git/.worktrees
git -C /srv/a.git worktree move /srv/.worktrees/issue-N /srv/a.git/.worktrees/issue-N
```

Git cannot move a worktree with an initialized submodule. Save any work in it,
unpushed commits inside the submodules included, remove it yourself, then re-run
`worktree-rm.sh`.

Status files (`srv/.worktrees/.status`) are not moved. Finish or relaunch any
golem that was running across the upgrade. Files the scripts read from the root
move by hand too: `srv/.golem/post-remove` (or name it in
`GOLEM_POST_REMOVE_HOOK`) and anything in `GOLEM_WORKTREE_LOCAL_FILES`.

A checkout made with `--separate-git-dir` follows the same rule: its root is the
git directory (`store/x.git`, before #1585 `store`), never the checkout. Keep its
root-relative files there.

### Configuration

Set any of these as an environment variable, or by its key in `librarian.toml`. The
environment wins. [docs/librarian-config.md](docs/librarian-config.md) says which
file each key belongs in and what a value may be.
[docs/merge-settings.md](docs/merge-settings.md) explains the merge settings.

<!-- BEGIN GENERATED config keys: edit librarian-config.keys.tsv, then `just gen-config-docs` -->

| Variable | `librarian.toml` key | Default | Meaning |
| --- | --- | --- | --- |
| `GOLEM_WORKTREE_DIR` | `worktree.dir` | `.worktrees` | Directory holding per-issue worktrees, relative to the repo root |
| `GOLEM_STATUS_DIR` | `worktree.status_dir` | none | Directory holding golem status files and `feed.jsonl`; unset means `.status` inside `worktree.dir` |
| `GOLEM_WORKTREE_LOCAL_FILES` | `worktree.local_files` | `.env .claude/settings.local.json` | Gitignored files copied into a new worktree |
| `GOLEM_BASE_FETCH_TIMEOUT` | `worktree.base_fetch_timeout` | `30` | Limit in seconds on fetching the base ref before a worktree forks |
| `GOLEM_RENAME_TIMEOUT` | `worktree.rename_timeout` | `30` | Limit in seconds on moving a stuck worktree aside |
| `GOLEM_POST_REMOVE_HOOK` | `worktree.post_remove_hook` | none | Program run after a worktree is removed; unset means `.golem/post-remove` in the main checkout, if there is one |
| `GOLEM_POST_REMOVE_HOOK_TIMEOUT` | `worktree.post_remove_hook_timeout` | `300` | Limit in seconds on that program |
| `GOLEM_CARGO_CACHE_DIR` | `cache.cargo_dir` | `/cache/target` | Root of the per-worktree Rust build directories; a path that does not exist turns them off |
| `GOLEM_UV_CACHE_DIR` | `cache.uv_dir` | `/cache/venv` | Root of the per-worktree Python virtualenvs; a path that does not exist turns them off |
| `GOLEM_MODEL` | `golem.model` | none | Model a golem runs on; unset inherits the session default |
| `GOLEM_LEVEL` | `golem.level` | `4` | Autonomy level a golem launches at |
| `GOLEM_BRANCH_PREFIX` | `branch.prefix` | `feature/issue-` | Prefix of an issue branch name |
| `GOLEM_BASE_REF` | `branch.base_ref` | `origin/main` | Ref that new worktree branches fork from, and the branch that shipping compares with and delivers to. Unset, shipping uses `origin`'s default branch, but new worktrees still fork from `origin/main`: a repo whose default branch is not `main` must set this first. Before a PR exists, a change counts once it is on that branch |
| `GOLEM_EVENT_SINKS` | `events.sinks` | none | `http(s)://` endpoints each golem event is POSTed to, besides `feed.jsonl`; the variable also accepts commas. An event can quote a permission request, so list only endpoints you control |
| `GOLEM_EVENT_SINK_TIMEOUT` | `events.sink_timeout` | `2` | Limit in seconds on each of those POSTs |
| `GOLEM_EVENT_LISTEN_ADDR` | `events.listen_addr` | `127.0.0.1` | Address `golem-event-listener.sh` binds |
| `GOLEM_EVENT_LISTEN_PORT` | `events.listen_port` | `8787` | Port it binds |
| `GOLEM_EVENT_MAX_BODY` | `events.max_body` | `65536` | Largest request body in bytes it accepts |
| `GOLEM_BLOCK_TTL` | `watch.gate_ttl` | `3600` | Seconds a gate in the feed counts as current |
| `GOLEM_WATCH_INTERVAL` | `watch.poll_interval` | `5` | Seconds between polls of the `--stream` modes of `golem-gate-watch.sh` |
| `GOLEM_STALL_THRESHOLD` | `watch.stall_threshold` | `1200` | Seconds without progress before a golem is reported as possibly stalled |
| `GOLEM_HEARTBEAT_INTERVAL` | `watch.heartbeat_interval` | `60` | Seconds between polls of the liveness stream |
| `GOLEM_LIVENESS_SUMMARY_INTERVAL` | `watch.summary_interval` | `900` | Seconds between the liveness stream's summary lines; 0 turns them off |
| `GOLEM_SWEEP_INTERVAL` | `watch.sweep_interval` | none | Seconds between `golem-status.sh --watch` sweeps; unset means the autonomy level decides |
| `GOLEM_WORK_MAX_AGE` | `watch.work_max_age` | `3600` | Seconds before a registered background task counts as leaked |
| `GOLEM_INBOX_WAIT` | `inbox.wait` | `300` | Seconds one `golem-inbox.sh consume` call waits for an answer; keep it under the Bash tool's 600 |
| `GOLEM_INBOX_POLL` | `inbox.poll` | `3` | Seconds between its reads |
| `GOLEM_MODE_FIX_ATTEMPTS` | `mode_check.fix_attempts` | `3` | Keystrokes `golem-mode-check.sh --fix` sends one golem before it escalates |
| `GOLEM_MODE_CHECK_INTERVAL` | `mode_check.interval` | `60` | Seconds between `golem-mode-check.sh --watch` polls |
| `MERGE_QUEUE_MAX_ATTEMPTS` | `merge.max_attempts` | `3` | Rebases tried when the base branch moves during a merge |
| `MERGE_QUEUE_LOCK_MAX_AGE` | `merge.lock_max_age` | `7200` | Seconds before another golem may take over the merge lock |
| `MERGE_QUEUE_WAIT` | `merge.lock_wait` | `300` | Seconds one `merge-queue.sh acquire` call waits for the lock; keep it under the Bash tool's 600 |
| `MERGE_QUEUE_UNKNOWN_POLLS` | `merge.unknown_polls` | `3` | Extra reads while GitHub has not yet computed whether a PR can merge |
| `MERGE_QUEUE_UNKNOWN_SLEEP` | `merge.unknown_sleep` | `3` | Seconds between those reads |
| `LIBRARIAN_MERGE_TIMEOUT` | `merge.timeout` | `120` | Limit in seconds on one merge call of `merge-when-green.sh` |
| `LIBRARIAN_CI_WAIT_TIMEOUT` | `ci_wait.timeout` | `15` | Minutes to wait for CI before the wait is extended or put to a human |
| `LIBRARIAN_CI_WAIT_MAX_EXTENSIONS` | `ci_wait.max_extensions` | `2` | Extra intervals of that length granted at L3 and L4 |
| `LIBRARIAN_CI_WAIT_POLL_TIMEOUT` | `ci_wait.poll_timeout` | `60` | Limit in seconds on one `gh` or `glab` call of the CI wait |
| `LIBRARIAN_CI_FULL_RUN_POLL_TIMEOUT` | `ci_wait.full_run_poll_timeout` | `60` | Limit in seconds on one `gh` call of `ci-full-run.sh` |
| `LIBRARIAN_WAIT_PROBE_TIMEOUT` | `ci_wait.probe_timeout` | `30` | Limit in seconds on one probe of the other `wait-*.sh` scripts and `merge-when-green.sh` |
| `LIBRARIAN_WORKFLOW_WALL_TIMEOUT` | `workflow.wall_timeout` | `20` | Minutes one Workflow run gets before it is extended or put to a human |
| `LIBRARIAN_WORKFLOW_WALL_MAX_EXTENSIONS` | `workflow.wall_max_extensions` | `1` | Extra intervals of that length granted at L3 and L4 |
| `LIBRARIAN_REVIEW_ROUTE` | `review.route` | `auto` | `auto` lets a documentation-only diff take the cheap review; any other value always runs the full one |
| `LIBRARIAN_REVIEW_ROUTE_MAX_LINES` | `review.route_max_lines` | `2000` | Diff lines above which the cheap review is refused |
| `REVIEW_CONVERGENCE_SURFACE_RATIO` | `review.surface_ratio` | `50` | Percent of the previous cycle's reviewed lines that a cycle with no findings must cover to count as converged |
| `REVIEW_MAX_ATTEMPTS` | `review.max_attempts` | none | Ceiling on review attempts, including ones that produced no review; unset means twice the cycle cap |
| `TOKEN_REPORT_TIMEOUT` | `token_report.timeout` | `30` | Limit in seconds on each `token-report.sh` request |
| `TOKEN_REPORT_RECONCILE_PCT` | `token_report.reconcile_pct` | `0.5` | Percent by which per-model request counts may differ from the total; a string, such as `"0.5"` |
| `CONTEXT_BUDGET_THRESHOLD` | `context_budget.threshold` | `175000` | Context size in tokens at which a golem hands off to a fresh session (#784, #1056) |
| `CONTEXT_BUDGET_FLOOR` | `context_budget.floor` | `104000` | Tokens a fresh golem session costs before it does anything, which is the price of a handoff (#1056) |
| `LIBRARIAN_TRUSTED_ROOTS` | `repo.trusted_roots` | none | Directories whose checkouts are read whoever owns them |

<!-- END GENERATED config keys -->

These have no `librarian.toml` key
([why](docs/librarian-config.md#settings-that-stay-in-the-environment)):

| Variable | Default | Meaning |
| --- | --- | --- |
| `GOLEM_ORCHESTRATOR` | (unset ⇒ `CLAUDE_CODE_SESSION_ID`, then none) | This orchestrator's owner id. `golem-launch.sh` stamps it on each golem, and writes on a golem it does not match are refused (#1360, `skills/orchestrate/ownership-protocol.md`). Pin it at orchestrate start, since `/clear` can change the session id |
| `GOLEM_PANE_SCROLLBACK_LINES` | `100` | Scrollback depth captured for the multi-question-form glyph scan **only** (#1010); deliberately separate from `GOLEM_PANE_ERROR_LINES` so widening one does not retune the other |
| `CLAUDE_PROJECTS_DIR` | `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects` | Base dir of per-project session transcripts. Every script that reads a golem's transcript looks under it (`transcript-dir.sh`, `transcript_dirs.py`) |
| `BIFROST_URL` | (unset — **required**) | Bifrost gateway **admin API root** for `token-report.sh`. No default by design: AC5 forbids a hardcoded hostname, and the plausible guess is wrong — `ANTHROPIC_BASE_URL` addresses the _proxy_ path, whose `/api/logs/stats` returns the web UI's HTML with HTTP 200. Unset ⇒ exit `2` (usage), distinct from `77` (unreachable) |

An override set in the launcher's environment still reaches golems.
`golem-launch.sh` stops only what `config.sh` fills in, the **defaults** and the
values from `librarian.toml`, from reaching tmux (#1125). Before that fix, the launch that started a tmux server
froze those defaults into the server's global env, where they outlived every
plugin update. A long-lived server can still hold such stale values, for
example the pre-#1056 `CONTEXT_BUDGET_FLOOR=91000`. Check with
`tmux show-environment -g`, and clear a stale one with
`tmux set-environment -g -u <VAR>` or restart the server.

A golem's session runs its payload as `sh -c`, which reads no shell init file,
so its `PATH` is the tmux server's global env, not your `~/.zshenv` or
`config.fish` (#1176). If a long-lived server was started without `claude` on
its `PATH`, the golem exits with `command not found` and its pane closes.
`golem-launch.sh launch` warns before dispatching when it predicts this. Fix it
with `tmux set-environment -g PATH "<dir-of-claude>:$PATH"`, or restart the
server from a shell that has `claude`.

`golem-launch.sh` hands a resolved `ANTHROPIC_AUTH_TOKEN` to a golem through an
owner-only (0600) file. The golem's session sources the file and deletes it
before `claude` starts, so the token never appears in a process's argv (#1153).
Earlier versions passed it as `tmux new-session -e ANTHROPIC_AUTH_TOKEN=…`
instead. When that launch started the tmux server, the token stayed in the
server's argv for the server's whole lifetime, and any local user could read it
with `ps`. A launcher that had inherited the token also froze it into the
server's global env. Upgrading the plugin does not fix a server that is already
running. **After upgrading, restart the tmux server once no golem is running**
(`tmux kill-server`). To check a live server, run
`ps -o args= -p "$(pgrep -x tmux | head -n 1)"` and
`tmux show-environment -g ANTHROPIC_AUTH_TOKEN`.

The variables above are read by the bundled shell scripts. The ones below are
**skill-level tunables** for the `ship-issue` skill. One that also appears in the
first table above can be set in `librarian.toml` too. They are documented in that skill's "Environment
Variables" section.

### Skill-level tunables (`ship-issue`)

This is a quick reference; the skill's "Environment Variables" section is
authoritative and documents the same vars in the same order. The review these
tunables govern is the **Workflow tool** with `ship-issue/workflow.js`
(`ship-issue` Step 3.5 item 6) — the cycle caps and token ceilings below are
harness parameters, so they have no meaning for a hand-rolled substitute.

**How a tunable takes effect differs by row, and the "Read by" column says
which** (#588). A **helper-backed** var is read by a bundled script the skill
calls, so setting it provably applies. An **agent-interpreted** var is read from
the environment by the shipping agent itself while it works: it is operator
intent passed into a prompt, it takes effect insofar as the agent honors it, and
you cannot verify from outside that it took. That is deliberate where the
decision it feeds is a judgment rather than arithmetic — but it is a real
difference in guarantee, so it is stated per row rather than left to be
inferred. `tests/lint-env-var-drift.sh` keeps the agent-interpreted rows' stated
defaults consistent across every file that states them, and flags any new
prose-only variable.

| Variable | Default | Read by | Meaning |
| --- | --- | --- | --- |
| `PRE_REVIEW_STRICT` | _unset_ | agent | `true` blocks PR creation on HIGH-certainty pre-review findings |
| `REVIEW_MAX_CYCLES` | `5` | agent | Hard ceiling on post-PR adversarial review cycles (the review action's cut-short/extend lever). No longer the stop _signal_ — the convergence predicate below decides when reviewers have run out of material, and this guarantees termination when it has not fired. Raised from `3` in #596: #533's only blocking finding of a 26-cycle batch arrived in cycle 4 |
| `REVIEW_CONVERGENCE_SURFACE_RATIO` | `50` | `review-convergence.sh` | Percent of the previous cycle's reviewed surface at which a zero-finding cycle counts as real convergence. Below it the zero is uninformative and the loop continues (#568 returned zero on a test-only delta, then found a 0.88-certainty defect). Only ever **adds** cycles, so it cannot weaken the merge invariant |
| `REVIEW_TOKEN_CEILING` | _unset_ | agent | Opt-in output-token ceiling for **one** review cycle (`args.tokenCeiling`); unset ⇒ unbounded (the default). Hitting it degrades the cycle like budget exhaustion (`clean` forced false) — never a false clean, but that forces another cycle, so a ceiling set **below** actual output costs more than none and can dead-end the PR. Size it from the `token_report` each cycle returns, not a guess |
| `REVIEW_MAX_ATTEMPTS` | `2 × REVIEW_MAX_CYCLES` | `review-convergence.sh` | Absolute ceiling on review **attempts**, as opposed to `REVIEW_MAX_CYCLES`'s ceiling on cycles that produced a review. A cycle whose harness died before any dimension ran (rule `C0b-no-signal`), or a clean narrow cycle when `--attempt` is passed (`C3-narrow-zero`, #1120), does not charge the cycle cap, so this is what still guarantees termination when the harness keeps crashing (#616). Must be ≥ `REVIEW_MAX_CYCLES`, or the cycle cap is unreachable — the helper fails loud rather than clamping |
| `LIBRARIAN_REVIEW_ROUTE` | `auto` | `review-route.sh` | Set `full` to disable doc-only review routing (#550) and always run the complete fan-out. Any value but `auto` reads as `full`, so a typo disables the optimization rather than enabling it |
| `LIBRARIAN_REVIEW_ROUTE_MAX_LINES` | `2000` | `review-route.sh` | Diff-line ceiling above which the cheap path is refused even for a doc-only diff. Can only ever force `full`, never produce `cheap` |
| `LIBRARIAN_CI_WAIT_TIMEOUT` | `15 min` | `ci-wait-timeout.sh` | CI-wait threshold; at the checkpoint, prompt cut-short/extend (at L3–L4: auto-extend up to `LIBRARIAN_CI_WAIT_MAX_EXTENSIONS` times then stop). A machine timer for _pending CI_, not a human gate — the never-time-out rule governs human gates, not this bounded wait |
| `LIBRARIAN_CI_WAIT_MAX_EXTENSIONS` | `2` | `ci-wait-timeout.sh` | L3–L4 only: extra `LIBRARIAN_CI_WAIT_TIMEOUT` intervals before giving up on pending CI (no hang) |
| `LIBRARIAN_CI_WAIT_POLL_TIMEOUT` | `60 s` | `ci-wait.sh` | Max seconds for one `gh` call in the CI-wait loop; past it the wait fails loud (exit 3) rather than hang |
| `LIBRARIAN_CI_WAIT_REQUIRED_CHECKS` | unset | `ci-wait.sh` | Comma-separated check names that must be listed before CI can pass (same as repeated `--require-check`), e.g. an aggregate `Merge gate` job; an unlisted one is pending, never pass (#1338) |
| `LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED` | `0` | `ci-wait.sh` | `1` = same as `--allow-unverified-required`: under the PAT Actions fallback, judge a wait with declared required checks by workflow runs instead of failing at exit 3; the result prints `required_verified=0` (#1347) |
| `[ci_wait]` `required_checks`, `allow_unverified_required` in the repo's `librarian.toml` | absent | `ci-wait.sh` | The repo's own declaration, read from the PR's base branch and added to the names above ([rules](docs/librarian-config.md#the-checks-a-ci-wait-requires)). The deprecated `.claude/ci-wait.yml` is still read, with a notice (#1342, #1870) |
| `LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API` | `0` | `ci-wait.sh` | `1` disables the fine-grained-PAT fallback to Actions runs (same as `--require-checks-api`), for repos gating on external status checks |
| `LIBRARIAN_WORKFLOW_WALL_TIMEOUT` | `20 min` | `workflow-wall-timeout.sh` | Max wall-time for a single `Workflow` invocation (review fan-out, `ci-fixer`) before a checkpoint; at L3–L4 auto-extend up to `LIBRARIAN_WORKFLOW_WALL_MAX_EXTENSIONS` then `TaskStop` and proceed with recovered partials. Bounds a spinning agent the token budget can't (#224); a timed-out cycle is partial, never `clean` |
| `LIBRARIAN_WORKFLOW_WALL_MAX_EXTENSIONS` | `1` | `workflow-wall-timeout.sh` | L3–L4 only: extra `LIBRARIAN_WORKFLOW_WALL_TIMEOUT` intervals a hung `Workflow` invocation gets before it is stopped (no hang) |
