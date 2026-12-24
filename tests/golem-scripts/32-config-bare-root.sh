# shellcheck shell=bash
# config.sh golem_root_of_common_dir / repo_root on bare repos (issue #1585).
#
# repo_root used to answer a bare repo's PARENT, so srv/a.git and srv/b.git shared
# a worktree path, a tmux session name and a review scratch key, and worktree-new.sh
# failed there because `srv` is not a repo. A bare repo is now its own root; a
# checkout whose .git file names a bare repo beside it (hub/.bare) keeps `hub`.
#
# Sourced by tests/validate-golem-scripts.sh, which defines the path consts and
# sources tests/lib/golem-sandbox.sh BEFORE this file.

# --- helpers (used only by this area, so they stay here) --------------------

# _bare_git <args...> — git with the hook environment scrubbed, and an identity of
# its own so a commit works where no global one is set (a CI runner).
_bare_git() {
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -c user.email=t@example.com -c user.name=t "$@" >/dev/null 2>&1
}

# _bare_eval <dir> <snippet> — run <snippet> in <dir> with config.sh sourced.
_bare_eval() {
    (cd "$1" && /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV GOLEM_WORKTREE_DIR=.worktrees \
        "$REAL_BASH" -c '. "$1"; eval "$2"' _ "$CONFIG" "$2" 2>&1)
}

# _bare_pair <outvar> — a dir holding sibling bare clones a.git and b.git.
_bare_pair() {
    local __out="$1" _bp_seed _bp_srv
    new_sandbox _bp_seed
    _bp_srv="$(cd "$_bp_seed" && command pwd -P)/srv"
    command mkdir -p "$_bp_srv"
    _bare_git clone -q --bare "$_bp_seed" "$_bp_srv/a.git" || return 1
    _bare_git clone -q --bare "$_bp_seed" "$_bp_srv/b.git" || return 1
    printf -v "$__out" '%s' "$_bp_srv"
}

# _bare_run <srv> <repo> <script> <N> — run_in for a bare repo, with one HOME for
# both siblings (a shared cache is where the scratch keys collided) and a tmux stub
# that logs its argv. Sets RUN_RC and RUN_OUT.
_bare_run() {
    RUN_RC=0
    RUN_OUT="$(cd "$1/$2" && /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
        HOME="$1" PATH="$1/bin:$PATH" TMUX= TMUX_STUB_LOG="$1/tmux.log" \
        GOLEM_PLUGIN_PROBE="$1/no-plugin-probe" \
        GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
        GOLEM_BASE_REF=HEAD GOLEM_WORKTREE_LOCAL_FILES="" \
        GOLEM_CARGO_CACHE_DIR="$1/no-cargo" GOLEM_UV_CACHE_DIR="$1/no-uv" \
        "$REAL_BASH" "$3" "$4" 2>&1)" || RUN_RC=$?
}

# --- cases ------------------------------------------------------------------

test_bare_siblings_are_their_own_roots() {
    local srv r sess_a sess_b
    _bare_pair srv || return 1
    for r in a b; do
        _bare_git -C "$srv/$r.git" worktree add -q "$srv/wt-$r" -b "wt-$r"
        assert_equals "$srv/$r.git" "$(_bare_eval "$srv/$r.git" repo_root)" "$r.git answers itself"
        assert_equals "$srv/$r.git" "$(_bare_eval "$srv/$r.git/refs" repo_root)" "$r.git: so does a dir inside it"
        assert_equals "$srv/$r.git" "$(_bare_eval "$srv/wt-$r" repo_root)" "$r.git: so does its worktree"
    done
    sess_a="$(_bare_eval "$srv/wt-a" 'golem_session_name 5')"
    sess_b="$(_bare_eval "$srv/wt-b" 'golem_session_name 5')"
    assert_contains "$sess_a" "golem-a_git-" "a.git's session is named after it"
    assert_contains "$sess_b" "golem-b_git-" "b.git's session is named after it"
    assert_true "[ '$sess_a' != '$sess_b' ]" "issue 5's session names differ"
}

# The rule must come from the .git entry beside the common dir, not from the name
# `.bare`: an unrelated .git beside a bare repo is not that repo's checkout.
test_bare_root_beside_a_git_entry() {
    local srv hub link
    _bare_pair srv || return 1
    hub="$srv/hub"
    command mkdir -p "$hub"
    command cp -R "$srv/a.git" "$hub/.bare"
    for link in "./.bare" "$hub/.bare"; do
        command printf 'gitdir: %s\n' "$link" >"$hub/.git"
        assert_equals "$hub" "$(_bare_eval "$hub" repo_root)" "gitdir: $link: the hub answers itself"
        assert_equals "$hub" "$(_bare_eval "$hub/.bare" repo_root)" "gitdir: $link: its bare repo answers the hub"
    done
    command printf 'gitdir: ./.bare\r\n' >"$hub/.git"
    assert_equals "$hub" "$(_bare_eval "$hub/.bare" repo_root)" "a CRLF .git file, which git accepts, counts too"
    _bare_git -C "$hub" worktree add -q "$hub/main-wt" -b main-wt
    assert_equals "$hub" "$(_bare_eval "$hub/main-wt" repo_root)" "a hub worktree answers the hub"

    command cp -R "$srv/b.git" "$hub/other.git"
    assert_equals "$hub/other.git" "$(_bare_eval "$hub/other.git" repo_root)" \
        "a second bare repo in the hub does not answer the hub"
    command rm -f "$hub/.git"
    command ln -s .bare "$hub/.git"
    assert_equals "$hub" "$(_bare_eval "$hub/.bare" repo_root)" "a .git symlink counts too"
    command rm -f "$hub/.git"
    _bare_git init -q "$hub"
    assert_equals "$hub/.bare" "$(_bare_eval "$hub/.bare" repo_root)" \
        "a bare repo inside an ordinary checkout is not that checkout"
}

# A checkout made with --separate-git-dir has no .git entry beside its git dir, so
# that dir is the root, as for a bare repo. The old answer, its parent, is not a repo.
test_separate_git_dir_is_its_own_root() {
    local sb d
    new_sandbox sb
    sb="$(cd "$sb" && command pwd -P)"
    command mkdir -p "$sb/store"
    _bare_git clone -q --separate-git-dir "$sb/store/repo.git" "$sb" "$sb/co" || return 1
    _bare_git -C "$sb/co" worktree add -q "$sb/wt-co" -b wt-co
    for d in co wt-co store/repo.git; do
        assert_equals "$sb/store/repo.git" "$(_bare_eval "$sb/$d" repo_root)" "$d answers the git dir"
    done
}

# golem-work.sh's observer and merge-queue.sh derive the root on their own.
test_bare_root_shared_by_every_deriver() {
    local srv out
    _bare_pair srv || return 1
    _bare_git -C "$srv/a.git" worktree add -q "$srv/wt-a" -b wt-a
    command mkdir -p "$srv/a.git/.worktrees/.status"
    out="$(_bare_eval "$srv/wt-a" "'$SCRIPTS/merge-queue.sh' acquire 5 --wait 0")"
    assert_contains "$out" "lock=acquired" "the merge lock is taken"
    assert_true "[ -d '$srv/a.git/.worktrees/.status/merge-queue.lock' ]" "it is the bare repo's own lock"
    out="$(_bare_eval "$srv/b.git" "'$SCRIPTS/merge-queue.sh' acquire 5 --wait 0")"
    assert_contains "$out" "lock=acquired" "the sibling can take its own lock meanwhile"
    # A shared lock would also say acquired (re-entrant for one owner), so check the path.
    assert_true "[ -d '$srv/b.git/.worktrees/.status/merge-queue.lock' ]" "the sibling's merge lock is a different one"
    out="$(_bare_eval "$srv" ". '$SCRIPTS/golem-work.sh' >/dev/null 2>&1; work_status_dir_for_worktree '$srv/wt-a'")"
    assert_equals "$srv/a.git/.worktrees/.status" "$out" "golem-work's observer reads the bare repo's status dir"
}

# The acceptance case end to end: both siblings work issue 7 under one HOME, and
# tearing one down leaves the other whole.
test_bare_siblings_tear_down_apart() {
    local srv r id_a id_b sess_a sess_b key_a key_b log
    _bare_pair srv || return 1
    plant_tmux_stub "$srv"
    for r in a b; do
        _bare_run "$srv" "$r.git" "$WT_NEW" 7
        assert_exit 0 "$RUN_RC" "$r.git: worktree-new works in a plain bare repo"
        assert_true "[ -e '$srv/$r.git/.worktrees/issue-7/.git' ]" "$r.git: the worktree is under its own repo"
    done
    assert_true "[ ! -e '$srv/.worktrees' ]" "nothing is created in the shared parent"
    id_a="$(_bare_eval "$srv/a.git" golem_repo_id)"
    id_b="$(_bare_eval "$srv/b.git" golem_repo_id)"
    sess_a="$(_bare_eval "$srv/a.git" 'golem_session_name 7')"
    sess_b="$(_bare_eval "$srv/b.git" 'golem_session_name 7')"
    # Real names first: an error string would satisfy the "survives" checks below.
    assert_equals "golem-$id_a-7" "$sess_a" "control: a.git's session name is well formed"
    assert_equals "golem-$id_b-7" "$sess_b" "control: b.git's session name is well formed"
    assert_contains "$id_b" "b_git-" "control: b.git's key is named after it"
    key_a="$srv/.cache/librarian-review/$id_a"
    key_b="$srv/.cache/librarian-review/$id_b"
    command mkdir -p "$key_a/golem-7" "$key_b/golem-7"

    command rm -f "$srv/tmux.log"
    _bare_run "$srv" a.git "$WT_RM" 7
    assert_exit 0 "$RUN_RC" "worktree-rm succeeds in a.git"
    assert_true "[ ! -e '$srv/a.git/.worktrees/issue-7' ]" "a.git's worktree is gone"
    assert_true "[ ! -e '$key_a/golem-7' ]" "a.git's scratch dir is gone"
    assert_true "[ -e '$srv/b.git/.worktrees/issue-7/.git' ]" "b.git's worktree survives"
    assert_true "[ -d '$key_b/golem-7' ]" "b.git's scratch dir survives"
    log="$(command cat "$srv/tmux.log" 2>/dev/null || true)"
    assert_contains "$log" "kill-session -t =$sess_a" "a.git's session is killed"
    assert_not_contains "$log" "$sess_b" "b.git's session is never named"
}

# The README's migration for a worktree someone placed beside the bare repo.
test_bare_migration_recipe() {
    local srv
    _bare_pair srv || return 1
    plant_tmux_stub "$srv"
    _bare_git -C "$srv/a.git" worktree add -q "$srv/.worktrees/issue-8" -b feature/issue-8
    command mkdir -p "$srv/a.git/.worktrees"
    _bare_git -C "$srv/a.git" worktree move "$srv/.worktrees/issue-8" "$srv/a.git/.worktrees/issue-8"
    _bare_run "$srv" a.git "$WT_RM" 8
    assert_exit 0 "$RUN_RC" "worktree-rm finds the moved worktree"
    assert_contains "$RUN_OUT" "removed" "it removes it"
    assert_true "[ ! -e '$srv/a.git/.worktrees/issue-8' ]" "the moved worktree is gone"
}

# _bare_teardown_case <outer|alone> — issue #1595's acceptance for one layout. The
# sandbox puts srv/ inside a checkout (outer); `alone` deletes that checkout's .git,
# so git run from srv/ finds no repo at all.
_bare_teardown_case() {
    local layout="$1" srv seed wt key stat st head
    _bare_pair srv || return 1
    seed="${srv%/srv}"
    plant_tmux_stub "$srv"
    if [ "$layout" = outer ]; then
        _bare_git -C "$seed" worktree add -q "$seed/.worktrees/issue-9" -b feature/issue-9
        assert_true "[ -e '$seed/.worktrees/issue-9/.git' ]" "$layout control: the outer repo has its own issue-9"
        command mkdir -p "$seed/.worktrees/.status"
        command printf '{}\n' >"$seed/.worktrees/.status/golem-9.json"
    else
        command rm -rf "$seed/.git"
        assert_equals "" "$(cd "$srv" && command git rev-parse --git-dir 2>/dev/null)" \
            "$layout control: srv is in no repo"
    fi
    _bare_run "$srv" a.git "$WT_NEW" 9
    assert_exit 0 "$RUN_RC" "$layout: worktree-new works"
    wt="$srv/a.git/.worktrees/issue-9"
    stat="$srv/a.git/.worktrees/.status"
    key="$srv/.cache/librarian-review/$(_bare_eval "$srv/a.git" golem_repo_id)"
    command mkdir -p "$stat" "$key/golem-9" "$key/solo-9"
    command printf '{}\n' >"$stat/golem-9.json"
    command printf '{}\n' >"$stat/golem-9.work.jsonl"

    command printf 'work\n' >"$wt/uncommitted.txt"
    _bare_run "$srv" a.git "$WT_RM" 9
    assert_exit 1 "$RUN_RC" "$layout: a dirty worktree is refused"
    assert_contains "$RUN_OUT" "has uncommitted changes" "$layout: the refusal says why"
    for st in "$wt/uncommitted.txt" "$stat/golem-9.json" "$key/golem-9"; do
        assert_true "[ -e '$st' ]" "$layout: the refusal keeps ${st##*/}"
    done
    command rm -f "$wt/uncommitted.txt"

    _bare_run "$srv" a.git "$WT_RM" 9
    assert_exit 0 "$RUN_RC" "$layout: teardown succeeds"
    for st in "$wt" "$stat/golem-9.json" "$stat/golem-9.work.jsonl" "$key/golem-9" "$key/solo-9"; do
        assert_true "[ ! -e '$st' ]" "$layout: teardown removes ${st##*/}"
    done
    head="$(command git -C "$srv/a.git" branch --list feature/issue-9)"
    assert_equals "" "$head" "$layout: teardown deletes the branch"
    if [ "$layout" = outer ]; then
        assert_true "[ -e '$seed/.worktrees/issue-9/.git' ]" "the outer repo's worktree survives"
        assert_true "[ -e '$seed/.worktrees/.status/golem-9.json' ]" "the outer repo's status file survives"
        head="$(command git -C "$seed" branch --list feature/issue-9)"
        assert_contains "$head" "feature/issue-9" "the outer repo's branch survives"
    fi
}

test_bare_teardown_with_no_enclosing_repo() { _bare_teardown_case alone; }
test_bare_teardown_inside_another_checkout() { _bare_teardown_case outer; }

# A worktree placed beside the bare repo by hand: refused whole, and the printed
# commands really fix it.
test_bare_misplaced_worktree_is_refused_with_the_move() {
    local srv key recipe
    _bare_pair srv || return 1
    plant_tmux_stub "$srv"
    _bare_git -C "$srv/a.git" worktree add -q "$srv/.worktrees/issue-9" -b feature/issue-9
    key="$srv/.cache/librarian-review/$(_bare_eval "$srv/a.git" golem_repo_id)"
    command mkdir -p "$key/golem-9"
    command rm -f "$srv/tmux.log"
    _bare_run "$srv" a.git "$WT_RM" 9
    assert_exit 1 "$RUN_RC" "the teardown is refused"
    assert_contains "$RUN_OUT" "is checked out at $srv/.worktrees/issue-9" "it names the worktree"
    assert_contains "$RUN_OUT" "Nothing was removed" "it says nothing changed"
    assert_not_contains "$RUN_OUT" "worktree unlock" "it prints no unlock for an unlocked one"
    assert_not_contains "$RUN_OUT" "already exists" "it warns of no leftover target when there is none"
    assert_true "[ -e '$srv/.worktrees/issue-9/.git' ]" "the worktree survives"
    assert_true "[ -d '$key/golem-9' ]" "the scratch dir survives"
    assert_not_contains "$(command cat "$srv/tmux.log" 2>/dev/null || true)" "kill-session" "no session is killed"

    # git would nest the worktree inside a leftover target directory, so say so.
    command mkdir -p "$srv/a.git/.worktrees/issue-9"
    _bare_run "$srv" a.git "$WT_RM" 9
    assert_exit 1 "$RUN_RC" "a leftover target directory is refused too"
    assert_contains "$RUN_OUT" "$srv/a.git/.worktrees/issue-9 already exists" "and named, to be moved away first"
    command rmdir "$srv/a.git/.worktrees/issue-9"

    recipe="$(command grep -E '^    (mkdir|git) ' <<<"$RUN_OUT")"
    _bare_eval "$srv" "$recipe" >/dev/null
    _bare_run "$srv" a.git "$WT_RM" 9
    assert_exit 0 "$RUN_RC" "after the printed commands, teardown succeeds"
    assert_true "[ ! -e '$srv/a.git/.worktrees/issue-9' ]" "and the worktree is gone"
}

# The refusal's edges: an ordinary checkout keeps git's own error, and a stale
# registration (the directory is gone) is refused with a prune, not a move.
test_misplaced_refusal_checkouts_and_stale_entries() {
    local srv seed key
    _bare_pair srv || return 1
    seed="${srv%/srv}"
    plant_tmux_stub "$srv"
    plant_tmux_stub "$seed"
    _bare_git -C "$seed" worktree add -q "$seed/elsewhere-9" -b feature/issue-9
    assert_true "[ -e '$seed/elsewhere-9/.git' ]" "control: the checkout has issue 9 elsewhere"
    _bare_run "$seed" . "$WT_RM" 9
    assert_not_contains "$RUN_OUT" "Nothing was removed" "an ordinary checkout is not refused"
    assert_contains "$RUN_OUT" "feature/issue-9" "it reaches the branch step instead"

    _bare_git -C "$srv/a.git" worktree add -q "$srv/elsewhere-9" -b feature/issue-9
    command rm -rf "$srv/elsewhere-9"
    assert_contains "$(command git -C "$srv/a.git" worktree list --porcelain)" "elsewhere-9" \
        "control: the stale entry is still registered"
    key="$srv/.cache/librarian-review/$(_bare_eval "$srv/a.git" golem_repo_id)"
    command mkdir -p "$key/golem-9"
    _bare_run "$srv" a.git "$WT_RM" 9
    assert_exit 1 "$RUN_RC" "a stale entry is refused"
    assert_contains "$RUN_OUT" "no longer exists" "it says the directory is gone"
    assert_not_contains "$RUN_OUT" "worktree move" "it does not offer to move nothing"
    assert_true "[ -d '$key/golem-9' ]" "the scratch dir survives"
    _bare_eval "$srv" "$(command grep -E '^    git ' <<<"$RUN_OUT")" >/dev/null
    _bare_run "$srv" a.git "$WT_RM" 9
    assert_exit 0 "$RUN_RC" "after the printed prune, teardown succeeds"
    assert_equals "" "$(command git -C "$srv/a.git" branch --list feature/issue-9)" "and the branch is gone"
}

# Git will not move or prune a locked worktree, so the printed commands unlock it.
test_misplaced_refusal_unlocks_a_locked_worktree() {
    local srv state
    _bare_pair srv || return 1
    plant_tmux_stub "$srv"
    for state in present gone; do
        _bare_git -C "$srv/a.git" worktree add -q "$srv/elsewhere-9" -b feature/issue-9
        _bare_git -C "$srv/a.git" worktree lock --reason "on a usb disk" "$srv/elsewhere-9"
        [ "$state" = present ] || command rm -rf "$srv/elsewhere-9"
        _bare_run "$srv" a.git "$WT_RM" 9
        assert_exit 1 "$RUN_RC" "$state: a locked misplaced worktree is refused"
        assert_contains "$RUN_OUT" "worktree unlock" "$state: it prints the unlock"
        _bare_eval "$srv" "$(command grep -E '^    (mkdir|git) ' <<<"$RUN_OUT")" >/dev/null
        _bare_run "$srv" a.git "$WT_RM" 9
        assert_exit 0 "$RUN_RC" "$state: after the printed commands, teardown succeeds"
        assert_equals "" "$(command git -C "$srv/a.git" branch --list feature/issue-9)" "$state: the branch is gone"
    done
}

# Git will not move a worktree with submodules, not even after `submodule deinit`, so
# the refusal prints a check and a removal in place of the move. A submodule that was
# never initialized does not stop git, so that worktree still gets the move.
test_misplaced_refusal_with_submodules_prints_a_removal() {
    local srv state wt base refused out
    _bare_pair srv || return 1
    plant_tmux_stub "$srv"
    _bare_git init -q "$srv/leaf" && _bare_git -C "$srv/leaf" commit -q --allow-empty -m leaf || return 1
    _bare_git init -q "$srv/lib" && _bare_git -C "$srv/lib" commit -q --allow-empty -m lib || return 1
    wt="$srv/elsewhere-9"
    # Skip only here: skip_test after a failed assertion would hide the failure.
    _bare_git -C "$srv/a.git" worktree add -q "$srv/seed-lib" -b with-lib
    if ! _bare_git -C "$srv/seed-lib" -c protocol.file.allow=always submodule --quiet add "$srv/lib" lib; then
        skip_test "git submodule add unavailable"
        return
    fi
    _bare_git -C "$srv/seed-lib" commit -qm "add lib" || return 1
    # lib gets a submodule of its own that git is told to ignore.
    _bare_git -C "$srv/lib" -c protocol.file.allow=always submodule --quiet add "$srv/leaf" leaf &&
        _bare_git -C "$srv/lib" config -f .gitmodules submodule.leaf.ignore all &&
        _bare_git -C "$srv/lib" add .gitmodules && _bare_git -C "$srv/lib" commit -qm "add leaf" &&
        _bare_git -C "$srv/seed-lib/lib" -c protocol.file.allow=always pull -q &&
        _bare_git -C "$srv/seed-lib" commit -qam "lib with leaf" || return 1
    for state in populated deinit removed embedded uninitialized; do
        base=with-lib
        [ "$state" != embedded ] || base=HEAD
        _bare_git -C "$srv/a.git" worktree add -q "$wt" -b feature/issue-9 "$base" || return 1
        case "$state" in
            populated | deinit | removed)
                _bare_git -C "$wt" -c protocol.file.allow=always submodule --quiet update --init || return 1
                ;;
            embedded)
                # A clone added as a gitlink: its repository is not in modules/.
                _bare_git clone -q "$srv/lib" "$wt/lib" && _bare_git -C "$wt" add lib &&
                    _bare_git -C "$wt" commit -qm "embed lib" || return 1
                ;;
        esac
        [ "$state" != deinit ] || _bare_git -C "$wt" submodule --quiet deinit --all
        # No gitlink left in the index: only the worktree's modules/ dir remains.
        [ "$state" != removed ] || { _bare_git -C "$wt" rm -qf lib && _bare_git -C "$wt" commit -qm "drop lib"; }
        refused=yes
        if _bare_git -C "$srv/a.git" worktree move "$wt" "$srv/moved"; then
            refused=no
            _bare_git -C "$srv/a.git" worktree move "$srv/moved" "$wt" || return 1
        fi
        _bare_git -C "$srv/a.git" worktree lock "$wt"
        if [ "$state" = populated ]; then
            _bare_git -C "$wt" -c protocol.file.allow=always submodule --quiet update --init --recursive || return 1
            _bare_git -C "$wt" config submodule.lib.ignore all
            for out in "$wt" "$wt/lib" "$wt/lib/leaf"; do
                _bare_git -C "$out" config status.showUntrackedFiles no
                command printf 'work\n' >"$out/work-in-${out##*/}.txt"
            done
            assert_equals "" "$(_bare_eval "$wt" 'git status --porcelain')" "control: a plain status hides all of it"
        fi
        _bare_run "$srv" a.git "$WT_RM" 9
        assert_exit 1 "$RUN_RC" "$state: it is refused"
        if [ "$state" = populated ]; then
            out="$(_bare_eval "$srv" "$(command grep -E '^    git .* status ' <<<"$RUN_OUT")")"
            assert_contains "$out" "work-in-elsewhere-9.txt" "the printed check shows the worktree's own work"
            assert_contains "$out" "work-in-lib.txt" "and a submodule's"
            assert_contains "$out" "work-in-leaf.txt" "and a nested submodule's"
        elif [ "$state" = embedded ]; then
            assert_not_contains "$RUN_OUT" "submodule foreach" "an embedded clone gets no foreach, which would fail"
        fi
        if [ "$state" = uninitialized ]; then
            assert_equals no "$refused" "$state control: git moves it"
            assert_contains "$RUN_OUT" "worktree move" "$state: it offers the move"
        else
            assert_equals yes "$refused" "$state control: git refuses to move it"
            assert_contains "$RUN_OUT" "has submodules, so git cannot move it" "$state: the refusal says why"
            assert_not_contains "$RUN_OUT" "worktree move" "$state: it offers no move"
        fi
        assert_true "[ -e '$wt/.git' ]" "$state: the worktree survives"
        _bare_eval "$srv" "$(command grep -E '^    (mkdir|git) ' <<<"$RUN_OUT")" >/dev/null
        _bare_run "$srv" a.git "$WT_RM" 9
        assert_exit 0 "$RUN_RC" "$state: after the printed commands, teardown succeeds"
        assert_true "[ ! -e '$wt' ]" "$state: the worktree is gone"
        assert_equals "" "$(command git -C "$srv/a.git" branch --list feature/issue-9)" "$state: the branch is gone"
    done
}

# git records a resolved path, so through a symlinked .worktrees the right place has
# another name. It is still registered: not misplaced, and above all not a leftover,
# which teardown deletes without the uncommitted-changes check. The link target may be
# inside the root or outside it, and an ordinary checkout is exposed the same way.
test_teardown_knows_a_symlinked_worktree_dir() {
    local srv where host rel dir real label
    for where in inside outside; do
        for host in bare checkout; do
            label="$host, target $where"
            _bare_pair srv || return 1
            rel=a.git dir="$srv/a.git"
            [ "$host" = bare ] || rel=.. dir="${srv%/srv}"
            plant_tmux_stub "$srv"
            real="$dir/store"
            [ "$where" = inside ] || real="$dir-real"
            command mkdir -p "$real"
            command rm -rf "$dir/.worktrees"
            command ln -s "$real" "$dir/.worktrees"
            _bare_git -C "$dir" worktree add -q "$dir/.worktrees/issue-9" -b feature/issue-9
            assert_contains "$(command git -C "$dir" worktree list)" "$real/issue-9" \
                "$label: control: git records the resolved path"

            command printf 'work\n' >"$real/issue-9/uncommitted.txt"
            _bare_run "$srv" "$rel" "$WT_RM" 9
            assert_exit 1 "$RUN_RC" "$label: a dirty worktree is refused"
            assert_contains "$RUN_OUT" "has uncommitted changes" "$label: the refusal says why"
            assert_true "[ -e '$real/issue-9/uncommitted.txt' ]" "$label: the uncommitted file survives"

            # Git refuses to remove a locked one even with --force, and it stays
            # registered, so the re-read after that failure must recognize it too.
            command rm -f "$real/issue-9/uncommitted.txt"
            _bare_git -C "$dir" worktree lock "$real/issue-9"
            _bare_run "$srv" "$rel" "$WT_RM" 9
            assert_exit 1 "$RUN_RC" "$label: a locked worktree is refused"
            assert_true "[ -e '$real/issue-9/.git' ]" "$label: the locked worktree survives"
            _bare_git -C "$dir" worktree unlock "$real/issue-9"

            _bare_run "$srv" "$rel" "$WT_RM" 9
            assert_exit 0 "$RUN_RC" "$label: a clean one is torn down"
            assert_contains "$RUN_OUT" "removed worktree" "$label: by git, not as a leftover"
            assert_true "[ ! -e '$real/issue-9' ]" "$label: the worktree is gone"
            assert_equals "" "$(command git -C "$dir" branch --list feature/issue-9)" "$label: and its branch"

            # Teardown by name reads the branch from the registration.
            _bare_git -C "$dir" worktree add -q "$dir/.worktrees/probe-x" -b scratch/probe
            _bare_run "$srv" "$rel" "$WT_RM" probe-x
            assert_exit 0 "$RUN_RC" "$label: teardown by name succeeds"
            assert_true "[ ! -e '$real/probe-x' ]" "$label: the named worktree is gone"
            assert_equals "" "$(command git -C "$dir" branch --list scratch/probe)" "$label: and its branch"
        done
    done
}

# A symlink at the worktree path itself, pointing at a hand-placed worktree, is not that
# worktree's place: teardown refuses it and touches neither the link nor the target.
test_bare_teardown_refuses_a_symlink_at_the_worktree_path() {
    local srv
    _bare_pair srv || return 1
    plant_tmux_stub "$srv"
    _bare_git -C "$srv/a.git" worktree add -q "$srv/hand-9" -b feature/issue-9
    command printf 'work\n' >"$srv/hand-9/uncommitted.txt"
    command mkdir -p "$srv/a.git/.worktrees"
    command ln -s "$srv/hand-9" "$srv/a.git/.worktrees/issue-9"
    _bare_run "$srv" a.git "$WT_RM" 9
    assert_exit 1 "$RUN_RC" "the symlink is refused"
    assert_contains "$RUN_OUT" "is a symlink" "the refusal says why"
    assert_true "[ -L '$srv/a.git/.worktrees/issue-9' ]" "the link survives"
    assert_true "[ -e '$srv/hand-9/uncommitted.txt' ]" "the target's uncommitted file survives"
}

# safe.bareRepository=explicit makes git refuse a discovered bare repo. Both scripts
# must stop with git's reason before they change anything (#1608): the README
# promises it, and _bare_run runs as a human and as an orchestrator, whose ownership
# gate answers first.
test_bare_explicit_refuses_before_changing_anything() {
    local srv key from who script before label
    _bare_pair srv || return 1
    plant_tmux_stub "$srv"
    _bare_git -C "$srv/a.git" worktree add -q "$srv/wt-a" -b wt-a
    _bare_run "$srv" a.git "$WT_NEW" 9
    assert_exit 0 "$RUN_RC" "control: worktree-new works under git's default"
    key="$srv/.cache/librarian-review/$(_bare_eval "$srv/a.git" golem_repo_id)"
    command mkdir -p "$key/golem-9"
    command printf '[safe]\n\tbareRepository = explicit\n' >"$srv/.gitconfig"
    before="$(command ls "$srv/a.git/.worktrees")"
    command rm -f "$srv/tmux.log"

    for from in a.git wt-a; do
        for who in "" orch-1; do
            for script in "$WT_NEW:10" "$WT_RM:9"; do
                # wt-a resolves its repo, so an orchestrator is stopped there by the
                # ownership rule for golem 9, not by git.
                [ "$from-$who-${script##*:}" != wt-a-orch-1-9 ] || continue
                label="${script##*/} from $from as ${who:-a human}"
                GOLEM_ORCHESTRATOR="$who" CLAUDE_CODE_SESSION_ID='' \
                    _bare_run "$srv" "$from" "${script%:*}" "${script##*:}"
                assert_true "[ '$RUN_RC' -ne 0 ]" "$label: exits non-zero"
                assert_contains "$RUN_OUT" "cannot use bare repository" "$label: shows git's refusal"
                assert_equals "$before" "$(command ls "$srv/a.git/.worktrees")" "$label: .worktrees is unchanged"
                assert_true "[ -d '$key/golem-9' ]" "$label: the scratch dir survives"
            done
        done
    done
    assert_true "[ -e '$srv/a.git/.worktrees/issue-9/.git' ]" "the worktree survives"
    assert_true "[ ! -e '$srv/.worktrees' ]" "nothing is created beside the repo"
    assert_not_contains "$(command cat "$srv/tmux.log" 2>/dev/null || true)" "kill-session" "no session is killed"
}
