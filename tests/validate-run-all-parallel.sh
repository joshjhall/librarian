#!/usr/bin/env bash
# run-all.sh --parallel: every shard at once, one verdict (#1020).
#
# The pre-push hook runs the shards concurrently, the way the CI matrix does, so
# its cost is the slowest leg rather than the sum. That trade is only sound if
# the parallel runner keeps every property the serial run had:
#
#   1. it waits for EVERY shard before deciding — a red middle or last shard is
#      never masked by a green one (CI's `fail-fast: false`);
#   2. every shard's log is printed whole, in MANIFEST order, whatever order the
#      shards finish in — three interleaved streams are unreadable;
#   3. the failed shard names reach STDERR too (#854: a stdout-only pipe must not
#      swallow a red verdict), and a green run writes nothing there;
#   4. a narrowed child's [NARROWED] stages are tallied in the parent's banner,
#      so a narrowed parallel pass never reads as a full one;
#   5. each shard runs in its OWN process group (`set -m`), so a TERM to the
#      runner kills the shard's running stage too, not just its wrapper — the
#      interrupted-hook case that would otherwise orphan a CPU-bound stage;
#   6. a shard child can still trap SIGINT (the golem-watch cleanup tests run
#      inside a shard);
#   7. the log directory is removed afterwards.
#
# WHY IT SLICES. run_shards_parallel and _par_cleanup are sliced out of the REAL
# run-all.sh (the validate-run-all-reporting.sh idiom) and driven with a stub
# runner, so the test cannot drift from the code and never runs the real suite.
#
# Pure bash + coreutils; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN_ALL="$SCRIPT_DIR/run-all.sh"
REAL_BASH="$(command -v bash)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "run-all.sh --parallel shard runner (#1020)"

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/run-all-parallel-test.XXXXXX")"
trap 'command rm -rf "$SANDBOX"' EXIT

# The stub runner: `bash stub --shard <name> [--changed-files F]`. Behaviour per
# shard comes from control files in $CTL: <name>.rc, <name>.sleep, <name>.extra
# (lines to print). It records its argv to <name>.args.
STUB="$SANDBOX/stub-runner.sh"
cat >"$STUB" <<'STUB_EOF'
#!/usr/bin/env bash
s="$2"
printf '%s\n' "$*" >"$CTL/$s.args"
[ ! -f "$CTL/$s.sleep" ] || sleep "$(cat "$CTL/$s.sleep")"
printf '%s' "${LIBRARIAN_SKIP_LOG:-}" >"$CTL/$s.skiplog"
echo "LOG-OF-$s begin"
[ ! -f "$CTL/$s.extra" ] || cat "$CTL/$s.extra"
[ ! -f "$CTL/$s.pgid" ] || command ps -o pgid= -p $$ | tr -d ' ' >"$CTL/$s.pgid"
if [ -f "$CTL/$s.hang" ]; then
    echo $$ >"$CTL/$s.pid"
    sleep 30
fi
if [ -f "$CTL/$s.sigint" ]; then
    trap 'echo "TRAPPED-INT-$s"' INT
    kill -INT $$
    sleep 0.2
fi
echo "LOG-OF-$s end"
exit "$(cat "$CTL/$s.rc" 2>/dev/null || echo 0)"
STUB_EOF

# run_par <stream> <shard>... — run the REAL run_shards_parallel over the stub.
# stream: out (stdout), err (stderr only), rc (exit code).
run_par() {
    local stream="$1"
    shift
    local script='
        set -uo pipefail
        eval "$(command sed -n "/^_par_cleanup() {/,/^}/p" "$RUN_ALL_PATH")"
        eval "$(command sed -n "/^run_shards_parallel() {/,/^}/p" "$RUN_ALL_PATH")"
        _PAR_LOGDIR=""
        _PAR_PIDS=""
        _skip_log="${TEST_SKIP_LOG:-}"
        run_shards_parallel "$STUB_PATH" "$@"
    '
    local rc=0 out
    case "$stream" in
        out) out="$(RUN_ALL_PATH="$RUN_ALL" STUB_PATH="$STUB" "$REAL_BASH" -c "$script" _ "$@" 2>/dev/null)" || rc=$? ;;
        err) out="$(RUN_ALL_PATH="$RUN_ALL" STUB_PATH="$STUB" "$REAL_BASH" -c "$script" _ "$@" 2>&1 >/dev/null)" || rc=$? ;;
        rc)
            RUN_ALL_PATH="$RUN_ALL" STUB_PATH="$STUB" "$REAL_BASH" -c "$script" _ "$@" >/dev/null 2>&1 || rc=$?
            out="$rc"
            ;;
    esac
    printf '%s' "$out"
}

reset_ctl() {
    CTL="$SANDBOX/ctl"
    command rm -rf "$CTL" "$SANDBOX/tmp"
    command mkdir -p "$CTL" "$SANDBOX/tmp"
    export CTL
    export TMPDIR="$SANDBOX/tmp"
    unset PAR_CHANGED_FILES
}

test_functions_are_sliceable() {
    # Non-vacuity: if the slice anchors moved, every case below would eval an
    # empty string and fail confusingly — say so directly instead.
    assert_true "command grep -q '^run_shards_parallel() {' '$RUN_ALL'" \
        "run_shards_parallel is defined at column 0 in run-all.sh"
    assert_true "command grep -q '^_par_cleanup() {' '$RUN_ALL'" \
        "_par_cleanup is defined at column 0 in run-all.sh"
}

test_all_green_exits_zero() {
    reset_ctl
    assert_equals "0" "$(run_par rc a.sh b.sh c.sh)" "all shards green -> exit 0"
    local out
    out="$(run_par out a.sh b.sh c.sh)"
    assert_contains "$out" "All shards passed" "the green verdict is printed"
    assert_contains "$out" "LOG-OF-a.sh end" "shard a's log is printed"
    assert_contains "$out" "LOG-OF-c.sh end" "shard c's log is printed"
}

test_skip_log_reaches_every_shard() {
    # run-all.sh takes it out of the environment, so the parent must hand it on.
    reset_ctl
    export TEST_SKIP_LOG="$SANDBOX/skips here"
    run_par rc a.sh b.sh >/dev/null
    unset TEST_SKIP_LOG
    assert_equals "$SANDBOX/skips here" "$(cat "$CTL/a.sh.skiplog")" "shard a gets the skip log"
    assert_equals "$SANDBOX/skips here" "$(cat "$CTL/b.sh.skiplog")" "shard b gets the skip log"
}

test_green_run_is_silent_on_stderr() {
    reset_ctl
    assert_equals "" "$(run_par err a.sh b.sh c.sh)" \
        "a passing parallel run writes nothing to stderr"
}

test_red_middle_shard_fails_without_masking() {
    reset_ctl
    echo 1 >"$CTL/b.sh.rc"
    assert_equals "1" "$(run_par rc a.sh b.sh c.sh)" "a red middle shard -> exit 1"
    local out err
    out="$(run_par out a.sh b.sh c.sh)"
    err="$(run_par err a.sh b.sh c.sh)"
    assert_contains "$err" "[FAIL] b.sh" "the failed shard is named on stderr"
    assert_not_contains "$err" "[FAIL] a.sh" "a green shard is not named as failed"
    assert_contains "$out" "LOG-OF-c.sh end" \
        "the shard AFTER the red one still ran and its log is printed"
    assert_contains "$out" "[ok]   a.sh" "the green shards are reported green"
}

test_red_last_shard_fails() {
    # Pins that the wait loop reaches the LAST pid: a loop that stopped early
    # (or decided on the first result) would report this run green.
    reset_ctl
    echo 3 >"$CTL/c.sh.rc"
    assert_equals "1" "$(run_par rc a.sh b.sh c.sh)" "a red last shard -> exit 1"
    assert_contains "$(run_par err a.sh b.sh c.sh)" "[FAIL] c.sh" "the last shard is named"
}

test_logs_print_in_manifest_order() {
    # a finishes LAST, c first: the printed order must still be a, b, c.
    reset_ctl
    echo 1 >"$CTL/a.sh.sleep"
    local out rest
    out="$(run_par out a.sh b.sh c.sh)"
    rest="${out#*LOG-OF-a.sh begin}"
    assert_contains "$rest" "LOG-OF-b.sh begin" "b's log follows a's"
    rest="${rest#*LOG-OF-b.sh begin}"
    assert_contains "$rest" "LOG-OF-c.sh begin" "c's log follows b's"
    # And the logs are whole, not interleaved: a's end precedes b's begin.
    rest="${out#*LOG-OF-a.sh end}"
    assert_contains "$rest" "LOG-OF-b.sh begin" "a's log is printed whole before b's"
}

test_changed_files_forwarded_to_every_shard() {
    reset_ctl
    PAR_CHANGED_FILES="$SANDBOX/list with space.txt"
    export PAR_CHANGED_FILES
    run_par rc a.sh b.sh >/dev/null
    local s
    for s in a.sh b.sh; do
        assert_equals "--shard $s --changed-files $SANDBOX/list with space.txt" \
            "$(cat "$CTL/$s.args" 2>/dev/null)" "shard $s got --changed-files as ONE argument"
    done
    PAR_CHANGED_BASE=abc123
    export PAR_CHANGED_BASE
    run_par rc a.sh >/dev/null
    assert_equals "--shard a.sh --changed-files $SANDBOX/list with space.txt --changed-base abc123" \
        "$(cat "$CTL/a.sh.args" 2>/dev/null)" "the range base is forwarded with the list (#1875)"
    unset PAR_CHANGED_FILES PAR_CHANGED_BASE
}

test_no_changed_files_when_unset() {
    reset_ctl
    run_par rc a.sh >/dev/null
    assert_equals "--shard a.sh" "$(cat "$CTL/a.sh.args" 2>/dev/null)" \
        "no --changed-files is forwarded when narrowing is off"
}

test_narrowed_stages_are_tallied() {
    reset_ctl
    printf '[NARROWED] one — x\n[NARROWED] two — x\n' >"$CTL/a.sh.extra"
    printf '[NARROWED] three — x\n' >"$CTL/c.sh.extra"
    local out
    out="$(run_par out a.sh b.sh c.sh)"
    assert_contains "$out" "NARROWED RUN — 3 stage(s) were narrowed out; NOT a full pass" \
        "the parent banner tallies every shard's narrowed stages"
}

test_full_run_has_no_narrowed_banner() {
    reset_ctl
    assert_not_contains "$(run_par out a.sh b.sh)" "NARROWED RUN" \
        "a run with nothing narrowed does not claim to be narrowed"
}

test_shard_child_can_trap_sigint() {
    # A signal ignored on entry can never be re-trapped; pins that the launch
    # does not hand the shard an ignored SIGINT (golem-watch's cleanup tests
    # trap it inside a shard).
    reset_ctl
    : >"$CTL/b.sh.sigint"
    assert_contains "$(run_par out a.sh b.sh)" "TRAPPED-INT-b.sh" \
        "a shard child can install and receive its own SIGINT trap"
}

test_each_shard_gets_its_own_process_group() {
    reset_ctl
    : >"$CTL/a.sh.pgid"
    local mine shard
    mine="$(command ps -o pgid= -p $$ | tr -d ' ')"
    run_par rc a.sh >/dev/null
    shard="$(cat "$CTL/a.sh.pgid" 2>/dev/null)"
    assert_not_empty "$shard" "the stub recorded its process group"
    assert_true "[ -n '$shard' ] && [ '$shard' != '$mine' ]" \
        "the shard runs in a process group of its own (got $shard, caller $mine)"
}

test_term_kills_the_running_stage() {
    # The runner gets TERM while a shard's stage is mid-sleep. The stage itself
    # (the stub's bash, a grandchild) must die — a kill that reached only the
    # wrapper subshell would leave it running. Bounded polling, no fixed sleep.
    reset_ctl
    : >"$CTL/a.sh.hang"
    local script='
        set -uo pipefail
        eval "$(command sed -n "/^_par_cleanup() {/,/^}/p" "$RUN_ALL_PATH")"
        eval "$(command sed -n "/^run_shards_parallel() {/,/^}/p" "$RUN_ALL_PATH")"
        _PAR_LOGDIR=""
        _PAR_PIDS=""
        run_shards_parallel "$STUB_PATH" a.sh
    '
    RUN_ALL_PATH="$RUN_ALL" STUB_PATH="$STUB" "$REAL_BASH" -c "$script" >/dev/null 2>&1 &
    local runner=$! n=0 stage=""
    while [ "$n" -lt 50 ]; do
        stage="$(cat "$CTL/a.sh.pid" 2>/dev/null || true)"
        [ -z "$stage" ] || break
        sleep 0.1
        n=$((n + 1))
    done
    assert_not_empty "$stage" "the hanging stage started (non-vacuity)"
    kill -TERM "$runner" 2>/dev/null || true
    wait "$runner" 2>/dev/null || true
    n=0
    while [ "$n" -lt 30 ] && [ -n "$stage" ] && kill -0 "$stage" 2>/dev/null; do
        sleep 0.1
        n=$((n + 1))
    done
    if [ -n "$stage" ] && kill -0 "$stage" 2>/dev/null; then
        kill -KILL "$stage" 2>/dev/null || true
        assert_true "false" "TERM to the runner must kill the shard's running stage (pid $stage survived)"
    fi
}

test_log_dir_is_removed() {
    reset_ctl
    run_par rc a.sh b.sh >/dev/null
    local left
    left="$(command find "$SANDBOX/tmp" -name 'run-all-parallel.*' 2>/dev/null)"
    assert_equals "" "$left" "the per-run log directory is removed afterwards"
}

test_real_runner_rejects_parallel_with_shard() {
    local out rc=0
    out="$("$REAL_BASH" "$RUN_ALL" --parallel --shard 10 2>&1)" || rc=$?
    assert_equals "2" "$rc" "--parallel with --shard is a hard error"
    assert_contains "$out" "cannot be combined" "the error names the conflict"
}

test_real_runner_rejects_unknown_argument() {
    local out rc=0
    out="$("$REAL_BASH" "$RUN_ALL" --bogus-flag 2>&1)" || rc=$?
    assert_equals "2" "$rc" "a misspelt flag is a hard error, never a silent full run"
    assert_contains "$out" "unknown argument --bogus-flag" "the error names the argument"
    assert_not_contains "$out" "All test stages passed" "nothing ran"
}

run_test test_functions_are_sliceable "the parallel runner is sliceable from run-all.sh"
run_test test_all_green_exits_zero "all shards green -> exit 0, every log printed"
run_test test_skip_log_reaches_every_shard "every shard child gets the skip log (#1606)"
run_test test_green_run_is_silent_on_stderr "a green parallel run writes nothing to stderr"
run_test test_red_middle_shard_fails_without_masking "a red middle shard fails the run; later shards still report"
run_test test_red_last_shard_fails "a red LAST shard fails the run (every pid is waited on)"
run_test test_logs_print_in_manifest_order "logs print whole, in manifest order, whatever the finish order"
run_test test_changed_files_forwarded_to_every_shard "--changed-files reaches every shard as one argument"
run_test test_no_changed_files_when_unset "no --changed-files is forwarded when narrowing is off"
run_test test_narrowed_stages_are_tallied "the parent banner tallies narrowed stages across shards"
run_test test_full_run_has_no_narrowed_banner "a full parallel run makes no narrowed claim"
run_test test_each_shard_gets_its_own_process_group "each shard runs in its own process group (set -m)"
run_test test_term_kills_the_running_stage "TERM to the runner kills a shard's running stage, not just its wrapper"
run_test test_shard_child_can_trap_sigint "a shard child can trap SIGINT"
run_test test_log_dir_is_removed "the log directory is cleaned up"
run_test test_real_runner_rejects_parallel_with_shard "run-all.sh: --parallel + --shard is a hard error"
run_test test_real_runner_rejects_unknown_argument "run-all.sh: an unknown argument is a hard error"

generate_report
