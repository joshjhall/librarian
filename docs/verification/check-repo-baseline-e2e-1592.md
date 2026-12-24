# check-repo-baseline: real-repo runs (#1592)

Issue #1592 added rules for the shape of hook entries and CI jobs. Its last acceptance
criterion, no false rows on librarian and containers, is about real repos. This
records those runs. Both runtimes emitted identical bytes on both repos.

Run from each repo's root, with a one-line file list:

```bash
printf 'README.md\n' >/tmp/list
python3 <skill>/patterns.py /tmp/list
PATTERNS_FORCE_BASH=1 bash <skill>/patterns.sh /tmp/list
```

## librarian (base 7cdf82faec3d)

VERIFIED — live, 2026-12-24. Six rows, none from the new rules. All are
`missing-ci-check` MEDIUM on `.github/workflows/ci.yml`: gitleaks, dprint, taplo,
conform, actionlint, shfmt. They are the same six as in
`check-repo-baseline-e2e-1218.md`.

`tests/validate-repo-baseline-ci-hook-rules.sh` repeats this check on every run.

## containers (64d9399236ca)

VERIFIED — live, 2026-12-24. Twelve rows. One is the known `missing-ci-check` for
typos. The other eleven are new, and all MEDIUM:

| Category | File | Evidence |
| --- | --- | --- |
| `misguarded-hook-tool` | `lefthook.yml` | shfmt, dprint, taplo, shellcheck, rumdl, typos |
| `unpinned-ci-dependency` | `auto-patch.yml` | 4 actions |
| `unpinned-ci-dependency` | `build-base-images.yml` | 3 actions |
| `unpinned-ci-dependency` | `ci.yml` | 22 actions |
| `unpinned-ci-dependency` | `evidence-run.yml` | 8 actions |
| `unpinned-ci-dependency` | `issue-labeler.yml` | 1 action |
| `unpinned-ci-dependency` | `release-binaries.yml` | 3 actions |
| `unpinned-ci-dependency` | `security-scan.yml` | 1 action |
| `unpinned-ci-dependency` | `stale-status-labels.yml` | 1 action |
| `unpinned-ci-dependency` | `stale-triage-nudges.yml` | 1 action |
| `unpinned-ci-dependency` | `test-pr.yml` | 2 actions |

Checked by hand against the files, and true. The six tools have no `skip:` in
their `lefthook.yml` entries, while actionlint, gitleaks and conform there do. The
action counts match the `uses:` lines that end in a tag such as `@v4`.

## Predicted before the run

The plan on the issue named the expected rows first. Both repos matched it:

- librarian: no new rows. Its one guard on `node` is not a build toolchain there.
- containers: the two categories above, and no `incomplete-merge-gate` or
  `partial-secret-scan` row, because its gate job and full-history fallback are in
  place.

## Rerun after the review fixes (scanner 2b5a77745048)

VERIFIED — live, 2026-12-24. The review of PR #1745 changed the rules after the runs
above, so both repos were scanned again with the rules at that commit. Nothing
moved, and both runtimes emitted identical bytes:

- librarian: the same six rows, none from the new rules.
- containers, still at 64d9399236ca: the same twelve rows, with the same tools and
  action counts as in the table.
