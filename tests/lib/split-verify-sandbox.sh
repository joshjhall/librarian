# shellcheck shell=bash
# Shared scratch dir, runner and fixture for the split-verify suite (#1499).
#
# Sourced by tests/validate-split-verify.sh BEFORE its fragments under
# tests/validate-split-verify/. The entry point defines VERIFY_SH / VERIFY_PY
# (the two implementations) and sources tests/lib/harness.sh first. A helper or
# fixture that only one fragment uses stays in that fragment.

# PHYSICAL path: macOS $TMPDIR is under /var, a symlink to /private/var, so
# `mktemp -d` returns /var/... while git and realpath-based code resolve the
# same dir to /private/var/... Any prefix match between the two spellings
# fails, silently dropping rows or refusing valid paths (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

HAVE_PY=0
if command -v python3 >/dev/null 2>&1 &&
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    HAVE_PY=1
fi

# run_verify ORIGINAL POST_ORIGINAL [RESULTS...] — run BOTH impls, leaving output
# in the GLOBAL `VERIFY_OUT` and parity in `VERIFY_PARITY`.
#
# A GLOBAL, not an echo: command substitution would run this in a subshell, where
# a failed assertion flips a TEST_STATUS that dies with the child and never
# reaches the parent's counters — an inert check is indistinguishable from a
# passing one. (This is not hypothetical; the sibling sizing suite shipped that
# bug and the mutation round caught it.)
run_verify() {
    local py_out
    VERIFY_PARITY="ok"
    VERIFY_OUT="$(SPLIT_VERIFY_FORCE_BASH=1 command bash "$VERIFY_SH" "$@" 2>&1 || true)"
    if [ "$HAVE_PY" = "1" ]; then
        py_out="$(command python3 "$VERIFY_PY" "$@" 2>&1 || true)"
        [ "$VERIFY_OUT" = "$py_out" ] || VERIFY_PARITY="drift"
        VERIFY_PY_OUT="$py_out"
    fi
}

assert_parity() {
    [ "$HAVE_PY" = "1" ] || return 0
    if [ "$VERIFY_PARITY" != "ok" ]; then
        _fail "bash and python impls disagree (parity drift)" \
            "The TSV contract is the language boundary — a port is a drop-in only while the output matches." \
            "bash: $VERIFY_OUT" "python: $VERIFY_PY_OUT"
    fi
}

# --- fixtures ----------------------------------------------------------------
# One original, split three ways: soundly, with a unit dropped, and with a large
# chunk dropped. Built once so every case below splits the SAME original — the
# fixtures differ only in the defect under test.
setup_code_fixtures() {
    ORIG="$WORKDIR/orig.py"
    {
        command printf 'def parse_entry(x):\n    return x + 1\n\n'
        command printf 'def parse_header(x):\n    return x + 2\n\n'
        command printf 'def parse_body(x):\n    return x + 3\n\n'
        command printf 'def render_all(x):\n    return parse_entry(x) + parse_header(x) + parse_body(x)\n'
    } >"$ORIG"

    # Sound: the parse_* family moved out, the original keeps render_all and
    # imports what it moved.
    KEPT="$WORKDIR/kept.py"
    {
        command printf 'from parse import parse_entry, parse_header, parse_body\n\n'
        command printf 'def render_all(x):\n    return parse_entry(x) + parse_header(x) + parse_body(x)\n'
    } >"$KEPT"
    MOVED="$WORKDIR/parse.py"
    {
        command printf 'def parse_entry(x):\n    return x + 1\n\n'
        command printf 'def parse_header(x):\n    return x + 2\n\n'
        command printf 'def parse_body(x):\n    return x + 3\n'
    } >"$MOVED"

    # Lossy: parse_body never made it into the destination file.
    LOSSY="$WORKDIR/parse-lossy.py"
    {
        command printf 'def parse_entry(x):\n    return x + 1\n\n'
        command printf 'def parse_header(x):\n    return x + 2\n'
    } >"$LOSSY"
}
