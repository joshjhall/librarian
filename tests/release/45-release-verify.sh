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
run_verify() {
    local sb="$1" tmo="${2:-2}" stub="$1/stubbin"
    write_gh_release_stub "$stub" "$sb"
    command cat >"$stub/git" <<EOF
#!/bin/sh
[ "\$1" = rev-parse ] && echo "$RELEASE_TAG_SHA"
exit 0
EOF
    command chmod +x "$stub/git"
    (
        PATH="$stub:$PATH" GH_REPO="joshjhall/librarian"
        RELEASE_VERIFY_TIMEOUT="$tmo" RELEASE_VERIFY_INTERVAL=1
        export PATH GH_REPO RELEASE_VERIFY_TIMEOUT RELEASE_VERIFY_INTERVAL
        # shellcheck source=bin/lib/release/verify-publish.sh
        source "$REPO_ROOT/bin/lib/release/verify-publish.sh"
        verify_ci_release 9.9.9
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
    assert_contains "$out" "Release v9.9.9 published and verified" "success names the verified release"
    assert_true "grep -q 'release view v9.9.9' '$sb/gh_calls'" "the assets were actually checked, not just the run"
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
    assert_not_contains "$out" "published and verified" "never claims success"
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
    local stale='{"databaseId":7,"headSha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","status":"completed","conclusion":"success","url":"https://github.com/joshjhall/librarian/actions/runs/7"}'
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
