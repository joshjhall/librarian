# shellcheck shell=bash
# check-okf-conformance — configuration, key lookup and delegation (#669).
#
# Fragment of tests/validate-okf-detectors.sh. Sourced, not executed.
#
# The health pass under a foreign configuration, the frontmatter reads it relies
# on, and the index sizing it leaves to check-decomposition.

# ============================================================================
# PORTABILITY (#669 AC) — a bundle with a DIFFERENT type vocabulary and
# DIFFERENT index naming validates correctly with ZERO code changes.
#
# This is the acceptance criterion that keeps librarian's own conventions as
# DEFAULTS rather than the contract. It is asserted by configuration alone.
# ============================================================================
test_health_is_configurable() {
    local b list

    b="$(fresh_bundle)"
    command printf -- '# Contents\n\n* [Alpha](alpha.md) - a thing\n' >"$b/toc.md"
    command printf -- '---\ntype: recipe\n---\n\nNo Why section anywhere.\n' >"$b/alpha.md"
    command printf -- '---\ntype: recipe\n---\n\nUnlisted.\n' >"$b/beta.md"
    list="$(list_bundle "$b")"

    # With the DEFAULT config, `toc.md` is not an index — so nothing routes, and
    # the no-index rule keeps orphan detection silent rather than reporting the
    # whole bundle. This arm is what makes the next one meaningful.
    assert_silent "$list" memory-orphan \
        "okf: an unrecognized index name leaves the bundle unrouted, not all-orphaned"

    # Naming the repo's real index makes the graph resolve: the listed concept
    # is fine, the unlisted one is an orphan. Configuration only.
    OKF_INDEX_NAMES="toc.md" assert_fires "$list" memory-orphan "beta.md" \
        "okf: a repo whose index is toc.md gets correct orphans by config alone"
    assert_not_contains "$(OKF_INDEX_NAMES="toc.md" emit_rows sh "$list" memory-orphan)" \
        "alpha.md" "okf: the concept toc.md names is not an orphan (bash)"

    # An unfamiliar type vocabulary produces NO body-requirement findings, with
    # no code change — `recipe` is configured nowhere.
    OKF_INDEX_NAMES="toc.md" assert_silent "$list" memory-missing-why \
        "okf: an unfamiliar type vocabulary yields no missing-why rows"

    # A CONFIGURED NAME CARRYING A GLOB METACHARACTER MUST STILL MATCH ITSELF.
    # An index literally called `notes[1].md` is a plain filename to its
    # operator, but reads as a character class to both fnmatch and bash `case` —
    # and `[1]` does not match the literal text `[1]`, so the file fails to
    # match its own configured name. The bundle's only index is then classified
    # as a concept: the index goes unread and EVERY memory is reported orphaned.
    #
    # Both impls got this identically wrong, so the parity gates stayed green
    # while neither worked — the shared-defect shape parity cannot see. Fixed by
    # trying literal equality for every name before any glob interpretation.
    b="$(fresh_bundle)"
    command printf -- '# Bracketed\n\n* [Alpha](alpha.md) - a thing\n' >"$b/notes[1].md"
    command printf -- '---\ntype: reference\n---\n\nIndexed.\n' >"$b/alpha.md"
    command printf -- '---\ntype: reference\n---\n\nNot indexed.\n' >"$b/gamma.md"
    list="$(list_bundle "$b")"
    # The index is READ: the concept it names is not an orphan...
    assert_not_contains "$(OKF_INDEX_NAMES="notes[1].md" emit_rows sh "$list" memory-orphan)" \
        "alpha.md" "okf: a bracketed index name matches itself, so its concept is indexed (bash)"
    # ...and the genuinely unindexed one still is, so this cannot pass by the
    # whole bundle simply going silent.
    OKF_INDEX_NAMES="notes[1].md" assert_fires "$list" memory-orphan "gamma.md" \
        "okf: with a bracketed index name the unindexed concept is still an orphan"
}

# ============================================================================
# FRONTMATTER SCOPING + KEY LOOKUP — two parity defects found by review cycle 1.
#
# Both are cases where bash and python read THE SAME FILE DIFFERENTLY, which the
# whole-repo differential could not catch because no file in this repo has the
# shape that triggers them. Each fixture below is built to be that shape.
# ============================================================================
test_frontmatter_scoping_parity() {
    local b list

    # (1) fm_get scoping. A bare key is visible at the TOP LEVEL or one level
    # under `metadata:` — NOT under an arbitrary parent, and not at any depth.
    # The bash twin used to strip indentation from every line and return the
    # first bare-key match anywhere, so a producer's own structured data under an
    # unrelated key was read as OKF metadata.
    b="$(graph_bundle)"
    command printf -- '* [Unrelated](unrelated.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\ntype: reference\nsome_other_block:\n  status: deprecated\n---\n\nBody.\n' \
        >"$b/unrelated.md"
    list="$(list_bundle "$b")"
    # `status: deprecated` under a NON-metadata parent must not make it stale.
    assert_silent "$list" memory-stale \
        "okf: a status under an unrelated nested block is not read as OKF metadata"

    # ...and the SAME key under `metadata:` IS read — otherwise the assertion
    # above would pass on a twin that simply stopped reading nested keys at all.
    b="$(graph_bundle)"
    command printf -- '* [Deprecated](dep.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\ntype: reference\nmetadata:\n  status: deprecated\n---\n\nBody.\n' \
        >"$b/dep.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-stale "status: deprecated" \
        "okf: the same key under metadata: IS read (the scoping is narrow, not off)"

    # (1b) DEPTH IS NOT LIMITED under `metadata:`. Both runtimes reset the
    # parent only on a top-level line, so a key TWO levels down still resolves.
    # Pinned because the code's comment once claimed a one-level limit it never
    # enforced: a maintainer "fixing" the code to match would have broken parity
    # with the python twin rather than restored it (#669 cycle 2).
    b="$(graph_bundle)"
    command printf -- '* [Deep](deep.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\ntype: reference\nmetadata:\n  sub:\n    status: deprecated\n---\n\nBody.\n' \
        >"$b/deep.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-stale "status: deprecated" \
        "okf: a key two levels under metadata: still resolves (no depth limit, both impls)"

    # (1c) A VALUED top-level key CLOSES an open `metadata:` block, so an
    # indented line after it is out of scope. This targets the
    # `parent = (v == "") ? k : ""` reset specifically: with that reset removed,
    # every other fixture here still passes, because none places an indented
    # line after a VALUED top-level key that follows an open metadata: block.
    b="$(graph_bundle)"
    command printf -- '* [Closed](closed.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\ntype: reference\nmetadata:\n  note: x\ntitle: closes the block\n  status: deprecated\n---\n\nBody.\n' \
        >"$b/closed.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-stale \
        "okf: a valued top-level key closes the metadata block, so a later indented key is out of scope"

    # (2) A nested `type:` appearing BEFORE the real top-level one. The bash twin
    # returned the nested value, so a document legitimately declaring
    # `type: feedback` was reported okf-missing-type and never reached its
    # body-requirement check.
    b="$(graph_bundle)"
    command printf -- '* [Shadowed](shadow.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\nsome_block:\n  type: nested-first\ntype: feedback\n---\n\nNo why here.\n' \
        >"$b/shadow.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" okf-missing-type \
        "okf: a nested type: does not shadow the real top-level one"
    assert_fires "$list" memory-missing-why "**Why:**" \
        "okf: ...and the top-level type still routes to its body requirement"
}

test_fm_has_finds_a_non_first_key() {
    local b list

    # fm_has matched `<TAB>key<TAB>` against the whole FM_KEYS blob, which can
    # only align on the FIRST row — every later row is preceded by a NEWLINE. So
    # any concept whose `type` was not the very first frontmatter key was
    # reported okf-missing-type despite declaring one.
    #
    # THE FIXTURE PUTS type LAST, which is the divergent case: a fixture with
    # `type` first passes with and without the fix. It has to be purpose-built —
    # this repo's bundle contains ZERO files of the triggering shape (all 217
    # typed memories nest `type` under `metadata:`), so neither the whole-repo
    # differential nor any real-bundle run could ever have surfaced it.
    b="$(graph_bundle)"
    command printf -- '* [Late](late.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\nname: late-type\ndescription: type is the third key\ntype: reference\n---\n\nBody.\n' \
        >"$b/late.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" okf-missing-type \
        "okf: a type declared after other keys is found (fm_has is not first-row-only)"

    # Teeth: a concept that genuinely has NO type must still fire, so the
    # assertion above cannot pass by the detector going silent everywhere.
    b="$(graph_bundle)"
    command printf -- '* [None](none.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\nname: no-type-at-all\ndescription: really none\n---\n\nBody.\n' \
        >"$b/none.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" okf-missing-type "no type key" \
        "okf: a concept with no type at all still fires"

    # A key whose NAME is a prefix of another must not be satisfied by it. The
    # row pattern ends at a TAB (`"$1$TAB"*`), which is what separates `type`
    # from `typeface`; a bare prefix match would report a typed concept for a
    # document that never declared one.
    b="$(graph_bundle)"
    command printf -- '* [Face](face.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\nname: prefix-only\ntypeface: serif\n---\n\nBody.\n' >"$b/face.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" okf-missing-type "no type key" \
        "okf: a key that merely STARTS WITH the wanted name does not satisfy it"

    # A value CONTAINING a tab must not break row parsing: the row is
    # `key<TAB>value<TAB>line`, so an embedded tab makes extra fields, and only
    # the leading `key<TAB>` anchor keeps the lookup correct.
    b="$(graph_bundle)"
    command printf -- '* [Tabbed](tabbed.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\ndescription: has\ta\tembedded tabs\ntype: reference\n---\n\nBody.\n' \
        >"$b/tabbed.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" okf-missing-type \
        "okf: a tab inside an earlier value does not hide a later type key"
}

# ============================================================================
# A CONFIGURED INDEX NAME THAT IS ALSO A GLOB matches itself, in bash (#669).
#
# tests/python/test_bundle_graph.py calls the python helpers directly. Sourcing
# patterns.sh would execute it, so the bash twin is driven through the scanner
# with an OKF_INDEX_NAMES override.
# ============================================================================
test_bracketed_index_name_in_bash() {
    local b list
    b="$(fresh_bundle)"
    command printf -- '# Bracketed\n\n* [Alpha](alpha.md) - a thing\n' >"$b/notes[1].md"
    command printf -- '---\ntype: reference\n---\n\nIndexed.\n' >"$b/alpha.md"
    command printf -- '---\ntype: reference\n---\n\nUnindexed.\n' >"$b/beta.md"
    list="$(list_bundle "$b")"
    # The bracketed name is honored as an index: its concept is not an orphan,
    # and the file it does NOT name still is.
    assert_not_contains "$(OKF_INDEX_NAMES="notes[1].md" emit_rows sh "$list" memory-orphan)" \
        "alpha.md" "okf/unit: bash honors a bracketed index name (bash)"
    OKF_INDEX_NAMES="notes[1].md" assert_fires "$list" memory-orphan "beta.md" \
        "okf/unit: bash still reports the genuinely unindexed concept (bash)"
}

# ============================================================================
# DELEGATION PIN (#669) — index SIZING belongs to check-decomposition.
#
# `memory-index-bloat` and the topic-clustered split recommendation are
# deliberately NOT implemented here: check-decomposition already emits both, and
# a second detector would fork the one authoritative prose-threshold table that
# #663/#589 exist to keep singular.
#
# That delegation is only safe while the upstream scanner actually still emits
# those rows. This test is what stops the delegation decaying into a silent gap
# — the absence of slice-B code would otherwise read as a missing feature to a
# future reader, and nothing would fail if upstream stopped emitting.
# ============================================================================
test_index_sizing_is_delegated() {
    local decomp="$SKILLS_DIR/check-decomposition/patterns.sh" b list out i

    if [ ! -f "$decomp" ]; then
        skip_test "check-decomposition is not installed alongside this skill"
        return
    fi

    b="$(fresh_bundle)"
    # An index over the memory_index high budget (250) with three clear topic
    # clusters for the seam finder to name.
    {
        command printf -- '# Memory index\n\n'
        command printf -- '## Alpha topics\n'
        i=0
        while [ "$i" -lt 90 ]; do
            command printf -- '* [Alpha %s](alpha-%s.md) - hook\n' "$i" "$i"
            i=$((i + 1))
        done
        command printf -- '\n## Beta topics\n'
        i=0
        while [ "$i" -lt 90 ]; do
            command printf -- '* [Beta %s](beta-%s.md) - hook\n' "$i" "$i"
            i=$((i + 1))
        done
        command printf -- '\n## Gamma topics\n'
        i=0
        while [ "$i" -lt 90 ]; do
            command printf -- '* [Gamma %s](gamma-%s.md) - hook\n' "$i" "$i"
            i=$((i + 1))
        done
    } >"$b/MEMORY.md"
    list="$(make_list "$b/../../../dl" "$b/MEMORY.md")"

    out="$(MEMORY_BUNDLE_ROOT="$FIXTURE_ROOT" PATTERNS_FORCE_BASH=1 \
        "$REAL_BASH" "$decomp" "$list" 2>/dev/null)"

    assert_contains "$out" "ai-file-bloat" \
        "okf: check-decomposition still sizes an oversized memory index (delegated)"
    assert_contains "$out" "memory index" \
        "okf: the delegated row is typed as a memory index, not generic prose"
    assert_contains "$out" "decomposition-seam" \
        "okf: check-decomposition still recommends a split for it (delegated)"
    # The AC is that the recommendation names CONCRETE CLUSTERS rather than
    # saying "consider splitting" — assert a cluster name, not just the row.
    assert_contains "$out" "alpha_topics" \
        "okf: the delegated split recommendation names concrete topic clusters"

    # ...and THIS scanner stays out of it: no index-sizing category of its own.
    assert_silent "$list" memory-index-bloat \
        "okf: check-okf-conformance does not emit its own index-bloat row"
}
