#!/usr/bin/env bash
# next-issue — plan-lens sizing pre-scan (portable bash fallback)
#
# THE THIRD LENS (issue #756). See plan-lens.py's module docstring for the full
# rationale; the short form:
#
#     lens    | question                      | growth signal
#     --------|-------------------------------|--------------------
#     audit   | is this file too long?        | none
#     review  | did this diff make it worse?  | git diff --numstat
#     plan    | will this plan make it worse? | PLANNER ESTIMATE   <- this file
#
# WHY IT IS NOT A THRESHOLD TWEAK ON THE REVIEW LENS. Both existing lenses return
# early for a file UNDER its threshold, so the case that matters most produces no
# row at all today: a file at 640 lines against a 700 budget is silent, and it is
# exactly the file a planner needs warned about when the plan adds 200 lines to
# it. That requires projecting `current + estimate` against the budget — an
# arithmetic neither lens performs.
#
# THE LOC ENGINE IS NOT RE-DERIVED. This scanner shells out to
# `sizing.sh --measure`, which emits the 13-field metrics record computed by the
# SAME code the review lens uses (itself pinned byte-for-byte against
# check-decomposition through the `# >>> shared:loc-*` sentinel regions). A
# fourth hand-copy of the counting rules is what #663 was filed to kill, and a
# sentinel region cannot pin text in a file it does not cover.
#
# Input:  $1 = file containing paths to scan (one per line)
#         $2 = OPTIONAL estimate sidecar: `added<TAB>path` rows (the planner's
#              per-file estimate). Same shape numstat uses, so a real numstat
#              file is accepted unchanged. ABSENT => already-over files are
#              reported LOW/informational and NO headroom row is emitted.
# Output: TSV to stdout: file\tline\tcategory\tevidence\tcertainty
#
# Exit codes:
#   0 = success (zero or more findings)
#   1 = usage error (missing argument), file list not found, or a file list of
#       the wrong shape (a diff, or a line carrying a tab)
#   2 = required runtime absent, or the sizing engine failed or returned a record
#       that does not parse (fail loud — never a silent "no findings")
#
# Note: Uses full paths for commands per project shell-scripting conventions.
#
# Runtime: Python 3.11+ primary (plan-lens.py) with this bash script as the
# portable fallback. The shim below exec's plan-lens.py when a python3>=3.11 is
# present (identical TSV contract); PLAN_LENS_FORCE_BASH=1 forces this bash body.
# bash-3.2 clean and BSD-regex clean (macOS target) per CLAUDE.md.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

# --- runtime selection: prefer python3>=3.11, else this bash fallback --------
_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "${PLAN_LENS_FORCE_BASH:-0}" != "1" ] && [ -f "$_here/plan-lens.py" ] &&
    command -v python3 >/dev/null 2>&1 &&
    python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    exec python3 -I "$_here/plan-lens.py" "$@"
fi

FILE_LIST="${1:?Usage: plan-lens.sh <file-list> [estimate-sidecar]}"
ESTIMATES="${2:-}"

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
# Three checks, deliberately different in severity:
#
#   DIFF SHAPE -> hard failure (exit 1). Unambiguous: no file list contains a
#     `diff --git`/`@@`/`+++`/`--- ` line, so there is no legitimate input this
#     rejects, and the silent-zero scan is exactly what the caller must not get.
#
#   A TAB IN A LINE -> hard failure (exit 1, #1639). Only this scanner checks it:
#     it re-reads its paths out of a TSV record, where a tab in the path shifts
#     every later column. A TSV row pasted as a file list is the usual cause.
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

# strip_control TEXT — TEXT made safe to reflect to a terminal, in two passes
# because one tool cannot do both portably. Same job as _strip_control() in
# plan-lens.py, but only for the characters listed: that one drops everything
# unprintable, such as U+2028 and U+00A0, and this does not.
# (1) tr strips single-byte C0 controls + DEL (ESC, BEL, ...), which could move
#     the cursor, hide following output, or drive an OSC title-bar sequence.
#     Tab (\011) is kept so columns and indentation still read.
# (2) sed strips the multi-byte format characters listed above, which tr cannot
#     express (`tr -d '[:cntrl:]'` is C0-only in the C locale, measured). It
#     loops until nothing changes: deleting one sequence can join the bytes
#     either side into another (\302 + U+200B + \233 leaves U+009B). LC_ALL=C
#     keeps invalid UTF-8 from failing BSD tr or sed. The variation selectors
#     come after that loop, so a run split by a stripped character is a run.
# Only the first 1000 characters are kept: each pass of that loop can remove as
# little as one sequence, so an unbounded line could stall it for minutes. In a C
# locale bash counts bytes here, so the cut can split a character.
strip_control() {
    command printf '%s' "${1:0:1000}" |
        LC_ALL=C command tr -d '\000-\010\013-\037\177' |
        LC_ALL=C command sed -E -e ':a' -e "s/(${_PRESCAN_BIDI_BYTES})//g" -e 'ta' \
            -e "s/(${_PRESCAN_VS}|${_PRESCAN_VS_EXT}|${_PRESCAN_FILLER}){2,}//g" -e "s/${_PRESCAN_VS_EXT}//g" \
            -e "s/(${_PRESCAN_BLANK})${_PRESCAN_VS}/\\1/g" -e 'ta'
}

assert_file_list_shape() {
    local list="$1"
    local tool="${BASH_SOURCE[0]##*/}"
    local line line_no=0 total=0 resolved=0
    local tab
    tab="$(command printf '\t')"

    while IFS= read -r line || [ -n "$line" ]; do
        line_no=$((line_no + 1))
        # A CR before the LF is part of the line ending, so a CRLF list works (#1809).
        line="${line%$'\r'}"
        [ -n "$line" ] || continue
        total=$((total + 1))
        case "$line" in
            'diff --git '* | '--- '* | '+++ '* | '@@ '*)
                echo "Error: ${tool}: input looks like a DIFF, not a file list: ${list}" >&2
                echo "  Offending line: $(strip_control "$line")" >&2
                echo "  Expected one path per line -- did you mean 'git diff --name-only'?" >&2
                echo "  Refusing to scan: a diff matches no path, so this would emit nothing and exit 0, which reads as a clean scan." >&2
                exit 1
                ;;
            *"$tab"*)
                echo "Error: ${tool}: line ${line_no} of ${list} contains a tab" >&2
                echo "  Offending line: $(strip_control "$line")" >&2
                echo "  Expected one path per line, with no other columns -- did you pass a TSV?" >&2
                echo "  Per-file estimates go in the second argument, as added<TAB>path rows." >&2
                exit 1
                ;;
        esac
        # A path with a positive estimate is a planned NEW file, sized from
        # that estimate (#1279) -- it resolves. Mirrors `planned` in plan-lens.py.
        if [ -e "$line" ] || [ "$(estimate_for "$line")" -gt 0 ]; then
            resolved=$((resolved + 1))
        fi
    done <"$list"

    if [ "$total" -gt 0 ] && [ "$resolved" -eq 0 ]; then
        echo "Warning: ${tool}: no path listed in ${list} exists (${total} non-empty lines); scanning nothing." >&2
        echo "  A stale list or a wrong working directory yields an empty scan that reads as clean. Findings below (if any) are from a partial view." >&2
    fi
}

# estimate_for PATH — estimated added lines for PATH, or 0.
#
# RENAME-AWARE, mirroring sidecar_path() in plan-lens.py and added_for() in
# sizing.sh. Accepts both the 2-column plan shape (`added<TAB>path`) and the
# 3-column numstat shape (`added<TAB>deleted<TAB>path`) by reading the LAST
# field as the path, so a caller may hand this a real numstat file unchanged.
estimate_for() {
    [ -n "$ESTIMATES" ] && [ -f "$ESTIMATES" ] || {
        echo 0
        return 0
    }
    # ENVIRON, not -v: awk expands backslash escapes in a -v value, so a path
    # holding a literal `\t` would stop matching its own row (#1639).
    AWK_WANT="$1" LC_ALL=C command awk -F'\t' '
        BEGIN { want = ENVIRON["AWK_WANT"] }
        # Position of the first brace, scanning from i by step, that has no
        # partner before it on that side; 0 if none.
        function unpaired(s, brace, partner, i, step,   depth, ch) {
            for (; i >= 1 && i <= length(s); i += step) {
                ch = substr(s, i, 1)
                if (ch == partner) depth++
                else if (ch == brace && depth-- == 0) return i
            }
            return 0
        }
        function post_rename(f,   at, step, before, after, ob, cb, side) {
            step = index(f, " => ")
            if (step == 0) return f
            # The braces of the rename are the pair its arrow splits, so each is
            # unpaired on its side. A filename may hold balanced ones, and a
            # directory may hold an arrow, so every arrow is tried.
            for (at = step; step > 0; at += step) {
                before = substr(f, 1, at - 1)
                after = substr(f, at + 4)
                ob = unpaired(before, "{", "}", length(before), -1)
                cb = unpaired(after, "}", "{", 1, 1)
                if (ob > 0 && cb > 0) {
                    side = substr(after, 1, cb - 1)
                    gsub(/^[ \t]+|[ \t]+$/, "", side)
                    f = substr(before, 1, ob - 1) side substr(after, cb + 1)
                    gsub(/\/\//, "/", f)
                    return f
                }
                step = index(substr(f, at + 1), " => ")
            }
            after = substr(f, index(f, " => ") + 4)
            gsub(/^[ \t]+|[ \t]+$/, "", after)
            return after
        }
        { sub(/\r$/, "") } # a CRLF sidecar matches too, as in plan-lens.py
        NF >= 2 && $1 ~ /^[0-9]+$/ && post_rename($NF) == want { print $1; found = 1; exit }
        END { if (!found) print 0 }
    ' "$ESTIMATES"
}

assert_file_list_shape "$FILE_LIST"

# Headroom band — mirrors DEFAULT_MIN_ESTIMATE in plan-lens.py and
# thresholds.yml § plan_size_thresholds. The floor exists so a file one line
# under budget does not fire on a 1-line estimate; that is noise, and noise is
# how a lens gets turned off.
#
# Mirrors _int_env() in plan-lens.py: a non-integer AND a negative both fall back.
# Passed raw to awk, `abc` compares as 0 and a negative is below every estimate, so
# either one would let every estimate clear the floor. int_env honors a negative,
# hence the extra case.
# shellcheck source=./int-env.sh
. "$_here/int-env.sh" || {
    echo "Error: plan-lens: cannot load $_here/int-env.sh" >&2
    echo "  This scanner refuses to report 'no findings' when it cannot scan." >&2
    exit 2
}
int_env PLAN_HEADROOM_MIN_ESTIMATE 25
case "$PLAN_HEADROOM_MIN_ESTIMATE" in
    -*) PLAN_HEADROOM_MIN_ESTIMATE=25 ;;
esac

# --- fail loud when the LOC engine is missing --------------------------------
# A scanner with no engine must NOT exit 0 with no findings: a clean "no
# findings" is indistinguishable from "everything is fine" and lets the gate sit
# inert unnoticed (the #538/#571 sentinel discipline). The PLANNER's tolerance
# for this failure is separate — it catches the non-zero exit and proceeds with
# a note (#756 AC12) — but the scanner itself refuses.
_ENGINE="${_here}/sizing.sh"
if [ ! -f "$_ENGINE" ]; then
    echo "Error: plan-lens requires the sibling sizing.sh LOC engine; not found." >&2
    echo "  This scanner refuses to report 'no findings' when it cannot scan." >&2
    exit 2
fi
if ! command -v awk >/dev/null 2>&1; then
    echo "Error: plan-lens requires either python3>=3.11 or awk; found neither." >&2
    exit 2
fi

HAVE_ESTIMATE=0
if [ -n "$ESTIMATES" ] && [ -f "$ESTIMATES" ] &&
    LC_ALL=C command awk -F'\t' 'NF >= 2 && $1 ~ /^[0-9]+$/ { found = 1; exit } END { exit !found }' "$ESTIMATES"; then
    HAVE_ESTIMATE=1
fi

# Captured, mirroring measure_all() in plan-lens.py: a FAILED engine is fatal
# (exit 2, never a silent empty scan), while a SUCCESSFUL engine's stderr is
# dropped. The engine re-runs the shape guard on the same list, and its "no path
# listed exists" warning is false for a list of planned new files (#1279) --
# this scanner's own guard, above, is the one that knows about them.
_engine_rc=0
_measured="$(command bash "$_ENGINE" --measure "$FILE_LIST" 2>/dev/null)" || _engine_rc=$?
if [ "$_engine_rc" -ne 0 ]; then
    echo "Error: plan-lens could not run the sizing engine (exit ${_engine_rc}); rerun sizing.sh --measure on the list to see why." >&2
    exit 2
fi
[ -n "$_measured" ] || exit 0

# Check every record before the first row is emitted, mirroring record_is_valid()
# in plan-lens.py: exactly 13 fields, numeric counts, and budgets that may carry a
# minus sign (REVIEW_LOC_WARN=-1 passes through). The same pass re-delimits
# for the `read` below. TAB is IFS WHITESPACE, so `read` collapses an EMPTY field
# and shifts the rest -- `lang` is empty for a Makefile, which was graded against
# a budget of 0. \037 is not whitespace. The path goes LAST, where `read` keeps
# any \037 the path itself holds.
_records_rc=0
_records="$(command printf '%s\n' "$_measured" | LC_ALL=C command awk -F'\t' '
    bad != "" { next }
    {
        ok = (NF == 13)
        for (i = 2; i <= 4; i++) if ($i !~ /^[0-9]+$/) ok = 0
        for (i = 8; i <= 11; i++) if ($i !~ /^-?[0-9]+$/) ok = 0
        if (!ok) { bad = $0; next }
        row = $2
        for (i = 3; i <= 13; i++) row = row "\037" $i
        rows = rows row "\037" $1 "\n"
    }
    END {
        if (bad != "") { print bad; exit 3 }
        printf "%s", rows
    }')" || _records_rc=$?
if [ "$_records_rc" -eq 3 ]; then
    echo "Error: plan-lens: the sizing engine returned a record that does not parse:" >&2
    echo "  Offending record: $(strip_control "$_records")" >&2
    echo "  Expected 13 tab-separated fields with numeric counts. Nothing was sized." >&2
    exit 2
elif [ "$_records_rc" -ne 0 ]; then
    echo "Error: plan-lens could not check the sizing records (awk exit ${_records_rc})." >&2
    exit 2
fi

# Measure every candidate once through the shared engine, then project.
# `comment_pct` and `generated` are POSITIONAL PLACEHOLDERS, not dead variables:
# the measure record is 13 ordered fields and every one must be consumed for the
# later fields to land in the right names. This lens projects on size and budget
# only — the decline-reason arms that read those two live in the review lens. A
# rename to `_unused` would be a lie about the contract; dropping them would
# silently shift `lang` into `generated`.
# shellcheck disable=SC2034
command printf '%s\n' "$_records" | while IFS="$(command printf '\037')" read -r \
    total production units comment_pct generated lang \
    loc_warn loc_high b_warn b_high b_type b_cat path; do

    [ -n "$path" ] || continue
    estimate="$(estimate_for "$path")"

    # A planned NEW file (#1279): sizing's measure mode reports it as a zero-line
    # record. With no estimate it cannot be sized at all -- say so on stderr, so
    # "not sized" never reads as "under budget". Mirrors scan_record() in
    # plan-lens.py; the path is sanitized exactly as the shape guard does.
    missing=0
    if [ ! -e "$path" ]; then
        missing=1
        if [ "$estimate" -le 0 ]; then
            echo "Note: plan-lens: $(strip_control "$path") does not exist and has no estimate -- not sized" >&2
            continue
        fi
    fi

    # ENVIRON, not -v, for the path: see estimate_for().
    AWK_PATH="$path" LC_ALL=C command awk \
        -v total="$total" -v production="$production" \
        -v units="$units" -v lang="$lang" \
        -v loc_warn="$loc_warn" -v loc_high="$loc_high" \
        -v b_warn="$b_warn" -v b_high="$b_high" \
        -v b_type="$b_type" -v b_cat="$b_cat" \
        -v estimate="$estimate" -v have_estimate="$HAVE_ESTIMATE" \
        -v missing="$missing" \
        -v min_estimate="$PLAN_HEADROOM_MIN_ESTIMATE" '
    function emit(line_no, category, evidence, certainty) {
        printf "%s\t%d\t%s\t%s\t%s\n", path, line_no, category, evidence, certainty
    }
    BEGIN {
        path = ENVIRON["AWK_PATH"]
        # Classified prose is measured on TOTAL lines by its own per-type budget;
        # everything else on production LOC by the code thresholds. The choice is
        # made in sizing shared bloat-spec region, not re-derived here — what a
        # file IS is a fact about its path and must not fork (#724).
        if (b_warn > 0) {
            current = total; warn = b_warn; high = b_high
            category = b_cat; label = b_type; unit = "lines"
        } else {
            current = production; warn = loc_warn; high = loc_high
            category = "file-length"
            label = (lang != "") ? lang : "this file"
            unit = "production LOC"
        }

        # ---- a planned NEW file (#1279) -- the estimate IS the projection.
        # Under budget stays silent; that one genuinely is fine.
        if (missing == 1) {
            if (estimate < min_estimate || estimate <= warn) exit 0
            band = (estimate > high) ? "high" : "warning"
            limit = (estimate > high) ? high : warn
            certainty = (estimate > high) ? "HIGH" : "MEDIUM"
            evidence = sprintf("new file (%s): this plan adds ~%d %s, over the %d %s budget. Split it before creating it — plan it as several files", \
                label, estimate, unit, limit, band)
            emit(1, "size-headroom", evidence, certainty)
            exit 0
        }

        # ---- already over budget today (AC3) ----------------------------
        # Reported REGARDLESS of estimate, the deliberate difference from the
        # review lens: there, a one-line touch to a pre-existing oversized file
        # is not the author debt. Here the planner is about to open the file
        # anyway, which is the cheapest moment the split will ever have.
        if (current > warn) {
            band = (current > high) ? "high" : "warning"
            limit = (current > high) ? high : warn
            if (have_estimate == 1 && estimate > 0) {
                certainty = (current > high) ? "HIGH" : "MEDIUM"
                evidence = sprintf("%s is already over its %s budget: %d %s (>%d); this plan adds ~%d more. Decompose before implementing — the seam is cheapest now, while the file is already open", \
                    label, band, current, unit, limit, estimate)
            } else if (have_estimate == 1) {
                # A sidecar EXISTS but names no growth for this file. Distinct
                # from the no-sidecar arm and must not borrow its wording.
                certainty = "LOW"
                evidence = sprintf("%s is already over its %s budget: %d %s (>%d); this plan does not add to it — informational only", \
                    label, band, current, unit, limit)
            } else {
                certainty = "LOW"
                evidence = sprintf("%s is already over its %s budget: %d %s (>%d); no plan estimate supplied — informational only", \
                    label, band, current, unit, limit)
            }
            emit(1, category, evidence, certainty)
            exit 0
        }

        # ---- headroom: under budget, but the plan would cross it (AC2) ---
        # THE ROW NEITHER OTHER LENS CAN PRODUCE. Both return early above their
        # threshold check; this arm exists for the file they skip.
        if (have_estimate != 1 || estimate < min_estimate) exit 0
        projected = current + estimate
        if (projected <= warn) exit 0

        band = (projected > high) ? "high" : "warning"
        limit = (projected > high) ? high : warn
        certainty = (projected > high) ? "HIGH" : "MEDIUM"
        headroom = warn - current
        evidence = sprintf("%s has %d %s of headroom (%d/%d); this plan adds ~%d, projecting %d — over the %d %s budget. Fold the decomposition into the plan before adding to this file (%d top-level units)", \
            label, headroom, unit, current, warn, estimate, projected, limit, band, units)
        emit(1, "size-headroom", evidence, certainty)
    }
    ' </dev/null
done
