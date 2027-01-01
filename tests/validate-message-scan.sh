#!/usr/bin/env bash
# Commit messages, PR and MR text, comments and reviews stay out of shell commands.
#
# The text often comes from an issue title or a review finding, so a backtick, `$(...)`
# or quote in it can run as shell. Each recipe in the workflow plugin must pass such text
# from a file (#1954, #1962). A fixed message is allowed only if KNOWN_MESSAGES lists it.
#
# validate-issue-text-recipes.sh pins the from-file recipes themselves.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGINS="$SCRIPT_DIR/../plugins"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=tests/lib/md-command-scan.sh
source "$SCRIPT_DIR/lib/md-command-scan.sh"

test_suite "messages, comments and reviews stay out of shell commands (#1954, #1962)"

WORKDIR="$(command mktemp -d)"
trap 'command rm -rf "$WORKDIR"' EXIT

# message_commands <file>: every command, continuations joined, that puts a commit message,
# a PR or MR title or body, or a comment or review (#1962) in the command itself, or a gate
# name outside single quotes (#1954). `git commit -F` and `-F title=@file` pass, and so does
# a mention of a bare flag. It reads spellings, not shell: text that an earlier command put
# in a variable is not seen.
message_commands() { join_continuations "$1" | message_scan; }
message_scan() {
    command awk '
        {
            sub(/^[[:space:]]+/, ""); line = $0; hit = 0
            # A quoted flag is a flag: `"--body={body}"`.
            gsub(/["\047]-/, " -")
            git = ($0 ~ /git (.* )?(commit|merge|tag) /)
            write = ($0 ~ /(gh|glab) (.* )?(pr|mr|issue) (.* )?(create|new|edit|update|merge|accept) /)
            talk = ($0 ~ /(gh|glab) (.* )?(pr|mr|issue) (.* )?(comment|note|review|close|reopen) /)
            shut = ($0 ~ /(gh|glab) (.* )?(pr|mr|issue) (.* )?(close|reopen) /)
            glnote = ($0 ~ /glab (.* )?(mr|issue) (.* )?(note|comment) /)
            glmerge = ($0 ~ /glab (.* )?mr (.* )?(merge|accept) /)
            api = ($0 ~ /(gh|glab) (.* )?api /)
        }
        (write || talk) && /[[:space:]](--title|--body|--description|--subject|--message|--squash-message)[[:space:]=]/ { hit = 1 }
        # A short flag can end a bundle: `-ab` is --approve --body.
        (write || talk) && /[[:space:]]-[a-zA-Z]*[tb][[:space:]=\047"{<$]/ { hit = 1 }
        # On `gh pr close`, -d is --delete-branch.
        write && /[[:space:]]-d[[:space:]=\047"{<$]/ { hit = 1 }
        # On `gh pr review`, --comment takes no text.
        shut && /[[:space:]](-[a-zA-Z]*c|--comment)[[:space:]=]*[^`[:space:]]/ { hit = 1 }
        # For gh, -m is --merge.
        (git || glnote || glmerge) && /[[:space:]]-[a-zA-Z]*m[[:space:]=]*[^`[:space:]]/ { hit = 1 }
        git && /[[:space:]]--message[[:space:]=]*[^`[:space:]]/ { hit = 1 }
        # Text on stdin, or in `<(...)`, comes from a heredoc or a pipe in the same command.
        (git || write || talk || api) && /([[:space:]](-F|--file|--body-file|--input)[[:space:]=]*|=@)(-|\/dev\/(stdin|fd\/[0-9]+))([[:space:]`]|$)|<<|<\(/ { hit = 1 }
        # glab reads a note from stdin without a flag.
        glnote && /[|][^|]*glab / { hit = 1 }
        # Any endpoint, GraphQL included. A field can follow its flag directly: `-fbody=`.
        api && /([[:space:]=\047"[]|-[fF])(title|body|description|note|commit_title|commit_message|squash_commit_message|merge_commit_message)\]?=([^@]|$)/ { hit = 1 }
        # Text in the GraphQL document itself. `body: $body` is a variable, so it passes.
        api && / graphql / && /(title|body):[[:space:]]*\\?["{<]/ { hit = 1 }
        /--ignore-check[[:space:]=]+[{"<$]/ { hit = 1 }
        hit { print line }
    '
}

# The only messages that a command may hold: each is fixed, apart from numbers, a commit id
# and the name of an agent branch, which only single quotes may hold.
KNOWN_MESSAGES=' --title "Deferred review finding {n} from PR #{pr_number} (review cycle {cycle})"
 -F title='"'"'Deferred review finding {n} from MR !{pr_number} (review cycle {cycle})'"'"'
 -m "sync: merge orchestrator updates"
 -m '"'"'merge(<agent-branch>): agent work'"'"'
 -m '"'"'sync: merge orchestrator updates'"'"'
 --body "Fix merged in PR #{pr_number} after green CI + clean review."
 --body "Fix submitted in PR #{pr_number}. CI remediation: {N} fix(es) applied automatically."
 --message "Fix submitted in MR !{mr_number}. CI remediation: {N} fix(es) applied automatically."
 --body "Fix submitted in PR #{pr_number}"
 --message "Fix submitted in MR !{mr_number}"
 --body '"'"'Agent {branch} committed fix. Ready for orchestrator review. Commit: {sha}'"'"'
 --message '"'"'Agent {branch} committed fix. Ready for orchestrator review. Commit: {sha}'"'"'
 --body "Fix committed locally (not yet pushed). Commit: {sha}"
 --message "Fix committed locally (not yet pushed). Commit: {sha}"'

# unknown_messages <file>: message_commands that still hold text without the known messages.
# Only the message is taken out, so text added after one is still found.
unknown_messages() {
    message_commands "$1" | while IFS= read -r line; do
        while IFS= read -r known; do
            line="${line/"$known"/}"
        done <<<"$KNOWN_MESSAGES"
        command printf '%s\n' "$line"
    done | message_scan
}

test_no_message_is_in_a_command() {
    local path n=0
    while IFS= read -r path; do
        n=$((n + 1))
        assert_equals "" "$(unknown_messages "$path")" "${path#"$PLUGINS/"} puts no message in a command"
    done < <(command find "$PLUGINS/workflow" -name '*.md' | LC_ALL=C sort)
    assert_equals yes "$([ "$n" -gt 50 ] && echo yes)" "the workflow plugin's files were read"
}

test_message_scan_fires() {
    local f="$WORKDIR/message.md" line
    while IFS= read -r line; do
        command printf '%b\n' "$line" >"$f"
        assert_not_empty "$(unknown_messages "$f")" "fires on: $line"
    done <<'EOF'
gh pr create --base '{base}' --title "{type}({scope}): {description}" --body-file x
glab mr create --target-branch '{base}' \\\n  --title "{type}({scope}): {description}"
gh pr create --base '{base}' \\\n  --fill-first --body "$(cat <<'END'
gh pr create -t '{description}' -F x
gh pr edit {pr} --title='{description}'
gh pr merge {pr} --squash --subject "{title}"
glab mr merge {pr} --squash-message "{title}"
glab mr update {pr} -d "{body}"
glab mr merge {pr} -m "{title}"
glab mr accept {pr} -m'{title}'
gh pr new -t"{title}" -F x
gh issue edit {N} --title "{title}"
glab issue new -t "{title}"
git tag -a v1 -m "{title}"
git commit -F - <<'END'
git commit --file=- <<END
gh pr create --fill-first --body-file - <<'END'
gh api -X PATCH repos/o/r/pulls/5 -F title=@- <<'END'
gh api -X PATCH repos/o/r/pulls/5 --input - <<'END'
gh pr edit {pr} -b "{body}"
glab mr update {pr} --description "{body}"
glab mr merge {pr} --message "{title}"
gh api -X PATCH repos/o/r/pulls/5 -f body="{body}"
gh api -X PUT repos/o/r/pulls/5/merge -f commit_message='{title}'
glab api -X PUT projects/:id/merge_requests/5/merge -f squash_commit_message='{title}'
glab api -X PUT projects/:id/merge_requests/5/merge -f merge_commit_message='{title}'
gh issue create --title "{title}" --body-file x
run `git commit -m "fix({scope}): {summary}"` now
git commit -am '{summary}'
git -C x commit --message="{summary}"
git merge --no-ff x -m "merge(x): {title}"
gh api -X PATCH repos/{owner}/{repo}/pulls/{pr} -f title="{title}"
gh api -X PUT repos/o/r/pulls/5/merge -f commit_title='{title}'
glab api projects/:id/merge_requests -F 'description={body}'
add `--ignore-check "{merge_gate_check}"` so that
--ignore-check {merge_gate_check}
gh issue create --title "Deferred review finding {n} from PR #{pr_number} (review cycle {cycle})" --body "{body}"
git merge --no-ff <agent-branch> -m 'merge(<agent-branch>): agent work' -m "{summary}"
git merge x -m "sync: merge orchestrator updates" && gh pr create --title "{title}"
glab api projects/:id/issues -F title='Deferred review finding {n} from MR !{pr_number} (review cycle {cycle})' -F description="{body}"
gh issue comment {N} --body "{body}"
gh issue comment {N} -b "{body}"
gh issue comment {N} \\\n  --body "{body}"
gh issue comment {N} --body-file - <<'END'
gh issue comment {N} --body "Fix submitted in PR #{pr_number}: {title}"
gh issue comment {N} --body "Agent {branch} committed fix. Ready for orchestrator review. Commit: {sha}"
gh pr comment {pr} --body "{body}"
gh pr comment {pr} -b'{body}'
gh pr review {pr} --approve --body "{body}"
gh pr review {pr} --comment -b "{body}"
gh pr review {pr} --comment -F - <<'END'
gh issue close {N} --comment "{text}"
gh issue close {N} --comment="{text}"
gh issue close {N} -c "{text}"
gh pr close {pr} --delete-branch -c'{text}'
gh pr close {pr} --comment "{text}"
gh issue reopen {N} --comment "{text}"
gh pr reopen {pr} -c "{text}"
glab issue note {N} --message "{text}"
glab issue note {N} -m "{text}"
glab mr note {pr} --message="{text}"
glab mr note {pr} -m'{text}'
glab issue note {N} <<'END'
glab mr note {pr} <<< "{text}"
echo "{text}" | glab issue note {N}
glab mr comment {pr} <<'END'
glab issue comment {N} -m "{text}"
glab mr update {pr} -d"{body}"
gh issue comment {N} --body-file /dev/stdin <<'END'
echo "{text}" | gh issue comment {N} -F /dev/stdin
echo "{text}" | gh pr comment {pr} -F /dev/fd/0
gh api repos/o/r/issues/5/comments -fbody="{body}"
gh api graphql -F query=@q -f body="{body}"
gh api repos/o/r/pulls/5/reviews -f 'comments[][body]={text}'
gh api graphql -f query='mutation{addComment(input:{subjectId:"x",body:"{text}"}){clientMutationId}}'
glab api graphql -f query="mutation{createIssue(input:{title: \\"{title}\\"}){clientMutationId}}"
gh issue -R o/r comment 5 --body "{body}"
gh pr --repo o/r review 5 -b "{body}"
gh issue comment 5 "--body={body}"
gh issue comment 5 '--body={body}'
echo "{text}" | command glab issue note {N}
glab mr merge 5 -ym "{title}"
gh api repos/o/r/issues/5/comments -f "body={body}"
gh api graphql -f query='mutation{addComment(input:{body:<text>}){id}}'
--ignore-check $gate
--ignore-check={gate}
gh api repos/o/r/issues/5/comments --field=body="{body}"
gh api graphql -f query='mutation{addComment(input:{body:{text}}){id}}'
--ignore-check <gate>
glab issue note {N} < <(echo "{text}")
gh issue comment {N} --body-file <(echo "{text}")
gh pr review {pr} -ab "{body}"
gh pr review {pr} -rb"{body}"
gh pr close {pr} -dc "{text}"
glab -R o/r issue note {N} -m "{text}"
glab -R o/r mr note {pr} <<'END'
gh --repo o/r issue comment {N} --body "{body}"
gh --repo o/r issue close {N} -c "{text}"
gh api repos/o/r/issues/5/comments -f body="{body}"
gh api repos/o/r/pulls/5/reviews -f body="{body}"
gh api repos/o/r/commits/{sha}/comments -f body="{body}"
gh api -X PATCH repos/o/r/comments/5 -f body="{body}"
glab api projects/:id/issues/5/notes -f body="{body}"
glab api projects/:id/repository/commits/{sha}/comments -f note="{body}"
EOF
    command printf '%s\n' "git commit -F x" "git commit --amend -F x" "gh pr create --base '{base}' --fill-first --body-file x" \
        "gh pr merge 5 --squash --match-head-commit {head}" "gh pr merge 5 -m --match-head-commit {head}" "--ignore-check '{merge_gate_check}'" \
        "glab api projects/:id/merge_requests -F title=@x -F description=@y" \
        "gh issue comment {N} --body-file x" "gh pr comment {pr} -F x" "gh pr review {pr} --comment --body-file x" \
        "gh pr review {pr} -c -F x" "gh issue close {N} --reason completed" "gh pr close {pr} --delete-branch" "gh pr close {pr} -d --repo o/r" \
        "gh api repos/o/r/commits/{sha}/comments -F body=@x" "gh api graphql -F query=@q -Fbody=@x" \
        "gh api repos/o/r/pulls/5/reviews -F 'comments[][body]=@x'" "gh api graphql -f query='mutation(\$body:String!){addComment(input:{body: \$body}){id}}' -F body=@x" \
        "glab issue note {N} < x" "glab mr close {pr}" 'use `gh issue close {N} --comment`' \
        'never with `git commit -m`' 'never with `git commit --message`' 'never with `glab mr merge -m`' >"$f"
    assert_equals "" "$(unknown_messages "$f")" "the from-file spellings pass"
}

# every_spelling: each verb with each flag that takes text, and each way to name stdin, one
# command per line. No heredoc here: a heredoc fires by itself, so it would hide a lost flag.
every_spelling() {
    local cli noun verb flag cmd
    for cli in gh glab; do
        for noun in pr mr issue; do
            for verb in create new edit update merge accept comment note review close reopen; do
                for flag in --title --body --description --subject --message --squash-message -t -b; do
                    command printf '%s\n' "$cli $noun $verb 5 $flag \"{text}\"" "$cli $noun $verb 5 $flag={text}"
                done
                for flag in "-b'{text}'" '-b"{text}"' '-b{text}' '-b$text' '-b<text>'; do
                    command printf '%s\n' "$cli $noun $verb 5 $flag"
                done
                stdin_spellings "$cli $noun $verb 5"
            done
            for verb in create new edit update merge accept; do
                for flag in '-d {text}' "-d'{text}'" '-d"{text}"' '-d{text}' '-d$text' '-d<text>' '-d={text}'; do
                    command printf '%s\n' "$cli $noun $verb 5 $flag"
                done
            done
            for verb in close reopen; do
                command printf '%s\n' "$cli $noun $verb 5 -c {text}" "$cli $noun $verb 5 --comment={text}"
            done
        done
        stdin_spellings "$cli api x"
        for flag in title body description note commit_title commit_message squash_commit_message merge_commit_message; do
            command printf '%s\n' "$cli api x -f $flag={text}" "$cli api x -f '$flag={text}'" "$cli api x -f \"$flag={text}\""
        done
    done
    for noun in mr issue; do
        for verb in note comment; do command printf '%s\n' "echo {text} | glab $noun $verb 5" "glab $noun $verb 5 -m {text}"; done
    done
    command printf '%s\n' "glab mr merge 5 -m {text}" "glab mr accept 5 -m {text}"
    for cmd in commit merge tag; do
        command printf '%s\n' "git $cmd -m {text}" "git $cmd --message={text}"
        stdin_spellings "git $cmd x"
    done
}

stdin_spellings() {
    local op
    for op in '-F -' '--file=-' '--body-file -' '--input -' '-F title=@-' '-F /dev/stdin' '-F /dev/fd/0' '-F <(echo {text})'; do
        command printf '%s\n' "echo {text} | $1 $op"
    done
}

test_every_spelling_fires() {
    local f="$WORKDIR/every.md"
    # The same commands again, with a flag before the noun and with one after it.
    every_spelling >"$WORKDIR/plain.md"
    command sed -E 's/(gh|glab) /\1 -R o\/r /' "$WORKDIR/plain.md" >"$WORKDIR/before.md"
    command sed -E 's/ (pr|mr|issue) / \1 -R o\/r /' "$WORKDIR/plain.md" >"$WORKDIR/after.md"
    command cat "$WORKDIR/plain.md" "$WORKDIR/before.md" "$WORKDIR/after.md" >"$f"
    assert_equals yes "$([ "$(command grep -c . "$f")" -gt 5000 ] && echo yes)" "the spellings were built"
    message_commands "$f" >"$WORKDIR/fired.md"
    assert_equals "" "$(command diff "$f" "$WORKDIR/fired.md")" "every verb and flag fires"
}

# posting_commands <file>: every command that comments, reviews, closes or reopens, or that
# posts one through the API. A command is a code span or a whole fenced line.
posting_commands() {
    join_continuations "$1" | command awk '
        /^[[:space:]]*(```|~~~)/ { fence = !fence; next }
        {
            # In a fence a backtick is shell, so the line stays whole.
            if (fence) { n = 1; part[1] = $0 } else n = split($0, part, "`")
            for (i = 1; i <= n; i++) {
                c = " " part[i] " "
                gsub(/[[:space:]]+/, " ", c)
                if (c !~ /[^[:alnum:]_](gh|glab) /) continue
                if (c !~ / (pr|mr|issue) (.* )?(comment|note|review|close|reopen) | api .*(comments|notes|reviews|discussions|graphql)/) continue
                sub(/^ /, "", c); sub(/ $/, "", c)
                print c
            }
        }
    '
}

# The scan above looks for bad spellings, and a shell has more of them than it can name. So
# each posting command must also be one of these, whole. Before you add one, check that its
# text is fixed or comes from a file.
KNOWN_POSTS='gh issue comment {N} --body "Fix committed locally (not yet pushed). Commit: {sha}"
gh issue comment {N} --body "Fix merged in PR #{pr_number} after green CI + clean review."
gh issue comment {N} --body "Fix submitted in PR #{pr_number}"
gh issue comment {N} --body "Fix submitted in PR #{pr_number}. CI remediation: {N} fix(es) applied automatically."
gh issue comment {N} --body '"'"'Agent {branch} committed fix. Ready for orchestrator review. Commit: {sha}'"'"'
gh issue comment {N} --body-file .claude/tmp/escalation-comment-{N}.md
gh issue comment {N} --body-file .claude/tmp/plan-comment-{N}.md
gh issue comment {N} --body-file {file}
gh issue create --title "Deferred review finding {n} from PR #{pr_number} (review cycle {cycle})" --body-file .claude/tmp/deferred-finding-{pr_number}-c{cycle}-{n}.md --label "type/{type},severity/{sev},effort/{eff},component/{comp}"
gh pr comment {pr_number} --body-file .claude/tmp/deferred-report-{pr_number}-c{cycle}.md
glab api projects/:id/issues/{N}/notes -F body=@.claude/tmp/escalation-comment-{N}.md
glab api projects/:id/issues/{N}/notes -F body=@.claude/tmp/plan-comment-{N}.md
glab api projects/:id/merge_requests/{pr_number}/notes -F body=@.claude/tmp/deferred-report-{pr_number}-c{cycle}.md
glab issue note {N} --message "Fix committed locally (not yet pushed). Commit: {sha}"
glab issue note {N} --message "Fix submitted in MR !{mr_number}"
glab issue note {N} --message "Fix submitted in MR !{mr_number}. CI remediation: {N} fix(es) applied automatically."
glab issue note {N} --message '"'"'Agent {branch} committed fix. Ready for orchestrator review. Commit: {sha}'"'"'
glab issue note {N} < {file}'

# unlisted_posts <file>: the posting commands that are not in KNOWN_POSTS.
unlisted_posts() {
    posting_commands "$1" | command grep -vxF -e "$KNOWN_POSTS" || true
}

test_every_post_is_known() {
    local path line f="$WORKDIR/post.md"
    while IFS= read -r path; do
        posting_commands "$path" >>"$WORKDIR/posts.md"
        assert_equals "" "$(unlisted_posts "$path")" "${path#"$PLUGINS/"} posts only with known commands"
    done < <(command find "$PLUGINS/workflow" -name '*.md' | LC_ALL=C sort)
    while IFS= read -r line; do
        assert_equals yes "$(command grep -xF -e "$line" "$WORKDIR/posts.md" >/dev/null && echo yes)" "still in use: $line"
    done <<<"$KNOWN_POSTS"
    # Each of these takes its text in a way that the scan does not name, or adds to a known command.
    while IFS= read -r line; do
        command printf '%b\n' "$line" >"$f"
        assert_not_empty "$(unlisted_posts "$f")" "not known: $line"
    done <<'EOF'
gh issue comment {N} $flags
TEXT="{text}"; gh issue comment {N} --body-file "$TEXT"
gh issue comment {N} --body-file {file} && gh pr review {pr} --approve
run `gh pr close {pr} --delete-branch` next
glab mr reopen {pr}
gh issue \\\n  comment {N} --body-file x
gh api repos/o/r/issues/5/comments --input {file}
gh api graphql -F query=@q
glab api projects/:id/merge_requests/5/discussions -F body=@x
```bash\n  gh issue comment {N} --body-file {file} `cmd`\n```
```bash\nx\n```\nrun `gh pr close {pr}` next
EOF
}

run_test test_no_message_is_in_a_command "no workflow recipe puts a message, title or comment in a command"
run_test test_message_scan_fires "the message scan fires on each inline spelling"
run_test test_every_post_is_known "every command that posts a comment or review is a known one"
run_test test_every_spelling_fires "every verb fires with every text flag and stdin spelling"

generate_report
