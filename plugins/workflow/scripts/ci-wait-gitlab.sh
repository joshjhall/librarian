#!/usr/bin/env bash
# ci-wait-gitlab — the bounded CI-wait POLL LOOP for a GitLab merge request, with
# ci-wait.sh's contract (#1432, part 1 of #1246).
#
# ci-wait.sh is GitHub-only (`gh pr checks`), so a golem on a GitLab remote
# hand-rolled a `glab` poll loop — on 2026-12-02 and five times on 2026-12-17 —
# and each broke on shell quoting. The worst: a `python3 -c` SyntaxError on
# every poll, read as "pending" until the ceiling while the real pipelines had
# long finished. This file is that loop with typed arguments only: the caller
# passes an MR iid or a sha, never code, and every parse lives in the sibling
# gitlab-pipelines.py, which is unit tested (tests/python/test_gitlab_pipelines.py).
#
# Division of labour, same as ci-wait.sh: ci-wait-timeout.sh stays the ONLY
# source of the continue/extend/checkpoint/stop verdict; this file owns the
# clock and the poll and calls it every pending poll.
#
# Usage:
#   ci-wait-gitlab.sh <mr-iid> --level L [--expect-head SHA]
#   ci-wait-gitlab.sh --sha SHA --level L
#       [--elapsed-min N] [--extensions-used K] [--interval S]   (both forms)
#
#   MR mode reads the MR's head sha every poll, then its pipeline list AND the
#   project pipelines for that sha, plus the commits of the MR's newest
#   merged-results pipelines when it has any. --expect-head is the 40-hex SHA you just
#   pushed: until the MR's head IS that commit, every poll is pending (#1271's
#   race exists on GitLab too). Sha mode reads only the project pipelines for
#   SHA. --elapsed-min / --extensions-used resume an L1-L2 checkpoint.
#
# What must be green: EVERY pipeline for the head sha, the latest one per ref.
# One push can create a branch `push` pipeline AND a `merge_request_event`
# pipeline on refs/merge-requests/<iid>/head; the MR pipeline runs only the
# `rules:` jobs, so reading only head_pipeline (or only the newest pipeline) can
# pass while the other is still running or has failed. Pipelines for earlier
# shas are listed after a fix push and are filtered out. No pipeline yet is
# pending, never pass; a failure beats pending.
#
# Merged-results pipelines (#1451) run on refs/merge-requests/<iid>/merge, on a
# merge commit whose sha is not the head's. The newest one whose commit has the
# head as second parent counts, like any other ref. One built for an earlier head
# is ignored, and the next newest merge commit is tried, up to the reducer's bound
# (#1698): pipeline ids need not follow push order. Sha mode has no MR to read
# them from, so it does not see them.
#
# Merge-train pipelines (refs/merge-requests/<iid>/train) never count in MR mode
# (#1701), whether red, running or green. GitLab creates one after the MR joins a
# train, which is after this wait, and does not merge from the train unless it
# succeeds. A red one says nothing certain about the head: the train commit can
# include MRs ahead in the queue, and the same head can pass on a later train.
# Counting it would block the MR for good, because only rejoining the train, after
# this wait passes, creates a newer one. The two-parent rule above does not hold
# either: with squash on, the second parent is a squash commit, not the head.
# After the merge is asked for, merge-when-green.sh watches the MR itself.
#
# Pagination: the MR pipeline list is not sha-filterable, so a long-lived MR can
# run past one page. Every list is read page by page (page size
# LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE, default and max 100) until a short page, up to
# LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES pages (default 10). A chain the reducer
# cannot prove complete — the cap hit, or a page that failed — is exit 3.
#
# Stdout: `key=value` lines, read bare (worktree-safe-recipes.md Pattern 1):
#   result           pass | fail | pending
#   verdict          the last ci-wait-timeout.sh verdict (`-` if never asked)
#   elapsed_min      cumulative minutes, including any --elapsed-min carried in
#   extensions_used  K after any auto-granted (L3-L4) extensions
#   ceiling_min      the hard cap ci-wait-timeout.sh reported
#   head             the sha `result` was computed for — merge only that commit
#   pipelines        how many pipelines (latest per ref) the result covers
# Stderr: one `ci-wait-gitlab: pipelines <id:ref:status,...>` line per change.
#
# Exit codes (ci-wait.sh's):
#   0  every pipeline passed   1  a pipeline failed or was canceled
#   2  usage error
#   3  tool error — glab non-zero, a hang past LIBRARIAN_CI_WAIT_POLL_TIMEOUT
#      (default 60 s per call), unparseable output, a missing field, an auth
#      error, an incomplete page chain, or no python3 >= 3.11. Fail loud: a tool
#      error is NEVER pending and never a pass.
#   8  checkpoint (L1-L2)  -> ask the human: cut short, or extend
#   9  stop: still pending at the ceiling
#
# Runtime: bash-3.2 clean, BSD-clean, coreutils via `command`; python3 >= 3.11
# for gitlab-pipelines.py (no bash fallback: parsing JSON in bash is the bug).
# `glab` is called by name so a test can stub it on PATH.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
TIMEOUT_HELPER="$SCRIPT_DIR/ci-wait-timeout.sh"
REDUCER="$SCRIPT_DIR/gitlab-pipelines.py"
# shellcheck source=./bounded-run.sh
. "$SCRIPT_DIR/bounded-run.sh"
# shellcheck source=./librarian-config-env.sh
. "$SCRIPT_DIR/librarian-config-env.sh" || exit 3

POLL_TIMEOUT_SECS="${LIBRARIAN_CI_WAIT_POLL_TIMEOUT:-60}"
PAGE_SIZE="${LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE:-100}"
MAX_PAGES="${LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES:-10}"

USAGE="Usage: ci-wait-gitlab.sh <mr-iid> --level L [--expect-head SHA]
       ci-wait-gitlab.sh --sha SHA --level L
         [--elapsed-min N] [--extensions-used K] [--interval S]
env: LIBRARIAN_CI_WAIT_TIMEOUT, LIBRARIAN_CI_WAIT_MAX_EXTENSIONS
     (read by ci-wait-timeout.sh), LIBRARIAN_CI_WAIT_POLL_TIMEOUT,
     LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE, LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES"

die_usage() {
    command printf 'ci-wait-gitlab: %s\n%s\n' "$1" "$USAGE" >&2
    exit 2
}

# die_tool MSG — exit 3. Every unreadable answer ends here, never at pending.
die_tool() {
    command printf 'ci-wait-gitlab: %s\n' "$1" >&2
    exit 3
}

is_nonneg_int() {
    case "$1" in
        '' | *[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

is_sha() {
    case "$1" in
        '' | *[!0-9a-f]*) return 1 ;;
    esac
    [ "${#1}" -eq 40 ]
}

# --- Arguments -----------------------------------------------------------------
mr=""
sha=""
sha_set=0
level=""
carried_min="0"
ext_used="0"
interval="30"
expect_head=""
expect_head_set=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --level | --elapsed-min | --extensions-used | --interval | --sha | --expect-head)
            [ "$#" -ge 2 ] || die_usage "$1 needs a value"
            case "$1" in
                --level) level="$2" ;;
                --elapsed-min) carried_min="$2" ;;
                --extensions-used) ext_used="$2" ;;
                --interval) interval="$2" ;;
                --sha)
                    sha="$2"
                    sha_set=1
                    ;;
                --expect-head)
                    expect_head="$2"
                    expect_head_set=1
                    ;;
            esac
            shift 2
            ;;
        -h | --help)
            command printf '%s\n' "$USAGE"
            exit 0
            ;;
        -*) die_usage "unknown flag '$1'" ;;
        *)
            [ -z "$mr" ] || die_usage "unexpected argument '$1'"
            mr="$1"
            shift
            ;;
    esac
done

# An explicitly passed but EMPTY value is a failed substitution, not an opt-out.
if [ "$sha_set" = 1 ]; then
    [ -z "$mr" ] || die_usage "pass an MR iid or --sha, not both"
    is_sha "$sha" || die_usage "--sha must be a full 40-char lowercase hex SHA, got '$sha'"
    [ "$expect_head_set" = 0 ] || die_usage "--expect-head applies to MR mode; --sha already pins the commit"
else
    [ -n "$mr" ] || die_usage "needs an MR iid or --sha SHA"
    is_nonneg_int "$mr" || die_usage "MR iid must be a number, got '$mr'"
fi
[ -n "$level" ] || die_usage "needs --level L"
is_nonneg_int "$carried_min" || die_usage "--elapsed-min must be a non-negative integer, got '$carried_min'"
is_nonneg_int "$ext_used" || die_usage "--extensions-used must be a non-negative integer, got '$ext_used'"
is_nonneg_int "$interval" || die_usage "--interval must be a non-negative integer, got '$interval'"
[ "$expect_head_set" = 0 ] || is_sha "$expect_head" ||
    die_usage "--expect-head must be a full 40-char lowercase hex SHA, got '$expect_head'"
for v in "$POLL_TIMEOUT_SECS" "$PAGE_SIZE" "$MAX_PAGES"; do
    is_nonneg_int "$v" && [ "$v" -gt 0 ] ||
        die_usage "LIBRARIAN_CI_WAIT_POLL_TIMEOUT / _GITLAB_PAGE_SIZE / _GITLAB_MAX_PAGES must be positive integers, got '$v'"
done
# GitLab silently caps per_page at 100. A larger value would make every page
# look short (rows < PAGE_SIZE), so page 1 would read as the WHOLE list — a
# truncated read accepted as complete, the exact failure paging exists to stop.
[ "$PAGE_SIZE" -le 100 ] ||
    die_usage "LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE must be 1-100 (GitLab caps per_page at 100), got '$PAGE_SIZE'"
# --level is validated by ci-wait-timeout.sh, the one owner of that rule.

# --- Runtime -------------------------------------------------------------------
bounded_run_available ||
    die_tool "cannot bound glab calls on this host (bounded_run unavailable)"
[ -f "$REDUCER" ] || die_tool "missing $REDUCER — the plugin install is incomplete"
command -v python3 >/dev/null 2>&1 ||
    die_tool "python3 not found; the GitLab waiter parses glab JSON with Python 3.11+ (macOS: brew install python@3.11)"
python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null ||
    die_tool "python3 is older than 3.11; refusing to guess at glab's JSON (macOS: brew install python@3.11)"
command -v glab >/dev/null 2>&1 || die_tool "glab not found on PATH"

WORK="$(command mktemp -d 2>/dev/null)" || die_tool "mktemp failed"
trap 'command rm -rf "$WORK"' EXIT

# reducer ARGS… — run gitlab-pipelines.py isolated (-I), so no file in the
# caller's cwd can shadow a stdlib import. Its own stderr passes through.
reducer() {
    python3 -I "$REDUCER" "$@"
}

# glab_capture OUT ERR ARGS… — glab with stdout and stderr in SEPARATE files.
# Capturing inside the subject puts each stream in its own file, so glab's
# stderr warnings never reach the JSON the reducer parses (#1424's shape), and
# bounded_run's own relay, discarded by glab_get, carries nothing it needs.
glab_capture() {
    local out="$1" err="$2"
    shift 2
    glab "$@" >"$out" 2>"$err"
}

# glab_get ENDPOINT OUT — one bounded `glab api` read into OUT. Any failure is
# exit 3 with glab's own words on stderr: a non-zero answer, an auth refusal and
# a hang are all "could not read", never "not finished yet".
glab_get() {
    local rc=0 err="$2.err"
    bounded_run "$POLL_TIMEOUT_SECS" glab_capture "$2" "$err" api "$1" >/dev/null 2>&1 || rc=$?
    [ "$rc" -ne 124 ] ||
        die_tool "glab api $1 gave no answer within ${POLL_TIMEOUT_SECS}s (LIBRARIAN_CI_WAIT_POLL_TIMEOUT)"
    if [ "$rc" -ne 0 ]; then
        command printf 'ci-wait-gitlab: glab api %s failed (exit %s):\n' "$1" "$rc" >&2
        [ ! -s "$err" ] || command cat "$err" >&2
        exit 3
    fi
}

# val <key> <text> — the value of a `key=value` line. Pure bash.
val() {
    local line
    while IFS= read -r line; do
        case "$line" in
            "$1="*)
                command printf '%s' "${line#"$1"=}"
                return 0
                ;;
        esac
    done <<EOF
$2
EOF
    return 1
}

# fetch_chain NAME ENDPOINT — read every page of one list endpoint; prints the
# comma-joined page files for `reduce --chain`. Stops at the first short page or
# at MAX_PAGES; whether the chain is COMPLETE is the reducer's call (exit 3 when
# the cap is hit), so the rule lives in tested code, not here.
fetch_chain() {
    local name="$1" endpoint="$2" n=1 f files="" rows sep="?"
    case "$endpoint" in *'?'*) sep="&" ;; esac
    while :; do
        f="$WORK/$name.$n.json"
        glab_get "$endpoint${sep}per_page=$PAGE_SIZE&page=$n" "$f"
        rows="$(reducer rows --page-size "$PAGE_SIZE" "$f")" || exit 3
        files="$files${files:+,}$f"
        [ "$(val full "$rows" || true)" = 1 ] || break
        [ "$n" -lt "$MAX_PAGES" ] || break
        n=$((n + 1))
    done
    command printf '%s' "$files"
}

# poll — one read. Prints the reducer's key=value block plus `head=`.
poll() {
    # Runs inside `$(poll) || exit 3`, where set -e is OFF: every step that can
    # fail carries its own explicit exit, and a chain is captured into a plain
    # variable first — a failed substitution inside an array literal is lost.
    local cur chain chains=() mr_json polled merge_sha commit_json ties=() mr_flag=()
    if [ -n "$mr" ]; then
        mr_flag=(--mr "$mr")
        mr_json="$WORK/mr.json"
        glab_get "projects/:id/merge_requests/$mr" "$mr_json"
        cur="$(reducer head "$mr_json")" || exit 3
        cur="$(val sha "$cur")" || die_tool "reducer printed no sha for MR !$mr"
        chain="$(fetch_chain mrp "projects/:id/merge_requests/$mr/pipelines")" || exit 3
        chains=(--chain "$chain")
        # The reducer names each merge commit to read, and says when to stop.
        while :; do
            merge_sha="$(reducer merge-ref --mr "$mr" --sha "$cur" --page-size "$PAGE_SIZE" \
                --max-pages "$MAX_PAGES" --chain "$chain" ${ties[@]+"${ties[@]}"})" || exit 3
            merge_sha="$(val merge_sha "$merge_sha")" ||
                die_tool "reducer printed no merge_sha for MR !$mr"
            [ "$merge_sha" != - ] || break
            # A commit never changes, so one read per sha serves every poll. A
            # failed read exits the waiter, so a partial file is never reused.
            commit_json="$WORK/commit.$merge_sha.json"
            [ -e "$commit_json" ] ||
                glab_get "projects/:id/repository/commits/$merge_sha" "$commit_json"
            ties+=(--merge-commit "$merge_sha:$commit_json")
        done
        chains+=(${ties[@]+"${ties[@]}"})
    else
        cur="$sha"
    fi
    chain="$(fetch_chain shap "projects/:id/pipelines?sha=$cur")" || exit 3
    chains+=(--chain "$chain")
    polled="$(reducer reduce --sha "$cur" ${mr_flag[@]+"${mr_flag[@]}"} --page-size "$PAGE_SIZE" \
        --max-pages "$MAX_PAGES" "${chains[@]}")" || exit 3
    command printf '%s\nhead=%s\n' "$polled" "$cur"
}

emit() {
    command printf 'result=%s\nverdict=%s\nelapsed_min=%s\nextensions_used=%s\nceiling_min=%s\nhead=%s\npipelines=%s\n' \
        "$1" "$verdict" "$elapsed" "$ext_used" "$ceiling" "$head" "$count"
}

# --- Loop -----------------------------------------------------------------------
[ -z "$mr" ] || [ -n "$expect_head" ] || command printf '%s\n' "ci-wait-gitlab: warning: no --expect-head, so this result is not pinned to a pushed SHA — a just-pushed MR can still name the previous commit (#1271)" >&2

start="$(command date +%s)"
verdict="-"
elapsed="$carried_min"
ceiling="-"
head="-"
count="0"
last_summary=""
head_noted=0

while :; do
    # A `$( )` swallows an `exit` inside it, so poll's exit 3 is re-raised here.
    polled="$(poll)" || exit 3
    state="$(val result "$polled")" || die_tool "reducer printed no result"
    head="$(val head "$polled")" || die_tool "poll printed no head"
    count="$(val pipelines "$polled" || true)"
    summary="$(val summary "$polled" || true)"
    if [ "$summary" != "$last_summary" ]; then
        command printf 'ci-wait-gitlab: pipelines %s (head %s)\n' "$summary" "$head" >&2
        last_summary="$summary"
    fi
    if [ -n "$expect_head" ] && [ "$head" != "$expect_head" ]; then
        state="pending"
        [ "$head_noted" = 1 ] || command printf 'ci-wait-gitlab: MR head is %s, not the expected %s — waiting for it to catch up\n' "$head" "$expect_head" >&2
        head_noted=1
    fi
    now="$(command date +%s)"
    elapsed=$((carried_min + (now - start) / 60))

    case "$state" in
        pass)
            emit pass
            exit 0
            ;;
        fail)
            emit fail
            exit 1
            ;;
        pending) ;;
        *) die_tool "reducer printed an unknown result: $state" ;;
    esac

    hrc=0
    decision="$("$TIMEOUT_HELPER" check --elapsed-min "$elapsed" \
        --level "$level" --extensions-used "$ext_used" 2>&1)" || hrc=$?
    if [ "$hrc" -ne 0 ]; then
        command printf 'ci-wait-gitlab: ci-wait-timeout.sh refused (exit %s):\n%s\n' "$hrc" "$decision" >&2
        [ "$hrc" -eq 2 ] && exit 2
        exit 3
    fi
    verdict="$(val verdict "$decision" || true)"
    ceiling="$(val ceiling_min "$decision" || true)"
    new_ext="$(val extensions_used "$decision" || true)"

    case "$verdict" in
        continue) ;;
        extend)
            is_nonneg_int "$new_ext" ||
                die_tool "extend without a numeric extensions_used: $decision"
            ext_used="$new_ext"
            ;;
        checkpoint)
            emit pending
            exit 8
            ;;
        stop)
            emit pending
            exit 9
            ;;
        *) die_tool "unknown verdict from ci-wait-timeout.sh: $decision" ;;
    esac

    command sleep "$interval"
done
