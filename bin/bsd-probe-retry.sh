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
#   - attempt < BSD_RETRY_MAX_ATTEMPTS (default 2: ONE automatic retry, from
#     attempt 1 only). A persistent outage still ends red, and the Merge gate's
#     message names the manual retry. The default is deliberately one, not
#     more: the re-run is started with GITHUB_TOKEN, and whether its completion
#     fires workflow_run again is not established (GitHub suppresses most
#     GITHUB_TOKEN-caused events). With a bound of 2 the behavior is the same
#     either way: if the chain does fire for attempt 2, it stops here. Measure
#     before raising it (docs/verification/bsd-probe-cancel-tally-1431.md).
# Every other case prints why it did nothing and exits 0. A gh error exits
# non-zero: loud in the retry workflow, and never able to turn a gate green.
#
# Env: GH_REPO (or a git checkout) for gh's repo resolution;
#      BSD_JOB_NAME (default "BSD/macOS regex probe", the bsd-probe display name);
#      BSD_RETRY_MAX_ATTEMPTS (default 2).
set -euo pipefail

BSD_JOB_NAME="${BSD_JOB_NAME:-BSD/macOS regex probe}"
GATE_JOB_NAME="Merge gate"
max_attempts="${BSD_RETRY_MAX_ATTEMPTS:-2}"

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

# One row per job: conclusion<TAB>step count<TAB>name. The name is LAST because
# it contains spaces, and a missing conclusion gets a `none` sentinel so the
# tab-split never collapses an empty column.
rows="$(gh api "repos/{owner}/{repo}/actions/runs/${run_id}/attempts/${attempt}/jobs?per_page=100" \
    --jq '.jobs[] | "\(.conclusion // "none")\t\(.steps | length)\t\(.name)"')"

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
if [ "$attempt" -ge "$max_attempts" ]; then
    say "bsd-probe never got a runner on attempt $attempt, the last automatic one (max $max_attempts); leaving the run red. By hand: gh run rerun $run_id --failed"
    exit 0
fi

say "bsd-probe never got a runner on attempt $attempt (0 steps, only red job); re-running run $run_id's failed jobs"
gh run rerun "$run_id" --failed
