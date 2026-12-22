---
description: When to delegate read-only investigation to a subagent instead of reading inline — delegate when you cannot yet name the file and line range the answer lives in. Use when surveying many files, tracing a convention across a tree, or answering "where is X handled".
---

# Delegating Investigation

Read-only investigation — `grep`, `sed`, `cat`, `git log`, `gh view` — is the
single largest cost in a main session. Measured over main sessions from
2026-12-15 to 2026-12-22 UTC (#1596): **48% of Bash calls, producing 74% of Bash
result tokens** — 58% of the result tokens of all tools together. In an earlier
24h window (#785), Bash results carried **76% of all re-read debt** (138.9M of
182.6M), because a result does not cost once — it is re-sent with every
subsequent request for the rest of the session.

Delegating that work to a subagent saves twice. It reprices the tokens, and —
the larger half — the exploration **never enters the parent context at all**.
Only the conclusion does.

**But delegation is not free, so it is not always right.** This skill is the
rule for deciding, and the guard against the failure mode that rule prevents:
delegating a one-line lookup, which is strictly slower and more expensive than
just reading the file.

## The rule: can you name the file and the lines?

**Decide this BEFORE you read anything, and decide it on shape, not on size.**

```text
delegate when:  you cannot yet name the specific file(s) and line range
                the answer lives in — i.e. you would open this investigation
                with a broad grep/find/glob rather than a known path
```

That is the whole test, and it is decidable at the moment you need it. If your
first move is a search whose job is to *find out where to look*, the reading is
fan-out and belongs in a subagent. If your first move is `sed -n '40,60p'` on a
path you can already type, read it inline.

**Do not substitute the arithmetic below for this test.** The break-even is the
*justification* for the rule and the yardstick the post-hoc instrument
(`delegation-adoption.sh`) audits with — it is **not** something you can
evaluate up front, because half its inputs do not exist yet. `turns_resident` is
literally defined as the records that *follow* the result
(`plugins/workflow/scripts/delegation-adoption.py:249-252`, computed as
`len(records) - index`), and the result's own token count is unknown until the
investigation has already run inline — which is precisely the cost the
delegation was supposed to avoid. An agent that waits to compute the product
before delegating will never delegate. That is the measured failure (#978): the
guidance was loaded in 12 of 13 sessions and fired **zero** times against 49
qualifying opportunities.

So: decide on shape now; the numbers below explain why the shape is the right
thing to decide on.

## The break-even

Both numbers are **measured in this repo**. Cite them; do not re-derive them.

| | tokens | source |
| --- | ---: | --- |
| Cost **to** delegate — median spawn prefix, **billing-weighted** | **~24,650** | #787, n=33 spawns |
| Cost **to** delegate — median spawn prefix, **raw** | 29,298 | #787 (p90 30,762); earlier fleet figure 24,568, n=301 |
| Cost **not to** — the investigation's own result volume **plus its re-read debt** | varies | #785 |

```text
delegate when:  result_tokens x turns_resident  >  ~24,650
```

## Re-measuring these numbers

The figures above came from transcript analysis, and that analysis is now a
command rather than an afternoon (#788):

```bash
# the break-even's left side: what a spawn costs
plugins/workflow/scripts/token-attribute.sh prefix \
  --since 2026-08-23T00:00:00Z --until 2026-08-24T00:00:00Z
# its right side: which tool's results carry the re-read debt
plugins/workflow/scripts/token-attribute.sh debt \
  --since 2026-08-23T00:00:00Z --until 2026-08-24T00:00:00Z
# the opening 48% and 74%, split per model (it does not print the all-tools 58%)
plugins/workflow/scripts/token-attribute.sh bash-class \
  --since 2026-12-15T00:00:00Z --until 2026-12-22T00:00:00Z
```

**Always pass a window.** Without `--since`/`--until` the scan covers every
transcript under `~/.claude/projects` — months of history — so the emitted
`window_start` is your oldest transcript and joins against no gateway window at
all. Pass the same boundaries you gave `token-report.sh window`, and the rows
line up. (An unscoped run still works and says so in a `# WARNING:` line; it is
for eyeballing a distribution, not for a before/after.)

`debt` is the source of "Bash results carry 76% of all re-read debt" — it ranks
by `result_tokens x turns_resident`, the same product this skill's rule uses, so
an early medium result outranks a late large one exactly as the rule says it
should. Rows join against `token-report.sh window` on `(window_start, model)`,
which is what lets a gateway total be decomposed rather than merely observed.

**Re-measure before citing a changed number, not before citing these.** The
figures above are stable and this skill says to cite them; the tool is for when
a specific before/after comes back ambiguous, which is the documented likely
outcome for at least one of the #782–#787 changes.

**Use the billing-weighted figure, not the raw one** (#787;
`docs/verification/subagent-prefix-e2e-787.md`). A spawn's first turn splits into
a shared system-prompt + tool-schema block that is byte-identical across spawns —
normally a **cache hit** at ~0.1x — and per-spawn bytes written at ~1.25x. The
cached half is only ~3% of what is actually billed, so the raw prefix
**overstates** the true cost of delegating. The two numbers landing so close
together is a coincidence of this sample, not an identity: the raw median rose
while the weighted one held.

One caveat that cuts the other way: ~1 spawn in 3 **misses** that cache and pays
~12x for the same bytes, which is a ~14.5k penalty on top. So the break-even is
genuinely noisy per-spawn. Treat ~24.6k as the expected cost and do not
delegate anything close to the line.

The multiplier is the part that is easy to forget and is usually decisive. A
40k-token survey result is not a 40k cost — sitting in context for 30 more
turns, it is the dominant line item in the session. That product, not the raw
result size, is what clears the prefix.

So the question is never "would a subagent be tidier". But it is not "is this
result times its residency bigger than ~24.6k" either — you cannot know either
factor yet. Those numbers are what make the shape test above *correct*; the
shape test is what you actually apply. The multiplier is the reason a wide
survey is nearly always worth delegating even when its result looks modest at
the moment it lands.

## Delegate — fan-out reading

This section enumerates the rule. The win is on **breadth**, where the reading
is wide and the answer is narrow:

- Surveying many files or a whole directory tree
- Tracing a convention or pattern across the repo ("how do the other skills
  do X")
- "Where is X handled?" / "what calls this?" when the location is unknown
- Any investigation you would open with a broad `grep -r` over the repo root
- Anything you expect to take more than a handful of tool calls to answer

Every one of these is a case where you cannot name the file and lines up front.
They also clear the break-even easily and have the best shape for it — a large,
disposable exploration collapsing to a short conclusion — but the naming test is
what you check, because it is the one you can answer before reading.

## Do NOT delegate — targeted reading

**A targeted read is cheaper inline, always.** These are the cases where you
*can* name the file and the lines, so delegation makes the agent slower *and*
costs more:

- Reading a known file, or a known line range (`sed -n '40,60p' file.sh`)
- Checking one function whose location you already know
- A single `git log` / `git show` on one path
- Anything whose answer is one `grep` you can already write
- Following up on something a previous subagent already reported

Over-delegation is a real failure mode, not a theoretical one: a one-line lookup
routed through a subagent pays ~24.6k to save a few hundred tokens, and adds a
round-trip of latency.

**But "borderline" means borderline in *shape*, not "I am unsure".** The tie-break
is a narrow one: it applies when you *can* name the file and lines and are only
wondering whether there are a few more like it. If you cannot name them, the
case is not borderline — it is fan-out, and it delegates. Treating uncertainty
itself as the tie-break is what produced 0 delegations against 49 qualifying
investigations (#978), because at the decision point an agent is *always*
somewhat uncertain; that is the condition the rule exists to resolve, not a
reason to default inline.

## Dispatch it at the sonnet tier

**Delegating to opus forfeits half the saving.** The repricing half only happens
if the subagent runs on a cheaper tier: measured on the same fleet window,
opus-5 costs **1.93x** sonnet-5 per token here (not 5x — `cache_read` dominates,
and its ratio is 0.5 vs 0.3). An opus subagent still keeps the exploration out of
the parent context, but pays parent-tier rates to do it.

Investigation is the shape sonnet handles well: the reading is wide but each
step is mechanical, and the judgment is concentrated in the short conclusion.

- **Subagent dispatch** — `Explore` (read-only, purpose-built for this) or
  `general-purpose`.
- **Inside a `workflow.js` harness** — pass `model: 'sonnet'` alongside
  `agentType` on the `agent()` call.

Reserve opus for stages where a wrong call compounds — an adversarial judge, a
final gate — not for reading files. That is the same rule the review and audit
harnesses already apply when they pin **only** their judge/verify stages to opus.

## Conclusions, not transcripts

**This is the half of the saving that repricing does not deliver, and it is lost
if the subagent dumps what it read.**

A delegated investigation must return:

- The answer, stated directly
- `file:line` anchors for anything the parent will act on
- What it ruled out, when that is load-bearing

It must NOT return: file contents, command output, a log of what it searched, or
"here is everything I found" followed by the raw material. If the parent ends up
holding the exploration anyway, the delegation bought nothing but a spawn prefix.

Say so in the dispatch prompt. An agent asked to "investigate X" will often
narrate; an agent asked to "return the answer and the file:line anchors, not
what you read" will not.

**The inline half has its own volume rule.** This skill routes the reading; it
does not bound the reads you keep. Once you can name the file and lines, ask for
the narrowest range that could answer the question — `/dev-core:reading-granularity`
(#786). The two rules point the same direction, and neither is a reason to skip
the other: delegating a survey does not license a 400-line read of the file it
pointed you at.

## The `SCOPE_DISCIPLINE` boundary — do not harmonize these

The review harness (`ship-issue/workflow.js`) tells its reviewers the **opposite
thing**: stop exploring, stay anchored to the diff, budget ~10 tool calls. That
is deliberate and it worked — per-reviewer Bash calls fell 31.5 → 2.2.

These two rules are not in conflict, because **they govern different agents**:

- `SCOPE_DISCIPLINE` bounds a **reviewer**, which already has the diff it needs
  and whose exploration is mostly re-derivation.
- This skill governs the **parent session's** investigation, where the reading
  is genuinely necessary and the only question is who does it.

Do not weaken `SCOPE_DISCIPLINE` in the name of delegation, and do not paste
delegation guidance into a reviewer prompt. A reviewer that starts dispatching
investigation subagents has reintroduced the unbounded exploration that
`SCOPE_DISCIPLINE` exists to stop, at a ~24.6k premium per spawn.

## When to Use

- A planning or audit phase that opens with broad code exploration
- Any point where you are about to run several wide `grep`/`find` calls
- Deciding whether a piece of reading is worth a subagent

## When NOT to Use

- Inside a review harness reviewer — see the boundary above
- When you already know the file and line
- When the answer is one command you can write now
