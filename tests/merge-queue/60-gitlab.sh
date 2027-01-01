# shellcheck shell=bash
# merge-queue.sh on GitLab, and the glab stub's field check (#1479).
#
# Sourced, not executed: dispatched by tests/validate-merge-queue.sh, which
# sources the shared stubs/helpers (tests/lib/merge-queue-sandbox.sh) first.
#
# Every case here serves a glab answer, and the glab stub checks each answer
# with tests/lib/glab-fields.sh, which needs python3. So python3 is probed HERE,
# once, and only these cases skip without it (#1489). Before the split a
# suite-wide `exit 77` also skipped the GitHub, lock and rebase cases, none of
# which touch python3. test_python3_absence_skips_only_glab_cases pins that.

# Probe that python3 RUNS, not just resolves: base macOS ships a /usr/bin/python3
# shim that is on PATH but unusable without the Xcode CLT.
MQ_GLAB_SKIP=""
if ! command -v python3 >/dev/null 2>&1 || ! python3 -c 'import json' >/dev/null 2>&1; then
    MQ_GLAB_SKIP="no usable python3 — the glab stub checks its fixtures with it (tests/lib/glab-fields.sh)"
    printf '%s; the GitLab cases skip\n' "$MQ_GLAB_SKIP" >&2
fi

# glab_cases_runnable — every case in this file opens with
# `glab_cases_runnable || return 0`: a per-case skip, never a whole-gate 77.
glab_cases_runnable() {
    [ -z "$MQ_GLAB_SKIP" ] && return 0
    skip_test "$MQ_GLAB_SKIP"
    return 1
}

# assert_no_field_violations — no glab fixture served since the last call
# carried a key real GitLab does not return (#1479). reset_logs never clears the
# file and nothing else truncates it, so a case that forgets this call is still
# caught by the next caller (and by the suite's last case); the call then
# consumes the file, so one leak fails one case rather than every case after it.
assert_no_field_violations() {
    assert_equals "" "$(command cat "$SB/field-violations" 2>/dev/null)" \
        "every glab fixture served only fields real GitLab returns"
    : >"$SB/field-violations"
}

# The forge-neutral half is test_arm_refuses_a_human_merge_path in 50-arm.sh.
test_arm_refusal_reads_gitlab_auto_merge() {
    glab_cases_runnable || return 0
    local out rc head on
    arm_repo 'schema_version = 1\n[review]\nhuman_merge_paths = ["/gate.sh"]\n'
    head="$(command git -C "${ARM_REPO:?}" rev-parse HEAD)"
    for on in true false; do
        reset_logs
        printf '{"state":"opened","merge_when_pipeline_succeeds":%s}\n' "$on" >"$SB/glab_mr"
        rc=0
        out="$(mq_arm 7 --platform gitlab --head "$head" 2>"$SB/arm.err")" || rc=$?
        assert_equals "1 human-merge-path $on" "$rc $(kv "$out" read_back) $(kv "$out" armed)" "auto-merge $on"
        assert_equals 0 "$(command grep -c '^mr merge' "$SB/glab.log")" "GitLab is not asked to merge"
        if [ "$on" = true ]; then
            assert_equals armed "$(kv "$out" state)" "it is still on"
            assert_contains "$(command cat "$SB/arm.err")" "disarm it now" "and the caller is told"
        else
            assert_equals unarmed "$(kv "$out" state)" "it is off"
            assert_equals "" "$(command cat "$SB/arm.err")" "and nothing is said"
        fi
    done
    arm_repo
    assert_no_field_violations
}

test_classify_gitlab() {
    glab_cases_runnable || return 0
    reset_logs
    local out dms
    for dms in need_rebase conflict checking mergeable ci_must_pass; do
        printf '{"iid":7,"state":"opened","detailed_merge_status":"%s"}\n' "$dms" >"$SB/glab_mr"
        out="$(mq classify 7 --platform gitlab)"
        case "$dms" in
            need_rebase) assert_equals behind "$(kv "$out" state)" "need_rebase -> behind" ;;
            conflict) assert_equals conflict "$(kv "$out" state)" "conflict -> conflict" ;;
            checking) assert_equals unknown "$(kv "$out" state)" "checking -> unknown" ;;
            mergeable) assert_equals clean "$(kv "$out" state)" "mergeable -> clean" ;;
            ci_must_pass) assert_equals blocked "$(kv "$out" state)" "ci_must_pass -> blocked" ;;
        esac
    done
    printf '{"iid":7,"state":"merged","detailed_merge_status":"not_open"}\n' >"$SB/glab_mr"
    out="$(mq classify 7 --platform gitlab)"
    assert_equals merged "$(kv "$out" state)" "GitLab merged -> merged"
    assert_no_field_violations
}

test_native_queue_detection_gitlab() {
    glab_cases_runnable || return 0
    reset_logs
    local out
    printf '{"id":1,"merge_trains_enabled": true}' >"$SB/glab_project"
    out="$(mq native main --platform gitlab)"
    assert_equals gitlab-merge-train "$(kv "$out" native)" "merge_trains_enabled -> train"
    printf '{"id":1,"merge_trains_enabled":false}' >"$SB/glab_project"
    out="$(mq native main --platform gitlab)"
    assert_equals none "$(kv "$out" native)" "trains disabled -> none"
    command rm -f "$SB/glab_project"
    out="$(mq native main --platform gitlab)"
    assert_equals failed "$(kv "$out" probe)" "GitLab probe failure -> probe=failed"
    assert_no_field_violations
}

test_arm_gitlab_reads_merge_when_pipeline_succeeds() {
    glab_cases_runnable || return 0
    local out
    reset_logs
    printf '%s\n' '{"state":"opened","merge_when_pipeline_succeeds":false}' \
        '{"state":"opened","merge_when_pipeline_succeeds":true}' >"$SB/glab_mr"
    out="$(mq_arm 7 --platform gitlab --head "$HEAD40")"
    assert_equals true "$(kv "$out" armed)" "GitLab: false then true -> armed"
    assert_equals 2 "$(kv "$out" attempts)" "after one re-arm"
    assert_contains "$(command cat "$SB/glab.log")" "mr merge 7 --auto-merge --yes --sha $HEAD40" \
        "GitLab arm pins the head with --sha"
    assert_no_field_violations
}

# The remote is GitHub's, so only the platform that arm passes on makes "Implements" a
# keyword and sends the read to glab (#1911).
test_arm_gitlab_closing_keyword() {
    glab_cases_runnable || return 0
    local out rc=0 head
    arm_repo 'schema_version = 1\n[merge]\nclosing_keywords = "forbid"\n'
    command git -C "${ARM_REPO:?}" commit -q --amend -m 'change' -m 'Implements #12'
    command git -C "${ARM_REPO:?}" remote add origin https://github.com/acme/widgets.git
    head="$(command git -C "${ARM_REPO:?}" rev-parse HEAD)"
    reset_logs
    printf '{"title":"t","description":"","state":"opened","merge_when_pipeline_succeeds":false}\n' >"$SB/glab_mr"
    out="$(mq_arm 7 --platform gitlab --head "$head" 2>"$SB/arm.err")" || rc=$?
    assert_equals "1 closing-keywords" "$rc $(kv "$out" read_back)" "refused by name"
    assert_contains "$out" "hit=commit ${head:0:12}: Implements #12" "for a keyword that only GitLab has"
    assert_equals 0 "$(command grep -c '^mr merge' "$SB/glab.log")" "GitLab is never asked to merge"
    assert_equals "" "$(command cat "$SB/gh.log")" "and gh is never asked anything"
    assert_no_field_violations
    arm_repo
}

# #1386: squash is an option of the call; `merge` is refused for an MR that squashes.
test_arm_gitlab_merge_method() {
    glab_cases_runnable || return 0
    local out rc=0
    arm_repo 'schema_version = 1\n[merge]\nmethod = "squash"\n'
    reset_logs
    printf '{"merge_method":"merge","squash_option":"default_off"}\n' >"$SB/glab_project"
    printf '%s\n' '{"state":"opened","merge_when_pipeline_succeeds":true}' >"$SB/glab_mr"
    out="$(mq_arm 7 --platform gitlab --head "$HEAD40")"
    assert_equals true "$(kv "$out" armed)" "squash is allowed"
    assert_contains "$(command cat "$SB/glab.log")" "mr merge 7 --auto-merge --yes --squash --sha $HEAD40" "and asked for"
    arm_repo 'schema_version = 1\n[merge]\nmethod = "merge"\n'
    reset_logs
    printf '{"merge_method":"merge","squash_option":"default_off"}\n' >"$SB/glab_project"
    printf '%s\n' '{"state":"opened","squash":true}' >"$SB/glab_mr"
    mq_arm 7 --platform gitlab --head "$HEAD40" >/dev/null 2>"$SB/arm.err" || rc=$?
    assert_exit 3 "$rc" "an MR that squashes is not armed"
    assert_contains "$(command cat "$SB/arm.err")" "MR !7 has squashing turned on" "and the reason is shown"
    assert_equals 0 "$(command grep -c '^mr merge' "$SB/glab.log")" "GitLab is not asked to merge"
    command rm -f "$SB/glab_project"
    arm_repo
    assert_no_field_violations
}

# #1603: `unarmed` permits a push, so an unread answer must never become one.
test_armed_gitlab_needs_both_fields() {
    glab_cases_runnable || return 0
    local row want body out rc
    for row in '0 unarmed|{"state":"opened","merge_when_pipeline_succeeds":false}' \
        '1 armed|{"state":"opened","merge_when_pipeline_succeeds":true}' \
        '1 merged|{"state":"merged","merge_when_pipeline_succeeds":false}' \
        '0 unarmed|{"state":"closed","merge_when_pipeline_succeeds":false}' \
        '3 |{"state":"locked","merge_when_pipeline_succeeds":false}' \
        '3 |{"state":"opened"}' \
        '3 |{"merge_when_pipeline_succeeds":false}' \
        '3 |{"iid":7}'; do
        want="${row%%|*}"
        body="${row#*|}"
        reset_logs
        printf '%s\n' "$body" >"$SB/glab_mr"
        rc=0
        out="$(mq armed 7 --platform gitlab 2>/dev/null)" || rc=$?
        assert_equals "$want" "$rc $(kv "$out" state)" "GitLab: $body"
    done
    assert_no_field_violations
}

# AC5 (GitLab half): no server-side rebase is requested. The GitHub half and the
# greps of merge-queue.sh itself are test_never_server_side_rebase (50-arm.sh).
test_never_server_side_rebase_gitlab() {
    glab_cases_runnable || return 0
    reset_logs
    printf '%s\n' '{"state":"opened","merge_when_pipeline_succeeds":true}' >"$SB/glab_mr"
    mq_arm 7 --platform gitlab --head "$HEAD40" >/dev/null
    # Non-vacuity: the log must actually hold the arm call being inspected.
    assert_contains "$(command cat "$SB/glab.log")" "mr merge 7 --auto-merge" "glab log captured the arm"
    assert_not_contains "$(command cat "$SB/glab.log")" "rebase" "glab: never rebase"
    assert_no_field_violations
}

# ---------------------------------------------------------------------------
# 7. the glab stub's field check (#1479)
# ---------------------------------------------------------------------------

test_glab_stub_refuses_unreal_field() {
    glab_cases_runnable || return 0
    reset_logs
    local out rc=0 viol="$SB/expected-violations"
    command rm -f "$viol"
    # head_sha: an invented field (GitLab spells the MR head `sha`).
    printf '{"iid":7,"state":"opened","detailed_merge_status":"mergeable","head_sha":"x"}\n' >"$SB/glab_mr"
    MQ_VIOLATIONS="$viol" mq classify 7 --platform gitlab >/dev/null 2>&1 || rc=$?
    assert_exit 3 "$rc" "a refused MR fixture reaches classify as a glab failure"
    assert_contains "$(command cat "$viol" 2>/dev/null)" "[mr]: head_sha" \
        "the refused MR key is named and recorded"
    printf '{"id":1,"merge_trains_enabled":true,"merge_train_enabled":true}' >"$SB/glab_project"
    out="$(MQ_VIOLATIONS="$viol" mq native main --platform gitlab)"
    assert_equals failed "$(kv "$out" probe)" "a refused project fixture is a failed probe"
    assert_contains "$(command cat "$viol" 2>/dev/null)" "[project]: merge_train_enabled" \
        "the misspelled project key is named and recorded"
    # Control: real keys from both measured rows are served, and record nothing
    # (these go to the shared file, which assert_no_field_violations reads).
    printf '{"id":1,"merge_trains_enabled":true,"merge_method":"merge"}' >"$SB/glab_project"
    out="$(mq native main --platform gitlab)"
    assert_equals gitlab-merge-train "$(kv "$out" native)" "a real project key is served"
    printf '{"iid":7,"state":"opened","detailed_merge_status":"mergeable","sha":"x"}\n' >"$SB/glab_mr"
    out="$(mq classify 7 --platform gitlab)"
    assert_equals clean "$(kv "$out" state)" "a real MR key is served"
    assert_no_field_violations
}

test_glab_stub_check_crash_is_loud() {
    glab_cases_runnable || return 0
    # The check failing to run must refuse AND record, never serve unchecked.
    reset_logs
    printf '{"iid":7,"state":"opened","detailed_merge_status":"mergeable"}\n' >"$SB/glab_mr"
    local rc=0 served viol="$SB/expected-violations"
    command rm -f "$viol"
    served="$(MQ_VIOLATIONS="$viol" MQ_FIELDS="$SB/no-such.tsv" \
        "$STUB_BIN/glab" api "projects/:id/merge_requests/7" 2>/dev/null)" || rc=$?
    assert_exit 70 "$rc" "an unreadable allowlist crashes the check -> exit 70"
    assert_equals "" "$served" "and the unchecked fixture is never served"
    assert_contains "$(command cat "$viol" 2>/dev/null)" "<field check crashed>" \
        "the crash is recorded"
    # An unset lib is the same recorded crash, never a bare exit 1.
    command rm -f "$viol"
    rc=0
    MQ_VIOLATIONS="$viol" MQ_FIELDS_LIB="" "$STUB_BIN/glab" api "projects/:id/merge_requests/7" \
        >/dev/null 2>&1 || rc=$?
    assert_exit 70 "$rc" "an unset MQ_FIELDS_LIB -> exit 70"
    assert_contains "$(command cat "$viol" 2>/dev/null)" "MQ_FIELDS_LIB unset" "and is recorded"
}

test_glab_stub_refuses_unmeasured_mr_subresource() {
    glab_cases_runnable || return 0
    # `case` `*` matches `/`: an MR sub-resource other than the measured
    # pipelines list must read as a new endpoint, not as an MR (#1479 review).
    reset_logs
    local rc=0 viol="$SB/expected-violations"
    command rm -f "$viol"
    printf '{"iid":7,"state":"opened"}\n' >"$SB/glab_mr"
    MQ_VIOLATIONS="$viol" "$STUB_BIN/glab" api "projects/:id/merge_requests/7/approvals" \
        >/dev/null 2>&1 || rc=$?
    assert_exit 1 "$rc" "MR-row keys on an unmeasured MR sub-resource are refused"
    assert_contains "$(command cat "$viol" 2>/dev/null)" "[-]: <no measured row for this endpoint>" \
        "as an endpoint with no measured row"
}

test_glab_stub_default_records_to_shared_file() {
    glab_cases_runnable || return 0
    # Non-vacuity of the backstop: with MQ_VIOLATIONS unset, a refusal must land
    # in <MQ_SB>/field-violations — the file assert_no_field_violations reads. A
    # private MQ_SB keeps this case off the suite's own shared file.
    local alt="$SB/default-viol" rc=0
    command rm -rf "$alt"
    command mkdir -p "$alt"
    printf '{"id":1,"merge_train_enabled":true}' >"$alt/glab_project"
    (
        unset MQ_VIOLATIONS
        MQ_SB="$alt" "$STUB_BIN/glab" api "projects/:id"
    ) >/dev/null 2>&1 || rc=$?
    assert_exit 1 "$rc" "an unreal project key is refused on the default path"
    assert_contains "$(command cat "$alt/field-violations" 2>/dev/null)" "[project]: merge_train_enabled" \
        "and recorded in MQ_SB's field-violations, where the backstop looks"
}

# AC2 of #1489: with no usable python3, ONLY this file's cases skip. Re-runs the
# whole suite with a PATH-front python3 that exits 1 (the base-macOS shim
# shape). The child sees MQ_SELF_RUN and skips this case, so it cannot recurse.
test_python3_absence_skips_only_glab_cases() {
    if [ -n "${MQ_SELF_RUN:-}" ]; then
        skip_test "self-run child"
        return 0
    fi
    local dir out rc=0 skips stray
    dir="$SB/nopython"
    command mkdir -p "$dir"
    command cat >"$dir/python3" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
    command chmod +x "$dir/python3"
    out="$(MQ_SELF_RUN=1 PATH="$dir:$PATH" "$SCRIPT_DIR/validate-merge-queue.sh" 2>&1)" || rc=$?
    assert_exit 0 "$rc" "the suite passes without python3 (no whole-gate 77)"
    assert_contains "$out" "Failed:  0" "and nothing failed"
    # The skip-reason text names glab/GitLab, so key on the DESCRIPTION before it.
    skips="$(printf '%s\n' "$out" | command grep ' \.\.\. .*SKIP' || true)"
    stray="$(printf '%s\n' "$skips" | command grep -vE '^  (classify \(GitLab\)|native \(GitLab\)|arm \(GitLab\)|armed \(GitLab\)|no server-side rebase \(GitLab\)|glab stub:|python3 absent:)' || true)"
    assert_equals "" "$stray" "every skipped case is a GitLab/glab-stub case"
    # One skip per case defined in this file — this one included, as the child.
    assert_equals "$(command grep -c '^test_[a-z0-9_]*() {$' "$SCRIPT_DIR/merge-queue/60-gitlab.sh")" \
        "$(printf '%s\n' "$skips" | command grep -c . || true)" "one skip per 60-gitlab case, and no other"
    assert_contains "$out" "classify (GitHub): only BEHIND is behind  [10-classify.sh] ... PASS" "a GitHub case still runs"
    assert_contains "$out" "lock: second acquire is busy  [30-lock.sh] ... PASS" "a lock case still runs"
    assert_contains "$out" "rebase: moved base -> rebased + leased push  [40-rebase.sh] ... PASS" "a rebase case still runs"
}

# Backstop: runs LAST, so a case that forgot assert_no_field_violations still
# cannot pass on a refused fixture.
test_no_case_served_an_unreal_field() {
    glab_cases_runnable || return 0
    assert_no_field_violations
}
