#!/usr/bin/env bash
# librarian-config-ref — read a repo's settings files as they are at a git ref (#1870).
# Sourced, not executed.
#
# A check that a PR must not be able to change reads its settings from the PR's base
# branch, not from the checkout, which is the PR author's. ci-tiering.sh,
# ci-wait-config.sh and the merge-policy scripts do that here. Each adds its own ending and exit code to
# CR_WHY.
#
# Needs SCRIPT_DIR. bash-3.2 clean, BSD-clean.

# shellcheck disable=SC2034 # the CR_* results are read by the script that sources this

# shellcheck source=./bounded-run.sh
. "$SCRIPT_DIR/bounded-run.sh"

CR_TOML=librarian.toml
# How long one git read may take. The script that sources this may change it.
CR_TIMEOUT_SECS=60

# cr_is_system_file FILE — whether FILE is the host's own librarian.toml. A config
# directory can be a repo itself, and its one file is then not a repo's (load_layers in
# librarian-config.sh). A symlink never counts: a PR can commit one that points at the
# host's file, which would hide the base's settings. Nor does a relative config
# directory: the loader refuses one, and a match here would skip the loader.
cr_is_system_file() {
    local config="${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}"
    case "$config" in /*) ;; *) return 1 ;; esac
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

# cr_next_item — take the next item off CR_REST, a list as `list` prints it: ["a", "b"].
# Sets CR_ITEM and shortens CR_REST; returns 1 when no item is left. Set CR_REST to the
# list first. No here-string, for the reason above.
cr_next_item() {
    local special='["\\]' chunk
    CR_ITEM=""
    CR_REST="${CR_REST#\[}"
    [ "${CR_REST:0:1}" = '"' ] || return 1
    CR_REST="${CR_REST:1}"
    while :; do
        case "$CR_REST" in
            '' | '"'*) break ;;
            '\'*) # the loader escapes a quote and a backslash
                CR_ITEM="$CR_ITEM${CR_REST:1:1}"
                CR_REST="${CR_REST:2}"
                ;;
            *)
                # shellcheck disable=SC2295 # a pattern: a quote or a backslash
                chunk="${CR_REST%%$special*}"
                CR_ITEM="$CR_ITEM$chunk"
                CR_REST="${CR_REST:${#chunk}}"
                ;;
        esac
    done
    CR_REST="${CR_REST#\"}"
    CR_REST="${CR_REST#, }"
}

# cr_git ARGS… — git without input or prompts, and with a time limit: a partial clone
# fetches a missing object when it is read.
cr_git() { bounded_run "$CR_TIMEOUT_SECS" env GIT_TERMINAL_PROMPT=0 git "$@"; }

# cr_follow NAME — what `cat-file` says NAME is once links are followed. A function,
# because cr_git closes stdin.
cr_follow() {
    command printf '%s\n' "$1" |
        GIT_TERMINAL_PROMPT=0 command git cat-file --batch-check --follow-symlinks
}

# cr_read_yaml FULL SHOWN YAML — cr_read's part for the deprecated file, once CR_ROWS is
# set. The checkout is never asked: it is the PR author's.
cr_read_yaml() {
    local full="$1" shown="$2" yaml="$3" dir="${3%/*}" entry tree
    entry="$(cr_git ls-tree --full-tree "$full" "$dir" 2>/dev/null)" || {
        CR_WHY="cannot read $shown in this clone"
        return 3
    }
    # MODE TYPE SHA<TAB>PATH. ls-tree does not look through a linked directory, so find
    # the tree first. git follows a link only as far as it stays in the commit.
    case "$entry" in
        040000*)
            tree="${entry%%$'\t'*}"
            tree="${tree##* }"
            ;;
        120000*)
            tree="$(bounded_run "$CR_TIMEOUT_SECS" cr_follow "$full:$dir" 2>/dev/null)" || tree=""
            [[ "$tree" =~ ^[0-9a-f]+\ tree\  ]] && tree="${tree%% *}" || tree=""
            ;;
        160000*) tree="" ;;
        *) return 0 ;;
    esac
    if [ -z "$tree" ]; then
        # Nobody can tell from here whether the file exists.
        CR_WHY="$dir at $shown is a submodule, or a symlink to no directory in the repo, so $yaml cannot be read"
        if [ -n "$CR_ROWS" ]; then
            CR_NOTE="$CR_WHY; only $CR_TOML is used"
            CR_WHY=""
            return 0
        fi
        CR_WHY="$CR_WHY; put a $CR_TOML on that branch"
        return 4
    fi
    entry="$(cr_git ls-tree --full-tree "$tree" "${yaml##*/}" 2>/dev/null)" || {
        CR_WHY="cannot read $dir at $shown"
        return 4
    }
    case "$entry" in
        '') return 0 ;;
        100*) ;;
        120000*)
            CR_WHY="$yaml at $shown is a symlink, which is not read; move its settings to $CR_TOML"
            return 4
            ;;
        *)
            CR_WHY="$yaml at $shown is not a file"
            return 4
            ;;
    esac
    entry="${entry%%$'\t'*}"
    CR_HAS_YAML=true
    CR_YAML="$(cr_git cat-file blob "${entry##* }")" || {
        CR_WHY="cannot read $yaml at $shown"
        return 4
    }
}

# cr_read REF [YAML] — read librarian.toml at REF, and the deprecated file YAML if a
# setting can still be in one. Call it bare: it answers in globals.
#   CR_ROWS      the loader's `list` rows; empty when REF has no librarian.toml, or when
#                it is the host's own, which may hold no repo setting
#   CR_HAS_YAML  true | false
#   CR_YAML      the YAML file as it is
#   CR_NOTE      on success, a warning for the caller to print, or empty
#   CR_WHY       on failure, the reason
# Returns 0 when read, whether the files are there or not; 3 when REF cannot be read in
# this clone; 4 when a file is unusable. NEVER read 3 or 4 as "no settings".
cr_read() {
    local full="$1" shown="${1#refs/remotes/}" yaml="${2:-}" names root dir rc=0
    CR_ROWS=""
    CR_HAS_YAML=false
    CR_YAML=""
    CR_NOTE=""
    CR_WHY=""
    # Git tries tags and local branches before remote-tracking refs.
    case "$full" in origin/*) full="refs/remotes/$full" ;; esac
    # Nor is a missing one replaced by a tag or a branch with its full name.
    case "$full" in
        refs/remotes/*)
            command git show-ref --verify --quiet "$full" 2>/dev/null || {
                CR_WHY="cannot read $shown in this clone"
                return 3
            }
            ;;
    esac
    # ls-tree tells a tree without the files (empty) from a ref it cannot read.
    names="$(cr_git ls-tree --full-tree --name-only "$full" "$CR_TOML" ".$CR_TOML" 2>/dev/null)" || {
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
            dir="$(command mktemp -d "${TMPDIR:-/tmp}/librarian-config-ref.XXXXXX")" || {
                CR_WHY="cannot create a temp file for $CR_TOML at $shown"
                return 4
            }
            # No trap: it would replace the one of the script that sources this.
            if ! cr_git show "$full:$CR_TOML" >"$dir/$CR_TOML"; then
                CR_WHY="cannot read $CR_TOML at $shown"
                rc=4
            elif [ -n "$root" ] && cr_is_system_file "$root/$CR_TOML"; then
                # Load it as the host's file. The loader refuses a repo's key there, and
                # skipping the file would read such a key as unset.
                command printf 'schema_version = 1\n' >"$dir/repo.toml" &&
                    CLAUDE_CONFIG_DIR="$dir" "${BASH:-bash}" "$SCRIPT_DIR/librarian-config.sh" list --repo-file "$dir/repo.toml" >/dev/null || {
                    CR_WHY="$CR_TOML at $shown is unusable as this host's own settings file, which it is here"
                    rc=4
                }
            elif ! CR_ROWS="$("${BASH:-bash}" "$SCRIPT_DIR/librarian-config.sh" list --repo-file "$dir/$CR_TOML")"; then
                CR_WHY="$CR_TOML at $shown is unusable"
                rc=4
            fi
            command rm -rf "$dir"
            [ "$rc" -eq 0 ] || return "$rc"
            ;;
    esac
    [ -z "$yaml" ] || cr_read_yaml "$full" "$shown" "$yaml"
}
