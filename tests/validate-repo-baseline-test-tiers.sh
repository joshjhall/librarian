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
#   - librarian's own deleted-path fallback is reported as an OPEN gap citing
#     #1296 in every list item that cites it — never as pinned; the standard
#     must not overstate its reference.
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
    local file="$1" body
    body="$(section_body "$file" "Test framework & runner")"
    has_line_prefix "$body" "**Selector.**" ||
        command printf '%s: no **Selector.** paragraph in Test framework & runner\n' \
            "$(command basename "$file")"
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
# starts at a `- ` line or after a blank line; every other non-blank line is a
# continuation, joined with its indent stripped so a wrapped phrase ("open" /
# "gap") rejoins with a single space.
_text_chunks_raw() {
    local line chunk="" on=0
    while IFS= read -r line; do
        case "$line" in
            '')
                [ "$on" -eq 1 ] && command printf '%s\n' "$chunk"
                chunk=""
                on=0
                ;;
            '- '*)
                [ "$on" -eq 1 ] && command printf '%s\n' "$chunk"
                chunk="$line"
                on=1
                ;;
            *)
                if [ "$on" -eq 1 ]; then
                    chunk="$chunk ${line#"${line%%[! ]*}"}"
                else
                    chunk="$line"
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

text_chunks() {
    _text_chunks_raw "$1" | command tr '[:upper:]' '[:lower:]'
}

# gap_problems <label> <text> [require-cite] — the deleted-path fallback is an
# open gap citing #1296, never described as pinned. Keyed on a POSITIVE marker
# rather than a list of forbidden phrasings: every list item or paragraph that
# cites #1296 must call it an "open gap", and a NEGATED marker ("not an open
# gap", "no longer an open gap") is rejected — a substring match alone would
# accept wording that says the opposite. With require-cite=1 (the default) the
# text must cite #1296 at all; a slice passes 0, since it need not cite it.
gap_problems() {
    local label="$1" text="$2" require="${3:-1}" chunk cited=0
    while IFS= read -r chunk; do
        case "$chunk" in *"#1296"*) ;; *) continue ;; esac
        cited=1
        case "$chunk" in
            *"not an open gap"* | *"no longer an open gap"* | *"isn't an open gap"*)
                command printf '%s: an item cites #1296 with a negated open-gap marker\n' "$label"
                ;;
            *"open gap"*) ;;
            *) command printf '%s: an item cites #1296 without calling it an open gap\n' "$label" ;;
        esac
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
    assert_equals "" "$(gap_problems test-tiers.md "$(section_body "$TIERS" "Reference implementation")")" \
        "test-tiers.md reports the deleted-path fallback as an open gap"
    assert_equals "" "$(gap_problems core.md "$(section_body "$CORE" "9. Status in librarian (as of this spec)")")" \
        "core.md § 9 reports the deleted-path fallback as an open gap"
    # A slice need not cite #1296, but any slice that does is held to the same
    # marker — otherwise it is an unchecked third place to make the claim.
    local f problems=""
    for f in "$SLICES_DIR"/*.md; do
        [ -f "$f" ] || continue
        problems="$problems$(gap_problems "$(command basename "$f")" \
            "$(section_body "$f" "Test framework & runner")" 0)"
    done
    assert_equals "" "$problems" "Every slice that cites #1296 calls it an open gap"
    assert_contains "$(section_body "$SLICES_DIR/shell.md" "Test framework & runner")" "#1296" \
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
    for p in "- deleted-path fallback pinned in #1296" \
        "- deleted paths fall back to full; see #1296 which pins it" \
        "- the fallback is covered by tests
  (#1296)."; do
        assert_contains "$(gap_problems x "$p")" "without calling it an open gap" \
            "A #1296 citation not marked as an open gap is reported: $p"
    done
    assert_contains "$(gap_problems x "- deleted paths fall back")" "does not cite #1296" \
        "An uncited deleted-path claim is reported"
    assert_equals "" "$(gap_problems x "- the fallback is an open
  gap, not pinned (#1296).")" \
        "A wrapped open-gap item is accepted (joined across lines)"
    for p in "- the fallback is not an open gap (#1296)" \
        "- it is no longer an open gap; now pinned (#1296)"; do
        assert_contains "$(gap_problems x "$p")" "negated open-gap marker" \
            "A negated open-gap marker is reported: $p"
    done
}

test_fixture_slice_paragraph_gap_fires() {
    local para="**Selector.** The reference is narrow.sh,
which covers deletions (#1296)."
    assert_contains "$(gap_problems shell.md "$para" 0)" "without calling it an open gap" \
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
run_test test_fixture_contract_without_1277_fires "Fixture: a missing #1277 cross-reference is reported"
run_test test_fixture_slice_without_selector_fires "Fixture: a misplaced selector is reported"
run_test test_fixture_fenced_heading_does_not_open_section "Fixture: a fenced heading opens no section"
run_test test_fixture_core_row_missing_fires "Fixture: a missing checklist row is reported"
run_test test_fixture_core_selector_row_missing_fires "Fixture: a missing selector checklist row is reported"
run_test test_fixture_core_pointer_missing_fires "Fixture: a missing § 6 companion pointer is reported"
run_test test_fixture_gap_claimed_pinned_fires "Fixture: an unmarked, negated, or uncited #1296 claim is reported"
run_test test_fixture_slice_paragraph_gap_fires "Fixture: a slice paragraph citing #1296 is checked"
run_test test_fixture_selector_row_clause_missing_fires "Fixture: a selector row missing a clause is reported"
run_test test_fixture_rust_not_provisional_fires "Fixture: a Rust selector not marked provisional is reported"
run_test test_fixture_reference_unnamed_fires "Fixture: an unnamed reference implementation is reported"

generate_report
