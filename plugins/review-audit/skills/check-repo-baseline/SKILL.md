---
description: Deterministic repo-baseline pre-scan that reports missing hooks, linters, tool config, CI lint, test entry point and agent docs against the repo-baseline spec. Use when auditing a repo for tooling it never set up. Runs patterns.sh before LLM analysis. Used by the checker agent.
---

# check-repo-baseline

Report where a repo falls short of the baseline that `dev-core`'s
`repo-baseline` skill defines. Every other `check-*` skill reads code; this one
asks whether anything would have checked that code.

**Companion files**: See `contract.md` for output format and the certainty of
each category, `thresholds.yml` for severities, and `baseline.tsv` for the tool
list — load the first two when running analysis.

## Workflow

1. Run `patterns.sh` from inside the target repo with a non-empty file list. The
   list only triggers the scan: the check is repo-wide, from the git root, and
   its rows do not depend on which files were listed.
1. Emit HIGH rows as findings. Do not re-derive them.
1. Confirm each MEDIUM row by reading the hook or CI file it names. Drop it when
   the tool or test does run by a route the scan cannot follow (a container
   image's entrypoint, a remote config, a script more than two calls deep).
1. For both `*-test-selector` rows, check first that the named text selects
   *tests*. A changed-file list saved on one line and linted on the next looks the
   same to the scan: drop the row. When CI always runs the full suite,
   `test-tiers.md` allows it: report the slow feedback, not a coverage gap.
1. **Optional judgment step — does this logic need tests?** When the repo has a
   test entry point, look for code that decides what is deleted, kept or
   published (`core.md` section 6) and has no test. Report it as
   `missing-test-entry` with method `llm`. Skip this when `audit-test-gaps` runs
   in the same audit; it covers the same ground.
1. Group rows by category in one issue per category, labelled
   `audit/missing-baseline`.

## Categories

- **missing-hook-config** — no `lefthook.yml`, or it lacks a stage
- **missing-baseline-tool** — a required tool is in neither hooks nor CI
- **missing-tool-config** — a tool is used without its required config file
- **missing-ci-config** — no CI at all, or CI that runs no lint
- **missing-ci-check** — a tool runs in the hooks but apparently not in CI
- **missing-test-entry** — no single test entry point, or pre-push or CI does not
  appear to call it
- **missing-baseline-docs** — no `CLAUDE.md`/`AGENTS.md` pair, or no exact lint,
  test and hook-install commands
- **untiered-tests** — pre-push and CI both run the full suite, with no selector
- **unshared-test-selector** — only one of pre-push and CI selects tests, or each
  selects its own way. With no pre-push stage or no CI at all, only the
  `missing-hook-config` or `missing-ci-config` row says so
- **incomplete-test-selector** — a selector shows no full-suite fallback, or CI
  shows no label that forces the full suite

A repo with no hook file or no CI gets one row saying so, not one per tool.

## What the scan does not check

Silence on these is **not** a pass. Say so in the report when they matter:

- skip-guard spelling, `glob:` scoping and `stage_fixed`
- version pinning, and one source of truth per tool version
- SHA-pinned actions and pinned CI images
- whether a tool runs at its listed stage; any hook stage counts
- whether CI has a security stage, the merge gate's shape and the secret scan's
  commit range
- any language without a baseline slice; only shell and Python exist today

A non-zero exit means the scan did not run (git cannot read the repo, or
`baseline.tsv` is missing). Report that, never a clean result.

Six limits follow from reading text rather than running it:

- A tool that a CI file merely *installs* counts as run.
- A test entry point that both sides call counts as one selector, even when only
  one side passes the flag that narrows it.
- Two inline selectors that name the same script on the selecting line count as
  one selector, even when that script is only an argument or a test runner.
- One shared selecting script counts as one selector. The scan does not check that
  both sides use one path-to-test mapping, so two wrappers that share only a
  changed-file helper and keep their own mappings get no row.
- A changed-file list counts as a test selector unless a linter is named on the
  same line. A lint-only list split over two lines therefore also silences
  `untiered-tests`.
- In `checker`'s diff mode, any changed file triggers the repo-wide check, so a
  row may predate the diff.

## When to Use

- Loaded by the checker agent for the `repo-baseline` domain of `codebase-audit`

## When NOT to Use

- Not for setting a repo up — `/dev-core:repo-baseline` renders the scaffold
- Not for a missing `README.md` or `LICENSE` — `check-docs-organization` owns those
- Not for the quality of existing tests — `audit-test-gaps` owns that
