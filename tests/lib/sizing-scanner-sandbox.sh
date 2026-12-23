# shellcheck shell=bash
# Shared scratch dir + scanner drivers for the review-lens sizing suite (#1630).
#
# Sourced by tests/validate-sizing-scanner.sh BEFORE its fragments under
# tests/validate-sizing-scanner/. The entry point defines SIZING_SH / SIZING_PY
# (the two scanner paths) and sources tests/lib/harness.sh first.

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

# make_py_file PATH NDEFS — a Python file with NDEFS trivial top-level defs.
# Each def contributes 2 production lines, so production LOC ~= 2 * NDEFS. Sized
# by parameter rather than by a fixed fixture so a threshold change here is a
# one-number edit rather than a fixture rewrite.
make_py_file() {
    local path="$1" ndefs="$2" i
    : >"$path"
    i=0
    while [ "$i" -lt "$ndefs" ]; do
        command printf 'def unit_%d(x):\n    return x + %d\n' "$i" "$i" >>"$path"
        i=$((i + 1))
    done
}

# make_numstat PATH FILE ADDED — a one-row `git diff --numstat` sidecar.
make_numstat() {
    command printf '%s\t0\t%s\n' "$3" "$2" >"$1"
}

# run_scan FILE_LIST [NUMSTAT] — run BOTH impls and leave the output in the
# GLOBAL `SCAN_OUT`, with parity recorded in `SCAN_PARITY` ("ok" | "drift").
#
# WHY A GLOBAL AND NOT AN ECHO. The obvious shape — capturing the helper in a
# command substitution, with the parity assertion inside it — is BROKEN here:
# command substitution runs the helper in a SUBSHELL, so an assertion that flips
# TEST_STATUS flips it in a child process that then exits. The parent's counters
# never see it and the parity check is silently inert — it can never fail, which
# is indistinguishable from always passing. (Found by the mutation round: a
# tampered decline-reason produced genuine bash/python drift and this suite
# stayed green.) Assigning to a global keeps every assertion in the caller's
# shell, where TEST_STATUS is real.
run_scan() {
    local list="$1" numstat="${2:-}" py_out
    SCAN_PARITY="ok"
    SCAN_OUT="$(SIZING_FORCE_BASH=1 command bash "$SIZING_SH" "$list" $numstat 2>&1 || true)"
    if [ "$HAVE_PY" = "1" ]; then
        py_out="$(command python3 "$SIZING_PY" "$list" $numstat 2>&1 || true)"
        [ "$SCAN_OUT" = "$py_out" ] || SCAN_PARITY="drift"
        SCAN_PY_OUT="$py_out"
    fi
}

# assert_parity — every case asserts bash==python for free. Called in the test
# body (NOT inside run_scan) so the failure lands in the caller's TEST_STATUS.
assert_parity() {
    [ "$HAVE_PY" = "1" ] || return 0
    if [ "$SCAN_PARITY" != "ok" ]; then
        _fail "bash and python impls disagree (parity drift)" \
            "The TSV contract is the language boundary — a port is a drop-in only while the output matches." \
            "bash: $SCAN_OUT" "python: $SCAN_PY_OUT"
    fi
}
