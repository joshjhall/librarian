#!/usr/bin/env bash
# tracks — the only writer of the orchestrate plan, tracks.json (#1647).
#
# This wrapper finds the main checkout's status dir and the forge, then runs
# tracks.py. Reference: skills/orchestrate/tracks-cli.md, or `tracks.sh --help`.
#
#   tracks.sh [--status-dir DIR] [--forge gh|glab] [--meta FILE] <subcommand> …
#
# Subcommands: init place advance batch note policy status report
#   rebalance suggest-split suggest-batches batch-scope check-closed
# Exit: 0 done or nothing to do  1 refused, or an issue is open  2 usage  3 plan or runtime problem
#   4 forge problem
#
# Python 3.11+ with no bash twin, by design: a second implementation of the
# placement rules could disagree with the first about where work goes.
# bash-3.2 clean, BSD-clean.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

TRACKS_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./config.sh
. "$TRACKS_DIR/config.sh" || exit 3
# shellcheck source=./forge-platform.sh
. "$TRACKS_DIR/forge-platform.sh"
# For yaml_scalar.
SCRIPT_DIR="$TRACKS_DIR"
# shellcheck source=./ci-wait-platform.sh
. "$TRACKS_DIR/ci-wait-platform.sh"

if ! command -v python3 >/dev/null 2>&1 ||
    ! python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    command echo "tracks: needs python3 >= 3.11 on PATH; nothing was read or written" >&2
    exit 3
fi

# The caller's own --status-dir / --forge come later on the command line and win.
status_dir=""
root="$(repo_root 2>/dev/null || true)"
if [ -n "$root" ]; then
    status_dir="$(golem_join_status_dir "$root")"
else
    case " $* " in
        *" --status-dir"* | *" -h "* | *" --help "*) ;;
        *)
            command echo "tracks: not in a git repository (or git is older than 2.31); pass --status-dir" >&2
            exit 3
            ;;
    esac
fi

# The one check that is red by design on a narrowed CI run (#1329); `report`
# must not call such a PR failing.
TRACKS_MERGE_GATE=""
if [ -n "$root" ]; then
    # --quiet: the hourly report shows stderr.
    tiering="$("${BASH:-bash}" "$TRACKS_DIR/ci-tiering.sh" --checkout "$root" --quiet)" || exit 3
    TRACKS_MERGE_GATE="$(yaml_scalar merge_gate_check /dev/stdin <<<"$tiering" || true)"
fi

export GOLEM_BRANCH_PREFIX TRACKS_MERGE_GATE
exec python3 -I "$TRACKS_DIR/tracks.py" --status-dir "$status_dir" --forge "$(fp_detect)" "$@"
