#!/usr/bin/env bash
# status/* label vocabulary reconciler — the ONLINE half of the #921 contract
# (issue #938, follow-up to #921 AC4).
#
# WHAT THIS EXISTS TO CATCH. tests/lint-status-label-refs.sh enforces one
# direction offline: prose in plugins/**/*.md may not name a `status/*` label
# that no metadata.yml declares. Being offline is right — run-all.sh runs in CI
# and in lefthook's pre-push, neither of which can assume `gh` auth, so a network
# gate there would live on the 77 skip sentinel and catch nothing — but it costs
# exactly the direction that caused #921:
#
#   prose names a label nothing declares    -> the offline gate
#   a declared label is DELETED or RENAMED  -> here, and nowhere else
#
# Nothing under plugins/** changes when someone renames a label in the GitHub UI.
# The offline gate stays green while every `gh issue edit --add-label` in the
# pipeline starts failing — and because a combined add+remove call applies the
# remove and then fails the add (measured on #921), an in-flight issue is left
# with NO status label and is briefly re-selectable by another golem (#636).
#
# ONE PARSER, NOT TWO. The declared side comes from bin/lib/label-vocab.sh, which
# tests/lint-status-label-refs.sh sources too. Two parsers over one vocabulary
# that must agree is the duplication #663 was filed to eliminate, and here the
# drift would be silent in the worst direction: a reconciler whose parser read
# narrow would report a perfectly-declared label as deleted — a false alarm on
# the one job whose entire value is being believed.
#
# WHY THE LOGIC IS HERE AND NOT IN THE WORKFLOW'S `run:` BLOCK. Same reason
# bin/ai-config-prescan.sh gives: a `run:` block's regressions are re-orderings
# and deletions that every grep-the-YAML test survives, whereas a script can be
# EXECUTED against fixtures — tests/validate-label-vocab-reconcile.sh does
# exactly that, with a stubbed `gh` on PATH, so the behavior is gated offline
# while the scan itself stays scheduled-only.
#
# NOT A MERGE GATE, STRUCTURALLY. This is not a run-all.sh stage and not part of
# ci.yml's merge-gate aggregation; it runs from
# .github/workflows/label-vocab-reconcile.yml on a schedule (+ workflow_dispatch)
# and cannot red a PR. Same posture as ai-config-prescan.yml and
# code-scanning.yml.
#
# NO BASELINE, DELIBERATELY. ai-config-prescan.sh ratchets against a checked-in
# baseline because its tree carries 11 known findings. Here the correct state is
# ZERO drift — measured true on 2026-09-09, all 5 declared labels present and no
# undeclared status/* label in the repo — so a baseline would be nothing but a
# mute button over a live-vocabulary break.
#
# THE `status/` FILTER ON THE LIVE SIDE IS LOAD-BEARING. `gh label list` returns
# the whole label set: severity/*, effort/*, type/*, component/*. Unfiltered,
# every one of them would report as present-but-undeclared, the job would be red
# from its first run, and it would be muted — which is the same end state as
# never having written it. This script reconciles the `status/*` vocabulary only,
# which is the vocabulary the pipeline's label calls actually depend on.
#
# Usage:
#   bash bin/label-vocab-reconcile.sh        reconcile; non-zero on drift
#
# Exit codes:
#   0 = declared and live vocabularies agree
#   1 = drift in either direction (the scheduled run goes red), OR a usage error
#   2 = required runtime/input absent (fail loud — never a silent "no drift")
#
# A usage error shares 1 with drift deliberately, matching
# bin/ai-config-prescan.sh's documented contract ("1 = new findings, OR a usage
# error") rather than diverging from its sibling. 2 is reserved for "this run
# could not compare anything", which is the distinction callers actually branch
# on; a bad argument is a caller bug, and no caller passes one twice.
#
# Env overrides (for tests):
#   LABEL_VOCAB_ROOT   repo root whose plugins/ supplies the declared side
#
# bash-3.2 clean and BSD clean (macOS target) per CLAUDE.md § Runtime policy: no
# `declare -A`/`mapfile`, no `\s`/`\w`/`grep -P`/BRE `\|`, no `grep -q` inside a
# pipeline under `pipefail`, and no GNU-only flags.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${LABEL_VOCAB_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
PLUGINS_DIR="$REPO_ROOT/plugins"
LABEL_VOCAB_LIB="$SCRIPT_DIR/lib/label-vocab.sh"

if [ -n "${1:-}" ]; then
    command printf 'label-vocab-reconcile: unknown argument %s (expected none)\n' "$1" >&2
    exit 1
fi

# --- fail loud on a missing runtime -----------------------------------------
# Exit 2 throughout, never 0. Each of these produces an EMPTY comparison, and an
# empty comparison is indistinguishable from "no drift" — the inert-gate shape
# this repo keeps filing issues about (#538, #571, #906).
# EVERY runtime dependency, not just the interesting ones. The point of this loop
# is the curated FATAL diagnostic; a dependency missing from the list dies with a
# bare "command not found" at whatever line reaches it first, which is the one
# outcome the loop exists to prevent. sed/grep/mktemp are near-universal, but
# "near-universal" is not the contract this script claims for itself.
# THE LIST IS DERIVED, NOT CURATED — and its comment used to lie. It claimed to
# cover "EVERY runtime dependency" while omitting first `find`, then `tr`; a
# comment asserting what the code lacks is its own defect, because it stops the
# next reader from checking. So here is the derivation instead of the claim — and
# it must EXCLUDE COMMENT LINES, or it scrapes prose: the notes below contain the
# phrases "command not found" and "command substitution", which a naive grep
# reports as tools named `not` and `substitution`. A recipe that returns junk is
# not checkable, which is the same defect as a claim that cannot be checked.
#
#   grep -hE '^[^#]*command [a-z]' bin/label-vocab-reconcile.sh bin/lib/label-vocab.sh \
#     | grep -ohE 'command [a-z][a-z0-9_-]+' | sed 's/command //' | sort -u
#
# yields awk comm find gh grep mktemp printf rm sed sort tr. `printf` is a bash
# BUILTIN — measured working on an empty PATH — so it is not a PATH dependency and
# is deliberately absent below. Every other name is here. `find` arrives
# TRANSITIVELY through declared_status_labels in the sourced library (a sourced
# dependency is still a dependency), and `rm` runs only in the EXIT trap.
#
# `tr` IS THE ONE THAT PROVED WHY THIS MATTERS. It is used by md_safe, which is
# called as `emit "- \`$(md_safe "$lbl")\`"` — a command substitution embedded in a
# larger argument. Under `set -e` bash treats a failing substitution as fatal ONLY
# as the direct RHS of a simple assignment, so an absent `tr` did not abort:
# measured, the label rendered as an EMPTY STRING and the run exited 0. A missing
# tool silently blanking a finding is precisely the failure this whole script is
# built to refuse, and the preflight is the only thing standing between them.
#
# Adding a `command <tool>` call to this script means adding it here.
for tool in gh sort comm awk sed grep mktemp find rm tr; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        command printf 'label-vocab-reconcile: FATAL — %s not found on PATH.\n' "$tool" >&2
        command printf '  This job needs network + gh auth by design; refusing to report no drift.\n' >&2
        exit 2
    fi
done

if [ ! -f "$LABEL_VOCAB_LIB" ]; then
    command printf 'label-vocab-reconcile: FATAL — the shared label parser is missing at\n' >&2
    command printf '  %s\n' "$LABEL_VOCAB_LIB" >&2
    exit 2
fi
# shellcheck source=bin/lib/label-vocab.sh
. "$LABEL_VOCAB_LIB"

if [ ! -d "$PLUGINS_DIR" ]; then
    command printf 'label-vocab-reconcile: FATAL — plugins/ not found at\n' >&2
    command printf '  %s\n' "$PLUGINS_DIR" >&2
    exit 2
fi

# --- the declared vocabulary -------------------------------------------------
DECLARED="$(declared_status_labels "$PLUGINS_DIR")"
if [ -z "$DECLARED" ]; then
    command printf 'label-vocab-reconcile: FATAL — no status/* labels declared in any metadata.yml under\n' >&2
    command printf '  %s\n' "$PLUGINS_DIR" >&2
    command printf '  An empty declared vocabulary would report every live label as undeclared;\n' >&2
    command printf '  that is a parser regression, not a finding.\n' >&2
    exit 2
fi

# --- the live vocabulary -----------------------------------------------------
# `gh`'s exit code is load-bearing: an auth failure, a rate limit and a network
# error all emit nothing, and treating any of them as an empty label set would
# report EVERY declared label as deleted — a maximally alarming false positive.
# GH_LABEL_LIMIT is a page size, and a page size that is silently reached is a
# TRUNCATION, not a smaller repo. `gh label list` gives no "more results exist"
# signal in this shape, so a label sorted past the cutoff would simply be missing
# from LIVE_RAW and read as "declared but absent from the repo" — the same
# maximally-alarming false positive this script refuses to emit for an auth
# failure, arriving by a different route. Every other incomplete-comparison path
# here exits 2; this one must too, so the count is checked against the limit
# below rather than assumed to be under it.
GH_LABEL_LIMIT=500
LIVE_RAW=""
GH_RC=0
# STDOUT AND STDERR ARE CAPTURED SEPARATELY, not merged with `2>&1`. A merged
# capture puts any incidental gh warning (a deprecation notice, a redirect note)
# into LIVE_RAW on the SUCCESS path, where it is then counted by the truncation
# guard and fed to the status/ filter as though it were a label name. A warning is
# not a label, and the guard whose whole job is "is this list complete?" must not
# be reading diagnostics as data. Stderr is kept aside and used only where it is
# actually wanted: the failure diagnostic below.
GH_ERR="$(command mktemp)" || exit 2
# shellcheck disable=SC2064  # expand the path now, at trap-registration time
trap "command rm -f '$GH_ERR'" EXIT
LIVE_RAW="$(command gh label list --limit "$GH_LABEL_LIMIT" --json name --jq '.[].name' 2>"$GH_ERR")" || GH_RC=$?
if [ "$GH_RC" -ne 0 ]; then
    command printf 'label-vocab-reconcile: FATAL — `gh label list` exited %s.\n' "$GH_RC" >&2
    # Two LABELLED sections. Merged under one "Output was:" header, a reader
    # debugging a scheduled failure cannot tell an auth error (stderr) from a
    # partial JSON body cut off mid-stream (stdout) — which is the distinction
    # that decides what to do next.
    command printf '  stderr:\n' >&2
    command sed 's/^/    /' "$GH_ERR" >&2
    if [ -n "$LIVE_RAW" ]; then
        command printf '  stdout (partial):\n' >&2
        command printf '%s\n' "$LIVE_RAW" | command sed 's/^/    /' >&2
    fi
    command printf '  Zero labels from a failed query is not an empty repo.\n' >&2
    exit 2
fi

if [ -z "$LIVE_RAW" ]; then
    command printf 'label-vocab-reconcile: FATAL — `gh label list` succeeded but returned no labels.\n' >&2
    command printf '  A repo with zero labels is not a state this reconciler can distinguish from\n' >&2
    command printf '  a query that silently read the wrong repo.\n' >&2
    exit 2
fi

# Truncation guard, before any filtering: if the RAW count reached the page size
# we cannot rule out that labels were dropped, so refuse rather than compare a
# possibly-partial set. Counted on the unfiltered list because that is what the
# limit applies to.
N_RAW="$(command printf '%s\n' "$LIVE_RAW" | command grep -c . || true)"
if [ "$N_RAW" -ge "$GH_LABEL_LIMIT" ]; then
    command printf 'label-vocab-reconcile: FATAL — `gh label list` returned %s labels, at or above\n' "$N_RAW" >&2
    command printf '  the --limit of %s, so the list may be TRUNCATED.\n' "$GH_LABEL_LIMIT" >&2
    command printf '  A truncated live vocabulary reports present labels as deleted. Raise\n' >&2
    command printf '  GH_LABEL_LIMIT in this script, or paginate with `gh api --paginate`.\n' >&2
    exit 2
fi

# Filter to the status/* vocabulary — see the header on why this is load-bearing.
# `|| true` absorbs a legitimate no-match; the emptiness is then diagnosed below,
# where it is a real finding (every declared label deleted) rather than a runtime
# failure.
LIVE="$({ command printf '%s\n' "$LIVE_RAW" |
    command grep -E '^status/' || true; } | command sort -u)"

# --- compare, both directions ------------------------------------------------
# THE TRAP IS ARMED BEFORE THE SECOND mktemp CAN FAIL. Creating both files and
# then trapping leaks the first one whenever the second `|| exit 2` fires (a full
# /tmp, an fd or quota limit between the two calls) — the exit path runs with no
# trap registered at all. So arm after the first, then RE-arm to cover the second.
DECL_F="$(command mktemp)" || exit 2
# shellcheck disable=SC2064  # expand the paths now, at trap-registration time
trap "command rm -f '$GH_ERR' '$DECL_F'" EXIT
LIVE_F="$(command mktemp)" || exit 2
# shellcheck disable=SC2064  # expand the paths now, at trap-registration time
trap "command rm -f '$GH_ERR' '$DECL_F' '$LIVE_F'" EXIT

command printf '%s\n' "$DECLARED" >"$DECL_F"
if [ -n "$LIVE" ]; then
    command printf '%s\n' "$LIVE" >"$LIVE_F"
else
    : >"$LIVE_F"
fi

# comm needs sorted input; declared_status_labels sorts, and LIVE is sorted above.
MISSING="$(command comm -23 "$DECL_F" "$LIVE_F" || true)" # declared, not in repo
EXTRA="$(command comm -13 "$DECL_F" "$LIVE_F" || true)"   # in repo, not declared

count_lines() {
    [ -n "$1" ] || {
        command printf '0'
        return 0
    }
    command printf '%s\n' "$1" | command grep -c . || true
}

N_DECLARED="$(count_lines "$DECLARED")"
N_LIVE="$(count_lines "$LIVE")"
N_MISSING="$(count_lines "$MISSING")"
N_EXTRA="$(count_lines "$EXTRA")"

# --- report ------------------------------------------------------------------
# stdout AND the step summary: a scheduled job's log is invisible unless someone
# goes looking for it.
emit() {
    command printf '%s\n' "$1"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        command printf '%s\n' "$1" >>"$GITHUB_STEP_SUMMARY"
    fi
}

# md_safe - neutralize a LIVE label name for the markdown report.
#
# The declared side is repo content and trusted; the live side comes from
# `gh label list`, and label creation is a triage-level permission. The step
# summary renders as GFM, so an unescaped name can reshape the report: a backtick
# escapes its code span, `[..](..)` becomes a link, `*`/`_`/`~` add emphasis, and
# `#` at a line start becomes a heading. A report whose whole value is being
# believed should not be reshapeable by the thing it reports on.
#
# NEWLINES ARE THE ONE THAT ESCAPES THE BULLET. Every finding is emitted as a
# single `- \`name\`` line, so an embedded newline (or CR) does not merely style
# text — it spills content outside the bullet and can open block-level syntax on
# the next line. Those are collapsed to a space FIRST, before the metacharacter
# pass, so nothing can arrive at the report on a line of its own.
#
# `:` IS IN THE SET BECAUSE OF AUTOLINKS. GFM linkifies a bare `https://x` with no
# bracket syntax at all, so neutralizing `[`/`]`/`(`/`)` alone still lets a label
# name plant a clickable link in a report maintainers are asked to trust. Killing
# the `:` breaks the scheme and costs nothing — a `:` is not valid in a GitHub
# label name anyway, so no real label is altered by this.
#
# THE OTHER C0 CONTROLS AND DEL become `?` (#1808). Replacing `[` and `]` breaks a
# CSI or OSC sequence, but a two-byte escape such as `ESC c` (terminal reset) has
# no bracket to lose. NUL is absent because a bash string cannot hold one.
#
# Characters are REPLACED, not deleted: an odd name should still be visible as
# evidence rather than silently becoming a different-looking name.
#
# THE LAST PASS EXISTS BECAUSE `tr` STRUCTURALLY CANNOT DO IT (#999, following
# #816). Every character in the `tr` sets above is single-byte ASCII, which
# is the ONLY thing `tr` can express — it operates on bytes, so a multi-byte
# character passes through whole. This comment used to close by calling that
# "what we want". It was not: U+202E (RIGHT-TO-LEFT OVERRIDE) is the three bytes
# `e2 80 ae`, and a label named `status/x<RTLO>evil` RENDERS REVERSED in the
# report — the same report this job exists to have believed, reshaped by exactly
# the thing it reports on. A real gap pre-marked as a settled decision is worse
# than the gap alone, because it stops the next reader from checking.
#
# So the multi-byte Unicode format characters are enumerated below and replaced
# by a `sed` pass: bidi overrides/embeddings (U+202A-202E), bidi isolates
# (U+2066-2069), Arabic letter mark (U+061C), the zero-width family
# (U+200B-200F), word joiner (U+2060), BOM (U+FEFF) and the C1 controls
# (U+0080-009F; U+009B is a one-character CSI some terminals act on), plus the
# other invisible Cf characters (#1807), among them soft hyphen (U+00AD) and the
# tag block (U+E0000-E007F), which can carry hidden ASCII. Same set, same
# spelling, and same reasons as _PRESCAN_BIDI_BYTES in
# plugins/workflow/skills/ship-issue/pre-review-gates.sh, which names them all:
#
#   - LITERAL UTF-8 bytes via printf octal escapes, never `\xNN` — those are a
#     GNU sed extension that BSD sed reads as literal text, the silent #679
#     failure class where the pattern simply stops matching and nothing reports
#     it.
#   - An ALTERNATION, never a bracket class: a bracket over multi-byte sequences
#     matches byte-wise and can split a character.
#   - LC_ALL=C on the sed, because the tag block is spelled as separate bytes
#     that are not valid UTF-8 on their own.
#
# It REPLACES rather than deletes, unlike the #816 sites, which reflect an
# offending path back in a diagnostic. This function renders a finding, so the
# replace-not-delete policy above applies to these characters too.
#
# WHAT IS DELIBERATELY NOT NEUTRALIZED, stated so the next reader need not guess:
# ordinary non-ASCII. An accented character, CJK, an emoji — all pass through
# untouched and render correctly, because they carry no formatting power in GFM
# and a report that mangled them would be destroying evidence. (An emoji JOINED by
# U+200D or tag characters, such as the flag of Wales, does lose those and renders
# as its parts.) The boundary is
# "characters that reorder or hide text", not "bytes above 0x7F". `sed` is
# already a declared preflight dependency (see the derivation above), so this
# pass adds none.
_MD_BIDI_BYTES="$(command printf '\342\200\213|\342\200\214|\342\200\215|\342\200\216|\342\200\217|')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '\342\200\252|\342\200\253|\342\200\254|\342\200\255|\342\200\256|')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '\342\201\246|\342\201\247|\342\201\250|\342\201\251|\357\273\277')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\330\234|\342\201\240')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\302\200|\302\201|\302\202|\302\203|\302\204|\302\205|\302\206|\302\207')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\302\210|\302\211|\302\212|\302\213|\302\214|\302\215|\302\216|\302\217')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\302\220|\302\221|\302\222|\302\223|\302\224|\302\225|\302\226|\302\227')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\302\230|\302\231|\302\232|\302\233|\302\234|\302\235|\302\236|\302\237')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\302\255|\341\240\216|\342\201\241|\342\201\242|\342\201\243|\342\201\244')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\342\201\252|\342\201\253|\342\201\254|\342\201\255|\342\201\256|\342\201\257')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\357\277\271|\357\277\272|\357\277\273')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\360\233\262\240|\360\233\262\241|\360\233\262\242|\360\233\262\243')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\360\235\205\263|\360\235\205\264|\360\235\205\265|\360\235\205\266')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\360\235\205\267|\360\235\205\270|\360\235\205\271|\360\235\205\272')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\363\240(\200|\201)(\200|\201|\202|\203|\204|\205|\206|\207|\210|\211|\212|\213|\214|\215|\216|\217')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\220|\221|\222|\223|\224|\225|\226|\227|\230|\231|\232|\233|\234|\235|\236|\237')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\240|\241|\242|\243|\244|\245|\246|\247|\250|\251|\252|\253|\254|\255|\256|\257')"
_MD_BIDI_BYTES="${_MD_BIDI_BYTES}$(command printf '|\260|\261|\262|\263|\264|\265|\266|\267|\270|\271|\272|\273|\274|\275|\276|\277)')"

# The variation selectors are invisible too, but category Mn, and have their own
# rule (#1828). U+E0100-E01EF are replaced, and any run of two or more selectors of
# either range becomes one `?`: a run can encode bytes the reader never sees. ONE
# U+FE00-FE0F that directly follows a visible character STAYS, because it can change
# how an emoji or CJK character is drawn. The selectors are judged before anything
# else becomes a `?`, which would count as the visible character. That is why the
# sed runs before the tr that replaces the control characters.
_MD_VS="$(command printf '\357\270(\200|\201|\202|\203|\204|\205|\206|\207|\210|\211|\212|\213|\214|\215|\216|\217)')"
_MD_VS_EXT="$(command printf '\363\240((\204|\205|\206|\207)(\200|\201|\202|\203|\204|\205|\206|\207|\210|\211|\212|\213|\214|\215|\216|\217')"
_MD_VS_EXT="${_MD_VS_EXT}$(command printf '|\220|\221|\222|\223|\224|\225|\226|\227|\230|\231|\232|\233|\234|\235|\236|\237')"
_MD_VS_EXT="${_MD_VS_EXT}$(command printf '|\240|\241|\242|\243|\244|\245|\246|\247|\250|\251|\252|\253|\254|\255|\256|\257)')"
_MD_VS_EXT="${_MD_VS_EXT}$(command printf '|(\204|\205|\206)(\260|\261|\262|\263|\264|\265|\266|\267|\270|\271|\272|\273|\274|\275|\276|\277))')"
_MD_BLANK="$(command printf '^|[[:cntrl:][:blank:]]|\302\240|\341\232\200|\342\201\237|\343\200\200')"
_MD_BLANK="${_MD_BLANK}$(command printf '|\342\200(\200|\201|\202|\203|\204|\205|\206|\207|\210|\211|\212|\250|\251|\257)')"
# The fillers print but draw nothing: U+034F, the Hangul and Khitan fillers,
# U+17B4-17B5, the Mongolian selectors, U+2800 and U+1D159. By the operator's decision
# (#1837) they count in a run, in any mix with the selectors, and ONE alone STAYS: real
# Mongolian, Korean and braille text has it.
_MD_FILLER="$(command printf '\315\217|\341\205(\237|\240)|\341\236(\264|\265)|\341\240(\213|\214|\215|\217)|\342\240\200|\343\205\244|\357\276\240|\360\226\277\244|\360\235\205\231')"

md_safe() {
    command printf '%s' "$1" | command tr '\n\r\t' '   ' |
        LC_ALL=C command sed -E -e "s/(${_MD_VS}|${_MD_VS_EXT}|${_MD_FILLER}){2,}/?/g" -e "s/${_MD_VS_EXT}/?/g" \
            -e "s/(${_MD_BLANK}|${_MD_BIDI_BYTES})${_MD_VS}/\\1?/g" -e "s/(${_MD_BIDI_BYTES})/?/g" |
        LC_ALL=C command tr '\001-\010\013\014\016-\037\177' '[?*]' |
        command tr '`[]()*_~#|<>:' '?????????????'
}

emit "## status/* label vocabulary reconciliation"
emit ""
emit "- declared in \`plugins/**/metadata.yml\`: **${N_DECLARED}**"
emit "- live \`status/*\` labels in the repo: **${N_LIVE}**"
emit "- declared but ABSENT from the repo: **${N_MISSING}**"
emit "- present in the repo but UNDECLARED: **${N_EXTRA}**"
emit ""
emit "This job covers the **online half only** — that the declared vocabulary and"
emit "the repo's real labels agree. The offline half (prose may not name an"
emit "undeclared label; no recipe may combine an add and a remove in one call) is"
emit "\`tests/lint-status-label-refs.sh\`, a per-PR gate. Both read the same"
emit "declared vocabulary through \`bin/lib/label-vocab.sh\`."

# Each direction is reported SEPARATELY and names EVERY label. Collapsing them to
# a count, or to the first hit, re-creates the suppression bug: the second
# deleted label is exactly the one nobody would notice.
if [ "$N_MISSING" -gt 0 ]; then
    emit ""
    emit "### Declared but absent from the repo (${N_MISSING}) — this run FAILS"
    emit ""
    emit "Every \`gh issue edit --add-label\` naming one of these fails, and a failed"
    emit "add after a landed remove leaves an in-flight issue with no status label at"
    emit "all (#636/#921). Either recreate the label, or update the \`labels:\` block"
    emit "in the owning \`metadata.yml\` and the prose that names it."
    emit ""
    command printf '%s\n' "$MISSING" | while IFS= read -r lbl; do
        [ -n "$lbl" ] || continue
        emit "- \`$(md_safe "$lbl")\`"
    done
fi

if [ "$N_EXTRA" -gt 0 ]; then
    emit ""
    emit "### Present in the repo but undeclared (${N_EXTRA}) — this run FAILS"
    emit ""
    emit "A \`status/*\` label exists that no \`metadata.yml\` declares, so the offline"
    emit "gate cannot validate references to it and no skill documents what it means."
    emit "Either declare it, or delete it from the repo."
    emit ""
    command printf '%s\n' "$EXTRA" | while IFS= read -r lbl; do
        [ -n "$lbl" ] || continue
        emit "- \`$(md_safe "$lbl")\`"
    done
fi

if [ "$N_MISSING" -gt 0 ] || [ "$N_EXTRA" -gt 0 ]; then
    exit 1
fi

emit ""
emit "Declared and live \`status/*\` vocabularies agree. No drift."
exit 0
