# shellcheck shell=bash
# golem-mode-check.sh — golem helper-script tests (issue #659).
#
# Covers the plan-mode drift check: the footer-anchored mode classifier, the
# two-source phase gate, the bounded auto-correct with post-send verification,
# and the fail-loud posture when tmux is absent.
#
# Sourced by tests/validate-golem-scripts.sh, which defines the path consts
# (MODE_CHECK / ...) and sources tests/lib/golem-sandbox.sh for the shared
# sandbox plumbing (new_sandbox / ...) BEFORE this file. This fragment therefore
# only DEFINES test functions; the entry point dispatches them from its explicit
# ordered run_test list.
#
# THE FIXTURES CARRY REAL GLYPH BYTES. Claude Code's mode footer is led by a
# box-drawing glyph, and the matcher requires it so a bare-words mention in prose
# cannot self-trip. A fixture that wrote the glyph as an escape sequence, or
# omitted it, would never match the matcher and would pass with OR without the
# fix — the escaped-fixture-cannot-self-match trap. So the pane builders below
# emit the literal bytes via printf and a dedicated test asserts the bare-words
# form does NOT match, proving the glyph is load-bearing rather than decorative.

# --- pane fixtures ----------------------------------------------------------

# _pane_footer <mode-line> — a realistic pane: some work output, a prompt, then
# the mode footer as the LAST line (where the matcher's footer window looks).
_pane_footer() {
    command printf 'running the tests\n  ✓ 12 passed\n\n> \n  %s\n' "$1"
}

# The three real footers, with genuine glyph bytes (⏸ = e28fb8, ⏵⏵ = e28fb5 x2).
_footer_plan() { command printf '\342\217\270 plan mode on (shift+tab to cycle)'; }
_footer_auto() { command printf '\342\217\265\342\217\265 auto mode on (shift+tab to cycle)'; }
_footer_accept() { command printf '\342\217\265\342\217\265 accept edits on (shift+tab to cycle)'; }

# plant_mode_tmux <sandbox> <pane-file> — a tmux stub whose `capture-pane` echoes
# the CURRENT contents of <pane-file>, `ls` reports one golem session, and
# `send-keys` appends to a log. Because capture-pane re-reads the file each call,
# a send-keys handler can REWRITE it to simulate the keystroke landing — which is
# what lets the auto-correct's send→re-scrape→confirm loop be tested honestly
# instead of assumed.
#
# <flip-file>, when present, makes the FIRST send-keys rewrite the pane to auto
# mode (the keystroke lands); when absent, send-keys changes nothing (the
# keystroke is swallowed / the mode will not stick).
plant_mode_tmux() {
    local sb="$1" panefile="$2" flip="${3:-}"
    command mkdir -p "$sb/bin"
    command cat >"$sb/bin/tmux" <<EOF
#!/usr/bin/env bash
# Test stub: a scriptable tmux for the mode-check tests.
case "\$1" in
    ls) printf '%s: 1 windows\n' '$(sb_session "$sb" 7)' ;;
    capture-pane) command cat "$panefile" ;;
    send-keys)
        printf '%s\n' "\$*" >>"$sb/send-keys.log"
        if [ -n "$flip" ] && [ -f "$flip" ]; then
            # The keystroke LANDS: repaint the pane in auto mode.
            printf 'running the tests\n  \342\234\223 12 passed\n\n> \n  \342\217\265\342\217\265 auto mode on (shift+tab to cycle)\n' >"$panefile"
            command rm -f "$flip"
        fi
        ;;
esac
exit 0
EOF
    command chmod +x "$sb/bin/tmux"
}

# plant_mode_tmux2 <sandbox> <paneA> <paneB> [flipB] — a two-session variant of
# the stub: `tmux ls` reports golem-7 AND golem-8, and capture-pane dispatches on
# the -t target so each golem has its own independently-controlled pane.
#
# This exists because a single-session stub cannot see a whole CLASS of bug: any
# per-golem outcome that is aggregated across the sweep (the run's exit code
# being the case in point) is trivially correct when there is only ever one
# golem. Only <flipB> is supported — golem-8 is the one that can be made to fix
# cleanly while golem-7 stays stuck, which is exactly the ordering that exposes a
# last-write-wins aggregation.
plant_mode_tmux2() {
    local sb="$1" paneA="$2" paneB="$3" flipB="${4:-}"
    command mkdir -p "$sb/bin"
    command cat >"$sb/bin/tmux" <<EOF
#!/usr/bin/env bash
# Test stub: two golem sessions with independent panes.
case "\$1" in
    ls) printf '%s: 1 windows\n' '$(sb_session "$sb" 7)' '$(sb_session "$sb" 8)' ;;
    capture-pane)
        case "\$*" in
            *'$(sb_session "$sb" 8)'*) command cat "$paneB" ;;
            *) command cat "$paneA" ;;
        esac
        ;;
    send-keys)
        printf '%s\n' "\$*" >>"$sb/send-keys.log"
        case "\$*" in
            *'$(sb_session "$sb" 8)'*)
                if [ -n "$flipB" ] && [ -f "$flipB" ]; then
                    printf 'work\n\n> \n  \342\217\265\342\217\265 auto mode on (shift+tab to cycle)\n' >"$paneB"
                    command rm -f "$flipB"
                fi
                ;;
        esac
        ;;
esac
exit 0
EOF
    command chmod +x "$sb/bin/tmux"
}

# run_mode_check <sandbox> [args...] — invoke golem-mode-check.sh in the sandbox
# with the stub tmux on PATH. Captures RUN_RC / RUN_OUT. A caller may set MODE_BASE
# (the watcher's GOLEM_BASE_REF) or MODE_PATH (the PATH behind the stub).
run_mode_check() {
    local sb="$1"
    shift
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            -uBASH_ENV \
            HOME="$sb" \
            PATH="$sb/bin:${MODE_PATH:-$PATH}" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_BASE_REF="${MODE_BASE:-main}" \
            "$REAL_BASH" "$MODE_CHECK" "$@" 2>&1)" || RUN_RC=$?
}

# _mode_worktree <sandbox> <issue> <commits> [phase] — build a golem worktree for
# issue <N> with <commits> commits beyond base, and optionally a next-issue state
# file recording <phase>. The two phase signals are set INDEPENDENTLY so each arm
# can be tested standing alone.
_mode_worktree() {
    local sb="$1" n="$2" commits="$3" phase="${4:-}"
    local wt="$sb/.worktrees/issue-$n"
    command mkdir -p "$wt"
    (
        cd "$wt" || exit 1
        # -b to PIN the initial branch away from `main`. Without it the branch
        # name comes from the host's init.defaultBranch, and on a host that sets
        # it to `main` (increasingly the default) the `git branch -f main HEAD`
        # below targets the CHECKED-OUT branch and git refuses: "cannot force
        # update the branch 'main' used by worktree at ...". `main` then never
        # moves to the base commit, `main..HEAD` counts 0, and every drift arm
        # silently reports no drift — exit 0 with empty output (#932). CI runners
        # leave init.defaultBranch unset, so this never fired there.
        git init -q -b golem-base .
        git config user.email t@t.t
        git config user.name t
        # commit.gpgsign=false on EVERY commit, matching what golem-sandbox.sh
        # already does for its own fixtures. An operator with global commit
        # signing (`commit.gpgsign=true` + an ssh/gpg agent) otherwise has every
        # commit here REFUSED — e.g. `error: 1Password: agent returned an
        # error` — so HEAD never exists, `git branch -f main HEAD` dies with
        # "not a valid object name", and `main..HEAD` cannot be counted. The
        # drift arms then report exit 0 and empty output, which reads as "no
        # drift detected" rather than "the fixture never built" (#932).
        git -c commit.gpgsign=false commit -q --allow-empty -m base
        git branch -f main HEAD
        local i=0
        while [ "$i" -lt "$commits" ]; do
            git -c commit.gpgsign=false commit -q --allow-empty -m "work $i"
            i=$((i + 1))
        done
    ) >/dev/null 2>&1
    if [ -n "$phase" ]; then
        command mkdir -p "$wt/.claude/memory/tmp"
        command printf '{"version":2,"issue":%s,"phase":"%s"}\n' "$n" "$phase" \
            >"$wt/.claude/memory/tmp/next-issue-$n.json"
    fi
}

# --- mode classifier --------------------------------------------------------

# Source the script (its main-guard returns early) to unit-test the matchers.
_source_mode_check() {
    # shellcheck source=/dev/null
    . "$MODE_CHECK"
}

test_mode_class_plan() {
    local out
    out="$(_source_mode_check && pane_mode_class "$(_pane_footer "$(_footer_plan)")")"
    assert_true "[ '$out' = 'plan' ]" "the plan-mode footer classifies as plan (got '$out')"
}

test_mode_class_auto() {
    local out
    out="$(_source_mode_check && pane_mode_class "$(_pane_footer "$(_footer_auto)")")"
    assert_true "[ '$out' = 'auto' ]" "the auto-mode footer classifies as auto (got '$out')"
}

test_mode_class_accept_edits() {
    local out
    out="$(_source_mode_check && pane_mode_class "$(_pane_footer "$(_footer_accept)")")"
    assert_true "[ '$out' = 'accept-edits' ]" "the accept-edits footer classifies as accept-edits (got '$out')"
}

# A pane with no mode footer is `unknown` — NOT a violation. The honest answer for
# a fresh session or a full-screen modal; treating it as drift would license a
# correction against a golem we cannot even classify.
test_mode_class_unknown_when_no_footer() {
    local out
    out="$(_source_mode_check && pane_mode_class "$(command printf 'just output\nno footer here\n')")"
    assert_true "[ '$out' = 'unknown' ]" "a footerless pane is unknown, not a violation (got '$out')"
}

# GLYPH IS LOAD-BEARING. The bare words "plan mode on" with no glyph — the shape
# that appears in prose, in this repo's own docs, and in golem work output — must
# NOT match. Without this the matcher could drop the glyph requirement and every
# other test here would still pass.
test_mode_class_bare_words_do_not_match() {
    local out
    out="$(_source_mode_check && pane_mode_class "$(_pane_footer 'plan mode on (shift+tab to cycle)')")"
    assert_true "[ '$out' = 'unknown' ]" "bare words without the glyph do not match (got '$out')"
}

# FOOTER ANCHORING (#246/#452). A plan-mode footer sitting in SCROLLBACK, with a
# real auto-mode footer below it, must classify as auto. This is the self-trip
# guard: a golem cat-ing this very file — which necessarily contains these
# phrases — would otherwise be reported as drifted and, under --fix, CORRECTED.
test_mode_class_scrollback_does_not_self_trip() {
    local pane out
    pane="$(
        command printf '  \342\217\270 plan mode on (shift+tab to cycle)\n'
        local i=0
        while [ "$i" -lt 20 ]; do
            command printf 'output line %s\n' "$i"
            i=$((i + 1))
        done
        command printf '  \342\217\265\342\217\265 auto mode on (shift+tab to cycle)\n'
    )"
    out="$(_source_mode_check && pane_mode_class "$pane")"
    assert_true "[ '$out' = 'auto' ]" \
        "a plan footer in scrollback does not self-trip; the real footer wins (got '$out')"
}

# --- phase gate -------------------------------------------------------------

# THE LOAD-BEARING NEGATIVE. A golem in plan mode that is LEGITIMATELY planning —
# no commits, phase "plan" — is NOT drift and must NOT be corrected. Correcting it
# would kick it out of plan mode mid-design and skip the very gate its level
# exists to enforce, silently turning an L3 run into an L4 one — a worse failure
# than the bug being fixed. Without this case the phase gate is untested and a
# naive footer-only check would pass every other test in this file.
test_mode_planning_golem_is_not_drift() {
    local sb
    new_sandbox sb
    _mode_worktree "$sb" 7 0 plan
    _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
    plant_mode_tmux "$sb" "$sb/pane.txt"
    run_mode_check "$sb" --once
    assert_exit 0 "$RUN_RC" "a legitimately-planning golem exits 0 (no drift)"
    assert_not_contains "$RUN_OUT" "DRIFT" "a planning golem is not reported as drift"
}

# And the auto-correct must not fire there either — the gate guards BOTH paths.
test_mode_planning_golem_is_not_corrected() {
    local sb
    new_sandbox sb
    _mode_worktree "$sb" 7 0 plan
    _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
    plant_mode_tmux "$sb" "$sb/pane.txt"
    run_mode_check "$sb" --once --fix
    assert_exit 0 "$RUN_RC" "--fix leaves a planning golem alone (exit 0)"
    assert_true "[ ! -s '$sb/send-keys.log' ]" \
        "no keystroke is sent to a golem that is legitimately planning"
}

# The #659 case: plan mode WITH commits beyond base. Commits mean past planning by
# definition, so this is unambiguous drift.
test_mode_drift_detected_via_commits() {
    local sb
    new_sandbox sb
    _mode_worktree "$sb" 7 2
    _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
    plant_mode_tmux "$sb" "$sb/pane.txt"
    run_mode_check "$sb" --once
    assert_exit 1 "$RUN_RC" "drift exits 1"
    assert_contains "$RUN_OUT" "DRIFT" "plan mode with commits beyond base is drift"
}

# The state-file arm standing ALONE: phase says implement, zero commits (a golem
# that has started implementing but not yet committed). Proves the primary signal
# works independently of the commit-count corroboration.
test_mode_drift_detected_via_state_file() {
    local sb phase
    for phase in implement ship; do
        new_sandbox sb
        _mode_worktree "$sb" 7 0 "$phase"
        _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
        plant_mode_tmux "$sb" "$sb/pane.txt"
        run_mode_check "$sb" --once
        assert_exit 1 "$RUN_RC" "drift via phase=$phase exits 1"
        assert_contains "$RUN_OUT" "DRIFT" "phase=$phase in plan mode is drift with no commits"
    done
}

# The commit arm standing ALONE, with NO state file at all — the case Josh's issue
# comment calls out: a Mode-2 worktree dispatch may never write one, so the check
# cannot depend on it.
test_mode_drift_detected_without_state_file() {
    local sb
    new_sandbox sb
    _mode_worktree "$sb" 7 3
    _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
    plant_mode_tmux "$sb" "$sb/pane.txt"
    run_mode_check "$sb" --once
    assert_exit 1 "$RUN_RC" "drift is detected with no state file present"
    assert_contains "$RUN_OUT" "DRIFT" "the commit-count arm stands alone"
}

# _stacked_worktree <sandbox> [base-ref] [detached: stay on a detached HEAD] — a parent branch one commit ahead of main, and
# golem 7's worktree made on it by the REAL worktree-new.sh. run_mode_check then
# runs with GOLEM_BASE_REF=main, as the watcher does in its own shell (#1831).
_stacked_worktree() {
    local sb="$1" base="${2:-parent}" g
    g=(/usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" -c user.name=t -c user.email=t@t.t -c commit.gpgsign=false)
    "${g[@]}" branch -f main HEAD >/dev/null 2>&1 || true
    [ -n "${3:-}" ] || "${g[@]}" checkout -q -b parent
    "${g[@]}" commit -q --allow-empty -m parent-work
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
            HOME="$sb" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_BASE_REF="$base" \
            GOLEM_WORKTREE_LOCAL_FILES="" \
            GOLEM_CARGO_CACHE_DIR="$sb/no-cargo-cache" \
            GOLEM_UV_CACHE_DIR="$sb/no-uv-cache" \
            "$REAL_BASH" "$WT_NEW" 7 2>&1)" || RUN_RC=$?
    assert_exit 0 "$RUN_RC" "control: the stacked worktree was created"
    assert_equals 1 "$("${g[@]}" rev-list --count main..feature/issue-7)" \
        "control: a count from main sees the parent's commit"
    _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
    command : >"$sb/flip"
    plant_mode_tmux "$sb" "$sb/pane.txt" "$sb/flip"
}

# _stacked_git <sandbox> <git args...> — git inside golem 7's worktree.
_stacked_git() {
    local sb="$1"
    shift
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "$sb/.worktrees/issue-7" \
        -c user.name=t -c user.email=t@t.t -c commit.gpgsign=false "$@"
}

# _set_phase <sandbox> <phase> — write golem 7's state file.
_set_phase() {
    command mkdir -p "$1/.worktrees/issue-7/.claude/memory/tmp"
    command printf '{"version":2,"issue":7,"phase":"%s"}\n' "$2" \
        >"$1/.worktrees/issue-7/.claude/memory/tmp/next-issue-7.json"
}

# The parent branch's commits are not the golem's (#1831). Checked with and
# without a state file: without one, only the fork record protects it. The parent
# ref and the fork commit both do so here; the commit-base and deleted-parent cases
# below pin the fork commit alone.
test_mode_stacked_planning_golem_is_not_corrected() {
    local sb
    new_sandbox sb
    _stacked_worktree "$sb"
    run_mode_check "$sb" --once --fix
    assert_exit 0 "$RUN_RC" "a stacked golem with no commits and no state file is healthy"
    _set_phase "$sb" plan
    run_mode_check "$sb" --once --fix
    assert_exit 0 "$RUN_RC" "and so is one whose state file says plan"
    assert_not_contains "$RUN_OUT" "UNCLEAR" "the parent's commit is not counted, so nothing conflicts"
    assert_true "[ ! -e '$sb/send-keys.log' ]" "no keystroke is sent"
}

# Control for the case above: the recorded fork commit must not mute real drift.
test_mode_stacked_golem_own_commit_is_drift() {
    local sb
    new_sandbox sb
    _stacked_worktree "$sb"
    _stacked_git "$sb" commit -q --allow-empty -m own
    run_mode_check "$sb" --once
    assert_exit 1 "$RUN_RC" "the stacked golem's own commit is drift"
    assert_contains "$RUN_OUT" "DRIFT" "and is reported as drift"
}

# A planning golem that moves its branch onto a newer main has upstream commits
# past its fork commit. They are not its own either.
test_mode_moved_onto_newer_main_is_not_drift() {
    local sb
    new_sandbox sb
    _stacked_worktree "$sb"
    _stacked_git "$sb" commit -q --allow-empty -m upstream
    _stacked_git "$sb" branch -f main HEAD
    run_mode_check "$sb" --once --fix
    assert_exit 0 "$RUN_RC" "commits already on the base ref are not the golem's"
    assert_true "[ ! -e '$sb/send-keys.log' ]" "no keystroke is sent"
}

# The same for a parent branch that advanced after the fork.
test_mode_moved_onto_newer_parent_is_not_drift() {
    local sb
    new_sandbox sb
    _stacked_worktree "$sb"
    _stacked_git "$sb" commit -q --allow-empty -m parent-more
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" checkout -q --detach
    _stacked_git "$sb" branch -f parent HEAD
    run_mode_check "$sb" --once --fix
    assert_exit 0 "$RUN_RC" "commits already on the parent branch are not the golem's"
    assert_true "[ ! -e '$sb/send-keys.log' ]" "no keystroke is sent"
    _stacked_git "$sb" commit -q --allow-empty -m own
    run_mode_check "$sb" --once
    assert_exit 1 "$RUN_RC" "control: its own commit on top is still drift"
}

# A merged parent branch is usually deleted. Its missing ref must not make the
# record unusable.
test_mode_deleted_parent_still_counts() {
    local sb
    new_sandbox sb
    _stacked_worktree "$sb"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" checkout -q --detach
    _stacked_git "$sb" branch -q -D parent
    run_mode_check "$sb" --once
    assert_exit 0 "$RUN_RC" "a planning golem whose parent is gone is healthy"
    assert_not_contains "$RUN_OUT" "UNCLEAR" "and is not unclear"
    _stacked_git "$sb" commit -q --allow-empty -m own
    run_mode_check "$sb" --once
    assert_exit 1 "$RUN_RC" "its own commit still counts"
    assert_contains "$RUN_OUT" "DRIFT" "and is reported as drift"
}

# A base that is a commit, not a ref, leaves the parent line blank.
test_mode_commit_base_still_counts() {
    local sb sha gd
    new_sandbox sb
    sha="$(/usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" -c user.name=t -c user.email=t@t.t \
        commit-tree "HEAD^{tree}" -p HEAD -m parent-work)"
    _stacked_worktree "$sb" "$sha"
    gd="$(_stacked_git "$sb" rev-parse --absolute-git-dir)"
    assert_equals "$sha|" "$(command sed -n 1p "$gd/golem-base")|$(command sed -n 2p "$gd/golem-base")" \
        "the record is the commit and a blank parent"
    run_mode_check "$sb" --once
    assert_exit 0 "$RUN_RC" "a planning golem is healthy"
    _stacked_git "$sb" commit -q --allow-empty -m own
    run_mode_check "$sb" --once
    assert_exit 1 "$RUN_RC" "its own commit is drift"
    assert_contains "$RUN_OUT" "DRIFT" "and is reported as drift"
}

# GOLEM_BASE_REF=HEAD must be recorded as the branch it named: read back inside the
# worktree, HEAD is the golem's own tip and would hide every commit.
test_mode_head_base_does_not_hide_own_commits() {
    local sb
    new_sandbox sb
    _stacked_worktree "$sb" HEAD
    _stacked_git "$sb" commit -q --allow-empty -m own
    run_mode_check "$sb" --once
    assert_exit 1 "$RUN_RC" "an own commit is drift when the base was HEAD"
    assert_contains "$RUN_OUT" "DRIFT" "and is reported as drift"
}

# With HEAD detached there is no branch to name, and git answers a literal `HEAD`.
test_mode_detached_head_base_is_not_recorded() {
    local sb gd
    new_sandbox sb
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" checkout -q --detach
    _stacked_worktree "$sb" HEAD detached
    gd="$(_stacked_git "$sb" rev-parse --absolute-git-dir)"
    assert_equals "" "$(command sed -n 2p "$gd/golem-base")" "the parent line is blank"
    _stacked_git "$sb" commit -q --allow-empty -m own
    run_mode_check "$sb" --once
    assert_exit 1 "$RUN_RC" "an own commit is drift"
    assert_contains "$RUN_OUT" "DRIFT" "and is reported as drift"
}

# A FIFO in place of either file must not hang the sweep. Bounded, so a
# regression fails here rather than hanging the suite.
test_mode_fifo_records_do_not_hang() {
    local sb which path pid i
    for which in state base; do
        new_sandbox sb
        _stacked_worktree "$sb"
        _stacked_git "$sb" commit -q --allow-empty -m own
        if [ "$which" = state ]; then
            _set_phase "$sb" plan
            path="$sb/.worktrees/issue-7/.claude/memory/tmp/next-issue-7.json"
        else
            path="$(_stacked_git "$sb" rev-parse --absolute-git-dir)/golem-base"
        fi
        command rm -f "$path"
        command mkfifo "$path"
        (
            run_mode_check "$sb" --once --fix
            command printf '%s\n%s\n' "$RUN_RC" "$RUN_OUT" >"$sb/fifo.out"
        ) &
        pid=$!
        i=0
        while [ ! -s "$sb/fifo.out" ] && [ "$i" -lt 30 ]; do
            command sleep 1
            i=$((i + 1))
        done
        assert_true "[ -s '$sb/fifo.out' ]" "a FIFO as the $which file does not hang the sweep"
        # Opening both ends releases a reader that did block.
        [ -s "$sb/fifo.out" ] || : <>"$path"
        wait "$pid"
        assert_contains "$(command cat "$sb/fifo.out")" "UNCLEAR" "a FIFO as the $which file is unclear"
    done
}

# A record we cannot use is reported, never corrected and never read as healthy.
# `main` is one git CAN resolve: used as a base it would count the parent again.
test_mode_unusable_fork_record_is_unclear() {
    local sb gd rec
    for rec in "" "main" "0123456789012345678901234567890123456789"; do
        new_sandbox sb
        _stacked_worktree "$sb"
        gd="$(_stacked_git "$sb" rev-parse --absolute-git-dir)"
        assert_file_exists "$gd/golem-base" "control: worktree-new.sh recorded the fork commit"
        command printf '%s\n' "$rec" >"$gd/golem-base"
        run_mode_check "$sb" --once --fix
        assert_exit 1 "$RUN_RC" "record '$rec' is unresolved"
        assert_contains "$RUN_OUT" "golem-7 — UNCLEAR" "record '$rec' is reported"
        _set_phase "$sb" plan
        run_mode_check "$sb" --once --fix
        assert_exit 0 "$RUN_RC" "record '$rec' with phase=plan is a planning golem"
        _set_phase "$sb" garbage
        run_mode_check "$sb" --once --fix
        assert_exit 1 "$RUN_RC" "record '$rec' with an unreadable phase is unresolved"
        assert_contains "$RUN_OUT" "golem-7 — UNCLEAR" "record '$rec' with an unreadable phase is reported"
        assert_true "[ ! -e '$sb/send-keys.log' ]" "record '$rec' sends no keystroke"
    done
}

# A dangling symlink is a file we cannot read, not an absent one: read as absent,
# either file would let the parent's or the golem's commits trigger a correction.
test_mode_dangling_symlinks_are_unclear() {
    local sb which path
    for which in state base; do
        new_sandbox sb
        _stacked_worktree "$sb"
        if [ "$which" = state ]; then
            _stacked_git "$sb" commit -q --allow-empty -m own
            _set_phase "$sb" plan
            path="$sb/.worktrees/issue-7/.claude/memory/tmp/next-issue-7.json"
        else
            path="$(_stacked_git "$sb" rev-parse --absolute-git-dir)/golem-base"
        fi
        command rm -f "$path"
        command ln -s "$sb/nowhere" "$path"
        run_mode_check "$sb" --once --fix
        assert_exit 1 "$RUN_RC" "a dangling $which symlink is unresolved"
        assert_contains "$RUN_OUT" "golem-7 — UNCLEAR" "a dangling $which symlink is reported"
        assert_true "[ ! -e '$sb/send-keys.log' ]" "a dangling $which symlink sends no keystroke"
    done
}

# A watcher whose GOLEM_BASE_REF names the golem's own branch would exclude every
# commit it made. That must not read as a healthy planning golem.
test_mode_own_branch_as_base_is_unclear() {
    local sb MODE_BASE
    for MODE_BASE in HEAD HEAD~1 @ feature/issue-7; do
        new_sandbox sb
        _stacked_worktree "$sb"
        _stacked_git "$sb" commit -q --allow-empty -m own
        run_mode_check "$sb" --once --fix
        assert_exit 1 "$RUN_RC" "GOLEM_BASE_REF=$MODE_BASE is unresolved"
        assert_contains "$RUN_OUT" "golem-7 — UNCLEAR" "GOLEM_BASE_REF=$MODE_BASE is reported"
        assert_true "[ ! -e '$sb/send-keys.log' ]" "GOLEM_BASE_REF=$MODE_BASE sends no keystroke"
    done
}

# The parent line holds a full ref name or a blank. HEAD, or the golem's own branch,
# would hide every commit the golem made.
test_mode_bad_parent_line_is_unclear() {
    local sb gd parent
    for parent in HEAD main refs/heads/feature/issue-7; do
        new_sandbox sb
        _stacked_worktree "$sb"
        gd="$(_stacked_git "$sb" rev-parse --absolute-git-dir)"
        command printf '%s\n%s\n' "$(_stacked_git "$sb" rev-parse HEAD)" "$parent" >"$gd/golem-base"
        _stacked_git "$sb" commit -q --allow-empty -m own
        run_mode_check "$sb" --once --fix
        assert_exit 1 "$RUN_RC" "parent line '$parent' is unresolved"
        assert_contains "$RUN_OUT" "golem-7 — UNCLEAR" "parent line '$parent' is reported"
        assert_true "[ ! -e '$sb/send-keys.log' ]" "parent line '$parent' sends no keystroke"
    done
}

# A worktree git cannot read is reported: it must not pass for a planning golem, nor
# be answered for by the main checkout around it.
test_mode_unreadable_worktree_is_unclear() {
    local sb gd which
    for which in no-git broken-git corrupt-head missing-detached missing-object empty-ref; do
        new_sandbox sb
        _stacked_worktree "$sb"
        _stacked_git "$sb" commit -q --allow-empty -m own
        gd="$(_stacked_git "$sb" rev-parse --absolute-git-dir)"
        case "$which" in
            no-git) command rm -f "$sb/.worktrees/issue-7/.git" ;;
            broken-git) command echo "gitdir: $sb/nowhere" >"$sb/.worktrees/issue-7/.git" ;;
            corrupt-head) command echo garbage >"$gd/HEAD" ;;
            missing-detached) command echo 0123456789012345678901234567890123456789 >"$gd/HEAD" ;;
            empty-ref) command : >"$sb/.git/refs/heads/feature/issue-7" ;;
            missing-object)
                command echo 0123456789012345678901234567890123456789 \
                    >"$sb/.git/refs/heads/feature/issue-7"
                ;;
        esac
        run_mode_check "$sb" --once --fix
        assert_exit 1 "$RUN_RC" "$which: an unreadable worktree is unresolved"
        assert_contains "$RUN_OUT" "golem-7 — UNCLEAR" "$which: an unreadable worktree is reported"
        assert_true "[ ! -e '$sb/send-keys.log' ]" "$which: no keystroke is sent"
    done
}

# A GOLEM_BASE_REF that does not resolve leaves nothing to count from. Checked with
# and without a fork record: neither may read as a healthy planning golem.
test_mode_unresolvable_base_is_unclear() {
    local sb which MODE_BASE=no-such-ref
    for which in record no-record; do
        new_sandbox sb
        _stacked_worktree "$sb"
        _stacked_git "$sb" commit -q --allow-empty -m own
        [ "$which" = record ] ||
            command rm -f "$(_stacked_git "$sb" rev-parse --absolute-git-dir)/golem-base"
        run_mode_check "$sb" --once --fix
        assert_exit 1 "$RUN_RC" "$which: an unresolvable base is unresolved"
        assert_contains "$RUN_OUT" "golem-7 — UNCLEAR" "$which: an unresolvable base is reported"
        assert_true "[ ! -e '$sb/send-keys.log' ]" "$which: no keystroke is sent"
    done
}

# A phase past planning decides alone: commits that cannot be counted must not turn
# real drift into an UNCLEAR that --fix never corrects.
test_mode_past_phase_beats_uncountable_commits() {
    local sb phase MODE_BASE=no-such-ref
    for phase in implement ship; do
        new_sandbox sb
        _stacked_worktree "$sb"
        _set_phase "$sb" "$phase"
        run_mode_check "$sb" --once
        assert_exit 1 "$RUN_RC" "phase=$phase is drift"
        assert_contains "$RUN_OUT" "DRIFT" "phase=$phase is reported as drift"
        assert_not_contains "$RUN_OUT" "UNCLEAR" "phase=$phase is not unclear"
    done
}

# With no commits there is nothing to contradict, whatever the state file holds: a
# half-written file or an unborn branch must not raise a report on every sweep.
test_mode_no_commits_is_never_unclear() {
    local sb which
    for which in unreadable unborn; do
        new_sandbox sb
        _mode_worktree "$sb" 7 0 plan
        command printf '{"phase":"pl' >"$sb/.worktrees/issue-7/.claude/memory/tmp/next-issue-7.json"
        [ "$which" = unreadable ] || _stacked_git "$sb" checkout -q --orphan unborn
        _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
        command : >"$sb/flip"
        plant_mode_tmux "$sb" "$sb/pane.txt" "$sb/flip"
        run_mode_check "$sb" --once --fix
        assert_exit 0 "$RUN_RC" "$which: a golem with no commits is healthy"
        assert_not_contains "$RUN_OUT" "UNCLEAR" "$which: and is not reported"
        assert_true "[ ! -e '$sb/send-keys.log' ]" "$which: no keystroke is sent"
    done
}

# Without jq the state file cannot be read, and it may say plan. The line names jq,
# so the operator does not go looking for a fault in the file.
test_mode_missing_jq_is_unclear() {
    local sb t MODE_PATH
    new_sandbox sb
    _mode_worktree "$sb" 7 2 plan
    _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
    command : >"$sb/flip"
    plant_mode_tmux "$sb" "$sb/pane.txt" "$sb/flip"
    command mkdir -p "$sb/nojq"
    for t in bash env git dirname basename cat sed grep tail tr cut awk sleep date mkdir rm; do
        command ln -s "$(command -v "$t")" "$sb/nojq/$t"
    done
    MODE_PATH="$sb/nojq"
    assert_true "! PATH='$sb/bin:$sb/nojq' command -v jq" "control: jq is hidden"
    run_mode_check "$sb" --once --fix
    assert_exit 1 "$RUN_RC" "commits beside a state file jq cannot read are unresolved"
    assert_contains "$RUN_OUT" "golem-7 — UNCLEAR" "and reported"
    assert_contains "$RUN_OUT" "jq is not on PATH" "and the line names jq"
    assert_true "[ ! -e '$sb/send-keys.log' ]" "no keystroke is sent"
}

# Commits beside a select/plan phase, or a state file that gives no phase:
# reported, never corrected (#1831). No golem-base here, so this is also the
# worktree an older version made.
test_mode_conflicting_signals_report_only() {
    local sb body
    for body in '{"phase":"select"}' '{"phase":"plan"}' '{"phase":"pl' '' '{}' \
        '{"phase":"plan:"}' '{"phase":"x\ngolem-9 — FORGED"}'; do
        new_sandbox sb
        _mode_worktree "$sb" 7 2 plan
        command printf '%s' "$body" >"$sb/.worktrees/issue-7/.claude/memory/tmp/next-issue-7.json"
        _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
        command : >"$sb/flip"
        plant_mode_tmux "$sb" "$sb/pane.txt" "$sb/flip"
        run_mode_check "$sb" --once --fix
        assert_exit 1 "$RUN_RC" "state file '$body' with commits is unresolved"
        assert_contains "$RUN_OUT" "golem-7 — UNCLEAR" "state file '$body' with commits is reported"
        assert_not_contains "$RUN_OUT" "FORGED" "an unknown phase value is never printed"
        assert_true "[ ! -e '$sb/send-keys.log' ]" "state file '$body' with commits sends no keystroke"
        run_mode_check "$sb" --once
        assert_exit 1 "$RUN_RC" "state file '$body': report mode is unresolved too"
        assert_contains "$RUN_OUT" "UNCLEAR" "state file '$body': report mode says UNCLEAR"
        assert_not_contains "$RUN_OUT" "DRIFT" "state file '$body': report mode does not advise --fix"
    done
}

# --fix leaves phase=plan alone, so the pipeline has to move the phase on after
# approval, or real drift (#659) is only ever reported.
test_mode_planning_skill_advances_the_phase() {
    assert_contains "$(command cat "$SCRIPTS/../skills/next-issue/phase2-plan.md")" \
        'first set `"phase": "implement"` in the state file' "the Implement step sets phase=implement"
    assert_contains "$(command cat "$SCRIPTS/../skills/next-issue/SKILL.md")" \
        'After approval, set `"phase": "implement"`' "and so does the plan-gated resume"
}

# A HEALTHY implementing golem in auto mode is not a violation. This guards the
# resolver-authority decision: issue #659's invariant table proposed acceptEdits
# for L1-L3, but the resolver and golem-launch.sh both say auto for L2-L4, so a
# check built from the issue's table verbatim would flag every healthy L3 golem.
test_mode_auto_while_implementing_is_not_drift() {
    local sb
    new_sandbox sb
    _mode_worktree "$sb" 7 2 implement
    _pane_footer "$(_footer_auto)" >"$sb/pane.txt"
    plant_mode_tmux "$sb" "$sb/pane.txt"
    run_mode_check "$sb" --once
    assert_exit 0 "$RUN_RC" "an implementing golem in auto mode is healthy (exit 0)"
    assert_not_contains "$RUN_OUT" "DRIFT" "auto mode past planning is not drift"
}

# --- auto-correct -----------------------------------------------------------

# The keystroke LANDS: send → re-scrape → confirmed, reported once.
test_mode_fix_corrects_and_confirms() {
    local sb
    new_sandbox sb
    _mode_worktree "$sb" 7 2
    _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
    command : >"$sb/flip"
    plant_mode_tmux "$sb" "$sb/pane.txt" "$sb/flip"
    run_mode_check "$sb" --once --fix
    assert_exit 0 "$RUN_RC" "a corrected golem exits 0"
    assert_contains "$RUN_OUT" "auto-corrected" "the correction is reported LOUDLY, not silently"
    assert_true "[ -s '$sb/send-keys.log' ]" "a keystroke was actually sent"
}

# The keystroke does NOT stick (no flip file → send-keys changes nothing). The
# check must BOUND its attempts and escalate rather than loop forever. This whole
# bug class is "the keystroke did not do what was assumed", so a fire-and-forget
# implementation would hang here instead of failing.
test_mode_fix_bounded_then_escalates() {
    local sb attempts
    new_sandbox sb
    _mode_worktree "$sb" 7 2
    _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
    plant_mode_tmux "$sb" "$sb/pane.txt"
    run_mode_check "$sb" --once --fix
    assert_exit 1 "$RUN_RC" "an uncorrectable golem exits 1"
    assert_contains "$RUN_OUT" "ESCALATION" "a mode that will not stick escalates to the operator"
    attempts="$(command wc -l <"$sb/send-keys.log" | command tr -d ' ')"
    assert_true "[ '$attempts' -eq 3 ]" \
        "attempts are bounded at GOLEM_MODE_FIX_ATTEMPTS=3, not unbounded (sent $attempts)"
}

# The attempt bound is configurable, and the bound is what is honored — not a
# hardcoded 3 that merely happens to match the default.
test_mode_fix_attempts_env_override() {
    local sb attempts
    new_sandbox sb
    _mode_worktree "$sb" 7 2
    _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
    plant_mode_tmux "$sb" "$sb/pane.txt"
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            -uBASH_ENV \
            HOME="$sb" PATH="$sb/bin:$PATH" \
            GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_BASE_REF=main GOLEM_MODE_FIX_ATTEMPTS=1 \
            "$REAL_BASH" "$MODE_CHECK" --once --fix 2>&1)" || RUN_RC=$?
    attempts="$(command wc -l <"$sb/send-keys.log" | command tr -d ' ')"
    assert_true "[ '$attempts' -eq 1 ]" \
        "GOLEM_MODE_FIX_ATTEMPTS=1 sends exactly one keystroke (sent $attempts)"
}

# The auto-correct must send tmux's BACK-TAB key name, not the `S-Tab` modifier
# form. Measured on tmux 3.5a: `send-keys S-Tab` delivers `^I` — a PLAIN TAB with
# the Shift modifier silently dropped — while `send-keys BTab` delivers `^[[Z`,
# the real CSI Z shift-tab. Both return rc=0, so the send's own exit status
# cannot tell them apart; only asserting on the key ARGUMENT can. With `S-Tab`
# the golem gets a bare Tab in its prompt, the mode never cycles, and the loop
# burns every attempt before escalating a golem it could have fixed.
test_mode_fix_sends_backtab_not_s_tab() {
    local sb
    new_sandbox sb
    _mode_worktree "$sb" 7 2
    _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
    command : >"$sb/flip"
    plant_mode_tmux "$sb" "$sb/pane.txt" "$sb/flip"
    run_mode_check "$sb" --once --fix
    assert_contains "$(command cat "$sb/send-keys.log")" "BTab" \
        "the mode-cycle keystroke is tmux's BTab (real shift-tab)"
    assert_not_contains "$(command cat "$sb/send-keys.log")" "S-Tab" \
        "never S-Tab, which tmux downgrades to a plain Tab"
}

# An `unknown` pane read after the send is NOT a confirmed correction. `unknown`
# is the documented "cannot tell" state (a pane that has not repainted, a modal
# raised by the keystroke itself); accepting it would report a fix that was never
# verified — the exact assume-the-keystroke-worked failure this check exists to
# close, and a contradiction of pane_mode_class's own contract. It must consume a
# retry and ultimately escalate instead.
test_mode_fix_unknown_pane_is_not_a_confirmed_fix() {
    local sb
    new_sandbox sb
    _mode_worktree "$sb" 7 2
    _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
    command : >"$sb/flip"
    # The "keystroke lands" path rewrites the pane to a FOOTERLESS body, which
    # classifies as `unknown` — not plan, but not a confirmed working mode.
    command mkdir -p "$sb/bin"
    command cat >"$sb/bin/tmux" <<EOF
#!/usr/bin/env bash
case "\$1" in
    ls) printf '%s: 1 windows\n' '$(sb_session "$sb" 7)' ;;
    capture-pane) command cat "$sb/pane.txt" ;;
    send-keys)
        printf '%s\n' "\$*" >>"$sb/send-keys.log"
        printf 'some output\nno mode footer at all\n' >"$sb/pane.txt"
        ;;
esac
exit 0
EOF
    command chmod +x "$sb/bin/tmux"
    run_mode_check "$sb" --once --fix
    assert_exit 1 "$RUN_RC" "an unconfirmable correction exits 1, not 0"
    assert_contains "$RUN_OUT" "ESCALATION" "an unknown pane escalates rather than claiming success"
    assert_not_contains "$RUN_OUT" "auto-corrected" "an unverified mode is never reported as corrected"
}

# --- multi-golem aggregation ------------------------------------------------

# STICKY-WORST EXIT CODE. golem-7 cannot be fixed (escalates); golem-8, processed
# after it, fixes cleanly. The run must still exit non-zero — a later golem's
# success must not overwrite an earlier golem's unresolved escalation, or a sweep
# that PRINTED an escalation would report "all handled" to its caller and the
# waiting golem would go unnoticed. Every other test here drives a single-session
# stub, where any aggregation is trivially correct; this is the only shape that
# can see the bug.
test_mode_multi_golem_escalation_is_sticky() {
    local sb
    new_sandbox sb
    _mode_worktree "$sb" 7 2
    _mode_worktree "$sb" 8 2
    _pane_footer "$(_footer_plan)" >"$sb/paneA.txt"
    _pane_footer "$(_footer_plan)" >"$sb/paneB.txt"
    command : >"$sb/flipB"
    plant_mode_tmux2 "$sb" "$sb/paneA.txt" "$sb/paneB.txt" "$sb/flipB"
    run_mode_check "$sb" --once --fix
    assert_contains "$RUN_OUT" "ESCALATION" "the unfixable golem escalates"
    assert_contains "$RUN_OUT" "auto-corrected" "the fixable golem is still corrected"
    assert_exit 1 "$RUN_RC" \
        "a later golem's clean fix does NOT clear the earlier escalation (sticky-worst)"
}

# Both golems healthy across a multi-session sweep → exit 0. Guards the sticky
# latch against the opposite error: a latch that never clears would report
# failure on a clean fleet, making the exit code useless in the other direction.
test_mode_multi_golem_all_healthy_exits_zero() {
    local sb
    new_sandbox sb
    _mode_worktree "$sb" 7 2 implement
    _mode_worktree "$sb" 8 2 implement
    _pane_footer "$(_footer_auto)" >"$sb/paneA.txt"
    _pane_footer "$(_footer_auto)" >"$sb/paneB.txt"
    plant_mode_tmux2 "$sb" "$sb/paneA.txt" "$sb/paneB.txt"
    run_mode_check "$sb" --once
    assert_exit 0 "$RUN_RC" "a fleet with no drift exits 0"
    assert_not_contains "$RUN_OUT" "DRIFT" "no drift is reported for healthy golems"
}

# --- verify-send (the #659 rider) -------------------------------------------

# Fail closed (#1357): when golem 7's session cannot be resolved (no repo root,
# so no repo key), verify-send refuses and types nothing. Falling back to the
# bare, host-global `golem-7` could address another repo's golem.
test_mode_verify_send_unresolvable_session_fails_closed() {
    local nr
    nr="$(command mktemp -d "$WORKDIR/norepo.XXXXXX")"
    command mkdir -p "$nr/bin"
    command printf '#!/usr/bin/env bash\nLOG=%s\n' "'$nr/send-keys.log'" >"$nr/bin/tmux"
    command cat >>"$nr/bin/tmux" <<'STUB'
case "$1" in
    send-keys) printf '%s\n' "$*" >>"$LOG" ;;
esac
exit 0
STUB
    command chmod +x "$nr/bin/tmux"
    run_mode_check "$nr" verify-send 7 1 Enter
    assert_true "[ $RUN_RC -ne 0 ]" "an unresolvable session is a failure (rc=$RUN_RC)"
    assert_true "[ ! -e '$nr/send-keys.log' ]" "no keystroke reached any session"
    assert_contains "$RUN_OUT" "cannot resolve golem-7's tmux session" "the refusal says why"
}

# A send that changes the pane is CONFIRMED.
test_mode_verify_send_confirms_delivery() {
    local sb
    new_sandbox sb
    _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
    command : >"$sb/flip"
    plant_mode_tmux "$sb" "$sb/pane.txt" "$sb/flip"
    run_mode_check "$sb" verify-send 7 1 Enter
    assert_exit 0 "$RUN_RC" "a delivered send exits 0"
    assert_contains "$RUN_OUT" "confirmed" "delivery is confirmed by re-scrape"
}

# A send SWALLOWED by an open modal leaves the pane unchanged. tmux still reports
# success — it delivered to the pane, the application discarded it — so exit
# status alone proves nothing. This is the rider: two such sends vanished during
# the reported session and were only found by grepping the transcript.
test_mode_verify_send_detects_swallowed() {
    local sb
    new_sandbox sb
    _pane_footer "$(_footer_plan)" >"$sb/pane.txt"
    plant_mode_tmux "$sb" "$sb/pane.txt"
    run_mode_check "$sb" verify-send 7 1 Enter
    assert_exit 1 "$RUN_RC" "a swallowed send exits non-zero"
    assert_contains "$RUN_OUT" "NOT CONFIRMED" "a swallowed send is reported, not assumed delivered"
}

# --- fail-loud + usage ------------------------------------------------------

# Absent tmux must FAIL LOUD, never report a clean "no drift". A check that says
# healthy because it could not look is indistinguishable from a working check —
# the #538/#571 skip-sentinel lesson.
test_mode_missing_tmux_fails_loud() {
    local sb
    new_sandbox sb
    # Only tmux may be missing: without git the no-repo-root check (#1554) fires first.
    command mkdir -p "$sb/notmux"
    command ln -s "$(command -v git)" "$sb/notmux/git"
    command ln -s "$(command -v dirname)" "$sb/notmux/dirname"
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            -uBASH_ENV \
            HOME="$sb" PATH="$sb/notmux" \
            "$REAL_BASH" "$MODE_CHECK" --once 2>&1)" || RUN_RC=$?
    assert_exit 2 "$RUN_RC" "missing tmux exits 2, not 0"
    assert_contains "$RUN_OUT" "tmux not found" "the failure names the missing tool"
    assert_not_contains "$RUN_OUT" "No live golem" "it must NOT report a clean scan it could not perform"
}

test_mode_unknown_arg_exits_2() {
    local sb
    new_sandbox sb
    plant_mode_tmux "$sb" "$sb/pane.txt"
    command : >"$sb/pane.txt"
    run_mode_check "$sb" --bogus
    assert_exit 2 "$RUN_RC" "an unknown argument exits 2"
}

test_mode_bad_interval_exits_2() {
    local sb
    new_sandbox sb
    plant_mode_tmux "$sb" "$sb/pane.txt"
    command : >"$sb/pane.txt"
    run_mode_check "$sb" --watch --interval 0
    assert_exit 2 "$RUN_RC" "a non-positive --interval exits 2"
}
