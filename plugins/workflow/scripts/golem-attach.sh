#!/usr/bin/env bash
# golem-attach.sh — attach to issue N's golem session (worktree or container).
#
# Replaces the containers `golem-attach` just recipe so the golem flow runs
# WITHOUT `just`, on host / bare Linux / inside a devcontainer.
#
# Tries this repo's worktree golem session first (golem_session_for, #1357: the
# name is repo-scoped, `golem-N` alone may be another repo's); else the container golem's
# `claude` session via `docker exec` (clean failure if neither exists).
#
# Config (env-overridable; defaults in config.sh):
#   GOLEM_STATUS_DIR   (.worktrees/.status)
#
# Usage: golem-attach.sh <issue-number>
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./config.sh
. "$SCRIPT_DIR/config.sh" || exit 2

N="${1:-}"
if ! [[ "$N" =~ ^[0-9]+$ ]]; then
    command echo "golem-attach: N must be an issue number, got '$N'" >&2
    exit 2
fi

# The repo-scoped session (#1357): `golem-N` alone may be another repo's golem.
sess="$(golem_session_for "$N")" || sess=""
if [ -n "$sess" ] && tmux has-session -t "=$sess" 2>/dev/null; then
    exec tmux attach -t "=$sess"
fi

root="$(repo_root)"
status_dir="$(golem_join_status_dir "$root")"
shopt -s nullglob
for f in "$status_dir"/*.json; do
    if [ "$(jq -r '.issue // empty' "$f" 2>/dev/null)" = "$N" ]; then
        ctr="$(jq -r '.container // empty' "$f" 2>/dev/null)"
        if [ -n "$ctr" ]; then
            exec docker exec -it "$ctr" tmux attach -t claude
        fi
    fi
done

command echo "golem-attach: no golem-$N tmux session and no container golem for issue $N." >&2
command echo "  Check 'golem-status.sh' for active golems." >&2
exit 1
