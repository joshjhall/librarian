#!/usr/bin/env bash
# Behavior gate for tests/lint-shared-tmp-body.sh (#1425) — proves the gate
# FIRES, not only that it passes on today's tree. Each case targets the arm that
# disagrees when its logic is removed:
#
#   the #1425 recipe (`--body-file /tmp/deferred-finding-{n}.md`) -> 1, named
#   `-F /tmp/…` and `--body-file=/tmp/…`       -> 1   (short flag, `=` form)
#   `--notes-file "/tmp/…"` (quoted)            -> 1
#   two hits in one file                        -> 1, both lines named
#   worktree `.claude/tmp/…` body path          -> 0   (the control)
#   `/tmp/` in a non-publishing redirect        -> 0   (flag is required)
#   a flag spelled inside a longer word         -> 0   (left boundary)
#   marker-exempted hit                         -> 0
#   marked + unmarked hit in one file           -> 1, only the unmarked named
#   zero markdown files under the root          -> 1   (floor, never vacuous)
#   nonexistent scan root                       -> 1, root named
#   grep absent from PATH                       -> 77  (skip sentinel, never 0)
#   live plugins/ tree                          -> 0, AND deferred-findings.md
#     still carries the before-create and after-create checks (a protocol that
#     dropped them would leave this gate green over the #1425 failure)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

GATE="$SCRIPT_DIR/lint-shared-tmp-body.sh"

test_suite "lint-shared-tmp-body fires on host-/tmp publish bodies"

WORKDIR="$(command mktemp -d)"
trap 'command rm -rf "$WORKDIR"' EXIT

OUT=""
RC=0
# run_case <body>: plant <body> as the only markdown file in a fresh root.
run_case() {
    local root
    root="$(command mktemp -d "$WORKDIR/case.XXXXXX")"
    command mkdir -p "$root/x/skills/y"
    command printf '%s\n' "$1" >"$root/x/skills/y/SKILL.md"
    RC=0
    OUT="$(SHARED_TMP_BODY_LINT_ROOT="$root" bash "$GATE" 2>&1)" || RC=$?
}

test_issue_recipe_fires() {
    run_case '     gh issue create --title "{finding.title}" \
       --body-file /tmp/deferred-finding-{n}.md \
       --label "type/{type}"'
    assert_equals "1" "$RC" "the #1425 recipe fails the gate"
    assert_contains "$OUT" "SKILL.md:2:" "the --body-file line is named"
}

test_short_and_equals_forms_fire() {
    run_case 'gh issue comment 5 -F /tmp/body.md
gh pr create --body-file=/tmp/pr.md'
    assert_equals "1" "$RC" "-F and --body-file= forms fail"
    assert_contains "$OUT" "SKILL.md:1:" "-F hit is named"
    assert_contains "$OUT" "SKILL.md:2:" "= hit is named, not collapsed"
    assert_contains "$OUT" "2 shared /tmp body recipe(s)" "count reflects both hits"
}

test_quoted_path_fires() {
    run_case 'gh release create v1 --notes-file "/tmp/notes.md"
`gh issue create --body-file '"'"'/tmp/b.md'"'"'`'
    assert_equals "1" "$RC" "a quoted /tmp path fails"
    assert_contains "$OUT" "SKILL.md:1:" "double-quoted hit is named"
    assert_contains "$OUT" "SKILL.md:2:" "single-quoted hit is named"
}

test_other_shared_scratch_fires() {
    run_case 'gh issue create --body-file /var/tmp/a.md
gh issue create -F /dev/shm/b.md
gh issue create --body-file "$TMPDIR/c.md"
gh issue create --body-file ${TMPDIR}/d.md'
    assert_equals "1" "$RC" "/var/tmp, /dev/shm and TMPDIR bodies fail too"
    assert_contains "$OUT" "SKILL.md:1:" "/var/tmp hit is named"
    assert_contains "$OUT" "SKILL.md:2:" "/dev/shm hit is named"
    assert_contains "$OUT" "SKILL.md:3:" "\$TMPDIR hit is named"
    assert_contains "$OUT" "SKILL.md:4:" "\${TMPDIR} hit is named"
}

test_worktree_path_passes() {
    run_case 'gh issue create --body-file .claude/tmp/deferred-finding-1420-c1-1.md
gh issue create -F ./tmp/x.md'
    assert_equals "0" "$RC" "a worktree-relative body path passes (control)"
}

test_non_publish_tmp_passes() {
    run_case 'git diff --name-only origin/main...HEAD > /tmp/pre-review-files.txt
see /tmp/corpora for the cache'
    assert_equals "0" "$RC" "/tmp without a publish-from-file flag is out of scope"
}

test_flag_inside_word_passes() {
    run_case 'the xx-F /tmp/a.md and foo--body-file /tmp/b.md shapes are not flags'
    assert_equals "0" "$RC" "a flag fused to a longer token is not matched"
}

test_marker_exempts() {
    run_case '`--body-file /tmp/x.md` <!-- lint-allow-shared-tmp-body: quoting the rejected form -->'
    assert_equals "0" "$RC" "a marked line is exempt"
}

test_marker_exempts_only_its_own_line() {
    run_case '`--body-file /tmp/x.md` <!-- lint-allow-shared-tmp-body: quoted -->
gh issue create --body-file /tmp/y.md'
    assert_equals "1" "$RC" "an unmarked hit still fails beside a marked one"
    assert_contains "$OUT" "SKILL.md:2:" "the unmarked line is named"
    assert_not_contains "$OUT" "SKILL.md:1:" "the marked line is not"
}

test_empty_root_fails() {
    local root
    root="$(command mktemp -d "$WORKDIR/empty.XXXXXX")"
    RC=0
    OUT="$(SHARED_TMP_BODY_LINT_ROOT="$root" bash "$GATE" 2>&1)" || RC=$?
    assert_equals "1" "$RC" "zero files scanned is a failure, not a clean pass"
    assert_contains "$OUT" "scanned 0 markdown files" "floor message names the cause"
}

test_missing_root_fails() {
    RC=0
    OUT="$(SHARED_TMP_BODY_LINT_ROOT="$WORKDIR/does-not-exist" bash "$GATE" 2>&1)" || RC=$?
    assert_equals "1" "$RC" "a nonexistent scan root fails, never passes"
    assert_contains "$OUT" "scan root not found" "the cause is named"
}

test_missing_tool_skips_77() {
    # A PATH holding only `dirname` (the gate's one external before the tool
    # probe): grep/find/sort are absent, so the probe must exit the 77 sentinel.
    # BASH_ENV unset so no profile can restore PATH behind the test's back.
    local bin
    bin="$(command mktemp -d "$WORKDIR/bin.XXXXXX")"
    command ln -s "$(command -v dirname)" "$bin/dirname"
    RC=0
    OUT="$(env -uBASH_ENV PATH="$bin" "$BASH" "$GATE" 2>&1)" || RC=$?
    assert_equals "77" "$RC" "an absent tool exits the 77 skip sentinel, not 0"
    assert_contains "$OUT" "[SKIP]" "the skip is announced"
}

test_live_tree_clean() {
    RC=0
    OUT="$(bash "$GATE" 2>&1)" || RC=$?
    assert_equals "0" "$RC" "live plugins/ publishes no body from host /tmp"
}

# has_fixed <file> <literal>: fixed-string match, so `{`, `(` and `#` in the
# needles are never read as regex by BRE, ERE, or ugrep.
has_fixed() {
    if command grep -F -- "$2" "$1" >/dev/null 2>&1; then echo yes; else echo no; fi
}

test_live_protocol_checks_present() {
    local df="$SCRIPT_DIR/../plugins/workflow/skills/ship-issue/deferred-findings.md"
    assert_equals "yes" "$(has_fixed "$df" '--body-file .claude/tmp/deferred-finding-{pr_number}-c{cycle}-{n}.md')" \
        "the fallback publishes from the worktree-local body path"
    assert_equals "yes" "$(has_fixed "$df" "tail -n 1 .claude/tmp/deferred-finding-{pr_number}-c{cycle}-{n}.md | command grep -Fx 'Deferred from PR #{pr_number}")" \
        "the before-create check reads the body file's LAST line"
    assert_equals "yes" "$(has_fixed "$df" "gh issue view {issue_number} --json body --jq .body | command grep -Fx")" \
        "the after-create check reads the published issue body"
}

run_test test_issue_recipe_fires "#1425 --body-file /tmp recipe -> 1"
run_test test_short_and_equals_forms_fire "-F / --body-file= -> 1, both named"
run_test test_quoted_path_fires "quoted --notes-file / --body-file -> 1"
run_test test_other_shared_scratch_fires "/var/tmp, /dev/shm, \$TMPDIR -> 1, all named"
run_test test_worktree_path_passes ".claude/tmp body path -> 0"
run_test test_non_publish_tmp_passes "/tmp redirect, no flag -> 0"
run_test test_flag_inside_word_passes "flag fused into a word -> 0"
run_test test_marker_exempts "lint-allow-shared-tmp-body -> 0"
run_test test_marker_exempts_only_its_own_line "marked + unmarked -> 1, unmarked named"
run_test test_empty_root_fails "0 files -> 1"
run_test test_missing_root_fails "nonexistent root -> 1"
run_test test_missing_tool_skips_77 "grep absent -> 77"
run_test test_live_tree_clean "live tree -> 0"
run_test test_live_protocol_checks_present "live before/after-create checks present"

generate_report
