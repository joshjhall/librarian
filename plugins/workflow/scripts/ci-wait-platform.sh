#!/usr/bin/env bash
# ci-wait-platform — the forge dispatch for ci-wait.sh (#1450). Sourced, not
# executed: ci-wait.sh calls cw_platform_dispatch "$@" before it reads its own
# arguments, env, or the repo's settings.
#
# On a GitLab remote the waiter is ci-wait-gitlab.sh (#1432), same contract and
# exit codes, so callers keep ONE recipe: `ci-wait.sh {pr} --level N
# --expect-head {sha}`. On glab this file `exec`s the GitLab waiter with the
# caller's arguments minus --platform, so its stdout and exit code pass through
# untouched; on gh it returns and ci-wait.sh runs exactly as before.
#
# A GitHub-only declaration is a usage error on glab, never silently dropped:
# a dropped --require-check (or REQUIRED_CHECKS env, or a repo file's
# required_checks) would let a wait pass without the gate it named. Options that
# only LOOSEN the wait (the ignore/unverified env vars) are dropped with a note:
# GitLab waits on every pipeline, which is already the stricter reading. Flags
# are stricter than env on purpose: an env var may be exported for every wait a
# shell runs, while a flag on THIS command line is a request it cannot honour,
# so every GitHub-only flag (--allow-unverified-required too) is exit 2.
#
# Needs ci-wait.sh's die_usage, safe_text and excerpt, and cr_repo_value
# (librarian-config-ref.sh). bash-3.2 clean; coreutils via `command`.

# The gh/glab rule (origin by name, host-only `gitlab.` match, gh default)
# lives in forge-platform.sh, shared with label-transition, premise-check and
# merge-queue so one checkout never gets two answers (#1471).
# shellcheck source=./forge-platform.sh
. "$SCRIPT_DIR/forge-platform.sh"

# die_config MSG — the declaration exists but could not be READ: exit 3, never a
# green. Distinct from die_usage, which is a file that was read and is wrong.
die_config() {
    command printf 'ci-wait: %s — refusing rather than wait with nothing declared\n' "$(safe_text "$1")" >&2
    exit 3
}

# cw_locate_config — set config_root to the checkout's root, or "" when there is no
# checkout, and config_file to its .claude/ci-wait.yml, or "" when there is no file.
# For what is asked about the checkout itself: a GitHub wait reads the settings from
# the PR's base branch (ci-wait-config.sh, #1870).
# Only "not a git repository" (or a bare repo) means there is no checkout to
# configure; inside a non-bare .git dir the main work tree is read. Any other
# git failure (dubious ownership, no git) could be hiding a declaration (#1342);
# gh needs the same checkout, so that exit 3 is no new failure (#1404, header).
cw_locate_config() {
    local top top_rc top_err common
    config_file=""
    config_root=""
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
    config_root="$top"
    # -L too: a dangling symlink fails -e but is still a declaration gone wrong.
    if [ -n "$top" ] && { [ -e "$top/.claude/ci-wait.yml" ] || [ -L "$top/.claude/ci-wait.yml" ]; }; then
        config_file="$top/.claude/ci-wait.yml"
        { [ -f "$config_file" ] && [ -r "$config_file" ]; } ||
            die_config "$config_file exists but is not a readable file"
    fi
}

# yaml_scalar KEY FILE (moved from ci-wait.sh, #1471: the GitLab guard below
# reads the key with the same parser) — print the value of top-level `KEY: value`; exit 1 when
# the key is absent. Pure bash (#679): strips an inline ` #` comment, the
# surrounding whitespace ([:space:], so a CRLF line's CR too), and one pair of
# matching quotes. An empty value (which
# is also how a YAML list form starts) is returned as empty for the caller to
# reject: a declaration that cannot be read must not read as "none".
yaml_scalar() {
    local key="$1" file="$2" line v q body tail
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "$key:"*) ;;
            *) continue ;;
        esac
        v="${line#"$key:"}"
        v="${v#"${v%%[![:space:]]*}"}"
        # A quoted value is closed BEFORE the comment strip, so a `#` inside the
        # quotes (`"Build #1"`) is part of the value, as in YAML (PR #1403
        # review). Anything but a comment after the closing quote, or an
        # unterminated quote, keeps the quotes: add_required / the boolean
        # check then reject it at exit 2. Never die in here — this runs in a
        # $( ), where an exit would read to the caller as "key absent".
        case "$v" in
            \"* | \'*)
                q="${v%"${v#?}"}"
                body="${v#?}"
                tail=""
                case "$body" in
                    *"$q"*)
                        tail="${body#*"$q"}"
                        tail="${tail%%[[:space:]]#*}"
                        tail="${tail%"${tail##*[![:space:]]}"}"
                        ;;
                    *) tail="unterminated" ;;
                esac
                if [ -z "$tail" ]; then
                    command printf '%s\n' "${body%%"$q"*}"
                    return 0
                fi
                ;;
        esac
        # Unquoted: strip the comment from the value as written, so a bare
        # `key:   # note` is empty (rejected by the caller), not "# note".
        v="${line#"$key:"}"
        v="${v%%[[:space:]]#*}"
        v="${v#"${v%%[![:space:]]*}"}"
        v="${v%"${v##*[![:space:]]}"}"
        command printf '%s\n' "$v"
        return 0
    done <"$file"
    return 1
}

# cw_has_toml — whether the checkout cw_locate_config found has a librarian.toml, or a
# .librarian.toml, which the loader refuses.
cw_has_toml() {
    local f
    [ -n "$config_root" ] || return 1
    for f in "$config_root/librarian.toml" "$config_root/.librarian.toml"; do
        if [ -e "$f" ] || [ -L "$f" ]; then return 0; fi
    done
    return 1
}

# cw_config_requires_checks — exit 0 when the checkout declares required checks, and
# set config_declares to the file and key. Read from the checkout, not from a base
# branch: on GitLab the key gates nothing, so it is only reported as a mistake.
#
# librarian.toml decides if it sets the key (#1870). Otherwise the located ci-wait.yml
# does, in any shape ci-wait.sh would honour OR reject (#1450: on GitLab a
# declaration, even a malformed one, is never silently dropped).
#
# The rule is inverted on purpose (#1471): every non-comment line naming the
# key refuses — indented, ` :`-spaced, BOM-prefixed, quoted, duplicated — except
# the ONE shape that declares nothing: a single column-0 `required_checks:`
# whose value yaml_scalar (ci-wait.sh's own reader) reads as empty, with no
# continuation under it. A continuation is the next non-blank, non-comment line
# when it is indented or starts with `-` (the YAML list/block forms, which
# ci-wait.sh rejects). A commented-out key is skipped like every comment.
cw_config_requires_checks() {
    local line t u v rows after_empty=0 seen=0
    cw_locate_config
    if cw_has_toml; then
        rows="$(cd "$config_root" && "${BASH:-bash}" "$SCRIPT_DIR/librarian-config.sh" list)" ||
            die_config "$config_root/librarian.toml is unusable"
        if cr_repo_value ci_wait.required_checks "$rows"; then
            config_declares="librarian.toml declares ci_wait.required_checks"
            [ "$CR_VALUE" != "[]" ]
            return
        fi
    fi
    config_declares=".claude/ci-wait.yml declares required_checks"
    [ -n "$config_file" ] || return 1
    if v="$(yaml_scalar required_checks "$config_file")"; then
        [ -n "$v" ] && return 0
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        t="${line#"${line%%[![:space:]]*}"}"
        case "$t" in
            '' | '#'*) continue ;;
        esac
        if [ "$after_empty" = 1 ]; then
            case "$line" in
                [[:space:]]* | -*) return 0 ;;
            esac
            after_empty=0
        fi
        # The key named only inside an inline comment on ANOTHER key's line
        # (`allow_unverified_required: false # not required_checks`) is prose.
        u="${line%%[[:space:]]#*}"
        case "$u" in
            required_checks:*)
                # yaml_scalar read the FIRST such line as empty; a second one
                # is a duplicate ci-wait.sh rejects, whatever its value.
                [ "$seen" = 0 ] || return 0
                seen=1
                after_empty=1
                ;;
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
                # An empty value is a failed substitution (`--platform "$P"`),
                # never a request to autodetect — same as `--platform=`.
                [ -n "$platform" ] || die_usage "--platform needs a value"
                shift 2
                continue
                ;;
            --platform=*)
                platform="${a#--platform=}"
                [ -n "$platform" ] || die_usage "--platform needs a value"
                shift
                continue
                ;;
            --require-check | --ignore-check | --repo)
                [ -n "$gh_only" ] || gh_only="$a"
                ;;
            --require-check=* | --ignore-check=* | --repo=*)
                [ -n "$gh_only" ] || gh_only="${a%%=*}"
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
        '') platform="$(fp_detect)" ;;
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
        die_usage "$config_declares, which has no GitLab meaning (every pipeline for the head must pass); remove the key on a GitLab repo, or pass --platform gh"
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
