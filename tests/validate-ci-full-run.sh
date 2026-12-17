#!/usr/bin/env bash
# ci-full-run.sh — the merge-queue step's full CI run (#1329).
#
# The merge step trusts this script's exit 0 to mean "the head about to merge
# has a passed FULL run". So the cases below pin every way that could be false:
#
#   - REUSE only when the LATEST run on the SHA passed. An older green run under
#     a newer red one (the narrowed run) is not a full pass;
#   - JOIN an in-flight dispatch rather than start a second one;
#   - DISPATCH on the head branch, then wait on the NEW run's ID. A run that was
#     already there is not the one just requested;
#   - the PIN: a PR head other than --head, a run for another SHA, a dispatch
#     that never appears. None of them may read as a pass;
#   - the BOUND: a run still going at --timeout-min is exit 9, never 0.
#
# `gh`, `date` and `sleep` are stubbed on PATH. The gh stub applies the
# SCRIPT'S OWN --jq expressions with a real jq, so the reductions under test
# are the shipped ones (validate-ci-wait.sh records why a stub-side reduction
# hid a mutation).
#
# Pure bash + jq; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CFR="$REPO_ROOT/plugins/workflow/scripts/ci-full-run.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "ci-full-run.sh (#1329)"

SB="$(command mktemp -d "${TMPDIR:-/tmp}/ci-full-run-test.XXXXXX")"
trap 'command rm -rf "$SB"' EXIT
STUB_BIN="$SB/bin"
command mkdir -p "$STUB_BIN"
REAL_SLEEP="$(command -v sleep)"
JQ="$(command -v jq || true)"

SHA_A="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
SHA_B="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

# gh stub. State lives in $CFR_SB:
#   heads        one "<sha>" per `pr view` call (the last line repeats)
#   runs.json    the workflow's runs on the SHA (JSON array)
#   dispatch     JSON run object that `workflow run` adds to runs.json, one
#                list call late (absent: the dispatch never appears)
#   view.<id>    one JSON object per `run view <id>` call (last repeats)
#   fail.<verb>  present: that gh verb exits 1
#   fail-at.run-list  K: only the Kth `run list` call exits 1 (a transient)
#   hint.<fd>    present: `pr view` prints gh 2.106's `gh event listen` hint
#                block on fd 2 (stderr, as measured on an open PR) or fd 1
# Every call is logged to gh.log.
command cat >"$STUB_BIN/gh" <<'STUB'
#!/usr/bin/env bash
sb="${CFR_SB:?}"
jq="${CFR_JQ:?}"
echo "$*" >>"$sb/gh.log"
verb="$1 $2"
jqx="."
ev=""
prev=""
for a in "$@"; do
    case "$prev" in
        --jq) jqx="$a" ;;
        --event) ev="$a" ;;
    esac
    prev="$a"
done
[ ! -e "$sb/fail.$1-$2" ] || { echo "stub: $verb failed" >&2; exit 1; }
if [ "$verb" = "run list" ] && [ -e "$sb/fail-at.run-list" ]; then
    k="$(cat "$sb/run-list.calls" 2>/dev/null || echo 0)"
    k=$((k + 1))
    echo "$k" >"$sb/run-list.calls"
    [ "$k" -ne "$(cat "$sb/fail-at.run-list")" ] || { echo "stub: run list #$k failed" >&2; exit 1; }
fi
# next_line <file> — consume one line; the last line repeats.
next_line() {
    local n
    n="$(cat "$1.n" 2>/dev/null || echo 1)"
    total="$(wc -l <"$1" | tr -d ' ')"
    [ "$n" -le "$total" ] || n="$total"
    sed -n "${n}p" "$1"
    echo $((n + 1)) >"$1.n"
}
case "$verb" in
    "pr view")
        for fd in 1 2; do
            [ -e "$sb/hint.$fd" ] || continue
            {
                echo "hint: if you need to wait for this pull request to be reviewed, merged, or closed before continuing, use this instead of polling:"
                echo "    gh event listen --resource https://github.com/o/r/pull/7 --event com.github.pull_request.review.submitted.v1,com.github.pull_request.state.changed.v1"
                echo "  - It prints the first event as a JSON line on stdout and exits; run it again to wait for the next one."
                echo "  - Add \`--timeout\` to stop waiting after a while, for example \`--timeout 30m\`; it then exits with status 8."
            } >&"$fd"
        done
        h="$(next_line "$sb/heads")"
        printf '{"headRefOid":"%s","headRefName":"feature/x"}\n' "$h" | "$jq" -r "$jqx"
        ;;
    "run list")
        # A dispatch registers LATE: it joins the list only on the second list
        # call after `workflow run`, as on the real forge.
        if [ -e "$sb/dispatch.pending" ]; then
            if [ -e "$sb/dispatch.seen" ]; then
                "$jq" --slurpfile d "$sb/dispatch" '. + $d' "$sb/runs.json" >"$sb/runs.tmp"
                mv "$sb/runs.tmp" "$sb/runs.json"
                rm -f "$sb/dispatch.pending" "$sb/dispatch.seen"
            else
                : >"$sb/dispatch.seen"
            fi
        fi
        if [ -n "$ev" ]; then
            "$jq" -r --arg ev "$ev" "map(select(.event == \$ev)) | $jqx" "$sb/runs.json"
        else
            "$jq" -r "$jqx" "$sb/runs.json"
        fi
        ;;
    "workflow run")
        [ ! -e "$sb/dispatch" ] || : >"$sb/dispatch.pending"
        ;;
    "run view")
        next_line "$sb/view.$3" | "$jq" -r "$jqx"
        ;;
    *) echo "stub: unexpected gh $*" >&2; exit 1 ;;
esac
STUB

# date: a clock advancing 60 s per call. sleep: instant for the poll and the
# dispatch-registration nap; bounded-run's watcher keeps the real one.
command cat >"$STUB_BIN/date" <<'STUB'
#!/usr/bin/env bash
sb="${CFR_SB:?}"
t="$(cat "$sb/clock" 2>/dev/null || echo 1000000)"
echo "$t"
echo $((t + 60)) >"$sb/clock"
STUB
command cat >"$STUB_BIN/sleep" <<STUB
#!/usr/bin/env bash
case "\$1" in 0 | 5) exit 0 ;; esac
exec "$REAL_SLEEP" "\$@"
STUB
command chmod +x "$STUB_BIN/gh" "$STUB_BIN/date" "$STUB_BIN/sleep"

# run_json <id> <status> <conclusion> <event> <createdAt>
run_json() {
    command printf '{"databaseId":%s,"status":"%s","conclusion":"%s","event":"%s","createdAt":"%s"}' "$@"
}
view_json() { # view_json <status> <conclusion> [sha]
    command printf '{"status":"%s","conclusion":"%s","headSha":"%s"}\n' "$1" "$2" "${3:-$SHA_A}"
}

# reset <runs json array> — fresh state, PR head = SHA_A.
reset() {
    command rm -rf "$SB/state"
    command mkdir -p "$SB/state"
    command printf '%s\n' "$SHA_A" >"$SB/state/heads"
    command printf '%s\n' "$1" >"$SB/state/runs.json"
    : >"$SB/state/gh.log"
}

OUT=""
RC=0
run_cfr() {
    RC=0
    OUT="$(command env -uBASH_ENV CFR_SB="$SB/state" CFR_JQ="$JQ" PATH="$STUB_BIN:$PATH" \
        "$CFR" 7 --head "$SHA_A" --interval 0 --dispatch-wait 10 "$@" 2>&1)" || RC=$?
}
gh_log() { command cat "$SB/state/gh.log"; }

need_jq() {
    [ -n "$JQ" ] && return 0
    skip_test "jq not installed — the gh stub applies ci-full-run.sh's --jq with it"
    return 1
}

NARROWED_RED="$(run_json 100 completed failure pull_request 2026-12-07T10:00:00Z)"

# --- Reuse / join / dispatch -------------------------------------------------------

test_latest_green_run_is_reused() {
    need_jq || return 0
    reset "[$(run_json 101 completed success pull_request 2026-12-07T10:00:00Z)]"
    run_cfr
    assert_exit 0 "$RC" "a head whose latest run passed needs no new run"
    assert_contains "$OUT" "result=pass" "pass"
    assert_contains "$OUT" "source=reused" "reported as reused"
    assert_contains "$OUT" "run_id=101" "naming the run"
    assert_not_contains "$(gh_log)" "workflow run" "nothing was dispatched"
}

test_older_green_under_newer_red_is_not_reused() {
    need_jq || return 0
    reset "[$(run_json 90 completed success pull_request 2026-12-07T09:00:00Z),$NARROWED_RED]"
    command printf '%s\n' "$(run_json 200 queued "" workflow_dispatch 2026-12-07T11:00:00Z)" >"$SB/state/dispatch"
    view_json completed success >"$SB/state/view.200"
    run_cfr
    assert_contains "$OUT" "source=dispatched" "only the LATEST run counts: a newer red run forces a dispatch"
}

test_narrowed_head_dispatches_and_waits_on_the_new_run() {
    need_jq || return 0
    # A dispatch run from an EARLIER attempt is already there and completed, and
    # the new one registers a poll late. So a waiter that took "the newest
    # dispatch run" instead of "a run that was not there before" picks 150 and
    # reports its failure.
    reset "[$(run_json 150 completed failure workflow_dispatch 2026-12-07T09:30:00Z),$NARROWED_RED]"
    command printf '%s\n' "$(run_json 200 queued "" workflow_dispatch 2026-12-07T11:00:00Z)" >"$SB/state/dispatch"
    {
        view_json in_progress ""
        view_json in_progress ""
        view_json completed success
    } >"$SB/state/view.200"
    run_cfr
    assert_exit 0 "$RC" "the dispatched full run passed"
    assert_contains "$OUT" "result=pass" "pass"
    assert_contains "$OUT" "source=dispatched" "reported as dispatched"
    assert_contains "$OUT" "run_id=200" "the verdict is for the NEW run, not the earlier dispatch"
    assert_contains "$OUT" "head=$SHA_A" "the verdict names the head"
    assert_contains "$(gh_log)" "workflow run ci.yml --ref feature/x" "dispatched on the PR's head branch"
    assert_equals "3" "$(command grep -c '^run view 200' "$SB/state/gh.log")" "polled the run until it completed"
}

test_in_flight_dispatch_is_joined() {
    need_jq || return 0
    reset "[$NARROWED_RED,$(run_json 300 in_progress "" workflow_dispatch 2026-12-07T11:00:00Z)]"
    view_json completed success >"$SB/state/view.300"
    run_cfr
    assert_exit 0 "$RC" "the joined run passed"
    assert_contains "$OUT" "source=joined" "reported as joined"
    assert_contains "$OUT" "run_id=300" "the in-flight run"
    assert_not_contains "$(gh_log)" "workflow run" "no second full run was started"
}

test_failed_full_run_is_exit_1() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    command printf '%s\n' "$(run_json 200 queued "" workflow_dispatch 2026-12-07T11:00:00Z)" >"$SB/state/dispatch"
    view_json completed failure >"$SB/state/view.200"
    run_cfr
    assert_exit 1 "$RC" "a failed full run is exit 1"
    assert_contains "$OUT" "result=fail" "result=fail"
    assert_not_contains "$OUT" "result=pass" "never a pass"
}

# --- The pin -----------------------------------------------------------------------

test_moved_head_is_exit_4_without_dispatch() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    command printf '%s\n' "$SHA_B" >"$SB/state/heads"
    run_cfr
    assert_exit 4 "$RC" "a PR head other than --head is exit 4"
    assert_contains "$OUT" "result=head-moved" "result=head-moved"
    assert_not_contains "$(gh_log)" "workflow run" "nothing is dispatched for a commit that will not merge"
}

test_dispatch_that_never_appears_fails_loud() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    run_cfr
    assert_exit 3 "$RC" "a dispatch that never registers is exit 3, never a pass"
    assert_contains "$OUT" "no workflow_dispatch run" "and says so"

    reset "[$NARROWED_RED]"
    command printf '%s\n%s\n' "$SHA_A" "$SHA_B" >"$SB/state/heads"
    run_cfr
    assert_exit 4 "$RC" "a dispatch lost because the branch moved is exit 4"
}

test_run_for_another_sha_fails_loud() {
    need_jq || return 0
    reset "[$NARROWED_RED,$(run_json 300 in_progress "" workflow_dispatch 2026-12-07T11:00:00Z)]"
    view_json completed success "$SHA_B" >"$SB/state/view.300"
    run_cfr
    assert_exit 3 "$RC" "a green run of ANOTHER commit is exit 3"
    assert_not_contains "$OUT" "result=pass" "never a pass"
}

# --- The bound and gh failures ----------------------------------------------------

test_still_running_at_the_bound_is_exit_9() {
    need_jq || return 0
    reset "[$NARROWED_RED,$(run_json 300 in_progress "" workflow_dispatch 2026-12-07T11:00:00Z)]"
    view_json in_progress "" >"$SB/state/view.300"
    run_cfr --timeout-min 3
    assert_exit 9 "$RC" "a run still going at --timeout-min is exit 9"
    assert_contains "$OUT" "result=timeout" "result=timeout"
    assert_contains "$OUT" "run_id=300" "naming the run to rejoin"
    # The stub clock moves 60 s per read, so a 3-min bound allows a handful of
    # polls. A bound that never fired would poll until the clock wrapped past it.
    assert_true "[ \"\$(command grep -c '^run view 300' \"$SB/state/gh.log\")\" -le 5 ]" \
        "the bound fired after a few polls, not eventually"
}

test_gh_failures_are_exit_3() {
    need_jq || return 0
    local verb
    for verb in pr-view run-list workflow-run run-view; do
        reset "[$NARROWED_RED]"
        command printf '%s\n' "$(run_json 200 queued "" workflow_dispatch 2026-12-07T11:00:00Z)" >"$SB/state/dispatch"
        view_json completed success >"$SB/state/view.200"
        : >"$SB/state/fail.$verb"
        run_cfr
        assert_exit 3 "$RC" "a failed gh ${verb/-/ } is exit 3"
        assert_not_contains "$OUT" "result=pass" "gh ${verb/-/ } failing is never a pass"
        # gh's own stderr reaches $GH_ERR and so the exit-3 message. A merged
        # bounded_run relay (#1424) left GH_ERR empty and this diagnostic blank.
        assert_contains "$OUT" "stub: ${verb/-/ } failed" "gh ${verb/-/ } failing: its stderr is in the exit-3 message"
    done
}

# The first listing failing is not the only case. The join listing and the
# post-dispatch poll were each parsed through a here-string, where a failed
# substitution read as "no runs": a transient failure on the join dispatched a
# DUPLICATE of an in-flight run, and one on the poll was silently retried.
# Run-list calls: #1 the reuse listing, #2 the join, #3 the first poll.
test_a_transient_join_or_poll_failure_is_exit_3() {
    need_jq || return 0
    local inflight
    inflight="$(run_json 150 in_progress "" workflow_dispatch 2026-12-07T10:30:00Z)"
    reset "[$NARROWED_RED,$inflight]"
    command printf '2\n' >"$SB/state/fail-at.run-list"
    run_cfr
    assert_exit 3 "$RC" "a transient failure on the join listing is exit 3"
    assert_not_contains "$(gh_log)" "workflow run" "a failed join listing never dispatches a duplicate"

    reset "[$NARROWED_RED]"
    command printf '%s\n' "$(run_json 200 queued "" workflow_dispatch 2026-12-07T11:00:00Z)" >"$SB/state/dispatch"
    view_json completed success >"$SB/state/view.200"
    command printf '3\n' >"$SB/state/fail-at.run-list"
    run_cfr
    assert_exit 3 "$RC" "a transient failure on the dispatch poll is exit 3"
    assert_not_contains "$OUT" "result=pass" "a failed poll listing is never a pass"
}

# gh 2.106 prints a `gh event listen` hint block on `pr view` for an OPEN PR,
# on stderr. bounded_run used to merge stderr into the capture, so the head
# read as `hint:` and every tiered merge died exit 3 (#1424). Two layers fix
# it, so neither iteration alone pins the stream split: current_head's SHA-line
# pick would survive a merged relay. The split is pinned here by
# test_gh_failures_are_exit_3's GH_ERR assertion; these iterations pin that a
# hint on either stream still resolves the head end to end.
test_gh_hint_block_does_not_become_the_head() {
    need_jq || return 0
    local fd
    for fd in 2 1; do
        reset "[$(run_json 101 completed success pull_request 2026-12-07T10:00:00Z)]"
        : >"$SB/state/hint.$fd"
        run_cfr
        assert_exit 0 "$RC" "a hint on fd $fd still resolves the head and reuses its green run"
        assert_contains "$OUT" "result=pass" "hint on fd $fd: pass"
        assert_not_contains "$OUT" "returned no head SHA" "hint on fd $fd: the hint is never parsed as the head"
    done
}

# An answer with no SHA line is a gh failure (exit 3), never a moved branch.
# The post-dispatch read (second half) is the regression test: it used to get
# an empty head and report head-moved (exit 4, "moved to ?"). The pin read
# (first half) is only a lock, since its older is_sha guard says the same
# thing whether or not current_head dies first.
test_a_head_with_no_sha_is_exit_3_never_head_moved() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    command printf 'not-a-sha\n' >"$SB/state/heads"
    run_cfr
    assert_exit 3 "$RC" "the pin read (lock): no SHA line is exit 3"
    assert_contains "$OUT" "returned no head SHA" "the pin read says so"

    reset "[$NARROWED_RED]"
    command printf '%s\nnot-a-sha\n' "$SHA_A" >"$SB/state/heads"
    run_cfr
    assert_exit 3 "$RC" "the post-dispatch read: no SHA line is exit 3, not head-moved"
    assert_not_contains "$OUT" "result=head-moved" "a garbled answer is never reported as a moved branch"
    assert_contains "$OUT" "returned no head SHA" "the post-dispatch read says so"
}

test_usage_errors_exit_2() {
    local rc
    for args in "" "7" "7 --head abc" "7 --head $SHA_A --bogus" "x --head $SHA_A" "7 --head $SHA_A --interval -1"; do
        rc=0
        # shellcheck disable=SC2086  # deliberate word splitting of the case
        "$CFR" $args >/dev/null 2>&1 || rc=$?
        assert_exit 2 "$rc" "usage error: '$args'"
    done
    rc=0
    "$CFR" 7 --head "" >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "an EMPTY --head is a failed substitution, never an unpinned run"
}

run_test test_latest_green_run_is_reused "reuse: a head whose latest run passed dispatches nothing"
run_test test_older_green_under_newer_red_is_not_reused "reuse: an older green run under a newer red one is not reused"
run_test test_narrowed_head_dispatches_and_waits_on_the_new_run "dispatch: on the head branch, waiting on the NEW run's ID"
run_test test_in_flight_dispatch_is_joined "join: an in-flight dispatch is waited on, not duplicated"
run_test test_failed_full_run_is_exit_1 "fail: a failed full run is exit 1"
run_test test_moved_head_is_exit_4_without_dispatch "pin: a moved PR head is exit 4 and dispatches nothing"
run_test test_dispatch_that_never_appears_fails_loud "pin: a dispatch that never appears is exit 3 (4 if the branch moved)"
run_test test_run_for_another_sha_fails_loud "pin: a run for another SHA is exit 3"
run_test test_still_running_at_the_bound_is_exit_9 "bound: still running at --timeout-min is exit 9"
run_test test_gh_failures_are_exit_3 "gh: every failed gh call is exit 3, never a pass"
run_test test_a_transient_join_or_poll_failure_is_exit_3 "gh: a failed join or poll listing is exit 3, not \"no runs\""
run_test test_gh_hint_block_does_not_become_the_head "gh: a gh 2.106 hint block (stderr or stdout) never becomes the head (#1424)"
run_test test_a_head_with_no_sha_is_exit_3_never_head_moved "gh: a head answer with no SHA line is exit 3, never head-moved"
run_test test_usage_errors_exit_2 "usage: malformed invocations exit 2"

generate_report
