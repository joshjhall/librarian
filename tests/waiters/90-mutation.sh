# shellcheck shell=bash
# Mutation check (#1433 AC3): a tool error turned into "pending" must FAIL this
# suite. Each case copies the scripts under test, plants the exact regression
# the contract forbids, points $WAITERS at the copy, and replays every waiter's
# exit-3 cases expecting 9 — a tool error misread as pending waits out the
# ceiling instead of failing loud. If the replay still reads 3 the exit-3
# assertions do not bite, and an anchor that no longer matches fails outright,
# so a refactor cannot quietly retire the check.
#
# The *_tool_error_cases / *_reducer_error_cases functions are defined by the
# per-waiter fragments; this one must be sourced after them.
#
# Sourced, not executed: dispatched by tests/validate-waiters.sh.

WF_TOOL_ERROR_SETS="wait_merged_tool_error_cases wait_container_tool_error_cases wait_http_tool_error_cases wait_cmd_tool_error_cases merge_batch_tool_error_cases human_merge_tool_error_cases closing_tool_error_cases merged_batch_tool_error_cases"
WF_REDUCER_ERROR_SETS="wait_merged_reducer_error_cases wait_container_reducer_error_cases"
WF_REDUCERS="github-runs.py container-health.py"

# mutant_copy DIR — a fresh copy of the scripts dir.
mutant_copy() {
    command rm -rf "$1"
    command cp -R "$WF_SCRIPTS" "$1"
}

# replay SETS — run each case set expecting 9, on the fast clock (see the
# sandbox) so ~25 pending-to-the-ceiling runs do not each wait out a second.
replay() {
    # shellcheck disable=SC2034  # read by run_waiter (dynamic scope)
    local fn WF_FAST_CLOCK=1
    for fn in $1; do
        if ! declare -F "$fn" >/dev/null; then
            _fail "$fn is not defined — a waiter fragment dropped its mutation hook"
            continue
        fi
        "$fn" 9
    done
}

test_mutation_loop_tool_error_to_pending() {
    local m="$WF_SB/mutant-loop" anchor
    mutant_copy "$m"
    # shellcheck disable=SC2016  # the anchor is the literal source line
    anchor='        polled="$(probe)" || exit 3'
    [ "$(command grep -cxF "$anchor" "$m/wait-loop.sh")" = 1 ] || {
        _fail "loop mutation anchor is not exactly one line — update the mutation"
        return
    }
    command sed 's/^        polled="\$(probe)" || exit 3$/        polled="$(probe)" || polled="result=pending"/' \
        "$WF_SCRIPTS/wait-loop.sh" >"$m/wait-loop.sh"
    command grep -qF 'polled="result=pending"' "$m/wait-loop.sh" || {
        _fail "loop mutation did not apply"
        return
    }
    # shellcheck disable=SC2034  # read by run_waiter (dynamic scope)
    local WAITERS="$m"
    replay "$WF_TOOL_ERROR_SETS"
}

test_mutation_reducer_tool_error_to_pending() {
    local m="$WF_SB/mutant-reducer" r
    mutant_copy "$m"
    for r in $WF_REDUCERS; do
        [ "$(command grep -cx '        return 3' "$m/$r")" = 1 ] || {
            _fail "$r: the InputError 'return 3' is not exactly one line — update the mutation"
            return
        }
        command sed 's/^        return 3$/        print("result=pending\\ndetail=mutant"); return 0/' \
            "$WF_SCRIPTS/$r" >"$m/$r"
        command grep -qF 'detail=mutant' "$m/$r" || {
            _fail "$r: reducer mutation did not apply"
            return
        }
    done
    # shellcheck disable=SC2034  # read by run_waiter (dynamic scope)
    local WAITERS="$m"
    replay "$WF_REDUCER_ERROR_SETS"
}

# #1434's acceptance criterion: a merge that is not pinned to the expected sha
# must fail the suite.
test_mutation_unpinned_merge() {
    local m="$WF_SB/mutant-pin"
    mutant_copy "$m"
    # shellcheck disable=SC2016  # the pattern is the literal source text
    command sed 's/--raw-field "sha=\${GB_SHA\[\$i\]}" //' \
        "$WF_SCRIPTS/merge-when-green.sh" >"$m/merge-when-green.sh"
    ! command cmp -s "$WF_SCRIPTS/merge-when-green.sh" "$m/merge-when-green.sh" || {
        _fail "the pin mutation did not apply — update the mutation"
        return
    }
    # shellcheck disable=SC2034  # read by run_waiter (dynamic scope)
    local WAITERS="$m"
    mg_pinned_merge
    assert_exit 99 "$RC" "an unpinned merge call is one the stub refuses"
    assert_contains "$(mg_calls)" "/merge --method PUT --field" "and it was the merge call that lost its pin"
    assert_not_contains "$OUT" "state=merged" "so the merged case cannot pass"
}

# #1898: a merge that skips the reserved-path check must fail the suite.
test_mutation_no_human_merge_check() {
    local m="$WF_SB/mutant-human"
    mutant_copy "$m"
    command sed 's/policy_mr "\$i" "\$target" || //' \
        "$WF_SCRIPTS/merge-when-green.sh" >"$m/merge-when-green.sh"
    ! command cmp -s "$WF_SCRIPTS/merge-when-green.sh" "$m/merge-when-green.sh" || {
        _fail "the human-merge mutation did not apply — update the mutation"
        return
    }
    # shellcheck disable=SC2034  # read by run_waiter (dynamic scope)
    local WAITERS="$m"
    mh_reserved
    assert_exit 0 "$RC" "without the check the reserved MR merges"
    assert_contains "$(mg_calls)" "--method PUT" "so the held case cannot pass"
}

# #1931: so must a merge that skips the closing check.
test_mutation_no_closing_check() {
    local m="$WF_SB/mutant-closes"
    mutant_copy "$m"
    command sed 's/forbid) closing_mr ;;/forbid) return 1 ;;/' \
        "$WF_SCRIPTS/gitlab-merge-policy.sh" >"$m/gitlab-merge-policy.sh"
    ! command cmp -s "$WF_SCRIPTS/gitlab-merge-policy.sh" "$m/gitlab-merge-policy.sh" || {
        _fail "the closing mutation did not apply — update the mutation"
        return
    }
    # shellcheck disable=SC2034  # read by run_waiter (dynamic scope)
    local WAITERS="$m"
    cl_closes
    assert_exit 0 "$RC" "without the check the MR that closes an issue merges"
    assert_contains "$(mg_calls)" "--method PUT" "so the held case cannot pass"
}
