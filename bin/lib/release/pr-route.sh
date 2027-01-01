#!/usr/bin/env bash
# The release route for a repo whose default branch takes no direct push (#1386):
# release branch -> PR -> CI -> merge -> tag the merge commit.
#
# Sourced by bin/release.sh. librarian.toml's commit.default_branch, as it is on the
# remote's default branch, picks the route: `pr-only` always takes this one, `direct`
# never does, and `either` or an unset key takes it when --pr asks.
#
# Expected variables from the parent script:
#   BIN_DIR, GH_REPO, PROJECT_ROOT
#   AUTO_COMMIT, AUTO_TAG, AUTO_PUSH, AUTO_GITHUB_RELEASE
# and from git-automation.sh, which sources it: bounded_run, verify_ci_release
#
# Tunables (environment):
#   RELEASE_BASE_BRANCH   the default branch (default main)
#   RELEASE_CALL_BOUND    bound in seconds on one gh call (default 120)
#
# Exit codes, besides verify_ci_release's own 1 and 2:
#   1  something failed; the message says what
#   3  the PR is open and waits for a human, or for the forge's merge queue.
#      `bin/release.sh --finish X.Y.Z` continues from there
#
# Everything after the branch push can be repeated: --finish finds the PR (or opens it),
# merges it unless it is merged, and tags unless the tag is there.
#
# bash-3.2 clean.

# shellcheck disable=SC2034 # RELEASE_ROUTE is read by bin/release.sh

RELEASE_BASE_BRANCH="${RELEASE_BASE_BRANCH:-main}"
RELEASE_CALL_BOUND="${RELEASE_CALL_BOUND:-120}"

_pr_die() { # _pr_die CODE LINE…
    local code="$1"
    shift
    command printf '✗ %s\n' "$1" >&2
    shift
    [ "$#" -eq 0 ] || command printf '  %s\n' "$@" >&2
    exit "$code"
}

# _pr_script NAME ARGS… — a script of the workflow plugin, which this repo ships.
_pr_script() {
    local script="$PROJECT_ROOT/plugins/workflow/scripts/$1"
    shift
    [ -x "$script" ] || {
        command echo "Error: $script is missing" >&2
        return 4
    }
    "$script" "$@"
}

# resolve_release_route WANT_PR — set RELEASE_ROUTE to direct or pr. Called before any
# file changes. A policy that cannot be read stops a run that would push or tag.
resolve_release_route() {
    local want_pr="$1" answer routes rc=0
    RELEASE_ROUTE=direct
    if [ ! -e "$PROJECT_ROOT/.git" ]; then
        [ "$want_pr" = false ] || _pr_die 1 "--pr needs a git repository"
        return 0
    fi
    if [ "$AUTO_PUSH" = true ]; then
        git fetch --quiet origin "+refs/heads/$RELEASE_BASE_BRANCH:refs/remotes/origin/$RELEASE_BASE_BRANCH" ||
            _pr_die 1 "cannot fetch origin/$RELEASE_BASE_BRANCH, which says how a release may reach it"
    fi
    answer="$(_pr_script delivery-policy.sh routes --base "origin/$RELEASE_BASE_BRANCH")" || rc=$?
    if [ "$rc" -ne 0 ]; then
        if [ "$AUTO_PUSH" = true ] || [ "$AUTO_TAG" = true ] || [ "$want_pr" = true ]; then
            _pr_die 1 "cannot tell how a release may reach $RELEASE_BASE_BRANCH, so nothing was changed"
        fi
        command echo "Warning: cannot tell how a release may reach $RELEASE_BASE_BRANCH" >&2
        return 0
    fi
    routes="${answer#*routes=}"
    routes=",${routes%%$'\n'*},"
    case "$routes:$want_pr" in
        *,direct,*:false) return 0 ;;
        *,pr,*) RELEASE_ROUTE="pr" ;;
        *) _pr_die 1 "commit.default_branch = \"direct\" does not allow a release through a PR; leave out --pr" ;;
    esac
    # A tag made before the merge would name a commit that a squash never puts on the branch.
    if [ "$AUTO_PUSH" = false ]; then
        if [ "$AUTO_COMMIT" = true ] || [ "$AUTO_TAG" = true ]; then
            _pr_die 1 "a release through a PR cannot commit or tag without --auto-push; use --full-auto, or no --auto-* flag"
        fi
    elif [ "$AUTO_COMMIT" = false ]; then
        _pr_die 1 "a release through a PR needs --auto-commit with --auto-push"
    fi
}

# pr_route_preflight VERSION — refuse, before any file changes, what would fail later.
pr_route_preflight() {
    local version="$1" branch="release/v$1" refs
    command -v gh >/dev/null 2>&1 || _pr_die 1 "gh is needed to release through a PR"
    [ -z "$(git status --porcelain --untracked-files=normal)" ] ||
        _pr_die 1 "the working tree is not clean, and a release commits everything in it"
    [ "$(git rev-parse HEAD)" = "$(git rev-parse "refs/remotes/origin/$RELEASE_BASE_BRANCH")" ] ||
        _pr_die 1 "HEAD is not origin/$RELEASE_BASE_BRANCH, which a release PR starts from" \
            "git checkout $RELEASE_BASE_BRANCH && git pull --ff-only"
    ! git show-ref --verify --quiet "refs/heads/$branch" ||
        _pr_die 1 "the branch $branch exists already" \
            "To continue that release: bin/release.sh --finish $version" "To start over: git checkout $RELEASE_BASE_BRANCH && git branch -D $branch"
    ! git show-ref --verify --quiet "refs/tags/v$version" || _pr_die 1 "the tag v$version exists already"
    refs="$(git ls-remote origin "refs/heads/$branch" "refs/tags/v$version")" || _pr_die 1 "cannot list origin's branches and tags"
    [ -z "$refs" ] || _pr_die 1 "origin already has $branch or the tag v$version" \
        "To continue that release: bin/release.sh --finish $version"
    # A method that the forge refuses would stop the run after the PR is open.
    _pr_script delivery-policy.sh merge-method --base "origin/$RELEASE_BASE_BRANCH" >/dev/null ||
        _pr_die 1 "cannot merge a release PR with the repo's merge method"
}

pr_route_release() { # VERSION — the working tree holds the prepared release
    local version="$1" branch="release/v$1" base
    base="$(git rev-parse HEAD)"
    git checkout -q -b "$branch" || _pr_die 1 "cannot create the branch $branch"
    git add -A
    git commit -m "chore(release): release version $version" -m "Changelog-Base: $base" ||
        _pr_die 1 "cannot commit the release, which is staged on $branch" \
            "To continue, fix the cause, then:" \
            "  git commit -m \"chore(release): release version $version\" -m \"Changelog-Base: $base\"" \
            "  git push origin $branch && bin/release.sh --finish $version" \
            "To start over: git checkout -f $RELEASE_BASE_BRANCH && git branch -D $branch"
    command echo "Pushing branch $branch..."
    git push origin "refs/heads/$branch:refs/heads/$branch" ||
        _pr_die 1 "cannot push $branch — fix the issues, push it, then: bin/release.sh --finish $version"
    command echo "✓ Pushed branch: $branch"
    pr_route_finish "$version" "$(git rev-parse HEAD)"
}

# pr_route_steps VERSION — what is left to do after a run without --auto-* flags.
pr_route_steps() {
    command echo "This release reaches $RELEASE_BASE_BRANCH through a PR. To complete it, run:"
    command echo "  git checkout -b release/v$1"
    command echo "  git add -A"
    command echo "  git commit -m \"chore(release): release version $1\" -m \"Changelog-Base: $(git rev-parse HEAD)\""
    command echo "  git push origin release/v$1"
    command echo "  bin/release.sh --finish $1   # opens the PR, waits for CI, merges, tags the merge"
}

# _pr_find BRANCH — set PR_NUM, PR_STATE, PR_HEAD, PR_MERGE and PR_URL, or PR_NUM="" when
# there is no such PR. A fork may use the same branch name, so its PRs do not count. Nor
# does a merged PR when the branch, here or on origin, contains its merge: that branch is a
# newer release of the same version, and the old merge must not be tagged as it.
_pr_find() {
    local row at here
    # `head=OWNER:BRANCH` filters on the forge. `gh pr list` filters after its limit, so PRs
    # from forks could crowd the real one out. An open PR's merge_commit_sha is no merge.
    # The open PR comes first, then the latest merge.
    row="$(bounded_run "$RELEASE_CALL_BOUND" gh api \
        "repos/{owner}/{repo}/pulls?head={owner}:$1&base=$RELEASE_BASE_BRANCH&state=all&per_page=100" \
        --jq '[.[] | select(.head.repo.full_name == .base.repo.full_name and (.state == "open" or .merged_at != null))]
            | sort_by([.state == "open", .merged_at // ""]) | last // empty
            | if .state == "open" then "\(.number) OPEN \(.head.sha) - \(.html_url)"
              else "\(.number) MERGED \(.head.sha) \(.merge_commit_sha) \(.html_url)" end')" ||
        _pr_die 1 "gh cannot list the PRs of $1"
    PR_NUM="" PR_STATE="" PR_HEAD="" PR_MERGE="" PR_URL=""
    [ -z "$row" ] || read -r PR_NUM PR_STATE PR_HEAD PR_MERGE PR_URL <<<"$row"
    [ "$PR_STATE" = MERGED ] || return 0
    at="$(git ls-remote origin "refs/heads/$1")" || _pr_die 1 "cannot read $1 on origin"
    at="${at%%[[:space:]]*}"
    [ -z "$at" ] || git fetch --quiet origin "refs/heads/$1" || _pr_die 1 "cannot fetch $1"
    here="$(git rev-parse --verify --quiet "refs/heads/$1")" || here=""
    for at in $at $here; do
        # A fast-forward makes the PR's own head the merge.
        if [ "$at" != "$PR_HEAD" ] && git merge-base --is-ancestor "$PR_MERGE" "$at" 2>/dev/null; then
            PR_NUM="" PR_STATE="" PR_HEAD="" PR_MERGE="" PR_URL=""
            return 0
        fi
    done
}

# _pr_wait_for_ci — on the PR's head. A repo that narrows its CI needs the full run, and
# then every other check too: the full run is of one workflow.
_pr_wait_for_ci() {
    local base="origin/$RELEASE_BASE_BRANCH" tiering tries=0 rc
    tiering="$(_pr_script ci-tiering.sh --ref "$base" --quiet)" || _pr_die 1 "cannot tell whether $base narrows its CI"
    while :; do
        rc=0
        if [ -n "$tiering" ]; then
            _pr_script ci-full-run.sh "$PR_NUM" --head "$PR_HEAD" --base "$base" || rc=$?
        fi
        if [ "$rc" -eq 0 ]; then
            _pr_script ci-wait.sh "$PR_NUM" --level 3 --expect-head "$PR_HEAD" || rc=$?
        fi
        tries=$((tries + 1))
        # 9 is "still running at the bound". Waiting on the same run again is safe.
        [ "$rc" -eq 9 ] && [ "$tries" -lt 3 ] || break
    done
    [ "$rc" -eq 0 ] || _pr_die 1 "CI did not pass on the release PR (exit $rc): $PR_URL" \
        "When it has: bin/release.sh --finish $1"
}

# _pr_release_tree COMMIT VERSION — print the tree that a release of COMMIT makes, with the
# PR's changelog: COMMIT's files, stamped by COMMIT's own stamper.
_pr_release_tree() {
    local commit="$1" version="$2" git_dir log tmp rc=0
    git_dir="$(git rev-parse --absolute-git-dir)" && tmp="$(command mktemp -d)" || return 1
    log="$(git rev-parse --verify --quiet "$PR_HEAD:CHANGELOG.md")" || log=""
    command mkdir "$tmp/files"
    (
        cd "$tmp/files" || exit 1
        export GIT_DIR="$git_dir" GIT_WORK_TREE="$tmp/files" GIT_INDEX_FILE="$tmp/index"
        git read-tree "$commit" && git checkout-index -q -a || exit 1
        command echo "$version" >VERSION
        node bin/stamp-versions.mjs "$version" >/dev/null && git add -u || exit 1
        [ -z "$log" ] || git update-index --add --cacheinfo "100644,$log,CHANGELOG.md" || exit 1
        git write-tree
    ) || rc=1
    command rm -rf "$tmp"
    return "$rc"
}

# _pr_only_a_release BASE VERSION — succeed if the PR is exactly what a release makes: its
# merge starts the signed publish, so anything else is a human's to merge. This compares
# trees, not a diff's text, so no content, file mode or diff setting can hide a change.
_pr_only_a_release() {
    local from want got
    from="$(git merge-base --all "$1" "$PR_HEAD")" || _pr_die 1 "cannot tell what $PR_URL is based on"
    # A head built on two could be a release of one of them and undo what the other brought.
    [ "$from" = "${from%%$'\n'*}" ] || {
        command echo "$PR_URL has more than one merge base" >&2
        return 1
    }
    got="$(git rev-parse --verify --quiet "$PR_HEAD^{tree}")" &&
        want="$(_pr_release_tree "$from" "$2")" && [ -n "$want" ] ||
        _pr_die 1 "cannot tell whether $PR_URL is only a release"
    [ "$want" != "$got" ] || return 0
    command echo "Not what a release of $2 makes:" >&2
    git diff-tree -r --name-only --no-renames --ignore-submodules=none "$want" "$got" | command sed 's/^/  /' >&2
    return 1
}

# _pr_visible — copy stdin with every character that is not known to be visible as `?`, so
# that what a human is asked to judge cannot move the cursor, change order or carry hidden
# data on a UTF-8 terminal. (One that obeys single bytes 80-9F obeys those inside letters
# too.) Known are ASCII, and U+00A1-00FF and 2010-2FFF without their blank and format
# characters: what a changelog uses. Other scripts show as `?`; the PR has the text itself.
_pr_visible() {
    local wide
    # Blank or format, in the two ranges; then all other 2-, 3- and 4-byte characters.
    wide="$(command printf 's/%b/?/g;' '\0302[\0200-\0240\0255]' '\0342\0200[\0200-\0217\0250-\0257]' \
        '\0342\0201[\0237-\0257]' '\0342\0240\0200' '[\0304-\0337][\0200-\0277]' \
        '[\0340\0341\0343-\0357][\0200-\0277][\0200-\0277]' '[\0360-\0364][\0200-\0277][\0200-\0277][\0200-\0277]')"
    LC_ALL=C command tr '\000-\010\013-\037\177' '[?*]' | LC_ALL=C command sed "$wide"
}

# _pr_read_commits BASE — set PR_RELEASE to the release commit: the one commit that the PR
# adds to BASE with a Changelog-Base trailer. It is "" when none or several have one.
# PR_OTHERS gets a line for each commit but the release commit.
_pr_read_commits() {
    local log hash since subject found=0 all=""
    log="$(git log --no-show-signature \
        --format='%H|%(trailers:key=Changelog-Base,valueonly,unfold,separator=%x2C)|%s' "$1..$PR_HEAD")" ||
        _pr_die 1 "cannot list the commits of $PR_URL"
    PR_RELEASE="" PR_OTHERS=""
    while IFS='|' read -r hash since subject; do
        [ -n "$hash" ] || continue
        all="$all  $hash $subject"$'\n'
        if [[ "$since" =~ ^[0-9a-f]{40,64}$ ]]; then
            PR_RELEASE="$hash"
            found=$((found + 1))
        else
            PR_OTHERS="$PR_OTHERS  $hash $subject"$'\n'
        fi
    done <<<"$log"
    [ "$found" -eq 1 ] || PR_RELEASE="" PR_OTHERS="$all"
}

# _pr_show_others — name the commits besides the release commit, if there are any.
_pr_show_others() {
    [ -z "$PR_OTHERS" ] || command printf 'Commits besides the release commit:\n%s' "$PR_OTHERS" | _pr_visible >&2
}

# _pr_queue_squashes — succeed if the default branch has no GitHub merge queue, or one that
# squashes: a queue merges by its own method, whatever gh is told. Anything unread fails.
# The branch's rules do not list a queue that classic branch protection sets up; this does.
_pr_queue_squashes() {
    local queue
    queue="$(bounded_run "$RELEASE_CALL_BOUND" gh api graphql -F o='{owner}' -F n='{repo}' -f b="$RELEASE_BASE_BRANCH" \
        -f query='query($o:String!,$n:String!,$b:String!){repository(owner:$o,name:$n){mergeQueue(branch:$b){configuration{mergeMethod}}}}' \
        --jq '.data.repository | if has("mergeQueue") then .mergeQueue else error("shape") end | if . == null then "none" else .configuration.mergeMethod // "unknown" end')" ||
        return 1
    case "$queue" in none | SQUASH) ;; *) return 1 ;; esac
}

# _pr_same_changelog VERSION — succeed if the PR's changelog is the one that was prepared;
# else show the difference. _pr_only_a_release takes it from the PR, so it cannot tell.
# An amended release commit equals itself, so this clone's release branch counts too, if
# there is one. Without it, as in another clone, an amended changelog is not seen.
_pr_same_changelog() {
    local ref want got branch="refs/heads/release/v$1"
    [ -n "$PR_RELEASE" ] || {
        command echo "Not one commit of $PR_URL with a Changelog-Base trailer, but none or several: nothing says which changelog was prepared" >&2
        return 1
    }
    for ref in "$PR_RELEASE" "$branch"; do
        [ "$ref" != "$branch" ] || git show-ref --verify --quiet "$branch" || continue
        # Mode and blob, or nothing when there is no such file.
        want="$(git ls-tree --full-tree "$ref" -- CHANGELOG.md)" && got="$(git ls-tree --full-tree "$PR_HEAD" -- CHANGELOG.md)" ||
            _pr_die 1 "cannot compare the changelog of $PR_URL with the one in $ref"
        [ "$want" != "$got" ] || continue
        command echo "CHANGELOG.md was changed since $ref:" >&2
        git --no-pager diff --text --no-ext-diff --no-textconv --no-color "$ref" "$PR_HEAD" -- ':(top)CHANGELOG.md' | _pr_visible >&2
        return 1
    done
}

# _pr_merge VERSION — merge the open PR at PR_HEAD.
_pr_merge() {
    local version="$1" base="origin/$RELEASE_BASE_BRANCH" answer method flag rc=0
    local resume="Once it is merged: bin/release.sh --finish $version"
    # CI took a while: the policy may have changed.
    git fetch --quiet origin "+refs/heads/$RELEASE_BASE_BRANCH:refs/remotes/$base" || _pr_die 1 "cannot fetch $base"
    _pr_only_a_release "$base" "$version" || _pr_die 3 "a human must merge this release PR, which changes more than a release does: $PR_URL" "$resume"
    _pr_read_commits "$base"
    _pr_same_changelog "$version" || {
        _pr_show_others
        _pr_die 3 "a human must merge this release PR, whose changelog is not known to be the one prepared: $PR_URL" "$resume"
    }
    answer="$(_pr_script merge-policy.sh check --head "$PR_HEAD" --base "$base")" || rc=$?
    case "$rc:$answer" in
        0:human_merge=false*) ;;
        1:human_merge=true*) _pr_die 3 "a human must merge this release PR (review.human_merge_paths): $PR_URL" "$resume" ;;
        *) _pr_die 1 "cannot tell whether a human must merge $PR_URL" ;;
    esac
    answer="$(_pr_script delivery-policy.sh merge-method --base "$base" --pr "$PR_NUM")" ||
        _pr_die 1 "cannot merge $PR_URL with the repo's merge method"
    method="${answer#*method=}"
    method="${method%%$'\n'*}"
    # Only a squash leaves the commits behind. Any other method puts each of them on the
    # default branch, and what one adds and a later one removes is not in the final tree.
    if [ "$method" = squash ] && [ -n "$PR_OTHERS" ]; then
        _pr_queue_squashes || method="squash, but the merge queue may use another"
    fi
    if [ "$method" != squash ] && [ -n "$PR_OTHERS" ]; then
        _pr_show_others
        _pr_die 3 "a human must merge this release PR, which brings more commits than the release (merge method: $method): $PR_URL" "$resume"
    fi
    flag="${answer#*flag=}"
    flag="${flag%%$'\n'*}"
    command echo "Merging $PR_URL ($flag)..."
    # Its exit code says little: read the PR's state instead.
    bounded_run "$RELEASE_CALL_BOUND" gh pr merge "$PR_NUM" "$flag" --match-head-commit "$PR_HEAD" || true
    _pr_find "release/v$version"
    [ "$PR_STATE" = MERGED ] ||
        _pr_die 3 "the release PR is not merged: a review may be missing, or it waits in a merge queue: $PR_URL" "$resume"
}

# _pr_tag VERSION — tag the merge commit and push the tag, unless origin has it.
_pr_tag() {
    local version="$1" tag="v$1" at remote
    git merge-base --is-ancestor "$PR_MERGE" "refs/remotes/origin/$RELEASE_BASE_BRANCH" 2>/dev/null ||
        _pr_die 1 "the merge commit $PR_MERGE of $PR_URL is not on origin/$RELEASE_BASE_BRANCH"
    at="$(git show "$PR_MERGE:VERSION" 2>/dev/null)" || at=""
    [ "$at" = "$version" ] || _pr_die 1 "VERSION is '$at' at the merge commit $PR_MERGE, not $version, so it was not tagged"
    remote="$(git ls-remote origin "refs/tags/$tag")" || _pr_die 1 "cannot list origin's tags"
    if [ -n "$remote" ] && ! git show-ref --verify --quiet "refs/tags/$tag"; then
        git fetch --quiet origin "refs/tags/$tag:refs/tags/$tag" || _pr_die 1 "cannot fetch the tag $tag"
    fi
    if [ -z "$remote" ]; then
        at="$(git show "refs/remotes/origin/$RELEASE_BASE_BRANCH:VERSION" 2>/dev/null)" || at=""
        [ "$at" = "$version" ] || _pr_die 1 "origin/$RELEASE_BASE_BRANCH is at version '$at' now, so the merge of $version was not tagged" \
            "Was it reverted? Then release again. If it is still wanted: git tag -a $tag $PR_MERGE && git push origin $tag"
    fi
    if git show-ref --verify --quiet "refs/tags/$tag"; then
        [ "$(git rev-parse "refs/tags/$tag^{commit}")" = "$PR_MERGE" ] ||
            _pr_die 1 "the tag $tag exists and is not the merge commit $PR_MERGE"
        [ -z "$remote" ] || [ "${remote%%[[:space:]]*}" = "$(git rev-parse "refs/tags/$tag")" ] ||
            _pr_die 1 "origin's tag $tag is not the one in this clone"
    else
        git tag -a "$tag" -m "Release version $version" "$PR_MERGE" || _pr_die 1 "cannot create the tag $tag"
    fi
    if [ -n "$remote" ]; then
        command echo "✓ Tag $tag is on origin already"
        return 0
    fi
    git push origin "refs/tags/$tag" || _pr_die 1 "cannot push the tag $tag" "Try again: bin/release.sh --finish $version"
    command echo "✓ Pushed tag: $tag ($PR_MERGE)"
}

# _pr_warn_missed VERSION — the next changelog starts at the tag, so a commit that came in
# while the PR was open is in neither. The changelog ends at the release commit's
# Changelog-Base, a trailer because it survives a merge or rebase of the branch.
_pr_warn_missed() {
    local missed="" since subject="chore(release): release version $1"
    git cat-file -e "$PR_HEAD^{commit}" 2>/dev/null ||
        git fetch --quiet origin "refs/pull/$PR_NUM/head" 2>/dev/null || true
    since="$(git log -1 --format='%(trailers:key=Changelog-Base,valueonly)' --fixed-strings --grep="$subject" "$PR_HEAD" 2>/dev/null)" || since=""
    # Anyone who can push to the branch can write that trailer, and git reads `-…` as an option.
    [[ "$since" =~ ^[0-9a-f]{40,64}$ ]] || since=""
    # --invert-grep: a rebase merge puts a copy of the release commit in the range.
    if [ -z "$since" ] || ! missed="$(git log --format='  %h %s' --invert-grep --fixed-strings --grep="$subject" "$since..$PR_MERGE^" 2>/dev/null)"; then
        command echo "Warning: cannot tell whether commits merged while this release was open are missing from its changelog" >&2
    elif [ -n "$missed" ]; then
        command printf 'Warning: merged while this release was open, so not in its changelog:\n%s\n' "$missed" >&2
    fi
}

# pr_route_finish VERSION [COMMIT] — everything after the branch push. COMMIT is the
# release commit that this run pushed: a PR with another head is not that release.
pr_route_finish() {
    local version="$1" branch="release/v$1" commit="${2:-}"
    command -v gh >/dev/null 2>&1 || _pr_die 1 "gh is needed to release through a PR"
    git fetch --quiet origin "+refs/heads/$RELEASE_BASE_BRANCH:refs/remotes/origin/$RELEASE_BASE_BRANCH" ||
        _pr_die 1 "cannot fetch origin/$RELEASE_BASE_BRANCH"
    _pr_find "$branch"
    if [ -z "$PR_NUM" ]; then
        bounded_run "$RELEASE_CALL_BOUND" gh pr create --base "$RELEASE_BASE_BRANCH" --head "$branch" \
            --title "chore(release): release version $version" \
            --body "Release v$version, prepared by \`bin/release.sh\`. The tag \`v$version\` goes on the merge commit." ||
            _pr_die 1 "cannot open a PR for $branch; is it pushed?" "Try again: bin/release.sh --finish $version"
        _pr_find "$branch"
        [ -n "$PR_NUM" ] || _pr_die 1 "gh does not list the PR it opened for $branch yet" "Try again: bin/release.sh --finish $version"
    fi
    command echo "Release PR: $PR_URL"
    [ -z "$commit" ] || [ "$PR_HEAD" = "$commit" ] ||
        _pr_die 1 "the release PR is at $PR_HEAD, not at the release commit $commit: $PR_URL" \
            "Look at what was added. To release it anyway: bin/release.sh --finish $version"
    if [ "$PR_STATE" != MERGED ]; then
        git fetch --quiet origin "refs/heads/$branch" || _pr_die 1 "cannot fetch $branch"
        _pr_wait_for_ci "$version"
        _pr_merge "$version"
    fi
    command echo "✓ Merged: $PR_MERGE"
    git fetch --quiet origin "+refs/heads/$RELEASE_BASE_BRANCH:refs/remotes/origin/$RELEASE_BASE_BRANCH" ||
        _pr_die 1 "cannot fetch origin/$RELEASE_BASE_BRANCH"
    _pr_warn_missed "$version"
    if [ "$AUTO_TAG" = false ]; then
        command echo "Not tagged (no --auto-tag). To tag it: bin/release.sh --finish $version"
        return 0
    fi
    _pr_tag "$version"
    git push --quiet --force-with-lease="refs/heads/$branch:$PR_HEAD" origin ":refs/heads/$branch" 2>/dev/null ||
        command echo "Note: $branch was not deleted on origin: it is gone already, or has commits that the PR did not"
    [ "$AUTO_GITHUB_RELEASE" = true ] || return 0
    # The tag's own date: no run for it can be older, and a repeated --finish still finds it.
    verify_ci_release "$version" "$(git for-each-ref --format='%(taggerdate:unix)' "refs/tags/v$version")" || exit $?
}
