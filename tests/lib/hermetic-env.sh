# shellcheck shell=bash
# Unexport the developer-shell environment that makes local runs diverge from CI.
#
# Sourced at load by tests/lib/harness.sh (so a suite run on its own gets it)
# and by tests/run-all.sh (so the few gates that skip the harness get it too).
# CI sets none of these, so scrubbing them makes a local run behave like CI
# rather than changing what CI does.
#
# BASH_ENV. The devcontainer points it at /etc/bash_env, which every
# NON-interactive bash sources before running, including each `bash -c` a test
# spawns. It sources /etc/bashrc.d/*, so anything installed there runs inside
# the test. That has bitten in three ways: it restores a sabotaged PATH/TMPDIR,
# so a test passes without exercising its branch (#962); a credential hook
# (drumknott) re-exports its own GIT_CONFIG_* pairs over a test's injected
# value (PR #1273); and the same hook, given `HOME=relative`, ran its setup and
# wrote ./relative/ into the repo root (#1274). Per-call-site `-uBASH_ENV` is the
# existing idiom, and roughly 95 sites missed it, so it is enforced here once.
#
# GIT_CONFIG_COUNT / GIT_CONFIG_KEY_<n> / GIT_CONFIG_VALUE_<n> /
# GIT_CONFIG_PARAMETERS. Config injected through the environment overrides
# every config file, so an exported user.name, commit.gpgsign or include.path
# reaches every sandbox repo a test builds. Tests that exercise injection on
# purpose set these per command, after this has run, so they are unaffected.
#
# Unset, never blank: an empty BASH_ENV is harmless, but an empty
# GIT_CONFIG_COUNT makes git die with "bogus count". bash-3.2 clean.
_hermetic_env_scrub() {
    local _n
    unset BASH_ENV GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS 2>/dev/null || true
    for _n in $(compgen -e); do
        case "$_n" in
            GIT_CONFIG_KEY_* | GIT_CONFIG_VALUE_*) unset "$_n" 2>/dev/null || true ;;
        esac
    done
}
_hermetic_env_scrub
unset -f _hermetic_env_scrub

# Git in a test sandbox reaches local repositories only (#1926). A command that
# needs another transport sets its own value, as validate-prepush-record.sh does
# with `GIT_ALLOW_PROTOCOL=ext`. This outranks every `protocol.*.allow` setting.
export GIT_ALLOW_PROTOCOL=file

# Refuse an empty `cd` (#1926). `cd ""` succeeds and stays where it is, so
# `(cd "$sb" && release)` with an empty $sb runs in the real checkout; that is how
# #1386 made two stray release commits. From bash 5.3 on it fails, but still goes
# nowhere, so `cd "$sb"; release` does the same. A `cd` with no path, or with options
# only, is an unquoted empty path, and would go to $HOME. Each stops the shell it runs
# in, whatever follows.
#
# Callers often discard a subshell's status, so a refusal also leaves $CD_REFUSED,
# which run_test and generate_report turn into a failure. It does so at the top level
# too, because BASH_SUBSHELL is 0 inside `<(...)` in bash 3.2. `$$` is the suite's own
# PID even in a subshell, so the two agree on the name. The name can be guessed, so the
# record is a symlink whose target is the message: making or reading one never opens
# what someone else put there, and anything there fails the test. The path is absolute
# because a test may change directory first.
#
# Not exported: a script under test keeps the real `cd`. What this cannot reach
# (`git -C`, `bash -c`, a file with no harness) spells the path `${x:?}`, and
# tests/lint-sandbox-entry.sh checks that.
CD_REFUSED="$(builtin cd -- "${TMPDIR:-/tmp}" >/dev/null 2>&1 && pwd || echo /tmp)/librarian-cd-refused.$$"
# If it cannot be removed, every test fails. In a subshell, here and below: in bash 3.2
# a failing `command x || true` still ends a `set -e` shell.
(command rm -f "$CD_REFUSED") 2>/dev/null || true
cd() {
    local _arg _path=""
    for _arg in "$@"; do
        case "$_arg" in
            "")
                _path=""
                break
                ;;
            -?*) ;; # an option or `--`; a lone `-` is a path
            *) _path="$_arg" ;;
        esac
    done
    if [ -z "$_path" ]; then
        _arg="refused cd to an empty path at ${BASH_SOURCE[1]:-?}:${BASH_LINENO[0]:-?}"
        printf '%s\n' "$_arg" >&2
        # -p: a test may have cut PATH or stubbed ln. Given a directory, ln would write in it.
        [ -d "$CD_REFUSED" ] || (command -p ln -s "$_arg" "$CD_REFUSED") 2>/dev/null || true
        exit 97
    fi
    # shellcheck disable=SC2164 # the caller handles the status, as with the builtin
    builtin cd "$@"
}
