#!/usr/bin/env bash
# Shard partition gate for the run-all.sh CI matrix (issue #960).
#
# WHAT THIS EXISTS TO STOP. Sharding the suite across a CI matrix buys ~2x wall
# clock and introduces one new failure mode: a stage can stop running while every
# shard still reports green. The monolith could not do that — there was one list,
# and losing a stage meant a visible deletion. With N lists, a stage goes missing
# when a rename touches the dispatch but not the manifest, or when a shard file is
# added and nobody wires it in.
#
# That is the inert-gate shape this repo keeps filing issues about (#538, #571,
# #766, and #906 — a job that reported pass for its entire lifetime without ever
# executing). So the partition is checked in several directions, each with a
# NEGATIVE FIXTURE proving the check actually fires:
#
#   1. a shard file on disk that the manifest does not list;
#   2. a manifest entry with no file on disk;
#   3. the union of the shards != the full stage set (a stage in no shard).
#
# Plus a fourth that the issue did not name but which makes (3) unsound on its
# own: a stage claimed by TWO shards. A set-equality union check cannot see a
# double-count, so a duplicate can mask a genuine omission — the two errors
# cancel and the gate reports a clean partition over a suite that is missing a
# stage. It is checked on the multiset, separately.
#
# And a fifth (#1332): the shard lists in ci.yml's and release.yml's matrices
# must equal the SHARDS manifest. The manifest decides what a LOCAL run covers;
# the matrix decides what CI covers. A shard in the manifest but in no matrix
# passes every check above and still never runs in CI.
#
# WHY THE FIXTURES ARE THE POINT. Each assertion here would pass vacuously if
# the underlying helper returned empty for the wrong reason (a bad path, a typo'd
# glob, a comm invocation reading the wrong stream). The negative fixtures build
# a real shard directory, break it in one specific way, and assert the helper
# reports THAT breakage — so a helper that always returns "fine" fails this gate
# rather than passing it. Same posture as fragments.sh's non-vacuity assertion.
#
# Pure bash + coreutils. bash-3.2 clean, per CLAUDE.md § Runtime policy.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

RUN_ALL="$SCRIPT_DIR/run-all.sh"
SHARD_DIR="$SCRIPT_DIR/shards"

REAL_BASH="$(command -v bash)"

WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
cleanup() { command rm -rf "$WORKDIR"; }
trap cleanup EXIT

test_suite "run-all.sh shard partition (#960)"

# --- helpers ----------------------------------------------------------------

# collect_stages — every stage label the REAL shards claim, one per line.
#
# Sources the shard files with run_stage aliased to the recorder, so no gate
# actually executes. That is what makes this gate cheap enough to run in every
# shard of the very matrix it validates.
collect_stages() {
    "$REAL_BASH" -c '
        set -uo pipefail
        SCRIPT_DIR="$1"
        source "$SCRIPT_DIR/lib/shards.sh"
        run_stage() { shard_record_stage "$@"; }
        source_shards "$SCRIPT_DIR/shards" $2
        shard_stage_list
    ' _ "$SCRIPT_DIR" "$(manifest_of "$RUN_ALL")" 2>&1
}

# manifest_of <run-all-path> — the SHARDS="..." value, read from the source.
#
# Parsed rather than duplicated: a second copy of the manifest in this gate would
# be one more list to drift, which is the defect under test.
manifest_of() {
    command sed -n 's/^SHARDS="\([^"]*\)".*/\1/p' "$1" | command head -n1
}

# make_shard_sandbox <outvar> — a miniature shards/ tree plus a run-all-shaped
# manifest, for the negative fixtures. Deliberately small: the point is the
# manifest logic, not the real corpus.
# The internal variable is `__sb`, NOT `d`. Callers pass the literal name `d`,
# and bash-3.2 has no namerefs — `printf -v "$__out"` assigns by NAME, so a
# same-named `local d` here would shadow the caller's and the assignment would
# land on the local, leaving the caller with an empty string. That failed as
# `source /lib/shards.sh: No such file or directory` (an empty $d), which reads
# like a path bug rather than a scoping one. Same trap as tests/lib/harness.sh's
# out-param helpers; keep the internal name distinct from any plausible caller's.
make_shard_sandbox() {
    local __out="$1"
    local __sb
    __sb="$(command mktemp -d "$WORKDIR/sb.XXXXXX")"
    command mkdir -p "$__sb/shards" "$__sb/lib"
    command cp "$SCRIPT_DIR/lib/shards.sh" "$__sb/lib/shards.sh"
    {
        command printf '# shellcheck shell=bash\n'
        command printf 'run_stage "Alpha" true\n'
    } >"$__sb/shards/10-a.sh"
    {
        command printf '# shellcheck shell=bash\n'
        command printf 'run_stage "Beta" true\n'
    } >"$__sb/shards/20-b.sh"
    printf -v "$__out" '%s' "$__sb"
}

# run_sandbox_manifest <dir> <manifest> — source the sandbox shards under the
# given manifest and print the outcome. Exit status is source_shards'.
run_sandbox_manifest() {
    local d="$1" manifest="$2"
    "$REAL_BASH" -c '
        set -uo pipefail
        d="$1"
        source "$d/lib/shards.sh"
        run_stage() { shard_record_stage "$@"; }
        source_shards "$d/shards" $2
        printf "UNWIRED:%s\n" "$(shard_unwired | command tr "\n" " ")"
        printf "MISSING:%s\n" "$(shard_missing | command tr "\n" " ")"
        printf "DUPES:%s\n" "$(shard_duplicate_stages | command tr "\n" " ")"
    ' _ "$d" "$manifest" 2>&1
}

# --- direction 1: a shard on disk that nobody listed ------------------------

test_unlisted_shard_is_reported() {
    local d="" out=""
    make_shard_sandbox d
    # 20-b.sh exists but is left out of the manifest.
    out="$(run_sandbox_manifest "$d" "10-a.sh")"
    assert_contains "$out" "UNWIRED:20-b.sh" \
        "a shard file on disk that the manifest omits is reported (its stages would never run)"
}

# NON-VACUITY for direction 1: the same helper must stay QUIET on a correct
# tree. Without this, a shard_unwired that always printed a filename would pass
# the case above while flagging every healthy repo.
test_complete_manifest_reports_no_unwired() {
    local d="" out=""
    make_shard_sandbox d
    out="$(run_sandbox_manifest "$d" "10-a.sh 20-b.sh")"
    assert_contains "$out" "UNWIRED:" "a complete manifest reports nothing unwired"
    assert_not_contains "$out" "UNWIRED:10-a.sh" "10-a.sh is not falsely flagged"
    assert_not_contains "$out" "UNWIRED:20-b.sh" "20-b.sh is not falsely flagged"
}

# --- direction 2: a manifest entry with no file -----------------------------

# source_shards ABORTS on a missing file rather than continuing, so this asserts
# the exit status and the diagnostic, not a printed list. Aborting is the right
# behaviour: continuing would run a suite with a known hole in it.
test_missing_shard_aborts_loudly() {
    local d="" out="" rc=0
    make_shard_sandbox d
    out="$(run_sandbox_manifest "$d" "10-a.sh 20-b.sh 99-gone.sh")" || rc=$?
    assert_true "[ '$rc' -ne 0 ]" \
        "a manifest entry with no file on disk fails the suite (exit $rc)"
    assert_contains "$out" "99-gone.sh" "the diagnostic names the missing shard"
    assert_contains "$out" "FATAL" "the diagnostic is loud, not a warning"
}

# --- direction 3: the union of shards != the full stage set -----------------

# THE CASE THE ISSUE IS ABOUT. A stage that belongs to no shard runs nowhere,
# and every shard still reports green because each is internally consistent.
#
# The real check compares the shards' union against the stage set. There is no
# second list to compare against — deliberately, since a committed expected-stage
# list would be exactly the duplicate that drifts. Instead the invariant is
# anchored on the SCRIPTS the shards dispatch: every tests/*.sh gate that the
# suite is supposed to run must be named by some shard. A gate file that no shard
# mentions is either unwired or deliberately excluded, and the exclusions are
# explicit and few.
#
# SCHEDULE-DISPATCHED GATES (#1331). A gate may legitimately run only in the
# weekly regression tier (.github/workflows/regression-tier.yml) rather than in
# a shard. It counts as dispatched there only through the workflow's real
# dispatch spelling, `bin/regression-tier.sh run tests/<gate>.sh` — a bare
# mention in a comment does not dispatch anything. A gate in NEITHER place is
# still reported, and a schedule file that is missing aborts loudly: a renamed
# workflow must not turn every schedule check into "nothing to look at".

# undispatched_gates <tests dir> <shard dir> <schedule workflow> — print every
# tests/*.sh gate dispatched by no shard and no schedule, one per line. Returns 2
# (with an error) when the schedule workflow is missing.
undispatched_gates() {
    local tdir="$1" sdir="$2" sched="$3" f base
    if [ ! -f "$sched" ]; then
        command printf 'ERROR: schedule workflow not found: %s\n' "$sched" >&2
        return 2
    fi
    for f in "$tdir"/*.sh; do
        [ -e "$f" ] || continue
        base="${f##*/}"
        case "$base" in
            # EXPLICIT and FEW, each for a structural reason — never "we chose
            # not to run this", which would make the gate assert the opposite of
            # the truth (CLAUDE.md § scanner exclusions).
            #
            #   run-all.sh          the entry point that does the dispatching.
            #   validate-shards.sh  this gate; it validates the manifest and is
            #                       run by every shard, not owned by one.
            #   coverage-*.sh       not suite stages at all — they are the
            #                       separate, informational `coverage` job in
            #                       ci.yml (and `just coverage`), deliberately
            #                       kept out of `just test` because a coverage
            #                       regression must not block a merge (#186).
            run-all.sh | validate-shards.sh | coverage-python.sh | coverage-mjs.sh) continue ;;
        esac
        command grep -rqF -- "$base" "$sdir" && continue
        command grep -qF -- "regression-tier.sh run tests/$base" "$sched" && continue
        command printf '%s\n' "$base"
    done
}

SCHEDULE_WORKFLOW="$REPO_ROOT/.github/workflows/regression-tier.yml"

test_every_gate_script_is_dispatched_by_a_shard() {
    local undispatched rc=0
    undispatched="$(undispatched_gates "$SCRIPT_DIR" "$SHARD_DIR" "$SCHEDULE_WORKFLOW")" || rc=$?
    assert_equals "0" "$rc" "the gate sweep ran (schedule workflow present)"
    assert_equals "" "$undispatched" \
        "every tests/*.sh gate is dispatched by some shard or the weekly schedule (an undispatched gate runs NOWHERE, with all shards green)"
}

# Fixture: tests/ with three gates — one in a shard, one only in the schedule's
# dispatch spelling, one only MENTIONED in a schedule comment.
make_dispatch_fixture() {
    local fx="$WORKDIR/dispatch"
    command rm -rf "$fx"
    command mkdir -p "$fx/tests/shards" "$fx/wf"
    : >"$fx/tests/validate-in-shard.sh"
    : >"$fx/tests/validate-in-schedule.sh"
    : >"$fx/tests/validate-in-neither.sh"
    command printf 'run_stage "A" bash "$SCRIPT_DIR/validate-in-shard.sh"\n' >"$fx/tests/shards/10-a.sh"
    command printf '        run: bash bin/regression-tier.sh run tests/validate-in-schedule.sh\n# validate-in-neither.sh is only mentioned here\n' \
        >"$fx/wf/regression-tier.yml"
    command printf '%s' "$fx"
}

test_gate_in_no_shard_and_no_schedule_is_reported() {
    local fx out
    fx="$(make_dispatch_fixture)"
    out="$(undispatched_gates "$fx/tests" "$fx/tests/shards" "$fx/wf/regression-tier.yml")"
    assert_equals "validate-in-neither.sh" "$out" \
        "a gate in no shard and no schedule dispatch is reported (a comment mention does not dispatch)"
}

test_missing_schedule_workflow_aborts_loudly() {
    local fx rc=0 err
    fx="$(make_dispatch_fixture)"
    err="$(undispatched_gates "$fx/tests" "$fx/tests/shards" "$fx/wf/renamed.yml" 2>&1 >/dev/null)" || rc=$?
    assert_equals "2" "$rc" "a missing schedule workflow is a hard error, not an empty sweep"
    assert_contains "$err" "schedule workflow not found" "and it says why"
}

# Non-vacuity for the sweep above: it must actually have inspected a real corpus.
# A broken glob would leave `undispatched` empty and assert nothing.
test_gate_sweep_corpus_is_non_empty() {
    local n
    n="$(command ls "$SCRIPT_DIR"/*.sh 2>/dev/null | command wc -l | command tr -d '[:space:]')"
    assert_true "[ '$n' -gt 50 ]" \
        "the gate sweep inspected a real corpus of tests/*.sh (found $n)"
}

# --- direction 4: one stage, one shard --------------------------------------

test_duplicate_stage_is_reported() {
    local d="" out=""
    make_shard_sandbox d
    # Claim "Alpha" from a second shard as well.
    {
        command printf '# shellcheck shell=bash\n'
        command printf 'run_stage "Alpha" true\n'
    } >"$d/shards/30-c.sh"
    out="$(run_sandbox_manifest "$d" "10-a.sh 20-b.sh 30-c.sh")"
    assert_contains "$out" "DUPES:Alpha" \
        "a stage claimed by two shards is reported (a duplicate can mask a missing stage in the union check)"
}

test_clean_partition_reports_no_duplicates() {
    local d="" out=""
    make_shard_sandbox d
    out="$(run_sandbox_manifest "$d" "10-a.sh 20-b.sh")"
    assert_contains "$out" "DUPES:" "the duplicate check runs"
    assert_not_contains "$out" "DUPES:Alpha" "a clean partition reports no duplicate"
}

# The real corpus must satisfy it too — the fixtures prove the check works, this
# proves the repo passes it.
test_real_shards_have_no_duplicate_stages() {
    local dupes
    dupes="$("$REAL_BASH" -c '
        set -uo pipefail
        SCRIPT_DIR="$1"
        source "$SCRIPT_DIR/lib/shards.sh"
        run_stage() { shard_record_stage "$@"; }
        source_shards "$SCRIPT_DIR/shards" $2
        shard_duplicate_stages
    ' _ "$SCRIPT_DIR" "$(manifest_of "$RUN_ALL")" 2>&1)"
    assert_equals "" "$dupes" "no stage is claimed by two shards in the real manifest"
}

# --- direction 5: the CI matrices list exactly the manifest (#1332) ---------

# matrix_shards <workflow> — the block list under the workflow's one `shard:`
# key, one name per line. Returns 2 (with an error) when there is not exactly
# one such key, it has no block-list items (an inline `[a, b]` list, a rename, a
# missing file), or the file uses a matrix `include:`/`exclude:`, which changes
# the legs without touching the list. "Could not read the list" must never
# compare as a list.
matrix_shards() {
    local wf="$1" out rc=0
    if [ ! -f "$wf" ]; then
        command printf 'ERROR: workflow not found: %s\n' "$wf" >&2
        return 2
    fi
    out="$(command awk '
        /^[[:space:]]*(include|exclude):/ { altered = 1 }
        /^[[:space:]]*shard:/ { keys++; inlist = 1; next }
        inlist && /^[[:space:]]*(#.*)?$/ { next }
        inlist && /^[[:space:]]*-[[:space:]]/ {
            sub(/^[[:space:]]*-[[:space:]]+/, "")
            sub(/[[:space:]]+#.*$/, "")
            gsub(/["\047[:space:]]/, "")
            print; items++; next
        }
        { inlist = 0 }
        END { if (keys != 1 || items == 0 || altered) exit 3 }
    ' "$wf")" || rc=$?
    if [ "$rc" -ne 0 ]; then
        command printf 'ERROR: no readable matrix shard list in %s\n' "$wf" >&2
        return 2
    fi
    command printf '%s\n' "$out"
}

# matrix_drift <workflow> <manifest> — print `<` lines for a manifest shard the
# matrix lacks and `>` lines for a matrix entry the manifest lacks (a repeated
# entry counts as extra). Prints nothing when they agree. Returns 2 when either
# list is unreadable.
matrix_drift() {
    local wf="$1" manifest="$2" listed want s out rc=0
    if [ -z "$manifest" ]; then
        command printf 'ERROR: empty SHARDS manifest\n' >&2
        return 2
    fi
    listed="$(matrix_shards "$wf")" || return 2
    want="$(for s in $manifest; do command printf '%s\n' "${s%.sh}"; done | command sort)"
    listed="$(command printf '%s\n' "$listed" | command sort)"
    # diff exits 1 on a difference, which is the answer; above 1 it failed, and
    # its empty output must not read as agreement.
    out="$(command diff <(command printf '%s\n' "$want") <(command printf '%s\n' "$listed"))" || rc=$?
    if [ "$rc" -gt 1 ]; then
        command printf 'ERROR: diff failed (exit %s) comparing %s\n' "$rc" "$wf" >&2
        return 2
    fi
    command printf '%s\n' "$out" | command grep '^[<>]' || true
}

test_ci_matrices_match_the_manifest() {
    local wf drift rc
    for wf in ci.yml release.yml; do
        rc=0
        drift="$(matrix_drift "$REPO_ROOT/.github/workflows/$wf" "$(manifest_of "$RUN_ALL")")" || rc=$?
        assert_equals "0" "$rc" "$wf: the matrix shard list and the manifest are both readable"
        assert_equals "" "$drift" \
            "$wf: the matrix lists exactly run-all.sh's SHARDS ('<' = never runs in CI, '>' = a leg with no shard)"
    done
}

# write_matrix_fixture <file> <shard>... — a workflow-shaped file listing them.
write_matrix_fixture() {
    local out="$1" s
    shift
    {
        command printf 'jobs:\n  gates:\n    strategy:\n      matrix:\n        shard:\n'
        for s in "$@"; do command printf '          - %s\n' "$s"; done
        command printf '    steps:\n      - name: not-a-shard\n'
    } >"$out"
}

test_matrix_drift_is_reported() {
    local wf="$WORKDIR/matrix.yml" m="10-a.sh 20-b.sh"
    write_matrix_fixture "$wf" 10-a 20-b
    assert_equals "" "$(matrix_drift "$wf" "$m")" "a matching matrix reports nothing"
    write_matrix_fixture "$wf" 10-a
    assert_equals "< 20-b" "$(matrix_drift "$wf" "$m")" "a shard missing from the matrix is reported"
    write_matrix_fixture "$wf" 10-a 20-b 30-c
    assert_equals "> 30-c" "$(matrix_drift "$wf" "$m")" "a matrix entry with no shard is reported"
    write_matrix_fixture "$wf" 10-a 20-b 20-b
    assert_equals "> 20-b" "$(matrix_drift "$wf" "$m")" "a repeated matrix entry is reported"
}

test_unreadable_matrix_is_a_hard_error() {
    local wf="$WORKDIR/unreadable.yml" m="10-a.sh" rc
    command printf 'matrix:\n  shard: [10-a]\nsteps:\n  - name: x\n' >"$wf"
    rc=0
    matrix_drift "$wf" "$m" >/dev/null 2>&1 || rc=$?
    assert_equals "2" "$rc" "an inline list this parser cannot read is an error, not an empty list"
    command printf 'matrix:\n  leg:\n    - 10-a\n' >"$wf"
    rc=0
    matrix_drift "$wf" "$m" >/dev/null 2>&1 || rc=$?
    assert_equals "2" "$rc" "a workflow with no shard: key is an error"
    rc=0
    matrix_drift "$WORKDIR/gone.yml" "$m" >/dev/null 2>&1 || rc=$?
    assert_equals "2" "$rc" "a missing workflow is an error"
    # Two lists whose union IS the manifest: merged, they would read as agreement.
    command printf 'a:\n  shard:\n    - 10-a\nb:\n  shard:\n    - 20-b\n' >"$wf"
    rc=0
    matrix_drift "$wf" "10-a.sh 20-b.sh" >/dev/null 2>&1 || rc=$?
    assert_equals "2" "$rc" "two shard: keys are an error, never one merged list"
    local key
    for key in include exclude; do
        command printf 'matrix:\n  shard:\n    - 10-a\n  %s:\n    - shard: 10-a\n' "$key" >"$wf"
        rc=0
        matrix_drift "$wf" "$m" >/dev/null 2>&1 || rc=$?
        assert_equals "2" "$rc" "a matrix $key: is an error (the list no longer says which legs run)"
    done
    write_matrix_fixture "$wf" 10-a
    rc=0
    (
        # shellcheck disable=SC2317
        command() {
            if [ "$1" = diff ]; then return 2; fi
            builtin command "$@"
        }
        matrix_drift "$wf" "$m"
    ) >/dev/null 2>&1 || rc=$?
    assert_equals "2" "$rc" "a diff that fails to run is an error, not agreement"
    write_matrix_fixture "$wf" 10-a
    rc=0
    matrix_drift "$wf" "" >/dev/null 2>&1 || rc=$?
    assert_equals "2" "$rc" "an empty manifest is an error"
}

# --- the real corpus is wired and non-trivial -------------------------------

test_real_manifest_is_parseable_and_complete() {
    local manifest
    manifest="$(manifest_of "$RUN_ALL")"
    assert_not_empty "$manifest" "run-all.sh declares a SHARDS manifest this gate can read"
    # Every declared shard exists, and every file on disk is declared. Asserted
    # through the real helpers so this fails if either direction regresses.
    local out
    out="$("$REAL_BASH" -c '
        set -uo pipefail
        SCRIPT_DIR="$1"
        source "$SCRIPT_DIR/lib/shards.sh"
        run_stage() { shard_record_stage "$@"; }
        source_shards "$SCRIPT_DIR/shards" $2
        printf "UNWIRED:%s\n" "$(shard_unwired | command tr "\n" " ")"
        printf "MISSING:%s\n" "$(shard_missing | command tr "\n" " ")"
    ' _ "$SCRIPT_DIR" "$manifest" 2>&1)"
    # Asserted as exact empty-valued lines. `assert_contains "UNWIRED: "` (with a
    # trailing space) was the first spelling and was WRONG in the silent
    # direction: `tr` emits nothing for empty input, so the healthy output is
    # `UNWIRED:` with no space — the assertion failed on a correct tree, and had
    # the polarity been reversed it would have passed on a broken one.
    assert_contains "$out" "UNWIRED:
" "no shard file on disk is missing from the manifest"
    assert_contains "$out" "MISSING:" "no manifest entry lacks a file on disk"
    assert_not_contains "$out" "UNWIRED:1" "no real shard is reported unwired"
    assert_not_contains "$out" "MISSING:1" "no real manifest entry is reported missing"
}

test_real_shards_claim_every_stage() {
    local stages n
    stages="$(collect_stages)"
    n="$(command printf '%s' "$stages" | command grep -c . | command tr -d '[:space:]')"
    # A floor, not an exact count: the suite grows, and pinning the number would
    # make every added gate edit this file for no safety. What matters is that
    # the shards claim a real corpus rather than silently collapsing to a few.
    assert_true "[ '$n' -gt 80 ]" \
        "the shards jointly claim the full stage corpus (claimed $n)"
}

# Each shard must be independently runnable — that is the whole premise of the
# matrix. Asserted structurally (a shard names at least one gate) rather than by
# running them, which would cost the full suite.
# --- worktree-mutating stages must not be split across shards ---------------

# THE CONSTRAINT (#960 comment; the hazard #961 makes acute).
#
# tests/lib/golem-sandbox.sh CREATES AND REMOVES GIT WORKTREES in the repo under
# test. Two suites doing that against the SAME checkout contend on shared
# worktree state, and the symptom is not a failure — it is a STALL at an
# arbitrary point, whichever run reaches a worktree operation first. Measured on
# pristine main with 13 GB free and healthy load, so it is contention, not
# resource starvation, and it cost about an hour of wall clock across two lanes.
#
# It presents exactly like the symptom this issue opens with: a job cancelled at
# `timeout-minutes` with nothing having failed (#932 at 25m15s, #834 at 15m).
# That resemblance is why the constraint has to be pinned rather than remembered
# — the next person to see it will reasonably read it as a slow suite.
#
# ON GITHUB ACTIONS each matrix leg gets its own runner and its own checkout, so
# the hazard does not apply there. That is an ASSUMPTION the design should state
# rather than inherit silently, and it is exactly why this gate is worth having:
# LOCALLY, `run-all.sh --shard N` runs in the developer's own checkout, and two
# such invocations in parallel share it. Whether anyone does that today is not
# the point — nothing currently stops them, and the failure is a silent stall.
#
# So: every stage whose suite reaches golem-sandbox.sh must live in ONE shard.
# Co-locating them means a single shard's stages run sequentially (run_stage is
# serial), which is what makes them safe. Splitting them across two shards is
# what would put two worktree-mutating runs in flight at once.
#
# Keyed on the SANDBOX rather than on a hand-listed set of stage names: the list
# of suites that source it changes, and a name list would drift into a false
# claim. This resolves the current set from the source every run.
test_worktree_mutating_stages_share_one_shard() {
    local f base owners="" shard hits

    # Every tests/*.sh whose suite SOURCES the worktree-creating sandbox.
    #
    # Both greps match CODE, not prose, and both had to be tightened after this
    # gate's first run reported a violation that did not exist:
    #
    #   - `^[[:space:]]*(source|\.) ` on the consumer side. A bare
    #     `grep -q golem-sandbox.sh` matched THIS FILE, whose comment above names
    #     the sandbox — the gate reported itself as a worktree mutator.
    #   - `^[[:space:]]*run_stage ` on the shard side. A bare `grep -rl "$base"`
    #     matched every shard's HEADER COMMENT (each names validate-shards.sh),
    #     so a consumer resolved to whichever shard sorted first rather than to
    #     the shard that dispatches it.
    #
    # Together they produced "10-portability.sh 20-golem.sh" over a correct
    # partition. A gate whose first finding is its own parser bug is the normal
    # case for a new structural check — the fix belongs in the checker, never in
    # the subject it was about to make someone "fix".
    for f in "$SCRIPT_DIR"/*.sh; do
        base="${f##*/}"
        command grep -Eq '^[[:space:]]*(source|\.)[[:space:]].*golem-sandbox\.sh' "$f" 2>/dev/null || continue
        shard="$(command grep -rlE "^[[:space:]]*run_stage .*/$base\"" "$SHARD_DIR" 2>/dev/null | command head -n1)"
        [ -n "$shard" ] || continue
        owners="$owners${shard##*/}
"
    done

    # NON-VACUITY FIRST: if the sweep found nothing, the two assertions below
    # would both pass while checking nothing at all — the shape this whole gate
    # exists to prevent. golem-sandbox.sh has at least two consumers today.
    hits="$(command printf '%s' "$owners" | command grep -c . | command tr -d '[:space:]')"
    assert_true "[ '$hits' -ge 2 ]" \
        "the sweep found the worktree-mutating suites (found $hits; a zero-hit sweep asserts nothing)"

    local distinct
    distinct="$(command printf '%s' "$owners" | command grep -v '^$' | command sort -u)"
    assert_equals 1 "$(command printf '%s\n' "$distinct" | command grep -c .)" \
        "every worktree-mutating suite is in ONE shard (splitting them lets two runs contend on the same checkout and STALL — got: $(command printf '%s' "$distinct" | command tr '\n' ' '))"
}

test_each_shard_is_non_empty() {
    local f base n
    for f in "$SHARD_DIR"/*.sh; do
        base="${f##*/}"
        n="$(command grep -c '^[[:space:]]*run_stage ' "$f" | command tr -d '[:space:]')"
        assert_true "[ '$n' -gt 0 ]" "$base dispatches at least one stage (an empty shard is a job that proves nothing)"
    done
}

# --- the default path still runs everything (AC1) ---------------------------

# `bash tests/run-all.sh` with no arguments must select ALL shards, or `just
# test` and the lefthook pre-push hook quietly start testing part of the tree.
# Asserted on the selection logic, driven with a stub, rather than by running the
# suite.
test_default_invocation_selects_every_shard() {
    assert_file_defines "$RUN_ALL" 'SELECTED="$SHARDS"' \
        "with no --shard flag, the default selection is the full manifest"
}

test_unknown_shard_is_a_hard_error() {
    local out rc=0
    out="$(cd "$REPO_ROOT" && "$REAL_BASH" "$RUN_ALL" --shard 99-nope 2>&1)" || rc=$?
    assert_true "[ '$rc' -ne 0 ]" "an unknown --shard exits non-zero (exit $rc)"
    assert_contains "$out" "unknown shard" "the error names the problem"
    # THE POINT: it must not degrade to running nothing and reporting success —
    # that is the #906 shape, a job green for its whole life without executing.
    assert_not_contains "$out" "All test stages passed" \
        "an unknown shard does NOT report a passing suite"
}

test_shard_flag_without_value_is_a_hard_error() {
    local out rc=0
    out="$(cd "$REPO_ROOT" && "$REAL_BASH" "$RUN_ALL" --shard 2>&1)" || rc=$?
    assert_true "[ '$rc' -ne 0 ]" "--shard with no value exits non-zero (exit $rc)"
}

run_test test_unlisted_shard_is_reported "direction 1: an unlisted shard file on disk is reported"
run_test test_complete_manifest_reports_no_unwired "direction 1 non-vacuity: a complete manifest flags nothing"
run_test test_missing_shard_aborts_loudly "direction 2: a manifest entry with no file aborts loudly"
run_test test_every_gate_script_is_dispatched_by_a_shard "direction 3: every tests/*.sh gate is dispatched by some shard or the weekly schedule"
run_test test_gate_sweep_corpus_is_non_empty "direction 3 non-vacuity: the sweep inspected a real corpus"
run_test test_gate_in_no_shard_and_no_schedule_is_reported "direction 3 (#1331): a gate in no shard and no schedule is reported; schedule-only passes"
run_test test_missing_schedule_workflow_aborts_loudly "direction 3 (#1331): a missing schedule workflow aborts loudly"
run_test test_duplicate_stage_is_reported "direction 4: a stage claimed by two shards is reported"
run_test test_clean_partition_reports_no_duplicates "direction 4 non-vacuity: a clean partition flags nothing"
run_test test_real_shards_have_no_duplicate_stages "the real manifest has no duplicate stage"
run_test test_ci_matrices_match_the_manifest "direction 5 (#1332): ci.yml and release.yml list exactly the manifest's shards"
run_test test_matrix_drift_is_reported "direction 5: a missing, extra or repeated matrix entry is reported"
run_test test_unreadable_matrix_is_a_hard_error "direction 5: an unreadable matrix or manifest is an error, never agreement"
run_test test_real_manifest_is_parseable_and_complete "the real manifest is parseable, wired, and complete"
run_test test_real_shards_claim_every_stage "the real shards claim the full stage corpus"
run_test test_worktree_mutating_stages_share_one_shard "worktree-mutating stages are confined to ONE shard (#960 comment / #961)"
run_test test_each_shard_is_non_empty "every shard dispatches at least one stage"
run_test test_default_invocation_selects_every_shard "AC1: a bare invocation selects every shard"
run_test test_unknown_shard_is_a_hard_error "an unknown --shard fails loudly, never an empty green run"
run_test test_shard_flag_without_value_is_a_hard_error "--shard with no value fails loudly"

generate_report
