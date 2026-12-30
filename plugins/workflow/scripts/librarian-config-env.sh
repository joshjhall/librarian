# shellcheck shell=bash
# librarian-config-env.sh — put what the librarian.toml files set into the
# environment (#1388). Sourced, never executed.
#
#     # shellcheck source=./librarian-config-env.sh
#     . "$SCRIPT_DIR/librarian-config-env.sh" || exit N
#
# Source it BEFORE a default is applied: a variable that already has a value is the
# operator's, and outranks both files. config.sh does this itself, so only a script
# that does not source config.sh needs the line. N is the caller's own exit code for
# "cannot tell".
#
# Returns 4 when the configuration is unusable, after librarian-config.sh has said
# why on stderr. Never go on with the defaults then: a misspelled worktree.dir would
# send a golem's files to a place nobody watches.
#
# With no librarian.toml anywhere this is a few file tests and starts no loader.
# bash-3.2 and BSD clean, and builtins only until a file is found.

# The variables a file set to an empty list, space-separated. config.sh's `:=` would
# otherwise replace such a list with the default.
_LIBRARIAN_CONFIG_EMPTY=" "

# _librarian_may_exist PATH — false only when PATH is certainly absent. Behind an
# unsearchable directory it may be there, and the loader then says so.
_librarian_may_exist() {
    local dir="${1%/*}"
    if [ -e "$1" ] || [ -L "$1" ]; then return 0; fi
    while [ ! -e "${dir:-/}" ] && [ "$dir" != "${dir%/*}" ]; do dir="${dir%/*}"; done
    [ -d "${dir:-/}" ] && [ ! -x "${dir:-/}" ]
}

# _librarian_has_config — whether the loader has anything to read. It looks where
# librarian-config.sh's load_layers looks; the two must stay in step.
_librarian_has_config() {
    local dir=""
    if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
        dir="$CLAUDE_CONFIG_DIR"
    elif [ -n "${HOME:-}" ]; then
        dir="$HOME/.claude"
    fi
    if [ -n "$dir" ] && _librarian_may_exist "$dir/librarian.toml"; then return 0; fi
    # A removed current directory has no repo to look in.
    dir="$(pwd -P 2>/dev/null)" && [ -d "$dir" ] || return 1
    dir="${dir%/}"
    while ! _librarian_may_exist "$dir/.git"; do
        [ -n "$dir" ] || return 1
        dir="${dir%/*}"
    done
    _librarian_may_exist "$dir/librarian.toml" || _librarian_may_exist "$dir/.librarian.toml"
}

_librarian_config_load() {
    local rows row name nl=$'\n' tab=$'\t'
    # Set by a caller that has loaded the files already and runs this script in a
    # loop. Not passed on: a grandchild may run somewhere else.
    if [ -n "${_LIBRARIAN_CONFIG_LOADED:-}" ]; then
        unset _LIBRARIAN_CONFIG_LOADED
        return 0
    fi
    _librarian_has_config || return 0
    case "${BASH_SOURCE[0]}" in
        */*) ;;
        *)
            command printf 'librarian-config-env: source it by a path, not by its bare name\n' >&2
            return 4
            ;;
    esac
    # stdin belongs to the caller: golem-notify.sh has its payload there.
    rows="$("${BASH:-bash}" "${BASH_SOURCE[0]%/*}/librarian-config.sh" env </dev/null)" || return 4
    rows="$rows$nl"
    while [ -n "$rows" ]; do
        row="${rows%%"$nl"*}"
        rows="${rows#*"$nl"}"
        [ -n "$row" ] || continue
        name="${row%%"$tab"*}"
        export "$name=${row#*"$tab"}"
        [ -n "${row#*"$tab"}" ] || _LIBRARIAN_CONFIG_EMPTY="$_LIBRARIAN_CONFIG_EMPTY$name "
    done
}

_librarian_config_load || return 4
