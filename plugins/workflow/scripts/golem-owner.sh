#!/usr/bin/env bash
# golem-owner.sh — which orchestrator owns a golem, and the guard every write
# action on a golem passes through (#1360).
#
# Several /workflow:orchestrate sessions can share one host (one per repo or
# area), and every golem is a session on the host-global tmux server. Without an
# owner, one orchestrator's gate-watch surfaces another's gates, and nothing
# stops it answering them, sending keys, or tearing the session down. Full rule:
# skills/orchestrate/ownership-protocol.md.
#
# Usage (executed):
#   golem-owner.sh self                       print my orchestrator id (may be empty)
#   golem-owner.sh of <N|golem-N>             print the owner id, or `unknown`
#   golem-owner.sh require <N|golem-N> --action <name> [--cross-owner <reason>]
#                                             exit 0 if I may act, 4 if refused,
#                                             2 if ownership cannot be checked
#   golem-owner.sh list [--all]               live golem sessions I may see,
#                                             one `golem-N<TAB>owner` per line
#   `of` and `list` exit 2 and print nothing on stdout when the repo root cannot
#   be resolved.
#
# Sourced, it provides the same as functions (owner_self, owner_of,
# owner_visible, owner_require, owner_list_sessions, owner_normalize_golem) so
# the read-side tools filter and the write-side tools guard through ONE copy.
#
# IDENTITY. My id is, first match wins:
#   1. GOLEM_ORCHESTRATOR      an explicit pin (survives /clear; see the protocol)
#   2. CLAUDE_CODE_SESSION_ID  exported into every Claude Code Bash tool call
#   3. empty                   a human at a plain terminal — a human is the
#                              authority the override exists for, so a human is
#                              never refused (a one-line note says so).
# A golem's own session also exports these, so owner_require exempts a golem
# acting on ITSELF (GOLEM_ID == golem-N) before comparing ids. The variable alone
# is only a claim: the pane's real tmux session decides when it can be read
# (#1373).
#
# WHERE THE OWNER LIVES (stamped by golem-launch.sh): the tmux session option
# @golem_orchestrator is the source of truth; the status cache's `orchestrator`
# field is the fallback (a container golem, or a session already gone). Neither
# present ⇒ `unknown` — a legacy golem launched before #1360. Unknown is SHOWN on
# read views (hiding it would make a live golem silently vanish) but every write
# on it still needs the override.
#
# EXIT 4 is the refusal, distinct from every other failure, so a wrapper
# (golem-handoff-relaunch.sh) can tell "not yours" from "not confirmed". A git
# that cannot resolve the repo is the latter: exit 2, nothing allowed (#1554). So
# is a tmux that fails to answer (#1373), see _owner_tmux_probe.

OWNER_REFUSED_RC=4

if [ -z "${SCRIPT_DIR:-}" ] || [ ! -f "$SCRIPT_DIR/config.sh" ]; then
    _owner_src="${BASH_SOURCE[0]}"
    case "$_owner_src" in */*) ;; *) _owner_src="./$_owner_src" ;; esac
    _owner_dir="$(cd "${_owner_src%/*}" && pwd)"
else
    _owner_dir="$SCRIPT_DIR"
fi
if ! command -v golem_join_status_dir >/dev/null 2>&1; then
    # shellcheck source=./config.sh
    . "$_owner_dir/config.sh" || exit 2
fi

# owner_sanitize <s> — an id becomes a tmux option value, a JSON string and a
# log token; keep it to a safe alphabet so none of those can be broken out of.
#
# Pure bash, deliberately: a `tr` missing from a stripped PATH would return
# EMPTY, and an empty self id reads as "a human" — the guard would switch
# itself off silently. Parameter expansion cannot be absent.
owner_sanitize() {
    local s="$1"
    command printf '%s' "${s//[!A-Za-z0-9_.:-]/}"
}

# OWNER_INVALID_ID — printed when an identity IS set but sanitizes to nothing.
# Empty would read as "a human" and switch the guard off (fail-open on a
# malformed value); `!` is outside owner_sanitize's alphabet, so this can never
# equal a real owner and every write on another's golem is refused.
OWNER_INVALID_ID='!invalid'

owner_self() {
    local raw="${GOLEM_ORCHESTRATOR:-${CLAUDE_CODE_SESSION_ID:-}}" id
    id="$(owner_sanitize "$raw")"
    if [ -n "$raw" ] && [ -z "$id" ]; then
        command printf '%s' "$OWNER_INVALID_ID"
        return 0
    fi
    command printf '%s' "$id"
}

# owner_normalize_golem <N|golem-N> — print golem-N, or return 1.
owner_normalize_golem() {
    case "$1" in
        golem-*) set -- "${1#golem-}" ;;
    esac
    case "$1" in
        '' | *[!0-9]*) return 1 ;;
    esac
    command printf 'golem-%s\n' "$1"
}

owner_status_dir() {
    if [ -n "${OWNER_STATUS_DIR:-}" ]; then
        command echo "$OWNER_STATUS_DIR"
        return 0
    fi
    local root
    root="$(repo_root 2>/dev/null)" || return 1
    [ -n "$root" ] || return 1
    golem_join_status_dir "$root"
}

# _owner_session <golem-N> — the LIVE tmux session for a golem id (#1357): the
# session name is repo-scoped, so it is no longer the id itself. Prints nothing
# when it cannot be resolved: the bare `golem-N` could be another repo's golem,
# so a failure reads as "no session", never as that guess.
_owner_session() {
    golem_session_for "$1" 2>/dev/null || true
}

owner_session_exists() {
    local s
    command -v tmux >/dev/null 2>&1 || return 1
    s="$(_owner_session "$1")"
    [ -n "$s" ] || return 1
    tmux has-session -t "=$s" >/dev/null 2>&1
}

# owner_tmux_opt <golem> <@option> — print a session option value, or nothing.
# `=name:`, not `=name` (#1416): show-options resolves -t as a PANE target, where
# a bare `=name` is "no such session" (tmux 3.5a) and the `|| true` below turned
# that into an empty owner for every golem. The trailing colon keeps exact
# matching, so `=golem-14:` never resolves a live golem-1409. has-session above
# takes a SESSION target, where `=name` is correct.
owner_tmux_opt() {
    command -v tmux >/dev/null 2>&1 || return 0
    local s
    s="$(_owner_session "$1")"
    [ -n "$s" ] || return 0
    tmux show-options -qv -t "=$s:" "$2" 2>/dev/null || true
}

owner_cache_file() {
    local sd
    sd="$(owner_status_dir)" || return 1
    if [ -f "$sd/$1.json" ]; then
        command echo "$sd/$1.json"
    elif [ -f "$sd/issue-${1#golem-}.json" ]; then
        command echo "$sd/issue-${1#golem-}.json"
    else
        return 1
    fi
}

# owner_of <golem-N> — print the owner id, or `unknown`.
owner_of() {
    local g="$1" o f
    o="$(owner_sanitize "$(owner_tmux_opt "$g" @golem_orchestrator)")"
    if [ -z "$o" ] && command -v jq >/dev/null 2>&1; then
        if f="$(owner_cache_file "$g")"; then
            o="$(owner_sanitize "$(jq -r '.orchestrator // empty' "$f" 2>/dev/null)")"
        fi
    fi
    command echo "${o:-unknown}"
}

# owner_exists <golem-N> — a live session or a cache entry.
owner_exists() {
    owner_session_exists "$1" && return 0
    owner_cache_file "$1" >/dev/null 2>&1
}

# owner_visible <golem-N> <all:0|1> — default read view: mine + unknown.
owner_visible() {
    [ "${2:-0}" = 1 ] && return 0
    local me o
    me="$(owner_self)"
    [ -z "$me" ] && return 0 # a human sees the whole host
    o="$(owner_of "$1")"
    [ "$o" = "$me" ] || [ "$o" = unknown ]
}

# owner_list_sessions [all:0|1] — the ONE enumerator of live golem sessions,
# filtered to the default read view unless all=1. Prints one golem-N per line.
# Returns 1, printing nothing, when the sessions could not be listed: a caller must
# report that, never read the empty output as "no golems" (#1671).
owner_list_sessions() {
    local all="${1:-0}" s ids
    command -v tmux >/dev/null 2>&1 || return 0
    # config.sh's golem_list_sessions is the enumerator (#1357). It lists only
    # THIS repo's golems (another repo's same-numbered session is not ours), and
    # warns on stderr when it cannot resolve the repo root rather than going quiet.
    ids="$(golem_list_sessions)" || return 1
    while IFS= read -r s; do
        [ -n "$s" ] || continue
        if owner_visible "$s" "$all"; then command echo "$s"; fi
    done <<<"$ids"
    return 0
}

# owner_feed_line <golem> <message> — one feed.jsonl `override` event.
# Carries `repo` like every golem-notify.sh line (#1467): `golem` is golem-N,
# unique only per repo, and these lines reach the same feeds a cross-repo reader
# keys on (repo, golem). The golems owner_* acts on are THIS repo's
# (golem_list_sessions), so the key is golem_repo_id of this repo — the session
# name's key. Omitted when the root cannot be resolved; alphabet needs no escape.
# A jq that is missing OR fails falls back to the hand-built line, so this always
# prints one and returns 0: a failure here would abort an allowed write (set -e).
owner_feed_line() {
    local ts me repo line
    ts="$(command date -u +%Y-%m-%dT%H:%M:%SZ)"
    me="$(owner_self)"
    repo="$(golem_repo_id 2>/dev/null)" || repo=""
    if command -v jq >/dev/null 2>&1 &&
        line="$(jq -cn --arg ts "$ts" --arg g "$1" --arg m "$2" --arg o "$me" --arg r "$repo" \
            '{ts:$ts, golem:$g, event:"override", message:$m, orchestrator:$o}
             + (if $r == "" then {} else {repo: $r} end)' 2>/dev/null)" && [ -n "$line" ]; then
        command printf '%s\n' "$line"
        return 0
    fi
    # Message is built from sanitized ids plus a reason stripped of every
    # JSON-significant and control character, so no escaping is needed.
    line="$(command printf '{"ts":"%s","golem":"%s","event":"override","message":"%s","orchestrator":"%s"}' \
        "$ts" "$1" "$2" "$me")"
    [ -n "$repo" ] && line="${line%\}},\"repo\":\"$repo\"}"
    command printf '%s\n' "$line"
}

# _owner_append <dir> <line> — append one line to <dir>/feed.jsonl. Returns 1, with
# a stderr note, when it cannot. Callers must absorb that: under the CLI's set -e
# a full disk would otherwise turn an allowed write into a refusal.
_owner_append() {
    { command printf '%s\n' "$2" >>"$1/feed.jsonl"; } 2>/dev/null && return 0
    command echo "golem-owner: could not write to $1/feed.jsonl, so this action is NOT logged there" >&2
    return 1
}

# _owner_log_mine <line> — append one feed line to the caller's own feed. Returns
# 1, with a stderr note, when that feed cannot be found or written.
_owner_log_mine() {
    local mine
    mine="$(owner_status_dir 2>/dev/null || true)"
    if [ -z "$mine" ]; then
        command echo "golem-owner: cannot resolve my status directory, so this action is NOT logged to my feed" >&2
        return 1
    fi
    command mkdir -p "$mine" 2>/dev/null || true
    _owner_append "$mine" "$1"
}

# _owner_note_unverified <golem-N> <action> <what> [owner] — a write allowed
# without proof (#1373): say so on stderr and in the caller's feed, and in the
# golem owner's feed too when [owner] is known and is not the caller (#1825).
# <what> is a fixed string with no JSON-significant character (owner_feed_line
# may not escape).
_owner_note_unverified() {
    local line owner="${4:-unknown}"
    command echo "golem-owner: UNVERIFIED $2 on $1 allowed: $3" >&2
    line="$(owner_feed_line "$1" "UNVERIFIED: $(owner_self) did $(owner_sanitize "$2") on $1: $3")"
    _owner_log_mine "$line" || true
    case "$owner" in unknown | "$(owner_self)") return 0 ;; esac
    _owner_log_theirs "$1" "$owner" "$line" || true
}

# _owner_feed_dir_ok <dir> — 0 when a @golem_status_dir value is safe to append a
# feed line under (#1373). Any process on the tmux server can set that option, so
# it must be an absolute, existing directory, and neither it nor its feed.jsonl
# may be a symlink. A final `.` or `..` is refused because `[ -L link/. ]` follows
# the link. A symlinked PARENT is fine (/tmp on macOS), and the name is not
# checked, since GOLEM_STATUS_DIR may be any path.
_owner_feed_dir_ok() {
    case "$1" in
        *[[:cntrl:]]* | */. | */..) return 1 ;;
        /*) ;;
        *) return 1 ;;
    esac
    [ -d "$1" ] && [ ! -L "$1" ] && [ ! -L "$1/feed.jsonl" ] || return 1
    [ ! -e "$1/feed.jsonl" ] || [ -f "$1/feed.jsonl" ]
}

# _owner_log_theirs <golem-N> <owner> <line> — append one feed line to the golem
# owner's feed (@golem_status_dir), unless that is also the caller's own feed.
# Returns 0 only when the line was written there. A known owner whose feed is
# skipped gets a stderr note; an `unknown` one has no feed to miss.
_owner_log_theirs() {
    local g="$1" owner="$2" mine theirs
    mine="$(owner_status_dir 2>/dev/null || true)"
    theirs="$(owner_tmux_opt "$g" @golem_status_dir)"
    # `[ -L dir/ ]` follows the link, so a trailing slash would hide a symlink.
    while :; do
        case "$theirs" in ?*/) theirs="${theirs%/}" ;; *) break ;; esac
    done
    if [ -z "$theirs" ]; then
        [ "$owner" = unknown ] || command echo "golem-owner: this action on $g was NOT logged to its owner's feed: no @golem_status_dir could be read for $owner" >&2
        return 1
    fi
    # -ef: one directory under two spellings must not get the line twice.
    if [ "$theirs" = "$mine" ] || [ "$theirs" -ef "$mine" ]; then return 1; fi
    if ! _owner_feed_dir_ok "$theirs"; then
        command echo "golem-owner: this action on $g was NOT logged to its owner's feed: @golem_status_dir is not an absolute, existing, non-symlink directory with a regular feed.jsonl" >&2
        return 1
    fi
    _owner_append "$theirs" "$3"
}

# owner_log_override <golem-N> <owner> <action> <reason> — append the override
# to BOTH owners' feeds: mine (the caller's status dir) and the golem's
# (@golem_status_dir), so the owning orchestrator sees who touched its golem.
# Returns 1 when neither feed got the line. That is a report, not a refusal.
owner_log_override() {
    local g="$1" owner="$2" action reason line logged=1
    # The action reaches the no-jq hand-built JSON too: sanitize it like the ids,
    # or a quote in it forges/breaks a feed line, and one bad line makes the
    # whole `jq -rs` feed read fail — every pending gate vanishes from BLOCKED.
    action="$(owner_sanitize "$3")"
    reason="${4//[![:print:]]/}"
    reason="${reason//[\"\\]/}"
    line="$(owner_feed_line "$g" "CROSS-OWNER: $(owner_self) did $action on $g owned by $owner — $reason")"
    if _owner_log_mine "$line"; then logged=0; fi
    if _owner_log_theirs "$g" "$owner" "$line"; then logged=0; fi
    return "$logged"
}

# _owner_can_look — 0 when "no such golem" is an answer rather than a failed
# lookup. Every lookup hides repo_root's error, so when git is missing, predates
# --path-format or cannot read the repo, each golem reads as absent (#1554).
# Outside a repo there is nothing to own, but that must be git's own answer, not
# an empty one. A damaged repo gets that same answer, so a .git in any parent
# directory also counts as "cannot look", and so does a damaged bare repo: any two
# of the three entries git requires, since the damage may be the third one missing.
_owner_can_look() {
    local err d e n
    repo_root >/dev/null 2>&1 && return 0
    err="$(LC_ALL=C _repo_root_git rev-parse --git-dir 2>&1 >/dev/null)" && return 1
    case "$err" in
        *"not a git repository (or any"*) ;;
        *) return 1 ;;
    esac
    d="$(command pwd -P)" || return 1
    d="${d%/}" # "/" becomes "", whose .git the last pass checks
    while :; do
        # -L too, here and below: -e is false for a dangling symlink.
        if [ -e "$d/.git" ] || [ -L "$d/.git" ]; then return 1; fi
        n=0
        for e in HEAD objects refs; do
            if [ -e "$d/$e" ] || [ -L "$d/$e" ]; then n=$((n + 1)); fi
        done
        [ "$n" -lt 2 ] || return 1
        [ -n "$d" ] || return 0
        d="${d%/*}"
    done
}

# _owner_tmux_probe — whether "no such session" was tmux's answer (#1373).
#   0  the server answered, so the golem really has no session here
#   1  no tmux binary, or no server on this socket. A tmux-less host tearing down
#      its own solo golem looks exactly like this, so the caller allows it, noted
#   2  tmux is there but failed (permission denied, protocol mismatch), or $TMUX
#      says this very process runs under a server that cannot be reached
# Callers reach this only when no status-cache entry names the golem either.
# Sets OWNER_TMUX_ERR to tmux's own reason.
_owner_tmux_probe() {
    local err
    OWNER_TMUX_ERR="tmux is not on PATH"
    if command -v tmux >/dev/null 2>&1; then
        err="$(LC_ALL=C tmux ls 2>&1 >/dev/null)" && return 0
        OWNER_TMUX_ERR="$err"
        case "$err" in
            *"no sessions"*) return 0 ;;
            *"no server running"* | *"error connecting to "*"(No such file or directory)"* | \
                *"error connecting to "*"(Connection refused)"*) ;;
            *) return 2 ;;
        esac
    fi
    [ -z "${TMUX:-}" ] || return 2
    return 1
}

# _owner_is_self <golem-N> — is the caller, whose GOLEM_ID claims golem-N, really
# in that golem's tmux session (#1373)? 0 yes, 1 no, 2 cannot be checked. Asks for
# every session holding the pane: a grouped viewer shares the golem's panes, and
# display-message would name only one of the two.
_owner_is_self() {
    local want rows row seen=2
    [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] || return 2
    command -v tmux >/dev/null 2>&1 || return 2
    want="$(_owner_session "$1")"
    [ -n "$want" ] || return 2
    rows="$(tmux list-panes -a -F '#{pane_id} #{session_name}' 2>/dev/null)" || return 2
    while IFS= read -r row; do
        case "$row" in
            "$TMUX_PANE $want") return 0 ;;
            "$TMUX_PANE "*) seen=1 ;;
        esac
    done <<<"$rows"
    return "$seen"
}

# owner_require <N|golem-N> <action> [reason] — 0 if I may act, 4 if refused,
# 2 if the id is bad or ownership cannot be checked. A reason does not lift the
# latter: the owner it would override is not known.
owner_require() {
    local g action="$2" reason="${3:-}" me o why rc=0
    g="$(owner_normalize_golem "$1")" || {
        command echo "golem-owner: not a golem id: '$1'" >&2
        return 2
    }
    me="$(owner_self)"
    if [ "${GOLEM_ID:-}" = "$g" ]; then # a golem acting on itself
        _owner_is_self "$g" || rc=$?
        case "$rc" in
            0) return 0 ;;
            1) command echo "golem-owner: GOLEM_ID is $g but this pane is not in its tmux session — checking the owner instead" >&2 ;;
            *)
                [ -z "$me" ] || _owner_note_unverified "$g" "$action" "GOLEM_ID names this golem but its tmux session could not be checked" "$(owner_of "$g")"
                return 0
                ;;
        esac
        rc=0
    fi
    if ! owner_exists "$g"; then
        # A human (no identity) is never refused, as below.
        if [ -n "$me" ] && ! _owner_can_look; then
            command echo "golem-owner: REFUSED $action on $g — cannot check who owns it: git is missing, is older than 2.31, or cannot read this repository." >&2
            why="$(repo_root 2>&1 >/dev/null || true)" # git's own reason (#1608)
            [ -z "$why" ] || command printf '  %s\n' "$why" >&2
            return 2
        fi
        # Outside a repo there is nothing to own, whatever tmux says.
        if [ -n "$me" ] && repo_root >/dev/null 2>&1; then
            _owner_tmux_probe || rc=$?
            case "$rc" in
                0) ;;
                1) _owner_note_unverified "$g" "$action" "no tmux server to ask and no status-cache entry, so no owner could be looked up" ;;
                *)
                    command echo "golem-owner: REFUSED $action on $g — cannot check who owns it: tmux is missing or did not answer, and no status-cache entry names the golem." >&2
                    [ -z "$OWNER_TMUX_ERR" ] || command printf '  %s\n' "$OWNER_TMUX_ERR" >&2
                    return 2
                    ;;
            esac
        fi
        return 0 # nothing there to own
    fi
    if [ -z "$me" ]; then
        command echo "golem-owner: no orchestrator identity — treating the caller as a human operator ($action on $g)" >&2
        return 0
    fi
    o="$(owner_of "$g")"
    [ "$o" = "$me" ] && return 0
    if [ -n "$reason" ]; then
        why="logged"
        owner_log_override "$g" "$o" "$action" "$reason" || why="NOT recorded in any feed"
        command echo "golem-owner: CROSS-OWNER $action on $g (owner: $o) — $why: $reason" >&2
        return 0
    fi
    if [ "$me" = "$OWNER_INVALID_ID" ]; then
        command echo "golem-owner: REFUSED $action on $g — GOLEM_ORCHESTRATOR/CLAUDE_CODE_SESSION_ID is set but holds no valid id characters [A-Za-z0-9_.:-]." >&2
    fi
    command echo "golem-owner: REFUSED $action on $g — owner: $o, you: $me." >&2
    command echo "  Act only on golems you own. With human approval or direction, re-run with --cross-owner \"<reason>\" (logged to both owners' feeds)." >&2
    return "$OWNER_REFUSED_RC"
}

# _owner_need_root — stop a read whose empty result would pass for an answer: with
# no repo root every session and cache lookup comes back empty, so `of` would print
# `unknown` and `list` an empty fleet (#1561). CLI only: the scripts that source
# owner_of / owner_list_sessions report a missing root themselves.
_owner_need_root() {
    repo_root >/dev/null 2>&1 && return 0
    command echo "golem-owner: not inside a git repository, or git is older than 2.31" >&2
    return 2
}

owner_main() {
    local cmd="${1:-}" g action="" reason="" all=0 s
    [ $# -gt 0 ] && shift
    case "$cmd" in
        self) owner_self && command echo ;;
        of)
            g="$(owner_normalize_golem "${1:-}")" || {
                command echo "usage: golem-owner.sh of <N|golem-N>" >&2
                return 2
            }
            _owner_need_root || return 2
            owner_of "$g"
            ;;
        require)
            g="${1:-}"
            [ $# -gt 0 ] && shift
            while [ $# -gt 0 ]; do
                case "$1" in
                    --action)
                        action="${2:-}"
                        shift 2 || return 2
                        ;;
                    --cross-owner)
                        reason="${2:-}"
                        if [ -z "$reason" ]; then
                            command echo "golem-owner: --cross-owner needs a reason" >&2
                            return 2
                        fi
                        shift 2
                        ;;
                    *)
                        command echo "golem-owner: unknown flag '$1'" >&2
                        return 2
                        ;;
                esac
            done
            [ -n "$action" ] || action="unspecified"
            owner_require "$g" "$action" "$reason"
            ;;
        list)
            [ "${1:-}" = --all ] && all=1
            _owner_need_root || return 2
            owner_list_sessions "$all" | while IFS= read -r s; do
                command printf '%s\t%s\n' "$s" "$(owner_of "$s")"
            done || return 2
            ;;
        *)
            command echo "usage: golem-owner.sh self | of <N> | require <N> --action <a> [--cross-owner <reason>] | list [--all]" >&2
            return 2
            ;;
    esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -euo pipefail
    # bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
    [ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }
    owner_main "$@"
fi
