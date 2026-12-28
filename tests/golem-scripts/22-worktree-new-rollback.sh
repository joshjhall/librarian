# shellcheck shell=bash
# worktree-new.sh — undoing a setup that fails part-way (issue #1356).
#
# What a failed run leaves must never look like a ready worktree, and a retry
# must start clean.
#
# Sourced by tests/validate-golem-scripts.sh after tests/lib/golem-sandbox.sh.
# Only DEFINES test functions; the entry point dispatches them.

# new_36 <sandbox> <local-files> [VAR=value ...] — create issue 36's worktree,
# with extra environment if given; sets RUN_RC/RUN_OUT.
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
            "${@:3}" \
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

# A worktree on another branch, reached through a spelling of GOLEM_WORKTREE_DIR
# that does not match git's own listing, is refused before the undo is armed.
test_worktree_new_undo_keeps_an_existing_worktree() {
    local sb dir
    new_sandbox sb
    command git -C "$sb" worktree add -q -b other .worktrees/issue-36 HEAD
    command touch "$sb/.worktrees/issue-36/uncommitted"
    command ln -s .worktrees "$sb/linked"
    for dir in .worktrees/ ./.worktrees linked; do
        new_36 "$sb" .none GOLEM_WORKTREE_DIR="$dir"
        assert_exit 1 "$RUN_RC" "$dir: the run is refused"
        assert_contains "$RUN_OUT" "is already a checkout" "$dir: and says why"
        assert_file_exists "$sb/.worktrees/issue-36/uncommitted" "$dir: uncommitted work is kept"
        assert_equals "" "$(command git -C "$sb" branch --list feature/issue-36)" \
            "$dir: no branch is left"
    done
}

# Another run that creates the branch between the check and `git branch` keeps it.
test_worktree_new_lost_race_keeps_the_other_branch() {
    local sb real_git
    new_sandbox sb
    real_git="$(command -v git)"
    command mkdir "$sb/stub"
    # The other run's `git branch` happens first, so this run's own one fails.
    command printf '#!/bin/sh\n[ "$1 $2" != "branch --" ] || "%s" "$@"\nexec "%s" "$@"\n' \
        "$real_git" "$real_git" >"$sb/stub/git"
    command chmod +x "$sb/stub/git"
    new_36 "$sb" .none BASH_ENV= PATH="$sb/stub:$PATH"
    assert_true "[ '$RUN_RC' -ne 0 ]" "losing the race fails the run"
    assert_contains "$RUN_OUT" "already exists" "control: git branch itself refused"
    assert_contains "$(command git -C "$sb" branch --list feature/issue-36)" \
        "feature/issue-36" "the other run's branch is kept"
}

# A checkout that another run adds at the same path, after this run's own check, is
# not this run's to undo.
test_worktree_new_lost_race_keeps_the_other_worktree() {
    local sb real_git
    new_sandbox sb
    real_git="$(command -v git)"
    command mkdir "$sb/stub"
    command cat >"$sb/stub/git" <<EOS
#!/bin/sh
if [ "\$1 \$2" = "worktree add" ]; then
    "$real_git" worktree add -q -b other .worktrees/issue-36 HEAD
    touch .worktrees/issue-36/uncommitted
fi
exec "$real_git" "\$@"
EOS
    command chmod +x "$sb/stub/git"
    new_36 "$sb" .none BASH_ENV= PATH="$sb/stub:$PATH"
    assert_true "[ '$RUN_RC' -ne 0 ]" "losing the race for the path fails the run"
    assert_contains "$RUN_OUT" "leaving it alone" "and says the checkout is kept"
    assert_contains "$RUN_OUT" "would launch into it as it is" "with what a repeat would do"
    assert_file_exists "$sb/.worktrees/issue-36/uncommitted" "the other run's work is kept"
    assert_equals "" "$(command git -C "$sb" branch --list feature/issue-36)" \
        "this run's own branch is removed"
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
    assert_contains "$RUN_OUT" "would launch into the unfinished worktree" "with what a repeat would do"
    assert_file_exists "$sb/.worktrees/issue-36/.git" "control: the worktree could not be removed"
}
