#!/usr/bin/env bash
# Single entry point for the librarian test suite.
#
# The stage list lives in tests/shards/NN-<area>.sh, not here (#960). It used to
# be a ~95-line numbered comment block in this header, restating every dispatch
# below it — two lists of the same fact, which drifted (a gate could be renamed
# in one and not the other, and validate-okf-bundle-gate.sh had to assert both).
# Read tests/shards/ for what runs; `bash tests/run-all.sh --shard 10` runs one.
#
# Each stage is run to completion (no early exit) so a failure in one still
# lets the others report. Exits non-zero if any stage fails. No Docker; node +
# bash + coreutils only (jq is used opportunistically by the contract gate).

set -uo pipefail

# builtin: hermetic-env.sh defines `cd` further down (SC2218 in shellcheck 0.11).
SCRIPT_DIR="$(builtin cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Scrub git's hook-exported environment ONCE for the whole suite. A git hook
# (lefthook pre-push runs this entry point) exports GIT_DIR / GIT_WORK_TREE /
# GIT_INDEX_FILE / … into its child's environment; a test that shells out to
# `git` for a sandbox it built with `cd $sb` then silently resolves against the
# OUTER repo instead, because an inherited GIT_DIR overrides cwd-based discovery.
# That is a whole CLASS of "passes on a bare `bash tests/run-all.sh`, fails under
# `git push`" flakes (each individual test also scrubs where it must, but a
# missed site reopens it — so we belt-and-suspenders scrub here at the single
# entry point CI and the hook share, making the suite hook-environment-agnostic).
# `git rev-parse` any value we need is re-derived cwd-locally by the tests
# themselves. Unexport, don't just blank: a blank GIT_DIR="" still overrides
# discovery. Names mirror config.sh's PATH-redirect scrub class (#279/#328).
for _gv in GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX \
    GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES; do
    unset "$_gv" 2>/dev/null || true
done
unset _gv

# Same idea for the developer shell: BASH_ENV and env-injected git config, which
# CI never sets (#1274). harness.sh sources this too; doing it here also covers
# the gates that do not source the harness.
# shellcheck source=tests/lib/hermetic-env.sh
. "$SCRIPT_DIR/lib/hermetic-env.sh"

rc=0

# Names of the stages that FAILED, one per line, accumulated by run_stage (#854).
# A plain newline-delimited string rather than an array: bash-3.2 clean per the
# repo's portability floor, and the summary wants it as text anyway.
failed_stages=""

# Reserved exit code a stage returns to mean "did NOT run" (see run_stage below).
# Kept in sync with the same constant in tests/lint-python.sh.
SKIP_EXIT_CODE=77

# Diagnostic markers. A stage that hangs otherwise takes the whole job to the CI
# job-level timeout (15m) with no indication of WHICH stage stalled — and GitHub
# purges timed-out-job logs, so the culprit is unrecoverable afterward. The
# `[>>] <stage> :: entering at HH:MM:SS` line makes the LAST such line in the live
# log name the hung stage; `[ok] <stage> (Ns)` gives per-stage elapsed for
# spotting a slow (not yet hung) stage before it crosses the limit.
#
# NB: deliberately NO per-stage `timeout` wrapper. Some stages
# (validate-golem-watch.sh) deliver a GROUP signal (`kill -INT -<pgid>`) to
# exercise cleanup traps; wrapping the stage in `timeout`/`setsid` perturbs the
# process-group topology that delivery depends on and can make an escaped SIGINT
# kill run-all itself (exit 130). Markers alone name the culprit without touching
# signal behaviour — the robust minimal win. (A safe per-stage kill-budget is a
# follow-up once the golem-watch group-signal path is itself made CI-robust.)
#
# Skip reporting (#538): a stage that could not run — its linter is absent —
# exits with the reserved sentinel SKIP_EXIT_CODE (77, the autotools SKIP
# convention) and is rendered `[SKIP] … did not run`, NOT `[ok]`. Before this,
# tests/lint-python.sh's skip-if-absent branch exited 0 and the summary printed
# `[ok] Python lint + format (ruff) (0s)` — indistinguishable from a real pass,
# so the gate sat vacuous and unnoticed on a host with no ruff. A skip does not
# fail the suite (rc is untouched); it just stops lying about having run. Any
# future skip-if-absent gate gets the same treatment by returning 77.
#
# Step-summary escalation (#741). The `[SKIP]` line above fixes the confusion
# between "passed" and "did not run" only for someone READING the log. A gate
# that has quietly stopped running for weeks still looks like a gate that keeps
# passing to anyone glancing at a green check — the log line is buried in
# thousands of others and nobody scrolls a job that succeeded. So on GitHub the
# skip is also written to $GITHUB_STEP_SUMMARY, which renders on the run page
# itself. That is the whole point of the sentinel carried one surface further
# out: 77 stopped the gate lying to the log, this stops it lying to the summary.
#
# Emission is conditional on $GITHUB_STEP_SUMMARY being set and non-empty, so a
# local `just test` is completely unaffected — no file is created, nothing is
# printed differently. The `:-` is load-bearing, not defensive style: this
# script runs under `set -u` (above), where a bare `$GITHUB_STEP_SUMMARY` off
# GitHub is a FATAL unbound-variable error that would abort the whole suite at
# the first skipped gate. `:-` covers unset and empty in the same test.
#
# The header is written LAZILY, on the first skip only, tracked by a plain flag
# variable. Two properties, both deliberate: a run with no skips adds no section
# at all (an empty "Skipped gates" heading would be its own small lie), and a
# run with several adds one heading over a list rather than repeating it. A
# plain string flag rather than an associative array keeps this bash-3.2 clean
# per the repo's portability floor.
_skips_header_written=""

# LIBRARIAN_SKIP_LOG (#1606): a file that gets the label of every skipped stage,
# one per line. The pre-push hook reads it before recording a pass for CI. Taken
# out of the environment at once, so a gate that runs this runner on fixture
# stages cannot write their skips into the real log.
_skip_log="${LIBRARIAN_SKIP_LOG:-}"
unset LIBRARIAN_SKIP_LOG

# Append one skipped stage to LIBRARIAN_SKIP_LOG when it is set, and to the
# GitHub run-page summary when on GitHub.
#
# Failures are absorbed with `|| true`: the summary is a REPORTING nicety, and a
# read-only or full $GITHUB_STEP_SUMMARY must never turn a skipped stage into a
# failed suite. Losing the line is the correct degradation — the `[SKIP]` stdout
# line above still carries the signal.
#
# `2>/dev/null` comes BEFORE the append, and the order is load-bearing. Bash
# applies redirections left to right, so the familiar `>>"$f" 2>/dev/null`
# spelling opens the file FIRST — and when that open fails, the shell's
# "Is a directory" / "Permission denied" diagnostic is written to the stderr
# still in effect, i.e. the terminal. The failure is absorbed but its noise is
# not, which puts an alarming-looking error in the middle of a suite that is
# otherwise fine. Redirecting stderr first means the diagnostic lands in
# /dev/null along with everything else.
#
# `${_skips_header_written:-}` BELOW IS NOT BELT-AND-BRACES. The function's first
# line already guards $GITHUB_STEP_SUMMARY defensively; reading the flag bare on
# the very next line contradicted that, and under `set -u` an out-of-scope read
# is fatal rather than falsy. The top-level initialisation above covers the
# normal runner path — but this function is routinely SLICED out of this file
# with `sed` and eval'd in isolation (validate-skip-visibility.sh and
# validate-lint-gates.sh both do it), and a sed-extracted function body does not
# carry a top-level assignment. So every slicer had to hand-carry the
# declaration or die; matching the guard style retires that for all of them.
#
# The bug could only ever appear on CI: the whole branch is gated on
# $GITHUB_STEP_SUMMARY, which is set on a GitHub runner and nowhere else, so a
# local run returns before touching the flag. tests/validate-skip-visibility.sh
# pins it — deliberately slicing the function WITHOUT the initialisation.
note_skip_in_step_summary() {
    # The skip log comes first: it is wanted off GitHub too, and every skip path
    # calls this function, including the node-absent one in 30-scanners.sh.
    # `:-` for the sliced copies, as for the flag below.
    # A failed write turns the log into a DIRECTORY: the reader must not see
    # "no skips", and a later skip must not recreate the file without this one.
    [ -z "${_skip_log:-}" ] || printf '%s\n' "$1" 2>/dev/null >>"$_skip_log" ||
        { rm -f "$_skip_log" && mkdir "$_skip_log"; } 2>/dev/null || :
    [ -n "${GITHUB_STEP_SUMMARY:-}" ] || return 0
    if [ -z "${_skips_header_written:-}" ]; then
        _skips_header_written=1
        {
            printf '\n### Skipped gates\n\n'
            printf 'These gates did NOT run — their tooling was unavailable. '
            printf 'A gate that skips persistently is not a gate.\n\n'
        } 2>/dev/null >>"$GITHUB_STEP_SUMMARY" || true
    fi
    printf -- '- **%s** — did not run (exit %s)\n' "$1" "$SKIP_EXIT_CODE" \
        2>/dev/null >>"$GITHUB_STEP_SUMMARY" || true
}

run_stage() {
    local label="$1"
    shift
    # Pre-push narrowing (#1020). NARROW_ACTIVE is set only by a run that was
    # given --changed-files AND passed every fail-open check (tests/lib/narrow.sh);
    # unset — CI, `just test`, and every sed-sliced copy of this function — it is
    # a no-op, so narrow_gate is never called where it is not defined.
    if [ -n "${NARROW_ACTIVE:-}" ] && ! narrow_gate "$label"; then
        return 0
    fi
    printf '\n========================================\n'
    printf '  %s\n' "$label"
    printf '========================================\n'
    printf '[>>] %s :: entering at %s\n' "$label" "$(date -u +%H:%M:%S 2>/dev/null || echo '?')"
    local _start _end _elapsed
    _start="$(date +%s 2>/dev/null || echo 0)"
    # Capture the exit STATUS, not just pass/fail: 77 is a third outcome and an
    # `if "$@"; then` discards the code that distinguishes it from a failure.
    local _rc=0
    "$@" || _rc=$?
    _end="$(date +%s 2>/dev/null || echo 0)"
    _elapsed=$((_end - _start))
    if [ "$_rc" -eq 0 ]; then
        printf '[ok] %s (%ss)\n' "$label" "$_elapsed"
    elif [ "$_rc" -eq "$SKIP_EXIT_CODE" ]; then
        printf '[SKIP] %s — did not run (%ss)\n' "$label" "$_elapsed"
        note_skip_in_step_summary "$label"
    else
        printf '[FAIL] %s (%ss)\n' "$label" "$_elapsed"
        rc=1
        # `:-` so run_stage stays self-contained. The suite always initialises
        # failed_stages above, but tests/validate-lint-gates.sh SLICES this
        # function out of the source and eval's it alone under `set -u`, where a
        # bare $failed_stages is a fatal unbound-variable error — which would
        # break that gate's pass/fail rendering cases from a distance.
        failed_stages="${failed_stages:-}${label}
"
    fi
}

# --- Stage dispatch: the shard manifest (#960) -------------------------------
#
# The ~96 stages used to be listed inline here and run strictly in sequence,
# which was 97% of CI wall clock (22m03s of a 22m47s run). They now live in
# tests/shards/NN-<area>.sh so ci.yml can run them as a matrix.
#
# THE MANIFEST IS EXPLICIT AND ORDERED, NEVER A GLOB — same rule and same reason
# as tests/lib/fragments.sh and the workflow.src/ manifests. source_shards fails
# the suite in BOTH directions (a shard on disk nobody listed, a listed shard
# that is missing), because a glob would let a whole area of the suite stop
# running while every shard still reported green.
#
# Keep this a column-0, double-quoted one-liner: bin/ci-select.sh (#1329) READS
# it to enumerate the manifest the way run-all.sh does, and fails to full when
# it cannot find it.
SHARDS="10-portability.sh 20-golem.sh 30-scanners.sh 40-delivery.sh 50-lint-parity.sh"

# shellcheck source=tests/lib/shards.sh
source "$SCRIPT_DIR/lib/shards.sh"

# WHICH SHARDS THIS INVOCATION RUNS. Default: all of them, in order — so `just
# test` and a bare `bash tests/run-all.sh` are unchanged in behaviour, which is
# AC1. (The pre-push hook adds --parallel and --changed-files; see
# bin/prepush-quality-gates.sh.) `--shard NN-name.sh` (or a bare prefix
# like `10`) runs exactly one, which is what the CI matrix passes.
#
# An unknown shard is a HARD ERROR, not an empty run. A typo'd matrix entry that
# silently ran nothing would report success for a shard that never executed —
# the #906 failure this whole issue is trying not to reproduce.
SELECTED="$SHARDS"
PARALLEL=""
CHANGED_FILES=""
CHANGED_BASE=""
_shard_flag=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --shard)
            [ "$#" -ge 2 ] || {
                command printf 'FATAL: --shard needs a shard name\n' >&2
                exit 2
            }
            SELECTED=""
            for _s in $SHARDS; do
                case "$_s" in
                    "$2" | "$2".sh | "$2"-*) SELECTED="$_s" ;;
                esac
            done
            [ -n "$SELECTED" ] || {
                command printf 'FATAL: unknown shard %s (have: %s)\n' "$2" "$SHARDS" >&2
                exit 2
            }
            _shard_flag=1
            command printf 'Running shard: %s\n' "$SELECTED"
            shift 2
            ;;
        --parallel)
            PARALLEL=1
            shift
            ;;
        --changed-files)
            [ "$#" -ge 2 ] || {
                command printf 'FATAL: --changed-files needs a file listing changed paths\n' >&2
                exit 2
            }
            CHANGED_FILES="$2"
            shift 2
            ;;
        --changed-base)
            [ "$#" -ge 2 ] || {
                command printf 'FATAL: --changed-base needs the commit the changed paths are measured from\n' >&2
                exit 2
            }
            CHANGED_BASE="$2"
            shift 2
            ;;
        *)
            # An unknown flag is a hard error for the same reason an unknown
            # shard is: silently ignoring `--bogus-flag` would run something other
            # than what the caller asked for and still report on it.
            command printf 'FATAL: unknown argument %s (have: --shard NAME, --parallel, --changed-files FILE, --changed-base SHA)\n' "$1" >&2
            exit 2
            ;;
    esac
done
if [ -n "$PARALLEL" ] && [ -n "$_shard_flag" ]; then
    command printf 'FATAL: --parallel runs every shard; it cannot be combined with --shard\n' >&2
    exit 2
fi

# --- Pre-push narrowing (#1020) ----------------------------------------------
# `--changed-files FILE` narrows the run to the stages those paths can affect.
# It is a TEXT-MATCH APPROXIMATION and a fast early signal only — CI's full
# matrix is the coverage guarantee. The mapping, the always-run set, and the
# fall-back-to-full rules live in tests/lib/narrow.sh (read its header).
# `--changed-base SHA` is the commit that list was measured from. It only lets a
# split suite read its own entry point's diff (tests/lib/fragment-select.sh,
# #1875); without it that suite runs every fragment. It does nothing alone.
# shellcheck source=tests/lib/narrow.sh
. "$SCRIPT_DIR/lib/narrow.sh"
# Only a run that passes narrow_init's fail-open checks below may scope the
# per-file lints. A PREPUSH_CHANGED_FILES inherited from the caller's
# environment (a stale export, a wrapper, CI) would otherwise silently narrow a
# FULL run's lints while it still reported a full pass.
unset PREPUSH_CHANGED_FILES
unset PREPUSH_CHANGED_BASE
if [ -n "$CHANGED_FILES" ]; then
    # Enumerate the WHOLE manifest, not just $SELECTED: a `--shard X` child of
    # --parallel must judge "is this path mapped by any stage?" against every
    # shard, or a path mapped only in a sibling shard reads as unmapped and the
    # child silently runs its whole shard. Labels are unique across shards
    # (validate-shards enforces it), so the selection table is still exact for
    # the stages this invocation actually dispatches.
    # shellcheck disable=SC2086  # SHARDS is a list
    narrow_init "$CHANGED_FILES" "$(cd "$SCRIPT_DIR/.." && pwd)" "$SCRIPT_DIR" \
        "$SCRIPT_DIR/shards" $SHARDS
    if [ -n "$NARROW_ACTIVE" ]; then
        # The two per-file lints scan only the changed scripts (they still run
        # their own negative fixtures). Unset — every non-narrowed run — they
        # scan the whole corpus exactly as before.
        PREPUSH_CHANGED_FILES="$CHANGED_FILES"
        export PREPUSH_CHANGED_FILES
        if [ -n "$CHANGED_BASE" ]; then
            PREPUSH_CHANGED_BASE="$CHANGED_BASE"
            export PREPUSH_CHANGED_BASE
        fi
    fi
fi

# --- Parallel shards (#1020) --------------------------------------------------
# `--parallel` runs every shard as its own child `run-all.sh --shard X`, all at
# once, the way the CI matrix does — so the local cost is the slowest leg, not
# the sum of them all.
#
# WHY IT IS SAFE TO SHARE ONE CHECKOUT: every stage scratches in mktemp, and the
# only suites that mutate shared state (golem-sandbox.sh creates and removes git
# worktrees) are confined to ONE shard, 20-golem, where they stay sequential.
# validate-shards.sh::test_worktree_mutating_stages_share_one_shard enforces
# that confinement; this mode depends on it. Never move such a suite out.
#
# WHY `set -m` AROUND THE LAUNCH. Job control puts each shard in its OWN process
# group. That is what lets cleanup kill a shard's whole tree — the stage it is
# running included — with one `kill -- -PGID`; without it only the shard's
# wrapper subshell dies and the running stage is orphaned, still burning CPU
# after the hook was interrupted. It also keeps a stage's group signal (the
# golem-watch tests deliver `kill -INT -<pgid>`) inside its own shard, never
# reaching this parent or a sibling. Secondary: with job control off, a bare
# `cmd &` starts with SIGINT IGNORED (measured, SigIgn bit 2), and a signal
# ignored on entry can never be re-trapped; the `( ... ) &` form used here does
# not inherit that on bash 5, but `set -m` makes it hold by construction rather
# than by launch shape.
#
# THE VERDICT WAITS FOR EVERY SHARD. bash 3.2 has no `wait -n`, so it waits on
# each PID in manifest order and only then decides: one red shard never hides
# another (CI's `fail-fast: false`, for the same reason). Each shard's output
# goes to its own log and is printed whole, in manifest order — several
# interleaved streams of thousands of lines would be unreadable.
_PAR_LOGDIR=""
_PAR_PIDS=""
_par_cleanup() {
    local _p
    for _p in ${_PAR_PIDS:-}; do
        kill -TERM -- "-$_p" 2>/dev/null || kill -TERM "$_p" 2>/dev/null || true
    done
    [ -z "${_PAR_LOGDIR:-}" ] || command rm -rf "$_PAR_LOGDIR"
    _PAR_PIDS=""
    _PAR_LOGDIR=""
}

run_shards_parallel() {
    local runner="$1"
    shift
    local s pid prc secs log failed="" i=0 overall=0 started ended narrowed=0 n
    local pids="" names=""
    _PAR_LOGDIR="$(command mktemp -d "${TMPDIR:-/tmp}/run-all-parallel.XXXXXX")" || {
        command printf 'FATAL: cannot create a log directory for --parallel\n' >&2
        return 1
    }
    trap '_par_cleanup' EXIT
    trap '_par_cleanup; trap - EXIT; exit 130' INT
    trap '_par_cleanup; trap - EXIT; exit 143' TERM
    started="$(date +%s 2>/dev/null || echo 0)"
    set -m
    for s in "$@"; do
        log="$_PAR_LOGDIR/$s.log"
        (
            _t0="$(date +%s 2>/dev/null || echo 0)"
            LIBRARIAN_SKIP_LOG="${_skip_log:-}" bash "$runner" --shard "$s" \
                ${PAR_CHANGED_FILES:+--changed-files "$PAR_CHANGED_FILES"} \
                ${PAR_CHANGED_BASE:+--changed-base "$PAR_CHANGED_BASE"} </dev/null
            _r=$?
            _t1="$(date +%s 2>/dev/null || echo 0)"
            command printf '%s\n' "$((_t1 - _t0))" >"$_PAR_LOGDIR/$s.secs"
            exit "$_r"
        ) >"$log" 2>&1 &
        pids="$pids $!"
        _PAR_PIDS="$pids"
        names="$names $s"
        command printf '[>>] shard %s started (pid %s)\n' "$s" "$!"
    done
    set +m
    set -- $names
    for pid in $pids; do
        prc=0
        wait "$pid" || prc=$?
        eval "_par_rc_$i=$prc"
        i=$((i + 1))
    done
    ended="$(date +%s 2>/dev/null || echo 0)"
    _PAR_PIDS=""

    i=0
    for s in "$@"; do
        eval "prc=\$_par_rc_$i"
        command printf '\n################################################################\n'
        command printf '##  shard %s — full log\n' "$s"
        command printf '################################################################\n'
        command cat "$_PAR_LOGDIR/$s.log" 2>/dev/null
        i=$((i + 1))
    done

    command printf '\n========================================\n'
    command printf '  Parallel shards (%ss wall clock)\n' "$((ended - started))"
    command printf '========================================\n'
    i=0
    for s in "$@"; do
        eval "prc=\$_par_rc_$i"
        secs="$(command cat "$_PAR_LOGDIR/$s.secs" 2>/dev/null || echo '?')"
        if [ "$prc" -eq 0 ]; then
            command printf '  [ok]   %s (%ss)\n' "$s" "$secs"
        else
            command printf '  [FAIL] %s (%ss, exit %s)\n' "$s" "$secs" "$prc"
            failed="$failed$s
"
            overall=1
        fi
        n="$(command grep -c '^\[NARROWED\]' "$_PAR_LOGDIR/$s.log" 2>/dev/null)" || n=0
        narrowed=$((narrowed + ${n:-0}))
        i=$((i + 1))
    done
    if [ "$narrowed" -gt 0 ]; then
        command printf '  NARROWED RUN — %s stage(s) were narrowed out; NOT a full pass\n' "$narrowed"
        command printf '  (text-match approximation; a full run of the merge head is the guarantee)\n'
    fi
    if [ "$overall" -ne 0 ]; then
        # The failed-shard names again on stderr, which a stdout-only pipe
        # cannot swallow (#854's reasoning, one level up).
        failed="$(
            command printf '\n  One or more shards FAILED (see each shard log above):\n'
            command printf '%s' "$failed" | while IFS= read -r s; do
                [ -n "$s" ] && command printf '  [FAIL] %s\n' "$s"
            done
        )"
        command printf '%s\n' "$failed"
        command printf '%s\n' "$failed" >&2
    else
        command printf '  All shards passed\n'
    fi
    _par_cleanup
    trap - EXIT INT TERM
    return "$overall"
}

if [ -n "$PARALLEL" ]; then
    PAR_CHANGED_FILES=""
    PAR_CHANGED_BASE=""
    if [ -n "$NARROW_ACTIVE" ]; then
        # The parent already decided narrowing is sound; the children re-derive
        # the same selection from the same list (2-3s each) to gate their stages.
        PAR_CHANGED_FILES="$CHANGED_FILES"
        PAR_CHANGED_BASE="$CHANGED_BASE"
    fi
    # shellcheck disable=SC2086  # SHARDS is a list
    run_shards_parallel "$SCRIPT_DIR/run-all.sh" $SHARDS
    exit $?
fi

# THE PARTITION GATE RUNS FIRST, AND IN EVERY SHARD.
#
# It validates the manifest itself: that no shard file is unlisted, no listed
# shard is missing, no stage is claimed twice, and every tests/*.sh gate is
# dispatched by SOME shard. Running it in every shard rather than pinning it to
# one is deliberate — a matrix entry that silently ran nothing would otherwise be
# reported only by whichever shard happened to own the gate, and that shard is
# exactly the one that might not be running. It costs ~1s.
#
# Before source_shards, so a broken manifest is reported as a failed stage rather
# than as source_shards' bare FATAL abort with no suite summary.
run_stage "Shard partition (manifest + coverage)" bash "$SCRIPT_DIR/validate-shards.sh"

# shellcheck disable=SC2086  # word splitting is the point: SELECTED is a list
source_shards "$SCRIPT_DIR/shards" $SELECTED

# Render the end-of-run verdict (#854).
#
# WHY THE FAILURE HALF ALSO GOES TO STDERR. The natural way to read a suite that
# emits thousands of lines is `bash tests/run-all.sh | tail -45` — and a pipeline
# exits with the status of its LAST command, so the caller sees `tail`'s 0 no
# matter how red the suite was. A script cannot fix that from the inside: the
# `set -o pipefail` that would is a property of the INVOKING shell. What it can
# do is make the failure impossible to lose. stderr is not part of a stdout-only
# pipe, so mirroring the verdict there puts it on the terminal even when stdout
# has been piped, redirected, or truncated by `head`. Observed failure this
# closes: a run whose "Markdown lint (.claude/memory/)" stage failed reported
# exit 0 through `| tail`, and only a ~9-minute re-run with output captured to a
# file revealed it.
#
# This is the 77/[SKIP] hazard reached by another route — "a silent skip is
# indistinguishable from a pass" — except in the more dangerous direction, green
# when red, which is what an agent or script keys off before committing.
#
# THE PASSING PATH STAYS SILENT ON STDERR, deliberately. A mirror that also
# announced success would put text on stderr on every green run, which trains
# every caller to ignore the stream and costs exactly the signal this exists to
# add. Failure is the only thing worth interrupting for.
#
# THE FAILED-STAGE NAMES PRINT LAST, after the banner, for the same reason the
# mirror exists: `| tail -N` keeps the END of the output, so putting the list
# there means a truncating reader sees WHICH stage died rather than only that
# something did. stdout keeps the full verdict too — unchanged for anyone
# already reading it.
print_summary() {
    local _line
    printf '\n========================================\n'
    if [ "$rc" -eq 0 ]; then
        if [ -n "${NARROW_ACTIVE:-}" ]; then
            printf '  All SELECTED test stages passed (NARROWED RUN — not a full pass)\n'
            printf '========================================\n'
            return 0
        fi
        printf '  All test stages passed\n'
        printf '========================================\n'
        return 0
    fi
    printf '  One or more test stages FAILED\n'
    printf '========================================\n'
    printf '%s' "${failed_stages:-}" | while IFS= read -r _line; do
        [ -n "$_line" ] || continue
        printf '  [FAIL] %s\n' "$_line"
    done
    printf '\nExit code is %s. NOTE: piping this suite (`| tail`, `| grep`)\n' "$rc"
    printf 'discards it — the pipeline reports the LAST command status. Capture\n'
    # In-tree, not /tmp: two checkouts on one host would share that log (#1714).
    printf 'instead:  mkdir -p .claude/tmp\n'
    printf '          tests/run-all.sh > .claude/tmp/run.log 2>&1; echo $?\n'
}

# Emit the verdict on every stream that must carry it. The stream DECISION lives
# here rather than at the call site so it is testable: tests/validate-run-all-
# reporting.sh slices this function out of the source and runs it over synthetic
# stages. A call site that inlined `|| print_summary >&2` would leave the test
# supplying the mirror itself — the fixture would then pass with the mirror
# removed, which is the tautology this split exists to prevent.
emit_summary() {
    print_summary
    # The failure half again on stderr, which a stdout-only pipe cannot swallow.
    [ "$rc" -eq 0 ] || print_summary >&2
}

narrow_banner
emit_summary

exit "$rc"
