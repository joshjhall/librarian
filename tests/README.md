# Tests

| Check | Command |
|---|---|
| Everything | `bash tests/run-all.sh` |
| One shard | `bash tests/run-all.sh --shard 10-portability` |
| Manifest validation | `node tests/validate-manifests.mjs` |
| Harness self-test | `bash tests/validate-harness.sh` |
| Skill/agent structural lint | `bash tests/lint-skills-agents.sh` |
| Skill contract validation | `bash tests/validate-contracts.sh` |
| golem-gate-watch feed snapshot | `bash tests/golem-gate-watch.sh` |

**Capture, do not pipe** (#854): `bash tests/run-all.sh | tail` exits 0 on a
red suite, because a pipeline reports its last command's status. Run
`mkdir -p .claude/tmp`, then
`tests/run-all.sh > .claude/tmp/run.log 2>&1; echo $?` instead (no `bash` prefix — a
worktree-isolated golem session refuses that spelling, #1247). The log is
gitignored and private to the checkout; one in host `/tmp` is shared, so another
golem's run can overwrite it (#1714). The failure
verdict is also mirrored to stderr so a piped run is still loud, but only the
captured form preserves the exit code.

`run-all.sh` is the single entry point: it runs manifest validation followed by
the structural gates and one behavioral gate, runs every stage to completion
(no early exit), and exits non-zero if any stage fails. It is invoked by both
CI (`.github/workflows/ci.yml`) and the lefthook `pre-push` hook, so the local
and CI suites cannot drift.

## Shards (#960)

The stage list lives in `tests/shards/NN-<area>.sh`, not in `run-all.sh`. A bare
`bash tests/run-all.sh` still runs **every** stage in order, so `just test` and
the pre-push hook are unchanged; `--shard <name>` runs one, which is what CI's
`quality-gates` matrix passes.

| Shard | Area | Mean stage time |
|---|---|---|
| `10-portability` | shell portability, ruff, typos, regex probes, the CI waiters, `check-repo-baseline` fixtures | 497s |
| `20-golem` | golem/worktree helpers, PreToolUse hooks, token/context tools | 515s |
| `30-scanners` | `check-*` detector fixtures, contract/prose/doc gates | 499s |
| `40-delivery` | merge queue, pre-review gates, review/stop decisions, release, and the gates over the test runner itself | 495s |
| `50-lint-parity` | shellcheck, bash↔python parity, and the gate over the lint gates | 463s |

Those are means over 15 full CI runs of 2026-12-31, with each run's stage
times summed under the current split, less the estimated 113s that #1862 took off
`20-golem`. A single run is **runner-dependent**,
because each leg gets its own runner, and a slow one takes about 1.6 times as
long as a fast one. Compare sums within a single run, never across two. Every run
is in `docs/verification/shard-balance-e2e-1862.md`.

`20-golem` sets the floor: `golem/worktree helper scripts` is one stage and most of
that leg, so no partition finishes sooner. Shell portability set it until #1861 cut
that stage to about 70s.

**#1332 added `40-delivery`** when `20-golem` reached 1041s of its 1200s cap (run
50945669159). Run 50941280588's stages total ~2300s: ~767s per leg over three
legs, ~575s over four. **#1772 added `50-lint-parity`** when slow
runners cancelled `30-scanners` at the cap with nothing failing. **#1862** moved
stages into the emptied `10-portability`. Measure all the
sums before adding a heavy gate anywhere.

**Setup cost is not the lever** (#964 AC1). Summing every non-suite CI step per
leg gives 17 / 19 / 22s, not the ~120s the issue estimated — that figure came
from subtracting stage sums from the UI wall clock, which includes runner queue
time. Per-shard conditional setup was therefore rejected: it would save seconds
and risks a shard silently losing a linter its gate needs.

**Adding a stage:** put the `run_stage` line in exactly one shard — never in
`run-all.sh` — and nowhere else. `tests/validate-shards.sh` fails the suite if a
shard file is unlisted in `run-all.sh`'s `SHARDS` manifest, if a listed shard is
missing, if a stage is claimed by two shards, if any `tests/*.sh` gate is
dispatched by no shard at all, or if the matrix in `ci.yml` or `release.yml`
differs from the manifest. The last two matter most: without them a renamed gate
or an unlisted leg could stop running while every shard still reported green.

**Re-balancing** is a manifest edit (and both workflow matrices, for a new shard)
plus moving `run_stage` lines between shard
files. If a shard ever approaches its `timeout-minutes`, re-balance or add a
shard rather than raising the cap — the cap bounds a hang, and raising it is
what #834 and #932 each did before the split.

**One constraint on re-balancing: worktree-mutating stages stay together.**
`tests/lib/golem-sandbox.sh` creates and removes git worktrees in the repo under
test, so two suites using it against the *same checkout* contend on shared
worktree state. The symptom is a **stall**, not a failure, at an arbitrary point
— which looks exactly like the `timeout-minutes` cancellation that motivated
sharding in the first place.

On GitHub Actions each matrix leg gets its own runner and its own checkout, so
this hazard does not apply there — an assumption worth stating rather than
inheriting silently. It *is* live locally: two parallel `--shard N` invocations
share one checkout. Keeping those stages in one shard makes them sequential,
which is what makes them safe, and `tests/validate-shards.sh` enforces it.
See #961 for the unbounded capture that turns the contention into a hang.

**Design & roadmap:** see [`ARCHITECTURE.md`](ARCHITECTURE.md) for the test
layers (unit / integration / behavioral), how each maps to the gate that
implements it, the priority-ordered gaps, and the LLM-in-the-loop decision.

`validate-manifests.mjs` parses `.claude-plugin/marketplace.json` and every
`plugins/*/.claude-plugin/plugin.json`, and asserts they agree on name +
semver version and that each `source` points at a real plugin directory. It
has no external dependencies so it runs identically on host and in CI.

## Skill/agent quality gates

The skill/agent quality gates were relocated from the `containers` repo
([joshjhall/librarian#5](https://github.com/joshjhall/librarian/issues/5)) so
migrated artifacts are validated where they live. They scan all three plugins
at `plugins/*/skills/` and `plugins/*/agents/` (retargeted from the original
single `lib/features/templates/claude/{skills,agents}` tree). Empty plugins
pass — discovery simply finds no artifacts to check.

- **`lint-skills-agents.sh`** — structural lint: every agent has a
  `<name>.md` with valid `name`/`description`/`tools`/`model` frontmatter
  (and the name matches its directory); every skill has `SKILL.md` with a
  description; `check-*`/`loop-*`/`context-*` skills carry their required
  companion files; `patterns.sh` files are executable; every `workflow.js`
  `export const meta` is a pure literal and passes `node --check`. A committed
  negative fixture (`fixtures/claude/workflow_meta_bad.js`) proves the
  meta-literal detector fires.
- **`validate-contracts.sh`** — contract validation: `check-*`/`loop-*`
  `contract.md` JSON examples are valid and carry every required
  finding-schema / loop-report field; enum values (severity, effort,
  certainty) are in range; a `version:` field exists; and each `check-*`
  skill's `patterns.sh` output categories are declared in its contract.
  Schema-shape checks use `jq` and skip gracefully when it is absent.

Both gates use a small self-contained harness at `tests/lib/harness.sh`
(assertions + reporting) instead of the `containers` Docker-coupled test
framework, so they run with just bash + coreutils (plus `node`/`jq` where
noted). Run on every PR by `.github/workflows/ci.yml`.

- **`validate-harness.sh`** — self-test for `tests/lib/harness.sh`. Every gate
  trusts the harness, so the harness gets its own coverage: `assert_true`'s
  argument-parsing heuristic (last arg is the message when it has whitespace or
  starts uppercase, else part of the command), the value assertions
  (`assert_equals` / `assert_not_empty` / `assert_contains` /
  `assert_not_contains`) on both passing and failing inputs,
  `assert_valid_json` on valid, malformed, and jq-absent inputs (including a
  single-quote value that proves the no-eval footgun is closed and the `false`/
  `null` scalars that pin the `jq empty` vs `jq -e .` contract), and
  `skip_test`'s counter bookkeeping. Each deliberately-failing probe runs in an isolated
  subshell so it cannot corrupt the live suite's counters.

## Behavioral gates

- **`golem-gate-watch.sh`** — runs the real
  `plugins/workflow/scripts/golem-gate-watch.sh --once` against a throwaway
  repo whose `.worktrees/.status/feed.jsonl` is seeded with crafted lines. It
  guards the issue #24 regression — a `feed.jsonl` line with a null/empty `.ts`
  must NOT abort the jq filter and silently drop every BLOCKED golem — and the
  symmetric TTL branch (a present-but-stale `.ts` still ages out). Skips
  cleanly when `jq` is absent (the helper no-ops without it).
