# shellcheck shell=bash
# merge-queue.sh classify + native detection, GitHub side.
#
# Sourced, not executed: dispatched by tests/validate-merge-queue.sh, which
# sources the shared stubs/helpers (tests/lib/merge-queue-sandbox.sh) first.
# The GitLab halves of both areas live in 60-gitlab.sh, where the python3 the
# glab stub needs is probed.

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
}
