#!/usr/bin/env bash
# ship-issue review-lens sizing scanner behavioral gate (issue #695).
#
# The adversarial pre-PR review had no size lens: a PR could add 900 lines to an
# already-oversized file and pass clean. sizing.{py,sh} supplies those
# candidates. This gate pins the behavior that makes the lens survivable.
#
# THE CENTRAL PROPERTY (AC4) is GROWTH-AWARENESS, and it is the reason this is a
# new scanner rather than a call into check-decomposition. An audit lens asks "is
# this file too long?"; a per-PR lens must ask "did THIS diff make it worse?",
# because a one-line touch to a pre-existing 1,200-line file is not the author's
# debt. A reviewer that blocks on pre-existing size gets turned off within a week,
# and then catches nothing at all. So the disposition table is the contract:
#
#   crossed a threshold because of this diff -> MEDIUM/HIGH, blocking-eligible
#   already over, material growth (>= 50)    -> MEDIUM,      blocking-eligible
#   already over, trivial growth             -> LOW,         informational only
#   no numstat supplied at all               -> LOW,         informational only
#
# Every case is asserted against BOTH the Python primary (sizing.py) and the bash
# fallback (SIZING_FORCE_BASH=1 sizing.sh) — free parity reinforcement on top of
# validate-python-ports.sh's whole-corpus diff, and the only place the two impls
# are compared on the GROWTH branch specifically.
#
# MUTATION-VERIFIED (the #221/#663 precedent). Each rule below was proven to be
# genuinely tested by transiently breaking it and confirming this gate goes red,
# then reverting. Per the mutation-round-finds-the-untested-rule lesson the round
# targets every RULE, not merely every test — the rule with zero failures is the
# one the round exists to find. The mutations checked:
#   growth guard  — `crossed` forced True unconditionally  -> red (10 -> 9)
#   growth guard  — `material` forced True unconditionally -> red (10 -> 9)
#   per-language  — PER_LANG_THRESHOLDS lookup disabled    -> red (10 -> 9)
#   decline path  — decline reason arm swapped             -> red (10 -> 9)
#   split shape   — split_shape() collapsed to "split it"  -> red (10 -> 6)
#
# The #724 prose-classification round (five mutations, each reverted after):
#   classification — bloat_spec() forced to None            -> red (23 -> 20)
#   arm order      — companion glob hoisted above SKILL.md  -> red (23 -> 22)
#   disposition    — `crossed` forced True (flat grading)   -> red (23 -> 20)
#   one verdict    — the #701 early `return` removed        -> red (23 -> 22)
#   fall-through   — docs arm widened to every *.md         -> red (23 -> 21)
#   category       — emit() category hardcoded ai-file-bloat -> red (25 -> 24)
#   prose material — `material` forced False in scan_prose   -> red (25 -> 24)
#   bundle kind    — bundle_kind() forced ""                 -> red (25 -> 24)
#
# THAT ROUND PAID FOR ITSELF TOO. The one-verdict mutation initially SURVIVED,
# and the cause was a test that could not fail: the assertion rode the 500-line
# agent fixture, which is UNDER the generic 700 md warning, so the production-LOC
# path returned early on its own and the guard being removed changed nothing.
# Diagnosed as a real gap rather than a no-op by reproducing the double row on a
# larger file; see test_classified_prose_gets_exactly_one_verdict, which is sized
# at 900 lines so both paths genuinely compete.
#
# THE ROUND PAID FOR ITSELF. The decline-reason mutation initially SURVIVED, and
# the reason was a defect in this file rather than a missing case: `run_scan` was
# called in a command substitution, so the bash-vs-python assertion inside it ran
# in a SUBSHELL and could never flip the parent's TEST_STATUS. The parity check
# was inert — it could not fail, which reads identically to always passing. See
# the `run_scan`/`assert_parity` split below, which is what makes it real.
#
# The #756 plan-lens round and its surviving-mutation story live with the tests
# they cover, in tests/validate-plan-lens.sh.
#
# Pure bash + coreutils; no node/jq. Full /usr/bin/* paths per project shell
# convention. Uses the shared harness assertions.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

SIZING_SH="$REPO_ROOT/plugins/workflow/skills/ship-issue/sizing.sh"
SIZING_PY="$REPO_ROOT/plugins/workflow/skills/ship-issue/sizing.py"

# PHYSICAL path: macOS $TMPDIR is under /var, a symlink to /private/var, so
# `mktemp -d` returns /var/... while git and realpath-based code resolve the
# same dir to /private/var/... Any prefix match between the two spellings
# fails, silently dropping rows or refusing valid paths (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

test_suite "ship-issue review-lens sizing scanner (#695)"

HAVE_PY=0
if command -v python3 >/dev/null 2>&1 &&
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    HAVE_PY=1
fi

# make_py_file PATH NDEFS — a Python file with NDEFS trivial top-level defs.
# Each def contributes 2 production lines, so production LOC ~= 2 * NDEFS. Sized
# by parameter rather than by a fixed fixture so a threshold change here is a
# one-number edit rather than a fixture rewrite.
make_py_file() {
    local path="$1" ndefs="$2" i
    : >"$path"
    i=0
    while [ "$i" -lt "$ndefs" ]; do
        command printf 'def unit_%d(x):\n    return x + %d\n' "$i" "$i" >>"$path"
        i=$((i + 1))
    done
}

# make_numstat PATH FILE ADDED — a one-row `git diff --numstat` sidecar.
make_numstat() {
    command printf '%s\t0\t%s\n' "$3" "$2" >"$1"
}

# run_scan FILE_LIST [NUMSTAT] — run BOTH impls and leave the output in the
# GLOBAL `SCAN_OUT`, with parity recorded in `SCAN_PARITY` ("ok" | "drift").
#
# WHY A GLOBAL AND NOT AN ECHO. The obvious shape — capturing the helper in a
# command substitution, with the parity assertion inside it — is BROKEN here:
# command substitution runs the helper in a SUBSHELL, so an assertion that flips
# TEST_STATUS flips it in a child process that then exits. The parent's counters
# never see it and the parity check is silently inert — it can never fail, which
# is indistinguishable from always passing. (Found by the mutation round: a
# tampered decline-reason produced genuine bash/python drift and this suite
# stayed green.) Assigning to a global keeps every assertion in the caller's
# shell, where TEST_STATUS is real.
run_scan() {
    local list="$1" numstat="${2:-}" py_out
    SCAN_PARITY="ok"
    SCAN_OUT="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" "$list" $numstat 2>&1 || true)"
    if [ "$HAVE_PY" = "1" ]; then
        py_out="$(command python3 "$SIZING_PY" "$list" $numstat 2>&1 || true)"
        [ "$SCAN_OUT" = "$py_out" ] || SCAN_PARITY="drift"
        SCAN_PY_OUT="$py_out"
    fi
}

# assert_parity — every case asserts bash==python for free. Called in the test
# body (NOT inside run_scan) so the failure lands in the caller's TEST_STATUS.
assert_parity() {
    [ "$HAVE_PY" = "1" ] || return 0
    if [ "$SCAN_PARITY" != "ok" ]; then
        _fail "bash and python impls disagree (parity drift)" \
            "The TSV contract is the language boundary — a port is a drop-in only while the output matches." \
            "bash: $SCAN_OUT" "python: $SCAN_PY_OUT"
    fi
}

# A file that is comfortably over the 500-LOC default warning threshold.
setup_over_threshold() {
    OVER_FILE="$WORKDIR/big.py"
    make_py_file "$OVER_FILE" 320 # ~640 production LOC
    LIST="$WORKDIR/files.txt"
    command printf '%s\n' "$OVER_FILE" >"$LIST"
}

# --- AC4: a one-line touch to a pre-existing oversized file does NOT block ----
# THE headline acceptance criterion. Asserted on the CERTAINTY, not merely on
# "some row was emitted": the scanner is SUPPOSED to speak here (silence would be
# indistinguishable from "not examined"), it just must not speak in a
# blocking-eligible voice. Checking only for the absence of a row would pass if
# the whole scanner were deleted.
test_trivial_touch_is_not_blocking() {
    setup_over_threshold
    local numstat="$WORKDIR/ns-trivial.txt" out
    make_numstat "$numstat" "$OVER_FILE" 1
    run_scan "$LIST" "$numstat"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "file-length" "a trivial touch still reports the file (not silence)"
    assert_contains "$out" "pre-existing size" "the evidence names the size as pre-existing"
    assert_contains "$out" "not this PR" "the evidence says whose debt it is not"

    # The load-bearing assertion: the file-length row is LOW, never MEDIUM/HIGH.
    local row
    row="$(command printf '%s\n' "$out" | command grep -F 'file-length' || true)"
    assert_not_empty "$row" "a file-length row exists to check the certainty of"
    case "$row" in
        *"	LOW") : ;;
        *) _fail "trivial touch produced a blocking-eligible file-length row" \
            "A one-line touch to a pre-existing oversized file must be LOW/informational (AC4)." \
            "$row" ;;
    esac
}

# --- AC4: a diff that PUSHES a file over the threshold IS actionable ----------
# The counter-case. Without it the previous test passes trivially by having the
# scanner rate everything LOW — the gate-and-evidence-converge tautology.
test_crossing_the_threshold_is_actionable() {
    setup_over_threshold
    local numstat="$WORKDIR/ns-cross.txt" out row
    # 600 added lines: prior = 640 - 600 = 40, comfortably under the 500 warning,
    # so this diff is what pushed it over.
    make_numstat "$numstat" "$OVER_FILE" 600
    run_scan "$LIST" "$numstat"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "pushed it over" "the evidence says the diff crossed the threshold"
    row="$(command printf '%s\n' "$out" | command grep -F 'file-length' || true)"
    assert_not_empty "$row" "a file-length row exists"
    case "$row" in
        *"	LOW") _fail "a threshold-crossing diff was rated LOW" \
            "A diff that pushes a file over the review threshold must be blocking-eligible (MEDIUM/HIGH)." \
            "$row" ;;
        *) : ;;
    esac
}

# --- AC4: material growth on an already-over file is actionable ---------------
test_material_growth_is_actionable() {
    setup_over_threshold
    local numstat="$WORKDIR/ns-material.txt" out row
    # 120 added: over the 50-line materiality floor, but prior (640-120=520) was
    # already over the 500 warning — so this is the "already over" arm, NOT the
    # crossing arm. Asserting the distinct evidence string keeps the two arms
    # from silently collapsing into one.
    make_numstat "$numstat" "$OVER_FILE" 120
    run_scan "$LIST" "$numstat"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "already over before this diff" "the evidence names the already-over arm"
    row="$(command printf '%s\n' "$out" | command grep -F 'file-length' || true)"
    case "$row" in
        *"	MEDIUM") : ;;
        *) _fail "material growth on an already-over file was not MEDIUM" \
            "Adding 120 lines to an oversized file is this PR's business (AC4)." "$row" ;;
    esac
}

# --- the materiality floor is a real boundary, not decoration ----------------
# Pins REVIEW_GROWTH_MIN_ADDED as the thing that separates the two dispositions.
# Without this, removing the floor entirely would still pass every test above.
test_materiality_floor_is_honored() {
    setup_over_threshold
    local numstat="$WORKDIR/ns-floor.txt" out
    make_numstat "$numstat" "$OVER_FILE" 10
    REVIEW_GROWTH_MIN_ADDED=5 run_scan "$LIST" "$numstat"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "already over before this diff" \
        "lowering the floor below the added count promotes the row to actionable"

    REVIEW_GROWTH_MIN_ADDED=500 run_scan "$LIST" "$numstat"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "pre-existing size" \
        "raising the floor above the added count demotes the row to informational"
}

# --- AC5: declining is preserved end-to-end ----------------------------------
# A long-but-cohesive file yields a RECORDED REASON, not silence and not a nag.
test_decline_records_a_reason() {
    local f="$WORKDIR/cohesive.py" list="$WORKDIR/cohesive-list.txt" out
    # One class, many methods: over threshold, but a single cohesive top-level
    # unit — the case where "split it" is the wrong advice.
    {
        command printf 'class OneBigThing:\n'
        i=0
        while [ "$i" -lt 320 ]; do
            command printf '    def m_%d(self):\n        return %d\n' "$i" "$i"
            i=$((i + 1))
        done
    } >"$f"
    command printf '%s\n' "$f" >"$list"

    local numstat="$WORKDIR/ns-decline.txt"
    make_numstat "$numstat" "$f" 1
    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "decomposition-seam" "a declined file still emits a seam row"
    assert_contains "$out" "declined:" "the decline is explicit"
    assert_contains "$out" "single cohesive unit" "the decline names WHY it declined"
}

# --- .d.ts declines in the REVIEW lens too (#726) ----------------------------
# This lens gates its shape row on diff GROWTH (`crossed || material`), not on
# `seams == 0` the way the audit lens does. So the `.d.ts` suppression had to be
# stated here separately — `(crossed || material) && !is_decl_file(path)` — and
# that conjunct has NO audit-lens analog, which means
# tests/validate-decomposition-detectors.sh structurally cannot cover it.
#
# Nor can the parity corpus: it asserts sizing.py == sizing.sh, so dropping the
# guard from BOTH impls in one commit keeps every existing gate green
# ([[parity-gate-hides-shared-defect]] — same-output is not same-intent). This
# is the behavioral assertion that actually pins the intent.
test_declaration_file_declines_in_review_lens() {
    local f="$WORKDIR/api.d.ts" list="$WORKDIR/dts-list.txt"
    local numstat="$WORKDIR/ns-dts.txt" out i

    # A clusterable Api* family, large enough to be well over threshold, and
    # handed MATERIAL growth so the shape branch is the one it would otherwise
    # take. Without the guard this emits "split shape for ts: types/ dir ...".
    : >"$f"
    i=0
    while [ "$i" -lt 400 ]; do
        command printf 'export declare interface ApiThing%d {\n  id: string;\n}\n' "$i" >>"$f"
        i=$((i + 1))
    done
    command printf '%s\n' "$f" >"$list"
    make_numstat "$numstat" "$f" 1200
    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "declined: type declaration file — no runtime units to extract" \
        "review lens: a .d.ts declines with the declaration-file reason (#726)"
    assert_not_contains "$out" "split shape for" \
        "review lens: a .d.ts emits NO shape row despite material growth (#726)"

    # Case-insensitivity of the DECLINE PREDICATE, which both impls document as
    # load-bearing ("the same target must decide alike in every spelling") and
    # which nothing pinned behaviorally. Drop tolower()/.lower() from either
    # is_decl_file and this goes red.
    #
    # Asserted through assert_parity like every other case here, as of #754.
    # It could not be, before: a mixed-case EXTENSION diverged between the two
    # runtimes for an unrelated, PRE-EXISTING reason — lang_of lowercased while
    # the shell `case` matched literally, so `.D.TS` segmented as ts under python
    # and as no-language under bash — so this block asserted the decline per-impl
    # to avoid absorbing that defect into a #726 test. #754 made the extension
    # dispatch case-insensitive in both runtimes, which is exactly the condition
    # that workaround was waiting on, so the two per-impl assertions collapse
    # back into one parity assertion and this fixture now pins BOTH properties at
    # once: the predicate is case-insensitive, AND the two runtimes agree about
    # what `.D.TS` is.
    local u="$WORKDIR/Weird.D.TS" ulist="$WORKDIR/uc-list.txt" uns="$WORKDIR/ns-uc.txt"
    command cp "$f" "$u"
    command printf '%s\n' "$u" >"$ulist"
    make_numstat "$uns" "$u" 1200
    run_scan "$ulist" "$uns"
    assert_parity

    assert_contains "$SCAN_OUT" "declined: type declaration file — no runtime units to extract" \
        "review lens: .D.TS declines like .d.ts (case-insensitive, #726/#754)"

    # Counter-fixture, and it is what makes the assertions above non-vacuous: a
    # BYTE-IDENTICAL body under a plain .ts name takes the shape branch instead.
    # The path is the only variable — `declare` is kept here deliberately so the
    # contrast isolates the suffix predicate and nothing else. Without this pair,
    # a suppression firing on every ts file (or on nothing) would look the same.
    local g="$WORKDIR/plain.ts" glist="$WORKDIR/ts-list.txt" gns="$WORKDIR/ns-ts.txt"
    command cp "$f" "$g"
    command printf '%s\n' "$g" >"$glist"
    make_numstat "$gns" "$g" 1200
    run_scan "$glist" "$gns"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "split shape for ts: types/ dir split by domain" \
        "review lens: the same content as .ts DOES get the ts shape row (#726)"
    assert_not_contains "$out" "type declaration file" \
        "review lens: a plain .ts is not treated as a declaration file (#726)"

    # `.tsx` shares the ts language key, and that EXT_LANG/case arm was
    # otherwise asserted only by inspection — no scan drove a .tsx path.
    local x="$WORKDIR/widget.tsx" xlist="$WORKDIR/tsx-list.txt" xns="$WORKDIR/ns-tsx.txt"
    command cp "$f" "$x"
    command printf '%s\n' "$x" >"$xlist"
    make_numstat "$xns" "$x" 1200
    run_scan "$xlist" "$xns"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "split shape for ts: types/ dir split by domain" \
        "review lens: .tsx resolves to the ts language key like .ts (#726)"
}

# --- a whitespace-heavy diff cannot fake a threshold crossing ----------------
# `prior = production - added` compares two different units: numstat counts RAW
# insertions (blanks and comments included) while `production` excludes them. So
# the subtraction over-subtracts, `prior` errs LOW, and the error pushes toward
# the LOUDEST disposition — the opposite of what the code comment claimed.
#
# The fixture is a reformat bundled with a small real change: a file already far
# past the HIGH threshold receives ~900 blank lines and a handful of production
# lines. Before the clamp, `prior` went negative, `crossed` fired, and the
# scanner reported a HIGH "this diff pushed it over" against a file that was
# already 851 LOC — the exact case AC4 exists to keep quiet, reported in the
# loudest voice available.
#
# Asserts the EVIDENCE STRING, not merely the certainty: "already over before
# this diff" and "pushed it over" are the two arms in question, and a certainty
# check alone would pass if the row were demoted for some unrelated reason.
test_whitespace_heavy_diff_does_not_fake_a_crossing() {
    local f="$WORKDIR/reformat.py" list="$WORKDIR/reformat-list.txt" numstat="$WORKDIR/ns-reformat.txt"
    local out i
    : >"$f"
    i=0
    # ~856 production LOC — already well past the 800 py HIGH threshold.
    while [ "$i" -lt 428 ]; do
        command printf 'def u_%d(x):\n    return %d\n' "$i" "$i" >>"$f"
        i=$((i + 1))
    done
    # ...plus 900 blank lines the reformat introduced.
    i=0
    while [ "$i" -lt 900 ]; do
        command printf '\n' >>"$f"
        i=$((i + 1))
    done
    command printf '%s\n' "$f" >"$list"
    make_numstat "$numstat" "$f" 905

    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "already over before this diff" \
        "a whitespace-heavy diff on an already-oversized file takes the quiet arm"
    assert_not_contains "$out" "pushed it over" \
        "raw insertion count cannot manufacture a threshold crossing"
}

# --- an over-threshold file with no segmenter still gets a seam row ----------
# `.rb`/`.java`/`.c` are scanned (none are in SKIP_EXTS) but have no segmenter,
# so `lang` is empty. Gating the split-shape emit on a truthy `lang` dropped BOTH
# arms for such a file — the shape arm for want of a language, the decline arm
# for want of a quiet disposition — so an ACTIONABLE oversized file produced a
# file-length row and no decomposition-seam row at all, withholding from the
# review dimension the one thing it consumes.
test_unknown_language_still_emits_a_seam_row() {
    local f="$WORKDIR/big.rb" list="$WORKDIR/rb-list.txt" numstat="$WORKDIR/ns-rb.txt" out i
    : >"$f"
    i=0
    while [ "$i" -lt 700 ]; do
        command printf 'def unit_%d\n  %d\nend\n' "$i" "$i" >>"$f"
        i=$((i + 1))
    done
    command printf '%s\n' "$f" >"$list"
    make_numstat "$numstat" "$f" 1500

    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "file-length" "an unsegmented language is still sized"
    assert_contains "$out" "decomposition-seam" \
        "an actionable file always yields a seam row, segmenter or not"
    assert_contains "$out" "sibling module" "the generic fallback names a real destination"
}

# --- renamed files keep their growth signal ----------------------------------
# `git diff --numstat` does NOT print a plain path for a renamed file. It prints
# the rename, in one of two shapes:
#
#     old.py => new.py          (whole path changed)
#     a/{x => y}/f.py           (one path segment changed)
#
# while `git diff --name-only` — the caller's file list — carries the plain
# post-rename path. An exact string match between the two therefore MISSES every
# renamed file: its added-count silently reads 0, `crossed`/`material` can never
# fire, and it is reported at the quiet LOW disposition no matter how much the
# diff actually added. A rename plus a large addition is exactly the case the
# size lens exists for, and it was the one guaranteed to stay silent.
#
# Both shapes are asserted, because they are resolved by DIFFERENT code paths
# (brace-splice vs after-the-arrow); a fixture for one proves nothing about the
# other. The assertion is on "pushed it over" rather than merely on some row
# being emitted — a row appears either way, and only the growth-graded evidence
# distinguishes a resolved rename from an unresolved one.
test_renamed_file_keeps_its_growth_signal() {
    setup_over_threshold
    local numstat="$WORKDIR/ns-rename.txt" out

    # Shape 1: whole path changed.
    command printf '600\t0\told-name.py => %s\n' "$OVER_FILE" >"$numstat"
    run_scan "$LIST" "$numstat"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "pushed it over" \
        "a plain-arrow rename resolves to its post-rename path (growth preserved)"
    assert_not_contains "$out" "pre-existing size" \
        "a renamed file is not misread as untouched"

    # Shape 2: one path segment changed. Built from the fixture's own directory
    # so the spliced result is genuinely the file on disk, not a lookalike.
    local dir base
    dir="${OVER_FILE%/*}"
    base="${OVER_FILE##*/}"
    command printf '600\t0\t%s/{oldsub => }%s\n' "$dir" "$base" >"$numstat"
    run_scan "$LIST" "$numstat"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "pushed it over" \
        "a brace-form rename resolves to its post-rename path (growth preserved)"
}

# --- AC5: the OTHER decline reasons ------------------------------------------
# decline_reason() has four branches and only "single cohesive unit" was covered
# above. The remaining three are NOT protected by any other gate: unlike the
# loc-helpers/loc-measure regions, decline_reason is independently authored in
# sizing.py and sizing.sh (and again in check-decomposition), so a regression in
# one branch is invisible to the sentinel sync gate, and the ports-gate corpus
# contains no generated, majority-comment, or multi-unit-long fixture to catch it.
#
# Each case is engineered so exactly ONE branch can win, and each asserts the
# reason TEXT — the branches are ordered, so asserting merely "a decline was
# emitted" would pass with the arms permuted.
test_generated_file_decline_reason() {
    local f="$WORKDIR/gen.py" list="$WORKDIR/gen-list.txt" numstat="$WORKDIR/ns-gen.txt" out i
    {
        command printf '# Code generated by protoc. DO NOT EDIT.\n'
        i=0
        while [ "$i" -lt 320 ]; do
            command printf 'def unit_%d(x):\n    return x + %d\n' "$i" "$i"
            i=$((i + 1))
        done
    } >"$f"
    command printf '%s\n' "$f" >"$list"
    make_numstat "$numstat" "$f" 1
    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "generated file" "a generated marker wins over every later branch"
    assert_not_contains "$out" "single cohesive unit" "the generated branch is not confused with the cohesive one"
}

test_majority_comment_decline_reason() {
    local f="$WORKDIR/prose.py" list="$WORKDIR/prose-list.txt" numstat="$WORKDIR/ns-prose.txt" out i
    # >2 units (so the cohesive branch cannot win) and >=50% comment lines.
    : >"$f"
    i=0
    while [ "$i" -lt 320 ]; do
        command printf '# explanatory line %d\n# second explanatory line %d\ndef unit_%d(x):\n    return x + %d\n' \
            "$i" "$i" "$i" "$i" >>"$f"
        i=$((i + 1))
    done
    command printf '%s\n' "$f" >"$list"
    make_numstat "$numstat" "$f" 1
    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "majority prose/comment" "a half-comment file declines as documentation, not logic"
}

test_mutually_referential_decline_reason() {
    local f="$WORKDIR/mutual.py" list="$WORKDIR/mutual-list.txt" numstat="$WORKDIR/ns-mutual.txt" out i
    # Many units, few comments, no generated marker — the fallback branch.
    : >"$f"
    i=0
    while [ "$i" -lt 320 ]; do
        command printf 'def unit_%d(x):\n    return x + %d\n' "$i" "$i" >>"$f"
        i=$((i + 1))
    done
    command printf '%s\n' "$f" >"$list"
    make_numstat "$numstat" "$f" 1
    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "no low-coupling seam found" "a long multi-unit file falls through to the seam-less reason"
    assert_not_contains "$out" "majority prose/comment" "a code-heavy file is not called documentation"
}

# --- the markdown arm --------------------------------------------------------
# The language the surrounding prose calls the case that "matters most" had ZERO
# coverage here: md thresholds (700/1000), heading-based segmentation and the
# progressive-disclosure shape were all unexercised. Prose is this repo's largest
# and fastest-churning surface (#589), so an unsized markdown arm is the most
# consequential silent gap the scanner could have.
test_markdown_arm_is_sized_and_shaped() {
    local f="$WORKDIR/big.md" list="$WORKDIR/md-list.txt" numstat="$WORKDIR/ns-md.txt" out i
    : >"$f"
    i=0
    while [ "$i" -lt 400 ]; do
        command printf '## Section %d\n\nBody line for section %d.\n' "$i" "$i" >>"$f"
        i=$((i + 1))
    done
    command printf '%s\n' "$f" >"$list"
    make_numstat "$numstat" "$f" 900
    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "big.md" "markdown is sized, not skipped as a data file"
    assert_contains "$out" "split shape for md" "the seam row names the markdown arm"
    assert_contains "$out" "progressive disclosure" "markdown guidance is progressive disclosure (#589)"
    assert_contains "$out" "one-line pointer" "the guidance says to leave a pointer behind"
}

# --- AC7: split guidance is language-shaped ----------------------------------
# The advice must match how the segmenters already work, or it is generic noise.
test_split_shape_is_language_shaped() {
    local f="$WORKDIR/grow.sh" list="$WORKDIR/sh-list.txt" numstat="$WORKDIR/ns-sh.txt" out
    : >"$f"
    i=0
    while [ "$i" -lt 400 ]; do
        command printf 'fn_%d() {\n    echo %d\n}\n' "$i" "$i" >>"$f"
        i=$((i + 1))
    done
    command printf '%s\n' "$f" >"$list"
    make_numstat "$numstat" "$f" 900
    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "split shape for sh" "the seam row names the language"
    assert_contains "$out" "sourced fragment" "shell guidance is the repo's split-suite convention (#564)"
    assert_not_contains "$out" "barrel index.ts" "shell guidance is not the JS shape"
}

# --- every SPLIT_SHAPE arm is reachable and distinct --------------------------
# The table has six arms and only `sh` and `md` are asserted above. An arm is
# cheap to get wrong (a copy-paste leaving two languages sharing one string) and
# nothing else would notice. Asserting each language gets ITS OWN string also
# pins distinctness, which a per-arm "contains something" check would not.
test_every_split_shape_arm_is_language_specific() {
    local ext lang expect f list numstat out i
    # ext:lang:expected-substring — one entry per SPLIT_SHAPE arm.
    for entry in \
        "py:py:__init__.py" \
        "js:js:barrel index.ts" \
        "ts:ts:types/ dir split by domain" \
        "rs:rs:mod.rs" \
        "go:go:same package"; do
        ext="${entry%%:*}"
        lang="${entry#*:}"
        lang="${lang%%:*}"
        expect="${entry##*:}"

        f="$WORKDIR/shape.$ext"
        list="$WORKDIR/shape-list.txt"
        numstat="$WORKDIR/ns-shape.txt"
        : >"$f"
        i=0
        # 500 units x 2-3 lines clears even the strictest per-language pair.
        while [ "$i" -lt 500 ]; do
            case "$ext" in
                py) command printf 'def unit_%d(x):\n    return x + %d\n' "$i" "$i" >>"$f" ;;
                js) command printf 'function unit_%d(x) {\n  return x + %d;\n}\n' "$i" "$i" >>"$f" ;;
                # TYPE-level units (#726), so the ts arm is reached through the
                # forms only its own segmenter matches — a function fixture here
                # would be caught by the js arm too and prove nothing about ts.
                ts) command printf 'export interface Unit%d {\n  a: string;\n}\n' "$i" >>"$f" ;;
                rs) command printf 'fn unit_%d() {\n    let _ = %d;\n}\n' "$i" "$i" >>"$f" ;;
                go) command printf 'func unit_%d() int {\n    return %d\n}\n' "$i" "$i" >>"$f" ;;
            esac
            i=$((i + 1))
        done
        command printf '%s\n' "$f" >"$list"
        make_numstat "$numstat" "$f" 1200
        run_scan "$list" "$numstat"
        assert_parity
        out="$SCAN_OUT"
        assert_contains "$out" "split shape for ${lang}" "the ${lang} arm names its language"
        assert_contains "$out" "$expect" "the ${lang} arm gives ${lang}-shaped guidance"
    done
}

# --- per-language thresholds actually differ ---------------------------------
# A 500-line Rust file and a 500-line shell script are not the same claim. This
# pins that the per-language table is CONSULTED, not merely present: the same
# production LOC must be over the Rust threshold and under the shell one.
test_per_language_thresholds_differ() {
    local rs="$WORKDIR/mid.rs" sh="$WORKDIR/mid.sh"
    local list="$WORKDIR/lang-list.txt" out
    # 600 production LOC each (200 units x 3 lines): over the Rust 400 warning,
    # under the shell 700 warning. The size is chosen to sit BETWEEN the two
    # per-language pairs — that gap is the whole property under test, so a
    # fixture over both (or under both) would pass with the table gutted.
    : >"$rs"
    : >"$sh"
    i=0
    while [ "$i" -lt 200 ]; do
        command printf 'fn unit_%d() {\n    let _ = %d;\n}\n' "$i" "$i" >>"$rs"
        command printf 'fn_%d() {\n    echo %d\n}\n' "$i" "$i" >>"$sh"
        i=$((i + 1))
    done
    command printf '%s\n%s\n' "$rs" "$sh" >"$list"
    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "mid.rs" "the Rust file is over its (stricter) 400 threshold"
    assert_not_contains "$out" "mid.sh" "the same size shell file is under its 700 threshold"
}

# --- #728: Swift is modeled in the REVIEW lens too ---------------------------
# The audit lens has its own coverage (validate-decomposition-detectors.sh); this
# is the other half of "modeled in BOTH lenses". Before #728, lang_of() returned
# "" for a .swift path here as well, so a Swift file was sized with no comment
# model, no test exclusion, and no segmenter.
#
# The threshold assertion uses the SAME between-the-pairs gap trick as
# test_per_language_thresholds_differ above: 600 production LOC is over Swift's
# decided 400 warning and under the shell 700, so a gutted per_language table
# (Swift falling through to the 500/800 default, or to no entry at all) changes
# the verdict. A fixture over every pair would pass with the entry deleted.
test_swift_is_modeled_in_the_review_lens() {
    # TWO name families, not one: a single family spanning the whole file has no
    # low-coupling seam to cut and declines, which would leave the split-shape
    # assertion below with no seam row to attach to.
    local sw="$WORKDIR/mid.swift" list="$WORKDIR/swift-list.txt" out i
    : >"$sw"
    i=0
    while [ "$i" -lt 100 ]; do
        command printf 'public struct UserThing%d {\n    let a: Int\n}\n' "$i" >>"$sw"
        i=$((i + 1))
    done
    i=0
    while [ "$i" -lt 100 ]; do
        command printf 'public struct OrderThing%d {\n    let b: Int\n}\n' "$i" >>"$sw"
        i=$((i + 1))
    done
    command printf '%s\n' "$sw" >"$list"
    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"

    # The THRESHOLD ITSELF is asserted, not merely that a row fired. At 600 LOC
    # this file is over the default 500 pair too, so "a row appeared" passes
    # with the per_language entry deleted — which is exactly what a mutation
    # round proved: gutting the swift 400/700 pair SURVIVED an earlier draft of
    # this test. The rendered "(>400 warning)" is the only observable that
    # distinguishes the decided pair from the fallthrough.
    assert_contains "$out" "(>400 warning)" \
        "swift uses its DECIDED 400 warning, not the 500 default (#728)"
    assert_contains "$out" "mid.swift" "a 600-LOC Swift file is over its decided 400 warning (#728)"
    assert_contains "$out" "200 top-level units" "the review lens segments Swift, not just sizes it (#728)"

    # The HIGH half of the pair needs its own fixture: 600 LOC is under both
    # 700 (swift) and 800 (default), so nothing above can see a mutated high
    # value. 750 sits between them.
    local swhi="$WORKDIR/high.swift" hilist="$WORKDIR/swift-high.txt"
    : >"$swhi"
    i=0
    while [ "$i" -lt 250 ]; do
        command printf 'public struct HighThing%d {\n    let a: Int\n}\n' "$i" >>"$swhi"
        i=$((i + 1))
    done
    command printf '%s\n' "$swhi" >"$hilist"
    run_scan "$hilist"
    assert_parity
    assert_contains "$SCAN_OUT" "(>700 high)" \
        "swift uses its DECIDED 700 high, not the 800 default (#728)"

    # The shape row is gated on a GROWTH signal (`crossed or material`), so it
    # needs a numstat sidecar — this lens deliberately stays quiet about how to
    # split a file the diff did not meaningfully grow. Without the sidecar the
    # run above takes the decline branch and the shape assertion would be
    # testing the wrong branch.
    local ns="$WORKDIR/ns-swift.txt"
    make_numstat "$ns" "$sw" 200
    run_scan "$list" "$ns"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "extensions in separate files" \
        "the review lens emits the Swift split shape on a grown file (#728)"

    # Comment model + both test conventions, asserted through the production
    # NUMBER — the quantity a threshold verdict actually reads. Padding keeps
    # the file over threshold so a row exists to read at all.
    local sw2="$WORKDIR/mixed.swift"
    {
        command printf '/// Doc line one.\n/// Doc line two.\n'
        command printf '@Test\nfunc swiftTestingUnit() {\n    work()\n}\n'
        command printf 'func testXCTestUnit() {\n    work()\n}\n'
        i=0
        while [ "$i" -lt 200 ]; do
            command printf 'public struct PadThing%d {\n    let a: Int\n}\n' "$i"
            i=$((i + 1))
        done
    } >"$sw2"
    command printf '%s\n' "$sw2" >"$list"
    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"

    # 609 total - 2 comment - 6 test-excluded = 601 production.
    assert_contains "$out" "601 production LOC" \
        "swift: /// doc comments and both test conventions leave 601 production LOC (#728)"
    assert_contains "$out" "2 comment" "swift: the two /// lines count as comments (#728)"
    assert_contains "$out" "6 test-excluded" \
        "swift: both test conventions are excluded in the review lens (#728)"
}

# --- #727: the Rust/Go segmenter fixes reach the REVIEW lens too -------------
# The audit lens has thorough coverage in validate-decomposition-detectors.sh,
# but every one of those cases drives patterns.{py,sh}. sizing.{py,sh} carry the
# same logic through the shared regions — and validate-shared-scanner-sync.sh
# proves the TEXT is identical, not that this lens's own scan_file() consumes
# the new unit counts correctly ([[parity-gate-hides-shared-defect]]: three
# copies wrong the same way compare equal). Same gap the Swift case above closes
# for #728, and the split-verify cases close for that tool.
#
# Every assertion keys on a NUMBER the pre-#727 code could not produce.
test_rust_go_segmenters_reach_the_review_lens() {
    local rs="$WORKDIR/impls.rs" go="$WORKDIR/methods.go"
    local list="$WORKDIR/rsgo-list.txt" out i

    # 150 impl blocks on one type: 600 production LOC, over the Rust 400 warning.
    # Pre-#727 the `impl Trait for` arm captured the TRAIT, so these scattered
    # across 150 families instead of clustering into one.
    : >"$rs"
    i=0
    while [ "$i" -lt 150 ]; do
        command printf 'impl Trait%d for Holder {\n    fn go(&self) {}\n}\n' "$i" >>"$rs"
        i=$((i + 1))
    done
    command printf '%s\n' "$rs" >"$list"
    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"
    # 150 units is only reachable if impl is segmented AND stays ONE unit each:
    # invisible would give 0, method-level segmentation would give 300.
    assert_contains "$out" "150 top-level units" \
        "rust: the review lens segments impl blocks, one unit each (#727)"
    assert_contains "$out" "(>400 warning)" \
        "rust: the review lens applies the decided Rust threshold to a segmented file"

    # 120 receiver methods on one type. Pre-#727 a method matched NOTHING — the
    # `(` fails the identifier class — so this file measured 0 units and was
    # declined as a single cohesive unit.
    # 150 methods x 3 lines + package = 451 production LOC, over the Go 400
    # warning. Sized past the threshold on purpose: under it the lens emits
    # nothing and every assertion below would compare against an empty string,
    # which passes for the wrong reason.
    : >"$go"
    command printf 'package repo\n' >>"$go"
    i=0
    while [ "$i" -lt 150 ]; do
        command printf 'func (r *Repo) Get%d(id string) string {\n\treturn id\n}\n' "$i" >>"$go"
        i=$((i + 1))
    done
    command printf '%s\n' "$go" >"$list"
    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "150 top-level units" \
        "go: the review lens sees receiver methods as units (#727)"
    assert_not_contains "$out" "single cohesive unit" \
        "go: a method-heavy file is no longer mis-declined as cohesive (#727)"

    # A MID-FILE test module must exclude only itself. Pre-#727 the region ran
    # to EOF, so everything after the module vanished from production LOC —
    # the fixture below puts 300 lines of production code AFTER it.
    local mid="$WORKDIR/midregion.rs"
    {
        command printf 'pub fn head_unit() -> u32 {\n    1\n}\n'
        command printf '#[cfg(test)]\nmod tests {\n    #[test]\n    fn t() {}\n}\n'
        i=0
        while [ "$i" -lt 150 ]; do
            command printf 'pub fn tail_%d() -> u32 {\n    %d\n}\n' "$i" "$i"
            i=$((i + 1))
        done
    } >"$mid"
    command printf '%s\n' "$mid" >"$list"
    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"
    # 3 head + 450 tail = 453 production, over the Rust 400 warning; only the
    # 5-line test module is excluded. Running to EOF would leave 3 production
    # LOC — under threshold, so NO row at all, and an assertion against the
    # empty string would have to be written to catch it. Asserting the real
    # number is the stronger form.
    assert_contains "$out" "453 production LOC" \
        "rust: a mid-file test module excludes only itself in the review lens (#727)"
    assert_contains "$out" "5 test-excluded" \
        "rust: exactly the test module is excluded, not everything after it (#727)"
    assert_contains "$out" "151 top-level units" \
        "rust: production units after a mid-file test module still count (#727)"

    # A #[cfg(test)] on a `use` line marks the import, not the unit after it
    # (#1511). Pre-fix `tail_0` read as test code: 150 units, 450 LOC.
    {
        command printf '#[cfg(test)]\nuse std::fmt;\n'
        i=0
        while [ "$i" -lt 151 ]; do
            command printf 'pub fn tail_%d() -> u32 {\n    %d\n}\n' "$i" "$i"
            i=$((i + 1))
        done
    } >"$mid"
    run_scan "$list"
    assert_parity
    assert_contains "$SCAN_OUT" "455 production LOC" \
        "rust: the unit after a #[cfg(test)] use line stays production (#1511)"
    assert_contains "$SCAN_OUT" "151 top-level units" \
        "rust: the unit after a #[cfg(test)] use line still counts (#1511)"

    # Only the last 4 lines are test code: a spent marker excludes nothing, and
    # the real one is read even when it is not first on its line.
    command printf '#[cfg(test)]\nuse std::io;\nthread_local! {\n    static X: u32 = 1;\n}\n#[allow(dead_code)] #[cfg(test)]\nmod tests {\n    fn t_one() {}\n}\n' >>"$mid"
    run_scan "$list"
    assert_parity
    assert_contains "$SCAN_OUT" "460 production LOC" \
        "rust: only the marked module leaves production LOC (#1511)"

    # A marked macro block is test code; the one-line production item is not.
    {
        command printf '#[cfg(test)]\nproptest! {\n    fn p() {}\n}\ncheck!(alpha, 1);\n'
        command cat "$mid"
    } >"$mid.new"
    command mv "$mid.new" "$mid"
    run_scan "$list"
    assert_parity
    assert_contains "$SCAN_OUT" "461 production LOC" \
        "rust: a marked macro block leaves production LOC (#1511)"
}

# An item on the line that CLOSES a multi-line attribute (#1612). The sync gate
# pins fold_line() itself; this pins the lines of sizing.sh that call it. Each
# row reads the folded line in a different place. LOC and UNITS are over 150
# three-line production functions.
test_item_on_the_line_closing_an_attribute() {
    local ext fn label loc units body f list="$WORKDIR/closing-list.txt" i
    while IFS='|' read -r ext label loc units body; do
        f="$WORKDIR/closing.$ext"
        fn=func
        [ "$ext" = rs ] && fn=fn
        {
            command printf '%s head() {\n    1\n}\n%b\n' "$fn" "$body"
            i=1
            while [ "$i" -lt 150 ]; do
                command printf '%s tail_%d() {\n    %d\n}\n' "$fn" "$i" "$i"
                i=$((i + 1))
            done
        } >"$f"
        command printf '%s\n' "$f" >"$list"
        run_scan "$list"
        assert_parity
        assert_contains "$SCAN_OUT" "$loc production LOC" "$ext: $label: production LOC (#1612)"
        assert_contains "$SCAN_OUT" "$units top-level units" "$ext: $label: unit count (#1612)"
    done <<'EOF'
swift|@Test marks the item on its closing line|452|150|@Test(\n    "n"\n) func t() {\n    y()\n}
swift|@available leaves the item in production|455|151|@available(\n    iOS 17, *\n) struct Foo {\n    y()\n}
rs|cfg(test) marks the item on the closing line|450|150|#[cfg(test)] #[allow(\n    dead_code\n)] mod tests {\n    y();\n}
rs|cfg(test) above unindented arguments marks the item|450|150|#[cfg(test)]\n#[allow(\ndead_code\n)] mod tests {\n    y();\n}
rs|a wrapped cfg(test) marks its module|450|150|#[cfg(\n    test\n)] mod tests {\n    y();\n}
rs|a wrapped cfg(test) marks a macro block|450|150|#[cfg(\n    test\n)] proptest! {\n    y();\n}
rs|cfg(test) on an import marks nothing after it|456|150|#[cfg(test)] #[allow(\n    unused\n)] use std::fmt;\ncheck! {\n    y();\n}
rs|cfg(test) marks a macro block on the closing line|450|150|#[cfg(test)] #[allow(\n    unused\n)] proptest! {\n    y();\n}
rs|cfg(test) marks a macro block after a string that ends on its line|450|150|#[cfg(test)] #[doc = "a\n    b"] proptest! {\n    y();\n}
EOF
}

# The bash fallback sources its attribute readers (#1623) and int_env (#1661) from
# sibling fragments. Without either the scan must refuse (exit 2, no row): an empty
# scan at exit 0 reads as clean. The intact copy is the control.
test_missing_fragment_fails_loud() {
    local dir="$WORKDIR/no-attr" f="$WORKDIR/no-attr.py" src rc=0 out frag
    src="$(command dirname "$SIZING_SH")"
    make_py_file "$f" 1200
    command mkdir -p "$dir"
    command printf '%s\n' "$f" >"$dir/list.txt"
    command cp "$SIZING_SH" "$src/loc-attributes-awk.sh" "$src/int-env.sh" "$dir/"
    out="$(SIZING_FORCE_BASH=1 command bash "$dir/sizing.sh" "$dir/list.txt" 2>/dev/null)" || rc=$?
    assert_equals "0" "$rc" "control: the copied script runs with its fragments beside it"
    assert_contains "$out" "file-length" "control: and it sizes the file"

    for frag in loc-attributes-awk.sh int-env.sh; do
        command rm "${dir:?}/${frag:?}"
        rc=0
        out="$(SIZING_FORCE_BASH=1 command bash "$dir/sizing.sh" "$dir/list.txt" 2>"$dir/err")" || rc=$?
        assert_equals "2" "$rc" "a missing $frag exits 2"
        assert_equals "" "$out" "a missing $frag prints no row"
        assert_contains "$(command cat "$dir/err")" "cannot load $dir/$frag" "the error names $frag"
        command cp "$src/$frag" "$dir/"
    done
}

# --- a file UNDER threshold stays silent -------------------------------------
# The counter-fixture. Without it every assertion above could pass by emitting a
# row for literally every file.
test_small_file_stays_silent() {
    local f="$WORKDIR/small.py" list="$WORKDIR/small-list.txt" out
    make_py_file "$f" 10
    command printf '%s\n' "$f" >"$list"
    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"
    assert_equals "" "$out" "a small file produces no rows at all"
}

# --- #724: classified prose is sized by file TYPE, not as a generic doc -------
# make_md_file PATH NLINES — a markdown file of NLINES prose lines.
make_md_file() {
    local path="$1" nlines="$2" i
    : >"$path"
    i=0
    while [ "$i" -lt "$nlines" ]; do
        command printf 'Prose line %d of the document.\n' "$i" >>"$path"
        i=$((i + 1))
    done
}

# THE HEADLINE FIXTURE (#724). Before this issue an agent definition was sized by
# the generic md pair (700/1000), so a ~500-line agents/*.md — well over its own
# 250/400 budget, and flagged HIGH by the audit lens — passed the review lens in
# total silence. The measured miss was plugins/review-audit/agents/checker.md at
# 580 lines: `ai-file-bloat ... HIGH` on the audit lens, no output at all here.
#
# Asserted on the FILE-TYPE LABEL, not merely on "some row appeared": the whole
# defect was a classification fork, so a row that fires under the wrong label
# (or under the generic file-length category) has not fixed it.
test_agent_md_is_classified_by_type() {
    local agent_dir="$WORKDIR/prose/agents" out
    command mkdir -p "$agent_dir"
    local agent_md="$agent_dir/checker.md"
    make_md_file "$agent_md" 500
    local list="$WORKDIR/prose-agent.txt"
    command printf '%s\n' "$agent_md" >"$list"

    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "ai-file-bloat" "an agent definition emits ai-file-bloat, not a generic size row"
    assert_contains "$out" "agent definition" "the row names the FILE TYPE the audit lens would name"
    assert_contains "$out" "(>400)" "the agent HIGH budget (400) is the one applied, not the md 1000"
}

# --- #724/#701: exactly ONE size verdict per classified file ------------------
# SIZED AT 900 LINES ON PURPOSE, and that is the whole point of this fixture.
#
# The obvious version of this assertion — checking `file-length` is absent from
# the 500-line agent fixture above — is a TEST THAT CANNOT FAIL. At 500 lines the
# file is under the generic md warning of 700, so the production-LOC path returns
# early of its own accord: removing the one-verdict guard entirely changes
# nothing, and the assertion passes with AND without the code it claims to pin.
# (Found by the mutation round — dropping the guard left every #724 test green.)
#
# At 900 lines the file is over BOTH its own 250/400 agent budget and the generic
# 700 md warning, so the two paths genuinely compete and the guard is the only
# thing suppressing the second row.
test_classified_prose_gets_exactly_one_verdict() {
    local agent_dir="$WORKDIR/one-verdict/agents" out
    command mkdir -p "$agent_dir"
    local agent_md="$agent_dir/huge.md"
    make_md_file "$agent_md" 900
    local list="$WORKDIR/one-verdict.txt"
    command printf '%s\n' "$agent_md" >"$list"

    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"

    # Both thresholds are genuinely exceeded — without this the test could pass
    # by the file being under one of them, which is the trap described above.
    assert_contains "$out" "ai-file-bloat" "the file is over its per-type budget"
    assert_true "[ 900 -gt 700 ]" "the fixture also exceeds the generic md warning (both paths compete)"

    assert_not_contains "$out" "file-length" \
        "a classified prose file gets its bloat row INSTEAD of file-length, never both (#701)"
}

# --- #724: arm ORDER is load-bearing -----------------------------------------
# The arms are sequential and `*/skills/*/*.md` MUST stay below
# `*/skills/*/SKILL.md`. Hoisting it swallows every SKILL.md into the looser
# companion budget — silently, since both still emit a plausible-looking row.
#
# Both files are the SAME LENGTH on purpose: the only variable is the path, so a
# difference in the reported budget can only come from classification. A fixture
# with two different lengths would pass even with the arms reversed.
test_skill_and_companion_arms_stay_ordered() {
    local skill_dir="$WORKDIR/prose/skills/x" out
    command mkdir -p "$skill_dir"
    make_md_file "$skill_dir/SKILL.md" 520
    make_md_file "$skill_dir/companion.md" 520
    local list="$WORKDIR/prose-skill.txt"
    command printf '%s\n%s\n' "$skill_dir/SKILL.md" "$skill_dir/companion.md" >"$list"

    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"

    local skill_row companion_row
    skill_row="$(command printf '%s\n' "$out" | command grep -F '/SKILL.md' || true)"
    companion_row="$(command printf '%s\n' "$out" | command grep -F '/companion.md' || true)"

    assert_not_empty "$skill_row" "the SKILL.md is reported"
    assert_not_empty "$companion_row" "the companion is reported"
    assert_contains "$skill_row" "skill definition" "SKILL.md classifies as a skill definition"
    assert_contains "$skill_row" "(>500)" "SKILL.md gets the 300/500 SKILL budget"
    assert_contains "$companion_row" "skill companion" "a sibling .md classifies as a companion"
    assert_contains "$companion_row" "(>400)" "the companion gets the looser 400/650 budget"
}

# --- #724: prose keeps the review lens's GROWTH disposition (AC4) -------------
# The counter-case to the headline fixture. Without it, that test passes just as
# well from a change that made every classified prose file blocking — importing
# the audit lens's flat HIGH/MEDIUM grading wholesale, which on a per-PR gate
# would block a one-line touch to a pre-existing 580-line agent file. That is the
# outcome AC4 exists to prevent, on the file type most likely to be brushed
# against, and it is how the lens gets turned off.
#
# Asserted on CERTAINTY, not on silence: the scanner is supposed to speak here.
test_prose_trivial_touch_is_not_blocking() {
    local agent_dir="$WORKDIR/prose-growth/agents" out row
    command mkdir -p "$agent_dir"
    local agent_md="$agent_dir/big.md"
    make_md_file "$agent_md" 500
    local list="$WORKDIR/prose-growth.txt" numstat="$WORKDIR/ns-prose-trivial.txt"
    command printf '%s\n' "$agent_md" >"$list"
    make_numstat "$numstat" "$agent_md" 1

    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "pre-existing size" "the evidence names the size as pre-existing"
    row="$(command printf '%s\n' "$out" | command grep -F 'ai-file-bloat' || true)"
    assert_not_empty "$row" "a bloat row exists to check the certainty of"
    case "$row" in
        *"	LOW") : ;;
        *) _fail "a trivial touch to an over-budget prose file was blocking-eligible" \
            "Classification is shared with the audit lens; the growth DISPOSITION is not (#724/AC4)." \
            "$row" ;;
    esac

    # And the counter-direction: a diff that pushes it over IS actionable, so the
    # LOW above cannot be satisfied by rating everything LOW.
    local cross="$WORKDIR/ns-prose-cross.txt"
    make_numstat "$cross" "$agent_md" 400
    run_scan "$list" "$cross"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "pushed it over" "a diff that crosses the budget says so"
    row="$(command printf '%s\n' "$out" | command grep -F 'ai-file-bloat' || true)"
    case "$row" in
        *"	LOW") _fail "a budget-crossing prose diff was rated LOW" \
            "Crossing a prose budget because of this diff must be blocking-eligible." \
            "$row" ;;
        *) : ;;
    esac
}

# --- #724: EVERY remaining bloat arm reaches this lens's own disposition ------
# The agent/SKILL/companion arms are covered above; this drives the other four —
# memory index, memory concept, CLAUDE.md, and docs.
#
# WHY THEY NEED THEIR OWN CASE HERE. They are tested against the AUDIT lens in
# validate-decomposition-detectors.sh, but `bundle_kind`/`_bundle_root` are brand
# new to sizing.{py,sh} in #724 — before it this lens had no classification at
# all. So an arm's thresholds could be right in patterns.py and still reach the
# review lens's growth-aware wrapper wrongly, and no gate would see it.
#
# The `documentation` arm carries the extra property: it is the ONE arm whose
# category is `doc-file-bloat` rather than `ai-file-bloat` (the #222 split). A
# wrapper that hardcoded the category would pass every other arm and silently
# reclassify docs pages.
test_every_bloat_arm_reaches_the_review_lens() {
    local root="$WORKDIR/arms" out
    command mkdir -p "$root/.claude/memory" "$root/sub" "$root/docs"
    make_md_file "$root/.claude/memory/MEMORY.md" 300 # >250 index high
    make_md_file "$root/.claude/memory/lesson.md" 400 # >350 concept high
    make_md_file "$root/sub/CLAUDE.md" 700            # >600 CLAUDE.md high
    make_md_file "$root/docs/guide.md" 900            # >800 doc high
    local list="$WORKDIR/arms.txt"
    command printf '%s\n%s\n%s\n%s\n' \
        "$root/.claude/memory/MEMORY.md" "$root/.claude/memory/lesson.md" \
        "$root/sub/CLAUDE.md" "$root/docs/guide.md" >"$list"

    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "memory index" "the memory-index arm reaches this lens"
    assert_contains "$out" "memory concept" "the memory-concept arm reaches this lens"
    assert_contains "$out" "CLAUDE.md exceeds" "the CLAUDE.md arm reaches this lens"
    assert_contains "$out" "documentation exceeds" "the docs arm reaches this lens"

    # The category split (#222): docs are doc-file-bloat, everything else is
    # ai-file-bloat. Asserted on the docs ROW, not on the whole output, which
    # would pass merely because some other row carried the category.
    local docs_row
    docs_row="$(command printf '%s\n' "$out" | command grep -F '/docs/guide.md' || true)"
    assert_not_empty "$docs_row" "the docs page is reported"
    assert_contains "$docs_row" "doc-file-bloat" "a docs page keeps doc-file-bloat, not ai-file-bloat"
    local mem_row
    mem_row="$(command printf '%s\n' "$out" | command grep -F '/MEMORY.md' || true)"
    assert_contains "$mem_row" "ai-file-bloat" "a memory index stays ai-file-bloat"
}

# --- #724: the `material` disposition on CLASSIFIED prose --------------------
# test_material_growth_is_actionable covers this branch on the production-LOC
# path only. scan_prose (and the awk `b_material` arm) carry their own copy of
# the logic, so the branch is genuinely separate code — an already-over prose
# file taking material growth without crossing from under-budget.
test_prose_material_growth_is_actionable() {
    local root="$WORKDIR/prose-material/agents" out row
    command mkdir -p "$root"
    local agent_md="$root/big.md"
    make_md_file "$agent_md" 700
    local list="$WORKDIR/prose-material.txt" numstat="$WORKDIR/ns-prose-material.txt"
    command printf '%s\n' "$agent_md" >"$list"
    # 60 added: over the 50 materiality floor, but prior (700-60=640) is still
    # far above the 250 warn, so this is `material`, NOT `crossed`.
    make_numstat "$numstat" "$agent_md" 60

    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "already over before this diff" "the evidence takes the material wording"
    assert_not_contains "$out" "pushed it over" "material growth is not reported as a crossing"
    row="$(command printf '%s\n' "$out" | command grep -F 'ai-file-bloat' || true)"
    assert_not_empty "$row" "a bloat row exists"
    case "$row" in
        *"	MEDIUM") : ;;
        *) _fail "material growth on an over-budget prose file was not MEDIUM" \
            "Material growth is blocking-eligible at MEDIUM, like the LOC path (#724/AC4)." \
            "$row" ;;
    esac
}

# --- #724: an UNCLASSIFIED markdown file still takes the generic path ---------
# The scoping counter-case. Classification must not swallow all markdown: a .md
# that matches no bloat arm (not an agent, skill, companion, CLAUDE.md, doc or
# memory file) still belongs to the production-LOC lens at the md thresholds.
# Without this, deleting the `spec is None` fall-through would go unnoticed.
test_unclassified_markdown_keeps_the_loc_path() {
    local plain="$WORKDIR/plain-notes.md" out
    make_md_file "$plain" 900
    local list="$WORKDIR/plain-md.txt"
    command printf '%s\n' "$plain" >"$list"

    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"

    assert_contains "$out" "file-length" "an unclassified .md still gets the generic file-length row"
    assert_contains "$out" "production LOC" "and is measured in production LOC, not total lines"
    assert_not_contains "$out" "ai-file-bloat" "an unclassified .md is not forced into a bloat category"
}

# --- the TSV contract is exactly five tab-separated columns ------------------
# The language boundary every check-* skill and all three parity gates depend on.
test_tsv_contract_is_five_columns() {
    setup_over_threshold
    local out line cols
    run_scan "$LIST"
    assert_parity
    out="$SCAN_OUT"
    assert_not_empty "$out" "there is output to check the shape of"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        cols="$(command printf '%s' "$line" | command awk -F'\t' '{print NF}')"
        assert_equals "5" "$cols" "row has exactly 5 tab-separated columns"
    done <<EOF
$out
EOF
}

# --- usage + missing-file contract -------------------------------------------
# Mirrors what validate-prescans.sh pins for every other scanner entry point.
test_usage_contract() {
    local rc=0
    command bash "$SIZING_SH" >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "no argument exits 1"

    rc=0
    command bash "$SIZING_SH" "$WORKDIR/does-not-exist.txt" >/dev/null 2>&1 || rc=$?
    assert_equals "1" "$rc" "a missing file list exits 1"

    local empty="$WORKDIR/empty.txt" out
    : >"$empty"
    rc=0
    out="$(command bash "$SIZING_SH" "$empty" 2>&1)" || rc=$?
    assert_equals "0" "$rc" "an empty file list exits 0"
    assert_equals "" "$out" "an empty file list emits nothing"
}

# --- #729: bundle-shaped seam guidance on the REVIEW lens --------------------
# make_md_file writes flat prose with no headings, which is right for a size
# fixture and useless for a CLUSTER one: bundle_sections() picks the shallowest
# heading depth with >= 2 headings, so a file with no headings can only ever
# produce the LOW decline. These fixtures carry real `##` topic sections.
make_bundle_file() {
    local path="$1" nsections="$2" per="$3" i j
    command printf '# Title\n\n' >"$path"
    i=1
    while [ "$i" -le "$nsections" ]; do
        command printf '## Topic %d\n\n' "$i" >>"$path"
        j=0
        while [ "$j" -lt "$per" ]; do
            command printf 'Prose line %d of topic %d.\n' "$j" "$i" >>"$path"
            j=$((j + 1))
        done
        command printf '\n' >>"$path"
        i=$((i + 1))
    done
}

# THE HEADLINE FIXTURE (#729). Before this issue the review lens emitted the
# GENERIC markdown seam for a bundle file — `split shape for memory index:
# progressive disclosure ...` — where the audit lens emitted bundle-shaped
# guidance. Two harms, and the second is the serious one:
#
#   * an index splits by TOPIC CLUSTER and a concept by extracting its second
#     lesson; a generic row is wrong guidance, not merely vaguer (#700 removed
#     exactly this row from the audit lens).
#   * the concept row's anti-orphan clause vanished entirely — the sentence that
#     prevents #697 (memories on disk, absent from the index, never recallable).
#
# Asserted BOTH ways: the bundle row present AND the generic row absent. Testing
# only the former would pass an implementation that emitted both, which is the
# double-verdict #701 exists to prevent.
test_bundle_seam_reaches_the_review_lens() {
    local root="$WORKDIR/bseam" out
    command mkdir -p "$root/.claude/memory"
    make_bundle_file "$root/.claude/memory/MEMORY.md" 4 70
    make_bundle_file "$root/.claude/memory/two-lessons.md" 2 200
    local list="$WORKDIR/bseam.txt" numstat="$WORKDIR/bseam.numstat"
    command printf '%s\n%s\n' \
        "$root/.claude/memory/MEMORY.md" "$root/.claude/memory/two-lessons.md" >"$list"
    # Large added counts so both files take the `crossed` disposition — the seam
    # row is gated on crossed||material, so a fixture with no growth signal would
    # assert nothing about the seam at all.
    command printf '300\t0\t%s\n400\t0\t%s\n' \
        "$root/.claude/memory/MEMORY.md" "$root/.claude/memory/two-lessons.md" >"$numstat"

    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"

    local idx_row cpt_row
    idx_row="$(command printf '%s\n' "$out" | command grep -F '/MEMORY.md' | command grep -F 'decomposition-seam' || true)"
    cpt_row="$(command printf '%s\n' "$out" | command grep -F '/two-lessons.md' | command grep -F 'decomposition-seam' || true)"

    assert_not_empty "$idx_row" "an over-budget bundle index yields a seam row"
    assert_contains "$idx_row" "index split:" "the index seam is bundle-shaped, not generic"
    assert_contains "$idx_row" "topic clusters" "the index seam names its topic clusters"

    assert_not_empty "$cpt_row" "an over-budget bundle concept yields a seam row"
    assert_contains "$cpt_row" "concept split:" "the concept seam is bundle-shaped, not generic"
    # THE clause. Its loss is silent and permanent, so it is asserted verbatim.
    assert_contains "$cpt_row" "AND add its index line" \
        "the concept seam carries the anti-orphan clause (#697)"

    # SUPPRESSION: the generic markdown seam must be GONE for a bundle file.
    # This is the half that fails if the bundle branch is merely added ahead of
    # the generic one without returning.
    assert_not_contains "$out" "split shape for memory index" \
        "the generic markdown seam is suppressed for a bundle index (#701 one-verdict)"
    assert_not_contains "$out" "split shape for memory concept" \
        "the generic markdown seam is suppressed for a bundle concept"
}

# Bundle-arm PRECEDENCE (#700 ordering, #729 AC3). A `docs/` or `agents/`
# directory NESTED INSIDE the bundle must still get bundle rules — the bundle
# arm is checked first on both lenses. Without that ordering the file escapes to
# the docs/agent arm and is sized and split by the wrong budget, silently.
test_nested_dir_inside_bundle_keeps_bundle_rules() {
    local root="$WORKDIR/bprec" out
    command mkdir -p "$root/.claude/memory/docs" "$root/.claude/memory/agents"
    make_bundle_file "$root/.claude/memory/docs/nested.md" 3 100
    make_bundle_file "$root/.claude/memory/agents/nested.md" 3 100
    local list="$WORKDIR/bprec.txt" numstat="$WORKDIR/bprec.numstat"
    command printf '%s\n%s\n' \
        "$root/.claude/memory/docs/nested.md" "$root/.claude/memory/agents/nested.md" >"$list"
    command printf '400\t0\t%s\n400\t0\t%s\n' \
        "$root/.claude/memory/docs/nested.md" "$root/.claude/memory/agents/nested.md" >"$numstat"

    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"

    # Sized as a bundle concept, NOT as documentation or an agent definition.
    assert_contains "$out" "memory concept" \
        "a docs/ dir nested in the bundle is still sized as a bundle concept"
    assert_not_contains "$out" "documentation exceeds" \
        "the nested docs/ path does not escape to the docs arm"
    assert_not_contains "$out" "agent definition" \
        "the nested agents/ path does not escape to the agent arm"
    # ...and SPLIT as one: the seam is bundle-shaped too, which is the half the
    # audit lens already had and this lens did not.
    assert_contains "$out" "concept split:" \
        "a nested bundle path gets bundle-shaped split guidance"
    assert_contains "$out" "AND add its index line" \
        "the nested concept keeps the anti-orphan clause"

    # The extraction target is the source file's OWN directory (#713), not the
    # bundle root — a nested concept must not be told to land two levels up.
    local nested_row
    nested_row="$(command printf '%s\n' "$out" | command grep -F '/memory/docs/nested.md' | command grep -F 'concept split:' || true)"
    assert_contains "$nested_row" "/.claude/memory/docs/" \
        "the nested concept extraction target stays in its own directory (#713)"
}

# MEMORY_BUNDLE_ROOT honored identically by both lenses (#729 AC5), including
# the empty-means-off case and every spelling of the same root.
#
# The empty case is the one that matters most: it is the fail-OPEN direction. If
# one lens read empty as "off" and the other as "match everything", they would
# disagree about every file in the repo.
test_bundle_root_is_configurable_and_normalized() {
    local root="$WORKDIR/broot" spelling py_out
    command mkdir -p "$root/mem"
    make_bundle_file "$root/mem/lesson.md" 2 200
    local list="$WORKDIR/broot.txt" numstat="$WORKDIR/broot.numstat"
    command printf '%s\n' "$root/mem/lesson.md" >"$list"
    command printf '400\t0\t%s\n' "$root/mem/lesson.md" >"$numstat"

    # Default root does not claim it: `mem/` is not `.claude/memory`.
    run_scan "$list" "$numstat"
    assert_parity
    assert_not_contains "$SCAN_OUT" "memory concept" \
        "a file outside the configured root is not a bundle file"

    # Every spelling of the SAME root must decide alike. An unnormalized root
    # misses the glob, falls back to the code thresholds, and still exits 0 —
    # the silent fail-open [[path-guard-must-expand-before-scoping]].
    for spelling in "mem" "./mem" "mem/"; do
        SCAN_OUT="$(MEMORY_BUNDLE_ROOT="$spelling" SIZING_FORCE_BASH=1 \
            command bash "$SIZING_SH" "$list" "$numstat" 2>&1 || true)"
        assert_contains "$SCAN_OUT" "memory concept" \
            "bash: root spelling '$spelling' classifies the file as a bundle concept"
        assert_contains "$SCAN_OUT" "concept split:" \
            "bash: root spelling '$spelling' also yields bundle-shaped guidance"
        if [ "$HAVE_PY" = "1" ]; then
            py_out="$(MEMORY_BUNDLE_ROOT="$spelling" command python3 "$SIZING_PY" "$list" "$numstat" 2>&1 || true)"
            assert_equals "$SCAN_OUT" "$py_out" \
                "python: root spelling '$spelling' agrees with bash"
        fi
    done

    # EMPTY means classification is OFF — no bundle rows, no error, exit 0.
    SCAN_OUT="$(MEMORY_BUNDLE_ROOT="" SIZING_FORCE_BASH=1 \
        command bash "$SIZING_SH" "$list" "$numstat" 2>&1 || true)"
    assert_not_contains "$SCAN_OUT" "memory concept" \
        "bash: an empty root disables bundle classification"
    assert_not_contains "$SCAN_OUT" "concept split:" \
        "bash: an empty root disables bundle-shaped guidance too"
    if [ "$HAVE_PY" = "1" ]; then
        py_out="$(MEMORY_BUNDLE_ROOT="" command python3 "$SIZING_PY" "$list" "$numstat" 2>&1 || true)"
        assert_equals "$SCAN_OUT" "$py_out" \
            "python: the empty-root case agrees with bash"
    fi
}

# The DECLINE path (#729). bundle_seam_rows() returns a LOW `declined:` row for a
# bundle file with nothing to split on — a single-lesson concept, or an index
# with fewer than two topic clusters. The review lens DROPS those rows, which
# makes this a genuinely new behavior rather than a filtered-out detail: before
# this change such a file fell through to the generic markdown seam and got a
# `split shape for memory concept:` row. Now it gets NO seam row at all.
#
# Asserted as the ABSENCE OF BOTH rows, which is the only assertion that can fail
# in both directions an implementation bug could take: falling through to the
# generic seam after all, or leaking the LOW row the audit lens keeps. The size
# row must still appear — the file IS over budget; it is only unsplittable.
test_bundle_decline_emits_no_seam_at_all() {
    local root="$WORKDIR/bdecline" out
    command mkdir -p "$root/.claude/memory"
    # One lesson: a single `##` section, so there is no second concept to
    # extract. Over budget on the concept pair (350 high).
    make_bundle_file "$root/.claude/memory/one-lesson.md" 1 400
    # An index whose sections do not cluster: one `##`, nothing to split along.
    make_bundle_file "$root/.claude/memory/MEMORY.md" 1 300
    local list="$WORKDIR/bdecline.txt" numstat="$WORKDIR/bdecline.numstat"
    command printf '%s\n%s\n' \
        "$root/.claude/memory/one-lesson.md" "$root/.claude/memory/MEMORY.md" >"$list"
    command printf '400\t0\t%s\n300\t0\t%s\n' \
        "$root/.claude/memory/one-lesson.md" "$root/.claude/memory/MEMORY.md" >"$numstat"

    run_scan "$list" "$numstat"
    assert_parity
    out="$SCAN_OUT"

    # The file is still SIZED — being unsplittable is not being under budget.
    assert_contains "$out" "memory concept exceeds" \
        "an unsplittable bundle concept is still reported as over budget"
    assert_contains "$out" "memory index exceeds" \
        "an unsplittable bundle index is still reported as over budget"

    # ...but yields no seam row of EITHER shape.
    assert_not_contains "$out" "decomposition-seam" \
        "an unsplittable bundle file emits no seam row on the review lens"
    assert_not_contains "$out" "declined:" \
        "the audit lens LOW decline row does not leak into the review lens"
    assert_not_contains "$out" "split shape for memory" \
        "nor does it fall through to the generic markdown seam"
}

run_test test_trivial_touch_is_not_blocking "AC4: a one-line touch to an oversized file is informational, never blocking"
run_test test_crossing_the_threshold_is_actionable "AC4: a diff that pushes a file over the threshold is actionable"
run_test test_material_growth_is_actionable "AC4: material growth on an already-over file is actionable"
run_test test_materiality_floor_is_honored "AC4: REVIEW_GROWTH_MIN_ADDED is a real boundary"
run_test test_decline_records_a_reason "AC5: a long-but-cohesive file yields a recorded decline reason"
run_test test_declaration_file_declines_in_review_lens "review lens: a .d.ts declines and gets no shape row, a plain .ts does (#726)"
run_test test_whitespace_heavy_diff_does_not_fake_a_crossing "A whitespace-heavy diff cannot fake a threshold crossing"
run_test test_unknown_language_still_emits_a_seam_row "An over-threshold file with no segmenter still gets a seam row"
run_test test_renamed_file_keeps_its_growth_signal "A renamed file keeps its growth signal (both numstat rename shapes)"
run_test test_generated_file_decline_reason "AC5: a generated file declines as generated"
run_test test_majority_comment_decline_reason "AC5: a majority-comment file declines as documentation"
run_test test_mutually_referential_decline_reason "AC5: a long multi-unit file declines as seam-less"
run_test test_markdown_arm_is_sized_and_shaped "The markdown arm is sized and gets progressive-disclosure guidance (#589)"
run_test test_split_shape_is_language_shaped "AC7: split guidance matches the file's language"
run_test test_every_split_shape_arm_is_language_specific "AC7: every SPLIT_SHAPE arm is reachable and language-specific"
run_test test_per_language_thresholds_differ "Per-language thresholds are consulted, not merely present"
run_test test_swift_is_modeled_in_the_review_lens "swift: segmenter, comment model, test exclusion, 400/700 pair (#728)"
run_test test_rust_go_segmenters_reach_the_review_lens "rust/go: impl clustering, receiver methods, mid-file test region (#727)"
run_test test_item_on_the_line_closing_an_attribute "rust/swift: an item on the line closing a multi-line attribute starts a unit (#1612)"
run_test test_missing_fragment_fails_loud "A missing sourced fragment fails loud (#1623, #1661)"
run_test test_agent_md_is_classified_by_type "#724: an agent definition is sized by its own budget, not as a generic doc"
run_test test_classified_prose_gets_exactly_one_verdict "#724/#701: a classified prose file gets exactly one size verdict"
run_test test_skill_and_companion_arms_stay_ordered "#724: SKILL.md and its companion get different budgets (arm order)"
run_test test_prose_trivial_touch_is_not_blocking "#724: prose keeps the growth disposition (AC4 holds for classified files)"
run_test test_every_bloat_arm_reaches_the_review_lens "#724: every bloat arm (memory/CLAUDE.md/docs) reaches the review lens"
run_test test_bundle_seam_reaches_the_review_lens "#729: bundle-shaped seam on the review lens, generic seam suppressed"
run_test test_nested_dir_inside_bundle_keeps_bundle_rules "#729: a nested docs/ or agents/ dir inside the bundle keeps bundle rules"
run_test test_bundle_root_is_configurable_and_normalized "#729: MEMORY_BUNDLE_ROOT spellings and empty-means-off agree across lenses"
run_test test_bundle_decline_emits_no_seam_at_all "#729: an unsplittable bundle file emits NO seam row on the review lens"
run_test test_prose_material_growth_is_actionable "#724: material growth on classified prose is MEDIUM/actionable"
run_test test_unclassified_markdown_keeps_the_loc_path "#724: an unclassified .md still takes the production-LOC path"
run_test test_small_file_stays_silent "A file under threshold produces no rows"
run_test test_tsv_contract_is_five_columns "Output honors the 5-column TSV contract"
run_test test_usage_contract "Usage / missing-file / empty-list contract"

generate_report
