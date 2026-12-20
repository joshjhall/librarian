#!/usr/bin/env bash
# forge-platform — the ONE gh/glab platform detector for the workflow scripts
# (#1471). Sourced, not executed: label-transition.sh, premise-check.sh,
# merge-queue.sh and ci-wait-platform.sh each `.` it from their own directory.
#
# The rule, matching next-issue/SKILL.md § Platform Detection:
#   * read `origin` BY NAME (#1311). `git remote -v` lists remotes
#     alphabetically, so a `github` mirror sorts ahead of a GitLab `origin`;
#     the first `git remote -v` line is only the fallback for a repo that has
#     no `origin` at all;
#   * match `gitlab.` against the remote's HOST only. Matching the whole URL
#     misroutes a GitHub repo whose PATH holds `gitlab.`
#     (github.com/o/gitlab.tools) to GitLab (#1450 review);
#   * gh when nothing matches, including a repo with no remote at all.
#
# Keeping one copy matters because a divergence lets one checkout get two
# answers: labels via glab while the CI wait runs via gh.
#
# bash-3.2 clean; pure-bash parsing, so no sed/grep regex dialect applies.

# fp_remote_url — the URL of `origin`, else the URL field of the first
# `git remote -v` line, else nothing (no remote at all).
fp_remote_url() {
    local remote
    remote="$(command git remote get-url origin 2>/dev/null || true)"
    if [ -z "$remote" ]; then
        # First line in pure bash: no `head`, so a stripped PATH (merge-queue
        # resolves its coreutils through _bin) cannot empty the fallback.
        remote="$(command git remote -v 2>/dev/null || true)"
        remote="${remote%%$'\n'*}"
        remote="${remote#*$'\t'}"
        remote="${remote%% *}"
    fi
    command printf '%s' "$remote"
}

# fp_remote_host URL — the host of a remote URL: scheme://[user@]host[:port]/…
# or the scp-like [user@]host:path.
fp_remote_host() {
    local rest="$1" lead
    case "$rest" in
        *://*) rest="${rest#*://}" ;;
    esac
    lead="${rest%%/*}"
    case "$lead" in
        *@*) rest="${rest#*@}" ;;
    esac
    command printf '%s' "${rest%%[/:]*}"
}

# fp_platform_of_host HOST — echo gh or glab for an already-parsed host.
fp_platform_of_host() {
    case "$1" in
        *gitlab.*) command printf 'glab' ;;
        *) command printf 'gh' ;;
    esac
}

# fp_detect — echo gh or glab for the current repository's forge.
fp_detect() {
    fp_platform_of_host "$(fp_remote_host "$(fp_remote_url)")"
}
