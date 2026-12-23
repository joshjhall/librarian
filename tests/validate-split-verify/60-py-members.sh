# shellcheck shell=bash
# Python test-class members: the `self` receiver (#1537), a dedent that
# closes a member, and string text that is not a unit (#1569).
#
# Split-verify suite fragment (#1499), sourced by tests/validate-split-verify.sh.

test_py_nested_method_keeps_its_self_receiver() {
    # Only a member the move makes TOP-LEVEL loses `self`; one nested in a
    # moved class keeps it (#1537). Removing it at every depth reported an
    # intact move as lost and verified one that dropped a needed receiver.
    local dir="$WORKDIR/nested-self"
    command mkdir -p "$dir/tests"

    {
        command printf 'class TestThing:\n    class Fixture:\n'
        command printf '        def new(self):\n            return 1\n\n'
        command printf '    def test_a(self):\n        assert 1 == 1\n'
    } >"$dir/before.py"
    {
        command printf 'class Fixture:\n    def new(self):\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_ok.py"
    run_verify "$dir/before.py" "$dir/tests/test_ok.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a nested class method using self, moved intact, verifies (#1537)"

    # Hoisted with its header unchanged: every body line survives, so only the
    # parent-qualified key can fail it.
    {
        command printf 'class Fixture:\n    pass\n\n\ndef new(self):\n    return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_hoisted.py"
    run_verify "$dir/before.py" "$dir/tests/test_hoisted.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestThing" \
        "py: a self method hoisted out of its nested class stays lost (#1537)"

    # The hidden-loss side: the nested method still needs its receiver.
    {
        command printf 'class Fixture:\n    def new():\n        return 1\n\n\n'
        command printf 'def test_a():\n    assert 1 == 1\n'
    } >"$dir/tests/test_noself.py"
    run_verify "$dir/before.py" "$dir/tests/test_noself.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestThing" \
        "py: a nested method that lost its self is reported (#1537)"

    # The formatter-wrapped receiver line follows the same rule: blanked for
    # the first-level test_b, demanded for the nested `new`.
    {
        command printf 'class TestWrap:\n    class Fixture:\n'
        command printf '        def new(\n            self,\n            a,\n        ):\n            return a\n\n'
        command printf '    def test_b(\n        self,\n        b,\n    ):\n        assert b\n'
    } >"$dir/before-wrap.py"
    {
        command printf 'class Fixture:\n    def new(\n        self,\n        a,\n    ):\n        return a\n\n\n'
        command printf 'def test_b(\n    b,\n):\n    assert b\n'
    } >"$dir/tests/test_wrap.py"
    run_verify "$dir/before-wrap.py" "$dir/tests/test_wrap.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a nested wrapped signature moved intact verifies (#1537)"
    {
        command printf 'class Fixture:\n    def new(\n        a,\n    ):\n        return a\n\n\n'
        command printf 'def test_b(\n    b,\n):\n    assert b\n'
    } >"$dir/tests/test_wrap_noself.py"
    run_verify "$dir/before-wrap.py" "$dir/tests/test_wrap_noself.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestWrap" \
        "py: a nested wrapped signature that lost its self line is reported (#1537)"

    # A deeper member BEFORE any first-level one is keyed bare, so it becomes
    # top-level and loses `self` too.
    {
        command printf 'class TestEarly:\n    if X:\n        def test_a(self):\n            assert 1\n\n'
        command printf '    def test_b(self):\n        assert 2\n'
    } >"$dir/before-early.py"
    {
        command printf 'if X:\n    pass\n\n\ndef test_a():\n    assert 1\n\n\n'
        command printf 'def test_b():\n    assert 2\n'
    } >"$dir/tests/test_early.py"
    run_verify "$dir/before-early.py" "$dir/tests/test_early.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a deeper test before any first-level member still drops self (#1537)"

    # The `if` AFTER a sibling: the statement closes test_a's level, so test_b is
    # bare too (#1560; a known limit until then).
    {
        command printf 'class TestLate:\n    def test_a(self):\n        assert 1\n\n'
        command printf '    if X:\n        def test_b(self):\n            assert 2\n'
    } >"$dir/before-late.py"
    {
        command printf 'def test_a():\n    assert 1\n\n\nif X:\n    pass\n\n\n'
        command printf 'def test_b():\n    assert 2\n'
    } >"$dir/tests/test_late.py"
    run_verify "$dir/before-late.py" "$dir/tests/test_late.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a test under a class-level if after a sibling, moved intact, verifies (#1560)"

    # A class nested BEFORE any first-level member still encloses its methods:
    # `new` is demanded as `Fixture::new` and keeps self. Its own first member
    # is bare, so the class may leave the `if`.
    {
        command printf 'class TestEarlyBox:\n    if X:\n        class Fixture:\n'
        command printf '            def new(self):\n                return 1\n\n'
        command printf '    def test_b(self):\n        assert 2\n'
    } >"$dir/before-early-box.py"
    {
        command printf 'class Fixture:\n    def new(self):\n        return 1\n\n\n'
        command printf 'def test_b():\n    assert 2\n\n\nif X:\n    pass\n'
    } >"$dir/tests/test_early_box.py"
    run_verify "$dir/before-early-box.py" "$dir/tests/test_early_box.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a class nested before any first-level member keeps its method's self (#1537)"
    {
        command printf 'class Fixture:\n    def new():\n        return 1\n\n\n'
        command printf 'def test_b():\n    assert 2\n\n\nif X:\n    pass\n'
    } >"$dir/tests/test_early_box_noself.py"
    run_verify "$dir/before-early-box.py" "$dir/tests/test_early_box_noself.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestEarlyBox" \
        "py: an early nested method that lost its self is reported (#1537)"
    {
        command printf 'class Fixture:\n    pass\n\n\ndef new(self):\n    return 1\n\n\n'
        command printf 'def test_b():\n    assert 2\n\n\nif X:\n    pass\n'
    } >"$dir/tests/test_early_box_hoisted.py"
    run_verify "$dir/before-early-box.py" "$dir/tests/test_early_box_hoisted.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestEarlyBox" \
        "py: a method hoisted out of an early nested class stays lost (#1537)"

    # Nesting is tracked PER CONTAINER: the second class indents by 8, deeper
    # than the first one's `test_a` at 4. An ancestor stack left open across the
    # two would enclose test_c in test_a and wrongly keep its self.
    {
        command cat "$dir/before.py"
        command printf '\n\nclass TestDeep:\n        def test_c(self):\n                assert 3\n\n'
        command printf '        class Inner:\n                def make(self):\n                        return 3\n'
    } >"$dir/before-two.py"
    {
        command cat "$dir/tests/test_ok.py"
        command printf '\n\ndef test_c():\n    assert 3\n'
        command printf '\n\nclass Inner:\n    def make(self):\n        return 3\n'
    } >"$dir/tests/test_two.py"
    run_verify "$dir/before-two.py" "$dir/tests/test_two.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: nesting in one container does not carry into the next (#1537)"
}

test_py_statement_dedent_closes_a_member() {
    # A STATEMENT that dedents out of a member closes it; string text and
    # bracket continuations do not (#1560). Each fixture pairs the intact move
    # with one that lifts `new` out of Fixture and drops its self, which only
    # the parent-qualified key can fail.
    local dir="$WORKDIR/dedent"
    command mkdir -p "$dir/tests"

    # Several members under the `if`, and the else branch; dropping one is lost.
    {
        command printf 'class TestLate:\n    def test_a(self):\n        assert 1\n\n'
        command printf '    if X:  # why\n        def test_b(self):\n            assert 2\n\n'
        command printf '    else:\n        def test_c(self):\n            assert 3\n'
    } >"$dir/before-late.py"
    {
        command printf 'def test_a():\n    assert 1\n\n\nif X:  # why\n    pass\nelse:\n    pass\n\n\n'
        command printf 'def test_b():\n    assert 2\n'
    } >"$dir/tests/test_late_dropped.py"
    {
        command cat "$dir/tests/test_late_dropped.py"
        command printf '\n\ndef test_c():\n    assert 3\n'
    } >"$dir/tests/test_late.py"
    run_verify "$dir/before-late.py" "$dir/tests/test_late.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: tests under a class-level if/else after a sibling verify (#1560)"
    run_verify "$dir/before-late.py" "$dir/tests/test_late_dropped.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestLate" \
        "py: a test dropped from under a class-level else is still lost (#1560)"

    # Dedented `def` and `if` text in a string: not a member, closes nothing.
    {
        command printf 'class TestStr:\n    class Fixture:\n        def doc(self):\n            return """\n'
        command printf '    def fake(self):\n    if X:\n"""\n\n'
        command printf '        def new(self):\n            return 1\n\n'
        command printf '    def test_a(self):\n        assert 1\n'
    } >"$dir/before-str.py"
    {
        command printf 'class Fixture:\n    def doc(self):\n        return """\n'
        command printf '    def fake(self):\n    if X:\n"""\n\n'
        command printf '    def new(self):\n        return 1\n\n\ndef test_a():\n    assert 1\n'
    } >"$dir/tests/test_str.py"
    {
        command printf 'class Fixture:\n    def doc(self):\n        return """\n'
        command printf '    def fake(self):\n    if X:\n"""\n\n\n'
        command printf 'def fake():\n    pass\n\n\n'
        command printf 'def new():\n    return 1\n\n\ndef test_a():\n    assert 1\n'
    } >"$dir/tests/test_str_hoisted.py"
    run_verify "$dir/before-str.py" "$dir/tests/test_str.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: def text dedented inside a string is not a member header (#1560)"
    run_verify "$dir/before-str.py" "$dir/tests/test_str_hoisted.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestStr" \
        "py: string text cannot close a level and hide a hoisted method (#1560)"

    # String text must not SUPPLY a key either: Fixture keeps only the text of
    # `new`, the method itself (self kept, so every body line survives) left.
    {
        command printf 'class TestSup:\n    class Fixture:\n        DOC = """\n'
        command printf '    def new(self):\n"""\n\n'
        command printf '        def new(self):\n            return 1\n\n'
        command printf '    def test_a(self):\n        assert 1\n'
    } >"$dir/before-sup.py"
    {
        command printf 'class Fixture:\n    DOC = """\n    def new(self):\n"""\n\n\n'
        command printf 'def new(self):\n    return 1\n\n\ndef test_a():\n    assert 1\n'
    } >"$dir/tests/test_sup.py"
    run_verify "$dir/before-sup.py" "$dir/tests/test_sup.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestSup" \
        "py: string text does not supply a nested key (#1560)"
    # The same at column zero, where the text would supply a bare `test_z`; the
    # real one ended up inside another function.
    {
        command printf 'class TestZero:\n    def test_a(self):\n        s = """\n    def test_z():\n"""\n        assert s\n\n'
        command printf '    def test_z(self):\n        assert 1\n'
    } >"$dir/before-zero.py"
    {
        command printf 'def test_a():\n    s = """\ndef test_z():\n"""\n    assert s\n\n\n'
        command printf 'def other():\n    def test_z():\n        assert 1\n\n    def test_z():\n        assert 1\n'
    } >"$dir/tests/test_zero.py"
    run_verify "$dir/before-zero.py" "$dir/tests/test_zero.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestZero" \
        "py: column-zero string text does not supply a top-level name (#1560)"

    # Continuation lines dedent freely; a tab-led one is shorter without being
    # an outer level. Neither closes Fixture.
    local shape text
    for shape in bracket backslash tab formfeed; do
        case "$shape" in
            bracket) text='X = [\n    1,\n    ]' ;;
            backslash) text='X = 1 + \\\n    2' ;;
            tab) text='X = 1\n\tY = 2' ;;
            formfeed) text='X = 1\n    \f' ;;
        esac
        {
            command printf "class TestCont:\n    class Fixture:\n        $text\n\n"
            command printf '        def new(self):\n            return 1\n\n'
            command printf '    def test_a(self):\n        assert 1\n'
        } >"$dir/before-$shape.py"
        {
            command printf "class Fixture:\n    $text\n\n"
            command printf '    def new(self):\n        return 1\n\n\ndef test_a():\n    assert 1\n'
        } >"$dir/tests/test_$shape.py"
        {
            command printf "class Fixture:\n    $text\n\n\n"
            command printf 'def new():\n    return 1\n\n\ndef test_a():\n    assert 1\n'
        } >"$dir/tests/test_${shape}_hoisted.py"
        run_verify "$dir/before-$shape.py" "$dir/tests/test_$shape.py"
        assert_parity
        assert_contains "$VERIFY_OUT" "split-verified" \
            "py: a dedented $shape line closes no level; the intact move verifies (#1560)"
        run_verify "$dir/before-$shape.py" "$dir/tests/test_${shape}_hoisted.py"
        assert_parity
        assert_contains "$VERIFY_OUT" "absent after: TestCont" \
            "py: a dedented $shape line cannot hide a hoisted method (#1560)"
    done

    # The supply side follows the same rule: `b` is Fixture::b on both sides.
    # Nesting it in `a` instead is a different place, so it is lost.
    {
        command printf 'class TestSide:\n    class Fixture:\n        def a(self):\n            return 1\n\n'
        command printf '        if X:\n            def b(self):\n                return 2\n\n'
        command printf '    def test_a(self):\n        assert 1\n'
    } >"$dir/before-side.py"
    {
        command printf 'class Fixture:\n    def a(self):\n        return 1\n\n'
        command printf '    if X:\n        def b(self):\n            return 2\n\n\ndef test_a():\n    assert 1\n'
    } >"$dir/tests/test_side.py"
    {
        command printf 'class Fixture:\n    def a(self):\n        return 1\n'
        command printf '        if X:\n            def b(self):\n                return 2\n\n\ndef test_a():\n    assert 1\n'
    } >"$dir/tests/test_side_nested.py"
    run_verify "$dir/before-side.py" "$dir/tests/test_side.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "py: a method under an if in a moved nested class verifies (#1560)"
    run_verify "$dir/before-side.py" "$dir/tests/test_side_nested.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestSide" \
        "py: a method moved into its sibling is lost (#1560)"

    # A file that does not scan cleanly closes no level early: loud, not hidden.
    # The result scans, so only the original can be the reason.
    {
        command cat "$dir/before-late.py"
        command printf '\n\nBROKEN = (\n'
    } >"$dir/before-broken.py"
    {
        command cat "$dir/tests/test_late.py"
        command printf '\n\nBROKEN = (\n)\n'
    } >"$dir/tests/test_broken.py"
    run_verify "$dir/before-broken.py" "$dir/tests/test_broken.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestLate" \
        "py: an unscannable original falls back to the loud over-report (#1560)"
    # An unscannable RESULT supplies nothing: its string text could otherwise
    # pose as the hoisted Fixture::new, or as the misplaced test_z.
    local case_name
    for case_name in sup zero; do
        {
            command cat "$dir/tests/test_$case_name.py"
            command printf '\n\nBROKEN = (\n'
        } >"$dir/tests/test_${case_name}_broken.py"
        run_verify "$dir/before-$case_name.py" "$dir/tests/test_${case_name}_broken.py"
        assert_parity
        assert_contains "$VERIFY_OUT" "split-unit-lost" \
            "py: string text in an unscannable result supplies nothing ($case_name) (#1560)"
    done
}

test_py_string_text_is_not_a_unit() {
    # A column-zero `def` inside a py string defines nothing, so it can neither
    # stand in for a dropped unit nor be demanded of an intact move (#1569).
    local dir="$WORKDIR/string-units"
    command mkdir -p "$dir/tests"
    local keep='def keep():\n    s = """\n    x\n"""\n    return s\n'
    local gone='def gone():\n    return 1\n'
    local other='def other():\n    return 3\n'

    # `gone` survives only as text.
    command printf "$gone\n\n$keep\n\n$other" >"$dir/before.py"
    command printf "$keep\n\nDOC = \"\"\"\n$gone\"\"\"\n" >"$dir/a.py"
    command printf "$other" >"$dir/b.py"
    run_verify "$dir/before.py" "$dir/a.py" "$dir/b.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "1 top-level unit(s) present before the split are absent after: gone" \
        "py: def text in a string does not stand in for a dropped unit (#1569)"

    # A result that does not scan cleanly cannot tell text from code, so it
    # supplies no names.
    {
        command cat "$dir/a.py"
        command printf '\n\nBROKEN = (\n'
    } >"$dir/a-broken.py"
    run_verify "$dir/before.py" "$dir/a-broken.py" "$dir/b.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: gone, keep" \
        "py: an unscannable result supplies no unit names (#1569)"

    # The same text in the ORIGINAL is not demanded: a result never supplies it,
    # so only the original's own blanking can verify this.
    command printf "$keep\n\nDOC = \"\"\"\n$gone\"\"\"\n\n\n$other" >"$dir/before-text.py"
    run_verify "$dir/before-text.py" "$dir/a.py" "$dir/b.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "all 2 top-level unit(s) preserved" \
        "py: an intact move of a file with def text in a string verifies (#1569)"

    # An original that does not scan keeps demanding its raw names.
    {
        command cat "$dir/before.py"
        command printf '\n\nBROKEN = (\n'
    } >"$dir/before-broken.py"
    command printf "$keep\n\n$gone" >"$dir/no-other.py"
    run_verify "$dir/before-broken.py" "$dir/no-other.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: other" \
        "py: an unscannable original still demands its units (#1569)"

    # A 3.12 f-string may nest its own quotes. Pairing quotes up instead would
    # let the stray ones in the comment hide `gone` as text, dropping the demand.
    local nest='a = f"{"""x"""}"\n'
    command printf "$nest\n\n$gone\n\n# \"\"\"\n$other" >"$dir/before-fstr.py"
    command printf "$nest\n\n# \"\"\"\n$other" >"$dir/fstr.py"
    run_verify "$dir/before-fstr.py" "$dir/fstr.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: gone" \
        "py: a nested-quote f-string cannot hide a dropped unit (#1569)"
    # Such a file still scans, so an intact split of one verifies.
    command printf "$nest\n\n$gone\n\n$other" >"$dir/before-fstr-ok.py"
    command printf "$nest\n\n$gone" >"$dir/fstr-ok.py"
    run_verify "$dir/before-fstr-ok.py" "$dir/fstr-ok.py" "$dir/b.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "all 2 top-level unit(s) preserved" \
        "py: an f-string nesting a plain quote still verifies (#1569)"

    # The text must not end a test container's span either: test_b sits after
    # it, and nothing else would demand test_b.
    {
        command printf 'class TestDoc:\n    def test_a(self):\n        s = """\n'
        command printf '@mark\ndef fake():\n"""\n        assert s\n\n'
        command printf '    def test_b(self):\n        assert 2\n'
    } >"$dir/before-box.py"
    command printf 'def test_a():\n    s = """\n@mark\ndef fake():\n"""\n    assert s\n' \
        >"$dir/tests/test_box_dropped.py"
    {
        command cat "$dir/tests/test_box_dropped.py"
        command printf '\n\ndef test_b():\n    assert 2\n'
    } >"$dir/tests/test_box.py"
    run_verify "$dir/before-box.py" "$dir/tests/test_box.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "all 1 top-level unit(s) preserved" \
        "py: a test class holding def text in a string verifies when moved intact (#1569)"
    run_verify "$dir/before-box.py" "$dir/tests/test_box_dropped.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestDoc" \
        "py: a test after def text in a string is still demanded (#1569)"
    # Every line of test_b survives, but nested: only its name can report it.
    {
        command cat "$dir/tests/test_box_dropped.py"
        command printf '\n\ndef outer():\n    def test_b():\n        assert 2\n'
    } >"$dir/tests/test_box_nested.py"
    run_verify "$dir/before-box.py" "$dir/tests/test_box_nested.py"
    assert_parity
    assert_contains "$VERIFY_OUT" "absent after: TestDoc" \
        "py: a member after def text in a string is demanded by name (#1569)"
    # The text is content: a decorator line in it is not an attribute run.
    local line
    for line in '@mark' 'def fake():'; do
        command grep -vxF -- "$line" "$dir/tests/test_box.py" >"$dir/tests/test_box_text.py"
        run_verify "$dir/before-box.py" "$dir/tests/test_box_text.py"
        assert_parity
        assert_contains "$VERIFY_OUT" "absent after: TestDoc" \
            "py: string text '$line' in a test class is demanded as content (#1569)"
    done
}
