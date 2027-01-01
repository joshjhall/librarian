#!/usr/bin/env bash
# ci-full-run — make sure ONE commit has a passed FULL CI run, as the
# merge-queue step (#1329).
#
# A repo that tiers its CI runs a narrowed selection on each PR push and proves
# the PR with the full matrix once, before it merges. Its required Merge gate is
# red on any run that was not full, so a narrowed-only head cannot merge. This
# script is how the ship merge step gets the full run for the head it is about
# to merge: after the rebase, before `arm` and before the pinned
# `gh pr merge --match-head-commit`.
#
# Usage:
#   ci-full-run.sh <pr> --head SHA (--base REF | --workflow FILE)
#                  [--repo OWNER/NAME] [--interval S] [--timeout-min M]
#                  [--rerun-wait S] [--retry-wait S] [--head-wait S]
#
#   --base      the PR's base ref, e.g. origin/main. The workflow is then
#               full_run_workflow in the base's CI-tiering settings, or ci.yml
#               when they do not set it. They are the [ci_tiering] table of
#               librarian.toml, or the deprecated .claude/ci-tiering.yml
#               (ci-tiering.sh). The PR's own copy is never read:
#               it could name a workflow that always passes (#1618). A base
#               without them is exit 3: the PR adds them, so a human must
#               confirm the workflow and it is passed with --workflow.
#   --workflow  name the workflow file instead. One of the two is required: a
#               silent ci.yml could report a pass of some other workflow than
#               the one the repo configured as its full run.
#
# AN AUTOMATIC RETRY OF A JOB THAT NEVER GOT A RUNNER (#1440). A repo may re-run a
# failed run by itself when its only red is one job that never got a runner. That
# is a new attempt of the same run, so a fail reported before it registers is
# reported too early. The repo declares it in the base's CI-tiering settings:
#   auto_retry_job           the job's display name
#   auto_retry_max_attempts  the retry fires while fewer than this many of the run's
#                            attempts, the failed one included, lost the job that
#                            way. The attempt number does not matter (#1851).
#   merge_gate_check         required with them: the one other job that may be red
# A failed attempt of that exact shape gets --retry-wait seconds (default 300) for
# the next attempt to appear, which is then waited on. Every other failure is
# reported at once. --timeout-min bounds the window too: reached first, it is exit
# 9, not a fail, and a re-invocation starts a new window, so keep it the longer of
# the two. Without the keys, or with --workflow (which reads no config), no failure
# waits.
#
# THE FULL RUN IS A RE-RUN OF THE PR'S OWN pull_request RUN (#1456). The
# required-check ruleset reads the Merge gate of the PR's pull_request check
# suite. A workflow_dispatch run's Merge gate does not satisfy it: measured on
# PR #1454, a newer green dispatched gate sat beside the older red narrowed one,
# both suites linked to the PR, and the merge was refused even with --admin. So
# this script re-runs ALL jobs of that pull_request run. The workflow treats any
# attempt after the first as full (ci.yml's select step), and the re-run's
# Merge gate replaces the narrowed one inside the same suite.
#
# A PR THAT CONFLICTS WITH ITS BASE gets no pull_request run and cannot merge
# (#1642), so a full run of it proves nothing. pr-conflict.sh is asked right
# after the pin, and again on every poll while a run is in flight, since the base
# can move under it. A conflict confirmed by two reads is exit 5.
#
# What it does, in order:
#   1. Pin: the PR's head must BE --head. Otherwise it reports result=head-moved,
#      because a full run of any other commit proves nothing about this merge.
#      GitHub can show the old head for a few seconds after a push (#1901), so
#      another head is read again for up to --head-wait seconds (default 30). Only
#      here: a head that moves later is reported at once.
#   2. Find the LATEST pull_request run of the workflow on that SHA. GitHub can
#      take a minute to create it after a push (#1626), so poll for it, bounded by
#      --rerun-wait. Still none is exit 6: nothing was checked.
#   3. Reuse: that run concluded success, so the head already has its full run
#      (the gate passes only on full). A green run of any OTHER event is never
#      reused: the ruleset ignores it (the #1454 shape).
#   4. Join: that run is still in flight (a retried merge step, the
#      ci::full-tests label, a review-cycle push): wait on it, never start a
#      second one. If it then fails on attempt 1, fall through to 5.
#      A NARROWED attempt can only end red, so it is not waited out (#1860): once
#      its leg names show the mode, it is cancelled, given up to --rerun-wait to
#      complete, and re-run by 5. A leg that had already failed is not lost, since
#      the full run repeats every narrowed stage. A full attempt is never cancelled,
#      nor one whose mode is not readable yet. A cancel that is refused or slow only
#      means waiting as before. If the auto_retry_job had no runner yet when it was
#      cancelled, that attempt counts as lost toward auto_retry_max_attempts.
#   5. Re-run: it failed, so read its MODE from the leg job names (run_mode).
#      Narrowed: `gh run rerun` it, all jobs, and wait until its attempt number
#      moves past the old one, bounded by --rerun-wait. Full: a real failure,
#      exit 1 with no re-run (after the retry window above). Unknown: one re-run
#      on attempt 1, else exit 1. If someone else re-ran it first, join their
#      attempt. Theirs may be narrowed too: the auto-retry re-runs only the failed
#      jobs, which keeps attempt 1's selection. So if it fails, read its mode and
#      re-run a narrowed one, rather than report a full run that never happened.
#   6. Wait on that run ID until it completes, bounded by --timeout-min. A failure
#      here gets the same retry window.
#
# Why wait on a run ID, not on the PR's checks: how the forge's check rollup
# orders same-named checks is exactly what #1456 found unreliable, so the wait
# reads the one run it is about.
#
# Stdout: key=value lines, read bare (worktree-safe-recipes.md Pattern 1):
#   result    pass | fail | timeout | head-moved | conflict | no-run
#   source    reused | joined | rerun | existing (a full run that had already failed)
#   run_id    the run the verdict is for (absent when no run was read yet)
#   head      the SHA the verdict covers. Merge on THIS.
#   elapsed_s seconds spent waiting
#
# Exit codes, one next action each:
#   0  the full run passed       -> arm / the pinned merge with head=
#   1  the full run failed       -> ci-monitor-protocol.md triage, lock released
#   2  usage error
#   3  gh failed or answered nonsense, the re-run never registered, or --base is
#      not in this clone or has no CI-tiering settings, or a librarian.toml is
#      unusable. Fail loud, NEVER read as a pass.
#   4  head moved                -> re-run ci-wait.sh --expect-head on the new head
#   5  the PR conflicts with its base -> rebase, push, ci-wait.sh on the new head
#   6  no pull_request run registered on the head within --rerun-wait -> re-invoke
#      once, then report it. NEVER read as a pass.
#   9  still running, or still waiting for an automatic retry, at --timeout-min
#      -> re-invoke (it joins the same run)
#
# Do not pipe this script: `| tail` replaces every exit code above with its own 0.
# Redirect to a file, or read result=, which every verdict prints (#1626).
#
# Env: LIBRARIAN_CI_FULL_RUN_POLL_TIMEOUT, the seconds one gh call may take
# (default 60), or ci_wait.full_run_poll_timeout in librarian.toml.
#
# Runtime: bash-3.2 clean, no GNU-only flags. `gh`, `date` and `sleep` are
# called by name so a test can stub them on PATH.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./bounded-run.sh
. "$SCRIPT_DIR/bounded-run.sh"
# shellcheck source=./pr-conflict.sh
. "$SCRIPT_DIR/pr-conflict.sh"
# For yaml_scalar, the parser ci-wait.sh reads its own config with.
# shellcheck source=./ci-wait-platform.sh
. "$SCRIPT_DIR/ci-wait-platform.sh"
# shellcheck source=./librarian-config-env.sh
. "$SCRIPT_DIR/librarian-config-env.sh" || exit 3

POLL_TIMEOUT_SECS="${LIBRARIAN_CI_FULL_RUN_POLL_TIMEOUT:-60}"
USAGE="Usage: ci-full-run.sh <pr> --head SHA (--base REF | --workflow FILE) [--repo OWNER/NAME]
                     [--interval S] [--timeout-min M] [--rerun-wait S] [--retry-wait S]
                     [--head-wait S]"

die_usage() {
    command printf 'ci-full-run: %s\n%s\n' "$1" "$USAGE" >&2
    exit 2
}
die_gh() {
    command printf 'ci-full-run: %s\n' "$1" >&2
    exit 3
}
is_nonneg_int() {
    case "$1" in
        '' | *[!0-9]*) return 1 ;;
    esac
    return 0
}
is_sha() {
    case "$1" in
        '' | *[!0-9a-f]*) return 1 ;;
    esac
    [ "${#1}" -eq 40 ]
}

pr=""
head=""
workflow=""
workflow_set=false
base=""
repo=""
interval=30
timeout_min=45
rerun_wait=120
retry_wait=300
head_wait=30
retry_job=""
retry_max=0
gate_job=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --head | --base | --workflow | --repo | --interval | --timeout-min | --rerun-wait | --retry-wait | --head-wait)
            [ "$#" -ge 2 ] || die_usage "$1 needs a value"
            case "$1" in
                --head) head="$2" ;;
                --base)
                    # An empty value is a failed substitution, never an omitted flag.
                    [ -n "$2" ] || die_usage "--base is empty"
                    base="$2"
                    ;;
                --workflow)
                    workflow="$2"
                    workflow_set=true
                    ;;
                --repo) repo="$2" ;;
                --interval) interval="$2" ;;
                --timeout-min) timeout_min="$2" ;;
                --rerun-wait) rerun_wait="$2" ;;
                --retry-wait) retry_wait="$2" ;;
                --head-wait) head_wait="$2" ;;
            esac
            shift 2
            ;;
        -h | --help)
            command printf '%s\n' "$USAGE"
            exit 0
            ;;
        -*) die_usage "unknown flag '$1'" ;;
        *)
            [ -z "$pr" ] || die_usage "unexpected argument '$1'"
            pr="$1"
            shift
            ;;
    esac
done
[ -n "$pr" ] || die_usage "needs a PR number"
is_nonneg_int "$pr" || die_usage "PR must be a number, got '$pr'"
# An empty --head is a failed substitution, never an opt-out of the pin.
is_sha "$head" || die_usage "--head must be a full 40-char lowercase hex SHA, got '$head'"
[ "$workflow_set" = false ] || [ -n "$workflow" ] || die_usage "--workflow is empty"
[ "$workflow_set" = false ] || [ -z "$base" ] || die_usage "--base and --workflow both name the workflow; pass one"
[ "$workflow_set" = true ] || [ -n "$base" ] ||
    die_usage "pass --base (the PR's base ref) or --workflow, or the configured full run could be missed"
case "$base" in
    -*) die_usage "--base must be a base ref, got '$base'" ;;
esac

# base_config — print the base's CI-tiering settings. Only the base's: the head and a
# golem's checkout of it are the PR author's, who could name a trivially green
# workflow. Every failure is exit 3, a base without settings too: guessing ci.yml
# could pass on another workflow than the one the PR is configuring.
base_config() {
    local settings
    settings="$("${BASH:-bash}" "$SCRIPT_DIR/ci-tiering.sh" --ref "$base")" ||
        die_gh "cannot tell which workflow is the full run"
    [ -n "$settings" ] ||
        die_gh "$base has no CI-tiering settings, so nothing trusted names the full run — have a human confirm the workflow, then pass it with --workflow instead of --base"
    command printf '%s\n' "$settings"
}
SETTINGS="the base's CI-tiering settings ([ci_tiering] in librarian.toml, or .claude/ci-tiering.yml)"
# config_value <key> — set VALUE to the key's value in $config; false when the key
# is absent. An empty value is a mistake, not a default. Sets a global because a
# die_usage inside $( ) would only leave the subshell.
config_value() {
    local key="$1" line
    if VALUE="$(yaml_scalar "$key" /dev/stdin <<<"$config")"; then
        [ -n "$VALUE" ] || die_usage "$SETTINGS: $key is empty"
        return 0
    fi
    # yaml_scalar reads only a column-0 `key:`. An indented, quoted, ` :`-spaced
    # or BOM-prefixed key is a setting it missed, never an absent one.
    while IFS= read -r line; do
        line="${line%%[[:space:]]#*}"
        case "$line" in
            '#'*) ;;
            *"$key"*) die_usage "$SETTINGS: write $key as a plain '$key: VALUE' line, got '$line'" ;;
        esac
    done <<<"$config"
    return 1
}
if [ -n "$base" ]; then
    config="$(base_config)" || exit $?
    ! config_value full_run_workflow || workflow="$VALUE"
    # Half a declaration would leave the retry window silently off.
    if config_value auto_retry_job; then
        retry_job="$VALUE"
        config_value auto_retry_max_attempts && is_nonneg_int "$VALUE" ||
            die_usage "$SETTINGS: auto_retry_job needs auto_retry_max_attempts, a whole number"
        retry_max="$VALUE"
        config_value merge_gate_check ||
            die_usage "$SETTINGS: auto_retry_job needs merge_gate_check, the one other job that may be red"
        gate_job="$VALUE"
    elif config_value auto_retry_max_attempts; then
        die_usage "$SETTINGS: auto_retry_max_attempts needs auto_retry_job"
    fi
fi
workflow="${workflow:-ci.yml}"
case "$workflow" in
    -* | *[!A-Za-z0-9._-]*) die_usage "the workflow must be a bare file name, got '$workflow'" ;;
    *.yml | *.yaml) ;;
    *) die_usage "the workflow must end in .yml or .yaml, got '$workflow'" ;;
esac
is_nonneg_int "$interval" || die_usage "--interval must be a non-negative integer"
is_nonneg_int "$timeout_min" || die_usage "--timeout-min must be a non-negative integer"
is_nonneg_int "$rerun_wait" || die_usage "--rerun-wait must be a non-negative integer"
is_nonneg_int "$retry_wait" || die_usage "--retry-wait must be a non-negative integer"
is_nonneg_int "$head_wait" || die_usage "--head-wait must be a non-negative integer"
is_nonneg_int "$POLL_TIMEOUT_SECS" && [ "$POLL_TIMEOUT_SECS" -ge 1 ] ||
    die_usage "LIBRARIAN_CI_FULL_RUN_POLL_TIMEOUT must be an integer >= 1"
bounded_run_available || die_gh "cannot bound gh calls on this host (bounded_run unavailable)"

repo_args=()
[ -z "$repo" ] || repo_args=(--repo "$repo")

# gh_q <gh args>... — one bounded gh call; stdout only on success, exit 3 on any
# failure. stderr goes to $GH_ERR, so gh's `hint:` blocks (stderr, gh >= 2.106)
# never reach a parse. That holds only because bounded_run keeps the streams
# apart; before #1424 it merged them, and this redirect received nothing.
GH_ERR="$(command mktemp "${TMPDIR:-/tmp}/ci-full-run.XXXXXX")"
trap 'command rm -f "$GH_ERR"' EXIT
gh_q() {
    local rc=0 out
    out="$(bounded_run "$POLL_TIMEOUT_SECS" gh "$@" ${repo_args[@]+"${repo_args[@]}"} 2>"$GH_ERR")" || rc=$?
    if [ "$rc" -eq 124 ]; then
        die_gh "gh $1 $2 did not answer within ${POLL_TIMEOUT_SECS}s"
    elif [ "$rc" -ne 0 ]; then
        die_gh "gh $1 $2 failed (exit $rc): $(command cat "$GH_ERR")"
    fi
    command printf '%s\n' "$out"
}

start="$(command date +%s)"
elapsed() { command printf '%s' "$(($(command date +%s) - start))"; }

emit() { # emit <result> <source> <run_id> <exit>
    command printf 'result=%s\nsource=%s\n' "$1" "$2"
    [ -z "$3" ] || command printf 'run_id=%s\n' "$3"
    command printf 'head=%s\nelapsed_s=%s\n' "$head" "$(elapsed)"
    exit "$4"
}

# current_head — "<headRefOid> <headRefName>" of the PR: the first line whose
# first field is a full SHA. gh's hint goes to stderr today; picking the line
# keeps a future hint on stdout from becoming the head (#1424). No such line is
# exit 3, never an empty head, which the post-dispatch caller would misreport as
# the branch having moved.
current_head() {
    local out line
    out="$(gh_q pr view "$pr" --json headRefOid,headRefName --jq '.headRefOid + " " + .headRefName')" || return $?
    while IFS= read -r line; do
        is_sha "${line%% *}" && command printf '%s\n' "$line" && return 0
    done <<<"$out"
    die_gh "gh pr view $pr returned no head SHA"
}

# runs_on_sha [event] — "<id> <status> <conclusion> <event>" per run of the
# workflow on the head SHA, NEWEST FIRST. A conclusion is `-` while unset, so
# the four columns never collapse under `read` (empty TSV/space fields do).
runs_on_sha() {
    local ev=()
    [ -z "${1:-}" ] || ev=(--event "$1")
    gh_q run list --workflow "$workflow" --commit "$head" ${ev[@]+"${ev[@]}"} --limit 50 \
        --json databaseId,status,conclusion,event,createdAt \
        --jq 'sort_by(.createdAt) | reverse | .[] | "\(.databaseId) \(.status) \(if (.conclusion // "") == "" then "-" else .conclusion end) \(.event)"'
}

# --- 1. Pin ----------------------------------------------------------------------
# "Not updated yet" and "someone pushed again" read the same, so only time tells
# them apart. Bounded by the clock, since a read can take as long as a sleep.
head_end=""
while :; do
    read -r cur branch <<<"$(current_head)" || true
    is_sha "${cur:-}" || die_gh "gh pr view $pr returned no head SHA"
    [ -n "${branch:-}" ] || die_gh "gh pr view $pr returned no head branch"
    [ "$cur" != "$head" ] || break
    [ -n "$head_end" ] || head_end=$(($(elapsed) + head_wait))
    [ "$(elapsed)" -lt "$head_end" ] || break
    command sleep 5
done
if [ "$cur" != "$head" ]; then
    command printf 'ci-full-run: PR #%s head is %s, not %s, after waiting up to %ss\n' "$pr" "$cur" "$head" "$head_wait" >&2
    emit head-moved - "" 4
fi

# conflicts — one read of the PR's mergeability; true on a confirmed conflict.
conflicts() {
    pr_conflict_poll ci-full-run "$POLL_TIMEOUT_SECS" "$pr" "$head" ${repo_args[@]+"${repo_args[@]}"}
}
# confirm_conflict — the second read, only when the last one said conflicting.
confirm_conflict() {
    pr_conflict_confirm "$interval" ci-full-run "$POLL_TIMEOUT_SECS" "$pr" "$head" ${repo_args[@]+"${repo_args[@]}"}
}
if conflicts || confirm_conflict; then
    emit conflict - "" "$PR_CONFLICT_EXIT"
fi

# run_state <id> — "<status> <conclusion> <headSha> <attempt>" of one run (its
# LATEST attempt). A conclusion is `-` while unset.
run_state() {
    gh_q run view "$1" --json status,conclusion,headSha,attempt \
        --jq '"\(.status) \(if (.conclusion // "") == "" then "-" else .conclusion end) \(.headSha) \(.attempt)"'
}

# run_mode <id> [attempt] — full | narrowed | unknown, read from the quality-gates
# leg names of that attempt (default: the run's latest). ci.yml puts select's mode in each leg's
# name, "(<shard>, <mode>)", because job names are the one place a run's mode is
# readable from outside (#1456). The attempt number is not that signal: "Re-run
# failed jobs" reuses attempt 1's narrowed select output on attempt 2.
#   narrowed  any leg says narrowed
#   full      at least one leg, and every leg says full
#   unknown   no leg, or a leg with no mode (select failed or never ran)
# A `Pre-push pass reused (prepush)` job that ran means select skipped the legs
# because the pusher's pre-push hook had passed (#1606): not full, so `narrowed`.
# Skipped jobs are ignored: that job is listed as skipped on every other run.
# While a run is in flight it counts only once started: unlike a leg's name, its
# name does not show that select has decided.
run_mode() {
    local names line m seen=0 unknown=0
    names="$(gh_q run view "$1" ${2:+--attempt "$2"} --json jobs --jq '.jobs[] | select(.conclusion != "skipped")
        | select(.name != "Pre-push pass reused (prepush)" or .status == "in_progress" or .status == "completed")
        | .name')" || exit $?
    # Scan EVERY leg before deciding, like ci-full-label.yml's jq: a narrowed
    # leg wins wherever it sits, and a leg with no readable mode blocks "full".
    while IFS= read -r line; do
        case "$line" in
            "Pre-push pass reused (prepush)")
                command printf 'narrowed\n'
                return 0
                ;;
            "Skill/agent quality gates ("*")") ;;
            *) continue ;;
        esac
        seen=1
        case "$line" in
            *", "*")") m="${line##*, }" && m="${m%)}" ;;
            *) m="" ;;
        esac
        case "$m" in
            narrowed)
                command printf 'narrowed\n'
                return 0
                ;;
            full) ;;
            *) unknown=1 ;;
        esac
    done <<<"$names"
    if [ "$seen" -eq 1 ] && [ "$unknown" -eq 0 ]; then
        command printf 'full\n'
    else
        command printf 'unknown\n'
    fi
}

# rerun <id> <attempt> — re-run ALL jobs of the run (never --failed: select must
# run again to see the new attempt number), then wait until the attempt moves.
# Sets RACED to whether it joined an attempt that someone else started.
RACED=false
rerun() {
    RACED=false
    local id="$1" old="$2" waited=0 st r_att rc=0 err
    # A refused re-run is fine ONLY when someone else re-ran it first (the
    # ci::full-tests label workflow, a human): the attempt has then moved, and
    # the wait below joins that attempt. Any other refusal is exit 3.
    bounded_run "$POLL_TIMEOUT_SECS" gh run rerun "$id" ${repo_args[@]+"${repo_args[@]}"} >/dev/null 2>"$GH_ERR" || rc=$?
    if [ "$rc" -ne 0 ]; then
        # Keep gh's reason now: the state read below reuses (and truncates) GH_ERR.
        err="$(command cat "$GH_ERR")"
        st="$(run_state "$id")" || exit $?
        read -r _ _ _ r_att <<<"$st" || true
        if ! is_nonneg_int "${r_att:-}" || [ "$r_att" -le "$old" ]; then
            [ "$rc" -ne 124 ] || die_gh "gh run rerun did not answer within ${POLL_TIMEOUT_SECS}s"
            die_gh "gh run rerun failed (exit $rc): $err"
        fi
        command printf 'ci-full-run: run %s was already re-run (attempt %s); joining it\n' "$id" "$r_att" >&2
        RACED=true
        return 0
    fi
    command printf 'ci-full-run: re-ran run %s (attempt %s) for %s\n' "$id" "$old" "$head" >&2
    while :; do
        st="$(run_state "$id")" || exit $?
        read -r _ _ _ r_att <<<"$st" || true
        is_nonneg_int "${r_att:-}" || die_gh "run $id reported no attempt number"
        [ "$r_att" -le "$old" ] || return 0
        if [ "$waited" -ge "$rerun_wait" ]; then
            die_gh "re-ran run $id, but its attempt was still $r_att after ${rerun_wait}s"
        fi
        command sleep 5
        waited=$((waited + 5))
    done
}

# cancel_narrowed <attempt> — cancel the in-flight attempt if it is narrowed; true
# once gh accepted the cancel. CANCELLED names the attempt from the moment it is
# asked, since a call that timed out may still have landed. Each attempt is asked at
# most once, and only a mode that could not be read yet is read again. Nothing here
# ends the wait: a failed read or a refused cancel leaves the run to finish.
# `gh run cancel` takes no attempt number, so the attempt is read again right before
# it. Should a re-run still slip in between, that full attempt ends cancelled, which
# is a fail, never a pass.
CANCELLED=""
cancel_settled=""
cancel_end=""
cancel_narrowed() {
    local att="$1" m st c_status c_sha c_att rc=0
    is_nonneg_int "$att" && [ "$cancel_settled" != "$att" ] || return 1
    m="$(run_mode "$run_id" "$att")" || m=unknown
    [ "$m" != unknown ] || return 1
    if [ "$m" = narrowed ]; then
        st="$(run_state "$run_id")" || return 1
        read -r c_status _ c_sha c_att <<<"$st" || true
        [ "${c_att:-}" = "$att" ] && [ "${c_sha:-}" = "$head" ] && [ "$c_status" != completed ] || return 1
    fi
    cancel_settled="$att"
    [ "$m" = narrowed ] || return 1
    CANCELLED="$att"
    cancel_end=""
    bounded_run "$POLL_TIMEOUT_SECS" gh run cancel "$run_id" ${repo_args[@]+"${repo_args[@]}"} >/dev/null 2>"$GH_ERR" || rc=$?
    if [ "$rc" -ne 0 ]; then
        command printf 'ci-full-run: could not cancel narrowed run %s (gh exit %s: %s); waiting for it to finish\n' \
            "$run_id" "$rc" "$(command cat "$GH_ERR")" >&2
        return 1
    fi
    command printf 'ci-full-run: run %s attempt %s is narrowed, so it cannot pass; cancelled it to re-run it in full\n' "$run_id" "$att" >&2
}

# finished_mode <attempt> — run_mode of that finished attempt, never of a newer one
# someone may have started since. One this script asked to cancel was narrowed,
# whatever its jobs still show.
finished_mode() {
    if [ -n "$CANCELLED" ] && [ "$1" = "$CANCELLED" ]; then
        command printf 'narrowed\n'
    else
        run_mode "$run_id" "$1"
    fi
}

# attempt_jobs <attempt> — "<conclusion> <step count> <name>" per job of that attempt.
# The name is last because it has spaces; an unset conclusion is `none`, so no
# column is ever empty.
attempt_jobs() {
    gh_q run view "$run_id" --attempt "$1" --json jobs \
        --jq '.jobs[] | "\(if (.conclusion // "") == "" then "none" else .conclusion end) \((.steps // []) | length) \(.name)"'
}

# retry_pending <attempt> <conclusion> — true when the repo's own auto-retry will
# re-run this attempt: the declared job was cancelled before any step ran, nothing
# else but the merge gate is red, and fewer than retry_max attempts were lost that
# way. Reads THAT attempt's jobs: the latest may already be the retry.
retry_pending() {
    local rows concl steps name seen=0 lost=1 prev=$(($1 - 1))
    [ -n "$retry_job" ] && [ "$2" = failure ] || return 1
    rows="$(attempt_jobs "$1")" || exit $?
    while read -r concl steps name; do
        case "$name" in
            "$retry_job")
                [ "$concl" = cancelled ] && [ "$steps" = 0 ] || return 1
                seen=1
                ;;
            '' | "$gate_job") ;;
            *)
                case "$concl" in
                    success | skipped) ;;
                    *) return 1 ;;
                esac
                ;;
        esac
    done <<<"$rows"
    [ "$seen" -eq 1 ] || return 1
    while [ "$prev" -ge 1 ] && [ "$lost" -lt "$retry_max" ]; do
        rows="$(attempt_jobs "$prev")" || exit $?
        while read -r concl steps name; do
            [ "$name" = "$retry_job" ] || continue
            [ "$concl" != cancelled ] || [ "$steps" != 0 ] || lost=$((lost + 1))
        done <<<"$rows"
        prev=$((prev - 1))
    done
    [ "$lost" -lt "$retry_max" ]
}

# retried <attempt> <conclusion> — true once the auto-retry has started the next
# attempt; false at once when none is due, or after --retry-wait seconds without
# one. Exits 9 if --timeout-min comes first: a window cut short proves nothing.
# Exits 5 if the PR comes to conflict with its base meanwhile, as every other wait
# does, and 4 if the PR's head moved, which can be why no retry came. Bounded by the
# clock, since a read can take as long as a sleep.
retried() {
    local old="$1" st r_att now end moved
    retry_pending "$old" "$2" || return 1
    end=$(($(command date +%s) + retry_wait))
    command printf 'ci-full-run: run %s attempt %s failed only because %s never got a runner; waiting up to %ss for its automatic retry\n' \
        "$run_id" "$old" "$retry_job" "$retry_wait" >&2
    while :; do
        st="$(run_state "$run_id")" || exit $?
        read -r _ _ _ r_att <<<"$st" || true
        is_nonneg_int "${r_att:-}" || die_gh "run $run_id reported no attempt number"
        [ "$r_att" -le "$old" ] || return 0
        now="$(command date +%s)"
        if [ "$now" -ge "$end" ] || [ "$now" -ge "$deadline" ]; then
            ! confirm_conflict || emit conflict "${src:-existing}" "$run_id" "$PR_CONFLICT_EXIT"
        fi
        # One slow poll can pass both limits: the one that came first decides.
        if [ "$now" -ge "$end" ] && [ "$end" -le "$deadline" ]; then
            # A repo need not retry a commit that a newer push replaced (#1441).
            moved="$(current_head)" || exit $?
            if [ "${moved%% *}" != "$head" ]; then
                command printf 'ci-full-run: PR #%s head moved to %s while waiting for the retry\n' "$pr" "${moved%% *}" >&2
                emit head-moved "${src:-existing}" "$run_id" 4
            fi
            command printf 'ci-full-run: no automatic retry of run %s within %ss. By hand: gh run rerun %s --failed%s\n' \
                "$run_id" "$retry_wait" "$run_id" "${repo:+ --repo $repo}" >&2
            return 1
        fi
        if [ "$now" -ge "$deadline" ]; then
            command printf 'ci-full-run: still waiting for the automatic retry of run %s after %s min; re-invoke to keep waiting\n' \
                "$run_id" "$timeout_min" >&2
            emit timeout "${src:-existing}" "$run_id" 9
        fi
        ! conflicts || emit conflict "${src:-existing}" "$run_id" "$PR_CONFLICT_EXIT"
        command sleep 5
    done
}

# --- 2. Find -----------------------------------------------------------------------
# Captured on its own line so a gh failure (die_gh, exit 3) propagates: inside a
# pipeline or a here-string the substitution's status is lost, and a failed
# lookup would read as "no runs".
run_id=""
find_run() {
    local listing
    listing="$(runs_on_sha pull_request)" || exit $?
    read -r run_id _ _ _ <<<"${listing%%$'\n'*}" || true
}
find_run
# No run yet: GitHub has not created it (#1626), or never will because the PR
# conflicts, which looks the same while mergeability is still being computed. So
# poll both. A failed mergeability read is not an answer. Bounded by the clock,
# since a read can take as long as a sleep. A first CONFLICTING gets its confirming
# read before any run is accepted, even past the bound.
register_end=$(($(elapsed) + rerun_wait))
while [ -z "$run_id" ]; do
    [ "$(elapsed)" -lt "$register_end" ] || [ "$PR_CONFLICT_WORD" = conflicting ] || break
    command sleep 5
    ! conflicts || emit conflict - "" "$PR_CONFLICT_EXIT"
    [ "$PR_CONFLICT_WORD" = conflicting ] || find_run
done
if [ -z "$run_id" ]; then
    command printf 'ci-full-run: no pull_request run of %s on %s after waiting up to %ss: the required Merge gate comes only from that event (#1456), so nothing was checked\n' \
        "$workflow" "$head" "$rerun_wait" >&2
    emit no-run - "" 6
fi

# --- 3. Reuse / 4. Join ------------------------------------------------------------
src=""
state="$(run_state "$run_id")" || exit $?
read -r s_status s_concl s_sha s_att <<<"$state" || true
[ "${s_sha:-}" = "$head" ] || die_gh "run $run_id is for ${s_sha:-?}, not $head"
is_nonneg_int "${s_att:-}" || die_gh "run $run_id reported no attempt number"
if [ "$s_status" = "completed" ] && [ "$s_concl" = "success" ]; then
    command printf 'ci-full-run: the latest pull_request %s run on %s (%s) already passed\n' "$workflow" "$head" "$run_id" >&2
    emit pass reused "$run_id" 0
fi
deadline=$((start + timeout_min * 60))
if [ "$s_status" != "completed" ]; then
    src=joined
    command printf 'ci-full-run: joining in-flight run %s (attempt %s)\n' "$run_id" "$s_att" >&2
    while [ "$s_status" != "completed" ]; do
        if [ "$(command date +%s)" -ge "$deadline" ]; then
            ! confirm_conflict || emit conflict "$src" "$run_id" "$PR_CONFLICT_EXIT"
            command printf 'ci-full-run: run %s still %s after %s min; re-invoke to keep waiting (it joins the same run)\n' \
                "$run_id" "$s_status" "$timeout_min" >&2
            emit timeout "$src" "$run_id" 9
        fi
        ! conflicts || emit conflict "$src" "$run_id" "$PR_CONFLICT_EXIT"
        nap="$interval"
        if cancel_narrowed "$s_att"; then
            cancel_end=$(($(command date +%s) + rerun_wait))
            nap=5
        elif [ -n "$cancel_end" ] && [ "$s_att" = "$CANCELLED" ]; then
            if [ "$(command date +%s)" -lt "$cancel_end" ]; then
                nap=5
            else
                command printf 'ci-full-run: run %s still %s %ss after the cancel; waiting for it to finish\n' \
                    "$run_id" "$s_status" "$rerun_wait" >&2
                cancel_end=""
            fi
        fi
        command sleep "$nap"
        state="$(run_state "$run_id")" || exit $?
        read -r s_status s_concl s_sha s_att <<<"$state" || true
    done
    [ "$s_concl" != "success" ] || emit pass joined "$run_id" 0
fi

# --- 5. Re-run ---------------------------------------------------------------------
# Re-run only what was narrowed. A FULL run that failed is a real finding: a
# second full run would cost a matrix and could turn a flake green untriaged.
# An unknown mode (select failed) gets one re-run on attempt 1 and is a failure
# after that, so no sequence of invocations loops.
mode="$(finished_mode "$s_att")" || exit $?
case "$mode" in
    narrowed) ;;
    unknown) [ "$s_att" -lt 2 ] || mode=full ;;
esac
if [ "$mode" != full ]; then
    rerun "$run_id" "$s_att"
    src=rerun
elif retried "$s_att" "$s_concl"; then
    src=joined
else
    command printf 'ci-full-run: run %s attempt %s was full and concluded %s\n' "$run_id" "$s_att" "$s_concl" >&2
    emit fail "${src:-existing}" "$run_id" 1
fi
command printf 'ci-full-run: waiting on run %s (%s)\n' "$run_id" "$src" >&2

# --- 6. Wait ----------------------------------------------------------------------
while :; do
    state="$(run_state "$run_id")" || exit $?
    read -r s_status s_concl s_sha s_att <<<"$state" || true
    # A run of another commit can never stand in for this one.
    [ "${s_sha:-}" = "$head" ] || die_gh "run $run_id is for ${s_sha:-?}, not $head"
    if [ "$s_status" = "completed" ]; then
        case "$s_concl" in
            success) emit pass "$src" "$run_id" 0 ;;
            *)
                is_nonneg_int "${s_att:-}" || die_gh "run $run_id reported no attempt number"
                if [ "$RACED" = true ]; then
                    mode="$(finished_mode "$s_att")" || exit $?
                    if [ "$mode" = narrowed ]; then
                        rerun "$run_id" "$s_att"
                        continue
                    fi
                fi
                ! retried "$s_att" "$s_concl" || continue
                command printf 'ci-full-run: run %s concluded %s\n' "$run_id" "$s_concl" >&2
                emit fail "$src" "$run_id" 1
                ;;
        esac
    fi
    if [ "$(command date +%s)" -ge "$deadline" ]; then
        ! confirm_conflict || emit conflict "$src" "$run_id" "$PR_CONFLICT_EXIT"
        command printf 'ci-full-run: run %s still %s after %s min; re-invoke to keep waiting (it joins the same run)\n' \
            "$run_id" "$s_status" "$timeout_min" >&2
        emit timeout "$src" "$run_id" 9
    fi
    ! conflicts || emit conflict "$src" "$run_id" "$PR_CONFLICT_EXIT"
    # An attempt someone else started may be narrowed too; the RACED arm re-runs it.
    [ "$RACED" = false ] || cancel_narrowed "$s_att" || true
    command sleep "$interval"
done
