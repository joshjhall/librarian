# shellcheck shell=bash
# workflow Python tools corpus — python coverage fixtures (issue #748).
#
# Fixtures for the five shipped Python tools that are NOT named patterns.py and
# so were never reached by the glob-driven corpus:
#
#   ship-issue/sizing.py             the review-lens size scanner
#   ship-issue/plan-lens.py          the plan-lens projection scanner (#756)
#   ship-issue/split-verify.py       proves a decomposition lost nothing
#   scripts/autonomy-resolve.py      resolves L1-L4 + the critical cap
#   scripts/golem-event-listener.py  the orchestrate feed receiver
#
# Sourced by tests/coverage-python.sh, which creates WORKDIR and its EXIT trap
# BEFORE this file. This fragment only BUILDS FIXTURES and exports the path-list
# variables the driver section then feeds to the tools under `coverage run`.
#
# The fixture SHAPES are deliberately the ones the behavioral gates already
# build — validate-sizing-scanner.sh's def-per-two-lines Python file and
# `added<TAB>0<TAB>path` numstat row, validate-split-verify.sh's parse_*/render_all
# original and its three splits, validate-plan-lens.sh's estimate sidecar. Same
# shapes, not a second drifting set (#748 AC3): a corpus that invents its own
# inputs stops resembling what the gates pin, and then measures code paths
# nothing asserts about.
#
# NOTE: unlike the tests/ fragments, nothing here asserts — coverage-python.sh is
# a Codecov driver, not a test suite. The behavioural gates for these tools are
# tests/validate-sizing-scanner.sh, tests/validate-plan-lens.sh,
# tests/validate-split-verify.sh, tests/validate-autonomy-resolve.sh and
# tests/validate-golem-event-listener.sh; this corpus is kept in lockstep with
# them.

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
# sizing.py + plan-lens.py — the two size lenses
# =============================================================================
#
# Three sizes so both lenses reach every disposition:
#   OVER  (~640 LOC)  over the 500/700 py budget           -> flagged
#   NEAR  (~320 LOC)  UNDER budget today                   -> plan-lens only:
#                     silent for the review lens, but the row plan-lens exists
#                     to produce once an estimate pushes it over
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
    # Planned NEW files (#1279): in measure mode a missing path is a zero-line
    # record, so plan-lens reaches its new-file arm. ghost-never-created.py has
    # an estimate over budget (the row), ghost-new-small.py one under it (the
    # silent return), and a path with none hits the "not sized" note. A listed
    # DIRECTORY exists but is not a file -> sizing's non-regular-path skip.
    printf '%s\n' "$WFDIR/ghost-new-small.py"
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

# plan-lens estimate sidecar, `added<TAB>path` (one column fewer than numstat).
# The load-bearing row is near.py: UNDER budget now, OVER once the estimate
# lands. That projection is the row no other lens can produce (#756), so a
# corpus without it measures plan-lens without touching its reason to exist.
PLANLENS_EST_CROSS="$WFDIR/est-cross.txt"
{
    printf '400\t%s\n' "$WFDIR/near.py"
    printf '200\t%s\n' "$WFDIR/agents/big-agent.md"
    printf '900\t%s\n' "$WFDIR/ghost-never-created.py"
    printf '100\t%s\n' "$WFDIR/ghost-new-small.py"
} >"$PLANLENS_EST_CROSS"

# An estimate that leaves everything comfortably under -> the no-row arm.
PLANLENS_EST_SMALL="$WFDIR/est-small.txt"
printf '5\t%s\n' "$WFDIR/small.py" >"$PLANLENS_EST_SMALL"

# A malformed estimate row (no tab / non-numeric) -> the parse-skip arms.
PLANLENS_EST_BAD="$WFDIR/est-bad.txt"
{
    printf 'not-a-number\t%s\n' "$WFDIR/near.py"
    printf 'no-tab-at-all\n'
    printf '\n'
} >"$PLANLENS_EST_BAD"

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

# =============================================================================
# golem-event-listener.py — feed receiver
# =============================================================================
#
# A status dir holding feed.jsonl, laid out the way the readers expect
# (GOLEM_STATUS_DIR is repo-root-relative; the driver cds into this sandbox).
LISTENER_SB="$WFDIR/listener-sandbox"
mkdir -p "$LISTENER_SB/.worktrees/.status"
LISTENER_FEED="$LISTENER_SB/.worktrees/.status/feed.jsonl"
: >"$LISTENER_FEED"

# =============================================================================
# measure-spawn-prefix.py — subagent spawn-prefix accounting (#787)
# =============================================================================
#
# A synthetic transcript root shaped like ~/.claude/projects: the tool globs
# `subagents/**/*.jsonl` and reads a sidecar `<name>.meta.json` per spawn.
#
# The fixture arms BOTH cache arms, because the hit/miss split is the tool's
# whole point (a miss pays ~12x for identical bytes) and a corpus of only hits
# leaves the penalty arithmetic — the `cache` subcommand's headline branch —
# unexecuted:
#
#   HIT   cache_read > 0   (the shared prefix block was read)
#   MISS  cache_read == 0  (that same block was re-written at full price)
#
# Plus the degenerate arms the readers must survive: a journal.jsonl (skipped by
# name), a spawn with NO meta sidecar (-> "(unknown)"), an unparseable meta, a
# blank line and a non-JSON line mid-transcript, and a record carrying no usage
# at all (context <= 0, so it must not count as a turn).
PREFIX_ROOT="$WFDIR/prefix-root"
PREFIX_SPAWNS="$PREFIX_ROOT/proj/sess/subagents/workflows/wf_fixture"
mkdir -p "$PREFIX_SPAWNS"

# _wf_spawn <name> <agent_type|-> <cache_read> <cache_creation>
# Writes one transcript + its meta sidecar. A `-` agent_type omits the sidecar.
_wf_spawn() {
    _sp_f="$PREFIX_SPAWNS/agent-$1.jsonl"
    {
        printf '{"type":"user","message":{"role":"user","content":"dispatch prompt"}}\n'
        printf '\n'
        printf 'not json at all\n'
        printf '{"type":"assistant","message":{"role":"assistant","usage":{"input_tokens":0,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}\n'
        printf '{"type":"assistant","message":{"role":"assistant","usage":{"input_tokens":2,"cache_read_input_tokens":%s,"cache_creation_input_tokens":%s}}}\n' "$3" "$4"
        printf '{"type":"assistant","message":{"role":"assistant","usage":{"input_tokens":2,"cache_read_input_tokens":%s,"cache_creation_input_tokens":300}}}\n' "$3"
    } >"$_sp_f"
    if [ "$2" != "-" ]; then
        printf '{"agentType":"%s","spawnDepth":1}\n' "$2" >"$PREFIX_SPAWNS/agent-$1.meta.json"
    fi
    unset _sp_f
}

# Two HITs and a MISS of the same agent type -> both arms, and a median over >1.
_wf_spawn hit1 dev-core:code-reviewer 11359 17937
_wf_spawn hit2 dev-core:code-reviewer 11359 18274
_wf_spawn miss1 dev-core:code-reviewer 0 29277
# A second agent type -> the per-type grouping loop runs more than once.
_wf_spawn broad general-purpose 0 49917
# No meta sidecar -> the "(unknown)" fallback.
_wf_spawn nometa - 11359 16710
# An unparseable meta -> the ValueError arm of _agent_type.
_wf_spawn badmeta dev-core:code-reviewer 11359 16802
printf 'not valid json\n' >"$PREFIX_SPAWNS/agent-badmeta.meta.json"
# journal.jsonl is skipped by name, not by content.
printf '{"type":"assistant","message":{"role":"assistant","usage":{"input_tokens":9,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}\n' \
    >"$PREFIX_SPAWNS/journal.jsonl"

# A root with a subagents/ tree but NO billed turns -> the "no spawns" exit 3.
PREFIX_EMPTY="$WFDIR/prefix-empty"
mkdir -p "$PREFIX_EMPTY/proj/sess/subagents"
printf '{"type":"user","message":{"role":"user","content":"never billed"}}\n' \
    >"$PREFIX_EMPTY/proj/sess/subagents/agent-unbilled.jsonl"

# A root where every spawn is a HIT -> `cache` takes its no-misses early return.
PREFIX_ALLHIT="$WFDIR/prefix-allhit"
mkdir -p "$PREFIX_ALLHIT/proj/sess/subagents"
printf '{"type":"assistant","message":{"role":"assistant","usage":{"input_tokens":2,"cache_read_input_tokens":11359,"cache_creation_input_tokens":17000}}}\n' \
    >"$PREFIX_ALLHIT/proj/sess/subagents/agent-only.jsonl"

# A path that does not exist -> the missing-root exit 3.
PREFIX_GHOST="$WFDIR/prefix-never-created"

# =============================================================================
# delegation-adoption.py — investigation-delegation adoption (#797)
# =============================================================================
#
# A second synthetic transcript root, shaped like ~/.claude/projects but arming
# the arms THIS tool branches on, which are not the ones measure-spawn-prefix
# needs. Reusing PREFIX_ROOT would leave the interesting half unexecuted: every
# spawn there sits under a `workflows/` segment, so the direct-spawn arm — the
# whole subject of the tool — would never run.
#
# The arms:
#   harness spawn   under `workflows/`  -> the fan-out bucket
#   direct spawn    NOT under it        -> the delegated-investigation bucket
#   main session    `<proj>/<uuid>.jsonl` with a sizeable tool_result, so
#                   `opportunities` has a denominator to walk
#   degenerates     a journal.jsonl, a non-object meta sidecar, a malformed line
ADOPT_ROOT="$WFDIR/adopt-root"
ADOPT_HARNESS="$ADOPT_ROOT/proj/sess/subagents/workflows/wf_fixture"
ADOPT_DIRECT="$ADOPT_ROOT/proj/sess/subagents"
mkdir -p "$ADOPT_HARNESS" "$ADOPT_DIRECT"

# A harness spawn — path carries the `workflows/` segment.
printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"harness finding"}]}}\n' \
    >"$ADOPT_HARNESS/agent-h1.jsonl"
printf '{"agentType":"dev-core:code-reviewer","spawnDepth":1}\n' \
    >"$ADOPT_HARNESS/agent-h1.meta.json"

# A direct spawn whose return value IS a conclusion — small, and anchored with a
# path:line citation, so the `ac5` anchor branch resolves true.
{
    printf '{"type":"user","message":{"role":"user","content":"investigate"}}\n'
    printf 'not json at all\n'
    printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Answer: the default is set at plugins/workflow/scripts/config.sh:41"}]}}\n'
} >"$ADOPT_DIRECT/agent-d1.jsonl"
printf '{"agentType":"general-purpose","spawnDepth":1}\n' \
    >"$ADOPT_DIRECT/agent-d1.meta.json"

# A direct spawn returning an UNANCHORED dump -> the false arm of _has_anchor.
{
    printf '{"type":"user","message":{"role":"user","content":"investigate"}}\n'
    printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"I read a great many files and here is all of it with no citations at all"}]}}\n'
} >"$ADOPT_DIRECT/agent-d2.jsonl"
printf '[1,2,3]\n' >"$ADOPT_DIRECT/agent-d2.meta.json"

# journal.jsonl is skipped by name, not content.
printf '{"journal":true}\n' >"$ADOPT_DIRECT/journal.jsonl"

# A main-session transcript: one oversized tool_result followed by enough turns
# that the product clears the break-even, plus a sub-floor result so the
# floor-rejection branch runs too.
_adopt_pad="$(head -c 12000 /dev/zero | tr '\0' 'x')"
{
    printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"%s"}]}}\n' "$_adopt_pad"
    printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"tiny"}]}}\n'
    _adopt_i=0
    while [ "$_adopt_i" -lt 20 ]; do
        printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"t"}]}}\n'
        _adopt_i=$((_adopt_i + 1))
    done
} >"$ADOPT_ROOT/proj/session-main.jsonl"
unset _adopt_pad _adopt_i

# A root holding main sessions but NO spawns -> `adoption` exits 3 while
# `opportunities` still succeeds. That asymmetry is deliberate in the tool (the
# denominator must survive a zero-delegation corpus), so both halves are driven.
ADOPT_NOSPAWN="$WFDIR/adopt-nospawn"
mkdir -p "$ADOPT_NOSPAWN/proj"
printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"short"}]}}\n' \
    >"$ADOPT_NOSPAWN/proj/session-only.jsonl"

# A path that does not exist -> the missing-root exit 3.
ADOPT_GHOST="$WFDIR/adopt-never-created"

# =============================================================================
# token-attribute.py — transcript-side token attribution (#788)
# =============================================================================
#
# A THIRD synthetic root, and not a reuse of either above, because this tool
# branches on shapes neither of them contains: duplicate message.id lines
# carrying different blocks, attachment records, and a naive timestamp. The two
# roots above have no `message.id` at all, so every grouping and union line —
# the tool's core — would sit unexecuted while the driver still exited 0.
#
# Coverage driver only: the ASSERTIONS live in tests/validate-token-attribute.sh,
# which mutation-verifies each trap fixture. This root exists to execute the
# reporting branches, not to check their arithmetic.
TA_ROOT="$WFDIR/token-attr-root"
mkdir -p "$TA_ROOT/proj/sess/subagents/workflows/wf_ta"

# 12k of filler -> a tool_result over RESULT_FLOOR_TOKENS, so `debt` reports a
# row instead of taking its exit-3 "nothing over the floor" arm.
_ta_pad="$(head -c 12000 /dev/zero | tr '\0' 'x')"
{
    # Attachments: one floor component and one type OUTSIDE the fixed floor
    # vocabulary, so `floor`'s skip branch and `attachments`' open enumeration
    # both run.
    printf '{"type":"attachment","sessionId":"ta1","timestamp":"2026-08-23T09:00:00.000Z","attachment":{"type":"prompt_snapshot","systemPrompt":"sys"}}\n'
    printf '{"type":"attachment","sessionId":"ta1","timestamp":"2026-08-23T09:00:01.000Z","attachment":{"type":"hook_success","text":"noop"}}\n'
    printf '{"type":"attachment","sessionId":"ta1","timestamp":"2026-08-23T09:00:02.000Z","attachment":{}}\n'
    # THE DUPLICATE ID, three lines, different blocks -> the union path.
    printf '{"type":"assistant","sessionId":"ta1","timestamp":"2026-08-23T09:00:03.000Z","message":{"id":"tam1","role":"assistant","model":"claude-opus-5","content":[{"type":"thinking","thinking":""}],"usage":{"input_tokens":5,"cache_read_input_tokens":900,"cache_creation_input_tokens":10,"output_tokens":60,"output_tokens_details":{"thinking_tokens":40}}}}\n'
    printf '{"type":"assistant","sessionId":"ta1","timestamp":"2026-08-23T09:00:03.000Z","message":{"id":"tam1","role":"assistant","model":"claude-opus-5","content":[{"type":"tool_use","id":"ta_a","name":"Bash","input":{"command":"git log --oneline"}},{"type":"tool_use","id":"ta_b","name":"Bash","input":{"command":"rm -rf tmp"}}],"usage":{"input_tokens":5,"cache_read_input_tokens":900,"cache_creation_input_tokens":10,"output_tokens":60}}}\n'
    # An unrecognized head word -> the `other` bucket.
    printf '{"type":"assistant","sessionId":"ta1","timestamp":"2026-08-23T09:00:04.000Z","message":{"id":"tam2","role":"assistant","model":"claude-opus-5","content":[{"type":"tool_use","id":"ta_c","name":"Bash","input":{"command":"frobnicate --wild"}}],"usage":{"input_tokens":5,"cache_read_input_tokens":1000,"cache_creation_input_tokens":0,"output_tokens":20}}}\n'
    printf '{"type":"user","sessionId":"ta1","timestamp":"2026-08-23T09:00:05.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"ta_a","content":"%s"}]}}\n' "$_ta_pad"
    # A result whose tool_use_id matches no call -> the "(unknown)" attribution.
    printf '{"type":"user","sessionId":"ta1","timestamp":"2026-08-23T09:00:06.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"ta_orphan","content":"%s"}]}}\n' "$_ta_pad"
    # Bare-string content, a blank line and a non-JSON line -> the degradation
    # arms of _blocks and _iter_records.
    printf '{"type":"assistant","sessionId":"ta1","timestamp":"2026-08-23T09:00:07.000Z","message":{"id":"tam3","role":"assistant","model":"claude-opus-5","content":"plain","usage":{"input_tokens":5,"cache_read_input_tokens":1100,"cache_creation_input_tokens":0,"output_tokens":15}}}\n'
    printf '\n'
    printf 'not json at all\n'
    # A NAIVE timestamp -> the --tz conversion branch.
    printf '{"type":"assistant","sessionId":"ta1","timestamp":"2026-08-23T22:30:00","message":{"id":"tam4","role":"assistant","model":"claude-opus-5","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":5,"cache_read_input_tokens":1200,"cache_creation_input_tokens":0,"output_tokens":10}}}\n'
    # An unparseable timestamp -> the None-return arm of parse_ts.
    printf '{"type":"assistant","sessionId":"ta1","timestamp":"not-a-date","message":{"id":"tam5","role":"assistant","model":"claude-opus-5","content":[{"type":"text","text":"y"}],"usage":{"input_tokens":5,"cache_read_input_tokens":1300,"cache_creation_input_tokens":0,"output_tokens":10}}}\n'
} >"$TA_ROOT/proj/session-ta.jsonl"

# A spawn -> `prefix` has something to measure. journal.jsonl is skipped by name.
printf '{"type":"assistant","sessionId":"tasp","timestamp":"2026-08-23T09:10:00.000Z","message":{"id":"tasp1","role":"assistant","model":"claude-opus-5","content":[{"type":"text","text":"spawned"}],"usage":{"input_tokens":2,"cache_read_input_tokens":20000,"cache_creation_input_tokens":4000,"output_tokens":30,"output_tokens_details":{"thinking_tokens":12}}}}\n' \
    >"$TA_ROOT/proj/sess/subagents/workflows/wf_ta/agent-ta.jsonl"
printf '{"type":"assistant","message":{"role":"assistant","usage":{"input_tokens":9}}}\n' \
    >"$TA_ROOT/proj/sess/subagents/workflows/wf_ta/journal.jsonl"
unset _ta_pad

# A root with sessions but no attachments, no spawns and no sizeable results ->
# the exit-3 arm of every subcommand that has one.
TA_BARE="$WFDIR/token-attr-bare"
mkdir -p "$TA_BARE/proj"
printf '{"type":"assistant","sessionId":"b1","timestamp":"2026-08-23T09:00:00.000Z","message":{"id":"b1","role":"assistant","content":[{"type":"text","text":"hi"}]}}\n' \
    >"$TA_BARE/proj/session-bare.jsonl"

# A path that does not exist -> the missing-root exit 3.
TA_GHOST="$WFDIR/token-attr-never-created"
