# shellcheck shell=bash
# okf-migrate — move-concept idempotence across several taxonomy rules (#1725),
# and how an index line follows its concepts (#1737, #1729, #1741).
#
# Fragment of tests/validate-okf-migrate.sh. Sourced, not executed.
#
# 70-move-concept.sh pins idempotence with ONE rule, where a rule that stops
# matching after the move leaves the concept put and looks correct. These cases
# add a second rule, which is what picks the concept up when the first lets go.
#
# Both runtimes are asserted against the expected location, not only against each
# other: both had this defect, so a parity comparison alone passed.

# assert_settles DRIVER DESTINATION RULES... — apply RULES twice through DRIVER
# (run_sh or run_py). `t.md` must be at DESTINATION after each run, and the second
# run must change nothing. Leaves the tree digest in SETTLED_TREE.
assert_settles() {
    local driver="$1" destination="$2" root cfg once
    shift 2
    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "index-golem.md" '- [T](t.md) - h'
    write_concept "$root" "t.md" 'x'
    cfg="$WORKDIR/cfg.settles.$$"
    write_taxonomy "$cfg" "$@"

    OKF_MIGRATE_CONFIG_DIR="$cfg" "$driver" apply "$root" \
        --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "$driver: the first apply succeeds"
    assert_file_exists "$root/$destination" "$driver: the first run moves it to $destination"
    once="$(tree_digest "$root")"

    OKF_MIGRATE_CONFIG_DIR="$cfg" "$driver" apply "$root" \
        --transform move-concept --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "$driver: the second apply succeeds"
    assert_file_exists "$root/$destination" "$driver: the second run leaves it at $destination"
    SETTLED_TREE="$(tree_digest "$root")"
    assert_equals "$once" "$SETTLED_TREE" "$driver: applying twice equals applying once"
}

# assert_settles_in_both DESTINATION RULES... — assert_settles for each runtime,
# then compare the two trees. Bash is asserted even where python is unavailable.
assert_settles_in_both() {
    local tree_sh
    assert_settles run_sh "$@"
    tree_sh="$SETTLED_TREE"
    [ "$OKF_HAVE_PY" -eq 1 ] || return 0
    assert_settles run_py "$@"
    assert_equals "$tree_sh" "$SETTLED_TREE" "both runtimes settle on the same tree"
}

test_index_rule_with_a_fallback_moves_once() {
    assert_settles_in_both "golem/t.md" \
        "index:index-golem.md = golem" "file:*.md = core"
    # A nested target, and one spelled with a redundant `./`.
    assert_settles_in_both "a/b/t.md" \
        "index:index-golem.md = a/b" "file:*.md = core"
    assert_settles_in_both "golem/t.md" \
        "index:index-golem.md = ./golem" "file:*.md = core"
    # A directory whose name reads as an option to a tool given the path bare.
    assert_settles_in_both "-d/t.md" \
        "index:index-golem.md = -d" "file:*.md = core"
}

test_own_directory_index_does_not_route_a_concept_out() {
    # On the second run the generated golem/index.md matches the first rule.
    assert_settles_in_both "golem/t.md" \
        "index:index.md = core" "index:index-golem.md = golem"
}

# placed_fixture INDEX_LINE — a bundle where t.md already sits in golem/, whose
# index holds INDEX_LINE. index-golem.md links that index. Prints the root.
placed_fixture() {
    local root
    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "index-golem.md" '- [T](golem/index.md) - h'
    write_concept "$root" "golem/index.md" "$1"
    write_concept "$root" "golem/t.md" 'x'
    command printf '%s' "$root"
}

# assert_placed_moves_to DESTINATION INDEX_LINE RULES... — one apply over
# placed_fixture in each runtime leaves t.md at DESTINATION.
assert_placed_moves_to() {
    local destination="$1" index_line="$2" driver drivers="run_sh" root cfg
    shift 2
    [ "$OKF_HAVE_PY" -eq 0 ] || drivers="run_sh run_py"
    cfg="$WORKDIR/cfg.placed.$$"
    write_taxonomy "$cfg" "$@"
    for driver in $drivers; do
        root="$(placed_fixture "$index_line")"
        OKF_MIGRATE_CONFIG_DIR="$cfg" "$driver" apply "$root" \
            --transform move-concept --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$driver: the apply succeeds"
        assert_file_exists "$root/$destination" "$driver: t.md is at $destination"
    done
}

test_the_index_hop_never_relocates_a_concept() {
    # index-golem.md reaches t.md through golem/index.md, but its rule aims at ops.
    assert_placed_moves_to "core/t.md" '- [T](t.md) - h' \
        "index:index-golem.md = ops" "file:*.md = core"
}

test_a_rule_on_the_directory_index_itself_holds_its_concept() {
    # The first rule matches golem/index.md directly, with no hop, and aims at golem.
    assert_placed_moves_to "golem/t.md" '- [T](t.md) - h' \
        "index:index.md = golem" "file:*.md = core"
}

test_an_unlisted_concept_is_not_held() {
    assert_placed_moves_to "core/t.md" '- [Other](other.md) - h' \
        "index:index-golem.md = golem" "file:*.md = core"
}

test_a_placed_concept_stays_without_index_md_configured() {
    # The move writes golem/index.md even when index.md is not a configured name.
    OKF_INDEX_NAMES="index-golem.md" assert_settles_in_both "golem/t.md" \
        "index:index-golem.md = golem" "file:*.md = core"
}

test_an_unconfigured_index_md_routes_nothing_outside_its_directory() {
    # index_names omits index.md, so neither file below may route r.md or s.md.
    local driver drivers="run_sh" root cfg
    [ "$OKF_HAVE_PY" -eq 0 ] || drivers="run_sh run_py"
    cfg="$WORKDIR/cfg.unconfigured.$$"
    write_taxonomy "$cfg" "index:index.md = core" "file:moves.md = core"
    for driver in $drivers; do
        root="$(fresh_bundle "$WORKDIR")"
        write_concept "$root" "index.md" '- [R](r.md) - h'
        write_concept "$root" "golem/index.md" '- [S](../s.md) - h'
        write_concept "$root" "r.md" 'x'
        write_concept "$root" "s.md" 'x'
        write_concept "$root" "moves.md" 'x'
        OKF_INDEX_NAMES="index-golem.md" OKF_MIGRATE_CONFIG_DIR="$cfg" \
            "$driver" apply "$root" --transform move-concept --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$driver: the apply succeeds"
        # Proves the taxonomy was live, so the two below are not vacuous.
        assert_file_exists "$root/core/moves.md" "$driver: the control concept moves"
        assert_file_exists "$root/r.md" "$driver: a root index.md does not route r.md"
        assert_file_exists "$root/s.md" "$driver: golem/index.md does not route s.md"
    done
}

test_a_dash_leading_concept_already_listed_is_not_listed_twice() {
    # The destination index already names -t.md, so the move adds no second line.
    local driver drivers="run_sh" root cfg
    [ "$OKF_HAVE_PY" -eq 0 ] || drivers="run_sh run_py"
    cfg="$WORKDIR/cfg.dash.$$"
    write_taxonomy "$cfg" "file:-t.md = golem"
    for driver in $drivers; do
        root="$(fresh_bundle "$WORKDIR")"
        write_concept "$root" "golem/index.md" '- [T](-t.md) - h'
        write_concept "$root" "-t.md" 'x'
        OKF_MIGRATE_CONFIG_DIR="$cfg" "$driver" apply "$root" \
            --transform move-concept --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$driver: the apply succeeds"
        assert_file_exists "$root/golem/-t.md" "$driver: the concept moves"
        assert_equals "1" "$(command grep -cF -e '(-t.md)' "$root/golem/index.md")" \
            "$driver: golem/index.md lists it once"
    done
}

test_two_concepts_never_share_a_dash_leading_destination() {
    # Both x/t.md and y/t.md resolve to -d/t.md, and neither is there at plan
    # time, so only the planned-destinations check stops the second overwriting it.
    local driver drivers="run_sh" root cfg
    [ "$OKF_HAVE_PY" -eq 0 ] || drivers="run_sh run_py"
    cfg="$WORKDIR/cfg.collide.$$"
    write_taxonomy "$cfg" "file:t.md = -d"
    for driver in $drivers; do
        root="$(fresh_bundle "$WORKDIR")"
        write_concept "$root" "x/t.md" 'from x'
        write_concept "$root" "y/t.md" 'from y'
        OKF_MIGRATE_CONFIG_DIR="$cfg" "$driver" apply "$root" \
            --transform move-concept --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$driver: the apply succeeds"
        assert_equals "from x" "$(command cat "$root/-d/t.md" 2>/dev/null)" \
            "$driver: the first concept takes the destination"
        assert_equals "from y" "$(command cat "$root/y/t.md" 2>/dev/null)" \
            "$driver: the second stays where it was"
    done
}

# assert_index_line_becomes INDEX LINE EXPECTED RULES... — one apply over a.md,
# t.md and an INDEX holding only LINE turns that line into EXPECTED in each
# runtime, a second apply changes nothing, and both runtimes print the same plan
# and write the same tree.
# Leaves the last bundle's root in APPLIED_ROOT.
assert_index_line_becomes() {
    local index="$1" line="$2" expected="$3" drivers="run_sh" driver cfg once plan_sh="" tree_sh=""
    shift 3
    [ "$OKF_HAVE_PY" -eq 0 ] || drivers="run_sh run_py"
    cfg="$WORKDIR/cfg.line.$$"
    write_taxonomy "$cfg" "$@"
    for driver in $drivers; do
        APPLIED_ROOT="$(fresh_bundle "$WORKDIR")"
        write_concept "$APPLIED_ROOT" "$index" "$line"
        write_concept "$APPLIED_ROOT" "a.md" 'a'
        write_concept "$APPLIED_ROOT" "t.md" 't'

        OKF_MIGRATE_CONFIG_DIR="$cfg" "$driver" plan "$APPLIED_ROOT" --transform move-concept
        OKF_OUT="${OKF_OUT//"$APPLIED_ROOT"/}"
        [ -n "$plan_sh" ] || plan_sh="$OKF_OUT"
        assert_equals "$plan_sh" "$OKF_OUT" "$driver: the plan matches the other runtime"

        OKF_MIGRATE_CONFIG_DIR="$cfg" "$driver" apply "$APPLIED_ROOT" \
            --transform move-concept --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$driver: the first apply succeeds"
        assert_equals "$expected" "$(command cat "$APPLIED_ROOT/$index")" \
            "$driver: every moved link in $index is repointed"
        once="$(tree_digest "$APPLIED_ROOT")"
        [ -n "$tree_sh" ] || tree_sh="$once"
        assert_equals "$tree_sh" "$once" "$driver: the tree matches the other runtime"

        OKF_MIGRATE_CONFIG_DIR="$cfg" "$driver" apply "$APPLIED_ROOT" \
            --transform move-concept --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$driver: the second apply succeeds"
        assert_equals "$once" "$(tree_digest "$APPLIED_ROOT")" \
            "$driver: the second run changes nothing"
    done
}

test_every_mover_on_an_index_line_is_repointed() {
    assert_index_line_becomes "index-golem.md" \
        '- [A](a.md) and [T](t.md) - h' \
        '- [A](ops/index.md) and [T](golem/index.md) - h' \
        "file:a.md = ops" "index:index-golem.md = golem" "file:*.md = core"
    assert_file_exists "$APPLIED_ROOT/ops/a.md" "a.md is in ops/"
    assert_file_exists "$APPLIED_ROOT/golem/t.md" "t.md stays in golem/ after two runs"
    # One destination for both, the second link rooted and padded.
    assert_index_line_becomes "index-golem.md" \
        '- [A](a.md) and [T]( /t.md ) - h' \
        '- [A](golem/index.md) and [T](golem/index.md) - h' \
        "index:index-golem.md = golem"
    # Each gets its own entry, and the two runtimes' trees were compared above.
    assert_equals "# golem

- [A](a.md) and T - h
- A and [T](t.md) - h" "$(command cat "$APPLIED_ROOT/golem/index.md")" "one entry per concept"
    assert_no_index_defects
}

test_a_nested_index_is_repointed_relative_to_itself() {
    assert_index_line_becomes "sub/index.md" \
        '- [T](../t.md) and [A](/a.md) - h' \
        '- [T](../golem/index.md) and [A](deep/index.md) - h' \
        "file:t.md = golem" "file:a.md = sub/deep"
    assert_file_exists "$APPLIED_ROOT/sub/../golem/index.md" "the first link resolves"
    assert_file_exists "$APPLIED_ROOT/sub/deep/index.md" "the second link resolves"
}

test_the_destination_index_lists_an_arrival_it_already_named_once() {
    assert_index_line_becomes "golem/index.md" \
        '- [T](../t.md) - h' '- [T](t.md) - h' "file:t.md = golem"
    assert_index_line_becomes "golem/index.md" \
        '- [T](/t.md) - h' '- [T](/golem/t.md) - h' "file:t.md = golem"
    assert_index_line_becomes "golem/index.md" \
        $'- [T]( ../t.md\t) - h' '- [T](t.md) - h' "file:t.md = golem"
}

test_a_redundant_spelling_of_the_target_changes_nothing() {
    local target
    for target in "./golem" "golem/." "x/../golem"; do
        assert_index_line_becomes "sub/index.md" \
            '- [T](../t.md) - h' '- [T](../golem/index.md) - h' "file:t.md = $target"
        assert_file_exists "$APPLIED_ROOT/golem/t.md" "$target lands in golem/"
        assert_index_line_becomes "golem/index.md" \
            '- [T](../t.md) - h' '- [T](t.md) - h' "file:t.md = $target"
        assert_no_index_defects
    done
}

test_a_move_to_the_bundle_root_names_the_concept_directly() {
    assert_bundle_moves \
        $'MEMORY.md\t- [T](sub/t.md) - h\nsub/t.md\tt' \
        $'MEMORY.md\t- [T](t.md) - h\nt.md\tt' "file:t.md = ."
    assert_equals "MEMORY.md
t.md" "$(cd "$APPLIED_ROOT" && command find . -type f | command sed 's|^\./||' | LC_ALL=C command sort)" \
        "no directory index is created"
}

test_bash_normalizes_a_path_as_python_does() {
    local path expected got
    # Expected values are os.path.normpath's.
    while read -r path expected; do
        got="$(command bash -c '. "$0/transforms.sh"; . "$0/moves.sh"; normalize_rel "$1"' \
            "$SKILL_DIR" "$path")"
        assert_equals "$expected" "$got" "normalize_rel $path"
    done <<'EOF'
./golem/t.md golem/t.md
x/../golem/./t.md golem/t.md
../../a ../../a
../../../a ../../../a
a/../../../b ../../b
../a/../../b ../../b
EOF
}

test_a_code_sample_in_a_copied_line_is_matched_by_run_length() {
    local line
    # Each sample keeps its link; only the prose link after it becomes a label.
    for line in '``[S](s.md)``' '`` ` [S](s.md) ``' '`` a ` [S](s.md) `'; do
        assert_index_line_becomes "index-golem.md" \
            "- [T](t.md) $line [A](a.md)" "- [T](golem/index.md) $line [A](a.md)" \
            "file:t.md = golem"
        assert_equals "# golem

- [T](t.md) $line A" "$(command cat "$APPLIED_ROOT/golem/index.md")" "the sample $line is kept"
    done
    # An unclosed run is prose, and a span closing inside the link does not hold it.
    assert_index_line_becomes "index-golem.md" \
        '- [T](t.md) `` a ` [A](a.md) b' '- [T](golem/index.md) `` a ` [A](a.md) b' \
        "file:t.md = golem"
    assert_equals '# golem

- [T](t.md) `` a ` A b' "$(command cat "$APPLIED_ROOT/golem/index.md")" "an unclosed run is prose"
    assert_index_line_becomes "index-golem.md" \
        '- [T](t.md) `a [A`](a.md) b' '- [T](golem/index.md) `a [A`](a.md) b' \
        "file:t.md = golem"
    assert_equals '# golem

- [T](t.md) `a A` b' "$(command cat "$APPLIED_ROOT/golem/index.md")" "a link is not split by a span"
}

# assert_no_index_defects — the real validator finds no dangling or multiply
# indexed concept in APPLIED_ROOT.
assert_no_index_defects() {
    [ "$OKF_HAVE_PY" -eq 1 ] || return 0
    validator_rows "$APPLIED_ROOT"
    assert_true "[ '$OKF_LISTED' -gt 0 ]" "the validator had files to read"
    assert_not_contains "$OKF_ROWS" "memory-dangling-index" "no index line dangles"
    assert_not_contains "$OKF_ROWS" "memory-multi-index" "no concept is in two indexes"
}

test_a_copied_line_names_only_its_own_concept() {
    # Two movers with different destinations.
    assert_index_line_becomes "index-golem.md" \
        '- [A](a.md) and [T](t.md) - h' \
        '- [A](ops/index.md) and [T](golem/index.md) - h' \
        "file:a.md = ops" "file:t.md = golem"
    assert_contains "$(command cat "$APPLIED_ROOT/ops/index.md")" "- [A](a.md) and T - h" \
        "ops/index.md links only its own concept"
    assert_contains "$(command cat "$APPLIED_ROOT/golem/index.md")" "- A and [T](t.md) - h" \
        "golem/index.md links only its own concept"
    assert_no_index_defects
    # A stationary concept first, then the mover.
    assert_index_line_becomes "index-golem.md" \
        '- [A](a.md) and [T](t.md) - h' \
        '- [A](a.md) and [T](golem/index.md) - h' "file:t.md = golem"
    assert_contains "$(command cat "$APPLIED_ROOT/golem/index.md")" "- A and [T](t.md) - h" \
        "golem/index.md links only its own concept"
    assert_no_index_defects
}

test_a_rewritten_link_is_never_rewritten_again() {
    # The first link's new text equals the second link's old text. No real move set
    # reaches this (an occupied destination is skipped), so call the rewriter.
    local dir="$WORKDIR/twice" out
    command mkdir -p "$dir"
    command printf '%s\n' '[x](a.md) [x](b/a.md)' >"$dir/body.md"
    command printf '%s\n' "$dir/body.md" >"$dir/list"
    command printf 'a.md\tb/a.md\nb/a.md\tc/a.md\n' >"$dir/mapping"
    out="$(OKF_MIGRATE_INDEX_NAMES="MEMORY.md" command bash -c '
        . "$0/transforms.sh"
        . "$0/moves.sh"
        rewrite_inbound_links "$1" "$1/list" "$1/mapping"
    ' "$SKILL_DIR" "$dir")"
    assert_contains "$out" "[x](b/a.md) [x](c/a.md)" "each link is rewritten exactly once"
}

test_a_tab_padded_link_is_repointed_like_any_other() {
    assert_index_line_becomes "index-golem.md" \
        $'- [](a.md) and [T](t.md\t) - h' \
        '- [](ops/index.md) and [T](golem/index.md) - h' \
        "file:a.md = ops" "file:t.md = golem"
}

test_a_literal_escape_in_a_hook_survives_into_a_new_index() {
    assert_index_line_becomes "index-golem.md" \
        '- [T](t.md) - matches \n and \\ literally' \
        '- [T](golem/index.md) - matches \n and \\ literally' "file:t.md = golem"
    assert_contains "$(command cat "$APPLIED_ROOT/golem/index.md")" \
        '- [T](t.md) - matches \n and \\ literally' "the created index keeps the hook as written"
}

# assert_bundle_moves FILES EXPECTED RULES... — apply over FILES (`path<TAB>body`
# rows) and compare each EXPECTED row (`path<TAB>content`, literal `\n` for a line
# break) in each runtime. The plans and trees match, and a second apply changes
# nothing. Leaves the last bundle's root in APPLIED_ROOT. The plan is in OKF_FIRST_PLAN.
assert_bundle_moves() {
    local files="$1" expected="$2" drivers="run_sh" driver cfg path body once plan_sh="" tree_sh=""
    shift 2
    [ "$OKF_HAVE_PY" -eq 0 ] || drivers="run_sh run_py"
    cfg="$WORKDIR/cfg.bundle.$$"
    write_taxonomy "$cfg" "$@"
    for driver in $drivers; do
        APPLIED_ROOT="$(fresh_bundle "$WORKDIR")"
        while IFS=$'\t' read -r path body; do
            write_concept "$APPLIED_ROOT" "$path" "$body"
        done <<<"$files"

        OKF_MIGRATE_CONFIG_DIR="$cfg" "$driver" plan "$APPLIED_ROOT" --transform move-concept
        OKF_OUT="${OKF_OUT//"$APPLIED_ROOT"/}"
        [ -n "$plan_sh" ] || plan_sh="$OKF_OUT"
        OKF_FIRST_PLAN="$plan_sh"
        assert_equals "$plan_sh" "$OKF_OUT" "$driver: the plan matches the other runtime"

        OKF_MIGRATE_CONFIG_DIR="$cfg" "$driver" apply "$APPLIED_ROOT" \
            --transform move-concept --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$driver: the first apply succeeds"
        while IFS=$'\t' read -r path body; do
            assert_equals "$(command printf '%b' "$body")" \
                "$(command cat "$APPLIED_ROOT/$path")" "$driver: $path"
        done <<<"$expected"
        once="$(tree_digest "$APPLIED_ROOT")"
        [ -n "$tree_sh" ] || tree_sh="$once"
        assert_equals "$tree_sh" "$once" "$driver: the tree matches the other runtime"

        OKF_MIGRATE_CONFIG_DIR="$cfg" "$driver" apply "$APPLIED_ROOT" \
            --transform move-concept --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$driver: the second apply succeeds"
        assert_equals "$once" "$(tree_digest "$APPLIED_ROOT")" "$driver: the second run changes nothing"
    done
}

test_co_movers_are_appended_to_an_existing_index() {
    assert_bundle_moves \
        $'index-golem.md\t- [A](a.md) and [T](t.md) - h\ngolem/index.md\t- [Z](z.md) - z\ngolem/z.md\tz\na.md\ta\nt.md\tt' \
        $'index-golem.md\t- [A](golem/index.md) and [T](golem/index.md) - h\ngolem/index.md\t- [Z](z.md) - z\\n- [A](a.md) and T - h\\n- A and [T](t.md) - h' \
        "file:a.md = golem" "file:t.md = golem"
    assert_no_index_defects
}

test_a_directory_index_omits_concepts_in_its_subdirectories() {
    # Both indexes are created, then both are appended to.
    assert_bundle_moves \
        $'MEMORY.md\t- [A](a.md) and [T](t.md) - h\na.md\ta\nt.md\tt' \
        $'golem/index.md\t# golem\\n\\n- [A](a.md) and T - h\ngolem/deep/index.md\t# golem/deep\\n\\n- A and [T](t.md) - h' \
        "file:a.md = golem" "file:t.md = golem/deep"
    assert_no_index_defects
    assert_bundle_moves \
        $'MEMORY.md\t- [A](a.md) and [T](t.md) - h\na.md\ta\nt.md\tt\ngolem/index.md\t- [Z](z.md) - z\ngolem/z.md\tz\ngolem/deep/index.md\t- [Y](y.md) - y\ngolem/deep/y.md\ty' \
        $'golem/index.md\t- [Z](z.md) - z\\n- [A](a.md) and T - h\ngolem/deep/index.md\t- [Y](y.md) - y\\n- A and [T](t.md) - h' \
        "file:a.md = golem" "file:t.md = golem/deep"
    assert_no_index_defects
}

test_arrivals_are_listed_in_destination_order() {
    # Source order (x/b.md, y/a.md) is the reverse of destination order.
    assert_bundle_moves \
        $'x/b.md\tb\ny/a.md\ta' \
        $'golem/index.md\t# golem\\n\\n- [a](a.md)\\n- [b](b.md)' \
        "dir:x = golem" "dir:y = golem"
    assert_no_index_defects
    assert_bundle_moves \
        $'x/b.md\tb\ny/a.md\ta\ngolem/index.md\t- [Z](z.md) - z\ngolem/z.md\tz' \
        $'golem/index.md\t- [Z](z.md) - z\\n- [a](a.md)\\n- [b](b.md)' \
        "dir:x = golem" "dir:y = golem"
    assert_no_index_defects
}

test_a_section_link_follows_its_concept() {
    # In an index the section link names the concept itself: golem/index.md has no
    # such heading.
    assert_bundle_moves \
        $'index-golem.md\t- [T](t.md) see [more](t.md#x)\nother.md\tsee [T](t.md#x), [R](/t.md#x) and [T](t.md)\nsub/o.md\t[T](../t.md#x)\nt.md\t[self](t.md#x)' \
        $'index-golem.md\t- [T](golem/index.md) see [more](golem/t.md#x)\nother.md\tsee [T](golem/t.md#x), [R](/golem/t.md#x) and [T](golem/t.md)\nsub/o.md\t[T](../golem/t.md#x)\ngolem/t.md\t[self](t.md#x)\ngolem/index.md\t# golem\\n\\n- [T](t.md) see [more](t.md#x)' \
        "index:index-golem.md = golem"
    assert_no_index_defects
    # So does a titled link, beside the plain link that claims the entry.
    assert_bundle_moves \
        $'index-golem.md\t- [T](t.md) see [more](t.md "M t") and [S](s.md "S")\nt.md\tt\ns.md\ts' \
        $'index-golem.md\t- [T](golem/index.md) see [more](golem/t.md "M t") and [S](s.md "S")\ngolem/index.md\t# golem\\n\\n- [T](t.md) see [more](t.md "M t") and S' \
        "file:t.md = golem"
    # From the destination index, and a section link alone claims no entry.
    assert_bundle_moves \
        $'golem/index.md\t- [more](../t.md#x) - h\nMEMORY.md\t- [part](/t.md#x) - p\nt.md\tt' \
        $'golem/index.md\t- [more](t.md#x) - h\\n- [t](t.md)\nMEMORY.md\t- [part](/golem/t.md#x) - p' \
        "file:t.md = golem"
    assert_no_index_defects
    # A `#` inside a file name is part of the path, in both runtimes.
    assert_bundle_moves \
        $'o.md\t[P](a#b.md) [s](a#b.md#x) [K](k#v.md#x)\na#b.md\t[K](k#v.md) [s](k#v.md#x)\nk#v.md\tk' \
        $'o.md\t[P](golem/a#b.md) [s](golem/a#b.md#x) [K](k#v.md#x)\ngolem/a#b.md\t[K](../k#v.md) [s](../k#v.md#x)' \
        "file:a#b.md = golem"
}

test_a_moved_concept_keeps_its_links_to_files_that_stay() {
    assert_bundle_moves \
        $'t.md\t[S](s.md) [p](./s.md#p) [R](/s.md) [P](p.png#v) [D](sub/) [Z](golem/z.md) [N](none.md) [H](#h) [W](https://x.test/s.md)\ns.md\ts\np.png\tp\nsub/k.md\tk\ngolem/z.md\tz' \
        $'golem/t.md\t[S](../s.md) [p](../s.md#p) [R](/s.md) [P](../p.png#v) [D](../sub/) [Z](z.md) [N](none.md) [H](#h) [W](https://x.test/s.md)' \
        "file:t.md = golem"
    # The destination itself and its parent, as directory links.
    assert_bundle_moves \
        $'t.md\t[B](a/b) [Bs](a/b/) [A](a) [As](a/)\na/b/z.md\tz' \
        $'a/b/t.md\t[B](.) [Bs](./) [A](..) [As](../)' \
        "file:t.md = a/b"
    # The bundle root as a directory link: from the root, from below, and into it.
    assert_bundle_moves \
        $'t.md\t[R](.) [Rs](./)\nsub/u.md\t[R](..) [Rs](../)\nsub/v.md\t[R](..) [Rs](../)' \
        $'golem/t.md\t[R](..) [Rs](../)\na/b/u.md\t[R](../..) [Rs](../../)\nv.md\t[R](.) [Rs](./)' \
        "file:t.md = golem" "file:u.md = a/b" "file:v.md = ."
    # A title is kept. A code sample keeps its text beside an identical live link,
    # and still follows a concept that moves.
    assert_bundle_moves \
        $'t.md\t[S](s.md "S t") [P](p.png  \'P\') [U](u.md#x "U") `[S](s.md)` [S](s.md) `[U](u.md)`\ns.md\ts\np.png\tp\nu.md\tu' \
        $'golem/t.md\t[S](../s.md "S t") [P](../p.png  \'P\') [U](../h/u.md#x "U") `[S](s.md)` [S](../s.md) `[U](../h/u.md)`' \
        "file:t.md = golem" "file:u.md = h"
    assert_contains "$OKF_FIRST_PLAN" "keep links valid from this file's new directory" \
        "the plan says why the moved file's links change"
    # Out of a directory: to the root, to a sibling directory, and past the bundle.
    # A bundle is $WORKDIR/case.X/.claude/memory, so four levels up from sub/ is $WORKDIR.
    command printf 'k\n' >"$WORKDIR/keep.md"
    assert_bundle_moves \
        $'sub/t.md\t[S](../s.md) [K](k.md) [D](./) [O](../../../../keep.md)\nsub/k.md\tk\ns.md\ts' \
        $'t.md\t[S](s.md) [K](sub/k.md) [D](sub/) [O](../../../keep.md)' \
        "file:t.md = ."
    assert_bundle_moves \
        $'sub/t.md\t[S](../s.md) [K](k.md) [D](./) [O](../../../../keep.md)\nsub/k.md\tk\ns.md\ts' \
        $'a/b/t.md\t[S](../../s.md) [K](../../sub/k.md) [D](../../sub/) [O](../../../../../keep.md)' \
        "file:t.md = a/b"
}

test_a_live_link_claims_the_entry_over_a_code_sample() {
    local real='- [A](a.md) - the real hook'
    local sample='- [Other](other.md) - write it as `[A](a.md)` here'
    local entry=$'golem/index.md\t# golem\\n\\n- [A](a.md) - the real hook'
    local rule="file:a.md = golem" files=$'a.md\ta\nother.md\to\nMEMORY.md\t'
    assert_bundle_moves "$files$sample"$'\n'"index-z.md"$'\t'"$real" "$entry" "$rule"
    assert_index_line_becomes "MEMORY.md" "$sample"$'\n'"$real" \
        "${sample/a.md/golem/index.md}"$'\n'"${real/a.md/golem/index.md}" "$rule"
    assert_equals $'# golem\n\n'"$real" "$(command cat "$APPLIED_ROOT/golem/index.md")" \
        "the live line is the entry though the sample comes first"
    # With no live link anywhere, the sample still names the concept.
    assert_bundle_moves "$files$sample" \
        $'golem/index.md\t# golem\\n\\n- Other - write it as `[A](a.md)` here' "$rule"
}

test_a_copied_line_keeps_its_links_to_files_that_are_not_concepts() {
    # A directory, the parent, an image with a section and a title, a rooted link, a
    # missing file, a URL and a code sample.
    assert_bundle_moves \
        $'MEMORY.md\t- [T](t.md) see [d](sub/) [up](..) [p](p.png#v "P") [r](/p.png) [n](no.png) [w](https://x.test/p.png) `[p](p.png)` [p](p.png)\nt.md\tt\np.png\tp\nsub/k.md\tk' \
        $'MEMORY.md\t- [T](golem/index.md) see [d](sub/) [up](..) [p](p.png#v "P") [r](/p.png) [n](no.png) [w](https://x.test/p.png) `[p](p.png)` [p](p.png)\ngolem/index.md\t# golem\\n\\n- [T](t.md) see [d](../sub/) [up](../..) [p](../p.png#v "P") [r](/p.png) [n](no.png) [w](https://x.test/p.png) `[p](p.png)` [p](../p.png)' \
        "file:t.md = golem"
    assert_no_index_defects
    # Appended two levels down, from a nested index.
    assert_bundle_moves \
        $'sub/index.md\t- [T](t.md) see [d](./) [p](../p.png)\nsub/t.md\tt\np.png\tp\na/b/index.md\t- [Z](z.md) - z\na/b/z.md\tz' \
        $'a/b/index.md\t- [Z](z.md) - z\\n- [T](t.md) see [d](../../sub/) [p](../../p.png)' \
        "file:t.md = a/b"
}

# assert_no_orphan — the validator reports no orphan in APPLIED_ROOT.
assert_no_orphan() {
    [ "$OKF_HAVE_PY" -eq 1 ] || return 0
    validator_rows "$APPLIED_ROOT"
    assert_true "[ '$OKF_LISTED' -gt 0 ]" "the validator had files to read"
    assert_not_contains "$OKF_ROWS" "memory-orphan" "every concept is named by an index"
}

test_a_titled_link_claims_the_entry_when_no_plain_link_does() {
    local rule="file:t.md = golem"
    # The hook moves. The entry's own link drops the title, and nothing else does.
    assert_bundle_moves \
        $'MEMORY.md\t- [T](t.md "T") - hook, [p](p.png "P")\nt.md\tt\np.png\tp' \
        $'MEMORY.md\t- [T](golem/t.md "T") - hook, [p](p.png "P")\ngolem/index.md\t# golem\\n\\n- [T](t.md) - hook, [p](../p.png "P")' \
        "$rule"
    assert_no_index_defects
    assert_no_orphan
    # A single-quoted title, with padding around it.
    assert_bundle_moves \
        $'MEMORY.md\t- [T]( t.md  \'T\' ) - hook\nt.md\tt' \
        $'golem/index.md\t# golem\\n\\n- [T](t.md) - hook' "$rule"
    # It ranks below a plain link and above a code sample, whatever the order.
    assert_bundle_moves \
        $'MEMORY.md\t- [T](t.md "T") - titled\nindex-z.md\t- [T](t.md) - plain\nt.md\tt' \
        $'golem/index.md\t# golem\\n\\n- [T](t.md) - plain' "$rule"
    assert_bundle_moves \
        $'MEMORY.md\t- write `[T](t.md)` here\nindex-z.md\t- [T](t.md "T") - titled\nt.md\tt' \
        $'golem/index.md\t# golem\\n\\n- [T](t.md) - titled' "$rule"
    # With a section, or in a code sample, it claims nothing.
    assert_bundle_moves \
        $'MEMORY.md\t- [T](t.md#x "T") and `[T](t.md "T")` - h\nt.md\tt' \
        $'golem/index.md\t# golem\\n\\n- [t](t.md)' "$rule"
    # A `)` in the title does not end the link.
    assert_bundle_moves \
        $'MEMORY.md\t- [T](t.md "T (old)") - h\nt.md\tt' \
        $'MEMORY.md\t- [T](golem/t.md "T (old)") - h\ngolem/index.md\t# golem\\n\\n- [T](t.md) - h' "$rule"
    # In the destination index the line is already there, so it is not copied.
    assert_bundle_moves \
        $'golem/index.md\t- [T](../t.md "T") - h\nt.md\tt' \
        $'golem/index.md\t- [T](t.md "T") - h\\n- [t](t.md)' "$rule"
}

# Every case holds a `)` in a title (#1762). O is the link that must vanish whole.
test_a_title_holding_a_parenthesis_is_read_whole() {
    local title want
    for title in $'\t"x (y)"' '"x (y)"' "'x (y)'" '"it'"'"'s (y)"' '"q \" (y)"' '"(y) \\"' '")" '; do
        # The expected text goes through printf %b, so its backslashes are doubled.
        want="$(command printf '%s' "$title" | command sed 's/\\/&&/g')"
        assert_bundle_moves \
            $'MEMORY.md\t- [T](t.md) and [O](o.md '"$title"$') - h\nt.md\tt\no.md\to' \
            $'MEMORY.md\t- [T](golem/index.md) and [O](o.md '"$want"$') - h\ngolem/index.md\t# golem\\n\\n- [T](t.md) and O - h' \
            "file:t.md = golem"
        assert_no_index_defects
    done
    # An unclosed title, or text after it, leaves the link ending at the first `)`.
    assert_bundle_moves \
        $'MEMORY.md\t- [T](t.md) [O](o.md "x) [P](o.md "y" z) - h\nt.md\tt\no.md\to' \
        $'golem/index.md\t# golem\\n\\n- [T](t.md) O P - h' \
        "file:t.md = golem"
    # So does one whose last character is a backslash, which escapes nothing.
    assert_bundle_moves \
        $'MEMORY.md\t- [T](t.md) [O](o.md "x) h\\\nt.md\tt\no.md\to' \
        $'golem/index.md\t# golem\\n\\n- [T](t.md) O h\\\\' \
        "file:t.md = golem"
}
