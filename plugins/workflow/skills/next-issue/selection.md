# Next Issue — Priority Selection

On-demand companion for `SKILL.md` Phase 1. Load it when a run picks its own
issue, or when the pool refills a slot. A run given an issue number needs none of
this: its dependency check is in `dependency-queue.md`.

## Status Labels

Five labels track in-flight or not-ready work and prevent an issue from being
picked up:

| Label                   | Set by                        | Meaning                                               |
| ----------------------- | ----------------------------- | ----------------------------------------------------- |
| `status/in-progress`    | `/workflow:next-issue` (Phase 1)       | An agent has selected this issue and is working on it |
| `status/pr-pending`     | `/workflow:ship-issue` (Option 1) | A PR has been created; awaiting review/merge          |
| `status/commit-pending` | `/workflow:ship-issue` (Option 3) | Fix committed locally but not yet pushed              |
| `status/on-hold`        | Manual                        | Issue intentionally deferred; not ready to work on    |
| `status/blocked`        | Manual                        | Issue has an unresolved dependency; not ready to work |

The first four labels are **excluded** by the `--search` filter in every
priority query (see below) so that in-progress issues are never re-selected.
`status/blocked` is handled by the **blocked-by exclusion** (`dependency-queue.md`
§ Blocked-by Exclusion): it is filtered the same way, alongside parsed `Blocked by` / `Depends on` / native
blocked-by references.

## Priority Ordering

Query issues in this order — first match wins. This is a nested loop:
severity (descending) x effort (ascending), so critical+trivial issues are
picked first and low+large issues last.

### GitHub (`gh`)

```bash
# Loop through severity levels (most critical first)
for severity in critical high medium low; do
  # Within each severity, prefer smaller effort
  for effort in trivial small medium large; do
    gh issue list \
      --label "severity/${severity}" \
      --label "effort/${effort}" \
      --state open \
      --assignee "" \
      --search "-label:status/in-progress -label:status/pr-pending -label:status/commit-pending -label:status/on-hold -label:status/blocked" \
      --limit 1 \
      --json number,title,labels,body
  done
done
```

After the query returns a candidate, apply the **blocked-by exclusion**
(`dependency-queue.md`: parse `Blocked by`/`Depends on`/native `blockedBy`, check each referenced
issue's state): if any blocker is still open, skip the candidate with a
one-line note and continue the priority walk. The `-label:status/blocked` filter
covers the operator-set label cheaply; the per-candidate parse covers
body/native references the query can't express.

### GitLab (`glab`)

GitLab's `glab issue list` does not support negative label filters natively.
Fetch slightly more results and post-filter:

```bash
for severity in critical high medium low; do
  for effort in trivial small medium large; do
    # Fetch up to 5 and filter out status labels
    glab issue list \
      --label "severity/${severity}" \
      --label "effort/${effort}" \
      --not-assignee \
      --per-page 5 \
    | while read -r line; do
        # Skip issues with status/in-progress, status/pr-pending, status/commit-pending, status/on-hold, or status/blocked labels
        issue_num=$(/usr/bin/printf '%s\n' "$line" | /usr/bin/awk '{print $1}')
        labels=$(glab issue view "$issue_num" --output json | /usr/bin/grep -o '"status/[^"]*"')
        if ! /usr/bin/printf '%s\n' "$labels" | /usr/bin/grep -qE 'status/in-progress|status/pr-pending|status/commit-pending|status/on-hold|status/blocked'; then
          /usr/bin/printf '%s\n' "$line"
          break
        fi
      done
  done
done
```

### Collision-aware selection (pool refill)

The priority loop above picks the single highest-priority eligible issue. The
**blocked-by exclusion** is already part of that loop, so a candidate
with an open blocker is skipped before any collision logic runs — pool refill
inherits dependency-awareness for free. When the **orchestrate worker pool**
(Phase P) refills a free slot, it then layers an **in-flight collision check**
on top of that order: a freshly-picked issue whose work is predicted to overlap
an in-flight golem's files would collide on the merge train (#602), so the pool
prefers the next priority issue that is predicted **disjoint**.

The overlap prediction is heuristic — the candidate issue's `## Affected Files`
section plus its `component/*` labels vs each in-flight golem's changed files
(`gh pr view <N> --json files`, or the golem's issue `## Affected Files` before
it has a PR). The rule:

- Walk the priority order; pick the first candidate predicted disjoint from
  **every** in-flight golem **and** from any candidate already picked this sweep.
- A candidate with **no** predicted files is dispatchable but ranked last (don't
  starve the pool on pure uncertainty) — a slot is held only on a **predicted**
  collision, never on mere unknown.
- If only colliding candidates remain, **hold** the slot (leave it idle) rather
  than dispatch a guaranteed-colliding pick.

The actual consumer is `orchestrate/workflow.js` `mode: "pool"` (pure
computation); this section documents the shared heuristic where the priority
logic lives. A plain `/workflow:next-issue` run (no pool) ignores the collision check —
it selects strictly by priority.

### Fallback

If no labeled issues match, fall back to the oldest open issue (still
excluding status labels):

```bash
# GitHub
gh issue list \
  --state open \
  --search "-label:status/in-progress -label:status/pr-pending -label:status/commit-pending -label:status/on-hold -label:status/blocked" \
  --limit 1 \
  --json number,title,labels,body

# GitLab — fetch more and post-filter as above
glab issue list --per-page 5
```

## Where the labels come from

The priority labels (`severity/*`, `effort/*`) are created by the
`/review-audit:codebase-audit` command's issue-writer agents. This skill is designed to
consume those labels directly — no label mapping needed.
