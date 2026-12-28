# Next Issue — Reset Points

On-demand companion for `SKILL.md`. Load it when a run is about to suggest a
`/clear`: an L1–L2 run at the end of planning, review or ship. An L3–L4 run
suggests none, so it does not need this file.

Reset points are natural boundaries where the conversation context can be
safely cleared. The state file (with checkpoint) preserves continuity.

| Pipeline Phase      | Reset Mode | Why                                                              |
| ------------------- | ---------- | ---------------------------------------------------------------- |
| After plan approval | Suggest\*  | Exploration context is stale; implementation needs only the plan |
| Between impl. loops | Automatic  | Each loop runs as separate Task invocation (natural boundary)    |
| After review        | Suggest    | Implementation context is stale; shipping needs only the result  |
| After ship          | Required   | Everything is stale; clean slate for next issue                  |
| Context at threshold | Suggest\*\* | Accumulated context now costs ~3x the floor for identical work (#784) |

\*\* **Size-triggered reset (#784).** The rows above are keyed to *phase*; this
one is keyed to *size*, and it can fire at any of them. Run
`scripts/context-budget.sh check <worktree>` at a reset point in a golem or other
long unattended run; on a `handoff` verdict write the checkpoint and end the
session so the resumed one starts at the floor rather than at 400k. It reuses the
`checkpoint` object (`state-format.md`) unchanged — **no new state format**. An **interactive**
session gets a one-line advisory and is never cycled. Full protocol:
`handoff-protocol.md`.

\* **`--ship` fast-path exception**: when `/workflow:next-issue` is invoked with `--ship`
(or `--now`) on an `effort/trivial`/`small` issue, the "After plan approval"
reset is **skipped** — the run chains straight into `/workflow:ship-issue` in the
same context (the small planning footprint does not justify a reset). The
plan-approval gate itself is preserved, and the run never selects L4. For
`effort/medium`/`large` the reset point is unaffected.

\* **L3–L4 exception**: when `/workflow:next-issue` runs at **L3 or L4** (`--level 3`/`4`)
— **every** reset point above is bypassed: the run invokes `/workflow:ship-issue` in the
same turn (via the `Skill` tool) and never reaches the "After plan approval",
"After review", or "After ship" boundaries as distinct resets. The orchestrate
golem launch's `;`-chained `/workflow:ship-issue` is the only resume path if
the turn exits early. Such a run sets `autonomy_level`. The bypass skips the
`/clear` **suggestion** only — the context-budget check still runs at each
`budget-check-site` (`handoff-protocol.md` § *Where the check runs*, #1057). Whether it removes the
**plan-approval gate** is level-driven (see `SKILL.md` § Autonomy Levels): an
**L4** run
(non-critical) auto-passes the plan gate; an **L1–L3** run — including a capped
`severity/critical` — keeps it and pauses at `ExitPlanMode` for human approval
before continuing. (An **L1–L2** run stops at the routine ship gates too, so it
does not reach this in-turn ship handoff.)

\* **Linked-worktree adaptation**: the reset points above are **Suggest** mode
(not skipped) inside a linked worktree — e.g. a `/workflow:golem` run — but the suggestion
is **worktree-aware**. This matters for **any plan-gate-kept L1–L2 run** that
reaches the "After plan approval" reset inside a worktree — most commonly
`effort/medium`/`large` issues (never `--ship`-eligible), but also an
`effort/trivial`/`small` issue run without `--ship`/`--now` (the `--ship`
fast-path is the only thing that skips this reset, and it is opt-in). A bare
`/clear` may return the session
to the **main checkout** and drop the worktree cwd, so the resume instruction
carries an `EnterWorktree` re-entry step before `/workflow:next-issue` (see the Reset
Suggestion Template below). Detect the worktree with the repo-standard idiom
(`git rev-parse --git-dir` != `git rev-parse --git-common-dir`; the same check the
golem nesting guard and `ship-issue/execute-protocol.md` use). The L3–L4 exception
above already bypasses these resets entirely, so the adaptation only applies to a
plan-gate-kept L1–L2 run.

| Orchestrator Action | Reset Mode | Why                                                        |
| ------------------- | ---------- | ---------------------------------------------------------- |
| After each merge    | Suggest    | Agent diff context is stale; next merge is different files |
| After sync          | Suggest    | Mechanical rebase output is noise                          |

## Reset Modes

| Mode          | Behavior                                                              |
| ------------- | --------------------------------------------------------------------- |
| **Suggest**   | Suggest `/clear` with reason; continue if user declines               |
| **Automatic** | Sub-agent/Task boundary = natural context boundary (no action needed) |
| **Required**  | Write checkpoint, stop, require `/clear` + `/workflow:next-issue` to resume    |

## Reset Suggestion Template

When suggesting a reset from the **primary checkout**, use this format:

> Exploration/planning phase complete. Context can be safely cleared — state
> saved to `.claude/memory/tmp/next-issue-{N}.json`. Run `/clear` then
> `/workflow:next-issue` to resume from {next_phase}.

When suggesting a reset from a **linked worktree** (`git rev-parse --git-dir` !=
`git rev-parse --git-common-dir`), a bare `/clear` may drop the worktree cwd, so
use the worktree-aware variant:

> Exploration/planning phase complete. Context can be safely cleared — state
> saved to `.claude/memory/tmp/next-issue-{N}.json`. `/clear` may return you to
> the main checkout — from there, run `/workflow:golem {N}`: it finds
> `.worktrees/issue-{N}`, offers to re-enter it, and resumes from {next_phase}.
> If you are still inside the worktree (golem refuses to nest), run
> `/workflow:next-issue {N}` instead, re-entering first with
> `EnterWorktree({ path: ".worktrees/issue-{N}" })` if the cwd was dropped.

If the user declines, continue normally — the suggestion is advisory.
