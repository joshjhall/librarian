# shellcheck shell=bash
# pr-route.sh — release.sh --finish: continuing a release PR (#1386).
#
# Sourced by tests/validate-release.sh after tests/lib/release-sandbox.sh.

test_human_merge_then_finish() {
    pr_runnable || return 0
    local sb merge
    make_pr_sandbox sb pr-only
    command printf '[review]\nhuman_merge_paths = ["/VERSION"]\n' >>"$sb/librarian.toml"
    pr_git "$sb" commit -q -am policy
    pr_git "$sb" push -q origin main
    pr_auto "$sb" patch
    assert_exit 3 "$RC" "a path reserved for a human stops the release: $OUT"
    assert_contains "$OUT" "https://x/7" "it names the PR"
    assert_contains "$OUT" "--finish 1.2.4" "and how to go on"
    assert_not_contains "$(command cat "$sb.d/gh.log")" "pr merge" "the forge is not asked to merge"
    assert_equals "" "$(origin_ref "$sb" refs/tags/v1.2.4)$(pr_git "$sb" tag)" "no tag exists"

    PR_SB="$sb.d" GIT_CONFIG_GLOBAL="$sb.d/gitconfig" scrubbed_git "$sb.d/merge.sh"
    merge="$(command cat "$sb.d/pr.merge")"
    pr_release "$sb" --finish 1.2.4
    # The publish check runs, and this stub gh has no release.yml run to show it.
    assert_exit 2 "$RC" "--finish goes on to the publish check: $OUT"
    assert_contains "$OUT" "Pushed tag: v1.2.4 ($merge)" "after tagging the merge commit"
    assert_equals "$merge" "$(origin_ref "$sb" 'refs/tags/v1.2.4^{}')" "on origin"
    pr_release "$sb" --finish 1.2.4
    assert_exit 2 "$RC" "--finish again"
    assert_contains "$OUT" "Tag v1.2.4 is on origin already" "does not tag twice"
    pr_git "$sb" tag -d v1.2.4 >/dev/null
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "Tag v1.2.4 is on origin already" "nor from a clone without the tag"
}

test_forge_refuses_the_merge() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    : >"$sb.d/merge_refused"
    pr_auto "$sb" patch
    assert_exit 3 "$RC" "a merge that the forge refuses waits for a human: $OUT"
    assert_equals "" "$(origin_ref "$sb" refs/tags/v1.2.4)" "no tag"
    command rm -f "$sb.d/merge_refused"
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "Pushed tag: v1.2.4" "--finish merges an open PR itself"
    assert_equals 2 "$(command grep -c 'ci-wait.sh' "$sb.d/ci.log")" "after asking CI again"
}

test_finish_checks_what_it_tags() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    pr_release "$sb" --finish 1.2.4
    assert_exit 1 "$RC" "no release branch"
    assert_contains "$OUT" "cannot open a PR for release/v1.2.4" "a fork's PR of that name is not taken for it"
    pr_release "$sb" --finish patch
    assert_exit 1 "$RC" "a bump word"
    assert_contains "$OUT" "--finish needs the version" "is no version"
    # A merged PR whose merge commit does not hold the version.
    pr_git "$sb" rev-parse HEAD >"$sb.d/pr.merge"
    command cp "$sb.d/pr.merge" "$sb.d/pr.head"
    echo MERGED >"$sb.d/pr.state"
    pr_release "$sb" --finish 1.2.4
    assert_exit 1 "$RC" "another VERSION at the merge"
    assert_contains "$OUT" "VERSION is '1.2.3'" "is not tagged"
    assert_equals "" "$(pr_git "$sb" tag)$(pushed "$sb")" "and nothing is pushed"
}

# merged_release VAR — a sandbox whose release PR a human merged, not tagged yet.
merged_release() {
    local __mr_out="$1" d=""
    make_pr_sandbox d pr-only
    : >"$d.d/merge_refused"
    pr_auto "$d" patch
    PR_SB="$d.d" GIT_CONFIG_GLOBAL="$d.d/gitconfig" scrubbed_git "$d.d/merge.sh"
    pr_git "$d" fetch -q origin main
    command rm -f "$d.d/pushed"
    printf -v "$__mr_out" '%s' "$d"
}

test_finish_refuses_a_wrong_tag() {
    pr_runnable || return 0
    local sb merge
    merged_release sb
    merge="$(command cat "$sb.d/pr.merge")"
    pr_git "$sb" rev-parse release/v1.2.4 >"$sb.d/pr.merge"
    pr_release "$sb" --finish 1.2.4
    assert_exit 1 "$RC" "a merge commit that is not on main"
    assert_contains "$OUT" "is not on origin/main" "says so"
    command printf '%s\n' "$merge" >"$sb.d/pr.merge"
    pr_git "$sb" tag -a v1.2.4 -m other release/v1.2.4
    pr_release "$sb" --finish 1.2.4
    assert_exit 1 "$RC" "a tag on another commit"
    assert_contains "$OUT" "is not the merge commit $merge" "says so"
    assert_equals "" "$(pushed "$sb")" "neither pushes anything"
    pr_git "$sb" tag -f -a v1.2.4 -m one "$merge" >/dev/null
    pr_git "$sb" push -q origin v1.2.4
    pr_git "$sb" tag -f -a v1.2.4 -m two "$merge" >/dev/null
    pr_release "$sb" --finish 1.2.4
    assert_exit 1 "$RC" "a tag object that origin does not have"
    assert_contains "$OUT" "is not the one in this clone" "says so"
}

# A repeated --finish must still find the run of the first: "now" would be too late.
test_finish_verifies_from_the_tags_date() {
    pr_runnable || return 0
    local sb
    merged_release sb
    GIT_COMMITTER_DATE="1000000000 +0000" pr_git "$sb" tag -a v1.2.4 -m old "$(command cat "$sb.d/pr.merge")"
    command printf 'verify_ci_release() { printf "%%s\\n" "$*" >"$PR_SB/verify"; }\n' >>"$sb/bin/lib/release/pr-route.sh"
    pr_release "$sb" --finish 1.2.4
    assert_exit 0 "$RC" "a published release: $OUT"
    assert_equals "1.2.4 1000000000" "$(command cat "$sb.d/verify")" "runs since the tag's date count"
    assert_contains "$(pushed "$sb")" "refs/tags/v1.2.4" "a tag that only this clone had is pushed"
}

test_finish_asks_first() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    RC=0
    OUT="$(cd "${sb:?}" && command printf 'n' | scrubbed_git env PR_SB="$sb.d" PATH="$sb.d/bin:$PATH" ./bin/release.sh --finish 1.2.4 2>&1)" || RC=$?
    assert_exit 1 "$RC" "'n' stops --finish"
    assert_contains "$OUT" "Cancelled" "says so"
    assert_true "[ ! -e '$sb.d/gh.log' ]" "and the forge is not asked"
    merged_release sb
    OUT="$(cd "${sb:?}" && command printf 'y' | scrubbed_git env PR_SB="$sb.d" PATH="$sb.d/bin:$PATH" GIT_CONFIG_GLOBAL="$sb.d/gitconfig" \
        GIT_CONFIG_NOSYSTEM=1 RELEASE_VERIFY_TIMEOUT=1 RELEASE_VERIFY_INTERVAL=1 ./bin/release.sh --finish 1.2.4 2>&1)" || true
    assert_contains "$OUT" "Pushed tag: v1.2.4" "'y' completes the release: $OUT"
}

test_commits_missing_from_the_changelog_are_named() {
    pr_runnable || return 0
    local sb foreign
    make_pr_sandbox sb pr-only
    : >"$sb.d/merge_refused"
    pr_auto "$sb" patch
    pr_git "$sb" checkout -q main
    command printf 'x\n' >"$sb/other"
    pr_git "$sb" add other
    pr_git "$sb" commit -q -m "feat: came in between"
    pr_git "$sb" push -q origin main
    command rm -f "$sb.d/merge_refused"
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "not in its changelog" "a warning"
    assert_contains "$OUT" "feat: came in between" "names the commit"

    # The PR's head got a commit on the forge, which this clone has never seen.
    merged_release sb
    foreign="$(pr_git "$sb" -C "$sb.d/origin.git" commit-tree 'refs/heads/main^{tree}' -p refs/heads/release/v1.2.4 -m "added on the forge")"
    command printf '%s\n' "$foreign" >"$sb.d/pr.head"
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "cannot tell whether commits" "a head that cannot be read is not 'nothing missed'"
    pr_git "$sb" -C "$sb.d/origin.git" update-ref refs/pull/7/head "$foreign"
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "is on origin already" "--finish gets past the check"
    assert_not_contains "$OUT" "changelog" "a head that the forge still has is fetched"

    # GitHub's "Update branch" puts the new commits below the PR's head.
    make_pr_sandbox sb pr-only
    : >"$sb.d/forge_answers"
    : >"$sb.d/merge_refused"
    pr_auto "$sb" patch
    pr_git "$sb" checkout -q main
    command printf 'x\n' >"$sb/other"
    pr_git "$sb" add other
    pr_git "$sb" commit -q -m "feat: taken into the branch"
    pr_git "$sb" push -q origin main
    pr_git "$sb" checkout -q release/v1.2.4
    pr_git "$sb" merge -q --no-edit main
    pr_git "$sb" push -q origin release/v1.2.4
    pr_git "$sb" rev-parse HEAD >"$sb.d/pr.head"
    command rm -f "$sb.d/merge_refused"
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "Pushed tag: v1.2.4" "an updated branch is merged: $OUT"
    assert_contains "$OUT" "feat: taken into the branch" "and the commit it took in is named"
    assert_not_contains "$OUT" "Merge branch" "without the merge commit itself"

    # A rebase copies the release commit on top of them.
    make_pr_sandbox sb pr-only
    : >"$sb.d/merge_refused"
    pr_auto "$sb" patch
    pr_git "$sb" checkout -q main
    command printf 'x\n' >"$sb/other"
    pr_git "$sb" add other
    pr_git "$sb" commit -q -m "feat: rebased onto"
    pr_git "$sb" push -q origin main
    pr_git "$sb" checkout -q release/v1.2.4
    pr_git "$sb" rebase -q main
    pr_git "$sb" push -q -f origin release/v1.2.4
    pr_git "$sb" rev-parse HEAD >"$sb.d/pr.head"
    command rm -f "$sb.d/merge_refused"
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "Pushed tag: v1.2.4" "a rebased branch is merged: $OUT"
    assert_contains "$OUT" "feat: rebased onto" "and the commit below it is named"
}

test_a_closed_pr_is_replaced() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    : >"$sb.d/merge_refused"
    pr_auto "$sb" patch
    echo CLOSED >"$sb.d/pr.state"
    command rm -f "$sb.d/merge_refused" "$sb.d/gh.log"
    pr_release "$sb" --finish 1.2.4
    assert_contains "$(command cat "$sb.d/gh.log")" "pr create" "a closed PR does not count"
    assert_contains "$OUT" "Pushed tag: v1.2.4" "the new one is merged"
}

# reverted_release VAR — v1.2.4 was merged, then reverted before it was tagged.
reverted_release() {
    local __rr_out="$1" rr_sb=""
    make_pr_sandbox rr_sb pr-only
    pr_release "$rr_sb" --auto-commit --auto-push patch
    pr_git "$rr_sb" checkout -q main
    pr_git "$rr_sb" pull -q --ff-only origin main
    pr_git "$rr_sb" revert --no-edit HEAD >/dev/null
    pr_git "$rr_sb" push -q origin main
    pr_git "$rr_sb" branch -q -D release/v1.2.4
    pr_git "$rr_sb" push -q origin --delete release/v1.2.4 2>/dev/null
    command rm -f "$rr_sb.d/gh.log" "$rr_sb.d/pushed"
    printf -v "$__rr_out" '%s' "$rr_sb"
}

test_an_old_merge_is_not_the_new_release() {
    pr_runnable || return 0
    local sb old
    reverted_release sb
    old="$(command cat "$sb.d/pr.merge")"
    pr_release "$sb" --finish 1.2.4
    assert_exit 1 "$RC" "the reverted merge is not finished: $OUT"
    assert_contains "$OUT" "is at version '1.2.3' now" "says why"
    assert_equals "" "$(pushed "$sb")" "and nothing is pushed"

    pr_auto "$sb" patch
    assert_exit 0 "$RC" "the version is released again: $OUT"
    assert_contains "$(command cat "$sb.d/gh.log")" "pr create" "through a PR of its own"
    assert_not_contains "$(origin_ref "$sb" 'refs/tags/v1.2.4^{}')" "$old" "the old merge is not tagged"
    assert_equals "$(command cat "$sb.d/pr.merge")" "$(origin_ref "$sb" 'refs/tags/v1.2.4^{}')" "the new one is"

    # Merged and not reverted, then cut again; the new branch is only in this clone.
    merged_release sb
    pr_git "$sb" fetch -q origin main
    pr_git "$sb" push -q origin --delete release/v1.2.4 2>/dev/null
    pr_git "$sb" checkout -q -B release/v1.2.4 origin/main
    pr_git "$sb" commit -q --allow-empty -m "chore(release): release version 1.2.4"
    command rm -f "$sb.d/pushed"
    pr_release "$sb" --finish 1.2.4
    assert_exit 1 "$RC" "a new release that is not pushed: $OUT"
    assert_contains "$OUT" "is it pushed?" "says so"
    assert_equals "" "$(pushed "$sb")" "and the old merge is not tagged"
}

# The new branch is only on origin: this clone never had it.
test_a_new_release_on_origin_is_seen() {
    pr_runnable || return 0
    local sb old
    merged_release sb
    old="$(command cat "$sb.d/pr.merge")"
    pr_git "$sb" fetch -q origin main
    pr_git "$sb" clone -q "$sb.d/origin.git" "$sb.d/peer"
    pr_git "$sb" -C "$sb.d/peer" checkout -q -B release/v1.2.4 origin/main
    pr_git "$sb" -C "$sb.d/peer" commit -q --allow-empty -m "chore(release): release version 1.2.4"
    pr_git "$sb" -C "$sb.d/peer" push -q -f origin release/v1.2.4
    pr_git "$sb" checkout -q main
    pr_git "$sb" branch -q -D release/v1.2.4
    command rm -f "$sb.d/gh.log"
    pr_release "$sb" --finish 1.2.4
    assert_contains "$(command cat "$sb.d/gh.log")" "pr create" "it gets a PR of its own: $OUT"
    assert_not_contains "$(origin_ref "$sb" 'refs/tags/v1.2.4^{}')" "$old" "the old merge is not tagged"
}

test_finish_again_after_a_later_release() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    pr_auto "$sb" patch
    pr_git "$sb" checkout -q main
    pr_git "$sb" pull -q --ff-only origin main
    echo 1.2.5 >"$sb/VERSION"
    pr_git "$sb" commit -q -am "a later version"
    pr_git "$sb" push -q origin main
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "Tag v1.2.4 is on origin already" "a tagged release is not taken for a reverted one"
}

test_a_late_commit_keeps_its_branch() {
    pr_runnable || return 0
    local sb late
    merged_release sb
    pr_git "$sb" checkout -q release/v1.2.4
    pr_git "$sb" commit -q --allow-empty -m "after the merge"
    pr_git "$sb" push -q origin release/v1.2.4
    late="$(pr_git "$sb" rev-parse HEAD)"
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "Pushed tag: v1.2.4" "the merge is tagged"
    assert_equals "$late" "$(origin_ref "$sb" refs/heads/release/v1.2.4)" "the branch with the late commit stays"
    assert_contains "$OUT" "was not deleted on origin" "and that is said"
}

test_the_changelog_trailer_is_not_an_option() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    : >"$sb.d/forge_answers"
    : >"$sb.d/merge_refused"
    pr_auto "$sb" patch
    pr_git "$sb" commit -q --allow-empty -m "chore(release): release version 1.2.4" -m "Changelog-Base: --output=$sb.d/written"
    pr_git "$sb" push -q origin release/v1.2.4
    pr_git "$sb" rev-parse HEAD >"$sb.d/pr.head"
    command rm -f "$sb.d/merge_refused"
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "cannot tell whether commits" "a trailer that is no commit: $OUT"
    assert_equals "" "$(cd "$sb.d" && command find . -name 'written*')" "git writes no file"
}

test_an_open_pr_comes_first() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    : >"$sb.d/merge_refused"
    pr_auto "$sb" patch
    command rm -f "$sb.d/merge_refused"
    : >"$sb.d/merged_too"
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "Release PR: https://x/7" "the open PR, not the merged one: $OUT"
    assert_contains "$OUT" "Pushed tag: v1.2.4" "is the one released, and of two merged ones the later"
}

test_an_unread_pr_list_is_not_no_pr() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    : >"$sb.d/list_fails"
    pr_release "$sb" --finish 1.2.4
    assert_exit 1 "$RC" "the forge does not answer: $OUT"
    assert_contains "$OUT" "gh cannot list the PRs of release/v1.2.4" "says so"
    assert_not_contains "$(command cat "$sb.d/gh.log")" "pr create" "and opens no PR"
}
