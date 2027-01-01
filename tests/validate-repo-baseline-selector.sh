#!/usr/bin/env bash
# check-repo-baseline: one test selector for pre-push and CI (#1591, #1747).
#
# Fixtures for selector_rules.py and its bash twin, scanned by BOTH runtimes. As in
# validate-repo-baseline-detectors.sh, the WHOLE row set is compared, so a selector
# row on a neighbour's fixture fails here. tests/python/test_selector_rules.py covers
# the Python functions.
#
# SKIPS the python half (not the suite) without python3>=3.11.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "check-repo-baseline test-selector rules (#1591)"

# shellcheck source=tests/lib/repo-baseline-sandbox.sh
source "$SCRIPT_DIR/lib/repo-baseline-sandbox.sh"
# shellcheck source=bin/bounded-run.sh
source "$REPO_ROOT/bin/bounded-run.sh"

# The scaffold as rendered, whose entry point selects nothing.
render "$FX/scaffold-github" github

# --- one selector for both sides. Each fixture starts from a repo whose entry
# point always runs everything, then gives pre-push and CI their own way in.
PUSH_SEL=bin/select.sh
two_sides() { # pre-push-command ci-command; the scaffold's own command stays as it is
    command cp "$FX/scaffold-github/tests/run.sh" tests/run.sh
    [ "$1" = "bash tests/run.sh" ] || edit lefthook.yml "s#bash tests/run.sh#$1#"
    [ "$2" = "just test" ] || edit "$CI" "s#just test#$2#"
}
selector_script() { # path — a complete selector that hands over to the entry point
    {
        selector
        echo 'bash tests/run.sh'
    } >"$1"
}

fixture selector-shared-script ""
two_sides 'bash bin/select.sh' 'bash bin/select.sh'
selector_script "$PUSH_SEL"

# Both wrappers source one mapping through a variable the scan cannot evaluate, as
# librarian's do. Neither wrapper has to be the shared file itself.
fixture selector-shared-library ""
two_sides 'bash bin/push.sh' 'bash bin/ci.sh'
command mkdir lib
selector >lib/map.sh
printf '. "$HERE/lib/map.sh"\nbash tests/run.sh\n' >bin/push.sh
printf '. "$HERE/lib/map.sh"\nbash tests/run.sh\n' >bin/ci.sh

# Each side finds its own changed paths but hands them to one script. The entry
# point does not count as that script (selector-different-inline).
fixture selector-shared-consumer ""
two_sides 'git diff --name-only @{push} | bash bin/pick.sh' 'git diff --name-only origin/main | bash bin/pick.sh'
printf 'bash tests/run.sh\n' >bin/pick.sh
printf '      - run: run_full=1\n        if: contains(labels, "full")\n' >>"$CI"

fixture selector-shared-python ""
two_sides 'python3 bin/select_tests.py; just test' 'python3 bin/select_tests.py --ci'
printf 'LABEL = "ci::full-tests"\nFULL_SUITE = ["tests"]\nchanged_paths = []\n' >bin/select_tests.py
printf '      - run: bash tests/run.sh\n' >>"$CI"

# The tool is not the test entry point, which is its own finding.
fixture selector-shared-tool "missing-test-entry lefthook.yml MEDIUM
missing-test-entry $CI MEDIUM"
two_sides 'pytest --testmon' 'pytest -q --testmon $FULL_SUITE'
printf '    env:\n      FULL: contains(labels, "full")\n' >>"$CI"

fixture selector-shared-recipe ""
two_sides 'just picked' 'just picked'
printf 'picked:\n    git diff --name-only | xargs bash tests/run.sh || just run-full ci::full-tests\n    FULL_SUITE=1\n' >>justfile

fixture selector-push-only "unshared-test-selector $CI MEDIUM"
two_sides 'bash bin/select.sh' 'just test'
selector_script "$PUSH_SEL"

fixture selector-ci-only "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'bash tests/run.sh' 'bash bin/select.sh'
selector_script "$PUSH_SEL"

fixture selector-different "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'bash bin/select.sh' 'bash bin/ci-pick.sh'
selector_script "$PUSH_SEL"
selector_script bin/ci-pick.sh

# Two copies are two selectors, in any language. The bare `//` line is a comment.
fixture selector-different-js "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'node bin/a.js; just test' 'node bin/b.js; just test'
printf '//\nconst changed_paths = [];\nconst label = "ci::full-tests";\nconst FULL_SUITE = 1;\n' >bin/a.js
command cp bin/a.js bin/b.js

# Copies stay two selectors when the diff sits inside a message, which the scan
# rewrites as it follows the script.
fixture selector-different-logged "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'bash bin/select.sh' 'bash bin/ci-pick.sh'
for f in "$PUSH_SEL" bin/ci-pick.sh; do
    printf 'echo "files: $(git diff --name-only $BASE)"\n' >"$f"
    selector >>"$f"
    echo 'bash tests/run.sh' >>"$f"
done

# One name in two directories is two selectors, and so is one name for two
# consumers of an inline diff.
fixture selector-same-name "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'bash bin/select.sh' 'bash ./ci/select.sh'
command mkdir ci
selector_script "$PUSH_SEL"
selector_script ci/select.sh

fixture selector-same-name-rooted "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'bash $ROOT/bin/select.sh' 'bash $ROOT/ci/select.sh'
command mkdir ci
selector_script "$PUSH_SEL"
selector_script ci/select.sh

fixture selector-same-name-consumer "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'git diff --name-only @{push} | bash bin/pick.sh' 'git diff --name-only origin/main | bash ci/pick.sh'
command mkdir ci
printf 'bash tests/run.sh\n' | command tee bin/pick.sh >ci/pick.sh
printf '      - run: run_full=1\n        if: contains(labels, "full")\n' >>"$CI"
printf '    full-suite:\n      run: "true"\n' >>lefthook.yml

# An unrelated script that shares the entry point's name is not on either side.
fixture selector-unrelated-name "untiered-tests lefthook.yml MEDIUM"
two_sides 'bash tests/run.sh' 'bash tests/run.sh'
command mkdir -p examples/x
selector >examples/x/run.sh

# Two selecting tools are two selectors.
fixture selector-different-tool "missing-test-entry lefthook.yml MEDIUM
missing-test-entry $CI MEDIUM
unshared-test-selector lefthook.yml MEDIUM"
two_sides 'pytest --testmon $FULL_SUITE' 'nx affected -t test $FULL_SUITE'
printf '    env:\n      FULL: contains(labels, "full")\n' >>"$CI"

# One tool in two spellings, whose only fallback is the entry point with --all.
fixture selector-tool-spelling ""
two_sides 'jest --changedSince=main; bash tests/run.sh --all' 'jest --changed-since=main; bash tests/run.sh --all'
printf '    env:\n      FULL: contains(labels, "full")\n' >>"$CI"

fixture selector-nx "missing-test-entry lefthook.yml MEDIUM
missing-test-entry $CI MEDIUM"
two_sides 'nx affected -t test || nx run-many --all -t test' 'nx  affected -t test'
printf '    env:\n      FULL: contains(labels, "full")\n' >>"$CI"

# Neither --all here runs every test.
fixture selector-unrelated-all "incomplete-test-selector lefthook.yml MEDIUM"
two_sides 'jest --changedSince=main; bash tests/run.sh --all-targets' 'jest --changedSince=main; bash tests/run.sh'
printf '      - run: git fetch --all\n    env:\n      FULL: contains(labels, "full")\n' >>"$CI"

# Only CI's selector is incomplete, so only CI gets the fallback row.
fixture selector-one-incomplete "unshared-test-selector lefthook.yml MEDIUM
incomplete-test-selector $CI MEDIUM"
two_sides 'bash bin/select.sh' 'bash bin/ci-pick.sh'
selector_script "$PUSH_SEL"
printf 'git diff --name-only | xargs bash tests/run.sh\nLABEL=ci::full-tests\n' >bin/ci-pick.sh

# The fallback sits on the hook line, not in the selecting script.
fixture selector-fallback-at-call ""
two_sides 'bash bin/select.sh || bash tests/run.sh --all' 'bash bin/select.sh'
printf 'git diff --name-only | xargs bash tests/run.sh\nLABEL=ci::full-tests\n' >"$PUSH_SEL"

# A directory the scan cannot read leaves the name, which both sides share.
for how in variable dotdot; do
    fixture "selector-dir-$how" ""
    dir='$A/$B'
    [ "$how" = variable ] || dir=bin/../ci
    two_sides "bash $dir/select.sh; just test" "bash $dir/select.sh; just test"
    command mkdir ci
    selector_script "$PUSH_SEL"
    selector_script ci/select.sh
done

# A path with a space is never matched, so that script does not count as reached.
fixture selector-dir-space "untiered-tests lefthook.yml MEDIUM"
two_sides 'bash $A/$B/select.sh; just test' 'bash $A/$B/select.sh; just test'
command mkdir "my dir"
selector_script "my dir/select.sh"

# Both sides hand their diff to one script that is not in the repo.
fixture selector-untracked-consumer ""
two_sides 'git diff --name-only @{push} | bash gen/pick.sh; just test' 'git diff --name-only origin/main | bash gen/pick.sh; just test'
printf '      - run: run_full=1\n        if: contains(labels, "full")\n' >>"$CI"

# Every wording that counts as a fallback, with the label worded the other way.
for how in full-run full-matrix fall-back falls-open falling-back; do
    fixture "selector-says-$how" ""
    two_sides 'bash bin/select.sh' 'bash bin/select.sh'
    printf 'git diff --name-only | xargs bash tests/run.sh || echo "%s"\n' "$how" >"$PUSH_SEL"
    printf '    env:\n      ALL: full_labels\n' >>"$CI"
done

# The other side runs no tests at all: the selector is still on one side only, and
# it is still checked.
fixture selector-ci-runs-nothing "missing-test-entry $CI MEDIUM
unshared-test-selector $CI MEDIUM
incomplete-test-selector lefthook.yml MEDIUM"
two_sides 'git diff --name-only | xargs bash tests/run.sh' 'true'

fixture selector-push-runs-nothing "missing-test-entry lefthook.yml MEDIUM
unshared-test-selector lefthook.yml MEDIUM
incomplete-test-selector $CI MEDIUM
incomplete-test-selector $CI MEDIUM"
two_sides 'true' 'git diff --name-only | xargs bash tests/run.sh'

# With no CI there are not two files to compare, but the selector is still checked.
fixture selector-no-ci "missing-ci-config $CI HIGH
incomplete-test-selector lefthook.yml MEDIUM"
two_sides 'git diff --name-only | xargs bash tests/run.sh' 'just test'
command rm "$CI"

# One command on both sides is one selector, however each file quotes or lists it.
for how in plain quoted; do
    fixture "selector-same-command-$how" ""
    q=
    [ "$how" = plain ] || q='"'
    two_sides 'npx turbo run test --affected $FULL_SUITE; just test' "${q}npx turbo run test --affected \$FULL_SUITE; just test$q"
    printf '    env:\n      FULL: contains(labels, "full")\n' >>"$CI"
done

# Every name the entry point can have is left out, not only run.sh.
for name in run-all run_all; do
    fixture "selector-different-inline-$name" "unshared-test-selector lefthook.yml MEDIUM"
    two_sides "git diff --name-only @{push} | bash tests/$name.sh \$FULL_SUITE" "git diff --name-only origin/main | bash tests/$name.sh \$FULL_SUITE"
    command mv tests/run.sh "tests/$name.sh"
    edit justfile "s#tests/run[.]sh#tests/$name.sh#"
    printf '    env:\n      FULL: contains(labels, "full")\n' >>"$CI"
done

# The entry point alone does not make two inline selectors one.
fixture selector-different-inline "unshared-test-selector lefthook.yml MEDIUM
incomplete-test-selector lefthook.yml MEDIUM
incomplete-test-selector $CI MEDIUM
incomplete-test-selector $CI MEDIUM"
two_sides 'git diff --name-only @{push} | xargs bash tests/run.sh' 'git diff --name-only origin/main | xargs bash tests/run.sh'

# One shared selector gets one fallback row, not one per side. The label's own line
# mentions the full suite, which is the override and not the fallback.
fixture selector-no-fallback "incomplete-test-selector lefthook.yml MEDIUM"
two_sides 'bash bin/select.sh' 'bash bin/select.sh'
printf 'case "$PR_LABELS" in *ci::full-tests*) full_suite=1 ;; esac\ngit diff --name-only | xargs bash tests/run.sh\n' >"$PUSH_SEL"

# A comment that claims the fallback is not one.
fixture selector-fallback-in-comment "incomplete-test-selector lefthook.yml MEDIUM"
two_sides 'bash bin/select.sh' 'bash bin/select.sh'
printf '# falls back to the full suite\ngit diff --name-only | xargs bash tests/run.sh # ci::full-tests\nLABEL=ci::full-tests\n' >"$PUSH_SEL"

fixture selector-no-label "incomplete-test-selector $CI MEDIUM"
two_sides 'bash bin/select.sh' 'bash bin/select.sh'
selector_script "$PUSH_SEL"
edit "$PUSH_SEL" '/ci::full-tests/d'

# A diff that only feeds a linter selects no tests.
fixture selector-lints-only "untiered-tests lefthook.yml MEDIUM"
two_sides 'bash tests/run.sh' 'just test'
printf '    changed-lint:\n      skip:\n        - run: "! command -v shellcheck"\n      run: git diff --name-only | xargs shellcheck\n' >>lefthook.yml

# A selecting line on one side of a repo with no code: no selector row.
fixture no-code-selector ""
command rm -r bin/a.py bin/b.sh tests ruff.toml
edit justfile '/tests.run.sh/d'
edit lefthook.yml 's#bash tests/run.sh#git diff --name-only#'

scan_all

test_selector_rows_name_both_sides() {
    local name row
    for name in push-only ci-only different; do
        row="$(command cat "$OUT/selector-$name.sh.raw")"
        assert_contains "$row" "bin/select.sh" "selector-$name names the selector"
        assert_contains "$(printf "%s" "$row" | command cut -f4)" "lefthook.yml" "selector-$name names the hook file"
        assert_contains "$(printf '%s' "$row" | command cut -f4)" "$CI" "selector-$name names the CI file"
    done
    assert_contains "$(command cat "$OUT/selector-different.sh.raw")" \
        "pre-push (lefthook.yml via bin/select.sh) and CI ($CI via bin/ci-pick.sh)" "two selectors are both named"
    assert_contains "$(command cat "$OUT/selector-ci-only.sh.raw")" \
        "pre-push (lefthook.yml) shows no test selector" "the side without one is named"
    assert_contains "$(command cat "$OUT/selector-no-fallback.sh.raw")" "no full-suite fallback" "the fallback gap is named"
    assert_contains "$(command cat "$OUT/selector-no-label.sh.raw")" "ci::full-tests" "the label gap is named"
}

# The fallback check reads a selector's lines whole. A long word with a dash in it
# must not take time with the square of its length (#1607).
test_long_all_line_is_quick() {
    local impl cmd rc out d="$WORKDIR/longall"
    command cp -R "$FX/selector-no-fallback" "$d"
    command awk 'BEGIN { printf "git fetch --all "; while (i++ < 400000) printf "a-"; print "" }' >>"$d/$PUSH_SEL"
    for impl in $IMPLS; do
        cmd="env PATTERNS_FORCE_BASH=1 bash $SK/patterns.sh"
        [ "$impl" = sh ] || cmd="python3 $SK/patterns.py"
        rc=0
        out="$(cd "$d" && bounded_run 30 $cmd "$WORKDIR/list")" || rc=$?
        assert_equals "0" "$rc" "$impl: the line is scanned in time (124 is a timeout)"
        assert_equals "$(command cat "$OUT/selector-no-fallback.$impl.raw")" "${out//"$d"/$FX/selector-no-fallback}" \
            "$impl: and changes no row"
    done
}

# This repo is the reference selector (bin/ci-select.sh, tests/lib/narrow.sh), so a
# row here is a false one. A copy without the pre-push script must get a row, which
# proves the scan reads this repo at all.
test_librarian_selector_is_silent() {
    local impl cmd out broken="$WORKDIR/librarian"
    command mkdir "$broken"
    command git -C "$REPO_ROOT" checkout-index -a --prefix="$broken/"
    command rm "$broken/bin/lefthook/pre-push/quality-gates.sh"
    command git -C "${broken:?}" init -q .
    command git -C "${broken:?}" add -A
    for impl in $IMPLS; do
        cmd="env PATTERNS_FORCE_BASH=1 bash $SK/patterns.sh"
        [ "$impl" = sh ] || cmd="python3 $SK/patterns.py"
        out="$(cd "$broken" && $cmd "$WORKDIR/list" 2>/dev/null)"
        assert_contains "$out" "missing-test-entry" "$impl: a librarian with no pre-push script gets a row"
        out="$(cd "$REPO_ROOT" && $cmd "$WORKDIR/list" 2>/dev/null)"
        assert_equals "0" "$?" "$impl: librarian was scanned"
        assert_not_contains "$out" "test-selector" "$impl: librarian has one complete selector"
        assert_not_contains "$out" "untiered-tests" "$impl: and it is seen as a selector"
        assert_not_contains "$out" "missing-test-entry" "$impl: its pre-push is followed to the entry point"
    done
}

for CASE in $NAMES; do run_test test_fixture "fixture: $CASE"; done
run_test test_python_half_ran "the Python scanner is tested as well as the bash fallback"
run_test test_selector_rows_name_both_sides "a selector row names both sides"
run_test test_long_all_line_is_quick "a long line in a selector cannot stall the scan"
run_test test_librarian_selector_is_silent "librarian's own selector yields no row"

generate_report
