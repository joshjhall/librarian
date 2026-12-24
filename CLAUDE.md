# Librarian — Developer Guide

This file provides guidance to AI coding agents (Claude Code via `CLAUDE.md`,
and others via the `AGENTS.md` symlink) when working with code in this
repository.

## What this repo is

`librarian` is a **Claude Code plugin marketplace** — a git repo with
`.claude-plugin/marketplace.json` and a set of plugins, each installable via
`claude plugin install <name>@librarian`. It holds the general-purpose skills
and agents that used to live inside
[joshjhall/containers](https://github.com/joshjhall/containers), extracted so
they install identically on a host Mac, a bare Linux box, and inside the
containers dev image — with `plugin update` semver rolling updates for free.

The extraction is tracked in joshjhall/containers#607.

## Structure

```text
.claude-plugin/marketplace.json   # lists the 3 plugins (local ./plugins/<name> sources)
plugins/
  dev-core/                       # general dev + authoring skills/agents
  review-audit/                   # codebase-audit / check-* / audit-* + issue-writer
  workflow/                       # next-issue, orchestrate, golem, file-issue, provision-agent
    scripts/                      # bundled shell scripts, called via ${CLAUDE_PLUGIN_ROOT}
    hooks/                        # e.g. golem-notify.sh
tests/validate-manifests.mjs      # zero-dep manifest validator (CI + pre-commit/pre-push)
tests/lib/                        # shared harness, assertions, per-suite sandboxes
tests/<suite>/                    # per-area fragments of a split suite (see below)
docs/verification/                # evidence for issues that can't be fully
                                  #   exercised in-session; one file per issue.
                                  #   Two shapes: a completed end-to-end report,
                                  #   <skill>-e2e-<issue>.md; or a running tally
                                  #   accumulating live data over many sessions,
                                  #   <topic>-tally-<issue>.md (open while it
                                  #   fills, then closed with a verdict)
containers/                       # pinned submodule — builds the devcontainer only
```

Each plugin has `.claude-plugin/plugin.json` (name/version/description) and
auto-discovered `skills/` and `agents/` directories.

**Agent files MUST be flat: `agents/<name>.md`.** Claude Code discovers plugin
agents only as flat markdown files directly under `agents/` — a nested
`agents/<name>/<name>.md` is silently NOT discovered (`claude plugin details`
shows `Agents (0)`). Skills are the opposite: directory form
`skills/<name>/SKILL.md`. An agent that ships a `workflow.js` harness keeps the
flat `agents/<name>.md` AND puts the harness in a same-named sibling subdir
`agents/<name>/workflow.js` — discovery ignores the subdir; the harness still
resolves. The `tests/lint-skills-agents.sh` gate enforces the flat layout, but
always sanity-check packaging with `claude plugin marketplace add <path>` +
`claude plugin details <name>@librarian` (manifest validation does not exercise
component discovery).

**Bundled hooks need `hooks/hooks.json`.** A hook script dropped in
`hooks/<name>.sh` is NOT registered on its own — `claude plugin details` shows
`Hooks (0)` and installing the plugin wires up nothing. The plugin must ship
`hooks/hooks.json` mapping the event (e.g. `Notification`) to a `command` that
invokes the script via `${CLAUDE_PLUGIN_ROOT}/hooks/<name>.sh`. After adding or
changing it, re-verify with `claude plugin details <name>@librarian` showing
`Hooks (N)` — same discovery gotcha as the flat-agents rule above.

## Key conventions

- **Slash-command cross-refs are namespaced: `/<plugin>:<skill>`.** Because these
  install as a marketplace, the invocable name is always
  `/workflow:ship-issue` — a bare `/ship-issue` does not resolve. An agent
  reading a skill body echoes the form it saw, so a bare ref tells the reader to
  type a command that does not exist (#498). `tests/lint-command-refs.sh` (run by
  `tests/run-all.sh`, so it gates CI and pre-push) enforces this across
  `plugins/**/*.md` + `README.md`, keyed off a **whitelist** of skill names
  discovered from the filesystem — so `/clear` and prose slashes are exempt for
  free, and `agents/` names (never slash commands) are never flagged. Two
  deliberate exclusions: `CHANGELOG.md` (git-cliff-generated) and
  `docs/verification/**` — exempt because enforcement would force a transcript to
  contradict its own session log, since a `VERIFIED — live` block records the
  text a command actually printed. Exempt is not frozen: keep a `DEFERRED` AC's
  recipe current (someone will run it), and leave live evidence exactly as
  observed. State-file paths stay bare — write `/next-issue-queue.json` and
  `/next-issue-{N}.json` exactly as-is, since they are filenames rather than
  commands; the gate's trailing-`-` boundary exempts them automatically.

- **Bundled scripts, never `just`.** The `workflow` plugin's skills call their
  shell scripts via `${CLAUDE_PLUGIN_ROOT}/scripts/...`, NOT via `just`, so they
  run on host / bare-linux / container identically. Env-overridable config
  (`GOLEM_WORKTREE_DIR`, branch naming, state dir) carries the genuine forks.
  **One documented exception, forced by the harness (#809, corrected by #815):**
  a recipe that runs while the session is **`EnterWorktree`-isolated** must be
  spelled so the Bash tool can **statically evaluate** it — that tool refuses a
  command it cannot verify stays in-tree, and `${CLAUDE_PLUGIN_ROOT}` trips it
  (`CLAUDE_PLUGIN_ROOT` is not exported into the Bash environment either, so that
  spelling has two independent reasons to fail). The operative property is
  evaluability, **not** the presence of a `$`: an inline-assigned variable is
  fine, while a command substitution is not.
  **This is many recipes, not one.** `golem/SKILL.md` § Phase C was merely the
  first found: Phase C delegates to `/workflow:next-issue`, which chains
  `/workflow:ship-issue` in-turn at L3–L4, so **every** recipe those two skills
  execute runs worktree-isolated too. The boundary is isolation, not cwd — a
  detached tmux/container golem sets its cwd at launch and is **not** affected.
  The measured spelling matrix, the boundary condition, and the two safe
  rewriting patterns live in **one** companion,
  `next-issue/worktree-safe-recipes.md`; read it before adding or editing a
  recipe in `next-issue/`, `ship-issue/`, or `golem/`, and do not re-derive the
  rule from memory. `tests/lint-worktree-recipes.sh` (run by `tests/run-all.sh`,
  so it gates CI and pre-push) enforces it.

- **Versions are semver.** `marketplace.json` and each `plugin.json` must agree
  on name + version; `tests/validate-manifests.mjs` enforces it. Two distinct
  version concepts: **per-plugin** semver (each `plugin.json`, consumed by
  `claude plugin update`) and the **repo-level release tag** (`vX.Y.Z`, what
  containers' `LIBRARIAN_REF` pins to). `bin/release.sh` re-aligns all plugin
  versions to the repo version on each release — see **Releases** below.

- **Runtime policy: Python 3.11 floor, bash-3.2-clean fallback, fail loud.**
  The skill code tools (`patterns.sh` pre-scan family) run on host / bare-linux /
  container / **base macOS**, whose stock `/bin/bash` is 3.2 and which ships no
  usable `python3`. So: (1) a tool's **primary** impl is Python **3.11+**
  (`patterns.py`); a same-dir `patterns.sh` shim exec's it when a `python3>=3.11`
  is present and otherwise runs the bash body as the **fallback** (set
  `PATTERNS_FORCE_BASH=1` to force bash). Selection order is python3≥3.11 → bash,
  and a tool must **fail loudly** (non-zero + actionable message) rather than
  silently emit wrong/empty findings when its runtime is missing. (2) Every
  `*.sh` in `plugins/ tests/ bin/` must stay **bash-3.2 clean** — no `declare -A`,
  `mapfile`/`readarray`, namerefs, `${v,,}`/`${v^^}` case-conversion, or `;;&`.
  (3) No **GNU-only regex** either (#679): macOS ships **BSD** `grep`/`sed`, which
  read `\s`/`\S`, `\w`/`\W`, and BRE `\|` as **literals** and lack `grep -P`
  entirely — write `[[:space:]]`, `[[:alnum:]_]`, and `-E`. This one is dangerous
  because it is **silent**: the pattern stops matching, the scanner emits zero
  rows, and the scan still exits 0, so macOS sees a clean report of nothing.
  Prefer a pure-bash parse over `sed` for simple formats (`read_yaml_list` in
  `ship-issue/pre-review-gates.sh` is the worked example); mark a deliberate
  exception `# lint-allow-gnu-regex: <reason>`.
  (4) No **GNU-only `env --unset=VAR`** (#932): BSD `env` has no long options at
  all — it reads `--unset=VAR` as `-u` with the operand `nset=VAR` and dies
  `env: unsetenv nset=VAR: Invalid argument`. Write the attached **`-uVAR`**,
  measured working on both BSD env (macOS 26.6) and GNU coreutils 9.7; it also
  survives the array idiom these files use (`"${GIT_SCRUB[@]/#/-u}"`). It is
  **fail-closed, not silently-wrong** — `env` exits 1 and never execs the child,
  so no test ever ran against unscrubbed git state; the danger is the
  *diagnostic*, not the result. Loud in
  isolation but **uninformative in situ**: the idiom lives in test sandbox helpers whose
  `env … git init` is already `2>/dev/null`-suppressed and whose callers drop the
  status, so the sandbox var is never assigned and the suite dies far away with
  `sb: unbound variable` — naming neither `env` nor the platform. It sat in **46
  test files** undetected because `run-all.sh` runs only on `ubuntu-latest`; the
  lone `macos-latest` job (`bsd-probe`) runs just `probe-bsd-regex.sh` and
  `validate-python-ports.sh`. Mark a deliberate exception
  `# lint-allow-gnu-env: <reason>`.
  (5) Two more BSD splits found by the same sweep (#932), both **silent**:
  **`grep -q` inverts a match under `pipefail`** — `-q` exits on the first match,
  the upstream writer takes SIGPIPE, and the pipeline reports 141, so a locale
  that EXISTS read as absent in all 15 `patterns.sh` and their `truncate_chars`
  silently split multibyte characters (this is `7a7c0ac`'s lesson, reached from
  the other end; drop `-q` and redirect, and note a `grep -q` on a FILE is fine);
  and **BSD `sed` needs `;`/newline before a closing `}`** — `-e '1{/^$/d}'` dies
  with `extra characters at the end of d command`, which inside `$( )` is
  swallowed and shipped the WRONG release notes at exit 0. Also GNU-only, each
  measured on macOS 26.6: `realpath -m` (its `|| echo` fallback returns the path
  UNRESOLVED, which **defeated the symlink under-root guard** in
  `seed-worktree-trust.sh` — issue #21's surface), `mktemp --suffix=` and
  `touch -d` (both rejected while **still exiting 0**), and `date -d` (BSD spells
  it `date -r`). Bound with `bin/bounded-run.sh`, never GNU `timeout`. Mark a
  deliberate exception `# lint-allow-gnu-flag: <reason>`.
  `tests/lint-shell-portability.sh` enforces (2)–(5), and `tests/validate-python-ports.sh`
  pins the bash↔python TSV parity of every port (both run by `tests/run-all.sh`,
  so they gate CI and pre-push). The TSV contract
  (`file\tline\tcategory\tevidence\tcertainty`) is the language boundary — a port
  is a drop-in as long as its output matches. See `dev-core`'s `shell-scripting`
  skill for the portable idioms and the fail-loud version-gate template.

- **A Python tool with no bash twin gets pytest unit tests. Shell tests only
  its CLI contract** (epic #1408). Production code stays dependency-free: nothing
  under `plugins/` may import pytest. The **test harness** is a dev tool, though,
  like the pinned ruff and shellcheck. So pytest is pinned in
  `tests/requirements.txt` and run with no venv via
  `uv run --no-project --with-requirements tests/requirements.txt python -m pytest`,
  the same pattern `dev-core`'s `repo-baseline` Python slice prescribes to other
  repos. Two kinds of Python get two harnesses:
  (1) a **`patterns.py` port** stays under `tests/validate-python-ports.sh`. Its
  contract is the CLI TSV it shares with the `patterns.sh` fallback that base
  macOS runs, so shell is the right harness;
  (2) **every other Python tool** gets `tests/python/test_<stem>.py` with
  function-level cases (`parametrize` for tables, `tmp_path` for file I/O). Its
  shell suite keeps only the CLI contract (arguments, exit codes, output
  format) and one end-to-end path. Don't grow a function-level shell suite for
  Python, and don't count `tests/python-corpus/` coverage as testing, because
  that corpus asserts nothing by design.
  **The harness (#1409).** The pins live in `tests/requirements.txt` (pytest
  equals the repo-baseline slice's pin), and every consumer reads a version
  through `bin/python-test-pin.sh <pytest|pytest-cov|uv>`, never a copy.
  `tests/python/conftest.py` provides `load_tool("plugins/…/x.py")`, which
  handles hyphenated names and sibling imports, and `synced_copies(basename)`
  for parametrizing a synced pair. `bin/run-pytest.sh` (`just pytest`) resolves
  its runner in this order: a bounded-probe `uv run`, then python3 ≥ 3.11 with
  pytest, then exit 77. Two gates enforce the convention:
  - **`tests/validate-pytest.sh`** runs the suite. It fails on pytest exit 5 (no
    tests collected) and when nothing passed. It skips with 77 only when there is
    no runner, and CI sets `LIBRARIAN_PYTEST_REQUIRED=1`, which turns that skip
    into a failure.
  - **`tests/lint-python-unit-tests.sh`** is the ratchet. Every tracked non-port
    `plugins/**/*.py` needs a `tests/python/test_<stem>.py`, where the stem is
    the basename with `-` mapped to `_`. The only exception is a tool listed in
    `tests/python-unit.baseline`, and that list may only shrink: an entry whose
    module now exists fails, and so does a stale entry.

  So a new tool lands with its module, and never with a baseline line. Coverage
  goes to Codecov under the `python-unit` flag. When a tool's module lands,
  retire the tool from `tests/coverage-python.sh`'s `NON_PATTERNS_TOOLS` and
  delete its corpus driver; `validate-coverage-corpus.sh` fails on a tool it
  measures both ways. Children #1410–#1414 migrate the remaining tools.

- **The big test suites are SPLIT: thin entry point + sourced fragments** (#564).
  Split suites (among them `validate-golem-scripts`, `golem-gate-watch`, `validate-release`,
  `validate-golem-notify`, `validate-worktree-guard`, `validate-ci-wait`, `validate-prepush-quality-gates`,
  plus the `coverage-python` corpus, and `validate-workflow-helpers.mjs` on the node side) keep only a
  header, path consts and the dispatch list; the cases live in
  `tests/<suite>/NN-<area>.sh` and the shared plumbing in
  `tests/lib/<suite>-sandbox.sh`. **Add a case to the fragment that owns the
  area, never to the entry point.** Four rules that are easy to get wrong:
  (1) fragments are **sourced, not executed** — no shebang, a `# shellcheck
  shell=bash` directive instead (without it shellcheck errors SC2148);
  (2) a const in the entry point that only the fragments read needs a
  `# shellcheck disable=SC2034` — block-scope it with `{ ... }` when it covers
  several, since a bare directive only covers the next statement;
  (3) the entry point declares an **explicit ordered** fragment list —
  `run_test` order is not fragment order, and in `validate-golem-scripts` not
  even definition order — dispatched via `source_fragments`
  (`tests/lib/fragments.sh`), which **fails the suite** if a `*.sh` on disk is
  unlisted or a listed one is missing; (4) dispatch with `run_fragment_test` so
  a failure names its fragment. A helper used by exactly one area stays in that
  area's file — the shared library must not accrete single-use code.
  **Copy the entry point's tail, never regenerate it** (#899): rebuilding it from
  the `run_test` dispatch lines drops what FOLLOWS them, and what follows them is
  the trailing `generate_report` — the only call that turns `TESTS_FAILED` into a
  non-zero exit. Without it a suite prints `FAIL` lines and still exits 0, so
  `run_stage` renders `[ok]`; that is how #859's split shipped a suite reporting
  `18 passed` with two assertions failing. `tests/lint-suite-reporting.sh` (run by
  `tests/run-all.sh`, so it gates CI and pre-push) now requires a **column-0**
  `generate_report` as the **last executable statement** of every harness-sourcing
  suite — column-0 because eight suites legitimately call it *indented* on a skip
  branch, and last-statement because a following `exit 0` discards the verdict
  just as thoroughly. The harness-side `EXIT` trap was rejected deliberately: 39 of
  the 94 suites already arm their own cleanup trap, which would silently overwrite
  it.
  `.mjs` areas follow the same shape with `run()` exports, one shared
  collect-all `failures` array (`tests/lib/mjs-assert.mjs`), and a `try/catch`
  per area so a throw outside an assertion cannot mask its siblings. When adding
  a new `.mjs` module directory, add it to `tests/coverage-mjs.sh`'s `--include`
  list or its lines silently vanish from Codecov.

- **Scanner exclusions ARE project-configurable — via `.claude/pre-review.yml`,
  and only after the scanner is right** (#894). `ship-issue`'s pre-review
  pre-scan merges that file over its bundled `test-skip-patterns.default`. It
  reads three sibling keys that are **distinct claims** — `test_skip_patterns`
  ("this file needs no test of its own"), `test_patterns` ("this file IS a
  test"), and `stdout_is_output` ("these writes are the program's output") —
  so pick by what is structurally true of the file, not by which one silences
  the row. A sourced fragment (`.`-sourced, no entry point, covered through its
  parent's suite) is a `test_skip_patterns` entry; it is not a *test*, so
  `test_patterns` would be a false claim. Two rules govern every addition:
  (1) **fix the detector before configuring a finding away.** #894 opened with
  three named files and turned out to be eight, two of which were a glob bug —
  `tests/golem-scripts/` grew past 99 and the split-suite arm matched exactly
  two digits, so `100-mode-check.sh` and `110-tracks-runbook.sh` were invisible
  and their sources read as untested. Config there would have recorded a false
  claim over a true one; the fix is what makes the file a policy statement
  rather than a mute button.
  (2) **an entry states a structural fact, never a preference.** "Has no entry
  point" qualifies; "we chose not to test this" does not — that file is
  *untested*, and an exemption would make the gate assert the opposite of the
  truth, which is the silence-reads-as-a-pass shape (#538/#571) this repo keeps
  filing issues about. Hence `bin/ruff-version.sh` and
  `.devcontainer/post-start.sh` stay **firing** — the first as the live
  control that the file is not a blanket mute, the second because its gap is
  real (#948). (`post-create.sh` stopped firing by gaining a real test,
  `tests/validate-post-create.sh`, not an entry here.) Verify a change to that file by A/B: scan
  `git ls-files '*.sh'` before and after and confirm only the intended rows
  moved.

- **The two biggest `workflow.js` harnesses are GENERATED — edit the fragment,
  never the artifact** (#806). `ship-issue/workflow.js` and
  `codebase-audit/workflow.js` are the byte concatenation of the ordered
  fragments in their `workflow.src/` sibling directory. After editing any
  fragment run `just gen-workflow-js`; `tests/lint-workflow-js-generated.sh`
  (run by `tests/run-all.sh`, so it gates CI and pre-push) fails the tree while
  an artifact is stale. Four things to know:
  (1) **Concatenation, not bundling.** A workflow.js is parsed as a *script*, so
  every `import` spelling fails at parse (#712 probed all three) — which is why
  a sibling-module split is impossible and why `BUDGET_FLOOR` is duplicated
  across harnesses rather than shared. Concatenation needs no module system, so
  the artifact contains no import even though it came from nine files.
  (2) **The manifest is explicit and ordered, never a glob** — same shape and
  same reason as `tests/lib/fragments.sh`. It fails in *both* directions (an
  unlisted fragment on disk, a listed one missing), and the order is
  load-bearing: `sanitize` is called at module load by `NEW_DIMENSIONS`, so
  reversing those two fragments is a TDZ throw on the `issue`-truthy branch only
  — invisible to a test that extracts without an issue (#260).
  (3) **The artifact stays committed and freshness is checked locally, not at PR
  time.** `claude plugin install` copies `plugins/` as-is with no build hook, and
  the ship-issue harness runs on every local review cycle — so a PR-tied
  generator would let a fragment edit silently review with the old bytes.
  (4) **Enrollment rule:** a harness enrolls when it exceeds the js `high`
  production-LOC budget. Measured 2026-08-25: ship-issue 916 and codebase-audit
  803 are over it; orchestrate 797 and code-reviewer 670 are over `warn` only,
  and rebase-agent 331 / ci-fixer 310 are well under. Re-measure with
  `ship-issue/plan-lens.sh` before enrolling another. Note the `@generated`
  banner does **not** silence the size row (verified) — this convention is
  justified by editing ergonomics, not by quieting the lens.

- **`ship-issue`'s review step runs the Workflow harness — it is not optional,
  and it overrides a general "don't use workflows" default.** `ci-review-protocol.md`
  step (c) and `pre-ship-validation.md` check #6 both say to invoke the **Workflow
  tool** with `ship-issue/workflow.js`. That harness fans five review dimensions
  out as one parallel barrier under a shared budget, then runs a fresh judge whose
  ordered rule list computes blocking-vs-deferrable. A hand-rolled substitute —
  one general-purpose subagent per cycle — is not a cheaper version of it; it is a
  different and much worse thing. Measured on PR #642: harness cycle **5.4 min**
  (7 agents, 5 dimensions, 50k output tokens) versus **9–61 min** per serial
  subagent cycle, eight cycles, ~2.5 h total. The serial cycles also lost the
  pre-scan handoff, the conventions digest, and the judge, and each re-derived the
  manifest from scratch.

  Some harnesses inject a session-level instruction like *"do not use workflows
  unless the user requested it"*. It is a sensible default against unprompted
  agent fleets, and it does **not** cover this: a user who invoked
  `/workflow:ship-issue` (or `/workflow:golem`, or `/workflow:orchestrate`) has
  requested the pipeline this step belongs to. If you believe a session rule
  forbids the harness, **say so and ask** before the first review cycle — do not
  resolve the conflict silently, and above all do not skip the harness while
  still spawning subagents, which takes the cost of both and the benefit of
  neither. Also honor the narrowing: after cycle 1, review the **fix delta**
  (#492), not the full diff.

- **The `containers` submodule is pinned** (`update = none`). It builds the
  devcontainer (`build.context: ../containers`). The `repo-baseline` template
  pins are the one source of the shared tool versions (#1674), and
  `.devcontainer/docker-compose.yml` passes each as a `<TOOL>_VERSION` build arg:
  a tool the image ships at another version fails the rendered repo's version
  gate in every pre-push. So a submodule bump moves no pinned tool. To move one,
  edit the pin, its `tools.sha256` rows and the build arg together, then rebuild
  the container. `tests/lint-devcontainer-tool-args.sh` checks pin against build
  arg and runs in CI. `tests/lint-containers-tool-pins.sh` checks that the
  recorded submodule commit declares the arg (77 in CI, which has no submodule).

- **A gitleaks hit on prose is a false positive with a sanctioned fix** (#872).
  The pre-commit `gitleaks protect --staged` auto-discovers the root
  `.gitleaks.toml`, which extends the stock rules with **one** allowlist:
  `generic-api-key` whose captured secret is lowercase words joined by `/`
  (`internal/private` beside `API` in a test label clears its entropy bar). On a
  blocked commit, read the finding's `Secret` field first. A real value: unstage
  it. A slash-run the config should already cover: suspect a gitleaks older than
  8.25, which ignores `[[allowlists]]`. Any other prose: mark that line
  `# gitleaks:allow (<reason>)`, or widen the config consciously, with the reason
  in its header and `tests/validate-gitleaks-config.sh` green. Keep the label
  worded for its reader rather than for the scanner, widen by secret shape rather
  than by path (`tests/` holds the fake-token fixtures), and let the hook run to
  completion: the fix belongs in the config or at the line, never in a
  `--no-verify` bypass.

- **GitHub Actions are SHA-pinned with a version comment.** Every `uses:` in
  `.github/workflows/*.yml` pins a full 40-char commit SHA followed by a
  `# vX.Y.Z` comment (`actions/checkout@<sha> # v4.3.1`). The SHA and the
  comment MUST be bumped **together** — a drift means CI runs a different
  version than advertised. `.github/dependabot.yml` (github-actions ecosystem)
  does this atomically in a weekly grouped PR; `tests/lint-action-pins.sh`
  (run by `tests/run-all.sh`, so it gates CI and pre-push) enforces the
  pinned-SHA + version-comment **format** offline. Dependabot's PRs commit as
  `ci(deps): …` to satisfy the `conform` scope enum (`.conform.yaml`).

- **Plugin prose has a size budget, ratcheted** (#589). Markdown is the largest
  surface here (~20.6k lines, more than the shell and JS combined) and grows
  faster than either, so `tests/lint-prose-budget.sh` (run by `tests/run-all.sh`,
  so it gates CI and pre-push) budgets every `plugins/**/*.md` by file type.
  Three rules to know:
  (1) **One threshold table.** The budgets are
  `check-decomposition/thresholds.yml`'s `bloat_thresholds` — the same table the
  audit lens, the review lens, and index health read. The gate **parses** it; it
  keeps no copy. Never hardcode a prose threshold in a consumer, for the reason
  stated in that file: two tables over the same files that must agree is exactly
  the duplication #663 was filed to eliminate.
  (2) **The ceiling is `max(type budget, baseline entry)`,** where the baseline
  is `tests/prose-budget.baseline`. This is what lets the gate land green on a
  tree that already exceeds its budgets while still failing on **growth** — a
  fixed constant cannot do both. A file may shrink freely
  (`tests/lint-prose-budget.sh --regen` then **tightens** the entry); **raising**
  an entry is a deliberate one-line diff that wants a reason in the commit
  message. A brand-new file gets its real type budget, never the loosest number
  in the repo.
  (3) **`docs/verification/**` is exempt**, by construction rather than by a
  filter — the gate's root is `plugins/`, so those dated transcripts are simply
  never walked. Same reason `lint-command-refs.sh` exempts them: their length is
  evidence, and a budget over them would pressure someone to edit a session log
  to fit. Note this gate **fails loud** on a missing runtime rather than
  returning the 77 sentinel — 77 is for an absent *linter*, and coreutils being
  gone is a broken environment, not an unavailable optional tool.

## Common commands

```bash
just              # list recipes
just validate     # validate manifests
just test         # run the full local test suite (tests/run-all.sh; mirrors CI)
just pytest       # plugin tools' pytest unit tests (tests/python/, pinned via uv)
just lint         # dprint + taplo + rumdl + ruff (check + format) + manifests
just fmt          # format JSON/YAML/TOML/markdown/Python
just install-hooks

bin/fetch-corpora.sh          # materialize the pinned design-review corpora
bin/fetch-corpora.sh --list   # which are present, and at which pin
```

**Corpora are pinned and fetched deliberately — never by the test suite**
(#1075). The design-review scanners (#1067) cannot be measured against this repo,
which ships no UI code, so their precision figures come from external projects
pinned to a full 40-char SHA in `tests/corpora.manifest` and materialized by
`bin/fetch-corpora.sh` onto `librarian-corpora:/cache/corpora` (falling back to
`/tmp/corpora` on a host with no container). Three things to know: the fetcher
**verifies `HEAD` equals the pin** rather than trusting the fetch, because a
fetch that landed on a branch tip looks exactly like success; `just test` and the
pre-push hook **must never fetch**, so both shipped gates are offline; and
publishing a measurement means adding a `<!-- corpus: <name> <sha> -->` line,
which `tests/lint-measurement-citations.sh` fails closed against the manifest.
The reserved 77 sentinel belongs to the corpus-*consuming* gates
(#1069/#1071/#1072/#1074), which key it on `corpora_present` — not to these two,
which need no corpus and would be inert if they skipped. Full rationale:
`tests/ARCHITECTURE.md` § Pinned external corpora.

**Capture the suite's output — never pipe it** (#854). `bash tests/run-all.sh |
tail -45` exits **0 on a red suite**: a pipeline reports its *last* command's
status, so the caller reads `tail`'s success. Capture instead, and read the code:

```bash
tests/run-all.sh > /tmp/run.log 2>&1; echo $?
```

No `bash` prefix, on purpose (#1247): a worktree-isolated golem session refuses
`bash <script>` followed by a `$?` read, and the bare executable keeps both the
log and the code (`next-issue/worktree-safe-recipes.md`).

The runner mirrors its failure verdict — banner plus the names of the failed
stages — to **stderr**, which a stdout-only pipe cannot swallow, so a piped run
is loud even though its exit code is still lost. That is a backstop, not a
license: only the captured form gives a caller an exit code it can trust.
`tests/validate-run-all-reporting.sh` pins both halves.

**The stage list lives in `tests/shards/`, and CI runs the shards as a matrix**
(#960). `run-all.sh` no longer lists stages: they sit in ordered
`tests/shards/NN-<area>.sh` fragments named by a `SHARDS` manifest, the same
explicit-and-ordered shape (and for the same reason) as `tests/lib/fragments.sh`
and the `workflow.src/` manifests. A bare `bash tests/run-all.sh` still runs
**everything**, so `just test` is unchanged; `--shard 10-portability` runs one
leg, `--parallel` runs every leg at once on this box (`just test-parallel`), and
`--changed-files FILE` narrows the run (the pre-push hook's mode, below). Four
things to know:
(1) **Add a stage to exactly one shard**, never to `run-all.sh`.
(2) **`tests/validate-shards.sh` fails closed in five directions**: an unlisted
shard on disk, a listed shard that is missing, a stage claimed twice, any
`tests/*.sh` gate dispatched by **no** shard, and a `ci.yml` or `release.yml`
matrix that differs from `SHARDS` (#1332). The last two are what sharding newly
makes possible: a renamed gate or an unlisted leg can stop running while every
shard stays green. Each direction has a negative fixture proving it fires.
It runs as a stage in **every** shard, because the shard that owns a gate is
exactly the shard that might not be running.
(3) **The split is bounded by its largest stage.** Shell portability is
indivisible and is essentially its whole leg (554s of 557s in run 50941280588),
so `10-portability` sets the floor however the rest is arranged. That bound is
**structural, not a number**: each leg gets its own runner, and the stage read
464–704s across same-day runs. Compare sums within one run, never across two,
and never pair a stage time with another run's leg total. #1332 added
`40-delivery` when `20-golem` reached 1041s of its 1200s cap (run 50945669159);
the legs now average 567 / 567 / 568 / 550s over seven full runs' stage times
(50905144810 to 50989795375). One run's legs still differ by 41–252s, because
runner speed does. Every run is in `docs/verification/shard-balance-e2e-1332.md`. **No shard is a free slot for a
heavy gate**: re-measure all four sums before adding one. Three stages live in
`30-scanners` for balance rather than theme (tagged at their call sites). Setup is
not the lever: #964 measured it at 17–22s per leg, not ~120s (the larger figure
includes runner queue time), and per-shard conditional setup risks a shard
silently losing a linter, the #538/#571 inert-gate shape. If a shard nears its
`timeout-minutes`, re-balance or add a shard; do **not** raise the cap, which is
what #834 and #932 each did before this split. A new shard needs its file, a
`SHARDS` entry, and a line in both workflow matrices.
(4) **Six gates `sed`-slice functions out of `run-all.sh`** by the anchor
`/^name() {/,/^}/` (`validate-lint-gates`, `validate-skip-visibility`,
`validate-run-all-reporting`, `validate-okf-bundle-gate`,
`validate-prepush-narrowing`, `validate-run-all-parallel`). `run_stage`,
`note_skip_in_step_summary`, `print_summary`, `emit_summary`,
`run_shards_parallel`, `_par_cleanup` and the bare `SKIP_EXIT_CODE=` /
`_skips_header_written=` assignments must stay at **column 0** in that file.

**`git push` already runs the suite — narrowed and in parallel — so do not run
it by hand first** (#1020). lefthook's **pre-push** `quality-gates` step runs
`bin/prepush-quality-gates.sh`, which starts the suite when the push changes or
deletes a path under `plugins/` or `tests/`, or one `narrow_failopen_reason` names
(rule 2 below). It calls that function, so there is no second list to keep in step
(#1692). A push that touches only other paths, such as `docs/` or a root config
file, does not start the suite, even if a stage maps them. CI checks it before the
merge. The step is a lefthook **script**, not a command: lefthook skips a pre-push
command when no pushed path still exists, so a push that only deletes files would
start nothing (#1702).
The hook reads the pushed refs from git's stdin, lists the
paths the push changes, and runs `tests/run-all.sh --parallel --changed-files
<list>`: only the stages those paths can affect, with all the shards at once.
The range is `<remote-sha>..<local-sha>` only for a **fast-forward**. A
rewritten push (rebase + `--force-with-lease`, so the remote tip is not an
ancestor) diffs from the merge-base with the base ref, like a new branch does
(#1318). Diffing from the old tip would pull in every commit main gained since,
and one `bin/` or `tests/lib/` path among them forces the full suite. A stale
local `origin/main` only widens the list, never narrows it.

**Narrowing is a text-match approximation, not a coverage guarantee.** A stage
is selected when its gate (or a fragment dir it names) mentions a changed path,
its basename, or its owning skill directory. It cannot follow indirect
dependencies: change a sourced helper `lib/foo.sh` whose consumer is the only
file a gate names, and the gate that really exercises `foo.sh` is narrowed out —
and if `foo.sh`'s basename appears in some unrelated gate, the path even reads as
mapped. **A full shard-matrix run of the merge head plus the merge invariant is
the actual coverage guarantee; a narrowed run is a fast early signal.** Every narrowed run says
`NARROWED RUN … NOT a full pass` at the end, and prints `[NARROWED]` per stage it
skipped. The rules, all in `tests/lib/narrow.sh`:
(1) **always run** — every `lint-*` gate, `validate-shards`, manifest validation,
`probe-bsd-regex`, and any gate whose text walks the tree (`git ls-files`, a
`find` over `plugins`/`REPO_ROOT`/the memory dir); the two per-file lints
(shell portability, shellcheck) scan only the changed scripts (portability adds
its smoke canaries) but still run their own
negative fixtures; (2) **fall back to the full suite** for any path under
`tests/lib/`, `tests/shards/`, `bin/`, `.github/`, for `tests/run-all.sh` and
`lefthook.yml`, for any path **no** stage maps, and whenever the pushed range is
undecidable;
(3) `LIBRARIAN_PREPUSH_FULL=1` forces the full suite and
`LIBRARIAN_PREPUSH_SERIAL=1` runs the shards one after another (memory-tight
host); the #1054 branch-delete short-circuit still skips everything.

**At most N pre-push suites run at once on a host** (#1604,
`bin/prepush-slots.sh`), so parallel golems do not oversubscribe the CPU. N is a
quarter of the cores, at least 1; `LIBRARIAN_PREPUSH_SLOTS` sets it and `0` turns
the cap off. A push with no free slot prints `waiting for a pre-push slot` and waits
up to `LIBRARIAN_PREPUSH_SLOT_WAIT` (600 s), then runs anyway: the suite is never
skipped. **A waiting push is not hung, so don't kill it.** Slots live in `/tmp`, so
the cap is per container. The cap trades burst time for load: with 2 slots, four
pushes at once took 209 s to all finish against 184 s uncapped, at about half the load
(`docs/verification/prepush-slots-e2e-1604.md`). A test that runs the hook must set
`LIBRARIAN_PREPUSH_SLOTS=0` or its own `LIBRARIAN_PREPUSH_SLOT_DIR`, since the suite
around it already holds a slot.

**PR CI narrows too, and the full matrix runs once per merge** (#1329), behind
the repository variable `CI_TIERING` (unset means every run is full, as before).
Four things to know:
(1) **One selector.** `ci.yml`'s `select` job runs `bin/ci-select.sh`, which
feeds `narrow_init` the PR's merge-base range (`base...head`). Each shard leg
gets `--changed-files` only on `mode=narrowed`. Anything undecidable, the
`ci::full-tests` label, and every non-PR event run full.
A PR head that pre-push **already passed** skips the shard legs
(`mode=prepush`, #1606). After a green run on a clean checkout of the pushed
commit, the hook pushes a record to `refs/prepush/<branch>` through
`bin/prepush-record.sh`. `select` honours it only when it names the exact head
and covers every changed path; any doubt runs narrowed. The hook records nothing
if a gate skipped (77), bar the `SKIPS_OK` list in
`bin/prepush-quality-gates.sh`. The record is cumulative (#1614): a
push adds its paths to the existing record's, but only when that record's commit
is an ancestor and this push tested every path that differs from it. A push that
rewrites the recorded commit, or one that follows an unrecorded push whose
changes it did not test, carries nothing. The accepted cost: stages mapped to
earlier paths are not re-run on later commits until the full run before the
merge. It is a ref because the container's token cannot write commit statuses.
`LIBRARIAN_PREPUSH_RECORD=0` turns recording off.
(2) **The Merge gate is red on any run that was not full.** A narrowed pass must
not satisfy the required check, or a human merge of a narrowed-only head would
bypass the full run. `tests/validate-merge-gate.sh` executes the gate's `run:`
body to pin it.
(3) **The ship merge step supplies the full run.** `ci-full-run.sh` (workflow
plugin) runs before every merge or `arm`, pinned to the head about to merge. It
works on the head's own `pull_request` run: it reuses it if it passed, joins it
in flight, or re-runs all its jobs, and ci.yml's `select` treats any attempt
after the first as full. It re-runs only a narrowed run, read from the leg job
names, which carry select's mode. A full run that failed is a real failure. It
never dispatches. The ruleset ignores a
`workflow_dispatch` run's Merge gate, even a newer green one (#1456, measured on
PR #1454). It waits on the run's ID and never reads the check rollup.
Review-cycle waits pass `ci-wait.sh --ignore-check "Merge gate"`. Both read
`.claude/ci-tiering.yml`, which is committed only when tiering is switched on.
(4) **Activation is ordered and operator-gated**:
`docs/verification/ci-tiering-tally-1329.md` carries the runbook (rulesets,
release, variable, config file) and the before/after CI-minute tally.

**Three sweep-heavy gates also have a SMOKE tier, and the full sweep runs
weekly** (#1331). Those gates are shell portability, the pre-scan differential,
and lint-gate integrity. They resolve `LIBRARIAN_TEST_TIER` through
`tests/lib/tier.sh`:

- **Smoke** on a narrowed run. It keeps the negative fixtures, the changed files,
  and a canary set, and escalates to full when a sweep's own subject changed.
- **Full** otherwise. `LIBRARIAN_TEST_TIER=full` and `LIBRARIAN_PREPUSH_FULL=1`
  also force full, and an unknown value fails loud.
- **Where each tier runs.** A narrowed PR leg (CI tiering on, #1329) runs smoke.
  The merge head's full run, main, and tags run full.
  `.github/workflows/regression-tier.yml` runs the full sweeps weekly.
  When red, it opens or comments on a tracking issue through
  `bin/regression-tier.sh`.
- **Adding a gate to the weekly tier.** Wire it as `bin/regression-tier.sh run
  tests/<gate>.sh` there. `validate-shards.sh` accepts that spelling as a
  dispatch, so a gate in no shard and no schedule still fails.

**Measured** 2026-12-22 (#1332, one box, four shards, load average 8–12; record
in `docs/verification/shard-balance-e2e-1332.md`): the narrowed run for a change
to one plugin script (`plugins/workflow/scripts/context-budget.sh`) takes
**222 s** (74 stages ran, 2 skipped, 90 narrowed out). The full-suite
parallel fallback took **407 s and 686 s** on this change's first two pushes.
Absolute numbers swing with host load, so compare within one session.
Since #1330 the `golem/worktree helper scripts` tree scans are their own
always-run stage (`validate-golem-tree-invariants.sh`). The suite itself is
path-mapped and runs **per fragment**: `tests/lib/fragment-select.sh` picks the
fragments whose code names a changed path. A one-script `golem-launch.sh` push
measured 263 s → 150 s.
Add a new `plugins/`-wide scan to that gate, never to a fragment.
**Push with a 1500 s timeout, in the background** (a foreground Bash call stops at
600 s): 900 s covers the slower full fallback above with headroom, plus up to 600 s
waiting for a slot. Under `LIBRARIAN_PREPUSH_SERIAL=1`
use 2400 s. Running
`just test` or `just lint` first pays for the same gates twice and buys no
safety: the hook runs *after* and is what blocks the push. Run the **targeted**
gate for what changed when it is cheap (`tests/lint-action-pins.sh` is 2 s for a
pinned `uses:`), and reach for the full local suite (`just test-parallel`) only
while iterating on a failure, or when a late failure is expensive - mid-release,
or before pushing a tag.

**Linting is language-by-language and gated in CI + pre-push.** Formatting/lint
for JSON/YAML/TOML/markdown is dprint/taplo/rumdl (via `just lint`). The two
in-repo languages each have a `tests/run-all.sh` gate: **shell** →
`tests/lint-shellcheck.sh` (`shellcheck --severity=warning` over `plugins/ tests/
bin/`) plus `tests/lint-shell-portability.sh` (bans bash-4 constructs,
GNU-only regex, and GNU-only `env --unset=`; macOS bash-3.2 + BSD
grep/sed/env target); **Python** →
`tests/lint-python.sh` (`ruff check` +
`ruff format --check`, config in `ruff.toml`, py311 target). CI installs
`shellcheck`/`ruff` (and asserts they are on PATH) so they genuinely run there —
see `.github/workflows/ci.yml`. It installs `rumdl` too (#1289), at the
repo-baseline `tools.versions` pin read through `bin/baseline-tool-pin.sh` and
sha-verified against `tools.sha256`. Without it the `.claude/memory/` markdown
gate skips in CI, and a rumdl bump breaks local pushes while main stays green.
It installs `typos` (#1674) and `lefthook` (#1708) the same way, the latter so
the test that pushes through the real hook runs there;
`LIBRARIAN_LEFTHOOK_REQUIRED=1` makes its skip a failure.
`ruff`, `shellcheck`, and `shfmt` also run in the lefthook pre-commit hook.

**A gate whose tool is absent exits the reserved sentinel 77 — never 0.**
`run-all.sh` renders 77 as `[SKIP] … did not run` rather than `[ok]`, because a
silent skip is indistinguishable from a pass, which is how a gate can sit inert
unnoticed (#538 for Python, #571 for shell — both now on the sentinel). This is
a **whole-gate** signal: a per-case `skip_test` inside one test function (as in
`tests/lint-shell-portability.sh`'s `mktemp` guards) is a different thing and
correctly leaves the rest of the gate running. Runner resolution differs by
language — the Python gate goes `ruff` on PATH → **probed** `uvx ruff` → skip,
where the probe matters because `uvx` can be installed but offline/uncached and
an unprobed call would hard-fail instead of skipping; the shell gate simply looks
for `shellcheck`. `just lint` shares the Python gate's ruff→uvx resolution
(#544), so the two documented entry points agree on a uvx-only host.
`tests/validate-lint-gates.sh` is the meta-gate pinning all of this — runner
resolution, both gates' skip sentinel, the justfile fallback, and that a hanging
`uvx` probe cannot wedge either entry point.

**The ruff version is pinned in exactly one place** (#542): `required-version`
at the **top level** of `ruff.toml` (under a `[table]` ruff rejects it as an
unknown field). Every path that installs or resolves ruff —
`.devcontainer/post-create.sh`, `ci.yml`, `release.yml`, `lint-python.sh`'s uvx
fallback, and the justfile's — reads it through `bin/ruff-version.sh`; never
hardcode a version in a consumer. The pin is self-enforcing: ruff **refuses to
run** (exit 2) when the binary disagrees, which is what covers the callers with
no install step to pin (lefthook's bare `ruff` on staged files, and running it by
hand) — but it also means a path left unpinned hard-fails on ruff's next release
rather than drifting quietly. Bumping is a deliberate one-line edit followed by
`just test` + `just fmt`; no dependabot ecosystem covers it.

## Commits

Conventional Commits enforced by `conform` (`.conform.yaml`). Scopes are the
plugin names (`dev-core`, `review-audit`, `workflow`) plus repo subsystems
(`marketplace`, `manifests`, `scripts`, `tests`, `ci`, `devcontainer`, …).

## Releases

**Never hand-edit `VERSION`** — always release through the script so the
`VERSION` file, all three `plugin.json`, the `marketplace.json` entries, and
`CHANGELOG.md` stay consistent (`tests/validate-manifests.mjs` enforces the
name+version agreement).

```bash
just release-patch   # 0.1.0 -> 0.1.1 (bug fixes)
just release-minor   # 0.1.0 -> 0.2.0 (new skills/agents, additive)
just release-major   # 0.1.0 -> 1.0.0 (breaking changes)
```

`bin/release.sh` bumps `VERSION`, stamps every manifest in lockstep
(`bin/stamp-versions.mjs`), and regenerates `CHANGELOG.md` from conventional
commits (git-cliff, `cliff.toml`). It does **not** commit/tag/push by default —
review the diff, commit on a branch, and open a PR. Cut the actual release from
`main` with the auto flags (`bin/release.sh --full-auto patch`) or by pushing an
annotated `vX.Y.Z` tag: the `release.yml` workflow validates the tagged tree,
**cosign-keyless-signs a `git archive` tarball of the tag** and publishes it
alongside the GitHub Release as `librarian-<version>.tar.gz` +
`.tar.gz.sigstore.json` (the Sigstore bundle carrying both the signature and the
Fulcio cert — cosign 3.x's `--new-bundle-format`; the verification contract,
recipe in `README.md` § "Verifying a release").
Because keyless signing needs the CI OIDC token, `release.yml` is the canonical
signed publisher; `bin/release.sh --full-auto` deliberately skips its local
`gh release create` once the tag is pushed (see
`bin/lib/release/git-automation.sh`) so it never races an unsigned release past
CI. Deferring to CI is not the same as CI succeeding (#1065), so after the push
it **waits for that run** and checks that the Release and both assets exist
and are non-empty (`bin/lib/release/verify-publish.sh`). When `cosign` is on
PATH it also runs the README `verify-blob` recipe; a recognised signature,
identity or bundle rejection is exit 1, while cosign failing without a verdict
(offline, TUF/Rekor fetch) is exit 2, and without cosign the success line says
the signature was NOT verified (#1470). It exits 1 on an observed failure and 2
when it cannot observe the outcome (no `gh`, or the run is still going at
`RELEASE_VERIFY_TIMEOUT`). Only a published release exits 0, and its success
line says whether cosign verified the signature or was absent. A caller that
reads only the exit code can set `RELEASE_VERIFY_REQUIRE_COSIGN=1`, which makes a
missing cosign exit 2 instead of 0 (#1480). Any value other than `0`/`1` fails
loud. That published tag is what
[containers#608](https://github.com/joshjhall/containers/issues/608)'s
`LIBRARIAN_REF` discovers via `releases/latest`.
