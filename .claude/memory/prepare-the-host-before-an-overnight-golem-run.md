---
type: feedback
name: prepare-the-host-before-an-overnight-golem-run
description: Set the push slot cap in tmux's global environment before launching several golems on one host, because running sessions never pick it up
---

When several golems share one host, let **one** pre-push suite run at a time, and set
that up **before the first golem launches**:

```bash
tmux set-environment -g LIBRARIAN_PREPUSH_SLOTS 1
tmux set-environment -g LIBRARIAN_PREPUSH_SLOT_WAIT 5400
```

If no tmux server is running yet, set both right after the first launch and give that
first golem the values by directive. Remove them after the run with
`tmux set-environment -gu <NAME>`. They also go when the tmux server exits.

**Why:** the default cap grows with the core count, so it let two suites overlap on this
host. That was enough to make tests with short time limits fail on code that was fine,
and each false failure cost another full push. tmux hands its global environment only to
**new** sessions. In the 2026-12-27 run, one golem was already running when the cap was
set. It pushed without the cap, and two suites overlapped again.

**How to apply:**

- For a golem that is already running, send a directive to put both variables in front of
  its own `git push`.
- Tell each golem that a push may wait up to 90 minutes, and to run it in the background
  and not kill it. See [a hanging push is the pre-push suite](/push-hang-is-the-prepush-suite.md).
- When a timing test fails, check for a second suite on the host before you blame the code.
- Watches started with the Monitor tool stop after 30 minutes. Restart each one when it
  expires. A restarted gate watch reports gates that are still open again, so check the
  pane before you treat one as new.
