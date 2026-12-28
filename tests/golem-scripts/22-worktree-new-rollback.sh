# shellcheck shell=bash
# worktree-new.sh — undoing a setup that fails part-way (issue #1356).
#
# What a failed run leaves must never look like a ready worktree, and a retry
# must start clean.
#
# Sourced by tests/validate-golem-scripts.sh after tests/lib/golem-sandbox.sh.
# Only DEFINES test functions; the entry point dispatches them.

# new_36 <sandbox> <local-files> — create issue 36's worktree; sets RUN_RC/RUN_OUT.
new_36() {
    local sb="$1"
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            HOME="$sb" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_BASE_REF=HEAD \
            GOLEM_WORKTREE_LOCAL_FILES="$2" \
            GOLEM_CARGO_CACHE_DIR="$sb/no-cargo-cache" \
            GOLEM_UV_CACHE_DIR="$sb/no-uv-cache" \
            "$REAL_BASH" "$WT_NEW" 36 2>&1)" || RUN_RC=$?
}

# plant_post_checkout <sandbox> <body> — install a post-checkout hook.
plant_post_checkout() {
    command mkdir -p "$1/.git/hooks"
    command printf '#!/bin/sh\n%s\n' "$2" >"$1/.git/hooks/post-checkout"
    command chmod +x "$1/.git/hooks/post-checkout"
}

# assert_nothing_left <sandbox> <when>
assert_nothing_left() {
    assert_true "[ ! -e '$1/.worktrees/issue-36' ]" "no worktree is left after $2"
    assert_equals "" "$(command git -C "$1" branch --list feature/issue-36)" \
        "no branch is left after $2"
}

test_worktree_new_undoes_a_failed_setup() {
    local sb
    new_sandbox sb
    command mkdir "$sb/adir" # cp refuses a directory without -r
    new_36 "$sb" adir
    assert_true "[ '$RUN_RC' -ne 0 ]" "a local file that cannot be copied fails the run"
    assert_contains "$RUN_OUT" "setup of .worktrees/issue-36 failed" "and says so"
    assert_nothing_left "$sb" "a failed copy"

    # `git worktree add` itself fails here, with the worktree already created.
    plant_post_checkout "$sb" 'exit 7'
    new_36 "$sb" .none
    assert_true "[ '$RUN_RC' -ne 0 ]" "a failing post-checkout hook fails the run"
    assert_nothing_left "$sb" "a failed hook"

    command rm -f "$sb/.git/hooks/post-checkout"
    new_36 "$sb" .none
    assert_exit 0 "$RUN_RC" "a retry succeeds"
    assert_file_exists "$sb/.worktrees/issue-36/.git" "and keeps its worktree"
}

# A leftover directory is not this run's to delete.
test_worktree_new_undo_keeps_a_foreign_directory() {
    local sb
    new_sandbox sb
    command mkdir -p "$sb/.worktrees/issue-36"
    command touch "$sb/.worktrees/issue-36/leftover"
    new_36 "$sb" .none
    assert_true "[ '$RUN_RC' -ne 0 ]" "a non-empty plain directory fails the run"
    assert_file_exists "$sb/.worktrees/issue-36/leftover" "its contents are kept"
    assert_equals "" "$(command git -C "$sb" branch --list feature/issue-36)" "no branch is left"
    assert_not_contains "$RUN_OUT" "could not undo" "and nothing is reported as stuck"
}

# An undo that cannot finish says so and keeps the setup step's exit code.
test_worktree_new_reports_an_unfinished_undo() {
    local sb
    new_sandbox sb
    # A single --force refuses a locked worktree.
    plant_post_checkout "$sb" 'git worktree lock "$PWD"; exit 7'
    new_36 "$sb" .none
    assert_exit 7 "$RUN_RC" "the exit code is the failed step's"
    assert_contains "$RUN_OUT" "run worktree-rm.sh 36 before retrying" "the leftover is reported"
    assert_file_exists "$sb/.worktrees/issue-36/.git" "control: the worktree could not be removed"
}
