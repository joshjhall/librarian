# shellcheck shell=bash
# C5 refuted-only, C6 duplicate, C7 recursive stop signals — review-convergence tests (issue #1130 split).
#
# Sourced by tests/validate-review-convergence.sh, which defines RC and sources
# tests/lib/review-convergence-sandbox.sh (FIXTURES / finding / val) BEFORE
# this file. This fragment only DEFINES test functions; the entry point
# dispatches them from its explicit ordered run_fragment_test list.

# --- C5: refuted-only -------------------------------------------------------

test_refuted_only_stops() {
    local out
    out="$("$RC" check --issue "$T_ISSUE" --run "$T_RUN" --cycle 2 --max-cycles 5 --result "$FIXTURES/refuted.json" \
        --delta-lines 400 --prev-delta-lines 400 --partial false)"
    assert_equals "stop" "$(val verdict "$out")" "a cycle whose findings all failed verification is converged (#555)"
    assert_equals "C5-refuted-only" "$(val rule "$out")" "the refuted-only rule decides"
    assert_equals "2" "$(val refuted "$out")" "both refuted findings are counted"
}

test_partially_refuted_continues() {
    # C5 is ALL, not ANY. One live finding alongside a refuted one is still
    # material — this is the assertion that keeps C5 from swallowing real defects.
    local out
    out="$("$RC" check --issue "$T_ISSUE" --run "$T_RUN" --cycle 2 --max-cycles 5 --result "$FIXTURES/mixed-refuted.json" \
        --delta-lines 400 --prev-delta-lines 400 --partial false)"
    assert_equals "continue" "$(val verdict "$out")" "one refuted finding among live ones is not convergence"
    assert_equals "C8-novel" "$(val rule "$out")" "novel material outlives the refuted one"
}

# --- C6: duplicate findings -------------------------------------------------

test_all_duplicate_stops() {
    local out
    out="$("$RC" check --issue "$T_ISSUE" --run "$T_RUN" --cycle 2 --max-cycles 5 --result "$FIXTURES/novel.json" \
        --prev-result "$FIXTURES/novel.json" \
        --delta-lines 400 --prev-delta-lines 400 --partial false)"
    assert_equals "stop" "$(val verdict "$out")" "a cycle restating an earlier finding is converged (#533 cycle 5)"
    assert_equals "C6-duplicate" "$(val rule "$out")" "the duplicate rule decides"
    assert_equals "0" "$(val novel "$out")" "nothing novel remains"
}

test_novel_finding_against_prior_continues() {
    # Same shape as the duplicate case but a DIFFERENT fingerprint — the pair
    # proves duplication is matched on the finding, not merely on "a prior result
    # file was supplied".
    local out
    out="$("$RC" check --issue "$T_ISSUE" --run "$T_RUN" --cycle 2 --max-cycles 5 --result "$FIXTURES/second.json" \
        --prev-result "$FIXTURES/novel.json" \
        --delta-lines 400 --prev-delta-lines 400 --partial false)"
    assert_equals "continue" "$(val verdict "$out")" "a finding absent from the prior cycle is novel"
    assert_equals "C8-novel" "$(val rule "$out")" "novel material continues"
    assert_equals "1" "$(val novel "$out")" "the new finding counts as novel"
    assert_equals "0" "$(val duplicate "$out")" "and not as a duplicate"
}

test_partially_duplicate_continues() {
    # C6 is ALL, not ANY — the same discipline C5 and C7 get, and the one this
    # suite originally missed. A cycle that restates one earlier finding AND
    # surfaces a new one is still producing material; stopping there would
    # discard the new defect on the very cycle it appeared.
    local out
    out="$("$RC" check --issue "$T_ISSUE" --run "$T_RUN" --cycle 2 --max-cycles 5 --result "$FIXTURES/mixed-duplicate.json" \
        --prev-result "$FIXTURES/novel.json" \
        --delta-lines 400 --prev-delta-lines 400 --partial false)"
    assert_equals "continue" "$(val verdict "$out")" "one duplicate among novel findings is not convergence"
    assert_equals "C8-novel" "$(val rule "$out")" "novel material outlives the duplicate"
    assert_equals "1" "$(val duplicate "$out")" "the repeat is counted as a duplicate"
    assert_equals "1" "$(val novel "$out")" "and the new finding as novel"
}

test_duplicate_matches_across_all_earlier_cycles() {
    # --prev-result is repeatable: a finding that reappears after skipping a
    # cycle is still a duplicate. Matching only the immediately-preceding cycle
    # would call this novel and loop.
    local out
    out="$("$RC" check --issue "$T_ISSUE" --run "$T_RUN" --cycle 3 --max-cycles 5 --result "$FIXTURES/novel.json" \
        --prev-result "$FIXTURES/novel.json" --prev-result "$FIXTURES/second.json" \
        --delta-lines 400 --prev-delta-lines 400 --partial false)"
    assert_equals "C6-duplicate" "$(val rule "$out")" "a finding from cycle 1 is a duplicate in cycle 3"
}

# --- C6: whole-file findings re-anchored (#1288) ------------------------------
# A whole-file concern ("split this suite") has no true line, so a reviewer
# re-picks the anchor each cycle. #1284 saw `:961` then `:1`; keyed on the line,
# that read as C8-novel twice and ran a clean PR to the cap.

# rc_c6_fixtures — write this area's fixtures (one finding each, named
# <name>.json). Single-area, so it lives here rather than in the shared sandbox.
# Controls: the same two lines under a line-scoped category, a near-miss category
# name, and the same category on a different file. Idempotent; a read-loop
# rather than `set --`, which would clobber the caller's "$@".
rc_c6_fixtures() {
    local name file line cat
    while read -r name file line cat; do
        command printf '{"issue":'"$T_ISSUE"',"run":"'"$T_RUN"'","blocking":[],"deferrable":[%s]}\n' \
            "$(finding "$file" "$line" "$cat" R8-defect-in-new-code)" >"$FIXTURES/$name.json"
    done <<'FIXTURE_ROWS'
decomp-961 tests/x.sh 961 decomposition
decomp-1 tests/x.sh 1 decomposition
decomp-other-file tests/y.sh 1 decomposition
decomp-null tests/x.sh null decomposition
corr-961 tests/x.sh 961 correctness
corr-1 tests/x.sh 1 correctness
near-miss-961 tests/x.sh 961 Decomposition
near-miss-1 tests/x.sh 1 Decomposition
file-length-961 tests/x.sh 961 file-length
file-length-1 tests/x.sh 1 file-length
god-module-961 tests/x.sh 961 god-module
god-module-1 tests/x.sh 1 god-module
FIXTURE_ROWS
    # The re-anchored decomposition finding PLUS a new line-scoped one.
    command printf '{"issue":'"$T_ISSUE"',"run":"'"$T_RUN"'","blocking":[%s],"deferrable":[%s]}\n' \
        "$(finding "src/z.js" 7 correctness R8-defect-in-new-code)" \
        "$(finding "tests/x.sh" 1 decomposition R8-defect-in-new-code)" >"$FIXTURES/mixed-reanchor.json"
}

# rc_c6_pair <result> <prev> — cycle-2 check of <result> against one prior cycle.
rc_c6_pair() {
    rc_c6_fixtures
    "$RC" check --issue "$T_ISSUE" --run "$T_RUN" --cycle 2 --max-cycles 5 --result "$FIXTURES/$1.json" \
        --prev-result "$FIXTURES/$2.json" --delta-lines 400 --prev-delta-lines 400 --partial false
}

test_reanchored_decomposition_finding_is_duplicate() {
    local out
    out="$(rc_c6_pair decomp-1 decomp-961)"
    assert_equals "1" "$(val duplicate "$out")" "a re-anchored decomposition finding is a duplicate (#1288)"
    assert_equals "C6-duplicate" "$(val rule "$out")" "the duplicate rule decides"
    assert_equals "stop" "$(val verdict "$out")" "a clean PR restating one whole-file concern converges"
}

test_every_whole_file_category_dedups_across_anchors() {
    # Table-driven over the rest of WHOLE_FILE_CATEGORIES, so dropping any one
    # entry from the list turns this red. Fixtures are named <category>-<line>.
    local out cat
    for cat in file-length god-module; do
        out="$(rc_c6_pair "$cat-1" "$cat-961")"
        assert_equals "C6-duplicate" "$(val rule "$out")" "$cat is a whole-file category"
    done
}

test_whole_file_finding_with_null_line_is_duplicate() {
    # A null line_start (legitimately omittable) on a whole-file finding is
    # still the same concern as one anchored at a real line.
    local out
    out="$(rc_c6_pair decomp-null decomp-961)"
    assert_equals "1" "$(val duplicate "$out")" "a null-anchored decomposition finding is a duplicate"
    assert_equals "C6-duplicate" "$(val rule "$out")" "and the duplicate rule decides"
}

test_near_miss_category_keeps_its_line() {
    # The list is matched EXACTLY: a near-miss spelling is not whole-file, so it
    # keeps its line and a re-anchor reads as novel. Pins "never a similarity
    # match" against a future case-folding or prefix match.
    local out
    out="$(rc_c6_pair near-miss-1 near-miss-961)"
    assert_equals "0" "$(val duplicate "$out")" "'Decomposition' is not in the exact list"
    assert_equals "C8-novel" "$(val rule "$out")" "a near-miss category stays line-scoped"
}

test_reanchored_duplicate_beside_novel_finding_continues() {
    # C6 stays ALL, not ANY: the re-anchored repeat is counted as a duplicate,
    # but the new line-scoped finding next to it keeps the loop going.
    local out
    out="$(rc_c6_pair mixed-reanchor decomp-961)"
    assert_equals "1" "$(val duplicate "$out")" "the re-anchored repeat is a duplicate"
    assert_equals "1" "$(val novel "$out")" "the new line-scoped finding is novel"
    assert_equals "C8-novel" "$(val rule "$out")" "novel material beside a duplicate continues"
}

test_line_scoped_category_keeps_its_line() {
    # Control (anti-tautology): the SAME file and the SAME two lines, under a
    # line-scoped category, stay distinct — the line is dropped only for
    # whole-file categories, not for every finding.
    local out
    out="$(rc_c6_pair corr-1 corr-961)"
    assert_equals "0" "$(val duplicate "$out")" "a correctness finding at a new line is not a duplicate"
    assert_equals "C8-novel" "$(val rule "$out")" "line-scoped findings at new lines are novel"
}

test_whole_file_finding_on_another_file_is_novel() {
    # The file stays in the key: dropping the line must not collapse every
    # decomposition finding into one.
    local out
    out="$(rc_c6_pair decomp-other-file decomp-1)"
    assert_equals "0" "$(val duplicate "$out")" "a decomposition finding on a different file is novel"
    assert_equals "C8-novel" "$(val rule "$out")" "different whole-file concerns are novel"
}

# --- C7: recursive test machinery ------------------------------------------

test_recursive_test_machinery_stops() {
    local out
    out="$("$RC" check --issue "$T_ISSUE" --run "$T_RUN" --cycle 2 --max-cycles 5 --result "$FIXTURES/recursive.json" \
        --delta-files "$FIXTURES/delta-files.txt" \
        --delta-lines 400 --prev-delta-lines 400 --partial false)"
    assert_equals "stop" "$(val verdict "$out")" "findings about the last fix's own test machinery are converged (#498)"
    assert_equals "C7-recursive" "$(val rule "$out")" "the recursive rule decides"
}

test_test_file_outside_the_fix_delta_is_not_recursive() {
    # The differential for C7: the SAME finding in the SAME test file, but that
    # file is not in the previous fix's delta. It is then ordinary material, not
    # the no-fixed-point class — proving C7 keys off delta membership rather than
    # just a test-looking path.
    local out
    out="$("$RC" check --issue "$T_ISSUE" --run "$T_RUN" --cycle 2 --max-cycles 5 --result "$FIXTURES/recursive.json" \
        --delta-files "$FIXTURES/delta-files-nontest.txt" \
        --delta-lines 400 --prev-delta-lines 400 --partial false)"
    assert_equals "continue" "$(val verdict "$out")" "a test file the last fix did not touch is real material"
    assert_equals "C8-novel" "$(val rule "$out")" "not the recursive rule"
    assert_equals "0" "$(val recursive "$out")" "and not counted as recursive"
}

test_mixed_recursive_continues() {
    # C7 is ALL, not ANY — a source defect alongside the test-machinery finding
    # keeps the loop alive.
    local out
    out="$("$RC" check --issue "$T_ISSUE" --run "$T_RUN" --cycle 2 --max-cycles 5 --result "$FIXTURES/mixed-recursive.json" \
        --delta-files "$FIXTURES/delta-files.txt" \
        --delta-lines 400 --prev-delta-lines 400 --partial false)"
    assert_equals "continue" "$(val verdict "$out")" "a live source defect outlives a recursive test finding"
    assert_equals "C8-novel" "$(val rule "$out")" "novel material decides"
}
