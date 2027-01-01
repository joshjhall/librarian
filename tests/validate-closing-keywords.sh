#!/usr/bin/env bash
# closing-keywords.sh — whether a merge may close an issue (#1911) — and that every
# protocol which pushes or merges asks it.
#
# The gh and glab stubs below serve canned answers; no case reaches the network.
#
# Pure bash + git + jq via `command`. bash-3.2 clean, BSD clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CK="$REPO_ROOT/plugins/workflow/scripts/closing-keywords.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "closing keywords policy (#1911)"

SANDBOX="$(command mktemp -d)"
trap 'command rm -rf "$SANDBOX"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY BASH_ENV
export GIT_CONFIG_GLOBAL="$SANDBOX/gitconfig" GIT_CONFIG_NOSYSTEM=1 CLAUDE_CONFIG_DIR="$SANDBOX/no-config"
command printf '[user]\n\tname = t\n\temail = t@t\n[commit]\n\tgpgsign = false\n[init]\n\tdefaultBranch = main\n' >"$GIT_CONFIG_GLOBAL"

REPO="$SANDBOX/repo"
ANSWERS="$SANDBOX/answers"
export ANSWERS
g() { command git -C "${REPO:?}" "$@"; }
FORBID='[merge]\nclosing_keywords = "forbid"\n'
GITLAB=https://gitlab.com/acme/widgets.git

# The stubs print the canned file for what they are asked, or fail when there is none.
command mkdir -p "$SANDBOX/bin" "$ANSWERS"
command cat >"$SANDBOX/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s %s\n' "${0##*/}" "$*" >>"$ANSWERS/log"
case "$*" in
    */closes_issues) f=closes ;;
    *) f=pr ;;
esac
[ -f "$ANSWERS/$f" ] && cat "$ANSWERS/$f"
STUB
command cp "$SANDBOX/bin/gh" "$SANDBOX/bin/glab"
command chmod +x "$SANDBOX/bin/gh" "$SANDBOX/bin/glab"

# base BODY [REMOTE_URL] — a new repo whose origin/main holds librarian.toml with BODY
# (printf %b), or no such file when BODY is empty.
base() {
    command rm -rf "$REPO"
    command git init -q "$REPO"
    [ -z "$1" ] || command printf "schema_version = 1\n%b" "$1" >"$REPO/librarian.toml"
    command printf 'x\n' >"$REPO/README"
    g add -A
    g commit -q -m base
    g update-ref refs/remotes/origin/main HEAD
    g remote add origin "${2:-https://github.com/acme/widgets.git}"
}
commit() { g commit -q --allow-empty -m "$1" 2>/dev/null; } # MESSAGE
only() {                                                    # MESSAGE — the branch has this one commit
    g reset -q --hard refs/remotes/origin/main
    commit "$1"
}
github() { # TITLE BODY [ISSUE_NUMBER]
    command jq -n --arg t "$1" --arg b "$2" --argjson l "[${3:+{\"number\":$3\}}]" \
        '{title: $t, body: $b, closingIssuesReferences: $l}' >"$ANSWERS/pr"
}

RC=0
OUT=""
ERR=""
ask() {
    RC=0
    : >"$ANSWERS/log"
    OUT="$(cd "$REPO" && PATH="$SANDBOX/bin:$PATH" "$CK" "$@" 2>"$SANDBOX/err")" || RC=$?
    ERR="$(command cat "$SANDBOX/err")"
}
check() { ask check --base origin/main --head "$(g rev-parse HEAD)" "$@"; }
clean() { # LABEL
    assert_exit 0 "$RC" "$1"
    assert_equals $'policy=forbid\nclosing=none' "$OUT" "$1: output"
}
found() { # LABEL HIT
    assert_exit 1 "$RC" "$1"
    assert_equals $'policy=forbid\nclosing=found\nhit='"$2" "$OUT" "$1: the one hit"
}
failed() { # CODE LABEL TEXT
    assert_exit "$1" "$RC" "$2"
    assert_not_contains "$OUT" "closing=" "$2: no verdict"
    assert_contains "$ERR" "$3" "$2: says '$3'"
}

test_policy() {
    local toml want
    while IFS='|' read -r toml want; do
        base "$toml"
        ask policy --base origin/main
        assert_exit 0 "$RC" "policy: '$toml'"
        assert_equals "$want" "$(command printf '%s' "$OUT" | command tr '\n' ' ')" "policy: '$toml': output"
    done <<'ROWS'
|policy=unset trailer=Closes
[merge]\nmethod = "squash"\n|policy=unset trailer=Closes
[merge]\nclosing_keywords = "allow"\n|policy=allow trailer=Closes
[merge]\nclosing_keywords = "forbid"\n|policy=forbid trailer=Refs
ROWS
}

test_allowed_is_todays() {
    local toml
    command rm -f "$ANSWERS/pr"
    for toml in "" '[merge]\nclosing_keywords = "allow"\n'; do
        base "$toml"
        commit $'change\n\nCloses #12'
        check --pr 7
        assert_exit 0 "$RC" "'$toml': a Closes commit may merge"
        assert_contains "$OUT" "closing=unchecked" "'$toml': and nothing is claimed about it"
        assert_equals "" "$(command cat "$ANSWERS/log")" "'$toml': the forge is not asked"
    done
}

test_the_base_decides() {
    base "$FORBID"
    command printf 'schema_version = 1\n[merge]\nclosing_keywords = "allow"\n' >"$REPO/librarian.toml"
    g commit -q -am $'loosen\n\nCloses #12'
    check
    found "a PR that loosens the policy" "commit $(g rev-parse --short=12 HEAD): Closes #12"
    g branch origin/main
    check
    assert_exit 1 "$RC" "a local branch called origin/main is not the base"
    ask check --base refs/remotes/origin/main --head "$(g rev-parse HEAD)"
    found "the full name of the base" "commit $(g rev-parse --short=12 HEAD): Closes #12"
}

test_words() {
    local text want
    base "$FORBID"
    while IFS='|' read -r text want; do
        only "change"$'\n\n'"$(command printf '%b' "$text")"
        check
        if [ -n "$want" ]; then
            found "'$text'" "commit $(g rev-parse --short=12 HEAD): $want"
        else
            clean "'$text'"
        fi
    done <<'ROWS'
Closes #12|Closes #12
close #12|close #12
CLOSED: #12|CLOSED: #12
Fix #12.|Fix #12
fixes acme/widgets#12|fixes acme/widgets#12
(fixed #12)|fixed #12
_Closes #12_|Closes #12
**Closes #12**|Closes #12
Resolve GH-12|Resolve GH-12
resolves\n#12|resolves #12
resolved https://github.com/acme/widgets/issues/12|resolved https://github.com/acme/widgets/issues/12
This explains why "Closes #12" is written.|Closes #12
It never closes #12, honest|closes #12
Refs #12|
Contributes to #12|
discloses #12|
prefix #12|
closes the gap in #12|
closes 12|
closes issue #12|
fixes #abc|
Implements #12|
Closing #12|
ROWS
}

# In a UTF-8 locale, bash does not match a keyword that touches a byte that is not UTF-8,
# so the script has to match bytes.
test_invalid_bytes() {
    local loc utf8="" text=$'\351closes #12'
    for loc in C.UTF-8 en_US.UTF-8; do
        # The control: a locale where the plain match fails is one that can catch a slip.
        # shellcheck disable=SC2016
        if LC_ALL="$loc" "${BASH:-bash}" -c '[[ "$1" =~ (^|[^[:alnum:]])closes ]]' _ "$text" 2>/dev/null; then
            continue
        fi
        utf8="$loc"
        break
    done
    if [ -z "$utf8" ]; then
        skip_test "no locale here makes bash refuse an invalid byte"
        return
    fi
    base "$FORBID"
    commit "change"$'\n\n'"$text"
    LC_ALL="$utf8" check
    found "an invalid byte before the keyword, in $utf8" "commit $(g rev-parse --short=12 HEAD): closes #12"
}

test_gitlab_words() {
    local text want
    base "$FORBID" "$GITLAB"
    while IFS='|' read -r text want; do
        only "change"$'\n\n'"$text"
        check
        if [ -n "$want" ]; then
            found "GitLab: '$text'" "commit $(g rev-parse --short=12 HEAD): $want"
        else
            clean "GitLab: '$text'"
        fi
    done <<'ROWS'
Close #12|Close #12
Closes #12|Closes #12
Closed #12|Closed #12
Closing #12|Closing #12
Fix #12|Fix #12
Fixes #12|Fixes #12
Fixed #12|Fixed #12
Fixing #12|Fixing #12
Resolve #12|Resolve #12
Resolves #12|Resolves #12
Resolved #12|Resolved #12
Resolving #12|Resolving #12
Implement #12|Implement #12
Implements #12|Implements #12
Implemented #12|Implemented #12
Implementing #12|Implementing #12
Closing issue #12|Closing issue #12
Closes issues #12|Closes issues #12
Fixing https://gitlab.com/acme/widgets/-/work_items/12|Fixing https://gitlab.com/acme/widgets/-/work_items/12
Related to #12|
ROWS
    only $'change\n\nImplements #12'
    check --platform github
    clean "--platform github overrides the remote"
    # merge-queue.sh always names the platform. On GitHub's host only the flag can widen
    # the list.
    base "$FORBID"
    commit $'change\n\nImplements #12'
    check --platform gitlab
    found "--platform gitlab alone" "commit $(g rev-parse --short=12 HEAD): Implements #12"
}

# A self-hosted GitLab need not have "gitlab." in its name, so only a known GitHub host
# gets the shorter list.
test_unknown_host_words() {
    local url want
    while IFS='|' read -r url want; do
        base "$FORBID" "$url"
        commit $'change\n\nClosing issue #12'
        check
        if [ -n "$want" ]; then
            found "$url" "commit $(g rev-parse --short=12 HEAD): $want"
        else
            clean "$url"
        fi
    done <<'ROWS'
https://git.example.com/acme/widgets.git|Closing issue #12
git@code.example.com:acme/widgets.git|Closing issue #12
git@github.com:acme/widgets.git|
https://ghe.example.com/acme/widgets.git|
ssh://git@ssh.github.com:443/acme/widgets.git|
https://acme.ghe.com/acme/widgets.git|
ROWS
}

test_every_commit_is_read() {
    local first
    base "$FORBID"
    commit $'one\n\nCloses #1'
    first="$(g rev-parse --short=12 HEAD)"
    commit $'two\n\nRefs #2'
    commit $'Fixes #3'
    check
    assert_exit 1 "$RC" "two of three commits have a keyword"
    assert_contains "$OUT" "hit=commit $first: Closes #1" "the first commit is named"
    assert_contains "$OUT" "hit=commit $(g rev-parse --short=12 HEAD): Fixes #3" "and a subject counts"
    assert_equals 2 "$(command grep -c '^hit=' <<<"$OUT")" "and only those two"
    assert_contains "$ERR" "forbids closing keywords" "stderr says why"
    # A commit that the base has already is not this merge's.
    g update-ref refs/remotes/origin/main HEAD
    commit 'four'
    check
    clean "the base's own commits do not count"
    # log.showSignature puts what gpg says about a signed commit into the log. This gpg
    # says a keyword, on its second line because the check takes the first for the commit id.
    command cat >"$SANDBOX/bin/gpg" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *--verify*) printf 'gpg: Signature made today\ngpg: closes #99\n' >&2 ;;
    *)
        cat >/dev/null
        printf '\n[GNUPG:] SIG_CREATED \n' >&2
        printf -- '-----BEGIN PGP SIGNATURE-----\n\nx\n-----END PGP SIGNATURE-----\n'
        ;;
esac
STUB
    command chmod +x "$SANDBOX/bin/gpg"
    g config gpg.program "$SANDBOX/bin/gpg"
    g config log.showSignature true
    g commit -q -S --allow-empty -m five
    assert_contains "$(g log -1 --format=%B 2>&1)" "closes #99" "control: git shows the signature text"
    check
    clean "signature text is not a commit message"
}

test_shallow_clone() {
    local full="$REPO"
    base "$FORBID"
    g checkout -q -b feat
    commit $'one\n\nCloses #1'
    commit two
    g branch -q -f main refs/remotes/origin/main
    command rm -rf "$SANDBOX/shallow"
    command git clone -q --depth 1 --no-single-branch "file://$full" "$SANDBOX/shallow"
    REPO="$SANDBOX/shallow"
    ask check --base origin/main --head "$(g rev-parse origin/feat)"
    failed 3 "a clone that lacks a commit of the branch" "git fetch --unshallow"
    # Shallow, but below the branch: every commit of it is here.
    g fetch -q --depth 3 origin feat
    ask check --base origin/main --head "$(g rev-parse origin/feat)"
    assert_exit 1 "$RC" "a shallow clone that has the whole branch is read"
    assert_contains "$OUT" "Closes #1" "and its keyword is found"
    REPO="$full"
}

test_github_pr() {
    base "$FORBID"
    commit $'change\n\nRefs #12'
    github "feat: x" $'Summary\n\nRefs #12'
    check --pr 7
    clean "a PR that only refers to its issue"
    assert_contains "$(command cat "$ANSWERS/log")" "gh pr view 7" "the PR was read"
    github "fix #12" ""
    check --pr 7
    found "a keyword in the title" "pr-title: fix #12"
    github "feat: x" $'Summary\n\nCloses #12'
    check --pr 7
    found "a keyword in the body" "pr-body: Closes #12"
    github "feat: x" "Refs #12" 12
    check --pr 7
    found "an issue linked by hand" "forge: #12"
    command printf '{"title":"t","body":null,"closingIssuesReferences":[]}' >"$ANSWERS/pr"
    check --pr 7
    clean "a PR with no body"
}

test_gitlab_mr() {
    local body
    base "$FORBID" "$GITLAB"
    commit $'change\n\nRefs #12'
    command printf '{"title":"t","description":"Refs #12"}' >"$ANSWERS/pr"
    command printf '[]' >"$ANSWERS/closes"
    check --pr 7
    clean "an MR that only refers to its issue"
    command printf '[{"id":900,"iid":12}]' >"$ANSWERS/closes"
    check --pr 7
    found "an issue that GitLab would close" "forge: #12"
    command printf '[{"id":"PROJ-7"}]' >"$ANSWERS/closes"
    check --pr 7
    found "an issue of another tracker, which has no iid" "forge: #PROJ-7"
    command printf '[]' >"$ANSWERS/closes"
    command printf '{"title":"t","description":"Implements #12"}' >"$ANSWERS/pr"
    check --pr 7
    found "a keyword in the description" "pr-body: Implements #12"
    command printf '{"title":"t","description":"Refs #12"}' >"$ANSWERS/pr"
    for body in '{"message":"401"}' '<html>' '[{}]' ''; do
        command printf '%s' "$body" >"$ANSWERS/closes"
        check --pr 7
        failed 3 "a list of issues that is '$body'" "not usable"
    done
    command rm -f "$ANSWERS/closes"
    check --pr 7
    failed 3 "an unread list of issues" "glab cannot read #7"
}

test_unreadable_is_no_pass() {
    local body
    base "$FORBID"
    commit change
    command rm -f "$ANSWERS/pr"
    check --pr 7
    failed 3 "a forge that does not answer" "gh cannot read #7"
    for body in '<html>sign in</html>' '' '[]' '{}' '{"title":"t","closingIssuesReferences":[]}' \
        '{"title":"t","body":""}' '{"title":"t","body":"","closingIssuesReferences":[{}]}'; do
        command printf '%s' "$body" >"$ANSWERS/pr"
        check --pr 7
        failed 3 "an answer of '$body'" "not usable"
    done
    ask check --base origin/main --head 0123456789abcdef0123456789abcdef01234567
    failed 3 "a head this clone lacks" "git cannot list the commits"
    ask check --base origin/main --head "$(g rev-parse origin/main)"
    failed 3 "a head with no commit of its own" "nothing to check"
    ask check --base origin/gone --head "$(g rev-parse HEAD)"
    failed 3 "a base this clone lacks" "cannot read origin/gone"
}

test_unusable_config() {
    local toml
    for toml in '[merge]\nclosing_keywords = "sometimes"\n' '[merge]\nclosing_keywords = false\n' 'garbage\n'; do
        base "$toml"
        commit change
        check
        failed 4 "check: '$toml'" "librarian.toml at origin/main is unusable"
        ask policy --base origin/main
        assert_exit 4 "$RC" "policy: '$toml'"
        assert_equals "" "$OUT" "policy: '$toml': no trailer to write"
    done
}

test_usage() {
    local args sha=0123456789abcdef0123456789abcdef01234567
    base ""
    for args in "" "routes" "policy" "policy --base main" "policy --base origin/" "policy --base origin/main --pr 1" \
        "check --base origin/main" "check --base origin/main --head HEAD" "check --base origin/main --head abc" \
        "check --base origin/main --head $sha --pr x" "check --base origin/main --head $sha --platform bitbucket" \
        "policy --toml" "policy --toml f --base origin/main" "check --toml f --head $sha" "match" "match --texts" \
        "match --texts f --base origin/main" "match --toml f" "policy --texts f" \
        "check --base origin/main --head $sha extra" "check --base origin/main --head"; do
        # shellcheck disable=SC2086
        ask $args
        failed 2 "usage: '$args'" "Usage:"
    done
}

# The forms for a caller without a clone (#1931). They must not need a repo, so each runs
# outside one.
bare() {
    RC=0
    OUT="$(cd "$SANDBOX" && "$CK" "$@" 2>"$SANDBOX/err")" || RC=$?
    ERR="$(command cat "$SANDBOX/err")"
}

test_policy_from_a_file() {
    local toml want
    while IFS='|' read -r toml want; do
        command printf 'schema_version = 1\n%b' "$toml" >"$SANDBOX/base.toml"
        bare policy --toml "$SANDBOX/base.toml"
        assert_exit 0 "$RC" "policy --toml: '$toml'"
        assert_equals "$want" "$(command printf '%s' "$OUT" | command tr '\n' ' ')" "policy --toml: '$toml': output"
    done <<'ROWS'
|policy=unset trailer=Closes
[merge]\nclosing_keywords = "allow"\n|policy=allow trailer=Closes
[merge]\nclosing_keywords = "forbid"\n|policy=forbid trailer=Refs
ROWS
    for toml in '[merge]\nclosing_keywords = "sometimes"\n' 'garbage\n'; do
        command printf 'schema_version = 1\n%b' "$toml" >"$SANDBOX/base.toml"
        bare policy --toml "$SANDBOX/base.toml"
        assert_exit 4 "$RC" "policy --toml: '$toml'"
        assert_equals "" "$OUT" "policy --toml: '$toml': no policy"
    done
    bare policy --toml "$SANDBOX/gone.toml"
    assert_exit 4 "$RC" "a file that is not there is not 'unset'"
    assert_equals "" "$OUT" "and no policy is printed"
}

test_match_texts() {
    local t="$SANDBOX/texts"
    command printf 'commit 0123\nfeat: x\n\nRefs #1\0pr-title\nfeat: x\0pr-body\n\0' >"$t"
    bare match --texts "$t"
    assert_exit 0 "$RC" "no keyword, and an empty description: $ERR"
    assert_equals "closing=none" "$OUT" "no keyword: output"
    # `Implements` is a word of GitLab's only. A keyword's reference may be on the next line.
    command printf 'commit 0123\nx\n\nImplements #1\0pr-title\nfeat: x\0pr-body\nCloses\n#2, fixes #3\0' >"$t"
    bare match --texts "$t"
    assert_exit 1 "$RC" "two texts of three have a keyword"
    assert_equals $'closing=found\nhit=commit 0123: Implements #1\nhit=pr-body: Closes #2' "$OUT" "each is named once"
    # The source is not part of the text.
    command printf 'closes #9\nfeat: x\0' >"$t"
    bare match --texts "$t"
    assert_exit 0 "$RC" "a source is not searched"
}

test_match_unreadable() {
    local t="$SANDBOX/texts" body
    for body in '' 'pr-title\nfeat: x' 'pr-title\nfeat: x\0pr-body\nClo' 'pr-title\0' '\nfeat: x\0' '\0'; do
        command printf "$body" >"$t"
        bare match --texts "$t"
        failed 3 "match: '$body'" "$t"
    done
    command rm -f "$t"
    bare match --texts "$t"
    failed 3 "match: no such file" "cannot read"
}

# The policy holds only where it is asked for: each push and merge site must.
test_every_site_asks() {
    local skills="$REPO_ROOT/plugins/workflow/skills" f
    for f in ship-issue/merge-step.md orchestrate/SKILL.md orchestrate/train-protocol.md; do
        assert_file_contains "$skills/$f" "scripts/closing-keywords.sh check --base .origin/{base}. --head {head} --pr" "$f checks before it merges"
    done
    f="$skills/ship-issue/execute-protocol.md"
    assert_file_contains "$f" "scripts/closing-keywords.sh policy --base" "ship asks for the trailer"
    # On another base the keyword closes nothing yet (#1928). Each site has its own
    # row, because one file holds several and the others would hide a lost one.
    local section other="\`{base}\` is not the forge's default branch"
    # shellcheck disable=SC2016 # Markdown backticks, not a command
    local see='closing-keywords.md` § *After a merge that leaves the issue open*'
    section="$(command sed -n '/^## After a merge that leaves the issue open$/,$p' "$skills/ship-issue/closing-keywords.md" | command tr -s ' \n' ' ')"
    assert_contains "$section" "**\`trailer=Refs\`:**" "the section covers Refs"
    assert_contains "$section" "**$other:**" "and another base"
    assert_contains "$section" "- \`trailer=Refs\`, whatever the base: \"Merged in PR" "the Refs comment wins when both hold"
    assert_contains "$section" "- Any other trailer, on another base: \"Merged into" "so the other comment never promises a close under Refs"
    assert_contains "$section" "If that fails, do the steps below" "and a default branch it cannot read"
    assert_contains "$section" "--add status/pr-pending --remove status/in-progress" "it keeps a label on the open issue"
    assert_contains "$section" "gh issue comment {N} --body-file {file}" "the comment goes through a file"
    assert_contains "$section" "glab issue note {N} < {file}" "on GitLab too, which has no --body-file"
    local site text
    while IFS='|' read -r site text; do
        assert_contains "$(command tr -s ' \n' ' ' <"$skills/$site")" "$text" "$site: $text"
    done <<EOF
ship-issue/execute-protocol.md|$other, the issue stays open: do \`$see
ship-issue/execute-protocol.md|$other, the push closes nothing: do \`$see
ship-issue/execute-protocol.md|once you accept the work; otherwise, where $other: the issue closes, and the label comes off, only when
golem/SKILL.md|Otherwise, where $other, say that the issue closes, and the label comes off, only when
golem/SKILL.md|$other, ship's comment naming the pushed commit replaces the first
golem/SKILL.md|$other** (#1911), a merged issue is still open: keep its label, and do \`ship-issue/$see
ship-issue/ci-monitor-protocol.md|$other, the merge leaves the issue open: say instead to keep the label until it is closed (\`$see
orchestrate/autonomy-levels.md|$other, the merge leaves the issue open: say instead to keep the label until it is closed (\`ship-issue/$see
next-issue/batch-scope.md|$other, do \`ship-issue/$see
orchestrate/train-protocol.md|$other, the issue stays open: \`ship-issue/$see
EOF
    assert_file_contains "$f" "scripts/closing-keywords.sh check --head {sha}" "and checks before a direct push"
    assert_file_contains "$f" "run its check before each push" "and sends the PR route to the check"
    assert_file_contains "$f" "first run .closing-keywords.md.'s check with .--pr" "again once the PR is open"
    assert_file_contains "$skills/ship-issue/closing-keywords.md" "scripts/closing-keywords.sh check --base .origin/{base}. --head {sha}" "which that file has"
    assert_file_contains "$REPO_ROOT/plugins/workflow/scripts/merge-queue.sh" "closing-keywords.sh\" check" "arm checks"
}

run_test test_policy "each policy's trailer"
run_test test_allowed_is_todays "unset or allow: today's behaviour"
run_test test_the_base_decides "the base branch decides, not the checkout"
run_test test_words "GitHub's keywords, and near misses"
run_test test_invalid_bytes "text that is not UTF-8"
run_test test_gitlab_words "GitLab's keywords"
run_test test_unknown_host_words "a host that may be a self-hosted GitLab"
run_test test_every_commit_is_read "every commit of the branch is read"
run_test test_shallow_clone "a shallow clone"
run_test test_github_pr "GitHub: title, body and linked issues"
run_test test_gitlab_mr "GitLab: description and the issues it closes"
run_test test_unreadable_is_no_pass "what cannot be read is not a pass"
run_test test_unusable_config "an unusable librarian.toml"
run_test test_usage "usage errors"
run_test test_policy_from_a_file "without a clone: the policy of a librarian.toml"
run_test test_match_texts "without a clone: the keywords in a list of texts"
run_test test_match_unreadable "without a clone: a list that is cut short is not a pass"
run_test test_every_site_asks "every push and merge site asks"

generate_report
