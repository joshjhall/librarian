# shellcheck shell=bash
# Shared scanner drivers and fixtures for tests/validate-okf-detectors.sh (#1758).
#
# Sourced by the entry point, used by its fragments in tests/okf-detectors/. The
# entry point sets SK, WORKDIR, HAVE_PY and REAL_BASH, which these read. A helper
# used by exactly ONE area stays in that area's fragment.

# The bundle root every fixture uses. Set explicitly rather than relying on the
# default so a fixture's absolute /tmp path is still "inside the bundle": the
# root matcher accepts a root nested anywhere in the path (`*/ROOT/*`), which is
# what makes an out-of-tree fixture testable at all.
FIXTURE_ROOT=".claude/memory"

# --- Scanner drivers ---------------------------------------------------------
# run_impl IMPL LIST — every row one impl emits. IMPL is "py" or "sh".
# Env overrides are passed through from the caller's environment.
run_impl() {
    local impl="$1" list="$2"
    if [ "$impl" = py ]; then
        python3 "$SK/patterns.py" "$list" 2>/dev/null
    else
        /usr/bin/env PATTERNS_FORCE_BASH=1 "$REAL_BASH" "$SK/patterns.sh" "$list" 2>/dev/null
    fi
}

# emit_rows IMPL LIST CAT — the rows one impl emits for a single category.
emit_rows() {
    local impl="$1" list="$2" cat="$3"
    OKF_BUNDLE_ROOT="${OKF_BUNDLE_ROOT-$FIXTURE_ROOT}" run_impl "$impl" "$list" |
        command awk -F '\t' -v c="$cat" '$3 == c'
}

# assert_fires LIST CAT NEEDLE MSG — the category fires (rows contain NEEDLE) in
# BOTH impls. Python side skipped (not failed) when absent.
assert_fires() {
    local list="$1" cat="$2" needle="$3" msg="$4"
    assert_contains "$(emit_rows sh "$list" "$cat")" "$needle" "$msg (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_contains "$(emit_rows py "$list" "$cat")" "$needle" "$msg (python)"
    fi
}

# assert_silent LIST CAT MSG — the category emits NOTHING in both impls.
assert_silent() {
    local list="$1" cat="$2" msg="$3"
    assert_output_empty "$(emit_rows sh "$list" "$cat")" "$msg (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_output_empty "$(emit_rows py "$list" "$cat")" "$msg (python)"
    fi
}

# assert_no_rows LIST MSG — the scanner emits NOTHING AT ALL in both impls.
# Stronger than assert_silent (which is per-category) and the shape the
# healthy-bundle fixture needs.
assert_no_rows() {
    local list="$1" msg="$2"
    assert_output_empty \
        "$(OKF_BUNDLE_ROOT="${OKF_BUNDLE_ROOT-$FIXTURE_ROOT}" run_impl sh "$list")" \
        "$msg (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_output_empty \
            "$(OKF_BUNDLE_ROOT="${OKF_BUNDLE_ROOT-$FIXTURE_ROOT}" run_impl py "$list")" \
            "$msg (python)"
    fi
}

# fresh_bundle — a unique scratch bundle root per fixture; echoes the bundle dir
# (i.e. <scratch>/.claude/memory), so a caller writes concepts straight into it.
fresh_bundle() {
    local d
    d="$(command mktemp -d "$WORKDIR/case.XXXXXX")"
    command mkdir -p "$d/$FIXTURE_ROOT"
    command printf '%s' "$d/$FIXTURE_ROOT"
}

# make_list OUTFILE PATH... — write a newline file list, echo its path.
make_list() {
    local out="$1"
    shift
    : >"$out"
    local p
    for p in "$@"; do
        command printf '%s\n' "$p" >>"$out"
    done
    command printf '%s' "$out"
}

# list_bundle BUNDLE — a file list of every *.md in BUNDLE, sorted.
list_bundle() {
    local b="$1" out="$1/../../../list.txt"
    command find "$b" -name '*.md' 2>/dev/null | command sort >"$out"
    command printf '%s' "$out"
}

# graph_bundle — a bundle with one index naming one real concept. The healthy
# baseline the graph fixtures perturb, so each asserts ONE deviation.
graph_bundle() {
    local b
    b="$(fresh_bundle)"
    command printf -- '# Index\n\n* [Kept](kept.md) - a thing\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    command printf '%s' "$b"
}
