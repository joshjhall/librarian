#!/usr/bin/env bash
# ci-full-run.sh — the merge-queue step's full CI run (#1329).
#
# The merge step trusts this script's exit 0 to mean "the head about to merge
# has a passed FULL run that the required check accepts". Since #1456 that run
# is a RE-RUN of the PR's own pull_request run: the ruleset ignored a
# workflow_dispatch run's Merge gate (PR #1454). The cases below pin every way
# exit 0 could be false:
#
#   - REUSE only the LATEST pull_request run, and only when it passed. A green
#     run of another event (the #1454 dispatch) is never reused;
#   - JOIN an in-flight pull_request run rather than start a second one;
#   - RE-RUN a failure whose legs say narrowed, all jobs, and wait until the
#     attempt number moves. A failure whose legs say full is exit 1, whatever
#     the attempt number ("Re-run failed jobs" keeps attempt 2 narrowed);
#   - the PIN: a PR head other than --head, a run for another SHA, no
#     pull_request run at all (exit 6), a re-run that never registers. None may
#     read as a pass;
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

test_suite "ci-full-run.sh (#1329, #1456)"

SB="$(command mktemp -d "${TMPDIR:-/tmp}/ci-full-run-test.XXXXXX")"
trap 'command rm -rf "$SB"' EXIT
STUB_BIN="$SB/bin"
command mkdir -p "$STUB_BIN"
REAL_SLEEP="$(command -v sleep)"
JQ="$(command -v jq || true)"

SHA_A="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
SHA_B="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

# gh stub. State lives in $CFR_SB:
#   heads           one "<sha>" per `pr view` call (the last line repeats)
#   runs.json       the workflow's runs on the SHA (JSON array)
#   runs.next       present: what every listing after the first answers instead
#   runs.late       how many listings runs.next waits for (absent: 1)
#   view.<id>       one JSON object per `run view <id>` call (last repeats)
#   view.<id>.rerun the same, consumed instead once `run rerun <id>` was called
#                   (absent: the re-run never registers, view.<id> keeps going)
#   jobs.<id>       job names for `run view <id> --json jobs`, one per line
#                   (absent: three NARROWED quality-gates legs + Merge gate).
#                   A name after `skipped:` gets that conclusion.
#   raced.<id>      present: `run rerun <id>` is refused because someone else
#                   re-ran it first (the attempt still moves: view.<id>.rerun)
#   fail.<verb>     present: that gh verb exits 1
#   merge           "<mergeable> <mergeStateStatus>" per mergeability read (#1642;
#                   last repeats; absent: MERGEABLE CLEAN; ERR fails the call)
#   hint.<fd>       present: `pr view` prints gh 2.106's `gh event listen` hint
#                   block on fd 2 (stderr, as measured on an open PR) or fd 1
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
        if [[ "$*" == *mergeable* ]]; then
            m="MERGEABLE CLEAN"
            [ ! -e "$sb/merge" ] || m="$(next_line "$sb/merge")"
            [ "$m" != ERR ] || { echo "stub: mergeability failed" >&2; exit 1; }
            printf '{"headRefOid":"%s","mergeable":"%s","mergeStateStatus":"%s"}\n' \
                "$(head -n 1 "$sb/heads")" "${m% *}" "${m#* }" | "$jq" -r "$jqx"
            exit 0
        fi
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
        # The first runs.late listings answered: later ones read runs.next.
        listed="$(cat "$sb/listed" 2>/dev/null || echo 0)"
        late="$(cat "$sb/runs.late" 2>/dev/null || echo 1)"
        [ "$listed" -lt "$late" ] || [ ! -e "$sb/runs.next" ] || mv "$sb/runs.next" "$sb/runs.json"
        echo $((listed + 1)) >"$sb/listed"
        if [ -n "$ev" ]; then
            "$jq" -r --arg ev "$ev" "map(select(.event == \$ev)) | $jqx" "$sb/runs.json"
        else
            "$jq" -r "$jqx" "$sb/runs.json"
        fi
        ;;
    "run rerun")
        : >"$sb/rerun.$3"
        [ ! -e "$sb/raced.$3" ] || { echo "stub: run $3 cannot be rerun; it is already running" >&2; exit 1; }
        ;;
    "run view")
        if [[ "$*" == *"--json jobs"* ]]; then
            {
                if [ -e "$sb/jobs.$3" ]; then
                    cat "$sb/jobs.$3"
                else
                    for sh in 10-portability 20-golem 30-scanners; do
                        echo "Skill/agent quality gates ($sh, narrowed)"
                    done
                    echo "Merge gate"
                fi
            } | "$jq" -R 'if startswith("skipped:") then {name: .[8:], conclusion: "skipped"}
                else {name: ., conclusion: "success"} end' |
                "$jq" -rs "{jobs: .} | $jqx"
            exit 0
        fi
        f="$sb/view.$3"
        [ ! -e "$sb/rerun.$3" ] || [ ! -e "$f.rerun" ] || f="$f.rerun"
        next_line "$f" | "$jq" -r "$jqx"
        ;;
    *) echo "stub: unexpected gh $*" >&2; exit 1 ;;
esac
STUB

# date: a clock advancing 60 s per call. sleep: instant for the poll and the
# re-run-registration nap, and logged to gh.log so a test can pin where one
# falls; bounded-run's watcher keeps the real one.
command cat >"$STUB_BIN/date" <<'STUB'
#!/usr/bin/env bash
sb="${CFR_SB:?}"
t="$(cat "$sb/clock" 2>/dev/null || echo 1000000)"
echo "$t"
echo $((t + 60)) >"$sb/clock"
STUB
command cat >"$STUB_BIN/sleep" <<STUB
#!/usr/bin/env bash
case "\$1" in 0 | 5) echo "sleep \$1" >>"\${CFR_SB:?}/gh.log"; exit 0 ;; esac
exec "$REAL_SLEEP" "\$@"
STUB
command chmod +x "$STUB_BIN/gh" "$STUB_BIN/date" "$STUB_BIN/sleep"

# run_json <id> <status> <conclusion> <event> <createdAt>
run_json() {
    command printf '{"databaseId":%s,"status":"%s","conclusion":"%s","event":"%s","createdAt":"%s"}' "$@"
}
view_json() { # view_json <status> <conclusion> [attempt] [sha]
    command printf '{"status":"%s","conclusion":"%s","headSha":"%s","attempt":%s}\n' \
        "$1" "$2" "${4:-$SHA_A}" "${3:-1}"
}

# reset <runs json array> — fresh state, PR head = SHA_A.
reset() {
    command rm -rf "$SB/state"
    command mkdir -p "$SB/state"
    command printf '%s\n' "$SHA_A" >"$SB/state/heads"
    command printf '%s\n' "$1" >"$SB/state/runs.json"
    : >"$SB/state/gh.log"
}

# STDOUT alone is what a piped caller receives; OUT adds stderr.
OUT=""
STDOUT=""
RC=0
run_cfr() {
    RC=0
    STDOUT="$(command env -uBASH_ENV CFR_SB="$SB/state" CFR_JQ="$JQ" PATH="$STUB_BIN:$PATH" \
        "$CFR" 7 --head "$SHA_A" --workflow ci.yml --interval 0 --rerun-wait 10 "$@" 2>"$SB/stderr")" || RC=$?
    OUT="$STDOUT"$'\n'"$(command cat "$SB/stderr")"
}
gh_log() { command cat "$SB/state/gh.log"; }

need_jq() {
    [ -n "$JQ" ] && return 0
    skip_test "jq not installed — the gh stub applies ci-full-run.sh's --jq with it"
    return 1
}

# legs <id> <mode> — the run's job names, every quality-gates leg in <mode>
# ("" = select reported no mode, ci.yml's 'no-mode').
legs() {
    local sh
    : >"$SB/state/jobs.$1"
    for sh in 10-portability 20-golem 30-scanners; do
        command printf 'Skill/agent quality gates (%s, %s)\n' "$sh" "${2:-no-mode}" >>"$SB/state/jobs.$1"
    done
    command printf 'Merge gate\n' >>"$SB/state/jobs.$1"
}

# The PR's own run, narrowed and therefore red, on attempt 1.
NARROWED_RED="$(run_json 100 completed failure pull_request 2026-12-07T10:00:00Z)"
# narrowed_then <view lines after the re-run...> — run 100 failed on attempt 1;
# once re-run, its views come from the arguments.
narrowed_then() {
    reset "[$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    : >"$SB/state/view.100.rerun"
    local l
    for l in "$@"; do command printf '%s\n' "$l" >>"$SB/state/view.100.rerun"; done
}

# --- Reuse / join / re-run ---------------------------------------------------------

test_latest_green_run_is_reused() {
    need_jq || return 0
    reset "[$(run_json 101 completed success pull_request 2026-12-07T10:00:00Z)]"
    view_json completed success >"$SB/state/view.101"
    run_cfr
    assert_exit 0 "$RC" "a head whose latest pull_request run passed needs no new run"
    assert_contains "$OUT" "result=pass" "pass"
    assert_contains "$OUT" "source=reused" "reported as reused"
    assert_contains "$OUT" "run_id=101" "naming the run"
    assert_not_contains "$(gh_log)" "run rerun" "nothing was re-run"
}

# The #1454 regression. A NEWER green workflow_dispatch run sat beside the red
# narrowed pull_request run, and the ruleset still refused the merge. Reusing
# it would report a pass the forge then rejects.
test_green_dispatch_run_is_not_reused() {
    need_jq || return 0
    reset "[$NARROWED_RED,$(run_json 200 completed success workflow_dispatch 2026-12-07T11:00:00Z)]"
    view_json completed failure 1 >"$SB/state/view.100"
    {
        view_json queued "" 2
        view_json completed success 2
    } >"$SB/state/view.100.rerun"
    run_cfr
    assert_exit 0 "$RC" "the re-run passed"
    assert_not_contains "$OUT" "run_id=200" "a green DISPATCH run is never the verdict (#1454)"
    assert_contains "$OUT" "source=rerun" "the PR's own run was re-run instead"
    assert_not_contains "$(gh_log)" "workflow run" "nothing is dispatched: the ruleset ignores a dispatch"
}

test_older_green_under_newer_red_is_not_reused() {
    need_jq || return 0
    reset "[$(run_json 90 completed success pull_request 2026-12-07T09:00:00Z),$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    view_json completed success 2 >"$SB/state/view.100.rerun"
    run_cfr
    assert_contains "$OUT" "source=rerun" "only the LATEST pull_request run counts: a newer red run is re-run"
    assert_contains "$OUT" "run_id=100" "the run re-run is the latest one"
}

test_narrowed_head_reruns_and_waits_on_the_new_attempt() {
    need_jq || return 0
    # The first TWO post-rerun views still show attempt 1: the re-run has not
    # registered yet. A waiter that read "completed" there would report attempt
    # 1's narrowed failure. Two, because the registration wait itself consumes
    # one before it compares attempts; a waiter that skipped the comparison
    # would read the second.
    narrowed_then "$(view_json completed failure 1)" "$(view_json completed failure 1)" "$(view_json queued "" 2)" \
        "$(view_json in_progress "" 2)" "$(view_json completed success 2)"
    run_cfr
    assert_exit 0 "$RC" "the re-run full attempt passed"
    assert_contains "$OUT" "result=pass" "pass"
    assert_contains "$OUT" "source=rerun" "reported as a re-run"
    assert_contains "$OUT" "run_id=100" "the verdict is for the PR's own run"
    assert_contains "$OUT" "head=$SHA_A" "the verdict names the head"
    assert_contains "$(gh_log)" "run rerun 100" "re-ran the PR's own run"
    assert_not_contains "$(gh_log)" "--failed" "ALL jobs: select must run again to go full"
}

test_failed_rerun_is_exit_1() {
    need_jq || return 0
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json completed failure 2)"
    run_cfr
    assert_exit 1 "$RC" "a failed full re-run is exit 1"
    assert_contains "$OUT" "result=fail" "result=fail"
    assert_not_contains "$OUT" "result=pass" "never a pass"
}

test_failed_full_attempt_is_exit_1_without_rerun() {
    need_jq || return 0
    local att
    # Attempt 2 of an all-jobs re-run, and attempt 1 of a run that was full
    # from the start (the label at push, tiering off): both really failed.
    for att in 2 1; do
        reset "[$NARROWED_RED]"
        view_json completed failure "$att" >"$SB/state/view.100"
        legs 100 full
        run_cfr
        assert_exit 1 "$RC" "attempt $att, full legs: a real failure is exit 1"
        assert_contains "$OUT" "result=fail" "attempt $att: result=fail"
        assert_contains "$OUT" "source=existing" "attempt $att: named as the existing run, not 'reused'"
        assert_not_contains "$(gh_log)" "run rerun" "attempt $att: a full failure is never re-run (flake-masking, cost)"
    done
}

# "Re-run failed jobs" reuses select's attempt-1 output: the attempt reads 2,
# but the legs ran narrowed and the gate is still red. That is not a full run.
test_failed_jobs_only_rerun_is_rerun_in_full() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    view_json completed failure 2 >"$SB/state/view.100"
    view_json completed success 3 >"$SB/state/view.100.rerun"
    legs 100 narrowed
    run_cfr
    assert_exit 0 "$RC" "a narrowed attempt 2 is re-run, all jobs, and passes"
    assert_contains "$OUT" "source=rerun" "reported as a re-run"
    assert_contains "$(gh_log)" "run rerun 100" "re-ran it"
}

test_unknown_mode_gets_one_rerun() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    view_json completed success 2 >"$SB/state/view.100.rerun"
    legs 100 ""
    run_cfr
    assert_exit 0 "$RC" "attempt 1 with no readable mode gets one re-run"
    assert_contains "$(gh_log)" "run rerun 100" "re-ran it"

    reset "[$NARROWED_RED]"
    view_json completed failure 2 >"$SB/state/view.100"
    : >"$SB/state/jobs.100"
    run_cfr
    assert_exit 1 "$RC" "attempt 2 with no readable mode is a failure, so invocations never loop"
    assert_not_contains "$(gh_log)" "run rerun" "no further re-run"
}

# run_mode reads EVERY leg, not the first or last: one narrowed leg makes the
# run narrowed, and one leg with no mode makes it unknown even beside full ones.
test_mixed_legs_are_classified_by_every_leg() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    view_json completed failure 2 >"$SB/state/view.100"
    view_json completed success 3 >"$SB/state/view.100.rerun"
    command printf '%s\n' "Skill/agent quality gates (10-portability, full)" \
        "Skill/agent quality gates (20-golem, full)" "Skill/agent quality gates (30-scanners, narrowed)" \
        "Merge gate" >"$SB/state/jobs.100"
    run_cfr
    assert_contains "$(gh_log)" "run rerun 100" "full, full, narrowed (last) is narrowed: re-run"

    reset "[$NARROWED_RED]"
    view_json completed failure 2 >"$SB/state/view.100"
    command printf '%s\n' "Skill/agent quality gates (10-portability, narrowed)" \
        "Skill/agent quality gates (20-golem, full)" "Merge gate" >"$SB/state/jobs.100"
    view_json completed success 3 >"$SB/state/view.100.rerun"
    run_cfr
    assert_contains "$(gh_log)" "run rerun 100" "narrowed (first), full is narrowed: re-run"

    reset "[$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    view_json completed success 2 >"$SB/state/view.100.rerun"
    command printf '%s\n' "Skill/agent quality gates (10-portability, full)" \
        "Skill/agent quality gates (20-golem, no-mode)" "Merge gate" >"$SB/state/jobs.100"
    run_cfr
    assert_contains "$(gh_log)" "run rerun 100" "full beside no-mode is unknown, not full: one re-run on attempt 1"

    # A narrowed leg AFTER an unreadable one still wins, as in the label
    # workflow's jq: on attempt 2 an unknown run is a failure, a narrowed one
    # is re-run. A leg with no ", mode" at all is unreadable, never skipped.
    reset "[$NARROWED_RED]"
    view_json completed failure 2 >"$SB/state/view.100"
    view_json completed success 3 >"$SB/state/view.100.rerun"
    command printf '%s\n' "Skill/agent quality gates (10-portability, no-mode)" \
        "Skill/agent quality gates (20-golem, narrowed)" "Merge gate" >"$SB/state/jobs.100"
    run_cfr
    assert_contains "$(gh_log)" "run rerun 100" "unreadable then narrowed is narrowed (parity with the label jq)"

    reset "[$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    view_json completed success 2 >"$SB/state/view.100.rerun"
    command printf '%s\n' "Skill/agent quality gates (10-portability)" \
        "Skill/agent quality gates (20-golem, full)" "Merge gate" >"$SB/state/jobs.100"
    run_cfr
    assert_contains "$(gh_log)" "run rerun 100" "a leg with no ', mode' beside full is unknown, not skipped: one re-run on attempt 1"
}

# #1606. On attempt 2 on purpose: "Re-run failed jobs" keeps a prepush run's
# skipped legs, and an unknown mode there would read as a real full failure.
test_prepush_run_is_rerun_in_full() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    view_json completed failure 2 >"$SB/state/view.100"
    view_json completed success 3 >"$SB/state/view.100.rerun"
    command printf '%s\n' "Pre-push pass reused (prepush)" \
        'skipped:Skill/agent quality gates (${{ matrix.shard }}, full)' "Merge gate" >"$SB/state/jobs.100"
    run_cfr
    assert_exit 0 "$RC" "a prepush attempt 2 is re-run in full and passes"
    assert_contains "$(gh_log)" "run rerun 100" "re-ran it"

    # On every other run the same job is listed as skipped, and says nothing.
    reset "[$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    legs 100 full
    command printf 'skipped:Pre-push pass reused (prepush)\n' >>"$SB/state/jobs.100"
    run_cfr
    assert_exit 1 "$RC" "a full failure with that job SKIPPED is still a real failure"
    assert_not_contains "$(gh_log)" "run rerun" "and is not re-run"
}

# The label workflow and this script can both re-run the same run. The loser's
# refusal is fine once the attempt has moved: it joins that attempt.
test_lost_rerun_race_joins_the_new_attempt() {
    need_jq || return 0
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json completed success 2)"
    : >"$SB/state/raced.100"
    run_cfr
    assert_exit 0 "$RC" "a re-run refused because someone else re-ran it joins their attempt"
    assert_contains "$OUT" "already re-run" "and says so"
    assert_contains "$OUT" "result=pass" "pass"
}

test_in_flight_run_is_joined() {
    need_jq || return 0
    reset "[$(run_json 300 in_progress "" pull_request 2026-12-07T11:00:00Z)]"
    {
        view_json in_progress "" 2
        view_json completed success 2
    } >"$SB/state/view.300"
    run_cfr
    assert_exit 0 "$RC" "the joined run passed"
    assert_contains "$OUT" "source=joined" "reported as joined"
    assert_contains "$OUT" "run_id=300" "the in-flight run"
    assert_not_contains "$(gh_log)" "run rerun" "no second full run was started"
}

test_joined_attempt_1_failure_is_rerun() {
    need_jq || return 0
    reset "[$(run_json 300 in_progress "" pull_request 2026-12-07T11:00:00Z)]"
    {
        view_json in_progress "" 1
        view_json completed failure 1
    } >"$SB/state/view.300"
    view_json completed success 2 >"$SB/state/view.300.rerun"
    run_cfr
    assert_exit 0 "$RC" "a joined narrowed run that failed is re-run full"
    assert_contains "$OUT" "source=rerun" "reported as a re-run"
    assert_contains "$(gh_log)" "run rerun 300" "the joined run was re-run"
}

# --- The pin -----------------------------------------------------------------------

test_moved_head_is_exit_4_without_rerun() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    command printf '%s\n' "$SHA_B" >"$SB/state/heads"
    run_cfr
    assert_exit 4 "$RC" "a PR head other than --head is exit 4"
    assert_contains "$OUT" "result=head-moved" "result=head-moved"
    assert_not_contains "$(gh_log)" "run rerun" "nothing is re-run for a commit that will not merge"
}

test_no_pull_request_run_fails_loud() {
    need_jq || return 0
    reset "[$(run_json 200 completed success workflow_dispatch 2026-12-07T11:00:00Z)]"
    run_cfr
    assert_exit 6 "$RC" "no pull_request run on the head is exit 6, never a pass"
    assert_contains "$OUT" "no pull_request run" "and says so"
    # A caller that lost the exit code to a pipe still reads this line (#1626).
    assert_contains "$STDOUT" "result=no-run" "on stdout too"
    assert_not_contains "$OUT" "run_id=" "and names no run"
}

# The #1625 shape: mergeable, but asked before GitHub created the run (#1626).
test_late_run_is_waited_for() {
    need_jq || return 0
    reset "[]"
    echo 3 >"$SB/state/runs.late"
    command printf '[%s]\n' "$(run_json 300 in_progress "" pull_request 2026-12-07T11:00:00Z)" >"$SB/state/runs.next"
    {
        view_json in_progress "" 1
        view_json completed success 1
    } >"$SB/state/view.300"
    run_cfr --rerun-wait 600
    assert_exit 0 "$RC" "a run registered on the 4th listing is followed to its pass"
    assert_contains "$OUT" "source=joined" "it was still running, so joined"
    assert_contains "$OUT" "run_id=300" "naming it"
    assert_equals "4" "$(gh_log | command grep -c '^run list')" "listed until it appeared, no more"
    # It never appears: the wait ends at the bound.
    reset "[]"
    run_cfr --rerun-wait 240
    assert_exit 6 "$RC" "a run that never registers is exit 6"
    # The date stub adds 60s per call: 240s is 3 polls after the first listing.
    assert_equals "4" "$(gh_log | command grep -c '^run list')" "the wait is bounded by elapsed time"
    # A later listing that fails (not JSON, so the stub's jq exits non-zero).
    reset "[]"
    echo "not json" >"$SB/state/runs.next"
    run_cfr --rerun-wait 240
    assert_exit 3 "$RC" "a gh failure while waiting is exit 3, not the retryable no-run"
    assert_not_contains "$OUT" "result=" "and gives no verdict"
    # One CONFLICTING read leaves a found run unconfirmed: ask again first.
    reset "[]"
    command printf '%s\n' "MERGEABLE CLEAN" "CONFLICTING DIRTY" >"$SB/state/merge"
    command printf '[%s]\n' "$(run_json 300 completed success pull_request 2026-12-07T11:00:00Z)" >"$SB/state/runs.next"
    view_json completed success 1 >"$SB/state/view.300"
    run_cfr --rerun-wait 240
    assert_exit 5 "$RC" "a conflict seen while waiting is confirmed before a late run is accepted"
}

test_rerun_that_never_registers_fails_loud() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    run_cfr
    assert_exit 3 "$RC" "a re-run whose attempt never moves is exit 3"
    assert_contains "$OUT" "attempt was still 1" "and says so"
    assert_not_contains "$OUT" "result=fail" "attempt 1's narrowed failure is never reported as the full verdict"
}

test_run_for_another_sha_fails_loud() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    view_json completed success 1 "$SHA_B" >"$SB/state/view.100"
    run_cfr
    assert_exit 3 "$RC" "a green run of ANOTHER commit is exit 3"
    assert_not_contains "$OUT" "result=pass" "never a pass"
}

# --- A PR that conflicts with its base (#1642) --------------------------------------

# reads_and_sleeps — the mergeability reads and the script's own sleeps, in call
# order: "read,sleep 5,read,".
reads_and_sleeps() {
    gh_log | command sed -n -e 's/.*mergeable.*/read/p' -e '/^sleep /p' | command tr '\n' ','
}

test_conflicting_pr_is_exit_5() {
    need_jq || return 0
    # The #1633 shape: a conflicting PR gets no pull_request run at all.
    reset "[]"
    command printf 'CONFLICTING DIRTY\n' >"$SB/state/merge"
    run_cfr
    assert_exit 5 "$RC" "no run, CONFLICTING: exit 5, not the no-run exit 6"
    assert_contains "$OUT" "result=conflict" "result=conflict"
    assert_contains "$OUT" "conflicts with base; no CI will run; rebase" "the message names the next action"
    # A narrowed run from before the conflict is not re-run for nothing.
    narrowed_then "$(view_json completed success 2)"
    command printf 'CONFLICTING DIRTY\n' >"$SB/state/merge"
    run_cfr
    assert_exit 5 "$RC" "an existing narrowed run, CONFLICTING: exit 5"
    assert_not_contains "$(gh_log)" "run rerun" "nothing was re-run"
    # Without --repo the read asks about the same PR number in the cwd's repo.
    reset "[]"
    command printf 'CONFLICTING DIRTY\n' >"$SB/state/merge"
    run_cfr --repo o/r
    assert_exit 5 "$RC" "--repo: exit 5"
    assert_equals "2" "$(gh_log | command grep -c -- '--repo o/r .*mergeable' || true)" "--repo reaches both mergeability reads"
    # Back to back, both reads could return the same stale pre-rebase answer.
    reset "[]"
    command printf 'CONFLICTING DIRTY\n' >"$SB/state/merge"
    run_cfr --interval 5
    assert_exit 5 "$RC" "spaced reads: exit 5"
    assert_equals "read,sleep 5,read," \
        "$(reads_and_sleeps)" \
        "the confirming read waits one poll interval"
}

test_conflict_while_waiting_is_exit_5() {
    need_jq || return 0
    # Read 1 (after the pin) is clear; the base moves during the wait.
    reset "[$(run_json 300 in_progress "" pull_request 2026-12-07T11:00:00Z)]"
    view_json in_progress "" 1 >"$SB/state/view.300"
    command printf '%s\n' "MERGEABLE CLEAN" "CONFLICTING DIRTY" >"$SB/state/merge"
    run_cfr
    assert_exit 5 "$RC" "join: a conflict appearing mid-wait is exit 5"
    assert_contains "$OUT" "run_id=300" "join: naming the run"
    narrowed_then "$(view_json in_progress "" 2)"
    command printf '%s\n' "MERGEABLE CLEAN" "CONFLICTING DIRTY" >"$SB/state/merge"
    run_cfr
    assert_exit 5 "$RC" "re-run: a conflict appearing mid-wait is exit 5"
    assert_contains "$OUT" "source=rerun" "re-run: from the re-run wait"
}

# One first seen just before the timeout has no next poll to confirm it.
test_conflict_at_the_timeout_is_confirmed() {
    need_jq || return 0
    local src n i last
    for src in joined rerun; do
        for last in none "CONFLICTING DIRTY" "MERGEABLE CLEAN"; do
            if [ "$src" = joined ]; then
                reset "[$(run_json 300 in_progress "" pull_request 2026-12-07T11:00:00Z)]"
                view_json in_progress "" 1 >"$SB/state/view.300"
            else
                narrowed_then "$(view_json in_progress "" 2)"
            fi
            if [ "$last" = none ]; then
                # How many reads fit in the bound.
                command printf 'UNKNOWN UNKNOWN\n' >"$SB/state/merge"
                run_cfr --timeout-min 10
                assert_exit 9 "$RC" "$src: UNKNOWN runs to the timeout"
                n="$(gh_log | command grep -c mergeable)"
                continue
            fi
            : >"$SB/state/merge"
            for ((i = 1; i < n; i++)); do command printf 'UNKNOWN UNKNOWN\n' >>"$SB/state/merge"; done
            command printf '%s\n' "CONFLICTING DIRTY" "$last" >>"$SB/state/merge"
            run_cfr --timeout-min 10
            if [ "$last" = "MERGEABLE CLEAN" ]; then
                assert_exit 9 "$RC" "$src: a last CONFLICTING not repeated is still the timeout"
            else
                assert_exit 5 "$RC" "$src: CONFLICTING on the last read is confirmed, exit 5"
                assert_contains "$OUT" "source=$src" "$src: reported from that wait"
            fi
            assert_equals "$((n + 1))" "$(gh_log | command grep -c mergeable)" "$src, then $last: one extra read"
        done
    done
}

test_unknown_mergeability_is_not_a_conflict() {
    need_jq || return 0
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json completed success 2)"
    command printf 'UNKNOWN UNKNOWN\n' >"$SB/state/merge"
    run_cfr
    assert_exit 0 "$RC" "UNKNOWN throughout: the full run still decides"
    # With no run, UNKNOWN gets time to settle before the no-run exit 6...
    reset "[]"
    command printf '%s\n' "UNKNOWN UNKNOWN" "CONFLICTING DIRTY" >"$SB/state/merge"
    run_cfr --rerun-wait 240
    assert_exit 5 "$RC" "no run, UNKNOWN settling into CONFLICTING: exit 5"
    assert_equals "read,sleep 5,read,sleep 5,read," "$(reads_and_sleeps)" "every settling read is spaced from the one before"
    # ...which one failed read does not cut short...
    reset "[]"
    command printf '%s\n' "UNKNOWN UNKNOWN" ERR "CONFLICTING DIRTY" >"$SB/state/merge"
    run_cfr --rerun-wait 240
    assert_exit 5 "$RC" "no run, a failed read while settling: still exit 5"
    # ...and a run that registered meanwhile is found, not reported missing...
    reset "[]"
    command printf '%s\n' "UNKNOWN UNKNOWN" "MERGEABLE CLEAN" >"$SB/state/merge"
    command printf '[%s]\n' "$(run_json 300 completed success pull_request 2026-12-07T11:00:00Z)" >"$SB/state/runs.next"
    view_json completed success 2 >"$SB/state/view.300"
    run_cfr --rerun-wait 240
    assert_exit 0 "$RC" "no run, then one registered while settling: its verdict counts"
    assert_contains "$OUT" "run_id=300" "naming that run"
    # ...also when mergeability was clear from the start, so nothing settled...
    reset "[]"
    command printf '[%s]\n' "$(run_json 300 completed success pull_request 2026-12-07T11:00:00Z)" >"$SB/state/runs.next"
    view_json completed success 2 >"$SB/state/view.300"
    run_cfr --rerun-wait 240
    assert_exit 0 "$RC" "no run, MERGEABLE, then one registered: its verdict counts"
    assert_contains "$OUT" "run_id=300" "naming the run that registered between the two listings"
    # ...and when it never becomes clear: only a conflict holds a found run back...
    local word
    for word in "UNKNOWN UNKNOWN" ERR; do
        reset "[]"
        command printf '%s\n' "$word" >"$SB/state/merge"
        command printf '[%s]\n' "$(run_json 300 completed success pull_request 2026-12-07T11:00:00Z)" >"$SB/state/runs.next"
        view_json completed success 2 >"$SB/state/view.300"
        run_cfr --rerun-wait 240
        assert_exit 0 "$RC" "no run, mergeability $word throughout, then one registered: its verdict counts"
        assert_contains "$OUT" "run_id=300" "naming that run ($word)"
    done
    # ...and that time is bounded.
    reset "[]"
    command printf 'UNKNOWN UNKNOWN\n' >"$SB/state/merge"
    run_cfr --rerun-wait 240
    assert_exit 6 "$RC" "no run, UNKNOWN forever: still exit 6"
    # The date stub adds 60s per call: 240s is 3 polls after the first read.
    # Counting only the 5s sleeps would make it 48.
    assert_equals "4" "$(gh_log | command grep -c mergeable)" "the bound is elapsed time, not summed sleeps"
    # A conflict first seen on the last read in bounds gets its confirming read.
    reset "[]"
    command printf '%s\n' "UNKNOWN UNKNOWN" "UNKNOWN UNKNOWN" "UNKNOWN UNKNOWN" "CONFLICTING DIRTY" >"$SB/state/merge"
    run_cfr --rerun-wait 240
    assert_exit 5 "$RC" "no run, CONFLICTING on the last read in bounds: confirmed, exit 5"
    # Only a conflict earns that read, so a retracted one still ends the wait.
    reset "[]"
    command printf '%s\n' "UNKNOWN UNKNOWN" "UNKNOWN UNKNOWN" "UNKNOWN UNKNOWN" "CONFLICTING DIRTY" "UNKNOWN UNKNOWN" >"$SB/state/merge"
    run_cfr --rerun-wait 240
    assert_exit 6 "$RC" "no run, that CONFLICTING not repeated: exit 6"
    assert_equals "5" "$(gh_log | command grep -c mergeable)" "one read past the bound, no more"
    # One conflicting read that does not repeat is a stale answer.
    narrowed_then "$(view_json completed success 2)"
    command printf '%s\n' "CONFLICTING DIRTY" "MERGEABLE CLEAN" >"$SB/state/merge"
    run_cfr
    assert_exit 0 "$RC" "a single CONFLICTING read does not end the run"
}

test_unreadable_mergeability_does_not_end_the_run() {
    need_jq || return 0
    narrowed_then "$(view_json in_progress "" 2)" "$(view_json completed success 2)"
    command printf 'ERR\n' >"$SB/state/merge"
    run_cfr
    assert_exit 0 "$RC" "an unreadable mergeability leaves the verdict to the run"
    assert_equals "1" "$(command grep -c 'could not read whether' <<<"$OUT" || true)" "and is noted once"
}

# --- The bound and gh failures ----------------------------------------------------

test_still_running_at_the_bound_is_exit_9() {
    need_jq || return 0
    local mode
    for mode in join rerun; do
        if [ "$mode" = join ]; then
            reset "[$(run_json 300 in_progress "" pull_request 2026-12-07T11:00:00Z)]"
            view_json in_progress "" 1 >"$SB/state/view.300"
        else
            reset "[$(run_json 300 completed failure pull_request 2026-12-07T11:00:00Z)]"
            view_json completed failure 1 >"$SB/state/view.300"
            view_json in_progress "" 2 >"$SB/state/view.300.rerun"
        fi
        run_cfr --timeout-min 3
        assert_exit 9 "$RC" "$mode: a run still going at --timeout-min is exit 9"
        assert_contains "$OUT" "result=timeout" "$mode: result=timeout"
        assert_contains "$OUT" "run_id=300" "$mode: naming the run to rejoin"
        # The stub clock moves 60 s per read, so a 3-min bound allows a handful
        # of polls. A bound that never fired would poll until the clock wrapped.
        assert_true "[ \"\$(command grep -c '^run view 300' \"$SB/state/gh.log\")\" -le 6 ]" \
            "$mode: the bound fired after a few polls, not eventually"
    done
}

test_gh_failures_are_exit_3() {
    need_jq || return 0
    local verb
    for verb in pr-view run-list run-view run-rerun; do
        narrowed_then "$(view_json completed success 2)"
        : >"$SB/state/fail.$verb"
        run_cfr
        assert_exit 3 "$RC" "a failed gh ${verb/-/ } is exit 3"
        assert_not_contains "$OUT" "result=pass" "gh ${verb/-/ } failing is never a pass"
        # gh's own stderr reaches $GH_ERR and so the exit-3 message. A merged
        # bounded_run relay (#1424) left GH_ERR empty and this diagnostic blank.
        assert_contains "$OUT" "stub: ${verb/-/ } failed" "gh ${verb/-/ } failing: its stderr is in the exit-3 message"
    done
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
        view_json completed success >"$SB/state/view.101"
        : >"$SB/state/hint.$fd"
        run_cfr
        assert_exit 0 "$RC" "a hint on fd $fd still resolves the head and reuses its green run"
        assert_contains "$OUT" "result=pass" "hint on fd $fd: pass"
        assert_not_contains "$OUT" "returned no head SHA" "hint on fd $fd: the hint is never parsed as the head"
    done
}

# An answer with no SHA line is a gh failure (exit 3), never a moved branch.
test_a_head_with_no_sha_is_exit_3_never_head_moved() {
    need_jq || return 0
    reset "[$NARROWED_RED]"
    command printf 'not-a-sha\n' >"$SB/state/heads"
    run_cfr
    assert_exit 3 "$RC" "no SHA line is exit 3"
    assert_not_contains "$OUT" "result=head-moved" "a garbled answer is never reported as a moved branch"
    assert_contains "$OUT" "returned no head SHA" "and says so"
}

test_usage_errors_exit_2() {
    local rc
    for args in "" "7" "7 --head abc" "7 --head $SHA_A --bogus" "x --head $SHA_A" "7 --head $SHA_A --interval -1" "7 --head $SHA_A --rerun-wait x" "7 --head $SHA_A --dispatch-wait 5"; do
        rc=0
        # shellcheck disable=SC2086  # deliberate word splitting of the case
        "$CFR" $args --workflow ci.yml >/dev/null 2>&1 || rc=$?
        assert_exit 2 "$rc" "usage error: '$args'"
    done
    rc=0
    "$CFR" 7 --head "" --workflow ci.yml >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "an EMPTY --head is a failed substitution, never an unpinned run"
    local name out
    for name in 'x;id;.yml' '../x.yml' '-x.yml' 'a b.yml' 'Full CI' ci.txt; do
        rc=0
        out="$("$CFR" 7 --head "$SHA_A" --workflow "$name" 2>&1)" || rc=$?
        assert_exit 2 "$rc" "refused workflow name: '$name'"
        assert_contains "$out" "the workflow must" "and says why: '$name'"
    done
    for name in --base --workflow; do
        rc=0
        "$CFR" 7 --head "$SHA_A" "$name" "" >/dev/null 2>&1 || rc=$?
        assert_exit 2 "$rc" "an empty $name"
    done
    rc=0
    "$CFR" 7 --head "$SHA_A" --base --output=x >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "a git option passed as --base"
    rc=0
    "$CFR" 7 --head "$SHA_A" --base main --workflow ci.yml >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "--base with --workflow"
    rc=0
    out="$("$CFR" 7 --head "$SHA_A" 2>&1)" || rc=$?
    assert_exit 2 "$rc" "neither --base nor --workflow: never a silent ci.yml"
    assert_contains "$out" "pass --base" "and says what is missing"
}

# --- Which workflow is the full run (#1618) ----------------------------------------
GIT_SCRUB=(GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY)
g() {
    command env "${GIT_SCRUB[@]/#/-u}" git -C "$SB/repo" -c user.name=t -c user.email=t@t \
        -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}
# commit_config <text|-> — a commit whose .claude/ci-tiering.yml is <text>
# ("-": no such file). Sets SHA.
commit_config() {
    if [ "$1" = - ]; then
        command rm -rf "$SB/repo/.claude"
    else
        command mkdir -p "$SB/repo/.claude"
        command printf '%s\n' "$1" >"$SB/repo/.claude/ci-tiering.yml"
    fi
    g add -A
    g commit -q --allow-empty -m "$1"
    SHA="$(g rev-parse HEAD)"
}
# run_in_repo <head> [flag...] — like run_cfr, from the sandbox repo, with a
# green run on <head> so the listing call shows which workflow was asked for.
RUN_DIR="$SB/repo"
run_in_repo() {
    local h="$1"
    shift
    reset "[$(run_json 101 completed success pull_request 2026-12-07T10:00:00Z)]"
    command printf '%s\n' "$h" >"$SB/state/heads"
    view_json completed success 1 "$h" >"$SB/state/view.101"
    # NO_CI_YML: the repo has no such workflow, so gh cannot list its runs.
    [ -z "${NO_CI_YML:-}" ] || : >"$SB/state/fail.run-list"
    RC=0
    OUT="$(cd "$RUN_DIR" && command env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV CFR_SB="$SB/state" CFR_JQ="$JQ" \
        PATH="$STUB_BIN:$PATH" "$CFR" 7 --head "$h" --interval 0 "$@" 2>&1)" || RC=$?
}
asked_for() { command sed -n 's/^run list --workflow \(.*\) --commit .*/\1/p' "$SB/state/gh.log"; }

test_workflow_is_read_from_the_base_only() {
    need_jq || return 0
    local SHA none base head base_no_key
    command rm -rf "$SB/repo"
    command env "${GIT_SCRUB[@]/#/-u}" git init -q "$SB/repo"
    commit_config -
    none="$SHA"
    commit_config 'full_run_workflow: full_ci-v2.yaml  # the matrix'
    base="$SHA"
    commit_config 'full_run_workflow: trivial.yml'
    head="$SHA"
    run_in_repo "$head" --base "$base"
    assert_equals "0 full_ci-v2.yaml" "$RC $(asked_for)" "base and head both have it: the base's name"
    command mkdir "$SB/repo/sub"
    RUN_DIR="$SB/repo/sub"
    run_in_repo "$head" --base "$base"
    assert_equals "0 full_ci-v2.yaml" "$RC $(asked_for)" "the same from a subdirectory"
    RUN_DIR="$SB/repo"
    commit_config 'merge_gate_check: Merge gate'
    run_in_repo "$none" --base "$SHA"
    assert_equals "0 ci.yml" "$RC $(asked_for)" "a file without the key: the default"
    # The PR sets the key its base lacks (#1644): head and checkout both have it.
    base_no_key="$SHA"
    commit_config 'full_run_workflow: trivial.yml'
    run_in_repo "$SHA" --base "$base_no_key"
    assert_equals "0 ci.yml" "$RC $(asked_for)" "only the head and the checkout have the key: still the default"
    g update-ref refs/remotes/origin/main "$base"
    g update-ref refs/heads/origin/main "$head"
    g update-ref refs/tags/origin/main "$head"
    run_in_repo "$none" --base origin/main
    assert_equals "0 full_ci-v2.yaml" "$RC $(asked_for)" "a tag and a branch named origin/main do not shadow it"
    run_in_repo "$none" --workflow full_ci-v2.yaml
    assert_equals "0 full_ci-v2.yaml" "$RC $(asked_for)" "--workflow names it directly"
}

test_a_bad_configured_workflow_is_refused() {
    need_jq || return 0
    local SHA v
    command rm -rf "$SB/repo"
    command env "${GIT_SCRUB[@]/#/-u}" git init -q "$SB/repo"
    # shellcheck disable=SC2016  # the $( ) must stay literal
    for v in "x;touch $SB/pwned;.yml" '$(id).yml' "'; id; '.yml" ../x.yml ''; do
        commit_config "full_run_workflow: $v"
        run_in_repo "$SHA" --base "$SHA"
        assert_exit 2 "$RC" "refused: '$v'"
        assert_equals "" "$(gh_log)" "before any gh call: '$v'"
    done
    assert_true "[ ! -e '$SB/pwned' ]" "and nothing in it ran"
    for v in 'full_run_workflow : x.yml' '  full_run_workflow: x.yml' '"full_run_workflow": x.yml' $'\xef\xbb\xbffull_run_workflow: x.yml'; do
        commit_config "$v"
        run_in_repo "$SHA" --base "$SHA"
        assert_exit 2 "$RC" "a spelling the parser misses is not an absent key: '$v'"
        assert_contains "$OUT" "write full_run_workflow as a plain" "and says how to write it: '$v'"
        assert_equals "" "$(gh_log)" "before any gh call: '$v'"
    done
    for v in '# full_run_workflow: x.yml' '  # full_run_workflow: x.yml' 'merge_gate_check: Gate # not full_run_workflow'; do
        commit_config "$v"
        run_in_repo "$SHA" --base "$SHA"
        assert_equals "0 ci.yml" "$RC $(asked_for)" "a comment sets nothing: '$v'"
    done
    run_in_repo "$SHA" --base origin/typo
    assert_exit 3 "$RC" "a base this clone cannot read is exit 3, never the default"
    assert_contains "$OUT" "cannot read origin/typo" "and names it"
}

# The PR that switches tiering on: its base has no file, so nothing trusted names
# the workflow. A green ci.yml run must not stand in for it, and neither may the
# refusal depend on ci.yml being absent.
test_a_base_without_config_is_refused() {
    need_jq || return 0
    local SHA none head h NO_CI_YML
    command rm -rf "$SB/repo"
    command env "${GIT_SCRUB[@]/#/-u}" git init -q "$SB/repo"
    commit_config -
    none="$SHA"
    commit_config 'full_run_workflow: full.yml'
    head="$SHA"
    for NO_CI_YML in "" 1; do
        for h in "$head" "$none"; do
            run_in_repo "$h" --base "$none"
            assert_exit 3 "$RC" "the base has no config (ci.yml ${NO_CI_YML:+not }in the repo)"
            assert_contains "$OUT" "pass it with --workflow" "and says what to do"
            assert_not_contains "$OUT" "result=" "never a result"
            assert_equals "" "$(gh_log)" "before any gh call"
        done
    done
    NO_CI_YML=""
    run_in_repo "$head" --workflow full.yml
    assert_equals "0 full.yml" "$RC $(asked_for)" "the confirmed name, passed with --workflow"
}

run_test test_latest_green_run_is_reused "reuse: a head whose latest pull_request run passed re-runs nothing"
run_test test_green_dispatch_run_is_not_reused "reuse: a green workflow_dispatch run is never reused (#1454, #1456)"
run_test test_older_green_under_newer_red_is_not_reused "reuse: an older green run under a newer red one is not reused"
run_test test_narrowed_head_reruns_and_waits_on_the_new_attempt "re-run: all jobs of the PR's own run, waiting on the NEW attempt"
run_test test_failed_rerun_is_exit_1 "fail: a failed full re-run is exit 1"
run_test test_failed_full_attempt_is_exit_1_without_rerun "fail: a FULL run's failure (attempt 1 or 2) is exit 1, never re-run"
run_test test_failed_jobs_only_rerun_is_rerun_in_full "re-run: a narrowed attempt 2 (re-run failed jobs) is re-run in full"
run_test test_prepush_run_is_rerun_in_full "re-run: a prepush run is not full; its job counts only when it ran (#1606)"
run_test test_unknown_mode_gets_one_rerun "re-run: an unknown mode gets one re-run on attempt 1, none after"
run_test test_mixed_legs_are_classified_by_every_leg "re-run: mixed legs are classified by every leg, not the first or last"
run_test test_lost_rerun_race_joins_the_new_attempt "re-run: losing a re-run race joins the winner's attempt"
run_test test_in_flight_run_is_joined "join: an in-flight run is waited on, not duplicated"
run_test test_joined_attempt_1_failure_is_rerun "join: a joined attempt-1 failure is re-run"
run_test test_moved_head_is_exit_4_without_rerun "pin: a moved PR head is exit 4 and re-runs nothing"
run_test test_no_pull_request_run_fails_loud "pin: no pull_request run on the head is exit 6"
run_test test_late_run_is_waited_for "pin: a run that registers late is waited for, within a bound (#1626)"
run_test test_rerun_that_never_registers_fails_loud "pin: a re-run that never registers is exit 3"
run_test test_run_for_another_sha_fails_loud "pin: a run for another SHA is exit 3"
run_test test_still_running_at_the_bound_is_exit_9 "bound: still running at --timeout-min is exit 9 (join and re-run)"
run_test test_gh_failures_are_exit_3 "gh: every failed gh call is exit 3, never a pass"
run_test test_gh_hint_block_does_not_become_the_head "gh: a gh 2.106 hint block (stderr or stdout) never becomes the head (#1424)"
run_test test_a_head_with_no_sha_is_exit_3_never_head_moved "gh: a head answer with no SHA line is exit 3, never head-moved"
run_test test_usage_errors_exit_2 "usage: malformed invocations exit 2"
run_test test_workflow_is_read_from_the_base_only "workflow: --base reads the name from the base, never from the PR's own copy"
run_test test_a_bad_configured_workflow_is_refused "workflow: an unusable configured name is refused before any gh call"
run_test test_a_base_without_config_is_refused "workflow: a base without the config is exit 3, whether or not ci.yml exists"
run_test test_conflicting_pr_is_exit_5 "conflict: a PR conflicting with its base is exit 5, with or without a run (#1642)"
run_test test_conflict_while_waiting_is_exit_5 "conflict: one that appears mid-wait is exit 5 (join and re-run)"
run_test test_conflict_at_the_timeout_is_confirmed "conflict: one first seen just before the timeout is confirmed, not a timeout"
run_test test_unknown_mergeability_is_not_a_conflict "conflict: UNKNOWN and a single stale read are not conflicts"
run_test test_unreadable_mergeability_does_not_end_the_run "conflict: an unreadable mergeability is noted, never a verdict"

generate_report
