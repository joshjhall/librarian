# shellcheck shell=bash
# Scan a markdown recipe file for the text an agent would put into a command.
#
# Shared by validate-shared-tmp-body.sh (#1437), validate-issue-text-recipes.sh
# (#1849) and validate-message-scan.sh (#1962), which all check that no
# untrusted text reaches a shell argument. These functions only list what
# they find. Each suite decides what is allowed.

# join_continuations <file>: the file, with each `\` continuation on one line.
join_continuations() {
    command awk '
        { line = line $0 }
        /\\$/ { sub(/\\$/, " ", line); next }
        { print line; line = "" }
        END { if (line != "") print line }
    ' "$1"
}

# fence_markers <file>: the distinct code-fence lines, unindented, on one line.
# fence_placeholders reads only three-backtick fences, so a live test pins this
# set: a `~~~` or longer fence would otherwise go unscanned.
fence_markers() {
    { command grep -E '^[[:space:]]*(```|~~~)' "$1" || true; } |
        command awk '{ sub(/^[[:space:]]+/, ""); print }' |
        LC_ALL=C sort -u | command tr '\n' ' '
}

# fence_placeholders <file> [data-tags]: the distinct `{...}` and `<...>` tokens, `$` and
# backticks inside its fenced blocks, on one line. Every fence counts as commands
# unless its tag is in [data-tags], an ERE alternation that defaults to `text`.
fence_placeholders() {
    command awk -v data="\`\`\`(${2:-text})[[:space:]]*\$" '
        /^[[:space:]]*```/ {
            infence = !infence
            cmd = (infence && $0 !~ data)
            next
        }
        cmd { print }
    ' "$1" | { command grep -oE '[{][^}]*[}]|<[^>]*>|[$`]' || true; } |
        LC_ALL=C sort -u | command tr '\n' ' '
}

# unfenced_commands <file> <span|bare>: text outside every command fence that names
# `gh` or `glab` as a word. A `text` fence is read here, as prose, because
# fence_placeholders skips it. `span` prints each such code span; `bare` prints each paragraph
# that has the word outside a code span, wherever it sits on the line. Paragraphs are
# joined onto one line first, because a span may wrap.
unfenced_commands() {
    command awk -v want="$2" '
        function flush(    n, i, part, bare) {
            n = split(para, part, "`")
            for (i = 1; i <= n; i++) {
                if (part[i] !~ /(^|[^[:alnum:]_])(gh|glab)([[:space:]]|$)/) continue
                if (i % 2) bare = 1
                else if (want == "span") print part[i]
            }
            if (bare && want == "bare") print para
            para = ""
        }
        /^[[:space:]]*```/ {
            flush()
            infence = !infence
            cmd = (infence && $0 !~ /```text[[:space:]]*$/)
            next
        }
        cmd { next }
        /^[[:space:]]*$/ { flush(); next }
        { para = (para == "" ? $0 : para " " $0) }
        END { flush() }
    ' "$1"
}

# inline_placeholders <file>: the fence scan's tokens, inside inline code spans that
# run `gh` or `glab`.
inline_placeholders() {
    unfenced_commands "$1" span |
        { command grep -oE '[{][^}]*[}]|<[^>]*>|[$]' || true; } |
        LC_ALL=C sort -u | command tr '\n' ' '
}

# bare_commands <file>: paragraphs with `gh` or `glab` outside both command fences and
# code spans, such as an indented code block or a `text` fence. Neither placeholder scan reads those, so the
# live file may have none.
bare_commands() {
    unfenced_commands "$1" bare
}
