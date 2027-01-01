#!/usr/bin/env bash
# The pipeline's recipes name the repo's own base branch, quoted (#1928, #1906).
#
# A recipe that spells origin/main compares against the wrong branch, or against none, in a
# repo whose work lands on `develop`. Nothing fails: the review just reads the wrong diff.
# And git allows `;`, `|` and `$(…)` in a branch name, so a recipe that puts the name into
# a command without single quotes lets the name run as code.
#
# WHAT IS READ, in the four skills an agent executes:
#   - markdown: every code fence that is not data (see DATA_FENCES), and every inline code
#     span that holds a command or an option. Prose may still say `origin/main`.
#   - the workflow.js sources: every line that is not a `//` comment, because their strings
#     are the reviewers' instructions.
#
# WHAT FAILS:
#   literal   origin/main, `origin main`, `--base main` (or --target-branch), or a git
#             command from the list in literal() that names `main`, also as `x:main`,
#             `HEAD..main` or refs/heads/main
#   unquoted  {base} outside single quotes. Double quotes do not stop `$(…)`.
#   no-rule   a file whose commands use {base} without saying, near the first one, where the
#             name comes from (base-branch.md) and that a name holding a ' is not used
#
# An example, or a place that states the default, carries `base-ref-exempt: <reason>` in the
# same fence, paragraph or line. Without a reason it exempts nothing.
#
# Pure bash + awk. bash-3.2 clean, BSD clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SKILLS="$REPO_ROOT/plugins/workflow/skills"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "base branch recipes (#1928, #1906)"

SANDBOX="$(command mktemp -d)"
trap 'command rm -rf "$SANDBOX"' EXIT

# Explicit, so a new skill is added on purpose.
SCANNED="ship-issue next-issue golem orchestrate"
# Fence tags whose content nobody runs.
DATA_FENCES="text|json|jsonc|toml|yaml|markdown|md|js|javascript"
# An exemption stops the gate from looking, so a new one must raise this on purpose.
EXEMPT_BUDGET=1

# scan FILE — print "FILE:LINE:KIND: TEXT" for each violation in a .md or .js file. LINE is
# where the fence line, or the paragraph that holds the span, starts.
scan() {
    command awk -v f="$1" -v data="$DATA_FENCES" '
        function exempt(s) { return s ~ /base-ref-exempt:[[:space:]]*[[:alnum:]]/ }
        function literal(s) {
            return s ~ /origin[\/ ][\047"]?main([^[:alnum:]_\/-]|$)/ ||
                s ~ /--(base|target-branch)[= ][\047"]?main([^[:alnum:]_\/-]|$)/ ||
                s ~ /git (-[Cc] [^ ]+ )*(checkout|switch|rebase|merge|merge-base|pull|push|fetch|diff|log|show|rev-list|rev-parse) (.*([ :\047"]|\.\.|refs\/heads\/))?[\047"]?main([^[:alnum:]_\/.-]|\.\.|$)/
        }
        function judge(s, line,    rest) {
            if (literal(s)) hit[++n] = f ":" line ":literal: " s
            if (!md || index(s, "{base}") == 0) return
            if (!first) first = line
            rest = s
            gsub(/\047[^\047]*\047/, "", rest)
            if (index(rest, "{base}")) hit[++n] = f ":" line ":unquoted: " s
        }
        function flush(    i) { # the block ends: report it unless it is exempt
            if (!skip) for (i = 1; i <= n; i++) print hit[i]
            n = 0; skip = 0
        }
        function paragraph(    i, k, part) {
            k = split(para, part, "`")
            skip = exempt(para)
            for (i = 2; i <= k; i += 2)
                if (part[i] ~ /(^|[ \/])(git|gh|glab|[[:alnum:]_-]+\.sh)( |$)/ || part[i] ~ /^--[a-z]/)
                    judge(part[i], start)
            flush()
            para = ""
        }
        BEGIN { md = (f ~ /\.md$/) }
        !md {
            if ($0 !~ /^[[:space:]]*\/\//) { skip = exempt($0); judge($0, NR); flush() }
            next
        }
        # The pointer and the quote rule may wrap, so they are looked for in a window.
        {
            window = prev2 " " prev1 " " $0
            if (!rule && index(window, "base-branch.md") && index(window, "holding a `\047`")) rule = NR
            prev2 = prev1; prev1 = $0
        }
        /^[[:space:]]*```/ {
            if (infence) { flush(); infence = 0; next }
            paragraph()
            infence = 1
            cmd = ($0 !~ ("```[[:space:]]*(" data ")([[:space:]]|$)"))
            next
        }
        infence { if (cmd) { if (exempt($0)) skip = 1; judge($0, NR) } next }
        /^[[:space:]]*$/ { paragraph(); next }
        { if (para == "") { para = $0; start = NR } else para = para " " $0 }
        END {
            if (infence) flush(); else paragraph()
            # base-branch.md is the rule, so it does not point at itself.
            if (first && f !~ /\/base-branch\.md$/ && (!rule || rule > first + 8)) print f ":" first ":no-rule: the first command with {base}"
        }
    ' "$1"
}

# sources DIR — the files to scan under a skills directory, one per line. A generated
# workflow.js is left out: its workflow.src/ fragments are its source.
sources() {
    local skill js
    for skill in $SCANNED; do
        command find "$1/$skill" -type f -name '*.md'
        command find "$1/$skill" -type f -path '*/workflow.src/*.js'
        js="$1/$skill/workflow.js"
        [ ! -f "$js" ] || [ -d "$1/$skill/workflow.src" ] || command printf '%s\n' "$js"
    done
}

test_the_corpus() {
    local skill files
    files="$(sources "$SKILLS")"
    for skill in $SCANNED; do
        assert_contains "$files" "$skill/SKILL.md" "$skill is read"
    done
    assert_contains "$files" "ship-issue/workflow.src/70-prompts.js" "the review prompts are read"
    assert_contains "$files" "orchestrate/workflow.js" "and a harness that has no fragments"
    # The scan has recipes to judge: each of these uses {base} in a command.
    for skill in ship-issue/pre-ship-validation.md ship-issue/merge-step.md orchestrate/train-protocol.md; do
        assert_file_contains "$SKILLS/$skill" "'origin/{base}" "$skill has recipes that name the base"
    done
}

test_recipes_are_clean() {
    local file found
    sources "$SKILLS" >"$SANDBOX/files"
    found="$(while IFS= read -r file; do scan "$file"; done <"$SANDBOX/files")"
    assert_equals "" "$found" "every recipe names the base as 'origin/{base}' (ship-issue/base-branch.md)"
}

test_exemptions_are_few() {
    local count
    count="$(sources "$SKILLS" | while IFS= read -r file; do command grep -n 'base-ref-exempt:' "$file" || true; done | command grep -c . || true)"
    assert_true "[ '$count' -le $EXEMPT_BUDGET ]" "at most $EXEMPT_BUDGET exemption (found $count)"
}

RULE='`{base}` is found as `base-branch.md` says. Report a name holding a `'"'"'`, never use it.'
# kinds EXTENSION — what scan reports for the text on stdin, as "LINE:KIND" words.
kinds() {
    command cat >"$SANDBOX/case.$1"
    scan "$SANDBOX/case.$1" | command sed -E 's/^[^:]*:([0-9]+:[a-z-]+):.*/\1/' | command tr '\n' ' '
}

test_the_scanner_sees_markdown() {
    local line
    # Every one of these is a violation in a fence, and in an inline span.
    while IFS= read -r line; do
        assert_equals "2:${line%%|*} " "$(command printf '```bash\n%s\n```\n\n%s\n' "${line#*|}" "$RULE" | kinds md)" "fence: $line"
        assert_equals "3:${line%%|*} " "$(command printf '%s\n\nRun `%s` now.\n' "$RULE" "${line#*|}" | kinds md)" "span: $line"
    done <<'ROWS'
literal|git diff origin/main...HEAD
literal|git fetch origin main
literal|git checkout main
literal|git checkout 'main'
literal|git fetch origin 'main'
literal|git diff main...HEAD
literal|git -C "{dir}" -c core.pager=cat diff main...HEAD
literal|git rev-list --count HEAD..main
literal|git push origin HEAD:main
literal|git push origin 'HEAD:refs/heads/main'
literal|git show main:README.md
literal|gh pr create --base main --fill
literal|gh pr list --base=main
literal|glab mr create --target-branch 'main'
literal|<skill-base-dir>/../../scripts/merge-ready.sh check --base 'origin/main'
unquoted|git rebase origin/{base}
unquoted|git diff "origin/{base}...HEAD"
unquoted|scripts/merge-queue.sh native {base}
unquoted|git diff 'origin/x' origin/{base}
ROWS
    assert_equals "3:unquoted " "$(command printf '%s\n\nAdd `--rebased origin/{base}`.\n' "$RULE" | kinds md)" "an option on its own"
    assert_equals "3:unquoted " "$(command printf '%s\n\nRun `git rebase\norigin/{base}` now.\n' "$RULE" | kinds md)" "a span that wraps"
    assert_equals "2:literal " "$(command printf '```\ngit fetch origin main\n```\n' | kinds md)" "a fence with no tag"
    assert_equals "3:literal " "$(command printf '1. Step:\n   ```sh\n   git pull origin main\n   ```\n' | kinds md)" "an indented fence"
}

test_the_scanner_passes_what_is_right() {
    local line
    while IFS= read -r line; do
        assert_equals "" "$(command printf '%s\n\n```bash\n%s\n```\n\nRun `%s`.\n' "$RULE" "$line" "$line" | kinds md)" "allowed: $line"
    done <<'ROWS'
git diff 'origin/{base}...HEAD'
git fetch origin '{base}'
git push origin '{sha}:refs/heads/{base}'
git fetch origin maintenance
git diff origin/main-v2...HEAD
git show 'origin/{base}:main.js'
git push origin HEAD:feature/main
gh pr create --base '{base}'
ROWS
    assert_equals "" "$(command printf 'It warns when `origin/main` or `origin/{base}` moved on main.\n' | kinds md)" "a name in prose"
    assert_equals "" "$(command printf '```text\ngit diff origin/main\n```\n' | kinds md)" "a data fence"
}

test_the_rule_is_near_the_first_use() {
    local use="git fetch origin '{base}'"
    assert_equals "2:no-rule " "$(command printf '```bash\n%s\n```\n' "$use" | kinds md)" "no rule"
    assert_equals "2:no-rule " "$(command printf '```bash\n%s\n```\n\nSee `base-branch.md`.\n' "$use" | kinds md)" "a link without the quote rule"
    assert_equals "2:no-rule " "$(command printf '```bash\n%s\n```\n\n\n\n\n\n\n\n\n\n\n%s\n' "$use" "$RULE" | kinds md)" "a rule far below"
    assert_equals "" "$(command printf '```bash\n%s\n```\n\n%s\n' "$use" "$RULE" | kinds md)" "a rule just below"
}

test_the_exemption() {
    local bad='git diff origin/main'
    assert_equals "" "$(command printf '```bash\n# base-ref-exempt: an example\n%s\n```\n' "$bad" | kinds md)" "a fence with a reason"
    assert_equals "3:literal " "$(command printf '```bash\n# base-ref-exempt:\n%s\n```\n' "$bad" | kinds md)" "no reason, no exemption"
    assert_equals "7:literal " "$(command printf '```bash\n# base-ref-exempt: an example\n%s\n```\n\n```bash\n%s\n```\n' "$bad" "$bad" | kinds md)" "it ends with its fence"
    assert_equals "3:literal " "$(command printf 'Run `%s`. <!-- base-ref-exempt: an example -->\n\nRun `%s`.\n' "$bad" "$bad" | kinds md)" "it ends with its paragraph"
}

test_the_scanner_reads_javascript() {
    assert_equals "2:literal " "$(command printf '// git diff origin/main\nconst p = "run `git diff origin/main...HEAD`"\n' | kinds js)" "a string, and not a comment"
    assert_equals "" "$(command printf "const B = 'origin/main' // base-ref-exempt: the default\n" | kinds js)" "the default"
    assert_equals "" "$(command printf 'const p = `git diff ${BASE_REF}...HEAD`\n' | kinds js)" "the base from args"
}

run_test test_the_corpus "the files that are read"
run_test test_recipes_are_clean "no recipe hard-codes or fails to quote the base"
run_test test_exemptions_are_few "the exemptions are counted"
run_test test_the_scanner_sees_markdown "markdown: what fails"
run_test test_the_scanner_passes_what_is_right "markdown: what passes"
run_test test_the_rule_is_near_the_first_use "the rule stands by the first use"
run_test test_the_exemption "the exemption needs a reason and ends with its block"
run_test test_the_scanner_reads_javascript "the harness prompts"

generate_report
