# shellcheck shell=bash
# Per-fragment selection inside a split suite, for the narrowed pre-push run
# (#1330). SOURCED by a split suite's entry point, after source_fragments.
#
# WHY. tests/lib/narrow.sh selects whole STAGES. A split suite is one stage, so
# a push that touches one script it tests still runs every fragment — and for
# validate-golem-scripts (31 fragments, the repo's slowest stage) that was the
# floor under every push. This narrows one level further: the fragments whose
# text names what changed.
#
# WHEN. Only when PREPUSH_CHANGED_FILES is set and readable. run-all.sh unsets
# any inherited value and exports it ONLY on a narrowed run that passed every
# fail-open check, so a full CI run, `just test` and a bare run never narrow
# here (a narrowed PR leg under CI tiering does, #1329).
#
# HOW A FRAGMENT IS SELECTED. For each changed path the token set is the path,
# its basename and narrow_tokens' skill dir, plus two indirections a plain text
# match would miss:
#   - ALIASES: the entry point binds scripts to variables (`WT_RM="$SCRIPTS/
#     worktree-rm.sh"`) and fragments say `$WT_RM`, never the basename. Every
#     `NAME="…/<basename>"` assignment in the entry point adds `$NAME`/`${NAME}`.
#   - SOURCING: a script that `. "$SCRIPT_DIR/<basename>"`s the changed one is
#     affected too (config.sh is sourced by most of them). The closure is taken
#     transitively over the scripts dir, and each sourcer adds its own tokens.
#   - SHARED-LIBRARY HELPERS: a fragment often drives a script only through a
#     sandbox helper (`run_launch` runs `$LAUNCH`). Each lib FUNCTION whose body
#     matches a token adds its own name as a token, transitively, so the
#     fragments calling it are selected.
# Tokens are EREs with word boundaries, so `$WORK` does not hit `$WORKDIR` —
# a substring match there turned one helper into every fragment. Full-line
# comments never match, in a fragment, the entry point or a shared library: a
# doc line runs nothing, so it is not a dependency.
#
# FAIL TOWARD RUNNING MORE. Every fragment runs when any changed path is:
#   - under tests/lib/ (shared plumbing);
#   - the entry point, unless its diff only registers tests (next section);
#   - an undeclared file in the fragment dir (the wiring guard then fails it);
#   - named by a TOP-LEVEL line of a shared library (it runs for everyone);
#   - named by the entry point or a shared library but by NO fragment;
# and whenever the selection comes out empty — this function never runs zero.
#
# AN ENTRY-POINT EDIT THAT ONLY REGISTERS TESTS (#1875). Every new test adds a
# `run_fragment_test` line to the entry point, so treating each such edit as
# shared plumbing ran every fragment on almost every push. When each changed line
# is an ADDED registration or an ADDED fragment-list entry, the edit counts as a
# change to the fragments that own them. The diff runs from PREPUSH_CHANGED_BASE
# (the base of the pushed range, exported with the list by run-all.sh) to the
# working tree, which is what the suite runs. Anything else runs every fragment: a
# removed, moved or reworded line, no base, or a diff git cannot give.
#
# An ADDED full-line comment or blank line is ignored (#1880), because it runs
# nothing. Position decides: the fragment list is one command continued with `\`,
# and a comment or blank line inside it ends the list early, so one that follows a
# line ending in `\` runs every fragment. So does one on line 1, where it displaces
# the shebang. This holds only while the entry point has no heredoc or multi-line
# string, which validate-fragment-select.sh checks. An edit that adds ONLY such
# lines changes no test, so it selects nothing: other changed paths decide, and
# when it is the only change the never-zero rule runs every fragment.
#
# Only validate-golem-scripts.sh's line forms are read: a one-line `run_fragment_test
# test_x "desc"` at column 0, and a list entry indented four spaces. A suite that
# adopts this selector with other forms runs every fragment until they are added here.
#
# WHAT IT NEVER TOUCHES. source_fragments still sources every declared fragment
# and its wiring guard still runs: selection filters DISPATCH (run_fragment_test
# in fragments.sh), never the manifest. Tests dispatched with plain run_test run
# regardless.
#
# Bash-3.2 clean: no associative arrays; sets are newline-delimited strings.

# narrow_tokens (path, basename, skill dir) is the stage-level mapping's own
# token rule — reused, not re-derived, so the two levels agree on what a path
# "names". narrow.sh only defines functions and resets its own state vars.
# shellcheck source=tests/lib/narrow.sh
. "${BASH_SOURCE[0]%/*}/narrow.sh"

_FRAG_SELECTED=""

# _frag_in_set <set> <item> — exact membership in a newline-delimited set.
_frag_in_set() {
    case "
$1
" in
        *"
$2
"*) return 0 ;;
    esac
    return 1
}

# _frag_re <literal> — a filename as a pattern literal in BOTH a sed BRE and a
# grep ERE. `\`, `[`, `^` take a backslash (literal either way); every other
# metachar goes in a bracket, because a backslash would make `+ ? ( ) { } |`
# SPECIAL in a GNU BRE. A sed, not a ${v//./\\.} patsub: bash 5.2's
# patsub_replacement changed how a backslash in the replacement is read.
_frag_re() {
    command printf '%s' "$1" | command sed -e 's/[\\[^]/\\&/g' -e 's/[.*+?(){}|$]/[&]/g'
}

# _frag_sourcers <scripts-dir> <basename> — every *.sh in the dir that sources
# <basename> by a `.`/`source` line ending in `/<basename>` (quoted or not).
_frag_sourcers() {
    local dir="$1" base f
    base="$(_frag_re "$2")"
    for f in "$dir"/*.sh; do
        [ -f "$f" ] || continue
        if command grep -Eq "^[[:space:]]*(\\.|source)[[:space:]]+[^#]*/${base}\"?([[:space:]]|$)" \
            "$f" 2>/dev/null; then
            command printf '%s\n' "${f##*/}"
        fi
    done
}

# _frag_tokens <rel-path> <entry> <scripts-dir> <scripts-rel> — the token set
# for one changed path, ONE ERE PER LINE (see the header for what goes in).
# Every token is boundary-anchored so a short alias cannot ride a longer name:
# `$WORK` must not select every fragment that says `$WORKDIR`.
_frag_tokens() {
    local p="$1" entry="$2" sdir="$3" srel="$4"
    local bases b s added name b_re t
    while IFS= read -r t; do
        [ -n "$t" ] && command printf '%s\n' "$(_frag_re "$t")"
    done <<<"$(narrow_tokens "$p")"
    bases="${p##*/}"
    case "$p" in
        "$srel"/*)
            # Transitive sourcing closure, to a fixpoint.
            added=1
            while [ -n "$added" ]; do
                added=""
                while IFS= read -r b; do
                    [ -n "$b" ] || continue
                    while IFS= read -r s; do
                        [ -n "$s" ] || continue
                        if ! _frag_in_set "$bases" "$s"; then
                            bases="$bases
$s"
                            added=1
                        fi
                    done <<<"$(_frag_sourcers "$sdir" "$b")"
                done <<<"$bases"
            done
            ;;
    esac
    while IFS= read -r b; do
        [ -n "$b" ] || continue
        b_re="$(_frag_re "$b")"
        # The basename, bounded on the left so `config.sh` is not `foo-config.sh`.
        command printf '(^|[^[:alnum:]_.-])%s\n' "$b_re"
        # Entry-point aliases: NAME="…/<b>" (any prefix, so $SCRIPTS/ and
        # $REPO_ROOT/… both count), as `$NAME` or `${NAME}`.
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            command printf '[$][{]?%s([^[:alnum:]_]|$)\n' "$name"
        done <<<"$(command sed -n "s|^[[:space:]]*\\([A-Z_][A-Z0-9_]*\\)=\"[^\"]*/${b_re}\"[[:space:]]*\$|\\1|p" \
            "$entry" 2>/dev/null)"
    done <<<"$bases"
}

# _frag_names <patterns> <file...> — exit 0 when any ERE occurs on a CODE line
# of any file, 1 when none does, 2 when the match itself failed. Callers MUST
# tell 1 from 2: reading a matcher error as "no fragment names this" narrows
# away the very fragment that exercises the file. Full-line comments are skipped: a comment explaining that some other
# script stamps a value runs nothing, and matching it turned a golem-launch.sh
# push into a work-registry run. Newline-separated patterns are an alternation
# for both GNU and BSD grep -E. Captured, then matched from a here-string, never
# `| grep -q` (#928).
_frag_names() {
    local pats="$1" code rc=0
    shift
    [ -n "$pats" ] || return 1
    # The extraction obeys the same 1-vs-2 rule: grep exits 1 when every line
    # is a comment (genuinely nothing to name) but 2 on an unreadable file,
    # whose empty capture would otherwise read as a clean no-match below.
    code="$(command grep -hv '^[[:space:]]*#' "$@" 2>/dev/null)" || rc=$?
    [ "$rc" -le 1 ] || return 2
    command grep -qE -- "$pats" <<<"$code" 2>/dev/null
}

# _frag_lib_lines <lib> — every non-comment line of a shared library as
# `<function>\t<line>`, with `-` for a line outside any function. A function
# is the `name() {` … column-0 `}` shape every tests/lib file uses.
_frag_lib_lines() {
    command awk '
        /^[[:space:]]*#/ { next }
        /^[A-Za-z_][A-Za-z0-9_]*\(\)[[:space:]]*\{/ {
            fn = $0; sub(/\(.*/, "", fn); infn = 1; next
        }
        infn && /^}/ { infn = 0; next }
        NF { print (infn ? fn : "-") "\t" $0 }
    ' "$1" 2>/dev/null
}

# _frag_lib_expand <patterns> <lib...> — the shared-library indirection. A lib
# FUNCTION whose body matches a pattern stands between the changed path and the
# fragments that call it, so its name joins the patterns — transitively, since
# one helper calls another. Prints the extra patterns. Returns 2 when a TOP-LEVEL
# lib line matches — that code runs for every fragment, so all must run — and
# on any matcher error.
_frag_lib_expand() {
    local pats="$1" lib fn line extra="" seen="" added=1 hits top rc
    shift
    for lib in "$@"; do
        # An unreadable lib yields no lines from _frag_lib_lines, which every
        # grep below would read as "names nothing" — a matcher error, not a
        # no-match, so it forces ALL.
        [ -r "$lib" ] || return 2
        # Captured, then matched from a here-string: a `| grep -q` would SIGPIPE
        # the writer on a match and, under pipefail, invert the verdict (#928).
        # A matcher error (2) forces ALL exactly as a match (0) does.
        top="$(_frag_lib_lines "$lib" | command awk -F'\t' '$1 == "-"' | command cut -f2-)"
        rc=0
        command grep -qE -- "$pats" <<<"$top" 2>/dev/null || rc=$?
        [ "$rc" -eq 1 ] || return 2
    done
    while [ -n "$added" ]; do
        added=""
        for lib in "$@"; do
            # Same 1-vs-2 rule: an error here would silently drop helpers.
            # pipefail is set INSIDE the substitution, never inherited from the
            # caller (#1345): without it the pipeline reports sort's 0. grep is
            # the rightmost stage that can fail — cut and sort read everything.
            hits="$(
                set -o pipefail
                _frag_lib_lines "$lib" |
                    command awk -F'\t' '$1 != "-"' |
                    command grep -E -- "$pats${extra:+
$extra}" 2>/dev/null | command cut -f1 | command sort -u
            )" || rc=$?
            [ "${rc:-0}" -ne 2 ] || return 2
            rc=0
            while IFS= read -r fn; do
                [ -n "$fn" ] || continue
                _frag_in_set "$seen" "$fn" && continue
                seen="$seen${seen:+
}$fn"
                line="(^|[^[:alnum:]_])${fn}([^[:alnum:]_]|$)"
                extra="$extra${extra:+
}$line"
                added=1
            done <<<"$hits"
        done
    done
    [ -z "$extra" ] || command printf '%s\n' "$extra"
    return 0
}

# _frag_registration_names <entry> — read a `git diff -U0` of <entry> on stdin and
# print `test<TAB>name` / `file<TAB>name` per added registration / list entry, and
# `none<TAB>-` per added comment or blank line outside a continued command. <entry>
# must be the diff's new side: its text says which line each added line follows.
# Returns 1 when any changed line is something else. One removal is allowed: the
# old last list entry, replaced in place by itself plus ` \`, which is how an
# entry is appended after it.
_frag_registration_names() {
    [ -r "$1" ] || return 1
    command awk '
        !diff { cont[FNR] = /\\$/; next }
        /^@@/ { if (gone != "") bad = 1; hunk = 1; at = substr($3, 2) - 1; next }
        hunk && /^\+/ { at++ }
        !hunk { if (/^(old mode|new mode|Binary)/) bad = 1; next }
        /^-    [0-9A-Za-z._-]+\.sh$/ && gone == "" { gone = substr($0, 2); next }
        gone != "" {
            if ($0 != "+" gone " \\") bad = 1
            gone = ""
            next
        }
        /^\+    [0-9A-Za-z._-]+\.sh( \\)?$/ { print "file\t" $2; next }
        /^\+run_fragment_test test_[a-z0-9_]+ "([^"\\$`]|\\.)*"$/ { print "test\t" $2; next }
        # Space and tab only: bash runs a line that starts with any other whitespace.
        /^\+[ \t]*(#|$)/ && at > 1 && !cont[at - 1] { print "none\t-"; next }
        { bad = 1 }
        END { exit (bad || gone != "") ? 1 : 0 }
    ' "$1" diff=1 -
}

# _frag_registered <repo-root> <entry-rel> — the fragments that own what the
# entry point's diff registers, one per line; none when it adds only comments or
# blank lines. Returns 1, printing why, when the edit is anything more than that or
# cannot be read.
_frag_registered() {
    local root="$1" erel="$2" base="${PREPUSH_CHANGED_BASE:-}" diff names kind name f out=""
    case "$base" in
        "" | *[!0-9a-f]*)
            command printf 'no base commit to diff it from'
            return 1
            ;;
    esac
    # The flags pin the format against the user's own git config.
    diff="$(git -C "${root:?}" diff -U0 --inter-hunk-context=0 --no-color --no-ext-diff --no-textconv --no-renames \
        "$base" -- "$erel" 2>/dev/null)" || {
        command printf 'its diff from %s is unreadable' "$base"
        return 1
    }
    names="$(_frag_registration_names "$root/$erel" <<<"$diff")" && [ -n "$names" ] || {
        command printf 'the edit does more than register tests'
        return 1
    }
    while IFS='	' read -r kind name; do
        [ "$kind" != none ] || continue
        f="$name"
        # fragment_of is dispatch's own owner lookup, so the two always agree.
        [ "$kind" = file ] || f="$(fragment_of "$name" 2>/dev/null)" || f=""
        if [ -z "$f" ] || ! _frag_in_set "$_FRAG_DECLARED" "$f"; then
            command printf '%s belongs to no declared fragment' "$name"
            return 1
        fi
        out="$out${out:+
}$f"
    done <<<"$names"
    command printf '%s\n' "$out"
}

# select_fragments <repo-root> <entry> <scripts-dir> [<shared-lib>...]
# Reads _FRAG_DIR / _FRAG_DECLARED / _FRAG_OWNERS (set by source_fragments),
# PREPUSH_CHANGED_FILES and PREPUSH_CHANGED_BASE. Sets _FRAG_SELECTED to the newline-delimited fragments
# to dispatch, or "" for all, and prints one line saying which.
select_fragments() {
    local root="$1" entry="$2" sdir="$3"
    shift 3
    local erel srel fdir_rel p toks extra rc f hit total sel n all=""
    _FRAG_SELECTED=""
    [ -n "${PREPUSH_CHANGED_FILES:-}" ] || return 0
    if [ ! -r "$PREPUSH_CHANGED_FILES" ]; then
        command printf 'fragment narrowing: ALL fragments — changed-file list unreadable\n'
        return 0
    fi
    erel="${entry#"$root"/}"
    srel="${sdir#"$root"/}"
    fdir_rel="${_FRAG_DIR#"$root"/}"
    total="$(command printf '%s\n' "$_FRAG_DECLARED" | command awk 'NF' | command wc -l | command tr -d ' ')"
    sel=""
    while IFS= read -r p || [ -n "$p" ]; do
        p="${p#./}"
        [ -n "$p" ] || continue
        case "$p" in
            *[!A-Za-z0-9._/-]*)
                # Tokens are built by splicing the name into sed and ERE text;
                # a metachar the escaper or sed's `|` delimiter mishandles would
                # drop tokens silently. No tracked path has one, so refuse
                # rather than trust the escaping.
                all="$p has characters outside [A-Za-z0-9._/-]"
                break
                ;;
            tests/lib/*)
                all="$p is shared suite plumbing"
                break
                ;;
            "$erel")
                rc=0
                extra="$(_frag_registered "$root" "$erel")" || rc=$?
                if [ "$rc" -ne 0 ]; then
                    all="$p is shared suite plumbing (${extra:-its diff could not be read})"
                    break
                fi
                while IFS= read -r f; do
                    [ -n "$f" ] || continue
                    _frag_in_set "$sel" "$f" || sel="$sel${sel:+
}$f"
                done <<<"$extra"
                continue
                ;;
            "$fdir_rel"/*)
                if _frag_in_set "$_FRAG_DECLARED" "${p##*/}"; then
                    _frag_in_set "$sel" "${p##*/}" || sel="$sel${sel:+
}${p##*/}"
                    continue
                fi
                all="$p is in the fragment dir but not declared"
                break
                ;;
        esac
        toks="$(_frag_tokens "$p" "$entry" "$sdir" "$srel")"
        if [ "$#" -gt 0 ]; then
            rc=0
            extra="$(_frag_lib_expand "$toks" "$@")" || rc=$?
            if [ "$rc" -ne 0 ]; then
                all="$p is named at the top level of a shared library (or the match failed)"
                break
            fi
            [ -z "$extra" ] || toks="$toks
$extra"
        fi
        hit=""
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            rc=0
            _frag_names "$toks" "$_FRAG_DIR/$f" || rc=$?
            case "$rc" in
                0)
                    hit=1
                    _frag_in_set "$sel" "$f" || sel="$sel${sel:+
}$f"
                    ;;
                1) ;;
                *)
                    all="matching $p against $f failed"
                    break
                    ;;
            esac
        done <<<"$_FRAG_DECLARED"
        [ -z "$all" ] || break
        if [ -z "$hit" ]; then
            rc=0
            _frag_names "$toks" "$entry" "$@" || rc=$?
            if [ "$rc" -ne 1 ]; then
                all="$p is named by the entry point or a shared library but by no fragment (or the match failed)"
                break
            fi
        fi
    done <"$PREPUSH_CHANGED_FILES"
    if [ -z "$all" ] && [ -z "$sel" ]; then
        all="no fragment names a changed path (never run zero)"
    fi
    if [ -n "$all" ]; then
        command printf 'fragment narrowing: ALL %s fragments — %s\n' "$total" "$all"
        return 0
    fi
    _FRAG_SELECTED="$sel"
    n="$(command printf '%s\n' "$sel" | command awk 'NF' | command wc -l | command tr -d ' ')"
    command printf 'fragment narrowing: running %s of %s fragments (PREPUSH_CHANGED_FILES; CI runs all): %s\n' \
        "$n" "$total" "$(command printf '%s\n' "$sel" | command tr '\n' ' ' | command sed 's/ $//')"
}
