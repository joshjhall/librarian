#!/usr/bin/env bash
# ship-issue — review-lens sizing pre-scan (portable bash fallback)
#
# The adversarial pre-PR review had no size lens — a PR could add 900 lines to an
# already-oversized file and pass a clean review (issue #695). This scanner
# supplies the candidates the new `decomposition` dimension judges.
#
# WHY THIS IS NOT check-decomposition. The audit-lens scanner answers "is this
# file too long?" over a whole repo. A per-PR gate must answer a DIFFERENT
# question — "did THIS diff make it worse?" — because a one-line touch to a
# pre-existing 1,200-line file is not the author's debt to pay, and a reviewer
# that says otherwise gets turned off within a week. So this scanner is
# GROWTH-AWARE: it reads a numstat sidecar and dispositions by what the diff did.
#
# The LOC-counting rules are NOT re-derived. The two `# >>> shared:loc-*` awk
# regions below are kept byte-for-byte identical to
# check-decomposition/patterns.sh by tests/validate-shared-scanner-sync.sh. The
# plugins install independently (workflow without review-audit), so a sourced
# library is impossible — and a third drifting copy of the LOC rules is exactly
# what #663 was filed to kill.
#
# PROSE FILE-TYPE CLASSIFICATION is shared the same way (`shared:bloat-config`
# and `shared:bloat-spec`, #724). Before it, this lens sized every .md by the
# generic 700/1000 md pair, so an agents/*.md well over its own 250/400 budget
# — flagged HIGH by the audit lens — passed a per-PR review in silence.
# Strictness is a policy dial each lens owns; what a file IS is a fact about its
# path and must not fork. The disposition stays this lens's own: classified
# prose is still growth-graded, so a one-line touch is LOW, never blocking.
#
# Input:  $1 = file containing paths to scan (one per line)
#         $2 = OPTIONAL numstat sidecar: `added<TAB>deleted<TAB>path` rows
#              (`git diff --numstat`). ABSENT => no growth signal, so every
#              over-threshold file is reported at LOW/informational only.
# Output: TSV to stdout: file\tline\tcategory\tevidence\tcertainty
#
# Exit codes:
#   0 = success (zero or more findings)
#   1 = usage error (missing argument) or file list not found
#   2 = required runtime absent (fail loud — never a silent "no findings")
#
# Note: Uses full paths for commands per project shell-scripting conventions.
#
# Runtime: Python 3.11+ primary (sizing.py) with this bash script as the portable
# fallback. The shim below exec's sizing.py when a python3>=3.11 is present
# (identical TSV contract); SIZING_FORCE_BASH=1 forces this bash body.
# See CLAUDE.md § Key conventions (runtime policy).
#
# LC_ALL=C is set for the awk invocation on purpose: sizing.py restricts its
# character classes to ASCII ([A-Za-z0-9_], [ \t]) precisely so both impls agree
# on files containing exotic whitespace or non-ASCII identifiers.
set -euo pipefail

# --- runtime selection: prefer python3>=3.11, else this bash fallback --------
_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "${SIZING_FORCE_BASH:-0}" != "1" ] && [ -f "$_here/sizing.py" ] &&
    command -v python3 >/dev/null 2>&1 &&
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    exec python3 "$_here/sizing.py" "$@"
fi

# Measure mode (#756) — emit one flat metrics row per file instead of findings,
# so the plan lens can reuse this lens's LOC engine rather than carrying a fourth
# hand-copy of the counting rules. See measure_record() in sizing.py for the
# 13-field contract. Opt-in and positional-first, so the default review-lens
# invocation is byte-for-byte the command it always was (AC6).
MEASURE_ONLY=0
if [ "${1:-}" = "--measure" ]; then
    MEASURE_ONLY=1
    shift
fi

FILE_LIST="${1:?Usage: sizing.sh [--measure] <file-list> [numstat-file]}"
NUMSTAT="${2:-}"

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

# --- fail loud when the fallback's own runtime is missing --------------------
# A scanner with no runtime must NOT exit 0 with no findings: a clean "no
# findings" is indistinguishable from "everything is fine" and lets the gate sit
# inert unnoticed (the #538/#571 sentinel discipline). awk is POSIX-mandated, so
# this fires only on a genuinely broken environment — but it fires loudly.
if ! command -v awk >/dev/null 2>&1; then
    echo "Error: ship-issue sizing requires either python3>=3.11 or awk; found neither." >&2
    echo "  Install python3.11+ (preferred), or a POSIX awk (gawk/mawk/nawk)." >&2
    echo "  This scanner refuses to report 'no findings' when it cannot scan." >&2
    exit 2
fi

# Review-lens thresholds — deliberately LOOSER than the audit lens
# (check-decomposition ships 300/500): an audit sweeps a whole repo and can
# afford to nag, a per-PR gate cannot. See check-decomposition/thresholds.yml
# § review_size_thresholds. Defaults identical to sizing.py's _int_env fallbacks.
REVIEW_LOC_WARN="${REVIEW_LOC_WARN:-500}"
REVIEW_LOC_HIGH="${REVIEW_LOC_HIGH:-800}"
REVIEW_GROWTH_MIN_ADDED="${REVIEW_GROWTH_MIN_ADDED:-50}"
REVIEW_COHESIVE_MAX_UNITS="${REVIEW_COHESIVE_MAX_UNITS:-2}"
# Per-language overrides. A 500-line Rust file and a 500-line shell script are
# not the same claim. A language absent here falls through to the pair above.
REVIEW_LOC_WARN_SH="${REVIEW_LOC_WARN_SH:-700}"
REVIEW_LOC_HIGH_SH="${REVIEW_LOC_HIGH_SH:-1000}"
REVIEW_LOC_WARN_MD="${REVIEW_LOC_WARN_MD:-700}"
REVIEW_LOC_HIGH_MD="${REVIEW_LOC_HIGH_MD:-1000}"
REVIEW_LOC_WARN_RS="${REVIEW_LOC_WARN_RS:-400}"
REVIEW_LOC_HIGH_RS="${REVIEW_LOC_HIGH_RS:-700}"
REVIEW_LOC_WARN_GO="${REVIEW_LOC_WARN_GO:-400}"
REVIEW_LOC_HIGH_GO="${REVIEW_LOC_HIGH_GO:-700}"
# Swift joins rs/go by decision, not omission (#728) — see PER_LANG_THRESHOLDS
# in sizing.py for the rationale.
REVIEW_LOC_WARN_SWIFT="${REVIEW_LOC_WARN_SWIFT:-400}"
REVIEW_LOC_HIGH_SWIFT="${REVIEW_LOC_HIGH_SWIFT:-700}"

# >>> shared:bloat-config (kept in sync with check-decomposition/patterns.sh by tests/validate-shared-scanner-sync.sh)
# Bloat table — migrated from check-ai-config with its variable names intact so
# an operator's existing overrides keep working after the move.
#
# SHARED WITH THE REVIEW LENS (#724). Both lenses apply these numbers verbatim;
# there is no review-lens prose override. The review lens is looser than the
# audit lens for CODE, where thresholds count production LOC and a per-PR gate
# that nags gets turned off — but that argument does not transfer here. These
# budgets count TOTAL lines because the files load WHOLE into context, and that
# cost does not depend on which lens is looking. The review lens stays
# survivable through its growth disposition instead (sizing.sh's awk END).
CLAUDE_MD_WARN="${CLAUDE_MD_WARN:-400}"
CLAUDE_MD_HIGH="${CLAUDE_MD_HIGH:-600}"
SKILL_WARN="${SKILL_WARN:-300}"
SKILL_HIGH="${SKILL_HIGH:-500}"
AGENT_WARN="${AGENT_WARN:-250}"
AGENT_HIGH="${AGENT_HIGH:-400}"
DOC_WARN="${DOC_WARN:-500}"
DOC_HIGH="${DOC_HIGH:-800}"
# Skill companion prose (#589) — the reference files a SKILL.md loads on demand.
# Before this arm they matched nothing and fell through to DECOMP_LOC_*, the code
# thresholds; same defect #700 fixed for the memory bundle.
COMPANION_WARN="${COMPANION_WARN:-400}"
COMPANION_HIGH="${COMPANION_HIGH:-650}"
# Memory-bundle budgets (#700) — index is a READ limit, concept is the cost of
# one recalled fact. Before #700 a bundle file matched no bloat arm and fell
# through to DECOMP_LOC_*, the code thresholds.
MEMORY_INDEX_WARN="${MEMORY_INDEX_WARN:-150}"
MEMORY_INDEX_HIGH="${MEMORY_INDEX_HIGH:-250}"
MEMORY_CONCEPT_WARN="${MEMORY_CONCEPT_WARN:-200}"
MEMORY_CONCEPT_HIGH="${MEMORY_CONCEPT_HIGH:-350}"

# Bundle root — configurable, EMPTY disables memory classification entirely
# (no bundle configured -> no findings, no error). Normalized so `.claude/memory`,
# `./.claude/memory` and `.claude/memory/` all decide alike; an unnormalized
# root would miss the glob, fall back to the code thresholds, and still exit 0.
# Mirrors _bundle_root() in patterns.py.
MEMORY_BUNDLE_ROOT="${MEMORY_BUNDLE_ROOT-.claude/memory}"
while :; do
    case "$MEMORY_BUNDLE_ROOT" in
        ./*) MEMORY_BUNDLE_ROOT="${MEMORY_BUNDLE_ROOT#./}" ;;
        */) MEMORY_BUNDLE_ROOT="${MEMORY_BUNDLE_ROOT%/}" ;;
        *) break ;;
    esac
done
# <<< shared:bloat-config

# added_for PATH — added-line count for PATH from the numstat sidecar, or 0.
# Binary files render as `-` in numstat and are skipped rather than crashing.
#
# RENAME-AWARE (mirrors numstat_path() in sizing.py). git does not print a plain
# path for a renamed file; it prints the rename in one of two shapes, and neither
# matches what `git diff --name-only` gives the caller:
#
#     old.py => new.py          (whole path changed)
#     a/{x => y}/f.py           (one path segment changed)
#
# An exact `$3 == want` match therefore misses every renamed file, its added
# count silently reads 0, and it can never be reported as crossing a threshold
# no matter how much the diff added — the one case the size lens most wants to
# see. Each row's path field is normalized to its POST-rename form before the
# comparison.
added_for() {
    [ -n "$NUMSTAT" ] && [ -f "$NUMSTAT" ] || {
        echo 0
        return 0
    }
    LC_ALL=C command awk -F'\t' -v want="$1" '
        function post_rename(f,   ob, cb, inner, arrow, after) {
            if (index(f, "=>") == 0) return f
            ob = index(f, "{")
            if (ob > 0) {
                cb = index(f, "}")
                if (cb > ob) {
                    inner = substr(f, ob + 1, cb - ob - 1)
                    arrow = index(inner, "=>")
                    after = (arrow > 0) ? substr(inner, arrow + 2) : inner
                    gsub(/^[ \t]+|[ \t]+$/, "", after)
                    f = substr(f, 1, ob - 1) after substr(f, cb + 1)
                    gsub(/\/\//, "/", f)
                    return f
                }
            }
            arrow = index(f, "=>")
            after = substr(f, arrow + 2)
            gsub(/^[ \t]+|[ \t]+$/, "", after)
            return after
        }
        NF >= 3 && $1 ~ /^[0-9]+$/ && post_rename($3) == want { print $1; found = 1; exit }
        END { if (!found) print 0 }
    ' "$NUMSTAT"
}

HAVE_GROWTH=0
if [ -n "$NUMSTAT" ] && [ -f "$NUMSTAT" ] &&
    LC_ALL=C command awk -F'\t' 'NF >= 3 && $1 ~ /^[0-9]+$/ { found = 1; exit } END { exit !found }' "$NUMSTAT"; then
    HAVE_GROWTH=1
fi

while IFS= read -r file; do
    [ -n "$file" ] || continue
    # MEASURE MODE sizes a missing path as an EMPTY file (#1279) -- mirrors
    # main() in sizing.py. A planned NEW file does not exist yet; skipping it
    # dropped the planner's estimate, so an oversized new file passed the plan
    # lens clean. Review mode keeps the skip: there a missing path is a deleted
    # file. `src` is what awk reads; `path` (the -v) stays the listed name.
    # MISSING means "does not exist" (`-e`), the predicate plan-lens uses for
    # "new file"; an existing non-regular path (a directory) is skipped as before.
    src="$file"
    if [ -e "$file" ]; then
        [ -f "$file" ] || continue
    else
        [ "$MEASURE_ONLY" = "1" ] || continue
        src=/dev/null
    fi

    # Skip non-source files (lock files before generic extensions). Markdown is
    # deliberately NOT skipped — prose is this repo's largest surface (#589).
    case "$file" in
        *.lock | *lock.json | *go.sum) continue ;;
        *.txt | *.json | *.yaml | *.yml | *.toml | *.ini | *.cfg | *.conf) continue ;;
    esac

    # Language key from the extension — mirrors EXT_LANG in sizing.py. An
    # unrecognized extension yields "" (metrics only, no segmenter).
    #
    # CASE-INSENSITIVE, matching sizing.py's `.lower()` before the EXT_LANG
    # lookup (#754). A literal `case` here made `Upper.PY` no-language under
    # bash and py under python, which in THIS lens is confidently wrong rather
    # than merely silent: the shape row degraded to the generic "extract a
    # cohesive unit into a sibling module" where python named the py package
    # split. Same rule as is_decl_file below (#726) — the same target must
    # decide alike in every spelling.
    #
    # Bracket classes, not a lowercased copy of $file: this runs PER FILE inside
    # the read loop, so `tr` would fork per iteration, and `${file,,}` is bash 4
    # (this tree targets macOS's stock bash 3.2).
    # >>> shared:lang-table (kept in sync with check-decomposition/patterns.sh by tests/validate-shared-scanner-sync.sh)
    lang=""
    case "$file" in
        *.[Pp][Yy]) lang="py" ;;
        *.[Jj][Ss] | *.[Jj][Ss][Xx] | *.[Mm][Jj][Ss] | *.[Cc][Jj][Ss]) lang="js" ;;
        *.[Tt][Ss] | *.[Tt][Ss][Xx]) lang="ts" ;;
        *.[Rr][Ss]) lang="rs" ;;
        *.[Gg][Oo]) lang="go" ;;
        *.[Ss][Hh] | *.[Bb][Aa][Ss][Hh]) lang="sh" ;;
        *.[Mm][Dd] | *.[Mm][Aa][Rr][Kk][Dd][Oo][Ww][Nn]) lang="md" ;;
        *.[Ss][Ww][Ii][Ff][Tt]) lang="swift" ;;
    esac
    # <<< shared:lang-table

    # Per-language threshold selection, mirroring PER_LANG_THRESHOLDS.
    loc_warn=$REVIEW_LOC_WARN
    loc_high=$REVIEW_LOC_HIGH
    case "$lang" in
        sh)
            loc_warn=$REVIEW_LOC_WARN_SH
            loc_high=$REVIEW_LOC_HIGH_SH
            ;;
        md)
            loc_warn=$REVIEW_LOC_WARN_MD
            loc_high=$REVIEW_LOC_HIGH_MD
            ;;
        rs)
            loc_warn=$REVIEW_LOC_WARN_RS
            loc_high=$REVIEW_LOC_HIGH_RS
            ;;
        go)
            loc_warn=$REVIEW_LOC_WARN_GO
            loc_high=$REVIEW_LOC_HIGH_GO
            ;;
        swift)
            loc_warn=$REVIEW_LOC_WARN_SWIFT
            loc_high=$REVIEW_LOC_HIGH_SWIFT
            ;;
    esac

    # >>> shared:bloat-spec (kept in sync with check-decomposition/patterns.sh by tests/validate-shared-scanner-sync.sh)
    # PROSE FILE-TYPE CLASSIFICATION — shared by BOTH lenses (#724). What a
    # markdown file IS is a fact about its PATH, and a fact must not fork.
    # Strictness is a policy dial each lens owns; classification is not.
    #
    # Memory-bundle classification (#700) — mirrors bundle_kind() in
    # patterns.py. Only *.md under the root is bundle prose; a .sh or .py in a
    # bundle is code and keeps the code thresholds. Computed BEFORE the bloat
    # case below because the bundle arm is first in the chain.
    b_kind=""
    if [ -n "$MEMORY_BUNDLE_ROOT" ]; then
        case "$file" in
            "$MEMORY_BUNDLE_ROOT"/*.md | */"$MEMORY_BUNDLE_ROOT"/*.md)
                case "${file##*/}" in
                    MEMORY.md | index.md | index-*) b_kind="index" ;;
                    *) b_kind="concept" ;;
                esac
                ;;
        esac
    fi

    # Bloat spec — mirrors bloat_spec() in patterns.py, in the same order (the
    # first matching arm wins, so */agents/*.md never reaches the docs arm, and
    # the memory-bundle arm above pre-empts all four).
    b_warn=0
    b_high=0
    b_type=""
    b_cat=""
    case "$b_kind" in
        index)
            b_warn=$MEMORY_INDEX_WARN
            b_high=$MEMORY_INDEX_HIGH
            b_type="memory index"
            b_cat="ai-file-bloat"
            ;;
        concept)
            b_warn=$MEMORY_CONCEPT_WARN
            b_high=$MEMORY_CONCEPT_HIGH
            b_type="memory concept"
            b_cat="ai-file-bloat"
            ;;
    esac
    [ -n "$b_kind" ] || case "$file" in
        */CLAUDE.md | */AGENTS.md)
            b_warn=$CLAUDE_MD_WARN
            b_high=$CLAUDE_MD_HIGH
            b_type="CLAUDE.md"
            b_cat="ai-file-bloat"
            ;;
        */skills/*/SKILL.md)
            b_warn=$SKILL_WARN
            b_high=$SKILL_HIGH
            b_type="skill definition"
            b_cat="ai-file-bloat"
            ;;
        */agents/*/*.md | */agents/*.md)
            b_warn=$AGENT_WARN
            b_high=$AGENT_HIGH
            b_type="agent definition"
            b_cat="ai-file-bloat"
            ;;
        # Skill COMPANION prose (#589). MUST stay below the */skills/*/SKILL.md
        # arm above, which is the narrower pattern: `case` takes the FIRST match,
        # so hoisting this would swallow every SKILL.md into the looser budget.
        */skills/*/*.md)
            b_warn=$COMPANION_WARN
            b_high=$COMPANION_HIGH
            b_type="skill companion"
            b_cat="ai-file-bloat"
            ;;
        */docs/*.md)
            b_warn=$DOC_WARN
            b_high=$DOC_HIGH
            b_type="documentation"
            b_cat="doc-file-bloat"
            ;;
    esac
    # <<< shared:bloat-spec

    added=$(added_for "$file")

    LC_ALL=C command awk \
        -v path="$file" -v lang="$lang" \
        -v loc_warn="$loc_warn" -v loc_high="$loc_high" \
        -v added="$added" -v have_growth="$HAVE_GROWTH" \
        -v min_added="$REVIEW_GROWTH_MIN_ADDED" \
        -v cohesive_max="$REVIEW_COHESIVE_MAX_UNITS" \
        -v b_warn="$b_warn" -v b_high="$b_high" \
        -v b_type="$b_type" -v b_cat="$b_cat" \
        -v b_kind="$b_kind" -v b_root="$MEMORY_BUNDLE_ROOT" \
        -v measure_only="$MEASURE_ONLY" '
    # >>> shared:loc-helpers-awk (kept in sync with check-decomposition/patterns.sh by tests/validate-shared-scanner-sync.sh)
    # md_slug: heading text -> identifier-shaped slug, so family_prefix applies
    # unchanged. Mirrors md_slug() in patterns.py.
    function md_slug(text,   i, ch, out, prev_us, n) {
        sub(/[ \t]+$/, "", text)
        text = tolower(text)
        n = length(text); out = ""; prev_us = 0
        for (i = 1; i <= n; i++) {
            ch = substr(text, i, 1)
            if (ch ~ /[a-z0-9]/) { out = out ch; prev_us = 0 }
            else if (!prev_us)   { out = out "_"; prev_us = 1 }
        }
        sub(/^_+/, "", out); sub(/_+$/, "", out)
        return out
    }
    # >>> shared:unit-segmenters-awk (kept in sync with ship-issue/split-verify.sh by tests/validate-shared-scanner-sync.sh)
    # args_end: length of the parenthesized argument list S opens with, or 0 when it
    # does not close on this line. The awk half of args_end() in the .py primaries.
    function args_end(s,   at, depth, tok, closer, n) {
        at = 0; depth = 0
        while (match(s, /#+"|\/\*|"([^"\\]|\\.)*"|[()"]/)) {
            tok = substr(s, RSTART, RLENGTH)
            at += RSTART + RLENGTH - 1
            s = substr(s, RSTART + RLENGTH)
            if (tok == "\"") return 0
            if (tok == "/*" || substr(tok, 1, 1) == "#") {
                closer = (tok == "/*") ? "*/" : "\"" substr(tok, 1, length(tok) - 1)
                n = index(s, closer)
                if (!n) return 0
                at += n + length(closer) - 1
                s = substr(s, n + length(closer))
            }
            else if (tok == "(") depth++
            else if (tok == ")" && --depth == 0) return at
        }
        return 0
    }
    # bare_attributes: LINE with the arguments of its leading Swift attributes
    # dropped (#1587). The awk half of bare_attributes() in the .py primaries,
    # which carries the reasoning. Every function below that matches a Swift
    # attribute calls it, so no caller has to.
    function bare_attributes(line, lang,   out, tok, n) {
        if (lang != "swift" || !index(line, "@")) return line
        out = ""
        while (match(line, /^[ \t]*@?[A-Za-z_][A-Za-z0-9_.]*/)) {
            tok = substr(line, 1, RLENGTH)
            out = out tok
            line = substr(line, RLENGTH + 1)
            if (!index(tok, "@") || substr(line, 1, 1) != "(") continue
            n = args_end(line)
            if (!n) break
            out = out " "
            line = substr(line, n + 1)
        }
        return out line
    }
    # fold_line: line number I as a segmenter should read it. Where an item starts
    # on the line that closes a multi-line attribute, that line reads as if the
    # attribute had been written on one line (#1612), and fold_done is set. It is
    # STREAMING and only fold_lines() calls it. The open attribute is held in
    # fold_from (the line it opened on), fold_head, fold_mark, fold_depth, fold_col
    # (the column its line starts at) and fold_close, where a backslash stands for
    # the end of a string with escapes.
    # Read content (blank and comment counts) from the original line.
    function fold_line(line, lang, i,   rest, tok, text, n, k, was_open, opener, col) {
        fold_done = 0
        if (lang != "rs" && lang != "swift") return line
        opener = (lang == "swift") ? "@" : "#["
        col = match(line, /[^ \t]/)
        if (fold_close == "" && col <= fold_col && index(substr(line, col), opener) == 1) fold_depth = 0
        if (fold_depth && line !~ /^[ \t]/ && is_unit_header(line, lang)) fold_depth = 0
        if (!fold_depth) {
            if (!index(line, opener)) return line
            fold_head = ""; fold_close = ""; fold_col = col; fold_from = i
        }
        was_open = fold_depth
        rest = line
        while (1) {
            if (fold_close != "") {
                if (fold_close == "\\") n = match(rest, /^([^"\\]|\\.)*"/) ? RLENGTH : 0
                else {
                    n = index(rest, fold_close)
                    if (n) n += length(fold_close) - 1
                }
                if (!n) break
                rest = substr(rest, n + 1)
                fold_close = ""
            } else if (fold_depth) {
                n = match(rest, /"""|"|\/\/|\/\*|[][()]|\047\\?[][()"]\047/)
                tok = n ? substr(rest, n, RLENGTH) : ""
                if (tok ~ /^"/) {
                    # The r and # that lead a raw string are part of its token.
                    # Read back from the quote: a pattern that starts with the
                    # run of # takes quadratic time on a long one.
                    k = n
                    while (k > 1 && substr(rest, k - 1, 1) == "#") k--
                    if (k > 1 && substr(rest, k - 1, 1) == "r") k--
                    if (k < n) { tok = substr(rest, k, n - k + 1); n = k }
                }
                text = n ? substr(rest, 1, n - 1) : rest
                gsub(/[ \t\r]+/, "", text)
                fold_head = fold_head text
                if (!n || tok == "//") break
                rest = substr(rest, n + length(tok))
                if (tok ~ /^\047/) continue
                if (tok == "/*") fold_close = "*/"
                else if (tok == "\"\"\"") fold_close = tok
                else if (tok == "\"") fold_close = "\\"
                else if (tok ~ /"$/) { gsub(/[r"]/, "", tok); fold_close = "\"" tok }
                else if (tok == "(" || tok == "[") {
                    fold_depth++
                    if (tok == "(") fold_head = fold_head tok
                } else {
                    fold_depth--
                    if (tok == ")" || !fold_depth) fold_head = fold_head tok
                    fold_mark = length(fold_head)
                }
            } else if (fold_head != "" && match(rest, /^[ \t]*\/\*/) && (n = index(substr(rest, RLENGTH + 1), "*/"))) {
                # A block comment between two attributes, or before the item.
                rest = substr(rest, RLENGTH + n + 2)
            } else {
                if (lang == "rs") n = match(rest, /^[ \t]*#\[/)
                else n = match(rest, /^[ \t]*@?[A-Za-z_][A-Za-z0-9_.]*\(?/)
                if (!n) break
                tok = substr(rest, 1, RLENGTH)
                if (tok ~ /[[(]$/) {
                    if (lang == "swift" && !index(tok, "@")) break
                    fold_depth = 1
                }
                fold_head = fold_head tok
                rest = substr(rest, length(tok) + 1)
            }
        }
        if (!was_open || fold_depth) return line
        tok = substr(fold_head rest, fold_mark + 1)
        sub(/^[ \t\r]+/, "", tok)
        if (tok == "" || tok ~ /^\/[\/*]/) return line
        fold_done = 1
        return fold_head rest
    }
    # fold_lines: fill V[1..N] with the lines L[1..N] as a segmenter should read
    # them. The awk half of read_attributes() in the .py primaries, which carries
    # the reasoning. fold_open[i] is the line on which the attributes closed by the
    # folded line i opened, and is unset for every other line.
    function fold_lines(L, V, n, lang,   i, k) {
        fold_depth = 0; fold_col = 0; fold_from = 0
        fold_head = ""; fold_close = ""
        split("", fold_open)
        for (i = 1; i <= n; i++) {
            V[i] = fold_line(L[i], lang, i)
            if (!fold_done) continue
            fold_open[i] = fold_from
            for (k = fold_from + 1; k < i; k++) if (V[k] !~ /^[ \t]/) V[k] = " " V[k]
        }
    }
    function is_unit_header(line, lang) {
        line = bare_attributes(line, lang)
        if (lang == "py") return line ~ /^(async[ \t]+)?(def|class)[ \t]+[A-Za-z_][A-Za-z0-9_]*/
        if (lang == "js") return line ~ /^((export[ \t]+)?(default[ \t]+)?(async[ \t]+)?(function|class|const|let|var)[ \t]+[A-Za-z_$][A-Za-z0-9_$]*|(describe|it|test|suite|context)[ \t]*\([ \t]*["\047`][A-Za-z_$][A-Za-z0-9_$]*)/
        if (lang == "ts") return line ~ /^((export[ \t]+)?(default[ \t]+)?(declare[ \t]+)?(async[ \t]+)?(const[ \t]+enum|abstract[ \t]+class|function|class|const|let|var|interface|type|enum|namespace|module)[ \t]+[A-Za-z_$][A-Za-z0-9_$]*|(describe|it|test|suite|context)[ \t]*\([ \t]*["\047`][A-Za-z_$][A-Za-z0-9_$]*)/
        if (lang == "rs") return line ~ /^(#\[([^\]"]|"([^"\\]|\\.)*")*\][ \t]*)*((pub(\([a-z:_ ]+\))?|default|async|unsafe|const|extern([ \t]+"[^"]*")?)[ \t]+)*(macro_rules![ \t]+[A-Za-z_][A-Za-z0-9_]*|impl(<([^<>]|<([^<>]|<[^<>]*>)*>)*>)?[ \t]+([^ \t].*[ \t]for[ \t]+)?(&[ \t]*)?([\047][A-Za-z_][A-Za-z0-9_]*[ \t]+)?(mut[ \t]+)?(dyn[ \t]+)?([A-Za-z_][A-Za-z0-9_]*::)*[A-Za-z_][A-Za-z0-9_]*|extern[ \t]+crate[ \t]+[A-Za-z_][A-Za-z0-9_]*|(fn|struct|enum|trait|mod|type|static|const|union)[ \t]+[A-Za-z_][A-Za-z0-9_]*)/
        if (lang == "go") return line ~ /^func[ \t]*\([ \t]*([A-Za-z_][A-Za-z0-9_]*[ \t]+)?\*?[ \t]*[A-Za-z_][A-Za-z0-9_]*(\[[^\]]*\])?[ \t]*\)[ \t]*[A-Za-z_][A-Za-z0-9_]*/ || line ~ /^(func|type|var|const)[ \t]+[A-Za-z_][A-Za-z0-9_]*/ || line ~ /^(var|const|type)[ \t]*\(/
        if (lang == "swift") return line ~ /^((public|private|internal|fileprivate|open|final|static|class|override|indirect|@[A-Za-z_][A-Za-z0-9_.]*)[ \t]+)*(func|class|struct|enum|protocol|extension|actor|typealias)[ \t]+[A-Za-z_][A-Za-z0-9_]*/
        if (lang == "sh") return line ~ /^(function[ \t]+)?[A-Za-z_][A-Za-z0-9_]*[ \t]*\([ \t]*\)/ || line ~ /^function[ \t]+[A-Za-z_][A-Za-z0-9_]*/
        return 0
    }
    # unit_name: the captured identifier. POSIX awk has no capture groups, so the
    # keyword prefix is stripped and the leading identifier read off directly —
    # equivalent to patterns.py group(1) for every arm above.
    function unit_name(line, lang,   s, r, recv) {
        s = bare_attributes(line, lang)
        if (lang == "py") { sub(/^(async[ \t]+)?(def|class)[ \t]+/, "", s) }
        else if (lang == "js") { if (s ~ /^(describe|it|test|suite|context)[ \t]*\(/) sub(/^(describe|it|test|suite|context)[ \t]*\([ \t]*["\047`]/, "", s); else sub(/^(export[ \t]+)?(default[ \t]+)?(async[ \t]+)?(function|class|const|let|var)[ \t]+/, "", s) }
        else if (lang == "ts") { if (s ~ /^(describe|it|test|suite|context)[ \t]*\(/) sub(/^(describe|it|test|suite|context)[ \t]*\([ \t]*["\047`]/, "", s); else sub(/^(export[ \t]+)?(default[ \t]+)?(declare[ \t]+)?(async[ \t]+)?(const[ \t]+enum|abstract[ \t]+class|function|class|const|let|var|interface|type|enum|namespace|module)[ \t]+/, "", s) }
        else if (lang == "rs") {
            # Strip modifiers, then the item keyword. `impl` additionally drops
            # its generics, an optional `Trait for`, and a leading `&`, so the
            # captured identifier is the TYPE — mirroring the impl arm of
            # UNIT_RE["rs"] in patterns.py (#727).
            #
            # `extern crate` is stripped BEFORE the modifier pass: that pass
            # would otherwise consume the `extern` as a modifier and leave
            # `crate foo`, whose leading identifier reads as `crate` rather
            # than the crate name.
            #
            # Attributes sharing the header line go first of all (#1511).
            sub(/^(#\[([^\]"]|"([^"\\]|\\.)*")*\][ \t]*)+/, "", s)
            sub(/^(pub(\([a-z:_ ]+\))?[ \t]+)?extern[ \t]+crate[ \t]+/, "", s)
            sub(/^((pub(\([a-z:_ ]+\))?|default|async|unsafe|const|extern([ \t]+"[^"]*")?)[ \t]+)*/, "", s)
            if (s ~ /^macro_rules![ \t]+/) { sub(/^macro_rules![ \t]+/, "", s) }
            else if (s ~ /^impl/) {
                sub(/^impl(<([^<>]|<([^<>]|<[^<>]*>)*>)*>)?[ \t]+/, "", s)
                sub(/^[^ \t].*[ \t]for[ \t]+/, "", s)
                sub(/^&[ \t]*/, "", s)
                # Borrow markers before the type: a lifetime (\047 is an
                # apostrophe — a literal one would end this single-quoted awk
                # program) and/or `mut`. Without these, `for &mut Foo` yields
                # the keyword `mut` as the unit name.
                sub(/^[\047][A-Za-z_][A-Za-z0-9_]*[ \t]+/, "", s)
                sub(/^mut[ \t]+/, "", s)
                sub(/^dyn[ \t]+/, "", s)
                # Path prefix: capture the LAST segment, so crate::bar::Baz
                # clusters with an unqualified Baz rather than under `crate`.
                sub(/^([A-Za-z_][A-Za-z0-9_]*::)+/, "", s)
            }
            else { sub(/^(fn|struct|enum|trait|mod|type|static|const|union)[ \t]+/, "", s) }
        }
        else if (lang == "go") {
            # A METHOD is named Receiver_Method (#727). awk has no capture
            # groups, so the receiver type is read off the parenthesized clause
            # and re-joined to the method name by hand — the same string
            # patterns.py builds by joining its two groups.
            if (s ~ /^func[ \t]*\(/) {
                r = s
                sub(/^func[ \t]*\([ \t]*/, "", r)
                sub(/^[A-Za-z_][A-Za-z0-9_]*[ \t]+/, "", r)   # binder, if named
                sub(/^\*[ \t]*/, "", r)                        # pointer receiver
                if (!match(r, /^[A-Za-z_][A-Za-z0-9_]*/)) return ""
                recv = substr(r, 1, RLENGTH)
                r = substr(r, RLENGTH + 1)
                sub(/^\[[^\]]*\]/, "", r)                      # generic params
                sub(/^[ \t]*\)[ \t]*/, "", r)
                if (!match(r, /^[A-Za-z_][A-Za-z0-9_]*/)) return ""
                return recv "_" substr(r, 1, RLENGTH)
            }
            # A GROUPED declaration is named for its keyword.
            if (match(s, /^(var|const|type)[ \t]*\(/)) {
                match(s, /^(var|const|type)/)
                return substr(s, 1, RLENGTH)
            }
            sub(/^(func|type|var|const)[ \t]+/, "", s)
        }
        # swift: `class` appears in BOTH the modifier group and the keyword
        # alternation (`class func` is a type method; `class Foo` is a type).
        # POSIX awk ERE is leftmost-LONGEST over the whole match, and only one
        # parse of each valid spelling reaches a trailing identifier, so the two
        # resolve without an ordering hack. A malformed spelling that captures a
        # KEYWORD as the name is rejected by is_reserved_name below.
        else if (lang == "swift") { sub(/^((public|private|internal|fileprivate|open|final|static|class|override|indirect|@[A-Za-z_][A-Za-z0-9_.]*)[ \t]+)*(func|class|struct|enum|protocol|extension|actor|typealias)[ \t]+/, "", s) }
        else if (lang == "sh") { sub(/^function[ \t]+/, "", s); sub(/[ \t]*\(.*$/, "", s) }
        if (match(s, /^[A-Za-z_$][A-Za-z0-9_$]*/)) return substr(s, 1, RLENGTH)
        return ""
    }
    # is_reserved_name: NM is a keyword that must never be accepted as a unit
    # name. The awk half of RESERVED_UNIT_NAME in the .py primaries (#728).
    #
    # Swift `class` sits in BOTH the modifier group and the keyword alternation,
    # so `open class override Foo` parses `class` as the keyword and yields
    # `override` as the name — which would become a seam family and a
    # god-module concern in human-read evidence. A post-match filter rather than
    # a negative lookahead because POSIX awk ERE has NO lookahead: a
    # Python-only construct there would make the two impls disagree on exactly
    # these lines. A fixed-string membership test transcribes verbatim.
    function is_reserved_name(nm, lang) {
        if (lang != "swift") return 0
        return index(" public private internal fileprivate open final static class override indirect func struct enum protocol extension actor typealias associatedtype ", " " nm " ") > 0
    }
    function is_test_header(line, lang) {
        line = bare_attributes(line, lang)
        if (lang == "py") return line ~ /^(async[ \t]+)?def[ \t]+test_/ || line ~ /^class[ \t]+Test/
        if (lang == "js" || lang == "ts") return line ~ /^[ \t]*(describe|it|test)[ \t]*\(/
        if (lang == "go") return line ~ /^func[ \t]+(Test|Benchmark|Fuzz|Example)([A-Z_]|[ \t]*\()/ || line ~ /^func[ \t]*\([^)]*\)[ \t]*(Test|Benchmark|Fuzz|Example)([A-Z_]|[ \t]*\()/
        if (lang == "swift") return line ~ /^((public|private|internal|fileprivate|open|final|static|class|override|indirect|@[A-Za-z_][A-Za-z0-9_.]*)[ \t]+)*(func[ \t]+test|class[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*:[^{]*XCTestCase)/
        if (lang == "sh") return line ~ /^(function[ \t]+)?test_[A-Za-z0-9_]*[ \t]*\([ \t]*\)/
        return 0
    }
    # is_attr_test: an ATTRIBUTE line marking the NEXT unit as test code —
    # Rust #[test]/#[cfg(test)], swift-testing @Test. The awk half of
    # ATTR_TEST_RE in the .py primaries (#728), replacing what was a hardcoded
    # `lang == "rs"` test inline in the segmenter loop.
    #
    # `@Test\b` has no POSIX ERE spelling (no \b), so the boundary is written
    # explicitly as "not an identifier character" — with an end-of-string
    # alternative, since a bare `@Test` line has nothing after it. Other
    # attributes may precede the test one on its line (#1511).
    function is_attr_test(line, lang) {
        line = bare_attributes(line, lang)
        if (lang == "rs") return line ~ /^[ \t]*(#\[([^\]"]|"([^"\\]|\\.)*")*\][ \t]*)*#\[(cfg\(test\)|test)\]/
        if (lang == "swift") return line ~ /^[ \t]*(@[A-Za-z_][A-Za-z0-9_.]*[ \t]+)*@Test([^A-Za-z0-9_]|$)/
        return 0
    }
    # is_attr_item: an attribute sharing its LINE with the item it marks
    # (#1511), so it is spent there. The awk half of ATTR_ITEM_RE.
    function is_attr_item(line, lang) {
        line = bare_attributes(line, lang)
        if (lang == "rs") return line ~ /^(#\[([^\]"]|"([^"\\]|\\.)*")*\][ \t]*)+[A-Za-z_:]/
        if (lang == "swift") return line ~ /^(@[A-Za-z_][A-Za-z0-9_.]*[ \t]+)+[A-Za-z_]/
        return 0
    }
    # attr_pending: whether a test attribute is waiting to mark a unit once LINE
    # is read. The awk half of attr_pending() in the .py primaries, which
    # carries the reasoning: only a column-zero attribute sets the flag (#727),
    # and any column-zero item that is not a unit header clears it (#1511). On a
    # header the caller consumes the flag. EVERY segmenter loop must call this
    # on every column-zero line, or two loops disagree about what is a test.
    function attr_pending(line, lang, is_hdr, cur) {
        if ((lang != "rs" && lang != "swift") || line ~ /^[ \t]/) return cur
        if (!is_hdr && is_attr_item(line, lang)) return 0
        if (is_attr_test(line, lang)) return 1
        return cur && (is_hdr || line ~ /^([\])}#@\r]|\/\/|\/?\*|$)/)
    }
    # code_text: S without its comments, strings and char literals. The awk half of
    # NON_CODE_RE in the .py primaries: one left-to-right pass, so whichever
    # starts first owns the text inside it, and one left open runs to the end of
    # the line. A lone quote mark is a lifetime and stays.
    function code_text(s,    out, tok, n, tail) {
        out = ""
        while (match(s, /\/\/|\/\*|r#*"|"|\047/)) {
            tok = substr(s, RSTART, RLENGTH)
            out = out substr(s, 1, RSTART - 1)
            s = substr(s, RSTART)
            if (tok == "//") return out
            if (tok == "\"") {
                if (!match(s, /^"([^"\\]|\\.)*"/)) return out
                s = substr(s, RLENGTH + 1)
            } else if (tok == "\047") {
                if (!match(s, /^\047(\\.[^\047]*|[^\047\\]|[^ -~]+)\047/)) {
                    out = out tok
                    RLENGTH = 1
                }
                s = substr(s, RLENGTH + 1)
            } else {
                tail = (tok == "/*") ? "*/" : "\"" substr(tok, 2, length(tok) - 2)
                s = substr(s, length(tok) + 1)
                n = index(s, tail)
                if (!n) return out
                s = substr(s, n + length(tail))
            }
        }
        return out s
    }
    # marked_block_end: last line of the block a marked non-unit item at line
    # ITEM opens, or 0. The awk half of marked_block_end() in the .py primaries:
    # a test attribute over a block macro marks that block and nothing after it
    # (#1511), up to the first column-zero closer at or before LIMIT.
    function marked_block_end(src, item, limit,    n) {
        if (code_text(src[item]) !~ /[[({][ \t\r]*$/) return 0
        for (n = item + 1; n <= limit; n++) if (src[n] ~ /^[\])}]/) return n
        return 0
    }
    function is_comment(line, lang) {
        if (lang == "py" || lang == "sh") return line ~ /^[ \t]*#/
        if (lang == "js" || lang == "ts" || lang == "rs" || lang == "go" || lang == "swift") return line ~ /^[ \t]*(\/\/|\/\*|\*)/
        return 0
    }
    # is_test_file: a file whose TESTS ARE ITS CONTENT, by PATH convention alone
    # (#851). The awk half of is_test_file() in the .py primaries.
    #
    # NOT is_test_header above: that classifies a UNIT by its content, this
    # classifies a FILE by its path, and only the second decides whether the
    # classification SUBTRACTS from production LOC. In a separate-file ecosystem
    # (*.test.ts, test_*.py, *_test.go, tests/**) a test files test code IS its
    # production content, so subtracting it scored the file near zero and it
    # never appeared. The same-file conventions (rs cfg-test, py __name__, sh
    # banner) key off CONTENT and are untouched.
    #
    # Segment-anchored, so contest.py / latest.js / attestation.go are NOT
    # matched while tests/helper.py IS. Directory arms cross a slash on purpose;
    # the name arms are matched against the BASENAME so they cannot — without
    # that split a DIRECTORY named test_helpers/ would make real source under it
    # read as test code (#568).
    #
    # NB: no apostrophes in this region — the awk program is a single-quoted
    # shell string, so one would end it.
    function is_test_file(p,   base, i, seg, segs, n) {
        n = split("tests test __tests__ spec __pycache__", segs, " ")
        for (i = 1; i <= n; i++) {
            seg = segs[i]
            if (index(p, seg "/") == 1) return 1
            if (index(p, "/" seg "/") > 0) return 1
        }
        base = p
        sub(/^.*\//, "", base)
        if (base ~ /^test_[^\/]*\.[^\/]*$/) return 1
        if (base ~ /(_test|_spec|\.test|\.spec)\.[^\/]*$/) return 1
        return 0
    }
    # <<< shared:unit-segmenters-awk
    function nest_unit(lang) {
        if (lang == "js" || lang == "ts" || lang == "md") return 2
        return 4
    }
    # is_decl_file: a TypeScript DECLARATION file (*.d.ts), type-level by
    # construction with no runtime units to extract (#726). Mirrors
    # is_decl_file() in patterns.py, including the case-insensitive match, so
    # Foo.D.TS classifies the same as foo.d.ts.
    #
    # NOT a skip: a skipped .d.ts would be indistinguishable from an unscanned
    # one. It is measured and sized as usual and only its SEAM is suppressed, so
    # it falls through to the reasoned decline.
    function is_decl_file(p) {
        return tolower(p) ~ /\.d\.ts$/
    }
    function unit_noun(lang) {
        if (lang == "py") return "def"
        if (lang == "js") return "function"
        if (lang == "ts") return "declaration"
        if (lang == "rs") return "fn"
        if (lang == "go") return "func"
        if (lang == "sh") return "function"
        if (lang == "md") return "section"
        if (lang == "swift") return "declaration"
        return "unit"
    }
    # <<< shared:loc-helpers-awk

    # >>> shared:split-shape-awk (kept in sync with check-decomposition/patterns.sh by tests/validate-shared-scanner-sync.sh)
    # Language-shaped split guidance, shared by BOTH lenses (#725). This is the
    # awk-fallback half of SPLIT_SHAPE / split_shape() in the .py primaries.
    #
    # NB: no apostrophes anywhere in this region. The whole awk program is a
    # single-quoted shell string, so one would end it and the next line would be
    # parsed as shell.
    #
    # Names the SHAPE of the split, not a generic "consider splitting" — the
    # finding has to be actionable or it is noise. Keyed by the same language
    # keys the segmenters use, so advice and measurement can never disagree
    # about what a file IS.
    #
    # The final `return` is the shape for a language with no segmenter, and it
    # is INSIDE the region deliberately: as a bare literal at each call site it
    # was one more unpinned copy of the same fact.
    function split_shape(lang) {
        if (lang == "rs") return "new subdir module; mod.rs re-exports the decomposed units"
        if (lang == "py") return "package dir with __init__.py re-exporting the public surface"
        if (lang == "js") return "sibling modules + a barrel index.ts"
        if (lang == "ts") return "types/ dir split by domain + a re-exporting barrel index.ts"
        if (lang == "go") return "additional files in the same package (no import churn)"
        if (lang == "swift") return "extensions in separate files (Type+Concern.swift), same module"
        if (lang == "sh") return "sourced fragment + an explicit ordered list (split-suite convention)"
        if (lang == "md") return "progressive disclosure: move detail to linked files, leave a one-line pointer"
        return "extract a cohesive unit into a sibling module"
    }
    # <<< shared:split-shape-awk

    # >>> shared:bundle-seam-awk (kept in sync with check-decomposition/patterns.sh by tests/validate-shared-scanner-sync.sh)
    # Bundle-shaped split guidance, shared by BOTH lenses (#729). This is the
    # awk-fallback half of bundle_seam_rows()/concept_dir() in the .py primaries.
    #
    # An index splits by TOPIC CLUSTER and a concept by extracting its second
    # lesson; neither is a line range, so the generic markdown heading-cluster
    # seam is wrong guidance rather than merely vague, and is SUPPRESSED for a
    # bundle file. The concept row REQUIRES the index line in the same breath:
    # extracting the lesson without it is #697 exactly — written, never
    # recallable, and nothing errors.
    #
    # Rows are BUFFERED into bs_cat/bs_ev/bs_cert rather than emitted, because
    # the two lenses differ on which survive: the audit lens emits every row
    # including the LOW declined ones (a backlog reader must be able to tell
    # examined-and-unsplittable from not-scanned), while the review lens drops
    # those. awk has no return-a-list, so the caller reads the globals and the
    # count comes back as the return value.
    #
    # NB: no apostrophes anywhere in this region. The whole awk program is a
    # single-quoted shell string, so one would end it and the next line would be
    # parsed as shell.
    #
    # NB: the extra parameters after the real ones are awk-LOCAL scratch (the
    # extra-parameter idiom) — awk has no block scope, and these run inside
    # loops that already use i/d as counters.
    function concept_dir(p,   slash, i) {
        slash = 0
        for (i = length(p); i >= 1; i--) if (substr(p, i, 1) == "/") { slash = i; break }
        if (slash) return substr(p, 1, slash - 1)
        return b_root
    }
    function bundle_seam_rows(kind,   d, i, bn, bchosen, bns, bsec, clist, s) {
        # Topic clusters — mirrors bundle_sections() in the .py primary, NOT the
        # top-level units: those are the shallowest depth, which for a
        # `# Title` + `## topics` file is the lone title, so every index would
        # decline. Pick the shallowest depth with >= 2 headings, falling back to
        # the shallowest.
        bchosen = 0
        for (d = 1; d <= 6; d++) {
            bn = 0
            for (i = 1; i <= nh; i++) if (hd[i] == d) bn++
            if (bn > 0 && bchosen == 0) bchosen = d
            if (bn >= 2) { bchosen = d; break }
        }
        bns = 0
        for (i = 1; i <= nh; i++) {
            if (hd[i] != bchosen) continue
            s = md_slug(ht[i]); if (s == "") s = "section"
            bns++; bsec[bns] = s
        }
        clist = ""
        for (i = 1; i <= bns && i <= 5; i++) clist = (i == 1) ? bsec[i] : clist ", " bsec[i]
        bs_cat[1] = "decomposition-seam"
        if (kind == "index") {
            if (bns >= 2) {
                bs_ev[1] = sprintf("index split: %d topic clusters (%s) -> index-<topic>.md; root keeps one pointer line per sub-index", bns, clist)
                bs_cert[1] = "HIGH"
            } else {
                bs_ev[1] = sprintf("declined: index has no topic clusters to split on (%d sections) — trim entries instead", bns)
                bs_cert[1] = "LOW"
            }
        } else if (bns >= 2) {
            bs_ev[1] = sprintf("concept split: extract %s to %s/%s.md AND add its index line (an extracted concept with no index line is an orphan)", bsec[2], concept_dir(path), bsec[2])
            bs_cert[1] = "HIGH"
        } else {
            bs_ev[1] = sprintf("declined: single lesson — no second concept to extract (%d sections); tighten the prose instead", bns)
            bs_cert[1] = "LOW"
        }
        return 1
    }
    # <<< shared:bundle-seam-awk
    function emit(line_no, category, evidence, certainty) {
        printf "%s\t%d\t%s\t%s\t%s\n", path, line_no, category, evidence, certainty
    }

    # is_generated(n) — does a generated-file marker appear in the first 20 lines?
    #
    # ONE definition, two call sites: the decline-reason arm and measure mode
    # (#756). Each previously carried a literal copy of this alternation, kept in
    # sync by hand — an edit adding a marker to one and missing the other would
    # make the same file read as generated by one arm and not the other, inside
    # the same scanner. That is the #663 drift class, intra-file. Mirrors
    # GENERATED_RE in sizing.py; the sibling helpers above are factored the same
    # way.
    #
    # Deliberately OUTSIDE the shared:* regions: those are pinned byte-for-byte
    # against check-decomposition/patterns.sh, so a helper this file introduces
    # on its own cannot live inside one.
    function is_generated(n,   i) {
        for (i = 1; i <= n && i <= 20; i++) {
            if (toupper(L[i]) ~ /@GENERATED|CODE GENERATED BY|DO NOT EDIT|AUTOGENERATED|AUTO-GENERATED/) return 1
        }
        return 0
    }

    # ---- pass 1: buffer the file ------------------------------------------
    { L[NR] = $0 }

    END {
        total = NR
        nu = 0            # unit count
        min_head = 99     # markdown: shallowest heading depth present

        # >>> shared:loc-measure-awk (kept in sync with check-decomposition/patterns.sh by tests/validate-shared-scanner-sync.sh)

        if (lang == "md") {
            fenced = 0
            nh = 0
            for (i = 1; i <= total; i++) {
                line = L[i]
                if (line ~ /^```/ || line ~ /^~~~/) { fenced = !fenced; continue }
                if (fenced) continue
                if (match(line, /^#+[ \t]+/)) {
                    d = 0
                    while (substr(line, d + 1, 1) == "#") d++
                    if (d >= 1 && d <= 6) {
                        nh++
                        hd[nh] = d; hl[nh] = i
                        t = line; sub(/^#+[ \t]+/, "", t)
                        ht[nh] = t
                        if (d < min_head) min_head = d
                    }
                }
            }
            for (i = 1; i <= nh; i++) {
                if (hd[i] == min_head) {
                    nu++
                    s = md_slug(ht[i])
                    if (s == "") s = "section"
                    un[nu] = s; us[nu] = hl[i]; ut[nu] = 0
                }
            }
        } else if (lang != "") {
            pending_test = 0
            fold_lines(L, V, total, lang)
            for (i = 1; i <= total; i++) {
                line = V[i]
                is_hdr = is_unit_header(line, lang)
                # An attribute line marks the NEXT unit as test code (Rust
                # #[test], swift-testing @Test). Table-driven since #728.
                #
                # The header check runs FIRST and the attribute only consumes
                # the line when it is NOT itself a unit header: swift-testing
                # writes `@Test func foo()` on ONE line, which under a
                # continue-first shape would swallow the unit and mark the next
                # (production) one as a test. Rust `#[test]` always stands
                # alone, so its behavior is unchanged. Mirrors find_units() in
                # the .py primaries.
                #
                # NB: no apostrophes in this awk program — it is one
                # single-quoted shell string, so one would end it.
                pending_test = attr_pending(line, lang, is_hdr, pending_test)
                if (!is_hdr) continue
                nm = unit_name(line, lang)
                if (nm == "") continue
                # See is_reserved_name: a keyword captured as a name means a
                # modifier was parsed as the unit keyword. Drop the phantom
                # unit; the line is still counted by the sizing layer.
                #
                # pending_test MUST be cleared here. The dropped header is what
                # the attribute was marking, so leaving the flag set carries it
                # onto the NEXT genuine unit and marks a PRODUCTION unit as
                # test, removing its lines from production LOC.
                if (is_reserved_name(nm, lang)) { pending_test = 0; continue }
                nu++
                un[nu] = nm; us[nu] = i
                if (pending_test) { ut[nu] = 1; pending_test = 0 }
                else if (is_test_header(line, lang)) ut[nu] = 1
                else ut[nu] = 0
            }
        }
        # Unit spans: header line to the line before the next header (or EOF).
        for (i = 1; i <= nu; i++) uend[i] = (i < nu) ? us[i + 1] - 1 : total

        # ---- generic sizing layer -----------------------------------------
        # Lines belonging to a test unit.
        for (i = 1; i <= nu; i++) {
            if (!ut[i]) continue
            for (j = us[i]; j <= uend[i]; j++) tl[j] = 1
        }
        # Whole-file test-region markers. The region runs to the end of the unit
        # the marker INTRODUCES, not unconditionally to EOF (#727). For the
        # conventional TRAILING placement those are the same line, so this is a
        # no-op there; it differs only for a marker in the MIDDLE of a file,
        # where running to EOF excluded every production unit that followed.
        # Falling back to EOF when no unit follows preserves a trailing marker
        # with no unit after it (py `if __name__`, sh `# --- tests ---`).
        for (i = 1; i <= total; i++) {
            hit = 0
            if (lang == "py" && L[i] ~ /^if[ \t]+__name__/) hit = 1
            else if (lang == "rs" && V[i] ~ /^(#\[([^\]"]|"([^"\\]|\\.)*")*\][ \t]*)*#\[cfg\(test\)\]/) hit = 1
            else if (lang == "sh" && L[i] ~ /^#[ \t]*-+[ \t]*tests?[ \t]*-+/) hit = 1
            if (hit) {
                # A marker folded onto its closing line starts where it opened.
                first = (i in fold_open) ? fold_open[i] : i
                stop = total
                for (k = 1; k <= nu; k++) if (us[k] >= i) { stop = uend[k]; break }
                # An attribute marker spent on a non-unit item before that unit
                # (#1511) covers at most the block of that item, so look for a
                # later marker. The next unit being a test proves nothing: it may
                # have its own marker.
                if (lang == "rs") {
                    lim = (k <= nu) ? us[k] - 1 : total
                    live = 1
                    for (j = i; live && j <= lim; j++)
                        live = attr_pending(V[j], lang, 0, live)
                    if (!live) {
                        lim = marked_block_end(V, j - 1, lim)
                        for (j = first; j <= lim; j++) tl[j] = 1
                        continue
                    }
                }
                for (j = first; j <= stop; j++) tl[j] = 1
                break
            }
        }

        # tf: this file IS a test file by path convention (#851). It does not
        # change what gets CLASSIFIED as test code above — it decides whether
        # that classification SUBTRACTS. In a separate-file ecosystem a test
        # files test code is its production content, so subtracting it scored
        # the file near zero and it never appeared. Mirrors the test_file
        # argument to measure() in the .py primaries.
        tf = is_test_file(path)
        blank = 0; comment = 0; test_excluded = 0; max_depth = 0
        nunit = nest_unit(lang)
        for (i = 1; i <= total; i++) {
            # A test line in a TEST FILE still counts toward production, so it
            # must not skip the blank/comment/depth tally the way an excluded
            # line does — otherwise its blanks and comments would fall through
            # into production below and be counted as code.
            if (i in tl) { test_excluded++; if (!tf) continue }
            line = L[i]
            if (line ~ /^[ \t]*$/) { blank++; continue }
            if (is_comment(line, lang)) { comment++; continue }
            match(line, /^[ \t]*/)
            d = int(RLENGTH / nunit)
            if (d > max_depth) max_depth = d
        }
        production = total - blank - comment - (tf ? 0 : test_excluded)
        prod_units = 0
        for (i = 1; i <= nu; i++) if (tf || !ut[i]) prod_units++
        comment_pct = (total > 0) ? int(comment * 100 / total) : 0

        metrics = sprintf("%d total, %d comment (%d%%), %d blank, %d test-excluded, max nesting %d, %d top-level units", \
            total, comment, comment_pct, blank, test_excluded, max_depth, prod_units)
        # <<< shared:loc-measure-awk

        # ---- measure mode: emit metrics, not findings (#756) ----------------
        # Placed immediately AFTER the shared region and outside it: the region
        # is pinned byte-for-byte against check-decomposition/patterns.sh by
        # tests/validate-shared-scanner-sync.sh, so a line added inside it would
        # register as drift. 13 fields, matching measure_record() in sizing.py.
        if (measure_only == 1) {
            generated = is_generated(total)
            printf "%s\t%d\t%d\t%d\t%d\t%d\t%s\t%d\t%d\t%d\t%d\t%s\t%s\n", \
                path, total, production, prod_units, comment_pct, generated, lang, \
                loc_warn, loc_high, b_warn, b_high, b_type, b_cat
            exit 0
        }

        # ---- classified prose: its own budget, never the code one (#724) ----
        # Mirrors scan_prose() in sizing.py. Checked BEFORE the production-LOC
        # early return below, which would otherwise swallow the whole branch: a
        # 580-line agent definition measures 501 production LOC, under the
        # generic md warning of 700, so it would return here and never be
        # classified at all. That early return IS the defect #724 reports, seen
        # from the inside.
        #
        # EXACTLY ONE size verdict per file (#701), as on the audit lens: a
        # b_type means "this file type has its own budget", so the generic
        # file-length row is skipped rather than emitted alongside.
        #
        # Thresholds and label come from the SHARED bloat-spec region above, so
        # the two lenses can never disagree about what the file is. The
        # DISPOSITION stays this lens own: the audit lens grades a bloat row
        # flat HIGH/MEDIUM on size alone, which for a per-PR gate would make a
        # one-line touch to a pre-existing 580-line agent file blocking — the
        # outcome AC4 exists to prevent, on the file type most likely to be
        # brushed against. Measured on TOTAL lines (these files load whole).
        if (b_type != "") {
            if (total <= b_warn) exit 0

            # PRIOR IS EXACT HERE, not the approximation the production-LOC
            # path needs. That path subtracts raw insertions from a count that
            # excludes blanks and comments, over-subtracts, and needs a clamp to
            # stop a whitespace-heavy reformat faking a crossing. This budget
            # already counts every line and numstat already counts every
            # inserted line, so the two are in the same unit and the
            # subtraction is the real pre-diff size. The clamp is absent
            # deliberately, not by oversight.
            b_prior = (have_growth == 1) ? total - added : total
            if (b_prior < 0) b_prior = 0
            b_crossed = (have_growth == 1 && b_prior <= b_warn) ? 1 : 0
            b_material = (have_growth == 1 && added >= min_added) ? 1 : 0

            b_band = (total > b_high) ? "high" : "warning"
            b_limit = (total > b_high) ? b_high : b_warn

            if (b_crossed) {
                certainty = (total > b_high) ? "HIGH" : "MEDIUM"
                evidence = sprintf("%s exceeds %s threshold: %d lines (>%d); this diff added %d lines and pushed it over the %d budget", \
                    b_type, b_band, total, b_limit, added, b_warn)
            } else if (b_material) {
                certainty = "MEDIUM"
                evidence = sprintf("%s exceeds %s threshold: %d lines (>%d); already over before this diff, which added %d more lines", \
                    b_type, b_band, total, b_limit, added)
            } else if (have_growth == 1) {
                certainty = "LOW"
                evidence = sprintf("%s exceeds %s threshold: %d lines (>%d); pre-existing size, this diff added only %d lines — informational, not this PR'"'"'s debt", \
                    b_type, b_band, total, b_limit, added)
            } else {
                certainty = "LOW"
                evidence = sprintf("%s exceeds %s threshold: %d lines (>%d); no diff growth data supplied — informational only", \
                    b_type, b_band, total, b_limit)
            }
            emit(1, b_cat, evidence, certainty)

            # Prose splits by progressive disclosure, never by a line range.
            # Emitted only for dispositions a reviewer should act on, mirroring
            # the seam rule on the LOC path.
            if (b_crossed || b_material) {
                # A memory bundle takes the BUNDLE-SHAPED seam and the generic
                # markdown one is SUPPRESSED (#729) — one seam verdict per file,
                # the same one-verdict move #701 made for size. Checked FIRST,
                # which gives the bundle arm precedence over every other prose
                # type, matching the audit lens (#700): a docs/ or agents/ dir
                # nested in the bundle still gets bundle rules. The LOW declined
                # rows are dropped — this lens shares the row SHAPE, not the
                # audit lens disposition.
                if (b_kind != "") {
                    bs_n = bundle_seam_rows(b_kind)
                    for (bs_i = 1; bs_i <= bs_n; bs_i++) {
                        if (bs_cert[bs_i] == "LOW") continue
                        emit(1, bs_cat[bs_i], bs_ev[bs_i], bs_cert[bs_i])
                    }
                } else {
                    emit(1, "decomposition-seam", sprintf("split shape for %s: %s", \
                        b_type, split_shape("md")), "MEDIUM")
                }
            }
            exit 0
        }

        # ---- review lens: growth-aware disposition (AC4) --------------------
        # Only "crossed" and "material" are ever blocking-eligible. A one-line
        # touch to a pre-existing oversized file CANNOT produce a blocking row —
        # the property tests/validate-sizing-scanner.sh pins.
        if (production <= loc_warn) exit 0

        # Production LOC before this diff, approximated by removing the added
        # lines.
        #
        # THE APPROXIMATION ERRS LOW, NOT HIGH. numstat counts RAW insertions —
        # blanks and comments included — while `production` excludes them, so
        # subtracting one from the other over-subtracts and `prior` is a LOWER
        # bound on the pre-diff size. (An earlier comment claimed the opposite
        # and reasoned that erring high fails toward the quiet disposition; it
        # fails toward the LOUD one.) A reformat bundled with a small real change
        # — 900 blank lines and 5 production lines added to an already-851-LOC
        # file — drove `prior` negative, satisfied `prior <= loc_warn`, and
        # produced a HIGH "this diff pushed it over" on a file that was already
        # far past the threshold: the loudest disposition for exactly the case
        # AC4 exists to keep quiet.
        #
        # So `crossed` is CLAMPED: the added count cannot exceed the total
        # non-production content of the file, because those lines had to go
        # somewhere. (No apostrophes in this awk program — it is single-quoted,
        # so one would terminate the quote and break the script.)
        # `added` minus the blanks/comments/test lines present is a floor on how
        # many insertions were production; anything above it is what the diff
        # genuinely contributed to `production`.
        #
        # For the 900-blank reformat: non_production is 900, so at most 5 of the
        # 905 insertions were production, `prior` lands at 851 — the real value —
        # and the row takes the quiet `material` path instead of claiming a HIGH
        # crossing. For an ordinary diff, where insertions are mostly production,
        # non_production is small and the clamp changes nothing. `prior` floors
        # at 0: a negative value can never describe a real file.
        non_production = total - production
        added_production = added - non_production
        if (added_production < 0) added_production = 0
        prior = (have_growth == 1) ? production - added_production : production
        if (prior < 0) prior = 0
        crossed = (have_growth == 1 && prior <= loc_warn) ? 1 : 0
        material = (have_growth == 1 && added >= min_added) ? 1 : 0

        band = (production > loc_high) ? "high" : "warning"
        limit = (production > loc_high) ? loc_high : loc_warn

        if (crossed) {
            certainty = (production > loc_high) ? "HIGH" : "MEDIUM"
            evidence = sprintf("%d production LOC (>%d %s); this diff added %d lines and pushed it over the %d review threshold; %s", \
                production, limit, band, added, loc_warn, metrics)
        } else if (material) {
            certainty = "MEDIUM"
            evidence = sprintf("%d production LOC (>%d %s); already over before this diff, which added %d more lines; %s", \
                production, limit, band, added, metrics)
        } else if (have_growth == 1) {
            certainty = "LOW"
            evidence = sprintf("%d production LOC (>%d %s); pre-existing size, this diff added only %d lines — informational, not this PR'"'"'s debt; %s", \
                production, limit, band, added, metrics)
        } else {
            certainty = "LOW"
            evidence = sprintf("%d production LOC (>%d %s); no diff growth data supplied — informational only; %s", \
                production, limit, band, metrics)
        }
        emit(1, "file-length", evidence, certainty)

        # The split SHAPE, so the finding names a concrete destination rather
        # than bare advice. Only for dispositions a reviewer should act on.
        #
        # NO `lang != ""` GUARD. A file whose extension has no segmenter (.rb,
        # .java, .c, .cpp, .kt — scanned, since none are skipped) yields an empty
        # lang, and gating on it dropped BOTH arms: the first false for want of a
        # language, the second false for want of a quiet disposition, so an
        # actionable over-threshold file emitted a file-length row and NO seam
        # row — withholding from the review dimension the one thing it consumes.
        #
        # `!is_decl_file(path)` (#726): a .d.ts has no runtime units to extract,
        # so a shape row would name a destination for a file with nothing to
        # move. It takes the decline branch instead. The audit lens reaches the
        # same outcome through `seams == 0` — the two lenses gate on different
        # quantities (growth vs seams), so each states the suppression itself.
        if ((crossed || material) && !is_decl_file(path)) {
            emit(1, "decomposition-seam", sprintf("split shape for %s: %s", \
                (lang != "" ? lang : "this file"), split_shape(lang)), "MEDIUM")
        } else {
            # ---- reasoned decline ------------------------------------------
            # A file over threshold with no actionable growth is a RESULT, not a
            # silence. Reasons reused verbatim from check-decomposition/contract.md
            # so a decline reads identically in both lenses.
            generated = is_generated(total)
            # Ahead of `generated` on purpose (#726) — matches the order in
            # sizing.py. A .d.ts is often ALSO banner-marked as generated, and
            # the declaration-file reason is the more specific fact.
            if (is_decl_file(path)) reason = "type declaration file — no runtime units to extract"
            else if (generated) reason = "generated file — regenerate rather than split"
            else if (prod_units <= cohesive_max) reason = "single cohesive unit — no internal seam to cut"
            else if (comment_pct >= 50) reason = "majority prose/comment — length is documentation, not logic"
            else reason = "no low-coupling seam found — units are mutually referential"
            emit(1, "decomposition-seam", sprintf("declined: %s (%d production LOC, %d top-level units)", \
                reason, production, prod_units), "LOW")
        }
    }
    ' "$src" || true

done <"$FILE_LIST"
