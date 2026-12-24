# shellcheck shell=bash
# okf-migrate — the link and index-line parsers move-concept relies on (#934).
#
# Fragment of tests/validate-okf-migrate.sh. Sourced, not executed.
#
# Bash has no LINK_RE, so its hand-written scanner can drift from the python one.
# These cases use shapes this repo's own bundle lacks, and compare both runtimes.

test_retarget_skips_a_leading_url_link() {
    local root body
    root="$(fresh_bundle "$WORKDIR")"
    # MEMORY.md does NOT name this concept, so the URL-bearing index line is the
    # one that claims it — otherwise MEMORY.md's simpler line wins the claim and
    # entry_line never sees the URL case at all (measured: that is why the
    # first draft of this fixture asserted against the wrong line).
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    # The claiming index line's FIRST link is an external URL; the `.md` link is
    # SECOND.
    # A retargeter inspecting only the first link leaves the line untouched,
    # while the python twin scans past it — a live byte-parity break in the two
    # call sites that build a directory index.
    # The concept sits in `sub/`, so its claimed line spells a SUB-PATH — and
    # the generated directory index must rewrite that to a sibling basename.
    command mkdir -p "$root/sub"
    write_concept "$root" "index-golem.md" '# Golem

- [source](https://example.com) [Thing](sub/thing.md) — a hook'
    write_concept "$root" "sub/thing.md" '---
type: feedback
---

Body.'

    run_moves apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "move-concept applies cleanly"

    body="$(command cat "$root/golem/index.md")"
    # THE RETARGET MUST ACTUALLY CHANGE THE PATH, which is the only case that
    # distinguishes the fix: the old line said `(sub/thing.md)` and the new one
    # must say `(thing.md)` — a sibling reference. A fixture whose before and
    # after spellings are identical passes either way, which is how the first
    # draft of this case survived its mutation round.
    assert_contains "$body" "](thing.md)" \
        "the .md link was retargeted to the sibling basename PAST the URL"
    assert_not_contains "$body" "](sub/thing.md)" \
        "...and the old sub-path spelling is gone"
    assert_contains "$body" "https://example.com" \
        "the leading URL link is carried through untouched, not consumed"
}

test_fenced_claim_does_not_displace_the_real_index_line() {
    local root py_index sh_index py_src sh_src
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable"
        return 0
    fi
    # A FENCED EXAMPLE IN A FILE THAT SORTS AHEAD OF THE REAL INDEX.
    # plan_directory_indexes keeps only the FIRST line it sees naming each moved
    # concept and walks alphabetically, so `aaa-doc.md`'s fenced sample line
    # reaches the claimed map before `index-golem.md`'s genuine one. The python
    # primary tracks in_fence here (as both runtimes already do in index_members
    # and rewrite_inbound_links); the bash twin did not.
    #
    # Measured before the fix: bash seeded golem/index.md with the FENCED text
    # while python used the real line — and, because rewrite_inbound_links keys
    # off that same claimed text to decide the real line is being RELOCATED,
    # bash also rewrote index-golem.md to point straight at the moved concept
    # (golem/golem-thing.md) instead of at the sub-index, leaving the concept
    # named by TWO indexes: the memory-multi-index state the validator flags.
    #
    # Asserted as BOTH a byte-parity comparison and an explicit content check,
    # because the two runtimes agreeing on the WRONG line would satisfy parity
    # alone.
    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — the REAL claiming line'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    # TILDE FENCE, not backtick. Both runtimes accept ``` and ~~~ (python's
    # FENCE_RE alternates them; all three bash sites case-match both), but no
    # fixture in this suite exercised ~~~ at all — so half of every fence guard
    # here was asserted by nobody. A `~~~` is the spelling you reach for when the
    # example itself contains backticks, which is exactly what a memory
    # documenting link syntax does.
    write_concept "$root" "aaa-doc.md" '---
type: reference
---

How to write an index line:

~~~markdown
- [Thing](golem-thing.md) — FENCED EXAMPLE, not a live pointer
~~~'

    run_moves apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "bash applies cleanly"
    sh_index="$(command cat "$root/golem/index.md")"
    sh_src="$(command cat "$root/index-golem.md")"

    assert_contains "$sh_index" "the REAL claiming line" \
        "the generated directory index carries the REAL index line"
    assert_not_contains "$sh_index" "FENCED EXAMPLE" \
        "...and never the fenced example that sorted ahead of it"
    # THE SECONDARY EFFECT, asserted separately: the genuine index line must be
    # relocated to point at the SUB-INDEX, not rewritten to the concept path.
    assert_contains "$sh_src" "](golem/index.md)" \
        "the original index line points at the sub-index (not memory-multi-index)"
    assert_not_contains "$sh_src" "](golem/golem-thing.md)" \
        "...rather than straight at the moved concept"

    # ...and the python primary produces the same bytes on the same input.
    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — the REAL claiming line'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    # BACKTICK fence on this arm, tilde on the bash arm above — so the pair
    # covers both delimiters AND still compares the two runtimes byte-for-byte
    # on their respective inputs. The parity assertions below hold because the
    # two fence spellings are equivalent by construction: any divergence means
    # one runtime accepted a delimiter the other did not.
    write_concept "$root" "aaa-doc.md" '---
type: reference
---

How to write an index line:

```markdown
- [Thing](golem-thing.md) — FENCED EXAMPLE, not a live pointer
```'

    run_moves_py apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "python applies cleanly"
    py_index="$(command cat "$root/golem/index.md")"
    py_src="$(command cat "$root/index-golem.md")"

    assert_equals "$py_index" "$sh_index" \
        "both runtimes generate the same directory index, byte for byte"
    assert_equals "$py_src" "$sh_src" \
        "...and rewrite the original index line identically"
}

test_entry_line_matches_python_on_adversarial_shapes() {
    local sh_out py_out shape mapping
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable"
        return 0
    fi
    mapping="$WORKDIR/entry-line.mapping"
    command printf 'thing.md\tsub/thing.md\n' >"$mapping"
    # DIRECT FUNCTION-LEVEL PARITY, table-driven over shapes this repo's own
    # bundle does not contain. The whole-repo parity fixtures are bounded by the
    # index lines that happen to exist here, so a divergence on a shape nobody
    # wrote reads as agreement — both of the rows below were live breaks found
    # by probing the function directly rather than by any end-to-end run.
    for shape in \
        '- see (thing.md) then [Thing](thing.md) — hook' \
        '- [Thing]( thing.md ) — hook' \
        '- [source](https://example.com) [Thing](thing.md) — hook' \
        '- [Thing](thing.md) and [Other](other.md) — hook' \
        '- no links at all' \
        '- [Thing](thing.txt) — a non-markdown target' \
        '- [see [1]](thing.md) — a LITERAL BRACKET in the label' \
        '- [a [b] c](thing.md) — a bracketed span mid-label' \
        '- [a]](thing.md) — a stray close before the paren' \
        '- [Thing]() — an empty target' \
        '- [](thing.md) and [](other.md) — empty labels' \
        $'- [Thing](\tthing.md\t) and [\tOther\t](other.md) — tabs beside a field' \
        $'- [a\tb](thing.md) — a tab inside the label' \
        '- [Other](other.md#part) and [Thing](thing.md) — an anchored link' \
        '- [Thing](thing.md) and [more]( /thing.md#part ) — its own section, rewritten' \
        '- [Thing](thing.md) `[S](s.md)` [S](s.md) — an inline code sample' \
        '- `[Thing](/thing.md)` [S](s.md) — its own link in a code span' \
        '- [`S`](s.md) a ` [S](s.md) [Thing](thing.md) — a lone backtick' \
        '- [W](https://x.test/a.md#b) [P](p.png) [Thing](thing.md) — not concepts' \
        '- [Thing](thing.md) [M](metadata.yml#x "M") [D](./) [U](..) [N](no.yml) `[M](metadata.yml)`' \
        '- [a][b](thing.md) — a reference-style decoy first'; do
        sh_out="$(OKF_MIGRATE_SKILL_DIR="$SKILL_DIR" command bash -c '
            . "$0/moves.sh" 2>/dev/null || true
            entry_line "$1" "index-golem.md" "sub/thing.md" "$2" "$0"
        ' "$SKILL_DIR" "$shape" "$mapping" 2>/dev/null)"
        py_out="$(command python3 -c '
import sys
sys.path.insert(0, sys.argv[1])
import moves
sys.stdout.write(moves.entry_line(
    sys.argv[2], "index-golem.md", "sub/thing.md", {"thing.md": "sub/thing.md"}, sys.argv[1]))
' "$SKILL_DIR" "$shape" 2>/dev/null)"
        assert_equals "$py_out" "$sh_out" \
            "bash and python localize identically: $shape"
    done

    # ...and at least one shape must actually CHANGE, or the loop above would
    # pass against two functions that both do nothing.
    sh_out="$(OKF_MIGRATE_SKILL_DIR="$SKILL_DIR" command bash -c '
        . "$0/moves.sh" 2>/dev/null || true
        entry_line "$1" "index-golem.md" "sub/thing.md" "$2" "$0"
    ' "$SKILL_DIR" '- [Thing]( thing.md ) — hook' "$mapping" 2>/dev/null)"
    assert_contains "$sh_out" "](thing.md)" \
        "the padded-target shape is genuinely retargeted, not passed through"
}

test_bracketed_label_does_not_corrupt_either_index() {
    local root sh_index sh_src py_index py_src
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable"
        return 0
    fi
    # A LITERAL `[` INSIDE A LINK LABEL — end-to-end, not at the parser.
    # Python's LINK_RE is `\[([^\]]*)\]\(`, whose label cannot span a `]`, so on
    # `- [see [1]](golem-thing.md)` it finds NO link and plans NO move. The bash
    # twin committed to the OUTER `[` and then hunted forward for the next `](`,
    # yielding label `see [1` and a real target — so it moved the concept AND
    # wrote a mangled, duplicated line into BOTH index files.
    #
    # Asserted through `apply` rather than by calling scan_links, because the
    # damage is in what lands on disk: a parser-level assertion would have gone
    # green the moment the two agreed on a label, without ever showing that the
    # index files stopped being corrupted.
    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [see [1]](golem-thing.md) — bracketed label'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'

    run_moves apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "bash applies cleanly"
    sh_src="$(command cat "$root/index-golem.md")"
    sh_index=""
    [ -f "$root/golem/index.md" ] && sh_index="$(command cat "$root/golem/index.md")"

    # THE CORRUPTION SIGNATURE, pinned directly: the mangled output duplicated
    # the label and spliced the two spellings together. Either half appearing
    # twice on one line is the bug, regardless of what else changed.
    assert_not_contains "$sh_src" "bracketed label[see [1]" \
        "the source index line is not spliced with a rewritten copy of itself"
    assert_not_contains "$sh_index" "bracketed label[see [1]" \
        "...and neither is the generated directory index"

    # ...and the python primary, on the same input, agrees byte for byte —
    # including on whether the concept moved at all.
    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [see [1]](golem-thing.md) — bracketed label'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'

    run_moves_py apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "python applies cleanly"
    py_src="$(command cat "$root/index-golem.md")"
    py_index=""
    [ -f "$root/golem/index.md" ] && py_index="$(command cat "$root/golem/index.md")"

    assert_equals "$py_src" "$sh_src" \
        "both runtimes leave the bracketed index line identical, byte for byte"
    assert_equals "$py_index" "$sh_index" \
        "...and agree on the directory index (including that there is none)"
}

test_bracketed_label_in_a_body_file_is_left_alone() {
    local root sh_body py_body
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable"
        return 0
    fi
    # ONCE A SECOND PARSER. rewrite_inbound_links'
    # general per-line rewrite used to re-implement the link walk instead of
    # calling scan_links, so it did not inherit the bracketed-label fix. Measured
    # before this fix, on the body line below: bash emitted
    # `See [see [1](golem/golem-thing.md) for detail.` — one `]` silently eaten
    # AND the target rewritten — while python's LINK_RE finds no link there and
    # left the line untouched.
    #
    # Index and body lines now share one per-link loop. This fixture covers the
    # BODY outcome, where a link follows the concept itself, not a sub-index.
    #
    # The SECOND line is the vacuity guard: an ordinary link in the same file
    # must still be rewritten, or this case would pass against a rewriter that
    # had stopped rewriting anything at all.
    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — the claiming line'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    write_concept "$root" "other.md" '---
type: feedback
---

See [see [1]](golem-thing.md) for detail.
And an ordinary [Thing](golem-thing.md) link.
A bad run then a real one: [x [1]](golem-thing.md) and [Real](golem-thing.md).
Twice: [T](golem-thing.md) and again [T](golem-thing.md).
Glob label: [a*b](golem-thing.md) must stay a LITERAL needle.'

    run_moves apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "bash applies cleanly"
    sh_body="$(command cat "$root/other.md")"

    assert_contains "$sh_body" "[see [1]](golem-thing.md)" \
        "a bracketed label is not a link to either runtime, so it is left intact"
    assert_not_contains "$sh_body" "[see [1](" \
        "...and no closing bracket was eaten"
    assert_contains "$sh_body" "[Thing](golem/golem-thing.md)" \
        "an ordinary link in the same file IS still rewritten (vacuity guard)"
    # THE RESTART IS WHAT THIS PINS: a malformed bracket run must not consume
    # the genuine link that follows it on the same line. Skipping ahead to the
    # next `](` instead of restarting from the next `[` would swallow `[Real]`.
    assert_contains "$sh_body" "[Real](golem/golem-thing.md)" \
        "a real link AFTER a malformed one on the same line is still rewritten"
    # TWO IDENTICAL LINKS ON ONE LINE MUST BOTH BE REWRITTEN. scan_links emits
    # one row per occurrence and each row replaces the first REMAINING one, so
    # they fall left to right — matching python's per-match
    # `changed.replace(group(0), …, 1)`.
    #
    # MEASURED, so the next reader does not redo it: swapping the single
    # replacement for a replace-all leaves this suite green, and that is
    # CORRECT rather than a coverage gap — with one row emitted per occurrence
    # the two formulations produce the same string. It is an equivalent mutant,
    # not a missing assertion. What the single replacement genuinely buys is
    # termination: a naive replace-all loop that rescans its own output hangs
    # forever whenever the new target contains the old one (measured — it wedged
    # this suite past its timeout).
    assert_not_contains "$sh_body" "and again [T](golem-thing.md)" \
        "the SECOND of two identical links is rewritten too, not just the first"
    # The needle is built from the label, so an unquoted expansion would read
    # `[a*b]` as a PATTERN. Quoted, it stays the literal text.
    assert_contains "$sh_body" "[a*b](golem/golem-thing.md)" \
        "a label containing a glob metacharacter is matched literally"

    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- [Golem](index-golem.md) — bucket'
    write_concept "$root" "index-golem.md" '# Golem

- [Thing](golem-thing.md) — the claiming line'
    write_concept "$root" "golem-thing.md" '---
type: feedback
---

MOVING-CONCEPT'
    write_concept "$root" "other.md" '---
type: feedback
---

See [see [1]](golem-thing.md) for detail.
And an ordinary [Thing](golem-thing.md) link.
A bad run then a real one: [x [1]](golem-thing.md) and [Real](golem-thing.md).
Twice: [T](golem-thing.md) and again [T](golem-thing.md).
Glob label: [a*b](golem-thing.md) must stay a LITERAL needle.'

    run_moves_py apply "$root" --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "python applies cleanly"
    py_body="$(command cat "$root/other.md")"

    assert_equals "$py_body" "$sh_body" \
        "both runtimes rewrite the body file identically, byte for byte"
}

test_claimed_key_lookup_is_exact_not_a_regex() {
    local root cfg sh_index sh_index2 py_index py_index2
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable"
        return 0
    fi
    # TWO DESTINATION PATHS DIFFERING ONLY AT A DOT. The claimed map is keyed by
    # the NEW relative path; the bash writer tested membership with a BRE
    # (`grep -q "^$new_rel\t"`), where `.` matches any character — so `a.b/x.md`
    # already claimed made `axb/x.md` read as claimed too, and the second
    # concept's index line was silently dropped. Python's twin is a dict, so it
    # keyed literally and kept both.
    #
    # `dir:` rules rather than `index:`, because the two paths must differ ONLY
    # at the dot — which means the same BASENAME arriving from two different
    # source directories.
    #
    # THE ORDER IS LOAD-BEARING AND EASY TO GET BACKWARDS: the metacharacter is
    # in the PATTERN, not the subject. `grep "^a.b/x.md\t"` matches the already
    # claimed line `axb/x.md\t…`, so the PLAIN path must be claimed first and the
    # DOTTED one must be the lookup that collides with it. Reversed, `^axb/x.md`
    # is all literals against `a.b/x.md` and the bug does not fire at all —
    # measured: a first draft of this fixture survived its mutation round.
    cfg="$WORKDIR/cfg.dot.$$"
    write_taxonomy "$cfg" "dir:src1 = a.b" "dir:src2 = axb"

    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- [Bucket](index-bucket.md) — bucket'
    write_concept "$root" "index-bucket.md" '# Bucket

- [Plain](src2/x.md) — the plain-directory concept
- [Dotted](src1/x.md) — the dotted-directory concept'
    write_concept "$root" "src1/x.md" '---
type: feedback
---

DOTTED'
    write_concept "$root" "src2/x.md" '---
type: feedback
---

PLAIN'

    OKF_RC=0
    OKF_OUT="$(PATTERNS_FORCE_BASH=1 OKF_BUNDLE_ROOT="$root" \
        OKF_MIGRATE_CONFIG_DIR="$cfg" \
        OKF_PINNED_VERSION="${OKF_TEST_VERSION:-0.2}" \
        command bash "$OKF_MIGRATE_SH" apply --transform move-concept \
        --confirm --allow-dirty 2>&1)" || OKF_RC=$?
    assert_exit 0 "$OKF_RC" "bash applies cleanly"
    sh_index=""
    [ -f "$root/a.b/index.md" ] && sh_index="$(command cat "$root/a.b/index.md")"
    sh_index2=""
    [ -f "$root/axb/index.md" ] && sh_index2="$(command cat "$root/axb/index.md")"

    # BOTH concepts must be named by their own directory index, carrying their
    # OWN hook. The regex collision dropped the second claim, so `axb/index.md`
    # fell back to a generated stub with no hook while `a.b/index.md` kept its
    # real line — assert each hook lands in its own file, which a single
    # "both exist" check would not distinguish.
    assert_contains "$sh_index" "the dotted-directory concept" \
        "the dotted-path concept keeps its real index line"
    assert_contains "$sh_index2" "the plain-directory concept" \
        "...and so does the one whose path differs only at the dot"

    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "MEMORY.md" '# Memory

- [Bucket](index-bucket.md) — bucket'
    write_concept "$root" "index-bucket.md" '# Bucket

- [Plain](src2/x.md) — the plain-directory concept
- [Dotted](src1/x.md) — the dotted-directory concept'
    write_concept "$root" "src1/x.md" '---
type: feedback
---

DOTTED'
    write_concept "$root" "src2/x.md" '---
type: feedback
---

PLAIN'

    OKF_RC=0
    # shellcheck disable=SC2034  # the drivers' output global, read by siblings
    OKF_OUT="$(OKF_BUNDLE_ROOT="$root" \
        OKF_MIGRATE_CONFIG_DIR="$cfg" \
        OKF_PINNED_VERSION="${OKF_TEST_VERSION:-0.2}" \
        command python3 "$OKF_MIGRATE_PY" apply --transform move-concept \
        --confirm --allow-dirty 2>&1)" || OKF_RC=$?
    assert_exit 0 "$OKF_RC" "python applies cleanly"
    py_index=""
    [ -f "$root/a.b/index.md" ] && py_index="$(command cat "$root/a.b/index.md")"
    py_index2=""
    [ -f "$root/axb/index.md" ] && py_index2="$(command cat "$root/axb/index.md")"

    assert_equals "$py_index" "$sh_index" \
        "both runtimes generate the dotted directory index identically"
    assert_equals "$py_index2" "$sh_index2" \
        "...and the plain one too"
}
