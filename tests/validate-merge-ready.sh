#!/usr/bin/env bash
# merge-ready.sh — the merge invariant on the exact head (issue #1603).
#
# PR CI and the review cycle run concurrently, so "both judged the same commit"
# is no longer implied by their order. Each case below is a state the concurrent
# flow can reach. The two that motivated the script:
#   a CI fix pushed after a clean review   -> green CI, but on an unreviewed head
#   a clean review of a head CI never finished on
# The last tests pin that the ship-issue protocol runs the check before it merges.
#
# Pure bash + git + jq via `command`. bash-3.2 clean, BSD clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MR="$REPO_ROOT/plugins/workflow/scripts/merge-ready.sh"
SHIP="$REPO_ROOT/plugins/workflow/skills/ship-issue"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "merge-ready.sh exact-head merge invariant (#1603)"

SANDBOX="$(command mktemp -d)"
trap 'command rm -rf "$SANDBOX"' EXIT

CI="$SANDBOX/ci.out"
RES="$SANDBOX/attempt1.json"

# ci <result> <head> — a finished waiter's output, stderr mixed in as the
# harness's background-task file has it.
ci() {
    command printf 'ci-wait: PR head is x, not the expected y\nresult=%s\nverdict=-\nelapsed_min=7\nhead=%s\nrequired_verified=-\n' "$1" "$2" >"$CI"
}
# review <clean> <budget_exhausted> <head> [blocking-json]
review() {
    command printf '%s\n' "$3" >"$SANDBOX/attempt1.head"
    command printf '{"blocking":%s,"deferrable":[],"clean":%s,"budget_exhausted":%s}\n' "${4:-[]}" "$1" "$2" >"$RES"
}
# This repo tiers its own CI, so every case runs in a sandbox checkout instead.
GIT_SCRUB=(GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY)
PLAIN="$SANDBOX/plain"
TIERED="$SANDBOX/tiered"
command mkdir -p "$PLAIN" "$TIERED/.claude" "$TIERED/sub"
command env "${GIT_SCRUB[@]/#/-u}" git init -q "$PLAIN"
command env "${GIT_SCRUB[@]/#/-u}" git init -q "$TIERED"
command printf 'full_run_workflow: ci.yml\n' >"$TIERED/.claude/ci-tiering.yml"
# plain_commit <message> — a real commit, since an unreadable --head is refused.
plain_commit() {
    command env "${GIT_SCRUB[@]/#/-u}" git -C "${PLAIN:?}" -c user.name=t -c user.email=t@t -c commit.gpgsign=false \
        commit-tree -m "$1" "$(command env "${GIT_SCRUB[@]/#/-u}" git -C "${PLAIN:?}" mktree </dev/null)"
}
A="$(plain_commit a)"
B="$(plain_commit b)"
# merge-ready.sh needs a base to read the human-merge paths from (#1387).
command env "${GIT_SCRUB[@]/#/-u}" git -C "${PLAIN:?}" update-ref refs/remotes/origin/main "$A"
command env "${GIT_SCRUB[@]/#/-u}" git -C "${TIERED:?}" -c user.name=t -c user.email=t@t -c commit.gpgsign=false \
    commit -q --allow-empty -m base
command env "${GIT_SCRUB[@]/#/-u}" git -C "${TIERED:?}" update-ref refs/remotes/origin/main HEAD

RC=0
OUT=""
RUN_DIR="$PLAIN"
run() {
    RC=0
    OUT="$(cd "$RUN_DIR" && command env "${GIT_SCRUB[@]/#/-u}" "$MR" check --ci-out "$CI" --result "$RES" "$@" 2>&1)" || RC=$?
}
val() { command printf '%s\n' "$OUT" | command sed -n "s/^$1=//p"; }

test_same_head_is_ready() {
    ci pass "$A"
    review true false "$A"
    run --head "$A" --verdict stop
    assert_exit 0 "$RC" "green CI and a clean review on the merge head"
    assert_equals "true" "$(val ready)" "ready"
    assert_equals "" "$(val reasons)" "no reasons"
    assert_equals "exact" "$(val review)" "the review covers this exact head"
}

test_ci_fix_after_clean_review_is_not_ready() {
    ci pass "$B"
    review true false "$A"
    run --head "$B" --verdict stop
    assert_exit 1 "$RC" "the CI fix is a commit no reviewer saw"
    assert_equals "review-other-head" "$(val reasons)" "only the review is stale"
}

test_ci_of_previous_head_is_not_ready() {
    ci pass "$A"
    review true false "$B"
    run --head "$B" --verdict stop
    assert_exit 1 "$RC" "green CI on the previous push does not cover this head"
    assert_equals "ci-other-head" "$(val reasons)" "only CI is stale"
}

test_each_failed_half() {
    local r
    for r in fail pending timeout head-moved no-run; do
        ci "$r" "$A"
        review true false "$A"
        run --head "$A" --verdict stop
        assert_exit 1 "$RC" "CI result=$r is not green"
        assert_equals "ci-not-green" "$(val reasons)" "CI result=$r names CI"
    done
    ci pass "$A"
    command sed 's/^required_verified=-$/required_verified=0/' "$CI" >"$CI.0"
    review true false "$A"
    run --head "$A" --verdict stop --ci-out "$CI.0"
    assert_equals "1 ci-required-unverified" "$RC $(val reasons)" "a pass that never saw the required check"
    review false false "$A"
    run --head "$A" --verdict stop
    assert_equals "1 review-not-clean" "$RC $(val reasons)" "an unclean review"
    review true false "$A" '[{"title":"x"}]'
    run --head "$A" --verdict stop
    assert_equals "1 review-not-clean" "$RC $(val reasons)" "clean:true beside a blocking finding"
    review true true "$A"
    run --head "$A" --verdict stop
    assert_equals "1 review-partial" "$RC $(val reasons)" "a budget-truncated review"
    review true false "$A"
    run --head "$A" --verdict continue
    assert_equals "1 review-not-converged" "$RC $(val reasons)" "a clean cycle the predicate did not accept (C3)"
}

test_every_ci_file_must_hold() {
    review true false "$A"
    ci pass "$A"
    command cp "$CI" "$CI.wait"
    run --head "$A" --verdict stop --ci-out "$CI.wait"
    assert_equals "0 true" "$RC $(val ready)" "two passes on this head"
    command sed 's/^required_verified=-$/required_verified=0/' "$CI" >"$CI.wait"
    run --head "$A" --verdict stop --ci-out "$CI.wait"
    assert_equals "1 ci-required-unverified" "$RC $(val reasons)" "a full run does not excuse an unverified check"
    ci fail "$A"
    command cp "$CI" "$CI.wait"
    ci pass "$A"
    run --head "$A" --verdict stop --ci-out "$CI.wait"
    assert_equals "1 ci-not-green" "$RC $(val reasons)" "one red file among two"
    command cp "$CI" "$CI.pass"
    command cp "$CI.wait" "$CI"
    run --head "$A" --verdict stop --ci-out "$CI.pass"
    assert_equals "1 ci-not-green" "$RC $(val reasons)" "the red file first: a later pass does not replace it"
    ci pass "$B"
    command cp "$CI" "$CI.wait"
    ci pass "$A"
    run --head "$A" --verdict stop --ci-out "$CI.wait"
    assert_equals "1 ci-other-head $B" "$RC $(val reasons) $(val ci_head)" "one file for another head"
}

test_sha256_heads_are_accepted() {
    # A SHA-1 repo cannot hold this commit, so use the one whose checkout answers.
    local h="$A${A%????????????????}" RUN_DIR="$TIERED"
    ci pass "$h"
    review true false "$h"
    full "s/^head=.*/head=$h/"
    run --head "$h" --verdict stop --ci-out "$CI.full"
    assert_equals "0 true" "$RC $(val ready)" "a 64-char head"
    run --head "${h}aa" --verdict stop
    assert_exit 2 "$RC" "a 66-char head"
}

test_every_reason_is_listed() {
    ci fail "$B"
    review false true "$B"
    run --head "$A" --verdict continue
    assert_exit 1 "$RC" "nothing holds"
    assert_equals "ci-not-green,ci-other-head,review-not-clean,review-partial,review-not-converged,review-other-head" \
        "$(val reasons)" "every failed condition, not just the first"
}

test_unreadable_evidence_is_exit_3() {
    ci pass "$A"
    review true false "$A"
    command rm -f "$SANDBOX/attempt1.head"
    run --head "$A" --verdict stop
    assert_exit 3 "$RC" "no record of the reviewed head"
    review true false "$A"
    run --head "$A" --verdict stop --ci-out "$SANDBOX/absent"
    assert_exit 3 "$RC" "no CI output file"
    command printf '%s\n' "$A" >"$SANDBOX/attempt9.head"
    run --head "$A" --verdict stop --result "$SANDBOX/attempt9.json"
    assert_exit 3 "$RC" "a cycle that wrote its head but no result"
    assert_contains "$OUT" "rerun the cycle" "and says to rerun the cycle (#1314)"
    review true false "$A"
    command touch -t 202001010000 "$RES"
    run --head "$A" --verdict stop
    assert_exit 3 "$RC" "a head recorded after the result was written: the re-run left a stale result"
    review true false "abc123"
    run --head "$A" --verdict stop
    assert_exit 3 "$RC" "an abbreviated reviewed head"
    review true false "$A"
    command printf '{"clean":true}\n' >"$RES"
    run --head "$A" --verdict stop
    assert_exit 3 "$RC" "a result without budget_exhausted is not a cycle result"
    # Each breaks ONE field, so no other guard can refuse it first.
    local bad
    for bad in '{"clean":true,"budget_exhausted":false}' \
        '{"clean":true,"budget_exhausted":false,"blocking":null}' \
        '{"clean":"true","budget_exhausted":false,"blocking":[]}' \
        '{"clean":true,"budget_exhausted":"false","blocking":[]}'; do
        command printf '%s\n' "$bad" >"$RES"
        run --head "$A" --verdict stop
        assert_exit 3 "$RC" "malformed cycle result: $bad"
    done
    command printf 'not json\n' >"$RES"
    run --head "$A" --verdict stop
    assert_exit 3 "$RC" "a result that is not JSON"
    review true false "$A"
    command printf 'result=pass\n' >"$CI"
    run --head "$A" --verdict stop
    assert_exit 3 "$RC" "CI output with no head"
    command printf 'result=fail\nhead=%s\nresult=pass\nhead=%s\n' "$A" "$A" >"$CI"
    run --head "$A" --verdict stop
    assert_exit 3 "$RC" "two waits in one file are ambiguous"
    assert_not_contains "$OUT" "ready=true" "unreadable evidence never prints ready"
}

# The evidence is these two scripts' stdout, so read what their own emit prints.
# produce <script> [required_n] [source] — what that script's own emit prints for
# a pass on $A.
produce() {
    (
        # shellcheck disable=SC2034  # read by the sliced emit
        verdict=- elapsed=7 ext_used=0 ceiling=45 source="${3:-checks}" head="$A" required_n="${2:-0}" count=2
        elapsed() { command printf 7; }
        eval "$(command sed -n '/^emit() {/,/^}/p' "$REPO_ROOT/plugins/workflow/scripts/$1.sh")"
        emit pass reused 1 0
    )
}
test_reads_the_real_producers() {
    local s
    review true false "$A"
    for s in ci-wait ci-wait-gitlab; do
        produce "$s" >"$CI"
        run --head "$A" --verdict stop
        assert_equals "0 true" "$RC $(val ready)" "$s.sh output is readable evidence"
    done
    produce ci-wait 1 checks >"$CI"
    run --head "$A" --verdict stop
    assert_equals "0 true" "$RC $(val ready)" "ci-wait.sh saw the required check"
    produce ci-wait 1 actions >"$CI"
    run --head "$A" --verdict stop
    assert_equals "1 ci-required-unverified" "$RC $(val reasons)" "ci-wait.sh's own unverified spelling"
    produce ci-wait >"$CI"
    produce ci-full-run >"$CI.full"
    run --head "$A" --verdict stop --ci-out "$CI.full"
    assert_equals "0 true" "$RC $(val ready)" "ci-full-run.sh output beside a waiter's"
    command cp "$CI.full" "$CI"
    run --head "$A" --verdict stop
    assert_exit 3 "$RC" "a full run alone cannot show an unverified required check"
}

test_usage_errors_are_exit_2() {
    ci pass "$A"
    review true false "$A"
    run --head "" --verdict stop
    assert_exit 2 "$RC" "an empty --head is a failed substitution"
    run --head abc --verdict stop
    assert_exit 2 "$RC" "a short --head"
    run --head "$A"
    assert_exit 2 "$RC" "--verdict is required"
    run --head "$A" --verdict stop --rebased ""
    assert_exit 2 "$RC" "an empty --rebased is not an omitted one"
    run --head "$A" --verdict stop --force
    assert_exit 2 "$RC" "an unknown flag"
    run --head "$A" --verdict "done"
    assert_exit 2 "$RC" "a verdict review-convergence.sh never prints"
    run --head "$A" --verdict stop --rebased --output=x
    assert_exit 2 "$RC" "a git option passed as the base"
    run --head "$A" --verdict stop --base --output=x
    assert_exit 2 "$RC" "a git option passed as --base"
    run --head "$A" --verdict stop --result "$SANDBOX/attempt1"
    assert_exit 2 "$RC" "a --result the .head path cannot be derived from"
    RC=0
    OUT="$("$MR" check --head "$A" --result "$RES" --verdict stop 2>&1)" || RC=$?
    assert_exit 2 "$RC" "no --ci-out at all"
    assert_not_contains "$OUT" "ready=true" "a clean review with no CI evidence is never ready"
    RC=0
    "$MR" --head "$A" >/dev/null 2>&1 || RC=$?
    assert_exit 2 "$RC" "no check subcommand"
}

# --- Tiered CI (#1618) -------------------------------------------------------
# full [sed-expr] — ci-full-run.sh's real output for a pass on $A, then edited.
full() { produce ci-full-run | command sed "${1:-}" >"$CI.full"; }

test_tiered_repo_needs_the_full_run() {
    local RUN_DIR="$TIERED" d
    review true false "$A"
    produce ci-wait >"$CI"
    for d in "$TIERED" "$TIERED/sub"; do
        RUN_DIR="$d"
        run --head "$A" --verdict stop
        assert_equals "1 false ci-full-run-missing" "$RC $(val ready) $(val reasons)" "a narrowed pass alone, from ${d##*/}"
    done
    command cp "$CI" "$CI.wait"
    run --head "$A" --verdict stop --ci-out "$CI.wait"
    assert_equals "1 ci-full-run-missing" "$RC $(val reasons)" "a second waiter output is not a full run"
    full
    run --head "$A" --verdict stop --ci-out "$CI.full"
    assert_equals "0 true" "$RC $(val ready)" "with the full run on this head"
    full 's/^result=pass$/result=fail/'
    run --head "$A" --verdict stop --ci-out "$CI.full"
    assert_equals "1 ci-not-green" "$RC $(val reasons)" "a red full run is present, not missing"
    full "s/^head=.*/head=$B/"
    run --head "$A" --verdict stop --ci-out "$CI.full"
    assert_equals "1 ci-other-head" "$RC $(val reasons)" "a full run of another head"
}

test_untiered_repo_does_not_need_it() {
    review true false "$A"
    produce ci-wait >"$CI"
    run --head "$A" --verdict stop
    assert_equals "0 true" "$RC $(val ready)" "a waiter output alone is enough"
}

# The checkout may lack the file while the head or the base has it.
test_tiering_is_read_from_head_and_base_too() {
    local RUN_DIR="$SANDBOX/repo" tiered_sha deleted_sha
    repo
    command mkdir "$SANDBOX/repo/.claude"
    command printf 'full_run_workflow: ci.yml\n' >"$SANDBOX/repo/.claude/ci-tiering.yml"
    g add -A
    g commit -q -m "switch tiering on"
    tiered_sha="$(sha main)"
    g rm -q .claude/ci-tiering.yml
    g commit -q -m "delete the config"
    deleted_sha="$(sha main)"
    assert_true "[ ! -e '$SANDBOX/repo/.claude/ci-tiering.yml' ]" "the checkout has no config"
    ci pass "$tiered_sha"
    review true false "$tiered_sha"
    run --head "$tiered_sha" --verdict stop
    assert_equals "1 ci-full-run-missing" "$RC $(val reasons)" "the head has it, the checkout does not"
    assert_equals "$tiered_sha" "$(val tiering)" "and the head is named"
    g checkout -q "$tiered_sha"
    run --head "$tiered_sha" --verdict stop
    assert_equals "$tiered_sha" "$(val tiering)" "head and checkout have it: the head is named"
    g checkout -q "$deleted_sha"
    command mkdir "$SANDBOX/repo/sub"
    RUN_DIR="$SANDBOX/repo/sub"
    run --head "$tiered_sha" --verdict stop
    assert_equals "1 ci-full-run-missing" "$RC $(val reasons)" "the same from a subdirectory"
    RUN_DIR="$SANDBOX/repo"
    ci pass "$deleted_sha"
    review true false "$deleted_sha"
    run --head "$deleted_sha" --verdict stop
    assert_equals "0 true" "$RC $(val ready)" "nothing known here has it"
    g update-ref refs/remotes/origin/tiered "$tiered_sha"
    run --head "$deleted_sha" --verdict stop --rebased origin/tiered
    assert_equals "1 ci-full-run-missing" "$RC $(val reasons)" "the --rebased base has it, the head deletes it"
    assert_equals "origin/tiered" "$(val tiering)" "and the --rebased base is named"
    g update-ref refs/remotes/origin/main "$tiered_sha"
    run --head "$deleted_sha" --verdict stop
    assert_equals "1 ci-full-run-missing" "$RC $(val reasons)" "origin/main has it and origin/HEAD is unset"
    g update-ref refs/remotes/origin/main "$deleted_sha"
    run --head "$deleted_sha" --verdict stop
    assert_equals "0 true" "$RC $(val ready)" "a base read without it is untiered"
    g update-ref refs/remotes/origin/trunk "$tiered_sha"
    g symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
    run --head "$deleted_sha" --verdict stop
    assert_equals "1 ci-full-run-missing" "$RC $(val reasons)" "origin's default branch has it, the head deletes it"
    assert_equals "origin/HEAD" "$(val tiering)" "and the caller is told which ref to read it from"
    g update-ref refs/remotes/origin/untiered "$deleted_sha"
    run --head "$deleted_sha" --verdict stop --rebased origin/untiered
    assert_equals "0 true" "$RC $(val ready)" "--rebased names the base, so origin's default is not consulted"
    g symbolic-ref -d refs/remotes/origin/HEAD
    g update-ref -d refs/remotes/origin/main
    g update-ref refs/remotes/origin/master "$tiered_sha"
    run --head "$deleted_sha" --verdict stop
    assert_equals "1 ci-full-run-missing origin/master" "$RC $(val reasons) $(val tiering)" "origin/master alone has it"
    # A PR into a non-default branch is judged by that branch (--base).
    g update-ref refs/remotes/origin/master "$deleted_sha"
    g update-ref refs/remotes/origin/release "$tiered_sha"
    run --head "$deleted_sha" --verdict stop
    assert_equals "0 none" "$RC $(val tiering)" "the default bases cannot see origin/release"
    run --head "$deleted_sha" --verdict stop --base origin/release
    assert_equals "1 ci-full-run-missing origin/release" "$RC $(val reasons) $(val tiering)" "--base names it"
    run --head "$deleted_sha" --verdict stop --base origin/release --rebased origin/untiered
    assert_equals "origin/release" "$(val tiering)" "--base outranks --rebased"
    run --head "$deleted_sha" --verdict stop --base origin/untiered --rebased origin/release
    assert_equals "none" "$(val tiering)" "in both directions"
    # A tag or a local branch of the same name must not stand in for the base.
    g update-ref refs/heads/origin/release "$deleted_sha"
    g update-ref refs/tags/origin/release "$deleted_sha"
    run --head "$deleted_sha" --verdict stop --base origin/release
    assert_equals "1 origin/release" "$RC $(val tiering)" "a tag and a branch named origin/release do not shadow it"
    g update-ref refs/remotes/origin/master "$tiered_sha"
    # The PR's own copy must not be the one a caller reads the workflow name from.
    g checkout -q "$tiered_sha"
    ci pass "$tiered_sha"
    review true false "$tiered_sha"
    run --head "$tiered_sha" --verdict stop
    assert_equals "origin/master" "$(val tiering)" "base, head and checkout all have it: the base is named"
}

# git answers "no such file" and "no such commit" alike unless asked apart.
test_unreadable_refs_are_not_untiered() {
    local RUN_DIR="$SANDBOX/repo" gone=cccccccccccccccccccccccccccccccccccccccc
    repo
    g update-ref refs/remotes/origin/main "$OLD"
    ci pass "$gone"
    review true false "$gone"
    run --head "$gone" --verdict stop
    assert_exit 3 "$RC" "a head this clone never fetched, beside a readable base"
    assert_contains "$OUT" "cannot read $gone" "names the commit to fetch"
    ci pass "$OLD"
    review true false "$OLD"
    run --head "$OLD" --verdict stop
    assert_equals "0 none" "$RC $(val tiering)" "the same check on a head it has"
    run --head "$OLD" --verdict stop --rebased origin/typo
    assert_exit 3 "$RC" "a --rebased base that does not resolve"
    assert_contains "$OUT" "cannot read origin/typo" "names the base"
    run --head "$OLD" --verdict stop --base origin/typo
    assert_exit 3 "$RC" "a --base that does not resolve"
    command mkdir "$SANDBOX/repo/.claude"
    command printf 'full_run_workflow: ci.yml\n' >"$SANDBOX/repo/.claude/ci-tiering.yml"
    ci pass "$gone"
    review true false "$gone"
    run --head "$gone" --verdict stop
    assert_equals "1 ci-full-run-missing checkout" "$RC $(val reasons) $(val tiering)" "tiering already known needs no other ref"
}

# librarian.toml says the same thing as the YAML file (#1388).
test_tiering_from_librarian_toml() {
    local RUN_DIR="$SANDBOX/repo" tiered_sha plain_sha broken_sha CLAUDE_CONFIG_DIR="$SANDBOX/no-config"
    export CLAUDE_CONFIG_DIR
    repo
    command printf 'schema_version = 1\n[ci_tiering]\nmerge_gate_check = "Gate"\n' >"$SANDBOX/repo/librarian.toml"
    g add -A
    g commit -q -m "switch tiering on"
    tiered_sha="$(sha main)"
    command printf 'schema_version = 1\n' >"$SANDBOX/repo/librarian.toml"
    g commit -q -a -m "remove the table"
    plain_sha="$(sha main)"
    ci pass "$plain_sha"
    review true false "$plain_sha"
    run --head "$plain_sha" --verdict stop
    assert_equals "0 none" "$RC $(val tiering)" "a file without the table is untiered"
    g update-ref refs/remotes/origin/tiered "$tiered_sha"
    run --head "$plain_sha" --verdict stop --base origin/tiered
    assert_equals "1 ci-full-run-missing origin/tiered" "$RC $(val reasons) $(val tiering)" "a head that removes the table is still tiered"
    command printf 'schema_version = 1\n[ci_tiering]\nmerge_gate_check = "Gate"\n' >"$SANDBOX/repo/librarian.toml"
    run --head "$plain_sha" --verdict stop
    assert_equals "1 checkout" "$RC $(val tiering)" "the checkout alone has it"
    command printf 'garbage\n' >"$SANDBOX/repo/librarian.toml"
    run --head "$plain_sha" --verdict stop
    assert_exit 3 "$RC" "a checkout whose file is unusable"
    assert_contains "$OUT" "cannot use this checkout's CI-tiering settings" "says so"
    g commit -q -a -m "break the file"
    g update-ref refs/remotes/origin/main main
    command printf 'schema_version = 1\n' >"$SANDBOX/repo/librarian.toml"
    run --head "$plain_sha" --verdict stop --base origin/main
    assert_exit 3 "$RC" "a base whose file is unusable is not untiered"
    assert_contains "$OUT" "cannot use the CI-tiering settings at origin/main" "names the ref"
    assert_contains "$OUT" "malformed" "and the problem"
    run --head "$plain_sha" --verdict stop
    assert_exit 3 "$RC" "nor is one that the caller did not name"
    assert_contains "$OUT" "cannot use the CI-tiering settings at origin/main" "names that ref"
    # Tiering is known from the head, but the base may hold a human-merge list (#1387).
    run --head "$tiered_sha" --verdict stop --base origin/main
    assert_exit 3 "$RC" "tiering found elsewhere does not excuse an unusable base"
    assert_contains "$OUT" "merge-policy.sh failed at origin/main (exit 4)" "the policy is what cannot be told"
    command printf 'garbage\n' >"$SANDBOX/repo/librarian.toml"
    g commit -q --allow-empty -a -m "a broken head"
    broken_sha="$(sha main)"
    ci pass "$broken_sha"
    review true false "$broken_sha"
    command printf 'schema_version = 1\n' >"$SANDBOX/repo/librarian.toml"
    g update-ref refs/remotes/origin/plain "$plain_sha"
    run --head "$broken_sha" --verdict stop --base origin/plain
    assert_exit 3 "$RC" "a head whose file is unusable is not untiered"
    assert_contains "$OUT" "cannot use the CI-tiering settings at $broken_sha" "names the head"
    ci pass "$plain_sha"
    review true false "$plain_sha"
    # A PR that links the file to the host's own must not hide the base's table.
    command mkdir -p "$CLAUDE_CONFIG_DIR"
    command printf 'schema_version = 1\n' >"$CLAUDE_CONFIG_DIR/librarian.toml"
    command ln -sf "$CLAUDE_CONFIG_DIR/librarian.toml" "$SANDBOX/repo/librarian.toml"
    run --head "$plain_sha" --verdict stop --base origin/tiered
    assert_equals "1 ci-full-run-missing origin/tiered" "$RC $(val reasons) $(val tiering)" "a symlink to the host's file hides nothing"
}

test_unknown_tiering_is_exit_3() {
    local RUN_DIR="$SANDBOX/no-repo"
    command mkdir -p "$RUN_DIR"
    review true false "$A"
    produce ci-wait >"$CI"
    run --head "$A" --verdict stop
    assert_exit 3 "$RC" "outside a checkout, tiering is unknown, not absent"
    assert_not_contains "$OUT" "ready=true" "and never ready"
}

# Step (g) checks before the full run exists, so it must not read as "fix CI".
test_protocol_routes_the_missing_full_run() {
    assert_file_contains "$SHIP/ci-review-protocol.md" 'With only `ci-full-run-missing`' "step (g) hands it to the merge gate"
    assert_file_contains "$SHIP/execute-protocol.md" 'only `reasons=ci-full-run-missing`' "the merge gate accepts that hand-off"
    assert_file_contains "$SHIP/execute-protocol.md" 'CI passed \*\*narrowed only\*\*' "L1-L2 reports the full run as outstanding"
    assert_file_contains "$SHIP/merge-step.md" '`ci-full-run-missing`' "the pre-merge check names the refusal"
    assert_file_contains "$SHIP/merge-step.md" 'On `ci-full-run-missing`, alone or beside' "and it does not loop back to step (g)"
    assert_file_contains "$SHIP/../orchestrate/train-protocol.md" '`ci-full-run-missing` alone means' "the train runs it instead of dropping the PR"
    assert_file_contains "$SHIP/../orchestrate/train-protocol.md" 'no run has registered yet: re-invoke it once' "and retries a full run that found no CI run (#1626)"
    assert_file_contains "$SHIP/../orchestrate/train-protocol.md" '`6`, or any other exit, drops the PR' "but only once"
    assert_file_contains "$SHIP/merge-step.md" 'ci-full-run.sh {pr} --head {head} --base .origin/{base}.$' "the script, not the caller, reads the workflow name"
    # A PR that supplies the file could excuse its own red check.
    assert_file_contains "$SHIP/ci-monitor-protocol.md" 'ci-tiering.sh --ref .origin/{base}.' "the ignored gate's name comes from the base"
    assert_file_contains "$SHIP/ci-monitor-protocol.md" 'take the name from the head or the checkout' "and never from the PR"
    assert_file_contains "$SHIP/../orchestrate/train-protocol.md" 'A copy only in the PR never earns that' "the train too"
    # A fetch after the check, or none, leaves a stale base to read tiering from.
    local doc
    for doc in ship-issue/merge-step ship-issue/ci-review-protocol; do
        assert_equals "git fetch origin" "$(command grep -B1 'merge-ready.sh check --head {head} --base .origin/{base}.' "$SHIP/../$doc.md" |
            command sed -n '1s/ *#.*//;1p')" "$doc fetches the base right before the check"
    done
    assert_file_contains "$SHIP/../orchestrate/train-protocol.md" 'check --head {head} --base .origin/{base}.' "the train names the PR's base"
    assert_file_contains "$SHIP/../orchestrate/train-protocol.md" 'Run `git fetch origin` first' "and fetches it"
}

# --- --rebased, on a real repo ----------------------------------------------
g() {
    command env "${GIT_SCRUB[@]/#/-u}" git -C "$SANDBOX/repo" -c user.name=t -c user.email=t@t \
        -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}
sha() { g rev-parse "$1"; }
run_in_repo() {
    RC=0
    OUT="$(cd "$SANDBOX/repo" && command env "${GIT_SCRUB[@]/#/-u}" \
        "$MR" check --ci-out "$CI" --result "$RES" "$@" 2>&1)" || RC=$?
}
# repo — main at one commit, `work` changing shared.txt's first line.
repo() {
    command rm -rf "$SANDBOX/repo"
    command mkdir "$SANDBOX/repo"
    g init -q -b main
    command printf '1\n2\n3\n4\n5\n6\n7\n8\n9\n' >"$SANDBOX/repo/shared.txt"
    command printf 'x\n' >"$SANDBOX/repo/other.txt"
    g add -A
    g commit -q -m base
    g update-ref refs/remotes/origin/main main
    g checkout -q -b work
    command printf 'ONE\n2\n3\n4\n5\n6\n7\n8\n9\n' >"$SANDBOX/repo/shared.txt"
    g commit -q -am work
    OLD="$(sha work)"
    g checkout -q main
}
# advance — commit main's pending edit, then rebase work onto it.
advance() {
    g commit -q -am advance
    g update-ref refs/remotes/origin/main main
    g checkout -q work
    g rebase -q main >/dev/null 2>&1
    NEW="$(sha work)"
}

test_rebase_over_disjoint_files_carries_the_review() {
    repo
    command printf 'y\n' >"$SANDBOX/repo/other.txt"
    advance
    ci pass "$NEW"
    review true false "$OLD"
    run_in_repo --head "$NEW" --verdict stop --rebased origin/main
    assert_equals "0 rebased" "$RC $(val review)" "the branch's own change is unchanged"
    run_in_repo --head "$NEW" --verdict stop
    assert_equals "1 review-other-head" "$RC $(val reasons)" "without --rebased the head must match exactly"
    # A tag or a local branch named origin/main must not stand in for the base:
    # measured from the pre-rebase base, the two heads' own diffs differ.
    g update-ref refs/remotes/origin/main "$(sha main)"
    g update-ref refs/heads/origin/main "$(sha "$OLD^")"
    g update-ref refs/tags/origin/main "$(sha "$OLD^")"
    run_in_repo --head "$NEW" --verdict stop --rebased origin/main
    assert_equals "0 rebased" "$RC $(val review)" "a shadowed origin/main is still the remote-tracking ref"
}

test_rebase_over_a_shared_file_needs_a_new_review() {
    repo
    # Line 9: the hunk is identical after the rebase, only the file around it moved.
    command printf '1\n2\n3\n4\n5\n6\n7\n8\nNINE\n' >"$SANDBOX/repo/shared.txt"
    advance
    ci pass "$NEW"
    review true false "$OLD"
    run_in_repo --head "$NEW" --verdict stop --rebased origin/main
    assert_equals "1 review-other-head" "$RC $(val reasons)" "the base advance touched a file this branch changes"
}

test_rebased_does_not_excuse_a_new_commit() {
    repo
    command printf 'y\n' >"$SANDBOX/repo/other.txt"
    advance
    command printf 'fix\n' >"$SANDBOX/repo/fix.txt"
    g add -A
    g commit -q -m "ci fix"
    NEW="$(sha work)"
    ci pass "$NEW"
    review true false "$OLD"
    run_in_repo --head "$NEW" --verdict stop --rebased origin/main
    assert_equals "1 review-other-head" "$RC $(val reasons)" "a commit added on top of the rebase is unreviewed"
    run_in_repo --head "$NEW" --verdict stop --rebased origin/no-such-ref
    assert_exit 3 "$RC" "a base git cannot resolve is unreadable evidence, not a match"
    run_in_repo --head "$NEW" --verdict stop --base origin/main --rebased origin/no-such-ref
    assert_exit 3 "$RC" "the same when --base names a good one"
    assert_contains "$OUT" "git could not diff" "and the comparison is what fails"
}

test_rebased_sees_an_ignored_submodule_bump() {
    repo
    command printf 'y\n' >"$SANDBOX/repo/other.txt"
    advance
    g update-index --add --cacheinfo "160000,$OLD,sub"
    g commit -q -m "add gitlink"
    local reviewed
    reviewed="$(sha work)"
    g update-index --cacheinfo "160000,$NEW,sub"
    g commit -q -m "bump gitlink"
    NEW="$(sha work)"
    g config diff.ignoreSubmodules all
    ci pass "$NEW"
    review true false "$reviewed"
    run_in_repo --head "$NEW" --verdict stop --rebased origin/main
    assert_equals "1 review-other-head" "$RC $(val reasons)" "a submodule bump the repo's config hides is still unreviewed"
}

test_rebased_sees_a_base_edit_to_a_renamed_file() {
    repo
    g checkout -q work
    g mv other.txt renamed.txt
    g commit -q -m "pure rename"
    local reviewed
    reviewed="$(sha work)"
    g checkout -q main
    command printf 'x2\n' >"$SANDBOX/repo/other.txt"
    advance
    assert_equals "x2" "$(command cat "$SANDBOX/repo/renamed.txt")" "the rebase carried the base edit across the rename"
    ci pass "$NEW"
    review true false "$reviewed"
    run_in_repo --head "$NEW" --verdict stop --rebased origin/main
    assert_equals "1 review-other-head" "$RC $(val reasons)" "a base edit to a file this branch only renames"
}

test_rebased_ignores_diff_relative() {
    repo
    command printf 'y\n' >"$SANDBOX/repo/other.txt"
    advance
    command mkdir "$SANDBOX/repo/sub"
    command printf 'a\n' >"$SANDBOX/repo/sub/f"
    g add -A
    g commit -q -m "sub"
    local reviewed
    reviewed="$(sha work)"
    command printf 'fix\n' >"$SANDBOX/repo/fix.txt"
    g add -A
    g commit -q -m "unreviewed"
    NEW="$(sha work)"
    g config diff.relative true
    ci pass "$NEW"
    review true false "$reviewed"
    RC=0
    OUT="$(cd "$SANDBOX/repo/sub" && command env "${GIT_SCRUB[@]/#/-u}" \
        "$MR" check --ci-out "$CI" --result "$RES" --head "$NEW" --verdict stop --rebased origin/main 2>&1)" || RC=$?
    assert_equals "1 review-other-head" "$RC $(val reasons)" "a change outside the current directory is still unreviewed"
}

test_rebased_onto_the_branch_itself_is_exit_3() {
    repo
    g checkout -q work
    command printf 'fix\n' >"$SANDBOX/repo/fix.txt"
    g add -A
    g commit -q -m "unreviewed"
    NEW="$(sha work)"
    ci pass "$NEW"
    review true false "$OLD"
    g update-ref refs/remotes/origin/work work
    run_in_repo --head "$NEW" --verdict stop --rebased origin/work
    assert_exit 3 "$RC" "a base that already contains the head compares two empty diffs"
    assert_contains "$OUT" "must be the PR's base branch" "and says so"
}

# --- The protocol runs the check --------------------------------------------
# line_of <file> <fixed string> — first line number, empty when absent.
line_of() { command grep -nF -- "$2" "$1" | command sed -n '1s/:.*//p'; }

test_protocol_checks_before_merging() {
    local ready merge
    ready="$(line_of "$SHIP/merge-step.md" 'scripts/merge-ready.sh check')"
    merge="$(line_of "$SHIP/merge-step.md" 'gh pr merge "$PR_NUM"')"
    assert_not_empty "$ready" "merge-step.md runs merge-ready.sh"
    assert_not_empty "$merge" "merge-step.md has the merge command"
    assert_true "[ '${ready:-0}' -gt 0 ] && [ '${ready:-0}' -lt '${merge:-0}' ]" "the check comes before gh pr merge"
    # The rebase path merges later, in the retry loop, and needs its own call.
    local retry rebased
    retry="$(line_of "$SHIP/merge-step.md" '## Rebase-retry on a moved base')"
    rebased="$(line_of "$SHIP/merge-step.md" '--rebased')"
    assert_true "[ '${retry:-0}' -gt 0 ] && [ '${rebased:-0}' -gt '${retry:-0}' ]" "the rebase-retry loop runs the check with --rebased"
    assert_file_contains "$SHIP/ci-review-protocol.md" "scripts/merge-ready.sh check" "loop termination runs the check"
    assert_file_contains "$SHIP/ci-review-protocol.md" 'attempt{attempt}.head' "step (a) records the reviewed head"
}

# An armed PR is merged by the forge, which cannot run merge-ready.sh.
test_protocol_never_arms_past_the_check() {
    local f="$SHIP/merge-step.md"
    assert_file_contains "$f" "Arm on a native queue only, never on the lock path" "the lock path uses the pinned merge"
    local check push step
    check="$(line_of "$f" 'scripts/merge-queue.sh armed {pr} &&')"
    push="$(line_of "$f" 'scripts/merge-queue.sh rebase '\''{base}'\''')"
    assert_equals "$((${check:-0} + 1))" "$push" "the rebase push is chained on the armed check, not just after it"
    # Step 5: the readiness check gates arm, and the disarm precedes a push.
    step="$(command sed -n '/^1\. \*\*Arm on a native queue only/,/^1\. \*\*Re-check/p' "$f")"
    # An absent marker makes each slice below the whole step, so pin both first.
    assert_contains "$step" "scripts/merge-queue.sh arm {pr} --head {head} --base 'origin/{base}'" "step 5 arms on a pinned head"
    assert_contains "$step" 'scripts/merge-queue.sh armed {pr}' "step 5 reads the disarm back"
    assert_contains "${step%%merge-queue.sh arm \{pr\}*}" '`merge-ready.sh` check (§ *Merge, then prune*) exited `0`' "arm needs a passed check"
    step="${step#*merge-queue.sh arm \{pr\}}"
    assert_contains "${step%%merge-queue.sh armed \{pr\}*}" "--disable-auto" "disarm, then read it back"
    assert_contains "${step#*merge-queue.sh armed \{pr\}}" 'Push only on exit `0`' "a push needs state=unarmed"
    assert_file_not_contains "$f" '| step 5 with' "no rebase result leads to the arm step"
    # Step 2: a failed arm may have put a GitLab MR on the train, so it never falls
    # back to the lock path, whose step 4 pushes.
    step="$(command sed -n '/^1\. \*\*Ask whether the forge serializes/,/^1\. \*\*Take the per-repo/p' "$f")"
    assert_contains "$step" '`gitlab-merge-train` it is a dead-end' "a failed train arm never reaches the rebase push"
    # So the fallback must name the one queue it is for (#1620).
    assert_contains "$step" 'reads back `armed=false` on `github-merge-queue`' "only a failed GitHub arm falls back to the lock path"
}

# #1387: everything else is green and clean, and the merge is refused all the same.
# No level is passed, because the script has no such flag: L3 and L4 get this answer.
test_human_merge_path() {
    local RUN_DIR="$SANDBOX/repo" base_sha gate_sha CLAUDE_CONFIG_DIR="$SANDBOX/no-config"
    export CLAUDE_CONFIG_DIR
    repo
    command printf 'schema_version = 1\n[review]\nhuman_merge_paths = ["/gate.sh"]\n' >"$SANDBOX/repo/librarian.toml"
    g add -A
    g commit -q -m "reserve the gate"
    base_sha="$(sha main)"
    g update-ref refs/remotes/origin/main main
    g checkout -q -b gate-change
    command printf 'weaker\n' >"$SANDBOX/repo/gate.sh"
    # The PR drops the list too; only the base's copy counts.
    command printf 'schema_version = 1\n' >"$SANDBOX/repo/librarian.toml"
    g add -A
    g commit -q -m "weaken the gate"
    gate_sha="$(sha HEAD)"
    ci pass "$gate_sha"
    review true false "$gate_sha"
    run --head "$gate_sha" --verdict stop --base origin/main
    assert_equals "1 false human-merge-path" "$RC $(val ready) $(val reasons)" "a protected path"
    assert_contains "$OUT" "path=gate.sh" "names it"
    run --head "$gate_sha" --verdict stop
    assert_equals "1 human-merge-path" "$RC $(val reasons)" "without --base the default bases are asked"
    run --head "$gate_sha" --verdict stop --rebased origin/main
    assert_equals "1 human-merge-path" "$RC $(val reasons)" "--rebased names the base too"
    # Tiering is known from the checkout, so only the policy check can notice the ref.
    command mkdir "$SANDBOX/repo/.claude"
    command printf 'full_run_workflow: ci.yml\n' >"$SANDBOX/repo/.claude/ci-tiering.yml"
    run --head "$gate_sha" --verdict stop --base origin/gone
    assert_exit 3 "$RC" "a base that is not in the clone"
    assert_contains "$OUT" "merge-policy: cannot read origin/gone" "and the policy check says so"
    run --head "$gate_sha" --verdict stop --base main
    assert_exit 3 "$RC" "a local branch may hold the PR author's list"
    assert_contains "$OUT" "remote-tracking ref" "and is refused"
    # A default branch called something else: none of the guessed bases exists.
    g update-ref refs/remotes/origin/develop main
    g update-ref -d refs/remotes/origin/main
    run --head "$gate_sha" --verdict stop
    assert_exit 3 "$RC" "no default base in the clone"
    assert_contains "$OUT" "name the PR's base with --base" "says what to do"
    run --head "$gate_sha" --verdict stop --base origin/develop
    assert_equals "1 ci-full-run-missing,human-merge-path" "$RC $(val reasons)" "naming it finds the list"
    command rm "$SANDBOX/repo/.claude/ci-tiering.yml"
    # Every default base is asked: the first has no list, the second does.
    g update-ref refs/remotes/origin/main main
    g update-ref refs/remotes/origin/trunk "$(sha main^)"
    g symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
    run --head "$gate_sha" --verdict stop
    assert_equals "1 human-merge-path" "$RC $(val reasons)" "origin/HEAD without a list does not hide origin/main's"
    # A default base that exists but cannot be read is not one that is missing.
    g update-ref refs/remotes/origin/main "$(sha main^)"
    command printf '%s\n' cccccccccccccccccccccccccccccccccccccccc >"$SANDBOX/repo/.git/refs/remotes/origin/master"
    run --head "$gate_sha" --verdict stop
    assert_exit 3 "$RC" "a default base that cannot be read"
    assert_contains "$OUT" "merge-policy: cannot read origin/master" "names it"
    command rm "$SANDBOX/repo/.git/refs/remotes/origin/master"
    g symbolic-ref -d refs/remotes/origin/HEAD
    g update-ref refs/remotes/origin/main main

    g checkout -q -b other "$base_sha"
    command printf 'x\n' >"$SANDBOX/repo/other.sh"
    g add -A
    g commit -q -m "another file"
    ci pass "$(sha HEAD)"
    review true false "$(sha HEAD)"
    run --head "$(sha HEAD)" --verdict stop --base origin/main
    assert_equals "0 true " "$RC $(val ready) $(val reasons)" "a PR that touches no protected path"
}

test_protocol_starts_the_review_without_waiting() {
    local block
    block="$(extract_contract ci-review-concurrent)"
    assert_contains "$block" "Do not wait for CI" "the review starts on the push"
    assert_contains "$block" "same commit" "a red CI fix joins the cycle's fixes"
    assert_contains "$block" "scripts/merge-queue.sh armed {pr}" "no push lands on a PR the forge may merge itself"
    assert_contains "$block" "Do not edit" "nothing edits the tree under running reviewers"
    # The sentences that made the phases sequential.
    local f
    for f in ci-review-protocol.md ci-monitor-protocol.md execute-protocol.md; do
        assert_file_not_contains "$SHIP/$f" "sequential phases" "$f no longer orders CI before review"
        assert_file_not_contains "$SHIP/$f" "after green CI)" "$f no longer gates the loop on green CI"
    done
}
# shellcheck disable=SC2034  # read by extract_contract in the sourced harness
CONTRACT_SEARCH_ROOT="$REPO_ROOT/plugins"

run_test test_same_head_is_ready "same head: ready"
run_test test_ci_fix_after_clean_review_is_not_ready "a CI fix after a clean review needs a review"
run_test test_ci_of_previous_head_is_not_ready "CI of the previous head does not count"
run_test test_each_failed_half "each failed condition is refused by name"
run_test test_every_ci_file_must_hold "every --ci-out must be a pass on this head"
run_test test_sha256_heads_are_accepted "SHA-256 heads"
run_test test_every_reason_is_listed "all reasons are listed"
run_test test_unreadable_evidence_is_exit_3 "unreadable evidence fails loud"
run_test test_usage_errors_are_exit_2 "usage errors"
run_test test_rebase_over_disjoint_files_carries_the_review "rebase over disjoint files keeps the review"
run_test test_rebase_over_a_shared_file_needs_a_new_review "rebase over a shared file does not"
run_test test_rebased_does_not_excuse_a_new_commit "--rebased does not excuse a new commit"
run_test test_rebased_sees_an_ignored_submodule_bump "--rebased sees a submodule bump the config hides"
run_test test_rebased_sees_a_base_edit_to_a_renamed_file "--rebased sees a base edit to a renamed file"
run_test test_rebased_ignores_diff_relative "--rebased compares the whole repo, not the current directory"
run_test test_rebased_onto_the_branch_itself_is_exit_3 "--rebased onto the branch itself fails loud"
run_test test_reads_the_real_producers "ci-wait.sh and ci-full-run.sh output is readable"
run_test test_tiered_repo_needs_the_full_run "a tiered repo needs the full run"
run_test test_untiered_repo_does_not_need_it "an untiered repo does not"
run_test test_tiering_is_read_from_head_and_base_too "tiering is read from the head and the base too"
run_test test_unreadable_refs_are_not_untiered "an unreadable ref is not an untiered one"
run_test test_tiering_from_librarian_toml "tiering: librarian.toml in the base, the head or the checkout (#1388)"
run_test test_human_merge_path "a path reserved for a human is refused (#1387)"
run_test test_unknown_tiering_is_exit_3 "unknown tiering fails loud"
run_test test_protocol_routes_the_missing_full_run "the protocol routes a missing full run"
run_test test_protocol_never_arms_past_the_check "the protocol never arms past the check"
run_test test_protocol_checks_before_merging "the protocol checks before it merges"
run_test test_protocol_starts_the_review_without_waiting "the protocol starts the review with CI"

generate_report
