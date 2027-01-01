# shellcheck shell=bash
# Which tree a command targets — bash-guard Rule B tests (issue #1939 split).
#
# Covers `-C`, `cd` and `~`, the targets that cannot be resolved, and the trees that
# stay allowed: the main checkout and the caller's own worktree.
#
# Sourced by tests/validate-bash-guard-worktree.sh, which defines GUARD, REAL_BASH,
# REAL_GIT and GIT_SCRUB, and sources tests/lib/bash-guard-worktree-sandbox.sh BEFORE
# this file. This fragment only DEFINES test functions; the entry point dispatches them
# from its explicit ordered list.

# --- AC #2: the MAIN checkout stays allowed (unchanged behavior) ------------
# Blocking these would break the human's own session — explicitly out of scope in
# the issue, and the one direction this change must never take.
test_allow_main_reset_hard() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git reset --hard" allow \
        "main-session \`git reset --hard\` in the MAIN checkout stays ALLOWED"
}
test_allow_main_git_clean() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git clean -fd" allow \
        "main-session \`git clean -fd\` in the MAIN checkout stays ALLOWED"
}
test_allow_main_checkout_dashdash() {
    jq_required || return 0
    assert_decision "$MAIN_DIR" "git checkout -- seed.txt" allow \
        "main-session \`git checkout -- <file>\` in the MAIN checkout stays ALLOWED"
}
test_allow_main_reset_hard_explicit_dashC() {
    jq_required || return 0
    # Naming the main checkout explicitly must decide the same as the bare form.
    assert_decision "$MAIN_DIR" "git -C $MAIN_DIR reset --hard" allow \
        "an explicit \`-C <main>\` stays ALLOWED (same as the bare form)"
}

# --- AC #2 (cont.): a golem's OWN worktree stays allowed -------------------
# THE load-bearing allow. A rule of "the target is a linked worktree" would deny
# these and break every golem — this is why the rule compares git-dirs.
test_allow_dashC_does_not_leak_to_later_git() {
    jq_required || return 0
    # `-C` binds to ITS OWN git invocation. A poll under `-C <wt>` followed by a
    # reset of the MAIN checkout must resolve the reset against cwd, not inherit
    # the poll's `-C`. Getting this wrong denies a legitimate main-checkout reset
    # merely because an earlier command in the same line mentioned a worktree.
    assert_decision "$MAIN_DIR" "git -C $WT_DIR status && git reset --hard" allow \
        "a \`-C\` does NOT leak into a LATER git invocation (stays ALLOW)"
}
test_allow_later_cd_overrides_earlier() {
    jq_required || return 0
    # Last `cd` wins, as the shell would have it.
    assert_decision "$MAIN_DIR" "cd $WT_DIR && cd $MAIN_DIR && git reset --hard" allow \
        "a LATER \`cd\` back to the main checkout overrides an earlier one (ALLOW)"
}
test_deny_explicit_dashC_overrides_cd() {
    jq_required || return 0
    # `-C` beats an ambient `cd`, in both directions: here it re-targets a
    # main-checkout cwd onto the worktree, which must DENY.
    assert_decision "$MAIN_DIR" "cd $MAIN_DIR && git -C $WT_DIR reset --hard" deny \
        "an explicit \`-C <wt>\` overrides an earlier \`cd <main>\` (DENY)"
}
test_deny_repeated_dashC_chains() {
    jq_required || return 0
    # #662 review cycle 2 (BLOCKING, dynamically repro'd): real git treats
    # successive `-C` as chained chdirs, so `-C a -C b` targets `<cwd>/a/b`.
    # Resolving only the LAST operand pointed at `<cwd>/b` instead — and when some
    # unrelated `<cwd>/b` is itself a linked worktree, that is a WRONG-TREE deny
    # (naming a worktree the command never touched), not merely a missed one.
    #
    # The fixture makes the two paths genuinely different worktrees, so a decision
    # that named the wrong one cannot pass: the assertion reads the worktree path
    # out of the deny reason rather than just checking deny-vs-allow.
    # BOTH paths must be real, DIFFERENT worktrees. Building only `a/b` would make
    # the pre-fix code resolve `<cwd>/b` — a path that then does not exist — so it
    # would fail-open to ALLOW and the test would pass against a plain revert while
    # never exercising the historically-real failure: denying by NAMING an
    # unrelated but real worktree (#662 review cycle 3 caught exactly this
    # incomplete fixture).
    git_clean -C "${MAIN_DIR:?}" worktree add -q -b chain-real "$MAIN_DIR/a/b" >/dev/null 2>&1 || {
        skip_test "could not build the chained-C fixture (a/b)"
        return 0
    }
    git_clean -C "${MAIN_DIR:?}" worktree add -q -b chain-decoy "$MAIN_DIR/b" >/dev/null 2>&1 || {
        skip_test "could not build the chained-C decoy (b)"
        return 0
    }
    run_guard "$MAIN_DIR" "git -C a -C b reset --hard"
    assert_equals "deny" "$(decision "$GUARD_OUT")" "chained \`-C a -C b\` into a worktree is DENIED"
    local reason
    reason="$(printf '%s' "$GUARD_OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null)"
    # Assert on the NAMED tree, not deny-vs-allow: with the decoy present, the
    # pre-fix code denies too — just naming the wrong worktree.
    assert_contains "$reason" "$MAIN_DIR/a/b" \
        "chained \`-C\` names the REAL target (<cwd>/a/b)"
    assert_not_contains "$reason" "worktree \`$MAIN_DIR/b\`" \
        "chained \`-C\` does NOT name the decoy (<cwd>/b) — the wrong-tree deny"
    # An ABSOLUTE operand resets the chain, exactly as chdir does.
    run_guard "$MAIN_DIR" "git -C a -C $WT_DIR reset --hard"
    reason="$(printf '%s' "$GUARD_OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null)"
    assert_contains "$reason" "$WT_DIR" \
        "an ABSOLUTE \`-C\` resets the chain rather than appending"
}
test_failopen_chain_poisoned_by_later_var() {
    jq_required || return 0
    # #662 review cycle 3 (BLOCKING, dynamically repro'd): git re-chdirs on EVERY
    # `-C`, so a later unresolvable `-C "$var"` fully re-targets the tree. Trusting
    # the chain accumulated from an earlier LITERAL operand decided about a tree
    # the command may never touch — a wrong-tree DENY here (it named `a/b`).
    # The whole invocation must fall back to the cwd-only fail-open path.
    run_guard "$MAIN_DIR" 'git -C a/b -C "$var" reset --hard' # lint-allow-unguarded-sandbox: text for the guard to classify, never run
    assert_equals "allow" "$(decision "$GUARD_OUT")" \
        "an unresolvable LATER \`-C\` poisons the whole chain (fail-open, not a stale wrong-tree deny)"
}
test_failopen_chain_poisoned_by_earlier_var() {
    jq_required || return 0
    # The REVERSE operand order from the test above. `git_C_bad` is set on the
    # unresolvable branch and never cleared, so an unresolvable FIRST operand must
    # keep poisoning the invocation even though a literal follows it. Distinct
    # code path from later-unresolvable (the flag must SURVIVE a subsequent
    # successful capture rather than merely be set by the last one), and an
    # off-by-one that only poisoned on the final operand would pass the sibling
    # test while failing this one (#662 review cycle 4).
    run_guard "$MAIN_DIR" 'git -C "$var" -C .worktrees/issue-1 reset --hard' # lint-allow-unguarded-sandbox: text for the guard to classify, never run
    assert_equals "allow" "$(decision "$GUARD_OUT")" \
        "an unresolvable EARLIER \`-C\` still poisons the chain (flag survives a later literal)"
}
test_all_three_verbs_share_target_resolution() {
    jq_required || return 0
    # `_rule_b_target` was extracted so the poison/chain rule lives in ONE place
    # for the `-C`-targeted Rule B verbs — the harden-one-knob-grep-every-sibling
    # class. That invariant is only worth stating if it is checked: exercise
    # `clean` and `checkout --` through the SAME shapes `reset --hard` is tested
    # with, so a future edit that special-cases one verb's call site is caught.
    #
    # #665's `worktree remove --force` is deliberately NOT in this loop: it takes
    # its target POSITIONALLY, so it does not share these `-C` shapes at all. It
    # falls back to `_rule_b_target` only when its positional operand is absent
    # or unresolvable, which its own fixtures cover. Adding it here would assert
    # a resolution path it does not use.
    local v
    for v in "clean -fd" "checkout -- seed.txt"; do
        run_guard "$MAIN_DIR" "git -C $WT_DIR $v"
        assert_equals "deny" "$(decision "$GUARD_OUT")" \
            "\`git $v\` into a peer worktree is DENIED (shares target resolution)"
        run_guard "$MAIN_DIR" "git -C a/b -C \"\$var\" $v" # lint-allow-unguarded-sandbox: text for the guard to classify, never run
        assert_equals "allow" "$(decision "$GUARD_OUT")" \
            "\`git $v\` honors the poisoned chain (shares target resolution)"
        run_guard "$WT_DIR" "git $v"
        assert_equals "allow" "$(decision "$GUARD_OUT")" \
            "\`git $v\` in its OWN worktree is ALLOWED (shares target resolution)"
    done
}
test_deny_tilde_mid_chain() {
    jq_required || return 0
    # #662 review cycle 3 (BLOCKING, dynamically repro'd): once folded into the
    # chain, a mid-chain tilde becomes `a/~`, which matched neither `~` nor `~/*`
    # at the end, so it was never expanded — it landed on the nonexistent
    # `<cwd>/a/~` and fail-opened. A LEADING tilde only worked by string-shape
    # luck. Expansion is now per-operand, and an expanded (absolute) tilde resets
    # the chain like any absolute operand.
    if [ -z "${HOME:-}" ] || [ ! -d "$HOME" ] || [ ! -w "$HOME" ]; then
        skip_test "HOME unset or not writable"
        return 0
    fi
    local sb rel
    sb="$(command mktemp -d "$HOME/bgwt-midchain.XXXXXX" 2>/dev/null)" || {
        skip_test "could not create a sandbox under HOME"
        return 0
    }
    git_clean -C "${sb:?}" init -q
    git_clean -C "${sb:?}" config user.email "test@example.com"
    git_clean -C "${sb:?}" config user.name "Test"
    printf 'x\n' >"$sb/f"
    git_clean -C "${sb:?}" add f
    git_clean -C "${sb:?}" -c commit.gpgsign=false commit -qm s
    git_clean -C "${sb:?}" worktree add -q -b midchain-wt "$sb/wt" >/dev/null 2>&1
    rel="${sb#"$HOME"/}"

    run_guard "$MAIN_DIR" "git -C a -C ~/$rel/wt reset --hard"
    assert_equals "deny" "$(decision "$GUARD_OUT")" \
        "a MID-CHAIN \`~/\` operand is expanded and DENIED (not silently fail-opened)"
    local reason
    reason="$(printf '%s' "$GUARD_OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null)"
    assert_contains "$reason" "$sb/wt" \
        "the expanded mid-chain tilde RESETS the chain (names \$HOME/../wt, not <cwd>/a/...)"

    command rm -rf "$sb"
}
test_deny_bare_tilde_operand() {
    jq_required || return 0
    # The `"~")` arm of the expansion `case` (bare tilde, no trailing slash) had no
    # dynamic coverage — a refactor could silently drop it. Needs $HOME to BE a
    # worktree, which is not arrangeable, so assert the observable half: a bare `~`
    # resolves to $HOME (a real directory, hence a decision) rather than being
    # glued onto cwd as the nonexistent `<cwd>/~`.
    if [ -z "${HOME:-}" ] || [ ! -d "$HOME" ]; then
        skip_test "HOME unset or missing"
        return 0
    fi
    assert_decision "$MAIN_DIR" "git -C ~ reset --hard" allow \
        "a BARE \`~\` operand resolves to \$HOME (not <cwd>/~) and allows there"
}
test_failopen_git_dir_env_var() {
    jq_required || return 0
    # `GIT_DIR=<wt>/.git git reset --hard` is a documented targeting gap: the env
    # var is not parsed as a Rule B target, so the command resolves against cwd.
    # Pinned so the documented behavior is asserted rather than assumed.
    assert_decision "$MAIN_DIR" "GIT_DIR=$WT_DIR/.git git reset --hard" allow \
        "a \`GIT_DIR=\` env-var target is not detected and fails open (documented gap)"
}
test_failopen_separated_git_dir_flag() {
    jq_required || return 0
    # Likewise the separated `--git-dir <p>` form: consumed as a global option so
    # the VERB is still detected, but never re-parsed as a target.
    assert_decision "$MAIN_DIR" "git --git-dir $WT_DIR/.git reset --hard" allow \
        "a separated \`--git-dir <p>\` target is not detected and fails open (documented gap)"
}
test_allow_own_worktree_bare() {
    jq_required || return 0
    assert_decision "$WT_DIR" "git reset --hard" allow \
        "a golem resetting ITS OWN worktree (bare) stays ALLOWED"
}
test_allow_own_worktree_dashC() {
    jq_required || return 0
    assert_decision "$WT_DIR" "git -C $WT_DIR reset --hard" allow \
        "a golem resetting its own worktree via explicit \`-C\` stays ALLOWED"
}
test_allow_own_worktree_clean() {
    jq_required || return 0
    assert_decision "$WT_DIR" "git clean -fd" allow \
        "a golem running \`git clean\` in its OWN worktree stays ALLOWED"
}
test_allow_own_worktree_subdir() {
    jq_required || return 0
    # cwd deeper than the worktree root still resolves to the same git-dir.
    command mkdir -p "$WT_DIR/sub"
    assert_decision "$WT_DIR/sub" "git reset --hard" allow \
        "a golem in a SUBDIR of its own worktree stays ALLOWED"
}
