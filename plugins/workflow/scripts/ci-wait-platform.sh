# shellcheck shell=bash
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
# GitLab waits on every pipeline, which is already the stricter reading.
#
# Needs ci-wait.sh's die_usage. bash-3.2 clean; coreutils via `command`.

# cw_detect_platform — echo gh or glab from the origin remote. Same rule as
# label-transition.sh's lt_detect_platform: `origin` BY NAME (#1311), the first
# `git remote -v` line only when there is no origin, gh when neither matches.
cw_detect_platform() {
    local remote
    remote="$(command git remote get-url origin 2>/dev/null || true)"
    if [ -z "$remote" ]; then
        remote="$(command git remote -v 2>/dev/null | command head -n1 || true)"
    fi
    case "$remote" in
        *gitlab.com* | *gitlab.*) command printf 'glab' ;;
        *) command printf 'gh' ;;
    esac
}

# cw_config_requires_checks — exit 0 when <git toplevel>/.claude/ci-wait.yml has
# a column-0 `required_checks:` key (any value: an empty one is ci-wait.sh's
# usage error too). Exit 3 via die when the file exists but cannot be read,
# since it could hide a declaration. No checkout or no file: exit 1.
cw_config_requires_checks() {
    local top file line
    top="$(command git rev-parse --show-toplevel 2>/dev/null)" || return 1
    file="$top/.claude/ci-wait.yml"
    [ -e "$file" ] || return 1
    if [ ! -r "$file" ]; then
        command printf 'ci-wait: cannot read %s to check it on GitLab\n' "$file" >&2
        exit 3
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            required_checks:*) return 0 ;;
        esac
    done <"$file"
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
    exec "$SCRIPT_DIR/ci-wait-gitlab.sh" ${fwd[@]+"${fwd[@]}"}
}
