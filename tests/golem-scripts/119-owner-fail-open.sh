# shellcheck shell=bash
# The ownership guard's fail-open edges (#1373) — golem helper-script tests.
#
# owner_require allows a write when there is nothing to own. These cases pin the
# places where "nothing to own" was only a failed look: a tmux that could not
# answer, a GOLEM_ID nobody checked, an override log written wherever a tmux
# option pointed, and a prose guard step whose test passed without the step.
#
# Sourced by tests/validate-golem-scripts.sh. Reuses _ow_tmux / _ow_run from
# 115-owner.sh and _rt_need_tmux / _rt_tmux from 116-owner-real-tmux.sh, all
# sourced into the same shell. This fragment only DEFINES test functions.

# _edge_no_tmux_bin <dir> — a PATH directory with what the guard needs, minus tmux.
_edge_no_tmux_bin() {
    local t
    command mkdir -p "$1"
    for t in git jq date mkdir dirname basename cat sed tr cksum awk; do
        command -v "$t" >/dev/null 2>&1 && command ln -sf "$(command -v "$t")" "$1/$t"
    done
    return 0
}

# _edge_failing_tmux <sandbox> <message> — a tmux whose every call fails with it.
_edge_failing_tmux() {
    command mkdir -p "$1/bin"
    command printf '%s\n' "$2" >"$1/tmux-error"
    command printf '#!%s\ncat "%s" >&2\nexit 1\n' "$REAL_BASH" "$1/tmux-error" >"$1/bin/tmux"
    command chmod +x "$1/bin/tmux"
}

# _edge_require <sandbox> <PATH> <TMUX> [require args...] — golem-owner.sh require 7
# as orch-A with exactly that PATH and TMUX. Sets RUN_RC / RUN_OUT.
_edge_require() {
    local sb="$1" path="$2" tm="$3"
    shift 3
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV -uGOLEM_ID -uGOLEM_ORCHESTRATOR \
            -uOWNER_STATUS_DIR -uTMUX_PANE \
            HOME="$sb" PATH="$path" TMUX="$tm" TMUX_TMPDIR="$SANDBOX_TMUX_DIR" \
            CLAUDE_CODE_SESSION_ID="${EDGE_ME-orch-A}" \
            GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
            "$REAL_BASH" "$OWNER_CLI" require 7 --action probe "$@" 2>&1)" || RUN_RC=$?
}

_edge_feed() { command cat "$1/.worktrees/.status/feed.jsonl" 2>/dev/null; }

# The cache still names the owner when tmux cannot, so the write is refused.
test_owner_absent_tmux_still_refuses_cached_peer() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available — the status-cache fallback needs it"
        return 0
    fi
    local sb
    new_sandbox sb
    _edge_no_tmux_bin "$sb/no-tmux"
    assert_true "! PATH='$sb/no-tmux' command -v tmux" "control: tmux is off this PATH"
    command printf '{"orchestrator":"orch-B"}\n' >"$sb/.worktrees/.status/golem-7.json"
    _edge_require "$sb" "$sb/no-tmux" ""
    assert_exit 4 "$RUN_RC" "tmux off PATH: a cached peer's golem is refused"
    assert_contains "$RUN_OUT" "owner: orch-B" "the refusal names the cached owner"
}

test_owner_tmux_probe_outcomes() {
    local sb msg nogit
    # The server answered: nothing to own, and nothing to say.
    new_sandbox sb
    _ow_tmux "$sb"
    OW_SESSIONS="" _ow_run "$sb" orch-A "$OWNER_CLI" require 7 --action probe
    assert_exit 0 "$RUN_RC" "a server that answers: an absent golem is allowed"
    assert_equals "" "$RUN_OUT" "a server that answers: no note"
    assert_equals "" "$(_edge_feed "$sb")" "a server that answers: no feed line"

    # So is a server with no sessions, even one that exits non-zero saying so.
    new_sandbox sb
    _edge_failing_tmux "$sb" "no sessions"
    _edge_require "$sb" "$sb/bin:$PATH" ""
    assert_exit 0 "$RUN_RC" "'no sessions': allowed"
    assert_equals "" "$RUN_OUT$(_edge_feed "$sb")" "'no sessions': no note and no feed line"

    # No tmux, or no server: allowed (a solo teardown looks the same), but noted.
    new_sandbox sb
    _edge_no_tmux_bin "$sb/no-tmux"
    _edge_require "$sb" "$sb/no-tmux" ""
    assert_exit 0 "$RUN_RC" "tmux off PATH, no cache: allowed"
    assert_contains "$RUN_OUT" "UNVERIFIED probe on golem-7" "tmux off PATH: the note says it is unverified"
    assert_contains "$(_edge_feed "$sb")" "UNVERIFIED: orch-A did probe on golem-7" "tmux off PATH: logged to my feed"
    assert_contains "$(_edge_feed "$sb")" '"event":"override"' "the line is an override event, never a gate"
    for msg in "no server running on /tmp/tmux-1/default" \
        "error connecting to /tmp/tmux-1/default (No such file or directory)" \
        "error connecting to /tmp/tmux-1/default (Connection refused)"; do
        new_sandbox sb
        _edge_failing_tmux "$sb" "$msg"
        _edge_require "$sb" "$sb/bin:$PATH" ""
        assert_exit 0 "$RUN_RC" "'$msg': allowed"
        assert_contains "$(_edge_feed "$sb")" "UNVERIFIED" "'$msg': logged"
        # Inside tmux the same message means our own server is unreachable.
        _edge_require "$sb" "$sb/bin:$PATH" "/tmp/tmux-1/default,1,0"
        assert_exit 2 "$RUN_RC" "'$msg' with TMUX set: refused"
    done

    # tmux could not answer: refused, and an override does not lift it.
    for msg in "error connecting to /tmp/tmux-1/default (Permission denied)" \
        "open terminal failed: protocol version mismatch" ""; do
        new_sandbox sb
        _edge_failing_tmux "$sb" "$msg"
        _edge_require "$sb" "$sb/bin:$PATH" ""
        assert_exit 2 "$RUN_RC" "'$msg': refused with exit 2"
        assert_contains "$RUN_OUT" "cannot check who owns it: tmux" "'$msg': the refusal names tmux"
        if [ -n "$msg" ]; then
            assert_contains "$RUN_OUT" "$msg" "'$msg': tmux's own reason is shown"
        else
            assert_equals "1" "$(printf '%s\n' "$RUN_OUT" | command awk 'END { print NR }')" "no reason from tmux: no blank reason line"
        fi
        _edge_require "$sb" "$sb/bin:$PATH" "" --cross-owner "$_OW_REASON"
        assert_exit 2 "$RUN_RC" "'$msg': --cross-owner does not lift it"
        EDGE_ME="" _edge_require "$sb" "$sb/bin:$PATH" ""
        assert_exit 0 "$RUN_RC" "'$msg': a human is never refused"
    done
    new_sandbox sb
    _edge_no_tmux_bin "$sb/no-tmux"
    _edge_require "$sb" "$sb/no-tmux" "/tmp/tmux-1/default,1,0"
    assert_exit 2 "$RUN_RC" "TMUX set but tmux off PATH: refused"
    assert_contains "$RUN_OUT" "tmux is not on PATH" "the refusal names the missing tmux"

    # Outside any repo there is nothing to own, whatever tmux says.
    nogit="$(command mktemp -d "$WORKDIR/nogit-probe.XXXXXX")" || return 1
    _edge_failing_tmux "$nogit" "error connecting to x (Permission denied)"
    _edge_require "$nogit" "$nogit/bin:$PATH" ""
    assert_exit 0 "$RUN_RC" "outside a repo a failing tmux refuses nothing"
}

# The messages above are copies. This asks the real tmux for them, so a tmux that
# rewords one fails here instead of silently changing the verdict.
test_owner_real_tmux_probe_outcomes() {
    _rt_need_tmux || return 0
    local sb srv
    new_sandbox sb
    srv="$SANDBOX_TMUX_DIR"
    _edge_require "$sb" "$PATH" ""
    assert_exit 0 "$RUN_RC" "real tmux, no server: allowed"
    assert_contains "$RUN_OUT" "UNVERIFIED" "real tmux, no server: noted"
    _edge_require "$sb" "$PATH" "$srv/gone,1,0"
    assert_exit 2 "$RUN_RC" "real tmux, TMUX names a dead socket: refused"
    /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$srv" tmux new-session -d -s other "sleep 60"
    _edge_require "$sb" "$PATH" ""
    assert_exit 0 "$RUN_RC" "real tmux, live server: allowed"
    assert_equals "" "$RUN_OUT" "real tmux, live server: silent"
    /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$srv" tmux kill-server 2>/dev/null || true
}

# _edge_self <sandbox> <pane-session> — require on golem-7, a live peer's golem, with
# GOLEM_ID=golem-7 from a pane whose session is <pane-session>. An empty
# <pane-session> makes list-panes fail, `blank` makes it succeed without this
# pane, and `none` empties TMUX_PANE. Knobs: EDGE_ME (identity), EDGE_TMUX (TMUX),
# EDGE_LIVE (live sessions), EDGE_OWNERS (stamped owners), EDGE_PATH (PATH).
_edge_self() {
    local sb="$1" pane="%3"
    [ "$2" != none ] || pane=""
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV -uGOLEM_ORCHESTRATOR -uOWNER_STATUS_DIR \
            HOME="$sb" PATH="${EDGE_PATH-$sb/self-bin:$sb/bin:$PATH}" TMUX="${EDGE_TMUX-/tmp/t,1,0}" TMUX_PANE="$pane" \
            GOLEM_ID=golem-7 CLAUDE_CODE_SESSION_ID="${EDGE_ME-orch-A}" EDGE_PANE_SESSION="$2" \
            GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
            OW_SB="$sb" OW_SESSIONS="${EDGE_LIVE-golem-7}" OW_OWNERS="${EDGE_OWNERS-golem-7=orch-B}" \
            "$REAL_BASH" "$OWNER_CLI" require 7 --action probe 2>&1)" || RUN_RC=$?
}

test_owner_golem_id_is_checked_against_the_pane() {
    local sb
    new_sandbox sb
    _ow_tmux "$sb"
    command mkdir -p "$sb/self-bin"
    command cat >"$sb/self-bin/tmux" <<'STUB'
#!/usr/bin/env bash
# Answers with the pane's session; everything else goes to the owner stub.
if [ "$1" = list-panes ]; then
    [ "$2" = -a ] && [ -n "$EDGE_PANE_SESSION" ] || exit 1
    [ "$EDGE_PANE_SESSION" != blank ] || exit 0
    printf '%%3 %s\n' "$EDGE_PANE_SESSION"
    exit 0
fi
exec "$OW_SB/bin/tmux" "$@"
STUB
    command chmod +x "$sb/self-bin/tmux"

    _edge_self "$sb" "$(sb_session "$sb" 7)"
    assert_exit 0 "$RUN_RC" "the golem in its own session is exempt"
    assert_equals "" "$RUN_OUT" "a proven self is silent"
    assert_equals "" "$(_edge_feed "$sb")" "a proven self logs nothing"

    _edge_self "$sb" "$(sb_session "$sb" 8)"
    assert_exit 4 "$RUN_RC" "GOLEM_ID set in another session is not an exemption"
    assert_contains "$RUN_OUT" "not in its tmux session" "the refusal explains the mismatch"

    # The mismatch on a golem that does not exist: nothing to own, and the
    # mismatch must not read as a tmux that could not answer.
    EDGE_LIVE="" _edge_self "$sb" "$(sb_session "$sb" 8)"
    assert_exit 0 "$RUN_RC" "a mismatch on an absent golem is allowed"
    assert_contains "$RUN_OUT" "not in its tmux session" "a mismatch on an absent golem is still reported"
    assert_not_contains "$RUN_OUT$(_edge_feed "$sb")" "UNVERIFIED" "a mismatch on an absent golem is not unverified"

    # A human is allowed without a note, as everywhere else.
    EDGE_ME="" _edge_self "$sb" ""
    assert_exit 0 "$RUN_RC" "unreadable pane, human caller: allowed"
    assert_equals "" "$RUN_OUT$(_edge_feed "$sb")" "unreadable pane, human caller: silent"

    EDGE_TMUX="" _edge_self "$sb" "$(sb_session "$sb" 7)"
    assert_exit 0 "$RUN_RC" "TMUX empty: the exemption stays"
    assert_contains "$RUN_OUT" "UNVERIFIED" "TMUX empty: noted"

    local how
    for how in "" none blank; do
        command rm -f "$sb/.worktrees/.status/feed.jsonl"
        _edge_self "$sb" "$how"
        assert_exit 0 "$RUN_RC" "unreadable pane ('$how'): the exemption stays"
        assert_contains "$RUN_OUT" "UNVERIFIED" "unreadable pane ('$how'): noted"
        assert_contains "$(_edge_feed "$sb")" "UNVERIFIED: orch-A did probe on golem-7" "unreadable pane ('$how'): logged"
    done

    # Neither tmux's absence nor an unresolvable session name is a mismatch.
    local nogit
    _edge_no_tmux_bin "$sb/no-tmux"
    EDGE_PATH="$sb/no-tmux" _edge_self "$sb" "$(sb_session "$sb" 7)"
    assert_exit 0 "$RUN_RC" "TMUX set, tmux off PATH: the exemption stays"
    assert_contains "$RUN_OUT" "UNVERIFIED" "TMUX set, tmux off PATH: noted"
    nogit="$(command mktemp -d "$WORKDIR/nogit.XXXXXX")" || return 1
    EDGE_PATH="$sb/self-bin:$PATH" _edge_self "$nogit" "$(sb_session "$sb" 7)"
    assert_exit 0 "$RUN_RC" "readable pane outside a repo: the exemption stays"
    assert_contains "$RUN_OUT" "UNVERIFIED" "readable pane outside a repo: noted"
}

# The owner learns of an unverified self-exemption on its golem (#1825). The write
# is allowed in every case here; only who gets the line differs.
test_owner_unverified_self_reaches_the_owner() {
    local sb how line="UNVERIFIED: orch-A did probe on golem-7" peer
    for how in peer mine unknown human feeddir symlink; do
        new_sandbox sb
        _ow_tmux "$sb"
        peer="$sb/peer-status/feed.jsonl"
        case "$how" in
            peer) EDGE_TMUX="" _edge_self "$sb" none ;;
            mine) EDGE_OWNERS="golem-7=orch-A" EDGE_TMUX="" _edge_self "$sb" none ;;
            unknown) EDGE_OWNERS="" EDGE_TMUX="" _edge_self "$sb" none ;;
            human) EDGE_ME="" EDGE_TMUX="" _edge_self "$sb" none ;;
            feeddir) # a directory in the feed's place fails for root too
                command mkdir "$peer"
                EDGE_TMUX="" _edge_self "$sb" none
                ;;
            symlink)
                command ln -s "$sb/victim" "$peer"
                EDGE_TMUX="" _edge_self "$sb" none
                ;;
        esac
        assert_exit 0 "$RUN_RC" "$how: the write is allowed"
        if [ "$how" = human ]; then
            assert_equals "" "$RUN_OUT$(_edge_feed "$sb")" "human: silent"
        else
            assert_contains "$(_edge_feed "$sb")" "$line" "$how: my feed has the line"
        fi
        case "$how" in
            peer)
                assert_equals "$(_edge_feed "$sb")" "$(command cat "$peer" 2>/dev/null)" "peer: the owner's feed has the same single line"
                assert_not_contains "$RUN_OUT" "NOT logged" "peer: nothing is reported as skipped"
                ;;
            feeddir | symlink)
                assert_contains "$RUN_OUT" "NOT logged to its owner's feed" "$how: the skipped feed is reported"
                assert_true "[ ! -e '$sb/victim' ]" "$how: nothing is written through a link"
                ;;
            *)
                assert_true "[ ! -e '$peer' ]" "$how: the other feed gets nothing"
                assert_not_contains "$RUN_OUT" "NOT logged" "$how: no skipped feed is reported"
                ;;
        esac
    done
}

# A jq that is on PATH but fails, or exits 0 printing nothing, must not abort the
# allowed write under set -e, nor leave a blank line that reads as logged (#1825).
# Both writers share the builder.
test_owner_failing_jq_still_logs_the_line() {
    local sb how want run rc
    for run in unverified:3 unverified:0 override:3 override:0; do
        how="${run%:*}"
        rc="${run#*:}"
        new_sandbox sb
        _ow_tmux "$sb"
        command printf '#!%s\nexit %s\n' "$REAL_BASH" "$rc" >"$sb/bin/jq"
        command chmod +x "$sb/bin/jq"
        if [ "$how" = unverified ]; then
            want="UNVERIFIED: orch-A did probe on golem-7"
            EDGE_TMUX="" _edge_self "$sb" none
        else
            want="CROSS-OWNER: orch-A did probe on golem-7"
            OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-B" \
                _ow_run "$sb" orch-A "$OWNER_CLI" require 7 --action probe --cross-owner "$_OW_REASON"
        fi
        assert_exit 0 "$RUN_RC" "$how, jq exits $rc: the write is allowed"
        _ow_feeds_have "$sb" "\"event\":\"override\",\"message\":\"$want" "$how, silent jq exits $rc"
    done
}

# Only the status cache names the owner when tmux is gone, and it holds no feed
# path. The caller is told the owner was not reached.
test_owner_unverified_self_reports_an_unreachable_owner() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available — the status-cache fallback needs it"
        return 0
    fi
    local sb
    new_sandbox sb
    _edge_no_tmux_bin "$sb/no-tmux"
    command printf '{"orchestrator":"orch-B"}\n' >"$sb/.worktrees/.status/golem-7.json"
    EDGE_PATH="$sb/no-tmux" _edge_self "$sb" none
    assert_exit 0 "$RUN_RC" "cached owner, no tmux: the write is allowed"
    assert_contains "$(_edge_feed "$sb")" "UNVERIFIED: orch-A" "cached owner, no tmux: my feed has the line"
    assert_contains "$RUN_OUT" "NOT logged to its owner's feed: no @golem_status_dir could be read for orch-B" \
        "cached owner, no tmux: the unreached owner is named"
}

# The note is best-effort: a feed that cannot be written is reported, and never
# turns an allowed action into a refusal.
test_owner_unwritable_feed_never_refuses() {
    local sb
    new_sandbox sb
    _edge_no_tmux_bin "$sb/no-tmux"
    command mkdir "$sb/.worktrees/.status/feed.jsonl"
    _edge_require "$sb" "$sb/no-tmux" ""
    assert_exit 0 "$RUN_RC" "unwritable feed, unverified write: still allowed"
    assert_contains "$RUN_OUT" "NOT logged there" "unwritable feed, unverified write: reported"

    # The status dir itself cannot be created: a file is in its place.
    new_sandbox sb
    _edge_no_tmux_bin "$sb/no-tmux"
    command rm -rf "$sb/.worktrees/.status"
    : >"$sb/.worktrees/.status"
    _edge_require "$sb" "$sb/no-tmux" ""
    assert_exit 0 "$RUN_RC" "no status dir: still allowed"
    assert_contains "$RUN_OUT" "NOT logged there" "no status dir: reported"

    # Nor resolved: outside a repo the GOLEM_ID exemption still notes the write.
    local nogit
    nogit="$(command mktemp -d "$WORKDIR/nogit-feed.XXXXXX")" || return 1
    EDGE_TMUX="" _edge_self "$nogit" none
    assert_exit 0 "$RUN_RC" "unresolvable status dir: still allowed"
    assert_contains "$RUN_OUT" "UNVERIFIED" "unresolvable status dir: noted"
    assert_contains "$RUN_OUT" "NOT logged to my feed" "unresolvable status dir: reported"
}

# An override goes ahead whichever feed fails, and its closing line says `logged`
# only when some feed took the line. The CLI runs under set -e, so an append whose
# status leaks refuses the action here.
test_owner_override_reports_unwritable_feeds() {
    if [ "$(command id -u)" = "0" ]; then
        skip_test "running as root — a read-only directory does not block the write"
        return 0
    fi
    local sb how mine theirs
    for how in none mine theirs both; do
        new_sandbox sb
        _ow_tmux "$sb"
        mine="$sb/.worktrees/.status"
        theirs="$sb/peer-status"
        case "$how" in mine | both) command mkdir "$mine/feed.jsonl" ;; esac
        # Read-only, so it passes the @golem_status_dir check and fails the append.
        case "$how" in theirs | both) command chmod 555 "$theirs" ;; esac
        OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-B" \
            _ow_run "$sb" orch-A "$OWNER_CLI" require 7 --action probe --cross-owner "$_OW_REASON"
        command chmod 755 "$theirs"
        assert_exit 0 "$RUN_RC" "$how unwritable: the override goes ahead"
        case "$how" in
            mine | both) assert_contains "$RUN_OUT" ".status/feed.jsonl, so this action is NOT logged there" "$how unwritable: my feed is reported" ;;
            *) assert_contains "$(_edge_feed "$sb")" "CROSS-OWNER: orch-A" "$how unwritable: my feed has the line" ;;
        esac
        case "$how" in
            theirs | both) assert_contains "$RUN_OUT" "$theirs/feed.jsonl, so this action is NOT logged there" "$how unwritable: the owner's feed is reported" ;;
            *) assert_contains "$(command cat "$theirs/feed.jsonl" 2>/dev/null)" "CROSS-OWNER: orch-A" "$how unwritable: the owner's feed has the line" ;;
        esac
        if [ "$how" = both ]; then
            assert_contains "$RUN_OUT" "(owner: orch-B) — NOT recorded in any feed: $_OW_REASON" "both unwritable: the closing line says so"
            assert_not_contains "$RUN_OUT" "— logged:" "both unwritable: nothing claims it was logged"
        else
            assert_contains "$RUN_OUT" "(owner: orch-B) — logged: $_OW_REASON" "$how unwritable: a feed has it, so the closing line says logged"
        fi
    done
}

# The unverified line goes through the no-jq hand-built JSON too, where a quote in
# the action would forge an event or break the whole feed read.
test_owner_unverified_line_is_safe_without_jq() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq needed to PARSE the written line (the writer runs without it)"
        return 0
    fi
    local sb line
    new_sandbox sb
    _edge_no_tmux_bin "$sb/bare"
    command rm -f "$sb/bare/jq"
    _edge_require "$sb" "$sb/bare" "" --action 'x","event":"gate","y":"\'
    assert_exit 0 "$RUN_RC" "no tmux and no jq: allowed"
    line="$(_edge_feed "$sb")"
    assert_equals "override" "$(command printf '%s' "$line" | jq -r '.event' 2>/dev/null)" \
        "the line parses and its event is not forged"
    assert_contains "$line" "did xevent:gatey: on golem-7" "the action is reduced to its safe alphabet"
}

# The stub above answers what the test tells it to. This asks a real tmux for the
# pane's sessions, so a wrong flag or format string fails here. Viewer sessions
# grouped with the golem's share its pane, and must not hide it. tmux lists sessions
# by name, so one viewer sorts before the golem and one after: neither the first nor
# the last row for the pane may decide alone.
test_owner_real_tmux_self_exemption() {
    _rt_need_tmux || return 0
    local sb srv own name sock pane rows
    new_sandbox sb
    srv="$SANDBOX_TMUX_DIR"
    own="$(sb_session "$sb" 7)"
    for name in "$own" other; do
        /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$srv" tmux new-session -d -s "$name" "sleep 60"
    done
    for name in aaa-viewer zzz-viewer; do
        /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$srv" tmux new-session -d -s "$name" -t "=$own"
    done
    pane="$(/usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$srv" tmux list-panes -t "=$own:" -F '#{pane_id}')"
    rows="$(/usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$srv" tmux list-panes -a -F '#{pane_id} #{session_name}')"
    assert_equals "aaa-viewer $own zzz-viewer " \
        "$(printf '%s\n' "$rows" | command awk -v p="$pane" '$1==p{printf "%s ", $2}')" \
        "control: a viewer row comes before and after the golem's"
    for name in "$own" other; do
        sock="$(/usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$srv" tmux list-panes -t "=$name:" -F '#{socket_path}')"
        pane="$(/usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$srv" tmux list-panes -t "=$name:" -F '#{pane_id}')"
        assert_not_empty "$pane" "control: the '$name' session has a pane"
        RUN_RC=0
        RUN_OUT="$(cd "$sb" &&
            /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV -uGOLEM_ORCHESTRATOR -uOWNER_STATUS_DIR \
                HOME="$sb" TMUX="$sock,1,0" TMUX_PANE="$pane" TMUX_TMPDIR="$srv" \
                GOLEM_ID=golem-7 CLAUDE_CODE_SESSION_ID=orch-A \
                GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
                "$REAL_BASH" "$OWNER_CLI" require 7 --action probe 2>&1)" || RUN_RC=$?
        if [ "$name" = "$own" ]; then
            assert_exit 0 "$RUN_RC" "real tmux: the golem in its own pane is exempt"
            assert_equals "" "$RUN_OUT$(_edge_feed "$sb")" "real tmux: a proven self is silent"
        else
            assert_exit 4 "$RUN_RC" "real tmux: a pane in another session is not exempt"
            assert_contains "$RUN_OUT" "not in its tmux session" "real tmux: the refusal explains the mismatch"
        fi
    done
    /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$srv" tmux kill-server 2>/dev/null || true
}

test_owner_status_dir_is_validated() {
    local sb how opt target cwd
    new_sandbox sb
    for how in good trailing relative symlink symlink-slash symlink-dot parentlink dotdot missing feedlink feeddir control; do
        cwd="$(command mktemp -d "$WORKDIR/owner-dir.XXXXXX")" || return 1
        command mkdir -p "$cwd/real" "$cwd/mine"
        target="$cwd/real/feed.jsonl"
        opt="$cwd/real"
        case "$how" in
            trailing) opt="$cwd/real//" ;;
            relative) opt="real" ;;
            symlink | symlink-slash | symlink-dot)
                command ln -s "$cwd/real" "$cwd/link"
                opt="$cwd/link"
                case "$how" in
                    symlink-slash) opt="$cwd/link/" ;;
                    symlink-dot) opt="$cwd/link/./" ;;
                esac
                ;;
            parentlink) # allowed: only the last component may not be a link
                command mkdir -p "$cwd/p/real"
                command ln -s "$cwd/p" "$cwd/plink"
                opt="$cwd/plink/real"
                target="$cwd/p/real/feed.jsonl"
                ;;
            dotdot)
                opt="$cwd/real/.."
                target="$cwd/feed.jsonl"
                ;;
            missing) opt="$cwd/gone" ;;
            feedlink)
                target="$cwd/victim"
                command ln -s "$target" "$cwd/real/feed.jsonl"
                ;;
            feeddir) command mkdir "$cwd/real/feed.jsonl" ;;
            control)
                opt="$cwd/a"$'\t'"b"
                command mkdir "$opt"
                target="$opt/feed.jsonl"
                ;;
        esac
        RUN_OUT="$(cd "$cwd" && /usr/bin/env -uBASH_ENV OWNER_STATUS_DIR="$cwd/mine" \
            GOLEM_ORCHESTRATOR=orch-A EDGE_OPT="$opt" "$REAL_BASH" -c '
                . "$1"
                owner_tmux_opt() { printf "%s\n" "$EDGE_OPT"; }
                owner_log_override golem-7 orch-B act why' _ "$OWNER_CLI" 2>&1)"
        assert_contains "$(command cat "$cwd/mine/feed.jsonl" 2>/dev/null)" "CROSS-OWNER" "$how: my own feed always gets the line"
        case "$how" in
            good | trailing | parentlink)
                assert_contains "$(command cat "$target" 2>/dev/null)" "CROSS-OWNER" "$how: the owner's feed gets the line"
                assert_equals "" "$RUN_OUT" "$how: no note"
                ;;
            *)
                assert_true "[ ! -f '$target' ]" "$how: nothing is written through it"
                assert_true "[ ! -e '$cwd/gone' ]" "$how: no directory is created"
                assert_contains "$RUN_OUT" "NOT logged to its owner's feed" "$how: the skipped feed is reported"
                ;;
        esac
    done
}

# An override on a golem with no @golem_status_dir (#1825): a known owner was not
# reached, so the caller is told. An `unknown` owner has no feed to miss.
test_owner_override_reports_a_missing_owner_feed() {
    local dir owner
    for owner in orch-B unknown; do
        dir="$(command mktemp -d "$WORKDIR/no-owner-dir.XXXXXX")" || return 1
        RUN_OUT="$(cd "$dir" && /usr/bin/env -uBASH_ENV OWNER_STATUS_DIR="$dir" \
            GOLEM_ORCHESTRATOR=orch-A "$REAL_BASH" -c '
                . "$1"
                owner_tmux_opt() { :; }
                owner_log_override golem-7 "$2" act why' _ "$OWNER_CLI" "$owner" 2>&1)"
        assert_contains "$(command cat "$dir/feed.jsonl" 2>/dev/null)" "owned by $owner" "$owner: my feed gets the line"
        if [ "$owner" = unknown ]; then
            assert_equals "" "$RUN_OUT" "unknown: no owner's feed is reported as missed"
        else
            assert_contains "$RUN_OUT" "NOT logged to its owner's feed: no @golem_status_dir could be read for orch-B" "$owner: the missed feed is reported"
        fi
    done
}

# Both orchestrators on one status dir, spelled two ways: one line, not two.
test_owner_shared_status_dir_logs_once() {
    local dir
    dir="$(command mktemp -d "$WORKDIR/shared-dir.XXXXXX")" || return 1
    RUN_OUT="$(cd "$dir" && /usr/bin/env -uBASH_ENV OWNER_STATUS_DIR="$dir/" \
        GOLEM_ORCHESTRATOR=orch-A EDGE_OPT="$dir" "$REAL_BASH" -c '
            . "$1"
            owner_tmux_opt() { printf "%s\n" "$EDGE_OPT"; }
            owner_log_override golem-7 orch-B act why' _ "$OWNER_CLI" 2>&1)"
    assert_equals "" "$RUN_OUT" "a shared feed is not reported as skipped"
    assert_equals "1" "$(command awk 'END { print NR }' "$dir/feed.jsonl" 2>/dev/null)" "a shared feed gets the line once"
}

# --- the prose-only writes ----------------------------------------------------
#
# Rebase dispatch, train merges and the pool hand-off act through gh, git and the
# Workflow tool, so no script can refuse them: the step that drives each one must
# run the guard (#1360 AC2). The phrases are checked inside the step's OWN text,
# since a file-wide search passes with the step deleted (#1373).

# _edge_step <doc-name> <file> — print the text of that doc's guard step. Nothing
# when the step is gone or, in the first two docs, no longer precedes the write it
# guards. Phase T in the pool doc holds no write step of its own to precede.
_edge_step() {
    case "$1" in
        SKILL.md) command awk '/^## /{p=0} /^## Phase R /{p=1} p&&/^1\. /{exit} p' "$2" ;;
        train-protocol.md) command awk '/^1\. \*\*Drive the loop/{exit} /^1\. /{p=0} /^1\. \*\*Ownership\.\*\*/{p=1} p' "$2" ;;
        pool-train-protocol.md) command awk '/^## /{p=0} /^## Phase T /{p=1} p' "$2" ;;
    esac
}

# _edge_doc_ok <doc-name> <file> — 0 when the step carries the whole guard. Each
# action must follow the full plugin-root command on ONE line: a bare name is not
# on PATH in a marketplace install, and a split or `a|b` spelling is not runnable.
_edge_doc_ok() {
    local step action actions
    step="$(_edge_step "$1" "$2")"
    case "$1" in
        SKILL.md) actions="rebase" ;;
        train-protocol.md) actions="train-merge" ;;
        *) actions="rebase train-merge" ;;
    esac
    for action in $actions; do
        command printf '%s\n' "$step" | command awk -v a="$action" '
            { i = index($0, "${CLAUDE_PLUGIN_ROOT}/scripts/golem-owner.sh require {N} --action " a) }
            i { rest = substr($0, i + length("${CLAUDE_PLUGIN_ROOT}/scripts/golem-owner.sh require {N} --action " a))
                if (rest !~ /^[a-z|-]/) ok = 1 }
            END { exit !ok }' || return 1
    done
    # A pipe-shaped alternation runs literally as a pipe, whose status masks the
    # guard's refusal.
    case "$step" in *"rebase|train-merge"* | *"train-merge|rebase"*) return 1 ;; esac
    case "$step" in *"ny non-zero exit"*) ;; *) return 1 ;; esac
    case "$step" in *"a guard that cannot run"*) return 0 ;; esac
    return 1
}

test_owner_prose_steps_carry_the_guard() {
    local skills="$SCRIPTS/../skills/orchestrate" doc dir step phrase action
    dir="$(command mktemp -d "$WORKDIR/prose.XXXXXX")" || return 1
    for doc in SKILL.md train-protocol.md pool-train-protocol.md; do
        assert_true "_edge_doc_ok $doc '$skills/$doc'" "$doc: the guard step carries the runnable guard and both stop rules"
        # The mutation: the step goes, its exact text survives at the end of the
        # file under another heading. A file-wide search would still pass.
        step="$(_edge_step "$doc" "$skills/$doc")"
        EDGE_STEP="$step" command awk '
            BEGIN { n = split(ENVIRON["EDGE_STEP"], s, "\n") }
            { line[NR] = $0 }
            END {
                for (i = 1; i <= NR && !at; i++) {
                    for (j = 1; j <= n && line[i + j - 1] == s[j]; j++);
                    if (j > n) at = i
                }
                for (i = 1; i <= NR; i++) if (!at || i < at || i >= at + n) print line[i]
                print "\n## Elsewhere\n"
                for (j = 1; j <= n; j++) if (s[j] !~ /^(## |1\. )/) print s[j]
                else { sub(/^(## |1\. )/, "", s[j]); print s[j] }
            }' "$skills/$doc" >"$dir/$doc"
        assert_contains "$(command cat "$dir/$doc")" '${CLAUDE_PLUGIN_ROOT}/scripts/golem-owner.sh require {N} --action' \
            "$doc: control: the mutated copy still holds the phrases elsewhere"
        assert_equals "" "$(_edge_step "$doc" "$dir/$doc")" "$doc: control: the mutation removed the step"
        assert_true "! _edge_doc_ok $doc '$dir/$doc'" "$doc: deleting the step fails the check"
        # Each stop rule is required on its own, with the rest of the step intact.
        for phrase in "ny non-zero exit" "a guard that cannot run"; do
            command sed "s/$phrase/REMOVED/" "$skills/$doc" >"$dir/clause.md"
            assert_contains "$(_edge_step "$doc" "$dir/clause.md")" "REMOVED" "$doc: control: '$phrase' was in the step"
            assert_true "! _edge_doc_ok $doc '$dir/clause.md'" "$doc: dropping '$phrase' fails the check"
        done
    done
    # The pool step guards two writes, and one command does not stand in for both.
    for action in rebase train-merge; do
        command awk -v a="--action $action" 'index($0, a) == 0' "$skills/$doc" >"$dir/one.md"
        assert_contains "$(_edge_step "$doc" "$dir/one.md")" "golem-owner.sh require {N} --action" \
            "$doc: control: the other command survives without $action"
        assert_true "! _edge_doc_ok $doc '$dir/one.md'" "$doc: dropping the $action command fails the check"
    done
    command sed 's/--action rebase$/&\
golem-owner.sh require {N} --action rebase|train-merge/' "$skills/$doc" >"$dir/piped.md"
    assert_contains "$(command cat "$dir/piped.md")" "rebase|train-merge" "control: the piped copy holds the alternation"
    assert_true "! _edge_doc_ok $doc '$dir/piped.md'" "$doc: a pipe-shaped action alternation fails the check"
    assert_contains "$(command cat "$skills/ownership-protocol.md")" "any non-zero exit, stop" \
        "the protocol the others point to stops on every non-zero exit"
}
