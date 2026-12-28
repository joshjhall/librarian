---
description: Deterministic repo-baseline pre-scan that reports missing or misconfigured hooks, linters, tool config, CI jobs, test entry point and agent docs against the repo-baseline spec. Use when auditing a repo for tooling it never set up. Runs patterns.sh before LLM analysis. Used by the checker agent.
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
1. Rows about a hook entry or a CI job name a tool, a count or line numbers, never
   the repo's own text. Read those lines, then drop the row when:
   - `misguarded-hook-tool` — the tool cannot be absent (hooks run only inside a
     pinned image), or the "toolchain" guard is for an optional extra
   - `unscoped-hook-command` — the tool takes no file arguments the way it is
     called, or finds the staged files itself
   - `duplicated-tool-version` — a build or test fails when the copies differ, or
     one number belongs to another tool with a similar name
   - `unpinned-ci-dependency` — the image is a local build the same run made
   - `incomplete-merge-gate` — branch protection requires every job by name
   - `partial-secret-scan` — a script or a later step fetches the missing history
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
- **missing-ci-config** — no CI at all, or CI with no lint or no security stage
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
- **misguarded-hook-tool** — a hook runs a tool with no `skip:` guard, the guard is
  inverted, or it guards the build toolchain or an in-repo script
- **unscoped-hook-command** — a pre-commit linter lacks `glob:` or
  `{staged_files}`, or a formatter does not re-stage what it rewrites
- **misplaced-hook-tool** — a tool runs in the hooks or CI, but not at a hook stage
  `core.md` lists for it
- **duplicated-tool-version** — one tool has a literal version on several lines
- **unpinned-ci-dependency** — an action with no commit SHA or no version comment,
  or a CI image with a floating tag
- **incomplete-merge-gate** — several pull-request jobs and no job with `needs`,
  `if: always()` and a check of every result. On GitLab the stage list is the gate
- **partial-secret-scan** — gitleaks runs on a shallow checkout, on files only, on
  the last commit only, or with no full-history branch for a push with no base

A repo with no hook file or no CI gets one row saying so, not one per tool.

## What the scan does not check

Silence on these is **not** a pass. Say so in the report when they matter:

- whether one accessor reads each tool version. An accessor can be any script or
  expression, so no text marks one. The scan counts literal
  copies only, and leaves out devcontainer build args, which repeat the pin by
  necessity
- whether a job left out of the merge gate's `needs` is informational or forgotten,
  and which results the gate accepts as success
- whether a check that may fail is meant to be informational: `allow_failure` on a
  GitLab job, `continue-on-error` on a GitHub job or step
- a tool with no checked row in `baseline.tsv`. The guard, scoping and version
  rules read only the tools that table names
- whether the host has the runner (`uvx`, `npx`) that a hook entry calls
- the tool behind a runner flag the scan does not know to take a value. It knows the
  common ones (`--from`, `--with`, `-p`); after another, a fetched tool may be
  reported as unguarded
- the inner quotes of a quoted `"$(...)"`. A space and a separator there
  (`"$(grep "a b|c" f)"`) part a formatter from a `--check` after it, so it may be
  reported as not re-staged
- which tool a skip guard probes. A guard may test the runner or a wrapper, so any
  probe on the entry or its stage counts, even one for another tool
- whether a condition also holds with no pull or merge request, beyond a negation,
  a comparison with null, false, zero or an empty string, or a JSON list that names
  another event, or in the part of a condition
  past its first 2000 characters. Such a job counts as one that always has a base commit
- a base commit that a GitLab rule sets through its own `variables`, or a job that
  `only: variables` limits to merge requests. Each is reported as having no base on a
  push
- what an aliased or `!reference` item in a job's `rules` starts. It is left out, so
  the other items decide whether the job always has a base commit
- whether CI text that names security is a scan. The word alone satisfies the rule,
  as a job name or as a label, a path filter or an environment
- whether CI installs each tool it runs. An image or a script may bring it
- which paths a selector's fallback covers: unmapped, deleted or cross-cutting
- pull-request jobs split over several workflows. `needs` cannot cross files, and
  branch protection, which can require each job, is not in the repo
- the order of the lint, test and security stages. `needs`, stage lists and separate
  workflows all set one, and a stage may have any name
- a skip guard inside a CI step. The same `if` or `command -v` may choose an
  installer, so the text does not show whether a check was skipped
- whether delete, keep or publish logic has tests. Which code decides that is a
  judgment; the optional step above covers it
- `runs-on: ubuntu-latest` and other runner labels, which are not images
- a clone depth set outside the file: a GitLab project setting, or an included file
- the commit range of a gitleaks run that CI reaches only through a script
- pins and images written as a variable (`$VERSION`, `${{ matrix.image }}`)
- hook guards and scoping outside lefthook (husky, pre-commit)
- any language without a baseline slice; only shell and Python exist today

A non-zero exit means the scan did not run (git cannot read the repo, or
`baseline.tsv` is missing). Report that, never a clean result.

Seven limits follow from reading text rather than running it:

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
- Hook and CI files are read by a small YAML reader, not a parser. Aliases and
  merge keys (`*x`, `<<:`) are not followed, so a guard set through one reads as
  absent.
- In `checker`'s diff mode, any changed file triggers the repo-wide check, so a
  row may predate the diff.

## When to Use

- Loaded by the checker agent for the `repo-baseline` domain of `codebase-audit`

## When NOT to Use

- Not for setting a repo up — `/dev-core:repo-baseline` renders the scaffold
- Not for a missing `README.md` or `LICENSE` — `check-docs-organization` owns those
- Not for the quality of existing tests — `audit-test-gaps` owns that
