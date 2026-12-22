# check-repo-baseline: real-repo runs (#1218)

Two of the issue's acceptance criteria are about real repos, which the fixture
suite (`tests/validate-repo-baseline-detectors.sh`) cannot cover. This records
those runs. Both runtimes emitted identical bytes on both repos.

Run from each repo's root, with a one-line file list:

```bash
printf 'README.md\n' >/tmp/list
python3 <skill>/patterns.py /tmp/list
PATTERNS_FORCE_BASH=1 bash <skill>/patterns.sh /tmp/list
```

## librarian (base e05367925228)

VERIFIED — live, 2026-12-22. Six rows, all `missing-ci-check` MEDIUM on
`.github/workflows/ci.yml`: gitleaks, dprint, taplo, conform, actionlint, shfmt.

This is the answer predicted before the run. `core.md` section 9 lists seven
tools that run in the hooks only, and #1289 has since added rumdl to CI. Those
gaps are real and tracked in #1226. No tool the repo has is reported missing.

## containers (95633b976e42)

VERIFIED — live, 2026-12-22. One row: `missing-ci-check` MEDIUM, typos.

Checked by hand and true. typos is only in the `pre-push` section of
`lefthook.yml`, and CI runs `lefthook run pre-commit`. The other linters are
found through that call, conform and gitleaks through their own CI steps. This
repo has no Python slice, so ruff is not asked for.

## What the first run got wrong

The first version was silent on dprint and taplo in librarian, and on typos in
containers. Both runtimes agreed, so parity did not show it; the prediction did.

- A librarian script's text mentions `just lint`, and the scan followed it as if
  it were a call. A recipe reference must now be in command position.
- containers' `bin/check-versions.sh` holds tool names as data. Text reached by
  expansion must now invoke the tool, not name it.

The `ci-check-data-only` fixture pins both.

## Re-run after review

VERIFIED — live, 2026-12-22, after three review cycles changed the matching.
Both repos give the same rows as above, from both runtimes. One draft fix did
lose librarian's dprint and taplo rows: it read a quoted `"just lint"` in a
script as a call. This run caught it, no fixture did, and `ci-check-data-only`
now holds that case.

## Known silence

The rendered scaffold installs conform in CI but never runs it there. An install
line counts as a run, so the scan does not report that.
