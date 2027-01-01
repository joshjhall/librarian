#!/usr/bin/env bash
# plugins/workflow/scripts/prune-remote-branch.sh — the post-merge remote prune.
#
# #1638: the pre-push record refs/prepush/<branch> must go with the branch, also
# when the forge already deleted the branch. The merge has landed by then, so no
# remote failure may turn into a non-zero exit, and none may read as "deleted".
#
# git against a bare repo in a sandbox; no network. bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PRUNE="$REPO_ROOT/plugins/workflow/scripts/prune-remote-branch.sh"
SKILLS="$REPO_ROOT/plugins/workflow/skills"
REAL_BASH="$(command -v bash)"

GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "post-merge remote prune (#1638)"

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/prune-remote-test.XXXXXX")"
trap 'command rm -rf "$SANDBOX"' EXIT

R="$SANDBOX/repo"
BARE="$SANDBOX/remote.git"
B=feature/issue-6
gg() { env "${GIT_SCRUB[@]/#/-u}" git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
g() { gg -C "${R:?}" "$@"; }

gg init -q --bare "$BARE"
gg init -q "$R"
g checkout -q -B main
g commit -q --allow-empty -m c1
g remote add origin "$BARE"
g push -q origin main

# A pre-push hook that logs each ref it sees, to prove the hooks stay on.
HOOKLOG="$SANDBOX/hook.log"
command mkdir -p "$SANDBOX/hooks"
command printf '#!/usr/bin/env bash\ncat >>"%s"\n' "$HOOKLOG" >"$SANDBOX/hooks/pre-push"
command chmod +x "$SANDBOX/hooks/pre-push"
g config core.hooksPath "$SANDBOX/hooks"

# reset_remote <ref...> — make these the only refs besides main.
reset_remote() {
    local r
    command rm -f "$BARE/hooks/update"
    gg -C "${BARE:?}" for-each-ref --format='%(refname)' | while IFS= read -r r; do
        [ "$r" = refs/heads/main ] || gg -C "${BARE:?}" update-ref -d "$r"
    done
    for r in "$@"; do
        gg -C "${BARE:?}" update-ref "$r" "$(g rev-parse main)"
    done
    : >"$HOOKLOG"
}
# refuse_delete <ref> — the server rejects deleting it, as a 403 would.
refuse_delete() {
    command printf '#!/usr/bin/env bash\n[ "$1" != "%s" ] || { echo denied-by-test >&2; exit 1; }\n' "$1" >"$BARE/hooks/update"
    command chmod +x "$BARE/hooks/update"
}
prune() { # prune <args...> — output with stderr, then `rc=<exit>`
    local rc=0 o
    o="$(cd "$R" && env "${GIT_SCRUB[@]/#/-u}" "$REAL_BASH" "$PRUNE" "$@" 2>&1)" || rc=$?
    command printf '%s\nrc=%s\n' "$o" "$rc"
}
remote_refs() { gg -C "${BARE:?}" for-each-ref --format='%(refname)'; }

test_the_record_goes_with_the_branch() {
    local out
    # Neighbours that a sloppier ls-remote pattern would take too.
    reset_remote "refs/heads/$B" "refs/prepush/$B" "refs/heads/${B}5" "refs/prepush/${B}5" \
        "refs/heads/x/$B" "refs/prepush/x/$B"
    out="$(prune "$B")"
    assert_contains "$out" "rc=0" "the prune succeeds"
    assert_contains "$out" "branch=deleted" "the branch is reported deleted"
    assert_contains "$out" "record=deleted" "the record is reported deleted"
    assert_not_contains "$out" "WARNING" "without a warning"
    assert_equals "refs/heads/${B}5
refs/heads/main
refs/heads/x/$B
refs/prepush/${B}5
refs/prepush/x/$B" "$(remote_refs)" "both refs are gone and nothing else is"
    assert_contains "$(command cat "$HOOKLOG")" "refs/heads/$B" "the branch delete ran the pre-push hook"
    assert_contains "$(command cat "$HOOKLOG")" "refs/prepush/$B" "and so did the record delete"
}

# ls-remote also lists a ref that ENDS in the whole name it was given, so these
# two do reach the script's own exact match.
test_a_ref_ending_in_the_name_is_not_it() {
    local out x="refs/heads/x/refs/heads/$B" y="refs/prepush/x/refs/prepush/$B"
    reset_remote "$x" "$y"
    assert_contains "$(g ls-remote origin "refs/heads/$B")" "$x" "ls-remote lists the look-alike"
    out="$(prune "$B")"
    assert_contains "$out" "branch=absent" "a look-alike is not the branch"
    assert_contains "$out" "record=absent" "nor the record"
    assert_not_contains "$out" "WARNING" "without a warning"
    assert_equals "" "$(command cat "$HOOKLOG")" "no delete was pushed"
    assert_equals "refs/heads/main
$x
$y" "$(remote_refs)" "both decoys survive"
}

test_a_branch_the_forge_already_deleted() {
    local out
    reset_remote "refs/prepush/$B"
    out="$(prune "$B")"
    assert_contains "$out" "rc=0" "a missing branch does not fail"
    assert_contains "$out" "branch=absent" "it is reported absent"
    assert_contains "$out" "record=deleted" "the record is still deleted"
    assert_equals "refs/heads/main" "$(remote_refs)" "nothing is left"
}

test_no_record() {
    local out
    reset_remote "refs/heads/$B"
    out="$(prune "$B")"
    assert_contains "$out" "rc=0" "a missing record does not fail"
    assert_contains "$out" "branch=deleted" "the branch is deleted"
    assert_contains "$out" "record=absent" "the record is reported absent"
    assert_not_contains "$(command cat "$HOOKLOG")" "refs/prepush" "and no record push was made"
    out="$(prune "$B")"
    assert_contains "$out" "branch=absent" "a second run finds nothing"
    assert_contains "$out" "rc=0" "and is a clean no-op"
}

test_a_refused_delete_is_a_warning() {
    local out
    reset_remote "refs/heads/$B" "refs/prepush/$B"
    refuse_delete "refs/prepush/$B"
    out="$(prune "$B")"
    assert_contains "$out" "rc=0" "a refused record delete does not fail the merge step"
    assert_contains "$out" "branch=deleted" "the branch still goes"
    assert_contains "$out" "record=present" "the surviving record is reported"
    assert_contains "$out" "denied-by-test" "with the server's reason"
    assert_contains "$out" "WARNING" "and a warning"

    reset_remote "refs/heads/$B" "refs/prepush/$B"
    refuse_delete "refs/heads/$B"
    out="$(prune "$B")"
    assert_contains "$out" "rc=0" "a refused branch delete does not fail either"
    assert_contains "$out" "branch=present" "the surviving branch is reported"
    assert_contains "$out" "record=deleted" "and does not keep the record alive"
    command rm -f "$BARE/hooks/update"
}

test_the_named_remote_is_the_one_pruned() {
    local out other="$SANDBOX/other.git"
    gg init -q --bare "$other"
    g push -q "$other" "main:refs/heads/$B" "main:refs/prepush/$B"
    reset_remote "refs/heads/$B" "refs/prepush/$B"
    out="$(prune "$B" "$other")"
    assert_contains "$out" "branch=deleted" "the branch goes from the named remote"
    assert_contains "$out" "record=deleted" "and so does the record"
    assert_equals "" "$(gg -C "${other:?}" for-each-ref)" "nothing is left there"
    assert_equals "refs/heads/$B
refs/heads/main
refs/prepush/$B" "$(remote_refs)" "origin is untouched"
}

test_an_unreadable_remote_is_not_gone() {
    local out
    out="$(prune "$B" "$SANDBOX/gone.git")"
    assert_contains "$out" "rc=0" "an unreachable remote does not fail"
    assert_contains "$out" "branch=unknown" "the branch is not claimed gone"
    assert_contains "$out" "record=unknown" "nor the record"
    assert_contains "$out" "cannot list refs" "it warns"
    assert_contains "$out" "does not appear to be a git repository" "with git's reason"
}

test_a_failed_verify_is_unknown() {
    # The remote disappears once both deletes are through: the re-read fails.
    local out
    reset_remote "refs/heads/$B" "refs/prepush/$B"
    command mkdir -p "$SANDBOX/bin"
    command printf '#!/usr/bin/env bash\nif [ "$1" = ls-remote ]; then\n  [ ! -e "%s" ] || { echo gone-by-test >&2; exit 128; }\n  : >"%s"\nfi\nexec "%s" "$@"\n' \
        "$SANDBOX/listed" "$SANDBOX/listed" "$(command -v git)" >"$SANDBOX/bin/git"
    command chmod +x "$SANDBOX/bin/git"
    out="$(unset BASH_ENV && PATH="$SANDBOX/bin:$PATH" prune "$B")"
    assert_contains "$out" "branch=unknown" "a delete that cannot be verified is not reported as deleted"
    assert_contains "$out" "record=unknown" "for the record too"
    assert_equals "refs/heads/main" "$(remote_refs)" "though both deletes went through"
    assert_contains "$out" "WARNING" "it warns"
    assert_contains "$out" "gone-by-test" "with git's reason"
    assert_contains "$out" "rc=0" "and does not fail"
}

test_a_hung_remote_is_bounded() {
    local out start took
    command mkdir -p "$SANDBOX/hang"
    command printf '#!/usr/bin/env bash\n[ "$1" != ls-remote ] || exec sleep 30\nexec "%s" "$@"\n' \
        "$(command -v git)" >"$SANDBOX/hang/git"
    command chmod +x "$SANDBOX/hang/git"
    start=$SECONDS
    out="$(unset BASH_ENV && PRUNE_REMOTE_TIMEOUT=1 PATH="$SANDBOX/hang:$PATH" prune "$B")"
    took=$((SECONDS - start))
    assert_contains "$out" "branch=unknown" "a read that hangs is unknown"
    assert_contains "$out" "within 1s" "and is named as a timeout"
    assert_contains "$out" "rc=0" "and does not fail"
    assert_true [ "$took" -lt 20 ] "it stops at PRUNE_REMOTE_TIMEOUT (took ${took}s)"
}

test_usage_errors_exit_2() {
    local bad
    assert_contains "$(prune)" "rc=2" "no branch"
    for bad in "" "-x" "refs/heads/$B" "a..b"; do
        assert_contains "$(prune "$bad")" "rc=2" "bad branch '$bad'"
    done
    assert_contains "$(prune "$B" --mirror)" "rc=2" "a flag is not a remote"
    assert_contains "$(prune "$B" origin extra)" "rc=2" "a third argument"
    assert_contains "$(PRUNE_REMOTE_TIMEOUT=0 prune "$B")" "rc=2" "a zero timeout"
    assert_contains "$(PRUNE_REMOTE_TIMEOUT=abc prune "$B")" "rc=2" "a non-numeric timeout"
}

# The script only helps if the merge paths run it. worktree-rm.sh is not one: it
# never touches the remote.
test_the_merge_paths_call_it() {
    local f
    for f in ship-issue/merge-step.md golem/SKILL.md; do
        assert_contains "$(command cat "$SKILLS/$f")" "/scripts/prune-remote-branch.sh " "$f runs the script"
        assert_not_contains "$(command cat "$SKILLS/$f")" "git push origin --delete" "$f has no bare branch delete left"
    done
    # Unquoted, a branch name holding `;` or `$(...)` would run as shell.
    assert_contains "$(command cat "$SKILLS/ship-issue/merge-step.md")" \
        "/scripts/prune-remote-branch.sh '{branch}'" "merge-step.md quotes the branch"
}

run_test test_the_record_goes_with_the_branch "the record is deleted with the branch, hooks on, neighbours kept"
run_test test_a_ref_ending_in_the_name_is_not_it "a ref that merely ends in the name is left alone"
run_test test_a_branch_the_forge_already_deleted "a branch the forge already deleted still loses its record"
run_test test_no_record "no record, and a re-run, are clean no-ops"
run_test test_a_refused_delete_is_a_warning "a refused delete warns, exits 0, and does not block the other ref"
run_test test_the_named_remote_is_the_one_pruned "an explicit REMOTE is pruned, origin is not"
run_test test_an_unreadable_remote_is_not_gone "an unreachable remote is unknown, not gone"
run_test test_a_failed_verify_is_unknown "a delete that cannot be verified is unknown"
run_test test_a_hung_remote_is_bounded "a hung remote is bounded by PRUNE_REMOTE_TIMEOUT"
run_test test_usage_errors_exit_2 "usage errors exit 2"
run_test test_the_merge_paths_call_it "merge-step.md and golem --teardown call the script"

generate_report
