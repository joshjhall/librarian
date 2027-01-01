# Test framework architecture — agent & skill definitions

Design and roadmap for testing the `librarian` plugin artifacts. `README.md` is
the **how-to-run** reference; this document is the **why / what-tier / what's-missing**
companion. It satisfies the "Expected Output" of
[#16](https://github.com/joshjhall/librarian/issues/16) — an architecture that
names the test layers, maps each to the gate that implements it, and records the
priority-ordered gaps (filed as follow-up issues) plus the LLM-in-the-loop
decision.

## Purpose & scope

Agent and skill definitions are **effectively code**: they have structural
requirements (frontmatter schemas), behavioral contracts (`contract.md` ↔
`patterns.sh` output), and cross-file dependencies (`agentType` →
`agents/<name>.md`). They regress silently — a bad frontmatter field, a
`workflow.js` that names a deleted agent, a `patterns.sh` that crashes on empty
input — with no compiler to catch it. This framework treats them as a tested
tier.

The artifacts under test (counts as of this writing):

| Artifact | Location | Count |
| --- | --- | --- |
| Agents | `plugins/*/agents/<name>.md` (flat) | 17 |
| Skills | `plugins/*/skills/<name>/SKILL.md` | 38 |
| Workflow harnesses | `plugins/*/{agents,skills}/<name>/workflow.js` | 5 |
| Deterministic pre-scans | `patterns.sh` / `pre-review-gates.sh` | 15 |
| Skill metadata | `metadata.yml` | 38 |
| Output schemas | `*.schema.json` | 6 |

> **Layout note.** Issue #16 was written against the pre-extraction `containers`
> tree (`lib/features/templates/claude/{agents,skills}/`). Those artifacts now
> live under `plugins/<plugin>/{agents,skills}/` after the
> containers→librarian extraction
> ([#5](https://github.com/joshjhall/librarian/issues/5)). Every gate below was
> retargeted to the new layout; this document uses the real paths.

## Test layers

The unit / integration / behavioral taxonomy from #16, each mapped to the
concrete gate that implements it today. **The framework is not greenfield** —
the extraction shipped most of it.

| Layer | Research question (#16) | Implemented by | File |
| --- | --- | --- | --- |
| Unit — harness | Do the shared assertions behave as the gates assume? | harness self-test | `validate-harness.sh` |
| Unit — manifests | Manifest name/version agreement | manifest validation | `validate-manifests.mjs` |
| Unit — structure | Frontmatter schema; companion files; `workflow.js` well-formedness | structural lint | `lint-skills-agents.sh` |
| Integration — contracts | Output contract conformance; `patterns.sh` categories match `contract.md` | contract validation | `validate-contracts.sh` |
| Integration — schemas | Declared JSON schema matches output shape | JSON Schema files | `plugins/*/skills/*/**/*.schema.json` |
| Behavioral (no LLM) | Test runtime behavior without LLM calls | real-script regression gate | `golem-gate-watch.sh` |
| Behavioral (LLM-in-loop) | Is snapshot/LLM testing worth the cost? | **deferred** (see decision) | — |

All gates run through one entry point, `run-all.sh`, run-to-completion (no early
exit), and degrade gracefully — skipping rather than failing when an optional
tool (`node`, `jq`) is absent. The shared assertion/reporting helpers live in
`lib/harness.sh` (zero-dependency bash, no Docker), so the suite runs
identically on a host Mac, a bare Linux box, and inside the devcontainer.

## What exists today

| Gate | Validates |
| --- | --- |
| `validate-harness.sh` | Self-test for `lib/harness.sh` — `assert_true`'s message-vs-command heuristic, the value assertions (`assert_equals`/`assert_not_empty`/`assert_contains`/`assert_not_contains`) on passing+failing inputs, `assert_valid_json` on valid/malformed/jq-absent inputs, and `skip_test`'s counter bookkeeping. Failing probes run in isolated subshells. Pure bash. |
| `validate-harness-exit.sh` | A suite that aborts during or after its first `run_test`, before its report, exits non-zero, and its own EXIT cleanup still runs (#1942). Not covered: an abort after the suite sets or replaces its trap and before `run_test` next starts or ends, such as setup before the first test. The bash 3.2 cases use `LIBRARIAN_BASH32`, or a 3.2 `/bin/bash`, and skip without one. The macOS CI job sets `LIBRARIAN_BASH32_REQUIRED=1`, which makes that skip a failure. |
| `validate-command-errexit.sh` | The `command` guard line lets a tested `command x` failure carry on under `set -e` on bash 3.2, and an untested one still ends the script (#1950). It runs the line from a shipped script. The bash 3.2 cases find their bash, skip, and are required on macOS the same way as in `validate-harness-exit.sh`. |
| `validate-manifests.mjs` | `marketplace.json` + every `plugin.json` agree on name + semver; each `source` points at a real plugin dir. Zero deps (node only). |
| `lint-skills-agents.sh` | Every agent is a flat `<name>.md` whose `name` matches its filename, with valid `name`/`description`/`tools`/`model` frontmatter; every skill has a `SKILL.md`; `check-*`/`loop-*`/`context-*` skills carry their required companion files; `patterns.sh` are executable; every `workflow.js` `export const meta` is a pure literal and passes `node --check`. |
| `validate-contracts.sh` | `check-*`/`loop-*` `contract.md` JSON examples are valid, carry every required finding-schema/loop-report field, hold in-range enums (severity, effort, certainty) and a `version:`, and the `patterns.sh` output categories are declared in the contract. Schema-shape checks use `jq`, skip when absent. |
| `golem-gate-watch.sh` | Runs the **real** `golem-gate-watch.sh --once` against throwaway repos with crafted `feed.jsonl` lines — guards the #24 regression (null/empty `.ts` must not drop BLOCKED golems) and the TTL-aging branch. No LLM. |
| `validate-release-workflow.sh` | `release.yml` without pushing a tag (#1066): it runs the suite one shard per leg with `ci.yml`'s setup steps and `LIBRARIAN_*_REQUIRED` flags, its caps clear the slowest observed leg, and its real sign and publish step bodies run in a tagged sandbox repo with stub `cosign` and `gh`. Each check has a broken copy of `release.yml` that it must report. |
| `run-all.sh` | Single entry point: runs every stage above to completion, exits non-zero if any fails. |

Output schemas: `finding-schema.schema.json`, `loop-report.schema.json`
(review-audit/codebase-audit), `next-issue-state.schema.json`,
`next-issue-queue.schema.json`, and the three orchestrate
`*-status.schema.json` files.

## Integration — where the gates run

The single entry point is wired into **both** automation surfaces, and both call
`run-all.sh` rather than re-listing stages, so adding or renaming a stage updates
every surface at once (no drift).

| Surface | Trigger | What runs |
| --- | --- | --- |
| Local — `just test` | manual | `bash tests/run-all.sh` |
| Local — lefthook `pre-push` | push changing or deleting a path under `plugins/` or `tests/`, or one `narrow_failopen_reason` names | `bin/prepush-quality-gates.sh`, which runs `tests/run-all.sh` narrowed (skips without `node`) |
| Local — lefthook `pre-commit` | staged `*.json` manifest | `validate-manifests.mjs` (fast subset) |
| CI — `.github/workflows/ci.yml` | push / PR to `main` | `validate-manifests` job, then a `quality-gates` job running `run-all.sh` |
| Release — `.github/workflows/release.yml` | `vX.Y.Z` tag, or `gh workflow run release.yml --ref <branch>` as a dry run that never publishes | same gates against the tagged tree + `VERSION`↔tag check (tag only) |

> **Single-source-of-truth rule.** CI's `quality-gates` job and lefthook's
> `pre-push` both invoke `tests/run-all.sh`. Do **not** re-enumerate individual
> gate scripts in `ci.yml` or `lefthook.yml`; add the stage to `run-all.sh` and
> both surfaces pick it up. The `pre-commit` manifest check is the one
> deliberate exception — a deps-free fast subset kept inline for commit-time
> speed.

## Gaps & priority

Comparing what exists against #16's research questions, the genuine remaining
gaps. This list **is** the "priority-ordered list of tests to implement (filed
as subsequent issues)" that #16's Expected Output asks for — each row links the
follow-up issue that tracks it, so #16 itself is closed as a design deliverable
once this document and those issues exist (the implementation of each gap lands
under its own issue, not here).

| # | Gap | Tracked by | Priority | Effort | Approach |
| --- | --- | --- | --- | --- | --- |
| 1 | `workflow.js` validation is partial — meta-purity + `node --check` only | [#40](https://github.com/joshjhall/librarian/issues/40) | **P1** | small | In `lint-skills-agents.sh`, assert each `phase()` title declared in the script is in `meta.phases` (and vice-versa), and each `agentType=` resolves to a real agent. |
| 2 | Cross-reference integrity unvalidated — `agentType` / `subagent_type` in `workflow.js` and `SKILL.md` | [#41](https://github.com/joshjhall/librarian/issues/41) | **P2** | small | Resolve every referenced agent name against `plugins/*/agents/<name>.md` across all plugins; fail on dangling references. |
| 3 | `metadata.yml` `required_tools` not checked against frontmatter `tools` | [#42](https://github.com/joshjhall/librarian/issues/42) | **P2** | medium | Cross-check the declared `required_tools` against the agent/skill's actual `tools`; flag drift. |
| 4 | `patterns.sh` empty/missing-input robustness untested | [#43](https://github.com/joshjhall/librarian/issues/43) | **P3** | small | Feed each pre-scan empty + missing-arg input; assert clean exit (no crash, no spurious findings). |
| 5 | LLM-in-the-loop behavioral tier | — | — | — | **Deferred** — see decision below. |

The three `workflow.js` checks #16's "Workflow scripts as a tested artifact
tier" section enumerates (structural `phase()`↔`meta.phases`, `agentType`
cross-reference, no-spawn graph lint) are split across **#40** (the P1
quick-win) and **#41**; the current lint already covers their meta-purity +
`node --check` prerequisite. They are intentionally **not** implemented in this
design PR — #16 is closed by the architecture + the filed backlog, and the gates
themselves ship under #40/#41.

## LLM-in-the-loop decision

**Decision: deferred.** Behavioral tests that invoke a live model (snapshot
testing agent responses, feeding focused cases and grading output) are
**out of scope** for the framework's first iteration.

Rationale: they are non-deterministic (snapshot drift on every model update),
have real per-run cost, and would couple CI to model availability and API
credentials — at odds with the suite's no-Docker, deps-optional,
runs-anywhere design. The behavioral signal we need today is reachable
deterministically: `golem-gate-watch.sh` exercises **real script behavior**
against crafted fixtures with zero LLM calls, and is the model to copy for
future behavioral gates (e.g. running a `patterns.sh` against a known-bad
fixture and asserting the exact findings). Revisit LLM-in-the-loop only if a
class of regression appears that no deterministic gate can catch.

## Pinned external corpora

Most gates here test this repo against itself. The design-review scanners of
[#1067](https://github.com/joshjhall/librarian/issues/1067) (accessibility, i18n,
UX) cannot: **librarian ships no UI code**, so their precision and recall must be
measured against real external projects. That introduces a failure this suite has
nowhere else — **ground-truth drift**. Upstream repos move, so a corpus re-cloned
at `HEAD` six months later measures a different codebase while the earlier
precision figure sits in `docs/verification/` still reading as evidence.

[#1075](https://github.com/joshjhall/librarian/issues/1075) pins that down with
three pieces:

| Piece | File | Role |
| --- | --- | --- |
| Manifest | `tests/corpora.manifest` | One record per corpus: URL, **full 40-char SHA**, license, why-this-SHA, fallback. Explicit and ordered, never a glob — same discipline as `lib/fragments.sh`. |
| Fetcher | `bin/fetch-corpora.sh` | Materializes into `${CORPORA_DIR:-/cache/corpora}` (falling back to `/tmp/corpora`), shallow + blobless, then **verifies `HEAD` equals the pin**. |
| Gates | `lint-measurement-citations.sh`, `validate-fetch-corpora.sh` | The citation property, and the fetcher's behavior. |

Three properties are easy to get wrong, and each is deliberate:

- **Verify the checkout, never trust the fetch.** A fetch that silently landed on
  a branch tip looks identical to success — same exit 0, same directory, same
  files — and everything measured against it is wrong with nothing reporting it.
  `verify_head` is the acceptance criterion, not a defensive extra.
- **The suite never fetches.** `just test` and the pre-push hook must not touch
  the network; corpora are materialized deliberately by an operator. Both gates
  are offline: the citation gate compares two committed files, and the behavior
  suite builds a real git repo in a sandbox and fetches it over `file://`.
- **These two gates must NOT skip when corpora are absent.** The reserved 77
  sentinel belongs to the corpus-*consuming* gates that #1069/#1071/#1072/#1074
  will ship — those genuinely cannot run without a corpus. These two need none,
  so keying them on one would make them inert, which is the #538/#571 shape
  (silence reads as a pass) introduced by the change meant to prevent it. A
  consuming gate keys its 77 on `fetch-corpora.sh`'s `corpora_present` helper,
  which answers *present at the pin*, not *directory exists*.

Publishing a measurement means adding one line to its document:

```text
<!-- corpus: <name> <40-char-sha> -->
```

`lint-measurement-citations.sh` fails closed when that names a corpus the
manifest does not carry, or a SHA that disagrees with it. The marker is
exact-match by construction, so it has no false-positive rate — and it is
deliberately narrow, because `docs/verification/**` is exempt from the prose
budget and `lint-command-refs.sh` for a reason: those files are dated
transcripts, and a general rule over them would pressure someone to edit a
session log to satisfy a linter.

Corpus verification, including the candidates that did not survive it, is in
`docs/verification/corpora-pinning-e2e-1075.md`.

## Pre-scan file lists

Every pre-scan reads a list of paths, one per line, and its bash and python halves
must split it the same way (#1809):

- A line ends at LF only. A CR anywhere else is part of the path.
- One CR directly before the LF is part of the line ending, so a CRLF list gives
  the findings of the LF list. Keeping it would make every path in a CRLF list
  unresolvable, and the scan would report nothing and exit 0.
- A last line without an LF is read.

In python that is `open(..., newline="\n")`, not `newline=""`: iterating a file
opened with `newline=""` still ends a line at a lone CR.
`validate-prescan-differential.sh` runs both halves of each pre-scan on such
lists, and `validate-agnix-normalize.sh` covers `agnix-normalize`.

## Python unit tests (pytest)

A Python tool with no bash twin is tested by pytest, at the function level
(epic #1408, harness #1409). A `patterns.py` port is not. It keeps its CLI TSV
parity gate, `validate-python-ports.sh`, because base macOS runs the bash fallback
that the TSV contract is shared with.

- **Layout.** There is one module per tool, `tests/python/test_<stem>.py`, where
  the stem is the basename minus `.py`, with `-` mapped to `_`.
- **Helpers.** `tests/python/conftest.py` provides two. `load_tool("plugins/…/x.py")`
  loads a tool by path, never as a package, and handles hyphenated names and
  sibling imports. `synced_copies(basename)` parametrizes the one module a synced
  pair gets.
- **Runner.** `bin/run-pytest.sh` (`just pytest`) runs the pinned `uv run
  --no-project --with-requirements tests/requirements.txt` path first. Its probe
  is bounded with `bin/bounded-run.sh`, so a stalled network skips instead of
  wedging the suite. Next it tries python3 ≥ 3.11 with pytest importable. With no
  runner it exits 77.
- **Gate.** `tests/validate-pytest.sh` (shard `30-scanners`, always-run when
  narrowed) runs the suite. It fails on pytest exit 5 (no tests collected) and on
  a run where no test passed. It skips with 77 only when there is no runner, and
  CI sets `LIBRARIAN_PYTEST_REQUIRED=1`, which turns that skip into a failure.
- **Ratchet.** `tests/lint-python-unit-tests.sh` (shard `10-portability`) checks
  every tracked non-port `plugins/**/*.py`. It fails a tool that has no module, or
  whose module defines no test. The only exception is a tool listed in
  `tests/python-unit.baseline`, and that list may only shrink: an entry whose
  module now exists fails, and so do a stale entry and a baselined port.
- **Pins.** The pins live in `tests/requirements.txt`. Every consumer reads a
  version through `bin/python-test-pin.sh <pytest|pytest-cov|uv>`, never a copy,
  and `validate-python-test-pin.sh` pins pytest to the repo-baseline slice.
- **Coverage.** The CI `coverage` job runs the suite with
  `PYTEST_COVERAGE_XML` and uploads `coverage-pytest.xml` under the Codecov
  `python-unit` flag. When a tool's module lands, retire the tool from
  `tests/coverage-python.sh`'s `NON_PATTERNS_TOOLS` and delete its corpus driver.
  `validate-coverage-corpus.sh` counts the module as accounting for the tool, and
  fails on a tool it measures both ways.

## Conventions for new validators

- **Location.** New gates live in `tests/` as `*.sh` (or `*.mjs` for node-only,
  deps-free logic). Add them as a stage in `run-all.sh` — never as a new inline
  step in `ci.yml`/`lefthook.yml`.
- **Harness.** Use `lib/harness.sh` (`test_suite` / `run_test` / `assert_*` /
  `skip_test`) for assertions and reporting; it matches the `containers`
  framework semantics so relocated tests run unmodified.
- **Sandbox paths.** `cd ""` and `git -C ""` succeed and stay in the current
  directory, so an empty sandbox variable runs the command in the real checkout
  (#1926). The harness replaces `cd` with a function that refuses an empty path and
  fails the test, even when the caller drops the status. Write the path as `"${x:?}"`
  where that function cannot reach: every `-C "$x"`, a `bash -c '…'` string, and a
  file that does not load the harness. `tests/lint-sandbox-entry.sh` enforces it.
- **Git transport.** The harness and `tests/python/conftest.py` export
  `GIT_ALLOW_PROTOCOL=file`, so git reaches local repositories only. A test that
  needs another protocol sets the variable on that command, and a helper that drops
  `GIT_*` from the environment sets it again.
- **Graceful degradation.** Skip (don't fail) when an optional tool is absent —
  `skip_test` with a reason, gated on `command -v <tool>`. The suite must stay
  green on a bare host.
- **Negative fixtures.** Prove a detector fires with a committed bad fixture
  (e.g. `fixtures/claude/workflow_meta_bad.js`); keep it intentionally broken.
- **No early exit.** Stages report all failures together; `run-all.sh` collects
  and exits non-zero if any stage failed.
