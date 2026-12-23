# shellcheck shell=bash
# Members nested in a test container keep their parent: py, Swift and Rust
# (#1510, #1537, #1563).
#
# Split-verify suite fragment (#1499), sourced by tests/validate-split-verify.sh.

test_nested_container_members_keep_their_parent() {
    # #1510's nested keying is language-agnostic: py and Swift containers, a
    # three-level Rust module, a deeper-before-first-level member, and a key
    # that already existed before the split. Every counter keeps its body
    # lines in the results, so only the parent-qualified key can fail it.
    local dir="$WORKDIR/nested-keys"
    command mkdir -p "$dir/src" "$dir/tests"

    # py: a test method holding a nested helper def.
    {
        command printf 'class TestFoo:\n'
        command printf '    def test_a(self):\n        def helper():\n            return 1\n'
        command printf '        assert helper() == 1\n'
    } >"$dir/before.py"
    command printf 'def test_a():\n    def helper():\n        return 1\n    assert helper() == 1\n' \
        >"$dir/tests/test_nested.py"
    run_verify "$dir/before.py" "$dir/tests/test_nested.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a nested helper def moved inside its method verifies (#1510)"
    command printf 'def helper():\n    return 1\n\n\ndef test_a():\n    assert helper() == 1\n' \
        >"$dir/tests/test_hoisted.py"
    run_verify "$dir/before.py" "$dir/tests/test_hoisted.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestFoo" \
        "py: a nested helper hoisted to top level cannot vouch for itself (#1510)"

    # Swift: an XCTestCase holding a nested helper type with a method.
    {
        command printf 'import XCTest\n\nfinal class FooTests: XCTestCase {\n'
        command printf '    struct Fixture {\n        func make() -> Int {\n            return 1\n        }\n    }\n'
        command printf '    func testA() {\n        XCTAssertEqual(Fixture().make(), 1)\n    }\n}\n'
    } >"$dir/before.swift"
    {
        command printf 'import Testing\n\n'
        command printf 'struct Fixture {\n    func make() -> Int {\n        return 1\n    }\n}\n'
        command printf '@Test\nfunc testA() {\n    XCTAssertEqual(Fixture().make(), 1)\n}\n'
    } >"$dir/tests/FooNested.swift"
    run_verify "$dir/before.swift" "$dir/tests/FooNested.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: a nested helper type moved intact verifies (#1510)"
    {
        command printf 'import Testing\n\n'
        command printf 'struct Fixture {\n}\n'
        command printf 'func make() -> Int {\n    return 1\n}\n'
        command printf '@Test\nfunc testA() {\n    XCTAssertEqual(Fixture().make(), 1)\n}\n'
    } >"$dir/tests/FooHoisted.swift"
    run_verify "$dir/before.swift" "$dir/tests/FooHoisted.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: FooTests" \
        "swift: a method hoisted out of its nested type keeps the class lost (#1510)"

    # rust: three levels deep, flattened under the first-level parent.
    command printf 'pub fn alpha() -> u32 {\n    1\n}\n' >"$dir/src/lib.rs"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    mod helpers {\n        mod deep {\n            fn x() {}\n        }\n    }\n'
        command printf '    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before-deep.rs"
    {
        command printf 'mod helpers {\n    mod deep {\n        fn x() {}\n    }\n}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/deep.rs"
    run_verify "$dir/before-deep.rs" "$dir/src/lib.rs" "$dir/tests/deep.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a three-level nested module moved intact verifies (#1510)"
    {
        command printf 'mod helpers {\n    mod deep {\n    }\n}\n'
        command printf 'fn x() {}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/deep-hoisted.rs"
    run_verify "$dir/before-deep.rs" "$dir/src/lib.rs" "$dir/tests/deep-hoisted.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a deep member hoisted to top level stays lost (#1510)"

    # rust: a member deeper than one that FOLLOWS it has no parent yet, so it
    # stays bare and is vouched for by a top-level unit (the pre-#1510 rule).
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n        fn early() {}\n    fn t_one() {}\n}\n'
    } >"$dir/before-early.rs"
    command printf 'fn early() {}\nfn t_one() {}\n' >"$dir/tests/early.rs"
    run_verify "$dir/before-early.rs" "$dir/src/lib.rs" "$dir/tests/early.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a deeper member before any first-level one stays bare (#1510)"

    # rust: `Fixture` and `Fixture::new` already existed before the split (a
    # production impl that stays in src/), so neither may vouch for the test
    # module's own `impl Fixture { fn new }` even when it moves intact: an
    # over-report, pinned. A pre-existing qualified key always implies its bare
    # parent existed too, so the bare-name exclusion is what blocks this; no
    # separate qualified-key exclusion exists (it could never fire).
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf 'impl Fixture {\n    fn new() -> Self {\n        Fixture { v: 2 }\n    }\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    impl Fixture {\n        fn new() -> Self {\n            Fixture { v: 1 }\n        }\n    }\n'
        command printf '    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before-collide.rs"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf 'impl Fixture {\n    fn new() -> Self {\n        Fixture { v: 2 }\n    }\n}\n'
    } >"$dir/src/collide.rs"
    {
        command printf 'impl Fixture {\n    fn new() -> Self {\n        Fixture { v: 1 }\n    }\n}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/collide.rs"
    run_verify "$dir/before-collide.rs" "$dir/src/collide.rs" "$dir/tests/collide.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a key that existed before the split never vouches (#1510)"

    # rust: MIXED tab/space member indents. Depth is a character count, so a
    # one-tab `fn t_one` ranks first-level and the two-tab `fn new` and
    # four-space `impl Fixture` both key bare; a gutted impl plus a hoisted
    # bare `fn new` would then supply every key with every body line intact.
    # A mixed container is never vouched for: it stays lost (#1510).
    command printf 'impl Fixture {\n}\nfn new() -> Self {\n    Fixture { v: 1 }\n}\n#[test]\nfn t_one() {}\n' \
        >"$dir/tests/mixed.rs"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    impl Fixture {\n\t\tfn new() -> Self {\n\t\t\tFixture { v: 1 }\n\t\t}\n    }\n'
        command printf '\t#[test]\n\tfn t_one() {}\n}\n'
    } >"$dir/before-mixed.rs"
    run_verify "$dir/before-mixed.rs" "$dir/src/lib.rs" "$dir/tests/mixed.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: mixed tab/space member indents never vouch (#1510)"

    # Uniform tabs are fine: the same module tab-indented, moved intact, verifies.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n\timpl Fixture {\n\t\tfn new() -> Self {\n\t\t\tFixture { v: 1 }\n\t\t}\n\t}\n'
        command printf '\t#[test]\n\tfn t_one() {}\n}\n'
    } >"$dir/before-tabs.rs"
    command printf 'impl Fixture {\n\tfn new() -> Self {\n\t\tFixture { v: 1 }\n\t}\n}\n#[test]\nfn t_one() {}\n' \
        >"$dir/tests/tabs.rs"
    run_verify "$dir/before-tabs.rs" "$dir/src/lib.rs" "$dir/tests/tabs.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a uniformly tab-indented module moved intact verifies (#1510)"

    # Only the parent's OWN block supplies `Parent::name`. A unit's span runs to
    # the next unit header, so a member hoisted out of its parent into a
    # following top-level non-unit block (a py `if`, a Rust macro call) must
    # not be credited to the parent; body lines survive, so only the span rule
    # can fail these (#1510).
    {
        command printf 'class TestThing:\n    class Fixture:\n        x = 2\n\n'
        command printf '        def new():\n            return 1\n\n'
        command printf '    def test_a(self):\n        assert 1 == 1\n'
    } >"$dir/before-block.py"
    {
        command printf 'import os\n\n\nclass Fixture:\n    x = 2\n\n'
        command printf '    def new():\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_block_ok.py"
    run_verify "$dir/before-block.py" "$dir/tests/test_block_ok.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a nested class moved intact with its method verifies (#1510)"
    {
        command printf 'import os\n\n\nclass Fixture:\n    x = 2\n\n\n'
        command printf 'if os.environ:\n    def new():\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_block_if.py"
    run_verify "$dir/before-block.py" "$dir/tests/test_block_if.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestThing" \
        "py: a method hoisted into a top-level if block is not its class's (#1510)"
    {
        command printf 'impl Fixture {\n}\n'
        command printf 'helpers! {\n    fn new() -> Self {\n        Fixture { v: 1 }\n    }\n}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/block-macro.rs"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    impl Fixture {\n        fn new() -> Self {\n            Fixture { v: 1 }\n        }\n    }\n'
        command printf '    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before-block.rs"
    run_verify "$dir/before-block.rs" "$dir/src/lib.rs" "$dir/tests/block-macro.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a fn moved into a macro block after its emptied impl stays lost (#1510)"

    # The block does NOT end at a header continuation or a column-zero
    # comment: a wrapped py class header's `):`, a Rust `where` clause and its
    # `{`, and a `//` line all keep the parent's block open, so each nested
    # member moved intact behind one still verifies (#1510).
    {
        command printf 'class TestWrap:\n    class Fixture(\n        Base,\n    ):\n'
        command printf '        def new():\n            return 1\n\n'
        command printf '    def test_a(self):\n        assert 1 == 1\n'
    } >"$dir/before-wrap.py"
    {
        command printf 'class Fixture(\n    Base,\n):\n'
        command printf '    def new():\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_wrap.py"
    run_verify "$dir/before-wrap.py" "$dir/tests/test_wrap.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a wrapped class header's ): keeps the block open (#1510)"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    impl<T> Fixture<T>\n    where\n        T: Copy,\n    {\n'
        command printf '        // build one\n        fn new() -> u32 {\n            7\n        }\n    }\n'
        command printf '    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before-where.rs"
    {
        command printf 'impl<T> Fixture<T>\nwhere\n    T: Copy,\n{\n'
        command printf '// build one\n    fn new() -> u32 {\n        7\n    }\n}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/where.rs"
    run_verify "$dir/before-where.rs" "$dir/src/lib.rs" "$dir/tests/where.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a where clause, its { and a column-zero comment keep the block open (#1510)"

    # A form-feed-led line is column zero in BOTH runtimes (bash reads `^[ \t]`,
    # the .py the same two bytes), so it ends the block identically: parity,
    # and the safe under-supply (#1510).
    {
        command printf 'class Fixture:\n    x = 2\n\f\n'
        command printf '    def new():\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_formfeed.py"
    run_verify "$dir/before-block.py" "$dir/tests/test_formfeed.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestThing" \
        "py: a form-feed line ends the block in both runtimes (#1510)"

    # A column-zero py `#` comment keeps the block open in both runtimes.
    {
        command printf 'class Fixture:\n    x = 2\n# note\n'
        command printf '    def new():\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_comment.py"
    run_verify "$dir/before-block.py" "$dir/tests/test_comment.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a column-zero comment keeps the block open (#1510)"

    # CRLF line endings: blank lines are a lone CR and every header ends in
    # one; both runtimes still read the same blocks and agree.
    # awk, not `sed 's/$/\r/'`: BSD sed writes a literal `r` for `\r`.
    command awk '{ printf "%s\r\n", $0 }' "$dir/before-block.py" >"$dir/before-crlf.py"
    command awk '{ printf "%s\r\n", $0 }' "$dir/tests/test_block_ok.py" >"$dir/tests/test_crlf.py"
    run_verify "$dir/before-crlf.py" "$dir/tests/test_crlf.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a CRLF nested move verifies in both runtimes (#1510)"

    # rust: a level-3 member keeps its FULL chain (#1536). `fn x` moving from
    # `outer::a` to `outer::b` keeps every body line and every unit name, so
    # only the chain key `outer::a::x` can fail it; flattened under the
    # first-level `outer` it read `outer::x` on both sides and verified.
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    mod outer {\n        mod a {\n            fn x() {}\n        }\n'
        command printf '        mod b {\n        }\n    }\n    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before-reparent.rs"
    command printf 'mod outer {\n    mod a {\n        fn x() {}\n    }\n    mod b {\n    }\n}\n#[test]\nfn t_one() {}\n' \
        >"$dir/tests/reparent-ok.rs"
    run_verify "$dir/before-reparent.rs" "$dir/src/lib.rs" "$dir/tests/reparent-ok.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a level-3 member moved with its level-2 parent verifies (#1536)"
    command printf 'mod outer {\n    mod a {\n    }\n    mod b {\n        fn x() {}\n    }\n}\n#[test]\nfn t_one() {}\n' \
        >"$dir/tests/reparent.rs"
    run_verify "$dir/before-reparent.rs" "$dir/src/lib.rs" "$dir/tests/reparent.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a level-3 member re-parented under the same first-level member is lost (#1536)"

    # The chain has no depth cap: a level-4 `fn x` moving from `outer::a::b`
    # to `outer::a::c` is lost too, while the intact move verifies (#1536).
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    mod outer {\n        mod a {\n            mod b {\n                fn x() {}\n            }\n'
        command printf '            mod c {\n            }\n        }\n    }\n    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before-deep4.rs"
    command printf 'mod outer {\n    mod a {\n        mod b {\n            fn x() {}\n        }\n        mod c {\n        }\n    }\n}\n#[test]\nfn t_one() {}\n' \
        >"$dir/tests/deep4-ok.rs"
    run_verify "$dir/before-deep4.rs" "$dir/src/lib.rs" "$dir/tests/deep4-ok.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a level-4 member moved with its parents verifies (#1536)"
    command printf 'mod outer {\n    mod a {\n        mod b {\n        }\n        mod c {\n            fn x() {}\n        }\n    }\n}\n#[test]\nfn t_one() {}\n' \
        >"$dir/tests/deep4.rs"
    run_verify "$dir/before-deep4.rs" "$dir/src/lib.rs" "$dir/tests/deep4.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a level-4 member re-parented under the same level-2 member is lost (#1536)"

    # py: the same re-parenting inside a test class (#1536).
    {
        command printf 'class TestChain:\n    class Outer:\n        class A:\n            def x():\n                return 1\n\n'
        command printf '        class B:\n            y = 2\n\n    def test_a(self):\n        assert 1 == 1\n'
    } >"$dir/before-chain.py"
    {
        command printf 'class Outer:\n    class A:\n        def x():\n            return 1\n\n'
        command printf '    class B:\n        y = 2\n\n\ndef test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_chain_ok.py"
    run_verify "$dir/before-chain.py" "$dir/tests/test_chain_ok.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a level-3 method moved with its level-2 class verifies (#1536)"
    {
        command printf 'class Outer:\n    class A:\n        z = 0\n\n'
        command printf '    class B:\n        y = 2\n\n        def x():\n            return 1\n\n\ndef test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_chain.py"
    run_verify "$dir/before-chain.py" "$dir/tests/test_chain.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestChain" \
        "py: a level-3 method re-parented under the same first-level class is lost (#1536)"

    # rust: the supply chain ranks depth by character count, so a unit whose
    # header indents MIX tabs and spaces supplies nothing (#1536). Here a
    # five-tab `fn x` sits after `mod a` closed and would rank under it,
    # supplying `outer::a::x` for a member that left `a`.
    {
        command printf 'mod outer {\n    mod a {\n    }\n\t\t\t\t\tfn x() {}\n    mod b {\n    }\n}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/reparent-mixed.rs"
    run_verify "$dir/before-reparent.rs" "$dir/src/lib.rs" "$dir/tests/reparent-mixed.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a supplied unit with mixed tab/space header indents never vouches (#1536)"

    # The guard is per UNIT: a conventionally indented unit AFTER the mixed one
    # still supplies, so only the first of two test containers is lost (#1536).
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests_a {\n    mod outer {\n        mod a {\n            fn x() {}\n        }\n'
        command printf '        mod b {\n        }\n    }\n}\n\n'
        command printf '#[cfg(test)]\nmod tests_b {\n    mod helper {\n        fn h() {}\n    }\n}\n'
    } >"$dir/before-mixed-two.rs"
    {
        command printf 'mod outer {\n    mod a {\n    }\n\t\t\t\t\tfn x() {}\n    mod b {\n    }\n}\n'
        command printf 'mod helper {\n    fn h() {}\n}\n'
    } >"$dir/tests/mixed-two.rs"
    run_verify "$dir/before-mixed-two.rs" "$dir/src/lib.rs" "$dir/tests/mixed-two.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests_a" \
        "rust: the mixed unit's container is lost (#1536)"
    assert_not_contains "$VERIFY_OUT" "tests_b" \
        "rust: the mixed-indent guard resets for the next unit (#1536)"

    # py: a form-feed-led line inside a test container is column zero in both
    # runtimes (#1536: the .py once read it as indented via str.isspace, a
    # parity drift). Column zero no longer means "not body" (#1546): a
    # dropped column-zero statement inside the span is demanded by BOTH
    # runtimes' body check, not left to LOC conservation and its tolerance.
    {
        command printf 'class TestFeed:\n    def test_a(self):\n        assert 1 == 1\n'
        command printf '\fcheck(1)\n'
    } >"$dir/before-feed.py"
    command printf 'def test_a():\n    assert 1 == 1\n' >"$dir/tests/test_feed.py"
    run_verify "$dir/before-feed.py" "$dir/tests/test_feed.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestFeed" \
        "py: a dropped form-feed-led container line is a loss in both runtimes (#1546)"
}

test_early_nested_container_keeps_its_parent() {
    # #1537 for the brace languages: a member nested BEFORE the container's
    # first shallower member still keeps its parent, `helpers::x`. The py pair
    # is in test_py_nested_method_keeps_its_self_receiver. Each hoisted result
    # keeps every body line, so only the qualified key can fail it (#1563).
    local dir="$WORKDIR/early-nested"
    command mkdir -p "$dir/src" "$dir/tests"

    # rust: `mod helpers` sits deeper than `t_one`, inside a macro block.
    command printf 'pub fn alpha() -> u32 {\n    1\n}\n' >"$dir/src/lib.rs"
    {
        command printf 'pub fn alpha() -> u32 {\n    1\n}\n\n'
        command printf '#[cfg(test)]\nmod tests {\n    wrap! {\n        mod helpers {\n            fn x() {}\n        }\n    }\n'
        command printf '    #[test]\n    fn t_one() {}\n}\n'
    } >"$dir/before.rs"
    {
        command printf 'wrap! {\n}\nmod helpers {\n    fn x() {}\n}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/early.rs"
    run_verify "$dir/before.rs" "$dir/src/lib.rs" "$dir/tests/early.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a module nested before any first-level member, moved intact, verifies (#1563)"
    {
        command printf 'wrap! {\n}\nmod helpers {\n}\nfn x() {}\n'
        command printf '#[test]\nfn t_one() {}\n'
    } >"$dir/tests/early-hoisted.rs"
    run_verify "$dir/before.rs" "$dir/src/lib.rs" "$dir/tests/early-hoisted.rs"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: tests" \
        "rust: a fn hoisted out of an early nested module stays lost (#1563)"

    # swift: `struct Fixture` sits deeper than `testA`, under `#if DEBUG`.
    {
        command printf 'import XCTest\n\nfinal class FooTests: XCTestCase {\n    #if DEBUG\n'
        command printf '        struct Fixture {\n            func make() -> Int {\n                return 1\n            }\n        }\n    #endif\n'
        command printf '    func testA() {\n        XCTAssertEqual(Fixture().make(), 1)\n    }\n}\n'
    } >"$dir/before.swift"
    {
        command printf 'import Testing\n\n#if DEBUG\n'
        command printf 'struct Fixture {\n    func make() -> Int {\n        return 1\n    }\n}\n#endif\n'
        command printf '@Test\nfunc testA() {\n    XCTAssertEqual(Fixture().make(), 1)\n}\n'
    } >"$dir/tests/FooEarly.swift"
    run_verify "$dir/before.swift" "$dir/tests/FooEarly.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "swift: a type nested before any first-level member, moved intact, verifies (#1563)"
    {
        command printf 'import Testing\n\n#if DEBUG\n'
        command printf 'struct Fixture {\n}\nfunc make() -> Int {\n    return 1\n}\n#endif\n'
        command printf '@Test\nfunc testA() {\n    XCTAssertEqual(Fixture().make(), 1)\n}\n'
    } >"$dir/tests/FooEarlyHoisted.swift"
    run_verify "$dir/before.swift" "$dir/tests/FooEarlyHoisted.swift"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: FooTests" \
        "swift: a method hoisted out of an early nested type stays lost (#1563)"
}
