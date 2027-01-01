# Next Issue — Mid-flight Escalation Protocol

Companion to `next-issue/SKILL.md`. Load this when, **during implementation or
testing** (after the plan was approved or auto-passed), the working agent reaches
a decision that is **not mechanical** — a genuine architectural or directional
fork, or a wall with more than one viable path forward. This is the **escalation
gate** defined in `orchestrate/autonomy-levels.md` (#174): a judgement call that
is human at **L1–L3** and auto-resolved (the agent picks its recommendation) at
**L4**, except a **dead-end**, which blocks at every level including L4. Resolve
the disposition with
`<skill-base-dir>/../../scripts/autonomy-resolve.sh gate escalation --level {N} [--dead-end]`
(substitute `<skill-base-dir>` per `worktree-safe-recipes.md` — this fires
mid-implementation, inside the worktree, #815)
(→ `disposition=auto|human`, #190) rather than re-deriving the cutoff.

The plan-approval checkpoint is also an escalation gate, but it is handled
structurally in Phase 2 (`EnterPlanMode`/`ExitPlanMode`). This protocol is for
the escalations that surface *mid-flight*, where there is no plan-mode ceremony
to hang them on — the one genuinely new gate in the level model.

**Scope note — the payload and dispatch rules below are NOT mid-flight-only**
(#756). The heading above says *during implementation or testing* because that
was the only such gate when this file was written. A second one now exists
earlier: the **swamp gate** in `plan-sizing.md`, raised during Phase 2 planning
when a decomposition would swamp the issue. It is neither mid-flight nor the
plan-approval checkpoint — `ExitPlanMode` presents a finished plan for approval
and cannot ask "which of these four scopes should this issue have?" before the
plan is written.

Read this file as two layers. The **payload format** and **disposition by
level** (block-and-wait at L1–L3, auto-select at L4, dead-end blocks everywhere,
never lapse-and-default) are the general contract for **every** non-mechanical
gate, whenever it fires. The *mid-flight* framing applies only to **when** the
gates described here arise. A new gate reuses the layers below rather than
inventing a parallel ladder, and says where it fires; `plan-sizing.md` § *The
swamp gate* is the worked example.

## Escalation vs a mechanical decision

Escalate a decision when a reasonable reviewer would want a say **before** it is
committed — because it is directional, hard to reverse, or forecloses a design
the issue left open. Keep going without escalating when the choice is mechanical,
local, or already implied by the plan or the surrounding code.

**Escalate** — examples:

- Two competing architectural approaches with different long-term costs (e.g.
  add a new abstraction layer vs. thread a parameter through existing call
  sites), and the issue did not pick one.
- A directional choice the plan left open (e.g. store the new state in the
  existing state file vs. a new sidecar file; extend an API vs. add a parallel
  one).
- A wall hit during implementation/testing with **more than one viable escape**
  (e.g. the intended library lacks a needed hook — fork it, wrap it, or switch
  libraries), where picking wrong wastes the rest of the work.

**Do not escalate** — examples (proceed, these are mechanical):

- Naming a variable, ordering imports, formatting, or any choice the linters or
  existing conventions already decide.
- A local refactor that preserves behavior and stays inside the plan's scope.
- Picking the one approach the plan already specified, or the only approach the
  surrounding code admits.
- A reversible choice with an obvious default and no downstream lock-in.

**When unsure, escalate.** A false escalation costs a human one glance; a missed
one silently commits an unreviewed architectural decision into a PR. Err toward
raising the gate.

## Escalation payload format

Assemble a compact, self-contained payload so a human (or the L4 self-decision)
has everything needed without re-deriving context:

1. **Decision** — one line stating the fork ("Persist escalation state in the
   existing `next-issue-{N}.json` or a new sidecar file?").
2. **Options** — 2–N options, each a one-line **tradeoff**
   ("A: reuse state file — no new schema, but couples escalation to next-issue
   state"; "B: sidecar — clean separation, but a second file to migrate").
3. **Recommendation** — the agent's recommended option **and a one-line
   rationale** ("Recommend A: the state file already carries the run's autonomy
   context, and the schema is `additionalProperties:false` so the addition is
   explicit").
4. **Existence check** — REQUIRED for every option that proposes **filing new
   work**. See § *Check the premise* below; an unchecked filing option is not a
   complete payload.
5. **Constraint sweep** — REQUIRED for every option. See § *Check the premise*.

## Check the premise before the operator sees it (#911)

**An option's premise can be false, and you cannot see it.** The options above
are built from the issue body plus your own worktree — never from the backlog or
from what the issue and repo already decided. Four times in one orchestration
session the operator was handed a decision premised on something being absent
when it was already filed, already closed, or already ruled out:

| Golem | The option said | Reality |
| --- | --- | --- |
| #707 | "file the split as its own issue" | already filed as **#859** |
| #860 | all four options assumed the split did not exist | **#859** had merged minutes earlier |
| #550 | four options on `clean` semantics | all four dropped the issue's own stated constraint |
| #551 | four options on the prose swamp gate | none mentioned the baseline entry pinning the file |

`issue-filer` dedupes, and that guard works — but it runs **one layer below this
decision**, so by the time it could catch a duplicate a human has already been
asked to approve creating it. That is why the check belongs here, before the
options are rendered, and not there.

### Existence check (payload item 4)

For each option proposing new work, put the title in a file, then run the checker on
that file. **Never put the title in the command, even in quotes.** It is the option's
wording, which traces back to an issue anyone may have written, and a backtick,
`$(...)` or quote in it can run as shell.

1. With the `Write` tool, write the title (one line) to `.claude/tmp/premise-title.txt`.
   `Write` needs an absolute path, so put the current directory in front. If it refuses
   because the file is left over from an earlier check, `Read` it, then write again.

1. Run the checker **bare and read the printed `key=value` lines**, never through
   `eval "$(…)"`. This fires inside an isolated worktree, where that is refused and
   the verdict would read as unset (`worktree-safe-recipes.md` Pattern 1). Substitute
   `<skill-base-dir>` with this skill's invocation-header path:

   ```bash
   <skill-base-dir>/../../scripts/premise-check.sh exists --title-file .claude/tmp/premise-title.txt
   ```

1. Remove the file, in a command of its own, before you check the next option:

   ```bash
   rm -f .claude/tmp/premise-title.txt
   ```

If the script exits non-zero and prints no verdict (an empty title file does this),
the check **did not run**: treat it as `unavailable`. `plan-sizing.md` uses these same
steps.

Then act on `verdict=` — all four cases, none optional:

| verdict | what it means | what you do to the option |
| --- | --- | --- |
| `open` | an open issue already tracks it | **rewrite** it — "#859 already tracks this — reference it" |
| `closed` | it is already done or merged | **remove** it entirely (the #860 case) |
| `absent` | nothing tracks it | leave it as written |
| `unavailable` | the check **did not run** | keep the option, and **say so in its text** |

The last row is the one that matters most and is easiest to drop. `unavailable`
is **not** `absent`: writing the option as though nothing exists, when nothing
was actually checked, is how an outage becomes an all-clear. Say "existence check
did not run (`gh` unavailable) — this may already be filed" and let the operator
weigh it. This is the same rule `tracks-runbook.sh` follows for staleness.

This is also what makes the dedupe **shared rather than copied**:
`agents/issue-filer.md` calls the same script, so there is exactly one
such query in the repo and the two cannot drift.

### Constraint sweep (payload item 5)

Two halves, because only one of them can be mechanized.

**a. The issue's own body** — run:

```bash
<skill-base-dir>/../../scripts/premise-check.sh constraints --issue {N}
```

Each `constraint=` line is something the issue already decided. An option that
contradicts one must **say so in its own text** rather than silently drop it —
that is the #550 failure, where all four options quietly discarded the issue's
"consider keeping `scope-drift` inline". On `verdict=unavailable`, state that the
sweep did not run, exactly as above.

**b. Repo files the option would contradict** — for each option, name the file
whose recorded decision it argues with, or state that none was found. #551's
options proposed splitting a file that `tests/prose-budget.baseline` pins at 755
with a written justification, so "split it" was arguing with a documented
decision nobody surfaced.

**This half is deliberately NOT mechanized, and that boundary is the point.**
This plugin installs into arbitrary repos and cannot know which files in one
encode decisions — a checker claiming to cover it would report a clean sweep over
ground it never walked, which is worse than the gap. So it is an instructed step:
you are expected to have looked, and to say what you found.

## Raise ONE question per gate (#467)

When this gate surfaces as an `AskUserQuestion`, prefer **one question**. A form
carrying 2+ questions renders as a tabbed widget (one tab per question and
a `Submit` tab) whose keystroke rules **differ** from the single-question prompt:
`1 Enter` selects in the latter but can answer two questions in the former, and
the review screen will offer `Submit` while a question is still unanswered. An
orchestrator *can* broker it — forward-order `↑/↓`+`Enter`, submitting only when
all are answered (`orchestrate/monitor-protocol.md`) — but the margin for a
**half-answered submit** is real, and the inbox broker cannot carry it at all
(one option per gate-id, while a form has no single answer).

So this is a cost, not a style preference. When a gate genuinely has several
forks, prefer to **raise the blocking one first** and let the answer inform the
rest, or fold them into one question whose options are the coherent
*combinations*. Reserve a multi-question form for decisions that are truly
independent — and when you do raise one, expect it to be answered in the order
you present it, since revising an earlier answer forces the orchestrator to
cancel the whole form and re-relay every decision as prose.

## Disposition by level

Read the run's level from `autonomy_level` in the state file (see
`autonomy.md` § *Level selection*; legacy `autonomous:true` → L4).

- **L1–L3 — BLOCK and wait for a human.**
  1. **Mint a gate-id** to correlate this escalation with the operator's
     eventual answer:

     ```bash
     <skill-base-dir>/../../scripts/golem-inbox.sh gateid
     ```

     **Run it bare and READ the printed id** — do not wrap it in
     `GATE_ID="$(…)"`. **The golem minting this gate-id is the isolated one**
     (#815): a solo `/workflow:golem` escalation fires mid-implementation,
     inside the worktree, where a command substitution is refused (#819). Carry
     the printed value forward as `{GATE_ID}` in the three steps below,
     substituting it literally the same way `<skill-base-dir>` is substituted
     (`worktree-safe-recipes.md`, Pattern 1).

     Carry the **same** `{GATE_ID}` through all three of the next steps (the
     feed message, the issue comment, and your own later `consume` call) — one
     id, three carriers, so the orchestrator's answer can never be mis-delivered
     to another golem or another gate (#227).

  2. Emit the payload to the orchestrate feed classified as an `escalation` (so
     the orchestrator, `${CLAUDE_PLUGIN_ROOT}/scripts/golem-status.sh`, and
     `${CLAUDE_PLUGIN_ROOT}/scripts/golem-gate-watch.sh` surface it distinctly
     from a routine permission `gate`). The message **must begin `ESCALATION:`**
     so `golem-notify.sh` classifies it, and **embed the `{GATE_ID}` in
     brackets** so the orchestrator can parse it off the feed line it already
     reads. **The decision never goes in the command, even in quotes**: an
     apostrophe in it ends the string, and the rest runs as shell (#1915).

     If `.claude/tmp/.gitignore` does not exist, `Write` it with the one line `*`,
     so a file left by a failed step is never committed. Then `Write` this one line
     to `.claude/tmp/escalation-notify-{N}.json`, with the id from step 1. Put no
     `"` or `\` in the decision: the hook cannot read broken JSON, and would report
     a plain permission gate instead.

     ```json
     {"message":"ESCALATION: [{GATE_ID}] <one-line decision> — see issue comment"}
     ```

     `Write` needs an absolute path, so put the current directory in front. If it
     refuses because an earlier escalation left the file, `Read` it, then write
     again. Send it only after the write succeeds:

     ```bash
     <skill-base-dir>/../../hooks/golem-notify.sh < .claude/tmp/escalation-notify-{N}.json
     ```

     Then remove it, in a command of its own:

     ```bash
     rm -f .claude/tmp/escalation-notify-{N}.json
     ```

  3. Post the full payload (decision + options + recommendation) as an **issue
     comment** for traceability, prefixing it with the `{GATE_ID}` so a human
     reading the issue can match it to the feed line. **Never put the payload in
     the command either.**

     With the `Write` tool, write it to `.claude/tmp/escalation-comment-{N}.md`,
     in the same way as the file in step 2. On GitLab, put `>` and a space before
     every line that starts with `/`, which GitLab would run as a quick action.
     Post only after the write succeeds. On GitHub:

     ```bash
     gh issue comment {N} --body-file .claude/tmp/escalation-comment-{N}.md
     ```

     On GitLab:

     ```bash
     glab api projects/:id/issues/{N}/notes -F body=@.claude/tmp/escalation-comment-{N}.md
     ```

     Once that succeeds, remove the file, in a command of its own:

     ```bash
     rm -f .claude/tmp/escalation-comment-{N}.md
     ```

  4. For a **lone `/workflow:next-issue`** with no orchestrator, also surface the payload
     **inline** and block the interactive session (there is no orchestrator to
     write the inbox, so this path stays the interactive in-session block —
     brokering augments the orchestrated case, it does not replace the lone
     one).

  5. **Under an orchestrator only — wait indefinitely by polling the inbox.**
     (In the lone `/workflow:next-issue` case of step 4 you have already blocked inline;
     do **not** also enter this loop — there is no orchestrator to write the
     inbox, so it would poll `NO-DECISION` forever.) With an orchestrator, it has
     surfaced this escalation at the top-most session, collected the operator's
     answer once, and writes it to this golem's inbox; consume it to unblock —
     **no `golem-attach` required**:

     ```bash
     # worktree-safe-exempt: ORCHESTRATOR-ONLY path (step 5 gates on "under an
     # orchestrator only"), and an orchestrated golem is launched by
     # golem-launch.sh with `tmux new-session -c`, never EnterWorktree — so it
     # is not isolated and the substitution is not refused here. Unlike the
     # single-shot `gateid` call above, a POLL LOOP cannot use Pattern 1: it must
     # re-read the value each iteration, which is what the substitution is for.
     # Re-invoke on the NO-DECISION sentinel, forever — never default.
     # $GOLEM_ID is stamped into this golem's env at launch (golem-{N}); use it
     # rather than hand-substituting an id.
     ans="NO-DECISION"
     while [ "$ans" = "NO-DECISION" ]; do
       ans="$(<skill-base-dir>/../../scripts/golem-inbox.sh consume "$GOLEM_ID" "$GATE_ID")"
     done
     # $ans is now "DECISION: <option>" (+ optional "NOTE: <text>") — proceed on it.
     ```

     Each `consume` is a **bounded** read (≤`GOLEM_INBOX_WAIT`, default 300s,
     under the Bash-tool ceiling); on no answer it prints `NO-DECISION` and you
     **re-invoke** — so "wait indefinitely" holds as a loop that never gives up
     and **never lapse-and-defaults** (see § *Never time out* below). The
     decision line is `DECISION: <option>` (plus an optional `NOTE: <text>`);
     continue the run on that option at the run's level.

     **`golem-attach` remains the manual fallback** for this gate class: a human
     can still `${CLAUDE_PLUGIN_ROOT}/scripts/golem-attach.sh {N}` and pick an
     option in-session at any time — the consume loop simply makes central,
     per-golem-attach-free resolution the common path. Brokering changes *where*
     the human answers, not *whether* one must.

- **L4 — auto-select the recommendation and continue.** Record the payload (an
  issue comment posted with step 3's from-file recipe but no gate-id prefix, or
  the run summary), select the **recommended** option, and proceed — **unless it
  is a dead-end.** An L4 escalation resolves
  `disposition=auto`, so it **never mints a gate-id and never calls `consume`**:
  there is no human to broker for, and the golem stays fully hands-off exactly as
  before. The inbox is reached only on the human-gated paths (L1–L3 escalation,
  and any dead-end).

### The dead-end exception (blocks at every level, L4 included)

A **dead-end** is an escalation whose only auto-resolution would violate the
**merge invariant** (never merge unless CI is green *and* review is clean) — no
option is safe, or every path forward would ship an un-green or un-reviewed
change. Per `orchestrate/autonomy-levels.md` and #181, a dead-end **defers to a
human at every level, L4 included**: mint a gate-id, emit the structured payload
(why it is a dead-end, what was attempted, what options remain) with the message
beginning **`DEAD-END:`** and the `[{GATE_ID}]` embedded, using the from-file
recipes in steps 2 and 3 above, and then **poll the inbox with the same consume
loop as an L1–L3 escalation** (a dead-end at L4 is a kept human gate, so it
brokers identically). This is the one place a fully hands-off L4 run stops —
and, with brokering, it stops waiting on a *central* answer rather than a
per-golem attach. `golem-attach` remains the fallback here too.

## Never time out

> Once a gate is raised to a human — at any level that keeps that gate human, and
> at a dead-end regardless of level — **wait indefinitely for the answer.** Never
> lapse-and-default because the operator stepped away. […] A human gate that
> "timed out" and proceeded on a default is a bug, not a level behavior.
> — `orchestrate/autonomy-levels.md` § *Standing rule*

An escalation at L1–L3, and any dead-end, is exactly such a gate. Do not fabricate
a human answer, do not fall back to a default option, and do not treat an absent
operator as approval — hold until a real choice arrives. The inbox `consume`
loop above enforces this mechanically: the bounded read returns `NO-DECISION` on
no answer (never a synthesized option), and you re-invoke it — the wait is an
agent-level loop that never terminates on a default. A single `consume` call
hitting its `GOLEM_INBOX_WAIT` ceiling is **not** a timeout of the gate; it is
one poll window ending, after which you loop again.
