#!/usr/bin/env bash
# merge-policy — must a human merge this commit? (#1387)
#
# A repo lists paths in librarian.toml, [review] human_merge_paths. A PR that touches
# one is never merged by an agent, at any autonomy level. GitHub cannot hold that line
# when golems use the operator's own account: a ruleset's admin bypass then covers them
# too. merge-ready.sh and `merge-queue.sh arm` both ask here, so it holds whatever the
# forge would allow.
#
# Usage:
#   merge-policy.sh check --head SHA --base REF
#
#   --head  the commit about to be merged (full lowercase SHA-1 or SHA-256)
#   --base  the PR's base as last fetched: origin/BRANCH, or refs/remotes/REMOTE/BRANCH.
#           The policy is read there, never from the PR or its checkout, so a PR that
#           adds or removes a path changes nothing until it merges. A local branch or a
#           commit is refused: either can hold the PR author's copy of the list.
#
# What counts as touched: every path that differs between --head and any of its merge
# bases with --base. Usually there is one. A head built on two could match one of them
# and still undo what the other brought. A rename counts as both of its paths, and a submodule bump as the submodule's
# directory. While human_merge_paths has an entry, librarian.toml itself is protected
# too, or one PR could remove the list and the next would be free.
#
# Patterns are gitignore-style and matched by git. A pattern is refused when it is blank,
# starts with a space, `#` or `!`, has an empty, `.` or `..` path segment (`//x`, `./x`,
# `/`), ends in a lone backslash, or has a `[` that does not start a complete `[...]`: git
# would skip it, never match it, or let it exempt a path. Write a literal `[` as `\[`.
# A path is protected when it matches with or without regard to the case of ASCII letters:
# in a checkout that ignores case, as on a Mac, `Gate.sh` overwrites `gate.sh`.
#
# Stdout: key=value lines, read bare (worktree-safe-recipes.md Pattern 1):
#   human_merge  true | false
#   matched      how many touched paths are protected
#   path         one of them, shell-quoted; repeated, at most 20
#
# Exit codes. There is no flag that overrides exit 1: an agent could pass it.
#   0  human_merge=false
#   1  human_merge=true  -> leave the PR open for a human
#   2  usage error
#   3  --base cannot be read in this clone
#   4  any other reason it cannot tell: an unusable librarian.toml or pattern, a diff
#      git cannot make. NEVER read 3 or 4 as "not protected".
#
# Runtime: bash-3.2 clean, needs git, run from inside the repo's checkout.
set -euo pipefail
# Paths are bytes here, and printf %q then shows every non-ASCII one as an escape.
export LC_ALL=C

SCRIPT_DIR="$(CDPATH='' cd -- "$(command dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./librarian-config-ref.sh
. "$SCRIPT_DIR/librarian-config-ref.sh"
USAGE="Usage: merge-policy.sh check --head SHA --base REF"
KEY=review.human_merge_paths
MAX_SHOWN=20

die() { # die CODE MESSAGE
    command printf 'merge-policy: %s\n' "$2" >&2
    [ "$1" -ne 2 ] || command printf '%s\n' "$USAGE" >&2
    exit "$1"
}

case "${1:-}" in
    check) shift ;;
    -h | --help)
        command printf '%s\n' "$USAGE"
        exit 0
        ;;
    *) die 2 "expected the 'check' subcommand, got '${1:-}'" ;;
esac
head=""
base=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --head | --base)
            [ "$#" -ge 2 ] && [ -n "$2" ] || die 2 "$1 needs a value"
            if [ "$1" = --head ]; then head="$2"; else base="$2"; fi
            shift 2
            ;;
        *) die 2 "unknown argument '$1'" ;;
    esac
done
case "$head" in
    '' | *[!0-9a-f]*) die 2 "--head must be a full lowercase hex SHA, got '$head'" ;;
esac
[ "${#head}" -eq 40 ] || [ "${#head}" -eq 64 ] || die 2 "--head must be a full lowercase hex SHA, got '$head'"
case "$base" in
    origin/?* | refs/remotes/?*/?*) ;;
    *) die 2 "--base must be the PR's base as a remote-tracking ref, such as origin/main, got '$base'" ;;
esac

rc=0
cr_read "$base" || rc=$?
[ "$rc" -eq 0 ] || die "$rc" "$CR_WHY, so cannot tell whether a human must merge this"

# Unset, or a list without items: the repo has no such policy.
if ! cr_repo_value "$KEY" "$CR_ROWS" || [ "$CR_VALUE" = '[]' ]; then
    command printf 'human_merge=false\nmatched=0\n'
    exit 0
fi

work="$(command mktemp -d "${TMPDIR:-/tmp}/merge-policy.XXXXXX")" || die 4 "cannot create a temp directory"
trap 'command rm -rf "$work"' EXIT

# scratch_git ARGS… — git in an empty repo whose only ignore rules are the patterns. The
# caller's environment and settings must not reach it: GIT_DIR would point it at another
# repo, and a global excludes file would add rules.
scratch_git() {
    (
        unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_NAMESPACE GIT_PREFIX \
            GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
        command git -C "$work/repo" -c core.excludesFile=/dev/null "$@"
    )
}
command mkdir -p "$work/repo" &&
    scratch_git init --quiet --template= >/dev/null 2>&1 &&
    command mkdir -p "$work/repo/.git/info" ||
    die 4 "cannot create a scratch repo to match the patterns in"

# brackets_ok PATTERN — whether every unescaped `[` starts an expression git can read.
bracket_class='\[:(alnum|alpha|blank|cntrl|digit|graph|lower|print|punct|space|upper|xdigit):\]'
bracket_re="^[^[]*\\[([!^](\\]|[^][]|$bracket_class)|(\\]|[^][!^]|$bracket_class))([^][]|$bracket_class)*\\]"
brackets_ok() {
    local rest="$1"
    while [[ "$rest" == *\\?* ]]; do rest="${rest%%\\*}x${rest#*\\?}"; done
    # Left to right: from the inside, `[[:foo:]]` would look like two good ones.
    while [[ "$rest" =~ $bracket_re ]]; do rest="${rest#"${BASH_REMATCH[0]}"}"; done
    case "$rest" in *'['*) return 1 ;; esac
}

patterns="/$CR_TOML"$'\n'
CR_REST="$CR_VALUE"
while cr_next_item; do
    tail="${CR_ITEM##*[!\\]}"
    case "$CR_ITEM" in
        '' | [[:space:]]* | '#'* | '!'*) tail='\' ;;
    esac
    segments="${CR_ITEM#/}"
    case "/${segments%/}/" in *//* | */./* | */../*) tail='\' ;; esac
    brackets_ok "$CR_ITEM" || tail='\'
    # An odd number of backslashes at the end escapes nothing.
    [ $((${#tail} % 2)) -eq 0 ] ||
        die 4 "$CR_TOML at $base: $KEY: '$CR_ITEM' is not a usable pattern: it may not be blank, start with a space, # or !, have an empty, . or .. path segment, end in a lone backslash, or have a [ that starts no complete [...]"
    patterns="$patterns$CR_ITEM"$'\n'
done
command printf '%s' "$patterns" >"$work/repo/.git/info/exclude" || die 4 "cannot write the patterns"

# The flags undo settings that would hide a path: diff.renames, a submodule's `ignore =
# all`, diff.relative.
case "$base" in origin/*) full="refs/remotes/$base" ;; *) full="$base" ;; esac
merge_bases="$(cr_git merge-base --all "$full" "$head" 2>"$work/err")" && [ -n "$merge_bases" ] ||
    die 4 "git cannot compare $head with $base: $(command head -n 1 "$work/err")"
for merge_base in $merge_bases; do
    cr_git diff --raw -z --no-renames --ignore-submodules=none --no-relative --no-ext-diff \
        "$merge_base" "$head" -- 2>"$work/err" ||
        die 4 "git cannot compare $head with $base: $(command head -n 1 "$work/err")"
done >"$work/diff"
[ "$merge_bases" != "$head" ] || die 4 "$base already contains $head, so it is not the base of an open PR"
# The PR's commits cancel out, so it changes no file.
if [ ! -s "$work/diff" ]; then
    command printf 'human_merge=false\nmatched=0\n'
    exit 0
fi

# `./` keeps a name such as `:(top)x` from being read as a pathspec.
while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 4 "git printed a diff that cannot be read"
    case "$meta" in
        # A pattern with a trailing slash matches a submodule only as a directory.
        ':160000 '* | ':'??????' 160000 '*) path="$path/" ;;
    esac
    command printf './%s\0' "$path"
done <"$work/diff" >"$work/paths" || die 4 "cannot list the touched paths"
[ -s "$work/paths" ] || die 4 "git printed a diff that cannot be read"

# Both ways, because neither finds everything: `gate.sh` matches `Gate.sh` only when case is
# ignored, and `[!g]ate.sh` matches it only when case counts.
matched=false
for ignore_case in false true; do
    rc=0
    scratch_git -c "core.ignoreCase=$ignore_case" check-ignore --no-index -z --stdin \
        <"$work/paths" 2>"$work/err" || rc=$?
    case "$rc" in
        0) matched=true ;;
        1) ;;
        *) die 4 "git cannot match the patterns: $(command head -n 1 "$work/err")" ;;
    esac
done >"$work/matches"
if [ "$matched" = false ]; then
    command printf 'human_merge=false\nmatched=0\n'
    exit 0
fi

# A path can come up twice for each merge base. Quoted, it is one line whatever its name.
while IFS= read -r -d '' path; do
    command printf '%q\n' "${path#./}"
done <"$work/matches" | command sort -u >"$work/touched" || die 4 "cannot list the matching paths"

n=0
shown=""
while IFS= read -r path; do
    n=$((n + 1))
    [ "$n" -gt "$MAX_SHOWN" ] || shown="${shown}path=$path"$'\n'
done <"$work/touched"
[ "$n" -gt 0 ] || die 4 "git reported a match and named no path"
command printf 'human_merge=true\nmatched=%s\n%s' "$n" "$shown"
exit 1
