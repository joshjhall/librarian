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
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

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
    python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    exec python3 -I "$_here/patterns.py" "$@"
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
# The multi-byte characters the reflected line must not carry: the C1 controls
# (U+0080-009F) and every INVISIBLE character of category Cf. Those are the
# zero-width family (U+200B-200F), bidi controls (U+061C, U+202A-202E,
# U+2066-2069), word joiner and invisible operators (U+2060-2064), deprecated
# format controls (U+206A-206F), BOM (U+FEFF), soft hyphen (U+00AD), Mongolian
# vowel separator (U+180E), interlinear annotation (U+FFF9-FFFB), shorthand and
# musical controls (U+1BCA0-1BCA3, U+1D173-1D17A) and the tag block
# (U+E0000-E007F). A bidi override makes the reflected text RENDER reversed, so
# a hostile path can display as something other than what it is; tag characters
# can carry hidden ASCII; U+009B is a one-character CSI some terminals act on.
# Every copy of this set changes together (#1024); tests/validate-prescan-strip.sh
# runs each one, and its python twin if it has one.
#
# Built with printf as LITERAL UTF-8 bytes, not written as \xNN escapes -- those
# are a GNU sed extension that BSD sed reads as literal text, which is the silent
# #679 failure class (the pattern stops matching and nothing reports it).
# An ALTERNATION, not a bracket class: a bracket over multi-byte sequences
# matches byte-wise and can split a character. The tag block is spelled as its two
# lead bytes, then either third byte, then any of the 64 continuation bytes.
#
# This is what keeps the bash fallback in step with _strip_control() in the
# python primary, whose isprintable() rejects categories Cc and Cf for free.
# Without it the two runtimes diverge on exactly the path the fallback exists to
# serve (measured: RTLO survived in bash, was stripped in python). The VISIBLE Cf
# characters, such as the Arabic number signs (U+0600-0605), are kept here and
# dropped by python; tests/validate-prescan-strip.sh lists each one, and fails if
# this list and that one do not cover all of Cf. A byte that is not valid UTF-8,
# such as a lone \233, is kept here and printed as U+FFFD by python: bytes
# 0x80-0x9F are also UTF-8 continuation bytes, so deleting them would corrupt text.
_PRESCAN_BIDI_BYTES="$(command printf '\342\200\213|\342\200\214|\342\200\215|\342\200\216|\342\200\217|')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '\342\200\252|\342\200\253|\342\200\254|\342\200\255|\342\200\256|')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '\342\201\246|\342\201\247|\342\201\250|\342\201\251|\357\273\277')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\330\234|\342\201\240')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\302\200|\302\201|\302\202|\302\203|\302\204|\302\205|\302\206|\302\207')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\302\210|\302\211|\302\212|\302\213|\302\214|\302\215|\302\216|\302\217')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\302\220|\302\221|\302\222|\302\223|\302\224|\302\225|\302\226|\302\227')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\302\230|\302\231|\302\232|\302\233|\302\234|\302\235|\302\236|\302\237')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\302\255|\341\240\216|\342\201\241|\342\201\242|\342\201\243|\342\201\244')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\342\201\252|\342\201\253|\342\201\254|\342\201\255|\342\201\256|\342\201\257')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\357\277\271|\357\277\272|\357\277\273')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\360\233\262\240|\360\233\262\241|\360\233\262\242|\360\233\262\243')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\360\235\205\263|\360\235\205\264|\360\235\205\265|\360\235\205\266')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\360\235\205\267|\360\235\205\270|\360\235\205\271|\360\235\205\272')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\363\240(\200|\201)(\200|\201|\202|\203|\204|\205|\206|\207|\210|\211|\212|\213|\214|\215|\216|\217')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\220|\221|\222|\223|\224|\225|\226|\227|\230|\231|\232|\233|\234|\235|\236|\237')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\240|\241|\242|\243|\244|\245|\246|\247|\250|\251|\252|\253|\254|\255|\256|\257')"
_PRESCAN_BIDI_BYTES="${_PRESCAN_BIDI_BYTES}$(command printf '|\260|\261|\262|\263|\264|\265|\266|\267|\270|\271|\272|\273|\274|\275|\276|\277)')"

# The variation selectors are invisible too, but category Mn, and have their own
# rule (#1828). U+E0100-E01EF go, and so does any run of two or more selectors of
# either range: a run can encode bytes the reader never sees. ONE U+FE00-FE0F that
# directly follows a visible character STAYS, because it can change how an emoji or
# CJK character is drawn (text or emoji form, glyph variant), so deleting it would
# alter legitimate text. At the start, or after a blank, it changes nothing, and goes.
# The fillers print but draw nothing (_PRESCAN_FILLER: U+034F, the Hangul and Khitan
# fillers, U+17B4-17B5, the Mongolian selectors, U+2800, U+1D159). By the operator's
# decision (#1837) they count in a run, in any mix with the selectors, and ONE alone
# STAYS: real Mongolian, Korean and braille text has it. So fillers split by a space
# or a visible character still pass.
# U+E0100-E01EF are not in the list above: its loop would delete them first, and
# leave the U+FE0F of a U+FE0F U+E0100 run looking like a single one.
_PRESCAN_VS="$(command printf '\357\270(\200|\201|\202|\203|\204|\205|\206|\207|\210|\211|\212|\213|\214|\215|\216|\217)')"
_PRESCAN_VS_EXT="$(command printf '\363\240((\204|\205|\206|\207)(\200|\201|\202|\203|\204|\205|\206|\207|\210|\211|\212|\213|\214|\215|\216|\217')"
_PRESCAN_VS_EXT="${_PRESCAN_VS_EXT}$(command printf '|\220|\221|\222|\223|\224|\225|\226|\227|\230|\231|\232|\233|\234|\235|\236|\237')"
_PRESCAN_VS_EXT="${_PRESCAN_VS_EXT}$(command printf '|\240|\241|\242|\243|\244|\245|\246|\247|\250|\251|\252|\253|\254|\255|\256|\257)')"
_PRESCAN_VS_EXT="${_PRESCAN_VS_EXT}$(command printf '|(\204|\205|\206)(\260|\261|\262|\263|\264|\265|\266|\267|\270|\271|\272|\273|\274|\275|\276|\277))')"
_PRESCAN_BLANK="$(command printf '^|[[:blank:]]|\302\240|\341\232\200|\342\201\237|\343\200\200')"
_PRESCAN_BLANK="${_PRESCAN_BLANK}$(command printf '|\342\200(\200|\201|\202|\203|\204|\205|\206|\207|\210|\211|\212|\250|\251|\257)')"
_PRESCAN_FILLER="$(command printf '\315\217|\341\205(\237|\240)|\341\236(\264|\265)|\341\240(\213|\214|\215|\217)|\342\240\200|\343\205\244|\357\276\240|\360\226\277\244|\360\235\205\231')"

assert_file_list_shape() {
    local list="$1"
    local tool="${BASH_SOURCE[0]##*/}"
    local line total=0 resolved=0

    while IFS= read -r line || [ -n "$line" ]; do
        # A CR before the LF is part of the line ending, so a CRLF list works (#1809).
        line="${line%$'\r'}"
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
                #     tr cannot express (listed at _PRESCAN_BIDI_BYTES). It
                #     loops until nothing changes: deleting one sequence can
                #     join the bytes either side into another (\302 + U+200B +
                #     \233 leaves U+009B). LC_ALL=C keeps invalid UTF-8 from
                #     failing BSD tr or sed. Only the first 1000 characters are
                #     kept: a pass can remove as little as one sequence, so an
                #     unbounded line could stall the loop for minutes. In a C
                #     locale bash counts bytes here, so the cut can split a
                #     character. A bidi override makes the reflected path
                #     RENDER in reverse, so `evil.js` can be displayed as
                #     something else entirely. `tr -d '[:cntrl:]'`
                #     does NOT cover these (locale-dependent, and C0-only in the
                #     C locale, measured), which is why they are enumerated as
                #     literal UTF-8 byte sequences -- a spelling that behaves
                #     identically under BSD and GNU sed.
                #     This mirrors _strip_control() in the python primary, whose
                #     `isprintable()` rejects all of Cc and Cf. Without pass
                #     (2) the two runtimes DIVERGE on exactly the fallback path
                #     the bash body exists to serve (verified: RTLO survived in
                #     bash and was stripped in python).
                #     The variation selectors come after that loop, so a run
                #     split by a stripped character is a run.
                _safe_line="$(command printf '%s' "${line:0:1000}" |
                    LC_ALL=C command tr -d '\000-\010\013-\037\177' |
                    LC_ALL=C command sed -E -e ':a' -e "s/(${_PRESCAN_BIDI_BYTES})//g" -e 'ta' \
                        -e "s/(${_PRESCAN_VS}|${_PRESCAN_VS_EXT}|${_PRESCAN_FILLER}){2,}//g" -e "s/${_PRESCAN_VS_EXT}//g" \
                        -e "s/(${_PRESCAN_BLANK})${_PRESCAN_VS}/\\1/g" -e 'ta')"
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
for _part in ci-hook-rules.sh selector-rules.sh; do
    if [ ! -f "$_here/$_part" ]; then
        echo "Error: patterns.sh: $_part is missing beside it; refusing a partial scan that would read as clean" >&2
        exit 1
    fi
done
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
# shellcheck source=plugins/review-audit/skills/check-repo-baseline/selector-rules.sh
. "$_here/selector-rules.sh"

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
    paths "$1" 'sh|bash' | command sed 's/^/file /'
}

paths() { # text suffixes -> each path in it that ends in one
    # One run of path characters a line, so that a long run is read once. `grep -o`
    # tries it again from each character. No file has a path over 4096 bytes, and the
    # callers take time with the square of its length.
    printf '%s\n' "$1" | command tr -c 'A-Za-z0-9_./\n-' '\n' |
        command sed -nE "s/^(.+[.]($2))([^A-Za-z0-9_].*)?\$/\\1/p" |
        command awk 'length($0) <= 4096'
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

# Bytes of a printed line that `spoken` rewrites. The rewriting takes time with the
# square of the line or worse, and the scanned repo writes the line. A longer line
# stays whole, so a tool it only names may count as run, but no tool it runs is
# reported as missing.
MAX_MESSAGE=2000
MARK="$(printf '\001')"
LONG_TOLD=0

warn_long() { # text; once per scan, so not from a subshell
    [ "$LONG_TOLD" -eq 0 ] || return 0
    if printf '%s\n' "$1" | command awk -v rx="$MESSAGE" -v max="$MAX_MESSAGE" '
        length($0) > max && $0 ~ rx { found = 1 }
        END { exit (found ? 0 : 1) }'; then
        LONG_TOLD=1
        echo "Warning: patterns.sh: an echo or printf line is over $MAX_MESSAGE bytes; its text is read as commands" >&2
    fi
}

spoken() { # stdin minus the text it only prints; what that text feeds is kept
    # The shell runs a `$(...)` inside a message unless single quotes or a
    # backslash protect it. Innermost first, each plain pair of parentheses is
    # blanked, so that the `)` that ends a substitution is the next one, and each
    # substitution moves to the end as its own command. What is still open
    # continues on the next line, so the rest of this one runs. Backticks stay
    # text: in a message they are nearly always markdown (run `just lint`).
    # A quote left at the front never closed on its line, so it is all message.
    # sed cannot count that far portably, so awk marks the lines it must leave alone.
    command awk -v rx="$MESSAGE" -v max="$MAX_MESSAGE" -v mark="$MARK" '
        length($0) > max && $0 ~ rx { $0 = mark $0 }
        { print }' | command sed -E -e "s/^$MARK//" -e 't' -e "/$MESSAGE/!b" \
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
        warn_long "$new"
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
