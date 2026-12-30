# Orchestrate — tracks.sh, the Track Plan CLI

**Companion file** for `SKILL.md`. Load it before changing a track plan.

`${CLAUDE_PLUGIN_ROOT}/scripts/tracks.sh` is the **only** writer of
`.worktrees/.status/tracks.json` (#1647). Do not edit the file by hand or with
jq: one typo silently reorders a lane.

Every write validates the plan before and after against
`schemas/tracks.schema.json`, replaces the file in one rename, and appends a dated
`rationale` line. A refused or failed command leaves the file unchanged, except
for the two failures after the write listed under exits 3 and 4. It finds the main
checkout's status dir from any worktree.

## Terms

- **Head**: the issue a lane is working on. **Queue**: the issues after it.
- **Pending lane**: `dispatched: false`. Its head has not started, so it counts as
  remaining work and can still be moved.
- **Weight**: trivial 1, small 2, medium 4, large 8. A missing effort label counts
  as medium and `status` lists it. A batch weighs the sum of its members, and a
  closed issue weighs nothing. Lane sizes are compared by weight; only the
  `--min-items` thresholds count issues.

## Subcommands

| Subcommand | Effect |
| --- | --- |
| `init --from FILE [--replace]` | Write an approved composition (`-` reads stdin). `--replace` backs up the existing plan first |
| `place N --after-source [--source M] [--comment] [--force]` | Queue follow-up N after its source and that source's earlier follow-ups, or in a waiting batch it fits (§ Batches). Also adds N to `.followup-seen` |
| `place N --after M [--comment] [--force]`, `place N --lane L [--comment] [--force]` | Operator priority: queue N, or move it if queued, after M or at the end of lane L. Takes a member out of its batch; `--comment` then updates the anchor's scope |
| `advance LANE N [--force]` | Set the lane's head and mark the lane dispatched. Refuses to go back or to skip open queued issues without `--force` |
| `batch ANCHOR N… [--comment] [--force]` | One golem resolves all of them: members leave their lanes. `--comment` posts the scope on the anchor; `batch ANCHOR --comment` only posts it again |
| `suggest-batches [--lane L] [--max-weight N] [--apply --expect ID [--comment]]` | Propose batches (§ Batches). Without `--apply` it only prints them |
| `batch-scope N` | Print the anchor and members of N's batch, and where that was read. Works without a plan |
| `check-closed N [M…] [--wait SECONDS]` | Exit 1 unless every member of N's batch, or every issue named, is closed |
| `note "TEXT"` | Append a rationale line, for a decision no other subcommand records |
| `policy add --on-drain L[,L] --from L --issues N,… [--note TEXT]` | Store a standing operator rule |
| `policy list [--json]`, `policy rm ID` | Show or delete rules |
| `status [--json]` | Per lane: head, remaining issues, count, weight |
| `report [--json] [--window HOURS]` | Queue report: each head's PR, merge rate, trend, ETA, lane imbalance (below) |
| `rebalance [--apply --expect ID]` | Refill a drained lane. Without `--apply` it only prints the move |
| `suggest-split [--apply --expect ID]` | Propose a new lane. Without `--apply` it only prints it |

| Exit | Meaning |
| --- | --- |
| 0 | Done, or nothing to do. Read `result=` to tell which |
| 1 | Refused; the message says why and what would allow it. `check-closed`: `open=` names the open issues |
| 2 | Usage |
| 3 | The plan is missing, malformed or locked, or Python 3.11+ is absent. Also when `place` succeeded but `.followup-seen` could not be updated; the message says so |
| 4 | The forge could not supply issue metadata, or a `--comment` did not post (the batch is recorded; run it again to retry) |

**`--apply` needs the `proposal=` id of the run you showed**, as `--expect ID`. The
command recomputes, and refuses if the proposal changed or is gone: show what it
prints now and ask again.

On exit 3 for a malformed plan, show the operator the listed problems. Restore a
`tracks.json.bak-*` or fix the named field with them; never recompose on your own.

## Placing a follow-up

`--after-source` reads the source from the issue body (`Follow-up of #N`,
`Deferred from #N`, `Found while … #N`, then `Refs #N`). Pass `--source` when the
body names it wrongly or not at all. A source that already merged still decides
the lane, and the follow-up lands after the head. With no source in any lane, the
issue goes to the lane that leaves the least file overlap with the others; ties
go to the lightest lane.

Issue text decides all of this, and on a public repo anyone can write it, so the
tool checks whether the issue's author can push to the repo (#1657):

| Author | Lane looser than the strictest lane | Any other lane |
| --- | --- | --- |
| Can push | Placed, with a `note=` | Placed |
| Cannot push, or the lookup failed | **Refused** (exit 1) without `--force` | Placed, with a `note=` naming the author |

Looser means a higher autonomy level. `--source` does not skip the check. The check
covers the lane only: a placed issue can still join a waiting batch (§ Batches). When
a `note=` doubts the author, ask the operator before that issue is dispatched, alone
or in a batch. The plan's `rationale` line for the placement keeps the doubt, so a
session that did not see the note can still find it. On a refusal, ask the operator,
then use `--force` or `place --lane`; never pass `--force` on your own. With `--meta`,
an author counts as trusted only when the file says `"author_can_push": true`.

Dependencies are `Blocked by #N` and `Depends on #N` in the body, inline or as a
list below the phrase, plus GitHub's native blocked-by links. GitLab links are not
read.

`place --after`, `place --lane` and `batch` refuse a result that runs an issue
before, or beside, open work it depends on. `--force` accepts it, for an operator
who said so. `--after-source` does not refuse for order; it reports the same as a
`note=` line. `batch` and the operator forms of `place` also note a queued issue
that moves to a lane with a higher autonomy level. Show the operator every `note=`
line.

## Batches

One golem costs the same for a one-line fix as for a feature, so small related
issues share a golem, a branch and a PR (#1646). `suggest-batches` proposes them;
each proposal prints `batch=`, `lane=`, `level=`, `weight=` and `reason=`. Issues
qualify for one batch when:

- each is labelled `effort/trivial` or `effort/small`, and none is `severity/high`
  or `severity/critical`;
- none has a `status/*` label, is named by a waiting policy, or depends on open work
  outside the plan;
- each shares the anchor's source, or a component label and a file path with it;
- together they weigh at most `--max-weight` (default 6, three small issues);
- they wait in the same lane, and nothing one of them depends on is queued behind
  the anchor. The anchor is the earliest of them, so the batch runs in its place.

`note=` names an issue that only the build order keeps out: it runs after the batch.

**Approval is an escalation gate** (`autonomy-levels.md`), and the strictest lane
decides it, because issue text can choose a follow-up's lane. `level=` is that lane's
level. At L1–L3, show the operator the proposal and wait. At L4, apply it; the reason
goes in `rationale`. Applying takes the whole proposal; to
record only part of one, use `batch ANCHOR N…`. That command is also the only way to
go outside the rules, for example to anchor a batch on a medium issue, and only the
operator can ask for that.

**When to run it:** after `init`, before the first dispatch, and again after placing
follow-ups. `place --after-source` checks a follow-up only against batches that wait
ahead of it in its lane, since joining a later one would delay it. It joins only when
every lane is at L4. Otherwise a `note=` line gives the command to run once the
operator approves. A
batch that breaks the rules, because an operator made it, never grows by itself.

Pass `--comment` on every write that changes a batch. A golem that cannot read the
plan, such as one in a container, learns its scope from that comment. What the golem
does with a batch: `next-issue/batch-scope.md`.

**To take a member out**, `place` it with `--lane` or `--after`. A golem can drop a
member, and `advance` prints a `note=` when the batch it leaves still has an open
one. Queue each of those again this way, or its work is lost to the run.

## Rebalance

It acts only when a lane has nothing queued. For each drained lane:

1. **A stored policy that names the lane wins.** It fires once. If the move would
   break a dependency or overlap the donor's in-flight PR, the result is
   blocked, with no fallback to the default rule: ask the operator. The
   `blocked_lanes=` line names each such lane, also when another lane got a move;
   `result=blocked` means there was no move at all. A policy whose issues have all
   left the donor's queue keeps waiting, and a `note=` line says how to remove it.
2. **Otherwise it takes the shortest tail block of the heaviest lane** that brings
   the two weights within `--tolerance` (default 4, one medium issue). The donor
   needs more than `--min-items` queued (default 3).

A block never splits a lineage or a batch, never leaves a dependency behind, and
never overlaps the donor's in-flight PR. The default rule leaves the
issues a waiting policy names: it passes over those at the end of the lane, and
takes nothing ahead of one further up.

**Neither rule moves work into a lane with a higher autonomy level** than the
donor's (no recorded level counts as L1), because that would drop a gate the
operator chose. If the operator wants it, use `place --lane`.

Record a rule the operator states in conversation as a policy rather than a note,
so it runs without anyone remembering it. "When lane 1 or 2 empties, move #1490
and #1451 onto it from lane 0" is:

```bash
"${CLAUDE_PLUGIN_ROOT}/scripts/tracks.sh" policy add \
  --on-drain 1,2 --from 0 --issues 1490,1451
```

## Queue report

`report` answers "how is the run going?" in one read-only call. It computes
everything from the plan and the forge, never from the golem status cache. The
window is the last 6 hours unless `--window` says otherwise, and never reaches
back before `init`.

| Line | Meaning |
| --- | --- |
| `headline` | The verdict that holds over half of all open effort, by lineage; `flat` when none does |
| `lane N` | The head's stage, PR, CI and review cycle, then the queue and the open work, head included |
| `merged`, `added` | PRs merged, and issues placed or filed, in the window |
| `net flow` | Finished against added, by issue count and by weight. Within 10% of the traffic is `flat` |
| `ETA` | Rough. Only when the weight trend is converging on at least 3 merges; otherwise the reason |
| `finishes last` | The lane with the most open weight, and its gap to the lightest |
| `rebalance` | What `tracks.sh rebalance` would propose now |
| `lineages` | Each original issue with its follow-ups by generation |

- **A growing queue can be healthy.** Follow-ups complete the intent of the first
  batch. A lineage is `converging` when its last generation is smaller than the one
  before, in weight and in count, or when it has only one generation; `growing` when
  it is larger; else `flat`. Judge the run by the headline. A source in no lane still
  links its follow-ups to the original, but is not counted.
- **Done** is a closed issue, or any issue at or before a merged head. A PR that
  only contributes to its issue leaves it open, and the queue still counts it done.
  `advance` is therefore the done marker. Run it when you launch the head: a PR merged
  before it reads as an earlier slice. A `note:` names a passed issue that is
  open with no merged PR.
- **CI** is `passing`, `pending`, `failing`, `none`, `conflict` (no CI will run),
  `narrowed` (only the `merge_gate_check` of the repo's CI-tiering settings is red, as it is
  by design after a narrowed run) or `unknown` (over 100 checks).
- **Review cycle** comes from `review cycle N` commit headlines. `no review-cycle
  commit` means the PR has none, not that no review ran.
- **Calls**: GitHub takes a fixed few, whatever the queue length, plus one or two per
  generation of sources outside the plan. GitLab adds one per head and per passed
  issue that is open or closed in the window.
- A batch is one queue entry, but its members count separately as open issues, in
  the flow and in lineages.

`--json` prints one object. `version` changes when a key changes meaning or goes
away; new keys may appear without it. Times are UTC, and `null` means unknown or
not applicable.

| Key | Value |
| --- | --- |
| `version`, `generated_at`, `run_started_at`, `window_hours` | `1`, two times, and the hours measured |
| `headline` | `verdict`, `open_weight`, `by_verdict` |
| `lanes[]` | `lane`, `head`, `stage` (`pending`, `no-pr`, `open`, `merged`, `closed`), `pr`, `draft`, `ci`, `review_cycle`, `remaining[]`, `remaining_count`, `remaining_weight`, `drained`, `unlabelled[]`; with the head: `open_issues`, `open_weight` |
| `throughput` | `merged[]` (PR numbers), `per_hour` |
| `inflow` | `issues[]` and `weight` in the window, `total` for the run |
| `flow` | `count` and `weight`, each with `finished`, `added`, `net`, `per_hour` (net), `verdict` |
| `lineages[]` | `root`, `in_plan`, `verdict`, `open_weight`, `generations[]` (`generation`, `count`, `weight`, `open[]`, `open_weight`, `open_severities[]`) |
| `eta` | `hours`, `at` (null when past year 9999), `reason` (set when there is no ETA) |
| `imbalance` | `last_lane`, `last_weight`, `lightest_lane`, `lightest_weight`, `spread` |
| `rebalance` | `moves[]` (`issues[]`, `from`, `to`, `reason`), `blocked_lanes[]`, `notes[]` |
| `notes[]` | Anything that makes a number less certain |

## Opening a lane

`suggest-split` groups queued issues that share a component label and a file path,
or a lineage. It proposes a group of at least `--min-items` (default 5) or
`--min-weight` (default 12) that collides with no lane's in-flight work.

**Never pass `--apply` without the operator's approval, at any level, L4
included**: a new lane is another golem on the host. An applied split is a pending
lane. Dispatch its head, then run `advance`.
