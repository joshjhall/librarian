# shellcheck shell=bash
# pre-push wrapper: which pushes start the suite (#1692, #1702), and how the
# runner is called when they do.
#
# Sourced, not executed: dispatched by tests/validate-prepush-quality-gates.sh,
# which sources tests/lib/prepush-quality-gates-sandbox.sh first.

test_pure_delete_runs_nothing() {
    local out
    out="$(wrap "(delete) $ZERO40 refs/heads/gone $C3
")"
    assert_contains "$out" "skipped — this push only deletes refs (#1054)" "the delete short-circuit is kept"
    assert_not_contains "$out" "ARGS:" "the runner is not invoked for a pure delete"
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

test_empty_range_starts_nothing() {
    # A tag on a commit the remote has, or a branch cut from main and not changed.
    local out
    out="$(wrap "refs/tags/v1 $C2 refs/tags/v1 $ZERO40
")"
    assert_contains "$out" "skipped — no changed path starts the suite" "a known, empty range is skipped, and said"
    assert_not_contains "$out" "ARGS:" "the runner is not invoked"
}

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
