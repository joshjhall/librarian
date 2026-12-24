# shellcheck shell=bash
# Plan-lens sizing scanner: the disposition table: which rows fire, and at what certainty (#1308).
#
# Sourced, not executed: dispatched by tests/validate-plan-lens.sh, which
# sources tests/lib/plan-lens-sandbox.sh (run_plan and friends) first.

# --- AC2: the headroom row, which NEITHER other lens can produce -------------
# THE central plan-lens property. A file UNDER its budget is silent in both the
# audit and review lenses (both return early on the threshold check), so this is
# the one row that justifies a third lens existing at all.
#
# ASSERTED AS A PAIR, deliberately: the SAME fixture with a LARGE estimate must
# emit and with a SMALL estimate must not. A one-sided assertion here would be
# satisfied by a scanner that emits headroom rows unconditionally — which is the
# [[gate-and-evidence-converge-tautology]] shape, where one fixture both arms and
# satisfies the gate. Two estimates over one fixture is what makes the estimate,
# rather than the file, the variable under test.
test_plan_lens_headroom_fires_on_projection() {
    setup_near_budget
    local est="$WORKDIR/est-big.tsv"
    make_estimate "$est" "$NEAR_FILE" 200

    run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "an under-budget file whose projection crosses emits size-headroom"
    assert_contains "$PLAN_OUT" "projecting 660" \
        "the evidence names the PROJECTED total (460 + 200), not just today's size"
    assert_contains "$PLAN_OUT" "MEDIUM" \
        "a projection over the warning threshold is MEDIUM"
}

test_plan_lens_small_estimate_stays_silent() {
    setup_near_budget
    local est="$WORKDIR/est-small.tsv"
    make_estimate "$est" "$NEAR_FILE" 5

    run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "the SAME under-budget file with a small estimate emits nothing (the estimate is the variable)"
}

# A file with AMPLE headroom is silent even when the estimate CLEARS the floor.
#
# WHY THIS IS NOT test_plan_lens_small_estimate_stays_silent. That case uses an
# estimate BELOW the floor, so it exits at the floor check and never reaches the
# projection comparison — the two silences look identical from outside but come
# from different guards. Found by mutation: deleting the bash projection guard
# (`if (projected <= warn) exit 0`) left the whole suite green, because no
# fixture reached it. Unmutated, the mutant claims a 40-LOC file is "over the
# 500 warning budget" while python stays silent — a real gap, not a no-op, so it
# gets a real test rather than a recorded exemption.
test_plan_lens_ample_headroom_stays_silent() {
    local small="$WORKDIR/ample.py" list="$WORKDIR/ample-list.txt"
    make_py_file "$small" 20 # ~40 production LOC
    command printf '%s\n' "$small" >"$list"
    local est="$WORKDIR/est-ample.tsv"
    # 30 clears the default floor of 25, so the ONLY thing keeping this quiet is
    # the projection (40 + 30 = 70) landing far under the 500 warning.
    make_estimate "$est" "$small" 30

    run_plan "$list" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "an estimate above the floor whose projection stays under budget emits nothing"
}

# The floor is a real boundary, not decoration. Mirrors
# test_materiality_floor_is_honored on the review lens: asserted from BOTH sides
# of the same threshold so a scanner ignoring the knob fails one arm.
test_plan_lens_headroom_floor_is_honored() {
    setup_near_budget
    local est="$WORKDIR/est-floor.tsv"
    # 60 LOC of growth crosses the 500 warning from 460 either way, so the ONLY
    # variable is whether the estimate clears the floor.
    make_estimate "$est" "$NEAR_FILE" 60

    PLAN_HEADROOM_MIN_ESTIMATE=50 run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" \
        "an estimate at or above the floor is projected"

    PLAN_HEADROOM_MIN_ESTIMATE=100 run_plan "$PLAN_LIST" "$est"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "the same estimate below a raised floor is silent (PLAN_HEADROOM_MIN_ESTIMATE is consulted)"
}

# --- AC3: an already-over file is raised REGARDLESS of estimate --------------
# The deliberate DIVERGENCE from the review lens, and the reason this cannot be
# a shared disposition. There, a trivial touch to a pre-existing oversized file
# is explicitly not the author's debt (AC4 of #695). Here the planner is about to
# open the file anyway, which is the cheapest moment its split will ever have.
test_plan_lens_already_over_is_raised_regardless() {
    setup_over_threshold
    local est="$WORKDIR/est-tiny.tsv"
    make_estimate "$est" "$OVER_FILE" 1

    run_plan "$LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "file-length" \
        "an already-over file is raised even on a 1-line estimate"
    assert_contains "$PLAN_OUT" "already over" \
        "the evidence distinguishes already-over from a projected crossing"
    assert_not_contains "$PLAN_OUT" "size-headroom" \
        "an already-over file takes its size category, NOT size-headroom"
}

# --- AC4: no estimate sidecar -> informational, and NO headroom rows ---------
# Mirrors the review lens's no-numstat behavior. The two halves are separate
# claims: already-over files must still SPEAK (silence is indistinguishable from
# "not examined"), while headroom must go quiet (there is nothing to project).
test_plan_lens_without_estimates_is_informational() {
    setup_over_threshold
    run_plan "$LIST"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "LOW" \
        "with no sidecar an already-over file is LOW/informational"
    assert_contains "$PLAN_OUT" "no plan estimate supplied" \
        "the evidence says WHY it is informational"

    setup_near_budget
    run_plan "$PLAN_LIST"
    assert_plan_parity
    assert_equals "" "$PLAN_OUT" \
        "with no sidecar there is nothing to project, so no headroom row"
}

# A sidecar that EXISTS but names no growth for this file is a THIRD state, and
# must not borrow the no-sidecar wording — saying "no estimate supplied" there
# would be false and would hide that the planner did size the file.
test_plan_lens_distinguishes_zero_from_absent() {
    setup_over_threshold
    local other="$WORKDIR/other.py" est="$WORKDIR/est-other.tsv"
    make_py_file "$other" 5
    make_estimate "$est" "$other" 200

    run_plan "$LIST" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "does not add to it" \
        "a sidecar naming no growth for this file reads differently from no sidecar"
    assert_not_contains "$PLAN_OUT" "no plan estimate supplied" \
        "the no-sidecar wording is NOT reused when a sidecar exists"
}

# --- prose classification reaches the plan lens ------------------------------
# The plan lens must size an agent definition by its OWN 250/400 budget, not the
# generic md pair — the #724 defect, which would otherwise recur here because
# this is a new consumer of the same classification.
test_plan_lens_classifies_prose_by_type() {
    local agents="$WORKDIR/agents" list="$WORKDIR/prose-list.txt"
    command mkdir -p "$agents"
    make_md_file "$agents/rev.md" 450
    command printf '%s\n' "$agents/rev.md" >"$list"
    local est="$WORKDIR/est-prose.tsv"
    make_estimate "$est" "$agents/rev.md" 30

    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "ai-file-bloat" \
        "an agent definition is classified, not sized as a generic doc"
    assert_contains "$PLAN_OUT" "agent definition" \
        "the evidence names the file TYPE from the shared bloat spec"
}

# --- the HIGH band, in BOTH arms -------------------------------------------
# Every other fixture in this suite lands in the WARNING band (setup_near_budget
# projects to at most 660, setup_over_threshold sits at ~640 — both under the
# 800 default high for .py). So the `current > high` / `projected > high`
# comparison that chooses HIGH-vs-MEDIUM was never exercised: a mutation pinning
# certainty to MEDIUM, or flipping that `>` to `<`, passed the whole suite in
# both runtimes.
#
# Asserted on the CERTAINTY and the band WORDING together, because they are
# computed from the same comparison and a test reading only one would miss a
# half-applied change.
test_plan_lens_high_band_on_projection() {
    local big="$WORKDIR/high-proj.py" list="$WORKDIR/high-list.txt" est="$WORKDIR/high-est.tsv"
    make_py_file "$big" 240 # ~480 production LOC, under the 500 warning
    command printf '%s\n' "$big" >"$list"
    # 480 + 400 = 880, over the 800 high — not merely over the warning.
    make_estimate "$est" "$big" 400

    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "size-headroom" "the headroom row is emitted"
    assert_contains "$PLAN_OUT" "HIGH" \
        "a projection over the HIGH threshold is HIGH, not MEDIUM"
    assert_contains "$PLAN_OUT" "high budget" \
        "the evidence names the high band (certainty and wording agree)"
}

test_plan_lens_high_band_on_already_over() {
    local big="$WORKDIR/high-over.py" list="$WORKDIR/high-over-list.txt" est="$WORKDIR/high-over-est.tsv"
    make_py_file "$big" 420 # ~840 production LOC, already past the 800 high
    command printf '%s\n' "$big" >"$list"
    make_estimate "$est" "$big" 30

    run_plan "$list" "$est"
    assert_plan_parity
    assert_contains "$PLAN_OUT" "HIGH" \
        "an already-over file past the HIGH threshold is HIGH, not MEDIUM"
    assert_contains "$PLAN_OUT" "already over its high budget" \
        "the already-over arm names the high band too"
}
