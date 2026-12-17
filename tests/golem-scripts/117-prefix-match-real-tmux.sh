# shellcheck shell=bash
# Golem tmux targets never prefix-match a sibling, against a REAL tmux (#1417).
#
# tmux resolves a bare `-t golem-14` by UNIQUE PREFIX when no session is named
# exactly golem-14, so with golem-14 gone and golem-1409 alive a bare capture
# reads 1409's pane and a bare send-keys types into 1409. The scripts now spell
# pane targets `=golem-N:` and session targets `=golem-N`. These cases plant
# exactly that topology on a private tmux server and drive the real script
# functions: each must refuse golem-14 rather than act on golem-1409. The first
# case runs the OLD bare spelling and proves it DID resolve to 1409, so the
# fixture really is the prefix-match shape and not a vacuous dead target; each
# later case also aims the same function at the LIVE golem-1409 and proves it
# acts there, so a function that failed to load cannot pass by doing nothing.
#
# Isolation and the tmux-absent policy (skip on a dev box, FAIL under CI) are
# 116-owner-real-tmux.sh's: this fragment reuses its _rt_need_tmux and _rt_tmux,
# which are sourced before this file. LC_ALL=C.UTF-8 keeps the form glyphs
# intact in capture output (a non-UTF-8 client renders them as `_`).
#
# Sourced by tests/validate-golem-scripts.sh after tests/lib/golem-sandbox.sh.
# This fragment only DEFINES tests.

# _pm_setup <sandbox> — start ONLY golem-1409 on the sandbox's private server.
# Its pane prints a marker and a multi-question tab bar, then echoes stdin (cat),
# so any keystroke that lands in it becomes visible in a later capture.
_pm_setup() {
    local sb="$1"
    command mkdir -p "$sb/.tmux"
    command chmod 700 "$sb/.tmux"
    /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$sb/.tmux" LC_ALL=C.UTF-8 \
        tmux new-session -d -s golem-1409 -x 120 -y 30 \
        "printf '%s\n' MARKER-1409 '←  ☐ Capture fix  ☐ Window size  ✔ Submit  →'; exec cat"
    # Wait (bounded) for the pane to paint the marker.
    local i=0
    while [ "$i" -lt 50 ]; do
        case "$(_pm_capture "$sb" =golem-1409:)" in *MARKER-1409*) return 0 ;; esac
        command sleep 0.1
        i=$((i + 1))
    done
    return 1
}

# _pm_capture <sandbox> <target> — capture-pane on the sandbox's server.
_pm_capture() {
    /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$1/.tmux" LC_ALL=C.UTF-8 \
        tmux capture-pane -p -t "$2" 2>/dev/null || true
}

# _pm_call <sandbox> <script> <bash snippet> — source <script> (main-guarded) in
# a clean bash on the sandbox's server and run <snippet>. Sets PM_RC; output is
# discarded — the assertions read the panes, which is where a misfire shows.
_pm_call() {
    local sb="$1" script="$2" snippet="$3"
    PM_RC=0
    /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$sb/.tmux" LC_ALL=C.UTF-8 \
        "$REAL_BASH" -c 'source "$1" >/dev/null 2>&1; eval "$2"' _ "$script" "$snippet" \
        >/dev/null 2>&1 || PM_RC=$?
}

_pm_teardown() {
    _rt_tmux "$1" kill-server >/dev/null 2>&1 || true
}

# Premise: on this tmux, the OLD bare spellings resolve golem-14 to golem-1409
# for both a session check and a pane capture. Without this, the cases below
# could pass against a tmux that never prefix-matched at all.
test_prefix_real_tmux_bare_target_resolves_sibling() {
    local sb rc=0
    _rt_need_tmux || return 0
    new_sandbox sb
    _pm_setup "$sb" || {
        _fail "golem-1409 never painted its marker on the private server"
        _pm_teardown "$sb"
        return 0
    }
    _rt_tmux "$sb" has-session -t golem-14 >/dev/null 2>&1 || rc=$?
    assert_exit 0 "$rc" "premise: bare has-session -t golem-14 succeeds via golem-1409"
    assert_contains "$(_pm_capture "$sb" golem-14)" "MARKER-1409" \
        "premise: bare capture-pane -t golem-14 reads golem-1409's pane"
    assert_equals "" "$(_pm_capture "$sb" =golem-14:)" \
        "the exact form =golem-14: captures nothing"
    _pm_teardown "$sb"
}

# Mode-check send paths: verify_send and verify_text for golem-14 must fail and
# must not type into golem-1409. The unique token makes a stray keystroke
# visible in 1409's echoing pane.
test_prefix_real_tmux_mode_check_send_does_not_hit_sibling() {
    local sb
    _rt_need_tmux || return 0
    new_sandbox sb
    _pm_setup "$sb" || {
        _fail "golem-1409 never painted its marker on the private server"
        _pm_teardown "$sb"
        return 0
    }
    _pm_call "$sb" "$SCRIPTS/golem-mode-check.sh" \
        'SLEEP=true; _pm_ok() { return 0; }; verify_send golem-14 _pm_ok SENT-BY-VERIFY-SEND Enter'
    assert_true "[ $PM_RC -ne 0 ]" "verify_send golem-14 fails (no exact golem-14 session)"
    _pm_call "$sb" "$SCRIPTS/golem-mode-check.sh" \
        'SLEEP=true; verify_text golem-14 SENT-BY-VERIFY-TEXT'
    assert_true "[ $PM_RC -ne 0 ]" "verify_text golem-14 fails (no exact golem-14 session)"
    command sleep 0.3
    local pane
    pane="$(_pm_capture "$sb" =golem-1409:)"
    assert_contains "$pane" "MARKER-1409" "control: golem-1409's pane is still readable"
    assert_not_contains "$pane" "SENT-BY-VERIFY-SEND" "verify_send for golem-14 typed nothing into golem-1409"
    assert_not_contains "$pane" "SENT-BY-VERIFY-TEXT" "verify_text for golem-14 typed nothing into golem-1409"
    # Positive control: the same calls aimed at the LIVE golem-1409 do type into
    # it. Without this, a source failure (function undefined, exit 127) would pass
    # every assertion above while sending nothing anywhere.
    _pm_call "$sb" "$SCRIPTS/golem-mode-check.sh" \
        'SLEEP=true; _pm_ok() { return 0; }; verify_send golem-1409 _pm_ok CONTROL-VERIFY-SEND Enter'
    assert_exit 0 "$PM_RC" "control: verify_send golem-1409 succeeds on the live session"
    _pm_call "$sb" "$SCRIPTS/golem-mode-check.sh" \
        'SLEEP=true; verify_text golem-1409 CONTROL-VERIFY-TEXT'
    command sleep 0.3
    pane="$(_pm_capture "$sb" =golem-1409:)"
    assert_contains "$pane" "CONTROL-VERIFY-SEND" "control: verify_send typed into the live golem-1409"
    assert_contains "$pane" "CONTROL-VERIFY-TEXT" "control: verify_text typed into the live golem-1409"
    _pm_teardown "$sb"
}

# Gate-watch classifier capture: the multi-question tab bar lives ONLY in
# golem-1409's pane. Asked about golem-14 with a visible footer that has no tab
# bar, pane_is_multi_question_form must answer false; asked about golem-1409 it
# answers true (the control that the bar is detectable at all).
test_prefix_real_tmux_classifier_does_not_read_sibling() {
    local sb visible
    _rt_need_tmux || return 0
    new_sandbox sb
    _pm_setup "$sb" || {
        _fail "golem-1409 never painted its marker on the private server"
        _pm_teardown "$sb"
        return 0
    }
    visible="  4. Type something.
  5. Chat about this

Enter to select · Tab/Arrow keys to navigate · Esc to cancel"
    _pm_call "$sb" "$SCRIPTS/golem-gate-watch.sh" \
        "pane_is_multi_question_form '$visible' golem-1409"
    assert_exit 0 "$PM_RC" "control: the tab bar in golem-1409's own pane is detected"
    _pm_call "$sb" "$SCRIPTS/golem-gate-watch.sh" \
        "pane_is_multi_question_form '$visible' golem-14"
    assert_true "[ $PM_RC -ne 0 ]" "golem-14's form check does not read golem-1409's tab bar"
    _pm_teardown "$sb"
}
