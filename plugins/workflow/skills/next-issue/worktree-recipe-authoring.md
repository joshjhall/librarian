# Authoring Worktree-Safe Recipes

For whoever adds or edits a `bash` recipe in `next-issue/`, `ship-issue/` or
`golem/`. The rule itself, with the measured spellings and the two rewriting
patterns, is in `worktree-safe-recipes.md`; read that first. A run that only
follows recipes does not need this file.

## The feed-path exemption that was wrong

An earlier draft of the rule exempted the `golem-notify.sh` and
`golem-inbox.sh` recipes as "the **detached-golem feed path** — run by the
orchestrator or by a human in the main checkout, so never isolated."

**That was false, and it was measured false**: piping to `golem-notify.sh` with
a `${CLAUDE_PLUGIN_ROOT}` path *is* refused in an isolated session. The error was
confusing the **reader** of the feed with its **writer**. The orchestrator reads
the feed from the main checkout — but the golem that *emits* a `DEAD-END:` or
`ESCALATION:` event is the isolated one, and in a solo `/workflow:golem` run
there is no orchestrator at all. Those recipes are now respelled like every
other isolated one.

Two lessons worth keeping, since this is the third time in one change that an
asserted boundary turned out wrong:

- **"Which actor runs this?" is the question**, not "which subsystem does this
  belong to?" A script's *name* says nothing about the session that invokes it.
- **An exemption is a claim about runtime behavior, so measure it.** This one
  cost nothing to check — one refused command in an isolated session — and it
  had been sitting in the issue's own evidence table the whole time.

`golem-status.sh` and `golem-attach.sh` genuinely are human/orchestrator-side
(the human runs them to *watch* or *attach to* a golem, from the main checkout),
which is why they keep the plain spelling.

## The upstream fix

Exporting `CLAUDE_PLUGIN_ROOT` into the Bash environment would retire the
`${CLAUDE_PLUGIN_ROOT}`-half of this workaround entirely. That is a **Claude Code
harness** change, not a librarian one — noted so the next reader knows the rule
is a workaround with a known upstream resolution, not a permanent
convention.

## Enforcement

`tests/lint-worktree-recipes.sh` (run by `tests/run-all.sh`, so it gates CI and
pre-push) scans fenced `bash` blocks in the three affected skills and fails on a
refused spelling. Mark a deliberate exception with a
`# worktree-safe-exempt: <reason>` comment inside the block — a real reason,
checkable against the boundary table in `worktree-safe-recipes.md`, not a blanket suppression.

Two gaps the gate cannot close, both stated rather than left implicit:

- **Bare command substitution** (only the `eval "$(...)"` shape is flagged).
  A bare `$(...)` is genuinely refused too, but it fails *loudly* (the step
  stops) where the `eval` shape fails *silently*, and sweeping it would touch
  ~31 further recipes. Filed as **#819**.

- **Inline prose directives.** The gate scans fenced `bash` blocks only, so a
  sentence like *"Resolve the disposition with
  `${CLAUDE_PLUGIN_ROOT}/scripts/autonomy-resolve.sh gate …`"* is invisible to
  it — yet it instructs an invocation just as a fenced block does. These span
  several scripts, not just `autonomy-resolve.sh`: `workflow-wall-timeout.sh`
  and `recover-journal-partials.sh` have them too. **Whenever you follow an
  inline `${CLAUDE_PLUGIN_ROOT}` reference inside a worktree, apply Pattern 1 or
  2 by hand** — the gate will not remind you.

  **Deliberately not enumerated here.** An earlier draft named a count and a
  file list; it was wrong within one review cycle, which is precisely how #809's
  false note came about. Distinguishing a directive from a discussion is a
  judgment a prose scanner cannot make, so instead of a census that rots,
  `tests/lint-worktree-recipes.sh` pins the inline **population** and fails when
  it grows — re-derive the current set with:

  ```bash
  # worktree-safe-exempt: a grep OVER the corpus, not a recipe that runs in one
  grep -rn 'CLAUDE_PLUGIN_ROOT' plugins/workflow/skills/{next-issue,ship-issue,golem}/
  ```

  Widening the fenced corpus to prose is not the fix: it would flag these very
  files, and every discussion of the rule — the self-contradiction the
  fenced-block scoping exists to avoid.
