# shellcheck shell=bash
# check-okf-conformance — the whole-bundle graph and health pass (#669).
#
# Fragment of tests/validate-okf-detectors.sh. Sourced, not executed.
#
# graph_bundle, the healthy baseline these perturb, is in
# tests/lib/okf-detectors-sandbox.sh because 40-config.sh uses it too.

# ============================================================================
# SLICE B (#669) — the whole-bundle graph + health pass.
#
# These categories are properties of the BUNDLE AS A GRAPH, which no per-file
# rule in 10-conformance.sh can decide. Every one is a FINDING AT EXIT 0, exactly like the
# conformance categories: §11 forbids rejecting a bundle for broken links or a
# missing index, and a health observation is further still from a rejection.
# ============================================================================

test_memory_orphan() {
    local b list

    # A concept no index names. THE central slice-B category: the file is
    # written, conformant, and unrecallable.
    b="$(graph_bundle)"
    command printf -- '---\ntype: reference\n---\n\nNobody points here.\n' >"$b/lonely.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-orphan "Concept is named by no index" \
        "okf: a concept no index names is an orphan"
    # ...and the INDEXED sibling in the same bundle is NOT reported. Without
    # this the fixture would pass on a detector that flags every concept.
    assert_not_contains "$(emit_rows sh "$list" memory-orphan)" "kept.md" \
        "okf: an indexed concept is not an orphan (bash)"

    # §11: a bundle with NO index at all has no orphans. A bundle that does not
    # route through indexes is conformant, and reporting every concept in it is
    # the "fires on everything" failure.
    b="$(fresh_bundle)"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/solo.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-orphan "okf: no index in the bundle means no orphans"

    # A PLAIN-LIST INDEX WORKS TOO, not only a linked one. index_targets() falls
    # back to a bare `some-file.md` mention on any line carrying no markdown
    # link, and that fallback (python's _BARE_MD_RE with its negative
    # lookbehind, mirrored by the awk `n == 0` branch and its `pre ~` exclusion)
    # was reachable by no fixture in either runtime — the same untested-mirror
    # shape that produced this PR's two parity defects.
    b="$(fresh_bundle)"
    command printf -- '# Index\n\nplain-listed.md\n\n* [Linked](linked.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/plain-listed.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/linked.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/unlisted.md"
    list="$(list_bundle "$b")"
    assert_not_contains "$(emit_rows sh "$list" memory-orphan)" "plain-listed.md" \
        "okf: a bare-mention index line names its concept (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_not_contains "$(emit_rows py "$list" memory-orphan)" "plain-listed.md" \
            "okf: a bare-mention index line names its concept (python)"
    fi
    # Teeth: the genuinely unlisted concept in the SAME bundle still fires, so
    # this cannot pass by orphan detection going silent.
    assert_fires "$list" memory-orphan "unlisted.md" \
        "okf: ...and an unmentioned concept in the same bundle is still an orphan"

    # TWO BUNDLES IN ONE FILE LIST. The pass runs once per DISTINCT bundle
    # directory found in the list, and each concept is judged against ITS OWN
    # index — a monorepo shape, and the branch that separates "collect the
    # bundle dirs" from "resolve one root". Without it, a scanner that kept only
    # the first (or last) directory would look correct on every single-bundle
    # fixture above.
    local b2 both
    b="$(fresh_bundle)"
    b2="$(fresh_bundle)"
    command printf -- '# Index\n\n* [A](a.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/a.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/orphan1.md"
    command printf -- '# Index\n\n* [B](b.md) - x\n' >"$b2/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b2/b.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b2/orphan2.md"
    both="$(make_list "$b/../../../mb.txt" \
        "$b/MEMORY.md" "$b/a.md" "$b/orphan1.md" \
        "$b2/MEMORY.md" "$b2/b.md" "$b2/orphan2.md")"
    # Each bundle's own orphan is reported...
    assert_fires "$both" memory-orphan "orphan1.md" \
        "okf: the first bundle's orphan is found when two bundles share a file list"
    assert_fires "$both" memory-orphan "orphan2.md" \
        "okf: the second bundle's orphan is found too (the pass runs per bundle dir)"
    # ...and neither bundle's INDEXED concept is orphaned by the other's index,
    # which is what a single-root implementation would get wrong.
    assert_not_contains "$(emit_rows sh "$both" memory-orphan)" "/a.md" \
        "okf: a concept indexed in its own bundle is not orphaned by the other's index (bash)"

    # A DANGLING WIKI-LINK IS NOT A FINDING (#669 AC). OKF tolerates a link to
    # knowledge not yet written; this repo's own MEMORY.md tells authors to link
    # liberally to names that do not exist yet. Distinct from a dangling INDEX
    # line, which IS flagged (below).
    # OVERWRITE the indexed concept rather than appending: `>>` would have left
    # a second frontmatter block inside the body, making this an unparseable-
    # frontmatter fixture instead of a wiki-link one.
    b="$(graph_bundle)"
    command printf -- '---\ntype: reference\n---\n\nSee [[not-yet-written]].\n' >"$b/kept.md"
    list="$(make_list "$b/../../../wl" "$b/kept.md")"
    assert_no_rows "$list" "okf: a dangling [[wiki-link]] is tolerated, not flagged"
}

test_memory_dangling_index() {
    local b list

    # An index line promising a file that is not there.
    b="$(graph_bundle)"
    command printf -- '* [Ghost](ghost.md) - never written\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-dangling-index "ghost.md" \
        "okf: an index line naming an absent file fires"

    # An index naming ANOTHER INDEX is ordinary structure, not a dangling
    # pointer — a root index listing its sub-indexes is the documented shape.
    b="$(graph_bundle)"
    command printf -- '* [Sub](index-extra.md)\n' >>"$b/MEMORY.md"
    command printf -- '# Extra\n\n* [Kept](kept.md) - a thing\n' >"$b/index-extra.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-dangling-index \
        "okf: an index naming a sibling index is not dangling"

    # A FORM FEED IS NOT A LINE BREAK in a sub-index either (#1726). Python read
    # sub-indexes with splitlines() and reported line 3 where bash said 2, so
    # the LINE column is asserted per runtime, not only the category.
    b="$(graph_bundle)"
    command mkdir -p "$b/sub"
    command printf -- 'a\fb\n- [Gone](gone.md)\n' >"$b/sub/index.md"
    list="$(list_bundle "$b")"
    assert_equals "2" "$(emit_rows sh "$list" memory-dangling-index | command cut -f2)" \
        "okf: a sub-index line number counts newlines only (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_equals "2" "$(emit_rows py "$list" memory-dangling-index | command cut -f2)" \
            "okf: a sub-index line number counts newlines only (python)"
    fi
}

# §8 SUB-INDEX ROUTING (#934). The graph used to enumerate the ROOT LEVEL ONLY
# and key every target by BASENAME, so a root line naming `sub/index.md`
# collapsed to `index.md` — not a root-level concept — and every correctly
# nested bundle reported a dangling pointer. okf-migrate's move-concept
# transform produces exactly that shape, which is what forced the extension.
#
# The three claims that matter, and the third is the one that keeps this from
# being a blanket loosening: a directory WITHOUT an index.md is not judged at
# all, so a repo keeping unrelated markdown beside its bundle is not flooded.
test_subdirectory_index_routing() {
    local b list
    b="$(fresh_bundle)"
    command mkdir -p "$b/golem" "$b/loose"
    command printf -- '# Index\n\n* [Golem](golem/index.md) - bucket\n* [Root](root-concept.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/root-concept.md"
    command printf -- '# Golem\n\n* [Nested](nested.md) - x\n' >"$b/golem/index.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/golem/nested.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/golem/unlisted.md"
    # A directory that never adopted an index.md — §8 makes the directory index
    # the routing mechanism, so there is nothing here to judge against.
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/loose/stray.md"
    list="$(list_bundle "$b")"

    # (1) A root line naming a PRESENT sub-index is structure, not a dangling
    # pointer — the regression this extension fixes.
    assert_not_contains "$(emit_rows sh "$list" memory-dangling-index)" "index.md" \
        "okf: a root line naming a present sub-index is not dangling (bash)"
    # (2) The sub-index routes its OWN directory: a concept it names is not an
    # orphan, and one it omits IS. Both halves, or the row could pass by the
    # whole directory going unexamined.
    assert_not_contains "$(emit_rows sh "$list" memory-orphan)" "nested.md" \
        "okf: a concept its directory index names is not an orphan (bash)"
    assert_fires "$list" memory-orphan "unlisted.md" \
        "okf: ...and one that directory index omits IS an orphan"
    # (3) A directory with NO index.md is skipped entirely. Without this the
    # extension would report every stray markdown file in any repo that keeps
    # some beside its bundle — the "fires on everything" shape §11 forbids.
    assert_not_contains "$(emit_rows sh "$list" memory-orphan)" "stray.md" \
        "okf: a directory with no index.md is not judged (bash)"

    if [ "$HAVE_PY" -eq 1 ]; then
        assert_not_contains "$(emit_rows py "$list" memory-dangling-index)" "index.md" \
            "okf: a root line naming a present sub-index is not dangling (python)"
        assert_not_contains "$(emit_rows py "$list" memory-orphan)" "nested.md" \
            "okf: a concept its directory index names is not an orphan (python)"
        assert_not_contains "$(emit_rows py "$list" memory-orphan)" "stray.md" \
            "okf: a directory with no index.md is not judged (python)"
    fi

    # A SYMLINKED SUBDIRECTORY IS NEVER DESCENDED — a safety boundary, not
    # tidiness, and the same line okf-migrate's collect_bundle draws on the write
    # side: this toolset runs against SOMEONE ELSE'"'"'S bundle. Both `os.path.isdir`
    # (python) and the `*/` glob (bash) FOLLOW a symlink, so `evil -> /elsewhere`
    # was descended and its files reported under the bundle'"'"'s own name.
    # Measured in BOTH runtimes before fixing.
    b="$(fresh_bundle)"
    command mkdir -p "$WORKDIR/outside.$$"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$WORKDIR/outside.$$/leaked-name.md"
    command printf -- '# evil\n\n* [Nope](nope.md) - x\n' >"$WORKDIR/outside.$$/index.md"
    command printf -- '# Index\n\n* [Evil](evil/index.md) - bucket\n' >"$b/MEMORY.md"
    command ln -s "$WORKDIR/outside.$$" "$b/evil"
    list="$(list_bundle "$b")"
    assert_not_contains "$(emit_rows sh "$list" memory-orphan)" "leaked-name.md" \
        "okf: a symlinked subdirectory is never descended (bash)"
    assert_not_contains "$(emit_rows sh "$list" memory-dangling-index)" "nope.md" \
        "okf: ...and its index is never read (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_not_contains "$(emit_rows py "$list" memory-orphan)" "leaked-name.md" \
            "okf: a symlinked subdirectory is never descended (python)"
    fi

    # THE ROOT LEVEL NEEDS THE SAME GUARD, and this case exists because the
    # first fix guarded only the level the finding NAMED (subdirectories). Both
    # `os.path.isfile` and `[ -f ]` follow a symlink, so a root-level
    # `leaked.md -> /outside/x.md` was admitted as a concept and READ — and the
    # health checks echo a memory's own stale_check into their evidence, so
    # off-root CONTENT was disclosed in the report. Measured in both runtimes.
    b="$(fresh_bundle)"
    command mkdir -p "$WORKDIR/offroot.$$"
    command printf -- '---\ntype: reference\nstale_after: 2020-01-01\nstale_check: OFFROOT-SENTINEL\n---\n\nBody.\n' \
        >"$WORKDIR/offroot.$$/secret.md"
    command printf -- '# Index\n\n* [Leaked](leaked.md) - x\n* [Kept](kept.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    command ln -s "$WORKDIR/offroot.$$/secret.md" "$b/leaked.md"
    list="$(list_bundle "$b")"
    assert_not_contains "$(emit_rows sh "$list" memory-stale)" "OFFROOT-SENTINEL" \
        "okf: a ROOT-LEVEL symlinked concept is never read (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_not_contains "$(emit_rows py "$list" memory-stale)" "OFFROOT-SENTINEL" \
            "okf: a ROOT-LEVEL symlinked concept is never read (python)"
    fi
    # TEETH, so this cannot pass by the whole pass having gone silent: a REAL
    # root-level concept carrying the same expired frontmatter DOES produce its
    # stale row. `kept.md` is named by the index, so orphan is the wrong
    # property to assert here — staleness is the one the symlink case suppresses.
    command printf -- '---\ntype: reference\nstale_after: 2020-01-01\nstale_check: INBUNDLE-SENTINEL\n---\n\nBody.\n' \
        >"$b/kept.md"
    list="$(list_bundle "$b")"
    assert_contains "$(emit_rows sh "$list" memory-stale)" "INBUNDLE-SENTINEL" \
        "okf: ...while a REAL root-level concept is still read and judged"

    # A SYMLINKED SUB-INDEX reads as ABSENT, not present. The walk skips it, so
    # counting it present would leave its directory silently unchecked while no
    # dangling row fired either — the gap reading as a clean pass.
    b="$(fresh_bundle)"
    command mkdir -p "$WORKDIR/offidx.$$" "$b/fake"
    command printf -- '# x\n' >"$WORKDIR/offidx.$$/index.md"
    command printf -- '# Index\n\n* [Fake](fake/index.md) - bucket\n' >"$b/MEMORY.md"
    command ln -s "$WORKDIR/offidx.$$/index.md" "$b/fake/index.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/fake/c.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-dangling-index "fake/index.md" \
        "okf: a SYMLINKED sub-index reads as absent, never silently present"

    # A root line naming an ABSENT sub-index is still dangling. Presence is what
    # the check tests, so without this the sub-index arm would be a blanket
    # exemption for anything ending in `/index.md`.
    b="$(fresh_bundle)"
    command printf -- '# Index\n\n* [Missing](gone/index.md) - bucket\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-dangling-index "gone/index.md" \
        "okf: a root line naming an ABSENT sub-index is still dangling"

    # ANY DEPTH (#1750). `a/b/index.md` was cut down to `index.md`, so a present
    # deep index was reported and a missing one was reported under the wrong name.
    # `/a/x/index.md` and `a/x/index.md` name one file here, so they give one row.
    b="$(fresh_bundle)"
    command mkdir -p "$b/a/b/c"
    command printf -- '# Deep\n' >"$b/a/b/index.md"
    command cp "$b/a/b/index.md" "$b/a/b/c/index.md"
    command printf -- '# Index\n\n* [B](a/b/index.md)\n* [C](/a/b/c/index.md)\n* [X](/a/x/index.md) [X](a/x/index.md)\n* [Y](./a/b/y/index.md)\n' >"$b/MEMORY.md"
    # A URL is no sub-index, extra slashes do not make a target absolute, and a path
    # that climbs out of the bundle is absent even when a file is there.
    command printf -- '* [U](https://x.test/s/index.md)\n* [S](//a/b/index.md)\n* [D](.//a/b/index.md)\n* [O](../%s/a/b/index.md)\n* [I](a/../a/b/index.md)\n' \
        "${b##*/}" >>"$b/MEMORY.md"
    # Nor is a file reached through a symlinked directory, even back out of it.
    command ln -s "$b/a" "$b/ln"
    command printf -- '* [L](ln/b/index.md)\n* [M](ln/../a/b/index.md)\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    local runtimes="sh" runtime expected
    [ "$HAVE_PY" -eq 0 ] || runtimes="sh py"
    expected="5:Index names a subdirectory index that does not exist: a/x/index.md
6:Index names a subdirectory index that does not exist: a/b/y/index.md
7:Index names a file that does not exist: index.md
10:Index names a subdirectory index that does not exist: ../${b##*/}/a/b/index.md
12:Index names a subdirectory index that does not exist: ln/b/index.md
13:Index names a subdirectory index that does not exist: ln/../a/b/index.md"
    for runtime in $runtimes; do
        assert_equals "$(command printf '%s\n' "$expected" | LC_ALL=C command sort)" \
            "$(emit_rows "$runtime" "$list" memory-dangling-index |
                command awk -F'\t' '{ print $2 ":" $4 }' | LC_ALL=C command sort)" \
            "okf: only a MISSING deep sub-index is dangling, under its full path ($runtime)"
    done
}

test_memory_multi_index() {
    local b list

    # One concept claimed by two DIFFERENT indexes.
    b="$(graph_bundle)"
    command printf -- '# Extra\n\n* [Kept](kept.md) - also here\n' >"$b/index-extra.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-multi-index "Concept is named by more than one index" \
        "okf: a concept in two indexes fires"
    # The evidence NAMES BOTH indexes — a row that said only "duplicated" would
    # leave the reader to find them.
    assert_fires "$list" memory-multi-index "index-extra.md" \
        "okf: the multi-index evidence names the second index"

    # One index naming the same concept TWICE is a duplicate line, not a
    # multi-index: the category is about two indexes claiming ownership, and
    # counting repeats would fire on any index that mentions a file in both a
    # heading and a list.
    b="$(graph_bundle)"
    command printf -- '* [Kept again](kept.md) - same index\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-multi-index \
        "okf: one index naming a concept twice is not a multi-index"
}

# One concept named by enough indexes that its site list outgrows a pipe buffer
# (64 KiB on Linux and macOS). A reader that stops at the first site then always
# SIGPIPEs the writer, which ended the bash scan with these rows unwritten (#1839).
test_a_long_site_list_does_not_end_the_scan() {
    local b list pad i
    # MEMORY.md sorts first (#1854), so its sub-index lookup stops early.
    b="$(graph_bundle)"
    pad="$(command printf '%0200d' 0)"
    i=100
    while [ "$i" -lt 600 ]; do
        command printf -- '* [Kept](kept.md) - x\n' >"$b/index-$i-$pad.md"
        i=$((i + 1))
    done
    command printf -- '* [Sub](gone/index.md) - x\n* [Gone](zz-gone.md) - x\n' >>"$b/MEMORY.md"
    list="$(make_list "$b/../../list.txt" "$b/MEMORY.md")"
    assert_fires "$list" memory-multi-index "MEMORY.md, index-100-" \
        "okf: a site list larger than the pipe buffer is still reported"
    assert_fires "$list" memory-dangling-index "gone/index.md" \
        "okf: the missing sub-index is reported beside a long site list"
    assert_fires "$list" memory-dangling-index "zz-gone.md" \
        "okf: a target after the long site list is still reached"
}

# A missing target named by two indexes is one row, at the FIRST index and line.
# Printing every site instead would put a newline inside the row's fields.
test_a_missing_target_in_two_indexes_is_one_row() {
    local b list runtime runtimes="sh" expected
    b="$(graph_bundle)"
    command printf -- '# Index\n\n* [Kept](kept.md) - x\n* [Sub](gone/index.md) - x\n* [Gone](zz-gone.md) - x\n' >"$b/MEMORY.md"
    command printf -- '# Extra\n\n\n\n\n\n* [Sub](gone/index.md) - x\n* [Gone](zz-gone.md) - x\n' >"$b/index-extra.md"
    list="$(list_bundle "$b")"
    [ "$HAVE_PY" -eq 0 ] || runtimes="sh py"
    expected="5:/MEMORY.md:4:Index names a subdirectory index that does not exist: gone/index.md
5:/MEMORY.md:5:Index names a file that does not exist: zz-gone.md"
    for runtime in $runtimes; do
        assert_equals "$expected" \
            "$(emit_rows "$runtime" "$list" memory-dangling-index |
                command awk -F'\t' -v root="$b" '{
                    print NF ":" substr($1, length(root) + 1) ":" $2 ":" $4 }' | command sort)" \
            "okf: a missing target in two indexes is one row, at its first site ($runtime)"
    done
}

# index_order_rows RUNTIME LIST LOCALE — "<file>: <evidence>" of each index row.
index_order_rows() (
    export LC_ALL="$3"
    {
        emit_rows "$1" "$2" memory-dangling-index
        emit_rows "$1" "$2" memory-multi-index
    } | command awk -F'\t' '{ sub(/.*\//, "", $1); print $1 ": " $4 }'
)

# The first index is the first in C order under any locale (#1854). en_US puts
# index-a.md before index-B.md, and both before MEMORY.md.
test_the_first_index_does_not_follow_the_locale() {
    local b list runtime runtimes="sh" loc name other="" expected
    b="$(graph_bundle)"
    for name in MEMORY.md index-B.md index-a.md; do
        command printf -- '# Index\n\n* [Kept](kept.md) - x\n* [Gone](gone.md) - x\n' >"$b/$name"
    done
    list="$(list_bundle "$b")"
    [ "$HAVE_PY" -eq 0 ] || runtimes="sh py"
    expected="MEMORY.md: Index names a file that does not exist: gone.md
kept.md: Concept is named by more than one index: MEMORY.md, index-B.md, index-a.md"

    for loc in $(locale -a 2>/dev/null); do
        case "$loc" in en_US.utf8 | en_US.UTF-8) other="$loc" ;; esac
    done
    for loc in C $other; do
        for runtime in $runtimes; do
            assert_equals "$expected" "$(index_order_rows "$runtime" "$list" "$loc")" \
                "okf: index files are read in C order under $loc ($runtime)"
        done
    done

    # Without a locale that reorders these names, the cases above prove nothing.
    if [ -z "$other" ]; then
        skip_test "no en_US UTF-8 locale: index order checked under C only"
    elif [ "$(
        LC_ALL="$other"
        cd "$b" && echo *.md
    )" = "$(
        LC_ALL=C
        cd "$b" && echo *.md
    )" ]; then
        skip_test "$other sorts these names as C does: index order not really tested"
    fi
}

test_memory_stale() {
    local b list

    # THE DATE IS INJECTED, NEVER READ FROM THE CLOCK (#669 AC). The SAME
    # fixture is driven from both sides of its own stale_after, so the case
    # cannot rot into a false pass when the real date rolls past it — which is
    # exactly how a staleness test quietly stops testing anything.
    b="$(graph_bundle)"
    # The stale_check text is kept SHORT on purpose: evidence is capped at 80
    # CHARACTERS, and a longer quote is truncated mid-word, so an assertion on
    # the full sentence would fail for the cap rather than for the behavior.
    command printf -- '---\ntype: reference\nstale_after: 2026-06-30\nstale_check: "re-derive it"\n---\n\nBody.\n' >"$b/dated.md"
    command printf -- '* [Dated](dated.md) - a thing\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"

    OKF_TODAY=2026-09-05 assert_fires "$list" memory-stale "past its stale_after" \
        "okf: a past stale_after fires when today is after it"
    # THE FINDING QUOTES THE MEMORY'S OWN stale_check (#669 AC) — that field
    # names the sentence to re-verify, which beats "may be out of date".
    OKF_TODAY=2026-09-05 assert_fires "$list" memory-stale "re-derive it" \
        "okf: the stale finding quotes the memory's own stale_check"
    # The SAME fixture, before the date: silent. This is the arm that proves the
    # date is genuinely injected rather than incidental.
    OKF_TODAY=2026-01-01 assert_silent "$list" memory-stale \
        "okf: the same fixture is silent when today precedes stale_after"

    # `status: deprecated` is stale regardless of any date.
    b="$(graph_bundle)"
    command printf -- '---\ntype: reference\nmetadata:\n  status: deprecated\n---\n\nBody.\n' >"$b/old.md"
    command printf -- '* [Old](old.md) - a thing\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    OKF_TODAY=2026-01-01 assert_fires "$list" memory-stale "status: deprecated" \
        "okf: status deprecated is stale under a nested metadata block"
}

test_memory_missing_why() {
    local b list

    # A configured type whose required body sections are absent.
    b="$(graph_bundle)"
    command printf -- '---\ntype: feedback\n---\n\nGuidance with no why.\n' >"$b/fb.md"
    command printf -- '* [FB](fb.md) - a thing\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-missing-why "**Why:**" \
        "okf: a feedback memory with no Why section fires"

    # The same type WITH both sections is silent — the arm that stops this
    # passing on a detector that fires for every configured type.
    b="$(graph_bundle)"
    command printf -- '---\ntype: feedback\n---\n\n**Why:** because.\n\n**How to apply:** like so.\n' >"$b/fb.md"
    command printf -- '* [FB](fb.md) - a thing\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-missing-why \
        "okf: a feedback memory carrying both sections is silent"

    # AN UNCONFIGURED TYPE HAS NO REQUIREMENT — the portability default, and a
    # §4.1 obligation: types are not registered centrally and consumers must
    # tolerate unfamiliar ones, so requiring sections of a type nobody
    # configured would invent a rule the spec forbids.
    b="$(graph_bundle)"
    command printf -- '---\ntype: wholly-unfamiliar\n---\n\nNo sections at all.\n' >"$b/x.md"
    command printf -- '* [X](x.md) - a thing\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-missing-why \
        "okf: an unconfigured type carries no body requirement"

    # HEALTH IS CHECKED AT EVERY DEPTH, not only at the bundle root.
    #
    # The graph half of this pass learned to walk subdirectories (§8 routing)
    # while the health half kept iterating the root's concepts only — so a
    # concept STOPPED being health-checked the moment it was filed into a
    # directory, which is exactly what okf-migrate's move-concept does to a
    # whole bundle. Measured on this repo's own 260-file bundle with a mirror
    # taxonomy: 80 known memory-missing-why rows became 1, at exit 0. A
    # migration that silences 79 real findings while reporting success would
    # read as the migration having FIXED them.
    #
    # The nested concept is IDENTICAL in body to the root one above, so the
    # only thing under test is its depth.
    b="$(graph_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '---\ntype: feedback\n---\n\nGuidance with no why.\n' >"$b/sub/nested.md"
    command printf -- '# sub\n\n* [Nested](nested.md) - a thing\n' >"$b/sub/index.md"
    command printf -- '* [Sub](sub/index.md) - a bucket\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-missing-why "**Why:**" \
        "okf: a NESTED memory with no Why section fires too"

    # ...and staleness, the other health rule in the same loop, reaches nested
    # concepts as well — asserted separately because one could be fixed without
    # the other.
    b="$(graph_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '---\ntype: user\nstale_after: 2020-01-01\nstale_check: "re-derive the pin"\n---\n\nBody.\n' >"$b/sub/old.md"
    command printf -- '# sub\n\n* [Old](old.md) - a thing\n' >"$b/sub/index.md"
    command printf -- '* [Sub](sub/index.md) - a bucket\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-stale "re-derive the pin" \
        "okf: a NESTED memory past its stale_after fires too"

    # A DIRECTORY WITH NO index.md STAYS UNJUDGED, health included. The walk
    # skips it entirely — a directory that has not adopted §8 routing has no
    # claim to be checked against, and this is the boundary that keeps the pass
    # off every repo keeping unrelated markdown beside its bundle.
    b="$(graph_bundle)"
    command mkdir -p "$b/loose"
    command printf -- '---\ntype: feedback\n---\n\nGuidance with no why.\n' >"$b/loose/stray.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-missing-why \
        "okf: a directory with no index.md is not health-checked"
}

# ============================================================================
# EVERY DEPTH (#1761). Only first-level directories were walked, so a concept in
# `a/b/` got no graph or health check at all and a broken bundle read as clean.
test_every_directory_depth_is_walked() {
    local b list runtime runtimes="sh" typed='---\ntype: user\n---\n\nBody.\n'
    [ "$HAVE_PY" -eq 0 ] || runtimes="sh py"
    b="$(fresh_bundle)"
    # x/ and x/y/ have no index.md, so neither is judged. x/y/z/ below them is.
    command mkdir -p "$b/a/b/c d" "$b/x/y/z" "$b/a/.hidden" "$WORKDIR/deep-out.$$"
    command printf -- '# Index\n' >"$b/MEMORY.md"
    command printf -- '# D\n' | command tee "$b/a/index.md" "$b/a/b/c d/index.md" \
        "$b/x/y/z/index.md" "$b/a/.hidden/index.md" "$WORKDIR/deep-out.$$/index.md" >/dev/null
    command printf -- '# B\n\n* [Lost](lost.md)\n* [Old](old.md)\n* [Why](why.md)\n' >"$b/a/b/index.md"
    command printf -- "$typed" | command tee "$b/a/one.md" "$b/a/b/two.md" \
        "$b/a/b/c d/three.md" "$b/x/skip.md" "$b/x/y/skip.md" "$b/x/y/z/four.md" \
        "$b/a/.hidden/h.md" "$WORKDIR/deep-out.$$/leak.md" >/dev/null
    command printf -- '---\ntype: user\nstale_after: 2020-01-01\nstale_check: the pin\n---\n\nBody.\n' >"$b/a/b/old.md"
    command printf -- '---\ntype: feedback\n---\n\n**Why:** x\n' >"$b/a/b/why.md"
    # A symlinked directory below the first level is not followed either.
    command ln -s "$WORKDIR/deep-out.$$" "$b/a/b/ln"
    list="$(list_bundle "$b")"
    for runtime in $runtimes; do
        assert_equals "a/b/c d/three.md:1:Concept is named by no index
a/b/index.md:3:Index names a file that does not exist: lost.md
a/b/old.md:1:Memory is past its stale_after date (2020-01-01): the pin
a/b/two.md:1:Concept is named by no index
a/b/why.md:1:Body is missing a section required for this type: **How to apply:**
a/one.md:1:Concept is named by no index
x/y/z/four.md:1:Concept is named by no index" \
            "$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" run_impl "$runtime" "$list" |
                command awk -F'\t' -v root="$b/" '$3 ~ /^memory-/ {
                    print substr($1, length(root) + 1) ":" $2 ":" $4 }' | LC_ALL=C command sort)" \
            "okf: every directory depth is walked, and only judged with an index.md ($runtime)"
    done
}

# A SUBDIRECTORY'S INDEX NAMING A MISSING SUB-INDEX (#1764). Its targets were cut to
# `index.md` and skipped, so only the root index could report one.
test_a_subdirectory_index_reports_a_missing_sub_index() {
    local b list runtime runtimes="sh"
    [ "$HAVE_PY" -eq 0 ] || runtimes="sh py"
    b="$(fresh_bundle)"
    command mkdir -p "$b/a/b"
    command printf -- '* [A](a/index.md)\n' >"$b/index.md"
    # Line 3 holds only targets that exist. On line 4 each target would exist if it
    # were resolved from the other place: the bundle root, or this directory.
    command printf -- '* [B](b/index.md) [G](gone/index.md)\n* [G](./gone/index.md)\n* [T](../index.md) [B](/a/b/index.md) [S](index.md)\n* [R](/b/index.md) [D](a/b/index.md)\n* [O](../../%s/a/b/index.md) [L](ln/index.md)\n* [U](https://x.test/s/index.md)\n' \
        "${b##*/}" >"$b/a/index.md"
    command printf -- '* [C](../c/index.md)\n* [A](../index.md)\n' >"$b/a/b/index.md"
    command ln -s "$b/a/b" "$b/a/ln"
    list="$(list_bundle "$b")"
    for runtime in $runtimes; do
        assert_equals "$(command printf '%s\n' "a/b/index.md:1:../c/index.md" \
            "a/index.md:1:gone/index.md" "a/index.md:4:/b/index.md" "a/index.md:4:a/b/index.md" \
            "a/index.md:5:../../${b##*/}/a/b/index.md" "a/index.md:5:ln/index.md" |
            command sed 's/:\([^:]*\)$/:Index names a subdirectory index that does not exist: \1/' |
            LC_ALL=C command sort)" \
            "$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" run_impl "$runtime" "$list" |
                command awk -F'\t' -v root="$b/" '$3 ~ /^memory-/ {
                    print substr($1, length(root) + 1) ":" $2 ":" $4 }' | LC_ALL=C command sort)" \
            "okf: a subdirectory index's missing sub-index is reported, at any depth ($runtime)"
    done
}

# A NAME HOLDING A NEWLINE NEVER LEADS OUT OF THE BUNDLE. The bash twin keeps its lists
# one name per line, so `x<newline>..` read the bundle's parent, and the second half
# of a file name could reach a symlink the walk had skipped.
test_a_name_holding_a_newline_stays_in_the_bundle() {
    local b out list runtime runtimes="sh" nl=$'\n'
    [ "$HAVE_PY" -eq 0 ] || runtimes="sh py"
    b="$(fresh_bundle)"
    out="${b%/*}"
    command mkdir -p "$out/away" "$b/x$nl../away" "$b/y$nl.." "$b/sub"
    command printf -- '# I\n' | command tee "$out/index.md" "$out/away/index.md" \
        "$b/MEMORY.md" "$b/sub/index.md" >/dev/null
    command printf -- '---\ntype: user\nstatus: deprecated\nstale_check: LEAK\n---\n\nBody.\n' |
        command tee "$out/leak.md" "$out/away/leak.md" "$b/x${nl}ln.md" "$b/sub/x${nl}ln.md" >/dev/null
    command ln -s "$out/leak.md" "$b/ln.md"
    command ln -s "$out/leak.md" "$b/sub/ln.md"
    # The control: a row for this file proves that the pass ran.
    command printf -- '---\ntype: user\n---\n\nBody.\n' >"$b/sub/kept.md"
    list="$WORKDIR/newline-list.$$"
    command printf '%s\n' "$b/MEMORY.md" "$b/sub/index.md" "$b/sub/kept.md" >"$list"
    for runtime in $runtimes; do
        assert_equals "$b/sub/kept.md:Concept is named by no index" \
            "$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" run_impl "$runtime" "$list" |
                command awk -F'\t' '$3 ~ /^memory-/ { print $1 ":" $4 }')" \
            "okf: a name holding a newline is skipped, never followed ($runtime)"
    done
}

# A TAB NEVER ADDS A COLUMN. A target such as `go<TAB>ne/index.md` moved the certainty
# to a sixth field, and the bash twin read `ne/index.md` as the line number.
test_a_tab_never_adds_a_column() {
    local b list runtime runtimes="sh" t=$'\t'
    [ "$HAVE_PY" -eq 0 ] || runtimes="sh py"
    b="$(fresh_bundle)"
    command mkdir -p "$b/a" "$b/d${t}x"
    command printf -- '* [A](a/index.md)\n* [G](go\tne/index.md) [H](mis\tsing.md)\n' >"$b/MEMORY.md"
    command printf -- '* [G](go\tHIGH/index.md) [H](mis\tsing.md)\n* [K](gone.md)\n' >"$b/a/index.md"
    command printf -- '# D\n' >"$b/d${t}x/index.md"
    command printf -- '---\ntype: user\n---\n\nBody.\n' |
        command tee "$b/r${t}s.md" "$b/a/r${t}s.md" "$b/d${t}x/c.md" >/dev/null
    command printf -- '---\ntype: user\nstale_after: 2020-01-01\nstale_check: one\ttwo\n---\n\nBody.\n' >"$b/a/old.md"
    list="$WORKDIR/tab-list.$$"
    command printf '%s\n' "$b/MEMORY.md" "$b/a/index.md" "$b/a/old.md" >"$list"
    for runtime in $runtimes; do
        assert_equals "5:a/index.md:2:Index names a file that does not exist: gone.md
5:a/old.md:1:Concept is named by no index
5:a/old.md:1:Memory is past its stale_after date (2020-01-01): one two" \
            "$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" run_impl "$runtime" "$list" |
                command awk -F'\t' -v root="$b/" '/\tmemory-/ {
                    print NF ":" substr($1, length(root) + 1) ":" $2 ":" $4 }' | LC_ALL=C command sort)" \
            "okf: every row has five columns, whatever holds a tab ($runtime)"
    done
}
