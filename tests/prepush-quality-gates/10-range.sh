# shellcheck shell=bash
# pre-push wrapper: how the pushed range becomes the changed-path list, including
# rewritten pushes (#1318). A range it cannot decide runs the full suite.
#
# Sourced, not executed: dispatched by tests/validate-prepush-quality-gates.sh,
# which sources tests/lib/prepush-quality-gates-sandbox.sh first.

test_existing_branch_diffs_remote_to_local() {
    local out
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
")"
    assert_contains "$out" "ARGS: --parallel --changed-files" "the narrowed parallel run is requested"
    assert_contains "$out" "LIST:
tests/y.sh" "only the commit the remote lacks is in the list"
    assert_not_contains "$out" "plugins/x.sh" "a path the remote already has is NOT in the list"
}

test_new_branch_diffs_from_the_merge_base() {
    local out
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $ZERO40
")"
    assert_contains "$out" "LIST:
plugins/x.sh
tests/y.sh" "a new branch lists every path since its merge-base with origin/main"
    assert_not_contains "$out" "b.txt" "main's own later commit (past the merge-base) is not listed"
}

# The base lets a split suite read its own entry point's diff (#1875).
test_range_base_reaches_the_runner() {
    local out
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
")"
    assert_contains "$out" " --changed-base $C3" "a fast-forward push passes the remote sha"
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $ZERO40
")"
    assert_contains "$out" " --changed-base $C1" "a new branch passes its merge-base"
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
refs/heads/other $C4 refs/heads/other $C3
")"
    assert_contains "$out" " --changed-base $C3" "two refs with one base pass it"
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
refs/heads/other $C3 refs/heads/other $C1
refs/heads/third $C4 refs/heads/third $C3
")"
    assert_contains "$out" "--changed-files" "refs with different bases still narrow"
    assert_not_contains "$out" "--changed-base" "but pass no base"
}

test_empty_stdin_runs_full() {
    assert_full_run "$(wrap "")" "no ref lines on stdin" "empty stdin"
}

test_garbage_stdin_runs_full() {
    # Fewer than four fields: not a ref line git could have written.
    assert_full_run "$(wrap "garbage
")" "malformed ref line" "garbage stdin"
}

test_unknown_local_sha_runs_full() {
    assert_full_run "$(wrap "refs/heads/feature deadbeefdeadbeefdeadbeefdeadbeefdeadbeef refs/heads/feature $C3
")" "local sha deadbeef" "unknown local sha"
}

test_unknown_remote_sha_runs_full() {
    # A force-push over a remote tip this clone never fetched.
    assert_full_run "$(wrap "refs/heads/feature $C4 refs/heads/feature deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
")" "remote sha deadbeef" "unknown remote sha"
}

test_new_ref_without_base_runs_full() {
    local out
    g update-ref -d refs/remotes/origin/main
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $ZERO40
")"
    g update-ref refs/remotes/origin/main "$C2"
    assert_full_run "$out" "new ref refs/heads/feature has no resolvable base" "new ref, no origin/main"
}

test_base_ref_override_is_honoured() {
    local out
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $ZERO40
" PREPUSH_BASE_REF="$C3")"
    assert_contains "$out" "LIST:
tests/y.sh" "PREPUSH_BASE_REF picks the merge-base"
}

test_multi_ref_push_unions_and_skips_deletes() {
    # Two refs in one push: a real push and a delete. The list is the union of
    # the real refs' ranges; the delete contributes nothing and does not make
    # the push "pure delete".
    local out
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
(delete) $ZERO40 refs/heads/gone $C2
refs/heads/other $C3 refs/heads/other $C1
")"
    assert_contains "$out" "LIST:
plugins/x.sh
tests/y.sh" "two real refs yield the union of their ranges, sorted"
    assert_not_contains "$out" "skipped" "a delete mixed with a push is not a pure delete"
    assert_not_contains "$out" "b.txt" "the delete ref contributes no paths"
}

test_rename_lists_both_paths() {
    # A renamed file must list its OLD path as well: a gate naming the old
    # path is exactly the one the rename can break.
    local out c5
    g checkout -q -b renamed "$C4"
    g mv tests/y.sh tests/z.sh
    g commit -qm c5
    c5="$(g rev-parse HEAD)"
    g checkout -q feature
    out="$(wrap "refs/heads/renamed $c5 refs/heads/renamed $C4
")"
    assert_contains "$out" "LIST:
tests/y.sh
tests/z.sh" "a rename lists both the old and the new path"
}

test_deleted_file_is_listed() {
    # A deleted FILE (not a deleted ref — that is test_pure_delete_runs_nothing,
    # #1054) must reach the list: narrow_init then maps it or, if no stage
    # names it, falls back to the full suite (validate-prepush-narrowing.sh).
    local out c6
    g checkout -q -b deleted "$C4"
    g rm -q plugins/x.sh
    g commit -qm c6
    c6="$(g rev-parse HEAD)"
    g checkout -q feature
    out="$(wrap "refs/heads/deleted $c6 refs/heads/deleted $C4
")"
    assert_contains "$out" "--changed-files" "a delete-only push still hands the runner a list"
    assert_contains "$out" "LIST:
plugins/x.sh" "the deleted file's path is listed"
}

# rebase_fixture — main gains a commit touching tests/lib/ (shared plumbing that
# forces the FULL suite), origin/main moves to it, and feature is rebased onto
# it. Sets C_MAIN and C4R (the rebased feature tip). Rebuilt from C2 on every
# call so each test gets a fresh, identical shape. Restore with
# `g update-ref refs/remotes/origin/main "$C2"` when done.
rebase_fixture() {
    g checkout -q -B main "$C2"
    command mkdir -p "$R/tests/lib"
    echo m >"$R/tests/lib/m.sh"
    g add -A && g commit -qm c_main
    C_MAIN="$(g rev-parse HEAD)"
    g update-ref refs/remotes/origin/main "$C_MAIN"
    g checkout -q -B rebased "$C_MAIN"
    g cherry-pick "$C3" "$C4" >/dev/null
    C4R="$(g rev-parse HEAD)"
    g checkout -q feature
}

test_rebased_force_push_diffs_from_merge_base() {
    # #1318: rebase onto main, then force-push. The remote sha (C4) is the OLD
    # tip on the old base; diffing C4..C4R would pull in main's c2 and c_main,
    # and c_main's tests/lib/ path would force the full suite for work that is
    # not on this branch. The list must be the branch's own paths only.
    local out main_tip
    rebase_fixture
    main_tip="$(g rev-parse refs/remotes/origin/main)"
    out="$(wrap "refs/heads/feature $C4R refs/heads/feature $C4
")"
    g update-ref refs/remotes/origin/main "$C2"
    assert_contains "$out" "ARGS: --parallel --changed-files" "a rebased force-push is narrowed, not run full"
    assert_contains "$out" " --changed-base $main_tip" "and its range base is the new merge-base, not the old tip (#1875)"
    assert_contains "$out" "LIST:
plugins/x.sh
tests/y.sh" "the list is the branch's own paths since the new merge-base"
    assert_not_contains "$out" "tests/lib/m.sh" "main's commit landed during the rebase is NOT listed"
    assert_not_contains "$out" "b.txt" "main's earlier commit is NOT listed"
}

test_rebase_past_a_stale_origin_main_only_widens() {
    # The rebase used a newer main than this clone's origin/main (still C2):
    # the merge-base is older, so the list carries main's c_main too. Wider is
    # the safe direction; the branch's own paths must still all be there.
    local out
    rebase_fixture
    g update-ref refs/remotes/origin/main "$C2"
    out="$(wrap "refs/heads/feature $C4R refs/heads/feature $C4
")"
    assert_contains "$out" "LIST:
plugins/x.sh
tests/lib/m.sh
tests/y.sh" "a stale origin/main widens the list to include main's newer commit"
    assert_not_contains "$out" "b.txt" "commits at or below the stale base are still excluded"
}

test_rewritten_push_replaces_not_unions() {
    # The rewritten tip C3' drops c4, so tests/y.sh — changed by the OLD tip C4
    # — no longer differs from base. The merge-base REPLACES the old tip as the
    # range start; a union with C4..C3' would list y.sh again.
    local out c3r
    rebase_fixture
    c3r="$(g rev-parse "$C4R^")"
    out="$(wrap "refs/heads/feature $c3r refs/heads/feature $C4
")"
    g update-ref refs/remotes/origin/main "$C2"
    assert_contains "$out" "LIST:
plugins/x.sh" "the rewritten tip's own path is listed"
    assert_not_contains "$out" "tests/y.sh" "a path only the old tip changed is NOT listed"
}

test_rewound_branch_runs_full() {
    # The new tip is already in origin/main, so the range is empty, but the
    # remote's files do change.
    assert_full_run "$(wrap "refs/heads/feature $C1 refs/heads/feature $C4
")" "non-fast-forward push of refs/heads/feature adds nothing to its base" "a branch rewound into its base"
}

test_non_ancestor_without_base_runs_full() {
    local out
    rebase_fixture
    g update-ref -d refs/remotes/origin/main
    out="$(wrap "refs/heads/feature $C4R refs/heads/feature $C4
")"
    g update-ref refs/remotes/origin/main "$C2"
    assert_full_run "$out" "non-fast-forward push of refs/heads/feature has no resolvable base" \
        "non-ancestor remote sha, no base ref"
}

test_non_ancestor_honours_base_ref() {
    # The rewritten-push base comes from the same chain as a new ref's, so
    # PREPUSH_BASE_REF wins over origin/main: basing on C3' leaves only y.sh.
    local out c3r
    rebase_fixture
    c3r="$(g rev-parse "$C4R^")"
    out="$(wrap "refs/heads/feature $C4R refs/heads/feature $C4
" PREPUSH_BASE_REF="$c3r")"
    g update-ref refs/remotes/origin/main "$C2"
    assert_contains "$out" "LIST:
tests/y.sh" "PREPUSH_BASE_REF picks the rewritten push's merge-base"
    assert_not_contains "$out" "plugins/x.sh" "paths below the override base are not listed"
}
