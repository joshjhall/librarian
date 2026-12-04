#!/usr/bin/env bash
# Behavior gate for tests/lint-commit-scope-templates.sh (#1243) — proves the
# gate FIRES, not only that it passes on today's tree. Each case targets the arm
# that disagrees when its logic is removed:
#
#   literal scopes (`fix(review)`, `fix(ci)`) -> 1, every hit named
#   `!:` breaking-change header               -> 1
#   `{scope}` placeholder / scope-less `fix:` -> 0   (the control)
#   prose like `run(s):`                      -> 0   (type whitelist)
#   plural `test(s):` / `fix(es):`            -> 0; beside a literal -> 1
#   marker-exempted literal                   -> 0
#   uppercase / digit-leading literal scope   -> 1   (not just lowercase)
#   zero markdown files under the root        -> 1   (floor, never vacuous)
#   nonexistent scan root                     -> 1, root named
#   grep absent from PATH                     -> 77  (skip sentinel, never 0)
#   marked + unmarked hit in one file         -> 1, only the unmarked named
#   live plugins/workflow tree                -> 0, AND the rule the gate's
#     message points at still exists, AND the templates still carry `{scope}`
#     (a renamed section or a template that dropped its header would otherwise
#     leave the gate green with a dangling pointer)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

GATE="$SCRIPT_DIR/lint-commit-scope-templates.sh"

test_suite "lint-commit-scope-templates fires on hardcoded scopes"

WORKDIR="$(command mktemp -d)"
trap 'command rm -rf "$WORKDIR"' EXIT

OUT=""
RC=0
# run_case <body>: plant <body> as the only markdown file in a fresh root.
run_case() {
    local root
    root="$(command mktemp -d "$WORKDIR/case.XXXXXX")"
    command mkdir -p "$root/skills/x"
    command printf '%s\n' "$1" >"$root/skills/x/SKILL.md"
    RC=0
    OUT="$(COMMIT_SCOPE_LINT_ROOT="$root" bash "$GATE" 2>&1)" || RC=$?
}

test_literal_scopes_fire() {
    run_case 'e. commit `fix(review): address cycle {cycle} findings`
then one commit `fix(ci): {summary}`'
    assert_equals "1" "$RC" "literal scopes fail the gate"
    assert_contains "$OUT" "SKILL.md:1:" "first hit (fix(review)) is named"
    assert_contains "$OUT" "SKILL.md:2:" "second hit (fix(ci)) is named, not collapsed"
    assert_contains "$OUT" "2 hardcoded scope(s)" "count reflects both hits"
}

test_breaking_bang_fires() {
    run_case 'feat(workflow)!: drop the legacy flag'
    assert_equals "1" "$RC" "a ! breaking-change header with a literal scope fails"
}

test_placeholder_passes() {
    run_case 'commit `fix({scope}): address review cycle {cycle} findings`
or scope-less `fix: …`, or `{type}({scope}): {description}`'
    assert_equals "0" "$RC" "placeholder and scope-less headers pass (control)"
}

test_prose_parens_pass() {
    run_case 'the non-opus run(s): the sonnet result; unknown key(s): x'
    assert_equals "0" "$RC" "non-commit-type prose with (s): is not a header"
}

test_plural_prose_passes() {
    run_case 'rerun the failing test(s): then any fix(es): land'
    assert_equals "0" "$RC" "a plural suffix on a type word is prose, not a scope"
}

test_plural_beside_literal_fires() {
    run_case 'the test(s): and then commit `fix(review): x`'
    assert_equals "1" "$RC" "a real literal on a line with plural prose still fails"
    assert_contains "$OUT" "SKILL.md:1:" "the line is named"
}

test_marker_exempts() {
    run_case '`fix(review): x` <!-- lint-allow-literal-scope: quoting the rejected form -->'
    assert_equals "0" "$RC" "a marked line is exempt"
}

test_marker_exempts_only_its_own_line() {
    run_case '`fix(review): x` <!-- lint-allow-literal-scope: quoted -->
`fix(ci): y`'
    assert_equals "1" "$RC" "an unmarked hit still fails beside a marked one"
    assert_contains "$OUT" "SKILL.md:2:" "the unmarked line is named"
    assert_not_contains "$OUT" "SKILL.md:1:" "the marked line is not"
}

test_non_lowercase_scope_fires() {
    run_case '`fix(Review): x`
`chore(1243): y`'
    assert_equals "1" "$RC" "an uppercase or digit-leading literal scope fails too"
    assert_contains "$OUT" "SKILL.md:1:" "uppercase scope is named"
    assert_contains "$OUT" "SKILL.md:2:" "digit-leading scope is named"
}

test_missing_root_fails() {
    RC=0
    OUT="$(COMMIT_SCOPE_LINT_ROOT="$WORKDIR/does-not-exist" bash "$GATE" 2>&1)" || RC=$?
    assert_equals "1" "$RC" "a nonexistent scan root fails, never passes"
    assert_contains "$OUT" "scan root not found" "the cause is named"
}

test_missing_tool_skips_77() {
    # A PATH holding only `dirname` (the gate's one external before the tool
    # probe): grep and find are absent, so the probe must exit the 77 sentinel.
    # BASH_ENV unset so no profile can restore PATH behind the test's back.
    local bin
    bin="$(command mktemp -d "$WORKDIR/bin.XXXXXX")"
    command ln -s "$(command -v dirname)" "$bin/dirname"
    RC=0
    OUT="$(env -uBASH_ENV PATH="$bin" "$BASH" "$GATE" 2>&1)" || RC=$?
    assert_equals "77" "$RC" "an absent tool exits the 77 skip sentinel, not 0"
    assert_contains "$OUT" "[SKIP]" "the skip is announced"
}

test_empty_root_fails() {
    local root
    root="$(command mktemp -d "$WORKDIR/empty.XXXXXX")"
    RC=0
    OUT="$(COMMIT_SCOPE_LINT_ROOT="$root" bash "$GATE" 2>&1)" || RC=$?
    assert_equals "1" "$RC" "zero files scanned is a failure, not a clean pass"
    assert_contains "$OUT" "scanned 0 markdown files" "floor message names the cause"
}

test_live_tree_clean() {
    RC=0
    OUT="$(bash "$GATE" 2>&1)" || RC=$?
    assert_equals "0" "$RC" "live plugins/workflow has no hardcoded scopes"
}

# has_fixed <file> <literal>: fixed-string match. The needles carry `*`, `{`
# and `(`, which BRE, ERE and ugrep each read differently — `-F` means no reader
# can turn a renamed section into a vacuous match or a regex error.
has_fixed() {
    if command grep -F -- "$2" "$1" >/dev/null 2>&1; then echo yes; else echo no; fi
}

test_live_rule_and_placeholders_present() {
    local wf="$SCRIPT_DIR/../plugins/workflow/skills"
    assert_equals "yes" "$(has_fixed "$wf/ship-issue/execute-protocol.md" '**Resolving `{scope}`**')" \
        "the rule the gate points at still exists"
    assert_equals "yes" "$(has_fixed "$wf/ship-issue/ci-review-protocol.md" 'fix({scope}): address review')" \
        "review-fix template carries the placeholder"
    assert_equals "yes" "$(has_fixed "$wf/ship-issue/ci-monitor-protocol.md" 'fix({scope}): {summary}')" \
        "CI-fix template carries the placeholder"
    assert_equals "yes" "$(has_fixed "$wf/orchestrate/merge-legacy.md" 'fix({scope}): {summary of corrections}')" \
        "legacy correction template carries the placeholder"
}

run_test test_literal_scopes_fire "fix(review)/fix(ci) -> 1, both named"
run_test test_breaking_bang_fires "feat(x)!: -> 1"
run_test test_placeholder_passes "{scope} / scope-less -> 0"
run_test test_prose_parens_pass "run(s): prose -> 0"
run_test test_plural_prose_passes "test(s)/fix(es) prose -> 0"
run_test test_plural_beside_literal_fires "plural + literal on one line -> 1"
run_test test_marker_exempts "lint-allow-literal-scope -> 0"
run_test test_marker_exempts_only_its_own_line "marked + unmarked -> 1, unmarked named"
run_test test_non_lowercase_scope_fires "fix(Review)/chore(1243) -> 1"
run_test test_empty_root_fails "0 files -> 1"
run_test test_missing_root_fails "nonexistent root -> 1"
run_test test_missing_tool_skips_77 "grep absent -> 77"
run_test test_live_tree_clean "live tree -> 0"
run_test test_live_rule_and_placeholders_present "live rule section + {scope} templates present"

generate_report
