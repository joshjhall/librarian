#!/usr/bin/env bash
# ci-tiering — print a repo's CI-tiering settings, wherever they are kept (#1388).
#
# A repo that narrows its CI on a PR push says so in the [ci_tiering] table of its
# librarian.toml, or in .claude/ci-tiering.yml, which is deprecated. Every script that
# needs a value, or needs to know whether the repo tiers its CI, asks here.
#
# Usage:
#   ci-tiering.sh (--ref REF | --checkout DIR) [--quiet]
#
#   --ref       read the files committed at REF, whoever owns this checkout.
#               origin/x means the remote-tracking ref, never a tag or a local branch
#               of that name.
#   --checkout  read the files in the working tree DIR, a checkout's root
#   --quiet     do not say that the YAML file is deprecated
#
# Stdout: nothing when the repo does not tier its CI. Otherwise a `# tiering: SOURCE`
# line, then one `key: value` line per librarian.toml setting, then the YAML file as it
# is. Read a value with yaml_scalar (ci-wait-platform.sh), which takes the first match:
# librarian.toml wins for each key it sets, and the YAML file supplies the rest. Any
# ci_tiering key, or the YAML file alone, even empty, makes a repo tiered.
#
# A caller that acts on a VALUE before a merge must pass the PR's base as --ref: the
# head and its checkout are the PR author's.
#
# Exit codes:
#   0  read, whether tiered or not
#   2  usage error
#   3  REF cannot be read in this clone
#   4  a settings file is unusable. NEVER read as "not tiered"
#
# bash-3.2 clean, BSD-clean.
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(command dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# For yaml_scalar.
# shellcheck source=./ci-wait-platform.sh
. "$SCRIPT_DIR/ci-wait-platform.sh"
USAGE="Usage: ci-tiering.sh (--ref REF | --checkout DIR) [--quiet]"
TOML=librarian.toml
YAML=.claude/ci-tiering.yml

die() { # die CODE MESSAGE
    command printf 'ci-tiering: %s\n' "$2" >&2
    [ "$1" -ne 2 ] || command printf '%s\n' "$USAGE" >&2
    exit "$1"
}

ref=""
dir=""
quiet=false
while [ "$#" -gt 0 ]; do
    case "$1" in
        --ref | --checkout)
            [ "$#" -ge 2 ] && [ -n "$2" ] || die 2 "$1 needs a value"
            case "$1:$2" in
                *:-*) die 2 "$1 must not start with a dash, got '$2'" ;;
                --ref:*) ref="$2" ;;
                *) dir="$2" ;;
            esac
            shift 2
            ;;
        --quiet)
            quiet=true
            shift
            ;;
        -h | --help)
            command printf '%s\n' "$USAGE"
            exit 0
            ;;
        *) die 2 "unknown argument '$1'" ;;
    esac
done
[ -n "$ref$dir" ] || die 2 "pass --ref or --checkout"
[ -z "$ref" ] || [ -z "$dir" ] || die 2 "pass only one of --ref and --checkout"

# toml_lines ROWS — the loader's `list` rows as `key: value` lines, only those that a
# repo's file set. A value is quoted, or yaml_scalar would end it at a ` #`.
toml_lines() {
    local key value source
    while IFS=$'\t' read -r key value source; do
        case "$key:$source" in
            ci_tiering.*:repo) ;;
            *) continue ;;
        esac
        case "$value" in
            *\"*\'* | *\'*\"*) die 4 "$TOML: $key: must not contain both kinds of quote" ;;
            *\"*) value="'$value'" ;;
            *) value="\"$value\"" ;;
        esac
        command printf '%s: %s\n' "${key#ci_tiering.}" "$value"
    done <<<"$1"
}

# is_system_file FILE — whether FILE is the host's own librarian.toml. A config
# directory can be a repo itself, and its one file is then not a repo's (load_layers in
# librarian-config.sh). A symlink never counts: a PR can commit one that points at the
# host's file, which would hide the base's settings.
is_system_file() {
    local config="${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}"
    [ ! -L "$1" ] && [ "$1" -ef "$config/$TOML" ]
}

toml=""
yaml=""
has_yaml=false
if [ -n "$ref" ]; then
    # Git tries tags and local branches before remote-tracking refs.
    full="$ref"
    case "$ref" in origin/*) full="refs/remotes/$ref" ;; esac
    # ls-tree tells a tree without the files (empty) from a ref it cannot read.
    names="$(command git ls-tree --full-tree --name-only "$full" "$TOML" ".$TOML" "$YAML" 2>/dev/null)" ||
        die 3 "cannot read $ref in this clone, so cannot tell how the repo tiers its CI — git fetch it and re-run"
    names=$'\n'"$names"$'\n'
    root="$(command git rev-parse --show-toplevel 2>/dev/null || true)"
    case "$names" in
        *$'\n'".$TOML"$'\n'*) die 4 ".$TOML at $ref is not read; rename it to $TOML — cannot tell how the repo tiers its CI" ;;
    esac
    case "$names" in
        *$'\n'"$TOML"$'\n'*)
            if [ -z "$root" ] || ! is_system_file "$root/$TOML"; then
                copy="$(command mktemp "${TMPDIR:-/tmp}/ci-tiering.XXXXXX")"
                trap 'command rm -f "$copy"' EXIT
                command git show "$full:$TOML" >"$copy" || die 4 "cannot read $TOML at $ref"
                rows="$("${BASH:-bash}" "$SCRIPT_DIR/librarian-config.sh" list --repo-file "$copy")" ||
                    die 4 "$TOML at $ref is unusable, so cannot tell how the repo tiers its CI"
                toml="$(toml_lines "$rows")" || exit $?
            fi
            ;;
    esac
    case "$names" in
        *$'\n'"$YAML"$'\n'*)
            has_yaml=true
            yaml="$(command git show "$full:$YAML")" || die 4 "cannot read $YAML at $ref"
            ;;
    esac
else
    cd -- "$dir" 2>/dev/null || die 4 "cannot enter $dir"
    if [ -e "$TOML" ] || [ -L "$TOML" ] || [ -e ".$TOML" ] || [ -L ".$TOML" ]; then
        rows="$("${BASH:-bash}" "$SCRIPT_DIR/librarian-config.sh" list)" ||
            die 4 "$TOML in $dir is unusable, so cannot tell how the repo tiers its CI"
        toml="$(toml_lines "$rows")" || exit $?
    fi
    if [ -e "$YAML" ] || [ -L "$YAML" ]; then
        has_yaml=true
        # The file is printed whole, so a link could print any file of this user, or never
        # end. With --ref a link does not work either.
        [ -f "$YAML" ] && [ ! -L "$YAML" ] || die 4 "cannot read $YAML in $dir: not a regular file"
        yaml="$(command cat "$YAML")" || die 4 "cannot read $YAML in $dir"
    fi
fi

# The skills have an agent put this value in a command line, inside double quotes.
gate="$(yaml_scalar merge_gate_check /dev/stdin <<<"$toml"$'\n'"$yaml" || true)"
case "$gate" in
    *[\"\$\`\\]* | *[[:cntrl:]]*)
        die 4 "merge_gate_check must not contain a double quote, \$, \`, \\ or a control character — cannot tell how the repo tiers its CI"
        ;;
esac
# yaml_scalar reads only a column-0 key. An agent could take the value of an indented or
# quoted one, which the check above never saw.
while IFS= read -r line; do
    line="${line%%[[:space:]]#*}"
    case "$line" in
        '#'* | merge_gate_check:*) ;;
        *merge_gate_check*) die 4 "$YAML: write merge_gate_check as a plain 'merge_gate_check: VALUE' line — cannot tell how the repo tiers its CI" ;;
    esac
done <<<"$yaml"

if [ "$has_yaml" = true ] && [ "$quiet" = false ]; then
    command printf 'ci-tiering: %s is deprecated; move its settings to the [ci_tiering] table of %s\n' \
        "$YAML" "$TOML" >&2
fi
case "$has_yaml:${toml:+set}" in
    false:) exit 0 ;;
    false:set) command printf '# tiering: %s\n%s\n' "$TOML" "$toml" ;;
    true:) command printf '# tiering: %s\n%s\n' "$YAML" "$yaml" ;;
    true:set) command printf '# tiering: %s, %s\n%s\n%s\n' "$TOML" "$YAML" "$toml" "$yaml" ;;
esac
