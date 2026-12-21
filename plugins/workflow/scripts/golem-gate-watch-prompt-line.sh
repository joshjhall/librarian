# shellcheck shell=bash
# golem-gate-watch-prompt-line.sh — the PROMPT-LINE CLASSIFIER of
# golem-gate-watch.sh (pane_prompt_line_class and its SGR / queued-marker /
# spinner readers), extracted as a sourced fragment (issue #1502).
#
# Sourced, not executed — hence no shebang. (It keeps the exec bit anyway:
# tests/lint-skills-agents.sh requires one on every bundled .sh, #604.)
# golem-gate-watch.sh sources it IMMEDIATELY AFTER
# golem-gate-watch-classifiers.sh, so the two
# consts this cluster shares with the other classifiers (PROMPT_GLYPH,
# PROMPT_NBSP, both defined there) are assigned before anything here runs:
#
#     # shellcheck source=./golem-gate-watch-prompt-line.sh
#     . "$SCRIPT_DIR/golem-gate-watch-prompt-line.sh"
#
# WHY THIS CLUSTER. Reading the composer line is a self-contained unit, separate
# from the gate, fork, form and turn-end classifiers: it runs its own
# `capture-pane -p -e` (the attribute-bearing read none of its siblings take),
# and every function and const below is used only by it — or, for _strip_sgr,
# QUEUED_MARKER and PROMPT_GLYPH/NBSP, by golem-mode-check-verify-text.sh, which
# sources golem-gate-watch.sh and gets them through it. The classifiers file
# went over the shell warn budget when #1476 added _queued_adjacent; this split
# is the remedy (#1502). Do not source this file on its own: it reads
# PROMPT_GLYPH / PROMPT_NBSP, the parent's portable tool paths, and
# $pane_footer_lines.
#
# Function bodies moved byte-identical; split-verify.sh pinned the move.
# shellcheck disable=SC2154  # PROMPT_GLYPH/NBSP, tool paths + pane tunables are assigned by the parents

# ---------------------------------------------------------------------------
# Prompt-line classifier (issue #977)
# ---------------------------------------------------------------------------
# Tells an autocomplete SUGGESTION at the input line from real QUEUED INPUT.
#
# The failure it closes: golem panes intermittently show a plausible next-step
# instruction sitting at the prompt that nobody typed — five instances across two
# orchestration runs. Every pane reader here saw it as indistinguishable from
# text the operator had queued, and two of the five were outward or
# gate-bypassing actions (`merge it once CI is green`; `push it` on a golem that
# had explicitly stated it was withholding the push), so an operator reading the
# pane would believe someone queued them.
#
# The submit half of that worry is now MEASURED AWAY (#995): `Enter` does not
# submit a suggestion, and the plan-gate broker's `1 Enter` submits the digit and
# DISCARDS the suggestion (a printable character replaces the ghost text rather
# than appending). So this classifier earns its keep on the READING side — what a
# human or a fleet reader believes the pane shows — not as a guard against a
# stray keystroke. Evidence: docs/verification/phantom-suggestion-e2e-995.md.
#
# THE DISCRIMINATOR IS THE DIM ATTRIBUTE, AND IT IS MEASURED
# ----------------------------------------------------------
# Claude Code renders the suggestion in SGR 2 (dim); real typed input carries no
# such run. Captured 2026-09-09 from two live golems and a disposable control
# session (escapes shown as ESC):
#
#   suggestion   ESC[39m<glyph> ESC[2mopen the PR once it lands ESC[0m
#   real input   ESC[39m<glyph> rebase onto main and push
#   empty        ESC[39m<glyph>
#
# WHY THIS TAKES A SESSION NAME, NOT PANE TEXT
# --------------------------------------------
# Every sibling matcher above takes already-captured pane TEXT. This one cannot:
# the callers capture with `tmux capture-pane -p`, which STRIPS the SGR run — the
# discriminating bytes never reach them. That stripping is exactly why the
# distinction was invisible. So this function takes a session name and runs its
# own `capture-pane -p -e`.
#
# It deliberately does NOT switch the shared capture to `-e`. That would inject
# escape sequences into the footer text pane_is_turn_end / pane_is_api_error /
# pane_is_fork / pane_pending_own_work match against — silently loosening every
# matcher whose anchoring discipline (#246/#452) is load-bearing. The existing
# plain capture is untouched; this is a second, narrow read.
#
# UNKNOWN IS NOT EMPTY
# --------------------
# A pane that could not be read, or that has no prompt line, yields `unknown` —
# never `empty`. `empty` asserts "the prompt is clear", a positive claim; a
# detector that could not look learned nothing and must say so, or a headless
# golem would gain a false all-clear. Callers annotate only on `suggestion`, so
# every other class (including both no-information ones) leaves output
# byte-identical to before this existed.
#
# Footer-anchored to the same $pane_footer_lines window as its siblings, for the
# same #246 reason: this script and its tests necessarily discuss these very
# shapes, so a whole-scrollback match would self-trip on a golem reading them.
# The glyph and the escape are built from printf octal escapes rather than
# written literally (mirroring golem-mode-check.sh's MODE_GLYPH_*), so this file
# contains no matchable prompt line even inside a displayed footer window.
#
# The LAST prompt-glyph line in the window is the live one: SUBMITTED history
# entries keep their glyph in the scrollback (measured on the control session),
# so taking the first would classify an old command as the current buffer.
# _has_dim <text> — 0 when <text> carries the SGR DIM (2) attribute.
#
# Not a substring test for the standalone `ESC[2m`: dim is a PARAMETER, and a
# terminal is free to bundle it with others in one escape (`ESC[1;2m`,
# `ESC[0;2m`). Every byte captured from a live pane here uses the standalone
# form, so a substring match works today — but the failure if that ever changes
# is the silent one this whole function guards against: the annotation simply
# vanishes and a real suggestion reads as queued input.
#
# So parse the parameter list. The trap is that a naive search for a `2`
# matches `22` (dim OFF) and `38;5;246` (a colour) — both emitted constantly by
# this very TUI — so each parameter is compared WHOLE, between `;` delimiters.
_has_dim() {
    _hd_rest="$1"
    while :; do
        case "$_hd_rest" in
            *$'\033['*) ;;
            *) return 1 ;;
        esac
        _hd_rest="${_hd_rest#*$'\033['}"
        # Parameters of THIS escape, up to its `m`; skip a non-SGR sequence.
        case "$_hd_rest" in
            m* | [0-9\;]*m*) _hd_params="${_hd_rest%%m*}" ;;
            *) continue ;;
        esac
        # Whole-parameter scan: surround with `;` so `2` cannot match `22`.
        case ";${_hd_params};" in
            *';2;'*) return 0 ;;
        esac
    done
}

# _strip_sgr <text> — text with CSI ... m sequences removed, so a caller can ask
# "is there any VISIBLE text here?" without the attributes confusing the answer.
# Parameter expansion rather than sed: BSD sed reads \x1b as a literal and the
# repo bans GNU-only regex, so a sed spelling would silently no-op on macOS —
# which for this function would turn every empty prompt into `input`.
#
# An UNTERMINATED CSI (a capture clipped mid-escape) breaks the loop rather than
# stripping a `ESC[` prefix whose terminator never arrives. Measured, so the
# claim is not overstated: without the guard the visible text still survives
# (`real text` + a stray `2`), so this is about not leaking escape debris into
# the visible-text test — NOT about preventing a false `empty`, which the
# unguarded form does not cause either. The behavior that actually matters is
# pinned by test_strip_sgr_unterminated_csi.
_strip_sgr() {
    local v="$1" pre post
    while :; do
        case "$v" in
            *$'\033['*) ;;
            *) break ;;
        esac
        pre="${v%%$'\033['*}"
        post="${v#*$'\033['}"
        # Require a well-formed SGR sequence: parameter bytes ([0-9;]) followed
        # by the `m` terminator. A bare `*m*` test would match an `m` ANYWHERE
        # later in the line, so a non-SGR CSI (say ESC[K) plus an unrelated `m`
        # in the visible text ("merge") would strip the real text between them.
        # Measured: tmux `capture-pane -e` emitted only `m`-terminated sequences
        # across live panes here (72/72), so this is belt-and-braces rather than
        # an observed failure — but it costs one case arm and removes the
        # dependency on that staying true.
        case "$post" in
            m* | [0-9\;]*m*) ;;
            *) break ;;
        esac
        post="${post#*m}"
        v="$pre$post"
    done
    command printf '%s' "$v"
}

# The whitespace-stripped head of the `⎿  Queued · ctrl+x ctrl+s to send now`
# line Claude Code paints under a message queued mid-turn (#1464). Real bytes:
# ⎿ = e28ebf, · = c2b7.
QUEUED_MARKER="$(command printf '\342\216\277Queued\302\267')"

# _queued_adjacent <pane> — 0 when the LAST `⎿ Queued ·` line before the
# composer is separated from it only by the chrome Claude Code paints there
# (marker B, #1476). The composer is the pane's last prompt-glyph line — the same
# line pane_prompt_line_class reads, since the footer is the pane's tail.
#
# Layout captured live from golem panes (#1476), top to bottom:
#   ❯ OPERATOR DIRECTIVE …            the echo (may wrap: `… +2 lines`)
#     ⎿  Queued · ctrl+x ctrl+s …     <- marker B
#                                      blank
#   ✻ Working… (1m 30s · ↓ 7.9k tokens) the run spinner
#     ⎿  Tip: Use /btw to ask …        a tip line
#                                      blank
#   ──── <branch> ─                    rule
#   ❯ Press up to edit queued messages the composer
#
# So the allowed separators are exactly: blank, a rule (starts with `─`), the
# spinner and a `⎿ Tip:` line. The spinner is matched by SHAPE, not by "has
# parens": a frame glyph first, then the verb's ellipsis directly before the
# `(...)` run (`✻Working…(1m30s…)` once stripped). So a transcript bullet such as
# `* note (see above)` or `· item (x)` is NOT a spinner and breaks adjacency.
# Blank/rule alone would reject the real case and bring back #1464's false NOT
# SUBMITTED. Anything else — ordinary transcript output — breaks adjacency, so a
# delivered message's Queued line that lingered in the transcript, or transcript
# text quoting the marker, cannot fake `queued`.
#
# Scans the FULL pane rather than the footer: in the captured layout the Queued
# line is 9 lines above the bottom, outside the 8-line footer window. Adjacency,
# not the window, is what bounds the match.
_queued_adjacent() {
    local l s q=0 at_glyph=0 rule spin
    rule="$(command printf '\342\224\200')"
    while IFS= read -r l; do
        s="$(_strip_sgr "$l")"
        s="${s//$PROMPT_NBSP/ }"
        s="$(command printf '%s' "$s" | "$TR" -d '[:space:]')"
        case "$s" in
            "$QUEUED_MARKER"*) q=1 ;;
            "" | "$rule"* | "$_TIP_MARKER"*) ;;
            *"$PROMPT_GLYPH"*)
                at_glyph="$q"
                q=0
                ;;
            *)
                spin=0
                case "$s" in
                    "$_SPIN_STAR"*"$_SPIN_ELLIPSIS("*")"* | "$_SPIN_FOUR"*"$_SPIN_ELLIPSIS("*")"*) spin=1 ;;
                    "$_SPIN_SIX"*"$_SPIN_ELLIPSIS("*")"* | "$_SPIN_EIGHT"*"$_SPIN_ELLIPSIS("*")"*) spin=1 ;;
                    "$_SPIN_FLOWER"*"$_SPIN_ELLIPSIS("*")"* | "$_SPIN_DOT"*"$_SPIN_ELLIPSIS("*")"*) spin=1 ;;
                esac
                [ "$spin" = "1" ] || q=0
                ;;
        esac
    done <<<"$1"
    [ "$at_glyph" = "1" ]
}

# The whitespace-stripped `⎿ Tip:` head, the run-spinner's frame glyphs
# (✻ ✢ ✶ ✳ ✽ ·) and the `…` its verb ends in. Real bytes.
_TIP_MARKER="$(command printf '\342\216\277Tip:')"
_SPIN_STAR="$(command printf '\342\234\273')"
_SPIN_FOUR="$(command printf '\342\234\242')"
_SPIN_SIX="$(command printf '\342\234\266')"
_SPIN_EIGHT="$(command printf '\342\234\263')"
_SPIN_FLOWER="$(command printf '\342\234\275')"
_SPIN_DOT="$(command printf '\302\267')"
_SPIN_ELLIPSIS="$(command printf '\342\200\246')"

# pane_prompt_line_class <session> — echo suggestion | input | empty | queued |
# unknown. `queued` = the composer holds no typed text because a message was
# queued for the next turn boundary (see the markers below).
pane_prompt_line_class() {
    local sess="$1" pane footer l line rest visible
    command -v tmux >/dev/null 2>&1 || {
        command echo "unknown"
        return 0
    }
    pane="$(tmux capture-pane -p -e -t "=$sess:" 2>/dev/null || true)"
    if [ -z "$pane" ]; then
        command echo "unknown"
        return 0
    fi
    footer="$("$TAIL" -n "$pane_footer_lines" <<<"$pane")"
    line=""
    while IFS= read -r l; do
        case "$l" in
            *"$PROMPT_GLYPH"*) line="$l" ;;
        esac
    done <<<"$footer"
    if [ -z "$line" ]; then
        command echo "unknown"
        return 0
    fi
    # Everything after the FIRST prompt PREFIX (glyph + NBSP) is the buffer
    # region. Two choices here, both reached by measurement after getting them
    # wrong:
    #
    #   * The PAIR, not the bare glyph. The buffer text can itself CONTAIN the
    #     glyph (a suggestion that mentions it, or pasted text).
    #   * The FIRST occurrence, not the last. `##` (greedy) anchors on the LAST
    #     match, so text containing the PAIR re-created the same bug one level
    #     down — narrower trigger, identical failure. `#` takes the first, which
    #     is what the composer prompt actually IS: this line's own leading
    #     marker. The "last" instinct came from telling a SUBMITTED history line
    #     from the live one, but that is a choice between LINES, already settled
    #     above by taking the last glyph-bearing line; WITHIN that line, first is
    #     correct and cannot be shifted by content.
    #
    # Both guard one silent false negative: the dim run falls outside the slice,
    # a real suggestion reports as queued `input`, and the annotation simply
    # vanishes while the pane reads as ordinary typed text — the worst outcome
    # for this feature. Measured on the real composer shape
    # (ESC[...m <glyph> <NBSP> ...), which pads with U+00A0 on every live golem
    # checked; a selection MENU uses glyph + plain space, so the fallback keeps
    # that shape working (such a pane is classified as a modal gate first).
    case "$line" in
        *"$PROMPT_GLYPH$PROMPT_NBSP"*) rest="${line#*"$PROMPT_GLYPH$PROMPT_NBSP"}" ;;
        *) rest="${line#*"$PROMPT_GLYPH"}" ;;
    esac
    visible="$(_strip_sgr "$rest")"
    visible="${visible//$PROMPT_NBSP/ }"
    visible="$(command printf '%s' "$visible" | "$TR" -d '[:space:]')"
    # `queued` (#1464): a directive submitted while the golem is MID-TURN is not
    # left in the composer — Claude Code queues it for the next turn boundary.
    # Two independent markers, each pinned on its own by a fixture so a TUI
    # wording change fails a test instead of silently regressing:
    #   A. the composer placeholder `Press up to edit queued messages`. Checked
    #      BEFORE the dim test: the placeholder is ghost text, and reading it as
    #      `suggestion` would hide the queue.
    #   B. a `⎿  Queued · ...` line under the echoed message — but ONLY with an
    #      otherwise-empty composer. Typed input beside a stale Queued line
    #      (an EARLIER queued message) stays `input`, so a prior queue can never
    #      false-pass a directive still sitting unsent. ADJACENCY-anchored to
    #      the composer (#1476), not footer-anchored: see _queued_adjacent.
    if [ "$visible" = "Pressuptoeditqueuedmessages" ]; then
        command echo "queued"
        return 0
    fi
    if [ -z "$visible" ]; then
        if _queued_adjacent "$pane"; then
            command echo "queued"
        else
            command echo "empty"
        fi
        return 0
    fi
    if _has_dim "$rest"; then
        command echo "suggestion"
        return 0
    fi
    command echo "input"
}
