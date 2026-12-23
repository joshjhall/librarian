# shellcheck shell=bash
# Rust and Go segmenters (#727): units are verified by name, an impl by its
# type and a method by its receiver.
#
# Split-verify suite fragment (#1499), sourced by tests/validate-split-verify.sh.

# --- checks 2/3 over the Rust and Go segmenters (#727) -----------------------
# The 10-units.sh cases drive .py fixtures, so split-verify's OWN use of unit_name
# was exercised for one language only. The rs/go arms are the most-edited lines
# in the shared unit-segmenters-awk region, and the sync gate that covers them
# is a DRIFT detector, not a behavior detector: three copies wrong in the same
# way still compare equal ([[parity-gate-hides-shared-defect]]). These two cases
# pin the behavior here, where the region is actually consumed.

test_rust_split_is_verified_by_unit_name() {
    local orig kept moved lossy
    orig="$WORKDIR/rs-orig.rs"
    {
        command printf 'pub fn render_all(x: u32) -> u32 {\n    parse_entry(x)\n}\n\n'
        command printf 'pub fn parse_entry(x: u32) -> u32 {\n    x + 1\n}\n\n'
        command printf 'impl Display for Doc {\n    fn fmt(&self) -> R {\n        w()\n    }\n}\n'
    } >"$orig"

    kept="$WORKDIR/rs-kept.rs"
    {
        command printf 'use parse::parse_entry;\n\n'
        command printf 'pub fn render_all(x: u32) -> u32 {\n    parse_entry(x)\n}\n'
    } >"$kept"

    # The impl block moves as ONE unit — the granularity decision #727 records.
    # Its unit name is the TYPE (`Doc`), not the trait, so a regression that
    # reverted to trait-capture would look for `Display` and report it lost.
    moved="$WORKDIR/rs-parse.rs"
    {
        command printf 'pub fn parse_entry(x: u32) -> u32 {\n    x + 1\n}\n\n'
        command printf 'impl Display for Doc {\n    fn fmt(&self) -> R {\n        w()\n    }\n}\n'
    } >"$moved"

    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "rust: a sound impl/fn split verifies clean"

    # Lossy: the impl block never reached the destination.
    lossy="$WORKDIR/rs-lossy.rs"
    command printf 'pub fn parse_entry(x: u32) -> u32 {\n    x + 1\n}\n' >"$lossy"

    run_verify "$orig" "$kept" "$lossy"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "rust: a dropped impl block is detected as a lost unit"
    assert_contains "$VERIFY_OUT" "Doc" \
        "rust: the lost impl is NAMED by its type, not by its trait"
}

test_go_method_split_is_verified_by_receiver_name() {
    local orig kept moved lossy
    orig="$WORKDIR/go-orig.go"
    {
        command printf 'package app\n\n'
        command printf 'func MainEntry(s string) string {\n\treturn s\n}\n\n'
        command printf 'func (r *Repo) GetOne(id string) string {\n\treturn id\n}\n\n'
        command printf 'func (r *Repo) PutOne(id string) error {\n\treturn nil\n}\n'
    } >"$orig"

    kept="$WORKDIR/go-kept.go"
    {
        command printf 'package app\n\n'
        command printf 'func MainEntry(s string) string {\n\treturn s\n}\n'
    } >"$kept"

    moved="$WORKDIR/go-repo.go"
    {
        command printf 'package app\n\n'
        command printf 'func (r *Repo) GetOne(id string) string {\n\treturn id\n}\n\n'
        command printf 'func (r *Repo) PutOne(id string) error {\n\treturn nil\n}\n'
    } >"$moved"

    run_verify "$orig" "$kept" "$moved"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "go: a sound receiver-method split verifies clean"

    # Lossy: PutOne never reached the destination. Before #727 methods were
    # INVISIBLE to unit_name, so neither method was a unit and this loss was
    # undetectable — the split would have verified clean.
    lossy="$WORKDIR/go-lossy.go"
    {
        command printf 'package app\n\n'
        command printf 'func (r *Repo) GetOne(id string) string {\n\treturn id\n}\n'
    } >"$lossy"

    run_verify "$orig" "$kept" "$lossy"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "go: a dropped receiver method is detected as a lost unit"
    assert_contains "$VERIFY_OUT" "Repo_PutOne" \
        "go: the lost method is NAMED receiver-first, proving the receiver join"
}
