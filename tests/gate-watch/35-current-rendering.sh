# shellcheck shell=bash
# Area fragment of tests/golem-gate-watch.sh: the pane matchers against REAL
# captures of the Claude Code version named by the fixture directory (#1792).
#
# The older fragments hold the previous rendering (`Enter to select`, `☐`/`☒`).
# This one is table-driven over tests/fixtures/gate-watch/claude-<version>/.

_CR_DIR="$REPO_ROOT/tests/fixtures/gate-watch/claude-2.1.358"

_CR_RULE='────────────────────────────────────────'

# <fixture> <expected dispatch>. The class is what panes_snapshot would label.
_cr_table() {
    command cat <<'TABLE'
question-single fork
question-single-multiselect fork
question-single-multiselect-review fork
question-single-write-in fork
question-single-submit-row fork
question-single-narrow-write-in fork
question-single-wide-clipped fork
form-initial form
form-one-answered form
form-review form
form-review-unanswered form
form-multiselect form
form-write-in form
form-narrow form
form-narrow-wrapped-bar form
form-narrow-header-clipped form
form-narrow-write-in form
form-wide-clipped form
form-agent-running form
plan-gate plan
permission-bash gate
permission-edit gate
permission-edit-narrow gate
permission-create gate
permission-overwrite gate
permission-webfetch gate
permission-webfetch-narrow gate
permission-webfetch-clipped gate
permission-webfetch-agent-running gate
idle idle
working none
background-shell none
own-work-monitor none
own-work-workflow none
own-work-agent none
own-work-agents-narrow none
unknown-command idle
idle-after-agents idle
mode-plan none
mode-accept-edits none
api-error-401 died
api-error-529 died
TABLE
}

# _cr_class <pane-text> — the first matcher that fires, in panes_snapshot's order.
_cr_class() {
    (
        # shellcheck source=/dev/null
        source "$GATE_WATCH"
        if pane_is_plan_gate "$1"; then
            command echo plan
        elif pane_is_gate "$1"; then
            command echo gate
        elif pane_is_multi_question_form "$1"; then
            command echo form
        elif pane_is_fork "$1"; then
            command echo fork
        elif pane_is_api_error "$1"; then
            command echo died
        elif pane_is_turn_end "$1"; then
            command echo idle
        else
            command echo none
        fi
    ) 2>/dev/null
}

test_current_rendering_captures() {
    local name want seen=0 f
    while read -r name want; do
        seen=$((seen + 1))
        # A missing file reads as empty text, which would pass as `none`.
        assert_file_exists "$_CR_DIR/$name.txt" "the table names a capture that exists: $name"
        assert_equals "$want" "$(_cr_class "$(command cat "$_CR_DIR/$name.txt")")" \
            "2.1.358 capture '$name' classifies as $want"
    done < <(_cr_table)
    # A fixture nobody classifies would look covered, so both counts must agree.
    local files=0
    for f in "$_CR_DIR"/*.txt; do
        [ -f "$f" ] && files=$((files + 1))
    done
    assert_equals "$files" "$seen" "every capture is listed in the table"
}

# The dispatcher itself, so a branch re-ordering cannot pass on matchers alone.
test_current_rendering_dispatch() {
    _run_panes_snapshot_tmux "$(command cat "$_CR_DIR/form-review.txt")"
    assert_contains "$PANES_OUT" "escalation (multi-question form)" \
        "panes_snapshot labels the 2.1.358 review screen a form"
    _run_panes_snapshot_tmux "$(command cat "$_CR_DIR/question-single.txt")"
    assert_contains "$PANES_OUT" "escalation — awaiting decision" \
        "panes_snapshot labels a 2.1.358 single question a plain escalation"
    _run_panes_snapshot_tmux "$(command cat "$_CR_DIR/permission-webfetch.txt")"
    assert_contains "$PANES_OUT" "permission gate" \
        "the WebFetch prompt is a permission gate, though it paints a selection footer"
}

# A golem READING a capture or these scripts: byte-exact modal text on screen, with
# the ordinary input box and mode footer below it. The box is taken from the real
# idle capture. The window is widened so the footer text is certainly inside it:
# only the last-line anchor can reject it.
test_current_rendering_quoted_text() {
    local box name got
    box="$(command tail -n 5 "$_CR_DIR/idle.txt")"
    assert_contains "$box" "auto mode on" "the idle capture supplies a real input box"
    for name in question-single question-single-multiselect form-initial form-review permission-edit \
        permission-webfetch form-narrow-write-in; do
        got="$(GOLEM_PANE_FOOTER_LINES=30 _cr_class "$(command cat "$_CR_DIR/$name.txt")"$'\n'"$box")"
        assert_equals "idle" "$got" "'$name' quoted above an input box is not a gate"
    done
    # As the last line, but in a sentence or a grep hit rather than as the footer.
    for got in \
        'the footer reads ↑/↓ to navigate · enter to select · esc to cancel' \
        'x.sh:70:#  ↑/↓ to navigate · enter to select · esc to cancel`' \
        'It says `enter to select · esc to cancel` now.' \
        '  enter to select · esc to cancel, it says' \
        'the hint reads tab to amend · esc to cancel' \
        ' tab to amend · esc to cancel, it says' \
        ' Do you want to allow Claude to fetch this content?'; do
        assert_equals "none" "$(_cr_class "$got")" "a mention is not a footer: $got"
    done
    # The OLD phrase mid-line matched before #1792.
    assert_equals "1" "$(_pane_rc pane_is_fork 'the footer was: Enter to select · ↑/↓ to navigate')" \
        "a mid-line mention of the old footer is not a fork"
}

# The nearest header decides on a pane too narrow for the `to switch` hint. A form's
# bar left in scrollback must not relabel a later single question, and the reverse.
test_current_rendering_nearest_header() {
    local form single foot='  enter to select · esc to cancel'
    form="$_CR_RULE"$'\n''  Ask  Layout ✔   Shell   Submit'
    single="$_CR_RULE"$'\n''  Ask · Layout'
    assert_equals "1" "$(_pane_rc_sess pane_is_multi_question_form "$foot" "$form"$'\n'"$single"$'\n'"$foot")" \
        "an old form bar above a live single question stays a single question"
    assert_equals "0" "$(_pane_rc_sess pane_is_multi_question_form "$foot" "$single"$'\n'"$form"$'\n'"$foot")" \
        "a live form below an old single question is a form"
    assert_equals "0" "$(_pane_rc pane_is_multi_question_form "  ←/→ to switch · enter to select · esc to cancel")" \
        "the to-switch hint alone names a form, with no header in view"
    assert_equals "1" "$(_pane_rc pane_is_multi_question_form "$foot")" \
        "no header and nothing clipped: not a form"
}

# Question text is written by the model, and may echo what it read. It must not turn
# an escalation into a routine permission gate, or a form into a single question.
test_current_rendering_modal_text() {
    local pane phrase q='Which file name should the config use?' foot='  enter to select · esc to cancel'
    local single form
    single="$(command cat "$_CR_DIR/question-single.txt")"
    form="$(command cat "$_CR_DIR/form-initial.txt")"
    assert_contains "$single$form" "$q" "the captures hold the question being reworded"
    for phrase in 'Do you want to allow Claude to fetch this?' 'Do you want to proceed?' \
        'Would you like to proceed?' 'Ready to code?' 'Show the esc to interrupt hint?'; do
        # The window is widened so the phrase is certainly inside it.
        assert_equals "fork" "$(GOLEM_PANE_FOOTER_LINES=30 _cr_class "${single/"$q"/$phrase}")" \
            "a question worded '$phrase' stays an escalation"
        assert_equals "form" "$(GOLEM_PANE_FOOTER_LINES=30 _cr_class "${form/"$q"/$phrase}")" \
            "a form question worded '$phrase' stays a form"
    done
    assert_equals "form" "$(_cr_class '  Which layout?'$'\n'' ↑ 1 more line'$'\n'"$foot")" \
        "one clipped line is worded in the singular, and still marks a form"
    # No header, no clip marker: only the indent tells this text from the prompt.
    assert_equals "fork" "$(_cr_class '  Do you want to allow Claude to fetch this?'$'\n'"$foot")" \
        "the WebFetch phrase at another indent is not the permission prompt"
    # A header quoted in the work output above a real permission prompt.
    assert_equals "gate" "$(_cr_class "$_CR_RULE"$'\n''  Ask · Layout'$'\n'"$(command cat "$_CR_DIR/permission-webfetch.txt")")" \
        "a question header higher up does not relabel a WebFetch prompt"
    pane="$_CR_RULE"$'\n''  Ask  Layout   Shell   Submit'$'\n\n''  Ask · me later or now?'$'\n''  ❯ 1. One'$'\n'"$foot"
    assert_equals "form" "$(_cr_class "$pane")" \
        "a question that reads like a single-question header does not hide the tab bar"
    # Header clipped off a narrow pane: the phrase is then all that is left to read.
    for phrase in 'Do you want to allow Claude to fetch this?' 'Do you want to proceed?' \
        'Would you like to proceed?' 'Ready to code?' 'Show the esc to interrupt hint?'; do
        pane="  $phrase"$'\n''  ❯ 1. One'$'\n'' ↑ 4 more lines'$'\n'"$foot"
        assert_equals "form" "$(_cr_class "$pane")" "with the header clipped, '$phrase' stays a form"
    done
}

# A footer wrapped over three rows is still one footer. A blank line ends it.
test_current_rendering_wrapped_footer() {
    assert_equals "fork" "$(_cr_class '  enter to submit ·'$'\n''  ctrl+g to edit in VS'$'\n''  Code · esc to cancel')" \
        "a footer wrapped over three rows is a fork"
    assert_equals "none" "$(_cr_class '  enter to select ·'$'\n\n''  esc to cancel')" \
        "text on the far side of a blank line is not joined into a footer"
}

# The PULL read over the captures that are not gates. Empty means indeterminate: the
# golem waits on its own work, so the caller falls back to the heartbeat.
test_current_rendering_liveness() {
    local name want
    while read -r name want; do
        [ "$want" = "-" ] && want=""
        assert_file_exists "$_CR_DIR/$name.txt" "the table names a capture that exists: $name"
        assert_equals "$want" \
            "$(
                # shellcheck source=/dev/null
                source "$GATE_WATCH"
                pane_liveness_class "$(command cat "$_CR_DIR/$name.txt")"
            )" \
            "2.1.358 capture '$name' has pull-side liveness '$want'"
    done <<'TABLE'
idle idle
unknown-command idle
working working
background-shell -
own-work-monitor -
own-work-workflow -
own-work-agent -
own-work-agents-narrow -
idle-after-agents idle
api-error-401 died
api-error-529 died
TABLE
    # An open prompt is indeterminate, whatever its text says.
    local phrase single perm
    single="$(command cat "$_CR_DIR/question-single.txt")"
    perm="$(command cat "$_CR_DIR/permission-bash.txt")"
    assert_contains "$single" "Which file name should the config use?" "the question capture holds the reworded text"
    assert_contains "$perm" "curl -s https://example.com -o out.html" "the permission capture holds the reworded text"
    for phrase in 'Show the esc to interrupt hint?' 'Why API Error: 529 overloaded?' 'Unknown command: /x?'; do
        for name in "${single/"Which file name should the config use?"/$phrase}" \
            "${perm//"curl -s https://example.com -o out.html"/$phrase}"; do
            assert_equals "" \
                "$(
                    # shellcheck source=/dev/null
                    source "$GATE_WATCH"
                    # shellcheck disable=SC2034  # read by the sourced matchers
                    pane_footer_lines=30
                    pane_liveness_class "$name"
                )" \
                "an open prompt that says '$phrase' is indeterminate, not busy, dead or idle"
        done
    done
    # A circle in prose is not an agent's roster row: a real idle must stay idle.
    assert_equals "idle" "$(_cr_class "  ◯ three items left · see above"$'\n'"$(command tail -n 5 "$_CR_DIR/idle.txt")")" \
        "a circle without a duration does not hide an idle pane"
}

# The input-line matcher reads colour, so it has its own captures. With a message
# queued, the line holds a hint that must not read as typed input.
test_current_rendering_prompt_line() {
    local name want
    while read -r name want; do
        assert_file_exists "$_CR_DIR/$name.ansi" "the table names a capture that exists: $name"
        assert_equals "$want" \
            "$(
                # shellcheck source=/dev/null
                source "$GATE_WATCH"
                tmux() { command cat "$_CR_DIR/$name.ansi"; }
                pane_prompt_line_class any
            )" \
            "2.1.358 capture '$name' reads as $want"
    done <<'TABLE'
prompt-suggestion suggestion
prompt-typed input
prompt-empty empty
prompt-queued queued
TABLE
    assert_equals "queuedmessagehere" \
        "$(
            # shellcheck source=/dev/null
            source "$REPO_ROOT/plugins/workflow/scripts/golem-mode-check.sh"
            tmux() { command cat "$_CR_DIR/prompt-queued.ansi"; }
            _queued_last_echo any
        )" \
        "the queued message's echo is read from the 2.1.358 capture"
}

# The mode check keys on the same footer region.
test_current_rendering_mode() {
    local name want
    while read -r name want; do
        assert_file_exists "$_CR_DIR/$name.txt" "the table names a capture that exists: $name"
        assert_equals "$want" \
            "$(
                # shellcheck source=/dev/null
                source "$REPO_ROOT/plugins/workflow/scripts/golem-mode-check.sh"
                pane_mode_class "$(command cat "$_CR_DIR/$name.txt")"
            )" \
            "2.1.358 capture '$name' is in mode $want"
    done <<'TABLE'
idle auto
mode-plan plan
mode-accept-edits accept-edits
question-single unknown
TABLE
}
