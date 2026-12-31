# shellcheck shell=bash
# Basic allow/deny decisions — bash-guard tests (issue #1914 split).
#
# Covers a destructive command from a subagent (DENY), what the deny reason says,
# read-only commands from a subagent (ALLOW), and the main session (ALLOW).
#
# Sourced by tests/validate-bash-guard.sh, which defines GUARD / HOOKS_JSON /
# REAL_BASH and sources tests/lib/bash-guard-sandbox.sh BEFORE this file. This
# fragment only DEFINES test functions; the entry point dispatches them from its
# explicit ordered list.

# shellcheck disable=SC2034  # CUR_AGENT / CUR_CMD are read by assert_deny / assert_allow in the sandbox

# --- Deny cases (subagent, live target) -------------------------------------
# Each asserts the hook emits a permissionDecision:deny for a destructive command
# from a subagent (agent_id set) against a live-tree target.
test_deny_rm() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='rm -rf src/'
    assert_deny "rm -rf live path"
}
test_deny_rm_camel() {
    jq_required || return 0
    CUR_AGENT='"agentId":"a1",'
    CUR_CMD='rm -rf src/'
    assert_deny "rm with camelCase agentId"
}
test_deny_git_clean() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='git clean -fd'
    assert_deny "git clean"
}
test_deny_git_reset() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='git reset --hard HEAD~1'
    assert_deny "git reset --hard"
}
test_deny_git_checkout() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='git checkout -- file.py'
    assert_deny "git checkout -- file"
}
test_deny_mv() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='mv src/a.py src/b.py'
    assert_deny "mv"
}
test_deny_truncate() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='truncate -s 0 file'
    assert_deny "truncate"
}
test_deny_redirect() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='echo x > tracked.py'
    assert_deny "redirect to tracked path"
}
test_deny_chained() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='ls && rm -rf src'
    assert_deny "deny-head after &&"
}
test_deny_chained_reset() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='git status && git reset --hard'
    assert_deny "chained git reset --hard"
}
test_deny_env_prefix() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='FOO=bar rm -rf src'
    assert_deny "rm behind a VAR= assignment"
}

# The deny reason must name the matched token so the model can react.
test_deny_reason_names_token() {
    jq_required || return 0
    run_guard "$(jsonpayload '"agent_id":"a1",' 'git clean -fd')"
    local reason
    reason="$(printf '%s' "$GUARD_OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null)"
    assert_contains "$reason" "git clean" "deny reason names the matched token"
    assert_contains "$reason" "mktemp -d" "deny reason points at the sandbox carve-out"
}

# --- Allow cases (subagent, read-only) --------------------------------------
test_allow_gh() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='gh pr view 12 --json title'
    assert_allow "gh pr view"
}
test_allow_glab() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='glab pr checks'
    assert_allow "glab pr checks"
}
test_allow_git_diff() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='git diff --name-only main...HEAD'
    assert_allow "git diff --name-only"
}
test_allow_git_status() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='git status'
    assert_allow "git status"
}
test_allow_wc() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='wc -l file.py'
    assert_allow "wc"
}
test_allow_patterns() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='bash /skill/patterns.sh /tmp/scan.txt'
    assert_allow "patterns.sh prescan"
}
test_allow_checkout_branch() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='git checkout main'
    assert_allow "git checkout <branch> (no --)"
}
test_allow_reset_soft() {
    jq_required || return 0
    CUR_AGENT='"agent_id":"a1",'
    CUR_CMD='git reset HEAD file'
    assert_allow "git reset HEAD (no --hard)"
}

# --- Main-session safety (no agent_id) --------------------------------------
# Since #662 the main session is no longer an UNCONDITIONAL allow: a destructive
# GIT verb aimed at ANOTHER session's linked worktree is denied (Rule B). These
# two cases keep asserting the allow side, and — because `jsonpayload` emits no
# `cwd` — they specifically pin Rule B's FAIL-OPEN path: with no cwd the target
# tree is unresolvable, and the guard must fall back to the historical allow
# rather than deny. The tree-aware cases (a real worktree topology on disk, and
# both mutation checks) live in the sibling tests/validate-bash-guard-worktree.sh,
# which this suite deliberately stays free of git fixtures for.
test_main_rm() {
    jq_required || return 0
    CUR_AGENT=''
    CUR_CMD='rm -rf .worktrees/issue-42'
    assert_allow "main-session worktree teardown rm"
}
test_main_git_clean() {
    jq_required || return 0
    CUR_AGENT=''
    CUR_CMD='git clean -fd'
    assert_allow "main-session git clean"
}
