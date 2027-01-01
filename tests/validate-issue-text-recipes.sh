#!/usr/bin/env bash
# Issue titles and bodies stay out of shell commands (#1849).
#
# Four instruction files tell an agent how to create or edit an issue. The title
# and body often come from code, logs or review findings, so a backtick, `$(...)`
# or quote in them can run as shell. Each file must have the agent write that text
# to files and pass the paths. Three checks per file, because each has a gap:
#
#   inline_text    a flag or field that takes the text itself (`--title "..."`,
#                  `-b x`, `title=x`), anywhere in the file
#   placeholders   a `{...}` or `<...>` token in a command that is not on the
#                  allowlist, so a new spelling such as a heredoc is caught too
#   pins           the from-file recipe is present, so an empty file cannot pass
#
# ship-issue/deferred-findings.md has its own pins in validate-shared-tmp-body.sh.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGINS="$SCRIPT_DIR/../plugins"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=tests/lib/md-command-scan.sh
source "$SCRIPT_DIR/lib/md-command-scan.sh"

test_suite "issue titles and bodies stay out of shell commands (#1849)"

WORKDIR="$(command mktemp -d)"
trap 'command rm -rf "$WORKDIR"' EXIT

FILES="workflow/skills/file-issue/SKILL.md
workflow/agents/issue-filer.md
review-audit/agents/issue-writer.md
review-audit/skills/codebase-audit/issue-templates.md"

# Paths, numbers and label names. None of them carries issue text. `{search_path}`
# is a finding's path after shellSafeSearch; a raw path token must not come back.
ALLOWED='{dir}
{host}
{owner}
{repo}
{N}
{label}
{labels}
{type}
{sev}
{eff}
{comp}
{scanner}
{severity}
{effort}
{audit label}
{search_path}
<name>
<label>
<category-label>'

# join_continuations <file>: the file, with each `\` continuation on one line.
join_continuations() {
    command awk '
        { line = line $0 }
        /\\$/ { sub(/\\$/, " ", line); next }
        { print line; line = "" }
        END { if (line != "") print line }
    ' "$1"
}

# inline_text <file>: every command line, with `\` continuations joined, that takes
# issue text as an argument. A short flag counts only on a gh/glab issue command,
# because `mktemp -d` is fine.
inline_text() {
    join_continuations "$1" | command awk '
        /(^|[^[:alnum:]_-])--(title|body|description|message)([^[:alnum:]_-]|$)/ { print; next }
        /(^|[^[:alnum:]_])(title|body|description|message)=([^@]|$)/ { print; next }
        /(gh|glab) (issue|pr|mr) / && /[[:space:]]-[tbdm]([^[:alnum:]_-]|$)/ { print }
    '
}

# unknown_placeholders <file>: the command tokens that are not on the allowlist.
# `${CLAUDE_PLUGIN_ROOT}` is dropped first; any other `$` or backtick is listed.
unknown_placeholders() {
    local copy="$WORKDIR/scan.md"
    command sed 's/[$]{CLAUDE_PLUGIN_ROOT}//g' "$1" >"$copy"
    {
        fence_placeholders "$copy" 'text|json|markdown' | split_tokens
        inline_placeholders "$copy" | split_tokens
    } | command grep -vxF -e "$ALLOWED" | LC_ALL=C sort -u
}

# split_tokens: one token per line. A token may hold a space (`{audit label}`), so
# splitting on spaces would cut it.
split_tokens() {
    { command grep -oE '[{][^}]*[}]|<[^>]*>|[$`]' || true; }
}

# data_fence_commands <file>: lines in a `json` or `markdown` fence that name `gh` or
# `glab` as a word. The placeholder scan skips those fences, so a command may not hide
# in one. The sample error text "gh api failed: ..." is the one exception.
data_fence_commands() {
    command awk '
        /^[[:space:]]*```/ {
            infence = !infence
            data = (infence && $0 ~ /```(json|markdown)[[:space:]]*$/)
            next
        }
        data && !/gh api failed: / && /(^|[^[:alnum:]_])(gh|glab)([[:space:]]|$)/ { print }
    ' "$1"
}

# unread_fences <file>: the fence lines that no scan here reads, such as `~~~` or a
# longer or differently tagged fence. awk, because an empty ERE alternative is an
# error in BSD grep, and an error here would read as "none".
unread_fences() {
    fence_markers "$1" | command tr ' ' '\n' |
        command awk '$0 != "" && $0 !~ /^```(bash|json|markdown|text)?$/ { print }'
}

has_fixed() {
    if command grep -F -- "$2" "$1" >/dev/null 2>&1; then echo yes; else echo no; fi
}

test_live_files_take_no_inline_text() {
    local f path
    while IFS= read -r f; do
        path="$PLUGINS/$f"
        assert_equals "yes" "$([ -s "$path" ] && echo yes)" "$f exists"
        assert_equals "" "$(inline_text "$path")" "$f passes no title or body as an argument"
        assert_equals "" "$(unknown_placeholders "$path")" \
            "$f commands take only paths, numbers and label names"
        assert_equals "" "$(unread_fences "$path")" \
            "$f uses only the fences the scan reads"
        assert_equals "" "$(bare_commands "$path")" \
            "$f has no gh/glab command outside a fence or code span"
        assert_equals "" "$(data_fence_commands "$path")" \
            "$f has no gh/glab command in a json or markdown fence"
    done <<EOF
$FILES
EOF
}

test_live_files_post_from_files() {
    local f path
    while IFS= read -r f; do
        path="$PLUGINS/$f"
        assert_equals "yes" "$(has_fixed "$path" 'mktemp -d .claude/tmp/issue-text.XXXXXX')" \
            "$f makes a new directory for each issue"
        assert_equals "yes" "$(has_fixed "$path" 'gh api repos/{owner}/{repo}/issues --hostname {host} \')" \
            "$f creates the GitHub issue on the repo's own host"
        assert_equals "yes" "$(has_fixed "$path" '  -F title=@{dir}/title.txt -F body=@{dir}/body.md \')" \
            "$f creates the GitHub issue from files"
        assert_equals "yes" "$(has_fixed "$path" 'glab api projects/:id/issues -F title=@{dir}/title.txt -F description=@{dir}/body.md')" \
            "$f creates the GitLab issue from files"
    done <<EOF
$FILES
EOF
    local si="$PLUGINS/workflow/skills/file-issue/SKILL.md" f
    assert_equals "yes" "$(has_fixed "$si" 'gh issue edit {N} --add-label "{labels}" --body-file {dir}/body.md')" \
        "file-issue updates a GitHub body from a file"
    assert_equals "yes" "$(has_fixed "$si" 'glab api -X PUT projects/:id/issues/{N} -F description=@{dir}/body.md')" \
        "file-issue updates a GitLab body from a file"
    assert_equals "yes" "$(has_fixed "$PLUGINS/workflow/agents/issue-filer.md" 'premise-check.sh exists --title-file {dir}/title.txt')" \
        "issue-filer checks for duplicates from the title file"
    # A write can fail, so the ignore rule must exist before the text it hides.
    for f in $FILES; do
        assert_equals "yes" "$(has_fixed "$PLUGINS/$f" 'write `*` to `{dir}/.gitignore` first')" \
            "$f writes .gitignore before the title and body"
    done
    # GitLab runs a description line that starts with `/` as a quick action (#1888).
    for f in $FILES; do
        assert_equals "yes" "$(has_fixed "$PLUGINS/$f" \
            '**On GitLab, put `>` and a space before every body line that starts with `/`')" \
            "$f keeps GitLab quick actions out of the body"
    done
    assert_equals "yes" "$(has_fixed "$PLUGINS/review-audit/skills/codebase-audit/issue-templates.md" \
        'GitLab, a comment line that starts with `/` needs the same `>` and a space')" \
        "issue-templates.md keeps GitLab quick actions out of a comment too"
    # The placeholder allowlist trusts label tokens, so each file must state the check
    # and its action. An action is pinned per source line, because has_fixed is grep -F.
    local pin
    while IFS='|' read -r f pin; do
        assert_equals "yes" "$(has_fixed "$PLUGINS/$f" "$pin")" \
            "$f states the label rule: $pin"
    done <<'EOF'
workflow/skills/file-issue/SKILL.md|A label may hold only letters,
workflow/skills/file-issue/SKILL.md|If one has any other character, run no command with it: ask the
workflow/skills/file-issue/SKILL.md|This covers the Update workflow too.
workflow/skills/file-issue/SKILL.md|from the issue body, then check every label as in
workflow/agents/issue-filer.md|A label may hold only letters, digits and `_./:-`. If one has any other character,
workflow/agents/issue-filer.md|return `action: "error"` and put it in no command.
review-audit/skills/codebase-audit/issue-templates.md|A label may hold only letters, digits and `_./:-`. If one has any other character, run
review-audit/skills/codebase-audit/issue-templates.md|no command here or under § Duplicate Detection for that issue, and report the label as
review-audit/agents/issue-writer.md|**Check the labels and `search_path`**: each label may hold only letters, digits
review-audit/agents/issue-writer.md|and `_./:-`, and `search_path` only those and spaces. If one has any other
review-audit/agents/issue-writer.md|character, return `action: "error"` and put none of them in a command.
EOF
    f="$PLUGINS/review-audit/agents/issue-writer.md"
    assert_equals "yes" "$(has_fixed "$f" 'is the `audit/*` entry of `labels`, never built from `category`')" \
        "issue-writer creates only the checked label"
    for f in workflow/agents/issue-filer.md review-audit/agents/issue-writer.md; do
        assert_equals "yes" "$(has_fixed "$PLUGINS/$f" 'If the issue was created, empty `{dir}/body.md` with')" \
            "$f empties the body file after a create"
    done
    # The agent preloads the skill, whose cleanup step the bash-guard hook denies it.
    assert_equals "yes" "$(has_fixed "$si" 'A subagent skips')" \
        "file-issue tells a subagent to skip the rm"
}

# The planning recipes check a title before anything is filed (#1890). They create no
# issue, so they are not in FILES.
test_premise_titles_come_from_a_file() {
    local f path
    for f in escalation-protocol.md plan-sizing.md; do
        path="$PLUGINS/workflow/skills/next-issue/$f"
        assert_equals "" "$(inline_text "$path" | command grep -e --title || true)" \
            "$f passes no title as an argument"
        assert_equals "yes" "$(has_fixed "$path" \
            '<skill-base-dir>/../../scripts/premise-check.sh exists --title-file .claude/tmp/premise-title.txt')" \
            "$f checks the title from a file"
        assert_equals "yes" "$(has_fixed "$path" 'ith the `Write` tool')" \
            "$f writes that file with the Write tool"
    done
}

# comment_commands <file>: every command that posts an issue comment, unindented, with
# continuations joined so a split command is still seen.
comment_commands() {
    join_continuations "$1" | command awk '
        /(gh|glab) issue (comment|note)/ || /(gh|glab) api .*\/(comments|notes)/ {
            sub(/^[[:space:]]+/, ""); print
        }
    '
}

# notify_commands <file>: the same, for every command that runs the feed hook.
notify_commands() {
    join_continuations "$1" | command awk '
        /hooks\/golem-notify\.sh/ { sub(/^[[:space:]]+/, ""); print }
    '
}

# scratch_commands <file>: every line, continuations joined, that names a scratch file
# other than as a bare code span in prose. Fences are not parsed, so none can hide one.
scratch_commands() {
    join_continuations "$1" | command sed -E 's/`[.]claude\/tmp\/[^` ]*`//g' | command awk '
        /(plan-comment|escalation-comment|escalation-notify|dead-end-notify|premise-title|ship-(commit|body|title))[-.]/ {
            sub(/^[[:space:]]+/, ""); print
        }
    '
}

# comment_recipes <body-file>: the only comment commands a planning recipe may hold.
comment_recipes() {
    command printf '%s\n' "gh issue comment {N} --body-file $1" \
        "glab api projects/:id/issues/{N}/notes -F body=@$1"
}

# A plan or an escalation can quote the issue, and often holds backticks (#1915).
# Comparing whole lines also catches a heredoc or `$(cat ...)`, which inline_text misses.
test_planning_comments_come_from_a_file() {
    local f body write path
    while IFS='|' read -r f body write; do
        path="$PLUGINS/workflow/skills/next-issue/$f"
        assert_equals "" "$(inline_text "$path")" "$f passes no comment text as an argument"
        assert_equals "$(comment_recipes "$body")" "$(comment_commands "$path")" \
            "$f posts its comment only from $body"
        assert_equals "yes" "$(has_fixed "$path" "With the \`Write\` tool, $write to \`$body\`")" \
            "$f writes $body with the Write tool"
        assert_equals "yes" "$(has_fixed "$path" 'If `.claude/tmp/.gitignore` does not exist, `Write` it')" \
            "$f ignores the scratch directory before writing to it"
        # Joined onto one line, because the sentence wraps.
        command tr -s ' \n' ' ' <"$path" >"$WORKDIR/joined.md"
        assert_equals "yes" "$(has_fixed "$WORKDIR/joined.md" \
            'put `>` and a space before every line that starts with `/`')" \
            "$f keeps GitLab quick actions out of the comment"
    done <<'EOF'
phase2-plan.md|.claude/tmp/plan-comment-{N}.md|write the plan
escalation-protocol.md|.claude/tmp/escalation-comment-{N}.md|write it
EOF
}

# The feed line carries the one-line decision, so it has the same risk (#1915).
NOTIFY_RECIPE='<skill-base-dir>/../../hooks/golem-notify.sh < .claude/tmp/escalation-notify-{N}.json'
test_escalation_feed_line_comes_from_a_file() {
    local path="$PLUGINS/workflow/skills/next-issue/escalation-protocol.md" f="$WORKDIR/notify.md"
    assert_equals "$NOTIFY_RECIPE" "$(notify_commands "$path")" \
        "the feed hook reads its payload only from a file"
    command tr -s ' \n' ' ' <"$path" >"$WORKDIR/joined.md"
    assert_equals "yes" "$(has_fixed "$WORKDIR/joined.md" \
        'Then `Write` this one line to `.claude/tmp/escalation-notify-{N}.json`')" \
        "the recipe writes the payload with the Write tool"
    assert_equals "yes" "$(has_fixed "$WORKDIR/joined.md" 'Put no `"` or `\` in the decision')" \
        "the recipe bans the characters that would break the JSON"
    assert_equals "yes" "$(has_fixed "$path" '{"message":"ESCALATION: [{GATE_ID}] ')" \
        "the payload keeps the prefix and the gate id that its readers parse"
    assert_equals "yes" "$(has_fixed "$WORKDIR/joined.md" \
        "issue comment posted with step 3's from-file recipe")" "the L4 path uses the from-file recipe"
    assert_equals "yes" "$(has_fixed "$WORKDIR/joined.md" \
        'using the from-file recipes in steps 2 and 3 above')" "a dead-end uses the from-file recipes"
    command printf '%s\n' "  printf '%s' '{\"message\":\"ESCALATION: <one-line decision>\"}' \\" \
        '    | <skill-base-dir>/../../hooks/golem-notify.sh' >"$f"
    assert_contains "$(notify_commands "$f")" "<one-line decision>" \
        "the check sees the old piped spelling"
}

# A check name comes from the branch under test, so the CI dead-end has the same risk (#1949).
DEAD_END_RECIPE='<skill-base-dir>/../../hooks/golem-notify.sh < .claude/tmp/dead-end-notify-{N}.json'
test_ci_dead_end_comes_from_a_file() {
    local path="$PLUGINS/workflow/skills/ship-issue/ci-monitor-protocol.md" f="$WORKDIR/dead-end.md"
    assert_equals "$DEAD_END_RECIPE" "$(notify_commands "$path")" \
        "the feed hook reads the dead-end only from a file"
    assert_equals "$DEAD_END_RECIPE
rm -f .claude/tmp/dead-end-notify-{N}.json" "$(scratch_commands "$path")" \
        "ci-monitor-protocol.md only sends and removes its scratch file"
    assert_equals '{"message":"DEAD-END: CI check {check} red after ci-fixer cap — see summary"}' \
        "$(command grep -F '{check}' "$path" | command sed 's/^ *//')" \
        "the check name appears only in the payload"
    command tr -s ' \n' ' ' <"$path" >"$WORKDIR/joined.md"
    assert_equals "yes" "$(has_fixed "$WORKDIR/joined.md" \
        'Then `Write` this one line to `.claude/tmp/dead-end-notify-{N}.json`')" \
        "the recipe writes the payload with the Write tool"
    assert_equals "yes" "$(has_fixed "$WORKDIR/joined.md" 'If `.claude/tmp/.gitignore` does not exist, `Write` it')" \
        "the recipe ignores the scratch directory before writing to it"
    assert_equals "yes" "$(has_fixed "$WORKDIR/joined.md" 'write each `"` as `\"`, each `\` as `\\`, and each tab or other control character as a space')" \
        "the recipe escapes the characters that would break the JSON"
    command printf '%s\n' "  printf '%s' '{\"message\":\"DEAD-END: CI check {check} red\"}' \\" \
        '    | <skill-base-dir>/../../hooks/golem-notify.sh' >"$f"
    assert_contains "$(notify_commands "$f")" "{check}" "the check sees the old piped spelling"
}

# feed_commands <file>: its feed commands. A code span that holds only the hook's path
# is a prose mention, so it is dropped; a span with a space in it is a command.
feed_commands() {
    local copy="$WORKDIR/feed-copy.md"
    command sed 's/`[^` ]*golem-notify[.]sh`//g' "$1" >"$copy"
    notify_commands "$copy"
}

# Every feed command in the plugin must be one of these. An exact list, because a
# pattern for unsafe ones misses spellings (#1949). The review dead-end is piped, and
# is safe because {cap} is a number.
REVIEW_DEAD_END="printf '%s' '{\"message\":\"DEAD-END: review still blocking after {cap} cycles — see summary\"}'    | <skill-base-dir>/../../hooks/golem-notify.sh"
test_every_feed_command_is_known() {
    local f="$WORKDIR/feed-cmd.md" path all="" known line
    known="$(command printf '%s\n' "$NOTIFY_RECIPE" "$DEAD_END_RECIPE" "$REVIEW_DEAD_END" | LC_ALL=C sort)"
    while IFS= read -r path; do
        all="$all$(feed_commands "$path")
"
    done <<EOF
$(command grep -rlF --include='*.md' 'hooks/golem-notify.sh' "$PLUGINS/workflow")
EOF
    assert_equals "$known" "$(command printf '%s' "$all" | command sed '/^$/d' | LC_ALL=C sort)" \
        "the workflow plugin holds only the three known feed commands"
    # Each unsafe spelling must be reported as a command that is not on the list.
    while IFS= read -r line; do
        command printf '%b\n' "$line" >"$f"
        assert_not_empty "$(feed_commands "$f" | command grep -vxF -e "$known" || true)" "fires on: $line"
    done <<'EOF'
printf '%s' '{"message":"DEAD-END: {check}"}' \\\n  | <skill-base-dir>/../../hooks/golem-notify.sh
printf '%s' '{"message":"DEAD-END: {check}"}' |\n  <skill-base-dir>/../../hooks/golem-notify.sh
<skill-base-dir>/../../hooks/golem-notify.sh <<'END'\n{"message":"DEAD-END: {check}"}\nEND
run `printf '%s' '{"message":"{job.name2}"}' | <skill-base-dir>/../../hooks/golem-notify.sh` now
EOF
    command printf '%s\n' 'the hook (`.claude/hooks/golem-notify.sh`) classifies it' >"$f"
    assert_equals "" "$(feed_commands "$f")" "a prose mention is not a command"
}

# The pins above do not prove the template is valid JSON, and the hook reports broken JSON
# as a plain permission gate. So fill it in and send it through the real hook.
# send_feed_payload <json>: the feed line the hook writes for it. `env -i` keeps a live
# golem's settings out.
send_feed_payload() {
    local dir
    dir="$(command mktemp -d "$WORKDIR/feed.XXXXXX")"
    command printf '%s\n' "$1" >"$dir/payload.json"
    (
        cd "$dir" || exit 1
        command env -i PATH="$PATH" HOME="$dir" git init -q
        command env -i PATH="$PATH" HOME="$dir" GOLEM_ID=golem-7 \
            "$BASH" "$PLUGINS/workflow/hooks/golem-notify.sh" <payload.json
    ) >/dev/null 2>&1
    command cat "$dir/.worktrees/.status/feed.jsonl" 2>/dev/null
}

test_escalation_payload_reaches_the_feed() {
    local path="$PLUGINS/workflow/skills/next-issue/escalation-protocol.md" payload quoted line
    local decision="don't use \`x\` or \$(y)"
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (the hook only rejects broken JSON with jq)"
        return 0
    fi
    payload="$(command grep '^ *{"message":' "$path" | command sed 's/^ *//')"
    payload="${payload/"{GATE_ID}"/golem-7-gate}"
    quoted="${payload/"<one-line decision>"/rename \"x\"}"
    payload="${payload/"<one-line decision>"/$decision}"
    line="$(send_feed_payload "$payload")"
    assert_equals "escalation" "$(command printf '%s' "$line" | command jq -r .event)" \
        "the hook reads the template as an escalation"
    assert_equals "ESCALATION: [golem-7-gate] $decision — see issue comment" \
        "$(command printf '%s' "$line" | command jq -r .message)" "the id and the decision arrive unchanged"
    line="$(send_feed_payload "${payload%?}")"
    assert_equals "gate" "$(command printf '%s' "$line" | command jq -r .event)" \
        "a template without its closing brace is seen to fail"
    assert_contains "$quoted" 'rename "x"' "the decision holds a quote"
    line="$(send_feed_payload "$quoted")"
    assert_equals "gate" "$(command printf '%s' "$line" | command jq -r .event)" \
        "a quote in the decision loses the escalation, which is why the recipe bans it"
}

test_ci_dead_end_payload_reaches_the_feed() {
    local path="$PLUGINS/workflow/skills/ship-issue/ci-monitor-protocol.md" template name escaped line
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (the hook only rejects broken JSON with jq)"
        return 0
    fi
    template="$(command grep '^ *{"message":' "$path" | command sed 's/^ *//')"
    name="it's \"x\" \\ \$(y)"
    # The recipe's own rule: `\` as `\\` and `"` as `\"`.
    escaped="$(command printf '%s' "$name" | command sed 's/[\\"]/\\&/g')"
    line="$(send_feed_payload "${template%%"{check}"*}$escaped${template#*"{check}"}")"
    assert_equals "dead-end" "$(command printf '%s' "$line" | command jq -r .event)" \
        "the hook reads the template as a dead-end"
    assert_equals "DEAD-END: CI check $name red after ci-fixer cap — see summary" \
        "$(command printf '%s' "$line" | command jq -r .message)" "the check name arrives unchanged"
    line="$(send_feed_payload "${template%%"{check}"*}$name${template#*"{check}"}")"
    assert_equals "gate" "$(command printf '%s' "$line" | command jq -r .event)" \
        "an unescaped name loses the dead-end, which is why the recipe escapes it"
    # A tab is the control character a name is most likely to hold; the recipe writes a space.
    for name in "a b:dead-end" "a$(command printf '\t')b:gate"; do
        line="$(send_feed_payload "${template%%"{check}"*}${name%:*}${template#*"{check}"}")"
        assert_equals "${name##*:}" "$(command printf '%s' "$line" | command jq -r .event)" \
            "a raw tab loses the dead-end and a space keeps it"
    done
}

# message_commands <file>: every command, continuations joined, that puts a commit message
# or a PR or MR title or body in the command itself, or a gate name outside single quotes
# (#1954). `git commit -F` and `-F title=@file` pass, and so does a mention of a bare flag.
message_commands() { join_continuations "$1" | message_scan; }
message_scan() {
    command awk '
        { sub(/^[[:space:]]+/, ""); hit = 0 }
        /git (.* )?(commit|merge|tag) / && /[[:space:]](-[a-zA-Z]*m|--message)[[:space:]=]*[^`[:space:]]/ { hit = 1 }
        /(gh|glab) (pr|mr|issue) (create|new|edit|update|merge|accept) / {
            if ($0 ~ /[[:space:]](-[tbd]|--title|--body|--description|--subject|--message|--squash-message)[[:space:]=]/) hit = 1
            if ($0 ~ /[[:space:]]-[tbd][\047"{<$]/) hit = 1
        }
        # Text on stdin comes from a heredoc or a pipe in the same command.
        /git (.* )?(commit|merge|tag) |(gh|glab) (pr|mr|issue) (create|new|edit|update|merge|accept) |(gh|glab) api / {
            if ($0 ~ /([[:space:]](-F|--file|--body-file|--input)[[:space:]=]*|=@)-([[:space:]`]|$)/) hit = 1
        }
        # For gh, -m is --merge.
        /glab mr (merge|accept) / && /[[:space:]]-m[[:space:]=]*[^`[:space:]]/ { hit = 1 }
        /(gh|glab) api .*\/(pulls|merge_requests|issues)/ && /[[:space:]=\047"](title|body|description|commit_title|commit_message|squash_commit_message|merge_commit_message)=([^@]|$)/ { hit = 1 }
        /--ignore-check[[:space:]=]+[{"<$]/ { hit = 1 }
        hit { print }
    '
}

# The only messages that a command may hold: each is fixed, apart from numbers and the name
# of an agent branch.
KNOWN_MESSAGES=' --title "Deferred review finding {n} from PR #{pr_number} (review cycle {cycle})"
 -F title='"'"'Deferred review finding {n} from MR !{pr_number} (review cycle {cycle})'"'"'
 -m "sync: merge orchestrator updates"
 -m '"'"'merge(<agent-branch>): agent work'"'"'
 -m '"'"'sync: merge orchestrator updates'"'"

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
EOF
    command printf '%s\n' "git commit -F x" "git commit --amend -F x" "gh pr create --base '{base}' --fill-first --body-file x" \
        "gh pr merge 5 --squash --match-head-commit {head}" "gh pr merge 5 -m --match-head-commit {head}" "--ignore-check '{merge_gate_check}'" \
        "glab api projects/:id/merge_requests -F title=@x -F description=@y" \
        'never with `-m`' >"$f"
    assert_equals "" "$(unknown_messages "$f")" "the from-file spellings pass"
}

SHIP="$PLUGINS/workflow/skills/ship-issue"
# ship_recipe <file> <prefix>: the one recipe in that file that starts with <prefix>.
ship_recipe() {
    join_continuations "$SHIP/$1" | command awk -v p="$2" '
        { sub(/^[[:space:]]+/, "") }
        index($0, p) == 1 { print }
    '
}

test_ship_text_comes_from_files() {
    local f="$SHIP/message-files.md"
    assert_equals "gh pr create --base '{base}' --fill-first --body-file .claude/tmp/ship-body-{N}.md" \
        "$(ship_recipe execute-protocol.md 'gh pr create')" "the PR is opened from the commit and a file"
    assert_equals "glab api projects/:id/merge_requests -F title=@.claude/tmp/ship-title-{N}.txt -F description=@.claude/tmp/ship-body-{N}.md -f source_branch='{branch}' -f target_branch='{base}'" \
        "$(ship_recipe execute-protocol.md 'glab api projects/:id/merge_requests' | command tr -s ' ')" \
        "the MR is opened from files"
    assert_equals "git commit -F .claude/tmp/ship-commit-{N}.txt" \
        "$(ship_recipe message-files.md 'git commit -F')" "the commit message comes from a file"
    assert_equals "git commit --amend -F .claude/tmp/ship-commit-{N}.txt" \
        "$(ship_recipe message-files.md 'git commit --amend')" "and so does an amended one"
    assert_equals yes "$(has_fixed "$f" 'With the `Write` tool, write the text to its file')" \
        "message-files.md writes the files with the Write tool"
    assert_equals yes "$(has_fixed "$f" 'If `.claude/tmp/.gitignore` does not exist, `Write` it')" \
        "message-files.md ignores the scratch directory first"
    assert_equals yes "$(has_fixed "$f" '**On GitLab, put `>` and a space before every body line that starts with `/`.**')" \
        "message-files.md keeps GitLab quick actions out of the body"
    assert_equals yes "$(has_fixed "$SHIP/ci-monitor-protocol.md" "add \`--ignore-check '{merge_gate_check}'\`")" \
        "the gate name is in single quotes"
    for f in execute-protocol.md ci-monitor-protocol.md ci-review-protocol.md; do
        assert_equals yes "$(has_fixed "$SHIP/$f" 'message-files.md')" "$f points at the rule"
    done
}

# Run the recipes as written, in a real repo, with a title that runs a command in the old
# form. The stub CLI finds the title as the real one does: from a file, or from the
# first commit for --fill-first.
test_ship_recipes_keep_the_title() {
    local dir cmd out n=0
    # shellcheck disable=SC2016  # the text is the point
    local name='`touch PWNED` $(touch PWNED) $HOME it'\''s "q" \ end'
    dir="$(command mktemp -d "$WORKDIR/ship.XXXXXX")"
    command mkdir -p "$dir/bin" "$dir/.claude/tmp"
    command cat >"$dir/bin/gh" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do
    case "$a" in
        --fill-first) git log --reverse --format=%s | sed -n 1p ;;
        title=@*) cat "${a#title=@}" ;;
    esac
done
STUB
    command chmod +x "$dir/bin/gh"
    command cp "$dir/bin/gh" "$dir/bin/glab"
    command printf 'fix(x): %s\n\nCloses #7\n' "$name" >"$dir/.claude/tmp/ship-commit-7.txt"
    command printf 'fix(x): %s' "$name" >"$dir/.claude/tmp/ship-title-7.txt"
    command printf 'body\n' >"$dir/.claude/tmp/ship-body-7.md"
    # in_repo <command>: run it there, with none of the caller's git settings.
    in_repo() {
        (cd "$dir" && command env -i PATH="$dir/bin:$PATH" HOME="$dir" GIT_CONFIG_NOSYSTEM=1 \
            GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
            "$BASH" -c "$1" 2>&1)
    }
    in_repo 'git init -q && git add bin' >/dev/null
    in_repo 'git commit -q -m old' >/dev/null
    in_repo "$(ship_recipe message-files.md 'git commit --amend' | command sed 's/{N}/7/g')" >/dev/null
    assert_equals "fix(x): $name" "$(in_repo 'git log --format=%s')" "an amended subject is unchanged"
    in_repo 'git update-ref -d HEAD' >/dev/null
    in_repo "$(ship_recipe message-files.md 'git commit -F' | command sed 's/{N}/7/g')" >/dev/null
    in_repo 'git commit -q --allow-empty -m later' >/dev/null
    while IFS= read -r cmd; do
        n=$((n + 1))
        out="$(in_repo "$cmd")"
        assert_equals "fix(x): $name" "$out" "the title is unchanged: ${cmd%% -F*}"
    done < <({
        ship_recipe execute-protocol.md 'gh pr create'
        ship_recipe execute-protocol.md 'glab api projects/:id/merge_requests'
        ship_recipe message-files.md 'gh api -X PATCH'
        ship_recipe message-files.md 'glab api -X PUT'
    } | command sed 's/{N}/7/g; s/{base}/main/g; s/{branch}/b/g; s/{pr}/5/g; s/{host}/h/g')
    assert_equals 4 "$n" "all four recipes ran"
    assert_equals no "$([ -e "$dir/PWNED" ] && echo yes || echo no)" "nothing in the title ran"
    in_repo "gh pr create --title \"fix(x): $name\"" >/dev/null
    assert_equals yes "$([ -e "$dir/PWNED" ] && echo yes || echo no)" "the old form runs the title"
}

# Posting from a file is no help if the shell built that file. The only commands that may
# name one read it or remove it.
test_scratch_files_are_not_written_by_the_shell() {
    local dir="$PLUGINS/workflow/skills/next-issue" f="$WORKDIR/scratch.md" want line
    local plan='.claude/tmp/plan-comment-{N}.md' esc='.claude/tmp/escalation-comment-{N}.md'
    local title='<skill-base-dir>/../../scripts/premise-check.sh exists --title-file .claude/tmp/premise-title.txt'
    want="$(comment_recipes "$plan" && echo "rm -f $plan")"
    assert_equals "$want" "$(scratch_commands "$dir/phase2-plan.md")" \
        "phase2-plan.md only posts and removes its scratch file"
    assert_equals "$(
        command printf '%s\n' "$title" 'rm -f .claude/tmp/premise-title.txt' \
            "$NOTIFY_RECIPE" 'rm -f .claude/tmp/escalation-notify-{N}.json'
        comment_recipes "$esc" && echo "rm -f $esc"
    )" "$(scratch_commands "$dir/escalation-protocol.md")" \
        "escalation-protocol.md only checks, sends, posts and removes its scratch files"
    assert_equals "\`$title\`." "$(scratch_commands "$dir/plan-sizing.md")" \
        "plan-sizing.md only checks its scratch file"
    assert_equals "$(
        ship_recipe message-files.md 'git commit'
        ship_recipe message-files.md 'gh api'
        ship_recipe message-files.md 'glab api'
        command printf '%s\n' 'rm -f .claude/tmp/ship-commit-{N}.txt .claude/tmp/ship-body-{N}.md .claude/tmp/ship-title-{N}.txt'
    )" "$(scratch_commands "$SHIP/message-files.md")" \
        "message-files.md only reads and removes its scratch files"
    assert_equals "$(
        ship_recipe execute-protocol.md 'gh pr create'
        ship_recipe execute-protocol.md 'glab api projects/:id/merge_requests'
    )" "$(scratch_commands "$SHIP/execute-protocol.md")" \
        "execute-protocol.md only reads the ship files"
    while IFS= read -r line; do
        command printf '%s\n' "$line" >"$f"
        assert_equals "$line" "$(scratch_commands "$f")" "fires on: $line"
    done <<'EOF'
printf '%s' '{"message":"<one-line decision>"}' > .claude/tmp/escalation-notify-{N}.json
printf '%s' '{"message":"DEAD-END: {check}"}' > .claude/tmp/dead-end-notify-{N}.json
cat > .claude/tmp/plan-comment-{N}.md <<'END'
echo "..." | tee .claude/tmp/escalation-comment-{N}.md
printf '%s' '<title>' > .claude/tmp/premise-title.txt
printf '%s' "{title}" > .claude/tmp/ship-title-{N}.txt
cat > .claude/tmp/ship-commit-{N}.txt <<END
echo "{body}" | tee .claude/tmp/ship-body-{N}.md
run `printf '%s' '...' > .claude/tmp/plan-comment-{N}.md` first
EOF
    command printf '%s\n' "printf '%s' '...' \\" '  > .claude/tmp/plan-comment-{N}.md' >"$f"
    assert_contains "$(scratch_commands "$f")" "printf" "fires on a command split over two lines"
}

# Add each inline spelling to the recipe. The comparison must see it.
test_planning_comment_check_fires() {
    local f="$WORKDIR/comment.md" want line
    want="$(comment_recipes x.md)"
    comment_recipes x.md | command sed 's/^/     /' >"$f"
    assert_equals "$want" "$(comment_commands "$f")" "the from-file recipes pass"
    while IFS= read -r line; do
        {
            comment_recipes x.md
            command printf '%s\n' "$line"
        } >"$f"
        assert_equals "differs" "$([ "$want" = "$(comment_commands "$f")" ] || echo differs)" \
            "fires on: $line"
    done <<'EOF'
gh issue comment {N} --body "..."      # GitHub
glab issue note {N} --message "..."    # GitLab
reading the issue can match it to the feed line (`gh issue comment {N}
gh issue comment {N} --body-file - <<'END'
gh issue comment {N} --body-file x.md --body "$(cat x.md)"
gh api repos/{owner}/{repo}/issues/{N}/comments -f body="..."
glab api projects/:id/issues/{N}/notes -f body="..."
EOF
    {
        comment_recipes x.md
        command printf '%s\n' 'gh api \' '  repos/{owner}/{repo}/issues/{N}/comments -F body=@other.md'
    } >"$f"
    assert_equals "differs" "$([ "$want" = "$(comment_commands "$f")" ] || echo differs)" \
        "fires on a command split over two lines"
}

# Without the Write tool the agent could only build the files through the shell.
test_agents_can_write_the_files() {
    local f
    for f in workflow/agents/issue-filer.md review-audit/agents/issue-writer.md; do
        assert_equals "yes" "$(command awk '/^tools:.*[ ,]Write(,|$)/ { r = "yes" } END { print r }' "$PLUGINS/$f")" \
            "$f is granted Write"
    done
}

# guard_decision <agent> <command>: what the bash-guard hook says to that subagent.
guard_decision() {
    command jq -cn --arg t "$1" --arg c "$2" \
        '{tool_name:"Bash",agent_id:"a1",agent_type:$t,tool_input:{command:$c}}' |
        "$BASH" "$PLUGINS/workflow/hooks/bash-guard.sh" 2>/dev/null |
        command jq -rs '.[0].hookSpecificOutput.permissionDecision // "allow"'
}

# bash_fences <file>: the text of every `bash` fence.
bash_fences() {
    command awk '
        /^[[:space:]]*```/ { on = (!on && $0 ~ /```bash[[:space:]]*$/); next }
        on { sub(/^[[:space:]]+/, ""); print }
    ' "$1"
}

# A recipe the hook denies never runs: both agents were once told to `rm` their
# files, which the hook blocks for every subagent outside /tmp.
test_guard_allows_the_agent_recipes() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available"
        return 0
    fi
    local agent f cmds
    for agent in workflow:issue-filer review-audit:issue-writer; do
        f="$PLUGINS/${agent%%:*}/agents/${agent#*:}.md"
        cmds="$(bash_fences "$f")"
        assert_contains "$cmds" "gh api" "$agent: the recipe commands were read"
        assert_equals "allow" "$(guard_decision "$agent" "$cmds")" \
            "$agent: bash-guard allows every recipe command"
        assert_equals "deny" "$(guard_decision "$agent" "$cmds
rm -f .claude/tmp/issue-text.AbC123/title.txt")" \
            "$agent: the check fires on an rm of the files"
    done
}

# One planted line per old or likely spelling. Each must be reported on its own.
test_inline_text_scan_fires() {
    local f="$WORKDIR/inline.md" line
    while IFS= read -r line; do
        command printf '%s\n' "$line" >"$f"
        assert_not_empty "$(inline_text "$f")" "fires on: $line"
    done <<'EOF'
   - GitHub: `gh issue create --title "{title}" --body-file x`
   - GitLab: `glab issue create --description "..." --label "..."`
- GitHub: `gh issue edit {N} --body "{new body}"`
  --title "audit: {category} — {title}" \
premise-check.sh exists --title "<issue title>"
gh issue create --title="x"
gh issue create -t "x" -F body.md
glab issue note 5 -m "x"
glab issue create -d "x"
gh pr create -t "x"
glab mr create -d "x"
glab mr note 5 --message "x"
gh api repos/o/r/issues/5/comments -f message="x"
gh api repos/o/r/issues -f title="x"
glab api projects/:id/issues -F 'description={body}'
EOF
    command printf '%s\n' 'gh issue create \' '  -b "x"' >"$f"
    assert_not_empty "$(inline_text "$f")" "fires on a short flag on a continued line"

    command printf '%s\n' 'description: front matter' 'mktemp -d .claude/tmp/x.XXXXXX' \
        'gh api x -F title=@{dir}/title.txt -F body=@{dir}/body.md' \
        'gh issue edit 5 --body-file {dir}/body.md' 'exists --title-file {dir}/title.txt' >"$f"
    assert_equals "" "$(inline_text "$f")" "from-file spellings and mktemp -d pass"
}

test_placeholder_scan_fires() {
    local f="$WORKDIR/ph.md"
    command printf '%s\n' '```bash' "gh api x --input - <<'EOF'" '{issue body from template}' 'EOF' \
        'gh label create "{labels}"' 'gh issue list --search "{primary_file}"' '```' 'run `gh issue comment {N} {audit label} <finding text>`' \
        '```json' '{"title": "<issue title>"}' '```' >"$f"
    assert_equals '<finding text>|{issue body from template}|{primary_file}|' \
        "$(unknown_placeholders "$f" | command tr '\n' '|')" \
        "issue text or a raw file path is listed; labels and json output are not"
    command printf '%s\n' '```bash' '${CLAUDE_PLUGIN_ROOT}/x.sh' 'gh issue create "$(cat f)"' '```' >"$f"
    assert_equals '$' "$(unknown_placeholders "$f")" \
        "the plugin root is allowed; any other expansion is not"
}

test_data_fence_scan_fires() {
    local f="$WORKDIR/data.md" tag
    for tag in json markdown; do
        command printf '%s\n' "\`\`\`$tag" 'gh issue comment {N} "<finding text>"' '```' >"$f"
        assert_not_empty "$(data_fence_commands "$f")" "fires on a command in a $tag fence"
    done
    command printf '%s\n' '```json' '"reason": "gh api failed: <error message>"' '```' \
        '```bash' 'gh label list' '```' >"$f"
    assert_equals "" "$(data_fence_commands "$f")" "the sample error and command fences pass"
}

test_unread_fence_scan_fires() {
    local f="$WORKDIR/fence.md" fence
    for fence in '~~~' '````' '```sh'; do
        command printf '%s\n' '```bash' 'x' '```' "$fence" 'x' >"$f"
        assert_equals "$fence" "$(unread_fences "$f")" "reports a $fence fence"
    done
    command printf '%s\n' '```bash' '```' '   ```json' '```' '```markdown' '```' '```text' '```' >"$f"
    assert_equals "" "$(unread_fences "$f")" "the fences the scans read pass"
}

run_test test_live_files_take_no_inline_text "the four files take no inline title or body"
run_test test_live_files_post_from_files "the four files create and edit issues from files"
run_test test_premise_titles_come_from_a_file "the planning recipes check a title from a file"
run_test test_planning_comments_come_from_a_file "the planning recipes post comments from a file"
run_test test_escalation_feed_line_comes_from_a_file "the escalation feed line comes from a file"
run_test test_escalation_payload_reaches_the_feed "the escalation payload reaches the feed"
run_test test_ci_dead_end_comes_from_a_file "the CI dead-end feed line comes from a file"
run_test test_every_feed_command_is_known "every feed command is a known one"
run_test test_ci_dead_end_payload_reaches_the_feed "the CI dead-end payload reaches the feed"
run_test test_ship_text_comes_from_files "ship-issue takes commit and PR text from files"
run_test test_ship_recipes_keep_the_title "the ship recipes keep a hostile title and run none of it"
run_test test_no_message_is_in_a_command "no workflow recipe puts a message or title in a command"
run_test test_message_scan_fires "the message scan fires on each old spelling"
run_test test_scratch_files_are_not_written_by_the_shell "no command builds a scratch file from text"
run_test test_planning_comment_check_fires "the comment check fires on inline text"
run_test test_agents_can_write_the_files "both agents have the Write tool"
run_test test_guard_allows_the_agent_recipes "bash-guard allows both agents' recipes"
run_test test_inline_text_scan_fires "the inline-text scan fires on each old spelling"
run_test test_placeholder_scan_fires "the placeholder scan fires on issue text"
run_test test_data_fence_scan_fires "the data-fence scan fires on a hidden command"
run_test test_unread_fence_scan_fires "the fence check fires on a fence no scan reads"

generate_report
