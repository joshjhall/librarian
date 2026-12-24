# review-audit

Part of the [librarian](../../README.md) Claude Code plugin marketplace.

Codebase audit and diff review: a periodic whole-codebase sweep
(`/review-audit:codebase-audit`) and a shared `check-*` suite that runs both in audit mode
(over the whole tree) and review mode (over a diff). Findings are grouped by
category and routed to a chosen **objective** — filed as actionable
GitHub/GitLab issues, or written as structured files under `./audit/{timestamp}/`
— always alongside a report summary. The audit never produces "nothing": every
run yields durable artifacts.

## Skills (14)

- `codebase-audit` — periodic full-codebase sweep (tech debt, security, test
  gaps, architecture, docs); creates grouped issues. Invoke with
  `/review-audit:codebase-audit`.

The `check-*` suite is discovered by the `checker` agent; each skill pairs a
deterministic `patterns.sh` pre-scan with LLM analysis:

- `check-ai-config` — Claude Code config files (agents, skills, CLAUDE.md, MCP,
  hooks): structural issues, bloat, misconfigurations. How it coexists with the
  external [agnix](https://github.com/agent-sh/agnix) linter is documented in
  [`docs/adr/0001-agnix-check-ai-config-boundary.md`](docs/adr/0001-agnix-check-ai-config-boundary.md)
- `check-code-health` — tech-debt markers, debug statements, empty error
  handlers, unused imports
- `check-security` — hardcoded secrets, injection, XSS, insecure crypto
- `check-lifecycle` — resource-lifetime defects: unreaped subprocesses,
  terminate-without-kill timeouts, unclosed handles, unpaired listeners
  (Swift/Python/JS/Go), plus LLM-only unjoined-worker + unbounded-growth
- `check-docs-deadlinks` — broken internal/external links + missing anchors
- `check-docs-examples` — doc code examples vs actual source
- `check-docs-missing-api` — undocumented public APIs / complex functions
- `check-docs-organization` — doc structure, missing standard files, duplication
- `check-docs-staleness` — comments contradicting code, outdated refs, expired
  dates
- `check-decomposition` — production-LOC file sizing with language-aware
  test/comment exclusion, plus actionable decomposition seams (which lines move
  where). Owns the one prose/LOC threshold table the audit, review and plan
  lenses all read
- `check-okf-conformance` — memory-bundle Open Knowledge Format validation:
  the schema floor (`type`, frontmatter, reserved files, version pin) plus
  whole-bundle graph health (orphans, dangling index lines, staleness)
- `check-repo-baseline` — repo hygiene against `dev-core`'s `repo-baseline` spec:
  missing hooks, linters, tool config, test entry point and agent docs, plus
  hook entries and CI jobs that do not have the shape the spec asks for.
  Files under `audit/missing-baseline`

Migration is a separate skill, because it WRITES where every scanner above only
reports:

- `okf-migrate` — mechanized OKF bundle migration with `check`/`plan`/`apply`
  modes. `plan` renders the full change set as a reviewable diff and is also the
  write allowlist; `apply` needs an explicit subcommand *and* `--confirm`,
  refuses a dirty tree, and refuses to guess an ambiguous `type`. Not a
  `check-*` skill and deliberately not discovered as one — it emits transforms,
  not findings

Which languages each scanner models, and what it does with a file whose language
it does not model, is governed by
[`docs/adr/0002-scanner-language-support.md`](docs/adr/0002-scanner-language-support.md).
Every `check-*` scanner listed above with per-language dispatch declares its
coverage in a `## Language Support` matrix in its own `contract.md`; those
matrices are gate-checked against both runtimes by
`tests/lint-language-table-sync.sh`.

## Agents (11)

The `codebase-audit` orchestrator fans out to per-dimension audit agents, then
routes grouped findings to the objective writer — `issue-writer` (tracker) or
`artifact-writer` (files).

| Agent | Role |
| --- | --- |
| `checker` | Unified `check-*` runner — audit (codebase) and review (diff) modes |
| `audit-ai-config` | Claude Code artifact quality, drift, misconfigurations |
| `audit-architecture` | Circular deps, coupling, bus-factor, layer violations, god modules |
| `audit-code-health` | File length, complexity, duplication, dead code, naming |
| `audit-decomposition` | Oversized files — the concrete seam, or a reasoned decline |
| `audit-docs` | Stale comments, missing API docs, outdated READMEs |
| `audit-memory` | Memory-bundle semantics — near-duplicate merges, tier placement, derivable content |
| `audit-security` | OWASP patterns, secrets, insecure crypto, missing validation |
| `audit-test-gaps` | Untested APIs, missing error-path/edge-case tests |
| `issue-writer` | Turns grouped findings into issues; de-dupes before creating |
| `artifact-writer` | Writes findings + report to `./audit/{timestamp}/` (file-output counterpart) |

### Audit output objectives

`/review-audit:codebase-audit` asks (or you specify) where findings go:

- **`issues`** — file grouped findings as GitHub/GitLab issues (needs a
  detected tracker platform). This is the classic behavior.
- **`files`** — write `./audit/{timestamp}/findings.json` plus one markdown file
  per group, for repos without a tracker or teams that prefer in-tree,
  reviewable output.

A **report summary** (`./audit/{timestamp}-audit-report.md`) is written by
default in either case. Whether `./audit/` is committed or `.gitignore`d is left
to your workflow — the audit writes the files and does not touch `.gitignore`.
The old `dry-run` flag is removed; use `output: files` for a tracker-free run.
