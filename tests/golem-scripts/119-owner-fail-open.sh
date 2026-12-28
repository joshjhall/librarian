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

# _fo_no_tmux_bin <dir> — a PATH directory with what the guard needs, minus tmux.
_fo_no_tmux_bin() {
    local t
    command mkdir -p "$1"
    for t in git jq date mkdir dirname basename cat sed tr cksum awk; do
        command -v "$t" >/dev/null 2>&1 && command ln -sf "$(command -v "$t")" "$1/$t"
    done
    return 0
}

# _fo_failing_tmux <sandbox> <message> — a tmux whose every call fails with it.
_fo_failing_tmux() {
    command mkdir -p "$1/bin"
    command printf '%s\n' "$2" >"$1/tmux-error"
    command printf '#!%s\ncat "%s" >&2\nexit 1\n' "$REAL_BASH" "$1/tmux-error" >"$1/bin/tmux"
    command chmod +x "$1/bin/tmux"
}

# _fo_require <sandbox> <PATH> <TMUX> [require args...] — golem-owner.sh require 7
# as orch-A with exactly that PATH and TMUX. Sets RUN_RC / RUN_OUT.
_fo_require() {
    local sb="$1" path="$2" tm="$3"
    shift 3
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV -uGOLEM_ID -uGOLEM_ORCHESTRATOR \
            -uOWNER_STATUS_DIR -uTMUX_PANE \
            HOME="$sb" PATH="$path" TMUX="$tm" TMUX_TMPDIR="${FO_TMUX_TMPDIR:-$SANDBOX_TMUX_DIR}" \
            CLAUDE_CODE_SESSION_ID="${FO_ME-orch-A}" \
            GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
            "$REAL_BASH" "$OWNER_CLI" require 7 --action probe "$@" 2>&1)" || RUN_RC=$?
}

_fo_feed() { command cat "$1/.worktrees/.status/feed.jsonl" 2>/dev/null; }

# The cache still names the owner when tmux cannot, so the write is refused.
test_owner_absent_tmux_still_refuses_cached_peer() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available — the status-cache fallback needs it"
        return 0
    fi
    local sb
    new_sandbox sb
    _fo_no_tmux_bin "$sb/no-tmux"
    assert_true "! PATH='$sb/no-tmux' command -v tmux" "control: tmux is off this PATH"
    command printf '{"orchestrator":"orch-B"}\n' >"$sb/.worktrees/.status/golem-7.json"
    _fo_require "$sb" "$sb/no-tmux" ""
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
    assert_equals "" "$(_fo_feed "$sb")" "a server that answers: no feed line"

    # No tmux, or no server: allowed (a solo teardown looks the same), but noted.
    new_sandbox sb
    _fo_no_tmux_bin "$sb/no-tmux"
    _fo_require "$sb" "$sb/no-tmux" ""
    assert_exit 0 "$RUN_RC" "tmux off PATH, no cache: allowed"
    assert_contains "$RUN_OUT" "UNVERIFIED probe on golem-7" "tmux off PATH: the note says it is unverified"
    assert_contains "$(_fo_feed "$sb")" "UNVERIFIED: orch-A did probe on golem-7" "tmux off PATH: logged to my feed"
    assert_contains "$(_fo_feed "$sb")" '"event":"override"' "the line is an override event, never a gate"
    for msg in "no server running on /tmp/tmux-1/default" \
        "error connecting to /tmp/tmux-1/default (No such file or directory)" \
        "error connecting to /tmp/tmux-1/default (Connection refused)"; do
        new_sandbox sb
        _fo_failing_tmux "$sb" "$msg"
        _fo_require "$sb" "$sb/bin:$PATH" ""
        assert_exit 0 "$RUN_RC" "'$msg': allowed"
        assert_contains "$(_fo_feed "$sb")" "UNVERIFIED" "'$msg': logged"
        # Inside tmux the same message means our own server is unreachable.
        _fo_require "$sb" "$sb/bin:$PATH" "/tmp/tmux-1/default,1,0"
        assert_exit 2 "$RUN_RC" "'$msg' with TMUX set: refused"
    done

    # tmux could not answer: refused, and an override does not lift it.
    for msg in "error connecting to /tmp/tmux-1/default (Permission denied)" \
        "open terminal failed: protocol version mismatch" ""; do
        new_sandbox sb
        _fo_failing_tmux "$sb" "$msg"
        _fo_require "$sb" "$sb/bin:$PATH" ""
        assert_exit 2 "$RUN_RC" "'$msg': refused with exit 2"
        assert_contains "$RUN_OUT" "cannot check who owns it: tmux" "'$msg': the refusal names tmux"
        assert_contains "$RUN_OUT" "$msg" "'$msg': tmux's own reason is shown"
        _fo_require "$sb" "$sb/bin:$PATH" "" --cross-owner "$_OW_REASON"
        assert_exit 2 "$RUN_RC" "'$msg': --cross-owner does not lift it"
        FO_ME="" _fo_require "$sb" "$sb/bin:$PATH" ""
        assert_exit 0 "$RUN_RC" "'$msg': a human is never refused"
    done
    new_sandbox sb
    _fo_no_tmux_bin "$sb/no-tmux"
    _fo_require "$sb" "$sb/no-tmux" "/tmp/tmux-1/default,1,0"
    assert_exit 2 "$RUN_RC" "TMUX set but tmux off PATH: refused"
    assert_contains "$RUN_OUT" "tmux is not on PATH" "the refusal names the missing tmux"

    # Outside any repo there is nothing to own, whatever tmux says.
    nogit="$(command mktemp -d "$WORKDIR/nogit-probe.XXXXXX")" || return 1
    _fo_failing_tmux "$nogit" "error connecting to x (Permission denied)"
    _fo_require "$nogit" "$nogit/bin:$PATH" ""
    assert_exit 0 "$RUN_RC" "outside a repo a failing tmux refuses nothing"
}

# The messages above are copies. This asks the real tmux for them, so a tmux that
# rewords one fails here instead of silently changing the verdict.
test_owner_real_tmux_probe_outcomes() {
    _rt_need_tmux || return 0
    local sb srv
    new_sandbox sb
    srv="$SANDBOX_TMUX_DIR"
    _fo_require "$sb" "$PATH" ""
    assert_exit 0 "$RUN_RC" "real tmux, no server: allowed"
    assert_contains "$RUN_OUT" "UNVERIFIED" "real tmux, no server: noted"
    _fo_require "$sb" "$PATH" "$srv/gone,1,0"
    assert_exit 2 "$RUN_RC" "real tmux, TMUX names a dead socket: refused"
    /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$srv" tmux new-session -d -s other "sleep 60"
    _fo_require "$sb" "$PATH" ""
    assert_exit 0 "$RUN_RC" "real tmux, live server: allowed"
    assert_equals "" "$RUN_OUT" "real tmux, live server: silent"
    /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$srv" tmux kill-server 2>/dev/null || true
}

# _fo_self <sandbox> <pane-session> — require on golem-7, a live peer's golem, with
# GOLEM_ID=golem-7 from a pane whose session is <pane-session>. An empty
# <pane-session> makes display-message fail; `none` unsets TMUX_PANE.
_fo_self() {
    local sb="$1" pane="%3"
    [ "$2" != none ] || pane=""
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV -uGOLEM_ORCHESTRATOR -uOWNER_STATUS_DIR \
            HOME="$sb" PATH="$sb/self-bin:$sb/bin:$PATH" TMUX="/tmp/t,1,0" TMUX_PANE="$pane" \
            GOLEM_ID=golem-7 CLAUDE_CODE_SESSION_ID=orch-A FO_PANE_SESSION="$2" \
            GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
            OW_SB="$sb" OW_SESSIONS="golem-7" OW_OWNERS="golem-7=orch-B" \
            "$REAL_BASH" "$OWNER_CLI" require 7 --action probe 2>&1)" || RUN_RC=$?
}

test_owner_golem_id_is_checked_against_the_pane() {
    local sb
    new_sandbox sb
    _ow_tmux "$sb"
    command mkdir -p "$sb/self-bin"
    command cat >"$sb/self-bin/tmux" <<'STUB'
#!/usr/bin/env bash
# Answers the pane's session name; everything else goes to the owner stub.
if [ "$1" = display-message ]; then
    [ "$4" = "%3" ] && [ -n "$FO_PANE_SESSION" ] || exit 1
    printf '%s\n' "$FO_PANE_SESSION"
    exit 0
fi
exec "$OW_SB/bin/tmux" "$@"
STUB
    command chmod +x "$sb/self-bin/tmux"

    _fo_self "$sb" "$(sb_session "$sb" 7)"
    assert_exit 0 "$RUN_RC" "the golem in its own session is exempt"
    assert_equals "" "$RUN_OUT" "a proven self is silent"
    assert_equals "" "$(_fo_feed "$sb")" "a proven self logs nothing"

    _fo_self "$sb" "$(sb_session "$sb" 8)"
    assert_exit 4 "$RUN_RC" "GOLEM_ID set in another session is not an exemption"
    assert_contains "$RUN_OUT" "not in its tmux session" "the refusal explains the mismatch"

    local how
    for how in "" none; do
        command rm -f "$sb/.worktrees/.status/feed.jsonl"
        _fo_self "$sb" "$how"
        assert_exit 0 "$RUN_RC" "unreadable pane ('$how'): the exemption stays"
        assert_contains "$RUN_OUT" "UNVERIFIED" "unreadable pane ('$how'): noted"
        assert_contains "$(_fo_feed "$sb")" "UNVERIFIED: orch-A did probe on golem-7" "unreadable pane ('$how'): logged"
    done
}

test_owner_status_dir_is_validated() {
    local sb how opt target cwd
    new_sandbox sb
    for how in good trailing relative symlink symlink-slash missing feedlink feeddir control; do
        cwd="$(command mktemp -d "$WORKDIR/owner-dir.XXXXXX")" || return 1
        command mkdir -p "$cwd/real" "$cwd/mine"
        target="$cwd/real/feed.jsonl"
        opt="$cwd/real"
        case "$how" in
            trailing) opt="$cwd/real//" ;;
            relative) opt="real" ;;
            symlink | symlink-slash)
                command ln -s "$cwd/real" "$cwd/link"
                opt="$cwd/link"
                [ "$how" = symlink ] || opt="$cwd/link/"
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
            GOLEM_ORCHESTRATOR=orch-A FO_OPT="$opt" "$REAL_BASH" -c '
                . "$1"
                owner_tmux_opt() { printf "%s\n" "$FO_OPT"; }
                owner_log_override golem-7 orch-B act why' _ "$OWNER_CLI" 2>&1)"
        assert_contains "$(command cat "$cwd/mine/feed.jsonl" 2>/dev/null)" "CROSS-OWNER" "$how: my own feed always gets the line"
        case "$how" in
            good | trailing)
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

# --- the prose-only writes ----------------------------------------------------
#
# Rebase dispatch, train merges and the pool hand-off act through gh, git and the
# Workflow tool, so no script can refuse them: the step that drives each one must
# run the guard (#1360 AC2). The phrases are checked inside the step's OWN text,
# since a file-wide search passes with the step deleted (#1373).

# _fo_step <doc-name> <file> — print the text of that doc's guard step. Nothing
# when the step is gone or no longer precedes the write it guards.
_fo_step() {
    case "$1" in
        SKILL.md) command awk '/^## /{p=0} /^## Phase R /{p=1} p&&/^1\. /{exit} p' "$2" ;;
        train-protocol.md) command awk '/^1\. \*\*Drive the loop/{exit} /^1\. /{p=0} /^1\. \*\*Ownership\.\*\*/{p=1} p' "$2" ;;
        pool-train-protocol.md) command awk '/^## /{p=0} /^## Phase T /{p=1} p' "$2" ;;
    esac
}

# _fo_doc_ok <doc-name> <file> — 0 when the step carries the whole guard. Each
# action must follow the full plugin-root command on ONE line: a bare name is not
# on PATH in a marketplace install, and a split or `a|b` spelling is not runnable.
_fo_doc_ok() {
    local step action actions
    step="$(_fo_step "$1" "$2")"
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
    case "$step" in *"ny non-zero exit"*) ;; *) return 1 ;; esac
    case "$step" in *"a guard that cannot run"*) return 0 ;; esac
    return 1
}

test_owner_prose_steps_carry_the_guard() {
    local skills="$SCRIPTS/../skills/orchestrate" doc dir step
    dir="$(command mktemp -d "$WORKDIR/prose.XXXXXX")" || return 1
    for doc in SKILL.md train-protocol.md pool-train-protocol.md; do
        assert_true "_fo_doc_ok $doc '$skills/$doc'" "$doc: the guard step carries the runnable guard and both stop rules"
        # The mutation: the step goes, its exact text survives at the end of the
        # file under another heading. A file-wide search would still pass.
        step="$(_fo_step "$doc" "$skills/$doc")"
        FO_STEP="$step" command awk '
            BEGIN { n = split(ENVIRON["FO_STEP"], s, "\n") }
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
        assert_equals "" "$(_fo_step "$doc" "$dir/$doc")" "$doc: control: the mutation removed the step"
        assert_true "! _fo_doc_ok $doc '$dir/$doc'" "$doc: deleting the step fails the check"
    done
    assert_contains "$(command cat "$skills/ownership-protocol.md")" "any non-zero exit, stop" \
        "the protocol the others point to stops on every non-zero exit"
}
