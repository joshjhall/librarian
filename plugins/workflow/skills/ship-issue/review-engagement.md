# Review engagement floor (#1111)

Companion to `adversarial-review-step.md` and `ci-review-protocol.md`. A review
dimension can **succeed and say nothing**: return `findings: []` from a lone
`StructuredOutput` call (~53 output tokens) having opened no file. Measured
across 250 reviewer runs, 54 (21%) did exactly that, 17 of them `security`, and
the harness counted every one clean. This is the success-side sibling of #846,
where a dimension *dies* and its null collapses into clean.

## The two detectors

The harness cannot measure engagement by itself. `agent()` returns only the
schema-validated object, and `budget.spent()` is pooled across the barrier. So
there are two detectors, and both report into one field.

| Detector | Where | Signal |
| --- | --- | --- |
| Evidence contract | `workflow.js` (`classifyEngagement`) | `findings: []` with an empty `checked`, or a code-reading dimension whose `checked` is all `diff-only` |
| Transcript measurement | `scripts/review-engagement.sh` | the run whose answer the harness kept made zero investigative tool calls, and the dimension produced no finding |

A dimension that `classifyEngagement` flags is re-dispatched **once on opus**
before it is reported. Only flagged dimensions are retried, so an engaged cycle
costs nothing extra.

## Which run is judged

A dimension the harness retried has two runs in the transcript. The script
judges the run whose answer the harness **kept**, and it decides that without
relying on run order. File-name order is effectively random, and the journal
can be absent.

- **One run:** that run.
- **`retry_succeeded: true`:** the opus run. The retry is the only `opus`
  dispatch, so the script identifies it by model, not by position.
- **`retry_attempted: true` but not succeeded:** the sonnet run. Its result
  stayed in place.
- **No retry signal** (an older harness): flagged only if **every** run made
  zero calls. An ambiguous case can never produce an unengaged verdict.
- **Retry signal, but the model filter selects no run** (usually because no
  run's model could be attributed and it reads `unknown`): the no-signal rule
  above, plus a stderr `WARNING` naming the dimension. An empty subset must
  not skip the dimension, or an unengaged kept retry would go unflagged
  (#1133).

## Which dimensions may be diff-only

`CODE_READING_DIMENSIONS` in `workflow.src/72-verdicts.js` (security,
correctness, tests) is the **one** list. These dimensions answer questions about
code that the diff hunks only partly show. `scope-drift` compares the diff
against the issue, and `decomposition` judges the pre-scan's size numbers, so
both are **legitimately diff-only**. Flagging them would retry them every cycle
and block convergence forever. The harness stamps the distinction as
`dimension_engagement.<dim>.requires_code_reading`, and the transcript detector
reads that flag rather than keeping its own copy of the list.

An empty `checked` is unengaged for **every** dimension, because the answer
names nothing it examined.

## Result fields

| Field | Set by | Meaning |
| --- | --- | --- |
| `checked` (per dimension, in the schema) | reviewer | each `{target, how}` it examined; `how` is `read`, `grep`, `ran`, or `diff-only` |
| `unengaged_dimensions` | both | dimensions that returned without reviewing; each is also in `dimensions_skipped` |
| `dimension_engagement.<dim>` | harness | `engagement`, `checked` count, raw `findings` count (before the judge), `retry_attempted` (selected for the opus re-dispatch), `retry_succeeded` (that re-dispatch ran and returned; `false` when skipped at the budget floor or nulled), `requires_code_reading` |
| `dimension_metrics.<dim>[]` | script | `{tool_calls, output_tokens, model}` per run in dispatch order (two entries after an opus retry) |
| `engagement_measured` | script | `false` when the transcript dir held no `review:*` agents, so nothing was measured |

A non-empty `unengaged_dimensions` forces `budget_exhausted: true` and
`clean: false`. It is **not** `no_review_signal`: an unengaged cycle is charged
against `REVIEW_MAX_CYCLES`, so a dimension that disengages every cycle
dead-ends visibly at the cap instead of looping uncounted.

## Convergence

`review-convergence.sh` reads `unengaged_dimensions` **from the result file**
(rule `C2b-unengaged`, directly under `C2-partial`). It does not rely on the
caller passing `--partial true`. A zero from a dimension that did not look is
not the zero that `C4-zero` treats as convergence.

## Saving the result

`review-result.sh save` runs the measurement (#1314). Call it once per cycle,
after the harness returns and before the convergence check. Both review loops
carry the recipe.

The harness has no filesystem, so it cannot write `attempt<k>.json`. Claude Code
records what each finished run returned, and the script copies that record. It
takes no result content, because the golem must never author its own review
verdict: the auto-mode classifier blocks such a write, and it is right to.

It exits 1 and leaves **no** `attempt<k>.json` when:

- the run did not complete, or its record is missing
- the run did not use the bundled harness (one substituted through
  `LIBRARIAN_HARNESS_SHIP_ISSUE` never saves), or left no reviewer transcript
- the record belongs to another issue, run, or earlier attempt
- `attempt<k>.head` is missing: both loops write it just before the harness starts
- the write or the measurement fails

On `measured=false`, say so in the cycle report. That cycle selected no review
dimension, so there was nothing to measure.

## No result

A failed save leaves the cycle without a result, and so does a stop at the
wall-time bound, because a stopped run returned nothing. Such a cycle is never
clean. Do not write the file, skip the review, or ask an operator to choose
between them. The convergence check cannot run without the file, so its caps do
not apply. Bound the rerun here:

1. Advance **both** `attempt` and `cycle`, and omit the delta args. Later checks
   take `--prev-result` and `--prev-delta-lines` only from cycles that were saved.
1. **Take the dead-end** when either cap is reached, or when a save fails twice in a
   row for the same reason. A repeat means the environment is broken (Claude
   Code's record layout moved, `jq` is missing), and another review will not fix it.
1. Otherwise rerun the cycle.

A stopped run's recovered partials feed resolve-or-defer only. Never build a
result file from them.
