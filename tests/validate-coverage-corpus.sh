#!/usr/bin/env bash
# Coverage-corpus completeness gate (issue #748).
#
# THE DEFECT THIS EXISTS TO CATCH. tests/coverage-python.sh built its corpus from
# a single `find "$PLUGINS_DIR" -name 'patterns.py'`. Every Python file we ship
# that is not named patterns.py was therefore never executed under `coverage run`
# — no fixture, no driver, no measurement. Five had accumulated: sizing.py,
# split-verify.py, autonomy-resolve.py, golem-event-listener.py, and plan-lens.py
# (which landed AFTER #748 was filed and fell into the same hole while the issue
# describing that hole sat open — the sharpest possible demonstration).
#
# The bug was never "four files were missed". It was that the corpus was keyed on
# a FILENAME CONVENTION, so falling outside the convention was SILENT: no error,
# no warning, a green coverage job, and a Codecov report that simply did not
# mention the file. Adding drivers for those five fixes today's instance; it does
# nothing about the next scanner someone writes that is not named patterns.py.
#
# So this gate re-keys the check on "every Python file we ship" and asserts
#
#     { plugins/**/*.py }  ==  { patterns.py ports }  ∪  { NON_PATTERNS_TOOLS }
#                              ∪  { IMPORTED_MODULES }  ∪  { pytest-tested tools }
#
# The last set (#1409): a tool with a tests/python/test_<stem>.py module is
# measured by pytest-cov (Codecov flag `python-unit`), so epic #1408's children
# RETIRE it from NON_PATTERNS_TOOLS as its module lands — and must: a tool in both
# is double-measured, and fails test_no_double_measurement below.
#
# in BOTH directions:
#
#   * a shipped .py in neither set -> UNDRIVEN. The regression #748 fixes.
#   * a NON_PATTERNS_TOOLS entry with no file -> STALE. A rename or deletion that
#     left the declaration behind, which would otherwise sit there looking like
#     coverage of something that no longer exists.
#
# WHY A STATIC GATE AND NOT A CHECK INSIDE coverage-python.sh. That script skips
# whenever coverage.py is absent — which is most laptops, and (until #748) was
# every CI run. A completeness check living inside it would inherit that skip and
# be inert exactly when it mattered. This gate needs no python3 and no
# coverage.py: it reads two file lists and compares them. So it runs in
# tests/run-all.sh, gating CI and pre-push unconditionally.
#
# It deliberately does NOT verify that a declared tool is driven WELL — that its
# driver reaches meaningful branches. Coverage percentages answer that, and a gate
# that tried would be asserting on the numbers Codecov already reports. This one
# answers only the binary question the old corpus could not: is every shipped
# Python file accounted for at all?
#
# Pure bash-3.2 + coreutils + grep; no network, no jq, no python3.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

COVERAGE_SH="$SCRIPT_DIR/coverage-python.sh"

# The driver fragment (#779). The bespoke drivers for the non-patterns.py tools
# moved OUT of coverage-python.sh into this file; test_declared_tools_have_drivers
# must search both, or every declared tool reads as undriven and this gate fails
# for a reason that has nothing to do with the defect it exists to catch.
#
# The DECLARATIONS (NON_PATTERNS_TOOLS / IMPORTED_MODULES) stay in the entry
# point, so the _parse_list readers above are deliberately NOT extended — only
# the driver-invocation search below spans the two files.
DRIVERS_SH="$SCRIPT_DIR/python-corpus/90-workflow-tool-drivers.sh"

test_suite "Coverage corpus completeness (#748)"

WORKDIR_CC="$(command mktemp -d)"
trap 'command rm -rf "$WORKDIR_CC"' EXIT

# --- readers -----------------------------------------------------------------

# shipped_python_files — every .py under plugins/, repo-relative, sorted.
shipped_python_files() {
    (cd "$REPO_ROOT" && command find plugins -type f -name '*.py' 2>/dev/null | command sort)
}

# patterns_ports — the subset the glob-driven loop in coverage-python.sh reaches.
patterns_ports() {
    (cd "$REPO_ROOT" && command find plugins -type f -name 'patterns.py' 2>/dev/null | command sort)
}

# declared_tools — the NON_PATTERNS_TOOLS list parsed out of coverage-python.sh.
#
# Parsed with a pure-bash line walk rather than sed: the repo targets BSD sed on
# macOS, where the GNU range/regex spellings this would want are literals (see
# CLAUDE.md § runtime policy, #679). A `\|` or `\s` here would silently match
# nothing, on exactly one platform. An empty list is valid today, so that would
# read as "nothing declared"; hence the walker's found/not-found status.
declared_tools() {
    _parse_list 'NON_PATTERNS_TOOLS="'
}

# imported_modules — the IMPORTED_MODULES list: library modules with no CLI,
# measured transitively through an importer that IS driven. Same parse.
imported_modules() {
    _parse_list 'IMPORTED_MODULES="'
}

# pytest_tested_tools [test-dir] — shipped tools with a pytest module, by the
# stem rule tests/lint-python-unit-tests.sh enforces (basename minus .py, `-`
# mapped to `_`). The dir argument exists for the load-bearing check below.
pytest_tested_tools() {
    local test_dir="${1:-$REPO_ROOT/tests/python}" path stem
    shipped_python_files | while IFS= read -r path; do
        stem="${path##*/}"
        stem="$(printf '%s' "${stem%.py}" | command tr '-' '_')"
        [ ! -f "$test_dir/test_${stem}.py" ] || printf '%s\n' "$path"
    done
}

# accounted_files [test-dir] — the union every shipped .py must fall in.
accounted_files() {
    printf '%s\n%s\n%s\n%s\n' "$(patterns_ports)" "$(declared_tools)" \
        "$(imported_modules)" "$(pytest_tested_tools "$@")" |
        command grep -v '^[[:space:]]*$' | command sort -u
}

# _parse_list <opening-token> [file] — shared walker for both declarations.
# Prints the entries, sorted. An EMPTY list is valid and prints nothing. Returns
# 1 when the declaration is absent or its closing quote is, so that "nothing
# declared" and "could not read the declaration" stay distinguishable.
_parse_list() {
    local entries
    entries="$(_walk_list "$@")" || return 1
    printf '%s\n' "$entries" | { command grep -v '^[[:space:]]*$' || true; } | command sort
}

_walk_list() {
    local token="$1" file="${2:-$COVERAGE_SH}" line state="absent"
    while IFS= read -r line; do
        if [ "$state" = "absent" ]; then
            case "$line" in
                "$token"*) line="${line#"$token"}" ;;
                *) continue ;;
            esac
            state="open"
            # `NAME="\` — a line continuation, so this line holds no path.
            [ "$line" != "\\" ] || continue
        fi
        case "$line" in
            *'"')
                # Closing line: strip the trailing quote and emit the path.
                printf '%s\n' "${line%\"}"
                state="closed"
                break
                ;;
            *) printf '%s\n' "$line" ;;
        esac
    done <"$file"
    [ "$state" = "closed" ]
}

# --- tests -------------------------------------------------------------------

# The gate's own inputs must be non-empty. Without this, a `find` that matched
# nothing (a moved plugins/ dir, a botched path) would make every set-difference
# below trivially empty and the suite would pass while checking nothing — the
# tautological-pass shape.
test_inputs_non_empty() {
    local shipped ports found
    shipped="$(shipped_python_files)"
    ports="$(patterns_ports)"

    assert_not_empty "$shipped" "Shipped Python file list is non-empty (gate is not a no-op)"
    assert_not_empty "$ports" "patterns.py port list is non-empty"

    # The two declarations may be EMPTY (every tool has a pytest module, #1412),
    # but each must be FOUND: an unreadable one would also look empty.
    found=yes
    declared_tools >/dev/null || found=no
    assert_equals "yes" "$found" "NON_PATTERNS_TOOLS is found in coverage-python.sh"
    found=yes
    imported_modules >/dev/null || found=no
    assert_equals "yes" "$found" "IMPORTED_MODULES is found in coverage-python.sh"
}

# parse_case <label> <want-status> <want-entries> <file-text> — run the parser
# over a fixture. A decoy assignment follows each one, so a walk that misses the
# closing quote picks up the decoy.
parse_case() {
    local label="$1" want_rc="$2" want="$3" fixture="$WORKDIR_CC/parse.sh" got rc=0
    printf '%s\nDECOY="x"\n' "$4" >"$fixture"
    got="$(_parse_list 'NON_PATTERNS_TOOLS="' "$fixture")" || rc=$?
    assert_equals "$want_rc" "$rc" "$label: status"
    assert_equals "$want" "$got" "$label: entries"
}

test_parser_tells_empty_from_missing() {
    local nl='
'
    parse_case "empty, one line" 0 "" 'NON_PATTERNS_TOOLS=""'
    parse_case "empty, continued" 0 "" "NON_PATTERNS_TOOLS=\"\\${nl}\""
    parse_case "two entries" 0 "a.py${nl}b.py" "NON_PATTERNS_TOOLS=\"\\${nl}b.py${nl}a.py\""
    parse_case "missing" 1 "" 'OTHER_TOOLS="a.py"'
    parse_case "only mentioned in a comment" 1 "" '# NON_PATTERNS_TOOLS="a.py"'

    # No decoy here: its quote would close the list.
    local rc=0
    printf 'NON_PATTERNS_TOOLS="\\\na.py\n' >"$WORKDIR_CC/open.sh"
    _parse_list 'NON_PATTERNS_TOOLS="' "$WORKDIR_CC/open.sh" >/dev/null || rc=$?
    assert_equals 1 "$rc" "unterminated: status"
}

# THE POINT OF THE GATE. A shipped .py that is neither a patterns.py port nor a
# declared tool is measured by nothing.
test_no_undriven_python_file() {
    local shipped covered undriven
    shipped="$(shipped_python_files)"
    covered="$(accounted_files)"
    undriven="$(command comm -23 <(printf '%s\n' "$shipped") <(printf '%s\n' "$covered"))"

    assert_equals "" "$undriven" \
        "Every shipped Python file is accounted for (patterns.py port, NON_PATTERNS_TOOLS, IMPORTED_MODULES, or a tests/python/ module)"
    if [ -n "$undriven" ]; then
        printf '    unaccounted (give it a driver + NON_PATTERNS_TOOLS entry, or list it in IMPORTED_MODULES if a driven tool imports it):\n' >&2
        printf '      %s\n' $undriven >&2
    fi
}

# The pytest arm must be LOAD-BEARING, not decorative (#1409): with no test
# modules at all, the retired tool must read as undriven. Otherwise the arm could
# be silently empty (a broken stem rule, a moved tests/python) while every tool
# it should account for still passed through some other set.
test_pytest_arm_is_load_bearing() {
    local tested without empty="$WORKDIR_CC/no-tests"
    command mkdir -p "$empty"
    tested="$(pytest_tested_tools)"
    assert_contains "$tested" "plugins/workflow/scripts/autonomy-resolve.py" \
        "the seed tool is found through its pytest module (hyphen maps to _)"
    without="$(command comm -23 <(shipped_python_files) <(accounted_files "$empty"))"
    assert_contains "$without" "plugins/workflow/scripts/autonomy-resolve.py" \
        "with no test modules, the retired tool is undriven (the arm is what accounts for it)"
}

# A tool measured by BOTH a corpus driver and a pytest module is double-counted:
# its child of #1408 retires the driver and its NON_PATTERNS_TOOLS entry together.
test_no_double_measurement() {
    local both
    both="$(command comm -12 <(declared_tools) <(pytest_tested_tools | command sort))"
    assert_equals "" "$both" \
        "No NON_PATTERNS_TOOLS entry also has a tests/python/ module (retire its driver)"
}

# The other direction: a declaration pointing at a file that no longer exists.
test_no_stale_declaration() {
    local shipped declared stale
    shipped="$(shipped_python_files)"
    declared="$(printf '%s\n%s\n' "$(declared_tools)" "$(imported_modules)" |
        command grep -v '^[[:space:]]*$' | command sort -u)"
    stale="$(command comm -13 <(printf '%s\n' "$shipped") <(printf '%s\n' "$declared"))"

    assert_equals "" "$stale" \
        "Every declared entry (both lists) names a file that exists"
    if [ -n "$stale" ]; then
        printf '    stale declarations (renamed or deleted — drop them from NON_PATTERNS_TOOLS):\n' >&2
        printf '      %s\n' $stale >&2
    fi
}

# A declared entry must not be a patterns.py port: those are reached by the glob
# loop already, and declaring one would double-count it while implying it needs a
# bespoke driver it does not have.
test_declared_are_not_patterns_ports() {
    local declared overlap
    declared="$(declared_tools)"
    overlap="$(printf '%s\n' "$declared" | command grep '/patterns\.py$' || true)"

    assert_equals "" "$overlap" \
        "NON_PATTERNS_TOOLS holds no patterns.py port (those are glob-driven already)"
}

# Every declared tool must actually be INVOKED by a driver in the script.
# Declaring a file without writing its driver would satisfy the set comparison
# above while measuring nothing — the same silent hole one level in.
#
# THE MATCH MUST BE AN INVOCATION, NOT A MENTION. An earlier version of this
# check counted occurrences of the basename anywhere in coverage-python.sh and
# required >= 2. That threshold was already met by prose alone — the file's
# header comment names every tool, and the NON_PATTERNS_TOOLS entry is itself a
# second hit — so deleting a tool's entire driver block left the gate GREEN while
# the tool went back to being unmeasured. Verified by mutation: with the whole
# sizing.py driver removed, the old check still passed. A gate that cannot fail
# for the reason it exists is worse than no gate, because its comment asserts a
# guarantee the code does not provide.
#
# So resolve the driver's `*_PY` variable from its assignment, then require that
# variable to be passed to a real run_coverage invocation.
#
# The invocations are LINE-CONTINUED — `run_coverage run --parallel-mode ... \`
# on one line, `"$MIGRATE_PY" check ...` on the next — so the match must
# run over logical lines, not physical ones. Comment lines are dropped first, and
# backslash-continuations are then joined, so prose describing a driver can never
# stand in for one and a real multi-line invocation is still seen.
test_declared_tools_have_drivers() {
    local declared tool base var joined sources missing=""
    declared="$(declared_tools)"

    # The searchable body: the entry point and the driver fragment, CONCATENATED
    # INTO ONE STREAM (#779).
    #
    # `cat` into the pipe rather than passing both paths to grep, and the
    # difference is load-bearing rather than stylistic: grep prefixes every match
    # with `filename:` as soon as it is given two or more files, so the `sed
    # 's/=.*$//'` below would yield `tests/coverage-python.sh:MIGRATE_PY` instead
    # of `MIGRATE_PY`. Every tool would then resolve to a variable name that does
    # not exist, be reported `no-driver-variable`, and this gate would fail on a
    # perfectly well-driven corpus. Concatenated content has no filenames in it
    # and cannot acquire that prefix.
    sources="$(command cat "$COVERAGE_SH" "$DRIVERS_SH" 2>/dev/null)"

    # Strip comment-only lines, then fold continuations into logical lines.
    joined="$(printf '%s\n' "$sources" | command grep -v '^[[:space:]]*#' |
        command awk '{
            line = line $0
            if (sub(/\\$/, "", line)) { next }
            print line
            line = ""
        }
        END { if (line != "") print line }')"
    while IFS= read -r tool; do
        [ -n "$tool" ] || continue
        base="${tool##*/}"

        # The variable whose assignment ends in this basename, e.g.
        # `MIGRATE_PY="$PLUGINS_DIR/review-audit/skills/okf-migrate/migrate.py"` -> MIGRATE_PY.
        # POSIX classes only (BSD grep has no \w), and the `=` boundary is what
        # keeps this matching an assignment rather than any mention.
        var="$(printf '%s\n' "$sources" |
            command grep -E "^[[:space:]]*[A-Z_][A-Z0-9_]*=\"[^\"]*/${base}\"" 2>/dev/null |
            command head -1 |
            command sed -e 's/^[[:space:]]*//' -e 's/=.*$//')"

        if [ -z "$var" ]; then
            missing="$missing $tool(no-driver-variable)"
            continue
        fi

        # That variable must reach a real invocation, on the joined logical lines.
        if ! printf '%s\n' "$joined" |
            command grep -E "run_coverage.*\"\\\$${var}\"" >/dev/null 2>&1; then
            missing="$missing $tool(declared-but-never-invoked)"
        fi
    done <<EOF
$declared
EOF

    assert_equals "" "$missing" \
        "Every declared tool is INVOKED by a run_coverage driver (not merely mentioned)"
}

# An IMPORTED_MODULES entry earns its exemption ONLY by actually being imported.
# The list says "measured transitively", and that claim is worth exactly as much
# as the import that backs it: a module nothing imports is measured by nothing,
# and listing it would be a silent exemption — precisely the shape #748 exists to
# prevent, re-entering through the door built to accommodate a legitimate case.
#
# So require a sibling .py in the SAME directory to import the module by name.
# Same-directory is the real constraint, not a shortcut: these modules are reached
# via a sys.path insert of the file's own dir (they exist as deliberate per-plugin
# duplicates precisely because a cross-plugin import is impossible), so an
# importer anywhere else could not load this copy.
test_imported_modules_are_imported() {
    local imported module dir stem missing=""
    imported="$(imported_modules)"

    # No entries is a legitimate state (nothing but CLI tools shipped), not a
    # failure — the loop simply does nothing.
    while IFS= read -r module; do
        [ -n "$module" ] || continue
        dir="$REPO_ROOT/$(dirname "$module")"
        stem="$(basename "$module" .py)"

        # `import X` or `from X import ...`, in any sibling EXCEPT the module
        # itself (a file importing its own name proves nothing).
        if ! (cd "$dir" 2>/dev/null && command grep -lE \
            "^[[:space:]]*(from[[:space:]]+${stem}[[:space:]]+import|import[[:space:]]+${stem})" \
            ./*.py 2>/dev/null | command grep -qv "^\./${stem}\.py$"); then # lint-allow-pipe-grep-q: the upstream grep -l exit status IS the signal — no sibling matched means no importer
            missing="$missing $module"
        fi
    done <<EOF
$imported
EOF

    assert_equals "" "$missing" \
        "Every IMPORTED_MODULES entry is imported by a sibling scanner (else nothing measures it)"
    if [ -n "$missing" ]; then
        printf '    listed as imported, but no sibling imports it:\n' >&2
        printf '      %s\n' $missing >&2
    fi
}

# The DRIVER fragment (#779) must be SOURCED: a declared tool whose driver block
# never runs is measured by nothing. Running the script would show it, but that
# needs coverage.py, so the wiring is asserted statically for hosts that skip.
test_workflow_fragment_is_wired() {
    assert_file_exists "$DRIVERS_SH" "The workflow-tool driver fragment exists"
    assert_file_contains "$COVERAGE_SH" "90-workflow-tool-drivers" \
        "coverage-python.sh sources the 90-workflow-tool-drivers fragment"
}

run_test test_inputs_non_empty "Gate inputs are non-empty"
run_test test_parser_tells_empty_from_missing "The parser tells an empty list from a missing one"
run_test test_no_undriven_python_file "No shipped Python file is undriven"
run_test test_pytest_arm_is_load_bearing "The pytest-module arm is load-bearing"
run_test test_no_double_measurement "No tool is measured by both a driver and pytest"
run_test test_no_stale_declaration "No stale NON_PATTERNS_TOOLS declaration"
run_test test_declared_are_not_patterns_ports "Declared tools exclude patterns.py ports"
run_test test_declared_tools_have_drivers "Declared tools have drivers"
run_test test_imported_modules_are_imported "Imported modules are actually imported"
run_test test_workflow_fragment_is_wired "Workflow-tool driver fragment is wired"

generate_report
