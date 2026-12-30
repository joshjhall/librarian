#!/usr/bin/env bash
# golem-mode-check.sh — detect (and optionally auto-correct) PERMISSION-MODE
# DRIFT in live golems: a golem still sitting in plan mode long after its plan
# was approved (issue #659).
#
# The failure it closes: two golems dispatched at L3 stayed in plan mode for
# their whole implementation phase. Every Edit/Write raised a permission prompt
# — ~40 hand-approvals across two golems — so L3 ("plan-gated, then autonomous
# to a green PR") silently degraded to L1. Nothing errored. The only tell was
# the pane footer, which reads as cosmetic while the golem narrates file writes,
# so ~90 minutes went into trust state, settings.local.json and classifier
# behavior before the operator spotted it.
#
# MODE WITHOUT PHASE IS NOT A VIOLATION — the load-bearing rule
# ------------------------------------------------------------
# Plan mode is perfectly LEGAL before ExitPlanMode: that is the entire point of
# a plan-gated level. A naive footer grep fires on every golem that is
# correctly mid-research, and the first hand-rolled version of this check did
# exactly that. So a golem is flagged only when its mode is plan AND its phase
# is definitively PAST planning.
#
# This gate is load-bearing for the AUTO-CORRECT, not just the alert. A
# correction sent to a golem that is legitimately planning would kick it out of
# plan mode mid-design and skip the very gate its level exists to enforce —
# silently turning an L3 run into an L4 one. That is a WORSE failure than the
# bug being fixed, so the phase gate guards both paths.
#
# Phase is inferred from TWO sources, deliberately:
#   1. PRIMARY — the golem's next-issue-{N}.json `phase` field. Direct, but can
#      be stale or absent (a worktree dispatch may never write one).
#   2. CORROBORATING — the golem's OWN commits: HEAD minus the fork commit and
#      parent branch that worktree-new.sh recorded, minus GOLEM_BASE_REF. It
#      stands alone when there is no state file. A worktree with no record is
#      counted from GOLEM_BASE_REF only, which on a stacked worktree also counts
#      the parent branch's commits (#1831).
# A post-planning phase, or own commits with no state file, means past planning.
# Own commits beside a `select`/`plan` phase or an unreadable state file is
# UNCLEAR: reported, never corrected. So are commits we cannot count, unless
# the phase is `select`/`plan`: nothing then contradicts it.
# Neither signal means still planning (fail SAFE — toward not correcting).
#
# FAIL LOUD, never a silent clean report
# --------------------------------------
# Missing tmux exits NON-ZERO with an actionable message; a state file we cannot
# read (jq missing, bad JSON) beside commits is reported as UNCLEAR, exit 1. A
# check that reports "no drift" because it could not look is indistinguishable
# from a working check — that is how a gate sits inert unnoticed (the #538/#571
# skip-sentinel lesson).
#
# NEVER FIRE-AND-FORGET A KEYSTROKE
# ---------------------------------
# This entire bug class is "the keystroke did not do what was assumed". So the
# auto-correct sends, then RE-SCRAPES to confirm the transition landed, retrying
# up to GOLEM_MODE_FIX_ATTEMPTS times before escalating to the operator. The
# same send-then-verify primitive (verify_send) also closes the issue's rider: a
# `tmux send-keys` to a golem with a permission modal open is silently swallowed
# — the text goes nowhere and never reaches the transcript. Two such sends were
# lost during the reported session and were only caught by grepping the golem's
# transcript afterward.
#
# Every correction is reported LOUDLY. A golem silently put back into a working
# mode still gets a line and a feed entry, because a RECURRING correction means
# the root cause is still live — which silence would hide.
#
# Config (env-overridable; defaults in config.sh):
#   GOLEM_WORKTREE_DIR        (.worktrees)
#   GOLEM_STATUS_DIR          (.worktrees/.status)
#   GOLEM_BASE_REF            (origin/main) — excluded from a golem's own commits
#   GOLEM_MODE_FIX_ATTEMPTS   (3)  per-golem auto-correct bound
#   GOLEM_MODE_CHECK_INTERVAL (60) --watch cadence, seconds
#   GOLEM_PANE_FOOTER_LINES   (8)  footer window, shared with golem-gate-watch.sh
#
# Usage:
#   golem-mode-check.sh                    one-shot report (default; --once)
#   golem-mode-check.sh --fix              report + bounded auto-correct
#   golem-mode-check.sh --watch [--fix]    poll until killed; an unchanged finding
#                                          prints once, not every sweep (#1867)
#   golem-mode-check.sh --interval S       override the --watch cadence
#   golem-mode-check.sh --all              sweep EVERY golem on the host, not
#                                          just mine + unknown-owner (#1360)
#   golem-mode-check.sh verify-send <N> <keys...>
#                                          send keys to golem-N and CONFIRM the
#                                          pane changed (the swallowed-send guard)
#   golem-mode-check.sh verify-text <N> <text>
#                                          relay a free-text directive to golem-N
#                                          as payload-then-submit, and CONFIRM the
#                                          composer emptied (the unsubmitted guard)
#   Both verify-* subcommands accept `--cross-owner <reason>` (before or right
#   after <N>): without it they refuse, exit 4, on a golem another orchestrator
#   owns (golem-owner.sh, #1360); with it the send is logged to both owners' feeds.
#
# Exit status (one-shot): 0 no drift · 1 drift found (report mode), a golem could
# not be corrected (--fix), or its phase is unclear (either mode) · 2
# usage/environment error (fail-loud).
set -uo pipefail

# --- Portable tool resolution (#443) ----------------------------------------
# Mirrors golem-status.sh / golem-gate-watch.sh: honor PATH first (the
# `command -v` builtin needs no external binary), then scan the standard bin
# dirs so this still resolves under a stripped PATH, then yield the bare name.
# Candidates are bare DIRECTORIES, not /usr/bin/<tool> literals, so the #443
# lint does not flag them.
_BIN_CANDIDATE_DIRS="/usr/bin /bin /usr/local/bin /opt/homebrew/bin /sbin /usr/sbin"
_bin() {
    _br="$(command -v "$1" 2>/dev/null || true)"
    if [ -z "$_br" ]; then
        for _bd in $_BIN_CANDIDATE_DIRS; do
            [ -x "$_bd/$1" ] && {
                _br="$_bd/$1"
                break
            }
        done
    fi
    printf '%s' "${_br:-$1}"
}
DIRNAME="$(_bin dirname)"
GREP="$(_bin grep)"
SED="$(_bin sed)"
SLEEP="$(_bin sleep)"
TAIL="$(_bin tail)"

SCRIPT_DIR="$(cd "$("$DIRNAME" "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./config.sh
. "$SCRIPT_DIR/config.sh" || exit 2
# An inherited GIT_DIR or GIT_COMMON_DIR overrides `git -C`, so a golem's commit
# count would describe another repository, and --fix could take a planning golem out
# of plan mode (#1868). Same scrub as worktree-new.sh (#328), and as loud: a
# readonly variable cannot be unset, and then nothing below can be trusted.
# shellcheck disable=SC2046  # intentional word-split: unset each scrub var by name
unset $(_git_env_scrub_names) || {
    command echo "golem-mode-check: cannot clear the inherited git environment" >&2
    return 2 2>/dev/null || exit 2
}
# Ownership guard (#1360): every keystroke this script sends to a golem passes
# owner_require, and the sweep enumerates through owner_list_sessions.
# shellcheck source=./golem-owner.sh
. "$SCRIPT_DIR/golem-owner.sh"

# Checked in the sweep path below, not here, so --help works outside a repo.
root="$(repo_root 2>/dev/null)" || root=""
resolver="$SCRIPT_DIR/autonomy-resolve.sh"

# Footer window shared with golem-gate-watch.sh, same env knob so the two agree.
pane_footer_lines="${GOLEM_PANE_FOOTER_LINES:-8}"

# ---------------------------------------------------------------------------
# Mode classification
# ---------------------------------------------------------------------------
# Claude Code paints the current permission mode in the pane FOOTER. The three
# shapes we care about are the plan-mode indicator, the auto-mode indicator, and
# the accept-edits indicator, each led by a distinctive box-drawing glyph.
#
# Two guards, both borrowed from golem-gate-watch.sh's matcher discipline
# (#246/#452), and BOTH load-bearing here:
#
#   1. FOOTER-ANCHORED. Match only the last $pane_footer_lines lines, never the
#      whole scrollback. This script and its tests necessarily discuss these
#      very phrases, so a golem reading/grepping either file would self-trip a
#      whole-scrollback matcher into a false drift report — and under --fix, a
#      false CORRECTION.
#   2. GLYPH-REQUIRED. Each arm requires its box-drawing glyph, so a bare-words
#      mention in prose or work output stays unmatched. The glyphs are built
#      from \u escapes via printf rather than written literally, so this file
#      does not contain a matchable footer even inside the footer window of a
#      pane that happens to be displaying it.
MODE_GLYPH_PLAN="$(command printf '\342\217\270')"             # pause bar — plan mode
MODE_GLYPH_AUTO="$(command printf '\342\217\265\342\217\265')" # double chevron — auto mode

# pane_mode_class <pane-text> — echo the golem's current mode:
#   plan | auto | accept-edits | unknown
# `unknown` is the honest answer for a pane with no readable mode footer (a
# fresh session, a full-screen modal, a cleared pane); callers must treat it as
# "cannot tell", never as a violation and never as a licence to correct.
pane_mode_class() {
    _pmc_footer="$("$TAIL" -n "$pane_footer_lines" <<<"$1")"
    case "$_pmc_footer" in
        *"$MODE_GLYPH_PLAN"*"plan mode on"*)
            command echo "plan"
            return 0
            ;;
        *"$MODE_GLYPH_AUTO"*"auto mode on"*)
            command echo "auto"
            return 0
            ;;
        *"$MODE_GLYPH_AUTO"*"accept edits on"*)
            command echo "accept-edits"
            return 0
            ;;
    esac
    command echo "unknown"
}

# ---------------------------------------------------------------------------
# Phase inference
# ---------------------------------------------------------------------------

# golem_state_phase <issue-n> — the `phase` field from the golem's per-issue
# next-issue state file inside its worktree; empty when there is no file (a Mode-2
# worktree dispatch may never write one), `unreadable` when there is one but it
# gives no known phase (no jq, bad JSON, half-written). The two differ: with no
# file the commit count decides alone, but a file we cannot read might say `plan`
# (#1831). A golem writes that file, so an unknown value is never passed on to the
# match or the output below.
golem_state_phase() {
    _gsp_n="$1"
    _gsp_f="$root/$GOLEM_WORKTREE_DIR/issue-$_gsp_n/.claude/memory/tmp/next-issue-$_gsp_n.json"
    # -L too: a dangling symlink is a file we cannot read, not an absent one.
    [ -e "$_gsp_f" ] || [ -L "$_gsp_f" ] || return 0
    # Regular files only: opening a FIFO here would hang the whole sweep.
    [ -f "$_gsp_f" ] || {
        command echo unreadable
        return 0
    }
    _gsp_p="$(jq -r '.phase // empty' "$_gsp_f" 2>/dev/null)" || _gsp_p=""
    case "$_gsp_p" in
        select | plan | implement | ship) command echo "$_gsp_p" ;;
        *) command echo unreadable ;;
    esac
}

# golem_commit_count <issue-n> — the golem's own commits; empty when there is
# nothing to count (no worktree, unborn branch), `unusable` when git cannot read the
# worktree, the fork record exists but cannot be used, or GOLEM_BASE_REF does not
# resolve or names the golem's own branch (excluding that would hide every commit).
#
# worktree-new.sh writes `golem-base` in the worktree's git dir: the fork commit,
# then the full name of the ref it forked from (blank if there was none). The
# parent's current tip and GOLEM_BASE_REF are excluded as well, because a planning
# golem that moves onto a newer parent or a newer main gains commits that are not
# its own. With no record (a worktree made by an older version), GOLEM_BASE_REF is
# the only base. A bad record never falls back to that: it would restore the
# stacked miscount (#1831).
golem_commit_count() {
    _gcc_n="$1"
    _gcc_wt="$root/$GOLEM_WORKTREE_DIR/issue-$_gcc_n"
    [ -d "$_gcc_wt" ] || return 0
    # Without its own .git, git would answer for the main checkout instead.
    if [ ! -e "$_gcc_wt/.git" ] ||
        ! _gcc_gd="$(git -C "$_gcc_wt" rev-parse --absolute-git-dir 2>/dev/null)"; then
        command echo unusable
        return 0
    fi
    if ! git -C "$_gcc_wt" rev-parse --verify --quiet "HEAD^{commit}" >/dev/null 2>&1; then
        # A branch with no commit yet has nothing to count; any other HEAD is broken.
        if ! _gcc_ref="$(git -C "$_gcc_wt" symbolic-ref -q HEAD 2>/dev/null)" ||
            git -C "$_gcc_wt" rev-parse --verify --quiet "$_gcc_ref" >/dev/null 2>&1; then
            command echo unusable
        fi
        return 0
    fi
    if ! git -C "$_gcc_wt" rev-parse --verify --quiet "$GOLEM_BASE_REF^{commit}" >/dev/null 2>&1; then
        command echo unusable
        return 0
    fi
    # HEAD and @ forms would resolve to the golem's own tip here.
    _gcc_own="$(git -C "$_gcc_wt" rev-parse --symbolic-full-name HEAD 2>/dev/null)" || _gcc_own=HEAD
    case "$GOLEM_BASE_REF" in
        HEAD | HEAD[~^@]* | @*) _gcc_ref="$_gcc_own" ;;
        *) _gcc_ref="$(git -C "$_gcc_wt" rev-parse --symbolic-full-name "$GOLEM_BASE_REF" 2>/dev/null)" || _gcc_ref="" ;;
    esac
    if [ "$_gcc_ref" = "$_gcc_own" ]; then
        command echo unusable
        return 0
    fi
    if [ ! -e "$_gcc_gd/golem-base" ] && [ ! -L "$_gcc_gd/golem-base" ]; then
        git -C "$_gcc_wt" rev-list --count HEAD "^$GOLEM_BASE_REF" 2>/dev/null || command echo unusable
        return 0
    fi
    _gcc_base="" _gcc_parent=""
    if [ -f "$_gcc_gd/golem-base" ]; then
        { IFS= read -r _gcc_base && IFS= read -r _gcc_parent; } 2>/dev/null <"$_gcc_gd/golem-base" || true
    fi
    case "$_gcc_base" in
        '' | *[!0-9a-f]*)
            command echo unusable
            return 0
            ;;
    esac
    # worktree-new.sh writes a full ref name or a blank, and never this branch.
    case "$_gcc_parent" in
        "$_gcc_own") _gcc_base="" ;;
        '' | refs/*) ;;
        *) _gcc_base="" ;;
    esac
    [ -n "$_gcc_base" ] || {
        command echo unusable
        return 0
    }
    set -- HEAD "^$_gcc_base"
    for _gcc_ref in "$_gcc_parent" "$GOLEM_BASE_REF"; do
        [ -n "$_gcc_ref" ] || continue
        # A ref that is gone (a merged parent) has nothing left to exclude.
        git -C "$_gcc_wt" rev-parse --verify --quiet "$_gcc_ref^{commit}" >/dev/null 2>&1 || continue
        set -- "$@" "^$_gcc_ref"
    done
    git -C "$_gcc_wt" rev-list --count "$@" 2>/dev/null || command echo unusable
}

# golem_past_planning <issue-n> — 0 when the golem is DEFINITIVELY past its
# planning phase, 1 when it is still planning or nothing says otherwise, 2 when it
# is unclear, with the reason in _gpp_why.
#
# Fails SAFE toward "still planning": a false positive here means yanking a
# designing golem out of plan mode and skipping its gate. Under-reporting costs a
# missed correction; over-reporting silently converts L3 into L4. So the caller
# reports a 2 and never corrects it (#1831).
golem_past_planning() {
    _gpp_n="$1"
    _gpp_why=""
    _gpp_phase="$(golem_state_phase "$_gpp_n")"
    case "$_gpp_phase" in
        implement | ship) return 0 ;;
    esac
    _gpp_commits="$(golem_commit_count "$_gpp_n")"
    case "$_gpp_commits:$_gpp_phase" in
        unusable:select | unusable:plan) return 1 ;;
        unusable:*)
            _gpp_why="its commits cannot be counted: git cannot read its worktree, its fork record (golem-base) is unusable, or GOLEM_BASE_REF does not resolve or names its own branch"
            return 2
            ;;
        :* | 0:*) return 1 ;;
        *:) return 0 ;;
        *:unreadable)
            _gpp_why="it has commits, but its state file gives no known phase"
            command -v jq >/dev/null 2>&1 ||
                _gpp_why="it has commits, but jq is not on PATH, so its state file cannot be read"
            ;;
        *) _gpp_why="it has commits, but its state file says phase=$_gpp_phase" ;;
    esac
    return 2
}

# expected_mode <level> — the mode a golem at <level> SHOULD be in once past
# planning, delegated to autonomy-resolve.sh rather than hardcoded here.
#
# This matters: issue #659's invariant table proposed `acceptEdits` for L1-L3,
# but the resolver is `acceptEdits` only at L1 and `auto` for L2-L4, and
# golem-launch.sh launches every golem with `--permission-mode auto`. Hardcoding
# the issue's table would flag every HEALTHY L3 golem as a violation. The
# resolver is the single source of truth for per-level dispositions (#190), so
# we ask it. Empty on failure — the caller then reports drift without naming an
# expected mode rather than inventing one.
expected_mode() {
    _em_level="$1"
    [ -x "$resolver" ] || return 0
    _em_out="$("$resolver" level --chosen-level "$_em_level" 2>/dev/null || true)"
    command printf '%s\n' "$_em_out" |
        "$GREP" -E '^perm_mode=' 2>/dev/null | "$SED" -e 's/^perm_mode=//' || true
}

# ---------------------------------------------------------------------------
# Send verification (the #659 rider)
# ---------------------------------------------------------------------------

# verify_send <session> <expect-fn> <keys...> — send keystrokes to a golem pane
# and CONFIRM they took effect, rather than assuming delivery.
#
# A `tmux send-keys` to a golem with a permission modal open is silently
# swallowed: the keys go nowhere and never reach the transcript. That bit the
# reported session twice (an orchestrator correction and a pointer to a failing
# test both vanished, caught only by grepping the transcript afterward). tmux
# itself reports success — it delivered to the pane; the application discarded
# it — so the exit status of send-keys proves nothing.
#
# <expect-fn> is a predicate taking the freshly-scraped pane text and returning 0
# once the send has demonstrably landed. Returns 0 when confirmed, 1 when the
# pane never reached the expected state (swallowed, or the mode would not stick).
verify_send() {
    _vs_sess="$1"
    _vs_expect="$2"
    shift 2
    tmux send-keys -t "=$_vs_sess:" "$@" 2>/dev/null || return 1
    # Give the pane a moment to repaint before re-scraping; a same-instant
    # capture races the redraw and would read the PRE-send footer, reporting a
    # false "did not land" for a send that actually worked.
    "$SLEEP" 1
    _vs_pane="$(tmux capture-pane -p -t "=$_vs_sess:" 2>/dev/null || true)"
    [ -n "$_vs_pane" ] || return 1
    "$_vs_expect" "$_vs_pane"
}

# _expect_not_plan <pane-text> — the verify_send predicate for a mode
# correction: the golem has POSITIVELY landed in a working mode.
#
# Requires `auto` or `accept-edits` rather than merely "not plan". The weaker
# `!= plan` form also accepts `unknown` — the documented "cannot tell" state for
# a pane that has not repainted, a full-screen modal, or a transient overlay
# raised by the keystroke itself. Accepting it would report a correction as
# landed without ever confirming the mode, which is precisely the
# assume-the-keystroke-worked failure this whole check exists to close, and it
# contradicts pane_mode_class's own contract that `unknown` is never a licence
# to assume a golem is fine. An `unknown` read therefore consumes a retry
# instead of ending the loop.
#
# Both accepting modes are correct outcomes: accept-edits clears the #659
# condition just as auto does (edits stop being plan-blocked), so treating it as
# failure would burn the retry budget on an already-fixed golem.
_expect_not_plan() {
    case "$(pane_mode_class "$1")" in
        auto | accept-edits) return 0 ;;
    esac
    return 1
}

# ---------------------------------------------------------------------------
# Text-directive relay (#974)
# ---------------------------------------------------------------------------
# verify_text and its composer / queued-echo readers live in a sourced fragment
# (#1477). Sourced HERE, where they used to sit, so load order is unchanged —
# and at file scope, not lazily, because the tests and golem callers SOURCE this
# script and call verify_text directly. A failed load must be LOUD: a silent miss
# leaves verify_text undefined and the `verify-text` arm would die with a bare
# "command not found" instead of naming the missing file.
# shellcheck source=./golem-mode-check-verify-text.sh
. "$SCRIPT_DIR/golem-mode-check-verify-text.sh" || {
    command echo "golem-mode-check: cannot load $SCRIPT_DIR/golem-mode-check-verify-text.sh" >&2
    return 2 2>/dev/null || exit 2
}

# ---------------------------------------------------------------------------
# Check + correct
# ---------------------------------------------------------------------------

# report_correction <golem> <message> — emit the loud line AND a feed entry.
# The feed entry is what makes a RECURRING correction visible across sweeps: a
# golem that has to be corrected repeatedly means the root cause is still live,
# and the issue is explicit that a silent auto-fix would hide exactly that.
# Best-effort — a missing notify hook never fails the check.
report_correction() {
    _rc_golem="$1"
    _rc_msg="$2"
    command echo "$_rc_golem — $_rc_msg"
    if [ -x "$SCRIPT_DIR/golem-resolve.sh" ]; then
        "$SCRIPT_DIR/golem-resolve.sh" "$_rc_golem" "mode-check: $_rc_msg" >/dev/null 2>&1 || true
    fi
}

# report_finding <golem> <message> — print what a sweep SAW about a golem. Under
# --watch, a line the previous sweep also reported is not printed again: nothing
# corrects these, so one golem waiting for a human would fill the monitor (#1867).
# What a sweep DID (a correction, an escalation after failed keystrokes) does not
# come through here, because its recurrence is news.
_rf_prev=""
_rf_now=""
report_finding() {
    _rf_line="$1 — $2"
    _rf_now="$_rf_now$_rf_line"$'\n'
    if [ "$_co_watch" -eq 1 ]; then
        case $'\n'"$_rf_prev" in
            *$'\n'"$_rf_line"$'\n'*) return 0 ;;
        esac
    fi
    command echo "$_rf_line"
}

# carry_finding <golem> — keep the previous sweep's line for a golem whose mode this
# sweep could not read. A modal hides the footer, and that is not a recovery: without
# this, every prompt a drifted golem raises would make its standing line print again.
# Manual mode has no footer pane_mode_class knows, so it is carried too.
carry_finding() {
    while IFS= read -r _cf_line; do
        case "$_cf_line" in
            "$1 — "*) _rf_now="$_rf_now$_cf_line"$'\n' ;;
        esac
    done <<<"$_rf_prev"
}

# check_once <fix?> [watch?] — scan every live golem-* session once. Echoes one line
# per finding (with watch=1, only those the previous sweep did not report); returns
# 0 when every golem is healthy, 1 when drift was found and (in fix mode) could not
# be corrected, 2 when the sessions could not be listed.
#
# The return code is STICKY-WORST across the fleet, never last-write-wins. A
# single scalar reassigned per golem would let a later golem's clean fix
# overwrite an earlier golem's unresolved escalation, so a sweep that printed an
# ESCALATION line would still exit 0 — the watch loop and any caller keying off
# the exit status would read "all handled" while a golem sat waiting for an
# operator. `_co_unresolved` only ever latches to 1, so one unresolved golem
# anywhere in the sweep decides the result no matter what follows it.
check_once() {
    _co_fix="$1"
    _co_watch="${2:-0}"
    _co_unresolved=0
    # Only the previous sweep is remembered, so a golem that recovers, or a sweep
    # that could not look, makes a later finding print again.
    _rf_prev="$_rf_now"
    _rf_now=""
    # The ONE enumerator (golem-owner.sh): mine + unknown-owner by default, the
    # whole host under --all. A peer orchestrator's golem is not swept at all.
    if ! _co_sessions="$(owner_list_sessions "$all_owners")"; then
        # On stdout, where the findings go: a caller reading only that must not
        # take a failed look for an empty fleet (#1671).
        command echo "CANNOT LIST golem sessions (repo root unresolvable; was the start directory deleted?) — permission modes were NOT checked."
        return 2
    fi
    if [ -z "$_co_sessions" ]; then
        command echo "No live golem-* tmux sessions."
        return 0
    fi

    for _co_sess in $_co_sessions; do
        _co_n="${_co_sess#golem-}"
        # The listing yields golem IDs; the pane lives in the id's repo-scoped
        # tmux session (#1357), so every tmux target below uses _co_tsess. An
        # unresolvable session is reported, never guessed as the bare golem-N.
        if ! _co_tsess="$(golem_session_for "$_co_sess" 2>/dev/null)" || [ -z "$_co_tsess" ]; then
            report_finding "$_co_sess" "tmux session unresolvable (cannot classify mode)"
            continue
        fi
        _co_pane="$(tmux capture-pane -p -t "=$_co_tsess:" 2>/dev/null || true)"
        if [ -z "$_co_pane" ]; then
            report_finding "$_co_sess" "pane unreadable (cannot classify mode)"
            continue
        fi

        _co_mode="$(pane_mode_class "$_co_pane")"
        [ "$_co_mode" != "unknown" ] || carry_finding "$_co_sess"
        [ "$_co_mode" = "plan" ] || continue

        # In plan mode. LEGAL while planning — the phase gate decides.
        _co_past=0
        golem_past_planning "$_co_n" || _co_past=$?
        if [ "$_co_past" -eq 2 ]; then
            # Reported in both modes and never corrected: if the golem is still
            # planning, the keystroke would skip its plan gate (#1831).
            _co_unresolved=1
            report_finding "$_co_sess" \
                "UNCLEAR: in plan mode, and $_gpp_why — NOT corrected; check it with golem-attach.sh $_co_n"
            continue
        fi
        [ "$_co_past" -eq 0 ] || continue

        _co_exp="$(expected_mode "${GOLEM_LEVEL:-4}")"
        _co_detail="in plan mode past the planning phase"
        [ -n "$_co_exp" ] && _co_detail="$_co_detail (expected $_co_exp)"

        if [ "$_co_fix" -eq 0 ]; then
            # Report mode: drift itself is the unresolved condition.
            _co_unresolved=1
            report_finding "$_co_sess" "DRIFT: $_co_detail — rerun with --fix to correct"
            continue
        fi

        # NOT MINE, NOT FIXED (#1360). The listing includes unknown-owner golems
        # (and every peer's under --all) so drift on them is still SEEN, but a
        # correction is a write: it goes through owner_require like every other
        # keystroke. A refusal reports the drift and latches unresolved — the
        # golem is still drifting — rather than silently skipping it.
        _co_own_rc=0
        owner_require "$_co_sess" mode-fix 2>/dev/null || _co_own_rc=$?
        if [ "$_co_own_rc" -ne 0 ]; then
            _co_unresolved=1
            report_finding "$_co_sess" \
                "DRIFT: $_co_detail — NOT corrected: owner is $(owner_of "$_co_sess"), not you; only its owner fixes it (or: verify-send $_co_n --cross-owner \"<reason>\" BTab)"
            continue
        fi

        # Bounded auto-correct. Each attempt SENDS then RE-SCRAPES; we never
        # assume the keystroke did what we asked.
        _co_attempt=1
        _co_fixed=0
        while [ "$_co_attempt" -le "$GOLEM_MODE_FIX_ATTEMPTS" ]; do
            # BTab, NOT S-Tab. tmux's traditional key table names shift-tab
            # `BTab` (back-tab); `S-<name>` modifier syntax needs extended-keys
            # support and is silently downgraded otherwise. Measured on tmux
            # 3.5a with `cat -v` behind the pane: `send-keys S-Tab` delivers
            # `^I` — a PLAIN TAB, modifier dropped — while `send-keys BTab`
            # delivers `^[[Z`, the real CSI Z shift-tab. BOTH return rc=0, so the
            # send's exit status cannot distinguish them: S-Tab would have typed
            # a bare Tab into the golem's prompt, never cycling the mode, and the
            # loop would burn every attempt before escalating a golem it could
            # actually have fixed. This is the same "the keystroke did not do
            # what was assumed" trap the check exists to close — which is why the
            # verification below is what catches it rather than the send's rc.
            if verify_send "$_co_tsess" _expect_not_plan BTab; then
                report_correction "$_co_sess" \
                    "auto-corrected out of plan mode on attempt $_co_attempt ($_co_detail)"
                _co_fixed=1
                break
            fi
            _co_attempt=$((_co_attempt + 1))
        done

        if [ "$_co_fixed" -eq 0 ]; then
            # ESCALATE rather than loop. A mode that will not stick is a genuine
            # lock, and spinning keystrokes at it forever is the failure mode the
            # issue explicitly asks us to bound.
            command echo "$_co_sess — ESCALATION: still $_co_detail after $GOLEM_MODE_FIX_ATTEMPTS attempt(s);" \
                "the keystroke is not sticking — attach with golem-attach.sh $_co_n"
            # Latch: a later golem's successful fix must NOT clear this.
            _co_unresolved=1
        fi
    done

    return "$_co_unresolved"
}

# require_tmux — fail LOUD when tmux is absent. Reporting "no drift" because we
# could not look is indistinguishable from a working check.
require_tmux() {
    if ! command -v tmux >/dev/null 2>&1; then
        command echo "golem-mode-check: tmux not found on PATH — cannot read golem pane modes." >&2
        command echo "  This check needs tmux to classify each golem's permission mode; refusing" >&2
        command echo "  to report 'no drift' when it could not look. Install tmux or run this on the host." >&2
        return 2
    fi
    return 0
}

# resolve_golem_session <N|golem-N> — set _rgs_id to the golem id (`golem-N`)
# and _rgs_sess to its LIVE tmux session (golem_session_for, #1357: the session
# name is repo-scoped, so it is no longer the id itself);
# return 1 (after a loud message) when the id is not a safe session name. Shared
# by the verify-send and verify-text arms so the two cannot drift apart on what
# counts as a valid golem id.
#
# It assigns rather than echoes, and the caller exits: a `$(...)` wrapper would
# run the validation in a SUBSHELL, where an `exit 2` kills only that subshell
# and the parent sails on with an empty session name — a rejected id would then
# be sent to `tmux -t ""`. Assign-and-return keeps the refusal in the one process
# that can act on it.
#
# It is also the OWNERSHIP choke point (#1360): given an <action>, the resolved
# session must pass owner_require before the caller sends anything. Returns 4
# (OWNER_REFUSED_RC) on a refusal — distinct from the 1 of a bad id — so the
# caller exits 4 having sent nothing. [reason] is the --cross-owner override.
resolve_golem_session() {
    case "$1" in
        golem-*) _rgs_id="$1" ;;
        *) _rgs_id="golem-$1" ;;
    esac
    case "$_rgs_id" in
        *[!A-Za-z0-9_.-]*)
            command echo "golem-mode-check: invalid golem id '$1'" >&2
            return 1
            ;;
    esac
    # A numeric id maps to this repo's session; any other shape has no
    # repo-scoped form and is addressed by its id, as before. A numeric id whose
    # session cannot be resolved FAILS CLOSED: falling back to the bare,
    # host-global `golem-N` could address another repo's golem (#1357).
    case "${_rgs_id#golem-}" in
        '' | *[!0-9]*) _rgs_sess="$_rgs_id" ;;
        *)
            if ! _rgs_sess="$(golem_session_for "$_rgs_id")" || [ -z "$_rgs_sess" ]; then
                command echo "golem-mode-check: cannot resolve $_rgs_id's tmux session (repo root unresolvable?); sent nothing" >&2
                return 1
            fi
            ;;
    esac
    [ -n "${2:-}" ] || return 0
    _rgs_rc=0
    owner_require "$_rgs_id" "$2" "${3:-}" || _rgs_rc=$?
    case "$_rgs_rc" in
        0) return 0 ;;
        "$OWNER_REFUSED_RC") return "$OWNER_REFUSED_RC" ;;
        *) return 1 ;;
    esac
}

# _strip_cross_owner <max-pos> <args...> — pull `--cross-owner <reason>` out of a
# verify-* argument list into _xo_reason, leaving the rest in _xo_args. The flag
# is recognized only while at most <max-pos> positionals precede it, so a
# verify-send KEY that happens to read `--cross-owner` is never eaten. Returns 2
# (after a loud message) on a missing or empty reason: an override must say why.
_strip_cross_owner() {
    _xo_max="$1"
    shift
    _xo_reason=""
    _xo_args=()
    while [ "$#" -gt 0 ]; do
        if [ "$1" = "--cross-owner" ] && [ "${#_xo_args[@]}" -le "$_xo_max" ]; then
            if [ "$#" -lt 2 ] || [ -z "$2" ]; then
                command echo "golem-mode-check: --cross-owner needs a non-empty reason" >&2
                return 2
            fi
            _xo_reason="$2"
            shift 2
            continue
        fi
        _xo_args+=("$1")
        shift
    done
    return 0
}

# _exit_guarded <rc> — exit on a resolve_golem_session failure: 4 for an
# ownership refusal, 2 for anything else. Returns only on success.
_exit_guarded() {
    [ "$1" -eq 0 ] && return 0
    [ "$1" -eq "$OWNER_REFUSED_RC" ] && exit "$OWNER_REFUSED_RC"
    exit 2
}

usage() {
    command cat >&2 <<'EOF'
usage: golem-mode-check.sh [--once|--watch] [--fix] [--interval S] [--all]
       golem-mode-check.sh verify-send [--cross-owner <reason>] <N|golem-N> <keys...>
       golem-mode-check.sh verify-text [--cross-owner <reason>] <N|golem-N> <text>

  Detect golems left in plan mode past their planning phase (#659), and with
  --fix correct them (bounded by GOLEM_MODE_FIX_ATTEMPTS, verified by re-scrape).

  verify-send sends keystrokes to a golem and confirms the pane actually changed
  — a send to a golem with a modal open is silently swallowed.

  verify-text relays a free-text directive: payload and submit as SEPARATE sends
  (combined, the trailing Enter is read as a newline and the text sits unsent),
  confirmed by the composer emptying rather than by the pane merely changing
  (#974). A golem mid-turn QUEUES the directive instead; that is reported as
  "directive queued" and is also success (#1464). Use it for every brokered
  text directive.

  Ownership (#1360): the sweep covers your golems plus unknown-owner ones
  (--all: every golem); --fix corrects only golems you own. verify-send and
  verify-text refuse a golem you do not own with exit 4 unless given
  --cross-owner "<reason>", which is logged to both owners' feeds.
EOF
}

# --- drive ------------------------------------------------------------------
# Main-guard so the tests can SOURCE this file to unit-test the matchers and
# phase helpers in isolation without running the drive (mirrors
# golem-status.sh:1031 / golem-resolve.sh:120 / golem-gate-watch.sh:842).
if [ "${BASH_SOURCE[0]}" != "${0}" ]; then
    return 0
fi

watch=0
fix=0
all_owners=0
interval=""

# `verify-send` is a subcommand, not a flag — handle it before the flag loop.
if [ "${1:-}" = "verify-send" ]; then
    shift
    _strip_cross_owner 1 "$@" || exit 2
    set -- ${_xo_args[@]+"${_xo_args[@]}"}
    if [ "$#" -lt 2 ]; then
        command echo "golem-mode-check: verify-send needs <N|golem-N> and at least one key" >&2
        exit 2
    fi
    require_tmux || exit 2
    vs_arg="$1"
    shift
    # Guarded BEFORE the first capture or send: a refusal sends nothing.
    vs_own_rc=0
    resolve_golem_session "$vs_arg" verify-send "$_xo_reason" || vs_own_rc=$?
    _exit_guarded "$vs_own_rc"
    vs_sess="$_rgs_sess"
    # Confirm the pane simply CHANGED — the generic swallowed-send guard, with no
    # opinion about what the keys were meant to do.
    vs_before="$(tmux capture-pane -p -t "=$vs_sess:" 2>/dev/null || true)"
    _expect_changed() { [ "$1" != "$vs_before" ]; }
    if verify_send "$vs_sess" _expect_changed "$@"; then
        command echo "$vs_sess — send confirmed (pane changed)"
        exit 0
    fi
    command echo "$vs_sess — SEND NOT CONFIRMED: the pane did not change." >&2
    command echo "  A send to a golem with a permission modal open is silently swallowed —" >&2
    command echo "  the keys never reach the transcript. Attach and check: golem-attach.sh ${vs_sess#golem-}" >&2
    exit 1
fi

# `verify-text` — the free-text sibling (#974). Same subcommand shape, different
# delivery (payload and submit split) and a different predicate (the composer
# emptied, not merely that the pane changed).
if [ "${1:-}" = "verify-text" ]; then
    shift
    _strip_cross_owner 2 "$@" || exit 2
    set -- ${_xo_args[@]+"${_xo_args[@]}"}
    if [ "$#" -ne 2 ]; then
        command echo "golem-mode-check: verify-text needs <N|golem-N> and exactly one <text> argument" >&2
        command echo "  Quote the whole directive as ONE argument: verify-text 7 \"OPERATOR DIRECTIVE ...\"" >&2
        exit 2
    fi
    require_tmux || exit 2
    vt_text="$2"
    if [ -z "$vt_text" ]; then
        command echo "golem-mode-check: verify-text needs a non-empty directive" >&2
        exit 2
    fi
    # Guarded BEFORE the composer probe or any send: a refusal sends nothing.
    vt_own_rc=0
    resolve_golem_session "$1" verify-text "$_xo_reason" || vt_own_rc=$?
    _exit_guarded "$vt_own_rc"
    vt_sess="$_rgs_sess"
    vt_rc=0
    verify_text "$vt_sess" "$vt_text" || vt_rc=$?
    if [ "$vt_rc" -eq 0 ]; then
        command echo "$vt_sess — directive submitted (composer empty)"
        exit 0
    fi
    if [ "$vt_rc" -eq 5 ]; then
        command echo "$vt_sess — directive queued (golem mid-turn; delivered at next turn boundary)"
        exit 0
    fi
    if [ "$vt_rc" -eq 3 ]; then
        command echo "$vt_sess — NOT SENT: the composer already holds typed input." >&2
        command echo "  Typing appends, so relaying now would submit ONE merged directive the" >&2
        command echo "  operator never wrote. Nothing was sent. Attach and clear the prompt," >&2
        command echo "  then retry: golem-attach.sh ${vt_sess#golem-}" >&2
        exit 1
    fi
    command echo "$vt_sess — DIRECTIVE NOT SUBMITTED: the composer did not empty after" >&2
    command echo "  $GOLEM_MODE_FIX_ATTEMPTS submit attempt(s). The text is most likely sitting UNSENT in the" >&2
    command echo "  golem's prompt — it will idle until submitted. Do NOT re-send the payload" >&2
    command echo "  (that would double it). Attach and press Enter: golem-attach.sh ${vt_sess#golem-}" >&2
    exit 1
fi

while [ "$#" -gt 0 ]; do
    case "$1" in
        --once) watch=0 ;;
        --watch) watch=1 ;;
        --fix) fix=1 ;;
        --all) all_owners=1 ;;
        --interval)
            [ "$#" -ge 2 ] || {
                command echo "golem-mode-check: --interval needs a value (seconds)" >&2
                exit 2
            }
            interval="$2"
            shift
            ;;
        -h | --help | help)
            usage
            exit 0
            ;;
        *)
            command echo "golem-mode-check: unknown argument '$1' (want [--once|--watch] [--fix] [--interval S] [--all])" >&2
            exit 2
            ;;
    esac
    shift
done

# With no root the sweep lists nothing and reports "no sessions" at exit 0:
# "could not look" must not read as "nothing there" (#1554).
if [ -z "$root" ]; then
    command echo "golem-mode-check: not inside a git repository, or git is older than 2.31" >&2
    exit 2
fi
require_tmux || exit 2

[ -n "$interval" ] || interval="$GOLEM_MODE_CHECK_INTERVAL"
case "$interval" in
    '' | *[!0-9]* | 0)
        command echo "golem-mode-check: --interval must be a positive integer, got '$interval'" >&2
        exit 2
        ;;
esac

if [ "$watch" -eq 0 ]; then
    check_once "$fix"
    exit $?
fi

golem_enter_root
command echo "Mode-drift check every ${interval}s (fix=$fix). Ctrl-C to stop." >&2
while :; do
    check_once "$fix" 1 || true
    "$SLEEP" "$interval"
done
