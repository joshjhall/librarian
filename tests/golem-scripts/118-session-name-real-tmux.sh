# shellcheck shell=bash
# Repo-scoped golem tmux session names against a REAL tmux (#1357).
#
# tmux sessions are global to the server; issue numbers are unique only per
# repo. Named `golem-N`, two repos' golem #7 collided: the second launch failed
# `duplicate session`, and `worktree-rm.sh 7` in one repo killed the OTHER
# repo's live golem, because its kill is unconditional (#486). The session is now
# `golem-<repo-key>-N` (config.sh golem_session_name), and a legacy `golem-N`
# is killed only once golem_session_owned proves it is this worktree's.
#
# These cases share ONE private server between two sandbox repos, the shape the
# bug needs, so name resolution and ownership are real tmux's, not a stub's.
# The decoy case's premise is checked inside it: the decoy is alive and
# addressable right before teardown, so its survival is not a dead-target pass.
#
# Isolation and the tmux-absent policy (skip on a dev box, FAIL under CI) are
# 116-owner-real-tmux.sh's: this fragment reuses _rt_need_tmux, _rt_tmux and
# _rt_launch_real, which are sourced before this file.
#
# Sourced by tests/validate-golem-scripts.sh after tests/lib/golem-sandbox.sh.
# This fragment only DEFINES tests.

# _sn_alive <server-dir> <session> — 0 when <session> exists exactly.
_sn_alive() {
    /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$1" tmux has-session -t "=$2" 2>/dev/null
}

# _sn_rm <sandbox> <server-dir> <N> — worktree-rm.sh N against the real tmux on
# <server-dir>, as a human (no orchestrator identity), so the #1360 owner guard
# allows it and only the #1357 session ownership decides the kill. Sets
# RUN_RC / RUN_OUT.
_sn_rm() {
    local sb="$1" srv="$2" n="$3"
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            -uBASH_ENV -uCLAUDE_CODE_SESSION_ID -uGOLEM_ORCHESTRATOR -uGOLEM_ID \
            HOME="$sb" \
            TMUX= TMUX_TMPDIR="$srv" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_BASE_REF=HEAD \
            GOLEM_WORKTREE_LOCAL_FILES="" \
            GOLEM_CARGO_CACHE_DIR="$sb/no-cargo-cache" \
            GOLEM_UV_CACHE_DIR="$sb/no-uv-cache" \
            "$REAL_BASH" "$WT_RM" "$n" 2>&1)" || RUN_RC=$?
}

# _sn_session_cli <sandbox> <server-dir> <N> — `golem-launch.sh session N`.
_sn_session_cli() {
    (cd "$1" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
            TMUX= TMUX_TMPDIR="$2" \
            GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
            "$REAL_BASH" "$LAUNCH" session "$3" 2>&1)
}

# _sn_server <sandbox> — a private server dir for one case, made and locked down.
_sn_server() {
    command mkdir -p "$1/.tmux"
    command chmod 700 "$1/.tmux"
}

# AC1: two repos each launch golem #7 on ONE server, concurrently.
test_session_real_tmux_two_repos_same_issue() {
    local a b srv sa sb_
    _rt_need_tmux || return 0
    new_sandbox a
    new_sandbox b
    _sn_server "$a"
    srv="$a/.tmux"
    sa="$(sb_session "$a" 7)"
    sb_="$(sb_session "$b" 7)"
    assert_true "[ '$sa' != '$sb_' ]" "two repos derive different session names for #7 ($sa vs $sb_)"
    _rt_launch_real "$a" 7 "$srv"
    assert_exit 0 "$RUN_RC" "repo A launches golem #7"
    _rt_launch_real "$b" 7 "$srv"
    assert_exit 0 "$RUN_RC" "repo B launches its own golem #7 while A's is alive"
    assert_not_contains "$RUN_OUT" "duplicate session" "no tmux name collision"
    assert_true "_sn_alive '$srv' '$sa'" "repo A's golem #7 is alive"
    assert_true "_sn_alive '$srv' '$sb_'" "repo B's golem #7 is alive alongside it"
    assert_equals "$sa" "$(_sn_session_cli "$a" "$srv" 7)" "session 7 in repo A names A's session"
    assert_equals "$sb_" "$(_sn_session_cli "$b" "$srv" 7)" "session 7 in repo B names B's session"
    _rt_tmux "$a" kill-server >/dev/null 2>&1 || true
}

# AC2: a decoy legacy `golem-7` from ANOTHER directory survives `worktree-rm 7`,
# loudly. This is the #1357 kill: before the fix it died unconditionally.
test_session_real_tmux_decoy_legacy_survives_teardown() {
    local sb other srv
    _rt_need_tmux || return 0
    new_sandbox sb
    new_sandbox other
    _sn_server "$sb"
    srv="$sb/.tmux"
    run_in "$sb" "$WT_NEW" 7
    assert_exit 0 "$RUN_RC" "worktree-new seeds the worktree to reap"
    _rt_tmux "$sb" new-session -d -s golem-7 -c "$other" sleep 60
    assert_true "_sn_alive '$srv' golem-7" "control: the decoy is alive right before teardown"
    _sn_rm "$sb" "$srv" 7
    assert_exit 0 "$RUN_RC" "worktree-rm still exits 0"
    assert_true "_sn_alive '$srv' golem-7" "the other repo's legacy golem-7 survives teardown"
    assert_contains "$RUN_OUT" "WARNING: not killing legacy tmux session golem-7" \
        "the refusal is loud, not a silent skip"
    assert_not_contains "$RUN_OUT" "killed tmux session golem-7" "teardown does not report killing the decoy"
    assert_true "[ ! -d '$sb/.worktrees/issue-7' ]" "control: the worktree itself was still removed"
    assert_equals "$(sb_session "$sb" 7)" "$(_sn_session_cli "$sb" "$srv" 7)" \
        "session 7 never resolves to the other repo's legacy golem-7"
    _rt_tmux "$sb" kill-server >/dev/null 2>&1 || true
}

# The transition window: a legacy `golem-7` that IS this worktree's (its session
# path is the worktree) is recognised, refused as a second launch, and killed.
test_session_real_tmux_owned_legacy_is_recognised_and_killed() {
    local sb srv wt
    _rt_need_tmux || return 0
    new_sandbox sb
    _sn_server "$sb"
    srv="$sb/.tmux"
    run_in "$sb" "$WT_NEW" 7
    assert_exit 0 "$RUN_RC" "worktree-new seeds the worktree to reap"
    wt="$sb/.worktrees/issue-7"
    _rt_tmux "$sb" new-session -d -s golem-7 -c "$wt" sleep 60
    assert_equals "golem-7" "$(_sn_session_cli "$sb" "$srv" 7)" \
        "session 7 resolves to this worktree's own legacy session"
    _rt_launch_real "$sb" 7 "$srv"
    assert_exit 2 "$RUN_RC" "a second launch beside the live legacy golem is refused"
    assert_contains "$RUN_OUT" "legacy tmux session golem-7 (#1357); attach to it with golem-attach.sh 7, or let it finish" \
        "the refusal names the legacy session and how to reach it"
    assert_no_lossy_advice "$RUN_OUT" "a legacy session"
    assert_true "! _sn_alive '$srv' '$(sb_session "$sb" 7)'" "the refused launch started no scoped session"
    _sn_rm "$sb" "$srv" 7
    assert_exit 0 "$RUN_RC" "worktree-rm exits 0"
    assert_contains "$RUN_OUT" "killed tmux session golem-7" "teardown reports the owned legacy kill"
    assert_true "! _sn_alive '$srv' golem-7" "this worktree's legacy golem-7 is killed"
    _rt_tmux "$sb" kill-server >/dev/null 2>&1 || true
}

# The scoped session is torn down by its own repo, and only its own: repo B's
# same-numbered golem keeps running through repo A's teardown.
test_session_real_tmux_teardown_kills_only_own_scoped_session() {
    local a b srv sa sb_
    _rt_need_tmux || return 0
    new_sandbox a
    new_sandbox b
    _sn_server "$a"
    srv="$a/.tmux"
    run_in "$a" "$WT_NEW" 7
    assert_exit 0 "$RUN_RC" "repo A seeds its worktree"
    _rt_launch_real "$a" 7 "$srv"
    assert_exit 0 "$RUN_RC" "repo A launches golem #7"
    _rt_launch_real "$b" 7 "$srv"
    assert_exit 0 "$RUN_RC" "repo B launches golem #7"
    sa="$(sb_session "$a" 7)"
    sb_="$(sb_session "$b" 7)"
    _sn_rm "$a" "$srv" 7
    assert_exit 0 "$RUN_RC" "repo A's teardown exits 0"
    assert_contains "$RUN_OUT" "killed tmux session $sa" "repo A's teardown kills its own session"
    assert_true "! _sn_alive '$srv' '$sa'" "repo A's golem #7 is gone"
    assert_true "_sn_alive '$srv' '$sb_'" "repo B's golem #7 survives repo A's teardown"
    _rt_tmux "$a" kill-server >/dev/null 2>&1 || true
}

# _sn_pane_dir <sandbox> <session> <want> — the pane's directory, polled (bounded)
# until it is <want>, since tmux reports it only once the child has started.
_sn_pane_dir() {
    local got="" i=0
    while [ "$i" -lt 30 ]; do
        got="$(_rt_tmux "$1" display-message -p -t "=$2:" '#{pane_current_path}' 2>/dev/null || true)"
        [ "$got" = "$3" ] && break
        command sleep 0.1
        i=$((i + 1))
    done
    command printf '%s' "$got"
}

# A `#` in the repo path must not send the golem to another directory (#1893). tmux
# opens $HOME when the expanded directory does not exist, so this needs a real one.
# `#[` is its own repo: there tmux leaves the run alone, and doubling it would break.
# No `:` in a name: it would split the stub dir on PATH and start the real claude.
test_session_real_tmux_hash_in_repo_path_opens_worktree() {
    local sb name repo want sess line
    _rt_need_tmux || return 0
    new_sandbox sb
    _sn_server "$sb"
    for name in 'a#Sb' 'a#{pid}b' 'a##b' 'a#[b##[c'; do
        repo="$sb/$name"
        want="$repo/.worktrees/issue-7"
        command mkdir -p "$repo"
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${repo:?}" init -q 2>/dev/null || return 1
        sess="$(sb_session "$repo" 7)"

        _rt_launch_real "$repo" 7 "$sb/.tmux"
        assert_exit 0 "$RUN_RC" "launch dispatches in $name"
        assert_equals "$want" "$(_sn_pane_dir "$sb" "$sess" "$want")" "launch opens the worktree in $name"
        _rt_tmux "$sb" kill-session -t "=$sess" >/dev/null 2>&1 || true
        # Otherwise the pasted line fails as a duplicate and the check below reads this one.
        assert_true "! _sn_alive '$sb/.tmux' '$sess'" "control: launch's session is gone in $name"

        run_in "$repo" "$LAUNCH" print 7
        line="$(command printf '%s\n' "$RUN_OUT" | command grep '^tmux new-session')"
        /usr/bin/env -uBASH_ENV TMUX= TMUX_TMPDIR="$sb/.tmux" PATH="$repo/bin:$PATH" \
            sh -c "$line" >/dev/null 2>&1 || true
        assert_equals "$want" "$(_sn_pane_dir "$sb" "$sess" "$want")" "the pasted line opens the worktree in $name"
        _rt_tmux "$sb" kill-session -t "=$sess" >/dev/null 2>&1 || true
    done
    _rt_tmux "$sb" kill-server >/dev/null 2>&1 || true
}
