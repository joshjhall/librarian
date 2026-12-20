#!/usr/bin/env bash
# ci-wait-platform — the forge dispatch for ci-wait.sh (#1450). Sourced, not
# executed: ci-wait.sh calls cw_platform_dispatch "$@" before it reads its own
# arguments, env, or .claude/ci-wait.yml.
#
# On a GitLab remote the waiter is ci-wait-gitlab.sh (#1432), same contract and
# exit codes, so callers keep ONE recipe: `ci-wait.sh {pr} --level N
# --expect-head {sha}`. On glab this file `exec`s the GitLab waiter with the
# caller's arguments minus --platform, so its stdout and exit code pass through
# untouched; on gh it returns and ci-wait.sh runs exactly as before.
#
# A GitHub-only declaration is a usage error on glab, never silently dropped:
# a dropped --require-check (or REQUIRED_CHECKS env, or the repo file's
# required_checks) would let a wait pass without the gate it named. Options that
# only LOOSEN the wait (the ignore/unverified env vars) are dropped with a note:
# GitLab waits on every pipeline, which is already the stricter reading. Flags
# are stricter than env on purpose: an env var may be exported for every wait a
# shell runs, while a flag on THIS command line is a request it cannot honour,
# so every GitHub-only flag (--allow-unverified-required too) is exit 2.
#
# Needs ci-wait.sh's die_usage, safe_text and excerpt. bash-3.2 clean; coreutils via `command`.

# cw_remote_host URL — the host of a remote URL: scheme://[user@]host[:port]/…
# or the scp-like [user@]host:path. Pure bash, so no sed/regex dialect applies.
cw_remote_host() {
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

# cw_detect_platform — echo gh or glab from the origin remote. Same rule as
# label-transition.sh's lt_detect_platform — `origin` BY NAME (#1311), the first
# `git remote -v` line only when there is no origin, gh when neither matches —
# except that `gitlab.` is matched against the HOST only. A misroute here skips
# the GitHub gates, so a GitHub repo whose PATH holds `gitlab.` (github.com/o/
# gitlab.tools) must stay on gh (#1450 review).
cw_detect_platform() {
    local remote host
    remote="$(command git remote get-url origin 2>/dev/null || true)"
    if [ -z "$remote" ]; then
        remote="$(command git remote -v 2>/dev/null | command head -n1 || true)"
        remote="${remote#*$'\t'}"
        remote="${remote%% *}"
    fi
    host="$(cw_remote_host "$remote")"
    case "$host" in
        *gitlab.*) command printf 'glab' ;;
        *) command printf 'gh' ;;
    esac
}

# die_config MSG — the declaration exists but could not be READ: exit 3, never a
# green. Distinct from die_usage, which is a file that was read and is wrong.
die_config() {
    command printf 'ci-wait: %s — refusing rather than wait with nothing declared\n' "$(safe_text "$1")" >&2
    exit 3
}

# cw_locate_config — set config_file to <checkout>/.claude/ci-wait.yml, or ""
# when there is no checkout or no file (moved from ci-wait.sh, #1450).
# Only "not a git repository" (or a bare repo) means there is no checkout to
# configure; inside a non-bare .git dir the main work tree is read. Any other
# git failure (dubious ownership, no git) could be hiding a declaration (#1342);
# gh needs the same checkout, so that exit 3 is no new failure (#1404, header).
cw_locate_config() {
    local top top_rc top_err common
    config_file=""
    # stdout only: a warning git prints on SUCCESS must not corrupt the path.
    # stderr is re-read only on failure, to tell "not a repo" from the rest.
    top_rc=0
    top="$(command env LC_ALL=C git rev-parse --show-toplevel 2>/dev/null)" || top_rc=$?
    if [ "$top_rc" -ne 0 ]; then
        top_err="$(command env LC_ALL=C git rev-parse --show-toplevel 2>&1 >/dev/null)" || :
        case "$top_err" in
            *"not a git repository"*) top="" ;;
            *"must be run in a work tree"*)
                # A bare repo or a cwd inside .git — gh still resolves the PR
                # there (measured), so this must not newly refuse (AC2). A bare
                # repo has no work tree, hence no file; inside a non-bare
                # repo's .git, the declaration lives in its main work tree.
                case "$(command env LC_ALL=C git rev-parse --is-bare-repository 2>/dev/null)" in
                    true) top="" ;;
                    false)
                        common="$(command env LC_ALL=C git rev-parse --git-common-dir 2>/dev/null)" &&
                            common="$(cd "$common" 2>/dev/null && command pwd -P)" ||
                            die_config "cannot resolve the common git dir to read .claude/ci-wait.yml"
                        # Only a plain <worktree>/.git names its work tree by
                        # position. A submodule gitdir or --separate-git-dir
                        # does not, and a guess there could miss a declaration
                        # (PR #1403 review) — fail closed instead. A repo with
                        # core.worktree never reaches here: --show-toplevel
                        # succeeds from inside its .git (measured) and names
                        # the configured work tree, which is read above.
                        case "$common" in
                            */.git) top="${common%/*}" ;;
                            *) die_config "cannot tell which work tree owns $common (not a <worktree>/.git layout) to read .claude/ci-wait.yml" ;;
                        esac
                        [ -n "$top" ] && [ -d "$top" ] ||
                            die_config "cannot locate the work tree that owns $common to read .claude/ci-wait.yml"
                        ;;
                    *) die_config "cannot locate the repo to read .claude/ci-wait.yml (git rev-parse exit $top_rc: $(excerpt "$top_err"))" ;;
                esac
                ;;
            *) die_config "cannot locate the repo to read .claude/ci-wait.yml (git rev-parse exit $top_rc: $(excerpt "$top_err"))" ;;
        esac
    elif [ ! -d "$top" ]; then
        die_config "git rev-parse --show-toplevel printed '$top', not a directory"
    fi
    # -L too: a dangling symlink fails -e but is still a declaration gone wrong.
    if [ -n "$top" ] && { [ -e "$top/.claude/ci-wait.yml" ] || [ -L "$top/.claude/ci-wait.yml" ]; }; then
        config_file="$top/.claude/ci-wait.yml"
        { [ -f "$config_file" ] && [ -r "$config_file" ]; } ||
            die_config "$config_file exists but is not a readable file"
    fi
}

# cw_config_requires_checks — exit 0 when the located ci-wait.yml names
# required_checks on any non-comment line, at any indent: on GitLab even a
# malformed declaration is one that must not be dropped (#1450 review).
cw_config_requires_checks() {
    local line t
    cw_locate_config
    [ -n "$config_file" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        t="${line#"${line%%[![:space:]]*}"}"
        case "$t" in
            '#'*) continue ;;
            *required_checks*) return 0 ;;
        esac
    done <"$config_file"
    return 1
}

cw_platform_dispatch() {
    local platform="" gh_only="" a
    local fwd=()
    while [ "$#" -gt 0 ]; do
        a="$1"
        case "$a" in
            --platform)
                [ "$#" -ge 2 ] || die_usage "--platform needs a value"
                platform="$2"
                shift 2
                continue
                ;;
            --require-check | --ignore-check | --repo)
                [ -n "$gh_only" ] || gh_only="$a"
                ;;
            --require-checks-api | --allow-unverified-required)
                [ -n "$gh_only" ] || gh_only="$a"
                ;;
        esac
        fwd+=("$a")
        shift
        # A value-taking flag carries its value through unread, so a value that
        # looks like a flag (`--expect-head --repo`) is never classified.
        case "$a" in
            --level | --elapsed-min | --extensions-used | --interval | --repo | \
                --expect-head | --require-check | --ignore-check | --sha)
                if [ "$#" -gt 0 ]; then
                    fwd+=("$1")
                    shift
                fi
                ;;
        esac
    done

    case "$platform" in
        '') platform="$(cw_detect_platform)" ;;
        gh | glab) ;;
        *) die_usage "--platform must be gh or glab, got '$platform'" ;;
    esac
    [ "$platform" = glab ] || return 0

    [ -z "$gh_only" ] ||
        die_usage "$gh_only has no GitLab meaning (ci-wait-gitlab.sh waits on every pipeline for the head); drop it, or pass --platform gh"
    [ -z "${LIBRARIAN_CI_WAIT_REQUIRED_CHECKS:-}" ] ||
        die_usage "LIBRARIAN_CI_WAIT_REQUIRED_CHECKS has no GitLab meaning (every pipeline for the head must pass); unset it, or pass --platform gh"
    case "${LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API:-0}" in
        '' | 0) ;;
        *) die_usage "LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API has no GitLab meaning; unset it, or pass --platform gh" ;;
    esac
    if cw_config_requires_checks; then
        die_usage ".claude/ci-wait.yml declares required_checks, which has no GitLab meaning (every pipeline for the head must pass); remove the key on a GitLab repo, or pass --platform gh"
    fi
    a="${LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED:-0}"
    if [ -n "${LIBRARIAN_CI_WAIT_IGNORED_CHECKS:-}" ] || [ "$a" != 0 ]; then
        command printf '%s\n' "ci-wait: note: LIBRARIAN_CI_WAIT_IGNORED_CHECKS / LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED do not apply on GitLab; ignored" >&2
    fi
    # A partial install or a lost mode bit would make exec fail with 126/127,
    # outside the 0/1/2/3/8/9 contract a caller reads: name it as a tool error.
    if [ ! -x "$SCRIPT_DIR/ci-wait-gitlab.sh" ]; then
        command printf 'ci-wait: GitLab remote, but %s is missing or not executable\n' "$SCRIPT_DIR/ci-wait-gitlab.sh" >&2
        exit 3
    fi
    exec "$SCRIPT_DIR/ci-wait-gitlab.sh" ${fwd[@]+"${fwd[@]}"}
}
