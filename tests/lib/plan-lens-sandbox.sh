# shellcheck shell=bash
# Shared scratch dir, fixture builders and scanner driver for the plan-lens
# sizing suite (#1308).
#
# Sourced by tests/validate-plan-lens.sh BEFORE its fragments under
# tests/plan-lens/. The entry point defines PLAN_SH / PLAN_PY (the two scanner
# paths) and sources tests/lib/harness.sh first.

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
# Each def contributes 2 production lines, so production LOC ~= 2 * NDEFS.
make_py_file() {
    local path="$1" ndefs="$2" i
    : >"$path"
    i=0
    while [ "$i" -lt "$ndefs" ]; do
        command printf 'def unit_%d(x):\n    return x + %d\n' "$i" "$i" >>"$path"
        i=$((i + 1))
    done
}

# make_md_file PATH NLINES — a prose file of NLINES lines.
make_md_file() {
    local path="$1" nlines="$2" i
    : >"$path"
    i=0
    while [ "$i" -lt "$nlines" ]; do
        command printf 'Prose line %d of the document.\n' "$i" >>"$path"
        i=$((i + 1))
    done
}

# A file that is comfortably over the 500-LOC default warning threshold.
setup_over_threshold() {
    OVER_FILE="$WORKDIR/big.py"
    make_py_file "$OVER_FILE" 320 # ~640 production LOC
    LIST="$WORKDIR/files.txt"
    command printf '%s\n' "$OVER_FILE" >"$LIST"
}

# make_estimate PATH FILE ADDED — a one-row plan-lens estimate sidecar. Two
# columns (`added<TAB>path`), the planner shape; the 3-column numstat shape is
# exercised separately by test_plan_lens_accepts_numstat_shape.
make_estimate() {
    command printf '%s\t%s\n' "$3" "$2" >"$1"
}

# run_plan FILE_LIST [ESTIMATES] — run BOTH plan-lens impls, leaving output in
# the GLOBAL `PLAN_OUT` with parity in `PLAN_PARITY`. Globals rather than
# an echoed result: a command substitution would run the parity assertion in a
# child whose TEST_STATUS the parent never sees, making the check silently inert.
run_plan() {
    local list="$1" est="${2:-}" py_out
    PLAN_PARITY="ok"
    PLAN_OUT="$(PLAN_LENS_FORCE_BASH=1 command bash "$PLAN_SH" "$list" $est 2>&1 || true)"
    if [ "$HAVE_PY" = "1" ]; then
        py_out="$(command python3 "$PLAN_PY" "$list" $est 2>&1 || true)"
        [ "$PLAN_OUT" = "$py_out" ] || PLAN_PARITY="drift"
        PLAN_PY_OUT="$py_out"
    fi
}

assert_plan_parity() {
    [ "$HAVE_PY" = "1" ] || return 0
    if [ "$PLAN_PARITY" != "ok" ]; then
        _fail "plan-lens bash and python impls disagree (parity drift)" \
            "The TSV contract is the language boundary — a port is a drop-in only while the output matches." \
            "bash: $PLAN_OUT" "python: $PLAN_PY_OUT"
    fi
}

# A file comfortably UNDER the 500-LOC warning but with little headroom left.
# 230 defs ~= 460 production LOC, so 40 LOC of headroom against the 500 warning.
setup_near_budget() {
    NEAR_FILE="$WORKDIR/near.py"
    make_py_file "$NEAR_FILE" 230
    PLAN_LIST="$WORKDIR/plan-files.txt"
    command printf '%s\n' "$NEAR_FILE" >"$PLAN_LIST"
}
