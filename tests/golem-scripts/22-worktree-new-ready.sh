# shellcheck shell=bash
# worktree-new.sh — the marker that says a worktree's setup finished (issue #1356).
#
# The runbook's worktree step skips a worktree only when the marker exists, so a
# setup that did not finish must never have one. worktree-new.sh does not clean up
# after a failure: a cleanup would have to guess which worktree is its own.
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

# marker_36 <sandbox> — print the ready marker's path for issue 36's worktree.
marker_36() {
    command printf '%s/golem-ready' \
        "$(command git -C "$1/.worktrees/issue-36" rev-parse --absolute-git-dir)"
}

# assert_unfinished <sandbox> <when> — the run failed after `git worktree add`,
# left the worktree unmarked, and a retry refuses it rather than finishing it.
assert_unfinished() {
    local marker
    assert_true "[ '$RUN_RC' -ne 0 ]" "$2 fails the run"
    assert_file_exists "$1/.worktrees/issue-36/.git" "control: the worktree was added before $2"
    marker="$(marker_36 "$1")"
    assert_true "[ ! -e '$marker' ]" "$2 leaves no marker"
    new_36 "$1" .none
    assert_exit 1 "$RUN_RC" "a retry after $2 is refused"
    assert_contains "$RUN_OUT" ".worktrees/issue-36 already exists" "and names the worktree"
    assert_contains "$RUN_OUT" "no setup-finished marker" "and says it is unfinished"
    assert_no_lossy_advice "$RUN_OUT" "a retry after $2"
    assert_true "[ ! -e '$marker' ]" "and still leaves no marker"
}

# fail_36 <sandbox> <copy|hook|term|late> — run issue 36's setup and make it fail
# after `git worktree add`: a refused copy, a failing post-checkout hook, a TERM
# during the copy, or a TERM from the LAST step before the marker is written.
fail_36() {
    local sb="$1"
    case "$2" in
        copy)
            command mkdir "$sb/adir" # cp refuses a directory without -r
            new_36 "$sb" adir
            ;;
        hook)
            command mkdir -p "$sb/.git/hooks"
            command cat >"$sb/.git/hooks/post-checkout" <<'EOS'
#!/bin/sh
exit 7
EOS
            command chmod +x "$sb/.git/hooks/post-checkout"
            new_36 "$sb" .none
            ;;
        term)
            command mkdir "$sb/stub"
            command cat >"$sb/stub/cp" <<'EOS'
#!/bin/sh
kill -TERM "$PPID"
EOS
            command chmod +x "$sb/stub/cp"
            command touch "$sb/extra.env"
            new_36 "$sb" extra.env BASH_ENV= PATH="$sb/stub:$PATH"
            ;;
        late)
            command cp -r "$SCRIPTS" "$sb/scripts"
            command cat >"$sb/scripts/seed-worktree-trust.sh" <<'EOS'
#!/bin/sh
kill -TERM "$PPID"
EOS
            command chmod +x "$sb/scripts/seed-worktree-trust.sh"
            WT_NEW="$sb/scripts/worktree-new.sh" new_36 "$sb" .none
            ;;
    esac
}

test_worktree_new_marks_a_finished_setup() {
    local sb
    new_sandbox sb
    new_36 "$sb" .none
    assert_exit 0 "$RUN_RC" "the run succeeds"
    assert_file_exists "$(marker_36 "$sb")" "the marker is in the worktree's git dir"
    assert_equals "" "$(command git -C "$sb/.worktrees/issue-36" status --porcelain)" \
        "and the working tree stays clean"
}

test_worktree_new_unfinished_setup_has_no_marker() {
    local sb how
    for how in copy hook term late; do
        new_sandbox sb
        fail_36 "$sb" "$how"
        assert_unfinished "$sb" "a failed setup ($how)"
    done
}

# snapshot_repo <sandbox> — every worktree and branch, with its commit.
snapshot_repo() {
    command git -C "$1" worktree list --porcelain
    command git -C "$1" for-each-ref --format='%(refname) %(objectname)' refs/heads
}

# No path may delete a worktree or branch this run did not create. The bystander's
# path ends in `.worktrees/issue-36`, which is what an earlier version's cleanup
# deleted under a symlinked GOLEM_WORKTREE_DIR. Asserting outcomes catches a
# deletion however it is spelled; the run's own half-made worktree is kept too.
test_worktree_new_never_deletes() {
    local sb how dir other before
    for dir in plain symlinked; do
        for how in copy hook term late; do
            new_sandbox sb
            if [ "$dir" = symlinked ]; then
                command mv "$sb/.worktrees" "$sb/store"
                command ln -s "$sb/store" "$sb/.worktrees"
            fi
            other="$sb/elsewhere/.worktrees/issue-36"
            command git -C "$sb" worktree add -q "$other" -b bystander 2>/dev/null
            command git -C "$sb" branch lone
            command touch "$other/uncommitted"
            before="$(command git -C "$sb" branch --list bystander lone)"
            assert_contains "$before" "lone" "control: the other branches exist"

            fail_36 "$sb" "$how"
            assert_true "[ '$RUN_RC' -ne 0 ]" "control: $dir/$how fails"
            assert_file_exists "$other/uncommitted" "$dir/$how keeps the other worktree's files"
            assert_contains "$(snapshot_repo "$sb")" "elsewhere/.worktrees/issue-36" \
                "$dir/$how keeps the other worktree registered"
            assert_equals "$before" "$(command git -C "$sb" branch --list bystander lone)" \
                "$dir/$how keeps the other branches"
            assert_file_exists "$sb/.worktrees/issue-36/.git" "$dir/$how keeps its own worktree"
            assert_contains "$(command git -C "$sb" branch --list feature/issue-36)" \
                "feature/issue-36" "$dir/$how keeps its own branch"

            before="$(snapshot_repo "$sb")"
            new_36 "$sb" .none
            assert_exit 1 "$RUN_RC" "$dir/$how: the retry is refused"
            assert_equals "$before" "$(snapshot_repo "$sb")" "$dir/$how: the retry deletes nothing"
        done
    done
}

# git lists a worktree by its resolved path, so a symlinked GOLEM_WORKTREE_DIR used
# to miss the worktree and blame its branch instead.
test_worktree_new_names_the_worktree_through_a_symlink() {
    local sb
    new_sandbox sb
    command mv "$sb/.worktrees" "$sb/store"
    command ln -s "$sb/store" "$sb/.worktrees"
    fail_36 "$sb" copy
    assert_unfinished "$sb" "a failed setup behind a symlink"

    # The directory is gone but still registered: matched through its parent.
    command mv "$sb/store/issue-36" "$sb/moved"
    new_36 "$sb" .none
    assert_exit 1 "$RUN_RC" "a registered worktree with no directory is refused"
    assert_contains "$RUN_OUT" ".worktrees/issue-36 already exists" "and named"
}

# start_over <output> — run the start-over command a refusal printed.
start_over() {
    local line
    line="$(command grep -E 'branch -d ' <<<"$1")"
    assert_contains "$line" "git -C" "control: a start-over command was printed"
    "$REAL_BASH" -c "$line" >/dev/null 2>&1
}

# The advice is EXECUTED: an operator who runs every command printed for a worktree
# that holds work must still have that work (#1356).
test_worktree_new_advice_cannot_lose_commits() {
    local sb wt tip
    new_sandbox sb
    wt="$sb/.worktrees/issue-36"
    new_36 "$sb" .none
    command rm -f "$(marker_36 "$sb")" # as made before the marker existed
    command git -C "$wt" -c commit.gpgsign=false commit -q --allow-empty -m work
    tip="$(command git -C "$wt" rev-parse HEAD)"

    new_36 "$sb" .none
    assert_exit 1 "$RUN_RC" "an unmarked worktree is refused"
    assert_contains "$RUN_OUT" "made by an older version and may be fine" "it may be a good one"
    assert_contains "$RUN_OUT" "launch 36" "and the message says how to start it"
    assert_no_lossy_advice "$RUN_OUT" "an unmarked worktree"

    command touch "$wt/uncommitted"
    start_over "$RUN_OUT"
    assert_file_exists "$wt/uncommitted" "starting over keeps uncommitted work"
    command rm -f "$wt/uncommitted"
    start_over "$RUN_OUT"
    assert_equals "$tip" "$(command git -C "$sb" rev-parse feature/issue-36 2>/dev/null)" \
        "starting over keeps an unmerged commit on its branch"

    # Now only the branch is left.
    new_36 "$sb" .none
    assert_exit 1 "$RUN_RC" "a leftover branch is refused"
    assert_contains "$RUN_OUT" "branch feature/issue-36 already exists and may hold work" "and named"
    assert_no_lossy_advice "$RUN_OUT" "a leftover branch"
    start_over "$RUN_OUT"
    assert_equals "$tip" "$(command git -C "$sb" rev-parse feature/issue-36 2>/dev/null)" \
        "and starting over keeps its commit"

    # Checked out somewhere else: that worktree is named.
    command git -C "$sb" worktree add -q "$sb/other place" feature/issue-36 2>/dev/null
    new_36 "$sb" .none
    assert_contains "$RUN_OUT" "checked out in $sb/other place" "a branch in use names its worktree"
    assert_no_lossy_advice "$RUN_OUT" "a branch in use"
    assert_not_contains "$RUN_OUT" "launch 36" "and is not offered for launch"

    # In the main checkout there is no worktree to remove.
    command git -C "$sb" worktree remove "$sb/other place"
    command git -C "$sb" checkout -q feature/issue-36
    new_36 "$sb" .none
    assert_contains "$RUN_OUT" "checked out in $sb" "so does one in the main checkout"
    assert_not_contains "$RUN_OUT" "worktree remove" "which is never offered for removal"
}

# Commits on a detached HEAD are reachable only from the worktree, so `git worktree
# remove` would lose them without complaint.
test_worktree_new_detached_worktree_gets_no_removal_advice() {
    local sb
    new_sandbox sb
    new_36 "$sb" .none
    command git -C "$sb/.worktrees/issue-36" checkout -q --detach
    new_36 "$sb" .none
    assert_exit 1 "$RUN_RC" "a detached worktree is refused"
    assert_contains "$RUN_OUT" "log --oneline $(command git -C "$sb" rev-parse HEAD)" \
        "the check names its commit"
    assert_not_contains "$RUN_OUT" "worktree remove" "and no removal is suggested"
    assert_no_lossy_advice "$RUN_OUT" "a detached worktree"
}

# With nothing to lose, the advice does clear the way.
test_worktree_new_advice_clears_an_empty_worktree() {
    local sb
    new_sandbox sb
    fail_36 "$sb" copy
    new_36 "$sb" .none
    start_over "$RUN_OUT"
    new_36 "$sb" .none
    assert_exit 0 "$RUN_RC" "setup succeeds after starting over"
}
