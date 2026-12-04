#!/usr/bin/env bash
# Coverage for plugins/workflow/scripts/context-budget.sh (issue #784).
#
# The script reports a session's CURRENT context size and an ok/advise/handoff
# verdict, and it is the signal the golem handoff policy acts on. Two properties
# carry most of the risk, and most of the cases below exist for one of them:
#
#   1. IT IS A POINT READING, NOT A SUM. golem-token-scrape.sh sums across the
#      transcript; this reads the LAST top-level record. The two are opposite
#      contracts over the same file, and a summing regression still emits a
#      plausible-looking token count — so every fixture is built so that the sum
#      and the correct answer DIFFER, and several are built so a regression
#      lands in a different VERDICT (the loudest possible failure). A fixture
#      whose sum equals its last record would pass under both implementations
#      and pin nothing (the escaped-fixture-cannot-self-match class).
#
#   2. IT MUST FAIL LOUD, NEVER RETURN A SILENT 0. A bogus low reading is worse
#      than no reading: it reports "plenty of headroom" for a session that is
#      actually at 400k, silently suppressing a handoff that is due. Every
#      unreadable-input path is asserted to exit non-zero with a message.
#
# The verdict boundaries are tested AT the boundary (>= threshold, >= 80%), not
# comfortably inside the bands, because an off-by-one in the comparison is the
# regression a mid-band fixture cannot see.
#
# Pure bash + coreutils via the `command` builtin. Uses the shared harness
# assertions and the golem sandbox plumbing. bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CTX_BUDGET="$REPO_ROOT/plugins/workflow/scripts/context-budget.sh"
CONFIG_SH="$REPO_ROOT/plugins/workflow/scripts/config.sh"
STATE_SCHEMA="$REPO_ROOT/plugins/workflow/skills/next-issue/schemas/next-issue-state.schema.json"

# Both are read by the sourced sandbox library rather than by this file, and are
# defined the same way validate-golem-scripts.sh defines them for its fragments.
# shellcheck disable=SC2034  # consumed by tests/lib/golem-sandbox.sh
{
    # Resolve the real bash once so child invocations work even when PATH is
    # deliberately stripped (the no-jq cases).
    REAL_BASH="$(command -v bash)"

    # Git's hook-exported environment — scrub per invocation so each sandbox is
    # hermetic even under a pre-push hook.
    GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
        GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)
}

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=tests/lib/golem-sandbox.sh
source "$SCRIPT_DIR/lib/golem-sandbox.sh"

test_suite "context-budget.sh (#784)"

# The running Claude Code session exports its own id, and context-budget.sh
# resolves a self-check by it (#1278). Unset suite-wide so every inline
# invocation below is hermetic; the session-id cases set it explicitly.
unset CLAUDE_CODE_SESSION_ID

jq_missing() { ! command -v jq >/dev/null 2>&1; }

# --- the point-reading contract ---------------------------------------------

# The headline case. The fixture's last top-level record is 160000; a naive sum
# over all records is 1120000 and a top-level-only sum is 220000. Asserting the
# exact 160000 rejects both.
test_reads_last_toplevel_record_not_a_sum() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_ADVISE"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42"
    assert_exit 0 "$RUN_RC" "a planted transcript reads cleanly"
    assert_contains "$RUN_OUT" "context_tokens=160000" \
        "reads the LAST top-level record (10000+140000+10000), not a sum"
    assert_not_contains "$RUN_OUT" "context_tokens=1120000" \
        "does not sum every record (the naive-sum regression)"
    assert_not_contains "$RUN_OUT" "context_tokens=220000" \
        "does not sum top-level records either (the scrape-contract regression)"
}

# The last record is SMALLER than an earlier one, so a max/first/sum regression
# inverts the verdict from ok to handoff rather than merely shifting a number.
test_a_smaller_last_record_wins() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_OK"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42"
    assert_contains "$RUN_OUT" "context_tokens=20000" \
        "the LAST record wins even when an earlier one is much larger"
    assert_contains "$RUN_OUT" "verdict=ok" \
        "a shrinking session reads ok — a first/max/sum regression would say handoff"
}

# Sub-workflow (isSidechain) records are another session's context, not this
# one's. The fixture's sidechain record is 900000 — far past threshold — so a
# leak would flip the verdict to handoff.
test_excludes_sidechain_records() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_ADVISE"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42"
    assert_not_contains "$RUN_OUT" "context_tokens=900000" \
        "a sub-workflow's context is excluded"
    assert_contains "$RUN_OUT" "verdict=advise" \
        "the sub-workflow's 900000 does not flip the verdict to handoff"
}

# The real on-disk tail is a `{"type":"summary"}` record with no usage. Reading
# `.[-1]` blindly instead of the last USAGE-bearing record finds nothing and
# would wrongly exit 2. Every fixture carries that tail; this names the reason.
test_ignores_a_trailing_usageless_record() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42"
    assert_exit 0 "$RUN_RC" "a trailing summary record does not defeat the read"
    assert_contains "$RUN_OUT" "context_tokens=200100" "reads past the usage-less tail"
}

# A partial trailing line is expected when a session is captured mid-write.
test_skips_a_malformed_trailing_line() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_PARTIAL"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42"
    assert_exit 0 "$RUN_RC" "a mid-write partial line does not fail the parse"
    assert_contains "$RUN_OUT" "context_tokens=150000" "reads the last COMPLETE record"
}

# --- verdict boundaries ------------------------------------------------------

# AT the threshold, not past it: `>=` vs `>` is the off-by-one this pins.
test_verdict_handoff_at_exactly_the_threshold() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42" CONTEXT_BUDGET_THRESHOLD=200100
    assert_contains "$RUN_OUT" "verdict=handoff" "context == threshold is handoff, not advise"
    assert_contains "$RUN_OUT" "pct_of_threshold=100" "renders exactly 100%"
}

# One token below the threshold must NOT be handoff.
test_verdict_advise_one_below_the_threshold() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42" CONTEXT_BUDGET_THRESHOLD=200101
    assert_contains "$RUN_OUT" "verdict=advise" "one token short of the threshold is not a handoff"
}

# The advisory band opens at exactly 80%.
test_verdict_advise_at_exactly_eighty_percent() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    # 200100 is exactly 80% of 250125.
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42" CONTEXT_BUDGET_THRESHOLD=250125
    assert_contains "$RUN_OUT" "verdict=advise" "80% of threshold enters the advisory band"
}

# Just below the band is ok — the other side of the same boundary.
test_verdict_ok_just_below_the_advisory_band() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    # 80% of 250130 is 200104, so 200100 sits just under the band.
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42" CONTEXT_BUDGET_THRESHOLD=250130
    assert_contains "$RUN_OUT" "verdict=ok" "just below 80% is ok, not advise"
}

# pct and verdict must never contradict each other. They used to be floored from
# two different expressions (`threshold*80/100` vs `context*100/threshold`), which
# could disagree: threshold=3/context=2 rendered "66% of threshold — approaching
# handoff", a row whose own two numbers point opposite ways. Only reachable at
# tiny thresholds, but the verdict is now derived FROM pct, so they agree by
# construction. This pins that: an `advise` verdict must never carry a pct under
# 80, whatever the threshold.
test_pct_and_verdict_never_contradict() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    # THE THRESHOLD IS CHOSEN, NOT ARBITRARY. At 250126 the two spellings
    # disagree: the old `advise_at = threshold*80/100` floors to exactly 200100,
    # so `context >= advise_at` was TRUE and the verdict read `advise`, while
    # `pct = context*100/threshold` floors to 79. That produced the row
    # "79% of threshold — approaching handoff": one run, two numbers pointing
    # opposite ways. Deriving the verdict from pct makes it `ok`.
    #
    # A threshold where both forms happen to agree (e.g. 300150) passes with AND
    # without the fix and pins nothing — verified by mutation, which is the only
    # thing that finds it.
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42" CONTEXT_BUDGET_THRESHOLD=250126
    assert_contains "$RUN_OUT" "pct_of_threshold=79" "pct floors to 79"
    assert_contains "$RUN_OUT" "verdict=ok" \
        "79% is ok — the old separate-floor form said advise, contradicting its own pct"
    assert_not_contains "$RUN_OUT" "verdict=advise" \
        "a sub-80 pct never carries an advise verdict"
}

# --- fail-loud paths ---------------------------------------------------------

test_missing_transcript_dir_fails_loud() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42"
    assert_exit 2 "$RUN_RC" "no transcript dir exits 2, never a silent 0"
    assert_contains "$RUN_OUT" "no transcript dir" "names the missing transcript"
    assert_not_contains "$RUN_OUT" "context_tokens=0" \
        "does NOT emit a zero reading (which would read as plenty of headroom)"
}

# A transcript that exists but holds no top-level reading. This is where the
# point-reading contract diverges from the scrape's: for a SUM, "nothing yet" is
# a real 0; for a POINT reading it is an unknown, and must fail loud.
test_no_toplevel_record_fails_loud() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_NO_TOPLEVEL"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42"
    assert_exit 2 "$RUN_RC" "a transcript with no top-level record exits 2"
    assert_not_contains "$RUN_OUT" "verdict=ok" \
        "absence must not be reported as a healthy budget"
}

test_no_subcommand_exits_1() {
    local sb
    new_sandbox sb
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            HOME="$sb" CLAUDE_PROJECTS_DIR="$sb/projects" \
            "$REAL_BASH" "$CTX_BUDGET" 2>&1)" || RUN_RC=$?
    assert_exit 1 "$RUN_RC" "no arguments is a usage error"
    assert_contains "$RUN_OUT" "usage:" "prints usage"
}

# The arity half of `[ "$#" -ne 2 ] || [ "$1" != "check" ]`. The 0-arg and
# bogus-subcommand cases both leave `-ne 2` untested: each fails the guard for
# the OTHER reason. These two pin the arity itself — a relaxed check would start
# parsing a wrong `$2` instead of refusing.
test_wrong_arity_exits_1() {
    local sb
    new_sandbox sb
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            HOME="$sb" CLAUDE_PROJECTS_DIR="$sb/projects" \
            "$REAL_BASH" "$CTX_BUDGET" check "$sb" extra-arg 2>&1)" || RUN_RC=$?
    assert_exit 1 "$RUN_RC" "a third argument is a usage error, not a silently ignored extra"
    assert_contains "$RUN_OUT" "usage:" "prints usage on the over-arity path"

    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            HOME="$sb" CLAUDE_PROJECTS_DIR="$sb/projects" \
            "$REAL_BASH" "$CTX_BUDGET" check 2>&1)" || RUN_RC=$?
    assert_exit 1 "$RUN_RC" "a bare 'check' with no worktree is a usage error"
    assert_contains "$RUN_OUT" "usage:" "prints usage on the under-arity path"
}

test_unknown_subcommand_exits_1() {
    local sb
    new_sandbox sb
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            HOME="$sb" CLAUDE_PROJECTS_DIR="$sb/projects" \
            "$REAL_BASH" "$CTX_BUDGET" bogus "$sb" 2>&1)" || RUN_RC=$?
    assert_exit 1 "$RUN_RC" "an unknown subcommand is a usage error, not a silent check"
}

# A non-numeric knob must fail loud rather than reach `[ ... -ge ... ]`, where a
# string operand is an "integer expression expected" error that would misclassify
# the verdict.
test_non_numeric_threshold_fails_loud() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42" CONTEXT_BUDGET_THRESHOLD=175k
    assert_exit 1 "$RUN_RC" "a non-numeric threshold exits 1"
    assert_contains "$RUN_OUT" "must be a positive integer" "names the offending knob"
    assert_not_contains "$RUN_OUT" "verdict=" "emits no verdict on a bad knob"
}

# A LEADING-ZERO knob is all digits, so a digits-only guard passes it — and then
# `$(())` reads it as octal while `[ -ge ]` reads it as decimal. Two arms, both
# reproduced against the pre-fix script, both regressions this pins:
#
#   0400000 -> emitted `pct_of_threshold=231` beside `verdict=advise`. The two
#   outputs of a single run CONTRADICTED each other, and a caller reading the
#   verdict alone would silently skip a handoff that was due — the exact
#   "plausible-looking wrong number" this script's fail-loud contract forbids.
test_leading_zero_octal_threshold_fails_loud() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42" CONTEXT_BUDGET_THRESHOLD=0400000
    assert_exit 1 "$RUN_RC" "a leading-zero (octal-parsed) threshold exits 1"
    assert_contains "$RUN_OUT" "no leading zeros" "names the leading-zero rule"
    assert_not_contains "$RUN_OUT" "verdict=" "emits no verdict on an octal-ambiguous knob"
    assert_not_contains "$RUN_OUT" "pct_of_threshold=" \
        "emits no percent either — the contradictory pct/verdict pair is the bug"
}

# The other arm: a leading-zero value containing 8 or 9 is an INVALID octal
# literal, so `$(())` errored twice and the script died on `pct: unbound
# variable` under `set -u` — a crash instead of an actionable message.
test_invalid_octal_threshold_fails_loud_not_crash() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42" CONTEXT_BUDGET_THRESHOLD=089000
    assert_exit 1 "$RUN_RC" "an invalid-octal threshold exits 1"
    assert_contains "$RUN_OUT" "no leading zeros" "prints the actionable message"
    assert_not_contains "$RUN_OUT" "unbound variable" "does not crash under set -u"
    assert_not_contains "$RUN_OUT" "value too great for base" \
        "does not leak a raw bash arithmetic error"
}

# The floor knob takes the same guard — the harden-one-knob-grep-every-sibling
# class: fixing the threshold and leaving its sibling exposed is the recurring
# defect this repo has recorded, so both knobs are pinned.
test_leading_zero_floor_fails_loud() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42" CONTEXT_BUDGET_FLOOR=091000
    assert_exit 1 "$RUN_RC" "a leading-zero floor exits 1 too, not just the threshold"
    assert_contains "$RUN_OUT" "CONTEXT_BUDGET_FLOOR" "names the offending knob"
}

# A zero threshold would divide by zero in the percent computation.
test_zero_threshold_fails_loud() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42" CONTEXT_BUDGET_THRESHOLD=0
    assert_exit 1 "$RUN_RC" "a zero threshold exits 1 rather than dividing by zero"
    # Assert WHICH guard fired. `0` is caught by the leading-zero arm, not by the
    # `-le 0` backstop below it — so a bare exit-1 assertion would not distinguish
    # the two, and would keep passing if the leading-zero arm were removed and the
    # backstop silently became the only thing standing between a bad knob and a
    # divide-by-zero. Naming the message pins the actual control flow.
    assert_contains "$RUN_OUT" "no leading zeros" \
        "the leading-zero guard catches it first; the -le 0 check is a backstop"
}

# The documented exit 3 (jq absent). Every other case in this file SKIPS when jq
# is missing, so without this one the no-jq branch is covered only in an
# environment that happens to lack jq — where every sibling case skips too and the
# suite goes dark rather than testing it. That is the
# self-skipping-test-hides-the-risky-branch class: skip-if-tool-absent covers only
# the present arm. So FORCE the absence instead, with jq genuinely installed:
# stub a bash-only PATH (BASH_ENV unset so /etc/bash_env cannot restore it),
# mirroring gate_age_unit's nojq mode.
test_missing_jq_exits_3() {
    if jq_missing; then
        skip_test "jq genuinely absent — this case must force absence, not observe it"
        return 0
    fi
    local sb stub
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    stub="$sb/stub-bin"
    command mkdir -p "$stub"
    command ln -sf "$REAL_BASH" "$stub/bash"
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
            PATH="$stub" HOME="$sb" CLAUDE_PROJECTS_DIR="$sb/projects" \
            "$REAL_BASH" "$CTX_BUDGET" check "$sb/.worktrees/issue-42" 2>&1)" || RUN_RC=$?
    assert_exit 3 "$RUN_RC" "an absent jq exits 3, its own documented code"
    assert_contains "$RUN_OUT" "jq not found on PATH" "names the missing tool"
    assert_not_contains "$RUN_OUT" "verdict=" \
        "emits no verdict — an unparsable transcript is not a healthy budget"
}

# A RELATIVE worktree arg must resolve to the same slug as an absolute one — the
# `abs="$(command pwd)/$worktree"` branch. Every other case here passes an
# absolute path, so that branch was unexercised; both sibling scripts that share
# this slug logic (golem-token-scrape.sh, golem-transcript-liveness.sh) carry the
# equivalent case. Asserting the SAME reading as the absolute call is what makes
# it meaningful: a broken prefix yields a different slug, hence no transcript and
# an exit 2, not merely a different number.
test_relative_worktree_arg_resolves_like_absolute() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    run_ctx_budget "$sb" ".worktrees/issue-42"
    assert_exit 0 "$RUN_RC" "a relative worktree arg resolves and reads cleanly"
    assert_contains "$RUN_OUT" "context_tokens=200100" \
        "the relative arg lands on the same slug as the absolute form"
    assert_contains "$RUN_OUT" "verdict=handoff" "and yields the same verdict"
}

# A trailing `/.` or `/` must NOT change the slug (#809). Every `.` and `/` maps
# to `-`, so `<wt>/.` and `<wt>/` name the same directory as `<wt>` while
# producing slugs one and two characters longer — a spurious exit 2 on a
# transcript that exists. `.` is the natural spelling for "this worktree" and
# the one a caller reaches for when `$PWD` is unavailable (the golem Phase C
# case), so it is the spelling most likely to be typed and was the one broken.
#
# THE ASSERTION IS SAMENESS, NOT SUCCESS. Checking merely for exit 0 would pass
# under any prefix bug that still happened to find *a* directory; asserting the
# same reading (200100 / handoff) as the absolute call is what makes a wrong
# slug fail — it resolves to a path with no transcript, hence exit 2 and no
# reading at all. Both cases were reproduced failing before the fix.
test_dot_worktree_arg_resolves_like_absolute() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    # `cd` into the worktree itself, then name it as `.` — the golem Phase C
    # shape, where the session's cwd IS the worktree being measured. The dir must
    # be created here: plant_transcript only stages the PROJECTS side (the
    # transcript dir named after the slug), never the worktree the slug is
    # derived from, because every other case in this suite passes the worktree
    # as a string and never enters it.
    command mkdir -p "$sb/.worktrees/issue-42"
    RUN_RC=0
    RUN_OUT="$(cd "$sb/.worktrees/issue-42" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            HOME="$sb" \
            CLAUDE_PROJECTS_DIR="$sb/projects" \
            "$REAL_BASH" "$CTX_BUDGET" check "." 2>&1)" || RUN_RC=$?
    assert_exit 0 "$RUN_RC" "a '.' worktree arg resolves and reads cleanly"
    assert_contains "$RUN_OUT" "context_tokens=200100" \
        "'.' lands on the same slug as the absolute form (no trailing '--')"
    assert_contains "$RUN_OUT" "verdict=handoff" "and yields the same verdict"
}

test_trailing_slash_worktree_arg_resolves_like_absolute() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    run_ctx_budget "$sb" ".worktrees/issue-42/"
    assert_exit 0 "$RUN_RC" "a trailing-slash worktree arg resolves and reads cleanly"
    assert_contains "$RUN_OUT" "context_tokens=200100" \
        "the trailing slash lands on the same slug (no trailing '-')"
    assert_contains "$RUN_OUT" "verdict=handoff" "and yields the same verdict"
}

# THE INTERLEAVED case — the one the two tests above cannot see (#809 review).
# `/.` and `/` alternate here, so a normalization written as two SEQUENTIAL
# loops (strip every `/.`, then strip every `/`) cannot converge: the `/.` pass
# does not match a string ending in `/`, exits, and never runs again after the
# `/` pass exposes a fresh `/.`. Both spellings agree on a bare trailing `.` or
# `/` and on `./.`, which is exactly why the single-iteration tests passed
# against the broken two-pass form — this fixture is the divergent input, and it
# is what forces the loop to be one pass over both patterns.
#
# `.//.`: two-pass leaves `<wt>/.` (slug gains a spurious `-`, exit 2 on a
# transcript that exists); the interleaved loop lands on `<wt>`.
test_interleaved_dot_slash_worktree_arg_resolves_like_absolute() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    run_ctx_budget "$sb" ".worktrees/issue-42/.//."
    assert_exit 0 "$RUN_RC" "an interleaved './/.'  worktree arg resolves and reads cleanly"
    assert_contains "$RUN_OUT" "context_tokens=200100" \
        "'.//.' lands on the same slug as the absolute form (loop converges)"
    assert_contains "$RUN_OUT" "verdict=handoff" "and yields the same verdict"
}

# The sibling interleaving, one character shorter: a trailing `/./`. Same
# divergence, reached from the other side (slash-last rather than dot-last).
test_trailing_dot_slash_worktree_arg_resolves_like_absolute() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    run_ctx_budget "$sb" ".worktrees/issue-42/./"
    assert_exit 0 "$RUN_RC" "a trailing '/./' worktree arg resolves and reads cleanly"
    assert_contains "$RUN_OUT" "context_tokens=200100" \
        "'/./' lands on the same slug as the absolute form (loop converges)"
    assert_contains "$RUN_OUT" "verdict=handoff" "and yields the same verdict"
}

# The ROOT GUARD (#809 review). `/` is the one path whose trailing `/` is its
# own name rather than a separator, so the loop must BREAK on it instead of
# stripping to the empty string. Untested, that branch could be deleted and
# every other case would still pass — while `check /` silently probed the
# projects base itself.
#
# ASSERT THE RESOLVED PROJECT DIR, not the exit code and not the echoed
# argument. Both were tried and both are TAUTOLOGIES here: `/` has no planted
# transcript with or without the guard, so exit 2 is satisfied either way, and
# the diagnostic echoes `$worktree` (the argument as typed, always `/`) rather
# than the normalized `$abs`. Only the PARENTHETICAL carries the difference —
# it prints `$project_dir`, which is `<base>/-` when the guard holds `/` intact
# and the bare `<base>/` when the loop strips it to the empty string. Verified
# by deleting the guard and re-running: the exit-code and echoed-arg forms of
# this test stayed green, this one fails.
test_root_worktree_arg_does_not_normalize_to_empty() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    run_ctx_budget "$sb" "/"
    assert_exit 2 "$RUN_RC" "the root dir has no transcript, so it fails loud"
    assert_contains "$RUN_OUT" "projects/-)" \
        "the root guard resolves '/' to the slug '-', not to an empty segment"
}

# ROOT-ADJACENT paths — reduced TO root by a strip rather than arriving as `/`
# (#809 review cycle 2). Distinct from the case above and not covered by it: the
# loop's `/)` arm only matches a path that is ALREADY `/` at the top of an
# iteration, and `${abs%/.}` on `/.` consumes the whole string in one step, so
# the arm never sees a `/` to match and `abs` lands on `""`.
#
# THE EMPTY STRING IS THE DANGEROUS OUTCOME, which is why this is asserted at
# all: an empty `abs` yields an empty `slug`, so `project_dir` becomes the
# projects BASE directory — which exists — and the `[ ! -d ]` fail-loud guard
# PASSES. The script would then scan the base dir and report a reading from the
# wrong session instead of failing. Asserting the resolved `projects/-)` is what
# separates the restored root from that collapse; exit 2 alone does not, since
# neither path has a transcript planted.
#
# The subdirectory tests above cannot reach this: `.worktrees/issue-42/...`
# always leaves a non-empty leading segment, so no strip can consume the path.
test_root_adjacent_worktree_args_restore_to_root() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb arg
    new_sandbox sb
    for arg in "/." "/./" "/.//."; do
        run_ctx_budget "$sb" "$arg"
        assert_exit 2 "$RUN_RC" "'$arg' has no transcript, so it fails loud"
        assert_contains "$RUN_OUT" "projects/-)" \
            "'$arg' restores to root (slug '-'), never collapsing to the projects base"
    done
}

# --- knobs + drift guard -----------------------------------------------------

test_threshold_and_floor_are_env_overridable() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_OK"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42" \
        CONTEXT_BUDGET_THRESHOLD=10000 CONTEXT_BUDGET_FLOOR=1234
    assert_contains "$RUN_OUT" "threshold=10000" "the threshold knob is honored"
    assert_contains "$RUN_OUT" "floor=1234" "the floor knob is honored"
    assert_contains "$RUN_OUT" "verdict=handoff" \
        "a lowered threshold re-classifies the same transcript"
}

test_emits_the_documented_default_threshold_and_floor() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_OK"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42"
    assert_contains "$RUN_OUT" "threshold=175000" "the derived default threshold"
    # Floor re-measured in #1056: 91000 -> 104000 (bimodal by session shape;
    # tuned to the ~104.4k worktree/golem cluster, this script's caller).
    assert_contains "$RUN_OUT" "floor=104000" "the measured default floor"
}

# config.sh's comment claims the two knobs must be EXPORTED because the consumer
# is reached as a subprocess. Nothing tested that claim: run_ctx_budget passes the
# vars straight into the child's environment, which works whether or not config.sh
# exports them — so dropping the `export` would leave every other case green while
# an operator's override silently reverted to the child's inlined defaults.
#
# This drives the real path: set the var, SOURCE config.sh, then invoke
# context-budget.sh as a plain child with no per-invocation env assignment. Only a
# genuine `export` carries the value across that boundary.
test_config_export_propagates_to_the_subprocess() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    # The override is set as a SHELL variable inside the child, NOT as an env
    # prefix on the invocation. That distinction is the whole test: a var passed
    # as `VAR=x cmd` is already in cmd's environment and propagates to
    # grandchildren whether or not config.sh exports it — so an env-prefix
    # version of this test passes with the `export` line deleted, which a
    # mutation round caught. Assigning it as a plain shell variable means only
    # config.sh's own `export` can carry it across the subprocess boundary.
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            HOME="$sb" CLAUDE_PROJECTS_DIR="$sb/projects" \
            "$REAL_BASH" -c 'CONTEXT_BUDGET_THRESHOLD=999999; . "$1"; "$2" check "$3"' \
            _ "$CONFIG_SH" "$CTX_BUDGET" "$sb/.worktrees/issue-42" 2>&1)" || RUN_RC=$?
    assert_exit 0 "$RUN_RC" "the sourced-config subprocess call succeeds"
    assert_contains "$RUN_OUT" "threshold=999999" \
        "the override crosses the subprocess boundary — proves the export"
    assert_not_contains "$RUN_OUT" "threshold=175000" \
        "the child did NOT fall back to its own inlined default"
    assert_contains "$RUN_OUT" "verdict=ok" \
        "and the propagated value actually drove the verdict"
}

# context-budget.sh inlines its defaults so it runs standalone; config.sh also
# declares them for the scripts that source it. Two copies of a number drift, so
# pin them equal — the same guard golem-notify.sh's inlined sink defaults carry.
test_defaults_match_config_sh() {
    local script_threshold script_floor cfg_threshold cfg_floor
    script_threshold="$(command sed -n 's/^: "${CONTEXT_BUDGET_THRESHOLD:=\([0-9]*\)}"$/\1/p' "$CTX_BUDGET")"
    script_floor="$(command sed -n 's/^: "${CONTEXT_BUDGET_FLOOR:=\([0-9]*\)}"$/\1/p' "$CTX_BUDGET")"
    cfg_threshold="$(command sed -n 's/^: "${CONTEXT_BUDGET_THRESHOLD:=\([0-9]*\)}"$/\1/p' "$CONFIG_SH")"
    cfg_floor="$(command sed -n 's/^: "${CONTEXT_BUDGET_FLOOR:=\([0-9]*\)}"$/\1/p' "$CONFIG_SH")"
    assert_not_empty "$script_threshold" "context-budget.sh declares a threshold default"
    assert_not_empty "$cfg_threshold" "config.sh declares a threshold default"
    assert_equals "$script_threshold" "$cfg_threshold" "threshold defaults agree across the two files"
    assert_not_empty "$script_floor" "context-budget.sh declares a floor default"
    assert_not_empty "$cfg_floor" "config.sh declares a floor default"
    assert_equals "$script_floor" "$cfg_floor" "floor defaults agree across the two files"
}

# --- checkpoint handoff_marker (#1056) -------------------------------------
#
# The marker records what a handoff cost (R), turning the parameter #784 had to
# sweep into one a later derivation looks up. The testable surface is the
# SCHEMA, not the prose: `checkpoint` sets additionalProperties:false, so a
# field that is documented but not declared makes every state file carrying it
# invalid — the marker would be written by the handing-off session and then
# rejected on resume, which is exactly the silent loss it exists to prevent.

# Emit a checkpoint carrying a fully-populated marker, as handoff-protocol.md
# specifies one. Every key here must be schema-declared or the resume breaks.
marker_checkpoint_json() {
    command cat <<'EOF'
{
  "completed_phase": "plan",
  "next_action": "resume at the plan gate",
  "handoff_marker": {
    "context_tokens": 197956,
    "threshold": 175000,
    "floor": 104000,
    "pct_of_threshold": 113,
    "at": "2026-09-16T05:10:00Z",
    "r_measured": 3,
    "r_measured_note": "read state file, plan, and corpus",
    "r_measured_framings": { "strict_reorientation": 3, "all_before_first_edit": 9 },
    "note": "handoff taken at the plan-approved phase boundary"
  }
}
EOF
}

test_checkpoint_marker_keys_are_all_schema_declared() {
    if jq_missing; then
        skip_test "jq not available (schema check needs jq)"
        return 0
    fi
    local undeclared
    # Every key the protocol writes, checked against the schema's declared
    # properties. Fails loudly naming the offender rather than just a count.
    undeclared="$(marker_checkpoint_json | command jq -r --slurpfile s "$STATE_SCHEMA" '
        ($s[0].properties.checkpoint.properties) as $cp
        | [ keys_unsorted[] | select($cp[.] == null) ]
        + [ .handoff_marker | keys_unsorted[]
            | select($cp.handoff_marker.properties[.] == null)
            | "handoff_marker." + . ]
        | join(",")')"
    assert_equals "" "$undeclared" "every marker checkpoint key is schema-declared"
}

# Validate an INSTANCE against the nested checkpoint/handoff_marker schema.
# tests/validate-contracts.sh's jq_validate_against_schema is top-level only by
# its own documented contract, so it cannot reach checkpoint.handoff_marker --
# hence this nested walker. Prints one line per violation; silence == valid.
#
# Behavioral, not declarative: the earlier keys-are-declared test reads the
# schema's own metadata, which would still pass if additionalProperties were
# quietly loosened. This runs real documents through and asserts the OUTCOME.
validate_marker_instance() {
    local instance="$1"
    command jq -n --slurpfile s "$STATE_SCHEMA" --slurpfile d "$instance" '
        ($s[0].properties.checkpoint) as $cp | ($d[0]) as $doc |
        def jstype: if type == "number" and (. == floor) then "integer" else type end;
        def check($obj; $sch; $path):
            [ ( select($sch.additionalProperties == false)
                | $obj | keys_unsorted[] as $k
                | select($sch.properties[$k] == null)
                | "\($path).\($k): undeclared property" ),
              ( $obj | to_entries[] as $kv
                | ($sch.properties[$kv.key]) as $p
                | select($p != null and $p.type != null)
                | (if ($p.type | type) == "array" then $p.type else [$p.type] end) as $want
                | select(($want | index($kv.value | jstype)) == null)
                | "\($path).\($kv.key): want \($want|join("|")), got \($kv.value|jstype)" ),
              # A sub-schema under additionalProperties types the VALUES of an
              # open map (r_measured_framings: every value must be an integer).
              # Without this arm the map is declared but its contents unchecked,
              # so a string framing would validate -- the gate asserting a
              # property it does not actually enforce.
              ( $obj | to_entries[] as $kv
                | ($sch.properties[$kv.key]) as $p
                | select($p != null
                         and ($p.additionalProperties | type) == "object"
                         and $p.additionalProperties.type != null
                         and ($kv.value | type) == "object")
                | ($p.additionalProperties.type) as $vt
                | $kv.value | to_entries[] as $inner
                | select(($inner.value | jstype) != $vt)
                | "\($path).\($kv.key).\($inner.key): want \($vt), got \($inner.value|jstype)" ) ];
        (check($doc; $cp; "checkpoint")
         + (if $doc.handoff_marker then
              check($doc.handoff_marker; $cp.properties.handoff_marker; "handoff_marker")
            else [] end))[]' 2>&1
}

# A well-formed marker must validate. This is the control: without it, a walker
# that rejected everything would make the rejection cases below pass vacuously.
test_wellformed_marker_instance_validates() {
    if jq_missing; then
        skip_test "jq not available (schema check needs jq)"
        return 0
    fi
    local tmp out
    tmp="$(command mktemp)"
    marker_checkpoint_json >"$tmp"
    out="$(validate_marker_instance "$tmp")"
    command rm -f "$tmp"
    assert_equals "" "$out" "a well-formed handoff_marker instance validates"
}

# additionalProperties:false is what makes the declaration load-bearing. Drive a
# real document carrying an undeclared nested key and assert it is REJECTED --
# reading the schema's own additionalProperties would restate the diff instead.
test_checkpoint_rejects_undeclared_properties() {
    if jq_missing; then
        skip_test "jq not available (schema check needs jq)"
        return 0
    fi
    local tmp out
    tmp="$(command mktemp)"
    marker_checkpoint_json |
        command jq '.handoff_marker.bogus_key = "nope" | .other_bogus = 1' >"$tmp"
    out="$(validate_marker_instance "$tmp")"
    command rm -f "$tmp"
    assert_contains "$out" "handoff_marker.bogus_key: undeclared property" \
        "an undeclared handoff_marker key is rejected"
    assert_contains "$out" "checkpoint.other_bogus: undeclared property" \
        "an undeclared checkpoint key is rejected"
}

# r_measured is integer-or-null; anything else must be refused. Pins the TYPE
# union behaviorally -- a string sneaking through would make R uncountable.
test_marker_rejects_wrong_r_measured_type() {
    if jq_missing; then
        skip_test "jq not available (schema check needs jq)"
        return 0
    fi
    local tmp out
    tmp="$(command mktemp)"
    marker_checkpoint_json | command jq '.handoff_marker.r_measured = "three"' >"$tmp"
    out="$(validate_marker_instance "$tmp")"
    command rm -f "$tmp"
    assert_contains "$out" "handoff_marker.r_measured" \
        "a non-integer, non-null r_measured is rejected"
}

# r_measured's type is an ARRAY (["integer","null"]); every other marker field
# spells a SCALAR type. Those take the other branch of the walker's ternary, so
# without this case the branch covering most of the schema has no negative test
# and a wrapping bug would ship behind a green suite.
test_marker_rejects_wrong_scalar_typed_field() {
    if jq_missing; then
        skip_test "jq not available (schema check needs jq)"
        return 0
    fi
    local tmp out
    tmp="$(command mktemp)"
    marker_checkpoint_json |
        command jq '.handoff_marker.context_tokens = "lots" | .handoff_marker.at = 42' >"$tmp"
    out="$(validate_marker_instance "$tmp")"
    command rm -f "$tmp"
    assert_contains "$out" "handoff_marker.context_tokens: want integer, got string" \
        "a string in an integer-typed field is rejected (scalar-type branch)"
    assert_contains "$out" "handoff_marker.at: want string, got integer" \
        "an integer in a string-typed field is rejected (scalar-type branch)"
}

# r_measured_framings is an open map whose VALUES are typed. Declaring the map
# without checking its contents would let a string framing validate.
test_marker_rejects_non_integer_framing_value() {
    if jq_missing; then
        skip_test "jq not available (schema check needs jq)"
        return 0
    fi
    local tmp out
    tmp="$(command mktemp)"
    marker_checkpoint_json |
        command jq '.handoff_marker.r_measured_framings.strict_reorientation = "three"' >"$tmp"
    out="$(validate_marker_instance "$tmp")"
    command rm -f "$tmp"
    assert_contains "$out" "r_measured_framings.strict_reorientation: want integer, got string" \
        "a non-integer framing value is rejected (additionalProperties sub-schema)"
}

# The null arm specifically: the handing-off session CANNOT know R, so it must
# be able to emit a conforming marker with r_measured unset-but-present.
test_marker_accepts_null_r_measured_instance() {
    if jq_missing; then
        skip_test "jq not available (schema check needs jq)"
        return 0
    fi
    local tmp out
    tmp="$(command mktemp)"
    marker_checkpoint_json | command jq '.handoff_marker.r_measured = null' >"$tmp"
    out="$(validate_marker_instance "$tmp")"
    command rm -f "$tmp"
    assert_equals "" "$out" "r_measured=null validates (the write side emits it)"
}

# FAIL OPEN: the marker is telemetry riding on a checkpoint that has a job to
# do. A checkpoint WITHOUT one must stay valid — if the field were ever made
# required, an ordinary /clear checkpoint would fail to resume.
test_checkpoint_without_marker_is_still_valid() {
    if jq_missing; then
        skip_test "jq not available (schema check needs jq)"
        return 0
    fi
    local required
    required="$(command jq -r '.properties.checkpoint.required // [] | join(",")' "$STATE_SCHEMA")"
    assert_not_contains "$required" "handoff_marker" "a marker-less checkpoint still resumes (fail open)"
}

# The newest-mtime session is the active one. After a handoff the fresh session
# is a NEW file, so reading the newest is what makes the size drop back to the
# floor; reading an older one would re-trigger a handoff that already happened.
test_reads_the_newest_session_transcript() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb dir
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    dir="$sb/projects/$(slug_for "$sb/.worktrees/issue-42")"
    # A second, NEWER session file standing in for the post-handoff session.
    #
    # THE NAME IS LOad-BEARING. plant_transcript writes `session.jsonl`, so this
    # file must sort AFTER it alphabetically for the test to mean anything: glob
    # order and mtime order have to DISAGREE, otherwise a "take the first file"
    # regression picks the same file the correct mtime comparison does and the
    # case passes with and without the fix. (Named `newer.jsonl` it sorts BEFORE
    # `session.jsonl` and this test is a tautology — caught by a mutation round,
    # which is the only thing that can find it.)
    command printf '%s\n' "$TRANSCRIPT_CTX_OK" >"$dir/zz-newest.jsonl"
    # Push the OLD file's mtime into the past rather than touching the new one to
    # "now". Both files are created within the same second, and `-nt` compares
    # whole seconds on many filesystems — so a bare `touch` of the newer file
    # leaves the two mtimes EQUAL, `-nt` is false, and the test fails
    # intermittently depending on where the second boundary lands. Backdating the
    # older file makes the ordering unambiguous and the case deterministic.
    command touch -t 202001010000 "$dir/session.jsonl"
    run_ctx_budget "$sb" "$sb/.worktrees/issue-42"
    assert_contains "$RUN_OUT" "context_tokens=20000" "reads the newest session, not the first"
    assert_contains "$RUN_OUT" "verdict=ok" "a post-handoff session reads back at the floor"
}

# --- session-id resolution (#1278) --------------------------------------------
#
# A solo /workflow:golem enters its worktree with EnterWorktree from a session
# launched ELSEWHERE, so its transcript sits under the LAUNCH dir's slug and the
# worktree slug dir never exists. Each fixture gives every transcript a distinct
# reading (200100 / 20000), so reading the wrong file changes the number.

# run_ctx_self <sb> <cwd> <arg> [VAR=VAL...] — run from <cwd> (created), so a
# `.` arg or an arg equal to <cwd> is a self-check. Captures RUN_RC/RUN_OUT.
run_ctx_self() {
    local sb="$1" cwd="$2" arg="$3"
    shift 3
    command mkdir -p "$cwd"
    RUN_RC=0
    RUN_OUT="$(cd "$cwd" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uCONTEXT_BUDGET_FLOOR -uCONTEXT_BUDGET_THRESHOLD \
            -uCLAUDE_CODE_SESSION_ID \
            HOME="$sb" \
            CLAUDE_PROJECTS_DIR="$sb/projects" \
            "$@" \
            "$REAL_BASH" "$CTX_BUDGET" check "$arg" 2>&1)" || RUN_RC=$?
}

# The issue's layout: transcript under the ANCESTOR's slug, none under the
# worktree's. Without session-id resolution this is exit 2.
test_solo_golem_transcript_under_launch_dir_slug() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb launch
    new_sandbox sb
    launch="$sb/projects/$(slug_for "$sb")"
    command mkdir -p "$launch"
    command printf '%s\n' "$TRANSCRIPT_CTX_HANDOFF" >"$launch/sid-1278.jsonl"
    run_ctx_self "$sb" "$sb/.worktrees/issue-42" "." CLAUDE_CODE_SESSION_ID=sid-1278
    assert_exit 0 "$RUN_RC" "a solo golem's self-check finds its transcript by session id"
    assert_contains "$RUN_OUT" "context_tokens=200100" "reads the session's own transcript"
    assert_contains "$RUN_OUT" "verdict=handoff" "so the handoff can fire"

    # The absolute spelling of the caller's own cwd is a self-check too.
    run_ctx_self "$sb" "$sb/.worktrees/issue-42" "$sb/.worktrees/issue-42" CLAUDE_CODE_SESSION_ID=sid-1278
    assert_contains "$RUN_OUT" "context_tokens=200100" "an absolute arg equal to cwd also resolves by id"
    # Trailing-separator spellings are normalized BEFORE the abs==pwd gate.
    run_ctx_self "$sb" "$sb/.worktrees/issue-42" "./" CLAUDE_CODE_SESSION_ID=sid-1278
    assert_contains "$RUN_OUT" "context_tokens=200100" "'./' is a self-check too"
    run_ctx_self "$sb" "$sb/.worktrees/issue-42" "$sb/.worktrees/issue-42/" CLAUDE_CODE_SESSION_ID=sid-1278
    assert_contains "$RUN_OUT" "context_tokens=200100" "a trailing-slash absolute self path is a self-check too"

    # Control: the same layout WITHOUT the id is the original bug (exit 2), so
    # the case above passes only because of the id lookup.
    run_ctx_self "$sb" "$sb/.worktrees/issue-42" "."
    assert_exit 2 "$RUN_RC" "without the id the worktree slug dir is missing (the #1278 bug)"

    # The same id under THREE project dirs: the newest by mtime wins. The newest
    # copy sits in the MIDDLE of glob order, so both a "take the first match"
    # and a "take the last match" regression read a backdated copy instead. The
    # names hold that order in C and en_US collation alike: `-0-` < `-5-` <
    # the launch slug (`-tmp…`/`-var…`), whether or not the `-` is ignored.
    command mkdir -p "$sb/projects/-0-first" "$sb/projects/-5-mid"
    command printf '%s\n' "$TRANSCRIPT_CTX_HANDOFF" >"$sb/projects/-0-first/sid-1278.jsonl"
    command printf '%s\n' "$TRANSCRIPT_CTX_OK" >"$sb/projects/-5-mid/sid-1278.jsonl"
    command touch -t 202001010000 "$launch/sid-1278.jsonl" "$sb/projects/-0-first/sid-1278.jsonl"
    run_ctx_self "$sb" "$sb/.worktrees/issue-42" "." CLAUDE_CODE_SESSION_ID=sid-1278
    assert_contains "$RUN_OUT" "context_tokens=20000" "with the id under several dirs, the newest file wins"
}

# Several sessions sharing a dir: "newest file" picks a sibling, the id does not.
test_session_id_beats_the_newest_file() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb wt dir
    new_sandbox sb
    wt="$sb/.worktrees/issue-42"
    dir="$sb/projects/$(slug_for "$wt")"
    command mkdir -p "$dir"
    command printf '%s\n' "$TRANSCRIPT_CTX_HANDOFF" >"$dir/sid-mine.jsonl"
    command printf '%s\n' "$TRANSCRIPT_CTX_OK" >"$dir/zz-other.jsonl"
    # Backdate the session's own file so the sibling is unambiguously newer.
    command touch -t 202001010000 "$dir/sid-mine.jsonl"
    run_ctx_self "$sb" "$wt" "." CLAUDE_CODE_SESSION_ID=sid-mine
    assert_contains "$RUN_OUT" "context_tokens=200100" "the id picks the session's file over a newer sibling"
    run_ctx_self "$sb" "$wt" "."
    assert_contains "$RUN_OUT" "context_tokens=20000" "control: without the id the newest file wins"
}

# An OBSERVER (golem-status, handoff-relaunch) asks about ANOTHER worktree while
# carrying its own session id. It must read the golem's transcript, never its own.
test_observer_ignores_its_own_session_id() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb launch
    new_sandbox sb
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    launch="$sb/projects/$(slug_for "$sb")"
    command mkdir -p "$launch"
    command printf '%s\n' "$TRANSCRIPT_CTX_OK" >"$launch/sid-orch.jsonl"
    run_ctx_self "$sb" "$sb" "$sb/.worktrees/issue-42" CLAUDE_CODE_SESSION_ID=sid-orch
    assert_exit 0 "$RUN_RC" "an observer check reads cleanly"
    assert_contains "$RUN_OUT" "context_tokens=200100" "reads the GOLEM's transcript"
    assert_not_contains "$RUN_OUT" "context_tokens=20000" "never the observer's own session"

    # The documented CONTRACT for an observer whose cwd IS the golem's worktree:
    # the gate cannot tell it from a self-check, so with the id set it reads the
    # caller's own session (pinned so a change to that is deliberate), and the
    # usage() opt-out (id unset) reads the golem's.
    run_ctx_self "$sb" "$sb/.worktrees/issue-42" "." CLAUDE_CODE_SESSION_ID=sid-orch
    assert_contains "$RUN_OUT" "context_tokens=20000" "cwd == target with the id set reads the CALLER (documented)"
    run_ctx_self "$sb" "$sb/.worktrees/issue-42" "."
    assert_contains "$RUN_OUT" "context_tokens=200100" "the documented opt-out (id unset) reads the golem's"
}

# The id becomes a glob component, so a value with `/` must not be followed.
test_unsafe_session_id_is_ignored() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb wt
    new_sandbox sb
    wt="$sb/.worktrees/issue-42"
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    # Reachable as $base/<any dir>/../elsewhere/evil.jsonl if the id were trusted.
    command mkdir -p "$sb/projects/elsewhere"
    command printf '%s\n' "$TRANSCRIPT_CTX_OK" >"$sb/projects/elsewhere/evil.jsonl"
    run_ctx_self "$sb" "$wt" "." CLAUDE_CODE_SESSION_ID=../elsewhere/evil
    assert_exit 0 "$RUN_RC" "an unsafe id falls back to the slug path"
    assert_contains "$RUN_OUT" "context_tokens=200100" "the traversal target is never read"

    # A glob id. Two layers keep it literal: the charset guard rejects it, and the
    # id is double-quoted inside the lookup glob anyway. Pinned so that losing
    # BOTH (which would match every transcript and take the newest, the
    # elsewhere/evil.jsonl decoy) shows up as a wrong reading.
    command touch -t 202001010000 "$sb/projects/$(slug_for "$wt")/session.jsonl"
    run_ctx_self "$sb" "$wt" "." "CLAUDE_CODE_SESSION_ID=*"
    assert_contains "$RUN_OUT" "context_tokens=200100" "a glob id is never expanded"
}

# An id with no matching file falls back to the slug path; with no slug dir
# either, the exit-2 message names both lookups.
test_unmatched_session_id_falls_back_to_slug() {
    if jq_missing; then
        skip_test "jq not available (context-budget needs jq)"
        return 0
    fi
    local sb wt
    new_sandbox sb
    wt="$sb/.worktrees/issue-42"
    plant_transcript "$sb" 42 "$TRANSCRIPT_CTX_HANDOFF"
    run_ctx_self "$sb" "$wt" "." CLAUDE_CODE_SESSION_ID=sid-absent
    assert_exit 0 "$RUN_RC" "an unmatched id falls back to the slug dir"
    assert_contains "$RUN_OUT" "context_tokens=200100" "and reads it"

    run_ctx_self "$sb" "$sb/.worktrees/issue-99" "." CLAUDE_CODE_SESSION_ID=sid-absent
    assert_exit 2 "$RUN_RC" "no id match and no slug dir still fails loud"
    assert_contains "$RUN_OUT" "no sid-absent.jsonl under" "the message names the session lookup too"
    # Same on the other exit-2 path: the slug dir exists but holds no transcript.
    command mkdir -p "$sb/projects/$(slug_for "$sb/.worktrees/issue-77")"
    run_ctx_self "$sb" "$sb/.worktrees/issue-77" "." CLAUDE_CODE_SESSION_ID=sid-absent
    assert_exit 2 "$RUN_RC" "an empty slug dir with no id match fails loud"
    assert_contains "$RUN_OUT" "no sid-absent.jsonl under" "and that message names the session lookup too"
}

run_test test_reads_last_toplevel_record_not_a_sum "reads the last top-level record, not a sum"
run_test test_a_smaller_last_record_wins "a smaller last record wins over a larger earlier one"
run_test test_excludes_sidechain_records "excludes sub-workflow records"
run_test test_ignores_a_trailing_usageless_record "reads past a trailing usage-less record"
run_test test_skips_a_malformed_trailing_line "skips a malformed trailing line"
run_test test_verdict_handoff_at_exactly_the_threshold "handoff at exactly the threshold"
run_test test_verdict_advise_one_below_the_threshold "advise one token below the threshold"
run_test test_verdict_advise_at_exactly_eighty_percent "advise at exactly 80% of threshold"
run_test test_verdict_ok_just_below_the_advisory_band "ok just below the advisory band"
run_test test_pct_and_verdict_never_contradict "pct and verdict never contradict each other"
run_test test_missing_transcript_dir_fails_loud "missing transcript dir fails loud (exit 2)"
run_test test_no_toplevel_record_fails_loud "no top-level record fails loud (exit 2)"
run_test test_no_subcommand_exits_1 "no subcommand is a usage error"
run_test test_unknown_subcommand_exits_1 "unknown subcommand is a usage error"
run_test test_wrong_arity_exits_1 "wrong argument count is a usage error (pins -ne 2)"
run_test test_non_numeric_threshold_fails_loud "non-numeric threshold fails loud"
run_test test_leading_zero_octal_threshold_fails_loud "leading-zero threshold fails loud (octal/decimal split)"
run_test test_invalid_octal_threshold_fails_loud_not_crash "invalid-octal threshold fails loud, does not crash"
run_test test_leading_zero_floor_fails_loud "leading-zero floor fails loud too (sibling knob)"
run_test test_zero_threshold_fails_loud "zero threshold fails loud"
run_test test_threshold_and_floor_are_env_overridable "threshold + floor are env-overridable"
run_test test_emits_the_documented_default_threshold_and_floor "emits the documented defaults"
run_test test_relative_worktree_arg_resolves_like_absolute "a relative worktree arg resolves like an absolute one"
run_test test_dot_worktree_arg_resolves_like_absolute "a '.' worktree arg resolves like an absolute one (#809)"
run_test test_trailing_slash_worktree_arg_resolves_like_absolute "a trailing-slash worktree arg resolves like an absolute one (#809)"
run_test test_interleaved_dot_slash_worktree_arg_resolves_like_absolute "an interleaved './/.' worktree arg resolves like an absolute one (#809)"
run_test test_trailing_dot_slash_worktree_arg_resolves_like_absolute "a trailing '/./' worktree arg resolves like an absolute one (#809)"
run_test test_root_worktree_arg_does_not_normalize_to_empty "the root '/' guard does not normalize to empty (#809)"
run_test test_root_adjacent_worktree_args_restore_to_root "root-adjacent args ('/.', '/./') restore to root (#809)"
run_test test_missing_jq_exits_3 "an absent jq exits 3 (absence forced, not observed)"
run_test test_config_export_propagates_to_the_subprocess "config.sh export propagates to the subprocess"
run_test test_defaults_match_config_sh "defaults match config.sh (drift guard)"
run_test test_reads_the_newest_session_transcript "reads the newest session transcript"
run_test test_solo_golem_transcript_under_launch_dir_slug "solo golem: transcript under the launch dir's slug, found by session id (#1278)"
run_test test_session_id_beats_the_newest_file "the session id beats a newer sibling transcript (#1278)"
run_test test_observer_ignores_its_own_session_id "an observer check ignores its own session id (#1278)"
run_test test_unsafe_session_id_is_ignored "an unsafe session id is never used as a path (#1278)"
run_test test_unmatched_session_id_falls_back_to_slug "an unmatched session id falls back to the slug dir (#1278)"
run_test test_checkpoint_marker_keys_are_all_schema_declared "handoff_marker keys are all schema-declared (#1056)"
run_test test_wellformed_marker_instance_validates "a well-formed marker instance validates (control)"
run_test test_checkpoint_rejects_undeclared_properties "an undeclared nested key is rejected (instance-level)"
run_test test_marker_rejects_wrong_r_measured_type "a wrong-typed r_measured is rejected (instance-level)"
run_test test_marker_rejects_wrong_scalar_typed_field "a wrong-typed scalar field is rejected (other ternary branch)"
run_test test_marker_rejects_non_integer_framing_value "a non-integer framing value is rejected (sub-schema)"
run_test test_marker_accepts_null_r_measured_instance "r_measured=null validates (write side)"
run_test test_checkpoint_without_marker_is_still_valid "a marker-less checkpoint still resumes (fail open)"

generate_report
