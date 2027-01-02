# shellcheck shell=bash
# What is denied — bash-guard Rule B tests (issue #1939 split).
#
# Covers a destructive git verb of the main session aimed at a peer worktree.
#
# Sourced by tests/validate-bash-guard-worktree.sh, which defines GUARD, REAL_BASH,
# REAL_GIT and GIT_SCRUB, and sources tests/lib/bash-guard-worktree-sandbox.sh BEFORE
# this file. This fragment only DEFINES test functions; the entry point dispatches them
# from its explicit ordered list.

# --- AC #1: main-session destructive git into a worktree is DENIED ----------
# Both targeting forms must decide identically: `-C` is what an orchestrator
# actually types (its polling and rebase paths use it), `cd &&` is the natural
# hand-typed alternative. A cwd-only implementation passes the second and fails
# the first, which is precisely the realistic case.
test_deny_reset_hard_dashC() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git -C $WT_DIR reset --hard" deny \
        "main-session \`git -C <wt> reset --hard\` is DENIED (the #662 incident)"
}
test_deny_reset_hard_cd() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "cd $WT_DIR && git reset --hard" deny \
        "main-session \`cd <wt> && git reset --hard\` is DENIED (same decision as -C)"
}
test_deny_reset_hard_relative_dashC() {
    jq_required || return 0
    # A relative -C must resolve against the payload cwd, not be skipped.
    assert_decision "$MAIN_DIR" "git -C .worktrees/issue-1 reset --hard" deny \
        "a RELATIVE \`-C\` resolves against cwd and is DENIED"
}
test_deny_reset_hard_relative_cd() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "cd .worktrees/issue-1 && git reset --hard" deny \
        "a RELATIVE \`cd\` resolves against cwd and is DENIED"
}
test_deny_git_clean() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git -C $WT_DIR clean -fd" deny \
        "main-session \`git -C <wt> clean -fd\` is DENIED"
}
test_deny_git_checkout_dashdash() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git -C $WT_DIR checkout -- seed.txt" deny \
        "main-session \`git -C <wt> checkout -- <file>\` is DENIED"
}
test_deny_chained_after_poll() {
    jq_required || return 0
    # The realistic shape: a poll the orchestrator legitimately runs, with the
    # destructive verb chained after it.
    assert_decision "$MAIN_DIR" "git status && git -C $WT_DIR reset --hard" deny \
        "a destructive verb CHAINED after a legitimate poll is DENIED"
}
# A scratch path that Rule A refuses for its spelling (#1912) must not end the walk
# for the main session, or the reset after it is never seen.
test_deny_reset_after_odd_scratch_rm() {
    jq_required || return 0
    local cmd
    for cmd in 'rm -rf /tmp/{a,b}' 'rm /tmp/a $(echo b)' 'truncate -s 0 /tmp/$v'; do
        assert_decision "$MAIN_DIR" "$cmd; git -C $WT_DIR reset --hard" deny "git reset after: $cmd"
    done
}
# The walk must go on after any command the main session may run (#1922): each of
# these used to end it, which hid the git verb behind it.
test_deny_reset_after_allowed_command() {
    jq_required || return 0
    local first force
    for first in 'rm live' 'rm -rf /tmp/a' 'mv a b' 'truncate -s 0 live' \
        'echo x > live' 'git reset --hard' 'git clean -fd' 'git checkout -- seed.txt' \
        "git -C $MAIN_DIR reset --hard" "git worktree remove --force $MAIN_DIR" \
        'git reset --hard; rm live; git clean -fd'; do
        for force in 0 1; do
            BASH_GUARD_FORCE_BASH=$force assert_decision "$MAIN_DIR" \
                "$first; git -C $WT_DIR reset --hard" deny "reset after (force_bash=$force): $first"
            BASH_GUARD_FORCE_BASH=$force assert_decision "$MAIN_DIR" \
                "$first" allow "alone (force_bash=$force): $first"
        done
    done
    # Every verb is reached that way, and so is a `cd` after the first command.
    for first in "git -C $WT_DIR clean -fd" "git -C $WT_DIR checkout -- seed.txt" \
        "git worktree remove --force $WT_DIR" "cd $WT_DIR && git reset --hard"; do
        assert_decision "$MAIN_DIR" "rm live; $first" deny "after an rm: $first"
    done
    assert_decision "$MAIN_DIR" "git -C $WT_DIR reset --hard; rm live" deny "the reset comes first"
    assert_decision "$WT_DIR" "rm live; git reset --hard" allow "own worktree, after an rm"
    # An allowed verb in the caller's own worktree, or aimed at nothing, goes on too.
    command mkdir -p "$FIXTURE/plain"
    for force in 0 1; do
        BASH_GUARD_FORCE_BASH=$force assert_decision "$WT_DIR" \
            "git reset --hard; git -C $WT2_DIR reset --hard" deny "own reset first (force_bash=$force)"
        BASH_GUARD_FORCE_BASH=$force assert_decision "$MAIN_DIR" \
            "git -C $FIXTURE/none reset --hard; git -C $WT_DIR reset --hard" deny \
            "missing directory first (force_bash=$force)"
        BASH_GUARD_FORCE_BASH=$force assert_decision "$MAIN_DIR" \
            "git -C $FIXTURE/plain reset --hard; git -C $WT_DIR reset --hard" deny \
            "a directory outside any repo first (force_bash=$force)"
    done
    # The header lists this cost: a subshell's `cd` counts.
    assert_decision "$MAIN_DIR" "rm x; (cd $WT_DIR && ls); git reset --hard" deny "cd in a subshell"
}
# `NAME=/path` before git hid the verb (#1923). A `cd` behind one is still not
# followed: it could move a denied command's target and allow it.
test_path_assignment_before_git() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "FOO=/x git -C $WT_DIR reset --hard" deny "git behind NAME=/path"
    assert_decision "$WT_DIR" "cd $WT2_DIR; FOO=/x cd $WT_DIR; git reset --hard" deny \
        "a cd behind NAME=/path does not change the target"
}

# The same for a redirect and for a wrapper's options (#1959).
test_prefix_before_git() {
    jq_required || return 0
    local prefix
    for prefix in '2>/dev/null' '>&2' 'env -i' 'timeout 5' 'env --chdir=/x'; do
        assert_decision "$MAIN_DIR" "$prefix git -C $WT_DIR reset --hard" deny "git behind $prefix"
        assert_decision "$WT_DIR" "cd $WT2_DIR; $prefix cd $WT_DIR; git reset --hard" deny \
            "a cd behind $prefix does not change the target"
    done
    assert_decision "$MAIN_DIR" "/bin/git -C $WT_DIR reset --hard" deny "git by its bin path" # lint-allow-path: input for the guard
}
test_deny_cd_persists_across_segments() {
    jq_required || return 0
    # A `cd` is a property of the SHELL, not of the next command, so it must still
    # be in effect after an intervening segment. `cd <wt> && git status && git
    # reset --hard` resets the worktree just as surely as the two-segment form.
    assert_decision "$MAIN_DIR" "cd $WT_DIR && git status && git reset --hard" deny \
        "a \`cd\` still applies after an INTERVENING segment (DENY)"
}
test_deny_tilde_path_to_worktree() {
    jq_required || return 0
    # #662 pre-PR review (BLOCKING, dynamically repro'd): a `~`-prefixed operand
    # is not absolute, so before the fix it was glued onto cwd as `<cwd>/~/wt` —
    # a nonexistent path — and the `-d` check fail-opened. The IDENTICAL worktree
    # denied via an absolute path and ALLOWED via `~`. Tilde is a routine idiom,
    # so that was a live silent bypass, not an exotic edge.
    #
    # Needs a worktree genuinely reachable under $HOME, which the shared $FIXTURE
    # (under /tmp) is not — so this case builds its own. Skips rather than
    # silently passing if $HOME is unusable, since a bogus path would fail-open
    # and the test would "pass" while measuring nothing.
    if [ -z "${HOME:-}" ] || [ ! -d "$HOME" ] || [ ! -w "$HOME" ]; then
        skip_test "HOME unset or not writable"
        return 0
    fi
    local sb rel
    sb="$(command mktemp -d "$HOME/bgwt-tilde.XXXXXX" 2>/dev/null)" || {
        skip_test "could not create a sandbox under HOME"
        return 0
    }
    git_clean -C "${sb:?}" init -q
    git_clean -C "${sb:?}" config user.email "test@example.com"
    git_clean -C "${sb:?}" config user.name "Test"
    printf 'x\n' >"$sb/f"
    git_clean -C "${sb:?}" add f
    git_clean -C "${sb:?}" -c commit.gpgsign=false commit -qm s
    git_clean -C "${sb:?}" worktree add -q -b tilde-wt "$sb/wt" >/dev/null 2>&1
    rel="${sb#"$HOME"/}"

    # Control: the ABSOLUTE path to this worktree must deny. Without it a `~`
    # allow could be blamed on the sandbox rather than on tilde handling.
    assert_decision "$sb" "git -C $sb/wt reset --hard" deny \
        "control: the same worktree DENIES via an absolute path"
    assert_decision "$sb" "git -C ~/$rel/wt reset --hard" deny \
        "a \`~/\`-prefixed \`-C\` resolves via \$HOME and is DENIED (not silently bypassed)"
    assert_decision "$sb" "cd ~/$rel/wt && git reset --hard" deny \
        "a \`~/\`-prefixed \`cd\` resolves via \$HOME and is DENIED"
    # And the expansion must not over-reach: ~ pointing at a NON-worktree allows.
    assert_decision "$sb" "git -C ~/$rel reset --hard" allow \
        "a \`~/\` path at a PRIMARY checkout still ALLOWS (expansion is not a blanket deny)"

    # #665: the same must hold for the POSITIONAL operand. That arm passes `~`
    # forms through unexpanded by design — _rule_b_check owns the single $HOME
    # expansion — so this pins that the operand actually reaches it rather than
    # being glued onto a base and lost, which is the #662 bypass in a new
    # spelling. Reuses this sandbox because a `~`-reachable worktree is the
    # expensive part of the setup.
    assert_decision "$sb" "git worktree remove --force ~/$rel/wt" deny \
        "#665: a \`~/\`-prefixed POSITIONAL path resolves via \$HOME and is DENIED"
    assert_decision "$sb" "git worktree remove --force ~/$rel" allow \
        "#665: a \`~/\` positional path at a PRIMARY checkout still ALLOWS"

    command rm -rf "$sb"
}
test_deny_peer_to_peer() {
    jq_required || return 0
    # Golem A reaching into golem B's tree. Both are linked worktrees, so this is
    # only catchable by comparing git-DIRS — worktree-ness alone cannot see it.
    assert_decision "$WT_DIR" "git -C $WT2_DIR reset --hard" deny \
        "a golem reaching into a PEER golem's worktree is DENIED"
}
test_deny_reason_is_actionable() {
    jq_required || return 0
    run_guard "$MAIN_DIR" "git -C $WT_DIR reset --hard"
    assert_valid_json "$GUARD_OUT" "deny output is valid JSON"
    local reason
    reason="$(printf '%s' "$GUARD_OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null)"
    assert_contains "$reason" "$WT_DIR" "deny reason names the worktree it blocked"
    assert_contains "$reason" "worktree-rm.sh" "deny reason points at the sanctioned teardown path"
    assert_contains "$reason" "status" "deny reason names the read-only alternative"
}
