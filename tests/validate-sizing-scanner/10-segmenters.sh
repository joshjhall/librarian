# shellcheck shell=bash
# Review-lens sizing scanner: the language segmenters reach this lens (#1630).
#
# Sourced, not executed: dispatched by tests/validate-sizing-scanner.sh, which
# sources tests/lib/sizing-scanner-sandbox.sh (run_scan and friends) first.

# --- #728: Swift is modeled in the REVIEW lens too ---------------------------
# The audit lens has its own coverage (validate-decomposition-detectors.sh); this
# is the other half of "modeled in BOTH lenses". Before #728, lang_of() returned
# "" for a .swift path here as well, so a Swift file was sized with no comment
# model, no test exclusion, and no segmenter.
#
# The threshold assertion uses the SAME between-the-pairs gap trick as
# test_per_language_thresholds_differ (entry point): 600 production LOC is over Swift's
# decided 400 warning and under the shell 700, so a gutted per_language table
# (Swift falling through to the 500/800 default, or to no entry at all) changes
# the verdict. A fixture over every pair would pass with the entry deleted.
test_swift_is_modeled_in_the_review_lens() {
    # TWO name families, not one: a single family spanning the whole file has no
    # low-coupling seam to cut and declines, which would leave the split-shape
    # assertion below with no seam row to attach to.
    local sw="$WORKDIR/mid.swift" list="$WORKDIR/swift-list.txt" out i
    : >"$sw"
    i=0
    while [ "$i" -lt 100 ]; do
        command printf 'public struct UserThing%d {\n    let a: Int\n}\n' "$i" >>"$sw"
        i=$((i + 1))
    done
    i=0
    while [ "$i" -lt 100 ]; do
        command printf 'public struct OrderThing%d {\n    let b: Int\n}\n' "$i" >>"$sw"
        i=$((i + 1))
    done
    command printf '%s\n' "$sw" >"$list"
    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"

    # The THRESHOLD ITSELF is asserted, not merely that a row fired. At 600 LOC
    # this file is over the default 500 pair too, so "a row appeared" passes
    # with the per_language entry deleted — which is exactly what a mutation
    # round proved: gutting the swift 400/700 pair SURVIVED an earlier draft of
    # this test. The rendered "(>400 warning)" is the only observable that
    # distinguishes the decided pair from the fallthrough.
    assert_contains "$out" "(>400 warning)" \
        "swift uses its DECIDED 400 warning, not the 500 default (#728)"
    assert_contains "$out" "mid.swift" "a 600-LOC Swift file is over its decided 400 warning (#728)"
    assert_contains "$out" "200 top-level units" "the review lens segments Swift, not just sizes it (#728)"

    # The HIGH half of the pair needs its own fixture: 600 LOC is under both
    # 700 (swift) and 800 (default), so nothing above can see a mutated high
    # value. 750 sits between them.
    local swhi="$WORKDIR/high.swift" hilist="$WORKDIR/swift-high.txt"
    : >"$swhi"
    i=0
    while [ "$i" -lt 250 ]; do
        command printf 'public struct HighThing%d {\n    let a: Int\n}\n' "$i" >>"$swhi"
        i=$((i + 1))
    done
    command printf '%s\n' "$swhi" >"$hilist"
    run_scan "$hilist"
    assert_parity
    assert_contains "$SCAN_OUT" "(>700 high)" \
        "swift uses its DECIDED 700 high, not the 800 default (#728)"

    # The shape row is gated on a GROWTH signal (`crossed or material`), so it
    # needs a numstat sidecar — this lens deliberately stays quiet about how to
    # split a file the diff did not meaningfully grow. Without the sidecar the
    # run above takes the decline branch and the shape assertion would be
    # testing the wrong branch.
    local ns="$WORKDIR/ns-swift.txt"
    make_numstat "$ns" "$sw" 200
    run_scan "$list" "$ns"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "extensions in separate files" \
        "the review lens emits the Swift split shape on a grown file (#728)"

    # Comment model + both test conventions, asserted through the production
    # NUMBER — the quantity a threshold verdict actually reads. Padding keeps
    # the file over threshold so a row exists to read at all.
    local sw2="$WORKDIR/mixed.swift"
    {
        command printf '/// Doc line one.\n/// Doc line two.\n'
        command printf '@Test\nfunc swiftTestingUnit() {\n    work()\n}\n'
        command printf 'func testXCTestUnit() {\n    work()\n}\n'
        i=0
        while [ "$i" -lt 200 ]; do
            command printf 'public struct PadThing%d {\n    let a: Int\n}\n' "$i"
            i=$((i + 1))
        done
    } >"$sw2"
    command printf '%s\n' "$sw2" >"$list"
    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"

    # 609 total - 2 comment - 6 test-excluded = 601 production.
    assert_contains "$out" "601 production LOC" \
        "swift: /// doc comments and both test conventions leave 601 production LOC (#728)"
    assert_contains "$out" "2 comment" "swift: the two /// lines count as comments (#728)"
    assert_contains "$out" "6 test-excluded" \
        "swift: both test conventions are excluded in the review lens (#728)"
}

# --- #727: the Rust/Go segmenter fixes reach the REVIEW lens too -------------
# The audit lens has thorough coverage in validate-decomposition-detectors.sh,
# but every one of those cases drives patterns.{py,sh}. sizing.{py,sh} carry the
# same logic through the shared regions — and validate-shared-scanner-sync.sh
# proves the TEXT is identical, not that this lens's own scan_file() consumes
# the new unit counts correctly ([[parity-gate-hides-shared-defect]]: three
# copies wrong the same way compare equal). Same gap the Swift case above closes
# for #728, and the split-verify cases close for that tool.
#
# Every assertion keys on a NUMBER the pre-#727 code could not produce.
test_rust_go_segmenters_reach_the_review_lens() {
    local rs="$WORKDIR/impls.rs" go="$WORKDIR/methods.go"
    local list="$WORKDIR/rsgo-list.txt" out i

    # 150 impl blocks on one type: 600 production LOC, over the Rust 400 warning.
    # Pre-#727 the `impl Trait for` arm captured the TRAIT, so these scattered
    # across 150 families instead of clustering into one.
    : >"$rs"
    i=0
    while [ "$i" -lt 150 ]; do
        command printf 'impl Trait%d for Holder {\n    fn go(&self) {}\n}\n' "$i" >>"$rs"
        i=$((i + 1))
    done
    command printf '%s\n' "$rs" >"$list"
    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"
    # 150 units is only reachable if impl is segmented AND stays ONE unit each:
    # invisible would give 0, method-level segmentation would give 300.
    assert_contains "$out" "150 top-level units" \
        "rust: the review lens segments impl blocks, one unit each (#727)"
    assert_contains "$out" "(>400 warning)" \
        "rust: the review lens applies the decided Rust threshold to a segmented file"

    # 120 receiver methods on one type. Pre-#727 a method matched NOTHING — the
    # `(` fails the identifier class — so this file measured 0 units and was
    # declined as a single cohesive unit.
    # 150 methods x 3 lines + package = 451 production LOC, over the Go 400
    # warning. Sized past the threshold on purpose: under it the lens emits
    # nothing and every assertion below would compare against an empty string,
    # which passes for the wrong reason.
    : >"$go"
    command printf 'package repo\n' >>"$go"
    i=0
    while [ "$i" -lt 150 ]; do
        command printf 'func (r *Repo) Get%d(id string) string {\n\treturn id\n}\n' "$i" >>"$go"
        i=$((i + 1))
    done
    command printf '%s\n' "$go" >"$list"
    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"
    assert_contains "$out" "150 top-level units" \
        "go: the review lens sees receiver methods as units (#727)"
    assert_not_contains "$out" "single cohesive unit" \
        "go: a method-heavy file is no longer mis-declined as cohesive (#727)"

    # A MID-FILE test module must exclude only itself. Pre-#727 the region ran
    # to EOF, so everything after the module vanished from production LOC —
    # the fixture below puts 300 lines of production code AFTER it.
    local mid="$WORKDIR/midregion.rs"
    {
        command printf 'pub fn head_unit() -> u32 {\n    1\n}\n'
        command printf '#[cfg(test)]\nmod tests {\n    #[test]\n    fn t() {}\n}\n'
        i=0
        while [ "$i" -lt 150 ]; do
            command printf 'pub fn tail_%d() -> u32 {\n    %d\n}\n' "$i" "$i"
            i=$((i + 1))
        done
    } >"$mid"
    command printf '%s\n' "$mid" >"$list"
    run_scan "$list"
    assert_parity
    out="$SCAN_OUT"
    # 3 head + 450 tail = 453 production, over the Rust 400 warning; only the
    # 5-line test module is excluded. Running to EOF would leave 3 production
    # LOC — under threshold, so NO row at all, and an assertion against the
    # empty string would have to be written to catch it. Asserting the real
    # number is the stronger form.
    assert_contains "$out" "453 production LOC" \
        "rust: a mid-file test module excludes only itself in the review lens (#727)"
    assert_contains "$out" "5 test-excluded" \
        "rust: exactly the test module is excluded, not everything after it (#727)"
    assert_contains "$out" "151 top-level units" \
        "rust: production units after a mid-file test module still count (#727)"

    # A #[cfg(test)] on a `use` line marks the import, not the unit after it
    # (#1511). Pre-fix `tail_0` read as test code: 150 units, 450 LOC.
    {
        command printf '#[cfg(test)]\nuse std::fmt;\n'
        i=0
        while [ "$i" -lt 151 ]; do
            command printf 'pub fn tail_%d() -> u32 {\n    %d\n}\n' "$i" "$i"
            i=$((i + 1))
        done
    } >"$mid"
    run_scan "$list"
    assert_parity
    assert_contains "$SCAN_OUT" "455 production LOC" \
        "rust: the unit after a #[cfg(test)] use line stays production (#1511)"
    assert_contains "$SCAN_OUT" "151 top-level units" \
        "rust: the unit after a #[cfg(test)] use line still counts (#1511)"

    # Only the last 4 lines are test code: a spent marker excludes nothing, and
    # the real one is read even when it is not first on its line.
    command printf '#[cfg(test)]\nuse std::io;\nthread_local! {\n    static X: u32 = 1;\n}\n#[allow(dead_code)] #[cfg(test)]\nmod tests {\n    fn t_one() {}\n}\n' >>"$mid"
    run_scan "$list"
    assert_parity
    assert_contains "$SCAN_OUT" "460 production LOC" \
        "rust: only the marked module leaves production LOC (#1511)"

    # A marked macro block is test code; the one-line production item is not.
    {
        command printf '#[cfg(test)]\nproptest! {\n    fn p() {}\n}\ncheck!(alpha, 1);\n'
        command cat "$mid"
    } >"$mid.new"
    command mv "$mid.new" "$mid"
    run_scan "$list"
    assert_parity
    assert_contains "$SCAN_OUT" "461 production LOC" \
        "rust: a marked macro block leaves production LOC (#1511)"
}

# An item on the line that CLOSES a multi-line attribute (#1612). The sync gate
# pins fold_line() itself; this pins the lines of sizing.sh that call it. Each
# row reads the folded line in a different place. LOC and UNITS are over 150
# three-line production functions.
test_item_on_the_line_closing_an_attribute() {
    local ext fn label loc units body f list="$WORKDIR/closing-list.txt" i
    while IFS='|' read -r ext label loc units body; do
        f="$WORKDIR/closing.$ext"
        fn=func
        [ "$ext" = rs ] && fn=fn
        {
            command printf '%s head() {\n    1\n}\n%b\n' "$fn" "$body"
            i=1
            while [ "$i" -lt 150 ]; do
                command printf '%s tail_%d() {\n    %d\n}\n' "$fn" "$i" "$i"
                i=$((i + 1))
            done
        } >"$f"
        command printf '%s\n' "$f" >"$list"
        run_scan "$list"
        assert_parity
        assert_contains "$SCAN_OUT" "$loc production LOC" "$ext: $label: production LOC (#1612)"
        assert_contains "$SCAN_OUT" "$units top-level units" "$ext: $label: unit count (#1612)"
    done <<'EOF'
swift|@Test marks the item on its closing line|452|150|@Test(\n    "n"\n) func t() {\n    y()\n}
swift|@available leaves the item in production|455|151|@available(\n    iOS 17, *\n) struct Foo {\n    y()\n}
rs|cfg(test) marks the item on the closing line|450|150|#[cfg(test)] #[allow(\n    dead_code\n)] mod tests {\n    y();\n}
rs|cfg(test) above unindented arguments marks the item|450|150|#[cfg(test)]\n#[allow(\ndead_code\n)] mod tests {\n    y();\n}
rs|a wrapped cfg(test) marks its module|450|150|#[cfg(\n    test\n)] mod tests {\n    y();\n}
rs|a wrapped cfg(test) marks a macro block|450|150|#[cfg(\n    test\n)] proptest! {\n    y();\n}
rs|cfg(test) on an import marks nothing after it|456|150|#[cfg(test)] #[allow(\n    unused\n)] use std::fmt;\ncheck! {\n    y();\n}
rs|cfg(test) marks a macro block on the closing line|450|150|#[cfg(test)] #[allow(\n    unused\n)] proptest! {\n    y();\n}
rs|cfg(test) marks a macro block after a string that ends on its line|450|150|#[cfg(test)] #[doc = "a\n    b"] proptest! {\n    y();\n}
EOF
}
