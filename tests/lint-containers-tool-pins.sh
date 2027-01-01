#!/usr/bin/env bash
# Gate: the repo-baseline template tool pins agree with the containers build.
#
# WHY. The devcontainer is built from the pinned `containers` submodule, which
# installs its own copy of most of the tools the repo-baseline templates pin
# (uv, typos, dprint, lefthook, ...). The two are separate pin sets for the same
# binaries, and when they drift the rendered repo's own version gate refuses the
# devcontainer's tool: a template pinning uv 0.13.7 while the image ships 0.12.23
# fails `validate-repo-baseline-templates` AC1 in every developer's pre-push —
# measured on the 2026-11 dependency sweep, where conform had also drifted
# (template alpha.33, image alpha.32) without anything noticing.
#
# WHAT IT COMPARES. For every tool in the template pin files
# (core/ + shell/ tools.versions, python/ ruff.toml + uv.toml required-version),
# the version the build is given: the `<TOOL>_VERSION` build arg from
# .devcontainer/docker-compose.yml when set (#1674), else the containers default
# `<TOOL>_VERSION="${<TOOL>_VERSION:-X}"`. Containers is read at the EXACT commit
# the superproject records for the submodule — not the working checkout, which
# may sit on any commit. A build arg the Dockerfile there does not declare fails:
# Docker ignores it, so the image would ship the default. It does NOT check that
# the ARG comes before the layer that installs the tool: uv has a copy installed
# earlier, which .devcontainer/post-create.sh handles. A tool containers does not
# pin (shellcheck, bats, ruff today) is reported and allowed: there is nothing
# to agree with. A tool pinned twice inside containers with two different values
# fails too, since "the image's version" is then undefined.
#
# EXIT CODES
#   0   every shared pin agrees
#   1   drift (named, with both values), or a git call failed (named, with its
#       status and git's own message)
#   77  did not run: the recorded submodule commit is not available locally
#       (CI checks out without submodules). Never 0 — a skip must not read as a
#       pass (#538/#571). Run `git submodule update --init containers` to enable.
#
# Offline by construction: reads only local git objects, never the network.
# bash-3.2 / BSD clean per CLAUDE.md § Runtime policy.
# NOTE: tests/lib/harness.sh (sourced below) enables `set -e` as well, so every
# expected non-zero status in this file must be absorbed explicitly.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${CONTAINERS_PINS_REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=tests/lib/devcontainer-tool-args.sh
source "$SCRIPT_DIR/lib/devcontainer-tool-args.sh"

SKIP_EXIT_CODE=77
T="$REPO_ROOT/plugins/dev-core/skills/repo-baseline/templates"
SUB="$REPO_ROOT/containers"
COMPOSE="$REPO_ROOT/.devcontainer/docker-compose.yml"
# containers pins these for its own CI and does not install them in the image, so
# its default says nothing about the devcontainer.
CI_ONLY_IN_CONTAINERS="shellcheck"

test_suite "repo-baseline template pins agree with the containers build"

WORK="$(command mktemp -d)" || exit 2
trap 'command rm -rf "$WORK"' EXIT

# run_git <max-ok-status> <outfile> <git args...>: git's stdout goes to <outfile>
# and its status to GIT_RC. A status above <max-ok-status> ends the gate, naming
# the command, the status and git's own message (#1840). So does an `error:` line
# at any status: `git grep` skips a file it cannot read and still exits 0 or 1. A
# git killed by a signal writes no message, so the status line has to stand alone.
# LC_ALL=C because git translates the `error:` prefix.
GIT_RC=0
run_git() {
    local ok="$1" out="$2" failed=0
    shift 2
    GIT_RC=0
    LC_ALL=C command git "$@" >"$out" 2>"$WORK/git-stderr" || GIT_RC=$?
    [ "$GIT_RC" -le "$ok" ] || failed=1
    if command grep -qE '^(error|fatal):' "$WORK/git-stderr"; then failed=1; fi
    if [ "$failed" -eq 1 ]; then
        command printf 'lint-containers-tool-pins: `git %s` failed with status %s:\n' "$*" "$GIT_RC" >&2
        command cat "$WORK/git-stderr" >&2
        exit 1
    fi
    command cat "$WORK/git-stderr" >&2
}

# --- the pinned containers commit -----------------------------------------
run_git 0 "$WORK/gitlink" -C "$REPO_ROOT" ls-tree HEAD containers
PIN="$(command awk '$2 == "commit" { print $3 }' "$WORK/gitlink")"
if [ -z "$PIN" ]; then
    command printf 'lint-containers-tool-pins: no containers gitlink in HEAD\n' >&2
    exit 1
fi
# For a bare object name, `cat-file -e` exits 1 when the object is absent and 128
# on a real error. With a `^{commit}` suffix both are 128, so leave it off.
GIT_RC=1
[ ! -d "$SUB" ] || run_git 1 /dev/null -C "${SUB:?}" cat-file -e "$PIN"
if [ "$GIT_RC" -ne 0 ]; then
    skip_test "GATE DID NOT RUN — containers commit $PIN not available locally (git submodule update --init containers)"
    generate_report
    exit "$SKIP_EXIT_CODE"
fi

# --- containers side: TOOL VERSION per default, from lib/** at $PIN --------
# `git grep` exits 1 on NO match. Tolerate exactly that status, so the floor below
# can say why; run_git ends the gate on a real git error.
run_git 1 "$WORK/defaults" -C "${SUB:?}" grep -h -E \
    '^[[:space:]]*[A-Z0-9_]+_VERSION="\$\{[A-Z0-9_]+_VERSION:-[^}]+\}"' \
    "$PIN" -- 'lib/'
command sed -E 's/^[[:space:]]*([A-Z0-9_]+)_VERSION="\$\{[A-Z0-9_]+_VERSION:-([^}]+)\}".*/\1 \2/' "$WORK/defaults" |
    command sort -u >"$WORK/containers"

# A defensive floor: zero parsed pins means the pattern stopped matching, not
# that containers stopped pinning — fail rather than compare against nothing.
if [ ! -s "$WORK/containers" ]; then
    command printf 'lint-containers-tool-pins: parsed 0 version defaults from containers@%s — the pattern no longer matches\n' "$PIN" >&2
    exit 1
fi

# The version ARGs the Dockerfile declares; Docker drops any other build arg.
run_git 0 "$WORK/Dockerfile" -C "${SUB:?}" show "$PIN:Dockerfile"
command sed -n -E 's/^ARG ([A-Z0-9_]+_VERSION)(=.*)?$/\1/p' "$WORK/Dockerfile" >"$WORK/declared"

# --- template side ---------------------------------------------------------
repo_baseline_tool_pins "$T" >"$WORK/template"

# The same floor on the template side. A format change (an uppercase key, a
# leading space, a renamed required-version line) yields zero template rows, and
# a zero-row comparison passes with no drift — a green gate over nothing. Both
# python pins are required, and the core list must be non-empty.
for t in ruff uv; do
    if ! command awk -v k="$t" '$1 == k { f = 1 } END { exit !f }' "$WORK/template"; then
        command printf 'lint-containers-tool-pins: no %s required-version parsed from %s/python/%s.toml.tmpl\n' "$t" "$T" "$t" >&2
        exit 1
    fi
done
# Count CORE pins directly — the template list also carries shell pins and
# ruff/uv, so a total-row threshold could be met with an empty core file.
if [ "$(command awk -F= '/^[a-z]/ { n++ } END { print n + 0 }' "$T/core/tools.versions")" -eq 0 ]; then
    command printf 'lint-containers-tool-pins: parsed no tools.versions pins under %s — the format no longer matches\n' "$T" >&2
    exit 1
fi

test_containers_pins_are_unambiguous() {
    local dup
    dup="$(command awk '{ print $1 }' "$WORK/containers" | command uniq -d)"
    assert_equals "" "$dup" \
        "each containers tool has ONE default version (two values make the image's version undefined)"
}

test_template_pins_match_containers() {
    local tool ver var cver arg drift="" unpinned=""
    while read -r tool ver; do
        var="$(tool_version_var "$tool")"
        cver="$(command awk -v k="${var%_VERSION}" '$1 == k { print $2; exit }' "$WORK/containers")"
        arg="$(compose_build_arg "$COMPOSE" "$var")"
        if [ -n "$arg" ]; then
            if ! command grep -qxF "$var" "$WORK/declared"; then
                drift="$drift
  $tool: build arg $var is not declared by the Dockerfile in containers@${PIN:0:7}, so it has no effect"
            elif [ "$arg" != "$ver" ]; then
                drift="$drift
  $tool: template $ver, build arg $var $arg"
            fi
            continue
        fi
        case " $CI_ONLY_IN_CONTAINERS " in *" $tool "*) cver="" ;; esac
        if [ -z "$cver" ]; then
            unpinned="$unpinned $tool"
        elif [ "$cver" != "$ver" ]; then
            drift="$drift
  $tool: template $ver, containers@${PIN:0:7} $cver"
        fi
    done <"$WORK/template"
    [ -n "$unpinned" ] && command printf '  not installed at a containers pin (allowed):%s\n' "$unpinned"
    assert_equals "" "$drift" \
        "every template tool pin matches the version the containers build is given at the pinned submodule commit"
}

# TOOLS_WITHOUT_BUILD_ARG excuses a tool from lint-devcontainer-tool-args.sh. The
# excuse ends when containers starts taking a version for it.
test_no_build_arg_exemptions_still_hold() {
    local tool stale=""
    for tool in $TOOLS_WITHOUT_BUILD_ARG; do
        command grep -qxF "$(tool_version_var "$tool")" "$WORK/declared" && stale="$stale $tool"
    done
    assert_equals "" "$stale" \
        "containers@${PIN:0:7} takes no version build arg for a TOOLS_WITHOUT_BUILD_ARG tool"
}

# "Not pinned by containers" is allowed per tool, so a broken name mapping would
# route EVERY tool there and pass with no drift. Require a floor of tools that
# actually matched a containers pin — today 11 of 14; MIN_SHARED is well below.
MIN_SHARED="${CONTAINERS_PINS_MIN_SHARED:-5}"
test_enough_tools_were_compared() {
    local tool ver upper shared=0
    while read -r tool ver; do
        upper="$(tool_version_var "$tool")"
        command awk -v k="${upper%_VERSION}" '$1 == k { f = 1 } END { exit !f }' "$WORK/containers" &&
            shared=$((shared + 1))
    done <"$WORK/template"
    assert_true "[ $shared -ge $MIN_SHARED ]" \
        "at least $MIN_SHARED template tools matched a containers pin (got $shared) — fewer means the mapping broke, not that the pin sets diverged"
}

run_test test_containers_pins_are_unambiguous "containers pins each shared tool once"
run_test test_template_pins_match_containers "template pins match containers@pin"
run_test test_no_build_arg_exemptions_still_hold "tools exempt from a build arg still cannot take one"
run_test test_enough_tools_were_compared "enough tools were actually compared"

generate_report
