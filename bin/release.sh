#!/usr/bin/env bash
# Release management for the librarian plugin marketplace.
#
# Cuts a repo-level semver release: bumps the VERSION file, stamps every plugin
# manifest in lockstep, regenerates CHANGELOG.md from conventional commits, and
# (optionally) commits, tags `vX.Y.Z`, pushes, and publishes a GitHub Release.
#
# The repo-level `vX.Y.Z` tag is the unit containers' LIBRARIAN_REF pins to —
# it pins the whole marketplace at once. Per-plugin semver in each plugin.json
# can advance independently between releases; a release re-aligns them all to
# the repo version.
#
# NEVER edit the VERSION file by hand — always go through this script (or the
# `just release-*` recipes) so the manifests and changelog stay consistent.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

# Release automation flags (consumed by the sourced git-automation.sh).
export AUTO_COMMIT=false
export AUTO_TAG=false
export AUTO_PUSH=false
export AUTO_GITHUB_RELEASE=false

# GitHub repo slug used for release URLs / notes.
export GH_REPO="${GH_REPO:-joshjhall/librarian}"

BIN_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(command dirname "$BIN_DIR")"
export BIN_DIR

# shellcheck source=lib/version-utils.sh
. "${BIN_DIR}/lib/version-utils.sh"
# shellcheck source=lib/release/git-cliff.sh
. "${BIN_DIR}/lib/release/git-cliff.sh"
# shellcheck source=lib/release/changelog.sh
. "${BIN_DIR}/lib/release/changelog.sh"
# shellcheck source=lib/release/git-automation.sh
. "${BIN_DIR}/lib/release/git-automation.sh"
# shellcheck source=lib/release/pr-route.sh
. "${BIN_DIR}/lib/release/pr-route.sh"

cd "$PROJECT_ROOT"

usage() {
    command cat <<EOF
Usage: $0 [OPTIONS] <major|minor|patch|X.Y.Z>

Options:
  --force                 Re-stamp even if the version is unchanged
  --skip-changelog        Skip CHANGELOG.md regeneration
  --non-interactive       Skip the confirmation prompt (CI/CD)
  --auto-commit           Commit the release changes
  --auto-tag              Create the annotated vX.Y.Z tag
  --auto-push             Push the branch (then the tag, if --auto-tag)
  --auto-github-release   Publish a GitHub Release
  --full-auto             All of the above, non-interactive
  --pr                    Release through a PR: release branch, CI, merge, then tag
                          the merge commit. Always so where librarian.toml sets
                          commit.default_branch = "pr-only". Needs --full-auto, or
                          --auto-commit --auto-push
  --finish                Continue the release PR of X.Y.Z: open or merge it if that
                          is left to do, then tag, push the tag and verify the
                          release. Safe to repeat

Examples:
  $0 patch                     # 0.1.0 -> 0.1.1
  $0 minor                     # 0.1.0 -> 0.2.0
  $0 1.2.3                     # set an explicit version
  $0 --non-interactive patch   # no prompt (CI)
  $0 --full-auto --pr patch    # through a PR
  $0 --finish 1.2.3            # after a human merged that PR

Exit codes: 0 done; 1 failed; 2 the outcome of the publish is unknown;
3 the release PR waits for a human to merge it (then use --finish)

Current version: $(command cat VERSION 2>/dev/null || command echo "<no VERSION file>")
EOF
    exit 1
}

if [ ! -f VERSION ]; then
    command echo "Error: VERSION file not found" >&2
    exit 1
fi

CURRENT_VERSION="$(command cat VERSION)"
if ! is_semver "$CURRENT_VERSION"; then
    command echo "Error: VERSION file holds an invalid version: '$CURRENT_VERSION'" >&2
    exit 1
fi

FORCE_UPDATE=false
SKIP_CHANGELOG=false
NON_INTERACTIVE=false
WANT_PR=false
FINISH=false
VERSION_ARG=""

[ $# -eq 0 ] && usage

while [ $# -gt 0 ]; do
    case "$1" in
        --force) FORCE_UPDATE=true ;;
        --skip-changelog) SKIP_CHANGELOG=true ;;
        --non-interactive) NON_INTERACTIVE=true ;;
        --auto-commit) AUTO_COMMIT=true ;;
        --auto-tag) AUTO_TAG=true ;;
        --auto-push) AUTO_PUSH=true ;;
        --auto-github-release) AUTO_GITHUB_RELEASE=true ;;
        --full-auto)
            AUTO_COMMIT=true
            AUTO_TAG=true
            AUTO_PUSH=true
            AUTO_GITHUB_RELEASE=true
            NON_INTERACTIVE=true
            ;;
        --pr) WANT_PR=true ;;
        --finish) FINISH=true ;;
        -h | --help) usage ;;
        -*)
            command echo "Error: unknown option '$1'" >&2
            usage
            ;;
        *)
            if [ -z "$VERSION_ARG" ]; then
                VERSION_ARG="$1"
            else
                command echo "Error: multiple version arguments: '$VERSION_ARG' and '$1'" >&2
                usage
            fi
            ;;
    esac
    shift
done

[ -z "$VERSION_ARG" ] && usage

# Resolve the target version.
if command grep -qE '^(major|minor|patch)$' <<<"$VERSION_ARG"; then
    NEW_VERSION="$(bump_version "$CURRENT_VERSION" "$VERSION_ARG")"
else
    NEW_VERSION="$VERSION_ARG"
    if ! is_semver "$NEW_VERSION"; then
        command echo "Error: invalid version format '$NEW_VERSION' (expected X.Y.Z)" >&2
        exit 1
    fi
fi

if [ "$FINISH" = "true" ]; then
    if [ "$NEW_VERSION" != "$VERSION_ARG" ]; then
        command echo "Error: --finish needs the version of the release PR, X.Y.Z, not '$VERSION_ARG'" >&2
        exit 1
    fi
    if [ "$NON_INTERACTIVE" = "false" ]; then
        read -r -p "Merge the release PR of v$NEW_VERSION if it is open, then tag and publish? (y/n) " -n 1 reply
        command echo ""
        case "$reply" in
            [Yy]) ;;
            *)
                command echo "Cancelled. For automation: $0 --non-interactive --finish $NEW_VERSION" >&2
                exit 1
                ;;
        esac
    fi
    AUTO_TAG=true
    AUTO_GITHUB_RELEASE=true
    pr_route_finish "$NEW_VERSION"
    exit 0
fi

command echo "Current version: $CURRENT_VERSION"
command echo "New version:     $NEW_VERSION"

if [ "$CURRENT_VERSION" = "$NEW_VERSION" ] && [ "$FORCE_UPDATE" = "false" ]; then
    command echo "Version is already $NEW_VERSION. Use --force to re-stamp anyway." >&2
    exit 1
fi

# How the release may reach the default branch (#1386), before any file changes.
resolve_release_route "$WANT_PR"
if [ "$RELEASE_ROUTE" = "pr" ]; then
    command echo "Route:           a PR to $RELEASE_BASE_BRANCH"
    [ "$AUTO_PUSH" = "false" ] || pr_route_preflight "$NEW_VERSION"
fi

if [ "$NON_INTERACTIVE" = "false" ]; then
    command echo ""
    read -r -p "Continue with release v$NEW_VERSION? (y/n) " -n 1 reply
    command echo ""
    if ! command grep -qE '^[Yy]$' <<<"$reply"; then
        command echo "Release cancelled. For automation: $0 --non-interactive $VERSION_ARG" >&2
        exit 1
    fi
fi

# 1. Bump the VERSION file.
command echo "$NEW_VERSION" >VERSION
command echo "✓ Updated VERSION"

# 2. Stamp every plugin manifest in lockstep (keeps validate-manifests green).
node "${BIN_DIR}/stamp-versions.mjs" "$NEW_VERSION"
node "${PROJECT_ROOT}/tests/validate-manifests.mjs"

# 3. Regenerate the changelog.
#
# Capture the exit code rather than swallowing it with `|| true`. A non-zero
# return means CHANGELOG.md is in a bad state (git-cliff unavailable, a partial
# write, or a headerless/wiped render — see generate_changelog's contract). When
# the release would otherwise be automated (any of --auto-commit/--auto-tag/
# --auto-push, i.e. --full-auto), a broken changelog must HARD-ABORT here: the
# pushed tag triggers release.yml to cosign-sign and publish a release built
# from whatever CHANGELOG.md holds, with no human to notice the stderr warning
# in a --non-interactive CI run (issue #233). A purely interactive prepare (no
# auto flags) stays tolerant — warn and let the human inspect the file before
# committing by hand.
command echo ""
changelog_rc=0
generate_changelog "$NEW_VERSION" || changelog_rc=$?
if [ "$changelog_rc" -ne 0 ] && [ "$SKIP_CHANGELOG" = "false" ] &&
    { [ "$AUTO_COMMIT" = "true" ] || [ "$AUTO_TAG" = "true" ] || [ "$AUTO_PUSH" = "true" ]; }; then
    command echo "Error: CHANGELOG generation failed — refusing to commit/tag/push a release with a broken changelog." >&2
    command echo "  Fix the changelog (or re-run with --skip-changelog to bypass) before automating the release." >&2
    exit 1
fi

# If changelog generation failed on a non-automated prepare (tolerated above),
# warn explicitly and DON'T claim CHANGELOG.md was updated in the summary — the
# file may be stale, partially wiped, or headerless (see generate_changelog's
# contract), so the operator must inspect it before committing by hand.
if [ "$changelog_rc" -ne 0 ] && [ "$SKIP_CHANGELOG" = "false" ]; then
    command echo "Warning: CHANGELOG generation FAILED — inspect CHANGELOG.md before committing." >&2
fi

command echo ""
command echo "✓ Release $NEW_VERSION prepared."
command echo "Updated: VERSION, marketplace.json, plugins/*/plugin.json$([ "$SKIP_CHANGELOG" = "false" ] && [ "$changelog_rc" -eq 0 ] && command echo ", CHANGELOG.md")"
command echo ""

# 4. Optional git automation (commit / tag / push / GitHub release).
if [ "$RELEASE_ROUTE" = "direct" ]; then
    perform_git_automation "$NEW_VERSION"
elif [ "$AUTO_PUSH" = "true" ]; then
    pr_route_release "$NEW_VERSION"
else
    pr_route_steps "$NEW_VERSION"
fi
