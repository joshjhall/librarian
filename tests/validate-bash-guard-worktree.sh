#!/usr/bin/env bash
# Coverage for bash-guard.sh's Rule B — MAIN-SESSION destructive git aimed at
# ANOTHER tree's linked worktree (issue #662).
#
# #662: an orchestrator session ran `git reset --hard` against a golem worktree
# and destroyed uncommitted work. Neither guard stopped it — bash-guard.sh knew
# the verbs but exempted the main session outright, and worktree-guard.sh knew
# worktree scope but is registered only for Write/Edit/MultiEdit/NotebookEdit, so
# it never sees a Bash call (and its direction is the mirror image: it blocks
# golem->main, this is main->golem). Rule B closes that: a main-session
# destructive GIT verb whose resolved target tree is a linked worktree OTHER than
# the caller's own is DENIED.
#
# WHY A SEPARATE SUITE from validate-bash-guard.sh. That suite is deliberately
# fixture-free — inline JSON payloads, no git, no disk — because Rule A's
# discriminator is `agent_id`, a field. Rule B's discriminator is git TOPOLOGY, so
# every case here needs REAL repos on disk (git-dir vs git-common-dir cannot be
# faked without faking the thing under test). Mixing the two would force a git
# fixture onto 68 cases that do not want one. Same split rationale as
# validate-worktree-guard.sh, which builds real topologies for the same reason.
#
# The three properties that carry the risk of a silent regression:
#   1. POSITIVE-BLOCK — main session -> a PEER worktree, in BOTH targeting forms
#      (`git -C <wt>` and `cd <wt> && git`), must DENY. A resolution regression
#      that made this a no-op would silently restore the #662 hazard.
#   2. OWN-TREE + MAIN-TREE SAFETY — a golem resetting ITS OWN worktree, and the
#      human resetting the MAIN checkout, must stay ALLOWED. This is the half a
#      "target is a worktree" rule would break, and it is why the rule compares
#      git-DIRS rather than merely testing worktree-ness.
#   3. POLLING SAFETY — `git -C <wt> status`/`log`/`rev-parse` must stay ALLOWED.
#      An orchestrator polls worktrees routinely; denying that regresses #662's
#      own stated non-goal.
#
# MUTATION CHECKS (AC #5) are the load-bearing part of this file. Every fixture
# below is re-run against deliberately-broken copies of the hook, because a
# fixture that passes with AND without the fix proves nothing — a class this repo
# has been bitten by repeatedly. Mutant 1 (neutered gate) pins the DENY set;
# Mutant 2 (forced-positive cross-tree test) pins the ALLOW set, which Mutant 1
# structurally cannot reach. See 60-mutations.sh.
#
# Pure bash + coreutils (+ jq for decision parsing, which skips cleanly when jq
# is absent). Uses the shared harness assertions.
#
# THIS FILE IS A THIN ENTRY POINT (issue #1939). The cases live in per-area fragments
# under tests/bash-guard-worktree/, and the fixture and runner live in
# tests/lib/bash-guard-worktree-sandbox.sh. Add a case to the fragment that owns its area.
#
# The guard loads six files, so a change to any of them must run this suite. A narrowed
# push finds it by these names: bash-guard-scratch.sh, bash-guard-redirect.sh,
# bash-guard-copy.sh, bash-guard-worktree.sh, bash-guard-prefix.sh and bash-guard-sed.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# Read by the sandbox and the fragments, which shellcheck does not follow from here.
# The `{ ... }` group gives the directive block scope.
# shellcheck disable=SC2034  # consumed by the sourced sandbox/fragments
{
    GUARD="$REPO_ROOT/plugins/workflow/hooks/bash-guard.sh"
    WT_RM="$REPO_ROOT/plugins/workflow/scripts/worktree-rm.sh"

    REAL_BASH="$(command -v bash)"
    REAL_GIT="$(command -v git)"

    # git env that must NOT leak into the fixture or the hook's own `git -C` — else
    # the OUTER repo's GIT_DIR pins scope to the wrong tree, and every case here
    # would be measuring this repo instead of the sandbox. Same convention as
    # validate-worktree-guard.sh / validate-golem-scripts.sh.
    GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
        GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)
}

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "bash-guard.sh Rule B — main-session git into a worktree (#662, #665)"

# --- Shared sandbox + area fragments ----------------------------------------

# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"
# shellcheck source=tests/lib/bash-guard-worktree-sandbox.sh
source "$SCRIPT_DIR/lib/bash-guard-worktree-sandbox.sh"

source_fragments "$SCRIPT_DIR/bash-guard-worktree" \
    10-deny.sh \
    20-targeting.sh \
    30-scope.sh \
    40-regressions.sh \
    50-worktree-remove.sh \
    60-mutations.sh

# --- Dispatch ---------------------------------------------------------------
run_fragment_test test_deny_reset_hard_dashC "AC1 deny: git -C <wt> reset --hard"
run_fragment_test test_deny_reset_hard_cd "AC1 deny: cd <wt> && git reset --hard"
run_fragment_test test_deny_reset_hard_relative_dashC "AC1 deny: relative -C"
run_fragment_test test_deny_reset_hard_relative_cd "AC1 deny: relative cd"
run_fragment_test test_deny_git_clean "AC1 deny: git -C <wt> clean -fd"
run_fragment_test test_deny_git_checkout_dashdash "AC1 deny: git -C <wt> checkout --"
run_fragment_test test_deny_chained_after_poll "AC1 deny: chained after a poll"
run_fragment_test test_deny_reset_after_odd_scratch_rm "deny: a reset after a scratch rm with an odd spelling (#1912)"
run_fragment_test test_deny_reset_after_allowed_command "deny: a reset after any command the main session may run (#1922)"
run_fragment_test test_path_assignment_before_git "deny: git behind NAME=/path, and a cd there is not followed (#1923)"
run_fragment_test test_prefix_before_git "deny: git behind a redirect or a wrapper's options, and a cd there is not followed (#1959)"
run_fragment_test test_deny_cd_persists_across_segments "AC1 deny: cd persists across an intervening segment"
run_fragment_test test_deny_tilde_path_to_worktree "AC1 deny: ~/-prefixed path (review BLOCKING regression)"
run_fragment_test test_deny_peer_to_peer "AC1 deny: peer worktree -> peer worktree"
run_fragment_test test_deny_repeated_dashC_chains "AC1 deny: chained -C a -C b names the REAL target (cycle-2 BLOCKING)"
run_fragment_test test_failopen_chain_poisoned_by_later_var "fail-open: later unresolvable -C poisons the chain (cycle-3 BLOCKING)"
run_fragment_test test_failopen_chain_poisoned_by_earlier_var "fail-open: EARLIER unresolvable -C poisons the chain (cycle-4)"
run_fragment_test test_all_three_verbs_share_target_resolution "invariant: all three verbs share _rule_b_target (cycle-4)"
run_fragment_test test_deny_tilde_mid_chain "AC1 deny: mid-chain ~/ expands and resets (cycle-3 BLOCKING)"
run_fragment_test test_deny_bare_tilde_operand "targeting: bare ~ resolves to \$HOME"
run_fragment_test test_failopen_git_dir_env_var "fail-open: GIT_DIR= env-var target (documented gap)"
run_fragment_test test_failopen_separated_git_dir_flag "fail-open: separated --git-dir <p> (documented gap)"
run_fragment_test test_allow_dashC_does_not_leak_to_later_git "targeting: -C does not leak to a later git"
run_fragment_test test_allow_later_cd_overrides_earlier "targeting: later cd overrides earlier"
run_fragment_test test_deny_explicit_dashC_overrides_cd "targeting: explicit -C overrides an ambient cd"
run_fragment_test test_deny_reason_is_actionable "AC1: deny reason is actionable"
run_fragment_test test_allow_main_reset_hard "AC2 allow: main checkout reset --hard"
run_fragment_test test_allow_main_git_clean "AC2 allow: main checkout clean -fd"
run_fragment_test test_allow_main_checkout_dashdash "AC2 allow: main checkout checkout --"
run_fragment_test test_allow_main_reset_hard_explicit_dashC "AC2 allow: explicit -C <main>"
run_fragment_test test_allow_own_worktree_bare "AC2 allow: golem's OWN worktree (bare)"
run_fragment_test test_allow_own_worktree_dashC "AC2 allow: golem's OWN worktree (-C)"
run_fragment_test test_allow_own_worktree_clean "AC2 allow: golem's OWN worktree (clean)"
run_fragment_test test_allow_own_worktree_subdir "AC2 allow: golem in a subdir of its own worktree"
run_fragment_test test_allow_poll_status "AC3 allow: poll git -C <wt> status"
run_fragment_test test_allow_poll_log "AC3 allow: poll git -C <wt> log"
run_fragment_test test_allow_poll_rev_parse "AC3 allow: poll git -C <wt> rev-parse"
run_fragment_test test_allow_poll_diff "AC3 allow: poll git -C <wt> diff"
run_fragment_test test_allow_reset_soft_in_worktree "AC3 allow: git reset (no --hard) into a worktree"
run_fragment_test test_allow_checkout_branch_in_worktree "AC3 allow: git checkout <branch> into a worktree"
run_fragment_test test_allow_rm_worktree_teardown "scope: rm -rf <wt> stays allowed"
run_fragment_test test_allow_mv_into_worktree "scope: mv inside a worktree stays allowed"
run_fragment_test test_allow_redirect_into_worktree "scope: > into a worktree stays allowed"
run_fragment_test test_failopen_no_cwd "fail-open: no cwd in the payload"
run_fragment_test test_failopen_nonexistent_target "fail-open: -C at a nonexistent path"
run_fragment_test test_failopen_target_outside_repo "fail-open: -C at a non-repo dir"
run_fragment_test test_failopen_unresolvable_cd_var "fail-open: unresolvable cd \$var"
run_fragment_test test_failopen_unresolvable_dashC_var "fail-open: unresolvable -C \$var"
run_fragment_test test_failopen_unresolvable_dashC_cmdsubst "fail-open: unresolvable -C \$(...)"
run_fragment_test test_failopen_tilde_user_form "fail-open: ~user/ is not expanded (accepted gap)"
run_fragment_test test_allow_worktree_into_primary_checkout "scope boundary: worktree -> primary allows by design"
run_fragment_test test_deny_worktree_remove_force "#665 deny: worktree remove --force <peer>"
run_fragment_test test_deny_worktree_remove_f_short "#665 deny: -f short form"
run_fragment_test test_deny_worktree_remove_doubled_f "#665 deny: doubled -f -f / --force --force"
run_fragment_test test_deny_worktree_remove_quoted "#665 deny: quoted positional path"
run_fragment_test test_deny_worktree_remove_relative "#665 deny: relative positional path"
run_fragment_test test_deny_worktree_remove_peer_to_peer "#665 deny: peer -> peer"
run_fragment_test test_deny_worktree_remove_after_dashdash "#665 deny: path after --"
run_fragment_test test_deny_worktree_remove_chained_after_poll "#665 deny: chained after a poll"
run_fragment_test test_deny_worktree_remove_reason_actionable "#665: deny reason is actionable"
run_fragment_test test_allow_worktree_remove_unforced "#665 scope: unforced remove stays allowed"
run_fragment_test test_allow_worktree_remove_own_tree "#665 allow: own worktree"
run_fragment_test test_allow_worktree_remove_primary_target "#665 allow: primary-checkout target"
run_fragment_test test_allow_worktree_other_subcommands "#665 scope: list/prune/add unaffected"
run_fragment_test test_deny_worktree_remove_cd_dot "#665 deny: cd <wt> && remove --force . (cycle-1 BLOCKING)"
run_fragment_test test_deny_worktree_remove_dashC_dot "#665 deny: -C <wt> remove --force . (cycle-1 BLOCKING)"
run_fragment_test test_deny_worktree_remove_dashC_dotdot "#665 deny: -C <peer-B> remove --force ../<peer-A>"
run_fragment_test test_deny_worktree_remove_cd_dotdot "#665 deny: cd <peer-B> && remove --force ../<peer-A>"
run_fragment_test test_allow_worktree_remove_own_tree_dot "#665 allow: own worktree via bare ."
run_fragment_test test_allow_worktree_remove_cd_main_dot "#665 allow: cd <main> && remove --force ."
run_fragment_test test_failopen_worktree_remove_dashled_basename "#665 documented gap: dash-led basename"
run_fragment_test test_failopen_worktree_remove_space_in_path "#665 documented gap: space in the worktree path"
run_fragment_test test_failopen_worktree_remove_unresolvable_path "#665 fail-open: unresolvable positional operand"
run_fragment_test test_worktree_rm_still_works "AC4: worktree-rm.sh teardown still works"
run_fragment_test test_rule_a_subagent_still_denied "Rule A regression: subagent rm still denied"
run_fragment_test test_rule_a_subagent_scratch_still_allowed "Rule A regression: scratch carve-out intact"
run_fragment_test test_nojq_denies_worktree_reset "no-jq: still denies a worktree reset"
run_fragment_test test_nojq_allows_main_reset "no-jq: still allows a main reset"
run_fragment_test test_mutant_build_refuses "1939: mutant_build refuses a copy that is not a working mutant"
run_fragment_test test_mutation_neutered_gate "AC5 MUTATION 1: neutered gate flips every DENY"
run_fragment_test test_mutation_forced_cross_tree "AC5 MUTATION 2: forced cross-tree flips every own-tree ALLOW"
run_fragment_test test_mutation_neutered_worktree_arm "#665 MUTATION 3: neutered worktree arm flips every new DENY"
run_fragment_test test_mutation_force_requirement_dropped "#665 MUTATION 4: dropped --force test flips the unforced ALLOW"
run_fragment_test test_mutation_positional_ignores_base "#665 MUTATION 5: positional path ignoring the -C/cd base restores the cycle-1 bypass"
run_fragment_test test_mutation_walk_stops_early "#1922 MUTATIONS 6+7: a walk that stops early hides the reset"
run_fragment_test test_hooks_registered "hooks.json registers the guard"

generate_report
