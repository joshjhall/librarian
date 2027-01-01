# shellcheck shell=bash
# pre-push wrapper: the pass record for CI (#1606), and the slot cases (#1604).
# A real bare remote. validate-prepush-record.sh owns the record's own format.
#
# Sourced, not executed: dispatched by tests/validate-prepush-quality-gates.sh,
# which sources tests/lib/prepush-quality-gates-sandbox.sh first.

BARE="$SANDBOX/remote.git"
env "${GIT_SCRUB[@]/#/-u}" git init -q --bare "$BARE"
g remote add rec "$BARE"

# push_hook <args as hook_run> — hook_run (the sandbox) from a fresh record namespace.
push_hook() {
    env "${GIT_SCRUB[@]/#/-u}" git -C "${BARE:?}" update-ref -d refs/prepush/feature
    hook_run "$@"
}
record() { env "${GIT_SCRUB[@]/#/-u}" git -C "${BARE:?}" log -1 --format=%B refs/prepush/feature 2>/dev/null || :; }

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
    : "${BARE:?}" # inside $(…) it would only empty the output, which is what the next line expects
    assert_equals "" "$(env "${GIT_SCRUB[@]/#/-u}" git -C "${BARE:?}" for-each-ref refs/prepush)" "and records nothing"
}

test_two_new_branches_keep_both_records() {
    local b
    push_hook rec "$STUB" "refs/heads/feature $C4 refs/heads/feature $ZERO40
refs/heads/feature $C4 refs/heads/second $ZERO40
"
    assert_equals "0" "$HOOK_RC" "the hook passes"
    for b in feature second; do
        assert_contains "$(env "${GIT_SCRUB[@]/#/-u}" git -C "${BARE:?}" for-each-ref refs/prepush)" "refs/prepush/$b" \
            "one push of two new branches keeps the record of $b"
    done
    env "${GIT_SCRUB[@]/#/-u}" git -C "${BARE:?}" update-ref -d refs/prepush/second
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
