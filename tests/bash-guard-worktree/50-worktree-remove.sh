# shellcheck shell=bash
# `git worktree remove --force` — bash-guard Rule B tests (issue #1939 split).
#
# Covers the fourth verb (#665), whose target is a positional path.
#
# Sourced by tests/validate-bash-guard-worktree.sh, which defines GUARD, REAL_BASH,
# REAL_GIT and GIT_SCRUB, and sources tests/lib/bash-guard-worktree-sandbox.sh BEFORE
# this file. This fragment only DEFINES test functions; the entry point dispatches them
# from its explicit ordered list.

# ===========================================================================
# #665 — `git worktree remove --force` joins the Rule B deny-set
# ===========================================================================
# The FORCED form only. Plain `git worktree remove` refuses a dirty tree on its
# own, so it has no unrecoverable work to destroy; denying it would block a safe
# verb and push operators toward `--force`, which is backwards.
#
# TARGET RESOLUTION IS THE WHOLE TEST. `worktree remove` names its target
# POSITIONALLY, unlike the other three verbs which take `-C`. During
# implementation the first draft dropped only ONE token before scanning operands,
# so it read the literal word `remove` as the path — that resolves to a
# nonexistent dir and FAIL-OPENS, i.e. every deny fixture below silently allowed
# while the code looked right. A fixture set that only checked "safe things still
# allow" would have passed that draft, which is why the deny cases are asserted
# per-form rather than once.
test_deny_worktree_remove_force() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git worktree remove --force $WT_DIR" deny \
        "#665 deny: \`git worktree remove --force <peer-wt>\`"
}
test_deny_worktree_remove_f_short() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git worktree remove -f $WT_DIR" deny \
        "#665 deny: the \`-f\` short form"
}
test_deny_worktree_remove_doubled_f() {
    jq_required || return 0
    # `-f -f` is what git demands when the worktree ALSO holds untracked files —
    # i.e. the case with the most to lose, so it must not slip through.
    assert_decision "$MAIN_DIR" "git worktree remove -f -f $WT_DIR" deny \
        "#665 deny: the doubled \`-f -f\` form (untracked-files case)"
    assert_decision "$MAIN_DIR" "git worktree remove --force --force $WT_DIR" deny \
        "#665 deny: the doubled \`--force --force\` form"
}
test_deny_worktree_remove_quoted() {
    jq_required || return 0
    # The arm strips surrounding quotes off the scanned token, and quoting a path
    # is the NORMAL way to write this command — so the branch is both reachable
    # and the common case. Left unfixtured it could mis-strip into a bogus path
    # that fails the `-d` test and silently fail-opens (#677 review, deferrable).
    # NOTE the quoting: `run_guard` JSON-encodes the command with `jq --arg`, so
    # the shell string here must already CONTAIN the literal `"` characters the
    # operator would type. Writing `\\\"` instead yields backslash-quote in the
    # payload — a token the parser rightly does not treat as a quoted path, which
    # is a broken fixture rather than a caught bug (it failed exactly that way
    # first, while the hook handled a genuine double-quoted command correctly).
    assert_decision "$MAIN_DIR" 'git worktree remove --force "'"$WT_DIR"'"' deny \
        "#665 deny: a DOUBLE-quoted positional path"
    assert_decision "$MAIN_DIR" "git worktree remove --force '$WT_DIR'" deny \
        "#665 deny: a SINGLE-quoted positional path"
}
test_deny_worktree_remove_relative() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git worktree remove --force .worktrees/issue-1" deny \
        "#665 deny: a RELATIVE positional path resolves against cwd"
}
test_deny_worktree_remove_peer_to_peer() {
    jq_required || return 0
    assert_decision "$WT2_DIR" "git worktree remove --force $WT_DIR" deny \
        "#665 deny: peer worktree -> peer worktree"
}
test_deny_worktree_remove_after_dashdash() {
    jq_required || return 0
    # `--` ends option parsing; the path still follows it and must still resolve.
    assert_decision "$MAIN_DIR" "git worktree remove --force -- $WT_DIR" deny \
        "#665 deny: path after a \`--\` separator"
}
test_deny_worktree_remove_chained_after_poll() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git worktree list && git worktree remove --force $WT_DIR" deny \
        "#665 deny: chained after a benign poll"
}
test_deny_worktree_remove_reason_actionable() {
    jq_required || return 0
    run_guard "$MAIN_DIR" "git worktree remove --force $WT_DIR"
    local reason
    reason="$(printf '%s' "$GUARD_OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null)"
    assert_contains "$reason" "worktree-rm.sh" \
        "#665: the deny reason points at the sanctioned teardown script"
    assert_contains "$reason" "$WT_DIR" \
        "#665: the deny reason names the target worktree"
}

# --- #665 scope boundary: the UNforced verb stays allowed -------------------
# This is the deliberate scope decision recorded in the hook header, so it gets a
# fixture rather than only a comment.
test_allow_worktree_remove_unforced() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git worktree remove $WT_DIR" allow \
        "#665 scope: plain \`worktree remove\` (no --force) stays ALLOWED"
}
test_allow_worktree_remove_own_tree() {
    jq_required || return 0
    assert_decision "$WT_DIR" "git worktree remove --force $WT_DIR" allow \
        "#665: a session force-removing its OWN worktree is allowed"
}
test_allow_worktree_remove_primary_target() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git worktree remove --force $MAIN_DIR" allow \
        "#665: a PRIMARY-checkout target is allowed (not a linked worktree)"
}
test_allow_worktree_other_subcommands() {
    jq_required || return 0
    # Only `remove` is destructive. `list`/`prune`/`add` must not be swept in by a
    # too-broad `worktree` arm — `list` in particular is what polling uses.
    assert_decision "$MAIN_DIR" "git worktree list --porcelain" allow \
        "#665 scope: \`worktree list\` (polling) stays allowed"
    assert_decision "$MAIN_DIR" "git worktree prune" allow \
        "#665 scope: \`worktree prune\` stays allowed"
    assert_decision "$MAIN_DIR" "git worktree add -f $MAIN_DIR/.worktrees/issue-9" allow \
        "#665 scope: \`worktree add -f\` is not a removal (the -f must not match alone)"
}
# --- #665: the positional path COMBINES with the -C/cd context --------------
# Review cycle 1 of PR #677 found (and a live fixture confirmed) that the first
# version of this arm assigned `matched_dir="$_wt_path"` outright, discarding any
# `-C`/`cd` seen earlier. git resolves a RELATIVE operand against its effective
# cwd, which both of those move — so `cd <peer-wt> && git worktree remove --force
# .` deleted the peer worktree while the guard resolved `.` against the PAYLOAD
# cwd, saw the primary checkout, and ALLOWED it.
#
# That is NOT the documented fail-open direction (decline to resolve → allow); it
# computed a confidently WRONG target. Same class as #662's unexpanded-`~`
# bypass, which is why every spelling of one target is asserted here: a guard is
# only as good as its least-specific spelling.
test_deny_worktree_remove_cd_dot() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "cd $WT_DIR && git worktree remove --force ." deny \
        "#665 deny: \`cd <peer-wt> && remove --force .\` (cycle-1 BLOCKING bypass)"
}
test_deny_worktree_remove_dashC_dot() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git -C $WT_DIR worktree remove --force ." deny \
        "#665 deny: \`-C <peer-wt> … remove --force .\` (cycle-1 BLOCKING bypass)"
}
test_deny_worktree_remove_dashC_dotdot() {
    jq_required || return 0
    # `..` traversal from one peer to another: the relative operand only names the
    # real target once joined onto the `-C` base.
    assert_decision "$MAIN_DIR" "git -C $WT2_DIR worktree remove --force ../issue-1" deny \
        "#665 deny: \`-C <peer-B> … remove --force ../<peer-A>\`"
}
test_deny_worktree_remove_cd_dotdot() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "cd $WT2_DIR && git worktree remove --force ../issue-1" deny \
        "#665 deny: \`cd <peer-B> && remove --force ../<peer-A>\`"
}
test_allow_worktree_remove_own_tree_dot() {
    jq_required || return 0
    # The other direction of the same mechanism: a golem force-removing ITS OWN
    # worktree via a bare `.` must still be ALLOWED. This is the clause that keeps
    # golems working, and a fix that merely denied everything relative would break
    # it — so it is asserted alongside the denies rather than trusted.
    assert_decision "$WT_DIR" "git worktree remove --force ." allow \
        "#665 allow: a golem force-removing its OWN worktree via bare \`.\`"
}
test_allow_worktree_remove_cd_main_dot() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "cd $MAIN_DIR && git worktree remove --force ." allow \
        "#665 allow: \`cd <main> && remove --force .\` targets a primary checkout"
}
test_failopen_worktree_remove_dashled_basename() {
    jq_required || return 0
    # The OTHER documented gap (#677 review cycle 4). Its sibling above got a
    # fixture and this one did not, which is the asymmetry worth removing: a gap
    # asserted only in a comment drifts silently, and "documented" then means
    # nothing. `-mytree` is read as a flag by the operand scanner, so the target
    # falls back to the -C/cd/cwd base — here the MAIN checkout, a primary tree,
    # hence allow. Asserting current behavior so a future scanner fix fails here
    # and flips it deliberately.
    assert_decision "$MAIN_DIR" "git worktree remove --force -mytree" allow \
        "#665 documented gap: a dash-led basename is read as a flag (fail-open)"
    # The `--`-separated spelling IS handled — the header claims this, so pin it.
    # Without this the doc's "the -- form works" sentence is unverified prose.
    assert_decision "$MAIN_DIR" "git worktree remove --force -- $WT_DIR" deny \
        "#665: the \`--\`-separated spelling still resolves and DENIES"
}
test_failopen_worktree_remove_space_in_path() {
    jq_required || return 0
    # DOCUMENTED GAP (#677 review cycle 2), pinned so it stays a decision rather
    # than drifting silently: operands are IFS-split like everywhere else in this
    # hook, so a path containing a space yields only its first fragment, which
    # resolves nowhere and fail-opens. Asserting the CURRENT behavior means a
    # future change that closes the gap fails here loudly and gets to flip this
    # to `deny` deliberately — the alternative (no fixture) lets it flip either
    # way unnoticed.
    local sb="$FIXTURE/spacerepo"
    command mkdir -p "$sb"
    git_clean -C "${sb:?}" init -q
    git_clean -C "${sb:?}" config user.email "test@example.com"
    git_clean -C "${sb:?}" config user.name "Test"
    printf 'x\n' >"$sb/f"
    git_clean -C "${sb:?}" add f
    git_clean -C "${sb:?}" -c commit.gpgsign=false commit -qm s
    git_clean -C "${sb:?}" worktree add -q -b spacewt "$sb/my wt" >/dev/null 2>&1
    local sbc
    sbc="$(cd "$sb" && pwd)"

    # Control FIRST: the same worktree via a space-free path must DENY, so an
    # allow below is attributable to the space and not to a broken sandbox.
    git_clean -C "${sb:?}" worktree add -q -b nospacewt "$sb/nospace" >/dev/null 2>&1
    assert_decision "$sbc" "git worktree remove --force $sbc/nospace" deny \
        "control: a space-FREE path in the same repo DENIES"
    assert_decision "$sbc" "git worktree remove --force \"$sbc/my wt\"" allow \
        "#665 documented gap: a path with a SPACE fail-opens (IFS split, not a shell parser)"
}
test_failopen_worktree_remove_unresolvable_path() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" 'git worktree remove --force $wt' allow \
        "#665 fail-open: an unresolvable \$var positional operand"
    assert_decision "$MAIN_DIR" 'git worktree remove --force $(cat p)' allow \
        "#665 fail-open: an unresolvable command-substitution operand"
}
