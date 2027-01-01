#!/usr/bin/env bash
# The orchestrate train merges on the same evidence ship-issue does (issue #1616).
#
# The train lands PRs that OTHER sessions reviewed. Three things must hold:
#   1. `review-scratch.sh evidence` finds the last FINISHED review cycle of an
#      issue, and refuses (exit 1) everything that is not one.
#   2. What it prints is what merge-ready.sh reads: a rebased link whose own diff
#      changed is refused on the golem's old review.
#   3. train-protocol.md runs that check before its only merge command, and no
#      push reaches a PR the forge may merge by itself.
#
# Every rm guards its base variable with `:?`, so an empty one aborts the suite
# instead of naming a path outside the sandbox.
#
# Pure bash + git + jq via `command`. bash-3.2 clean, BSD clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SCRIPTS="$REPO_ROOT/plugins/workflow/scripts"
RS="$SCRIPTS/review-scratch.sh"
MR="$SCRIPTS/merge-ready.sh"
SKILLS="$REPO_ROOT/plugins/workflow/skills"
TRAIN="$SKILLS/orchestrate/train-protocol.md"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "orchestrate train merge gate (#1616)"

SANDBOX="$(command mktemp -d)"
trap 'command rm -rf "${SANDBOX:?}"' EXIT

A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
CLEAN='{"blocking":[],"deferrable":[],"clean":true,"budget_exhausted":false}'
GIT_SCRUB=(GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY)
g() {
    command env "${GIT_SCRUB[@]/#/-u}" git -C "$SANDBOX/repo" -c user.name=t -c user.email=t@t \
        -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}

RC=0
OUT=""
DIR=""
# in_repo <GOLEM_ID> <cmd...> — run it in the sandbox repo under the sandbox HOME.
in_repo() {
    local gid="$1"
    shift
    RC=0
    OUT="$(cd "$SANDBOX/repo" && command env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
        HOME="$SANDBOX/home" GOLEM_ID="$gid" "$@" 2>&1)" || RC=$?
}
val() { command printf '%s\n' "$OUT" | command sed -n "s/^$1=//p"; }
# evidence — as the orchestrator runs it: GOLEM_ID names some other golem.
evidence() { in_repo golem-999 "$RS" evidence --issue 7; }

# setup [GOLEM_ID] — a fresh repo and HOME with one init-ed scratch dir in $DIR.
setup() {
    command rm -rf "${SANDBOX:?}/repo" "${SANDBOX:?}/home"
    command mkdir -p "$SANDBOX/repo" "$SANDBOX/home"
    g init -q -b main
    command printf '1\n2\n3\n4\n5\n6\n7\n8\n9\n' >"$SANDBOX/repo/shared.txt"
    g add -A
    g commit -q -m base
    g update-ref refs/remotes/origin/main main
    init_dir "${1-golem-7}"
}
init_dir() {
    in_repo "$1" "$RS" init --issue 7
    DIR="$(val dir)"
    [ -n "$DIR" ] || {
        command printf 'fixture: init failed: %s\n' "$OUT" >&2
        exit 1
    }
}
# cycle <n> <verdict> [head] — one finished review cycle. The mtimes are explicit
# so that head < result < verdict holds on a coarse filesystem clock.
cycle() {
    command printf '%s\n' "${3:-$A}" >"$DIR/attempt$1.head"
    command printf '%s\n' "$CLEAN" >"$DIR/attempt$1.json"
    command printf 'verdict=%s\nrule=C4-zero\n' "$2" >"$DIR/attempt$1.convergence"
    command touch -t 202601010000 "$DIR/attempt$1.head"
    command touch -t 202601010001 "$DIR/attempt$1.json"
    command touch -t 202601010002 "$DIR/attempt$1.convergence"
}

test_finds_the_last_cycle_of_either_id() {
    local gid
    for gid in golem-7 ""; do
        setup "$gid"
        cycle 1 continue
        cycle 2 stop
        evidence
        assert_exit 0 "$RC" "GOLEM_ID='$gid' wrote it; the reader's own GOLEM_ID is ignored"
        assert_equals "$DIR 2 $DIR/attempt2.json stop $A" \
            "$(val dir) $(val attempt) $(val result) $(val verdict) $(val review_head)" "every field"
    done
}

test_attempt_order_is_numeric() {
    setup
    cycle 9 stop
    cycle 10 continue
    evidence
    assert_equals "0 10 continue" "$RC $(val attempt) $(val verdict)" "10 is later than 9"
}

# The real path: the golem writes from its worktree, the train reads from main.
test_reads_across_worktrees() {
    setup
    g worktree add -q "$SANDBOX/repo/wt" -b wt
    command rm -rf "${SANDBOX:?}/home"
    command mkdir -p "$SANDBOX/home"
    in_repo golem-7 "$RS" init --issue 7 --root "$SANDBOX/repo/wt"
    DIR="$(val dir)"
    assert_not_empty "$DIR" "init ran for the linked worktree"
    cycle 1 stop
    evidence
    assert_equals "0 $DIR stop" "$RC $(val dir) $(val verdict)" "the main checkout finds it"
}

test_the_newer_run_wins() {
    local solo
    setup ""
    cycle 1 stop
    solo="$DIR"
    init_dir golem-7
    cycle 1 continue
    command touch -t 202601010000 "$solo/.scratch-stamp"
    evidence
    assert_equals "$DIR continue" "$(val dir) $(val verdict)" "golem-7 was started later"
    # solo-7 was started first, but its session ran the later cycle.
    command touch -t 202501010000 "$solo/.scratch-stamp"
    command touch -t 202502010000 "$DIR/.scratch-stamp"
    command touch -t 202512310000 "$DIR/attempt1.head"
    evidence
    assert_equals "$solo stop" "$(val dir) $(val verdict)" "the later cycle wins over the later init"
}

# A restarted review supersedes the older clean one from its first moment.
test_a_newer_unfinished_run_hides_an_older_clean_one() {
    local solo
    setup ""
    cycle 1 stop
    solo="$DIR"
    init_dir golem-7
    command touch -t 202601010000 "$solo/.scratch-stamp"
    refused "holds no PR review cycle" "the newer run has only been init-ed"
    command printf '%s\n' "$A" >"$DIR/attempt1.head"
    refused "unfinished" "the newer run's first cycle is still going"
}

# refused <reason fragment> <label> — exit 1, the reason, and nothing to act on.
refused() {
    evidence
    assert_exit 1 "$RC" "$2"
    assert_contains "$OUT" "$1" "$2: says why"
    assert_equals "" "$(val verdict)$(val result)" "$2: prints no evidence"
}

test_unfinished_or_stale_evidence_is_refused() {
    local ext
    setup
    refused "holds no PR review cycle" "a run with no cycle"
    # The newer cycle has only recorded its head: the clean one before it is stale.
    cycle 1 stop
    command printf '%s\n' "$A" >"$DIR/attempt2.head"
    refused "attempt 2 is unfinished" "a cycle still running"
    for ext in head json convergence; do
        setup
        cycle 1 stop
        command rm -f "${DIR:?}/attempt1.$ext"
        refused "attempt1.$ext" "no .$ext"
    done
    setup
    cycle 1 stop
    command touch -t 202601010003 "$DIR/attempt1.json"
    refused "newer than its .convergence" "a result written after its verdict"
    setup
    cycle 1 stop
    command touch -t 202601010003 "$DIR/attempt1.head"
    refused "newer than its .json" "an attempt number started again"
}

test_ambiguous_verdict_is_refused() {
    local body
    setup
    for body in '' 'verdict=' 'verdict=maybe' 'verdict=stop\nverdict=stop' 'x verdict=stop'; do
        cycle 1 stop
        command printf '%b\n' "$body" >"$DIR/attempt1.convergence"
        refused "exactly one verdict" "convergence file '$body'"
    done
}

test_foreign_or_missing_dir_is_refused() {
    setup
    cycle 1 stop
    command printf 'issue=8\nrun=0123456789abcdef\n' >"$DIR/.scratch-stamp"
    refused "stamped for issue 8, not --issue 7" "another issue's run"
    command rm -f "${DIR:?}/.scratch-stamp"
    refused "no readable run stamp" "a dir init did not make"
    command mv "$DIR" "$SANDBOX/home/elsewhere"
    command ln -s "$SANDBOX/home/elsewhere" "$DIR"
    refused "no scratch dir for this run" "a symlinked dir"
    command rm -f "${DIR:?}"
    refused "torn down" "no dir at all"
}

# One good dir does not excuse a bad one: the bad one may be the later run.
test_one_bad_dir_refuses_a_good_one() {
    local good bad
    for good in golem-7 ""; do
        # The other id: init_dir "" makes solo-7.
        bad=""
        [ -n "$good" ] || bad=golem-7
        setup "$good"
        cycle 1 stop
        init_dir "$bad"
        command rm -f "${DIR:?}/.scratch-stamp"
        refused "no readable run stamp" "good='$good', the other dir unstamped"
        command printf 'issue=7\nrun=short\n' >"$DIR/.scratch-stamp"
        refused "malformed run stamp" "good='$good', the other dir malformed"
    done
}

test_symlinked_repo_dir_is_refused() {
    local key
    setup
    cycle 1 stop
    key="$(command dirname "$DIR")"
    command mv "$key" "$SANDBOX/home/elsewhere"
    command ln -s "$SANDBOX/home/elsewhere" "$key"
    refused "is a symlink" "a symlinked repo dir"
}

test_stray_attempt_names_are_ignored() {
    local name
    setup
    cycle 1 stop
    for name in 08 X 1234567 ''; do
        command printf 'x\n' >"$DIR/attempt$name.head"
        command printf 'x\n' >"$DIR/attempt$name.json"
    done
    evidence
    assert_equals "0 1 stop" "$RC $(val attempt) $(val verdict)" "only canonical attempt numbers count"
}

# snapshot — names, times and contents. The cache is a dot-dir, so ls needs -a.
snapshot() {
    command ls -laR "$SANDBOX/home"
    command cksum "$DIR"/.scratch-stamp "$DIR"/attempt*
}
test_evidence_changes_nothing() {
    local before
    setup
    cycle 1 stop
    before="$(snapshot)"
    assert_contains "$before" "attempt1.json" "the snapshot reaches the scratch files"
    evidence
    assert_exit 0 "$RC" "evidence found the cycle"
    assert_equals "$before" "$(snapshot)" "a read-only verb"
}

test_reads_the_real_predicate_output() {
    local run
    setup
    in_repo golem-7 "$RS" path --issue 7
    run="$(val run)"
    cycle 1 continue
    command printf '{"issue":7,"run":"%s","cycle":1,%s\n' "$run" "${CLEAN#\{}" >"$DIR/attempt1.json"
    in_repo golem-7 "$SCRIPTS/review-convergence.sh" check --issue 7 --run "$run" --cycle 1 --max-cycles 5 \
        --result "$DIR/attempt1.json" --delta-lines 100
    assert_exit 0 "$RC" "review-convergence.sh judged the fixture"
    command printf '%s\n' "$OUT" >"$DIR/attempt1.convergence"
    evidence
    assert_equals "0 stop" "$RC $(val verdict)" "the redirect in step (f) is readable evidence"
}

# --- The hand-off to merge-ready.sh -----------------------------------------
# link <base file> — a reviewed chain link, rebased over a base edit to that file.
link() {
    setup
    g checkout -q -b work
    command printf 'ONE\n2\n3\n4\n5\n6\n7\n8\n9\n' >"$SANDBOX/repo/shared.txt"
    g commit -q -am work
    cycle 1 stop "$(g rev-parse work)"
    g checkout -q main
    if [ "$1" = shared.txt ]; then
        command printf '1\n2\n3\n4\n5\n6\n7\n8\nNINE\n' >"$SANDBOX/repo/shared.txt"
    else
        command printf 'y\n' >"$SANDBOX/repo/$1"
    fi
    g add -A
    g commit -q -m "the prior merge"
    g checkout -q work
    g update-ref refs/remotes/origin/main main
    g rebase -q main >/dev/null 2>&1
    HEAD_NOW="$(g rev-parse work)"
    command printf 'result=pass\nverdict=-\nhead=%s\nrequired_verified=-\n' "$HEAD_NOW" >"$SANDBOX/ci.out"
    evidence
    RESULT="$(val result)"
    VERDICT="$(val verdict)"
}
ready() {
    in_repo golem-999 "$MR" check --head "$HEAD_NOW" --ci-out "$SANDBOX/ci.out" \
        --result "$RESULT" --verdict "$VERDICT" "$@"
}

test_rebased_link_with_a_changed_diff_needs_a_review() {
    link shared.txt
    ready --rebased origin/main
    assert_equals "1 review-other-head" "$RC $(val reasons)" "the prior merge touched a file this link changes"
    # The golem's new review of the rebased head is what releases it.
    cycle 2 stop "$HEAD_NOW"
    evidence
    RESULT="$(val result)"
    ready --rebased origin/main
    assert_equals "0 exact" "$RC $(val review)" "re-reviewed at the new head"
}

test_rebased_link_with_the_same_diff_keeps_its_review() {
    link other.txt
    ready --rebased origin/main
    assert_equals "0 rebased" "$RC $(val review)" "the link's own diff is unchanged"
    ready
    assert_equals "1 review-other-head" "$RC $(val reasons)" "only --rebased accepts the older head"
}

# --- The protocol -----------------------------------------------------------
line_of() { command grep -nF -- "$2" "$1" | command sed -n '1s/:.*//p'; }

test_train_checks_before_its_only_merge() {
    local prev=0 step at
    for step in '## The merge gate' 'scripts/review-scratch.sh evidence --issue {N}' \
        'scripts/ci-wait.sh {pr} --level {L} --expect-head {head}' \
        'scripts/ci-tiering.sh --ref '\''origin/{base}'\''` prints' 'add `--ignore-check` with the value of its' \
        'first `merge_gate_check:` line here' 'then run `ci-full-run.sh`' 'as a second `--ci-out`' \
        'scripts/merge-ready.sh check --head {head}' '--rebased '\''origin/{base}'\''`. Merge only on exit `0`' \
        'scripts/delivery-policy.sh merge-method --base' 'gh pr merge {pr} {flag} --match-head-commit {head}'; do
        at="$(line_of "$TRAIN" "$step")"
        # -ge: a wrapped sentence can hold two steps on one line.
        assert_true "[ '${at:-0}' -ge '$prev' ] && [ '${at:-0}' -gt 0 ]" "in order: $step"
        prev="${at:-0}"
    done
    # A cycle that starts during the CI wait must not be missed: the evidence is
    # read again between the wait and the check.
    local waited reread checked
    waited="$(line_of "$TRAIN" 'as a second `--ci-out`')"
    checked="$(line_of "$TRAIN" 'scripts/merge-ready.sh check --head {head}')"
    reread="$(command grep -nF 'scripts/review-scratch.sh evidence --issue {N}' "$TRAIN" | command sed -n '2s/:.*//p')"
    assert_true "[ '${reread:-0}' -gt '${waited:-0}' ] && [ '${reread:-0}' -lt '${checked:-0}' ]" \
        "the review is read again after the CI wait"
    # Any spelling with an argument is a command; a bare `gh pr merge` is prose.
    local f
    assert_equals "1" "$(command grep -cE 'gh pr merge[[:space:]]+[^[:space:]]' "$TRAIN" || true)" \
        "the gate holds the only merge command"
    assert_equals "0" "$(command grep -cE 'gh pr merge[[:space:]]+[^[:space:]]' "$SKILLS/orchestrate/merge-protocol.md" || true)" \
        "merge-protocol.md has no merge command of its own"
    assert_equals "1" "$(command grep -cE 'gh pr merge[[:space:]]+[^[:space:]]' "$SKILLS/orchestrate/SKILL.md" || true)" \
        "SKILL.md has only the human's own \`merge #N\`"
    # Each kind of merge goes through it.
    local loop
    loop="$(command sed -n '/^1\. \*\*Drive the loop/,/^1\. \*\*Bound CI cost/p' "$TRAIN" | command tr -s ' \n' ' ')"
    assert_contains "$loop" 'chain head. Each goes through § *The merge gate*' "wave 0"
    assert_contains "$loop" 'Then run § *The merge gate* on the new head, with `--rebased '\''origin/{base}'\''`' "a rebased link"
    assert_contains "$loop" 'land it through § *The merge gate*' "an unresolved PR"
    assert_file_contains "$TRAIN" "Never merge a dropped PR on the" "a link nobody can re-review is not merged"
    assert_file_contains "$TRAIN" "**Send it once, and again only after another Phase R rebase.**" "a re-poll does not restart the review"
    assert_file_contains "$TRAIN" "**Do not run the gate on a held PR while its golem is working.**" "a golem's own red CI does not drop its held PR"
    local flat
    flat="$(command tr -s ' \n' ' ' <"$TRAIN")"
    assert_contains "$flat" 'means CI is still running, which is not a failure: hold the PR' "slow CI does not drop a PR"
    assert_contains "$flat" 'A non-zero exit is unknown, not untiered: drop the PR' "unreadable tiering settings are not a repo without them"
    assert_contains "$flat" "read the PR's head again first, and start over if it moved" "a moved head is not a CI failure"
    assert_contains "$flat" 'asks the human whether to extend' "the L1-L2 CI checkpoint stays with the human"
    assert_contains "$flat" 'Drop a PR that is still `behind` after the `max_attempts=` rebases' "the rebase loop is bounded"
    assert_contains "$flat" 'Hold the PR, run the gate again once the golem is idle, and send this only if' "a review already running is not restarted"
    assert_contains "$flat" 'If you have sent the request since the last Phase R rebase, a review that is still missing, unfinished or refused then will not appear by waiting: drop the PR' "an idle golem's PR is never held for good"
    assert_contains "$flat" '**one at a time**, and land each before you rebase the next' "the train's own merges do not use up a PR's retries"
    assert_file_contains "$TRAIN" 'verify-text {N} "MERGE TRAIN REQUEST: ' "the request does not claim to be the operator"
    assert_file_contains "$TRAIN" "**Dropping a PR drops the rest of its chain:**" "a drop never orphans later links"
}

test_no_protocol_hands_the_merge_to_the_forge() {
    local f
    for f in train-protocol.md merge-protocol.md SKILL.md; do
        assert_file_exists "$SKILLS/orchestrate/$f" "$f exists"
        assert_file_not_contains "$SKILLS/orchestrate/$f" "--auto" "$f never enables auto-merge"
    done
    assert_file_contains "$TRAIN" 'instead, only after `ready=true`' "a native queue is armed only past the check"
    # The exact values merge-queue.sh prints, so `native=none` never reads as a queue.
    for f in github-merge-queue gitlab-merge-train; do
        assert_file_contains "$TRAIN" "\`native=$f\`" "the protocol names native=$f"
        assert_file_contains "$SCRIPTS/merge-queue.sh" "printf 'native=$f" "merge-queue.sh prints native=$f"
    done
}

test_rebase_pushes_are_chained_on_armed() {
    local f push
    for f in train-protocol.md SKILL.md; do
        push="$(line_of "$SKILLS/orchestrate/$f" 'git push --force-with-lease origin <branch>')"
        assert_not_empty "$push" "$f has the rebase push"
        assert_contains "$(command sed -n "$((${push:-2} - 1))p" "$SKILLS/orchestrate/$f")" \
            'scripts/merge-queue.sh armed {pr} &&' "$f: the push runs only after armed exits 0"
        assert_equals "1" "$(command grep -c 'git push --force-with-lease' "$SKILLS/orchestrate/$f" || true)" \
            "$f has no second, unchained push"
    done
    # merge-protocol.md states both rules in prose; flatten it, since they wrap.
    local merge
    merge="$(command tr -s ' \n' ' ' <"$SKILLS/orchestrate/merge-protocol.md")"
    assert_contains "$merge" 'the harness never pushes), only after `merge-queue.sh armed {pr}` exits `0`' \
        "merge-protocol.md: the push waits for armed"
    assert_contains "$merge" 'Every merge in this loop first passes `train-protocol.md` § *The merge gate*' \
        "merge-protocol.md: every merge passes the gate"
    assert_contains "$(command tr -s ' \n' ' ' <"$TRAIN")" \
        'run Phase R on it, push with the `armed`-chained command in § *Drive the loop* (Phase R never pushes), and start over with `--rebased '\''origin/{base}'\''`' \
        "a moved base is rebased, pushed, then gated again"
}

test_ship_side_agrees() {
    assert_file_contains "$SKILLS/ship-issue/ci-review-protocol.md" \
        '> "{dir}/attempt{attempt}.convergence" &&' "step (f) saves the verdict evidence reads"
    assert_contains "$(command tr -s ' \n' ' ' <"$SKILLS/ship-issue/ci-review-protocol.md")" \
        'Write that one line, `verdict=stop` or `verdict=continue`, to `{dir}/attempt{attempt}.convergence`' \
        "and so does its fallback when the predicate cannot run"
    assert_file_not_contains "$SKILLS/ship-issue/ship-protocol.md" "does not run it yet" \
        "the merge invariant no longer excludes the train"
    assert_contains "$(command cat "$SKILLS/ship-issue/ship-protocol.md")" 'train-protocol.md` § *The merge gate*' \
        "and says where the train runs it"
}

run_test test_finds_the_last_cycle_of_either_id "evidence finds the last cycle, golem or solo"
run_test test_attempt_order_is_numeric "attempt 10 is later than 9"
run_test test_reads_across_worktrees "the main checkout reads a worktree's evidence"
run_test test_the_newer_run_wins "the last active of two runs wins"
run_test test_a_newer_unfinished_run_hides_an_older_clean_one "a newer unfinished run hides an older clean one"
run_test test_unfinished_or_stale_evidence_is_refused "unfinished or stale evidence is refused"
run_test test_ambiguous_verdict_is_refused "an ambiguous verdict is refused"
run_test test_foreign_or_missing_dir_is_refused "a foreign or missing dir is refused"
run_test test_one_bad_dir_refuses_a_good_one "one bad dir refuses a good one"
run_test test_symlinked_repo_dir_is_refused "a symlinked repo dir is refused"
run_test test_stray_attempt_names_are_ignored "stray attempt names are ignored"
run_test test_evidence_changes_nothing "evidence is read-only"
run_test test_reads_the_real_predicate_output "review-convergence.sh output is readable"
run_test test_rebased_link_with_a_changed_diff_needs_a_review "a rebased link whose diff changed needs a review"
run_test test_rebased_link_with_the_same_diff_keeps_its_review "a rebased link with the same diff keeps its review"
run_test test_train_checks_before_its_only_merge "the train checks before its only merge"
run_test test_no_protocol_hands_the_merge_to_the_forge "no protocol hands the merge to the forge"
run_test test_rebase_pushes_are_chained_on_armed "rebase pushes are chained on armed"
run_test test_ship_side_agrees "ship-issue saves the verdict and names the train"

generate_report
