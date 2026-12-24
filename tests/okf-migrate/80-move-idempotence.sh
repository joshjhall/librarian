# shellcheck shell=bash
# okf-migrate — move-concept idempotence across several taxonomy rules (#1725).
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
}

test_own_directory_index_does_not_route_a_concept_out() {
    # On the second run the generated golem/index.md matches the first rule.
    assert_settles_in_both "golem/t.md" \
        "index:index.md = core" "index:index-golem.md = golem"
}
