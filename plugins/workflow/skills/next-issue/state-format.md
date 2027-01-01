# Next Issue — State & Reference

Reference companion for `SKILL.md`. Load this at the start of every
`/workflow:next-issue` invocation for the state file schema and branch naming rules.
Load `selection.md` only to pick an issue by priority, and `reset-points.md` only
to suggest a `/clear`.

---

## State File

Path: `.claude/memory/tmp/next-issue-{N}.json`

Where `{N}` is the issue number (e.g., `next-issue-101.json` for issue #101).

### JSON Schema

State files are JSON validated against
`schemas/next-issue-state.schema.json` (co-located in this skill directory).
Write using the Write tool:

```json
{
  "version": 2,
  "issue": 101,
  "title": "Fix critical auth bypass in session handler",
  "phase": "implement",
  "branch": "fix/issue-101-auth-bypass",
  "plan": "Validate session token expiry before granting access",
  "started": "2026-02-27",
  "platform": "github",
  "autonomy_level": 3,
  "contexts": ["security", "auth"],
  "active_loops": ["make-it-work", "make-it-secure", "make-it-tested"],
  "checkpoint": {
    "completed_phase": "plan",
    "key_decisions": [
      "Using environment variable for timeout, not config file",
      "Session.ts needs backward compat with existing JWT tokens"
    ],
    "files_modified": [],
    "files_planned": [
      "src/config/timeouts.ts",
      "src/auth/session.ts",
      "tests/auth/session.test.ts"
    ],
    "warnings": [
      "Tests currently mock the timeout value — must update mocks"
    ],
    "next_action": "Begin implementation loop: make-it-work"
  }
}
```

### Fields

| Field          | Required | Description                                          |
| -------------- | -------- | ---------------------------------------------------- |
| `version`      | yes      | Always `2` (JSON format)                             |
| `issue`        | yes      | Issue number (integer)                               |
| `title`        | yes      | Issue title (string)                                 |
| `phase`        | yes      | Current phase: `select`, `plan`, `implement`, `ship` |
| `branch`       | no       | Branch name (set after select)                       |
| `plan`         | no       | One-line plan summary (set after plan)               |
| `started`      | yes      | ISO date when work began                             |
| `platform`     | yes      | `github` or `gitlab`                                 |
| `autonomy_level` | no     | Autonomy level 1–4 per `orchestrate/autonomy-levels.md` (#174) — the sole autonomy field. Set via `--level N`; absent → L1. `severity/critical` caps at L3 |
| `plan_comment_url` | no   | URL of posted plan comment (L4 plan-auto-passed path only) |
| `batch`        | no       | Every issue this run resolves, the anchor (`issue`) first; only the anchor if reduced to it. Absent: ship looks the scope up (`batch-scope.md`) |
| `contexts`     | no       | Domain contexts for this issue                       |
| `active_loops` | no       | Implementation loops to execute                      |
| `checkpoint`   | no       | Phase transition checkpoint (see below)              |

The `autonomy_level` value is **computed by**
`${CLAUDE_PLUGIN_ROOT}/scripts/autonomy-resolve.sh level …` (#190), not
hand-derived — the description above tabulates what that resolver emits. (The
resolver also emits runtime-only `plan_gated`/`perm_mode` dispositions; those are
consumed in-session, not persisted. The `autonomous`/`plan_gated` state-file
mirror fields were dropped in #215.)

### State Lifecycle

**Write state** — use Write tool with the JSON above.

**Clear state** — after successful ship, delete the per-issue state file
(`.claude/memory/tmp/next-issue-{N}.json`).

**Discovery** — to find all active state files:

```bash
ls .claude/memory/tmp/next-issue-*.json 2>/dev/null
```

If no `.json` files found, check for legacy `.md` files:

```bash
ls .claude/memory/tmp/next-issue-*.md 2>/dev/null
```

This returns all in-progress issue state files. Used by Phase 0 for resume
disambiguation when multiple agents are working in parallel.

**Stale state detection** — before offering to resume, validate:

1. Check if the issue is still open:
   - GitHub: `gh issue view {N} --json state --jq .state`
   - GitLab: `glab issue view {N}`
1. Check if the branch exists: `git branch --list {branch}`
1. If issue is closed or branch is gone → silently delete the state file and
   proceed to Phase 1 (don't ask the user about stale work)

---

## Checkpoint

The `checkpoint` object captures context that survives a `/clear` reset. It is
written to the state file before each reset point so the next phase can pick
up with full context.

### What to Capture

| Field             | Content                                                     |
| ----------------- | ----------------------------------------------------------- |
| `completed_phase` | Phase that just finished                                    |
| `key_decisions`   | Non-obvious choices that affect downstream work             |
| `files_modified`  | What changed so far (avoids re-scanning)                    |
| `files_planned`   | What still needs to change                                  |
| `scope_expansions` | Decomposition the plan lens added to scope, or a recorded decline (#756) — see `plan-sizing.md`. Marks the growth PLANNED so `drift-detect` does not read it as scope creep |
| `handoff_marker`  | Present only when this checkpoint was written to act on a `handoff` verdict (#1056). Carries the `context-budget.sh` reading that triggered it (`context_tokens`, `threshold`, `floor`, `pct_of_threshold`, `at`) plus `r_measured` — the re-orientation requests the RESUMED session spent, filled in by that session, `null` until then. **Fail-open**: absent or malformed means "R unknown", never an error or a blocked resume. Protocol: `handoff-protocol.md` § Recording `R` at a handoff |
| `warnings`        | Discoveries the next phase should know about                |
| `next_action`     | Explicit directive for post-reset pickup                    |
| `loop_state`      | Implementation loop progress (completed/remaining/criteria) |

### Good vs Bad key_decisions

**Good** (non-obvious, affects downstream):

- "Using environment variable for timeout, not config file"
- "Session.ts needs backward compat with existing JWT tokens"
- "Chose merge commit over squash — agent made 3 distinct logical changes"

**Bad** (derivable from code or too vague):

- "Modified session.ts" (that's what `files_modified` is for)
- "Fixed the bug" (no useful context)
- "Used TypeScript" (obvious from the codebase)

### When to Write Checkpoints

Write or update the checkpoint before every reset point (`reset-points.md`). Each
checkpoint overwrites the previous one — only the most recent phase transition
matters.

---

## Branch Naming Convention

Format: `{prefix}/issue-{N}-{slug}`

### Prefix Derivation

Derive from issue labels. First match wins:

| Label pattern       | Prefix      | Example                         |
| ------------------- | ----------- | ------------------------------- |
| `type/bug` or `fix` | `fix/`      | `fix/issue-101-auth-bypass`     |
| `type/feature`      | `feature/`  | `feature/issue-42-user-search`  |
| `type/docs`         | `docs/`     | `docs/issue-55-api-reference`   |
| `type/test`         | `test/`     | `test/issue-60-add-unit-tests`  |
| `type/refactor`     | `refactor/` | `refactor/issue-70-split-utils` |
| (no type label)     | `chore/`    | `chore/issue-99-update-deps`    |

### Slug Derivation

From the issue title:

1. Lowercase the title
1. Replace non-alphanumeric characters with hyphens
1. Collapse consecutive hyphens
1. Trim to 40 characters max
1. Remove trailing hyphens

Example: `"Fix Critical Auth Bypass in Session Handler"` →
`fix-critical-auth-bypass-in-session-handler` → trimmed to `fix-critical-auth-bypass-in-session`

### Branch Creation

Always branch from the latest remote base. `{base}` is the `base=` that
`<skill-base-dir>/../../scripts/base-ref.sh` prints (`ship-issue/base-branch.md`); a
name holding a `'` is reported, never used:

```bash
git fetch origin '{base}'
git checkout -b {prefix}/issue-{N}-{slug} 'origin/{base}'
```

---

## Integration Notes

### git-workflow

Follow commit conventions from the `git-workflow` skill:

- Conventional commit prefix: `feat:`, `fix:`, `chore:`, `docs:`, `test:`,
  `refactor:`
- Include `Closes #{N}` in the commit body, or `Refs #{N}` where the repo forbids closing
  keywords (`ship-issue/closing-keywords.md`)
- Keep subject under 72 characters, imperative mood

### development-workflow

For `effort/medium` and `effort/large` issues, load
`development-workflow/phase-details.md` and follow its phased approach:

- Phase 1 (Make it Work) — get the core change working
- Phase 2 (Make it Right) — clean up, add proper error handling
- Phase 3 (Make it Tested) — add/update tests

For `effort/trivial` and `effort/small` issues, a brief inline plan suffices.

### Commit Message for Issue Closure

**CRITICAL**: Every commit MUST include `Closes #{N}` in the body. Without
this, the issue will not auto-close when the PR is merged. The exception is a repo that
sets `merge.closing_keywords = "forbid"`: there it is `Refs #{N}`, and must not be `Closes`.
Commit from a file, never with `-m`: `ship-issue/message-files.md`.

```text
{type}({scope}): {description}

{optional body explaining the change}

Closes #{N}
```

Where `{type}` matches the branch prefix (`fix` → `fix:`, `feature` → `feat:`,
`refactor` → `refactor:`, etc.).

**Verification**: After committing, run `git log -1 --format=%B` to confirm
that trailer is present: `Closes #{N}`, or `Refs #{N}` in such a repo. If missing, amend to add it.
