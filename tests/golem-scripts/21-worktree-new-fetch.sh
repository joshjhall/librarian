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
# so GOLEM_BASE_REF=origin/main resolves with no network. A fetch that reaches the
# real git fails in ~1 ms: GIT_ALLOW_PROTOCOL (hermetic-env.sh) refuses https, and
# protocol.allow never does if that variable is ever dropped (#1341's idiom).
_fetch_set_remote() {
    local sb="$1"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${sb:?}" remote add origin "https://github.com/acme/widget.git"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${sb:?}" update-ref refs/remotes/origin/main HEAD
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${sb:?}" config --local protocol.allow never
}

# _fetch_rec_stub <file> <realgit> <log> — a git stub whose `fetch` APPENDS
# one `GIT_TERMINAL_PROMPT|argv` line to <log> (#1363) — appended, so an
# exact-match assertion on the whole log also catches a second fetch — then
# prints a marker to stderr and succeeds; every other call reaches the real git.
# The record is what pins GIT_TERMINAL_PROMPT=0 and the argument order: a stub
# that only branched on `$1 = fetch` let both regress unnoticed.
_fetch_rec_stub() {
    command cat >"$1" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = fetch ]; then
    printf '%s|%s\n' "\${GIT_TERMINAL_PROMPT:-unset}" "\$*" >>"$3"
    echo "stub-fetch-ran-ok" >&2
    exit 0
fi
exec "$2" "\$@"
EOF
    command chmod +x "$1"
}

# _fetch_run <sandbox> <n> <timeout> [path-prefix] [base-ref] — run
# worktree-new with GOLEM_BASE_REF (default origin/main) and the given
# GOLEM_BASE_FETCH_TIMEOUT, optionally with a stub dir ahead of PATH. Sets
# RUN_RC / RUN_SECS, RUN_STDOUT and RUN_STDERR apart (#1363: a merged capture
# cannot tell which stream a line went to), and RUN_OUT as both together.
_fetch_run() {
    local sb="$1" n="$2" t="$3" pre="${4:-}" base="${5:-origin/main}"
    local _fr_path="$PATH" _fr_start
    [ -n "$pre" ] && _fr_path="$pre:$PATH"
    RUN_RC=0
    _fr_start=$SECONDS
    RUN_STDOUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
            HOME="$sb" PATH="$_fr_path" \
            TMUX= TMUX_TMPDIR="$sb/.tmux" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_BASE_REF="$base" \
            GOLEM_BASE_FETCH_TIMEOUT="$t" \
            GOLEM_WORKTREE_LOCAL_FILES="" \
            "$REAL_BASH" "$WT_NEW" "$n" 2>"$sb/run.err")" || RUN_RC=$?
    RUN_SECS=$((SECONDS - _fr_start))
    RUN_STDERR="$(command cat "$sb/run.err")"
    RUN_OUT="$RUN_STDOUT
$RUN_STDERR"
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

# The HAPPY path (#1358 PR review): a bounded fetch that succeeds must stay
# quiet — no timeout note, no "did not complete" note, no malformed-bound
# warning — while bounded_run's merged output still reaches the caller. Every
# other case here is a failure, so a regression that printed a note on EVERY
# run would pass them all. The timeout is passed EMPTY, which config.sh's `:=`
# treats as unset: the default applies silently rather than tripping the guard.
test_worktree_new_base_fetch_success_is_quiet() {
    local sb realgit
    new_sandbox sb
    realgit="$(command -v git)"
    _fetch_set_remote "$sb"
    command mkdir -p "$sb/ok-bin"
    _fetch_rec_stub "$sb/ok-bin/git" "$realgit" "$sb/fetch.log"

    _fetch_run "$sb" 90 "" "$sb/ok-bin"

    assert_exit 0 "$RUN_RC" "a successful bounded fetch exits 0"
    # #1363: env + argv exactly as git received them. Dropping
    # GIT_TERMINAL_PROMPT=0 (-> `unset|...`), swapping remote/branch, or losing
    # `--` each fails here.
    assert_equals "0|fetch --quiet -- origin main" \
        "$(command cat "$sb/fetch.log" 2>/dev/null)" \
        "the bounded fetch runs with GIT_TERMINAL_PROMPT=0 and remote before branch"
    # bounded_run relays the fetch's stdout and stderr; the arm sends both to
    # stderr with >&2.
    assert_contains "$RUN_STDERR" "stub-fetch-ran-ok" \
        "the fetch ran under the bound and its output was relayed to stderr"
    assert_not_contains "$RUN_STDOUT" "stub-fetch-ran-ok" \
        "the fetch's output never reaches stdout (the bounded arm's >&2)"
    assert_not_contains "$RUN_OUT" "timed out" \
        "a successful fetch is never reported as a timeout"
    assert_not_contains "$RUN_OUT" "did not complete" \
        "a successful fetch is never reported as incomplete"
    assert_not_contains "$RUN_OUT" "GOLEM_BASE_FETCH_TIMEOUT" \
        "an unset bound takes the config.sh default without a warning"
    assert_not_contains "$RUN_OUT" "cannot bound" \
        "the bounded path was taken, not the unbounded fallback"
    assert_true "[ -d \"$sb/.worktrees/issue-90\" ]" \
        "the worktree is created after a successful fetch"
}

# A malformed bound warns and falls back to the default rather than handing a
# non-integer to sleep (which would make the watcher bail and the fetch run
# unbounded). The remote refuses every transport, so the fetch fails fast.
#
# Table-driven over the boundary shapes the `^[1-9][0-9]*$` guard exists for:
# zero (sleep 0 would fire the bound instantly), a negative, a leading zero, and
# a word. Each run also asserts the FAST failure is not misreported as a timeout
# — the timeout note is reserved for rc 124 — and that it gets the generic
# "did not complete (rc 128)" note instead, pinning that branch apart from
# bounded_run's own rc 2 (covered below).
test_worktree_new_invalid_base_fetch_timeout_warns_and_defaults() {
    local sb val n=92
    for val in abc 0 -5 08; do
        new_sandbox sb
        _fetch_set_remote "$sb"

        _fetch_run "$sb" "$n" "$val"

        assert_exit 0 "$RUN_RC" "GOLEM_BASE_FETCH_TIMEOUT='$val' does not abort"
        assert_contains "$RUN_OUT" "GOLEM_BASE_FETCH_TIMEOUT='$val'" \
            "the malformed value '$val' is named in the warning"
        assert_contains "$RUN_OUT" "using 30" \
            "the warning for '$val' names the default it falls back to"
        assert_not_contains "$RUN_OUT" "timed out" \
            "a fast-failing fetch under '$val' is not reported as a timeout"
        assert_contains "$RUN_OUT" "did not complete (rc 128)" \
            "a fetch that ran and failed under '$val' is reported with git's rc"
        # git's own refusal proves the fetch RAN and its stderr was relayed
        # through bounded_run's merged capture, not swallowed by it.
        assert_contains "$RUN_OUT" "transport 'https' not allowed" \
            "the bounded fetch ran under '$val' and its error reached stderr"
        assert_true "[ -d \"$sb/.worktrees/issue-$n\" ]" \
            "the worktree is still created under '$val'"
        n=$((n + 1))
    done
}

# bounded_run's OWN failure (#1358 PR review): it returns 2 before running the
# command when `mktemp -d` fails (full or unwritable TMPDIR), so the fetch never
# runs and prints nothing. The probe only checks mktemp EXISTS, so it cannot
# catch this. A stub `mktemp` ahead of PATH fails ONLY bounded_run's exact call
# shape (a bare `-d`) and passes every other call to the real mktemp, because
# seed-worktree-trust.sh later needs `mktemp <file>.XXXXXX` to succeed. The run
# must still exit 0 and create the worktree, but must SAY the fetch did not
# complete — not stay silent and not call it a timeout.
test_worktree_new_base_fetch_bounded_run_failure_is_reported() {
    local sb realmktemp
    new_sandbox sb
    _fetch_set_remote "$sb"
    realmktemp="$(command -v mktemp)"
    command mkdir -p "$sb/broken-mktemp-bin"
    command cat >"$sb/broken-mktemp-bin/mktemp" <<EOF
#!/bin/sh
[ "\$#" -eq 1 ] && [ "\$1" = -d ] && exit 1
exec "$realmktemp" "\$@"
EOF
    command chmod +x "$sb/broken-mktemp-bin/mktemp"

    _fetch_run "$sb" 98 5 "$sb/broken-mktemp-bin"

    assert_exit 0 "$RUN_RC" "a bounded_run that could not start does not abort the worktree"
    assert_contains "$RUN_OUT" "did not complete (rc 2)" \
        "bounded_run's own failure is reported, never read as a clean fetch"
    assert_not_contains "$RUN_OUT" "timed out" \
        "bounded_run's own failure is not misreported as a timeout"
    assert_not_contains "$RUN_OUT" "transport 'https' not allowed" \
        "the fixture really took the could-not-start path (git fetch never ran)"
    assert_true "[ -d \"$sb/.worktrees/issue-98\" ]" \
        "the worktree is still created when bounded_run could not start"
}

# _fetch_nosleep_farm <sandbox> — build "$sb/no-sleep-bin", a symlink FARM of
# the real PATH minus `sleep`, with the recording git stub (logging to
# "$sb/fetch.log") in place of git. bounded_run_available probes with
# `command -v`, so a stub dir AHEAD of PATH cannot hide a tool; `sleep` is the
# probe's only tool nothing else on this path uses (measured by grep over
# worktree-new.sh and what it sources).
_fetch_nosleep_farm() {
    local sb="$1" farm="$1/no-sleep-bin" _uf_d _uf_f _uf_t
    command mkdir -p "$farm"
    for _uf_d in $(command printf '%s\n' "$PATH" | command tr ':' ' '); do
        [ -d "$_uf_d" ] || continue
        for _uf_f in "$_uf_d"/*; do
            [ -x "$_uf_f" ] || continue
            _uf_t="${_uf_f##*/}"
            [ "$_uf_t" = sleep ] && continue
            [ -e "$farm/$_uf_t" ] || command ln -sf "$_uf_f" "$farm/$_uf_t"
        done
    done
    command ln -sf "$REAL_BASH" "$farm/bash"
    command rm -f "$farm/git"
    _fetch_rec_stub "$farm/git" "$(command -v git)" "$sb/fetch.log"
}

# _fetch_run_unbounded <sandbox> <n> [base-ref] — run worktree-new under the
# no-sleep farm ALONE, so the unbounded fallback arm runs. Sets RUN_RC/RUN_OUT.
_fetch_run_unbounded() {
    local sb="$1" n="$2" base="${3:-origin/main}"
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
            HOME="$sb" PATH="$sb/no-sleep-bin" \
            TMUX= TMUX_TMPDIR="$sb/.tmux" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_BASE_REF="$base" \
            GOLEM_WORKTREE_LOCAL_FILES="" \
            "$REAL_BASH" "$WT_NEW" "$n" 2>&1)" || RUN_RC=$?
}

# The UNBOUNDED fallback (#1358 review): where bounded_run cannot bound (no
# sleep/mktemp/cat), the fetch must still RUN and the run must SAY it is
# unbounded — a silent skip would read exactly like a fetch that found nothing
# new.
test_worktree_new_base_fetch_unbounded_fallback_warns() {
    local sb
    new_sandbox sb
    _fetch_set_remote "$sb"
    _fetch_nosleep_farm "$sb"

    _fetch_run_unbounded "$sb" 97

    assert_exit 0 "$RUN_RC" "the unbounded fallback does not abort the worktree"
    assert_contains "$RUN_OUT" "cannot bound the base-ref fetch" \
        "the missing bound is announced, never silent"
    assert_not_contains "$RUN_OUT" "timed out" \
        "an unbounded fetch never claims a timeout"
    # The worktree forks from the LOCAL origin/main whether or not the fetch
    # ran, so existence proves nothing; the stub's record is the evidence the
    # fallback still invoked `git fetch`, and with which env and argv. Losing
    # GIT_TERMINAL_PROMPT=0 HERE is the indefinite credential-prompt hang #1358
    # exists to remove, with no bound to cap it.
    assert_equals "0|fetch --quiet -- origin main" \
        "$(command cat "$sb/fetch.log" 2>/dev/null)" \
        "the unbounded fetch runs with GIT_TERMINAL_PROMPT=0 and remote before branch"
    assert_true "[ -d \"$sb/.worktrees/issue-97\" ]" \
        "the worktree is still created on the unbounded path"
}

# A repo with no main, and no branch.base_ref (#1951): the refusal names the setting. It
# comes from a local look, so the best-effort fetch stays the only call to origin.
test_worktree_new_no_origin_main_names_the_setting() {
    local sb
    new_sandbox sb
    _fetch_set_remote "$sb"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" update-ref -d refs/remotes/origin/main
    command mkdir -p "$sb/net-bin"
    command cat >"$sb/net-bin/git" <<EOF
#!/usr/bin/env bash
case "\${1:-} \${2:-}" in
    fetch\ * | ls-remote\ * | pull\ * | "remote show" | "remote update")
        echo "\$*" >>"$sb/net.log"
        exit 0
        ;;
esac
exec "$(command -v git)" "\$@"
EOF
    command chmod +x "$sb/net-bin/git"

    _fetch_run "$sb" 88 5 "$sb/net-bin"
    assert_exit 2 "$RUN_RC" "no origin/main: refused"
    assert_contains "$RUN_STDERR" "set branch.base_ref in librarian.toml" "the message names the setting"
    assert_not_contains "$RUN_STDERR" "invalid reference" "git's own error is not what the user gets"
    assert_equals "fetch --quiet -- origin main" "$(command cat "$sb/net.log")" "origin is asked nothing more"
    assert_true "[ ! -e \"$sb/.worktrees/issue-88\" ]" "no worktree"
    assert_equals "" "$(/usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" branch --list 'feature/issue-88')" "no branch"

    _fetch_run "$sb" 89 5 "$sb/net-bin" origin/other
    assert_true "[ $RUN_RC -ne 0 ]" "another missing base fails too"
    assert_contains "$RUN_STDERR" "invalid reference" "and git is what refuses it"
    assert_not_contains "$RUN_STDERR" "no origin/main" "but that advice is for the default only"

    # An origin that has a main this clone never fetched: the fetch creates the ref, so
    # the look has to come after it.
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git init -q --bare "$sb/remote.git"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" remote set-url origin "$sb/remote.git"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" config --local --unset protocol.allow
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" push -q --no-verify origin HEAD:refs/heads/main
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" update-ref -d refs/remotes/origin/main
    _fetch_run "$sb" 88 5
    assert_exit 0 "$RUN_RC" "the fetch gets origin/main: not refused"
    assert_not_contains "$RUN_STDERR" "no origin/main" "and no advice to set the base"
    assert_true "[ -d \"$sb/.worktrees/issue-88\" ]" "the worktree is created"
}

# Only a configured remote is fetched (#1388): a repo's librarian.toml may set the
# ref, and git takes a path (`..`) or a URL there just as readily.
test_worktree_new_base_fetch_needs_a_configured_remote() {
    local sb
    new_sandbox sb
    _fetch_set_remote "$sb"
    command mkdir -p "$sb/rec-bin"
    _fetch_rec_stub "$sb/rec-bin/git" "$(command -v git)" "$sb/fetch.log"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" branch topic/base
    _fetch_run "$sb" 98 5 "$sb/rec-bin" "topic/base"
    assert_exit 0 "$RUN_RC" "a local branch with a slash still works as the base"
    assert_true "[ -d \"$sb/.worktrees/issue-98\" ]" "and the worktree is created"
    assert_contains "$RUN_STDERR" "'topic' is not a configured remote" "the skipped fetch is announced"
    _fetch_run "$sb" 99 5 "$sb/rec-bin" "../main"
    assert_true "[ $RUN_RC -ne 0 ]" "a path as the remote part fails the run"
    # A partial name is not a match: origin is configured, `orig` and `.rigin` are not.
    _fetch_run "$sb" 99 5 "$sb/rec-bin" "orig/main"
    assert_contains "$RUN_STDERR" "'orig' is not a configured remote" "orig: the run reached the check"
    _fetch_run "$sb" 99 5 "$sb/rec-bin" ".rigin/main"
    assert_contains "$RUN_STDERR" "'.rigin' is not a configured remote" ".rigin: the run reached the check"
    assert_true "[ ! -e \"$sb/fetch.log\" ]" "git fetch never ran"
}

# The branch part is one word of `git fetch`, which reads it as a refspec: a repo's
# librarian.toml could otherwise overwrite a local branch (#1388). Real git and a
# real remote, so the control proves that this fixture can move the branch.
test_worktree_new_base_fetch_takes_no_refspec() {
    local sb before spec n=101
    new_sandbox sb
    _refspec_git() { /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${sb:?}" "$@"; }
    _refspec_git init -q --bare "$sb/remote.git"
    _refspec_git remote add origin "$sb/remote.git"
    _refspec_git branch victim
    before="$(_refspec_git rev-parse victim)"
    _refspec_git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false \
        commit -q --allow-empty -m other
    _refspec_git push -q --no-verify origin HEAD:refs/heads/evil
    for spec in "+refs/heads/evil:refs/heads/victim" "refs/heads/evil:refs/heads/victim" "+evil"; do
        _fetch_run "$sb" "$n" 5 "" "origin/$spec"
        assert_true "[ $RUN_RC -ne 0 ]" "$spec: not a base to fork from"
        assert_contains "$RUN_STDERR" "'$spec' is not a branch name" "$spec: the skipped fetch is announced"
        assert_equals "$before" "$(_refspec_git rev-parse victim)" "$spec: the local branch did not move"
        n=$((n + 1))
    done
    _refspec_git fetch -q -- origin "+refs/heads/evil:refs/heads/victim"
    assert_true "[ '$before' != '$(_refspec_git rev-parse victim)' ]" "control: git itself would have moved it"
    # An operator's expression still forks from the local ref, unfetched.
    _refspec_git update-ref refs/remotes/origin/main HEAD
    _fetch_run "$sb" "$n" 5 "" "origin/main~1"
    assert_exit 0 "$RUN_RC" "a revision expression still works as the base"
    assert_equals "$before" "$(_refspec_git rev-parse "feature/issue-$n")" "and is the commit it names"
}

# _fetch_dash_remote <sandbox> — configure a remote named `-evil`. `git remote add`
# refuses the name, but a hand-edited .git/config can hold it.
_fetch_dash_remote() {
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${1:?}" config --local remote.-evil.url "https://github.com/acme/widget.git"
}

# A dash-led GOLEM_BASE_REF (#1363) must reach git as an OPERAND, never parse
# as an option — `--upload-pack=` is exactly that shape. Operator-controlled
# config, so low severity. Three runs:
#   - `-evil/main` on the BOUNDED and the UNBOUNDED arm: each fetch records the
#     remote after `--`, and `worktree add -- -evil/main` then refuses it as an
#     invalid reference, so the run fails and no worktree appears;
#   - slash-less `-f`, which skips the fetch arm entirely: without `--` on
#     `worktree add` it parsed as --force and forked from HEAD at exit 0.
test_worktree_new_base_fetch_dash_remote_is_not_an_option() {
    local sb
    new_sandbox sb
    _fetch_set_remote "$sb"
    _fetch_dash_remote "$sb"
    command mkdir -p "$sb/rec-bin"
    _fetch_rec_stub "$sb/rec-bin/git" "$(command -v git)" "$sb/fetch.log"
    _fetch_run "$sb" 99 5 "$sb/rec-bin" "-evil/main"
    assert_equals "0|fetch --quiet -- -evil main" \
        "$(command cat "$sb/fetch.log" 2>/dev/null)" \
        "bounded arm: a dash-led remote is passed after --, not as an option"
    assert_true "[ $RUN_RC -ne 0 ]" "bounded arm: a dash-led base ref fails the run"
    assert_true "[ ! -d \"$sb/.worktrees/issue-99\" ]" \
        "bounded arm: no worktree is forked from a dash-led base ref"
    assert_contains "$RUN_OUT" "invalid reference: -evil/main" \
        "bounded arm: the failure is worktree add refusing the ref after --"

    new_sandbox sb
    _fetch_set_remote "$sb"
    _fetch_dash_remote "$sb"
    _fetch_nosleep_farm "$sb"
    _fetch_run_unbounded "$sb" 99 "-evil/main"
    assert_contains "$RUN_OUT" "cannot bound the base-ref fetch" \
        "unbounded arm: the fixture really took the fallback"
    assert_equals "0|fetch --quiet -- -evil main" \
        "$(command cat "$sb/fetch.log" 2>/dev/null)" \
        "unbounded arm: a dash-led remote is passed after --, not as an option"
    assert_true "[ $RUN_RC -ne 0 ]" "unbounded arm: a dash-led base ref fails the run"
    assert_true "[ ! -d \"$sb/.worktrees/issue-99\" ]" \
        "unbounded arm: no worktree is forked from a dash-led base ref"
    assert_contains "$RUN_OUT" "invalid reference: -evil/main" \
        "unbounded arm: the failure is worktree add refusing the ref after --"

    new_sandbox sb
    _fetch_set_remote "$sb"
    _fetch_run "$sb" 99 5 "" "-f"
    assert_true "[ $RUN_RC -ne 0 ]" "a slash-less dash-led base ref (-f) fails the run"
    assert_true "[ ! -d \"$sb/.worktrees/issue-99\" ]" \
        "-f is never read as worktree add's --force (no worktree forked from HEAD)"
    assert_contains "$RUN_OUT" "invalid reference: -f" \
        "worktree add received -f as a REF operand, after --"
}
