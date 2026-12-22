# shellcheck shell=bash
# 20-merged.sh — wait-merged.sh, the post-merge pipeline waiter (#1433).
# Sourced by tests/validate-waiters.sh; uses tests/lib/waiters-sandbox.sh.
#
# gh cases pass --platform gh explicitly and serve RAW `gh api …/actions/runs`
# pages, field-checked by the stub against tests/lib/gh-api-fields.tsv. Pending
# cases run at the ceiling (--level 3 --elapsed-min 45: ci-wait-timeout.sh says
# stop on the first poll), so a tool error misread as pending comes back 9, not
# 3 — which is what the mutation fragment replays through the two
# wait_merged_*_error_cases functions.

WM_SHA="0123456789abcdef0123456789abcdef01234567"
WM_OTHER="fedcba9876543210fedcba9876543210fedcba98"

# wm_ep PAGE [SIZE] — the exact gh argv for one page of runs on WM_SHA.
wm_ep() {
    command printf 'gh api repos/{owner}/{repo}/actions/runs?head_sha=%s&per_page=%s&page=%s' \
        "$WM_SHA" "${2:-100}" "$1"
}

# wm_run ID WORKFLOW_ID NAME STATUS CONCLUSION [SHA] — one run object (real
# fields only). CONCLUSION is a JSON literal: null or "success".
wm_run() {
    command printf '{"id":%s,"workflow_id":%s,"name":"%s","head_sha":"%s","status":"%s","conclusion":%s,"event":"push","head_branch":"main","path":".github/workflows/%s.yml"}' \
        "$1" "$2" "$3" "${6:-$WM_SHA}" "$4" "$5" "$3"
}

# wm_page TOTAL RUN… — one runs page.
wm_page() {
    local total="$1" runs="" r
    shift
    for r in "$@"; do runs="$runs${runs:+,}$r"; done
    command printf '{"total_count":%s,"workflow_runs":[%s]}' "$total" "$runs"
}

WM_OK="$(wm_run 101 9 CI completed '"success"')"
WM_DEPLOY_OK="$(wm_run 102 10 Deploy completed '"success"')"
WM_FAILED="$(wm_run 102 10 Deploy completed '"failure"')"
WM_RUNNING="$(wm_run 102 10 Deploy in_progress null)"

# run_wm ARGS… — wait-merged.sh on gh for WM_SHA at the ceiling.
run_wm() {
    run_waiter wait-merged.sh --sha "$WM_SHA" --platform gh --level 3 \
        --elapsed-min 45 --interval 1 "$@"
}

# --- outcomes -------------------------------------------------------------------

test_wait_merged_pass() {
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 2 "$WM_OK" "$WM_DEPLOY_OK")"
    run_wm
    assert_exit 0 "$RC" "every run on the merge sha green -> 0"
    assert_equals pass "$(val result)" "result=pass"
    assert_contains "$(val detail)" "CI:completed/success" "detail names the runs"
    assert_contains "$(val detail)" "2 run(s)" "detail counts the runs"
}

test_wait_merged_fail() {
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 2 "$WM_OK" "$WM_FAILED")"
    run_wm
    assert_exit 1 "$RC" "a failed run -> 1"
    assert_equals fail "$(val result)" "result=fail"
    assert_contains "$(val detail)" "Deploy:completed/failure" "the failed run is named"
}

test_wait_merged_pending_at_ceiling() {
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 2 "$WM_OK" "$WM_RUNNING")"
    run_wm
    assert_exit 9 "$RC" "a run still in progress at the ceiling -> 9"
    assert_equals pending "$(val result)" "result=pending"
    assert_equals stop "$(val verdict)" "ci-wait-timeout.sh's verdict is reported"
}

test_wait_merged_no_runs_yet() {
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 0)"
    run_wm
    assert_exit 9 "$RC" "no run on the sha yet is pending (9), never a pass"
    # Runs for another sha are not this deploy.
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 1 "$(wm_run 7 9 CI completed '"success"' "$WM_OTHER")")"
    run_wm
    assert_exit 9 "$RC" "a run on another sha does not count"
}

test_wait_merged_named_workflow_not_created() {
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 1 "$WM_OK")"
    run_wm --workflow Deploy
    assert_exit 9 "$RC" "a --workflow with no run yet is pending, even though CI passed"
    assert_contains "$(val detail)" "Deploy:none" "the missing workflow is named"
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 2 "$WM_OK" "$WM_DEPLOY_OK")"
    run_wm --workflow Deploy
    assert_exit 0 "$RC" "the named workflow, once green -> 0"
}

test_wait_merged_repeated_workflow_flags() {
    # Every --workflow counts, not only the last: the bad one is named first.
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 2 "$WM_OK" "$WM_FAILED")"
    run_wm --workflow Deploy --workflow CI
    assert_exit 1 "$RC" "the first-named workflow failed -> 1"
    run_wm --workflow Pages --workflow CI
    assert_exit 9 "$RC" "the first-named workflow has no run yet -> pending"
    run_wm --workflow CI.yml
    assert_exit 0 "$RC" "a workflow file name selects that workflow: $ERR"
}

test_wait_merged_l1_checkpoint() {
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 1 "$WM_RUNNING")"
    run_waiter wait-merged.sh --sha "$WM_SHA" --platform gh --level 1 \
        --elapsed-min 15 --interval 1
    assert_exit 8 "$RC" "L1 at the checkpoint -> 8 (ask the human)"
    assert_equals checkpoint "$(val verdict)" "verdict=checkpoint"
}

test_wait_merged_latest_per_workflow() {
    # Measured: workflow_run-triggered workflows put several runs with ONE
    # workflow_id on a sha. The newest one counts.
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 2 "$(wm_run 50 9 CI completed '"failure"')" \
        "$(wm_run 51 9 CI completed '"success"')")"
    run_wm
    assert_exit 0 "$RC" "an old failed run superseded by a newer green one -> 0"
}

test_wait_merged_follow_ons_only() {
    # Measured on main: a green `workflow_run` helper was the ONLY run on a
    # just-merged sha, and an unnamed wait read that as a finished deploy.
    local follow_on="${WM_OK/\"event\":\"push\"/\"event\":\"workflow_run\"}"
    assert_contains "$follow_on" '"workflow_run"' "the fixture really is a follow-on"
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 1 "$follow_on")"
    run_wm
    assert_exit 9 "$RC" "only workflow_run follow-ons -> pending, never pass"
    run_wm --workflow CI
    assert_exit 0 "$RC" "a follow-on named with --workflow counts"
}

test_stub_refuses_invented_gh_fields() {
    # The guard on this file's own fixtures: a field GitHub never returns must be
    # refused by the stub, at both levels it checks.
    local bad_run="${WM_OK/\"id\":/\"invented_run_key\":1,\"id\":}" body
    for body in "$(wm_page 1 "$bad_run")" '{"total_count":0,"invented_top_key":1,"workflow_runs":[]}'; do
        new_case
        wfx "$(wm_ep 1)" "$body"
        run_wm
        assert_exit 99 "$RC" "an invented field is refused, not served"
        assert_contains "$ERR" "invented field(s) invented_" "the refusal names the field"
    done
}

test_wait_merged_multi_page() {
    new_case
    wfx "$(wm_ep 1 2)" "$(wm_page 3 "$WM_OK" "$WM_DEPLOY_OK")"
    wfx "$(wm_ep 2 2)" "$(wm_page 3 "$(wm_run 103 11 Pages completed '"failure"')")"
    LIBRARIAN_WAIT_GH_PAGE_SIZE=2 run_wm
    assert_exit 1 "$RC" "a failure on page 2 is read -> 1"
    assert_contains "$(val detail)" "Pages:completed/failure" "page 2's run is in the detail"

    # A run created between the two page reads: page 2 repeats a run and the
    # union is short of total_count. The second read of the chain is whole.
    new_case
    local late
    late="$(wm_run 104 12 Late completed '"success"')"
    wfx "$(wm_ep 1 2)" "$(wm_page 2 "$WM_DEPLOY_OK" "$WM_OK")"
    wfx "$(wm_ep 2 2)" "$(wm_page 3 "$WM_OK")"
    LIBRARIAN_WAIT_GH_PAGE_SIZE=2 run_wm
    assert_exit 3 "$RC" "a chain that stays short -> 3"
    : >"$WF_FX/calls"
    wfx "$(wm_ep 1 2)" "$(wm_page 3 "$late" "$WM_DEPLOY_OK")" .2
    LIBRARIAN_WAIT_GH_PAGE_SIZE=2 run_wm
    assert_exit 0 "$RC" "a chain that is whole on the second read passes: $ERR"

    # Only a short chain is read again: an unreadable one is final, even though
    # a second read would pass here.
    new_case
    wfx "$(wm_ep 1 2)" "$(wm_page 3 "$WM_DEPLOY_OK" "$WM_OK")"
    wfx "$(wm_ep 2 2)" "$(wm_page 3 "$(wm_run 104 12 Late melting null)")"
    wfx "$(wm_ep 2 2)" "$(wm_page 3 "$late")" .2
    LIBRARIAN_WAIT_GH_PAGE_SIZE=2 run_wm
    assert_exit 3 "$RC" "an unknown status -> 3"
    assert_equals 2 "$(command grep -c 'gh api' "$WF_FX/calls")" "... without a second read"
}

# --- usage ----------------------------------------------------------------------

test_wait_merged_usage() {
    local a
    for a in "" "--level 3" "--sha abc --level 3" \
        "--sha ${WM_SHA}0 --level 3" "--sha 0123456789ABCDEF0123456789ABCDEF01234567 --level 3" \
        "--sha $WM_SHA" "--sha $WM_SHA --level 3 --platform bitbucket" \
        "--sha $WM_SHA --level 3 --bogus" "--sha $WM_SHA --level 3 --interval x" "--sha $WM_SHA --level 9 --platform gh" \
        "--sha $WM_SHA --level 3 --platform glab --workflow Deploy"; do
        new_case
        # shellcheck disable=SC2086  # word-split on purpose: each case is an argv
        run_waiter wait-merged.sh $a
        assert_exit 2 "$RC" "usage error -> 2: '$a'"
    done
    new_case
    run_waiter wait-merged.sh --sha "" --level 3 --platform gh
    assert_exit 2 "$RC" "an explicitly EMPTY --sha is a failed substitution -> 2"
    new_case
    run_waiter wait-merged.sh --sha "$WM_SHA" --level 3 --platform gh --workflow ""
    assert_exit 2 "$RC" "an explicitly EMPTY --workflow -> 2"
    new_case
    LIBRARIAN_WAIT_GH_PAGE_SIZE=101 run_wm
    assert_exit 2 "$RC" "a page size over GitHub's 100 cap -> 2"
    new_case
    LIBRARIAN_WAIT_GH_MAX_PAGES=0 run_wm
    assert_exit 2 "$RC" "a zero page cap -> 2"
}

# --- glab dispatch ----------------------------------------------------------------

# wm_glab_ep — ci-wait-gitlab.sh's sha-mode argv (page size 100, page 1).
wm_glab_ep() {
    command printf 'glab api projects/:id/pipelines?sha=%s&per_page=100&page=1' "$WM_SHA"
}

test_wait_merged_glab_dispatch() {
    new_case
    wfx "$(wm_glab_ep)" "[{\"id\":11,\"sha\":\"$WM_SHA\",\"ref\":\"main\",\"status\":\"success\",\"source\":\"push\"}]"
    run_waiter wait-merged.sh --sha "$WM_SHA" --platform glab --level 3 --interval 1
    assert_exit 0 "$RC" "glab: ci-wait-gitlab.sh --sha decides -> 0"
    assert_equals 1 "$(val pipelines)" "ci-wait-gitlab.sh's own block passes through"
    new_case
    wfx "$(wm_glab_ep)" "[{\"id\":11,\"sha\":\"$WM_SHA\",\"ref\":\"main\",\"status\":\"running\",\"source\":\"push\"}]"
    run_waiter wait-merged.sh --sha "$WM_SHA" --platform glab --level 3 \
        --elapsed-min 45 --interval 1
    assert_exit 9 "$RC" "glab: --elapsed-min reaches ci-wait-gitlab.sh (pending at the ceiling -> 9)"
    # 30 min is an L1 checkpoint with 1 extension used and not with 2.
    run_waiter wait-merged.sh --sha "$WM_SHA" --platform glab --level 1 \
        --elapsed-min 30 --extensions-used 1 --interval 0
    assert_exit 8 "$RC" "glab: a checkpoint with 1 extension used"
    command rm -f "$WF_FX/calls"
    wfx "$(wm_glab_ep)" "[{\"id\":11,\"sha\":\"$WM_SHA\",\"ref\":\"main\",\"status\":\"success\",\"source\":\"push\"}]" .2
    run_waiter wait-merged.sh --sha "$WM_SHA" --platform glab --level 1 \
        --elapsed-min 30 --extensions-used 2 --interval 0
    assert_exit 0 "$RC" "glab: --extensions-used reaches ci-wait-gitlab.sh, which polls on"
    new_case
    wfx "$(wm_glab_ep)" 1 .rc
    wfx "$(wm_glab_ep)" 'glab: 401 Unauthorized' .err
    run_waiter wait-merged.sh --sha "$WM_SHA" --platform glab --level 3 --interval 1
    assert_exit 3 "$RC" "glab: an auth error passes through as a tool error: $ERR"
    new_case
    wfx "$(wm_glab_ep)" '<html>502 Bad Gateway</html>'
    run_waiter wait-merged.sh --sha "$WM_SHA" --platform glab --level 3 --interval 1
    assert_exit 3 "$RC" "glab: unparseable output passes through as a tool error: $ERR"
}

test_wait_merged_stderr_warning_is_not_parsed() {
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 1 "$WM_OK")"
    wfx "$(wm_ep 1)" 'warning: a new release of gh is available' .err
    run_wm
    assert_exit 0 "$RC" "a warning beside good output still passes: $ERR"
}

test_wait_merged_missing_runtime() {
    # Each missing piece is exit 3 with no result block, never a guess.
    local what p
    for what in gh python3; do
        new_case
        wfx "$(wm_ep 1)" "$(wm_page 1 "$WM_OK")"
        p="$(wf_path_without "$what")"
        WF_PATH="$p" run_wm
        assert_exit 3 "$RC" "no $what on PATH -> 3: $ERR"
        assert_contains "$ERR" "$what not found" "names $what"
        assert_equals "" "$OUT" "no result block without $what"
    done
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 1 "$WM_OK")"
    p="$(wf_path_without)"
    WF_PATH="$p" run_wm
    assert_exit 0 "$RC" "control: the same PATH with everything passes: $ERR"
    command printf '#!%s\nexit 1\n' "$(type -P sh)" >"$p/python3"
    WF_PATH="$p" run_wm
    assert_exit 3 "$RC" "a python3 that fails the version probe -> 3"
    assert_contains "$ERR" "older than 3.11" "names the version"

    command rm -rf "$WF_SB/no-reducer"
    command cp -R "$WAITERS" "$WF_SB/no-reducer"
    command rm -f "$WF_SB/no-reducer/github-runs.py" "$WF_SB/no-reducer/container-health.py"
    # shellcheck disable=SC2034  # read by run_waiter (dynamic scope)
    local WAITERS="$WF_SB/no-reducer"
    run_wm
    assert_exit 3 "$RC" "wait-merged without its reducer -> 3"
    run_waiter wait-container.sh web --timeout 1
    assert_exit 3 "$RC" "wait-container without its reducer -> 3"
    assert_contains "$ERR" "install is incomplete" "names the cause"
}

test_wait_merged_platform_autodetect() {
    # No --platform: forge-platform.sh reads `origin` — a GitLab host -> glab.
    local repo="$WF_SB/gl-repo"
    command mkdir -p "$repo"
    GIT_DIR="$repo/.git" command git init -q "$repo"
    GIT_DIR="$repo/.git" command git remote add origin https://gitlab.example.com/g/p.git
    new_case
    wfx "$(wm_glab_ep)" "[{\"id\":11,\"sha\":\"$WM_SHA\",\"ref\":\"main\",\"status\":\"success\",\"source\":\"push\"}]"
    GIT_DIR="$repo/.git" run_waiter wait-merged.sh --sha "$WM_SHA" --level 3 --interval 1
    assert_exit 0 "$RC" "a GitLab origin dispatches to glab without --platform"
    assert_not_contains "$(command cat "$WF_FX/calls")" "gh api" "gh is never called on a GitLab remote"

    # ... and a GitHub origin -> gh.
    GIT_DIR="$repo/.git" command git remote set-url origin https://github.com/o/r.git
    new_case
    wfx "$(wm_ep 1)" "$(wm_page 1 "$WM_OK")"
    GIT_DIR="$repo/.git" run_waiter wait-merged.sh --sha "$WM_SHA" --level 3 --interval 1
    assert_exit 0 "$RC" "a GitHub origin dispatches to gh without --platform: $ERR"
    assert_not_contains "$(command cat "$WF_FX/calls")" "glab" "glab is never called on a GitHub remote"
}

# --- tool errors: exit 3, never pending -------------------------------------------
# Each case leaves its fixtures and runs at the ceiling, so a tool error misread
# as pending comes back 9. EXPECT is 3 normally; the mutation fragment passes 9.

wm_case_gh_nonzero() {
    new_case
    wfx "$(wm_ep 1)" 1 .rc
    wfx "$(wm_ep 1)" 'gh: Server Error (HTTP 502)' .err
}
wm_case_auth_error() {
    new_case
    wfx "$(wm_ep 1)" '{"message":"Bad credentials","documentation_url":"https://docs.github.com/rest","status":"401"}'
    wfx "$(wm_ep 1)" 1 .rc
    wfx "$(wm_ep 1)" 'gh: Bad credentials (HTTP 401)' .err
}
wm_case_unparseable() {
    new_case
    wfx "$(wm_ep 1)" '<html>502 Bad Gateway</html>'
}
wm_case_missing_field() {
    new_case
    wfx "$(wm_ep 1)" '{"total_count":1,"workflow_runs":[{"id":1,"workflow_id":9,"name":"CI","head_sha":"'"$WM_SHA"'","conclusion":null}]}'
}
wm_case_page_cap() {
    new_case
    wfx "$(wm_ep 1 1)" "$(wm_page 5 "$WM_OK")"
}
wm_case_hang() {
    new_case
    wfx "$(wm_ep 1)" '' .hang
}

# wm_run_case NAME — fixtures, then the waiter (page-cap case: 1 page of 1).
wm_run_case() {
    "$1"
    case "$1" in
        wm_case_page_cap) LIBRARIAN_WAIT_GH_PAGE_SIZE=1 LIBRARIAN_WAIT_GH_MAX_PAGES=1 run_wm ;;
        wm_case_hang) PROBE=1 run_wm ;;
        *) run_wm ;;
    esac
}

# wm_assert_cases EXPECT CASE… — every case exits EXPECT; at 3 it prints no block.
wm_assert_cases() {
    local expect="$1" c
    shift
    for c in "$@"; do
        wm_run_case "$c"
        assert_exit "$expect" "$RC" "wait-merged $c -> $expect"
        [ "$expect" != 3 ] || assert_equals "" "$OUT" "wait-merged $c prints no result block"
    done
}

wait_merged_tool_error_cases() {
    wm_assert_cases "$1" wm_case_gh_nonzero wm_case_auth_error wm_case_unparseable \
        wm_case_missing_field wm_case_page_cap wm_case_hang
}

wait_merged_reducer_error_cases() {
    wm_assert_cases "$1" wm_case_unparseable wm_case_missing_field wm_case_page_cap
}

test_wait_merged_tool_errors() {
    wait_merged_tool_error_cases 3
    wm_run_case wm_case_auth_error
    assert_contains "$ERR" "Bad credentials" "gh's own auth error reaches stderr"
    wm_run_case wm_case_page_cap
    assert_contains "$ERR" "page cap hit" "the page cap is named"
    wm_run_case wm_case_hang
    assert_contains "$ERR" "no answer within 1s" "the probe bound is named"
}
