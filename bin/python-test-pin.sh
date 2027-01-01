#!/usr/bin/env bash
# Print a pinned version for the Python unit-test harness (#1409).
#
# THE SINGLE READER for the pytest harness's pins, on the bin/ruff-version.sh
# model (#542): a hand-copied parse in each consumer is how pins drift apart.
#
#   pytest, pytest-cov   tests/requirements.txt (`name==X.Y.Z`)
#   uv                   the repo-baseline python slice's uv.toml.tmpl
#                        `required-version = "==X.Y.Z"` — the same pin the
#                        devcontainer image ships (lint-containers-tool-pins.sh)
#
# Consumers: .github/workflows/ci.yml (setup-uv `version:`),
# tests/validate-python-test-pin.sh. tests/validate-pytest.sh needs no version:
# it hands tests/requirements.txt itself to `uv run --with-requirements`.
#
# Output: the bare version plus one newline. FAILS LOUD (non-zero, message on
# stderr) on a missing file, a missing or duplicated pin, or a non-exact pin: an
# empty answer would degrade a caller to a floating install. Resolve it on its
# own line with `|| exit 1`; an inline `$(...)` failure does not abort under -e.
#
# Usage: bash bin/python-test-pin.sh <pytest|pytest-cov|uv> [pin-file]
#   The optional pin-file is for tests. bash-3.2 / BSD clean.

set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

BIN_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(command dirname "$BIN_DIR")"

die() {
    command printf 'ERROR: python-test-pin: %s\n' "$1" >&2
    exit 1
}

[ "$#" -ge 1 ] || die "usage: python-test-pin.sh <pytest|pytest-cov|uv> [pin-file]"
name="$1"

case "$name" in
    pytest | pytest-cov)
        file="${2:-$PROJECT_ROOT/tests/requirements.txt}"
        [ -f "$file" ] || die "$file not found — cannot resolve the $name pin"
        # Exact `name==` at column 0; `pytest` must not match `pytest-cov==`.
        hits="$(command grep -E "^${name}[[:space:]]*==" "$file" || true)"
        ;;
    uv)
        file="${2:-$PROJECT_ROOT/plugins/dev-core/skills/repo-baseline/templates/python/uv.toml.tmpl}"
        [ -f "$file" ] || die "$file not found — cannot resolve the uv pin"
        hits="$(command grep -E '^required-version[[:space:]]*=' "$file" || true)"
        ;;
    *)
        die "unknown pin '$name' (expected pytest, pytest-cov, or uv)"
        ;;
esac

[ -n "$hits" ] || die "no '$name' pin in $file"
count="$(command printf '%s\n' "$hits" | command grep -c .)"
[ "$count" -eq 1 ] || die "$count '$name' pins in $file — exactly one is the source"

# Strip everything through `==`, then any closing quote and trailing text.
version="${hits#*==}"
version="${version%%\"*}"
version="${version%%[[:space:]#]*}"

if ! command printf '%s\n' "$version" | command grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' >/dev/null; then
    die "the '$name' pin in $file is not an exact X.Y.Z: '$version' (a range lets installs drift)"
fi

command printf '%s\n' "$version"
