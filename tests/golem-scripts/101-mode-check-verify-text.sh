# shellcheck shell=bash
# golem-mode-check.sh verify-text — golem helper-script tests (issues #974,
# #1223, #1464; split out of 100-mode-check.sh by #1477).
#
# Covers the free-text directive relay that golem-mode-check.sh dispatches as
# `verify-text` and whose body lives in golem-mode-check-verify-text.sh: the
# split payload/submit, the bounded Enter retry, the occupied-composer refusal,
# the queued-mid-turn delivery and its echo match, and the argument contract.
#
# Sourced by tests/validate-golem-scripts.sh AFTER 100-mode-check.sh, whose
# shared fixtures (_pane_footer, _footer_auto, run_mode_check, ...) these cases
# use. This fragment only DEFINES test functions; the entry point dispatches them.

# Missing fragment (#1477): verify_text lives in a sourced sibling, and a failed
# load must be LOUD — executed AND sourced — never a bare "command not found"
# from a dispatch arm that went ahead without its body.
test_mode_missing_verify_text_fragment_fails_loud() {
    local tmp out rc=0
    tmp="$(command mktemp -d "$WORKDIR/scripts-copy.XXXXXX")" || return 1
    command cp -R "$REPO_ROOT/plugins/workflow/scripts" "$tmp/scripts"
    assert_file_exists "$tmp/scripts/golem-mode-check-verify-text.sh" \
        "Vacuity guard: the fragment exists in the copy before removal"
    command rm -f "$tmp/scripts/golem-mode-check-verify-text.sh"

    out="$(bash "$tmp/scripts/golem-mode-check.sh" verify-text 7 "directive" 2>&1)" && rc=0 || rc=$?
    assert_equals "2" "$rc" "Executed without the fragment: exits 2"
    assert_contains "$out" "cannot load" "Executed without the fragment: names the missing file"

    rc=0
    bash -c '. "$1" 2>/dev/null' _ "$tmp/scripts/golem-mode-check.sh" && rc=0 || rc=$?
    assert_equals "2" "$rc" "Sourced without the fragment: the source itself fails"

    rc=0
    bash -c '. "$1" && declare -F verify_text >/dev/null' _ "$REPO_ROOT/plugins/workflow/scripts/golem-mode-check.sh" && rc=0 || rc=$?
    assert_equals "0" "$rc" "Control: sourcing the intact script defines verify_text"
    command rm -rf "$tmp"
}

# --- verify-text: the free-text directive relay (#974) ----------------------

# _pane_composer <text> — a pane whose COMPOSER line carries <text> (empty for a
# submitted/idle prompt), plus the auto-mode footer.
#
# THE GLYPH AND THE NBSP ARE REAL BYTES, and both are load-bearing — same rule as
# the mode footers above, one level deeper. The borrowed classifier
# (pane_prompt_line_class) anchors on the prompt glyph + NBSP *pair*, so a
# fixture writing either as an escape sequence, or padding with a plain space,
# would classify `unknown` and the test would pass with OR without the fix.
# ❯ = e29daf, NBSP = c2a0.
_pane_composer() {
    command printf 'work output\n\n\342\235\257\302\240%s\n  %s\n' "$1" "$(_footer_auto)"
}

# plant_text_tmux <sandbox> <pane-file> <submits-needed> — a tmux stub that
# models the MEASURED #974 behavior rather than an idealized one.
#
#   * a `-l` (literal) send writes the payload into the composer line
#   * a bare `Enter` counts as a submit attempt, and clears the composer only
#     once <submits-needed> of them have arrived
#
# <submits-needed>=2 is the reported bug: the first Enter does not take. =1 is a
# healthy golem. A large value models a genuinely stuck composer. Every send is
# appended to send-keys.log as "$*", so a test can assert the payload and the
# submit went out as SEPARATE invocations — the property that actually fixes
# this, and the one a single combined call would silently lose.
#
# Optional <mode> (#1464) models a golem that is MID-TURN, where Claude Code
# queues the message rather than leaving the composer empty:
#   normal       (default) the submit empties the composer
#   queued       the submit paints the echoed directive + `⎿ Queued ·` line + the
#                `Press up to edit queued messages` placeholder (marker A)
#   queued-line  the same echo + Queued line, with a bare composer (marker B)
#   swallow      the payload AND every Enter are swallowed (a modal ate them):
#                the pane never changes from what the test planted
#   unknown-stale  the pre-send pane is unreadable; the payload is swallowed and
#                the repaint shows an EARLIER message queued (foreign echo)
#   paint        the submit paints "\$sb/after.txt" (a test-built queued pane)
#   stale        the typed payload sits beside a STALE Queued line from an
#                earlier message, and the composer never empties
#
# It also plants a `sleep` that returns at once (#1862): the script waits 1s around
# every Enter, and the stub pane repaints instantly, so waiting proves nothing here.
# Both stubs append to "\$sb/events.log" (`capture`, `payload`, `enter`,
# `sleep <args>`), which is how test_mode_verify_text_waits_around_each_enter pins
# the waits the cases no longer sit through.
plant_text_tmux() {
    local sb="$1" panefile="$2" needed="$3" mode="${4:-normal}"
    command mkdir -p "$sb/bin"
    command printf '0\n' >"$sb/submits"
    command cat >"$sb/bin/tmux" <<EOF
#!/usr/bin/env bash
# Test stub: a composer that needs <needed> Enters before it submits.
case "\$1" in
    ls) printf '%s: 1 windows\n' '$(sb_session "$sb" 7)' ;;
    capture-pane)
        echo capture >>"$sb/events.log"
        # Numbered reads (#1476): "\$sb/capfail-at" fails read N (a transient
        # capture error); "\$sb/rm-at" (N, then a path) deletes the path DURING
        # read N, after that read's own caller has already loaded it.
        c=\$(( \$(command cat "$sb/captures" 2>/dev/null || echo 0) + 1 ))
        printf '%s\n' "\$c" >"$sb/captures"
        if [ -f "$sb/capfail-at" ] && [ "\$c" = "\$(command cat "$sb/capfail-at")" ]; then
            : >"$sb/capfail-fired"
            exit 1
        fi
        if [ -f "$sb/rm-at" ] && [ "\$c" = "\$(command sed -n 1p "$sb/rm-at")" ]; then
            command rm -f "\$(command sed -n 2p "$sb/rm-at")"
        fi
        command cat "$panefile"
        ;;
    send-keys)
        printf '%s\n' "\$*" >>"$sb/send-keys.log"
        case "\$*" in
            *-l*)
                echo payload >>"$sb/events.log"
                case "$mode" in
                    swallow) ;;
                    unknown-stale)
                        # Pre-send pane was unreadable; the payload is swallowed
                        # and the repaint reveals an EARLIER queued message.
                        printf '\342\235\257 an earlier directive\n  \342\216\277  Queued \302\267 ctrl+x ctrl+s to send now\n\n\342\235\257\302\240Press up to edit queued messages\n  \342\217\265\342\217\265 auto mode on (shift+tab to cycle)\n' >"$panefile"
                        ;;
                    stale)
                        printf '\342\235\257 an earlier directive\n  \342\216\277  Queued \302\267 ctrl+x ctrl+s to send now\n\342\235\257\302\240typed directive\n  \342\217\265\342\217\265 auto mode on (shift+tab to cycle)\n' >"$panefile"
                        ;;
                    *)
                        # The payload is typed into the composer — visible, unsubmitted.
                        printf 'work output\n\n\342\235\257\302\240typed directive\n  \342\217\265\342\217\265 auto mode on (shift+tab to cycle)\n' >"$panefile"
                        ;;
                esac
                ;;
            *Enter*)
                echo enter >>"$sb/events.log"
                n=\$(( \$(command cat "$sb/submits") + 1 ))
                printf '%s\n' "\$n" >"$sb/submits"
                if [ "\$n" -ge "$needed" ]; then
                    case "$mode" in
                        swallow | stale | unknown-stale) ;;
                        paint) command cat "$sb/after.txt" >"$panefile" ;;
                        queued)
                            printf '\342\235\257 OPERATOR DIRECTIVE: ship it\n  \342\216\277  Queued \302\267 ctrl+x ctrl+s to send now\n\n\342\235\257\302\240Press up to edit queued messages\n  \342\217\265\342\217\265 auto mode on (shift+tab to cycle)\n' >"$panefile"
                            ;;
                        queued-line)
                            printf '\342\235\257 OPERATOR DIRECTIVE: ship it\n  \342\216\277  Queued \302\267 ctrl+x ctrl+s to send now\n\n\342\235\257\302\240\n  \342\217\265\342\217\265 auto mode on (shift+tab to cycle)\n' >"$panefile"
                            ;;
                        *)
                            printf 'work output\n\n\342\235\257\302\240\n  \342\217\265\342\217\265 auto mode on (shift+tab to cycle)\n' >"$panefile"
                            ;;
                    esac
                fi
                ;;
        esac
        ;;
esac
exit 0
EOF
    command cat >"$sb/bin/sleep" <<EOF
#!/usr/bin/env bash
echo "sleep \$*" >>"$sb/events.log"
EOF
    command chmod +x "$sb/bin/tmux" "$sb/bin/sleep"
}

# THE REPORTED BUG (#974): the first Enter does not submit. The relay must notice
# and send another, rather than returning "delivered" on a directive still
# sitting in the composer.
test_mode_verify_text_retries_second_enter() {
    local sb
    new_sandbox sb
    _pane_composer "" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 2
    run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 0 "$RUN_RC" "a directive needing a second Enter still succeeds"
    assert_contains "$RUN_OUT" "composer empty" "success is reported as the composer emptying"
    assert_equals 2 "$(command grep -c 'Enter' "$sb/send-keys.log")" \
        "the relay sent a SECOND Enter after the first did not submit"
}

# THE FIX ITSELF: payload and submit must go out as SEPARATE send-keys calls.
# Combined, the trailing CR arrives in the same read() as the payload and the
# composer treats it as a newline within the message — which is the whole bug. A
# test asserting only the exit code would pass on the combined form too, so this
# is the case that makes send-and-hope impossible to reintroduce.
test_mode_verify_text_splits_payload_from_submit() {
    local sb
    new_sandbox sb
    _pane_composer "" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1
    run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 0 "$RUN_RC" "a directive that submits first time succeeds"
    local payload_line
    payload_line="$(command grep -- '-l' "$sb/send-keys.log")"
    assert_contains "$payload_line" "OPERATOR DIRECTIVE" "the payload went out literally (-l)"
    assert_not_contains "$payload_line" "Enter" \
        "the payload send carries NO Enter — combined, the CR is read as a newline, not a submit"
}

# THE WAITS (#1862). The stub `sleep` keeps the other cases fast, so this one pins
# what production does: 1s after the payload, so the Enter is its own read, and 1s
# after EVERY Enter, so the re-scrape does not race the repaint. Order matters as
# much as length: a wait moved after the capture would protect nothing.
test_mode_verify_text_waits_around_each_enter() {
    local sb
    new_sandbox sb
    _pane_composer "" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 2
    run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 0 "$RUN_RC" "the directive is submitted on the second Enter"
    assert_equals "payload|sleep 1|enter|sleep 1|capture|enter|sleep 1|capture|" \
        "$(command sed -n '/^payload$/,$p' "$sb/events.log" | command tr '\n' '|')" \
        "1s after the payload, and 1s between every Enter and the read that checks it"
}

# A composer that never empties must FAIL LOUD after the bound, not spin and not
# report delivery. The operator guidance matters as much as the exit code: the
# text is sitting unsent, so re-sending the payload would double it.
test_mode_verify_text_unsubmitted_fails_loud() {
    local sb
    new_sandbox sb
    _pane_composer "" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 99
    run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 1 "$RUN_RC" "a directive that never submits exits non-zero"
    assert_contains "$RUN_OUT" "NOT SUBMITTED" "the stall is reported, not assumed delivered"
    assert_not_contains "$RUN_OUT" "composer empty" "it must NOT claim the composer emptied"
}

# --- verify-text: a directive QUEUED mid-turn (#1464) ------------------------

# _pane_queued <earlier-text> — a pane where <earlier-text> is ALREADY queued:
# its echo, the `⎿ Queued ·` line, and the placeholder composer. Real bytes:
# ⎿ = e28ebf, · = c2b7.
_pane_queued() {
    command printf '\342\235\257 %s\n  \342\216\277  Queued \302\267 ctrl+x ctrl+s to send now\n\n\342\235\257\302\240Press up to edit queued messages\n  %s\n' "$1" "$(_footer_auto)"
}

# THE REPORTED BUG: a golem mid-turn queues the directive. That is delivery, so
# exit 0 with distinct wording, and NO further Enter once the queue is seen.
# Run once per marker so each is pinned end-to-end on its own.
test_mode_verify_text_queued_mid_turn() {
    local sb mode
    for mode in queued queued-line; do
        new_sandbox sb
        _pane_composer "" >"$sb/pane.txt"
        plant_text_tmux "$sb" "$sb/pane.txt" 1 "$mode"
        run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
        assert_exit 0 "$RUN_RC" "[$mode] a directive queued mid-turn is delivered"
        assert_contains "$RUN_OUT" "directive queued" "[$mode] reported as queued"
        assert_not_contains "$RUN_OUT" "composer empty" "[$mode] NOT reported as submitted"
        assert_not_contains "$RUN_OUT" "NOT SUBMITTED" "[$mode] no false stall"
        assert_equals 1 "$(command grep -c 'Enter' "$sb/send-keys.log")" \
            "[$mode] no further Enter is sent once queued is seen"
    done
}

# A STALE queue: an earlier message is still queued, so the placeholder and the
# Queued line are on screen BEFORE this send. If the payload is swallowed (a
# modal ate it), the pane still reads queued — and must NOT pass as delivery.
test_mode_verify_text_stale_queue_swallowed_fails() {
    local sb
    new_sandbox sb
    _pane_queued "an earlier directive" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 swallow
    run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 1 "$RUN_RC" "a swallowed payload over a stale queue exits 1"
    assert_contains "$RUN_OUT" "NOT SUBMITTED" "reported as not submitted"
    assert_not_contains "$RUN_OUT" "directive queued" "the stale queue is NOT read as this directive"
}

# ...and the control: over the same stale queue, a directive whose OWN echo is
# the newest queued message passes — the echo match, not mere queued-ness.
test_mode_verify_text_stale_queue_own_echo_passes() {
    local sb
    new_sandbox sb
    _pane_queued "an earlier directive" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 queued
    run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 0 "$RUN_RC" "this directive's own queued echo is accepted"
    assert_contains "$RUN_OUT" "directive queued" "reported as queued"
}

# _queued_block <echo> — one queued block: the echo line(s) and its Queued line.
# <echo> may contain newlines to model the TUI wrapping it. Real bytes.
_queued_block() {
    command printf '\342\235\257 %s\n  \342\216\277  Queued \302\267 ctrl+x ctrl+s to send now' "$1"
}

# _queued_pane <block>... — the blocks, then the placeholder composer + footer.
_queued_pane() {
    local b
    for b in "$@"; do command printf '%s\n' "$b"; done
    command printf '\n\342\235\257\302\240Press up to edit queued messages\n  %s\n' "$(_footer_auto)"
}

# _vt_over_queue <stale-echo> <after-pane-or-"swallow"> <directive> — run
# verify-text over a pane where <stale-echo> is ALREADY queued (so the echo
# match is required), then either swallow the payload or paint <after-pane>.
_vt_over_queue() {
    local stale="$1" after="$2" directive="$3"
    new_sandbox _VT_SB
    _queued_pane "$(_queued_block "$stale")" >"$_VT_SB/pane.txt"
    if [ "$after" = "swallow" ]; then
        plant_text_tmux "$_VT_SB" "$_VT_SB/pane.txt" 1 swallow
    else
        command printf '%s' "$after" >"$_VT_SB/after.txt"
        plant_text_tmux "$_VT_SB" "$_VT_SB/pane.txt" 1 paint
    fi
    run_mode_check "$_VT_SB" verify-text 7 "$directive"
}

# The echo match over a stale queue (#1464 review). Each case names the false
# pass it closes; every NEGATIVE case is one the first (40-char glob) version
# accepted.
test_mode_verify_text_queued_echo_match() {
    local long='OPERATOR DIRECTIVE (plan approved with 2 notes): (1) In verify_ci_release keep the bound'
    local long_b='OPERATOR DIRECTIVE (plan approved with 2 notes): (1) In golem-launch drop the retry'
    local wrapped
    wrapped="$(_queued_block $'OPERATOR DIRECTIVE (plan approved\n  with 2 notes): (1) In verify_ci_release keep the bound')"

    # Own long echo, WRAPPED across two lines, as a new block — passes.
    _vt_over_queue "an earlier directive" "$(_queued_pane "$(_queued_block "an earlier directive")" "$wrapped")" "$long"
    assert_exit 0 "$RUN_RC" "a long directive's wrapped echo, newly queued, matches"
    assert_contains "$RUN_OUT" "directive queued" "reported as queued"

    # Same-TEMPLATE stale queue (shares 40+ chars), payload swallowed: the
    # newest block did not change, so it is not this directive (the
    # unchanged-echo rule decides this one, not the prefix).
    _vt_over_queue "$long" swallow "$long_b"
    assert_exit 1 "$RUN_RC" "a swallowed directive over a same-template queue is NOT delivered"
    assert_contains "$RUN_OUT" "NOT SUBMITTED" "reported as not submitted"

    # Short directive vs a newer foreign echo it is a PREFIX of — no match.
    _vt_over_queue "an earlier directive" \
        "$(_queued_pane "$(_queued_block "an earlier directive")" "$(_queued_block "yes, but hold the merge")")" "yes"
    assert_exit 1 "$RUN_RC" "'yes' does not match a queued 'yes, but hold the merge'"

    # ...and the short directive's OWN echo does match (equality, not blindness).
    _vt_over_queue "an earlier directive" \
        "$(_queued_pane "$(_queued_block "an earlier directive")" "$(_queued_block "yes")")" "yes"
    assert_exit 0 "$RUN_RC" "a short directive equal to the newest echo matches"

    # The long-directive PREFIX branch, decided on a NEW block (so the
    # unchanged-echo rule cannot be what rejects it): a foreign echo that
    # diverges inside the first 40 chars does not match...
    _vt_over_queue "an earlier directive" \
        "$(_queued_pane "$(_queued_block "an earlier directive")" "$(_queued_block "OPERATOR DIRECTIVE: something else entirely, from before")")" "$long"
    assert_exit 1 "$RUN_RC" "a NEW echo diverging inside the first 40 chars is not this long directive"
    # ...while one agreeing on the first 40 and differing after does (the
    # intended acceptance: the TUI's echo of a long message need not be whole).
    _vt_over_queue "an earlier directive" \
        "$(_queued_pane "$(_queued_block "an earlier directive")" "$(_queued_block "$long_b")")" "$long"
    assert_exit 0 "$RUN_RC" "a NEW echo agreeing on the first 40 stripped chars matches a long directive"

    # The 40/41 boundary: exactly 40 stripped chars is the EQUALITY branch, so a
    # longer echo sharing all 40 does not match; 41 is the PREFIX branch.
    local d40 d41
    d40="aaaaaaaaaabbbbbbbbbbccccccccccdddddddddd" # 40 chars
    d41="${d40}a"
    _vt_over_queue "an earlier directive" \
        "$(_queued_pane "$(_queued_block "an earlier directive")" "$(_queued_block "${d40}b")")" "$d40"
    assert_exit 1 "$RUN_RC" "a 40-char directive must EQUAL the echo (equality branch)"
    _vt_over_queue "an earlier directive" \
        "$(_queued_pane "$(_queued_block "an earlier directive")" "$(_queued_block "${d41}zz")")" "$d41"
    assert_exit 0 "$RUN_RC" "a 41-char directive matches on its first 40 (prefix branch)"

    # Several blocks: own echo ABOVE a newer foreign one does not pass.
    _vt_over_queue "an earlier directive" \
        "$(_queued_pane "$(_queued_block "OPERATOR DIRECTIVE: ship it")" "$(_queued_block "a newer foreign directive")")" \
        "OPERATOR DIRECTIVE: ship it"
    assert_exit 1 "$RUN_RC" "own echo above a newer foreign block does not pass (last block wins)"
}

# Pre-send `unknown` (no composer line at all) is treated like a stale queue:
# the echo is required. Negative: a foreign queued echo appears. Positive
# control: the directive's own echo appears.
test_mode_verify_text_queued_after_unknown() {
    local sb
    new_sandbox sb
    command printf 'repainting...\n' >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 unknown-stale
    run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 1 "$RUN_RC" "pre-send unknown + a foreign queued echo is not delivery"
    assert_not_contains "$RUN_OUT" "directive queued" "queued-ness alone does not pass after an unknown pre-send"

    new_sandbox sb
    command printf 'repainting...\n' >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 queued
    run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 0 "$RUN_RC" "pre-send unknown + this directive's own new echo is delivery"
    assert_contains "$RUN_OUT" "directive queued" "reported as queued"
}

# A pre-send dim SUGGESTION is a positively clear composer (#1223): a queued
# result after it is this directive's, with NO echo match required. The
# directive deliberately differs from the stub's echo, so narrowing the
# `empty | suggestion` guard to `empty` alone fails here.
test_mode_verify_text_queued_after_suggestion() {
    local sb
    new_sandbox sb
    _pane_composer $'\033[2m/workflow:golem 1328\033[0m' >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 queued
    run_mode_check "$sb" verify-text 7 "/clear"
    assert_exit 0 "$RUN_RC" "queued after a pre-send suggestion is delivery"
    assert_contains "$RUN_OUT" "directive queued" "reported as queued"
}

# (1) #1476: an UNREADABLE pre-send echo must not lower the bar. An earlier
# directive is queued before the send, and the repaint shows THIS directive's
# own NEW block. Read 1 is the pre-send composer, read 2 the pre-send echo. The
# two runs differ ONLY in read 2: readable, the new block is proven new and
# passes; unreadable, there is no baseline to prove it against, so it must not
# pass (the old empty baseline made any readable echo look "new").
_vt_new_block_over_queue() {
    new_sandbox _VT_SB
    _pane_queued "an earlier directive" >"$_VT_SB/pane.txt"
    _queued_pane "$(_queued_block "an earlier directive")" "$(_queued_block "OPERATOR DIRECTIVE: ship it")" >"$_VT_SB/after.txt"
    plant_text_tmux "$_VT_SB" "$_VT_SB/pane.txt" 1 paint
}
test_mode_verify_text_unreadable_pre_echo_fails() {
    _vt_new_block_over_queue
    run_mode_check "$_VT_SB" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 0 "$RUN_RC" "control: a readable baseline proves the own new block and passes"

    _vt_new_block_over_queue
    command printf '2\n' >"$_VT_SB/capfail-at"
    run_mode_check "$_VT_SB" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 1 "$RUN_RC" "an unreadable pre-send echo refuses the queued pass"
    assert_contains "$RUN_OUT" "NOT SUBMITTED" "reported as not submitted"
    assert_not_contains "$RUN_OUT" "directive queued" "no queued pass without a baseline"
    assert_file_exists "$_VT_SB/capfail-fired" "Vacuity guard: the injected read-2 failure actually fired"
}

# #1504: the POST-send echo read (read 4, inside _queued_echo_matches) fails.
# Same pre-send `queued` pane, so the queued result must be echo-matched. With
# one attempt, read 4 is the last read: readable it proves the own new block
# and passes; unreadable it must not pass. GOLEM_MODE_FIX_ATTEMPTS=1 because the
# default bound retries, and read 6 then recovers (the third leg pins that the
# failure is per read, not terminal). The `captures` counts prove which reads ran.
test_mode_verify_text_unreadable_post_echo_fails() {
    _vt_new_block_over_queue
    GOLEM_MODE_FIX_ATTEMPTS=1 run_mode_check "$_VT_SB" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 0 "$RUN_RC" "control: a readable post-send echo proves the own new block and passes"
    assert_contains "$RUN_OUT" "directive queued" "control: reported as queued"

    _vt_new_block_over_queue
    command printf '4\n' >"$_VT_SB/capfail-at"
    GOLEM_MODE_FIX_ATTEMPTS=1 run_mode_check "$_VT_SB" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 1 "$RUN_RC" "an unreadable post-send echo refuses the queued pass"
    assert_contains "$RUN_OUT" "NOT SUBMITTED" "reported as not submitted"
    assert_not_contains "$RUN_OUT" "directive queued" "no queued pass without the post-send echo"
    assert_file_exists "$_VT_SB/capfail-fired" "Vacuity guard: the injected read-4 failure actually fired"
    assert_equals "4" "$(command cat "$_VT_SB/captures")" \
        "Vacuity guard: read 4 (the echo match) was the last read — one attempt, no retry"

    _vt_new_block_over_queue
    command printf '4\n' >"$_VT_SB/capfail-at"
    run_mode_check "$_VT_SB" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 0 "$RUN_RC" "default bound: the retry's readable echo (read 6) recovers"
    assert_equals "6" "$(command cat "$_VT_SB/captures")" "the recovery took exactly one retry"
}

# (2) #1476: a pre-send SUGGESTION beside a stale queued block. Marker B only
# reads an otherwise-empty composer, so this pane classifies `suggestion`, not
# `queued`. The payload is swallowed and the repaint shows only the EARLIER
# queue; skipping the echo match for `suggestion` passed that as delivery.
# (The positive control is test_mode_verify_text_queued_after_suggestion: no
# queued block on screen, so the match is still skipped.)
test_mode_verify_text_suggestion_beside_stale_queue_fails() {
    local sb
    new_sandbox sb
    {
        _queued_block "an earlier directive"
        command printf '\n\n\342\235\257\302\240\033[2m/workflow:golem 1328\033[0m\n  %s\n' "$(_footer_auto)"
    } >"$sb/pane.txt"
    _queued_pane "$(_queued_block "an earlier directive")" >"$sb/after.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 paint
    run_mode_check "$sb" verify-text 7 "/clear"
    assert_exit 1 "$RUN_RC" "suggestion + stale queued block + swallowed payload is not delivery"
    assert_contains "$RUN_OUT" "NOT SUBMITTED" "reported as not submitted"
    assert_not_contains "$RUN_OUT" "directive queued" "the earlier queue is not read as this directive"

    # Positive control: same pre-send pane, but the repaint shows THIS
    # directive's own new block — the arm reaches the echo match, not a refusal.
    new_sandbox sb
    {
        _queued_block "an earlier directive"
        command printf '\n\n\342\235\257\302\240\033[2m/workflow:golem 1328\033[0m\n  %s\n' "$(_footer_auto)"
    } >"$sb/pane.txt"
    _queued_pane "$(_queued_block "an earlier directive")" "$(_queued_block "/clear")" >"$sb/after.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 paint
    run_mode_check "$sb" verify-text 7 "/clear"
    assert_exit 0 "$RUN_RC" "suggestion beside a stale queue + own new echo is delivery"
    assert_contains "$RUN_OUT" "directive queued" "reported as queued"

    # ...and a pre-send suggestion whose echo read FAILED (read 2) is not
    # positively queue-free either: no queued pass, even with no queued block.
    new_sandbox sb
    _pane_composer $'\033[2m/workflow:golem 1328\033[0m' >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 queued
    command printf '2\n' >"$sb/capfail-at"
    run_mode_check "$sb" verify-text 7 "/clear"
    assert_exit 1 "$RUN_RC" "suggestion + unreadable pre-send echo does not skip the match"
    assert_not_contains "$RUN_OUT" "directive queued" "no queued pass without a readable baseline"
}

# #1476 cycle 4: a pre-send `empty` is not proof of a clear queue either. Marker
# B is adjacency-anchored, so a queued block separated from the composer by an
# unlisted line (a todo item) reads `empty`. The payload is swallowed and the
# repaint shows only that earlier queue: not delivery. Control: the same pane
# with this directive's own new block painted passes.
test_mode_verify_text_empty_beside_hidden_queue_fails() {
    local sb pre
    pre="$(_queued_block "an earlier directive")"$'\n'"  \342\216\277  \342\230\220 run the tests"
    pre="$(command printf '%b' "$pre")"
    new_sandbox sb
    command printf '%s\n\n\342\235\257\302\240\n  %s\n' "$pre" "$(_footer_auto)" >"$sb/pane.txt"
    _queued_pane "$(_queued_block "an earlier directive")" >"$sb/after.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 paint
    run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 1 "$RUN_RC" "pre-send empty beside a hidden queue + swallowed payload is not delivery"
    assert_not_contains "$RUN_OUT" "directive queued" "the earlier queue is not read as this directive"

    new_sandbox sb
    command printf '%s\n\n\342\235\257\302\240\n  %s\n' "$pre" "$(_footer_auto)" >"$sb/pane.txt"
    _queued_pane "$(_queued_block "an earlier directive")" "$(_queued_block "OPERATOR DIRECTIVE: ship it")" >"$sb/after.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 paint
    run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 0 "$RUN_RC" "control: own new block after a pre-send empty beside a hidden queue passes"
}

# PR review: an ORPHAN Queued line — its echo scrolled off the top of the
# screen — is a pending queue, not a clear baseline. Pre-send: the orphan line,
# then a dim suggestion composer. The payload is swallowed and the repaint shows
# a queued pane; the orphan's echo is unreadable, so this must not pass.
# Control: the same run with the orphan line removed passes, so the orphan
# line is what fails it.
test_mode_verify_text_orphan_queued_line_fails() {
    local sb pre
    pre="$(command printf '  \342\216\277  Queued \302\267 ctrl+x ctrl+s to send now\n\n\342\235\257\302\240\033[2m/workflow:golem 1328\033[0m\n  %s' "$(_footer_auto)")"
    new_sandbox sb
    command printf '%s\n' "$pre" >"$sb/pane.txt"
    command printf '  \342\216\277  Queued \302\267 ctrl+x ctrl+s to send now\n\n\342\235\257\302\240Press up to edit queued messages\n  %s\n' "$(_footer_auto)" >"$sb/after.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 paint
    run_mode_check "$sb" verify-text 7 "/clear"
    assert_exit 1 "$RUN_RC" "an orphan Queued line beside a suggestion is not a clear queue"
    assert_not_contains "$RUN_OUT" "directive queued" "no queued pass over an unreadable pending queue"

    new_sandbox sb
    command printf '%s\n' "${pre#*$'\n'}" >"$sb/pane.txt"
    command printf '  \342\216\277  Queued \302\267 ctrl+x ctrl+s to send now\n\n\342\235\257\302\240Press up to edit queued messages\n  %s\n' "$(_footer_auto)" >"$sb/after.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 paint
    run_mode_check "$sb" verify-text 7 "/clear"
    assert_exit 0 "$RUN_RC" "control: without the orphan line the pre-send suggestion is clear and passes"
}

# (4) #1476: _queued_echo_matches's UNREADABLE-gate-watch path fails closed. A
# sandbox copy of the scripts dir; the stub deletes its golem-gate-watch.sh
# during read 3 — the first post-submit composer read, whose subshell has
# already loaded it and so still classifies `queued` — so the echo match that
# follows cannot load it. The repaint shows THIS directive's own new echo, so
# the control (nothing deleted) passes: only the unreadable load fails it.
test_mode_verify_text_unreadable_gate_watch_fails() {
    local sb tmp
    # Under WORKDIR, so the suite's EXIT trap removes the copy on an early
    # return or a harness abort too, not only via the trailing rm (#1503).
    tmp="$(command mktemp -d "$WORKDIR/scripts-copy.XXXXXX")" || return 1
    command cp -R "$REPO_ROOT/plugins/workflow/scripts" "$tmp/scripts"
    # Dynamically scoped: run_mode_check sees the copy, and the suite's own
    # MODE_CHECK comes back on ANY return from this function.
    # shellcheck disable=SC2034  # read by run_mode_check (dynamic scope)
    local MODE_CHECK="$tmp/scripts/golem-mode-check.sh"

    new_sandbox sb
    _pane_queued "an earlier directive" >"$sb/pane.txt"
    _queued_pane "$(_queued_block "an earlier directive")" "$(_queued_block "OPERATOR DIRECTIVE: ship it")" >"$sb/after.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 paint
    command printf '3\n%s\n' "$tmp/scripts/golem-gate-watch.sh" >"$sb/rm-at"
    run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 1 "$RUN_RC" "an unreadable gate-watch at the echo match is not delivery"
    assert_contains "$RUN_OUT" "NOT SUBMITTED" "reported as not submitted"
    assert_not_contains "$RUN_OUT" "directive queued" "no queued pass without the echo read"
    assert_equals "0" "$([ -e "$tmp/scripts/golem-gate-watch.sh" ] && echo 1 || echo 0)" \
        "Vacuity guard: the stub really deleted gate-watch mid-run"

    command cp "$REPO_ROOT/plugins/workflow/scripts/golem-gate-watch.sh" "$tmp/scripts/"
    new_sandbox sb
    _pane_queued "an earlier directive" >"$sb/pane.txt"
    _queued_pane "$(_queued_block "an earlier directive")" "$(_queued_block "OPERATOR DIRECTIVE: ship it")" >"$sb/after.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 paint
    run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 0 "$RUN_RC" "control: the same run with gate-watch readable is delivery"
    command rm -rf "$tmp"
}

# A pre-send EMPTY composer with no queued block anywhere is positively clear:
# a queued result after it skips the echo match. The directive deliberately
# differs from the stub's echo, so requiring the match here would fail. The
# second half fails the pre-send echo read (read 2): with no baseline, the skip
# is refused and the mismatched echo cannot pass.
test_mode_verify_text_queued_after_empty() {
    local sb
    new_sandbox sb
    _pane_composer "" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 queued
    run_mode_check "$sb" verify-text 7 "/clear"
    assert_exit 0 "$RUN_RC" "queued after a clear pre-send empty is delivery, no echo match"
    assert_contains "$RUN_OUT" "directive queued" "reported as queued"

    new_sandbox sb
    _pane_composer "" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1 queued
    command printf '2\n' >"$sb/capfail-at"
    run_mode_check "$sb" verify-text 7 "/clear"
    assert_exit 1 "$RUN_RC" "pre-send empty + unreadable pre-send echo does not skip the match"
    assert_not_contains "$RUN_OUT" "directive queued" "no queued pass without a baseline"
    assert_file_exists "$sb/capfail-fired" "Vacuity guard: the injected read-2 failure actually fired"
}

# #974 survives: typed text left in the composer still fails, even with a stale
# Queued line from an earlier message on screen.
test_mode_verify_text_stale_queued_line_stuck_composer_fails() {
    local sb
    new_sandbox sb
    _pane_composer "" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 99 stale
    run_mode_check "$sb" verify-text 7 "OPERATOR DIRECTIVE: ship it"
    assert_exit 1 "$RUN_RC" "a directive left in the composer still exits 1"
    assert_contains "$RUN_OUT" "NOT SUBMITTED" "the #974 stall is still reported"
}

# THE CONTROL, and the reason verify-text exists as a separate subcommand.
# verify-send's predicate asks only whether the pane CHANGED — and typed-but-
# unsubmitted text changes it, because the characters appear in the composer. So
# the old guard reports "confirmed" on exactly the #974 failure. This test pins
# that blindness deliberately: it fails if someone later collapses the two
# subcommands, which would quietly restore the false confirm.
test_mode_verify_send_blind_to_unsubmitted_text() {
    local sb
    new_sandbox sb
    _pane_composer "" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 99
    run_mode_check "$sb" verify-send 7 -l "OPERATOR DIRECTIVE: ship it"
    assert_exit 0 "$RUN_RC" "verify-send confirms a merely-changed pane (why verify-text exists)"
    assert_contains "$RUN_OUT" "confirmed" "the pane-changed predicate cannot see an unsubmitted directive"
}

# A directive beginning with a dash must reach the golem as TEXT, not be eaten as
# a tmux flag — which is what `-l --` buys. Operator directives realistically
# start with one ("--force ...", "-- revert that").
test_mode_verify_text_dash_payload_is_literal() {
    local sb
    new_sandbox sb
    _pane_composer "" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1
    run_mode_check "$sb" verify-text 7 "--force: revert the last commit"
    assert_exit 0 "$RUN_RC" "a dash-leading directive is delivered, not parsed as a flag"
    assert_contains "$(command cat "$sb/send-keys.log")" "--force: revert the last commit" \
        "the dash-leading payload reached tmux intact"
}

# Typing APPENDS. Relaying onto a composer that already holds text would submit
# one MERGED directive — a decision the operator never wrote, delivered
# confidently. That is worse than the bug being fixed, where the text at least
# sat visible and unsent. So the relay refuses, and must leave the queued text
# untouched: what is already there is someone's input, not ours to discard.
test_mode_verify_text_refuses_occupied_composer() {
    local sb
    new_sandbox sb
    _pane_composer "half-typed operator text" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1
    run_mode_check "$sb" verify-text 7 "SECOND DIRECTIVE"
    assert_exit 1 "$RUN_RC" "relaying onto an occupied composer is refused"
    assert_contains "$RUN_OUT" "NOT SENT" "the refusal says nothing was sent, not that delivery failed"
    assert_equals "half-typed operator text" \
        "$(command sed -n '3p' "$sb/pane.txt" | command tr -d '\342\235\257\302\240')" \
        "the queued text is left untouched — not appended to, not submitted"
    # No log at all is the STRONGEST form of this assertion (not one send was
    # made), so read it through a default rather than guarding on the file's
    # existence — a trailing `[ -f ] && ...` would return the test body's status
    # as non-zero precisely when the guard held.
    assert_not_contains "$(command cat "$sb/send-keys.log" 2>/dev/null || true)" \
        "SECOND DIRECTIVE" "the payload never reached tmux"
}

# THE #1223 CASE: a DIM next-prompt suggestion is not queued input. #995 measured
# that a printable character REPLACES ghost text and Enter never submits it, so
# there is no merged directive to guard against — and refusing here stranded
# every golem that ended its turn on a handoff, because the suggestion is painted
# right after and nothing clears it. The SGR 2 run is a real ESC byte: the
# classifier strips SGR and keys `suggestion` on the dim attribute, so a fixture
# without it would classify `input` and this test would pass for the wrong
# reason (relayed nothing, asserted on a refusal).
test_mode_verify_text_relays_over_suggestion() {
    local sb
    new_sandbox sb
    _pane_composer $'\033[2m/workflow:golem 1328\033[0m' >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1
    run_mode_check "$sb" verify-text 7 "/clear"
    assert_exit 0 "$RUN_RC" "a composer holding only a dim suggestion is relayed into"
    assert_contains "$RUN_OUT" "composer empty" "the submit is confirmed by the composer emptying"
    assert_not_contains "$RUN_OUT" "NOT SENT" "a suggestion is not refused as occupied"
    assert_contains "$(command cat "$sb/send-keys.log" 2>/dev/null || true)" "-l -- /clear" \
        "the payload reached tmux"
}

# Arity is exact: the directive is ONE quoted argument. An unquoted multi-word
# directive would otherwise arrive as N arguments and silently relay only the
# first word — a wrong directive delivered confidently.
test_mode_verify_text_requires_single_text_arg() {
    local sb
    new_sandbox sb
    _pane_composer "" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1
    run_mode_check "$sb" verify-text 7 OPERATOR DIRECTIVE ship it
    assert_exit 2 "$RUN_RC" "an unquoted multi-word directive is refused, not truncated"
    assert_contains "$RUN_OUT" "ONE argument" "the message says to quote the whole directive"
}

# An EMPTY directive is its own guard, distinct from the arity check above: the
# arg count is right, the content is not. Relaying it would submit a blank turn
# to the golem — a no-op that still consumes the operator's brokered decision.
test_mode_verify_text_empty_directive_exits_2() {
    local sb
    new_sandbox sb
    _pane_composer "" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1
    run_mode_check "$sb" verify-text 7 ""
    assert_exit 2 "$RUN_RC" "an empty directive is refused"
    assert_contains "$RUN_OUT" "non-empty" "the message names the empty payload"
    assert_not_contains "$(command cat "$sb/send-keys.log" 2>/dev/null || true)" "send-keys" \
        "nothing was sent for an empty directive"
}

# The golem-id validation is now SHARED by both subcommands (resolve_golem_session),
# so a loosened character class would silently affect both. It guards a real
# hazard: the id becomes a `tmux -t` target, so it must not carry metacharacters.
test_mode_verify_text_invalid_id_exits_2() {
    local sb
    new_sandbox sb
    _pane_composer "" >"$sb/pane.txt"
    plant_text_tmux "$sb" "$sb/pane.txt" 1
    run_mode_check "$sb" verify-text "7/../evil" "OPERATOR DIRECTIVE: ship it"
    assert_exit 2 "$RUN_RC" "a malformed golem id is refused"
    assert_contains "$RUN_OUT" "invalid golem id" "the refusal names the bad id"
    assert_not_contains "$(command cat "$sb/send-keys.log" 2>/dev/null || true)" "OPERATOR DIRECTIVE" \
        "no payload is sent to an unvalidated target"
}
