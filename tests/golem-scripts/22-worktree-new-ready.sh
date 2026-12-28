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

# assert_unfinished <sandbox> <when> — the run failed after `git worktree add`,
# left the worktree unmarked, and a retry refuses it rather than finishing it.
assert_unfinished() {
    local marker="$1/.git/worktrees/issue-36/golem-ready"
    assert_true "[ '$RUN_RC' -ne 0 ]" "$2 fails the run"
    assert_file_exists "$1/.worktrees/issue-36/.git" "control: the worktree was added before $2"
    assert_true "[ ! -e '$marker' ]" "$2 leaves no marker"
    new_36 "$1" .none
    assert_exit 1 "$RUN_RC" "a retry after $2 is refused"
    assert_contains "$RUN_OUT" "worktree-rm.sh 36" "and names the way out"
    assert_true "[ ! -e '$marker' ]" "and still leaves no marker"
}

test_worktree_new_marks_a_finished_setup() {
    local sb
    new_sandbox sb
    new_36 "$sb" .none
    assert_exit 0 "$RUN_RC" "the run succeeds"
    assert_file_exists "$sb/.git/worktrees/issue-36/golem-ready" "the marker is in the worktree's git dir"
    assert_equals "" "$(command git -C "$sb/.worktrees/issue-36" status --porcelain)" \
        "and the working tree stays clean"
}

test_worktree_new_unfinished_setup_has_no_marker() {
    local sb
    new_sandbox sb
    command mkdir "$sb/adir" # cp refuses a directory without -r
    new_36 "$sb" adir
    assert_unfinished "$sb" "a failed copy"

    # `git worktree add` itself fails here, with the worktree already created.
    new_sandbox sb
    command mkdir -p "$sb/.git/hooks"
    command cat >"$sb/.git/hooks/post-checkout" <<'EOS'
#!/bin/sh
exit 7
EOS
    command chmod +x "$sb/.git/hooks/post-checkout"
    new_36 "$sb" .none
    assert_unfinished "$sb" "a failed post-checkout hook"

    # Killed part-way: the stub cp signals the script that called it.
    new_sandbox sb
    command mkdir "$sb/stub"
    command cat >"$sb/stub/cp" <<'EOS'
#!/bin/sh
kill -TERM "$PPID"
EOS
    command chmod +x "$sb/stub/cp"
    command touch "$sb/extra.env"
    new_36 "$sb" extra.env BASH_ENV= PATH="$sb/stub:$PATH"
    assert_unfinished "$sb" "a TERM during setup"
}

# No path may delete a worktree or branch this run did not create, and telling them
# apart is what went wrong (a symlinked GOLEM_WORKTREE_DIR made `worktree remove`
# pick another worktree). So the script has no deleting git command at all.
test_worktree_new_never_deletes() {
    local code
    code="$(command grep -v '^[[:space:]]*#' "$WT_NEW")"
    assert_contains "$code" "git worktree add" "control: the script's code was read"
    assert_not_contains "$code" "worktree remove" "no worktree removal"
    assert_not_contains "$code" "worktree prune" "no worktree pruning"
    assert_not_contains "$code" "branch -D" "no forced branch deletion"
    assert_not_contains "$code" "branch -d" "no branch deletion"
}
