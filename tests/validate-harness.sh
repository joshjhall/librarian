#!/usr/bin/env bash
# Self-test for the shared test harness (tests/lib/harness.sh).
#
# Every other gate trusts harness.sh's assertions, but the harness itself had no
# test — most notably assert_true's argument-parsing heuristic (the last arg is
# the failure *message* when it contains whitespace or starts with an uppercase
# letter; otherwise every arg is part of the *command*). A silent regression
# there would weaken every gate at once while the suite still reported green.
#
# Testing assertions against themselves has one wrinkle: by design every
# assert_* returns 0 even on failure — it signals via _fail (stdout) and
# TEST_STATUS, not the exit code — so a probe that is *meant* to fail cannot be
# detected by its return status, and run directly would corrupt this suite's own
# counters. So each probe runs inside a command-substitution subshell
# (capture_assert): its stdout is captured for inspection and its global
# mutations are discarded, leaving the live suite's counters/TEST_STATUS intact.
#
# Pure bash + coreutils; no external deps. Uses the harness it is testing.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "Harness self-test"

# --- Probe helper -----------------------------------------------------------

# capture_assert <assertion> [args...]
# Run an assertion in an isolated subshell and echo whatever it wrote to stdout.
# A passing assertion writes nothing; a failing one writes its _fail block. The
# subshell isolates the assertion's global side effects (counters, TEST_STATUS)
# from the live suite, so a deliberately-failing probe here is harmless.
capture_assert() {
    ("$@") 2>&1
}

# --- hermetic-env scrub (#1274) ---------------------------------------------

# Sourcing the harness drops BASH_ENV and every env-injected git config var, so
# a child bash a test spawns cannot source a developer hook (/etc/bash_env) or
# inherit a credential provider's user.name / include.path. Driven in a fresh
# bash with the vars PLANTED, so the assertion fails if the scrub is removed —
# the running suite's own env is already scrubbed and would pass vacuously.
_hermetic_probe() {
    command env BASH_ENV=/nonexistent/bash_env GIT_CONFIG_COUNT=2 \
        GIT_CONFIG_KEY_0=user.name GIT_CONFIG_VALUE_0=LEAKED \
        GIT_CONFIG_KEY_1=include.path GIT_CONFIG_VALUE_1=/nonexistent \
        GIT_CONFIG_PARAMETERS="'user.email=leaked@x'" KEEP_ME=1 \
        bash -c '. "$1"; command env' _ "$SCRIPT_DIR/lib/harness.sh"
}

test_hermetic_env_drops_bash_env_and_git_config() {
    local out
    out="$(_hermetic_probe)"
    assert_not_contains "$out" "BASH_ENV=" "BASH_ENV is unexported"
    assert_not_contains "$out" "GIT_CONFIG_COUNT=" "GIT_CONFIG_COUNT is unexported"
    assert_not_contains "$out" "GIT_CONFIG_KEY_" "every GIT_CONFIG_KEY_<n> is unexported"
    assert_not_contains "$out" "GIT_CONFIG_VALUE_" "every GIT_CONFIG_VALUE_<n> is unexported"
    assert_not_contains "$out" "GIT_CONFIG_PARAMETERS=" "GIT_CONFIG_PARAMETERS is unexported"
    # Non-vacuity: the probe really ran and kept an unrelated var, so an empty
    # or crashed child cannot satisfy the not-contains assertions above.
    assert_contains "$out" "KEEP_ME=1" "an unrelated exported var survives the scrub"
}

# A test may still inject git config ON PURPOSE, per command, after the scrub —
# the scrub runs once at load, so it must not reach a later explicit assignment.
test_hermetic_env_allows_later_explicit_injection() {
    local out
    out="$(bash -c '. "$1"; GIT_CONFIG_COUNT=1 command env' _ "$SCRIPT_DIR/lib/harness.sh")"
    assert_contains "$out" "GIT_CONFIG_COUNT=1" "a per-command injection after load still reaches the child"
}

# --- assert_true heuristic --------------------------------------------------

# A last argument containing whitespace is taken as the failure message, leaving
# the command intact (here: the bare `false`, which fails and surfaces the msg).
#
# The message text alone is a weak signal — it is echoed in the "Command:" line
# too if the heuristic FAILS to strip it. Two tight discriminators prove the
# heuristic actually fired: the default message must be ABSENT (a custom message
# replaced it), and the command line must NOT carry the message text.
test_assert_true_whitespace_is_message() {
    local out
    out="$(capture_assert assert_true false "this message has spaces")"
    assert_contains "$out" "this message has spaces" \
        "whitespace last-arg is treated as the message"
    assert_not_contains "$out" "Command should succeed" \
        "the custom message replaces the default (heuristic fired)"
    assert_not_contains "$out" "false this message" \
        "the message is stripped from the evaluated command"
}

# A single-token last argument starting with an uppercase letter is also a
# message (no whitespace needed). Same tight discriminators as above.
test_assert_true_uppercase_is_message() {
    local out
    out="$(capture_assert assert_true false Uppercaseword)"
    assert_contains "$out" "Uppercaseword" \
        "uppercase-initial last-arg is treated as the message"
    assert_not_contains "$out" "Command should succeed" \
        "the custom message replaces the default (heuristic fired)"
    assert_not_contains "$out" "false Uppercaseword" \
        "the message is stripped from the evaluated command"
}

# A lowercase single-token last argument has neither trigger, so it stays part
# of the command and the default message is used.
test_assert_true_lowercase_is_command() {
    local out
    out="$(capture_assert assert_true false lowercaseword)"
    assert_contains "$out" "Command:  false lowercaseword" \
        "lowercase last-arg stays part of the evaluated command"
    assert_contains "$out" "Command should succeed" \
        "the default message is used when no message arg is detected"
}

# A succeeding command produces no failure output — and proves the message arg
# was correctly removed before eval (eval'ing `true "msg"` here would also pass,
# so pair this with the stripping checks above for full confidence).
test_assert_true_pass_is_silent() {
    local out
    out="$(capture_assert assert_true true "Should pass quietly")"
    assert_equals "" "$out" "a passing assert_true writes nothing"
}

# --- assert_equals ----------------------------------------------------------

test_assert_equals_pass_is_silent() {
    local out
    out="$(capture_assert assert_equals foo foo)"
    assert_equals "" "$out" "equal values produce no output"
}

test_assert_equals_fail_reports() {
    local out
    out="$(capture_assert assert_equals foo bar "values differ")"
    assert_contains "$out" "values differ" "custom message is shown on mismatch"
    assert_contains "$out" "Expected: 'foo'" "expected value is reported"
    assert_contains "$out" "Actual:   'bar'" "actual value is reported"
}

# --- assert_not_empty -------------------------------------------------------

test_assert_not_empty_pass_is_silent() {
    local out
    out="$(capture_assert assert_not_empty "x")"
    assert_equals "" "$out" "a non-empty value produces no output"
}

test_assert_not_empty_fail_reports() {
    local out
    out="$(capture_assert assert_not_empty "" "should have a value")"
    assert_contains "$out" "should have a value" "empty value triggers the message"
}

# --- assert_contains --------------------------------------------------------

test_assert_contains_pass_is_silent() {
    local out
    out="$(capture_assert assert_contains "hello world" "lo wo")"
    assert_equals "" "$out" "a present substring produces no output"
}

test_assert_contains_fail_reports() {
    local out
    out="$(capture_assert assert_contains "hello world" "zzz" "needle missing")"
    assert_contains "$out" "needle missing" "absent substring triggers the message"
}

# --- assert_not_contains (newly added) --------------------------------------

test_assert_not_contains_pass_is_silent() {
    local out
    out="$(capture_assert assert_not_contains "hello world" "zzz")"
    assert_equals "" "$out" "an absent substring produces no output"
}

test_assert_not_contains_fail_reports() {
    local out
    out="$(capture_assert assert_not_contains "hello world" "lo wo" "needle present")"
    assert_contains "$out" "needle present" "present substring triggers the message"
    assert_contains "$out" "Unexpected: 'lo wo'" "the unexpected substring is reported"
}

# --- assert_valid_json (newly added) ----------------------------------------

# Well-formed JSON passes silently — the whole point of the helper is that a
# valid value produces no _fail block.
test_assert_valid_json_pass_is_silent() {
    local out
    out="$(capture_assert assert_valid_json '{"a":1}')"
    assert_equals "" "$out" "well-formed JSON produces no output"
}

# A *valid* value carrying an embedded single quote still passes silently. This
# is the footgun assert_valid_json exists to avoid: because the value arrives as
# a real argument (no eval, no re-quoting), the `'` is inert. The eval-based
# assert_true idiom — `printf '%s' '<value>' | jq ...` — would instead have this
# `'` close the surrounding single-quoted string early and let the following
# characters run as shell.
test_assert_valid_json_single_quote_value_is_safe() {
    local out
    out="$(capture_assert assert_valid_json "{\"msg\":\"it's here\"}")"
    assert_equals "" "$out" "a single quote inside valid JSON is inert (no eval)"
}

# The valid JSON scalars `false` and `null` pass silently. This pins the exact
# reason the helper uses `jq empty` (a parse-only check) over `jq -e .` (whose
# exit status keys off output *truthiness*, so `false`/`null` would be
# misreported as invalid — see the helper's doc comment in lib/harness.sh). If a
# future refactor swaps `jq empty` back for `jq -e .`, this probe fails where the
# {"a":1} case would not.
test_assert_valid_json_scalar_false_and_null_pass() {
    local out_false out_null
    out_false="$(capture_assert assert_valid_json 'false')"
    assert_equals "" "$out_false" "the valid scalar 'false' passes (jq empty, not jq -e .)"
    out_null="$(capture_assert assert_valid_json 'null')"
    assert_equals "" "$out_null" "the valid scalar 'null' passes (jq empty, not jq -e .)"
}

# Malformed JSON reports: the custom message plus the offending (truncated) value.
test_assert_valid_json_fail_reports() {
    local out
    out="$(capture_assert assert_valid_json '{bad' "not valid JSON")"
    assert_contains "$out" "not valid JSON" "malformed JSON triggers the message"
    assert_contains "$out" "Value:" "the offending value is reported"
}

# When jq is absent the helper skips (passes) — call sites already gate their
# suites on jq. Stripping PATH inside the capture subshell makes `command -v jq`
# fail, so even malformed JSON produces no output. The PATH override is confined
# to the command substitution and never touches the live suite.
test_assert_valid_json_jq_absent_skips() {
    local out
    out="$(PATH='' capture_assert assert_valid_json '{bad')"
    assert_equals "" "$out" "jq-absent path returns silently even on bad JSON"
}

# --- skip_test --------------------------------------------------------------

# skip_test mutates TESTS_SKIPPED and TEST_STATUS; run it in a subshell with
# freshly-reset state and echo the resulting values so the live counters are not
# touched.
test_skip_test_increments_counter() {
    local out
    out="$(
        TESTS_SKIPPED=0 TEST_STATUS=""
        skip_test "no reason"
        printf 'SKIPPED=%d STATUS=%s' "$TESTS_SKIPPED" "$TEST_STATUS"
    )"
    assert_contains "$out" "SKIP" "skip_test prints a SKIP marker"
    assert_contains "$out" "no reason" "skip_test prints the reason"
    assert_contains "$out" "SKIPPED=1" "skip_test increments TESTS_SKIPPED"
    assert_contains "$out" "STATUS=skipped" "skip_test sets TEST_STATUS=skipped"
}

# _skip_suite <body> — run a one-test suite whose test body is <body> in a fresh
# bash, through the real run_test + generate_report. Echoes its output, then rc=N.
_skip_suite() {
    command env BODY="$1" bash -c '
        . "$1"
        probe() { eval "$BODY"; }
        run_test probe "probe"
        generate_report
    ' _ "$SCRIPT_DIR/lib/harness.sh" 2>&1 && command echo "rc=0" || command echo "rc=$?"
}

# A skip must not erase a failure the same test already recorded (#1723).
test_skip_after_failure_still_fails_the_suite() {
    local out
    out="$(_skip_suite '_fail "should fail"; skip_test "no tool"')"
    assert_contains "$out" "should fail" "the failure is printed"
    assert_contains "$out" "SKIP (no tool)" "the skip reason is still printed"
    assert_contains "$out" "Failed:  1" "the test counts as failed"
    assert_contains "$out" "Skipped: 0" "and not also as skipped"
    assert_contains "$out" "rc=1" "the suite exits non-zero"
}

# The other order: the failure replaces the skip, so the test counts once.
test_failure_after_skip_counts_once() {
    local out
    out="$(_skip_suite 'skip_test "no tool"; _fail "should fail"')"
    assert_contains "$out" "Failed:  1" "the test counts as failed"
    assert_contains "$out" "Skipped: 0" "and no longer as skipped"
    assert_contains "$out" "rc=1" "the suite exits non-zero"
}

test_skip_only_still_passes_the_suite() {
    local out
    out="$(_skip_suite 'skip_test "no tool"; skip_test "no other tool"')"
    assert_contains "$out" "Passed:  0" "a skipped test is not a pass"
    assert_contains "$out" "Failed:  0" "nor a failure"
    assert_contains "$out" "Skipped: 1" "two skips in one test count once"
    assert_contains "$out" "rc=0" "the suite still passes"
}

# --- extract_contract -------------------------------------------------------
#
# extract_contract is shared infrastructure two prose-contract gates now depend
# on, and its whole value proposition is that it fails LOUD rather than handing
# back an empty region every assert_contains would then pass against. That
# vacuous-pass mode is the specific way a prose gate rots into sitting inert
# while reporting green, so the failure branches are the ones worth pinning —
# the success path is already exercised by both consuming gates on every run.
#
# Each probe builds a throwaway fixture tree under mktemp -d, so nothing here
# depends on the repo's real contract ids.

# contract_fixture <dir> <file> <body...> — write a fixture markdown file.
contract_fixture() {
    local dir="$1" name="$2"
    shift 2
    command mkdir -p "$dir"
    command printf '%s\n' "$@" >"$dir/$name"
}

test_extract_contract_happy_path() {
    local d out
    d="$(command mktemp -d)"
    contract_fixture "$d" a.md \
        'intro line' \
        '<!-- contract: alpha -->' \
        'alpha body one' \
        'alpha body two' \
        '<!-- contract: beta -->' \
        'beta body'
    out="$(CONTRACT_SEARCH_ROOT="$d" extract_contract alpha)"
    assert_contains "$out" "alpha body one" "extract_contract: returns the block body"
    assert_not_contains "$out" "beta body" \
        "extract_contract: stops at the next marker (does not run to EOF)"
    assert_not_contains "$out" "intro line" \
        "extract_contract: starts after its own marker"
    command rm -rf "$d"
}

test_extract_contract_missing_id_fails() {
    local d rc=0
    d="$(command mktemp -d)"
    contract_fixture "$d" a.md '<!-- contract: alpha -->' 'body'
    CONTRACT_SEARCH_ROOT="$d" extract_contract nope >/dev/null 2>&1 || rc=$?
    assert_true "[ $rc -ne 0 ]" \
        "extract_contract: a missing id exits non-zero (never an empty region)"
    command rm -rf "$d"
}

test_extract_contract_duplicate_across_files_fails() {
    local d rc=0
    d="$(command mktemp -d)"
    contract_fixture "$d" a.md '<!-- contract: dup -->' 'body a'
    contract_fixture "$d" b.md '<!-- contract: dup -->' 'body b'
    CONTRACT_SEARCH_ROOT="$d" extract_contract dup >/dev/null 2>&1 || rc=$?
    assert_true "[ $rc -ne 0 ]" \
        "extract_contract: an id in two files exits non-zero (ambiguous target)"
    command rm -rf "$d"
}

test_extract_contract_duplicate_within_file_fails() {
    local d rc=0
    d="$(command mktemp -d)"
    contract_fixture "$d" a.md \
        '<!-- contract: dup -->' 'first' '<!-- contract: dup -->' 'second'
    CONTRACT_SEARCH_ROOT="$d" extract_contract dup >/dev/null 2>&1 || rc=$?
    assert_true "[ $rc -ne 0 ]" \
        "extract_contract: an id twice in one file exits non-zero"
    command rm -rf "$d"
}

test_extract_contract_empty_id_fails() {
    local d rc=0
    d="$(command mktemp -d)"
    contract_fixture "$d" a.md '<!-- contract: alpha -->' 'body'
    CONTRACT_SEARCH_ROOT="$d" extract_contract "" >/dev/null 2>&1 || rc=$?
    assert_true "[ $rc -ne 0 ]" "extract_contract: an empty id exits non-zero"
    command rm -rf "$d"
}

# A prose MENTION of the marker syntax must not act as a delimiter — the
# companion files explain these markers to their readers, and an inline mention
# that truncated a region would silently drop the tail half of a contract.
test_extract_contract_inline_mention_is_not_a_delimiter() {
    local d out
    d="$(command mktemp -d)"
    contract_fixture "$d" a.md \
        '<!-- contract: alpha -->' \
        'before' \
        'Use the `<!-- contract: beta -->` marker to pin a block.' \
        'after'
    out="$(CONTRACT_SEARCH_ROOT="$d" extract_contract alpha)"
    assert_contains "$out" "after" \
        "extract_contract: a mid-line marker mention does not end the region"
    command rm -rf "$d"
}

# An INDENTED marker is still a delimiter (#886). Every ship-issue args-key
# contract sits inside a numbered-list item, where a column-0 HTML block would
# end the list and restart its numbering — so the markers must be indented, and
# both the file-discovery scan and the extraction pass must honor them. Pinned
# on BOTH halves: an id found only by discovery extracts an empty region, and an
# empty region is exactly the vacuous pass this helper exists to prevent.
test_extract_contract_indented_marker_is_a_delimiter() {
    local d out
    d="$(command mktemp -d)"
    contract_fixture "$d" a.md \
        '1. **Step one** — prose above.' \
        '' \
        '   <!-- contract: indented -->' \
        '' \
        '   indented body' \
        '' \
        '   <!-- contract: end-indented -->' \
        '' \
        '   tail prose after the region'
    out="$(CONTRACT_SEARCH_ROOT="$d" extract_contract indented)"
    assert_contains "$out" "indented body" \
        "extract_contract: an indented marker opens a region (list-item nesting)"
    assert_not_contains "$out" "tail prose" \
        "extract_contract: an indented CLOSING marker ends the region"

    # TABS too, not just spaces. The predicate uses [[:space:]], so a narrowing
    # to a space-only class (`[ ]*`) would still pass every fixture above —
    # the mutation this case exists to catch. An editor auto-indenting a list
    # item with a tab is the realistic way that would surface.
    local dt out_t
    dt="$(command mktemp -d)"
    {
        command printf '1. **Step one**\n\n'
        command printf '\t<!-- contract: tabbed -->\n\n'
        command printf '\ttabbed body\n\n'
        command printf '\t<!-- contract: end-tabbed -->\n\n'
        command printf '\ttail prose after the tabbed region\n'
    } >"$dt/a.md"
    out_t="$(CONTRACT_SEARCH_ROOT="$dt" extract_contract tabbed)"
    assert_contains "$out_t" "tabbed body" \
        "extract_contract: a TAB-indented marker opens a region ([[:space:]], not [ ])"
    assert_not_contains "$out_t" "tail prose" \
        "extract_contract: a TAB-indented closing marker ends the region"
    command rm -rf "$dt"
    command rm -rf "$d"
}

# ...and the relaxation must not cost the property it replaced: a marker
# preceded by PROSE is still not a delimiter. Whitespace is allowed; words are
# not. Without this, the #886 change would silently widen a region to EOF the
# first time a companion file documented the marker syntax.
test_extract_contract_indented_mention_is_not_a_delimiter() {
    local d out
    d="$(command mktemp -d)"
    contract_fixture "$d" a.md \
        '<!-- contract: alpha -->' \
        'before' \
        '   Use the `<!-- contract: beta -->` marker, even indented.' \
        'after'
    out="$(CONTRACT_SEARCH_ROOT="$d" extract_contract alpha)"
    assert_contains "$out" "after" \
        "extract_contract: an INDENTED mid-line mention still does not end the region"
    command rm -rf "$d"
}

# Regex-special characters in an id must be matched LITERALLY. The marker search
# is fixed-string precisely so a `+`/`(` in an id cannot be reinterpreted as a
# BRE-vs-ERE operator — the silent GNU/BSD divergence CLAUDE.md warns about,
# where the pattern stops matching and the id just reports as "not found".
test_extract_contract_regex_special_id_is_literal() {
    local d out rc=0
    d="$(command mktemp -d)"
    contract_fixture "$d" a.md '<!-- contract: a+b(c) -->' 'special body'
    out="$(CONTRACT_SEARCH_ROOT="$d" extract_contract 'a+b(c)')" || rc=$?
    assert_true "[ $rc -eq 0 ]" \
        "extract_contract: an id with regex metacharacters resolves"
    assert_contains "$out" "special body" \
        "extract_contract: metacharacter id matches literally, not as a pattern"
    command rm -rf "$d"
}

# The other half of the mention guard. The test above proves a mid-line mention
# does not TRUNCATE a region; this proves it does not make an id RESOLVE.
#
# Both halves are needed because the two guards are separate code: `grep -rlF`
# selects files by substring (so it matches a mention), and only the awk
# `index($0, m) == 1` filter rejects it. Drop that filter and the region test
# above still passes while `extract_contract beta` starts succeeding on prose
# that never declared a contract — or, worse, counts toward a false duplicate.
test_extract_contract_mention_only_id_is_not_found() {
    local d rc=0
    d="$(command mktemp -d)"
    contract_fixture "$d" a.md \
        '<!-- contract: alpha -->' \
        'before' \
        'Use the `<!-- contract: beta -->` marker to pin a block.' \
        'after'
    CONTRACT_SEARCH_ROOT="$d" extract_contract beta >/dev/null 2>&1 || rc=$?
    assert_true "[ $rc -ne 0 ]" \
        "extract_contract: an id only MENTIONED mid-line does not resolve"
    command rm -rf "$d"
}

# extract_contract <id> [file] — the two-argument form scopes the search to one
# file instead of walking CONTRACT_SEARCH_ROOT. Worth its own case because the
# fixture plants the SAME id in a sibling file: under the root-walking form that
# is a fatal duplicate, so if the file argument were ignored (or fell back to a
# repo-wide search) this call would fail instead of returning the block.
test_extract_contract_explicit_file_scopes_the_search() {
    local d out rc=0
    d="$(command mktemp -d)"
    contract_fixture "$d" a.md '<!-- contract: scoped -->' 'body from a'
    contract_fixture "$d" b.md '<!-- contract: scoped -->' 'body from b'

    out="$(CONTRACT_SEARCH_ROOT="$d" extract_contract scoped "$d/a.md")" || rc=$?
    assert_true "[ $rc -eq 0 ]" \
        "extract_contract: an explicit file resolves even when the id is duplicated elsewhere"
    assert_contains "$out" "body from a" \
        "extract_contract: the explicit file's block is returned"
    assert_not_contains "$out" "body from b" \
        "extract_contract: the unsearched sibling is ignored"

    # And the contrast that proves the scoping did the work: without the file
    # argument the same fixture is a fatal duplicate.
    local rc2=0
    CONTRACT_SEARCH_ROOT="$d" extract_contract scoped >/dev/null 2>&1 || rc2=$?
    assert_true "[ $rc2 -ne 0 ]" \
        "extract_contract: the same id without a file argument is a fatal duplicate"
    command rm -rf "$d"
}

# --- assert_contract_carries ------------------------------------------------

test_assert_contract_carries_present_is_silent() {
    local out
    out="$(capture_assert assert_contract_carries id 'the AGNIX_CONFIG rule' 'AGNIX_CONFIG')"
    assert_equals "" "$out" "assert_contract_carries: a present token is silent"
}

# The tamper half: an absent token must FAIL rather than pass vacuously. Without
# this probe the detector is only ever driven with tokens that are genuinely
# present, so a broken tamper check would look identical to a working one.
test_assert_contract_carries_absent_token_fails() {
    local out
    out="$(capture_assert assert_contract_carries id 'some unrelated prose' 'AGNIX_CONFIG')"
    assert_contains "$out" "FAIL" "assert_contract_carries: an absent token fails"
}

test_assert_contract_carries_empty_region_fails() {
    local out
    out="$(capture_assert assert_contract_carries id '' 'AGNIX_CONFIG')"
    assert_contains "$out" "FAIL" "assert_contract_carries: an empty region fails"
}

# --- assert_file_defines (#830) ---------------------------------------------
#
# The helper exists to close a hole in `assert_file_contains`, so every case
# here is written as the DIVERGENT one — an input where the old raw-grep and the
# new helper disagree. A fixture that would pass under both proves nothing, and
# is precisely the defect #830 was filed about.
#
# defines_fixture <dir> <name> <line...> — write a throwaway fixture file.
defines_fixture() {
    local dir="$1" name="$2"
    shift 2
    command mkdir -p "$dir"
    command printf '%s\n' "$@" >"$dir/$name"
}

# THE case. The old assertion greps the whole file, so the comment explaining
# the setting satisfies it with the definition deleted. Anchoring alone is not
# enough — `# SKIP=77` is still line-initial after the `#`.
test_assert_file_defines_comment_does_not_satisfy() {
    local d out
    d="$(command mktemp -d)"
    defines_fixture "$d" gate.sh \
        '# Reserved exit code meaning "did NOT run".' \
        '# SKIP_EXIT_CODE=77'
    out="$(capture_assert assert_file_defines "$d/gate.sh" SKIP_EXIT_CODE "must not be satisfied by prose")"
    assert_contains "$out" "must not be satisfied by prose" \
        "assert_file_defines: a commented-out definition does NOT satisfy it"
    # Discriminator: the old helper is green on this very fixture, so the two
    # genuinely diverge here rather than the fixture being trivially broken.
    local old
    # lint-allow-unanchored: the control arm — this MUST be the old raw-text
    # helper, since the point is that it is satisfied where the new one is not.
    old="$(capture_assert assert_file_contains "$d/gate.sh" "SKIP_EXIT_CODE=77" "raw grep")"
    assert_equals "" "$old" \
        "assert_file_defines: (control) the raw-text assertion IS satisfied by the comment"
    command rm -rf "$d"
}

test_assert_file_defines_real_definition_passes() {
    local d out
    d="$(command mktemp -d)"
    defines_fixture "$d" gate.sh \
        '# Reserved exit code meaning "did NOT run".' \
        'SKIP_EXIT_CODE=77'
    out="$(capture_assert assert_file_defines "$d/gate.sh" SKIP_EXIT_CODE)"
    assert_equals "" "$out" "assert_file_defines: a real definition passes silently"
    command rm -rf "$d"
}

# Leading indentation is legitimate (a definition inside a function or block),
# so the anchor must allow it while still rejecting mid-line occurrences.
test_assert_file_defines_indented_definition_passes() {
    local d out
    d="$(command mktemp -d)"
    defines_fixture "$d" gate.sh '    INDENTED_SETTING=1'
    out="$(capture_assert assert_file_defines "$d/gate.sh" INDENTED_SETTING)"
    assert_equals "" "$out" "assert_file_defines: an indented definition passes"
    command rm -rf "$d"
}

# A `NAME=` appearing mid-command is a USE, not a definition.
test_assert_file_defines_midline_does_not_satisfy() {
    local d out
    d="$(command mktemp -d)"
    defines_fixture "$d" gate.sh 'echo SETTING=1'
    out="$(capture_assert assert_file_defines "$d/gate.sh" SETTING "mid-line is not a definition")"
    assert_contains "$out" "mid-line is not a definition" \
        "assert_file_defines: a mid-line occurrence does NOT satisfy it"
    command rm -rf "$d"
}

# A longer name that merely CONTAINS the sought one must not satisfy it. Both
# ends are needed and they pin DIFFERENT rules:
#   PREFIX_SETTING  — pinned by the index()==1 anchor (the name is not at col 1)
#   SETTING_EXTRA   — pinned by the trailing `=` (the name IS at col 1, and only
#                     requiring `NAME=` rather than `NAME` rejects it)
# Testing only the prefix end leaves the `=` rule unexercised — found by
# mutation: dropping the `=` survived a prefix-only test.
test_assert_file_defines_prefix_does_not_satisfy() {
    local d out
    d="$(command mktemp -d)"
    defines_fixture "$d" gate.sh 'PREFIX_SETTING=1'
    out="$(capture_assert assert_file_defines "$d/gate.sh" SETTING "prefix is not the name")"
    assert_contains "$out" "prefix is not the name" \
        "assert_file_defines: PREFIX_SETTING does NOT satisfy SETTING"
    command rm -rf "$d"
}

test_assert_file_defines_longer_name_does_not_satisfy() {
    local d out
    d="$(command mktemp -d)"
    defines_fixture "$d" gate.sh 'SETTING_EXTRA=1'
    out="$(capture_assert assert_file_defines "$d/gate.sh" SETTING "a longer name is not this name")"
    assert_contains "$out" "a longer name is not this name" \
        "assert_file_defines: SETTING_EXTRA does NOT satisfy SETTING (the '=' is required)"
    command rm -rf "$d"
}

# Matching is FIXED-STRING. A `.` in the name is a literal, not any-char — the
# BSD/GNU regex divergence CLAUDE.md flags is sidestepped by never building a
# pattern. Both arms are needed: that the literal matches, and that it does not
# match what a regex would have.
test_assert_file_defines_name_is_literal_not_regex() {
    local d out
    d="$(command mktemp -d)"
    defines_fixture "$d" a.toml 'tool.ruff=1'
    out="$(capture_assert assert_file_defines "$d/a.toml" "tool.ruff")"
    assert_equals "" "$out" "assert_file_defines: a dotted name matches literally"
    defines_fixture "$d" b.toml 'toolXruff=1'
    out="$(capture_assert assert_file_defines "$d/b.toml" "tool.ruff" "dot is not any-char")"
    assert_contains "$out" "dot is not any-char" \
        "assert_file_defines: the '.' does NOT match an arbitrary character"
    command rm -rf "$d"
}

# A NAME carrying its own `=` pins the VALUE, not just the presence. Both arms
# are needed: the right value passes, and a DIFFERENT value fails — otherwise
# the assertion would silently degrade to a presence check, which is how the
# swept call sites (pinning one sentinel across three files) would lose their
# teeth without anyone noticing.
test_assert_file_defines_value_form_pins_the_value() {
    local d out
    d="$(command mktemp -d)"
    defines_fixture "$d" gate.sh 'SKIP_EXIT_CODE=77'
    out="$(capture_assert assert_file_defines "$d/gate.sh" "SKIP_EXIT_CODE=77")"
    assert_equals "" "$out" "assert_file_defines: the pinned value passes"
    out="$(capture_assert assert_file_defines "$d/gate.sh" "SKIP_EXIT_CODE=99" "wrong value")"
    assert_contains "$out" "wrong value" \
        "assert_file_defines: a DIFFERENT value fails (the value is really pinned)"
    command rm -rf "$d"
}

# index()==1 is a PREFIX test, so the value form needs a right-hand boundary or
# a superset value satisfies the pin: `=770` would satisfy a pin of `=77`, and
# `|| exit 10` a pin of `|| exit 1` — the latter live in the swept ci.yml /
# release.yml assertion. Both were reproduced before the boundary was added.
# The earlier value test cannot catch this: it compares 77 against 99, which
# share no prefix, so it passes with and without the guard.
test_assert_file_defines_value_form_rejects_a_superset() {
    local d out
    d="$(command mktemp -d)"
    defines_fixture "$d" gate.sh 'SKIP_EXIT_CODE=770'
    out="$(capture_assert assert_file_defines "$d/gate.sh" "SKIP_EXIT_CODE=77" "770 is not 77")"
    assert_contains "$out" "770 is not 77" \
        "assert_file_defines: a LONGER value does not satisfy the pinned one"
    defines_fixture "$d" ci.yml 'ruff_version="$(bash bin/ruff-version.sh)" || exit 10'
    out="$(capture_assert assert_file_defines "$d/ci.yml" \
        'ruff_version="$(bash bin/ruff-version.sh)" || exit 1' "exit 10 is not exit 1")"
    assert_contains "$out" "exit 10 is not exit 1" \
        "assert_file_defines: '|| exit 10' does not satisfy a pin of '|| exit 1'"
    command rm -rf "$d"
}

# The boundary must tolerate what is invisible to the value: trailing whitespace
# and a `\` line continuation. Without this the guard would reject the real
# wrapped call sites it was added to protect.
test_assert_file_defines_value_form_tolerates_continuation() {
    local d out
    d="$(command mktemp -d)"
    defines_fixture "$d" gate.sh 'SKIP_EXIT_CODE=77   '
    out="$(capture_assert assert_file_defines "$d/gate.sh" "SKIP_EXIT_CODE=77")"
    assert_equals "" "$out" "assert_file_defines: trailing whitespace does not break the pin"
    defines_fixture "$d" wrapped.sh 'SKIP_EXIT_CODE=77 \'
    out="$(capture_assert assert_file_defines "$d/wrapped.sh" "SKIP_EXIT_CODE=77")"
    assert_equals "" "$out" "assert_file_defines: a trailing continuation does not break the pin"
    command rm -rf "$d"
}

# The failure must name the ACTUAL cause. A value mismatch and a commented-out
# definition are different problems with different fixes, and reporting "no
# non-comment line defines it" above a live definition sends the reader hunting
# for a commented-out one that does not exist. Both arms are asserted, since a
# diagnostic that says the same thing either way carries no information.
test_assert_file_defines_failure_distinguishes_cause() {
    local d out
    d="$(command mktemp -d)"
    defines_fixture "$d" drift.sh 'SKIP_EXIT_CODE=770'
    out="$(capture_assert assert_file_defines "$d/drift.sh" "SKIP_EXIT_CODE=77")"
    assert_contains "$out" "not with this exact value" \
        "assert_file_defines: a live definition with a different value says so"
    assert_not_contains "$out" "no non-comment line defines it" \
        "assert_file_defines: and does NOT claim the definition is missing"
    defines_fixture "$d" commented.sh '# SKIP_EXIT_CODE=77'
    out="$(capture_assert assert_file_defines "$d/commented.sh" "SKIP_EXIT_CODE=77")"
    assert_contains "$out" "no non-comment line defines it" \
        "assert_file_defines: a commented-out definition still reports as such"
    command rm -rf "$d"
}

# The value form must still exclude comments — this is the exact shape of the
# swept call sites, and the exact defect #830 reported.
test_assert_file_defines_value_form_excludes_comments() {
    local d out
    d="$(command mktemp -d)"
    defines_fixture "$d" gate.sh \
        '# run-all.sh renders it as [SKIP].' \
        '# SKIP_EXIT_CODE=77'
    out="$(capture_assert assert_file_defines "$d/gate.sh" "SKIP_EXIT_CODE=77" "commented value")"
    assert_contains "$out" "commented value" \
        "assert_file_defines: a commented-out valued definition does NOT satisfy it"
    command rm -rf "$d"
}

test_assert_file_defines_missing_file_fails() {
    local d out
    d="$(command mktemp -d)"
    out="$(capture_assert assert_file_defines "$d/absent.sh" SETTING "missing file")"
    assert_contains "$out" "missing file" "assert_file_defines: a missing file fails"
    assert_contains "$out" "File does not exist" \
        "assert_file_defines: the missing-file failure says so explicitly"
    command rm -rf "$d"
}

# The failure block must point at the comment that would have satisfied the old
# assertion — that is the line the reader needs to see to understand the hole.
test_assert_file_defines_failure_names_the_near_miss() {
    local d out
    d="$(command mktemp -d)"
    defines_fixture "$d" gate.sh '# SKIP_EXIT_CODE=77'
    out="$(capture_assert assert_file_defines "$d/gate.sh" SKIP_EXIT_CODE)"
    assert_contains "$out" "# SKIP_EXIT_CODE=77" \
        "assert_file_defines: the failure reports the commented near-miss"
    command rm -rf "$d"
}

# --- _fail's multi-line detail rendering (#1078) -----------------------------
#
# _fail indents each detail argument by eight spaces, and the gates added in
# #1078 rely on that indent as a LOAD-BEARING signal: a crashed analyzer's
# traceback is carried as evidence inside the report, and column-0 output means
# it leaked to the terminal instead. That distinction only holds if EVERY
# physical line of a multi-line argument is indented, which is what these pin.
#
# They belong here rather than only in validate-analyzer-guards.sh because _fail
# is the primitive ~94 suites share, while that fixture exercises exactly one
# shape (a 4-line traceback) through a real gate subprocess. These are the fast,
# direct regression tests for the properties the code's own comments claim.

# A multi-line argument is indented on every line, not just the first. This is
# the #1078 defect itself: `printf '        %s\n' "$arg"` prefixes only line one
# and leaves the rest — including a traceback's `ExceptionType: message` — at
# column 0.
test_fail_indents_every_line_of_a_multiline_detail() {
    local out
    out="$(capture_assert _fail "msg" $'first\nsecond\nthird')"
    assert_contains "$out" "        first" "_fail: the first line of a multi-line detail is indented"
    assert_contains "$out" "        second" "_fail: an INTERIOR line of a multi-line detail is indented"
    assert_contains "$out" "        third" "_fail: the LAST line of a multi-line detail is indented"
    # The discriminator: no detail line may sit at column 0. A line starting with
    # a non-space that is not the FAIL header or the 6-space message would mean
    # the per-line indent was skipped for that line.
    assert_not_contains "$out" $'\nsecond' "_fail: no interior line is left flush-left at column 0"
    assert_not_contains "$out" $'\nthird' "_fail: no trailing line is left flush-left at column 0"
}

# Indentation the CALLER's content already carried is preserved on top of the
# eight-space evidence indent — a traceback's own structure must survive.
test_fail_preserves_content_indentation() {
    local out
    out="$(capture_assert _fail "msg" $'Traceback:\n  File "x", line 1\n    raise E()')"
    assert_contains "$out" '          File "x", line 1' \
        "_fail: content indentation is preserved on top of the evidence indent"
}

# Single-line details must render exactly as before the #1078 rewrite — this is
# what ~94 existing suites depend on, and the property a rewrite most easily
# breaks.
test_fail_single_line_detail_is_unchanged() {
    local out
    out="$(capture_assert _fail "msg" "plain detail")"
    assert_contains "$out" "        plain detail" "_fail: a single-line detail is indented once"
    assert_not_contains "$out" "        plain detail
        plain detail" "_fail: a single-line detail is not duplicated"
}

# An empty-string argument printed one blank indented line before the rewrite
# and must still. Pinned because the natural line-walking implementations
# disagree about the empty case — some emit nothing at all.
test_fail_empty_detail_still_prints_one_blank_line() {
    local out lines
    out="$(capture_assert _fail "msg" "")"
    lines="$(command printf '%s\n' "$out" | command grep -c '^        $' || true)"
    assert_equals "1" "$lines" "_fail: an empty detail still prints exactly one blank indented line"
}

# Trailing newlines must not become trailing blank lines. The heredoc supplies
# its own terminator, so an un-stripped `$'a\nb\n'` would read as three lines —
# and a SINGLE `${detail%$'\n'}` strips only one, leaving the raw-file-read case
# (several trailing newlines) still broken.
test_fail_trailing_newlines_do_not_add_blank_lines() {
    local out blanks
    out="$(capture_assert _fail "msg" $'alpha\nbeta\n\n\n')"
    assert_contains "$out" "        beta" "_fail: content before the trailing newlines survives"
    blanks="$(command printf '%s\n' "$out" | command grep -c '^        $' || true)"
    assert_equals "0" "$blanks" "_fail: trailing newlines add no blank evidence lines"
}

# Evidence is DATA, never shell source. The heredoc is unquoted so `$detail`
# expands, but nothing expands the data itself and `read -r` keeps backslashes
# literal — so a report containing backticks or $(...) prints verbatim rather
# than executing. Worth pinning: a future rewrite reaching for `echo -e` or an
# eval-based split would silently break it.
test_fail_detail_is_data_not_shell() {
    local out
    out="$(capture_assert _fail "msg" 'a `id` b $(id) c ${HOME} d \e')"
    assert_contains "$out" 'a `id` b $(id) c ${HOME} d \e' \
        "_fail: backticks, \$(...), \${...} and backslashes are printed verbatim"
}

# A literal `EOF` line inside the evidence must not terminate the heredoc early
# and truncate the report — the delimiter is only recognized on its own line,
# and the data is fed through an expansion rather than typed into the script.
test_fail_literal_eof_line_does_not_truncate() {
    local out
    out="$(capture_assert _fail "msg" $'before\nEOF\nafter')"
    assert_contains "$out" "        after" \
        "_fail: a literal EOF line in the evidence does not truncate the report"
}

# --- assert_analyzer_report_captured (#1082) --------------------------------
#
# The shared crash guard five python3-backed lint gates call first.
# validate-analyzer-guards.sh drives it end-to-end through each real gate; these
# pin the helper's own contract directly, including the empty-rc case no real
# gate can produce.

# A zero rc is silent, even over a non-empty report — the report IS the output
# the later assertions read, not evidence of a crash.
test_analyzer_report_captured_zero_rc_is_silent() {
    local out
    out="$(capture_assert assert_analyzer_report_captured 0 "LANG python")"
    assert_output_empty "$out" "assert_analyzer_report_captured: rc 0 emits nothing"
}

# A non-zero rc names the crash and its exit code, and carries EVERY line of the
# report as indented evidence — the last traceback line is the one a reader needs.
test_analyzer_report_captured_crash_reports_evidence() {
    local out
    out="$(capture_assert assert_analyzer_report_captured 3 $'Traceback (most recent call last):\nBoomError: x')"
    assert_contains "$out" "the python3 analyzer crashed (exit 3)" \
        "assert_analyzer_report_captured: a non-zero rc names the crash and exit code"
    assert_contains "$out" "        Traceback (most recent call last):" \
        "assert_analyzer_report_captured: the report's first line is indented evidence"
    assert_contains "$out" "        BoomError: x" \
        "assert_analyzer_report_captured: the report's LAST line is indented evidence too"
    assert_not_contains "$out" "(no output captured)" \
        "assert_analyzer_report_captured: a real report does not get the placeholder"
}

# A crash with nothing captured still fires, with a placeholder rather than a
# blank evidence line.
test_analyzer_report_captured_empty_report_uses_placeholder() {
    local out
    out="$(capture_assert assert_analyzer_report_captured 1 "")"
    assert_contains "$out" "the python3 analyzer crashed (exit 1)" \
        "assert_analyzer_report_captured: an empty report still reports the crash"
    assert_contains "$out" "        (no output captured)" \
        "assert_analyzer_report_captured: an empty report renders the placeholder"
}

# An empty rc fails CLOSED: a caller that forgot to preset RC=0 or passed the
# wrong variable must fire the row, never pass and never error out of `[ -ne ]`.
test_analyzer_report_captured_empty_rc_fails_closed() {
    local out
    out="$(capture_assert assert_analyzer_report_captured "" "report")"
    assert_contains "$out" "the python3 analyzer crashed" \
        "assert_analyzer_report_captured: an empty rc fires the crash row"
    assert_not_contains "$out" "integer expression expected" \
        "assert_analyzer_report_captured: an empty rc does not error out of a numeric test"
}

# --- Run all tests ----------------------------------------------------------

run_test test_assert_true_whitespace_is_message "assert_true: whitespace last-arg is the message"
run_test test_assert_true_uppercase_is_message "assert_true: uppercase-initial last-arg is the message"
run_test test_assert_true_lowercase_is_command "assert_true: lowercase last-arg stays part of the command"
run_test test_assert_true_pass_is_silent "assert_true: a passing command is silent"

run_test test_assert_equals_pass_is_silent "assert_equals: equal values are silent"
run_test test_assert_equals_fail_reports "assert_equals: mismatch reports expected/actual"

run_test test_assert_not_empty_pass_is_silent "assert_not_empty: non-empty is silent"
run_test test_assert_not_empty_fail_reports "assert_not_empty: empty reports the message"

run_test test_assert_contains_pass_is_silent "assert_contains: present substring is silent"
run_test test_assert_contains_fail_reports "assert_contains: absent substring reports the message"

run_test test_assert_not_contains_pass_is_silent "assert_not_contains: absent substring is silent"
run_test test_assert_not_contains_fail_reports "assert_not_contains: present substring reports the message"

run_test test_assert_valid_json_pass_is_silent "assert_valid_json: well-formed JSON is silent"
run_test test_assert_valid_json_single_quote_value_is_safe "assert_valid_json: single-quote value is inert (no eval)"
run_test test_assert_valid_json_scalar_false_and_null_pass "assert_valid_json: valid scalars false/null pass (jq empty)"
run_test test_assert_valid_json_fail_reports "assert_valid_json: malformed JSON reports message + value"
run_test test_assert_valid_json_jq_absent_skips "assert_valid_json: jq-absent path is silent"

run_test test_skip_test_increments_counter "skip_test: increments TESTS_SKIPPED and sets TEST_STATUS"
run_test test_skip_after_failure_still_fails_the_suite "skip_test: a skip after a failure still fails the suite (#1723)"
run_test test_failure_after_skip_counts_once "skip_test: a failure after a skip counts only as failed (#1723)"
run_test test_skip_only_still_passes_the_suite "skip_test: a test that only skips counts once and the suite passes (#1723)"

run_test test_extract_contract_happy_path "extract_contract: returns the marked block"
run_test test_extract_contract_missing_id_fails "extract_contract: missing id fails loud"
run_test test_extract_contract_duplicate_across_files_fails "extract_contract: id in two files fails loud"
run_test test_extract_contract_duplicate_within_file_fails "extract_contract: id twice in one file fails loud"
run_test test_extract_contract_empty_id_fails "extract_contract: empty id fails loud"
run_test test_extract_contract_inline_mention_is_not_a_delimiter "extract_contract: prose mention is not a delimiter"
run_test test_extract_contract_mention_only_id_is_not_found "extract_contract: mention-only id does not resolve"
run_test test_extract_contract_indented_marker_is_a_delimiter "extract_contract: indented marker opens and closes a region"
run_test test_extract_contract_indented_mention_is_not_a_delimiter "extract_contract: indented prose mention is not a delimiter"
run_test test_extract_contract_regex_special_id_is_literal "extract_contract: regex-special id matches literally"
run_test test_extract_contract_explicit_file_scopes_the_search "extract_contract: explicit file scopes the search"

run_test test_assert_contract_carries_present_is_silent "assert_contract_carries: present token is silent"
run_test test_assert_contract_carries_absent_token_fails "assert_contract_carries: absent token fails"
run_test test_assert_contract_carries_empty_region_fails "assert_contract_carries: empty region fails"

run_test test_assert_file_defines_comment_does_not_satisfy "assert_file_defines: a commented-out definition does not satisfy (#830)"
run_test test_assert_file_defines_real_definition_passes "assert_file_defines: a real definition passes"
run_test test_assert_file_defines_indented_definition_passes "assert_file_defines: an indented definition passes"
run_test test_assert_file_defines_midline_does_not_satisfy "assert_file_defines: a mid-line use is not a definition"
run_test test_assert_file_defines_prefix_does_not_satisfy "assert_file_defines: a longer prefixed name does not satisfy"
run_test test_assert_file_defines_longer_name_does_not_satisfy "assert_file_defines: a longer suffixed name does not satisfy"
run_test test_assert_file_defines_name_is_literal_not_regex "assert_file_defines: the name matches literally, not as a regex"
run_test test_assert_file_defines_value_form_pins_the_value "assert_file_defines: a NAME=value form pins the value"
run_test test_assert_file_defines_value_form_rejects_a_superset "assert_file_defines: the value form rejects a superset value"
run_test test_assert_file_defines_failure_distinguishes_cause "assert_file_defines: the failure names value-drift vs commented-out"
run_test test_assert_file_defines_value_form_tolerates_continuation "assert_file_defines: the value form tolerates trailing space and continuation"
run_test test_assert_file_defines_value_form_excludes_comments "assert_file_defines: the value form still excludes comments"
run_test test_assert_file_defines_missing_file_fails "assert_file_defines: a missing file fails"
run_test test_assert_file_defines_failure_names_the_near_miss "assert_file_defines: the failure names the commented near-miss"

run_test test_fail_indents_every_line_of_a_multiline_detail "_fail: every line of a multi-line detail is indented (#1078)"
run_test test_fail_preserves_content_indentation "_fail: the detail's own indentation is preserved (#1078)"
run_test test_fail_single_line_detail_is_unchanged "_fail: a single-line detail renders as before (#1078)"
run_test test_fail_empty_detail_still_prints_one_blank_line "_fail: an empty detail still prints one blank line (#1078)"
run_test test_fail_trailing_newlines_do_not_add_blank_lines "_fail: trailing newlines add no blank lines (#1078)"
run_test test_fail_detail_is_data_not_shell "_fail: evidence is data, not shell (#1078)"
run_test test_fail_literal_eof_line_does_not_truncate "_fail: a literal EOF line does not truncate the report (#1078)"

run_test test_analyzer_report_captured_zero_rc_is_silent "assert_analyzer_report_captured: rc 0 is silent (#1082)"
run_test test_analyzer_report_captured_crash_reports_evidence "assert_analyzer_report_captured: a crash carries the report as evidence (#1082)"
run_test test_analyzer_report_captured_empty_report_uses_placeholder "assert_analyzer_report_captured: an empty report uses the placeholder (#1082)"
run_test test_analyzer_report_captured_empty_rc_fails_closed "assert_analyzer_report_captured: an empty rc fails closed (#1082)"

run_test test_hermetic_env_drops_bash_env_and_git_config "hermetic-env: sourcing the harness drops BASH_ENV and env-injected git config (#1274)"
run_test test_hermetic_env_allows_later_explicit_injection "hermetic-env: a per-command injection after load is untouched (#1274)"

generate_report
