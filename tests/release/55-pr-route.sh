# shellcheck shell=bash
# pr-route.sh — releasing through a PR (#1386): one run, start to end. --finish is in
# 56-pr-route-finish.sh, and what may merge without a human in 57-pr-route-merge-gate.sh.
#
# Sourced by tests/validate-release.sh after tests/lib/release-sandbox.sh.

test_pr_only_never_pushes_the_default_branch() {
    pr_runnable || return 0
    local sb before
    make_pr_sandbox sb pr-only
    before="$(origin_ref "$sb" refs/heads/main)"
    pr_auto "$sb" patch
    assert_exit 0 "$RC" "the release completes: $OUT"
    # The whole list: the hook logs a push of main if there is one.
    assert_equals $'refs/heads/release/v1.2.4\nrefs/tags/v1.2.4\nrefs/heads/release/v1.2.4' "$(pushed "$sb")" \
        "it pushes the release branch and the tag, then deletes the branch"
    assert_true "[ '$before' != '$(origin_ref "$sb" refs/heads/main)' ]" "main moved, by the PR's merge"
    assert_equals "$(command cat "$sb.d/pr.merge")" "$(origin_ref "$sb" 'refs/tags/v1.2.4^{}')" "the tag is on the merge commit"
    assert_equals 1.2.4 "$(pr_git "$sb" show v1.2.4:VERSION)" "which holds the new version"
    assert_equals "" "$(origin_ref "$sb" refs/heads/release/v1.2.4)" "the release branch is gone"
    assert_equals "chore(release): release version 1.2.4" "$(command cat "$sb.d/pr.title")" "the PR's title passes conform"
    assert_contains "$(command cat "$sb.d/gh.log")" "pr merge 7 --squash --match-head-commit $(command cat "$sb.d/pr.head")" "merged at the head that CI judged"
    assert_contains "$(command cat "$sb.d/ci.log")" "ci-wait.sh 7 --level 3 --expect-head $(command cat "$sb.d/pr.head")" "after waiting for CI on it"
    assert_not_contains "$OUT" "changelog" "no warning when nothing came in between"

    make_pr_sandbox sb pr-only
    pr_release "$sb" --auto-commit --auto-push patch
    assert_exit 0 "$RC" "without --auto-tag: $OUT"
    assert_contains "$OUT" "Not tagged" "it says so"
    assert_equals "refs/heads/release/v1.2.4" "$(pushed "$sb")" "and pushes no tag"
}

test_the_repos_merge_method_is_used() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    command printf '[merge]\nmethod = "merge"\n' >>"$sb/librarian.toml"
    pr_git "$sb" commit -q -am method
    pr_git "$sb" push -q origin main
    command rm -f "$sb.d/pushed"
    pr_auto "$sb" patch
    refused_untouched "$sb" "cannot merge a release PR with the repo's merge method" "a method that the forge does not confirm"
    : >"$sb.d/forge_answers"
    pr_auto "$sb" patch
    assert_exit 0 "$RC" "a method that it allows: $OUT"
    assert_contains "$(command cat "$sb.d/gh.log")" "pr merge 7 --merge --match-head-commit" "is the one used"
}

test_the_merge_method_is_checked_after_ci() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    command printf '[merge]\nmethod = "merge"\n' >>"$sb/librarian.toml"
    pr_git "$sb" commit -q -am method
    pr_git "$sb" push -q origin main
    : >"$sb.d/forge_answers"
    command echo 'command rm -f "$PR_SB/forge_answers"' >"$sb.d/on_ci.sh"
    pr_auto "$sb" patch
    assert_exit 1 "$RC" "the forge stops confirming the method while CI runs: $OUT"
    assert_contains "$OUT" "cannot merge https://x/7 with the repo's merge method" "says so"
    assert_not_contains "$(command cat "$sb.d/gh.log")" "pr merge" "and nothing is merged"
}

test_another_head_is_not_this_release() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    : >"$sb.d/foreign_head"
    pr_auto "$sb" patch
    assert_exit 1 "$RC" "a PR head that this run did not push"
    assert_contains "$OUT" "not at the release commit" "says so"
    assert_not_contains "$(command cat "$sb.d/gh.log")" "pr merge" "and is not merged"
}

test_direct_route_is_unchanged() {
    pr_runnable || return 0
    local sb policy
    for policy in "" direct either; do
        make_pr_sandbox sb "$policy"
        pr_auto "$sb" patch
        assert_exit 0 "$RC" "'$policy': the release completes: $OUT"
        assert_equals $'refs/heads/main\nrefs/tags/v1.2.4' "$(pushed "$sb")" "'$policy': main, then the tag"
        assert_true "[ ! -e '$sb.d/gh.log' ]" "'$policy': no PR"
    done
    pr_auto "$sb" --pr 1.2.5
    assert_exit 0 "$RC" "either, with --pr: $OUT"
    assert_not_contains "$(pushed "$sb" | command tail -n +3)" "refs/heads/main" "either, with --pr: main is not pushed"
}

test_pr_route_refusals_change_nothing() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb direct
    pr_auto "$sb" --pr patch
    refused_untouched "$sb" "does not allow a release through a PR" "--pr where only direct is allowed"
    make_pr_sandbox sb pr-only
    pr_release "$sb" --auto-commit --auto-tag patch
    refused_untouched "$sb" "without --auto-push" "a tag that no merge would reach"
    pr_release "$sb" --auto-push patch
    refused_untouched "$sb" "needs --auto-commit" "a push without a commit"
    # The policy is the remote's: a local edit does not lift it.
    command printf 'schema_version = 1\n[commit]\ndefault_branch = "direct"\n' >"$sb/librarian.toml"
    pr_auto "$sb" patch
    refused_untouched "$sb" "working tree is not clean" "a local edit of the policy"
    pr_git "$sb" commit -q -am loosen
    pr_auto "$sb" patch
    refused_untouched "$sb" "HEAD is not origin/main" "a local commit of it"
    pr_git "$sb" reset -q --hard origin/main
    pr_git "$sb" push -q origin main:refs/heads/release/v1.2.4
    command rm -f "$sb.d/pushed"
    pr_auto "$sb" patch
    refused_untouched "$sb" "--finish 1.2.4" "a release that is already under way"
    pr_git "$sb" push -q origin :refs/heads/release/v1.2.4
    command rm -f "$sb.d/pushed"
    pr_git "$sb" branch release/v1.2.4
    pr_auto "$sb" patch
    refused_untouched "$sb" "branch release/v1.2.4 exists already" "a local release branch"
    pr_git "$sb" branch -q -D release/v1.2.4
    # On a commit that this clone lacks, or the fetch would bring the tag along.
    pr_git "$sb" -C "$sb.d/origin.git" update-ref refs/tags/v1.2.4 "$(pr_git "$sb" -C "$sb.d/origin.git" commit-tree -m other 'main^{tree}')"
    command rm -f "$sb.d/pushed"
    pr_auto "$sb" patch
    refused_untouched "$sb" "origin already has release/v1.2.4 or the tag v1.2.4" "a tag that only origin has"
    pr_git "$sb" push -q origin :refs/tags/v1.2.4
    command rm -f "$sb.d/pushed"
    pr_git "$sb" tag v1.2.4
    pr_auto "$sb" patch
    refused_untouched "$sb" "tag v1.2.4 exists already" "a local tag"
    make_pr_sandbox sb
    command printf 'garbage\n' >"$sb/librarian.toml"
    pr_git "$sb" add -A
    pr_git "$sb" commit -q -m garbage
    pr_git "$sb" push -q origin main
    command rm -f "$sb.d/pushed"
    pr_auto "$sb" patch
    refused_untouched "$sb" "cannot tell how a release may reach main" "a policy that cannot be read"
}

refused_untouched() { # SANDBOX TEXT LABEL
    assert_exit 1 "$RC" "$3"
    assert_contains "$OUT" "$2" "$3: says why"
    assert_equals 1.2.3 "$(command cat "$1/VERSION")" "$3: VERSION is unchanged"
    assert_equals "" "$(pushed "$1")" "$3: nothing is pushed"
}

# Each of these has one reason to refuse: neither pushes, which refuses on its own.
test_an_unreadable_policy_refuses_a_tag_or_a_pr() {
    pr_runnable || return 0
    local sb args
    for args in "--auto-commit --auto-tag" --pr; do
        make_pr_sandbox sb
        command printf 'garbage\n' >"$sb/librarian.toml"
        pr_git "$sb" add -A
        pr_git "$sb" commit -q -m garbage
        pr_git "$sb" push -q origin main
        command rm -f "$sb.d/pushed"
        # shellcheck disable=SC2086 # two options
        pr_release "$sb" $args patch
        refused_untouched "$sb" "cannot tell how a release may reach main" "$args"
        assert_equals "garbage" "$(pr_git "$sb" log -1 --format=%s)" "$args: nothing is committed"
        assert_equals "" "$(pr_git "$sb" tag)$(pr_git "$sb" status --porcelain)" "$args: no tag, and a clean tree"
    done
}

test_red_ci_stops_the_release() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    command printf '1\n' >"$sb.d/ci.rc"
    pr_auto "$sb" patch
    assert_exit 1 "$RC" "red CI"
    assert_contains "$OUT" "CI did not pass" "says so"
    assert_not_contains "$(command cat "$sb.d/gh.log")" "pr merge" "nothing is merged"
    command printf '9\n' >"$sb.d/ci.rc"
    : >"$sb.d/ci.log"
    pr_release "$sb" --finish 1.2.4
    assert_exit 1 "$RC" "CI that never ends"
    assert_equals 3 "$(command grep -c . "$sb.d/ci.log")" "is waited for three times"
    command echo '[ "$(grep -c . "$PR_SB/ci.log")" -lt 2 ] || echo 0 >"$PR_SB/ci.rc"' >"$sb.d/on_ci.sh"
    : >"$sb.d/ci.log"
    pr_release "$sb" --finish 1.2.4
    assert_equals 2 "$(command grep -c . "$sb.d/ci.log")" "CI that passes in the second wait is not waited for again"
    assert_contains "$OUT" "Pushed tag: v1.2.4" "and completes the release: $OUT"
}

test_tiered_ci_gets_the_full_run() {
    pr_runnable || return 0
    local sb head red
    make_pr_sandbox sb pr-only
    command printf '[ci_tiering]\nfull_run_workflow = "ci.yml"\n' >>"$sb/librarian.toml"
    pr_git "$sb" commit -q -am tiered
    pr_git "$sb" push -q origin main
    pr_auto "$sb" patch
    assert_exit 0 "$RC" "the release completes: $OUT"
    head="$(command cat "$sb.d/pr.head")"
    assert_equals "ci-full-run.sh 7 --head $head --base origin/main
ci-wait.sh 7 --level 3 --expect-head $head" "$(command cat "$sb.d/ci.log")" "on the full run, then on every check"
    for red in ci-full-run.sh ci-wait.sh; do
        make_pr_sandbox sb pr-only
        command printf '[ci_tiering]\nfull_run_workflow = "ci.yml"\n' >>"$sb/librarian.toml"
        pr_git "$sb" commit -q -am tiered
        pr_git "$sb" push -q origin main
        command echo 1 >"$sb.d/$red.rc"
        pr_auto "$sb" patch
        assert_exit 1 "$RC" "$red fails: $OUT"
        assert_not_contains "$(command cat "$sb.d/gh.log")" "pr merge" "$red fails: nothing is merged"
    done
}

test_a_fast_forward_is_a_merge() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    command cat >"$sb.d/merge.sh" <<'STUB'
#!/usr/bin/env bash
set -e
git -C "$PR_SB/origin.git" update-ref refs/heads/main "$(cat "$PR_SB/pr.head")"
cat "$PR_SB/pr.head" >"$PR_SB/pr.merge"
echo MERGED >"$PR_SB/pr.state"
STUB
    pr_auto "$sb" patch
    assert_exit 0 "$RC" "the branch contains the merge, which is its own head: $OUT"
    assert_equals "$(command cat "$sb.d/pr.head")" "$(origin_ref "$sb" 'refs/tags/v1.2.4^{}')" "it is tagged"
}

test_unknown_tiering_stops_the_release() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    command printf '#!/usr/bin/env bash\nexit 3\n' >"$sb/plugins/workflow/scripts/ci-tiering.sh"
    pr_git "$sb" commit -q -am "tiering that cannot be read"
    pr_git "$sb" push -q origin main
    pr_auto "$sb" patch
    assert_exit 1 "$RC" "a narrowed run may be all there is: $OUT"
    assert_contains "$OUT" "narrows its CI" "says so"
    assert_true "[ ! -e '$sb.d/ci.log' ]" "no CI result is asked for"
    assert_not_contains "$(command cat "$sb.d/gh.log")" "pr merge" "and nothing is merged"
}

test_a_refused_tag_can_be_pushed_later() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    : >"$sb.d/tag_refused"
    pr_auto "$sb" patch
    assert_exit 1 "$RC" "origin refuses the tag: $OUT"
    assert_contains "$OUT" "Try again: bin/release.sh --finish 1.2.4" "says how to go on"
    assert_equals "$(command cat "$sb.d/pr.head")" "$(origin_ref "$sb" refs/heads/release/v1.2.4)" "the release branch stays"
    command rm -f "$sb.d/tag_refused"
    pr_release "$sb" --finish 1.2.4
    assert_equals "$(command cat "$sb.d/pr.merge")" "$(origin_ref "$sb" 'refs/tags/v1.2.4^{}')" "then the tag is pushed: $OUT"
}

test_a_refused_branch_can_be_pushed_later() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    : >"$sb.d/branch_refused"
    pr_auto "$sb" patch
    assert_exit 1 "$RC" "origin refuses the release branch: $OUT"
    assert_contains "$OUT" "push it, then: bin/release.sh --finish 1.2.4" "says how to go on"
    assert_not_contains "$(command cat "$sb.d/gh.log" 2>/dev/null)" "pr create" "opens no PR"
    assert_equals "" "$(pushed "$sb")" "and pushes nothing"
    command rm -f "$sb.d/branch_refused"
    pr_git "$sb" push -q origin release/v1.2.4
    pr_release "$sb" --finish 1.2.4
    assert_equals "$(command cat "$sb.d/pr.merge")" "$(origin_ref "$sb" 'refs/tags/v1.2.4^{}')" "which completes the release: $OUT"
}

test_a_pr_release_needs_gh() {
    pr_runnable || return 0
    local sb dir
    make_pr_sandbox sb pr-only
    # Every tool on PATH but gh. The first of a name wins, as it does on PATH.
    command mkdir "$sb.d/tools"
    while IFS= read -r dir; do
        [ ! -d "$dir" ] || command ln -s "$dir"/* "$sb.d/tools/" 2>/dev/null || true
    done <<<"${PATH//:/$'\n'}"
    command rm -f "$sb.d/tools/gh" "$sb.d/bin/gh"
    PATH="$sb.d/tools" pr_auto "$sb" patch
    refused_untouched "$sb" "gh is needed to release through a PR" "a host without gh"
    assert_equals "" "$(pr_git "$sb" branch --list 'release/*')" "and no branch is made"
    PATH="$sb.d/tools" pr_release "$sb" --finish 1.2.4
    refused_untouched "$sb" "gh is needed to release through a PR" "--finish without gh"
}

test_a_pr_that_is_not_listed_yet() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    : >"$sb.d/list_lags"
    pr_auto "$sb" patch
    assert_exit 1 "$RC" "the forge does not list the new PR yet: $OUT"
    assert_contains "$OUT" "gh does not list the PR it opened for release/v1.2.4 yet" "says so"
    assert_not_contains "$(command cat "$sb.d/gh.log")" "pr merge" "and merges nothing"
    command rm -f "$sb.d/list_lags"
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "Pushed tag: v1.2.4" "--finish completes it: $OUT"
}

test_an_unreachable_origin_stops_a_release() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb
    pr_git "$sb" remote set-url origin "$sb.d/absent.git"
    pr_auto "$sb" patch
    assert_exit 1 "$RC" "the route may be out of date: $OUT"
    assert_contains "$OUT" "cannot fetch origin/main" "says so"
    assert_equals 1.2.3 "$(command cat "$sb/VERSION")" "and nothing is changed"
}

test_a_failed_commit_says_how_to_go_on() {
    pr_runnable || return 0
    local sb base
    make_pr_sandbox sb pr-only
    base="$(pr_git "$sb" rev-parse HEAD)"
    command printf '#!/usr/bin/env bash\nexit 1\n' >"$sb/.git/hooks/pre-commit"
    command chmod +x "$sb/.git/hooks/pre-commit"
    pr_auto "$sb" patch
    assert_exit 1 "$RC" "a refused commit: $OUT"
    assert_contains "$OUT" "-m \"Changelog-Base: $base\"" "the commit to make"
    assert_contains "$OUT" "git checkout -f main && git branch -D release/v1.2.4" "or how to start over"
    pr_git "$sb" checkout -q -f main
    pr_git "$sb" branch -q -D release/v1.2.4
    command rm -f "$sb/.git/hooks/pre-commit"
    pr_auto "$sb" patch
    assert_exit 0 "$RC" "which works: $OUT"
}

test_an_untracked_file_is_not_clean() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    pr_git "$sb" config status.showUntrackedFiles no
    command printf 'x\n' >"$sb/notes"
    pr_auto "$sb" patch
    refused_untouched "$sb" "working tree is not clean" "an untracked file that git is told to hide"
}

test_prepare_prints_the_routes_steps() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    pr_release "$sb" patch
    assert_exit 0 "$RC" "pr-only, no --auto flags: $OUT"
    assert_contains "$OUT" "bin/release.sh --finish 1.2.4" "the PR route's steps"
    assert_contains "$OUT" "-m \"Changelog-Base: $(pr_git "$sb" rev-parse HEAD)\"" "and the trailer that --finish reads"
    assert_not_contains "$OUT" "git tag -a" "not a tag before the merge"
    make_pr_sandbox sb
    pr_release "$sb" patch
    assert_contains "$OUT" "git tag -a v1.2.4" "unset: today's steps"
    assert_equals "" "$(pushed "$sb")" "and nothing is pushed"
    make_pr_sandbox sb
    command printf 'garbage\n' >"$sb/librarian.toml"
    pr_git "$sb" commit -q -am garbage 2>/dev/null || { pr_git "$sb" add -A && pr_git "$sb" commit -q -m garbage; }
    pr_git "$sb" push -q origin main
    pr_release "$sb" patch
    assert_exit 0 "$RC" "a prepare-only run goes on without the policy: $OUT"
    assert_contains "$OUT" "Warning: cannot tell how a release may reach main" "and says so"
    make_full_sandbox sb
    command mkdir -p "$sb.d"
    : >"$sb.d/gitconfig"
    pr_release "$sb" --pr patch
    assert_exit 1 "$RC" "--pr outside git"
    assert_contains "$OUT" "--pr needs a git repository" "says why"
}
