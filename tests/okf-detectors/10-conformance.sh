# shellcheck shell=bash
# check-okf-conformance — the per-file schema rules (#668).
#
# Fragment of tests/validate-okf-detectors.sh. Sourced, not executed.
#
# Each rule fires on its own fixture, and the healthy and permissive bundles stay
# silent.

# ============================================================================
# HEALTHY BUNDLE — zero findings.
#
# The guard against a detector that fires on everything: a validator whose rules
# are all slightly too eager still passes every positive fixture below, and only
# this case catches it. Deliberately exercises EVERY file kind the scanner routes
# — root index.md with a matching okf_version, root log.md, a bundle-root
# concept, a NESTED concept, and a nested index.md with no frontmatter — so a
# rule that over-fires on any one of them shows up here.
# ============================================================================
test_healthy_bundle_is_silent() {
    local b list
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"

    # Root index.md: frontmatter permitted, carrying ONLY okf_version (§8/§12),
    # and matching the pin so there is no drift.
    #
    # The index NAMES THE REAL ROOT CONCEPTS (#669). It used to point at a lone
    # `a.md` that the fixture never created — invisible while the scanner was
    # per-file, but a genuine `memory-dangling-index` once slice B reads the
    # bundle as a graph, and it left both root concepts orphaned besides. A
    # bundle this fixture calls "fully conformant" must now also be structurally
    # healthy, or it cannot serve as the zero-rows baseline for either pass.
    command printf -- '---\nokf_version: "0.2"\n---\n\n# Index\n\n* [Minimal](minimal.md) - a thing\n* [Rich](rich.md) - another thing\n' >"$b/index.md"
    # Root log.md with a conformant ISO date heading (§9).
    command printf -- '# Log\n\n## 2026-08-19\n* **Update**: a thing\n' >"$b/log.md"
    # A minimal concept: `type` alone is FULLY conformant (§4.1) — the floor and
    # nothing more.
    command printf -- '---\ntype: user\n---\n\nBody.\n' >"$b/minimal.md"
    # A rich concept: recommended keys, a nested mapping, and a list value.
    command printf -- '---\ntype: Reference\ntitle: A thing\ndescription: one line\ntags: [a, b]\nmetadata:\n  status: stable\n---\n\nBody.\n' >"$b/rich.md"
    # A NESTED concept, and a nested index.md with NO frontmatter (the normal
    # conformant shape for a non-root index).
    #
    # IT CARRIES THE SECTIONS ITS TYPE REQUIRES. `project` is one of the two
    # types with a `body_requirements` entry (**Why:** | **How to apply:**), so
    # a bare "Nested body." is NOT conformant — this fixture asserted zero rows
    # only because the health pass walked the root and never descended. Once it
    # does, the row it emits here is a TRUE positive, and the fixture was the
    # thing that was wrong: a bundle this case calls "fully conformant" has to
    # actually be conformant, or it cannot serve as the zero-rows baseline.
    command printf -- '---\ntype: project\n---\n\n**Why:** nested concepts are health-checked too.\n\n**How to apply:** give a required section to every type that declares one.\n' >"$b/sub/nested.md"
    command printf -- '# Sub index\n\n* [Nested](nested.md) - a nested thing\n' >"$b/sub/index.md"

    list="$(list_bundle "$b")"
    assert_no_rows "$list" "okf: a fully conformant bundle produces ZERO findings"
}

# ============================================================================
# okf-missing-type — `type` is the sole always-required key (§4.1)
# ============================================================================
test_missing_type() {
    local b list

    # No `type` key at all, despite other keys being present.
    b="$(fresh_bundle)"
    command printf -- '---\ndescription: has everything but type\ntitle: A\n---\n\nBody.\n' >"$b/no-type.md"
    list="$(make_list "$b/../../../l" "$b/no-type.md")"
    assert_fires "$list" okf-missing-type "Concept frontmatter has no type key" \
        "okf: a concept with no type key fires"

    # Present but EMPTY — asserted separately from absent, because they are
    # different branches with different evidence labels and a regression can
    # break one while the other still fires.
    b="$(fresh_bundle)"
    command printf -- '---\ntype:\n---\n\nBody.\n' >"$b/empty-type.md"
    list="$(make_list "$b/../../../l" "$b/empty-type.md")"
    assert_fires "$list" okf-missing-type "Concept type is present but empty" \
        "okf: a concept with an empty type fires"

    # Whitespace-only is also empty.
    b="$(fresh_bundle)"
    command printf -- '---\ntype:   \n---\n\nBody.\n' >"$b/ws-type.md"
    list="$(make_list "$b/../../../l" "$b/ws-type.md")"
    assert_fires "$list" okf-missing-type "Concept type is present but empty" \
        "okf: a whitespace-only type fires"
}

# ============================================================================
# okf-unparseable-frontmatter — §11 item 1
# ============================================================================
test_unparseable_frontmatter() {
    local b list

    # No frontmatter block at all.
    b="$(fresh_bundle)"
    command printf -- 'Just a body, no frontmatter.\n' >"$b/bare.md"
    list="$(make_list "$b/../../../l" "$b/bare.md")"
    assert_fires "$list" okf-unparseable-frontmatter "Concept has no frontmatter block" \
        "okf: a concept with no frontmatter block fires"

    # An opening delimiter that is never closed.
    b="$(fresh_bundle)"
    command printf -- '---\ntype: user\n' >"$b/unterminated.md"
    list="$(make_list "$b/../../../l" "$b/unterminated.md")"
    assert_fires "$list" okf-unparseable-frontmatter "Frontmatter block is not terminated" \
        "okf: an unterminated frontmatter block fires"

    # A line inside the block that is neither a key, a list item, a comment, nor
    # indented continuation.
    b="$(fresh_bundle)"
    command printf -- '---\ntype: user\nTHIS LINE HAS NO COLON\n---\n\nBody.\n' >"$b/badline.md"
    list="$(make_list "$b/../../../l" "$b/badline.md")"
    assert_fires "$list" okf-unparseable-frontmatter "Frontmatter line is not parseable" \
        "okf: an unparseable frontmatter line fires"

    # An empty file has no block either.
    b="$(fresh_bundle)"
    : >"$b/empty.md"
    list="$(make_list "$b/../../../l" "$b/empty.md")"
    assert_fires "$list" okf-unparseable-frontmatter "Concept has no frontmatter block" \
        "okf: an empty concept file fires"

    # scan_index has its OWN parse_frontmatter call and its OWN unparseable
    # emit, reached only when an index.md OPENS a block (first line `---`) that
    # then fails to parse. Every fixture above routes through scan_concept, so
    # without these two the index-side error path is unexecuted in both impls —
    # including whether the bad-line LINE NUMBER is reported correctly there.
    b="$(fresh_bundle)"
    command printf -- '---\nokf_version: "0.2"\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_fires "$list" okf-unparseable-frontmatter "Frontmatter block is not terminated" \
        "okf: an index.md with an unterminated block fires via scan_index"

    b="$(fresh_bundle)"
    command printf -- '---\nokf_version: "0.2"\nTHIS LINE HAS NO COLON\n---\n\n# Index\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_fires "$list" okf-unparseable-frontmatter "Frontmatter line is not parseable" \
        "okf: an index.md with a bad interior line fires via scan_index"
    # ...at the offending line (3), not at line 1 — the index path passes
    # FM_ERR_LINE through just as the concept path does.
    assert_contains "$(emit_rows sh "$list" okf-unparseable-frontmatter)" "	3	" \
        "okf: the index.md bad-line finding points at the offending line (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_contains "$(emit_rows py "$list" okf-unparseable-frontmatter)" "	3	" \
            "okf: the index.md bad-line finding points at the offending line (python)"
    fi

    # An unparseable index.md reports ONLY the parse error — the structure and
    # drift rules downstream of the parse must not also fire on a block that
    # could not be read.
    assert_silent "$list" okf-reserved-file-structure \
        "okf: an unparseable index.md does not also emit a structure finding"
    assert_silent "$list" okf-version-drift \
        "okf: an unparseable index.md does not also emit a drift finding"

    # NEGATIVE: comments, list items, and nested mappings inside the block are
    # all parseable and must NOT fire. Without this, tightening the grammar to
    # "keys only" would pass every positive case above.
    b="$(fresh_bundle)"
    command printf -- '---\n# a comment\ntype: user\ntags:\n  - one\n  - two\nnested:\n  key: value\n---\n\nBody.\n' >"$b/rich.md"
    list="$(make_list "$b/../../../l" "$b/rich.md")"
    assert_silent "$list" okf-unparseable-frontmatter \
        "okf: comments, list items and nested mappings are parseable (silent)"
}

# ============================================================================
# okf-reserved-file-structure — §8 (index.md) and §9 (log.md)
# ============================================================================
test_reserved_file_structure() {
    local b list

    # §8: a NON-ROOT index.md may carry no frontmatter at all.
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '---\ntitle: Not allowed here\n---\n\n# Sub index\n' >"$b/sub/index.md"
    list="$(make_list "$b/../../../l" "$b/sub/index.md")"
    assert_fires "$list" okf-reserved-file-structure "index.md carries frontmatter" \
        "okf: a nested index.md with frontmatter fires"

    # §8: a ROOT index.md may carry okf_version — but NOTHING ELSE.
    b="$(fresh_bundle)"
    command printf -- '---\nokf_version: "0.2"\ntitle: Also not allowed\n---\n\n# Index\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_fires "$list" okf-reserved-file-structure "index.md carries frontmatter" \
        "okf: a root index.md with keys beyond okf_version fires"

    # ROOT-vs-NESTED, isolated. The two cases above both carry a key OTHER than
    # okf_version, so they fire through the "extra keys" arm and would still fire
    # if the root/nested distinction were erased entirely. This fixture is the
    # one that isolates it: a NESTED index.md carrying ONLY okf_version. §8
    # permits that key at the bundle ROOT alone, so it must fire here — and a
    # mutation making every index look like the root leaves it silent.
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '---\nokf_version: "0.2"\n---\n\n# Sub index\n' >"$b/sub/index.md"
    list="$(make_list "$b/../../../l" "$b/sub/index.md")"
    assert_fires "$list" okf-reserved-file-structure "index.md carries frontmatter" \
        "okf: a NESTED index.md carrying only okf_version still fires (§8 is root-only)"

    # ...and that nested declaration is NOT a drift signal even when it differs
    # from the pin: §12 scopes okf_version to the bundle-root index.md, so a
    # nested one is a structure problem, not a version statement.
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '---\nokf_version: "9.9"\n---\n\n# Sub index\n' >"$b/sub/index.md"
    list="$(make_list "$b/../../../l" "$b/sub/index.md")"
    assert_silent "$list" okf-version-drift \
        "okf: a nested index.md okf_version is not read as a bundle version declaration"

    # §9: a non-ISO date heading in a log.md.
    b="$(fresh_bundle)"
    command printf -- '# Log\n\n## March 2026\n* **Update**: a thing\n' >"$b/log.md"
    list="$(make_list "$b/../../../l" "$b/log.md")"
    assert_fires "$list" okf-reserved-file-structure "log.md date heading is not ISO 8601" \
        "okf: a non-ISO log.md date heading fires"

    # NEGATIVE: a conformant ISO heading stays silent.
    b="$(fresh_bundle)"
    command printf -- '# Log\n\n## 2026-08-19\n* **Update**: a thing\n' >"$b/log.md"
    list="$(make_list "$b/../../../l" "$b/log.md")"
    assert_silent "$list" okf-reserved-file-structure \
        "okf: an ISO 8601 log.md date heading is silent"

    # NEGATIVE: a date-shaped heading inside a FENCED block is example text, not
    # a heading, and must not fire.
    b="$(fresh_bundle)"
    command printf -- '# Log\n\n```\n## Not-A-Date\n```\n\n## 2026-08-19\n* thing\n' >"$b/log.md"
    list="$(make_list "$b/../../../l" "$b/log.md")"
    assert_silent "$list" okf-reserved-file-structure \
        "okf: a heading inside a fenced block is not a log date heading"

    # The reserved files are EXEMPT from concept-level rules. Neither carries a
    # `type`, and neither may be reported for lacking one — this is the §3.1
    # routing, and a regression that treated reserved files as concepts would
    # light up every bundle in existence.
    b="$(fresh_bundle)"
    command printf -- '# Index\n\n* [A](a.md) - thing\n' >"$b/index.md"
    command printf -- '# Log\n\n## 2026-08-19\n* thing\n' >"$b/log.md"
    list="$(make_list "$b/../../../l" "$b/index.md" "$b/log.md")"
    assert_silent "$list" okf-missing-type \
        "okf: index.md and log.md are exempt from the required-type rule"
    assert_silent "$list" okf-unparseable-frontmatter \
        "okf: index.md and log.md are exempt from the frontmatter rule"
}

# ============================================================================
# okf-version-drift — LOW, and EXIT 0 (§12)
# ============================================================================
test_version_drift() {
    local b list rc out

    b="$(fresh_bundle)"
    command printf -- '---\nokf_version: "9.9"\n---\n\n# Index\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_fires "$list" okf-version-drift "Bundle declares okf_version 9.9" \
        "okf: a declared version differing from the pin fires"

    # The row is LOW — drift is worth surfacing, never worth failing over.
    assert_contains "$(emit_rows sh "$list" okf-version-drift)" "LOW" \
        "okf: version drift is emitted at LOW certainty (bash)"

    # ...AND THE SCAN EXITS 0. This is the acceptance criterion in the issue and
    # the §12 "best-effort consumption rather than refusing" rule. Asserted on
    # the exit STATUS, not just the row, because a rule that emitted the finding
    # and then exited non-zero would satisfy every assertion above.
    rc=0
    out="$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" /usr/bin/env PATTERNS_FORCE_BASH=1 \
        "$REAL_BASH" "$SK/patterns.sh" "$list" 2>/dev/null)" || rc=$?
    assert_exit 0 "$rc" "okf: version drift exits 0, it does not reject the bundle (bash)"
    assert_contains "$out" "okf-version-drift" "okf: the drift row is present on that exit-0 run (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        rc=0
        out="$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" python3 "$SK/patterns.py" "$list" 2>/dev/null)" || rc=$?
        assert_exit 0 "$rc" "okf: version drift exits 0, it does not reject the bundle (python)"
        assert_contains "$out" "okf-version-drift" "okf: the drift row is present on that exit-0 run (python)"
    fi

    # A MATCHING version is silent.
    b="$(fresh_bundle)"
    command printf -- '---\nokf_version: "0.2"\n---\n\n# Index\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_silent "$list" okf-version-drift \
        "okf: a declared version matching the pin is silent"

    # An UNQUOTED declaration is the same value — the unquote step must not make
    # `0.2` and `"0.2"` disagree.
    b="$(fresh_bundle)"
    command printf -- '---\nokf_version: 0.2\n---\n\n# Index\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_silent "$list" okf-version-drift \
        "okf: an unquoted matching okf_version is silent"

    # The PIN IS READ FROM ONE PLACE. Overriding it flips the verdict on the SAME
    # fixture: what was conformant becomes drift. This is what proves no impl
    # carries a hardcoded version of its own — a literal "0.2" buried in the
    # detector would keep this fixture silent.
    assert_contains \
        "$(OKF_PINNED_VERSION="1.0" emit_rows sh "$list" okf-version-drift)" \
        "pinned 1.0" \
        "okf: the pin is read from ONE source — overriding it flips the same fixture to drift (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_contains \
            "$(OKF_PINNED_VERSION="1.0" emit_rows py "$list" okf-version-drift)" \
            "pinned 1.0" \
            "okf: the pin is read from ONE source — overriding it flips the same fixture to drift (python)"
    fi
}

# ============================================================================
# PERMISSIVE CONFORMANCE (§11) — the MUST-NOTs.
#
# Each of these is a thing the spec explicitly forbids rejecting a bundle for.
# They are the reason this scanner is a reporter and not a gate, and each gets
# its own fixture so a regression cannot take out one while the others hold.
# ============================================================================
test_permissive_conformance() {
    local b list

    # §4.1: an UNKNOWN type value is fully conformant. Consumers MUST tolerate
    # unknown types — there is no registry to check against.
    b="$(fresh_bundle)"
    command printf -- '---\ntype: Some Entirely Invented Type\n---\n\nBody.\n' >"$b/unknown.md"
    list="$(make_list "$b/../../../l" "$b/unknown.md")"
    assert_no_rows "$list" "okf: an unknown type value is conformant (no rows at all)"

    # §4.1 Extensions: unrecognized extra keys MUST NOT cause rejection — and a
    # `stale_check`-style LOCAL EXTENSION specifically, which is this repo's own
    # (#631) and exactly the kind of producer-defined key a portable validator
    # must not flag.
    b="$(fresh_bundle)"
    # `type: reference`, not `feedback`: this case is about EXTRA KEYS being
    # tolerated, and the type is incidental to that. `feedback` carries a
    # configured body requirement (#669), so using it here would drag an
    # unrelated health rule into a conformance assertion and make the fixture
    # test two things at once. The body-requirement rule gets its own fixture in
    # test_memory_missing_why, where a missing **Why:** is the point.
    command printf -- '---\ntype: reference\nstale_after: 2026-10-31\nstale_check: "what specifically rots"\nwholly_invented_key: 42\n---\n\nBody.\n' >"$b/ext.md"
    list="$(make_list "$b/../../../l" "$b/ext.md")"
    # OKF_TODAY pinned BEFORE stale_after: unpinned, this case read the real
    # clock and began firing memory-stale on 2026-10-31 — a staleness row in a
    # case about extra keys. Staleness itself is pinned by test_memory_stale.
    OKF_TODAY=2026-01-01 assert_no_rows "$list" "okf: unrecognized extra keys incl. a stale_check extension are conformant"

    # §11/§12: a bundle-root index.md with NO okf_version is fine — declaring one
    # is optional.
    b="$(fresh_bundle)"
    # The index names a concept that EXISTS. Pointing at an absent `a.md` was
    # invisible to the per-file passes but is a real `memory-dangling-index`
    # under slice B (#669) — and it has nothing to do with okf_version, which is
    # what this case is about.
    command printf -- '---\ntype: user\n---\n\nBody.\n' >"$b/thing.md"
    command printf -- '# Index\n\n* [A](thing.md) - thing\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_no_rows "$list" "okf: a root index.md without okf_version is conformant"

    # §11: a MISSING index.md is not a finding. A bundle of concepts alone, with
    # no index at all, is conformant.
    b="$(fresh_bundle)"
    command printf -- '---\ntype: user\n---\n\nBody.\n' >"$b/lonely.md"
    list="$(make_list "$b/../../../l" "$b/lonely.md")"
    assert_no_rows "$list" "okf: a bundle with no index.md at all is conformant"

    # §11: BROKEN CROSS-LINKS must not be rejected. A link to a file that does
    # not exist is explicitly on the MUST-NOT list; the graph slice (#669) is
    # where link health lives, not here.
    b="$(fresh_bundle)"
    command printf -- '---\ntype: user\n---\n\nSee [gone](does-not-exist.md) and [[missing-wikilink]].\n' >"$b/links.md"
    list="$(make_list "$b/../../../l" "$b/links.md")"
    assert_no_rows "$list" "okf: broken cross-links are not a conformance finding"
}

# ============================================================================
# A CONFIGURED INDEX NAME IS ROUTED AS AN INDEX, NOT AS A CONCEPT (#696).
#
# The conformance pass used to route on the LITERAL `index.md`, while the
# slice-B graph pass partitioned indexes with the CONFIGURABLE
# health.index_names. So a bundle whose index is `MEMORY.md` or
# `index-<topic>.md` -- both of them this scanner's own shipped defaults -- had
# its indexes handed to scan_concept, which demands the frontmatter §8 says an
# index must NOT carry. One scanner, two disagreeing answers for one file.
#
# Measured on this repo before the fix: ALL SIX baselined
# okf-unparseable-frontmatter findings were this false positive (MEMORY.md plus
# five index-*.md) and ZERO were genuine, so tests/okf-bundle.baseline dropped
# 6 -> 0 with the fix.
#
# WHY NO EXISTING FIXTURE CAUGHT IT, and what that dictates about this one:
# every graph fixture asserts through emit_rows, which filters BY CATEGORY. The
# spurious row was an okf-unparseable-frontmatter emitted while the test was
# looking at memory-orphan, so a per-category assertion could never see it. This
# fixture therefore uses assert_no_rows -- UNFILTERED, the whole scanner's output
# -- because a filtered assertion here would reproduce exactly the blindness that
# let the defect ship.
#
# It also asserts each runtime SEPARATELY (assert_no_rows checks bash and python
# independently) rather than comparing them to each other: both impls carried
# this defect identically, which is why validate-python-ports.sh's same-output
# parity passed it green. Parity cannot be the evidence for a shared defect.
# ============================================================================
test_configured_index_name_is_not_a_concept() {
    local b list

    # MEMORY.md + index-<topic>.md, each carrying NO frontmatter (§8's normal
    # conformant case), each naming the concept so no orphan row can arise.
    b="$(fresh_bundle)"
    command printf -- '# Root\n\n* [Sub](index-topic.md) - a sub-index\n' >"$b/MEMORY.md"
    command printf -- '# Topic\n\n* [Kept](kept.md) - a thing\n' >"$b/index-topic.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    list="$(list_bundle "$b")"
    assert_no_rows "$list" \
        "okf: a bundle indexed by MEMORY.md + index-*.md produces ZERO findings"

    # The routing follows CONFIG, not a second hardcoded list: under a custom
    # $OKF_INDEX_NAMES the custom name is the index and MEMORY.md is a concept
    # (so MEMORY.md, having no frontmatter, now legitimately DOES fire).
    b="$(fresh_bundle)"
    command printf -- '# Toc\n\n* [Kept](kept.md) - a thing\n' >"$b/toc.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    list="$(list_bundle "$b")"
    OKF_INDEX_NAMES="toc.md" assert_no_rows "$list" \
        "okf: a repo whose index is toc.md gets ZERO findings by config alone"

    # log.md stays reserved by §3.1 regardless of the index config -- it is a
    # changelog, never an index, and never a concept.
    b="$(fresh_bundle)"
    command printf -- '# Index\n\n* [Kept](kept.md) - a thing\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    command printf -- '# Log\n\n## 2026-09-10\n* **Creation**: made a thing.\n' >"$b/log.md"
    list="$(list_bundle "$b")"
    assert_no_rows "$list" \
        "okf: log.md is still reserved (not an index, not a concept) after the routing fix"

    # THE ROUTING IS ROOT-SCOPED, matching the graph pass. is_index() compares
    # BASENAMES and the default config ships the glob `index-*.md`, so an unscoped
    # routing sends a NESTED concept that merely matches that glob to scan_index --
    # suppressing its §11 `type` check (a false negative) AND emitting a spurious
    # okf-reserved-file-structure row. Measured on the first cut of this fix: it
    # did exactly that, so this case is a regression fixture, not a hypothetical.
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '# Root\n\n* [Sub](sub/index-of-known-issues.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nA concept merely NAMED like an index.\n' \
        >"$b/sub/index-of-known-issues.md"
    list="$(make_list "$b/../../../nested.txt" \
        "$b/MEMORY.md" "$b/sub/index-of-known-issues.md")"
    # Scoped to the routing categories rather than assert_no_rows: the graph pass
    # resolves index lines against the bundle root, so a nested target yields an
    # unrelated memory-dangling-index row here. Asserting silence on the two
    # categories the ROUTING decides keeps the claim about routing.
    assert_silent "$list" okf-reserved-file-structure \
        "okf: a NESTED file matching index-*.md is not treated as an index (no reserved-file row)"
    assert_silent "$list" okf-unparseable-frontmatter \
        "okf: ...and it is not demanded to be frontmatter-free either"

    # ...and the §11 type check is genuinely still applied to it -- the false
    # NEGATIVE half, which assert_no_rows above cannot see on a conformant file.
    # Same nested path, type removed: the row must appear.
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '# Root\n\n* [Sub](sub/index-of-known-issues.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntitle: no type here\n---\n\nBody.\n' \
        >"$b/sub/index-of-known-issues.md"
    list="$(make_list "$b/../../../nested-untyped.txt" \
        "$b/MEMORY.md" "$b/sub/index-of-known-issues.md")"
    assert_fires "$list" okf-missing-type "index-of-known-issues.md" \
        "okf: a nested index-named concept is STILL type-checked (no false negative)"

    # `index.md` itself stays an index at ANY depth -- §3.1 reserves that name
    # hierarchy-wide, so the root scoping must NOT demote a nested one to concept
    # (which would demand frontmatter §8 forbids it from carrying).
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '# Root\n\n* [Kept](kept.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    command printf -- '# Sub index\n\n* [Thing](thing.md) - x\n' >"$b/sub/index.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/sub/thing.md"
    list="$(make_list "$b/../../../nested-index.txt" \
        "$b/MEMORY.md" "$b/kept.md" "$b/sub/index.md" "$b/sub/thing.md")"
    assert_silent "$list" okf-unparseable-frontmatter \
        "okf: a nested index.md stays an index at any depth (§3.1 reserves it)"

    # THE ROOT SCOPING MUST HOLD UNDER EVERY SPELLING OF THE ROOT. The routing
    # predicate calls is_bundle_root_file, which branches on how BUNDLE_ROOT is
    # written (`$ROOT/*` vs `*/$ROOT/*`, trailing slash, `./` prefix). Fixtures
    # that only ever use one spelling would pass while a real repo's index is
    # misclassified under a differently-spelled root -- the same surface
    # test_bundle_discovery's own alt-spelling loop exists to pin.
    #
    # Behavioral, not textual: each spelling runs the REAL scanner and asserts on
    # its rows. The nested glob-named concept must stay a CONCEPT (no reserved-file
    # row) under all three.
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '# Root\n\n* [Kept](kept.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    command printf -- '---\ntype: reference\n---\n\nNested, merely NAMED like an index.\n' \
        >"$b/sub/index-of-known-issues.md"
    list="$(make_list "$b/../../../rootspell.txt" \
        "$b/MEMORY.md" "$b/kept.md" "$b/sub/index-of-known-issues.md")"
    for alt in "$FIXTURE_ROOT" "./$FIXTURE_ROOT" "$FIXTURE_ROOT/"; do
        assert_output_empty \
            "$(OKF_BUNDLE_ROOT="$alt" run_impl sh "$list" |
                command awk -F '\t' '$3 == "okf-reserved-file-structure"')" \
            "okf: root spelling '$alt' keeps a nested index-named file a concept (bash)"
        if [ "$HAVE_PY" -eq 1 ]; then
            assert_output_empty \
                "$(OKF_BUNDLE_ROOT="$alt" run_impl py "$list" |
                    command awk -F '\t' '$3 == "okf-reserved-file-structure"')" \
                "okf: root spelling '$alt' keeps a nested index-named file a concept (python)"
        fi
    done

    # ...and the ROOT-level index is still routed as an index under each spelling
    # -- the other direction, which the absence assertion above cannot show. A
    # frontmatter-free MEMORY.md would fire okf-unparseable-frontmatter if it were
    # ever demoted to a concept, so silence here is the positive signal.
    for alt in "$FIXTURE_ROOT" "./$FIXTURE_ROOT" "$FIXTURE_ROOT/"; do
        assert_output_empty \
            "$(OKF_BUNDLE_ROOT="$alt" run_impl sh "$list" |
                command awk -F '\t' '$3 == "okf-unparseable-frontmatter"')" \
            "okf: root spelling '$alt' still routes the ROOT MEMORY.md as an index (bash)"
    done

    # TWO BUNDLES IN ONE FILE LIST: each configured index must be judged against
    # ITS OWN root, not the other's. Mirrors test_memory_orphan's two-bundle shape.
    local b2
    b="$(fresh_bundle)"
    b2="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '# A\n\n* [Ka](ka.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/ka.md"
    command printf -- '---\ntype: reference\n---\n\nNested concept.\n' \
        >"$b/sub/index-nested.md"
    command printf -- '# B\n\n* [Kb](kb.md) - x\n' >"$b2/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b2/kb.md"
    list="$(make_list "$b/../../../twobundles.txt" \
        "$b/MEMORY.md" "$b/ka.md" "$b/sub/index-nested.md" \
        "$b2/MEMORY.md" "$b2/kb.md")"
    assert_silent "$list" okf-reserved-file-structure \
        "okf: two bundles in one list — each index judged against its own root"
    assert_silent "$list" okf-unparseable-frontmatter \
        "okf: ...and neither root index is demoted to a concept"
}
