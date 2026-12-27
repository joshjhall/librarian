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
   {N}`. That frees a slot (GitLab: `lane-cli.md` § GitLab; a lane's golem: § Lane-aware serial refill, step 4).
   Own golems only: before a rebase or merge run `${CLAUDE_PLUGIN_ROOT}/scripts/golem-owner.sh require {N}` with
   `--action rebase` or `--action train-merge`; any non-zero exit or a guard that cannot run = stop.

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

### Track composition (`mode: "tracks"`)

Where the flat pool refills from **global** priority, **tracks** pre-partition the
backlog into 2–4 ordered **lanes** run serially, so within-track collisions are
moot and cross-track collisions were minimized up front. Composition is the
**pure-computation `tracks` mode of `workflow.js`** (mirroring `pool` / `train` —
no poll, no I/O, no dispatch). It is the first step of the setup flow
(`autonomy-levels.md` § "The setup flow"): **propose** these tracks, **approve**
them, choose the **autonomy level**, then **dispatch** one golem per track head.

Call it with the same priority-ordered backlog the pool uses (each issue with its
predicted files — `## Affected Files` + `component/*` labels — **and its
build-order `deps`**):

```text
args: {
  mode:       "tracks",
  backlog:    [{ issue, files: [<predicted paths>], deps: [<issue#>] }, …],  // next-issue priority order
  trackCount: <2..4>,   // desired lanes (clamped; default 3)
  trackSize:  <3..5>,   // max issues per lane (clamped; default 5)
}
```

**Build order first, file-overlap second (issue #462).** Composition is a
**two-level sort**: dependency clusters are honored as a *hard* constraint, then
file-overlap is minimized *among peers*. Dependencies are **directed and
semantic** — an issue A that `Depends on` B may share *zero* files with B (a
Workflow harness depending on an agent definition, an API consumer depending on a
new endpoint) — so a file-overlap-only composer can neither see the edge nor
orient it, and would dispatch a dependent as a track head with its dependencies
**unbuilt** (the golem then escalates "depends on unbuilt #A/#B" and the lane is
dead on arrival). The `deps` array carries that edge into the pure composer.

**The setup flow supplies `deps`** — it already fetches each backlog issue for
`## Affected Files`, so it parses the dependency signal in the same pass and
attaches it as `deps: [<issue#>]` (issue numbers this issue must be **built
after**). Reuse the blocked-by detection from `next-issue/dependency-queue.md` §
Blocked-by Exclusion: a `Depends on #N` / `Blocked by #N` body reference
(case-insensitive) or a native GitHub `blockedBy` relationship. Only in-backlog
references form a cluster edge; a dep pointing at a closed / out-of-backlog issue
is dropped and surfaced in `rationale`. `composeTracks` itself stays **pure**
(no I/O) — it never parses issue bodies; it consumes the `deps` the setup flow
already resolved.

It returns `tracks` = `{ tracks, deferred, cross_track_overlap, rationale }`:

- **`tracks`** — the composed lanes: `[{ lane, issues: [<ordered>] }]`. Each
  lane's `issues` are in **serial execution order** (issue k+1 dispatches after
  issue k's PR merges). Composition first groups issues into **dependency
  clusters** (weakly-connected components over the `deps` edges) and orders each
  cluster **topologically** — a dependency always precedes its dependent, the
  deepest dependency is the track head, the final dependent is last; ties among
  independent members break by priority. A cluster is always **co-located in one
  lane**. It then runs the greedy file-overlap placement over
  **clusters-as-units** — co-locating overlapping clusters in one lane (which
  keeps *cross*-lane overlap low) and opening a fresh lane for work disjoint from
  every open lane while lanes remain. Priority is honored **fuzzily** — a
  higher-priority cluster may be deferred to balance lanes and avoid collisions
  (explicitly desired). With **no `deps`** anywhere, every issue is a singleton
  cluster and placement is identical to the pre-#462 file-overlap greedy. A lane
  that co-located a dependency edge also carries a `deps_honored` array —
  `["#19->#22", …]`, the in-lane `#dep->#dependent` edges, derived purely from
  the `deps` input — surfaced in `tracks.json` so the operator sees why the lane
  is ordered as it is (schema: `schemas/tracks.schema.json`).
- **`deferred`** — backlog issues that did not fit (all lanes full or capped), in
  priority order; a later composition sweep can pick them up. A dependency
  cluster **larger than `trackSize`** splits: the topo-**prefix** (dependencies)
  lands and the dependent **tail** defers — safe, because the tail's own
  dependencies are already placed ahead of it, so the next sweep queues the tail
  behind built work.
- **`cross_track_overlap`** — count of lane pairs sharing ≥ 1 predicted file
  (lower is better — the objective the composition minimizes, *subject to* the
  dependency-cluster constraint).
- **`rationale`** — short, deterministic, data-derived notes (lane count / sizes /
  co-located dependency clusters / any cycle or oversized-cluster split /
  out-of-backlog dep refs / deferred count / overlap) for the proposal the
  operator approves. A dependency **cycle** (e.g. `#5 → #6 → #5`) is reported
  here and broken by falling back to priority order for that cluster — composition
  never loops (mirrors `next-issue/dependency-queue.md` § Dependency Queue cycle
  handling).

Once approved, `scripts/tracks.sh init` writes it to `.worktrees/.status/tracks.json`
(schema: `schemas/tracks.schema.json`), with the per-track `autonomy_level` chosen at
setup and a per-lane `head` pointer (the last-dispatched issue).

**Lane state changes only through `scripts/tracks.sh`** (#1647): never edit the
file by hand or with jq. Every subcommand is in `tracks-cli.md`. A **batch** is one
queue entry: dispatch one golem, for its anchor (§ Batches there).

**Lane-aware serial refill.** Once tracks are active, Phase P refill is
lane-scoped: a freed slot pulls **its own track's next queued issue** rather than
the global-priority winner. Each lane runs its issues **serially** — issue k+1
dispatches only after issue k's PR merges — so within-track collisions are moot
and the cross-track collisions were already minimized at composition. The live
session drives this by, on each sweep:

1. Noting which lanes freed a slot (a lane whose golem's PR merged).
2. **Rebalancing, when a freed lane's queue is empty.** Run
   `${CLAUDE_PLUGIN_ROOT}/scripts/tracks.sh rebalance` and act on its `result=`:
   - `proposed`: show the `move=` lines, then run it again with `--apply --expect
     {proposal}` (a routine gate: wait for the operator's yes at L1–L2).
   - `none`: the slot goes to the global fallback below.
   - Any result with a `blocked_lanes=` line: a stored operator policy is unsafe now.
     Show the operator the `note=` lines and **hold those lanes' slots** until they
     answer: in step 3, omit them from `laneSlots` and lower `pool.size` by one each.
3. Passing each open lane's **remaining** queue (the issues after `head`, with
   predicted files) as `tracks` and the freed lane indices as `laneSlots` to the
   `pool` mode call above. Leave batch members out of `backlog`: they are in no lane,
   so the global fallback would dispatch them a second time.
4. For each pick from its own lane, and each lane with nothing left:
   `${CLAUDE_PLUGIN_ROOT}/scripts/lane.sh refill {lane}` checks the finished golem. On
   `teardown-needed`, run its `run=` command, then the same `refill` again: it launches the
   next issue and advances the lane (`lane-cli.md`; GitLab: its § GitLab).

The harness then, per freed lane slot, dispatches that lane's queue head — unless
it collides with in-flight or already-picked work, in which case it **holds the
slot** (serial order is preserved: it never skips ahead within a lane, and the
harness itself never takes another lane's work). `rebalance` gives a **drained**
lane a tail block of the heaviest lane, or the block a stored policy names. A lane
still exhausted gives its slot to the **global collision-aware fallback**: the
Refill loop's flat priority pick, which is all a plain `pool <N>` run does.

**Opening another lane** (`tracks.sh suggest-split`) needs the operator's approval
at every level, L4 included: see `tracks-cli.md` § Opening a lane.

### The setup flow (propose → approve → choose level → dispatch)

`mode: "tracks"` only **composes** the lanes; it never dispatches. Turning a
composition into running golems is the four-step **setup flow** from
`autonomy-levels.md` § "The setup flow" — two of the steps are human gates that
**wait indefinitely** (never lapse-and-default; see `autonomy-levels.md` §
*Standing rule*). Run it whenever the operator invokes `/workflow:orchestrate tracks` (or
`/workflow:orchestrate dispatch` with a track composition):

1. **Propose.** Render the composed lanes for the operator: for each lane, its
   ordered issue list (head first) with titles; the `deferred` issues; the
   `cross_track_overlap` count; and the `rationale` line. This is a display step,
   not a gate.

2. **Approve the tracks** — an `AskUserQuestion` gate. Offer **accept** /
   **adjust** (operator moves/drops an issue, or changes `trackCount`/`trackSize`
   → recompose and re-propose) / **regenerate** (recompose with the same params —
   the composition is deterministic, so "regenerate" is only meaningful after an
   adjust). **Wait indefinitely** for the answer; do not default to accept because
   the operator stepped away.

3. **Choose the rules of engagement** — a second `AskUserQuestion` gate offering
   the autonomy level **L1–L4**, each with its one-line description
   (`autonomy-levels.md` § "The four levels"). **Apply the critical cap when
   building the options:** a track containing a `severity/critical` issue offers
   **L1–L3 only** (never L4) — the cap holds its plan/escalation gates human. If
   tracks differ (one has a critical issue, another does not), ask **per track**,
   or ask once and record the capped value per track (L4 → L3 for the critical
   track, with a one-line note). **Wait indefinitely.**

4. **Dispatch.** Save the approved composition to a scratch file with `dispatched:
   false` on each lane and its chosen (capped) `autonomy_level`, then write the
   plan with `${CLAUDE_PLUGIN_ROOT}/scripts/tracks.sh init --from <file>`
   (`--replace` backs up and supersedes an earlier plan). Run `tracks.sh
   suggest-batches` and get its proposal approved unless every lane is L4
   (`tracks-cli.md` § Batches). Then dispatch **one
   worktree golem per track head** at that level with `lane.sh refill {lane}`: it
   creates the worktree, launches the head and advances the lane (`lane-cli.md`;
   GitLab: launch each head by Phase D, then `tracks.sh advance {lane} {head}`).
   Run the Phase D `golem-launch.sh preflight` **once before the first head**,
   including its plugin-root `additionalDirectories` offer
   (`dispatch-protocol.md`, #1281), so no golem parks on an outside-read prompt.
   The rest of each track **queues** behind its head for lane-aware serial refill.
   Pass the level into the golem as `--level {N}` on its `/workflow:next-issue`
   prompt so the run's state file records it (see `next-issue/autonomy.md` §
   *Level selection*).

#### `--runbook`: bank the plan, dispatch by hand (#673)

`/workflow:orchestrate tracks [N] --runbook` runs steps **1–3 unchanged** and
replaces step 4's dispatch with **persist + render**. Dispatching N golems
commits to N parallel burn rates at once; near a token cap — or late in a session
— the useful move is to take the composed plan, bank it, and spin up **one**
golem at a time, spreading the burn across days or sessions.

What does **not** change: the two human gates. Approval and the L1–L4 question
are still `AskUserQuestion` and still **wait indefinitely** (§ *Standing rule*).
`--runbook` changes what happens *after* approval, never whether approval is
waited for. The level is still chosen and still persisted — it is the run's
single autonomy knob and every downstream gate reads it, so a banked plan without
one is incomplete.

Step 4 becomes:

1. Write the approved composition with `tracks.sh init --from <file>`, as step 4
   above does (batches included), plus `dispatched: false` at the **top level** (what marks the plan
   as banked) and the composer's `rationale`.
2. Render the runbook — `${CLAUDE_PLUGIN_ROOT}/scripts/tracks-runbook.sh render`.
   Per lane it emits the **head's** launch command, the lane's remaining issues in
   **serial** order (each marked as waiting on the previous PR — a lane is serial
   by construction, so listing them as parallel commands would be actively
   wrong), the `deps_honored` build-order edges, and the `rationale` / `deferred`
   / `cross_track_overlap` context the operator needs to choose *which* lane is
   worth spending on.
3. Stop. No `worktree-new.sh`, no `golem-launch.sh launch`, no `tmux`.

The head command is produced by invoking `golem-launch.sh print {head} --level
{N}` — **never hand-assembled**. That is one source of truth for the launch
shape: a runbook line that drifts from what a real dispatch runs fails silently,
and the operator pastes a command that no longer matches the pipeline.

**Re-running re-renders.** `--runbook` against an existing `dispatched: false`
plan **re-renders it** rather than recomposing — the backlog may have moved, and
a plan the operator is halfway through executing must not be reshuffled
underneath them. Concretely: before composing, check for a banked plan and skip
straight to the render when one exists —

```bash
jq -e '.dispatched == false' .worktrees/.status/tracks.json >/dev/null 2>&1 \
  && "${CLAUDE_PLUGIN_ROOT}/scripts/tracks-runbook.sh" render
```

Recomposition is therefore **explicit by construction**: the operator deletes (or
moves aside) `tracks.json` and re-runs `/workflow:orchestrate tracks --runbook`,
which finds no banked plan and composes fresh. There is deliberately no
`--recompose` flag — the plan is a file, and removing it is both the clearest way
to say "start over" and impossible to trigger by accident.

**Staleness is surfaced, never acted on.** An issue that closed, gained a
`status/*` label, or gained a dependency since composition is **flagged** in the
re-render and still shown — never auto-dropped, since the operator may have
closed it deliberately. When `gh` is unavailable the render says the check did
not run, rather than reading as a clean bill of health.

**A hand-launched golem is an ordinary golem.** It labels its issue
`status/in-progress`, writes its status cache, and appears in `golem-status.sh`
under its lane like any other — the whole value is that the operator drip-feeds
the *same* pipeline.

After launching a lane head, mark that lane dispatched so the next render shows
it in flight instead of re-offering its command. `tracks-runbook.sh` only ever
**reads** the plan, so whoever launched the lane runs:

```bash
"${CLAUDE_PLUGIN_ROOT}/scripts/tracks.sh" advance <LANE> <HEAD>
```

It flips only the **lane's** flag. The top-level `dispatched: false` records that
this plan was banked, not how far it has got, and the re-render guard above keys
on it: setting it would make the next `--runbook` reshuffle a plan mid-execution.

The renderer is read-only on purpose: looking at a plan must not change it.

**Non-goals.** No scheduling, throttling, or automatic drip-feed — the point is
returning control to the human, not automating the pacing. No token estimation:
per-issue burn is not predictable from an issue body, and a wrong estimate is
worse than none because it would be trusted. `--checkpoint` already reports
*actual* burn.

**Autonomous orchestrator.** When the orchestrator itself runs unattended, the
two `AskUserQuestion` gates are authorized by the autonomous invocation (as the
train's batch approval is) — but the **critical cap still applies** (a critical
track never dispatches at L4), and any genuine escalation still stops. The
wait-indefinitely rule governs every non-autonomous run.

**An autonomous orchestrator should not use `--runbook`** (#692). The variant's
whole product is a plan handed back to a human to pace by hand — and unattended,
that human is by definition not there, so the run banks a composition and stops
with nothing to launch it. The two modes answer opposite questions: dispatch asks
"start this work now", `--runbook` asks "let me start it later, one lane at a
time". Combining them yields the cost of composing a plan and none of the work.
An unattended run that wants to bound its burn should dispatch **fewer lanes**,
which throttles the real dial (concurrent golems) rather than deferring
everything to a session that will not come. Nothing in the tooling enforces this.

## Phase T — Integration Train

**Companion file**: `train-protocol.md` (load before this phase) carries the
full integration-train protocol — batch authorization, merge order, the
merge → rebase → merge loop, and the CI-subset policy.

The pool above feeds work in; the train lands it. Land a **batch** of
already-green, already-approved PRs with **one up-front authorization** instead
of one human gate per merge/rebase/push.
