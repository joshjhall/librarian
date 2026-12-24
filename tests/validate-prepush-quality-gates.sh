#!/usr/bin/env bash
# bin/prepush-quality-gates.sh — the lefthook pre-push entry point (#1020).
#
# The wrapper turns git's pre-push stdin into a changed-path list and hands it
# to `run-all.sh --parallel --changed-files <list>`. Its safety property is one
# direction only: when it cannot decide the pushed range it must run the FULL
# suite, never less. So every undecidable input below is a required full run,
# and the decidable ones must produce exactly the right list.
#
#   - fast-forward push         -> diff <remote-sha> <local-sha>
#   - rewritten push (remote sha not an ancestor: rebase + force-push)
#                               -> diff from the merge-base with the base ref,
#                                  so main's commits never widen the list (#1318)
#   - new branch (zero sha)     -> diff from the merge-base with the base ref
#   - pure delete               -> nothing runs (#1054 short-circuit kept)
#   - empty stdin, and the remote has HEAD (up-to-date push) -> nothing runs
#   - any other empty stdin, garbage stdin, an unknown local or remote sha,
#     a new ref with no resolvable base (new or rewritten) -> FULL suite, with the
#     reason printed
#   - no path that starts the suite (docs/ only, or an empty range) -> nothing
#     runs (#1692, #1702)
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

# This suite runs inside a pre-push that already holds one of the host's slots, so
# it must not wait for another (#1604). validate-prepush-slots.sh covers them.
export LIBRARIAN_PREPUSH_SLOTS=0

ZERO40="0000000000000000000000000000000000000000"

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/prepush-wrapper-test.XXXXXX")"
HOLDER=""
trap '[ -z "$HOLDER" ] || kill "$HOLDER" 2>/dev/null; command rm -rf "$SANDBOX"' EXIT

R="$SANDBOX/repo"
g() {
    env "${GIT_SCRUB[@]/#/-u}" git -C "$R" -c user.name=t -c user.email=t@example.invalid \
        -c commit.gpgsign=false "$@"
}

# Repo shape:  main: c1 (a.txt) --- c2 (b.txt)         <- origin/main
#              feature (from c1):  c3 (plugins/x.sh) --- c4 (tests/y.sh)
command mkdir -p "$R/bin" "$R/tests/lib"
env "${GIT_SCRUB[@]/#/-u}" git init -q -b main "$R" 2>/dev/null ||
    env "${GIT_SCRUB[@]/#/-u}" git init -q "$R"
g checkout -q -B main
command cp "$WRAPPER" "$GUARD" "$REPO_ROOT/bin/prepush-record.sh" "$REPO_ROOT/bin/bounded-run.sh" \
    "$REPO_ROOT/bin/prepush-slots.sh" "$R/bin/"
command cp "$REPO_ROOT/tests/lib/narrow.sh" "$R/tests/lib/"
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

test_deleted_file_is_listed() {
    # A deleted FILE (not a deleted ref — that is test_pure_delete_runs_nothing,
    # #1054) must reach the list: narrow_init then maps it or, if no stage
    # names it, falls back to the full suite (validate-prepush-narrowing.sh).
    local out c6
    g checkout -q -b deleted "$C4"
    g rm -q plugins/x.sh
    g commit -qm c6
    c6="$(g rev-parse HEAD)"
    g checkout -q feature
    out="$(wrap "refs/heads/deleted $c6 refs/heads/deleted $C4
")"
    assert_contains "$out" "--changed-files" "a delete-only push still hands the runner a list"
    assert_contains "$out" "LIST:
plugins/x.sh" "the deleted file's path is listed"
}

test_empty_range_starts_nothing() {
    # A tag on a commit the remote has, or a branch cut from main and not changed.
    local out
    out="$(wrap "refs/tags/v1 $C2 refs/tags/v1 $ZERO40
")"
    assert_contains "$out" "skipped — no changed path starts the suite" "a known, empty range is skipped, and said"
    assert_not_contains "$out" "ARGS:" "the runner is not invoked"
}

# --- Which paths start the suite (#1692, #1702) --------------------------------

# push_paths <path...> — the wrapper's output for a push adding just those paths.
# DEL=1: for a push deleting them, over a remote that has them.
push_paths() {
    local p from to
    g checkout -q -B paths "$C4"
    for p in "$@"; do
        command mkdir -p "$(command dirname "$R/$p")"
        echo new >>"$R/$p"
    done
    g add -A && g commit -qm add
    from="$C4"
    to="$(g rev-parse HEAD)"
    if [ -n "${DEL:-}" ]; then
        g rm -q -- "$@" && g commit -qm del
        from="$to"
        to="$(g rev-parse HEAD)"
    fi
    g checkout -q feature
    wrap "refs/heads/paths $to refs/heads/paths $from
"
}

test_paths_that_start_the_suite() {
    local p
    for p in plugins/p/deep.sh tests/new.sh tests/lib/new.sh tests/shards/new.sh tests/run-all.sh \
        bin/new.sh bin/deep/new.sh .github/new.yml .github/workflows/new.yml lefthook.yml "plugins/caf$(command printf '\303\251').md"; do
        assert_contains "$(push_paths "$p")" "ARGS: --parallel --changed-files" "a push adding $p starts the suite"
        assert_contains "$(DEL=1 push_paths "$p")" "ARGS: --parallel --changed-files" "a push only deleting $p starts it too"
    done
}

test_paths_that_do_not_start_the_suite() {
    local out
    out="$(push_paths docs/a.md docs/bin/b.sh ruff.toml)"
    assert_contains "$out" "skipped — no changed path starts the suite" "docs/ and root config files start nothing"
    assert_not_contains "$out" "ARGS:" "the runner is not invoked"
    out="$(DEL=1 push_paths docs/a.md)"
    assert_contains "$out" "skipped — no changed path starts the suite" "deleting a docs/ file starts nothing either"
    assert_not_contains "$out" "ARGS:" "the runner is not invoked for it"
    out="$(push_paths docs/a.md bin/new.sh)"
    assert_contains "$out" "LIST:
bin/new.sh
docs/a.md" "one path that starts it is enough, and the list keeps every path"
}

test_a_new_full_suite_path_starts_the_suite() {
    # The wrapper reads narrow.sh's own rule, so a new arm needs no second edit.
    local out
    assert_contains "$(push_paths newdir/x)" "skipped — no changed path starts the suite" "control: newdir/ starts nothing today"
    command awk '{ print } /^narrow_failopen_reason\(\)/ { f = 1 }
        f && /case "\$1" in/ { print "        newdir/*) command printf new ;;"; f = 0 }' \
        "$REPO_ROOT/tests/lib/narrow.sh" >"$SANDBOX/narrow-new.sh"
    g checkout -q -B paths "$C4"
    command mkdir -p "$R/newdir"
    echo x >"$R/newdir/x"
    g add -A && g commit -qm newdir
    command cp "$SANDBOX/narrow-new.sh" "$R/tests/lib/narrow.sh"
    out="$(wrap "refs/heads/paths $(g rev-parse HEAD) refs/heads/paths $C4
")"
    g checkout -q -f feature
    assert_contains "$out" "ARGS: --parallel --changed-files" "with an arm for newdir/, it starts the suite"
}

test_an_undecidable_selection_runs_full() {
    local out
    command mv "$R/tests/lib/narrow.sh" "$SANDBOX/narrow-away.sh"
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
")"
    command mv "$SANDBOX/narrow-away.sh" "$R/tests/lib/narrow.sh"
    assert_full_run "$out" "cannot read tests/lib/narrow.sh" "no narrow.sh"

    # The file is there but the rule is not. A bin/ path needs the rule.
    g checkout -q -B paths "$C4"
    echo x >"$R/bin/new.sh"
    g add -A && g commit -qm bin
    command printf ':\n' >"$R/tests/lib/narrow.sh"
    out="$(wrap "refs/heads/paths $(g rev-parse HEAD) refs/heads/paths $C4
")"
    assert_full_run "$out" "cannot read tests/lib/narrow.sh" "narrow.sh without its rule"

    # The sorted list disappears before it is read back (narrow.sh is sourced
    # between the two).
    g checkout -q -- tests/lib/narrow.sh
    command mkdir -p "$SANDBOX/gonetmp"
    command printf 'command rm -f "%s"/prepush-changed.*\n' "$SANDBOX/gonetmp" >>"$R/tests/lib/narrow.sh"
    out="$(wrap "refs/heads/paths $(g rev-parse HEAD) refs/heads/paths $C4
" TMPDIR="$SANDBOX/gonetmp")"
    g checkout -q -f feature
    assert_full_run "$out" "cannot read the sorted change list" "the sorted list is gone"

    # A failed sort must not read as an empty range.
    command mkdir -p "$SANDBOX/badsort"
    command printf '#!/usr/bin/env bash\nexit 2\n' >"$SANDBOX/badsort/sort"
    command chmod +x "$SANDBOX/badsort/sort"
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
" PATH="$SANDBOX/badsort:$PATH")"
    assert_full_run "$out" "cannot read the change list" "sort fails"

    # A directory takes the list's place after it was read, so the sorted list
    # cannot be written back.
    command mkdir -p "$SANDBOX/swapsort" "$SANDBOX/swaptmp"
    command printf '#!/usr/bin/env bash\n"%s" "$@"\nfor f in "%s"/prepush-changed.*; do rm -f "$f"; mkdir "$f"; done\n' \
        "$(command -v sort)" "$SANDBOX/swaptmp" >"$SANDBOX/swapsort/sort"
    command chmod +x "$SANDBOX/swapsort/sort"
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
" PATH="$SANDBOX/swapsort:$PATH" TMPDIR="$SANDBOX/swaptmp")"
    assert_full_run "$out" "cannot write the sorted change list" "the list cannot be written back"
}

test_a_full_disk_runs_full() {
    # A list that cannot be written must not read as an empty range either.
    if [ ! -c /dev/full ]; then
        skip_test "no /dev/full"
        return
    fi
    local out d="$SANDBOX/fulldisk"
    command mkdir -p "$d"
    # A link, because the wrapper removes its list on exit.
    command ln -sf /dev/full "$d/list"
    command printf '#!/usr/bin/env bash\ncase "$*" in *prepush-changed*) echo "%s" ;; *) exec "%s" "$@" ;; esac\n' \
        "$d/list" "$(command -v mktemp)" >"$d/mktemp"
    # Reading /dev/full never ends. Read it as the empty file a full disk leaves.
    command printf '#!/usr/bin/env bash\ncase "$*" in *"%s"*) exit 0 ;; *) exec "%s" "$@" ;; esac\n' \
        "$d/list" "$(command -v awk)" >"$d/awk"
    command chmod +x "$d/mktemp" "$d/awk"
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
" PATH="$d:$PATH")"
    assert_full_run "$out" "cannot write the change list" "the disk is full"
}

# rebase_fixture — main gains a commit touching tests/lib/ (shared plumbing that
# forces the FULL suite), origin/main moves to it, and feature is rebased onto
# it. Sets C_MAIN and C4R (the rebased feature tip). Rebuilt from C2 on every
# call so each test gets a fresh, identical shape. Restore with
# `g update-ref refs/remotes/origin/main "$C2"` when done.
rebase_fixture() {
    g checkout -q -B main "$C2"
    command mkdir -p "$R/tests/lib"
    echo m >"$R/tests/lib/m.sh"
    g add -A && g commit -qm c_main
    C_MAIN="$(g rev-parse HEAD)"
    g update-ref refs/remotes/origin/main "$C_MAIN"
    g checkout -q -B rebased "$C_MAIN"
    g cherry-pick "$C3" "$C4" >/dev/null
    C4R="$(g rev-parse HEAD)"
    g checkout -q feature
}

test_rebased_force_push_diffs_from_merge_base() {
    # #1318: rebase onto main, then force-push. The remote sha (C4) is the OLD
    # tip on the old base; diffing C4..C4R would pull in main's c2 and c_main,
    # and c_main's tests/lib/ path would force the full suite for work that is
    # not on this branch. The list must be the branch's own paths only.
    local out
    rebase_fixture
    out="$(wrap "refs/heads/feature $C4R refs/heads/feature $C4
")"
    g update-ref refs/remotes/origin/main "$C2"
    assert_contains "$out" "ARGS: --parallel --changed-files" "a rebased force-push is narrowed, not run full"
    assert_contains "$out" "LIST:
plugins/x.sh
tests/y.sh" "the list is the branch's own paths since the new merge-base"
    assert_not_contains "$out" "tests/lib/m.sh" "main's commit landed during the rebase is NOT listed"
    assert_not_contains "$out" "b.txt" "main's earlier commit is NOT listed"
}

test_rebase_past_a_stale_origin_main_only_widens() {
    # The rebase used a newer main than this clone's origin/main (still C2):
    # the merge-base is older, so the list carries main's c_main too. Wider is
    # the safe direction; the branch's own paths must still all be there.
    local out
    rebase_fixture
    g update-ref refs/remotes/origin/main "$C2"
    out="$(wrap "refs/heads/feature $C4R refs/heads/feature $C4
")"
    assert_contains "$out" "LIST:
plugins/x.sh
tests/lib/m.sh
tests/y.sh" "a stale origin/main widens the list to include main's newer commit"
    assert_not_contains "$out" "b.txt" "commits at or below the stale base are still excluded"
}

test_rewritten_push_replaces_not_unions() {
    # The rewritten tip C3' drops c4, so tests/y.sh — changed by the OLD tip C4
    # — no longer differs from base. The merge-base REPLACES the old tip as the
    # range start; a union with C4..C3' would list y.sh again.
    local out c3r
    rebase_fixture
    c3r="$(g rev-parse "$C4R^")"
    out="$(wrap "refs/heads/feature $c3r refs/heads/feature $C4
")"
    g update-ref refs/remotes/origin/main "$C2"
    assert_contains "$out" "LIST:
plugins/x.sh" "the rewritten tip's own path is listed"
    assert_not_contains "$out" "tests/y.sh" "a path only the old tip changed is NOT listed"
}

test_rewound_branch_runs_full() {
    # The new tip is already in origin/main, so the range is empty, but the
    # remote's files do change.
    assert_full_run "$(wrap "refs/heads/feature $C1 refs/heads/feature $C4
")" "non-fast-forward push of refs/heads/feature adds nothing to its base" "a branch rewound into its base"
}

test_non_ancestor_without_base_runs_full() {
    local out
    rebase_fixture
    g update-ref -d refs/remotes/origin/main
    out="$(wrap "refs/heads/feature $C4R refs/heads/feature $C4
")"
    g update-ref refs/remotes/origin/main "$C2"
    assert_full_run "$out" "non-fast-forward push of refs/heads/feature has no resolvable base" \
        "non-ancestor remote sha, no base ref"
}

test_non_ancestor_honours_base_ref() {
    # The rewritten-push base comes from the same chain as a new ref's, so
    # PREPUSH_BASE_REF wins over origin/main: basing on C3' leaves only y.sh.
    local out c3r
    rebase_fixture
    c3r="$(g rev-parse "$C4R^")"
    out="$(wrap "refs/heads/feature $C4R refs/heads/feature $C4
" PREPUSH_BASE_REF="$c3r")"
    g update-ref refs/remotes/origin/main "$C2"
    assert_contains "$out" "LIST:
tests/y.sh" "PREPUSH_BASE_REF picks the rewritten push's merge-base"
    assert_not_contains "$out" "plugins/x.sh" "paths below the override base are not listed"
}

# --- The pass record for CI (#1606) -------------------------------------------
# A real bare remote; validate-prepush-record.sh owns the record's own format.

BARE="$SANDBOX/remote.git"
env "${GIT_SCRUB[@]/#/-u}" git init -q --bare "$BARE"
g remote add rec "$BARE"

# hook_run <remote arg> <stub> <stdin> [VAR=value...] — the hook as lefthook
# calls it; sets HOOK_OUT / HOOK_RC. The caller's own LIBRARIAN_PREPUSH_* must
# not reach it: this suite runs INSIDE a push that may set them.
hook_run() {
    local remote="$1" stub="$2" input="$3"
    shift 3
    HOOK_RC=0
    HOOK_OUT="$(command printf '%s' "$input" |
        env "${GIT_SCRUB[@]/#/-u}" -uLIBRARIAN_PREPUSH_FULL -uLIBRARIAN_PREPUSH_SERIAL \
            -uLIBRARIAN_PREPUSH_RECORD -uLIBRARIAN_TEST_TIER -uPREPUSH_BASE_REF PREPUSH_RUN_ALL="$stub" "$@" \
            "$REAL_BASH" "$R/bin/prepush-quality-gates.sh" "$remote" 2>&1)" || HOOK_RC=$?
}
# push_hook <args as hook_run> — the same, from a fresh record namespace.
push_hook() {
    env "${GIT_SCRUB[@]/#/-u}" git -C "$BARE" update-ref -d refs/prepush/feature
    hook_run "$@"
}
record() { env "${GIT_SCRUB[@]/#/-u}" git -C "$BARE" log -1 --format=%B refs/prepush/feature 2>/dev/null || :; }

NEW_REF="refs/heads/feature $C4 refs/heads/feature $ZERO40
"

test_green_run_is_recorded() {
    push_hook rec "$STUB" "$NEW_REF"
    assert_equals "0" "$HOOK_RC" "the hook passes"
    assert_equals "prepush-record v1
sha=$C4
scope=narrowed
paths:
plugins/x.sh
tests/y.sh" "$(record)" "a green narrowed run records the SHA and exactly the paths it covered"

    push_hook rec "$STUB" "$NEW_REF" LIBRARIAN_PREPUSH_FULL=1
    assert_contains "$(record)" "scope=full" "a green full run records full scope"
}

test_a_skipped_suite_is_not_recorded() {
    local d
    g checkout -q -B docsonly "$C4"
    command mkdir -p "$R/docs"
    echo d >"$R/docs/only.md"
    g add -A && g commit -qm docs
    d="$(g rev-parse HEAD)"
    push_hook rec "$STUB" "refs/heads/docsonly $d refs/heads/feature $C4
"
    assert_contains "$HOOK_OUT" "no changed path starts the suite" "control: the suite did not start"
    assert_equals "" "$(record)" "so no pass is recorded for CI"
    push_hook rec "$STUB" "refs/heads/docsonly $d refs/heads/feature $C4
" LIBRARIAN_PREPUSH_FULL=1
    assert_full_run "$HOOK_OUT" "LIBRARIAN_PREPUSH_FULL=1" "the full override still wins"
    g checkout -q feature
}

test_an_up_to_date_push_starts_nothing() {
    hook_run origin "$STUB" ""
    assert_full_run "$HOOK_OUT" "no ref lines on stdin" "no refs, and the remote lacks HEAD"
    g update-ref refs/remotes/other/feature "$C4"
    hook_run origin "$STUB" ""
    g update-ref -d refs/remotes/other/feature
    assert_full_run "$HOOK_OUT" "no ref lines on stdin" "no refs, and only another remote has HEAD"
    g update-ref refs/remotes/origin/feature "$C4"
    hook_run origin "$STUB" ""
    assert_equals "0" "$HOOK_RC" "an up-to-date push passes"
    assert_contains "$HOOK_OUT" "nothing to push, origin already has HEAD" "it says why nothing ran"
    assert_not_contains "$HOOK_OUT" "ARGS:" "and the runner is not invoked"
    hook_run origin "$STUB" "" LIBRARIAN_PREPUSH_FULL=1
    g update-ref -d refs/remotes/origin/feature
    assert_full_run "$HOOK_OUT" "LIBRARIAN_PREPUSH_FULL=1" "the full override still wins"
}

# ff_commit <name> — commit tests/<name>.sh on the scratch branch `ff`; prints its SHA.
ff_commit() {
    echo "$1" >"$R/tests/$1.sh"
    g add -A && g commit -qm "c-$1"
    g rev-parse HEAD
}

test_a_follow_up_push_adds_to_the_record() {
    local c5 c6 c7
    push_hook rec "$STUB" "$NEW_REF"
    g checkout -q -b ff "$C4"
    c5="$(ff_commit z)"
    hook_run rec "$STUB" "refs/heads/ff $c5 refs/heads/feature $C4
"
    assert_equals "prepush-record v1
sha=$c5
scope=narrowed
paths:
plugins/x.sh
tests/y.sh
tests/z.sh" "$(record)" "a fast-forward over the recorded tip covers both pushes' paths (#1614)"

    # c6 goes out unrecorded, so c7 is pushed over a tip the record is not for.
    c6="$(ff_commit z6)"
    hook_run rec "$STUB" "refs/heads/ff $c6 refs/heads/feature $c5
" LIBRARIAN_PREPUSH_RECORD=0
    assert_contains "$(record)" "sha=$c5" "control: the push in between left no record"
    c7="$(ff_commit z7)"
    hook_run rec "$STUB" "refs/heads/ff $c7 refs/heads/feature $c6
"
    g checkout -q feature
    assert_equals "0" "$HOOK_RC" "the push passes"
    assert_equals "prepush-record v1
sha=$c7
scope=narrowed
paths:
tests/z7.sh" "$(record)" "after an unrecorded push, only this push's own paths are covered"
}

test_a_rewritten_push_drops_the_old_record() {
    local alt
    push_hook rec "$STUB" "$NEW_REF" LIBRARIAN_PREPUSH_FULL=1
    g checkout -q -b rewritten "$C4~1"
    echo w >"$R/plugins/w.sh"
    g add -A && g commit -qm c-alt
    alt="$(g rev-parse HEAD)"
    hook_run rec "$STUB" "refs/heads/rewritten $alt refs/heads/feature $C4
"
    g checkout -q feature
    assert_contains "$(record)" "sha=$alt" "the record moves to the rewritten tip"
    assert_contains "$(record)" "scope=narrowed" "the old tip's full pass is not carried"
    assert_contains "$(record)" "plugins/w.sh" "it lists the new range"
    assert_not_contains "$(record)" "tests/y.sh" "and not a path only the discarded commit changed"
}

test_only_branches_are_recorded() {
    push_hook rec "$STUB" "refs/tags/v1 $C4 refs/tags/v1 $ZERO40
"
    assert_equals "0" "$HOOK_RC" "a tag push passes"
    assert_equals "" "$(env "${GIT_SCRUB[@]/#/-u}" git -C "$BARE" for-each-ref refs/prepush)" "and records nothing"
}

test_two_new_branches_keep_both_records() {
    local b
    push_hook rec "$STUB" "refs/heads/feature $C4 refs/heads/feature $ZERO40
refs/heads/feature $C4 refs/heads/second $ZERO40
"
    assert_equals "0" "$HOOK_RC" "the hook passes"
    for b in feature second; do
        assert_contains "$(env "${GIT_SCRUB[@]/#/-u}" git -C "$BARE" for-each-ref refs/prepush)" "refs/prepush/$b" \
            "one push of two new branches keeps the record of $b"
    done
    env "${GIT_SCRUB[@]/#/-u}" git -C "$BARE" update-ref -d refs/prepush/second
}

test_a_forced_smoke_run_is_not_recorded() {
    push_hook rec "$STUB" "$NEW_REF" LIBRARIAN_TEST_TIER=smoke
    assert_equals "0" "$HOOK_RC" "a forced smoke tier does not fail the push"
    assert_equals "" "$(record)" "but the pass is not recorded"
    assert_contains "$HOOK_OUT" "LIBRARIAN_TEST_TIER=smoke" "and the hook says why"
    push_hook rec "$STUB" "$NEW_REF" LIBRARIAN_TEST_TIER=smoke LIBRARIAN_PREPUSH_FULL=1
    assert_contains "$(record)" "scope=full" "LIBRARIAN_PREPUSH_FULL=1 overrides the tier, so that run counts"
}

# skip_stub <label...> — a green runner that reports those stages as skipped.
skip_stub() {
    command printf '#!/usr/bin/env bash\n' >"$SANDBOX/skip-stub.sh"
    command printf 'printf "%%s\\n" "%s" >>"$LIBRARIAN_SKIP_LOG"\n' "$@" >>"$SANDBOX/skip-stub.sh"
}

test_a_run_with_a_skipped_gate_is_not_recorded() {
    skip_stub "agnix error-free" "Shell lint (shellcheck)"
    push_hook rec "$SANDBOX/skip-stub.sh" "$NEW_REF"
    assert_equals "0" "$HOOK_RC" "a skipped gate does not fail the push"
    assert_equals "" "$(record)" "but the pass is not recorded"
    assert_contains "$HOOK_OUT" "did not run here: Shell lint (shellcheck)" "and the gate is named"
    push_hook rec "$SANDBOX/skip-stub.sh" "$NEW_REF" LIBRARIAN_PREPUSH_FULL=1
    assert_equals "" "$(record)" "a full run with a skip is not recorded either"
    skip_stub "agnix error-free" "gitleaks config allowlist"
    push_hook rec "$SANDBOX/skip-stub.sh" "$NEW_REF"
    assert_contains "$(record)" "sha=$C4" "skips listed in SKIPS_OK still record"
    command printf '#!/usr/bin/env bash\nrm -f "$LIBRARIAN_SKIP_LOG"\n' >"$SANDBOX/skip-stub.sh"
    push_hook rec "$SANDBOX/skip-stub.sh" "$NEW_REF"
    assert_equals "" "$(record)" "a lost skip log is not read as no skips"
}

test_an_unreadable_skip_list_is_not_recorded() {
    # Only record_pass's skip filter runs awk with SKIPS_OK in its environment.
    command mkdir -p "$SANDBOX/badawk"
    command printf '#!/usr/bin/env bash\n[ -z "${SKIPS_OK:-}" ] || exit 2\nexec "%s" "$@"\n' "$(command -v awk)" >"$SANDBOX/badawk/awk"
    command chmod +x "$SANDBOX/badawk/awk"
    skip_stub "Shell lint (shellcheck)"
    push_hook rec "$SANDBOX/skip-stub.sh" "$NEW_REF" PATH="$SANDBOX/badawk:$PATH"
    assert_equals "0" "$HOOK_RC" "a failed skip filter does not fail the push"
    assert_equals "" "$(record)" "but the pass is not recorded"
    assert_contains "$HOOK_OUT" "cannot read which gates were skipped" "and the hook says why"
}

test_skips_ok_names_real_stages() {
    local list label n=0
    list="$(command awk '/^SKIPS_OK="/ { inb = 1; sub(/^SKIPS_OK="/, "") } inb { e = sub(/"$/, ""); print; if (e) exit }' "$WRAPPER")"
    while IFS= read -r label; do
        n=$((n + 1))
        assert_contains "$(command cat "$REPO_ROOT"/tests/shards/*.sh)" "run_stage \"$label\"" "SKIPS_OK label is a stage: $label"
    done <<<"$list"
    assert_equals "3" "$n" "the list was read"
}

test_red_run_is_not_recorded() {
    local failing="$SANDBOX/red-stub.sh"
    command printf '#!/usr/bin/env bash\nexit 1\n' >"$failing"
    push_hook rec "$failing" "$NEW_REF"
    assert_equals "1" "$HOOK_RC" "a red run still fails the hook"
    assert_equals "" "$(record)" "and leaves no record"
    push_hook rec "$failing" "$NEW_REF" LIBRARIAN_PREPUSH_FULL=1
    assert_equals "1" "$HOOK_RC" "so does a red full run"
    assert_equals "" "$(record)" "and leaves no record either"
}

test_untested_tree_is_not_recorded() {
    local dirtying="$SANDBOX/dirty-stub.sh"
    echo junk >"$R/untracked"
    push_hook rec "$STUB" "$NEW_REF"
    command rm -f "$R/untracked"
    assert_equals "0" "$HOOK_RC" "a dirty tree does not fail the push"
    assert_equals "" "$(record)" "a tree dirty before the run is not what is pushed: no record"
    assert_contains "$HOOK_OUT" "pass not recorded for CI" "and the hook says so"

    command printf '#!/usr/bin/env bash\necho junk >"%s"\n' "$R/untracked" >"$dirtying"
    push_hook rec "$dirtying" "$NEW_REF"
    command rm -f "$R/untracked"
    assert_equals "" "$(record)" "a tree dirtied DURING the run: no record"

    g config status.showUntrackedFiles no
    push_hook rec "$dirtying" "$NEW_REF"
    g config --unset status.showUntrackedFiles
    command rm -f "$R/untracked"
    assert_equals "" "$(record)" "also when the user's git config hides untracked files"

    # HEAD moves to another clean commit while the suite runs.
    command printf '#!/usr/bin/env bash\ngit -C "%s" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m moved\n' "$R" >"$dirtying"
    push_hook rec "$dirtying" "$NEW_REF"
    assert_not_contains "$(g rev-parse HEAD)" "$C4" "control: HEAD moved during the run"
    g reset -q --hard "$C4"
    assert_equals "" "$(record)" "HEAD moved during the run: no record"
    assert_contains "$HOOK_OUT" "pass not recorded for CI" "and the hook says so"

    push_hook rec "$STUB" "refs/heads/feature $C3 refs/heads/feature $ZERO40
"
    assert_equals "" "$(record)" "pushing a commit other than HEAD: no record, the suite ran on HEAD"
}

# hold_slot — a slot directory ($SLOTS) whose one slot is held by a live process
# that looks like the hook.
hold_slot() {
    SLOTS="$SANDBOX/slots"
    command rm -rf "$SLOTS"
    command mkdir -p "$SLOTS"
    if [ -z "$HOLDER" ]; then
        "$REAL_BASH" -c 'exec -a prepush-quality-gates.sh sleep 300' >/dev/null 2>&1 &
        HOLDER=$!
    fi
    command ln -s "$HOLDER" "$SLOTS/slot.0"
}

test_a_narrowed_push_waits_for_a_slot() {
    local out
    hold_slot
    out="$(wrap "refs/heads/feature $C4 refs/heads/feature $C3
" LIBRARIAN_PREPUSH_SLOTS=1 LIBRARIAN_PREPUSH_SLOT_DIR="$SLOTS" LIBRARIAN_PREPUSH_SLOT_WAIT=0)"
    assert_contains "$out" "no pre-push slot after" "a narrowed run asks for a slot too"
    assert_contains "$out" "ARGS: --parallel --changed-files" "and is still narrowed"
}

test_a_tree_changed_during_the_wait_is_not_recorded() {
    # The first poll's sleep dirties the tree and frees the slot. The suite then
    # cleans up, so the tree is clean at the start and at the end.
    local stubs="$SANDBOX/wait-stubs"
    hold_slot
    command mkdir -p "$stubs"
    command printf '#!/usr/bin/env sh\necho junk >"%s"\nrm -f "%s"\n' "$R/untracked" "$SLOTS/slot.0" >"$stubs/sleep"
    command printf '#!/usr/bin/env sh\n[ -e "%s" ] && echo "SUITE SAW JUNK"\nrm -f "%s"\n' "$R/untracked" "$R/untracked" >"$stubs/suite"
    command chmod +x "$stubs/sleep" "$stubs/suite"
    push_hook rec "$stubs/suite" "$NEW_REF" PATH="$stubs:$PATH" LIBRARIAN_PREPUSH_SLOTS=1 \
        LIBRARIAN_PREPUSH_SLOT_DIR="$SLOTS" LIBRARIAN_PREPUSH_SLOT_WAIT=30
    assert_equals "0" "$HOOK_RC" "the push passes"
    assert_contains "$HOOK_OUT" "SUITE SAW JUNK" "control: the suite ran on a changed tree"
    assert_equals "" "$(record)" "no record"
    assert_contains "$HOOK_OUT" "pass not recorded for CI" "and the hook says so"
}

test_record_failure_never_fails_the_push() {
    g remote add dead "$SANDBOX/no-such.git"
    push_hook dead "$STUB" "$NEW_REF"
    assert_equals "0" "$HOOK_RC" "an unreachable remote does not fail a green push"
    assert_contains "$HOOK_OUT" "not recorded" "but it is said"
    push_hook "" "$STUB" "$NEW_REF"
    assert_equals "0" "$HOOK_RC" "no remote argument: nothing recorded, push passes"
    push_hook rec "$STUB" "$NEW_REF" LIBRARIAN_PREPUSH_RECORD=0
    assert_equals "" "$(record)" "LIBRARIAN_PREPUSH_RECORD=0 records nothing"
}

# --- Through lefthook itself ---------------------------------------------------

# hook_filters <lefthook.yml> — every key that filters paths on the pre-push hook
# or on its quality-gates entry, plus NO-ENTRY when that entry is not a script.
hook_filters() {
    command awk '
        /^[^ #]/ { inp = ($0 == "pre-push:"); ins = inq = 0 }
        inp && /^  [^ #]/ { ins = ($0 == "  scripts:"); inq = 0 }
        inp && /^    [^ #]/ { inq = (ins && $0 == "    quality-gates.sh:"); if (inq) found = 1 }
        inp && /^  (glob|exclude|files|exclude_tags|only|skip):/ { print $1 }
        inq && /^      (glob|exclude|files|file_types|root|only):/ { print $1 }
        END { if (!found) print "NO-ENTRY" }' "$1"
}

test_lefthook_does_not_filter_paths() {
    local hook="$REPO_ROOT/lefthook.yml" fx="$SANDBOX/lefthook-fx.yml" k
    assert_equals "" "$(hook_filters "$hook")" "quality-gates is a script and lefthook filters none of its paths"
    for k in glob exclude files file_types root only; do
        K="      $k: x" command awk '{ print } $0 == "    quality-gates.sh:" { print ENVIRON["K"] }' "$hook" >"$fx"
        assert_equals "$k:" "$(hook_filters "$fx")" "a $k filter on the script is reported"
    done
    for k in glob exclude files exclude_tags only skip; do
        K="  $k: x" command awk '{ print } $0 == "pre-push:" { print ENVIRON["K"] }' "$hook" >"$fx"
        assert_equals "$k:" "$(hook_filters "$fx")" "a hook-level $k filter is reported"
    done
    command sed 's/^  scripts:/  commands:/' "$hook" >"$fx"
    assert_equals "NO-ENTRY" "$(hook_filters "$fx")" "a command, which lefthook skips on a deletion, is reported"
}

# hook_entry <lefthook.yml> — the pre-push quality-gates.sh entry's own lines,
# without comments and blank lines.
hook_entry() {
    command awk '
        /^[[:space:]]*(#|$)/ { next }
        /^[^ ]/ { inp = ($0 == "pre-push:"); ins = inq = 0; next }
        inp && /^  [^ ]/ { ins = ($0 == "  scripts:"); inq = 0; next }
        inp && /^    [^ ]/ { inq = (ins && $0 == "    quality-gates.sh:"); next }
        inq { print }' "$1"
}

test_lefthook_entry_is_exact() {
    # The whole entry, so nothing in it can change unseen (#1709). Without
    # use_stdin the wrapper gets no refs. Any skip but the node one can stop the
    # suite from starting. A key added on purpose is added here too.
    local hook="$REPO_ROOT/lefthook.yml" fx="$SANDBOX/lefthook-fx.yml" want no_stdin
    local stdin='      use_stdin: true' node='        - run: "! command -v node >/dev/null 2>&1"'
    want="      runner: bash
$stdin
      skip:
$node"
    no_stdin="      runner: bash
      skip:
$node"
    assert_equals "$want" "$(hook_entry "$hook")" "quality-gates.sh reads stdin and skips only without node"

    # fx_entry <awk program> — the entry after that edit. Each edit must land.
    fx_entry() {
        STDIN="$stdin" NODE="$node" command awk "$1" "$hook" >"$fx"
        command cmp -s "$hook" "$fx" && echo "EDIT-DID-NOT-LAND"
        hook_entry "$fx"
    }
    assert_equals "$no_stdin" "$(fx_entry '$0 == ENVIRON["STDIN"] { sub(/use_stdin/, "# use_stdin") } { print }')" \
        "a commented-out use_stdin is noticed"
    assert_equals "$no_stdin" "$(fx_entry '$0 == ENVIRON["STDIN"] { next } { print } /^    (typos|validate-manifests):$/ { print ENVIRON["STDIN"] }')" \
        "a use_stdin on another entry does not count"
    assert_equals "$want
        - ref: main" "$(fx_entry '{ print } $0 == ENVIRON["NODE"] { print "        - ref: main" }')" \
        "an extra skip condition is noticed"
    assert_equals "      runner: bash
$stdin
      skip: true" "$(fx_entry '$0 == ENVIRON["NODE"] { next } /^    quality-gates.sh:$/ { q = 1 } q && $0 == "      skip:" { $0 = $0 " true"; q = 0 } { print }')" \
        "skip: true is noticed"
}

# hook_script <lefthook.yml> — where lefthook looks for the quality-gates script.
hook_script() {
    command awk '/^source_dir: / { print $2 "/pre-push/quality-gates.sh" }' "$1"
}

test_lefthook_finds_the_script() {
    local hook="$REPO_ROOT/lefthook.yml" fx="$SANDBOX/lefthook-fx.yml"
    assert_equals "bin/lefthook/pre-push/quality-gates.sh" "$(hook_script "$hook")" "source_dir leads to the script"
    assert_true "[ -x '$REPO_ROOT/$(hook_script "$hook")' ]" "and it is there, executable"
    command awk '!/^source_dir:/' "$hook" >"$fx"
    assert_equals "" "$(hook_script "$fx")" "a removed source_dir is noticed"
}

test_script_passes_everything_through() {
    # The script lefthook runs, without lefthook, so CI checks it too.
    local d="$SANDBOX/shim" remote rc
    command mkdir -p "$d/bin"
    command printf '#!/usr/bin/env bash\nprintf "%%s|%%s" "$1" "$(cat)" >"%s/got"\nexit 3\n' "$d" >"$d/bin/prepush-quality-gates.sh"
    for remote in origin 'https://h/r?a=1&b=$HOME' 'x;true' "it's a"; do
        command rm -f "$d/got"
        rc=0
        (cd "$d" && command printf 'refs' | "$REAL_BASH" "$REPO_ROOT/bin/lefthook/pre-push/quality-gates.sh" "$remote" url) >/dev/null 2>&1 || rc=$?
        assert_equals "$remote|refs" "$(command cat "$d/got" 2>/dev/null)" "the wrapper gets the remote literally, and the refs on stdin: $remote"
        assert_equals "3" "$rc" "and a red gate stays red: $remote"
    done
}

# require_tool <tool> — true when it is on PATH. Otherwise the test skips, or
# fails under LIBRARIAN_LEFTHOOK_REQUIRED=1: CI installs these tools, so a missing
# one there means the test silently stopped running (#1708).
require_tool() {
    command -v "$1" >/dev/null 2>&1 && return 0
    if [ "${LIBRARIAN_LEFTHOOK_REQUIRED:-}" = 1 ]; then
        _fail "$1 is not installed, and LIBRARIAN_LEFTHOOK_REQUIRED=1 needs it"
    else
        skip_test "$1 not installed"
    fi
    return 1
}

test_a_missing_tool_fails_where_required() {
    # In a subshell, so the fixture's verdict is not this test's.
    verdict() { (LIBRARIAN_LEFTHOOK_REQUIRED="$1" && { require_tool "$2" >/dev/null || :; } && echo "$TEST_STATUS"); }
    local start="$TEST_STATUS"
    assert_equals "failed" "$(verdict 1 no-such-tool-1708)" "a missing tool fails the test where it is required"
    assert_equals "skipped" "$(verdict "" no-such-tool-1708)" "and skips it elsewhere"
    assert_equals "$start" "$(verdict 1 bash)" "control: a present tool does neither"
}

test_real_lefthook_push() {
    # This repo's lefthook.yml and script, real pushes, a stub wrapper that
    # exits with the status in $SANDBOX/rc. The other pre-push commands are excluded:
    # they fail in this fixture, and would block the push whatever the stub returned.
    require_tool lefthook || return 0
    # lefthook.yml skips the script without node.
    require_tool node || return 0
    local L="$SANDBOX/lh" url="$SANDBOX/r;true&x=\$HOME'.git" out rc
    l() { env "${GIT_SCRUB[@]/#/-u}" -uLEFTHOOK \
        LEFTHOOK_EXCLUDE=validate-manifests,typos,dprint-check,taplo-check git -C "$L" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
    env "${GIT_SCRUB[@]/#/-u}" git init -q --bare "$url"
    env "${GIT_SCRUB[@]/#/-u}" git init -q "$L"
    l checkout -q -B main
    command mkdir -p "$L/bin" "$L/docs"
    command cp "$REPO_ROOT/lefthook.yml" "$L/"
    command cp -R "$REPO_ROOT/bin/lefthook" "$L/bin/"
    command printf '#!/usr/bin/env bash\nprintf "%%s|%%s" "$1" "$(cat)" >"%s/got"\nexit "$(cat "%s/rc")"\n' "$SANDBOX" "$SANDBOX" >"$L/bin/prepush-quality-gates.sh"
    echo a >"$L/bin/a.sh"
    l add -A && l commit -qm one
    l remote add origin "$url"
    l push -q -u origin main
    l rm -q bin/a.sh && l commit -qm "delete only"
    # Installed last: the commit hooks would judge the fixture's commits.
    (cd "$L" && env "${GIT_SCRUB[@]/#/-u}" lefthook install) >/dev/null 2>&1

    command rm -f "$SANDBOX/got"
    echo 3 >"$SANDBOX/rc"
    rc=0
    out="$(l push origin main 2>&1)" || rc=$?
    assert_file_exists "$SANDBOX/got" "a push that only deletes a file starts the hook"
    assert_equals "origin|refs/heads/main $(l rev-parse main) refs/heads/main $(l rev-parse main~1)" \
        "$(command cat "$SANDBOX/got" 2>/dev/null)" "it gets the remote's name, and the refs on stdin"
    assert_equals "1" "$rc" "and a red gate blocks the push: $out"

    command rm -f "$SANDBOX/got"
    rc=0
    l push "$url" main >/dev/null 2>&1 || rc=$?
    assert_contains "$(command cat "$SANDBOX/got" 2>/dev/null)" "$url|refs/heads/main" "a URL with shell characters arrives literally"
    assert_equals "1" "$rc" "and a red gate stays red"

    echo 0 >"$SANDBOX/rc"
    rc=0
    out="$(l push origin main 2>&1)" || rc=$?
    assert_equals "0" "$rc" "control: the same push passes when the gate is green: $out"

    command rm -f "$SANDBOX/got"
    l push -q origin main >/dev/null 2>&1 || :
    assert_equals "origin|" "$(command cat "$SANDBOX/got" 2>/dev/null)" "an up-to-date push runs the hook with no refs"
}

test_lefthook_shows_the_wait() {
    # Without follow, lefthook prints nothing until the hook ends, so a push that
    # waits for a slot (#1604) looks hung.
    local block
    block="$(command awk '/^[^ #]/ { inp = ($0 == "pre-push:") } inp' "$REPO_ROOT/lefthook.yml")"
    assert_contains "$block" "quality-gates.sh:" "the pre-push block was found"
    assert_contains "$block" "
  follow: true
" "pre-push output is shown as it is printed"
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
run_test test_deleted_file_is_listed "deleted file: its path is listed"
run_test test_empty_range_starts_nothing "empty range: nothing runs (#1702)"
run_test test_paths_that_start_the_suite "start: plugins/, tests/ and every full-suite path, changed or deleted (#1692, #1702)"
run_test test_paths_that_do_not_start_the_suite "start: docs/ and root config files do not"
run_test test_a_new_full_suite_path_starts_the_suite "start: a new narrow.sh arm starts the suite with no second edit"
run_test test_an_undecidable_selection_runs_full "start: an undecidable selection runs the full suite"
run_test test_a_full_disk_runs_full "start: a change list that cannot be written runs the full suite"
run_test test_rewound_branch_runs_full "rewound branch: an empty rewritten range runs the full suite"
run_test test_rebased_force_push_diffs_from_merge_base "rebased force-push: the list is merge-base..local, not old-tip..local (#1318)"
run_test test_rebase_past_a_stale_origin_main_only_widens "rebase past a stale origin/main: the list only widens"
run_test test_rewritten_push_replaces_not_unions "rewritten push: the merge-base replaces the old tip, never unions with it"
run_test test_non_ancestor_without_base_runs_full "non-ancestor remote sha with no resolvable base: full suite"
run_test test_non_ancestor_honours_base_ref "non-ancestor remote sha: PREPUSH_BASE_REF overrides the merge-base ref"
run_test test_green_run_is_recorded "record: a green run records its SHA, scope and paths (#1606)"
run_test test_a_skipped_suite_is_not_recorded "record: a push that starts nothing records nothing"
run_test test_an_up_to_date_push_starts_nothing "up-to-date push: nothing runs, unless the remote lacks HEAD"
run_test test_a_follow_up_push_adds_to_the_record "record: a follow-up push adds to the record; an unrecorded one ends the chain"
run_test test_a_rewritten_push_drops_the_old_record "record: a rewritten push drops the old record"
run_test test_only_branches_are_recorded "record: a tag push records nothing"
run_test test_a_run_with_a_skipped_gate_is_not_recorded "record: none when a gate skipped"
run_test test_an_unreadable_skip_list_is_not_recorded "record: a failed skip filter is not read as no skips"
run_test test_two_new_branches_keep_both_records "record: two new branches in one push both keep theirs"
run_test test_a_forced_smoke_run_is_not_recorded "record: a forced smoke tier leaves none"
run_test test_skips_ok_names_real_stages "record: every SKIPS_OK label is a real stage"
run_test test_red_run_is_not_recorded "record: a red run leaves none"
run_test test_untested_tree_is_not_recorded "record: none when the suite did not run on the pushed commit"
run_test test_a_narrowed_push_waits_for_a_slot "slots: a narrowed push waits for one too (#1604)"
run_test test_a_tree_changed_during_the_wait_is_not_recorded "record: none when the tree changed while waiting for a slot"
run_test test_record_failure_never_fails_the_push "record: a failed or disabled record never fails the push"
run_test test_lefthook_does_not_filter_paths "lefthook: no path filter on the hook, and it is a script"
run_test test_lefthook_entry_is_exact "lefthook: the entry reads stdin, and only a missing node skips it (#1709)"
run_test test_lefthook_finds_the_script "lefthook: source_dir leads to the script"
run_test test_script_passes_everything_through "lefthook: the script passes the remote, the refs and the exit code through"
run_test test_a_missing_tool_fails_where_required "lefthook: a missing lefthook or node fails where CI requires it (#1708)"
run_test test_real_lefthook_push "lefthook: a deletion-only push runs the hook; any remote arrives literally; red stays red (#1702)"
run_test test_lefthook_shows_the_wait "slots: lefthook shows the waiting line at once"
run_test test_wrapper_is_executable "the wrapper is executable"

generate_report
