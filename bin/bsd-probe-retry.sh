#!/usr/bin/env bash
# bsd-probe-retry.sh <run_id> <attempt> — re-run a CI run whose ONLY red is a
# bsd-probe that never got a macOS runner (#1431).
#
# Called by .github/workflows/bsd-probe-retry.yml when a CI run completes with a
# failure. The macOS queue drops a job that waits too long: every case measured
# ended `cancelled` exactly 15m02s after creation, with 0 steps and no runner.
# That reds merge-gate exactly like a real BSD failure, which is
# what it must keep doing (#947). This script only removes the manual
# `gh run rerun --failed` the operator would otherwise type.
#
# It re-runs only when ALL of these hold for the given attempt:
#   - the bsd-probe job concluded `cancelled` with ZERO steps (never started;
#     a cancellation after a step ran is not infrastructure, and a `failure` is
#     a real BSD result: neither is retried);
#   - no other job except the Merge gate is red (when something else failed, a
#     re-run cannot make the run green, so it would only burn a queue slot);
#   - fewer than BSD_RETRY_MAX_ATTEMPTS of the run's attempts, this one included,
#     lost the job that way (default 3: two automatic retries). A persistent
#     outage still ends red, and the Merge gate's message names the manual retry.
#     The count is of LOST attempts, not the attempt number: the full run before a
#     merge is usually attempt 2 of a run whose attempt 1 got its runner (#1851).
#     Retries chain because a GITHUB_TOKEN re-run does fire workflow_run when it
#     completes (docs/verification/bsd-probe-cancel-tally-1431.md). Re-running one
#     other job by hand copies the lost job into the new attempt, where it counts
#     again: that run only ends red sooner;
#   - no newer CI run of the same branch has another head SHA (#1441). A retry of
#     a superseded commit only burns a macOS queue slot. A `push` run is exempt:
#     every commit on main keeps its own result. This check saves cost and guards
#     nothing, so when it cannot be read the retry goes ahead.
# Every other case prints why it did nothing and exits 0. Any other gh error exits
# non-zero: loud in the retry workflow, and never able to turn a gate green.
# ci-full-run.sh's retry_pending predicts these rules, except the superseded one;
# tests/validate-ci-retry-parity.sh holds the two together.
#
# Env: GH_REPO (or a git checkout) for gh's repo resolution;
#      BSD_JOB_NAME (default "BSD/macOS regex probe", the bsd-probe display name);
#      BSD_RETRY_MAX_ATTEMPTS (default 3).
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

BSD_JOB_NAME="${BSD_JOB_NAME:-BSD/macOS regex probe}"
GATE_JOB_NAME="Merge gate"
max_attempts="${BSD_RETRY_MAX_ATTEMPTS:-3}"

say() { command printf 'bsd-probe-retry: %s\n' "$*"; }

if [ $# -ne 2 ]; then
    command printf 'usage: %s <run_id> <attempt>\n' "${0##*/}" >&2
    exit 2
fi
run_id="$1"
attempt="$2"
case "$run_id$attempt$max_attempts" in
    *[!0-9]*)
        command printf 'bsd-probe-retry: run_id, attempt and BSD_RETRY_MAX_ATTEMPTS must be integers (got %s, %s, %s)\n' \
            "$run_id" "$attempt" "$max_attempts" >&2
        exit 2
        ;;
esac
if [ -z "$run_id" ] || [ -z "$attempt" ] || [ -z "$max_attempts" ]; then
    command printf 'bsd-probe-retry: run_id, attempt and BSD_RETRY_MAX_ATTEMPTS must be non-empty\n' >&2
    exit 2
fi

# job_rows <attempt> — one row per job: conclusion<TAB>step count<TAB>name. The
# name is LAST because it contains spaces, and a missing conclusion gets a `none`
# sentinel so the tab-split never collapses an empty column.
job_rows() {
    gh api "repos/{owner}/{repo}/actions/runs/${run_id}/attempts/$1/jobs?per_page=100" \
        --jq '.jobs[] | "\(.conclusion // "none")\t\(.steps | length)\t\(.name)"'
}

# newer_head — print the head SHA of the newest CI run on this run's branch when it
# is not this run's own. Prints nothing when it is, for a `push` run, or when either
# read fails. Only runs from the same repository count: a fork can use the same
# branch name.
newer_head() {
    local wf event branch sha repo row_sha row_repo
    read -r wf event branch sha repo <<<"$(gh api "repos/{owner}/{repo}/actions/runs/${run_id}" \
        --jq '"\(.workflow_id) \(.event) \(.head_branch) \(.head_sha) \(.head_repository.full_name)"')" || true
    [ -n "${repo:-}" ] && [ "$event" != push ] || return 0
    while read -r row_sha row_repo; do
        [ "$row_repo" = "$repo" ] || continue
        [ "$row_sha" = "$sha" ] || command printf '%s\n' "$row_sha"
        return 0
    done <<<"$(gh api -X GET "repos/{owner}/{repo}/actions/workflows/${wf}/runs" \
        -f branch="$branch" -F per_page=30 \
        --jq '.workflow_runs[] | "\(.head_sha) \(.head_repository.full_name)"')"
}

rows="$(job_rows "$attempt")"

bsd_concl=""
bsd_steps=""
others=""
while IFS="$(command printf '\t')" read -r concl steps name; do
    [ -n "${name:-}" ] || continue
    if [ "$name" = "$BSD_JOB_NAME" ]; then
        bsd_concl="$concl"
        bsd_steps="$steps"
    elif [ "$name" != "$GATE_JOB_NAME" ]; then
        case "$concl" in
            success | skipped) ;;
            *) others="${others:+$others, }$name ($concl)" ;;
        esac
    fi
done <<EOF
$rows
EOF

if [ -z "$bsd_concl" ]; then
    say "no '$BSD_JOB_NAME' job in run $run_id attempt $attempt; nothing to do"
    exit 0
fi
if [ "$bsd_concl" != "cancelled" ]; then
    say "bsd-probe concluded '$bsd_concl', not cancelled; a real result is never retried"
    exit 0
fi
if [ "$bsd_steps" != "0" ]; then
    say "bsd-probe was cancelled after $bsd_steps step(s) ran; not the no-runner shape, not retried"
    exit 0
fi
if [ -n "$others" ]; then
    say "bsd-probe never got a runner, but other jobs are red too ($others); a re-run cannot make this run green, not retried"
    exit 0
fi

# This attempt is lost; add the earlier ones that were.
lost=1
prev=$((attempt - 1))
while [ "$prev" -ge 1 ] && [ "$lost" -lt "$max_attempts" ]; do
    rows="$(job_rows "$prev")"
    while IFS="$(command printf '\t')" read -r concl steps name; do
        [ "${name:-}" = "$BSD_JOB_NAME" ] || continue
        [ "$concl" != "cancelled" ] || [ "$steps" != "0" ] || lost=$((lost + 1))
    done <<<"$rows"
    prev=$((prev - 1))
done
if [ "$lost" -ge "$max_attempts" ]; then
    say "bsd-probe never got a runner on attempt $attempt, and $lost attempt(s) of this run were lost that way (max $max_attempts); leaving the run red. By hand: gh run rerun $run_id --failed"
    exit 0
fi
newer="$(newer_head)"
if [ -n "$newer" ]; then
    say "bsd-probe never got a runner on attempt $attempt, but run $run_id is superseded: its branch's latest CI run is for $newer; not retried"
    exit 0
fi

say "bsd-probe never got a runner on attempt $attempt (0 steps, only red job; $lost of max $max_attempts lost); re-running run $run_id's failed jobs"
gh run rerun "$run_id" --failed
