# shellcheck shell=bash
# Writer agents — bash-guard tests (issue #1914 split).
#
# Covers the redirect exemption for agents that hold Edit/Write (#720), the two
# issue agents that do not get it (#1889), and the allowlist drift guard.
#
# Sourced by tests/validate-bash-guard.sh, which defines GUARD / HOOKS_JSON /
# REAL_BASH and sources tests/lib/bash-guard-sandbox.sh BEFORE this file. This
# fragment only DEFINES test functions; the entry point dispatches them from its
# explicit ordered list.

# --- Writer subagents are not "read-only review/analysis" (#720) -------------
# A subagent holding Edit/Write is exempt from the REDIRECT deny only; it stays
# fully subject to the destructive deny-set. `typed_decision`/`typed_reason`
# carry an agent_type the plain helpers do not.
typed_reason() {
    printf '%s' "$(typed_payload "$1" "$2")" | "$REAL_BASH" "$GUARD" 2>/dev/null |
        jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null
}
test_writer_redirect_allowed() {
    jq_required || return 0
    assert_equals "allow" "$(typed_decision 'workflow:ci-fixer' 'echo x > tracked.py')" "a writer agent may redirect to a tracked path"
}
test_writer_bare_name_allowed() {
    jq_required || return 0
    assert_equals "allow" "$(typed_decision 'test-writer' 'echo x >> src/app.py')" "the un-namespaced agent_type spelling is honored"
}
test_writer_rm_still_denied() {
    jq_required || return 0
    assert_equals "deny" "$(typed_decision 'workflow:ci-fixer' 'rm -rf src/')" "a writer agent may NOT rm the live tree"
}
test_writer_reset_still_denied() {
    jq_required || return 0
    assert_equals "deny" "$(typed_decision 'workflow:ci-fixer' 'git reset --hard')" "a writer agent may NOT git reset --hard"
}
test_readonly_redirect_still_denied() {
    jq_required || return 0
    assert_equals "deny" "$(typed_decision 'review-audit:checker' 'echo x > tracked.py')" "a read-only agent's redirect still denies"
}
test_unknown_type_redirect_denied() {
    jq_required || return 0
    assert_equals "deny" "$(typed_decision 'some-unknown-agent' 'echo x > tracked.py')" "an UNKNOWN agent_type keeps full enforcement"
}
test_writer_reason_omits_readonly() {
    jq_required || return 0
    local reason
    reason="$(typed_reason 'workflow:ci-fixer' 'rm -rf src/')"
    assert_not_contains "$reason" "read-only" "a writer agent's deny reason does not call it read-only"
}
test_readonly_reason_keeps_wording() {
    jq_required || return 0
    local reason
    reason="$(typed_reason 'review-audit:checker' 'rm -rf src/')"
    assert_contains "$reason" "read-only" "a genuinely read-only agent keeps the original wording"
}

# The two issue agents hold Write only for their scratch files, so a redirect to a
# tracked path is denied to them, while the other writers keep it (#1889).
test_issue_agents_redirect_denied() {
    jq_required || return 0
    local agent
    for agent in issue-filer workflow:issue-filer issue-writer review-audit:issue-writer; do
        assert_equals "deny" "$(typed_decision "$agent" 'echo x > tracked.py')" "$agent may NOT redirect to a tracked path"
        assert_equals "deny" "$(typed_decision "$agent" 'echo x >> src/app.py')" "$agent may NOT append to a tracked path"
        assert_equals "allow" "$(typed_decision "$agent" 'gh label list 2>/dev/null; gh issue list > /tmp/out')" \
            "$agent may discard output or write under /tmp"
        assert_contains "$(typed_reason "$agent" 'echo x > tracked.py')" "with the Write tool" \
            "$agent is told which tool to use"
    done
    for agent in agent-author artifact-writer ci-fixer debugger rebase-agent refactorer skill-author test-writer; do
        assert_equals "allow" "$(typed_decision "$agent" 'echo x > tracked.py')" "$agent keeps its redirect"
    done
}

# DRIFT GUARD — the guard's writer allowlist must match the agents whose
# frontmatter actually grants Edit or Write. Without this, adding a writer agent
# (or removing Edit from an existing one) silently desynchronizes the carve-out:
# the new agent keeps getting false denials, or a now-read-only agent keeps an
# exemption it no longer earns. Derives the expected set from the .md files
# rather than restating it, so the test cannot drift in lockstep with the bug.
test_writer_allowlist_matches_frontmatter() {
    local expected actual
    # `-E` alternation, not BRE `\|` (#679): BSD grep reads `\|` as a LITERAL, so
    # on macOS the BRE spelling matches nothing, `expected` comes back empty and
    # the drift guard silently stops guarding — the exact silent-macOS-no-op
    # class #679 exists to prevent.
    expected="$(command grep -lE '^tools:.*(Edit|Write)' "$REPO_ROOT"/plugins/*/agents/*.md 2>/dev/null |
        while IFS= read -r f; do command basename "$f" .md; done | command sort -u)"
    assert_true "[ -n \"$expected\" ]" "found writer agents to check against"
    # Take only the ALTERNATION names inside the case arms — the bare
    # `name |` / `*:name |` patterns — never the `case`/`esac` keywords that
    # bound the block.
    actual="$(command sed -n '/^is_writer_agent=1/,/^esac/p' "$GUARD" |
        command tr '|' '\n' |
        command sed -n 's/^[[:space:]]*\**:*\([a-z][a-z-]*\)[[:space:]]*\\*[[:space:]]*)*[[:space:]]*$/\1/p' |
        command grep -Ev '^(case|esac)$' | command sort -u)"
    assert_equals "$expected" "$actual" "guard's writer allowlist matches the Edit/Write agent frontmatter"
}
