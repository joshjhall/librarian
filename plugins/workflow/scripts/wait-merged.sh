#!/usr/bin/env bash
# wait-merged — bounded wait for the POST-MERGE pipeline: every CI run on the
# merge commit, i.e. the deploy (#1433, part of #1246).
#
# After a merge, agents hand-rolled `until gh run list …; do sleep 30; done`,
# and each loop read an unreadable answer (gh error, auth refusal, a jq that
# matched nothing) as "not finished yet" until someone noticed. This file is that
# wait with typed arguments only: the loop is wait-loop.sh's, every JSON parse
# lives in the sibling github-runs.py (tests/python/test_github_runs.py).
#
# Usage:
#   wait-merged.sh --sha SHA --level L [--workflow NAME]... [--platform gh|glab]
#                  [--elapsed-min N] [--extensions-used K] [--interval S]
#
#   --sha        the MERGE commit, 40 lowercase hex (never a branch name: a
#                branch moves, so the wait could pass on someone else's commit).
#   --level      the autonomy level; ci-wait-timeout.sh owns the ceiling and the
#                continue/extend/checkpoint/stop verdict, as for ci-wait.sh.
#   --workflow   (gh only, repeatable) count only runs of the workflow with this
#                name or file (`deploy.yml`; use the file if it sets `run-name`);
#                a named workflow with no run yet is pending.
#   --platform   gh | glab; default: forge-platform.sh's rule for this checkout.
#   --elapsed-min / --extensions-used resume an L1-L2 checkpoint (exit 8).
#
# gh: reads `gh api repos/{owner}/{repo}/actions/runs?head_sha=SHA` page by page
#   (LIBRARIAN_WAIT_GH_PAGE_SIZE, default and max 100) until a short page, up to
#   LIBRARIAN_WAIT_GH_MAX_PAGES pages (default 10). An incomplete chain — the cap
#   hit — is exit 3. What must be green: the latest run per workflow on SHA; no
#   run yet is pending, a failure beats pending (github-runs.py's docstring).
# glab: exec's ci-wait-gitlab.sh --sha SHA, which already waits on EVERY
#   pipeline for a sha (none yet = pending); its stdout block and exit codes pass
#   through unchanged. --workflow is GitHub-only: on glab it is exit 2, never
#   silently dropped (a dropped filter would wait on a different set of runs).
#
# Stdout (gh), read bare: wait-loop.sh's level-mode block —
#   result polls detail verdict elapsed_min extensions_used ceiling_min
#
# Exit codes (ci-wait.sh's): 0 every run passed  1 a run failed  2 usage
#   3 tool error — gh non-zero (an auth refusal included), a hang past
#     LIBRARIAN_WAIT_PROBE_TIMEOUT, unparseable output, a missing field, an
#     unknown status, an incomplete page chain, no python3 >= 3.11. NEVER pending.
#   8 checkpoint (L1-L2)  9 still pending at the ceiling
#
# bash-3.2 clean, BSD-clean, coreutils via `command`. `gh` is called by name so a
# test can stub it on PATH.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

WL_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
WL_NAME="wait-merged"
WL_USAGE="Usage: wait-merged.sh --sha SHA --level L [--workflow NAME]...
         [--platform gh|glab] [--elapsed-min N] [--extensions-used K] [--interval S]
env: LIBRARIAN_WAIT_PROBE_TIMEOUT, LIBRARIAN_WAIT_GH_PAGE_SIZE,
     LIBRARIAN_WAIT_GH_MAX_PAGES, LIBRARIAN_CI_WAIT_TIMEOUT,
     LIBRARIAN_CI_WAIT_MAX_EXTENSIONS (read by ci-wait-timeout.sh)"
# shellcheck source=./wait-loop.sh
. "$WL_DIR/wait-loop.sh"
# shellcheck source=./forge-platform.sh
. "$WL_DIR/forge-platform.sh"

REDUCER="$WL_DIR/github-runs.py"
PAGE_SIZE="${LIBRARIAN_WAIT_GH_PAGE_SIZE:-100}"
MAX_PAGES="${LIBRARIAN_WAIT_GH_MAX_PAGES:-10}"
# A deploy takes minutes; poll like ci-wait.sh does.
WL_INTERVAL="30"

# --- Arguments -----------------------------------------------------------------
sha=""
sha_set=0
platform=""
platform_set=0
workflows=()
wf_n=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --sha | --level | --workflow | --platform | --elapsed-min | --extensions-used | --interval)
            [ "$#" -ge 2 ] || wl_die_usage "$1 needs a value"
            # An explicitly passed but EMPTY value is a failed substitution,
            # never an opt-out.
            [ -n "$2" ] || wl_die_usage "$1 was given an empty value"
            case "$1" in
                --sha)
                    sha="$2"
                    sha_set=1
                    ;;
                --level) WL_LEVEL="$2" ;;
                --workflow)
                    workflows+=("$2")
                    wf_n=$((wf_n + 1))
                    ;;
                --platform)
                    platform="$2"
                    platform_set=1
                    ;;
                --elapsed-min) WL_CARRIED_MIN="$2" ;;
                --extensions-used) WL_EXT_USED="$2" ;;
                --interval) WL_INTERVAL="$2" ;;
            esac
            shift 2
            ;;
        -h | --help)
            command printf '%s\n' "$WL_USAGE"
            exit 0
            ;;
        *) wl_die_usage "unknown argument '$1'" ;;
    esac
done

[ "$sha_set" = 1 ] || wl_die_usage "needs --sha SHA (the merge commit)"
case "$sha" in
    *[!0-9a-f]*) wl_die_usage "--sha must be a full 40-char lowercase hex SHA, got '$sha'" ;;
esac
[ "${#sha}" -eq 40 ] || wl_die_usage "--sha must be a full 40-char lowercase hex SHA, got '$sha'"
[ -n "$WL_LEVEL" ] || wl_die_usage "needs --level L"
# --level itself is validated in wl_validate by ci-wait-timeout.sh, its one owner.
if [ "$platform_set" = 1 ]; then
    case "$platform" in
        gh | glab) ;;
        *) wl_die_usage "--platform must be gh or glab, got '$platform'" ;;
    esac
else
    platform="$(fp_detect)"
fi
wl_validate

# --- glab: the GitLab sha waiter already does exactly this ----------------------
if [ "$platform" = glab ]; then
    [ "$wf_n" -eq 0 ] ||
        wl_die_usage "--workflow is GitHub-only; GitLab waits on every pipeline for the sha"
    exec "$WL_DIR/ci-wait-gitlab.sh" --sha "$sha" --level "$WL_LEVEL" \
        --elapsed-min "$WL_CARRIED_MIN" --extensions-used "$WL_EXT_USED" \
        --interval "$WL_INTERVAL"
fi

# --- gh ------------------------------------------------------------------------
for v in "$PAGE_SIZE" "$MAX_PAGES"; do
    wl_is_pos_int "$v" ||
        wl_die_usage "LIBRARIAN_WAIT_GH_PAGE_SIZE / LIBRARIAN_WAIT_GH_MAX_PAGES must be positive integers, got '$v'"
done
# GitHub caps per_page at 100. A larger value would make every page look short,
# so page 1 would read as the WHOLE list — a truncated read accepted as complete.
[ "$PAGE_SIZE" -le 100 ] ||
    wl_die_usage "LIBRARIAN_WAIT_GH_PAGE_SIZE must be 1-100 (GitHub caps per_page at 100), got '$PAGE_SIZE'"
wl_python_reducer "$REDUCER"
command -v gh >/dev/null 2>&1 || wl_die_tool "gh not found on PATH"

wf_args=()
for w in ${workflows[@]+"${workflows[@]}"}; do
    wf_args+=(--workflow "$w")
done

# reducer ARGS… — github-runs.py isolated (-I), so no file in the caller's cwd
# can shadow a stdlib import. Its own stderr passes through.
reducer() {
    python3 -I "$REDUCER" "$@"
}

# gh_get ENDPOINT OUT — one bounded `gh api` read. Any failure is exit 3 with
# gh's own words: an auth refusal ("Bad credentials", gh exit 1) is "could not
# read", never "not deployed yet".
gh_get() {
    local rc=0
    wl_bounded "$WL_PROBE_TIMEOUT" "$2" "$2.err" gh api "$1" || rc=$?
    if [ "$rc" -ne 0 ]; then
        command printf '%s: gh api %s failed (exit %s):\n' "$WL_NAME" "$1" "$rc" >&2
        [ ! -s "$2.err" ] || command cat "$2.err" >&2
        exit 3
    fi
}

# fetch_chain — read every page; prints the comma-joined page files. Stops at
# the first short page or at MAX_PAGES; whether the chain is COMPLETE is the
# reducer's call (exit 3 at the cap), so the rule lives in tested code.
fetch_chain() {
    local n=1 f files="" rows
    while :; do
        f="$WL_WORK/runs.$n.json"
        gh_get "repos/{owner}/{repo}/actions/runs?head_sha=$sha&per_page=$PAGE_SIZE&page=$n" "$f"
        rows="$(reducer rows --page-size "$PAGE_SIZE" "$f")" || exit 3
        files="$files${files:+,}$f"
        [ "$(wl_val full "$rows" || true)" = 1 ] || break
        [ "$n" -lt "$MAX_PAGES" ] || break
        n=$((n + 1))
    done
    command printf '%s' "$files"
}

# reduce_chain FILES — the reducer's verdict on one comma-joined page chain.
reduce_chain() {
    reducer reduce --sha "$sha" --page-size "$PAGE_SIZE" --max-pages "$MAX_PAGES" \
        ${wf_args[@]+"${wf_args[@]}"} --chain "$1"
}

# probe — one read, for wl_main. Runs inside `$(probe) || exit 3` where set -e
# is OFF, so every step that can fail carries its own exit.
probe() {
    local chain polled result runs detail rc=0
    chain="$(fetch_chain)" || exit 3
    polled="$(reduce_chain "$chain")" || rc=$?
    # Reducer exit 4 is a chain short of total_count: a run created between two
    # page reads shifts the list. Read it once more; any other failure is final.
    if [ "$rc" -eq 4 ]; then
        rc=0
        chain="$(fetch_chain)" || exit 3
        polled="$(reduce_chain "$chain")" || rc=$?
    fi
    [ "$rc" -eq 0 ] || exit 3
    result="$(wl_val result "$polled")" || wl_die_tool "reducer printed no result"
    runs="$(wl_val runs "$polled" || true)"
    detail="$(wl_val detail "$polled" || true)"
    command printf 'result=%s\ndetail=%s run(s) on %s: %s\n' \
        "$result" "${runs:-?}" "${sha:0:12}" "${detail:--}"
}

wl_main
