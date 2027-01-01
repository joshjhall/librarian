# shellcheck shell=bash
# Find a real bash 3.2 for a suite to run fixtures with. Source after lib/harness.sh.
# Sets BASH32 to $LIBRARIAN_BASH32, or to /bin/bash when that is 3.2 (macOS), else to "".

# _is_bash32 <path>
_is_bash32() {
    # shellcheck disable=SC2016 # expanded by the bash under test
    [ "$("$1" -c 'echo "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"' 2>/dev/null)" = "3.2" ]
}

BASH32=""
for _candidate in "${LIBRARIAN_BASH32:-}" /bin/bash; do # lint-allow-path: the stock macOS bash is the subject
    if [ -n "$_candidate" ] && _is_bash32 "$_candidate"; then
        BASH32="$_candidate"
        break
    fi
done

# need_bash32 — return 1, with the test skipped or failed, when there is no bash 3.2.
need_bash32() {
    [ -z "$BASH32" ] || return 0
    if [ "${LIBRARIAN_BASH32_REQUIRED:-}" = "1" ]; then
        _fail "no bash 3.2 to run this with, and LIBRARIAN_BASH32_REQUIRED=1"
    else
        skip_test "no bash 3.2 here; set LIBRARIAN_BASH32 to one"
    fi
    return 1
}
