# shellcheck shell=bash
# shellcheck disable=SC2034,SC2016 # read by the sourcing suites; each form is literal shell
# The `command x` forms of #1950. Sourced by lint-shell-portability.sh, which must report
# the unsafe ones, and by validate-command-errexit.sh, which runs them all on bash 3.2.
# In each, the failure is tested, so the script should carry on. An unsafe form ends a
# `set -e` script on bash 3.2.

COMMAND_UNSAFE_FORMS=(
    'command false || true'
    'if command false; then :; fi'
    'f() { command false; }; f || true'
    'if ! command false; then :; fi'
    '! command false'
    'while command false; do :; done'
    'until ! command false; do :; done'
    'command false && :; :'
    'true && command false || true'
    '{ command false; } || true'
    'f() { command false; return 0; }; if f; then :; fi'
    'function f { command false; }; f || true'
    'function f() { command false; }; f || true'
    'f () { command false; }; f || true'
    'time command false || true'
    'time -p command false || true'
    'X=1 command false || true'
    'command false >/dev/null 2>&1 || true'
    'command false || true | cat'
    'if true; then command false || true; fi'
    'for i in 1; do command false || continue; done'
    'if false; then :; elif command false; then :; fi'
    'case a in a | b) command false || true ;; esac'
    'x=`echo ")"`; command false || true'
    'echo "`echo a`" && command false || true'
    'cat <(echo a) >/dev/null; command false || true'
    'cat <<<"it" ; command false || true'
    $'x=$\'it\\\'s\'; command false || true'
    '((1 << 1)); command false || true'
    'command false &>/dev/null || true'
    $'cat <<-E\n\tit\'s (\n\tE\ncommand false || true'
)

COMMAND_SAFE_FORMS=(
    'false || true'
    'v="$(command false || true)"'
    'v=`command false || true`'
    'v="`command false || true`"'
    'printf a | command false || true'
    'command false | cat || true'
    'if v="$(command false)"; then :; fi'
    'command -v no_such_tool || true'
    'if command -v no_such_tool; then :; fi'
    'command true'
)
