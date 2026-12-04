#!/usr/bin/env bash
# bin/prepush-quality-gates.sh — the lefthook pre-push entry point (#1020).
#
# The wrapper turns git's pre-push stdin into a changed-path list and hands it
# to `run-all.sh --parallel --changed-files <list>`. Its safety property is one
# direction only: when it cannot decide the pushed range it must run the FULL
# suite, never less. So every undecidable input below is a required full run,
# and the decidable ones must produce exactly the right list.
#
#   - existing remote branch    -> diff <remote-sha> <local-sha>
#   - new branch (zero sha)     -> diff from the merge-base with the base ref
#   - pure delete               -> nothing runs (#1054 short-circuit kept)
#   - empty / garbage stdin, an unknown local or remote sha, a new ref with no
#     resolvable base           -> FULL suite, with the reason printed
#   - LIBRARIAN_PREPUSH_FULL=1  -> FULL suite
#   - LIBRARIAN_PREPUSH_SERIAL=1 -> no --parallel
#
# The wrapper and the delete guard are COPIED into a sandbox repo (the wrapper
# derives its repo from its own location), and run-all.sh is replaced by a stub
# via PREPUSH_RUN_ALL that records the argv and the list it was handed. No
# network; git only against the sandbox.
#
# Pure bash + coreutils + git; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WRAPPER="$REPO_ROOT/bin/prepush-quality-gates.sh"
GUARD="$REPO_ROOT/bin/push-is-pure-delete.sh"
REAL_BASH="$(command -v bash)"

# Git's hook-exported environment, scrubbed so a pre-push run stays hermetic.
GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "pre-push quality-gates wrapper (#1020)"

ZERO40="0000000000000000000000000000000000000000"

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/prepush-wrapper-test.XXXXXX")"
trap 'command rm -rf "$SANDBOX"' EXIT

R="$SANDBOX/repo"
g() {
    env "${GIT_SCRUB[@]/#/-u}" git -C "$R" -c user.name=t -c user.email=t@example.invalid \
        -c commit.gpgsign=false "$@"
}

# Repo shape:  main: c1 (a.txt) --- c2 (b.txt)         <- origin/main
#              feature (from c1):  c3 (plugins/x.sh) --- c4 (tests/y.sh)
command mkdir -p "$R/bin"
env "${GIT_SCRUB[@]/#/-u}" git init -q -b main "$R" 2>/dev/null ||
    env "${GIT_SCRUB[@]/#/-u}" git init -q "$R"
g checkout -q -B main
command cp "$WRAPPER" "$GUARD" "$R/bin/"
echo a >"$R/a.txt"
g add -A && g commit -qm c1
C1="$(g rev-parse HEAD)"
echo b >"$R/b.txt"
g add -A && g commit -qm c2
C2="$(g rev-parse HEAD)"
g update-ref refs/remotes/origin/main "$C2"
g checkout -q -b feature "$C1"
command mkdir -p "$R/plugins" "$R/tests"
echo x >"$R/plugins/x.sh"
g add -A && g commit -qm c3
C3="$(g rev-parse HEAD)"
echo y >"$R/tests/y.sh"
g add -A && g commit -qm c4
C4="$(g rev-parse HEAD)"

STUB="$SANDBOX/run-all-stub.sh"
cat >"$STUB" <<'STUB_EOF'
#!/usr/bin/env bash
printf 'ARGS:'
printf ' %s' "$@"
printf '\n'
prev=""
for a in "$@"; do
    if [ "$prev" = "--changed-files" ]; then
        printf 'LIST:\n'
        cat "$a"
    fi
    prev="$a"
done
exit 0
STUB_EOF

# wrap <stdin text> [VAR=value...] — run the sandboxed wrapper with the stub.
wrap() {
    local input="$1"
    shift
    command printf '%s' "$input" |
        env "${GIT_SCRUB[@]/#/-u}" -uLIBRARIAN_PREPUSH_FULL -uLIBRARIAN_PREPUSH_SERIAL \
            -uPREPUSH_BASE_REF PREPUSH_RUN_ALL="$STUB" "$@" "$REAL_BASH" "$R/bin/prepush-quality-gates.sh" 2>&1
}

assert_full_run() { # <output> <reason-substring> <message>
    assert_contains "$1" "quality-gates: FULL SUITE — $2" "$3: falls back to the full suite, naming why"
    assert_contains "$1" "ARGS: --parallel" "$3: the runner still runs (in parallel)"
    assert_not_contains "$1" "--changed-files" "$3: nothing is narrowed"
}

test_existing_branch_diffs_remote_to_local() {
    local out
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
")"
    assert_contains "$out" "ARGS: --parallel --changed-files" "the narrowed parallel run is requested"
    assert_contains "$out" "LIST:
tests/y.sh" "only the commit the remote lacks is in the list"
    assert_not_contains "$out" "plugins/x.sh" "a path the remote already has is NOT in the list"
}

test_new_branch_diffs_from_the_merge_base() {
    local out
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $ZERO40
")"
    assert_contains "$out" "LIST:
plugins/x.sh
tests/y.sh" "a new branch lists every path since its merge-base with origin/main"
    assert_not_contains "$out" "b.txt" "main's own later commit (past the merge-base) is not listed"
}

test_pure_delete_runs_nothing() {
    local out
    out="$(wrap "(delete) $ZERO40 refs/heads/gone $C3
")"
    assert_contains "$out" "skipped — this push only deletes refs (#1054)" "the delete short-circuit is kept"
    assert_not_contains "$out" "ARGS:" "the runner is not invoked for a pure delete"
}

test_empty_stdin_runs_full() {
    assert_full_run "$(wrap "")" "no ref lines on stdin" "empty stdin"
}

test_garbage_stdin_runs_full() {
    # Fewer than four fields: not a ref line git could have written.
    assert_full_run "$(wrap "garbage
")" "malformed ref line" "garbage stdin"
}

test_unknown_local_sha_runs_full() {
    assert_full_run "$(wrap "refs/heads/feature deadbeefdeadbeefdeadbeefdeadbeefdeadbeef refs/heads/feature $C3
")" "local sha deadbeef" "unknown local sha"
}

test_unknown_remote_sha_runs_full() {
    # A force-push over a remote tip this clone never fetched.
    assert_full_run "$(wrap "refs/heads/feature $C4 refs/heads/feature deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
")" "remote sha deadbeef" "unknown remote sha"
}

test_new_ref_without_base_runs_full() {
    local out
    g update-ref -d refs/remotes/origin/main
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $ZERO40
")"
    g update-ref refs/remotes/origin/main "$C2"
    assert_full_run "$out" "new ref refs/heads/feature has no resolvable base" "new ref, no origin/main"
}

test_base_ref_override_is_honoured() {
    local out
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $ZERO40
" PREPUSH_BASE_REF="$C3")"
    assert_contains "$out" "LIST:
tests/y.sh" "PREPUSH_BASE_REF picks the merge-base"
}

test_full_override_forces_full_suite() {
    assert_full_run "$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
" LIBRARIAN_PREPUSH_FULL=1)" "LIBRARIAN_PREPUSH_FULL=1" "LIBRARIAN_PREPUSH_FULL=1"
}

test_serial_override_drops_parallel() {
    local out
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
" LIBRARIAN_PREPUSH_SERIAL=1)"
    assert_contains "$out" "ARGS: --changed-files" "serial mode still narrows"
    assert_not_contains "$out" "--parallel" "serial mode does not pass --parallel"
}

test_runner_exit_code_propagates() {
    # A red suite must block the push: the wrapper's status is the runner's.
    local failing="$SANDBOX/failing-stub.sh" rc=0
    command printf '#!/usr/bin/env bash\nexit 1\n' >"$failing"
    command printf 'refs/heads/feature %s refs/heads/feature %s\n' "$C4" "$C3" |
        env "${GIT_SCRUB[@]/#/-u}" PREPUSH_RUN_ALL="$failing" \
            "$REAL_BASH" "$R/bin/prepush-quality-gates.sh" >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "a failing narrowed run fails the hook"
    rc=0
    command printf '' |
        env "${GIT_SCRUB[@]/#/-u}" PREPUSH_RUN_ALL="$failing" \
            "$REAL_BASH" "$R/bin/prepush-quality-gates.sh" >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "a failing full fallback run fails the hook"
}

test_multi_ref_push_unions_and_skips_deletes() {
    # Two refs in one push: a real push and a delete. The list is the union of
    # the real refs' ranges; the delete contributes nothing and does not make
    # the push "pure delete".
    local out
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
(delete) $ZERO40 refs/heads/gone $C2
refs/heads/other $C3 refs/heads/other $C1
")"
    assert_contains "$out" "LIST:
plugins/x.sh
tests/y.sh" "two real refs yield the union of their ranges, sorted"
    assert_not_contains "$out" "skipped" "a delete mixed with a push is not a pure delete"
    assert_not_contains "$out" "b.txt" "the delete ref contributes no paths"
}

test_rename_lists_both_paths() {
    # A renamed file must list its OLD path as well: a gate naming the old
    # path is exactly the one the rename can break.
    local out c5
    g checkout -q -b renamed "$C4"
    g mv tests/y.sh tests/z.sh
    g commit -qm c5
    c5="$(g rev-parse HEAD)"
    g checkout -q feature
    out="$(wrap "refs/heads/renamed $c5 refs/heads/renamed $C4
")"
    assert_contains "$out" "LIST:
tests/y.sh
tests/z.sh" "a rename lists both the old and the new path"
}

test_empty_range_still_runs_the_runner() {
    # A decidable range with no changed paths (remote == local) hands the
    # runner an empty list. Only the hand-off is pinned here; narrow_init's
    # empty-list fail-open is test_empty_list_forces_full_suite (narrowing suite).
    local out
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C4
")"
    assert_contains "$out" "ARGS: --parallel --changed-files" "the runner is still invoked on an empty range"
    assert_not_contains "$out" "skipped" "an empty range is not treated as a pure delete"
}

test_wrapper_is_executable() {
    assert_true "[ -x '$WRAPPER' ]" "bin/prepush-quality-gates.sh is executable"
}

run_test test_existing_branch_diffs_remote_to_local "existing branch: the list is remote..local"
run_test test_new_branch_diffs_from_the_merge_base "new branch: the list is merge-base..local"
run_test test_pure_delete_runs_nothing "pure delete: nothing runs (#1054)"
run_test test_empty_stdin_runs_full "empty stdin: full suite"
run_test test_garbage_stdin_runs_full "garbage stdin: full suite"
run_test test_unknown_local_sha_runs_full "unknown local sha: full suite"
run_test test_unknown_remote_sha_runs_full "unknown remote sha: full suite"
run_test test_new_ref_without_base_runs_full "new ref with no resolvable base: full suite"
run_test test_base_ref_override_is_honoured "PREPUSH_BASE_REF overrides the merge-base ref"
run_test test_full_override_forces_full_suite "LIBRARIAN_PREPUSH_FULL=1 forces the full suite"
run_test test_serial_override_drops_parallel "LIBRARIAN_PREPUSH_SERIAL=1 runs serially"
run_test test_runner_exit_code_propagates "the runner's failure fails the hook"
run_test test_multi_ref_push_unions_and_skips_deletes "multi-ref push: union of ranges, deletes contribute nothing"
run_test test_rename_lists_both_paths "rename: both the old and the new path are listed"
run_test test_empty_range_still_runs_the_runner "empty range: the runner still runs"
run_test test_wrapper_is_executable "the wrapper is executable"

generate_report
