# shellcheck shell=bash
# Test attributes — check-decomposition detector tests (#1679, split from
# 04-rust.sh).
#
# What a test attribute marks: the item it sits on, a compound
# `#[cfg(all(test, ..))]` (excluded like a plain one), an item on the line that
# closes the attribute, and the loud failure when the reader fragment is missing.

# A test attribute marks the ITEM it sits on. When that item is not a unit (a
# `use` line), the attribute is spent there and the next unit is production
# (#1511). Each case is a two-line-unit file whose verdict is read from TWO
# numbers, because two mechanisms had to agree: the unit count (the pending
# flag) and test-excluded (the region rule, which ran from the marker to the end
# of the next unit whatever the flag said).
#
# The "keeps" cases are the other direction: a rule that cleared the flag on
# any intervening line would pass every "clears" case and lose real test units.
test_rust_attribute_on_a_non_unit_item() {
    local d f label between units excluded
    d="$(fresh_dir)"
    f="$d/attr.rs"
    while IFS='|' read -r label units excluded between; do
        {
            command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
            command printf '%b\n' "$between"
            command printf 'mod helpers {\n    fn t_one() {}\n}\n'
        } >"$f"
        assert_fires "$(list_of "$f")" file-length "$excluded test-excluded" \
            "rust: $label: test-excluded lines (#1511)" DECOMP_LOC_WARN=1
        assert_fires "$(list_of "$f")" file-length "$units top-level units" \
            "rust: $label: production units (#1511)" DECOMP_LOC_WARN=1
    done <<'EOF'
clears on a use line|2|0|#[cfg(test)]\nuse std::fmt;
clears on a wrapped use, block excluded|2|4|#[cfg(test)]\nuse std::{\n    fmt,\n};
clears on a macro call|2|0|#[cfg(test)]\ncheck!(alpha, 1);
clears on a block macro, block excluded|2|4|#[cfg(test)]\nproptest! {\n    fn p() {}\n}
clears on a same-line block macro|2|3|#[cfg(test)] thread_local! { // x\n    static X: u32 = 1;\n}
clears on a block macro behind an attribute|2|5|#[cfg(test)]\n#[allow(dead_code)]\nproptest! {\n    fn p() {}\n}
clears on a block macro with a CRLF opener|2|4|#[cfg(test)]\nproptest! {\r\n    fn p() {}\n}
clears on a block that never closes|2|0|#[cfg(test)]\nproptest! {
clears on a same-line item|2|0|#[cfg(test)] use std::fmt;
clears on a same-line item after a string attribute|2|0|#[cfg(test)]\n#[doc = "a ] b"] use std::fmt;
clears a bare #[test] too|2|0|#[test]\ncheck!(alpha, 1);
keeps over nothing|1|4|#[cfg(test)]
keeps over a trailing comment|1|4|#[cfg(test)] // see [x] for why
keeps over a blank and comments|1|7|#[cfg(test)]\n\n/// Doc.\n// note
keeps over a block comment|1|7|#[cfg(test)]\n/* note\n * more\n*/
keeps over a CRLF blank line|1|5|#[cfg(test)]\n\r
keeps over another attribute|1|5|#[cfg(test)]\n#[allow(dead_code)]
keeps over a wrapped attribute|1|7|#[cfg(test)]\n#[allow(\n    dead_code\n)]
keeps over a bracket inside a string|1|5|#[cfg(test)]\n#[doc = "a :)]("]
re-marks after a use line|1|4|#[cfg(test)]\nuse std::fmt;\n#[cfg(test)]
EOF

    # Attribute and item on ONE line, where the item IS a unit: the module is
    # test code and the unit after it is not. Without the attribute prefix in
    # the header pattern the module is invisible and its body is production.
    while IFS='|' read -r label units excluded between; do
        command printf 'fn alpha() {}\n%b\n    fn t_one() {}\n}\nfn beta() {\n}\n' "$between" >"$f"
        assert_fires "$(list_of "$f")" file-length "$excluded test-excluded" \
            "rust: $label: test-excluded lines (#1511)" DECOMP_LOC_WARN=1
        assert_fires "$(list_of "$f")" file-length "$units top-level units" \
            "rust: $label: production units (#1511)" DECOMP_LOC_WARN=1
    done <<'EOF'
same-line test module|2|3|#[cfg(test)] mod tests {
same-line test module with visibility|2|3|#[cfg(test)] pub(crate) mod tests {
same-line second attribute|2|3|#[cfg(test)] #[allow(dead_code)] mod tests {
same-line test attribute second|2|3|#[allow(dead_code)] #[cfg(test)] mod tests {
same-line test attribute after a bracketed string|2|3|#[doc = "a ] b"] #[cfg(test)] mod tests {
test attribute second, module below|2|4|#[allow(dead_code)] #[cfg(test)]\nmod tests {
marker above a same-line attribute|2|4|#[cfg(test)]\n#[allow(dead_code)] mod tests {
same-line non-test attribute|3|0|#[doc = "a ] b"] mod helpers {
EOF

    # A `use` marker must not end the search for the real test region: the
    # second marker still excludes its module AND its own attribute line.
    command cat >"$f" <<'EOF'
#[cfg(test)]
use std::fmt;

pub fn alpha() -> u32 {
    1
}

#[cfg(test)]
mod tests {
    #[test]
    fn t_one() {}
}
EOF
    assert_fires "$(list_of "$f")" file-length "5 test-excluded" \
        "rust: a later test module is still excluded, marker included (#1511)" DECOMP_LOC_WARN=1
    assert_fires "$(list_of "$f")" file-length "1 top-level units" \
        "rust: the unit after a use marker is production (#1511)" DECOMP_LOC_WARN=1

    # Production items between a spent marker and the real test module stay
    # production, and so do those after a spent marker that no unit follows.
    command cat >"$f" <<'EOF'
pub fn alpha() -> u32 {
    1
}
#[cfg(test)]
use std::fmt;
thread_local! {
    static X: u32 = 1;
}
EOF
    assert_fires "$(list_of "$f")" file-length "0 test-excluded" \
        "rust: a spent marker with no unit after it excludes nothing (#1511)" DECOMP_LOC_WARN=1
    command printf '#[cfg(test)]\nmod tests {\n    fn t_one() {}\n}\n' >>"$f"
    assert_fires "$(list_of "$f")" file-length "4 test-excluded" \
        "rust: a spent marker does not start the region of a later module (#1511)" DECOMP_LOC_WARN=1

    # A marked block with no unit after it, then production: only the block goes.
    command printf 'fn alpha() {}\n\n#[cfg(test)]\nproptest! {\n    #[test]\n    fn p() {}\n}\nthread_local! {\n    static X: u32 = 1;\n}\n' >"$f"
    assert_fires "$(list_of "$f")" file-length "5 test-excluded" \
        "rust: a trailing marked macro block is test code, what follows is not (#1511)" DECOMP_LOC_WARN=1

    # Which marked items open a block. An unmarked block follows and NO unit
    # does, so an item misread as an opener takes that block with it.
    while IFS='|' read -r label excluded between; do
        command printf 'fn alpha() {}\n\n#[cfg(test)]\n%b\nthread_local! {\n    static X: u32 = 1;\n}\n' "$between" >"$f"
        assert_fires "$(list_of "$f")" file-length "$excluded test-excluded" \
            "rust: $label (#1511)" DECOMP_LOC_WARN=1
    done <<'EOF'
a marked block in parentheses is excluded|4|lazy!(\n    X\n);
a marked block in square brackets is excluded|4|table![\n    1,\n];
a marked block opened after a string with slashes is excluded|4|check!("//", {\n    1\n});
a marked one-line item leaves the next block alone|0|check!(alpha, 1);
a bracket ending a trailing comment opens nothing|0|use x; // see (
a bracket inside a string opens nothing|0|check!("(//");
a bracket after an escaped quote opens nothing|0|check!("\\"(//");
a bracket after an unpaired quote opens nothing|0|check!(a, "see {
a bracket in an open raw string opens nothing|0|check!(a, r#"see " {
a block after a quote character is excluded|4|check!('"', {\n    1\n});
a block after escaped characters is excluded|4|check!('\\'', "\\"", '"', {\n    1\n});
a block after a raw string ending in a backslash is excluded|4|check!(r"a\\", {\n    1\n});
a block after a hashed raw string is excluded|4|check!(r#"a " \\"#, {\n    1\n});
a block after a double-hashed raw string is excluded|4|check!(r##"a "# \\"##, {\n    1\n});
a block after a lifetime is excluded|4|check!(&'a str, '"', {\n    1\n});
a block after a non-ASCII character literal is excluded|4|check!('é','"', {\n    1\n});
a bracket in an open block comment opens nothing|0|use x; /* see (
a block before a block comment is excluded|4|check! { /* " */\n    1\n}
EOF

    # swift-testing shares the flag, so it shares the rule.
    f="$d/attr.swift"
    while IFS='|' read -r label units between; do
        command printf 'func alpha() {\n    a()\n}\n\n%b\nfunc beta() {\n    b()\n}\n' "$between" >"$f"
        assert_fires "$(list_of "$f")" file-length "$units top-level units" \
            "swift: $label (#1511)" DECOMP_LOC_WARN=1
    done <<'EOF'
clears on a non-unit declaration|2|@Test\nnonisolated func t() {}
clears on a same-line item with arguments|2|@Test(.disabled("a (b)")) nonisolated func t() {}
marks a same-line unit with arguments|2|@Test("a (b)", .tags(.x)) func t() {}
keeps over a wrapped attribute|1|@Test(arguments: [\n    1,\n])
keeps over another attribute|1|@Test("a")\n@MainActor
marks a same-line unit after another attribute|2|@MainActor @Test func t() {}
marks the next unit after an attribute with arguments|1|@available(iOS 17, *) @Test
EOF
}

# A `cfg` holds in test builds only when `test` is `cfg(test)` or a direct argument of
# `all(...)` (#1221). Each case is a file whose marked item is followed by one
# production fn, or by nothing. The unit count reads the attribute rule and
# test-excluded the region rule, which reach the pattern on separate paths.
test_rust_compound_cfg_test() {
    local d f label cfg
    d="$(fresh_dir)"
    f="$d/compound.rs"
    while IFS='|' read -r label cfg; do
        # The trailing module is excluded to EOF, its marker included.
        command printf 'fn alpha() {\n    x();\n}\n\n%b\nmod tests {\n    fn t_one() {}\n}\n' "$cfg" >"$f"
        assert_fires "$(list_of "$f")" file-length "4 test-excluded" \
            "rust: $label: a trailing module is excluded (#1221)" DECOMP_LOC_WARN=1
        assert_fires "$(list_of "$f")" file-length "1 top-level units" \
            "rust: $label: the module is not a production unit (#1221)" DECOMP_LOC_WARN=1
        # A one-line declaration is excluded with its marker, and nothing after it.
        command printf '%b mod foo;\nfn alpha() {\n    x();\n}\n' "$cfg" >"$f"
        assert_fires "$(list_of "$f")" file-length "1 test-excluded" \
            "rust: $label: a one-line mod does not exclude to EOF (#1221)" DECOMP_LOC_WARN=1
        assert_fires "$(list_of "$f")" file-length "1 top-level units" \
            "rust: $label: the unit after a one-line mod is production (#1221)" DECOMP_LOC_WARN=1
    done <<'EOF'
test first in all|#[cfg(all(test, unix))]
test last in all|#[cfg(all(unix, test))]
test between two arguments|#[cfg(all(unix, test, windows))]
test alone in all|#[cfg(all(test))]
test before a nested any|#[cfg(all(test, any(unix, windows)))]
test after three nested levels|#[cfg(all(any(all(not(a), b), c), test))]
test beside a string argument|#[cfg(all(feature = "a),(b", test))]
test beside a string with an escaped quote|#[cfg(all(feature = "a\\"),(", test))]
test after target_os|#[cfg(all(target_os = "linux", test))]
test after each prefix of test|#[cfg(all(t, te, tes, test))]
test after an argument that starts with test|#[cfg(all(test_utils, test))]
test twice in all|#[cfg(all(test, test))]
test in all with blanks inside the brackets|#[cfg( all( unix, test ) )]
test in all before another cfg|#[cfg(all(test, unix))] #[cfg(unix)]
test in all after another attribute|#[allow(dead_code)] #[cfg(all(test, unix))]
EOF

    while IFS='|' read -r label cfg; do
        command printf 'fn alpha() {\n    x();\n}\n\n%b\nmod tests {\n    fn t_one() {}\n}\n' "$cfg" >"$f"
        assert_fires "$(list_of "$f")" file-length "0 test-excluded" \
            "rust: $label: nothing is excluded (#1221)" DECOMP_LOC_WARN=1
        assert_fires "$(list_of "$f")" file-length "2 top-level units" \
            "rust: $label: the module is a production unit (#1221)" DECOMP_LOC_WARN=1
    done <<'EOF'
any(test)|#[cfg(any(test, unix))]
any(test) last|#[cfg(any(unix, test))]
not(test)|#[cfg(not(test))]
any(test) nested in all|#[cfg(all(unix, any(test, x)))]
any(test) first in all|#[cfg(all(any(x, test), unix))]
not(test) nested in all|#[cfg(all(unix, not(test)))]
all(test) nested in any|#[cfg(any(all(test, unix), x))]
a feature named test|#[cfg(all(unix, feature = "test"))]
test inside a string|#[cfg(all(unix, feature = "a, test, b"))]
an argument that starts with test|#[cfg(all(unix, test_utils))]
an argument that ends with test|#[cfg(all(unix, a_test))]
test after four nested levels, a known limit|#[cfg(all(any(all(any(not(a), b), c), d), test))]
EOF

    # A marker wrapped over lines is folded onto its closing line, then read the same.
    command printf 'fn alpha() {\n    x();\n}\n#[cfg(all(\n    test,\n    unix\n))] mod tests {\n    fn t_one() {}\n}\n' >"$f"
    assert_fires "$(list_of "$f")" file-length "6 test-excluded" \
        "rust: a wrapped compound marker excludes its module (#1221)" DECOMP_LOC_WARN=1

    # The marker marks a macro block, which only the region rule reads.
    command printf 'fn alpha() {\n    x();\n}\n#[cfg(all(test, unix))]\nproptest! {\n    fn p() {}\n}\n' >"$f"
    assert_fires "$(list_of "$f")" file-length "4 test-excluded" \
        "rust: a compound marker excludes its macro block (#1221)" DECOMP_LOC_WARN=1

    # The pattern repeats groups inside groups, so a long argument list that never
    # matches must not take exponential time.
    command printf '#[cfg(all(%sunix))]\nfn alpha() {\n}\n' "$(repeat_text 5000 'any(a, not(b)), ')" >"$f"
    assert_sized_quickly "$f" "1 top-level units" "rust: a cfg of many arguments is read (#1221)"
    # Each `test` was a place to split the list, so an unclosed one took quadratic time.
    command printf '#[cfg(all(%s\nfn alpha() {\n}\n' "$(repeat_text 20000 'test, ')" >"$f"
    assert_sized_quickly "$f" "1 top-level units" "rust: an unclosed cfg of many tests is read (#1221)"
}

# An item on the line that CLOSES a multi-line attribute (#1612), or on a later line
# (#1629). A closing line was not a unit header, so the item was absorbed into the
# unit before it and a waiting test attribute marked the next, production, unit.
# The Swift rows are in 03-swift.sh; assert_closing_line_rows() says what a row is.
test_item_on_the_line_closing_an_attribute() {
    local f lines pairs extra units
    assert_closing_line_rows <<'EOF'
rs|cfg(test) marks the item on the closing line|2|5|#[cfg(test)] #[allow(\n    dead_code\n)] fn t() {\n    y();\n}
rs|test marks the item on the closing line|2|3|#[test] #[allow(\n    dead_code\n)] fn t() {\n    y();\n}
rs|test above a wrapped attribute with unindented arguments marks the item|2|3|#[test]\n#[allow(\ndead_code\n)] fn t() {\n    y();\n}
rs|cfg(test) above a wrapped attribute with unindented arguments marks the item|2|6|#[cfg(test)]\n#[allow(\ndead_code\n)] fn t() {\n    y();\n}
rs|a wrapped cfg(test) marks its item|2|5|#[cfg(\n    test\n)] mod t {\n    y();\n}
rs|a bracket on a line of its own closes the attribute|2|6|#[cfg(test)] #[allow(\n    dead_code\n)\n] fn t() {\n    y();\n}
rs|a nested bracket does not close the attribute|2|3|#[test] #[case(\n    [1, 2]\n)] fn t() {\n    y();\n}
rs|a quoted bracket does not open or close the attribute|2|3|#[test] #[case(\n    ')', '"', '('\n)] fn t() {\n    y();\n}
rs|a raw string closes on its own hashes|2|3|#[test] #[doc = r#"a " ]\n    b"#] fn t() {\n    y();\n}
rs|a backslash does not escape the end of a raw string|2|3|#[test] #[case(\n    r"\\", 1\n)] fn t() {\n    y();\n}
rs|a comment between attributes does not hide the item|2|3|#[test] /* a */ #[allow(\n    dead_code\n)] /* b */ #[inline] fn t() {\n    y();\n}
rs|an attribute inside a wrapped string is text|2|3|#[test] #[doc = "\n#[b(\n"] fn t() {\n    y();\n}
rs|a wrapped cfg(test) with a comment left open after it is unchanged|3|0|#[cfg(\n    test\n)] /* a */ /* why\n*/\nmod t {\n    y();\n}
rs|a wrapped cfg(test) marks a macro block|2|5|#[cfg(\n    test\n)] proptest! {\n    y();\n}
rs|cfg(test) after a wrapped attribute marks its item|2|5|#[allow(\n    dead_code\n)] #[cfg(test)] mod t {\n    y();\n}
rs|a commented-out attribute does not hide the next one|2|5|/*\n#[cfg(\n*/\n#[cfg(\n    test\n)] mod t {\n    y();\n}
rs|cfg_attr is a production unit|3|0|#[cfg_attr(\n    unix,\n    inline\n)] fn t() {\n    y();\n}
rs|cfg(test) on an import marks nothing after it|2|0|#[cfg(test)] #[allow(\n    unused\n)] use std::fmt;
rs|cfg(test) on a macro block marks that block only|2|5|#[cfg(test)] #[allow(\n    unused\n)] proptest! {\n    y();\n}
rs|a wrapped attribute with its item on the next line is unchanged|2|6|#[cfg(test)] #[allow(\n    dead_code\n)]\nfn t() {\n    y();\n}
rs|test above an unindented wrapped attribute marks the item on the next line|2|3|#[test]\n#[allow(\ndead_code\n)]\nfn t() {\n    y();\n}
rs|test above a wrapped attribute closing after unindented text marks the item on the next line|2|3|#[test]\n#[allow(\ndead_code)]\nfn t() {\n    y();\n}
rs|cfg(test) above an unindented wrapped attribute marks the item on the next line|2|7|#[cfg(test)]\n#[allow(\ndead_code\n)]\nfn t() {\n    y();\n}
rs|test above an unindented wrapped attribute on an import marks nothing after it|2|0|#[test]\n#[allow(\nunused\n)]\nuse std::fmt;
rs|a CRLF wrapped cfg(test) marks its item|2|5|#[cfg(\r\n    test\r\n)] mod t {\r\n    y();\r\n}\r
EOF

    f="$(fresh_dir)/long.rs"
    # Trying a run of # from each of its positions took the bash fallback over 10 s.
    command printf '#[a(%s\nfn b() {\n}\n' "$(repeat_text 40000 '#')" >"$f"
    assert_sized_quickly "$f" "1 top-level units" "rs: a long run of # is read (#1612)"

    # So did a line of many tokens (#1636).
    command printf '#[a(%s\nfn b() {\n}\n' "$(repeat_text 200000 '()')" >"$f"
    assert_sized_quickly "$f" "1 top-level units" "rs: a line of many tokens is read (#1636)"

    # An attribute that never closes, over many lines.
    {
        command printf '#[a(\n'
        repeat_text 60000 "$(command printf '%0100d' 0)\n"
        command printf 'fn b() {\n}\n'
    } >"$f"
    assert_sized_quickly "$f" "1 top-level units" "rs: an attribute of many lines is read (#1636)"

    # The token limit is the same in both runtimes. 4997 pairs on
    # one line, with the closing brackets on the next, fold. One extra pair is over
    # the limit, so t is not a unit. The lines of an attribute share its limit, and
    # each line end takes one from it, so two lines hold one pair less.
    while read -r lines pairs extra units; do
        command printf '#[a(\n%s%s)] fn t() {\n}\nfn b() {\n}\n' \
            "$(repeat_text "$lines" "$(repeat_text "$pairs" '()')\n")" \
            "$(repeat_text "$extra" '()')" >"$f"
        assert_fires "$(list_of "$f")" file-length "$units top-level units" \
            "rs: $lines line(s) of $pairs bracket pairs and $extra more closing an attribute (#1636)" DECOMP_LOC_WARN=1
    done <<'EOF'
1 4997 0 2
1 4997 1 1
2 2498 0 2
2 2498 1 1
EOF

    # An attribute over the limit is dropped, and the next one has the whole limit
    # again (#1666). The second attribute is indented, because one at column zero
    # starts afresh even where the drop left the first open. An indented item is
    # not a unit, so the #[test] shows whether the second folded: its closing line
    # then reads as indented and the mark passes on to b, which leaves only c.
    # Unfolded, that line starts with a bracket at column zero, which clears the
    # mark, and b counts too.
    command printf '#[test]\n#[a(\n    %s\n)] fn t() {\n}\n  #[b(\n%s)] fn u() {\n}\nfn b() {\n}\nfn c() {\n}\n' \
        "$(repeat_text 10000 '()')" "$(repeat_text 4997 '()')" >"$f"
    assert_fires "$(list_of "$f")" file-length "1 top-level units" \
        "rs: an attribute after one over the token limit has the whole limit again (#1666)" DECOMP_LOC_WARN=1
}

# The bash fallback sources its attribute readers from a sibling fragment (#1623).
# Without it the scan must refuse (exit 2, no row): an empty scan at exit 0 reads as
# clean. The intact copy is the control.
test_missing_attribute_fragment_fails_loud() {
    local dir="$WORKDIR/no-attr" rc=0 out
    command mkdir -p "$dir"
    command printf 'def alpha(x):\n%s\n' "$(command printf '    x += %d\n' 1 2 3 4 5 6 7 8)" >"$dir/mod.py"
    command printf '%s\n' "$dir/mod.py" >"$dir/list.txt"
    command cp "$SH" "$SKILL_DIR/loc-attributes-awk.sh" "$dir/"
    # shellcheck disable=SC2086  # BASE_ENV is a deliberate word-split list
    out="$(/usr/bin/env PATTERNS_FORCE_BASH=1 $BASE_ENV "$REAL_BASH" "$dir/patterns.sh" "$dir/list.txt" 2>/dev/null)" || rc=$?
    assert_equals "0" "$rc" "control: the copied scanner runs with its fragment beside it"
    assert_contains "$out" "file-length" "control: and it sizes the file"

    command rm "$dir/loc-attributes-awk.sh"
    rc=0
    # shellcheck disable=SC2086  # BASE_ENV is a deliberate word-split list
    out="$(/usr/bin/env PATTERNS_FORCE_BASH=1 $BASE_ENV "$REAL_BASH" "$dir/patterns.sh" "$dir/list.txt" 2>"$dir/err")" || rc=$?
    assert_equals "2" "$rc" "a missing attribute fragment exits 2"
    assert_equals "" "$out" "a missing attribute fragment prints no row"
    assert_contains "$(command cat "$dir/err")" "cannot load $dir/loc-attributes-awk.sh" "the error names the fragment"
}
