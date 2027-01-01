#!/usr/bin/env bash
# Print a pinned tool version or artifact sha256 from the repo-baseline pins.
#
# THE SINGLE TOOL-PIN ACCESSOR. The repo-baseline template's core pin files are
# the one source of every shared tool's version and download hash:
#
#   plugins/dev-core/skills/repo-baseline/templates/core/tools.versions  name=X.Y.Z
#   plugins/dev-core/skills/repo-baseline/templates/core/tools.sha256    <tool>-<arch> <hex>
#
# .devcontainer/docker-compose.yml passes the same versions to the image build
# (tests/lint-devcontainer-tool-args.sh), so a reader here gets the same version
# the image ships and the template installs into rendered repos.
#
# Consumers today: rumdl (#1289), lefthook (#1708) and typos (#1674), each in
# .github/workflows/ci.yml and release.yml. Before #1289, CI installed no rumdl at all, so `Markdown lint (.claude/memory/)`
# skipped there and a rumdl bump could break every local pre-push while main
# stayed green. #1226 extends this accessor to the rest of the always-on tools,
# which CI does not install yet. #1270 may move the pin SOURCE to
# containers-db. If so, only the two default paths below change; callers keep
# the same verbs.
#
# Usage:
#   bash bin/baseline-tool-pin.sh version <tool>          e.g. version rumdl
#   bash bin/baseline-tool-pin.sh sha256  <tool>-<arch>   e.g. sha256 rumdl-x86_64
#
# Output: the bare value plus one newline. FAILS LOUD (non-zero, message on
# stderr) on a missing file, a missing or duplicated key, a malformed value, or
# a bad verb.
# An empty answer would degrade a caller to an unpinned or unverified download,
# which is the bug this exists to prevent (CLAUDE.md § Runtime policy). As with
# bin/ruff-version.sh, resolve the value on its own line with `|| exit 1`. An
# inline `$(...)` failure does not abort under `set -e`.
#
# BASELINE_TOOL_VERSIONS / BASELINE_TOOL_SHA256 override the file paths, for tests
# only. bash-3.2 / BSD clean.

set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

BIN_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(command dirname "$BIN_DIR")"
CORE="$PROJECT_ROOT/plugins/dev-core/skills/repo-baseline/templates/core"
VERSIONS_FILE="${BASELINE_TOOL_VERSIONS:-$CORE/tools.versions}"
SHA256_FILE="${BASELINE_TOOL_SHA256:-$CORE/tools.sha256}"

usage() {
    command printf 'usage: baseline-tool-pin.sh {version <tool> | sha256 <tool>-<arch>}\n' >&2
    exit 2
}

[ "$#" -eq 2 ] || usage
verb="$1"
key="$2"
[ -n "$key" ] || usage

require_file() {
    if [ ! -f "$1" ]; then
        command printf 'ERROR: %s not found; cannot resolve the pinned %s.\n' "$1" "$key" >&2
        exit 1
    fi
}

case "$verb" in
    version)
        require_file "$VERSIONS_FILE"
        # Literal key equality, not a regex, so a tool name is never a pattern.
        value="$(command awk -F= -v k="$key" '
            /^[[:space:]]*#/ { next }
            $1 == k { sub(/^[^=]*=/, ""); print }
        ' "$VERSIONS_FILE")"
        src="$VERSIONS_FILE"
        # X.Y.Z with an optional pre-release (conform pins 0.1.0-alpha.33).
        shape='^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$'
        ;;
    sha256)
        require_file "$SHA256_FILE"
        value="$(command awk -v k="$key" '
            /^[[:space:]]*#/ { next }
            $1 == k { print $2 }
        ' "$SHA256_FILE")"
        src="$SHA256_FILE"
        shape='^[0-9a-f]{64}$'
        ;;
    *)
        usage
        ;;
esac

if [ -z "$value" ]; then
    command printf 'ERROR: no %s entry for %s in %s.\n' "$verb" "$key" "$src" >&2
    exit 1
fi

# Both lookups print EVERY matching row, so two rows for one key arrive as two
# lines. Refuse that. Taking the first would silently pick one: a hand bump that
# appends a new `rumdl=` line without deleting the old one would install the
# stale version, and its own sha row would still verify.
case "$value" in
    *$'\n'*)
        command printf 'ERROR: duplicate %s entry for %s in %s.\n' "$verb" "$key" "$src" >&2
        exit 1
        ;;
esac

# A here-string, not a pipe: `grep -q` under pipefail can invert a match (#932).
if ! command grep -qE "$shape" <<<"$value"; then
    command printf 'ERROR: %s for %s in %s is malformed: %s\n' "$verb" "$key" "$src" "$value" >&2
    exit 1
fi

command printf '%s\n' "$value"
