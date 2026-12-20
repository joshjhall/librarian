# shellcheck shell=bash
# Group D — git-automation.sh — release toolchain tests (issue #564 split).
#
# Covers the GitHub-release branch, including the deliberate skip that stops an unsigned release racing CI.
#
# Sourced by tests/validate-release.sh, which defines REPO_ROOT and sources
# tests/lib/release-sandbox.sh for the shared sandbox constructors BEFORE this
# file. This fragment only DEFINES test functions; the entry point dispatches
# them from its explicit ordered run_test list.

# --- Group D: git-automation.sh GitHub-release branch -----------------------
#
# perform_git_automation delegates the GitHub release to CI when the tag is
# pushed (release.yml signs + publishes), and only falls back to a local
# unsigned `gh release create` when a tag exists but was NOT pushed. These
# tests source the function directly and put stub `git`/`gh` on PATH so no real
# git or network calls happen; a stub `gh` records whether it was invoked.

# run_git_automation <sandbox> <AUTO_COMMIT> <AUTO_TAG> <AUTO_PUSH> <AUTO_GITHUB_RELEASE> [gh_mode] [git_push_rc]
# Sources git-automation.sh in a subshell with stubbed git/gh on PATH and runs
# perform_git_automation 9.9.9. Echoes combined stdout+stderr and preserves the
# function's exit code. The stub `gh` touches "$sandbox/gh_called" when invoked.
#   gh_mode:      "ok" (default) stub exits 0; "fail" stub exits 1 (release-create
#                 failure path); "missing" omits the gh stub AND shadows the real
#                 gh with a non-executable placeholder so `command -v gh` fails.
#   git_push_rc:  exit code the git stub returns for a BRANCH `push` subcommand
#                 (`git push origin <branch>`, default 0). Non-zero exercises the
#                 branch-push-failure `exit 1` path.
#   tag_push_rc:  exit code the git stub returns for a TAG `push` subcommand
#                 (`git push origin v<tag>`, default = git_push_rc). Set it to 1
#                 with git_push_rc=0 to exercise the tag-push-failure `exit 1`
#                 path without tripping the branch-push guard first.
# The stub dir is always kept on a full PATH (prepended), so the git/gh stubs
# shadow the real binaries while coreutils + generate-release-notes.sh still
# resolve — the git stub therefore genuinely runs in every mode.
run_git_automation() {
    local sb="$1" ac="$2" at="$3" ap="$4" agr="$5" gh_mode="${6:-ok}" push_rc="${7:-0}"
    local tag_push_rc="${8:-$push_rc}"
    local stub="$sb/stubbin"
    command mkdir -p "$stub"
    # git stub: a `push` subcommand returns a per-ref code so the branch push
    # (`push origin <branch>`) and the tag push (`push origin v<tag>`) can fail
    # independently — the pushed ref is $3, and a tag ref is the only one that
    # starts with `v`. Every other subcommand (commit/tag/rev-parse/...) succeeds.
    # Absolute /bin/sh shebang so it runs regardless of PATH contents.
    command cat >"$stub/git" <<EOF
#!/bin/sh
case "\$1" in
    push)
        case "\$3" in
            v*)
                [ -f "$sb/on_tag_push" ] && sh "$sb/on_tag_push"
                exit $tag_push_rc ;;
            *) exit $push_rc ;;
        esac ;;
    rev-parse)
        case "\$2" in
            v*) echo "$RELEASE_TAG_SHA" ;;
        esac ;;
esac
exit 0
EOF
    command chmod +x "$stub/git"
    # mktemp stub: delegates to the real mktemp but also records the created path
    # to "$sb/notes_tempfile_path" so a test can assert the unsigned-fallback
    # subshell's EXIT trap actually removed the release-notes temp file.
    # git-automation.sh creates it via `command mktemp`, which honors PATH — and
    # this stub named `mktemp` is on that PATH, so the stub must delegate to the
    # REAL mktemp by its resolved absolute path (captured before the stub shadows
    # PATH); a `command mktemp` inside the stub would recurse into the stub.
    local real_mktemp
    real_mktemp="$(command -v mktemp)"
    command cat >"$stub/mktemp" <<EOF
#!/bin/sh
f="\$("$real_mktemp" "\$@")" || exit 1
printf '%s\n' "\$f" >"$sb/notes_tempfile_path"
printf '%s\n' "\$f"
EOF
    command chmod +x "$stub/mktemp"
    command rm -f "$sb/gh_called"
    if [ "$gh_mode" = "ok" ] || [ "$gh_mode" = "fail" ]; then
        # The shared stub (tests/lib/release-sandbox.sh) answers the --full-auto
        # verification calls from fixtures. Default fixtures: a published,
        # verified release. A test may overwrite them before calling this.
        write_gh_release_stub "$stub" "$sb"
        [ -e "$sb/ghfx/run_list.json" ] || gh_fixture_published "$sb" 9.9.9
        [ "$gh_mode" = "fail" ] && command printf '1\n' >"$sb/ghfx/release_create.rc"
    fi
    # A .git marker so the function's early "not a git repository" guard passes.
    command mkdir -p "$sb/.git"
    (
        # ok/fail: stub prepended to a full PATH so the git/gh stubs shadow the
        # real binaries while coreutils + generate-release-notes.sh (used by the
        # unsigned fallback) still resolve.
        # missing: PATH = stub only, so there is NO gh anywhere and
        # `command -v gh` fails. The git stub's absolute /bin/sh shebang means it
        # still runs, and the gh-missing branch exits before any coreutils call.
        if [ "$gh_mode" = "missing" ]; then
            PATH="$stub"
        else
            PATH="$stub:$PATH"
        fi
        BIN_DIR="$sb/bin"
        GH_REPO="joshjhall/librarian"
        AUTO_COMMIT="$ac" AUTO_TAG="$at" AUTO_PUSH="$ap" AUTO_GITHUB_RELEASE="$agr"
        RELEASE_VERIFY_TIMEOUT=2 RELEASE_VERIFY_INTERVAL=1
        # A real cosign may be on the host PATH; never run it against stub data.
        RELEASE_VERIFY_COSIGN="cosign-absent-in-tests"
        export PATH BIN_DIR GH_REPO AUTO_COMMIT AUTO_TAG AUTO_PUSH AUTO_GITHUB_RELEASE
        export RELEASE_VERIFY_TIMEOUT RELEASE_VERIFY_INTERVAL RELEASE_VERIFY_COSIGN
        cd "$sb" || exit 1
        # shellcheck source=bin/lib/release/git-automation.sh
        source "$REPO_ROOT/bin/lib/release/git-automation.sh"
        perform_git_automation "9.9.9"
    ) 2>&1
}

test_git_automation_pushed_tag_defers_to_ci() {
    local sb out rc=0
    command -v jq >/dev/null 2>&1 || {
        skip_test "jq not installed (the gh stub applies the real --jq filters)"
        return 0
    }
    make_bin_sandbox sb
    out="$(run_git_automation "$sb" true true true true)" || rc=$?
    assert_contains "$out" "Waiting for release.yml to publish v9.9.9" \
        "pushed tag defers to CI as the canonical signed publisher"
    assert_true "[ ! -e '$sb/gh_called' ]" "gh release create is NOT invoked when the tag was pushed"
    # #1065: the defer path now OBSERVES the publish rather than predicting it.
    assert_not_contains "$out" "release.yml will publish" "the old predictive sentence is gone"
    assert_contains "$out" "Release v9.9.9 published:" "a verified publish is reported as verified"
    assert_exit 0 "$rc" "a verified publish exits 0"
}

test_git_automation_pushed_tag_unverified_exits_nonzero() {
    local sb out rc=0
    command -v jq >/dev/null 2>&1 || {
        skip_test "jq not installed (the gh stub applies the real --jq filters)"
        return 0
    }
    make_bin_sandbox sb
    # The v0.15.0 shape end to end: validate cancelled, publish skipped, no
    # Release. --full-auto must NOT exit 0 here (#1065 AC1/AC2).
    command mkdir -p "$sb/ghfx"
    gh_fixture_run "$sb" completed cancelled
    out="$(run_git_automation "$sb" true true true true)" || rc=$?
    assert_exit 1 "$rc" "a cancelled release.yml run fails --full-auto with exit 1"
    assert_contains "$out" "the GitHub Release does NOT" "the failure states the release does not exist"
}

test_git_automation_pushed_tag_gh_missing_not_verified() {
    local sb out rc=0
    make_bin_sandbox sb
    # gh absent on the defer path: the outcome cannot be observed, so the run must
    # say so and exit 2. It must never fall through to an optimistic line (AC4).
    out="$(run_git_automation "$sb" true true true true missing)" || rc=$?
    assert_exit 2 "$rc" "gh absent on the defer path exits 2 (unverified)"
    assert_contains "$out" "release is NOT verified" "gh absent says the release is not verified"
    assert_not_contains "$out" "Release v9.9.9 published:" "gh absent never claims success"
}

test_git_automation_unpushed_tag_creates_unsigned() {
    local sb out
    make_bin_sandbox sb
    out="$(run_git_automation "$sb" true true false true)"
    assert_contains "$out" "UNSIGNED release" \
        "unpushed tag warns that the local release is unsigned"
    assert_true "[ -e '$sb/gh_called' ]" "gh release create IS invoked on the unpushed-tag fallback"
}

test_git_automation_no_tag_skips_release() {
    local sb out
    make_bin_sandbox sb
    # AUTO_TAG=false + AUTO_PUSH=false: no tag exists, so neither the CI-defer
    # nor the local fallback should create a release, and the manual-steps hint
    # should be emitted instead.
    out="$(run_git_automation "$sb" true false false true)"
    assert_true "[ ! -e '$sb/gh_called' ]" "no tag → gh release create is NOT invoked"
    assert_not_contains "$out" "Waiting for release.yml" "no tag → does not wait on CI"
    assert_contains "$out" "To complete the release" "manual-steps header emitted when not fully automated"
    assert_contains "$out" "git tag -a v9.9.9" "manual-steps lists the tag command"
}

test_git_automation_push_no_tag_skips_release() {
    local sb out
    make_bin_sandbox sb
    # AUTO_PUSH=true but AUTO_TAG=false: branch is pushed, but no tag exists, so
    # no release of any kind is created (distinct code path from no-push/no-tag).
    out="$(run_git_automation "$sb" true false true true)"
    assert_true "[ ! -e '$sb/gh_called' ]" "push without tag → gh release create is NOT invoked"
    assert_not_contains "$out" "Waiting for release.yml" "push without tag → no CI-defer message"
    assert_not_contains "$out" "UNSIGNED release" "push without tag → no unsigned-fallback message"
}

test_git_automation_release_disabled() {
    local sb out
    make_bin_sandbox sb
    out="$(run_git_automation "$sb" true true true false)"
    assert_true "[ ! -e '$sb/gh_called' ]" "AUTO_GITHUB_RELEASE=false → gh is NOT invoked"
    assert_not_contains "$out" "Waiting for release.yml" "AUTO_GITHUB_RELEASE=false → no CI-defer message"
}

test_git_automation_unpushed_tag_gh_missing_degrades() {
    local sb out
    make_bin_sandbox sb
    # gh unavailable on the fallback path: warn and continue (exit 0), do not crash.
    out="$(run_git_automation "$sb" true true false true missing)"
    assert_contains "$out" "gh CLI not found" "missing gh on the fallback path warns gracefully"
    assert_true "[ ! -e '$sb/gh_called' ]" "missing gh → no gh invocation recorded"
}

test_git_automation_gh_release_failure_degrades() {
    local sb out
    make_bin_sandbox sb
    # gh present but exits non-zero: warn + print the manual-create URL, no crash.
    out="$(run_git_automation "$sb" true true false true fail)"
    assert_contains "$out" "failed to create GitHub release" "gh failure warns gracefully"
    assert_contains "$out" "releases/new?tag=v9.9.9" "gh failure prints the manual-create URL"
    # The unsigned-fallback subshell's `trap ... EXIT` must remove the release-
    # notes temp file even when gh fails. The mktemp stub recorded the path; if
    # the trap (or the subshell) regressed, the file would still be present here.
    local notes_file
    notes_file="$(command cat "$sb/notes_tempfile_path" 2>/dev/null)"
    assert_true "[ -n '$notes_file' ]" "the fallback path created a release-notes temp file"
    assert_true "[ ! -e '$notes_file' ]" "the subshell EXIT trap removed the release-notes temp file"
}

test_git_automation_tag_push_failure_aborts() {
    local sb out rc=0
    make_bin_sandbox sb
    # Branch push succeeds (push_rc=0) but the TAG push fails (tag_push_rc=1):
    # the function must reach the tag-push guard and abort with exit 1, rather
    # than proceeding to a release. Distinct code path from the branch-push
    # failure above, which trips first when both share one push_rc.
    out="$(run_git_automation "$sb" true true true true ok 0 1)" || rc=$?
    assert_exit 1 "$rc" "a failed tag push aborts perform_git_automation with exit 1"
    assert_contains "$out" "Failed to push tag" "tag-push failure is reported"
    assert_true "[ ! -e '$sb/gh_called' ]" "tag-push failure → no release is created"
}

test_git_automation_push_failure_aborts() {
    local sb out rc=0
    make_bin_sandbox sb
    # git push exits non-zero: the function must abort with exit 1 and report it,
    # rather than silently proceeding to tag/release.
    out="$(run_git_automation "$sb" true true true true ok 1)" || rc=$?
    assert_exit 1 "$rc" "a failed git push aborts perform_git_automation with exit 1"
    assert_contains "$out" "Failed to push branch" "push failure is reported"
    assert_true "[ ! -e '$sb/gh_called' ]" "push failure → no release is created"
}

test_git_automation_not_a_git_repo() {
    local sb out rc=0
    make_bin_sandbox sb
    # No .git marker: the early guard returns 0 without touching git/gh.
    command rm -rf "$sb/.git"
    out="$(
        cd "$sb" || exit 1
        BIN_DIR="$sb/bin" GH_REPO="joshjhall/librarian" \
            AUTO_COMMIT=true AUTO_TAG=true AUTO_PUSH=true AUTO_GITHUB_RELEASE=true \
            bash -c 'source "'"$REPO_ROOT"'/bin/lib/release/git-automation.sh"; perform_git_automation 9.9.9'
    )" || rc=$?
    assert_exit 0 "$rc" "missing .git returns 0 (manual commit required)"
    assert_contains "$out" "Not a git repository" "missing .git prints the guard message"
}

test_git_automation_manual_path_instructs() {
    local sb out
    make_bin_sandbox sb
    # AC5: without --full-auto the operator watches, so the closing text is an
    # instruction to confirm, not a claim that publishing happens.
    out="$(run_git_automation "$sb" false false false true)"
    assert_contains "$out" "The release does NOT exist" "the manual path says the release does not exist yet"
    assert_contains "$out" "gh release view v9.9.9" "the manual path gives the confirm command"
}

test_git_automation_forwards_pre_push_epoch() {
    command -v jq >/dev/null 2>&1 || {
        skip_test "jq not installed (the gh stub applies the real --jq filters)"
        return 0
    }
    local sb out rc=0
    make_bin_sandbox sb
    # The integration seam for the creation floor. The stubbed tag push stamps
    # the run's createdAt with the push's own second, then takes 3s. With
    # RELEASE_VERIFY_SKEW=0, the run clears the floor only if git-automation
    # took the epoch BEFORE the push and passed it on. If the epoch were dropped
    # (the verifier falls back to "now") or taken after the push, the floor would
    # pass createdAt and the run would be ignored (exit 2).
    command mkdir -p "$sb/ghfx"
    gh_fixture_published "$sb" 9.9.9
    command cat >"$sb/on_tag_push" <<EOF
now="\$(date -u +%Y-%m-%dT%H:%M:%SZ)"
sed "s/2099-01-01T00:00:00Z/\$now/" "$sb/ghfx/run_list.json" >"$sb/ghfx/run_list.tmp"
mv "$sb/ghfx/run_list.tmp" "$sb/ghfx/run_list.json"
sleep 3
EOF
    out="$(RELEASE_VERIFY_SKEW=0 run_git_automation "$sb" true true true true)" || rc=$?
    assert_true "! grep -q 2099 '$sb/ghfx/run_list.json'" "the tag-push hook stamped the run's createdAt"
    assert_exit 0 "$rc" "a run created at the push clears the floor the caller handed over"
    assert_contains "$out" "Release v9.9.9 published:" "verifies against the pre-push epoch"
}
