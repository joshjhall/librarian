#!/usr/bin/env bash
# bin/prepush-record.sh — the pre-push pass record (#1606).
#
# ci-select.sh skips a PR's narrowed test legs when `covers` exits 0, so that
# exit is what these cases attack: a record for another SHA, for fewer paths,
# malformed, missing, or on an unreachable remote must all be 1. `write` is
# checked for the three costs of using a ref: it must not run the pre-push hook
# again, must delete records of gone branches (and only those), and must not
# touch anything under refs/heads/.
#
# git against a bare repo in a sandbox; no network. bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
RECORD="$REPO_ROOT/bin/prepush-record.sh"
REAL_BASH="$(command -v bash)"

GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "pre-push pass record (#1606)"

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/prepush-record-test.XXXXXX")"
trap 'command rm -rf "$SANDBOX"' EXIT

R="$SANDBOX/repo"
BARE="$SANDBOX/remote.git"
gg() { env "${GIT_SCRUB[@]/#/-u}" git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
g() { gg -C "${R:?}" "$@"; }

gg init -q --bare "$BARE"
gg init -q "$R"
g checkout -q -B main
echo a >"$R/a"
g add -A && g commit -qm c1
SHA1="$(g rev-parse HEAD)"
command mkdir -p "$R/tests"
echo c >"$R/tests/c.sh"
g add -A && g commit -qm c2
SHA2="$(g rev-parse HEAD)"
echo d >"$R/tests/d.sh"
g add -A && g commit -qm c3
SHA3="$(g rev-parse HEAD)"
# A sibling of SHA2: descends from SHA1 only.
SIDE="$(g commit-tree -p "$SHA1" -m side "$SHA1^{tree}")"
# On top of SHA2, with its change to tests/c.sh undone.
UNDO="$(g commit-tree -p "$SHA2" -m undo "$SHA1^{tree}")"
# On top of SHA2, with tests/c.sh renamed and its content unchanged.
g checkout -q --detach "$SHA2"
g mv tests/c.sh tests/e.sh && g commit -qm rename
RENAMED="$(g rev-parse HEAD)"
g checkout -q main
g remote add origin "$BARE"
g push -q origin main "main:refs/heads/feature/x"
# A clone that never saw the records, standing in for the CI checkout.
CI="$SANDBOX/ci"
gg clone -q "$BARE" "$CI"

# rec <root> <args...> — run the script; prints its output, then `rc=<exit>`.
rec() {
    local root="$1" rc=0 o
    shift
    o="$(env "${GIT_SCRUB[@]/#/-u}" "$REAL_BASH" "$RECORD" "$@" --root "$root" 2>&1)" || rc=$?
    command printf '%s\nrc=%s\n' "$o" "$rc"
}
paths() { # paths <file> <path...>
    local f="$SANDBOX/$1"
    shift
    command printf '%s\n' "$@" >"$f"
    command printf '%s' "$f"
}
write() { # write <branch> <sha> <scope> <paths file> [extra...]
    local b="$1" s="$2" sc="$3" p="$4"
    shift 4
    rec "$R" write --remote origin --branch "$b" --sha "$s" --scope "$sc" --paths "$p" "$@"
}
covers() { # covers <branch> <sha> <paths file>
    rec "$CI" covers --remote origin --branch "$1" --sha "$2" --paths "$3"
}
# seed <write args> — the same, as the only record on that branch.
seed() {
    g push -q origin ":refs/prepush/$1" 2>/dev/null || :
    write "$@" >/dev/null
}
remote_refs() { gg -C "${BARE:?}" for-each-ref --format='%(refname)' "$@"; }

AB="$(paths ab plugins/a.sh "plugins/b c.sh")"
A="$(paths a plugins/a.sh)"
C="$(paths c tests/c.sh)"
ABC="$(paths abc plugins/a.sh "plugins/b c.sh" tests/c.sh)"
D="$(paths d tests/d.sh)"
CD="$(paths cd tests/c.sh tests/d.sh)"
EMPTY="$SANDBOX/empty"
: >"$EMPTY"

test_round_trip() {
    local out
    out="$(write feature/x "$SHA1" narrowed "$AB")"
    assert_contains "$out" "rc=0" "write succeeds"
    out="$(covers feature/x "$SHA1" "$AB")"
    assert_contains "$out" "rc=0" "a fresh clone reads the record and it covers the same paths"
    assert_contains "$out" "pre-push passed on $SHA1, coverage: narrowed" "naming the scope and SHA"
    assert_contains "$(covers feature/x "$SHA1" "$A")" "rc=0" "a subset of the recorded paths is covered"
}

test_doubt_is_not_covered() {
    local out
    write feature/x "$SHA1" narrowed "$AB" >/dev/null
    out="$(covers feature/x "$SHA2" "$AB")"
    assert_contains "$out" "rc=1" "a record for another SHA does not cover"
    assert_contains "$out" "the record is for $SHA1" "and says which SHA it is for"
    out="$(covers feature/x "$SHA1" "$ABC")"
    assert_contains "$out" "rc=1" "one unrecorded path is not covered"
    assert_contains "$out" "does not cover 1 path(s), first: tests/c.sh" "and is named"
    out="$(covers feature/none "$SHA1" "$AB")"
    assert_contains "$out" "rc=1" "no record does not cover"
    assert_contains "$out" "no record" "and says so"
    assert_contains "$(covers feature/x "$SHA1" "$EMPTY")" "rc=1" "an empty path list proves nothing"
    out="$(rec "$CI" covers --remote "$SANDBOX/gone.git" --branch feature/x --sha "$SHA1" --paths "$AB")"
    assert_contains "$out" "rc=1" "an unreachable remote does not cover"
    assert_contains "$out" "cannot list" "and says why"
}

test_a_cut_short_path_list_is_not_covered() {
    # A sort that dies after one line shortens both lists to the same path.
    local out
    write feature/x "$SHA1" narrowed "$A" >/dev/null
    command mkdir -p "$SANDBOX/badsort"
    command printf '#!/usr/bin/env bash\n"%s" "$@" | "%s" -n 1p\nexit 2\n' "$(command -v sort)" "$(command -v sed)" >"$SANDBOX/badsort/sort"
    command chmod +x "$SANDBOX/badsort/sort"
    assert_contains "$(covers feature/x "$SHA1" "$ABC")" "rc=1" "control: the record does not cover the whole list"
    out="$(PATH="$SANDBOX/badsort:$PATH" covers feature/x "$SHA1" "$ABC")"
    assert_contains "$out" "rc=1" "a list cut short is not covered"
    assert_contains "$out" "cannot build the path list" "and the reason says so"
    out="$(PATH="$SANDBOX/badsort:$PATH" write feature/x "$SHA2" narrowed "$ABC")"
    assert_contains "$out" "rc=1" "nor is it recorded"
}

test_an_unreadable_recorded_list_is_not_covered() {
    # `covers` sorts its own list first and the recorded one second.
    local out
    write feature/x "$SHA1" narrowed "$AB" >/dev/null
    command mkdir -p "$SANDBOX/sort2"
    command printf '#!/usr/bin/env bash\n[ ! -e "%s" ] || exit 2\n: >"%s"\nexec "%s" "$@"\n' \
        "$SANDBOX/sort2/used" "$SANDBOX/sort2/used" "$(command -v sort)" >"$SANDBOX/sort2/sort"
    command chmod +x "$SANDBOX/sort2/sort"
    out="$(PATH="$SANDBOX/sort2:$PATH" covers feature/x "$SHA1" "$AB")"
    assert_contains "$out" "rc=1" "a recorded list that cannot be read does not cover"
    assert_contains "$out" "cannot read the recorded paths" "and the reason says so"
}

# streams <cmd> <env assignment> — run <cmd> with one setup step broken, and
# leave its stdout, stderr and exit status in $SANDBOX/so, se and rc.
streams() {
    local extra="" rc=0
    [ "$1" = covers ] || extra=1
    env "${GIT_SCRUB[@]/#/-u}" "$2" "$REAL_BASH" "$RECORD" "$1" --remote origin --branch feature/x \
        --sha "$SHA1" --paths "$A" --root "$R" ${extra:+--scope full} >"$SANDBOX/so" 2>"$SANDBOX/se" || rc=$?
    command printf '%s' "$rc" >"$SANDBOX/rc"
}

test_a_setup_failure_reports_on_the_documented_stream() {
    local env why
    command mkdir -p "$SANDBOX/nosort"
    command printf '#!/usr/bin/env bash\nexit 2\n' >"$SANDBOX/nosort/sort"
    command chmod +x "$SANDBOX/nosort/sort"
    for env in "TMPDIR=$SANDBOX/absent" "PATH=$SANDBOX/nosort:$PATH"; do
        case "$env" in
            TMPDIR=*) why="cannot create a temp directory" ;;
            *) why="cannot build the path list" ;;
        esac
        streams covers "$env"
        assert_equals "$why" "$(command cat "$SANDBOX/so")" "covers: '$why' is the one stdout line"
        # 0 would mean "covered", and CI would skip its test legs (#1624).
        assert_equals "1" "$(command cat "$SANDBOX/rc")" "covers: '$why' exits 1"
        streams write "$env"
        assert_equals "" "$(command cat "$SANDBOX/so")" "write: nothing on stdout"
        assert_contains "$(command cat "$SANDBOX/se")" "not recorded: $why" "write: '$why' is on stderr"
        assert_equals "1" "$(command cat "$SANDBOX/rc")" "write: '$why' exits 1"
    done
}

test_malformed_record_is_not_covered() {
    local c out
    # A branch commit parked on the record ref: right place, not a record.
    g push -q origin "+$SHA1:refs/prepush/feature/x"
    out="$(covers feature/x "$SHA1" "$AB")"
    assert_contains "$out" "rc=1" "a commit that is not a record does not cover"
    assert_contains "$out" "unreadable record" "and is called unreadable"
    c="$(command printf 'prepush-record v1\nsha=%s\nscope=everything\npaths:\n' "$SHA1" |
        g commit-tree "$(g rev-parse "$SHA1^{tree}")")"
    g push -q origin "+$c:refs/prepush/feature/x"
    assert_contains "$(covers feature/x "$SHA1" "$AB")" "rc=1" "an unknown scope does not cover"
    # A path spelled like a header must stay a path.
    write feature/x "$SHA1" narrowed "$(paths forge "scope=full")" >/dev/null
    assert_contains "$(covers feature/x "$SHA1" "$A")" "rc=1" "a path named scope=full does not widen the scope"
}

test_full_scope_covers_everything() {
    write feature/x "$SHA1" full "$EMPTY" >/dev/null
    assert_contains "$(covers feature/x "$SHA1" "$ABC")" "rc=0" "a full pass covers any path"
}

test_a_follow_up_adds_to_the_record() {
    local out
    seed feature/x "$SHA1" narrowed "$AB"
    out="$(write feature/x "$SHA2" narrowed "$C")"
    assert_contains "$out" "rc=0" "the write succeeds"
    assert_contains "$out" "with the narrowed coverage recorded on $SHA1" "and says what it carried"
    out="$(covers feature/x "$SHA2" "$ABC")"
    assert_contains "$out" "rc=0" "the new record covers both path lists"
    assert_contains "$out" "coverage: narrowed" "still narrowed"
    assert_contains "$(covers feature/x "$SHA2" "$D")" "rc=1" "and nothing outside them"
    write feature/x "$SHA3" narrowed "$D" >/dev/null
    assert_contains "$(covers feature/x "$SHA3" "$(paths abcd plugins/a.sh "plugins/b c.sh" tests/c.sh tests/d.sh)")" "rc=0" \
        "a third push still covers the first one's paths"
}

test_full_and_narrowed_combine() {
    seed feature/x "$SHA1" full "$EMPTY"
    assert_contains "$(write feature/x "$SHA2" narrowed "$C")" "with the full coverage recorded on $SHA1" \
        "a narrowed push over a full pass says so"
    assert_contains "$(covers feature/x "$SHA2" "$ABC")" "coverage: full" "and stays full coverage"
    seed feature/x "$SHA1" narrowed "$A"
    write feature/x "$SHA2" full "$EMPTY" >/dev/null
    assert_contains "$(covers feature/x "$SHA2" "$ABC")" "coverage: full" "a full push over a narrowed pass is full"
}

test_an_unrecorded_push_is_never_covered() {
    # SHA2 went out without a record. It changed tests/c.sh, which SHA1's record lists.
    local out scope
    for scope in narrowed full; do
        seed feature/x "$SHA1" "$scope" "$ABC"
        out="$(write feature/x "$SHA3" narrowed "$D")"
        assert_contains "$out" "rc=0" "$scope: the write succeeds"
        assert_contains "$out" "nothing carried over: this run did not test tests/c.sh, changed since the record for $SHA1" \
            "$scope: naming the untested path"
        assert_contains "$(covers feature/x "$SHA3" "$D")" "rc=0" "$scope: this run's own path is covered"
        assert_contains "$(covers feature/x "$SHA3" "$C")" "rc=1" "$scope: the path the unrecorded push changed is not"
    done
    seed feature/x "$SHA1" narrowed "$A"
    write feature/x "$SHA3" narrowed "$CD" >/dev/null
    assert_contains "$(covers feature/x "$SHA3" "$ABC")" "rc=1" "control: b c.sh is in neither list"
    assert_contains "$(covers feature/x "$SHA3" "$A")" "rc=0" "a later run that tested everything since the record carries it"
}

test_a_reverted_change_is_not_covered() {
    # The hook passed on SHA2 and its push failed. UNDO restores tests/c.sh, so the
    # net diff that is pushed does not list it, yet SHA2's pass ran on other content.
    local scope
    for scope in narrowed full; do
        seed feature/x "$SHA2" "$scope" "$C"
        assert_contains "$(write feature/x "$UNDO" narrowed "$A")" "this run did not test tests/c.sh" "$scope: the revert is noticed"
        assert_contains "$(covers feature/x "$UNDO" "$C")" "rc=1" "$scope: the reverted path is not covered"
    done
}

test_a_renamed_path_counts_as_changed() {
    # Rename detection would list only the new name, and hide that tests/c.sh is gone.
    seed feature/x "$SHA2" narrowed "$C"
    assert_contains "$(write feature/x "$RENAMED" narrowed "$(paths e tests/e.sh)")" "this run did not test tests/c.sh" \
        "the old name is noticed"
    assert_contains "$(covers feature/x "$RENAMED" "$C")" "rc=1" "and is not covered"
}

test_a_rewrite_carries_nothing() {
    local out
    seed feature/x "$SHA2" full "$EMPTY"
    out="$(write feature/x "$SIDE" narrowed "$C")"
    assert_contains "$out" "nothing carried over: the record is for $SHA2, which is not an ancestor" "the old tip is refused"
    assert_contains "$(covers feature/x "$SIDE" "$C")" "rc=0" "the rewritten tip gets its own record"
    assert_contains "$(covers feature/x "$SIDE" "$A")" "rc=1" "and none of the old coverage"
}

test_a_reused_branch_name_trusts_nothing() {
    # The old branch ended at SIDE with a full pass, was squash-merged and
    # deleted, and its record stayed. The new one starts over from main (#1638).
    local out
    seed reused "$SIDE" full "$EMPTY"
    assert_contains "$(covers reused "$SIDE" "$C")" "rc=0" "control: the stale record covers its own commit"
    out="$(covers reused "$SHA3" "$C")"
    assert_contains "$out" "rc=1" "it does not cover the new branch's commit"
    out="$(write reused "$SHA3" narrowed "$D")"
    assert_contains "$out" "not an ancestor" "the new branch's first push carries nothing over"
    assert_contains "$(covers reused "$SHA3" "$CD")" "rc=1" "so a path it did not test is not covered"
    assert_contains "$(covers reused "$SHA3" "$D")" "rc=0" "and the one it tested is"
}

test_a_retried_push_keeps_its_coverage() {
    # Each try is recorded before its push, which then fails: the remote stays on SHA1.
    seed feature/x "$SHA1" narrowed "$AB"
    write feature/x "$SHA2" narrowed "$C" >/dev/null
    write feature/x "$SHA2" narrowed "$C" >/dev/null
    assert_contains "$(covers feature/x "$SHA2" "$ABC")" "rc=0" "the retry does not lose what the first try carried"
    write feature/x "$SHA3" narrowed "$CD" >/dev/null
    assert_contains "$(covers feature/x "$SHA3" "$ABC")" "rc=0" "nor does a retry with a commit on top"
}

test_an_unusable_record_records_this_run_alone() {
    local c out
    g push -q origin ":refs/prepush/feature/x"
    out="$(write feature/x "$SHA2" narrowed "$C")"
    assert_contains "$out" "rc=0" "no record: the write succeeds"
    assert_not_contains "$out" "carried" "and a first push says nothing of carrying"
    g push -q origin "+$SHA1:refs/prepush/feature/x"
    out="$(write feature/x "$SHA2" narrowed "$C")"
    assert_contains "$out" "nothing carried over: unreadable record" "a malformed record is said"
    assert_contains "$out" "rc=0" "and does not stop the write"
    assert_contains "$(covers feature/x "$SHA2" "$C")" "rc=0" "this run's paths are covered"
    assert_contains "$(covers feature/x "$SHA2" "$A")" "rc=1" "and only those"

    # A symbolic name would resolve here, to the very commit being recorded.
    c="$(command printf 'prepush-record v1\nsha=HEAD\nscope=full\npaths:\n' | g commit-tree "$(g rev-parse "$SHA1^{tree}")")"
    g push -q origin "+$c:refs/prepush/feature/x"
    out="$(write feature/x "$SHA3" narrowed "$D")"
    assert_contains "$out" "nothing carried over: unreadable record" "a record that names no full SHA carries nothing"
    assert_contains "$(covers feature/x "$SHA3" "$A")" "rc=1" "not even its full scope"
    # Nor may its text reach the terminal, from either command.
    c="$(command printf 'prepush-record v1\nsha=\033[2Jforged\nscope=full\npaths:\n' | g commit-tree "$(g rev-parse "$SHA1^{tree}")")"
    g push -q origin "+$c:refs/prepush/feature/x"
    out="$(covers feature/x "$SHA3" "$A")"
    assert_contains "$out" "unreadable record" "covers: a bad sha= is unreadable"
    assert_not_contains "$out" "forged" "covers: and is not echoed"
    assert_not_contains "$(write feature/x "$SHA3" narrowed "$D")" "forged" "write: nor here"

    # A comm that fails must not read as "nothing untested".
    command mkdir -p "$SANDBOX/badcomm"
    command printf '#!/usr/bin/env bash\nexit 2\n' >"$SANDBOX/badcomm/comm"
    command chmod +x "$SANDBOX/badcomm/comm"
    seed feature/x "$SHA1" full "$EMPTY"
    out="$(PATH="$SANDBOX/badcomm:$PATH" write feature/x "$SHA2" narrowed "$C")"
    assert_contains "$out" "nothing carried over: cannot compare" "a failed comparison carries nothing"
    assert_contains "$(covers feature/x "$SHA2" "$C")" "rc=0" "the run is still recorded"
    assert_contains "$(covers feature/x "$SHA2" "$A")" "rc=1" "without the old full coverage"
}

test_write_does_not_run_the_pre_push_hook() {
    local hooks marker="$SANDBOX/hook-ran"
    hooks="$SANDBOX/hooks"
    command mkdir -p "$hooks"
    command printf '#!/usr/bin/env bash\n: >"%s"\n' "$marker" >"$hooks/pre-push"
    command chmod +x "$hooks/pre-push"
    g config core.hooksPath "$hooks"
    g push -q origin "main:refs/heads/hook-control"
    assert_file_exists "$marker" "control: an ordinary push does run the hook"
    command rm -f "$marker"
    assert_contains "$(write feature/x "$SHA1" narrowed "$AB")" "rc=0" "the record is written"
    assert_true "[ ! -e '$marker' ]" "and its push does not run pre-push again (no recursion)"
    g config --unset core.hooksPath
}

test_write_deletes_only_records_of_gone_branches() {
    local before after
    write main "$SHA2" narrowed "$A" >/dev/null
    g push -q origin "+$SHA1:refs/prepush/gone" "+$SHA1:refs/prepush/new-branch/deep"
    before="$(remote_refs refs/heads refs/tags)"
    # new-branch has no refs/heads/ yet, as on a first push, and the stale
    # new-branch/deep would block its ref.
    assert_contains "$(write new-branch "$SHA1" narrowed "$A")" "rc=0" "a first push records despite a stale nested ref"
    after="$(remote_refs refs/prepush)"
    assert_not_contains "$after" "refs/prepush/gone" "a record whose branch is gone is deleted"
    assert_not_contains "$after" "new-branch/deep" "including a nested one"
    assert_contains "$after" "refs/prepush/main" "a live branch keeps its record"
    assert_contains "$after" "refs/prepush/new-branch" "this branch's own record is kept before the branch exists"
    assert_equals "$before" "$(remote_refs refs/heads refs/tags)" "no branch or tag changed"
}

test_refused_cleanup_still_records() {
    local out
    write feature/x "$SHA1" full "$EMPTY" >/dev/null # sweeps what earlier cases left
    g push -q origin "+$SHA1:refs/prepush/stuck"
    # Refuse deletions only: an all-zero new value.
    command printf '#!/usr/bin/env bash\ncase "$3" in *[!0]*) exit 0 ;; esac\nexit 1\n' >"$BARE/hooks/update"
    command chmod +x "$BARE/hooks/update"
    out="$(write feature/x "$SHA2" full "$EMPTY")"
    command rm -f "$BARE/hooks/update"
    assert_contains "$out" "could not delete 1 stale record(s)" "a refused cleanup is reported"
    assert_contains "$(remote_refs refs/prepush)" "refs/prepush/stuck" "control: the stale record was not deleted"
    assert_contains "$out" "rc=0" "and does not stop the write"
    assert_contains "$(covers feature/x "$SHA2" "$A")" "rc=0" "the new record is readable"
}

test_write_failure_is_reported() {
    local out
    out="$(rec "$R" write --remote "$SANDBOX/gone.git" --branch feature/x --sha "$SHA1" --scope full --paths "$EMPTY")"
    assert_contains "$out" "rc=1" "an unreachable remote is exit 1"
    assert_contains "$out" "not recorded" "with a reason"

    # A remote that lists its refs but refuses the record.
    write feature/x "$SHA1" full "$EMPTY" >/dev/null
    command printf '#!/usr/bin/env bash\nexit 1\n' >"$BARE/hooks/pre-receive"
    command chmod +x "$BARE/hooks/pre-receive"
    out="$(write feature/x "$SHA2" full "$EMPTY")"
    command rm -f "$BARE/hooks/pre-receive"
    assert_contains "$out" "rc=1" "a refused push is exit 1"
    assert_contains "$out" "push of refs/prepush/feature/x failed" "naming the ref"
    assert_not_contains "$out" "recorded a full pass" "and never claims it was recorded"
    assert_contains "$(covers feature/x "$SHA2" "$A")" "rc=1" "nothing covers that SHA"
}

test_a_stalled_remote_is_bounded() {
    # The write runs inside a push: a remote that never answers must not hang it.
    local out start took
    start="$(date +%s)"
    out="$(PREPUSH_RECORD_TIMEOUT=1 GIT_ALLOW_PROTOCOL=ext rec "$R" write --remote "ext::sleep 40" \
        --branch feature/x --sha "$SHA1" --scope full --paths "$EMPTY")"
    assert_contains "$out" "rc=1" "write gives up on a stalled remote"
    out="$(PREPUSH_RECORD_TIMEOUT=1 GIT_ALLOW_PROTOCOL=ext rec "$R" covers --remote "ext::sleep 40" \
        --branch feature/x --sha "$SHA1" --paths "$AB")"
    assert_contains "$out" "rc=1" "so does covers"
    took=$(($(date +%s) - start))
    assert_true "[ $took -ge 2 ]" "control: both calls ran into their 1s bound, neither failed at once (${took}s)"
    assert_true "[ $took -lt 30 ]" "both well before the remote would have answered (${took}s)"
    assert_contains "$(PREPUSH_RECORD_TIMEOUT=0 write feature/x "$SHA1" full "$A")" "rc=2" "a zero timeout is a usage error"
}

test_usage_errors_exit_2() {
    assert_contains "$(rec "$R" bogus)" "rc=2" "unknown command"
    assert_contains "$(write "bad..name" "$SHA1" full "$A")" "rc=2" "an invalid branch name"
    assert_contains "$(write feature/x abc full "$A")" "rc=2" "a short SHA"
    assert_contains "$(write feature/x "$SHA1" most "$A")" "rc=2" "an unknown scope"
    assert_contains "$(write feature/x "$SHA1" full "$SANDBOX/nope")" "rc=2" "an unreadable path list"
    assert_contains "$(rec "$R" covers --remote --upload-pack=x --branch b --sha "$SHA1" --paths "$A")" "rc=2" \
        "a remote that would read as a git option"
}

run_test test_round_trip "round trip: write, then covers from another clone"
run_test test_doubt_is_not_covered "covers: wrong SHA, missing path, no record, empty list, dead remote are all 1"
run_test test_a_cut_short_path_list_is_not_covered "covers and write: a path list cut short is 1"
run_test test_an_unreadable_recorded_list_is_not_covered "covers: a recorded list that cannot be read is 1"
run_test test_a_setup_failure_reports_on_the_documented_stream "covers and write: a setup failure is on the documented stream"
run_test test_malformed_record_is_not_covered "covers: a malformed or forged-looking record is 1"
run_test test_full_scope_covers_everything "covers: a full pass covers any path"
run_test test_a_follow_up_adds_to_the_record "write: a follow-up push adds to the record (#1614)"
run_test test_full_and_narrowed_combine "write: full and narrowed passes combine to full"
run_test test_an_unrecorded_push_is_never_covered "write: an unrecorded push in between is never covered"
run_test test_a_reverted_change_is_not_covered "write: a change reverted since the record is not covered"
run_test test_a_renamed_path_counts_as_changed "write: the old name of a renamed path counts as changed"
run_test test_a_rewrite_carries_nothing "write: a push that rewrites the recorded commit carries nothing"
run_test test_a_reused_branch_name_trusts_nothing "a stale record under a reused branch name is not trusted (#1638)"
run_test test_a_retried_push_keeps_its_coverage "write: a retried push keeps its coverage"
run_test test_an_unusable_record_records_this_run_alone "write: an unusable record falls back to this run alone"
run_test test_write_does_not_run_the_pre_push_hook "write: does not re-enter the pre-push hook"
run_test test_write_deletes_only_records_of_gone_branches "write: deletes records of gone branches, nothing else"
run_test test_refused_cleanup_still_records "write: a refused cleanup warns and still records"
run_test test_write_failure_is_reported "write: a failure is exit 1 with a reason"
run_test test_a_stalled_remote_is_bounded "a stalled remote is bounded by PREPUSH_RECORD_TIMEOUT"
run_test test_usage_errors_exit_2 "usage errors exit 2"

generate_report
