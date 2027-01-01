#!/usr/bin/env bash
# check-okf-conformance — Deterministic Pre-Scan
#
# Answers ONE question about a memory bundle: is it a conformant Open Knowledge
# Format bundle at the SCHEMA FLOOR (OKF §11)? Every non-reserved `.md` has a
# parseable frontmatter block carrying a non-empty `type`, and the reserved files
# (`index.md`, `log.md`) follow §8/§9 when present. Graph health, semantic
# quality, and migration are separate slices and out of scope.
#
# TWO KINDS OF FAILURE, KEPT STRICTLY APART:
#
#   * THE BUNDLE is never rejected. Unknown `type` values, unrecognized extra
#     keys, broken cross-links, a missing index.md, and a drifted okf_version are
#     FINDINGS AT EXIT 0 (§11, §12). Non-conformance is reported, never fatal.
#   * THE TOOL fails loud. A missing/malformed version pin, a usage error, or an
#     unreadable file list exits NON-ZERO with an actionable message — a tool
#     that cannot do its job must not report a clean bundle it never checked
#     (#538/#571).
#
# Input:  $1 = file containing paths to scan (one per line)
# Output: TSV to stdout: file\tline\tcategory\tevidence\tcertainty
#
# Exit codes:
#   0 = success (zero or more findings), including a non-conformant bundle
#   1 = usage error, file list not found, or an unresolvable version pin
#
# Note: Uses full paths for commands per project shell-scripting conventions.
#
# Runtime: Python 3.11+ primary (patterns.py) with this bash script as the
# portable fallback. The shim below exec's patterns.py when a python3>=3.11 is
# present (identical TSV contract); PATTERNS_FORCE_BASH=1 forces this bash body.
#
# bash-3.2 clean and BSD-regex safe: no declare -A / mapfile / namerefs /
# ${v,,} / ;;&, and no \s \w \b or grep -P — macOS ships bash 3.2 and BSD
# grep/sed, which read those as LITERALS and would silently match nothing.
# See CLAUDE.md § Runtime policy.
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

# fail MESSAGE — actionable TOOL-side error, non-zero. Distinct from every
# bundle-conformance path, which emits findings and exits 0.
fail() {
    command printf 'ERROR: %s\n' "$1" >&2
    exit 1
}

FILE_LIST="${1:-}"
if [ -z "$FILE_LIST" ]; then
    command printf 'Usage: patterns.sh <file-list>\n' >&2
    exit 1
fi

# --- the OKF version pin: single source, or a loud failure -------------------
# Mirrors read_pinned_version() in patterns.py: $OKF_PINNED_VERSION, else
# `okf.pinned_version` from thresholds.yml, else fail. A pure-bash parse rather
# than sed — BSD and GNU sed differ, and this shape is fixed (CLAUDE.md prefers
# a pure-bash parse for simple formats; read_yaml_list in ship-issue's
# pre-review-gates.sh is the worked example).
read_pinned_version() {
    local file="$1" line stripped val in_okf=0 first env_val
    # TRIM BEFORE THE EMPTINESS TEST, mirroring patterns.py's
    # os.environ.get(...).strip(). Testing the RAW value would make a
    # whitespace-only override (a CI template that expanded to nothing, a
    # stray `export OKF_PINNED_VERSION=" "`) non-empty here and empty in
    # python: bash would return the blank, fail the <major>.<minor> check, and
    # exit 1 "malformed pin", while python fell through to thresholds.yml and
    # scanned normally. Same environment, opposite verdicts — and on exactly
    # the fail-loud/permissive boundary this skill exists to keep straight.
    env_val="${OKF_PINNED_VERSION:-}"
    env_val="${env_val#"${env_val%%[![:space:]]*}"}"
    env_val="${env_val%"${env_val##*[![:space:]]}"}"
    if [ -n "$env_val" ]; then
        command printf '%s' "$env_val"
        return 0
    fi
    [ -f "$file" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        # Trim leading whitespace for the blank/comment tests.
        stripped="${line#"${line%%[![:space:]]*}"}"
        [ -n "$stripped" ] || continue
        case "$stripped" in '#'*) continue ;; esac
        # A top-level key (column 0, not a list item) opens or closes the block.
        # The glob mirrors patterns.py's `not line[0].isspace() and not
        # line.startswith("-")` — deliberately NOT an alpha test, which would be
        # Unicode-aware in Python and ASCII-only in bash (the #686 divergence).
        first="${line%"${line#?}"}"
        case "$first" in
            ' ' | "$(command printf '\t')") ;;
            '-') in_okf=0 ;;
            *)
                case "$line" in
                    okf:*) in_okf=1 ;;
                    *) in_okf=0 ;;
                esac
                continue
                ;;
        esac
        [ "$in_okf" -eq 1 ] || continue
        case "$stripped" in
            pinned_version:*) ;;
            *) continue ;;
        esac
        val="${stripped#pinned_version:}"
        # Drop an inline comment BEFORE unquoting, so `"0.2" # OKF_PINNED_VERSION`
        # yields `0.2` rather than the whole tail.
        case "$val" in *'#'*) val="${val%%#*}" ;; esac
        # Trim surrounding whitespace, then one layer of quotes, then whitespace.
        val="${val#"${val%%[![:space:]]*}"}"
        val="${val%"${val##*[![:space:]]}"}"
        val="${val#\"}"
        val="${val%\"}"
        val="${val#\'}"
        val="${val%\'}"
        val="${val#"${val%%[![:space:]]*}"}"
        val="${val%"${val##*[![:space:]]}"}"
        command printf '%s' "$val"
        return 0
    done <"$file"
    return 0
}

# TOOL-side gate, resolved BEFORE any scanning: without a pin there is nothing to
# compare a declared okf_version against, so proceeding would emit a
# findings-free report of a bundle that was never fully checked.
PINNED="$(read_pinned_version "$_here/thresholds.yml")"
if [ -z "$PINNED" ]; then
    fail "no OKF version pin — set OKF_PINNED_VERSION or provide \`okf.pinned_version\` in thresholds.yml. It is the single source of the pin; without it version drift cannot be judged."
fi
if ! command grep -qE '^[0-9]+\.[0-9]+$' <<<"$PINNED"; then
    fail "OKF version pin is not a <major>.<minor> version: $PINNED (spec §12). A malformed pin would silently never match a declared version."
fi

if [ ! -f "$FILE_LIST" ]; then
    command printf 'Error: file list not found: %s\n' "$FILE_LIST" >&2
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

# --- bundle root -------------------------------------------------------------
# $OKF_BUNDLE_ROOT -> $MEMORY_BUNDLE_ROOT -> .claude/memory. Mirrors
# bundle_root() in patterns.py. The `-` (not `:-`) default preserves an
# explicitly EMPTY value, which means "no bundle configured" — no findings, no
# error. Normalized so `.claude/memory`, `./.claude/memory` and `.claude/memory/`
# all decide alike; an unnormalized root would simply miss and still exit 0,
# the silent fail-open of the #662 class.
if [ -n "${OKF_BUNDLE_ROOT+set}" ]; then
    BUNDLE_ROOT="$OKF_BUNDLE_ROOT"
else
    BUNDLE_ROOT="${MEMORY_BUNDLE_ROOT-.claude/memory}"
fi
BUNDLE_ROOT="${BUNDLE_ROOT#"${BUNDLE_ROOT%%[![:space:]]*}"}"
BUNDLE_ROOT="${BUNDLE_ROOT%"${BUNDLE_ROOT##*[![:space:]]}"}"
while :; do
    case "$BUNDLE_ROOT" in
        ./*) BUNDLE_ROOT="${BUNDLE_ROOT#./}" ;;
        */) BUNDLE_ROOT="${BUNDLE_ROOT%/}" ;;
        *) break ;;
    esac
done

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

# emit FILE LINE CATEGORY EVIDENCE CERTAINTY — one TSV row. Mirrors emit() in
# patterns.py, including the 80-CHARACTER evidence cap.
#
# Evidence carries a LABEL plus at most a fragment of the offending line, never a
# document's body: a memory bundle holds operator-specific working notes and, in
# a consumer repo, material this repo has never seen (#664 Notes).
emit() {
    command printf '%s\t%s\t%s\t%s\t%s\n' \
        "$1" "$2" "$3" "$(truncate_chars 80 "$4")" "$5"
}

# Category slugs and evidence labels — ONE literal each, identical to the
# C_*/L_* constants in patterns.py (byte-parity insurance).
C_MISSING_TYPE="okf-missing-type"
C_UNPARSEABLE="okf-unparseable-frontmatter"
C_VERSION_DRIFT="okf-version-drift"
C_RESERVED_STRUCTURE="okf-reserved-file-structure"

L_NO_FRONTMATTER="Concept has no frontmatter block"
L_UNTERMINATED="Frontmatter block is not terminated"
L_BAD_LINE="Frontmatter line is not parseable"
L_TYPE_ABSENT="Concept frontmatter has no type key"
L_TYPE_EMPTY="Concept type is present but empty"
L_DRIFT="Bundle declares okf_version"
L_INDEX_FRONTMATTER="index.md carries frontmatter"
L_LOG_DATE="log.md date heading is not ISO 8601 YYYY-MM-DD"

TAB="$(command printf '\t')"

# is_delim LINE — `---` alone on its line (§4), trailing whitespace tolerated.
is_delim() {
    case "$1" in
        '---') return 0 ;;
        '---'*)
            case "${1#---}" in
                *[![:space:]]*) return 1 ;;
                *) return 0 ;;
            esac
            ;;
    esac
    return 1
}

# key_of LINE — the key of a `key: value` line, or empty when the line is not
# one. Mirrors KEY_RE = ^([^:#\s][^:]*):(.*)$ in patterns.py: the first char may
# not be whitespace, `:` or `#`, and the key part holds no further `:`.
key_of() {
    local line="$1" head first
    case "$line" in *:*) ;; *) return 0 ;; esac
    head="${line%%:*}"
    [ -n "$head" ] || return 0
    first="${head%"${head#?}"}"
    case "$first" in
        ' ' | "$TAB" | '#') return 0 ;;
    esac
    # Trailing whitespace comes off the key (patterns.py's .rstrip()).
    head="${head%"${head##*[![:space:]]}"}"
    command printf '%s' "$head"
}

# value_of LINE — the value of a `key: value` line, whitespace-trimmed.
value_of() {
    local val="$1"
    val="${val#*:}"
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    command printf '%s' "$val"
}

# is_nested LINE — an indented / list / comment / blank continuation line.
# Mirrors NESTED_RE in patterns.py. Not interpreted: the floor asks only that the
# block is parseable.
is_nested() {
    case "$1" in
        '' | ' '* | "$TAB"* | '#'*) return 0 ;;
        '- '* | "-$TAB"*) return 0 ;;
    esac
    return 1
}

# unquote VALUE — strip one layer of surrounding quotes and re-trim.
unquote() {
    local v="$1"
    v="${v#\"}"
    v="${v%\"}"
    v="${v#\'}"
    v="${v%\'}"
    v="${v#"${v%%[![:space:]]*}"}"
    v="${v%"${v##*[![:space:]]}"}"
    command printf '%s' "$v"
}

# in_bundle PATH — PATH lies under $BUNDLE_ROOT.
#
# The `case` patterns QUOTE the root so bash matches it LITERALLY, which is what
# makes a root containing glob metacharacters (`[`, `*`, `?`) behave identically
# here and in patterns.py's literal containment test. An unquoted expansion would
# read `[x]` as a character class, and the two impls would disagree about the
# same file — silently, at exit 0.
in_bundle() {
    [ -n "$BUNDLE_ROOT" ] || return 1
    case "$1" in
        "$BUNDLE_ROOT"/* | */"$BUNDLE_ROOT"/*) return 0 ;;
    esac
    return 1
}

# bundle_dir_of PATH — the CONCRETE bundle directory PATH lives in (its prefix
# up to and including $BUNDLE_ROOT), or nothing when it is not in a bundle.
# Mirrors bundle_dir_of() in patterns.py.
#
# The slice-B pass needs a directory to enumerate, and it MUST come from the file
# list rather than from "$PWD/$BUNDLE_ROOT": the root is a RELATIVE fragment
# matched anywhere in a path, so resolving it against the CWD scans a different
# bundle than the caller passed whenever the two differ — for a fixture under
# /tmp while the CWD is a repo with its own .claude/memory, that silently reports
# on the repo's real bundle.
bundle_dir_of() {
    local path="$1" tail_part
    [ -n "$BUNDLE_ROOT" ] || return 0
    case "$path" in
        "$BUNDLE_ROOT"/*)
            command printf '%s' "$BUNDLE_ROOT"
            return 0
            ;;
        */"$BUNDLE_ROOT"/*)
            # Strip the shortest trailing match so the prefix ENDS at the root.
            tail_part="/${BUNDLE_ROOT}/${path#*/"$BUNDLE_ROOT"/}"
            command printf '%s' "${path%"$tail_part"}/$BUNDLE_ROOT"
            return 0
            ;;
    esac
    return 0
}

# is_bundle_root_file PATH — PATH sits at the TOP level of the bundle rather than
# in a subdirectory. §8 permits frontmatter in a bundle-ROOT index.md only.
is_bundle_root_file() {
    local path="$1" rest
    [ -n "$BUNDLE_ROOT" ] || return 1
    case "$path" in
        "$BUNDLE_ROOT"/*)
            rest="${path#"$BUNDLE_ROOT"/}"
            ;;
        */"$BUNDLE_ROOT"/*)
            rest="${path#*/"$BUNDLE_ROOT"/}"
            ;;
        *) return 1 ;;
    esac
    case "$rest" in
        */*) return 1 ;;
    esac
    return 0
}

# --- frontmatter parse -------------------------------------------------------
# Sets, for the file whose lines are read from $1:
#   FM_ERR       "" or an L_* label
#   FM_ERR_LINE  1-based line the error refers to
#   FM_KEYS      newline-separated "key<TAB>value<TAB>lineno", first wins
#
# There is no FM_END counterpart to patterns.py's `end`: that value exists there
# only to bound _okf_version_line's search for the okf_version line, and this
# impl already records each key's line number in FM_KEYS.
# A parallel-array/associative shape is avoided deliberately: bash 3.2 has no
# `declare -A`, and one delimited string keeps the two impls' logic aligned.
FM_ERR=""
FM_ERR_LINE=0
FM_KEYS=""
parse_frontmatter() {
    local file="$1" line idx=0 key val seen
    FM_ERR=""
    FM_ERR_LINE=0
    FM_KEYS=""
    while IFS= read -r line || [ -n "$line" ]; do
        idx=$((idx + 1))
        if [ "$idx" -eq 1 ]; then
            if ! is_delim "$line"; then
                FM_ERR="$L_NO_FRONTMATTER"
                FM_ERR_LINE=1
                return 0
            fi
            continue
        fi
        if is_delim "$line"; then
            return 0
        fi
        key="$(key_of "$line")"
        if [ -n "$key" ]; then
            # First occurrence wins, so a duplicated key cannot mask the first
            # value. Duplicates are not themselves a finding — §11 does not make
            # them one.
            seen=0
            case "$TAB$FM_KEYS" in
                *"$TAB$key$TAB"*) seen=1 ;;
            esac
            if [ "$seen" -eq 0 ]; then
                val="$(value_of "$line")"
                FM_KEYS="${FM_KEYS}${key}${TAB}${val}${TAB}${idx}
"
            fi
            continue
        fi
        if is_nested "$line"; then
            continue
        fi
        FM_ERR="$L_BAD_LINE"
        FM_ERR_LINE="$idx"
        return 0
    done <"$file"
    if [ "$idx" -eq 0 ]; then
        # An empty file has no frontmatter block at all.
        FM_ERR="$L_NO_FRONTMATTER"
        FM_ERR_LINE=1
        return 0
    fi
    FM_ERR="$L_UNTERMINATED"
    FM_ERR_LINE=1
    return 0
}

# fm_has KEY — true when the parsed frontmatter carries KEY.
#
# LINE-ORIENTED, like fm_field/fm_extra_keys beside it, because FM_KEYS is
# NEWLINE-delimited rows of `key<TAB>value<TAB>line`. The previous single `case`
# tested "$TAB$FM_KEYS" for `<TAB>key<TAB>`, which can only align on the FIRST
# row: every later row is preceded by a NEWLINE, not a tab. So any concept whose
# `type` was not the very first frontmatter key was reported okf-missing-type
# despite declaring one.
#
# BLAST RADIUS, MEASURED (2026-09-06) rather than asserted: the bug fires on a
# concept carrying a TOP-LEVEL `type` that is not the first frontmatter key.
# Python's dict lookup has no ordering dependence, so bash reported
# okf-missing-type where python stayed silent — a parity break, not a
# both-runtimes-wrong report.
#
# WHEN THIS WAS FOUND (2026-09-06) this repo's own bundle had ZERO such files:
# every typed memory nested `type` under `metadata:`, which BOTH runtimes
# correctly reported as okf-missing-type per §4.1's top-level requirement. So the
# fix changed nothing here and had to be found by a purpose-built fixture — the
# whole-repo differential is bounded by repo content, and no file in the repo had
# the triggering shape.
#
# #991 MIGRATED THE BUNDLE, and the triggering shape is now the common case: a
# migrated memory reads `name` / `description` / `type`, so `type` is the THIRD
# frontmatter key in ~249 files and every one of them would be misreported by the
# pre-fix `fm_has`. The fixture is no longer the only evidence — the bundle is
# now live coverage for this function, which is why the scan comes back clean
# rather than claiming 249 untyped concepts. Do not read the paragraph above as
# "this cannot happen here"; it records why the fixture was necessary to find it,
# not a standing property of the corpus.
fm_has() {
    local line
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        case "$line" in
            "$1$TAB"*) return 0 ;;
        esac
    done <<EOF
$FM_KEYS
EOF
    return 1
}
fm_field() {
    local key="$1" field="$2" line rest
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        case "$line" in
            "$key$TAB"*)
                rest="${line#*"$TAB"}"
                if [ "$field" = value ]; then
                    command printf '%s' "${rest%"$TAB"*}"
                else
                    command printf '%s' "${rest##*"$TAB"}"
                fi
                return 0
                ;;
        esac
    done <<EOF
$FM_KEYS
EOF
    return 0
}

# fm_extra_keys EXCEPT — 0 (true) when the block holds a key other than EXCEPT.
fm_extra_keys() {
    local except="$1" line key
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        key="${line%%"$TAB"*}"
        [ "$key" = "$except" ] || return 0
    done <<EOF
$FM_KEYS
EOF
    return 1
}

# --- per-file rules ----------------------------------------------------------

# scan_concept FILE — §4.1 / §11 items 1-2: parseable frontmatter with a
# non-empty `type`. Reserved files never reach here.
scan_concept() {
    local file="$1" tval
    parse_frontmatter "$file"
    if [ -n "$FM_ERR" ]; then
        emit "$file" "$FM_ERR_LINE" "$C_UNPARSEABLE" "$FM_ERR" "HIGH"
        return 0
    fi
    if ! fm_has type; then
        emit "$file" 1 "$C_MISSING_TYPE" "$L_TYPE_ABSENT" "HIGH"
        return 0
    fi
    tval="$(fm_field type value)"
    if [ -z "$tval" ]; then
        emit "$file" 1 "$C_MISSING_TYPE" "$L_TYPE_EMPTY" "HIGH"
    fi
    # An UNKNOWN type value is fully conformant (§4.1), as are any additional
    # producer-defined keys. Nothing more is checked — `type` is the entire floor.
}

# scan_index FILE — §8: an index.md carries NO frontmatter, with one exception —
# a bundle-ROOT index.md MAY carry `okf_version` (§12). An index.md with no
# frontmatter is the normal conformant case and is silent; a MISSING index.md is
# likewise never a finding (§11).
scan_index() {
    local file="$1" first_line declared at_root=0
    IFS= read -r first_line <"$file" || first_line=""
    is_delim "$first_line" || return 0
    parse_frontmatter "$file"
    if [ -n "$FM_ERR" ]; then
        emit "$file" "$FM_ERR_LINE" "$C_UNPARSEABLE" "$FM_ERR" "HIGH"
        return 0
    fi
    is_bundle_root_file "$file" && at_root=1
    if [ "$at_root" -eq 0 ] || fm_extra_keys okf_version; then
        emit "$file" 1 "$C_RESERVED_STRUCTURE" "$L_INDEX_FRONTMATTER" "MEDIUM"
    fi
    if [ "$at_root" -eq 1 ] && fm_has okf_version; then
        declared="$(unquote "$(fm_field okf_version value)")"
        # An ABSENT okf_version is not a finding (§12: bundles MAY declare one).
        # A declared version that differs from the pin is LOW and still exit 0 —
        # §12 asks for best-effort consumption, not refusal.
        if [ -n "$declared" ] && [ "$declared" != "$PINNED" ]; then
            emit "$file" "$(fm_field okf_version line)" "$C_VERSION_DRIFT" \
                "$L_DRIFT $declared, pinned $PINNED" "LOW"
        fi
    fi
}

# scan_log FILE — §9: date headings MUST use ISO 8601 YYYY-MM-DD. Entries are
# prose and the leading bold word is a convention, so nothing else is checked.
scan_log() {
    local file="$1" line idx=0 fenced=0 heading
    while IFS= read -r line || [ -n "$line" ]; do
        idx=$((idx + 1))
        case "$line" in
            '```'* | '~~~'*)
                if [ "$fenced" -eq 0 ]; then fenced=1; else fenced=0; fi
                continue
                ;;
        esac
        [ "$fenced" -eq 0 ] || continue
        case "$line" in
            '## '* | "##$TAB"*) ;;
            *) continue ;;
        esac
        heading="${line#\#\#}"
        heading="${heading#"${heading%%[![:space:]]*}"}"
        heading="${heading%"${heading##*[![:space:]]}"}"
        if ! command grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' <<<"$heading"; then
            emit "$file" "$idx" "$C_RESERVED_STRUCTURE" "$L_LOG_DATE: $heading" "MEDIUM"
        fi
    done <"$file"
}

# --- slice B: bundle graph + health (#669), extracted to a sibling (#991) -----
# The bash twin of bundle_graph.py now lives in its own file, for the same
# reason the python side always has: it is a distinct pass, and inlining it put
# patterns.sh over its production-LOC budget. patterns.py:58-66 seeds sys.path
# and imports its counterpart; this is that, in bash.
#
# THE SOURCE POINT IS CONSTRAINED TO THIS EXACT WINDOW, not chosen for taste.
# The fragment consumes `emit` (defined at :320) and `$TAB` (:341), so it cannot
# be sourced earlier; the drive loop below calls `read_index_names`, `is_index`
# and `scan_bundle` defined inside it, so it cannot be sourced later. After the
# slice-A helpers, before the drive — here.
#
# It is also BELOW the `exec python3` shim at :41-45, deliberately: that exec
# never returns, so a python-primary run never reads this file at all. `$_here`
# is computed at :40, above the shim, so it is already set either way.
#
# FAIL LOUD ON A MISSING SIBLING, never scan on with the health pass silently
# off. bundle-graph.sh travels with patterns.sh exactly as bundle_graph.py
# travels with patterns.py — a copy of the skill without it is not a copy of the
# skill, a rule tests/okf-detectors/20-runtime.sh records after an omitted
# bundle_graph.py once made assertions pass for entirely the wrong reason. A
# bare `source` of a missing file under `set -e` would abort too, but with
# bash's terse "No such file"; this says which file, beside what, and why the
# scan cannot continue. Reporting a clean bundle that was never fully checked is
# the #538/#571 silence-reads-as-a-pass shape this scanner exists to prevent.
[ -f "$_here/bundle-graph.sh" ] ||
    fail "bundle-graph.sh not found beside patterns.sh in $_here — the slice-B health pass cannot run, and a partial scan would report a clean bundle it never checked"
# shellcheck source=plugins/review-audit/skills/check-okf-conformance/bundle-graph.sh
. "$_here/bundle-graph.sh"

# --- drive -------------------------------------------------------------------
# The CONCRETE bundle directories seen in the file list, newline-delimited in
# first-seen order. One list may span more than one bundle (a fixture tree, a
# monorepo), so the graph pass runs once per distinct directory.
BUNDLE_DIRS=""
# Resolved ONCE, not per file -- the routing predicate below reads it for every
# path, and re-reading thresholds.yml per path made the scan's cost scale with the
# bundle while diverging from the python twin's single resolve.
_SCAN_INDEX_NAMES="$(read_index_names)"
while IFS= read -r file || [ -n "$file" ]; do
    file="${file%$'\r'}"
    [ -n "$file" ] || continue
    [ -f "$file" ] || continue

    # Only markdown inside the configured bundle is OKF content. A repo with no
    # bundle (or no configured root) simply produces nothing: "nothing to check"
    # is exit 0, not an error.
    case "$file" in
        *.md) ;;
        *) continue ;;
    esac
    in_bundle "$file" || continue
    seen_dir="$(bundle_dir_of "$file")"
    if [ -n "$seen_dir" ]; then
        case "
$BUNDLE_DIRS" in
            *"
$seen_dir
"*) ;;
            *) BUNDLE_DIRS="${BUNDLE_DIRS}${seen_dir}
" ;;
        esac
    fi

    # ROUTE BY THE CONFIGURED INDEX NAMES, not by the literal `index.md`.
    #
    # This used to be `case ... index.md)`, which meant a bundle whose index is
    # `MEMORY.md` or `index-<topic>.md` -- the two names this scanner's OWN
    # `health.index_names` default declares -- had every one of its indexes
    # routed to scan_concept, which demands the frontmatter §8 says an index must
    # NOT carry. Measured on this repo: all 6 baselined
    # okf-unparseable-frontmatter findings were that false positive (MEMORY.md
    # plus five index-*.md), and zero were genuine.
    #
    # The file disagreed with ITSELF: the slice-B graph pass below already
    # partitions indexes from concepts with is_index()/read_index_names(), so
    # MEMORY.md was an index to the graph pass and a malformed concept to the
    # conformance pass. Reusing the same predicate here is what makes the two
    # passes agree, and is why this is a routing fix rather than a new rule.
    #
    # SCOPED TO THE BUNDLE ROOT, matching the graph pass it was made to agree
    # with (that pass is root-level only). is_index compares BASENAMES and the
    # default config ships a glob (`index-*.md`), so without this scoping a nested
    # concept legitimately named `sub/index-of-known-issues.md` routes to
    # scan_index -- suppressing its §11 `type` check AND emitting a spurious
    # okf-reserved-file-structure row (measured: it did). A configured index name
    # identifies THIS bundle's routing files, which sit at its root; a same-named
    # file in a subdirectory is a concept.
    #
    # `index.md` keeps routing as an index at ANY depth: §3.1 reserves that name
    # hierarchy-wide, so it is never a concept wherever it appears. `log.md` stays
    # a literal for the same §3.1 reason -- a changelog at any level, reserved
    # rather than configured, and not an index.
    #
    # read_index_names is resolved ONCE above the loop (_SCAN_INDEX_NAMES), not
    # per file: re-reading thresholds.yml for every path made the scan's cost
    # scale with the bundle for no behavioral gain, and diverged from the python
    # twin's single resolve.
    _scan_base="${file##*/}"
    if [ "$_scan_base" = "log.md" ]; then
        scan_log "$file"
    elif [ "$_scan_base" = "index.md" ]; then
        scan_index "$file"
    elif is_index "$_scan_base" "$_SCAN_INDEX_NAMES" && is_bundle_root_file "$file"; then
        scan_index "$file"
    else
        scan_concept "$file"
    fi
done <"$FILE_LIST"

# Slice B (#669): GATED ON the file list, not DRIVEN by it. Running the pass only
# for bundles the list actually referenced keeps a non-bundle diff silent and
# preserves the empty-list contract; the pass itself reads the bundle from disk,
# because an index that should name a concept is rarely in the same diff as the
# concept.
while IFS= read -r bundle_dir; do
    [ -n "$bundle_dir" ] || continue
    scan_bundle "$bundle_dir"
done <<EOF
$BUNDLE_DIRS
EOF
