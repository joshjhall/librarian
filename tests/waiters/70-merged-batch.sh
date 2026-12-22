# shellcheck shell=bash
# 70-merged-batch.sh — wait-merged-batch.sh, the post-merge batch verifier
# (#1434). Sourced by tests/validate-waiters.sh; uses
# tests/lib/waiters-sandbox.sh.

MB_SHA="0123456789abcdef0123456789abcdef01234567"
MB_SHA2="1123456789abcdef0123456789abcdef01234567"

mb_pipelines() { command printf 'glab api projects/grp%%2Fapp/pipelines?sha=%s&ref=release%%2F1&per_page=100&page=1' "${1:-$MB_SHA}"; }
mb_jobs() { command printf 'glab api projects/grp%%2Fapp/pipelines/%s/jobs?per_page=100&page=1' "$1"; }
mb_pl() { command printf '{"id":%s,"sha":"%s","ref":"release/1","status":"%s","source":"%s"}' "$1" "${3:-$MB_SHA}" "$2" "${4:-push}"; }
mb_job() { command printf '{"name":"%s","stage":"%s","status":"%s"}' "$1" "$2" "$3"; }

# mb_case PIPELINE_STATUS DEPLOY_STATUS — one merge whose pipeline 11 has a test
# job and a deploy job. The default branch needs url-encoding on purpose.
mb_case() {
    new_case
    command printf 'grp/app %s\n' "$MB_SHA" >"$WF_FX/batch"
    wfx "glab api projects/grp%2Fapp" '{"default_branch":"release/1"}'
    wfx "$(mb_pipelines)" "[$(mb_pl 11 "$1")]"
    wfx "$(mb_jobs 11)" "[$(mb_job unit test success),$(mb_job "deploy prod" deploy "$2")]"
}

run_mb() {
    run_waiter wait-merged-batch.sh --file "$WF_FX/batch" --level 3 --elapsed-min 45 --interval 0 "$@"
}

test_merged_batch_passed() {
    mb_case success success
    run_mb
    assert_exit 0 "$RC" "pipeline and deploy green -> 0: $ERR"
    assert_contains "$OUT" "project=grp/app sha=$MB_SHA state=passed deploy=success pipelines=11:success jobs=deploy_prod:success" \
        "one line carries the pipeline and the deploy job"
    assert_equals "summary=batch total=1 waiting=0 passed=1 failed=0" \
        "$(command printf '%s\n' "$OUT" | command tail -n 1)" "the summary is the last line"
}

test_merged_batch_failed() {
    mb_case failed skipped
    run_mb
    assert_exit 1 "$RC" "a red pipeline -> 1"
    assert_contains "$OUT" "state=failed deploy=skipped" "with the deploy it prevented"
    mb_case success failed
    run_mb
    assert_exit 1 "$RC" "a failed deploy with allow_failure leaves its pipeline green, and still -> 1"
    assert_contains "$OUT" "state=failed deploy=failed" "deploy=failed"
}

test_merged_batch_waiting() {
    mb_case running created
    run_mb
    assert_exit 9 "$RC" "a running pipeline at the ceiling -> 9"
    mb_case success running
    run_mb
    assert_exit 9 "$RC" "a green pipeline with a running deploy -> 9"
    mb_case success success
    wfx "$(mb_pipelines)" "[]"
    run_mb
    assert_exit 9 "$RC" "no pipeline yet -> 9, never passed"
    # ci-wait-gitlab.sh keeps the latest per ref; this must wait for all of them.
    mb_case success success
    wfx "$(mb_pipelines)" "[$(mb_pl 11 running),$(mb_pl 12 success "$MB_SHA" schedule)]"
    run_mb
    assert_exit 9 "$RC" "a later green run does not hide an unfinished one"
}

test_merged_batch_deploy_not_run() {
    mb_case success manual
    run_mb
    assert_exit 0 "$RC" "a manual deploy is reported, not failed"
    assert_contains "$OUT" "state=passed deploy=manual" "deploy=manual"
    assert_not_contains "$OUT" "deploy-required" "no failure to explain without the flag"
    run_mb --require-deploy
    assert_exit 1 "$RC" "--require-deploy: a manual deploy -> 1"
    assert_contains "$OUT" "state=failed deploy=manual pipelines=11:success jobs=deploy_prod:manual detail=deploy-required" \
        "and the line says why"
    run_mb --require-deploy --deploy-stage ship
    assert_exit 1 "$RC" "--require-deploy: no deploy job at all -> 1"
    assert_contains "$OUT" "deploy=none" "deploy=none"
    assert_contains "$OUT" "detail=deploy-required" "an absent deploy says why too"
    mb_case success skipped
    run_mb --require-deploy
    assert_exit 1 "$RC" "--require-deploy: a skipped deploy -> 1"
    assert_contains "$OUT" "deploy=skipped" "deploy=skipped"
    assert_contains "$OUT" "detail=deploy-required" "a skipped deploy says why too"
    mb_case failed skipped
    run_mb --require-deploy
    assert_exit 1 "$RC" "--require-deploy: a red pipeline -> 1"
    assert_not_contains "$OUT" "deploy-required" "the pipeline failed it, not the flag"
    mb_case success success
    run_mb --require-deploy --deploy-stage ship --deploy-job unit
    assert_exit 0 "$RC" "--deploy-job names a deploy outside the stage"
    assert_contains "$OUT" "jobs=unit:success" "and only that job counts"
}

test_merged_batch_two_deploy_jobs() {
    mb_case success success
    wfx "$(mb_jobs 11)" "[$(mb_job "ship eu" release failed),$(mb_job "ship us" release success)]"
    run_mb --deploy-job "ship eu" --deploy-job "ship us"
    assert_exit 1 "$RC" "the first named job failed, the last succeeded -> 1: $ERR"
    assert_contains "$OUT" "state=failed deploy=failed" "deploy=failed"
    assert_contains "$OUT" "jobs=ship_eu:failed,ship_us:success" "both named jobs count"
    # The absent job is named first, so keeping only the last flag would pass.
    wfx "$(mb_jobs 11)" "[$(mb_job "ship us" release success)]"
    run_mb --deploy-job "ship eu" --deploy-job "ship us"
    assert_exit 0 "$RC" "an absent named job is reported, not failed: $ERR"
    assert_contains "$OUT" "state=passed deploy=none" "its sibling's success does not cover it"
    assert_contains "$OUT" "jobs=ship_us:success,ship_eu:absent" "and it is named"
    run_mb --require-deploy --deploy-job "ship eu" --deploy-job "ship us"
    assert_exit 1 "$RC" "--require-deploy: an absent named job -> 1"
    assert_contains "$OUT" "detail=deploy-required" "and says why"
}

test_merged_batch_blocking_manual() {
    mb_case manual manual
    run_mb
    assert_exit 0 "$RC" "a pipeline stopped at its manual deploy is reported, not failed: $ERR"
    assert_contains "$OUT" "state=passed deploy=manual pipelines=11:manual" "deploy=manual"
    run_mb --require-deploy
    assert_exit 1 "$RC" "--require-deploy: it did not deploy -> 1"
    mb_case manual created
    run_mb
    assert_exit 9 "$RC" "stopped at a gate before the deploy -> waiting"
    assert_contains "$OUT" "state=waiting deploy=running" "and says the deploy is still to come"
    mb_case manual success
    wfx "$(mb_jobs 11)" "[$(mb_job approve gate manual)]"
    run_mb
    assert_exit 9 "$RC" "stopped at a gate, with no deploy job -> waiting"
    assert_contains "$OUT" "state=waiting deploy=none" "deploy=none"
    mb_case manual success
    run_mb
    assert_exit 0 "$RC" "deployed, then stopped at a later gate -> 0"
    assert_contains "$OUT" "state=passed deploy=success" "deploy=success"
    mb_case skipped success
    run_mb
    assert_exit 1 "$RC" "every pipeline skipped: nothing was verified -> 1"
    assert_contains "$OUT" "state=failed pipelines=11:skipped detail=pipelines-skipped" "and says so"
    mb_case manual failed
    run_mb
    assert_exit 1 "$RC" "a failed deploy beside a manual gate -> 1, not a wait"
    assert_contains "$OUT" "state=failed deploy=failed" "deploy=failed"
}

test_merged_batch_two_pipelines() {
    mb_case success success
    wfx "$(mb_pipelines)" "[$(mb_pl 11 success),$(mb_pl 12 success "$MB_SHA" web)]"
    wfx "$(mb_jobs 12)" "[$(mb_job "deploy eu" deploy failed)]"
    run_mb
    assert_exit 1 "$RC" "a failed deploy in the second pipeline -> 1: $ERR"
    assert_contains "$OUT" "jobs=deploy_prod:success,deploy_eu:failed" "both pipelines' jobs are read"
}

test_merged_batch_later_job_pages() {
    local ep="glab api projects/grp%2Fapp/pipelines"
    mb_case success success
    wfx "$ep?sha=$MB_SHA&ref=release%2F1&per_page=2&page=1" "[$(mb_pl 11 success)]"
    wfx "$ep/11/jobs?per_page=2&page=1" "[$(mb_job unit test success),$(mb_job "deploy eu" deploy success)]"
    wfx "$ep/11/jobs?per_page=2&page=2" "[$(mb_job "deploy us" deploy failed)]"
    LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE=2 run_mb
    assert_exit 1 "$RC" "a failed deploy job on page 2 -> 1: $ERR"
    LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE=2 LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES=1 run_mb
    assert_exit 3 "$RC" "a job list still full at the page cap -> 3, never passed"
}

test_merged_batch_settles_over_polls() {
    mb_case success success
    command printf 'grp/app %s\n' "$MB_SHA2" >>"$WF_FX/batch"
    wfx "$(mb_pipelines)" "[$(mb_pl 11 running)]" .1
    wfx "$(mb_pipelines "$MB_SHA2")" "[$(mb_pl 21 success "$MB_SHA2")]"
    wfx "$(mb_jobs 21)" "[$(mb_job "deploy prod" deploy success)]"
    run_waiter wait-merged-batch.sh --file "$WF_FX/batch" --level 3 --interval 0
    assert_exit 0 "$RC" "running, then green -> 0: $ERR"
    assert_equals "waiting passed passed" \
        "$(command printf '%s\n' "$OUT" | command sed -n 's/^project=.* state=\([a-z]*\) .*/\1/p' | command tr '\n' ' ' | command sed 's/ $//')" \
        "one line per state change"
    assert_equals 2 "$(command grep -cxF 'glab api projects/grp%2Fapp' "$WF_FX/calls")" "the default branch is read once per entry"
    assert_equals 1 "$(command grep -cxF "$(mb_pipelines "$MB_SHA2")" "$WF_FX/calls")" "a settled merge is not read again"
}

test_merged_batch_two_merges() {
    mb_case success success
    command printf 'grp/app %s\n' "$MB_SHA2" >>"$WF_FX/batch"
    wfx "$(mb_pipelines "$MB_SHA2")" "[$(mb_pl 21 canceled "$MB_SHA2")]"
    wfx "$(mb_jobs 21)" "[]"
    run_mb
    assert_exit 1 "$RC" "one passed, one canceled -> 1: $ERR"
    assert_contains "$OUT" "total=2 waiting=0 passed=1 failed=1" "both are counted"
}

merged_batch_tool_error_cases() {
    local want="$1"
    mb_case success success
    wfx "$(mb_pipelines)" 1 .rc
    wfx "$(mb_pipelines)" 'glab: 401 Unauthorized' .err
    run_mb
    assert_exit "$want" "$RC" "merged batch: an auth error"
    mb_case success success
    wfx "glab api projects/grp%2Fapp" '{"default_branch":null}'
    run_mb
    assert_exit "$want" "$RC" "merged batch: a project with no default branch"
    mb_case success success
    wfx "$(mb_jobs 11)" '<html>502</html>'
    run_mb
    assert_exit "$want" "$RC" "merged batch: an unparseable job list"
}

test_merged_batch_tool_errors() { merged_batch_tool_error_cases 3; }

test_merged_batch_usage() {
    mb_case success success
    command printf '\n' >>"$WF_FX/batch"
    run_mb
    assert_exit 2 "$RC" "a blank line refuses the file"
    assert_contains "$ERR" "line 2: blank line" "and is named"
    mb_case success success
    run_mb --deploy-job ""
    assert_exit 2 "$RC" "an empty value is a failed substitution"
    run_mb --nope
    assert_exit 2 "$RC" "an unknown flag"
    assert_output_empty "$(command cat "$WF_FX/calls")" "no usage error reaches GitLab"
}
