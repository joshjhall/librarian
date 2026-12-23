# shellcheck shell=bash
# workflow Python tools corpus — python coverage fixtures (issue #748).
#
# Fixtures for the shipped Python tools that are NOT named patterns.py and so
# were never reached by the glob-driven corpus:
#
#   ship-issue/sizing.py             the review-lens size scanner
#   ship-issue/split-verify.py       proves a decomposition lost nothing
#
# The scripts/ tools and plan-lens.py moved to pytest (#1409, #1414, #1639) and
# need no fixture here.
#
# Sourced by tests/coverage-python.sh, which creates WORKDIR and its EXIT trap
# BEFORE this file. This fragment only BUILDS FIXTURES and exports the path-list
# variables the driver section then feeds to the tools under `coverage run`.
#
# The fixture SHAPES are deliberately the ones the behavioral gates already
# build — validate-sizing-scanner.sh's def-per-two-lines Python file and
# `added<TAB>0<TAB>path` numstat row, validate-split-verify.sh's parse_*/render_all
# original and its three splits. Same shapes, not a second
# drifting set (#748 AC3): a corpus that invents its own inputs stops resembling what the gates pin, and then measures code paths
# nothing asserts about.
#
# NOTE: unlike the tests/ fragments, nothing here asserts — coverage-python.sh is
# a Codecov driver, not a test suite. The behavioural gates for these tools are
# tests/validate-sizing-scanner.sh and
# tests/validate-split-verify.sh; this corpus is kept in lockstep with them.

# The path-list / fixture-path variables below are the corpus's EXPORT surface:
# they are read by the driver loop in tests/coverage-python.sh, which sources
# this file. shellcheck analyses one file at a time and so cannot see those uses.
# shellcheck disable=SC2034  # consumed by the driver in tests/coverage-python.sh

WFDIR="$WORKDIR/workflow-tools"
mkdir -p "$WFDIR/agents" "$WFDIR/skills/big" "$WFDIR/docs"

# --- helper: a Python file with N trivial top-level defs (~2 LOC each) -------
# Mirrors make_py_file in tests/validate-sizing-scanner.sh.
_wf_make_py() {
    _wf_path="$1"
    _wf_n="$2"
    _wf_i=0
    : >"$_wf_path"
    while [ "$_wf_i" -lt "$_wf_n" ]; do
        printf 'def unit_%d(x):\n    return x + %d\n' "$_wf_i" "$_wf_i" >>"$_wf_path"
        _wf_i=$((_wf_i + 1))
    done
    unset _wf_path _wf_n _wf_i
}

# =============================================================================
# sizing.py — the review-lens size scanner
# =============================================================================
#
# Three sizes so the lens reaches every disposition:
#   OVER  (~640 LOC)  over the 500/700 py budget           -> flagged
#   NEAR  (~320 LOC)  UNDER budget                         -> silent
#   SMALL (~20 LOC)   well under                           -> the early-return
_wf_make_py "$WFDIR/over.py" 320
_wf_make_py "$WFDIR/near.py" 160
_wf_make_py "$WFDIR/small.py" 10

# Classified prose (#724): an agents/*.md carries its OWN 250/400 budget, not the
# generic md pair — the bloat_spec classification arm. A skills/**/SKILL.md and a
# plain doc drive the other two classifications.
_wf_i=0
: >"$WFDIR/agents/big-agent.md"
while [ "$_wf_i" -lt 300 ]; do
    printf 'Line %d of an oversized agent definition.\n' "$_wf_i" >>"$WFDIR/agents/big-agent.md"
    _wf_i=$((_wf_i + 1))
done
: >"$WFDIR/skills/big/SKILL.md"
_wf_i=0
while [ "$_wf_i" -lt 120 ]; do
    printf 'Line %d of a skill body.\n' "$_wf_i" >>"$WFDIR/skills/big/SKILL.md"
    _wf_i=$((_wf_i + 1))
done
: >"$WFDIR/docs/guide.md"
_wf_i=0
while [ "$_wf_i" -lt 60 ]; do
    printf 'Line %d of ordinary documentation prose.\n' "$_wf_i" >>"$WFDIR/docs/guide.md"
    _wf_i=$((_wf_i + 1))
done
unset _wf_i

# The scan lists.
SIZING_LIST="$WFDIR/sizing-list.txt"
{
    printf '%s\n' "$WFDIR/over.py"
    printf '%s\n' "$WFDIR/near.py"
    printf '%s\n' "$WFDIR/small.py"
    printf '%s\n' "$WFDIR/agents/big-agent.md"
    printf '%s\n' "$WFDIR/skills/big/SKILL.md"
    printf '%s\n' "$WFDIR/docs/guide.md"
    # A leading-blank + ghost path drive the empty-token and isfile()==False
    # skip arms, the same way the loop-port lists do.
    printf '\n'
    printf '%s\n' "$WFDIR/ghost-never-created.py"
    # That ghost is a zero-line record in measure mode (#1279). A listed DIRECTORY
    # exists but is not a file -> the non-regular-path skip.
    printf '%s\n' "$WFDIR/agents"
} >"$SIZING_LIST"

# An unreadable file that passes isfile() -> the per-file OSError read arm.
SIZING_UNREAD="$WFDIR/unreadable.py"
_wf_make_py "$SIZING_UNREAD" 12
chmod 000 "$SIZING_UNREAD" 2>/dev/null || true
SIZING_UNREAD_LIST="$WFDIR/sizing-unread-list.txt"
printf '%s\n' "$SIZING_UNREAD" >"$SIZING_UNREAD_LIST"

# A list PATH that does not exist -> the file-list-not-found (OSError) arm.
SIZING_NOFILE_LIST="$WFDIR/sizing-nonexistent-XYZ.txt"

# An EMPTY list -> the empty-list early-return arm.
SIZING_EMPTY_LIST="$WFDIR/sizing-empty.txt"
: >"$SIZING_EMPTY_LIST"

# numstat sidecar, `added<TAB>deleted<TAB>path` (make_numstat in the gate).
# BIG growth on the over-budget file -> the blocking/crossed disposition.
SIZING_NUMSTAT_BIG="$WFDIR/numstat-big.txt"
{
    printf '600\t0\t%s\n' "$WFDIR/over.py"
    printf '300\t0\t%s\n' "$WFDIR/agents/big-agent.md"
} >"$SIZING_NUMSTAT_BIG"

# TRIVIAL growth on the same file -> the "pre-existing debt, not this PR's" arm,
# which is the disposition that distinguishes this lens from check-decomposition.
SIZING_NUMSTAT_TRIVIAL="$WFDIR/numstat-trivial.txt"
printf '1\t0\t%s\n' "$WFDIR/over.py" >"$SIZING_NUMSTAT_TRIVIAL"

# A numstat naming a file NOT in the scan list -> the unmatched-row arm.
SIZING_NUMSTAT_ORPHAN="$WFDIR/numstat-orphan.txt"
printf '50\t0\t%s\n' "$WFDIR/not-in-list.py" >"$SIZING_NUMSTAT_ORPHAN"

# =============================================================================
# split-verify.py — <original> <post-split> [results...]
# =============================================================================
#
# The parse_*/render_all original from tests/validate-split-verify.sh, split
# three ways: soundly, with a unit dropped, and with the fan-in left dangling.
SPLIT_ORIG="$WFDIR/split-orig.py"
{
    printf 'def parse_entry(x):\n    return x + 1\n\n'
    printf 'def parse_header(x):\n    return x + 2\n\n'
    printf 'def parse_body(x):\n    return x + 3\n\n'
    printf 'def render_all(x):\n    return parse_entry(x) + parse_header(x) + parse_body(x)\n'
} >"$SPLIT_ORIG"

# Sound split: the parse_* family moved out, the original keeps render_all and
# imports what it moved -> split-verified.
SPLIT_KEPT="$WFDIR/split-kept.py"
{
    printf 'from parse import parse_entry, parse_header, parse_body\n\n'
    printf 'def render_all(x):\n    return parse_entry(x) + parse_header(x) + parse_body(x)\n'
} >"$SPLIT_KEPT"
SPLIT_MOVED="$WFDIR/split-parse.py"
{
    printf 'def parse_entry(x):\n    return x + 1\n\n'
    printf 'def parse_header(x):\n    return x + 2\n\n'
    printf 'def parse_body(x):\n    return x + 3\n'
} >"$SPLIT_MOVED"

# Lossy split: parse_body vanished entirely -> split-unit-lost (+ loc-drift).
SPLIT_LOSSY="$WFDIR/split-lossy.py"
{
    printf 'def parse_entry(x):\n    return x + 1\n\n'
    printf 'def parse_header(x):\n    return x + 2\n'
} >"$SPLIT_LOSSY"

# Dangling fan-in: render_all still CALLS parse_entry but nothing defines or
# imports it in the result set -> split-fanin-dangling.
SPLIT_DANGLE="$WFDIR/split-dangle.py"
printf 'def render_all(x):\n    return parse_entry(x)\n' >"$SPLIT_DANGLE"

# Markdown: a heading moved out WITHOUT a link back -> split-heading-unreachable;
# and the same split WITH the link -> the reachable arm.
SPLIT_MD_ORIG="$WFDIR/split-orig.md"
{
    printf '# Guide\n\n'
    printf '## Setup\n\nSetup prose.\n\n'
    printf '## Advanced\n\nAdvanced prose.\n'
} >"$SPLIT_MD_ORIG"
SPLIT_MD_KEPT_NOLINK="$WFDIR/split-kept-nolink.md"
{
    printf '# Guide\n\n'
    printf '## Setup\n\nSetup prose.\n'
} >"$SPLIT_MD_KEPT_NOLINK"
SPLIT_MD_KEPT_LINK="$WFDIR/split-kept-link.md"
{
    printf '# Guide\n\n'
    printf '## Setup\n\nSetup prose.\n\n'
    printf 'See [Advanced](split-advanced.md).\n'
} >"$SPLIT_MD_KEPT_LINK"
SPLIT_MD_MOVED="$WFDIR/split-advanced.md"
{
    printf '# Advanced\n\n'
    printf '## Advanced\n\nAdvanced prose.\n'
} >"$SPLIT_MD_MOVED"

# Memory bundle (#729): a concept extracted from a bundle must be named by an
# index. Both arms — orphaned (no index line) and indexed.
SPLIT_MEM_ROOT="$WFDIR/membundle"
mkdir -p "$SPLIT_MEM_ROOT/.claude/memory"
SPLIT_MEM_ORIG="$SPLIT_MEM_ROOT/.claude/memory/big-concept.md"
{
    printf '# Big concept\n\n'
    printf '## First idea\n\nFirst prose.\n\n'
    printf '## Second idea\n\nSecond prose.\n'
} >"$SPLIT_MEM_ORIG"
SPLIT_MEM_KEPT="$SPLIT_MEM_ROOT/.claude/memory/big-concept-kept.md"
{
    printf '# Big concept\n\n'
    printf '## First idea\n\nFirst prose.\n'
} >"$SPLIT_MEM_KEPT"
SPLIT_MEM_MOVED="$SPLIT_MEM_ROOT/.claude/memory/second-idea.md"
{
    printf '# Second idea\n\n'
    printf '## Second idea\n\nSecond prose.\n'
} >"$SPLIT_MEM_MOVED"
SPLIT_MEM_INDEX="$SPLIT_MEM_ROOT/.claude/memory/MEMORY.md"
printf '# Memory index\n\n- [Second idea](second-idea.md) — hook\n' >"$SPLIT_MEM_INDEX"

# A named file that does not exist -> the missing-file usage arm.
SPLIT_GHOST="$WFDIR/split-ghost-never-created.py"
