# shellcheck shell=bash
# golem-owner.sh and every write it guards — golem helper-script tests (#1360).
#
# Several /workflow:orchestrate sessions can share one host, and every golem is a
# host-global `golem-N` tmux session. golem-owner.sh records which orchestrator
# owns each golem and is the ONE guard every write on a golem passes through.
# These cases pin three things:
#
#   1. The library itself — the identity ladder (GOLEM_ORCHESTRATOR →
#      CLAUDE_CODE_SESSION_ID → empty), the owner lookup (tmux option → status
#      cache → `unknown`), and the read view (`list` shows mine + unknown by
#      default, everything under --all).
#   2. A MATRIX over every guarded write (mode-check verify-send / verify-text,
#      inbox answer, worktree-rm, handoff-relaunch relaunch, golem-resolve, and
#      golem-owner.sh require): refused with exit 4 on a peer's golem AND on an
#      unknown-owner one, allowed on my own, allowed with `--cross-owner
#      <reason>` with the override logged to BOTH feeds, an empty reason
#      rejected, and the three exemptions (a human caller, a golem acting on
#      itself, a golem that does not exist). Every refusal is asserted by its
#      CONSEQUENCE — nothing sent, nothing written, the worktree still there —
#      not by the exit code alone.
#   3. mode-check's --fix sweep never corrects a golem it does not own.
#
# Sourced by tests/validate-golem-scripts.sh, which defines the script consts /
# REAL_BASH / GIT_SCRUB and sources tests/lib/golem-sandbox.sh (which unsets
# the ambient orchestrator identity) first. The --fix cases borrow 100-mode-check.sh's _mode_worktree / pane
# footers and the relaunch case 88-handoff-relaunch.sh's due-golem fixtures,
# all sourced into the same shell. This fragment only DEFINES test functions.

OWNER_CLI="$SCRIPTS/golem-owner.sh"
RESOLVE_SCRIPT="$SCRIPTS/golem-resolve.sh"
_OW_REASON="ow-test-reason"
_OW_GATE="gate-1784398516-abcd"

# _ow_tmux <sandbox> — an owner-aware tmux stub. Knobs, read at call time:
#   OW_SESSIONS  space-separated live sessions (`ls`, `has-session`, kill)
#   OW_OWNERS    space-separated golem-N=<owner> (`@golem_orchestrator`)
#   OW_SB        the sandbox; `@golem_status_dir` answers $OW_SB/peer-status
# Knobs name golem IDs (`golem-7`); the stub lists and answers them under the
# sandbox's repo-scoped session names (#1357), the names the scripts target.
# capture-pane prints $OW_SB/pane.txt. Every send-keys is logged to
# send-keys.log and repaints the pane with a fresh counter line: a `-l` payload
# fills the composer, anything else empties it — so verify-send sees the pane
# change and verify-text sees the composer empty, the healthy-golem shape.
_ow_tmux() {
    local sb="$1"
    command mkdir -p "$sb/bin" "$sb/peer-status"
    command printf 'work output 0\n\n\342\235\257\302\240\n  \342\217\265\342\217\265 auto mode on (shift+tab to cycle)\n' >"$sb/pane.txt"
    local pfx
    pfx="$(sb_session "$sb" 0)"
    command printf '%s\n' "${pfx%0}" >"$sb/ow-pfx"
    command cat >"$sb/bin/tmux" <<'EOF'
#!/usr/bin/env bash
# Test stub (#1360): sessions and owners from env knobs; never a real server.
sb="$OW_SB"
P="$(cat "$sb/ow-pfx")"
# _id <target> — the golem ID a `=<session>[:]` target addresses, or "".
_id() {
    t="${1#=}"
    t="${t%:}"
    case "$t" in "$P"*) printf 'golem-%s\n' "${t#"$P"}" ;; esac
}
_owner() {
    for kv in $OW_OWNERS; do
        [ "${kv%%=*}" = "$1" ] && printf '%s\n' "${kv#*=}"
    done
    return 0
}
_live() {
    for s in $OW_SESSIONS; do [ "$s" = "$(_id "$1")" ] && return 0; done
    return 1
}
_repaint() {
    n=$(($(cat "$sb/ow-sends" 2>/dev/null || echo 0) + 1))
    printf '%s\n' "$n" >"$sb/ow-sends"
    printf 'work output %s\n\n\342\235\257\302\240%s\n  \342\217\265\342\217\265 auto mode on (shift+tab to cycle)\n' "$n" "$1" >"$sb/pane.txt"
}
# Pane/window-target commands reject `=name` without the colon, as real tmux
# does (#1416).
case "$1" in
    set-option | show-options | display-message | send-keys | capture-pane)
        _prev=""
        for _a in "$@"; do
            if [ "$_prev" = -t ]; then
                case "$_a" in =*:*) ;; =*) printf "can't find pane: %s\n" "$_a" >&2; exit 1 ;; esac
            fi
            _prev="$_a"
        done
        ;;
esac
case "$1" in
    ls) for s in $OW_SESSIONS; do printf '%s%s: 1 windows\n' "$P" "${s#golem-}"; done ;;
    has-session) _live "$3" || exit 1 ;;
    show-options)
        case "$5" in
            @golem_orchestrator) _owner "$(_id "$4")" ;;
            @golem_status_dir) printf '%s\n' "$sb/peer-status" ;;
        esac
        ;;
    capture-pane) cat "$sb/pane.txt" ;;
    send-keys)
        printf '%s\n' "$*" >>"$sb/send-keys.log"
        case " $* " in
            *" -l "*) _repaint typed ;;
            *) _repaint "" ;;
        esac
        ;;
    kill-session)
        printf '%s\n' "$*" >>"$sb/kill.log"
        _live "$3" && exit 0
        printf "can't find session: %s\n" "${3#=}" >&2
        exit 1
        ;;
esac
exit 0
EOF
    command chmod +x "$sb/bin/tmux"
}

# _ow_run <sandbox> <me> <script> [args...] — run <script> in the sandbox as
# orchestrator <me> (empty = no identity: a human) with the stub tmux on PATH.
# Identity is scrubbed first, so only what the case sets reaches the child:
# OW_PIN → GOLEM_ORCHESTRATOR, OW_GOLEM_ID → GOLEM_ID. OWNER_STATUS_DIR is left
# unset so the caller's feed resolves through the real status-dir join.
_ow_run() {
    local sb="$1" me="$2" script="$3"
    shift 3
    local idv=()
    [ -n "$me" ] && idv+=("CLAUDE_CODE_SESSION_ID=$me")
    [ -n "${OW_PIN:-}" ] && idv+=("GOLEM_ORCHESTRATOR=$OW_PIN")
    [ -n "${OW_GOLEM_ID:-}" ] && idv+=("GOLEM_ID=$OW_GOLEM_ID")
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uCLAUDE_CODE_SESSION_ID -uGOLEM_ORCHESTRATOR \
            -uBASH_ENV -uGOLEM_ID -uOWNER_STATUS_DIR \
            HOME="$sb" PATH="$sb/bin:$PATH" TMUX= \
            GOLEM_PLUGIN_PROBE="$sb/no-plugin-probe" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_BASE_REF="${OW_BASE_REF:-HEAD}" \
            GOLEM_WORKTREE_LOCAL_FILES="" \
            GOLEM_CARGO_CACHE_DIR="$sb/no-cargo-cache" \
            GOLEM_UV_CACHE_DIR="$sb/no-uv-cache" \
            CLAUDE_PROJECTS_DIR="$sb/projects" \
            OW_SB="$sb" OW_SESSIONS="${OW_SESSIONS:-}" OW_OWNERS="${OW_OWNERS:-}" \
            ${idv[@]+"${idv[@]}"} \
            "$REAL_BASH" "$script" "$@" 2>&1)" || RUN_RC=$?
}

# _ow_feeds_have <sandbox> <text> <label> — the override reached BOTH feeds: the
# caller's (the sandbox status dir) and the owner's (@golem_status_dir).
_ow_feeds_have() {
    local sb="$1" text="$2" label="$3"
    assert_contains "$(command cat "$sb/.worktrees/.status/feed.jsonl" 2>/dev/null)" \
        "$text" "$label: override logged to the caller's feed"
    assert_contains "$(command cat "$sb/peer-status/feed.jsonl" 2>/dev/null)" \
        "$text" "$label: override logged to the owner's feed"
}

# --- the library: identity, owner lookup, read view -------------------------

test_owner_identity_ladder() {
    local sb
    new_sandbox sb
    _ow_tmux "$sb"
    local OW_PIN=pin-1
    _ow_run "$sb" sess-1 "$OWNER_CLI" self
    assert_equals "pin-1" "$RUN_OUT" "GOLEM_ORCHESTRATOR beats CLAUDE_CODE_SESSION_ID"
    OW_PIN=""
    _ow_run "$sb" sess-1 "$OWNER_CLI" self
    assert_equals "sess-1" "$RUN_OUT" "CLAUDE_CODE_SESSION_ID is the fallback"
    _ow_run "$sb" "" "$OWNER_CLI" self
    assert_equals "" "$RUN_OUT" "no identity at all is empty (a human)"
    _ow_run "$sb" 'a b;c$(x)' "$OWNER_CLI" self
    assert_equals "abcx" "$RUN_OUT" "an id is sanitized to the safe alphabet"
}

test_owner_lookup_order() {
    local sb OW_SESSIONS OW_OWNERS
    new_sandbox sb
    _ow_tmux "$sb"
    OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-B"
    _ow_run "$sb" orch-A "$OWNER_CLI" of 7
    assert_equals "orch-B" "$RUN_OUT" "the tmux session option is the owner"
    OW_OWNERS=""
    _ow_run "$sb" orch-A "$OWNER_CLI" of golem-7
    assert_equals "unknown" "$RUN_OUT" "no option and no cache reads unknown"
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available — the status-cache fallback needs it"
        return 0
    fi
    command printf '{"orchestrator":"orch-C"}\n' >"$sb/.worktrees/.status/golem-7.json"
    _ow_run "$sb" orch-A "$OWNER_CLI" of 7
    assert_equals "orch-C" "$RUN_OUT" "the status cache is the fallback"
    OW_OWNERS="golem-7=orch-B"
    _ow_run "$sb" orch-A "$OWNER_CLI" of 7
    assert_equals "orch-B" "$RUN_OUT" "the tmux option beats the cache"
}

test_owner_list_default_vs_all() {
    local sb OW_SESSIONS OW_OWNERS
    new_sandbox sb
    _ow_tmux "$sb"
    OW_SESSIONS="golem-7 golem-8 golem-9" OW_OWNERS="golem-7=orch-A golem-8=orch-B"
    _ow_run "$sb" orch-A "$OWNER_CLI" list
    assert_contains "$RUN_OUT" "golem-7" "default view lists my golem"
    assert_contains "$RUN_OUT" "golem-9	unknown" "default view lists an unknown-owner golem"
    assert_not_contains "$RUN_OUT" "golem-8" "default view hides a peer's golem"
    _ow_run "$sb" orch-A "$OWNER_CLI" list --all
    assert_contains "$RUN_OUT" "golem-8	orch-B" "--all lists a peer's golem with its owner"
    _ow_run "$sb" "" "$OWNER_CLI" list
    assert_contains "$RUN_OUT" "golem-8" "a human sees the whole host"
}

# --- the guarded-write matrix -----------------------------------------------
#
# Each _ow_do_<x> <sandbox> <me> [--cross-owner <reason>] performs one guarded
# write against golem-7 (setting up whatever the write needs first), and each
# _ow_effect_<x> <sandbox> is true iff that write actually happened.

_ow_do_owner() { _ow_run "$1" "$2" "$OWNER_CLI" require 7 --action probe "${@:3}"; }
_ow_effect_owner() { [ "$RUN_RC" -eq 0 ]; }

_ow_do_send() { _ow_run "$1" "$2" "$MODE_CHECK" verify-send "${@:3}" 7 1 Enter; }
_ow_effect_send() { [ -s "$1/send-keys.log" ]; }

# Flag AFTER <N> here; _ow_do_send covers the before-<N> spelling.
_ow_do_text() { _ow_run "$1" "$2" "$MODE_CHECK" verify-text 7 "${@:3}" "go on"; }
_ow_effect_text() { [ -s "$1/send-keys.log" ]; }

_ow_do_answer() { _ow_run "$1" "$2" "$INBOX" answer golem-7 "$_OW_GATE" B "${@:3}"; }
_ow_effect_answer() { [ -f "$1/.worktrees/.status/inbox-golem-7.jsonl" ]; }

_ow_do_rm() {
    [ -d "$1/.worktrees/issue-7" ] || run_in "$1" "$WT_NEW" 7
    _ow_run "$1" "$2" "$WT_RM" 7 "${@:3}"
}
_ow_effect_rm() { [ ! -d "$1/.worktrees/issue-7" ]; }

# Not due (no worktree), so an allowed relaunch only reports its state; the
# printed `state=` line is the proof the guard let detection run at all.
_ow_do_relaunch() { _ow_run "$1" "$2" "$HANDOFF_RELAUNCH" relaunch 7 "${@:3}"; }
_ow_effect_relaunch() {
    case "$RUN_OUT" in *state=*) return 0 ;; esac
    return 1
}

_ow_do_resolve() { _ow_run "$1" "$2" "$RESOLVE_SCRIPT" 7 "${@:3}"; }
_ow_effect_resolve() { command grep -q 'RESOLVED:' "$1/.worktrees/.status/feed.jsonl" 2>/dev/null; }

# _ow_matrix <x> — the eight ownership scenarios against one guarded write.
_ow_matrix() {
    local x="$1" do="_ow_do_$1" effect="_ow_effect_$1" sb
    local OW_SESSIONS OW_OWNERS OW_GOLEM_ID=""

    # A peer's golem: refused, exit 4, nothing done.
    new_sandbox sb
    _ow_tmux "$sb"
    OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-B"
    "$do" "$sb" orch-A
    assert_exit 4 "$RUN_RC" "$x: a peer's golem is refused with exit 4"
    assert_contains "$RUN_OUT" "REFUSED" "$x: the refusal says so"
    assert_true "! $effect '$sb'" "$x: a refused write does nothing"

    # An unknown-owner (legacy) golem: refused too.
    new_sandbox sb
    _ow_tmux "$sb"
    OW_SESSIONS="golem-7" OW_OWNERS=""
    "$do" "$sb" orch-A
    assert_exit 4 "$RUN_RC" "$x: an unknown-owner golem is refused with exit 4"
    assert_contains "$RUN_OUT" "owner: unknown" "$x: the refusal names the owner as unknown"
    assert_true "! $effect '$sb'" "$x: a refused write on an unknown golem does nothing"

    # My own golem: allowed.
    new_sandbox sb
    _ow_tmux "$sb"
    OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-A"
    "$do" "$sb" orch-A
    assert_true "[ $RUN_RC -ne 4 ]" "$x: my own golem is not refused (rc=$RUN_RC)"
    assert_true "$effect '$sb'" "$x: the write on my own golem happens"

    # A peer's golem WITH an override: allowed and logged to both feeds.
    new_sandbox sb
    _ow_tmux "$sb"
    OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-B"
    "$do" "$sb" orch-A --cross-owner "$_OW_REASON"
    assert_true "[ $RUN_RC -ne 4 ]" "$x: --cross-owner lifts the refusal (rc=$RUN_RC)"
    assert_true "$effect '$sb'" "$x: the overridden write happens"
    _ow_feeds_have "$sb" "$_OW_REASON" "$x"

    # An override with no reason is a usage error, and does nothing.
    new_sandbox sb
    _ow_tmux "$sb"
    "$do" "$sb" orch-A --cross-owner ""
    assert_exit 2 "$RUN_RC" "$x: --cross-owner with an empty reason is rejected"
    assert_true "! $effect '$sb'" "$x: an empty-reason override does nothing"

    # Exemption: a human (no identity) is never refused.
    new_sandbox sb
    _ow_tmux "$sb"
    "$do" "$sb" ""
    assert_true "[ $RUN_RC -ne 4 ]" "$x: a human caller is not refused (rc=$RUN_RC)"
    assert_true "$effect '$sb'" "$x: the human's write happens"

    # Exemption: a golem acting on ITSELF.
    new_sandbox sb
    _ow_tmux "$sb"
    OW_GOLEM_ID=golem-7
    "$do" "$sb" orch-A
    assert_true "[ $RUN_RC -ne 4 ]" "$x: golem-7 acting on itself is not refused (rc=$RUN_RC)"
    assert_true "$effect '$sb'" "$x: the golem's write on itself happens"
    OW_GOLEM_ID=""

    # Exemption: a golem that does not exist (no session, no cache).
    new_sandbox sb
    _ow_tmux "$sb"
    OW_SESSIONS="" OW_OWNERS=""
    "$do" "$sb" orch-A
    assert_true "[ $RUN_RC -ne 4 ]" "$x: a nonexistent golem is not refused (rc=$RUN_RC)"
}

test_owner_guard_owner_require() { _ow_matrix owner; }
test_owner_guard_verify_send() { _ow_matrix send; }
test_owner_guard_verify_text() { _ow_matrix text; }
test_owner_guard_inbox_answer() { _ow_matrix answer; }
test_owner_guard_worktree_rm() { _ow_matrix rm; }
test_owner_guard_handoff_relaunch() { _ow_matrix relaunch; }
test_owner_guard_golem_resolve() { _ow_matrix resolve; }

# worktree-rm accepts the flag BEFORE <N> too, and its refusal leaves the branch
# and the session alone, not just the directory.
test_owner_worktree_rm_refusal_touches_nothing() {
    local sb OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-B"
    new_sandbox sb
    _ow_tmux "$sb"
    run_in "$sb" "$WT_NEW" 7
    _ow_run "$sb" orch-A "$WT_RM" 7
    assert_exit 4 "$RUN_RC" "worktree-rm on a peer's golem exits 4"
    assert_contains "$RUN_OUT" "nothing removed" "the refusal says nothing was removed"
    assert_true "[ -d '$sb/.worktrees/issue-7' ]" "the worktree directory still exists"
    assert_not_empty "$(/usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "$sb" branch --list feature/issue-7)" \
        "the branch still exists"
    assert_true "[ ! -e '$sb/kill.log' ]" "no kill-session was attempted"
    _ow_run "$sb" orch-A "$WT_RM" --cross-owner "$_OW_REASON" 7
    assert_exit 0 "$RUN_RC" "the before-<N> --cross-owner spelling tears it down"
    assert_true "[ ! -d '$sb/.worktrees/issue-7' ]" "the overridden teardown removed the worktree"
    assert_contains "$(command cat "$sb/kill.log" 2>/dev/null)" "=$(sb_session "$sb" 7)" "the overridden teardown killed the session"
}

# relaunch FORWARDS --cross-owner to its verify-text sends: on a due peer golem
# the override is the only way both sends can land, since verify-text applies
# the same guard. Without forwarding, /clear is refused and relaunch exits 1.
test_owner_relaunch_forwards_cross_owner() {
    _hr_need_jq || return 0
    local sb OW_SESSIONS="golem-42" OW_OWNERS="golem-42=orch-B"
    new_sandbox sb
    _ow_tmux "$sb"
    _hr_golem "$sb" 42 "$_HR_IDLE_HANDOFF" "$(_hr_state_open 42)"
    _ow_run "$sb" orch-A "$HANDOFF_RELAUNCH" relaunch 42
    assert_exit 4 "$RUN_RC" "relaunch of a due peer golem is refused with exit 4"
    assert_contains "$RUN_OUT" "NOT YOURS" "the relaunch refusal has its own message"
    assert_true "[ ! -e '$sb/send-keys.log' ]" "a refused relaunch sends nothing"
    _ow_run "$sb" orch-A "$HANDOFF_RELAUNCH" relaunch 42 --cross-owner "$_OW_REASON"
    assert_exit 0 "$RUN_RC" "relaunch --cross-owner relaunches a due peer golem"
    assert_contains "$(command cat "$sb/send-keys.log" 2>/dev/null)" "-l -- /clear" "/clear was sent"
    assert_contains "$(command cat "$sb/send-keys.log" 2>/dev/null)" "/workflow:next-issue 42" "the resume was sent"
    assert_contains "$(command cat "$sb/peer-status/feed.jsonl" 2>/dev/null)" "did verify-text on golem-42" \
        "the override was forwarded to verify-text and logged there"
}

# --- mode-check --fix never corrects a golem it does not own ---------------

# _ow_drift <sandbox> — golem-7 in plan mode past its planning phase.
_ow_drift() {
    _mode_worktree "$1" 7 2
    _pane_footer "$(_footer_plan)" >"$1/pane.txt"
}

test_owner_mode_fix_skips_peer_golem() {
    local sb OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-B" OW_BASE_REF=main
    new_sandbox sb
    _ow_tmux "$sb"
    _ow_drift "$sb"
    _ow_run "$sb" orch-A "$MODE_CHECK" --once --fix
    assert_contains "$RUN_OUT" "No live golem-* tmux sessions" "the default sweep does not even list a peer's golem"
    assert_true "[ ! -e '$sb/send-keys.log' ]" "default sweep: no keystroke to a peer's golem"
    _ow_run "$sb" orch-A "$MODE_CHECK" --once --fix --all
    assert_exit 1 "$RUN_RC" "--all --fix: a peer's uncorrected drift is unresolved (exit 1)"
    assert_contains "$RUN_OUT" "NOT corrected: owner is orch-B" "--all --fix reports the peer's drift instead of fixing it"
    assert_true "[ ! -e '$sb/send-keys.log' ]" "--all --fix: no keystroke to a peer's golem"
}

test_owner_mode_fix_skips_unknown_golem() {
    local sb OW_SESSIONS="golem-7" OW_OWNERS="" OW_BASE_REF=main
    new_sandbox sb
    _ow_tmux "$sb"
    _ow_drift "$sb"
    _ow_run "$sb" orch-A "$MODE_CHECK" --once --fix
    assert_exit 1 "$RUN_RC" "an unknown golem's uncorrected drift is unresolved (exit 1)"
    assert_contains "$RUN_OUT" "NOT corrected: owner is unknown" "the default sweep lists the unknown golem and reports it"
    assert_true "[ ! -e '$sb/send-keys.log' ]" "no keystroke to an unknown-owner golem"
}

# The control: the same fixture, owned by me, IS corrected — so the two cases
# above fail for the owner reason and not because the stub cannot fix.
test_owner_mode_fix_corrects_own_golem() {
    local sb OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-A" OW_BASE_REF=main
    new_sandbox sb
    _ow_tmux "$sb"
    _ow_drift "$sb"
    _ow_run "$sb" orch-A "$MODE_CHECK" --once --fix
    assert_exit 0 "$RUN_RC" "my own drifting golem is corrected (exit 0)"
    assert_contains "$RUN_OUT" "auto-corrected" "the correction is reported"
    assert_contains "$(command cat "$sb/send-keys.log" 2>/dev/null)" "BTab" "the mode-cycle keystroke was sent"
}

# A quote-bearing --action must not reach the no-jq hand-built feed line raw:
# one malformed line makes gate-watch's whole `jq -rs` feed read fail, so every
# pending gate drops off BLOCKED. Run the override with jq OFF the PATH and
# require each written line to parse.
test_owner_override_action_sanitized_without_jq() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq needed to PARSE the written line (the writer runs without it)"
        return 0
    fi
    local sb bin t line
    new_sandbox sb
    bin="$sb/nojq-bin"
    command mkdir -p "$bin" "$sb/feeds"
    for t in date mkdir; do command ln -s "$(command -v "$t")" "$bin/$t"; done
    /usr/bin/env -uBASH_ENV PATH="$bin" OWNER_STATUS_DIR="$sb/feeds" GOLEM_ORCHESTRATOR=me \
        "$BASH" -c '. "$1"; owner_log_override golem-7 peer "$2" "why"' _ \
        "$OWNER_CLI" 'x","event":"gate","y":"\' 2>/dev/null
    assert_file_exists "$sb/feeds/feed.jsonl" "the override was logged without jq"
    line="$(command cat "$sb/feeds/feed.jsonl" 2>/dev/null)"
    assert_equals "override" "$(command printf '%s' "$line" | jq -r '.event' 2>/dev/null)" \
        "the line parses and its event is NOT forged to gate"
    assert_contains "$(command printf '%s' "$line" | jq -r '.message' 2>/dev/null)" "did xevent:gatey: on golem-7" \
        "the action is reduced to its safe alphabet, not partially stripped"
}

# An override line carries `repo` like every notify-hook line (#1467): `golem`
# is golem-N, unique only per repo, so a cross-repo feed reader keys on
# (repo, golem). The key is the session name's (golem_repo_id), on both encoders.
test_owner_override_line_carries_repo() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq needed to PARSE the written line"
        return 0
    fi
    local sb bin t want mode line path
    new_sandbox sb
    want="$(sb_repo_id "$sb")"
    assert_not_empty "$want" "control: golem_repo_id resolved for the sandbox"
    bin="$sb/nojq-bin"
    command mkdir -p "$bin"
    for t in date mkdir git dirname basename cat sed tr; do
        command -v "$t" >/dev/null 2>&1 && command ln -sf "$(command -v "$t")" "$bin/$t"
    done
    for mode in jq nojq; do
        command rm -rf "$sb/feeds" && command mkdir -p "$sb/feeds"
        path="$PATH"
        [ "$mode" = nojq ] && path="$bin"
        (cd "$sb" && /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV PATH="$path" \
            OWNER_STATUS_DIR="$sb/feeds" GOLEM_ORCHESTRATOR=me \
            "$BASH" -c '. "$1"; owner_log_override golem-7 peer act "why"' _ "$OWNER_CLI") 2>/dev/null
        line="$(command cat "$sb/feeds/feed.jsonl" 2>/dev/null)"
        assert_equals "override" "$(command printf '%s' "$line" | jq -r '.event' 2>/dev/null)" \
            "$mode: control: the override line was written and parses"
        assert_equals "$want" "$(command printf '%s' "$line" | jq -r '.repo' 2>/dev/null)" \
            "$mode: the override line's repo is golem_repo_id — the session key"
    done
}

# An identity that is SET but sanitizes to nothing must fail CLOSED (#1360
# review cycle 2): empty means "a human", which would switch the guard off.
test_owner_invalid_identity_fails_closed() {
    local out rc
    out="$(/usr/bin/env -uBASH_ENV -uCLAUDE_CODE_SESSION_ID GOLEM_ORCHESTRATOR='$$$' \
        "$BASH" -c '. "$1"; owner_self' _ "$OWNER_CLI" 2>/dev/null)"
    assert_equals '!invalid' "$out" "a set-but-invalid pin yields the invalid sentinel, not empty"
    out="$(/usr/bin/env -uBASH_ENV -uGOLEM_ORCHESTRATOR CLAUDE_CODE_SESSION_ID='"/;' \
        "$BASH" -c '. "$1"; owner_self' _ "$OWNER_CLI" 2>/dev/null)"
    assert_equals '!invalid' "$out" "a set-but-invalid session id yields the invalid sentinel"
    local sb
    new_sandbox sb
    rc=0
    out="$(cd "$sb" && /usr/bin/env -uBASH_ENV -uCLAUDE_CODE_SESSION_ID GOLEM_ORCHESTRATOR='$$$' \
        "$LAUNCH" print 5 2>&1)" || rc=$?
    assert_equals "2" "$rc" "launch print refuses to stamp an invalid identity"
    assert_not_contains "$out" "!invalid" "the sentinel never reaches a printed launch line"
}

# The prose-only writes (#1360 AC2): rebase dispatch, train merges and the pool
# prune act through gh/git/the Workflow tool, so no script can refuse them —
# the protocol step that drives each one must run `golem-owner.sh require`
# first. A structural gate: dropping the step from any of these docs fails here,
# instead of silently turning that write back into an unguarded one.
test_owner_prose_writes_name_the_guard() {
    local skills="$SCRIPTS/../skills/orchestrate" f
    for f in SKILL.md train-protocol.md pool-train-protocol.md; do
        assert_file_exists "$skills/$f" "the protocol doc $f exists"
        # The full plugin-root path: a bare `golem-owner.sh` is not on PATH in a
        # marketplace install, so an agent following the step would skip it.
        assert_contains "$(command cat "$skills/$f" 2>/dev/null)" '${CLAUDE_PLUGIN_ROOT}/scripts/golem-owner.sh' \
            "$f spells the guard with its resolvable plugin-root path"
        assert_contains "$(command cat "$skills/$f" 2>/dev/null)" "a guard that cannot run" \
            "$f says a guard that cannot run stops the write"
        # Exit 2 (cannot check) must stop the step as well as exit 4 (#1554).
        assert_contains "$(command cat "$skills/$f" 2>/dev/null)" "any non-zero exit" \
            "$f stops on every non-zero exit, not on 4 alone"
    done
    assert_contains "$(command cat "$skills/ownership-protocol.md")" "any non-zero exit, stop" \
        "the protocol the others point to stops on every non-zero exit"
    # Each action as its own token: `rebase|train-merge` would read as a shell
    # PIPE to an agent copying it, and the pipe's 127 masks the guard's exit 4.
    assert_contains "$(command cat "$skills/pool-train-protocol.md")" '`--action rebase`' \
        "the pool names the rebase action as its own runnable token"
    assert_contains "$(command cat "$skills/pool-train-protocol.md")" '`--action train-merge`' \
        "the pool names the train-merge action as its own runnable token"
    assert_not_contains "$(command cat "$skills/pool-train-protocol.md")" "rebase|train-merge" \
        "no pipe-shaped alternation an agent could run literally"
    assert_contains "$(command cat "$skills/SKILL.md")" "--action rebase" "Phase R guards the rebase dispatch"
    assert_contains "$(command cat "$skills/train-protocol.md")" "--action train-merge" "the train guards each merge"
}

# owner_require itself under a set-but-invalid identity: the refusal path, not
# just the sentinel. It must refuse (exit 4) on a real-owner golem AND on an
# unknown one, and say why — a broken sentinel compare would read as a human.
test_owner_require_refuses_invalid_identity() {
    local sb OW_SESSIONS OW_OWNERS OW_GOLEM_ID="" OW_PIN='$$$'
    for OW_OWNERS in "golem-7=orch-B" ""; do
        new_sandbox sb
        _ow_tmux "$sb"
        OW_SESSIONS="golem-7"
        _ow_run "$sb" "" "$OWNER_CLI" require 7 --action probe
        assert_exit 4 "$RUN_RC" "an invalid identity is refused (owners: '${OW_OWNERS:-unknown}')"
        assert_contains "$RUN_OUT" "no valid id characters" "the refusal names the invalid identity"
    done
}

# On a git that cannot resolve the repo root, every ownership lookup comes back
# empty, and the guard read that as "no such golem" and allowed the write (#1554).
# It must refuse with exit 2 (cannot check), not 4 (not yours), and an override
# must not lift it, since neither feed could be found to log it. Each write is
# judged by its effect. The real-git run in the same sandbox is the control: it
# proves the golem was a peer's all along.
test_owner_guard_refuses_when_git_cannot_resolve() {
    local x sb why OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-B" OW_GOLEM_ID=""
    for x in owner send text answer rm relaunch resolve; do
        new_sandbox sb
        _ow_tmux "$sb"
        [ "$x" != rm ] || run_in "$sb" "$WT_NEW" 7
        write_old_git_stub "$sb/bin" || return 1
        "_ow_do_$x" "$sb" orch-A
        assert_exit 2 "$RUN_RC" "$x: an old git is refused with exit 2"
        # The two keystroke writes stop one step earlier, at the session name.
        case "$x" in
            send | text) why="repo root unresolvable" ;;
            *) why="cannot check who owns it" ;;
        esac
        assert_contains "$RUN_OUT" "$why" "$x: the refusal names the failed lookup"
        assert_true "! _ow_effect_$x '$sb'" "$x: a refused write does nothing on an old git"
        "_ow_do_$x" "$sb" orch-A --cross-owner "$_OW_REASON"
        assert_exit 2 "$RUN_RC" "$x: --cross-owner does not lift it"
        assert_true "! _ow_effect_$x '$sb'" "$x: the override does nothing on an old git"
        command rm -f "$sb/bin/git"
        "_ow_do_$x" "$sb" orch-A
        assert_exit 4 "$RUN_RC" "$x: control: the real git refuses the same golem with exit 4"
    done
}

# The same failure with no git on PATH at all, on a golem known only from its
# status cache.
test_owner_guard_refuses_when_git_is_missing() {
    local sb t bin OW_SESSIONS="" OW_OWNERS=""
    new_sandbox sb
    bin="$sb/nogit-bin"
    command mkdir -p "$bin"
    for t in date mkdir dirname basename cat sed tr; do
        command ln -s "$(command -v "$t")" "$bin/$t"
    done
    command printf '{"orchestrator":"orch-B"}\n' >"$sb/.worktrees/.status/golem-7.json"
    PATH="$bin" _ow_run "$sb" orch-A "$OWNER_CLI" require 7 --action probe
    assert_exit 2 "$RUN_RC" "a missing git is refused with exit 2"
    assert_contains "$RUN_OUT" "git is missing" "the refusal names the missing git"
    _ow_run "$sb" orch-A "$OWNER_CLI" require 7 --action probe
    assert_exit 4 "$RUN_RC" "control: with git the same cached golem is refused with exit 4"
}

# A current git can fail inside a repo too, and none of these may read as "outside
# a repo" (#1554): a refusal such as dubious ownership, a git that dies silently,
# and a damaged or dangling .git, for which git prints its ordinary not-a-repository message.
test_owner_guard_refuses_when_git_fails_in_repo() {
    local how sb OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-B"
    for how in dubious silent damaged dangling; do
        new_sandbox sb
        _ow_tmux "$sb"
        case "$how" in
            dubious) command printf '#!%s\necho "fatal: detected dubious ownership in repository" >&2\nexit 128\n' "$REAL_BASH" >"$sb/bin/git" ;;
            silent) command printf '#!%s\nexit 1\n' "$REAL_BASH" >"$sb/bin/git" ;;
            damaged) command mv "$sb/.git/HEAD" "$sb/HEAD.saved" ;;
            dangling) command mv "$sb/.git" "$sb/git.saved" && command ln -s "$sb/gone" "$sb/.git" ;;
        esac
        [ ! -e "$sb/bin/git" ] || command chmod +x "$sb/bin/git"
        _ow_do_owner "$sb" orch-A
        assert_exit 2 "$RUN_RC" "$how: a git that fails inside a repo is refused with exit 2"
        assert_contains "$RUN_OUT" "cannot read this repository" "$how: the refusal names the cause"
        # From a subdirectory: only the walk up the parents finds a damaged .git.
        command mkdir -p "$sb/sub/dir"
        _ow_run "$sb" orch-A -c 'cd sub/dir && . "$1" && owner_require 7 probe' _ "$OWNER_CLI"
        assert_exit 2 "$RUN_RC" "$how: refused from a subdirectory too"
        command rm -f "$sb/bin/git"
        case "$how" in
            damaged) command mv "$sb/HEAD.saved" "$sb/.git/HEAD" ;;
            dangling) command rm -f "$sb/.git" && command mv "$sb/git.saved" "$sb/.git" ;;
        esac
        _ow_do_owner "$sb" orch-A
        assert_exit 4 "$RUN_RC" "$how: control: once git works the golem is refused as a peer's"
    done
}

# A bare repo has no .git entry for the walk to find, so a damaged one read as
# "outside a repo" (#1554). repo_root supports bare hosts, so the guard must too.
test_owner_guard_refuses_in_damaged_bare_repo() {
    local dir gone cwd OW_SESSIONS="" OW_OWNERS=""
    dir="$(command mktemp -d "$WORKDIR/bare-owner.XXXXXX")" || return 1
    command git init -q --bare "$dir/host.git" || return 1
    command mkdir -p "$dir/host.git/.worktrees/.status"
    command printf '{"orchestrator":"orch-B"}\n' >"$dir/host.git/.worktrees/.status/golem-7.json"
    for gone in HEAD objects refs; do
        command mv "$dir/host.git/$gone" "$dir/saved"
        for cwd in host.git host.git/hooks; do
            command mkdir -p "$dir/$cwd"
            _ow_run "$dir" orch-A -c 'cd "$2" && . "$1" && owner_require 7 probe' _ "$OWNER_CLI" "$cwd"
            assert_exit 2 "$RUN_RC" "no $gone: a damaged bare repo is refused with exit 2 from $cwd"
        done
        command mv "$dir/saved" "$dir/host.git/$gone"
        _ow_run "$dir" orch-A -c 'cd host.git && . "$1" && owner_require 7 probe' _ "$OWNER_CLI"
        assert_exit 4 "$RUN_RC" "no $gone: control: once repaired the golem is refused as a peer's"
    done
    # A dangling symlink still marks a bare repo, even with a second entry gone.
    command rm -rf "$dir/host.git/HEAD" "$dir/host.git/refs"
    command ln -s "$dir/gone" "$dir/host.git/HEAD"
    _ow_run "$dir" orch-A -c 'cd host.git && . "$1" && owner_require 7 probe' _ "$OWNER_CLI"
    assert_exit 2 "$RUN_RC" "a dangling HEAD plus objects is still a damaged bare repo"
    # One entry alone is an ordinary directory, not a repo: still nothing to own.
    for gone in HEAD objects refs; do
        command mkdir -p "$dir/plain-$gone/$gone" "$dir/plain-$gone/sub"
        _ow_run "$dir" orch-A -c 'cd "$2" && . "$1" && owner_require 7 probe' _ "$OWNER_CLI" "plain-$gone/sub"
        assert_exit 0 "$RUN_RC" "a directory holding only $gone is outside any repo"
    done
}

# The refusal must stay narrow: who was exempt before #1554 still is.
test_owner_guard_old_git_keeps_exemptions() {
    local sb nogit OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-B" OW_GOLEM_ID=""
    new_sandbox sb
    _ow_tmux "$sb"
    write_old_git_stub "$sb/bin" || return 1
    _ow_do_owner "$sb" ""
    assert_exit 0 "$RUN_RC" "a human is still allowed on an old git"
    OW_GOLEM_ID=golem-7
    _ow_do_owner "$sb" orch-A
    assert_exit 0 "$RUN_RC" "golem-7 acting on itself is still allowed on an old git"
    OW_GOLEM_ID=""
    nogit="$(command mktemp -d "$WORKDIR/nogit-owner.XXXXXX")" || return 1
    write_old_git_stub "$nogit/bin" || return 1
    _ow_do_owner "$nogit" orch-A
    assert_exit 0 "$RUN_RC" "outside any repo there is nothing to own, even on an old git"
    command rm -f "$nogit/bin/git"
    _ow_do_owner "$nogit" orch-A
    assert_exit 0 "$RUN_RC" "outside any repo there is nothing to own on the real git"
}

# The two reads (#1561): with no repo root `of` printed `unknown` at exit 0 and
# `list` nothing at exit 1, so a caller reading stdout took a failed lookup for an
# answer.
# stdout is captured alone, since that is what a caller reads. The golem is a
# peer's, live, so the real-git control proves there was an owner to miss.
test_owner_reads_refuse_without_a_repo_root() {
    local why dir sb nogit cmd want OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-B"
    new_sandbox sb
    _ow_tmux "$sb"
    write_old_git_stub "$sb/bin" || return 1
    nogit="$(command mktemp -d "$WORKDIR/nogit-reads.XXXXXX")" || return 1
    for why in "old git" "outside a repo"; do
        dir="$sb"
        [ "$why" = "old git" ] || dir="$nogit"
        for cmd in "of 7" "list" "list --all"; do
            # shellcheck disable=SC2086 # a subcommand plus its arguments
            _ow_run "$dir" orch-A "$OWNER_CLI" $cmd
            assert_exit 2 "$RUN_RC" "$why: $cmd exits 2"
            assert_contains "$RUN_OUT" "golem-owner: not inside a git repository, or git is older than 2.31" \
                "$why: $cmd names the cause"
            # shellcheck disable=SC2086
            _ow_run "$dir" orch-A -c '"$BASH" "$@" 2>/dev/null' _ "$OWNER_CLI" $cmd
            assert_equals "" "$RUN_OUT" "$why: $cmd prints nothing on stdout"
        done
        _ow_run "$dir" orch-A "$OWNER_CLI" self
        assert_exit 0 "$RUN_RC" "$why: self needs no repo root"
        assert_equals "orch-A" "$RUN_OUT" "$why: self still prints the id"
    done
    command rm -f "$sb/bin/git"
    for cmd in "of 7" "list --all"; do
        want="orch-B"
        [ "$cmd" = "of 7" ] || want="golem-7	orch-B"
        # shellcheck disable=SC2086
        _ow_run "$sb" orch-A "$OWNER_CLI" $cmd
        assert_exit 0 "$RUN_RC" "control: $cmd exits 0 on the real git"
        assert_equals "$want" "$RUN_OUT" "control: $cmd finds the owner on the real git"
    done
    _ow_run "$sb" orch-A "$OWNER_CLI" of 987654
    assert_exit 0 "$RUN_RC" "control: a golem with no recorded owner still exits 0"
    assert_equals "unknown" "$RUN_OUT" "control: it still reads unknown"
}
