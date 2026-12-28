# shellcheck shell=bash
# Check 2, unit preservation, over the default Python split, plus the
# mixed-case extension arms (#754).
#
# Split-verify suite fragment (#1499), sourced by tests/validate-split-verify.sh.

# --- check 2: unit preservation ----------------------------------------------
test_lost_unit_is_detected() {
    setup_code_fixtures
    run_verify "$ORIG" "$KEPT" "$LOSSY"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" "a dropped top-level unit is reported"
    assert_contains "$VERIFY_OUT" "parse_body" "the report NAMES the unit that went missing"
    assert_not_contains "$VERIFY_OUT" "split-verified" "a lossy split is not reported as verified"
}

# More lost names than a pipe buffer holds (64 KiB on Linux and macOS), so a reader
# that stops at five always SIGPIPEs the writer. With a short list that was a rare
# race that ended the bash scan before this row (#1839).
test_long_lost_list_is_still_reported() {
    local orig="$WORKDIR/long-orig.py" kept="$WORKDIR/long-kept.py" pad
    pad="$(command printf '%0110d' 0)"
    command awk -v pad="$pad" 'BEGIN {
        for (i = 0; i < 1200; i++) printf "def unit_%04d_%s(x):\n    return x\n", i, pad
    }' >"$orig"
    command printf 'X = 1\n' >"$kept"
    run_verify "$orig" "$kept"
    assert_parity
    assert_contains "$VERIFY_OUT" "1200 top-level unit(s) present before the split are absent after: unit_0000_" \
        "a lost list larger than the pipe buffer is still reported (#1839)"
    assert_contains "$VERIFY_OUT" "unit_0004_${pad} (+1195 more)" \
        "the long list shows its first five names and counts the rest (#1839)"
}

test_sound_split_verifies() {
    setup_code_fixtures
    run_verify "$ORIG" "$KEPT" "$MOVED"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" "a sound split is reported as non-lossy"
    assert_not_contains "$VERIFY_OUT" "split-unit-lost" "a sound split reports no lost units"
    assert_not_contains "$VERIFY_OUT" "split-fanin-dangling" "a sound split reports no dangling callers"
}

# --- Mixed-case extensions (#754) --------------------------------------------
# Every fixture above is lower-case, so this tool's `lang_of` was exercised in
# exactly one spelling. It matched the extension LITERALLY in a `case` while
# split-verify.py lowercased before the EXT_LANG lookup, so `Orig.PY` resolved
# to py under python and to NO LANGUAGE under bash.
#
# That is not a cosmetic label: `ORIG_LANG` feeds both `production_loc` and
# `unit_names`, so under bash a mixed-case original had ZERO extractable units —
# and a tool whose entire job is proving no unit was lost then had nothing to
# compare. It reported a lossy split as fine. Silent, exit 0.
#
# split-verify is deliberately OUT of validate-python-ports.sh's corpus (its argv
# is `<original> <post-split> [results...]`, not a file list), so its parity is
# asserted here per-case — which is exactly why the corpus fixture added in #754
# could not reach it, and why this case has to exist separately. Found by the
# mutation round, not by inspection: with only the corpus fixture, reverting this
# file's ts arm to a literal `case` left the whole suite green.
#
# BOTH arms are needed. The sound arm alone would pass on a broken tool that
# found no units at all (nothing lost because nothing seen), so the LOSSY arm is
# what gives the pair teeth, and the sound arm is what proves the tool is not
# simply reporting loss unconditionally.
setup_mixed_case_fixtures() {
    MC_ORIG="$WORKDIR/Orig.PY"
    {
        command printf 'def parse_entry(x):\n    return x + 1\n\n'
        command printf 'def parse_header(x):\n    return x + 2\n\n'
        command printf 'def parse_body(x):\n    return x + 3\n\n'
        command printf 'def render_all(x):\n    return parse_entry(x) + parse_header(x) + parse_body(x)\n'
    } >"$MC_ORIG"

    MC_KEPT="$WORKDIR/Orig-kept.PY"
    {
        command printf 'from parse import parse_entry, parse_header, parse_body\n\n'
        command printf 'def render_all(x):\n    return parse_entry(x) + parse_header(x) + parse_body(x)\n'
    } >"$MC_KEPT"

    MC_MOVED="$WORKDIR/Parse.PY"
    {
        command printf 'def parse_entry(x):\n    return x + 1\n\n'
        command printf 'def parse_header(x):\n    return x + 2\n\n'
        command printf 'def parse_body(x):\n    return x + 3\n'
    } >"$MC_MOVED"

    # parse_body dropped on the way out.
    MC_LOSSY="$WORKDIR/Parse-lossy.PY"
    {
        command printf 'def parse_entry(x):\n    return x + 1\n\n'
        command printf 'def parse_header(x):\n    return x + 2\n'
    } >"$MC_LOSSY"
}

test_mixed_case_lost_unit_is_detected() {
    setup_mixed_case_fixtures
    run_verify "$MC_ORIG" "$MC_KEPT" "$MC_LOSSY"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-unit-lost" \
        "mixed-case: a dropped unit in an .PY split is reported (#754)"
    assert_contains "$VERIFY_OUT" "parse_body" \
        "mixed-case: the report NAMES the unit that went missing (#754)"
}

test_mixed_case_sound_split_verifies() {
    setup_mixed_case_fixtures
    run_verify "$MC_ORIG" "$MC_KEPT" "$MC_MOVED"
    assert_parity
    assert_contains "$VERIFY_OUT" "split-verified" \
        "mixed-case: a sound .PY split is reported as non-lossy (#754)"
    assert_not_contains "$VERIFY_OUT" "split-unit-lost" \
        "mixed-case: a sound split reports no lost units (#754)"
}
