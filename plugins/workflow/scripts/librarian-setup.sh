#!/usr/bin/env bash
# librarian-setup — detect, recommend and write librarian.toml (#1385).
#
# This wrapper checks the runtime, then runs librarian-setup.py. The conversation with
# the user is skills/setup/SKILL.md. Reference: `librarian-setup.sh --help`.
#
#   librarian-setup.sh detect | plan | apply | forge-commands
#
# It writes the two librarian.toml files and nothing else. It never changes a setting
# on the forge, or a Claude settings file.
#
# It does not source config.sh, unlike its siblings: that exports the defaults, which
# would read here as variables the user had set.
#
# Exit: 0 done  1 the files changed since `plan`  2 usage
#   3 unknown: no python, or the forge did not answer  4 a config it cannot use or edit
#
# Python 3.11+ with no bash twin, like tracks.sh. bash-3.2 clean, BSD-clean.
set -euo pipefail

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! command -v python3 >/dev/null 2>&1 ||
    ! python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    command echo "librarian-setup: needs python3 >= 3.11 on PATH; nothing was read or written." >&2
    command echo "  Without it, write librarian.toml by hand: docs/librarian-config.md" >&2
    exit 3
fi

exec python3 -I "$SCRIPT_DIR/librarian-setup.py" "$@"
