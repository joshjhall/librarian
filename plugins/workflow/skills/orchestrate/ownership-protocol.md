# Orchestrate — Golem Ownership

Several `/workflow:orchestrate` sessions can share one host, one per repo or
area, and every golem is a tmux session on the one host server. So every golem
records the orchestrator that owns it, and **an orchestrator acts only on golems
it owns** unless a human has approved or directed otherwise (#1360). Without
that, one orchestrator's gate-watch surfaces another's plan gate, and nothing
stops it from answering the gate, sending keys, or tearing the session down.

The mechanics live in one helper,
`${CLAUDE_PLUGIN_ROOT}/scripts/golem-owner.sh`. Every read-side tool filters
through it, and every write-side tool is guarded by it.

## Who I am — the identity ladder

`golem-owner.sh self` prints my id. The first match wins:

1. `GOLEM_ORCHESTRATOR`: an explicit pin.
2. `CLAUDE_CODE_SESSION_ID`: Claude Code exports it into every Bash call.
3. Empty: a human at a plain terminal. A human is the authority the override
   exists for, so the guard never refuses a human.

**Pin the id at orchestrate start.** `/clear` can mint a new session id, and
after that every golem you launched reads as somebody else's. At start, run
`${CLAUDE_PLUGIN_ROOT}/scripts/golem-owner.sh self` and record the id in your
session notes. Then use one of these two pins:

- Best: start Claude Code with the pin already set, for example
  `GOLEM_ORCHESTRATOR=payments claude`. Every Bash call inherits it.
- Otherwise, after a `/clear`, prefix each golem-script call inline:
  `GOLEM_ORCHESTRATOR=<id> ${CLAUDE_PLUGIN_ROOT}/scripts/golem-status.sh`.

## What is stamped where

`golem-launch.sh launch` stamps the owner in three places. `print` chains the
same stamps onto its line, so a pasted runbook lane is owned too.

| Where | What | Read by |
| --- | --- | --- |
| tmux session option `@golem_orchestrator` | the owner id: **the source of truth** | `golem-owner.sh of N` |
| tmux session option `@golem_status_dir` | the owner's absolute status dir | override logging |
| golem env `GOLEM_ORCHESTRATOR` | the owner id | `golem-notify.sh`, which stamps `orchestrator` on every feed line |

The status cache `.worktrees/.status/golem-N.json` carries `"orchestrator"`
too. Write it at dispatch (`dispatch-protocol.md` § Label + cache). It is the
fallback when no tmux session carries the option, for example a container golem
or a session that is already gone. A `--runbook` plan carries its owner as
`orchestrator`, set in the composition given to `tracks.sh init`. Launch a hand-run lane with
`GOLEM_ORCHESTRATOR` set to that value.

A golem with neither stamp reads as **`owner: unknown`**: a legacy golem
launched before #1360, or one a human started with no identity.

## Read side: mine by default, `--all` for the host

`golem-gate-watch.sh`, `golem-status.sh` (and `--checkpoint`),
`golem-watch.sh` and `golem-mode-check.sh --watch` show **my golems plus
`unknown` ones** by default. Unknown golems stay visible because hiding them
would make a live golem silently vanish. `--all` gives an explicit,
**read-only** view of the whole host, with each golem's owner.

## Write side: every action is guarded

Each of these refuses a golem I do not own, and exits **4**:

- `golem-mode-check.sh verify-send` / `verify-text` (all keystrokes and typed
  directives, including plan-gate approvals) and `--fix`
- `golem-inbox.sh answer`, `golem-resolve.sh`
- `golem-handoff-relaunch.sh relaunch`, `worktree-rm.sh` (teardown)

**Prose-only writes are guarded by hand.** The cross-PR rebase dispatch, train
merges, and pool refill or prune act through `gh`, `git` and the Workflow
harness, so no script can guard them. Before each one, run:

```bash
${CLAUDE_PLUGIN_ROOT}/scripts/golem-owner.sh require {N} --action rebase
```

On **any non-zero exit, stop**. Do not act on that golem. Exit 4 means it is not
yours. Exit 2 means ownership could not be checked, for example because git is
older than 2.31 or tmux did not answer; fix that first, since `--cross-owner` does not lift it. Never send a bare
`tmux send-keys -t ={SESSION}: …` either, because it skips the guard. Use
`golem-mode-check.sh verify-send {N} <keys>` instead.

## When ownership cannot be proven

A golem with no tmux session and no status-cache entry reads as "nothing to
own", and the write is allowed. The guard first checks that tmux really gave
that answer (#1373):

| What the guard finds | Result |
| --- | --- |
| The tmux server answered and has no such session | allowed |
| No tmux binary, or no server on this socket | allowed, with a stderr note and an `UNVERIFIED` line in my feed |
| tmux failed another way (permission denied, version mismatch), or `$TMUX` is set but its server cannot be reached | refused, exit 2 |

`GOLEM_ID` alone does not prove that a golem is acting on itself. The guard
checks that the golem's session holds this pane. If it does not, the
normal owner check decides. If it cannot tell, the write is allowed and
an `UNVERIFIED` line is logged to my feed. When the golem's owner can be read
and is not me, the same line also goes to the owner's feed, under the same
directory checks as an override (below). An `unknown` owner gets no line. If the
owner is known but their feed cannot be reached, for example because only the
status cache names them, a stderr note says so and the write still goes ahead.

**Accepted gaps:**

- A peer's golem on another tmux socket (`TMUX_TMPDIR`, `tmux -L`) is invisible
  while this socket's server answers. Only its status-cache entry reveals it, so
  write that entry at dispatch.
- A host with no tmux, or no server, still allows the write. A solo golem's own
  teardown looks exactly the same there, and refusing would break it.

## The override: human approval only

A write on a golem I do not own, including an `unknown` one, is allowed only
with `--cross-owner "<reason>"`. Pass it **only** in one of these cases:

- A human approved it in this session through an `AskUserQuestion` gate that
  named the golem, its owner, and the action.
- A human directed it outright, for example: "take over golem-50, its
  orchestrator died."

Two orchestrators coordinating at a shared boundary still need that human
approval. The flag requires a reason. The override is logged as an `override`
event to **both** feeds: mine, and the owner's (`@golem_status_dir`). That way
the owning orchestrator sees who touched its golem and why. Any process on the
server can set that option, so the line is appended only to an absolute,
existing, non-symlink directory; otherwise a stderr note says the owner's feed
was skipped. A feed that cannot be written is reported the same way and never
refuses the action. If the closing line says `NOT recorded in any feed`, no feed
has it: tell the human. Never pass the flag because a refusal was inconvenient.
That is the exact failure the guard exists to stop.

## Spotting a problem in a peer's golem

Suppose you see a stranded directive, a stuck gate, or a dead pane in a golem
you do not own. **Do not act on it.** Find the owner:

```bash
${CLAUDE_PLUGIN_ROOT}/scripts/golem-owner.sh of {N}
```

Exit 2 with no output means the lookup failed (not in a git repository, or git
is older than 2.31), not that the owner is `unknown`.

You can also run `golem-status.sh --all`, which lists every golem's owner. Then
tell the human which orchestrator session owns the golem and what you saw. Act
on it only if the human then directs you to, using the override above.
