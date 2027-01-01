# shellcheck shell=bash
# pr-route.sh — which release PRs merge without a human (#1386).
#
# Sourced by tests/validate-release.sh after tests/lib/release-sandbox.sh.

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
