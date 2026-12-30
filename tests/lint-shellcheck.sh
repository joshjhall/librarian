#!/usr/bin/env bash
# Shellcheck gate for the bundled shell scripts.
#
# Every `*.sh` in librarian-proper (plugins/ tests/ bin/) is checked with
# `shellcheck --severity=warning` — the same invocation the lefthook pre-commit
# hook runs, promoted here into tests/run-all.sh so CI (and pre-push) enforce it,
# not just the committer's machine. This complements tests/lint-shell-portability.sh
# (which bans bash-4 constructs for macOS bash-3.2) with shellcheck's broader
# correctness/quoting analysis.
#
# When shellcheck is absent (bare host without the devcontainer's tooling) the
# gate exits the reserved sentinel 77, which run-all.sh renders `[SKIP] … did not
# run` rather than `[ok]` (#571, the same inert-gate fix #538 made for the Python
# gate). A silent skip is indistinguishable from a pass, which is how a gate can
# sit inert unnoticed. CI installs shellcheck so the gate actually runs there.
#
# Scope: plugins/ tests/ bin/ only. The containers/ submodule is a separate repo
# with its own CI — out of scope here.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "Shellcheck (bundled shell scripts)"

# Reserved exit code meaning "this gate did NOT run" (autotools SKIP convention).
# run-all.sh renders it as [SKIP] instead of [ok] and does not fail the suite.
SKIP_EXIT_CODE=77

if ! command -v shellcheck >/dev/null 2>&1; then
    skip_test "GATE DID NOT RUN — shellcheck not available (install shellcheck to lint the shell scripts)"
    generate_report
    return "$SKIP_EXIT_CODE" 2>/dev/null || exit "$SKIP_EXIT_CODE"
fi

# List librarian-proper shell scripts (absolute paths, sorted). Excludes the
# containers/ submodule (separate repo).
list_shell_scripts() {
    command find "$REPO_ROOT/plugins" "$REPO_ROOT/tests" "$REPO_ROOT/bin" \
        -type f -name '*.sh' 2>/dev/null | command sort
}

scripts_list="$(list_shell_scripts)"

# Pre-push narrowing (#1020): a narrowed run-all.sh exports PREPUSH_CHANGED_FILES
# and this lint then scans only the changed scripts. The corpus guard below still
# checks the FULL discovery list, and every negative fixture still runs, so the
# gate proves itself on every run. Unset (CI, `just test`) it scans everything.
# shellcheck source=tests/lib/narrow.sh
. "$SCRIPT_DIR/lib/narrow.sh"
scan_list="$(narrow_scope_scripts "$REPO_ROOT" "$scripts_list")"
narrow_scope_note "$scripts_list" "$scan_list"

# Guard: the gate must actually inspect something.
test_corpus_non_empty() {
    assert_not_empty "$scripts_list" "At least one shell script must be present to lint"
}

# Run shellcheck on several files at once (#1876), one process per file. Each
# worker writes its file's output to <n>.out and its exit status to <n>.rc, where
# <n> is the file's place in the scan list, and the loop below reports them in
# that order. The cap is low because pre-push already runs every shard at once.
MAX_PROCS=4
RESULTS_DIR="$(command mktemp -d)"
trap 'command rm -rf "$RESULTS_DIR"' EXIT

run_shellchecks() {
    local n=0 f
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        n=$((n + 1))
        command printf '%s\0%s\0' "$RESULTS_DIR/$n" "$f"
    done <<<"$scan_list" >"$RESULTS_DIR/jobs"
    # GNU xargs runs the command once even on empty input.
    [ "$n" -gt 0 ] || return 0
    # A failure here is not fatal: a file it left without a status fails below.
    # xargs stops when a worker is killed, so every file after it fails too, and
    # the line printed here is the sign of that.
    # shellcheck disable=SC2016  # the worker's own shell expands these
    command xargs -0 -n 2 -P "$MAX_PROCS" sh -c \
        'shellcheck --severity=warning "$2" >"$1.out" 2>&1; echo "$?" >"$1.rc"' sh \
        <"$RESULTS_DIR/jobs" || command printf 'lint-shellcheck.sh: xargs exited %s\n' "$?" >&2
}

# Per-file shellcheck at --severity=warning (matches the lefthook hook). Any
# warning or error fails the gate for that file, surfacing shellcheck's output.
# So does a file with no recorded status, whose worker died or never ran.
CUR_FILE=""
CUR_RESULT=""
test_file_shellcheck() {
    local out="" rc=""
    [ ! -r "$CUR_RESULT.out" ] || out="$(command cat "$CUR_RESULT.out")"
    [ ! -r "$CUR_RESULT.rc" ] || rc="$(command cat "$CUR_RESULT.rc")"
    assert_equals "0" "${rc:-no exit status recorded}" \
        "shellcheck (warning) must pass for ${CUR_FILE#"$REPO_ROOT"/}
$out"
}

run_test test_corpus_non_empty "Shell-script corpus is non-empty (gate is not a no-op)"

run_shellchecks

file_index=0
while IFS= read -r f; do
    [ -n "$f" ] || continue
    file_index=$((file_index + 1))
    CUR_FILE="$f"
    CUR_RESULT="$RESULTS_DIR/$file_index"
    run_test test_file_shellcheck "${f#"$REPO_ROOT"/}: shellcheck --severity=warning"
done <<<"$scan_list"

generate_report
