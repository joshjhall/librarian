#!/usr/bin/env bash
# librarian-config-ref — read a repo's settings files as they are at a git ref (#1870).
# Sourced, not executed.
#
# A check that a PR must not be able to change reads its settings from the PR's base
# branch, not from the checkout, which is the PR author's. ci-tiering.sh and
# ci-wait-config.sh both do that here. Each adds its own ending and exit code to
# CR_WHY.
#
# Needs SCRIPT_DIR. bash-3.2 clean, BSD-clean.

# shellcheck disable=SC2034 # the CR_* results are read by the script that sources this

CR_TOML=librarian.toml

# cr_is_system_file FILE — whether FILE is the host's own librarian.toml. A config
# directory can be a repo itself, and its one file is then not a repo's (load_layers in
# librarian-config.sh). A symlink never counts: a PR can commit one that points at the
# host's file, which would hide the base's settings.
cr_is_system_file() {
    local config="${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}"
    [ ! -L "$1" ] && [ "$1" -ef "$config/$CR_TOML" ]
}

# cr_repo_value KEY ROWS — set CR_VALUE to KEY's value in `list` rows, if the repo's file
# set it; else return 1. No here-string: bash makes a temp file for one, and a full disk
# would read as "not set". No value holds a tab or a newline (the loader refuses both).
cr_repo_value() {
    local rows=$'\n'"$2"$'\n' row
    CR_VALUE=""
    case "$rows" in *$'\n'"$1"$'\t'*) ;; *) return 1 ;; esac
    row="${rows#*$'\n'"$1"$'\t'}"
    row="${row%%$'\n'*}"
    [ "${row##*$'\t'}" = repo ] || return 1
    CR_VALUE="${row%$'\t'*}"
}

# cr_read REF YAML — read librarian.toml and the deprecated file YAML at REF. Call it
# bare: it answers in globals.
#   CR_ROWS      the loader's `list` rows; empty when REF has no librarian.toml
#   CR_HAS_YAML  true | false
#   CR_YAML      the YAML file as it is
#   CR_WHY       on failure, the reason
# Returns 0 when read, whether the files are there or not; 3 when REF cannot be read in
# this clone; 4 when a file is unusable. NEVER read 3 or 4 as "no settings".
cr_read() {
    local full="$1" shown="${1#refs/remotes/}" yaml="$2" names root copy dir found rc=0
    CR_ROWS=""
    CR_HAS_YAML=false
    CR_YAML=""
    CR_WHY=""
    # Git tries tags and local branches before remote-tracking refs.
    case "$full" in origin/*) full="refs/remotes/$full" ;; esac
    # ls-tree tells a tree without the files (empty) from a ref it cannot read.
    names="$(command git ls-tree --full-tree --name-only "$full" "$CR_TOML" ".$CR_TOML" "$yaml" 2>/dev/null)" || {
        CR_WHY="cannot read $shown in this clone"
        return 3
    }
    names=$'\n'"$names"$'\n'
    root="$(command git rev-parse --show-toplevel 2>/dev/null)" || root=""
    case "$names" in
        *$'\n'".$CR_TOML"$'\n'*)
            CR_WHY=".$CR_TOML at $shown is not read; rename it to $CR_TOML"
            return 4
            ;;
    esac
    case "$names" in
        *$'\n'"$CR_TOML"$'\n'*)
            if [ -z "$root" ] || ! cr_is_system_file "$root/$CR_TOML"; then
                copy="$(command mktemp "${TMPDIR:-/tmp}/librarian-config-ref.XXXXXX")" || {
                    CR_WHY="cannot create a temp file for $CR_TOML at $shown"
                    return 4
                }
                # No trap: it would replace the one of the script that sources this.
                if ! command git show "$full:$CR_TOML" >"$copy"; then
                    CR_WHY="cannot read $CR_TOML at $shown"
                    rc=4
                elif ! CR_ROWS="$("${BASH:-bash}" "$SCRIPT_DIR/librarian-config.sh" list --repo-file "$copy")"; then
                    CR_WHY="$CR_TOML at $shown is unusable"
                    rc=4
                fi
                command rm -f "$copy"
                [ "$rc" -eq 0 ] || return "$rc"
            fi
            ;;
    esac
    case "$names" in
        *$'\n'"$yaml"$'\n'*)
            CR_HAS_YAML=true
            CR_YAML="$(command git show "$full:$yaml")" || {
                CR_WHY="cannot read $yaml at $shown"
                return 4
            }
            return 0
            ;;
    esac
    # Not listed. ls-tree does not look through a directory that is a symlink or a
    # submodule, so the file may still be there for a checkout.
    dir="$(command git ls-tree --full-tree "$full" "${yaml%/*}" 2>/dev/null)" || {
        CR_WHY="cannot read $shown in this clone"
        return 3
    }
    case "$dir" in 120000* | 160000*) ;; *) return 0 ;; esac
    found="$(command printf '%s\n' "$full:$yaml" | command git cat-file --batch-check --follow-symlinks 2>/dev/null)" || found=""
    if [[ "$found" =~ ^[0-9a-f]+\ blob\  ]]; then
        CR_HAS_YAML=true
        CR_YAML="$(command git cat-file blob "${found%% *}")" || {
            CR_WHY="cannot read $yaml at $shown"
            return 4
        }
    elif [ -n "$root" ] && [ -e "$root/$yaml" ]; then
        CR_WHY="cannot read $yaml at $shown: ${yaml%/*} is a symlink or a submodule that leads out of the repo; move the settings to $CR_TOML"
        return 4
    fi
    return 0
}
