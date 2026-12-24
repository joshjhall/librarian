# shellcheck shell=bash
# okf-migrate — move-concept into a directory that already has an index (#934).
#
# Fragment of tests/validate-okf-migrate.sh. Sourced, not executed.
#
# The append must keep what the index holds, add each arrival once, and carry the
# operator's own hook over. Text that only looks like an entry (prose, a fenced
# sample) must neither suppress an append nor supply one.

test_move_into_an_existing_directory_index() {
    local root
    root="$(fresh_bundle "$WORKDIR")"
    command mkdir -p "$root/golem"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](golem/index.md) — bucket'
    # The directory index ALREADY EXISTS and carries a hand-written line.
    write_concept "$root" "golem/index.md" '# golem

- [Existing](existing.md) — a hook'
    write_concept "$root" "golem/existing.md" '---
type: feedback
---

Body.'
    write_concept "$root" "index-golem.md" '# Golem

- [New thing](new-thing.md) — a hook'
    write_concept "$root" "new-thing.md" '---
type: feedback
---

Body.'

    run_moves apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "move-concept applies cleanly"

    # BOTH HALVES. The existing index must not be regenerated (its hand-written
    # line is the operator's), AND it must gain a line for the arriving concept
    # — otherwise the concept is named by NO index: the old line was repointed
    # at the sub-index while the sub-index never learned about it. Measured:
    # that shape produced a memory-orphan row on a clean apply.
    assert_file_contains "$root/golem/index.md" "(existing.md)" \
        "the existing directory index is APPENDED to, never regenerated"
    assert_file_contains "$root/golem/index.md" "(new-thing.md)" \
        "...and it names the arriving concept, so nothing is orphaned"

    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        return 0
    fi
    validator_rows "$root"
    assert_true "[ '$OKF_LISTED' -gt 0 ]" "the validator actually scanned files"
    assert_not_contains "$OKF_ROWS" "memory-orphan" \
        "the real validator confirms the moved concept is reachable"
}

test_prose_mentioning_a_filename_does_not_suppress_the_append() {
    local root sh_index py_index
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable"
        return 0
    fi
    # THE DEDUPE CHECK COULD ORPHAN THE CONCEPT IT EXISTS TO NAME. "Is this
    # concept already listed?" was a bare substring test for `(base)` anywhere
    # in the existing index, so PROSE mentioning a filename in parentheses —
    # ordinary in a bundle that documents its own naming convention — read as
    # already present and the arriving concept was appended nowhere. It is then
    # named by no index at all: the memory-orphan this transform's header calls
    # THE WHOLE RISK, reached through the code meant to prevent it.
    #
    # BOTH RUNTIMES HAD IT, identically, so the whole-tree byte-parity fixtures
    # were blind — asserted here as CONTENT plus a real validator run, with the
    # parity comparison only as a secondary check.
    root="$(fresh_bundle "$WORKDIR")"
    command mkdir -p "$root/golem"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — the claiming line'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    # The decoy: a parenthesized filename that is NOT a markdown link.
    write_concept "$root" "golem/index.md" '# golem

Naming note: the concept file is called (golem-thing.md) by convention.'

    run_moves apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "bash applies cleanly"
    sh_index="$(command cat "$root/golem/index.md")"

    assert_contains "$sh_index" "](golem-thing.md)" \
        "the arriving concept is named by a REAL link despite the prose decoy"
    assert_contains "$sh_index" "called (golem-thing.md) by convention" \
        "...and the operator's hand-written prose is preserved, not regenerated"
    # THE REAL VALIDATOR IS THE TEETH: the failure mode is an orphan, and only
    # the validator judges reachability the way the bundle's readers do.
    validator_rows "$root"
    assert_true "[ '$OKF_LISTED' -gt 0 ]" "the validator actually scanned files"
    assert_not_contains "$OKF_ROWS" "memory-orphan" \
        "no memory-orphan row — the concept is reachable"

    root="$(fresh_bundle "$WORKDIR")"
    command mkdir -p "$root/golem"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — the claiming line'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    write_concept "$root" "golem/index.md" '# golem

Naming note: the concept file is called (golem-thing.md) by convention.'

    run_moves_py apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "python applies cleanly"
    py_index="$(command cat "$root/golem/index.md")"

    assert_equals "$py_index" "$sh_index" \
        "both runtimes append identically (the defect was shared, not a skew)"
}

test_a_body_file_never_claims_the_sub_index_entry() {
    local root sh_index py_index
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable"
        return 0
    fi
    # ONLY AN INDEX CAN CLAIM A CONCEPT. The claim loop read EVERY file, keeping
    # the FIRST line naming each moved concept in alphabetical path order — so a
    # BODY file's ordinary cross-reference ("See [Thing](golem-thing.md) for
    # background.") won the claim whenever its path sorted first, and that
    # sentence became the concept's entry in the new directory index while the
    # real index hook was discarded.
    #
    # `aaa-body.md` vs `index-golem.md` is the minimal shape: 'a' < 'i'. Every
    # existing fixture was blind to it because MEMORY.md's uppercase 'M' sorts
    # before any lowercase body file, so the real index always happened to win.
    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — THE REAL INDEX HOOK'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    write_concept "$root" "aaa-body.md" '---
type: reference
---

See [Thing](golem-thing.md) for background — BODY PROSE, NOT AN INDEX.'

    run_moves apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "bash applies cleanly"
    sh_index="$(command cat "$root/golem/index.md")"

    assert_contains "$sh_index" "THE REAL INDEX HOOK" \
        "the sub-index entry comes from the INDEX, not from body prose"
    assert_not_contains "$sh_index" "BODY PROSE" \
        "...and the body file's sentence never becomes an index entry"
    # The body's own link must still FOLLOW the move — it is an inbound link
    # like any other, just not a claim.
    assert_file_contains "$root/aaa-body.md" "](golem/golem-thing.md)" \
        "the body file's link still follows the moved concept"

    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — THE REAL INDEX HOOK'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    write_concept "$root" "aaa-body.md" '---
type: reference
---

See [Thing](golem-thing.md) for background — BODY PROSE, NOT AN INDEX.'

    run_moves_py apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "python applies cleanly"
    py_index="$(command cat "$root/golem/index.md")"

    assert_equals "$py_index" "$sh_index" \
        "both runtimes agree (the defect was shared, not a skew)"
}

test_a_stationary_first_link_does_not_veto_the_repoint() {
    local root cfg sh_root py_root
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable"
        return 0
    fi
    # AN INDEX LINE WITH TWO LINKS, WHERE THE MOVER IS NOT FIRST. The sub-index
    # repoint inspected the first bundle-internal `.md` link and stopped there,
    # so a first link naming a STATIONARY file aborted the whole decision: the
    # line fell through to the generic rewrite and the concept that DID move was
    # repointed straight at its new path — memory-dangling-index, confirmed by
    # the real validator.
    #
    # Retargeting the first link instead would be the opposite error, rewriting
    # the stationary file's link to the mover's sub-index. Both halves are
    # asserted: [Stay] untouched AND [Thing] repointed.
    #
    # A `file:` rule, so only golem-*.md moves — an `index:` rule would route
    # every concept the index names and both links would move, which is how a
    # first draft of this fixture failed to isolate the bug.
    cfg="$WORKDIR/cfg.two.$$"
    write_taxonomy "$cfg" "file:golem-*.md = golem"

    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- see [Stay](stays-put.md) then [Thing](golem-thing.md) — the hook'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    write_concept "$root" "stays-put.md" '---
type: feedback
---

STATIONARY'

    OKF_RC=0
    OKF_OUT="$(PATTERNS_FORCE_BASH=1 OKF_BUNDLE_ROOT="$root" \
        OKF_MIGRATE_CONFIG_DIR="$cfg" \
        OKF_PINNED_VERSION="${OKF_TEST_VERSION:-0.2}" \
        command bash "$OKF_MIGRATE_SH" apply --transform move-concept \
        --confirm --allow-dirty 2>&1)" || OKF_RC=$?
    assert_exit 0 "$OKF_RC" "bash applies cleanly"
    sh_root="$(command cat "$root/MEMORY.md")"

    assert_contains "$sh_root" "[Thing](golem/index.md)" \
        "the MOVED link is repointed at the sub-index, though it is not first"
    assert_contains "$sh_root" "[Stay](stays-put.md)" \
        "the STATIONARY link is left exactly as it was"
    assert_not_contains "$sh_root" "[Stay](golem/index.md)" \
        "...and is never retargeted in the mover's place"
    validator_rows "$root"
    assert_true "[ '$OKF_LISTED' -gt 0 ]" "the validator actually scanned files"
    assert_not_contains "$OKF_ROWS" "memory-dangling-index" \
        "no memory-dangling-index row — the pointer resolves"

    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- see [Stay](stays-put.md) then [Thing](golem-thing.md) — the hook'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    write_concept "$root" "stays-put.md" '---
type: feedback
---

STATIONARY'

    OKF_RC=0
    OKF_OUT="$(OKF_BUNDLE_ROOT="$root" \
        OKF_MIGRATE_CONFIG_DIR="$cfg" \
        OKF_PINNED_VERSION="${OKF_TEST_VERSION:-0.2}" \
        command python3 "$OKF_MIGRATE_PY" apply --transform move-concept \
        --confirm --allow-dirty 2>&1)" || OKF_RC=$?
    assert_exit 0 "$OKF_RC" "python applies cleanly"
    py_root="$(command cat "$root/MEMORY.md")"

    assert_equals "$py_root" "$sh_root" \
        "both runtimes agree (the defect was shared, not a skew)"
}

test_two_indexes_with_different_hooks_both_reach_the_sub_index() {
    local root cfg sh_root sh_topic py_root py_topic
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable"
        return 0
    fi
    # TWO INDEXES NAMING ONE CONCEPT WITH DIFFERENT PROSE. A terse root summary
    # plus a longer topic-index line is ordinary — this repo's own bundle is
    # full of it. The relocation gate used to look the line up in `claimed` by
    # its exact TEXT, and `claimed` holds only ONE line per concept (the first
    # seen, alphabetically), so the second index never matched: it fell through
    # to the generic rewrite and was repointed straight at the moved concept.
    # The real validator reports that as memory-dangling-index, because the
    # concept no longer sits at the path that line now names.
    #
    # Identical in both runtimes, so byte-parity was blind — the validator run
    # below is the assertion that matters, with the parity check secondary.
    #
    # The existing fixtures could not see this: move_fixture gives both indexes
    # the IDENTICAL line, so text equality happened to match both copies.
    cfg="$WORKDIR/cfg.hooks.$$"
    write_taxonomy "$cfg" "index:index-golem.md = golem"

    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- [Thing](golem-thing.md) — terse root hook
- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — the longer topic-index hook'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'

    OKF_RC=0
    OKF_OUT="$(PATTERNS_FORCE_BASH=1 OKF_BUNDLE_ROOT="$root" \
        OKF_MIGRATE_CONFIG_DIR="$cfg" \
        OKF_PINNED_VERSION="${OKF_TEST_VERSION:-0.2}" \
        command bash "$OKF_MIGRATE_SH" apply --transform move-concept \
        --confirm --allow-dirty 2>&1)" || OKF_RC=$?
    assert_exit 0 "$OKF_RC" "bash applies cleanly"
    sh_root="$(command cat "$root/MEMORY.md")"
    sh_topic="$(command cat "$root/index-golem.md")"

    # BOTH lines must reach the sub-index. Asserting only the root one passes
    # against the bug, since the root index is the one `claimed` happened to
    # keep.
    assert_contains "$sh_root" "](golem/index.md)" \
        "the root index line points at the §8 sub-index"
    assert_contains "$sh_topic" "](golem/index.md)" \
        "...and so does the SECOND index, whose hook text differs"
    assert_not_contains "$sh_topic" "](golem/golem-thing.md)" \
        "the second index is not repointed straight at the concept"
    # THE TEETH: the failure is a dangling pointer, and only the real validator
    # judges that the way the bundle's readers do.
    validator_rows "$root"
    assert_true "[ '$OKF_LISTED' -gt 0 ]" "the validator actually scanned files"
    assert_not_contains "$OKF_ROWS" "memory-dangling-index" \
        "no memory-dangling-index row — both pointers resolve"

    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- [Thing](golem-thing.md) — terse root hook
- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — the longer topic-index hook'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'

    OKF_RC=0
    # shellcheck disable=SC2034  # the drivers' output global, read by siblings
    OKF_OUT="$(OKF_BUNDLE_ROOT="$root" \
        OKF_MIGRATE_CONFIG_DIR="$cfg" \
        OKF_PINNED_VERSION="${OKF_TEST_VERSION:-0.2}" \
        command python3 "$OKF_MIGRATE_PY" apply --transform move-concept \
        --confirm --allow-dirty 2>&1)" || OKF_RC=$?
    assert_exit 0 "$OKF_RC" "python applies cleanly"
    py_root="$(command cat "$root/MEMORY.md")"
    py_topic="$(command cat "$root/index-golem.md")"

    assert_equals "$py_root" "$sh_root" \
        "both runtimes rewrite the root index identically"
    assert_equals "$py_topic" "$sh_topic" \
        "...and the second index too (the defect was shared, not a skew)"
}

test_fenced_example_in_the_target_index_does_not_suppress_the_append() {
    local root sh_index py_index sh_live py_live
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable"
        return 0
    fi
    # THE THIRD SPELLING OF ONE DEFECT. "Is this concept already listed?" was
    # first a bare `(base)` substring (prose suppressed the append), then a
    # `](base)` substring — which still cannot skip a FENCE, so an index that
    # DOCUMENTS the index-line format read its own EXAMPLE as a live pointer and
    # suppressed the append again. The concept is then named only inside a code
    # block, which no reader and no validator treats as a pointer: a
    # memory-orphan produced by the code that exists to prevent one.
    #
    # Fixed by parsing the existing index with the same fence-aware scanner the
    # rest of the file uses, rather than grepping its raw bytes. Both runtimes
    # had every spelling identically, so byte-parity never saw any of them.
    root="$(fresh_bundle "$WORKDIR")"
    command mkdir -p "$root/golem"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — the claiming line'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    write_concept "$root" "golem/index.md" '# golem

How to write an index line:

```markdown
- [Thing](golem-thing.md) — FENCED EXAMPLE, not a live pointer
```'

    run_moves apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "bash applies cleanly"
    sh_index="$(command cat "$root/golem/index.md")"
    # THE ASSERTION IS ABOUT A LIVE LINK, so the fence is stripped first: a
    # plain grep for the target would match the EXAMPLE and pass against the
    # very bug this pins.
    sh_live="$(command awk 'BEGIN { f = 0 }
        /^[ \t]*(```|~~~)/ { f = 1 - f; next }
        f == 0 { print }' "$root/golem/index.md")"

    assert_contains "$sh_live" "](golem-thing.md)" \
        "the concept is named OUTSIDE the fence, not only by the example"
    assert_contains "$sh_index" "FENCED EXAMPLE" \
        "...and the operator's fenced sample is preserved untouched"
    validator_rows "$root"
    assert_true "[ '$OKF_LISTED' -gt 0 ]" "the validator actually scanned files"
    assert_not_contains "$OKF_ROWS" "memory-orphan" \
        "no memory-orphan row — the concept is reachable"

    root="$(fresh_bundle "$WORKDIR")"
    command mkdir -p "$root/golem"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — the claiming line'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    write_concept "$root" "golem/index.md" '# golem

How to write an index line:

```markdown
- [Thing](golem-thing.md) — FENCED EXAMPLE, not a live pointer
```'

    run_moves_py apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "python applies cleanly"
    py_index="$(command cat "$root/golem/index.md")"
    py_live="$(command awk 'BEGIN { f = 0 }
        /^[ \t]*(```|~~~)/ { f = 1 - f; next }
        f == 0 { print }' "$root/golem/index.md")"

    assert_contains "$py_live" "](golem-thing.md)" \
        "the python runtime names it outside the fence too"
    assert_equals "$py_index" "$sh_index" \
        "both runtimes append identically (the defect was shared, not a skew)"
}

test_existing_index_without_a_trailing_newline_appends_after_it() {
    local root sh_index py_index
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable"
        return 0
    fi
    # AN EXISTING INDEX WHOSE LAST LINE IS UNTERMINATED. The insert position was
    # `wc -l`, which counts NEWLINES, while python computes it from
    # `splitlines()`, which counts a final unterminated line. POSIX permits the
    # missing newline and hand-edited files have it, so bash inserted the block
    # one line early — ABOVE the incumbent entry — while python appended below
    # it. A live byte-parity break, fixed by counting with `awk END{print NR}`,
    # which agrees with splitlines on unterminated, terminated and empty files.
    #
    # printf WITHOUT a trailing \n on the last line: write_concept always
    # terminates, so this fixture writes the file directly.
    root="$(fresh_bundle "$WORKDIR")"
    command mkdir -p "$root/golem"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — the claiming line'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    write_concept "$root" "golem/existing.md" '---
type: feedback
---

INCUMBENT'
    command printf '%s\n%s\n%s' '# golem' '' \
        '- [Existing](existing.md) — unterminated last line' \
        >"$root/golem/index.md"

    run_moves apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "bash applies cleanly"
    sh_index="$(command cat "$root/golem/index.md")"

    # ORDER IS THE ASSERTION, not mere presence: the bug put the arriving line
    # ABOVE the incumbent, and both lines are present either way.
    assert_contains "$sh_index" "unterminated last line
- [Thing](golem-thing.md)" \
        "the arriving concept is appended AFTER the unterminated last line"

    root="$(fresh_bundle "$WORKDIR")"
    command mkdir -p "$root/golem"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — the claiming line'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    write_concept "$root" "golem/existing.md" '---
type: feedback
---

INCUMBENT'
    command printf '%s\n%s\n%s' '# golem' '' \
        '- [Existing](existing.md) — unterminated last line' \
        >"$root/golem/index.md"

    run_moves_py apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "python applies cleanly"
    py_index="$(command cat "$root/golem/index.md")"

    assert_equals "$py_index" "$sh_index" \
        "both runtimes agree on the insert position (this WAS a parity break)"
}

test_appending_three_concepts_keeps_their_order() {
    local root body
    root="$(fresh_bundle "$WORKDIR")"
    command mkdir -p "$root/golem"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](golem/index.md) — bucket'
    write_concept "$root" "golem/index.md" '# golem

- [Zero](zero.md) — a hook'
    write_concept "$root" "golem/zero.md" '---
type: feedback
---

Body.'
    # THREE concepts, because the ordering defect needs 3+ to show. Edits to one
    # file apply HIGHEST LINE FIRST against a growing buffer, so N separate
    # appends at len+1, len+2, len+3 interleave: measured, `c1, c2, c3` was
    # written as `c1, c3, c2`. BOTH runtimes did it identically, so the parity
    # case could not catch it — only an ORDER assertion can.
    write_concept "$root" "index-golem.md" '# Golem

- [C one](c1.md) — a hook
- [C two](c2.md) — a hook
- [C three](c3.md) — a hook'
    write_concept "$root" "c1.md" '---
type: feedback
---

Body.'
    write_concept "$root" "c2.md" '---
type: feedback
---

Body.'
    write_concept "$root" "c3.md" '---
type: feedback
---

Body.'

    run_moves apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "move-concept applies cleanly"

    body="$(command cat "$root/golem/index.md")"
    assert_contains "$body" "(c1.md)" "the first arriving concept is named"
    assert_contains "$body" "(c2.md)" "the second arriving concept is named"
    assert_contains "$body" "(c3.md)" "the third arriving concept is named"

    # THE ORDER ITSELF. Asserting only presence would pass against the scrambled
    # output, which is exactly how this shipped unnoticed.
    assert_equals "zero.md c1.md c2.md c3.md" \
        "$(command printf '%s\n' "$body" | command sed -n 's/.*(\([^)]*\.md\)).*/\1/p' |
            command tr '\n' ' ' | command sed -e 's/ $//')" \
        "the appended block preserves sorted order (not c1, c3, c2)"
    # tests/python/test_moves.py asserts the same order for python.
}

test_appended_line_keeps_literal_escape_sequences() {
    local root body
    root="$(fresh_bundle "$WORKDIR")"
    command mkdir -p "$root/golem"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](golem/index.md) — bucket'
    write_concept "$root" "golem/index.md" '# golem

- [Zero](zero.md) — a hook'
    write_concept "$root" "golem/zero.md" '---
type: feedback
---

Body.'
    # A hook containing the two characters `\n` — ORDINARY in a repo that
    # documents regexes constantly, and the exact input that breaks a naive
    # block encoding. It must survive as two characters, never become a real
    # newline, and it must not defeat the claimed-line lookup either (an
    # `awk -v` assignment is escape-processed, which silently left this one
    # line pointing at the concept while its siblings pointed at the sub-index).
    write_concept "$root" "index-golem.md" '# Golem

- [Plain](plain.md) — a hook
- [Regex](rx.md) — matches \n and \t literally'
    write_concept "$root" "plain.md" '---
type: feedback
---

Body.'
    write_concept "$root" "rx.md" '---
type: feedback
---

Body.'

    run_moves apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "move-concept applies cleanly"

    body="$(command cat "$root/golem/index.md")"
    assert_contains "$body" 'matches \n and \t literally' \
        "a literal backslash-n in a hook survives the block encoding verbatim"
    # 5 = heading + blank + the 1 pre-existing entry + the 2 appended ones. A
    # decoded escape would split the Regex line and make it 6.
    assert_equals "5" "$(command wc -l <"$root/golem/index.md" | command tr -d ' ')" \
        "the block added exactly 2 lines — a decoded escape would add a third"

    # And the escape must not defeat the claimed-line lookup: BOTH old index
    # lines now point at the sub-index, not just the one without an escape.
    assert_file_contains "$root/index-golem.md" "(golem/index.md)" \
        "the plain line points at the sub-index"
    assert_equals "2" \
        "$(command grep -c "(golem/index.md)" "$root/index-golem.md")" \
        "BOTH lines point at the sub-index — the escaped one is not left behind"
}

test_backslash_in_a_path_keeps_the_operator_hook() {
    local root body
    root="$(fresh_bundle "$WORKDIR")"
    command mkdir -p "$root/golem"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](golem/index.md) — bucket'
    write_concept "$root" "golem/index.md" '# golem

- [Zero](zero.md) — a hook'
    write_concept "$root" "golem/zero.md" '---
type: feedback
---

Body.'
    # A FILENAME CONTAINING A BACKSLASH — legal on POSIX, and the input that
    # separates an ENVIRON lookup from an `awk -v` one: a `-v` assignment is
    # escape-processed, so the key is mangled, the claimed-line lookup MISSES,
    # and the operator's hook text is silently replaced by a regenerated bare
    # link. Measured: `- [Odd](od\nd.md) — a hook` became `- [od\nd](od\nd.md)`.
    write_concept "$root" "index-golem.md" '# Golem

- [Odd](od\nd.md) — a hook'
    write_concept "$root" "od\nd.md" '---
type: feedback
---

Body.'

    run_moves apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "move-concept applies cleanly"

    body="$(command cat "$root/golem/index.md")"
    # THE HOOK IS THE POINT, not merely the link: the hook is the operator's
    # prose and is what makes an index entry useful to recall against, so losing
    # it is a silent content regression rather than a broken link.
    assert_contains "$body" "— a hook" \
        "the ORIGINAL index line hook survived a backslash-bearing path"
    assert_not_contains "$body" "[od" \
        "...and was not replaced by a regenerated bare link"
}
