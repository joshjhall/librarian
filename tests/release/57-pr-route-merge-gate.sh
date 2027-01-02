# shellcheck shell=bash
# pr-route.sh — which release PRs merge without a human (#1386, #1924, #1927).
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

# waiting_release VAR [METHOD] — a sandbox whose release PR is open, with its branch checked
# out. merge.method is METHOD, if given.
waiting_release() {
    local __wr_out="$1" wr_sb=""
    make_pr_sandbox wr_sb pr-only
    if [ -n "${2:-}" ]; then
        command printf '[merge]\nmethod = "%s"\n' "$2" >>"$wr_sb/librarian.toml"
        pr_git "$wr_sb" commit -q -am method
        pr_git "$wr_sb" push -q origin main
        : >"$wr_sb.d/forge_answers"
    fi
    : >"$wr_sb.d/merge_refused"
    pr_auto "$wr_sb" patch
    command rm -f "$wr_sb.d/merge_refused" "$wr_sb.d/gh.log"
    printf -v "$__wr_out" '%s' "$wr_sb"
}
push_head() { # SANDBOX — HEAD becomes the PR's head, on origin and in the stub forge
    pr_git "$1" push -q -f origin HEAD:refs/heads/release/v1.2.4
    pr_git "$1" rev-parse HEAD >"$1.d/pr.head"
}
waits_for_a_human() { # SANDBOX TEXT LABEL
    assert_exit 3 "$RC" "$3: a human must merge: $OUT"
    assert_contains "$OUT" "$2" "$3: says why"
    assert_contains "$OUT" "--finish 1.2.4" "$3: and how to go on"
    assert_not_contains "$(command cat "$1.d/gh.log")" "pr merge" "$3: is not merged"
}

test_a_changelog_edit_is_shown_to_a_human() {
    pr_runnable || return 0
    local sb
    waiting_release sb
    # Neither an attribute nor a diff driver may hide the text.
    command printf 'CHANGELOG.md -diff\n' >"$sb/.git/info/attributes"
    pr_git "$sb" config diff.external true
    command printf 'planted \033[1Aentry\nlow \001x bel \007x bs \010x vt \013x cr \015x us \037x del \177x tab\tx\nc1 \302\2332Jx rtl \342\200\256x iso \342\201\246x tag \363\240\200\201x soft \302\255x alm \330\234x zero \342\200\213x bom \357\273\277x vs \357\270\217x vs17 \363\240\204\200x mvs \341\240\213x cgj \315\217x nbsp \302\240x thin \342\200\211x braille \342\240\200x dash \342\200\224 \303\251 \303\227 \342\206\222 \342\226\260\n' >>"$sb/CHANGELOG.md"
    pr_git "$sb" commit -q -am "a changelog entry"
    push_head "$sb"
    pr_release "$sb" --finish 1.2.4
    waits_for_a_human "$sb" "+planted ?[1Aentry" "an edit in a second commit"
    assert_contains "$OUT" "$(command printf '+low ?x bel ?x bs ?x vt ?x cr ?x us ?x del ?x tab\tx')" "every control byte but the tab shows as ?"
    assert_contains "$OUT" "$(command printf '+c1 ?2Jx rtl ?x iso ?x tag ?x soft ?x alm ?x zero ?x bom ?x vs ?x vs17 ?x mvs ?x cgj ?x nbsp ?x thin ?x braille ?x dash \342\200\224 \303\251 \303\227 \342\206\222 \342\226\260')" "what is not known to be visible shows as ?, and text stays"
    assert_contains "$OUT" "changed since $(pr_git "$sb" rev-parse HEAD~1)" "it names the release commit"
    assert_contains "$OUT" "  $(pr_git "$sb" rev-parse HEAD) a changelog entry" "and the commit besides it"
    # Nor may a text converter, which the attribute above rules out, or colour codes.
    command printf 'CHANGELOG.md diff=hide\n' >"$sb/.git/info/attributes"
    pr_git "$sb" config diff.hide.textconv true
    pr_git "$sb" config color.ui always
    pr_release "$sb" --finish 1.2.4
    waits_for_a_human "$sb" "+planted ?[1Aentry" "a converter and colours are configured"

    waiting_release sb
    pr_git "$sb" rm -q CHANGELOG.md
    pr_git "$sb" commit -q -m "no changelog"
    push_head "$sb"
    pr_release "$sb" --finish 1.2.4
    waits_for_a_human "$sb" "  CHANGELOG.md" "a deleted changelog"

    waiting_release sb
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "Pushed tag: v1.2.4" "an unchanged changelog needs no human: $OUT"

    # As in another clone.
    waiting_release sb
    pr_git "$sb" checkout -q main
    pr_git "$sb" branch -q -D release/v1.2.4
    pr_release "$sb" --finish 1.2.4
    assert_contains "$OUT" "Pushed tag: v1.2.4" "nor does one in a clone without the release branch: $OUT"
}

test_an_amended_changelog_is_shown_to_a_human() {
    pr_runnable || return 0
    local sb
    waiting_release sb
    pr_git "$sb" checkout -q --detach
    command printf 'planted\n' >>"$sb/CHANGELOG.md"
    pr_git "$sb" commit -q -a --amend --no-edit
    push_head "$sb"
    pr_release "$sb" --finish 1.2.4
    waits_for_a_human "$sb" "+planted" "an amended release commit"
    assert_contains "$OUT" "changed since refs/heads/release/v1.2.4" "it names this clone's branch"
}

test_an_unknown_release_commit_needs_a_human() {
    pr_runnable || return 0
    local sb base trailer
    waiting_release sb
    base="Changelog-Base: $(pr_git "$sb" rev-parse main)"
    for trailer in "no trailer" "Changelog-Base: not-a-hash" "$base"$'\n'"$base"; do
        pr_git "$sb" commit -q --amend -m "chore(release): release version 1.2.4" -m "$trailer"
        push_head "$sb"
        pr_release "$sb" --finish 1.2.4
        waits_for_a_human "$sb" "none or several" "the release commit says '$trailer'"
    done

    # The later one would vouch for its own changelog.
    waiting_release sb
    command printf 'planted\n' >>"$sb/CHANGELOG.md"
    pr_git "$sb" commit -q -am "chore(release): release version 1.2.4" -m "Changelog-Base: $(pr_git "$sb" rev-parse main)"
    push_head "$sb"
    pr_release "$sb" --finish 1.2.4
    waits_for_a_human "$sb" "none or several" "two release commits"
    assert_contains "$OUT" "  $(pr_git "$sb" rev-parse HEAD) chore(release)" "it names the one"
    assert_contains "$OUT" "  $(pr_git "$sb" rev-parse HEAD~1) chore(release)" "and the other"
}

test_an_unread_commit_list_stops_the_merge() {
    pr_runnable || return 0
    local sb real call why
    real="$(command -v git)"
    while IFS='|' read -r call why; do
        waiting_release sb
        command printf '#!/usr/bin/env bash\ncase "$*" in *"%s"*) exit 128 ;; esac\nexec "%s" "$@"\n' "$call" "$real" >"$sb.d/bin/git"
        command chmod +x "$sb.d/bin/git"
        pr_release "$sb" --finish 1.2.4 </dev/null
        assert_exit 1 "$RC" "git fails at $call: $OUT"
        assert_contains "$OUT" "$why of https://x/7" "says so"
        assert_not_contains "$(command cat "$sb.d/gh.log")" "pr merge" "and nothing is merged"
    done <<'ROWS'
Changelog-Base,valueonly,unfold|cannot list the commits
-- CHANGELOG.md|cannot compare the changelog
ROWS
}

# extra_pair SANDBOX — two commits on the release PR that cancel out; sets ADDED and REMOVED.
# The final tree is the release's, so only the list of commits shows the pair.
extra_pair() {
    command printf 'x\n' >"$1/payload"
    pr_git "$1" add payload
    pr_git "$1" commit -q -m "$(command printf 'add a \033[1Apayload')"
    ADDED="$(pr_git "$1" rev-parse HEAD)"
    pr_git "$1" rm -q payload
    pr_git "$1" commit -q -m "remove it"
    REMOVED="$(pr_git "$1" rev-parse HEAD)"
    push_head "$1"
}

test_commits_that_would_land_need_a_human() {
    pr_runnable || return 0
    local sb method ADDED REMOVED
    for method in merge rebase squash ""; do
        waiting_release sb "$method"
        : >"$sb.d/forge_answers"
        extra_pair "$sb"
        pr_release "$sb" --finish 1.2.4
        case "$method" in
            merge | rebase)
                waits_for_a_human "$sb" "  $ADDED add a ?[1Apayload" "$method: a pair that cancels out"
                assert_contains "$OUT" "  $REMOVED remove it" "$method: names both"
                assert_not_contains "$OUT" "$(pr_git "$sb" rev-parse HEAD~2)" "$method: and not the release commit"
                ;;
            *) assert_contains "$OUT" "Pushed tag: v1.2.4" "'$method': one commit lands, so it is merged: $OUT" ;;
        esac
    done
}

# The branch's rules are empty here: a queue from classic branch protection is not in them.
test_a_merge_queue_may_not_squash() {
    pr_runnable || return 0
    local sb method queue cause ADDED REMOVED
    for method in "" squash; do
        for queue in '{"data":{"repository":{"mergeQueue":{"configuration":{"mergeMethod":"REBASE"}}}}}' \
            '{"data":{"repository":{"mergeQueue":{"configuration":null}}}}' '{"data":{"repository":{}}}' '{"message":"no"}' "not json"; do
            waiting_release sb "$method"
            : >"$sb.d/forge_answers"
            command printf '%s\n' "$queue" >"$sb.d/queue"
            extra_pair "$sb"
            pr_release "$sb" --finish 1.2.4
            if [ -z "$method" ]; then
                waits_for_a_human "$sb" "  $REMOVED remove it" "the forge says '$queue'"
                continue
            fi
            # A configured method is checked against the queue before the commits are (#1943).
            assert_exit 1 "$RC" "'$method': the forge says '$queue': $OUT"
            case "$queue" in
                *REBASE*) cause="merge queue on main uses: rebase" ;;
                *'"configuration":null'*) cause="may not read how it merges" ;;
                *) cause="a merge queue on main is not usable" ;;
            esac
            assert_contains "$OUT" "$cause" "'$method': '$queue': says why"
            assert_contains "$OUT" "cannot merge https://x/7 with the repo's merge method" "'$method': '$queue': and that it cannot merge"
            assert_not_contains "$(command cat "$sb.d/gh.log")" "pr merge" "'$method': '$queue': is not merged"
        done
        waiting_release sb "$method"
        : >"$sb.d/forge_answers"
        command printf '{"data":{"repository":{"mergeQueue":{"configuration":{"mergeMethod":"SQUASH"}}}}}\n' >"$sb.d/queue"
        extra_pair "$sb"
        pr_release "$sb" --finish 1.2.4
        assert_contains "$OUT" "Pushed tag: v1.2.4" "'$method': a queue that squashes needs no human: $OUT"
    done
    waiting_release sb
    extra_pair "$sb"
    pr_release "$sb" --finish 1.2.4
    waits_for_a_human "$sb" "  $REMOVED remove it" "the forge cannot be asked"
}

test_a_rebased_release_is_accepted() {
    pr_runnable || return 0
    local sb method old
    for method in merge rebase; do
        waiting_release sb "$method"
        old="$(command cat "$sb.d/pr.head")"
        pr_git "$sb" checkout -q main
        pr_git "$sb" commit -q --allow-empty -m "feat: came in between"
        pr_git "$sb" push -q origin main
        # Detached, as on the forge: this clone's release branch stays where it was.
        pr_git "$sb" checkout -q --detach release/v1.2.4
        pr_git "$sb" rebase -q main
        push_head "$sb"
        assert_true "[ '$old' != '$(command cat "$sb.d/pr.head")' ]" "$method: the release commit is a new one"
        pr_release "$sb" --finish 1.2.4
        assert_contains "$(command cat "$sb.d/gh.log")" "pr merge 7 --$method --match-head-commit" "$method: a rebased release is merged: $OUT"
        assert_contains "$OUT" "Pushed tag: v1.2.4" "$method: and tagged"
    done
}
