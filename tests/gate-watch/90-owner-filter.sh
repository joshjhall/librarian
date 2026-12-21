# shellcheck shell=bash
# ownership scope (#1360) — golem-gate-watch tests.
#
# Covers the default read view (my golems + owner-unknown ones, the latter
# marked) against `--all` (the whole host, every golem tagged with its owner),
# across the feed, pane and liveness channels, plus the argument parse that
# accepts `--all` anywhere without loosening the unknown-argument exit 2.
#
# Sourced by tests/golem-gate-watch.sh, which defines GATE_WATCH and sources
# tests/lib/gate-watch-sandbox.sh for the shared drivers BEFORE this file. This
# fragment only DEFINES test functions; the entry point dispatches them from its
# explicit ordered run_test list.

# --- Fixture ------------------------------------------------------------------
# Five golems, three owners' worth:
#   golem-1  live session, tmux owner `me`
#   golem-2  live session, tmux owner `other`
#   golem-3  live session, no owner anywhere           -> `unknown` (legacy)
#   golem-4  cache-only (no session), cache owner `other`
#   golem-5  cache-only (no session), cache owner `me`
# plus a container golem `agent07` and the `golem-?` orphan sentinel in the feed.
# golem-4/5 exercise the status-cache fallback AND liveness's cache glob, the
# one enumeration that never goes through tmux.
#
# A view that does not filter shows golem-2 and golem-4 in the default mode; a
# view that does not mark shows golem-3 bare. Both are asserted per channel.

# _run_owner_view <self> <mode-args...> — run the REAL script in a throwaway
# repo holding the fixture above, as orchestrator <self> (empty = no identity,
# a human). Sets OWN_RC / OWN_OUT.
#
# The stub tmux answers only from builtins (PATH holds nothing but the stubs):
# `ls` lists golem-1..3 under their repo-scoped names (#1357, FAKE_SESS_PFX;
# targets are mapped back to ids), `has-session` succeeds for those, `capture-pane` paints
# a permission gate, and `show-options ... @golem_orchestrator` answers from the
# golem-1/golem-2 owner table. `tr` is linked in because golem-owner.sh's id
# sanitizer reaches it through `command tr`; jq because the feed and the cache
# fallback both need it.
OWN_RC=0
OWN_OUT=""
_run_owner_view() {
    local self="$1"
    shift
    local tmp stub_bin sd b
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064  # expand $tmp now, at trap-registration time
    trap "command rm -rf '$tmp'" RETURN

    local git_scrub=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
        GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)
    /usr/bin/env "${git_scrub[@]/#/-u}" \
        git -C "$tmp" init -q 2>/dev/null || return 1

    sd="$tmp/.worktrees/.status"
    command mkdir -p "$sd"
    command printf '%s\n' '{"golem":"golem-1","orchestrator":"me"}' >"$sd/golem-1.json"
    command printf '%s\n' '{"golem":"golem-2","orchestrator":"other"}' >"$sd/golem-2.json"
    command printf '%s\n' '{"golem":"golem-3"}' >"$sd/golem-3.json"
    command printf '%s\n' '{"golem":"golem-4","orchestrator":"other"}' >"$sd/golem-4.json"
    command printf '%s\n' '{"golem":"golem-5","orchestrator":"me"}' >"$sd/golem-5.json"
    command printf '%s\n' '{"golem":"agent07"}' >"$sd/agent07.json"
    {
        command printf '%s\n' '{"golem":"golem-1","event":"gate","message":"g1 push"}'
        command printf '%s\n' '{"golem":"golem-2","event":"gate","message":"g2 push"}'
        command printf '%s\n' '{"golem":"golem-3","event":"gate","message":"g3 push"}'
        command printf '%s\n' '{"golem":"golem-4","event":"gate","message":"g4 push"}'
        command printf '%s\n' '{"golem":"golem-5","event":"gate","message":"g5 push"}'
        command printf '%s\n' '{"golem":"agent07","event":"gate","message":"a7 push"}'
        command printf '%s\n' '{"golem":"golem-?","event":"gate","message":"orphan"}'
        # OWN_EXTRA_FEED: extra lines one case appends (#1527 qualified ids).
        [ -z "${OWN_EXTRA_FEED:-}" ] || command printf '%s\n' "$OWN_EXTRA_FEED"
    } >"$sd/feed.jsonl"

    stub_bin="$tmp/stub-bin"
    command mkdir -p "$stub_bin"
    for b in bash git jq tr; do
        command -v "$b" >/dev/null 2>&1 &&
            command ln -s "$(command -v "$b")" "$stub_bin/$b"
    done
    command cat >"$stub_bin/tmux" <<'TMUX_STUB'
#!/usr/bin/env bash
_target=""
_want_t=""
for _a in "$@"; do
    if [ -n "$_want_t" ] && [ -z "$_target" ]; then
        # Pane/window-target commands reject `=name` without the colon, as
        # real tmux does (#1416); has-session takes a session target.
        case "$1:$_a" in
            set-option:=*:* | show-options:=*:* | display-message:=*:* | send-keys:=*:* | capture-pane:=*:*) ;;
            set-option:=* | show-options:=* | display-message:=* | send-keys:=* | capture-pane:=*)
                command printf "can't find pane: %s\n" "$_a" >&2
                exit 1
                ;;
        esac
        _target="${_a#=}"
        _target="${_target%:}"
        # A repo-scoped session (#1357) maps back to its golem id.
        case "$_target" in "$FAKE_SESS_PFX"*) _target="golem-${_target#"$FAKE_SESS_PFX"}" ;; esac
    fi
    [ "$_a" = "-t" ] && _want_t=1
done
case "$1" in
    ls) command printf '%s\n' "${FAKE_SESS_PFX}1: 1 windows" "${FAKE_SESS_PFX}2: 1 windows" "${FAKE_SESS_PFX}3: 1 windows" ;;
    has-session)
        case "$_target" in
            golem-1 | golem-2 | golem-3) exit 0 ;;
        esac
        exit 1
        ;;
    capture-pane) command printf '%s\n' 'Do you want to proceed?' ;;
    show-options)
        case "$*" in
            *@golem_orchestrator*)
                case "$_target" in
                    golem-1) command printf '%s\n' me ;;
                    golem-2) command printf '%s\n' other ;;
                esac
                ;;
        esac
        ;;
    *) exit 0 ;;
esac
TMUX_STUB
    command chmod +x "$stub_bin/tmux"
    _write_poll_stub "$stub_bin" "$tmp/polls"

    # GOLEM_ORCHESTRATOR is the identity's first rung, so passing it (or
    # unsetting it, for the human case) fully decides owner_self: the sandbox
    # already unset CLAUDE_CODE_SESSION_ID in this shell.
    local id_env=(-uGOLEM_ORCHESTRATOR -uCLAUDE_CODE_SESSION_ID)
    [ -n "$self" ] && id_env=(-uCLAUDE_CODE_SESSION_ID GOLEM_ORCHESTRATOR="$self")
    OWN_RC=0
    (
        cd "$tmp" &&
            bounded_run 30 /usr/bin/env "${git_scrub[@]/#/-u}" -uBASH_ENV \
                -uOWNER_STATUS_DIR "${id_env[@]}" \
                PATH="$stub_bin" \
                FAKE_SESS_PFX="$(_gw_session_prefix "$tmp")" \
                GOLEM_BLOCK_TTL=3600 GOLEM_STALL_THRESHOLD=3600 \
                GOLEM_WORKTREE_DIR=.worktrees \
                GOLEM_STATUS_DIR=.worktrees/.status \
                bash "$GATE_WATCH" "$@"
    ) >"$tmp/out" 2>/dev/null && OWN_RC=0 || OWN_RC=$?
    OWN_OUT="$(command cat "$tmp/out")"
}

# _own_line <golem> — the one output line for <golem> (empty when absent).
# Matched on the id plus its TAB so golem-1 never matches a golem-1N line.
_own_line() {
    local line
    while IFS= read -r line; do
        case "$line" in
            "$1"$'\t'*)
                command printf '%s' "$line"
                return 0
                ;;
        esac
    done <<<"$OWN_OUT"
}

_own_needs_jq() {
    command -v jq >/dev/null 2>&1 && return 0
    skip_test "jq not available (feed + cache-owner fallback need it)"
    return 1
}

# Default view, per channel: mine bare, unknown marked, another owner's absent.
test_owner_feed_default_view() {
    _own_needs_jq || return 0
    _run_owner_view me --once
    assert_equals "0" "$OWN_RC" "--once exits 0"
    assert_equals "golem-1	g1 push" "$(_own_line golem-1)" \
        "My golem's feed line is byte-identical to the unscoped line"
    assert_equals "" "$(_own_line golem-2)" "Another orchestrator's live golem is hidden"
    assert_equals "golem-3	g3 push [owner: unknown]" "$(_own_line golem-3)" \
        "An owner-unknown golem is shown, marked"
    assert_equals "" "$(_own_line golem-4)" \
        "Another orchestrator's cache-only golem is hidden (cache owner fallback)"
    assert_equals "golem-5	g5 push" "$(_own_line golem-5)" \
        "My cache-only golem is shown bare (cache owner fallback)"
    assert_equals "agent07	a7 push" "$(_own_line agent07)" \
        "A non-golem-N id (container agentNN) passes verbatim"
    assert_not_contains "$OWN_OUT" "golem-?" "The orphan sentinel is still dropped"
}

test_owner_feed_all_view() {
    _own_needs_jq || return 0
    _run_owner_view me --once --all
    assert_equals "0" "$OWN_RC" "--once --all exits 0"
    assert_equals "golem-1	g1 push [owner: me]" "$(_own_line golem-1)" "--all tags my golem"
    assert_equals "golem-2	g2 push [owner: other]" "$(_own_line golem-2)" \
        "--all shows another orchestrator's golem, tagged with its owner"
    assert_equals "golem-3	g3 push [owner: unknown]" "$(_own_line golem-3)" "--all tags unknown"
    assert_equals "golem-4	g4 push [owner: other]" "$(_own_line golem-4)" \
        "--all shows a cache-only golem of another owner"
    assert_equals "agent07	a7 push" "$(_own_line agent07)" "agentNN still verbatim under --all"
}

# Another repo's golem prints as golem-N@<repo> (#1527). Its owner lives in
# that repo, so owner_scope passes it verbatim, like an agentNN id, rather than
# judging it by this checkout's same-numbered golem: keyed by the bare id,
# golem-4@… would be hidden because the LOCAL golem-4's owner is `other`.
test_owner_scope_qualified_id() {
    _own_needs_jq || return 0
    local OWN_EXTRA_FEED
    OWN_EXTRA_FEED='{"golem":"golem-4","repo":"repoX-9","event":"gate","message":"g4x push"}
{"golem":"golem-5","repo":"repoX-9","event":"gate","message":"g5x push"}'
    _run_owner_view me --once
    assert_equals "0" "$OWN_RC" "--once exits 0 with qualified ids"
    assert_equals "golem-4@repoX-9	g4x push" "$(_own_line golem-4@repoX-9)" \
        "a qualified id is never hidden by the local same-numbered golem's owner"
    assert_equals "golem-5@repoX-9	g5x push" "$(_own_line golem-5@repoX-9)" \
        "a qualified id passes verbatim, untagged"
    _run_owner_view me --once --all
    assert_equals "golem-4@repoX-9	g4x push" "$(_own_line golem-4@repoX-9)" \
        "--all does not tag a qualified id with a local owner"
}

test_owner_panes_default_and_all() {
    _own_needs_jq || return 0
    local gate="permission gate — awaiting decision"
    _run_owner_view me --once-panes
    assert_equals "0" "$OWN_RC" "--once-panes exits 0"
    assert_equals "golem-1	$gate" "$(_own_line golem-1)" "Panes: my golem bare"
    assert_equals "" "$(_own_line golem-2)" "Panes: another owner's session is not scraped/shown"
    assert_equals "golem-3	$gate [owner: unknown]" "$(_own_line golem-3)" "Panes: unknown marked"

    _run_owner_view me --all --once-panes
    assert_equals "0" "$OWN_RC" "--all before the mode is accepted"
    assert_equals "golem-2	$gate [owner: other]" "$(_own_line golem-2)" \
        "Panes --all: another owner's session shown, tagged"
    assert_equals "golem-1	$gate [owner: me]" "$(_own_line golem-1)" "Panes --all: mine tagged"
}

# Liveness unions live sessions with the status-cache glob, so golem-4 (cache
# only, owned by another) is the case that proves the glob is filtered too.
test_owner_liveness_default_and_all() {
    _own_needs_jq || return 0
    _run_owner_view me --once-liveness
    assert_equals "0" "$OWN_RC" "--once-liveness exits 0"
    assert_not_empty "$(_own_line golem-1)" "Liveness: my live golem listed"
    assert_not_contains "$(_own_line golem-1)" "[owner:" "Liveness: my golem unmarked"
    assert_not_empty "$(_own_line golem-5)" "Liveness: my cache-only golem listed"
    assert_equals "" "$(_own_line golem-2)" "Liveness: another owner's live golem hidden"
    assert_equals "" "$(_own_line golem-4)" "Liveness: another owner's cache-only golem hidden"
    assert_contains "$(_own_line golem-3)" "[owner: unknown]" "Liveness: unknown marked"

    _run_owner_view me --once-liveness --all
    assert_contains "$(_own_line golem-2)" "[owner: other]" "Liveness --all: live golem of another owner"
    assert_contains "$(_own_line golem-4)" "[owner: other]" "Liveness --all: cache-only golem of another owner"
}

# No identity is a human at a plain terminal: the whole host, nothing marked —
# which is also what keeps every pre-#1360 assertion byte-identical.
test_owner_human_sees_all_unmarked() {
    _own_needs_jq || return 0
    _run_owner_view "" --once
    assert_equals "golem-2	g2 push" "$(_own_line golem-2)" "A human sees another orchestrator's golem"
    assert_equals "golem-3	g3 push" "$(_own_line golem-3)" "A human sees unknown unmarked"
    assert_not_contains "$OWN_OUT" "[owner:" "No owner tags without --all or an identity"
}

# The stream path scopes too (the tag is applied after the debounce, before the
# dedup), and `--all` may sit between the mode and --emit-existing.
test_owner_stream_panes_scoped() {
    _own_needs_jq || return 0
    GW_POLLS=1 _run_owner_view me --stream-panes --emit-existing
    assert_contains "$(_own_line golem-1)" "permission gate" "Stream: my gate emitted"
    assert_equals "" "$(_own_line golem-2)" "Stream: another owner's gate never emitted"
    assert_contains "$(_own_line golem-3)" "[owner: unknown]" "Stream: unknown marked"

    GW_POLLS=1 _run_owner_view me --stream-panes --all --emit-existing
    assert_contains "$(_own_line golem-2)" "[owner: other]" \
        "Stream --all (between mode and --emit-existing): another owner's gate emitted, tagged"
}

test_owner_all_keeps_arg_errors() {
    local out rc=0
    out="$(/usr/bin/env -uBASH_ENV bash "$GATE_WATCH" --all --bogus-mode 2>&1)" && rc=0 || rc=$?
    assert_equals "2" "$rc" "--all does not mask an unknown mode"
    assert_contains "$out" "unknown mode" "The unknown mode is still named"
    rc=0
    out="$(/usr/bin/env -uBASH_ENV bash "$GATE_WATCH" --once --all --emit-existing 2>&1)" && rc=0 || rc=$?
    assert_equals "2" "$rc" "--emit-existing on --once still exits 2 with --all present"
    rc=0
    out="$(/usr/bin/env -uBASH_ENV bash "$GATE_WATCH" --once --all extra 2>&1)" && rc=0 || rc=$?
    assert_equals "2" "$rc" "A stray argument still exits 2 with --all present"
    rc=0
    out="$(cd "$(command mktemp -d)" && /usr/bin/env -uBASH_ENV bash "$GATE_WATCH" --all 2>&1)" && rc=0 || rc=$?
    assert_equals "0" "$rc" "A bare --all defaults to --once"
}

# An `override` line (golem-owner.sh's cross-owner audit record) lands AFTER the
# golem's gate in the feed. It must not become the latest-wins line, or the
# pending gate silently drops off BLOCKED the moment someone overrides on it.
test_owner_override_does_not_hide_gate() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi
    _run_once_snapshot 60 \
        '{"golem":"golem-ov","event":"gate","message":"approve plan?"}' \
        '{"golem":"golem-ov","event":"override","message":"CROSS-OWNER: a did verify-send on golem-ov owned by b — ok"}'
    assert_equals "0" "$SNAP_RC" "Snapshot exits 0"
    assert_contains "$SNAP_OUT" "golem-ov" "The gate stays BLOCKED after an override line"
    assert_contains "$SNAP_OUT" "approve plan?" "The gate's own message is surfaced, not the override"
}

# A listed golem whose repo-scoped tmux session cannot be derived (#1357) gets an
# explicit row from panes_snapshot, never a silent skip that reads as "no gate".
# golem_has_live_trace likewise skips the tmux probe instead of asking about "=".
test_owner_panes_unresolvable_session_reported() {
    local tmp out rc=0
    tmp="$(command mktemp -d)" || return 1
    command printf '#!/usr/bin/env sh\necho "$*" >>"%s/tmux.log"\nexit 0\n' "$tmp" >"$tmp/tmux"
    command chmod +x "$tmp/tmux"
    out="$( (
        PATH="$tmp:$PATH"
        source "$GATE_WATCH"
        owner_sessions() { command printf '%s\n' golem-5; }
        golem_session_for() { return 1; }
        panes_snapshot
    ))" && rc=0 || rc=$?
    assert_equals "0" "$rc" "panes_snapshot exits 0 with an unresolvable session"
    assert_contains "$out" "golem-5" "The unresolvable golem is named, not skipped"
    assert_contains "$out" "tmux session unresolvable" "The row says why its gate is unknown"
    rc=0
    (
        cd "$tmp" || exit 9
        PATH="$tmp:$PATH"
        source "$GATE_WATCH"
        golem_session_for() { return 1; }
        resolve_status_dir() { return 1; }
        golem_has_live_trace golem-5
    ) && rc=0 || rc=$?
    assert_equals "1" "$rc" "No trace is claimed for an unresolvable session"
    local probed=no
    [ -e "$tmp/tmux.log" ] && probed=yes
    assert_equals "no" "$probed" "tmux is never asked about an empty target"
    command rm -rf "$tmp"
}
