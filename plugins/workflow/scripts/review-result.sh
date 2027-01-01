#!/usr/bin/env bash
# review-result — save a review cycle's result to {dir}/attempt<k>.json (#1314).
#
# The review harness (ship-issue/workflow.js) runs in the Workflow sandbox,
# which has no filesystem, so it cannot write its own result. The recipes used
# to leave that write to the golem, and the auto-mode classifier blocks it: an
# agent was authoring its own review verdict. A clean cycle then had no file
# for the stop check to read, and an operator had to choose a way out.
#
# Claude Code itself records every finished run's return value, beside the
# transcript dir the Workflow tool prints:
#
#   <session>/subagents/workflows/<runId>/     the transcript dir
#   <session>/workflows/<runId>.json           the run record; `.result` is
#                                              what the harness returned
#
# This script copies `.result` from that record. NO option takes result content
# or a result path: the caller only names the run, so it cannot supply a verdict.
# The layout is Claude Code's, not a documented contract. If it moves, every
# save fails loud here; nothing falls back to another source.
#
# A record is refused unless it is a completed run of the bundled review harness
# whose result is a whole cycle result, stamped with this issue and this scratch
# dir's run nonce. The harness is recognised by its bytes (`.script` in the
# record), not its name: any script can call itself `next-issue-review` and
# return `clean: true`. Nor may it be an earlier attempt's run: the copy carries
# the run id as `saved_from`, a run already saved as another attempt is refused,
# and so is one started before {dir}/attempt<k>.head, which the caller writes
# just before it starts the harness and which must exist.
#
# It then runs review-engagement.sh on the copy, so an unengaged dimension is
# folded in before anything can read the file. A run that says dimensions ran but
# left no reviewer transcript is refused: nothing shows that a review happened.
#
# Residual: the store is found through CLAUDE_CONFIG_DIR or HOME, and its files
# belong to the user, so a caller set on forging a record still can. This removes
# the need to write a verdict by hand; it is not a sandbox against the caller.
# Nor are the args the harness ran with checked: the caller chooses `reviewRoute`,
# `diff` and the delta args, so it can still narrow what was reviewed.
#
# On ANY failure after the arguments parse, no attempt<k>.json is left, not even
# one from an earlier save: a file that survived a failed save would read as this
# attempt's result. The file appears by rename, so it is never partial.
#
# Usage:
#   review-result.sh save --issue N --attempt K --transcript-dir DIR
#
# Output (stdout):
#   result=<dir>/attempt<k>.json
#   cycle=<n>                          the harness's own cycle stamp
#   clean=true|false                   after the engagement fold
#   measured= / dimensions= / unengaged=   from review-engagement.sh
#
# Exit codes: 0 = saved; 1 = not saved, so this cycle has no result and must be
# rerun; 2 = usage error or no usable scratch dir (nothing was touched).
#
# Runtime: bash + jq, bash-3.2 clean, BSD clean, coreutils via `command`.

set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
USAGE="Usage: review-result.sh save --issue N --attempt K --transcript-dir DIR"

die() {
    command printf 'review-result: %s\n%s\n' "$1" "$USAGE" >&2
    exit 2
}

# not_saved <reason> — this cycle has no result. The caller's only way on is
# another run of the harness, so the message names that and nothing else.
not_saved() {
    command printf 'review-result: result not saved: %s\nThis cycle has no result: rerun the cycle.\n' "$1" >&2
    exit 1
}

[ "${1:-}" = "save" ] || die "expected the subcommand 'save', got '${1:-}'"
shift
issue=""
attempt=""
transcripts=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --issue | --attempt | --transcript-dir)
            [ "$#" -ge 2 ] || die "$1 requires a value"
            case "$1" in
                --issue) issue="$2" ;;
                --attempt) attempt="$2" ;;
                --transcript-dir) transcripts="$2" ;;
            esac
            shift 2
            ;;
        *) die "unknown argument: $1" ;;
    esac
done
# The same spelling `review-scratch.sh evidence` accepts for an attempt number.
case "$attempt" in
    '' | *[!0-9]* | 0* | ???????*) die "--attempt must be a number (no leading zero), got '$attempt'" ;;
esac
[ -n "$transcripts" ] || die "--transcript-dir is required: the 'Transcript dir' the Workflow tool printed"

# Validates --issue, refuses a foreign scratch dir, and owns its location.
scratch="$("$SCRIPT_DIR/review-scratch.sh" path --issue "$issue")" ||
    die "no scratch dir for this run (reason above)"
dir=""
run=""
while IFS='=' read -r k v; do
    case "$k" in
        dir) dir="$v" ;;
        run) run="$v" ;;
    esac
done <<EOF
$scratch
EOF
[ -n "$dir" ] && [ -n "$run" ] || die "review-scratch.sh printed no dir= or run="

out="$dir/attempt$attempt.json"
command rm -f -- "$out" || not_saved "cannot replace '$out'"

command -v jq >/dev/null 2>&1 || not_saved "jq is required but was not found on PATH"

# Only Claude Code's own session store counts as a source.
store_path="${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}/projects"
store="$(cd "$store_path" 2>/dev/null && command pwd -P)" || not_saved "no Claude Code session store at '$store_path'"
real="$(cd "$transcripts" 2>/dev/null && command pwd -P)" || not_saved "cannot enter the transcript dir '$transcripts'"
# Exactly <store>/<project>/<session>/subagents/workflows/<runId>. A `*` in a case
# pattern matches slashes, so the path is rebuilt from its segments and compared.
IFS=/ read -r project session_id sub kind run_id extra <<EOF
${real#"$store"/}
EOF
if [ -z "$run_id" ] || [ -n "$extra" ] || [ "$sub/$kind" != "subagents/workflows" ] ||
    [ "$real" != "$store/$project/$session_id/subagents/workflows/$run_id" ]; then
    not_saved "'$real' is not a Workflow transcript dir under '$store'"
fi
record="$store/$project/$session_id/workflows/$run_id.json"
[ -f "$record" ] && [ ! -L "$record" ] && [ -r "$record" ] || not_saved "Claude Code has no record of run $run_id at '$record' (stopped, or still running?)"

# One line, `ok` or the reason. `.result` is absent on a stopped or crashed run.
why="$(command jq -r --arg id "$run_id" --argjson issue "$issue" --arg run "$run" '
    if type != "object" or .runId != $id then "the record is not for run \($id)"
    elif .workflowName != "next-issue-review" then "run \($id) is workflow \(.workflowName | tojson), not the review harness"
    elif .status != "completed" then "run \($id) has status \(.status | tojson), not completed"
    elif (.result | type) != "object" then "run \($id) returned no result object"
    else .result
        | if ((.blocking | type) != "array") or ((.deferrable | type) != "array")
              or ((.clean | type) != "boolean") or ((.budget_exhausted | type) != "boolean")
              or ((.cycle | type) != "number")
          then "run \($id) returned something other than a review cycle result"
          elif .issue != $issue then "run \($id) reviewed issue \(.issue | tojson), not \($issue)"
          elif .run != $run then "run \($id) carries run stamp \(.run | tojson), not \($run)"
          else "ok" end
    end' "$record" 2>/dev/null)" || why="'$record' is not valid JSON"
# jq prints nothing for an empty file and exits 0.
[ -n "$why" ] || why="'$record' is empty"
[ "$why" = "ok" ] || not_saved "$why"

harness="$SCRIPT_DIR/../skills/ship-issue/workflow.js"
[ -r "$harness" ] || not_saved "cannot read the bundled harness '$harness' to compare with the run"
hint=""
[ -z "${LIBRARIAN_HARNESS_SHIP_ISSUE:-}" ] ||
    hint=" (LIBRARIAN_HARNESS_SHIP_ISSUE is set, and a harness it substitutes cannot be saved: unset it first)"
command jq -j '.script // ""' "$record" | command cmp -s - "$harness" ||
    not_saved "run $run_id did not run the bundled review harness '$harness'$hint"

head_file="$dir/attempt$attempt.head"
[ -f "$head_file" ] ||
    not_saved "'$head_file' is missing: write it just before starting the harness, so an earlier run cannot pass as this attempt's"
# Compare the START: an abandoned run can finish after the next attempt begins.
# GNU stat first: BSD stat rejects -c, but GNU reads -f as "file system".
head_epoch="$(command stat -c %Y "$head_file" 2>/dev/null || command stat -f %m "$head_file" 2>/dev/null)" ||
    not_saved "cannot read the modification time of '$head_file'"
started="$(command jq -r '.startTime | if type == "number" then . / 1000 | floor else "" end' "$record")" || started=""
[ -n "$started" ] || not_saved "the record of run $run_id has no start time, so it cannot be tied to attempt $attempt"
if [ "$started" -lt "$head_epoch" ]; then
    not_saved "run $run_id started before attempt $attempt did, so it is an earlier attempt's"
fi

for other in "$dir"/attempt*.json; do
    [ -r "$other" ] || continue
    [ "$(command jq -r '.saved_from? // ""' "$other" 2>/dev/null || true)" != "$run_id" ] ||
        not_saved "run $run_id is already saved as '$other', so it is another attempt's"
done

tmp="$(command mktemp "$dir/.result.XXXXXX")" || not_saved "cannot write to '$dir'"
# shellcheck disable=SC2064  # expand the path now, at trap-set time
trap "command rm -f -- '$tmp'" EXIT
command jq --arg id "$run_id" '.result + {saved_from: $id}' "$record" >"$tmp" || not_saved "could not copy the result into '$dir'"
measured="$("$SCRIPT_DIR/review-engagement.sh" "$real" "$tmp")" ||
    not_saved "the engagement measurement failed (reason above)"
# A narrowed cycle may select no dimension at all; that run has no reviewers to find.
case "$measured" in
    measured=true*) ;;
    *)
        [ "$(command jq -r '.token_report.dimensions_run? // "unknown"' "$tmp")" = "0" ] ||
            not_saved "run $run_id reports review dimensions but '$real' holds no reviewer transcript"
        ;;
esac
summary="$(command jq -r '"cycle=\(.cycle)\nclean=\(.clean)"' "$tmp")" || not_saved "the saved copy is unreadable"
command mv -f -- "$tmp" "$out" || not_saved "could not move the result to '$out'"

command printf 'result=%s\n%s\n%s\n' "$out" "$summary" "$measured"
