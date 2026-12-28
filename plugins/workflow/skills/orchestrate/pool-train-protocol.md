# Orchestrate — Pool & Train Protocol

Companion to `orchestrate/SKILL.md`. Load before **Phase P** (worker pool) or
**Phase T** (integration train). Phase D dispatches a fixed set of golems once;
Phase P turns that set into a fixed-size self-refilling pool, and Phase T lands a
batch of their green PRs with one approval. The pool feeds work in; the train
lands it.

Phase T's step-by-step moved to **`train-protocol.md`** in #973, when this file
passed its prose budget; this one carries Phase P.

## Phase P — Worker Pool

Phase D dispatches a fixed **set** of golems once. Phase P turns that set into a
fixed-size **pool**: maintain up to **N** concurrent golems, and whenever a slot
frees (a golem's PR merges and its worktree is pruned), automatically pull the
next non-colliding issue from the backlog into a **fresh** worktree — until the
backlog is empty and all slots are idle. The key property is a **bounded
worktree footprint** (≤ N worktrees → bounded disk / container load) with
continuous throughput, plus a clean **drain** off-switch so the operator can
reset orchestrator context or restart services without losing in-flight work.

The pool pairs with Phase T: the **pool feeds work in**, the **train lands it**.

**Pool state** lives in `.worktrees/.status/pool.json` (schema:
`schemas/pool-status.schema.json`). It is **authoritative for operator policy**
— the pool `size` and the `queue` state — and a display cache for everything
else (PR + issue-label state stay authoritative for golem liveness):

```json
{ "size": 3, "queue": "accepting", "slots": [ … ], "backlog_depth": 7 }
```

`queue` is a three-state policy: `accepting` (refill a free slot from the
backlog), `draining` (stop refills, let in-flight golems finish to idle — a
one-way wind-down), `paused` (freeze refills without draining; resumable).

### Refill loop

The pool advances **on each Phase M monitor sweep** (no background daemon — the
sweep cadence is the clock). Since #485 made the rolling sweep **opt-in** (the
default monitor surface is the event-driven push gate-watch, which fires only on
gate transitions — never on "PR merged / slot freed"), a live pool **must arm a
periodic cadence** for refill to advance: the opt-in `golem-status.sh --watch`
sweep, or an equivalent `CronCreate` `/workflow:orchestrate status` render (see
`monitor-protocol.md` § Loop → the Worker-Pool exception). Without it the pool
never detects a freed slot:

1. **Free slots.** The Phase M sweep already detects merged PRs. For each merged golem,
   `${CLAUDE_PLUGIN_ROOT}/scripts/lane.sh check {N}`; on exit 0 only, `scripts/worktree-rm.sh
   {N}`. That frees a slot (GitLab: `lane-cli.md` § GitLab; a lane's golem:
   `tracks-protocol.md` § Lane-aware serial refill, step 4).

1. **Refill decision.** If `pool.queue == "accepting"` **and** a slot is
   free **and** the backlog is non-empty, compute the refill plan. Gather:

   - **in-flight** golems with their changed files (`gh pr view <N> --json files`
     for golems with a PR; the issue's `## Affected Files` section otherwise),
   - the **backlog** — the next issues in `next-issue` priority order
     (`state-format.md` § Priority Ordering, status-label-excluded), each with
     its predicted files (issue `## Affected Files` + `component/*` labels).

   Stage the harness (`${CLAUDE_PLUGIN_ROOT}/scripts/harness-stage.sh stage
   orchestrate`, #973) and invoke the Workflow tool on its `path=` with:

   ```text
   args: {
     mode: "pool",
     pool:     { size: <N>, queue: "<state>" },
     inflight: [{ issue, golem, branch, files: [<paths>] }, …],
     backlog:  [{ issue, files: [<predicted paths>] }, …],

     // OPTIONAL — lane-aware serial refill (when tracks are active). Omit both
     // for a plain flat pool (behavior unchanged).
     tracks:    [{ lane, queue: [{ issue, files: [<paths>] }, …] }, …],
     laneSlots: [<lane index per free lane slot this sweep>, …],
   }
   ```

   The harness is **pure computation** — it never dispatches, merges, or pushes.
   It returns `pool` = `{ free_slots, picks, held, held_slots, excess }`:

   - **`picks`** — the issues to dispatch into free slots, each predicted to
     collide with **neither** an in-flight golem **nor** an earlier pick (keeps
     #602's merge train conflict-light). **Lane-scoped when `tracks`/`laneSlots`
     are supplied** (each freed lane's next queued issue, then a global-priority
     fill for untagged / exhausted-lane slots); flat priority order otherwise.
   - **`held`** — candidates skipped this sweep on a predicted file overlap
     (with the colliding reason). A slot is held (left idle) rather than filled
     with a guaranteed-colliding pick when only colliding candidates remain.
   - **`excess`** — golems beyond `size` after a `pool <N>` shrink. **Report
     them to drain — never kill a golem.**

1. **Dispatch each pick** exactly as Phase D: `${CLAUDE_PLUGIN_ROOT}/scripts/worktree-new.sh {N}` then
   `${CLAUDE_PLUGIN_ROOT}/scripts/golem-launch.sh launch {N} --level {L}` (one
   standalone `tmux new-session` per pick — never a `for`-loop wrapper; see
   Phase D step 4), passing the pool run's chosen level `{L}` (omitted →
   defaults to 4), in a fresh worktree golem. Update `pool.json` `slots` /
   `backlog_depth`.

1. **Repeat** until the backlog is empty and every slot is idle.

### Controls (mid-flight Surface commands)

These flip `pool.json` policy; the next sweep's refill honors it. They are also
exposed as `/workflow:orchestrate` invocations (see the table in SKILL.md):

- **`pool <N>`** — set the pool size live. **Grow** → free slots appear and the
  next sweep fills them. **Shrink** → the now-`excess` golems are left to
  **drain** (finish their PRs), never killed; the footprint settles at the new N.
- **`drain`** — set `queue = "draining"`. Refills stop; in-flight golems run
  to completion and the pool idles. Use before a context reset / service restart
  / end of day. One-way intent (re-enable with `resume`).
- **`pause`** — set `queue = "paused"`. Freeze refills without draining
  (slots are held open, not wound down).
- **`resume`** — set `queue = "accepting"`. Re-enable refills; the next sweep
  fills any free slot.

`${CLAUDE_PLUGIN_ROOT}/scripts/golem-status.sh` surfaces the pool line — size, slots in use, backlog depth, and
the `queue` state — above the golem table.

**Tracks** (composition, lane-aware serial refill, the setup flow, `--runbook`): [`tracks-protocol.md`](tracks-protocol.md).

## Phase T — Integration Train

**Companion file**: `train-protocol.md` (load before this phase) carries the
full integration-train protocol — batch authorization, merge order, the
merge → rebase → merge loop, and the CI-subset policy.

The pool above feeds work in; the train lands it. Land a **batch** of
already-green, already-approved PRs with **one up-front authorization** instead
of one human gate per merge/rebase/push.

**Own golems only.** Before the pool hands a golem's PR to a rebase (Phase R) or a
merge (this phase), run the guard for that action:

```bash
${CLAUDE_PLUGIN_ROOT}/scripts/golem-owner.sh require {N} --action rebase
${CLAUDE_PLUGIN_ROOT}/scripts/golem-owner.sh require {N} --action train-merge
```

On any non-zero exit, or a guard that cannot run, leave that PR out
(`ownership-protocol.md`).
