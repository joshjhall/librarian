#!/usr/bin/env bash
# CLI contract + end-to-end paths for plugins/workflow/scripts/ci-wait-gitlab.sh
# (#1432). The reducer's rules are unit tested in
# tests/python/test_gitlab_pipelines.py (#1408 convention); this suite pins what
# only the shell entry point can get wrong: arguments, exit codes, the stdout
# block, every glab call bounded, pagination, and tool errors reaching exit 3.
#
# The glab stub serves RAW glab output (JSON text, stderr noise, exit codes) per
# endpoint, so every case runs through the script's own parsing — a stub that
# pre-reduced the answer would leave the reduction untested (#1245's
# mutation-testing note). The mutation cases at the end prove it: turning a tool
# error into "pending", in either the shell or the reducer, flips the exit-3
# cases.
#
# bash-3.2 clean; coreutils via `command`.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SCRIPTS="$REPO_ROOT/plugins/workflow/scripts"
CWG="$SCRIPTS/ci-wait-gitlab.sh"
FIELDS="$SCRIPT_DIR/lib/glab-api-fields.tsv"
# The stub sources the shared field check (one copy, #1479).
export CWG_FIELDS_LIB="$SCRIPT_DIR/lib/glab-fields.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "ci-wait-gitlab.sh (#1432)"

if ! command -v python3 >/dev/null 2>&1 ||
    ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    skip_test "python3 >= 3.11 unavailable — the waiter's reducer cannot run"
    generate_report
    exit 77
fi

SB="$(command mktemp -d)"
trap 'command rm -rf "$SB"' EXIT
STUB_BIN="$SB/bin"
command mkdir -p "$STUB_BIN"

HEAD="$(command printf 'a%.0s' $(command seq 1 40))"
OLD="$(command printf 'b%.0s' $(command seq 1 40))"
MR=7
MR_EP="projects/:id/merge_requests/$MR"
MRP_EP="projects/:id/merge_requests/$MR/pipelines"

# glab stub. `glab api ENDPOINT` answers from $CWG_FX/<key>, where <key> is the
# endpoint with every non-alnum byte mapped to `_`. Per-call sequences: when
# <key>.N exists for this key's Nth call it wins, so a head can move between
# polls. Siblings: <key>.rc (exit code), <key>.err (stderr text), <key>.hang
# (never answers). An endpoint with no fixture is exit 1, so an unexpected call
# is loud. Every call is logged to $CWG_FX/calls.
#
# The stub REFUSES a JSON fixture carrying a top-level key real GitLab does not
# return for that endpoint (#1324, the #1316 lesson: a stub answering an
# invented field lets code read it, pass offline, and fail live). The allowlist
# is tests/lib/glab-api-fields.tsv, measured live, checked by the shared
# tests/lib/glab-fields.sh; a JSON fixture for an endpoint
# it has no row for is refused too, so a new endpoint forces a measurement.
# Non-JSON fixtures (the garbage cases) pass through, and a MISSING key is fine
# (the missing-field case). A refusal is exit 1 AND a line in
# $CWG_FX/field-violations, which run_cwg asserts empty — a stub refusal must
# never be what makes an exit-3 case pass.
command cat >"$STUB_BIN/glab" <<'STUB'
#!/usr/bin/env bash
fx="${CWG_FX:?}"
[ "$1" = api ] || { echo "stub: only 'glab api' is stubbed, got: $*" >&2; exit 64; }
ep="$2"
echo "$ep" >>"$fx/calls"
key="$(printf '%s' "$ep" | tr -c 'A-Za-z0-9' '_')"
n="$(grep -cxF "$ep" "$fx/calls")"
[ -e "$fx/$key.hang" ] && exec sleep 5
[ -e "$fx/$key.err" ] && cat "$fx/$key.err" >&2
src="$fx/$key"
[ -e "$fx/$key.$n" ] && src="$fx/$key.$n"
if [ ! -e "$src" ]; then
    echo "stub: no fixture for $ep" >&2
    exit 1
fi
# An unset/unreadable lib is a recorded crash too, never a bare exit 1.
[ -r "${CWG_FIELDS_LIB:-}" ] || {
    echo "$ep [-]: <field check crashed> CWG_FIELDS_LIB unset or unreadable" >>"$fx/field-violations"
    echo "stub: CWG_FIELDS_LIB unset or unreadable" >&2
    exit 70
}
# shellcheck source=tests/lib/glab-fields.sh
. "$CWG_FIELDS_LIB"
kind="$(glab_field_kind "$ep")"
bad="$(glab_field_check "${CWG_FIELDS:?}" "$kind" "$src")" || {
    echo "$ep [$kind]: <field check crashed>" >>"$fx/field-violations"
    echo "stub: field check crashed for $ep" >&2
    exit 70
}
if [ -n "$bad" ]; then
    echo "$ep [$kind]: $bad" >>"$fx/field-violations"
    echo "stub: field(s) '$bad' not returned by real GitLab for $kind (tests/lib/glab-api-fields.tsv)" >&2
    exit 1
fi
cat "$src"
[ -e "$fx/$key.rc" ] && exit "$(cat "$fx/$key.rc")"
exit 0
STUB
command chmod +x "$STUB_BIN/glab"

key() { command printf '%s' "$1" | command tr -c 'A-Za-z0-9' '_'; }

# new_case — a fresh fixture dir for one case.
new_case() {
    PAGE=100
    FX="$SB/fx.$RANDOM$RANDOM"
    command mkdir -p "$FX"
    : >"$FX/calls"
}

# fx ENDPOINT CONTENT [SUFFIX] — the raw answer for one endpoint.
fx() { command printf '%s' "$2" >"$FX/$(key "$1")${3:-}"; }

page_ep() { command printf '%s%sper_page=%s&page=%s' "$1" "$2" "${3:-100}" "$4"; }
mrp() { page_ep "$MRP_EP" '?' "${2:-100}" "$1"; }
shap() { page_ep "projects/:id/pipelines?sha=${3:-$HEAD}" '&' "${2:-100}" "$1"; }

pl() { command printf '{"id":%s,"sha":"%s","ref":"%s","status":"%s","source":"push"}' "$1" "${4:-$HEAD}" "$3" "$2"; }

# mr_case STATUS_JSON_FOR_MRP STATUS_JSON_FOR_SHAP — the MR at HEAD with the
# two pipeline lists.
mr_case() {
    new_case
    fx "$MR_EP" "{\"iid\":$MR,\"sha\":\"$HEAD\"}"
    fx "$(mrp 1)" "$1"
    fx "$(shap 1)" "$2"
}

# run_cwg ARGS… — run the waiter against the current fixtures; sets OUT, ERR, RC.
run_cwg() {
    RC=0
    OUT="$(PATH="$STUB_BIN:$PATH" CWG_FX="$FX" LIBRARIAN_CI_WAIT_POLL_TIMEOUT="${POLL:-10}" \
        LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE="${PAGE:-100}" \
        CWG_FIELDS="$FIELDS" bash "${CWG_UNDER_TEST:-$CWG}" "$@" 2>"$SB/err")" || RC=$?
    ERR="$(command cat "$SB/err")"
    # A stub refusal is exit 1 -> the waiter's exit 3, so an exit-3 case could
    # pass on the refusal alone. Every run must have served only real fields.
    # CWG_EXPECT_VIOLATION is set only by the cases that test the refusal.
    [ -n "${CWG_EXPECT_VIOLATION:-}" ] || [ ! -s "$FX/field-violations" ] ||
        _fail "fixture served a field real GitLab does not return: $(command cat "$FX/field-violations")"
}

val() {
    command printf '%s\n' "$2" | command sed -n "s/^$1=//p"
}

PUSH_OK="$(pl 11 success feature/x)"
MRE_OK="$(pl 12 success "refs/merge-requests/$MR/head")"

# --- pass / fail / pending / no pipeline -----------------------------------------

test_pass_prints_full_block() {
    mr_case "[$MRE_OK]" "[$PUSH_OK,$MRE_OK]"
    run_cwg "$MR" --level 3 --expect-head "$HEAD" --interval 0
    assert_exit 0 "$RC" "every pipeline green -> exit 0"
    assert_equals "pass" "$(val result "$OUT")" "result=pass"
    assert_equals "$HEAD" "$(val head "$OUT")" "head= names the sha judged"
    assert_equals "2" "$(val pipelines "$OUT")" "both refs counted, union deduped by id"
    assert_equals "-" "$(val verdict "$OUT")" "no timing decision was needed"
    for k in elapsed_min extensions_used ceiling_min; do
        assert_contains "$OUT" "$k=" "stdout carries $k="
    done
    assert_contains "$ERR" "ci-wait-gitlab: pipelines 11:feature/x:success,12:" \
        "one stderr line names the pipeline state"
}

test_fail_exit_1() {
    mr_case "[$(pl 12 failed "refs/merge-requests/$MR/head")]" "[$PUSH_OK]"
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 1 "$RC" "a failed pipeline -> exit 1"
    assert_equals "fail" "$(val result "$OUT")" "result=fail"
}

test_pending_stops_at_ceiling() {
    mr_case "[]" "[$(pl 11 running feature/x)]"
    run_cwg "$MR" --level 3 --elapsed-min 45 --interval 0
    assert_exit 9 "$RC" "still running at the ceiling -> exit 9"
    assert_equals "pending" "$(val result "$OUT")" "result=pending"
    assert_equals "stop" "$(val verdict "$OUT")" "the verdict came from ci-wait-timeout.sh"
    assert_equals "45" "$(val ceiling_min "$OUT")" "ceiling_min is the helper's"
}

test_pending_checkpoint_at_l1() {
    mr_case "[]" "[$(pl 11 running feature/x)]"
    run_cwg "$MR" --level 1 --elapsed-min 15 --interval 0
    assert_exit 8 "$RC" "L1 at the first checkpoint -> exit 8"
}

test_no_pipeline_yet_is_pending() {
    mr_case "[]" "[]"
    run_cwg "$MR" --level 3 --elapsed-min 45 --interval 0
    assert_exit 9 "$RC" "zero pipelines is pending, never pass"
    assert_equals "0" "$(val pipelines "$OUT")" "pipelines=0"
}

test_two_pipelines_one_running_not_pass() {
    mr_case "[$(pl 12 running "refs/merge-requests/$MR/head")]" "[$PUSH_OK]"
    run_cwg "$MR" --level 3 --elapsed-min 45 --interval 0
    assert_exit 9 "$RC" "push green + MR pipeline running -> not pass"
}

test_two_pipelines_one_failed_not_pass() {
    mr_case "[$MRE_OK]" "[$(pl 11 failed feature/x),$MRE_OK]"
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 1 "$RC" "MR pipeline green + push failed -> fail"
}

test_older_sha_ignored() {
    mr_case "[$(pl 5 failed feature/x "$OLD"),$MRE_OK]" "[$PUSH_OK]"
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 0 "$RC" "an earlier sha's red pipeline does not fail this head"
}

test_sha_mode() {
    new_case
    fx "$(shap 1)" "[$PUSH_OK]"
    run_cwg --sha "$HEAD" --level 3 --interval 0
    assert_exit 0 "$RC" "--sha mode reads the sha's pipelines"
    assert_equals "1" "$(command wc -l <"$FX/calls" | command tr -d ' ')" \
        "--sha mode makes exactly one glab call (no MR reads)"
}

test_expect_head_lag_waits() {
    mr_case "[$MRE_OK]" "[$PUSH_OK]"
    fx "$MR_EP" "{\"iid\":$MR,\"sha\":\"$OLD\"}" .1
    fx "$(shap 1 100 "$OLD")" "[$(pl 3 success feature/x "$OLD")]"
    run_cwg "$MR" --level 3 --expect-head "$HEAD" --interval 0
    assert_exit 0 "$RC" "passes once the MR head catches up"
    assert_equals "$HEAD" "$(val head "$OUT")" "head= is the pinned sha, not the stale one"
    assert_contains "$ERR" "not the expected $HEAD" "the lag is announced"
}

test_glab_stderr_noise_does_not_break_parsing() {
    mr_case "[$MRE_OK]" "[$PUSH_OK]"
    command printf 'A new version of glab is available\nwarning: deprecated\n' \
        >"$FX/$(key "$(mrp 1)").err"
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 0 "$RC" "glab's stderr is kept out of the parsed JSON"
}

# --- merged-results pipelines (#1451) ----------------------------------------------
# They run on a merge commit, so only that commit's second parent ties them to
# the MR head. TARGET is the first parent (the target branch).

MERGE_C="$(command printf 'c%.0s' $(command seq 1 40))"
TARGET="$(command printf 'd%.0s' $(command seq 1 40))"
COMMIT_EP="projects/:id/repository/commits/$MERGE_C"

mres() { pl "$1" "$2" "refs/merge-requests/$MR/merge" "${3:-$MERGE_C}"; }

# mres_case MRP_JSON SHAP_JSON [SOURCE_PARENT] — mr_case plus the merge commit,
# built from SOURCE_PARENT (default: the current head).
mres_case() {
    mr_case "$1" "$2"
    fx "$COMMIT_EP" "{\"id\":\"$MERGE_C\",\"parent_ids\":[\"$TARGET\",\"${3:-$HEAD}\"]}"
}

test_merged_results_only() {
    mres_case "[$(mres 13 success)]" "[]"
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 0 "$RC" "only a green merged-results pipeline -> pass"
    assert_equals "$HEAD" "$(val head "$OUT")" "head= is the MR head, not the merge commit"
    assert_equals "1" "$(val pipelines "$OUT")" "it is counted"
    mres_case "[$(mres 13 failed)]" "[]"
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 1 "$RC" "only a red merged-results pipeline -> fail"
    mres_case "[$(mres 13 running)]" "[]"
    run_cwg "$MR" --level 3 --elapsed-min 45 --interval 0
    assert_exit 9 "$RC" "only a running merged-results pipeline -> pending"
    assert_equals "1" "$(val pipelines "$OUT")" "pending on it, not on an empty list"
}

test_merged_results_mixed() {
    mres_case "[$(mres 13 success),$MRE_OK]" "[$PUSH_OK]"
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 0 "$RC" "head and merged-results pipelines all green -> pass"
    assert_equals "3" "$(val pipelines "$OUT")" "all three refs counted"
    mres_case "[$(mres 13 failed),$MRE_OK]" "[$PUSH_OK]"
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 1 "$RC" "green head pipelines do not hide a red merged-results one"
    mres_case "[$(mres 13 running),$MRE_OK]" "[$PUSH_OK]"
    run_cwg "$MR" --level 3 --elapsed-min 45 --interval 0
    assert_exit 9 "$RC" "green head pipelines do not hide a running merged-results one"
    mres_case "[$(mres 13 success)]" "[$(pl 11 failed feature/x)]"
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 1 "$RC" "a green merged-results pipeline does not hide a red head one"
}

test_merged_results_for_earlier_head_ignored() {
    mres_case "[$(mres 13 success)]" "[]" "$OLD"
    run_cwg "$MR" --level 3 --elapsed-min 45 --interval 0
    assert_exit 9 "$RC" "a green one built from an earlier head never passes this head"
    assert_equals "0" "$(val pipelines "$OUT")" "it is not counted"
    mres_case "[$(mres 13 failed)]" "[$PUSH_OK]" "$OLD"
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 0 "$RC" "a red one built from an earlier head does not fail this head"
}

test_merged_results_out_of_order() {
    # #1698: the highest id was built from an earlier head, so the red pipeline
    # of the current head sits behind it.
    local newer
    newer="$(command printf 'e%.0s' $(command seq 1 40))"
    mres_case "[$(mres 14 success "$newer"),$(mres 13 failed)]" "[$PUSH_OK]"
    fx "projects/:id/repository/commits/$newer" "{\"id\":\"$newer\",\"parent_ids\":[\"$TARGET\",\"$OLD\"]}"
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 1 "$RC" "a red pipeline for this head behind a newer one for an earlier head -> fail"
    assert_contains "$ERR" "13:refs/merge-requests/$MR/merge:failed" "and it is the one named"
}

test_merged_results_commit_read_once() {
    mres_case "[$(mres 13 success)]" "[]"
    fx "$(mrp 1)" "[$(mres 13 running)]" .1
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 0 "$RC" "running on poll 1, green on poll 2 -> pass"
    assert_equals "2" "$(command grep -cxF "$(mrp 1)" "$FX/calls")" "control: two polls ran"
    assert_equals "1" "$(command grep -cxF "$COMMIT_EP" "$FX/calls")" "the commit was read once"
}

test_merged_results_commit_changes_between_polls() {
    # The target branch moved mid-wait: a newer pipeline on a second merge
    # commit. Judging it by the first commit would drop it and pass.
    local merge2
    merge2="$(command printf 'e%.0s' $(command seq 1 40))"
    local ep2="projects/:id/repository/commits/$merge2"
    mres_case "[$(mres 13 success),$(mres 14 failed "$merge2")]" "[$PUSH_OK]"
    fx "$(mrp 1)" "[$(mres 13 running)]" .1
    fx "$ep2" "{\"id\":\"$merge2\",\"parent_ids\":[\"$TARGET\",\"$HEAD\"]}"
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 1 "$RC" "the newer pipeline on the new merge commit is the one judged"
    assert_equals "1" "$(command grep -cxF "$COMMIT_EP" "$FX/calls")" "the first commit was read once"
    assert_equals "1" "$(command grep -cxF "$ep2" "$FX/calls")" "the second commit was read once"
}

# --- merge-train pipelines (#1701) --------------------------------------------------

test_train_pipelines_never_count() {
    local st sha train
    # On its own commit, and on the head itself (a fast-forward project).
    for sha in "$MERGE_C" "$HEAD"; do
        for st in failed running success; do
            train="$(pl 14 "$st" "refs/merge-requests/$MR/train" "$sha")"
            # No commit fixture: reading the train commit would be exit 3.
            mr_case "[$train]" "[$PUSH_OK,$train]"
            run_cwg "$MR" --level 3 --elapsed-min 45 --interval 0
            assert_exit 0 "$RC" "a $st train pipeline on ${sha%"${sha#?}"}… leaves a green head passing"
            assert_equals "1" "$(val pipelines "$OUT")" "it is not counted"
            mr_case "[$train]" "[]"
            run_cwg "$MR" --level 3 --elapsed-min 45 --interval 0
            assert_exit 9 "$RC" "a $st train pipeline alone is pending, never a verdict"
        done
    done
}

# --- pagination ------------------------------------------------------------------

test_two_page_mr_list() {
    new_case
    fx "$MR_EP" "{\"iid\":$MR,\"sha\":\"$HEAD\"}"
    fx "$(mrp 1 2)" "[$(pl 1 success a "$OLD"),$(pl 2 success b "$OLD")]"
    fx "$(mrp 2 2)" "[$(pl 12 failed "refs/merge-requests/$MR/head")]"
    fx "$(shap 1 2)" "[$PUSH_OK]"
    PAGE=2 run_cwg "$MR" --level 3 --interval 0
    assert_exit 1 "$RC" "the head's failure on page 2 is seen"
    assert_true "command grep -qxF '$(mrp 2 2)' '$FX/calls'" "Page 2 of the MR list was requested"
}

test_page_cap_is_exit_3() {
    new_case
    fx "$MR_EP" "{\"iid\":$MR,\"sha\":\"$HEAD\"}"
    fx "$(mrp 1 2)" "[$(pl 1 success a "$OLD"),$(pl 2 success b "$OLD")]"
    fx "$(mrp 2 2)" "[$(pl 3 success c "$OLD"),$(pl 4 success d "$OLD")]"
    fx "$(shap 1 2)" "[$PUSH_OK]"
    PAGE=2 LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES=2 \
        run_cwg "$MR" --level 3 --interval 0
    assert_exit 3 "$RC" "a list running past the page cap is an incomplete read -> 3"
    assert_contains "$ERR" "page cap hit" "the cap is named"
    assert_true "! command grep -qxF '$(mrp 3 2)' '$FX/calls'" "No page past the cap is fetched"
}

# --- tool errors: exit 3, never pending ------------------------------------------
# Each case is a function so the mutation tests below can replay it against a
# mutant. They leave the fixtures in place and run the waiter at the ceiling, so
# a tool error misread as pending would come back as 9, not 3.

case_glab_nonzero() {
    mr_case "[$MRE_OK]" "[$PUSH_OK]"
    command printf '1' >"$FX/$(key "$(mrp 1)").rc"
}
case_unparseable() {
    new_case
    fx "$(shap 1)" "<html>502 Bad Gateway</html>"
}
case_missing_field() {
    new_case
    fx "$(shap 1)" '[{"id":11,"sha":"'"$HEAD"'","ref":"feature/x"}]'
}
case_auth_error_nonzero() {
    mr_case "[$MRE_OK]" "[$PUSH_OK]"
    command printf 'glab: 401 Unauthorized\n' >"$FX/$(key "$MR_EP").err"
    command printf '1' >"$FX/$(key "$MR_EP").rc"
}
case_auth_error_body() {
    new_case
    fx "$(shap 1)" '{"message":"401 Unauthorized"}'
}
# A failure on page 2 of the MR list goes through the paging loop's own `rows`
# read and the next-page fetch, not the page-1 path the cases above take.
mr_page1_full() {
    new_case
    PAGE=2
    fx "$MR_EP" "{\"iid\":$MR,\"sha\":\"$HEAD\"}"
    fx "$(mrp 1 2)" "[$(pl 1 success a "$OLD"),$(pl 2 success b "$OLD")]"
    fx "$(shap 1 2)" "[$PUSH_OK]"
}
case_page2_glab_error() {
    mr_page1_full
    fx "$(mrp 2 2)" "[]"
    command printf '1' >"$FX/$(key "$(mrp 2 2)").rc"
}
case_page2_garbage() {
    mr_page1_full
    fx "$(mrp 2 2)" "<html>502 Bad Gateway</html>"
}

# The merge commit's read fails, or answers without the field that ties it.
case_merge_commit_error() {
    mres_case "[$(mres 13 success)]" "[$PUSH_OK]"
    command printf '1' >"$FX/$(key "$COMMIT_EP").rc"
}
case_merge_commit_no_parents() {
    mres_case "[$(mres 13 success)]" "[$PUSH_OK]"
    fx "$COMMIT_EP" "{\"id\":\"$MERGE_C\"}"
}
case_merge_commit_other_id() {
    mres_case "[$(mres 13 success)]" "[$PUSH_OK]"
    fx "$COMMIT_EP" "{\"id\":\"$OLD\",\"parent_ids\":[\"$TARGET\",\"$HEAD\"]}"
}

# run_tool_case NAME — set the case's fixtures up and run the waiter at the
# ceiling. MR-mode cases have an MR fixture; the rest run in --sha mode.
run_tool_case() {
    "$1"
    if [ -e "$FX/$(key "$MR_EP")" ]; then
        run_cwg "$MR" --level 3 --elapsed-min 45 --interval 0
    else
        run_cwg --sha "$HEAD" --level 3 --elapsed-min 45 --interval 0
    fi
}

TOOL_CASES="case_glab_nonzero case_unparseable case_missing_field case_auth_error_nonzero case_auth_error_body case_page2_glab_error case_page2_garbage case_merge_commit_error case_merge_commit_no_parents case_merge_commit_other_id"

test_tool_errors_exit_3() {
    local c
    for c in $TOOL_CASES; do
        run_tool_case "$c"
        assert_exit 3 "$RC" "$c -> exit 3 (tool error, never pending)"
        assert_equals "" "$OUT" "$c prints no result block"
    done
    run_tool_case case_auth_error_nonzero
    assert_contains "$ERR" "401 Unauthorized" "glab's own error reaches stderr"
}

test_hang_is_bounded_exit_3() {
    mr_case "[$MRE_OK]" "[$PUSH_OK]"
    : >"$FX/$(key "$MR_EP").hang"
    POLL=1 run_cwg "$MR" --level 3 --interval 0
    assert_exit 3 "$RC" "a glab call past LIBRARIAN_CI_WAIT_POLL_TIMEOUT -> exit 3"
    assert_contains "$ERR" "no answer within 1s" "the bound is named"
}

test_missing_python_exit_3() {
    local nopy="$SB/nopy" t
    command mkdir -p "$nopy"
    for t in dirname mktemp sleep cat rm date; do
        command ln -sf "$(command -v "$t")" "$nopy/$t"
    done
    command ln -sf "$STUB_BIN/glab" "$nopy/glab"
    new_case
    RC=0
    OUT="$(PATH="$nopy" CWG_FX="$FX" "$BASH" "$CWG" --sha "$HEAD" --level 3 2>"$SB/err")" || RC=$?
    assert_exit 3 "$RC" "no python3 -> exit 3, never a silent pending"
    assert_contains "$(command cat "$SB/err")" "python3 not found" "the message is actionable"
}

# --- usage -----------------------------------------------------------------------

test_usage_errors_exit_2() {
    new_case
    local args
    for args in "" "--level 3" "7 --sha $HEAD --level 3" "--sha short --level 3" \
        "--sha $HEAD --expect-head $HEAD --level 3" "x7 --level 3" \
        "7 --level 3 --expect-head nope" "7 --level 3 --bogus" "7 8 --level 3"; do
        RC=0
        # shellcheck disable=SC2086  # word-split on purpose: each case is an argv
        bash "$CWG" $args >/dev/null 2>&1 || RC=$?
        assert_exit 2 "$RC" "usage error -> exit 2: '$args'"
    done
    RC=0
    LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES=0 bash "$CWG" 7 --level 3 >/dev/null 2>&1 || RC=$?
    assert_exit 2 "$RC" "a zero page cap is a usage error"
    RC=0
    LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE=101 bash "$CWG" 7 --level 3 >/dev/null 2>&1 || RC=$?
    assert_exit 2 "$RC" "a page size over GitLab's 100 cap is a usage error (it would read page 1 as the whole list)"
    # The boundary 100 itself is accepted: run_cwg passes PAGE_SIZE=100 to every
    # end-to-end case above, so an off-by-one (-lt 100) fails all of them.
}

test_bad_level_is_helpers_exit_2() {
    mr_case "[]" "[]"
    run_cwg "$MR" --level 7 --interval 0
    assert_exit 2 "$RC" "ci-wait-timeout.sh owns --level; its usage error is ours"
}

# --- mutation: a tool error turned into "pending" must fail these cases ---------

MUT="$SB/mut"
command mkdir -p "$MUT"
command cp "$SCRIPTS/ci-wait-gitlab.sh" "$SCRIPTS/gitlab-pipelines.py" \
    "$SCRIPTS/bounded-run.sh" "$SCRIPTS/ci-wait-timeout.sh" \
    "$SCRIPTS/threshold-check.sh" "$SCRIPTS/librarian-config-env.sh" "$MUT/"

# mutant_exits SCRIPT — the exit code of every tool case under SCRIPT.
mutant_exits() {
    local c codes=""
    for c in $TOOL_CASES; do
        CWG_UNDER_TEST="$1" run_tool_case "$c"
        codes="$codes $RC"
    done
    command printf '%s' "${codes# }"
}

test_mutation_shell_tool_error_to_pending() {
    local m="$MUT/shell"
    command mkdir -p "$m"
    command cp "$MUT"/* "$m/" 2>/dev/null || true
    command sed 's/^    polled="\$(poll)" || exit 3$/    polled="$(poll)" || polled="result=pending\nhead=-"; polled="$(printf "%b" "$polled")"/' \
        "$CWG" >"$m/ci-wait-gitlab.sh"
    if command cmp -s "$CWG" "$m/ci-wait-gitlab.sh"; then
        _fail "shell mutation did not apply — the anchor line moved"
        return 0
    fi
    local codes
    codes="$(mutant_exits "$m/ci-wait-gitlab.sh")"
    assert_equals "9 9 9 9 9 9 9 9 9 9" "$codes" \
        "mutant shell: every tool case reads as pending to the ceiling (exit 9), proving the exit-3 assertion bites"
}

test_mutation_reducer_tool_error_to_pending() {
    local m="$MUT/py"
    command mkdir -p "$m"
    command cp "$MUT"/* "$m/" 2>/dev/null || true
    # The InputError arm: the `return 3` right after its stderr print. (The
    # backstop arm below it also returns 3, so anchor on the print, not on
    # `return 3` alone.)
    local anchor='        print(f"gitlab-pipelines: {exc}", file=sys.stderr)'
    if [ "$(command grep -cxF "$anchor" "$SCRIPTS/gitlab-pipelines.py")" != 1 ]; then
        _fail "reducer mutation anchor is not unique — update the mutation"
        return 0
    fi
    # One sed program per line: BSD sed needs a newline (or `;`) before `}`.
    command sed '/^        print(f"gitlab-pipelines: {exc}", file=sys.stderr)$/{
n
s/^        return 3$/        print("result=pending\\npipelines=0\\nsummary=-\\nsha=-\\nrows=0\\nfull=0"); return 0/
}' "$SCRIPTS/gitlab-pipelines.py" >"$m/gitlab-pipelines.py"
    if command cmp -s "$SCRIPTS/gitlab-pipelines.py" "$m/gitlab-pipelines.py"; then
        _fail "reducer mutation did not apply — the InputError arm moved"
        return 0
    fi
    local c
    for c in case_unparseable case_missing_field case_auth_error_body; do
        CWG_UNDER_TEST="$m/ci-wait-gitlab.sh" run_tool_case "$c"
        assert_exit 9 "$RC" "mutant reducer: $c reads as pending (proves the exit-3 assertion bites)"
    done
}

# --- the stub's field check (#1324) ------------------------------------------------

# fields_of KIND — the allowlist row for KIND, one key per line.
fields_of() {
    command awk -F '\t' -v k="$1" '$1 == k { print $2 }' "$FIELDS" | command tr ' ' '\n'
}

test_stub_refuses_unreal_field() {
    mr_case "[$MRE_OK]" "[$PUSH_OK]"
    fx "$MR_EP" "{\"iid\":$MR,\"sha\":\"$HEAD\",\"head_sha\":\"$HEAD\"}"
    CWG_EXPECT_VIOLATION=1 run_cwg "$MR" --level 3 --interval 0
    assert_exit 3 "$RC" "a refused fixture reaches the waiter as a glab failure"
    assert_contains "$ERR" "'head_sha' not returned by real GitLab for mr" "the refusal names the invented field"
    assert_contains "$(command cat "$FX/field-violations" 2>/dev/null)" "[mr]: head_sha" \
        "the refusal is recorded, so run_cwg's guard would catch it"
}

test_stub_lists_are_per_endpoint() {
    # `name` is real on the project pipelines list and absent from the MR one.
    local named="{\"id\":11,\"sha\":\"$HEAD\",\"ref\":\"feature/x\",\"status\":\"success\",\"name\":\"n\"}"
    mr_case "[$MRE_OK]" "[$named]"
    run_cwg "$MR" --level 3 --interval 0
    assert_exit 0 "$RC" "control: name on the project pipelines list is served"
    mr_case "[$named]" "[$PUSH_OK]"
    CWG_EXPECT_VIOLATION=1 run_cwg "$MR" --level 3 --interval 0
    assert_contains "$(command cat "$FX/field-violations" 2>/dev/null)" "[mr_pipelines]: name" \
        "name on the MR pipelines list is refused"
}

test_stub_refuses_unmeasured_endpoint() {
    new_case
    fx "projects/:id/jobs" '[{"id":1}]'
    local rc=0
    CWG_FX="$FX" CWG_FIELDS="$FIELDS" "$STUB_BIN/glab" api "projects/:id/jobs" >/dev/null 2>&1 || rc=$?
    assert_exit 1 "$rc" "a JSON fixture for an endpoint with no measured row is refused"
    assert_contains "$(command cat "$FX/field-violations")" "no measured row" "and recorded"
    fx "projects/:id/jobs" 'not json'
    rc=0
    CWG_FX="$FX" CWG_FIELDS="$FIELDS" "$STUB_BIN/glab" api "projects/:id/jobs" >/dev/null 2>&1 || rc=$?
    assert_exit 0 "$rc" "a non-JSON fixture passes through (the garbage cases need it)"
}

test_stub_error_body_and_crash_path() {
    # GitLab's error body is valid on every endpoint (the `error` row union).
    new_case
    fx "$MR_EP" '{"message":"404 Not found"}'
    local rc=0
    CWG_FX="$FX" CWG_FIELDS="$FIELDS" "$STUB_BIN/glab" api "$MR_EP" >/dev/null 2>&1 || rc=$?
    assert_exit 0 "$rc" "an error body is served on the mr endpoint"
    assert_equals "" "$(command cat "$FX/field-violations" 2>/dev/null)" "and records no violation"
    # The check itself failing must be loud AND recorded, never a silent serve.
    rc=0
    CWG_FX="$FX" CWG_FIELDS="$FX/no-such.tsv" "$STUB_BIN/glab" api "$MR_EP" >/dev/null 2>&1 || rc=$?
    assert_exit 70 "$rc" "an unreadable allowlist crashes the check -> exit 70"
    assert_contains "$(command cat "$FX/field-violations" 2>/dev/null)" "<field check crashed>" \
        "the crash is recorded, so run_cwg's guard would catch it"
    # An unset lib is the same recorded crash (#1490). The MESSAGE is what pins
    # the stub's own branch: without it the check still dies further down, with
    # the same exit 70 but a line that does not name the cause.
    local served
    command rm -f "$FX/field-violations"
    rc=0
    served="$(CWG_FX="$FX" CWG_FIELDS="$FIELDS" CWG_FIELDS_LIB="" \
        "$STUB_BIN/glab" api "$MR_EP" 2>/dev/null)" || rc=$?
    assert_exit 70 "$rc" "an unset CWG_FIELDS_LIB -> exit 70"
    assert_equals "" "$served" "and the unchecked fixture is never served"
    assert_contains "$(command cat "$FX/field-violations" 2>/dev/null)" "CWG_FIELDS_LIB unset" \
        "and the recorded line names the unset lib"
}

# kind_of ENDPOINT — glab_field_kind's answer, sourced in a subshell so the lib
# does not leak into this suite.
kind_of() {
    (
        # shellcheck source=tests/lib/glab-fields.sh
        . "$CWG_FIELDS_LIB"
        glab_field_kind "$1"
    )
}

test_field_kind_table() {
    # Pins every arm of glab_field_kind, and the order of the ones that overlap
    # (#1490): `*` matches `/`, so the MR sub-resource arms must precede the
    # bare-MR one, and the measured sub-resources must precede the catch-all.
    local want ep
    while read -r want ep; do
        assert_equals "$want" "$(kind_of "$ep")" "$ep -> $want"
    done <<'TABLE'
mr projects/:id/merge_requests/7
mr projects/42/merge_requests/7
mr projects/group%2Frepo/merge_requests/7
mr projects/:id/merge_requests/7/merge
mr_pipelines projects/:id/merge_requests/7/pipelines
issues projects/:id/merge_requests/7/closes_issues
- projects/:id/merge_requests/7/approvals
- projects/:id/merge_requests/7/notes/3
pipelines projects/:id/pipelines
jobs projects/:id/pipelines/11/jobs
- projects/:id/pipelines/11
commits projects/:id/repository/commits?ref_name=abc..def&per_page=100
commit projects/:id/repository/commits/abc
- projects/:id/repository/commits/abc/statuses
project projects/:id
- projects/:id/jobs
- projects/:id/merge_requests
- pipelines
- merge_requests/7
- user
mr projects/:id/merge_requests/7?include=a/b
mr_pipelines projects/:id/merge_requests/7/pipelines?per_page=100&page=2
pipelines projects/:id/pipelines?sha=abc&per_page=100
project projects/:id?license=true
TABLE
}

test_reducer_reads_only_real_fields() {
    # Structural pin: every field the reducer requires must be one GitLab
    # returns, on every endpoint it parses. head_sha reads the MR object
    # (`require(doc, …)`); parse_pipelines reads both pipeline lists
    # (`require(item, …)`); tied_merge_sha reads the merge commit
    # (`require(commit, …)`). Non-empty first, or the pin is vacuous.
    local red="$SCRIPTS/gitlab-pipelines.py" f kind mr_f item_f commit_f
    mr_f="$(command sed -n 's/.*require(doc, "\([a-z_]*\)".*/\1/p' "$red")"
    item_f="$(command sed -n 's/.*require(item, "\([a-z_]*\)".*/\1/p' "$red")"
    commit_f="$(command sed -n 's/.*require(commit, "\([a-z_]*\)".*/\1/p' "$red")"
    assert_not_empty "$commit_f" "the reducer's commit reads were found"
    assert_not_empty "$mr_f" "the reducer's MR reads were found"
    assert_not_empty "$item_f" "the reducer's pipeline reads were found"
    # The extraction sees require() only, so pin that assumption: a raw
    # `item.get("x")` / `doc["x"]` read would bypass this check silently.
    assert_equals "" "$(command grep -nE '(item|doc|commit)(\.get\(|\[)' "$red" || true)" \
        "the reducer reads raw glab objects through require() only"
    for f in $mr_f; do
        assert_contains " $(fields_of mr | command tr '\n' ' ') " " $f " "MR field '$f' is real"
    done
    for f in $commit_f; do
        assert_contains " $(fields_of commit | command tr '\n' ' ') " " $f " "commit field '$f' is real"
    done
    for kind in mr_pipelines pipelines; do
        for f in $item_f; do
            assert_contains " $(fields_of "$kind" | command tr '\n' ' ') " " $f " "$kind field '$f' is real"
        done
    done
}

run_test test_pass_prints_full_block "pass: exit 0 + the full key=value block + stderr state line"
run_test test_fail_exit_1 "a failed pipeline -> exit 1"
run_test test_pending_stops_at_ceiling "pending at the ceiling -> exit 9 (helper's verdict)"
run_test test_pending_checkpoint_at_l1 "pending at an L1 checkpoint -> exit 8"
run_test test_no_pipeline_yet_is_pending "no pipeline yet -> pending, never pass"
run_test test_two_pipelines_one_running_not_pass "two pipelines on one sha, one running -> not pass"
run_test test_two_pipelines_one_failed_not_pass "two pipelines on one sha, one failed -> fail"
run_test test_older_sha_ignored "an older sha's pipeline is ignored"
run_test test_sha_mode "--sha mode reads only the sha's pipelines"
run_test test_expect_head_lag_waits "--expect-head: a lagging MR head is pending"
run_test test_glab_stderr_noise_does_not_break_parsing "glab stderr warnings do not reach the parser"
run_test test_merged_results_only "merged-results pipeline only: green passes, red fails, running waits (#1451)"
run_test test_merged_results_mixed "merged-results + head pipelines: every one must be green (#1451)"
run_test test_merged_results_for_earlier_head_ignored "a merged-results pipeline for an earlier head is ignored (#1451)"
run_test test_merged_results_out_of_order "a red pipeline behind a newer one for an earlier head is seen (#1698)"
run_test test_merged_results_commit_read_once "the merge commit is read once across polls (#1451)"
run_test test_merged_results_commit_changes_between_polls "a new merge commit mid-wait is read and judged (#1451)"
run_test test_train_pipelines_never_count "a merge-train pipeline never passes, fails or holds the wait (#1701)"
run_test test_two_page_mr_list "a 2-page MR pipeline list is read in full"
run_test test_page_cap_is_exit_3 "the page cap -> exit 3, no page past it"
run_test test_tool_errors_exit_3 "glab non-zero / unparseable / missing field / auth error -> exit 3"
run_test test_hang_is_bounded_exit_3 "a hung glab call is bounded -> exit 3"
run_test test_missing_python_exit_3 "no python3 -> exit 3"
run_test test_usage_errors_exit_2 "usage errors -> exit 2"
run_test test_bad_level_is_helpers_exit_2 "bad --level -> exit 2 from ci-wait-timeout.sh"
run_test test_mutation_shell_tool_error_to_pending "mutation: shell tool error -> pending flips the exit-3 cases"
run_test test_mutation_reducer_tool_error_to_pending "mutation: reducer tool error -> pending flips the exit-3 cases"
run_test test_stub_refuses_unreal_field "stub: a fixture field real GitLab does not return is refused (#1324)"
run_test test_stub_lists_are_per_endpoint "stub: allowlists are per endpoint (name is pipelines-only)"
run_test test_stub_refuses_unmeasured_endpoint "stub: an unmeasured endpoint's JSON is refused; non-JSON passes"
run_test test_stub_error_body_and_crash_path "stub: an error body is served; a crashed check or unset lib is exit 70 and recorded"
run_test test_field_kind_table "glab_field_kind: every arm, and the order of the overlapping ones (#1490)"
run_test test_reducer_reads_only_real_fields "every field the reducer requires is one GitLab returns"

generate_report
