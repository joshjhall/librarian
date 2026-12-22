# shellcheck shell=bash
# feed_snapshot — golem-gate-watch tests (issue #564 split).
#
# Covers TTL/`.ts` guarding (#24), event-kind precedence, the `golem-?` orphan sentinel (#323), the #446 ghost filter, the jq-absent silent no-op, and (repo, golem) keying (#1527).
#
# Sourced by tests/golem-gate-watch.sh, which defines GATE_WATCH and sources
# tests/lib/gate-watch-sandbox.sh for the shared drivers BEFORE this file. This
# fragment only DEFINES test functions; the entry point dispatches them from its
# explicit ordered run_test list.

# Regression: a legacy line with no `.ts` field must NOT abort the pipeline and
# drop every blocked golem. Both the legacy line and a valid dated gate survive.
# A high TTL keeps the dated gate inside the freshness window regardless of when
# the test runs.
test_legacy_line_does_not_drop_golems() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    _run_once_snapshot 999999999999 \
        '{"golem":"golem-1","event":"blocked","message":"legacy block"}' \
        '{"golem":"golem-2","event":"gate","message":"push gate","ts":"2026-06-27T10:00:00Z"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0 even with a no-ts legacy line"
    assert_not_empty "$SNAP_OUT" "Snapshot is non-empty (legacy line must not abort the pipeline)"
    assert_contains "$SNAP_OUT" "golem-1" "Legacy no-ts blocked golem is honored as a gate"
    assert_contains "$SNAP_OUT" "golem-2" "Valid dated gate golem still appears"
}

# An ABSOLUTE GOLEM_STATUS_DIR resolves to itself (#1188). The feed exists ONLY
# under the absolute dir, so a resolver that hand-joins `$root/$GOLEM_STATUS_DIR`
# reads <root>/<abs>/feed.jsonl — a path that exists nowhere — and the gated
# golem silently drops out of the snapshot.
test_absolute_status_dir_resolves() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    GW_ABS_STATUS=1 _run_once_snapshot 999999999999 \
        '{"golem":"golem-7","event":"gate","message":"push gate","ts":"2026-06-27T10:00:00Z"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0 with an absolute status dir"
    assert_contains "$SNAP_OUT" "golem-7" \
        "the gate written under the absolute GOLEM_STATUS_DIR surfaces"
}

# Symmetry: the positive TTL branch still works. A gate whose `.ts` IS present
# but is far older than the TTL window must age out (be excluded), while a fresh
# gate in the same feed survives — guarding against a refactor that drops the
# TTL comparison and shows stale gates forever.
test_stale_ts_gate_ages_out() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    _run_once_snapshot 60 \
        '{"golem":"golem-old","event":"gate","message":"ancient","ts":"1970-01-01T00:00:00Z"}' \
        '{"golem":"golem-new","event":"blocked","message":"legacy still fresh"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0 with a stale-ts gate"
    assert_not_empty "$SNAP_OUT" "Snapshot is non-empty (the no-ts golem is still fresh)"
    assert_contains "$SNAP_OUT" "golem-new" "No-ts golem is honored as fresh"
    # assert_not_contains is glob-based (no eval), so attacker-influenceable
    # $SNAP_OUT never reaches an eval'd command.
    assert_not_contains "$SNAP_OUT" "golem-old" "Stale dated gate ages out of the TTL window"
}

# Distinct from the no-`ts` case: a present-but-empty `.ts` ("") is a string, so
# it passes the `(.ts|type)=="string"` guard and is caught only by the `.ts!=""`
# half. Feeding "" to fromdateiso8601 aborts jq exactly like the original bug —
# so this guards against a refactor that collapses the two conditions into one.
test_empty_ts_treated_as_fresh() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    _run_once_snapshot 60 \
        '{"golem":"golem-empty","event":"gate","message":"empty ts","ts":""}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0 with an empty-string ts"
    assert_not_empty "$SNAP_OUT" "Snapshot is non-empty (empty ts must not abort the pipeline)"
    assert_contains "$SNAP_OUT" "golem-empty" "Empty-ts golem is honored as fresh"
}

# Escalation (#176): a mid-flight `escalation` event surfaces in the BLOCKED feed
# set alongside `gate`/`blocked`, is labelled distinctly ("escalation — …") so a
# judgement call is not lost among routine permission gates, while an `idle` in
# the same feed is still excluded. Guards the three-way select and the jq label
# branch together.
test_escalation_surfaces_labelled() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    _run_once_snapshot 999999999999 \
        '{"golem":"golem-esc","event":"escalation","message":"ESCALATION: reuse state file or sidecar?","ts":"2026-06-27T10:00:00Z"}' \
        '{"golem":"golem-gate","event":"gate","message":"push gate","ts":"2026-06-27T10:00:00Z"}' \
        '{"golem":"golem-idle","event":"idle","message":"Claude is waiting for your input","ts":"2026-06-27T10:00:00Z"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0 with an escalation line"
    assert_contains "$SNAP_OUT" "golem-esc" "Escalation golem surfaces in the BLOCKED set"
    assert_contains "$SNAP_OUT" "escalation — ESCALATION: reuse state file or sidecar?" \
        "Escalation is labelled distinctly (escalation — …)"
    assert_contains "$SNAP_OUT" "golem-gate" "A routine gate still surfaces alongside the escalation"
    # The gate line must NOT carry the escalation label.
    assert_not_contains "$SNAP_OUT" "escalation — push gate" \
        "A routine gate is not mislabelled as an escalation"
    assert_not_contains "$SNAP_OUT" "golem-idle" "An idle in the same feed is still excluded"
}

# Resolve-then-sweep (#422): the compliant plan-approval broker resolves a plan
# gate with `tmux send-keys 1 Enter`, which fires no Notification — so without an
# explicit clearing line the golem's `gate` stays the most-recent feed line and
# renders BLOCKED for the whole TTL. golem-resolve.sh closes this by emitting a
# `resolved` line; like `idle`, `resolved` is NOT in the BLOCKED set, so once it
# is the golem's most-recent line `group_by | map(.[-1])` drops the golem from
# the snapshot. This pins acceptance criterion 3: gate followed by a later
# `resolved` for the same golem ⇒ not BLOCKED, while a still-gated golem in the
# same feed still surfaces (so the clearing is targeted, not a blanket drop).
test_resolved_supersedes_gate() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    _run_once_snapshot 999999999999 \
        '{"golem":"golem-5","event":"gate","message":"plan gate","ts":"2026-06-27T10:00:00Z"}' \
        '{"golem":"golem-5","event":"resolved","message":"RESOLVED: plan gate approved via send-keys","ts":"2026-06-27T10:01:00Z"}' \
        '{"golem":"golem-6","event":"gate","message":"push gate","ts":"2026-06-27T10:00:00Z"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0 with a resolved line"
    assert_not_contains "$SNAP_OUT" "golem-5" \
        "A gate superseded by a later resolved line drops out of BLOCKED (#422)"
    assert_contains "$SNAP_OUT" "golem-6" \
        "A still-gated golem in the same feed still surfaces (resolve is targeted)"
}

# Orphan sentinel (#323): golem-notify.sh stamps a feed line `golem-?` when the
# Notification fires from a session with no GOLEM_ID that is not in a worktree
# root. No real golem carries that id, so no future `idle` ever supersedes it and
# (being no-`ts`) it bypasses the TTL — a permanent phantom BLOCKED entry. It is
# never actionable (`golem-?` has no golem-attach target), so feed_snapshot()
# must drop it while a REAL gate in the same feed still surfaces. Both branches
# asserted together so a refactor dropping the sentinel filter is caught.
test_golem_question_sentinel_excluded() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    _run_once_snapshot 999999999999 \
        '{"golem":"golem-?","event":"gate","message":"Claude needs your permission"}' \
        '{"golem":"golem-1","event":"gate","message":"push gate","ts":"2026-06-27T10:00:00Z"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0 with an orphan golem-? line"
    assert_not_empty "$SNAP_OUT" "Snapshot is non-empty (the real gate must still surface)"
    assert_contains "$SNAP_OUT" "golem-1" "A real gate still surfaces alongside the orphan sentinel"
    # assert_not_contains is glob-based (no eval), so attacker-influenceable
    # $SNAP_OUT never reaches an eval'd command.
    assert_not_contains "$SNAP_OUT" "golem-?" "The orphan golem-? sentinel is filtered out"
}

# jq-absent contract (#28): feed_snapshot() guards on `command -v jq ... ||
# return 0`, so with jq off $PATH the `--once` snapshot is a silent no-op —
# exit 0, EMPTY output — EVEN with a fresh gated entry in the feed. This pins
# that documented behavior (a runtime missing jq must not crash the watcher, and
# its silence is indistinguishable from a clean empty feed by design). Unlike
# the sibling tests it does NOT skip when jq is present: it stubs jq OFF the
# script's PATH so the guard fires regardless of the host. Skips only when the
# host bash cannot be resolved (the stub needs a real bash to symlink).
test_jq_absent_is_silent_noop() {
    if ! command -v bash >/dev/null 2>&1; then
        skip_test "bash not resolvable on PATH (cannot build a jq-free stub PATH)"
        return 0
    fi

    # A fresh, valid, dated gate that WOULD appear if jq were present.
    _run_once_snapshot_no_jq 999999999999 \
        '{"golem":"golem-7","event":"gate","message":"push gate","ts":"2026-06-27T10:00:00Z"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0 when jq is absent"
    assert_output_empty "$SNAP_OUT" "Snapshot emits nothing when jq is absent, even with a fresh gate"
}

# --- (repo, golem) keying (#1527) -------------------------------------------
# `golem-N` is unique only per repo (#1467), and the listener merges several
# repos' lines into one feed. Fixture keys repoA-1/repoB-2 are never this
# sandbox's own key, so both golems print qualified as golem-16@<repo>.

# AC1: two repos' golem-16 at the same gate are two BLOCKED entries, even with a
# byte-identical message (a golem-only key would collapse them under `sort -u`).
test_cross_repo_same_id_two_entries() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    _run_once_snapshot 999999999999 \
        '{"golem":"golem-16","repo":"repoA-1","event":"gate","message":"push gate","ts":"2026-06-27T10:00:00Z"}' \
        '{"golem":"golem-16","repo":"repoB-2","event":"gate","message":"push gate","ts":"2026-06-27T10:01:00Z"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0 on a two-repo feed"
    assert_contains "$SNAP_OUT" "golem-16@repoA-1	push gate" "repo A's golem-16 gate surfaces, qualified"
    assert_contains "$SNAP_OUT" "golem-16@repoB-2	push gate" "repo B's golem-16 gate surfaces, qualified"
    assert_equals "2" "$(command printf '%s\n' "$SNAP_OUT" | command grep -c .)" \
        "exactly two BLOCKED entries, one per repo"
}

# AC2: a `resolved` for repo A clears only A's gate. The interleaving puts B's
# gate BEFORE A's resolved, so a golem-only latest-wins would drop B as well.
test_cross_repo_resolved_is_targeted() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    _run_once_snapshot 999999999999 \
        '{"golem":"golem-16","repo":"repoA-1","event":"gate","message":"gate A","ts":"2026-06-27T10:00:00Z"}' \
        '{"golem":"golem-16","repo":"repoB-2","event":"gate","message":"gate B","ts":"2026-06-27T10:01:00Z"}' \
        '{"golem":"golem-16","repo":"repoA-1","event":"resolved","message":"RESOLVED: A","ts":"2026-06-27T10:02:00Z"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0"
    assert_not_contains "$SNAP_OUT" "repoA-1" "A's resolved clears A's gate"
    assert_contains "$SNAP_OUT" "golem-16@repoB-2	gate B" "B's gate survives A's resolved"

    # The reverse order: B's resolved LAST must not clear A either.
    _run_once_snapshot 999999999999 \
        '{"golem":"golem-16","repo":"repoA-1","event":"gate","message":"gate A","ts":"2026-06-27T10:00:00Z"}' \
        '{"golem":"golem-16","repo":"repoB-2","event":"resolved","message":"RESOLVED: B","ts":"2026-06-27T10:02:00Z"}'
    assert_contains "$SNAP_OUT" "golem-16@repoA-1	gate A" "a later resolved from repo B does not clear A"
}

# Repo-less (legacy) lines against repo-stamped ones. A legacy gate is cleared by
# a newer repo-stamped resolved (the upgrade beat), but a repo-less line names no
# repo, so it clears no repo's stamped gate (#1539).
test_repo_less_line_never_clears_stamped_gate() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    _run_once_snapshot 999999999999 \
        '{"golem":"golem-3","event":"gate","message":"legacy gate","ts":"2026-06-27T10:00:00Z"}' \
        '{"golem":"golem-3","repo":"repoA-1","event":"resolved","message":"RESOLVED","ts":"2026-06-27T10:01:00Z"}' \
        '{"golem":"golem-4","repo":"repoA-1","event":"gate","message":"gate A","ts":"2026-06-27T10:00:00Z"}' \
        '{"golem":"golem-4","repo":"repoB-2","event":"gate","message":"gate B","ts":"2026-06-27T10:00:00Z"}' \
        '{"golem":"golem-4","event":"resolved","message":"RESOLVED (legacy)","ts":"2026-06-27T10:01:00Z"}' \
        '{"golem":"golem-5","event":"gate","message":"plain legacy","ts":"2026-06-27T10:00:00Z"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0 on a mixed legacy/repo feed"
    assert_not_contains "$SNAP_OUT" "golem-3" "a repo-stamped resolved clears a legacy repo-less gate"
    assert_contains "$SNAP_OUT" "golem-4@repoA-1	gate A" "a repo-less resolved does not clear repo A's gate"
    assert_contains "$SNAP_OUT" "golem-4@repoB-2	gate B" "a repo-less resolved does not clear repo B's gate"
    assert_contains "$SNAP_OUT" "golem-5	plain legacy" "an all-legacy golem prints bare, as before"
}

# A repo-less gate-kind line must not clear or mask a stamped gate either: one
# with an expired `ts` would take over the pair and then age out (#1539). It may
# still RAISE a gate over a stamped idle, and a later repo-less line lowers that.
test_repo_less_gate_raises_but_never_masks() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    _run_once_snapshot 3600 \
        '{"golem":"golem-3","repo":"repoA-1","event":"gate","message":"real gate"}' \
        '{"golem":"golem-3","event":"gate","message":"expired forgery","ts":"2001-01-01T00:00:00Z"}' \
        '{"golem":"golem-4","repo":"repoA-1","event":"gate","message":"real gate 4"}' \
        '{"golem":"golem-4","event":"gate","message":"masking text"}' \
        '{"golem":"golem-5","repo":"repoA-1","event":"idle","message":"idle"}' \
        '{"golem":"golem-5","event":"gate","message":"legacy raise"}' \
        '{"golem":"golem-6","repo":"repoA-1","event":"idle","message":"idle"}' \
        '{"golem":"golem-6","event":"gate","message":"legacy raise 6"}' \
        '{"golem":"golem-6","event":"resolved","message":"RESOLVED"}' \
        '{"golem":"golem-7","repo":"repoA-1","event":"gate","message":"aged","ts":"2001-01-01T00:00:00Z"}' \
        '{"golem":"golem-7","event":"gate","message":"legacy raise 7"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0"
    assert_contains "$SNAP_OUT" "golem-3@repoA-1	real gate" "an expired repo-less gate does not age out a stamped gate"
    assert_contains "$SNAP_OUT" "golem-4@repoA-1	real gate 4" "a fresh repo-less gate does not mask a stamped gate's message"
    assert_not_contains "$SNAP_OUT" "masking text" "one row per (repo, golem)"
    assert_contains "$SNAP_OUT" "golem-5@repoA-1	legacy raise" "a repo-less gate still surfaces over a stamped idle"
    assert_not_contains "$SNAP_OUT" "golem-6" "a repo-less resolved clears a repo-less gate"
    assert_contains "$SNAP_OUT" "golem-7@repoA-1	legacy raise 7" "a repo-less gate surfaces over an aged-out stamped gate"
}

# A feed with no `repo` on any line is plain latest-wins per golem, as before
# #1527: the same lines that cannot clear a stamped gate do clear a repo-less one.
test_all_repo_less_feed_is_latest_wins() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    _run_once_snapshot 3600 \
        '{"golem":"golem-3","event":"gate","message":"cleared by resolved"}' \
        '{"golem":"golem-3","event":"resolved","message":"RESOLVED"}' \
        '{"golem":"golem-4","event":"gate","message":"cleared by idle"}' \
        '{"golem":"golem-4","event":"idle","message":"idle"}' \
        '{"golem":"golem-5","event":"gate","message":"first"}' \
        '{"golem":"golem-5","event":"gate","message":"second"}' \
        '{"golem":"golem-6","event":"gate","message":"fresh"}' \
        '{"golem":"golem-6","event":"gate","message":"aged","ts":"2001-01-01T00:00:00Z"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0"
    assert_equals "golem-5	second" "$SNAP_OUT" "only the golem whose LATEST line is a fresh gate is listed"
}

# The id column stays bare for THIS checkout's own repo key, so local output is
# unchanged by #1527; only another repo's golem is qualified.
test_local_repo_prints_bare_id() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    _run_once_snapshot 999999999999 \
        '{"golem":"golem-16","repo":"__LOCAL_REPO__","event":"gate","message":"local gate","ts":"2026-06-27T10:00:00Z"}' \
        '{"golem":"golem-16","repo":"repoB-2","event":"gate","message":"foreign gate","ts":"2026-06-27T10:00:00Z"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0"
    assert_contains "$SNAP_OUT" "golem-16	local gate" "the local repo's golem prints under its bare id"
    assert_contains "$SNAP_OUT" "golem-16@repoB-2	foreign gate" "another repo's golem is qualified"
}

# A hostile `repo` must not split the TSV: a tab/space is cut to the key
# alphabet, and a non-string `repo` reads as absent (repo-less, bare id).
test_hostile_repo_cannot_split_tsv() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    _run_once_snapshot 999999999999 \
        '{"golem":"golem-8","repo":"evil\tx y","event":"gate","message":"m8","ts":"2026-06-27T10:00:00Z"}' \
        '{"golem":"golem-9","repo":{"a":1},"event":"gate","message":"m9","ts":"2026-06-27T10:00:00Z"}'

    assert_equals "0" "$SNAP_RC" "Snapshot exits 0 on hostile repo values"
    assert_contains "$SNAP_OUT" "golem-8@evilxy	m8" "a tab/space in repo is stripped, keeping one TSV id column"
    assert_contains "$SNAP_OUT" "golem-9	m9" "a non-string repo reads as absent (bare id)"
}

# Liveness (#1527): a golem whose gate line carries a repo key other than this
# checkout's prints qualified in the BLOCKED feed, but the liveness sweep must
# still report the golem enumerated here as gated, never as a stall.
test_liveness_gated_by_qualified_id() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi

    GW_MODE=--once-liveness _run_once_snapshot 999999999999 \
        '{"golem":"golem-16","repo":"repoB-2","event":"gate","message":"push gate","ts":"2026-06-27T10:00:00Z"}'

    assert_equals "0" "$SNAP_RC" "--once-liveness exits 0"
    assert_contains "$SNAP_OUT" "golem-16"$'\t'"gated — awaiting decision (not a stall)" \
        "a gate under a non-local repo key still marks the golem gated"
}
