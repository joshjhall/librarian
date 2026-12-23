# Capping concurrent pre-push suites (#1604)

Status: **complete.** Measured 2026-12-23 on one 10-core container.

**The cap roughly halves the load, but four pushes at once take longer to all
finish.** With 2 slots, the first two pushes run as fast as a push on its own, and
the last two wait for them.

## Setup

Four clones of this change, each with a one-line change to
`plugins/workflow/scripts/context-budget.sh`. Four `bin/prepush-quality-gates.sh`
runs start together, each a real narrowed suite with four shards in parallel.
"Before" is `LIBRARIAN_PREPUSH_SLOTS=0`, which runs them all at once as the hook did
until now. "After" is 2 slots, the default on 10 cores. All 17 pushes passed.

## Results

| Phase, in the order run | Each push (s)      | Mean (s) | All four done (s) | Mean load | Peak load |
| ----------------------- | ------------------ | -------: | ----------------: | --------: | --------: |
| Before, pair 1          | 164, 164, 165, 165 |      165 |               165 |      20.5 |      28.7 |
| After, pair 1           | 102, 103, 238, 239 |      171 |               239 |      16.1 |      37.6 |
| One push on its own     | 83                 |       83 |                83 |         - |         - |
| After, pair 2           | 84, 84, 208, 209   |      146 |               209 |      10.8 |      14.9 |
| Before, pair 2          | 183, 183, 183, 184 |      183 |               184 |      19.2 |      26.4 |

Pair 2 is the better comparison. It ran in the reverse order, and each phase waited
for the load average to fall below 6. In pair 1 the "after" phase started at load
17.8, left over from the phase before it. Other golems were working on the box
throughout, so treat single figures as rough.

## What it shows

- **All four done: slower, by 25 s (pair 2) and 74 s (pair 1).** Four suites at once
  each take about twice as long as one, not four times, because a suite does not
  keep four cores busy. Running them two at a time gives up some of that overlap.
- **Mean time per push, with four at once: about even or better.** It went from
  183 s to 146 s in pair 2, and from 165 s to 171 s in pair 1.
- **Load: about half in pair 2,** which is what the cap is for: other golems' own
  work competes with two suites instead of four.
- **One push on an idle host: about 7 ms slower.** That is what taking and freeing a
  free slot costs (ten rounds in 68 ms), and nothing else changes. The 83 s run above
  has no uncapped run to compare it with.

If total time for a burst of pushes matters more than load, raise
`LIBRARIAN_PREPUSH_SLOTS`. Values other than 2 were not measured.
