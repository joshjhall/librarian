# shellcheck shell=bash
# Shared fixtures + drivers for the golem-gate-watch test fragments
# (issue #564 — extracted from the 2,077-line tests/golem-gate-watch.sh).
#
# Sourced by tests/golem-gate-watch.sh BEFORE its area fragments under
# tests/gate-watch/. Every driver here is used by two or more fragments.
#
# Each driver runs the REAL script against a throwaway `git init` repo whose
# .worktrees/.status/ holds the fixture feed / status-cache / transcript, and
# reports through a pair of globals (SNAP_RC/SNAP_OUT, LIVE_RC/LIVE_OUT,
# PANES_RC/PANES_OUT) rather than echoing — so the exit code and the output are
# never multiplexed on one stream and the caller need not subshell the helper.
#
# Two invariants to preserve when editing:
#
#   * GOLEM_WORKTREE_DIR / GOLEM_STATUS_DIR are pinned at every invocation site,
#     so an exported value from a live golem session or a project `.envrc` cannot
#     redirect a driver at a REAL feed.
#   * git's hook-exported environment is scrubbed per invocation; inherited, it
#     pins repo_root to the OUTER repo and the fixture is silently ignored (the
#     failure mode root-caused in PR #62).
#
# GATE_WATCH is defined by the entry point before it sources this file.

# shellcheck disable=SC2034  # SNAP_*/LIVE_*/PANES_* are read by the area fragments

# shellcheck source=bin/bounded-run.sh
. "$(cd "$(command dirname "${BASH_SOURCE[0]}")/../.." && command pwd)/bin/bounded-run.sh"

# Orchestrator identity scrub (#1360). Every mode now scopes its output to the
# golems the CALLER owns, keyed on GOLEM_ORCHESTRATOR then CLAUDE_CODE_SESSION_ID
# — and the Claude Code Bash tool exports the latter into every command, so a
# suite run from a session inherits a real id. With an id, a fixture golem that
# has no stamped owner reads `owner: unknown` and gains a ` [owner: unknown]`
# tag, and a driver whose PATH reaches the host's tmux would look up a REAL
# session's owner. Unset here, in the suite shell, rather than per invocation:
# the area fragments run the script directly too (40-stream-dedup,
# 50-prompt-line), and one scrub covers every path. A case that needs an
# identity passes it explicitly on its own `env` line (90-owner-filter).
unset GOLEM_ORCHESTRATOR CLAUDE_CODE_SESSION_ID

# Stream-mode knobs for the two snapshot drivers below (#1090). Both default to
# the snapshot mode, so every pre-#1090 caller is unchanged:
#   GW_MODE   the script's argument string (default --once / --once-panes);
#             e.g. "--stream-panes --emit-existing"
#   GW_POLLS  how many polls a --stream* run gets before the stub `sleep` ends
#             it (default 1: the startup poll only)
# A --stream* loop never exits on its own, so the drivers put _write_poll_stub's
# `sleep` first on PATH (the script resolves SLEEP through PATH, `_bin`) and
# bound the whole run with bounded_run as the backstop against a hang.

# _write_poll_stub <dir> <count-file> — a `sleep` that counts its calls and, on
# the GW_POLLS-th, TERMs its parent (the watcher) instead of sleeping. Every
# earlier call prints `[pollN]` first, N being the poll the loop runs next, so
# one run's output separates startup lines from each later poll's. Builtins
# only: the pane driver runs under a PATH holding nothing but the stubs.
_write_poll_stub() {
    command cat >"$1/sleep" <<STUB
#!/usr/bin/env bash
n=0
read -r n <"$2" 2>/dev/null || n=0
n=\$((n + 1))
printf '%s\n' "\$n" >"$2"
if [ "\$n" -ge "${GW_POLLS:-1}" ]; then
    kill -TERM "\$PPID"
    exit 0
fi
printf '[poll%s]' "\$((n + 1))"
STUB
    command chmod +x "$1/sleep"
}

# _gw_session_prefix <root> — the repo-scoped tmux session prefix (#1357) the
# script derives for a fixture repo: config.sh's own golem_session_name for
# golem 0, minus the 0. Stubs export it as FAKE_SESS_PFX and translate between
# it and the `golem-N` ids their knobs use, so a fixture keeps naming golems by
# id while the script addresses their real, repo-scoped sessions.
_gw_session_prefix() {
    local p
    p="$(. "${GATE_WATCH%/*}/config.sh" && golem_session_name 0 "$1")" || return 1
    command printf '%s\n' "${p%0}"
}

# _pane_rc <function-name> <text> — source the script (the main-guard makes it
# sourceable without running the drive block) in a subshell and call one of its
# prompt-overlay matchers, echoing the function's exit code. The subshell
# isolates the script's `set -uo pipefail` from the harness's `set -euo
# pipefail`, and `|| rc=$?` keeps a rc-1 (non-match) from aborting under set -e.
# _gw_backdate <seconds-ago> <file> — set <file>'s mtime that many seconds ago on
# BOTH userlands. `touch -d @<epoch>` is GNU-only: BSD touch rejects it, prints
# its usage to stderr, and STILL EXITS 0 — so the mtime is silently left alone,
# the age window never elapses, and the gate-watch age assertions read the wrong
# state (#932). BSD wants `-t [[CC]YY]MMDDhhmm[.SS]`, and BSD's own `-A` adjust
# form is rejected by GNU, so neither spelling is portable: probe `touch -d` on a
# scratch file and branch. Mirrors backdate_mtime in
# tests/golem-scripts/90-transcript-liveness.sh.
_gw_backdate() {
    local ago="$1" file="$2" target probe
    target=$(($(command date +%s) - ago))
    probe="$(command mktemp)" || return 1
    if command touch -d "@$target" "$probe" 2>/dev/null; then # lint-allow-gnu-flag: this IS the GNU probe; the else branch is the BSD form
        command rm -f "$probe"
        command touch -d "@$target" "$file" # lint-allow-gnu-flag: reached only when the probe above proved GNU
    else
        command rm -f "$probe"
        command touch -t "$(command date -r "$target" +%Y%m%d%H%M.%S)" "$file"
    fi
}

_pane_rc() {
    local fn="$1" text="$2" rc=0
    (
        source "$GATE_WATCH"
        "$fn" "$text"
    ) >/dev/null 2>&1 || rc=$?
    command echo "$rc"
}

# _pane_rc_sess <fn> <visible-text> <scrollback-text> — like _pane_rc, but with a
# stub tmux on PATH and a SESSION NAME passed as the matcher's second argument,
# so the #1010 scrollback read is exercised.
#
# THE TWO TEXTS MUST DIFFER FOR THIS TO TEST ANYTHING. The real divergence under
# test is that `capture-pane -p` returns only the VISIBLE pane while
# `capture-pane -p -S -N` reaches scrollback — precisely the gap that let a form's
# tab bar go uncaptured. A stub answering both reads with one string could not
# tell a working scrollback read from a matcher that ignores the flag entirely
# and just re-scans the text it was handed: both would pass. So the stub branches
# on `-S` and serves a DIFFERENT string for it. Same reasoning as
# $FAKE_PANE_TEXT_E for the `-e` read (#977), one flag over.
#
# Passing an empty <scrollback-text> makes the stub return nothing for the `-S`
# read, which is how the empty-capture fallback path is reached.
#
# Two caller-set knobs drive the remaining paths:
#   $MQ_STUB_MIN_DEPTH  the stub serves <scrollback-text> only when the DEPTH the
#                       matcher asked for (`-S -N`) is at least this deep, and
#                       nothing otherwise. That is what makes
#                       GOLEM_PANE_SCROLLBACK_LINES observable at all: without it
#                       the stub answers identically at every depth, so a
#                       hardcoded window would pass the override assertions.
#   $MQ_STUB_NO_TMUX    omit the stub entirely and run with a PATH that has no
#                       tmux, exercising the headless fallback.
#   $MQ_STUB_SESSION    the session name that OWNS the canned text; the stub
#                       returns nothing for any other `-t`. Default golem-9,
#                       which is the session _pane_rc_sess passes. Set it to
#                       something else to assert that the matcher forwards the
#                       session it was GIVEN rather than one it assumed.
_pane_rc_sess() {
    local fn="$1" text="$2" wide="$3" rc=0
    local tmp stub_bin real_bash
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    stub_bin="$tmp/stub-bin"
    command mkdir -p "$stub_bin"
    real_bash="$(command -v bash)"
    command ln -s "$real_bash" "$stub_bin/bash"
    command cat >"$stub_bin/tmux" <<'TMUX_STUB'
#!/usr/bin/env bash
case "$1" in
    capture-pane)
        _want_s=""
        _depth=""
        _want_t=""
        _target=""
        for _a in "$@"; do
            if [ -n "$_want_s" ] && [ -z "$_depth" ]; then
                # The argument right after `-S` is the depth, as `-N`.
                _depth="${_a#-}"
            fi
            if [ -n "$_want_t" ] && [ -z "$_target" ]; then
                _target="$_a"
            fi
            [ "$_a" = "-S" ] && _want_s=1
            [ "$_a" = "-t" ] && _want_t=1
        done
        # Honor `-t`: the scrollback text belongs to ONE session, and asking any
        # other session for it yields nothing. Without this the stub answers
        # identically whatever `-t` it is handed, so a matcher that forwarded the
        # WRONG session — a hardcoded literal, an off-by-one in a multi-session
        # loop — would pass every assertion. $MQ_STUB_SESSION names the session
        # that owns the text (default golem-9).
        # The target arrives in the exact pane form `=name:` (#1417); a bare
        # name would prefix-match a sibling on real tmux, so it gets nothing.
        if [ "$_target" != "=${MQ_STUB_SESSION:-golem-9}:" ]; then
            exit 0
        fi
        # Reject a malformed `-S` depth the way real tmux does. The matcher
        # builds that argument by concatenating `-` with the knob, so a
        # non-numeric or `-`-leading value yields `--5` / `-abc`, which tmux
        # rejects. A stub that accepted anything could not tell a validated knob
        # from an unvalidated one — both would serve the text and pass.
        if [ -n "$_want_s" ] && [ -n "$_depth" ]; then
            case "$_depth" in
                '' | *[!0-9]*) exit 1 ;;
            esac
            # Depth 0 is the OTHER malformed-knob shape, and it fails differently
            # from a non-numeric one: `-S -0` is syntactically valid, so tmux
            # accepts it and returns just the VISIBLE pane (measured on tmux in
            # this image). Modelling it as an error would be wrong; modelling it
            # as a normal deep read — which the stub did until #1010 review cycle
            # 2 — left the validation's `| 0` arm untestable, since the fixture
            # came back either way. Serve the visible text instead, which is what
            # a real 0-depth read yields.
            if [ "$_depth" = "0" ]; then
                command printf '%s\n' "${FAKE_PANE_TEXT:-}"
                exit 0
            fi
        fi
        if [ -n "$_want_s" ]; then
            # Depth-aware: below $MQ_STUB_MIN_DEPTH the scrollback is "not
            # reached" and the stub returns nothing, so the matcher takes its
            # fallback. Unset, every depth serves the text.
            if [ -n "${MQ_STUB_MIN_DEPTH:-}" ] \
                && [ "${_depth:-0}" -lt "$MQ_STUB_MIN_DEPTH" ] 2>/dev/null; then
                exit 0
            fi
            command printf '%s\n' "${FAKE_PANE_TEXT_S-}"
            exit 0
        fi
        command printf '%s\n' "${FAKE_PANE_TEXT:-}"
        ;;
    *) exit 0 ;;
esac
TMUX_STUB
    command chmod +x "$stub_bin/tmux"
    # $MQ_STUB_NO_TMUX: drop the stub so `command -v tmux` fails, which is the
    # headless host. The PATH stays hermetic either way.
    [ -n "${MQ_STUB_NO_TMUX:-}" ] && command rm -f "$stub_bin/tmux"
    # -uBASH_ENV: the devcontainer's /etc/bash_env resets $PATH for every
    # non-interactive bash, which would undo the hermetic PATH.
    (
        /usr/bin/env -uBASH_ENV PATH="$stub_bin" \
            FAKE_PANE_TEXT="$text" FAKE_PANE_TEXT_S="$wide" \
            MQ_STUB_MIN_DEPTH="${MQ_STUB_MIN_DEPTH:-}" \
            MQ_STUB_SESSION="${MQ_STUB_SESSION:-golem-9}" \
            GOLEM_PANE_SCROLLBACK_LINES="${GOLEM_PANE_SCROLLBACK_LINES:-}" \
            "$real_bash" -c '
                source "$1"
                "$2" "$3" golem-9
            ' _ "$GATE_WATCH" "$fn" "$text"
    ) >/dev/null 2>&1 || rc=$?
    command echo "$rc"
}

# _stamp_feed_traces <status-dir> <feed-line>... — for every distinct `golem`
# value appearing in the given feed lines, drop a `<golem>.json` status-cache file
# in <status-dir>. This gives each fixture golem a live TRACE so the #446 ghost
# filter (feed_snapshot_live -> golem_has_live_trace) keeps it: these feed-
# semantics tests assert TTL / event-kind / orphan-drop behavior, NOT the ghost
# filter, so their golems must look live (as a real gated golem does — its cache
# file exists) or the ghost filter would drop every one of them and mask the
# semantics under test. The `golem-?` orphan sentinel is intentionally NOT stamped
# (it is dropped by feed_snapshot before the trace check, and #323's orphan test
# asserts exactly that). Parses the id with grep/sed (jq may be stubbed off in the
# no-jq helper), tolerant of absent/misshaped lines.
_stamp_feed_traces() {
    local status_dir="$1" line g
    shift
    for line in "$@"; do
        g="$(command printf '%s\n' "$line" |
            command grep -oE '"golem"[[:space:]]*:[[:space:]]*"[^"]*"' |
            command sed -E 's/.*"([^"]*)"$/\1/' | command head -n1)"
        case "$g" in
            '' | 'golem-?') continue ;;
        esac
        command printf '{"golem":"%s"}\n' "$g" >"$status_dir/$g.json"
    done
}

# Run the real script `--once` against a throwaway git repo whose
# .worktrees/.status/feed.jsonl holds the given lines. Args: $1 = TTL seconds,
# remaining args = feed.jsonl lines. Sets two globals — SNAP_RC (exit code) and
# SNAP_OUT (stdout) — rather than echoing them, so the exit code and output are
# never multiplexed on one stream and the caller need not subshell the helper.
# GOLEM_WORKTREE_DIR/GOLEM_STATUS_DIR are pinned so an inherited value cannot
# redirect the feed path away from the temp repo. Each fixture golem is given a
# status-cache trace (see _stamp_feed_traces) so the #446 ghost filter keeps it.
# GW_ABS_STATUS=1 moves the feed to an ABSOLUTE status dir (<tmp>/abs-status) and
# passes that absolute path as GOLEM_STATUS_DIR, so a resolver that joins the
# root onto it reads an empty feed (#1188). Unset, the relative default is kept.
SNAP_RC=0
SNAP_OUT=""
_run_once_snapshot() {
    local ttl="$1"
    shift
    local tmp
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # PHYSICAL path: macOS $TMPDIR is under /var, a symlink to /private/var, so
    # `mktemp -d` yields /var/... while the scripts under test resolve the same
    # dir to /private/var/... Any prefix match or slug derived from it then
    # disagrees — here the transcript slug (built from the ABSOLUTE
    # worktree path) is computed from $tmp, so the fixture landed at a slug the
    # subprocess never looks up and the transcript tier silently missed (#932).
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064  # expand $tmp now, at trap-registration time
    trap "command rm -rf '$tmp'" RETURN

    # Scrub git's hook-exported environment: when this suite runs from a
    # `git push` pre-push hook, git exports GIT_DIR / GIT_INDEX_FILE / etc. into
    # the environment. Inherited, they pin every `git` call (and the gate-watch
    # script's repo_root) to the OUTER repo, so `git init`/repo_root ignore $tmp
    # and the snapshot reads an empty feed — the assertions then fail only under
    # a real push (not standalone). Unset them so the temp repo is hermetic.
    local git_scrub=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
        GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

    /usr/bin/env "${git_scrub[@]/#/-u}" \
        git -C "${tmp:?}" init -q 2>/dev/null || return 1
    local status_env=.worktrees/.status status_path="$tmp/.worktrees/.status"
    if [ "${GW_ABS_STATUS:-}" = "1" ]; then
        status_path="$tmp/abs-status"
        status_env="$status_path"
    fi
    command mkdir -p "$status_path"
    # `__LOCAL_REPO__` in a fixture line becomes this sandbox repo's own
    # golem_repo_id (#1527): the key gate-watch prints a golem bare under. Derived
    # by the production constructor in a scrubbed child, never re-implemented.
    local local_repo="" line
    case "$*" in
        *__LOCAL_REPO__*)
            local_repo="$(/usr/bin/env "${git_scrub[@]/#/-u}" -uBASH_ENV \
                bash -c 'cd "${1:?}" && . "$2" && golem_repo_id' _ \
                "$tmp" "${GATE_WATCH%/*}/config.sh" 2>/dev/null)" || return 1
            [ -n "$local_repo" ] || return 1
            ;;
    esac
    for line in "$@"; do
        command printf '%s\n' "${line//__LOCAL_REPO__/$local_repo}"
    done >"$status_path/feed.jsonl"
    _stamp_feed_traces "$status_path" "$@"

    # Run with cwd inside the temp repo (the script resolves its status dir from
    # the repo root). `&& SNAP_RC=0 || SNAP_RC=$?` records the real exit code
    # without tripping `set -e`; stdout goes to a file so it is read back
    # verbatim rather than mixed with the exit code.
    local mode_args
    read -r -a mode_args <<<"${GW_MODE:---once}"
    command mkdir -p "$tmp/stub-bin"
    _write_poll_stub "$tmp/stub-bin" "$tmp/polls"
    # -uBASH_ENV: the devcontainer's /etc/bash_env resets $PATH for every
    # non-interactive bash, which would drop the stub `sleep` (#1090).
    SNAP_RC=0
    (
        cd "$tmp" &&
            bounded_run 30 /usr/bin/env "${git_scrub[@]/#/-u}" -uBASH_ENV \
                PATH="$tmp/stub-bin:$PATH" \
                GOLEM_BLOCK_TTL="$ttl" GOLEM_WORKTREE_DIR=.worktrees \
                GOLEM_STATUS_DIR="$status_env" \
                bash "$GATE_WATCH" "${mode_args[@]}"
    ) >"$tmp/out" 2>/dev/null && SNAP_RC=0 || SNAP_RC=$?
    SNAP_OUT="$(command cat "$tmp/out")"
}

# As _run_once_snapshot, but runs the script with `jq` stubbed OFF $PATH so the
# `command -v jq >/dev/null 2>&1 || return 0` guard in feed_snapshot() fires.
# The script reaches coreutils via absolute /usr/bin/* paths, so a hermetic PATH
# (bash itself, the script's `bash` invoker, and git) is enough — only `jq` and
# `command -v jq` resolve through PATH in the feed-snapshot path. Sets SNAP_RC
# and SNAP_OUT like its sibling.
_run_once_snapshot_no_jq() {
    local ttl="$1"
    shift
    local tmp
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064  # expand $tmp now, at trap-registration time
    trap "command rm -rf '$tmp'" RETURN

    local git_scrub=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
        GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

    /usr/bin/env "${git_scrub[@]/#/-u}" \
        git -C "${tmp:?}" init -q 2>/dev/null || return 1
    command mkdir -p "$tmp/.worktrees/.status"
    local line
    for line in "$@"; do
        command printf '%s\n' "$line"
    done >"$tmp/.worktrees/.status/feed.jsonl"
    _stamp_feed_traces "$tmp/.worktrees/.status" "$@"

    # A PATH dir holding only `bash` (the script's interpreter, also re-invoked
    # via `bash "$GATE_WATCH"`) and `git` (without it no root resolves, and the run
    # never reaches the jq guard), deliberately WITHOUT a `jq` symlink, so
    # `command -v jq` fails inside the script. Resolve the real bash so the stub
    # works even if the harness was launched via an absolute path.
    local stub_bin real_bash
    stub_bin="$tmp/stub-bin"
    command mkdir -p "$stub_bin"
    real_bash="$(command -v bash)"
    command ln -s "$real_bash" "$stub_bin/bash"
    command ln -s "$(command -v git)" "$stub_bin/git"

    # BASH_ENV is sourced by every non-interactive bash before it runs; some
    # environments (e.g. this devcontainer's /etc/bash_env) RESET $PATH there,
    # which would silently undo the jq-free PATH and defeat the stub. Unset it
    # for the child so the pinned PATH actually reaches feed_snapshot().
    SNAP_RC=0
    (
        cd "$tmp" &&
            /usr/bin/env "${git_scrub[@]/#/-u}" -uBASH_ENV \
                PATH="$stub_bin" \
                GOLEM_BLOCK_TTL="$ttl" GOLEM_WORKTREE_DIR=.worktrees \
                GOLEM_STATUS_DIR=.worktrees/.status \
                "$real_bash" "$GATE_WATCH" --once
    ) >"$tmp/out" 2>/dev/null && SNAP_RC=0 || SNAP_RC=$?
    SNAP_OUT="$(command cat "$tmp/out")"
}

# Liveness sweep (#38): run the real script `--once-liveness` against a throwaway
# repo. Args: $1 = stall threshold (sec), $2 = age of the planted status file in
# seconds ago (0 = now), remaining args = optional feed.jsonl lines. The age is
# applied as the status file's mtime via `touch -d` so the liveness proxy reads
# a deterministic last-activity regardless of wall-clock. Sets LIVE_RC/LIVE_OUT.
LIVE_RC=0
LIVE_OUT=""
_run_liveness_snapshot() {
    local stall="$1" age_secs="$2"
    shift 2
    local tmp
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN

    local git_scrub=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
        GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

    /usr/bin/env "${git_scrub[@]/#/-u}" \
        git -C "${tmp:?}" init -q 2>/dev/null || return 1
    command mkdir -p "$tmp/.worktrees/.status"
    # A single golem-7 status-cache file is the activity proxy. Backdate its
    # mtime so age = $age_secs deterministically.
    command printf '%s\n' '{"golem":"golem-7","issue":7,"phase":"impl"}' \
        >"$tmp/.worktrees/.status/golem-7.json"
    _gw_backdate "$((age_secs))" \
        "$tmp/.worktrees/.status/golem-7.json"
    if [ "$#" -gt 0 ]; then
        local line
        for line in "$@"; do
            command printf '%s\n' "$line"
        done >"$tmp/.worktrees/.status/feed.jsonl"
    fi

    # Hermetic PATH with a fake tmux whose `ls` prints nothing, so ONLY the
    # planted golem-7 status file seeds the sweep and a real host `golem-*` tmux
    # session cannot leak in (#436). Without this, running the suite during
    # active orchestration lets a live golem's pane be scraped as `working`,
    # overriding the mtime "process up" heartbeat these tests assert on and
    # failing the pre-push hook. Mirrors the stub in _run_liveness_snapshot_tmux;
    # the mtime-path tests want NO session (so `has-session` fails, `capture-pane`
    # is empty) — the sweep then falls through to the reworded mtime heartbeat.
    local stub_bin real_bash real_git real_jq
    stub_bin="$tmp/stub-bin"
    command mkdir -p "$stub_bin"
    real_bash="$(command -v bash)"
    real_git="$(command -v git)"
    command ln -s "$real_bash" "$stub_bin/bash"
    command ln -s "$real_git" "$stub_bin/git"
    # jq symlinked through when present: the gate-detection path (feed parsing)
    # needs it, and these tests skip themselves when jq is absent. Unlike the
    # _tmux sibling (whose tests never touch the feed), this helper's callers do.
    real_jq="$(command -v jq || true)"
    [ -n "$real_jq" ] && command ln -s "$real_jq" "$stub_bin/jq"
    command cat >"$stub_bin/tmux" <<'TMUX_STUB'
#!/usr/bin/env bash
case "$1" in
    ls) exit 0 ;;
    has-session) exit 1 ;;
    capture-pane) exit 0 ;;
    *) exit 0 ;;
esac
TMUX_STUB
    command chmod +x "$stub_bin/tmux"

    # -uBASH_ENV: the devcontainer's /etc/bash_env resets $PATH for every
    # non-interactive bash, which would undo the hermetic PATH (same guard as the
    # jq / tmux-pane stubs).
    LIVE_RC=0
    (
        cd "$tmp" &&
            /usr/bin/env "${git_scrub[@]/#/-u}" -uBASH_ENV \
                PATH="$stub_bin" \
                GOLEM_STALL_THRESHOLD="$stall" GOLEM_BLOCK_TTL=3600 \
                GOLEM_WORKTREE_DIR=.worktrees \
                GOLEM_STATUS_DIR=.worktrees/.status \
                "$real_bash" "$GATE_WATCH" --once-liveness
    ) >"$tmp/out" 2>/dev/null && LIVE_RC=0 || LIVE_RC=$?
    LIVE_OUT="$(command cat "$tmp/out")"
}

# Liveness pane wiring (#229/#247): as _run_liveness_snapshot, but stubs `tmux`
# ON $PATH with a fake that answers `has-session` (success) and `capture-pane`
# (canned pane text) so the real `--once-liveness` drives the tmux-pane branch of
# liveness_snapshot() end-to-end — the `case "$pclass" in working) … idle) …`
# dispatch, its emitted strings, and the pane-read-vs-mtime precedence. The
# sibling helpers only reach the mtime heartbeat (no tmux session under test);
# test_pane_liveness_class exercises the classifier in isolation but never the
# wiring. Args: $1 = stall threshold (sec), $2 = status-file age (sec ago),
# $3 = the pane text the fake `tmux capture-pane` prints. Sets LIVE_RC/LIVE_OUT.
#
# PATH-stub precedent is _run_once_snapshot_no_jq above (it stubs jq OFF PATH).
# Here the stub PATH must carry the tools the liveness path resolves via PATH:
# `bash` (the script's interpreter, re-invoked as `bash "$GATE_WATCH"`), `git`
# (repo_root() in config.sh calls `command git rev-parse` — an unreachable git
# makes repo_root empty and liveness_snapshot returns early with no output), and
# our fake `tmux`. Everything else is reached via absolute /usr/bin/* in the
# script, so this hermetic trio is sufficient. The fake `tmux ls` prints nothing,
# so only the planted golem-7 status file seeds the sweep — a real host golem
# session cannot leak in (guards the host-leak failure mode of the mtime path).
_run_liveness_snapshot_tmux() {
    local stall="$1" age_secs="$2" pane_text="$3"
    local tmp
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN

    local git_scrub=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
        GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

    /usr/bin/env "${git_scrub[@]/#/-u}" \
        git -C "${tmp:?}" init -q 2>/dev/null || return 1
    command mkdir -p "$tmp/.worktrees/.status"
    # golem-7 status cache is the activity proxy that discovers golem-7 into the
    # sweep; backdate its mtime so age = $age_secs deterministically.
    command printf '%s\n' '{"golem":"golem-7","issue":7,"phase":"impl"}' \
        >"$tmp/.worktrees/.status/golem-7.json"
    _gw_backdate "$((age_secs))" \
        "$tmp/.worktrees/.status/golem-7.json"

    # Hermetic PATH: real bash + real git symlinks, plus a fake tmux script.
    local stub_bin real_bash real_git
    stub_bin="$tmp/stub-bin"
    command mkdir -p "$stub_bin"
    real_bash="$(command -v bash)"
    real_git="$(command -v git)"
    command ln -s "$real_bash" "$stub_bin/bash"
    command ln -s "$real_git" "$stub_bin/git"

    # Fake tmux: `ls` -> nothing (only the status file seeds the sweep);
    # `has-session` -> success; `capture-pane` -> the canned pane text from
    # $FAKE_PANE_TEXT; anything else -> success no-op. Kept bash-3.2 clean.
    #
    # `capture-pane` answers the ESCAPE-PRESERVING read (`-e`, #977's
    # pane_prompt_line_class) from $FAKE_PANE_TEXT_E and every other read from
    # $FAKE_PANE_TEXT — the same split _run_panes_snapshot_tmux uses, and needed
    # here for the same reason: liveness_snapshot()'s idle arm also annotates, so
    # without the split no fixture routed through this driver could carry a dim
    # run and the `suggestion` branch would be structurally unreachable — which is
    # exactly the coverage gap the #977 review caught. $FAKE_PANE_TEXT_E is
    # optional (caller-set via $LIVE_PANE_TEXT_E); unset, `-e` falls back to
    # $FAKE_PANE_TEXT, so every pre-#977 caller is unaffected.
    command cat >"$stub_bin/tmux" <<'TMUX_STUB'
#!/usr/bin/env bash
case "$1" in
    ls) exit 0 ;;
    has-session) exit 0 ;;
    capture-pane)
        for _a in "$@"; do
            if [ "$_a" = "-e" ]; then
                command printf '%s\n' "${FAKE_PANE_TEXT_E-${FAKE_PANE_TEXT:-}}"
                exit 0
            fi
        done
        command printf '%s\n' "${FAKE_PANE_TEXT:-}"
        ;;
    *) exit 0 ;;
esac
TMUX_STUB
    command chmod +x "$stub_bin/tmux"

    # -uBASH_ENV: the devcontainer's /etc/bash_env resets $PATH for every
    # non-interactive bash, which would undo the hermetic PATH (same guard as the
    # jq stub). FAKE_PANE_TEXT is read by the fake tmux above.
    LIVE_RC=0
    (
        cd "$tmp" &&
            /usr/bin/env "${git_scrub[@]/#/-u}" -uBASH_ENV \
                PATH="$stub_bin" \
                FAKE_PANE_TEXT="$pane_text" \
                FAKE_PANE_TEXT_E="${LIVE_PANE_TEXT_E-$pane_text}" \
                GOLEM_STALL_THRESHOLD="$stall" GOLEM_BLOCK_TTL=3600 \
                GOLEM_WORKTREE_DIR=.worktrees \
                GOLEM_STATUS_DIR=.worktrees/.status \
                "$real_bash" "$GATE_WATCH" --once-liveness
    ) >"$tmp/out" 2>/dev/null && LIVE_RC=0 || LIVE_RC=$?
    LIVE_OUT="$(command cat "$tmp/out")"
}

# Liveness transcript wiring (#248): drive the TRANSCRIPT tier of
# liveness_snapshot() end to end. Like _run_liveness_snapshot (the mtime helper),
# the fake `tmux` answers `has-session` -> FAIL, so the pane branch is skipped
# entirely (this is exactly the headless golem the transcript tier targets) and
# the sweep reaches golem-transcript-liveness.sh. A transcript is planted under a
# fake CLAUDE_PROJECTS_DIR keyed to golem-7's worktree slug — the same
# `<abs-worktree>` with `/`+`.` -> `-` mapping golem-transcript-liveness.sh (and
# golem-token-scrape.sh) resolve — so the real subprocess reads it. The golem-7
# status file is still planted, so a MISSING transcript naturally falls through to
# the mtime heartbeat (the fall-through case). Args: $1 = stall threshold (sec),
# $2 = status-file age (sec ago), $3 = transcript body (newline-joined *.jsonl
# lines; EMPTY plants no transcript so the tier misses and mtime wins). Sets
# LIVE_RC / LIVE_OUT.
# $4 (optional, #949) = background-work registry body for golem-7. Planted at
# <status_dir>/golem-7.work.jsonl, which is where golem-work.sh resolves it for
# the sweep's worktree, so the transcript tier's registry lookup finds it. Empty
# or absent plants no registry — the "nothing registered" control.
_run_liveness_snapshot_transcript() {
    local stall="$1" age_secs="$2" transcript="$3" registry="${4:-}"
    local tmp
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN

    local git_scrub=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
        GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

    /usr/bin/env "${git_scrub[@]/#/-u}" \
        git -C "${tmp:?}" init -q 2>/dev/null || return 1
    command mkdir -p "$tmp/.worktrees/.status"
    # golem-7 status cache is the mtime activity proxy (the fall-through target);
    # backdate its mtime so age = $age_secs deterministically.
    command printf '%s\n' '{"golem":"golem-7","issue":7,"phase":"impl"}' \
        >"$tmp/.worktrees/.status/golem-7.json"
    _gw_backdate "$((age_secs))" \
        "$tmp/.worktrees/.status/golem-7.json"

    # Plant the transcript under a fake CLAUDE_PROJECTS_DIR at the slug the real
    # subprocess will compute for golem-7's worktree ($tmp/.worktrees/issue-7,
    # already absolute → abs == worktree). Slug maps every character but an ASCII
    # letter or digit to `-`, as transcript-dir.sh does (no cut for a long name). An empty body plants nothing (missing-transcript case).
    local fake_projects wt slug
    fake_projects="$tmp/claude-projects"
    wt="$tmp/.worktrees/issue-7"
    slug="${wt//[!a-zA-Z0-9]/-}"
    if [ -n "$transcript" ]; then
        command mkdir -p "$fake_projects/$slug"
        command printf '%s\n' "$transcript" >"$fake_projects/$slug/session.jsonl"
        # A just-written transcript is itself "recent activity", which the #1203
        # gate (GOLEM_IDLE_ACTIVITY_WINDOW, default 120s) reads as NOT idle. Age it
        # past the window so the idle cases model a genuinely idle golem;
        # LIVE_TRANSCRIPT_FRESH=1 keeps it fresh for the cases that pin the gate.
        if [ "${LIVE_TRANSCRIPT_FRESH:-0}" != 1 ]; then
            _gw_backdate 600 "$fake_projects/$slug/session.jsonl"
        fi
    fi

    # Background-work registry fixture (#949). Two things here are load-bearing:
    #
    #  1. A REAL linked worktree, not a mkdir-ed path. The registry lookup derives
    #     both the golem id and the status dir from the subject via `git rev-parse
    #     --git-common-dir`, which only answers correctly from a genuine worktree.
    #     A mkdir-ed $wt reads an empty registry, which reads as "nothing open" —
    #     so the test would pass while exercising nothing. It is built only when a
    #     registry is requested, so every pre-existing caller is byte-unchanged.
    #  2. The registry is planted in the SAME status dir the sweep reads, since
    #     that is where a real golem's writer would have put it.
    if [ -n "$registry" ]; then
        /usr/bin/env "${git_scrub[@]/#/-u}" \
            git -C "${tmp:?}" config user.email "test@example.com" 2>/dev/null
        /usr/bin/env "${git_scrub[@]/#/-u}" \
            git -C "${tmp:?}" config user.name "Test" 2>/dev/null
        command printf 'seed\n' >"$tmp/seed.txt"
        /usr/bin/env "${git_scrub[@]/#/-u}" \
            git -C "${tmp:?}" add seed.txt 2>/dev/null
        /usr/bin/env "${git_scrub[@]/#/-u}" \
            git -C "${tmp:?}" -c commit.gpgsign=false commit -qm seed 2>/dev/null || return 1
        /usr/bin/env "${git_scrub[@]/#/-u}" \
            git -C "${tmp:?}" worktree add -q "$wt" -b issue-7 >/dev/null 2>&1 || return 1
        command printf '%s\n' "$registry" >"$tmp/.worktrees/.status/golem-7.work.jsonl"
    fi

    # Hermetic PATH: real bash + git + jq symlinks (the transcript script needs
    # jq), plus a fake tmux whose `ls` prints nothing and `has-session` FAILS so
    # the pane branch is skipped and the sweep reaches the transcript tier.
    local stub_bin real_bash real_git real_jq
    stub_bin="$tmp/stub-bin"
    command mkdir -p "$stub_bin"
    real_bash="$(command -v bash)"
    real_git="$(command -v git)"
    command ln -s "$real_bash" "$stub_bin/bash"
    command ln -s "$real_git" "$stub_bin/git"
    real_jq="$(command -v jq || true)"
    [ -n "$real_jq" ] && command ln -s "$real_jq" "$stub_bin/jq"
    command cat >"$stub_bin/tmux" <<'TMUX_STUB'
#!/usr/bin/env bash
case "$1" in
    ls) exit 0 ;;
    has-session) exit 1 ;;
    capture-pane) exit 0 ;;
    *) exit 0 ;;
esac
TMUX_STUB
    command chmod +x "$stub_bin/tmux"

    # -uBASH_ENV as in the sibling helpers. CLAUDE_PROJECTS_DIR points the
    # transcript script at the planted fixture.
    LIVE_RC=0
    (
        cd "$tmp" &&
            /usr/bin/env "${git_scrub[@]/#/-u}" -uBASH_ENV \
                PATH="$stub_bin" \
                CLAUDE_PROJECTS_DIR="$fake_projects" \
                GOLEM_STALL_THRESHOLD="$stall" GOLEM_BLOCK_TTL=3600 \
                GOLEM_WORKTREE_DIR=.worktrees \
                GOLEM_STATUS_DIR=.worktrees/.status \
                "$real_bash" "$GATE_WATCH" --once-liveness
    ) >"$tmp/out" 2>/dev/null && LIVE_RC=0 || LIVE_RC=$?
    LIVE_OUT="$(command cat "$tmp/out")"
}

# pane_liveness_class (#229): source the script (main-guard makes it sourceable)
# in a subshell and echo the class the classifier prints for a pane sample.
_pane_class() {
    local text="$1"
    (
        source "$GATE_WATCH"
        pane_liveness_class "$text"
    ) 2>/dev/null
}

# End-to-end pane dispatch (#257): drive the REAL panes_snapshot() through a
# `--once-panes` invocation with a stubbed tmux on PATH, so the actual if/elif
# ORDER (plan-gate -> generic gate -> fork) and the exact emitted label strings
# are pinned — not just the isolated matcher functions (the tests above). Mirrors
# _run_liveness_snapshot_tmux. The fake tmux reports one live golem-9 session and
# returns $FAKE_PANE_TEXT for capture-pane. Sets PANES_OUT / PANES_RC.
#
# Optional $PANE_TEXT_E (caller-set, exported into the stub as
# $FAKE_PANE_TEXT_E) supplies a DIFFERENT pane text for the escape-preserving
# `-e` read that #977's classifier makes. Unset, it defaults to the same text,
# so existing callers behave exactly as before.
#
# Optional $TMUX_LS overrides the session list (default one `golem-9`), and
# $PANE_TEXT_S_SESSION names which of them owns the scrollback text — together
# they let a test run panes_snapshot over TWO live sessions and assert that only
# the one whose scrollback holds the bar is labelled a form.
#
# Optional $PANE_TEXT_S does the same for the wider `-S` SCROLLBACK read that
# #1010's multi-question glyph scan makes — the read whose whole point is that it
# returns text the visible capture does not have. Unset, it likewise falls back
# to the same text, so every pre-#1010 caller is unaffected.
_run_panes_snapshot_tmux() {
    local pane_text="$1"
    local tmp stub_bin real_bash
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    stub_bin="$tmp/stub-bin"
    command mkdir -p "$stub_bin"
    real_bash="$(command -v bash)"
    command ln -s "$real_bash" "$stub_bin/bash"
    # A real repo with git on PATH: the script lists only THIS repo's sessions,
    # which needs repo_root (#1357).
    local git_scrub=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
        GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)
    command ln -s "$(command -v git)" "$stub_bin/git"
    /usr/bin/env "${git_scrub[@]/#/-u}" git -C "${tmp:?}" init -q 2>/dev/null || return 1
    # Fake tmux: `ls` -> one live golem session; `capture-pane` -> the canned
    # pane text; anything else -> success no-op. Kept bash-3.2 clean.
    #
    # `capture-pane` answers the ESCAPE-PRESERVING read (`-e`, #977's
    # pane_prompt_line_class) from $FAKE_PANE_TEXT_E and every other read from
    # $FAKE_PANE_TEXT. The split is what makes the distinction TESTABLE: the real
    # divergence under test is that `-p` STRIPS the SGR run while `-p -e` keeps
    # it, so a stub returning one string for both could not tell a passing
    # classifier from one that ignores the flag entirely. $FAKE_PANE_TEXT_E is
    # optional — unset, `-e` falls back to $FAKE_PANE_TEXT, so every pre-#977
    # caller is unaffected.
    command cat >"$stub_bin/tmux" <<'TMUX_STUB'
#!/usr/bin/env bash
case "$1" in
    # `golem-N:` lines become this repo's scoped sessions (#1357).
    ls)
        command printf '%s\n' "${FAKE_TMUX_LS:-golem-9: 1 windows}" | while IFS= read -r _l; do
            command printf '%s%s\n' "${FAKE_SESS_PFX:-golem-}" "${_l#golem-}"
        done
        ;;
    capture-pane)
        _want_t=""
        _target=""
        for _a in "$@"; do
            if [ -n "$_want_t" ] && [ -z "$_target" ]; then
                _target="$_a"
            fi
            [ "$_a" = "-t" ] && _want_t=1
        done
        for _a in "$@"; do
            if [ "$_a" = "-e" ]; then
                command printf '%s\n' "${FAKE_PANE_TEXT_E-${FAKE_PANE_TEXT:-}}"
                exit 0
            fi
            if [ "$_a" = "-S" ]; then
                # Scrollback belongs to ONE session ($FAKE_PANE_TEXT_S_SESSION,
                # default golem-9). Any other session's wide read comes back
                # empty, so panes_snapshot's loop is pinned to forward the
                # session it is iterating rather than a stale or hardcoded one —
                # which a single-session harness could never catch (#1010
                # review cycle 2).
                # The target is the exact pane form `=name:` (#1417).
                _s_id="${FAKE_PANE_TEXT_S_SESSION:-golem-9}"
                if [ "$_target" != "=${FAKE_SESS_PFX:-golem-}${_s_id#golem-}:" ]; then
                    exit 0
                fi
                command printf '%s\n' "${FAKE_PANE_TEXT_S-${FAKE_PANE_TEXT:-}}"
                exit 0
            fi
        done
        command printf '%s\n' "${FAKE_PANE_TEXT:-}"
        ;;
    *) exit 0 ;;
esac
TMUX_STUB
    command chmod +x "$stub_bin/tmux"
    # -uBASH_ENV: the devcontainer's /etc/bash_env resets $PATH for every
    # non-interactive bash, which would undo the hermetic PATH.
    local mode_args
    read -r -a mode_args <<<"${GW_MODE:---once-panes}"
    _write_poll_stub "$stub_bin" "$tmp/polls"
    PANES_RC=0
    (
        cd "$tmp" &&
            bounded_run 30 /usr/bin/env "${git_scrub[@]/#/-u}" -uBASH_ENV PATH="$stub_bin" \
                FAKE_SESS_PFX="$(_gw_session_prefix "$tmp")" \
                FAKE_PANE_TEXT="$pane_text" \
                FAKE_PANE_TEXT_E="${PANE_TEXT_E-$pane_text}" \
                FAKE_PANE_TEXT_S="${PANE_TEXT_S-$pane_text}" \
                FAKE_PANE_TEXT_S_SESSION="${PANE_TEXT_S_SESSION:-golem-9}" \
                FAKE_TMUX_LS="${TMUX_LS:-golem-9: 1 windows}" \
                "$real_bash" "$GATE_WATCH" "${mode_args[@]}"
    ) >"$tmp/out" 2>/dev/null && PANES_RC=0 || PANES_RC=$?
    PANES_OUT="$(command cat "$tmp/out")"
}

PANES_OUT=""
PANES_RC=""

# _run_panes_registry <pane> <registry> [gate-watch] — run the pane channel
# against ONE tmux session (golem-9) whose worktree is a REAL linked worktree
# (`count --worktree` derives the golem id and status dir through `git rev-parse
# --git-common-dir`; a mkdir-ed path would read an empty registry and every case
# would pass while exercising nothing — the #949 fixture lesson).
#
# <registry>: empty = no file; the literal DIR = a directory at the registry path
# (unreadable as a file — tests may run as root, where chmod 000 reads fine);
# anything else = the file's contents. [gate-watch] defaults to $GATE_WATCH; the
# mutation and bound cases pass a copy. Mode comes from $GW_MODE (default
# --once-panes). Sets REG_OUT / REG_RC.
#
# Activity knobs (#1203): the activity gate is OFF unless the caller exports
# GOLEM_IDLE_ACTIVITY_WINDOW, because a just-built worktree's index is always
# fresh. $REG_TRANSCRIPT_AGE (seconds) plants a transcript at the worktree's
# project slug, aged that much (negative = future-dated); $REG_INDEX_AGE ages the
# worktree's real index; $REG_GITDIR_RELATIVE=1 rewrites the worktree's `.git`
# pointer to the relative `gitdir:` form (git writes it absolute);
# $REG_GITDIR_PLAIN=1 replaces the pointer with a plain `.git` directory.
#
# PATH carries real sleep + mktemp + cat (bounded_run's output relay) so
# bounded_run is genuinely armed — except in --stream-panes, whose `sleep` must
# be the poll stub; there mktemp is withheld so bounded_run_available is false and
# the unbounded (still correct) path runs, rather than the watcher calling the
# poll stub.
_run_panes_registry() {
    local pane="$1" registry="$2" gw="${3:-$GATE_WATCH}"
    local tmp
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN

    local git_scrub=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
        GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)
    local g=(/usr/bin/env "${git_scrub[@]/#/-u}" git -C "${tmp:?}")
    "${g[@]}" init -q 2>/dev/null || return 1
    "${g[@]}" config user.email "test@example.com" 2>/dev/null
    "${g[@]}" config user.name "Test" 2>/dev/null
    command printf 'seed\n' >"$tmp/seed.txt"
    "${g[@]}" add seed.txt 2>/dev/null
    "${g[@]}" -c commit.gpgsign=false commit -qm seed 2>/dev/null || return 1
    "${g[@]}" worktree add -q "$tmp/.worktrees/issue-9" -b issue-9 >/dev/null 2>&1 || return 1
    command mkdir -p "$tmp/.worktrees/.status"
    # Status cache so the liveness sweep enumerates golem-9.
    command printf '%s\n' '{"golem":"golem-9","issue":9}' >"$tmp/.worktrees/.status/golem-9.json"
    case "$registry" in
        '') ;;
        DIR) command mkdir -p "$tmp/.worktrees/.status/golem-9.work.jsonl" ;;
        *) command printf '%s\n' "$registry" >"$tmp/.worktrees/.status/golem-9.work.jsonl" ;;
    esac
    local wt="$tmp/.worktrees/issue-9" slug idx
    if [ -n "${REG_TRANSCRIPT_AGE:-}" ]; then
        slug="${wt//[!a-zA-Z0-9]/-}"
        command mkdir -p "$tmp/projects/$slug"
        command printf '%s\n' '{"type":"user"}' >"$tmp/projects/$slug/s.jsonl"
        _gw_backdate "$REG_TRANSCRIPT_AGE" "$tmp/projects/$slug/s.jsonl"
    fi
    if [ "${REG_GITDIR_PLAIN:-}" = 1 ]; then
        # A plain `.git` DIRECTORY (a clone, not a linked worktree) holding the index.
        idx="$(command sed -n 's/^gitdir: //p' "$wt/.git")/index"
        command rm -f "$wt/.git"
        command mkdir "$wt/.git"
        command cp "$idx" "$wt/.git/index"
    fi
    if [ -n "${REG_INDEX_AGE:-}" ]; then
        # A linked worktree's index sits under the gitdir its `.git` FILE names.
        if [ -d "$wt/.git" ]; then
            idx="$wt/.git/index"
        else
            idx="$(command sed -n 's/^gitdir: //p' "$wt/.git")/index"
        fi
        _gw_backdate "$REG_INDEX_AGE" "$idx"
    fi
    if [ "${REG_GITDIR_RELATIVE:-}" = 1 ]; then
        command printf '%s\n' "gitdir: ../../.git/worktrees/issue-9" >"$wt/.git"
    fi

    local stub_bin="$tmp/stub-bin" mode_args b
    command mkdir -p "$stub_bin"
    for b in bash git jq; do
        command -v "$b" >/dev/null 2>&1 && command ln -s "$(command -v "$b")" "$stub_bin/$b"
    done
    read -r -a mode_args <<<"${GW_MODE:---once-panes}"
    if [ "${mode_args[0]}" = "--stream-panes" ]; then
        _write_poll_stub "$stub_bin" "$tmp/polls"
    else
        for b in sleep mktemp cat; do
            command ln -s "$(command -v "$b")" "$stub_bin/$b"
        done
    fi
    command cat >"$stub_bin/tmux" <<'TMUX_STUB'
#!/usr/bin/env bash
case "$1" in
    ls) command printf '%s9: 1 windows\n' "$FAKE_SESS_PFX" ;;
    capture-pane) command printf '%s\n' "$FAKE_PANE_TEXT" ;;
    *) exit 0 ;;
esac
TMUX_STUB
    command chmod +x "$stub_bin/tmux"

    REG_RC=0
    (
        cd "$tmp" &&
            bounded_run 60 /usr/bin/env "${git_scrub[@]/#/-u}" -uBASH_ENV \
                PATH="$stub_bin" FAKE_PANE_TEXT="$pane" \
                FAKE_SESS_PFX="$(_gw_session_prefix "$tmp")" \
                GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
                GOLEM_BLOCK_TTL=3600 GOLEM_STALL_THRESHOLD=1200 \
                GOLEM_IDLE_ACTIVITY_WINDOW="${GOLEM_IDLE_ACTIVITY_WINDOW:-0}" \
                CLAUDE_PROJECTS_DIR="${CLAUDE_PROJECTS_DIR:-$tmp/projects}" \
                GOLEM_PANE_REGISTRY_TIMEOUT="${GOLEM_PANE_REGISTRY_TIMEOUT:-3}" \
                "$(command -v bash)" "$gw" "${mode_args[@]}"
    ) >"$tmp/out" 2>/dev/null && REG_RC=0 || REG_RC=$?
    REG_OUT="$(command cat "$tmp/out")"
}
REG_OUT=""
REG_RC=""
