#!/usr/bin/env bash
# bounded_run BEHAVIOR (issue #961).
#
# tests/lint-bounded-run-sync.sh pins that the two copies are byte-identical and
# depend on no GNU coreutils. Neither is a claim that the bound WORKS — that was
# the gap #961 fell through: the helper was well-tested as text and untested as
# behaviour, so a bound that stopped bounding was invisible for as long as it
# took someone to sit through a 15-minute stall.
#
# THE DEFECT THIS PINS. `bounded_run` kills the process it is bounding, but a
# command substitution does not return until every descendant has closed the
# pipe's write end. The subject used to inherit the caller's stdout — which
# inside `out="$(bounded_run …)"` IS that pipe — so any grandchild outliving the
# signal blocked `$( )` indefinitely, and the 124-normalization one line later
# never ran.
#
# Measured on PR #963's CI: a --watch case PASSed at 20:01:27, the next line
# appeared at 20:16:27, and the job died at its timeout-minutes cap. On an idle
# runner: contention makes it likelier, it is not required. The holders were
# `sleep 3600` watchdogs reparented to init — forked by bounded_run itself.
#
# EVERY CASE HERE IS OUTER-BOUNDED. A regression makes these hang by
# construction, and a test that can wedge the suite it guards is worse than the
# bug (validate-golem-watch.sh § the retired INT case). The outer bound is
# `timeout` where present, and the case SKIPS where it is not — deliberately the
# one place in this repo that may depend on GNU timeout, because bounding a test
# OF bounded_run with bounded_run would be circular.
#
# Pure bash + coreutils. bash-3.2 clean.
#
# THIS FILE IS A THIN ENTRY POINT (issue #1531, the #564 split-suite shape). The
# cases live in per-area fragments under tests/validate-bounded-run/: 10-core.sh
# (capture, relay, availability, the #1488 fork window) and 20-teardown-wait.sh
# (the #1508 $ready wait). The explicit fragment list below fixes the source
# order and is guarded, so an unwired fragment cannot silently contribute zero
# tests. The outer-bound helpers both fragments use live here.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

REAL_BASH="$(command -v bash)"
# shellcheck disable=SC2034  # consumed by the sourced fragments, not by this file
BR="$REPO_ROOT/bin/bounded-run.sh"

test_suite "bounded_run behavior (#961)"

# outer_bound <secs> <script> — run <script> under an INDEPENDENT bound and
# print "TIMEDOUT" if it did not finish. Uses timeout(1) on purpose; see header.
outer_bound() {
    local secs="$1" script="$2" rc=0
    command timeout "$secs" "$REAL_BASH" -c "$script" 2>&1 || rc=$?
    [ "$rc" = "124" ] && command printf 'TIMEDOUT\n'
    return 0
}

have_outer_bound() { command -v timeout >/dev/null 2>&1; }

# write_lingering_subject <file> <real-sleep> <log> <line> — write a subject that,
# on TERM, exits only once <log> holds <line> (a grep -E whole-line pattern).
# bounded_run's teardown KILLs the watcher's escalation sleep as soon as the
# subject exits, so the subject has to outlive the stub's log write. A fixed
# linger would be a bet on host load (#1558). The wait gives up after about 10s,
# so a line that never comes fails the caller's staging assertion.
write_lingering_subject() {
    command cat >"$1" <<SUBJECT
on_term() {
    kill "\$bg" 2>/dev/null
    i=0
    while [ "\$i" -lt 100 ] && ! grep -Eqx '$4' '$3' 2>/dev/null; do
        '$2' 0.1
        i=\$((i + 1))
    done
    exit 1
}
trap on_term TERM
'$2' 30 &
bg=\$!
wait
SUBJECT
}

# --- Area fragments ---------------------------------------------------------

# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"

source_fragments "$SCRIPT_DIR/validate-bounded-run" \
    10-core.sh \
    20-teardown-wait.sh

# --- Run all tests ----------------------------------------------------------

run_fragment_test test_capture_returns_when_a_grandchild_survives \
    "the capture returns when a grandchild outlives the bound (#961)"
run_fragment_test test_no_long_lived_orphan_holds_the_pipe \
    "no backgrounded grandchild holds the capture open (#961)"
run_fragment_test test_fast_command_is_not_delayed \
    "a fast command is not held for the full bound (note 1)"
run_fragment_test test_exit_status_is_the_subjects \
    "the subject's own exit status is returned"
run_fragment_test test_stderr_is_relayed \
    "the subject's stderr is relayed to a 2>&1 caller"
run_fragment_test test_streams_stay_apart \
    "stdout and stderr are relayed apart, never merged (#1424)"
run_fragment_test test_available_requires_the_relay \
    "bounded_run_available is false when cat (the output relay) is missing (#1097)"
run_fragment_test test_watcher_teardown_runs_no_inherited_exit_trap \
    "the watcher teardown never runs the caller's EXIT trap (note 5, #1488)"
run_fragment_test test_watcher_sleep_is_reaped \
    "the watcher's sleep is reaped, not orphaned (note 5, #1488)"
run_fragment_test test_timeout_is_not_stretched_by_the_watcher \
    "a timed-out call is not held for the escalation sleep (note 5, #1488)"
run_fragment_test test_unwritable_ready_does_not_hold_the_bound \
    "an unwritable ready file ends the watcher, not the bound (note 5, #1488)"
run_fragment_test test_unwritable_ready_reaps_the_sleep_in_posix_mode \
    "under set -o posix, an unwritable ready file still reaps the sleep (note 5, #1488)"
run_fragment_test test_watcher_stopped_before_ready_is_bounded \
    "a watcher stopped before \$ready neither spins nor holds the caller (#1508)"
run_fragment_test test_odd_bound_spellings_still_cap_the_wait \
    "fractional and zero-padded bounds still reach the poll budget (#1508)"
run_fragment_test test_signalling_a_gone_watcher_does_not_end_the_caller \
    "a watcher that is already gone does not end a set -e caller"
run_fragment_test test_killed_watcher_is_not_announced \
    "a KILLed watcher is not announced on the caller's stderr (#1627)"
run_fragment_test test_subject_wait_keeps_the_callers_stderr \
    "the subject's wait keeps the caller's stderr (#1627)"
run_fragment_test test_integer_only_sleep_fallback_is_charged_a_second \
    "an integer-only sleep's fallback is charged a full second of budget"
run_fragment_test test_runs_under_posix_sh \
    "the helper sources and runs under POSIX sh, as the justfile uses it (#1508)"
run_fragment_test test_watcher_stopped_after_ready_is_bounded \
    "a watcher stopped after \$ready is released by CONT (#1508)"
run_fragment_test test_timeout_escalation_sleep_is_reaped \
    "a timed-out call leaves no escalation sleep behind (#1508)"

generate_report
