#!/usr/bin/env bash
# Ratchet: every plugin Python tool has a pytest module (#1409, epic #1408).
#
# Each tracked plugins/**/*.py that is NOT a patterns.py port must have
# tests/python/test_<stem>.py, where <stem> is the basename minus `.py` with `-`
# mapped to `_` (the mapping tests/python/conftest.py documents). patterns.py
# ports are exempt: their contract is the CLI TSV shared with the bash fallback,
# pinned by tests/validate-python-ports.sh.
#
# tests/python-unit.baseline lists the tools that predate the harness. It may
# only shrink. Four failure directions, each proved by a negative fixture below:
#   untested       a tool not in the baseline has no module (a new tool)
#   retire         a baselined tool's module now exists (delete the entry)
#   stale          a baselined path is no longer tracked
#   port           a baselined path is a patterns.py port (never needs a module)
#   empty          a module exists but defines no test (`def test_*` or
#                  `class Test*`): existence alone would let a zero-byte file
#                  retire a tool with no coverage at all
# plus a non-vacuity floor: a corpus of zero tools fails rather than reading clean.
#
# A lint-* gate, so tests/lib/narrow.sh always runs it on narrowed pushes.
#
# Usage: tests/lint-python-unit-tests.sh            # the suite
#        tests/lint-python-unit-tests.sh --scan DIR # scan one git tree, print
#                                                   # violations, exit 1 on any

set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

BASELINE_REL="tests/python-unit.baseline"
TEST_DIR_REL="tests/python"

# module_for <path> — the test module path a tool must have.
module_for() {
    local base="${1##*/}"
    base="${base%.py}"
    command printf '%s/test_%s.py\n' "$TEST_DIR_REL" "$(command printf '%s' "$base" | command tr '-' '_')"
}

# has_tests <file> — true when the module defines at least one pytest test.
# A FILE grep, not a pipe, so -q is safe under pipefail.
has_tests() {
    command grep -Eq '^[[:space:]]*(async[[:space:]]+)?def[[:space:]]+test_|^[[:space:]]*class[[:space:]]+Test' "$1"
}

# scan <root> — print one `<direction>\t<path>\t<detail>` row per violation and
# a trailing `corpus\t<N>` row. Returns 1 on any violation, including N == 0.
scan() {
    local root="$1" tools baseline path module bad=0 n=0
    tools="$(command git -C "${root:?}" ls-files -- 'plugins/**/*.py' |
        command grep -v '/patterns\.py$' || true)"
    baseline=""
    if [ -f "$root/$BASELINE_REL" ]; then
        baseline="$(command grep -v -e '^#' -e '^[[:space:]]*$' "$root/$BASELINE_REL" || true)"
    fi

    while IFS= read -r path; do
        [ -n "$path" ] || continue
        n=$((n + 1))
        module="$(module_for "$path")"
        if [ -f "$root/$module" ]; then
            if ! has_tests "$root/$module"; then
                command printf 'empty\t%s\t%s defines no test_ function or Test class\n' "$path" "$module"
                bad=1
            fi
        elif ! command printf '%s\n' "$baseline" | command grep -Fx -- "$path" >/dev/null; then
            command printf 'untested\t%s\tno %s (and not in %s)\n' "$path" "$module" "$BASELINE_REL"
            bad=1
        fi
    done <<EOF_TOOLS
$tools
EOF_TOOLS

    while IFS= read -r path; do
        [ -n "$path" ] || continue
        case "$path" in
            */patterns.py | patterns.py)
                command printf 'port\t%s\tpatterns.py ports never need a module; delete the entry\n' "$path"
                bad=1
                continue
                ;;
        esac
        if ! command printf '%s\n' "$tools" | command grep -Fx -- "$path" >/dev/null; then
            command printf 'stale\t%s\tnot a tracked plugin tool; delete the entry\n' "$path"
            bad=1
            continue
        fi
        module="$(module_for "$path")"
        if [ -f "$root/$module" ]; then
            command printf 'retire\t%s\t%s exists; delete the entry\n' "$path" "$module"
            bad=1
        fi
    done <<EOF_BASE
$baseline
EOF_BASE

    command printf 'corpus\t%s\n' "$n"
    [ "$n" -gt 0 ] || bad=1
    return "$bad"
}

if [ "${1:-}" = "--scan" ]; then
    [ -n "${2:-}" ] || {
        command printf 'usage: %s --scan DIR\n' "$0" >&2
        exit 2
    }
    scan "$2"
    exit $?
fi

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "Python tools have pytest modules (ratchet)"

REAL_BASH="$(command -v bash)"
WORKDIR="$(command mktemp -d)"
trap 'command rm -rf "$WORKDIR"' EXIT

# Git's hook-exported environment, scrubbed so a pre-push run stays hermetic.
GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

SCAN_RC=0
SCAN_OUT=""

# run_scan <dir> — this script's --scan mode against a fixture tree.
run_scan() {
    SCAN_RC=0
    SCAN_OUT="$(/usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
        "$REAL_BASH" "$SCRIPT_DIR/lint-python-unit-tests.sh" --scan "$1" 2>&1)" || SCAN_RC=$?
}

# fixture <outvar> <file>... — a fresh git repo tracking the named files
# (each created empty). Baseline and module files are written by the caller.
fixture() {
    local __out="$1" dir f
    shift
    dir="$(command mktemp -d "$WORKDIR/fx.XXXXXX")"
    for f in "$@"; do
        case "$f" in */*) command mkdir -p "$dir/${f%/*}" ;; esac
        : >"$dir/$f"
    done
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${dir:?}" init -q
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${dir:?}" add -A
    printf -v "$__out" '%s' "$dir"
}

# module <dir> <name> — a test module that defines one test.
module() {
    command mkdir -p "$1/tests/python"
    command printf 'def test_it():\n    assert True\n' >"$1/tests/python/$2"
}

# baseline <dir> [path...] — write a baseline with a comment header, a blank
# line (both must be ignored), and the given entries.
baseline() {
    local dir="$1"
    shift
    command mkdir -p "$dir/tests"
    {
        command printf '# header comment\n\n'
        [ "$#" -eq 0 ] || command printf '%s\n' "$@"
    } >"$dir/$BASELINE_REL"
}

test_repo_is_clean() {
    run_scan "$REPO_ROOT"
    assert_equals "0" "$SCAN_RC" "the repo satisfies the ratchet"
    assert_not_contains "$SCAN_OUT" "untested" "no untested tool outside the baseline"
    assert_not_contains "$SCAN_OUT" "retire" "no baseline entry whose module exists"
    # Non-vacuity: the corpus must be the real tool set, not an empty glob.
    assert_true "command printf '%s\n' \"\$SCAN_OUT\" | command grep -E '^corpus	([5-9]|[1-9][0-9]+)$' >/dev/null" \
        "the scan saw the plugin tools (corpus >= 5, got: $(command printf '%s\n' "$SCAN_OUT" | command grep '^corpus' || true))"
}

test_green_control() {
    local fx
    fixture fx plugins/a/tools/new-tool.py plugins/a/tools/old.py plugins/a/x/patterns.py
    module "$fx" test_new_tool.py
    baseline "$fx" plugins/a/tools/old.py
    run_scan "$fx"
    assert_equals "0" "$SCAN_RC" "tested tool + baselined tool + exempt port is clean (hyphen maps to _)"
}

test_new_untested_tool_fails() {
    local fx
    fixture fx plugins/a/tools/brand-new.py
    baseline "$fx"
    run_scan "$fx"
    assert_equals "1" "$SCAN_RC" "a new tool with no module fails"
    assert_contains "$SCAN_OUT" "untested	plugins/a/tools/brand-new.py	no tests/python/test_brand_new.py" \
        "and names the tool and the module it needs"
}

test_baselined_tool_with_module_fails() {
    local fx
    fixture fx plugins/a/tools/old.py
    module "$fx" test_old.py
    baseline "$fx" plugins/a/tools/old.py
    run_scan "$fx"
    assert_equals "1" "$SCAN_RC" "a baseline entry whose module now exists fails"
    assert_contains "$SCAN_OUT" "retire	plugins/a/tools/old.py" "and asks for the entry's removal"
}

test_stale_baseline_entry_fails() {
    local fx
    fixture fx plugins/a/tools/kept.py
    module "$fx" test_kept.py
    baseline "$fx" plugins/a/tools/deleted.py
    run_scan "$fx"
    assert_equals "1" "$SCAN_RC" "a baseline entry for an untracked path fails"
    assert_contains "$SCAN_OUT" "stale	plugins/a/tools/deleted.py" "and names it"
}

test_baselined_port_fails() {
    local fx
    fixture fx plugins/a/x/patterns.py
    baseline "$fx" plugins/a/x/patterns.py
    run_scan "$fx"
    assert_equals "1" "$SCAN_RC" "a baselined patterns.py port fails"
    assert_contains "$SCAN_OUT" "port	plugins/a/x/patterns.py" "and names it"
}

test_empty_corpus_fails() {
    local fx
    fixture fx plugins/a/x/patterns.py README.md
    run_scan "$fx"
    assert_equals "1" "$SCAN_RC" "zero tools is a failure, not a clean scan"
    assert_contains "$SCAN_OUT" "corpus	0" "and reports the empty corpus"
}

test_empty_module_fails() {
    local fx
    fixture fx plugins/a/tools/hollow.py
    command mkdir -p "$fx/tests/python"
    command printf '"""docstring only, no tests."""\nimport os\n' >"$fx/tests/python/test_hollow.py"
    baseline "$fx"
    run_scan "$fx"
    assert_equals "1" "$SCAN_RC" "a module that defines no test does not count as coverage"
    assert_contains "$SCAN_OUT" "empty	plugins/a/tools/hollow.py" "and names it"
}

# The two non-`def` spellings has_tests accepts: a Test class and an async test.
test_class_and_async_tests_count() {
    local fx
    fixture fx plugins/a/tools/klass.py plugins/a/tools/aio.py
    command mkdir -p "$fx/tests/python"
    command printf 'class TestKlass:\n    def it(self):\n        pass\n' >"$fx/tests/python/test_klass.py"
    command printf 'async def test_aio():\n    pass\n' >"$fx/tests/python/test_aio.py"
    baseline "$fx"
    run_scan "$fx"
    assert_equals "0" "$SCAN_RC" "a Test class and an async def test_ both count as tests"
}

test_untracked_tool_is_ignored() {
    local fx
    fixture fx plugins/a/tools/tracked.py
    module "$fx" test_tracked.py
    : >"$fx/plugins/a/tools/scratch.py"
    baseline "$fx"
    run_scan "$fx"
    assert_equals "0" "$SCAN_RC" "an untracked scratch .py is not a shipped tool"
}

run_test test_repo_is_clean "this repo satisfies the ratchet (non-vacuous corpus)"
run_test test_green_control "green control: tested, baselined, and port files"
run_test test_new_untested_tool_fails "(a) a new tool without a module fails"
run_test test_baselined_tool_with_module_fails "(b) a baseline entry whose module exists fails"
run_test test_stale_baseline_entry_fails "a stale baseline entry fails"
run_test test_baselined_port_fails "a baselined patterns.py port fails"
run_test test_empty_corpus_fails "an empty corpus fails"
run_test test_empty_module_fails "a module with no test function fails"
run_test test_class_and_async_tests_count "a Test class or async test counts as a test"
run_test test_untracked_tool_is_ignored "untracked .py files are ignored"

generate_report
