# shellcheck shell=bash
# golem-mode-check.sh — what --watch repeats (#1867), and an inherited git
# environment (#1868).
#
# Sourced by tests/validate-golem-scripts.sh after 100-mode-check.sh, whose pane
# and worktree builders (_pane_footer, _mode_worktree, plant_mode_tmux) it uses.

# _watch_sweeps <sandbox> <hook-script> <sweeps> [args...] — run --watch for that
# many sweeps. The stub `sleep` prints `[sweep N]`, runs <hook-script> with N (the
# sweep about to start) so a case can change the world between sweeps, and ends the
# watch after the last one. Calls from inside a sweep (verify_send's repaint wait)
# pass 1, so the watch interval is 9. A caller may set WATCH_ME, the orchestrator
# running the watch (default: none, a human). Sets RUN_OUT to stdout.
_watch_sweeps() {
    local sb="$1" hook="$2" sweeps="$3"
    shift 3
    command cat >"$sb/bin/sleep" <<EOF
#!/usr/bin/env bash
[ "\$1" = 9 ] || exit 0
n=\$((\$(command cat "$sb/sweep" 2>/dev/null || echo 1) + 1))
if [ "\$n" -gt "$sweeps" ]; then
    echo "[watch done]"
    kill -TERM "\$PPID"
    exit 0
fi
echo "\$n" >"$sb/sweep"
echo "[sweep \$n]"
"$REAL_BASH" "$hook" "\$n"
EOF
    command chmod +x "$sb/bin/sleep"
    command rm -f "$sb/sweep"
    # bounded_run is the backstop: the stub sleep ends the watch.
    RUN_OUT="$(cd "$sb" && . "$REPO_ROOT/bin/bounded-run.sh" &&
        bounded_run 60 /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV -uCLAUDE_CODE_SESSION_ID \
            GOLEM_ORCHESTRATOR="${WATCH_ME:-}" HOME="$sb" PATH="$sb/bin:$PATH" \
            GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_BASE_REF=main GOLEM_MODE_FIX_ATTEMPTS=1 \
            "$REAL_BASH" "$MODE_CHECK" --watch --interval 9 "$@" 2>/dev/null || true)"
    # Printed only after the last sweep has returned, so a watch that died inside it
    # cannot pass a "prints once" case.
    assert_contains "$RUN_OUT" "[watch done]" "control: the watch finished all $sweeps sweeps"
}

# _count_lines <text> — how many lines of RUN_OUT contain it.
_count_lines() {
    command grep -cF -- "$1" <<<"$RUN_OUT" || true
}

# _watch_golem <sandbox> <commits> [phase] — golem 7 in plan mode, with a no-op hook.
_watch_golem() {
    _mode_worktree "$1" 7 "$2" "${3:-}"
    _pane_footer "$(_footer_plan)" >"$1/pane.txt"
    plant_mode_tmux "$1" "$1/pane.txt"
    command : >"$1/hook"
}

# The #1867 case, and the DRIFT line beside it, which repeated the same way.
test_mode_watch_prints_a_standing_finding_once() {
    local sb
    new_sandbox sb
    _watch_golem "$sb" 1 plan
    _watch_sweeps "$sb" "$sb/hook" 3
    assert_equals 1 "$(_count_lines 'golem-7 — UNCLEAR')" "a standing UNCLEAR prints once in three sweeps"
    _watch_sweeps "$sb" "$sb/hook" 3 --fix
    assert_equals 1 "$(_count_lines 'golem-7 — UNCLEAR')" "and once under --fix"

    new_sandbox sb
    _watch_golem "$sb" 1
    _watch_sweeps "$sb" "$sb/hook" 3
    assert_equals 1 "$(_count_lines 'golem-7 — DRIFT')" "a standing DRIFT prints once in three sweeps"
}

# The other standing findings: a golem this watch may not correct, and a blank pane.
test_mode_watch_prints_other_standing_findings_once() {
    local sb WATCH_ME=orch-A
    new_sandbox sb
    _watch_golem "$sb" 1
    _watch_sweeps "$sb" "$sb/hook" 3 --fix
    assert_equals 1 "$(_count_lines 'NOT corrected: owner is unknown')" "drift on a golem that is not mine prints once"
    assert_true "[ ! -e '$sb/send-keys.log' ]" "and nothing is sent to it"
    command : >"$sb/pane.txt"
    _watch_sweeps "$sb" "$sb/hook" 3
    assert_equals 1 "$(_count_lines 'golem-7 — pane unreadable')" "a blank pane prints once"

    # A blank pane replaces the line it follows, so that one prints again after it.
    command cp "$sb/pane.txt" "$sb/pane.blank"
    _pane_footer "$(_footer_plan)" >"$sb/pane.plan"
    command cp "$sb/pane.plan" "$sb/pane.txt"
    command printf 'case "$1" in 2) command cp "%s" "%s" ;; 3) command cp "%s" "%s" ;; esac\n' \
        "$sb/pane.blank" "$sb/pane.txt" "$sb/pane.plan" "$sb/pane.txt" >"$sb/hook"
    _watch_sweeps "$sb" "$sb/hook" 4
    assert_equals 2 "$(_count_lines 'golem-7 — DRIFT')" "drift prints again after a blank pane, once"
}

# The two failures no stubbed tmux can produce here, from a copy of the scripts whose
# listing and session lookup fail while a flag file exists.
test_mode_watch_failed_lookups() {
    local sb copy MODE_CHECK
    new_sandbox sb
    _watch_golem "$sb" 1 plan
    copy="$(command mktemp -d "$WORKDIR/mcw.XXXXXX")" || return 1
    command cp -R "$SCRIPTS" "$copy/scripts"
    MODE_CHECK="$copy/scripts/golem-mode-check.sh"
    command cat >>"$copy/scripts/golem-owner.sh" <<EOF
golem_list_sessions() { [ ! -e "$sb/nolist" ] && echo golem-7; }
golem_session_for() { [ ! -e "$sb/nosession" ] && echo '$(sb_session "$sb" 7)'; }
EOF
    command printf 'case "$1" in 2) : >"%s" ;; 3) command rm -f "%s" ;; esac\n' "$sb/nolist" "$sb/nolist" >"$sb/hook"
    _watch_sweeps "$sb" "$sb/hook" 4
    assert_equals 1 "$(_count_lines 'CANNOT LIST golem sessions')" "control: only sweep 2 could not list"
    assert_equals 2 "$(_count_lines 'golem-7 — UNCLEAR')" "a standing finding prints again after it, once"

    command : >"$sb/hook"
    command : >"$sb/nosession"
    _watch_sweeps "$sb" "$sb/hook" 3
    assert_equals 1 "$(_count_lines 'golem-7 — tmux session unresolvable')" "an unresolvable session prints once"
}

# A new reason, or a new state, is news.
test_mode_watch_prints_a_changed_finding() {
    local sb state
    new_sandbox sb
    _watch_golem "$sb" 1 plan
    state="$sb/.worktrees/issue-7/.claude/memory/tmp/next-issue-7.json"
    command cat >"$sb/hook" <<EOF
case "\$1" in
    2) echo '{"phase":"select"}' >"$state" ;;
    3) echo '{"phase":"implement"}' >"$state" ;;
esac
EOF
    _watch_sweeps "$sb" "$sb/hook" 4
    assert_equals 1 "$(_count_lines 'phase=plan')" "the first reason prints once"
    assert_equals 1 "$(_count_lines 'phase=select')" "the changed reason prints once"
    assert_equals 1 "$(_count_lines 'golem-7 — DRIFT')" "the changed state prints once"
}

# A golem that recovers is forgotten: the same finding later is a new one.
test_mode_watch_reprints_after_recovery() {
    local sb
    new_sandbox sb
    _watch_golem "$sb" 1 plan
    _pane_footer "$(_footer_auto)" >"$sb/pane.auto"
    command cp "$sb/pane.txt" "$sb/pane.plan"
    command cat >"$sb/hook" <<EOF
case "\$1" in
    2) command cp "$sb/pane.auto" "$sb/pane.txt" ;;
    3) command cp "$sb/pane.plan" "$sb/pane.txt" ;;
esac
EOF
    _watch_sweeps "$sb" "$sb/hook" 4
    assert_equals 2 "$(_count_lines 'golem-7 — UNCLEAR')" "the finding prints again after a healthy sweep, once"

    # So is one whose session a sweep did not list.
    command cp "$sb/pane.plan" "$sb/pane.txt"
    command mv "$sb/bin/tmux" "$sb/bin/tmux.real"
    command printf '#!/usr/bin/env bash\n[ "$1" = ls ] && [ -e "%s" ] && exit 1\nexec "%s" "$@"\n' \
        "$sb/gone" "$sb/bin/tmux.real" >"$sb/bin/tmux"
    command chmod +x "$sb/bin/tmux"
    command printf 'case "$1" in 2) : >"%s" ;; 3) command rm -f "%s" ;; esac\n' "$sb/gone" "$sb/gone" >"$sb/hook"
    _watch_sweeps "$sb" "$sb/hook" 4
    assert_contains "$RUN_OUT" "No live golem" "control: sweep 2 listed no sessions"
    assert_equals 2 "$(_count_lines 'golem-7 — UNCLEAR')" "and it prints again once the session is back"
}

# A sweep that cannot read the mode (a modal hides the footer) is not a recovery. It
# also must not end the memory of a real one: auto mode after it still forgets.
test_mode_watch_unreadable_mode_is_not_recovery() {
    local sb
    new_sandbox sb
    _watch_golem "$sb" 1 plan
    command cp "$sb/pane.txt" "$sb/pane.plan"
    _pane_footer "$(_footer_auto)" >"$sb/pane.auto"
    command printf 'Do you want to make this edit?\n' >"$sb/pane.modal"
    command cat >"$sb/hook" <<EOF
case "\$1" in
    2 | 3) command cp "$sb/pane.modal" "$sb/pane.txt" ;;
    4 | 7) command cp "$sb/pane.plan" "$sb/pane.txt" ;;
    5) command cp "$sb/pane.modal" "$sb/pane.txt" ;;
    6) command cp "$sb/pane.auto" "$sb/pane.txt" ;;
esac
EOF
    _watch_sweeps "$sb" "$sb/hook" 4
    assert_equals 1 "$(_count_lines 'golem-7 — UNCLEAR')" "a hidden footer does not make the line print again"
    command cp "$sb/pane.plan" "$sb/pane.txt"
    _watch_sweeps "$sb" "$sb/hook" 7
    assert_equals 2 "$(_count_lines 'golem-7 — UNCLEAR')" "a working mode after it does"
}

# Each golem is remembered on its own: a second golem's news must not repeat the
# first golem's line, nor be hidden by it.
test_mode_watch_tracks_each_golem() {
    local sb
    new_sandbox sb
    _mode_worktree "$sb" 7 1 plan
    _mode_worktree "$sb" 8 1 plan
    _pane_footer "$(_footer_plan)" >"$sb/paneA"
    _pane_footer "$(_footer_auto)" >"$sb/paneB"
    plant_mode_tmux2 "$sb" "$sb/paneA" "$sb/paneB"
    command printf '[ "$1" != 2 ] || command cp "%s" "%s"\n' "$sb/paneA" "$sb/paneB" >"$sb/hook"
    _watch_sweeps "$sb" "$sb/hook" 3
    assert_equals 1 "$(_count_lines 'golem-7 — UNCLEAR')" "golem-7's standing line prints once"
    assert_equals 1 "$(_count_lines 'golem-8 — UNCLEAR')" "golem-8's new line prints once"
}

# An unreadable mode keeps that golem's line only. Golem 7's open prompt must not also
# keep the line of golem 8, which recovers beside it: golem 8's finding later is news.
test_mode_watch_unreadable_golem_keeps_only_its_own_line() {
    local sb
    new_sandbox sb
    _mode_worktree "$sb" 7 1 plan
    _mode_worktree "$sb" 8 1 plan
    command printf 'Do you want to make this edit?\n' >"$sb/paneA"
    _pane_footer "$(_footer_plan)" >"$sb/pane.plan"
    _pane_footer "$(_footer_auto)" >"$sb/pane.auto"
    command cp "$sb/pane.plan" "$sb/paneB"
    plant_mode_tmux2 "$sb" "$sb/paneA" "$sb/paneB"
    command cat >"$sb/hook" <<EOF
case "\$1" in
    2) command cp "$sb/pane.auto" "$sb/paneB" ;;
    3) command cp "$sb/pane.plan" "$sb/paneB" ;;
    5) command cp "$sb/pane.plan" "$sb/paneA" ;;
esac
EOF
    _watch_sweeps "$sb" "$sb/hook" 5
    # Its line in sweep 5 shows golem 7 is swept, so its silence before is the prompt.
    assert_not_contains "${RUN_OUT%%"[sweep 5]"*}" "golem-7 — " "control: golem-7's mode is not read while the prompt is open"
    assert_contains "${RUN_OUT#*"[sweep 5]"}" "golem-7 — UNCLEAR" "control: golem-7 is swept"
    assert_equals 2 "$(_count_lines 'golem-8 — UNCLEAR')" "golem-8's line prints again after its recovery, once"
}

# What a sweep DID is always reported: an escalation means keystrokes were sent
# again, and a recurring correction means the root cause is live (#659).
test_mode_watch_repeats_actions() {
    local sb
    new_sandbox sb
    _watch_golem "$sb" 1
    _watch_sweeps "$sb" "$sb/hook" 3 --fix
    assert_equals 3 "$(_count_lines 'golem-7 — ESCALATION')" "every sweep that sends keystrokes in vain says so"

    new_sandbox sb
    _watch_golem "$sb" 1
    command cp "$sb/pane.txt" "$sb/pane.plan"
    command : >"$sb/flip"
    plant_mode_tmux "$sb" "$sb/pane.txt" "$sb/flip"
    command printf 'command cp "%s" "%s"; : >"%s"\n' "$sb/pane.plan" "$sb/pane.txt" "$sb/flip" >"$sb/hook"
    _watch_sweeps "$sb" "$sb/hook" 3 --fix
    assert_equals 3 "$(_count_lines 'auto-corrected out of plan mode')" "every correction is reported"
}

# An inherited GIT_DIR or GIT_COMMON_DIR overrides `git -C`, so the commit count
# described another repository (#1868). Both directions: that repo's commits must not
# get a planning golem corrected, and its lack of them must not hide real drift.
test_mode_ignores_inherited_git_env() {
    local sb var
    for var in GIT_DIR GIT_COMMON_DIR; do
        new_sandbox sb
        _mode_worktree "$sb" 7 0
        _mode_worktree "$sb" 99 2
        _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
        plant_mode_tmux "$sb" "$sb/pane.txt"
        _run_mode_check_tainted "$var" "$sb/.worktrees/issue-99/.git" "$sb" --once --fix
        assert_exit 0 "$RUN_RC" "$var: another repo's commits are not the golem's"
        assert_true "[ ! -e '$sb/send-keys.log' ]" "$var: no keystroke is sent to a planning golem"

        new_sandbox sb
        _mode_worktree "$sb" 7 2
        _mode_worktree "$sb" 99 0
        _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
        plant_mode_tmux "$sb" "$sb/pane.txt"
        _run_mode_check_tainted "$var" "$sb/.worktrees/issue-99/.git" "$sb" --once
        assert_exit 1 "$RUN_RC" "$var: the golem's own commits still count"
        assert_contains "$RUN_OUT" "golem-7 — DRIFT" "$var: and are reported as drift"
    done
}

# _run_mode_check_tainted <var> <value> <sandbox> [args...] — run_mode_check with one
# git variable exported to the script. run_mode_check scrubs the environment, so the
# variable is set by a wrapper it runs in place of the script.
_run_mode_check_tainted() {
    local var="$1" value="$2" sb="$3" MODE_CHECK_REAL="$MODE_CHECK"
    shift 3
    command printf 'export %s="%s"\nexec "%s" "%s" "$@"\n' \
        "$var" "$value" "$REAL_BASH" "$MODE_CHECK_REAL" >"$sb/tainted.sh"
    local MODE_CHECK="$sb/tainted.sh"
    run_mode_check "$sb" "$@"
}

# A readonly GIT_DIR cannot be unset. The script must stop there, not sweep against
# another repository. BASH_ENV is how a variable is readonly before the first line.
test_mode_uncleared_git_env_fails_loud() {
    local sb rc=0 out
    new_sandbox sb
    _watch_golem "$sb" 1
    command printf 'readonly GIT_DIR="%s"\nexport GIT_DIR\n' "$sb/.git" >"$sb/benv"
    out="$(cd "$sb" && /usr/bin/env "${GIT_SCRUB[@]/#/-u}" BASH_ENV="$sb/benv" \
        HOME="$sb" PATH="$sb/bin:$PATH" GOLEM_WORKTREE_DIR=.worktrees GOLEM_BASE_REF=main \
        "$REAL_BASH" "$MODE_CHECK" --once --fix 2>&1)" || rc=$?
    assert_exit 2 "$rc" "a git variable that cannot be cleared exits 2"
    assert_contains "$out" "cannot clear the inherited git environment" "and says why"
    assert_true "[ ! -e '$sb/send-keys.log' ]" "and sends nothing"
}
