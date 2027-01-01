# shellcheck shell=bash
# tracks-runbook.sh — the setup steps before a lane's launch line (issue #1356).
#
# Covers the preflight line and the per-head worktree step: rendering and order,
# and what an operator's paste of them does.
#
# Sourced by tests/validate-golem-scripts.sh after 110-tracks-runbook.sh, whose
# plant_tracks and run_runbook it uses. Only DEFINES test functions; the entry
# point dispatches them.

# FULL DISPATCH SEQUENCE (#1356): a real dispatch runs preflight once, then
# worktree-new.sh before each launch. The runbook must print the launcher's own
# spelling of each, in that order, and the preflight once however many lanes wait.
test_runbook_renders_worktree_and_preflight() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb pre wt launch
    new_sandbox sb
    plant_tracks "$sb"
    run_in "$sb" "$LAUNCH" print-preflight
    pre="$RUN_OUT"
    run_in "$sb" "$LAUNCH" print-worktree 77
    wt="$RUN_OUT"
    run_in "$sb" "$LAUNCH" print 77 --level 2
    launch="$RUN_OUT"
    assert_contains "$pre" "golem-launch.sh' preflight" "control: the preflight line runs preflight"
    assert_contains "$wt" "worktree-new.sh' 77" "control: the worktree step runs worktree-new.sh"

    # run_in's base ref, which the worktree step now carries.
    GOLEM_BASE_REF=HEAD run_runbook "$sb" render --no-staleness
    assert_contains "$RUN_OUT" "    $wt &&
    $launch" "the worktree step directly precedes, and gates, the launch line"
    assert_contains "$RUN_OUT" "worktree-new.sh' 91" "the other pending lane has its own worktree step"
    assert_not_contains "$RUN_OUT" "worktree-new.sh' 42" "an in-flight lane has none"
    assert_not_contains "$RUN_OUT" "worktree-new.sh' 78" "a queued issue has none"
    assert_equals "1" "$(command grep -cF -- "$pre" <<<"$RUN_OUT")" \
        "preflight appears once for two pending lanes"
    assert_contains "${RUN_OUT%%LANE 0*}" "$pre" "and it is in the header"

    command sed 's/"dispatched": false/"dispatched": true/' \
        "$sb/.worktrees/.status/tracks.json" >"$sb/launched.json"
    command mv "$sb/launched.json" "$sb/.worktrees/.status/tracks.json"
    run_runbook "$sb" render --no-staleness
    assert_exit 0 "$RUN_RC" "control: the all-launched plan renders"
    assert_contains "$RUN_OUT" "LANE 0" "control: with its lanes"
    assert_not_contains "$RUN_OUT" "preflight" "with no lane pending there is no preflight line"
}

# paste_lines <sandbox> <lines> [shell] — run rendered lines as an operator's paste: a
# fresh shell, from a directory OUTSIDE the repo, with none of the renderer's
# GOLEM_* overrides, and the stub tmux first on PATH.
paste_lines() {
    local sb="$1" lines="$2"
    RUN_RC=0
    RUN_OUT="$(cd "$WORKDIR" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            -uBASH_ENV \
            -uGOLEM_WORKTREE_DIR \
            -uGOLEM_BRANCH_PREFIX \
            -uGOLEM_BASE_REF \
            -uGOLEM_WORKTREE_LOCAL_FILES \
            HOME="$sb" \
            PATH="$sb/bin:$PATH" \
            TMUX_STUB_LOG="$sb/tmux-args.log" \
            GOLEM_PLUGIN_PROBE="$sb/no-plugin-probe" \
            GOLEM_CARGO_CACHE_DIR="$sb/no-cargo-cache" \
            GOLEM_UV_CACHE_DIR="$sb/no-uv-cache" \
            "${3:-$REAL_BASH}" -c "$lines" 2>&1)" || RUN_RC=$?
}

# render_lane_77 <sandbox> — render, then set LANE_LINES to #77's pasteable block:
# what lies between the first and second blank line after its label.
render_lane_77() {
    run_runbook "$1" render --no-staleness
    LANE_LINES="$(command awk '/#77 — launch this:/ { on = 1; next }
        on && /^$/ { if (++blank == 2) exit; next }
        on' <<<"$RUN_OUT")"
    assert_contains "$LANE_LINES" "tmux new-session" "control: the pasted block was extracted"
}

# END TO END (#1356): the rendered lines are EXECUTED, because the defect was a
# line that read correctly and opened tmux in a directory nobody had created.
test_runbook_pasted_lane_creates_its_worktree() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    plant_tmux_stub "$sb"
    GOLEM_BASE_REF=HEAD render_lane_77 "$sb"

    paste_lines "$sb" "$LANE_LINES"
    assert_exit 0 "$RUN_RC" "pasting one lane on a clean checkout succeeds"
    assert_true "[ -e '$sb/.worktrees/issue-77/.git' ]" "the worktree exists"
    assert_contains "$(command cat "$sb/tmux-args.log" 2>/dev/null)" \
        "-c $sb/.worktrees/issue-77" "tmux opens in that worktree"

    command rm -f "$sb/tmux-args.log"
    paste_lines "$sb" "$LANE_LINES"
    assert_exit 0 "$RUN_RC" "pasting it again skips the existing worktree"
    assert_contains "$(command cat "$sb/tmux-args.log" 2>/dev/null)" \
        "-c $sb/.worktrees/issue-77" "and still opens tmux there"
}

# zsh, the macOS default, expands an unquoted `=word` as a command path and stops, so
# the stamps after `tmux new-session` were lost. This reads the printed text, so it
# runs everywhere; the next test pastes it into a real zsh.
test_runbook_lane_quotes_tmux_targets() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    GOLEM_BASE_REF=HEAD render_lane_77 "$sb"
    assert_contains "$LANE_LINES" "set-option -t '=" "control: a stamp target is printed, quoted"
    assert_equals "" "$(command grep -E '(^|[[:space:]])=' <<<"$LANE_LINES")" "no word starts with an unquoted ="
}

test_runbook_pasted_lane_works_in_zsh() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb zsh
    if ! zsh="$(command -v zsh)"; then
        skip_test "zsh not available, so the pasted lane was not run in it"
        return 0
    fi
    new_sandbox sb
    plant_tracks "$sb"
    plant_tmux_stub "$sb"
    GOLEM_BASE_REF=HEAD render_lane_77 "$sb"
    paste_lines "$sb" "$LANE_LINES" "$zsh"
    assert_exit 0 "$RUN_RC" "the paste succeeds in zsh"
    assert_true "[ -e '$sb/.worktrees/issue-77/.git' ]" "the worktree exists"
    assert_contains "$(command cat "$sb/tmux-args.log" 2>/dev/null)" "@golem_status_dir" \
        "and the stamps after new-session are set"
}

# A paste whose worktree step cannot finish stops before tmux, the second time as
# well as the first: each case leaves something a loose guard would accept.
test_runbook_paste_stops_without_a_worktree() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    plant_tmux_stub "$sb"

    GOLEM_BASE_REF=no-such-ref render_lane_77 "$sb"
    paste_lines "$sb" "$LANE_LINES"
    assert_true "[ '$RUN_RC' -ne 0 ]" "a base ref that does not exist fails the paste"
    assert_contains "$RUN_OUT" "no-such-ref" "and the message names it"

    # Fails after `git worktree add`: cp refuses a directory without -r.
    command mkdir "$sb/not-a-file"
    GOLEM_BASE_REF=HEAD GOLEM_WORKTREE_LOCAL_FILES=not-a-file render_lane_77 "$sb"
    paste_lines "$sb" "$LANE_LINES"
    assert_true "[ -e '$sb/.worktrees/issue-77/.git' ]" "control: it failed after the add"
    paste_lines "$sb" "$LANE_LINES"
    assert_true "[ '$RUN_RC' -ne 0 ]" "a half-finished setup fails the second paste too"
    assert_contains "$RUN_OUT" "not marked as finished" "and the message says why"
    assert_no_lossy_advice "$RUN_OUT" "a half-finished setup"

    # A leftover directory that is not a worktree.
    command git -C "${sb:?}" worktree remove --force .worktrees/issue-77
    command git -C "${sb:?}" branch -q -D feature/issue-77
    command mkdir -p "$sb/.worktrees/issue-77/target"
    command touch "$sb/.worktrees/issue-77/target/leftover"
    GOLEM_BASE_REF=HEAD render_lane_77 "$sb"
    paste_lines "$sb" "$LANE_LINES"
    assert_true "[ '$RUN_RC' -ne 0 ]" "a plain directory is not taken for the worktree"
    assert_contains "$RUN_OUT" "issue-77' already exists" "and git's message names it"
    assert_true "[ -e '$sb/.worktrees/issue-77/target/leftover' ]" "and its contents are kept"

    assert_true "[ ! -e '$sb/tmux-args.log' ]" "tmux was never reached"
}

# A finished worktree from before the marker existed: the paste stops, says it may be
# an older one, and touches nothing (#1356).
test_runbook_paste_keeps_a_pre_marker_worktree() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb wt tip
    new_sandbox sb
    wt="$sb/.worktrees/issue-77"
    plant_tracks "$sb"
    plant_tmux_stub "$sb"
    GOLEM_BASE_REF=HEAD render_lane_77 "$sb"
    paste_lines "$sb" "$LANE_LINES"
    assert_exit 0 "$RUN_RC" "control: the first paste succeeds"
    command rm -f "$sb/tmux-args.log" "$(command git -C "${wt:?}" rev-parse --absolute-git-dir)/golem-ready"
    command git -C "${wt:?}" -c commit.gpgsign=false commit -q --allow-empty -m work
    tip="$(command git -C "${wt:?}" rev-parse HEAD)"

    paste_lines "$sb" "$LANE_LINES"
    assert_exit 1 "$RUN_RC" "the paste stops"
    assert_contains "$RUN_OUT" "or an older version made it" "and says the worktree may be an older one"
    assert_no_lossy_advice "$RUN_OUT" "a pre-marker worktree"
    assert_equals "$tip" "$(command git -C "${wt:?}" rev-parse HEAD)" "the worktree and its commit are kept"
    assert_true "[ ! -e '$sb/tmux-args.log' ]" "tmux was never reached"
}

# GIT_DIR beats `git -C`, so one exported at another FINISHED worktree would answer
# for this lane's unfinished one and let tmux open in it (#1356). (A missing
# directory is no test of this: `-C` itself fails there.)
test_runbook_paste_ignores_an_exported_git_dir() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb ready own
    new_sandbox sb
    plant_tracks "$sb"
    plant_tmux_stub "$sb"
    run_in "$sb" "$WT_NEW" 36
    ready="$(command git -C "$sb/.worktrees/issue-36" rev-parse --absolute-git-dir)"
    assert_file_exists "$ready/golem-ready" "control: the other worktree is finished"
    GOLEM_BASE_REF=HEAD render_lane_77 "$sb"

    run_in "$sb" "$WT_NEW" 77
    own="$(command git -C "$sb/.worktrees/issue-77" rev-parse --absolute-git-dir)"
    command mv "$own/golem-ready" "$own/not-ready"
    paste_lines "$sb" "export GIT_DIR='$ready'
$LANE_LINES"
    assert_exit 1 "$RUN_RC" "an unfinished worktree stops the paste"
    assert_contains "$RUN_OUT" "issue-77 already exists" "and is the one named"
    assert_true "[ ! -e '$sb/tmux-args.log' ]" "tmux was never reached"

    command mv "$own/not-ready" "$own/golem-ready"
    paste_lines "$sb" "export GIT_DIR='$sb/no-such-dir'
$LANE_LINES
[ \"\$GIT_DIR\" = '$sb/no-such-dir' ]"
    assert_exit 0 "$RUN_RC" "the operator's own GIT_DIR is left as it was"
    assert_contains "$(command cat "$sb/tmux-args.log" 2>/dev/null)" \
        "-c $sb/.worktrees/issue-77" "and a finished worktree launches whatever it says"
}

# Two worktree dirs that cannot work (#1356). Behind a symlink the trust guard (#21)
# refuses to finish the setup, so every paste stops. An absolute one is refused when
# rendering, so there is no launch line to paste.
test_runbook_paste_symlinked_and_absolute_worktree_dir() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb sub
    new_sandbox sb
    plant_tracks "$sb"
    plant_tmux_stub "$sb"
    command mkdir "$sb/store"
    command ln -s "$sb/store" "$sb/linked"
    RENDER_WORKTREE_DIR=linked GOLEM_BASE_REF=HEAD render_lane_77 "$sb"
    paste_lines "$sb" "$LANE_LINES"
    assert_true "[ '$RUN_RC' -ne 0 ]" "a paste through a symlinked dir stops"
    assert_contains "$RUN_OUT" "refusing trust seed" "on the trust guard's refusal"
    assert_true "[ -e '$sb/store/issue-77/.git' ]" "control: the worktree is behind the link"
    paste_lines "$sb" "$LANE_LINES"
    assert_exit 1 "$RUN_RC" "and pasting it again stops too"
    assert_contains "$RUN_OUT" "linked/issue-77 already exists" "naming the worktree, not just its branch"
    assert_no_lossy_advice "$RUN_OUT" "a worktree behind a symlink"
    assert_true "[ ! -e '$sb/tmux-args.log' ]" "tmux was never reached"

    RENDER_WORKTREE_DIR="$sb/abs" run_runbook "$sb" render --no-staleness
    assert_contains "$RUN_OUT" "GOLEM_WORKTREE_DIR='$sb/abs' is an absolute path" "an absolute dir is named"
    assert_contains "$RUN_OUT" "LAUNCH COMMAND UNAVAILABLE" "and the lane says so"
    assert_not_contains "$RUN_OUT" "tmux new-session" "with no launch line to paste"
    for sub in print print-worktree launch; do
        RUN_RC=0
        RUN_OUT="$(cd "$sb" && GOLEM_WORKTREE_DIR="$sb/abs" HOME="$sb" PATH="$sb/bin:$PATH" \
            TMUX_STUB_LOG="$sb/abs-tmux.log" "$REAL_BASH" "$LAUNCH" "$sub" 77 2>&1)" || RUN_RC=$?
        assert_exit 2 "$RUN_RC" "$sub refuses an absolute dir"
        assert_contains "$RUN_OUT" "is an absolute path" "$sub says why"
    done
    assert_true "[ ! -e '$sb/abs-tmux.log' ]" "and none of them reaches tmux"
}

# The renderer's GOLEM_* overrides reach a shell that has none of them.
test_runbook_paste_carries_render_time_config() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    plant_tmux_stub "$sb"
    command printf 'x\n' >"$sb/extra.env"
    RENDER_WORKTREE_DIR="alt trees" GOLEM_BRANCH_PREFIX=alt/n- GOLEM_BASE_REF=HEAD \
        GOLEM_WORKTREE_LOCAL_FILES=extra.env render_lane_77 "$sb"
    paste_lines "$sb" "$LANE_LINES"
    assert_exit 0 "$RUN_RC" "the paste succeeds"
    assert_true "[ -e '$sb/alt trees/issue-77/.git' ]" "the worktree is where the renderer puts it"
    assert_contains "$(command cat "$sb/tmux-args.log" 2>/dev/null)" \
        "-c $sb/alt trees/issue-77" "which is where tmux opens"
    assert_equals "alt/n-77" "$(command git -C "$sb/alt trees/issue-77" branch --show-current)" \
        "on the renderer's branch prefix"
    assert_file_exists "$sb/alt trees/issue-77/extra.env" "with the renderer's local files"
}

# The preflight line checks THIS repo's settings from wherever it is pasted.
test_runbook_pasted_preflight_reads_this_repo() {
    local sb
    new_sandbox sb
    run_in "$sb" "$LAUNCH" print-preflight
    paste_lines "$sb" "$RUN_OUT"
    assert_contains "$RUN_OUT" "project-local : $sb/.claude/settings.local.json" \
        "a preflight pasted outside the repo reports the repo's own settings file"
}

# A step the launcher cannot build is reported, never dropped: a launch line shown
# without its worktree step is the #1356 defect again.
test_runbook_reports_failed_setup_prints() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    run_in "$sb" "$LAUNCH" print-worktree abc
    assert_exit 2 "$RUN_RC" "print-worktree refuses a non-number"

    plant_tracks "$sb"
    command cp -r "$SCRIPTS" "$sb/scripts"
    command cat >"$sb/scripts/golem-launch.sh" <<'EOS'
#!/usr/bin/env bash
# Test stub: only `print` works.
[ "$1" = "print" ] && { command echo "tmux new-session stub"; exit 0; }
exit 4
EOS
    command chmod +x "$sb/scripts/golem-launch.sh"
    RUNBOOK="$sb/scripts/tracks-runbook.sh" run_runbook "$sb" render --no-staleness
    assert_contains "$RUN_OUT" "print-worktree failed (exit 4)" "a failed worktree step is reported"
    assert_not_contains "$RUN_OUT" "tmux new-session" "and its launch line is withheld"
    assert_contains "$RUN_OUT" "print-preflight failed (exit 4)" "a failed preflight line is reported"
}
