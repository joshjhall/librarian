#!/usr/bin/env bash
# golem-watch.sh — proactively watch for blocked golems (streams feed + pane
# gate channels; Ctrl-C to stop).
#
# Replaces the containers `golem-watch` just recipe so the golem flow runs
# WITHOUT `just`. The PUSH complement to golem-status.sh's PULL surface: it
# streams both gate channels and emits one "<golem> <message>" line on each
# transition into a fresh gate.
#
# Pane channel in the background, feed channel in the foreground; both prefix
# their source so the operator can tell which channel fired. The background pane
# watcher is killed when the foreground feed watcher exits.
#
# Usage: golem-watch.sh [--all]
#   --all  watch every golem on the host, each line tagged with its owner
#          (#1360). The default watches only the golems this orchestrator owns,
#          plus legacy `owner: unknown` ones (marked) — forwarded verbatim to
#          both golem-gate-watch.sh channels, which do the filtering.
set -uo pipefail

all_arg=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --all) all_arg="--all" ;;
        *)
            command echo "golem-watch: unknown argument '$1' (want [--all])" >&2
            exit 2
            ;;
    esac
    shift
done

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
watch="$SCRIPT_DIR/golem-gate-watch.sh"

command echo "Watching for golem permission gates (feed + panes). Ctrl-C to stop." >&2

("$watch" --stream-panes ${all_arg:+"$all_arg"} 2>/dev/null | command sed -u 's/^/[pane] /') &
pane_pid=$!
# `pane_pid` is the backgrounded SUBSHELL wrapper `( watch | sed )`, not the
# `golem-gate-watch.sh` worker running inside its pipeline. Killing only the
# subshell orphans that worker (and the `sed`), leaving the pane watcher alive
# past our exit — the very thing this trap exists to prevent. Reap the pipeline
# CHILDREN first (`pkill -P`), then the subshell itself.
cleanup_pane() {
    command pkill -P "$pane_pid" 2>/dev/null || true
    command kill "$pane_pid" 2>/dev/null || true
}
trap cleanup_pane EXIT INT TERM
"$watch" --stream ${all_arg:+"$all_arg"} 2>/dev/null | command sed -u 's/^/[feed] /'
