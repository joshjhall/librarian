#!/usr/bin/env bash
# check-repo-baseline — Deterministic Pre-Scan
#
# Compares a repo's hooks, CI, tool config, test entry point and docs with the
# repo-baseline spec, whose tool list is baseline.tsv beside this file. A
# non-empty file list triggers ONE repo-wide check from the git root; an empty
# list emits nothing (issue #64). How the evidence is read (comment stripping,
# two-level expansion, named versus invoked) is documented once, in patterns.py.
#
# Input:  $1 = file containing paths to scan (one per line)
# Output: TSV to stdout: file\tline\tcategory\tevidence\tcertainty
set -euo pipefail

FILE_LIST="${1:?Usage: patterns.sh <file-list>}"

if [ ! -f "$FILE_LIST" ]; then
    echo "Error: file list not found: $FILE_LIST" >&2
    exit 1
fi

# --- runtime selection: prefer python3>=3.11, else this bash fallback --------
# Runtime: Python 3.11+ primary (patterns.py); this bash body is the portable
# fallback. PATTERNS_FORCE_BASH=1 forces bash. See CLAUDE.md § Key conventions.
_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "${PATTERNS_FORCE_BASH:-0}" != "1" ] && [ -f "$_here/patterns.py" ] &&
    command -v python3 >/dev/null 2>&1 &&
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    exec python3 "$_here/patterns.py" "$@"
fi

# --- input-shape guard (#816) -----------------------------------------------
# The file-list argument is a list of PATHS, one per line -- not a diff. Handed
# a diff, the scan loop reads each diff line as a path, matches nothing, emits
# nothing, and exits 0: an output indistinguishable from a genuinely clean scan.
# That is the #538/#571 failure (a gate that sits inert and reads as a pass)
# reached through the INPUT rather than the runtime, and it is easy to hit --
# both inputs come from adjacent `git diff` invocations differing only by
# `--name-only`, and both are plausibly named `*.diff`.
#
# Two checks, deliberately different in severity:
#
#   DIFF SHAPE -> hard failure (exit 1). Unambiguous: no file list contains a
#     `diff --git`/`@@`/`+++`/`--- ` line, so there is no legitimate input this
#     rejects, and the silent-zero scan is exactly what the caller must not get.
#
#   NOTHING RESOLVES -> stderr warning, exit code UNCHANGED. This one cannot be
#     an error: a list naming only deleted files is legitimate (the paths are
#     gone by design), and an EMPTY list exiting 0 in silence is a contract
#     tests/validate-prescans.sh pins for every pre-scan. So it is a warning
#     that catches stale lists and wrong-cwd invocations without breaking either
#     real case -- which is why it is guarded on a NON-EMPTY list.
#
# BASH_SOURCE[0], not $0: inside a function it names the file this function was
# DEFINED in, so the message stays correct under a symlink, a relative
# invocation from another cwd, or a `source` -- the same reasoning the SCRIPT_DIR
# computation elsewhere in these scanners uses.
# The multi-byte Unicode format characters the reflected line must not carry:
# the zero-width family (U+200B-200F), bidi overrides/embeddings (U+202A-202E),
# bidi isolates (U+2066-2069) and BOM (U+FEFF). A bidi override is the dangerous
# one: it makes the reflected text RENDER reversed, so a hostile path can display
# as something other than what it is.
#
# Built with printf as LITERAL UTF-8 bytes, not written as \xNN escapes -- those
# are a GNU sed extension that BSD sed reads as literal text, which is the silent
# #679 failure class (the pattern stops matching and nothing reports it).
# An ALTERNATION, not a bracket class: a bracket over multi-byte sequences
# matches byte-wise and can split a character.
#
# This is what keeps the bash fallback in step with _strip_control() in the
# python primary, whose isprintable() rejects category Cf for free. Without it
# the two runtimes diverge on exactly the path the fallback exists to serve
# (measured: RTLO survived in bash, was stripped in python).
_PRESCAN_BIDI_BYTES="$(command printf '\342\200\213|\342\200\214|\342\200\215|\342\200\216|\342\200\217|')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '\342\200\252|\342\200\253|\342\200\254|\342\200\255|\342\200\256|')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '\342\201\246|\342\201\247|\342\201\250|\342\201\251|\357\273\277')"

assert_file_list_shape() {
    local list="$1"
    local tool="${BASH_SOURCE[0]##*/}"
    local line total=0 resolved=0

    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        total=$((total + 1))
        case "$line" in
            'diff --git '* | '--- '* | '+++ '* | '@@ '*)
                # STRIP CONTROL BYTES before echoing the line back. The input is
                # caller-supplied and may come from an untrusted diff; raw ESC/BEL
                # reaching the operator's terminal can move the cursor, hide
                # following output, or drive an OSC title-bar sequence. Keep tab
                # (\011) so indentation still reads. Measured: without this, a
                # crafted `diff --git \033[31m...\033]0;X\007` line renders as
                # live escapes rather than text.
                # Two passes, because one tool cannot do both portably.
                # (1) tr strips single-byte C0 controls + DEL (ESC, BEL, ...).
                #     Tab (\011) is kept so indentation still reads.
                # (2) sed strips the MULTI-BYTE Unicode format characters that
                #     tr cannot express: bidi overrides/isolates (U+202A-202E,
                #     U+2066-2069), the zero-width family (U+200B-200F) and BOM
                #     (U+FEFF). A bidi override is the dangerous one -- it makes
                #     the reflected path RENDER in reverse, so `evil.js` can be
                #     displayed as something else entirely. `tr -d '[:cntrl:]'`
                #     does NOT cover these (locale-dependent, and C0-only in the
                #     C locale, measured), which is why they are enumerated as
                #     literal UTF-8 byte sequences -- a spelling that behaves
                #     identically under BSD and GNU sed.
                #     This mirrors _strip_control() in the python primary, whose
                #     `isprintable()` rejects category Cf for free. Without pass
                #     (2) the two runtimes DIVERGE on exactly the fallback path
                #     the bash body exists to serve (verified: RTLO survived in
                #     bash and was stripped in python).
                _safe_line="$(command printf '%s' "$line" |
                    command tr -d '\000-\010\013-\037\177' |
                    command sed -E "s/(${_PRESCAN_BIDI_BYTES})//g")"
                echo "Error: ${tool}: input looks like a DIFF, not a file list: ${list}" >&2
                echo "  Offending line: ${_safe_line}" >&2
                echo "  Expected one path per line -- did you mean 'git diff --name-only'?" >&2
                echo "  Refusing to scan: a diff matches no path, so this would emit nothing and exit 0, which reads as a clean scan." >&2
                exit 1
                ;;
        esac
        if [ -e "$line" ]; then
            resolved=$((resolved + 1))
        fi
    done <"$list"

    if [ "$total" -gt 0 ] && [ "$resolved" -eq 0 ]; then
        echo "Warning: ${tool}: no path listed in ${list} exists (${total} non-empty lines); scanning nothing." >&2
        echo "  A stale list or a wrong working directory yields an empty scan that reads as clean. Findings below (if any) are from a partial view." >&2
    fi
}

assert_file_list_shape "$FILE_LIST"

# Read the passed file list into an array of non-empty, non-blank paths. The
# whole scan is gated on this: an empty list means there is nothing to evaluate,
# so emit nothing and exit 0 rather than scanning the project root regardless.
FILES=()
while IFS= read -r _line || [ -n "$_line" ]; do
    # Trim surrounding whitespace; skip blank lines.
    _line="${_line#"${_line%%[![:space:]]*}"}"
    _line="${_line%"${_line##*[![:space:]]}"}"
    [ -n "$_line" ] && FILES+=("$_line")
done <"$FILE_LIST"

if [ "${#FILES[@]}" -eq 0 ]; then
    exit 0
fi

TABLE="$_here/baseline.tsv"
# The ( ) here and below: under "set -e", bash 3.2 exits on a failing "command X"
# even where its status is being tested, so the message would never print.
if [ ! -r "$TABLE" ] || ! (command grep '^[^#]' "$TABLE" >/dev/null); then
    echo "Error: patterns.sh: baseline.tsv is missing or empty" >&2
    exit 1
fi
if [ ! -f "$_here/ci-hook-rules.sh" ]; then
    echo "Error: patterns.sh: ci-hook-rules.sh is missing beside it; refusing a partial scan that would read as clean" >&2
    exit 1
fi
# shellcheck source=plugins/review-audit/skills/check-repo-baseline/ci-hook-rules.sh
. "$_here/ci-hook-rules.sh"

# Byte semantics everywhere: the repo's files may hold any encoding.
export LC_ALL=C
git_failed() {
    echo "Error: patterns.sh: git cannot read this repo; refusing a partial scan that would read as clean. Run it inside a git work tree." >&2
    exit 1
}
ROOT="$(command git rev-parse --show-toplevel)" || git_failed
# Asked once for its status alone: the pipeline that reads the list ends in a
# grep, whose "no match" exit is legitimate.
(command git -C "$ROOT" ls-files -z >/dev/null) || git_failed
NL='
'
TAB="$(printf '\t')"

# CI that runs the pre-commit framework runs every hook in its config.
PRE_COMMIT_RX='pre-commit +run|pre-commit/action'
LINT_RX='[a-z]*lint|clippy|prettier|pre-commit'
PKG='(npm|pnpm|yarn|bun)( +run)?'
TEST_CALL_RX="just +test|make +(test|check)|$PKG +test|tests?/run[A-Za-z0-9_-]*[.]sh"
DOC_LINT_RX="(just|make|$PKG) +lint|lefthook +run|pre-commit +run|ruff +check|dprint +check|rumdl +check|shellcheck +-|cargo +clippy"
DOC_TEST_RX="$TEST_CALL_RX|cargo +(test|nextest)|go +test|pytest|bats +tests?"
DOC_HOOK_RX='(lefthook|pre-commit) +install|(just|make) +[a-z-]*hooks'
SELECTOR_RX='changed[-_]|[-_]changed|affected|narrow|testmon|paths-filter|ci::full-tests|diff .*--name-only'
# A tool that is itself the selector: two sides that run the same one share it.
SELECTOR_TOOL_RX='testmon|nx +affected|--changedSince|--changed-since'
FALLBACK_RX='full[-_ ]?(suite|run|matrix)|run[-_ ]?full|fall(s|ing)?[-_ ]?(back|open)'
# `--all` is a fallback only on a line that runs something (`git fetch --all`).
ALL_RX='--all([^-a-z]|$)'
ALL_CALL_RX="$TEST_CALL_RX|run-many|[A-Za-z0-9_-]+[.](sh|bash|py|js|mjs|ts|rb)"
LABEL_RX='ci::full-tests|labels.*full|full.*labels'

emit() { # rel category evidence certainty
    printf '%s\t1\t%s\t%s\t%s\n' "$ROOT/$1" "$2" "$3" "$4"
}

is_file() { [ -f "$ROOT/$1" ]; }

first_file() { # the first of the given paths that exists, or nothing
    local f
    for f in "$@"; do
        if is_file "$f"; then
            printf '%s' "$f"
            return 0
        fi
    done
}

raw() { # rel -> its lines, CR dropped; nothing when absent
    is_file "$1" || return 0
    if [ ! -r "$ROOT/$1" ]; then
        echo "Warning: patterns.sh: cannot read $1; skipped" >&2
        return 0
    fi
    command tr -d '\r' <"$ROOT/$1"
    echo # a file with no final newline must not merge into the next one
}

clean() { # rel... -> lines minus comments and bare config filenames
    local f
    for f in "$@"; do
        raw "$f"
    done | command sed -E \
        -e 's/(^|[[:space:]])#.*$//' \
        -e 's/(^|[^A-Za-z0-9/_.-])[._]?[a-z]+[.](jsonc|json|toml|yaml|yml)/\1/g'
}

# No `grep -q`: under pipefail its early exit SIGPIPEs the writer and turns a
# match into a failure.
matches() { printf '%s\n' "$1" | command grep -E -- "$2" >/dev/null; }

has() { # text pattern: some line names the pattern as a whole word
    matches "$1" "(^|[^A-Za-z0-9_])($2)([^A-Za-z0-9_]|\$)"
}

runs() { # own reached pattern: own names it, or the expansion invokes it
    # `typos)` needs its `(` on the line and `typos|` never counts: both are
    # otherwise case labels, which are data.
    local lead="[^A-Za-z0-9_\"']"
    has "$1" "$3" ||
        matches "$2" "(^|$lead)($3)([@ ;&<>]|\$)|[(]([^()]*$lead)?($3)[)]"
}

section() { # text key -> the top-level `key:` block
    printf '%s\n' "$1" | command awk -v k="$2:" '
        /^[^ \t]/ { on = (index($0, k) == 1) }
        on'
}

recipe() { # text tool name -> recipe body, plus `tool dep` per prerequisite
    printf '%s\n' "$1" | command awk -v tool="$2" -v name="$3" '
        /^[^ \t]/ {
            h = $0
            sub(/^@/, "", h)
            on = (match(h, /^[A-Za-z_][A-Za-z0-9_-]*/) &&
                substr(h, 1, RLENGTH) == name && h ~ /^[^:]*:([^=]|$)/)
            if (on) {
                sub(/.*:/, "", h)
                gsub(/[()]/, " ", h)
                n = split(h, dep, " ")
                for (i = 1; i <= n; i++) print tool " " dep[i]
                next
            }
        }
        on'
}

has_recipe() { # text tool name: the recipe exists; a comment-only body does not count
    matches "$(recipe "$1" "$2" "$3")" '[^[:space:]]'
}

# Command position only: a message that says "run just lint" runs nothing. A quote
# may open the command only after a YAML key or dash; in a script it opens data.
RECIPE_REF="(^[ $TAB]*(- +)?((run|script): *)?|^[ $TAB]*(- +|(- +)?(run|script): *)[\"']|[;&|({!] *|(then|do|else|if) +)@?(just|make) +[A-Za-z_][A-Za-z0-9_-]*"

refs() { # text -> "kind name" per thing the text runs
    printf '%s\n' "$1" | command grep -oE 'lefthook run [a-z-]+' |
        command awk '{ print "lefthook " $NF }' || true
    printf '%s\n' "$1" |
        command grep -oE "$RECIPE_REF" |
        command sed -E 's/^.*(just|make) +([^ ]*)$/\1 \2/' || true
    printf '%s\n' "$1" | command grep -oE '[A-Za-z0-9_./-]+[.](sh|bash)([^A-Za-z0-9_]|$)' |
        command sed -E -e 's/[^A-Za-z0-9_]$//' -e 's/^/file /' || true
}

hook_scripts() { # text -> text with each lefthook `scripts:` name as the path it runs
    local source stage="" line path
    local rx="^([ $TAB]+(- +)?(script: *)?)[\"']?([A-Za-z0-9_.-]+[.](sh|bash))[\"']?:?[ $TAB]*\$"
    source="$(printf '%s\n' "$1" |
        command sed -nE "s/^source_dir: *[\"']?([A-Za-z0-9_.\/-]+).*/\\1/p" | command tail -n 1)"
    while IFS= read -r line; do
        case "$line" in "" | " "* | "$TAB"*) ;; *) stage="${line%%:*}" ;; esac
        if [[ "$line" =~ $rx ]]; then
            path="${source:-.lefthook}/$stage/${BASH_REMATCH[4]}"
            if is_file "$path"; then line="${BASH_REMATCH[1]}$path:"; fi
        fi
        printf '%s\n' "$line"
    done <<EOF
$1
EOF
}

script() { # a repo script named as $1; `$ROOT/x.sh` arrives as `ROOT/x.sh`
    local p="$1"
    while :; do
        case "$p" in
            ./* | /*) p="${p#*/}" ;;
            *) break ;;
        esac
    done
    case "/$p/" in */../*) return 0 ;; esac
    if ! is_file "$p"; then
        case "$p" in */*) p="${p#*/}" ;; esac
    fi
    clean "$p"
}

resolve() { # kind name
    case "$1" in
        lefthook) section "$HOOKS" "$2" ;;
        just) recipe "$JUST" just "$2" ;;
        make) recipe "$MAKE" make "$2" ;;
        file) script "$2" ;;
    esac
}

lost() { # kind name: a script this repo has, or one reached through `..`
    [ "$1" = file ] || return 1
    case "/$2/" in */../*) return 0 ;; esac
    case "$NL$NAMES$NL" in *"$NL${2##*/}$NL"*) return 0 ;; esac
    return 1
}

# A leading echo/printf and its arguments, up to an unquoted `|`, `;` or `&`.
# Redirections (`>&2`, `&>log`) and escapes (`\;`) are part of the arguments.
MESSAGE="^[ $TAB]*@?(command +)?(echo|printf) "
MESSAGE_ARGS='(>&|&>|\\.|[^"\\'"'"'|;&]|"([^"\\]|\\.)*"|'"'"'[^'"'"']*'"'"')*'
# The message up to a `$(` the shell runs: whole strings, then at most one open
# double quote, then any substitutions this one is nested in. Six groups; it runs
# only on lines that match MESSAGE, and sed has nine.
BEFORE="(^[ $TAB]*@?[a-z]+ $MESSAGE_ARGS(\"([^\"\\\\]|\\\\.)*)?([\$][(][^()]*)*)[\$][(]"
# The message up to its FIRST such `$(`: no token here can step over one.
IN_QUOTES='([$]*(\\.|[^"\\$(])|[(])*'
TO_FIRST_OPEN="^[ $TAB]*@?[a-z]+ ([\$]*(>&|&>|\\\\.|[^\"'|;&\\\\\$(]|\"${IN_QUOTES}[\$]*\"|'[^']*')|[(])*(\"${IN_QUOTES})?[\$]*[\$][(]"

spoken() { # stdin minus the text it only prints; what that text feeds is kept
    # The shell runs a `$(...)` inside a message unless single quotes or a
    # backslash protect it. Innermost first, each plain pair of parentheses is
    # blanked, so that the `)` that ends a substitution is the next one, and each
    # substitution moves to the end as its own command. What is still open
    # continues on the next line, so the rest of this one runs. Backticks stay
    # text: in a message they are nearly always markdown (run `just lint`).
    # A quote left at the front never closed on its line, so it is all message.
    command sed -E -e "/$MESSAGE/!b" \
        -e ':sub' -e 's/([^$])[(]([^()]*)[)]/\1 \2 /g' -e 'tsub' \
        -e "s/$BEFORE([^()]*)[)](.*)\$/\\1\\8;\\7/" -e 'tsub' \
        -e "s/$TO_FIRST_OPEN//" -e 't' \
        -e "s/$MESSAGE$MESSAGE_ARGS//" -e "/^[\"']/d"
}

# expand TEXT — sets EXPANDED to what TEXT runs, two levels deep, minus what it
# only prints, and CUT=1 when that is not everything: a script of this repo
# that did not resolve, or something left to follow. Globals, because a subshell could return only one.
expand() {
    local out="" frontier="$1" seen="$NL" new kind name body
    CUT=0
    for _ in 1 2; do
        new=""
        while read -r kind name; do
            [ -n "$name" ] || continue
            case "$seen" in *"$NL$kind $name$NL"*) continue ;; esac
            seen="$seen$kind $name$NL"
            body="$(resolve "$kind" "$name")"
            case "$body" in *[![:space:]]*) ;; *) if lost "$kind" "$name"; then CUT=1; fi ;; esac
            new="$new$NL$body"
        done <<EOF
$(refs "$frontier" | command sort -u)
EOF
        frontier="$(printf '%s\n' "$new" | spoken)"
        out="$out$NL$frontier"
    done
    while read -r kind name; do
        [ -n "$name" ] || continue
        case "$seen" in *"$NL$kind $name$NL"*) continue ;; esac
        if lost "$kind" "$name" || matches "$(resolve "$kind" "$name")" '[^[:space:]]'; then
            CUT=1
            break
        fi
    done <<EOF
$(refs "$frontier" | command sort -u)
EOF
    EXPANDED="$out"
}

# A name can reach the `file` column, where a tab or newline in it would forge a
# finding, so a name with a control character is skipped, and said so.
warn_control() { # dir
    local f
    for f in "$ROOT/$1"/*; do
        case "${f##*/}" in *[[:cntrl:]]*)
            echo "Warning: patterns.sh: $1 has a name with a control character; skipped" >&2
            return 0
            ;;
        esac
    done
}

listing() { # dir suffix... -> regular, non-hidden files, sorted
    local d="$1" f s
    shift
    warn_control "$d"
    for f in "$ROOT/$d"/*; do
        [ -f "$f" ] || continue
        case "${f##*/}" in *[[:cntrl:]]*) continue ;; esac
        for s in "$@"; do
            case "$f" in *"$s") printf '%s\n' "$d/${f##*/}" ;; esac
        done
    done
}

clean_list() { # newline-separated rels
    local f
    while IFS= read -r f; do
        [ -z "$f" ] || clean "$f"
    done <<EOF
$1
EOF
}

has_config() { # `a|b|file:text`
    local rest="$1|" alt name text
    while [ -n "$rest" ]; do
        alt="${rest%%|*}"
        rest="${rest#*|}"
        name="${alt%%:*}"
        is_file "$name" || continue
        case "$alt" in
            *:*)
                text="${alt#*:}"
                raw "$name" | command grep -F -- "$text" >/dev/null && return 0
                ;;
            *) return 0 ;;
        esac
    done
    return 1
}

# --- the test selector ---
# One side's (pre-push's or CI's) selector, as far as text shows it. A line that
# only feeds a linter (`git diff --name-only | xargs shellcheck`) selects no tests.
selecting() { # text -> its selecting lines
    printf '%s\n' "$1" | command grep -E -- "$SELECTOR_RX" |
        command grep -vE -- "(^|[^A-Za-z0-9_])($lint_rx)([^A-Za-z0-9_]|\$)" || true
}

programs() { # text -> the tracked scripts it names, in tracked order
    # The path as written, or without its first part (`$ROOT/x.sh` arrives as
    # `ROOT/x.sh`). A directory the scan cannot read leaves only the basename, which
    # every tracked script of that name matches. One that matches nothing is `?` and
    # its basename.
    {
        printf '%s\n' "$TRACKED"
        echo //
        printf '%s\n' "$1" |
            command grep -oE '[A-Za-z0-9_./-]+[.](sh|bash|py|js|mjs|ts|rb)([^A-Za-z0-9_]|$)' |
            command sed -E -e 's/[^A-Za-z0-9_]$//' | command sort -u || true
    } | command awk '
        function base(p) { sub(/.*\//, "", p); return p }
        $0 == "//" { named = 1; next }
        !named {
            if ($0 ~ /^[A-Za-z0-9_.\/@+-]+$/) { path[++n] = $0; tracked[$0] = 1; bases[base($0)] = 1 }
            next
        }
        {
            while ($0 ~ /^[.]?\//) sub(/^[.]?\//, "")
            short = $0
            sub(/^[^\/]*\//, "", short)
            dots = ($0 ~ /[.][.]/)
            if (!dots && ($0 in tracked)) want[$0] = 1
            else if (!dots && (short in tracked)) want[short] = 1
            else if (base($0) in bases) wantbase[base($0)] = 1
            else print "?" base($0)
        }
        END { for (i = 1; i <= n; i++) if ((path[i] in want) || (base(path[i]) in wantbase)) print path[i] }'
}

selector_files() { # text -> tracked scripts it names whose own text selects
    local f named
    named="$(programs "$1")"
    while IFS= read -r f; do
        case "$f" in "" | "?"*) continue ;; esac
        if [ -n "$(selecting "$(clean "$f")")" ]; then printf '%s\n' "$f"; fi
    done <<EOF
$named
EOF
}

common() { # text text: some non-blank line is in both, ignoring outer blanks
    {
        printf '%s\n' "$1"
        echo //
        printf '%s\n' "$2"
    } | command awk '
        $0 == "//" { second = 1; next }
        { gsub(/^[ \t\v\f]+|[ \t\v\f]+$/, "") }
        $0 == "" { next }
        !second { seen[$0] = 1; next }
        $0 in seen { found = 1 }
        END { exit (found ? 0 : 1) }'
}

inline() { # text files -> its commands that are not in those files, without what
    # YAML puts around them: a list dash, `run:` or `script:`, and quotes.
    # The text goes first: a selecting line is never `//`, but a file may hold one.
    # It has a followed script's lines as `spoken` leaves them, so match both forms.
    {
        printf '%s\n' "$1"
        echo //
        clean_list "$2"
        clean_list "$2" | spoken
    } | command awk '
        $0 == "//" { inside = 1; next }
        {
            gsub(/^[ \t\v\f]+|[ \t\v\f]+$/, "")
            sub(/^(- +)?((run|script): *)?["\047]?/, "")
            sub(/["\047]$/, "")
        }
        !inside { own[$0] = 1; next }
        { delete own[$0] }
        END { for (line in own) print line }'
}

not_entry() { # text -> its script names, less the test entry points
    programs "$1" | command grep -vE '(^|[/?])run([-_]all)?[.]sh$' || true
}

tools() { # text -> the selecting tools it runs, with `--changedSince` spelled one way
    printf '%s\n' "$1" | command grep -oE -- "$SELECTOR_TOOL_RX" |
        command tr -d ' -' | command tr '[:upper:]' '[:lower:]' || true
}

shares() { # the sides reach one selecting script, hand their selection to one
    # script that is not just the test entry point, run the same selecting tool, or
    # run the same line outside a script (one recipe). Two scripts holding the same
    # line are two copies.
    common "$push_files" "$cisel_files" ||
        common "$(not_entry "$push_lines")" "$(not_entry "$cisel_lines")" ||
        common "$(tools "$push_lines")" "$(tools "$cisel_lines")" ||
        common "$(inline "$push_lines" "$push_files")" "$(inline "$cisel_lines" "$cisel_files")"
}

falls_back() { # text; the label's own line shows the override, not the fallback
    local text
    text="$(printf '%s\n' "$1" | command grep -viE -- "$LABEL_RX")" || true
    printf '%s\n' "$text" | command grep -iE -- "$FALLBACK_RX" >/dev/null ||
        has "$(printf '%s\n' "$text" | command grep -iE -- "$ALL_RX" || true)" "$ALL_CALL_RX"
}

no_fallback() { # config where
    emit "$1" "incomplete-test-selector" \
        "The test selector in $2 shows no full-suite fallback: run everything on an unmapped, deleted or cross-cutting path [test-tiers.md]" MEDIUM
}

scan_selector() { # rows for a selector the sides do not share, or an incomplete one
    # With no pre-push stage or no CI, that gap has its own row, so only the
    # selector that does exist is checked.
    local both_exist=1
    if [ -z "$prepush" ] || [ -z "$ci_files" ]; then both_exist=0; fi
    local push_where="${push_files%%"$NL"*}" ci_where="${cisel_files%%"$NL"*}"
    local push_body ci_body shared=0 push_ok=1 ci_ok=1
    push_where="$hook_target${push_where:+ via $push_where}"
    ci_where="$ci_target${ci_where:+ via $ci_where}"
    # The fallback may sit in a selecting script or next to the call to it.
    push_body="$prepush$NL$(clean_list "$push_files")"
    ci_body="$ci_text$NL$(clean_list "$cisel_files")"
    if shares; then shared=1; fi
    if [ "$both_exist" -eq 0 ]; then
        :
    elif [ "$shared$push_sel$ci_sel" = 011 ]; then
        emit "$hook_target" "unshared-test-selector" \
            "pre-push ($push_where) and CI ($ci_where) select tests in different ways: call one selector script from both [test-tiers.md]" MEDIUM
    elif [ "$shared$ci_sel" = 01 ]; then
        emit "$hook_target" "unshared-test-selector" \
            "CI ($ci_where) selects tests but pre-push ($hook_target) shows no test selector: call one selector script from both [test-tiers.md]" MEDIUM
    elif [ "$shared" -eq 0 ]; then
        emit "$ci_target" "unshared-test-selector" \
            "pre-push ($push_where) selects tests but CI ($ci_target) shows no test selector: call one selector script from both [test-tiers.md]" MEDIUM
    fi
    if [ "$push_sel" -eq 1 ] && ! falls_back "$push_body"; then push_ok=0; fi
    if [ "$ci_sel" -eq 1 ] && ! falls_back "$ci_body"; then ci_ok=0; fi
    if [ "$shared" -eq 1 ]; then
        # One selector: either side may show its fallback, and it gets one row.
        if [ "$push_ok$ci_ok" != 00 ]; then push_ok=1; fi
        ci_ok=1
    fi
    [ "$push_ok" -eq 1 ] || no_fallback "$hook_target" "$push_where"
    [ "$ci_ok" -eq 1 ] || no_fallback "$ci_target" "$ci_where"
    if [ "$ci_sel" -eq 1 ] && ! (printf '%s\n' "$ci_body" | command grep -iE -- "$LABEL_RX" >/dev/null); then
        emit "$ci_target" "incomplete-test-selector" \
            "CI selects tests ($ci_where) but shows no label that forces the full suite: honor ci::full-tests [test-tiers.md]" MEDIUM
    fi
}

# --- inventory ---------------------------------------------------------------
TRACKED="$(command git -C "$ROOT" ls-files -z | command tr '\0' '\n' |
    command grep -vE '(^|/)(vendor|node_modules|third_party|[.]?venv|dist|build)/' || true)"
NAMES="$(printf '%s\n' "$TRACKED" | command sed 's#.*/##')"
# The baseline's own scaffold must not make a repo "a shell repo".
OWN="$(printf '%s\n' "$TRACKED" |
    command grep -vE '^(tests/run[.]sh|tests/conftest[.]py|bin/install-tools[.]sh|bin/ruff-version[.]sh)$' || true)"
SLICES=" core "
if matches "$OWN" '[.](sh|bash|bats)$'; then SLICES="${SLICES}shell "; fi
if matches "$OWN" '([.]py|(^|/)pyproject[.]toml)$'; then SLICES="${SLICES}python "; fi
has_code=0
if matches "$OWN" '[.](sh|bash|bats|py|js|jsx|mjs|cjs|ts|tsx|rs|go|rb|java|kt|swift|c|cc|cpp|h|hpp|cs|php|scala|ex|exs|lua|pl)$'; then
    has_code=1
fi

HOOK_FILE="$(first_file lefthook.yml lefthook.yaml .lefthook.yml .lefthook.yaml)"
HOOKS=""
[ -z "$HOOK_FILE" ] || HOOKS="$(hook_scripts "$(clean "$HOOK_FILE")")"
JUST="$(
    clean justfile Justfile .justfile
    clean_list "$(listing just .just)"
)"
MAKE="$(clean Makefile makefile GNUmakefile)"

# --- hooks -------------------------------------------------------------------
# Other runners still earn a missing-hook-config row, but a tool they run is not
# a missing tool.
other_hook="$(first_file .pre-commit-config.yaml .husky/pre-commit .husky/commit-msg .husky/pre-push)"
hook_own="$HOOKS$NL$(clean .pre-commit-config.yaml .husky/pre-commit .husky/commit-msg .husky/pre-push)"
expand "$hook_own"
hook_run="$EXPANDED"
hook_cut="$CUT"
hook_target="${HOOK_FILE:-lefthook.yml}"
# `extends`/`remotes` pull in config this scan cannot see.
hook_cert=HIGH
if matches "$HOOKS" '^(extends|remotes?):'; then hook_cert=MEDIUM; fi
if [ -z "$HOOK_FILE" ]; then
    note=""
    [ -z "$other_hook" ] || note=" (found $other_hook, not the baseline runner)"
    emit "$hook_target" "missing-hook-config" \
        "No lefthook.yml$note: add one with pre-commit, commit-msg and pre-push stages [core.md section 1]" HIGH
else
    for stage in pre-commit commit-msg pre-push; do
        if [ -z "$(section "$HOOKS" "$stage")" ]; then
            emit "$hook_target" "missing-hook-config" \
                "$hook_target has no $stage stage: add it [core.md section 1]" "$hook_cert"
        fi
    done
fi

# --- CI ----------------------------------------------------------------------
workflows="$(listing .github/workflows .yml .yaml)"
gitlab=""
if is_file .gitlab-ci.yml; then gitlab=.gitlab-ci.yml; fi
platforms=" always "
[ -z "$workflows" ] || platforms="${platforms}github "
[ -z "$gitlab" ] || platforms="${platforms}gitlab "
ci_files="$workflows$NL$gitlab"
for f in .circleci/config.yml .travis.yml azure-pipelines.yml bitbucket-pipelines.yml Jenkinsfile; do
    if is_file "$f"; then ci_files="$ci_files$NL$f"; fi
done
ci_files="$(printf '%s\n' "$ci_files" | command sed '/^$/d')"
ci_target=.github/workflows/ci.yml
if [ -n "$ci_files" ] && ! is_file "$ci_target"; then ci_target="${ci_files%%"$NL"*}"; fi
includes=""
[ -z "$gitlab" ] || includes="$(listing .gitlab/ci .yml .yaml)"
actions=""
warn_control .github/actions
for d in "$ROOT"/.github/actions/*; do
    d="${d#"$ROOT/"}"
    case "$d" in *[[:cntrl:]]*) continue ;; esac
    for f in "$d/action.yml" "$d/action.yaml"; do
        if is_file "$f"; then actions="$actions$NL$f"; fi
    done
done
ci_own="$(clean_list "$ci_files$NL$includes$NL$actions")"
expand "$ci_own"
if has "$ci_own$NL$EXPANDED" "$PRE_COMMIT_RX"; then
    ci_own="$ci_own$NL$(clean .pre-commit-config.yaml)"
    expand "$ci_own"
fi
ci_run="$EXPANDED"
ci_cut="$CUT"
ci_text="$ci_own$NL$ci_run"
ci_cert=HIGH
if [ "$ci_cut" -eq 1 ] || matches "$ci_own" '^include:|uses: *[^ .][^ ]*/[.]github/workflows/'; then ci_cert=MEDIUM; fi

# Rows that apply to this repo: its slices, its CI platform. A function, because
# bash 3.2 ends "$(" at the ")" of a case pattern written inside it.
applicable_rows() {
    local slice tool pattern config need where applies stage ref files fix
    while IFS="$TAB" read -r slice tool pattern config need where applies stage ref files fix; do
        case "$slice" in '' | '#'*) continue ;; esac
        [ "$where" != none ] || continue
        case "$SLICES" in *" $slice "*) ;; *) continue ;; esac
        case "$platforms" in *" $applies "*) ;; *) continue ;; esac
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "$tool" "$pattern" "$config" "$need" "$where" "$stage" "$ref" "$files" "$fix"
    done <"$TABLE"
}
checked="$(applicable_rows)"
ci_lint=0
lint_rx="$LINT_RX|$(printf '%s\n' "$checked" | command cut -f2 | command tr '\n' '|' | command sed 's/|$//')"
if runs "$ci_own" "$ci_run" "$lint_rx"; then ci_lint=1; fi
if [ -z "$ci_files" ]; then
    emit "$ci_target" "missing-ci-config" \
        "No CI config: add .github/workflows/ci.yml or .gitlab-ci.yml with lint, test and security stages [core.md section 3]" HIGH
elif [ "$ci_lint" -eq 0 ]; then
    emit "$ci_target" "missing-ci-config" \
        "CI runs no lint: add a lint job that runs every baseline linter [core.md section 3]" "$ci_cert"
fi

# --- tools --- (with neither hooks nor CI lint, the rows above say it once)
tool_cert=HIGH
if [ "$hook_cut" -eq 1 ] || [ "$hook_cert" = MEDIUM ] || [ "$ci_cert" = MEDIUM ]; then tool_cert=MEDIUM; fi
if [ -n "$HOOK_FILE$other_hook" ] || [ "$ci_lint" -eq 1 ]; then
    while IFS="$TAB" read -r tool pattern config need where stage ref _ _; do
        in_hooks=0
        in_ci=0
        if runs "$hook_own" "$hook_run" "$pattern"; then in_hooks=1; fi
        if runs "$ci_own" "$ci_run" "$pattern"; then in_ci=1; fi
        if [ "$in_hooks$in_ci" = 00 ]; then
            emit "$hook_target" "missing-baseline-tool" \
                "$tool is in neither the hooks nor CI: add it to ${stage//,/ and } in $hook_target and to CI lint [$ref]" "$tool_cert"
            continue
        fi
        if [ "$ci_lint$in_ci$where" = "10hooks+ci" ]; then
            emit "$ci_target" "missing-ci-check" \
                "$tool runs in the hooks but CI does not appear to run it: add it to CI lint [$ref]" MEDIUM
        fi
        if [ "$need" = required ] && ! has_config "$config"; then
            want="${config%%|*}"
            emit "$want" "missing-tool-config" \
                "$tool is used but its config is missing: add $want [$ref]" HIGH
        fi
    done <<EOF
$checked
EOF
fi

# --- the shape of the hook entries and CI jobs --- (twin of ci_hook_rules.py)
scan_ci_hooks

# --- tests -------------------------------------------------------------------
prepush="$(section "$HOOKS" pre-push)"
if [ -n "$prepush" ]; then
    expand "$prepush"
    prepush="$prepush$NL$EXPANDED"
fi
entry="$(first_file tests/run.sh tests/run-all.sh tests/run_all.sh test/run.sh test/run-all.sh test/run_all.sh)"
if [ -z "$entry" ] && has_recipe "$JUST" just test; then entry="just test"; fi
if [ -z "$entry" ] && has_recipe "$MAKE" make test; then entry="make test"; fi
if [ -z "$entry" ] && matches "$(raw package.json)" '"test" *:'; then entry="npm test"; fi
push_tests=0
ci_tests=0
if has "$prepush" "$TEST_CALL_RX"; then push_tests=1; fi
if has "$ci_text" "$TEST_CALL_RX"; then ci_tests=1; fi
push_lines="$(selecting "$prepush")"
push_files="$(selector_files "$prepush")"
cisel_lines="$(selecting "$ci_text")"
cisel_files="$(selector_files "$ci_text")"
push_sel=0
ci_sel=0
[ -z "$push_lines$push_files" ] || push_sel=1
[ -z "$cisel_lines$cisel_files" ] || ci_sel=1
if [ "$has_code" -eq 1 ] && [ -z "$entry" ]; then
    emit tests/run.sh "missing-test-entry" \
        "No single test entry point: add tests/run.sh, called by pre-push and CI [core.md section 6]" HIGH
elif [ "$has_code" -eq 1 ]; then
    if [ -n "$prepush" ] && [ "$push_tests" -eq 0 ]; then
        emit "$hook_target" "missing-test-entry" \
            "pre-push does not appear to call the test entry point ($entry) [core.md section 6]" MEDIUM
    fi
    if [ -n "$ci_files" ] && [ "$ci_tests" -eq 0 ]; then
        emit "$ci_target" "missing-test-entry" \
            "CI does not appear to call the test entry point ($entry) [core.md section 6]" MEDIUM
    fi
    if [ "$push_tests$ci_tests$push_sel$ci_sel" = 1100 ]; then
        emit "$hook_target" "untiered-tests" \
            "pre-push and CI both run the full test suite and no test selector was found: narrow pre-push to the diff [test-tiers.md]" MEDIUM
    fi
fi
if [ "$has_code" -eq 1 ] && [ "$push_sel$ci_sel" != 00 ]; then
    scan_selector
fi

# --- docs --- (a missing README.md is check-docs-organization's finding)
agent_doc="$(first_file CLAUDE.md AGENTS.md)"
if [ -z "$agent_doc" ]; then
    emit CLAUDE.md "missing-baseline-docs" \
        "No CLAUDE.md or AGENTS.md: add CLAUDE.md with AGENTS.md as a symlink to it [core.md section 5]" HIGH
elif ! is_file CLAUDE.md || ! is_file AGENTS.md; then
    gap=CLAUDE.md
    [ "$agent_doc" = AGENTS.md ] || gap=AGENTS.md
    emit "$gap" "missing-baseline-docs" \
        "No $gap: add it as a symlink to $agent_doc [core.md section 5]" HIGH
fi
docs="$(for f in README.md CLAUDE.md AGENTS.md CONTRIBUTING.md; do raw "$f"; done)"
if [ -n "$(first_file README.md CLAUDE.md AGENTS.md CONTRIBUTING.md)" ]; then
    gaps=""
    if ! has "$docs" "$DOC_LINT_RX"; then gaps=", lint"; fi
    if [ "$has_code" -eq 1 ] && ! has "$docs" "$DOC_TEST_RX"; then gaps="$gaps, test"; fi
    if [ -n "$HOOK_FILE" ] && ! has "$docs" "$DOC_HOOK_RX"; then gaps="$gaps, hook install"; fi
    if [ -n "$gaps" ]; then
        doc_target="${agent_doc:-README.md}"
        if is_file README.md; then doc_target=README.md; fi
        emit "$doc_target" "missing-baseline-docs" \
            "Docs give no exact command for: ${gaps#, } [core.md section 5]" MEDIUM
    fi
fi
