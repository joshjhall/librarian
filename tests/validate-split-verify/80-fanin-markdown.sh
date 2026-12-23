# shellcheck shell=bash
# Checks 3 and 4: fan-in resolution and markdown heading reachability.
#
# Split-verify suite fragment (#1499), sourced by tests/validate-split-verify.sh.

setup_md_fixtures() {
    MD_ORIG="$WORKDIR/doc.md"
    {
        command printf '# Guide\n\nIntro text.\n\n'
        command printf '## Installation\n\nInstall steps here.\n\n'
        command printf '## Configuration\n\nConfig details here.\n\n'
        command printf '## Troubleshooting\n\nTrouble details here.\n'
    } >"$MD_ORIG"

    # The destination both markdown cases move content INTO — identical in both,
    # so the only variable is the pointer left behind.
    MD_DETAIL="$WORKDIR/doc-detail.md"
    {
        command printf '# Details\n\n'
        command printf '## Configuration\n\nConfig details here.\n\n'
        command printf '## Troubleshooting\n\nTrouble details here.\n'
    } >"$MD_DETAIL"

    # BAD: content moved out, no link left behind — the content is lost, not
    # decomposed.
    MD_BAD="$WORKDIR/doc-bad.md"
    {
        command printf '# Guide\n\nIntro text.\n\n'
        command printf '## Installation\n\nInstall steps here.\n'
    } >"$MD_BAD"

    # GOOD: same move, plus the one-line pointer that makes it progressive
    # disclosure rather than deletion.
    MD_GOOD="$WORKDIR/doc-good.md"
    {
        command printf '# Guide\n\nIntro text.\n\n'
        command printf '## Installation\n\nInstall steps here.\n\n'
        command printf 'See [Details](doc-detail.md) for configuration and troubleshooting.\n'
    } >"$MD_GOOD"
}

# --- check 3: fan-in resolution ----------------------------------------------
# The positive fixture for the one check that would otherwise appear ONLY as a
# negative assertion inside the sound-split case. Per this suite's own rule,
# a check asserted only silent is indistinguishable from a check that never
# fires — so this engineers a genuinely dangling call site.
#
# The shape matters: `helper` must be DROPPED from the result set while a
# SURVIVING unit still calls it by name. A fixture that merely deleted an
# unreferenced unit would trip check 2 (unit preservation) instead and prove
# nothing about fan-in.
test_dangling_reference_is_detected() {
    local orig="$WORKDIR/fanin-orig.py" kept="$WORKDIR/fanin-kept.py" moved="$WORKDIR/fanin-moved.py"
    {
        command printf 'def helper(x):\n    return x * 2\n\n'
        command printf 'def compute(x):\n    return helper(x) + 1\n\n'
        command printf 'def report(x):\n    return compute(x)\n'
    } >"$orig"
    # The post-split original keeps report + compute — and compute STILL calls
    # helper by name...
    {
        command printf 'def compute(x):\n    return helper(x) + 1\n\n'
        command printf 'def report(x):\n    return compute(x)\n'
    } >"$kept"
    # ...but the destination file never received helper. The call now dangles.
    command printf 'def unrelated(x):\n    return x\n' >"$moved"

    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-fanin-dangling" "a dangling call site is reported"
    assert_contains "$VERIFY_OUT" "helper" "the report NAMES the unit whose callers dangle"
    assert_not_contains "$VERIFY_OUT" "split-verified" "a split with a dangling reference is not verified"
}

# --- check 4: markdown reachability ------------------------------------------
# THE pair the issue calls out. Same content moved in both; only the pointer
# differs. A check that merely noticed "content moved" would pass both.
test_unreachable_moved_heading_is_detected() {
    setup_md_fixtures
    run_verify "$MD_ORIG" "$MD_BAD" "$MD_DETAIL"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-heading-unreachable" \
        "prose moved out with no link left behind is reported"
    assert_contains "$VERIFY_OUT" "Configuration" "the report NAMES an unreachable heading"
    assert_not_contains "$VERIFY_OUT" "split-verified" "a lossy prose split is not verified"
}

# A heading dropped from EVERY result file is unreachable no matter how many
# links the original carries. This is the bash/python divergence cycle 2 caught:
# the bash port checked only "does the original link to a moved-into file?" and
# never "did the heading survive anywhere?", so a genuinely LOST section passed
# as `split-verified` while python flagged it.
#
# The fixture is shaped to make link-presence and heading-survival DISAGREE — the
# original links to detail.md (real, and it did receive Configuration) while
# Troubleshooting exists nowhere. The MD_BAD/MD_GOOD pair above cannot catch this:
# both put every moved heading in MD_DETAIL, so survival is always true there and
# the two conditions never separate. That is precisely why this fixture is its own
# case rather than an assertion bolted onto an existing one.
test_dropped_heading_is_unreachable_despite_a_link() {
    local orig="$WORKDIR/drop-orig.md" post="$WORKDIR/drop-post.md" detail="$WORKDIR/drop-detail.md"
    {
        command printf '# Guide\n\nIntro text.\n\n'
        command printf '## Installation\n\nInstall steps here.\n\n'
        command printf '## Configuration\n\nConfig details here.\n\n'
        command printf '## Troubleshooting\n\nTrouble details here.\n'
    } >"$orig"
    # A real, resolvable link to the moved-into file...
    {
        command printf '# Guide\n\nIntro text.\n\n'
        command printf '## Installation\n\nInstall steps here.\n\n'
        command printf 'See [Details](drop-detail.md) for configuration.\n'
    } >"$post"
    # ...which received Configuration but NOT Troubleshooting.
    {
        command printf '# Details\n\n'
        command printf '## Configuration\n\nConfig details here.\n'
    } >"$detail"

    run_verify "$orig" "$post" "$detail"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-heading-unreachable" \
        "a heading present in NO result file is unreachable even when the original links elsewhere"
    assert_contains "$VERIFY_OUT" "Troubleshooting" "the report names the genuinely lost heading"
    assert_not_contains "$VERIFY_OUT" "Configuration" \
        "the heading that DID survive and is linked is not falsely reported"
    assert_not_contains "$VERIFY_OUT" "split-verified" "a split that lost a section is not verified"
}

# MULTI-DESTINATION reachability, the gap that let a shared defect ship.
#
# Every markdown fixture above passes exactly ONE moved-into file, so "is this
# heading's own destination linked?" and "is any destination linked?" are the
# same question and no fixture could tell them apart. With TWO destinations they
# diverge: a link to A wrongly vouched for content in B, and the tool reported
# `split-verified` while B was unreachable. BOTH impls had it, so the parity
# assertion was green throughout — the parity-gate-hides-a-shared-defect class,
# which only a fixture asserting the INTENDED behavior can catch.
#
# The pair differs solely in whether the second destination is linked.
setup_multi_dest_fixtures() {
    MULTI_ORIG="$WORKDIR/multi.md"
    {
        command printf '# Guide\n\nIntro.\n\n'
        command printf '## Alpha\n\nAlpha body.\n\n'
        command printf '## Beta\n\nBeta body.\n'
    } >"$MULTI_ORIG"
    MULTI_A="$WORKDIR/multi-a.md"
    command printf '# A\n\n## Alpha\n\nAlpha body.\n' >"$MULTI_A"
    MULTI_B="$WORKDIR/multi-b.md"
    command printf '# B\n\n## Beta\n\nBeta body.\n' >"$MULTI_B"
}

test_second_destination_needs_its_own_link() {
    setup_multi_dest_fixtures
    local post="$WORKDIR/multi-post-bad.md"
    # Links ONLY to multi-a.md; nothing points at multi-b.md.
    {
        command printf '# Guide\n\nIntro.\n\n'
        command printf 'See [Alpha](multi-a.md) for details.\n'
    } >"$post"

    run_verify "$MULTI_ORIG" "$post" "$MULTI_A" "$MULTI_B"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-heading-unreachable" \
        "a link to one destination does not vouch for a heading in another"
    assert_contains "$VERIFY_OUT" "Beta" "the report names the heading whose destination is unlinked"
    assert_not_contains "$VERIFY_OUT" "Alpha" "the properly-linked heading is not falsely reported"
    assert_not_contains "$VERIFY_OUT" "split-verified" "a partially-linked split is not verified"
}

test_all_destinations_linked_verifies() {
    setup_multi_dest_fixtures
    local post="$WORKDIR/multi-post-good.md"
    {
        command printf '# Guide\n\nIntro.\n\n'
        command printf 'See [Alpha](multi-a.md) and [Beta](multi-b.md) for details.\n'
    } >"$post"

    run_verify "$MULTI_ORIG" "$post" "$MULTI_A" "$MULTI_B"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "linking every destination makes a multi-file split sound"
    assert_not_contains "$VERIFY_OUT" "split-heading-unreachable" \
        "no heading is reported unreachable when each destination is linked"
}

test_linked_moved_heading_passes() {
    setup_md_fixtures
    run_verify "$MD_ORIG" "$MD_GOOD" "$MD_DETAIL"
    assert_parity
    assert_not_contains "$VERIFY_OUT" "split-heading-unreachable" \
        "a one-line pointer makes the moved content reachable (progressive disclosure)"
    assert_contains "$VERIFY_OUT" "split-verified" "a sound prose split is reported as non-lossy"
}
