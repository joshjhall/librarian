#!/usr/bin/env bash
# context-budget.sh — print a session's CURRENT context size and a bounded-length
# verdict, scraped from its Claude Code session transcript (TTY-free, fail-loud).
#
# Context (issue #784). Sessions run to 500k+ context with almost no compaction.
# Every request re-sends the whole accumulated context, so the last decile of a
# long session costs ~3x the first decile for identical work (measured
# price-weighted across 28 local transcripts: decile-9/decile-0 ratios 2.2-5.3x,
# median ~3.0x). Bounding session length — hand off to a fresh session rather than
# running to exhaustion — is the largest single lever in the #782-#788 series.
# Acting on that needs the signal to be MECHANICAL: before this script there was
# no way to read a session's current context size without an operator eyeballing
# Claude Code's usage indicator in an attached pane.
#
# A POINT READING, NOT A SUM — the one thing to get right about this file.
# golem-token-scrape.sh sums `output_tokens` across the whole transcript: a
# CUMULATIVE measure of work produced. This script reads the LAST top-level
# record's input side and does NOT sum: the current context size is a property of
# the most recent request, not an accumulation over the session. The two are
# opposite contracts over the same file, which is exactly why this is a separate
# script rather than a flag on that one — a `--mode` switch would put a summing
# branch and a last-record branch in one body, and picking the wrong one yields a
# number that is wrong by orders of magnitude while still looking like a token
# count. Only the transcript-RESOLUTION idiom is shared (deliberately duplicated,
# ~10 lines; see that script's header for the slug rule).
#
# WHAT COUNTS AS CONTEXT. `input_tokens + cache_read_input_tokens +
# cache_creation_input_tokens` on the newest top-level record. All three are
# context the model read on that request; they differ only in what they COST
# (cache reads are ~0.10x base, cache creation ~1.25x). The verdict is about
# SIZE, so it sums them undiscounted — the cost weighting belongs to the
# derivation, not the reading.
#
# THE THRESHOLD IS DERIVED, NOT PICKED (issue #784 AC2). Full derivation and its
# reproduction recipe: docs/verification/context-threshold-tally-784.md.
# The short version, because the number invites second-guessing:
#
#   * Pure token accounting CANNOT yield a threshold — it is monotonic. Cycling
#     sooner always wins (45.3% modeled saving at 150k falling to 13.8% at 400k),
#     so sweeping it just pins the threshold to the floor.
#   * The counterweight is RE-DERIVATION WORK: each handoff buys R requests of
#     re-orientation (re-reading the state file, the plan, the files already
#     read) that produce nothing. Adding that term gives a real interior optimum.
#   * Sweeping R from 3 to 50, the best threshold moves only 150k -> 200k, and
#     175k minimizes WORST-CASE REGRET at 4.1% (vs 6.1% at 150k, 14.5% at 250k,
#     30.1% at 400k). So 175k is robust across the whole plausible range of
#     handoff costs rather than tuned to one guessed value.
#
# This SUPERSEDES the 250-300k figure in #784's body, which assumed a 78k floor.
# Both knobs are env-overridable, so an operator who disagrees changes a variable
# rather than this file.
#
# RE-DERIVED ON A 1M-ERA CORPUS (#1056). #784's corpus predates the 1M context
# window. Re-running its method on 4 current claude-opus-5 sessions (vs #784's
# 28 — current n, not better n) moved ONE of the two knobs. Full record:
# docs/verification/context-threshold-rederivation-1056.md.
#
#   * THE FLOOR MOVED, 91k -> 104k. It is bimodal by session SHAPE: main-checkout
#     sessions floor at ~84.4k, worktree/golem sessions at ~104.4k (a ~24% gap,
#     reproducible within ~50 tokens per group, caused by the skill preamble a
#     golem loads). 91k sat BETWEEN the clusters, so it was wrong for both. The
#     constant is tuned to the golem shape because that is this script's caller;
#     no shape detection is added, deliberately.
#   * THE THRESHOLD DID NOT MOVE, and that is a result rather than an omission.
#     The 5x larger window is not an input to a COST optimum, and the decile
#     effect the threshold counters re-confirms at 3.78x on the sessions that run
#     long enough to show it.
#   * R IS NOW MEASURED (R=3, n=1) rather than swept, by instrumenting a real
#     handoff — see checkpoint.handoff_marker in next-issue/state-format.md. That
#     collapses the blind R=3-50 range whose minimax answer was 250k; over the
#     measured neighbourhood R=1-10 the answer is 150k-175k, and 175k is within
#     2.3pp everywhere in it while 150k falls BEHIND 175k by R=10.
#   * The floor move is itself an argument for holding 175k: it narrows the
#     working band to 71k. At 150k the band is 46k and the corpus sessions hand
#     off nearly twice as often, for ~1.5pp of modeled saving.
#
# Config (env-overridable; see config.sh for the authoritative documentation):
#   CONTEXT_BUDGET_THRESHOLD  Handoff threshold, tokens.        Default: 175000
#   CONTEXT_BUDGET_FLOOR      Measured session floor, tokens.   Default: 104000
#   CLAUDE_PROJECTS_DIR       Base dir holding per-project transcript dirs.
#                             Default: $HOME/.claude/projects
#   CLAUDE_CODE_SESSION_ID    Set by Claude Code, never by an operator. When the
#                             worktree arg is the caller's own cwd, the transcript
#                             is found as <base>/*/<id>.jsonl before the slug dir
#                             is tried (#1278; see SESSION-ID RESOLUTION below).
#
# Usage:
#   context-budget.sh check <worktree-dir>
#
# Output (`key=value` lines on stdout, the threshold-check.sh convention):
#   context_tokens     the newest top-level request's context size
#   floor              CONTEXT_BUDGET_FLOOR
#   threshold          CONTEXT_BUDGET_THRESHOLD
#   pct_of_threshold   context_tokens as a whole-number percent of threshold
#   verdict            ok | advise | handoff
#
#   verdicts:
#     ok       — under the advisory band; keep working.
#     advise   — at/over 80% of threshold. An INTERACTIVE session surfaces this and
#                nothing else (#784 AC5 — never force-cycle a human's session); a
#                golem uses it to prefer finishing the current step over starting
#                a new one.
#     handoff  — at/over threshold. A GOLEM session writes its checkpoint into the
#                existing next-issue-{N}.json and ends, so the resumed session
#                restarts at the floor instead of at 400k. Still advisory for an
#                interactive session.
#
# WHAT THIS DOES NOT DO: it cannot end a session. Like threshold-check.sh (whose
# convention this follows), a bundled script runs in the sandboxed shell runtime
# and has no handle on the model runtime. This owns the VERDICT; the caller
# performs the handoff — but on this script's arithmetic, not its own reading of
# prose. See next-issue/handoff-protocol.md.
#
# FAIL LOUD — never a silent 0. A bogus low reading is worse than no reading: it
# reports "plenty of headroom" for a session that is actually at 400k, silently
# suppressing a handoff that is due. So a missing transcript / missing jq is a
# non-zero exit with an actionable message, and the caller renders "unknown".
#
# Exit status (mirrors golem-token-scrape.sh — the two are read by the same
# caller, so divergent codes for the same conditions would be a trap):
#   0  reading + verdict written to stdout
#   1  usage error (bad/missing subcommand or worktree-dir)
#   2  no transcript directory, no *.jsonl session, or no parsable top-level
#      record in it
#   3  jq not on PATH (cannot parse the transcript)
#
# Portability: bash-3.2 clean (no declare -A / mapfile / namerefs / ${v,,}); all
# coreutils reached via the `command` builtin, never a hardcoded /usr/bin path
# (issue #228/#241 — a hardcoded path exits 127 off /usr/bin). shellcheck clean.
set -uo pipefail

usage() {
    command cat >&2 <<'EOF'
usage: context-budget.sh check <worktree-dir>

Prints the session's current context size and a bounded-length verdict as
`key=value` lines: context_tokens, floor, threshold, pct_of_threshold, verdict
(ok | advise | handoff).

Exits non-zero (with a message) when the transcript is missing/unreadable or jq
is unavailable, so the caller renders "context unknown" rather than acting on a
bogus reading.

When <worktree-dir> is the caller's own cwd and CLAUDE_CODE_SESSION_ID is set,
the CALLER's session transcript is read. To inspect ANOTHER session's worktree
from inside a Claude Code session, unset it:
  env -uCLAUDE_CODE_SESSION_ID context-budget.sh check <worktree-dir>
EOF
}

if [ "$#" -ne 2 ] || [ "$1" != "check" ]; then
    usage
    exit 1
fi

worktree="$2"

if [ -z "$worktree" ]; then
    usage
    exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
    command echo "context-budget: jq not found on PATH — cannot parse transcript" >&2
    exit 3
fi

# Defaults live here as well as in config.sh so this script is runnable
# standalone (config.sh is sourced by the golem scripts, not by every caller).
# The two are pinned equivalent by tests/validate-context-budget.sh's drift
# guard — the same arrangement golem-notify.sh uses for its inlined sink
# defaults.
: "${CONTEXT_BUDGET_THRESHOLD:=175000}"
: "${CONTEXT_BUDGET_FLOOR:=104000}"

# Validate the knobs before use. An operator typo (`CONTEXT_BUDGET_THRESHOLD=175k`)
# must fail loud rather than silently compare against a string: under `[` a
# non-numeric operand is an "integer expression expected" error that would
# misclassify the verdict — the same octal/garbage hazard golem-status.sh guards
# its scraped counts against (`'' | 0* | *[!0-9]*`, at its :338 and :396).
#
# THE LEADING ZERO IS THE HALF THAT MATTERS, and it is why this guard copies that
# pattern rather than merely rejecting non-digits. A value like `0400000` is all
# digits, so a digits-only check passes it — and then the two spellings below
# disagree about what it means: `$(())` (advise_at, pct) reads a leading-`0`
# operand as OCTAL, while `[ ... -ge ... ]` compares it as DECIMAL. That
# disagreement is not theoretical; both arms were reproduced against this script:
#
#   * 0400000 -> `pct_of_threshold=231` beside `verdict=advise`. The percent says
#     the session is past the threshold and the verdict says it is not: two
#     outputs of one run contradicting each other, and a caller reading only the
#     verdict silently skips a handoff that is due. This is precisely the "bogus
#     reading that reads as right" the header forbids.
#   * 089000 -> an invalid octal literal, so `$(())` errors twice and the script
#     dies on `pct: unbound variable` under `set -u` — a crash rather than the
#     actionable message this guard exists to print.
#
# Rejecting `0*` also rejects a bare `0`, which is correct here: a zero threshold
# is separately refused below (it would divide by zero), and a zero floor is
# meaningless — the floor IS the cost of a fresh session.
for _cb_pair in "CONTEXT_BUDGET_THRESHOLD:$CONTEXT_BUDGET_THRESHOLD" \
    "CONTEXT_BUDGET_FLOOR:$CONTEXT_BUDGET_FLOOR"; do
    _cb_name="${_cb_pair%%:*}"
    _cb_val="${_cb_pair#*:}"
    case "$_cb_val" in
        '' | 0* | *[!0-9]*)
            command echo "context-budget: $_cb_name must be a positive integer with no leading zeros, got '$_cb_val'" >&2
            exit 1
            ;;
    esac
done

# BACKSTOP, currently unreachable — and deliberately kept. The `0*` arm of the
# guard above already rejects a literal `0` (and `*[!0-9]*` rejects a leading
# `-`), so nothing can reach this with a non-positive value today. It stays
# because the division at `pct` below is only safe while the threshold is
# positive, and that safety should not depend on a case-pattern several lines up
# continuing to reject `0*` — a future edit that loosens the leading-zero rule
# (say, to normalize `0400000` instead of refusing it) would silently
# reintroduce a divide-by-zero. Cheap insurance against a non-local change.
if [ "$CONTEXT_BUDGET_THRESHOLD" -le 0 ]; then
    command echo "context-budget: CONTEXT_BUDGET_THRESHOLD must be greater than 0" >&2
    exit 1
fi

# Absolute worktree path → Claude Code project-dir slug. Claude Code names each
# project transcript dir after the absolute cwd with every `/` and `.` replaced
# by `-` (verified on-disk: /workspace/librarian/.worktrees/issue-784 →
# -workspace-librarian--worktrees-issue-784). Resolve to absolute first so a
# relative worktree arg maps to the same slug the session produced.
case "$worktree" in
    /*) abs="$worktree" ;;
    *) abs="$(command pwd)/$worktree" ;;
esac

# NORMALIZE the trailing segment before the slug is computed (#809). Every `.`
# and `/` becomes a `-` below, so a trailing `/.` or `/` that names the SAME
# directory still produces a DIFFERENT slug — and thus a spurious exit 2 on a
# transcript that is sitting right there:
#
#   check <wt>    -> …/-workspace-librarian--worktrees-issue-809    (correct)
#   check .       -> …/-workspace-librarian--worktrees-issue-809--  (wrong)
#   check <wt>/   -> …/-workspace-librarian--worktrees-issue-809-   (wrong)
#
# `check .` is the natural spelling for "this worktree" and the one a caller
# reaches for when `$PWD` is unavailable, so leaving it broken means the budget
# reads as UNKNOWN for a session whose transcript exists — the fail-loud path
# firing on a healthy session, which suppresses a handoff exactly as a silent 0
# would.
#
# ONE loop that re-checks BOTH patterns each iteration — not two loops in
# sequence. The two shapes INTERLEAVE, so a sequential `/.`-pass followed by a
# `/`-pass cannot converge: for `<wt>/./` the first pass does not match (the
# string ends in `/`, not `/.`) and exits immediately; the second strips the one
# `/`, leaving `<wt>/.` — and the first pass has already finished and never runs
# again, so the dangling `/.` survives into the slug and reproduces the very
# spurious `-` this block exists to remove. Same for `<wt>/.//.`. Verified by
# tracing both forms against both spellings: they diverge exactly on the inputs
# whose trailing run alternates. `./.` and a bare trailing `.` or `/` happen to
# converge either way, which is why the first two tests did not catch it.
#
# The root needs BOTH the in-loop break and the post-loop restore below, because
# they cover different ways of arriving at it. The `/)` arm only matches a path
# that IS already `/` at the top of an iteration; it cannot help a path that is
# REDUCED to root by a strip, because `${abs%/.}` on `/.` consumes the whole
# string in one step and lands on `""` — the `/)` arm never sees a `/` to match.
# So `/.`, `/./` and `/.//.` all fell through to an empty `abs`.
#
# An empty `abs` is the worst possible outcome here, not a cosmetic one: `slug`
# becomes empty too, so `project_dir` is `$base/` — the projects BASE DIRECTORY
# itself, which normally exists. The `[ ! -d "$project_dir" ]` check below then
# PASSES and the script scans the base dir instead of failing loud, which is the
# silent-wrong-reading outcome this entire block exists to prevent. Verified by
# tracing all three inputs: each yields `abs=''`, `slug=''`.
while :; do
    case "$abs" in
        */.) abs="${abs%/.}" ;;
        /) break ;; # already root: its trailing `/` is its name, not a separator
        */) abs="${abs%/}" ;;
        *) break ;;
    esac
done

# Restore root when a strip consumed the path down to nothing (see above). Only
# an absolute input can reach this — a relative arg was prefixed with `$(command
# pwd)` before the loop — so the empty string unambiguously means `/`.
[ -n "$abs" ] || abs="/"

# Pattern substitution (`${v//[set]/repl}`) is bash-3.2 available — NOT a banned
# case-conversion (${v,,}/${v^^}); see tests/lint-shell-portability.sh.
slug="${abs//[\/.]/-}"

base="${CLAUDE_PROJECTS_DIR:-$HOME/.claude/projects}"
project_dir="$base/$slug"

shopt -s nullglob

# SESSION-ID RESOLUTION FIRST (#1278). The slug above names the dir of a session
# that STARTED in the worktree. A solo /workflow:golem does not: it enters the
# worktree with EnterWorktree from a session opened elsewhere (a repo root, a
# multi-repo workspace), and Claude Code keeps that session's transcript under
# the LAUNCH cwd's slug, so the worktree slug dir never exists and every check
# exits 2. The size-triggered handoff then never fires. Claude Code exports
# CLAUDE_CODE_SESSION_ID into the Bash tool's environment, and the transcript
# file is named `<session-id>.jsonl`, so the id finds it under any project dir.
# It also settles which session to read when several share one launch dir,
# where "newest file" can pick a sibling's transcript.
#
# THE ID FOLLOWS /clear, so a handoff still drops back to the floor. The
# newest-file rule below exists so a post-handoff session reads its NEW file;
# an id fixed at process start would pin the OLD one and loop on `handoff`.
# Measured in the Claude Code 2.1.335 binary: the /clear path re-sets
# CLAUDE_CODE_SESSION_ID to the new session's id, and the Bash tool builds its
# env per command from the CURRENT session id. Re-check this if a handoff ever
# reads back above the floor.
#
# ONLY WHEN THE CALLER ASKS ABOUT ITS OWN CWD. The id in the environment is the
# CALLER's session. golem-status.sh and golem-handoff-relaunch.sh are observers:
# they check ANOTHER golem's worktree, often from inside an orchestrator's Bash
# tool. If they took the ambient id they would report the orchestrator's context
# as the golem's, a silent wrong reading. So the lookup is gated on abs == pwd:
# an arg naming the caller's own cwd is read as "me". (`command pwd` never ends
# in `/` or `/.`, so it compares directly against the normalized abs.)
#
# THE GATE IS AN ASSUMPTION, NOT AN IDENTITY CHECK. A Claude session that `cd`s
# INTO another golem's worktree and runs `check .` there passes the gate and
# reads its OWN transcript. Nothing in-process can tell that apart: the env id is
# the caller's, and the transcript's recorded `cwd` follows the Bash tool's `cd`
# (measured), so a cwd cross-check passes too. The contract is therefore stated,
# not detected: an observer must call with the id unset (`env
# -uCLAUDE_CODE_SESSION_ID`). Both bundled observers do, and usage() says so.
#
# The id becomes a path component, so only a plain [A-Za-z0-9-] value is used:
# a `/` or `..` would walk out of the projects dir. (A `*` is already literal,
# because the id is double-quoted inside the glob; the guard is a second layer
# for it, not the only one.) Anything else is ignored rather than trusted. A miss (no id,
# an observer arg, or no matching file) falls through to the slug path below,
# unchanged, with its fail-loud exit 2 intact.
newest=""
_cb_tried=""
_cb_sid="${CLAUDE_CODE_SESSION_ID:-}"
case "$_cb_sid" in
    '' | *[!A-Za-z0-9-]*) _cb_sid="" ;;
esac
if [ -n "$_cb_sid" ] && [ "$abs" = "$(command pwd)" ]; then
    _cb_tried="; no $_cb_sid.jsonl under $base either"
    for f in "$base"/*/"$_cb_sid".jsonl; do
        if [ -z "$newest" ] || [ "$f" -nt "$newest" ]; then
            newest="$f"
        fi
    done
fi

if [ -z "$newest" ]; then
    if [ ! -d "$project_dir" ]; then
        command echo "context-budget: no transcript dir for $worktree ($project_dir)$_cb_tried" >&2
        exit 2
    fi

    # Newest-mtime *.jsonl is the active session — and for THIS script that choice
    # is load-bearing in a way it is not for the cumulative scraper: after a
    # handoff the fresh session is a new file, so reading the newest is what makes
    # the context size DROP back to the floor. Reading an older file would report
    # the pre-handoff size forever and re-trigger a handoff that already happened.
    for f in "$project_dir"/*.jsonl; do
        if [ -z "$newest" ] || [ "$f" -nt "$newest" ]; then
            newest="$f"
        fi
    done

    if [ -z "$newest" ]; then
        command echo "context-budget: no *.jsonl session transcript in $project_dir$_cb_tried" >&2
        exit 2
    fi
fi

# The LAST top-level record carrying an input side. `-R` + `fromjson?` reads
# line-by-line and skips a malformed/partial trailing line (expected when a
# session is captured mid-write), mirroring golem-token-scrape.sh and
# recover-journal-partials.sh; `-s` then collects the stream so `last` can pick
# the tail. Sub-workflow records are excluded for the same reason they are in the
# cumulative scrape: a sub-agent's context is its own, not this session's, and a
# large review fan-out would otherwise masquerade as top-level growth.
#
# NOTE `last(...)` over the filtered stream — NOT `.[-1]` over all records, whose
# tail is routinely a summary or a user record with no usage at all. A record
# with a `usage` object but no input fields contributes 0 through the `// 0`
# defaults, which is correct: that is a real request that read no context.
context="$(
    jq -R -s '
      [ split("\n")[]
        | select(length > 0)
        | (fromjson? // empty)
        | select((.isSidechain // false) == false)
        | select(.message.usage != null)
        | ((.message.usage.input_tokens // 0)
           + (.message.usage.cache_read_input_tokens // 0)
           + (.message.usage.cache_creation_input_tokens // 0))
      ]
      | last // empty
    ' "$newest" 2>/dev/null
)"

case "$context" in
    '' | *[!0-9]*)
        command echo "context-budget: no parsable top-level context reading in $newest" >&2
        exit 2
        ;;
esac

# The advisory band opens at 80% of threshold. It exists so a session gets a
# warning while it still has room to finish the step it is on: firing the
# advisory AT the threshold would make it simultaneous with the handoff and
# therefore useless. 80% of 175k is 140k — roughly 8-10 requests of headroom at
# the observed per-request growth, which is about one work step.
#
# Integer arithmetic throughout (no bc/awk): threshold is validated > 0 above, so
# the division is safe.
#
# THE ADVISORY BAND IS DECIDED FROM `pct`, NOT FROM A SEPARATELY-FLOORED
# `advise_at`. Both spellings floor, but flooring two DIFFERENT expressions
# (`threshold*80/100` vs `context*100/threshold`) lets them disagree: at
# threshold=3, context=2 the old form computed advise_at=2, so the verdict said
# `advise`, while pct floored to 66 — a row reading "66% of threshold —
# approaching handoff". Also at 7/5 (71%) and 9/7 (77%). Only reachable at
# absurdly small thresholds, never near the 175k default, but it is the same
# defect class as the leading-zero bug above: one run emitting two numbers that
# contradict each other, where a reader has no way to tell which is right.
# Deriving the band from the very number that is printed makes the two agree by
# construction rather than by the arithmetic happening to round the same way.
pct=$((context * 100 / CONTEXT_BUDGET_THRESHOLD))

if [ "$context" -ge "$CONTEXT_BUDGET_THRESHOLD" ]; then
    verdict="handoff"
elif [ "$pct" -ge 80 ]; then
    verdict="advise"
else
    verdict="ok"
fi

command printf 'context_tokens=%s\n' "$context"
command printf 'floor=%s\n' "$CONTEXT_BUDGET_FLOOR"
command printf 'threshold=%s\n' "$CONTEXT_BUDGET_THRESHOLD"
command printf 'pct_of_threshold=%s\n' "$pct"
command printf 'verdict=%s\n' "$verdict"
