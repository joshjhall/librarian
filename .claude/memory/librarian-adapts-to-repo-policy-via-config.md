---
name: librarian-adapts-to-repo-policy-via-config
description: "Librarian must not hard-code a working constraint (direct pushes to main, squash merges, code-owner review, where worktrees live); repo and host policy belongs in setup-time TOML config that the scripts read, never in prose"
type: feedback
metadata:
  node_type: memory
  originSessionId: bdb8375f-2b32-4b36-98ab-c7381fafaf00
  modified: 2026-12-15T05:26:28.858Z
---

Operator directive, 2026-12-15, recorded on issue 1368 and tracked as epic
1383: librarian **adapts to the repo's process**. It does not impose one.

- **Don't dictate a working constraint** unless it's absolutely needed, or so
  clearly a best practice that ignoring it is hard to justify. Otherwise support
  every reasonable process, and *recommend* the stronger option during setup.

- **Policy is config that code reads, not prose.** What's missing is an initial
  librarian setup/config step that writes **TOML**:

  - **system-level** config, in the Claude config dir: for example the worktree
    location and approving access to the librarian scripts;

  - **repo-level** config, at the repo root.

  The scripts read it directly. Configuring behaviour through skill prose
  doesn't work.

- Examples of what is **config, not an assumption**:

  - which ways of committing to the default branch are allowed (an enum, e.g.
    direct push / PR only);

  - whether squash merges are used;

  - code-owner review and extra approval for unattributed changes;

  - whether golems share the operator's admin identity (and so its ruleset
    bypass) or use their own.

- The operator **wants the strict settings on their own repos** (PR-only, R1/R2,
  extra approval). That is one valid configuration, not the default every user
  must accept.

**Why:** librarian installs on other people's hosts and repos (see
[[librarian-runs-outside-containers]]). A hard-coded constraint breaks a valid
workflow, and a constraint stated only in prose is silently ignored or
misapplied. The #1329 rulesets showed this: after R1/R2,
`bin/release.sh --full-auto` on `main` can no longer push, and R2's admin
bypass let same-identity golems skip the code-owner gate that a prose
trade-off said they would hit.

**How to apply:** when a change adds or assumes a repo or host policy (branch
protection, merge method, review rules, file locations, permissions), make it a
config key with a sensible default and a setup-time recommendation, read by the
script, and support both branches of it. If no config surface exists yet, flag
the assumption and point to the config-system epic (#1383) rather than
hard-coding it.
