# Memory index

<!-- Root index: first-order memories inline; everything else behind a sub-index. -->
<!-- Sub-indexes are index-*.md — read one when its topic comes up. -->
<!-- rumdl-disable MD013 MD033 -->

## Sub-indexes (read on demand)

- [Runtime & tooling](index-runtime.md) — workflow.js sandbox, shell traps, lint gates, skill/agent packaging
- [Git, worktrees & releases](index-git-release.md) — cutting a release, merge/push verification, worktree isolation
- [Golem & orchestration](index-golem.md) — dispatch, gate watching, liveness signals, worktree guards
- [Review harness & scanners](index-review-audit.md) — review cost/behavior, audit scanners, coverage, autonomy
- [Test validity](index-test-validity.md) — **read before writing a regression test or trusting a green suite**

## Operator directives

- [Workflow harness is pre-authorized](workflow-harness-standing-authorization.md) — a `/workflow:` invocation IS the opt-in; don't re-ask each session
- [No --no-verify: fix the lint](no-noverify-fix-the-lint.md) — never skip rumdl/typos; don't `rumdl fmt` blind; only indexes are exempt
- [Librarian runs outside containers](librarian-runs-outside-containers.md) — Mac/bare-linux/container alike; never hard-depend on the submodule
- [Librarian adapts to repo policy via config](librarian-adapts-to-repo-policy-via-config.md) — policy is setup-time TOML read by scripts, never prose
- [Python tools get pytest unit tests](python-tools-get-pytest-unit-tests.md) — no bash twin → pytest via uv (dev dep OK); shell tests only the CLI contract; ports keep the parity gate
- [Never time out a human gate](never-timeout-human-gate.md) — WAIT indefinitely for the answer; never lapse and decide alone
- [Ask at the review limit](ask-at-the-review-limit.md) — cycles used up with something blocking or unreviewed: ask EACH time
- [Ask before choosing the issue repo](ask-before-choosing-issue-repo.md) — a cross-repo follow-up is the user's call; don't default
- [Surface follow-ups before declaring done](surface-followups-before-declaring-done.md) — list every deferred finding + a recommendation, and ASK
- [Track runs absorb their follow-ups](track-runs-absorb-their-follow-ups.md) — a golem-filed follow-up joins its source lane as filed, never the general backlog
- [L3 broker plan-gate](l3-broker-plan-gate.md) — present each plan in-session, human decides HERE; never route to a TTY
- [Orchestrate broker-then-send](orchestrate-broker-then-send.md) — orchestrator SENDS the keystroke after approval; never hand back
- [Ship then merge and prune](ship-then-merge-and-prune.md) — carry through to merge+prune once green + clean; orchestrated runs also update local main
- [Umbrella Closes vs Contributes](umbrella-issue-closes-vs-contributes.md) — one slice → "Contributes to #N" + follow-up
- [Closes trailer in squash commit](closes-trailer-in-squash-commit.md) — the squash COMMIT auto-closes even if the PR body says Contributes
- [Closing keyword fires from prose](closing-keyword-fires-from-prose.md) — explaining the trailer in prose closes the issue; verify state AFTER merge

## How I get things wrong (applies to every task)

- [A filled cell can emit under the wrong category](filled-cell-can-emit-under-the-wrong-category.md) — a mis-filed `M` cell hides worse than an honest `—`; audit by column name
- [Comments assert intent, not code](comment-asserts-intent-not-code.md) — the comment claims what the code lacks, and HIDES the defect
- [Doc claims a consumer that never adopted](doc-claims-a-consumer-that-never-adopted.md) — grep from the CONSUMER side, per call site
- [A comment can assert a SAFETY property](comment-asserts-a-safety-property.md) — "safe because the twin does Z" is a claim; measure it
- [An issue's symbol inventory needs re-measuring](issue-symbol-inventory-needs-remeasuring.md) — the table counts NAMES and has drifted; grep declarations, diff bodies
- [Gate header claims an unimplemented check](gate-header-claims-an-unimplemented-check.md) — grep for the enforcing code
- [A vacuous scan reads as a clean verdict](vacuous-scan-reads-as-a-clean-verdict.md) — assert the corpus was non-empty BEFORE reporting clean
- [A SKIP inside a green banner is not a pass](skip-inside-a-green-banner-is-not-a-pass.md) — grep `[SKIP]` and ask if it covers what you touched
- [Parity proves agreement, not correctness](parity-proves-agreement-not-correctness.md) — blind to defects BOTH runtimes share; assert content too
- [Targeted gates miss what only the suite checks](targeted-gates-miss-what-only-the-suite-checks.md) — repo-wide invariants need the full suite when a change ADDS a file
- [Detector needs a certainty tier](detector-needs-a-certainty-tier.md) — measure the idiom's hit rate before implementing
- [An issue's stated cause can be false](issue-cause-may-be-falsified-by-measurement.md) — A/B the SUGGESTED fix; a no-op fix means the diagnosis is wrong
- [An issue's premise may undercount defects](issue-premise-may-undercount-defects.md) — run the issue's own repro; there may be two causes
- [Size the effect from the right quantity](size-the-effect-from-the-right-quantity.md) — size from the RECORD that accrues, not bytes emitted
- [One-time cost vs per-request surcharge](one-time-cost-vs-per-request-surcharge.md) — report the BREAK-EVEN count, then find the row where it fails
- [Measured cause may invert the remedy](measured-cause-may-invert-the-remedy.md) — check the premise's countable claims first
- [Deferred work may be doable now](deferred-work-may-be-doable-now.md) — "wait for Phase N" is an estimate; probe the blocker before accepting it
- [Strictness-first failures are in the checker](strictness-first-fails-in-the-checker.md) — its first findings are its own parser bugs; never edit the subject
- [Two classifiers, one threshold, disagree](two-classifiers-one-threshold-disagree.md) — same constant, two comparisons, contradiction at the boundary
- [One tool, two answers for one file](one-tool-two-answers-for-one-file.md) — a pass hardcodes what its sibling configures
- [Dry-run against real data](dry-run-against-real-data.md) — diff the CHECKER's output before/after a corpus-mutating change
- [Half a function learned the new rule](half-a-function-learned-the-new-rule.md) — the sibling loop in the same function kept the old scope
- [Harden one knob, grep siblings](harden-one-knob-grep-every-sibling.md) — recurring class (#487/#489/#493): fix one site, sibling stays exposed
- [Sync-region boundary predicts stale arms](sync-region-boundary-predicts-stale-arms.md) — probe every unwatched sibling
- [Required param beats optional default](required-param-beats-optional-default.md) — require it; test the omitted AND wrong-value paths
- [Third instance means fix the shape](third-instance-means-fix-the-shape.md) — measure the class, re-key the structure, table-drive the test
- [Survey scoped to a glob misses a plugin](survey-scoped-to-a-glob-misses-a-plugin.md) — grep the defective LINE across all of plugins/
- [New routing label needs every consumer](new-routing-label-needs-every-consumer.md) — a row keyed on a label the classifier never emits routes nothing
- [Structural gate where fixtures don't scale](structural-gate-where-fixtures-dont-scale.md) — per-arm × per-site defects need a source-reading gate
- [Sync script clobbers a nested region](sync-script-clobbers-nested-region.md) — sync only after resolving the inner region
- [Redirect order leaks the diagnostic](redirect-order-leaks-the-diagnostic.md) — `>>"$f" 2>/dev/null` still prints; absorbed failure, unabsorbed noise
- [grep -q under pipefail inverts a match](grep-q-under-pipefail-inverts-a-match.md) — SIGPIPE turns a match into FAILURE past 64KB
- [Anchor binds to the grep -n prefix](anchor-binds-to-grep-n-prefix.md) — a `^` exclusion over `-n` output matches the LINE NUMBER
- [A combined label call partially applies](combined-label-call-partially-applies.md) — "failed" leaves NO label, not the old one
- [Background exit code is the wrapper's](background-task-exit-code-is-the-wrappers.md) — read the log's own verdict, not the wrapper's exit 0
- [Execute the workflow step, don't grep it](execute-the-workflow-step-dont-grep-it.md) — a `run:` block's regressions are re-orderings every grep survives
- [Scope-drift check before first commit](scope-drift-check-before-first-commit.md) — `git status` before staging, not `git diff` after
- [A fix reintroduces its own failure](fix-reintroduces-its-own-failure.md) — the snapshot/trap/rename it adds is where the loss reappears
- [Tolerating a failure still needs the order right](tolerating-a-failure-still-needs-the-order-right.md) — a partial op destroyed state before failing
- [Moving a check drops its freshness](moving-a-check-drops-its-freshness.md) — check in BOTH places
- [A backticked token becomes a category](backticked-token-becomes-a-category.md) — every `kebab-word` becomes a category; keep language names bare
- [End-marker indent over-grows the region](end-marker-indent-overgrows-the-region.md) — a moved END marker silently swallows what follows
- [Defeating a linter is not satisfying it](defeating-a-linter-is-not-satisfying-it.md) — use the gate's exemption marker, never a regex-dodging spelling
- [Detector must fail OPEN on its own failure](detector-must-fail-open-on-its-own-failure.md) — only readable outcomes may refuse; a guard that couldn't RUN learned nothing
- [An absent env scrub hides a PATH stub](env-scrub-absence-hides-a-path-stub.md) — unset BASH_ENV or a profile restores PATH; green in CI, red only locally
- [Untestable is a claim about your search](untestable-is-a-claim-about-your-search.md) — don't write it into the source; search harder
- [Proxy path returns 200, not JSON](proxy-path-returns-200-not-json.md) — check content-type, never the status alone
- [Measure a suppression before keeping it](measure-suppression-before-keeping-it.md) — neuter the predicate and diff the rows
- [A skip guard may outlive its dependency](skip-guard-may-outlive-its-dependency.md) — A/B the guard against its subject, not its text
- [An exemption is a runtime claim — measure it](exemption-is-a-runtime-claim-measure-it.md) — ask which ACTOR runs it; a ratchet needs a floor
- [Diff the render before and after](render-diff-before-and-after-an-extraction.md) — capture whole output, every mode
- [split-verify proves the split](split-verify-proves-the-split.md) — run it on every extraction, before the reviewer asks
- [An extracted region breaks its slicers](extracted-region-breaks-its-slicers.md) — a moved sed-sliced region yields an empty eval
- [Split entry point drops the reporter](split-entry-point-drops-the-reporter.md) — a rebuilt entry point loses `generate_report`
- [Reproduce outside the tool first](reproduce-outside-the-tool-first.md) — curl first; a constant duration is a timeout, not congestion
- [Local pass + CI hang = unbounded wait](local-pass-remote-hang-is-a-timeout-gap.md) — bound every probe; check the BODY, not the connect
- [Poll pattern matches its own process](poll-pattern-matches-its-own-process.md) — `pgrep -f` in a wait-loop matches the waiter itself
- [Slow under load is not wedged](slow-under-load-is-not-wedged.md) — check for an advancing child and real memory pressure first
- [Confirm PID ownership before killing](confirm-pid-ownership-before-killing.md) — never `pkill -f` a shared script name; a PID may be a peer golem's
- [A hanging push is the pre-push suite](push-hang-is-the-prepush-suite.md) — minutes of gates, plus a possible slot wait; push in the background, never --no-verify
- [Pre-push already runs the suite](prepush-hook-already-runs-the-suite.md) — run the targeted gate, not the suite; push in the background
- [Scratch file under memory fails the push](scratch-file-under-memory-fails-the-push.md) — rumdl lints `.claude/memory/`; keep scratch prose out, at a non-shared path
- [Adding a memory bumps the OKF baseline](adding-a-memory-bumps-the-okf-baseline.md) — only a MALFORMED memory raises a count; write the frontmatter right
- [Staged-tree checks need checkout-index](staged-tree-checks-need-checkout-index.md) — a pre-commit guard must check the INDEX (checkout-index), not the worktree
- [Exit code alone cannot pin a path property](exit-code-alone-cannot-pin-a-path-property.md) — assert the output consequence unique to that path, not just the status
- [Read the memory body, not just the index](read-the-memory-body-not-just-the-index.md) — the trigger and the exception live in the body
- [Explicit path still honors gitignore](explicit-path-still-honors-gitignore.md) — a DIRECTORY arg re-applies .gitignore; only a FILE is exempt
- [Expand before you scope a path](path-guard-must-expand-before-scoping.md) — expand `~` before scoping, or the guard fails open
- [BSD wc pads its count](bsd-wc-pads-its-count.md) — an interpolated count corrupts a regex or evidence string
- [Empty TSV column collapses under read](empty-tsv-column-collapses-under-read.md) — emit a `-` sentinel; assert the LAST field
- [Observer resolves its own cwd](observer-resolves-its-own-cwd-not-the-subjects.md) — a helper run ABOUT another actor derives paths from the SUBJECT arg
- [Derived key hides the gate it guards](derived-key-hides-the-gate-it-guards.md) — `ext` is of the PATH; the gate is about the NAME
- [Parity gate hides a shared defect](parity-gate-hides-shared-defect.md) — test the pattern against shapes NO fixture contains
- [Parity is blind to exit-code divergence](parity-blind-to-exit-code-divergence.md) — assert the exit code, not just stdout
- [A byte tool can't strip multi-byte](byte-tool-cannot-strip-multibyte.md) — `tr` can't strip U+202E; enumerate literal UTF-8, never `\xNN`
- [A config value is not a pattern](config-value-is-not-a-pattern.md) — try literal equality before fnmatch
- [Whole-repo diff is bounded by repo content](whole-repo-diff-bounded-by-repo-content.md) — 0 files of a shape = a silent gate
- [The correct copy is the one under test](the-correct-copy-is-the-one-under-test.md) — grep the test corpus by PATH for the copy under test
- [Pinned behavior may be a bug report](pinned-behavior-may-be-a-bug-report.md) — "recorded, not desirable" is a deferred defect; fix every runtime together
- [blocking==[] is not "nothing to fix"](blocking-empty-is-not-nothing-to-fix.md) — when the PR builds a GATE, the deferred defect is in the checker
- [One row per line must name every hit](one-row-per-line-must-name-every-hit.md) — assert the SECOND hit in the evidence
- [Verify-then-refetch is not verified](verify-then-refetch-is-not-verified.md) — re-resolving by name installs unaudited bytes; install the verified path
- [stop/C6-duplicate can hold a live defect](c6-duplicate-stop-can-hold-a-live-defect.md) — a stop verdict on a cycle that also blocked leaves the fix unreviewed

## This repo's conventions

- [Conform scope enum](conform-scope-enum.md) — scope = files changed, never `review`/`ci`
- [Release process](release-process.md) — cutting a repo-level vX.Y.Z release
- [Two-runtime model](two-runtime-model.md) — workflow.js is sandboxed; only Bash-tool subagents reach the host
- [Harness format is neither module nor script](harness-format-is-neither-module-nor-script.md) — workflow.js can never import; no bundler emits its format
- [Auto-mode blocks self-merge](auto-mode-blocks-self-merge.md) — `gh pr merge` on a self-authored PR is denied, even with a human go-ahead; retry once, then hand over
- [Verify before reporting an action blocked](verify-blocked-action-before-reporting-it-blocked.md) — the denial may be on the VERIFY step; the merge had already landed
- [Read access is not write access](read-access-is-not-write-access.md) — a 200 on `gh api` isn't write access; probe the real verb
- [Edits landed in main not worktree](edits-landed-in-main-not-worktree.md) — main-checkout abs paths from a worktree land in MAIN

## Conventions for this directory

One memory per file, named after the **lesson** — never after an issue number. If
the name needs an issue number to make sense, it is a session note, not a durable
memory: put the reusable sentence in a lesson-named file and let git history hold
the rest. When an issue closes, its memory either graduates to a lesson or goes.

Each entry appears in exactly one index. A sub-index that outgrows a screen splits
by topic; this root file stays selective — it is loaded every session, so an entry
earns its place here only by applying across tasks.

A memory whose content **time can falsify** — a version pin, a "latest" claim, an
open-issue status, a measured baseline — carries three optional **top-level**
frontmatter keys (OKF, see #631). Top-level, like `type:` and for the same
§4.1 reason: nested under `metadata:` they are tolerated but invisible (#991).

```yaml
status: stable          # draft | stable | deprecated
stale_after: 2026-10-31 # stale from the day AFTER this date
stale_check: "what specifically rots, and how to re-derive it"
```

`stale_check` matters more than the date: it names the sentence to re-verify, so
a stale memory gets that one line refreshed instead of being distrusted whole. Expiry
never reds a commit: the pre-commit/CI gate pins its date, and the weekly
`memory-staleness` workflow names memories expired **or expiring within 30 days**
(`bin/memory-staleness-report.sh` locally). A
durable lesson needs none of this — being old is not being wrong. Prefer writing
the fact so it cannot rot at all (say how to look the version up, don't paste it).
