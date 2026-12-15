# shellcheck shell=bash
# ci-wait.sh same-head-after-rerun cross-check (#1338).
#
# Sourced, not executed: dispatched by tests/validate-ci-wait.sh, which sources
# the shared stubs/helpers (tests/lib/ci-wait-sandbox.sh) first.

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

# run_scrubbed <env-assignments>... -- <args>... — run_cw with the opt-in env
# scrubbed first, so an operator's exported opt-in cannot turn a fail-closed
# assertion green. Assignments before `--` are applied after the scrub.
run_scrubbed() {
    local envs=()
    while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
        envs+=("$1")
        shift
    done
    [ "$#" -gt 0 ] || {
        command printf 'run_scrubbed: missing the -- separator\n' >&2
        return 2
    }
    shift
    RC=0
    OUT="$(cw_env env -uLIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED -uLIBRARIAN_CI_WAIT_REQUIRED_CHECKS \
        ${envs[@]+"${envs[@]}"} "$CW" "$@" --interval 0 2>&1)" || RC=$?
}

# assert_refused <label> — the run was #1347's refusal, not some other exit 3:
# exit 3, the refusal's own message naming the opt-in, no verdict on stdout,
# and no Actions run read (it refuses at the switch).
assert_refused() {
    assert_exit 3 "$RC" "$1: fails closed"
    assert_contains "$OUT" "cannot be verified — refusing" "$1: it is the #1347 refusal"
    assert_contains "$OUT" "--allow-unverified-required" "$1: the refusal names the opt-in"
    assert_not_contains "$OUT" "result=" "$1: no verdict reaches stdout"
    assert_equals "0" "$(runs_calls)" "$1: refused at the switch, before any run is read"
}

# #1347: under the PAT fallback a declared required check cannot be seen, so the
# wait refuses (exit 3) BEFORE reading any run — a green run must not pass it.
test_required_checks_fail_closed_in_fallback() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_scrubbed -- 7 --level 3 --require-check "Merge gate"
    assert_refused "--require-check"
    # The env spelling is the same declaration and refuses the same way.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_scrubbed LIBRARIAN_CI_WAIT_REQUIRED_CHECKS='Merge gate,Deploy' -- 7 --level 3
    assert_refused "LIBRARIAN_CI_WAIT_REQUIRED_CHECKS"
    assert_contains "$OUT" "2 required check(s)" "both env names are counted"
    # An explicit opt-in of 0 is the default, not an opt-in: still refused.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_scrubbed LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED=0 -- 7 --level 3 --require-check "Merge gate"
    assert_refused "explicit ALLOW_UNVERIFIED_REQUIRED=0"
    # No declaration: the fallback still passes on green runs, unchanged.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_scrubbed -- 7 --level 3
    assert_exit 0 "$RC" "nothing declared: the fallback judges by runs as before"
    assert_equals "-" "$(val required_verified "$OUT")" "nothing declared -> required_verified=-"
}

# The opt-in (flag or env) restores judging by runs, and says so on STDOUT.
test_allow_unverified_required_opt_in() {
    need_jq || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_scrubbed -- 7 --level 3 --require-check "Merge gate" --allow-unverified-required
    assert_exit 0 "$RC" "the flag opt-in judges by Actions runs"
    assert_equals "0" "$(val required_verified "$OUT")" "an opted-in fallback pass is required_verified=0"
    assert_equals "actions" "$(val source "$OUT")" "and names its source"
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_scrubbed LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED=1 LIBRARIAN_CI_WAIT_REQUIRED_CHECKS='Merge gate' -- 7 --level 3
    assert_exit 0 "$RC" "the env opt-in judges by Actions runs"
    assert_equals "0" "$(val required_verified "$OUT")" "env opt-in pass is required_verified=0"
    # The flag opts in even when the env says 0: the flag is the explicit ask.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_scrubbed LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED=0 -- 7 --level 3 --require-check "Merge gate" --allow-unverified-required
    assert_exit 0 "$RC" "the flag opts in over an env of 0"
    assert_equals "0" "$(val required_verified "$OUT")" "flag over env=0 -> required_verified=0"
    # The opt-in does not soften a red run.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed failure)]"
    run_scrubbed -- 7 --level 3 --require-check "Merge gate" --allow-unverified-required
    assert_exit 1 "$RC" "an opted-in fallback still fails on a red run"
    assert_equals "0" "$(val required_verified "$OUT")" "an opted-in fallback fail is required_verified=0"
    # ...and an opted-in pending wait (exit 8 at L2) carries the key too.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z in_progress '')]"
    run_scrubbed -- 7 --level 2 --require-check "Merge gate" --allow-unverified-required
    assert_exit 8 "$RC" "an opted-in fallback with a running workflow is pending"
    assert_equals "0" "$(val required_verified "$OUT")" "an opted-in fallback pending is required_verified=0"
    # A value other than 0/1 is a usage error, before any poll.
    reset "$GREEN"
    run_scrubbed LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED=yes -- 7 --level 3
    assert_exit 2 "$RC" "a non-0/1 opt-in env is a usage error"
    assert_equals "0" "$(polls)" "and stops before polling"
    # The flag must not launder a malformed env value: still a usage error.
    reset "$GREEN"
    run_scrubbed LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED=yes -- 7 --level 3 --allow-unverified-required
    assert_exit 2 "$RC" "a malformed opt-in env is reported even with the flag"
    assert_equals "0" "$(polls)" "and stops before polling (flag + bad env)"
}

# The checks API sees names, so a declared gate it passed is verified.
test_required_verified_on_checks_path() {
    need_jq || return 0
    reset '[{"bucket":"pass","name":"lint"},{"bucket":"pass","name":"Merge gate"}]'
    run_scrubbed -- 7 --level 3 --require-check "Merge gate"
    assert_exit 0 "$RC" "required check listed green -> pass"
    assert_equals "1" "$(val required_verified "$OUT")" "checks-API pass with a declared gate -> required_verified=1"
    # The opt-in is a no-op while the checks API answers: still verified.
    run_scrubbed LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED=1 -- 7 --level 3 --require-check "Merge gate"
    assert_exit 0 "$RC" "opt-in exported, checks API readable -> pass"
    assert_equals "checks" "$(val source "$OUT")" "the checks API still decides"
    assert_equals "1" "$(val required_verified "$OUT")" "the opt-in does not demote a checks-API verdict"
    reset '[{"bucket":"fail","name":"Merge gate"}]'
    run_scrubbed -- 7 --level 3 --require-check "Merge gate"
    assert_exit 1 "$RC" "required check listed red -> fail"
    assert_equals "1" "$(val required_verified "$OUT")" "a checks-API fail is decided by the source that sees names -> 1"
    # Pending on the checks path, required check still unlisted: the key is 1
    # (the checks API decided), NOT a claim the check is present — documented.
    reset "$POST_RERUN_CHECKS"
    run_scrubbed -- 7 --level 2 --require-check "Merge gate"
    assert_exit 8 "$RC" "required check unlisted on the checks path -> pending"
    assert_equals "1" "$(val required_verified "$OUT")" "checks-path pending -> required_verified=1 (the checks API decided)"
    reset '[{"bucket":"pass","name":"lint"}]'
    run_scrubbed -- 7 --level 3
    assert_exit 0 "$RC" "nothing declared -> pass"
    assert_equals "-" "$(val required_verified "$OUT")" "nothing declared -> required_verified=-"
}
