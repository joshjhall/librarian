#!/usr/bin/env bash
# Gate for the repo-baseline test-tier standard (#1312).
#
# dev-core's repo-baseline/test-tiers.md states WHEN each part of a repo's test
# suite runs and the contract every test selector keeps. This gate pins the
# structure an audit (check-repo-baseline, #1218) and the language slices read:
#
#   - test-tiers.md has a table row for each of the five tiers, and each of the
#     six selector-contract rules, under the bold lead-ins the audit keys on;
#   - every language slice names its selector in a `**Selector.**` paragraph
#     inside `## Test framework & runner` (slice-contract.md);
#   - core.md points § 6 at the companion and its § 8 checklist has the
#     tiering rows;
#   - librarian's own deleted-path fallback is reported as an OPEN gap: every
#     list item or paragraph citing #1296, in test-tiers.md, core.md and every
#     slice, uses the canonical marker (see gap_problems) — never "pinned".
#
# Each check is a *_problems function that prints one line per problem, so the
# fixtures below can prove every check fires. Fails closed on a vacuous corpus:
# zero slices is a failure, not a pass.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

SKILL_DIR="$REPO_ROOT/plugins/dev-core/skills/repo-baseline"
TIERS="$SKILL_DIR/test-tiers.md"
CORE="$SKILL_DIR/core.md"
SLICES_DIR="$SKILL_DIR/languages"

test_suite "repo-baseline test tiers"

WORKDIR="$(command mktemp -d)"
trap 'command rm -rf "$WORKDIR"' EXIT

TIER_NAMES="pre-push
MR / PR gate
default branch post-merge
scheduled
release"

CONTRACT_RULES="**One mapping source, one script.**
**Fails toward running more.**
**Prints its selection and the reason.**
**An override forces the full suite.**
**A patch-identical rebase may skip, and records it.**
**A red default branch blocks merges.**"

# section_body <file> <heading text> — the lines under `## <heading text>` up to
# the next `## ` heading, skipping fenced blocks so a fenced heading neither
# opens nor closes a section.
section_body() {
    local file="$1" want="## $2" line in=0 fence=0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            '```'*)
                fence=$((1 - fence))
                [ "$in" -eq 1 ] && command printf '%s\n' "$line"
                continue
                ;;
        esac
        if [ "$fence" -eq 0 ]; then
            case "$line" in
                '## '*)
                    if [ "$line" = "$want" ]; then in=1; else in=0; fi
                    continue
                    ;;
            esac
        fi
        [ "$in" -eq 1 ] && command printf '%s\n' "$line"
    done <"$file"
    return 0
}

# has_line_prefix <text> <prefix> — succeeds when a line of <text> starts with
# <prefix>. Pure bash: no grep pipe, so no pipefail/SIGPIPE inversion.
has_line_prefix() {
    local text="$1" prefix="$2" line
    while IFS= read -r line; do
        case "$line" in "$prefix"*) return 0 ;; esac
    done <<EOF
$text
EOF
    return 1
}

# tiers_problems <test-tiers file>
tiers_problems() {
    local file="$1" body rules name rule
    body="$(section_body "$file" "The tier model")"
    while IFS= read -r name; do
        has_line_prefix "$body" "| \`$name\` |" ||
            command printf 'tier row missing: %s\n' "$name"
    done <<EOF
$TIER_NAMES
EOF
    rules="$(section_body "$file" "The selector contract")"
    while IFS= read -r rule; do
        has_line_prefix "$rules" "- $rule" ||
            command printf 'contract rule missing: %s\n' "$rule"
    done <<EOF
$CONTRACT_RULES
EOF
    [[ "$rules" == *"#1277"* ]] ||
        command printf 'contract does not cross-reference #1277\n'
    # #1601: --stable ignores whitespace, and commit-by-commit matching accepts a
    # range that dropped or reordered commits. Joined lines, so a reflow is free.
    local flat
    flat="$(command printf '%s' "$rules" | command tr -s '\n ' '  ')"
    [[ "$flat" == *'`git patch-id --verbatim` values in the same order'* ]] ||
        command printf 'patch-identical rule does not compare --verbatim IDs in order\n'
    [[ "$flat" == *'the whole pushed range matches **one** already-tested range'* ]] ||
        command printf 'patch-identical rule does not match the whole range to one tested range\n'
    [[ "$flat" == *'no patch ID, such as a merge, never qualifies'* ]] ||
        command printf 'patch-identical rule does not disqualify a range holding a merge\n'
    # AC: the Rust selector stays PROVISIONAL until its slice (#1214) exists.
    local chunk rust=""
    while IFS= read -r chunk; do
        case "$chunk" in *"**rust**"*) rust="$chunk" ;; esac
    done <<EOF
$(text_chunks "$(section_body "$file" "Per-language selectors")")
EOF
    case "$rust" in
        *provisional*"#1214"* | *"#1214"*provisional*) ;;
        *) command printf 'rust selector is not marked provisional pending #1214\n' ;;
    esac
    # AC: narrow.sh is NAMED as the reference implementation.
    [[ "$(section_body "$file" "Reference implementation")" == *'`tests/lib/narrow.sh`'* ]] ||
        command printf 'reference implementation does not name tests/lib/narrow.sh\n'
    return 0
}

# slice_selector_problems <slice file>
slice_selector_problems() {
    local file="$1" body name chunk sel=""
    name="$(command basename "$file")"
    body="$(section_body "$file" "Test framework & runner")"
    if ! has_line_prefix "$body" "**Selector.**"; then
        command printf '%s: no **Selector.** paragraph in Test framework & runner\n' "$name"
        return 0
    fi
    # Substance, like the § 8 row: the contract's deleted-path rule must be
    # named, so a slice cannot silently drop it from its selector.
    while IFS= read -r chunk; do
        case "$chunk" in "**selector.**"*) sel="$chunk" ;; esac
    done <<EOF
$(text_chunks "$body")
EOF
    [[ "$sel" == *deleted* ]] ||
        command printf '%s: **Selector.** paragraph does not name the deleted-path rule\n' "$name"
    return 0
}

# core_problems <core file>
core_problems() {
    local file="$1" six eight
    six="$(section_body "$file" "6. Test minimum")"
    eight="$(section_body "$file" "8. Checklist")"
    [[ "$six" == *'`test-tiers.md`'* ]] ||
        command printf 'core.md § 6 does not point at test-tiers.md\n'
    has_line_prefix "$eight" "- [ ] tests are tiered" ||
        command printf 'core.md § 8 has no tiering checklist row\n'
    has_line_prefix "$eight" "- [ ] one selector" ||
        command printf 'core.md § 8 has no selector checklist row\n'
    # The selector row's substance, not just its opening words: #1218's audit
    # keys on the deleted-path, cross-cutting, and label-override clauses.
    local chunk row="" word
    while IFS= read -r chunk; do
        case "$chunk" in "- [ ] one selector"*) row="$chunk" ;; esac
    done <<EOF
$(text_chunks "$eight")
EOF
    if [ -n "$row" ]; then
        for word in deleted cross-cutting label; do
            [[ "$row" == *"$word"* ]] ||
                command printf 'core.md § 8 selector row lacks "%s"\n' "$word"
        done
    fi
    return 0
}

# text_chunks <text> — one lowercased line per list item OR paragraph. A chunk
# starts at a list marker (`- `, `* `, `+ `, or `1. `, at ANY indent, so a
# nested sub-bullet or a numbered item is its own chunk rather than borrowing
# a neighbour's wording) or after a blank line
# (whitespace-only counts as blank). Every other line is a continuation, joined
# with its indent stripped so a wrapped phrase ("open" / "gap") rejoins with a
# single space.
_text_chunks_raw() {
    local line body chunk="" on=0
    while IFS= read -r line; do
        body="${line#"${line%%[![:space:]]*}"}"
        if [ -z "$body" ]; then
            [ "$on" -eq 1 ] && command printf '%s\n' "$chunk"
            chunk=""
            on=0
            continue
        fi
        case "$body" in
            '- '* | '* '* | '+ '* | [0-9]'. '* | [0-9][0-9]'. '*)
                [ "$on" -eq 1 ] && command printf '%s\n' "$chunk"
                chunk="$body"
                on=1
                ;;
            *)
                if [ "$on" -eq 1 ]; then
                    chunk="$chunk $body"
                else
                    chunk="$body"
                    on=1
                fi
                ;;
        esac
    done <<EOF
$1
EOF
    [ "$on" -eq 1 ] && command printf '%s\n' "$chunk"
    return 0
}

# count_of <haystack> <needle> — non-overlapping occurrences, pure bash.
count_of() {
    local s="$1" n="$2" c=0
    while [[ "$s" == *"$n"* ]]; do
        s="${s#*"$n"}"
        c=$((c + 1))
    done
    command printf '%s' "$c"
}

text_chunks() {
    _text_chunks_raw "$1" | command tr '[:upper:]' '[:lower:]'
}

# GAP_MARKER — the one canonical spelling of the #1296 status.
GAP_MARKER="is an open gap (#1296)"

# gap_problems <label> <text> [require-cite] — the deleted-path fallback is an
# open gap citing #1296, never described as pinned.
#
# This pins a CANONICAL SPELLING, not a meaning: every list item or paragraph
# that mentions #1296 must contain "$GAP_MARKER", and every "#1296" in it must
# be that marker's own. Two review cycles showed a negation denylist does not
# converge ("was an open gap", "formerly…", "the open gap is closed" each
# slipped past the last list). An exact affirmative present-tense marker
# rejects all of them at once, because none contains it, and the
# every-citation-is-the-marker count rejects a second "pinned (#1296)" in the
# same chunk. It is still a string check: a sentence can be built to pass.
# Its job is to make the ordinary edit — rewording the gap when #1296 closes —
# fail here, so that closing it is a deliberate change to this gate too.
# With require-cite=1 (the default) the text must cite #1296; a slice passes 0.
gap_problems() {
    local label="$1" text="$2" require="${3:-1}" chunk cited=0
    while IFS= read -r chunk; do
        case "$chunk" in *"#1296"*) ;; *) continue ;; esac
        cited=1
        if [[ "$chunk" != *"$GAP_MARKER"* ]]; then
            command printf '%s: an item cites #1296 without "%s"\n' "$label" "$GAP_MARKER"
        elif [ "$(count_of "$chunk" "#1296")" != "$(count_of "$chunk" "$GAP_MARKER")" ]; then
            command printf '%s: an item cites #1296 outside "%s"\n' "$label" "$GAP_MARKER"
        fi
    done <<EOF
$(text_chunks "$text")
EOF
    [ "$require" -eq 0 ] || [ "$cited" -eq 1 ] ||
        command printf '%s: deleted-path gap does not cite #1296\n' "$label"
    return 0
}

slice_files() {
    local f
    for f in "$SLICES_DIR"/*.md; do
        [ -f "$f" ] && command printf '%s\n' "$f"
    done
    return 0
}

# --- the real tree -----------------------------------------------------------

test_tiers_file_conforms() {
    assert_file_exists "$TIERS" "test-tiers.md exists"
    assert_equals "" "$(tiers_problems "$TIERS")" "test-tiers.md names every tier and contract rule"
}

test_slices_name_a_selector() {
    local slices f problems=""
    slices="$(slice_files)"
    assert_not_empty "$slices" "At least one language slice exists (vacuity guard)"
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        problems="$problems$(slice_selector_problems "$f")"
    done <<EOF
$slices
EOF
    assert_equals "" "$problems" "Every slice names its selector"
}

test_core_points_at_tiers() {
    assert_equals "" "$(core_problems "$CORE")" "core.md § 6 and § 8 carry the tier rows"
}

test_deleted_path_gap_is_open() {
    # WHOLE files, not one section each: a #1296 citation anywhere in them is
    # held to the marker, so there is no unchecked section to make the claim in.
    assert_equals "" "$(gap_problems test-tiers.md "$(command cat "$TIERS")")" \
        "test-tiers.md reports the deleted-path fallback as an open gap"
    assert_equals "" "$(gap_problems core.md "$(command cat "$CORE")")" \
        "core.md reports the deleted-path fallback as an open gap"
    # Each file's required citation sits where the reader looks for it.
    assert_contains "$(section_body "$TIERS" "Reference implementation")" "$GAP_MARKER" \
        "test-tiers.md § Reference implementation carries the gap"
    assert_contains "$(section_body "$CORE" "9. Status in librarian (as of this spec)")" "$GAP_MARKER" \
        "core.md § 9 carries the gap"
    # A slice need not cite #1296, but any slice that does is held to the same
    # marker — otherwise it is an unchecked third place to make the claim.
    local f problems=""
    for f in "$SLICES_DIR"/*.md; do
        [ -f "$f" ] || continue
        problems="$problems$(gap_problems "$(command basename "$f")" "$(command cat "$f")" 0)"
    done
    assert_equals "" "$problems" "Every slice that cites #1296 calls it an open gap"
    assert_contains "$(command cat "$SLICES_DIR/shell.md")" "#1296" \
        "The shell slice cites #1296, so the slice check above is not vacuous"
}

# --- fixtures: every check fires ---------------------------------------------

test_fixture_tier_row_missing_fires() {
    local f="$WORKDIR/tiers-missing.md"
    command sed '/^| `scheduled` |/d' "$TIERS" >"$f"
    assert_contains "$(tiers_problems "$f")" "tier row missing: scheduled" \
        "A dropped tier row is reported"
}

test_fixture_contract_rule_missing_fires() {
    local f="$WORKDIR/tiers-rule.md"
    command sed 's/\*\*Fails toward running more\.\*\*/Fails toward running more./' "$TIERS" >"$f"
    assert_contains "$(tiers_problems "$f")" "contract rule missing: **Fails toward running more.**" \
        "A dropped contract rule is reported"
}

test_fixture_patch_id_rule_weakened_fires() {
    local f="$WORKDIR/tiers-patch-id.md"
    command sed 's/`git patch-id --verbatim`/`git patch-id --stable`/' "$TIERS" >"$f"
    assert_contains "$(tiers_problems "$f")" "does not compare --verbatim IDs in order" \
        "A rule that compares whitespace-blind --stable IDs is reported"
    command sed 's/\*\*one\*\* already-tested range/already-tested ranges/' "$TIERS" >"$f"
    assert_contains "$(tiers_problems "$f")" "does not match the whole range to one tested range" \
        "A rule that pools IDs from several tested ranges is reported"
    command sed 's/never qualifies\./may qualify./' "$TIERS" >"$f"
    assert_contains "$(tiers_problems "$f")" "does not disqualify a range holding a merge" \
        "A rule that lets a merge-holding range skip is reported"
}

test_fixture_contract_without_1277_fires() {
    local f="$WORKDIR/tiers-1277.md"
    command sed 's/#1277/#0000/g' "$TIERS" >"$f"
    assert_contains "$(tiers_problems "$f")" "does not cross-reference #1277" \
        "A contract without the merge-queue cross-reference is reported"
}

test_fixture_slice_without_selector_fires() {
    local f="$WORKDIR/slice.md"
    command printf '## Test framework & runner\n\nbats.\n\n## Size-budget override\n\n**Selector.** too late\n' >"$f"
    assert_contains "$(slice_selector_problems "$f")" "no **Selector.** paragraph" \
        "A selector outside Test framework & runner does not count"
}

test_fixture_fenced_heading_does_not_open_section() {
    local f="$WORKDIR/fenced.md"
    command printf '## Other\n\n```md\n## Test framework & runner\n**Selector.** fenced\n```\n' >"$f"
    assert_contains "$(slice_selector_problems "$f")" "no **Selector.** paragraph" \
        "A fenced heading does not open the section"
}

test_fixture_core_row_missing_fires() {
    local f="$WORKDIR/core.md"
    command sed '/^- \[ \] tests are tiered/d' "$CORE" >"$f"
    assert_contains "$(core_problems "$f")" "no tiering checklist row" \
        "A dropped checklist row is reported"
}

test_fixture_core_selector_row_missing_fires() {
    local f="$WORKDIR/core-selector.md"
    command sed '/^- \[ \] one selector/d' "$CORE" >"$f"
    assert_contains "$(core_problems "$f")" "no selector checklist row" \
        "A dropped selector checklist row is reported"
}

test_fixture_core_pointer_missing_fires() {
    local f="$WORKDIR/core-pointer.md"
    command sed 's/`test-tiers\.md`/the companion/g' "$CORE" >"$f"
    assert_contains "$(core_problems "$f")" "does not point at test-tiers.md" \
        "A § 6 without the companion pointer is reported"
}

test_fixture_gap_claimed_pinned_fires() {
    local p
    # Every rewording review cycles found past an earlier version, plus the
    # plain ones. None carries the canonical marker, so all must fire.
    for p in "- deleted-path fallback pinned in #1296" \
        "- deleted paths fall back to full; see #1296 which pins it" \
        "- the fallback is covered by tests
  (#1296)." \
        "- the fallback is not an open gap (#1296)" \
        "- it is no longer an open gap; now pinned (#1296)" \
        "- the fallback isn't an open gap (#1296)" \
        "- it was an open gap until #1296 pinned it" \
        "- formerly an open gap, now pinned (#1296)" \
        "- the open gap is closed (#1296)"; do
        assert_contains "$(gap_problems x "$p")" "without \"$GAP_MARKER\"" \
            "A #1296 citation without the canonical marker is reported: $p"
    done
    assert_contains "$(gap_problems x "- the fallback is an open gap (#1296), now pinned by #1296")" \
        "outside \"$GAP_MARKER\"" \
        "A second #1296 citation beside the marker is reported"
    assert_contains "$(gap_problems x "- deleted paths fall back")" "does not cite #1296" \
        "An uncited deleted-path claim is reported"
    assert_equals "" "$(gap_problems x "- the fallback is an open
  gap (#1296): not pinned.")" \
        "A wrapped marker is accepted (joined across lines)"
}

test_fixture_chunking_isolates_items() {
    # A nested sub-bullet is its own chunk: the parent's marker must not
    # satisfy the child's contrary claim.
    assert_contains "$(gap_problems x "- the fallback is an open gap (#1296).
  - but it is pinned (#1296)")" "without \"$GAP_MARKER\"" \
        "A nested sub-bullet citing #1296 is checked on its own"
    # A whitespace-only line separates paragraphs like an empty one.
    assert_contains "$(gap_problems x "The fallback is an open gap (#1296).
   
It is pinned (#1296).")" "without \"$GAP_MARKER\"" \
        "A whitespace-only line separates paragraphs"
}

test_fixture_selector_without_deleted_fires() {
    local f="$WORKDIR/slice-nodel.md"
    command printf '## Test framework & runner\n\n**Selector.** text match on the changed\npath; cross-cutting paths select everything.\n' >"$f"
    assert_contains "$(slice_selector_problems "$f")" "does not name the deleted-path rule" \
        "A Selector paragraph without the deleted-path rule is reported"
}

test_fixture_numbered_items_split() {
    # A numbered item is its own chunk: a neighbour's marker must not cover it.
    assert_contains "$(gap_problems x "1. the fallback is an open gap (#1296).
2. but it is pinned (#1296).")" "without \"$GAP_MARKER\"" \
        "A numbered item citing #1296 is checked on its own"
}

test_fixture_slice_paragraph_gap_fires() {
    local para="**Selector.** The reference is narrow.sh,
which covers deletions (#1296)."
    assert_contains "$(gap_problems shell.md "$para" 0)" "without \"$GAP_MARKER\"" \
        "A slice PARAGRAPH (not a list item) citing #1296 is checked"
    assert_equals "" "$(gap_problems shell.md "**Selector.** text match, no citation." 0)" \
        "A slice that does not cite #1296 passes with require-cite off"
}

test_fixture_selector_row_clause_missing_fires() {
    local f="$WORKDIR/core-clause.md"
    command sed 's/unmapped, deleted, or cross-cutting/unmapped or cross-cutting/' "$CORE" >"$f"
    assert_contains "$(core_problems "$f")" 'selector row lacks "deleted"' \
        "A selector row that drops the deleted-path clause is reported"
}

test_fixture_rust_not_provisional_fires() {
    local f="$WORKDIR/tiers-rust.md"
    command sed 's/Provisional until the Rust slice (#1214) adopts it\./The Rust slice uses it./' "$TIERS" >"$f"
    assert_contains "$(tiers_problems "$f")" "not marked provisional pending #1214" \
        "A Rust selector no longer marked provisional is reported"
}

test_fixture_reference_unnamed_fires() {
    local f="$WORKDIR/tiers-ref.md"
    command sed 's/`tests\/lib\/narrow\.sh`/the narrowing library/g' "$TIERS" >"$f"
    assert_contains "$(tiers_problems "$f")" "does not name tests/lib/narrow.sh" \
        "A reference section that stops naming narrow.sh is reported"
}

run_test test_tiers_file_conforms "test-tiers.md has every tier row and contract rule"
run_test test_slices_name_a_selector "Every language slice names its selector"
run_test test_core_points_at_tiers "core.md points at the tiers and carries the checklist rows"
run_test test_deleted_path_gap_is_open "The deleted-path fallback is an open gap citing #1296"
run_test test_fixture_tier_row_missing_fires "Fixture: a missing tier row is reported"
run_test test_fixture_contract_rule_missing_fires "Fixture: a missing contract rule is reported"
run_test test_fixture_patch_id_rule_weakened_fires "Fixture: a weakened patch-identical rule is reported"
run_test test_fixture_contract_without_1277_fires "Fixture: a missing #1277 cross-reference is reported"
run_test test_fixture_slice_without_selector_fires "Fixture: a misplaced selector is reported"
run_test test_fixture_fenced_heading_does_not_open_section "Fixture: a fenced heading opens no section"
run_test test_fixture_core_row_missing_fires "Fixture: a missing checklist row is reported"
run_test test_fixture_core_selector_row_missing_fires "Fixture: a missing selector checklist row is reported"
run_test test_fixture_core_pointer_missing_fires "Fixture: a missing § 6 companion pointer is reported"
run_test test_fixture_gap_claimed_pinned_fires "Fixture: an unmarked, negated, or uncited #1296 claim is reported"
run_test test_fixture_chunking_isolates_items "Fixture: nested bullets and whitespace-only lines split chunks"
run_test test_fixture_selector_without_deleted_fires "Fixture: a Selector without the deleted-path rule is reported"
run_test test_fixture_numbered_items_split "Fixture: numbered list items split chunks"
run_test test_fixture_slice_paragraph_gap_fires "Fixture: a slice paragraph citing #1296 is checked"
run_test test_fixture_selector_row_clause_missing_fires "Fixture: a selector row missing a clause is reported"
run_test test_fixture_rust_not_provisional_fires "Fixture: a Rust selector not marked provisional is reported"
run_test test_fixture_reference_unnamed_fires "Fixture: an unnamed reference implementation is reported"

generate_report
