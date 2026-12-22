# shellcheck shell=bash
# worktree-rm.sh's REAPED feed line — golem helper-script tests.
#
# Covers the terminal `reaped` line teardown emits (#446), the (repo, golem) key
# it carries (#1527), and the fallback when no repo key resolves (#1540).
#
# Sourced by tests/validate-golem-scripts.sh, which defines the path consts
# (LAUNCH / WT_NEW / STATUS / ...) and sources tests/lib/golem-sandbox.sh for the
# shared sandbox plumbing (new_sandbox / run_in / ...) BEFORE this file. This
# fragment therefore only DEFINES test functions; the entry point dispatches them
# from its explicit ordered run_test list.

# Teardown emits a terminal `reaped` feed line (#446, Bug #2). worktree-rm.sh pipes
# a REAPED:-prefixed Notification to golem-notify.sh after a successful teardown so
# the torn-down golem's stale `gate` line is superseded and it does not ghost on
# golem-status.sh's BLOCKED list. Two things are pinned: the line lands in the feed
# with event=reaped, AND it carries the correct `golem-N` id (not `golem-?`) — the
# script runs in the MAIN checkout, so worktree-rm.sh must force GOLEM_ID or the
# hook's basename fallback would stamp `golem-?` and never correlate.
test_worktree_rm_emits_reaped_feed_line() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed-line assertion needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    run_in "$sb" "$WT_NEW" 51
    assert_exit 0 "$RUN_RC" "worktree-new seeds the worktree to reap"
    run_in "$sb" "$WT_RM" 51
    assert_exit 0 "$RUN_RC" "worktree-rm succeeds"

    local feed
    feed="$sb/.worktrees/.status/feed.jsonl"
    assert_file_exists "$feed" "worktree-rm wrote a feed line on teardown"
    # The most-recent line for golem-51 must be a reaped event with the right id.
    local reaped
    reaped="$(command grep '"golem":"golem-51"' "$feed" 2>/dev/null | command tail -n1)"
    assert_not_empty "$reaped" "a feed line for golem-51 was written"
    local ev
    ev="$(command printf '%s' "$reaped" | jq -r '.event' 2>/dev/null)"
    assert_equals "reaped" "$ev" "the teardown line classifies as event=reaped (#446)"
    # No golem-? ghost id: the forced GOLEM_ID must have resolved to golem-51.
    assert_not_contains "$reaped" "golem-?" "the reaped line carries golem-51, not the golem-? sentinel"
}

# The reaped line carries config.sh golem_repo_id, the key golem-launch.sh
# stamped on the golem's own gate: readers key BLOCKED by (repo, golem) (#1527),
# so a reaped line under any other key would not supersede the gate. The run
# inherits a STALE GOLEM_REPO, which the hook alone would have stamped.
test_worktree_rm_reaped_carries_launch_repo_key() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed-line assertion needs jq)"
        return 0
    fi
    local sb want reaped
    new_sandbox sb
    want="$(cd "$sb" && /usr/bin/env "${GIT_SCRUB[@]/#/-u}" "$REAL_BASH" -c \
        '. "$1" && golem_repo_id' _ "${WT_RM%/*}/config.sh")"
    assert_not_empty "$want" "golem_repo_id resolves in the sandbox (vacuity guard)"
    run_in "$sb" "$WT_NEW" 52
    assert_exit 0 "$RUN_RC" "worktree-new seeds the worktree to reap"
    GOLEM_REPO=stale-key-1 run_in "$sb" "$WT_RM" 52
    assert_exit 0 "$RUN_RC" "worktree-rm succeeds"
    reaped="$(command grep '"golem":"golem-52"' "$sb/.worktrees/.status/feed.jsonl" 2>/dev/null | command tail -n1)"
    assert_equals "$want" "$(command printf '%s' "$reaped" | jq -r '.repo' 2>/dev/null)" \
        "the reaped line's repo is golem_repo_id, not the inherited GOLEM_REPO"
}

# When golem_repo_id cannot name the repo, teardown still pipes the REAPED line
# and lets the hook derive `repo` (#1540); a lost line would leave the golem as a
# BLOCKED ghost (#446). Runs a scripts/hooks copy whose config.sh overrides
# golem_repo_id, driving both arms of the guard: a non-zero return, and a zero
# return that prints nothing.
test_worktree_rm_unresolvable_repo_key_still_reaps() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed-line assertion needs jq)"
        return 0
    fi
    local body sb tree line
    for body in 'return 1' 'return 0'; do
        new_sandbox sb
        tree="$(command mktemp -d "$WORKDIR/rm-tree.XXXXXX")"
        command cp -R "$SCRIPTS" "$tree/scripts"
        command cp -R "$SCRIPTS/../hooks" "$tree/hooks"
        command printf '\ngolem_repo_id() { : >"%s/overridden"; %s; }\n' \
            "$tree" "$body" >>"$tree/scripts/config.sh"
        run_in "$sb" "$WT_NEW" 53
        assert_exit 0 "$RUN_RC" "[$body] worktree-new seeds the worktree to reap"
        # Emptied: a golem session exports GOLEM_REPO, which the hook would stamp
        # instead of deriving the key.
        GOLEM_REPO='' run_in "$sb" "$tree/scripts/worktree-rm.sh" 53
        assert_exit 0 "$RUN_RC" "[$body] worktree-rm succeeds with no repo key"
        assert_file_exists "$tree/overridden" "[$body] the golem_repo_id override ran (vacuity guard)"
        line="$(command grep '"event":"reaped"' "$sb/.worktrees/.status/feed.jsonl" 2>/dev/null || true)"
        assert_equals "golem-53" "$(command printf '%s' "$line" | jq -r '.golem' 2>/dev/null || true)" \
            "[$body] exactly one REAPED line for golem-53 is still written"
        assert_contains "$(command printf '%s' "$line" | jq -r '.repo' 2>/dev/null || true)" \
            "${sb##*/sandbox.}-" "[$body] the hook derives repo from the checkout"
    done
}
