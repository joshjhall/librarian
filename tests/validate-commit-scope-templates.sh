#!/usr/bin/env bash
# Behavior gate for tests/lint-commit-scope-templates.sh (#1243) — proves the
# gate FIRES, not only that it passes on today's tree. Each case targets the arm
# that disagrees when its logic is removed:
#
#   literal scopes (`fix(review)`, `fix(ci)`) -> 1, every hit named
#   `!:` breaking-change header               -> 1
#   `{scope}` placeholder / scope-less `fix:` -> 0   (the control)
#   prose like `run(s):`                      -> 0   (type whitelist)
#   marker-exempted literal                   -> 0
#   zero markdown files under the root        -> 1   (floor, never vacuous)
#   live plugins/workflow tree                -> 0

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

test_marker_exempts() {
    run_case '`fix(review): x` <!-- lint-allow-literal-scope: quoting the rejected form -->'
    assert_equals "0" "$RC" "a marked line is exempt"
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

run_test test_literal_scopes_fire "fix(review)/fix(ci) -> 1, both named"
run_test test_breaking_bang_fires "feat(x)!: -> 1"
run_test test_placeholder_passes "{scope} / scope-less -> 0"
run_test test_prose_parens_pass "run(s): prose -> 0"
run_test test_marker_exempts "lint-allow-literal-scope -> 0"
run_test test_empty_root_fails "0 files -> 1"
run_test test_live_tree_clean "live tree -> 0"

generate_report
