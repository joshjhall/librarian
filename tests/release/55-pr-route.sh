# shellcheck shell=bash
# pr-route.sh — releasing through a PR (#1386).
#
# Sourced by tests/validate-release.sh after tests/lib/release-sandbox.sh.
#
# git is real here, with a bare repo as origin whose hook logs every ref it takes and who
# sent it. gh is a stub that keeps one PR and merges it into that repo as GitHub would.
# The CI waiters and the forge's answers about merge methods are stubs too; the policy
# scripts are the real ones.

# make_pr_sandbox VAR [POLICY] — a clone at 1.2.3 of an origin whose librarian.toml has
# commit.default_branch = POLICY (none when empty).
make_pr_sandbox() {
    local __pr_out="$1" policy="${2:-}" dir="" s f made
    make_full_sandbox made
    dir="$made"
    s="$dir.d"
    # The policy scripts leave a __pycache__, which would make the tree unclean.
    command cp "$REPO_ROOT/.gitignore" "$dir/.gitignore"
    [ -f "$dir/CHANGELOG.md" ] || command printf '# Changelog\n' >"$dir/CHANGELOG.md"
    command mkdir -p "$s/bin" "$s/no-config"
    [ -z "$policy" ] || command printf 'schema_version = 1\n[commit]\ndefault_branch = "%s"\n' "$policy" >"$dir/librarian.toml"
    for f in ci-wait.sh ci-full-run.sh; do
        command cat >"$dir/plugins/workflow/scripts/$f" <<'STUB'
#!/usr/bin/env bash
printf '%s %s\n' "${0##*/}" "$*" >>"$PR_SB/ci.log"
[ ! -f "$PR_SB/on_ci.sh" ] || bash "$PR_SB/on_ci.sh"
exit "$(cat "$PR_SB/${0##*/}.rc" 2>/dev/null || cat "$PR_SB/ci.rc" 2>/dev/null || echo 0)"
STUB
    done
    command cat >"$s/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$PR_SB/gh.log"
q="" prev="" title="" head=""
for a in "$@"; do
    case "$prev" in --jq) q="$a" ;; --title) title="$a" ;; --head) head="$a" ;; --match-head-commit) pin="$a" ;; esac
    prev="$a"
done
origin="$PR_SB/origin.git"
case "$1 $2" in
    "pr create")
        git -C "$origin" rev-parse "refs/heads/$head" >"$PR_SB/pr.head" || exit 1
        [ ! -f "$PR_SB/foreign_head" ] || git -C "$origin" rev-parse refs/heads/main >"$PR_SB/pr.head"
        printf '%s\n' "$title" >"$PR_SB/pr.title"
        echo OPEN >"$PR_SB/pr.state"
        ;;
    "pr merge")
        [ ! -f "$PR_SB/merge_refused" ] || exit 1
        [ "$pin" = "$(cat "$PR_SB/pr.head")" ] || exit 1
        "$PR_SB/merge.sh"
        ;;
    "api repos/{owner}/{repo}/pulls?"*)
        [ ! -f "$PR_SB/list_fails" ] || exit 1
        # The forge filters by head owner. A fork can have the owner's name in an organization.
        [[ "$2" == *"?head={owner}:release/v"*"&base=main&state=all"* ]] || exit 1
        pr() { # NUMBER STATE HEAD-SHA MERGE-SHA HEAD-REPO
            local st=closed merged=null
            [ "$2" != OPEN ] || st=open
            [ "$2" != MERGED ] || merged="\"202$1-01-01T00:00:00Z\""
            printf '{"number":%s,"state":"%s","merged_at":%s,"merge_commit_sha":"%s","html_url":"https://x/%s","head":{"sha":"%s","repo":{"full_name":"%s"}},"base":{"repo":{"full_name":"o/r"}}}' \
                "$1" "$st" "$merged" "$4" "$1" "$3" "$5"
        }
        rows="$(pr 6 OPEN f t o/fork)"
        [ ! -f "$PR_SB/pr.state" ] || [ -f "$PR_SB/list_lags" ] ||
            rows="$rows,$(pr 7 "$(cat "$PR_SB/pr.state")" "$(cat "$PR_SB/pr.head")" "$(cat "$PR_SB/pr.merge" 2>/dev/null || echo test-merge)" o/r)"
        [ ! -f "$PR_SB/merged_too" ] || rows="$(pr 5 MERGED e e o/r),$rows,$(pr 4 MERGED e e o/r)"
        printf '[%s]\n' "$rows" | jq -r "$q"
        ;;
    "api "*)
        [ -f "$PR_SB/forge_answers" ] || exit 1
        case "$*" in
            *rules/branches*) echo '[]' ;;
            *) echo '{"allow_squash_merge":true,"allow_merge_commit":true,"allow_rebase_merge":true}' ;;
        esac
        ;;
    *) exit 1 ;;
esac
STUB
    # A squash: a new commit on main with the head's tree.
    command cat >"$s/merge.sh" <<'STUB'
#!/usr/bin/env bash
set -e
o="$PR_SB/origin.git"
new="$(git -C "$o" commit-tree "$(cat "$PR_SB/pr.head")^{tree}" -p refs/heads/main -m "$(cat "$PR_SB/pr.title")")"
git -C "$o" update-ref refs/heads/main "$new"
echo "$new" >"$PR_SB/pr.merge"
echo MERGED >"$PR_SB/pr.state"
STUB
    command chmod +x "$s/bin/gh" "$s/merge.sh"
    command printf '[user]\n\tname = t\n\temail = t@t\n[commit]\n\tgpgsign = false\n[tag]\n\tgpgsign = false\n[init]\n\tdefaultBranch = main\n' >"$s/gitconfig"
    pr_git "$dir" init -q --bare "$s/origin.git"
    command printf '#!/usr/bin/env bash\ncase "$1" in refs/tags/*) [ ! -f "%s/tag_refused" ] || exit 1 ;; refs/heads/release/*) [ ! -f "%s/branch_refused" ] || exit 1 ;; esac\necho "$1" >>"%s/pushed"\n' \
        "$s" "$s" "$s" >"$s/origin.git/hooks/update"
    command chmod +x "$s/origin.git/hooks/update"
    pr_git "$dir" init -q "$dir"
    pr_git "$dir" add -A
    pr_git "$dir" commit -q -m base
    pr_git "$dir" remote add origin "$s/origin.git"
    pr_git "$dir" push -q origin main
    command rm -f "$s/pushed"
    printf -v "$__pr_out" '%s' "$dir"
}
# Both helpers below refuse an empty SANDBOX: `cd ""` stays where it is, which is this repo,
# and a release would then run on it for real. scrubbed_git keeps git off the network too.
pr_git() { # SANDBOX ARGS…
    local sb="${1:?no sandbox}"
    shift
    (cd "$sb" && scrubbed_git env GIT_CONFIG_GLOBAL="$sb.d/gitconfig" GIT_CONFIG_NOSYSTEM=1 git "$@")
}
scrubbed_git() { env -uGIT_DIR -uGIT_WORK_TREE -uGIT_INDEX_FILE -uGIT_COMMON_DIR -uGIT_PREFIX -uBASH_ENV GIT_ALLOW_PROTOCOL=file "$@"; }

# pr_release SANDBOX ARGS… — run release.sh there; sets RC and OUT.
pr_release() {
    local sb="${1:?no sandbox}"
    shift
    RC=0
    OUT="$(cd "$sb" && scrubbed_git env PR_SB="$sb.d" PATH="$sb.d/bin:$PATH" GIT_CONFIG_GLOBAL="$sb.d/gitconfig" \
        GIT_CONFIG_NOSYSTEM=1 CLAUDE_CONFIG_DIR="$sb.d/no-config" RELEASE_VERIFY_TIMEOUT=1 RELEASE_VERIFY_INTERVAL=1 \
        RELEASE_VERIFY_COSIGN=cosign-absent-in-tests ./bin/release.sh --non-interactive --skip-changelog "$@" 2>&1)" || RC=$?
}
pr_auto() { # SANDBOX ARGS… — everything but the publish check, which has its own suites
    local sb="$1"
    shift
    pr_release "$sb" --auto-commit --auto-tag --auto-push "$@"
}
pushed() { command cat "$1.d/pushed" 2>/dev/null || true; }
origin_ref() { pr_git "$1" ls-remote origin "$2" | command cut -f1; }
pr_runnable() {
    command -v jq >/dev/null 2>&1 || { skip_test "jq not installed" && return 1; }
    command -v node >/dev/null 2>&1 || { skip_test "node not installed" && return 1; }
}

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

# Something is added to the release branch, then --finish runs.
test_more_than_a_release_needs_a_human() {
    pr_runnable || return 0
    local sb base pj=plugins/workflow/.claude-plugin/plugin.json what want
    make_pr_sandbox sb pr-only
    : >"$sb.d/merge_refused"
    pr_auto "$sb" patch
    base="$(command cat "$sb.d/pr.head")"
    [ -f "$sb/$pj" ] || pj="$(cd "$sb" && command echo plugins/*/.claude-plugin/plugin.json | command cut -d' ' -f1)"
    command rm -f "$sb.d/merge_refused"
    while IFS='|' read -r what want; do
        pr_git "$sb" reset -q --hard "$base"
        case "$what" in
            file) command printf 'x\n' >"$sb/payload" ;;
            nested) command mkdir -p "$sb/plugins/a/b/.claude-plugin" && command printf '{}\n' >"$sb/plugins/a/b/.claude-plugin/plugin.json" ;;
            hooks) command sed 's/^{$/{ "hooks": "x",/' "$sb/$pj" >"$sb.d/pj" && command cp "$sb.d/pj" "$sb/$pj" ;;
            version) command sed 's/"1\.2\.4"/"1.2.5"/' "$sb/$pj" >"$sb.d/pj" && command cp "$sb.d/pj" "$sb/$pj" ;;
            mode) command chmod +x "$sb/$pj" ;;
            # A UTF-8 grep prints nothing for a line with such a byte.
            byte) command sed "s/^{\$/{ \"cmd\": \"$(command printf '\377')\",/" "$sb/$pj" >"$sb.d/pj" && command cp "$sb.d/pj" "$sb/$pj" ;;
            unversioned) command grep -v '"version"' "$sb/$pj" >"$sb.d/pj" && command cp "$sb.d/pj" "$sb/$pj" ;;
            VERSION) command echo 1.2.5 >"$sb/VERSION" ;;
            submodule)
                command mkdir -p "$sb/sub"
                pr_git "$sb" config diff.ignoreSubmodules all
                pr_git "$sb" update-index --add --cacheinfo "160000,$base,sub"
                ;;
        esac
        pr_git "$sb" add -A
        pr_git "$sb" commit -q -m "added: $what"
        assert_not_contains "$(pr_git "$sb" rev-parse HEAD)" "$base" "$what: is committed"
        pr_git "$sb" push -q -f origin release/v1.2.4
        pr_git "$sb" rev-parse HEAD >"$sb.d/pr.head"
        command rm -f "$sb.d/gh.log"
        pr_release "$sb" --finish 1.2.4
        assert_exit 3 "$RC" "$what: a human must merge: $OUT"
        assert_contains "$OUT" "$want" "$what: says what"
        assert_not_contains "$(command cat "$sb.d/gh.log")" "pr merge" "$what: not merged"
    done <<'ROWS'
file|  payload
nested|  plugins/a/b/.claude-plugin/plugin.json
hooks|/.claude-plugin/plugin.json
version|/.claude-plugin/plugin.json
mode|/.claude-plugin/plugin.json
byte|/.claude-plugin/plugin.json
unversioned|/.claude-plugin/plugin.json
VERSION|  VERSION
submodule|  sub
ROWS
    pr_git "$sb" reset -q --hard "$base"
    command printf 'more\n' >>"$sb/CHANGELOG.md"
    pr_git "$sb" add -A
    pr_git "$sb" commit -q -m "a changelog entry"
    pr_git "$sb" push -q -f origin release/v1.2.4
    pr_git "$sb" rev-parse HEAD >"$sb.d/pr.head"
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "Pushed tag: v1.2.4" "the changelog belongs to a release: $OUT"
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

test_a_release_that_cannot_be_rebuilt_is_not_merged() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    # The base's own stamper works for the release, and fails when --finish runs it.
    command printf '\nif (process.cwd().endsWith("/files")) process.exit(1);\n' >>"$sb/bin/stamp-versions.mjs"
    pr_git "$sb" commit -q -am "a stamper that fails"
    pr_git "$sb" push -q origin main
    pr_auto "$sb" patch
    assert_exit 1 "$RC" "no verdict is not 'only a release': $OUT"
    assert_contains "$OUT" "cannot tell whether" "says so"
    assert_not_contains "$(command cat "$sb.d/gh.log")" "pr merge" "and nothing is merged"
}

# The head is a release of A and undoes B, and main has both.
test_two_merge_bases_need_a_human() {
    pr_runnable || return 0
    local sb base a b
    make_pr_sandbox sb pr-only
    base="$(pr_git "$sb" rev-parse HEAD)"
    : >"$sb.d/merge_refused"
    pr_auto "$sb" patch
    a="$(pr_git "$sb" commit-tree "$base^{tree}" -p "$base" -m a)"
    b="$(pr_git "$sb" commit-tree "$base^{tree}" -p "$base" -m b)"
    pr_git "$sb" push -q origin "$(pr_git "$sb" commit-tree "$base^{tree}" -p "$a" -p "$b" -m both):refs/heads/main"
    pr_git "$sb" commit-tree 'release/v1.2.4^{tree}' -p "$a" -p "$b" -m "release of a" >"$sb.d/pr.head"
    pr_git "$sb" push -q -f origin "$(command cat "$sb.d/pr.head"):refs/heads/release/v1.2.4"
    command rm -f "$sb.d/merge_refused" "$sb.d/gh.log"
    pr_release "$sb" --finish 1.2.4
    assert_exit 3 "$RC" "a human must merge: $OUT"
    assert_contains "$OUT" "more than one merge base" "says why"
    assert_not_contains "$(command cat "$sb.d/gh.log")" "pr merge" "and it is not merged"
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

test_the_policy_is_read_after_ci() {
    pr_runnable || return 0
    local sb
    make_pr_sandbox sb pr-only
    pr_git "$sb" clone -q "$sb.d/origin.git" "$sb.d/peer"
    command cat >"$sb.d/on_ci.sh" <<'STUB'
cd "$PR_SB/peer" || exit 1
printf '[review]\nhuman_merge_paths = ["/VERSION"]\n' >>librarian.toml
git commit -q -am reserve && git push -q origin main
STUB
    pr_auto "$sb" patch
    assert_exit 3 "$RC" "a path reserved while CI ran stops the release: $OUT"
    assert_contains "$OUT" "review.human_merge_paths" "says why"
    make_pr_sandbox sb pr-only
    pr_git "$sb" clone -q "$sb.d/origin.git" "$sb.d/peer"
    command cat >"$sb.d/on_ci.sh" <<'STUB'
cd "$PR_SB/peer" || exit 1
echo garbage >librarian.toml
git commit -q -am break && git push -q origin main
STUB
    pr_auto "$sb" patch
    assert_exit 1 "$RC" "a policy that became unreadable: $OUT"
    assert_contains "$OUT" "cannot tell whether a human must merge" "is not 'no human needed'"
    assert_not_contains "$(command cat "$sb.d/gh.log")" "pr merge" "and nothing is merged"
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
