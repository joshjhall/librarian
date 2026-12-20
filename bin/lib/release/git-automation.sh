#!/usr/bin/env bash
# Git automation for bin/release.sh — commit, tag, push, GitHub release.
#
# Expected variables from the parent script:
#   AUTO_COMMIT, AUTO_TAG, AUTO_PUSH, AUTO_GITHUB_RELEASE, NON_INTERACTIVE
#   GH_REPO  (e.g. joshjhall/librarian)
#
# Usage:
#   . "${BIN_DIR}/lib/release/git-automation.sh"
#   perform_git_automation "$NEW_VERSION"

# Resolved in pure bash (no dirname/pwd): a caller may run under a stripped PATH,
# and a failed source here would abort the release before it starts.
_ga_dir="${BASH_SOURCE[0]}"
case "$_ga_dir" in
    */*) _ga_dir="${_ga_dir%/*}" ;;
    *) _ga_dir=. ;; # sourced by a slash-less name: `%/*` would return it unchanged
esac
# shellcheck source=bin/lib/release/verify-publish.sh
. "$_ga_dir/verify-publish.sh"
unset _ga_dir

perform_git_automation() {
    local new_version="$1" tag_pushed_epoch=""

    if [ ! -e .git ]; then
        command echo "Not a git repository - manual commit required"
        return 0
    fi

    if ! git diff --quiet || ! git diff --cached --quiet; then
        command echo "Note: you have uncommitted changes"
    fi

    # Auto-commit the release changes.
    if [ "$AUTO_COMMIT" = "true" ]; then
        command echo "Committing release changes..."
        git add -A
        git commit -m "chore(release): release version $new_version"
        command echo "✓ Changes committed"
    fi

    # Push the branch BEFORE tagging so a failing pre-push hook can't leave a
    # tag pointing at a commit that never validated.
    if [ "$AUTO_PUSH" = "true" ]; then
        local current_branch
        current_branch="$(git rev-parse --abbrev-ref HEAD)"

        command echo "Pushing branch $current_branch..."
        if ! git push origin "$current_branch"; then
            command echo "✗ Failed to push branch — fix the issues and retry" >&2
            exit 1
        fi
        command echo "✓ Pushed branch: $current_branch"

        if [ "$AUTO_TAG" = "true" ]; then
            command echo "Creating annotated tag v$new_version..."
            git tag -a "v$new_version" -m "Release version $new_version"
            # Taken BEFORE the push: the release.yml run it starts is created
            # after this, so verify_ci_release can ignore runs from earlier pushes.
            tag_pushed_epoch="$(command date +%s 2>/dev/null)"
            if ! git push origin "v$new_version"; then
                command echo "✗ Failed to push tag" >&2
                exit 1
            fi
            command echo "✓ Pushed tag: v$new_version"
        fi
    elif [ "$AUTO_TAG" = "true" ]; then
        # Not pushing — create the tag locally only.
        command echo "Creating annotated tag v$new_version (local only)..."
        git tag -a "v$new_version" -m "Release version $new_version"
        command echo "✓ Tag created"
    fi

    # Create the GitHub release.
    #
    # When the tag was pushed to origin (AUTO_PUSH + AUTO_TAG), the
    # tag-triggered release.yml workflow is the CANONICAL publisher: it
    # re-validates the tree, then cosign-keyless-signs a git-archive tarball and
    # attaches the .tar.gz/.sig/.pem assets (see .github/workflows/release.yml
    # and README ## Verifying a release). A local `gh release create` here can't
    # do keyless signing (no GitHub OIDC token off-CI) and would race CI to
    # publish an UNSIGNED release, so skip it and let CI own the signed release.
    #
    # Deferring to CI is not the same as CI succeeding (#1065): for v0.15.0 the
    # tag pushed, validate timed out, publish was skipped, and no Release existed,
    # while this branch printed a success line and exited 0. So the branch now
    # waits for the run and checks the Release and both assets. Exit 1 means a
    # failure was observed; exit 2 means the outcome could not be observed.
    if [ "$AUTO_GITHUB_RELEASE" = "true" ] && [ "$AUTO_PUSH" = "true" ] && [ "$AUTO_TAG" = "true" ]; then
        command echo "Tag v$new_version pushed — release.yml owns the signed publish."
        command echo "  Track it: https://github.com/${GH_REPO}/actions/workflows/release.yml"
        verify_ci_release "$new_version" "${tag_pushed_epoch:-}" || exit $?
    elif [ "$AUTO_GITHUB_RELEASE" = "true" ] && [ "$AUTO_TAG" = "true" ]; then
        # A tag exists locally but was NOT pushed: CI won't fire, so create an
        # unsigned local release as a fallback. Signed assets require the
        # tag-push CI path above. (Gated on AUTO_TAG so we never try to release
        # a tag that was never created — gh would just fail on a missing ref.)
        if ! command -v gh >/dev/null 2>&1; then
            command echo "Warning: gh CLI not found, skipping GitHub release" >&2
        else
            # Subshell so the notes_file cleanup trap is block-scoped: it fires on
            # any exit from this block (signal, or a future early return/exit added
            # here) and cannot leak the temp file, without installing a
            # function-lifetime RETURN trap that would linger past this branch.
            (
                # No `local` here: this is a subshell, not a function body, so the
                # variables are already scoped to it — `local` would be a no-op.
                release_notes="$("${BIN_DIR}/generate-release-notes.sh" "$new_version" 2>/dev/null ||
                    command echo "See [CHANGELOG.md](https://github.com/${GH_REPO}/blob/v${new_version}/CHANGELOG.md) for details.")"

                command echo "Note: creating an UNSIGNED release (tag not pushed, so release.yml did not run)." >&2
                # Pass notes via a temp file, not --notes "$release_notes": the notes
                # come from CHANGELOG.md and may contain characters that misbehave as
                # a shell-word argument. Mirrors release.yml's --notes-file path.
                notes_file="$(command mktemp)"
                trap 'command rm -f "$notes_file"' EXIT
                command printf '%s\n' "$release_notes" >"$notes_file"
                if gh release create "v$new_version" \
                    --title "Release v$new_version" \
                    --notes-file "$notes_file"; then
                    command echo "✓ GitHub release created: https://github.com/${GH_REPO}/releases/tag/v$new_version"
                else
                    command echo "Warning: failed to create GitHub release" >&2
                    command echo "Create it manually: https://github.com/${GH_REPO}/releases/new?tag=v$new_version"
                fi
            )
        fi
    fi

    # Show the remaining manual steps when not fully automated.
    if [ "$AUTO_COMMIT" = "false" ] || [ "$AUTO_TAG" = "false" ] || [ "$AUTO_PUSH" = "false" ]; then
        command echo ""
        command echo "To complete the release, run:"
        if [ "$AUTO_COMMIT" = "false" ]; then
            command echo "  git add -A"
            command echo "  git commit -m \"chore(release): release version $new_version\""
        fi
        if [ "$AUTO_TAG" = "false" ]; then
            command echo "  git tag -a v$new_version -m \"Release version $new_version\""
        fi
        if [ "$AUTO_PUSH" = "false" ]; then
            command echo "  git push origin <branch>"
            command echo "  git push origin v$new_version"
        fi
        command echo ""
        command echo "Pushing the v$new_version tag starts release.yml, which validates the tagged"
        command echo "tree and publishes the signed GitHub Release. The release does NOT exist"
        command echo "until that run succeeds, so watch it and confirm:"
        command echo "  git rev-parse v$new_version^{commit}   # the commit the run must be for"
        command echo "  gh run list --repo ${GH_REPO} --workflow release.yml --branch v$new_version --json databaseId,headSha,createdAt,status"
        command echo "  gh run watch <databaseId> --repo ${GH_REPO}   # the run at that headSha, created after your push"
        command echo "  gh release view v$new_version --repo ${GH_REPO}   # must list librarian-$new_version.tar.gz + .sigstore.json"
        command echo "containers' LIBRARIAN_REF resolves releases/latest, so it moves only once the release exists."
    fi
}
