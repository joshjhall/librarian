# shellcheck shell=bash
# Shared sandbox plumbing for the golem/worktree helper-script test fragments
# (issue #564 — extracted from the 5,787-line tests/validate-golem-scripts.sh).
#
# Sourced by tests/validate-golem-scripts.sh BEFORE its area fragments under
# tests/golem-scripts/. Everything here is used by two or more fragments; a
# helper used by exactly one area stays in that area's file, so this library
# does not become the next monolith.
#
# The invariants these helpers carry (do not weaken them when editing):
#
#   * Every sandbox is a fresh `git init` under the module-level WORKDIR, so a
#     script's repo_root() resolves the sandbox and never the librarian checkout.
#   * Every git call and script invocation is wrapped in
#     `/usr/bin/env "${GIT_SCRUB[@]/#/-u}"` so git's hook-exported
#     environment (GIT_DIR / GIT_COMMON_DIR / ...) cannot pin repo_root to the
#     OUTER repo when the suite runs from a `git push` pre-push hook — the
#     failure mode root-caused in golem-gate-watch (PR #62).
#   * HOME is repointed at the sandbox, because worktree-new transitively seeds
#     trust into $HOME/.claude.json via seed-worktree-trust.sh; without the
#     override a sandbox run would write the operator's real config.
#   * GOLEM_CARGO_CACHE_DIR is pointed at a nonexistent path inside the sandbox,
#     so worktree-new.sh's cargo-target seed (#944) reads as UNSUITABLE and
#     no-ops. Without it the real default (/cache) is inherited: on any machine
#     where /cache happens to exist and be writable — every devcontainer — the
#     suite would WRITE THERE and every worktree-new test would gain an extra
#     output line. Same pin-the-ambient-dependency reasoning as GOLEM_PLUGIN_PROBE
#     and TMUX_TMPDIR; the seed's own tests set it explicitly instead.
#   * GOLEM_UV_CACHE_DIR likewise (#1091) — and here it guards a DELETE, not
#     just a write: worktree-rm.sh removes <it>/issue-N on teardown.
#   * GOLEM_PLUGIN_PROBE is pointed at a nonexistent path, so golem-launch.sh's
#     plugin-resolvability guard (#946) reads as UNDETERMINABLE and skips. This
#     is the truthful setting, not a mute: HOME already points at an empty
#     sandbox with no plugin install, so a real probe there correctly finds
#     nothing — every `launch` in the suite would refuse with exit 3 and each
#     test's own subject would never run. Same reasoning as the TMUX_TMPDIR
#     isolation below: pin the ambient dependency so a test asserts its own
#     subject. A test that wants the guard ACTIVE overrides this with its own
#     stub (see 10-launch.sh's write_plugin_probe / _plugin_probe_run).
#
# The consts this file depends on (SCRIPTS, LAUNCH, REAL_BASH, GIT_SCRUB, ...)
# are defined by the entry point before it sources this file.

# shellcheck disable=SC2034  # WORKDIR / RUN_RC / RUN_OUT / TRANSCRIPT_* are read by the area fragments

# Module-level scratch dir, cleaned up once when the suite exits.
# Resolved to the PHYSICAL path: on macOS $TMPDIR is under /var, a symlink to
# /private/var, so `mktemp -d` returns /var/... while `git rev-parse
# --show-toplevel` (and realpath-based guards) report /private/var/... Code
# under test that prefix-matches the two spellings never matches (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
# A SHORT-rooted parent for tmux sockets. A unix socket path is capped at 104
# bytes (sun_path, darwin), and tmux appends `tmux-<uid>/default` to
# TMUX_TMPDIR. macOS $TMPDIR is itself ~49 chars, so a per-sandbox socket under
# WORKDIR reached 109 bytes and tmux failed with `error connecting to ...
# (File name too long)` — surfacing as unrelated-looking assertion failures (a
# spurious `WARNING:` from worktree-rm). Linux /tmp is short enough that this
# never bit (#932).
TMUX_ROOT="$(command mktemp -d /tmp/lgtmux.XXXXXX 2>/dev/null)" || TMUX_ROOT=""
trap 'command rm -rf "$WORKDIR" ${TMUX_ROOT:+"$TMUX_ROOT"}' EXIT
# worktree-rm.sh DELETES <GOLEM_UV_CACHE_DIR>/issue-N on teardown (#1091), and
# most worktree-rm tests call it directly rather than through run_in. Inherit
# the real default (/cache/venv) and a suite tearing down "issue 62" would
# rm -rf a real golem's venv on any machine that has one. Exported at module
# level so EVERY call site in every suite sourcing this file is hermetic, not
# just the ones that remembered a per-call pin.
export GOLEM_UV_CACHE_DIR="$WORKDIR/no-uv-cache"
# Same reason for the post-remove hook (#1092): an operator who exports
# GOLEM_POST_REMOVE_HOOK for their own repo would otherwise have it run on every
# sandbox teardown — against a sandbox root it was never written for. Cases that
# exercise the hook set it per call.
export GOLEM_POST_REMOVE_HOOK=""
# The caller's orchestrator identity (golem-owner.sh, #1360). Every write a
# golem script makes is ownership-guarded, and a Claude Code Bash tool EXPORTS
# CLAUDE_CODE_SESSION_ID — so a suite run from a session would judge each
# sandbox golem against the operator's real id: any stubbed `has-session`, or a
# planted golem-N.json cache with no `orchestrator`, reads as an unknown-owner
# golem and every guarded write is refused (exit 4). Red locally, green in CI,
# which never exports it. Unset ONCE, here, rather than `-u`'d in the run
# helpers: a case that wants an identity passes it as a call prefix
# (`GOLEM_ORCHESTRATOR=orch-a run_in ...`), and a per-call `env -u` inside the
# helper would silently strip exactly that.
unset CLAUDE_CODE_SESSION_ID GOLEM_ORCHESTRATOR

# new_sandbox <varname>
# Creates a fresh git repo sandbox with one seed commit (so HEAD exists and can
# serve as GOLEM_BASE_REF), a `.worktrees/.status/` dir, and an empty `{}` at
# <sandbox>/.claude.json (the seed-trust target HOME is pointed at). Assigns the
# sandbox path to the caller's named variable. `git init` + the seed commit run
# with the git environment scrubbed so the sandbox is hermetic under a hook.
new_sandbox() {
    local __out="$1" dir
    dir="$(command mktemp -d "$WORKDIR/sandbox.XXXXXX")" || return 1
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${dir:?}" init -q 2>/dev/null || return 1
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${dir:?}" config user.email "test@example.com"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${dir:?}" config user.name "Test"
    command printf 'seed\n' >"$dir/seed.txt"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${dir:?}" add seed.txt 2>/dev/null
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${dir:?}" -c commit.gpgsign=false commit -qm seed 2>/dev/null || return 1
    command mkdir -p "$dir/.worktrees/.status"
    # Per-sandbox socket dir under the SHORT root (see TMUX_ROOT above), so the
    # per-sandbox isolation property is unchanged while the path stays under the
    # 104-byte socket cap. Assigned on EVERY new_sandbox call (never `local`, and
    # never left stale) so one sandbox's socket dir cannot leak into the next.
    # Falls back to the in-sandbox dir when the short root could not be made.
    if [ -n "$TMUX_ROOT" ]; then
        SANDBOX_TMUX_DIR="$(command mktemp -d "$TMUX_ROOT/s.XXXXXX")" ||
            SANDBOX_TMUX_DIR="$dir/.tmux"
    else
        SANDBOX_TMUX_DIR="$dir/.tmux"
    fi
    # An empty, per-sandbox tmux socket dir. Pointing TMUX_TMPDIR here makes
    # `tmux ls` find no server (so golem-status/attach see ZERO sessions),
    # isolating the tests from REAL golem-* tmux sessions on the host — without
    # it, golem-status.sh's `tmux ls` picks up live golems and the empty-state
    # branch never fires.
    command mkdir -p "$dir/.tmux"
    command printf '{}\n' >"$dir/.claude.json"
    printf -v "$__out" '%s' "$dir"
}

# Captured results of the most recent invocation.
RUN_RC=0
RUN_OUT=""

# run_in <sandbox-dir> <script> [args...]
# Invokes the script from within the sandbox (so repo_root resolves there) with
# the git environment scrubbed, GOLEM_* pinned to the sandbox's worktree/status
# dirs, HOME repointed at the sandbox (so the transitive seed-trust write cannot
# touch the real ~/.claude.json), and the local-file copy disabled. Captures
# combined stdout+stderr in RUN_OUT and the exit code in RUN_RC.
run_in() {
    local dir="$1" script="$2"
    shift 2
    RUN_RC=0
    RUN_OUT="$(cd "$dir" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            HOME="$dir" \
            GOLEM_PLUGIN_PROBE="$dir/no-plugin-probe" \
            TMUX= TMUX_TMPDIR="${SANDBOX_TMUX_DIR:-$dir/.tmux}" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_BASE_REF=HEAD \
            GOLEM_WORKTREE_LOCAL_FILES="" \
            GOLEM_CARGO_CACHE_DIR="$dir/no-cargo-cache" \
            GOLEM_UV_CACHE_DIR="$dir/no-uv-cache" \
            "$REAL_BASH" "$script" "$@" 2>&1)" || RUN_RC=$?
}

# inbox_in <sandbox> <inbox-args...>
# Run golem-inbox.sh from INSIDE the sandbox with the same GIT_SCRUB + status-dir
# env as run_in, so its inbox write/read resolves the sandbox repo (not the outer
# checkout). Used to seed inbox state for the golem-status annotation tests.
# GOLEM_INBOX_WAIT=0 so a `consume` with an answer present returns immediately.
inbox_in() {
    local dir="$1"
    shift
    (cd "$dir" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            HOME="$dir" \
            GOLEM_PLUGIN_PROBE="$dir/no-plugin-probe" \
            TMUX= TMUX_TMPDIR="${SANDBOX_TMUX_DIR:-$dir/.tmux}" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_INBOX_WAIT=0 GOLEM_INBOX_POLL=1 \
            "$REAL_BASH" "$INBOX" "$@" >/dev/null 2>&1) || true
}

# sb_session <sandbox> <N> — the repo-scoped tmux session name (#1357) the
# scripts under test derive for golem N of <sandbox>: config.sh's own
# golem_session_name, run from inside the sandbox so repo_root resolves exactly
# as theirs does. The SHAPE is pinned separately (31-config-session-name.sh);
# fixtures use this so they address the session the scripts really target.
sb_session() {
    (cd "$1" && . "$SCRIPTS/config.sh" && golem_session_name "$2")
}

# sb_repo_id <sandbox> — the repo key golem-launch.sh stamps as GOLEM_REPO
# (#1467): config.sh golem_repo_id resolved from inside <sandbox>.
sb_repo_id() {
    (cd "$1" && . "$SCRIPTS/config.sh" && golem_repo_id)
}

# assert_no_lossy_advice <output> <when> — no message may name a command that can
# lose unpushed commits (#1356). worktree-rm.sh is one: it deletes an issue's branch
# without checking that it is merged.
assert_no_lossy_advice() {
    local bad
    for bad in worktree-rm "branch -D" --force "delete it" "remove it first"; do
        assert_not_contains "$1" "$bad" "$2: the message does not say '$bad'"
    done
}

# plant_tmux_stub <sandbox> — write $sb/bin/tmux that appends its args to
# $sb/tmux-args.log then exits 0 (never spawns a session). Returns the dir to
# prepend to PATH via stdout is unnecessary; callers use "$sb/bin".
# Optional knobs: TMUX_STUB_ENV_LOG (dump env, #1125), TMUX_STUB_CMD_LOG (save
# new-session's LAST arg — the session command — verbatim, so a test can run it,
# #1153), TMUX_STUB_ARGV_LOG (new-session's args one per line, so a test can
# assert word BOUNDARIES a joined $* hides, #1159), TMUX_STUB_SHOW_ENV (the line
# `show-environment` prints; unset = no server, exit 1, #1176), TMUX_STUB_PROBE_TMP_LOG
# (TMPDIR listing at show-environment time, #1176), TMUX_STUB_SHOW_ENV_MODE
# (`silent` = a server that answers exit 0 with no output; `hang` = a probe that
# never returns, for the time bound, #1192), TMUX_STUB_VERSION (what
# `tmux -V` reports after `tmux `; default 3.5a, #1177), TMUX_STUB_VERSION_RC
# (`-V` exits with this status, printing nothing), TMUX_STUB_VERSION_MODE
# (`hang` = a `-V` that never returns, for the time bound, #1201), TMUX_STUB_RC
# (exit with this status instead of 0). Ownership (#1360): TMUX_STUB_SESSIONS
# (space-separated golem-N names; when set, `has-session -t =<name>` succeeds
# only for those and `ls` lists them), TMUX_STUB_OWNER (what
# `show-options -qv @golem_orchestrator` prints) and TMUX_STUB_STATUS_DIR (what
# `@golem_status_dir` prints). Unset, those calls fall through as before.
plant_tmux_stub() {
    local sb="$1"
    command mkdir -p "$sb/bin"
    command cat >"$sb/bin/tmux" <<'EOF'
#!/usr/bin/env bash
# Test stub: log argv, never start a real session.
printf '%s\n' "$*" >>"$TMUX_STUB_LOG"
# The env a real tmux would copy into its server's global env (#1125).
# Only new-session: a later tmux call must not overwrite the env under test.
[ "${1:-}" = new-session ] && [ -n "${TMUX_STUB_ENV_LOG:-}" ] && env >"$TMUX_STUB_ENV_LOG"
if [ "${1:-}" = new-session ] && [ -n "${TMUX_STUB_CMD_LOG:-}" ]; then
    for last in "$@"; do :; done
    printf '%s' "$last" >"$TMUX_STUB_CMD_LOG"
fi
[ "${1:-}" = new-session ] && [ -n "${TMUX_STUB_ARGV_LOG:-}" ] && printf '%s\n' "$@" >"$TMUX_STUB_ARGV_LOG"
# -V: a supported version unless a test supplies one or a failure (#1177).
if [ "${1:-}" = -V ]; then
    [ "${TMUX_STUB_VERSION_MODE:-}" = hang ] && exec sleep 30
    [ -n "${TMUX_STUB_VERSION_RC:-}" ] && exit "$TMUX_STUB_VERSION_RC"
    printf 'tmux %s\n' "${TMUX_STUB_VERSION:-3.5a}"
    exit 0
fi
# show-environment: no server (exit 1) unless a test supplies its line (#1176).
if [ "${1:-}" = show-environment ]; then
    # Snapshot TMPDIR's token files AT probe time, so a test can pin the order.
    [ -n "${TMUX_STUB_PROBE_TMP_LOG:-}" ] && ls "${TMPDIR:-/tmp}" >"$TMUX_STUB_PROBE_TMP_LOG" 2>/dev/null
    case "${TMUX_STUB_SHOW_ENV_MODE:-}" in
        silent) exit 0 ;;
        hang) exec sleep 30 ;;
    esac
    [ -n "${TMUX_STUB_SHOW_ENV:-}" ] || exit 1
    printf '%s\n' "$TMUX_STUB_SHOW_ENV"
    exit 0
fi
# Mirror real tmux (#1416): pane/window-target commands reject an exact-session
# `=name` without the trailing colon. A stub that accepted it is how #1360's
# stamps shipped broken against every real tmux. A bare name (#1417) is refused
# too: real tmux accepts it but prefix-matches a sibling golem when the named
# session is gone, so the stub treats it as the defect it is.
case "${1:-}" in
    set-option | show-options | display-message | send-keys | capture-pane)
        _prev=""
        for _a in "$@"; do
            if [ "$_prev" = -t ]; then
                case "$_a" in
                    =*:*) ;;
                    =*) printf "can't find pane: %s\n" "$_a" >&2; exit 1 ;;
                    *) printf "stub: bare -t %s prefix-matches; use =name: (#1417)\n" "$_a" >&2; exit 1 ;;
                esac
            fi
            _prev="$_a"
        done
        ;;
    # Session commands prefix-match a bare name too (#1417): demand the `=`.
    has-session | kill-session | attach | attach-session)
        _prev=""
        for _a in "$@"; do
            if [ "$_prev" = -t ]; then
                case "$_a" in
                    =*) ;;
                    *) printf "stub: bare -t %s prefix-matches; use =name (#1417)\n" "$_a" >&2; exit 1 ;;
                esac
            fi
            _prev="$_a"
        done
        ;;
esac
# Ownership lookups (golem-owner.sh, #1360) — answered only when a knob is set.
if [ "${1:-}" = has-session ] && [ -n "${TMUX_STUB_SESSIONS:-}" ]; then
    for s in $TMUX_STUB_SESSIONS; do
        [ "${3:-}" = "=$s" ] && exit 0
    done
    exit 1
fi
if [ "${1:-}" = ls ] && [ -n "${TMUX_STUB_SESSIONS:-}" ]; then
    for s in $TMUX_STUB_SESSIONS; do printf '%s: 1 windows\n' "$s"; done
    exit 0
fi
if [ "${1:-}" = show-options ] && [ -n "${TMUX_STUB_OWNER:-}${TMUX_STUB_STATUS_DIR:-}" ]; then
    case "$*" in
        *@golem_orchestrator*) [ -n "${TMUX_STUB_OWNER:-}" ] && printf '%s\n' "$TMUX_STUB_OWNER" ;;
        *@golem_status_dir*) [ -n "${TMUX_STUB_STATUS_DIR:-}" ] && printf '%s\n' "$TMUX_STUB_STATUS_DIR" ;;
    esac
    exit 0
fi
exit "${TMUX_STUB_RC:-0}"
EOF
    command chmod +x "$sb/bin/tmux"
}

# run_launch_auth <sandbox> [extra env KEY=VAL ...] — invoke `launch 7` with the
# tmux stub on PATH, rules-present settings, a real worktree dir, and both
# ANTHROPIC_* vars scrubbed. Extra positional args are prepended as env
# assignments. Captures RUN_RC / RUN_OUT; the tmux argv lands in $sb/tmux-args.log.
# TMPDIR is the sandbox, so the 0600 token file (#1153) lands at $sb/golem-auth.*
# — the stub never runs the session command that would delete it.
# The #1176 claude-PATH warning is off by default (CI hosts have no `claude`);
# a case that tests it passes GOLEM_SKIP_CLAUDE_PATH_CHECK= to re-enable it.
# RUN_LAUNCH_STDERR=<file> sends stderr there instead of merging it, so RUN_OUT
# holds stdout alone (#1176: proving a warning stays off stdout).
run_launch_auth() {
    local sb="$1"
    shift
    plant_tmux_stub "$sb"
    command mkdir -p "$sb/.worktrees/issue-7"
    command printf '{ "permissions": { "allow": ["Bash(tmux new-session:*)", "Bash(tmux ls:*)", "Bash(tmux kill-session:*)"] } }\n' >"$sb/proj-settings.json"
    command printf '{}\n' >"$sb/global-settings.json"
    # -uBASH_ENV is load-bearing: in the devcontainer BASH_ENV points at
    # /etc/bash_env, which every non-interactive bash sources — and its
    # /etc/bashrc.d/ scripts (a) hard-RESET $PATH (shadowing the $sb/bin stub
    # tmux with the real one) and (b) re-source the real op-secrets cache
    # (leaking a real ANTHROPIC_AUTH_TOKEN into the child, defeating the token
    # scrub). Both would corrupt these PATH/env-sensitive cases; unsetting it
    # makes the sandbox hermetic (see the devcontainer-bash-env-path-reset note).
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            -uANTHROPIC_AUTH_TOKEN -uANTHROPIC_BASE_URL \
            -uOP_ANTHROPIC_AUTH_TOKEN_REF \
            -uBASH_ENV \
            HOME="$sb" \
            GOLEM_PLUGIN_PROBE="$sb/no-plugin-probe" \
            PATH="$sb/bin:$PATH" \
            TMUX= TMUX_TMPDIR="${SANDBOX_TMUX_DIR:-$sb/.tmux}" \
            TMUX_STUB_LOG="$sb/tmux-args.log" \
            TMPDIR="$sb" \
            GOLEM_SKIP_CLAUDE_PATH_CHECK=1 \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            CLAUDE_PROJECT_SETTINGS=proj-settings.json \
            CLAUDE_GLOBAL_SETTINGS="$sb/global-settings.json" \
            "$@" \
            "$REAL_BASH" "$LAUNCH" launch 7 2>"${RUN_LAUNCH_STDERR:-/dev/stdout}")" || RUN_RC=$?
}

# _seed_failing_ref_hook <sandbox> <out-hooksdir-var>
# Writes a hooks dir containing a `reference-transaction` hook that ALWAYS fails,
# and returns its path via the named out-var. Injected as core.hooksPath, this
# hook aborts ANY git ref mutation (worktree add -b, branch -D) with
# "update aborted by the reference-transaction hook" (verified rc≠0) — so it is a
# DISCRIMINATING taint for the mutation-level scrub tests below: unscrubbed, the
# script's own `git worktree add`/`branch -D` fires the hook and fails; scrubbed,
# the injection is gone and the mutation runs clean. A nonexistent hooksPath would
# NOT discriminate (git silently finds no hook and proceeds), so the hook must
# exist and actively fail.
# Internal local is `hdir`, deliberately NOT the caller's out-var name (`hooks`):
# `printf -v "$__out"` resolves against the current scope, so an internal `hooks`
# would shadow and overwrite the caller's local instead of exporting the path back
# (the same pitfall _make_super_with_submodule sidesteps with its `sup`).
_seed_failing_ref_hook() {
    local __out="$2" hdir="$1/evil-hooks"
    command mkdir -p "$hdir"
    command printf '#!/bin/sh\nexit 1\n' >"$hdir/reference-transaction" # lint-allow-path: shebang in generated fixture-script data
    command chmod +x "$hdir/reference-transaction"
    printf -v "$__out" '%s' "$hdir"
}

# _make_super_with_submodule <out-super-var>
# Builds a superproject sandbox (git repo + one commit + .worktrees/.status +
# .tmux + {} .claude.json + a $super/.gitconfig enabling file:// submodules) that
# embeds an inner submodule "mod" carrying a marker bin/fix.sh, and assigns the
# superproject path to the caller's named variable. Returns 1 on any git failure
# and, distinctly, prints a SKIP sentinel + returns 2 when `git submodule add` is
# unavailable (old git / file protocol disallowed) so the caller can skip_test.
# Shared by the worktree-new populate test and the worktree-rm teardown tests.
_make_super_with_submodule() {
    # Internal locals are `inner`/`sup`, deliberately NOT the caller's out-var
    # name (`super`): `printf -v "$__out"` at the end resolves against the current
    # scope, so an internal `super` would shadow and overwrite the caller's local
    # instead of exporting the path back (the pitfall new_sandbox sidesteps with
    # its `dir`).
    local __out="$1" inner sup
    inner="$(command mktemp -d "$WORKDIR/smsub.XXXXXX")" || return 1
    sup="$(command mktemp -d "$WORKDIR/smsuper.XXXXXX")" || return 1
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${inner:?}" init -q 2>/dev/null || return 1
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${inner:?}" config user.email "test@example.com"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${inner:?}" config user.name "Test"
    command mkdir -p "$inner/bin"
    command printf '#!/bin/sh\n' >"$inner/bin/fix.sh" # lint-allow-path: shebang in generated fixture-script data
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${inner:?}" add bin/fix.sh 2>/dev/null
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${inner:?}" -c commit.gpgsign=false commit -qm seed 2>/dev/null || return 1
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${sup:?}" init -q 2>/dev/null || return 1
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${sup:?}" config user.email "test@example.com"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${sup:?}" config user.name "Test"
    command printf 'main\n' >"$sup/app.txt"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${sup:?}" add app.txt 2>/dev/null
    if ! /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${sup:?}" -c protocol.file.allow=always -c commit.gpgsign=false \
        submodule add -q "$inner" mod 2>/dev/null; then
        return 2
    fi
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${sup:?}" -c commit.gpgsign=false commit -qm "add mod" 2>/dev/null || return 1
    command mkdir -p "$sup/.worktrees/.status" "$sup/.tmux"
    command printf '{}\n' >"$sup/.claude.json"
    # A submodule clone reads the invoking user's GLOBAL config (not the
    # superproject's repo-local config), and run_in pins HOME=$dir, so put
    # protocol.file.allow here to let the file:// submodule clone succeed. Only needed
    # without GIT_ALLOW_PROTOCOL=file (hermetic-env.sh), which outranks it.
    command printf '[protocol "file"]\n\tallow = always\n' >"$sup/.gitconfig"
    printf -v "$__out" '%s' "$sup"
    return 0
}

# gate_age_unit <outvar> <sandbox> <golem> <feed> <jq_mode>
#   Source $STATUS inside the sandbox (GIT_*/GOLEM_* scrubbed, HOME pinned, like
#   run_in) and call _gate_age_suffix <golem> <feed>, capturing its stdout into
#   the caller's named variable. <jq_mode> "nojq" stubs jq off PATH (bash-only
#   PATH, BASH_ENV unset so /etc/bash_env cannot restore it — mirrors
#   validate-golem-notify.sh's run_notify nojq); "jq" leaves PATH intact. The
#   source guard means sourcing runs only the helper defs, not the drive.
# The internal capture var is prefixed (`_gau_out`, not `out`) so it can't shadow
# the caller's chosen output variable: `printf -v "$__out"` would otherwise set
# this function's local instead of the caller's, leaving the caller unbound under
# `set -u` when it passes the name `out`.
gate_age_unit() {
    local __out="$1" dir="$2" golem="$3" feed="$4" jq_mode="$5" _gau_out
    if [ "$jq_mode" = "nojq" ]; then
        local stub="$dir/stub-bin"
        command mkdir -p "$stub"
        command ln -sf "$REAL_BASH" "$stub/bash"
        _gau_out="$(cd "$dir" &&
            /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
                PATH="$stub" HOME="$dir" \
                GOLEM_PLUGIN_PROBE="$dir/no-plugin-probe" \
                GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
                "$REAL_BASH" -c 'source "$1"; _gate_age_suffix "$2" "$3"' \
                _ "$STATUS" "$golem" "$feed" 2>/dev/null || true)"
    else
        _gau_out="$(cd "$dir" &&
            /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
                HOME="$dir" \
                GOLEM_PLUGIN_PROBE="$dir/no-plugin-probe" \
                GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
                "$REAL_BASH" -c 'source "$1"; _gate_age_suffix "$2" "$3"' \
                _ "$STATUS" "$golem" "$feed" 2>/dev/null || true)"
    fi
    printf -v "$__out" '%s' "$_gau_out"
}

# run_in_watch <sandbox> <sweeps> <interval> [env KEY=VAL ...] -- <args...>
# Like run_in but for the never-terminating --watch loop: runs golem-status.sh for
# exactly <sweeps> sweeps. A stub `sleep` counts them and ends the loop after the
# last one, so nothing waits in real time and a slow render cannot fail a test
# (#1900). $WATCH_BETWEEN, when set, is a shell snippet run in the sandbox after
# each sweep but the last, for a case that needs something to change in between.
#
# Only a sleep of exactly <interval> counts as a sweep. Any other really sleeps:
# a child's own (#1910), or a loop that waits the wrong time, which then fails at
# the limit. Pick an <interval> that no child of the loop would sleep.
#
# RUN_OUT is the combined output. RUN_RC is 0 only when every sweep was reached,
# 124 when $WATCH_LIMIT seconds (default 60) passed first. WATCH_NOTE says how far
# the loop got: put it in the exit assertion's message.
run_in_watch() {
    local dir="$1" sweeps="$2" every="$3" stub real_sleep swept=0 limit="${WATCH_LIMIT:-60}"
    shift 3
    local extra_env=()
    while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
        extra_env+=("$1")
        shift
    done
    shift # drop the `--`
    stub="$(command mktemp -d "$WORKDIR/watch.XXXXXX")" || return 1
    command printf '%s\n' "${WATCH_BETWEEN:-:}" >"$stub/between"
    real_sleep="$(command -v sleep)" || return 1
    # The loop runs `sleep` directly, so the stub's PPID is the loop.
    command cat >"$stub/sleep" <<EOF
#!/usr/bin/env bash
[ "\$*" = "$every" ] || exec "$real_sleep" "\$@"
echo swept >>"$stub/sweeps"
if [ "\$(wc -l <"$stub/sweeps")" -ge "$sweeps" ]; then
    kill -TERM "\$PPID"
    exit 0
fi
. "$stub/between"
EOF
    command chmod +x "$stub/sleep"
    RUN_RC=0
    # bin/bounded-run.sh, not GNU `timeout`, which base macOS lacks (#543/#932). It
    # stays outside the stubbed PATH because its own watchdog sleeps too.
    RUN_OUT="$(cd "$dir" && . "$REPO_ROOT/bin/bounded-run.sh" &&
        bounded_run "$limit" /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
            HOME="$dir" \
            PATH="$stub:$PATH" \
            GOLEM_PLUGIN_PROBE="$dir/no-plugin-probe" \
            TMUX= TMUX_TMPDIR="${SANDBOX_TMUX_DIR:-$dir/.tmux}" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_BASE_REF=HEAD \
            GOLEM_WORKTREE_LOCAL_FILES="" \
            ${extra_env[@]+"${extra_env[@]}"} \
            "$REAL_BASH" "$STATUS" "$@" 2>&1)" || RUN_RC=$?
    [ ! -e "$stub/sweeps" ] || swept="$(command wc -l <"$stub/sweeps" | command tr -d ' ')"
    WATCH_NOTE="finished $swept of $sweeps sweeps of ${every}s, limit ${limit}s"
    if [ "$swept" -ge "$sweeps" ] && [ "$RUN_RC" = 143 ]; then
        RUN_RC=0 # ended by the stub
    elif [ "$RUN_RC" = 0 ]; then
        RUN_RC=1 # a watch loop never ends by itself
    fi
}

# slug_for <abs-worktree-path> — the Claude Code project-dir slug for a worktree:
# its absolute path with every character but an ASCII letter or digit replaced by
# `-`, as in transcript-dir.sh, so fixtures land where the script looks. It does
# not cut and hash a name over 200 characters: keep sandbox paths short.
slug_for() {
    local p="$1"
    command echo "${p//[!a-zA-Z0-9]/-}"
}

# plant_transcript <sandbox> <issue-N> <jsonl-body> — write a Claude Code session
# transcript for the sandbox's issue-N worktree under a fake projects base
# ($sb/projects), so golem-token-scrape.sh (CLAUDE_PROJECTS_DIR pointed there)
# resolves it. The body is raw JSONL (one record per line).
plant_transcript() {
    local sb="$1" n="$2" body="$3"
    local wt="$sb/.worktrees/issue-$n"
    local slug dir
    slug="$(slug_for "$wt")"
    dir="$sb/projects/$slug"
    command mkdir -p "$dir"
    command printf '%s\n' "$body" >"$dir/session.jsonl"
}

# --- background-work registry fixtures (issue #949) -------------------------
#
# IDENTITY MUST BE UNSET IN EVERY RUNNER BELOW, and this is the first thing to
# know about them. golem-work.sh derives a golem id from $GOLEM_ID, else the
# worktree basename, else $AGENT_ID — and THIS SUITE MAY ITSELF BE RUNNING INSIDE
# A LIVE GOLEM, whose launch stamped GOLEM_ID into the environment. A runner that
# inherits it files every fixture under the RUNNER's id, so the assertions pass
# while testing the harness's identity rather than the code's derivation. One of
# the two fixture defects that sank the withdrawn first attempt was exactly this.
# The `-u` list below is therefore load-bearing, not hygiene.
WORK_ID_SCRUB=(GOLEM_ID AGENT_ID)

# make_golem_worktree <sandbox> <issue-N> [worktree-dir]
# Add a REAL linked git worktree at <worktree-dir>/issue-N (default .worktrees)
# and echo its absolute path.
#
# `git worktree add`, NOT `mkdir`, and that is the second fixture defect from the
# withdrawn attempt. The id derivation reads `git rev-parse --show-toplevel`, and
# the observer's status-dir derivation reads `git rev-parse --git-common-dir`;
# BOTH only answer correctly from a genuine linked worktree. A mkdir-ed directory
# resolves to the SANDBOX root instead, so the fixture silently exercises a
# different code path than production and passes.
#
# <worktree-dir> is a parameter because the multi-segment case (`nested/worktrees`)
# is precisely where the withdrawn grandparent-derivation defect hid: a fixture
# that can only build the default single-segment layout cannot reach it.
make_golem_worktree() {
    local sb="$1" n="$2" wtdir="${3:-.worktrees}"
    command mkdir -p "$sb/$wtdir"
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        git -C "${sb:?}" worktree add -q "$sb/$wtdir/issue-$n" -b "issue-$n" >/dev/null 2>&1 || return 1
    command echo "$sb/$wtdir/issue-$n"
}

# dead_pid <varname> — assign a pid that is verified NOT signalable right now.
# Returns 1 if it cannot obtain one, so the caller can skip rather than assert
# against a precondition that does not hold.
#
# WHY THIS EXISTS RATHER THAN AN INLINE `(exit 0) & dead=$!; wait`. That idiom
# looks deterministic and is not: it asserts a fact about the OS — "this pid is
# now gone" — that the test does not control. Under a long suite that forks
# thousands of processes, the number can be live again by the time it is read.
# Measured: the dead-pid reap case passed three consecutive full runs and then
# failed the fourth with `Expected: '0' / Actual: '1'`, i.e. the entry was kept
# because its pid answered `kill -0`.
#
# A flaky test here is worse than elsewhere, because this one guards a BOUND:
# a red run reads as "the reaper is broken" and a green run as "the reaper
# works", when neither was actually measured. So the precondition is CHECKED —
# allocate, reap, confirm it is unsignalable, and retry a bounded number of
# times — which makes the assertion that follows about the code under test
# rather than about process-table luck.
#
# Deliberately NOT a large out-of-range constant (pid_max + 1). That is
# genuinely unsignalable on Linux, but pid_max is not portable to the macOS
# target this repo supports, and a pid that could never have existed also would
# not exercise the reaper's real input.
dead_pid() {
    local __out="$1" _p _try=0
    while [ "$_try" -lt 20 ]; do
        (exit 0) &
        _p=$!
        wait "$_p" 2>/dev/null || true
        if ! kill -0 "$_p" 2>/dev/null; then
            printf -v "$__out" '%s' "$_p"
            return 0
        fi
        _try=$((_try + 1))
    done
    return 1
}

# live_pid <varname> — start a long-lived child and assign its pid, VERIFIED
# signalable. Returns 1 if it cannot obtain one. The caller must
# `kill`/`wait` the pid when done.
#
# The mirror of dead_pid, and needed for the same reason. `command sleep 30 &
# live=$!` assumes the child is running by the time the assertion reads it; if
# the fork failed or the child was reaped early, the registry entry is dropped
# and the test reports "the reaper ate a live entry" when nothing of the sort
# happened. Checking is one `kill -0`, and it converts a spurious red into an
# honest skip.
live_pid() {
    local __out="$1" _p
    command sleep 30 &
    _p=$!
    if kill -0 "$_p" 2>/dev/null; then
        printf -v "$__out" '%s' "$_p"
        return 0
    fi
    kill "$_p" 2>/dev/null || true
    wait "$_p" 2>/dev/null || true
    return 1
}

# plant_work_registry <sandbox> <golem-id> <jsonl-body> [status-dir]
# Write a background-work registry where golem-work.sh resolves it. <status-dir>
# is sandbox-relative and defaults to .worktrees/.status.
#
# An EMPTY body writes an EMPTY FILE, deliberately distinct from writing NO file:
# both must read as "nothing open", and having both fixtures is what pins the
# fail-soft contract rather than assuming it.
plant_work_registry() {
    local sb="$1" golem="$2" body="$3" sd="${4:-.worktrees/.status}"
    local dir="$sb/$sd"
    command mkdir -p "$dir"
    if [ -n "$body" ]; then
        command printf '%s\n' "$body" >"$dir/$golem.work.jsonl"
    else
        : >"$dir/$golem.work.jsonl"
    fi
}

# work_register_line <id> <kind> <desc> <started_epoch> [pid] [max_age] [golem]
# One `register` event in the shape the real writer emits. Built here rather than
# hand-typed per test so a schema change lands in ONE place; `started_epoch` is a
# parameter because the age-out bound is exactly what several cases exercise.
work_register_line() {
    local id="$1" kind="$2" desc="$3" epoch="$4" pid="${5:-}" max_age="${6:-}"
    local golem="${7:-golem-42}" extra=""
    [ -n "$pid" ] && extra="$extra,\"pid\":$pid"
    [ -n "$max_age" ] && extra="$extra,\"max_age\":$max_age"
    command printf '{"event":"register","id":"%s","golem":"%s","kind":"%s","description":"%s","started":"2026-01-01T00:00:00Z","started_epoch":%s%s}' \
        "$id" "$golem" "$kind" "$desc" "$epoch" "$extra"
}

# run_scrape <sandbox> <worktree-arg> — invoke golem-token-scrape.sh with the
# projects base pointed at the sandbox's fake $sb/projects. Captures RUN_RC/RUN_OUT.
run_scrape() {
    local sb="$1" arg="$2"
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            HOME="$sb" \
            GOLEM_PLUGIN_PROBE="$sb/no-plugin-probe" \
            CLAUDE_PROJECTS_DIR="$sb/projects" \
            "$REAL_BASH" "$SCRAPE" "$arg" 2>&1)" || RUN_RC=$?
}

# run_status_scrape <sandbox> [args...] — like run_in for golem-status.sh but with
# CLAUDE_PROJECTS_DIR pointed at the sandbox's fake projects base so the token
# scrape resolves planted transcripts. Captures RUN_RC/RUN_OUT.
run_status_scrape() {
    local sb="$1"
    shift
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        # CONTEXT_BUDGET_* are tuning knobs config.sh EXPORTS, so a parent session
        # can hand down a stale value (observed: the pre-#1056 floor 91000) that
        # wins over the script's `:=` default and fails the default-value
        # assertions locally only. Scrubbed so a case sets them explicitly via
        # its trailing VAR=VAL args, which are applied after these unsets.
        # CLAUDE_CODE_SESSION_ID is scrubbed for the same reason (#1278): the
        # running session exports its own, which would steer a self-check toward
        # a real transcript under ~/.claude rather than the sandbox's.
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uCONTEXT_BUDGET_FLOOR -uCONTEXT_BUDGET_THRESHOLD \
            -uCLAUDE_CODE_SESSION_ID \
            HOME="$sb" \
            GOLEM_PLUGIN_PROBE="$sb/no-plugin-probe" \
            TMUX= TMUX_TMPDIR="${SANDBOX_TMUX_DIR:-$sb/.tmux}" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR=.worktrees/.status \
            GOLEM_BASE_REF=HEAD \
            GOLEM_WORKTREE_LOCAL_FILES="" \
            CLAUDE_PROJECTS_DIR="$sb/projects" \
            "$REAL_BASH" "$STATUS" "$@" 2>&1)" || RUN_RC=$?
}

# A transcript body with mixed sidechain records mirroring the REAL on-disk shape:
# Claude Code writes one line per assistant CONTENT BLOCK, all sharing the turn's
# message.id and repeating the same output_tokens. Here turn "m1" spans THREE
# blocks (output_tokens 100 x3 — must be counted ONCE) and turn "m2" is one block
# (50), for a correct top-level total of 150. One SUB-WORKFLOW record
# (output_tokens 999) MUST be excluded; a summary record carries no usage. A
# naive per-line sum would wrongly count 100x3 + 50 = 350 — so this fixture pins the
# message.id dedup (bug caught in #371 pre-PR review).
TRANSCRIPT_MIXED='{"isSidechain":false,"message":{"id":"m1","usage":{"output_tokens":100}}}
{"isSidechain":false,"message":{"id":"m1","usage":{"output_tokens":100}}}
{"isSidechain":false,"message":{"id":"m1","usage":{"output_tokens":100}}}
{"isSidechain":true,"message":{"id":"s1","usage":{"output_tokens":999}}}
{"isSidechain":false,"message":{"id":"m2","usage":{"output_tokens":50}}}
{"type":"summary"}'

# --- context-budget.sh fixtures (#784) --------------------------------------
#
# These pin the POINT-READING contract: context size is the LAST top-level
# record's input side, NOT a sum over the transcript (the opposite of
# golem-token-scrape.sh, which sums). Every fixture below is built so that a
# summing regression produces a DIFFERENT number than the correct answer — a
# fixture whose sum happens to equal its last record would pass under both
# implementations and pin nothing.
#
# Last top-level record: 10000 + 140000 + 10000 = 160000 (91% of the 175000
# default → `advise`). The earlier top-level record totals 60000 and the
# sidechain totals 900000: a naive SUM would give 1120000 and a
# top-level-but-summing regression 220000 — both far from 160000, so either
# error is caught. The trailing `{"type":"summary"}` record models the real
# on-disk tail, which carries no usage: reading `.[-1]` blindly instead of the
# last USAGE-bearing record would find no reading at all and wrongly exit 2.
TRANSCRIPT_CTX_ADVISE='{"isSidechain":false,"message":{"id":"c1","usage":{"input_tokens":10000,"cache_read_input_tokens":40000,"cache_creation_input_tokens":10000}}}
{"isSidechain":true,"message":{"id":"s1","usage":{"input_tokens":100000,"cache_read_input_tokens":800000}}}
{"isSidechain":false,"message":{"id":"c2","usage":{"input_tokens":10000,"cache_read_input_tokens":140000,"cache_creation_input_tokens":10000}}}
{"type":"summary"}'

# Last top-level record: 5000 + 15000 = 20000 (11% → `ok`). Deliberately has a
# LARGER earlier record (300000) so a regression that reads the FIRST match, or
# the max, or the sum lands in `handoff` instead of `ok` — an inverted verdict,
# the loudest possible failure.
TRANSCRIPT_CTX_OK='{"isSidechain":false,"message":{"id":"c1","usage":{"input_tokens":100000,"cache_read_input_tokens":200000}}}
{"isSidechain":false,"message":{"id":"c2","usage":{"input_tokens":5000,"cache_read_input_tokens":15000}}}
{"type":"summary"}'

# Last top-level record: 200000 + 100 = 200100 (114% → `handoff`).
TRANSCRIPT_CTX_HANDOFF='{"isSidechain":false,"message":{"id":"c1","usage":{"input_tokens":100,"cache_read_input_tokens":200000}}}
{"type":"summary"}'

# A transcript with a malformed/partial TRAILING line, as captured mid-write. The
# `fromjson?` guard must skip it and read the last COMPLETE record (150000), not
# fail the whole parse.
TRANSCRIPT_CTX_PARTIAL='{"isSidechain":false,"message":{"id":"c1","usage":{"input_tokens":50000,"cache_read_input_tokens":100000}}}
{"isSidechain":false,"message":{"id":"c2","usa'

# A transcript whose only usage-bearing records are SUB-WORKFLOWS. There is no
# top-level reading at all, so this must FAIL LOUD (exit 2) rather than report 0
# — a silent 0 would say "plenty of headroom" for a session whose real size is
# unknown, suppressing a handoff that may be due. Note this differs from the
# token scrape's contract for the same shape, where 0 is a real answer ("no
# output produced yet"); absence and zero are the same number for a sum and
# different states for a point reading.
TRANSCRIPT_CTX_NO_TOPLEVEL='{"isSidechain":true,"message":{"id":"s1","usage":{"input_tokens":100000,"cache_read_input_tokens":50000}}}
{"type":"summary"}'

# run_ctx_budget <sandbox> <worktree-arg> [env-assignments...] — invoke
# context-budget.sh with the projects base pointed at the sandbox's fake
# $sb/projects. Trailing VAR=VAL arguments are passed into the script's
# environment, so a test can override the threshold/floor knobs. Captures
# RUN_RC/RUN_OUT.
run_ctx_budget() {
    local sb="$1" arg="$2"
    shift 2
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        # CONTEXT_BUDGET_* are tuning knobs config.sh EXPORTS, so a parent session
        # can hand down a stale value (observed: the pre-#1056 floor 91000) that
        # wins over the script's `:=` default and fails the default-value
        # assertions locally only. Scrubbed so a case sets them explicitly via
        # its trailing VAR=VAL args, which are applied after these unsets.
        # CLAUDE_CODE_SESSION_ID is scrubbed for the same reason (#1278): the
        # running session exports its own, which would steer a self-check toward
        # a real transcript under ~/.claude rather than the sandbox's.
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uCONTEXT_BUDGET_FLOOR -uCONTEXT_BUDGET_THRESHOLD \
            -uCLAUDE_CODE_SESSION_ID \
            HOME="$sb" \
            GOLEM_PLUGIN_PROBE="$sb/no-plugin-probe" \
            CLAUDE_PROJECTS_DIR="$sb/projects" \
            "$@" \
            "$REAL_BASH" "$CTX_BUDGET" check "$arg" 2>&1)" || RUN_RC=$?
}

# A transcript whose every usage-bearing record is a SUB-WORKFLOW (isSidechain
# true) — no top-level output yet. The scrape's `add // 0` must yield the
# documented `0`, and golem-status must render "0 tokens (first reading)", NOT
# "tokens unknown" (a real 0 is a digit, distinct from an empty/failed scrape).
TRANSCRIPT_ALL_SIDECHAIN='{"isSidechain":true,"message":{"id":"s1","usage":{"output_tokens":100}}}
{"isSidechain":true,"message":{"id":"s2","usage":{"output_tokens":50}}}
{"type":"summary"}'

# iso_ago <seconds> — an ISO-8601 Z timestamp <seconds> in the past, in the same
# %FT%TZ shape golem-status.sh's _now_iso writes. Uses the same GNU-then-BSD
# `date` toolchain the script's _iso_to_epoch parses, so a seeded anchor maps
# back to a frozen-duration in the expected band. Prints nothing on failure.
iso_ago() {
    local n="$1" now past
    now="$(command date -u +%s)"
    past=$((now - n))
    command date -u -d "@$past" +%FT%TZ 2>/dev/null && return 0 # lint-allow-gnu-flag: GNU form, BSD -r fallback on the next line
    command date -u -r "$past" +%FT%TZ 2>/dev/null && return 0
    return 1
}
