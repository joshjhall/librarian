#!/usr/bin/env bash
# Shared-/tmp gate: publish bodies (issue #1425) and fixed-name scratch (#1426).
#
# No plugin skill may tell an agent to publish content from a host `/tmp` path —
# `gh issue create --body-file /tmp/deferred-finding-{n}.md`. Host `/tmp` is
# shared by every golem, every PR, and every repo on the host, and nothing
# removes those files. The Write tool refuses to overwrite a file it has not
# read, so the agent's write fails, and the publish step then posts whatever
# was already there: ANOTHER golem's stale text, at exit 0. #1422 and #1423 were
# filed that way on 2026-12-17. `mktemp` does not help — an existing unread file
# fails Write identically — so the remedy is a unique path in the agent's own
# worktree (ship-issue/deferred-findings.md), and this gate stops the host-/tmp
# spelling from coming back.
#
# WHAT IT MATCHES: a publish-from-file flag — `--body-file`, `--notes-file`, or
# the short `-F` of any command but `grep` (#1438) — followed by
# whitespace or `=`, an optional quote or backtick, and a shared host scratch
# path: `/tmp/`, `/var/tmp/`, `/dev/shm/`, or `$TMPDIR` / `${TMPDIR}`. ANY such
# path fires, not only a fixed name: every host-scratch body path is shared. A
# worktree-relative path such as `.claude/tmp/…` does not start with `/tmp/`, so
# it never matches.
#
# FIXED-NAME SCRATCH (#1426): any other mention of a NAMED path under those same
# roots — `git diff --name-only … > /tmp/pre-review-files.txt`. Two golems share
# that file, so one scans the other's list, at exit 0. A `{N}` or `$VAR` in the
# name still fires: issue 5 exists in every repo on the host. What passes is a
# bare `/tmp` with no name, a path that only CONTAINS /tmp/ (`.claude/tmp/…`,
# `${ROOT}/tmp/…`), and a template a `mktemp` on the same line expands
# (`mktemp /tmp/x.XXXXXX`), which is unique per call. So does the string that
# `grep -F` searches for, which is not a file, if it is one plain or quoted word.
# Prose is scanned as well as fences: agents run inline recipes too.
#
# LIMITS, chosen. This reads text, it does not parse shell. Where a spelling is
# ambiguous it fires, and the marker is the way out: a `**/tmp/x` glob looks the
# same as a bold host path. Two rare spellings pass: `_`-emphasis around a path,
# since a directory name may end in `_`, and the spaceless `<in>/tmp/out` pair.
# A publish is recognized by its flag and value on ONE line; through any other
# spelling (`--body "$(cat /tmp/x)"`, a `\` continuation) it fires as scratch.
# `grep` is recognized only where a command starts, with its flags right behind it;
# spelled any other way (`xargs grep -F`), its `-F` counts as a publish. A line
# that names /tmp and has a recognized `grep -F` also fails on any other absolute
# path, `/etc/hosts` included; a path held in a variable is not seen.
#
# WHY plugins/ (all three plugins): any skill body is a template an agent runs.
#
# EXEMPTION, the same marker shape as lint-shell-portability.sh's `lint-allow-*`:
# `lint-allow-shared-tmp-body: <reason>` skips a line for both rules, and
# `lint-allow-shared-tmp: <reason>` for the scratch rule ONLY — it never excuses
# a publish the first rule recognizes.
#
# ROOT OVERRIDE: SHARED_TMP_BODY_LINT_ROOT points the scan at a fixture tree
# (tests/validate-shared-tmp-body.sh plants fire/clean cases there).
#
# FLOOR: a scan that walked zero markdown files fails rather than passing — a
# wrong root would otherwise read as "no shared /tmp bodies".
#
# bash-3.2 clean, BSD-regex clean. Exits the reserved 77 sentinel when a required
# tool is absent — never 0, which would be indistinguishable from a pass.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SCAN_ROOT="${SHARED_TMP_BODY_LINT_ROOT:-$REPO_ROOT/plugins}"

for tool in grep find sort sed; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        command printf '[SKIP] lint-shared-tmp-body: %s not found on PATH\n' "$tool" >&2
        exit 77
    fi
done

if [ ! -d "$SCAN_ROOT" ]; then
    command printf 'lint-shared-tmp-body: scan root not found: %s\n' "$SCAN_ROOT" >&2
    exit 1
fi

# A publish is a from-file flag whose VALUE holds a shared root, however the value
# is spelled: `-F /tmp/x`, `-F/tmp/x`, `-F body=@/tmp/x`, `"${B:-/tmp/x}"`. The value
# ends at a space or a shell operator, so `-F a.md > /tmp/out` is scratch.
PUBLISH_FLAG="(--body-file|--notes-file|--field|-[[:alpha:]]*F)"
PUBLISH_ROOT="([^[:space:]<>|;&]*[^[:alnum:]_.}/~)[:space:]<>|;&])?((/var)?/tmp|/dev/shm)/|[^[:space:]<>|;&]*\\\$\\{?TMPDIR"
PATTERN="(^|[^[:alnum:]_-])${PUBLISH_FLAG}[\"']?([[:space:]]+|=)?(${PUBLISH_ROOT})"
MARKER='lint-allow-shared-tmp-body:'

# The left boundary is what tells host /tmp from a path that contains it. `:` is
# deliberately allowed on the left, so `grep -n`'s own `12:` prefix is a boundary,
# and so is `-`, for a `${LIST:-/tmp/x}` default. The other arms are a path glued
# to a short flag (`sort -o/tmp/x`) or to `file://`, and $TMPDIR with the closing
# quote on either side of the slash.
# A name may open with a quote (`/tmp/"$N".txt`), but a quote then punctuation or
# a space is prose closing a quoted "/tmp/". A glob opens a name too: `/tmp/*.txt`
# reads or deletes every other agent's files.
NAME_START="([[:alnum:]_.{\$<%*?[\\\\@+~=#-]|[\"'][[:alnum:]_{\$<%*[])"
SCRATCH_PATTERN="(^|[^[:alnum:]_.}/~)]|[[:space:]]-[[:alpha:]]|file://)((/var)?/tmp|/dev/shm)/${NAME_START}|\\\$(TMPDIR|\\{TMPDIR[^}]*\\})[\"']?/${NAME_START}"
# A /tmp continuing a quoted or placeholder root (`"$ROOT"/tmp/x`, `<repo>/tmp/x`)
# is contained too, but one character of left boundary cannot tell it from
# `"/tmp/x"` or `>/tmp/x`, so it is dropped before the match. The quoted part
# must end in a name character, or the `","` of `["a","/tmp/x"]` would count.
CONTAINED_SED="s#(\"[^\"[:space:]]*[[:alnum:]_}]\"|'[^'[:space:]]*[[:alnum:]_}]'|<[^<>[:space:]]+>)(/var)?/tmp/#\\1/#g"
# Emphasis around a bare root (`**/tmp/**`) is prose, not a glob, and so is a glob
# for a directory at any depth (`*/tmp/*`).
CONTAINED_SED="${CONTAINED_SED};s#\\*+[\"'\`]?((/var)?/tmp|/dev/shm)/[\"'\`]?\\*+([^[:alnum:]_./-]|[.]([[:space:]]|\$)|\$)#\\3#g"
# The X run must END the path: `/tmp/XXX/fixed` is a fixed name, not a template.
TEMPLATE_SED="s#/[^[:space:]\"'\`);|&<>]*XXX([\"'\`)[:space:];|&<>]|\$)#\\1#g"
# `-F` is grep's flag too (#1438). Only a `grep` that starts a command is excused,
# so every other `-F` stays a publish: a missed spelling must fail, not pass. The
# line starts at grep -n's `12:`. GREP_STRING_SED turns the string searched for
# into `_`, and GREP_FLAG_SED then turns grep's `-F` into `-E`, so that a file
# after it is scratch. The string may not start with `-` or hold a `$(`. It may
# not hold a space either, quoted or not: a quote that really closes a gh title
# then cannot take a later flag and its path with it. Unquoted, it is plain path
# characters only, and either way it must be a whole word: the shell would expand
# `/tmp/*.md` or `"/tmp/"*` into files that grep reads. With an `-e` or `-f`
# anywhere, that operand is a file, so the string is left alone. A line that ends
# in `\` is too, since the next line may hold the `-e`.
# A shared path has too many spellings to list (`/tmp/""*`, `/"tmp"/x`), so once a
# grep on the line is excused, OUTSIDE fails any absolute path, `../` or $TMPDIR
# left on it. BARE_SED first drops what cannot be one: quotes and backslashes
# (`"$ROOT"/x` is in-tree), `<placeholder>` names and /dev/null.
GREP_AT="(^[0-9]+:|[|;&(!\`])[[:space:]]*((if|while|until|then|do|command|!)[[:space:]]+)*grep"
GREP_LETTERS="[EGHILRTUZabchilnoqrsvwxyz]"
GREP_FLAGS="([[:space:]]+-${GREP_LETTERS}+)*"
GREP_PLAIN="[:alnum:]_./:,@%+="
GREP_STRING="(\"[^-\"\$\`[:space:]][^\"\$\`[:space:]]*\"|'[^-'[:space:]][^'[:space:]]*'|[${GREP_PLAIN}][${GREP_PLAIN}-]*)"
GREP_STRING_SED="s#(${GREP_AT}${GREP_FLAGS}[[:space:]]+-${GREP_LETTERS}*F${GREP_LETTERS}*${GREP_FLAGS})[[:space:]]+(--[[:space:]]+)?${GREP_STRING}([[:space:];|&)\`]|\$)#\\1 _\\9#g"
GREP_FLAG_SED="s#(${GREP_AT}${GREP_FLAGS}[[:space:]]+-${GREP_LETTERS}*)F(${GREP_LETTERS}*([[:space:]]|\$))#\\1E\\6#g"
GREP_PATTERN_OPT="[[:space:]\"'](-[[:alnum:]]*[ef]|--(f|reg))|\\\\\$"
BARE_SED="s#[\"'\\\\]##g;s#<[[:alnum:]_-]+>#_#g;s#/dev/null##g"
OUTSIDE="(^|[^[:alnum:]_.}/~)]|[[:space:]]-[[:alnum:]]+)/|[.][.]/|TMPDIR"
SCRATCH_MARKER='lint-allow-shared-tmp:'

FILES=0
HITS=""
SCRATCH_HITS=""

# grep_failed <what>: exit 2+ means grep could not answer, which is not "no match".
grep_failed() {
    command printf 'lint-shared-tmp-body: grep failed on %s — not scanned, refusing to pass.\n' "$1" >&2
    exit 1
}

# has <ERE> <text>: grep without -q, which would invert a match under pipefail.
has() {
    local rc=0
    command printf '%s\n' "$2" | command grep -E -- "$1" >/dev/null || rc=$?
    [ "$rc" -le 1 ] || grep_failed "$2"
    return "$rc"
}

while IFS= read -r md; do
    [ -n "$md" ] || continue
    FILES=$((FILES + 1))
    rc=0
    matches="$(command grep -nE -e "$PATTERN" -e "$SCRATCH_PATTERN" "$md")" || rc=$?
    [ "$rc" -le 1 ] || grep_failed "$md"
    [ -n "$matches" ] || continue
    while IFS= read -r hit; do
        [ -n "$hit" ] || continue
        case "$hit" in
            *"$MARKER"*) continue ;;
        esac
        # Drop contained paths first: `--body-file "$ROOT"/tmp/x` is in-tree.
        fixed="$(command printf '%s\n' "$hit" | command sed -E "$CONTAINED_SED")"
        contained="$fixed"
        if ! has "$GREP_PATTERN_OPT" "$hit"; then
            fixed="$(command printf '%s\n' "$fixed" | command sed -E "$GREP_STRING_SED")"
        fi
        fixed="$(command printf '%s\n' "$fixed" | command sed -E "$GREP_FLAG_SED")"
        excused=0
        [ "$fixed" = "$contained" ] || excused=1
        if has "$PATTERN" "$fixed"; then
            HITS="${HITS}    ${md#"$SCAN_ROOT"/}:${hit}
"
            continue
        fi
        case "$hit" in
            *"$SCRATCH_MARKER"*) continue ;;
        esac
        # Drop mktemp templates, then ask whether a fixed name is still there.
        case "$hit" in
            *mktemp*) fixed="$(command printf '%s\n' "$fixed" | command sed -E "$TEMPLATE_SED")" ;;
        esac
        if has "$SCRATCH_PATTERN" "$fixed" || { [ "$excused" -eq 1 ] &&
            has "$OUTSIDE" "$(command printf '%s\n' "$fixed" | command sed -E "$BARE_SED")"; }; then
            SCRATCH_HITS="${SCRATCH_HITS}    ${md#"$SCAN_ROOT"/}:${hit}
"
        fi
    done <<EOF
$matches
EOF
done <<EOF
$(command find "$SCAN_ROOT" -type f -name '*.md' 2>/dev/null | LC_ALL=C sort)
EOF

if [ "$FILES" -eq 0 ]; then
    command printf 'lint-shared-tmp-body: scanned 0 markdown files under %s — refusing a vacuous pass.\n' "$SCAN_ROOT" >&2
    exit 1
fi

STATUS=0
if [ -n "$HITS" ]; then
    count="$(command printf '%s' "$HITS" | command grep -c .)"
    command printf 'PUBLISH BODY FROM SHARED HOST /tmp (another agent'"'"'s stale file gets posted, #1425):\n' >&2
    command printf '%s' "$HITS" >&2
    command printf '  Write the body to a unique worktree path and verify it before and after publishing —\n' >&2
    command printf '  see workflow/skills/ship-issue/deferred-findings.md — or mark a deliberate case with `%s <reason>`.\n' "$MARKER" >&2
    command printf '\n[FAIL] lint-shared-tmp-body: %s shared /tmp body recipe(s)\n' "$count" >&2
    STATUS=1
fi

if [ -n "$SCRATCH_HITS" ]; then
    count="$(command printf '%s' "$SCRATCH_HITS" | command grep -c .)"
    command printf 'FIXED-NAME SCRATCH IN SHARED HOST /tmp (a concurrent agent overwrites it, #1426):\n' >&2
    command printf '%s' "$SCRATCH_HITS" >&2
    command printf '  Use a worktree path such as .claude/tmp/<name> (mkdir -p it, rm it afterwards), or a\n' >&2
    command printf '  mktemp file — or mark a deliberate case with `%s <reason>`.\n' "$SCRATCH_MARKER" >&2
    command printf '\n[FAIL] lint-shared-tmp-body: %s fixed-name /tmp scratch path(s)\n' "$count" >&2
    STATUS=1
fi

[ "$STATUS" -eq 0 ] || exit "$STATUS"

command printf '[ok] shared-/tmp publish bodies: %s plugin markdown files, none publish from or keep fixed-name scratch in host /tmp.\n' "$FILES"
