# shellcheck shell=bash
# worktree-new.sh — the bound on the best-effort base-ref fetch (issue #1358).
#
# worktree-new.sh fetches GOLEM_BASE_REF's remote before `git worktree add`,
# under bounded_run and GOLEM_BASE_FETCH_TIMEOUT. These cases pin that bound
# hermetically: no fixture dials a real host.
#
# Its own area file rather than growth in 20-worktree-new.sh, which sits at the
# 700-LOC production budget. Self-contained on purpose: a narrowed pre-push run
# sources only the fragments it selects (tests/lib/fragment-select.sh), so this
# file must not lean on 20-worktree-new.sh's _cred_* helpers.
#
# Sourced by tests/validate-golem-scripts.sh, which defines the path consts
# (WT_NEW / REAL_BASH / GIT_SCRUB) and sources tests/lib/golem-sandbox.sh BEFORE
# this file.

# _fetch_set_remote <sandbox> — an `origin` remote with a local origin/main ref,
# so GOLEM_BASE_REF=origin/main resolves with no network, and protocol.allow
# never so a fetch that reaches the real git fails in ~1 ms (#1341's idiom).
_fetch_set_remote() {
    local sb="$1"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "$sb" remote add origin "https://github.com/acme/widget.git"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "$sb" update-ref refs/remotes/origin/main HEAD
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "$sb" config --local protocol.allow never
}

# _fetch_run <sandbox> <n> <timeout> [path-prefix] — run worktree-new with
# GOLEM_BASE_REF=origin/main and the given GOLEM_BASE_FETCH_TIMEOUT, optionally
# with a stub dir ahead of PATH. Sets RUN_RC / RUN_OUT / RUN_SECS.
_fetch_run() {
    local sb="$1" n="$2" t="$3" pre="${4:-}" _fr_path="$PATH" _fr_start
    [ -n "$pre" ] && _fr_path="$pre:$PATH"
    RUN_RC=0
    _fr_start=$SECONDS
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
            HOME="$sb" PATH="$_fr_path" \
            TMUX= TMUX_TMPDIR="$sb/.tmux" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_BASE_REF=origin/main \
            GOLEM_BASE_FETCH_TIMEOUT="$t" \
            GOLEM_WORKTREE_LOCAL_FILES="" \
            "$REAL_BASH" "$WT_NEW" "$n" 2>&1)" || RUN_RC=$?
    RUN_SECS=$((SECONDS - _fr_start))
}

# A HANGING fetch is bounded (#1358). `|| true` absorbed a fetch that failed but
# not one that hung: a dead remote held dispatch for curl's ~75 s connect
# timeout. The stub's `fetch` sleeps 30 s with no network at all; under a 1 s
# bound the run must finish well inside that, still exit 0, still create the
# worktree from the local origin/main, and SAY the base may be stale. Remove the
# bound and this takes 30 s and loses the note — both assertions fire.
test_worktree_new_base_fetch_is_bounded() {
    local sb realgit
    new_sandbox sb
    realgit="$(command -v git)"
    _fetch_set_remote "$sb"
    command mkdir -p "$sb/hang-bin"
    command cat >"$sb/hang-bin/git" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" = fetch ] && exec sleep 30
exec "$realgit" "\$@"
EOF
    command chmod +x "$sb/hang-bin/git"

    _fetch_run "$sb" 91 1 "$sb/hang-bin"

    assert_exit 0 "$RUN_RC" "a timed-out base fetch does not abort the worktree"
    assert_true "[ -d \"$sb/.worktrees/issue-91\" ]" \
        "the worktree is created from the local base ref after the timeout"
    assert_contains "$RUN_OUT" "timed out after 1s" \
        "the timeout is reported, not silently absorbed"
    assert_true "[ $RUN_SECS -lt 15 ]" \
        "the hanging fetch was cut short (took ${RUN_SECS}s; stub sleeps 30s)"
}

# A malformed bound warns and falls back to the default rather than handing a
# non-integer to sleep (which would make the watcher bail and the fetch run
# unbounded). The remote refuses every transport, so the fetch fails fast.
test_worktree_new_invalid_base_fetch_timeout_warns_and_defaults() {
    local sb
    new_sandbox sb
    _fetch_set_remote "$sb"

    _fetch_run "$sb" 92 abc

    assert_exit 0 "$RUN_RC" "a malformed GOLEM_BASE_FETCH_TIMEOUT does not abort"
    assert_contains "$RUN_OUT" "GOLEM_BASE_FETCH_TIMEOUT='abc'" \
        "the malformed value is named in the warning"
    assert_contains "$RUN_OUT" "using 30" "the warning names the default it falls back to"
    assert_true "[ -d \"$sb/.worktrees/issue-92\" ]" "the worktree is still created"
}
