---
name: ask-at-the-review-limit
description: "When a PR uses up its review cycles with something still blocking or unreviewed, ask the operator each time; never raise the limit or merge alone"
type: feedback
metadata:
  node_type: memory
---

When a golem's PR reaches its review-cycle limit (5 at L4) with a finding still
blocking, or with a commit no reviewer has seen, stop and ask the operator **each
time**. An earlier approval covers only the PR and the cycles it named.

**Why:** the operator decides whether another cycle is worth its cost. In the
2026-12-22 to 2026-12-25 run they usually chose to fix first and then run one more
cycle, and sometimes accepted low-severity findings with a stopping rule.

**How to apply:**

- Bring the finding, its severity, a recommendation, and what would still block
  the merge. Don't assume the usual answer.
- Pass the approved terms to the golem word for word, including the new limit.
- No question is needed when the last review was clean and a rebase moved the head:
  review the new head again.
- Wait for the answer ([[never-timeout-human-gate]]). A limit stop is not
  convergence ([[cap-stop-is-not-convergence]]).
