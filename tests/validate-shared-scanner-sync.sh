#!/usr/bin/env bash
# Shared-scanner drift gate (issues #89, #132, #133, #609, #695).
#
# Pre-scan scripts living in SEPARATE, independently-installed plugins share
# regions of logic by DELIBERATE duplication. SHARED_PAIRS below lists them all;
# these four are the ones the rest of this header refers to:
#
#   check-code-health/patterns.sh   <-> ship-issue/pre-review-gates.sh
#   loop-make-it-tested/patterns.sh <-> ship-issue/pre-review-gates.sh   (#609)
#   check-decomposition/patterns.sh <-> ship-issue/sizing.sh             (#695)
#   check-decomposition/patterns.py <-> ship-issue/sizing.py             (#730)
#
# The third pair shares the production-LOC ENGINE — the per-language
# comment/test/blank exclusion rules that decide what "production LOC" means —
# between the audit lens and the per-PR review lens. Its regions carry AWK source
# rather than bash, which works unchanged because nothing in extract_shared or
# normalize is language-aware; the tamper fixtures keep that from being an
# untested assumption.
#
# The FOURTH pair is the same engine's PYTHON primaries — the halves that
# actually execute whenever a python3>=3.11 is present, i.e. nearly always. Until
# #730 only the awk fallbacks were pinned, so the two Python copies could drift
# freely and every gate stayed green: validate-python-ports.sh compares each
# patterns.py to ITS OWN patterns.sh sibling and never one plugin's Python to
# another's. Same-output parity WITHIN a pair cannot see a divergence ACROSS
# pairs.
#
# ---------------------------------------------------------------------------
# PYTHON REGIONS: MODULE-TOP-LEVEL DEFINITIONS ONLY.
#
# `normalize` below strips leading whitespace. In awk and bash that is free —
# indentation is not semantic, and the copies genuinely nest at different depths.
# In PYTHON INDENTATION IS SEMANTIC, so the strip would hide a real divergence:
#
#     for n in rows:        for n in rows:
#         if hit(n):            if hit(n):
#             return n              return n
#     return 0                  return 0
#
# Those two bodies trim to identical text and are different working behaviors:
# the second gives up on the first row. So a `.py` member goes through
# `normalize_py`, which keeps leading whitespace (#1619). Until then this gate
# trimmed Python too, and passed on exactly that edit.
#
# Keeping it needs both copies at the SAME depth, and this rule provides that: a
# `# >>> shared:*-py` region contains only COLUMN-ZERO definitions — `def`s,
# classes, module-level table literals — never an indented fragment of a
# function body. test_py_regions_start_at_column_zero pins the opening line.
# ---------------------------------------------------------------------------
#
# They cannot share a sourced library: CLAUDE_PLUGIN_ROOT is plugin-scoped, the
# plugins declare no dependency on each other, and a user may install `workflow`
# without `review-audit` or `dev-core`. So the shared logic must physically exist
# in both halves of each pair.
#
# Each shared region is bracketed by matching sentinel comments, e.g.:
#
#   # >>> shared:<region> ...
#   <shared code>
#   # <<< shared:<region>
#
# This gate is PARAMETERIZED over a list of (canonical, duplicate, regions)
# triples (SHARED_PAIRS below). For each region of each pair it extracts both
# copies, normalizes each to its ordered sequence of non-blank, trimmed lines,
# and asserts the sequences are identical. Trimming leading whitespace is
# deliberate for the SHELL pairs (Python keeps it, above): the copies nest the
# regions at different indent depths (inside a `while`/`if` in one file, at top
# level or inside a function in the other), so the bodies are byte-identical
# only after indentation is stripped — the
# regexes, evidence strings, AND their order are the invariant. The comparison
# is an ordered multiset (NOT `sort -u`): deduplicating or sorting would let a
# duplicated or reordered line slip through undetected.
#
# A region's sentinels bracket CODE, not the doc comment above it: a copy's
# leading prose legitimately differs per plugin (the py-public-symbols pair is
# the live example). Comments INSIDE a region are compared like any other line.
#
# Synthetic tamper checks (tests/validate-shared-scanner-sync/, sourced below)
# prove the detector fires (mirrors the negative-fixture discipline of
# tests/validate-template-sync.sh, the exemplar for this gate).
#
# Pure bash + coreutils; no node/jq. Full /usr/bin/* paths per project shell
# convention. Uses the shared harness assertions.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"

# The file pairs pinned by this gate, one per line:
#
#   <canonical>|<duplicate>|<space-separated region names>
#
# Each of the first two fields is a MEMBER: a `+`-joined list of paths whose
# regions reassemble in list order (#772). A single path is the one-element
# list, which is why most entries below read as plain paths. See the
# MULTI-FILE PAIR MEMBERS block above for why the order is explicit.
#
# Paths are repo-relative (joined to $REPO_ROOT at use) so the entries stay
# readable and failure messages can print the short form. Pipe-delimited fields
# in an indexed array rather than an associative one: bash 3.2 (stock macOS) has
# no `declare -A`, and a pair needs three fields anyway.
#
# Add a region name to a pair's third field when a new `# >>> shared:<name>`
# block is introduced in both of that pair's files; add a whole line when a new
# duplicated-logic pair appears; append `+<path>` to a member when that side's
# regions grow into a new sibling module.
SHARED_PAIRS=(
    "plugins/review-audit/skills/check-code-health/patterns.sh|plugins/workflow/skills/ship-issue/pre-review-gates.sh|debug-print-scan debugger-scan is-test-file yaml-list-parser"
    "plugins/dev-core/skills/loop-make-it-tested/patterns.sh|plugins/workflow/skills/ship-issue/pre-review-gates.sh|py-public-symbols"
    "plugins/dev-core/skills/loop-make-it-tested/patterns.sh|plugins/workflow/skills/ship-issue/test-discovery.sh|rust-inline-test"
    "plugins/review-audit/skills/check-decomposition/patterns.sh|plugins/workflow/skills/ship-issue/sizing.sh|loc-helpers-awk loc-measure-awk bloat-config bloat-spec split-shape-awk unit-segmenters-awk bundle-seam-awk lang-table"
    "plugins/workflow/skills/ship-issue/sizing.sh|plugins/workflow/skills/ship-issue/split-verify.sh|unit-segmenters-awk"
    "plugins/review-audit/skills/check-decomposition/patterns.sh|plugins/workflow/skills/ship-issue/int-env.sh|int-env-sh"
    "plugins/review-audit/skills/check-decomposition/loc-attributes-awk.sh|plugins/workflow/skills/ship-issue/loc-attributes-awk.sh|loc-attributes-awk"
    "plugins/review-audit/skills/check-decomposition/loc_engine.py+plugins/review-audit/skills/check-decomposition/prose_spec.py+plugins/review-audit/skills/check-decomposition/loc_attributes.py|plugins/workflow/skills/ship-issue/loc_engine.py+plugins/workflow/skills/ship-issue/prose_spec.py+plugins/workflow/skills/ship-issue/loc_attributes.py|loc-tables-py loc-helpers-py loc-unit-py loc-measure-py bloat-spec-py split-shape-py bundle-seam-py loc-attributes-py"
)

# The Python pair's regions, in the order they appear above. Used by the
# per-region tamper fixture so adding a region to SHARED_PAIRS without a tamper
# case is caught rather than silently unproven (#730).
#
# NOT every shared symbol is listed: UNIT_NOUN, TOKEN_RE and _glob stay
# audit-lens-only on purpose. Copying them into sizing.py to make the files look
# more alike would add lookups nothing there reads — deliberate duplication is
# only worth its cost for logic BOTH lenses execute.
PY_REGIONS="loc-tables-py loc-helpers-py loc-unit-py loc-measure-py bloat-spec-py split-shape-py bundle-seam-py loc-attributes-py"

# Pair-specific paths used by the targeted tests (the language-arm shape checks
# below and the tamper fixtures in the fragment). Kept as consts so a path edit above is a
# one-line change here too.
HEALTH_PATTERNS="$REPO_ROOT/plugins/review-audit/skills/check-code-health/patterns.sh"
TESTED_PATTERNS="$REPO_ROOT/plugins/dev-core/skills/loop-make-it-tested/patterns.sh"
PRE_REVIEW_GATES="$REPO_ROOT/plugins/workflow/skills/ship-issue/pre-review-gates.sh"
DECOMP_PATTERNS="$REPO_ROOT/plugins/review-audit/skills/check-decomposition/patterns.sh"
SIZING="$REPO_ROOT/plugins/workflow/skills/ship-issue/sizing.sh"
# shellcheck disable=SC2034  # read by the sourced fragment
SPLIT_VERIFY="$REPO_ROOT/plugins/workflow/skills/ship-issue/split-verify.sh"
# The awk attribute readers (#1623), a fragment each host above sources. ship-issue's
# two hosts share one copy, so this is a two-way pair, not a three-way one.
# SHIP_INT_ENV (#1661) is the same shape, except that patterns.sh keeps int_env inline.
# shellcheck disable=SC2034  # read by the sourced fragment
{
    DECOMP_ATTR_AWK="${DECOMP_PATTERNS%/*}/loc-attributes-awk.sh"
    SIZING_ATTR_AWK="${SIZING%/*}/loc-attributes-awk.sh"
    SHIP_INT_ENV="${SIZING%/*}/int-env.sh"
}
# The Python pair's two MEMBERS (#772, #1611) — `+`-joined file lists, not single
# paths. Since the split, no single file holds every shared Python region: the
# LOC engine, its attribute reader and the prose spec live in sibling modules of
# each entry scanner.
# Every consumer below therefore goes through extract_shared_multi; a bare
# extract_shared against one of these would find the region in one file and
# nothing in the other, which is the silent-empty failure this issue exists to
# prevent.
DECOMP_PATTERNS_PY="$REPO_ROOT/plugins/review-audit/skills/check-decomposition/loc_engine.py+$REPO_ROOT/plugins/review-audit/skills/check-decomposition/prose_spec.py+$REPO_ROOT/plugins/review-audit/skills/check-decomposition/loc_attributes.py"
SIZING_PY="$REPO_ROOT/plugins/workflow/skills/ship-issue/loc_engine.py+$REPO_ROOT/plugins/workflow/skills/ship-issue/prose_spec.py+$REPO_ROOT/plugins/workflow/skills/ship-issue/loc_attributes.py"

test_suite "shared scanner sync (#89/#132/#133/#609)"

# extract_shared FILE REGION — the lines strictly between the sentinel comments
# for REGION. The sentinel lines themselves are excluded: their text names the
# *other* file, so it differs between copies and must not be compared.
#
# EVERY sentinel line is dropped, not just this region's. Regions may NEST — a
# subset of one region can itself be shared with a different file, which is the
# case for `unit-segmenters-awk` sitting inside `loc-helpers-awk` (#695). An
# inner sentinel is a comment naming a third file, so it is present in one copy
# of the outer region and absent from the other; comparing it would report drift
# on two copies that are in fact identical code.
extract_shared() {
    command awk -v region="$2" '
        index($0, "# >>> shared:" region) { in_region = 1; next }
        index($0, "# <<< shared:" region) { in_region = 0 }
        in_region && index($0, "# >>> shared:") { next }
        in_region && index($0, "# <<< shared:") { next }
        in_region { print }
    ' "$1"
}

# ---------------------------------------------------------------------------
# MULTI-FILE PAIR MEMBERS (#772).
#
# A pair member is a `+`-joined LIST of paths, not a single path. A region's
# lines may then live in several files of one member, reassembled by
# concatenating each file's extract IN LIST ORDER.
#
#   plugins/.../sizing.py+plugins/.../loc_engine.py+plugins/.../prose_spec.py
#
# A single-path member is the degenerate one-element list, so every entry
# written before this change keeps working verbatim.
#
# WHY A LIST AND NOT A DIRECTORY. The reassembly order is part of the contract —
# two members whose regions concatenate in different orders are NOT the same
# region, and a comparison that sorted or globbed the files would silently
# accept a reordering. A directory glob would also pick up a newly-added file
# nobody registered. The list is explicit, ordered, and reviewable in the diff.
#
# `+` is safe as the delimiter: `|` already separates the three pair fields,
# spaces already separate region names, and no path in this repo contains `+`.
# ---------------------------------------------------------------------------

# split_member MEMBER — the member's paths, one per line, in list order.
# Pure parameter expansion (bash 3.2: no `mapfile`, no `readarray`).
split_member() {
    local rest="$1" part
    while [ -n "$rest" ]; do
        case "$rest" in
            *+*)
                part="${rest%%+*}"
                rest="${rest#*+}"
                ;;
            *)
                part="$rest"
                rest=""
                ;;
        esac
        [ -n "$part" ] && printf '%s\n' "$part"
    done
}

# member_abs MEMBER — MEMBER with every repo-relative path joined to $REPO_ROOT,
# re-joined with `+`. Keeps SHARED_PAIRS readable in the short form.
member_abs() {
    local path out=""
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        if [ -z "$out" ]; then
            out="$REPO_ROOT/$path"
        else
            out="${out}+${REPO_ROOT}/${path}"
        fi
    done <<<"$(split_member "$1")"
    printf '%s' "$out"
}

# missing_member_files MEMBER [ROOT] — the paths of MEMBER that do not exist,
# one per line; empty when every file is present. ROOT defaults to $REPO_ROOT
# and is a parameter only so a fixture can drive this over a temp dir.
#
# A HELPER rather than an inline loop so the rule is directly testable. As an
# inline `assert_file_exists` loop the check could only ever be exercised by the
# real SHARED_PAIRS, whose files all exist — so mutating it to inspect just the
# first path of each member left the suite green. A rule with no reachable
# negative case is a rule nothing proves.
#
# EVERY path is checked, not just the first: a missing constituent does not
# error, it silently yields a SHORTER reassembled region (awk prints to stderr
# and moves on), which surfaces as a confusing drift report against a member
# that is in fact correct.
missing_member_files() {
    local member="$1" root="${2:-$REPO_ROOT}" path
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        case "$path" in
            /*) [ -f "$path" ] || printf '%s\n' "$path" ;;
            *) [ -f "$root/$path" ] || printf '%s\n' "$path" ;;
        esac
    done <<<"$(split_member "$member")"
}

# extract_shared_multi MEMBER REGION — REGION's lines across every file of
# MEMBER, concatenated in list order. `extract_shared` itself is unchanged, so
# the nested-region sentinel handling above still applies per file.
extract_shared_multi() {
    local member="$1" region="$2" path
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        extract_shared "$path" "$region"
    done <<<"$(split_member "$member")"
}

# Normalize to the ordered sequence of non-blank, trimmed lines. Trimming
# collapses the indentation difference between the two nesting depths, so this is
# for SHELL/AWK source only; Python goes through normalize_py. Order and
# duplicates are preserved (no sort, no -u), so the comparison is a true
# ordered-multiset equality: a reordered, duplicated, or dropped line all
# surface as drift, not just a changed evidence string.
normalize() {
    command awk '
        { sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, "") }
        $0 != "" { print }
    '
}

# normalize_py — normalize for PYTHON source: leading whitespace is KEPT, because
# there it decides which block a line belongs to (#1619).
normalize_py() {
    command awk '{ sub(/[[:space:]]+$/, "") } $0 != "" { print }'
}

# region_text MEMBER REGION — REGION's comparable text: reassembled across
# MEMBER, then normalized by the member's LANGUAGE. Keyed on the file extension,
# not the region name: `py-public-symbols` is a bash region about Python.
region_text() {
    case "$1" in
        *.py) extract_shared_multi "$1" "$2" | normalize_py ;;
        *) extract_shared_multi "$1" "$2" | normalize ;;
    esac
}

# sentinel_count NEEDLE FILE — occurrences of the fixed string NEEDLE in FILE.
sentinel_count() {
    command grep -cF "$1" "$2" || true
}

# sentinel_count_multi NEEDLE MEMBER — occurrences of NEEDLE summed across every
# file of MEMBER.
#
# A SUM, not a per-file check, on purpose: the caller asserts the total is
# exactly 1, which is the property that actually matters for a multi-file
# member. A region accidentally pasted into two files of the same member would
# reassemble as a doubled region — the ordered-multiset comparison would then
# report drift against the other member without saying why. Summing here fails
# on the duplication itself, with the region named (#772).
sentinel_count_multi() {
    local needle="$1" member="$2" path total=0 n
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        n="$(sentinel_count "$needle" "$path")"
        total=$((total + n))
    done <<<"$(split_member "$member")"
    printf '%s' "$total"
}

# label_for PATH — the plugin-qualified short name used in assertion messages.
# Both pairs' canonical file is *named* `patterns.sh`, so a bare basename would
# make the second pair's failures read as the first pair's. Keep the last two
# path segments (`<skill>/patterns.sh`), which are unique across the pairs.
label_for() {
    local path="$1" tail
    tail="${path%/*}"
    printf '%s/%s' "${tail##*/}" "${path##*/}"
}

# label_for_multi MEMBER — the label used in assertion messages for a
# possibly-multi-file member: the first file's short name, plus `(+N more)` when
# the member carries more. A bare first-file label would make a failure in the
# third file of a member read as one in the first (#772).
label_for_multi() {
    local member="$1" path first="" count=0
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        [ -z "$first" ] && first="$path"
        count=$((count + 1))
    done <<<"$(split_member "$member")"

    if [ "$count" -le 1 ]; then
        label_for "$first"
    else
        printf '%s (+%d more)' "$(label_for "$first")" "$((count - 1))"
    fi
}

# assert_region_synced CANONICAL_MEMBER DUPLICATE_MEMBER REGION — both copies of
# REGION are present (one open + one close sentinel across each MEMBER) and
# identical after region_text's per-language normalization. Members are passed
# explicitly rather than read from globals so the same assertion serves every
# pair in SHARED_PAIRS.
#
# Each member is a `+`-joined file list (a single path being the one-element
# case), so a region may span several files on either side — reassembled in list
# order by extract_shared_multi (#772).
assert_region_synced() {
    local canonical_file="$1" duplicate_file="$2" region="$3"
    local open="# >>> shared:${region}" close="# <<< shared:${region}"
    local can_label dup_label
    can_label="$(label_for_multi "$canonical_file")"
    dup_label="$(label_for_multi "$duplicate_file")"

    assert_equals "1" "$(sentinel_count_multi "$open" "$canonical_file")" "${can_label}: one opening sentinel for ${region}"
    assert_equals "1" "$(sentinel_count_multi "$close" "$canonical_file")" "${can_label}: one closing sentinel for ${region}"
    assert_equals "1" "$(sentinel_count_multi "$open" "$duplicate_file")" "${dup_label}: one opening sentinel for ${region}"
    assert_equals "1" "$(sentinel_count_multi "$close" "$duplicate_file")" "${dup_label}: one closing sentinel for ${region}"

    local canonical duplicate
    canonical="$(region_text "$canonical_file" "$region")"
    duplicate="$(region_text "$duplicate_file" "$region")"

    assert_not_empty "$canonical" "${can_label} ${region} region is non-empty (sentinels intact)"
    assert_not_empty "$duplicate" "${dup_label} ${region} region is non-empty (sentinels intact)"

    if [ "$canonical" != "$duplicate" ]; then
        local diff_out
        diff_out="$(command diff <(printf '%s\n' "$canonical") <(printf '%s\n' "$duplicate") || true)"
        local detail=()
        while IFS= read -r line; do
            [ -n "$line" ] && detail+=("$line")
        done <<<"$diff_out"
        _fail "shared:${region} drifted between ${can_label} and ${dup_label}" \
            "Lines prefixed '<' are ${can_label}-only; '>' are ${dup_label}-only. Re-sync the two copies." \
            "${detail[@]}"
    fi
}

# Every shared region of every pinned pair is in sync. This is the live drift
# guard.
test_all_regions_match() {
    local entry canonical_rel duplicate_rel regions region path
    local canonical_member duplicate_member

    for entry in "${SHARED_PAIRS[@]}"; do
        # Field-split on the delimiter. Region names are space-separated inside
        # the third field and are re-split by the unquoted `for` below. Each of
        # the first two fields is itself a `+`-joined file list (#772).
        IFS='|' read -r canonical_rel duplicate_rel regions <<<"$entry"

        assert_not_empty "$canonical_rel" "pair entry declares a canonical file"
        assert_not_empty "$duplicate_rel" "pair entry declares a duplicate file"
        assert_not_empty "$regions" "pair ${canonical_rel} declares at least one region"

        # EVERY file of EVERY member must exist — not just the first. A typo in
        # the third path of a member would otherwise surface as an empty extract
        # and a confusing drift report rather than a missing-file failure.
        for path in $(missing_member_files "$canonical_rel"); do
            _fail "member file does not exist: ${path}" \
                "Every path of a '+'-joined member must exist; check the SHARED_PAIRS entry."
        done
        for path in $(missing_member_files "$duplicate_rel"); do
            _fail "member file does not exist: ${path}" \
                "Every path of a '+'-joined member must exist; check the SHARED_PAIRS entry."
        done
        assert_equals "" "$(missing_member_files "$canonical_rel")" \
            "every file of the canonical member exists (${canonical_rel})"
        assert_equals "" "$(missing_member_files "$duplicate_rel")" \
            "every file of the duplicate member exists (${duplicate_rel})"

        canonical_member="$(member_abs "$canonical_rel")"
        duplicate_member="$(member_abs "$duplicate_rel")"

        # shellcheck disable=SC2086  # deliberate word-split: regions is a list
        for region in $regions; do
            assert_region_synced "$canonical_member" "$duplicate_member" "$region"
        done
    done
}

# Each debug region must carry an arm for every language it claims to cover.
# Guards against a copy silently losing a language arm (which the multiset
# equality would still catch as drift, but this pins the shape independently and
# makes the tamper fixture meaningful for non-JS arms — see #133).
#
# The arm sets differ by family (#680) and that asymmetry is the point: only
# languages with a stdout-writing idiom appear in the print region (go/java
# have no breakpoint arm), and only languages with a breakpoint idiom appear in
# the debugger region (ruby has no print arm here).
# The arms are spelled as POSIX bracket classes since #754, and this test is
# deliberately keyed to that spelling rather than loosened to match either form.
# The bracket class is what makes the bash dispatch agree with patterns.py's
# `.lower()`; asserting on `*.py)` again would pass on a tree that had silently
# reverted to a case-SENSITIVE `case`, which is the exact defect #754 fixed. So
# the arm list doubles as the case-insensitivity pin at this dispatch site.
test_debug_region_has_all_language_arms() {
    local body arm
    body="$(extract_shared "$HEALTH_PATTERNS" debug-print-scan)"
    for arm in '*.[Pp][Yy])' '*.[Jj][Ss]' '*.[Gg][Oo])' '*.[Jj][Aa][Vv][Aa]'; do
        assert_contains "$body" "$arm" "debug-print region covers the ${arm} arm"
    done

    body="$(extract_shared "$HEALTH_PATTERNS" debugger-scan)"
    for arm in '*.[Pp][Yy])' '*.[Jj][Ss]' '*.[Rr][Bb])'; do
        assert_contains "$body" "$arm" "debugger region covers the ${arm} arm"
    done
}

# The families must stay SEPARATED, which is the invariant #680 depends on:
# pre-review-gates.sh exempts the print region for a declared `stdout_is_output`
# file and always runs the debugger region. If a breakpoint pattern migrated
# into the print region, that exemption would start silencing breakpoints — a
# real false negative, and one the byte-identical drift check alone would NOT
# catch (it only compares the two copies to each other, so the same mistake
# made in both files passes).
#
# Asserted on BOTH copies: the pair could be internally consistent and still
# wrong.
test_debug_families_stay_separated() {
    local file label print_body debugger_body pattern
    for file in "$HEALTH_PATTERNS" "$PRE_REVIEW_GATES"; do
        label="$(label_for "$file")"
        print_body="$(extract_shared "$file" debug-print-scan)"
        debugger_body="$(extract_shared "$file" debugger-scan)"

        # No breakpoint idiom may appear in the exemptible print region.
        for pattern in 'breakpoint' 'pdb' 'binding\.pry' 'byebug' 'debugger'; do
            assert_not_contains "$print_body" "$pattern" \
                "${label}: print region is free of the '${pattern}' idiom (stays exempt-safe)"
        done

        # ...and no stdout idiom may appear in the never-exempt debugger region,
        # which would make it unreachable for a declared CLI file.
        for pattern in 'print\(' 'console\.' 'fmt\.Print' 'System\.'; do
            assert_not_contains "$debugger_body" "$pattern" \
                "${label}: debugger region is free of the '${pattern}' idiom"
        done
    done
}

# label_for actually DISAMBIGUATES the two pairs. Both pairs' canonical file is
# named `patterns.sh`, so this helper is the only thing keeping pair 2's failure
# messages from reading as pair 1's — and it renders exclusively on the failure
# path, which a green suite never exercises. Without this test, an edit to the
# tail-stripping expression that collapsed both labels back to `patterns.sh`
# would ship green.
test_label_for_disambiguates_the_pairs() {
    assert_equals "check-code-health/patterns.sh" "$(label_for "$HEALTH_PATTERNS")" \
        "label_for keeps the check-code-health copy distinguishable"
    assert_equals "loop-make-it-tested/patterns.sh" "$(label_for "$TESTED_PATTERNS")" \
        "label_for keeps the loop-make-it-tested copy distinguishable"
    assert_equals "ship-issue/pre-review-gates.sh" "$(label_for "$PRE_REVIEW_GATES")" \
        "label_for labels the shared duplicate by its skill dir"

    # The property that matters is DISTINCTNESS, not the strings alone: a bare
    # basename would satisfy neither assertion above nor this one.
    local a b
    a="$(label_for "$HEALTH_PATTERNS")"
    b="$(label_for "$TESTED_PATTERNS")"
    local distinct="no"
    [ "$a" != "$b" ] && distinct="yes"
    assert_equals "yes" "$distinct" "the two same-named patterns.sh copies get different labels"
}

# The shape table and the segmenters cover THE SAME LANGUAGE SET (#725 AC3).
#
# This is the invariant that makes the unified table worth having: advice and
# measurement must not disagree about what a file is. A language with a
# segmenter and no shape emits a generic fallback where a real shape was
# possible; a shape for a language nothing segments is dead advice that will
# never fire. Both are silent — no error, no empty output, just weaker findings
# — which is why they need a structural assertion rather than a behavioral one.
#
# Asserted on BOTH copies of the region and against BOTH runtimes' tables, NOT
# copy-vs-copy: a defect present in both passes an equality check by
# construction ([[parity-gate-hides-shared-defect]]). The awk half is checked by
# its `if (lang == "xx")` arms and the Python half by its dict keys, so the two
# spellings of the same table are each held to the segmenter set independently.
#
# The segmenter set is read from EXT_LANG's VALUES (the language keys), not its
# keys (the extensions): `ts`/`tsx`/`mjs` all map to `js`, and it is the mapped
# language the shape table is keyed by.
test_split_shape_covers_every_segmenter_language() {
    local file label langs lang body found

    # The language set, derived from the shared loc-tables-py region rather than
    # hardcoded — a list retyped here would be a third copy of the same fact and
    # would silently pass when #726/#727/#728 add a language.
    langs="$(extract_shared_multi "$DECOMP_PATTERNS_PY" loc-tables-py |
        command sed -n '/^EXT_LANG = {/,/^}/p' |
        command sed -n 's/^[[:space:]]*"[^"]*":[[:space:]]*"\([^"]*\)",.*$/\1/p' |
        command sort -u)"
    assert_not_empty "$langs" "the segmenter language set is derivable from EXT_LANG"

    # Sanity: the extraction found a plausible set, not one stray line. Six
    # languages today; the assertion is a FLOOR so adding a language does not
    # need an edit here, but a broken extract yielding one value fails.
    local count
    count="$(command printf '%s\n' "$langs" | command wc -l | command tr -d ' ')"
    local enough="no"
    [ "$count" -ge 6 ] && enough="yes"
    assert_equals "yes" "$enough" "EXT_LANG yields the full language set (>= 6, got ${count})"

    # --- Python halves: every segmenter language is a SPLIT_SHAPE key --------
    for file in "$DECOMP_PATTERNS_PY" "$SIZING_PY"; do
        label="$(label_for_multi "$file")"
        body="$(extract_shared_multi "$file" split-shape-py)"
        assert_not_empty "$body" "${label}: split-shape-py region is non-empty"

        for lang in $langs; do
            assert_contains "$body" "\"${lang}\":" \
                "${label}: SPLIT_SHAPE has a ${lang} arm (segmenter exists for it)"
        done
    done

    # --- awk halves: every segmenter language has an `if (lang == ...)` arm --
    for file in "$DECOMP_PATTERNS" "$SIZING"; do
        label="$(label_for_multi "$file")"
        body="$(extract_shared "$file" split-shape-awk)"
        assert_not_empty "$body" "${label}: split-shape-awk region is non-empty"

        for lang in $langs; do
            assert_contains "$body" "lang == \"${lang}\"" \
                "${label}: awk split_shape has a ${lang} arm (segmenter exists for it)"
        done
    done

    # --- the converse: no shape for a language nothing segments -------------
    # Dead advice, and the direction a hand-added arm drifts. Read the Python
    # table's keys back out and require each to be in the segmenter set.
    for file in "$DECOMP_PATTERNS_PY" "$SIZING_PY"; do
        label="$(label_for_multi "$file")"
        for lang in $(extract_shared_multi "$file" split-shape-py |
            command sed -n '/^SPLIT_SHAPE = {/,/^}/p' |
            command sed -n 's/^[[:space:]]*"\([^"]*\)":.*$/\1/p'); do
            found="no"
            for l2 in $langs; do
                [ "$lang" = "$l2" ] && found="yes"
            done
            assert_equals "yes" "$found" \
                "${label}: SPLIT_SHAPE key ${lang} is a language some segmenter produces"
        done
    done
}

# synced_verdict CANONICAL DUPLICATE REGION — what assert_region_synced prints,
# then `verdict=failed` or `verdict=ok`. Run it in a `$( )`: the subshell keeps an
# EXPECTED failure out of the calling test's own status.
synced_verdict() {
    TEST_STATUS=""
    assert_region_synced "$1" "$2" "$3"
    printf 'verdict=%s\n' "${TEST_STATUS:-ok}"
}

# The LIVE comparison treats indentation by language (#1619). Driven through
# assert_region_synced itself, over real files: the tamper fixtures normalize their
# own tampered text, so it would stay green if the live path went back to
# trimming Python.
#
#   python — the reported edit: marked_block_end's final `return 0` moves into the
#            loop above it, in ship-issue's copy only. Must fail, naming the region.
#   shell  — one region at two nesting depths. Must pass, which is what the
#            shell-side trim exists for.
test_live_comparison_respects_indentation_by_language() {
    local tmpdir member out

    tmpdir="$(command mktemp -d)" || {
        skip_test "mktemp unavailable"
        return 0
    }

    # loc_attributes.py is the member's LAST file; swap in a copy of it.
    assert_contains "${SIZING_PY##*+}" "/loc_attributes.py" "the member ends with loc_attributes.py"
    member="${SIZING_PY%+*}+$tmpdir/loc_attributes.py"

    command cp "${SIZING_PY##*+}" "$tmpdir/loc_attributes.py"
    out="$(synced_verdict "$DECOMP_PATTERNS_PY" "$member" loc-attributes-py)"
    assert_equals "verdict=ok" "$out" "an unedited copy of loc_attributes.py is in sync"

    command awk '
        /^def / { hit = ($0 ~ /^def marked_block_end\(/) }
        hit && $0 == "    return 0" { $0 = "        return 0" }
        { print }
    ' "${SIZING_PY##*+}" >"$tmpdir/loc_attributes.py"
    out="$(synced_verdict "$DECOMP_PATTERNS_PY" "$member" loc-attributes-py)"
    assert_contains "$out" "shared:loc-attributes-py drifted" "an indent-only Python edit is named as drift"
    assert_contains "$out" "verdict=failed" "an indent-only Python edit fails the gate"

    printf '%s\n' '# >>> shared:depth-probe' 'if x; then' '    y' 'fi' \
        '# <<< shared:depth-probe' >"$tmpdir/flat.sh"
    command sed 's/^/        /' "$tmpdir/flat.sh" >"$tmpdir/nested.sh"
    out="$(synced_verdict "$tmpdir/flat.sh" "$tmpdir/nested.sh" depth-probe)"
    assert_equals "verdict=ok" "$out" "shell copies differing only in nesting depth are in sync"

    command rm -rf "$tmpdir"
}

# Every region registered for the Python pair has a tamper case, and vice versa.
#
# Guarded by NAME SETS rather than counts: a count check passes when one region
# is added and another dropped in the same edit, which is exactly the bookkeeping
# error this catches. The failure mode it prevents is a region sitting in
# SHARED_PAIRS with no fixture ever proving the comparison reaches it — green,
# and unproven.
test_py_regions_and_tampers_agree() {
    local entry canonical_rel duplicate_rel regions declared r r2 found

    declared=""
    for entry in "${SHARED_PAIRS[@]}"; do
        IFS='|' read -r canonical_rel duplicate_rel regions <<<"$entry"
        case "$canonical_rel" in
            *.py) declared="$regions" ;;
        esac
    done

    assert_not_empty "$declared" "a .py pair is registered in SHARED_PAIRS"

    for r in $declared; do
        found="no"
        for r2 in $PY_REGIONS; do
            [ "$r" = "$r2" ] && found="yes"
        done
        assert_equals "yes" "$found" "region ${r} from SHARED_PAIRS has a tamper case"
    done
    for r in $PY_REGIONS; do
        found="no"
        for r2 in $declared; do
            [ "$r" = "$r2" ] && found="yes"
        done
        assert_equals "yes" "$found" "tampered region ${r} is actually registered in SHARED_PAIRS"
    done
}

# Reassembly is ORDER-PRESERVING (#772).
#
# The contract says a multi-file region concatenates in LIST order. Nothing
# above would notice if extract_shared_multi sorted the paths, globbed them, or
# read them backwards: every region currently lives whole inside ONE file of its
# member, so any order yields the same bytes per region. That makes the ordering
# rule true-by-accident today and silently breakable tomorrow — the moment a
# region does span two files, a sorted implementation would compare a correct
# member against a reordered one and report drift on two identical copies.
#
# So this asserts the property directly, on a purpose-built fixture: ONE region
# genuinely SPANNING two temp files, extracted by a SINGLE extract_shared_multi
# call per order. That single call is essential. An earlier version of this test
# made two calls and concatenated them at the call site — which put the ordering
# in the TEST's hands, not the function's, so mutating extract_shared_multi to
# `sort` its paths left it green. It was a tautology, and the mutation round is
# what surfaced it ([[anchored-regex-tautological-test]]).
#
# Temp files rather than the real modules for the same reason: no real region
# spans files today, so any pair of real regions would concatenate identically
# in either order and prove nothing.
test_multifile_reassembly_preserves_list_order() {
    local tmpdir file_a file_b forward reverse differs same_set

    tmpdir="$(command mktemp -d)" || {
        skip_test "mktemp unavailable"
        return 0
    }
    file_a="$tmpdir/a.py"
    file_b="$tmpdir/b.py"

    # ONE region, two files. Each half is meaningless alone; the ordered
    # concatenation is the region.
    command cat >"$file_a" <<'FIXTURE'
# >>> shared:order-probe (sync: b.py)
ALPHA = 1
BRAVO = 2
# <<< shared:order-probe
FIXTURE
    command cat >"$file_b" <<'FIXTURE'
# >>> shared:order-probe (sync: a.py)
CHARLIE = 3
DELTA = 4
# <<< shared:order-probe
FIXTURE

    # A SINGLE call per order — the function does the concatenating, which is
    # the whole point.
    forward="$(extract_shared_multi "${file_a}+${file_b}" order-probe | normalize)"
    reverse="$(extract_shared_multi "${file_b}+${file_a}" order-probe | normalize)"

    command rm -rf "$tmpdir"

    assert_not_empty "$forward" "forward-order reassembly is non-empty"
    assert_not_empty "$reverse" "reverse-order reassembly is non-empty"

    # The region really does span both files — otherwise the order assertion
    # below could pass on a one-file extract for the wrong reason.
    assert_contains "$forward" "ALPHA = 1" "the reassembled region includes the FIRST file's lines"
    assert_contains "$forward" "CHARLIE = 3" "the reassembled region includes the SECOND file's lines"

    assert_equals "ALPHA = 1" "$(command printf '%s\n' "$forward" | command head -1)" \
        "list order decides which file's lines come first"
    assert_equals "CHARLIE = 3" "$(command printf '%s\n' "$reverse" | command head -1)" \
        "reversing the member reverses the reassembly (order is preserved, not sorted)"

    # Same LINES, different ORDER — which is exactly what an ordered-multiset
    # comparison must distinguish and a sorted one cannot. A `sort`-ing
    # implementation would make these two equal, which is the mutation.
    differs="no"
    [ "$forward" != "$reverse" ] && differs="yes"
    assert_equals "yes" "$differs" \
        "reassembling a member in reverse order yields different text (order is preserved, not sorted)"

    same_set="no"
    [ "$(command printf '%s\n' "$forward" | command sort)" = \
        "$(command printf '%s\n' "$reverse" | command sort)" ] && same_set="yes"
    assert_equals "yes" "$same_set" \
        "both orders carry the SAME lines (the difference is order alone, not content)"
}

# A member naming a file that does not exist FAILS, on every file of the list
# (#772).
#
# The mutation round found this untested: neutering the per-file
# assert_file_exists in test_all_regions_match to check only the first path left
# the suite green, because every registered member's files do exist. A rule with
# no negative fixture is a rule nothing proves.
#
# Asserted on the HELPER rather than by corrupting SHARED_PAIRS: the property is
# that a missing constituent is DETECTABLE, and extract_shared_multi returning
# empty for it is what makes the existence check load-bearing. A member whose
# second file is absent must not silently reassemble as if it were a one-file
# member.
test_missing_constituent_is_detectable() {
    local tmpdir file_a present absent

    tmpdir="$(command mktemp -d)" || {
        skip_test "mktemp unavailable"
        return 0
    }
    file_a="$tmpdir/a.py"
    command cat >"$file_a" <<'FIXTURE'
# >>> shared:absent-probe (sync: ghost.py)
ALPHA = 1
# <<< shared:absent-probe
FIXTURE

    # Every path of the member must be seen by split_member, including one that
    # does not exist — that is what lets missing_member_files fire on it.
    absent="$(split_member "${file_a}+${tmpdir}/ghost.py" | command sed -n '2p')"
    assert_equals "${tmpdir}/ghost.py" "$absent" \
        "split_member yields the missing path too (so existence can be asserted on it)"

    local ghost_exists="yes"
    [ -f "${tmpdir}/ghost.py" ] || ghost_exists="no"
    assert_equals "no" "$ghost_exists" "the probe path is genuinely absent"

    # THE RULE ITSELF, driven over a member whose SECOND file is missing. This
    # is the assertion the mutation round demanded: checking only the first path
    # returns empty here and fails this line.
    assert_equals "${tmpdir}/ghost.py" \
        "$(missing_member_files "${file_a}+${tmpdir}/ghost.py")" \
        "missing_member_files names the absent SECOND file of a member"

    # ...and a fully-present member reports nothing, so the check cannot be
    # passing by always returning something.
    assert_equals "" "$(missing_member_files "${file_a}+${file_a}")" \
        "missing_member_files is silent when every file of the member exists"

    # A missing FIRST file is caught too — the converse direction, so the rule
    # is not merely 'inspect the tail'.
    assert_equals "${tmpdir}/ghost.py" \
        "$(missing_member_files "${tmpdir}/ghost.py+${file_a}")" \
        "missing_member_files names the absent FIRST file of a member"

    # THE RELATIVE ARM, driven with an explicit root. Every assertion above
    # passes ABSOLUTE paths, which take the `/*` branch — but SHARED_PAIRS
    # entries are repo-RELATIVE, so the `*)` branch is the one that actually
    # runs in production. The mutation round found it untested: neutering the
    # relative arm to a no-op left the suite green, because every real member's
    # files exist and no fixture reached that branch with an absent path.
    #
    # This is why missing_member_files takes a root parameter at all.
    assert_equals "ghost.py" \
        "$(missing_member_files "a.py+ghost.py" "$tmpdir")" \
        "missing_member_files names an absent RELATIVE path (the arm SHARED_PAIRS actually uses)"
    assert_equals "" \
        "$(missing_member_files "a.py" "$tmpdir")" \
        "a present RELATIVE path reports nothing (the relative arm is not always-failing)"

    # The present half still extracts, so a missing constituent degrades to a
    # SHORTER region rather than an error — which is precisely why the explicit
    # per-file existence assertion is required and cannot be inferred from a
    # non-empty extract.
    # stderr is silenced HERE ONLY, and only because the missing file is the
    # POINT of this fixture — awk's "cannot open" is the expected noise, and
    # letting it through would print a scary line in a passing report. It is
    # deliberately NOT silenced inside extract_shared_multi: everywhere else a
    # missing file is a real defect and must be loud.
    present="$(extract_shared_multi "${file_a}+${tmpdir}/ghost.py" absent-probe 2>/dev/null | normalize)"
    command rm -rf "$tmpdir"

    assert_equals "ALPHA = 1" "$present" \
        "a member with a missing file reassembles SILENTLY from the rest — the existence check is what catches it"
}

# A member's files are ALL required to exist, and split_member handles the
# one-element case unchanged (#772).
#
# The one-element assertion is what keeps every pre-#772 entry in SHARED_PAIRS
# honest: those members are still written as bare paths, and if split_member
# mangled a path with no `+` in it, four of the five pinned pairs would break at
# once.
test_split_member_handles_both_shapes() {
    local single multi count

    single="$(split_member "path/to/file.py")"
    assert_equals "path/to/file.py" "$single" \
        "a member with no '+' is returned unchanged (every pre-#772 entry keeps working)"

    multi="$(split_member "a.py+b.py+c.py")"
    count="$(command printf '%s\n' "$multi" | command wc -l | command tr -d ' ')"
    assert_equals "3" "$count" "a three-file member splits into three paths"
    assert_equals "a.py" "$(command printf '%s\n' "$multi" | command head -1)" \
        "split_member preserves the first path"
    assert_equals "c.py" "$(command printf '%s\n' "$multi" | command tail -1)" \
        "split_member preserves the last path"

    # label_for_multi must distinguish the shapes, or a failure in the third
    # file of a member reads as one in the first.
    assert_equals "to/file.py" "$(label_for_multi "path/to/file.py")" \
        "label_for_multi renders a single-file member as a plain label"
    assert_contains "$(label_for_multi "x/a.py+x/b.py+x/c.py")" "+2 more" \
        "label_for_multi marks a multi-file member with its extra count"
}

# The Python regions obey the column-zero rule stated in the header — the rule
# that lets normalize_py compare absolute indentation: both copies sit at the
# same depth.
#
# Asserted on BOTH copies: the pair could be internally consistent and still
# both wrong, which the byte-identical drift check alone cannot see
# ([[parity-gate-hides-shared-defect]]). Checked against the RAW extract, before
# either normalizer, so the check does not depend on which one a region gets.
#
# The property: every non-blank, non-continuation line in a shared Python region
# starts at column 0 or is part of a def/class body, and the region never OPENS
# at an indented line. A region opening indented would mean a fragment of a
# function body had been shared, which is the shape the rule forbids.
test_py_regions_start_at_column_zero() {
    local file label region first col0
    for file in "$DECOMP_PATTERNS_PY" "$SIZING_PY"; do
        label="$(label_for_multi "$file")"
        for region in $PY_REGIONS; do
            # First non-blank line of the raw (un-normalized) extract.
            first="$(extract_shared_multi "$file" "$region" |
                command grep -v '^[[:space:]]*$' | command head -1)"
            assert_not_empty "$first" "${label}: ${region} has a non-blank first line"

            col0="no"
            case "$first" in
                [!\ ]*) col0="yes" ;;
            esac
            assert_equals "yes" "$col0" \
                "${label}: ${region} opens at column zero (no shared function-body fragment)"
        done
    done
}

source_fragments "$SCRIPT_DIR/validate-shared-scanner-sync" \
    10-drift-detector.sh

run_test test_all_regions_match "All shared regions match across every pinned pair"
run_test test_label_for_disambiguates_the_pairs "label_for disambiguates the two same-named patterns.sh copies"
run_test test_debug_region_has_all_language_arms "Debug regions cover every advertised language arm"
run_test test_debug_families_stay_separated "Print and debugger families stay in separate regions (#680)"
run_fragment_test test_detector_fires_on_drift "Drift detector fires on a tampered region (print + debugger + is-test-file)"
run_fragment_test test_detector_fires_on_py_region_drift "Drift detector fires across the py-public-symbols pair (#609)"
run_fragment_test test_detector_fires_on_loc_region_drift "Drift detector fires across the LOC-engine pair (#695)"
run_fragment_test test_detector_fires_on_segmenter_region_drift "Drift detector fires across the unit-segmenter pair (#695)"
run_fragment_test test_detector_fires_on_split_shape_region_drift "Drift detector fires across the split-shape awk pair (#725)"
run_test test_split_shape_covers_every_segmenter_language "Split-shape keys and segmenter languages are the same set (#725)"
run_fragment_test test_detector_fires_on_bash_region_drift "Drift detector fires across the bash-source regions: prose classification, lang table, attribute readers (#724, #844, #1623)"
run_fragment_test test_detector_fires_on_python_primary_drift "Drift detector fires across every region of the Python-primary pair (#730)"
run_test test_live_comparison_respects_indentation_by_language "Live comparison: Python indent drift fails, shell nesting depth passes (#1619)"
run_test test_py_regions_and_tampers_agree "Every registered Python region has a tamper case, and vice versa (#730)"
run_test test_split_member_handles_both_shapes "split_member handles single- and multi-file members (#772)"
run_test test_multifile_reassembly_preserves_list_order "Multi-file reassembly preserves list order (#772)"
run_test test_missing_constituent_is_detectable "A missing constituent file of a member is detectable (#772)"
run_fragment_test test_detector_fires_on_multifile_member_drift "Drift detector fires when one constituent file of a multi-file member drifts (#772)"
run_test test_py_regions_start_at_column_zero "Python regions open at column zero, so both copies compare at one depth (#730)"

generate_report
