# check-repo-baseline — Output Contract

Reference companion for `SKILL.md`. Defines the output format and category
definitions for this skill.

## Contract Version

```yaml
version: "1.0"
compatible_with: "finding-schema.md >= 1.0"
```

## Categories

| Slug                    | Certainty Expectation                                       | Severity Range |
| ----------------------- | ----------------------------------------------------------- | -------------- |
| `missing-hook-config`   | HIGH; MEDIUM for a stage when lefthook extends other config | high, medium   |
| `missing-baseline-tool` | HIGH; MEDIUM when hooks or CI use config or scripts the scan could not read to the end | high, medium  |
| `missing-tool-config`   | HIGH                                                        | low            |
| `missing-ci-config`     | HIGH; MEDIUM for "no lint" or "no security stage" on the same condition for CI | high, medium |
| `missing-ci-check`      | MEDIUM (CI may reach the tool indirectly)                   | medium         |
| `missing-test-entry`    | HIGH when absent; MEDIUM when apparently not called         | high, medium   |
| `missing-baseline-docs` | HIGH when a file is absent; MEDIUM for missing commands     | low            |
| `untiered-tests`        | MEDIUM                                                      | low            |
| `unshared-test-selector` | MEDIUM (the selector may be reached indirectly)            | low            |
| `incomplete-test-selector` | MEDIUM (the fallback may be worded another way)          | medium         |
| `misguarded-hook-tool`  | MEDIUM (the tool may never be absent)                       | medium, low    |
| `unscoped-hook-command` | MEDIUM (the command may find the files itself)              | low            |
| `misplaced-hook-tool`   | HIGH; MEDIUM when the hook config could not be read to the end | medium      |
| `duplicated-tool-version` | MEDIUM (another check may keep the copies equal)          | low            |
| `unpinned-ci-dependency` | MEDIUM (the image may be built in the same run)            | medium         |
| `incomplete-merge-gate` | MEDIUM (branch protection may require every job)            | medium         |
| `partial-secret-scan`   | MEDIUM (another step may fetch the history)                 | high           |

The `file` column names the file to add or edit, so it may not exist yet. `line`
is always 1. Evidence ends with the spec section in brackets, relative to
`dev-core`'s `repo-baseline` skill directory.

## Language Support

| Language | Checked                                    |
| -------- | ------------------------------------------ |
| Shell    | shellcheck, shfmt, `.shellcheckrc`         |
| Python   | ruff, `ruff.toml`                          |
| Others   | core tools only; no baseline slice exists  |

Languages come from `git ls-files`, so submodules and untracked files do not
count, and neither do vendored directories or the baseline's own scaffold
scripts. A language with no slice is not reported as covered or as missing.

## Finding Fields

Each finding follows the parent `finding-schema.md` with these additions:

| Field       | Type   | Required | Description                                 |
| ----------- | ------ | -------- | ------------------------------------------- |
| `certainty` | object | yes      | Multi-signal certainty grading              |
| `pre_scan`  | bool   | yes      | `true` if initially detected by patterns.sh |
| `skill`     | string | yes      | Always `"check-repo-baseline"`              |

### Certainty Object

Same schema as `check-docs-staleness/contract.md`.

## ID Format

`check-repo-baseline-<NNN>` (zero-padded)

## Example Finding

```json
{
  "id": "check-repo-baseline-001",
  "category": "missing-hook-config",
  "severity": "high",
  "title": "No git hooks: lefthook.yml is missing",
  "description": "The repo has no hook configuration, so nothing checks a commit before it leaves the machine.",
  "file": "lefthook.yml",
  "line_start": 1,
  "line_end": 1,
  "evidence": "No lefthook.yml: add one with pre-commit, commit-msg and pre-push stages [core.md section 1]",
  "suggestion": "Render the scaffold with /dev-core:repo-baseline, or add lefthook.yml by hand.",
  "effort": "small",
  "tags": ["repo-baseline", "hooks"],
  "related_files": [],
  "certainty": {
    "level": "HIGH",
    "support": 1,
    "confidence": 0.95,
    "method": "deterministic"
  },
  "pre_scan": true,
  "skill": "check-repo-baseline"
}
```
