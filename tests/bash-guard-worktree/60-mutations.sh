# shellcheck shell=bash
# Mutation checks — bash-guard Rule B tests (issue #1939 split).
#
# Covers whether the fixtures in the other fragments can fail at all.
#
# Sourced by tests/validate-bash-guard-worktree.sh, which defines GUARD, REAL_BASH,
# REAL_GIT and GIT_SCRUB, and sources tests/lib/bash-guard-worktree-sandbox.sh BEFORE
# this file. This fragment only DEFINES test functions; the entry point dispatches them
# from its explicit ordered list.

# ===========================================================================
# MUTATION CHECKS (AC #5)
# ===========================================================================
# A fixture that passes both WITH and WITHOUT the fix proves nothing. Each mutant
# below is a copy of the real hook and its parts with ONE behaviour deliberately broken; the
# assertions verify the fixtures above actually flip. If a mutant fails to build
# (its sed anchor no longer matches the source) the test FAILS rather than
# silently measuring an unmutated copy — a mutation check that quietly tests the
# real hook is worse than none, since it reports confidence it never earned.

# mutant_build <name> <sed-expr>: copy the guard and its parts to a directory of their
# own, apply the patch to every file, and echo the path of the patched entry point.
# Echoes "" when the patch changed nothing, or when the copy cannot load a part: that
# guard allows everything, so every check that a deny flips to allow would pass (#1939).
mutant_build() {
    local name="$1" expr="$2" file changed=0 err
    local out="$FIXTURE/mutant-$name"
    command mkdir -p "$out"
    for file in "${GUARD%.sh}"*.sh; do
        command sed "$expr" "$file" >"$out/${file##*/}" 2>/dev/null || return 0
        command cmp -s "$file" "$out/${file##*/}" || changed=1
    done
    [ "$changed" = "1" ] || return 0
    err="$(printf '%s' '{"tool_input":{"command":"true"}}' |
        "$REAL_BASH" "$out/bash-guard.sh" 2>&1)" || return 0
    [ -z "$err" ] || return 0
    printf '%s' "$out/bash-guard.sh"
}

# mutant_syntax_ok <entry-point>: every file of the mutant parses.
mutant_syntax_ok() {
    local file
    for file in "${1%.sh}"*.sh; do
        "$REAL_BASH" -n "$file" || return 1
    done
}

# The two ways mutant_build must refuse, so that no mutant passes without being one.
test_mutant_build_refuses() {
    assert_equals "" "$(mutant_build noanchor 's#no such line#x#')" \
        "a patch that changes nothing builds no mutant"
    assert_equals "" "$(mutant_build unloadable 's#bash-guard-worktree\.sh#bash-guard-gone.sh#')" \
        "a mutant that cannot load a part is refused"
    assert_not_empty "$(mutant_build control 's#^DIAG_TAG=.*#DIAG_TAG=control#')" \
        "control: a working patch does build"
}

# --- Mutant 1: neuter the Rule B check --------------------------------------
# Restore the pre-#662 blanket main-session exemption by making _rule_b_check
# return immediately. Every DENY fixture must flip to
# ALLOW; any that does not was never testing Rule B.
test_mutation_neutered_gate() {
    jq_required || return 0
    local m
    m="$(mutant_build neutered 's#^    command -v git >/dev/null 2>&1 || return 0$#    return 0#')"
    assert_not_empty "$m" "mutant 1 built (the _rule_b_check anchor still matches the source)"
    [ -n "$m" ] || return 0

    # Sanity: the mutant must still be a working hook, not a syntax error — else
    # everything "allows" for the wrong reason and the check is vacuous.
    assert_true "mutant_syntax_ok \"$m\"" "mutant 1 is syntactically valid (allows are real, not crashes)"

    assert_decision "$MAIN_DIR" "git -C $WT_DIR reset --hard" allow \
        "MUTATION: neutering the gate makes \`-C <wt> reset --hard\` ALLOW (fixture is load-bearing)" "$m"
    assert_decision "$MAIN_DIR" "cd $WT_DIR && git reset --hard" allow \
        "MUTATION: neutering the gate makes \`cd <wt> && reset\` ALLOW (fixture is load-bearing)" "$m"
    assert_decision "$MAIN_DIR" "git -C .worktrees/issue-1 reset --hard" allow \
        "MUTATION: neutering the gate makes the RELATIVE -C form ALLOW" "$m"
    assert_decision "$MAIN_DIR" "git -C $WT_DIR clean -fd" allow \
        "MUTATION: neutering the gate makes \`clean -fd\` ALLOW" "$m"
    assert_decision "$MAIN_DIR" "git -C $WT_DIR checkout -- seed.txt" allow \
        "MUTATION: neutering the gate makes \`checkout --\` ALLOW" "$m"
    assert_decision "$MAIN_DIR" "git status && git -C $WT_DIR reset --hard" allow \
        "MUTATION: neutering the gate makes the CHAINED form ALLOW" "$m"
    assert_decision "$WT_DIR" "git -C $WT2_DIR reset --hard" allow \
        "MUTATION: neutering the gate makes PEER-to-PEER ALLOW" "$m"

    # And Rule A must survive the mutation — proof the mutant broke only Rule B,
    # so the flips above are attributable to the gate and nothing else.
    local payload out
    payload="$(jq -cn --arg w "$MAIN_DIR" \
        '{cwd:$w, agent_id:"a1", tool_name:"Bash", tool_input:{command:"rm -rf src/"}}')"
    out="$(printf '%s' "$payload" |
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" "$REAL_BASH" "$m" 2>/dev/null)" || true
    assert_equals "deny" "$(decision "$out")" \
        "MUTATION: mutant 1 still denies Rule A (it broke ONLY Rule B)"
}

# --- Mutant 2: force the cross-tree check positive -------------------------
# Mutant 1 can only ever prove the DENY set. This one pins the ALLOW set: skip
# the two "is this the caller's own tree" comparisons so ANY worktree target
# denies. The main-checkout and own-worktree fixtures must flip to DENY — which
# is what proves the rule's second clause (`target != own tree`) is actually
# doing work, rather than the whole thing reducing to "target is a worktree".
#
# The patch removes both the primary-checkout early-out and the own-tree
# early-out, i.e. every `|| return 0` guarding a git-dir comparison.
test_mutation_forced_cross_tree() {
    jq_required || return 0
    local m
    # `#` as the sed delimiter, not `|` — the anchors themselves contain `||`,
    # which would terminate the expression early and silently patch nothing.
    m="$(mutant_build forced 's#^    \[ "$tgt_git" != "$tgt_common" \] || return 0.*$#    :#; s#^    \[ "$tgt_git" != "$own_git" \] || return 0.*$#    :#')"
    assert_not_empty "$m" "mutant 2 built (the cross-tree-check anchors still match the source)"
    [ -n "$m" ] || return 0
    assert_true "mutant_syntax_ok \"$m\"" "mutant 2 is syntactically valid (denies are real, not crashes)"

    assert_decision "$MAIN_DIR" "git reset --hard" deny \
        "MUTATION: forcing the cross-tree check makes a MAIN-checkout reset DENY (allow-fixture is load-bearing)" "$m"
    assert_decision "$MAIN_DIR" "git clean -fd" deny \
        "MUTATION: forcing the cross-tree check makes a MAIN-checkout clean DENY" "$m"
    assert_decision "$WT_DIR" "git reset --hard" deny \
        "MUTATION: forcing the cross-tree check makes a golem's OWN-tree reset DENY (the clause that keeps golems working)" "$m"
    assert_decision "$WT_DIR" "git -C $WT_DIR reset --hard" deny \
        "MUTATION: forcing the cross-tree check makes an explicit own-tree \`-C\` DENY" "$m"

    # Polling must STILL allow under this mutant: it never reaches the git-dir
    # comparisons (no deny-set match), so a flip here would mean the deny-set
    # scope — not the cross-tree check — is what those fixtures actually measure.
    assert_decision "$MAIN_DIR" "git -C $WT_DIR status --porcelain" allow \
        "MUTATION: polling still ALLOWS under mutant 2 (it is gated by the VERB, not the tree)"
    assert_decision "$MAIN_DIR" "rm -rf $WT_DIR" allow \
        "MUTATION: \`rm -rf <wt>\` still ALLOWS under mutant 2 (git-verbs-only scope is independent)"
}

# --- Mutant 3: neuter the #665 worktree-remove arm --------------------------
# Mutants 1 and 2 predate #665 and CANNOT measure it: mutant 1 patches the
# Rule B check (so it flips the new fixtures for the OLD rule's reason) and mutant 2
# patches the git-dir comparisons (shared by every verb). Neither would notice if
# the `worktree` arm stopped matching entirely. Per this repo's
# mutate-every-RULE lesson, the rule added by a change needs its OWN mutant —
# the rule with zero failing mutants is exactly the one a mutation round exists
# to find.
#
# The patch makes the arm fall through by breaking its `remove` subcommand test,
# which is the arm's entry condition. Every #665 deny fixture must flip to allow;
# the pre-existing verbs must NOT flip (proof the mutant is scoped to #665).
test_mutation_neutered_worktree_arm() {
    jq_required || return 0
    local m
    m="$(mutant_build wtarm 's#^                    \[ "$_wt_sub" = "remove" \] || continue$#                    continue#')"
    assert_not_empty "$m" "mutant 3 built (the #665 worktree-arm anchor still matches the source)"
    [ -n "$m" ] || return 0
    assert_true "mutant_syntax_ok \"$m\"" "mutant 3 is syntactically valid (allows are real, not crashes)"

    assert_decision "$MAIN_DIR" "git worktree remove --force $WT_DIR" allow \
        "MUTATION: neutering the arm makes \`--force\` ALLOW (fixture is load-bearing)" "$m"
    assert_decision "$MAIN_DIR" "git worktree remove -f $WT_DIR" allow \
        "MUTATION: neutering the arm makes \`-f\` ALLOW" "$m"
    assert_decision "$MAIN_DIR" "git worktree remove -f -f $WT_DIR" allow \
        "MUTATION: neutering the arm makes \`-f -f\` ALLOW" "$m"
    assert_decision "$MAIN_DIR" "git worktree remove --force .worktrees/issue-1" allow \
        "MUTATION: neutering the arm makes the RELATIVE form ALLOW" "$m"
    assert_decision "$WT2_DIR" "git worktree remove --force $WT_DIR" allow \
        "MUTATION: neutering the arm makes PEER-to-PEER ALLOW" "$m"

    # Scope proof: the three original verbs must survive mutant 3 untouched. If
    # one of these flipped, the mutant is patching something shared and the
    # assertions above would be measuring the wrong rule.
    assert_decision "$MAIN_DIR" "git -C $WT_DIR reset --hard" deny \
        "MUTATION: mutant 3 still denies \`reset --hard\` (it broke ONLY the #665 arm)"
    assert_decision "$MAIN_DIR" "git -C $WT_DIR clean -fd" deny \
        "MUTATION: mutant 3 still denies \`clean\` (it broke ONLY the #665 arm)"
}

# --- Mutant 4: drop the --force requirement ---------------------------------
# The INVERSE direction. Mutant 3 proves the deny fixtures are load-bearing; this
# proves the ALLOW fixture is. Making the arm match regardless of `--force` must
# flip the unforced-remove allow to deny — otherwise that fixture is decoration
# and the documented `--force`-only scope is untested (the
# gate-and-evidence-converge tautology this repo has been bitten by).
test_mutation_force_requirement_dropped() {
    jq_required || return 0
    local m
    m="$(mutant_build wtforce 's#^                        \*" --force "\* | \*" -f "\*) ;;$#                        *) ;;#')"
    assert_not_empty "$m" "mutant 4 built (the --force-test anchor still matches the source)"
    [ -n "$m" ] || return 0
    assert_true "mutant_syntax_ok \"$m\"" "mutant 4 is syntactically valid (denies are real, not crashes)"

    assert_decision "$MAIN_DIR" "git worktree remove $WT_DIR" deny \
        "MUTATION: dropping the --force test makes the UNFORCED remove DENY (allow-fixture is load-bearing)" "$m"
    # And the forced form still denies — the mutant widened the rule, not broke it.
    assert_decision "$MAIN_DIR" "git worktree remove --force $WT_DIR" deny \
        "MUTATION: mutant 4 still denies the forced form (it only widened the match)" "$m"
}

# --- Mutant 5: restore the cycle-1 bypass -----------------------------------
# Re-introduce the exact defect review cycle 1 found: assign the positional path
# to `matched_dir` outright, discarding the `-C`/`cd` base. The relative-form
# denies must flip to ALLOW; the ABSOLUTE form must NOT flip (it never needed the
# base), which is what proves these fixtures measure the join specifically rather
# than the arm as a whole — mutant 3 already covers the arm.
test_mutation_positional_ignores_base() {
    jq_required || return 0
    local m
    m="$(mutant_build wtbase 's#^                        \*) matched_dir="\${_wt_base:+\$_wt_base/}\$_wt_path" ;;$#                        *) matched_dir="$_wt_path" ;;#')"
    assert_not_empty "$m" "mutant 5 built (the relative-join anchor still matches the source)"
    [ -n "$m" ] || return 0
    assert_true "mutant_syntax_ok \"$m\"" "mutant 5 is syntactically valid (allows are real, not crashes)"

    assert_decision "$MAIN_DIR" "cd $WT_DIR && git worktree remove --force ." allow \
        "MUTATION: dropping the base makes \`cd <wt> && remove .\` ALLOW (the cycle-1 bypass, fixture is load-bearing)" "$m"
    assert_decision "$MAIN_DIR" "git -C $WT_DIR worktree remove --force ." allow \
        "MUTATION: dropping the base makes \`-C <wt> … remove .\` ALLOW" "$m"
    assert_decision "$MAIN_DIR" "git -C $WT2_DIR worktree remove --force ../issue-1" allow \
        "MUTATION: dropping the base makes the \`../\` traversal ALLOW" "$m"

    # The absolute form must SURVIVE the mutant — it does not depend on the base,
    # so a flip here would mean these fixtures are measuring the arm, not the join.
    assert_decision "$MAIN_DIR" "git worktree remove --force $WT_DIR" deny \
        "MUTATION: mutant 5 still denies the ABSOLUTE form (the join is what these fixtures measure)"
}

# --- Mutants 6 and 7: stop the walk early (#1922) ----------------------------
# Mutant 6 ends it at an rm, mv or truncate, as before #1922. Mutant 7 ends it after
# the first git verb. Each must lose the reset behind its own kind of command only.
test_mutation_walk_stops_early() {
    jq_required || return 0
    local m6 m7
    m6="$(mutant_build stoprm 's#^            \[ -n "$agent_id" \] || continue$#            [ -n "$agent_id" ] || break#')"
    m7="$(mutant_build stopgit 's#^            _rule_b_check$#            _rule_b_check; break#')"
    assert_not_empty "$m6" "mutant 6 built (the main-session skip anchor still matches the source)"
    assert_not_empty "$m7" "mutant 7 built (the _rule_b_check call anchor still matches the source)"
    { [ -n "$m6" ] && [ -n "$m7" ]; } || return 0
    assert_true "mutant_syntax_ok \"$m6\" && mutant_syntax_ok \"$m7\"" "mutants 6 and 7 are syntactically valid"

    local reset="git -C $WT_DIR reset --hard" first
    for first in 'rm live' 'mv a b' 'truncate -s 0 live'; do
        assert_decision "$MAIN_DIR" "$first; $reset" allow "MUTATION 6: hidden behind: $first" "$m6"
        assert_decision "$MAIN_DIR" "$first; $reset" deny "MUTATION 7 keeps: $first" "$m7"
    done
    assert_decision "$MAIN_DIR" "git reset --hard; $reset" allow "MUTATION 7: hidden behind a git verb" "$m7"
    assert_decision "$MAIN_DIR" "git reset --hard; $reset" deny "MUTATION 6 keeps: a git verb first" "$m6"
}
