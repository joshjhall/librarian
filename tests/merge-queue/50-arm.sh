# shellcheck shell=bash
# merge-queue.sh arm (GitHub side) and the no-server-side-rebase pin (AC5).
#
# Sourced, not executed: dispatched by tests/validate-merge-queue.sh, which
# sources the shared stubs/helpers (tests/lib/merge-queue-sandbox.sh) first.
# HEAD40 is defined here and reused by 60-gitlab.sh, which is sourced after.

# ---------------------------------------------------------------------------
# 5. arm
# ---------------------------------------------------------------------------

arm_states() {
    local s
    : >"$SB/arm_states"
    for s in "$@"; do
        case "$s" in
            unarmed) printf '{"data":{"repository":{"pullRequest":{"state":"OPEN","autoMergeRequest":null,"isInMergeQueue":false}}}}\n' ;;
            armed) printf '{"data":{"repository":{"pullRequest":{"state":"OPEN","autoMergeRequest":{"enabledAt":"t"},"isInMergeQueue":false}}}}\n' ;;
            queued) printf '{"data":{"repository":{"pullRequest":{"state":"OPEN","autoMergeRequest":null,"isInMergeQueue":true}}}}\n' ;;
            merged) printf '{"data":{"repository":{"pullRequest":{"state":"MERGED","autoMergeRequest":null,"isInMergeQueue":false}}}}\n' ;;
        esac >>"$SB/arm_states"
    done
}

HEAD40="0123456789abcdef0123456789abcdef01234567"

test_arm_reads_back_and_rearms_once() {
    local out rc=0
    reset_logs
    arm_states unarmed armed
    out="$(mq_arm 7 --platform github --head "$HEAD40")"
    assert_equals true "$(kv "$out" armed)" "a silent first arm is caught and re-armed"
    assert_equals 2 "$(kv "$out" attempts)" "on the second attempt"
    assert_equals 2 "$(command grep -c '^pr merge 7 --auto --squash --match-head-commit' "$SB/gh.log")" \
        "both arms pinned the head"

    reset_logs
    arm_states unarmed
    out="$(mq_arm 7 --platform github --head "$HEAD40")" || rc=$?
    assert_exit 1 "$rc" "never armed -> exit 1"
    assert_equals false "$(kv "$out" armed)" "armed=false"
    assert_equals unarmed "$(kv "$out" read_back)" "with the read-back that proved it"

    reset_logs
    arm_states queued
    out="$(mq_arm 7 --platform github --head "$HEAD40")"
    assert_equals queued "$(kv "$out" mode)" "in a merge queue counts as armed"

    # #1316: the read-back must use a query real gh answers. The stub's
    # `pr view` refuses unlisted fields, so a read-back that drifts back to
    # `gh pr view --json isInMergeQueue` reads unreadable and fails above; this
    # pins the route and the variables it needs.
    reset_logs
    arm_states merged
    rc=0
    out="$(mq_arm 7 --platform github --head "$HEAD40")" || rc=$?
    assert_exit 0 "$rc" "merged on arm is a success"
    assert_equals merged "$(kv "$out" mode)" "a PR that merged on arm reads back merged"
    assert_equals 0 "$(command grep -c '^pr view' "$SB/gh.log")" "the read-back never asks gh pr view"
    rc=0
    gh pr view 7 --json state,isInMergeQueue >/dev/null 2>&1 || rc=$?
    assert_exit 1 "$rc" "the stub refuses a field real gh does not list (the guard that was missing)"
    assert_contains "$(command cat "$SB/gh.log")" "-f o=acme -f n=widgets -F p=7" \
        "it queries GraphQL for this repo's PR 7"
    # The stub projects canned JSON through the script's jq whatever the query
    # selects, so pin the selection itself: a query that stopped asking for a
    # field the projection reads would otherwise pass offline (#1316 review).
    local q
    q="$(command grep -m1 '^api graphql' "$SB/gh.log")"
    assert_contains "$q" "pullRequest(number:\$p){state isInMergeQueue autoMergeRequest{enabledAt}}" \
        "the query selects exactly the fields the read-back projects"
    reset_logs
    printf '{"data":{"repository":{"pullRequest":null}}}\n' >"$SB/arm_states"
    rc=0
    out="$(mq_arm 7 --platform github --head "$HEAD40")" || rc=$?
    assert_exit 1 "$rc" "a null pullRequest (wrong PR/repo) is not armed"
    assert_equals unreadable "$(kv "$out" read_back)" "and reads back unreadable, never unarmed"
    reset_logs
    : >"$SB/repo_view_fail"
    arm_states armed
    rc=0
    out="$(mq_arm 7 --platform github --head "$HEAD40")" || rc=$?
    assert_exit 1 "$rc" "an unresolvable repo slug is not armed"
    assert_equals unreadable "$(kv "$out" read_back)" "it reads back unreadable"
    assert_equals 0 "$(command grep -c '^api graphql' "$SB/gh.log")" "and never queries GraphQL blind"
    local bad
    for bad in widgets ''; do
        reset_logs
        printf '%s\n' "$bad" >"$SB/repo_view_out"
        arm_states armed
        rc=0
        out="$(mq_arm 7 --platform github --head "$HEAD40")" || rc=$?
        assert_exit 1 "$rc" "a slash-less slug ('$bad') is not armed"
        assert_equals 0 "$(command grep -c '^api graphql' "$SB/gh.log")" "nor queried blind ('$bad')"
    done
    reset_logs
    : >"$SB/graphql_fail"
    arm_states armed
    rc=0
    out="$(mq_arm 7 --platform github --head "$HEAD40")" || rc=$?
    assert_exit 1 "$rc" "an unreadable read-back is never read as armed"
    assert_equals unreadable "$(kv "$out" read_back)" "and says so"

    rc=0
    mq_arm 7 --platform github --head abc >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "a short --head is a usage error"
    rc=0
    mq_arm 7 --platform github >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "an unpinned arm (no --head) is refused — never merge an unjudged commit"
    reset_logs
    arm_states armed
    out="$(mq_arm 7 --platform github --head "$HEAD40$HEAD40" 2>&1 || true)"
    assert_contains "$out" "usage" "an 80-hex head is refused"
    out="$(mq_arm 7 --platform github --head "${HEAD40}0123456789abcdef01234567")"
    assert_equals true "$(kv "$out" armed)" "a 64-hex SHA-256 head is accepted"
}

# #1387: the gh stub accepts every merge, as GitHub does for an admin's token whose
# ruleset bypass covers it. The arm must stop before it asks.
test_arm_refuses_a_human_merge_path() {
    local out rc=0 head p
    arm_repo 'schema_version = 1\n[review]\nhuman_merge_paths = ["/gate.sh"]\n'
    head="$(command git -C "${ARM_REPO:?}" rev-parse HEAD)"
    for p in github gitlab; do
        reset_logs
        arm_states armed
        rc=0
        out="$(mq_arm 7 --platform "$p" --head "$head")" || rc=$?
        assert_equals "1 human-merge-path" "$rc $(kv "$out" read_back)" "$p: refused by name"
        assert_contains "$out" "path=gate.sh" "$p: names the path"
        assert_equals 0 "$(command cat "$SB/gh.log" "$SB/glab.log" | command grep -cE '^(pr|mr) merge')" "$p: the forge is never asked to merge"
    done
    # An earlier arm covered another head, and is still on.
    local want
    for want in "unarmed false" "armed true" "queued true" "merged false"; do
        reset_logs
        arm_states "${want% *}"
        out="$(mq_arm 7 --platform github --head "$head" 2>"$SB/arm.err")" || true
        assert_equals "$want" "$(kv "$out" state) $(kv "$out" armed)" "${want% *}: the state it found"
        case "$want" in
            *true) assert_contains "$(command cat "$SB/arm.err")" "disarm it now" "${want% *}: says to disarm" ;;
            *) assert_equals "" "$(command cat "$SB/arm.err")" "${want% *}: quiet" ;;
        esac
    done
    reset_logs
    : >"$SB/graphql_fail"
    out="$(mq_arm 7 --platform github --head "$head" 2>"$SB/arm.err")" || true
    assert_equals "unreadable" "$(kv "$out" state)" "a state that cannot be read"
    assert_contains "$(command cat "$SB/arm.err")" "disarm it now" "is not taken for unarmed"
    # A policy that cannot be read is not an absent one.
    arm_repo 'garbage\n'
    # On the base only: merge-queue.sh reads its own settings from the checkout, and would
    # stop there before it armed anything.
    printf 'schema_version = 1\n' >"$ARM_REPO/librarian.toml"
    local err
    for want in armed unarmed; do
        reset_logs
        arm_states "$want"
        rc=0
        mq_arm 7 --platform github --head "$HEAD40" >/dev/null 2>"$SB/arm.err" || rc=$?
        err="$(command cat "$SB/arm.err")"
        assert_exit 3 "$rc" "an unusable librarian.toml on the base ($want)"
        assert_contains "$err" "cannot tell whether a human must merge #7" "and arm is what stops ($want)"
        assert_equals 0 "$(command grep -c '^pr merge' "$SB/gh.log")" "nor is the forge asked to merge then ($want)"
        if [ "$want" = armed ]; then
            assert_contains "$err" "disarm it now" "an earlier arm is reported there too"
        else
            assert_not_contains "$err" "disarm" "and only if there is one"
        fi
    done
    arm_repo
    rc=0
    mq arm 7 --platform github --head "$HEAD40" >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "--base is required"
}

# #1911: under merge.closing_keywords = "forbid", an arm that would close an issue stops
# before the forge is asked to merge.
test_arm_refuses_a_closing_keyword() {
    local out rc head want
    arm_repo 'schema_version = 1\n[merge]\nclosing_keywords = "forbid"\n'
    command git -C "${ARM_REPO:?}" commit -q --amend -m 'change' -m 'Closes #12'
    head="$(command git -C "${ARM_REPO:?}" rev-parse HEAD)"
    reset_logs
    printf '{"title":"t","body":"","closingIssuesReferences":[]}\n' >"$SB/gh_pr_json"
    arm_states armed
    rc=0
    out="$(mq_arm 7 --platform github --head "$head" 2>"$SB/arm.err")" || rc=$?
    assert_equals "1 closing-keywords" "$rc $(kv "$out" read_back)" "refused by name"
    assert_contains "$out" "hit=commit ${head:0:12}: Closes #12" "names the commit"
    assert_contains "$(command cat "$SB/arm.err")" "disarm it now" "reports an earlier arm"
    assert_equals "true armed" "$(kv "$out" armed) $(kv "$out" state)" "and says that it is on"
    assert_equals 0 "$(command grep -c '^pr merge' "$SB/gh.log")" "the forge is never asked to merge"

    reset_logs
    printf '{"title":"t","body":"","closingIssuesReferences":[]}\n' >"$SB/gh_pr_json"
    arm_states unarmed
    rc=0
    out="$(mq_arm 7 --platform github --head "$head" 2>"$SB/arm.err")" || rc=$?
    assert_equals "1 closing-keywords false unarmed" \
        "$rc $(kv "$out" read_back) $(kv "$out" armed) $(kv "$out" state)" "refused when nothing was armed"
    assert_not_contains "$(command cat "$SB/arm.err")" "disarm it now" "and there is nothing to disarm"

    # It has merged, so there is nothing to refuse. A squash leaves the branch's commits
    # off the base, so the keyword is still found.
    reset_logs
    printf '{"title":"t","body":"","closingIssuesReferences":[]}\n' >"$SB/gh_pr_json"
    arm_states merged
    rc=0
    out="$(mq_arm 7 --platform github --head "$head" 2>"$SB/arm.err")" || rc=$?
    assert_equals "0 true merged" "$rc $(kv "$out" armed) $(kv "$out" mode)" "a PR that has merged already is not refused"
    assert_contains "$(command cat "$SB/arm.err")" "may have closed an issue" "but the caller is told"
    assert_contains "$out" "hit=commit ${head:0:12}: Closes #12" "and by what"

    command git -C "${ARM_REPO:?}" commit -q --amend -m 'change' -m 'Refs #12'
    head="$(command git -C "${ARM_REPO:?}" rev-parse HEAD)"
    reset_logs
    printf '{"title":"t","body":"","closingIssuesReferences":[]}\n' >"$SB/gh_pr_json"
    arm_states armed
    rc=0
    out="$(mq_arm 7 --platform github --head "$head")" || rc=$?
    assert_equals "0 true" "$rc $(kv "$out" armed)" "Refs arms"

    # A PR that cannot be read is not one without keywords.
    reset_logs
    printf 'not json\n' >"$SB/gh_pr_json"
    arm_states unarmed
    rc=0
    mq_arm 7 --platform github --head "$head" >/dev/null 2>"$SB/arm.err" || rc=$?
    assert_exit 3 "$rc" "an unreadable PR"
    assert_contains "$(command cat "$SB/arm.err")" "cannot tell whether merging #7 closes an issue" "and arm is what stops"
    assert_equals 0 "$(command grep -c '^pr merge' "$SB/gh.log")" "nor is the forge asked to merge then"

    # The base has all of the branch, so there is no commit to check. That is fine only
    # when the PR has merged.
    command git -C "${ARM_REPO:?}" update-ref refs/remotes/origin/main HEAD
    for want in "merged 0 merged" "unarmed 3 "; do
        reset_logs
        printf '{"title":"t","body":"","closingIssuesReferences":[]}\n' >"$SB/gh_pr_json"
        arm_states "${want%% *}"
        rc=0
        out="$(mq_arm 7 --platform github --head "$head" 2>"$SB/arm.err")" || rc=$?
        assert_equals "${want#* }" "$rc $(kv "$out" mode)" "nothing left to merge, and the PR is ${want%% *}"
        assert_not_contains "$(command cat "$SB/arm.err")" "may have closed an issue" "no keyword was found (${want%% *})"
        assert_equals 0 "$(command grep -c '^pr merge' "$SB/gh.log")" "and the forge is not asked to merge it"
    done
    command rm -f "$SB/gh_pr_json"
    arm_repo
}

# #1603: asked before pushing to a PR the forge may merge on its own.
test_armed_reads_queue_and_auto_merge() {
    local s out rc
    for s in queued armed merged; do
        reset_logs
        arm_states "$s"
        rc=0
        out="$(mq armed 7 --platform github)" || rc=$?
        assert_equals "1 $s" "$rc $(kv "$out" state)" "$s is not safe to push to"
    done
    reset_logs
    arm_states unarmed
    rc=0
    out="$(mq armed 7 --platform github)" || rc=$?
    assert_equals "0 unarmed" "$rc $(kv "$out" state)" "neither queued nor armed"
    assert_equals 0 "$(command grep -c '^pr merge' "$SB/gh.log")" "it is read-only: nothing is armed"
    : >"$SB/graphql_fail"
    rc=0
    out="$(mq armed 7 --platform github 2>/dev/null)" || rc=$?
    assert_equals "3 " "$rc $(kv "$out" state)" "an unreadable answer is exit 3, never unarmed"
    rc=0
    mq armed --platform github >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "a missing PR number is a usage error"
}

# AC5 (GitHub half): no server-side rebase is requested. The GitLab half is
# test_never_server_side_rebase_gitlab in 60-gitlab.sh, so this one still runs
# on a host whose glab cases skip for want of python3.
test_never_server_side_rebase() {
    reset_logs
    arm_states armed
    mq_arm 7 --platform github --head "$HEAD40" >/dev/null
    # Non-vacuity: the log must actually hold the arm call being inspected.
    assert_contains "$(command cat "$SB/gh.log")" "pr merge 7 --auto" "gh log captured the arm"
    assert_not_contains "$(command cat "$SB/gh.log")" "update-branch" "gh: never update-branch"
    # Executable lines only — the header deliberately NAMES the forbidden calls.
    assert_not_contains "$(command grep -vE '^[[:space:]]*#' "$MQ")" "update-branch" \
        "merge-queue.sh never runs update-branch"
    assert_not_contains "$(command grep -vE '^[[:space:]]*#' "$MQ")" "--rebase" \
        "merge-queue.sh never passes --rebase to a forge merge"
}

# The method is the repo's merge.method, checked against the forge first (#1386).
test_arm_uses_the_repos_merge_method() {
    local out rc=0 err
    reset_logs
    arm_repo 'schema_version = 1\n[merge]\nmethod = "octopus"\n'
    # On the base only, as in the case above.
    printf 'schema_version = 1\n' >"$ARM_REPO/librarian.toml"
    arm_states armed
    err="$(mq_arm 7 --platform github --head "$HEAD40" 2>&1 >/dev/null)" || rc=$?
    assert_exit 3 "$rc" "an unusable policy stops the arm"
    assert_contains "$err" "cannot tell whether a human must merge #7; this call did not arm it" "at the first read of it"
    assert_contains "$err" "its auto-merge is armed: disarm it now" "an earlier arm is still on"
    rc=0
    arm_states unarmed
    err="$(mq_arm 7 --platform github --head "$HEAD40" 2>&1 >/dev/null)" || rc=$?
    assert_exit 3 "$rc" "nor does it arm an unarmed PR"
    assert_not_contains "$err" "disarm it now" "which needs no disarming"
    assert_equals 0 "$(command grep -c '^pr merge' "$SB/gh.log")" "the forge is not asked to merge"
    # The stub answers neither the repo's buttons nor its rules: unread is not allowed.
    reset_logs
    rc=0
    arm_repo 'schema_version = 1\n[merge]\nmethod = "merge"\n'
    err="$(mq_arm 7 --platform github --head "$HEAD40" 2>&1 >/dev/null)" || rc=$?
    assert_exit 3 "$rc" "an unread forge stops the arm"
    assert_contains "$err" "cannot use the repo's merge method for #7; this call did not arm it" "for the method"
    assert_not_contains "$err" "disarm it now" "with nothing to disarm"
    rc=0
    arm_states armed
    err="$(mq_arm 7 --platform github --head "$HEAD40" 2>&1 >/dev/null)" || rc=$?
    assert_exit 3 "$rc" "nor is an earlier arm renewed"
    assert_contains "$err" "cannot use the repo's merge method for #7" "for the same reason"
    assert_contains "$err" "its auto-merge is armed: disarm it now" "and that arm is reported"
    assert_equals 0 "$(command grep -c '^pr merge' "$SB/gh.log")" "still nothing merged"
    printf '{"allow_squash_merge":true,"allow_merge_commit":true,"allow_rebase_merge":false}\n' >"$SB/repo_api"
    printf '[]\n' >"$SB/rules_api"
    reset_logs
    arm_states armed
    out="$(mq_arm 7 --platform github --head "$HEAD40")"
    assert_equals true "$(kv "$out" armed)" "an allowed method arms"
    assert_contains "$(command cat "$SB/gh.log")" "pr merge 7 --auto --merge --match-head-commit $HEAD40" "with that method"
    command rm -f "$SB/repo_api" "$SB/rules_api"
    arm_repo
}
