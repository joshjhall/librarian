# shellcheck shell=bash
# Golem ownership against a REAL tmux server (#1416).
#
# Every other owner case runs against a tmux stub. The stubs used to accept any
# `-t` spelling, so #1360 shipped `set-option -t =golem-N` / `show-options -t
# =golem-N`. Real tmux resolves those as PANE targets and rejects a bare
# `=name` ("no such session"), so every golem read as `owner: unknown` and every
# owner-guarded write refused the orchestrator that launched it. These cases run
# the launcher and golem-owner.sh against a throwaway tmux server, so target
# resolution is real tmux's, not a stub's.
#
# Isolation: TMUX= plus a sandbox TMUX_TMPDIR gives each case a private server
# socket, so the case never touches (or sees) the operator's sessions. The server
# is killed when the case ends.
#
# tmux absent: per-case skip_test on a dev box, but a FAILURE under CI (`CI` set):
# CI installs tmux so these run there, and a skip in CI must not read as green.
#
# Sourced by tests/validate-golem-scripts.sh after tests/lib/golem-sandbox.sh
# (new_sandbox, run_launch_auth's env shape). This fragment only DEFINES tests.

# _rt_need_tmux — 0 when real tmux is usable; otherwise skips (dev) or fails (CI)
# the current case and returns 1.
_rt_need_tmux() {
    if command -v tmux >/dev/null 2>&1; then
        return 0
    fi
    if [ -n "${CI:-}" ]; then
        _fail "tmux is not on PATH under CI; the real-tmux owner cases must run there (#1416)"
    else
        skip_test "tmux not on PATH"
    fi
    return 1
}

# _rt_tmux <sandbox> <tmux args...> — real tmux on the sandbox's private server.
_rt_tmux() {
    local sb="$1"
    shift
    /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$sb/.tmux" tmux "$@"
}

# _rt_owner_of <sandbox> <N> — golem-owner.sh `of` on the sandbox's server, with
# no orchestrator identity and no cache override. Sets RT_OWNER.
_rt_owner_of() {
    local sb="$1" n="$2"
    RT_OWNER="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV -uCLAUDE_CODE_SESSION_ID \
            -uGOLEM_ORCHESTRATOR -uGOLEM_ID -uOWNER_STATUS_DIR \
            HOME="$sb" TMUX= TMUX_TMPDIR="$sb/.tmux" \
            GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
            "$REAL_BASH" "$SCRIPTS/golem-owner.sh" of "$n" 2>&1)" || true
}

# _rt_launch_real <sandbox> <N> [server-dir] — `golem-launch.sh launch N` with
# the REAL tmux on PATH (no stub planted) and a `claude` stub that sleeps, so the
# session stays alive long enough to be stamped and read back. Mirrors
# run_launch_auth's env scrub (see its -uBASH_ENV note). [server-dir] is the
# TMUX_TMPDIR (default <sandbox>/.tmux); two sandboxes passing the same one share
# a server, as two repos on one host do (#1357). Sets RUN_RC / RUN_OUT.
_rt_launch_real() {
    local sb="$1" n="$2" srv="${3:-$1/.tmux}"
    command mkdir -p "$sb/bin" "$srv" "$sb/.worktrees/issue-$n"
    command printf '#!/bin/sh\nexec sleep 60\n' >"$sb/bin/claude" # lint-allow-path: shebang in generated fixture-script data
    command chmod +x "$sb/bin/claude"
    command chmod 700 "$srv"
    command printf '{ "permissions": { "allow": ["Bash(tmux new-session:*)", "Bash(tmux ls:*)", "Bash(tmux kill-session:*)"] } }\n' >"$sb/proj-settings.json"
    command printf '{}\n' >"$sb/global-settings.json"
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            -uANTHROPIC_AUTH_TOKEN -uANTHROPIC_BASE_URL \
            -uOP_ANTHROPIC_AUTH_TOKEN_REF -uBASH_ENV \
            -uCLAUDE_CODE_SESSION_ID \
            HOME="$sb" \
            GOLEM_PLUGIN_PROBE="$sb/no-plugin-probe" \
            PATH="$sb/bin:$PATH" \
            TMUX= TMUX_TMPDIR="$srv" \
            TMPDIR="$sb" \
            OP_SECRETS_CACHE="$sb/no-such-cache" \
            GOLEM_ORCHESTRATOR=orch-real \
            GOLEM_SKIP_CLAUDE_PATH_CHECK=1 \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            CLAUDE_PROJECT_SETTINGS=proj-settings.json \
            CLAUDE_GLOBAL_SETTINGS="$sb/global-settings.json" \
            "$REAL_BASH" "$LAUNCH" launch "$n" 2>&1)" || RUN_RC=$?
}

# Launch stamps both options on a real server, and `of` reads the owner back
# from tmux alone: no status cache file exists, so the cache fallback that
# masked the bug in production cannot answer.
test_owner_real_tmux_launch_stamps_and_reads_back() {
    local sb opt
    _rt_need_tmux || return 0
    new_sandbox sb
    _rt_launch_real "$sb" 7
    assert_exit 0 "$RUN_RC" "a real-tmux launch dispatches (exit 0)"
    assert_contains "$RUN_OUT" "started golem-7" "control: the launcher reached the stamp step"
    assert_not_contains "$RUN_OUT" "WARNING could not set" \
        "both owner stamps land on a real tmux (no #1360 warning)"
    assert_true "_rt_tmux '$sb' has-session -t =$(sb_session "$sb" 7)" \
        "control: the golem-7 session is alive on the private server"
    opt="$(_rt_tmux "$sb" show-options -qv -t "=$(sb_session "$sb" 7):" @golem_orchestrator 2>/dev/null || true)"
    assert_equals "orch-real" "$opt" "@golem_orchestrator is set on the real session"
    opt="$(_rt_tmux "$sb" show-options -qv -t "=$(sb_session "$sb" 7):" @golem_status_dir 2>/dev/null || true)"
    assert_not_empty "$opt" "@golem_status_dir is set on the real session"
    assert_true "[ ! -e '$sb/.worktrees/.status/golem-7.json' ] && [ ! -e '$sb/.worktrees/.status/issue-7.json' ]" \
        "control: no status cache file exists, so only tmux can answer"
    _rt_owner_of "$sb" 7
    assert_equals "orch-real" "$RT_OWNER" "golem-owner.sh of 7 reads the owner from real tmux"
    _rt_tmux "$sb" kill-server >/dev/null 2>&1 || true
}

# Exactness: the trailing colon must not cost the `=` its exact match. With only
# golem-1409 alive and stamped, `of 14` is `unknown`, never 1409's owner.
test_owner_real_tmux_exact_match_not_prefix() {
    local sb
    _rt_need_tmux || return 0
    new_sandbox sb
    command mkdir -p "$sb/.tmux"
    command chmod 700 "$sb/.tmux"
    _rt_tmux "$sb" new-session -d -s "$(sb_session "$sb" 1409)" sleep 60
    _rt_tmux "$sb" set-option -t "=$(sb_session "$sb" 1409):" @golem_orchestrator orch-1409
    _rt_owner_of "$sb" 1409
    assert_equals "orch-1409" "$RT_OWNER" "control: of 1409 reads its own owner"
    _rt_owner_of "$sb" 14
    assert_equals "unknown" "$RT_OWNER" "of 14 does not prefix-match a live golem-1409"
    _rt_tmux "$sb" kill-server >/dev/null 2>&1 || true
}

# The stub contract: real tmux rejects `-t =name` (no colon) for a pane-target
# command, which is exactly what the stubs now mirror. Pins the premise, so a
# future tmux that accepts it shows up here rather than as a silent stub drift.
test_owner_real_tmux_rejects_colonless_exact_target() {
    local sb rc=0
    _rt_need_tmux || return 0
    new_sandbox sb
    command mkdir -p "$sb/.tmux"
    command chmod 700 "$sb/.tmux"
    _rt_tmux "$sb" new-session -d -s golem-5 sleep 60
    _rt_tmux "$sb" set-option -t =golem-5 @golem_probe x >/dev/null 2>&1 || rc=$?
    assert_true "[ $rc -ne 0 ]" "real tmux rejects set-option -t =golem-5 (pane target needs the colon)"
    rc=0
    _rt_tmux "$sb" set-option -t =golem-5: @golem_probe y >/dev/null 2>&1 || rc=$?
    assert_exit 0 "$rc" "control: set-option -t =golem-5: is accepted"
    _rt_tmux "$sb" kill-server >/dev/null 2>&1 || true
}

# The `print` runbook line, pasted and run against a real server: its chained
# `&& tmux set-option -t =golem-N: …` stamps must land, or (with `&&`) the
# chain's own exit status is the failure. Only a real tmux can show that; the
# stub case in 10-launch.sh proves the chain runs, not that tmux accepts it.
test_owner_real_tmux_print_line_stamps() {
    local sb line rc=0 opt
    _rt_need_tmux || return 0
    new_sandbox sb
    command mkdir -p "$sb/bin" "$sb/.tmux" "$sb/.worktrees/issue-9"
    command chmod 700 "$sb/.tmux"
    command printf '#!/bin/sh\nexec sleep 60\n' >"$sb/bin/claude" # lint-allow-path: shebang in generated fixture-script data
    command chmod +x "$sb/bin/claude"
    GOLEM_ORCHESTRATOR=orch-print run_in "$sb" "$LAUNCH" print 9
    assert_exit 0 "$RUN_RC" "print 9 exits 0"
    line="$(command printf '%s\n' "$RUN_OUT" | command grep '^tmux new-session' || true)"
    assert_contains "$line" "&& tmux set-option -t '=$(sb_session "$sb" 9):' @golem_orchestrator" \
        "control: the printed line chains the owner stamp"
    (cd "$sb" && /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$sb/.tmux" PATH="$sb/bin:$PATH" \
        sh -c "$line") >/dev/null 2>&1 || rc=$?
    assert_exit 0 "$rc" "the pasted line, stamps included, exits 0 on a real tmux"
    opt="$(_rt_tmux "$sb" show-options -qv -t "=$(sb_session "$sb" 9):" @golem_orchestrator 2>/dev/null || true)"
    assert_equals "orch-print" "$opt" "the pasted line stamped @golem_orchestrator"
    _rt_owner_of "$sb" 9
    assert_equals "orch-print" "$RT_OWNER" "golem-owner.sh of 9 reads the pasted line's owner"
    _rt_tmux "$sb" kill-server >/dev/null 2>&1 || true
}
