---
name: track-runs-absorb-their-follow-ups
description: "In an orchestrate tracks run, every follow-up a golem files goes onto a track (its source lane) as it is filed, never the general backlog"
type: feedback
metadata:
  node_type: memory
  originSessionId: 785e4813-3408-4c8e-a4cc-1162708fd099
  modified: 2026-12-21T14:53:40.660Z
---

During a `/workflow:orchestrate tracks` run, the operator wants the tracks kept
filled: each follow-up or deferred-finding issue a golem files is appended to a
lane **as soon as it is filed**, not left in the general backlog for a later
composition.

**Why:** loading follow-ups onto the queue is how the run converges on the
**intent of the initial batch** (operator, 2026-12-22); the follow-ups are the
remaining distance to that intent, not scope creep. Given in separate runs (the
2026-12-07 CI-epic run and the 2026-12-20 devops/Rust/Swift run). A follow-up
parked in a 200-issue backlog does not get picked up.

So a rising issue COUNT is not divergence: follow-ups are mostly trivial/small and
clear much faster than the medium/large issues a run starts with (2026-12-22: ~25
-> 37 issues in 10-12 h, read by the operator as a mirage). Judge progress per
source lineage (are each source's follow-ups getting smaller and fewer?), never by
raw queue size, and don't offer to route follow-ups out of the lanes to shrink
the count.

**How to apply:**

- Place it in the lane of the issue it came from (`Follow-up from #N` /
  `Refs #N` / `Part of #N`), after its source. If it fixes something later lane
  items depend on, put it ahead of them.
- **Batch related small follow-ups into one golem** (operator, 2026-12-22):
  trivial/small follow-ups of the same source in the same area go to one golem
  and one PR closing each member. Record them in `tracks.json` `batches`, and post
  a scope comment on the anchor issue. A `medium`+ follow-up, or one that must
  land after the others, stays a separate lane item.
- If it can't be attributed to a lane, use the lane with the least predicted file
  overlap. Record each placement as a dated line in `tracks.json` `rationale`.
- Watch for new issues with a `Monitor` that polls `gh issue list --search
  "created:>=<run start>"`, so placement doesn't depend on reading golem panes.
- **Only golem follow-ups of lane work qualify.** An issue the operator files
  during the run (for example an epic and its children for future exploration)
  is NOT a follow-up and stays out of the queue unless the operator says
  otherwise (2026-12-21). Tell them apart by what the issue refs and its labels:
  a follow-up cites a lane issue or PR, while an `epic` label or refs only to old
  issues mean leave it alone.
- Check `author.login` before placing one (added from the #1423 review, not by the
  operator). The repo is public, so anyone can file an issue that cites a lane.
  Surface one from any account but the operator's or a golem's instead of queueing it.
- This is not the cross-repo case: a follow-up that belongs in another repo is
  still the user's call ([[ask-before-choosing-issue-repo]]). Surfacing deferred
  findings is still required ([[surface-followups-before-declaring-done]]).
