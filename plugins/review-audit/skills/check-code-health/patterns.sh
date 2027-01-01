#!/usr/bin/env bash
# check-code-health — Deterministic Pre-Scan
#
# Detects code health patterns that can be caught by regex: tech debt markers,
# debug statements, empty error handlers, and unused imports. Results are
# passed to the LLM for context-dependent confirmation/dismissal.
#
# Input:  $1 = file containing paths to scan (one per line)
# Output: TSV to stdout: file\tline\tcategory\tevidence\tcertainty
#
# Exit codes:
#   0 = success (zero or more findings)
#   1 = usage error (missing argument), or a librarian.toml that cannot be read.
#       Nothing is scanned then
#
# Note: Uses full paths for commands per project shell-scripting conventions.
#
# Runtime: Python 3.11+ primary (patterns.py) with this bash script as the
# portable fallback. The shim below exec's patterns.py when a python3>=3.11 is
# present (identical TSV contract); PATTERNS_FORCE_BASH=1 forces this bash body.
# The `>>> shared:` regions below stay in the bash fallback and are kept
# byte-identical with ship-issue/pre-review-gates.sh by
# tests/validate-shared-scanner-sync.sh — the port does not disturb them.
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

# --- declared `stdout_is_output` support (#686) -------------------------------
#
# A repo declares the files whose `print()`/`console.log` IS the program's output
# rather than a debug leftover (#680), in librarian.toml (#1388) or in
# `.claude/pre-review.yml`, which is deprecated. Without this, a CLI-heavy repo saw every legitimate CLI `print()`
# reported as a HIGH `debug-statement` by /review-audit:codebase-audit, and the
# declaration it had correctly written was simply never read here.
#
# WHY THIS IS DUPLICATED, not sourced. `ship-issue/pre-review-gates.sh` is the
# reference implementation, but it lives in the `workflow` plugin:
# CLAUDE_PLUGIN_ROOT is plugin-scoped, the two plugins declare no dependency on
# each other, and a user may install `review-audit` without `workflow`. So the
# logic must physically exist in both — the same rationale the
# `shared:debug-print-scan` / `shared:debugger-scan` / `shared:is-test-file`
# regions already carry.
#
# WHAT IS AND IS NOT PINNED AS SHARED. Only the PARSER below is a `shared:`
# region. It is a zero-dependency leaf, so the two copies can be — and are held —
# byte-identical. The loader and predicate after it are DELIBERATELY NOT shared:
# pre-review-policy.sh reads four keys (`test_skip_patterns`, `test_patterns`,
# `test_discovery`, `stdout_is_output`) and seeds three temp repos, while this
# scanner implements only the last and needs exactly one. A shared region demands
# byte-identity, so pinning a deliberately-trimmed subset would force this plugin
# to carry three config keys it does not act on. That divergence is the design,
# not drift — which is why the sync gate is pointed at the parser alone.

# >>> shared:yaml-list-parser (kept in sync with ship-issue/pre-review-policy.sh by tests/validate-shared-scanner-sync.sh)
read_yaml_list() {
    local key="$1" file="$2"
    local line item in_section=false

    [ -f "$file" ] || return 0

    # `|| [ -n "$line" ]` so a final line with no trailing newline is not lost.
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "${key}:"*)
                in_section=true
                continue
                ;;
            # Any other line starting in column 0 with a letter/underscore is
            # the NEXT top-level key, which ends this section. Matches the old
            # sed range terminator `/^[a-zA-Z_]/` exactly.
            [a-zA-Z_]*)
                in_section=false
                continue
                ;;
        esac

        $in_section || continue

        item="$line"
        # Strip the `- ` list marker: leading whitespace, the `-`, and the
        # whitespace after it. Mirrors 's/^[[:space:]]*-[[:space:]]*//' — note
        # that expression requires the `-`, so a line WITHOUT one keeps its
        # leading whitespace verbatim. Only strip when the marker is actually
        # present, or a malformed no-dash line would silently change shape.
        local unindented="${item#"${item%%[![:space:]]*}"}"
        case "$unindented" in
            -*)
                item="${unindented#-}"
                item="${item#"${item%%[![:space:]]*}"}"
                ;;
        esac

        # Strip ONE layer of surrounding quotes, leading side independent of
        # trailing — matching the old two-expression pipeline
        # (`s/^["']//` then `s/["']\s*$//`).
        case "$item" in
            \"*) item="${item#\"}" ;;
            \'*) item="${item#\'}" ;;
        esac

        # Trailing side: strip whitespace UNCONDITIONALLY, then a closing quote.
        # So `- a.py  ` and `- "a.py"  ` both land on `a.py`.
        #
        # Whitespace INSIDE the quotes is preserved (`- "a.py  "` keeps its two
        # spaces), mirroring the leading side, which likewise strips only up to
        # the opening quote. An explicit quote is the one way to declare that
        # the space is meant, so it stays the escape hatch rather than being
        # stripped along with the accidental kind.
        #
        # This deliberately DIVERGES from the old GNU pipeline (#684). That
        # expression was `["']\s*$` — the whitespace run only came off when a
        # QUOTE sat in front of it, so an unquoted `- a.py  ` kept its trailing
        # spaces. #679 mirrored the quirk byte-for-byte because its contract was
        # identical GNU output and a silent behaviour change riding along on a
        # portability fix is hard to attribute later. This is that quirk's own
        # issue, so the change is made here on purpose and in isolation.
        #
        # It is load-bearing for exactly ONE consumer, which is why it is worth
        # changing rather than pinning. A key whose values become gitignore
        # patterns is unaffected — git strips trailing whitespace from those
        # itself, so the quirk is invisible there. But a key whose values are
        # resolved as literal paths (`[ -f "$resolved" ]`) is not: a trailing
        # space names a file that does not exist, so the entry silently resolved
        # to nothing and the finding it should have suppressed was reported
        # anyway — a false finding with no visible cause. In this file that
        # consumer is `test_discovery` (see declared_test_paths).
        item="${item%"${item##*[![:space:]]}"}"
        case "$item" in
            *\") item="${item%\"}" ;;
            *\') item="${item%\'}" ;;
        esac

        # Drop blank lines, mirroring the old `sed '/^$/d'`.
        [ -n "$item" ] || continue

        command printf '%s\n' "$item"
    done <"$file"
}
# <<< shared:yaml-list-parser

# --- loader + predicate (NOT shared — see the divergence note above) ----------

# Lazily-populated state. Pre-initialized because this script runs `set -u`.
_STDOUT_POLICY_LOADED=false
_PROJECT_ROOT=""
_STDOUT_PATTERNS=""
_STDOUT_PATTERN_REPO=""

# _toml_die FILE WHY — report an unusable librarian.toml and stop.
_toml_die() {
    command printf 'Error: patterns.sh: %s: %s\n  Nothing was scanned.\n' \
        "${1//[[:cntrl:]]/?}" "$2" >&2
    exit 1
}

# _toml_read FILE — sets REST to the next line of stdin without its indent. Returns 1 at
# the end. A CRLF line end is TOML, and any other control character but a tab is not.
_toml_read() {
    local LC_ALL=C # so that [[:cntrl:]] is ASCII only
    if IFS= read -r REST; then
        REST="${REST%$'\r'}"
    elif [ -z "$REST" ]; then
        return 1
    fi
    case "${REST//$'\t'/}" in *[[:cntrl:]]*) _toml_die "$1" "contains a control character" ;; esac
    REST="${REST#"${REST%%[! $'\t']*}"}"
}

# _toml_skip FILE — moves REST to the next text inside an array, over spaces, comments
# and line ends. The lines come from read_toml_patterns' stdin.
_toml_skip() {
    REST="${REST#"${REST%%[! $'\t']*}"}"
    while [[ "$REST" =~ $TOML_BLANK ]]; do
        _toml_read "$1" || _toml_die "$1" "an array is not closed"
    done
}

# read_toml_patterns FILE — sets _STDOUT_PATTERNS to `stdout_is_output` of the
# [pre_review] table and TOML_SET to whether the file sets it.
#
# The full loader is in the workflow plugin, which may not be installed, so this is a
# small reader for one key (_read_toml_patterns in patterns.py is its twin). It parses
# the same TOML subset as librarian-config.sh, and CRLF line ends, ignores every other key, and refuses
# what it cannot parse: a line it skipped could have been this key. It does not check
# another key's value (`a = 1x`), the encoding or a NUL byte, so it can accept a file that tomllib,
# in patterns.py, refuses. This key's value is the same in both.
TOML_BLANK=$'^[ \t]*(#.*)?$'
read_toml_patterns() {
    local file="$1" table="" name array item items seen=$'\n'
    local header=$'^\\[[ \t]*([A-Za-z0-9_-]+)[ \t]*\\](.*)$'
    local pair=$'^([A-Za-z0-9_-]+)[ \t]*=[ \t]*(.*)$'
    local string=$'^("([^"\\]*)"|\'([^\']*)\')(.*)$'
    local scalar='^(true|false|[0-9+-][0-9A-Za-z_+.:-]*)(.*)$'
    local why="malformed, or TOML that this fallback does not read; install python3 >= 3.11"
    TOML_SET=false
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then return 0; fi
    [ -f "$file" ] && [ -r "$file" ] || _toml_die "$file" "cannot read it"
    while _toml_read "$file"; do
        [[ "$REST" =~ $TOML_BLANK ]] && continue
        if [[ "$REST" =~ $header ]]; then
            table="${BASH_REMATCH[1]}"
            REST="${BASH_REMATCH[2]}"
            name="[$table]"
        elif [[ "$REST" =~ $pair ]]; then
            name="${table:+$table.}${BASH_REMATCH[1]}"
            REST="${BASH_REMATCH[2]}"
            array=false
            items=""
            if [ "${REST:0:1}" = "[" ]; then
                array=true
                REST="${REST:1}"
                _toml_skip "$file"
                while [ "${REST:0:1}" != "]" ]; do
                    [[ "$REST" =~ $string ]] || _toml_die "$file" "$why"
                    item="${BASH_REMATCH[2]}${BASH_REMATCH[3]}"
                    REST="${BASH_REMATCH[4]}"
                    case "$name:$item" in
                        pre_review.stdout_is_output: | pre_review.stdout_is_output:*[[:cntrl:]]*) array=false ;;
                    esac
                    items="$items$item"$'\n'
                    _toml_skip "$file"
                    case "$REST" in
                        ,*) REST="${REST#,}" && _toml_skip "$file" ;;
                        ']'*) ;;
                        *) _toml_die "$file" "$why" ;;
                    esac
                done
                REST="${REST:1}"
            elif [[ "$REST" =~ $string ]]; then
                REST="${BASH_REMATCH[4]}"
            elif [[ "$REST" =~ $scalar ]]; then
                REST="${BASH_REMATCH[2]}"
            else
                _toml_die "$file" "$why"
            fi
            if [ "$name" = pre_review.stdout_is_output ]; then
                [ "$array" = true ] || _toml_die "$file" \
                    "pre_review.stdout_is_output must be an array of plain, non-empty strings"
                TOML_SET=true
                _STDOUT_PATTERNS="${items%$'\n'}"
            fi
        else
            _toml_die "$file" "$why"
        fi
        [[ "$REST" =~ $TOML_BLANK ]] || _toml_die "$file" "$why"
        [ "$name" != pre_review ] || _toml_die "$file" "pre_review must be a table"
        case "$seen" in *$'\n'"$name"$'\n'*) _toml_die "$file" "$name is set twice" ;; esac
        seen="$seen$name"$'\n'
    done <"$file"
}

# load_stdout_policy — read the project's `stdout_is_output` into a throwaway git
# repo, once per run. librarian.toml wins over .claude/pre-review.yml.
#
# Matching is delegated to `git check-ignore` (see the predicate below) rather
# than to a hand-rolled glob matcher, so a declared pattern means exactly what it
# would mean in a .gitignore. Same engine, same semantics as the reference
# implementation — which is what lets the two agree without either one
# reimplementing the other's matcher.
load_stdout_policy() {
    $_STDOUT_POLICY_LOADED && return 0
    _STDOUT_POLICY_LOADED=true

    local checkout
    checkout="$(command git rev-parse --show-toplevel 2>/dev/null)" || checkout=""
    _PROJECT_ROOT="${checkout:-$(command pwd)}"
    local project_config="${_PROJECT_ROOT}/.claude/pre-review.yml"
    [ ! -f "$project_config" ] ||
        command printf '%s is deprecated; move its settings to the [pre_review] table of librarian.toml\n' \
            "patterns.sh: .claude/pre-review.yml" >&2
    # The loader refuses this name too: its settings would silently do nothing.
    local toml="${_PROJECT_ROOT}/librarian.toml" hidden="${_PROJECT_ROOT}/.librarian.toml"
    TOML_SET=false
    if [ -n "$checkout" ]; then
        if [ -e "$hidden" ] || [ -L "$hidden" ]; then
            _toml_die "$hidden" "is not read; rename it to librarian.toml"
        fi
        read_toml_patterns "$toml"
    elif [ -e "$toml" ] || [ -L "$toml" ] || [ -e "$hidden" ] || [ -L "$hidden" ]; then
        # As the loader: outside a repo there is no repo-level file.
        echo "patterns.sh: git finds no checkout here, so librarian.toml is not read" >&2
    fi
    [ "$TOML_SET" = true ] ||
        _STDOUT_PATTERNS="$(read_yaml_list stdout_is_output "$project_config")"

    # No declaration -> no repo -> the predicate is false for every file, and
    # this scanner behaves exactly as it did before #686. The empty-config path
    # is the common one and must stay a no-op.
    if [ -n "$_STDOUT_PATTERNS" ]; then
        _STDOUT_PATTERN_REPO=$(command mktemp -d)
        command git init -q "$_STDOUT_PATTERN_REPO" 2>/dev/null
        command printf '%s\n' "$_STDOUT_PATTERNS" \
            >"${_STDOUT_PATTERN_REPO}/.git/info/exclude"
    fi
}

# ONE CLEANUP BRANCH PER `mktemp -d` ABOVE. #680 added a third temp repo to the
# reference implementation without a matching branch and leaked it; the failure
# is silent (a stray /tmp dir, no error, no wrong output), so the trap ships
# together with the mktemp rather than being remembered afterwards.
cleanup_stdout_policy() {
    if [ -n "$_STDOUT_PATTERN_REPO" ]; then
        command rm -rf "$_STDOUT_PATTERN_REPO"
    fi
}
trap cleanup_stdout_policy EXIT

# matches_declared_stdout_pattern FILE — 0 when the project declared this file
# under `stdout_is_output`. Always false when nothing was declared, so a repo
# with no config keeps the pre-#686 behaviour exactly.
#
# NO wall-clock bound on the git calls here, unlike the python primary, which
# passes `timeout=` to each subprocess. Deliberate: bounding a command portably
# needs the `bounded_run` helper (a GNU `timeout` is not on base macOS), that
# helper lives in the WORKFLOW plugin, and this plugin cannot source it — the
# same boundary that forces the duplication above. Adding a third copy of it to
# guard a path that only runs when python is absent is not a trade worth making.
# The exposure is small and equal to the pre-#686 status quo: git here is local
# and metadata-only, and a hang would stall a scan rather than corrupt one.
#
# Scoped to the PRINT family by its only caller — a declared file's breakpoints
# still fire (#680 AC3). Deliberately a separate key from any test-related one:
# "legitimately writes to stdout" and "needs no test of its own" are different
# claims, and conflating them would silence unrelated findings as a side effect.
matches_declared_stdout_pattern() {
    load_stdout_policy
    [ -n "$_STDOUT_PATTERN_REPO" ] || return 1

    local relpath="$1"
    if [ -n "$_PROJECT_ROOT" ] && [ "$_PROJECT_ROOT" != "." ]; then
        relpath="${relpath#"${_PROJECT_ROOT}/"}"
    fi
    case "$relpath" in
        /*) relpath="${relpath#/}" ;;
    esac
    command git -C "$_STDOUT_PATTERN_REPO" check-ignore -q --no-index "$relpath" 2>/dev/null
}

# >>> shared:is-test-file (kept in sync with ship-issue/pre-review-gates.sh by tests/validate-shared-scanner-sync.sh)
# is_test_file PATH — return 0 (true) if PATH is a test file by path/name
# convention. PATH-ONLY: content-colocated tests (Rust #[cfg(test)] blocks in
# real source files) are NOT this function's job. Segment-anchored so that
# contest.py / latest.js / attestation.go (which a bare *test* glob wrongly
# matches) are NOT skipped, while tests/helper.py (which a suffix-only set
# wrongly scans) IS. Handles both repo-relative and absolute path forms.
#
# The two arm groups anchor DIFFERENTLY, and the split is load-bearing (#568):
# in a bash `case` glob, `*` crosses `/`, so a path arm like `*/test_*.*` also
# matches a DIRECTORY named `test_helpers/` — silencing every scanner for real
# source at `src/test_helpers/production.py`. Directory arms are meant to cross
# slashes; the name arms are matched against the BASENAME so they cannot.
is_test_file() {
    case "$1" in
        tests/* | */tests/* | test/* | */test/* | \
            __tests__/* | */__tests__/* | spec/* | */spec/* | \
            __pycache__/* | */__pycache__/*) return 0 ;;
    esac
    case "${1##*/}" in
        test_*.*) return 0 ;;
        *_test.* | *_spec.* | *.test.* | *.spec.*) return 0 ;;
    esac
    return 1
}
# <<< shared:is-test-file

# =============================================================================
# Category: debug-statement — split into two families (#680).
#
# The per-language `case`s below are a DELIBERATE cross-plugin duplicate of
# ship-issue/pre-review-gates.sh (review-audit and workflow install
# independently, so neither can source the other). Both regions are kept
# byte-identical by tests/validate-shared-scanner-sync.sh — edit both copies
# together.
#
#   shared:debug-print-scan  — writes to stdout (print, console.*, fmt.Print*,
#                              System.out/err.print*). In a CLI these ARE the
#                              program's output, which is why a project may
#                              declare them exempt via `stdout_is_output`.
#   shared:debugger-scan     — breakpoints (breakpoint(), pdb, the `debugger`
#                              keyword, binding.pry, byebug). NEVER exempt:
#                              none is ever a program's output.
#
# BOTH copies now honor the declaration (#686): the loader above reads
# `stdout_is_output` and the dispatcher gates ONLY the print family, so a
# declared CLI file keeps its breakpoint findings. The split is what makes that
# possible — it is the seam the exemption applies to, which is why it exists
# structurally rather than as a comment.
#
# NO is_scanner_pattern_line guard in either region, unlike pre-review-gates'
# ai-slop arms (#604): every pattern is `^\s*`-anchored, and a scanner's own
# pattern literal always sits INSIDE a grep invocation indented in a function,
# so it can never match line-start. The guard suppressed nothing real (measured:
# 0 rows) while silently dropping genuine debug statements whose ARGUMENT looked
# like a regex, e.g. `print(re.search(r"\d+", data))`. Keep new patterns
# anchored.
# =============================================================================

# scan_debug_prints FILE — the stdout-writing arms.
scan_debug_prints() {
    local file="$1"
    local line_num content evidence

    # >>> shared:debug-print-scan (kept in sync with ship-issue/pre-review-gates.sh by tests/validate-shared-scanner-sync.sh)
    #
    # CASE-INSENSITIVE extension arms (#754). patterns.py lowercases the
    # extension once per file before dispatch, so a literal `case` here scanned
    # `Debug.PY` under python and skipped it entirely under bash — a silent
    # parity divergence with no error and exit 0. Bracket classes keep the match
    # fork-free and bash-3.2 clean (`${file,,}` is bash 4; macOS ships 3.2).
    case "$file" in
        *.[Pp][Yy])
            # Python: print() used as debug (not in logging context)
            command grep -nE -- '^[[:space:]]*print\(' "$file" 2>/dev/null |
                command grep -vE '(logging|logger|log\.)' |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "debug-statement" \
                        "Debug print statement: ${evidence}" "HIGH"
                done || true
            ;;
        *.[Jj][Ss] | *.[Tt][Ss] | *.[Jj][Ss][Xx] | *.[Tt][Ss][Xx] | *.[Mm][Jj][Ss] | *.[Cc][Jj][Ss])
            # JavaScript/TypeScript: console.log, console.debug, console.warn
            command grep -nE -- '^[[:space:]]*console\.(log|debug|warn|info|trace)\(' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "debug-statement" \
                        "Console debug statement: ${evidence}" "HIGH"
                done || true
            ;;
        *.[Gg][Oo])
            # Go: fmt.Println used as debug (not in main or test)
            command grep -nE -- '^[[:space:]]*fmt\.Print(ln|f)?\(' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "debug-statement" \
                        "Debug print statement: ${evidence}" "HIGH"
                done || true
            ;;
        *.[Jj][Aa][Vv][Aa] | *.[Kk][Tt])
            # Java/Kotlin: System.out.println, System.err.println
            command grep -nE -- '^[[:space:]]*System\.(out|err)\.print(ln)?\(' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "debug-statement" \
                        "Debug print statement: ${evidence}" "HIGH"
                done || true
            ;;
        *.[Rr][Ss])
            # Rust: the print!/println!/eprint!/eprintln! macro family (#838).
            # The `!` is part of the macro name and anchors the match.
            command grep -nE -- '^[[:space:]]*e?print(ln)?![[:space:]]*\(' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "debug-statement" \
                        "Debug print statement: ${evidence}" "HIGH"
                done || true
            ;;
        *.[Ss][Ww][Ii][Ff][Tt])
            # Swift: print() and debugPrint() (#839). Both write to stdout, so
            # both are exemptible via `stdout_is_output` — a Swift CLI's print()
            # IS its output. Longest-first alternation, same rule as the python
            # arm this mirrors.
            command grep -nE -- '^[[:space:]]*(debugPrint|print)[[:space:]]*\(' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "debug-statement" \
                        "Debug print statement: ${evidence}" "HIGH"
                done || true
            ;;
    esac
    # <<< shared:debug-print-scan
}

# scan_debugger_statements FILE — the breakpoint arms. Never exempted.
scan_debugger_statements() {
    local file="$1"
    local line_num content evidence

    # >>> shared:debugger-scan (kept in sync with ship-issue/pre-review-gates.sh by tests/validate-shared-scanner-sync.sh)
    #
    # CASE-INSENSITIVE extension arms, same rule and same reason as
    # shared:debug-print-scan above (#754).
    case "$file" in
        *.[Pp][Yy])
            # Python: breakpoint(), pdb
            command grep -nE -- '^[[:space:]]*(breakpoint\(\)|import pdb|pdb\.set_trace)' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "debug-statement" \
                        "Debugger statement: ${evidence}" "HIGH"
                done || true
            ;;
        *.[Jj][Ss] | *.[Tt][Ss] | *.[Jj][Ss][Xx] | *.[Tt][Ss][Xx] | *.[Mm][Jj][Ss] | *.[Cc][Jj][Ss])
            # debugger keyword
            command grep -nE -- '^[[:space:]]*debugger[[:space:]]*;?[[:space:]]*$' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "debug-statement" \
                        "Debugger keyword: ${evidence}" "HIGH"
                done || true
            ;;
        *.[Rr][Bb])
            # Ruby: binding.pry, puts used as debug
            command grep -nE -- '^[[:space:]]*(binding\.pry|binding\.irb|byebug)\b' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "debug-statement" \
                        "Ruby debugger: ${evidence}" "HIGH"
                done || true
            ;;
        *.[Rr][Ss])
            # Rust: the dbg! macro is a debugging aid, never program output, so
            # it belongs in this never-exempted family (#680 AC3, #838).
            command grep -nE -- '^[[:space:]]*dbg![[:space:]]*\(' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "debug-statement" \
                        "Rust debug macro: ${evidence}" "HIGH"
                done || true
            ;;
    esac
    # <<< shared:debugger-scan
}

# Before the first row, and not in a subshell: an unusable policy must stop the scan.
[ ! -s "$FILE_LIST" ] || load_stdout_policy

while IFS= read -r file || [ -n "$file" ]; do
    file="${file%$'\r'}"
    [ -f "$file" ] || continue

    # Skip non-source files (lock files before generic extensions)
    case "$file" in
        *.lock | *lock.json | *go.sum) continue ;;
        *.md | *.txt | *.json | *.yaml | *.yml | *.toml | *.ini | *.cfg | *.conf) continue ;;
    esac

    # Determine if this is a test file (skip debug-statement checks for tests)
    is_test=0
    is_test_file "$file" && is_test=1

    # --- Category: tech-debt-marker ---
    # TODO, FIXME, HACK, XXX, WORKAROUND comments
    command grep -niE -- '\b(TODO|FIXME|HACK|XXX|WORKAROUND)\b' "$file" 2>/dev/null |
        while IFS= read -r raw; do
            line_num=${raw%%:*}
            content=${raw#*:}
            evidence=$(truncate_chars 80 "$content")
            command printf '%s\t%s\t%s\t%s\t%s\n' \
                "$file" "$line_num" "tech-debt-marker" \
                "Tech debt marker: ${evidence}" "HIGH"
        done || true

    # --- Category: debug-statement ---
    # Only flag in non-test files. The PRINT family is skipped when the project
    # declared this file under `stdout_is_output` (#686); the DEBUGGER family
    # runs unconditionally (#680 AC3).
    #
    # Two separate statements on purpose. Written as one `if/else` there would be
    # a control path on which the declaration suppresses a breakpoint too; as
    # written, no such path exists — the exemption structurally cannot reach the
    # debugger arm, which is the property AC3 asks for.
    if [ "$is_test" -eq 0 ]; then
        matches_declared_stdout_pattern "$file" || scan_debug_prints "$file"
        scan_debugger_statements "$file"
    fi

    # --- Category: empty-handler ---
    #
    # CASE-INSENSITIVE extension arms, same rule and same reason as the two
    # shared debug regions above (#754). This block is NOT inside a shared
    # region, which is exactly how it was missed on the first pass — the sync
    # gate had nothing to say about it and the two regions it sits between were
    # already converted. tests/lint-scanner-case-dispatch.sh is the backstop.
    case "$file" in
        *.[Pp][Yy])
            # Python: except with only pass
            command grep -nE -- '^[[:space:]]*except' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    next_line=$(command sed -n -- "$((line_num + 1)),\$p" "$file" |
                        command grep -m1 -E '[^[:space:]]' | command head -1)
                    if command grep -qE '^[[:space:]]*pass[[:space:]]*$' <<<"$next_line" 2>/dev/null; then
                        evidence=$(truncate_chars 80 "$content")
                        command printf '%s\t%s\t%s\t%s\t%s\n' \
                            "$file" "$line_num" "empty-handler" \
                            "Empty except block (pass): ${evidence}" "HIGH"
                    fi
                done || true
            ;;
        *.[Jj][Ss] | *.[Tt][Ss] | *.[Jj][Ss][Xx] | *.[Tt][Ss][Xx] | *.[Mm][Jj][Ss] | *.[Cc][Jj][Ss])
            # JS/TS: catch with empty body
            command grep -nE -- 'catch[[:space:]]*\([^)]*\)[[:space:]]*\{[[:space:]]*\}' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "empty-handler" \
                        "Empty catch block: ${evidence}" "HIGH"
                done || true
            ;;
        *.[Jj][Aa][Vv][Aa] | *.[Kk][Tt])
            # Java/Kotlin: catch with empty body
            command grep -nE -- 'catch[[:space:]]*\([^)]*\)[[:space:]]*\{[[:space:]]*\}' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "empty-handler" \
                        "Empty catch block: ${evidence}" "HIGH"
                done || true
            ;;
        *.[Rr][Bb])
            # Ruby: rescue with no body
            command grep -nE -- '^[[:space:]]*rescue\b' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    next_line=$(command sed -n -- "$((line_num + 1)),\$p" "$file" |
                        command grep -m1 -E '[^[:space:]]' | command head -1)
                    if command grep -qE '^[[:space:]]*(end|rescue)[[:space:]]*$' <<<"$next_line" 2>/dev/null; then
                        evidence=$(truncate_chars 80 "$content")
                        command printf '%s\t%s\t%s\t%s\t%s\n' \
                            "$file" "$line_num" "empty-handler" \
                            "Empty rescue block: ${evidence}" "HIGH"
                    fi
                done || true
            ;;
        *.[Gg][Oo])
            # Go: if err != nil with empty body
            command grep -nE -- 'if err != nil[[:space:]]*\{[[:space:]]*\}' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "empty-handler" \
                        "Swallowed error: ${evidence}" "HIGH"
                done || true
            ;;
        *.[Rr][Ss])
            # An empty `Err(_) => {}` match arm: caught the error, did nothing.
            # `Err(_) => ()` is the same swallow with a unit body.
            #
            # NOT IMPLEMENTED, deliberately: `let _ = fallible();`. See the long
            # note in patterns.py's matching arm — this scanner emits at HIGH
            # with declared confidence >= 0.9, and `let _ =` measured 723
            # occurrences against 2 empty Err arms, overwhelmingly deliberate
            # (infallible `write!`, RAII guards, unused-param silencers).
            command grep -nE -- 'Err[[:space:]]*\([[:space:]]*_[[:space:]]*\)[[:space:]]*=>[[:space:]]*(\{[[:space:]]*\}|\([[:space:]]*\))' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "empty-handler" \
                        "Empty Err match arm: ${evidence}" "HIGH"
                done || true
            ;;
        *.[Ss][Ww][Ii][Ff][Tt])
            # Swift's `catch` takes NO parenthesized parameter, so the js/java
            # arm above cannot match it — a Swift `catch { }` emitted nothing at
            # all, the motivating false negative of #622 (#839). Covers the bare
            # form, `catch let e { }` and `catch is FooError { }`.
            #
            # The `[^{}]*` excludes BOTH braces so the match cannot run past a
            # non-empty handler's opening brace and find a later `{}` on the same
            # line. Mirrors patterns.py's arm; see it for the full note.
            #
            # BOTH word boundaries are spelled out, portably. The python arm
            # uses `\bcatch\b`, but `\b` is a GNU extension that BSD grep reads
            # as a literal (CLAUDE.md § runtime policy), so it must be written
            # long-hand here or the two runtimes silently disagree on macOS.
            #
            # Each side is load-bearing, and each was measured:
            #
            #   leading  `(^|[^[:alnum:]_])`  without it, `mycatch { }` matched
            #                                in bash and not in python.
            #   trailing `([^[:alnum:]_]|$)`  without it, `catches { }`,
            #                                `catcher { }` and
            #                                `catchAllErrors { }` matched in
            #                                bash and not in python.
            #
            # The trailing side is the one an earlier draft got wrong by
            # reasoning instead of measuring: the comment claimed the boundary
            # was already "carried by `[[:space:]]*[^{}]*\{`", but `[^{}]*`
            # excludes only the two BRACE characters and matches identifier
            # characters freely — so every `catchXxx { }` identifier was a false
            # positive on the bash runtime alone. Both directions are now pinned
            # by fixtures.
            #
            # The trailing boundary is spelled as an ALTERNATION of the two ways
            # a Swift catch can legally continue, rather than as a single
            # "one non-identifier character" class. ERE has no lookahead, so a
            # `[^[:alnum:]_]` here would CONSUME the character it tests — and
            # for the brace-adjacent form `catch{ }` the only thing following
            # `catch` IS the brace, so consuming it leaves nothing for `\{` to
            # match and the line goes silent in bash while python still fires.
            # That was a second divergence, found by re-measuring after the
            # first fix rather than assuming the fix was complete.
            command grep -nE -- '(^|[^[:alnum:]_])catch([[:space:]][^{}]*)?\{[[:space:]]*\}' "$file" 2>/dev/null |
                while IFS= read -r raw; do
                    line_num=${raw%%:*}
                    content=${raw#*:}
                    evidence=$(truncate_chars 80 "$content")
                    command printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$file" "$line_num" "empty-handler" \
                        "Empty catch block: ${evidence}" "HIGH"
                done || true
            ;;
    esac

done <"$FILE_LIST"
