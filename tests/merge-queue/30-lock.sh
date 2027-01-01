# shellcheck shell=bash
# merge-queue.sh lock: acquire/release, owner pid, reaping, re-entry.
#
# Sourced, not executed: dispatched by tests/validate-merge-queue.sh, which
# sources the shared stubs/helpers (tests/lib/merge-queue-sandbox.sh) first.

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
    git -C "${r:?}" commit -q --allow-empty -m root
    git -C "${r:?}" worktree add -q "$r/.worktrees/issue-9" -b feature/issue-9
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

# The ps stubs are created once, at source time: several lock cases share them.
setup_ps_stubs
