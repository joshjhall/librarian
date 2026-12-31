# shellcheck shell=bash
# Bypass regressions — bash-guard tests (issue #1914 split).
#
# Covers the false negatives found by the four #448 review passes, and the
# carve-outs that their fixes must not take away.
#
# Sourced by tests/validate-bash-guard.sh, which defines GUARD / HOOKS_JSON /
# REAL_BASH and sources tests/lib/bash-guard-sandbox.sh BEFORE this file. This
# fragment only DEFINES test functions; the entry point dispatches them from its
# explicit ordered list.

# --- Bypass regressions (#448 adversarial review) ---------------------------
# These build the payload via jq so backslash/quote/newline command strings are
# encoded correctly. Each is a false-negative bypass the first cut allowed; the
# guard must DENY every one. deny_cmd/allow_cmd assert the decision for a raw
# command string carried by a subagent (agent_id set).
test_bypass_bare_amp() { deny_cmd 'sleep 1 & rm -rf src' "deny-head after a bare & separator"; }
test_bypass_newline() { deny_cmd 'echo checking
rm -rf src' "deny-head after a literal newline"; }
test_bypass_dquote_head() { deny_cmd '"rm" -rf src/' "double-quoted command head"; }
test_bypass_squote_head() { deny_cmd "'rm' -rf src/" "single-quoted command head"; }
test_bypass_backslash_head() { deny_cmd '\rm -rf src/' "backslash-escaped command head (alias bypass)"; }
test_bypass_tmp_traversal() { deny_cmd 'rm -rf /tmp/../etc/passwd' "/tmp/.. path traversal out of the sandbox"; }
test_bypass_tmp_substring() { deny_cmd 'rm -rf src/tmp/live' "live path merely containing /tmp/"; }
test_bypass_early_redirect() { deny_cmd 'cmd 2> tracked.py > /tmp/log' "an early non-scratch redirect before a scratch one"; }
test_bypass_mixed_targets() { deny_cmd 'rm -rf /tmp/a live/b' "mixed scratch + live-literal rm targets"; }
# And the carve-outs these fixes must NOT over-broaden:
test_bypass_allow_multi_tmp() { allow_cmd 'rm -rf /tmp/a /tmp/b' "multiple scratch targets stay allowed"; }
test_bypass_allow_truncate_size() { allow_cmd 'truncate -s 0 /tmp/x' "truncate -s <size> value is not a path operand"; }
test_bypass_allow_fd_dup() { allow_cmd 'ls 2>&1 | wc -l' "a 2>&1 fd-dup is not a file redirect"; }
# Second adversarial pass (#448 review 2): these were regressions in the FIRST
# round of fixes — the deny path must survive them.
test_bypass_r_flag_skip() { deny_cmd 'rm -r src/live /tmp' "-r must not skip the live operand (rm recursive flag)"; }
test_bypass_r_flag_gitclean() { deny_cmd 'git clean -fd -r src/live -x /tmp' "git clean -r must not skip the live operand"; }
test_bypass_truncate_size_path() { deny_cmd 'truncate -s live/file.py /tmp/x' "a path-like -s value is still checked"; }
test_bypass_mktemp_unrelated_var() { deny_cmd 'd=$(mktemp -d); rm -rf $HOME/repo' "an unrelated \$HOME does not piggyback on a stray mktemp"; }
test_bypass_mktemp_pwd() { deny_cmd 'mktemp -d && rm -rf $PWD/src' "\$PWD live target is not the mktemp var"; }
# The genuine carve-out — deleting the exact mktemp var — must still be allowed,
# including a non-`d` variable name and a subpath under it.
test_carveout_named_var() { allow_cmd 'TMP=$(mktemp -d); rm -rf "$TMP"' "deleting the named mktemp var is allowed"; }
test_carveout_var_subpath() { allow_cmd 'd=$(mktemp -d); rm -rf "$d"/sub' "deleting a subpath of the mktemp var is allowed"; }
# Third adversarial pass (#448 review 3): compound-command keywords must not hide
# a deny-head, and the mktemp-var carve-out must survive the fix.
test_bypass_if_then() { deny_cmd 'if true; then rm -rf src; fi' "rm inside if/then is denied"; }
test_bypass_if_test_then() { deny_cmd 'if [ -d src ]; then rm -rf src; fi' "rm inside if [test]/then is denied"; }
test_bypass_case() { deny_cmd 'case x in *) rm -rf src ;; esac' "rm inside a case arm is denied"; }
test_bypass_while_do() { deny_cmd 'while true; do rm -rf src; break; done' "rm inside while/do is denied"; }
test_bypass_for_do() { deny_cmd 'for i in 1; do rm -rf src; done' "rm inside for/do is denied"; }
test_bypass_brace_group() { deny_cmd '{ rm -rf src; }' "rm inside a brace group is denied"; }
test_bypass_if_then_reset() { deny_cmd 'if true; then git reset --hard; fi' "git reset --hard inside if/then is denied"; }
test_carveout_survives_keywords() { allow_cmd 'd=$(mktemp -d); rm -rf "$d"' "the mktemp carve-out survives the keyword fix"; }
# Fourth adversarial pass (#448 review 4): git global options must not hide the
# destructive subcommand, and read-only git under -C must stay allowed.
test_bypass_git_dash_c_dir_clean() { deny_cmd 'git -C src clean -fd' "git -C <dir> clean is denied"; }
test_bypass_git_dash_c_dir_reset() { deny_cmd 'git -C src reset --hard' "git -C <dir> reset --hard is denied"; }
test_bypass_git_gitdir() { deny_cmd 'git --git-dir=.git clean -fd' "git --git-dir= clean is denied"; }
test_bypass_git_c_config() { deny_cmd 'git -c user.name=x reset --hard' "git -c cfg reset --hard is denied"; }
test_allow_git_dash_c_dir_diff() { allow_cmd 'git -C src diff --name-only' "read-only git -C diff stays allowed"; }
test_allow_git_dash_c_dir_log() { allow_cmd 'git -C src log --oneline' "read-only git -C log stays allowed"; }
