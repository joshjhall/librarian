#!/usr/bin/env bash
# check-docs-missing-api — Deterministic Pre-Scan
#
# Detects exported/public functions without documentation across languages.
# Uses language-specific patterns to find function definitions missing
# preceding docstring/comment blocks.
#
# Input:  $1 = file containing paths to scan (one per line)
# Output: TSV to stdout: file\tline\tcategory\tevidence\tcertainty
#
# Runtime: Python 3.11+ primary (patterns.py) with this bash script as the
# portable fallback. The shim below exec's patterns.py when a python3>=3.11 is
# present (identical TSV contract); PATTERNS_FORCE_BASH=1 forces this bash body.
# See CLAUDE.md § Key conventions (runtime policy).
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

# --- runtime selection: prefer python3>=3.11, else this bash fallback --------
_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "${PATTERNS_FORCE_BASH:-0}" != "1" ] && [ -f "$_here/patterns.py" ] &&
    command -v python3 >/dev/null 2>&1 &&
    python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    exec python3 -I "$_here/patterns.py" "$@"
fi

FILE_LIST="${1:?Usage: patterns.sh <file-list>}"

if [ ! -f "$FILE_LIST" ]; then
    echo "Error: file list not found: $FILE_LIST" >&2
    exit 1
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

# --- char-aware evidence truncation (#17 bash<->python equivalence) ----------
# Evidence is truncated to a fixed number of CHARACTERS to match the Python
# primary's str[:N]. `printf '%.Ns'` truncates by BYTES (and can split a UTF-8
# character), so multibyte evidence diverged between the two impls. Detect a
# UTF-8 locale once, then slice with bash parameter expansion under it
# (char-wise); fall back to the byte-wise printf if no UTF-8 locale exists.
_PRESCAN_UTF8_LOCALE=""
for _cand in C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do
    # NOT `grep -qixF`: `-q` exits on the FIRST match, `locale -a` then dies of
    # SIGPIPE, and under this file's `set -o pipefail` the pipeline reports 141 —
    # so a locale that EXISTS reads as absent (measured on macOS: rc=0 without
    # pipefail, rc=141 with it). truncate_chars then silently fell back to the
    # byte-wise printf and split a multibyte character mid-sequence, which is the
    # bash<->python divergence #932 surfaced. Same trap the repo recorded in
    # 7a7c0ac. Dropping -q lets grep drain the input; the redirect keeps it quiet.
    if locale -a 2>/dev/null | command grep -ixF "$_cand" >/dev/null 2>&1; then
        _PRESCAN_UTF8_LOCALE="$_cand"
        break
    fi
done
unset _cand
# truncate_chars <maxchars> <string> — first <maxchars> characters on stdout,
# with a visible marker when the slice actually cut something (#786).
#
# THE MARKER IS THE POINT. A silently trimmed evidence field reads as a
# complete one: a reviewer sees `const SECRET = "AKIA…EXAMPLE" && do_someth`
# and reasons about a line that does not end there. That is the same
# false-completeness ship-issue/workflow.js already guards against for its
# pre-scan list and conventions digest (PRESCAN_MAX / DIGEST_MAX_CHARS, both
# disclosed in-prompt) — this helper was the remaining silent clamp.
#
# The ellipsis REPLACES the last character rather than extending past the cap,
# so the column stays bounded at exactly <maxchars> and a caller that budgeted
# for n gets n. It is appended AFTER slicing, never itself sliced, so the
# byte-wise printf fallback below cannot split it mid-sequence.
truncate_chars() {
    local n="$1" s="$2"
    # Strip a trailing CR before slicing (#902). Evidence is captured from the
    # matched source line; python's text-mode read drops the CRLF `\r` while
    # bash's `grep` keeps it, so a CRLF-terminated line emitted TSV rows
    # differing by one byte between the runtimes. bash normalizes toward python
    # because python is the primary impl and its CR-free evidence is the
    # contract tests/validate-python-ports.sh pins. It runs before the slice by
    # convention, so all 15 copies stay identical and one grep can gate them
    # all — NOT because the order is observable here: for a single trailing CR
    # the two orders were measured equivalent at every n and in both slice
    # spellings.
    s=${s%$'\r'}
    if [ -n "$_PRESCAN_UTF8_LOCALE" ]; then
        local LC_CTYPE="$_PRESCAN_UTF8_LOCALE"
        if [ "${#s}" -gt "$n" ]; then
            printf '%s…' "${s:0:$((n - 1))}"
        else
            printf '%s' "$s"
        fi
    elif [ "${#s}" -gt "$n" ]; then
        command printf "%.$((n - 1))s…" "$s"
    else
        command printf '%s' "$s"
    fi
}

# check_prev_lines FILE LINE_NUM PATTERN — returns 0 if PATTERN found in
# the 3 lines before LINE_NUM
check_prev_lines() {
    local file="$1" target_line="$2" pattern="$3"
    local start=$((target_line - 3))
    [ "$start" -lt 1 ] && start=1
    command grep -qE "$pattern" <<<"$(command sed -n "${start},$((target_line - 1))p" "$file" 2>/dev/null)"
}

while IFS= read -r file || [ -n "$file" ]; do
    file="${file%$'\r'}"
    [ -f "$file" ] || continue

    # CASE-INSENSITIVE extension arms (#754), matching patterns.py's `.lower()`
    # before dispatch. A literal `case` here reported zero undocumented APIs for
    # `Api.PY` under bash while python reported them — a clean bill of health
    # that was really an unscanned file. Bracket classes keep the match
    # fork-free and bash-3.2 clean (`${file,,}` is bash 4; macOS ships 3.2).
    #
    # The `*_test.go` check inside the go arm stays literal, matching
    # patterns.py's own `path.endswith("_test.go")` — both impls agree there.
    case "$file" in
        # --- Python ---
        *.[Pp][Yy])
            # Find module-level function/class definitions
            command grep -nE '^(def |class )[A-Za-z_]' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    # Skip private definitions — anchor on the NAME (token after
                    # def/class), NOT a whole-line substring, so a public def
                    # whose trailing comment mentions `def _x` is still flagged
                    # (#348). The grep admits a leading underscore so the private
                    # def reaches this name-anchored skip.
                    case "$content" in
                        "def _"* | "class _"*) continue ;;
                    esac
                    # Check for docstring (triple quotes) in preceding lines
                    if ! check_prev_lines "$file" "$line_num" '"""'; then
                        # Also check if function body starts with docstring
                        next_lines=$(command sed -n "$((line_num + 1)),$((line_num + 2))p" "$file" 2>/dev/null)
                        if ! command grep -qE '^[[:space:]]+"""' <<<"$next_lines"; then
                            evidence=$(truncate_chars 80 "$content")
                            command printf '%s\t%s\t%s\t%s\t%s\n' \
                                "$file" "$line_num" "undocumented-public-api" \
                                "Python: ${evidence}" "HIGH"
                        fi
                    fi
                done || true
            ;;

        # --- JavaScript/TypeScript ---
        *.[Jj][Ss] | *.[Tt][Ss] | *.[Jj][Ss][Xx] | *.[Tt][Ss][Xx] | *.[Mm][Jj][Ss] | *.[Cc][Jj][Ss])
            # Find exported functions, classes, types
            command grep -nE '^export (function|class|const|type|interface|enum) ' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    # Check for JSDoc comment (/**) in preceding lines
                    if ! check_prev_lines "$file" "$line_num" '/\*\*'; then
                        evidence=$(truncate_chars 80 "$content")
                        command printf '%s\t%s\t%s\t%s\t%s\n' \
                            "$file" "$line_num" "undocumented-public-api" \
                            "JS/TS: ${evidence}" "HIGH"
                    fi
                done || true
            ;;

        # --- Go ---
        *.[Gg][Oo])
            # Find exported functions (capitalized, not in test files)
            case "$file" in *_test.go) continue ;; esac
            command grep -nE '^func [A-Z]' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    # Go convention: comment line immediately before with function name
                    func_name=$(command echo "$content" | command grep -oE 'func [A-Z][A-Za-z0-9]*' | command awk '{print $2}')
                    if [ -n "$func_name" ]; then
                        prev_line=$(command sed -n "$((line_num - 1))p" "$file" 2>/dev/null)
                        if ! command grep -q "// ${func_name}" <<<"$prev_line"; then
                            evidence=$(truncate_chars 80 "$content")
                            command printf '%s\t%s\t%s\t%s\t%s\n' \
                                "$file" "$line_num" "undocumented-public-api" \
                                "Go: ${evidence}" "HIGH"
                        fi
                    fi
                done || true
            ;;

        # --- Rust ---
        *.[Rr][Ss])
            # Find pub fn and pub struct
            command grep -nE '^pub (fn|struct|enum|trait|type) ' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    # Check for /// doc comment
                    if ! check_prev_lines "$file" "$line_num" '^[[:space:]]*///'; then
                        evidence=$(truncate_chars 80 "$content")
                        command printf '%s\t%s\t%s\t%s\t%s\n' \
                            "$file" "$line_num" "undocumented-public-api" \
                            "Rust: ${evidence}" "HIGH"
                    fi
                done || true
            ;;

        # --- Swift ---
        *.[Ss][Ww][Ii][Ff][Tt])
            # Swift public API (#839). `public` and `open` are the two public
            # access levels; `internal` is the default and is not public surface.
            # Modifiers may sit between the access level and the declarator, so
            # the modifier group is repeated — Swift fixes no order. Mirrors
            # patterns.py's arm; see it for the full note.
            command grep -nE '^[[:space:]]*(public|open)[[:space:]]+(final[[:space:]]+|static[[:space:]]+|class[[:space:]]+|mutating[[:space:]]+|override[[:space:]]+|indirect[[:space:]]+)*(func|class|struct|enum|protocol|actor|typealias|var|let)[[:space:]]' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    # `///` and `/**` are the doc markers. Matched EXPLICITLY —
                    # a plain `//` comment is not documentation and must not
                    # suppress the finding (#839 AC3).
                    if ! check_prev_lines "$file" "$line_num" '^[[:space:]]*(///|/\*\*)'; then
                        evidence=$(truncate_chars 80 "$content")
                        command printf '%s\t%s\t%s\t%s\t%s\n' \
                            "$file" "$line_num" "undocumented-public-api" \
                            "Swift: ${evidence}" "HIGH"
                    fi
                done || true
            ;;

        # --- Shell ---
        *.[Ss][Hh] | *.[Bb][Aa][Ss][Hh])
            # Find function definitions
            command grep -nE '^[a-zA-Z_][a-zA-Z0-9_]*\(\)|^function [a-zA-Z_]' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    # Skip private functions — anchor on the NAME, not a
                    # whole-line substring (#348): `_helper()` and
                    # `function _helper` are private, but a public function whose
                    # comment mentions `function _x` must still be flagged.
                    case "$content" in
                        _* | "function _"*) continue ;;
                    esac
                    # Check for # comment on preceding line
                    if ! check_prev_lines "$file" "$line_num" '^[[:space:]]*#'; then
                        evidence=$(truncate_chars 80 "$content")
                        command printf '%s\t%s\t%s\t%s\t%s\n' \
                            "$file" "$line_num" "undocumented-public-api" \
                            "Shell: ${evidence}" "HIGH"
                    fi
                done || true
            ;;

        # --- Ruby ---
        *.[Rr][Bb])
            command grep -nE '^[[:space:]]*def [a-z]' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    if ! check_prev_lines "$file" "$line_num" '^[[:space:]]*#'; then
                        evidence=$(truncate_chars 80 "$content")
                        command printf '%s\t%s\t%s\t%s\t%s\n' \
                            "$file" "$line_num" "undocumented-public-api" \
                            "Ruby: ${evidence}" "HIGH"
                    fi
                done || true
            ;;

        # --- Java/Kotlin ---
        *.[Jj][Aa][Vv][Aa] | *.[Kk][Tt])
            command grep -nE '^[[:space:]]*public .*(void|int|String|boolean|List|Map|Optional|fun )' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    if ! check_prev_lines "$file" "$line_num" '/\*\*'; then
                        evidence=$(truncate_chars 80 "$content")
                        command printf '%s\t%s\t%s\t%s\t%s\n' \
                            "$file" "$line_num" "undocumented-public-api" \
                            "Java/Kotlin: ${evidence}" "HIGH"
                    fi
                done || true
            ;;
    esac

done <"$FILE_LIST"
