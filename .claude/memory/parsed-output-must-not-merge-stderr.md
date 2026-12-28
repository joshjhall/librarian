---
type: feedback
title: Parsed output must not merge stderr
description: "gh 2.106 prints a multi-line `hint:` on stderr after `gh pr view`; a 2>&1 capture that is then parsed breaks, and a stub that is silent on stderr never shows it"
---

**Never parse a capture that has stderr merged in.** A CLI may write extra text
to stderr on a *successful* call, and that text changes from version to version.
Measured 2026-12-04 on gh 2.106.0: `gh pr view --json headRefOid --jq
.headRefOid` writes the SHA to stdout, then a multi-line `hint: … gh event
listen …` block to stderr. `gh pr checks` printed no hint in the same session, so
whether this bites depends on the verb as well as the version.

`bounded_run` (`plugins/workflow/scripts/bounded-run.sh`) used to relay stdout
and stderr as one stream, so every caller was a `2>&1` call site without writing
`2>&1` itself. It has kept them apart since #1424, so today only an explicit
`2>&1` merges. `ci-wait.sh`'s `resolve_head` required the whole capture to be a
SHA, so on PR #1293 every poll died at exit 3 and the waiter could not run.

**An empty stdout is the worst case.** `bin/regression-tier.sh` looked up an open
issue with `2>&1`. With none open, the hint was the whole capture, so it was read
as the issue number and the failed run was never filed.

**The test suite could not see it.** The stub `gh` printed its answer and
nothing on stderr, so a merged capture and a clean one were the same bytes. This
is the [stub built around the bug](/stub-built-around-the-bug-only-confirms-it.md)
shape reached from the other side: the stub's *silence* is the unexamined
contract. Only the first live run caught it.

**Why:** what happens depends on how the capture is parsed. An exact match fails
loud (exit 3, as here). A `grep` or substring match can silently match or miss.
`jq` over the capture either errors or reads a partial result. The quiet forms
are the [vacuous-scan](/vacuous-scan-reads-as-a-clean-verdict.md) family: a
verdict that reads as clean. A gh upgrade on one host is enough to trigger it,
with no change to the repo.

**How to apply:**

- Capture stdout on its own, and send stderr to a file for the fail-loud message.
  Extracting the expected line from a merged capture is a stopgap, not the fix.
- In a stub for any external CLI, make the **success** path write realistic
  stderr noise, not only the error paths. Then assert that the parsed value is
  still exact.
- When a new flag is dogfooded, run the branch's own script. The installed
  plugin under `/opt/librarian` lags the branch, so it rejected `--expect-head`
  with exit 2. The background task still reported exit 0, which was the
  [wrapper's exit code](/background-task-exit-code-is-the-wrappers.md).
