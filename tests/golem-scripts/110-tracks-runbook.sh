# shellcheck shell=bash
# tracks-runbook.sh — golem helper-script tests (issue #673).
#
# Covers the banked-plan renderer: the NO-DISPATCH contract, launch-command
# fidelity against golem-launch.sh print, autonomy-level threading, serial lane
# rendering, rationale/deferred/deps carry-through, staleness reporting (both the
# flagged and the could-not-look arms), partial execution, and arg validation.
#
# Sourced by tests/validate-golem-scripts.sh, which defines the path consts
# (LAUNCH / RUNBOOK / STATUS / ...) and sources tests/lib/golem-sandbox.sh for the
# shared sandbox plumbing (new_sandbox / run_in / ...) BEFORE this file. This
# fragment therefore only DEFINES test functions; the entry point dispatches them
# from its explicit ordered run_test list.

# --- fragment-local helpers -------------------------------------------------
#
# These three are used by this area only, so they stay here rather than in
# tests/lib/golem-sandbox.sh (which must not accrete single-use code).

# plant_tracks <sandbox> — write a three-lane banked composition:
#   lane 0 (L3) dispatched, 3 issues, one deps_honored edge
#   lane 1 (L2) pending, 2 issues
#   lane 2 (L4) pending, 1 issue
# Exercises partial execution (one lane in flight, two pending), level threading
# across three distinct levels, and every carry-through field in one fixture.
#
# The pending lanes carry an EXPLICIT `"dispatched": false`, matching what the
# `--runbook` setup flow writes when it banks a plan. Absence means something
# different (see plant_tracks_legacy) and is pinned separately.
plant_tracks() {
    local sb="$1"
    command mkdir -p "$sb/.worktrees/.status"
    command cat >"$sb/.worktrees/.status/tracks.json" <<'EOF'
{
  "tracks": [
    { "lane": 0, "autonomy_level": 3, "issues": [42, 43, 44],
      "dispatched": true, "deps_honored": ["#42->#44"] },
    { "lane": 1, "autonomy_level": 2, "issues": [77, 78], "dispatched": false },
    { "lane": 2, "autonomy_level": 4, "issues": [91], "dispatched": false }
  ],
  "deferred": [101, 102],
  "cross_track_overlap": 1,
  "dispatched": false,
  "rationale": ["composed 3 track(s) from 8 backlog issue(s)"]
}
EOF
}

# plant_tracks_legacy <sandbox> — a PRE-#673 composition: no `dispatched` key at
# all, at either level, because the key did not exist before this change. Every
# such file came from a setup flow that dispatched, which is what the schema's
# "absent means dispatched" back-compat clause encodes.
plant_tracks_legacy() {
    local sb="$1"
    command mkdir -p "$sb/.worktrees/.status"
    command cat >"$sb/.worktrees/.status/tracks.json" <<'EOF'
{
  "tracks": [
    { "lane": 0, "autonomy_level": 3, "issues": [42, 43] }
  ],
  "cross_track_overlap": 0
}
EOF
}

# plant_gh_stub <sandbox> <state> [labels] [body]
# Write $sb/bin/gh answering `gh issue view --json ...` with a fixed document, so
# the staleness path is driven offline and deterministically. Defaults describe a
# healthy open issue (no flags expected).
plant_gh_stub() {
    local sb="$1" state="${2:-OPEN}" labels="${3:-}" body="${4:-}"
    command mkdir -p "$sb/bin"
    {
        command echo '#!/usr/bin/env bash'
        command echo '# Test stub: answer `gh issue view` from fixed fixture data.'
        command echo '# gh >= 2.106 hints on stderr even on success; no parse may read it (#1302).'
        command echo 'printf "hint: use this instead of polling:\n    gh event listen --resource x\n" >&2'
        command echo "STATE='$state'"
        command echo "LABELS='$labels'"
        command echo "BODY='$body'"
        command cat <<'EOF'
labels_json=""
for l in $LABELS; do
    labels_json="$labels_json{\"name\":\"$l\"},"
done
labels_json="[${labels_json%,}]"
printf '{"state":"%s","labels":%s,"body":"%s"}\n' "$STATE" "$labels_json" "$BODY"
EOF
    } >"$sb/bin/gh"
    command chmod +x "$sb/bin/gh"
}

# run_runbook <sandbox> [--path-dir DIR] [runbook args...]
# Invoke tracks-runbook.sh inside the sandbox. `--path-dir DIR` PREPENDS DIR to
# PATH (for the tmux/gh stubs); omitting it runs against the ambient PATH.
#
# -uBASH_ENV for the same reason run_launch_auth needs it: in the
# devcontainer BASH_ENV points at /etc/bash_env, whose /etc/bashrc.d/ scripts
# hard-RESET $PATH — which would shadow the stubs these cases depend on.
run_runbook() {
    local sb="$1" pathdir=""
    shift
    if [ "${1:-}" = "--path-dir" ]; then
        pathdir="$2"
        shift 2
    fi
    local use_path="$PATH"
    [ -n "$pathdir" ] && use_path="$pathdir:$PATH"
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            -uBASH_ENV \
            HOME="$sb" \
            GOLEM_PLUGIN_PROBE="$sb/no-plugin-probe" \
            PATH="$use_path" \
            TMUX= TMUX_TMPDIR="$sb/.tmux" \
            TMUX_STUB_LOG="$sb/tmux-args.log" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            "$REAL_BASH" "$RUNBOOK" "$@" 2>&1)" || RUN_RC=$?
}

# --- tracks-runbook.sh ------------------------------------------------------

# No subcommand → usage error, exit 2.
test_runbook_no_arg_exits_2() {
    local sb
    new_sandbox sb
    run_runbook "$sb"
    assert_exit 2 "$RUN_RC" "tracks-runbook with no subcommand exits 2"
    assert_contains "$RUN_OUT" "Usage" "prints a usage message"
}

# Unknown subcommand → usage error, exit 2.
test_runbook_bad_subcommand_exits_2() {
    local sb
    new_sandbox sb
    run_runbook "$sb" frobnicate
    assert_exit 2 "$RUN_RC" "tracks-runbook with an unknown subcommand exits 2"
    assert_contains "$RUN_OUT" "Usage" "prints a usage message"
}

# Unknown flag → exit 2 rather than being silently ignored. A tolerated typo on a
# flag like --no-staleness would flip a documented behavior with no signal.
test_runbook_bad_flag_exits_2() {
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    run_runbook "$sb" render --frobnicate
    assert_exit 2 "$RUN_RC" "an unknown flag exits 2"
    assert_contains "$RUN_OUT" "unknown flag" "names the offending flag"
}

# No banked composition → exit 3 with an ACTIONABLE message (which path was
# checked, and the command that would create one), not a bare failure.
test_runbook_missing_tracks_exits_3() {
    local sb
    new_sandbox sb
    run_runbook "$sb" render
    assert_exit 3 "$RUN_RC" "a missing tracks.json exits 3"
    assert_contains "$RUN_OUT" "no banked composition" "says what was missing"
    assert_contains "$RUN_OUT" "/workflow:orchestrate tracks --runbook" \
        "points at the namespaced command that creates one"
}

# THE CORE CONTRACT: rendering dispatches NOTHING.
#
# Asserted with an instrumented stub rather than by inspecting output: the stub
# tmux appends its argv to a log file, so the assertion is that the log does not
# exist. Checking output for the absence of a dispatch message would pass even if
# a real dispatch had occurred — the failure this test exists to catch is
# precisely a silent one.
#
# THE FIXTURE MUST MAKE DISPATCH POSSIBLE, or the assertion is vacuous. This is
# the trap the first draft fell into: `golem-launch.sh launch` exits 2 at a
# missing worktree BEFORE it ever reaches tmux, so on a sandbox with no worktree
# dirs the sentinel stays unwritten whether the script dispatches or not — the
# test passed with `print` AND with `launch`. Planting the two pending lane
# heads' worktrees is what arms it: with them present, a `launch` reaches the
# stub and the log appears. (Preflight is not a second gate — golem-launch runs
# `preflight || true`.)
test_runbook_render_dispatches_nothing() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    plant_tmux_stub "$sb"
    # Arm the fixture: the pending lane heads (#77, #91) get real worktree dirs,
    # so nothing upstream of tmux would stop a dispatch.
    command mkdir -p "$sb/.worktrees/issue-77" "$sb/.worktrees/issue-91"
    run_runbook "$sb" --path-dir "$sb/bin" render --no-staleness
    assert_exit 0 "$RUN_RC" "render exits 0"
    assert_true "[ ! -e '$sb/tmux-args.log' ]" \
        "render never invokes tmux (no stub log written)"
    assert_not_contains "$RUN_OUT" "Created worktree" "no worktree was created"
}

# LAUNCH-COMMAND FIDELITY: the rendered head command must be byte-identical to
# what `golem-launch.sh print` emits for the same issue+level.
#
# This is the drift AC. The runbook is only trustworthy if pasting its line runs
# exactly what a real dispatch would; a hand-assembled line would diverge the
# first time launch_line changes, silently, and the operator would paste a
# command that no longer matches the pipeline.
test_runbook_head_command_matches_golem_launch_print() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb expected
    new_sandbox sb
    plant_tracks "$sb"
    # Lane 1's head is #77 at L2 — a pending lane, so it renders a command.
    run_in "$sb" "$LAUNCH" print 77 --level 2
    expected="$RUN_OUT"
    assert_not_empty "$expected" "golem-launch print produced a reference line"

    run_runbook "$sb" render --no-staleness
    assert_exit 0 "$RUN_RC" "render exits 0"
    assert_contains "$RUN_OUT" "$expected" \
        "the runbook's head command is byte-identical to golem-launch.sh print"

    # The owner stamps (#1360) ride the same line: a runbook rendered by an
    # orchestrator carries its pin, so a pasted lane is owned, not `unknown`.
    GOLEM_ORCHESTRATOR=orch-a run_in "$sb" "$LAUNCH" print 77 --level 2
    expected="$RUN_OUT"
    assert_contains "$expected" "@golem_orchestrator 'orch-a'" "control: the reference line is owned"
    GOLEM_ORCHESTRATOR=orch-a run_runbook "$sb" render --no-staleness
    assert_contains "$RUN_OUT" "$expected" \
        "an owned runbook line is byte-identical to golem-launch.sh print, owner stamps included"
}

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

    run_runbook "$sb" render --no-staleness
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
    assert_not_contains "$RUN_OUT" "preflight" "with no lane pending there is no preflight line"
}

# paste_lines <sandbox> <lines> — run rendered lines as an operator's paste: a
# fresh shell, from a directory OUTSIDE the repo, with the stub tmux first on PATH.
paste_lines() {
    local sb="$1" lines="$2"
    RUN_RC=0
    RUN_OUT="$(cd "$WORKDIR" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            -uBASH_ENV \
            HOME="$sb" \
            PATH="$sb/bin:$PATH" \
            TMUX_STUB_LOG="$sb/tmux-args.log" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_BASE_REF="${PASTE_BASE_REF:-HEAD}" \
            GOLEM_WORKTREE_LOCAL_FILES="" \
            GOLEM_CARGO_CACHE_DIR="$sb/no-cargo-cache" \
            GOLEM_UV_CACHE_DIR="$sb/no-uv-cache" \
            "$REAL_BASH" -c "$lines" 2>&1)" || RUN_RC=$?
}

# END TO END (#1356): the rendered lines are EXECUTED, because the defect was a
# line that read correctly and opened tmux in a directory nobody had created.
test_runbook_pasted_lane_creates_its_worktree() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb lines
    new_sandbox sb
    plant_tracks "$sb"
    plant_tmux_stub "$sb"
    run_runbook "$sb" render --no-staleness
    # The block between the first and second blank line after the head's label.
    lines="$(command awk '/#77 — launch this:/ { on = 1; next }
        on && /^$/ { if (++blank == 2) exit; next }
        on' <<<"$RUN_OUT")"
    assert_contains "$lines" "tmux new-session" "control: the pasted block was extracted"

    # A worktree that cannot be created must stop the paste before tmux.
    PASTE_BASE_REF=no-such-ref paste_lines "$sb" "$lines"
    assert_true "[ '$RUN_RC' -ne 0 ]" "a failed worktree-new.sh fails the paste"
    assert_true "[ ! -e '$sb/tmux-args.log' ]" "and tmux is never reached"

    paste_lines "$sb" "$lines"
    assert_exit 0 "$RUN_RC" "pasting one lane on a clean checkout succeeds"
    assert_true "[ -e '$sb/.worktrees/issue-77/.git' ]" "the worktree exists"
    assert_contains "$(command cat "$sb/tmux-args.log" 2>/dev/null)" \
        "-c $sb/.worktrees/issue-77" "tmux opens in that worktree"

    paste_lines "$sb" "$lines"
    assert_exit 0 "$RUN_RC" "pasting it again skips the existing worktree"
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

# PLAN OWNER (#1360): a banked plan records the orchestrator that composed it;
# a lane hand-launched from it takes on THAT owner, not the runbook reader's.
# Lane-level `orchestrator` beats plan-level; the reader's own id is the fallback.
test_runbook_lane_takes_plan_owner() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    command mkdir -p "$sb/.worktrees/.status"
    command cat >"$sb/.worktrees/.status/tracks.json" <<'EOF'
{
  "orchestrator": "orch-plan",
  "tracks": [
    { "lane": 0, "autonomy_level": 3, "issues": [77], "dispatched": false },
    { "lane": 1, "autonomy_level": 3, "issues": [91], "dispatched": false,
      "orchestrator": "orch-lane" }
  ],
  "dispatched": false
}
EOF
    GOLEM_ORCHESTRATOR=orch-reader run_runbook "$sb" render --no-staleness
    assert_exit 0 "$RUN_RC" "render exits 0"
    assert_contains "$RUN_OUT" "GOLEM_ORCHESTRATOR=orch-plan" \
        "lane 0 is stamped with the plan's owner"
    assert_contains "$RUN_OUT" "GOLEM_ORCHESTRATOR=orch-lane" \
        "lane 1's own owner beats the plan's"
    assert_not_contains "$RUN_OUT" "orch-reader" \
        "the reader's identity does not leak onto a plan that names its owner"
}

# LEVEL THREADING: each lane's own autonomy_level reaches its command.
#
# Mutation-checked by construction: the fixture's three lanes are L3/L2/L4 and
# the two PENDING ones are L2 and L4, so a renderer hardcoding any single level
# (including golem-launch's own default of 4) fails at least one assertion.
test_runbook_threads_per_lane_level() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    run_runbook "$sb" render --no-staleness
    assert_contains "$RUN_OUT" "/workflow:next-issue 77 --level 2" \
        "lane 1's head carries its own L2, not a default"
    assert_contains "$RUN_OUT" "/workflow:next-issue 91 --level 4" \
        "lane 2's head carries L4"
    assert_not_contains "$RUN_OUT" "/workflow:next-issue 77 --level 4" \
        "lane 1's command is not emitted at the default level"
}

# SERIAL RENDERING: only the lane HEAD gets a runnable command; the remainder is
# marked as queued behind the previous PR.
#
# A lane is serial by construction, so emitting every issue as a runnable command
# would invite the operator to launch a lane in parallel — colliding work the
# composition exists to prevent.
test_runbook_renders_lane_serially() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    run_runbook "$sb" render --no-staleness
    assert_contains "$RUN_OUT" "#78 — after #77's PR merges" \
        "the non-head issue is marked as waiting on the previous PR"
    assert_not_contains "$RUN_OUT" "next-issue 78" \
        "the non-head issue gets NO runnable launch command"
    assert_contains "$RUN_OUT" "serial" "the lane is labelled serial"
}

# A batch's members are in no lane, so only their anchor's entry can show them.
test_runbook_names_batch_members() {
    local sb plan
    new_sandbox sb
    plant_tracks "$sb"
    plan="$sb/.worktrees/.status/tracks.json"
    command sed 's/"deferred"/"batches": {"77": [77, 80], "44": [44, 81, 82]}, "deferred"/' \
        "$plan" >"$plan.new"
    command mv "$plan.new" "$plan"
    run_runbook "$sb" render --no-staleness
    assert_exit 0 "$RUN_RC" "a plan with batches renders"
    assert_contains "$RUN_OUT" "batch: the same golem also resolves #80" \
        "a lane head names its members"
    assert_contains "$RUN_OUT" "batch: the same golem also resolves #81, #82" \
        "and so does a queued anchor"
    assert_equals "2" "$(command grep -c 'batch:' <<<"$RUN_OUT")" \
        "an issue outside a batch gets no such line"
}

# CARRY-THROUGH: rationale, deferred, cross_track_overlap, and the build-order
# edges all reach the runbook — the context the operator needs to choose WHICH
# lane to spend on, rather than just starting at lane 0.
test_runbook_carries_composition_context() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    run_runbook "$sb" render --no-staleness
    assert_contains "$RUN_OUT" "composed 3 track(s)" "rationale reaches the runbook"
    assert_contains "$RUN_OUT" "101 102" "deferred issues reach the runbook"
    assert_contains "$RUN_OUT" "cross-track overlap 1" "the overlap count is shown"
    assert_contains "$RUN_OUT" "#42->#44" "deps_honored build-order edges are shown"
}

# PARTIAL EXECUTION: a plan with lane 0 launched and lanes 1-2 pending renders
# correctly — the in-flight lane shows as such and re-offers NO command, while
# untouched lanes still show theirs. This is what makes a drip-fed plan stable
# across sessions.
test_runbook_partial_execution_stable() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    run_runbook "$sb" render --no-staleness
    assert_contains "$RUN_OUT" "#42 — IN FLIGHT" "the dispatched lane head shows as in flight"
    assert_not_contains "$RUN_OUT" "next-issue 42" \
        "the in-flight lane does not re-offer its launch command"
    assert_contains "$RUN_OUT" "next-issue 77" "a pending lane still offers its command"
    assert_contains "$RUN_OUT" "BANKED" "the plan is labelled planned-not-dispatched"
}

# BACK-COMPAT: an ABSENT `dispatched` reads as DISPATCHED, at BOTH levels.
#
# The schema promises this for pre-#673 files, which have no `dispatched` key at
# all. Getting the per-lane polarity backwards (testing `= "true"` rather than
# `!= "false"`) produces output that CONTRADICTS ITSELF: the header says "already
# in flight" while the next line offers a launch command for the same golem — and
# an operator following it double-launches a running golem. Asserting both halves
# together is what pins the two checks to the same polarity; the header alone was
# already correct while the lane was not.
test_runbook_absent_dispatched_reads_as_dispatched() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks_legacy "$sb"
    run_runbook "$sb" render --no-staleness
    assert_exit 0 "$RUN_RC" "a pre-#673 tracks.json still renders"
    assert_contains "$RUN_OUT" "already in flight" \
        "an absent top-level dispatched reads as dispatched"
    assert_contains "$RUN_OUT" "#42 — IN FLIGHT" \
        "an absent PER-LANE dispatched also reads as dispatched"
    assert_not_contains "$RUN_OUT" "next-issue 42" \
        "no launch command is offered for an already-running golem"
    assert_not_contains "$RUN_OUT" "BANKED" "a legacy plan is not labelled banked"
}

# THE BANKED HEADER REPORTS PROGRESS, derived from lane state.
#
# The top-level `dispatched` flag answers "was this composition banked?" and
# stays `false` for the plan's whole life — the re-render guard depends on that.
# So it cannot also answer "has anything been launched yet?": reading it that way
# would keep reporting "planned, not dispatched" after every lane was up. The
# standard fixture has 1 of 3 lanes launched, which distinguishes all three
# states; a header that ignored lane state would print the not-dispatched line
# here and fail.
test_runbook_banked_header_tracks_progress() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    run_runbook "$sb" render --no-staleness
    assert_contains "$RUN_OUT" "partly launched — 2 of 3 lane(s) still to launch" \
        "a partly-executed banked plan reports how much is left"
    assert_not_contains "$RUN_OUT" "planned, not dispatched" \
        "it does not claim nothing has started"

    # Every lane launched: still a banked plan, but nothing left to launch.
    local sb2
    new_sandbox sb2
    command mkdir -p "$sb2/.worktrees/.status"
    command cat >"$sb2/.worktrees/.status/tracks.json" <<'EOF'
{ "tracks": [ { "lane": 0, "autonomy_level": 3, "issues": [42], "dispatched": true },
              { "lane": 1, "autonomy_level": 3, "issues": [77], "dispatched": true } ],
  "dispatched": false }
EOF
    run_runbook "$sb2" render --no-staleness
    assert_contains "$RUN_OUT" "fully launched" "a fully-launched banked plan says so"
    assert_not_contains "$RUN_OUT" "still to launch" "and offers nothing further"
}

# The already-dispatched header branch, pinned on its own. Without this the
# alternate branch of render_header's conditional has no assertion, so a flipped
# condition or a typo'd string would ship unnoticed.
test_runbook_dispatched_plan_header() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    command mkdir -p "$sb/.worktrees/.status"
    command cat >"$sb/.worktrees/.status/tracks.json" <<'EOF'
{ "tracks": [ { "lane": 0, "autonomy_level": 3, "issues": [42], "dispatched": true } ],
  "cross_track_overlap": 0, "dispatched": true }
EOF
    run_runbook "$sb" render --no-staleness
    assert_exit 0 "$RUN_RC" "a dispatched plan renders"
    assert_contains "$RUN_OUT" "already in flight" "the dispatched header branch fires"
    assert_not_contains "$RUN_OUT" "BANKED" "and the banked message does not"
}

# STALENESS FLAGGED, NEVER ACTED ON: a closed issue is annotated AND still
# rendered. Auto-dropping it would silently rewrite a plan the operator may be
# midway through — and they may have closed it deliberately.
test_runbook_flags_stale_without_dropping() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    plant_gh_stub "$sb" CLOSED "" ""
    run_runbook "$sb" --path-dir "$sb/bin" render
    assert_exit 0 "$RUN_RC" "render exits 0 with staleness checking on"
    assert_contains "$RUN_OUT" "CLOSED since composition" "a closed issue is flagged"
    assert_contains "$RUN_OUT" "next-issue 77" \
        "the flagged entry is STILL rendered with its command (never auto-dropped)"
}

# A status label acquired after composition is flagged too — someone else may
# already own the issue, which is the drift most likely to waste a launch.
test_runbook_flags_status_label_drift() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    plant_gh_stub "$sb" OPEN "status/in-progress severity/medium" ""
    run_runbook "$sb" --path-dir "$sb/bin" render
    assert_contains "$RUN_OUT" "now status/in-progress" "a newly in-progress issue is flagged"
}

# The OTHER THREE status labels are flagged too.
#
# stale_flags_for matches four space-padded labels; only status/in-progress was
# covered above. Each arm is its own glob, so a typo or a broken padding boundary
# in one would ship silently — and the padding is exactly what the code comment
# warns about. Driven one label per sandbox because the stub answers with a fixed
# document for every issue.
test_runbook_flags_remaining_status_labels() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb label
    for label in status/pr-pending status/blocked status/on-hold; do
        new_sandbox sb
        plant_tracks "$sb"
        plant_gh_stub "$sb" OPEN "$label" ""
        run_runbook "$sb" --path-dir "$sb/bin" render
        assert_contains "$RUN_OUT" "now $label" "$label is flagged"
    done
}

# The space-padding boundary itself: a label that CONTAINS a watched label as a
# prefix must not trip it. `status/blocked-by-design` is not `status/blocked`,
# and matching it would flag a healthy issue on every render.
test_runbook_status_label_match_is_exact() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    plant_gh_stub "$sb" OPEN "status/blocked-by-design" ""
    run_runbook "$sb" --path-dir "$sb/bin" render
    assert_not_contains "$RUN_OUT" "now status/blocked" \
        "a longer label sharing a watched prefix does not trip the match"
}

# An empty lane renders its placeholder and does not fall through to the head
# lookup (which would read issues[0] of an empty array).
test_runbook_empty_lane() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    command mkdir -p "$sb/.worktrees/.status"
    command cat >"$sb/.worktrees/.status/tracks.json" <<'EOF'
{ "tracks": [ { "lane": 0, "autonomy_level": 3, "issues": [], "dispatched": false } ],
  "cross_track_overlap": 0, "dispatched": false }
EOF
    run_runbook "$sb" render --no-staleness
    assert_exit 0 "$RUN_RC" "an empty lane renders without error"
    assert_contains "$RUN_OUT" "(empty lane)" "the empty-lane placeholder is shown"
    assert_not_contains "$RUN_OUT" "launch this" "no launch command is invented"
}

# `--status-dir` with no value is a usage error, distinct from an unknown flag.
# Silently treating it as absent would fall back to repo_root and render a
# DIFFERENT plan than the operator asked for.
test_runbook_status_dir_without_value_exits_2() {
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    run_runbook "$sb" render --status-dir
    assert_exit 2 "$RUN_RC" "--status-dir with no value exits 2"
    assert_contains "$RUN_OUT" "needs a directory" "the message names what is missing"
}

# A dependency declared after composition is flagged — the one drift that can
# make a lane's ORDER wrong rather than just its membership.
#
# The fixture body uses the same `Depends on #N` spelling next-issue parses. The
# detection regex is POSIX-class-only on purpose: a GNU-only `\s`/`\w` spelling
# matches nothing under BSD grep, so on macOS every plan would silently report as
# dependency-free.
test_runbook_flags_new_dependency() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    plant_gh_stub "$sb" OPEN "" "Depends on #500 for the schema"
    run_runbook "$sb" --path-dir "$sb/bin" render
    assert_contains "$RUN_OUT" "declares a dependency" "a newly-declared dependency is flagged"
}

# A FAILED `golem-launch.sh print` IS REPORTED, not rendered as a blank line.
#
# Under `set -uo pipefail` a failed print yields empty stdout, so inlining it in
# the echo would print "launch this:" followed by nothing and still exit 0 — the
# runbook's single most important line silently missing, reported as success.
#
# Driven against a COPY of the scripts dir whose golem-launch.sh is replaced by a
# failing stub: the real one is hard to fail on demand, and the point is the
# renderer's handling of a non-zero exit, whatever its cause (version-skew
# refusal, bad config, missing file).
test_runbook_reports_failed_launch_print() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    command cp -r "$SCRIPTS" "$sb/scripts"
    command cat >"$sb/scripts/golem-launch.sh" <<'EOF'
#!/usr/bin/env bash
# Test stub: fail the way a version-skew refusal would.
command echo "golem-launch: simulated failure" >&2
exit 3
EOF
    command chmod +x "$sb/scripts/golem-launch.sh"
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            -uBASH_ENV \
            HOME="$sb" \
            GOLEM_PLUGIN_PROBE="$sb/no-plugin-probe" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            "$REAL_BASH" "$sb/scripts/tracks-runbook.sh" render --no-staleness 2>&1)" || RUN_RC=$?
    assert_contains "$RUN_OUT" "LAUNCH COMMAND UNAVAILABLE" \
        "a failed print is reported, not rendered as a blank line"
    assert_contains "$RUN_OUT" "exit 3" "the failure carries the launcher's exit status"
    assert_not_contains "$RUN_OUT" "#77 — launch this:" \
        "the lane does not claim to offer a command it could not build"
}

# The default STATUS_DIR resolution's failure branch: outside a git repo, with no
# --status-dir, there is nothing to resolve against. Exit 3 with a message that
# names the missing input, rather than rendering against a guessed path.
test_runbook_outside_git_repo_exits_3() {
    local outside
    outside="$(command mktemp -d "$WORKDIR/nogit.XXXXXX")"
    RUN_RC=0
    RUN_OUT="$(cd "$outside" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            -uBASH_ENV \
            HOME="$outside" \
            "$REAL_BASH" "$RUNBOOK" render 2>&1)" || RUN_RC=$?
    assert_exit 3 "$RUN_RC" "running outside a git repo with no --status-dir exits 3"
    assert_contains "$RUN_OUT" "not inside a git repository" "the message names the problem"
}

# tr_int's fallback: a malformed numeric field degrades to the default instead of
# propagating an empty string into `-lt`/`-eq` arithmetic. Here `autonomy_level`
# is a string and `cross_track_overlap` is absent; the render must still produce
# a usable runbook rather than erroring out of the loop bounds.
test_runbook_malformed_numeric_fields_fall_back() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    command mkdir -p "$sb/.worktrees/.status"
    command cat >"$sb/.worktrees/.status/tracks.json" <<'EOF'
{ "tracks": [ { "lane": 0, "autonomy_level": "three", "issues": [42], "dispatched": false } ],
  "dispatched": false }
EOF
    run_runbook "$sb" render --no-staleness
    assert_exit 0 "$RUN_RC" "a malformed numeric field still renders"
    assert_contains "$RUN_OUT" "#42" "the lane's issue is still listed"
    assert_contains "$RUN_OUT" "--level 4" "a non-numeric autonomy_level falls back to the default"
}

# A NON-NUMERIC ISSUE NUMBER IS FLAGGED, never passed through to gh /
# golem-launch.sh (#692).
#
# Sibling of the tr_int case above, for the tr_issue path — and the narrower half
# of the corrupt-plan story: the up-front `jq -e .` check catches an UNPARSABLE
# plan, this catches valid JSON with wrong types (hand-edited, or written by a
# future caller that ignores the schema).
#
# NOT an injection test. These values reach `gh issue view` and `golem-launch.sh
# print` as quoted argv, never `eval`'d, so the shell-ish fixture string is here
# to be conspicuously non-numeric, not to escape anything — reading this as the
# guard against a shell escape would misattribute what the quoting already does.
#
# The lane deliberately mixes a malformed HEAD with a VALID second issue, so the
# assertions pin both halves: the bad entry is flagged and yields no command,
# while its healthy sibling still renders. A guard that rejected the whole lane
# would pass a flag-only assertion and silently drop real work from a plan the
# operator is midway through.
test_runbook_malformed_issue_number_flagged() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    command mkdir -p "$sb/.worktrees/.status"
    command cat >"$sb/.worktrees/.status/tracks.json" <<'EOF'
{ "tracks": [ { "lane": 0, "autonomy_level": 2,
                "issues": ["42; rm -rf /", 43], "dispatched": false } ],
  "dispatched": false }
EOF
    plant_gh_stub "$sb" OPEN "" ""
    run_runbook "$sb" --path-dir "$sb/bin" render
    assert_exit 0 "$RUN_RC" "a malformed issue number degrades rather than aborting the render"
    assert_contains "$RUN_OUT" "MALFORMED ISSUE NUMBER" "the bad entry is flagged"
    assert_not_contains "$RUN_OUT" "next-issue 42" \
        "no launch command is built from a non-numeric issue number"
    assert_not_contains "$RUN_OUT" "could not check" \
        "the malformed entry is not queried against gh (which would blame the API)"
    assert_contains "$RUN_OUT" "#43" "the lane's VALID issue still renders"
}

# A malformed entry MID-LANE keeps the serial order legible (#692).
#
# Distinct from the head case: here the predecessor of a valid entry is the
# malformed one, which exercises the back-reference read that builds the "after
# #N's PR merges" line. Unguarded, that renders as "after #'s PR merges" — a
# wait-line pointing at nothing, in the output whose whole job is conveying
# which issue waits on which.
test_runbook_malformed_issue_number_midlane() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    command mkdir -p "$sb/.worktrees/.status"
    command cat >"$sb/.worktrees/.status/tracks.json" <<'EOF'
{ "tracks": [ { "lane": 0, "autonomy_level": 2,
                "issues": [77, null, 79], "dispatched": false } ],
  "dispatched": false }
EOF
    plant_gh_stub "$sb" OPEN "" ""
    run_runbook "$sb" --path-dir "$sb/bin" render
    assert_exit 0 "$RUN_RC" "a mid-lane malformed entry still renders the lane"
    assert_contains "$RUN_OUT" "MALFORMED ISSUE NUMBER" "the mid-lane bad entry is flagged"
    assert_contains "$RUN_OUT" "next-issue 77" "the valid head still offers its command"
    assert_contains "$RUN_OUT" "the previous (malformed) entry" \
        "the follower names its malformed predecessor rather than an empty #"
    assert_not_contains "$RUN_OUT" "after #'s PR merges" \
        "no wait-line points at an empty issue reference"
    assert_not_contains "$RUN_OUT" "could not check" \
        "the malformed mid-lane entry is not queried against gh either"
}

# PRECEDENCE: a malformed head beats the IN-FLIGHT arm (#692).
#
# render_lane tests `[ -z "$head_issue" ]` BEFORE the dispatched check, so a
# malformed head renders MALFORMED even on a lane marked as launched. That
# ordering is deliberate and worth pinning: the alternative prints
# "# — IN FLIGHT" for an entry whose issue number is unusable, which reads as a
# healthy running golem rather than a corrupt plan. Both other #692 fixtures use
# `dispatched: false`, so without this case the precedence is unasserted.
#
# Driven on an ABSENT `dispatched` key, which is the stronger fixture: per the
# schema's back-compat contract that reads as DISPATCHED, so this covers the
# legacy shape and the precedence in one.
test_runbook_malformed_head_beats_in_flight() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    command mkdir -p "$sb/.worktrees/.status"
    command cat >"$sb/.worktrees/.status/tracks.json" <<'EOF'
{ "tracks": [ { "lane": 0, "autonomy_level": 3, "issues": ["not-a-number", 43] } ] }
EOF
    plant_gh_stub "$sb" OPEN "" ""
    run_runbook "$sb" --path-dir "$sb/bin" render
    assert_exit 0 "$RUN_RC" "a malformed head on a dispatched lane still renders"
    assert_contains "$RUN_OUT" "MALFORMED ISSUE NUMBER" "the malformed head is flagged"
    assert_not_contains "$RUN_OUT" "— IN FLIGHT" \
        "a malformed head does NOT render as a healthy in-flight golem"
    assert_contains "$RUN_OUT" "#43" "the lane's valid follower still renders"
}

# THE SECOND could-not-look ARM: gh is PRESENT but the per-issue query FAILS.
#
# Distinct from the gh-absent case below, and a distinct code path: STALE_MODE
# stays "on", so the header carries no note at all — the only signal is the
# per-issue "query failed" line. A transient API error, a rate limit, or an
# unauthenticated gh all land here, and without this line the render would look
# exactly like a clean staleness check. Same fail-loud rule, one level down.
test_runbook_reports_failed_staleness_query() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_tracks "$sb"
    # A gh that IS on PATH (so STALE_MODE stays "on") but fails every query.
    command mkdir -p "$sb/bin"
    command cat >"$sb/bin/gh" <<'EOF'
#!/usr/bin/env bash
# Test stub: resolvable on PATH, but every query fails (rate limit / auth / API).
command echo "gh: simulated API failure" >&2
exit 1
EOF
    command chmod +x "$sb/bin/gh"
    run_runbook "$sb" --path-dir "$sb/bin" render
    assert_exit 0 "$RUN_RC" "a failed query does not abort the render"
    assert_contains "$RUN_OUT" "could not check #77 against the live backlog" \
        "the per-issue query failure is reported"
    assert_not_contains "$RUN_OUT" "staleness: NOT CHECKED" \
        "this is the gh-PRESENT arm — no header-level note is emitted"
    assert_contains "$RUN_OUT" "next-issue 77" \
        "the entry is still rendered with its command"
}

# COULD-NOT-LOOK IS NOT CLEAN: with gh unavailable the render says the staleness
# check did not run.
#
# Reporting "nothing stale" because it could not look is indistinguishable from a
# working check — the exact fail-loud rule this repo applies to every scanner. The
# stub dir here holds ONLY jq (and the shell), so gh genuinely is not resolvable.
test_runbook_reports_unknowable_staleness() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb stub jqbin
    new_sandbox sb
    plant_tracks "$sb"
    # A minimal PATH carrying jq but NOT gh. Symlink rather than copy so this
    # works regardless of how jq was installed.
    stub="$sb/nogh-bin"
    command mkdir -p "$stub"
    jqbin="$(command -v jq)"
    command ln -s "$jqbin" "$stub/jq"
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            -uBASH_ENV \
            HOME="$sb" \
            GOLEM_PLUGIN_PROBE="$sb/no-plugin-probe" \
            PATH="$stub" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            "$REAL_BASH" "$RUNBOOK" render --status-dir "$sb/.worktrees/.status" 2>&1)" || RUN_RC=$?
    assert_exit 0 "$RUN_RC" "render still exits 0 without gh"
    assert_contains "$RUN_OUT" "staleness: NOT CHECKED" \
        "an unavailable gh is reported, not passed off as a clean check"
    assert_contains "$RUN_OUT" "gh unavailable" "the render names WHY the check did not run"
}

# A CORRUPT PLAN FAILS LOUDLY rather than rendering as an empty one.
#
# `[ -r ]` answers whether the file opens, not whether it parses. Without an
# explicit validity check, a truncated write degrades through tr_jq's discarded
# exit status into empty strings: 0 lanes, and a `dispatched` that is neither
# "false" nor "true" so the header claims "already in flight" — a corrupt plan
# announcing that everything is up, at exit 0. That is the single most dangerous
# misread available here, which is why this is a hard failure and not a warning.
test_runbook_corrupt_json_fails_loudly() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    command mkdir -p "$sb/.worktrees/.status"
    # Truncated mid-write, exactly as an interrupted save would leave it.
    command printf '%s' '{ "tracks": [ { "lane": 0, "issues": [42' \
        >"$sb/.worktrees/.status/tracks.json"
    run_runbook "$sb" render --no-staleness
    assert_exit 3 "$RUN_RC" "a corrupt plan exits 3"
    assert_contains "$RUN_OUT" "not valid JSON" "the failure names the cause"
    assert_not_contains "$RUN_OUT" "already in flight" \
        "it never claims the lanes are dispatched"
    assert_not_contains "$RUN_OUT" "0 lane(s)" \
        "it never renders a corrupt plan as an empty one"
}

# render_footer suppresses its sections when there is nothing to show. Asserting
# the NEGATIVE arm: an empty `rationale` and an absent `deferred` (both legal)
# must print no bare section headers.
test_runbook_footer_suppresses_empty_sections() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (tracks-runbook reads tracks.json with jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    command mkdir -p "$sb/.worktrees/.status"
    command cat >"$sb/.worktrees/.status/tracks.json" <<'EOF'
{ "tracks": [ { "lane": 0, "autonomy_level": 3, "issues": [42], "dispatched": false } ],
  "rationale": [], "dispatched": false }
EOF
    run_runbook "$sb" render --no-staleness
    assert_exit 0 "$RUN_RC" "a plan with no rationale/deferred still renders"
    assert_not_contains "$RUN_OUT" "WHY THESE LANES" "no empty rationale section"
    assert_not_contains "$RUN_OUT" "DEFERRED" "no empty deferred section"
    assert_contains "$RUN_OUT" "#42" "the lane itself still renders"
}

# jq is REQUIRED, and its absence fails loudly (exit 3) rather than rendering an
# empty runbook. Every field is read through jq, so a silent no-jq path would
# print a plan that looks like it has no lanes at all.
test_runbook_without_jq_fails_loudly() {
    local sb stub
    new_sandbox sb
    plant_tracks "$sb"
    stub="$sb/empty-bin"
    command mkdir -p "$stub"
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            -uBASH_ENV \
            HOME="$sb" \
            GOLEM_PLUGIN_PROBE="$sb/no-plugin-probe" \
            PATH="$stub" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            "$REAL_BASH" "$RUNBOOK" render --status-dir "$sb/.worktrees/.status" 2>&1)" || RUN_RC=$?
    assert_exit 3 "$RUN_RC" "a missing jq exits 3 rather than rendering nothing"
    assert_contains "$RUN_OUT" "jq is required" "says which tool is missing"
}
