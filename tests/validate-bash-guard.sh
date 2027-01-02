#!/usr/bin/env bash
# Coverage for the PreToolUse Bash-guard hook
# plugins/workflow/hooks/bash-guard.sh (issue #448).
#
# The guard blocks destructive shell in read-only review/analysis SUBAGENTS while
# never blocking the main interactive session. Three behaviours carry the risk a
# silent regression would ship unnoticed, and each is a safety property:
#   1. POSITIVE-BLOCK — a destructive command from a subagent (agent_id present,
#      live-tree target) must be DENIED. A parse/tokenizer regression that turned
#      the guard into a permanent no-op would silently defeat the control; the
#      block-case assertions fail CI if it does.
#   2. MAIN-SESSION SAFETY — a destructive command with NO agent_id (the main
#      session, e.g. worktree teardown `rm -rf .worktrees/issue-N`) must be
#      ALLOWED. A guard that blocked session-wide would break the orchestrator's
#      happy path.
#   3. SANDBOX CARVE-OUT — a destructive op confined to /tmp/$TMPDIR/var-tmp, or
#      an op on a variable target when the command stages a `mktemp -d`, must be
#      ALLOWED (the sanctioned reproduce-in-sandbox shape).
#
# The guard's decision travels in its STDOUT JSON (permissionDecision deny) or its
# absence (allow), not the exit code (always 0). Each case pipes an inline
# PreToolUse payload to the REAL hook and asserts the decision — mirroring the
# inline-JSON style of validate-golem-notify.sh (no fixture files). The no-jq path
# is exercised via a PATH-stub (bash-only) to prove the pure-bash fallback still
# enforces #1 and preserves #2. A hooks.json-integrity block asserts the guard is
# actually registered (no other gate checks hook wiring).
#
# Pure bash + coreutils (+ jq for decision parsing, which skips cleanly when jq is
# absent), reached via absolute /usr/bin/* paths per project convention. Uses the
# shared harness assertions.
#
# THIS FILE IS A THIN ENTRY POINT (issue #1914). The cases live in per-area
# fragments under tests/bash-guard/, and the shared runner and assertions live in
# tests/lib/bash-guard-sandbox.sh. Add a case to the fragment that owns its area.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# Read by tests/lib/bash-guard-sandbox.sh and the fragments, which shellcheck
# does not follow from here. The `{ ... }` group gives the directive block scope.
# shellcheck disable=SC2034  # consumed by the sourced sandbox/fragments
{
    GUARD="$REPO_ROOT/plugins/workflow/hooks/bash-guard.sh"
    HOOKS_JSON="$REPO_ROOT/plugins/workflow/hooks/hooks.json"

    # Resolve the real bash once so the no-jq case (which strips PATH) still finds
    # an interpreter.
    REAL_BASH="$(command -v bash)"
}

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "bash-guard.sh PreToolUse hook (#448)"

# --- Shared sandbox + area fragments ----------------------------------------

# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"
# shellcheck source=tests/lib/bash-guard-sandbox.sh
source "$SCRIPT_DIR/lib/bash-guard-sandbox.sh"

source_fragments "$SCRIPT_DIR/bash-guard" \
    10-basic-decisions.sh \
    20-bypasses.sh \
    30-quoted-redirect.sh \
    40-writer-agents.sh \
    50-no-file-redirect.sh \
    60-scratch-carve-out.sh \
    65-scratch-path-spelling.sh \
    70-failure-modes.sh \
    80-option-and-variable-targets.sh \
    90-copy-targets.sh \
    95-hidden-and-in-place.sh

# --- Dispatch ---------------------------------------------------------------
run_fragment_test test_deny_rm "deny: rm -rf against the live tree"
run_fragment_test test_deny_rm_camel "deny: rm with camelCase agentId"
run_fragment_test test_deny_git_clean "deny: git clean"
run_fragment_test test_deny_git_reset "deny: git reset --hard"
run_fragment_test test_deny_git_checkout "deny: git checkout -- file"
run_fragment_test test_deny_mv "deny: mv"
run_fragment_test test_deny_truncate "deny: truncate"
run_fragment_test test_deny_redirect "deny: redirect to tracked path"
run_fragment_test test_deny_chained "deny: deny-head after &&"
run_fragment_test test_deny_chained_reset "deny: chained git reset --hard"
run_fragment_test test_deny_env_prefix "deny: rm behind a VAR= assignment"
run_fragment_test test_deny_reason_names_token "deny reason names the token + sandbox"
run_fragment_test test_bypass_bare_amp "bypass: bare & separator denied"
run_fragment_test test_bypass_newline "bypass: literal newline separator denied"
run_fragment_test test_bypass_dquote_head "bypass: double-quoted head denied"
run_fragment_test test_bypass_squote_head "bypass: single-quoted head denied"
run_fragment_test test_bypass_backslash_head "bypass: backslash-escaped head denied"
run_fragment_test test_bypass_tmp_traversal "bypass: /tmp/.. traversal denied"
run_fragment_test test_bypass_tmp_substring "bypass: /tmp substring path denied"
run_fragment_test test_bypass_early_redirect "bypass: early non-scratch redirect denied"
run_fragment_test test_bypass_mixed_targets "bypass: mixed scratch+live targets denied"
run_fragment_test test_bypass_allow_multi_tmp "carve-out: multiple /tmp targets allowed"
run_fragment_test test_bypass_allow_truncate_size "carve-out: truncate -s value not a path"
run_fragment_test test_bypass_allow_fd_dup "carve-out: 2>&1 fd-dup allowed"
run_fragment_test test_bypass_r_flag_skip "review2: -r does not skip a live rm operand"
run_fragment_test test_bypass_r_flag_gitclean "review2: git clean -r does not skip live operand"
run_fragment_test test_bypass_truncate_size_path "review2: path-like -s value still checked"
run_fragment_test test_bypass_mktemp_unrelated_var "review2: unrelated \$HOME denied despite mktemp"
run_fragment_test test_bypass_mktemp_pwd "review2: \$PWD denied despite mktemp"
run_fragment_test test_carveout_named_var "carve-out: named mktemp var (\$TMP) allowed"
run_fragment_test test_carveout_var_subpath "carve-out: mktemp var subpath allowed"
run_fragment_test test_bypass_if_then "review3: rm inside if/then denied"
run_fragment_test test_bypass_if_test_then "review3: rm inside if [test]/then denied"
run_fragment_test test_bypass_case "review3: rm inside case arm denied"
run_fragment_test test_bypass_while_do "review3: rm inside while/do denied"
run_fragment_test test_bypass_for_do "review3: rm inside for/do denied"
run_fragment_test test_bypass_brace_group "review3: rm inside brace group denied"
run_fragment_test test_bypass_if_then_reset "review3: git reset --hard inside if denied"
run_fragment_test test_carveout_survives_keywords "review3: carve-out survives keyword fix"
run_fragment_test test_bypass_git_dash_c_dir_clean "review4: git -C clean denied"
run_fragment_test test_bypass_git_dash_c_dir_reset "review4: git -C reset --hard denied"
run_fragment_test test_bypass_git_gitdir "review4: git --git-dir= clean denied"
run_fragment_test test_bypass_git_c_config "review4: git -c cfg reset denied"
run_fragment_test test_allow_git_dash_c_dir_diff "review4: git -C diff allowed"
run_fragment_test test_allow_git_dash_c_dir_log "review4: git -C log allowed"
run_fragment_test test_allow_gh "allow: gh pr view"
run_fragment_test test_allow_glab "allow: glab pr checks"
run_fragment_test test_allow_git_diff "allow: git diff --name-only"
run_fragment_test test_allow_git_status "allow: git status"
run_fragment_test test_allow_wc "allow: wc"
run_fragment_test test_allow_patterns "allow: patterns.sh prescan"
run_fragment_test test_allow_checkout_branch "allow: git checkout <branch>"
run_fragment_test test_allow_reset_soft "allow: git reset HEAD (no --hard)"
run_fragment_test test_quoted_arrow "720: quoted ASCII arrow allowed"
run_fragment_test test_quoted_html "720: HTML pattern allowed"
run_fragment_test test_arith_compare "720: arithmetic comparison allowed"
run_fragment_test test_quoted_numeric_gt "720: quoted numeric comparison allowed"
run_fragment_test test_js_arrow "720: JS arrow fn allowed"
run_fragment_test test_squote_gt "720: single-quoted > allowed"
run_fragment_test test_escaped_gt "720: backslash-escaped > allowed"
run_fragment_test test_dq_escaped_gt "720: escaped > inside double quotes allowed"
run_fragment_test test_dq_escaped_gt_with_scratch "720: escaped > in dquotes does not poison a scratch redirect"
run_fragment_test test_dq_escaped_gt_real_redirect "720: escaped > in dquotes does not mask a real redirect"
run_fragment_test test_arith_nested_paren_redirect "720: nested-paren arithmetic does not hide a redirect"
run_fragment_test test_arith_deep_paren_redirect "720: deep-nested arithmetic does not hide a redirect"
run_fragment_test test_arith_gt_inside_then_redirect "720: arithmetic > does not hide the following redirect"
run_fragment_test test_subshell_redirect_not_arithmetic "720: nested subshell redirect still denied"
run_fragment_test test_subshell_redirect_spaced "720: spaced nested subshell redirect still denied"
run_fragment_test test_subshell_cat_redirect "720: subshell cat redirect still denied"
run_fragment_test test_multiline_quoted_then_clean "720: multi-line quoted arrow then clean line allowed"
run_fragment_test test_multiline_quoted_then_redirect "720: multi-line quoted arrow then real redirect denied"
run_fragment_test test_multiline_second_line_destructive "720: multi-line second-line destructive denied"
run_fragment_test test_quoted_gt_plus_real_redirect "720: real redirect beside quoted > denied"
run_fragment_test test_quoted_literal_gt_redirect "720: quoted > as content still denies its redirect"
run_fragment_test test_quoted_then_append "720: quoted arrow does not mask a >> append"
run_fragment_test test_quoted_gt_with_scratch_redirect "720: quoted > does not poison a scratch redirect"
run_fragment_test test_quoted_arrow_with_scratch_redirect "720: quoted arrow does not poison a scratch redirect"
run_fragment_test test_fallback_parity_quoted_arrow "720: bash fallback allows quoted arrow"
run_fragment_test test_fallback_parity_html "720: bash fallback allows HTML pattern"
run_fragment_test test_fallback_parity_real_redirect "720: bash fallback denies real redirect"
run_fragment_test test_fallback_parity_mixed "720: bash fallback denies mixed case"
run_fragment_test test_fallback_dq_escaped_gt "720: bash fallback allows escaped > in double quotes"
run_fragment_test test_writer_redirect_allowed "720: writer agent may redirect"
run_fragment_test test_writer_bare_name_allowed "720: bare agent_type spelling honored"
run_fragment_test test_writer_rm_still_denied "720: writer agent rm still denied"
run_fragment_test test_writer_reset_still_denied "720: writer agent git reset --hard still denied"
run_fragment_test test_readonly_redirect_still_denied "720: read-only agent redirect still denied"
run_fragment_test test_unknown_type_redirect_denied "720: unknown agent_type keeps enforcement"
run_fragment_test test_writer_reason_omits_readonly "720: writer deny reason omits 'read-only'"
run_fragment_test test_readonly_reason_keeps_wording "720: read-only deny reason unchanged"
run_fragment_test test_issue_agents_redirect_denied "1889: issue agents lose the redirect exemption, other writers keep it"
run_fragment_test test_redirect_that_writes_no_file "1889: a redirect that writes no file is allowed"
run_fragment_test test_writer_allowlist_matches_frontmatter "720: writer allowlist matches agent frontmatter"
run_fragment_test test_main_rm "main-session: teardown rm allowed"
run_fragment_test test_main_git_clean "main-session: git clean allowed"
run_fragment_test test_scratch_rm_tmp "scratch: rm under /tmp allowed"
run_fragment_test test_scratch_rm_vartmp "scratch: rm under /var/tmp allowed"
run_fragment_test test_scratch_mktemp_var "scratch: mktemp -d then rm var allowed"
run_fragment_test test_scratch_redirect_tmp "scratch: redirect into /tmp allowed"
run_fragment_test test_scratch_not_over_broad "scratch carve-out is not over-broad"
run_fragment_test test_mktemp_extractor_is_sed_flavor_portable "scratch: mktemp_var extractor is sed-flavor portable (#679)"
run_fragment_test test_spelling_hidden_path_words "1912: a word that hides where it goes is denied"
run_fragment_test test_spelling_operands "1912: operands the scratch check could not see are denied"
run_fragment_test test_spelling_accepted_costs "1912: harmless spellings the header lists are denied"
run_fragment_test test_spelling_amp_redirect_writer "1912: an operand after &> is denied for a writer agent"
run_fragment_test test_spelling_glob_that_matches "1912: a dot glob that matches files is denied"
run_fragment_test test_spelling_amp_blank "1912: >& with a blank before a file name is denied"
run_fragment_test test_spelling_ordinary_scratch_use "1912: ordinary scratch use stays allowed"
run_fragment_test test_spelling_cut_mark_keeps_heads "1912: the cut mark does not hide a deny-head"
run_fragment_test test_target_mv_directory_option "1923: an mv target directory inside or after -t is checked"
run_fragment_test test_target_digit_redirect "1923: digits after > are a file, after >& a descriptor"
run_fragment_test test_target_digit_comparison_cost "1923: an unquoted > 1 comparison is denied (header)"
run_fragment_test test_target_command_behind_path_assignment "1923: a command behind NAME=/path is checked"
run_fragment_test test_target_scratch_variable_reassigned "1933: a reassigned scratch variable is not trusted"
run_fragment_test test_target_scratch_variable_cost "1933: harmless reassignments the header lists are denied"
run_fragment_test test_target_scratch_variable_scanned_once "1933: the command is scanned once per variable"
run_fragment_test test_target_scratch_variable_untouched "1933: a scratch variable left alone stays trusted"
run_fragment_test test_copy_live_target "1945: a copy or link over a live file is denied"
run_fragment_test test_copy_live_target_in_option "1945: a live target in an option is denied"
run_fragment_test test_copy_one_word_that_splits "1959: one copy operand that bash splits is denied"
run_fragment_test test_copy_target_after_redirect "1945: a target after a redirect or a continued line is checked"
run_fragment_test test_copy_does_not_hide_other_verbs "1945: an allowed copy does not hide the next command"
run_fragment_test test_copy_to_scratch "1945: copying out of the repo into scratch stays allowed"
run_fragment_test test_copy_names_as_text "1945: the command names as text are allowed"
run_fragment_test test_copy_mktemp_reading_is_not_shared "1945: the looser mktemp reading is for copies only"
run_fragment_test test_copy_accepted_costs "1945: harmless copies the header lists are denied"
run_fragment_test test_copy_by_other_callers "1945: writer agents and the main session may copy, issue agents may not"
run_fragment_test test_prefix_wrapper_options "1959: a verb behind a wrapper's options is denied"
run_fragment_test test_prefix_leading_redirect "1959: a verb behind a redirect is denied"
run_fragment_test test_prefix_stays_allowed "1959: harmless commands behind a prefix are allowed"
run_fragment_test test_prefix_cd_is_not_followed "1959: a cd behind a prefix does not move Rule B's directory"
run_fragment_test test_sed_in_place_live "1959: sed -i on a live file is denied"
run_fragment_test test_sed_in_place_scratch "1959: sed -i on a scratch file, and sed as text, are allowed"
run_fragment_test test_sed_in_place_costs "1959: harmless sed -i forms the header lists are denied"
run_fragment_test test_sed_by_other_callers "1959: writer agents and the main session may use sed -i"
run_fragment_test test_restore_and_bin_names "1959: git restore, and git and truncate by their bin path, are checked"
run_fragment_test test_parse_empty_allows "parse-fail: empty stdin allows"
run_fragment_test test_parse_empty_is_loud "parse-fail: empty stdin is loud"
run_fragment_test test_parse_nonjson_allows "parse-fail: non-JSON allows"
run_fragment_test test_parse_nonjson_is_loud "parse-fail: non-JSON is loud"
run_fragment_test test_missing_part_is_reported "1939: a missing part allows, and tells stderr and the user"
run_fragment_test test_broken_part_is_reported "1939: so does a part that does not parse"
run_fragment_test test_incomplete_part_is_reported "1939: so does a part that is empty or cut short"
run_fragment_test test_parts_load_without_a_slash_in_the_path "1939: the parts load when the guard is run by its bare name"
run_fragment_test test_damaged_part_is_quiet_without_a_command "1939: a damaged part is not reported when there is no command"
run_fragment_test test_worktree_suite_names_every_part "1939: a change to a part also selects the worktree suite"
run_fragment_test test_unreadable_part_is_reported "1939: so does an unreadable part"
run_fragment_test test_nojq_blocks_subagent_rm "no-jq: still denies a subagent rm"
run_fragment_test test_nojq_allows_main_rm "no-jq: still allows a main rm"
run_fragment_test test_hooks_registered "hooks.json registers the guard"
run_fragment_test test_guard_executable "bash-guard.sh is executable"

generate_report
