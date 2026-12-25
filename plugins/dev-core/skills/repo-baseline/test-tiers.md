# Repo Baseline — Test Tiers

Companion to `core.md` § 6. **When** each part of the test suite runs, and the
contract for the script that decides which subset to run. The default without
this is the full suite at every tier — pre-push, every MR/PR pipeline, the
default branch, and again on every rebase — and with fast-forward-only merges
and parallel contributors that repetition, not the tests, sets the pace of the
merge flow.

Language slices fill in the concrete selector (`slice-contract.md` § Test
framework & runner); this file states what every selector must guarantee.

---

## The tier model

| Tier | Runs | Selection |
| ---- | ---- | --------- |
| `pre-push` | fast lints + tests for the diff | diff against the merge-base; a patch-identical rebase skips the tests (and records that it did) |
| `MR / PR gate` | full lints; tests for the affected units **and their dependents** | the path → selector mapping |
| `default branch post-merge` | full suite + coverage | everything |
| `scheduled` | slow suites, nightly-toolchain and cross-platform matrices, dependency audits | everything |
| `release` | everything + performance + API-compatibility checks | everything |

Two rules hold across every row:

- **A tier may run more than its selection, never less.** A repo whose MR gate
  runs the full suite conforms; one whose post-merge run is a subset does not.
- **Lints are not tiered below the MR gate.** Narrowing applies to tests; the
  MR gate always runs every linter over the whole tree (`core.md` § 3), because
  a lint is cheap and a whole-tree invariant has no owning path.

---

## The selector contract

The selector is where repos get tiering wrong, so its guarantees are fixed:

- **One mapping source, one script.** The path → selector mapping lives in
  **one** checked-in source — a map file, or a mapping *derived* from checked-in
  files (librarian derives it from its shard manifest and gate text) — read by
  **one** script that both the pre-push hook and CI call. Two mappings drift.
- **Fails toward running more.** A path the mapping does not cover, a
  **deleted** path, or a **cross-cutting** path — dependency manifests,
  lockfiles, CI config, the hook config, shared test infrastructure — selects
  the **full suite**. So does an undecidable range (no merge-base, an empty or
  unreadable change list). Under-selection is silent; over-selection only costs
  time.
- **Prints its selection and the reason.** Every run names what it selected,
  what it narrowed out, and — on a full-suite fallback — which path or condition
  forced it. A narrowed run says it is narrowed, so it is never read as a full
  pass.
- **An override forces the full suite.** An MR/PR label, `ci::full-tests` on
  both forges, at the MR gate, and an environment variable at pre-push, each
  select everything.
- **A patch-identical rebase may skip, and records it.** When the whole pushed
  range matches **one** already-tested range, with the same
  `git patch-id --verbatim` values in the same order, pre-push may skip the
  tests; it prints the skip, and still runs the lints. Use `--verbatim` (git
  2.39+), never `--stable`: `--stable` ignores whitespace, so a change to Python
  or YAML indentation counts as already tested. Compare the range, not each
  commit: a rebase that drops or reorders commits matches commit by commit, yet
  builds a tree nobody tested. A range holding a commit with no patch ID, such as
  a merge, never qualifies.
- **A red default branch blocks merges.** Once the MR gate runs a subset, the
  post-merge full run is the coverage guarantee — so a red default branch must
  block further merges until it is green again, or a defect the subset missed
  compounds under every later merge. This is the merge-queue rule (#1277).

---

## Per-language selectors

Each slice's `## Test framework & runner` names its concrete selector in a
`**Selector.**` paragraph. The shapes:

- **Rust** — `cargo nextest` filtersets by **module path**
  (`cargo nextest run -E 'test(/^parser::/) + rdeps(mycrate)'`). Crate-level
  selection buys nothing in the common one-large-crate repo, so map paths to
  module prefixes. Provisional until the Rust slice (#1214) adopts it.
- **Python** — pytest node selection: in a package, map `src/<pkg>/…` to
  `tests/<pkg>/`; in a flat scripts repo, select the tests whose text loads the
  changed script. Pass the result to the single entry point. A change to
  `conftest.py`, `pyproject.toml`, or the lockfile is cross-cutting.
- **Shell** — stage selection by text match, librarian's pattern below.

---

## Reference implementation

librarian's own pre-push narrowing is the reference for the shell slice:
`tests/lib/narrow.sh`, driven by `bin/prepush-quality-gates.sh`, which hands
`tests/run-all.sh --changed-files <list>` the pushed range. What it shows:

- **The mapping is derived, not restated** — stages come from the shard
  manifest, and a stage is selected when its gate's text names a changed path,
  its basename, or its owning directory.
- **Always-run is a property, not a list** — every `lint-*` gate, and any gate
  whose text walks the tree, runs on every push.
- **Fail-open paths** — `tests/lib/`, `tests/shards/`, `bin/`, the runner and
  the hook config, and any unmapped path, fall back to the full suite.
  The contract's *deleted*-path fallback is an open gap (#1296): it is neither
  implemented as a distinct rule nor pinned by a test. `git diff --name-only`
  does list a deleted path, but `narrow.sh` treats it as an ordinary one: a gate
  whose text still names it is selected, and only a path no gate names falls
  back to the full suite. Until that issue closes, do not cite this
  implementation as covering deletions.
- **Visible narrowing** — `[NARROWED]` per skipped stage and a closing
  `NARROWED RUN … NOT a full pass` banner; `LIBRARIAN_PREPUSH_FULL=1` forces
  everything.
- **Smoke subsets inside a gate** — narrowing picks *stages*; a gate whose cost
  is a whole-tree regression sweep also needs a *smoke* subset of itself.
  `tests/lib/tier.sh` resolves `LIBRARIAN_TEST_TIER`: smoke on a narrowed run,
  full otherwise, `LIBRARIAN_TEST_TIER=full` or `LIBRARIAN_PREPUSH_FULL=1`
  force full, and an unknown value fails loud. Smoke keeps every negative
  fixture, the changed files, and a fixed canary set. A changed *subject* of the
  sweep (a scanner, the gate itself) escalates it to full.

It is a **text-match approximation**: it cannot follow an indirect dependency
(a sourced helper whose only consumer is the file a gate names). That is
acceptable only because the tiers above it run more. Where librarian itself falls
short of this contract is recorded in `core.md` § 9; extracting the selector into
a script the scaffold renders is future work.

### Scheduled tier

librarian's `scheduled` row is `.github/workflows/regression-tier.yml`: weekly
cron plus `workflow_dispatch`, running the full sweeps of the three tiered gates
(shell portability, the bash↔python pre-scan differential, lint-gate
integrity). A gate moves there only if it is regression-only for unchanged
inputs. The macOS `bsd-probe` job stays per-PR: it costs no wall clock and is a
merge-gate component. A red run must not read as silence. `bin/regression-tier.sh`
refuses to call a sweep green unless it ran **full** with **nothing skipped**,
and on red it opens a tracking issue or comments on the open one.
