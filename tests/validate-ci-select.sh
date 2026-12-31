#!/usr/bin/env bash
# CI run selection — bin/ci-select.sh (#1329).
#
# ci-select decides whether a CI run is FULL or NARROWED, and the Merge gate
# trusts its verdict, so this gate pins the two properties that guarantee rests on:
#
#   - the RANGE is merge-base form (`base...head`): a change that landed on main
#     after the PR forked is NOT the PR's change. The fixture makes the two-dot
#     reading observably wrong: main's post-fork commit touches an UNMAPPED
#     path, so a two-dot diff would force full where merge-base narrows;
#   - every undecidable or forcing input FAILS TO FULL: tiering off, a forced
#     full run, a non-PR event, empty/absent SHAs, an empty range, shared
#     plumbing (.github/**, tests/lib/**), an unmapped path, a manifest it
#     cannot read. A full verdict also leaves the change list EMPTY, so a
#     workflow that passed it anyway still could not narrow.
#
# The fixture copies the REAL tests/lib/narrow.sh, so a fail-open rule added
# there is inherited, not restated.
#
# Pure bash + git + coreutils; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SELECT="$REPO_ROOT/bin/ci-select.sh"
NARROW_LIB="$SCRIPT_DIR/lib/narrow.sh"
REAL_BASH="$(command -v bash)"

GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "CI run selection (#1329)"

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/ci-select-test.XXXXXX")"
trap 'command rm -rf "$SANDBOX"' EXIT

# --- Fixture repo --------------------------------------------------------------
R="$SANDBOX/repo"
g() {
    env "${GIT_SCRUB[@]/#/-u}" git -C "$R" -c user.name=t -c user.email=t@example.invalid \
        -c commit.gpgsign=false "$@"
}
command mkdir -p "$R/tests/lib" "$R/tests/shards" "$R/plugins/p/scripts" "$R/docs"
env "${GIT_SCRUB[@]/#/-u}" git init -q -b main "$R" 2>/dev/null ||
    env "${GIT_SCRUB[@]/#/-u}" git init -q "$R"
g checkout -q -B main
command cp "$NARROW_LIB" "$R/tests/lib/narrow.sh"
command printf '#!/usr/bin/env bash\nSHARDS="10-a.sh"\n' >"$R/tests/run-all.sh"
command printf '#!/usr/bin/env bash\nS="$REPO_ROOT/plugins/p/scripts/alpha.sh"\n' >"$R/tests/validate-alpha.sh"
# Names only the delimiter-shaped root file the forgery case creates.
command printf '#!/usr/bin/env bash\nF="$REPO_ROOT/CI_SELECT_EOF"\n' >"$R/tests/validate-other.sh"
command printf '%s\n' \
    'run_stage "Alpha" bash "$SCRIPT_DIR/validate-alpha.sh"' \
    'run_stage "Other" bash "$SCRIPT_DIR/validate-other.sh"' \
    >"$R/tests/shards/10-a.sh"
echo a >"$R/plugins/p/scripts/alpha.sh"
g add -A && g commit -qm base
FORK="$(g rev-parse HEAD)"

# main moves on AFTER the fork, touching a path no stage maps.
echo later >"$R/docs/unmapped-on-main.md"
g add -A && g commit -qm main-later
MAIN="$(g rev-parse HEAD)"

# The PR: one mapped plugin script.
g checkout -q -b pr "$FORK"
echo a2 >"$R/plugins/p/scripts/alpha.sh"
g add -A && g commit -qm pr-change
PR="$(g rev-parse HEAD)"

# branch_with <name> <path> — a branch off FORK changing <path>; prints its SHA.
branch_with() {
    g checkout -q -b "$1" "$FORK"
    command mkdir -p "$R/$(dirname "$2")"
    echo "$1" >>"$R/$2"
    g add -A && g commit -qm "$1"
    g rev-parse HEAD
}
# What a pull_request run checks out: the PR merged into main as it is now.
g checkout -q -b merged "$MAIN"
g merge -q --no-ff -m merge "$PR"
MERGE="$(g rev-parse HEAD)"
g config uploadpack.allowAnySHA1InWant true # GitHub serves any commit by SHA
GH_HEAD="$(branch_with gh .github/workflows/ci.yml)"
LIB_HEAD="$(branch_with lib tests/lib/narrow.sh)"
UNMAPPED_HEAD="$(branch_with unmapped docs/nobody-names-this.md)"
g checkout -q pr

OUT="$SANDBOX/changed.txt"

# sel <args...> — run ci-select over the fixture with Actions env scrubbed;
# prints its stdout, then `rc=<exit>`.
sel() {
    local rc=0 o
    o="$(env -uGITHUB_OUTPUT -uGITHUB_STEP_SUMMARY "${GIT_SCRUB[@]/#/-u}" \
        "$REAL_BASH" "$SELECT" --root "$R" --out "$OUT" "$@" 2>&1)" || rc=$?
    command printf '%s\nrc=%s\n' "$o" "$rc"
}

pr_sel() { # pr_sel <base> <head> [extra args...]
    local b="$1" h="$2"
    shift 2
    sel --event pull_request --tiering on --base "$b" --head "$h" "$@"
}

# --- The range -------------------------------------------------------------------

test_pr_touching_one_mapped_script_narrows() {
    local out
    out="$(pr_sel "$MAIN" "$PR")"
    assert_contains "$out" "mode=narrowed" "a one-script PR narrows"
    assert_contains "$out" "1 of 2 stage(s) narrowed out" "the verdict counts the narrowed-out stage"
    assert_contains "$out" "rc=0" "a verdict exits 0"
    assert_equals "plugins/p/scripts/alpha.sh" "$(command cat "$OUT")" "the change list is exactly the PR's path"
}

test_range_is_merge_base_form() {
    local out
    out="$(pr_sel "$MAIN" "$PR")"
    # Two-dot MAIN..PR would carry docs/unmapped-on-main.md (main's post-fork
    # change), which no stage maps, and force full. Merge-base form must not.
    assert_not_contains "$(command cat "$OUT")" "unmapped-on-main" "main's post-fork change is not the PR's"
    assert_contains "$out" "$FORK...$PR" "the reported range starts at the merge-base, not the base tip"
}

test_empty_range_is_full() {
    local out
    out="$(pr_sel "$PR" "$PR")"
    assert_contains "$out" "mode=full" "an empty range runs full"
    assert_contains "$out" "empty change range" "and says why"
}

# --- Fail to full ------------------------------------------------------------------

# expect_full <label> <reason fragment> <sel output>
expect_full() {
    assert_contains "$3" "mode=full" "$1: runs full"
    assert_contains "$3" "$2" "$1: names the reason"
    assert_contains "$3" "rc=0" "$1: a verdict, not an error"
    assert_equals "" "$(command cat "$OUT")" "$1: the change list is left empty"
}

test_tiering_off_is_full() {
    expect_full "tiering unset" "CI tiering is off" "$(sel --event pull_request --base "$MAIN" --head "$PR")"
    expect_full "tiering=off" "CI tiering is off" "$(sel --event pull_request --tiering off --base "$MAIN" --head "$PR")"
}

test_forced_full_is_full() {
    expect_full "ci::full-tests label" "label ci::full-tests" \
        "$(pr_sel "$MAIN" "$PR" --full-reason "label ci::full-tests forces the full matrix")"
}

test_non_pr_events_are_full() {
    local ev
    for ev in push workflow_dispatch merge_group; do
        expect_full "event $ev" "event '$ev' always runs the full matrix" \
            "$(sel --event "$ev" --tiering on --base "$MAIN" --head "$PR")"
    done
}

test_undecidable_shas_are_full() {
    expect_full "empty base" "base or head SHA is empty" "$(pr_sel "" "$PR")"
    expect_full "empty head" "base or head SHA is empty" "$(pr_sel "$MAIN" "")"
    expect_full "absent base" "is not a commit in this checkout" \
        "$(pr_sel 1111111111111111111111111111111111111111 "$PR")"
    expect_full "absent head" "is not a commit in this checkout" \
        "$(pr_sel "$MAIN" 2222222222222222222222222222222222222222)"
}

test_unrelated_histories_are_full() {
    local orphan
    orphan="$(env "${GIT_SCRUB[@]/#/-u}" git -C "$R" -c user.name=t -c user.email=t@example.invalid \
        commit-tree -m orphan "$(g rev-parse "$PR^{tree}")")"
    expect_full "no merge-base" "no merge-base" "$(pr_sel "$orphan" "$PR")"
}

test_github_path_is_full() {
    expect_full ".github change" ".github/workflows/ci.yml is CI/forge definitions" "$(pr_sel "$MAIN" "$GH_HEAD")"
}

test_shared_plumbing_is_full() {
    expect_full "tests/lib change" "tests/lib/narrow.sh is" "$(pr_sel "$MAIN" "$LIB_HEAD")"
}

test_unmapped_path_is_full() {
    expect_full "unmapped path" "mapped by no stage" "$(pr_sel "$MAIN" "$UNMAPPED_HEAD")"
}

test_unreadable_manifest_is_full() {
    local saved="$SANDBOX/run-all.saved"
    command cp "$R/tests/run-all.sh" "$saved"
    command printf '#!/usr/bin/env bash\n  SHARDS="10-a.sh"  # indented: not the column-0 line\n' >"$R/tests/run-all.sh"
    expect_full "no column-0 SHARDS" "no column-0 SHARDS" "$(pr_sel "$MAIN" "$PR")"
    command rm -f "$R/tests/run-all.sh"
    expect_full "run-all.sh missing" "cannot read" "$(pr_sel "$MAIN" "$PR")"
    command cp "$saved" "$R/tests/run-all.sh"
}

# --- Actions plumbing ------------------------------------------------------------

test_writes_github_output_and_summary() {
    local o="$SANDBOX/gh-output" s="$SANDBOX/gh-summary"
    : >"$o"
    : >"$s"
    env "${GIT_SCRUB[@]/#/-u}" GITHUB_OUTPUT="$o" GITHUB_STEP_SUMMARY="$s" \
        "$REAL_BASH" "$SELECT" --root "$R" --out "$OUT" --event pull_request \
        --tiering on --base "$MAIN" --head "$PR" >/dev/null 2>&1
    assert_contains "$(command cat "$o")" "mode=narrowed" "GITHUB_OUTPUT carries mode"
    assert_contains "$(command cat "$o")" "reason=1 changed path(s)" "GITHUB_OUTPUT carries a one-line reason"
    assert_contains "$(command cat "$s")" "CI selection: NARROWED" "the job summary says NARROWED"

    : >"$o"
    : >"$s"
    env "${GIT_SCRUB[@]/#/-u}" GITHUB_OUTPUT="$o" GITHUB_STEP_SUMMARY="$s" \
        "$REAL_BASH" "$SELECT" --root "$R" --out "$OUT" --event push --tiering on >/dev/null 2>&1
    assert_contains "$(command cat "$o")" "mode=full" "a full verdict reaches GITHUB_OUTPUT too"
    assert_contains "$(command cat "$s")" "CI selection: FULL" "and the job summary"
}

# A GITHUB_OUTPUT heredoc parser: print the value of multi-line key $2 in file $1.
gh_multiline() {
    command awk -v k="$2" '
        !inb && index($0, k "<<") == 1 { d = substr($0, length(k) + 3); inb = 1; next }
        inb && $0 == d { exit }
        inb { print }' "$1"
}

test_narrowed_writes_the_change_list_output() {
    local o="$SANDBOX/gh-output-list"
    : >"$o"
    env -uGITHUB_STEP_SUMMARY "${GIT_SCRUB[@]/#/-u}" GITHUB_OUTPUT="$o" \
        "$REAL_BASH" "$SELECT" --root "$R" --out "$OUT" --event pull_request \
        --tiering on --base "$MAIN" --head "$PR" >/dev/null 2>&1
    assert_equals "plugins/p/scripts/alpha.sh" "$(gh_multiline "$o" changed)" \
        "the legs receive exactly the change list"

    : >"$o"
    env -uGITHUB_STEP_SUMMARY "${GIT_SCRUB[@]/#/-u}" GITHUB_OUTPUT="$o" \
        "$REAL_BASH" "$SELECT" --root "$R" --out "$OUT" --event push --tiering on >/dev/null 2>&1
    assert_not_contains "$(command cat "$o")" "changed<<" "a full verdict writes no change list"
}

test_delimiter_cannot_be_forged_by_a_path() {
    local o="$SANDBOX/gh-output-forge" head list
    # A MAPPED path whose name is exactly the base delimiter, on its own line in
    # the list: a fixed delimiter would end the block there and let the next
    # line be read as a key.
    g checkout -q -b forge "$FORK"
    echo x >"$R/CI_SELECT_EOF"
    echo x >"$R/plugins/p/scripts/alpha.sh"
    g add -A && g commit -qm forge
    head="$(g rev-parse HEAD)"
    g checkout -q pr
    : >"$o"
    env -uGITHUB_STEP_SUMMARY "${GIT_SCRUB[@]/#/-u}" GITHUB_OUTPUT="$o" \
        "$REAL_BASH" "$SELECT" --root "$R" --out "$OUT" --event pull_request \
        --tiering on --base "$MAIN" --head "$head" >/dev/null 2>&1
    assert_contains "$(command cat "$o")" "mode=narrowed" "fixture: both paths are mapped, so the run narrows"
    assert_contains "$(command cat "$o")" "changed<<CI_SELECT_EOF_" "the delimiter grew past the colliding path"
    list="$(gh_multiline "$o" changed)"
    assert_equals "CI_SELECT_EOF
plugins/p/scripts/alpha.sh" "$list" "the block carries BOTH paths, the colliding one included"
}

test_multiline_reason_stays_one_output_line() {
    local o="$SANDBOX/gh-output-ml"
    : >"$o"
    env -uGITHUB_STEP_SUMMARY "${GIT_SCRUB[@]/#/-u}" GITHUB_OUTPUT="$o" \
        "$REAL_BASH" "$SELECT" --root "$R" --out "$OUT" --event pull_request --tiering on \
        --full-reason "line one
line two" >/dev/null 2>&1
    assert_equals "2" "$(command awk 'END { print NR }' "$o")" "a newline in the reason cannot inject a second output key"
}

test_usage_errors_exit_2() {
    local rc=0
    "$REAL_BASH" "$SELECT" --event pull_request >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "missing --out is a usage error"
    rc=0
    "$REAL_BASH" "$SELECT" --out "$OUT" >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "missing --event is a usage error"
    rc=0
    "$REAL_BASH" "$SELECT" --event push --out "$OUT" --bogus x >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "an unknown flag is a usage error"
    rc=0
    "$REAL_BASH" "$SELECT" --event push --out "$SANDBOX/no-such-dir/x" >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "an unwritable change list is fatal, not a silent full"
}

# --- The workflow wiring, executed (#1329) ----------------------------------------
# The select step and the leg's run step are short `run:` bodies whose
# regressions (a dropped label check, a leg that narrows on a full verdict) are
# exactly what a grep of the YAML survives. So both bodies are extracted and RUN.

CI_YML="$REPO_ROOT/.github/workflows/ci.yml"
LABEL_YML="$REPO_ROOT/.github/workflows/ci-full-label.yml"

# step_body <workflow> <step name> — the `run: |` body of the named step, dedented.
step_body() {
    command awk -v want="- name: $2" '
        !found { t = $0; sub(/^[[:space:]]+/, "", t); if (t == want) { found = 1; sind = index($0, "-") }; next }
        found && !inb && /^[[:space:]]*run:[[:space:]]*\|[[:space:]]*$/ { inb = 1; next }
        found && !inb && /^[[:space:]]*- / { match($0, /^[[:space:]]*/); if (RLENGTH < sind) exit }
        inb && NF { match($0, /^[[:space:]]*/); if (ind == "") ind = RLENGTH; if (RLENGTH < ind) exit }
        inb { print substr($0, ind + 1) }' "$1"
}

test_step_extraction_is_not_vacuous() {
    assert_contains "$(step_body "$CI_YML" "Select full or narrowed")" "bin/ci-select.sh" \
        "the select step body extracts"
    assert_contains "$(step_body "$CI_YML" 'Run test suite (shard ${{ matrix.shard }})')" "tests/run-all.sh" \
        "the leg's run step body extracts"
}

# select_step <FULL_LABEL> [RUN_ATTEMPT] — run the REAL select step body from
# the real tree. RUN_ATTEMPT defaults to 1, a first run.
select_step() {
    local body tmp="$SANDBOX/runner-temp"
    command mkdir -p "$tmp"
    body="$(step_body "$CI_YML" "Select full or narrowed")"
    (cd "$REPO_ROOT" && env -uGITHUB_OUTPUT -uGITHUB_STEP_SUMMARY RUNNER_TEMP="$tmp" \
        EVENT=pull_request BASE_SHA="" HEAD_SHA="" TIERING=on FULL_LABEL="$1" \
        RUN_ATTEMPT="${2:-1}" "$REAL_BASH" -c "$body" 2>&1)
}

test_label_forces_full_through_the_real_step() {
    local out
    out="$(select_step true)"
    assert_contains "$out" "mode=full" "the ci::full-tests label forces full through the real select step"
    assert_contains "$out" "label ci::full-tests" "and names the label as the reason"
    out="$(select_step false)"
    assert_not_contains "$out" "label ci::full-tests" "without the label the reason is something else"
}

# leg_step <mode> <changed> [<commit>] — run the REAL leg body against a run-all.sh
# stub that records its arguments and the list it was handed. It runs in a depth-1
# checkout of <commit> (default: the PR merged into main), as the runner's is.
# With LEG_NO_ORIGIN set, the fetch fails.
leg_step() {
    local body fake="$SANDBOX/leg" tmp="$SANDBOX/leg-temp" sha="${3:-$MERGE}"
    command rm -rf "$fake" "$tmp"
    command mkdir -p "$tmp"
    env "${GIT_SCRUB[@]/#/-u}" "$REAL_BASH" -c '
        git init -q "$1" && cd "$1" && git remote add origin "file://$2" &&
            git fetch -q --no-tags --depth=1 origin "$3" && git checkout -q --detach FETCH_HEAD
    ' _ "$fake" "$R" "$sha" 2>/dev/null || {
        command printf 'leg_step: cannot check out %s\n' "$sha"
        return 0
    }
    [ -z "${LEG_NO_ORIGIN:-}" ] || env "${GIT_SCRUB[@]/#/-u}" git -C "$fake" remote remove origin
    command printf '#!/usr/bin/env bash\necho "ARGS: $*"\nfor a in "$@"; do [ -f "$a" ] && { echo "LIST:"; cat "$a"; }; done\n' \
        >"$fake/tests/run-all.sh"
    body="$(step_body "$CI_YML" 'Run test suite (shard ${{ matrix.shard }})')"
    (cd "$fake" && env "${GIT_SCRUB[@]/#/-u}" GITHUB_SHA="$sha" RUNNER_TEMP="$tmp" SHARD=30-scanners \
        CI_MODE="$1" CI_CHANGED="$2" "$REAL_BASH" -e -c "$body" 2>&1)
}

# main has moved on since the fork, so MAIN and the merge-base (FORK) differ.
test_leg_diffs_from_the_main_it_tests() {
    local out
    out="$(leg_step narrowed "plugins/p/scripts/alpha.sh")"
    assert_contains "$out" "--changed-base $MAIN" "the base is the merge commit's main parent, not the merge-base (#1875)"
    assert_not_contains "$out" "::warning::" "with no warning"
    assert_equals "plugins/p/scripts/alpha.sh" \
        "$(env "${GIT_SCRUB[@]/#/-u}" git -C "$SANDBOX/leg" diff --name-only "$MAIN" -- plugins docs)" \
        "and from it the leg's checkout can diff the PR's own change, without main's"

    out="$(LEG_NO_ORIGIN=1 leg_step narrowed "plugins/p/scripts/alpha.sh")"
    assert_contains "$out" "::warning::cannot read the parents" "a failed fetch warns"
    assert_contains "$out" "ARGS: --shard 30-scanners --changed-files" "without failing the leg"
    assert_not_contains "$out" "--changed-base" "and passes no base"

    # One parent: HEAD^1 would hide every PR commit but the last.
    out="$(leg_step narrowed "plugins/p/scripts/alpha.sh" "$PR")"
    assert_contains "$out" "ARGS: --shard 30-scanners --changed-files" "a checkout that is not a merge still runs the leg"
    assert_contains "$out" "::warning::cannot read the parents" "warns"
    assert_not_contains "$out" "--changed-base" "and passes no base"
}

test_leg_narrows_only_on_a_narrowed_verdict() {
    local out
    out="$(leg_step narrowed "plugins/a.sh
plugins/b.sh")"
    assert_contains "$out" "ARGS: --shard 30-scanners --changed-files" "a narrowed verdict narrows the leg"
    assert_contains "$out" "LIST:
plugins/a.sh
plugins/b.sh" "the leg hands run-all.sh exactly the list select chose"

    out="$(leg_step full "")"
    assert_contains "$out" "ARGS: --shard 30-scanners" "a full verdict runs the whole shard"
    assert_not_contains "$out" "--changed-files" "a full verdict never narrows"

    out="$(leg_step narrowed "")"
    assert_not_contains "$out" "--changed-files" "narrowed with an EMPTY list runs full"
    out="$(leg_step "" "plugins/a.sh")"
    assert_not_contains "$out" "--changed-files" "a list with no mode (select output lost) runs full"
}

# THE FULL RUN IS A RE-RUN (#1456). R1 ignored a workflow_dispatch run's Merge
# gate on PR #1454, so the merge step and the label re-run the PR's OWN
# pull_request run. A re-run replays the original payload (no new label), so
# the attempt number is select's signal. With no BASE/HEAD a first attempt goes
# full on "undecidable range", which is why the case asserts the REASON.
test_rerun_forces_full_through_the_real_step() {
    local out
    assert_contains "$(command grep -v '^[[:space:]]*#' "$CI_YML")" 'RUN_ATTEMPT: ${{ github.run_attempt }}' \
        "select binds RUN_ATTEMPT from github.run_attempt"
    out="$(select_step false 2)"
    assert_contains "$out" "mode=full" "a re-run (attempt 2) runs full through the real select step"
    assert_contains "$out" "re-run (attempt 2)" "and names the re-run as the reason"
    out="$(select_step false 1)"
    assert_not_contains "$out" "re-run (attempt" "a first attempt forces nothing"
    out="$(select_step true 2)"
    assert_contains "$out" "label ci::full-tests" "the label reason still wins when both apply"
}

# ci-full-run.sh and ci-full-label.yml read a run's full/narrowed verdict from
# the quality-gates LEG NAMES (#1456), since "Re-run failed jobs" keeps attempt
# 2 narrowed and the attempt number cannot say. Three files share that format,
# so a rename in ci.yml would make both readers see "unknown" forever.
test_leg_names_carry_the_mode_both_readers_parse() {
    local ci cfr lab
    ci="$(command grep -v '^[[:space:]]*#' "$CI_YML")"
    cfr="$(command grep -v '^[[:space:]]*#' "$REPO_ROOT/plugins/workflow/scripts/ci-full-run.sh")"
    lab="$(command grep -v '^[[:space:]]*#' "$LABEL_YML")"
    assert_contains "$ci" "name: Skill/agent quality gates (\${{ matrix.shard }}, \${{ needs.select.outputs.mode || 'no-mode' }})" \
        "ci.yml puts select's mode (or no-mode) in each leg's name"
    assert_contains "$cfr" '"Skill/agent quality gates ("*")")' "ci-full-run.sh selects the same legs"
    assert_contains "$cfr" '*", "*")") m="${line##*, }"' "and reads the mode after the last ', '"
    assert_contains "$lab" 'startswith("Skill/agent quality gates (")' "ci-full-label.yml selects the same legs"
    assert_contains "$lab" 'all($m[]; . == "full")' "it refuses only a POSITIVE full verdict, as run_mode does"
    assert_contains "$lab" '[ "$mode" = "unknown" ] && [ "$attempt" != "1" ]' "and caps an unknown mode at one re-run, as run_mode does"
}

test_label_workflow_reruns_only_on_its_label() {
    local cond body
    cond="$(command grep -v '^[[:space:]]*#' "$LABEL_YML" | command awk '/^[[:space:]]+if:/ { inb = 1 } inb { print } inb && /runs-on:/ { exit }')"
    assert_contains "$cond" "github.event.label.name == 'ci::full-tests'" "the re-run is keyed on exactly this label"
    assert_contains "$cond" "vars.CI_TIERING == 'on'" "and gated on tiering"
    assert_contains "$cond" "head.repo.full_name == github.repository" "and fork-guarded"
    body="$(step_body "$LABEL_YML" "$LABEL_STEP")"
    assert_contains "$body" 'gh run rerun "$run_id" --repo "$REPO"' "it re-runs the run (all jobs)"
    assert_contains "$body" "--event pull_request" "it picks the head's own pull_request run"
    assert_not_contains "$body" "--failed" "never --failed: select must run again to go full"
    assert_not_contains "$(command grep -v '^[[:space:]]*#' "$LABEL_YML")" "gh workflow run" \
        "it never dispatches: R1 ignores a dispatched run's Merge gate"
    assert_contains "$(command grep -v '^[[:space:]]*#' "$LABEL_YML")" "actions: write" "with the scope a re-run needs"
    assert_not_contains "$(command grep -v '^[[:space:]]*#' "$CI_YML" | command sed -n '1,/^jobs:/p')" "labeled" \
        "ci.yml itself does not trigger on labeled (every label would start a red narrowed run)"
}

# THE LABEL WORKFLOW'S RE-RUN STEP, EXECUTED (#1460). Its branches decide whether a
# real full failure is re-run (hiding a flake) or a narrowed run is left red, so
# the body runs under a stub `gh`. The stub cuts each payload down to the --json
# fields asked for and applies the step's OWN --jq with real jq.
LABEL_STEP="Re-run the head's pull_request ci.yml run"
LBL="$SANDBOX/label"
LABEL_RUNS='[{"databaseId":11,"createdAt":"2026-01-01T00:00:00Z"},
    {"databaseId":22,"createdAt":"2026-01-02T00:00:00Z"},
    {"databaseId":10,"createdAt":"2025-12-31T00:00:00Z"}]'
command mkdir -p "$LBL/bin"
command cat >"$LBL/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"$LBL/calls"
verb="$1 $2"
fields="" prog=""
while [ $# -gt 0 ]; do
    case "$1" in
        --json) fields="$2" && shift ;;
        --jq) prog="$2" && shift ;;
    esac
    shift
done
cut='def cut: with_entries(select(.key as $k | $f | split(",") | index($k)));'
seen() { grep -c "^$1" "$LBL/calls"; }
case "$verb" in
    "run list") jq --arg f "$fields" "$cut map(cut)" "$LBL/list.json" | jq -r "$prog" ;;
    "run view")
        [ "$(seen 'run view')" -gt "$BAD_VIEWS" ] || exit 1
        edit=.
        [ "$(seen 'run watch')" -ge "$WATCHES" ] || edit='.status = "in_progress" | .conclusion = ""'
        if [ "$(seen 'run rerun')" -gt 0 ]; then
            [ -z "$LOST_VIEW" ] || exit 1
            [ -z "$RACED_TO" ] || [ "$(seen sleep)" -lt "$RACE_LAG" ] || edit=".attempt = $RACED_TO"
        fi
        jq --arg f "$fields" "$cut $edit | cut" "$LBL/view.json" | jq -r "$prog"
        ;;
    "run watch") exit "$WATCH_RC" ;;
    "run rerun")
        [ "$RERUN_RC" = 0 ] || echo "run cannot be rerun; This workflow is already running" >&2
        exit "$RERUN_RC"
        ;;
    *) echo "stub gh: unexpected: $verb" >&2 && exit 64 ;;
esac
STUB
command printf '#!/usr/bin/env bash\necho "sleep $*" >>"$LBL/calls"\n' >"$LBL/bin/sleep"
command chmod +x "$LBL/bin/gh" "$LBL/bin/sleep"

# leg_job <mode text> [conclusion] — one shard leg as `gh run view --json jobs` has it.
leg_job() {
    command printf '{"name":"Skill/agent quality gates (10-a, %s)","conclusion":"%s"}' "$1" "${2:-failure}"
}

# label_step <status> <conclusion> <attempt> <jobs, comma-joined> — run the REAL
# step over one run, 22. Prints its output, then `rc=`. Run 11 is older and listed
# around it. LIST overrides the run list; these drive the stub:
#   WATCHES    the run reads in_progress until watched this many times (default 1)
#   WATCH_RC, RERUN_RC   exit codes of `run watch` and `run rerun`
#   RACED_TO   the attempt someone else started; shows after RACE_LAG sleeps (0)
#   BAD_VIEWS  this many first reads of the run fail (0)
#   LOST_VIEW  non-empty: every read after the re-run call fails
label_step() {
    local rc=0 o body
    body="$(step_body "$LABEL_YML" "$LABEL_STEP")"
    : >"$LBL/calls"
    : >"$LBL/summary"
    command printf '%s\n' "${LIST:-$LABEL_RUNS}" >"$LBL/list.json"
    command printf '{"status":"%s","conclusion":"%s","attempt":%s,"jobs":[%s]}\n' "$1" "$2" "$3" "$4" >"$LBL/view.json"
    o="$(env -uBASH_ENV PATH="$LBL/bin:$PATH" LBL="$LBL" WATCH_RC="${WATCH_RC:-0}" \
        WATCHES="${WATCHES:-1}" RERUN_RC="${RERUN_RC:-0}" RACED_TO="${RACED_TO:-}" \
        RACE_LAG="${RACE_LAG:-0}" LOST_VIEW="${LOST_VIEW:-}" BAD_VIEWS="${BAD_VIEWS:-0}" \
        GH_TOKEN=x REPO=o/r HEAD_SHA=abc123 \
        GITHUB_STEP_SUMMARY="$LBL/summary" "$REAL_BASH" -e -c "$body" 2>&1)" || rc=$?
    command printf '%s\nrc=%s\n' "$o" "$rc"
}

# expect_label <label> <exit> <re-runs: 0|1> <message fragment> <label_step output>
# The re-run is compared whole, so a `--failed` or a wrong run id is caught too.
expect_label() {
    local want=""
    [ "$3" = 0 ] || want="run rerun 22 --repo o/r"
    assert_contains "$5" "rc=$2" "$1: exits $2"
    assert_contains "$5" "$4" "$1: says why"
    assert_equals "$want" "$(command grep '^run rerun' "$LBL/calls" || true)" "$1: $3 re-run(s)"
}

need_jq() {
    command -v jq >/dev/null 2>&1 && return 0
    skip_test "jq not installed"
    return 1
}

test_label_step_reruns_a_narrowed_run() {
    need_jq || return 0
    local full narrowed
    full="$(leg_job full)"
    narrowed="$(leg_job narrowed)"
    expect_label "narrowed leg first" 0 1 "Re-ran run 22" "$(label_step completed failure 1 "$narrowed,$full")"
    assert_contains "$(command cat "$LBL/calls")" "--workflow ci.yml --event pull_request --commit abc123" "it looks for the head's own pull_request run"
    assert_contains "$(command cat "$LBL/summary")" "Full CI run started" "the job summary says so"
    assert_contains "$(command cat "$LBL/calls")" "run watch 22 --repo o/r" "and waits that run out first"
    expect_label "narrowed leg last" 0 1 "Re-ran run 22" "$(label_step completed failure 1 "$full,$narrowed")"
    # On attempt 1 an unknown mode is re-run too, so only attempt 2 shows that the
    # narrowed leg itself was read, wherever it sits.
    expect_label "narrowed leg first, attempt 2" 0 1 "Re-ran run 22" "$(label_step completed failure 2 "$narrowed,$full")"
    expect_label "narrowed leg last, attempt 2" 0 1 "Re-ran run 22" "$(label_step completed failure 2 "$full,$narrowed")"
}

test_label_step_refuses_a_real_full_failure() {
    need_jq || return 0
    local full
    full="$(leg_job full)"
    expect_label "full legs failed" 1 0 "that is a real failure" "$(label_step completed failure 1 "$full,$full")"
    expect_label "full, with a skipped narrowed leg" 1 0 "that is a real failure" \
        "$(label_step completed failure 1 "$full,$(leg_job narrowed skipped)")"
}

test_label_step_reruns_an_unknown_mode_once() {
    need_jq || return 0
    local m
    # The second is the name GitHub shows for a leg whose template never expanded.
    for m in no-mode "\${{ needs.select.outputs.mode || 'no-mode' }}"; do
        expect_label "$m, attempt 1" 0 1 "Re-ran run 22" "$(label_step completed failure 1 "$(leg_job full),$(leg_job "$m")")"
        expect_label "$m, attempt 2" 1 0 "not re-run" "$(label_step completed failure 2 "$(leg_job full),$(leg_job "$m")")"
    done
    # A leg name with no mode field at all must count as unknown, not drop out and
    # leave the other legs reading full.
    m='{"name":"Skill/agent quality gates (10-a)","conclusion":"failure"}'
    expect_label "no mode field, attempt 1" 0 1 "Re-ran run 22" "$(label_step completed failure 1 "$(leg_job full),$m")"
    expect_label "no mode field, attempt 2" 1 0 "not re-run" "$(label_step completed failure 2 "$(leg_job full),$m")"
    expect_label "no leg, attempt 1" 0 1 "Re-ran run 22" "$(label_step completed failure 1 '{"name":"Merge gate","conclusion":"failure"}')"
}

test_label_step_leaves_other_runs_alone() {
    need_jq || return 0
    # A narrowed leg throughout: only the branch under test stops the re-run.
    local narrowed
    narrowed="$(leg_job narrowed)"
    expect_label "green run" 0 0 "already passed" "$(label_step completed success 1 "$narrowed")"
    expect_label "no run" 1 0 "No pull_request ci.yml run on abc123" "$(LIST='[]' label_step completed failure 1 "$narrowed")"
    expect_label "watch ends early" 1 0 "still 'in_progress' after the watch" "$(label_step in_progress "" 1 "$narrowed")"
    assert_equals "3" "$(command grep -c '^sleep 30' "$LBL/calls")" "with a pause after each try"
    expect_label "one read fails" 0 1 "Re-ran run 22" "$(BAD_VIEWS=1 label_step completed failure 1 "$narrowed")"
    expect_label "every read fails" 1 0 "still 'unreadable' after the watch" \
        "$(BAD_VIEWS=9 label_step completed failure 1 "$narrowed")"
    expect_label "watch errors, run unfinished" 1 0 "still 'queued' after the watch" \
        "$(WATCH_RC=1 label_step queued "" 1 "$narrowed")"
    expect_label "watch errors, run finished" 0 1 "Re-ran run 22" "$(WATCH_RC=1 label_step completed failure 1 "$narrowed")"
}

# Two label events, or the merge step's ci-full-run.sh, can ask for the same
# re-run (#1462). The group serialises the first pair; the step tolerates the second.
test_label_workflow_survives_a_rerun_race() {
    local job
    job="$(command grep -v '^[[:space:]]*#' "$LABEL_YML" | command awk '/^  rerun-full:/ { inb = 1 } inb { print } inb && /^    steps:/ { exit }')"
    assert_contains "$job" "    concurrency:
      group: ci-full-label-\${{ github.event.pull_request.number }}-\${{ github.event.pull_request.head.sha }}-\${{ github.event.label.name }}
      cancel-in-progress: false" "one job per PR head and label, never cancelled mid-call"
    need_jq || return 0
    local narrowed
    narrowed="$(leg_job narrowed)"
    expect_label "lost the race" 0 1 "already has a newer attempt (2)" \
        "$(RERUN_RC=1 RACED_TO=2 label_step completed failure 1 "$narrowed")"
    assert_contains "$(command cat "$LBL/summary")" "If that attempt is narrowed, re-add the label" "the job summary does not claim that attempt is full"
    expect_label "lost the race, attempt lags" 0 1 "already has a newer attempt (2)" \
        "$(RERUN_RC=1 RACED_TO=2 RACE_LAG=3 label_step completed failure 1 "$narrowed")"
    # Someone re-ran it right after the first watch ended: follow that attempt.
    expect_label "re-run under the watch, passed" 0 0 "already passed" \
        "$(WATCHES=2 label_step completed success 2 "$(leg_job full success)")"
    expect_label "re-run under the watch, still narrowed" 0 1 "Re-ran run 22" \
        "$(WATCHES=2 label_step completed failure 2 "$narrowed")"
    expect_label "refused, attempt unreadable" 1 1 "Could not re-run run 22" \
        "$(RERUN_RC=1 LOST_VIEW=1 label_step completed failure 1 "$narrowed")"
    expect_label "refused, attempt unmoved" 1 1 "Could not re-run run 22" \
        "$(RERUN_RC=1 label_step completed failure 1 "$narrowed")"
    assert_equals "7" "$(command grep -c '^sleep 5$' "$LBL/calls")" "after allowing 30s for a lagging number"
}

# --- A pre-push pass stands in for the narrowed legs (#1606) ----------------------

BARE="$SANDBOX/remote.git"
env "${GIT_SCRUB[@]/#/-u}" git init -q --bare "$BARE"
g remote add origin "$BARE"
g push -q origin "$PR:refs/heads/pr"

# put_record <sha> <scope> <path...> — write the branch `pr`'s record.
put_record() {
    local s="$1" sc="$2" rc=0
    shift 2
    command printf '%s\n' "$@" >"$SANDBOX/rec-paths"
    env "${GIT_SCRUB[@]/#/-u}" "$REAL_BASH" "$REPO_ROOT/bin/prepush-record.sh" write --root "$R" \
        --remote origin --branch pr --sha "$s" --scope "$sc" --paths "$SANDBOX/rec-paths" >/dev/null 2>&1 || rc=$?
    assert_equals "0" "$rc" "control: the $sc record for $s was written"
}
rec_sel() { pr_sel "$MAIN" "$1" --record-remote origin --record-branch "${2:-pr}"; }

test_covering_record_is_prepush() {
    local out o="$SANDBOX/gh-output-prepush"
    put_record "$PR" narrowed plugins/p/scripts/alpha.sh
    out="$(rec_sel "$PR")"
    assert_contains "$out" "mode=prepush" "a record covering this head skips the narrowed legs"
    assert_contains "$out" "pre-push passed on $PR, coverage: narrowed" "the reason names the SHA that passed"
    assert_equals "" "$(command cat "$OUT")" "the change list is empty"
    : >"$o"
    env -uGITHUB_STEP_SUMMARY "${GIT_SCRUB[@]/#/-u}" GITHUB_OUTPUT="$o" "$REAL_BASH" "$SELECT" --root "$R" \
        --out "$OUT" --event pull_request --tiering on --base "$MAIN" --head "$PR" \
        --record-remote origin --record-branch pr >/dev/null 2>&1
    assert_contains "$(command cat "$o")" "mode=prepush" "GITHUB_OUTPUT carries the mode"
    assert_not_contains "$(command cat "$o")" "changed<<" "and no change list"
    assert_contains "$(pr_sel "$MAIN" "$PR")" "mode=narrowed" "a caller that names no record remote is unchanged"
}

test_any_doubt_about_the_record_is_narrowed() {
    local out
    out="$(rec_sel "$PR" no-such-branch)"
    assert_contains "$out" "mode=narrowed" "no record: narrowed, as before"
    assert_contains "$out" "no pre-push pass to reuse: no record" "naming the doubt"
    assert_equals "plugins/p/scripts/alpha.sh" "$(command cat "$OUT")" "with the change list intact for the legs"
    put_record "$FORK" narrowed plugins/p/scripts/alpha.sh
    assert_contains "$(rec_sel "$PR")" "mode=narrowed" "a record for another SHA: narrowed"
    put_record "$PR" narrowed plugins/other.sh
    assert_contains "$(rec_sel "$PR")" "mode=narrowed" "a record missing a changed path: narrowed"
    assert_contains "$(rec_sel "$PR" "bad..name")" "mode=narrowed" "an unusable branch name: narrowed"
    put_record "$PR" narrowed plugins/p/scripts/alpha.sh
    assert_contains "$(rec_sel "$PR")" "mode=prepush" "control: this record is honoured while the remote answers"
    g remote set-url origin "$SANDBOX/gone.git"
    out="$(rec_sel "$PR")"
    g remote set-url origin "$BARE"
    assert_contains "$out" "mode=narrowed" "an unreachable remote: narrowed"
    assert_contains "$out" "cannot list" "for that reason"
}

test_a_cut_short_path_list_is_full() {
    local out
    command mkdir -p "$SANDBOX/badsort"
    command printf '#!/usr/bin/env bash\n"%s" "$@"\nexit 2\n' "$(command -v sort)" >"$SANDBOX/badsort/sort"
    command chmod +x "$SANDBOX/badsort/sort"
    assert_contains "$(pr_sel "$MAIN" "$PR")" "mode=narrowed" "control: this range narrows"
    out="$(PATH="$SANDBOX/badsort:$PATH" pr_sel "$MAIN" "$PR")"
    assert_contains "$out" "mode=full" "a failed sort may have dropped paths, so the run is full"
    assert_contains "$out" "cannot build the changed-path list" "naming why"
}

test_an_unwritable_path_list_is_full() {
    # /dev/full opens for writing and then refuses every byte. Linux only.
    [ -c /dev/full ] || {
        skip_test "no /dev/full on this platform"
        return
    }
    local out
    out="$(pr_sel "$MAIN" "$PR" --out /dev/full)"
    assert_contains "$out" "mode=full" "legs cannot narrow on a list that was not written"
    assert_contains "$out" "cannot write the changed-path list" "naming why"
}

test_record_never_downgrades_a_full_verdict() {
    put_record "$GH_HEAD" full x
    assert_contains "$(rec_sel "$GH_HEAD")" "mode=full" "a .github change still runs full"
    put_record "$PR" full x
    assert_contains "$(pr_sel "$MAIN" "$PR" --record-remote origin --record-branch pr --full-reason "re-run (attempt 2)")" \
        "mode=full" "a re-run still runs full: this is the merge step's full run"
    assert_contains "$(sel --event push --tiering on --record-remote origin --record-branch pr)" "mode=full" "so does a push"
}

# job_block <job> — one job of ci.yml, comments stripped.
job_block() {
    command grep -v '^[[:space:]]*#' "$CI_YML" | command awk -v j="  $1:" '
        $0 == j { inb = 1; next }
        inb && /^  [a-zA-Z_-]+:[[:space:]]*$/ { exit }
        inb { print }'
}

test_workflow_wires_the_prepush_mode() {
    local reuse sel_job name
    sel_job="$(job_block select)"
    assert_contains "$sel_job" 'HEAD_REF: ${{ github.event.pull_request.head.ref }}' "select gets the branch through env"
    assert_contains "$(step_body "$CI_YML" "Select full or narrowed")" '--record-remote origin --record-branch "$HEAD_REF"' \
        "and looks for its record"
    assert_contains "$(job_block quality-gates)" "needs.select.outputs.mode != 'prepush'" "the shard legs skip on prepush"
    reuse="$(job_block prepush-reused)"
    assert_contains "$reuse" "if: needs.select.outputs.mode == 'prepush'" "the stand-in job runs only on prepush"
    assert_contains "$reuse" "run: bash tests/validate-shards.sh" "and still checks the shard manifest"
    name="Pre-push pass reused (prepush)"
    assert_contains "$reuse" "name: $name" "its name is the one the readers match"
    assert_contains "$(command cat "$REPO_ROOT/plugins/workflow/scripts/ci-full-run.sh")" "\"$name\")" "ci-full-run.sh reads it"
    assert_contains "$(command cat "$LABEL_YML")" ". == \"$name\" then \"narrowed\"" "ci-full-label.yml reads it"
}

# label_verdict <jobs JSON array> — the label workflow's OWN jq over a payload.
label_verdict() {
    local prog
    prog="$(step_body "$LABEL_YML" "$LABEL_STEP" |
        command awk '/--json status,conclusion,attempt,jobs --jq/ { inb = 1; sub(/.*--jq \047/, "") } inb { if (sub(/\047$/, "")) { print; exit } print }')"
    command printf '{"status":"completed","conclusion":"failure","attempt":2,"jobs":%s}' "$1" | jq -r "$prog"
}

test_label_workflow_reads_a_prepush_run_as_not_full() {
    command -v jq >/dev/null 2>&1 || {
        skip_test "jq not installed"
        return 0
    }
    local leg='{"name":"Skill/agent quality gates (20-golem, full)","conclusion":"failure"}'
    assert_equals "completed failure narrowed 2" \
        "$(label_verdict '[{"name":"Pre-push pass reused (prepush)","conclusion":"success"},{"name":"Skill/agent quality gates (x, full)","conclusion":"skipped"}]')" \
        "a prepush run is re-run"
    assert_equals "completed failure full 2" \
        "$(label_verdict "[$leg,{\"name\":\"Pre-push pass reused (prepush)\",\"conclusion\":\"skipped\"}]")" \
        "a full failure with that job skipped is not"
    assert_equals "completed failure unknown 2" "$(label_verdict '[{"name":"Merge gate","conclusion":"failure"}]')" "no leg at all is unknown"
}

run_test test_pr_touching_one_mapped_script_narrows "range: a one-script PR narrows and lists exactly its path"
run_test test_range_is_merge_base_form "range: merge-base form — main's post-fork change is not the PR's"
run_test test_empty_range_is_full "range: an empty range runs full"
run_test test_tiering_off_is_full "full: tiering off (the default) always runs full"
run_test test_forced_full_is_full "full: a forced full run (label / dispatch input) runs full"
run_test test_non_pr_events_are_full "full: push, workflow_dispatch, merge_group always run full"
run_test test_undecidable_shas_are_full "full: empty or absent base/head SHAs run full"
run_test test_unrelated_histories_are_full "full: no merge-base runs full"
run_test test_github_path_is_full "full: a .github/** path runs full"
run_test test_shared_plumbing_is_full "full: a tests/lib/** path runs full"
run_test test_unmapped_path_is_full "full: a path no stage maps runs full"
run_test test_unreadable_manifest_is_full "full: an unreadable shard manifest runs full"
run_test test_writes_github_output_and_summary "actions: verdict reaches GITHUB_OUTPUT and the job summary"
run_test test_narrowed_writes_the_change_list_output "actions: a narrowed verdict hands the legs exactly the change list"
run_test test_delimiter_cannot_be_forged_by_a_path "actions: a delimiter-shaped path cannot close the change-list block early"
run_test test_multiline_reason_stays_one_output_line "actions: a multi-line reason cannot inject an output key"
run_test test_step_extraction_is_not_vacuous "wiring: the select and leg step bodies extract (vacuity guard)"
run_test test_label_forces_full_through_the_real_step "wiring: the ci::full-tests label forces full through the real select step"
run_test test_leg_diffs_from_the_main_it_tests "wiring: a narrowed leg passes the main parent of the merge it tests (#1875)"
run_test test_leg_narrows_only_on_a_narrowed_verdict "wiring: a leg narrows only on mode=narrowed with a non-empty list"
run_test test_rerun_forces_full_through_the_real_step "wiring: a re-run (attempt 2) runs full through the real select step (#1456)"
run_test test_leg_names_carry_the_mode_both_readers_parse "wiring: leg names carry the mode that ci-full-run.sh and ci-full-label.yml parse (#1456)"
run_test test_label_workflow_reruns_only_on_its_label "wiring: ci-full-label.yml re-runs (never dispatches) only on its label; ci.yml ignores labeled"
run_test test_label_step_reruns_a_narrowed_run "label step: any narrowed leg is re-run (#1460)"
run_test test_label_step_refuses_a_real_full_failure "label step: a full failure is never re-run"
run_test test_label_step_reruns_an_unknown_mode_once "label step: an unknown mode is re-run on attempt 1 only"
run_test test_label_step_leaves_other_runs_alone "label step: a green, missing or unfinished run is not re-run"
run_test test_label_workflow_survives_a_rerun_race "label step: a concurrent re-run is one re-run and no red job (#1462)"
run_test test_usage_errors_exit_2 "usage: a malformed invocation exits 2"

run_test test_covering_record_is_prepush "record (#1606): a pre-push pass on this head skips the legs"
run_test test_any_doubt_about_the_record_is_narrowed "record: any doubt runs narrowed, as before"
run_test test_a_cut_short_path_list_is_full "a changed-path list that may be cut short is full"
run_test test_an_unwritable_path_list_is_full "a changed-path list that cannot be written is full"
run_test test_record_never_downgrades_a_full_verdict "record: never downgrades a full verdict"
run_test test_workflow_wires_the_prepush_mode "record: ci.yml and both readers agree on the mode"
run_test test_label_workflow_reads_a_prepush_run_as_not_full "record: the label workflow's own jq re-runs a prepush run"

generate_report
