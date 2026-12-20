#!/usr/bin/env bash
# Coverage for plugins/workflow/scripts/merge-queue.sh (issue #1277).
#
# merge-queue.sh is what lets an L3-L4 ship recover from "the base moved" without
# an operator, and what stops parallel golems racing each other's merges. What a
# regression here costs is the #1277 incident shape (four lost rebase+CI cycles)
# or worse — a lock that LOOKS held but serializes nothing. So this gate pins:
#
#   1. classify — only a genuine moved base reads `behind`; an unreadable or
#      not-yet-computed answer is `unknown`, never retried on a guess;
#   2. native — a failed probe answers `none` (fall back to our lock: the safe
#      direction);
#   3. the lock — and above all the OWNER PID: `acquire` is a short-lived
#      process, so recording its own $$ would let the next golem reap the lock
#      the instant acquire returned. test_lock_survives_acquirer_exit is the
#      operator-requested pin; it was mutation-checked by changing the recorded
#      pid to the script's $$ (the case then fails: the second acquire reaps
#      and wins);
#   4. rebase — a LOCAL rebase, pushed with a lease pinned to the pre-rebase
#      SHA; conflict aborts cleanly; a rebase that would drop signatures pushes
#      nothing;
#   5. arm — the armed state is READ BACK, with one re-arm on a false read;
#   6. no server-side rebase is ever issued (AC5).
#
# gh/glab (and, in the ancestry case, ps) are PATH stubs; git is real, in
# throwaway repos with global/system config isolated. bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MQ="$REPO_ROOT/plugins/workflow/scripts/merge-queue.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "merge-queue.sh (#1277)"

if ! command -v jq >/dev/null 2>&1; then
    echo "jq not found — the gh stub evaluates the script's own --jq with it" >&2
    exit 77
fi
# Probe that python3 RUNS, not just resolves: base macOS ships a /usr/bin/python3
# shim that is on PATH but unusable without the Xcode CLT.
if ! command -v python3 >/dev/null 2>&1 || ! python3 -c 'import json' >/dev/null 2>&1; then
    echo "no usable python3 — the glab stub checks its fixtures with it (tests/lib/glab-fields.sh)" >&2
    exit 77
fi

SB="$(command mktemp -d)"
trap 'command rm -rf "$SB"' EXIT
STUB_BIN="$SB/bin"
command mkdir -p "$STUB_BIN"

# Isolate git from the developer's config and from any inherited repo env.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
export GIT_CONFIG_GLOBAL="$SB/gitconfig" GIT_CONFIG_NOSYSTEM=1
command cat >"$GIT_CONFIG_GLOBAL" <<'EOF'
[user]
    name = mq-test
    email = mq@test.invalid
[commit]
    gpgsign = false
[init]
    defaultBranch = main
[advice]
    detachedHead = false
EOF

# pop_line <file> — print the first line; drop it unless it is the last one
# (so the final state repeats forever, like ci-wait's stub).
command cat >"$STUB_BIN/_pop" <<'STUB'
#!/usr/bin/env bash
f="$1"
[ -f "$f" ] || exit 1
first="$(head -n 1 "$f")"
if [ "$(wc -l <"$f" | tr -d ' ')" -gt 1 ]; then
    tail -n +2 "$f" >"$f.next" && mv "$f.next" "$f"
fi
printf '%s\n' "$first"
STUB

# gh stub. Logs every call. `--jq` expressions are evaluated with real jq
# against canned JSON, so the script's own projection is what runs.
#
# `pr view --json` REJECTS any field real gh does not list, exactly as gh does
# ("Unknown JSON field", exit 1). #1277's stub answered an invented
# `isInMergeQueue` field, so every GitHub arm passed offline while it could
# never succeed live (#1316). GH_PR_VIEW_FIELDS is gh 2.106's `--json` list
# verbatim; a field the script needs that is missing here is the bug report.
command cat >"$STUB_BIN/gh" <<'STUB'
#!/usr/bin/env bash
sb="${MQ_SB:?}"
printf '%s\n' "$*" >>"$sb/gh.log"
GH_PR_VIEW_FIELDS=" additions assignees author autoMergeRequest baseRefName baseRefOid body changedFiles closed closedAt closingIssuesReferences comments commits createdAt deletions files fullDatabaseId headRefName headRefOid headRepository headRepositoryOwner id isCrossRepository isDraft labels latestReviews maintainerCanModify mergeCommit mergeStateStatus mergeable mergedAt mergedBy milestone number potentialMergeCommit projectCards projectItems reactionGroups reviewDecision reviewRequests reviews state statusCheckRollup title updatedAt url "
jqexpr=""
fields=""
prev=""
for a in "$@"; do
    [ "$prev" = "--jq" ] && jqexpr="$a"
    [ "$prev" = "--json" ] && fields="$a"
    prev="$a"
done
case "$1 $2" in
    "pr view")
        for f in $(printf '%s' "$fields" | tr ',' ' '); do
            case "$GH_PR_VIEW_FIELDS" in
                *" $f "*) ;;
                *)
                    printf 'Unknown JSON field: "%s"\n' "$f" >&2
                    exit 1
                    ;;
            esac
        done
        [ -f "$sb/gh_fail" ] && exit 1
        # gh_fail_after: N successful `pr view` reads, then every later one
        # fails — a forge error PART-WAY through a re-read loop.
        if [ -f "$sb/gh_fail_after" ]; then
            n="$(cat "$sb/gh_fail_after")"
            [ "$n" -le 0 ] && exit 1
            printf '%s\n' "$((n - 1))" >"$sb/gh_fail_after"
        fi
        if [ -f "$sb/gh_pr_seq" ]; then
            src="$("$sb/bin/_pop" "$sb/gh_pr_seq")" || exit 1
        else
            src="$(cat "$sb/gh_pr_json")"
        fi
        printf '%s' "$src" | jq -r "$jqexpr"
        ;;
    "pr merge") exit 0 ;;
    "repo view")
        [ -f "$sb/repo_view_fail" ] && exit 1
        # repo_view_out: a successful answer with arbitrary content (e.g. a
        # slash-less slug) — the zero-exit-but-unusable shape.
        if [ -f "$sb/repo_view_out" ]; then cat "$sb/repo_view_out"; else printf 'acme/widgets\n'; fi
        ;;
    "api graphql")
        [ -f "$sb/graphql_fail" ] && exit 1
        case "$*" in
            # the arm read-back's pullRequest query pops one state per call
            *pullRequest*) src="$("$sb/bin/_pop" "$sb/arm_states")" || exit 1 ;;
            *) src="$(cat "$sb/graphql_json")" ;;
        esac
        printf '%s' "$src" | jq -r "$jqexpr"
        ;;
    *) exit 1 ;;
esac
STUB

# glab stub: `api projects/:id/merge_requests/N` pops $SB/glab_mr (one JSON per
# line), `api projects/:id` reads $SB/glab_project, `mr merge` just logs.
#
# Each answer is checked against tests/lib/glab-api-fields.tsv by the shared
# tests/lib/glab-fields.sh before it is served (#1479, as #1324 did for
# ci-wait-gitlab): a fixture key real GitLab does not return is REFUSED — exit 1
# plus a line in $SB/field-violations. reset_logs never clears that file and
# assert_no_field_violations reads it, so a refusal cannot be what makes a
# failure-expecting case (exit 3, probe=failed) pass. Only the cases that TEST
# the refusal set MQ_VIOLATIONS, routing their expected lines to a private file
# so they never touch (and so never wipe) the shared one.
command cat >"$STUB_BIN/glab" <<'STUB'
#!/usr/bin/env bash
sb="${MQ_SB:?}"
viol="${MQ_VIOLATIONS:-$sb/field-violations}"
printf '%s\n' "$*" >>"$sb/glab.log"
# serve EP SRC — check SRC's keys against EP's measured row, then print it.
serve() {
    # An unset/unreadable lib is a recorded crash too — a bare `:?` would exit 1,
    # which merge-queue.sh reads as an ordinary glab failure.
    [ -r "${MQ_FIELDS_LIB:-}" ] || {
        echo "$1 [-]: <field check crashed> MQ_FIELDS_LIB unset or unreadable" >>"$viol"
        echo "stub: MQ_FIELDS_LIB unset or unreadable" >&2
        exit 70
    }
    # shellcheck source=tests/lib/glab-fields.sh
    . "$MQ_FIELDS_LIB"
    local kind bad
    kind="$(glab_field_kind "$1")"
    bad="$(glab_field_check "${MQ_FIELDS:?}" "$kind" "$2")" || {
        echo "$1 [$kind]: <field check crashed>" >>"$viol"
        echo "stub: field check crashed for $1" >&2
        exit 70
    }
    if [ -n "$bad" ]; then
        echo "$1 [$kind]: $bad" >>"$viol"
        echo "stub: field(s) '$bad' not returned by real GitLab for $kind (tests/lib/glab-api-fields.tsv)" >&2
        exit 1
    fi
    cat "$2"
}
case "$1 $2" in
    "api projects/:id/merge_requests/"*)
        "$sb/bin/_pop" "$sb/glab_mr" >"$sb/glab_mr.served" || exit 1
        serve "$2" "$sb/glab_mr.served"
        ;;
    "api projects/:id")
        [ -f "$sb/glab_project" ] || exit 1
        serve "$2" "$sb/glab_project"
        ;;
    "mr merge") exit 0 ;;
    *) exit 1 ;;
esac
STUB
# sleep stub: logs its argument, then execs the real sleep (same pid, so the
# lock tests' `sleep 30 &` owner pids are unaffected). With MQ_SLEEP_NOEXEC=1
# it only logs, so a test can configure a NON-zero interval and assert that
# exact value reached $SLEEP without waiting for it.
command cat >"$STUB_BIN/sleep" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${MQ_SB:?}/sleep.log"
[ "${MQ_SLEEP_NOEXEC:-}" = 1 ] && exit 0
for d in /bin /usr/bin; do
    [ -x "$d/sleep" ] && exec "$d/sleep" "$@"
done
exit 1
STUB
command chmod +x "$STUB_BIN"/*

export MQ_SB="$SB"
export MQ_FIELDS="$SCRIPT_DIR/lib/glab-api-fields.tsv"
export MQ_FIELDS_LIB="$SCRIPT_DIR/lib/glab-fields.sh"
# No real sleeping between UNKNOWN re-reads; the poll COUNT is still asserted.
export MERGE_QUEUE_UNKNOWN_SLEEP=0
export PATH="$STUB_BIN:$PATH"

reset_logs() {
    command rm -f "$SB/gh.log" "$SB/glab.log" "$SB/gh_fail" "$SB/graphql_fail" \
        "$SB/glab_project" "$SB/gh_pr_seq" "$SB/repo_view_fail" "$SB/sleep.log" \
        "$SB/repo_view_out" "$SB/gh_fail_after"
    : >"$SB/gh.log"
    : >"$SB/glab.log"
}

mq() { "$MQ" "$@"; }

# assert_no_field_violations — no glab fixture served since the last call
# carried a key real GitLab does not return (#1479). reset_logs never clears the
# file and nothing else truncates it, so a case that forgets this call is still
# caught by the next caller (and by the suite's last case); the call then
# consumes the file, so one leak fails one case rather than every case after it.
assert_no_field_violations() {
    assert_equals "" "$(command cat "$SB/field-violations" 2>/dev/null)" \
        "every glab fixture served only fields real GitLab returns"
    : >"$SB/field-violations"
}

# kv <output> <key> — the value of key= in key=value output.
kv() {
    printf '%s\n' "$1" | command awk -F= -v k="$2" '$1 == k { sub(/^[^=]*=/, ""); print; exit }'
}

# ---------------------------------------------------------------------------
# 1. classify
# ---------------------------------------------------------------------------

gh_classify() {
    printf '{"state":"%s","mergeStateStatus":"%s","mergeable":"%s"}' "$1" "$2" "$3" >"$SB/gh_pr_json"
    mq classify 7 --platform github
}

test_classify_github() {
    reset_logs
    local out
    out="$(gh_classify OPEN BEHIND MERGEABLE)"
    assert_equals behind "$(kv "$out" state)" "GitHub BEHIND -> behind"
    assert_equals 3 "$(kv "$out" max_attempts)" "classify carries the attempt cap"
    out="$(gh_classify OPEN DIRTY CONFLICTING)"
    assert_equals conflict "$(kv "$out" state)" "DIRTY/CONFLICTING -> conflict"
    # A conflict outranks BEHIND: rebasing a conflicting branch cannot succeed.
    out="$(gh_classify OPEN BEHIND CONFLICTING)"
    assert_equals conflict "$(kv "$out" state)" "BEHIND + CONFLICTING -> conflict, not behind"
    out="$(gh_classify MERGED CLEAN MERGEABLE)"
    assert_equals merged "$(kv "$out" state)" "MERGED -> merged"
    out="$(gh_classify OPEN BLOCKED MERGEABLE)"
    assert_equals blocked "$(kv "$out" state)" "BLOCKED -> blocked (needs a human)"
    out="$(gh_classify OPEN UNKNOWN UNKNOWN)"
    assert_equals unknown "$(kv "$out" state)" "not-yet-computed -> unknown, never behind"
    assert_equals 3 "$(kv "$out" unknown_polls)" "but only after the bounded re-reads ran out"
    out="$(gh_classify OPEN CLEAN MERGEABLE)"
    assert_equals clean "$(kv "$out" state)" "CLEAN -> clean"
}

# #1316, measured live: the first read after a sibling's merge answered
# OPEN/UNKNOWN/UNKNOWN and one 3s later OPEN/BEHIND/MERGEABLE. The re-read is
# what turns that into a retry instead of a dead-end.
test_classify_rereads_lazy_unknown() {
    reset_logs
    local out
    printf '%s\n' '{"state":"OPEN","mergeStateStatus":"UNKNOWN","mergeable":"UNKNOWN"}' \
        '{"state":"OPEN","mergeStateStatus":"UNKNOWN","mergeable":"UNKNOWN"}' \
        '{"state":"OPEN","mergeStateStatus":"BEHIND","mergeable":"MERGEABLE"}' >"$SB/gh_pr_seq"
    out="$(mq classify 7 --platform github)"
    assert_equals behind "$(kv "$out" state)" "UNKNOWN that settles to BEHIND -> behind"
    assert_equals 2 "$(kv "$out" unknown_polls)" "after two re-reads"
    assert_equals OPEN/BEHIND/MERGEABLE "$(kv "$out" raw)" "raw is the settled read, not the first"
    assert_equals 2 "$(command grep -c . "$SB/sleep.log")" "one wait per re-read"

    # The configured interval itself must reach $SLEEP: with the suite-wide 0 a
    # hard-coded `sleep 0` would pass, so use a distinctive non-zero value.
    reset_logs
    printf '%s\n' '{"state":"OPEN","mergeStateStatus":"UNKNOWN","mergeable":"UNKNOWN"}' \
        '{"state":"OPEN","mergeStateStatus":"BEHIND","mergeable":"MERGEABLE"}' >"$SB/gh_pr_seq"
    out="$(MQ_SLEEP_NOEXEC=1 MERGE_QUEUE_UNKNOWN_SLEEP=7 mq classify 7 --platform github)"
    assert_equals behind "$(kv "$out" state)" "settles to behind"
    assert_equals 7 "$(command paste -sd' ' "$SB/sleep.log")" \
        "the wait is exactly MERGE_QUEUE_UNKNOWN_SLEEP (7), passed to \$SLEEP"

    reset_logs
    printf '%s\n' '{"state":"OPEN","mergeStateStatus":"UNKNOWN","mergeable":"UNKNOWN"}' \
        '{"state":"OPEN","mergeStateStatus":"BEHIND","mergeable":"MERGEABLE"}' >"$SB/gh_pr_seq"
    out="$(MERGE_QUEUE_UNKNOWN_POLLS=0 mq classify 7 --platform github)"
    assert_equals unknown "$(kv "$out" state)" "polls=0 disables the re-read"
    assert_equals 1 "$(command grep -c '^pr view 7' "$SB/gh.log")" "and reads exactly once"

    # A MERGED PR reports UNKNOWN too (seen live) — that is an answer, not a wait.
    reset_logs
    out="$(gh_classify MERGED UNKNOWN UNKNOWN)"
    assert_equals merged "$(kv "$out" state)" "MERGED/UNKNOWN -> merged"
    assert_equals 0 "$(kv "$out" unknown_polls)" "with no re-read"
    reset_logs
    out="$(gh_classify CLOSED UNKNOWN UNKNOWN)"
    assert_equals blocked "$(kv "$out" state)" "CLOSED/UNKNOWN -> blocked"
    assert_equals 0 "$(kv "$out" unknown_polls)" "only OPEN+UNKNOWN is re-read"

    # Each poison case seeds its OWN healthy fixture (an OPEN/UNKNOWN read that
    # would otherwise poll and succeed) and asserts the diagnostic naming the
    # tunable — exit 2 alone could come from leftover state on another route.
    local rc=0 err
    poison_case() {
        reset_logs
        printf '%s\n' '{"state":"OPEN","mergeStateStatus":"UNKNOWN","mergeable":"UNKNOWN"}' \
            '{"state":"OPEN","mergeStateStatus":"BEHIND","mergeable":"MERGEABLE"}' >"$SB/gh_pr_seq"
        rc=0
        err="$(env "$1=$2" "$MQ" classify 7 --platform github 2>&1 >/dev/null)" || rc=$?
    }
    poison_case MERGE_QUEUE_UNKNOWN_POLLS x
    assert_exit 2 "$rc" "a poisoned poll count fails loud"
    assert_contains "$err" "MERGE_QUEUE_UNKNOWN_POLLS must be a non-negative integer" \
        "and names the poisoned tunable"
    assert_equals 0 "$(command grep -c '^pr view' "$SB/gh.log")" "before reading the forge at all"
    # A forge error on a RE-read is still a forge error: exit 3 with no
    # verdict, never the previous read's answer or a fallback `unknown`.
    reset_logs
    printf '%s\n' '{"state":"OPEN","mergeStateStatus":"UNKNOWN","mergeable":"UNKNOWN"}' >"$SB/gh_pr_seq"
    printf '1\n' >"$SB/gh_fail_after"
    rc=0
    out="$(mq classify 7 --platform github 2>/dev/null)" || rc=$?
    assert_exit 3 "$rc" "a gh failure mid-re-read fails loud"
    assert_equals "" "$(kv "$out" state)" "and prints no state= verdict"

    poison_case MERGE_QUEUE_UNKNOWN_SLEEP 3s
    assert_exit 2 "$rc" "a poisoned poll interval fails loud"
    assert_contains "$err" "MERGE_QUEUE_UNKNOWN_SLEEP must be a non-negative integer" \
        "and names the poisoned tunable"
    assert_equals 0 "$(command grep -c '^pr view' "$SB/gh.log")" "before reading the forge at all"
}

test_classify_fails_loud() {
    reset_logs
    : >"$SB/gh_fail"
    local rc=0
    mq classify 7 --platform github >/dev/null 2>&1 || rc=$?
    assert_exit 3 "$rc" "a gh failure is exit 3, never a state"
    rc=0
    mq classify abc --platform github >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "a non-numeric PR is a usage error"
    rc=0
    MERGE_QUEUE_MAX_ATTEMPTS=x mq classify 7 --platform github >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "a poisoned tunable fails loud"
}

test_classify_gitlab() {
    reset_logs
    local out dms
    for dms in need_rebase conflict checking mergeable ci_must_pass; do
        printf '{"iid":7,"state":"opened","detailed_merge_status":"%s"}\n' "$dms" >"$SB/glab_mr"
        out="$(mq classify 7 --platform gitlab)"
        case "$dms" in
            need_rebase) assert_equals behind "$(kv "$out" state)" "need_rebase -> behind" ;;
            conflict) assert_equals conflict "$(kv "$out" state)" "conflict -> conflict" ;;
            checking) assert_equals unknown "$(kv "$out" state)" "checking -> unknown" ;;
            mergeable) assert_equals clean "$(kv "$out" state)" "mergeable -> clean" ;;
            ci_must_pass) assert_equals blocked "$(kv "$out" state)" "ci_must_pass -> blocked" ;;
        esac
    done
    printf '{"iid":7,"state":"merged","detailed_merge_status":"not_open"}\n' >"$SB/glab_mr"
    out="$(mq classify 7 --platform gitlab)"
    assert_equals merged "$(kv "$out" state)" "GitLab merged -> merged"
    assert_no_field_violations
}

# ---------------------------------------------------------------------------
# 2. native
# ---------------------------------------------------------------------------

test_native_queue_detection() {
    reset_logs
    local out
    printf '{"data":{"repository":{"mergeQueue":{"id":"MQ_1"}}}}' >"$SB/graphql_json"
    out="$(mq native main --platform github)"
    assert_equals github-merge-queue "$(kv "$out" native)" "a mergeQueue id -> github-merge-queue"
    printf '{"data":{"repository":{"mergeQueue":null}}}' >"$SB/graphql_json"
    out="$(mq native main --platform github)"
    assert_equals none "$(kv "$out" native)" "null mergeQueue -> none"
    assert_equals ok "$(kv "$out" probe)" "a readable null is probe=ok"
    : >"$SB/graphql_fail"
    out="$(mq native main --platform github)"
    assert_equals none "$(kv "$out" native)" "a failed probe -> none (safe fallback to the lock)"
    assert_equals failed "$(kv "$out" probe)" "and says the probe failed"

    printf '{"id":1,"merge_trains_enabled": true}' >"$SB/glab_project"
    out="$(mq native main --platform gitlab)"
    assert_equals gitlab-merge-train "$(kv "$out" native)" "merge_trains_enabled -> train"
    printf '{"id":1,"merge_trains_enabled":false}' >"$SB/glab_project"
    out="$(mq native main --platform gitlab)"
    assert_equals none "$(kv "$out" native)" "trains disabled -> none"
    command rm -f "$SB/glab_project"
    out="$(mq native main --platform gitlab)"
    assert_equals failed "$(kv "$out" probe)" "GitLab probe failure -> probe=failed"
    assert_no_field_violations
}

# ---------------------------------------------------------------------------
# 3. the lock
# ---------------------------------------------------------------------------

new_lock() {
    command rm -rf "$SB/locks"
    command mkdir -p "$SB/locks"
    printf '%s' "$SB/locks/merge-queue.lock"
}

test_second_acquire_is_busy() {
    local L out rc=0
    L="$(new_lock)"
    out="$(mq acquire 10 --lock-dir "$L" --wait 0)"
    assert_equals acquired "$(kv "$out" lock)" "first acquire wins"
    out="$(mq acquire 11 --lock-dir "$L" --wait 0)" || rc=$?
    assert_exit 1 "$rc" "second acquire exits 1"
    assert_equals busy "$(kv "$out" lock)" "second acquire is busy"
    assert_equals 10 "$(kv "$out" holder)" "and names the holder"
}

# THE OPERATOR-REQUESTED PIN. The acquirer runs in a child process that exits
# before the second acquire. If the owner file held the child's (dead) pid, the
# second acquire would reap it and win — the defect. Run twice: under the real
# ps (an ancestor `claude` may exist when this runs inside a session) and under
# a ps stub that hides any `claude` ancestor (pid 0, age-only) — both must hold.
test_lock_survives_acquirer_exit() {
    local L out rc
    L="$(new_lock)"
    bash -c '"$1" acquire 20 --lock-dir "$2" --wait 0 >/dev/null' _ "$MQ" "$L"
    rc=0
    out="$(mq acquire 21 --lock-dir "$L" --wait 0)" || rc=$?
    assert_exit 1 "$rc" "real ps: the lock outlives the acquire process"
    assert_equals busy "$(kv "$out" lock)" "real ps: second acquire is still busy"
    assert_not_contains "$out" "reaped=" "real ps: nothing was reaped"

    L="$(new_lock)"
    PATH="$SB/noclaude:$PATH" bash -c '"$1" acquire 22 --lock-dir "$2" --wait 0 >/dev/null' _ "$MQ" "$L"
    assert_equals none "$(owner_of "$L" pid_source)" "no claude ancestor -> pid_source=none"
    assert_equals 0 "$(owner_of "$L" pid)" "and pid 0 (age-only reaping)"
    rc=0
    out="$(PATH="$SB/noclaude:$PATH" mq acquire 23 --lock-dir "$L" --wait 0)" || rc=$?
    assert_exit 1 "$rc" "no-claude ps: the lock outlives the acquire process"
    assert_not_contains "$out" "reaped=" "no-claude ps: nothing was reaped"
}

owner_of() {
    command awk -F= -v k="$2" '$1 == k { print $2; exit }' "$1/owner"
}

# ps stubs. `noclaude`: every comm is `bash` and every ppid is 1, so no claude
# ancestor exists; pid liveness still goes to the real ps. `fakeclaude`: any
# ppid is 424242, whose comm is `claude` and which reads as alive.
setup_ps_stubs() {
    local real
    real="$(command -v ps)"
    command mkdir -p "$SB/noclaude" "$SB/fakeclaude"
    command cat >"$SB/noclaude/ps" <<STUB
#!/usr/bin/env bash
case "\$2" in
    comm=) echo bash ;;
    ppid=) echo 1 ;;
    *) exec "$real" "\$@" ;;
esac
STUB
    command cat >"$SB/fakeclaude/ps" <<STUB
#!/usr/bin/env bash
pid="\$4"
case "\$2" in
    comm=) if [ "\$pid" = 424242 ]; then echo /usr/local/bin/claude; else echo bash; fi ;;
    ppid=) echo 424242 ;;
    pid=) if [ "\$pid" = 424242 ]; then echo 424242; else exec "$real" "\$@"; fi ;;
    *) exec "$real" "\$@" ;;
esac
STUB
    command chmod +x "$SB/noclaude/ps" "$SB/fakeclaude/ps"
}

test_owner_pid_is_the_claude_ancestor() {
    local L out
    L="$(new_lock)"
    out="$(PATH="$SB/fakeclaude:$PATH" mq acquire 30 --lock-dir "$L" --wait 0)"
    assert_equals 424242 "$(kv "$out" owner_pid)" "owner pid is the claude ancestor, not acquire's \$\$"
    assert_equals claude-ancestor "$(kv "$out" pid_source)" "and says where it came from"
}

test_dead_owner_pid_is_reaped() {
    local L out pid
    L="$(new_lock)"
    command sleep 30 &
    pid=$!
    mq acquire 40 --lock-dir "$L" --owner-pid "$pid" --wait 0 >/dev/null
    out="$(mq acquire 41 --lock-dir "$L" --wait 0 || true)"
    assert_equals busy "$(kv "$out" lock)" "a live --owner-pid holds the lock"
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    out="$(mq acquire 41 --lock-dir "$L" --wait 0)"
    assert_contains "$out" "reaped=dead-pid" "a dead owner pid is reaped"
    assert_equals acquired "$(kv "$out" lock)" "and the waiter acquires"
}

test_foreign_host_pid_is_not_reaped() {
    local L out
    L="$(new_lock)"
    command mkdir -p "$L"
    printf 'issue=50\npid=999999\npid_source=flag\nhost=some-other-host\nepoch=%s\n' "$(date +%s)" >"$L/owner"
    out="$(mq acquire 51 --lock-dir "$L" --wait 0 || true)"
    assert_equals busy "$(kv "$out" lock)" "a pid from another host says nothing about liveness here"
}

test_aged_lock_is_reaped() {
    local L out
    L="$(new_lock)"
    command mkdir -p "$L"
    printf 'issue=60\npid=0\npid_source=none\nhost=x\nepoch=%s\n' "$(($(date +%s) - 500))" >"$L/owner"
    out="$(MERGE_QUEUE_LOCK_MAX_AGE=1000 mq acquire 61 --lock-dir "$L" --wait 0 || true)"
    assert_equals busy "$(kv "$out" lock)" "within max age -> held"
    out="$(MERGE_QUEUE_LOCK_MAX_AGE=100 mq acquire 61 --lock-dir "$L" --wait 0)"
    assert_contains "$out" "reaped=age" "past max age -> reaped"
    assert_equals 61 "$(owner_of "$L" issue)" "and the new owner is recorded"
}

test_ownerless_lock_grace() {
    local L out
    L="$(new_lock)"
    command mkdir -p "$L"
    out="$(mq acquire 70 --lock-dir "$L" --wait 0 || true)"
    assert_equals busy "$(kv "$out" lock)" "a fresh owner-less lock is a writer mid-write: busy"
    command touch -t 202001010000 "$L"
    out="$(mq acquire 70 --lock-dir "$L" --wait 0)"
    assert_contains "$out" "reaped=no-owner" "an old owner-less lock is reaped"
}

test_release_and_reentry() {
    local L out rc=0 a b
    L="$(new_lock)"
    command sleep 30 &
    a=$!
    command sleep 30 &
    b=$!
    mq acquire 80 --lock-dir "$L" --owner-pid "$a" --wait 0 >/dev/null
    out="$(mq acquire 80 --lock-dir "$L" --owner-pid "$a" --wait 0)"
    assert_equals true "$(kv "$out" reentrant)" "the holder re-acquiring is re-entrant"
    out="$(mq release 81 --lock-dir "$L" --owner-pid "$a")" || rc=$?
    assert_exit 1 "$rc" "a non-owner release exits 1"
    assert_equals refused "$(kv "$out" released)" "a non-owner release is refused"
    [ -d "$L" ] && assert_true true "lock still present" || _fail "non-owner release removed the lock"
    # A peer session on the SAME issue must not drop the live holder's lock.
    rc=0
    out="$(mq release 80 --lock-dir "$L" --owner-pid "$b")" || rc=$?
    assert_exit 1 "$rc" "same issue, different owner pid -> release refused"
    assert_equals owner-pid-mismatch "$(kv "$out" reason)" "and says why"
    [ -d "$L" ] && assert_true true "lock survives the peer" || _fail "a same-issue peer released a live lock"
    out="$(mq release 80 --lock-dir "$L" --owner-pid "$a")"
    assert_equals true "$(kv "$out" released)" "the owner releases"
    out="$(mq release 80 --lock-dir "$L" --owner-pid "$a")"
    assert_equals absent "$(kv "$out" released)" "a second release is idempotent"
    kill "$a" "$b" 2>/dev/null || true
    wait "$a" "$b" 2>/dev/null || true
    rc=0
    mq acquire 82 --lock-dir "$L" --owner-pid 999999 >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "a dead --owner-pid is refused up front"
}

# Every worktree of a repo must resolve the SAME lock, or each golem would hold
# a private lock and nothing would serialize.
test_worktrees_share_one_lock() {
    local r out1 out2
    r="$SB/wtrepo"
    command rm -rf "$r"
    git init -q "$r"
    git -C "$r" commit -q --allow-empty -m root
    git -C "$r" worktree add -q "$r/.worktrees/issue-9" -b feature/issue-9
    out1="$(cd "$r" && mq status)"
    out2="$(cd "$r/.worktrees/issue-9" && mq acquire 9 --wait 0)"
    assert_equals "$(kv "$out1" path)" "$(kv "$out2" path)" "main checkout and worktree resolve one lock path"
    out1="$(cd "$r" && mq status)"
    assert_equals held "$(kv "$out1" lock)" "the main checkout sees the worktree's lock"
    assert_equals 9 "$(kv "$out1" holder)" "naming the worktree's issue"
}

# The waiting path is the actual serialization: a waiter blocks, then wins once
# the holder releases. And a bounded wait that never frees ends busy.
test_waiter_acquires_after_release() {
    local L out rc=0
    L="$(new_lock)"
    mq acquire 90 --lock-dir "$L" --wait 0 >/dev/null
    mq acquire 91 --lock-dir "$L" --wait 20 --poll 1 >"$SB/waiter.out" 2>&1 &
    local wpid=$!
    command sleep 2
    mq release 90 --lock-dir "$L" >/dev/null
    wait "$wpid" || rc=$?
    out="$(command cat "$SB/waiter.out")"
    assert_exit 0 "$rc" "the waiter exits 0"
    assert_equals acquired "$(kv "$out" lock)" "the waiter acquires after the holder releases"
    assert_equals 91 "$(owner_of "$L" issue)" "and is recorded as owner"
    rc=0
    out="$(mq acquire 92 --lock-dir "$L" --wait 2 --poll 1)" || rc=$?
    assert_exit 1 "$rc" "a bounded wait on a held lock ends busy"
    assert_equals busy "$(kv "$out" lock)" "lock=busy after the wait"
}

# Same issue number is not ownership: another live session on that issue must
# not take over the lock by "re-entering".
test_reentry_requires_same_owner() {
    local L out a b rc=0
    L="$(new_lock)"
    command sleep 30 &
    a=$!
    command sleep 30 &
    b=$!
    mq acquire 100 --lock-dir "$L" --owner-pid "$a" --wait 0 >/dev/null
    out="$(mq acquire 100 --lock-dir "$L" --owner-pid "$b" --wait 0)" || rc=$?
    assert_exit 1 "$rc" "same issue, different live owner -> busy"
    assert_equals "$a" "$(owner_of "$L" pid)" "the original owner is untouched"
    out="$(mq acquire 100 --lock-dir "$L" --owner-pid "$a" --wait 0)"
    assert_equals true "$(kv "$out" reentrant)" "the same owner re-enters"
    kill "$a" "$b" 2>/dev/null || true
    wait "$a" "$b" 2>/dev/null || true
}

# Reapers serialize: while another reaper holds <lock>.reaping, a stale lock is
# left alone (busy), and a reaping mutex abandoned for over a minute is cleared.
test_reapers_serialize() {
    local L out
    L="$(new_lock)"
    command mkdir -p "$L"
    printf 'issue=110\npid=0\npid_source=none\nhost=x\nepoch=1\n' >"$L/owner"
    command mkdir -p "$L.reaping"
    out="$(mq acquire 111 --lock-dir "$L" --wait 0 || true)"
    assert_contains "$out" "reap=deferred-other-reaper" "an active reaper defers this one"
    assert_equals busy "$(kv "$out" lock)" "and the stale lock is not taken mid-reap"
    command touch -t 202001010000 "$L.reaping"
    mq acquire 111 --lock-dir "$L" --wait 0 >/dev/null 2>&1 || true
    out="$(mq acquire 111 --lock-dir "$L" --wait 0)"
    assert_equals acquired "$(kv "$out" lock)" "an abandoned reaping mutex is cleared, then the reap proceeds"
    [ ! -d "$L.reaping" ] && assert_true true "mutex released" || _fail "reaping mutex left behind"
}

# Fail closed: when the branch's commits cannot be read, the signature guard
# must refuse — never push on a "0 0" that reads as unsigned/fully-signed.
test_rebase_signature_read_fails_closed() {
    local out rc=0 pre real
    make_race other
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    real="$(command -v git)"
    command mkdir -p "$SB/gitfail"
    command cat >"$SB/gitfail/git" <<STUB
#!/usr/bin/env bash
[ "\$1" = rev-list ] && exit 128
exec "$real" "\$@"
STUB
    command chmod +x "$SB/gitfail/git"
    out="$(cd "$SB/race/pr" && PATH="$SB/gitfail:$PATH" mq rebase main 2>/dev/null)" || rc=$?
    assert_exit 3 "$rc" "an unreadable commit range is exit 3"
    assert_equals signature-unreadable "$(kv "$out" result)" "result=signature-unreadable"
    assert_equals "$pre" "$(git -C "$SB/race/origin.git" rev-parse feature/x)" "nothing was pushed"
}

# A pid-0 owner identifies no session, so "re-entry" on it would let every
# unidentified session on that issue share the lock. It must read busy.
test_pid0_owner_is_never_reentrant() {
    local L out rc=0
    L="$(new_lock)"
    PATH="$SB/noclaude:$PATH" mq acquire 120 --lock-dir "$L" --wait 0 >/dev/null
    assert_equals 0 "$(owner_of "$L" pid)" "recorded pid 0"
    out="$(PATH="$SB/noclaude:$PATH" mq acquire 120 --lock-dir "$L" --wait 0)" || rc=$?
    assert_exit 1 "$rc" "a second pid-0 session on the same issue is busy"
    assert_not_contains "$out" "reentrant=true" "never re-entrant on pid 0"
}

# Every PR commit already upstream: the rebase succeeds but leaves nothing.
# That is a human's call, never an "unreadable signatures" environment error.
test_rebase_empty_after_rebase() {
    local out rc=0 pre
    make_race other
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    sed_line 1 "pr change" "$SB/race/seed/shared.txt"
    git -C "$SB/race/seed" commit -q -am "same change lands upstream"
    git -C "$SB/race/seed" push -q origin main 2>/dev/null
    out="$(cd "$SB/race/pr" && mq rebase main)" || rc=$?
    assert_exit 1 "$rc" "an emptied PR exits 1"
    assert_equals empty-after-rebase "$(kv "$out" result)" "result=empty-after-rebase"
    assert_equals "$pre" "$(git -C "$SB/race/pr" rev-parse HEAD)" "HEAD restored"
    assert_equals "$pre" "$(git -C "$SB/race/origin.git" rev-parse feature/x)" "nothing pushed"
}

# ---------------------------------------------------------------------------
# 4. rebase
# ---------------------------------------------------------------------------

# make_race — a bare origin, a feature clone with one PR commit, and a second
# clone that advances main afterwards. $1 = what main changes: `other` (a file
# the PR does not touch), `overlap` (the PR's file, a distant line), `conflict`
# (the PR's line).
make_race() {
    local kind="$1" i
    command rm -rf "$SB/race"
    command mkdir -p "$SB/race"
    git init -q --bare "$SB/race/origin.git"
    git clone -q "$SB/race/origin.git" "$SB/race/seed" 2>/dev/null
    for i in 1 2 3 4 5 6 7 8 9 10; do echo "line $i"; done >"$SB/race/seed/shared.txt"
    echo base >"$SB/race/seed/other.txt"
    git -C "$SB/race/seed" add -A
    git -C "$SB/race/seed" commit -q -m base
    # A second upstream commit BEFORE the fork point, touching the PR's file:
    # what a stale tracking ref would wrongly drag into the PR's range.
    sed_line 5 "upstream before fork" "$SB/race/seed/shared.txt"
    git -C "$SB/race/seed" commit -q -am "base 2"
    git -C "$SB/race/seed" push -q origin main 2>/dev/null

    git clone -q "$SB/race/origin.git" "$SB/race/pr" 2>/dev/null
    git -C "$SB/race/pr" checkout -q -b feature/x
    sed_line 1 "pr change" "$SB/race/pr/shared.txt"
    git -C "$SB/race/pr" commit -q -am "pr"
    git -C "$SB/race/pr" push -q -u origin feature/x 2>/dev/null

    case "$kind" in
        other) echo moved >"$SB/race/seed/other.txt" ;;
        overlap) sed_line 10 "main change" "$SB/race/seed/shared.txt" ;;
        conflict) sed_line 1 "main change" "$SB/race/seed/shared.txt" ;;
    esac
    git -C "$SB/race/seed" commit -q -am "main moves"
    git -C "$SB/race/seed" push -q origin main 2>/dev/null
}

# sed_line N TEXT FILE — replace line N (portable: awk, no sed -i).
sed_line() {
    command awk -v n="$1" -v t="$2" 'NR == n { print t; next } { print }' "$3" >"$3.tmp"
    command mv "$3.tmp" "$3"
}

test_rebase_moved_base() {
    local out pre
    make_race other
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    out="$(cd "$SB/race/pr" && mq rebase main)"
    assert_equals rebased "$(kv "$out" result)" "a moved base rebases"
    assert_equals no "$(kv "$out" overlap)" "main touched only other.txt -> overlap=no"
    assert_equals "$pre" "$(kv "$out" pre)" "pre is the pushed head"
    assert_equals "$(git -C "$SB/race/pr" rev-parse HEAD)" "$(git -C "$SB/race/origin.git" rev-parse feature/x)" \
        "origin's branch is the rebased head"
    assert_equals "$(git -C "$SB/race/origin.git" rev-parse main)" \
        "$(git -C "$SB/race/pr" merge-base HEAD "$(kv "$out" base_head)")" "the PR now sits on the new main"
    out="$(cd "$SB/race/pr" && mq rebase main)"
    assert_equals up-to-date "$(kv "$out" result)" "a second run is up-to-date"
}

test_rebase_reports_overlap() {
    local out
    make_race overlap
    out="$(cd "$SB/race/pr" && mq rebase main)"
    assert_equals rebased "$(kv "$out" result)" "a distant-line change still rebases"
    assert_equals yes "$(kv "$out" overlap)" "main touched the PR's file -> overlap=yes (re-review)"
}

test_rebase_conflict_aborts_cleanly() {
    local out rc=0 pre
    make_race conflict
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    out="$(cd "$SB/race/pr" && mq rebase main)" || rc=$?
    assert_exit 1 "$rc" "a conflict exits 1"
    assert_equals conflict "$(kv "$out" result)" "and reports result=conflict"
    assert_equals "$pre" "$(git -C "$SB/race/pr" rev-parse HEAD)" "HEAD is back at the pushed commit"
    assert_equals "" "$(git -C "$SB/race/pr" status --porcelain)" "the tree is clean"
    [ ! -d "$SB/race/pr/.git/rebase-merge" ] && [ ! -d "$SB/race/pr/.git/rebase-apply" ] &&
        assert_true true "no rebase left in progress" || _fail "a rebase was left in progress"
}

test_rebase_lease_refuses_a_foreign_push() {
    local out rc=0 pre
    make_race other
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    # Someone else pushes to the PR branch after our last fetch of it.
    git clone -q "$SB/race/origin.git" "$SB/race/c" 2>/dev/null
    git -C "$SB/race/c" checkout -q feature/x
    echo foreign >"$SB/race/c/foreign.txt"
    git -C "$SB/race/c" add -A
    git -C "$SB/race/c" commit -q -m foreign
    git -C "$SB/race/c" push -q origin feature/x 2>/dev/null
    out="$(cd "$SB/race/pr" && mq rebase main)" || rc=$?
    assert_exit 4 "$rc" "the lease refuses to clobber a foreign push"
    assert_equals push-refused "$(kv "$out" result)" "result=push-refused"
    assert_equals "$pre" "$(git -C "$SB/race/pr" rev-parse HEAD)" "local HEAD restored to the pushed state"
    assert_contains "$(git -C "$SB/race/origin.git" log --format=%s feature/x)" foreign "the foreign commit survives"
}

# A remote or base starting with `-` would reach git as an OPTION
# (`--upload-pack=<cmd>` runs a command on fetch): refused before any git call.
test_rebase_refuses_option_shaped_args() {
    local rc=0 evil="$SB/evil.sh"
    make_race other
    # Space-free payload: a whitespace guard must not be what catches it, or
    # the leading-`-` check is never exercised (an earlier draft's mutation
    # survived for exactly that reason).
    command cat >"$evil" <<EOF
#!/usr/bin/env bash
touch "$SB/pwned"
exit 1
EOF
    command chmod +x "$evil"
    (cd "$SB/race/pr" && mq rebase main --remote "--upload-pack=$evil") >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "an option-shaped --remote is a usage error"
    rc=0
    (cd "$SB/race/pr" && mq rebase "--upload-pack=$evil") >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "an option-shaped base is a usage error"
    [ ! -e "$SB/pwned" ] && assert_true true "nothing executed" || _fail "an injected option ran"
}

# The fork point is read AFTER the fetch. With a stale tracking ref (older than
# the fork point) a pre-fetch merge-base would count "base 2" — which touched
# shared.txt — as part of the base advance and report a false overlap.
test_rebase_ignores_a_stale_tracking_ref() {
    local out root
    make_race other
    root="$(git -C "$SB/race/pr" rev-list --max-parents=0 HEAD)"
    git -C "$SB/race/pr" update-ref refs/remotes/origin/main "$root"
    out="$(cd "$SB/race/pr" && mq rebase main)"
    assert_equals rebased "$(kv "$out" result)" "rebases"
    assert_equals no "$(kv "$out" overlap)" "a stale tracking ref does not fake an overlap"
}

test_rebase_refuses_whitespace_args() {
    local rc=0
    make_race other
    (cd "$SB/race/pr" && mq rebase "main x") >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "whitespace in base is a usage error"
    rc=0
    (cd "$SB/race/pr" && mq rebase main --remote "origin x") >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "whitespace in --remote is a usage error"
}

# A branch with no commits of its own (HEAD an ancestor of the fetched base)
# reports empty-branch — not signature-unreadable, which names the wrong cause.
test_rebase_empty_branch() {
    local out rc=0 pre
    make_race other
    # Strict ancestor — the realistic case: the branch has no commits of its
    # own AND main has moved past it ("main moves" was pushed after the fork).
    git -C "$SB/race/pr" reset -q --hard origin/main
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    out="$(cd "$SB/race/pr" && mq rebase main 2>/dev/null)" || rc=$?
    assert_exit 1 "$rc" "an empty branch exits 1"
    assert_equals empty-branch "$(kv "$out" result)" "result=empty-branch"
    assert_equals no "$(kv "$out" overlap)" "overlap=no"
    assert_equals "$pre" "$(git -C "$SB/race/pr" rev-parse HEAD)" "HEAD unchanged"
    assert_not_contains "$(git -C "$SB/race/origin.git" log --format=%H feature/x)" \
        "$(git -C "$SB/race/origin.git" rev-parse main)" "nothing pushed to the PR branch"
}

# <base> is a refspec to `git fetch`: a `src:dst` or `+src:dst` form would
# write a local ref. Refused before any git call; the target ref never appears.
test_rebase_refuses_refspec_shaped_base() {
    local rc=0 b
    make_race other
    for b in "main:refs/heads/hijack" "+main:refs/heads/hijack" "+main" "main~1" "ma*n"; do
        rc=0
        (cd "$SB/race/pr" && mq rebase "$b") >/dev/null 2>&1 || rc=$?
        assert_exit 2 "$rc" "refspec-shaped base '$b' is a usage error"
    done
    assert_equals "" "$(git -C "$SB/race/pr" for-each-ref refs/heads/hijack)" "no ref was written"
}

# --remote must name a CONFIGURED remote: a URL would send the force-push to an
# arbitrary destination. Uses a real, pushable bare repo so the refusal is the
# guard's doing, not a failed fetch.
test_rebase_requires_a_configured_remote() {
    local out rc=0 pre
    make_race other
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    git init -q --bare "$SB/race/elsewhere.git"
    git -C "$SB/race/elsewhere.git" fetch -q "$SB/race/origin.git" "+refs/heads/*:refs/heads/*" 2>/dev/null
    out="$(cd "$SB/race/pr" && mq rebase main --remote "$SB/race/elsewhere.git" 2>/dev/null)" || rc=$?
    assert_exit 2 "$rc" "a URL/path --remote is refused"
    assert_equals unknown-remote "$(kv "$out" result)" "result=unknown-remote"
    assert_equals "$pre" "$(git -C "$SB/race/elsewhere.git" rev-parse feature/x)" "nothing pushed to the unconfigured destination"
    assert_equals "$pre" "$(git -C "$SB/race/pr" rev-parse HEAD)" "HEAD untouched"
}

test_rebase_refuses_a_dirty_tree() {
    local rc=0
    make_race other
    echo dirty >>"$SB/race/pr/shared.txt"
    (cd "$SB/race/pr" && mq rebase main) >/dev/null 2>&1 || rc=$?
    assert_exit 3 "$rc" "a dirty tree is refused, not stashed"
}

# Signatures: the PR commit is SSH-signed. Rebasing with signing ON keeps the
# branch signed; with signing OFF the result would be unsigned — that must push
# NOTHING. Detection reads the gpgsig header, because %G? prints N for an
# SSH-signed commit when gpg.ssh.allowedSignersFile is unset (measured).
test_rebase_guards_signatures() {
    if ! command -v ssh-keygen >/dev/null 2>&1; then
        skip_test "ssh-keygen not available"
        return
    fi
    local out rc=0 pre
    make_race other
    ssh-keygen -q -t ed25519 -N '' -f "$SB/race/key" >/dev/null
    git -C "$SB/race/pr" config gpg.format ssh
    git -C "$SB/race/pr" config user.signingkey "$SB/race/key"
    git -C "$SB/race/pr" commit -q --amend -S --no-edit
    git -C "$SB/race/pr" push -q -f origin feature/x 2>/dev/null
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"

    git -C "$SB/race/pr" config commit.gpgsign false
    out="$(cd "$SB/race/pr" && mq rebase main)" || rc=$?
    assert_exit 5 "$rc" "an unsigned rebase of a signed branch is refused"
    assert_equals signature-lost "$(kv "$out" result)" "result=signature-lost"
    assert_equals "$pre" "$(git -C "$SB/race/origin.git" rev-parse feature/x)" "nothing was pushed"
    assert_equals "$pre" "$(git -C "$SB/race/pr" rev-parse HEAD)" "local HEAD restored"

    git -C "$SB/race/pr" config commit.gpgsign true
    out="$(cd "$SB/race/pr" && mq rebase main)"
    assert_equals rebased "$(kv "$out" result)" "a signing rebase goes through"
    assert_equals yes "$(kv "$out" signed_after)" "and the rebased commits are signed"
}

# ---------------------------------------------------------------------------
# 5. arm
# ---------------------------------------------------------------------------

arm_states() {
    local s
    : >"$SB/arm_states"
    for s in "$@"; do
        case "$s" in
            unarmed) printf '{"data":{"repository":{"pullRequest":{"state":"OPEN","autoMergeRequest":null,"isInMergeQueue":false}}}}\n' ;;
            armed) printf '{"data":{"repository":{"pullRequest":{"state":"OPEN","autoMergeRequest":{"enabledAt":"t"},"isInMergeQueue":false}}}}\n' ;;
            queued) printf '{"data":{"repository":{"pullRequest":{"state":"OPEN","autoMergeRequest":null,"isInMergeQueue":true}}}}\n' ;;
            merged) printf '{"data":{"repository":{"pullRequest":{"state":"MERGED","autoMergeRequest":null,"isInMergeQueue":false}}}}\n' ;;
        esac >>"$SB/arm_states"
    done
}

HEAD40="0123456789abcdef0123456789abcdef01234567"

test_arm_reads_back_and_rearms_once() {
    local out rc=0
    reset_logs
    arm_states unarmed armed
    out="$(mq arm 7 --platform github --head "$HEAD40")"
    assert_equals true "$(kv "$out" armed)" "a silent first arm is caught and re-armed"
    assert_equals 2 "$(kv "$out" attempts)" "on the second attempt"
    assert_equals 2 "$(command grep -c '^pr merge 7 --auto --squash --match-head-commit' "$SB/gh.log")" \
        "both arms pinned the head"

    reset_logs
    arm_states unarmed
    out="$(mq arm 7 --platform github --head "$HEAD40")" || rc=$?
    assert_exit 1 "$rc" "never armed -> exit 1"
    assert_equals false "$(kv "$out" armed)" "armed=false"
    assert_equals unarmed "$(kv "$out" read_back)" "with the read-back that proved it"

    reset_logs
    arm_states queued
    out="$(mq arm 7 --platform github --head "$HEAD40")"
    assert_equals queued "$(kv "$out" mode)" "in a merge queue counts as armed"

    # #1316: the read-back must use a query real gh answers. The stub's
    # `pr view` refuses unlisted fields, so a read-back that drifts back to
    # `gh pr view --json isInMergeQueue` reads unreadable and fails above; this
    # pins the route and the variables it needs.
    reset_logs
    arm_states merged
    rc=0
    out="$(mq arm 7 --platform github --head "$HEAD40")" || rc=$?
    assert_exit 0 "$rc" "merged on arm is a success"
    assert_equals merged "$(kv "$out" mode)" "a PR that merged on arm reads back merged"
    assert_equals 0 "$(command grep -c '^pr view' "$SB/gh.log")" "the read-back never asks gh pr view"
    rc=0
    gh pr view 7 --json state,isInMergeQueue >/dev/null 2>&1 || rc=$?
    assert_exit 1 "$rc" "the stub refuses a field real gh does not list (the guard that was missing)"
    assert_contains "$(command cat "$SB/gh.log")" "-f o=acme -f n=widgets -F p=7" \
        "it queries GraphQL for this repo's PR 7"
    # The stub projects canned JSON through the script's jq whatever the query
    # selects, so pin the selection itself: a query that stopped asking for a
    # field the projection reads would otherwise pass offline (#1316 review).
    local q
    q="$(command grep -m1 '^api graphql' "$SB/gh.log")"
    assert_contains "$q" "pullRequest(number:\$p){state isInMergeQueue autoMergeRequest{enabledAt}}" \
        "the query selects exactly the fields the read-back projects"
    reset_logs
    printf '{"data":{"repository":{"pullRequest":null}}}\n' >"$SB/arm_states"
    rc=0
    out="$(mq arm 7 --platform github --head "$HEAD40")" || rc=$?
    assert_exit 1 "$rc" "a null pullRequest (wrong PR/repo) is not armed"
    assert_equals unreadable "$(kv "$out" read_back)" "and reads back unreadable, never unarmed"
    reset_logs
    : >"$SB/repo_view_fail"
    arm_states armed
    rc=0
    out="$(mq arm 7 --platform github --head "$HEAD40")" || rc=$?
    assert_exit 1 "$rc" "an unresolvable repo slug is not armed"
    assert_equals unreadable "$(kv "$out" read_back)" "it reads back unreadable"
    assert_equals 0 "$(command grep -c '^api graphql' "$SB/gh.log")" "and never queries GraphQL blind"
    local bad
    for bad in widgets ''; do
        reset_logs
        printf '%s\n' "$bad" >"$SB/repo_view_out"
        arm_states armed
        rc=0
        out="$(mq arm 7 --platform github --head "$HEAD40")" || rc=$?
        assert_exit 1 "$rc" "a slash-less slug ('$bad') is not armed"
        assert_equals 0 "$(command grep -c '^api graphql' "$SB/gh.log")" "nor queried blind ('$bad')"
    done
    reset_logs
    : >"$SB/graphql_fail"
    arm_states armed
    rc=0
    out="$(mq arm 7 --platform github --head "$HEAD40")" || rc=$?
    assert_exit 1 "$rc" "an unreadable read-back is never read as armed"
    assert_equals unreadable "$(kv "$out" read_back)" "and says so"

    rc=0
    mq arm 7 --platform github --head abc >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "a short --head is a usage error"
    rc=0
    mq arm 7 --platform github >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "an unpinned arm (no --head) is refused — never merge an unjudged commit"
    reset_logs
    arm_states armed
    out="$(mq arm 7 --platform github --head "$HEAD40$HEAD40" 2>&1 || true)"
    assert_contains "$out" "usage" "an 80-hex head is refused"
    out="$(mq arm 7 --platform github --head "${HEAD40}0123456789abcdef01234567")"
    assert_equals true "$(kv "$out" armed)" "a 64-hex SHA-256 head is accepted"
}

test_arm_gitlab_reads_merge_when_pipeline_succeeds() {
    local out
    reset_logs
    printf '%s\n' '{"state":"opened","merge_when_pipeline_succeeds":false}' \
        '{"state":"opened","merge_when_pipeline_succeeds":true}' >"$SB/glab_mr"
    out="$(mq arm 7 --platform gitlab --head "$HEAD40")"
    assert_equals true "$(kv "$out" armed)" "GitLab: false then true -> armed"
    assert_equals 2 "$(kv "$out" attempts)" "after one re-arm"
    assert_contains "$(command cat "$SB/glab.log")" "mr merge 7 --auto-merge --yes --sha $HEAD40" \
        "GitLab arm pins the head with --sha"
    assert_no_field_violations
}

# AC5: across every call this suite made, no server-side rebase was requested.
test_never_server_side_rebase() {
    reset_logs
    arm_states armed
    printf '%s\n' '{"state":"opened","merge_when_pipeline_succeeds":true}' >"$SB/glab_mr"
    mq arm 7 --platform github --head "$HEAD40" >/dev/null
    mq arm 7 --platform gitlab --head "$HEAD40" >/dev/null
    # Non-vacuity: the logs must actually hold the arm calls being inspected.
    assert_contains "$(command cat "$SB/gh.log")" "pr merge 7 --auto" "gh log captured the arm"
    assert_contains "$(command cat "$SB/glab.log")" "mr merge 7 --auto-merge" "glab log captured the arm"
    assert_not_contains "$(command cat "$SB/gh.log")" "update-branch" "gh: never update-branch"
    assert_not_contains "$(command cat "$SB/glab.log")" "rebase" "glab: never rebase"
    # Executable lines only — the header deliberately NAMES the forbidden calls.
    assert_not_contains "$(command grep -vE '^[[:space:]]*#' "$MQ")" "update-branch" \
        "merge-queue.sh never runs update-branch"
    assert_not_contains "$(command grep -vE '^[[:space:]]*#' "$MQ")" "--rebase" \
        "merge-queue.sh never passes --rebase to a forge merge"
    assert_no_field_violations
}

# ---------------------------------------------------------------------------
# 7. the glab stub's field check (#1479)
# ---------------------------------------------------------------------------

test_glab_stub_refuses_unreal_field() {
    reset_logs
    local out rc=0 viol="$SB/expected-violations"
    command rm -f "$viol"
    # head_sha: an invented field (GitLab spells the MR head `sha`).
    printf '{"iid":7,"state":"opened","detailed_merge_status":"mergeable","head_sha":"x"}\n' >"$SB/glab_mr"
    MQ_VIOLATIONS="$viol" mq classify 7 --platform gitlab >/dev/null 2>&1 || rc=$?
    assert_exit 3 "$rc" "a refused MR fixture reaches classify as a glab failure"
    assert_contains "$(command cat "$viol" 2>/dev/null)" "[mr]: head_sha" \
        "the refused MR key is named and recorded"
    printf '{"id":1,"merge_trains_enabled":true,"merge_train_enabled":true}' >"$SB/glab_project"
    out="$(MQ_VIOLATIONS="$viol" mq native main --platform gitlab)"
    assert_equals failed "$(kv "$out" probe)" "a refused project fixture is a failed probe"
    assert_contains "$(command cat "$viol" 2>/dev/null)" "[project]: merge_train_enabled" \
        "the misspelled project key is named and recorded"
    # Control: real keys from both measured rows are served, and record nothing
    # (these go to the shared file, which assert_no_field_violations reads).
    printf '{"id":1,"merge_trains_enabled":true,"merge_method":"merge"}' >"$SB/glab_project"
    out="$(mq native main --platform gitlab)"
    assert_equals gitlab-merge-train "$(kv "$out" native)" "a real project key is served"
    printf '{"iid":7,"state":"opened","detailed_merge_status":"mergeable","sha":"x"}\n' >"$SB/glab_mr"
    out="$(mq classify 7 --platform gitlab)"
    assert_equals clean "$(kv "$out" state)" "a real MR key is served"
    assert_no_field_violations
}

test_glab_stub_check_crash_is_loud() {
    # The check failing to run must refuse AND record, never serve unchecked.
    reset_logs
    printf '{"iid":7,"state":"opened","detailed_merge_status":"mergeable"}\n' >"$SB/glab_mr"
    local rc=0 served viol="$SB/expected-violations"
    command rm -f "$viol"
    served="$(MQ_VIOLATIONS="$viol" MQ_FIELDS="$SB/no-such.tsv" \
        "$STUB_BIN/glab" api "projects/:id/merge_requests/7" 2>/dev/null)" || rc=$?
    assert_exit 70 "$rc" "an unreadable allowlist crashes the check -> exit 70"
    assert_equals "" "$served" "and the unchecked fixture is never served"
    assert_contains "$(command cat "$viol" 2>/dev/null)" "<field check crashed>" \
        "the crash is recorded"
    # An unset lib is the same recorded crash, never a bare exit 1.
    command rm -f "$viol"
    rc=0
    MQ_VIOLATIONS="$viol" MQ_FIELDS_LIB="" "$STUB_BIN/glab" api "projects/:id/merge_requests/7" \
        >/dev/null 2>&1 || rc=$?
    assert_exit 70 "$rc" "an unset MQ_FIELDS_LIB -> exit 70"
    assert_contains "$(command cat "$viol" 2>/dev/null)" "MQ_FIELDS_LIB unset" "and is recorded"
}

test_glab_stub_refuses_unmeasured_mr_subresource() {
    # `case` `*` matches `/`: an MR sub-resource other than the measured
    # pipelines list must read as a new endpoint, not as an MR (#1479 review).
    reset_logs
    local rc=0 viol="$SB/expected-violations"
    command rm -f "$viol"
    printf '{"iid":7,"state":"opened"}\n' >"$SB/glab_mr"
    MQ_VIOLATIONS="$viol" "$STUB_BIN/glab" api "projects/:id/merge_requests/7/approvals" \
        >/dev/null 2>&1 || rc=$?
    assert_exit 1 "$rc" "MR-row keys on an unmeasured MR sub-resource are refused"
    assert_contains "$(command cat "$viol" 2>/dev/null)" "[-]: <no measured row for this endpoint>" \
        "as an endpoint with no measured row"
}

test_glab_stub_default_records_to_shared_file() {
    # Non-vacuity of the backstop: with MQ_VIOLATIONS unset, a refusal must land
    # in <MQ_SB>/field-violations — the file assert_no_field_violations reads. A
    # private MQ_SB keeps this case off the suite's own shared file.
    local alt="$SB/default-viol" rc=0
    command rm -rf "$alt"
    command mkdir -p "$alt"
    printf '{"id":1,"merge_train_enabled":true}' >"$alt/glab_project"
    (
        unset MQ_VIOLATIONS
        MQ_SB="$alt" "$STUB_BIN/glab" api "projects/:id"
    ) >/dev/null 2>&1 || rc=$?
    assert_exit 1 "$rc" "an unreal project key is refused on the default path"
    assert_contains "$(command cat "$alt/field-violations" 2>/dev/null)" "[project]: merge_train_enabled" \
        "and recorded in MQ_SB's field-violations, where the backstop looks"
}

# Backstop: runs LAST, so a case that forgot assert_no_field_violations still
# cannot pass on a refused fixture.
test_no_case_served_an_unreal_field() {
    assert_no_field_violations
}

setup_ps_stubs

run_test test_classify_github "classify (GitHub): only BEHIND is behind"
run_test test_classify_rereads_lazy_unknown "classify (GitHub): lazy UNKNOWN is re-read (#1316)"
run_test test_classify_fails_loud "classify: gh failure / bad input fail loud"
run_test test_classify_gitlab "classify (GitLab): detailed_merge_status mapping"
run_test test_native_queue_detection "native: queue/train detection, failed probe -> none"
run_test test_second_acquire_is_busy "lock: second acquire is busy"
run_test test_lock_survives_acquirer_exit "lock: survives the acquire process exiting (owner pid)"
run_test test_owner_pid_is_the_claude_ancestor "lock: owner pid is the claude ancestor"
run_test test_dead_owner_pid_is_reaped "lock: dead owner pid is reaped"
run_test test_foreign_host_pid_is_not_reaped "lock: foreign-host pid is not reaped"
run_test test_aged_lock_is_reaped "lock: aged lock is reaped"
run_test test_ownerless_lock_grace "lock: owner-less lock gets a grace minute"
run_test test_release_and_reentry "lock: release ownership + re-entry"
run_test test_worktrees_share_one_lock "lock: worktrees share one lock"
run_test test_waiter_acquires_after_release "lock: a waiter acquires after release; bounded wait ends busy"
run_test test_reentry_requires_same_owner "lock: re-entry needs the same owner, not just the issue"
run_test test_reapers_serialize "lock: reapers serialize on a mutex"
run_test test_rebase_signature_read_fails_closed "rebase: unreadable commits fail closed"
run_test test_pid0_owner_is_never_reentrant "lock: a pid-0 owner is never re-entrant"
run_test test_rebase_empty_after_rebase "rebase: all commits upstream -> empty-after-rebase"
run_test test_rebase_moved_base "rebase: moved base -> rebased + leased push"
run_test test_rebase_reports_overlap "rebase: overlap with the PR's files"
run_test test_rebase_conflict_aborts_cleanly "rebase: conflict aborts cleanly"
run_test test_rebase_lease_refuses_a_foreign_push "rebase: lease refuses a foreign push"
run_test test_rebase_refuses_option_shaped_args "rebase: option-shaped remote/base refused"
run_test test_rebase_ignores_a_stale_tracking_ref "rebase: fork point read after fetch (stale ref)"
run_test test_rebase_refuses_whitespace_args "rebase: whitespace in base/remote refused"
run_test test_rebase_refuses_refspec_shaped_base "rebase: refspec-shaped base refused"
run_test test_rebase_empty_branch "rebase: no commits of its own -> empty-branch"
run_test test_rebase_requires_a_configured_remote "rebase: --remote must be a configured remote"
run_test test_rebase_refuses_a_dirty_tree "rebase: dirty tree refused"
run_test test_rebase_guards_signatures "rebase: signature loss pushes nothing"
run_test test_arm_reads_back_and_rearms_once "arm (GitHub): read-back + one re-arm"
run_test test_arm_gitlab_reads_merge_when_pipeline_succeeds "arm (GitLab): merge_when_pipeline_succeeds read-back"
run_test test_never_server_side_rebase "no server-side rebase anywhere (AC5)"
run_test test_glab_stub_refuses_unreal_field "glab stub: a fixture key real GitLab does not return is refused (#1479)"
run_test test_glab_stub_check_crash_is_loud "glab stub: a field check that cannot run refuses and records"
run_test test_glab_stub_refuses_unmeasured_mr_subresource "glab stub: an unmeasured MR sub-resource is not read as an MR"
run_test test_glab_stub_default_records_to_shared_file "glab stub: with MQ_VIOLATIONS unset a refusal lands in the shared file"
run_test test_no_case_served_an_unreal_field "glab stub: no case served a field real GitLab does not return"

generate_report
