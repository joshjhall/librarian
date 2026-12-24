# shellcheck shell=bash
# Review-lens sizing scanner: classified prose is sized by file type (#724).
#
# Sourced, not executed: dispatched by tests/validate-sizing-scanner.sh, which
# sources tests/lib/sizing-scanner-sandbox.sh (run_scan and friends) first.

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
    assert_not_contains "$out" "file-length" \
        "a classified prose file gets its bloat row INSTEAD of file-length, never both (#701)"

    # The control: the SAME bytes at an unclassified path do get a file-length
    # row, so the generic path competes at this size (#1733).
    local plain_md="$WORKDIR/one-verdict/huge-notes.md"
    command cp "$agent_md" "$plain_md"
    command printf '%s\n' "$plain_md" >"$list"
    run_scan "$list"
    assert_parity
    assert_contains "$SCAN_OUT" "file-length" \
        "the same content also exceeds the generic md warning (both paths compete)"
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

# --- #1724: a top-level relative path is classified like a nested one ---------
# This lens is handed `git diff` paths, so `docs/a.md` is the ordinary spelling
# here. The fixtures above are absolute and never reach it.
test_top_level_paths_are_classified() {
    local root="$WORKDIR/top-level" list="$WORKDIR/top-level.txt" prev="$PWD"
    local needle
    command mkdir -p "$root/docs" "$root/agents" "$root/skills/s" "$root/mydocs"
    make_md_file "$root/CLAUDE.md" 700
    make_md_file "$root/docs/a.md" 900
    make_md_file "$root/agents/b.md" 500
    make_md_file "$root/skills/s/SKILL.md" 520
    make_md_file "$root/mydocs/a.md" 900
    command printf '%s\n' CLAUDE.md docs/a.md agents/b.md skills/s/SKILL.md \
        mydocs/a.md >"$list"

    cd "$root" || return 1
    run_scan "$list"
    cd "$prev" || return 1
    assert_parity

    for needle in "CLAUDE.md	1	ai-file-bloat	CLAUDE.md exceeds" \
        "docs/a.md	1	doc-file-bloat	documentation exceeds" \
        "agents/b.md	1	ai-file-bloat	agent definition exceeds" \
        "skills/s/SKILL.md	1	ai-file-bloat	skill definition exceeds" \
        "mydocs/a.md	1	file-length	"; do
        assert_contains "$SCAN_OUT" "$needle" "top-level ${needle%%	*} is sized by its own type"
    done
}

# --- #724: the `material` disposition on CLASSIFIED prose --------------------
# test_material_growth_is_actionable (entry point) covers this branch on the production-LOC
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
