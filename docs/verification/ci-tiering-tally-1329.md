# CI tiering — activation runbook and CI-minute tally (#1329)

**Status: OPEN.** The PR that ships tiering leaves it **off**. Every gate keys
on the repository variable `CI_TIERING`, and an unset variable keeps today's
behaviour: every run is full. This file holds three things that cannot finish
in the PR's own session:

1. the ordered **activation runbook**,
2. the **DEFERRED** live checks that only a real, activated PR can exercise, and
3. the **before/after CI-minute tally** the issue's last AC asks for (three or
   more real PRs on each side).

Close it with a verdict once the "after" rows are in. Per CLAUDE.md §
`docs/verification/`, this is the running-tally shape.

## Activation runbook

Order matters. Each step assumes the one before it landed. Steps 2 and 7 change
what can merge, so the operator approves them.

1. **Merge the tiering PR.** Its body says `Contributes to #1329`, not `Closes`,
   because this tally is still open.

2. **Rulesets** (operator-approved), on `main`:
   - **R1, required status check.** `required_status_checks` with context
     `Merge gate`, `integration_id` 15368 (GitHub Actions), and no bypass
     actors. Without R1 the red gate on a narrowed head is only advisory.
   - **R2, code-owner review.** A `pull_request` rule with
     `require_code_owner_review: true`. The admin bypass is in `pull_request`
     mode, so an admin still opens a PR. `.github/CODEOWNERS` covers the
     tool-pin files (`tools.versions`, `tools.sha256`).

   Read both back. Do not trust the create call's response:

   ```bash
   gh api repos/joshjhall/librarian/rules/branches/main
   ```

3. **Release.** Cut it as usual (`just release-minor`). The merge step reaches
   `ci-full-run.sh` only through the installed `workflow` plugin.

4. **Install the release** on every host that runs golems
   (`claude plugin update workflow@librarian`).

5. **Create the label**: `gh label create ci::full-tests`.

6. **Commit `.claude/ci-tiering.yml`**:

   ```yaml
   full_run_workflow: ci.yml
   merge_gate_check: Merge gate
   ```

   This file is the opt-in that the merge step (`merge-step.md` § *Full run
   first*) and the review-cycle waits (`ci-wait.sh --ignore-check`) read. If it
   landed before step 7, every merge would dispatch a duplicate full run of a
   head whose own run was already full. That run is harmless but wasted.

7. **Set the variable**: `gh variable set CI_TIERING --body on`.

**Rollback:** `gh variable delete CI_TIERING`. Every run goes full again on the
next push. The config file and the rulesets can stay, because a full run passes
the gate.

## DEFERRED live checks

None of these can run before activation. Record each one as `VERIFIED — live`,
with the run URL, when it is exercised.

| # | Check | Covers AC |
| --- | --- | --- |
| D1 | A PR push touching one plugin script runs narrowed. Each leg's job summary says `NARROWED` and lists its skipped stages. | 1 |
| D2 | On that narrowed head, `Merge gate` is red. With R1 active, a human `gh pr merge` is refused. | 2 |
| D3 | The ruleset reads the **latest** `Merge gate` run on a SHA. After `ci-full-run.sh` passes, the same head merges, even though the narrowed (red) run of the same name still exists. | 2, 3 |
| D4 | A `workflow_dispatch` from `ci-full-label.yml` (`GITHUB_TOKEN`) starts a `ci.yml` run. GitHub suppresses most events that `GITHUB_TOKEN` triggers, but it exempts `workflow_dispatch`. Confirm that live. | 4 |
| D5 | A golem merge on an activated repo runs `ci-full-run.sh` with `source=dispatched`, waits for that run ID, and merges on `head=`. | 3 |

If D3 fails, so that a red narrowed run blocks the merge even after a green full
run, the design needs one more step. The full run must then be the only run
that writes the `Merge gate` check on that head. Reopen #1329 rather than
weakening R1.

## Measurement recipe

The cost of one PR is the summed duration of every job in every `ci.yml` run
the PR triggered. That figure is runner-minutes, not wall clock:

```bash
gh run list --workflow ci.yml --branch <head-branch> --json databaseId \
  -q '.[].databaseId'
# for each ID:
gh api repos/joshjhall/librarian/actions/runs/<ID>/jobs \
  -q '[.jobs[] | ((.completed_at|fromdate) - (.started_at|fromdate))] | add / 60'
```

After activation, include the merge step's dispatched full run. That run is the
cost tiering adds back, and leaving it out would flatter the result.

## Before (tiering off)

Measured 2026-12-07. One `ci.yml` run per PR, except #1343:

| PR | runs | runner-min |
| --- | ---: | ---: |
| #1359 | 1 | 29 |
| #1354 | 1 | 32 |
| #1353 | 1 | 32 |
| #1352 | 1 | 33 |
| #1350 | 1 | 32 |
| #1346 | 1 | 35 |
| #1343 | 3 | 99 (33/run) |

**About 32–33 runner-minutes per full run.** The PR's cost scales linearly with
its push count, which is the cost the issue targets. The sample is mostly
single-push PRs, so it understates the review-cycle PRs (3–8 pushes) where
tiering pays off.

## After (tiering on)

_Empty until activation._ Add at least three PRs, and prefer multi-push PRs so
the comparison reaches the case the issue is about:

| PR | narrowed runs | runner-min (narrowed) | full run | total |
| --- | ---: | ---: | ---: | ---: |
