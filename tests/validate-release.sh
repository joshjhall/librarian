#!/usr/bin/env bash
# Coverage for the release toolchain: bin/release.sh, bin/lib/version-utils.sh,
# bin/generate-release-notes.sh, and bin/stamp-versions.mjs.
#
# These scripts are the single entry point for cutting every vX.Y.Z release —
# VERSION validation, semver resolution, manifest stamping, and release-note
# extraction. A silent regression here corrupts a release with no other gate to
# catch it, yet none of these paths were previously exercised by any test.
#
# Two test shapes:
#   1. Pure-function unit tests — source lib/version-utils.sh directly and assert
#      is_semver / bump_version inputs → outputs (Group A).
#   2. Hermetic end-to-end tests — release.sh and generate-release-notes.sh
#      derive their project root from ${BASH_SOURCE[0]} and `cd` into it, so they
#      cannot be redirected at a throwaway dir via cwd. Each test copies the
#      needed tree into a `mktemp -d` sandbox and runs the *copied* script there,
#      so the real VERSION / manifests / CHANGELOG are never mutated (Groups B/C).
#
# Pure bash + coreutils; the node-dependent group skips when node is absent (the
# same gating tests/run-all.sh applies). Uses the shared harness assertions.
#
# THIS FILE IS A THIN ENTRY POINT (issue #564). The cases live in per-group
# fragments under tests/release/, and the two shared sandbox constructors live in
# tests/lib/release-sandbox.sh. The explicit FRAGMENTS list below fixes the source
# order and is guarded, so an unwired fragment cannot silently contribute zero
# tests.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# REPO_ROOT is read by tests/lib/release-sandbox.sh and every group fragment,
# all sourced below — shellcheck analyses one file at a time and cannot see them.
# shellcheck disable=SC2034  # consumed by the sourced sandboxes/fragments, not by this file
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "Release toolchain coverage"

# --- Shared sandboxes + group fragments -------------------------------------

# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"
# shellcheck source=tests/lib/release-sandbox.sh
source "$SCRIPT_DIR/lib/release-sandbox.sh"

source_fragments "$SCRIPT_DIR/release" \
    10-version-utils.sh \
    20-release-e2e.sh \
    30-release-notes.sh \
    40-git-automation.sh \
    45-release-verify.sh \
    46-release-verify-cosign.sh \
    50-changelog.sh \
    55-pr-route.sh \
    56-pr-route-finish.sh \
    57-pr-route-merge-gate.sh \
    60-git-cliff-install.sh \
    70-stamp-versions.sh \
    80-archive-modes.sh \
    90-archive-links.sh

# --- Run all tests ----------------------------------------------------------

run_fragment_test test_is_semver_accepts_valid "is_semver accepts a valid X.Y.Z"
run_fragment_test test_is_semver_rejects_invalid "is_semver rejects non-X.Y.Z strings"
run_fragment_test test_bump_version_increments "bump_version increments major/minor/patch correctly"
run_fragment_test test_bump_version_rejects_bad_type "bump_version rejects an invalid bump type"

run_fragment_test test_release_happy_path "release.sh bumps VERSION and stamps manifests (--non-interactive --force)"
run_fragment_test test_release_missing_version_file "release.sh exits 1 when the VERSION file is missing"
run_fragment_test test_release_invalid_version_arg "release.sh exits 1 on a malformed explicit version"
run_fragment_test test_release_same_version_without_force "release.sh refuses a no-op bump without --force"
run_fragment_test test_release_no_args "release.sh exits 1 with usage when given no version"

run_fragment_test test_release_notes_missing_arg "generate-release-notes.sh exits 1 with usage on no argument"
run_fragment_test test_release_notes_extracts_section "generate-release-notes.sh extracts the matching CHANGELOG section"
run_fragment_test test_release_notes_fallback_no_section "generate-release-notes.sh falls back when the version section is absent"
run_fragment_test test_release_notes_fallback_no_changelog "generate-release-notes.sh falls back when CHANGELOG.md is absent"

run_fragment_test test_git_automation_pushed_tag_defers_to_ci "git-automation: pushed tag defers to release.yml (no local gh release)"
run_fragment_test test_git_automation_unpushed_tag_creates_unsigned "git-automation: unpushed tag creates an unsigned local release"
run_fragment_test test_git_automation_no_tag_skips_release "git-automation: no tag + no push creates no release, prints manual steps"
run_fragment_test test_git_automation_push_no_tag_skips_release "git-automation: push without tag creates no release"
run_fragment_test test_git_automation_release_disabled "git-automation: AUTO_GITHUB_RELEASE=false creates no release"
run_fragment_test test_git_automation_unpushed_tag_gh_missing_degrades "git-automation: missing gh on the fallback path degrades gracefully"
run_fragment_test test_git_automation_gh_release_failure_degrades "git-automation: a failing gh release create degrades gracefully"
run_fragment_test test_git_automation_push_failure_aborts "git-automation: a failed branch push aborts with exit 1"
run_fragment_test test_git_automation_tag_push_failure_aborts "git-automation: a failed tag push aborts with exit 1"
run_fragment_test test_git_automation_not_a_git_repo "git-automation: missing .git returns 0 with a manual-commit notice"
run_fragment_test test_git_automation_pushed_tag_unverified_exits_nonzero "git-automation: --full-auto exits 1 when release.yml was cancelled"
run_fragment_test test_git_automation_pushed_tag_gh_missing_not_verified "git-automation: --full-auto without gh exits 2, never claims success"
run_fragment_test test_git_automation_manual_path_instructs "git-automation: the manual path instructs the operator to confirm the release"
run_fragment_test test_git_automation_forwards_pre_push_epoch "git-automation: the epoch taken before the tag push reaches the verifier"

run_fragment_test test_release_verify_success "verify-publish: green run + both assets verifies (exit 0)"
run_fragment_test test_release_verify_run_failed "verify-publish: failed run exits 1 naming the run and failing job"
run_fragment_test test_release_verify_run_cancelled "verify-publish: cancelled run exits 1"
run_fragment_test test_release_verify_assets_missing_despite_green "verify-publish: green run with a missing asset exits 1"
run_fragment_test test_release_verify_release_missing_despite_green "verify-publish: green run with no Release exits 1"
run_fragment_test test_release_verify_gh_absent "verify-publish: gh absent exits 2 (unverified)"
run_fragment_test test_release_verify_timeout_still_running "verify-publish: deadline mid-run exits 2 as still running"
run_fragment_test test_release_verify_ignores_run_at_other_commit "verify-publish: selects the run at the tag's commit, not the newest"
run_fragment_test test_release_verify_no_run_at_tag_commit "verify-publish: no run at the tag's commit exits 2"
run_fragment_test test_release_verify_bad_knob "verify-publish: each non-integer RELEASE_VERIFY_* knob exits 2"
run_fragment_test test_release_verify_unresolvable_tag "verify-publish: a tag with no commit exits 2"
run_fragment_test test_release_verify_polls_until_complete "verify-publish: a run listed late and completing later verifies"
run_fragment_test test_release_verify_gh_error_then_recovers "verify-publish: a transient gh failure is retried"
run_fragment_test test_release_verify_gh_never_answers "verify-publish: gh failing to the deadline exits 2 with the last error"
run_fragment_test test_release_verify_release_view_error_unverified "verify-publish: a non-not-found release-view error exits 2"
run_fragment_test test_release_verify_ignores_stale_run_at_same_commit "verify-publish: a stale same-commit run from an earlier push is ignored"
run_fragment_test test_release_verify_waits_past_stale_run_at_same_commit "verify-publish: only a stale same-commit run exits 2, not its verdict"
run_fragment_test test_release_verify_gh_fails_after_run_found "verify-publish: gh failing after the run is found never claims still-running"
run_fragment_test test_release_verify_floor_boundary_accepts "verify-publish: a run created exactly at the creation floor is accepted"
run_fragment_test test_release_verify_floor_boundary_rejects "verify-publish: a run created one second before the floor is ignored"
run_fragment_test test_release_verify_bad_push_epoch "verify-publish: a non-numeric push epoch exits 2"
run_fragment_test test_release_verify_cannot_bound_gh "verify-publish: no sleep/mktemp/cat to bound gh exits 2"
run_fragment_test test_release_verify_mktemp_fails "verify-publish: a failing mktemp exits 2"
run_fragment_test test_release_verify_gh_call_times_out "verify-publish: a gh call past the bound reports the rewritten timeout error"
run_fragment_test test_release_verify_failed_jobs_unlistable "verify-publish: a failed run whose jobs cannot be listed still exits 1 with a fallback"
run_fragment_test test_release_verify_zero_size_asset "verify-publish: a zero-size tarball or bundle exits 1"
run_fragment_test test_release_verify_size_field_absent "verify-publish: an asset with no size exits 1"
run_fragment_test test_release_verify_cosign_verified "verify-publish: cosign accepting the bundle verifies with the README identity"
run_fragment_test test_release_verify_cosign_rejects "verify-publish: each recognised cosign rejection exits 1"
run_fragment_test test_release_verify_cosign_network_error_unverified "verify-publish: cosign offline exits 2, not a failed release"
run_fragment_test test_release_verify_cosign_unknown_error_unverified "verify-publish: an unrecognised cosign failure exits 2"
run_fragment_test test_release_verify_cosign_no_error_line_unverified "verify-publish: a cosign failure with no Error: line exits 2 quoting it"
run_fragment_test test_release_verify_cosign_output_sanitised "verify-publish: control characters in cosign output never reach the terminal"
run_fragment_test test_release_verify_cosign_output_capped "verify-publish: quoted cosign output is capped at 400 characters"
run_fragment_test test_release_verify_cosign_times_out "verify-publish: cosign past its bound exits 2"
run_fragment_test test_release_verify_download_fails_unverified "verify-publish: a failed asset download exits 2"
run_fragment_test test_release_verify_download_empty_unverified "verify-publish: a download that leaves an empty asset exits 2"
run_fragment_test test_release_verify_download_dir_mktemp_fails "verify-publish: a failing mktemp -d for the download dir exits 2"
run_fragment_test test_release_verify_require_cosign_absent "verify-publish: RELEASE_VERIFY_REQUIRE_COSIGN=1 with cosign absent exits 2"
run_fragment_test test_release_verify_require_cosign_observed_failure_wins "verify-publish: RELEASE_VERIFY_REQUIRE_COSIGN=1 keeps an observed failure at exit 1"
run_fragment_test test_release_verify_require_cosign_off_unchanged "verify-publish: RELEASE_VERIFY_REQUIRE_COSIGN unset/empty/0 keeps exit 0"
run_fragment_test test_release_verify_require_cosign_present "verify-publish: RELEASE_VERIFY_REQUIRE_COSIGN=1 with cosign verifying exits 0"
run_fragment_test test_release_verify_require_cosign_rejected "verify-publish: RELEASE_VERIFY_REQUIRE_COSIGN=1 with cosign rejecting still exits 1"
run_fragment_test test_release_verify_require_cosign_bad_value "verify-publish: a RELEASE_VERIFY_REQUIRE_COSIGN other than 0/1 exits 2"

run_fragment_test test_changelog_skip_leaves_file_untouched "changelog: --skip-changelog returns 0 and leaves CHANGELOG.md untouched"
run_fragment_test test_changelog_git_cliff_absent_returns_1_untouched "changelog: git-cliff unavailable returns 1 and leaves CHANGELOG.md untouched"
run_fragment_test test_changelog_git_cliff_runfail_returns_1 "changelog: a git-cliff run failure returns 1"
run_fragment_test test_changelog_empty_render_refuses "changelog: a headerless render is refused by the empty-render guard"
run_fragment_test test_changelog_success_trims_trailing_blanks "changelog: a valid render succeeds and trims trailing blank lines"

run_fragment_test test_release_changelog_failure_aborts_under_auto_commit "release.sh: a changelog failure aborts under --auto-commit"
run_fragment_test test_release_changelog_failure_aborts_under_auto_tag "release.sh: a changelog failure aborts under --auto-tag (second OR leg)"
run_fragment_test test_release_changelog_failure_tolerated_without_auto "release.sh: a changelog failure is tolerated without auto flags"

run_fragment_test test_pr_only_never_pushes_the_default_branch "release PR: pr-only never pushes the default branch, and tags the merge"
run_fragment_test test_direct_route_is_unchanged "release PR: without pr-only, today's direct route"
run_fragment_test test_pr_route_refusals_change_nothing "release PR: a refusal changes and pushes nothing"
run_fragment_test test_an_unreadable_policy_refuses_a_tag_or_a_pr "release PR: an unreadable policy refuses --auto-tag, and --pr, without a push"
run_fragment_test test_human_merge_then_finish "release PR: a human merge, then --finish, twice"
run_fragment_test test_forge_refuses_the_merge "release PR: the forge refuses the merge"
run_fragment_test test_red_ci_stops_the_release "release PR: red or endless CI"
run_fragment_test test_tiered_ci_gets_the_full_run "release PR: a repo that narrows its CI gets the full run"
run_fragment_test test_finish_checks_what_it_tags "release PR: --finish checks what it tags"
run_fragment_test test_commits_missing_from_the_changelog_are_named "release PR: commits merged in between are named"
run_fragment_test test_the_repos_merge_method_is_used "release PR: merged by the repo's merge.method"
run_fragment_test test_the_merge_method_is_checked_after_ci "release PR: the merge method is checked again after CI"
run_fragment_test test_another_head_is_not_this_release "release PR: a head that this run did not push is not merged"
run_fragment_test test_finish_refuses_a_wrong_tag "release PR: --finish refuses a wrong tag"
run_fragment_test test_finish_verifies_from_the_tags_date "release PR: --finish verifies from the tag's date"
run_fragment_test test_finish_asks_first "release PR: --finish asks first"
run_fragment_test test_more_than_a_release_needs_a_human "release PR: a PR with more than the release files waits for a human"
run_fragment_test test_a_changelog_edit_is_shown_to_a_human "release PR: a changelog edit is shown to a human"
run_fragment_test test_an_amended_changelog_is_shown_to_a_human "release PR: an amended release commit's changelog is shown to a human"
run_fragment_test test_an_unknown_release_commit_needs_a_human "release PR: none or several release commits need a human"
run_fragment_test test_an_unread_commit_list_stops_the_merge "release PR: a commit list or changelog that cannot be read stops the merge"
run_fragment_test test_commits_that_would_land_need_a_human "release PR: extra commits need a human, unless they are squashed"
run_fragment_test test_a_merge_queue_may_not_squash "release PR: extra commits need a human if a merge queue may not squash them"
run_fragment_test test_a_rebased_release_is_accepted "release PR: a rebased release commit is accepted"
run_fragment_test test_a_closed_pr_is_replaced "release PR: a closed PR is replaced"
run_fragment_test test_an_old_merge_is_not_the_new_release "release PR: an old merge of the same version is not the new release"
run_fragment_test test_a_new_release_on_origin_is_seen "release PR: a new release branch that is only on origin is seen"
run_fragment_test test_a_fast_forward_is_a_merge "release PR: a fast-forward is a merge"
run_fragment_test test_finish_again_after_a_later_release "release PR: --finish again after a later release"
run_fragment_test test_a_late_commit_keeps_its_branch "release PR: a commit pushed after the merge keeps its branch"
run_fragment_test test_the_changelog_trailer_is_not_an_option "release PR: the changelog trailer is not a git option"
run_fragment_test test_a_release_that_cannot_be_rebuilt_is_not_merged "release PR: a release that cannot be rebuilt is not merged"
run_fragment_test test_a_pr_release_needs_gh "release PR: gh is needed before anything changes"
run_fragment_test test_a_pr_that_is_not_listed_yet "release PR: a new PR that is not listed yet stops the run"
run_fragment_test test_an_unreachable_origin_stops_a_release "release PR: an unreachable origin stops a release"
run_fragment_test test_two_merge_bases_need_a_human "release PR: two merge bases need a human"
run_fragment_test test_unknown_tiering_stops_the_release "release PR: a tiering that cannot be read stops the release"
run_fragment_test test_a_refused_tag_can_be_pushed_later "release PR: a refused tag can be pushed later"
run_fragment_test test_a_refused_branch_can_be_pushed_later "release PR: a refused branch can be pushed later"
run_fragment_test test_an_open_pr_comes_first "release PR: an open PR comes before a merged one"
run_fragment_test test_an_unread_pr_list_is_not_no_pr "release PR: an unread PR list is not 'no PR'"
run_fragment_test test_a_failed_commit_says_how_to_go_on "release PR: a failed commit says how to go on"
run_fragment_test test_the_policy_is_read_after_ci "release PR: the merge policy is read after CI"
run_fragment_test test_an_untracked_file_is_not_clean "release PR: a hidden untracked file is not a clean tree"
run_fragment_test test_prepare_prints_the_routes_steps "release PR: a prepare-only run prints its route's steps"

run_fragment_test test_ensure_git_cliff_short_circuits_when_present "git-cliff: ensure_git_cliff short-circuits when git-cliff is already on PATH"
run_fragment_test test_verify_sha512_download_failure_refuses "git-cliff: verify refuses when the .sha512 cannot be downloaded"
run_fragment_test test_verify_sha512_tampered_payload_refuses "git-cliff: verify refuses a tampered payload (digest mismatch)"
run_fragment_test test_verify_sha512_matching_payload_succeeds "git-cliff: verify succeeds when the digest matches the payload"
run_fragment_test test_verify_sha512_no_digest_tool_fails_closed "git-cliff: verify fails closed when no SHA-512 tool is available"

run_fragment_test test_ensure_git_cliff_cargo_success "git-cliff: ensure_git_cliff returns 0 when cargo installs successfully"
run_fragment_test test_ensure_git_cliff_cargo_failure_propagates "git-cliff: ensure_git_cliff propagates a cargo install failure"
run_fragment_test test_ensure_git_cliff_unsupported_arch "git-cliff: ensure_git_cliff returns 1 on an unsupported architecture"
run_fragment_test test_ensure_git_cliff_unsupported_os "git-cliff: ensure_git_cliff returns 1 on an unsupported OS"
run_fragment_test test_ensure_git_cliff_download_failure "git-cliff: ensure_git_cliff returns 1 when the tarball download fails"
run_fragment_test test_ensure_git_cliff_checksum_failure "git-cliff: ensure_git_cliff refuses to install on a checksum mismatch"
run_fragment_test test_ensure_git_cliff_tar_failure "git-cliff: ensure_git_cliff returns 1 when tar extraction fails"
run_fragment_test test_ensure_git_cliff_happy_path "git-cliff: ensure_git_cliff installs end-to-end via the binary pipeline"
run_fragment_test test_ensure_git_cliff_arm64_darwin_mapping "git-cliff: ensure_git_cliff maps arm64/darwin to the aarch64-apple-darwin asset"

run_fragment_test test_stamp_happy_path "stamp-versions.mjs stamps plugin.json + marketplace.json on a valid version"
run_fragment_test test_stamp_no_arg "stamp-versions.mjs exits 1 with no version argument"
run_fragment_test test_stamp_bad_semver "stamp-versions.mjs exits 1 on a malformed version argument"
run_fragment_test test_stamp_empty_plugins "stamp-versions.mjs exits 1 when marketplace.json has an empty plugins[]"
run_fragment_test test_stamp_missing_version_field "stamp-versions.mjs exits non-zero on a version-less plugin.json"

run_fragment_test test_archive_modes_flags_group_writable "check-archive-modes.sh rejects a 0002-masked archive, names offenders, skips symlinks"
run_fragment_test test_archive_modes_accepts_pinned_mask "check-archive-modes.sh passes a 0022-masked archive and scans every entry"
run_fragment_test test_archive_modes_world_writable_only "check-archive-modes.sh rejects other-write even with group-write clear"
run_fragment_test test_archive_modes_fails_loud_on_bad_input "check-archive-modes.sh exits 2 on missing/unlistable/empty/absent input"
run_fragment_test test_release_yml_pins_archive_mask "release.yml + README pin tar.umask=0022 and release.yml runs the guard"

run_fragment_test test_archive_links_rejects_absolute "check-archive-links.sh rejects an absolute symlink and names it"
run_fragment_test test_archive_links_rejects_escaping_relative "check-archive-links.sh rejects ..-escaping links, keeps in-tree ones"
run_fragment_test test_archive_links_rejects_transient_escape "check-archive-links.sh rejects a target that leaves the tree before re-entering"
run_fragment_test test_archive_links_rejects_escape_without_prefix "check-archive-links.sh rejects a root-level ..-link in an unprefixed archive"
run_fragment_test test_archive_links_rejects_link_chain "check-archive-links.sh rejects a target routed through another symlink"
run_fragment_test test_archive_links_rejects_benign_route_through_link "check-archive-links.sh refuses an in-tree target routed through a link (conservative)"
run_fragment_test test_archive_links_fails_loud_when_find_fails "check-archive-links.sh exits 2 when the scan itself fails"
run_fragment_test test_archive_links_never_writes_through_the_archive "check-archive-links.sh never writes through a symlink planted in the archive"
run_fragment_test test_archive_links_newline_in_name "check-archive-links.sh reads a newline-bearing link name whole (NUL-delimited)"
run_fragment_test test_archive_links_accepts_in_tree "check-archive-links.sh passes relative in-tree links and scans every one"
run_fragment_test test_archive_links_fails_loud_on_bad_input "check-archive-links.sh exits 2 on missing/unlistable/empty/absent input"
run_fragment_test test_archive_links_fails_loud_when_extract_fails "check-archive-links.sh exits 2 when a listable archive cannot be extracted"
run_fragment_test test_archive_links_repo_head_is_clean "the repo's own HEAD archive passes check-archive-links.sh"
run_fragment_test test_gitignore_matches_codegraph_symlink ".gitignore ignores .codegraph as a symlink (#1105)"
run_fragment_test test_release_yml_runs_link_guard "release.yml runs the link guard after archiving and before signing"

generate_report
