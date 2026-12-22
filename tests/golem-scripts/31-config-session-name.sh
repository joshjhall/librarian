# shellcheck shell=bash
# config.sh golem tmux session names (#1357) — golem helper-script tests.
#
# Pins the SHAPE of golem_session_name (repo-scoped, tmux-safe, deterministic)
# and the decisions of golem_session_owned / golem_session_for /
# golem_list_sessions against a scriptable tmux stub. The real-server behaviour
# (two repos on one server, the decoy teardown) is 118-session-name-real-tmux.sh.
#
# Sourced by tests/validate-golem-scripts.sh, which defines CONFIG and sources
# tests/lib/golem-sandbox.sh BEFORE this file. This fragment only DEFINES tests.

# _sn_cfg <cmd...> — run a config.sh function in a clean subshell.
_sn_cfg() {
    (
        # shellcheck source=plugins/workflow/scripts/config.sh
        . "$CONFIG"
        "$@"
    )
}

# _sn_stub <sandbox> — a tmux stub under <sandbox>/bin answering from files:
#   ls.txt       what `ls` prints
#   live.txt     one session name per line that `has-session` reports alive
#   sp-<name>    #{session_path} for <name>; pp-<name> #{pane_current_path};
#   sd-<name>    @golem_status_dir. A missing file prints nothing.
_sn_stub() {
    local sb="$1"
    command mkdir -p "$sb/bin"
    command printf '#!/usr/bin/env bash\nD=%s\n' "'$sb'" >"$sb/bin/tmux"
    command cat >>"$sb/bin/tmux" <<'EOF'
t=""
prev=""
for a in "$@"; do
    [ "$prev" = -t ] && { t="${a#=}"; t="${t%:}"; }
    prev="$a"
done
case "$1" in
    ls) cat "$D/ls.txt" 2>/dev/null ;;
    has-session) grep -qx -- "$t" "$D/live.txt" 2>/dev/null || exit 1 ;;
    display-message)
        case "$*" in
            *session_path*) cat "$D/sp-$t" 2>/dev/null ;;
            *pane_current_path*) cat "$D/pp-$t" 2>/dev/null ;;
        esac
        ;;
    show-options) cat "$D/sd-$t" 2>/dev/null ;;
esac
exit 0
EOF
    command chmod +x "$sb/bin/tmux"
}

# _sn_cfg_in <sandbox> <cmd...> — a config.sh function run from inside the
# sandbox repo with its stub tmux first on PATH.
_sn_cfg_in() {
    local sb="$1"
    shift
    (cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV PATH="$sb/bin:$PATH" \
            GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
            "$REAL_BASH" -c '. "$1"; shift; "$@"' _ "$CONFIG" "$@")
}

test_config_session_name_shape() {
    local n1 n2 n3
    n1="$(_sn_cfg golem_session_name 7 /srv/repos/my-repo)"
    n2="$(_sn_cfg golem_session_name 7 /srv/repos/my-repo)"
    assert_equals "$n1" "$n2" "the name is deterministic for one root"
    assert_true "[[ '$n1' =~ ^golem-my-repo-[0-9]+-7\$ ]]" \
        "shape is golem-<basename>-<hash>-<N> ($n1)"
    n3="$(_sn_cfg golem_session_name 7 /srv/repos/my-repo/)"
    assert_equals "$n1" "$n3" "a trailing slash on the root does not change the name"
    assert_true "[ '$n1' != '$(_sn_cfg golem_session_name 8 /srv/repos/my-repo)' ]" "N is part of the name"
    assert_true "[ '$n1' != 'golem-7' ]" "the name is not the bare legacy golem-N"
}

# golem_repo_id (#1467) is the ONE key: the session name embeds it verbatim and
# golem-launch.sh stamps it as GOLEM_REPO, so an event's `repo` names its session.
test_config_repo_id_is_the_session_key() {
    local id
    id="$(_sn_cfg golem_repo_id /srv/repos/my.repo)"
    assert_true "[[ '$id' =~ ^my_repo-[0-9]+\$ ]]" "shape is <sanitized basename>-<hash> ($id)"
    assert_equals "golem-$id-7" "$(_sn_cfg golem_session_name 7 /srv/repos/my.repo)" \
        "golem_session_name is golem-<golem_repo_id>-N"
    assert_equals "$id" "$(_sn_cfg golem_repo_id /srv/repos/my.repo/)" "a trailing slash does not change the key"
    assert_true "[ '$id' != '$(_sn_cfg golem_repo_id /srv/other/my.repo)' ]" \
        "two roots sharing a basename get distinct keys"
}

# Two clones sharing a basename (the multi-host-checkout shape) still differ.
test_config_session_name_same_basename_distinct() {
    local a b
    a="$(_sn_cfg golem_session_name 16 /home/x/work/app)"
    b="$(_sn_cfg golem_session_name 16 /home/x/other/app)"
    assert_true "[ '$a' != '$b' ]" "same basename, different roots → different sessions ($a vs $b)"
}

# tmux rewrites `.` and `:` in a session name, so the constructor must not emit
# them: the name it prints would not be the name tmux created.
test_config_session_name_sanitized_for_tmux() {
    local n
    n="$(_sn_cfg golem_session_name 7 '/srv/my.repo:v2 x')"
    assert_not_contains "$n" "." "no dot in the session name ($n)"
    assert_not_contains "$n" ":" "no colon in the session name ($n)"
    assert_not_contains "$n" " " "no space in the session name ($n)"
    assert_true "[[ '$n' =~ ^golem-my_repo_v2_x-[0-9]+-7\$ ]]" \
        "unsafe bytes become underscores ($n)"
    assert_true "! _sn_cfg golem_session_name '' /srv/r >/dev/null" "an empty N is refused, not named"
}

# A sandbox-derived name equals what the scripts compute from inside it.
test_config_session_name_defaults_to_repo_root() {
    local sb
    new_sandbox sb
    assert_equals "$(_sn_cfg golem_session_name 7 "$sb")" "$(sb_session "$sb" 7)" \
        "with no root argument the name is repo_root's"
}

# golem_session_owned: 0 owned by path or by stamp, 1 foreign, 2 unreadable.
test_config_session_owned_decisions() {
    local sb wt rc
    new_sandbox sb
    _sn_stub "$sb"
    wt="$sb/.worktrees/issue-7"
    command printf '%s\n' "$wt" >"$sb/sp-golem-7"
    rc=0
    _sn_cfg_in "$sb" golem_session_owned golem-7 "$wt" "$sb" || rc=$?
    assert_exit 0 "$rc" "a session whose path is the worktree is owned"
    command printf '%s\n' "/elsewhere/repo/.worktrees/issue-7" >"$sb/sp-golem-7"
    command printf '%s\n' "/elsewhere/repo/.worktrees/issue-7/src" >"$sb/pp-golem-7"
    rc=0
    _sn_cfg_in "$sb" golem_session_owned golem-7 "$wt" "$sb" || rc=$?
    assert_exit 1 "$rc" "a session pointing at another repo is foreign"
    command printf '%s\n' "$wt-old" >"$sb/sp-golem-7"
    rc=0
    _sn_cfg_in "$sb" golem_session_owned golem-7 "$wt" "$sb" || rc=$?
    assert_exit 1 "$rc" "a sibling path sharing the prefix (issue-7-old) is not under issue-7"
    command printf '%s\n' "$sb/.worktrees/.status" >"$sb/sd-golem-7"
    rc=0
    _sn_cfg_in "$sb" golem_session_owned golem-7 "$wt" "$sb" || rc=$?
    assert_exit 0 "$rc" "this repo's @golem_status_dir stamp proves ownership"
    command rm -f "$sb/sp-golem-7" "$sb/pp-golem-7"
    rc=0
    _sn_cfg_in "$sb" golem_session_owned golem-7 "$wt" "$sb" || rc=$?
    assert_exit 0 "$rc" "the stamp alone proves ownership when no path reads"
    command printf '%s\n' "$sb/peer-status" >"$sb/sd-golem-7"
    rc=0
    _sn_cfg_in "$sb" golem_session_owned golem-7 "$wt" "$sb" || rc=$?
    assert_exit 2 "$rc" "another status-dir stamp with no path is inconclusive, not foreign (#1360 peers)"
    command rm -f "$sb/sd-golem-7"
    rc=0
    _sn_cfg_in "$sb" golem_session_owned golem-7 "$wt" "$sb" || rc=$?
    assert_exit 2 "$rc" "nothing readable is unreadable, never owned"
    command printf '%s\n' "$wt" >"$sb/sp-golem-7"
    rc=0
    _sn_cfg_in "$sb" golem_session_owned golem-7 .worktrees/issue-7 "$sb" || rc=$?
    assert_exit 0 "$rc" "a root-relative worktree resolves against the root"
}

# golem_session_for: scoped when live; an OWNED live legacy name; never another
# repo's legacy name.
test_config_session_for_resolution() {
    local sb scoped
    new_sandbox sb
    _sn_stub "$sb"
    scoped="$(sb_session "$sb" 7)"
    assert_equals "$scoped" "$(_sn_cfg_in "$sb" golem_session_for 7)" "nothing live → the scoped name"
    command printf '%s\n' golem-7 >"$sb/live.txt"
    command printf '%s\n' /elsewhere/.worktrees/issue-7 >"$sb/sp-golem-7"
    assert_equals "$scoped" "$(_sn_cfg_in "$sb" golem_session_for golem-7)" \
        "a foreign live legacy golem-7 is never returned"
    command printf '%s\n' "$sb/.worktrees/issue-7" >"$sb/sp-golem-7"
    assert_equals "golem-7" "$(_sn_cfg_in "$sb" golem_session_for golem-7)" \
        "an owned live legacy golem-7 is returned in the transition window"
    command printf '%s\n%s\n' golem-7 "$scoped" >"$sb/live.txt"
    assert_equals "$scoped" "$(_sn_cfg_in "$sb" golem_session_for 7)" "a live scoped name wins over legacy"
}

# golem_list_sessions: this repo's scoped ids, owned legacy ids, nothing else.
test_config_list_sessions_this_repo_only() {
    local sb pfx out
    new_sandbox sb
    _sn_stub "$sb"
    pfx="$(sb_session "$sb" 0)"
    pfx="${pfx%0}"
    command printf '%s\n' \
        "${pfx}3: 1 windows" \
        "${pfx}3: 1 windows" \
        "${pfx}x: 1 windows" \
        "golem-other_repo-123-3: 1 windows" \
        "golem-4: 1 windows" \
        "golem-5: 1 windows" \
        "unrelated: 1 windows" >"$sb/ls.txt"
    command printf '%s\n' "$sb/.worktrees/issue-4" >"$sb/sp-golem-4"
    command printf '%s\n' /elsewhere/.worktrees/issue-5 >"$sb/sp-golem-5"
    out="$(_sn_cfg_in "$sb" golem_list_sessions)"
    assert_equals "golem-3
golem-4" "$out" "lists this repo's scoped #3 once and owned legacy #4; not #5, not other repos"
}

# Outside any repo the root is unresolvable: every session helper fails loudly
# (non-zero) instead of returning a name or an empty "no golems" list.
test_config_session_helpers_fail_without_root() {
    local tmp out err rc fn
    tmp="$(command mktemp -d "$WORKDIR/no-root.XXXXXX")" || return 1
    # A no-op tmux: golem_list_sessions returns early when tmux is absent.
    command printf '#!/usr/bin/env sh\nexit 0\n' >"$tmp/tmux" && command chmod +x "$tmp/tmux"
    for fn in golem_list_sessions "golem_session_for 3" "golem_session_name 3" golem_repo_id; do
        rc=0
        # shellcheck disable=SC2086 # $fn is a function name plus its argument
        out="$(cd "$tmp" && /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV PATH="$tmp:$PATH" \
            GIT_CEILING_DIRECTORIES="$tmp" "$REAL_BASH" -c '. "$1"; shift; "$@"' \
            _ "$CONFIG" $fn 2>/dev/null)" && rc=0 || rc=$?
        [ "$rc" -ne 0 ] && rc=failed
        assert_equals "failed" "$rc" "$fn fails with no repo root"
        assert_equals "" "$out" "$fn prints no session name with no repo root"
    done
    command rm -rf "$tmp"
    tmp="$(command mktemp -d "$WORKDIR/no-root.XXXXXX")" || return 1
    # A no-op tmux: golem_list_sessions returns early when tmux is absent.
    command printf '#!/usr/bin/env sh\nexit 0\n' >"$tmp/tmux" && command chmod +x "$tmp/tmux"
    err="$(cd "$tmp" && /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV PATH="$tmp:$PATH" \
        GIT_CEILING_DIRECTORIES="$tmp" "$REAL_BASH" -c '. "$1"; golem_list_sessions' \
        _ "$CONFIG" 2>&1 >/dev/null)" || true
    command rm -rf "$tmp"
    assert_contains "$err" "cannot resolve the repo root" "golem_list_sessions warns on stderr"
}

# The same helpers inside a real repo on a git without --path-format (#1551): no
# name may be derived from the echoed option.
test_config_session_helpers_fail_on_old_git() {
    local sb out rc fn
    new_sandbox sb
    _sn_stub "$sb"
    write_old_git_stub "$sb/bin" || return 1
    for fn in golem_list_sessions "golem_session_for 3" "golem_session_name 3" golem_repo_id; do
        rc=0
        # shellcheck disable=SC2086 # $fn is a function name plus its argument
        out="$(_sn_cfg_in "$sb" $fn 2>"$sb/err")" || rc=$?
        assert_true "[ $rc -ne 0 ]" "$fn fails on an old git (rc=$rc)"
        assert_equals "" "$out" "$fn prints nothing on an old git"
        assert_contains "$(command cat "$sb/err")" "git >= 2.31" "$fn names the required git version"
    done
}
