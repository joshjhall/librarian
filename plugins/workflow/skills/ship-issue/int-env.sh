#!/usr/bin/env bash
# int-env.sh — int_env, how ship-issue's bash fallbacks read a numeric override,
# extracted as a sourced fragment (#1661).
#
# Sourced, not executed. sizing.sh, split-verify.sh and plan-lens.sh source it in
# place, and each exits 2 if it cannot. It only defines one function, so it needs
# nothing from the parent shell.
#
# The plugins install independently, so check-decomposition/patterns.sh carries its
# own copy inline. The two are kept in sync by
# tests/validate-shared-scanner-sync.sh; this header is not compared.

# >>> shared:int-env-sh (kept in sync with check-decomposition/patterns.sh by tests/validate-shared-scanner-sync.sh)
# int_env NAME DEFAULT — set NAME to its value as a plain integer, or to DEFAULT
# when it is unset or not an integer. Follows int() as _int_env() in
# loc_engine.py uses it: surrounding whitespace, a sign, leading zeros and single
# underscores between digits are all accepted. awk graded a raw `abc` against 0
# (#1652). A value over 15 digits is capped there: it is still beyond any line
# count, and awk would print a longer one as 1e+20.
# Two differences from int() remain: a non-ASCII digit falls back to the default
# here, and evidence text shows the capped value.
int_env() {
    local value="${!1-}" sign=""
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    case "$value" in
        -*) sign="-" value="${value#-}" ;;
        +*) value="${value#+}" ;;
    esac
    case "$value" in
        '' | *[!0123456789_]* | _* | *_ | *__*) sign="" value="$2" ;;
    esac
    value="${value//_/}"
    value="${value#"${value%%[!0]*}"}"
    if [ -z "$value" ]; then
        sign="" value=0
    elif [ "${#value}" -gt 15 ]; then
        value=999999999999999
    fi
    printf -v "$1" '%s' "$sign$value"
}
# <<< shared:int-env-sh
