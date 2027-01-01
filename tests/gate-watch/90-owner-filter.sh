# shellcheck shell=bash
# ownership scope (#1360) — golem-gate-watch tests.
#
# Covers the default read view (my golems + owner-unknown ones, the latter
# marked) against `--all` (the whole host, every golem tagged with its owner),
# across the feed, pane and liveness channels, plus the argument parse that
# accepts `--all` anywhere without loosening the unknown-argument exit 2.
# Also covers which repo a gate belongs to (#1538): a qualified golem-N@<repo> key
# versus this checkout's local keys, as the ghost filter consumes it.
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
        git -C "${tmp:?}" init -q 2>/dev/null || return 1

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
    # In a repo: with no root at all the gate is kept instead (#1671).
    /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR git init -q "$tmp"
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

# Repo-keyed ghost filter (#1538): the #446 trace probe reads THIS checkout's
# tmux/worktree/cache, so it may only judge a golem that is ours. _gw_qual_run
# builds the stub-tmux PATH (no session ever live) and runs `--once` in <cwd>;
# the feed lives at <status-dir>/feed.jsonl. Sets QUAL_OUT/QUAL_RC.
QUAL_OUT=""
QUAL_RC=0
_gw_qual_run() {
    local cwd="$1" stub_bin="$2" real_bash
    real_bash="$(command -v bash)"
    QUAL_RC=0
    QUAL_OUT="$(
        cd "$cwd" &&
            /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
                -uGIT_PREFIX -uGIT_OBJECT_DIRECTORY -uGIT_ALTERNATE_OBJECT_DIRECTORIES \
                -uBASH_ENV -uGOLEM_REPO PATH="$stub_bin" \
                GOLEM_BLOCK_TTL=999999999999 GOLEM_WORKTREE_DIR=.worktrees \
                GOLEM_STATUS_DIR=.worktrees/.status \
                "$real_bash" "$GATE_WATCH" --once 2>/dev/null
    )" || QUAL_RC=$?
}

# _gw_qual_stub_bin <dir> — bash/git/jq symlinks plus a tmux reporting no sessions.
_gw_qual_stub_bin() {
    local stub_bin="$1"
    command mkdir -p "$stub_bin"
    command ln -s "$(command -v bash)" "$stub_bin/bash"
    command ln -s "$(command -v git)" "$stub_bin/git"
    command ln -s "$(command -v jq)" "$stub_bin/jq"
    command printf '%s\n' '#!/usr/bin/env bash' \
        'case "$1" in ls) exit 0 ;; has-session) exit 1 ;; *) exit 0 ;; esac' \
        >"$stub_bin/tmux"
    command chmod +x "$stub_bin/tmux"
}

# AC1: another repo's `golem-N@<repo>` gate is NOT dropped just because this
# checkout has no golem-N — its traces live in a checkout we cannot probe. A
# bare local ghost in the same feed is still dropped (the #446 filter holds).
test_foreign_qualified_gate_not_ghost_filtered() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi
    local tmp ts
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
        git init -q "$tmp/repo" 2>/dev/null || return 1
    command mkdir -p "$tmp/repo/.worktrees/.status"
    ts="$(command date -u +%FT%TZ)"
    {
        command printf '{"ts":"%s","golem":"golem-5","repo":"repoX-9","event":"gate","message":"foreign gate"}\n' "$ts"
        command printf '{"ts":"%s","golem":"golem-8","event":"gate","message":"local ghost"}\n' "$ts"
    } >"$tmp/repo/.worktrees/.status/feed.jsonl"
    # Membership is by whole key: a foreign key that is a strict suffix or a
    # strict prefix of the local one is still foreign, so its gate is surfaced,
    # not trace-probed (one per side of the space-delimited match).
    local local_key
    local_key="$(. "${GATE_WATCH%/*}/config.sh" && golem_repo_id "$tmp/repo")" || return 1
    {
        command printf '{"ts":"%s","golem":"golem-4","repo":"%s","event":"gate","message":"suffix key"}\n' \
            "$ts" "${local_key#?}"
        command printf '{"ts":"%s","golem":"golem-2","repo":"%s","event":"gate","message":"prefix key"}\n' \
            "$ts" "${local_key%?}"
    } >>"$tmp/repo/.worktrees/.status/feed.jsonl"
    _gw_qual_stub_bin "$tmp/stub-bin"

    _gw_qual_run "$tmp/repo" "$tmp/stub-bin"
    assert_equals "0" "$QUAL_RC" "--once exits 0"
    assert_contains "$QUAL_OUT" "golem-5@repoX-9"$'\t'"foreign gate" \
        "another repo's gate with no local golem-5 trace stays BLOCKED (#1538)"
    assert_not_contains "$QUAL_OUT" "golem-8" \
        "a bare local gate with no trace is still dropped as a ghost (#446)"
    assert_contains "$QUAL_OUT" "golem-4@${local_key#?}"$'\t'"suffix key" \
        "a foreign key that is a suffix of the local key is not matched as local"
    assert_contains "$QUAL_OUT" "golem-2@${local_key%?}"$'\t'"prefix key" \
        "a foreign key that is a prefix of the local key is not matched as local"
}

# AC2, on a REAL submodule: golem-notify.sh's inline key derives from
# dirname(git-common-dir) = <super>/.git/modules, while repo_root (and so the
# reader's local key) is the superproject. A solo golem there stamps a key that
# prints QUALIFIED although the golem is ours, so its ghost must still be
# filtered — and its live gate still kept. A plain repo cannot exercise this:
# both derivations agree there, so the alias would never be consulted.
test_submodule_hook_key_keeps_ghost_filter() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi
    local tmp ts sup sub hook_key local_key g
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    g=(/usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR
        -uGIT_PREFIX -uGIT_OBJECT_DIRECTORY -uGIT_ALTERNATE_OBJECT_DIRECTORIES
        git -c user.name=t -c user.email=t@example.invalid -c protocol.file.allow=always
        -c init.defaultBranch=main -c commit.gpgsign=false)
    "${g[@]}" init -q "$tmp/subsrc" 2>/dev/null || return 1
    "${g[@]}" -C "$tmp/subsrc" commit -q --allow-empty -m init 2>/dev/null || return 1
    "${g[@]}" init -q "$tmp/super" 2>/dev/null || return 1
    "${g[@]}" -C "$tmp/super" commit -q --allow-empty -m init 2>/dev/null || return 1
    # This is the only coverage of the hook-key alias, so on CI (whose git is
    # known to support it) a failed add is a failure, never a quiet skip.
    if ! "${g[@]}" -C "$tmp/super" submodule add -q "$tmp/subsrc" sub >/dev/null 2>&1; then
        if [ -n "${CI:-}" ]; then
            assert_equals "added" "failed" "git submodule add of a local repo must work on CI"
        else
            skip_test "git cannot add a local submodule here"
        fi
        return 0
    fi
    sup="$tmp/super"
    sub="$sup/sub"

    # Run the REAL hook from inside the submodule (GOLEM_REPO unset, so it takes
    # its inline git-common-dir fallback) — a test that re-derived the key would
    # share any drift with the reader and could not see it. The hook roots its
    # feed at dirname(common-dir), i.e. <super>/.git/modules/.worktrees/.status.
    local notify hook_feed n
    notify="${GATE_WATCH%/*}/../hooks/golem-notify.sh"
    for n in 7 6; do
        (
            cd "$sub" &&
                command printf '%s' '{"message":"Claude needs your permission to use Bash"}' |
                /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
                    -uGIT_PREFIX -uBASH_ENV -uGOLEM_REPO -uAGENT_ID -uGOLEM_EVENT_SINKS \
                    -uGOLEM_WORKTREE_DIR -uGOLEM_STATUS_DIR HOME="$tmp" GOLEM_ID="golem-$n" \
                    bash "$notify"
        ) >/dev/null 2>&1
    done
    hook_feed="$sup/.git/modules/.worktrees/.status/feed.jsonl"
    hook_key="$(command head -n 1 "$hook_feed" 2>/dev/null | jq -r '.repo // empty' 2>/dev/null)"
    assert_not_empty "$hook_key" "the real hook stamped a repo key from inside the submodule"
    [ -n "$hook_key" ] || return 0
    local_key="$(. "${GATE_WATCH%/*}/config.sh" && golem_repo_id "$sup")" || return 1
    # Guard the premise: if the two keys agree, this case pins nothing.
    if [ "$hook_key" = "$local_key" ]; then
        assert_equals "diverged" "same" "submodule fixture must yield a hook key ($hook_key) != local key"
        return 0
    fi

    command mkdir -p "$sup/.worktrees/.status"
    ts="$(command date -u +%FT%TZ)"
    {
        command cat "$hook_feed"
        command printf '{"ts":"%s","golem":"golem-7","repo":"repoX-9","event":"gate","message":"foreign 7"}\n' "$ts"
    } >"$sup/.worktrees/.status/feed.jsonl"
    command printf '{"golem":"golem-6"}\n' >"$sup/.worktrees/.status/golem-6.json"
    _gw_qual_stub_bin "$tmp/stub-bin"

    _gw_qual_run "$sub" "$tmp/stub-bin"
    assert_equals "0" "$QUAL_RC" "--once exits 0 from inside a submodule"
    assert_not_contains "$QUAL_OUT" "golem-7@$hook_key" \
        "a local golem stamped with the hook-derived submodule key keeps the ghost filter (#1538)"
    # Not a branch discriminator (a foreign-path surface would also keep it):
    # it pins that the alias probe does not over-drop a golem with a trace.
    # The golem-7 ghost assertion above is the one that proves the probe ran.
    assert_contains "$QUAL_OUT" "golem-6@$hook_key" \
        "the same diverged key with a live local trace is kept"
    assert_contains "$QUAL_OUT" "golem-7@repoX-9"$'\t'"foreign 7" \
        "a foreign golem-7 is not judged by the local golem-7's (absent) trace"

    # The alias derives from the READER's cwd: from the superproject root the
    # common dir is <super>/.git, so the hook key is not provably local there and
    # the same ghost is surfaced — the fail-toward-surfacing direction, pinned so
    # a later change cannot flip it to a silent drop.
    _gw_qual_run "$sup" "$tmp/stub-bin"
    assert_equals "0" "$QUAL_RC" "--once exits 0 from the superproject root"
    assert_contains "$QUAL_OUT" "golem-7@$hook_key" \
        "from the superproject the submodule hook key is not local, so its gate is surfaced"
}

# Bare repo (#1585): the hook-derived key must be the bare repo's own, like the
# root key. Its parent's key is shared with sibling bare repos, so listing it would
# judge THEIR golems by our traces.
test_bare_repo_keys_exclude_the_parent() {
    local tmp keys want
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
        git init -q --bare "$tmp/srv/a.git" 2>/dev/null || return 1
    want="$(. "${GATE_WATCH%/*}/config.sh" && golem_repo_id "$tmp/srv/a.git")" || return 1
    assert_not_empty "$want" "control: the bare repo has a key"
    keys="$(cd "$tmp/srv/a.git" &&
        /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
            -uBASH_ENV -uGOLEM_REPO GATE_WATCH="$GATE_WATCH" \
            bash -c '. "$GATE_WATCH" && _local_repo_keys' 2>/dev/null)"
    assert_equals "$want"$'\n'"$want" "$keys" "both local keys are the bare repo's, never its parent's"
}

# AC2, no resolvable local key: from a cwd that is no git repo, golem_repo_id
# fails, feed_snapshot prints every repo'd line qualified, and _local_repo_keys
# is empty — no qualified id is provably ours, so each is surfaced (fail toward
# surfacing). A bare gate is surfaced too: no trace can be looked up without a
# root, so finding none proves nothing. A --stream reaches this when its repo root
# stops resolving mid-run (#1671); here the function is called directly.
test_no_local_key_surfaces_qualified_gate() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi
    local tmp ts
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    command mkdir -p "$tmp/nogit"
    ts="$(command date -u +%FT%TZ)"
    {
        command printf '{"ts":"%s","golem":"golem-3","repo":"repoX-9","event":"gate","message":"keyless gate"}\n' "$ts"
        command printf '{"ts":"%s","golem":"golem-8","event":"gate","message":"bare gate"}\n' "$ts"
    } >"$tmp/feed.jsonl"
    _gw_qual_stub_bin "$tmp/stub-bin"
    QUAL_RC=0
    QUAL_OUT="$(
        cd "$tmp/nogit" &&
            /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
                -uBASH_ENV -uGOLEM_REPO PATH="$tmp/stub-bin" \
                GIT_CEILING_DIRECTORIES="$tmp" GATE_WATCH="$GATE_WATCH" \
                GOLEM_BLOCK_TTL=999999999999 GOLEM_WORKTREE_DIR=.worktrees \
                bash -c '. "$GATE_WATCH" && keys="$(_local_repo_keys)" &&
                    [ -z "$keys" ] && feed_snapshot_live "$1"' _ "$tmp/feed.jsonl" 2>/dev/null
    )" || QUAL_RC=$?
    assert_equals "0" "$QUAL_RC" "no local key resolves outside a git repo, and the live snapshot runs"
    assert_contains "$QUAL_OUT" "golem-3@repoX-9"$'\t'"keyless gate" \
        "with no resolvable local key a qualified gate is surfaced, not ghost-dropped (#1538)"
    assert_contains "$QUAL_OUT" "golem-8" \
        "a bare gate whose traces cannot be looked up is kept, not dropped as a ghost (#1671)"
}

# Path (c) of _local_repo_keys (#1544): golem_repo_id resolves but the
# --git-common-dir probe fails, so only the repo_root key prints and the
# hook-derived submodule alias is missing. The gate stamped with that alias is
# then not provably local, so it must be SURFACED (the allowed direction), never
# dropped. The stub forces this state: it answers repo_root's superproject probe
# (--show-superproject-working-tree) and fails --git-common-dir. Failing only the
# latter in a plain repo would empty BOTH keys, since repo_root falls back to it.
test_only_root_key_surfaces_alias_gate() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi
    local tmp ts real_git local_key alias_key keys_out
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    command mkdir -p "$tmp/nogit" "$tmp/super"
    real_git="$(command -v git)" || return 1
    _gw_qual_stub_bin "$tmp/stub-bin"
    command rm -f "$tmp/stub-bin/git"
    command printf '%s\n' '#!/usr/bin/env bash' \
        'case "$*" in' \
        "    *--show-superproject-working-tree*) printf '%s\\n' '$tmp/super'; exit 0 ;;" \
        '    *--git-common-dir*) exit 128 ;;' \
        "    *) exec '$real_git' \"\$@\" ;;" \
        'esac' >"$tmp/stub-bin/git"
    command chmod +x "$tmp/stub-bin/git"

    local_key="$(. "${GATE_WATCH%/*}/config.sh" && golem_repo_id "$tmp/super")" || return 1
    alias_key="$(. "${GATE_WATCH%/*}/config.sh" && golem_repo_id "$tmp/super/.git/modules")" || return 1
    ts="$(command date -u +%FT%TZ)"
    {
        command printf '{"ts":"%s","golem":"golem-7","repo":"%s","event":"gate","message":"alias gate"}\n' "$ts" "$alias_key"
        command printf '{"ts":"%s","golem":"golem-8","repo":"%s","event":"gate","message":"local ghost"}\n' "$ts" "$local_key"
    } >"$tmp/feed.jsonl"

    QUAL_RC=0
    QUAL_OUT="$(
        cd "$tmp/nogit" &&
            /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
                -uBASH_ENV -uGOLEM_REPO PATH="$tmp/stub-bin" \
                GIT_CEILING_DIRECTORIES="$tmp" GATE_WATCH="$GATE_WATCH" \
                GOLEM_BLOCK_TTL=999999999999 GOLEM_WORKTREE_DIR=.worktrees \
                GOLEM_STATUS_DIR=.worktrees/.status \
                bash -c '. "$GATE_WATCH" && _local_repo_keys >"$2" &&
                    feed_snapshot_live "$1"' _ "$tmp/feed.jsonl" "$tmp/keys" 2>/dev/null
    )" || QUAL_RC=$?
    keys_out="$(command cat "$tmp/keys" 2>/dev/null)"
    assert_equals "0" "$QUAL_RC" "the live snapshot runs with only the repo_root key resolved"
    assert_equals "$local_key" "$keys_out" \
        "_local_repo_keys prints exactly the golem_repo_id key when --git-common-dir fails"
    assert_contains "$QUAL_OUT" "golem-7@$alias_key"$'\t'"alias gate" \
        "with the alias key unresolved, a gate under it is surfaced, not dropped (#1544)"
    assert_not_contains "$QUAL_OUT" "golem-8" \
        "a local-key gate with no trace is still dropped as a ghost (the probe ran)"
}

# Old git (#1551): rev-parse echoes --path-format at exit 0. The echoed option used
# to be hashed into a key (`--path-format_absolute-<hash>`), i.e. a "local" key no
# golem can stamp. No key must print, which is the surface-everything direction.
test_old_git_yields_no_local_key() {
    local tmp out rc=0
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
        git init -q "$tmp/repo" || return 1
    write_old_git_stub "$tmp/bin" || return 1
    out="$(
        cd "$tmp/repo" &&
            /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
                -uBASH_ENV -uGOLEM_REPO PATH="$tmp/bin:$PATH" GATE_WATCH="$GATE_WATCH" \
                bash -c '. "$GATE_WATCH" && _local_repo_keys' 2>&1
    )" || rc=$?
    assert_equals "0" "$rc" "_local_repo_keys fails soft on an old git"
    assert_equals "" "$out" "an old git yields no local key and no per-sweep noise"
}
