# shellcheck shell=bash
# golem-status.sh — golem helper-script tests (issue #564 split).
#
# Covers empty-state rendering, the _gate_age_suffix silent no-op arms (#432), and the level-scaled --watch sweep (#304).
#
# Sourced by tests/validate-golem-scripts.sh, which defines the path consts
# (LAUNCH / WT_NEW / STATUS / ...) and sources tests/lib/golem-sandbox.sh for the
# shared sandbox plumbing (new_sandbox / run_in / ...) BEFORE this file. This
# fragment therefore only DEFINES test functions; the entry point dispatches them
# from its explicit ordered run_test list.

# --- golem-status.sh --------------------------------------------------------

# Empty status dir + no sessions + no pool → "No active golems", exit 0. Uses a
# status dir guaranteed empty (the fresh sandbox's). jq-gated only because the
# script uses jq for the table; the empty-state branch exits before jq, but keep
# the guard for the planted-row sibling below.
test_status_empty_reports_no_golems() {
    local sb
    new_sandbox sb
    run_in "$sb" "$STATUS"
    assert_exit 0 "$RUN_RC" "golem-status with no golems exits 0"
    assert_contains "$RUN_OUT" "No active golems" "reports no active golems"
}

# A planted golem-N.json cache renders a status row (smoke test of the jq table).
test_status_renders_planted_row() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (golem-status table needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    command cat >"$sb/.worktrees/.status/golem-42.json" <<'EOF'
{ "golem": "golem-42", "issue": 42, "branch": "feature/issue-42",
  "state": "impl", "phase": "make-it-work", "blocking": false }
EOF
    run_in "$sb" "$STATUS"
    assert_exit 0 "$RUN_RC" "golem-status exits 0 with a planted cache row"
    assert_contains "$RUN_OUT" "golem-42" "renders the planted golem row"
    assert_contains "$RUN_OUT" "GOLEM" "prints the table header"
}

# An ABSOLUTE GOLEM_STATUS_DIR is read where it points (#1188). The relative
# default dir holds a DIFFERENT golem as a control: the absolute row must render
# and the control must not, so the test fails both if the resolver joins the
# root onto the absolute path (empty dir — "No active golems") and if it ignores
# the override and reads the default. run_in pins the relative default, so this
# case spells the same scrubbed environment with the absolute dir instead.
test_status_absolute_status_dir_reads_it() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (golem-status table needs jq)"
        return 0
    fi
    local sb abs
    new_sandbox sb
    abs="$sb/abs-status"
    command mkdir -p "$abs"
    command cat >"$abs/golem-42.json" <<'EOF'
{ "golem": "golem-42", "issue": 42, "branch": "feature/issue-42",
  "state": "impl", "phase": "make-it-work", "blocking": false }
EOF
    command cat >"$sb/.worktrees/.status/golem-43.json" <<'EOF'
{ "golem": "golem-43", "issue": 43, "branch": "feature/issue-43",
  "state": "impl", "phase": "make-it-work", "blocking": false }
EOF
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
            HOME="$sb" \
            GOLEM_PLUGIN_PROBE="$sb/no-plugin-probe" \
            TMUX= TMUX_TMPDIR="${SANDBOX_TMUX_DIR:-$sb/.tmux}" \
            GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_STATUS_DIR="$abs" \
            GOLEM_BASE_REF=HEAD \
            GOLEM_WORKTREE_LOCAL_FILES="" \
            "$REAL_BASH" "$STATUS" 2>&1)" || RUN_RC=$?
    assert_exit 0 "$RUN_RC" "golem-status exits 0 with an absolute status dir"
    assert_contains "$RUN_OUT" "golem-42" \
        "the row under the absolute GOLEM_STATUS_DIR renders"
    assert_not_contains "$RUN_OUT" "golem-43" \
        "the relative default dir is not consulted when the status dir is absolute"
}

# Gate age (#422): a fresh dated `gate` renders the "(gated Nm ago)" suffix so a
# stale-vs-fresh gate is visually distinguishable even if a clearing line was
# missed. Plant a cache row (so the BLOCKED section renders) plus a feed gate
# whose `ts` is a recent-but-non-zero age; the render must carry a "(gated …
# ago)" suffix. jq-gated like the sibling BLOCKED tests.
test_status_blocked_shows_gate_age() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed snapshot + age derivation need jq)"
        return 0
    fi
    local sb sd ts
    new_sandbox sb
    sd="$sb/.worktrees/.status"
    command cat >"$sd/golem-3.json" <<'EOF'
{ "golem": "golem-3", "issue": 3, "branch": "feature/issue-3",
  "state": "impl", "phase": "make-it-work", "blocking": false }
EOF
    # A gate dated ~2 minutes ago: recent enough to stay inside the TTL, old
    # enough that _fmt_dur renders "2m" (a non-zero, human-visible age).
    ts="$(command date -u -d '130 seconds ago' +%FT%TZ 2>/dev/null || # lint-allow-gnu-flag: GNU form, BSD -v fallback on the next line
        command date -u -v-130S +%FT%TZ 2>/dev/null)"
    command cat >"$sd/feed.jsonl" <<EOF
{"golem":"golem-3","event":"gate","message":"push gate","ts":"$ts"}
EOF
    run_in "$sb" "$STATUS"
    assert_exit 0 "$RUN_RC" "golem-status exits 0 with a dated gate"
    assert_contains "$RUN_OUT" "(gated " \
        "the BLOCKED render carries a (gated Nm ago) age suffix (#422)"
}

# (repo, golem) keying (#1527): gate-watch prints another repo's golem as
# `golem-N@<repo>`, and its age must come from THAT repo's line. Repo A's gate is
# dated; repo B's later line for the same id is not. A golem-only read would take
# B's line (the latest) and print nothing; the bare id reads only this
# checkout's key or a repo-less line, so it borrows neither repo's age.
test_gate_age_suffix_keys_repo() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (_gate_age_suffix reads the feed with jq)"
        return 0
    fi
    local sb ts out feed
    new_sandbox sb
    feed="$sb/.worktrees/.status/feed.jsonl"
    ts="$(command date -u -d '130 seconds ago' +%FT%TZ 2>/dev/null || # lint-allow-gnu-flag: GNU form, BSD -v fallback on the next line
        command date -u -v-130S +%FT%TZ 2>/dev/null)"
    command cat >"$feed" <<EOF
{"golem":"golem-3","repo":"repoA-1","event":"gate","message":"gate A","ts":"$ts"}
{"golem":"golem-3","repo":"repoB-2","event":"gate","message":"gate B","ts":"not-a-date"}
EOF
    gate_age_unit out "$sb" golem-3@repoA-1 "$feed" jq
    assert_contains "$out" "(gated 2m" "a qualified id reads its own repo's gate age"
    gate_age_unit out "$sb" golem-3 "$feed" jq
    assert_output_empty "$out" "a bare id borrows no other repo's gate age"

    # A later repo-less line does not decide a stamped gate (#1539), so it must
    # not lend its age: the row shown is repo A's.
    command cat >"$feed" <<EOF
{"golem":"golem-3","repo":"repoA-1","event":"gate","message":"gate A","ts":"$ts"}
{"golem":"golem-3","event":"resolved","message":"RESOLVED","ts":"2001-01-01T00:00:00Z"}
EOF
    gate_age_unit out "$sb" golem-3@repoA-1 "$feed" jq
    assert_contains "$out" "(gated 2m" "a repo-less line lends no age to a stamped gate"

    # The converse: a live repo-less gate over a stamped idle IS the row shown,
    # so the age is its own, not the idle line's.
    command cat >"$feed" <<EOF
{"golem":"golem-3","repo":"repoA-1","event":"idle","message":"idle","ts":"2001-01-01T00:00:00Z"}
{"golem":"golem-3","event":"gate","message":"raised","ts":"$ts"}
EOF
    gate_age_unit out "$sb" golem-3@repoA-1 "$feed" jq
    assert_contains "$out" "(gated 2m" "a repo-less gate raised over a stamped idle shows its own age"

    # GOLEM_BLOCK_TTL decides here: at 100s the 130s-old stamped gate has aged
    # out, so the fresh repo-less gate is the row shown. At the default it has not.
    command cat >"$feed" <<EOF
{"golem":"golem-3","repo":"repoA-1","event":"gate","message":"aged","ts":"$ts"}
{"golem":"golem-3","event":"gate","message":"raised","ts":"$(command date -u +%FT%TZ)"}
EOF
    GOLEM_BLOCK_TTL=100 gate_age_unit out "$sb" golem-3@repoA-1 "$feed" jq
    assert_contains "$out" "(gated " "an aged-out stamped gate still yields an age"
    assert_not_contains "$out" "(gated 2m" "under a short GOLEM_BLOCK_TTL the age is the repo-less gate's"
    gate_age_unit out "$sb" golem-3@repoA-1 "$feed" jq
    assert_contains "$out" "(gated 2m" "at the default GOLEM_BLOCK_TTL the age is the stamped gate's"
}

# The repo-less side of that key (#1540). A line with no `repo`, or one whose
# `repo` is not a string (any POST to the listener can carry that), reads as
# repo-less: a bare id takes its age, and a later line from another repo neither
# hides it nor lends its own. A non-string `repo` must not abort the jq read.
test_gate_age_suffix_repo_less_line() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (_gate_age_suffix reads the feed with jq)"
        return 0
    fi
    local sb ts out feed field
    new_sandbox sb
    feed="$sb/.worktrees/.status/feed.jsonl"
    ts="$(command date -u -d '130 seconds ago' +%FT%TZ 2>/dev/null || # lint-allow-gnu-flag: GNU form, BSD -v fallback on the next line
        command date -u -v-130S +%FT%TZ 2>/dev/null)"
    for field in '' '"repo":null,' '"repo":7,' '"repo":["repoB-2"],' '"repo":{"a":1},'; do
        command cat >"$feed" <<EOF
{"golem":"golem-3",$field"event":"gate","message":"gate","ts":"$ts"}
{"golem":"golem-3","repo":"repoB-2","event":"gate","message":"gate B","ts":"not-a-date"}
EOF
        gate_age_unit out "$sb" golem-3 "$feed" jq
        assert_contains "$out" "(gated 2m" "a bare id reads the repo-less line's age [${field:-no repo}]"
    done
}

# A `repo` with characters outside golem_repo_id's alphabet (#1540): gate-watch
# prints the SANITIZED key in the qualified id, so the age lookup must sanitize
# the line's repo the same way or the row silently loses its age. Rendered end to
# end, so the two readers' agreement is what is pinned.
test_status_unsanitized_repo_keeps_gate_age() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed snapshot needs jq)"
        return 0
    fi
    local sb sd ts row
    new_sandbox sb
    sd="$sb/.worktrees/.status"
    ts="$(command date -u -d '130 seconds ago' +%FT%TZ 2>/dev/null || # lint-allow-gnu-flag: GNU form, BSD -v fallback on the next line
        command date -u -v-130S +%FT%TZ 2>/dev/null)"
    command cat >"$sd/golem-7.json" <<'EOF'
{ "golem": "golem-7", "issue": 7, "branch": "b", "state": "impl", "phase": "p", "blocking": false }
EOF
    command printf '{"golem":"golem-3","repo":"re.po/A é-1","event":"gate","message":"odd repo","ts":"%s"}\n' \
        "$ts" >"$sd/feed.jsonl"
    run_in "$sb" "$STATUS"
    row="$(command printf '%s\n' "$RUN_OUT" | command grep -F 'golem-3@repoA-1 — odd repo' || true)"
    assert_not_empty "$row" "the BLOCKED row's id carries the sanitized repo"
    assert_contains "$row" "(gated 2m" "the row's age lookup matches the unsanitized feed line"
}

# --- _gate_age_suffix silent no-op arms (#432 gap 2) ------------------------
#
# _gate_age_suffix has three fall-through arms that each `return 0` with NO
# output: no-jq, no/empty `.ts`, and unparsable `.ts`. The render carries the
# bare BLOCKED line (never an error, never a bogus "0s") on all three. The no-`ts`
# and unparsable-`ts` arms are BOTH reachable end-to-end through the full render
# — a no-`ts` gate bypasses golem-gate-watch.sh's TTL, and (since #432 wrapped the
# snapshot's `fromdateiso8601` in `try … catch`) a malformed-`ts` gate degrades to
# that same fresh fallback and surfaces BLOCKED too, where _gate_age_suffix's own
# `_iso_to_epoch` still cannot parse it → no suffix. The no-jq arm yields an empty
# BLOCKED section upstream, so it is covered by UNIT-testing the helper directly.
# golem-status.sh carries a source guard for exactly this (mirrors
# golem-resolve.sh / golem-gate-watch.sh).

# no-`ts` arm: the golem's last feed line carries no `.ts` → empty output, no
# error. (This is the arm the render CAN reach; the render-level counterpart is
# test_status_blocked_no_ts_omits_gate_age below.)
test_gate_age_suffix_no_ts_empty() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (_gate_age_suffix reads the feed with jq)"
        return 0
    fi
    local sb out
    new_sandbox sb
    command cat >"$sb/.worktrees/.status/feed.jsonl" <<'EOF'
{"golem":"golem-3","event":"gate","message":"push gate"}
EOF
    gate_age_unit out "$sb" golem-3 "$sb/.worktrees/.status/feed.jsonl" jq
    assert_output_empty "$out" "_gate_age_suffix emits nothing for a no-ts line"
}

# unparsable-`ts` arm: `_iso_to_epoch` returns empty for a non-date `.ts`, so the
# `[ -n "$_gas_epoch" ]` guard trips → empty output, no error (never a bogus 0s).
test_gate_age_suffix_bad_ts_empty() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (_gate_age_suffix reads the feed with jq)"
        return 0
    fi
    local sb out
    new_sandbox sb
    command cat >"$sb/.worktrees/.status/feed.jsonl" <<'EOF'
{"golem":"golem-3","event":"gate","message":"push gate","ts":"not-a-date"}
EOF
    gate_age_unit out "$sb" golem-3 "$sb/.worktrees/.status/feed.jsonl" jq
    assert_output_empty "$out" "_gate_age_suffix emits nothing for an unparsable ts"
}

# no-jq arm: the `command -v jq` guard trips first → empty output, no error, even
# with a perfectly good dated line present (jq stubbed off PATH).
test_gate_age_suffix_no_jq_empty() {
    local sb out ts
    new_sandbox sb
    ts="$(command date -u -d '130 seconds ago' +%FT%TZ 2>/dev/null || # lint-allow-gnu-flag: GNU form, BSD -v fallback on the next line
        command date -u -v-130S +%FT%TZ 2>/dev/null)"
    command cat >"$sb/.worktrees/.status/feed.jsonl" <<EOF
{"golem":"golem-3","event":"gate","message":"push gate","ts":"$ts"}
EOF
    gate_age_unit out "$sb" golem-3 "$sb/.worktrees/.status/feed.jsonl" nojq
    assert_output_empty "$out" "_gate_age_suffix emits nothing when jq is absent"
}

# End-to-end: a no-`ts` gate surfaces in the BLOCKED list (it bypasses the TTL)
# but its render carries NO "(gated … ago)" suffix — the negative counterpart to
# test_status_blocked_shows_gate_age. Proves the fall-through is a clean omission
# at the render level, not just in isolation.
test_status_blocked_no_ts_omits_gate_age() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed snapshot needs jq)"
        return 0
    fi
    local sb sd
    new_sandbox sb
    sd="$sb/.worktrees/.status"
    command cat >"$sd/golem-3.json" <<'EOF'
{ "golem": "golem-3", "issue": 3, "branch": "feature/issue-3",
  "state": "impl", "phase": "make-it-work", "blocking": false }
EOF
    # No `ts` → gate-watch treats it as fresh (bypasses TTL) so it surfaces
    # BLOCKED, but _gate_age_suffix can derive no age → no suffix.
    command cat >"$sd/feed.jsonl" <<'EOF'
{"golem":"golem-3","event":"gate","message":"push gate"}
EOF
    run_in "$sb" "$STATUS"
    assert_exit 0 "$RUN_RC" "golem-status exits 0 with a no-ts gate"
    # Anchor on the BLOCKED-list render line ("  golem-N — <message>"), not the
    # bare message. (The raw "Recent feed" JSON echo that used to also carry this
    # substring was removed in #488 — the render now prints only a feed line count
    # — but the render-line anchor is the correct assertion regardless.)
    assert_contains "$RUN_OUT" "golem-3 — push gate" "the no-ts gate surfaces in the BLOCKED list"
    assert_not_contains "$RUN_OUT" "(gated " \
        "a no-ts BLOCKED line renders without a (gated Nm ago) suffix (#432)"
}

# Monitoring-integrity regression (#432): a single golem whose most-recent feed
# line carries a NON-EMPTY but malformed `.ts` must NOT blank the whole BLOCKED
# list. golem-gate-watch.sh's snapshot runs ONE `jq -rs` over the entire feed, so
# before the `try … catch` wrap an unparsable `ts` aborted the program (exit 5,
# swallowed by 2>/dev/null) and EVERY golem — even ones with a perfectly good
# `ts` — dropped out of BLOCKED (the #24 blast radius, re-entered through a
# strict-parse failure the null/empty guard doesn't cover). Plant two golems, one
# bad-`ts` and one good-`ts`, and assert BOTH surface: the good one proves the
# abort no longer nukes the list, the bad one proves it degrades to the fresh
# fallback rather than vanishing.
test_status_bad_ts_does_not_blank_blocked_list() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed snapshot needs jq)"
        return 0
    fi
    local sb sd good_ts
    new_sandbox sb
    sd="$sb/.worktrees/.status"
    command cat >"$sd/golem-3.json" <<'EOF'
{ "golem": "golem-3", "issue": 3, "branch": "feature/issue-3",
  "state": "impl", "phase": "make-it-work", "blocking": false }
EOF
    command cat >"$sd/golem-5.json" <<'EOF'
{ "golem": "golem-5", "issue": 5, "branch": "feature/issue-5",
  "state": "impl", "phase": "make-it-work", "blocking": false }
EOF
    good_ts="$(command date -u -d '60 seconds ago' +%FT%TZ 2>/dev/null || # lint-allow-gnu-flag: GNU form, BSD -v fallback on the next line
        command date -u -v-60S +%FT%TZ 2>/dev/null)"
    # golem-3's most-recent line has a non-empty but unparsable `ts`; golem-5's
    # is well-formed and recent. Pre-fix, golem-3's line aborted the snapshot jq
    # and BOTH vanished.
    command cat >"$sd/feed.jsonl" <<EOF
{"golem":"golem-3","event":"gate","message":"bad-ts gate","ts":"not-a-date"}
{"golem":"golem-5","event":"gate","message":"good-ts gate","ts":"$good_ts"}
EOF
    run_in "$sb" "$STATUS"
    assert_exit 0 "$RUN_RC" "golem-status exits 0 with a mixed good/bad ts feed"
    # Anchor on the BLOCKED-LIST line form ("  golem-N — <message>"), NOT a bare
    # substring. The em-dash-separated render line appears ONLY when the golem
    # actually surfaces BLOCKED — a bare `good-ts gate` substring would be a weaker
    # assertion (before #488 the raw "Recent feed" JSON echo also carried it, a
    # classic false pass; that echo is now a one-line count, but the render-line
    # anchor remains the correct discriminator). Verified: reverting the try/catch
    # fails both asserts here.
    assert_contains "$RUN_OUT" "golem-5 — good-ts gate" \
        "the good-ts golem still renders in the BLOCKED list — a sibling's bad ts doesn't blank it (#432)"
    assert_contains "$RUN_OUT" "golem-3 — bad-ts gate" \
        "the bad-ts golem degrades to the fresh fallback and renders BLOCKED, rather than aborting the snapshot (#432)"
}

# The BLOCKED feed pass annotates an escalation/dead-end line that carries a
# brokered-gate id with the inbox state (#395): `[inbox: awaiting|answered|
# consumed]`. A routine permission gate (no gate-id token) stays un-annotated.
# Plant a feed with BOTH a token-carrying escalation and a token-less gate, plus
# a cache row (so render_status proceeds past the "no active golems" guard), and
# an inbox `answer` for the escalation's gate → the escalation line shows
# `[inbox: answered]` while the routine line is untouched. jq-guarded like the
# row test (golem-gate-watch's feed snapshot + golem-inbox's state both need jq).
test_status_annotates_blocked_inbox_state() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed snapshot + inbox state need jq)"
        return 0
    fi
    local sb sd gid
    new_sandbox sb
    sd="$sb/.worktrees/.status"
    gid="gate-1784398516-abcd"
    # A cache row so render_status renders the BLOCKED section at all.
    command cat >"$sd/golem-7.json" <<'EOF'
{ "golem": "golem-7", "issue": 7, "branch": "feature/issue-7",
  "state": "impl", "phase": "make-it-work", "blocking": false }
EOF
    # Feed: a token-carrying escalation (golem-7) + a token-less ROUTINE gate
    # (golem-4) whose command text embeds a gate-SHAPED substring (`fix/gate-…`)
    # that is NOT a bracketed correlation token. Omit `ts` — golem-gate-watch's
    # TTL treats a missing ts as fresh, so the lines surface without clock
    # coupling. The routine line pins the anchored-regex fix: an unanchored scan
    # would falsely annotate it from that substring (the #395 review's Bug 2).
    command cat >"$sd/feed.jsonl" <<EOF
{"golem":"golem-7","event":"escalation","message":"ESCALATION: [$gid] pick sidecar"}
{"golem":"golem-4","event":"gate","message":"Claude needs permission to run: git branch -D fix/gate-1111111111-aaaa"}
EOF
    # An unconsumed answer for the escalation's gate → state should be `answered`.
    inbox_in "$sb" answer golem-7 "$gid" B

    run_in "$sb" "$STATUS"
    assert_exit 0 "$RUN_RC" "golem-status exits 0 with a planted feed + inbox"
    assert_contains "$RUN_OUT" "[inbox: answered]" \
        "annotates the escalation BLOCKED line with the inbox state"
    # The routine gate carries a gate-SHAPED substring but no bracketed token, so
    # it must stay un-annotated — the anchored `[gate-…]` match ignores it.
    assert_not_contains "$RUN_OUT" "fix/gate-1111111111-aaaa  [inbox:" \
        "a routine gate with a gate-shaped substring stays un-annotated (anchored to [gate-…])"
}

# The gate-id is extracted from the BRACKETED [gate-…] token, not the first
# gate-shaped substring: an escalation message that mentions an older bare
# gate-id before its own bracketed correlation id must query the BRACKETED one
# (the #395 review's Bug 2, wrong-gate variant). Answer the real bracketed gate;
# the annotation must read `answered`, proving it didn't query the stray mention.
test_status_inbox_annotation_uses_bracketed_gate() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed snapshot + inbox state need jq)"
        return 0
    fi
    local sb sd real
    new_sandbox sb
    sd="$sb/.worktrees/.status"
    real="gate-2222222222-real"
    command cat >"$sd/golem-7.json" <<'EOF'
{ "golem": "golem-7", "issue": 7, "branch": "b", "state": "impl", "phase": "p", "blocking": false }
EOF
    command printf '{"golem":"golem-7","event":"escalation","message":"ESCALATION: after gate-1000000000-old, now [%s] pick sidecar"}\n' \
        "$real" >"$sd/feed.jsonl"
    inbox_in "$sb" answer golem-7 "$real" B
    run_in "$sb" "$STATUS"
    assert_contains "$RUN_OUT" "[inbox: answered]" \
        "queries the bracketed gate-id, not the stray earlier gate-shaped mention"
}

# A repo-qualified row (`golem-N@<repo>`, #1527) is still annotated (#1540): the
# inbox is keyed by the bare id and rejects the `@`, so an unstripped lookup
# would drop the annotation without an error.
test_status_inbox_annotation_strips_repo_qualifier() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed snapshot + inbox state need jq)"
        return 0
    fi
    local sb sd gid row
    new_sandbox sb
    sd="$sb/.worktrees/.status"
    gid="gate-1784398800-cccc"
    command cat >"$sd/golem-7.json" <<'EOF'
{ "golem": "golem-7", "issue": 7, "branch": "b", "state": "impl", "phase": "p", "blocking": false }
EOF
    command printf '{"golem":"golem-7","repo":"repoA-1","event":"escalation","message":"ESCALATION: [%s] x"}\n' \
        "$gid" >"$sd/feed.jsonl"
    inbox_in "$sb" answer golem-7 "$gid" B
    run_in "$sb" "$STATUS"
    row="$(command printf '%s\n' "$RUN_OUT" | command grep -F 'golem-7@repoA-1 — ' || true)"
    assert_not_empty "$row" "the BLOCKED row is repo-qualified"
    assert_contains "$row" "[inbox: answered]" "the qualified row carries the bare id's inbox state"
}

# `awaiting` (no inbox file) and `consumed` (answer + consume) render too — the
# two annotation states the answered case above doesn't cover.
test_status_inbox_state_awaiting_and_consumed() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed snapshot + inbox state need jq)"
        return 0
    fi
    local sb sd gid
    # awaiting: token in the feed, no inbox file written.
    new_sandbox sb
    sd="$sb/.worktrees/.status"
    gid="gate-1784398600-aaaa"
    command cat >"$sd/golem-7.json" <<'EOF'
{ "golem": "golem-7", "issue": 7, "branch": "b", "state": "impl", "phase": "p", "blocking": false }
EOF
    command printf '{"golem":"golem-7","event":"escalation","message":"ESCALATION: [%s] x"}\n' \
        "$gid" >"$sd/feed.jsonl"
    run_in "$sb" "$STATUS"
    assert_contains "$RUN_OUT" "[inbox: awaiting]" "no inbox answer yet → awaiting"

    # consumed: answer then consume the gate.
    local sb2 sd2 gid2
    new_sandbox sb2
    sd2="$sb2/.worktrees/.status"
    gid2="gate-1784398700-bbbb"
    command cat >"$sd2/golem-7.json" <<'EOF'
{ "golem": "golem-7", "issue": 7, "branch": "b", "state": "impl", "phase": "p", "blocking": false }
EOF
    command printf '{"golem":"golem-7","event":"escalation","message":"ESCALATION: [%s] x"}\n' \
        "$gid2" >"$sd2/feed.jsonl"
    inbox_in "$sb2" answer golem-7 "$gid2" B
    inbox_in "$sb2" consume golem-7 "$gid2"
    run_in "$sb2" "$STATUS"
    assert_contains "$RUN_OUT" "[inbox: consumed]" "answer + consume → consumed"
}

# --- golem-status.sh --watch (level-scaled status sweep, #304) ---------------

# An unknown argument is a fail-loud usage error (exit 2), not a silent no-op.
test_status_unknown_arg_exits_2() {
    local sb
    new_sandbox sb
    run_in "$sb" "$STATUS" --bogus
    assert_exit 2 "$RUN_RC" "golem-status --bogus exits 2"
    assert_contains "$RUN_OUT" "unknown argument" "names the bad argument"
}

# --level out of 1-4 range is rejected before any loop starts.
test_status_watch_bad_level_exits_2() {
    local sb
    new_sandbox sb
    run_in "$sb" "$STATUS" --watch --level 9
    assert_exit 2 "$RUN_RC" "golem-status --watch --level 9 exits 2"
    assert_contains "$RUN_OUT" "level must be 1-4" "reports the out-of-range level"
}

# A non-integer --interval is rejected up front.
test_status_watch_bad_interval_exits_2() {
    local sb
    new_sandbox sb
    run_in "$sb" "$STATUS" --watch --interval abc
    assert_exit 2 "$RUN_RC" "golem-status --watch --interval abc exits 2"
    assert_contains "$RUN_OUT" "positive integer" "reports the bad interval"
}

# --watch re-renders on the interval: the table appears once per sweep.
# GOLEM_SWEEP_INTERVAL=47 proves the env override beats the level default (480s at L3).
test_status_watch_loops_with_env_override() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (golem-status table needs jq)"
        return 0
    fi
    local sb
    new_sandbox sb
    command cat >"$sb/.worktrees/.status/golem-42.json" <<'EOF'
{ "golem": "golem-42", "issue": 42, "branch": "feature/issue-42",
  "state": "impl", "phase": "make-it-work", "blocking": false }
EOF
    run_in_watch "$sb" 2 47 GOLEM_SWEEP_INTERVAL=47 -- --watch --level 3
    assert_exit 0 "$RUN_RC" "the --watch loop keeps sweeping ($WATCH_NOTE)"
    assert_contains "$RUN_OUT" "Status sweep every 47s (level 3)" \
        "header shows the env-override interval, not the L3 default"
    # One table per sweep: proof the loop re-polls rather than rendering once.
    local count
    count="$(command printf '%s\n' "$RUN_OUT" | command grep -c '^GOLEM ')"
    assert_true "[ '$count' = 2 ]" "renders the table on both sweeps (got $count)"
}

# With no --interval and no env override, the cadence comes from the resolver's
# level-scaled default (L4 -> 900s), which the header reports.
test_status_watch_uses_resolver_default() {
    local sb
    new_sandbox sb
    run_in_watch "$sb" 1 900 -- --watch --level 4
    assert_exit 0 "$RUN_RC" "the --watch loop finishes a sweep ($WATCH_NOTE)"
    assert_contains "$RUN_OUT" "Status sweep every 900s (level 4)" \
        "header shows the L4 resolver default (900s)"
}

# run_in_watch itself (#1900): a loop that stops rendering must fail within the
# limit and say how far it got, and one that ends by itself is not a pass.
test_run_in_watch_reports_a_stalled_loop() {
    local sb STATUS="$WORKDIR/stalled-watch.sh"
    new_sandbox sb
    command printf 'echo rendered\nsleep 47\nwhile :; do :; done\n' >"$STATUS"
    WATCH_LIMIT=1 run_in_watch "$sb" 2 47 -- --watch
    assert_exit 124 "$RUN_RC" "a loop that never sweeps again is stopped at the limit"
    # Not how many finished: under load even the first may miss a 1s limit.
    assert_contains "$WATCH_NOTE" "of 2 sweeps of 47s, limit 1s" "the note says what stopped it"
    command printf 'echo rendered\nsleep 47\n' >"$STATUS"
    run_in_watch "$sb" 2 47 -- --watch
    assert_exit 1 "$RUN_RC" "a loop that ends by itself after one sweep is a failure"
    assert_equals "finished 1 of 2 sweeps of 47s, limit 60s" "$WATCH_NOTE" "the note says what was missing"
    assert_contains "$RUN_OUT" "rendered" "control: it did render once"
}

# Only the loop's own sleep is a sweep (#1910): a child's sleep is passed on to the
# real one, and a loop that sleeps the wrong time never counts as sweeping.
test_run_in_watch_counts_only_the_loop_sleep() {
    local sb count STATUS="$WORKDIR/child-sleep-watch.sh"
    new_sandbox sb
    # The real sleep rejects the operand; a stub that swallowed the call would not.
    command printf 'while :; do\necho rendered\nbash -c "sleep bogus" 2>/dev/null || echo passed-on\nsleep 47\ndone\n' >"$STATUS"
    run_in_watch "$sb" 2 47 -- --watch
    assert_exit 0 "$RUN_RC" "a child's sleep does not disturb the loop ($WATCH_NOTE)"
    count="$(command grep -c '^rendered$' <<<"$RUN_OUT")"
    assert_equals 2 "$count" "a child's sleep is not counted as a sweep"
    count="$(command grep -c '^passed-on$' <<<"$RUN_OUT")"
    assert_equals 2 "$count" "a child's sleep reaches the real sleep"
    command printf 'echo rendered\nwhile :; do sleep 3; done\n' >"$STATUS"
    WATCH_LIMIT=1 run_in_watch "$sb" 1 47 -- --watch
    assert_exit 124 "$RUN_RC" "a loop that sleeps the wrong interval fails at the limit"
    assert_equals "finished 0 of 1 sweeps of 47s, limit 1s" "$WATCH_NOTE" "none of its sleeps counted"
}
