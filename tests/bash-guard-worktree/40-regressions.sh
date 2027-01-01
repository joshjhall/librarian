# shellcheck shell=bash
# Regressions and registration — bash-guard Rule B tests (issue #1939 split).
#
# Covers worktree-rm.sh teardown, Rule A, the no-jq fallback and hooks.json.
#
# Sourced by tests/validate-bash-guard-worktree.sh, which defines GUARD, REAL_BASH,
# REAL_GIT and GIT_SCRUB, and sources tests/lib/bash-guard-worktree-sandbox.sh BEFORE
# this file. This fragment only DEFINES test functions; the entry point dispatches them
# from its explicit ordered list.

# --- AC #4: worktree-rm.sh teardown still works end-to-end -----------------
# The guard must not have broken the sanctioned teardown path. Run the REAL
# script against a throwaway worktree in the fixture and assert it removes both
# the worktree and its branch.
test_worktree_rm_still_works() {
    local sb="$FIXTURE/rmrepo"
    command mkdir -p "$sb"
    git_clean -C "${sb:?}" init -q
    git_clean -C "${sb:?}" config user.email "test@example.com"
    git_clean -C "${sb:?}" config user.name "Test"
    printf 'a\n' >"$sb/a"
    git_clean -C "${sb:?}" add a
    git_clean -C "${sb:?}" -c commit.gpgsign=false commit -qm a
    git_clean -C "${sb:?}" worktree add -q -b feature/issue-77 "$sb/.worktrees/issue-77" >/dev/null 2>&1

    local out rc=0
    out="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            HOME="$sb" TMUX= TMUX_TMPDIR="$sb/.tmux" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_BRANCH_PREFIX=feature/issue- \
            "$REAL_BASH" "$WT_RM" 77 2>&1)" || rc=$?
    assert_equals "0" "$rc" "worktree-rm.sh exits 0 (teardown path still works, AC#4)"
    assert_true "[ ! -e \"$sb/.worktrees/issue-77\" ]" "worktree-rm.sh removed the worktree"
    local br
    br="$(git_clean -C "${sb:?}" branch --list feature/issue-77)"
    assert_output_empty "$br" "worktree-rm.sh deleted the branch"
    assert_contains "$out" "removed worktree" "worktree-rm.sh reported the removal"

    # #665 AC3 — the script's OWN `git worktree remove --force` is now a
    # deny-set verb, so pin WHY the sanctioned path is still unaffected: this
    # guard is a PreToolUse hook on the BASH TOOL, so it only ever inspects the
    # command string a model submits. worktree-rm.sh is invoked as
    # `bash .../worktree-rm.sh N`; the forced remove inside it is a SUBPROCESS of
    # the script and never reaches the hook. Assert that directly — feed the hook
    # the exact invocation shape and require ALLOW. This is the claim the #665
    # decision rests on, so it is pinned by a test, not only by a header comment.
    assert_decision "$MAIN_DIR" "bash $WT_RM 77" allow \
        "#665 AC3: invoking worktree-rm.sh is ALLOWED (its forced remove is a subprocess, not a Bash-tool call)"
    assert_decision "$MAIN_DIR" "$WT_RM 77" allow \
        "#665 AC3: the bare-path invocation of worktree-rm.sh is ALLOWED too"
}

# --- Rule A regression: the subagent rule is untouched by the reordering ----
# The caller gate MOVED (from before the deny-set scan into it). That is
# exactly the kind of restructure that can silently drop the original rule, so
# re-assert both of its directions here as well.
test_rule_a_subagent_still_denied() {
    jq_required || return 0
    local payload out
    payload="$(jq -cn --arg w "$MAIN_DIR" \
        '{cwd:$w, agent_id:"a1", tool_name:"Bash", tool_input:{command:"rm -rf src/"}}')"
    out="$(printf '%s' "$payload" |
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" "$REAL_BASH" "$GUARD" 2>/dev/null)" || true
    assert_equals "deny" "$(decision "$out")" "Rule A: a subagent \`rm -rf\` is still DENIED after the gate move"
}
test_rule_a_subagent_scratch_still_allowed() {
    jq_required || return 0
    local payload out
    payload="$(jq -cn --arg w "$MAIN_DIR" \
        '{cwd:$w, agent_id:"a1", tool_name:"Bash", tool_input:{command:"rm -rf /tmp/scan/out"}}')"
    out="$(printf '%s' "$payload" |
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" "$REAL_BASH" "$GUARD" 2>/dev/null)" || true
    assert_equals "allow" "$(decision "$out")" "Rule A: the subagent /tmp scratch carve-out still ALLOWS"
}

# --- No-jq fallback still enforces Rule B ----------------------------------
# base macOS ships no jq, so the pure-bash extractor must reach the same verdict.
# Decision is read WITHOUT jq in the child, so assert on the raw stdout shape.
test_nojq_denies_worktree_reset() {
    local stub="$FIXTURE/stub-bin" payload out
    command mkdir -p "$stub"
    command ln -sf "$REAL_BASH" "$stub/bash"
    command ln -sf "$REAL_GIT" "$stub/git"
    payload="$(printf '{"cwd":"%s","tool_name":"Bash","tool_input":{"command":"git -C %s reset --hard"}}' \
        "$MAIN_DIR" "$WT_DIR")"
    out="$(printf '%s' "$payload" |
        /usr/bin/env -i PATH="$stub" "$REAL_BASH" "$GUARD" 2>/dev/null)" || true
    assert_contains "$out" '"permissionDecision":"deny"' \
        "no-jq path still DENIES a main-session worktree reset"
}
test_nojq_allows_main_reset() {
    local stub="$FIXTURE/stub-bin" payload out
    command mkdir -p "$stub"
    command ln -sf "$REAL_BASH" "$stub/bash"
    command ln -sf "$REAL_GIT" "$stub/git"
    payload="$(printf '{"cwd":"%s","tool_name":"Bash","tool_input":{"command":"git reset --hard"}}' "$MAIN_DIR")"
    out="$(printf '%s' "$payload" |
        /usr/bin/env -i PATH="$stub" "$REAL_BASH" "$GUARD" 2>/dev/null)" || true
    assert_output_empty "$out" "no-jq path still ALLOWS a main-checkout reset"
}

# --- Registration integrity -------------------------------------------------
test_hooks_registered() {
    jq_required || return 0
    local hooks_json="$REPO_ROOT/plugins/workflow/hooks/hooks.json"
    assert_file_exists "$hooks_json" "hooks.json exists"
    local ok
    ok="$(jq -r '
        (.hooks.PreToolUse // [])
        | map(select(.matcher == "Bash"
              and ((.hooks // []) | any(.command | test("bash-guard\\.sh")))))
        | length' "$hooks_json" 2>/dev/null || echo 0)"
    assert_equals "1" "$ok" "hooks.json still registers the PreToolUse Bash matcher"
}
