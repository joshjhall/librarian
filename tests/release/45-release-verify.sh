# shellcheck shell=bash
# Group D2 — verify-publish.sh — release toolchain tests (#1065).
#
# verify_ci_release is what keeps `release.sh --full-auto` from exiting 0 while
# release.yml publishes nothing. Before #1065 the script printed a prediction and
# exited 0, and v0.15.0 shipped no Release. These cases pin the three outcomes
# the function must keep apart: verified (0), observed failure (1), and could
# not observe (2).
#
# Sourced by tests/validate-release.sh after tests/lib/release-sandbox.sh, which
# provides write_gh_release_stub and the gh_fixture_* helpers. The stub applies
# the production --jq filters with REAL jq, so every case needs jq.

# run_verify <sandbox> [timeout]
# Sources verify-publish.sh in a subshell with stub gh/git first on PATH and runs
# verify_ci_release 9.9.9. Echoes stdout+stderr and keeps the exit code.
# A sandbox file named `no_tag` makes the git stub resolve the tag to nothing.
# RV_EPOCH, when set, is passed as the push epoch (the creation floor's base).
# RV_COSIGN=stub points RELEASE_VERIFY_COSIGN at write_cosign_stub's stub;
# otherwise it names a command that does not exist, so the real cosign a host
# may have on PATH never runs against stub data (cosign absent).
run_verify() {
    local sb="$1" tmo="${2:-2}" stub="$1/stubbin" cosign="cosign-absent-in-tests"
    write_gh_release_stub "$stub" "$sb"
    if [ "${RV_COSIGN:-}" = stub ]; then
        write_cosign_stub "$stub" "$sb"
        cosign="$stub/cosign"
    fi
    command cat >"$stub/git" <<EOF
#!/bin/sh
[ -e "$sb/no_tag" ] && exit 128
[ "\$1" = rev-parse ] && echo "$RELEASE_TAG_SHA"
exit 0
EOF
    command chmod +x "$stub/git"
    (
        PATH="$stub:$PATH" GH_REPO="joshjhall/librarian"
        RELEASE_VERIFY_TIMEOUT="$tmo" RELEASE_VERIFY_INTERVAL="${RV_INTERVAL:-1}"
        RELEASE_VERIFY_COSIGN="$cosign"
        export PATH GH_REPO RELEASE_VERIFY_TIMEOUT RELEASE_VERIFY_INTERVAL RELEASE_VERIFY_COSIGN
        # shellcheck source=bin/lib/release/verify-publish.sh
        source "$REPO_ROOT/bin/lib/release/verify-publish.sh"
        verify_ci_release 9.9.9 "${RV_EPOCH:-}"
    ) 2>&1
}

# need_jq — skip the case when jq is absent. CI installs it (ci.yml).
need_jq() {
    command -v jq >/dev/null 2>&1 && return 0
    skip_test "jq not installed (the gh stub applies the real --jq filters)"
    return 1
}

test_release_verify_success() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    out="$(run_verify "$sb")" || rc=$?
    assert_exit 0 "$rc" "green run + both assets → exit 0"
    assert_contains "$out" "Release v9.9.9 published:" "success names the verified release"
    assert_true "grep -q 'release view v9.9.9' '$sb/gh_calls'" "the assets were actually checked, not just the run"
    # cosign is absent here (run_verify's default): exit 0 must say the
    # signature was not checked, never imply it was (#1470 AC2).
    assert_contains "$out" "cosign not found, so the signature was NOT verified" "cosign absence is reported"
    assert_not_contains "$out" "signature verified with cosign" "never claims a signature check"
    assert_true "! grep -q 'release download' '$sb/gh_calls'" "nothing is downloaded without cosign"
}

test_release_verify_run_failed() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_run "$sb" completed failure
    out="$(run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "failed run → exit 1"
    assert_contains "$out" "concluded 'failure'" "names the conclusion"
    assert_contains "$out" "Tag v9.9.9 EXISTS, but the GitHub Release does NOT" "states tag exists, release does not"
    assert_contains "$out" "actions/runs/42" "names the run URL"
    assert_contains "$out" "Validate tagged tree (10-portability) (failure)" "names the failing job"
    assert_not_contains "$out" "Publish GitHub Release (skipped)" "a skipped job is not listed as failing"
    assert_contains "$out" "gh run rerun 42 --failed" "says what to do about it"
}

test_release_verify_run_cancelled() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_run "$sb" completed cancelled
    out="$(run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "cancelled run (the v0.15.0 shape) → exit 1"
    assert_contains "$out" "concluded 'cancelled'" "names the cancelled conclusion"
    assert_true "! grep -q 'release view' '$sb/gh_calls'" "a non-green run fails before any release lookup"
}

test_release_verify_assets_missing_despite_green() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    # The case that motivated verifying ARTIFACTS: green run, signature absent.
    gh_fixture_run "$sb" completed success
    gh_fixture_release "$sb" 9.9.9 "librarian-9.9.9.tar.gz"
    out="$(run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "green run with a missing asset → exit 1"
    assert_contains "$out" "assets are missing: librarian-9.9.9.tar.gz.sigstore.json" "names the missing asset"
    assert_not_contains "$out" "Release v9.9.9 published:" "never claims success"
}

test_release_verify_release_missing_despite_green() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_run "$sb" completed success
    command printf 'release not found\n' >"$sb/ghfx/release_view.err"
    command printf '1\n' >"$sb/ghfx/release_view.rc"
    out="$(run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "green run with no Release object → exit 1"
    assert_contains "$out" "NO GitHub Release exists" "states the release is absent"
}

test_release_verify_gh_absent() {
    local sb out rc=0
    make_bin_sandbox sb
    # PATH holds only a dir with no gh. verify-publish.sh must give up BEFORE it
    # needs anything else and report rc 2: unobserved, not success (AC4).
    command mkdir -p "$sb/empty"
    out="$( (
        # shellcheck disable=SC2123  # deliberately gh-less PATH
        PATH="$sb/empty" GH_REPO="joshjhall/librarian"
        export PATH GH_REPO
        # shellcheck source=bin/lib/release/verify-publish.sh
        source "$REPO_ROOT/bin/lib/release/verify-publish.sh"
        verify_ci_release 9.9.9
    ) 2>&1)" || rc=$?
    assert_exit 2 "$rc" "gh absent → exit 2"
    assert_contains "$out" "release is NOT verified: gh CLI not found" "says it could not observe, and why"
}

test_release_verify_timeout_still_running() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_run "$sb" in_progress ""
    out="$(run_verify "$sb" 2)" || rc=$?
    assert_exit 2 "$rc" "deadline passes mid-run → exit 2, not 1"
    assert_contains "$out" "STILL RUNNING" "says the run is still running"
    assert_contains "$out" "It has NOT failed" "distinguishes still-running from failed"
    assert_contains "$out" "gh run watch 42" "says how to keep watching"
}

test_release_verify_ignores_run_at_other_commit() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    # A deleted and re-pushed tag leaves an older run under the same tag name.
    # The NEWEST listed run is green but at a different commit. The run at the
    # tag's commit failed. Selecting by name and --limit 1 would report the stale
    # green run. Selecting by headSha must report the failure.
    local stale='{"databaseId":7,"headSha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","createdAt":"2099-01-02T00:00:00Z","status":"completed","conclusion":"success","url":"https://github.com/joshjhall/librarian/actions/runs/7"}'
    gh_fixture_run "$sb" completed failure
    gh_fixture_release "$sb" 9.9.9 "librarian-9.9.9.tar.gz" "librarian-9.9.9.tar.gz.sigstore.json"
    command printf '[%s,%s]\n' "$stale" "$(command cat "$sb/ghfx/run_view.json")" >"$sb/ghfx/run_list.json"
    out="$(run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "the run at the tag's commit (failed) decides, not the newest run"
    assert_contains "$out" "actions/runs/42" "reports the run at the tag's commit"
    assert_not_contains "$out" "actions/runs/7" "never reports the stale run"
}

test_release_verify_no_run_at_tag_commit() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    # Only a run at another commit exists, and none appears for this one: that
    # is unobserved (rc 2), never a borrowed verdict.
    gh_fixture_run "$sb" completed success "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    out="$(run_verify "$sb" 2)" || rc=$?
    assert_exit 2 "$rc" "no run at the tag's commit → exit 2"
    assert_contains "$out" "no release.yml run for v9.9.9 at $RELEASE_TAG_SHA" "names the commit it waited for"
}

test_release_verify_bad_knob() {
    local sb out rc knob
    # Every knob goes through the same integer guard. A mistyped knob must not
    # read as a pass or crash in arithmetic. Table-driven so a knob dropped from
    # the guard's loop is caught by name.
    for knob in RELEASE_VERIFY_TIMEOUT RELEASE_VERIFY_INTERVAL RELEASE_VERIFY_CALL_BOUND RELEASE_VERIFY_SKEW RELEASE_VERIFY_COSIGN_BOUND; do
        make_bin_sandbox sb
        rc=0
        out="$(
            # run_verify sets TIMEOUT/INTERVAL itself, so route those two
            # through its parameters and export the others directly.
            case "$knob" in
                RELEASE_VERIFY_TIMEOUT) run_verify "$sb" abc ;;
                RELEASE_VERIFY_INTERVAL) RV_INTERVAL=abc run_verify "$sb" ;;
                *) export "$knob=abc" && run_verify "$sb" ;;
            esac
        )" || rc=$?
        assert_exit 2 "$rc" "$knob=abc → exit 2"
        assert_contains "$out" "must be integer seconds, got 'abc'" "$knob: names the bad value"
        assert_true "[ ! -e '$sb/gh_calls' ]" "$knob: a bad knob fails before any gh call"
    done
}

test_release_verify_unresolvable_tag() {
    local sb out rc=0
    make_bin_sandbox sb
    : >"$sb/no_tag"
    out="$(run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "a tag that resolves to no commit → exit 2"
    assert_contains "$out" "cannot resolve v9.9.9 to a commit" "says the tag could not be resolved"
}

test_release_verify_polls_until_complete() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    # Polling path: the run is not listed on the first poll, then appears in
    # progress, then `run view` reports it completed. Every other case starts
    # with a static, already-final fixture and never takes this path.
    gh_fixture_published "$sb" 9.9.9
    command cp "$sb/ghfx/run_view.json" "$sb/ghfx/done.json"
    command printf '[]\n' >"$sb/ghfx/run_list.1.json"
    command sed 's/"status":"completed","conclusion":"success"/"status":"in_progress","conclusion":""/' \
        "$sb/ghfx/done.json" >"$sb/ghfx/run_view.1.json"
    command sed 's/^/[/; s/$/]/' "$sb/ghfx/run_view.1.json" >"$sb/ghfx/run_list.2.json"
    out="$(run_verify "$sb" 30)" || rc=$?
    assert_exit 0 "$rc" "a run that completes on a later poll verifies"
    assert_contains "$out" "Release v9.9.9 published:" "reports the verified release"
    assert_true "grep -q '^run view 42' '$sb/gh_calls'" "switched from run list to run view once the run was found"
}

test_release_verify_gh_error_then_recovers() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    # A transient gh failure is retried, not treated as an outcome.
    gh_fixture_published "$sb" 9.9.9
    command printf 'HTTP 502: Bad Gateway\n' >"$sb/ghfx/run_list.1.err"
    command printf '1\n' >"$sb/ghfx/run_list.1.rc"
    out="$(run_verify "$sb" 30)" || rc=$?
    assert_exit 0 "$rc" "one transient gh failure is retried, then verifies"
    assert_true "[ \"\$(grep -c '^run list' '$sb/gh_calls')\" -ge 2 ]" "the failed poll was actually retried"
}

test_release_verify_gh_never_answers() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    # gh fails on every poll: the deadline report must carry the last error.
    gh_fixture_published "$sb" 9.9.9
    command printf 'HTTP 502: Bad Gateway\n' >"$sb/ghfx/run_list.err"
    command printf '1\n' >"$sb/ghfx/run_list.rc"
    out="$(run_verify "$sb" 2)" || rc=$?
    assert_exit 2 "$rc" "gh failing until the deadline → exit 2"
    assert_contains "$out" "last gh error: HTTP 502: Bad Gateway" "the last gh error is reported"
}

test_release_verify_release_view_error_unverified() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    # A release lookup that fails for any reason other than "not found" is
    # unobserved (2), not proof the release is missing (1).
    gh_fixture_run "$sb" completed success
    command printf 'HTTP 503: Service Unavailable\n' >"$sb/ghfx/release_view.err"
    command printf '1\n' >"$sb/ghfx/release_view.rc"
    out="$(run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "a non-'not found' release-view error → exit 2"
    assert_contains "$out" "could not be read (HTTP 503" "carries the gh error"
}

test_release_verify_ignores_stale_run_at_same_commit() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    # The tag was deleted and re-pushed at the SAME commit after a failure, so the
    # commit pin alone cannot tell the runs apart. The old cancelled run is listed
    # first. Only the run created since the push may decide.
    local stale='{"databaseId":7,"headSha":"'"$RELEASE_TAG_SHA"'","createdAt":"2000-01-01T00:00:00Z","status":"completed","conclusion":"cancelled","url":"https://github.com/joshjhall/librarian/actions/runs/7"}'
    gh_fixture_published "$sb" 9.9.9
    command printf '[%s,%s]\n' "$stale" "$(command cat "$sb/ghfx/run_view.json")" >"$sb/ghfx/run_list.json"
    out="$(run_verify "$sb")" || rc=$?
    assert_exit 0 "$rc" "a stale run at the same commit does not decide the outcome"
    assert_not_contains "$out" "actions/runs/7" "never reports the stale run"
}

test_release_verify_waits_past_stale_run_at_same_commit() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    # Right after the re-push only the stale run is listed. That is "not yet
    # observed" (2), never the stale run's 'cancelled' (1).
    gh_fixture_run "$sb" completed cancelled "$RELEASE_TAG_SHA" "2000-01-01T00:00:00Z"
    out="$(run_verify "$sb" 2)" || rc=$?
    assert_exit 2 "$rc" "only a stale same-commit run → exit 2, not its verdict"
    assert_not_contains "$out" "concluded 'cancelled'" "the stale run's conclusion is not reported"
}

test_release_verify_gh_fails_after_run_found() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    # The run is found in progress, then every `run view` fails. Its state is
    # unknown, so the message must not claim it is "still running".
    gh_fixture_run "$sb" in_progress ""
    command printf 'HTTP 401: Bad credentials\n' >"$sb/ghfx/run_view.err"
    command printf '1\n' >"$sb/ghfx/run_view.rc"
    out="$(run_verify "$sb" 2)" || rc=$?
    assert_exit 2 "$rc" "gh failing after the run was found → exit 2"
    assert_not_contains "$out" "STILL RUNNING" "an unobserved run is not claimed to be running"
    assert_contains "$out" "gh stopped answering about run 42" "says the run could not be observed"
    assert_contains "$out" "Last gh error: HTTP 401: Bad credentials" "carries the last gh error"
}

# A run created 2026-01-01T00:00:00Z = epoch 1767225600. The default skew is 60.
test_release_verify_floor_boundary_accepts() {
    need_jq || return 0
    local sb out rc=0
    # Each half gets its own sandbox, so the exit-0 check pins the floor
    # comparison and not fixture state left over from the other half.
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    gh_fixture_run "$sb" completed success "$RELEASE_TAG_SHA" "2026-01-01T00:00:00Z"
    # pushed 1767225660, skew 60 → floor 1767225600 == createdAt: accepted (>=).
    out="$(RV_EPOCH=1767225660 run_verify "$sb")" || rc=$?
    assert_exit 0 "$rc" "a run created exactly at the floor is accepted"
    assert_contains "$out" "Release v9.9.9 published:" "the at-floor run decided the outcome"
    rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    gh_fixture_run "$sb" completed success "$RELEASE_TAG_SHA" "2026-01-01T00:00:00Z"
    out="$(RV_EPOCH=1767225600 RELEASE_VERIFY_SKEW=0 run_verify "$sb")" || rc=$?
    assert_exit 0 "$rc" "with RELEASE_VERIFY_SKEW=0 a run created at the push second is accepted"
    assert_contains "$out" "Release v9.9.9 published:" "the push-second run decided the outcome"
}

test_release_verify_floor_boundary_rejects() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    gh_fixture_run "$sb" completed success "$RELEASE_TAG_SHA" "2026-01-01T00:00:00Z"
    # pushed 1767225661 → floor 1767225601: the run is one second too old.
    out="$(RV_EPOCH=1767225661 run_verify "$sb" 2)" || rc=$?
    assert_exit 2 "$rc" "a run created one second before the floor is ignored"
    assert_contains "$out" "created since the push" "reports no qualifying run"
}

test_release_verify_bad_push_epoch() {
    local sb out rc=0
    make_bin_sandbox sb
    out="$(RV_EPOCH=yesterday run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "a non-numeric push epoch → exit 2"
    assert_contains "$out" "no usable push time" "names the bad push time"
}

test_release_verify_cannot_bound_gh() {
    local sb out rc=0 stub
    make_bin_sandbox sb
    stub="$sb/stubbin"
    write_gh_release_stub "$stub" "$sb"
    # PATH has gh but no sleep/mktemp/cat, so gh calls could not be bounded.
    # The verifier must refuse (2) rather than poll unbounded or claim success.
    out="$( (
        # shellcheck disable=SC2123  # deliberately stripped PATH
        PATH="$stub" GH_REPO="joshjhall/librarian"
        export PATH GH_REPO
        # shellcheck source=bin/lib/release/verify-publish.sh
        source "$REPO_ROOT/bin/lib/release/verify-publish.sh"
        verify_ci_release 9.9.9 1767225600
    ) 2>&1)" || rc=$?
    assert_exit 2 "$rc" "no way to bound gh calls → exit 2"
    assert_contains "$out" "gh calls cannot be bounded" "says why it could not verify"
    assert_true "[ ! -e '$sb/gh_calls' ]" "no gh call was made unbounded"
}

test_release_verify_mktemp_fails() {
    local sb out rc=0
    make_bin_sandbox sb
    # A failing mktemp must stop the verifier at exit 2, not let it poll with
    # nowhere to capture gh's errors.
    command mkdir -p "$sb/stubbin"
    command cat >"$sb/stubbin/mktemp" <<'EOF'
#!/bin/sh
exit 1
EOF
    command chmod +x "$sb/stubbin/mktemp"
    out="$(run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "mktemp failing → exit 2"
    assert_contains "$out" "mktemp failed" "names the failure"
    assert_true "[ ! -e '$sb/gh_calls' ]" "no gh call was made"
}

test_release_verify_gh_call_times_out() {
    need_jq || return 0
    local sb out rc=0 t0 took
    make_bin_sandbox sb
    # gh hangs on `run list` past RELEASE_VERIFY_CALL_BOUND. bounded_run returns
    # 124 and gh_call rewrites that into a readable error, which must reach the
    # deadline report. The stub would answer green after its sleep, so a bound
    # that never fired shows up as exit 0, and as a ~10s case.
    gh_fixture_published "$sb" 9.9.9
    command printf '10\n' >"$sb/ghfx/run_list.sleep"
    t0=$SECONDS
    out="$(RELEASE_VERIFY_CALL_BOUND=1 run_verify "$sb" 1)" || rc=$?
    took=$((SECONDS - t0))
    assert_exit 2 "$rc" "a gh call past the bound, then the deadline → exit 2"
    assert_contains "$out" "last gh error: gh run list did not answer within 1s" "the 124 is rewritten into the reported gh error"
    assert_not_contains "$out" "Release v9.9.9 published:" "a hung gh never reads as verified"
    assert_true "[ $took -lt 8 ]" "the bound cut the 10s call short (took ${took}s)"
}

test_release_verify_failed_jobs_unlistable() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    # The run is listed already completed, so the only `run view` call is the
    # failed-jobs lookup. When it fails, the failure must still be reported
    # (exit 1), with a fallback line instead of a job list.
    gh_fixture_run "$sb" completed failure
    command printf 'HTTP 502: Bad Gateway\n' >"$sb/ghfx/run_view.err"
    command printf '1\n' >"$sb/ghfx/run_view.rc"
    out="$(run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "failed run whose jobs cannot be listed → still exit 1"
    assert_contains "$out" "concluded 'failure'" "names the conclusion"
    assert_contains "$out" "Failing job(s): could not be listed. Open the run URL above." "says the jobs could not be listed"
    assert_true "grep -q '^run view 42 .*--json jobs' '$sb/gh_calls'" "the fallback came from a failed jobs call, not a skipped one"
    assert_not_contains "$out" "Validate tagged tree (10-portability) (failure)" "no job list is invented"
    assert_contains "$out" "gh run rerun 42 --failed" "the remediation survives the fallback"
}

# --- asset sizes and the sigstore bundle (#1470) ------------------------------

# The two zero-size shapes: a 0-byte tarball and a 0-byte bundle. Each carries
# the right NAME, which is all the check looked at before #1470.
test_release_verify_zero_size_asset() {
    need_jq || return 0
    local sb out rc which
    for which in tarball bundle; do
        make_bin_sandbox sb
        gh_fixture_run "$sb" completed success
        if [ "$which" = tarball ]; then
            gh_fixture_release "$sb" 9.9.9 "librarian-9.9.9.tar.gz=0" "librarian-9.9.9.tar.gz.sigstore.json"
        else
            gh_fixture_release "$sb" 9.9.9 "librarian-9.9.9.tar.gz" "librarian-9.9.9.tar.gz.sigstore.json=0"
        fi
        rc=0
        out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
        assert_exit 1 "$rc" "zero-size $which → exit 1"
        assert_contains "$out" "assets are empty:" "$which: states an asset is empty"
        assert_contains "$out" "(0 bytes)" "$which: names the size"
        assert_not_contains "$out" "Release v9.9.9 published:" "$which: never claims success"
        assert_true "[ ! -e '$sb/cosign_calls' ]" "$which: an empty asset fails before cosign runs"
    done
}

test_release_verify_size_field_absent() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_run "$sb" completed success
    # No size field at all: unknown is not "non-empty".
    gh_fixture_release "$sb" 9.9.9 "librarian-9.9.9.tar.gz=" "librarian-9.9.9.tar.gz.sigstore.json"
    out="$(run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "an asset with no size → exit 1"
    assert_contains "$out" "librarian-9.9.9.tar.gz (- bytes)" "names the sizeless asset"
}

test_release_verify_cosign_verified() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 0 "$rc" "cosign accepts the bundle → exit 0"
    assert_contains "$out" "signature verified with cosign verify-blob" "states the signature was verified"
    assert_true "grep -q 'release download v9.9.9' '$sb/gh_calls'" "both assets were downloaded"
    # The README § "Verifying a release" recipe, with the concrete tag.
    assert_true "grep -F -- '--certificate-identity https://github.com/joshjhall/librarian/.github/workflows/release.yml@refs/tags/v9.9.9 ' '$sb/cosign_calls' >/dev/null" \
        "pins release.yml at the exact tag as the signer"
    assert_true "grep -F -- '--certificate-oidc-issuer https://token.actions.githubusercontent.com ' '$sb/cosign_calls' >/dev/null" \
        "pins the GitHub Actions OIDC issuer"
    assert_true "grep -E -- '--bundle [^ ]*/librarian-9\\.9\\.9\\.tar\\.gz\\.sigstore\\.json .*/librarian-9\\.9\\.9\\.tar\\.gz\$' '$sb/cosign_calls' >/dev/null" \
        "verifies the downloaded tarball against the downloaded bundle"
}

# Each recognised verdict, verbatim from cosign v3 run against a real release
# (v0.22.0) with a tampered blob, a wrong identity, a wrong issuer, and a
# cert-less bundle. Each must read as an OBSERVED failure: exit 1.
test_release_verify_cosign_rejects() {
    need_jq || return 0
    local sb out rc msg i=0
    # A leading warning line must not displace the verdict in the message.
    for msg in \
        'Error: failed to verify signature: could not verify message: invalid signature when validating ASN.1 encoded signature' \
        'Error: failed to verify certificate identity: no matching CertificateIdentity found, last error: expected SAN value "https://github.com/joshjhall/librarian/.github/workflows/release.yml@refs/tags/v9.9.9", got "https://github.com/joshjhall/librarian/.github/workflows/release.yml@refs/tags/v0.22.0"' \
        'Error: failed to verify certificate identity: no matching CertificateIdentity found, last error: expected issuer value "https://token.actions.githubusercontent.com", got "https://accounts.google.com"' \
        'Error: bundle does not contain cert for verification, please provide public key'; do
        i=$((i + 1))
        make_bin_sandbox sb
        gh_fixture_published "$sb" 9.9.9
        command printf 'WARNING: Skipping tlog verification is an insecure practice\n%s\nerror during command execution: …\n' "$msg" >"$sb/ghfx/cosign.out"
        command printf '1\n' >"$sb/ghfx/cosign.rc"
        rc=0
        out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
        assert_exit 1 "$rc" "verdict $i: a recognised cosign rejection → exit 1"
        assert_contains "$out" "signature verification FAILED" "verdict $i: states the signature failed"
        assert_contains "$out" "cosign said: $msg" "verdict $i: quotes the verdict line, not the warning before it"
        assert_not_contains "$out" "Release v9.9.9 published:" "verdict $i: never claims success"
    done
}

# cosign exits 1 when it cannot reach the TUF CDN too, with the same rc as a
# tampered blob. Measured with a dead proxy and an empty TUF cache. That is
# "could not check" (2), never "the release is bad" (1).
test_release_verify_cosign_network_error_unverified() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    command printf 'WARNING: something unrelated\n%s\n' 'Error: setting trusted material: getting trusted root from TUF for new bundle verification: error getting live trusted root: failed to create TUF client failed to load metadata: tuf refresh failed: Get "https://tuf-repo-cdn.sigstore.dev/17.root.json": proxyconnect tcp: dial tcp 127.0.0.1:9: connect: connection refused' >"$sb/ghfx/cosign.out"
    command printf '1\n' >"$sb/ghfx/cosign.rc"
    out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "cosign offline → exit 2, not a failed release"
    assert_contains "$out" "could not reach a verdict (exit 1), so the signature was NOT verified" "states the signature was not checked"
    assert_contains "$out" "tuf refresh failed" "quotes cosign's Error line past a leading warning"
    assert_not_contains "$out" "signature verification FAILED" "a network error never reads as a bad signature"
}

test_release_verify_cosign_unknown_error_unverified() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    # An unrecognised message at an unexpected rc: no verdict was observed.
    command printf 'Error: something new\n' >"$sb/ghfx/cosign.out"
    command printf '3\n' >"$sb/ghfx/cosign.rc"
    out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "an unrecognised cosign failure → exit 2"
    assert_contains "$out" "could not reach a verdict (exit 3)" "names cosign's exit code"
}

# No recognised verdict and no `Error:` line (a panic, a bare message, or no
# output at all): still unobserved (2), quoting what there is.
test_release_verify_cosign_no_error_line_unverified() {
    need_jq || return 0
    local sb out rc body want
    for body in 'panic: runtime error: index out of range' ''; do
        make_bin_sandbox sb
        gh_fixture_published "$sb" 9.9.9
        command printf '%s' "$body" >"$sb/ghfx/cosign.out"
        command printf '2\n' >"$sb/ghfx/cosign.rc"
        rc=0
        out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
        want="${body:-(cosign printed nothing)}"
        assert_exit 2 "$rc" "'$want' → exit 2"
        assert_contains "$out" "could not reach a verdict (exit 2), so the signature was NOT verified: $want" "quotes '$want'"
    done
}

# The verdict line can carry certificate values from the downloaded bundle.
# No terminal control may reach the operator: not an ESC sequence, not a BEL,
# and not the MULTIBYTE ones a byte deny-list misses, a UTF-8 C1 CSI (U+009B,
# bytes C2 9B) or a bidi override (U+202E, bytes E2 80 AE). Every byte outside
# printable ASCII becomes '?'. Literal UTF-8 bytes, never a \xNN escape, so the
# fixture means the same thing under every printf (byte-tool-cannot-strip-multibyte).
test_release_verify_cosign_output_sanitised() {
    need_jq || return 0
    local sb out rc=0 line present ascii
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    command printf 'Error: failed to verify certificate identity: expected SAN value "x", got "\033[2J\033]0;spoofed\007evil\302\2332J\342\200\256lave"\n' >"$sb/ghfx/cosign.out"
    command printf '1\n' >"$sb/ghfx/cosign.rc"
    out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "a recognised verdict with controls still exits 1"
    assert_contains "$out" 'got "?[2J?]0;spoofed?evil??2J???lave"' "each non-printable byte is replaced with ?, the text kept"
    # Capture the line first and require it, or an absent line would let the
    # negated grep below pass on empty input.
    line="$(command printf '%s\n' "$out" | command grep '^  cosign said: ')"
    present=no ascii=yes
    [ -n "$line" ] && present=yes
    command printf '%s' "$line" | LC_ALL=C command grep '[^ -~]' >/dev/null && ascii=no
    assert_equals yes "$present" "the quoted cosign line is present"
    assert_equals yes "$ascii" "the quoted line is pure printable ASCII"
}

test_release_verify_cosign_times_out() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    command printf '5\n' >"$sb/ghfx/cosign.sleep"
    out="$(RV_COSIGN=stub RELEASE_VERIFY_COSIGN_BOUND=1 run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "cosign past its bound → exit 2"
    assert_contains "$out" "cosign verify-blob did not finish within 1s" "names the bound"
}

test_release_verify_download_fails_unverified() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    command printf 'HTTP 502: Bad Gateway\n' >"$sb/ghfx/release_download.err"
    command printf '1\n' >"$sb/ghfx/release_download.rc"
    out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "a failed asset download → exit 2"
    assert_contains "$out" "could not be downloaded for cosign verify-blob" "states why it is unverified"
    assert_contains "$out" "HTTP 502" "quotes gh's error"
    assert_true "[ ! -e '$sb/cosign_calls' ]" "cosign never runs without the assets"
}

# gh says the download succeeded, but a file is empty. cosign must never run on
# it, and the outcome is unobserved (2), not a bad signature.
test_release_verify_download_empty_unverified() {
    need_jq || return 0
    local sb out rc which
    for which in librarian-9.9.9.tar.gz librarian-9.9.9.tar.gz.sigstore.json; do
        make_bin_sandbox sb
        gh_fixture_published "$sb" 9.9.9
        command printf '%s\n' "$which" >"$sb/ghfx/release_download.empty"
        rc=0
        out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
        assert_exit 2 "$rc" "$which downloaded empty → exit 2"
        assert_contains "$out" "could not be downloaded for cosign verify-blob (rc 0" "$which: states why it is unverified"
        assert_true "[ ! -e '$sb/cosign_calls' ]" "$which: cosign never runs on an empty download"
    done
}

# The download dir is a later mktemp -d, after errf's mktemp succeeded. Its
# failure is "could not check" (2), and cosign never runs. bounded_run also
# calls mktemp -d once per gh call (run list, release view), so the stub fails
# only the THIRD -d call, which is the verifier's own.
test_release_verify_download_dir_mktemp_fails() {
    need_jq || return 0
    local sb out rc=0 real
    real="$(command -v mktemp)"
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    command mkdir -p "$sb/stubbin"
    command cat >"$sb/stubbin/mktemp" <<EOF
#!/bin/sh
if [ "\$1" = -d ]; then
    n=\$((\$(cat "$sb/mktemp_d.count" 2>/dev/null || echo 0) + 1))
    echo "\$n" >"$sb/mktemp_d.count"
    [ "\$n" -eq 3 ] && exit 1
fi
exec "$real" "\$@"
EOF
    command chmod +x "$sb/stubbin/mktemp"
    out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "mktemp -d failing → exit 2"
    assert_contains "$out" "mktemp -d failed, so the assets could not be downloaded for cosign" "names the failure"
    assert_true "grep -q 'release view v9.9.9' '$sb/gh_calls'" "it got past the first mktemp"
    assert_true "[ ! -e '$sb/cosign_calls' ]" "cosign never runs"
}

# printable() also caps the quoted line at 400 characters, so a flooded SAN in
# the certificate cannot flood the operator's terminal.
test_release_verify_cosign_output_capped() {
    need_jq || return 0
    local sb out rc=0 pad line
    pad="$(command printf '%0500d' 0)"
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    command printf 'Error: failed to verify certificate identity: got "%sTAILMARK"\n' "$pad" >"$sb/ghfx/cosign.out"
    command printf '1\n' >"$sb/ghfx/cosign.rc"
    out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "an over-long verdict still exits 1"
    assert_not_contains "$out" "TAILMARK" "the line is cut before its tail"
    line="$(command printf '%s\n' "$out" | command grep '^  cosign said: ')"
    # "  cosign said: " is 15 characters; the verdict after it is capped at 400.
    assert_true "[ ${#line} -eq $((15 + 400)) ]" "the quoted verdict is exactly 400 characters (line is ${#line})"
}
