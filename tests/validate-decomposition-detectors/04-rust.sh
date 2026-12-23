# shellcheck shell=bash
# Rust segmenter — check-decomposition detector tests (issue #760 split).
#
# The fn-family seam and `#[cfg(test)]` region exclusion, plus the #727 arms:
# impl clustering by type, full item coverage (macro_rules/unsafe/const/extern/
# static/type), the linear-time impl match (ReDoS guard), and the module-scoped
# mid-file test region.
#
# Sourced by tests/validate-decomposition-detectors.sh, which defines PY / SH /
# REAL_BASH and sources tests/lib/decomposition-sandbox.sh (the emit_rows /
# assert_fires / assert_silent / fresh_dir / list_of drivers) BEFORE this file.
# This fragment only DEFINES test functions; the entry point dispatches them
# from its explicit ordered run_fragment_test list.

# ============================================================================
# Rust segmenter
# ============================================================================
test_seam_rust() {
    local d f list
    d="$(fresh_dir)"
    f="$d/parser.rs"
    command cat >"$f" <<'EOF'
pub fn main_entry(input: &str) -> Result<Doc> {
    let e = parse_entry(input)?;
    Ok(Doc::from(e))
}

pub fn parse_entry(s: &str) -> Result<Entry> {
    Ok(Entry { h: parse_header(s)? })
}

fn parse_header(s: &str) -> Result<Header> {
    let mut out = Header::default();
    for line in s.lines() { out.push(line); }
    Ok(out)
}

fn parse_body(s: &str) -> Result<Body> {
    Ok(Body::default())
}

#[cfg(test)]
mod tests {
    #[test]
    fn t() { assert!(true); }
}
EOF
    list="$(list_of "$f")"

    assert_fires "$list" decomposition-seam "seam 6-20: fn parse_* family (3 units," \
        "rust: parse_* seam span and family"
    assert_fires "$list" decomposition-seam "> $d/parser/parse.rs" \
        "rust: seam proposes a concrete target module"
    # #[cfg(test)] to EOF is excluded — the rule that used to be prose in two agents.
    assert_fires "$list" file-length "5 test-excluded" \
        "rust: #[cfg(test)] region excluded from production LOC"

    # A STANDALONE top-level `#[test]` attribute (no `mod tests` wrapper) is a
    # THIRD, distinct mechanism: the attribute line sets a pending flag that
    # marks the NEXT unit as test code. The fixture above never reaches it —
    # its #[test] sits indented inside a #[cfg(test)] block, which the
    # whole-file region marker already excluded to EOF. Valid Rust, own branch,
    # so it needs its own fixture.
    f="$d/standalone.rs"
    command cat >"$f" <<'EOF'
pub fn main_entry(s: &str) -> String {
    parse_a(s)
}

fn parse_a(s: &str) -> String {
    s.to_string()
}

#[test]
fn helper_one() {
    assert!(true);
}
EOF
    list="$(list_of "$f")"
    assert_fires "$list" file-length "3 test-excluded" \
        "rust: a standalone top-level #[test] attribute excludes the next unit"
    # Control: the two production fns are still counted, so the assertion above
    # cannot pass by the file being excluded wholesale.
    assert_fires "$list" file-length "2 top-level units" \
        "rust: the standalone-#[test] file still counts its production units"
}

# ============================================================================
# Rust segmenter — impl clustering, item coverage (#727)
# ============================================================================
# `impl Trait for Type` captures the TYPE, not the trait. Capturing the trait
# scattered one type across as many families as it had impls, so a type with
# Display + Debug + its inherent impl looked like three unrelated things.
#
# The IMPL-AS-ONE-UNIT decision is asserted here too (see UNIT_RE["rs"] for the
# reasoning): the fixture's impl blocks carry indented methods that must NOT be
# counted, which the unit total pins.
test_rust_impl_clustering() {
    local d f list
    d="$(fresh_dir)"
    f="$d/render.rs"
    command cat >"$f" <<'EOF'
pub struct Widget {
    id: u32,
}

impl Widget {
    pub fn new() -> Self {
        Widget { id: 0 }
    }
    pub fn id(&self) -> u32 {
        self.id
    }
}

impl Display for Widget {
    fn fmt(&self, f: &mut Formatter) -> Result {
        write!(f, "{}", self.id)
    }
}

impl Debug for Widget {
    fn fmt(&self, f: &mut Formatter) -> Result {
        write!(f, "{:?}", self.id)
    }
}
EOF
    list="$(list_of "$f")"

    # All four items are family `widget` — the struct and its three impls. Under
    # the pre-#727 trait capture these were widget/display/debug, so a 4-unit
    # family is only reachable with the type-capturing arm.
    assert_fires "$list" decomposition-seam "fn widget_* family (4 units," \
        "rust: impl Trait for Type clusters under the TYPE, not the trait" \
        DECOMP_SEAM_MIN_UNITS=4
    # impl is ONE unit: the six indented `fn`s inside these blocks are not
    # units. 4 is struct + 3 impls; method-level segmentation would give 10.
    assert_fires "$list" file-length "4 top-level units" \
        "rust: an impl block is one unit — its methods are not segmented"

    # NESTED generic bounds. A `<[^>]*>` generic group stops at the first `>`,
    # so `impl<T: Into<String>> Foo<T>` failed the match outright and the impl
    # went INVISIBLE — the very defect this arm fixes, reappearing on the
    # commonest form of generic impl ([[fix-reintroduces-its-own-failure]]).
    # Every impl below carries a nested bound, so a regression to the
    # single-level class drops the family and this case fails.
    f="$d/generic.rs"
    command cat >"$f" <<'EOF'
impl<T: Into<String>> Gadget<T> {
    pub fn new(v: T) -> Self {
        Gadget { v }
    }
}

impl<T: Iterator<Item = u32>> Display for Gadget<T> {
    fn fmt(&self, f: &mut Formatter) -> Result {
        write!(f, "g")
    }
}

impl<T: A<B<C>>> Debug for Gadget<T> {
    fn fmt(&self, f: &mut Formatter) -> Result {
        write!(f, "d")
    }
}
EOF
    list="$(list_of "$f")"
    assert_fires "$list" decomposition-seam "fn gadget_* family (3 units," \
        "rust: impl with NESTED generic bounds is still segmented, named by type"

    # BORROW MARKERS before the type. `impl Trait for &mut Foo` captured the
    # keyword `mut` — a keyword as the family name and as a god-module
    # "concern" in human-read evidence, the same wrong-finding class
    # RESERVED_UNIT_NAME exists to prevent for Swift. All five impls below
    # belong to one type, so they form a single family only if `&`, `&mut` and
    # `&'a mut` are all consumed.
    f="$d/borrow.rs"
    command cat >"$f" <<'EOF'
impl Display for Holder {
    fn fmt(&self) -> R {
        w()
    }
}

impl Debug for &mut Holder {
    fn fmt(&self) -> R {
        w()
    }
}

impl Clone for &Holder {
    fn clone(&self) -> Self {
        c()
    }
}

impl<'a> Render for &'a mut Holder {
    fn render(&self) -> R {
        r()
    }
}

impl Serialize for dyn Holder {
    fn encode(&self) -> R {
        e()
    }
}

impl Deserialize for &mut dyn Holder {
    fn de(&self) -> R {
        d()
    }
}

impl Convert for crate::inner::Holder {
    fn conv(&self) -> R {
        c()
    }
}

impl Holder {
    pub fn new() -> Self {
        Holder {}
    }
}
EOF
    list="$(list_of "$f")"
    # Eight impls, ONE family. Every marker between `for` and the type must be
    # consumed for that to hold: `&`, `&mut`, `&'a mut`, `dyn`, `&mut dyn`, and
    # a qualified path. Each was captured as the NAME at some point — `mut`,
    # `dyn` and `crate` respectively — which is a keyword as the seam family and
    # as a god-module "concern" in evidence a human reads. A family of 8 is
    # unreachable if any one of them regresses.
    assert_fires "$list" decomposition-seam "fn holder_* family (8 units," \
        "rust: &, mut, dyn and path prefixes are consumed, never captured" \
        DECOMP_SEAM_MIN_UNITS=8
}

# The `Trait for` clause must match in LINEAR time. With `.*[ \t]+for`, a run of
# N spaces after `impl` can be partitioned between `.*` and `[ \t]+` in O(N) ways
# at each of O(N) offsets, and Python's engine tries all of them before failing:
# measured 0.25 s at N=1000, 1.9 s at N=2000, 14.5 s at N=4000 — cubic. That is
# reachable by a stray line of trailing whitespace in any scanned .rs file, not
# only by a crafted one, and these scanners run over arbitrary trees.
#
# A WALL-CLOCK assertion, deliberately: the defect is not a wrong answer that a
# value assertion could catch — both the fast and slow patterns return the same
# (non-)match. Only the time differs. The bound is loose (10s) because CI timing
# is noisy; the fixed pattern does this in well under a second, and the
# regression it guards took 14s at a SMALLER N than the fixture uses.
test_rust_impl_matches_in_linear_time() {
    local d f list rc
    d="$(fresh_dir)"
    f="$d/pathological.rs"
    {
        command printf 'pub fn real_unit() -> u32 {\n    1\n}\n'
        # 8000 spaces after `impl`, then a non-identifier so the match fails.
        command printf 'impl '
        command awk 'BEGIN { for (i = 0; i < 8000; i++) printf " " }'
        command printf '!\n'
    } >"$f"
    list="$(list_of "$f")"

    rc=0
    bounded_run 10 /usr/bin/env \
        DECOMP_LOC_WARN=5 DECOMP_LOC_HIGH=400 \
        python3 "$PY" "$list" >/dev/null 2>&1 || rc=$?
    assert_exit 0 "$rc" \
        "rust: a long whitespace run after impl does not blow up the matcher (python)"

    rc=0
    bounded_run 10 /usr/bin/env \
        PATTERNS_FORCE_BASH=1 DECOMP_LOC_WARN=5 DECOMP_LOC_HIGH=400 \
        "$REAL_BASH" "$SH" "$list" >/dev/null 2>&1 || rc=$?
    assert_exit 0 "$rc" \
        "rust: the same line does not blow up the awk fallback"
}

# Item kinds the prefix alternation missed entirely before #727. Each was
# INVISIBLE, so it inflated the preceding unit's span and deflated the count.
test_rust_item_coverage() {
    local d f list
    d="$(fresh_dir)"
    f="$d/items.rs"
    command cat >"$f" <<'EOF'
macro_rules! shout {
    ($e:expr) => {
        println!("{}", $e)
    };
}

unsafe fn raw_poke(p: *mut u8) {
    *p = 1;
}

const fn compile_time() -> u32 {
    7
}

extern "C" fn ffi_entry(v: u32) -> u32 {
    v + 1
}

pub const MAX_SIZE: u32 = 512;

static REGISTRY: u32 = 0;

type Handle = u32;

extern crate serde;

pub async fn fetch_it(u: &str) -> String {
    String::from(u)
}
EOF
    list="$(list_of "$f")"
    # Nine items, each previously invisible except the async fn. Any arm that
    # stops matching drops the count below 9. `extern crate` is its own arm:
    # the modifier alternation recognizes `extern` only as a PREFIX to a
    # keyword item, and `crate` is not one, so a bare `extern crate serde;`
    # matched nothing and was absorbed into the preceding unit's span.
    assert_fires "$list" file-length "9 top-level units" \
        "rust: macro_rules/unsafe/const/extern fn, const, static, type all segment"

    # A COUNT alone cannot catch a MISNAMING. An arm that still matches but
    # captures the wrong identifier — `macro_rules!` taking the `!`, or
    # `extern "C" fn` taking `"C"` instead of `ffi_entry` — leaves the count at
    # 8 and a count-only test green (verified by mutation: truncating the
    # macro_rules capture to one character failed zero cases). The seam row is
    # the only output that carries a captured NAME, so the fixture below gives
    # each item kind a shared `item_*` stem: the family name can only form if
    # every arm captured its identifier correctly.
    f="$d/named.rs"
    command cat >"$f" <<'EOF'
macro_rules! item_shout {
    ($e:expr) => {
        println!("{}", $e)
    };
}

unsafe fn item_poke(p: *mut u8) {
    *p = 1;
}

const fn item_compile() -> u32 {
    7
}

extern "C" fn item_ffi(v: u32) -> u32 {
    v + 1
}

static ITEM_REGISTRY: u32 = 0;

type ItemHandle = u32;

extern crate item_serde;

pub struct ItemPlain {
    a: u32,
}

pub enum ItemChoice {
    A,
}

pub trait ItemBehavior {
    fn go(&self);
}

pub union ItemRaw {
    a: u32,
}

mod item_inner {
    pub fn hidden() {}
}

pub(crate) fn item_scoped() -> u32 {
    1
}

pub(in crate::deep) fn item_restricted() -> u32 {
    2
}
EOF
    list="$(list_of "$f")"
    # Twelve units share the `item` family only if each arm captured the real
    # identifier. Under the mutation above the macro contributes `i`, the
    # family drops to 11, and this assertion fails. `extern crate` is included
    # because its name is the arm most easily captured as the literal `crate`;
    # struct/enum/trait/union/mod cover the bare-keyword alternative, whose
    # capture group was renumbered by this issue's rewrite and which no other
    # fixture exercised as a standalone top-level header.
    # Fourteen units, one family. The last two are visibility forms:
    # `pub(crate)` always worked, but `pub(in crate::deep)` made the whole
    # modifier alternative fail and the item went INVISIBLE — this issue's own
    # defect class, so the pair is here rather than only the broken one.
    assert_fires "$list" decomposition-seam "fn item_* family (14 units," \
        "rust: every item arm captures its real identifier, not a stray token" \
        DECOMP_SEAM_MIN_UNITS=14
}

# The #[cfg(test)] region had TWO independent defects (#727), fixtured
# separately because they fail through different code paths.
test_rust_midfile_test_region() {
    local d f list
    d="$(fresh_dir)"

    # (1) A mid-file marker excluded to EOF, swallowing every production unit
    # that followed. Here `beta` and `gamma` sit AFTER the test module.
    f="$d/midfile.rs"
    command cat >"$f" <<'EOF'
pub fn alpha() -> u32 {
    1
}

#[cfg(test)]
mod tests {
    #[test]
    fn t_one() {
        assert!(true);
    }
}

pub fn beta() -> u32 {
    2
}

pub fn gamma() -> u32 {
    3
}
EOF
    list="$(list_of "$f")"
    # Only the test module is excluded (lines 5-12, its span), not the 7 lines
    # after it. Pre-fix this read 15 — the marker to EOF.
    assert_fires "$list" file-length "8 test-excluded" \
        "rust: a mid-file #[cfg(test)] excludes only its own module, not to EOF"
    # The three production fns all survive. Pre-fix this read 1.
    assert_fires "$list" file-length "3 top-level units" \
        "rust: production units after a mid-file test module are still counted"

    # (2) An INDENTED #[test] inside `mod tests` set the pending-test flag,
    # which then marked the next TOP-LEVEL unit as test code. Distinct from (1):
    # this one mis-marks a UNIT rather than over-extending the region. The
    # fixture uses #[cfg(test)] on the module (so the region rule is in play)
    # and asserts the following production fn is not swallowed.
    f="$d/pending.rs"
    command cat >"$f" <<'EOF'
#[cfg(test)]
mod tests {
    #[test]
    fn inner_one() {}
    #[test]
    fn inner_two() {}
}

pub fn survivor() -> u32 {
    41
}

pub fn survivor_two() -> u32 {
    42
}
EOF
    list="$(list_of "$f")"
    assert_fires "$list" file-length "2 top-level units" \
        "rust: an indented #[test] does not mark the next top-level unit as test"

    # (3) A NESTED `#[cfg(test)] mod tests` — indented inside an outer `mod` —
    # must not engage the whole-file REGION path at all. The marker is not a
    # unit header (units are column-zero anchored), so the bounded stop from (1)
    # could not find the module it introduces and latched onto whatever
    # top-level unit followed, excluding everything in between: 11 of 16 lines
    # and a production fn swallowed whole. Distinct from (2), which mis-marks a
    # UNIT via the attribute flag; this one mis-sizes a REGION. A nested test
    # module is already excluded per-unit through its enclosing unit's span.
    f="$d/nested.rs"
    command cat >"$f" <<'EOF'
mod outer {
    #[cfg(test)]
    mod tests {
        #[test]
        fn t() {}
    }
}

pub fn after_a() -> u32 {
    1
}

pub fn after_b() -> u32 {
    2
}
EOF
    list="$(list_of "$f")"
    # Nothing is region-excluded: the only marker is indented. All three
    # top-level units survive. Pre-fix this read 11 test-excluded and dropped
    # after_a entirely.
    assert_fires "$list" file-length "0 test-excluded" \
        "rust: a NESTED #[cfg(test)] does not open a whole-file test region"
    assert_fires "$list" file-length "3 top-level units" \
        "rust: production units after a nested test module are still counted"
}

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
