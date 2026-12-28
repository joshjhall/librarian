#!/usr/bin/env bash
# merge-gate composition gate (#947).
#
# `merge-gate` is the single required branch-protection check: it is what
# "everything that should have run, ran and passed" means for this repo. Nothing
# pinned its composition, so the job that decides whether a PR may merge was
# itself the least-verified thing in the tree. #947 promoted `bsd-probe` into its
# `needs:` — a promotion that would have been unverified in exactly the way it
# exists to prevent, since a later edit could drop the job back out while every
# shard stayed green and the gate went on reporting success.
#
# WHY STRUCTURAL AND NOT BEHAVIORAL. The gate's logic runs only inside GitHub
# Actions, where `needs.<job>.result` is supplied by the runner; there is no
# local way to make a job report `skipped`. So this reads the workflow as text
# and asserts the wiring. That is a real limitation, stated rather than papered
# over: it can prove `bsd-probe` is in `needs:` and that the refusal branch
# exists, not that Actions evaluates them as expected. The end-to-end proof is
# the PR's own merge-gate run, which consumes the new result for real.
#
# THE SCRIPT ITSELF IS EXECUTED, THOUGH (#1329). Only the `needs.*` values are
# runner-supplied. The step's `run:` body is plain bash that reads them from env.
# So the second half of this gate extracts that body and runs it under every
# result/mode combination that matters. Above all it checks that a NARROWED run
# is refused, the property "full once per merge" rests on for human merges too.
# The structural half still pins the env bindings, the half no local run can
# reach.
#
# COMMENTS ARE EXCLUDED FROM EVERY MATCH. This file's prose names every symbol it
# checks — as does ci.yml's own rationale block, at length. A raw file-contains
# check would therefore pass with the actual wiring deleted, the prose alone
# keeping it green. That is the mutation-round lesson recorded in
# validate-coverage-runner.sh's test_ci_sets_required_flag, and the same shape as
# a comment asserting a property the code lacks. Every assertion below strips
# comment lines first and anchors to the owning block.
#
# Pure bash + coreutils + grep/awk; no network, no YAML parser. Uses the shared
# harness assertions.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CI="$REPO_ROOT/.github/workflows/ci.yml"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "merge-gate composition (#947, #1329, #1431)"

# --- helpers ----------------------------------------------------------------

# merge_gate_block — the `merge-gate:` job's own lines, comments stripped.
#
# Anchored from the job key to the next top-level job key (a 2-space-indented
# `<name>:`), so a match cannot drift in from a neighbouring job. Everything
# below reads this, never the whole file.
merge_gate_block() {
    command grep -v '^[[:space:]]*#' "$CI" 2>/dev/null |
        command awk '
            /^[[:space:]]{2}merge-gate:[[:space:]]*$/ { inb = 1; next }
            inb && /^[[:space:]]{2}[a-zA-Z_-]+:[[:space:]]*$/ { inb = 0 }
            inb { print }'
}

# count_exit_zero — read shell text on stdin, print how many `exit 0` STATEMENTS
# it contains. Used both by the gate assertion and by the detector's own
# regression test, so the two can never drift: a fixture that re-spelled the
# pattern would be testing a copy, not the thing that runs.
#
# `sed 's/#.*$//'` strips inline comments. It is a deliberate over-approximation
# — it also blanks a `#` inside a quoted string — and it cuts BOTH ways, so
# neither direction is left implied:
#   - It can HIDE a real `exit 0` that sits after a `#` inside a string. No
#     success path does that, and the strip is what makes `exit 0  # note`
#     detectable at all.
#   - It does NOT make the match string-aware, so `echo "x; exit 0"` WOULD be
#     flagged. That is a known, accepted false positive: this gate reads one
#     small hand-maintained YAML block, and over-reporting there is a visible
#     failure someone fixes, where under-reporting is the silent hole v1 and v2
#     both shipped.
count_exit_zero() {
    command sed 's/#.*$//' |
        command grep -cE '(^|[;&|)]|[[:space:]](then|else))[[:space:]]*exit[[:space:]]+0([[:space:]]|[;&|]|$)' || true
}

# merge_gate_script — the merge-gate step's `run: |` body, dedented. Read from
# merge_gate_block, so shell comments are already stripped (harmless to run).
merge_gate_script() {
    merge_gate_block |
        command awk '
            /^[[:space:]]*run:[[:space:]]*\|[[:space:]]*$/ { inb = 1; next }
            inb && ind == "" && NF { match($0, /^[[:space:]]*/); ind = RLENGTH }
            inb { print substr($0, ind + 1) }'
}

# A `gh` stub on PATH for every executed case (#1431). Every call is appended
# to $GH_STUB_LOG, so a case can assert the API was (or was NOT) consulted.
# GH_STUB_MODE picks the reply:
#   fail      — exit 1, as on a 403 or a network error
#   steps:N   — a jobs payload whose bsd-probe job has N steps, filtered through
#               the step's OWN --jq expression by real jq, so the filter is
#               exercised, not mirrored by a copy
#   other:N   — the same payload with bsd-probe RENAMED, the drifted-name shape
#   (unset)   — exit 1; a case that never sets a mode must never need one
STUB_DIR="$(mktemp -d)"
trap 'rm -rf "$STUB_DIR"' EXIT
GH_STUB_LOG="$STUB_DIR/gh.log"
cat >"$STUB_DIR/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_STUB_LOG"
expr=""
while [ $# -gt 0 ]; do
    if [ "$1" = "--jq" ]; then expr="$2"; shift; fi
    shift
done
case "${GH_STUB_MODE:-}" in
    steps:*) name="$BSD_JOB_NAME"; n="${GH_STUB_MODE#steps:}" ;;
    other:*) name="Some renamed probe"; n="${GH_STUB_MODE#other:}" ;;
    *) echo "gh: HTTP 403" >&2; exit 1 ;;
esac
# gh >= 2.106 hints on stderr even on success; no parse may read it (#1302).
printf 'hint: use this instead of polling:\n    gh event listen --resource x\n' >&2
steps=""
i=0
while [ "$i" -lt "$n" ]; do
    steps="${steps:+$steps,}{\"name\":\"s$i\"}"
    i=$((i + 1))
done
printf '{"jobs":[{"name":"Validate manifests + action pins","steps":[{"name":"x"}]},{"name":"%s","steps":[%s]}]}\n' \
    "$name" "$steps" | jq -r "$expr"
STUB
chmod +x "$STUB_DIR/gh"

# run_gate <manifests> <select> <mode> <quality> <bsd> <fork> — execute the real
# step body with the runner's values stood in by env; print its output, then
# `rc=<exit>`. GH_STUB_MODE in the caller's env selects the stubbed API reply.
run_gate() {
    local rc=0 out
    : >"$GH_STUB_LOG"
    out="$(env MANIFESTS_RESULT="$1" SELECT_RESULT="$2" CI_MODE="$3" CI_REASON="test reason" \
        QUALITY_RESULT="$4" BSD_RESULT="$5" IS_FORK_PR="$6" \
        BSD_JOB_NAME="$(bsd_job_name_binding)" GH_STUB_LOG="$GH_STUB_LOG" \
        GITHUB_REPOSITORY="o/r" GITHUB_RUN_ID="4242" GITHUB_RUN_ATTEMPT="1" \
        PATH="$STUB_DIR:$PATH" \
        bash -c "$(merge_gate_script)" 2>&1)" || rc=$?
    command printf '%s\nrc=%s\n' "$out" "$rc"
}

# bsd_job_name_binding — the value merge-gate binds BSD_JOB_NAME to.
bsd_job_name_binding() {
    merge_gate_block |
        command sed -n 's/^[[:space:]]*BSD_JOB_NAME:[[:space:]]*//p' | command head -1
}

# bsd_probe_display_name — the `name:` of the bsd-probe job itself.
bsd_probe_display_name() {
    command grep -v '^[[:space:]]*#' "$CI" |
        command awk '
            /^[[:space:]]{2}bsd-probe:[[:space:]]*$/ { inb = 1; next }
            inb && /^[[:space:]]{2}[a-zA-Z_-]+:[[:space:]]*$/ { exit }
            inb && /^[[:space:]]{4}name:/ { sub(/^[[:space:]]{4}name:[[:space:]]*/, ""); print; exit }'
}

# --- cases ------------------------------------------------------------------

# The vacuity guard, first and on its own. Every other case scopes to
# merge_gate_block, so if that anchor ever matches nothing — the job renamed,
# the indentation changed — they would all trivially "pass" against an empty
# string. Failing loudly here is what stops this gate from going silently inert,
# which is the same failure class the gate itself was added to close.
test_anchor_is_not_vacuous() {
    local block
    assert_file_exists "$CI" "ci.yml exists"

    block="$(merge_gate_block)"
    assert_not_empty "$block" \
        "The merge-gate job block is found (else every assertion below is vacuous)"
    assert_contains "$block" "runs-on:" \
        "The extracted block looks like a job definition, not stray text"
}

# AC3: bsd-probe is actually in the needs: list. This is the promotion itself.
test_bsd_probe_is_in_needs() {
    local needs_line
    needs_line="$(merge_gate_block |
        command grep -E '^[[:space:]]*needs:' || true)"

    assert_not_empty "$needs_line" "merge-gate declares a needs: list"
    assert_contains "$needs_line" "bsd-probe" \
        "merge-gate's needs: includes bsd-probe — the #947 promotion"
    # The pre-existing dependencies must survive the promotion; adding one gate
    # by dropping another would trade one blind spot for another.
    assert_contains "$needs_line" "validate-manifests" \
        "merge-gate's needs: still includes validate-manifests"
    assert_contains "$needs_line" "quality-gates" \
        "merge-gate's needs: still includes quality-gates"
    assert_contains "$needs_line" "select" \
        "merge-gate's needs: includes select — the #1329 full/narrowed verdict"
}

# A needs: entry alone does not gate anything — Actions would still run the job
# and the step could ignore the result entirely. The env binding is what carries
# the result into the check.
test_bsd_result_is_bound_from_needs() {
    local block
    block="$(merge_gate_block)"

    assert_contains "$block" 'BSD_RESULT: ${{ needs.bsd-probe.result }}' \
        "BSD_RESULT is bound to needs.bsd-probe.result (env, not shell-interpolated)"
}

# AC4, the load-bearing half: the skip tolerance must be conditional on a fork
# PR. An unconditional `skipped` acceptance would let bsd-probe silently stop
# running on same-repo pushes and still pass the gate — the inert-gate shape
# (#538/#571) rebuilt inside the gate meant to prevent it.
#
# Asserted on the shared check_gate helper rather than a per-job branch: that
# helper is the single place the disposition is decided, so pinning it covers
# quality-gates and bsd-probe at once.
test_skip_is_tolerated_only_on_a_fork_pr() {
    local block skip_branch
    block="$(merge_gate_block)"

    skip_branch="$(printf '%s\n' "$block" |
        command grep -E '\[ "\$2" = "skipped" \]' || true)"

    assert_not_empty "$skip_branch" \
        "A 'skipped' branch exists in the gate logic"
    assert_contains "$skip_branch" 'IS_FORK_PR' \
        "The skipped branch is CONDITIONAL on IS_FORK_PR — a non-fork skip is refused"
}

# The refusal path must actually fail. A branch that reports an error and then
# falls through to a success exit is the silent-pass shape again.
test_unacceptable_result_fails_closed() {
    local block
    block="$(merge_gate_block)"

    assert_contains "$block" 'rc=1' \
        "An unacceptable result sets rc=1 rather than only logging"
    assert_contains "$block" 'if [ "$rc" -ne 0 ]; then' \
        "The collected verdict is tested before the step can succeed"
}

# The ordering property #947 introduced, and the one most likely to regress: both
# fork-skippable gates must be evaluated before ANY exit. The pre-#947 shape
# exited 0 the moment quality-gates was green, which would have left the new BSD
# check unreachable on every passing run — the promotion looking done while
# gating nothing.
#
# Pinned by asserting the helper is invoked for BOTH jobs, and that the block
# contains NO `exit 0` at all.
#
# The zero-`exit 0` assertion is deliberately whole-block rather than positional,
# and it took three attempts to get right — worth recording, because each failure
# was the same mistake in a new place: the detector was narrower than the property
# its message claimed.
#
#   v1 scanned only as far as the opening `check_gate` line (awk's `exit` halts
#      the program), so it was blind to an `exit 0` inserted BETWEEN the two
#      calls — precisely the regression it named. Wrong on POSITION.
#   v2 scanned the whole block but anchored `^…$`, matching only a line that is
#      nothing but `exit 0`. `exit 0;`, `exit 0  # fast path`, `cond && exit 0`
#      and `if c; then exit 0; fi` all sailed through. Wrong on SHAPE — and the
#      v1 mutation test missed it because it happened to use the bare form.
#
# v3 (this one) strips inline comments, then matches `exit 0` as a STATEMENT
# anywhere on the line: at line start or after a `;`/`&&`/`||`/`)`/`then`/`else`,
# and terminated by a `;`, `&`, `|`, whitespace, or end of line. The `0` must be a
# whole token, so `exit 01` and `exit 0x` do not match. The `)` covers a
# case-statement arm (`*) exit 0 ;;`) — a sixth shape, found by review after v3
# closed the first five, which is the honest reason the boundary class is a class
# and not an enumeration.
#
# Whole-block is the right scope because a correct implementation has exactly one
# success path — falling off the end after the `rc` check — so every `exit 0` is a
# short-circuit by construction, wherever it sits, and no ordering logic is needed
# to say so. (The validate-manifests guard exits 1, not 0, so it is unaffected.)
#
# Every shape named above is pinned by test_exit_zero_detector_catches_all_shapes
# below, NOT merely by the prose here — three rounds of "verified by hand during
# development" is exactly what let v1 and v2 ship.
test_both_gates_are_checked_before_any_exit() {
    local block calls exit_zeroes
    block="$(merge_gate_block)"

    calls="$(printf '%s\n' "$block" |
        command grep -cE '^[[:space:]]*check_gate[[:space:]]' || true)"
    assert_equals "3" "$calls" \
        "check_gate is invoked exactly three times — once per fork-skippable gate"

    assert_contains "$block" 'check_gate "quality-gates"' \
        "quality-gates is evaluated through the shared helper"
    assert_contains "$block" 'check_gate "bsd-probe"' \
        "bsd-probe is evaluated through the shared helper"
    assert_contains "$block" 'check_gate "select"' \
        "select is evaluated through the shared helper"

    exit_zeroes="$(printf '%s\n' "$block" | count_exit_zero)"
    assert_equals "0" "$exit_zeroes" \
        "The gate has NO 'exit 0' in any shape (bare, ;-terminated, commented, &&-chained, case arm, or inline in a then/else) — its only success path is falling off the end after the rc check"
}

# The detector's OWN regression test, over synthetic input (#947 review cycle 3).
#
# Every previous version of count_exit_zero was "verified by hand during
# development" and shipped a hole anyway — twice. A comment claiming five shapes
# were checked is not a check; it cannot fail. So the shapes are enumerated here
# as data, and a future simplification of the pattern that narrows it back to v1
# or v2 behavior fails THIS case rather than being rediscovered by review.
#
# The negative arm matters just as much: a detector that flags `exit 01` or a
# mention inside a string would be reverted by whoever hits the false positive,
# taking the real coverage with it.
test_exit_zero_detector_catches_all_shapes() {
    local caught missed

    # Each line is a distinct way to spell a short-circuiting `exit 0`.
    caught="$(printf '%s\n' \
        'exit 0' \
        '  exit 0;' \
        '  exit 0  # fast path' \
        '  [ "$x" = y ] && exit 0' \
        '  false || exit 0' \
        '  if c; then exit 0; fi' \
        '  if c; then :; else exit 0; fi' \
        '  *) exit 0 ;;' | count_exit_zero)"
    assert_equals "8" "$caught" \
        "Every spelling of a short-circuiting 'exit 0' is detected (8 shapes)"

    # Things that merely LOOK like one. A false positive here would make the
    # gate unusable and get the detector weakened.
    missed="$(printf '%s\n' \
        '  exit 01' \
        '  exit 0x' \
        '  exit 1' \
        '  echo "exit 0 is banned"' \
        '  # exit 0' | count_exit_zero)"
    assert_equals "0" "$missed" \
        "Near-misses are NOT flagged: exit 01, exit 0x, exit 1, a mention in a string, a commented-out line"
}

# --- executed: the step body under each result/mode (#1329) -------------------

test_select_outputs_are_bound_from_needs() {
    local block
    block="$(merge_gate_block)"
    assert_contains "$block" 'SELECT_RESULT: ${{ needs.select.result }}' "SELECT_RESULT is bound from needs.select.result"
    assert_contains "$block" 'CI_MODE: ${{ needs.select.outputs.mode }}' "CI_MODE is bound from select's mode output"
}

test_script_extraction_is_not_vacuous() {
    local body
    body="$(merge_gate_script)"
    assert_contains "$body" "check_gate()" "the extracted run body defines the helper"
    assert_contains "$body" "All required gates passed." "the extracted run body reaches the success line"
}

test_full_green_run_passes() {
    local out
    out="$(run_gate success success full success success false)"
    assert_contains "$out" "rc=0" "a full, all-green run passes"
    assert_contains "$out" "All required gates passed." "and says so"
}

test_narrowed_run_is_refused() {
    local out
    out="$(run_gate success success narrowed success success false)"
    assert_contains "$out" "rc=1" "a NARROWED run is red even with every job green — a narrowed-only head cannot merge"
    assert_contains "$out" "not full (test reason)" "the refusal names the mode and select's reason"
    assert_contains "$out" "ci::full-tests" "the refusal says how to get a full run"
    assert_not_contains "$out" "All required gates passed." "no success line on a refusal"
}

# #1606: the pusher's pre-push pass stood in for the legs, so they are SKIPPED on
# a non-fork PR. Both facts must refuse, each on its own.
test_prepush_run_is_refused() {
    local out
    out="$(run_gate success success prepush skipped success false)"
    assert_contains "$out" "rc=1" "a PREPUSH run is red: a head no CI leg tested cannot merge"
    assert_contains "$out" "This run was 'prepush', not full" "naming the mode"
    assert_contains "$out" "::notice::quality-gates was skipped by design" "and explaining the skipped legs"
    assert_not_contains "$out" "quality-gates result 'skipped'" "without calling the expected skip an error"
    out="$(run_gate success success prepush failure success false)"
    assert_contains "$out" "quality-gates result 'failure'" "any other result on prepush is still an error"
    out="$(run_gate success success prepush success success false)"
    assert_contains "$out" "rc=1" "the mode alone refuses"
    out="$(run_gate success success full skipped success false)"
    assert_contains "$out" "rc=1" "skipped legs alone refuse, even if the mode said full"
    assert_contains "$out" "quality-gates result 'skipped'" "as an error, since nothing explains that skip"
}

test_missing_mode_is_refused() {
    local out
    out="$(run_gate success success "" success success false)"
    assert_contains "$out" "rc=1" "a select that reported no mode is refused"
    out="$(run_gate success failure "" skipped success false)"
    assert_contains "$out" "rc=1" "a failed select (legs skipped) is refused"
    assert_contains "$out" "select result 'failure'" "naming select"
}

test_fork_pr_still_passes_on_skips() {
    local out
    out="$(run_gate success skipped "" skipped skipped true)"
    assert_contains "$out" "rc=0" "a fork PR (select + suite withheld by design) still passes"
}

test_upstream_failure_still_refused_on_full() {
    local out
    out="$(run_gate success success full failure success false)"
    assert_contains "$out" "rc=1" "a full run with a red shard is refused"
    out="$(run_gate failure success full success success false)"
    assert_contains "$out" "rc=1" "a failed manifest gate is refused"
}

# --- bsd-probe cancellation classification (#1431) ----------------------------
#
# A bsd-probe that never got a macOS runner ends `cancelled` with 0 steps. The
# gate must NAME that and the retry command, and must still be red: the
# classifier explains a refusal, it never decides one.

# The classifier filters the jobs API by display name. A renamed job would make
# it silently fall back to the generic message, so the two are pinned equal.
test_bsd_job_name_binding_matches_the_job() {
    local bound actual
    bound="$(bsd_job_name_binding)"
    actual="$(bsd_probe_display_name)"
    assert_not_empty "$actual" "bsd-probe's own name: is found (vacuity guard)"
    assert_equals "$actual" "$bound" \
        "merge-gate's BSD_JOB_NAME equals bsd-probe's display name"
}

# actions: read is granted to merge-gate ONLY. Workflow-level would hand it to
# every job, including the ones that run PR code.
test_actions_read_is_job_scoped() {
    local block top
    block="$(merge_gate_block)"
    assert_contains "$block" "actions: read" "merge-gate grants itself actions: read"
    assert_not_contains "$block" "actions: write" "and never write: the gate classifies, it cannot re-run"
    top="$(command awk '/^jobs:/ { exit } { print }' "$CI" | command grep -v '^[[:space:]]*#')"
    assert_not_contains "$top" "actions:" "no workflow-level actions: permission"
}

test_zero_step_cancellation_is_named_and_still_red() {
    command -v jq >/dev/null 2>&1 || {
        skip_test "jq not installed"
        return 0
    }
    local out
    # `abandoned` is what `needs.bsd-probe.result` actually reports for a job
    # that never got a runner: measured on every historical case and on PR
    # #1439's own run, while the jobs API calls the same job `cancelled`. A
    # classifier keyed on `cancelled` alone shipped and never fired.
    out="$(GH_STUB_MODE=steps:0 run_gate success success full success abandoned false)"
    assert_contains "$out" "rc=1" "a 0-step ABANDONED bsd-probe is still refused"
    assert_contains "$out" "before any step ran" "and named as no-runner: the shape needs really reports"
    assert_contains "$out" "bsd-probe result 'abandoned'" "with the generic refusal too"

    out="$(GH_STUB_MODE=steps:0 run_gate success success full success cancelled false)"
    assert_contains "$out" "rc=1" "a 0-step cancellation is STILL refused — never a silent pass"
    assert_contains "$out" "before any step ran" "the refusal names the no-runner cause"
    assert_contains "$out" "gh run rerun 4242 --failed" "and the exact retry command, with this run's id"
    assert_contains "$out" "bsd-probe result 'cancelled'" "the generic refusal is still emitted"
    assert_not_contains "$out" "All required gates passed." "no success line"
    assert_contains "$(cat "$GH_STUB_LOG")" "runs/4242/attempts/1/jobs" \
        "the API is read for THIS run attempt"
}

test_cancellation_with_steps_is_not_called_no_runner() {
    command -v jq >/dev/null 2>&1 || {
        skip_test "jq not installed"
        return 0
    }
    local out
    out="$(GH_STUB_MODE=steps:3 run_gate success success full success cancelled false)"
    assert_contains "$out" "rc=1" "a cancellation after steps ran is refused"
    assert_not_contains "$out" "before any step ran" "and is NOT described as a missing runner"
    assert_contains "$out" "steps: 3" "the notice records the step count it saw"
    out="$(GH_STUB_MODE=steps:3 run_gate success success full success abandoned false)"
    assert_not_contains "$out" "before any step ran" "nor an abandoned job whose steps ran"

    out="$(GH_STUB_MODE=other:0 run_gate success success full success cancelled false)"
    assert_contains "$out" "rc=1" "a job-name mismatch is refused"
    assert_not_contains "$out" "before any step ran" "and a name it cannot find is never read as 0 steps"
}

test_unreadable_api_keeps_the_generic_refusal() {
    local out
    out="$(GH_STUB_MODE=fail run_gate success success full success cancelled false)"
    assert_contains "$out" "rc=1" "an unreadable API still refuses"
    assert_contains "$out" "bsd-probe result 'cancelled'" "with the generic message"
    assert_contains "$out" "steps: unknown" "and says the cause is unknown"
    assert_not_contains "$out" "before any step ran" "never guessing the no-runner cause"
}

# AC2: a REAL step failure stays blocking, and is not routed to the classifier.
test_real_bsd_failure_still_reds_the_gate() {
    local out
    out="$(GH_STUB_MODE=steps:0 run_gate success success full success failure false)"
    assert_contains "$out" "rc=1" "a real bsd-probe failure reds the Merge gate"
    assert_contains "$out" "bsd-probe result 'failure'" "naming bsd-probe"
    assert_not_contains "$out" "before any step ran" "a failure is never relabelled as infrastructure"
    assert_equals "" "$(cat "$GH_STUB_LOG")" "and the API is not consulted for a failure"
}

test_green_run_makes_no_api_call() {
    local out
    out="$(run_gate success success full success success false)"
    assert_contains "$out" "rc=0" "a green run passes"
    assert_equals "" "$(cat "$GH_STUB_LOG")" "without touching the API"
}

# A required check means nothing to a merge that bypasses it. `gh pr merge
# --admin` does exactly that, so no plugin prose or script may spell it (#1329).
# A golem that hit the red gate must get the full run, never route around it.
test_no_admin_bypass_merge_in_plugins() {
    local hits
    hits="$(command grep -rnE -- 'gh pr merge[^#]*--admin' "$REPO_ROOT/plugins" 2>/dev/null || true)"
    assert_equals "" "$hits" "no plugin file spells 'gh pr merge --admin' (it would bypass the required Merge gate)"
}

run_test test_anchor_is_not_vacuous "merge-gate anchor resolves (vacuity guard)"
run_test test_bsd_probe_is_in_needs "bsd-probe is in merge-gate's needs:"
run_test test_bsd_result_is_bound_from_needs "BSD_RESULT is bound from needs.bsd-probe.result"
run_test test_skip_is_tolerated_only_on_a_fork_pr "A skip is tolerated only on a fork PR"
run_test test_unacceptable_result_fails_closed "An unacceptable result fails closed"
run_test test_both_gates_are_checked_before_any_exit "Both gates are checked before any exit"
run_test test_exit_zero_detector_catches_all_shapes "The exit-0 detector catches every shape (and no near-miss)"
run_test test_select_outputs_are_bound_from_needs "select's result and mode are bound from needs (#1329)"
run_test test_script_extraction_is_not_vacuous "the step body extracts (vacuity guard)"
run_test test_full_green_run_passes "executed: a full, all-green run passes"
run_test test_narrowed_run_is_refused "executed: a NARROWED run is refused (#1329)"
run_test test_prepush_run_is_refused "executed: a PREPUSH run is refused (#1606)"
run_test test_missing_mode_is_refused "executed: a missing mode or failed select is refused"
run_test test_fork_pr_still_passes_on_skips "executed: a fork PR still passes on its by-design skips"
run_test test_no_admin_bypass_merge_in_plugins "no plugin spells gh pr merge --admin (#1329)"
run_test test_upstream_failure_still_refused_on_full "executed: an upstream failure is refused on a full run"
run_test test_bsd_job_name_binding_matches_the_job "BSD_JOB_NAME matches bsd-probe's display name (#1431)"
run_test test_actions_read_is_job_scoped "actions: read is scoped to merge-gate only (#1431)"
run_test test_zero_step_cancellation_is_named_and_still_red "executed: a 0-step abandoned/cancelled bsd-probe is named, with its retry, and still red"
run_test test_cancellation_with_steps_is_not_called_no_runner "executed: a cancellation after steps ran is not called no-runner"
run_test test_unreadable_api_keeps_the_generic_refusal "executed: an unreadable API keeps the generic refusal"
run_test test_real_bsd_failure_still_reds_the_gate "executed: a real bsd-probe failure still reds the gate (AC2)"
run_test test_green_run_makes_no_api_call "executed: a green run makes no API call"

generate_report
