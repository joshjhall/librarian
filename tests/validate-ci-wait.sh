#!/usr/bin/env bash
# Coverage for plugins/workflow/scripts/ci-wait.sh (issue #1244).
#
# ci-wait.sh is the CI-wait poll loop moved out of prose and into one plain
# command, so a worktree-isolated session can run it (the hand-written loop
# needs a `$(…)` the isolation refuses) WITHOUT falling back to an unbounded
# `gh pr checks --watch`. What a regression here would cost is exactly what #1244
# was filed against: a wait with no ceiling, or a CI state misread as green.
#
# So this gate pins four things:
#   1. the state reduction — fail beats pending, cancel is a fail, and an EMPTY
#      check list is pending (never a pass);
#   2. the bound — a never-finishing CI run reaches `stop` (exit 9), L3-L4
#      extensions are carried between polls, L1-L2 exits at the checkpoint;
#   3. delegation — the verdict comes from ci-wait-timeout.sh, not a private
#      copy of its arithmetic (a poisoned env var must surface through it);
#   4. fail-loud — a gh error or a hung gh is exit 3, never a pass;
#   5. the fine-grained-PAT fallback (#1272) — only the PAT refusal triggers it,
#      runs are read for the CURRENT head, the latest run per workflow decides,
#      and zero runs is pending.
#
# `gh`, `date` and `sleep` are stubbed on PATH. The `date` stub advances a
# file-backed clock 5 minutes per call, so a 45-minute ceiling is crossed in a
# handful of polls and the suite never actually waits. The `sleep` stub is a
# no-op EXCEPT for bounded-run's watcher, which needs a real sleep to bound the
# hung-gh case — so it delegates to the real binary for anything but our poll
# interval (marked with the sentinel value 0).
#
# Pure bash + coreutils. bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CW="$REPO_ROOT/plugins/workflow/scripts/ci-wait.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "ci-wait.sh (#1244)"

SB="$(command mktemp -d)"
trap 'command rm -rf "$SB"' EXIT
STUB_BIN="$SB/bin"
command mkdir -p "$STUB_BIN"
REAL_SLEEP="$(command -v sleep)"

# gh stub: answers each `gh pr checks` call with the next line of $SB/states
# (the last line repeats forever). A line is a JSON check array, or one of the
# control words `ERROR` (exit 1) / `HANG` (never answers). The array is run
# through the SCRIPT'S OWN `--jq` expression with a real jq — an earlier draft
# reduced the arrays in the stub itself, and mutation testing showed the
# reduction under test was then never exercised (flip "empty -> pending" to
# "pass" and every case stayed green). Exit codes mirror gh: 8 when the reduced
# state is pending, 1 when it is fail. Every call is logged so a test can count
# polls.
command cat >"$STUB_BIN/gh" <<'STUB'
#!/usr/bin/env bash
sb="${CIW_SB:?}"
repo=""
expr=""
commit=""
p=""
for a in "$@"; do
    [ "$p" = "--repo" ] && repo="$a"
    [ "$p" = "--jq" ] && expr="$a"
    [ "$p" = "--commit" ] && commit="$a"
    p="$a"
done
# Fallback surface (#1272). `pr view` answers the next line of $sb/heads (last
# repeats) — or the control word VIEWERR — and logs to view.log; `run list`
# logs its --commit to runs.log and runs $sb/runs.<sha> (default `[]`) through
# the SCRIPT'S OWN --jq, for the same reason the checks arrays are.
case "$1 $2" in
    "pr view")
        echo "view $repo" >>"$sb/view.log"
        n="$(wc -l <"$sb/view.log")"; n=$((n))
        total="$(wc -l <"$sb/heads")"; total=$((total))
        [ "$n" -le "$total" ] || n="$total"
        h="$(sed -n "${n}p" "$sb/heads")"
        [ "$h" = VIEWERR ] && { echo "HTTP 404: Not Found" >&2; exit 1; }
        # HINT:<sha> answers <sha> then gh 2.106's stderr hint block; TWO:<a>:<b>
        # answers two SHA lines. (cur below keys checks on the bare SHA.)
        case "$h" in
            HINT:*)
                echo "${h#HINT:}"
                printf '%s\n' "hint: if you need to wait for this pull request to be reviewed, merged, or closed before continuing, use this instead of polling:" \
                    "    gh event listen --resource https://github.com/o/r/pull/7 --event x" >&2
                exit 0
                ;;
            TWO:*) h="${h#TWO:}"; echo "${h%%:*}"; echo "${h#*:}"; exit 0 ;;
        esac
        echo "$h"
        exit 0
        ;;
    "run list")
        echo "$commit $repo" >>"$sb/runs.log"
        f="$sb/runs.$commit"
        [ -f "$f" ] || f="$sb/runs.none"
        case "$(head -c 7 "$f")" in
            RUNERR) echo "HTTP 500: Internal Server Error" >&2; exit 1 ;;
            RUNHANG) exec sleep 600 ;;
        esac
        printf '%s' "$(cat "$f")" | jq -r "$expr" || exit 4
        exit 0
        ;;
esac
echo "call $1 $2 $3" >>"$sb/gh.log" # one line per checks call; --jq is multi-line
printf '%s\n' "$repo" >"$sb/gh.repo" # the last call's --repo value, alone on a line
n="$(wc -l <"$sb/gh.log")"; n=$((n))
total="$(wc -l <"$sb/states")"; total=$((total))
[ "$n" -le "$total" ] || n="$total"
line="$(sed -n "${n}p" "$sb/states")"
# Head-keyed checks (#1271): when $sb/checks.<sha> exists for the head the last
# `pr view` answered, it replaces the states sequence — so an old head can be
# green while the new head has no checks, exactly the post-push race.
v="$(wc -l <"$sb/view.log")"; v=$((v))
vt="$(wc -l <"$sb/heads")"; vt=$((vt))
[ "$v" -le "$vt" ] || v="$vt"
[ "$v" -ge 1 ] || v=1
cur="$(sed -n "${v}p" "$sb/heads")"
cur="${cur#HINT:}"
[ -f "$sb/checks.$cur" ] && line="$(cat "$sb/checks.$cur")"
case "$line" in
    ERROR) echo "HTTP 502: bad gateway" >&2; exit 1 ;;
    NOCHECKS) echo "no checks reported on the 'feature/x' branch" >&2; exit 1 ;;
    NOCHECKS_RC2) echo "no checks reported on the 'feature/x' branch" >&2; exit 2 ;;
    EMBEDDED) echo "HTTP 500: upstream said no checks reported on the branch" >&2; exit 1 ;;
    HANG) exec sleep 600 ;;
    PAT403) echo "GraphQL: Resource not accessible by personal access token (node.statusCheckRollup.nodes.0.commit.statusCheckRollup.contexts.nodes.0)" >&2; exit 1 ;;
    PAT403_RC2) echo "GraphQL: Resource not accessible by personal access token" >&2; exit 2 ;;
esac
out="$(printf '%s' "$line" | jq -r "$expr")" || exit 4
echo "$out"
case "$out" in
    pending) exit 8 ;;
    fail) exit 1 ;;
esac
STUB

# date stub: `date +%s` returns a clock that advances 300 s per call.
command cat >"$STUB_BIN/date" <<'STUB'
#!/usr/bin/env bash
sb="${CIW_SB:?}"
t="$(cat "$sb/clock" 2>/dev/null || echo 1000000)"
echo "$t"
echo $((t + 300)) >"$sb/clock"
STUB

# sleep stub: the poll interval (0 in these tests) returns at once; anything
# else (bounded-run's watcher) gets the real sleep so the bound still fires.
command cat >"$STUB_BIN/sleep" <<STUB
#!/usr/bin/env bash
[ "\$1" = "0" ] && exit 0
exec "$REAL_SLEEP" "\$@"
STUB
command chmod +x "$STUB_BIN/gh" "$STUB_BIN/date" "$STUB_BIN/sleep"

SHA_A="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
SHA_B="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

# reset <state-line>... — fresh gh log, clock, and scripted state sequence.
reset() {
    command rm -f "$SB/gh.log" "$SB/clock" "$SB/view.log" "$SB/runs.log" "$SB"/runs.* "$SB"/checks.*
    : >"$SB/gh.log"
    : >"$SB/view.log"
    : >"$SB/runs.log"
    command printf '[]\n' >"$SB/runs.none"
    command printf '%s\n' "$SHA_A" >"$SB/heads"
    command printf '%s\n' "$@" >"$SB/states"
}

# cw_env [VAR=val]... <cmd>... — run under the stubs. -uBASH_ENV is
# load-bearing: in the devcontainer BASH_ENV sources a profile that rebuilds
# PATH, which silently drops $STUB_BIN and lets the REAL gh answer — every case
# then reads a live PR (same reason as tests/lib/golem-sandbox.sh).
cw_env() {
    command env -uBASH_ENV CIW_SB="$SB" PATH="$STUB_BIN:$PATH" "$@"
}

# run_cw <args>... — run the waiter under the stubs; sets OUT and RC.
OUT=""
RC=0
run_cw() {
    RC=0
    OUT="$(cw_env "$CW" "$@" --interval 0 2>&1)" || RC=$?
}

val() {
    command printf '%s\n' "$2" | command grep "^$1=" | command sed "s/^$1=//"
}

polls() {
    command wc -l <"$SB/gh.log" | command tr -d ' '
}

# --- 1. State reduction --------------------------------------------------------
# Every case that feeds the stub a check array needs jq, because the stub applies
# the script's own reduction with it. Without jq they skip VISIBLY, never pass.
need_jq() {
    command -v jq >/dev/null 2>&1 && return 0
    skip_test "jq not installed — the gh stub cannot apply ci-wait.sh's --jq"
    return 1
}

test_all_pass_exits_0() {
    need_jq || return 0
    reset '[{"bucket":"pass"},{"bucket":"skipping"}]'
    run_cw 7 --level 3
    assert_exit 0 "$RC" "all checks passed -> exit 0"
    assert_equals "pass" "$(val result "$OUT")" "result=pass"
    assert_equals "1" "$(polls)" "a resolved state needs one poll"
}

test_fail_exits_1() {
    need_jq || return 0
    reset '[{"bucket":"pass"},{"bucket":"fail"}]'
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a failed check -> exit 1 (triage), not a pass"
    assert_equals "fail" "$(val result "$OUT")" "result=fail"
}

test_cancel_is_a_fail() {
    need_jq || return 0
    reset '[{"bucket":"pass"},{"bucket":"cancel"}]'
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a cancelled check is a failure, never a pass"
}

test_fail_beats_pending() {
    need_jq || return 0
    reset '[{"bucket":"pending"},{"bucket":"fail"}]'
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a red check is final even while others are pending"
}

test_pending_then_pass() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]' '[{"bucket":"pending"}]' '[{"bucket":"pass"}]'
    run_cw 7 --level 3
    assert_exit 0 "$RC" "pending resolves to pass -> exit 0"
    assert_equals "3" "$(polls)" "the waiter kept polling until CI resolved"
}

test_empty_check_list_is_pending_not_pass() {
    need_jq || return 0
    reset '[]' '[{"bucket":"pass"}]'
    run_cw 7 --level 3
    assert_exit 0 "$RC" "eventually passes once checks register"
    assert_equals "2" "$(polls)" "an empty check list was NOT read as green on poll 1"
}

# --- 2. The bound -----------------------------------------------------------------

test_stuck_ci_stops_at_ceiling() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    run_cw 7 --level 4
    assert_exit 9 "$RC" "never-finishing CI -> stop, exit 9"
    assert_equals "pending" "$(val result "$OUT")" "result=pending at the stop"
    assert_equals "stop" "$(val verdict "$OUT")" "verdict=stop"
    assert_equals "45" "$(val ceiling_min "$OUT")" "default ceiling is 45 min"
    assert_equals "2" "$(val extensions_used "$OUT")" "both L4 extensions were carried forward"
    assert_true "[ $(polls) -le 12 ]" "stops at the ceiling (~10 polls of 5 min), not by running away"
}

test_timeout_env_moves_the_ceiling() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_TIMEOUT=5 \
        LIBRARIAN_CI_WAIT_MAX_EXTENSIONS=0 "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 9 "$RC" "a 5-min, no-extension budget stops"
    assert_equals "5" "$(val ceiling_min "$OUT")" "the env override reached the bound"
    # The stub clock reads 5 min at the first poll (start costs one tick), so
    # the first pending answer is already at the 5-min ceiling.
    assert_equals "1" "$(polls)" "stopped on the first poll that reached 5 min"
}

test_l2_exits_at_checkpoint() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    run_cw 7 --level 2
    assert_exit 8 "$RC" "L1-L2 crossing the checkpoint -> exit 8 for the human"
    assert_equals "checkpoint" "$(val verdict "$OUT")" "verdict=checkpoint"
    assert_equals "0" "$(val extensions_used "$OUT")" "an L2 wait never auto-extends"
}

test_resume_after_checkpoint_extend() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    run_cw 7 --level 2 --elapsed-min 15 --extensions-used 1
    assert_exit 8 "$RC" "the resumed wait reaches the next checkpoint"
    assert_equals "1" "$(val extensions_used "$OUT")" "the granted extension was honoured"
    assert_true "[ $(val elapsed_min "$OUT") -ge 30 ]" "carried minutes count toward the next checkpoint"
}

test_resumed_elapsed_counts_toward_ceiling() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    run_cw 7 --level 4 --elapsed-min 44 --extensions-used 2
    assert_exit 9 "$RC" "44 carried minutes + one poll crosses the 45-min ceiling"
    assert_equals "1" "$(polls)" "stopped on poll 1 — the carried time was not discarded"
}

# --- 3. Delegation ------------------------------------------------------------------

test_verdict_comes_from_the_timeout_helper() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_TIMEOUT=abc \
        "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 2 "$RC" "a bad env var surfaces through ci-wait-timeout.sh as exit 2"
    assert_contains "$OUT" "LIBRARIAN_CI_WAIT_TIMEOUT" "the helper's own diagnostic is relayed"
}

test_bad_level_fails_loud_via_helper() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    run_cw 7 --level 9
    assert_exit 2 "$RC" "--level 9 is refused by the helper that owns the rule"
}

# --- 4. Fail loud ---------------------------------------------------------------------

test_gh_error_is_exit_3_not_pass() {
    reset 'ERROR'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a gh failure -> exit 3, never a pass"
    assert_contains "$OUT" "bad gateway" "gh's own error is relayed"
    assert_not_contains "$OUT" "result=pass" "no pass is printed on a gh error"
}

test_hung_gh_is_bounded() {
    reset 'HANG'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_POLL_TIMEOUT=1 \
        "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "a gh call that never answers is bounded -> exit 3"
    assert_contains "$OUT" "did not answer" "the timeout is named"
}

test_no_checks_reported_is_pending() {
    need_jq || return 0
    reset 'NOCHECKS' '[{"bucket":"pass"}]'
    run_cw 7 --level 3
    assert_exit 0 "$RC" "gh's 'no checks reported' error is pending, not exit 3"
    assert_equals "2" "$(polls)" "it kept polling past the not-yet-registered state"
}

test_no_checks_match_is_anchored_and_rc_gated() {
    reset 'NOCHECKS_RC2'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "the no-checks message at an exit other than 1 fails loud"
    reset 'EMBEDDED'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a real error that merely contains the phrase fails loud"
    assert_not_contains "$OUT" "result=" "neither case emitted a result"
}

test_repo_flag_reaches_gh() {
    need_jq || return 0
    reset '[{"bucket":"pass"}]'
    run_cw 7 --level 3 --repo octo/demo
    assert_exit 0 "$RC" "--repo run passes"
    assert_equals "octo/demo" "$(command cat "$SB/gh.repo")" "--repo is forwarded to gh"
}

test_extend_without_numeric_k_fails_loud() {
    need_jq || return 0
    reset '[{"bucket":"pending"}]'
    # A copy of the waiter beside a helper that answers `extend` with no K —
    # SCRIPT_DIR resolves the sibling, so no test-only override is needed.
    local d="$SB/badhelper"
    command mkdir -p "$d"
    command cp "$CW" "$REPO_ROOT/plugins/workflow/scripts/bounded-run.sh" "$d/"
    command printf '#!/usr/bin/env bash\necho verdict=extend\necho ceiling_min=45\necho extensions_used=\n' \
        >"$d/ci-wait-timeout.sh"
    command chmod +x "$d/ci-wait-timeout.sh" "$d/ci-wait.sh"
    RC=0
    OUT="$(cw_env "$d/ci-wait.sh" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "an extend with an empty extensions_used fails loud"
    assert_contains "$OUT" "without a numeric extensions_used" "the guard names the problem"
}

test_usage_errors() {
    reset '[{"bucket":"pass"}]'
    run_cw --level 3
    assert_exit 2 "$RC" "missing PR -> exit 2"
    run_cw 7
    assert_exit 2 "$RC" "missing --level -> exit 2"
    run_cw abc --level 3
    assert_exit 2 "$RC" "non-numeric PR -> exit 2"
    run_cw 7 --level 3 --elapsed-min -1
    assert_exit 2 "$RC" "negative --elapsed-min -> exit 2"
    run_cw 7 --level 3 --bogus
    assert_exit 2 "$RC" "unknown flag -> exit 2"
    assert_equals "0" "$(polls)" "no usage error ever reached gh"
}

test_bad_poll_timeout_env_fails_loud() {
    reset '[{"bucket":"pass"}]'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_POLL_TIMEOUT=0 \
        "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 2 "$RC" "a zero poll timeout is refused, not run unbounded"
}

# --- 5. Fine-grained PAT -> Actions-runs fallback (#1272) ---------------------------

# runs <sha> <json-array> — script the Actions runs `gh run list` sees for a SHA.
runs() {
    command printf '%s\n' "$2" >"$SB/runs.$1"
}

# run_json <workflow> <createdAt> <status> [conclusion] [workflow-id] — one run
# object. The id defaults to 1: runs of one name are one workflow file unless a
# test says otherwise.
run_json() {
    command printf '{"workflowName":"%s","workflowDatabaseId":%s,"createdAt":"%s","status":"%s","conclusion":"%s"}' \
        "$1" "${5:-1}" "$2" "$3" "${4:-}"
}

runs_calls() {
    command wc -l <"$SB/runs.log" | command tr -d ' '
}

test_pat_fallback_pass() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success),$(run_json Lint 2026-01-01T00:00:00Z completed skipped),$(run_json Docs 2026-01-01T00:00:00Z completed neutral)]"
    run_cw 7 --level 3
    assert_exit 0 "$RC" "a fine-grained PAT reads green Actions runs -> exit 0, not exit 3"
    assert_equals "pass" "$(val result "$OUT")" "result=pass"
    assert_equals "actions" "$(val source "$OUT")" "source=actions names the surface that decided"
    assert_contains "$OUT" "falling back to GitHub Actions runs" "the fallback is announced"
    assert_contains "$OUT" "NOT covered" "the announcement names what the fallback cannot see"
}

test_pat_fallback_fail_and_cancel() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success),$(run_json Lint 2026-01-01T00:00:00Z completed failure)]"
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a failed Actions run -> exit 1"
    assert_equals "fail" "$(val result "$OUT")" "result=fail"
    local c
    for c in cancelled timed_out action_required startup_failure; do
        reset 'PAT403'
        runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed "$c")]"
        run_cw 7 --level 3
        assert_exit 1 "$RC" "a '$c' Actions run -> exit 1"
    done
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z in_progress),$(run_json Lint 2026-01-01T00:00:00Z completed timed_out)]"
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a red run is final even while another is in progress"
}

test_pat_fallback_in_progress_is_pending() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z in_progress)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "an in-progress run is pending (L2 reaches the checkpoint)"
    assert_equals "pending" "$(val result "$OUT")" "result=pending"
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z queued)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "a queued run is pending"
    # Green is an allowlist: an unknown conclusion waits, never passes.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed stale)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "an unknown conclusion (stale) is pending, not pass"
}

test_pat_fallback_zero_runs_is_pending() {
    need_jq || return 0
    reset 'PAT403'
    run_cw 7 --level 2
    assert_exit 8 "$RC" "zero runs on the head is pending, never pass"
    assert_true "[ $(runs_calls) -ge 2 ]" "it kept polling the runs API"
}

test_pat_fallback_latest_run_per_workflow_wins() {
    need_jq || return 0
    # One SHA, one workflow, two runs: an older failure (e.g. the push trigger,
    # or a run cancelled and re-dispatched) and a newer success. The newer run
    # is the workflow's verdict — the PR is green.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed failure),$(run_json CI 2026-01-01T00:05:00Z completed success)]"
    run_cw 7 --level 3
    assert_exit 0 "$RC" "an older red run of the same workflow is superseded by a newer green one"
    # And the reverse order must still fail: the dedup keeps the LATEST, not
    # the greenest.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:05:00Z completed failure),$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a newer red run beats an older green one"
    # A different workflow's failure is NOT superseded by CI's success.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json Lint 2026-01-01T00:00:00Z completed failure),$(run_json CI 2026-01-01T00:05:00Z completed success)]"
    run_cw 7 --level 3
    assert_exit 1 "$RC" "dedup is per workflow, never across workflows"
    # Two workflow FILES sharing a name are two workflows: the newer green run
    # of one must not hide the older red run of the other.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed failure 1),$(run_json CI 2026-01-01T00:05:00Z completed success 2)]"
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a same-named workflow in another file is not deduped away"
}

test_pat_fallback_follows_the_current_head() {
    need_jq || return 0
    # Poll 1 sees head A (in progress); a push moves the head to B, whose run
    # failed. A cached SHA would watch A forever and stop at the ceiling.
    reset 'PAT403'
    command printf '%s\n' "$SHA_A" "$SHA_B" >"$SB/heads"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z in_progress)]"
    runs "$SHA_B" "[$(run_json CI 2026-01-01T00:10:00Z completed failure)]"
    run_cw 7 --level 3
    assert_exit 1 "$RC" "the new head's red run is read -> exit 1"
    assert_equals "$SHA_B" "$(command tail -n 1 "$SB/runs.log" | command cut -d' ' -f1)" \
        "the last runs query used the CURRENT head SHA"
    assert_equals "2" "$(command wc -l <"$SB/view.log" | command tr -d ' ')" "the head was re-resolved every poll"
    # And a stale green head never passes the new one.
    reset 'PAT403'
    command printf '%s\n' "$SHA_B" >"$SB/heads"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "the old head's green runs say nothing about the new head"
}

test_pat_fallback_is_sticky() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z in_progress)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "pending until the checkpoint"
    assert_equals "1" "$(polls)" "the checks API was asked once, then skipped"
    assert_true "[ $(runs_calls) -ge 2 ]" "later polls went straight to the runs API"
    local notes
    notes="$(command printf '%s\n' "$OUT" | command grep -c 'falling back to GitHub Actions runs' || true)"
    assert_equals "1" "$notes" "the fallback is announced once, not every poll"
}

test_checks_readable_stays_primary() {
    need_jq || return 0
    reset '[{"bucket":"pass"}]'
    run_cw 7 --level 3
    assert_exit 0 "$RC" "a token that can read checks still uses them"
    assert_equals "checks" "$(val source "$OUT")" "source=checks"
    # The only runs read is the #1338 rerun cross-check on the would-be pass —
    # one call, not a switch of source.
    assert_equals "1" "$(runs_calls)" "the runs API was read once, by the cross-check"
    assert_not_contains "$OUT" "falling back" "no fallback announcement"
}

test_require_checks_api_disables_fallback() {
    reset 'PAT403'
    run_cw 7 --level 3 --require-checks-api
    assert_exit 3 "$RC" "--require-checks-api keeps the PAT refusal fail-loud"
    assert_contains "$OUT" "--require-checks-api forbids" "the refusal names the opt-out"
    assert_equals "0" "$(runs_calls)" "no runs query under --require-checks-api"
    reset 'PAT403'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API=1 \
        "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "the env var opts out the same way"
    reset 'PAT403'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API=yes \
        "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 2 "$RC" "a non-0/1 opt-out value is a usage error"
}

test_fallback_trigger_is_narrow() {
    reset 'ERROR'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a non-PAT gh error still fails loud"
    assert_equals "0" "$(runs_calls)" "and never reaches the fallback"
    reset 'PAT403_RC2'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "the PAT phrase at an exit other than 1 fails loud"
    assert_equals "0" "$(runs_calls)" "no fallback off a non-1 exit"
}

test_fallback_head_errors_fail_loud() {
    need_jq || return 0
    # Read 1 is the checks path's pre-read (#1271); it must SUCCEED so the PAT
    # refusal is reached and read 2 — the fallback's own — is the one that fails.
    reset 'PAT403'
    command printf '%s\n' "$SHA_A" VIEWERR >"$SB/heads"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "gh pr view failing -> exit 3"
    assert_not_contains "$OUT" "result=" "no result on a head-resolution error"
    assert_contains "$OUT" "falling back to GitHub Actions runs" "the failing read was the fallback's, after the switch"
    reset 'PAT403'
    command printf '%s\n' "$SHA_A" not-a-sha >"$SB/heads"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a malformed head SHA -> exit 3"
    assert_equals "0" "$(runs_calls)" "no runs query against a malformed SHA"
    reset 'PAT403'
    command printf '%s\n' "$SHA_A" "${SHA_A%a}" >"$SB/heads"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a 39-char hex SHA -> exit 3 (length guard)"
    assert_equals "0" "$(runs_calls)" "no runs query against a short SHA"
    reset 'PAT403'
    runs "$SHA_A" 'RUNERR'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "gh run list failing -> exit 3, never a pass"
    assert_contains "$OUT" "Internal Server Error" "gh's own error is relayed"
    assert_not_contains "$OUT" "result=" "no result on a runs-API error"
    reset 'PAT403'
    runs "$SHA_A" 'RUNHANG'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_POLL_TIMEOUT=1 \
        "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "a hung gh run list is bounded -> exit 3"
    assert_contains "$OUT" "gh run list --commit $SHA_A did not answer" "the bound is what fired, and it is named"
}

test_fallback_full_page_fails_loud() {
    need_jq || return 0
    # A full page of runs may be truncated: a failing workflow's latest run
    # could sit past it. 1000 green runs of distinct workflows must NOT pass —
    # while 999 (one under the page) are still judged normally.
    local i body=""
    i=0
    while [ "$i" -lt 999 ]; do
        body="$body${body:+,}$(run_json "W$i" 2026-01-01T00:00:00Z completed success)"
        i=$((i + 1))
    done
    reset 'PAT403'
    runs "$SHA_A" "[$body]"
    run_cw 7 --level 3
    assert_exit 0 "$RC" "999 runs (one under the page) are judged, not refused"
    body="$body,$(run_json W999 2026-01-01T00:00:00Z completed success)"
    reset 'PAT403'
    runs "$SHA_A" "[$body]"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a full page of runs fails loud, never reads green"
    assert_contains "$OUT" "may be truncated" "the truncation is named"
    assert_not_contains "$OUT" "result=pass" "no pass on a possibly-truncated read"
}

test_fallback_forwards_repo() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --repo octo/demo
    assert_exit 0 "$RC" "--repo fallback run passes"
    assert_equals "view octo/demo" "$(command head -n 1 "$SB/view.log")" "--repo reaches gh pr view"
    assert_equals "$SHA_A octo/demo" "$(command head -n 1 "$SB/runs.log")" "--repo reaches gh run list"
}

# --- 6. Head pinning (#1271) ----------------------------------------------------------
GREEN='[{"bucket":"pass"}]'

# The race itself: the push landed (B) but GitHub's PR head still names the old
# green commit (A). Unpinned, poll 1 reads A's checks and passes at elapsed 0.
test_stale_head_with_green_checks_is_pending() {
    need_jq || return 0
    reset '[]'
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "the old head's green checks never pass the expected head"
    assert_equals "pending" "$(val result "$OUT")" "result=pending, not pass"
    assert_equals "$SHA_A" "$(val head "$OUT")" "head= names the commit actually read"
    assert_contains "$OUT" "not the expected $SHA_B" "the mismatch is named"
    local notes
    notes="$(command printf '%s\n' "$OUT" | command grep -c 'waiting for it to catch up' || true)"
    assert_equals "1" "$notes" "the mismatch note is printed once, not every poll"
    assert_true "[ $(polls) -ge 2 ]" "once-only is measured over several polls"
    # A stale head's RED checks are about another commit too: pending, not fail.
    reset '[]'
    command printf '%s\n' '[{"bucket":"fail"}]' >"$SB/checks.$SHA_A"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "the old head's red checks never fail the expected head"
    assert_equals "pending" "$(val result "$OUT")" "stale red -> result=pending"
}

# The PR catches up to B, whose checks have not registered: A's green checks
# are read on poll 1 (and overridden), then B's ZERO checks stay pending.
test_new_head_with_no_checks_is_pending() {
    need_jq || return 0
    reset '[]'
    command printf '%s\n' "$SHA_A" "$SHA_A" "$SHA_B" >"$SB/heads"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    command printf '[]\n' >"$SB/checks.$SHA_B"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "0 check runs on the head SHA is pending"
    assert_equals "$SHA_B" "$(val head "$OUT")" "head=B"
}

# The PR head catches up mid-wait: pending while A, pass once B is green.
test_head_catches_up_then_passes() {
    need_jq || return 0
    reset '[]'
    # Two head reads per poll: poll 1 sees A, A; poll 2 onward sees B.
    command printf '%s\n' "$SHA_A" "$SHA_A" "$SHA_B" >"$SB/heads"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_B"
    run_cw 7 --level 3 --expect-head "$SHA_B"
    assert_exit 0 "$RC" "pass once the expected head is green"
    assert_equals "$SHA_B" "$(val head "$OUT")" "the pass is for B"
    assert_equals "2" "$(polls)" "poll 1 (stale head) did not decide"
}

# The head moves between the two bracket reads: the checks state may be
# either commit's, so it is pending — even with no --expect-head.
test_head_moving_mid_read_is_pending() {
    need_jq || return 0
    reset '[]'
    command printf '%s\n' "$SHA_A" "$SHA_B" >"$SB/heads"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    command printf '[]\n' >"$SB/checks.$SHA_B"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "A's green checks read while the head moved to B never pass"
    assert_equals "$SHA_B" "$(val head "$OUT")" "head= is the post-read head"
    # Pinned: the post-read head MATCHES --expect-head, so only the bracket
    # rule stands between A's green checks and a pass for B.
    reset '[]'
    command printf '%s\n' "$SHA_A" "$SHA_B" >"$SB/heads"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    command printf '[]\n' >"$SB/checks.$SHA_B"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "pinned: a head that moved mid-read never passes"
    assert_equals "pending" "$(val result "$OUT")" "pinned: result=pending"
    assert_equals "$SHA_B" "$(val head "$OUT")" "pinned: head=B"
}

# Every verdict names its head, on both sources and every exit that emits one.
test_every_verdict_names_its_head() {
    need_jq || return 0
    local spec want lvl
    for spec in "0:3:$GREEN" '1:3:[{"bucket":"fail"}]' '8:2:[]' '9:3:[]'; do
        want="${spec%%:*}"
        lvl="${spec#*:}"
        lvl="${lvl%%:*}"
        reset "${spec#*:*:}"
        run_cw 7 --level "$lvl" --expect-head "$SHA_A"
        assert_exit "$want" "$RC" "checks source, exit $want"
        assert_equals "$SHA_A" "$(val head "$OUT")" "checks source, exit $want carries head="
    done
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "actions source passes"
    assert_equals "$SHA_A" "$(val head "$OUT")" "actions source carries head="
    # The fallback honors --expect-head too.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "actions source: a stale head's green runs never pass"
}

# The PAT switch re-resolves the head: the checks pre-read saw A, the fallback
# reads B, and the verdict is pinned to B — the commit it actually judged.
test_pat_transition_pins_the_fallback_head() {
    need_jq || return 0
    reset 'PAT403'
    command printf '%s\n' "$SHA_A" "$SHA_B" >"$SB/heads"
    runs "$SHA_B" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --expect-head "$SHA_B"
    assert_exit 0 "$RC" "B's green runs pass once the fallback reads B"
    assert_equals "$SHA_B" "$(val head "$OUT")" "head= is the fallback's head, not the pre-read's"
    assert_equals "actions" "$(val source "$OUT")" "source=actions"
}

test_expect_head_must_be_a_sha() {
    local bad
    for bad in '' nope "${SHA_A%a}" "${SHA_A}a" "$(command printf '%s' "$SHA_A" | command tr a A)"; do
        reset '[]'
        run_cw 7 --level 3 --expect-head "$bad"
        assert_exit 2 "$RC" "--expect-head '$bad' is a usage error"
        assert_equals "0" "$(polls)" "no poll on a bad --expect-head"
    done
}

# The checks path resolves the head twice per poll; a failure at EITHER read is
# exit 3 with no result — an unpinned state must never stand in for a pinned one.
test_checks_path_head_errors_fail_loud() {
    need_jq || return 0
    local heads
    for heads in 'VIEWERR' 'not-a-sha' "$SHA_A VIEWERR" "$SHA_A not-a-sha"; do
        reset "$GREEN"
        # shellcheck disable=SC2086 # word-split on purpose: one head per line
        command printf '%s\n' $heads >"$SB/heads"
        run_cw 7 --level 3
        assert_exit 3 "$RC" "head read sequence '$heads' on the checks path -> exit 3"
        assert_not_contains "$OUT" "result=" "no result for head sequence '$heads'"
    done
    reset "$GREEN"
    command printf '%s\n' "$SHA_A" "$SHA_A" "VIEWERR" >"$SB/heads"
    # Make poll 1 pending so a poll 2 happens and its first read is the one that fails.
    command printf '[]\n' >"$SB/checks.$SHA_A"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a head read failing on a LATER poll -> exit 3"
    assert_not_contains "$OUT" "result=" "no result when a later poll's head read fails"
}

# gh >= 2.106 appends a `hint:` block to `pr view` on stderr, which bounded_run
# merges into the capture. Seen live on PR #1293: every poll died at exit 3.
test_gh_hint_does_not_break_head_reads() {
    need_jq || return 0
    reset "$GREEN"
    command printf '%s\n' "HINT:$SHA_A" >"$SB/heads"
    run_cw 7 --level 3 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "a hinted head read still passes (checks path)"
    assert_equals "$SHA_A" "$(val head "$OUT")" "head= is the SHA, not the hint"
    reset 'PAT403'
    command printf '%s\n' "HINT:$SHA_A" >"$SB/heads"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "a hinted head read still passes (actions fallback)"
    assert_equals "$SHA_A" "$(command head -n 1 "$SB/runs.log" | command cut -d' ' -f1)" "runs queried for the bare SHA"
    # Two DIFFERENT SHAs in one answer cannot be pinned: fail loud.
    reset "$GREEN"
    command printf '%s\n' "TWO:$SHA_A:$SHA_B" >"$SB/heads"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "two different head SHAs -> exit 3"
    assert_contains "$OUT" "two head SHAs" "the ambiguity is named"
    assert_not_contains "$OUT" "result=" "no result on an ambiguous head"
}

# Operator rule: without --expect-head, warn ONCE that the verdict is unpinned;
# with it, never. Exit codes are identical either way.
test_unpinned_warning_once_without_flag() {
    need_jq || return 0
    local n
    reset '[]' '[]' "$GREEN"
    run_cw 7 --level 3
    assert_exit 0 "$RC" "unpinned run still passes with exit 0"
    n="$(command printf '%s\n' "$OUT" | command grep -c 'not pinned to a pushed SHA' || true)"
    assert_equals "1" "$n" "the unpinned warning appears exactly once over a 3-poll wait"
    reset '[]' '[]' "$GREEN"
    run_cw 7 --level 3 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "pinned run passes with the same exit 0"
    assert_not_contains "$OUT" "not pinned to a pushed SHA" "no unpinned warning with --expect-head"
    reset '[]'
    run_cw 7 --level 2
    assert_exit 8 "$RC" "unpinned checkpoint exit unchanged"
    reset '[]'
    run_cw 7 --level 2 --expect-head "$SHA_A"
    assert_exit 8 "$RC" "pinned checkpoint exit unchanged"
}

# --- 7. Same head after a rerun (#1338) -----------------------------------------------
# After `gh run rerun --failed` the head is unchanged and `gh pr checks` lists the
# attempt-1 jobs carried over green, while the rerun job and the aggregate gate
# have not been created yet. Checks alone read that as pass. The workflow RUN,
# though, is back to queued at once — that is what the cross-check keys on.
POST_RERUN_CHECKS='[{"bucket":"pass","name":"lint"},{"bucket":"pass","name":"tests"}]'

test_post_rerun_shape_keeps_waiting() {
    need_jq || return 0
    reset "$POST_RERUN_CHECKS"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z queued),$(run_json 'Code scanning' 2026-01-01T00:00:00Z completed success 2)]"
    run_cw 7 --level 2 --expect-head "$SHA_A"
    assert_exit 8 "$RC" "a queued rerun on the same head keeps the wait going"
    assert_equals "pending" "$(val result "$OUT")" "result=pending, never pass"
    assert_equals "$(polls)" "$(runs_calls)" "one cross-check read per would-be-pass poll"
    assert_equals "$SHA_A" "$(command head -n 1 "$SB/runs.log" | command cut -d' ' -f1)" "runs read for the pinned head"
    # The rerun finishes: the same checks now pass.
    reset "$POST_RERUN_CHECKS"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 2 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "a completed rerun lets the green checks pass"
}

test_cross_check_zero_runs_keeps_pass() {
    need_jq || return 0
    reset "$GREEN"
    run_cw 7 --level 3
    assert_exit 0 "$RC" "zero Actions runs adds no information (external CI) -> pass"
}

test_cross_check_only_on_a_pass() {
    need_jq || return 0
    reset '[{"bucket":"fail"}]'
    run_cw 7 --level 3
    assert_exit 1 "$RC" "a red check still fails"
    assert_equals "0" "$(runs_calls)" "a fail word never reads the runs"
    reset '[{"bucket":"pending"}]'
    run_cw 7 --level 2
    assert_exit 8 "$RC" "pending still checkpoints"
    assert_equals "0" "$(runs_calls)" "a pending word never reads the runs"
}

test_cross_check_errors_fail_loud() {
    need_jq || return 0
    reset "$GREEN"
    runs "$SHA_A" 'RUNERR'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a failed cross-check read is exit 3, never pass"
    assert_not_contains "$OUT" "result=pass" "no pass without the cross-check"
    reset "$GREEN"
    runs "$SHA_A" 'RUNHANG'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_POLL_TIMEOUT=1 "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "a hung cross-check is bounded -> exit 3"
    local i body=""
    i=0
    while [ "$i" -lt 1000 ]; do
        body="$body${body:+,}$(run_json "W$i" 2026-01-01T00:00:00Z completed success)"
        i=$((i + 1))
    done
    reset "$GREEN"
    runs "$SHA_A" "[$body]"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a full page in the cross-check fails loud"
    assert_contains "$OUT" "may be truncated" "the truncation is named"
}

# Only the LATEST run per workflow counts: an old attempt left in_progress beside
# a newer completed one must not hold the pass, and a newer queued run beside an
# older completed one must. Same name AND id, so the grouping is what decides.
test_cross_check_latest_run_per_workflow_wins() {
    need_jq || return 0
    reset "$GREEN"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z in_progress),$(run_json CI 2026-01-01T01:00:00Z completed success)]"
    run_cw 7 --level 2
    assert_exit 0 "$RC" "an older unfinished run beside a newer completed one does not block the pass"
    reset "$GREEN"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T01:00:00Z queued),$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "a newer queued run beside an older completed one keeps it pending"
    # Two workflow FILES sharing a name are two groups: the other file's
    # unfinished run is not hidden by this file's newer completed one.
    reset "$GREEN"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z in_progress '' 2),$(run_json CI 2026-01-01T01:00:00Z completed success 1)]"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "same name, different workflow id: grouped apart"
}

test_missing_required_check_is_pending() {
    need_jq || return 0
    reset "$POST_RERUN_CHECKS" "$POST_RERUN_CHECKS" \
        '[{"bucket":"pass","name":"lint"},{"bucket":"pass","name":"Merge gate"}]'
    run_cw 7 --level 3 --require-check "Merge gate"
    assert_exit 0 "$RC" "passes once the required check is listed green"
    assert_equals "3" "$(polls)" "the two polls without it were pending, not pass"
    # Same through the env, with two names, one never listed: never a pass.
    reset '[{"bucket":"pass","name":"Merge gate"}]'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_REQUIRED_CHECKS='Merge gate,Deploy' \
        "$CW" 7 --level 2 --interval 0 2>&1)" || RC=$?
    assert_exit 8 "$RC" "a required name absent from the list is pending"
    # A listed required check keeps its own bucket.
    reset '[{"bucket":"fail","name":"Merge gate"}]'
    run_cw 7 --level 3 --require-check "Merge gate"
    assert_exit 1 "$RC" "a listed required check that failed is a fail"
    # A red check is final even while a required one is still unlisted: the
    # fail rule precedes the missing-required rule (reordered, this is exit 8).
    reset '[{"bucket":"fail","name":"lint"}]'
    run_cw 7 --level 2 --require-check "Merge gate"
    assert_exit 1 "$RC" "a red check beats a missing required check"
    # Listed but still running: pending, like any other pending check.
    reset '[{"bucket":"pass","name":"lint"},{"bucket":"pending","name":"Merge gate"}]'
    run_cw 7 --level 2 --require-check "Merge gate"
    assert_exit 8 "$RC" "a listed required check still pending keeps the wait going"
    # Flag and env are a union: the env's name is still required with a flag set.
    reset '[{"bucket":"pass","name":"Merge gate"}]'
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_REQUIRED_CHECKS='Deploy' \
        "$CW" 7 --level 2 --interval 0 --require-check "Merge gate" 2>&1)" || RC=$?
    assert_exit 8 "$RC" "the env name is required alongside the flag's"
}

test_require_check_usage_errors() {
    reset "$GREEN"
    run_cw 7 --level 3 --require-check ""
    assert_exit 2 "$RC" "an empty --require-check is a usage error"
    run_cw 7 --level 3 --require-check 'a"b'
    assert_exit 2 "$RC" "a quote in a check name is refused (it would break the jq literal)"
    run_cw 7 --level 3 --require-check 'a\b'
    assert_exit 2 "$RC" "a backslash in a check name is refused"
    run_cw 7 --level 3 --require-check "$(command printf 'a\nb')"
    assert_exit 2 "$RC" "a newline in a check name is refused"
    RC=0
    OUT="$(cw_env LIBRARIAN_CI_WAIT_REQUIRED_CHECKS='ok,,x' "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 2 "$RC" "an empty name in the env list is a usage error"
    assert_equals "0" "$(polls)" "usage errors stop before any poll"
}

test_required_checks_noted_in_fallback() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --require-check "Merge gate"
    assert_exit 0 "$RC" "the fallback still judges by Actions runs"
    assert_contains "$OUT" "cannot see job names" "the unverifiable required check is named, not faked"
}

run_test test_all_pass_exits_0 "all checks pass -> exit 0"
run_test test_fail_exits_1 "a failed check -> exit 1"
run_test test_cancel_is_a_fail "a cancelled check -> exit 1"
run_test test_fail_beats_pending "fail beats pending"
run_test test_pending_then_pass "pending then pass keeps polling"
run_test test_empty_check_list_is_pending_not_pass "empty check list is pending, never pass"
run_test test_stuck_ci_stops_at_ceiling "stuck CI stops at the 45-min ceiling (exit 9)"
run_test test_timeout_env_moves_the_ceiling "LIBRARIAN_CI_WAIT_* reach the bound"
run_test test_l2_exits_at_checkpoint "L2 exits at the checkpoint (exit 8)"
run_test test_resume_after_checkpoint_extend "resume after a checkpoint Extend"
run_test test_resumed_elapsed_counts_toward_ceiling "carried --elapsed-min counts toward the ceiling"
run_test test_verdict_comes_from_the_timeout_helper "verdict is delegated to ci-wait-timeout.sh"
run_test test_bad_level_fails_loud_via_helper "bad --level fails loud via the helper"
run_test test_gh_error_is_exit_3_not_pass "gh error -> exit 3, never pass"
run_test test_hung_gh_is_bounded "a hung gh call is bounded -> exit 3"
run_test test_no_checks_reported_is_pending "gh 'no checks reported' -> pending"
run_test test_no_checks_match_is_anchored_and_rc_gated "no-checks match is anchored and rc-gated"
run_test test_repo_flag_reaches_gh "--repo is forwarded to gh"
run_test test_extend_without_numeric_k_fails_loud "extend with no numeric K -> exit 3"
run_test test_usage_errors "usage errors -> exit 2 before any poll"
run_test test_bad_poll_timeout_env_fails_loud "bad LIBRARIAN_CI_WAIT_POLL_TIMEOUT -> exit 2"
run_test test_pat_fallback_pass "PAT 403 -> Actions runs green -> exit 0"
run_test test_pat_fallback_fail_and_cancel "PAT 403 -> failed/cancelled run -> exit 1"
run_test test_pat_fallback_in_progress_is_pending "PAT 403 -> in-progress run is pending"
run_test test_pat_fallback_zero_runs_is_pending "PAT 403 -> zero runs is pending"
run_test test_pat_fallback_latest_run_per_workflow_wins "PAT 403 -> latest run per workflow decides"
run_test test_pat_fallback_follows_the_current_head "PAT 403 -> runs matched to the CURRENT head SHA"
run_test test_pat_fallback_is_sticky "PAT 403 -> fallback is sticky and announced once"
run_test test_checks_readable_stays_primary "readable checks API stays primary"
run_test test_require_checks_api_disables_fallback "--require-checks-api disables the fallback"
run_test test_fallback_trigger_is_narrow "only the PAT refusal at exit 1 triggers the fallback"
run_test test_fallback_head_errors_fail_loud "head-SHA errors fail loud"
run_test test_fallback_full_page_fails_loud "a full page of runs fails loud (truncation)"
run_test test_fallback_forwards_repo "--repo reaches the fallback calls"
run_test test_stale_head_with_green_checks_is_pending "stale PR head with green checks -> pending (#1271)"
run_test test_new_head_with_no_checks_is_pending "new head with 0 checks -> pending"
run_test test_head_catches_up_then_passes "head catches up mid-wait -> pass for B"
run_test test_head_moving_mid_read_is_pending "head moving between reads -> pending"
run_test test_every_verdict_names_its_head "every verdict carries head="
run_test test_pat_transition_pins_the_fallback_head "PAT switch pins head= to the fallback's read"
run_test test_expect_head_must_be_a_sha "--expect-head must be a full SHA"
run_test test_checks_path_head_errors_fail_loud "checks-path head read errors (either bracket read) -> exit 3"
run_test test_gh_hint_does_not_break_head_reads "gh's stderr hint on pr view does not break head reads"
run_test test_unpinned_warning_once_without_flag "unpinned warning: once without --expect-head, never with"
run_test test_post_rerun_shape_keeps_waiting "post-rerun shape (same head, rerun queued) -> pending (#1338)"
run_test test_cross_check_zero_runs_keeps_pass "cross-check: zero Actions runs keeps a pass"
run_test test_cross_check_only_on_a_pass "cross-check runs only on a would-be pass"
run_test test_cross_check_errors_fail_loud "cross-check errors / hang / full page -> exit 3"
run_test test_cross_check_latest_run_per_workflow_wins "cross-check: latest run per workflow decides"
run_test test_missing_required_check_is_pending "missing required check -> pending, not pass"
run_test test_require_check_usage_errors "bad --require-check / env names -> exit 2"
run_test test_required_checks_noted_in_fallback "required checks are named as unverifiable in the fallback"

generate_report
