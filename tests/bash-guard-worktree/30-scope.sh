# shellcheck shell=bash
# What stays allowed — bash-guard Rule B tests (issue #1939 split).
#
# Covers polling, the verbs outside the rule, and every resolution failure.
#
# Sourced by tests/validate-bash-guard-worktree.sh, which defines GUARD, REAL_BASH,
# REAL_GIT and GIT_SCRUB, and sources tests/lib/bash-guard-worktree-sandbox.sh BEFORE
# this file. This fragment only DEFINES test functions; the entry point dispatches them
# from its explicit ordered list.

# --- Scope boundary: the OPPOSITE direction (worktree -> primary) ----------
# Pinned so the boundary is a recorded decision rather than an untested silence.
# Rule B's rule is "target is a linked worktree that is not the caller's own", so
# a target that is a PRIMARY checkout allows regardless of who called — including
# a golem's own main loop reaching into the main checkout. That is deliberate and
# NOT this issue's concern: #662 is main -> golem (the direction with no recovery
# path, since a worktree is dense with uncommitted work). The reverse direction is
# worktree-guard.sh's subject (#475/#501/#506) for Edit/Write, and on the Bash
# surface it stays uncovered by design — the main checkout is committed, pushed,
# and reflogged, so the blast radius is not comparable. Changing this assertion
# means deliberately widening #662's scope.
test_allow_worktree_into_primary_checkout() {
    jq_required || return 0
    assert_decision "$WT_DIR" "git -C $MAIN_DIR reset --hard" allow \
        "worktree -> PRIMARY checkout ALLOWS (out of #662 scope, by design)"
}

# --- AC #3: non-destructive worktree calls stay allowed (polling) ----------
test_allow_poll_status() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git -C $WT_DIR status --porcelain" allow \
        "orchestrator polling \`git -C <wt> status\` stays ALLOWED"
}
test_allow_poll_log() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git -C $WT_DIR log --oneline -5" allow \
        "orchestrator polling \`git -C <wt> log\` stays ALLOWED"
}
test_allow_poll_rev_parse() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git -C $WT_DIR rev-parse HEAD" allow \
        "orchestrator polling \`git -C <wt> rev-parse\` stays ALLOWED"
}
test_allow_poll_diff() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git -C $WT_DIR diff --name-only" allow \
        "orchestrator polling \`git -C <wt> diff\` stays ALLOWED"
}
test_allow_reset_soft_in_worktree() {
    jq_required || return 0
    # `git reset` without --hard is not in the deny-set; the worktree target must
    # not widen it.
    assert_decision "$MAIN_DIR" "git -C $WT_DIR reset HEAD seed.txt" allow \
        "\`git reset\` WITHOUT --hard into a worktree stays ALLOWED"
}
test_allow_checkout_branch_in_worktree() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git -C $WT_DIR checkout main" allow \
        "\`git checkout <branch>\` (no \`--\`) into a worktree stays ALLOWED"
}

# --- Scope: git verbs ONLY (rm/mv/truncate/redirect unchanged) -------------
# The deliberate scope choice. Widening to the full deny-set would deny
# `rm -rf .worktrees/issue-N`, the documented teardown escape hatch.
test_allow_rm_worktree_teardown() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "rm -rf $WT_DIR" allow \
        "main-session \`rm -rf <wt>\` teardown stays ALLOWED (git verbs only)"
}
test_allow_mv_into_worktree() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "mv $WT_DIR/seed.txt $WT_DIR/other.txt" allow \
        "main-session \`mv\` inside a worktree stays ALLOWED (git verbs only)"
}
test_allow_redirect_into_worktree() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "echo x > $WT_DIR/seed.txt" allow \
        "main-session \`>\` into a worktree stays ALLOWED (git verbs only)"
}

# --- Fail-open paths (every resolution failure ALLOWS) ---------------------
# Rule B can only ever ADD a denial. These pin that: each is a way resolution can
# fail, and each must land on allow — the main session's historical behavior.
test_failopen_no_cwd() {
    jq_required || return 0
    local payload out
    payload="$(jq -cn '{tool_name:"Bash", tool_input:{command:"git reset --hard"}}')"
    out="$(printf '%s' "$payload" |
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" "$REAL_BASH" "$GUARD" 2>/dev/null)" || true
    assert_equals "allow" "$(decision "$out")" "a payload with NO cwd fails open (allow)"
}
test_failopen_nonexistent_target() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git -C $FIXTURE/does-not-exist reset --hard" allow \
        "a \`-C\` at a nonexistent path fails open (allow)"
}
test_failopen_target_outside_repo() {
    jq_required || return 0
    command mkdir -p "$FIXTURE/plain"
    assert_decision "$MAIN_DIR" "git -C $FIXTURE/plain reset --hard" allow \
        "a \`-C\` at a NON-repo directory fails open (allow)"
}
test_failopen_unresolvable_cd_var() {
    jq_required || return 0
    # A `$var` cd operand cannot be resolved without evaluating the shell, so the
    # target falls back to cwd (the main checkout) -> allow. Documented gap.
    assert_decision "$MAIN_DIR" 'wt=$WT; cd "$wt" && git reset --hard' allow \
        "an unresolvable \`cd \$var\` falls back to cwd (documented gap, allow)"
}
test_failopen_unresolvable_dashC_var() {
    jq_required || return 0
    # The `-C` side of the same gap — pinned separately because `-C` and `cd`
    # capture through DIFFERENT code paths (the git global-option scanner vs the
    # segment-head case), so a fix to one does not imply the other.
    local text='wt=/x; git -C "$wt" reset --hard' # lint-allow-unguarded-sandbox: text for the guard to classify, never run
    assert_decision "$MAIN_DIR" "$text" allow \
        "an unresolvable \`-C \$var\` falls back to cwd (documented gap, allow)"
}
test_failopen_unresolvable_dashC_cmdsubst() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" 'git -C "$(pwd)/.worktrees/issue-1" reset --hard' allow \
        "an unresolvable \`-C \$(...)\` falls back to cwd (documented gap, allow)"
}
test_failopen_tilde_user_form() {
    jq_required || return 0
    # `~user/...` is deliberately NOT expanded (it would need a passwd lookup), so
    # it fails open. Pinned so the deliberate scope of the tilde fix is visible:
    # `~/` is expanded, `~user/` is not.
    assert_decision "$MAIN_DIR" "git -C ~nobody/wt reset --hard" allow \
        "a \`~user/\` path is NOT expanded and fails open (accepted gap, allow)"
}
