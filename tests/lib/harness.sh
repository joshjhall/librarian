#!/usr/bin/env bash
# Minimal, self-contained test harness for the librarian quality gates.
#
# This is a dependency-light vendoring of just the assertion + reporting
# surface the relocated skill/agent structural gates use. It deliberately
# does NOT pull in the containers test framework (which is Docker-coupled and
# sources eight assertion modules). Everything the gates call lives here:
#
#   test_suite / run_test / generate_report   — suite + per-test tracking
#   assert_true                               — eval a command, message heuristic
#   assert_equals / assert_not_empty          — value assertions
#   assert_contains                           — substring assertion
#   assert_valid_json                         — no-eval JSON validation (untrusted-safe)
#   assert_file_exists                        — filesystem assertion
#   assert_file_contains / _not_contains      — grep-based file assertions
#   assert_file_defines                       — anchored, comment-excluding (#830)
#   skip_test                                 — record a skipped test
#
# Semantics match the containers framework so the relocated gate bodies run
# unmodified. Pure bash + coreutils; no external deps. Full paths / the
# `command` builtin are used for coreutils per project convention.

set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

# Make a local run as hermetic as CI: drop BASH_ENV and env-injected git config
# before any test spawns a child (#1274). See the file for the why.
# builtin: that file defines `cd`, so shellcheck 0.11 reports a plain one here (SC2218).
# shellcheck source=tests/lib/hermetic-env.sh
. "$(builtin cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/hermetic-env.sh"

# --- Counters / state -------------------------------------------------------

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_SKIPPED=0
TEST_STATUS=""
SUITE_NAME=""

# Color output only when stdout is a TTY.
if [ -t 1 ]; then
    _C_RED=$'\033[31m'
    _C_GREEN=$'\033[32m'
    _C_YELLOW=$'\033[33m'
    _C_BOLD=$'\033[1m'
    _C_RESET=$'\033[0m'
else
    _C_RED=""
    _C_GREEN=""
    _C_YELLOW=""
    _C_BOLD=""
    _C_RESET=""
fi

# --- Exit verdict -----------------------------------------------------------

# In bash 3.2, a `set -e` shell that aborts on `${x:?}` or an unset variable runs its
# EXIT trap with `$?` = 0 and then exits 0 (#1942). Nearly every suite sets one to
# clean up, so an aborted suite read as a pass. A suite passes only by finishing
# generate_report, so exit 0 before that is a failure.
#
# Bash keeps one EXIT trap per shell, so a trap set here would be replaced by the
# suite's. run_test takes over the suite's trap instead, and still runs its action. A
# `trap` function could not do this: bash would fire a RETURN trap, which many suites
# use, as that function returned.
#
# Not covered: an abort after the suite sets or replaces its trap and before run_test
# next starts or ends. That is mostly setup before the first test.
# A suite with no EXIT trap needs none of this, as bash 3.2 exits non-zero there.
_SUITE_REPORTED=""
_SUITE_EXIT_ACTION=""
_SUITE_RUNNING_TEST=""

# Internal: take over the EXIT trap the suite has set, if it is not ours already.
_adopt_exit_trap() {
    local _trap _words
    _trap="$(builtin trap -p EXIT)"
    case "$_trap" in
        "" | "trap -- '_suite_on_exit' EXIT") return 0 ;;
    esac
    # A subshell can list its parent's trap, and must not run it. Ask a child for its
    # parent's PID: bash 3.2 has no BASHPID.
    [ "$(exec /bin/sh -c 'echo "$PPID"')" = "$$" ] || return 0 # lint-allow-path: a test may have stubbed PATH
    # bash printed it quoted for reuse: trap -- <action> EXIT
    eval "_words=($_trap)"
    _SUITE_EXIT_ACTION="${_words[2]}"
    builtin trap _suite_on_exit EXIT
}

# Internal: the EXIT trap. Correct a false 0, then run the suite's own action.
_suite_on_exit() {
    local _st=$?
    if [ "$_st" -eq 0 ] && [ -z "$_SUITE_REPORTED" ]; then
        _st=1
        printf '\n%s\n' "${_C_RED}ABORTED${_C_RESET} ${SUITE_NAME:-suite}: exited before its report${_SUITE_RUNNING_TEST:+, in $_SUITE_RUNNING_TEST}" >&2
    fi
    # The action must not change the verdict. The final `:` stops one that ends in a false
    # `&&` list from failing `eval`. After a failure a subshell contains an `exit`, and
    # `&& :` gives the action `$?` while the suite's `set -e` stays on inside it. That subshell cannot
    # use its own EXIT trap: bash 3.2 does not run one from inside an EXIT trap.
    # So in a failed suite the action can `kill` the suite's jobs but not `wait` for them:
    # `wait` returns 127 there, and needs `|| :`.
    local _action="$_SUITE_EXIT_ACTION"$'\n:'
    if [ "$_st" -eq 0 ]; then
        eval "$_action"
    else
        local _flags=$-
        set +e
        (
            case "$_flags" in *e*) set -e ;; esac
            (exit "$_st") && :
            eval "$_action"
        )
        exit "$_st"
    fi
}

# --- Suite / test lifecycle -------------------------------------------------

test_suite() {
    SUITE_NAME="$1"
    printf '%s\n' "${_C_BOLD}=== ${SUITE_NAME} ===${_C_RESET}"
}

# run_test <function> <description>
# Resets per-test status, runs the function, and records pass/fail/skip.
run_test() {
    local test_func="$1"
    local test_desc="${2:-$test_func}"

    TEST_STATUS=""
    TESTS_RUN=$((TESTS_RUN + 1))

    printf '  %s ... ' "$test_desc"

    _adopt_exit_trap
    _SUITE_RUNNING_TEST="$test_func"

    # A test body that returns non-zero without calling an assertion still
    # counts as a failure (mirrors the framework's set -e-tolerant behavior:
    # assertions flip TEST_STATUS, the return code is a backstop).
    if "$test_func"; then
        :
    else
        if [ "$TEST_STATUS" != "failed" ] && [ "$TEST_STATUS" != "skipped" ]; then
            TEST_STATUS="failed"
            printf '%s\n' "${_C_RED}FAIL${_C_RESET} (test body returned non-zero)"
        fi
    fi

    _adopt_exit_trap # the test may have set one
    _SUITE_RUNNING_TEST=""
    _fail_on_refused_cd

    if [ "$TEST_STATUS" = "skipped" ]; then
        : # already reported by skip_test
    elif [ "$TEST_STATUS" = "failed" ]; then
        TESTS_FAILED=$((TESTS_FAILED + 1))
    else
        TESTS_PASSED=$((TESTS_PASSED + 1))
        printf '%s\n' "${_C_GREEN}PASS${_C_RESET}"
    fi
}

# Internal: the guard leaves a dangling link (-L). -e is for anything else put there.
_cd_was_refused() { [ -e "$CD_REFUSED" ] || [ -L "$CD_REFUSED" ]; }

# Internal: fail the current test if the `cd` guard refused an empty path, even
# when the caller discarded the status (#1926, hermetic-env.sh).
_fail_on_refused_cd() {
    _cd_was_refused || return 0
    _fail "a command was about to run outside its sandbox" \
        "$(command readlink "$CD_REFUSED" || printf 'something else is at %s' "$CD_REFUSED")"
    (command rm -f "$CD_REFUSED") 2>/dev/null || true # a subshell, as in hermetic-env.sh
}

# Internal: record a failing assertion. Prints details; flips TEST_STATUS.
# Only the first failure of a test prints the FAIL header so output stays
# readable; subsequent failures within the same test add detail lines.
_fail() {
    local message="$1"
    shift
    if [ "$TEST_STATUS" != "failed" ]; then
        # A failure replaces an earlier skip, so the test is counted once.
        if [ "$TEST_STATUS" = "skipped" ]; then
            TESTS_SKIPPED=$((TESTS_SKIPPED - 1))
        fi
        printf '%s\n' "${_C_RED}FAIL${_C_RESET}"
        TEST_STATUS="failed"
    fi
    printf '      %s%s%s\n' "${_C_RED}" "$message" "${_C_RESET}"
    # Each detail argument may itself be MULTI-LINE — an analyzer traceback, a
    # captured report, a multi-row evidence block. Indent every physical line,
    # not just the argument's first (#1078). A bare `printf '        %s\n'` per
    # argument prefixes only the first line and leaves the rest flush-left at
    # column 0, which for a Python traceback means the `ExceptionType: message`
    # line — the one a reader actually needs — renders indistinguishably from
    # output that leaked to the terminal instead of being carried as evidence.
    # A detail ending in newlines must NOT gain trailing blank lines: the
    # heredoc appends its own terminator, so `$'a\nb\n'` would read as three
    # lines. Strip them in a LOOP, not with a single `${detail%$'\n'}` — the
    # single form removes exactly one, and the raw-file-read case this guards
    # against is precisely the one that ends in several. (Most callers pass a
    # `$( )` capture, which bash has already stripped entirely — but this helper
    # is shared by ~94 suites and one of them will eventually read a file.)
    #
    # The heredoc is unquoted so `$detail` expands, which is the point; `read -r`
    # keeps backslashes literal, and no further expansion happens to the DATA,
    # so evidence containing backticks or `$(...)` is printed verbatim. Every
    # property named in this comment is pinned by a test in
    # tests/validate-harness.sh — including the empty-detail and literal-`EOF`
    # cases, which are the two a rewrite of this loop most easily breaks.
    local detail line
    for detail in "$@"; do
        while [ "${detail%$'\n'}" != "$detail" ]; do detail="${detail%$'\n'}"; done
        while IFS= read -r line; do
            printf '        %s\n' "$line"
        done <<EOF
$detail
EOF
    done
}

skip_test() {
    local reason="$1"
    printf '%s\n' "${_C_YELLOW}SKIP${_C_RESET} (${reason})"
    # A failure already recorded by this test stands: overwriting it would drop
    # the failure from the count and let the suite exit 0 (#1723).
    if [ "$TEST_STATUS" = "failed" ]; then
        return 0
    fi
    if [ "$TEST_STATUS" != "skipped" ]; then
        TESTS_SKIPPED=$((TESTS_SKIPPED + 1))
    fi
    TEST_STATUS="skipped"
}

# --- Assertions -------------------------------------------------------------

# assert_true <command...> [message]
# Evaluates the command string. The containers framework treats the last
# argument as the failure message when it contains whitespace or starts with
# an uppercase letter; we replicate that heuristic so gate bodies are portable.
assert_true() {
    local all_args=("$@")
    local last="${all_args[*]: -1}"
    local message="Command should succeed"
    local cmd

    if [[ "$last" =~ [[:space:]] ]] || [[ "$last" =~ ^[A-Z] ]]; then
        message="$last"
        # Command is everything except the last argument.
        local n=$((${#all_args[@]} - 1))
        if [ "$n" -le 0 ]; then
            cmd=""
        else
            cmd="${all_args[*]:0:$n}"
        fi
    else
        cmd="${all_args[*]}"
    fi

    if eval "$cmd" >/dev/null 2>&1; then
        return 0
    else
        _fail "$message" "Command:  $cmd"
        return 0 # do not abort the test body; one failed assertion != stop
    fi
}

assert_equals() {
    local expected="$1"
    local actual="$2"
    local message="${3:-Values should be equal}"
    if [ "$expected" = "$actual" ]; then
        return 0
    fi
    _fail "$message" "Expected: '$expected'" "Actual:   '$actual'"
    return 0
}

assert_not_empty() {
    local value="$1"
    local message="${2:-Value should not be empty}"
    if [ -n "$value" ]; then
        return 0
    fi
    _fail "$message" "Value:    (empty)"
    return 0
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local message="${3:-String should contain substring}"
    if [[ "$haystack" == *"$needle"* ]]; then
        return 0
    fi
    _fail "$message" "String:   '$haystack'" "Missing:  '$needle'"
    return 0
}

# assert_not_contains <haystack> <needle> [message]
# The negative of assert_contains. Pure-bash glob, no eval — safe for
# attacker-influenceable strings (golem-gate-watch.sh and lint-action-pins.sh
# previously open-coded this with `case`-globs for exactly that reason).
assert_not_contains() {
    local haystack="$1"
    local needle="$2"
    local message="${3:-String should not contain substring}"
    if [[ "$haystack" != *"$needle"* ]]; then
        return 0
    fi
    _fail "$message" "String:   '$haystack'" "Unexpected: '$needle'"
    return 0
}

# assert_valid_json <value> [message]
# Asserts <value> is well-formed JSON. Takes the value as a real argument (no
# eval, no shell re-quoting) so it is safe for attacker-influenceable strings —
# unlike building `printf '%s' '$value' | jq -e .` for assert_true, where an
# embedded single quote would close the surrounding '...' early inside the
# eval'd command and let following metacharacters run. Skips (passes) when jq is
# absent; call sites already gate their suites on jq.
#
# `jq empty` is a syntax-only parse check (reads input, emits nothing, exits
# non-zero only on malformed JSON) — unlike `jq -e .`, whose exit status keys off
# the *truthiness* of the output, so the valid scalars `false`/`null` would be
# misreported as invalid.
assert_valid_json() {
    local value="$1"
    local message="${2:-Value should be valid JSON}"
    if ! command -v jq >/dev/null 2>&1; then
        return 0
    fi
    if printf '%s' "$value" | jq empty >/dev/null 2>&1; then
        return 0
    fi
    _fail "$message" "Value:    '$(printf '%s' "$value" | command head -3)'"
    return 0
}

assert_exit() {
    local expected="$1"
    local actual="$2"
    local message="${3:-Exit code should match}"
    if [ "$expected" = "$actual" ]; then
        return 0
    fi
    _fail "$message" "Expected exit: $expected" "Actual exit:   $actual"
    return 0
}

assert_output_empty() {
    local output="$1"
    local message="${2:-Output should be empty}"
    if [ -z "$output" ]; then
        return 0
    fi
    _fail "$message" "Output:   '$(printf '%s' "$output" | command head -3)'"
    return 0
}

assert_file_exists() {
    local file="$1"
    local message="${2:-File should exist}"
    if [ -f "$file" ]; then
        return 0
    fi
    _fail "$message" "File:     '$file'"
    return 0
}

# Assert that an embedded analyzer produced a report at all (#1078, #1082).
#
# Usage: assert_analyzer_report_captured <rc> <report>
#
# For a gate that builds its whole report from one captured analyzer run:
#
#   REPORT_RC=0
#   REPORT="$(command python3 - ... 2>&1 <<'PY' ...)" || REPORT_RC=$?
#
# The `|| REPORT_RC=$?` is what keeps `set -e` from aborting the gate at the
# capture line, before any run_test and before generate_report — the only call
# that turns TESTS_FAILED into a verdict. The `2>&1` is what makes the
# traceback the evidence here rather than a column-0 leak to the terminal.
#
# Dispatch the calling test FIRST, so a crash is the first row an operator
# reads: every assertion after it interrogates a report that was never
# produced, so their verdicts carry no information.
#
# A crash is a FAILURE, not a skip. A gate whose python3 is ABSENT correctly
# exits the reserved 77 sentinel — an unavailable linter is a different claim
# from a broken one, and conflating them would let a crashing analyzer render as
# "[SKIP] ... did not run" and stop failing the suite.
#
# The rc and report are plain arguments, not variable names: bash-3.2 has no
# namerefs. The rc is compared as a STRING so an empty or garbled value fails
# closed (the row fires) rather than erroring out of `[ -ne ]`.
# tests/validate-analyzer-guards.sh pins this against every gate that uses it.
assert_analyzer_report_captured() {
    local rc="$1"
    local report="$2"
    if [ "$rc" = "0" ]; then
        return 0
    fi
    _fail "the python3 analyzer crashed (exit $rc) — this gate checked NOTHING" \
        "Fix the analyzer, not the subject: the assertions below read a report that was never produced." \
        "${report:-(no output captured)}"
    return 0
}

# Assert that FILE *defines* NAME — i.e. contains an assignment `NAME=...` on a
# line that is not a comment.
#
# This exists because `assert_file_contains` is a raw grep over the whole file,
# so it matches COMMENTS as readily as code. When the assertion's job is "this
# setting is defined", the prose explaining that setting satisfies it on its
# own: delete the definition, keep the comment, and the test stays green (#830,
# the same shape as #737). This repo's convention is to explain every non-obvious
# setting directly above it, so a definition-shaped assertion and its
# explanatory prose reliably co-occur — which is what makes the hole systematic
# rather than incidental.
#
# Two constraints by construction, so a caller cannot reintroduce the hole:
#
#   1. LINE-INITIAL (leading whitespace allowed). A `NAME=` mentioned mid-prose
#      or mid-command does not count as a definition.
#   2. NOT A COMMENT. A `#`-initial line is excluded, so `# NAME=77` can never
#      satisfy the assertion. This scopes the helper to `#`-commented formats —
#      shell, justfile, YAML, TOML — which is every definition-shaped target in
#      this repo. Do NOT use it on a format with other comment syntax.
#
# NAME may pin the VALUE too by including an `=`: `SKIP_EXIT_CODE=77` requires
# that exact assignment, where a bare `SKIP_EXIT_CODE` accepts any value. The
# distinction matters at the call sites this replaced, several of which were
# pinning a constant's value across files and would silently weaken to a
# presence check if the value were dropped.
#
# Matching is FIXED-STRING, for the same reason extract_contract's marker search
# is (see the long note there): NAME is caller-supplied, so building a regex out
# of one means escaping it, and a backslash-escaped `+ ? | ( ) { }` means
# OPPOSITE things in BRE and ERE (GNU-only operators in BRE, literals on
# BSD/macOS). That is the silent GNU-vs-BSD divergence CLAUDE.md singles out —
# the pattern quietly stops matching and the assertion reports a clean nothing.
# `awk` with `index()` sidesteps the class: there is no pattern to escape.
assert_file_defines() {
    local file="$1"
    local name="$2"
    local message="${3:-File should define name}"
    if [ ! -f "$file" ]; then
        _fail "$message" "File:     '$file'" "Error:    File does not exist"
        return 0
    fi
    # Strip leading whitespace, then require the line to START with exactly
    # `NAME=` — by literal index(), never a regex.
    #
    # This single check delivers BOTH guarantees. Comment-exclusion needs no
    # separate `#` test: once indentation is stripped, a comment line starts
    # with `#`, so `NAME=` sits at index 2 or later and can never be at index 1.
    # An explicit `substr(line,1,1) == "#"` here is provably dead code — verified
    # by mutating it to a no-op and observing zero test failures, then confirming
    # by hand that `# NAME=1` yields index 3 and `#NAME=1` index 2. It is left
    # out rather than kept as belt-and-braces: an unreachable branch reads as a
    # tested guarantee and invites a future edit to weaken the anchor it hides
    # behind.
    #
    # The trailing `=` is load-bearing and NOT redundant with index()==1: without
    # it, `NAMEX=1` matches `NAME` at index 1. A NAME that already carries an
    # `=` (pinning a value) is used as-is rather than gaining a second one.
    #
    # The VALUE form additionally needs a RIGHT-hand boundary. index()==1 is a
    # prefix test, so without it a pin of `SKIP_EXIT_CODE=77` is satisfied by a
    # file saying `SKIP_EXIT_CODE=770`, and a pin of `... || exit 1` by
    # `... || exit 10` — the assertion silently degrades to the presence check
    # the value form exists to avoid. Both were reproduced before this guard.
    # The line must therefore END at the needle (trailing whitespace and a
    # trailing `\` continuation are tolerated, since both are invisible to the
    # value being pinned). The BARE form needs no such check: its appended `=`
    # already terminates the name.
    local needle="$name" exact=0
    case "$name" in
        *=*) exact=1 ;;
        *) needle="$name=" ;;
    esac
    if command awk -v n="$needle" -v exact="$exact" '
        { line = $0
          sub(/^[[:space:]]+/, "", line)
          if (index(line, n) != 1) next
          if (exact) {
              rest = substr(line, length(n) + 1)
              sub(/[[:space:]]*\\?[[:space:]]*$/, "", rest)
              if (rest != "") next
          }
          found = 1; exit }
        END { exit !found }' "$file"; then
        return 0
    fi
    # Diagnostic only — the nearest occurrence anywhere, usually the comment that
    # would have satisfied the old raw-text assertion. -F for the same
    # escaping reason as the match above.
    local commented
    commented=$(command grep -nF -- "$needle" "$file" 2>/dev/null | command head -1)
    # Name the ACTUAL cause. On the value form the near-miss is often a live,
    # uncommented definition carrying a different value (`=770` against a pin of
    # `=77`), and reporting "no non-comment line defines it" there sends the
    # reader hunting for a commented-out definition that does not exist. Decide
    # from the near-miss itself: a non-comment near-miss means the name IS
    # defined and the value drifted.
    local reason="no non-comment line defines it"
    if [ "$exact" -eq 1 ] && [ -n "$commented" ]; then
        local near_text="${commented#*:}"
        case "$near_text" in
            [[:space:]]*"#"* | "#"*) ;;
            *) reason="defined, but not with this exact value" ;;
        esac
    fi
    _fail "$message" "File:     '$file'" "Name:     '$name'" \
        "Error:    $reason" \
        "Nearest:  ${commented:-(no occurrence at all)}"
    return 0
}

assert_file_contains() {
    local file="$1"
    local pattern="$2"
    local message="${3:-File should contain pattern}"
    if [ ! -f "$file" ]; then
        _fail "$message" "File:     '$file'" "Error:    File does not exist"
        return 0
    fi
    if command grep -q -- "$pattern" "$file" 2>/dev/null; then
        return 0
    fi
    _fail "$message" "File:     '$file'" "Pattern:  '$pattern'"
    return 0
}

assert_file_not_contains() {
    local file="$1"
    local pattern="$2"
    local message="${3:-File should not contain pattern}"
    if [ ! -f "$file" ]; then
        # A non-existent file trivially does not contain the pattern.
        return 0
    fi
    if ! command grep -q -- "$pattern" "$file" 2>/dev/null; then
        return 0
    fi
    local match
    match=$(command grep -n -- "$pattern" "$file" 2>/dev/null | command head -1)
    _fail "$message" "File:     '$file'" "Pattern:  '$pattern'" "Match:    $match"
    return 0
}

# --- Contract-block extraction ----------------------------------------------
#
# LLM-followed prose (checker.md, the ship-issue protocols) carries guarantees
# that have no runtime to unit-test, so several gates pin them as PROSE
# CONTRACTS: extract the region that states a guarantee, assert the operative
# tokens are in it. The question is how a gate ADDRESSES that region.
#
# The original approach anchored on a pair of HEADING strings
# (`extract_between FILE '#### Step 3a:' '### Step 4:'`). That couples every
# assertion to where the prose sits and what its headings are called, which
# fails in three ways an in-place edit never reveals:
#
#   1. Moving the block to a companion file breaks every assertion pinning it,
#      even though the guarantee is unchanged — so a size-driven extraction
#      (#503) has to rewrite the gate in order to move prose.
#   2. Renaming a heading silently RE-ANCHORS rather than failing: a region can
#      run to the wrong END sentinel and quietly swallow unrelated prose. The
#      old helper needed a hand-maintained MAX_LINES bound per region purely to
#      notice that.
#   3. One block's heading was another region's END sentinel, so moving it
#      expanded a neighbouring region as a side effect.
#
# extract_contract addresses a block by a STABLE ID embedded in the prose:
#
#     <!-- contract: agnix-trust-config-pinning -->
#
# The region runs from that marker to the next `<!-- contract:` marker or EOF.
# The block may then be reworded, re-headed, or moved to another file without
# touching a single assertion — only deleting the marker breaks the gate, which
# is exactly the change that SHOULD break it.
#
# Fails LOUD, never vacuous: an ID that resolves to no marker, or to more than
# one, is a hard error rather than an empty region every assert_contains would
# then pass against. That vacuous-pass mode is the specific way a prose gate
# rots into sitting inert while reporting green.

# Shared awk predicate: does line `l` OPEN with marker `m`, ignoring indentation?
#
# One definition, used by both the file-discovery scan and the extraction pass,
# so the two can never disagree about what counts as a delimiter — a divergence
# would let a file be SELECTED for an id whose region then extracts empty.
#
# Whitespace-only prefix, deliberately: an indented marker is still a delimiter
# (it is inside a list item), while a marker preceded by prose is NOT (a
# companion file explaining the marker syntax must not truncate a region).
_CX_STARTS='
function _cx_starts(l, m,   p) {
    p = index(l, m)
    return p > 0 && substr(l, 1, p - 1) ~ /^[[:space:]]*$/
}
'

# CONTRACT_SEARCH_ROOT — where extract_contract searches when given no file.
# Overridable so a gate can narrow the search; a gate that sets it can pin a
# block wherever it lives.
CONTRACT_SEARCH_ROOT="${CONTRACT_SEARCH_ROOT:-}"

# extract_contract <id> [file]
#
# Print the contract block for <id>. With <file>, search only that file; without
# it, search CONTRACT_SEARCH_ROOT (so a block that MOVES between files needs no
# gate edit). Exits non-zero with a diagnostic when the ID is missing or
# duplicated — callers run under `set -e`, so that aborts the suite rather than
# yielding an empty string.
extract_contract() {
    local id="$1" file="${2:-}"
    local marker="<!-- contract: ${id} -->"

    if [ -z "$id" ]; then
        command printf 'extract_contract: FATAL — called with an empty contract id\n' >&2
        return 2
    fi

    local files
    if [ -n "$file" ]; then
        files="$file"
    else
        if [ -z "$CONTRACT_SEARCH_ROOT" ]; then
            command printf 'extract_contract: FATAL — no file given and CONTRACT_SEARCH_ROOT is unset\n' >&2
            return 2
        fi
        # Line-initial, modulo INDENTATION (see the extraction awk below): a
        # prose mention of the marker syntax must not make an id look present —
        # or, worse, duplicated across files, which would abort the suite.
        #
        # Leading whitespace is allowed because a marker inside a numbered-list
        # item must be indented to stay in that item: in CommonMark a column-0
        # HTML block ENDS the list, so the following item restarts at 1. The
        # ship-issue args-key contracts (#886) are all inside such items. This
        # costs nothing, because what the anchor actually excludes is a marker
        # preceded by PROSE ("Use the `<!-- contract: beta -->` marker to…"),
        # and prose is never whitespace — see the awk helper below.
        #
        # FIXED-STRING, not a regex. The marker is always a literal, and ids are
        # author-supplied, so building a pattern out of one means escaping it —
        # and a backslash-escaped `+ ? | ( ) { }` means OPPOSITE things in BRE
        # and ERE (GNU-only operators in BRE, literals on BSD/macOS). That is
        # the silent GNU-vs-BSD divergence CLAUDE.md singles out: the pattern
        # quietly stops matching, zero files come back, and the id then reports
        # as "not found". `grep -F` sidesteps the whole class — there is no
        # pattern to escape — and `-l` + the awk `_cx_starts` check below enforce
        # the line-initial requirement that the `^` anchor used to.
        files="$(command grep -rlF "$marker" "$CONTRACT_SEARCH_ROOT" \
            --include='*.md' 2>/dev/null |
            while IFS= read -r _f; do
                # Keep only files where the marker OPENS a line (indent aside).
                command awk -v m="$marker" "$_CX_STARTS"'
                    _cx_starts($0, m) { found = 1; exit }
                    END { exit !found }' "$_f" && command printf '%s\n' "$_f"
            done || true)"
    fi

    if [ -z "$files" ]; then
        command printf 'extract_contract: FATAL — contract id "%s" not found\n' "$id" >&2
        command printf '  Looked for the literal marker: %s\n' "$marker" >&2
        command printf '  A contract block was deleted or its id was renamed. The gate\n' >&2
        command printf '  pins a guarantee by id precisely so the prose can move freely —\n' >&2
        command printf '  restore the marker rather than re-anchoring the assertions.\n' >&2
        return 1
    fi

    local count
    count="$(command printf '%s\n' "$files" | command grep -c . || true)"
    if [ "$count" -ne 1 ]; then
        command printf 'extract_contract: FATAL — contract id "%s" found in %s files:\n' \
            "$id" "$count" >&2
        command printf '%s\n' "$files" | command sed 's/^/    /' >&2
        command printf '  Contract ids must be unique: two blocks claiming one id means an\n' >&2
        command printf '  assertion silently pins whichever file sorted first.\n' >&2
        return 1
    fi

    # Duplicate markers WITHIN one file are caught too — a second occurrence of
    # this same id would have ended the first region, so count before extracting.
    local occurrences
    occurrences="$(command grep -cF "$marker" "$files" || true)"
    if [ "$occurrences" -ne 1 ]; then
        command printf 'extract_contract: FATAL — contract id "%s" appears %s times in %s\n' \
            "$id" "$occurrences" "$files" >&2
        return 1
    fi

    # Emit from the line AFTER the marker up to (not including) the next
    # contract marker, or EOF.
    #
    # A delimiter must OPEN the line (indentation aside — see _CX_STARTS). Prose
    # that *mentions* the marker syntax mid-sentence (the companion files explain
    # these markers to their readers) would otherwise terminate a region early —
    # silently truncating it, so assertions on the tail half fail with no hint
    # why. Anchoring at the first non-blank keeps documentation about the
    # mechanism from breaking the mechanism, while still allowing a marker to be
    # indented into the list item it belongs to.
    command awk -v m="$marker" "$_CX_STARTS"'
        _cx_starts($0, m) { grab = 1; next }
        grab && _cx_starts($0, "<!-- contract:") { exit }
        grab { print }
    ' "$files"
}

# assert_contract_carries <id> <region> <token> [label]
#
# The shared "this contract states this guarantee" assertion: the region is
# non-empty AND carries the operative token AND the token is genuinely present
# (stripping it changes the region). The tamper half is what stops an assertion
# passing against prose that never contained the token.
#
# Prefer OPERATIVE tokens — the literals a reader must obey (`AGNIX_CONFIG`,
# `--fix-unsafe`, a log-line format) — over rationale sentences. Rationale
# should be free to be reworded; an enforced instruction should not.
assert_contract_carries() {
    local id="$1" region="$2" token="$3"
    # Separate `local`: $id is not yet in effect within the declaration above,
    # so a default referencing it there would silently expand to empty (SC2318).
    local label="${4:-contract $id}"

    assert_not_empty "$region" "$label: contract '$id' region is non-empty"
    assert_contains "$region" "$token" "$label: carries '$token'"

    # Plain bash comparison (NOT assert_true, which eval's its argument — the
    # region holds shell metacharacters eval would execute).
    local tampered changed="no"
    tampered="$(command printf '%s\n' "$region" | command grep -vF "$token" || true)"
    [ "$region" != "$tampered" ] && changed="yes"
    assert_not_contains "$tampered" "$token" \
        "$label: stripping the line removes '$token' (assertion targets real prose)"
    assert_equals "yes" "$changed" \
        "$label: '$token' is genuinely present (tamper changed the region)"
}

# --- Reporting --------------------------------------------------------------

# generate_report prints a summary and exits non-zero if any test failed.
generate_report() {
    # A refusal after the last test: run_test has reported any earlier one.
    if _cd_was_refused; then
        TEST_STATUS=""
        _fail_on_refused_cd
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
    printf '\n%s\n' "${_C_BOLD}Summary${_C_RESET}"
    printf '  Total:   %d\n' "$TESTS_RUN"
    printf '  Passed:  %s%d%s\n' "${_C_GREEN}" "$TESTS_PASSED" "${_C_RESET}"
    printf '  Failed:  %s%d%s\n' "${_C_RED}" "$TESTS_FAILED" "${_C_RESET}"
    printf '  Skipped: %s%d%s\n' "${_C_YELLOW}" "$TESTS_SKIPPED" "${_C_RESET}"

    _SUITE_REPORTED=1 # read by _suite_on_exit
    [ "$TESTS_FAILED" -eq 0 ]
}
