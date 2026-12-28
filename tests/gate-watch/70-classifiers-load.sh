# shellcheck shell=bash
# classifiers-fragment load guard (#1109) — golem-gate-watch tests (issue #564
# split).
#
# golem-gate-watch.sh's pane classifiers live in the sourced fragment
# golem-gate-watch-classifiers.sh. These cases pin that a failed load is LOUD,
# and — the property that matters — that a SOURCING caller still takes its safe
# path rather than reading undefined matchers as "no gate".
#
# Own file rather than 30-helpers-and-modes.sh, which sat at 687 production LOC:
# this case would have pushed it over the shell warning budget.
#
# Sourced by tests/golem-gate-watch.sh, which defines GATE_WATCH and REPO_ROOT
# and sources tests/lib/gate-watch-sandbox.sh first.

# _assert_fragment_missing_fails_loud <fragment-basename> — the load contract
# every golem-gate-watch.sh fragment shares, asserted against a copy of the
# scripts dir with that one fragment deleted. A failed load must be LOUD —
# executed AND sourced. The sourced half is the one that matters:
# golem-handoff-relaunch.sh's pane_has_gate sources gate-watch and treats a load
# failure as "gate" (refuse). A silent miss would leave the matchers undefined,
# every `pane_is_* && return 0` would fall through, and an idle-looking pane
# would read "no gate" — the unsafe direction. So assert pane_has_gate's ANSWER,
# not just gate-watch's exit code.
#
# The message assertion pins gate-watch's OWN text, `cannot load <path>`: bash's
# generic ENOENT line for a missing `.` target also names the file, so a
# basename-only assertion would pass with the loud handler deleted (#1502 review).
_assert_fragment_missing_fails_loud() {
    local frag="$1" tmp out rc=0 probe
    tmp="$(command mktemp -d)" || return 1
    command cp -R "$REPO_ROOT/plugins/workflow/scripts" "$tmp/scripts"
    assert_file_exists "$tmp/scripts/$frag" \
        "Vacuity guard: $frag exists in the copy before removal"
    command rm -f "$tmp/scripts/$frag"

    out="$(bash "$tmp/scripts/golem-gate-watch.sh" --once-panes 2>&1)" && rc=0 || rc=$?
    assert_equals "2" "$rc" "Executed without $frag: exits 2"
    assert_contains "$out" "golem-gate-watch: cannot load $tmp/scripts/$frag" \
        "Executed without $frag: gate-watch's own message names the missing file"

    rc=0
    bash -c '. "$1" 2>/dev/null' _ "$tmp/scripts/golem-gate-watch.sh" && rc=0 || rc=$?
    assert_equals "2" "$rc" "Sourced without $frag: the source itself fails"

    # pane_has_gate sliced from the real caller, run against the broken copy and
    # the intact tree. The intact run is the control: plain text is NOT a gate.
    # shellcheck disable=SC2016  # expanded by the inner bash, not here
    probe='SCRIPT_DIR="$1"
eval "$(command sed -n "/^pane_has_gate() {/,/^}/p" "$1/golem-handoff-relaunch.sh")"
pane_has_gate "plain idle text" && echo gate || echo no-gate'
    assert_equals "gate" "$(bash -c "$probe" _ "$tmp/scripts" 2>/dev/null)" \
        "handoff-relaunch's pane_has_gate refuses (gate) when $frag is missing"
    assert_equals "no-gate" "$(bash -c "$probe" _ "$REPO_ROOT/plugins/workflow/scripts" 2>/dev/null)" \
        "Control: with $frag present, plain text is not a gate"
    command rm -rf "$tmp"
}

# Missing classifiers fragment (#1109): the pane_is_* matchers.
test_missing_classifiers_fails_loud() {
    _assert_fragment_missing_fails_loud golem-gate-watch-classifiers.sh
}

# Missing prompt-line fragment (#1502): pane_prompt_line_class and its readers,
# loaded right after the classifiers.
test_missing_prompt_line_fails_loud() {
    _assert_fragment_missing_fails_loud golem-gate-watch-prompt-line.sh
}

# Missing transcript-dir.sh (#1786): it names the folder of a golem's transcripts.
test_missing_transcript_dir_fails_loud() {
    _assert_fragment_missing_fails_loud transcript-dir.sh
}
