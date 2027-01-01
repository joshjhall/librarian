#!/usr/bin/env bash
# Behavior gate for the repo-root taplo.toml (#1856).
#
# `just lint` and `just fmt` run taplo with no file list, so what they touch is
# decided by the config taplo discovers in the current directory. Without one,
# a checkout that has the `containers` submodule fails on the submodule's files.
# Every case copies the real config into a sandbox tree and runs the recipes'
# own commands there.
#
# Both directions are pinned, because an exclude list that matched everything
# would also pass: excluded trees are left alone, and badly formatted TOML in
# this repo's own files still fails.
#
# CI does not install taplo, so an absent binary exits the reserved 77 sentinel
# (rendered [SKIP] … did not run), never 0.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

CONFIG="$REPO_ROOT/taplo.toml"
SKIP_EXIT_CODE=77

test_suite "taplo config (taplo.toml)"

if ! command -v taplo >/dev/null 2>&1; then
    skip_test "GATE DID NOT RUN — taplo not available (install taplo to exercise taplo.toml)"
    generate_report
    return "$SKIP_EXIT_CODE" 2>/dev/null || exit "$SKIP_EXIT_CODE"
fi

# Physical path: taplo reports files under its resolved cwd, and macOS's $TMPDIR
# is a symlink (#932).
SANDBOX="$(command mktemp -d)"
SANDBOX="$(cd "$SANDBOX" && command pwd -P)"
trap 'command rm -rf "$SANDBOX"' EXIT

BAD_TOML='key   =    1'
GOOD_TOML='key = 1'
EXCLUDED_FILES="containers/Cargo.toml containers/crates/luggage/Cargo.toml .worktrees/issue-1/ruff.toml .claude/worktrees/w/ruff.toml node_modules/x/ruff.toml .git/x.toml"

# new_tree <name> [with-config] -> prints a tree whose own TOML is well formed
# and whose excluded directories each hold a badly formatted file.
new_tree() {
    local dir="$SANDBOX/$1" f
    command mkdir -p "$dir/plugins/p"
    printf '%s\n' "$GOOD_TOML" >"$dir/own.toml"
    printf '%s\n' "$GOOD_TOML" >"$dir/plugins/p/own.toml"
    for f in $EXCLUDED_FILES; do
        command mkdir -p "$dir/${f%/*}"
        printf '%s\n' "$BAD_TOML" >"$dir/$f"
    done
    [ "${2:-}" != "with-config" ] || command cp "$CONFIG" "$dir/taplo.toml"
    printf '%s\n' "$dir"
}

# run_taplo <tree> [args...] -> sets TAPLO_RC and TAPLO_OUT. TAPLO_CONFIG would
# outrank the discovered file, and RUST_LOG could hide the lines asserted on, so
# both are scrubbed.
run_taplo() {
    local dir="$1"
    shift
    TAPLO_RC=0
    TAPLO_OUT="$(cd "$dir" && command env -uTAPLO_CONFIG -uRUST_LOG taplo fmt "$@" 2>&1)" || TAPLO_RC=$?
}

test_excluded_trees_fail_without_config() {
    local dir f
    dir="$(new_tree control)"
    run_taplo "$dir" --check
    assert_exit 1 "$TAPLO_RC" "Control: the excluded files must fail with NO config, or the clean case below proves nothing"
    for f in $EXCLUDED_FILES; do
        assert_contains "$TAPLO_OUT" "not properly formatted path=\"$dir/$f\"" "Control: $f is found without the config"
    done
}

test_excluded_trees_are_not_checked() {
    local dir
    dir="$(new_tree clean with-config)"
    run_taplo "$dir" --check
    assert_exit 0 "$TAPLO_RC" "The submodule's and other worktrees' files must not fail the check"
    # A run that found no files at all would exit 0 too.
    assert_contains "$TAPLO_OUT" "$dir/plugins/p/own.toml" "This repo's own files are still collected"
}

test_own_bad_toml_still_fails() {
    local dir f
    dir="$(new_tree own with-config)"
    # One file at the root and one nested: an exclude can match only one depth.
    for f in own.toml plugins/p/own.toml; do
        printf '%s\n' "$BAD_TOML" >"$dir/$f"
    done
    run_taplo "$dir" --check
    assert_exit 1 "$TAPLO_RC" "Badly formatted TOML in this repo's own files must still fail"
    for f in own.toml plugins/p/own.toml; do
        assert_contains "$TAPLO_OUT" "not properly formatted path=\"$dir/$f\"" "$f is reported"
    done
}

test_fmt_leaves_excluded_trees_alone() {
    local dir f
    dir="$(new_tree fmt with-config)"
    printf '%s\n' "$BAD_TOML" >"$dir/plugins/p/own.toml"
    run_taplo "$dir"
    assert_exit 0 "$TAPLO_RC" "taplo fmt succeeds"
    assert_equals "$GOOD_TOML" "$(command cat "$dir/plugins/p/own.toml")" "This repo's own file is formatted"
    for f in $EXCLUDED_FILES; do
        assert_equals "$BAD_TOML" "$(command cat "$dir/$f")" "$f is not rewritten"
    done
}

run_test test_excluded_trees_fail_without_config "control: excluded trees fail with no config"
run_test test_excluded_trees_are_not_checked "excluded trees are not checked, own files are"
run_test test_own_bad_toml_still_fails "badly formatted TOML in this repo's own files still fails"
run_test test_fmt_leaves_excluded_trees_alone "taplo fmt does not rewrite excluded trees"

generate_report
