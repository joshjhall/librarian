#!/usr/bin/env bash
# golem-mode-check-verify-text.sh — the FREE-TEXT DIRECTIVE RELAY of
# golem-mode-check.sh (verify_text and its composer/queued-echo readers),
# extracted as a sourced fragment (issue #1477).
#
# Sourced, not executed. golem-mode-check.sh sources it IN PLACE — after the
# verify_send helpers, before check_once, exactly where these lines used to sit:
#
#     # shellcheck source=./golem-mode-check-verify-text.sh
#     . "$SCRIPT_DIR/golem-mode-check-verify-text.sh"
#
# WHY THIS CLUSTER. Relaying and confirming an operator's free-text directive
# shares nothing with the mode-drift sweep (check_once, --watch, --fix) beyond
# the send primitives. The `verify-text` subcommand's dispatch arm stays in
# golem-mode-check.sh. Do not source this file on its own: it reads the parent's
# $SCRIPT_DIR, portable tool paths ($SLEEP, $TR) and GOLEM_MODE_FIX_ATTEMPTS
# (config.sh). Callers that need verify_text source golem-mode-check.sh, which
# is main-guarded and pulls this in.
#
# Function bodies moved byte-identical; split-verify.sh pinned the move.
# shellcheck disable=SC2154  # SLEEP/TR/GOLEM_MODE_FIX_ATTEMPTS are assigned by golem-mode-check.sh

# ---------------------------------------------------------------------------
# Text-directive relay (#974)
# ---------------------------------------------------------------------------

# A brokered FREE-TEXT directive is a different failure from the swallowed send
# above, and verify_send cannot cover it.
#
# MEASURED CAUSE (tmux 3.5a, raw-mode reader behind the pane, logging read()):
# `tmux send-keys -t =$sess: "<text>" Enter` delivers the payload and the CR in
# ONE read() — 200 bytes ending \r. The composer's paste heuristic treats a CR
# arriving inside a single input chunk as a newline WITHIN the message rather
# than a submit, so the text sits in the composer and the golem idles until a
# second Enter arrives. Splitting the call delivers the CR as its own 1-byte
# read, which submits. Reproduced at 200 chars, so it is NOT length-dependent
# (tmux does split its own writes above 4095 bytes, but that boundary is
# unrelated), and no bracketed-paste wrapper is ever emitted.
#
# WHY verify_send's PREDICATE IS BLIND TO IT. `_expect_changed` asks only
# whether the pane text differs from before. Typed-but-unsubmitted text SATISFIES
# that — the characters visibly appear in the composer — so verify-send reports
# "send confirmed" for precisely this bug. Asserting the composer went EMPTY is
# the only read that distinguishes "submitted" from "typed"; that is the AC's
# "not merely that the pane changed".
#
# _composer_class <session> — echo empty | input | suggestion | queued | unknown for the
# golem's live composer line.
#
# The classifier is BORROWED, not re-derived: golem-gate-watch.sh's
# pane_prompt_line_class already parses this exact line, and its parse is subtle
# (anchors on the prompt glyph + NBSP PAIR, takes the FIRST occurrence, strips
# SGR — each choice reached by measurement after getting it wrong). A second
# hand-copy of that is the duplication #663 exists to kill.
#
# Sourced LAZILY rather than at file scope, and the real invariant is NARROWER
# than "function scope protects the caller" — that is false, and measured false:
# gate-watch assigns ~20 top-level globals of its own (`interval`, `ttl`,
# `pane_error_lines`, `SLEEP`, `GREP`, `SCRIPT_DIR`, ...), and sourcing from
# inside a function CLOBBERS them in the caller too unless the caller declared
# them `local`. Nothing here does, and the dispatch arms below are top-level
# code, where `local` is not even available. Setting `interval=SENTINEL` before
# the call and reading it after returns gate-watch's `5`, not the sentinel.
#
# What actually makes this safe is control flow, so state it as such:
#   the `verify-text` and `verify-send` arms `exit` immediately after their one
#   use, BEFORE the flag-parsing loop or the watch loop ever read `$interval`.
#
# So: do NOT call _composer_class from a path that afterwards reads `$interval`
# or any other gate-watch top-level name. Doing so would silently pick up
# gate-watch's 5s watch cadence in place of the operator's `--interval` — no
# error, just the wrong number. Lazy sourcing still buys something real (a
# `--once`/`--watch` run never loads gate-watch at all); it is simply not what
# bounds the clobber.
#
# gate-watch is main-guarded, has no side effects at load, and costs ~25ms.
_composer_class() {
    _mc_load_gate_watch || {
        command echo "unknown"
        return 0
    }
    pane_prompt_line_class "$1"
}

# _mc_load_gate_watch — source golem-gate-watch.sh once per shell; 1 when it is
# unreadable. Every caller runs in a SUBSHELL (`$(...)` or a `( ... )` body), so
# the load — and gate-watch's clobbering globals — never reach the caller.
_mc_load_gate_watch() {
    [ "${_MC_GATE_WATCH_LOADED:-0}" = "1" ] && return 0
    [ -r "$SCRIPT_DIR/golem-gate-watch.sh" ] || return 1
    # shellcheck source=./golem-gate-watch.sh
    . "$SCRIPT_DIR/golem-gate-watch.sh" || return 1
    _MC_GATE_WATCH_LOADED=1
}

# verify_text <session> <text> — relay a free-text directive and CONFIRM it was
# submitted. Returns 0 once the composer is empty, 5 when the golem QUEUED it
# mid-turn (#1464), 3 when it refused an occupied composer, 1 when it never
# emptied.
#
# The payload goes out with `-l --`: `-l` sends it LITERALLY, so a word like
# "Enter" inside the prose is not resolved as a key name, and `--` ends option
# parsing, so a directive beginning with a dash is not eaten as a tmux flag.
# verify_send passes "$@" through with neither, which is right for `1 Enter` and
# `BTab` and wrong for arbitrary operator text.
#
# TRUST BOUNDARY: the payload must be OPERATOR-AUTHORED text. `-l` stops tmux
# from resolving it as key names, but it does not strip terminal escape
# sequences, and the text is painted into a pane a human later reads over
# golem-attach.sh. Do not pipe untrusted content (an issue or comment body, a
# web fetch) straight into this — filter it first, or relay a summary you wrote.
#
# The submit is retried up to GOLEM_MODE_FIX_ATTEMPTS times — the same bound the
# auto-correct uses — because the observed failure is precisely that the FIRST
# Enter does not take. Bounded-then-escalate, never spin: a submit that will not
# land is a genuine stall and looping keystrokes at it forever is the failure
# mode this script exists to avoid.
verify_text() {
    _vt_sess="$1"
    _vt_text="$2"
    _vt_attempt=0

    # REFUSE to type into an occupied composer. Typing appends, so relaying onto
    # leftover text would submit ONE merged directive — a decision the operator
    # never wrote, delivered confidently. That is strictly worse than the bug
    # being fixed (there the text at least sat visible and unsent), so this is a
    # refusal rather than a clear-and-continue: whatever is already queued is
    # someone's input, and this helper must not silently discard it.
    #
    # `suggestion` does NOT block (#1223). A dim next-prompt suggestion is ghost
    # text, not queued input: a printable character REPLACES it rather than
    # appending, and `Enter` does not submit it — both measured in #995
    # (docs/verification/phantom-suggestion-e2e-995.md). So the merged-directive
    # hazard above cannot arise from it. Refusing on it stranded exactly the
    # golems golem-handoff-relaunch.sh exists to relaunch: one that ends its turn
    # on a handoff gets a suggestion painted into its composer, and no keystroke
    # clears it (Esc re-renders it), so the refusal never lifted.
    #
    # `unknown` does NOT block here — the composer is unreadable on a pane that
    # has not repainted, and refusing on it would make the relay unusable exactly
    # when a golem is busy. The submit-side check below is what actually
    # confirms delivery, and it treats `unknown` as a failure.
    #
    # Returns 3, not 1, so the caller can say "nothing was sent" — the generic
    # failure message tells the operator not to re-send the payload, which is
    # exactly the wrong advice when the payload never went out.
    #
    # `queued` does not block either — the composer holds no typed text, so
    # typing cannot merge. But it is REMEMBERED: see the submit loop.
    _vt_pre="$(_composer_class "$_vt_sess")"
    # The newest queued echo BEFORE the send, so a post-submit `queued` can be
    # required to show a NEW block (see _queued_echo_matches). Its READABILITY
    # is kept too (#1476): an unreadable pre-send pane yields an empty echo, and
    # an empty baseline would make ANY readable stale echo afterwards look
    # "changed" — lowering the bar to a bare text match. No post-send read can
    # recover the pre-send baseline, so an unreadable one refuses the queued
    # pass outright (fail-closed: a false NOT SUBMITTED, never a false delivery).
    _vt_pre_echo_ok=1
    _vt_pre_echo="$(_queued_last_echo "$_vt_sess" 2>/dev/null)" || _vt_pre_echo_ok=0
    case "$_vt_pre" in
        input) return 3 ;;
    esac

    # Payload first, on its own — never combined with the submit.
    tmux send-keys -t "=$_vt_sess:" -l -- "$_vt_text" 2>/dev/null || return 1
    "$SLEEP" 1

    while [ "$_vt_attempt" -lt "$GOLEM_MODE_FIX_ATTEMPTS" ]; do
        _vt_attempt=$((_vt_attempt + 1))
        tmux send-keys -t "=$_vt_sess:" Enter 2>/dev/null || return 1
        # Let the pane repaint before re-scraping; a same-instant capture races
        # the redraw and would read the PRE-submit composer, reporting a false
        # "not submitted" for a send that actually worked.
        "$SLEEP" 1
        # `unknown` deliberately consumes a retry rather than passing. It is the
        # documented cannot-tell state (pane not repainted, a modal overlay), and
        # reading it as success would confirm a directive that was never
        # submitted — the assume-the-keystroke-worked failure this whole file
        # exists to close. Same rule as _expect_not_plan above.
        #
        # `queued` (#1464) returns 5 — delivered, at the next turn boundary — and
        # stops the Enter presses: the composer has nothing left to submit. But
        # the indicator persists while ANY message is queued, so unless the
        # pre-send composer was POSITIVELY free of a queue (`empty` or
        # `suggestion` with no queued block on screen — see below),
        # a swallowed payload (a modal ate it) over an earlier queued message
        # would read exactly like success. A pre-send `queued` is that case, and
        # so is `unknown`: an unrepainted pane may hide a queue it could not read.
        # Then only accept `queued` when a NEW queued echo is THIS directive;
        # otherwise fall through to the retry and, at the bound, NOT SUBMITTED.
        #
        # Neither pre-send `empty` nor `suggestion` proves the queue was clear by
        # itself (#1476), so each skips the match only with a READABLE, EMPTY
        # pre-send echo (no queued block anywhere in the pane):
        #   * `suggestion` — marker B reads the composer only when it is
        #     otherwise empty, so a dim suggestion beside a stale Queued line
        #     classifies `suggestion`, not `queued`.
        #   * `empty` — marker B is ADJACENCY-anchored, so a real queued block
        #     separated from the composer by chrome it does not list (a todo
        #     line, a spinner variant) classifies `empty`.
        # Otherwise (a queued block on screen, or an unreadable read) they are
        # matched like `queued`/`unknown`.
        case "$(_composer_class "$_vt_sess")" in
            empty) return 0 ;;
            queued)
                case "$_vt_pre" in
                    empty | suggestion)
                        [ "$_vt_pre_echo_ok" = "1" ] && [ -z "$_vt_pre_echo" ] && return 5
                        ;;
                esac
                [ "$_vt_pre_echo_ok" = "1" ] &&
                    _queued_echo_matches "$_vt_sess" "$_vt_text" "$_vt_pre_echo" && return 5
                ;;
        esac
    done
    return 1
}

# _queued_last_echo <session> — print the whitespace-stripped echo of the LAST
# queued block in the pane (the newest queued message), or nothing if none.
#
# Whitespace-normalised by DELETION, so the TUI's wrapping, its indent and the
# NBSP pad cannot cause a miss; the echo is read from its glyph-bearing first
# line down to the `⎿ Queued` line, so a wrapped directive is compared whole.
# Reads the FULL pane, not the footer: a long queued echo can push its first
# line above the footer window.
#
# A `( ... )` body, not `{ ... }`: it sources gate-watch for _strip_sgr and the
# markers, and that load must stay out of verify_text's shell (see above).
# Unreadable gate-watch or a FAILED capture -> prints nothing, status 1 (#1476):
# "no queued block" and "could not look" must stay distinguishable, because
# verify_text treats an empty pre-send echo as a baseline. A readable pane with
# no queued block prints nothing, status 0.
#
# An ORPHAN Queued line — one with no prompt-glyph line above it, because its
# echo scrolled off the top of the visible screen (`capture-pane -p` reads the
# screen only) — is a queue whose echo cannot be read. When no whole block
# exists either, that is NOT "no queued block": prints nothing, status 2, so a
# caller fails closed instead of taking it as a clear baseline.
_queued_last_echo() (
    _mc_load_gate_watch || return 1
    local pane l s collecting=0 cand="" last="" orphan=0
    pane="$(tmux capture-pane -p -e -t "=$1:" 2>/dev/null)" || return 1
    # One pass: every glyph line restarts the candidate echo; the Queued line
    # freezes it. The last Queued block in the pane wins.
    while IFS= read -r l; do
        s="$(_strip_sgr "$l")"
        s="${s//$PROMPT_NBSP/ }"
        s="$(command printf '%s' "$s" | "$TR" -d '[:space:]')"
        case "$s" in
            "$QUEUED_MARKER"*)
                if [ "$collecting" = "1" ]; then last="$cand"; else orphan=1; fi
                collecting=0
                ;;
            "$PROMPT_GLYPH"*)
                cand="${s#"$PROMPT_GLYPH"}"
                collecting=1
                ;;
            *) [ "$collecting" = "1" ] && cand="$cand$s" ;;
        esac
    done <<<"$pane"
    [ "$orphan" = "1" ] && [ -z "$last" ] && return 2
    command printf '%s' "$last"
)

# _queued_echo_matches <session> <text> <pre-send-echo> — 0 when the newest
# queued block is THIS directive. Two conditions, each closing a false pass:
#
#   1. The newest echo CHANGED since before the send. A swallowed payload over
#      a queue leaves the newest block as it was — and brokered directives share
#      long templates (`OPERATOR DIRECTIVE (plan approved with N notes): ...`),
#      so a prefix alone cannot tell two of them apart.
#   2. It matches the directive SYMMETRICALLY: a directive of <=40 stripped
#      chars must EQUAL the echo (so `yes` never matches a queued
#      `yes, but hold the merge`); a longer one must agree on its first 40.
#
# Fail-closed: an unreadable pane or gate-watch, or a queue whose only Queued
# line is an orphan, yields no echo, which matches nothing. A golem that drains its queue and re-queues the identical text in
# between reads as unchanged — a false NOT SUBMITTED, never a false delivery.
_queued_echo_matches() {
    local want last
    want="${2//[[:space:]]/}"
    [ -n "$want" ] || return 1
    last="$(_queued_last_echo "$1")" || return 1
    [ -n "$last" ] || return 1
    [ "$last" != "$3" ] || return 1
    if [ "${#want}" -le 40 ]; then
        [ "$last" = "$want" ]
    else
        [ "${last:0:40}" = "${want:0:40}" ]
    fi
}
