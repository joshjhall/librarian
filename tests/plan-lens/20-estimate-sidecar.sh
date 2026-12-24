# shellcheck shell=bash
# Plan-lens sizing scanner: reading the estimate sidecar: numstat, rename and malformed rows (#1308).
#
# Sourced, not executed: dispatched by tests/validate-plan-lens.sh, which
# sources tests/lib/plan-lens-sandbox.sh (run_plan and friends) first.

# The sidecar accepts a real `git diff --numstat` file unchanged (3 columns) and
# is rename-aware. Without the rename handling a renamed file's estimate silently
# reads 0 and it can never be raised — the case the lens most wants to see.
test_plan_lens_accepts_numstat_shape() {
    setup_near_budget
    local est="$WORKDIR/est-numstat.tsv"
    command printf '200\t7\told.py => %s\n' "$NEAR_FILE" >"$est"

    run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "a 3-column numstat row with a rename still resolves to its post-rename path"
}

# A hand-written sidecar WILL eventually carry a malformed row — the planner
# writes it, not git. The contract is that a bad row is SKIPPED, not fatal and
# not silently treated as growth: an unparseable count must leave the file with
# no estimate rather than crash the scan or invent a number. Pinned in both
# impls because they parse independently (python int()/ValueError, awk's
# /^[0-9]+$/ guard) and could disagree about what "malformed" means.
test_plan_lens_tolerates_malformed_estimate_rows() {
    setup_over_threshold
    local est="$WORKDIR/est-bad.tsv"
    {
        command printf 'notanumber\t%s\n' "$OVER_FILE"
        command printf '\n'
        command printf 'onlyonefield\n'
    } >"$est"

    run_plan "$LIST" "$est"
    assert_plan_parity
    # The file is over budget, so it must still be REPORTED — a malformed
    # sidecar must not silence the scan (that would be the fail-loud inversion).
    assert_contains "$PLAN_OUT" "file-length" \
        "a malformed sidecar does not silence an already-over file"
    assert_contains "$PLAN_OUT" "no plan estimate supplied" \
        "an unparseable count reads as NO estimate, never as growth"
    assert_not_contains "$PLAN_OUT" "size-headroom" \
        "a malformed row cannot manufacture a projection"
}

# The sidecar's SECOND rename shape. git prints a rename either as
# `old.py => new.py` (whole path) or `a/{x => y}/f.py` (one segment), and the
# brace branch is a separate code path in both impls — python slices around
# the brace pair, awk does the same by hand. Only the whole-path form was
# fixtured, so a broken brace branch silently read the estimate as 0 and the file
# could never be raised, which is the case the lens most wants to see.
# validate-sizing-scanner.sh fixtures this shape for the review lens; the plan
# lens needs its own.
test_plan_lens_brace_rename_shape() {
    setup_near_budget
    local est="$WORKDIR/est-brace.tsv" dir base
    dir="$(command dirname "$NEAR_FILE")"
    base="$(command basename "$NEAR_FILE")"
    # `a/{oldsub => }/f.py` — the dropped-segment spelling, which also exercises
    # the `//` collapse both impls perform after splicing.
    command printf '200\t0\t%s/{oldsub => }/%s\n' "$dir" "$base" >"$est"

    run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "a {old => new} segment rename resolves to its post-rename path and keeps its estimate"

    # Braces that belong to a filename are not the rename form.
    command printf '200\t0\told{x}.py => %s\n' "$NEAR_FILE" >"$est"
    run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "a rename from a name holding braces resolves to its post-rename path"

    # Both at once: braces in a parent directory and on each side of the segment.
    command mkdir -p "$WORKDIR/b{c}"
    command cp "$NEAR_FILE" "$WORKDIR/b{c}/w{2}.py"
    command printf '%s\n' "$WORKDIR/b{c}/w{2}.py" >"$WORKDIR/brace-list.txt"
    command printf '200\t0\t%s/b{c}/{v{1}.py => w{2}.py}\n' "$WORKDIR" >"$est"
    run_plan "$WORKDIR/brace-list.txt" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "a segment rename between names holding braces resolves to its post-rename path"

    # Whole-path renames whose braces must not be spliced: a pair in both names,
    # then a lone brace that only the old name holds.
    local old
    for old in '{e}.py' 'lone{.py'; do
        command printf '200\t0\t%s => %s\n' "$old" "$WORKDIR/b{c}/w{2}.py" >"$est"
        run_plan "$WORKDIR/brace-list.txt" "$est"
        assert_plan_parity
        assert_contains "$PLAN_OUT" "size-headroom" \
            "a whole-path rename from $old to a name holding braces resolves"
    done

    # A parent directory whose own name holds an arrow, bare or spaced as git
    # spaces the rename: the arrow that counts is the one inside the braces.
    local parent
    for parent in 'p=>q' 'p => q'; do
        command mkdir -p "$WORKDIR/$parent"
        command cp "$NEAR_FILE" "$WORKDIR/$parent/new.py"
        command printf '%s\n' "$WORKDIR/$parent/new.py" >"$WORKDIR/arrow-list.txt"
        command printf '200\t0\t%s/{old.py => new.py}\n' "$WORKDIR/$parent" >"$est"
        run_plan "$WORKDIR/arrow-list.txt" "$est"
        assert_plan_parity
        assert_contains "$PLAN_OUT" "size-headroom" \
            "a rename under the directory $parent resolves to its post-rename path"
    done

    # A bare arrow in a name that was not renamed is not a rename.
    command cp "$NEAR_FILE" "$WORKDIR/x=>y.py"
    command printf '%s\n' "$WORKDIR/x=>y.py" >"$WORKDIR/arrow-list.txt"
    command printf '200\t0\t%s\n' "$WORKDIR/x=>y.py" >"$est"
    run_plan "$WORKDIR/arrow-list.txt" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "a plain path holding a bare arrow is matched whole"
}

# A sidecar of ONLY negative counts. Found by review cycle 3 as genuine
# cross-runtime DRIFT, not a hypothetical: python's int() parses "-5" so
# have_estimate went TRUE, while awk's /^[0-9]+$/ rejected the minus sign so it
# went FALSE — the same input produced two different evidence strings ("this
# plan does not add to it" vs "no plan estimate supplied"). A port may differ in
# speed, never in output; that is the TSV contract.
#
# BASH was right and python was the outlier: sizing.sh's added_for() uses the
# same non-negative guard, numstat never emits a negative, and an estimate is a
# count of lines a plan will ADD — a negative is malformed input, not a shrink.
test_plan_lens_negative_estimates_are_malformed() {
    setup_over_threshold
    local est="$WORKDIR/est-neg.tsv"
    command printf -- '-5\t%s\n' "$OVER_FILE" >"$est"

    run_plan "$LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "no plan estimate supplied" \
        "a sidecar of only negative counts reads as NO estimate, in both runtimes"
    assert_not_contains "$PLAN_OUT" "does not add to it" \
        "a negative row must not register as a present-but-zero estimate"
}
