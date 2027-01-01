---
name: measure-bash-3-2-on-a-mac
description: "A Linux build of GNU bash 3.2.57 behaves differently from Apple's /bin/bash 3.2; confirm a macOS shell claim on the macOS CI job before building on it"
type: feedback
metadata:
  node_type: memory
---

"Real bash 3.2" has two meanings here. Apple's `/bin/bash` is the one this repo
supports. A GNU 3.2.57 built on Linux has the same version number and can still act
differently. In `set -e`, a failing `command x || true` ends the script on the Linux
build, and carries on on the Mac.

**Why:** issue #1950 was filed, planned and fixed from measurements on the Linux build.
It added a guard line to about 75 scripts. Six review cycles measured with the same
binary, so they agreed with it. The first macOS CI run showed that Macs never had the
problem, and that the guard only added one. PR #1956 was closed unmerged.

**How to apply:**

- Before planning a fix for a bash 3.2 defect, run its reproduction on Apple's bash: push
  a branch with a small control case to the macOS job, or ask the operator to run it.
- Keep a control that must fail without the fix in the macOS job. That is what caught it.
- `LIBRARIAN_BASH32` is fine for quick checks and syntax. It proves nothing about a Mac.

Related: [[issue-cause-may-be-falsified-by-measurement]],
[[parity-gate-hides-shared-defect]].
