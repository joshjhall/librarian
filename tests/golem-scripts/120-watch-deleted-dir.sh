# shellcheck shell=bash
# The long-running golem watches when their start directory disappears (#1671).
#
# git answers nothing in a deleted cwd, so a watch started from a golem's worktree
# listed no sessions after that worktree's teardown, and reported an empty fleet.
#
# Sourced by tests/validate-golem-scripts.sh, which defines the path consts and
# sources tests/lib/golem-sandbox.sh BEFORE this file.

# _ddw_run <start|repo> <script> [args...] — run a watch from worktree issue-8 for
# two sweeps. Between them the stub `sleep` deletes that worktree (start) or the
# whole repo, and gives golem-7 something new to report: a feed gate, and the pane
# in $DDW_PANE2. Stubs live outside the repo. Sets DDW_OUT to STDOUT alone, with
# `[poll2]` between the sweeps.
_ddw_run() {
    local what="$1" script="$2" sb stub gone
    shift 2
    # The stub sleep runs `rm -rf` on a path under $sb, so a failed sandbox must stop
    # here: an empty $sb would resolve to the current directory, the real checkout.
    new_sandbox sb || return 1
    [ -n "$sb" ] && sb="$(cd "$sb" && command pwd -P)" || return 1
    [ "$sb" != "$(cd "$REPO_ROOT" && command pwd -P)" ] || return 1
    stub="$(command mktemp -d "$WORKDIR/ddw.XXXXXX")" || return 1
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" worktree add -q "$sb/.worktrees/issue-7" -b feature/issue-7 2>/dev/null
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" worktree add -q "$sb/.worktrees/issue-8" -b feature/issue-8 2>/dev/null
    # Past planning, so golem-7's plan-mode footer is drift.
    command mkdir -p "$sb/.worktrees/issue-7/.claude/memory/tmp"
    command printf '{"phase":"implement"}\n' >"$sb/.worktrees/issue-7/.claude/memory/tmp/next-issue-7.json"
    gone="$sb/.worktrees/issue-8"
    [ "$what" = start ] || gone="$sb"
    command printf '%s\n' "$DDW_PANE1" >"$stub/pane"
    command printf '%s\n' "$DDW_PANE2" >"$stub/pane2"
    command cat >"$stub/tmux" <<EOF
#!/usr/bin/env bash
case "\$1" in
    ls) printf '%s: 1 windows\n' '$(sb_session "$sb" 7)' ;;
    has-session) case "\$*" in *'$(sb_session "$sb" 7)'*) exit 0 ;; *) exit 1 ;; esac ;;
    capture-pane) command cat "$stub/pane" ;;
    show-options) exit 1 ;;
esac
exit 0
EOF
    command cat >"$stub/sleep" <<EOF
#!/usr/bin/env bash
if [ -e "$stub/slept" ]; then
    kill -TERM "\$PPID"
    exit 0
fi
: >"$stub/slept"
command rm -rf "$gone"
command mv "$stub/pane2" "$stub/pane"
if [ -d "$sb/.worktrees/.status" ]; then
    printf '{"ts":"%s","golem":"golem-7","event":"gate","message":"new feed gate"}\n' \
        "\$(date -u +%FT%TZ)" >>"$sb/.worktrees/.status/feed.jsonl"
fi
printf '[poll2]\n'
EOF
    command chmod +x "$stub/tmux" "$stub/sleep"
    # bounded_run is only the backstop: the stub sleep ends the watch. It stays outside
    # the stubbed PATH because its own watchdog sleeps too.
    DDW_OUT="$(cd "$sb/.worktrees/issue-8" && . "$REPO_ROOT/bin/bounded-run.sh" &&
        bounded_run 30 /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV -uGOLEM_ORCHESTRATOR -uCLAUDE_CODE_SESSION_ID \
            HOME="$stub" PATH="$stub:$PATH" TMUX= GOLEM_PLUGIN_PROBE="$stub/no-plugin-probe" \
            GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status GOLEM_BASE_REF=HEAD \
            "$REAL_BASH" "$SCRIPTS/$script" "$@" 2>/dev/null || true)"
    assert_contains "$DDW_OUT" "[poll2]" "$what: $script $*: control: it reached the second sweep"
    assert_true "[ ! -e '$gone' ]" "$what: $script $*: control: the directory is gone"
    return 0 # non-zero means the setup failed, not that a control did
}

# The watches, one per line: script and arguments, then what the second sweep must
# say about golem-7 when only the start directory is gone. (A checkpoint sweep that
# still sees the same fleet collapses to one "no change" line.)
_DDW_TABLE='golem-mode-check.sh --watch --interval 1|golem-7 — DRIFT
golem-gate-watch.sh --stream|new feed gate
golem-gate-watch.sh --stream-panes|plan gate
golem-gate-watch.sh --stream-liveness|golem-7
golem-status.sh --watch --interval 1|golem-7
golem-status.sh --checkpoint --watch --interval 1|no change since'

# _ddw_each <start|repo> <check-fn> — run every row, passing the second sweep's
# stdout, the expected text and a label to <check-fn>.
_ddw_each() {
    local row cmd DDW_OUT DDW_PANE1 DDW_PANE2
    while IFS= read -r row <&3; do
        cmd="${row%%|*}"
        DDW_PANE1='esc to interrupt'
        case "$cmd" in
            *mode-check*) DDW_PANE2="$(command printf '> \n  \342\217\270 plan mode on (shift+tab to cycle)')" ;;
            *) DDW_PANE2='Would you like to proceed?' ;;
        esac
        # shellcheck disable=SC2086 # a script name plus its arguments
        if ! _ddw_run "$1" $cmd; then
            # Do not fall through: DDW_OUT still holds the previous row's output.
            assert_true false "$1: $cmd: sandbox setup failed"
            continue
        fi
        "$2" "${DDW_OUT#*"[poll2]"}" "${row#*|}" "$cmd"
    done 3<<<"$_DDW_TABLE"
}

_ddw_still_sees() {
    assert_contains "$1" "$2" "$3: the next sweep still sees golem-7"
    assert_not_contains "$1" "cannot list" "$3: and does not call itself blind"
}

_ddw_says_blind() {
    assert_contains "$(command tr '[:upper:]' '[:lower:]' <<<"$1")" "cannot list golem sessions" \
        "$3: stdout says it could not look"
    assert_not_contains "$1" "No live golem" "$3: it does not claim there are no sessions"
    assert_not_contains "$1" "No active golems" "$3: it does not claim an empty fleet"
}

test_watch_survives_its_start_dir() { _ddw_each start _ddw_still_sees; }
test_watch_says_when_the_repo_is_gone() { _ddw_each repo _ddw_says_blind; }

# One-shot, the exit status is what a caller reads: 2 is "could not look", never the 0
# of a healthy fleet. Outside a repo the script stops earlier, also at 2, so reaching
# this one needs a root that resolves at startup and a listing that fails after it:
# a copy of the scripts whose golem_list_sessions fails.
test_mode_check_once_exits_2_when_it_cannot_list() {
    local sb copy listing rc out
    new_sandbox sb || return 1
    copy="$(command mktemp -d "$WORKDIR/ddw.XXXXXX")" || return 1
    command cp -R "$SCRIPTS" "$copy/scripts"
    plant_tmux_stub "$copy"
    for listing in works fails; do
        [ "$listing" = works ] ||
            command printf 'golem_list_sessions() { return 1; }\n' >>"$copy/scripts/golem-owner.sh"
        rc=0
        out="$(cd "$sb" && /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV -uGOLEM_ORCHESTRATOR -uCLAUDE_CODE_SESSION_ID \
            HOME="$copy" PATH="$copy/bin:$PATH" TMUX= TMUX_STUB_LOG="$copy/tmux.log" \
            GOLEM_PLUGIN_PROBE="$copy/no-plugin-probe" \
            GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
            "$REAL_BASH" "$copy/scripts/golem-mode-check.sh" 2>/dev/null)" || rc=$?
        if [ "$listing" = works ]; then
            assert_exit 0 "$rc" "control: an empty fleet exits 0"
            assert_contains "$out" "No live golem" "control: and says so"
            continue
        fi
        assert_exit 2 "$rc" "a failed listing exits 2"
        assert_contains "$out" "CANNOT LIST golem sessions" "stdout says it could not look"
        assert_not_contains "$out" "No live golem" "it does not claim there are no sessions"
    done
}

# The same for the owner CLI, which reads the list through a pipe: the failure must
# survive it. config.sh is what golem-owner.sh sources, so the override goes there.
test_owner_list_exits_2_when_it_cannot_list() {
    local sb copy listing want rc
    new_sandbox sb || return 1
    copy="$(command mktemp -d "$WORKDIR/ddw.XXXXXX")" || return 1
    command cp -R "$SCRIPTS" "$copy/scripts"
    for listing in works:0 fails:2; do
        want="${listing#*:}"
        [ "$want" = 0 ] || command printf 'golem_list_sessions() { return 1; }\n' >>"$copy/scripts/config.sh"
        plant_tmux_stub "$copy"
        rc=0
        (cd "$sb" && /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV -uGOLEM_ORCHESTRATOR -uCLAUDE_CODE_SESSION_ID \
            HOME="$copy" PATH="$copy/bin:$PATH" TMUX= TMUX_STUB_LOG="$copy/tmux.log" \
            "$REAL_BASH" "$copy/scripts/golem-owner.sh" list >/dev/null 2>&1) || rc=$?
        assert_exit "$want" "$rc" "list exits $want when the listing ${listing%:*}"
    done
}

test_enter_root_moves_only_within_the_same_repo() {
    local sb out
    new_sandbox sb || return 1
    sb="$(cd "$sb" && command pwd -P)"
    command mkdir -p "$sb/deep"
    out="$(cd "$sb/deep" && . "$CONFIG" && golem_enter_root && command pwd -P)"
    assert_equals "$sb" "$out" "a subdirectory moves to the root"
}

# In a submodule the root is the superproject, whose sessions and keys are not this
# repo's, so moving there would change what the watch sees. A test of its own, because
# its skip would hide a failure asserted before it.
test_enter_root_stays_put_in_a_submodule() {
    local sb sub out
    new_sandbox sb || return 1
    sb="$(cd "$sb" && command pwd -P)"
    new_sandbox sub || return 1
    if ! /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" -c protocol.file.allow=always \
        submodule add -q "$sub" mod 2>/dev/null; then
        skip_test "git submodule add unavailable"
        return
    fi
    out="$(cd "$sb/mod" && . "$CONFIG" && repo_root)"
    assert_equals "$sb" "$out" "control: the submodule's root is the superproject"
    out="$(cd "$sb/mod" && . "$CONFIG" && golem_enter_root && command pwd -P)"
    assert_equals "$sb/mod" "$out" "a submodule stays put"
}

# Under safe.bareRepository=explicit git reads a bare repo from its linked worktree
# but not from the bare root, so moving there would blind the watch.
test_enter_root_stays_out_of_an_unreadable_bare_root() {
    local seed w out
    new_sandbox seed || return 1
    w="$(command mktemp -d "$WORKDIR/ddw.XXXXXX")" || return 1
    w="$(cd "$w" && command pwd -P)" || return 1
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git clone -q --bare "$seed" "$w/a.git" || return 1
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "$w/a.git" worktree add -q "$w/wt" -b wt 2>/dev/null || return 1
    out="$(cd "$w/wt" && export HOME="$w" && . "$CONFIG" && golem_enter_root && command pwd -P)"
    assert_equals "$w/a.git" "$out" "control: a readable bare root is moved to"
    command printf '[safe]\n\tbareRepository = explicit\n' >"$w/.gitconfig"
    out="$(cd "$w/wt" && export HOME="$w" && . "$CONFIG" && golem_enter_root && command pwd -P)"
    assert_equals "$w/wt" "$out" "an unreadable bare root is not"
}

test_owner_list_sessions_reports_a_failed_listing() {
    local sb dir rc
    new_sandbox sb || return 1
    command mkdir -p "$sb/bin" "$WORKDIR/ddw-norepo"
    command printf '#!/usr/bin/env bash\nexit 1\n' >"$sb/bin/tmux" # no server running
    command chmod +x "$sb/bin/tmux"
    for dir in "0:$sb" "1:$WORKDIR/ddw-norepo"; do
        rc=0
        (cd "${dir#*:}" && PATH="$sb/bin:$PATH" && . "$CONFIG" && . "$SCRIPTS/golem-owner.sh" &&
            owner_list_sessions) >/dev/null 2>&1 || rc=$?
        assert_equals "${dir%%:*}" "$rc" "owner_list_sessions in ${dir#*:}"
    done
}
