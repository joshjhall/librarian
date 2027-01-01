#!/usr/bin/env bash
# lane — check a finished golem, refill its lane, and watch a tracks run (#1777).
#
# This wrapper resolves the main checkout, the status dir, the forge and the
# merge gate's name, then runs lane.py. Reference:
# skills/orchestrate/lane-cli.md, or `lane.sh <subcommand> --help`.
#
#   lane.sh check N       is golem N finished, and safe to tear down? Read-only
#   lane.sh refill LANE   check the head, and start the lane's next issue once it is torn down
#   lane.sh watch         one line per event of the run
#
# Exit: 0 safe or done  1 no, and nothing was changed  2 usage
#   3 unknown, and nothing was changed (also: GitLab, no python, no plan)
#   4 another orchestrator's golem  5 refill stopped part way; run it again
#
# GitHub only. Python 3.11+ with no bash twin, like tracks.sh.
# bash-3.2 clean, BSD-clean.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
# config.sh exports its DEFAULTS and what librarian.toml sets. golem-launch.sh, a
# child of `refill`, would take them for the operator's settings and freeze them into
# the tmux server (#1125), so they are un-exported again below. An empty variable
# counts as unset, as it does in config.sh.
_exported_before=" "
for _name in $(compgen -e); do
    _exported_before="$_exported_before$_name${!_name:+=set} "
done
# shellcheck source=./config.sh
. "$SCRIPT_DIR/config.sh" || exit 3
# shellcheck source=./forge-platform.sh
. "$SCRIPT_DIR/forge-platform.sh"
# For yaml_scalar.
# shellcheck source=./ci-wait-platform.sh
. "$SCRIPT_DIR/ci-wait-platform.sh"

if ! command -v python3 >/dev/null 2>&1 ||
    ! python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    command echo "lane: needs python3 >= 3.11 on PATH; nothing was read or changed" >&2
    exit 3
fi

# A git hook's GIT_DIR would make git and gh answer for another repository, and
# `check` decides whether a worktree may be deleted.
# shellcheck disable=SC2046 # a word-split list of names, deliberately
unset $(_git_env_scrub_names)

root="$(repo_root)" || {
    command echo "lane: cannot find the main checkout; run this inside the repository" >&2
    exit 3
}
cd "$root"

# The one check that is red by design on a narrowed CI run (#1329).
# --quiet: `watch` is read as a stream of events.
quiet=()
[ "${1:-}" != watch ] || quiet=(--quiet)
tiering="$("${BASH:-bash}" "$SCRIPT_DIR/ci-tiering.sh" --checkout "$root" ${quiet[@]+"${quiet[@]}"})" || exit 3
gate="$(yaml_scalar merge_gate_check /dev/stdin <<<"$tiering" || true)"

for _name in $(compgen -e); do
    case "$_exported_before" in
        *" $_name=set "*) continue ;;
        *" $_name "*) [ -n "${!_name}" ] || continue ;; # empty then, empty now
    esac
    # shellcheck disable=SC2163 # the variable that _name names, deliberately
    export -n "$_name"
done

LANE_ROOT="$root"
LANE_WORKTREE_DIR="$GOLEM_WORKTREE_DIR"
LANE_BRANCH_PREFIX="$GOLEM_BRANCH_PREFIX"
LANE_STATUS_DIR="$(golem_join_status_dir "$root")"
LANE_FORGE="$(fp_detect)"
LANE_GATE="$gate"
export LANE_ROOT LANE_WORKTREE_DIR LANE_BRANCH_PREFIX LANE_STATUS_DIR LANE_FORGE LANE_GATE
exec python3 -I "$SCRIPT_DIR/lane.py" "$@"
